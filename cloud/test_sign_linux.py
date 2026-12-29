"""Tests for signing an IPA as a separate app.  python3 -m unittest discover -s cloud"""
from __future__ import annotations

import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sign_linux import rename_app  # noqa: E402

OLD, NEW = "com.facebook.Messenger", "com.example.plus"


class RenameApp(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = Path(tmp.name) / "Messenger.app"
        self.write("Info.plist", {"CFBundleIdentifier": OLD, "CFBundleDisplayName": "Messenger",
                                  "BGTaskSchedulerPermittedIdentifiers": [OLD + ".refresh"]}, plistlib.FMT_BINARY)
        self.write("PlugIns/Share.appex/Info.plist", {"CFBundleIdentifier": OLD + ".Share"})
        self.write("Frameworks/Core.framework/Info.plist", {"CFBundleIdentifier": "com.facebook.Core"})
        self.write("en.lproj/InfoPlist.strings", {"CFBundleDisplayName": "Messenger", "Other": "kept"})
        self.write("fr.lproj/InfoPlist.strings", {"Other": "kept"})

    def write(self, rel: str, value: dict, fmt=plistlib.FMT_XML) -> None:
        path = self.app / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(plistlib.dumps(value, fmt=fmt))

    def read(self, rel: str) -> dict:
        return plistlib.loads((self.app / rel).read_bytes())

    def test_app_and_extensions_move_to_the_new_id(self) -> None:
        rename_app(self.app, NEW, None)
        self.assertEqual(self.read("Info.plist")["CFBundleIdentifier"], NEW)
        self.assertEqual(self.read("PlugIns/Share.appex/Info.plist")["CFBundleIdentifier"], NEW + ".Share")
        self.assertEqual(self.read("Info.plist")["CFBundleDisplayName"], "Messenger")

    def test_everything_else_is_kept(self) -> None:
        # Messenger's code asks for its background tasks by their original names.
        rename_app(self.app, NEW, None)
        self.assertEqual(self.read("Info.plist")["BGTaskSchedulerPermittedIdentifiers"], [OLD + ".refresh"])
        self.assertEqual(self.read("Frameworks/Core.framework/Info.plist")["CFBundleIdentifier"], "com.facebook.Core")
        self.assertTrue((self.app / "Info.plist").read_bytes().startswith(b"bplist00"))

    def test_name_changes_in_every_language(self) -> None:
        rename_app(self.app, NEW, "Messenger Plus")
        self.assertEqual(self.read("Info.plist")["CFBundleDisplayName"], "Messenger Plus")
        self.assertEqual(self.read("en.lproj/InfoPlist.strings"),
                         {"CFBundleDisplayName": "Messenger Plus", "Other": "kept"})
        self.assertEqual(self.read("fr.lproj/InfoPlist.strings"), {"Other": "kept"})

    def test_refuses_an_extension_outside_the_app_id(self) -> None:
        # iOS won't install an extension whose ID doesn't start with the app's.
        self.write("PlugIns/Odd.appex/Info.plist", {"CFBundleIdentifier": "com.other.Odd"})
        with self.assertRaises(SystemExit):
            rename_app(self.app, NEW, None)

    def test_refuses_a_malformed_id(self) -> None:
        for bad in ("nodots", "com.example.*", "com..x", "com.exa mple.x"):
            with self.subTest(bad), self.assertRaises(SystemExit):
                rename_app(self.app, bad, None)


if __name__ == "__main__":
    unittest.main()
