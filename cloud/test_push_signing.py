"""Tests for signing with push.  python3 -m unittest discover -s cloud"""
from __future__ import annotations

import base64
import datetime as dt
import plistlib
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import asc_signing as a  # noqa: E402

NEXT_YEAR = (a.now_utc() + dt.timedelta(days=300)).isoformat()
APP = "com.example.plus"
PUSH_ENTS = {"aps-environment": "production", "com.apple.developer.usernotifications.communication": True,
             "com.apple.developer.usernotifications.time-sensitive": True, "get-task-allow": False}


class FakeApi:
    """Records writes; answers like App Store Connect."""

    def __init__(self, app_ids=(), caps=(), profile_ents=PUSH_ENTS):
        self.app_ids, self.caps, self.ents, self.writes = list(app_ids), list(caps), profile_ents, []

    def get_all(self, path):
        if "bundleIdCapabilities" in path:
            return [{"attributes": {"capabilityType": c}} for c in self.caps], []
        return [{"id": "id-" + i, "attributes": {"identifier": i}} for i in self.app_ids], []

    def request(self, method, path, body=None):
        self.writes.append((method, path, body))
        data = (body or {}).get("data", {})
        attrs = dict(data.get("attributes", {}))
        if data.get("type") == "profiles":
            raw = b"cms" + plistlib.dumps({"Entitlements": self.ents}) + b"cms"
            attrs.update(profileState="ACTIVE", uuid="u", expirationDate=NEXT_YEAR,
                         profileContent=base64.b64encode(raw).decode())
        return {"data": {"id": "new", "attributes": attrs}}


class PushAppId(unittest.TestCase):
    def test_registers_the_id_and_turns_on_push(self) -> None:
        api = FakeApi(app_ids=["*", APP + ".other"])
        self.assertEqual(a.ensure_push_app_id(api, APP, "Plus"), "new")
        self.assertEqual(api.writes[0][2]["data"]["attributes"]["identifier"], APP)
        self.assertEqual([w[2]["data"]["attributes"]["capabilityType"] for w in api.writes[1:]],
                         ["PUSH_NOTIFICATIONS"])

    def test_a_second_run_changes_nothing(self) -> None:
        api = FakeApi(app_ids=[APP], caps=["PUSH_NOTIFICATIONS"])
        self.assertEqual(a.ensure_push_app_id(api, APP, "Plus"), "id-" + APP)
        self.assertEqual(api.writes, [])


class PushProfile(unittest.TestCase):
    cert = a.Certificate("cert", b"", b"", None)

    def existing(self, ents, name="Push", state="ACTIVE"):
        raw = b"cms" + plistlib.dumps({"Entitlements": ents}) + b"cms"
        return a.ProfileInfo("old", name, "u", state, a.now_utc() + dt.timedelta(days=99), "bid", APP, ["d1"],
                             ["cert"], base64.b64encode(raw).decode())

    def ensure(self, api, profiles):
        return a.ensure_profile(api, self.cert, a.ProfileTarget(profiles, "bid", APP, ["d1"]), name="Push",
                                kind="IOS_APP_ADHOC", required=("aps-environment",))

    def test_makes_an_ad_hoc_profile(self) -> None:
        api = FakeApi()
        self.ensure(api, [])
        self.assertEqual(api.writes[0][2]["data"]["attributes"], {"name": "Push", "profileType": "IOS_APP_ADHOC"})

    def test_reuses_one_that_grants_push(self) -> None:
        api = FakeApi()
        self.assertEqual(self.ensure(api, [self.existing(PUSH_ENTS)]).asc_id, "old")
        self.assertEqual(api.writes, [])

    def test_replaces_one_apple_invalidated(self) -> None:
        # Switching another capability on at developer.apple.com does this.
        api = FakeApi()
        self.ensure(api, [self.existing(PUSH_ENTS, state="INVALID")])
        self.assertEqual([m for m, _, _ in api.writes], ["DELETE", "POST"])

    def test_replaces_one_made_before_push_was_on_and_leaves_others(self) -> None:
        api = FakeApi()
        self.ensure(api, [self.existing({}), self.existing({}, name="Someone else's")])
        self.assertEqual([(m, p) for m, p, _ in api.writes], [("DELETE", "/v1/profiles/old"), ("POST", "/v1/profiles")])

    def test_fails_when_apple_leaves_push_out(self) -> None:
        with self.assertRaisesRegex(a.SetupError, "aps-environment"):
            self.ensure(FakeApi(profile_ents={"get-task-allow": False}), [])


class DistributionCertificate(unittest.TestCase):
    def test_is_kept_apart_from_the_development_one(self) -> None:
        saved = []

        class Vault:
            def get(self, title):
                saved.append(("get", title))

            def save(self, title, fields, existing):
                saved.append(("save", title))

        class Api(FakeApi):
            def request(self, method, path, body=None):
                self.writes.append((method, path, body))
                return {"data": {"id": "c", "attributes": {"certificateContent": "", "expirationDate": NEXT_YEAR}}}

        api = Api()
        a.ensure_certificate(api, Vault(), kind="DISTRIBUTION", title=a.DIST_CERT_ITEM)
        self.assertEqual(saved, [("get", a.DIST_CERT_ITEM), ("save", a.DIST_CERT_ITEM)])
        self.assertNotEqual(a.DIST_CERT_ITEM, a.CERT_ITEM)
        self.assertEqual([w[0] for w in api.writes], ["POST"])
        self.assertEqual(api.writes[0][2]["data"]["attributes"]["certificateType"], "DISTRIBUTION")


if __name__ == "__main__":
    unittest.main()
