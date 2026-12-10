#!/usr/bin/env python3
"""Revokes ephemeral Apple Development certificates named 'Created via API'
left over by GitHub Actions runners, using App Store Connect API (ES256 JWT).
Never touches Distribution or personal developer certificates.
"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_to_raw_rs(der: bytes) -> bytes:
    """Convert ASN.1 DER ECDSA signature (SEQUENCE { INTEGER r, INTEGER s }) to 64-byte raw r||s."""
    idx = 0
    if der[idx] != 0x30:
        raise ValueError("Invalid DER signature")
    idx += 1
    seq_len = der[idx]
    idx += 1
    if seq_len & 0x80:
        idx += seq_len & 0x7F

    parts = []
    for _ in range(2):
        if der[idx] != 0x02:
            raise ValueError("Expected ASN.1 INTEGER")
        idx += 1
        val_len = der[idx]
        idx += 1
        val = der[idx : idx + val_len]
        idx += val_len
        val = val.lstrip(b"\x00")
        if len(val) > 32:
            raise ValueError("ECDSA integer > 32 bytes")
        parts.append(val.rjust(32, b"\x00"))
    return parts[0] + parts[1]


def make_jwt(key_path: str, key_id: str, issuer_id: str) -> str:
    now = int(time.time())
    header = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}, separators=(",", ":")).encode())
    payload = b64url(
        json.dumps(
            {"iss": issuer_id, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
            separators=(",", ":"),
        ).encode()
    )
    signing_input = f"{header}.{payload}".encode("ascii")
    der_sig = subprocess.check_output(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing_input,
    )
    raw_sig = der_to_raw_rs(der_sig)
    return f"{header}.{payload}.{b64url(raw_sig)}"


def api_request(method: str, url: str, token: str):
    req = urllib.request.Request(url, method=method)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("Accept", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            body = resp.read()
            return resp.status, json.loads(body) if body else None
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", errors="replace")


def main() -> int:
    key_path = os.environ.get("ASC_KEY_PATH", "")
    key_id = os.environ.get("ASC_KEY_ID", "")
    issuer_id = os.environ.get("ASC_ISSUER_ID", "")
    if not (key_path and os.path.isfile(key_path) and key_id and issuer_id):
        print("Skipping CI cert cleanup (missing ASC credentials).")
        return 0

    token = make_jwt(key_path, key_id, issuer_id)
    url = "https://api.appstoreconnect.apple.com/v1/certificates?filter[certificateType]=DEVELOPMENT&limit=50"
    status, data = api_request("GET", url, token)
    if status != 200 or not isinstance(data, dict):
        print(f"Warning: could not list DEVELOPMENT certificates (HTTP {status}): {data}")
        return 0

    certs = data.get("data", [])
    revoked = 0
    for cert in certs:
        cid = cert.get("id", "")
        attrs = cert.get("attributes", {})
        name = attrs.get("name", "")
        display_name = attrs.get("displayName", "")
        ctype = attrs.get("certificateType", "")
        print(f"Found cert: id={cid} type={ctype} name={name!r} displayName={display_name!r}")
        combined = f"{name} {display_name}".lower()
        if ctype in ("DEVELOPMENT", "IOS_DEVELOPMENT") and "created via api" in combined:
            d_status, d_body = api_request(
                "DELETE",
                f"https://api.appstoreconnect.apple.com/v1/certificates/{cid}",
                token,
            )
            if d_status in (200, 204):
                print(f"Revoked ephemeral CI Development cert {cid} ({display_name or name})")
                revoked += 1
            else:
                print(f"Warning: failed to revoke cert {cid} (HTTP {d_status}): {d_body}")

    print(f"CI Development cert cleanup done (revoked {revoked}).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
