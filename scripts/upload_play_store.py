#!/usr/bin/env python3
"""
Uploads a signed Android App Bundle (.aab) to Google Play Console via the
Google Play Android Publisher v3 API using a service account JSON key.
Zero third-party Python dependencies (uses openssl + stdlib urllib).

Required env:
  PLAY_PACKAGE_NAME      Android applicationId (e.g. com.example.app)
Optional env:
  PLAY_SERVICE_ACCOUNT   Path to Play service account JSON (default ~/.android/play-publisher.json)

Usage:
  PLAY_PACKAGE_NAME=com.example.app upload_play_store.py <aab_path> [track=internal] [release_notes]
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

SCOPE = "https://www.googleapis.com/auth/androidpublisher"


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def get_access_token(sa: dict) -> str:
    now = int(time.time())
    header = b64url(json.dumps({"alg": "RS256", "typ": "JWT"}, separators=(",", ":")).encode())
    payload = b64url(json.dumps({
        "iss": sa["client_email"],
        "scope": SCOPE,
        "aud": sa["token_uri"],
        "iat": now,
        "exp": now + 3600,
    }, separators=(",", ":")).encode())
    signing_input = f"{header}.{payload}".encode("ascii")

    with tempfile.NamedTemporaryFile("w", delete=False) as kf:
        kf.write(sa["private_key"])
        key_file = kf.name
    try:
        sig = subprocess.check_output(
            ["openssl", "dgst", "-sha256", "-sign", key_file],
            input=signing_input,
        )
    finally:
        os.unlink(key_file)

    assertion = f"{header}.{payload}.{b64url(sig)}"
    body = urllib.parse.urlencode({
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "assertion": assertion,
    }).encode("ascii")
    req = urllib.request.Request(
        sa["token_uri"],
        data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read())["access_token"]


def api_req(
    url: str,
    token: str,
    method: str = "GET",
    body: bytes | None = None,
    content_type: str = "application/json",
    raise_on_error: bool = False,
) -> dict:
    headers = {"Authorization": f"Bearer {token}"}
    if body is not None:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        err_body = e.read().decode("utf-8", errors="replace")
        if raise_on_error:
            raise RuntimeError(f"HTTP {e.code} from {method} {url}:\n{err_body}") from e
        print(f"HTTP {e.code} from {method} {url}:\n{err_body}", file=sys.stderr)
        sys.exit(1)


def main() -> None:
    package_name = os.environ.get("PLAY_PACKAGE_NAME", "").strip()
    if not package_name:
        print("PLAY_PACKAGE_NAME env var is required", file=sys.stderr)
        sys.exit(2)

    if len(sys.argv) < 2:
        print("Usage: upload_play_store.py <aab_path> [track=internal] [release_notes]", file=sys.stderr)
        sys.exit(2)

    aab_path = sys.argv[1]
    track = sys.argv[2] if len(sys.argv) >= 3 else "internal"
    notes = sys.argv[3] if len(sys.argv) >= 4 else f"New {package_name} build"
    key_path = os.environ.get("PLAY_SERVICE_ACCOUNT", os.path.expanduser("~/.android/play-publisher.json"))

    if not os.path.exists(key_path):
        print(f"Missing service account JSON at {key_path}", file=sys.stderr)
        sys.exit(1)
    with open(key_path, "r", encoding="utf-8") as f:
        sa = json.load(f)

    print(f"==> Authenticating as {sa['client_email']}...")
    token = get_access_token(sa)

    base = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{package_name}"
    upload_base = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{package_name}"

    print(f"==> Creating Google Play edit for {package_name}...")
    edit = api_req(f"{base}/edits", token, method="POST", body=b"{}")
    edit_id = edit["id"]

    print(f"==> Uploading {aab_path} ({os.path.getsize(aab_path) / (1024 * 1024):.1f} MB)...")
    with open(aab_path, "rb") as f:
        aab_bytes = f.read()
    bundle = api_req(
        f"{upload_base}/edits/{edit_id}/bundles?uploadType=media",
        token,
        method="POST",
        body=aab_bytes,
        content_type="application/octet-stream",
    )
    version_code = bundle["versionCode"]
    print(f"==> Uploaded bundle versionCode={version_code}")

    def set_track_and_commit(status: str, raise_on_error: bool = False) -> None:
        print(f"==> Assigning versionCode {version_code} to track '{track}' (status={status})...")
        track_payload = {
            "track": track,
            "releases": [{
                "status": status,
                "versionCodes": [str(version_code)],
                "releaseNotes": [{"language": "en-US", "text": notes[:500]}],
            }],
        }
        api_req(
            f"{base}/edits/{edit_id}/tracks/{track}",
            token,
            method="PUT",
            body=json.dumps(track_payload).encode("utf-8"),
            raise_on_error=raise_on_error,
        )
        print("==> Committing edit...")
        api_req(
            f"{base}/edits/{edit_id}:commit",
            token,
            method="POST",
            body=b"",
            raise_on_error=raise_on_error,
        )

    final_status = "completed"
    try:
        set_track_and_commit("completed", raise_on_error=True)
    except RuntimeError as err:
        if "Only releases with status draft may be created on draft app" in str(err):
            print(
                f"==> App is still in draft state on Google Play; falling back to 'draft' release on track '{track}'.",
                file=sys.stderr,
            )
            final_status = "draft"
            set_track_and_commit("draft", raise_on_error=False)
        else:
            print(str(err), file=sys.stderr)
            sys.exit(1)

    if final_status == "draft":
        print(
            f"==> Uploaded {package_name} (versionCode {version_code}) as a DRAFT release on Google Play '{track}' track! "
            "Open Google Play Console to finish setup and roll out the first release."
        )
    else:
        print(f"==> Successfully published {package_name} (versionCode {version_code}) to Google Play '{track}' track!")


if __name__ == "__main__":
    main()
