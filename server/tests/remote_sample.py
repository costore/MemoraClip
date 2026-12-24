#!/usr/bin/env python3
"""Host-only synthetic test with an explicit origin. No Clip recordings are accessed."""
import argparse
import base64
import io
import time
import wave
import hashlib
import json
import os
import subprocess
import sys

from control_client import Controller, synthetic_device, upload_host


def restart_receiver():
    # Restrict the explicit maintenance test to the existing isolated Compose
    # project. Restart by immutable container id only after checking ownership.
    script = """
set -eu
cd ~/server
test -s .env && test -f .clip-instance
cid=$(sudo -n docker compose --env-file .env -f compose.yaml ps -q server)
test -n "$cid"
test "$(sudo -n docker inspect -f '{{.Name}}' "$cid")" = /server
old=$(sudo -n docker inspect -f '{{.State.StartedAt}}' "$cid")
sudo -n docker restart "$cid" >/dev/null
test "$(sudo -n docker inspect -f '{{.State.Running}}' "$cid")" = true
test "$(sudo -n docker inspect -f '{{.State.StartedAt}}' "$cid")" != "$old"
"""
    result = subprocess.run(["ssh", "-T", "-o", "BatchMode=yes", "claude_host", "sh", "-s"],
                            input=script, text=True, capture_output=True, timeout=60)
    if result.returncode:
        raise RuntimeError("isolated service restart not confirmed")
    print("isolated receiver restarted after partial session: PASS")


def run(grant, sid, size, payload, window, pacing, cancel, *, route="remote", fixture=b"", files=1):
    auth = grant["handle"].encode() + bytes.fromhex(grant["key"] + grant["device"] + grant["scope_id"])
    if route == "remote":
        cmd = ["ssh", "-T", "-o", "BatchMode=yes", "claude_host",
               "./server/bench/out/dtls-sample", os.environ["CLIP_TEST_BIND"]]
    else:
        cmd = [os.environ["CLIP_DTLS_SAMPLE"], upload_host()]
    cmd += list(map(str, [grant["port"], sid, size, payload, window, pacing, cancel]))
    if fixture:
        cmd.append(str(files))
    result = subprocess.run(cmd, input=auth + fixture, capture_output=True, timeout=90)
    if result.returncode != (7 if cancel else 0):
        raise RuntimeError("synthetic client failed, status %d" % result.returncode)
    data = json.loads(result.stdout)
    if (not cancel and data["result"] != 0) or (cancel and data["result"] == 0):
        raise RuntimeError("unexpected upload result")
    return data


