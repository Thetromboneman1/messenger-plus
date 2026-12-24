#!/usr/bin/env python3
"""Replace the tweak dylib that is already injected in an IPA, and nothing else.

    python3 cloud/replace_tweak.py --ipa unsigned.ipa --dylib FacebookPlus.dylib

The dylib must already be in Payload/*.app/Frameworks under the same name: the
app's load command stays as it is, so a new file would never be loaded.
"""
from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

MACHO_64 = b"\xcf\xfa\xed\xfe"


def fail(message: str) -> None:
    sys.exit(f"::error title=Replace the tweak::{message}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--dylib", required=True)
    args = parser.parse_args()
    ipa, dylib = Path(args.ipa).resolve(), Path(args.dylib)
    new = dylib.read_bytes()
    if new[:4] != MACHO_64:
        fail(f"{dylib.name} isn't a 64-bit Mach-O.")

    with zipfile.ZipFile(ipa) as archive:
        before = {i.filename: i.CRC for i in archive.infolist()}
    pattern = re.compile(rf"Payload/[^/]+\.app/Frameworks/{re.escape(dylib.name)}")
    targets = [name for name in before if pattern.fullmatch(name)]
    if len(targets) != 1:
        fail(f"Expected one {dylib.name} in the app's Frameworks, found {len(targets)}.")
    target = targets[0]

    with tempfile.TemporaryDirectory() as tmp:
        copy = Path(tmp) / target
        copy.parent.mkdir(parents=True)
        shutil.copyfile(dylib, copy)
        copy.chmod(0o755)
        subprocess.run(["zip", "-q", str(ipa), target], cwd=tmp, check=True)

    with zipfile.ZipFile(ipa) as archive:
        after = {i.filename: i.CRC for i in archive.infolist()}
        if archive.read(target) != new:
            fail("The IPA doesn't hold the new dylib.")
    if before.keys() != after.keys() or any(before[n] != after[n] for n in before if n != target):
        fail("Something other than the dylib changed in the IPA.")
    print(f"Replaced {target}; the other {len(after) - 1} entries are unchanged.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
