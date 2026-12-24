#!/usr/bin/env python3
"""Read-only TLS health check for anonymous denial and automatic first setup."""
import argparse
import re
import secrets
import ssl
import sys
import time
from tls_client import authenticate, connect, endpoint, exchange


def matches_service(origin, server, expected):
    host = endpoint(origin)[0]
    if expected is not None:
        return server == expected
    if re.fullmatch(r"[0-9.]+", host):
        return server == host
    return isinstance(server, str) and server != "id:00000000" and bool(re.fullmatch(r"id:[0-9a-f]{8}", server))


def probe(origin, ca, address, target_id=None):
    with connect(origin, ca, timeout=4, address=address) as conn:
        denied = exchange(conn, {"v": 1, "cmd": "target"})
        if denied != dict(v=1, ok=False, error="unauthorized"):
            raise ValueError("unexpected anonymous response")
        # A fresh phone must see its TLS destination without using a slot.
        token = secrets.token_hex(32)
        account = authenticate(conn, token)
        reply = exchange(conn, {"v": 1, "cmd": "target"})
        target = reply.get("data")
        if (not reply.get("ok") or not isinstance(target, dict) or target.get("account_id") != account
                or not matches_service(origin, target.get("server"), target_id) or type(target.get("port")) is not int
                or not 1 <= target["port"] <= 65535 or target.get("trust") != "dtls12-psk-aes128ccm"
                or target.get("permission") != "clip.upload"):
            raise ValueError("unexpected first-use target")


def readiness(origin, ca, timeout=20, address=None, pause=time.sleep, target_id=None):
    endpoint(origin)
    deadline = time.monotonic() + timeout
    while True:
        try:
            probe(origin, ca, address, target_id)
            return
        except ssl.SSLError:
            raise
        except (ConnectionError, TimeoutError):
            if time.monotonic() >= deadline:
                raise
            pause(0.5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    parser.add_argument("ca", nargs="?", help="standalone test CA, defaults to system roots")
    parser.add_argument("--target-id", help="expected DTLS service identifier")
    parser.add_argument("--timeout", type=int, default=20)
    parser.add_argument("--address", help="connect via this interface, still verify the origin")
    args = parser.parse_args()
    try:
        readiness(**vars(args))
    except (OSError, ValueError) as exc:
        sys.exit("TLS readiness failed (" + type(exc).__name__ + ")")
    print("TCP+TLS certificate, ALPN, anonymous denial and first-use destination verified")
