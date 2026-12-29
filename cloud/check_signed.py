#!/usr/bin/env python3
"""Check a signed IPA the way iOS will, without a Mac.

    python3 cloud/check_signed.py signed.ipa [--apple] [--push]

For every Mach-O: page hashes match the code directory, the CMS signature
verifies against it, only main executables carry entitlements (XML and DER) and
the main-binary flag, and the app ID matches the bundle. For every bundle: the
resource seal matches Info.plist and every file. --apple also requires Apple's
intermediate certificate in each signature. --push requires the app to be signed
for production push with the notification entitlements.
"""
from __future__ import annotations

import hashlib
import plistlib
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

HASHES = {1: hashlib.sha1, 2: hashlib.sha256}
CDS = (0, 0x1000, 0x1001, 0x1002, 0x1003, 0x1004)


def fail(message: str) -> None:
    sys.exit(f"::error title=Check signed IPA::{message}")


def parse(path: Path) -> dict | None:
    data = path.read_bytes()
    if data[:4] != b"\xcf\xfa\xed\xfe":
        return None
    filetype, ncmds = struct.unpack_from("<II", data, 12)
    offset, sig = 32, None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, offset)
        if cmd == 0x1D:
            sig = struct.unpack_from("<II", data, offset + 8)
        offset += size
    if not sig:
        fail(f"{path.name} has no signature.")
    blob = data[sig[0]:sig[0] + sig[1]]
    count = struct.unpack_from(">I", blob, 8)[0]
    slots = {}
    for i in range(count):
        slot, at = struct.unpack_from(">II", blob, 12 + 8 * i)
        slots[slot] = blob[at:at + struct.unpack_from(">I", blob, at + 4)[0]]
    return {"data": data, "type": filetype, "slots": slots}


def check_macho(path: Path, main: bool, apple: bool, tmp: Path, seals: dict[int, bytes]) -> dict:
    m = parse(path)
    slots, name = m["slots"], path.name
    best = None
    for cd in (slots[s] for s in CDS if s in slots):
        version, _flags, hash_off, ident_off, nspecial, ncode, limit = struct.unpack_from(">7I", cd, 8)
        hsize, htype, _platform, page_shift = struct.unpack_from("4B", cd, 36)
        digest = HASHES[htype]
        page = 1 << page_shift
        for i in range(ncode):
            chunk = m["data"][i * page:min((i + 1) * page, limit)]
            if digest(chunk).digest()[:hsize] != cd[hash_off + i * hsize:hash_off + (i + 1) * hsize]:
                fail(f"{name}: page {i} doesn't match its signature.")
        for slot in range(1, nspecial + 1):
            want = cd[hash_off - slot * hsize:hash_off - (slot - 1) * hsize]
            content = seals.get(slot) if slot in (1, 3) else slots.get(slot)
            if not any(want):
                if content is not None:
                    fail(f"{name}: slot {slot} isn't sealed.")
                continue
            if content is None or digest(content).digest()[:hsize] != want:
                fail(f"{name}: sealed slot {slot} doesn't match.")
        exec_flags = struct.unpack_from(">Q", cd, 80)[0] if version >= 0x20400 else 0
        if bool(exec_flags & 1) != main:
            fail(f"{name}: main-binary flag is {bool(exec_flags & 1)}, expected {main}.")
        if htype == 2:
            best = cd
    if best is None:
        fail(f"{name}: no SHA-256 code directory.")
    if (5 in slots) != main or (7 in slots) != main:
        fail(f"{name}: entitlements present={5 in slots}/{7 in slots}, expected {main}.")
    cms, content = tmp / "cms.der", tmp / "cd.bin"
    cms.write_bytes(slots[0x10000][8:])
    content.write_bytes(slots[0])
    result = subprocess.run(["openssl", "cms", "-verify", "-inform", "DER", "-in", str(cms), "-content", str(content),
                             "-binary", "-noverify", "-out", "/dev/null"], capture_output=True, text=True)
    if result.returncode:
        fail(f"{name}: the certificate signature doesn't verify ({result.stderr.strip()[-160:]}).")
    if apple:
        certs = subprocess.run(["openssl", "pkcs7", "-inform", "DER", "-in", str(cms), "-print_certs", "-noout"],
                               capture_output=True, text=True).stdout.splitlines()
        apple = any(c.startswith("subject") and "Worldwide Developer Relations" in c for c in certs)
        if not apple:
            fail(f"{name}: Apple's intermediate certificate isn't embedded.")
    ents = plistlib.loads(slots[5][8:]) if main else {}
    ident_off = struct.unpack_from(">I", best, 20)[0]
    return {"ents": ents, "ident": best[ident_off:best.index(b"\0", ident_off)].decode(),
            "cdhash": hashlib.sha256(best).digest()[:20]}


