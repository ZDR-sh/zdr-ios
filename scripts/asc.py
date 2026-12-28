#!/usr/bin/env python3
"""App Store Connect / TestFlight operations for ZDR.sh iOS.

Uses only the Python standard library, `openssl`, and an App Store Connect
API key (.p8). No secrets are stored in this repository.

Environment overrides:
  ASC_KEY_ID        API key ID (defaults to the ZDR.sh team key)
  ASC_ISSUER_ID     API issuer ID
  ASC_PRIVATE_KEY   Path to AuthKey_<key-id>.p8 (default: ~/.appstoreconnect/private_keys)
  ZDR_APP_APP_ID    Apple app ID (defaults to 6843836238)
  ZDR_EXTERNAL_GROUP_ID, ZDR_INTERNAL_GROUP_ID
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
import urllib.request
from pathlib import Path

KEY_ID = os.environ.get("ASC_KEY_ID", "2RZTU626SV")
ISSUER_ID = os.environ.get("ASC_ISSUER_ID", "9ff5e1ba-95c4-4b9b-9efb-96ead98d43b9")
KEY_PATH = Path(
    os.environ.get(
        "ASC_PRIVATE_KEY",
        str(Path.home() / ".appstoreconnect" / "private_keys" / f"AuthKey_{KEY_ID}.p8"),
    )
)
APP_ID = os.environ.get("ZDR_APP_APP_ID", "6843836238")
INTERNAL_GROUP_ID = os.environ.get("ZDR_INTERNAL_GROUP_ID", "00c7090b-7784-45cd-a1c2-48817a2f616a")
EXTERNAL_GROUP_ID = os.environ.get("ZDR_EXTERNAL_GROUP_ID", "f1870b49-6fbd-4f00-bd58-488ee6dbe7a6")
APP_VERSION = os.environ.get("ZDR_MARKETING_VERSION", "0.1.0")
API = "https://api.appstoreconnect.apple.com/v1"


class ASCError(RuntimeError):
    def __init__(self, message: str, status: int | None = None, body: str = ""):
        super().__init__(message)
        self.status = status
        self.body = body


def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def der_to_raw_rs(der: bytes, size: int = 32) -> bytes:
    """Convert an Open ECDSA DER signature into the raw R||S form for JWT ES256."""
    assert der[0] == 0x30
    index = 2 + (der[1] & 0x7F if der[1] & 0x80 else 0)
    assert der[index] == 0x02
    r_len = der[index + 1]
    r = der[index + 2 : index + 2 + r_len]
    index += 2 + r_len
    assert der[index] == 0x02
    s_len = der[index + 1]
    s = der[index + 2 : index + 2 + s_len]
    return r[-size:].rjust(size, b"\x00") + s[-size:].rjust(size, b"\x00")


def make_jwt() -> str:
    if not KEY_PATH.is_file():
        raise SystemExit(f"Missing API key at {KEY_PATH}. Set ASC_PRIVATE_KEY or ASC_KEY_ID.")
    now = int(time.time())
    header = b64url(
        json.dumps({"alg": "ES256", "kid": KEY_ID, "typ": "JWT"}, separators=(",", ":")).encode()
    )
    payload = b64url(
        json.dumps(
            {"iss": ISSUER_ID, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
            separators=(",", ":"),
        ).encode()
    )
    signing_input = f"{header}.{payload}".encode("ascii")
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", str(KEY_PATH)], input=signing_input, capture_output=True, check=True
    ).stdout
    return f"{header}.{payload}.{b64url(der_to_raw_rs(der))}"


def request(method: str, path: str, payload: dict | None = None) -> tuple[int, dict | list | str]:
    data = json.dumps(payload).encode() if payload is not None else None
    request = urllib.request.Request(
        f"{API}{path}",
        data=data,
        method=method,
        headers={"Authorization": f"Bearer {make_jwt()}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            raw = response.read()
            return response.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as error:
        body = error.read().decode("utf-8", "replace")
        return error.code, body
    except urllib.error.URLError as error:
        return 0, str(error)


def require(method: str, path: str, payload: dict | None = None) -> dict:
    status, body = request(method, path, payload)
    if status < 200 or status >= 300:
        raise ASCError(f"{method} {path} -> HTTP {status}: {body}" if isinstance(body, str) else str(body), status, str(body))
    return body if isinstance(body, dict) else {}


def builds(version: int | None = None, limit: int = 15) -> list[dict]:
    detail = "buildBetaDetail,betaBuildLocalizations,betaAppReviewSubmission"
    path = f"/builds?filter[app]={APP_ID}&include={detail}&sort=-uploadedDate&limit={limit}"
    response = require("GET", path)
    included = response.get("included", [])
    by_id = {f"{item.get('type')}:{item.get('id')}": item for item in included}
    rows = []
    for build in response.get("data", []):
        attrs = build.get("attributes", {})
        if version is not None and str(attrs.get("version")) != str(version):
            continue
        # A just-processed build can omit every relationship until beta detail
        # is created; JSON:API may return an explicit null there.
        rels = build.get("relationships") or {}
        detail_id = ((rels.get("buildBetaDetail") or {}).get("data") or {}).get("id")
        beta = by_id.get(f"buildBetaDetails:{detail_id}", {}).get("attributes", {})
        localization = next(
            (
                item.get("attributes", {})
                for item in included
                if item.get("type") == "betaBuildLocalizations"
                and ((item.get("relationships") or {}).get("build") or {}).get("data", {}).get("id") == build["id"]
            ),
            {},
        )
        review = next(
            (
                item.get("attributes", {})
                for item in included
                if item.get("type") == "betaAppReviewSubmissions"
                and ((item.get("relationships") or {}).get("build") or {}).get("data", {}).get("id") == build["id"]
            ),
            {},
        )
        rows.append(
            {
                "id": build["id"],
                "version": attrs.get("version"),
                "processingState": attrs.get("processingState"),
                "uploadedDate": attrs.get("uploadedDate"),
                "usesNonExemptEncryption": attrs.get("usesNonExemptEncryption"),
                "expired": attrs.get("expired"),
                "internalBuildState": beta.get("internalBuildState"),
                "externalBuildState": beta.get("externalBuildState"),
                "betaReviewState": review.get("betaReviewState"),
                "whatsNew": localization.get("whatsNew"),
            }
        )
    return rows


def find_build(version: int) -> dict:
    for build in builds(version=version, limit=20):
        if str(build["version"]) == str(version):
            if not build.get("betaReviewState"):
                status, response = request("GET", f"/builds/{build['id']}/betaAppReviewSubmission")
                if status == 200 and isinstance(response, dict):
                    build["betaReviewState"] = (response.get("data") or {}).get("attributes", {}).get("betaReviewState")
            return build
    raise SystemExit(f"No App Store Connect build found for CFBundleVersion {version}")


def cmd_builds(args: argparse.Namespace) -> int:
    rows = builds(version=args.version, limit=args.limit)
    if args.json:
        print(json.dumps(rows, indent=2))
        return 0
    if not rows:
        print("No builds found.")
        return 1
    for row in rows:
        print(
            f"Build {row['version']:>5} | {row['processingState']:12s} | review={row['betaReviewState'] or '-':30s} "
            f"| internal={row['internalBuildState'] or '-':20s} | external={row['externalBuildState'] or '-':30s} | {row['id']}"
        )
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    build = find_build(args.version)
    if args.json:
        print(json.dumps(build, indent=2))
    else:
        for key in ("id", "version", "processingState", "uploadedDate", "usesNonExemptEncryption"):
            print(f"{key}: {build.get(key)}")
        print("betaReviewState:", build.get("betaReviewState"))
        print("internalBuildState:", build.get("internalBuildState"))
        print("externalBuildState:", build.get("externalBuildState"))
    return 0 if (build["processingState"] == "VALID" and build.get("externalBuildState") == "IN_BETA_TESTING") else 2


def cmd_wait(args: argparse.Namespace) -> int:
    deadline = time.monotonic() + args.timeout
    last = None
    while time.monotonic() <= deadline:
        rows = builds(version=args.version, limit=20)
        if rows:
            row = rows[0]
            if args.mode == "testflight" and not row.get("betaReviewState"):
                status, response = request("GET", f"/builds/{row['id']}/betaAppReviewSubmission")
                if status == 200 and isinstance(response, dict):
                    row["betaReviewState"] = (response.get("data") or {}).get("attributes", {}).get("betaReviewState")
            state = f"{row['processingState']}/{row['betaReviewState']}/{row['internalBuildState']}/{row['externalBuildState']}"
            if args.mode == "processing":
                ok = row["processingState"] == "VALID"
            else:
                ok = (
                    row["processingState"] == "VALID"
                    and row["betaReviewState"] == "APPROVED"
                    and row["internalBuildState"] == "IN_BETA_TESTING"
                    and row["externalBuildState"] == "IN_BETA_TESTING"
                )
            if state != last:
                print(f"[{time.strftime('%H:%M:%S')}] build {args.version}: {state}", flush=True)
                last = state
            if ok:
                return 0
            if row["processingState"] in ("FAILED", "INVALID") or row["betaReviewState"] == "REJECTED":
                print(f"Build {args.version} failed: {state}", file=sys.stderr)
                return 1
        else:
            print(f"[{time.strftime('%H:%M:%S')}] waiting for Build {args.version} to appear in App Store Connect...", flush=True)
        if time.monotonic() > deadline:
            break
        time.sleep(args.interval)
    print(f"Timed out waiting for build {args.version} ({args.mode}).", file=sys.stderr)
    return 1


def paged(path: str) -> list[dict]:
    """Follow JSON:API `links.next` pagination for a collection endpoint."""
    items: list[dict] = []
    next_path: str | None = path
    while next_path:
        body = require("GET", next_path)
        items.extend(body.get("data", []))
        link = (body.get("links") or {}).get("next")
        if link and link.startswith(API):
            next_path = link[len(API):]
        else:
            next_path = None
    return items


def group_build_states(group_id: str) -> dict[str, str]:
    builds = paged(f"/betaGroups/{group_id}/builds?limit=200&fields[builds]=version,processingState,expired")
    states: dict[str, str] = {}
    for build in builds:
        attrs = build.get("attributes", {})
        version = attrs.get("version")
        if version is not None:
            states[str(version)] = attrs.get("processingState") or "-"
    return states


def cmd_public_link(args: argparse.Namespace) -> int:
    group = require("GET", f"/betaGroups/{EXTERNAL_GROUP_ID}")
    attrs = (group.get("data") or {}).get("attributes", {}) if isinstance(group, dict) else {}
    name = attrs.get("name") or "external beta group"
    link = attrs.get("publicLink")
    link_id = attrs.get("publicLinkId")
    enabled = attrs.get("publicLinkEnabled") is True
    ok = bool(link) and enabled

    if args.json:
        result = {
            "groupId": EXTERNAL_GROUP_ID,
            "name": name,
            "publicLink": link,
            "publicLinkId": link_id,
            "publicLinkEnabled": enabled,
        }
        if args.version is not None:
            result["externalBuilds"] = group_build_states(EXTERNAL_GROUP_ID)
            result["internalBuilds"] = group_build_states(INTERNAL_GROUP_ID)
        print(json.dumps(result, indent=2))
        if args.version is not None:
            ext = result["externalBuilds"]
            internal = result["internalBuilds"]
            ok = ok and str(args.version) in ext and str(args.version) in internal
        return 0 if ok else 2

    print(f"Group: {name} ({EXTERNAL_GROUP_ID})")
    print(f"Public link: {link or '(none)'}")
    print(f"Public link ID: {link_id or '-'}")
    print(f"Public link enabled: {enabled}")

    if args.version is not None:
        expected = "https://testflight.apple.com/join/mUumbqft"
        if link and link != expected:
            print(f"warning: expected {expected}, got {link}")
        external = group_build_states(EXTERNAL_GROUP_ID)
        internal = group_build_states(INTERNAL_GROUP_ID)
        ext_state = external.get(str(args.version))
        internal_state = internal.get(str(args.version))
        print(f"Build {args.version} in external {name}: {'yes (' + ext_state + ')' if ext_state else 'no'}")
        print(f"Build {args.version} in internal ZDR Internal Beta: {'yes (' + internal_state + ')' if internal_state else 'no'}")
        if ext_state is None or internal_state is None:
            ok = False

    print(f"Message: {'verified' if ok else 'NOT verified'}")
    return 0 if ok else 2


def cmd_publish(args: argparse.Namespace) -> int:
    build = find_build(args.version)
    build_id = build["id"]
    if build["processingState"] != "VALID":
        raise SystemExit(f"Build {args.version} is not VALID yet: {build['processingState']}")
    if args.whats_new_file:
        notes = Path(args.whats_new_file).read_text(encoding="utf-8").strip()
    else:
        notes = args.notes or ""
    if len(notes.encode("utf-8")) > 4000:
        raise SystemExit("TestFlight 'What to Test' notes exceed 4000 UTF-8 bytes.")
    if notes:
        status, response = request("GET", f"/builds/{build_id}/betaBuildLocalizations?limit=50")
        if status != 200 or not isinstance(response, dict):
            raise ASCError(f"Unable to read beta build localizations: HTTP {status}: {response}", status, str(response))
        localization = next((item for item in response.get("data", []) if item.get("attributes", {}).get("locale") == "en-US"), None)
        if localization:
            status, body = request(
                "PATCH",
                f"/betaBuildLocalizations/{localization['id']}",
                {"data": {"type": "betaBuildLocalizations", "id": localization["id"], "attributes": {"whatsNew": notes}}},
            )
        else:
            status, body = request(
                "POST",
                "/betaBuildLocalizations",
                {
                    "data": {
                        "type": "betaBuildLocalizations",
                        "attributes": {"locale": "en-US", "whatsNew": notes},
                        "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
                    }
                },
            )
        if status not in (200, 201, 204):
            raise ASCError(f"Unable to update what's new notes: HTTP {status}: {body}", status, str(body))
        print(f"✓ What to Test (en-US) updated for Build {args.version}")
    if not args.skip_external:
        # The group-side relationship is the one App Store Connect accepts for
        # adding a build (the build-side POST returns a spurious 404 even when
        # GET /builds/{id} and the new buildBetaDetail resolve).
        status, body = request(
            "POST",
            f"/betaGroups/{EXTERNAL_GROUP_ID}/relationships/builds",
            {"data": [{"type": "builds", "id": build_id}]},
        )
        if status not in (200, 201, 204, 409):
            raise ASCError(f"Unable to attach external beta group: HTTP {status}: {body}", status, str(body))
        print(f"✓ Build {args.version} attached to external ZDR Beta group (HTTP {status})")
    if not args.skip_review:
        # Check for an existing submission first: POST is not idempotent.
        status, response = request("GET", f"/builds/{build_id}/betaAppReviewSubmission")
        review_state = None
        if status == 200 and isinstance(response, dict):
            review_state = (response.get("data") or {}).get("attributes", {}).get("betaReviewState")
        if review_state is None:
            status, body = request(
                "POST",
                "/betaAppReviewSubmissions",
                {
                    "data": {
                        "type": "betaAppReviewSubmissions",
                        "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
                    }
                },
            )
            if status not in (200, 201, 409):
                raise ASCError(f"Unable to submit beta app review: HTTP {status}: {body}", status, str(body))
            print(f"✓ Beta App Review submitted for Build {args.version} (HTTP {status})")
        else:
            print(f"✓ Beta App Review already exists for Build {args.version}: {review_state}")
    print(f"App Store Connect: https://appstoreconnect.apple.com/app/{APP_ID}/testflight")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("builds", help="List recent TestFlight builds")
    p.add_argument("--version", type=int, help="Filter to a CFBundleVersion / build number")
    p.add_argument("--limit", type=int, default=15)
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_builds)

    p = sub.add_parser("status", help="Show TestFlight state for one build number")
    p.add_argument("--version", type=int, required=True)
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_status)

    p = sub.add_parser("wait", help="Wait for processing or TestFlight external-beta readiness")
    p.add_argument("--version", type=int, required=True)
    p.add_argument("--mode", choices=["processing", "testflight"], default="testflight", help="processing: wait for VALID only; testflight: wait for VALID + external IN_BETA_TESTING")
    p.add_argument("--timeout", type=int, default=1800)
    p.add_argument("--interval", type=int, default=15)
    p.set_defaults(func=cmd_wait)

    p = sub.add_parser("public-link", help="Print the external group's public TestFlight link and optionally verify build membership")
    p.add_argument("--version", type=int, help="Also verify this build number is in the external and internal groups")
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_public_link)

    p = sub.add_parser("publish", help="Set What to Test notes, attach external group, submit beta review")
    p.add_argument("--version", type=int, required=True)
    p.add_argument("--whats-new-file", help="UTF-8 file with App Store 'What to Test' notes")
    p.add_argument("--notes", help="Inline notes (used when no file)")
    p.add_argument("--skip-review", action="store_true")
    p.add_argument("--skip-external", action="store_true")
    p.set_defaults(func=cmd_publish)

    args = parser.parse_args()
    try:
        return args.func(args)
    except ASCError as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
