#!/usr/bin/env python3
"""Prune orphaned 'Created via API' Apple Development certificates via App Store Connect API.

When Xcode runs `xcodebuild archive -allowProvisioningUpdates` on an ephemeral CI runner
with an empty keychain, Apple mints a new `Apple Development: Created via API` certificate
whose private key is discarded when the runner shuts down. Left unpruned, these orphaned
certificates eventually hit Apple's account certificate cap and block all iOS archives.

Modes:
  prune-stale  Revoke orphaned 'Created via API' development certs older than
               --keep-recent-minutes (default 10) and optionally write the remaining
               API dev cert IDs to --snapshot-out.
  cleanup-new  Compare current 'Created via API' development certs against --snapshot-in
               and revoke any new ones created during this job.

Only touches certificates with:
  - certificateType in (DEVELOPMENT, IOS_DEVELOPMENT)
  - 'Created via API' in name or displayName
Never touches personal developer certs or distribution certs.
"""

from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ASC_BASE = "https://api.appstoreconnect.apple.com"
DEV_CERT_TYPES = {"DEVELOPMENT", "IOS_DEVELOPMENT"}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_ecdsa_sig_to_raw(der: bytes, size: int = 32) -> bytes:
    """Convert ASN.1 DER ECDSA signature (SEQUENCE { r INTEGER, s INTEGER }) to r||s."""
    idx = 0
    if idx >= len(der) or der[idx] != 0x30:
        raise ValueError("Invalid DER signature: expected SEQUENCE")
    idx += 1
    seq_len = der[idx]
    idx += 1
    if seq_len & 0x80:
        nbytes = seq_len & 0x7F
        idx += nbytes

    def read_int(pos: int) -> tuple[bytes, int]:
        if pos >= len(der) or der[pos] != 0x02:
            raise ValueError("Invalid DER signature: expected INTEGER")
        pos += 1
        length = der[pos]
        pos += 1
        if length & 0x80:
            nbytes = length & 0x7F
            length = int.from_bytes(der[pos : pos + nbytes], "big")
            pos += nbytes
        val = der[pos : pos + length]
        pos += length
        val = val.lstrip(b"\x00")
        if len(val) > size:
            raise ValueError(f"ECDSA integer too large: {len(val)} > {size}")
        return val.rjust(size, b"\x00"), pos

    r, idx = read_int(idx)
    s, idx = read_int(idx)
    return r + s


def make_asc_jwt(key_path: str, key_id: str, issuer_id: str) -> str:
    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {
        "iss": issuer_id,
        "iat": now - 30,
        "exp": now + 15 * 60,
        "aud": "appstoreconnect-v1",
    }
    signing_input = (
        f"{b64url(json.dumps(header, separators=(',', ':')).encode('utf-8'))}."
        f"{b64url(json.dumps(payload, separators=(',', ':')).encode('utf-8'))}"
    )
    proc = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing_input.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    raw_sig = der_ecdsa_sig_to_raw(proc.stdout, 32)
    return f"{signing_input}.{b64url(raw_sig)}"


