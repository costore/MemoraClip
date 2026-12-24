#!/usr/bin/env python3
"""Timed synthetic Opus producer, no microphone, real Clip identity or stored audio.
Uses only the configured isolated realm and its advertised DTLS UDP endpoint.
"""
import argparse
import base64
from contextlib import contextmanager
import hashlib
import json
import os
import select
import statistics
import subprocess
import sys
import time
from control_client import Controller, synthetic_device, upload_host


def check(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def read_json(child):
    check(select.select([child.stdout], [], [], 20)[0], "C client timeout")
    return json.loads(child.stdout.readline())


def command(grant, sid):
    return [os.environ["CLIP_DTLS_LIVE"], upload_host(), str(grant["port"]), sid]


def credentials(grant):
    return grant["handle"].encode() + bytes.fromhex(
        grant["key"] + grant["device"] + grant["scope_id"])


def run_control(grant, sid, op):
    return subprocess.run(command(grant, sid) + op, input=credentials(grant),
                          capture_output=True, timeout=30)


@contextmanager
def connected(grant, sid, *, capture=False):
    args = command(grant, sid)
    if capture:
        args.append("--capture")
    p = subprocess.Popen(args, stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        p.stdin.write(credentials(grant))
        p.stdin.flush()
        yield p
    finally:
        if p.poll() is None:
            p.kill()
        p.wait()
        p.stdin.close()
        p.stdout.close()


def measure(realm, device, grant, sid, audio, count, round_no):
    ms = lambda: time.monotonic_ns() / 1_000_000
    with connected(grant, sid) as p:
        setup = read_json(p)
        check(setup["open"] == 0, "open")
        start = ms()
        latencies = []
        ages = []
        gaps = []
        for i in range(count):
            # 20 ms encoded frames, first batch available at one second.
            due = start + (i + 1) * 1000
            time.sleep(max(0, (due - ms()) / 1000))
            block = audio[i*4100:(i+1)*4100]
            gaps.append(round(ms() - due, 2))
            before = ms()
            p.stdin.write(block)
            p.stdin.flush()
            ack = read_json(p)
            now = ms()
            check(ack["rc"] == 0 and ack["confirmed"] == 50 and
                  ack["first"] == i*50+1, "missing live acknowledgement")
            latencies.append(round(now - before, 2))
            ages.append(round(now - due + 1000, 2))
            status = realm.api("live_status", device=device)
            check(status["streaming"] and status["session"] == sid and
                  status["complete_batches"] == i+1 and
                  status["received_frames"] == (i+1)*50 and
                  status["missing_frames"] == 0 and
                  status["last_batch_sha256"] == hashlib.sha256(block).hexdigest(),
                  "live server digest or frame count")
            check("audio" not in status and "key" not in status, "unexpected response")
        args = dict(device=device, session=sid, scope_id=grant["scope_id"])
        live = realm.api("list", device=device, include_live=True)
        check(any(row.get("live") and row["session"] == sid and row["duration_ms"] == count * 1000
                  for row in live), "missing cloud preview")
        info = realm.api("audio_info", **args)
        check(info["bytes"] == 44 + count * 32000 and info["live"], "live audio size")
        pin = {k: info[k] for k in ("snapshot_id", "snapshot_bytes")}
        piece = realm.api("audio_read", **args, **pin, offset=0, length=16384)
        wav = base64.b64decode(piece["base64"], validate=True)
        check(wav[:4] == b"RIFF" and any(wav[44:]) and
              int.from_bytes(wav[40:44], "little") == count * 32000, "live WAV header or signal")
        check(not realm.api("list", device=device), "live cannot commit an archive")
        p.stdin.close()
        check(p.wait(timeout=8) == 0, "close")
        check(not realm.api("live_status", device=device)["streaming"], "stale stream")
        return dict(round=round_no, setup_ms=round(setup["setup_us"]/1000, 2),
                    handshake_ms=round(setup["handshake_us"]/1000, 2),
                    batch_ack_ms=latencies, oldest_frame_to_ack_ms=ages,
                    producer_late_ms=gaps, frames=count*50, missing=0,
                    sent=ack["sent"], polls=ack["polls"],
                    retries=ack["retransmits"], timeouts=ack["timeouts"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rounds", type=int, choices=range(1, 21), default=5)
    parser.add_argument("--seconds", type=int, choices=range(2, 61), default=6)
    args = parser.parse_args()
    audio = subprocess.run([os.environ["CLIP_LIVE_OPUS"]], capture_output=True,
                           timeout=30, check=True).stdout
    check(len(audio) == 3000*82, "Opus fixture")
    device = synthetic_device()
    realm = Controller()
    target = realm.target()
    check(target["server"] == os.environ["CLIP_SERVER_IPV4"] and
          target["port"] == int(os.environ["CLIP_UDP_PORT"]), "target")
    sid = "20261222120000"
    try:
        grant = realm.grant(device, target)
        check(run_control(grant, sid, ["--activate"]).returncode == 0, "activation")
        check(realm.api("grant_status", device=device).get("live_supported"), "server support")
        check(realm.api("live_status", device=device)["allowed"], "live enabled by default")
        check(not realm.api("live_set", device=device, scope_id=grant["scope_id"],
                            allowed=False)["allowed"], "explicit opt-out")
        declined = run_control(grant, sid, [])
        check(declined.returncode == 4 and json.loads(declined.stdout)["open"] != 0,
              "default denial")
        check(realm.api("live_set", device=device, scope_id=grant["scope_id"], allowed=True)["allowed"], "enable live")
        results = []
        for i in range(args.rounds):
            row = measure(realm, device, grant, str(int(sid)+i+1), audio, args.seconds, i+1)
            print(json.dumps(row, separators=(",", ":")), flush=True)
            results.append(row)
        with connected(grant, sid) as p:
            check(read_json(p)["open"] == 0, "reconnect")
            p.stdin.write(audio[:4100])
            p.stdin.flush()
            check(read_json(p)["confirmed"] == 50, "first acknowledgement")
            check(not realm.api("live_set", device=device, scope_id=grant["scope_id"], allowed=False)["allowed"], "stop while streaming")
            p.stdin.write(audio[4100:8200])
            p.stdin.flush()
            try:
                later = read_json(p)
            except (BrokenPipeError, json.JSONDecodeError):
                later = {"confirmed": 0}
            check(later["confirmed"] == 0, "accepted after disable")
            after = realm.api("live_status", device=device)
            check(not after["allowed"] and not after["streaming"] and
                  not after["received_frames"], "retained after disable")
        check(not realm.api("list", device=device, include_live=True), "preview after disable")
        ack = [v for d in results for v in d["batch_ack_ms"]]
        print(json.dumps(dict(rounds=len(results), verified_batches=len(ack),
                              batch_ack_median_ms=round(statistics.median(ack), 2),
                              range_ms=[min(ack), max(ack)],
                              missing_frames=sum(d["missing"] for d in results),
                              retries=sum(d["retries"] for d in results),
                              timeouts=sum(d["timeouts"] for d in results),
                              archive_receipts=0, disable_while_live="pass")))
    finally:
        realm.revoke(device)
    check(not realm.api("grant_status", device=device)["active"], "cleanup")
    print("PASS isolated synthetic live, grant revoked")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        trace = e.__traceback__
        while trace.tb_next:
            trace = trace.tb_next
        print("FAIL synthetic live", type(e).__name__, "at line", trace.tb_lineno,
              file=sys.stderr)
        sys.exit(1)
