#!/usr/bin/env -S uv run --no-project --with pyjwt --with cryptography --with requests python3
"""Makes the App Store provisioning profile for one bundle id and installs it for Xcode (adapted from Doorbook).

scripts/testflight.sh signs by hand with one profile per bundle id (Config/ExportOptions.template.plist).
This registers the bundle id if new, makes an IOS_APP_STORE profile with the export's certificate,
and saves it where Xcode looks; an existing profile of that name is downloaded instead. Uses the
App Store Connect API key and the certificate's SHA-1 in ios/.env (ASC_KEY_ID, ASC_ISSUER_ID,
ASC_KEY_PATH, SIGNING_CERTIFICATE_SHA1). A bundle id starting with "." is taken after
HELM_BUNDLE_PREFIX from ios/Local.xcconfig, so the real prefix is never typed into a command.

    scripts/app-store-profile.py .helm "Helm App Store"
    scripts/app-store-profile.py .helm.widgets "Helm Widgets App Store"
    scripts/app-store-profile.py ... --env /path/to/.env
"""
import argparse
import base64
import hashlib
import sys
import time
from pathlib import Path

import jwt
import requests

API = "https://api.appstoreconnect.apple.com/v1"
IOS = Path(__file__).resolve().parent.parent
PROFILES = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"


def env(path):
    values = {}
    for line in Path(path).read_text().splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            name, value = line.split("=", 1)
            values[name.strip()] = value.strip()
    return values


def xcconfig_value(name):
    value = None
    for line in (IOS / "Local.xcconfig").read_text().splitlines():
        key, sep, rest = line.partition("=")
        if sep and key.strip() == name:
            value = rest.strip()
    if not value:
        sys.exit(f"error: {name} is missing from ios/Local.xcconfig")
    return value


def session(values):
    key = Path(values["ASC_KEY_PATH"]).expanduser().read_text()
    now = int(time.time())
    token = jwt.encode({"iss": values["ASC_ISSUER_ID"], "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"},
                       key, algorithm="ES256", headers={"kid": values["ASC_KEY_ID"]})
    s = requests.Session()
    s.headers["Authorization"] = f"Bearer {token}"
    return s


def call(s, method, path, **kwargs):
    r = s.request(method, API + path, timeout=30, **kwargs)
    if r.status_code >= 400:
        sys.exit(f"error: {method} {path}: {r.status_code} {r.text[:500]}")
    return r.json()


def bundle_id(s, identifier, name):
    found = call(s, "GET", "/bundleIds", params={"filter[identifier]": identifier})["data"]
    found = [b for b in found if b["attributes"]["identifier"] == identifier]
    if found:
        return found[0]["id"]
    body = {"data": {"type": "bundleIds", "attributes": {"identifier": identifier, "name": name, "platform": "IOS"}}}
    print(f"Registering {identifier}")
    return call(s, "POST", "/bundleIds", json=body)["data"]["id"]


def certificate(s, sha1):
    for cert in call(s, "GET", "/certificates", params={"limit": 200})["data"]:
        content = cert["attributes"].get("certificateContent")
        if content and hashlib.sha1(base64.b64decode(content)).hexdigest().upper() == sha1.upper():
            return cert["id"]
    sys.exit(f"error: no certificate with SHA-1 {sha1}")


def profile(s, name, bundle, cert):
    for p in call(s, "GET", "/profiles", params={"filter[name]": name})["data"]:
        if p["attributes"]["name"] == name and p["attributes"]["profileState"] == "ACTIVE":
            return p["attributes"]
    body = {"data": {"type": "profiles", "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
                     "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle}},
                                       "certificates": {"data": [{"type": "certificates", "id": cert}]}}}}
    print(f"Making profile {name}")
    return call(s, "POST", "/profiles", json=body)["data"]["attributes"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("identifier")
    parser.add_argument("name")
    parser.add_argument("--env", default=str(IOS / ".env"))
    args = parser.parse_args()
    values = env(args.env)
    identifier = args.identifier
    if identifier.startswith("."):
        identifier = xcconfig_value("HELM_BUNDLE_PREFIX") + identifier
    sha1 = values.get("SIGNING_CERTIFICATE_SHA1")
    if not sha1:
        sys.exit("error: SIGNING_CERTIFICATE_SHA1 is missing from .env")
    s = session(values)
    attributes = profile(s, args.name, bundle_id(s, identifier, args.name), certificate(s, sha1))
    PROFILES.mkdir(parents=True, exist_ok=True)
    out = PROFILES / f"{attributes['uuid']}.mobileprovision"
    out.write_bytes(base64.b64decode(attributes["profileContent"]))
    print(f"Installed {args.name} ({attributes['uuid']}), expires {attributes['expirationDate']}")


if __name__ == "__main__":
    main()
