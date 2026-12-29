#!/usr/bin/env python3
"""Sign an IPA on Linux with rcodesign, inside-out (no Mac needed).

    python3 cloud/sign_linux.py --ipa in.ipa --signing-dir DIR --rcodesign PATH --out signed.ipa

Order: loose dylibs, frameworks, app extensions,
then the app. Only the app and its extensions get entitlements, taken from the
provisioning profile with the wildcard app ID made concrete.

--bundle-id and --name turn the IPA into a separate app that installs next to
the App Store one. That is the way to get notifications with this account's own
certificate: a wildcard app ID can't have push, and Meta only pushes to its own
app ID, so the App Store app has to stay installed to receive them. Apple won't
register Meta's ID to another account (409, "An App ID with Identifier
'com.facebook.Messenger' is not available"; tried 2026-12-29).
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


BUNDLE_ID = re.compile(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+")
DISPLAY_NAME = re.compile(r'((?<!\w)"?CFBundleDisplayName"?\s*=\s*)"(?:[^"\\]|\\.)*"', re.S)


def edit_plist(path: Path, changes: dict) -> None:
    raw = path.read_bytes()
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    path.write_bytes(plistlib.dumps({**plistlib.loads(raw), **changes}, fmt=fmt))


def rename_strings(path: Path, name: str) -> bool:
    """Set the app name in an InfoPlist.strings (a plist or "key" = "value"; text), if it has one."""
    raw = path.read_bytes()
    try:
        found = "CFBundleDisplayName" in plistlib.loads(raw)
    except plistlib.InvalidFileException:
        encoding = "utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8"
        text, count = DISPLAY_NAME.subn(lambda m: f'{m[1]}"{name}"', raw.decode(encoding))
        if count:
            path.write_bytes(text.encode(encoding))
        return bool(count)
    if found:
        edit_plist(path, {"CFBundleDisplayName": name})
    return found


def rename_app(app: Path, bundle_id: str, name: str | None) -> None:
    """Give the app its own bundle ID (and its extensions, whose IDs start with it) and name.

    Every other identifier stays: the app's code looks those up by their original names.
    """
    if not BUNDLE_ID.fullmatch(bundle_id):
        sys.exit("::error title=Sign::The new bundle ID isn't a valid explicit bundle ID.")
    if name and re.search(r'["\\\x00-\x1f]', name):
        sys.exit("::error title=Sign::The app name can't contain quotes, backslashes or control characters.")
    old = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
    changes = {}
    for appex in sorted((app / "PlugIns").glob("*.appex")):
        info = appex / "Info.plist"
        ext_id = plistlib.loads(info.read_bytes())["CFBundleIdentifier"]
        if not ext_id.startswith(old + "."):
            sys.exit(f"::error title=Sign::{appex.name}'s bundle ID doesn't start with the app's.")
        changes[info] = {"CFBundleIdentifier": bundle_id + ext_id[len(old):]}
    changes[app / "Info.plist"] = {"CFBundleIdentifier": bundle_id}
    if name:
        changes[app / "Info.plist"]["CFBundleDisplayName"] = name
    for path, values in changes.items():
        edit_plist(path, values)
    print(f"  separate app: {old} -> {bundle_id}", flush=True)
    if name:  # localized names win over Info.plist
        renamed = sum(rename_strings(f, name) for f in sorted(app.glob("*.lproj/InfoPlist.strings")))
        print(f"  named '{name}', also in {renamed} localization(s)", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--signing-dir", required=True)
    parser.add_argument("--rcodesign", default="rcodesign")
    parser.add_argument("--out", required=True)
    parser.add_argument("--bundle-id", default="", help="sign as a separate app with this bundle ID")
    parser.add_argument("--name", default="", help="home screen name of the separate app")
    args = parser.parse_args()
    if args.name and not args.bundle_id:
        parser.error("--name needs --bundle-id")
    sdir = Path(args.signing_dir)
    prov = sdir / "profile.mobileprovision"
    profile = profile_plist(prov)
    # Signing for push gives the app its own profile; the extensions keep the wildcard one.
    app_prov = sdir / "app.mobileprovision"
    if not app_prov.is_file():
        app_prov = prov
    app_profile = profile_plist(app_prov)
    print(f"  profile grants: {', '.join(sorted(app_profile['Entitlements']))}", flush=True)

    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        subprocess.run(["unzip", "-q", str(Path(args.ipa).resolve()), "-d", str(work)], check=True)
        app = next((work / "Payload").glob("*.app"))

        if args.bundle_id:
            rename_app(app, args.bundle_id, args.name or None)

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
            is_app = bundle == app
            shutil.copyfile(app_prov if is_app else prov, bundle / "embedded.mobileprovision")
            info = plistlib.loads((bundle / "Info.plist").read_bytes())
            sign(bundle, entitlements(app_profile if is_app else profile, info["CFBundleIdentifier"]))

        out = Path(args.out).resolve()
        out.unlink(missing_ok=True)
        subprocess.run(["zip", "-qry", "-1", str(out), "Payload"], cwd=work, check=True)
    with zipfile.ZipFile(out) as archive:
        print(f"Signed IPA: {len(archive.namelist())} entries, {out.stat().st_size / 1048576:.1f} MB.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
