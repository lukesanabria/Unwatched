#!/usr/bin/env python3
"""Publishes the newest installable TestFlight build to version.json on the app-version branch.

The apps read https://raw.githubusercontent.com/<repo>/app-version/version.json and show the
"update WuTube" screen when their CFBundleVersion is lower than their platform's "build":

    {
      "tvos":  {"build": 42, "version": "1.2.3", "message": null, "minimumBuild": 40,
                "appStoreId": "1234567890", "published": "2026-12-21T10:00:00Z"},
      "ios":   {...},
      "macos": {...}
    }

Writes through the GitHub contents API with the workflow's GITHUB_TOKEN (needs
`permissions: contents: write`). Commits made with GITHUB_TOKEN don't start other workflows, and
the branch has no app code, so nothing gets built. The update is a compare-and-swap on the
file's blob SHA, retried when the tvOS and iOS/macOS workflows publish at the same moment.

Environment: GITHUB_TOKEN, GITHUB_REPOSITORY.
"""

from __future__ import annotations

import argparse
import base64
import datetime
import json
import os
import sys
import time
import urllib.error
import urllib.request

BRANCH = "app-version"
PATH = "version.json"


def api(method: str, path: str, body: dict | None = None):
    url = f"https://api.github.com/repos/{os.environ['GITHUB_REPOSITORY']}{path}"
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {os.environ['GITHUB_TOKEN']}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "Content-Type": "application/json",
    })
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


def create_branch(content: str, message: str) -> None:
    """Creates the app-version branch as an orphan holding only version.json."""
    blob = api("POST", "/git/blobs", {"content": content, "encoding": "utf-8"})
    tree = api("POST", "/git/trees", {"tree": [
        {"path": PATH, "mode": "100644", "type": "blob", "sha": blob["sha"]},
    ]})
    commit = api("POST", "/git/commits", {"message": message, "tree": tree["sha"], "parents": []})
    api("POST", "/git/refs", {"ref": f"refs/heads/{BRANCH}", "sha": commit["sha"]})


def read_current():
    """Returns (data, blob sha), or (None, None) when the branch doesn't exist yet."""
    try:
        current = api("GET", f"/contents/{PATH}?ref={BRANCH}")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None, None
        raise
    return json.loads(base64.b64decode(current["content"]) or b"{}"), current["sha"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--platform", required=True, choices=["tvos", "ios", "macos"])
    parser.add_argument("--build", required=True, type=int)
    parser.add_argument("--version", default="")
    parser.add_argument("--app-id", default="")
    parser.add_argument("--message", default="")
    parser.add_argument("--required", default="false", help="true: older builds must update")
    args = parser.parse_args()
    required = args.required.lower() == "true"

    for attempt in range(1, 8):
        data, sha = read_current()
        data = data or {}
        previous = data.get(args.platform) or {}
        if int(previous.get("build") or 0) >= args.build:
            print(f"version.json already has {args.platform} build {previous.get('build')}; "
                  f"not going back to {args.build}")
            return

        minimum = int(previous.get("minimumBuild") or 0)
        entry = {
            "build": args.build,
            "version": args.version or None,
            "message": args.message.strip() or None,
            "minimumBuild": args.build if required else (minimum or None),
            "appStoreId": args.app_id or previous.get("appStoreId"),
            "published": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        }
        data[args.platform] = entry
        content = json.dumps(data, indent=2, sort_keys=True) + "\n"
        message = f"{args.platform} build {args.build} ({args.version or '?'}) is in TestFlight"

        try:
            if sha is None:
                create_branch(content, message)
            else:
                api("PUT", f"/contents/{PATH}", {
                    "message": message,
                    "content": base64.b64encode(content.encode()).decode(),
                    "sha": sha,
                    "branch": BRANCH,
                })
        except urllib.error.HTTPError as error:
            # 409/422: someone else published in between (stale sha, or the branch now exists)
            if error.code in (409, 422) and attempt < 7:
                print(f"Conflict publishing (HTTP {error.code}), retrying")
                time.sleep(2 * attempt)
                continue
            sys.exit(f"::error::Publishing version.json failed: HTTP {error.code} "
                     f"{error.read().decode(errors='replace')[:500]}")

        print(f"Published {args.platform}: {json.dumps(entry)}")
        summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary:
            with open(summary, "a") as f:
                note = " Older builds must update." if required else ""
                f.write(f"Published {args.platform} build {args.build} to `{BRANCH}/{PATH}`: "
                        f"WuTube on older builds now shows the update screen.{note}\n")
        return

    sys.exit("::error::Gave up publishing version.json after repeated conflicts")


if __name__ == "__main__":
    main()
