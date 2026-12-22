#!/usr/bin/env python3
"""Sign an IPA on Linux with rcodesign, inside-out (no Mac needed).

    python3 cloud/sign_linux.py --ipa in.ipa --signing-dir DIR --rcodesign PATH --out signed.ipa

Order: loose dylibs, frameworks, app extensions,
then the app. Only the app and its extensions get entitlements, taken from the
provisioning profile with the wildcard app ID made concrete.
"""
from __future__ import annotations

import argparse
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path


def profile_plist(path: Path) -> dict:
    raw = path.read_bytes()  # CMS wraps the plist unencrypted
    match = re.search(rb"<\?xml.*?</plist>", raw, re.S)
    if not match:
        sys.exit("::error title=Sign::The provisioning profile has no plist in it.")
    return plistlib.loads(match.group(0))


def entitlements(profile: dict, bundle_id: str) -> dict:
    ents = dict(profile["Entitlements"])
    team = ents.get("com.apple.developer.team-identifier") or profile["TeamIdentifier"][0]
    ents["application-identifier"] = f"{team}.{bundle_id}"
    return ents


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--signing-dir", required=True)
    parser.add_argument("--rcodesign", default="rcodesign")
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    sdir = Path(args.signing_dir)
    prov = sdir / "profile.mobileprovision"
    profile = profile_plist(prov)

    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        subprocess.run(["unzip", "-q", str(Path(args.ipa).resolve()), "-d", str(work)], check=True)
        app = next((work / "Payload").glob("*.app"))

        def sign(target: Path, ents: dict | None = None) -> None:
            cmd = [args.rcodesign, "sign", "--p12-file", str(sdir / "signing.p12"),
                   "--p12-password-file", str(sdir / "signing.p12.password"), "--timestamp-url", "none", "--shallow"]
            if ents is not None:
                ent_file = work / "entitlements.plist"
                ent_file.write_bytes(plistlib.dumps(ents))
                cmd += ["--entitlements-xml-file", str(ent_file)]
            result = subprocess.run([*cmd, str(target)], capture_output=True, text=True)
            if result.returncode:
                print(result.stderr[-1500:], flush=True)
                sys.exit(f"::error title=Sign::Could not sign {target.relative_to(app.parent)}.")
            print(f"  signed {target.relative_to(app.parent)}", flush=True)

        for dylib in sorted(app.rglob("*.dylib")):
            sign(dylib)
        for framework in sorted(app.rglob("*.framework"), key=lambda p: -len(p.parts)):
            sign(framework)
        for bundle in [*sorted((app / "PlugIns").glob("*.appex")), app]:
            shutil.copyfile(prov, bundle / "embedded.mobileprovision")
            info = plistlib.loads((bundle / "Info.plist").read_bytes())
            sign(bundle, entitlements(profile, info["CFBundleIdentifier"]))

        out = Path(args.out).resolve()
        out.unlink(missing_ok=True)
        subprocess.run(["zip", "-qry", "-1", str(out), "Payload"], cwd=work, check=True)
    with zipfile.ZipFile(out) as archive:
        print(f"Signed IPA: {len(archive.namelist())} entries, {out.stat().st_size / 1048576:.1f} MB.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