def digest(size):
    data = bytes((i * 31 + i // 113 + 17) % 256 for i in range(size))
    return hashlib.sha256(data).hexdigest()


def check(realm, device, sid, size, hashes):
    results = realm.api("receipts", device=device, session=sid)
    count = len(hashes)
    expected = ["session.json", *(f"{i+1:04d}.opus" for i in range(count)), "marks.bin"]
    if [f["file"] for f in results] != expected:
        raise RuntimeError("file list did not match")
    for item, sha in zip(results[1:-1], hashes):
        if item["bytes"] != size // count or item["sha256"] != sha:
            raise RuntimeError("audio bytes or digest mismatched")
    if results[-1]["sha256"] != hashlib.sha256(b"BMRK\x01\0\x07\0\0\0").hexdigest():
        raise RuntimeError("bookmark digest mismatch")
    page = realm.api("list", device=device)
    receipt = next(x for x in page if x["session"] == sid)
    if receipt["audio_bytes"] != size or not receipt["marks"] or receipt["files"] != count:
        raise RuntimeError("session manifest mismatch")
    return receipt


def check_audio(client, device, scope, sid):
    args = dict(device=device, scope_id=scope, session=sid)
    with client.session() as call:
        for _ in range(100):
            meta = call("audio_info", **args)
            if meta["state"] != "preparing":
                break
            time.sleep(.2)
        if (meta["state"] != "ready" or meta["duration_ms"] != 256000 or
                meta["bytes"] != 44 + 32000 * 256 or meta["content_type"] != "audio/wav"):
            raise RuntimeError("expected one complete 256-second WAV")
        wav = bytearray()
        while len(wav) < meta["bytes"]:
            chunk = call("audio_read", offset=len(wav), length=98304, **args)
            buf = base64.b64decode(chunk["base64"], validate=True)
            if chunk["offset"] != len(wav) or len(buf) != min(meta["bytes"] - len(wav), 98304):
                raise RuntimeError("truncated chunk")
            wav.extend(buf)
        offset = 44 + 128 * 32000 - 400
        seek = call("audio_read", offset=offset, length=1024, **args)
        if base64.b64decode(seek["base64"]) != wav[offset:offset+1024]:
            raise RuntimeError("seek across parts")
    with wave.open(io.BytesIO(wav)) as audio:
        if audio.getparams()[:4] != (1, 2, 16000, 256 * 16000):
            raise RuntimeError("invalid decoded recording")
        for _ in range(2):
            if not any(audio.readframes(128*16000)):
                raise RuntimeError("missing audio")
    print("PASS one 256-second recording, full TLS playback and cross-part seek", hashlib.sha256(wav).hexdigest())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--route", choices=("remote", "wan", "lan"), default="wan")
    parser.add_argument("--benchmark", action="store_true")
    parser.add_argument("--restart-service", action="store_true", help="isolated server container only")
    parser.add_argument("--opus", action="store_true", help="generate and decode a reproducible Opus sample")
    parser.add_argument("--split", action="store_true", help="two 128-second test segments")
    parser.add_argument("--retest", metavar="BYTES,WINDOW,PACE", help="five additional benchmark rounds")
    args = parser.parse_args()
    if (args.retest and not args.benchmark) or (args.split and not args.opus):
        parser.error("--retest needs --benchmark, --split needs --opus")
    if args.restart_service and args.benchmark:
        parser.error("test restart separately from benchmarking")
    realm = Controller()
    if (realm.api_origin != realm.origin) != (args.route == "lan"):
        parser.error("LAN tests use the local test API only")
    if args.restart_service and args.route != "remote":
        parser.error("Restart requires the isolated remote deployment")
    fixture = b""
    files = 2 if args.split else 1
    if args.opus:
        fixture = subprocess.run([os.environ["CLIP_OPUS_FIXTURE"]], capture_output=True,
                                 check=True, timeout=60).stdout
        if len(fixture) != 12800 * 82 or any(fixture[i:i+2] != b"\x50\0" for i in range(0, len(fixture), 82)):
            raise RuntimeError("unexpected synthetic Opus frame size")
    options = dict(route=args.route, fixture=fixture, files=files)
    target = realm.target()
    device = synthetic_device()
    size = len(fixture) or 1048583
    length = size // files
    hashes = ([hashlib.sha256(fixture[i:i+length]).hexdigest() for i in range(0, size, length)]
              if fixture else [digest(size)])
    sha = ",".join(hashes)
    try:
        grant = realm.grant(device, target)
        sid = "20261221193000"
        if not args.benchmark:
            run(grant, sid, size, 1024, 16, 0, 283000, **options)
            if realm.api("list", device=device):
                raise RuntimeError("partial session visible")
            if args.restart_service:
                restart_receiver()
            row = run(grant, sid, size, 1024, 16, 0, 0, **options)
            if not 0 < row["resumed"] < size:
                raise RuntimeError("no resume progress")
            check(realm, device, sid, size, hashes)
            print("receipt verified: %s bytes=%d sha256=%s resumed=%d" % (args.route, size, sha, row["resumed"]))
            if args.opus:
                check_audio(realm, device, grant["scope_id"], sid)
            second = run(grant, sid, size, 1024, 16, 0, 0, **options)
            if second["new_bytes"] != 0 or len(realm.api("list", device=device)) != 1:
                raise RuntimeError("duplicate counted twice")
            print("duplicate receipt idempotent: PASS")
        else:
            print("Synthetic host: " + args.route + " SHA256 " + sha)
            configs = [(768, 4, 0), (1024, 8, 0), (1120, 16, 0), (1120, 24, 0), (1120, 32, 0), (1024, 16, 150), (1120, 16, 200)]
            if args.retest:
                block, window, pace = map(int, args.retest.split(","))
                if not (256 <= block <= 1120 and 1 <= window <= 32 and 0 <= pace <= 10000):
                    raise RuntimeError("invalid retest parameters")
                configs = [(block, window, pace)]
            # Rotate the order so the same candidate is not always first.
            for i in range(5):
                for j, (block, window, pace) in enumerate(configs[i:] + configs[:i]):
                    sid = "2026122119%02d%02d" % (i, j)
                    try:
                        row = run(grant, sid, size, block, window, pace, 0, **options)
                        receipt = check(realm, device, sid, size, hashes)
                        if row["new_bytes"] != size or not row["stable_us"]:
                            raise RuntimeError("non-unique input")
                        row["persist_us"] = receipt["persist_us"]
                        row["stable_mbps"] = size * 8 / row["stable_us"]
                        row["total_mbps"] = size * 8 / row["total_us"]
                    except (RuntimeError, subprocess.TimeoutExpired):
                        row = dict(result=-1, new_bytes=0)
                    row.update(payload=block, window=window, pacing_us=pace, round=i+1)
                    print(json.dumps(row, separators=(",", ":")), flush=True)
    finally:
        realm.revoke(device)
    if realm.api("grant_status", device=device)["active"]:
        raise RuntimeError("revocation failed")
    print("test binding revoked: PASS")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as exc:
        sys.exit(str(exc))
    except Exception as exc:
        sys.exit(type(exc).__name__)
