#!/usr/bin/env python3
"""Replace the tweak that is already injected in an IPA, and nothing else.

    python3 cloud/replace_tweak.py --ipa unsigned.ipa --built DIR

DIR holds what one Facebook-Plus commit builds:

    FacebookPlus.dylib    the tweak
    FacebookPlus.bundle/  its translations, icons and font
    FBPNotifyBridge.dylib the notification extension's shim

The dylibs must already be in the IPA under the same names: the load commands
that name them stay as they are, so a new file would never be loaded. Bundle
files are replaced or added; none is removed.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

MACHO_64 = b"\xcf\xfa\xed\xfe"
APP = r"Payload/[^/]+\.app"
# Theos links this path, which a sideloaded device doesn't have. The app's own
# Frameworks folder does, and every binary here finds it through @rpath.
SUBSTRATE = b"/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
SUBSTRATE_RPATH = b"@rpath/CydiaSubstrate.framework/CydiaSubstrate"


def fail(message: str) -> None:
    sys.exit(f"::error title=Replace the tweak::{message}")


def read_dylib(path: Path) -> bytes:
    if not path.is_file():
        fail(f"{path.name} wasn't built.")
    data = path.read_bytes()
    if data[:4] != MACHO_64:
        fail(f"{path.name} isn't a 64-bit Mach-O.")
    # Only the load command: NUL-terminated and padded, so a shorter path fits.
    size = 32 + int.from_bytes(data[20:24], "little")
    header = data[:size].replace(SUBSTRATE + b"\0", SUBSTRATE_RPATH.ljust(len(SUBSTRATE) + 1, b"\0"))
    if b"/Library/Frameworks/CydiaSubstrate" in header:
        fail(f"{path.name} still links CydiaSubstrate by an absolute path.")
    return header + data[size:]


def only(names: list[str], pattern: str, what: str) -> str:
    found = [name for name in names if re.fullmatch(pattern, name)]
    if len(found) != 1:
        fail(f"Expected one {what} in the app, found {len(found)}.")
    return found[0]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--built", required=True)
    args = parser.parse_args()
    ipa, built = Path(args.ipa).resolve(), Path(args.built)

    with zipfile.ZipFile(ipa) as archive:
        before = {i.filename: i.CRC for i in archive.infolist()}
    names = list(before)

    tweak = only(names, rf"{APP}/Frameworks/FacebookPlus\.dylib", "FacebookPlus.dylib")
    bridge = only(names, rf"{APP}/PlugIns/NotificationServiceExtension\.appex/FBPNotifyBridge\.dylib",
                  "FBPNotifyBridge.dylib")
    strings = only(names, rf"{APP}/FacebookPlus\.bundle/Base\.lproj/Localizable\.strings", "FacebookPlus.bundle")
    bundle = strings.removesuffix("Base.lproj/Localizable.strings")

    new = {tweak: read_dylib(built / "FacebookPlus.dylib"), bridge: read_dylib(built / "FBPNotifyBridge.dylib")}
    source = built / "FacebookPlus.bundle"
    if not (source / "Base.lproj/Localizable.strings").is_file():
        fail("The built FacebookPlus.bundle has no Base translations.")
    for path in sorted(source.rglob("*")):
        if path.is_file():
            new[bundle + path.relative_to(source).as_posix()] = path.read_bytes()

    with tempfile.TemporaryDirectory() as tmp:
        for name, data in new.items():
            copy = Path(tmp) / name
            copy.parent.mkdir(parents=True, exist_ok=True)
            copy.write_bytes(data)
            copy.chmod(0o755 if name.endswith(".dylib") else 0o644)
        subprocess.run(["zip", "-q", "-D", str(ipa), "-@"], cwd=tmp, check=True, text=True, input="\n".join(new) + "\n")

    with zipfile.ZipFile(ipa) as archive:
        after = {i.filename: i.CRC for i in archive.infolist()}
        if any(archive.read(name) != data for name, data in new.items()):
            fail("The IPA doesn't hold the new files.")
    if after.keys() != before.keys() | new.keys() or any(before[n] != after[n] for n in before if n not in new):
        fail("Something other than the tweak changed in the IPA.")
    changed = [n for n in new if n in before and before[n] != after[n]]
    print(f"Replaced {len(changed)} files and added {len(after) - len(before)}; "
          f"the other {len(before) - len(changed)} entries are unchanged.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
