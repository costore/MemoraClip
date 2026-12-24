"""Synthetic SD + real Clip queue. No access to hardware, user files or BLE."""
import argparse
import base64
from contextlib import contextmanager
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import resource
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from compare_session import compare_session, components


SESSIONS = ("20261221000001", "20261221000002")
SIZE = 12800 * 82


def encode(grant):
    return struct.pack("!BB4sHII8s16s16s32s", 1, 0, ipaddress.IPv4Address(grant["server"]).packed,
                       grant["port"], grant["issued"], grant["expires"],
                       *(bytes.fromhex(grant[k]) for k in ("device", "scope_id", "handle", "key")))


@contextmanager
def phone_link(device, phase):
    if not phase.startswith("relay-"):
        yield {}
        return
    peer = Path(__file__).resolve().parents[2] / "mobile/app/tool/clip_relay_peer.dart"
    clip, phone = socket.socketpair()
    with clip, phone:
        process = subprocess.Popen(["dart", str(peer), os.environ["CLIP_SERVER_IPV4"],
                                    os.environ["CLIP_UDP_PORT"], device] +
                                   (["--link-check"] if phase == "relay-link" else []),
                                   stdin=phone, stdout=phone)
        phone.close()
        try:
            yield {"CLIP_TEST_RELAY_FD": str(clip.fileno())}
        finally:
            clip.close()
            if process.wait(timeout=8):
                raise RuntimeError("phone relay process failed")


def run(binary, device, folder, phase, grant=None, extra=b"", *, locked=False):
    data = bytes.fromhex(device) + (encode(grant) if grant else b"") + extra
    # Limit inherited environment. The child only receives a test device grant.
    with phone_link(device, phase) as bridge:
        env = {"PATH": os.environ["PATH"], "UBSAN_OPTIONS": "halt_on_error=1", **bridge}
        if locked:
            env["CLIP_TEST_LOCKED"] = "1"
        child = subprocess.run([binary, phase], input=data, timeout=210 if locked else 120, cwd=folder,
                               pass_fds=tuple(map(int, bridge.values())),
                               env=env)
    if child.returncode != (73 if phase in ("powercut", "cleanup-cut") else 0):
        raise RuntimeError("queue check failed in " + phase)
    print(phase + ": PASS", flush=True)