def asc_request(method: str, url: str, token: str) -> tuple[int, dict | None, str]:
    req = urllib.request.Request(
        url,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            raw = resp.read()
            if not raw:
                return resp.status, None, ""
            return resp.status, json.loads(raw.decode("utf-8")), ""
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        return e.code, None, body


def parse_cert_not_before(cert_content_b64: str) -> dt.datetime | None:
    if not cert_content_b64:
        return None
    try:
        der = base64.b64decode(cert_content_b64)
        proc = subprocess.run(
            ["openssl", "x509", "-inform", "DER", "-noout", "-startdate"],
            input=der,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
        )
        # Format: notBefore=Dec 20 17:38:42 2026 GMT
        line = proc.stdout.decode("utf-8").strip()
        if not line.startswith("notBefore="):
            return None
        ts = line.split("=", 1)[1].strip()
        return dt.datetime.strptime(ts, "%b %d %H:%M:%S %Y %Z").replace(tzinfo=dt.timezone.utc)
    except Exception:
        return None


def parse_iso_utc(s: str) -> dt.datetime | None:
    if not s:
        return None
    try:
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        return dt.datetime.fromisoformat(s).astimezone(dt.timezone.utc)
    except Exception:
        return None


def is_ephemeral_api_dev_cert(cert: dict) -> bool:
    attrs = cert.get("attributes") or {}
    ctype = attrs.get("certificateType") or ""
    if ctype not in DEV_CERT_TYPES:
        return False
    name = attrs.get("name") or ""
    display_name = attrs.get("displayName") or ""
    return ("Created via API" in name) or ("Created via API" in display_name)


def list_api_dev_certs(token: str) -> tuple[bool, list[dict]]:
    url = f"{ASC_BASE}/v1/certificates?filter[certificateType]=DEVELOPMENT,IOS_DEVELOPMENT&limit=200"
    results: list[dict] = []
    all_dev: list[dict] = []
    while url:
        status, data, err_body = asc_request("GET", url, token)
        if status == 403 or status == 401:
            print(
                f"::warning::App Store Connect API key cannot list certificates (HTTP {status}); skipping cert pruning.",
                file=sys.stderr,
            )
            return False, []
        if status < 200 or status >= 300 or not isinstance(data, dict):
            print(
                f"::warning::Failed to list App Store Connect certificates (HTTP {status}): {err_body[:300]}",
                file=sys.stderr,
            )
            return False, []
        for item in data.get("data") or []:
            all_dev.append(item)
            if is_ephemeral_api_dev_cert(item):
                results.append(item)
        url = (data.get("links") or {}).get("next") or ""
    if not results and all_dev:
        summary = ", ".join(
            f"{(c.get('attributes') or {}).get('certificateType')}:{(c.get('attributes') or {}).get('displayName') or (c.get('attributes') or {}).get('name')}"
            for c in all_dev[:10]
        )
        print(f"Found {len(all_dev)} dev cert(s), none matched 'Created via API' (sample: {summary})")
    return True, results


def cert_created_at(cert: dict) -> dt.datetime | None:
    attrs = cert.get("attributes") or {}
    nb = parse_cert_not_before(attrs.get("certificateContent") or "")
    if nb is not None:
        return nb
    exp = parse_iso_utc(attrs.get("expirationDate") or "")
    if exp is not None:
        return exp - dt.timedelta(days=365)
    return None


def revoke_cert(token: str, cert_id: str, label: str) -> bool:
    status, _, err_body = asc_request("DELETE", f"{ASC_BASE}/v1/certificates/{cert_id}", token)
    if status in (200, 204):
        print(f"Revoked orphaned API dev certificate {cert_id} ({label})")
        return True
    if status == 404:
        print(f"Certificate {cert_id} already revoked")
        return True
    print(
        f"::warning::Failed to revoke certificate {cert_id} (HTTP {status}): {err_body[:300]}",
        file=sys.stderr,
    )
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_prune = sub.add_parser("prune-stale")
    p_prune.add_argument("--keep-recent-minutes", type=int, default=10)
    p_prune.add_argument("--max-recent-keep", type=int, default=2)
    p_prune.add_argument("--snapshot-out", default="")

    p_clean = sub.add_parser("cleanup-new")
    p_clean.add_argument("--snapshot-in", required=True)

    args = parser.parse_args()

    key_path = os.environ.get("ASC_KEY_PATH", "")
    key_id = os.environ.get("APP_STORE_CONNECT_API_KEY_ID", "")
    issuer_id = os.environ.get("APP_STORE_CONNECT_ISSUER_ID", "")
    if not (key_path and os.path.isfile(key_path) and key_id and issuer_id):
        print("ASC credentials not present; skipping certificate pruning.")
        return 0

    try:
        token = make_asc_jwt(key_path, key_id, issuer_id)
    except Exception as exc:
        print(f"::warning::Could not sign App Store Connect JWT: {exc}", file=sys.stderr)
        return 0

    ok, certs = list_api_dev_certs(token)
    if not ok:
        return 0

    if args.cmd == "prune-stale":
        now = dt.datetime.now(dt.timezone.utc)
        cutoff = now - dt.timedelta(minutes=args.keep_recent_minutes)
        recent: list[tuple[dt.datetime, dict]] = []
        to_revoke: list[dict] = []

        for c in certs:
            created = cert_created_at(c)
            if created is None or created <= cutoff:
                to_revoke.append(c)
            else:
                recent.append((created, c))

        # Keep at most --max-recent-keep recent certs (for concurrent CI runs) so we don't hit the cap.
        recent.sort(key=lambda item: item[0], reverse=True)
        if len(recent) > args.max_recent_keep:
            for _, c in recent[args.max_recent_keep :]:
                to_revoke.append(c)
            recent = recent[: args.max_recent_keep]

        revoked_ids: set[str] = set()
        for c in to_revoke:
            cid = c.get("id", "")
            attrs = c.get("attributes") or {}
            label = f"{attrs.get('certificateType', '')} {attrs.get('displayName') or attrs.get('name', '')}"
            if cid and revoke_cert(token, cid, label):
                revoked_ids.add(cid)

        remaining_ids = [c.get("id", "") for c in certs if c.get("id") and c.get("id") not in revoked_ids]
        print(f"API dev certificates: found={len(certs)}, revoked={len(revoked_ids)}, remaining={len(remaining_ids)}")
        if args.snapshot_out:
            with open(args.snapshot_out, "w", encoding="utf-8") as f:
                json.dump(remaining_ids, f)
        return 0

    if args.cmd == "cleanup-new":
        if not os.path.isfile(args.snapshot_in):
            print("No pre-archive certificate snapshot found; skipping cleanup.")
            return 0
        with open(args.snapshot_in, "r", encoding="utf-8") as f:
            before_ids = set(json.load(f))
        revoked = 0
        for c in certs:
            cid = c.get("id", "")
            if cid and cid not in before_ids:
                attrs = c.get("attributes") or {}
                label = f"{attrs.get('certificateType', '')} {attrs.get('displayName') or attrs.get('name', '')}"
                if revoke_cert(token, cid, label):
                    revoked += 1
        print(f"Post-archive cleanup: revoked {revoked} ephemeral API dev certificate(s).")
        return 0

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
