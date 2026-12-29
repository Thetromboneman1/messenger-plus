#!/usr/bin/env python3
"""Ask Apple for an explicit app ID with push notifications, and report what it says.

    python3 cloud/push_app_id.py com.facebook.Messenger

Push needs an explicit app ID; the cloud profile's wildcard can't carry it.
Registers the ID if the account doesn't have it and turns push on. Never
changes or removes existing certificates, profiles or other app IDs.
"""
from __future__ import annotations

import collections
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from asc_signing import AscClient, SetupError, Vault, load_asc_key, log  # noqa: E402


def main() -> int:
    wanted = sys.argv[1]
    try:
        api = AscClient(load_asc_key(Vault("Apollo Cloud")))
        certs, _ = api.get_all("/v1/certificates?limit=200")
        types = collections.Counter(c["attributes"].get("certificateType") for c in certs)
        log("Certificates on the account: " + ", ".join(f"{n} {t}" for t, n in sorted(types.items())))
        ids, _ = api.get_all("/v1/bundleIds?limit=200")
        app_id = next((b for b in ids if b["attributes"]["identifier"].lower() == wanted.lower()), None)
        if app_id:
            log(f"App ID: {wanted} is already on this account.")
        else:
            app_id = api.request("POST", "/v1/bundleIds", {"data": {
                "type": "bundleIds",
                "attributes": {"identifier": wanted, "name": "Messenger Plus Push", "platform": "IOS"}}})["data"]
            log(f"App ID: Apple registered {wanted} to this account.")
        caps, _ = api.get_all(f"/v1/bundleIds/{app_id['id']}/bundleIdCapabilities")
        if any(c["attributes"].get("capabilityType") == "PUSH_NOTIFICATIONS" for c in caps):
            log("Push: already on.")
        else:
            api.request("POST", "/v1/bundleIdCapabilities", {"data": {
                "type": "bundleIdCapabilities", "attributes": {"capabilityType": "PUSH_NOTIFICATIONS"},
                "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": app_id["id"]}}}}})
            log("Push: turned on.")
    except SetupError as error:
        print(f"::error title=Push app ID::{error}", flush=True)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