@contextmanager
def fixtures(audio, cleanup=False):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / ".isolated-queue-test").touch(mode=0o600)
        for sid in SESSIONS:
            p = root / "SD" / "REC" / Path(*components(sid))
            (p / "0").mkdir(parents=True)
            (p / "session.json").write_text(json.dumps(dict(
                id=sid, size=SIZE, files=2, channels=1, sample_rate=16000, mode="normal", recording=False)))
            (p / "marks.bin").write_bytes(b"BMRK\x01\0\x07\0\0\0")
            for i, part in enumerate((audio[:SIZE // 2], audio[SIZE // 2:])):
                (p / "0" / f"{i+1:04d}.opus").write_bytes(part)
        before = {p: p.read_bytes() for p in (root / "SD").rglob("*") if p.is_file()}
        yield root
        if not all(path.read_bytes() == old for path, old in before.items()
                   if not cleanup or root / "SD" / "REC" / Path(*components(SESSIONS[1])) not in path.parents):
            raise RuntimeError("original session changed")


def offline(binary):
    device = "feed" + secrets.token_hex(6)
    grant = dict(device=device, server="192.0.2.123", port=443, issued=1, expires=86401,
                 scope_id=secrets.token_hex(16), handle=secrets.token_hex(16), key=secrets.token_hex(32))
    if not os.environ.get("CLIP_QUEUE_SNAPSHOT"):
        with fixtures(bytes(SIZE)) as root:
            run(binary, device, root, "domain", grant)
        with fixtures(bytes(SIZE)) as root:
            run(binary, device, root, "wifi-retry", grant)
    with fixtures(bytes(SIZE)) as root:
        run(binary, device, root, "offline", grant)
        run(binary, device, root, "isolation", grant)


def stream(binary, prefix="", *, locked=False):
    from remote_live import run_control
    from control_client import Controller, synthetic_device
    audio = subprocess.run([os.environ["CLIP_LIVE_OPUS"]], capture_output=True,
                           check=True, timeout=30).stdout
    realm = Controller()
    target = realm.target()
    if locked and (target["server"] != os.environ.get("CLIP_TEST_QUEUE_BIND") or prefix != "relay-empty-"):
        raise RuntimeError("the lock-screen simulation requires the isolated relay test server")
    if (target["server"] != os.environ["CLIP_SERVER_IPV4"]
            or target["port"] != int(os.environ["CLIP_UDP_PORT"])):
        raise RuntimeError("unexpected test target")
    device = synthetic_device()
    try:
        grant = realm.grant(device, target)
        if prefix != "relay-empty-" and run_control(grant, SESSIONS[1], ["--activate"]).returncode:
            raise RuntimeError("synthetic grant activation")
        if prefix != "relay-empty-" and not realm.api("live_status", device=device)["allowed"]:
            raise RuntimeError("live disabled on a new recorder")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".isolated-queue-test").touch(mode=0o600)
            sid = SESSIONS[1]
            card = root / "SD" / "REC" / Path(*components(sid))
            (card / "0").mkdir(parents=True)
            frames = 6517 if locked else 217
            if len(audio) < 217 * 82 or len(audio) % 82:
                raise RuntimeError("expected complete synthetic live frames")
            samples = (audio * (1 + frames * 82 // len(audio)))[:frames * 82]
            split = (frames // 50) * 25 * 82
            parts = [samples[:split], samples[split:]]
            meta = json.dumps(dict(id=sid, size=len(samples), files=2, duration=frames // 50,
                                   channels=1, sample_rate=16000, mode="normal", recording=False)).encode()
            marks = b"BMRK\x01\0\x03\0\0\0"
            (card / "session.json").write_bytes(meta)
            (card / "marks.bin").write_bytes(marks)
            for i, part in enumerate(parts):
                (card / "0" / f"{i+1:04d}.opus").write_bytes(part)
            run(binary, device, root, prefix + "stream", grant, samples, locked=locked)
            if realm.api("list", device=device) or not (card / "marks.bin").exists():
                raise RuntimeError("live data cannot create an archive receipt or release the card")
            cmd = dict(device=device, session=sid, scope_id=grant["scope_id"])
            page = realm.api("list", device=device, include_live=True)
            info = realm.api("audio_info", **cmd)
            if (len(page) != 1 or not page[0].get("live") or page[0]["duration_ms"] != frames * 20
                    or info["bytes"] != 44 + frames * 640 or info["duration_ms"] != frames * 20):
                raise RuntimeError("live PCM length mismatch")

            def read_wav(pin):
                data = bytearray()
                while len(data) < info["bytes"]:
                    chunk = realm.api("audio_read", **cmd, **pin, offset=len(data), length=49152)
                    piece = base64.b64decode(chunk["base64"], validate=True)
                    if not piece or chunk["offset"] != len(data):
                        raise RuntimeError("invalid WAV read")
                    data.extend(piece)
                if data[:4] != b"RIFF" or len(data) != info["bytes"] or not any(data[44:]):
                    raise RuntimeError("missing live audio")
                return data

            preview = read_wav({k: info[k] for k in ("snapshot_id", "snapshot_bytes")})
            run(binary, device, root, prefix + ("finish" if prefix else "stream-finish"), locked=locked)
            page = realm.api("list", device=device, include_live=True)
            rows = realm.api("receipts", device=device, session=sid)
            if (card.exists() or len(page) != 1 or page[0].get("live") or page[0]["session"] != sid
                    or [row["sha256"] for row in rows] !=
                    [hashlib.sha256(blob).hexdigest() for blob in [meta, *parts, marks]]):
                raise RuntimeError("archive verification or device cleanup mismatch")
            for _ in range(50):
                if realm.api("audio_info", **cmd)["state"] == "ready":
                    break
                time.sleep(.05)
            if read_wav({}) != preview:
                raise RuntimeError("preview and final PCM differ")
            print("PASS live WAV == verified archive, one recording, bookmarks and card cleanup")
    finally:
        realm.revoke(device)


def phone_setup(binary, realm, device, target, audio):
    from tls_client import authenticate, connect, exchange
    try:
        grant = realm.grant(device, target)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".isolated-queue-test").touch(mode=0o600)
            (root / "SD" / "REC").mkdir(parents=True)
            run(binary, device, root, "relay-setup", grant)
            if not realm.api("grant_status", device=device)["active"]:
                raise RuntimeError("automatic Bluetooth activation did not finish")
            relative = Path("SD") / "REC" / Path(*components(SESSIONS[1]))
            with fixtures(audio) as origin:
                shutil.copytree(origin / relative, root / relative)
            with connect(realm.api_origin, realm.ca) as sock:
                authenticate(sock, secrets.token_hex(32))

                def call(cmd, **args):
                    return exchange(sock, dict(v=1, cmd=cmd, device=device, **args))

                ticket = call("link_begin", scope_id=grant["scope_id"])["data"]["ticket"]
                if call("link_finish", ticket=ticket).get("error") != "verification_pending":
                    raise RuntimeError("a new phone must supply a fresh proof")
                run(binary, device, root, "relay-link")
                if call("link_finish", ticket=ticket)["data"]["phone_count"] != 2:
                    raise RuntimeError("Bluetooth-only second phone did not link")
                if call("list")["data"] or call("revoke")["data"]["released"]:
                    raise RuntimeError("a link check must not upload files or rotate the grant")
    finally:
        realm.revoke(device)


def phone_fallback(binary):
    from control_client import Controller, synthetic_device
    realm, device = Controller(), synthetic_device()
    target = realm.target()
    if target["server"] != os.environ.get("CLIP_TEST_QUEUE_BIND"):
        raise RuntimeError("phone queue test requires the isolated host server")
    stream(binary, "relay-empty-")
    audio = subprocess.check_output([os.environ["CLIP_OPUS_FIXTURE"]], timeout=60)
    if len(audio) != SIZE:
        raise RuntimeError("expected synthetic SD recording")
    phone_setup(binary, realm, device, target, audio)
    for wifi in (True, False):
        try:
            grant = realm.grant(device, target)
            with fixtures(audio, cleanup=True) as origin, tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / ".isolated-queue-test").touch(mode=0o600)
                relative = Path("SD") / "REC" / Path(*components(SESSIONS[1]))
                card = root / relative
                shutil.copytree(origin / relative, card)
                before = {p: p.read_bytes() for p in card.rglob("*") if p.is_file()}
                if wifi:
                    run(binary, device, root, "relay-wifi", grant)
                else:
                    run(binary, device, root, "relay-preempt", grant)
                    if realm.api("list", device=device) or any(p.read_bytes() != b for p, b in before.items()):
                        raise RuntimeError("recording preemption changed original or issued a receipt")
                    run(binary, device, root, "relay-cut")
                    if realm.api("list", device=device) or any(p.read_bytes() != b for p, b in before.items()):
                        raise RuntimeError("phone disconnect changed original or issued a receipt")
                    run(binary, device, root, "relay-resume")
                rows = realm.api("receipts", device=device, session=SESSIONS[1])
                if card.exists() or len(rows) != len(before):
                    raise RuntimeError("phone queue cleanup or file count")
                if {v["file"]: v["sha256"] for v in rows} != {
                        p.name: hashlib.sha256(b).hexdigest() for p, b in before.items()}:
                    raise RuntimeError("phone queue hash mismatch")
        finally:
            realm.revoke(device)
    stream(binary, "relay-")


def automatic_backfill(binary, realm, target, audio, hashes):
    """Use a private SD card, the actual firmware catalog and the real DTLS receiver."""
    from control_client import synthetic_device
    device = synthetic_device()
    grant = realm.grant(device, target)
    valid = [f"202612210000{i:02d}" for i in range(1, 9)]
    try:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".isolated-queue-test").touch(mode=0o600)
            card = root / "SD" / "REC"

            def directory(sid):
                return card / Path(*components(sid))

            # A recording in progress, empty, incomplete, inconsistent or
            # foreign metadata must never be adopted, even after a restart.
            invalid = {f"202612210001{i:02d}": kind for i, kind in enumerate(
                ("recording", "empty", "partial", "wrong-id", "wrong-size", "no-close", "missing-first"))}
            # Force a second scan page even when every entry on the
            # first is ineligible. The worker must keep walking the card.
            invalid.update({f"202612210002{i:02d}": "empty" for i in range(32)})
            for sid in [*valid, *invalid]:
                kind = invalid.get(sid)
                p = directory(sid)
                (p / "0").mkdir(parents=True)
                meta = dict(id=sid, size=SIZE, files=2, duration=256, channels=1,
                            sample_rate=16000, mode="normal", recording=False, synced=0)
                if kind == "recording":
                    meta["recording"] = True
                if kind == "no-close":
                    del meta["recording"]
                if kind == "wrong-id":
                    meta["id"] = valid[0]
                if kind == "wrong-size":
                    meta["size"] -= 1
                if kind == "empty":
                    meta.update(files=0, size=0)
                if sid == valid[0]:
                    meta["synced"] = 2  # A past host sync is not a server receipt.
                (p / "session.json").write_text(json.dumps(meta))
                if kind == "empty":
                    continue
                (p / "marks.bin").write_bytes(b"BMRK\x01\0\x07\0\0\0")
                for i, part in enumerate((audio[:SIZE // 2], audio[SIZE // 2:])):
                    if kind == "partial" and i:
                        continue
                    number = i + (2 if kind == "missing-first" else 1)
                    (p / "0" / f"{number:04d}.opus").write_bytes(part)

            def snapshot(ids):
                return {p: hashlib.sha256(p.read_bytes()).digest()
                        for sid in ids for p in directory(sid).rglob("*") if p.is_file()}

            before, preserved = snapshot(valid), snapshot(invalid)
            run(binary, device, root, "backfill-start", grant)
            if not realm.api("grant_status", device=device)["pending"] or any(
                    not path.is_file() or hashlib.sha256(path.read_bytes()).digest() != digest
                    for path, digest in before.items()):
                raise RuntimeError("offline indexing must preserve every source")
            queue = root / ("q" + grant["scope_id"])
            if len(list(queue.glob("*.mv"))) != len(valid) or snapshot(invalid) != preserved:
                raise RuntimeError("wrong backfill selection")
            for phase in ("backfill-resume", "backfill-done"):
                run(binary, device, root, phase)
                rows = realm.api("list", device=device)
                if [item["session"] for item in rows] != valid[::-1]:
                    raise RuntimeError("pending recordings lost or duplicated")
                if any(directory(sid).exists() for sid in valid) or snapshot(invalid) != preserved:
                    raise RuntimeError("unsafe backfill cleanup")
            for sid in valid:
                receipts = realm.api("receipts", device=device, session=sid)
                if [r["file"] for r in receipts] != ["session.json", "0001.opus", "0002.opus", "marks.bin"]:
                    raise RuntimeError("incomplete archive receipt")
                if [r["sha256"] for r in receipts][1:3] != hashes:
                    raise RuntimeError("wrong automatic upload contents")
            print("PASS 8 pending sessions including pre-setup, offline, resume, exact receipts, "
                  "no duplicate job on reboot, 39 incomplete or empty sessions preserved", flush=True)
    finally:
        realm.revoke(device)


def online(binary):
    from remote_sample import check
    from control_client import Controller, synthetic_device
    audio = subprocess.run([os.environ["CLIP_OPUS_FIXTURE"]], capture_output=True,
                           check=True, timeout=60).stdout
    if len(audio) != SIZE or not all(audio[i:i+2] == b"\x50\0" for i in range(0, SIZE, 82)):
        raise RuntimeError("test Opus frame mismatch")
    hashes = [hashlib.sha256(part).hexdigest() for part in (audio[:SIZE // 2], audio[SIZE // 2:])]
    realm = Controller()
    target = realm.target()
    device = synthetic_device()
    if target["server"] != os.environ["CLIP_SERVER_IPV4"] or target["port"] != int(os.environ["CLIP_UDP_PORT"]):
        raise RuntimeError("unexpected test target")

    def records():
        return [row["session"] for row in realm.api("list", device=device)]

    try:
        legacy = bool(os.environ.get("CLIP_QUEUE_SNAPSHOT"))
        if not legacy:
            automatic_backfill(binary, realm, target, audio, hashes)
            empty_grant = realm.grant(device, target)
            with tempfile.TemporaryDirectory() as tmp:
                empty = Path(tmp)
                (empty / ".isolated-queue-test").touch(mode=0o600)
                (empty / "SD").mkdir()
                run(binary, device, empty, "empty-activation", empty_grant)
                if not realm.api("grant_status", device=device)["active"]:
                    raise RuntimeError("new grant did not activate on an empty Clip")
                with fixtures(audio) as sample:
                    source = sample / "SD" / "REC" / Path(*components(SESSIONS[1]))
                    recording = empty / "SD" / "REC" / Path(*components(SESSIONS[1]))
                    recording.parent.mkdir(parents=True)
                    shutil.copytree(source, recording)
                    run(binary, device, empty, "auto-close")
                    check(realm, device, SESSIONS[1], SIZE, hashes)
                    if recording.exists():
                        raise RuntimeError("newly closed recording stayed on card after verification")
            realm.revoke(device)
        grant = realm.grant(device, target)
        with fixtures(audio, cleanup=not legacy) as root:
            run(binary, device, root, "prepare", grant)
            if not legacy:
                renewed = realm.grant(device, target, rotate=grant["scope_id"])
                proof = bytes.fromhex(renewed["renewal"])
                if len(proof) != 32 or renewed["scope_id"] != grant["scope_id"]:
                    raise RuntimeError("missing renewal proof")
                run(binary, device, root, "renew", renewed, proof)
                grant = renewed
            rec = root / "SD" / "REC"
            auto = rec / Path(*components(SESSIONS[1]))
            # Model a pre-1.4 job. Its missing internal ticket must never
            # be inferred from the name or act of manually retrying.
            if not legacy:
                (root / ("q" + grant["scope_id"]) / "00000.mv").unlink()
            marker = rec / Path(*components(SESSIONS[1])) / "clip.tag"
            saved = marker.read_bytes()
            marker.write_bytes(bytes(len(saved)))
            run(binary, device, root, "swap")
            marker.write_bytes(saved)
            for phase in ("mount", "preempt", "battery", "powercut"):
                run(binary, device, root, phase)
                if records():
                    raise RuntimeError("incomplete session became visible")
            if legacy:
                run(binary, device, root, "auto")
            else:
                run(binary, device, root, "cleanup-fail")
                check(realm, device, SESSIONS[1], SIZE, hashes)
                total, parts = compare_session(rec, SESSIONS[1], device, realm.api)
                if total != SIZE or len(parts) != 4:
                    raise RuntimeError("pre-cleanup receipt verification failed")
                # Restart with a different card or changed bytes. Checking
                # BEGIN against the committed digest must not resend audio.
                marker.write_bytes(bytes(len(saved)))
                run(binary, device, root, "cleanup-changed")
                marker.write_bytes(saved)
                chunk = auto / "0" / "0002.opus"
                original = chunk.read_bytes()
                changed = bytes([original[0] ^ 1]) + original[1:]
                chunk.write_bytes(changed)
                run(binary, device, root, "cleanup-changed")
                if chunk.read_bytes() != changed or not (auto / "0" / "0001.opus").is_file():
                    raise RuntimeError("guard failed")
                chunk.write_bytes(original)
                unrelated = auto / "0" / "unrelated.dat"
                unrelated.write_bytes(b"keep")
                run(binary, device, root, "cleanup-cut")
                if chunk.exists() or not (auto / "0" / "0001.opus").is_file():
                    raise RuntimeError("cleanup power cut did not occur in the expected position")
                run(binary, device, root, "cleanup-resume")
                if [p for p in auto.rglob("*") if p.is_file()] != [unrelated] or unrelated.read_bytes() != b"keep":
                    raise RuntimeError("cleanup failed or touched an unrelated file")
                print("PASS SD release after durable receipt, swapped card, byte conflict, partial unlink, recovery and exact paths")
            if records() != [SESSIONS[1]]:
                raise RuntimeError("targeted recovery touched another recording")
            check(realm, device, SESSIONS[1], SIZE, hashes)
            run(binary, device, root, "receipt-loss")
            check(realm, device, SESSIONS[0], SIZE, hashes)
            run(binary, device, root, "repeat")
            if sorted(records()) != list(SESSIONS):
                raise RuntimeError("duplicate session")
            for sid in SESSIONS:
                check(realm, device, sid, SIZE, hashes)
                if not legacy and sid == SESSIONS[1]:
                    continue
                total, parts = compare_session(rec, sid, device, realm.api)
                if total != SIZE or len(parts) != 4:
                    raise RuntimeError("SD receipt comparison failed")
            print("REC layout, length and SHA-256 verified for all 8 files", flush=True)
            print("two isolated sessions, four Opus segments and two bookmarks verified", flush=True)
            if not legacy:
                third = "20261221000003"
                manual = rec / Path(*components(third))
                (manual / "0").mkdir(parents=True)
                meta = json.dumps(dict(id=third, size=SIZE, files=2, channels=1,
                                       sample_rate=16000, mode="normal", recording=False)).encode()
                (manual / "session.json").write_bytes(meta)
                for i, part in enumerate((audio[:SIZE // 2], audio[SIZE // 2:])):
                    (manual / "0" / f"{i+1:04d}.opus").write_bytes(part)
                run(binary, device, root, "manual-cleanup")
                rows = realm.api("receipts", device=device, session=third)
                if manual.exists() or [r["file"] for r in rows] != ["session.json", "0001.opus", "0002.opus"]:
                    raise RuntimeError("manual cleanup or unexpected bookmark")
                if [r["sha256"] for r in rows] != [hashlib.sha256(meta).hexdigest(), *hashes]:
                    raise RuntimeError("manual receipt mismatch")
                if records() != [third, *reversed(SESSIONS)]:
                    raise RuntimeError("manual retry produced an invalid history")
                print("PASS individual retry without bookmarks released after verified storage")
            realm.revoke(device)
            run(binary, device, root, "revoked")
    finally:
        if realm.api("grant_status", device=device)["active"] or realm.api("grant_status",device=device)["pending"]:
            realm.revoke(device)
    print("protected originals unchanged, temporary grant revoked", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--wan", action="store_true", help="only synthetic Opus, temporary test account")
    parser.add_argument("--relay", action="store_true", help="paired phone over simulated ATT, real Dart UDP and DTLS")
    parser.add_argument("--relay-locked", action="store_true", help="130 s of paced BLE audio without foreground timers")
    parser.add_argument("--live", action="store_true", help="synthetic bursts from the upload worker to the isolated DTLS server")
    args = parser.parse_args()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    try:
        offline(args.binary.resolve())
        if args.relay:
            phone_fallback(args.binary.resolve())
        if args.relay_locked:
            stream(args.binary.resolve(), "relay-empty-", locked=True)
        if args.live:
            stream(args.binary.resolve())
        if args.wan:
            online(args.binary.resolve())
    except (RuntimeError, KeyError, OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error) if isinstance(error, RuntimeError) else "queue test setup or transport failed")
