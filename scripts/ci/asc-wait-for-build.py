#!/usr/bin/env python3
"""Waits until an uploaded build can be installed from TestFlight.

Polls the App Store Connect API until the build with CFBundleVersion --build for --platform has
finished processing (processingState VALID) and is out to testers: its internal beta state is
IN_BETA_TESTING, or it is ready for beta testing and already in a TestFlight group. Then it
writes the marketing version and the app's numeric App Store ID to $GITHUB_OUTPUT.

Exits 1 if processing fails or --timeout minutes pass first.

Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (path to the .p8 file).
Uses only the Python standard library and the openssl command line tool.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
PLATFORMS = {"tvos": "TV_OS", "ios": "IOS", "macos": "MAC_OS"}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(der: bytes) -> bytes:
    """ECDSA signature: DER SEQUENCE { INTEGER r, INTEGER s } -> 64 bytes r || s (JWS ES256)."""
    def read_len(buf, i):
        length = buf[i]
        i += 1
        if length & 0x80:
            n = length & 0x7F
            length = int.from_bytes(buf[i:i + n], "big")
            i += n
        return length, i

    assert der[0] == 0x30, "not a DER sequence"
    _, i = read_len(der, 1)
    parts = []
    for _ in range(2):
        assert der[i] == 0x02, "not a DER integer"
        length, i = read_len(der, i + 1)
        parts.append(der[i:i + length].lstrip(b"\x00").rjust(32, b"\x00"))
        i += length
    return parts[0] + parts[1]


def make_token() -> str:
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    now = int(time.time())
    payload = {
        "iss": os.environ["ASC_ISSUER_ID"],
        "iat": now,
        "exp": now + 15 * 60,
        "aud": "appstoreconnect-v1",
    }
    signing_input = f"{b64url(json.dumps(header).encode())}.{b64url(json.dumps(payload).encode())}"
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_KEY_PATH"]],
        input=signing_input.encode(),
        capture_output=True,
        check=True,
    ).stdout
    return f"{signing_input}.{b64url(der_to_raw(der))}"


def get(path: str, params: dict | None = None) -> dict:
    url = f"{API}{path}"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {make_token()}"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


def find_app_id(bundle_id: str) -> str:
    apps = get("/apps", {"filter[bundleId]": bundle_id, "fields[apps]": "bundleId"})["data"]
    for app in apps:
        if app["attributes"]["bundleId"] == bundle_id:
            return app["id"]
    sys.exit(f"::error::No App Store Connect app with bundle ID {bundle_id}")


def find_build(app_id: str, platform: str, build: str):
    response = get("/builds", {
        "filter[app]": app_id,
        "filter[version]": build,
        "filter[preReleaseVersion.platform]": platform,
        "include": "preReleaseVersion,buildBetaDetail",
        "fields[builds]": "version,processingState,expired,preReleaseVersion,buildBetaDetail",
        "fields[preReleaseVersions]": "version,platform",
        "fields[buildBetaDetails]": "internalBuildState",
        "limit": "5",
    })
    builds = [b for b in response.get("data", []) if b["attributes"].get("version") == build]
    if not builds:
        return None
    found = builds[0]
    included = {(i["type"], i["id"]): i for i in response.get("included", [])}

    def related(name):
        data = (found.get("relationships", {}).get(name) or {}).get("data")
        return included.get((data["type"], data["id"])) if data else None

    pre_release = related("preReleaseVersion")
    beta_detail = related("buildBetaDetail")
    return {
        "id": found["id"],
        "processing": found["attributes"].get("processingState"),
        "expired": found["attributes"].get("expired"),
        "version": pre_release["attributes"]["version"] if pre_release else None,
        "internal": beta_detail["attributes"].get("internalBuildState") if beta_detail else None,
    }


def in_beta_group(build_id: str) -> bool:
    return bool(get(f"/builds/{build_id}/betaGroups", {"fields[betaGroups]": "name"}).get("data"))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--platform", required=True, choices=sorted(PLATFORMS))
    parser.add_argument("--build", required=True, help="CFBundleVersion of the uploaded build")
    parser.add_argument("--bundle-id", default="com.lukesanabria.Unwatched")
    parser.add_argument("--timeout", type=int, default=75, help="minutes")
    parser.add_argument("--interval", type=int, default=60, help="seconds between checks")
    args = parser.parse_args()

    platform = PLATFORMS[args.platform]
    deadline = time.time() + args.timeout * 60
    app_id = None
    last = None
    while True:
        try:
            app_id = app_id or find_app_id(args.bundle_id)
            info = find_build(app_id, platform, args.build)
        except (urllib.error.URLError, TimeoutError) as error:
            detail = error.read().decode(errors="replace")[:500] if isinstance(error, urllib.error.HTTPError) else ""
            print(f"App Store Connect request failed, retrying: {error} {detail}")
            info = last

        state = None
        if info:
            state = (info["processing"], info["internal"])
            if state != (last or {}).get("state"):
                print(f"Build {args.build} ({args.platform}): processing {info['processing']}, "
                      f"TestFlight {info['internal']}", flush=True)
            info["state"] = state
            last = info
            if info["processing"] in ("FAILED", "INVALID"):
                sys.exit(f"::error::Apple rejected build {args.build} ({info['processing']})")
            if info["processing"] == "VALID" and not info["expired"]:
                if info["internal"] == "IN_BETA_TESTING":
                    break
                if info["internal"] == "READY_FOR_BETA_TESTING" and in_beta_group(info["id"]):
                    break
        elif last is None:
            print(f"Build {args.build} ({args.platform}) is not in App Store Connect yet", flush=True)

        if time.time() > deadline:
            sys.exit(
                f"::error::Build {args.build} ({args.platform}) wasn't installable after "
                f"{args.timeout} minutes (last state: {state}). If it's processed but not in a "
                "TestFlight group, turn on automatic distribution for the internal group, then "
                "re-run this job."
            )
        time.sleep(args.interval)

    print(f"Build {args.build} ({args.platform}) version {last['version']} is in TestFlight")
    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a") as f:
            f.write(f"version={last['version'] or ''}\n")
            f.write(f"app_id={app_id}\n")


if __name__ == "__main__":
    main()
