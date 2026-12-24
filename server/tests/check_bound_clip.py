#!/usr/bin/env python3
"""Read the selected Clip via BLE and verify its grant against the isolated TLS service.

No device writes other than read-only AT and image-state requests. The credentials
used here belong to the authorized test controller. No recording is fetched.
"""
import argparse
import asyncio
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import sys
import time

from clip_measurement import measurement, wait_first
from compare_session import compare_session, components


def check(bound, realm, *, latest=True, stored_only=False):
    if (bound.get("provisioned") is not True or bound.get("paired") is not True
            or not stored_only and not all(bound.get(k) is True for k in ("verified", "authorized"))):
        raise RuntimeError("Device does not report an active DTLS grant")
    device = bound["device"]
    if (not isinstance(device, str) or not re.fullmatch("[0-9a-f]{16}", device)
            or not isinstance(bound.get("scope_id"), str) or not re.fullmatch("[0-9a-f]{32}", bound["scope_id"])):
        raise RuntimeError("Invalid Clip identity or scope")
    target = realm.target()
    if any(bound[k] != target[k] for k in ("server", "port")):
        raise RuntimeError("Clip and TLS target differ")
    status = realm.api("grant_status", device=device)
    if (status.get("active") is not True or status.get("pending") is not False
            or status.get("permission") != "clip.upload"
            or any(k in status for k in ("key", "handle"))
            or any(status.get(k) != bound[k] for k in ("device", "scope_id", "server", "port", "expires"))
            or not status["issued"] <= status["last_verified"] < status["expires"]):
        raise RuntimeError("Active device, destination, permission or scope mismatch")
    if stored_only:
        print("PASS stored binding matches active TLS grant. No new DTLS handshake inferred.")
    else:
        print("PASS TLS grant matches Clip, active with no pending grant")
    for name in ("issued", "last_verified", "expires"):
        print(name, datetime.fromtimestamp(status[name], timezone.utc).isoformat())
    if latest:
        items = realm.api("list", device=device, limit=1)
        if items is not None and not isinstance(items, list):
            raise RuntimeError("Unexpected history response")
        print("Durable recording receipts in this scope:", "present" if items else "none")
    return device


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--expect", type=Path, required=True)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--stored-grant", action="store_true",
                       help="Compare the stored binding with TLS after reboot, before a new DTLS check")
    group.add_argument("--test-session", help="14 digits of an explicitly authorized test recording")
    group.add_argument("--measure-session", help="Measure the last completed test upload using both receipts")
    group.add_argument("--wait-first", type=int, metavar="SECONDS",
                       help="Observe one authorized automatic trial on an empty scope (1 to 480 s)")
    parser.add_argument("--rec-root", type=Path, help="REC on the attached SD card, preferably mounted read-only")
    args = parser.parse_args()
    if (args.test_session is None) != (args.rec_root is None):
        parser.error("--test-session and --rec-root must be supplied together")
    if args.wait_first is not None and not 1 <= args.wait_first <= 480:
        parser.error("choose 1 to 480 seconds")
    try:
        from control_client import Controller
        sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "mobile/app/tool"))
        from verify_clip import verify

        for sid in (args.test_session, args.measure_session):
            if sid is not None:
                components(sid)
        realm = Controller()
        bound = asyncio.run(verify(args))
        device = check(bound, realm, stored_only=args.stored_grant,
                       latest=not (args.test_session or args.measure_session or args.wait_first or args.stored_grant))
        if args.wait_first:
            # BLE is closed before READY. The Clip sends FINISH independently
            # and needs a moment to receive the ACK and power down Wi-Fi.
            args.measure_session = wait_first(bound, realm.api, args.wait_first)
            time.sleep(3)
            current = asyncio.run(verify(args))
            if (any(current[k] != bound[k] for k in ("device", "scope_id", "server", "port", "expires"))
                    or current["count"] != 1 or current["queued"] != 0):
                raise RuntimeError("Binding or queue changed during automatic test")
            realm = Controller()
            check(current, realm, latest=False)
            bound = current
        if args.measure_session is not None:
            metrics, rows = measurement(bound, realm.api, args.measure_session)
            print("Authorized test session", args.measure_session)
            for row in rows:
                print("SERVER", row["file"], row["bytes"], row["sha256"])
            print("PASS matching device and server receipts", json.dumps(metrics, sort_keys=True))
        if args.test_session is not None:
            total, matches = compare_session(args.rec_root, args.test_session, device, realm.api)
            for item in matches:
                print("MATCH", item["file"], item["bytes"], item["sha256"])
            print("PASS length and SHA-256 for all files. Audio bytes:", total)
    except Exception as exc:
        print(str(exc) if type(exc) is RuntimeError else type(exc).__name__, file=sys.stderr)
        sys.exit(1)