def main() -> int:
    apple = "--apple" in sys.argv[2:]
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        subprocess.run(["unzip", "-q", sys.argv[1], "-d", str(root / "ipa")], check=True)
        app = next((root / "ipa/Payload").glob("*.app"))
        bundles = [*sorted(app.rglob("*.framework")), *sorted((app / "PlugIns").glob("*.appex")), app]
        done: dict[Path, dict] = {}
        execs = {}
        for bundle in bundles:
            info_raw = (bundle / "Info.plist").read_bytes()
            info = plistlib.loads(info_raw)
            execs[bundle] = bundle / info["CFBundleExecutable"]
            is_main = bundle.suffix != ".framework"
            res = (bundle / "_CodeSignature/CodeResources").read_bytes()
            got = check_macho(execs[bundle], is_main, apple, root, {1: info_raw, 3: res})
            done[execs[bundle]] = got
            if got["ident"] != info["CFBundleIdentifier"]:
                fail(f"{bundle.name}: signed as {got['ident']}, not its bundle ID.")
            if is_main:
                if not str(got["ents"].get("application-identifier", "")).endswith("." + info["CFBundleIdentifier"]):
                    fail(f"{bundle.name}: the app ID doesn't match the bundle ID.")
                if not (bundle / "embedded.mobileprovision").is_file():
                    fail(f"{bundle.name}: no provisioning profile.")
        if "--push" in sys.argv[2:]:
            ents = done[execs[app]]["ents"]
            if ents.get("aps-environment") != "production" or ents.get("get-task-allow"):
                fail("The app isn't signed for production push.")
            for name in ("communication", "time-sensitive"):
                if not ents.get(f"com.apple.developer.usernotifications.{name}"):
                    fail(f"The app is missing the {name} notifications entitlement.")
            print("Push check passed: production push, communication and time-sensitive notifications.")
        for dylib in sorted(app.rglob("*.dylib")):
            done[dylib] = check_macho(dylib, False, apple, root, {})
        for path in app.rglob("*"):
            if path.is_file() and path not in done and path.open("rb").read(4) == b"\xcf\xfa\xed\xfe":
                fail(f"{path.name}: Mach-O outside the signed set.")
        sealed = 0
        for bundle in bundles:
            files2 = plistlib.loads((bundle / "_CodeSignature/CodeResources").read_bytes())["files2"]
            nested = []
            for rel, entry in files2.items():
                target = bundle / rel
                entry = entry if isinstance(entry, dict) else {"hash": entry}
                if "cdhash" in entry:
                    binary = execs.get(target, target)
                    if done[binary]["cdhash"] != entry["cdhash"]:
                        fail(f"{bundle.name}: nested code {rel} changed after it was sealed.")
                    nested.append(rel)
                elif "hash2" in entry:
                    if hashlib.sha256(target.read_bytes()).digest() != entry["hash2"]:
                        fail(f"{bundle.name}: {rel} doesn't match its seal.")
                sealed += 1
            for path in bundle.rglob("*"):
                rel = path.relative_to(bundle).as_posix()
                if not path.is_file() or path == execs[bundle] or rel in files2 or rel in ("Info.plist", "PkgInfo"):
                    continue
                if rel.startswith("_CodeSignature/") or any(rel.startswith(n + "/") for n in nested):
                    continue
                if re.search(r"(^|/)\.DS_Store$|\.lproj/locversion\.plist$", rel):
                    continue
                fail(f"{bundle.name}: {rel} isn't sealed.")
    print(f"Signature check passed: {len(done)} binaries, {sealed} sealed entries, "
          f"{sum(b.suffix != '.framework' for b in bundles)} provisioned bundles.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
