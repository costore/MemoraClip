"""Exercise a real loopback TLS server and (when built) the firmware DTLS client."""
from concurrent.futures import ThreadPoolExecutor
import base64
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import struct
import sys
import subprocess
import tempfile
import threading
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "deploy"))
from tls_client import authenticate, exchange, identity, proof
from mcp_wire import McpTests

HOST = "127.0.0.1"
TARGET = "192.0.2.8"
DEVICE = "feed0123456789ab"
SID = "20261222123000"


def port(kind):
    with socket.socket(socket.AF_INET, kind) as s:
        s.bind((HOST, 0))
        return s.getsockname()[1]


def frame(body):
    if not isinstance(body, bytes):
        body = json.dumps(body, separators=(",", ":")).encode()
    return struct.pack("!I", len(body)) + body


def read_exact(s, n):
    result = bytearray()
    while len(result) < n:
        piece = s.recv(n - len(result))
        if not piece:
            raise EOFError("truncated frame")
        result.extend(piece)
    return result


def response(s):
    n, = struct.unpack("!I", read_exact(s, 4))
    if not 0 < n <= 256 * 1024:
        raise ValueError("not a length-prefixed TLS response")
    return json.loads(read_exact(s, n))


@unittest.skipUnless(os.environ.get("CLIP_SERVER_BIN"), "run from CTest with the server binary")
class Wire(McpTests, unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cert = self.root / "cert.pem"
        key = self.root / "key.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
                        "ec_paramgen_curve:prime256v1", "-nodes", "-subj", "/CN=localhost",
                        "-addext", "subjectAltName=IP:127.0.0.1", "-days", "1",
                        "-keyout", key, "-out", self.cert], capture_output=True, check=True)
        self.context = ssl.create_default_context(cafile=str(self.cert))
        self.context.set_alpn_protocols(["clip-control/1"])
        self.tcp, self.udp = port(socket.SOCK_STREAM), port(socket.SOCK_DGRAM)
        self.token = secrets.token_hex(32)
        self.owner = identity(self.token)
        master = self.root / "master"
        master.write_bytes(secrets.token_bytes(32))
        self.env = dict(CLIP_DATA_DIR=str(self.root / "data"),
                        CLIP_MASTER_FILE=str(master), CLIP_TLS_KEY_FILE=str(key),
                        CLIP_CERT_FILE=str(self.cert),
                        CLIP_SERVER_IPV4=TARGET, CLIP_UDP_PORT=str(self.udp), CLIP_UDP_BIND=HOST,
                        CLIP_TLS_LISTEN=f"{HOST}:{self.tcp}", CLIP_MAX_DEVICES="1",
                        PATH=os.environ["PATH"])
        self.start()

    def start(self):
        self.child = subprocess.Popen([os.environ["CLIP_SERVER_BIN"]], env=self.env,
                                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.addCleanup(self.stop, self.child)
        until = time.monotonic() + 8
        while self.child.poll() is None and time.monotonic() < until:
            try:
                with self.connection(anonymous=True):
                    return
            except ConnectionRefusedError:
                time.sleep(0.03)
        self.fail("server could not bind CLIP_TLS_LISTEN")

    def stop(self, child):
        if child.returncode is not None and child.stdout.closed:
            return
        if child.poll() is None:
            child.terminate()
        try:
            log = child.communicate(timeout=6)[0]
        except subprocess.TimeoutExpired:
            child.kill()
            child.communicate()
            self.fail("server did not stop with active clients")
        finally:
            child.stdout.close()
        self.assertNotIn(self.token.encode(), log)
        self.assertNotIn(self.owner.encode(), log)
        self.assertEqual(child.returncode, 0, log.decode(errors="replace")[:200])
        return log

    def connection(self, seed=None, *, anonymous=False):
        sock = socket.create_connection((HOST, self.tcp), timeout=3)
        conn = self.context.wrap_socket(sock, server_hostname=getattr(self, "control_host", HOST))
        if not anonymous:
            try:
                authenticate(conn, seed or self.token)
            except Exception:
                conn.close()
                raise
        return conn

    def call(self, cmd, **params):
        with self.connection() as s:
            s.sendall(frame(dict(v=1, cmd=cmd, **params)))
            reply = response(s)
        self.assertEqual(reply.get("v"), 1)
        if not reply.get("ok"):
            self.fail("command " + cmd + " failed: " + str(reply.get("error")))
        return reply["data"]

    def test_control_and_mcp_use_only_the_public_dns_certificate(self):
        dns = "clip.example.org"
        standalone = self.context
        self.enable_mcp(dns)
        app = ssl.create_default_context(cafile=str(self.root / "public.pem"))
        app.set_alpn_protocols(["clip-control/1"])

        def connect(ctx, name):
            sock = socket.create_connection((HOST, self.tcp), timeout=3)
            return ctx.wrap_socket(sock, server_hostname=name)

        with connect(app, dns) as control, connect(self.public, dns) as public:
            self.assertEqual(control.selected_alpn_protocol(), "clip-control/1")
            self.assertEqual(public.selected_alpn_protocol(), "http/1.1")
            authenticate(control, self.token)
            self.assertEqual(control.getpeercert(True), public.getpeercert(True))
            control.sendall(frame(dict(v=1, cmd="target")))
            self.assertEqual(response(control)["data"]["account_id"], self.owner)
            public.sendall(f"GET /mcp HTTP/1.1\r\nHost: {dns}:{self.tcp}\r\n\r\n".encode())
            self.assertTrue(public.recv(128).startswith(b"HTTP/1.1 401"))
        for ctx, name in ((app, "other.example.org"), (app, HOST), (standalone, dns), (standalone, HOST)):
            with self.assertRaises(ssl.SSLCertVerificationError):
                connect(ctx, name).close()
        self.assertEqual(self.call("target")["account_id"], self.owner)

    def grant(self, device=DEVICE, **params):
        return self.call("grant", device=device, server=TARGET, port=self.udp,
                         permission="clip.upload", **params)

    @unittest.skipUnless(all(os.environ.get(name) for name in
                             ("CLIP_DTLS_LIVE", "CLIP_LIVE_OPUS", "CLIP_DTLS_SAMPLE")),
                         "requires the synthetic Clip live and archive producers")
    def test_sparse_live_archive_counts_only_missing_blocks(self):
        # Four SD parts, holes far beyond the first 32-bit ACK, and a short
        # final block. No microphone input or device data is used.
        import sqlite3
        grant = self.grant()
        credentials = grant["handle"].encode() + bytes.fromhex(grant["key"] + DEVICE + grant["scope_id"])
        fixture = subprocess.check_output([os.environ["CLIP_LIVE_OPUS"]], stderr=subprocess.DEVNULL)
        frames, frame, part, block = 50695, 82, 15000 * 82, 1120
        data = (fixture * 17)[:frames * frame]
        self.assertEqual(len(data), frames * frame)
        live = bytearray(data)
        holes = [(0, 9)] + [(i * 46 * 25, 25) for i in range(1, 44)]
        missing = set()
        for start, count in holes:
            lo, hi = start * frame, (start + count) * frame
            live[lo:hi] = bytes(hi - lo)
            for pos in range(lo, hi):
                missing.add((pos // part, pos % part // block))
        needed = sum(min(block, len(data) - i * part - b * block) for i, b in missing)
        upload = subprocess.run([os.environ["CLIP_DTLS_LIVE"], HOST, str(self.udp), SID, "--sparse"],
                                input=credentials + live, capture_output=True, timeout=120, check=True)
        batches = [json.loads(line) for line in upload.stdout.splitlines()[1:]]
        self.assertEqual(sum(b["confirmed"] for b in batches), frames - 1084)
        # Lose the live connection and all volatile session state before STOP.
        self.stop(self.child)
        self.start()
        stored = subprocess.run([os.environ["CLIP_DTLS_SAMPLE"], HOST, str(self.udp), SID,
                                 str(len(data)), str(block), "3", "0", "0", "4"],
                                input=credentials + data, capture_output=True, timeout=90, check=True)
        stats = json.loads(stored.stdout)
        self.assertEqual(stats["sent"] - stats["retransmits"], len(missing))
        db = sqlite3.connect((self.root / "data/clip.sqlite").as_uri() + "?mode=ro", uri=True)
        self.addCleanup(db.close)
        rows = [json.loads(v) for v, in db.execute(
            "SELECT v FROM kv WHERE bucket='file-v1' AND k LIKE '%.opus' ORDER BY k")]
        self.assertEqual([f["sha256"] for f in rows],
                         [hashlib.sha256(data[i:i+part]).hexdigest() for i in range(0, len(data), part)])
        self.assertEqual(sum(f["live_bytes"] for f in rows), len(data) - needed)
        self.assertEqual((stats["new_bytes"], stats["resumed"]), (needed, len(data) - needed))
        self.assertEqual(len(self.call("list", device=DEVICE, include_live=True, include_uploads=True)), 1)

    def test_partial_and_coalesced_frames_share_verified_session(self):
        req = frame(dict(v=1, cmd="target"))
        with self.connection() as s:
            self.assertEqual(s.selected_alpn_protocol(), "clip-control/1")
            for cut in (req[:1], req[1:3], req[3:9], req[9:]):
                s.sendall(cut)
            self.assertEqual(response(s), dict(v=1, ok=True, data=dict(
                account_id=self.owner, server=TARGET, port=self.udp,
                permission="clip.upload", trust="dtls12-psk-aes128ccm")))
            s.sendall(req + req)
            for _ in range(2):
                self.assertEqual(response(s)["data"]["account_id"], self.owner)
            s.sendall(frame(dict(v=1, cmd="target", auth="unexpected")))
            self.assertEqual(response(s)["error"], "invalid_request")

    def test_connection_requires_a_fresh_signature(self):
        with self.connection(anonymous=True) as sock:
            for body in (dict(v=1, cmd="target"), dict(v=1, cmd="target", auth="ClipControl " + self.token)):
                self.assertEqual(exchange(sock, body)["error"], "unauthorized")
            nonce = exchange(sock, dict(v=1, cmd="challenge"))["data"]["nonce"]
            good = proof(sock, self.token, nonce)
            self.assertTrue(exchange(sock, good)["ok"])
        with self.connection(anonymous=True) as sock:
            exchange(sock, dict(v=1, cmd="challenge"))
            self.assertEqual(exchange(sock, good)["error"], "unauthorized")
            nonce = exchange(sock, dict(v=1, cmd="challenge"))["data"]["nonce"]
            wrong = proof(sock, secrets.token_hex(32), nonce)
            wrong["public_key"] = good["public_key"]
            self.assertEqual(exchange(sock, wrong)["error"], "unauthorized")
            self.assertEqual(exchange(sock, proof(sock, self.token, nonce))["error"], "unauthorized")
            self.assertEqual(authenticate(sock, self.token), self.owner)

    def test_first_update_requires_phone_signature_but_no_recorder_registration(self):
        self.stop(self.child)
        firmware = self.root / "firmware"
        firmware.mkdir()
        image = bytes(range(256)) * 200
        digest = hashlib.sha256(image).hexdigest()
        release = dict(board="clip/nrf5340/cpuapp", version="1.4.12", bytes=len(image),
                       channel="test", hardware_verified=False, sha256=digest)
        (firmware / "current.json").write_text(json.dumps(release))
        (firmware / (digest + ".bin")).write_bytes(image)
        self.env["CLIP_FIRMWARE_DIR"] = str(firmware)
        self.start()

        with self.connection(anonymous=True) as sock:
            for body in (dict(v=1, cmd="firmware_info"),
                         dict(v=1, cmd="firmware_read", sha256=digest, offset=0)):
                self.assertEqual(exchange(sock, body)["error"], "unauthorized")
        self.assertEqual(self.call("firmware_info"), release)
        received = bytearray()
        with self.connection() as sock:
            while len(received) < len(image):
                reply = exchange(sock, dict(v=1, cmd="firmware_read", sha256=digest,
                                            offset=len(received)))["data"]
                self.assertEqual(reply["offset"], len(received))
                chunk = base64.b64decode(reply["base64"], validate=True)
                self.assertTrue(0 < len(chunk) <= 49152)
                received.extend(chunk)
            self.assertEqual(received, image)
            self.assertEqual(exchange(sock, dict(v=1, cmd="list", device=DEVICE))["error"], "denied")
        # The download must not consume the single recorder slot or link the phone.
        self.assertEqual(self.call("grant_status", device=DEVICE)["phone_count"], 0)
        self.assertTrue(self.call("register", device=DEVICE)["registered"])
        with self.connection(secrets.token_hex(32)) as other:
            self.assertTrue(exchange(other, dict(v=1, cmd="firmware_info"))["ok"])
            self.assertEqual(exchange(other, dict(v=1, cmd="list", device=DEVICE))["error"],
                             "unauthorized")

    def test_no_http_or_oversize_or_cleartext(self):
        for raw in (b"GET /v1/target HTTP/1.1\r\nHost: localhost\r\n\r\n",
                    struct.pack("!I", 0xffffffff), struct.pack("!I", 0)):
            with self.connection() as s:
                s.sendall(raw)
                self.assertEqual(s.recv(8), b"")
        with socket.create_connection((HOST, self.tcp), timeout=3) as s:
            s.sendall(frame(dict(v=1, cmd="target")))
            try:
                data = s.recv(512)
            except ConnectionResetError:
                data = b""
            self.assertNotIn(b"target", data)
            self.assertNotIn(b"HTTP", data)
        self.assertEqual(self.call("target")["server"], TARGET)

    def test_strict_arguments_and_scope(self):
        req = dict(v=1, cmd="grant", device=DEVICE, server=TARGET,
                   port=self.udp, permission="clip.upload")
        for extra in (dict(v=2), dict(port=0), dict(Port=443), dict(port=self.udp + 65536),
                      dict(permission="admin"), dict(server="192.0.2.9"), dict(owner=self.owner),
                      dict(rotate_scope=None), dict(device=None), dict(port=True),
                      dict(max_ttl_seconds=0), dict(max_ttl_seconds=31536001)):
            with self.connection() as s:
                s.sendall(frame({**req, **extra}))
                self.assertEqual(response(s)["error"], "invalid_request")
        raw = json.dumps(req).encode()
        for bad in (raw + raw, b'{"port":443,' + raw[1:], b"null", b"["*1200+b"]"*1200):
            with self.connection() as s:
                s.sendall(frame(bad))
                self.assertEqual(response(s)["error"], "invalid_request")
        self.assertFalse(self.call("grant_status", device=DEVICE)["pending"])
        self.assertFalse(self.call("grant_status", device="fedcba9876543210")["active"])
        for cmd in ("list", "live_status", "audio_info"):
            with self.connection() as s:
                s.sendall(frame(dict(v=1, cmd=cmd, device="fedcba9876543210")))
                self.assertEqual(response(s)["error"], "denied")

    def assert_renewal(self, g, rotated):
        self.assertEqual(rotated["scope_id"], g["scope_id"])
        self.assertNotEqual(rotated["handle"], g["handle"])
        identity = rotated["server"]
        packed = (bytes.fromhex(identity[3:]) if identity.startswith("id:")
                  else ipaddress.IPv4Address(identity).packed)
        message = b"clip-renew/1 " + struct.pack(
            "!BB4sHII", 1, 0, packed, self.udp,
            rotated["issued"], rotated["expires"])
        message += bytes.fromhex(DEVICE + rotated["scope_id"] + rotated["handle"] + rotated["key"])
        self.assertTrue(hmac.compare_digest(bytes.fromhex(rotated["renewal"]),
                                           hmac.digest(bytes.fromhex(g["key"]), message, "sha256")))

    def test_renewal_bound_to_phone_scope_and_exact_provisioning_bytes(self):
        g = self.grant()
        self.assertNotIn("renewal", g)
        self.assertTrue(self.call("grant_status", device=DEVICE)["renewable"])
        self.assert_renewal(g, self.grant(rotate_scope=g["scope_id"]))
        self.assertNotIn("renewal", self.call("grant_status", device=DEVICE))
        self.assertNotIn("renewal", self.grant())

    def test_dns_only_install_persists_identity_through_restart_and_domain_change(self):
        for name in ("CLIP_SERVER_IPV4", "CLIP_TLS_KEY_FILE", "CLIP_CERT_FILE"):
            self.env.pop(name)
        self.enable_mcp("initial.example.test")
        service = self.call("target")["server"]
        self.assertRegex(service, r"^id:[0-9a-f]{8}$")
        self.assertNotEqual(service, "id:00000000")
        args = dict(device=DEVICE, server=service, port=self.udp, permission="clip.upload")
        g = self.call("grant", **args)
        self.assertEqual(g["server"], service)
        self.enable_mcp("moved.example.test")
        self.assertEqual(self.call("target")["server"], service)
        self.assertEqual(self.call("mcp_status")["url"], self.origin + "/mcp")
        self.assert_renewal(g, self.call("grant", **args, rotate_scope=g["scope_id"]))

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_SAMPLE"), "build NCS host client for interoperability")
    def test_domain_switch_keeps_grant_and_pending_blocks(self):
        self.env.pop("CLIP_SERVER_IPV4")
        self.enable_mcp("first.example.test")
        g = self.call("grant", device=DEVICE, server=self.call("target")["server"],
                      port=self.udp, permission="clip.upload")
        auth = g["handle"].encode() + bytes.fromhex(g["key"] + DEVICE + g["scope_id"])

        def upload(cancel):
            return subprocess.run([os.environ["CLIP_DTLS_SAMPLE"], HOST, str(self.udp), SID,
                                   "131073", "1120", "16", "0", str(cancel)],
                                  input=auth, capture_output=True, timeout=30)

        self.assertEqual(upload(30000).returncode, 7)
        name = "next.example.test"
        self.enable_mcp(name)
        status = self.call("grant_status", device=DEVICE)
        self.assertEqual(status["route_host"], name)
        self.assertEqual(status["scope_id"], g["scope_id"])
        nonce = secrets.token_hex(16)
        reply = self.call("grant_route", device=DEVICE, scope_id=g["scope_id"], nonce=nonce, host=name)
        message = f"clip-route/1 {nonce} {name}".encode("ascii")
        self.assertEqual(reply["proof"], hmac.digest(bytes.fromhex(g["key"]), message, "sha256").hex())
        self.assertEqual(self.call("grant_status", device=DEVICE), status)
        result = upload(0)
        self.assertEqual(result.returncode, 0)
        self.assertGreater(json.loads(result.stdout)["resumed"], 0)
        self.assertEqual([row["session"] for row in self.call("list", device=DEVICE)], [SID])

    def test_first_setup_without_admin(self):
        account = self.call("target")["account_id"]
        self.assertEqual(account, self.owner)
        self.assertFalse(self.call("grant_status", device=DEVICE)["pending"])
        with self.connection() as sock:
            sock.sendall(frame(dict(v=1, cmd="grant", device=DEVICE, server=TARGET,
                                    port=self.udp, permission="clip.upload", max_ttl_seconds=2592000)))
            self.assertEqual(response(sock)["error"], "invalid_request")
        grant = self.grant()
        self.assertEqual(self.call("grant_status", device=DEVICE)["pending_scope_id"], grant["scope_id"])
        self.stop(self.child)
        self.start()
        self.assertEqual(self.call("target")["account_id"], account)
        other = secrets.token_hex(32)
        with self.connection(other) as sock:
            for op in ("grant_status", "grant", "revoke", "list", "audio_info", "live_status"):
                data = dict(v=1, cmd=op, device=DEVICE)
                if op == "grant":
                    data.update(server=TARGET, port=self.udp, permission="clip.upload")
                sock.sendall(frame(data))
                self.assertEqual(response(sock)["error"], "unauthorized")
        self.assertTrue(self.call("grant_status", device=DEVICE)["pending"])
        self.assertTrue(self.call("revoke", device=DEVICE)["revoked"])
        self.token = other
        self.assertFalse(self.call("grant_status", device=DEVICE)["pending"])
        self.assertNotEqual(self.grant()["scope_id"], grant["scope_id"])

    def test_concurrent_first_setup_is_atomic(self):
        for same_device in (True, False):
            barrier = threading.Barrier(6)
            def claim(i):
                device = DEVICE if same_device else f"feed{i:012x}"
                auth = secrets.token_hex(32)
                with self.connection(auth) as sock:
                    barrier.wait(timeout=5)
                    sock.sendall(frame(dict(v=1, cmd="grant", device=device,
                                            server=TARGET, port=self.udp, permission="clip.upload")))
                    result = response(sock)
                return device, auth, result.get("error", "ok")
            with ThreadPoolExecutor(6) as pool:
                replies = list(pool.map(claim, range(6)))
            self.assertEqual(sum(code == "ok" for _, _, code in replies), 1)
            expect = "unauthorized" if same_device else "device_limit"
            self.assertEqual(sum(code == expect for _, _, code in replies), 5)
            device, self.token = next((d, a) for d, a, code in replies if code == "ok")
            self.assertTrue(self.call("revoke", device=device)["revoked"])

    def test_default_quota_and_reduced_limit(self):
        self.stop(self.child)
        del self.env["CLIP_MAX_DEVICES"]
        self.start()
        def issue(sock, i, **extra):
            sock.sendall(frame(dict(v=1, cmd="grant", device=f"feed{i:012x}",
                                    server=TARGET, port=self.udp, permission="clip.upload", **extra)))
            return response(sock)
        with self.connection() as sock:
            for i in range(100):
                self.assertTrue(issue(sock, i)["ok"], i)
            self.assertEqual(issue(sock, 100)["error"], "device_limit")
            existing = issue(sock, 0)["data"]
            self.assertEqual(issue(sock, 100)["error"], "device_limit")
        self.stop(self.child)
        self.env["CLIP_MAX_DEVICES"] = "99"
        self.start()
        with self.connection() as sock:
            renewed = issue(sock, 0, rotate_scope=existing["scope_id"])
            self.assertEqual(renewed["data"]["scope_id"], existing["scope_id"])
            self.assertEqual(issue(sock, 100)["error"], "device_limit")
            self.assertTrue(self.call("revoke", device="feed000000000001")["revoked"])
            self.assertEqual(issue(sock, 100)["error"], "device_limit")
            self.assertTrue(self.call("revoke", device="feed000000000002")["revoked"])
            self.assertTrue(issue(sock, 100)["ok"])
            self.assertEqual(issue(sock, 101)["error"], "device_limit")

    def test_only_server_selects_grant_lifetime(self):
        grant = self.grant()
        self.assertEqual(grant["expires"] - grant["issued"], 365 * 86400)
        self.stop(self.child)
        self.env["CLIP_GRANT_TTL"] = "24h"
        self.start()
        grant = self.grant()
        self.assertEqual(grant["expires"] - grant["issued"], 86400)

    def test_grant_persistence_capacity_and_revoke(self):
        grant = self.grant()
        self.assertEqual(len(grant["key"]), 64)
        self.assertEqual(len(grant["handle"]), 32)
        self.stop(self.child)
        for db in (self.root / "data").glob("clip.sqlite*"):
            self.assertNotIn(grant["key"].encode(), db.read_bytes())
            self.assertNotIn(bytes.fromhex(grant["key"]), db.read_bytes())
        self.start()
        st = self.call("grant_status", device=DEVICE)
        self.assertTrue(st["pending"])
        self.assertFalse(st["active"])
        self.assertNotIn("key", st)
        self.assertNotIn("handle", st)
        other = "1234567890abcdef"
        with self.connection() as s:
            s.sendall(frame(dict(v=1, cmd="grant", device=other,
                                 server=TARGET, port=self.udp, permission="clip.upload")))
            self.assertEqual(response(s)["error"], "device_limit")
        self.assertTrue(self.call("revoke", device=DEVICE)["revoked"])
        self.assertFalse(self.call("grant_status", device=DEVICE)["pending"])

    def test_linked_phones_show_current_phone_without_exposing_identities(self):
        empty = self.call("grant_status", device=DEVICE)
        self.assertEqual(empty["linked_phones"], [])
        self.assertTrue(self.call("register", device=DEVICE)["registered"])
        current = self.call("grant_status", device=DEVICE)
        self.assertEqual(current["phone_limit"], 5)
        self.assertEqual(current["phone_count"], 1)
        self.assertEqual(len(current["linked_phones"]), 1)
        first = current["linked_phones"][0]
        self.assertEqual(set(first), {"current", "linked_at"})
        self.assertIs(first["current"], True)
        self.assertGreater(first["linked_at"], 0)
        with self.connection(secrets.token_hex(32)) as other:
            denied = exchange(other, dict(v=1, cmd="grant_status", device=DEVICE))
            self.assertEqual(denied["error"], "unauthorized")
            self.assertNotIn("data", denied)
        self.assertTrue(self.call("register", device=DEVICE)["registered"])
        self.stop(self.child)
        self.start()
        self.assertEqual(self.call("grant_status", device=DEVICE)["linked_phones"], [first])

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_SAMPLE") and os.environ.get("CLIP_OPUS_FIXTURE"),
                         "build the NCS host client and Opus fixture")
    def test_register_and_share_single_recording_on_five_phones(self):
        self.assertTrue(self.call("register", device=DEVICE)["registered"])
        self.assertTrue(self.call("register", device=DEVICE)["registered"])
        self.assertEqual(self.call("grant_status", device=DEVICE)["phone_count"], 1)
        g = self.grant()
        fixture = subprocess.check_output([os.environ["CLIP_OPUS_FIXTURE"]], timeout=80)
        self.assertEqual(len(fixture), 12800 * 82)
        auth = g["handle"].encode() + bytes.fromhex(g["key"] + DEVICE + g["scope_id"])

        def upload():
            data = subprocess.run([os.environ["CLIP_DTLS_SAMPLE"], HOST, str(self.udp), SID,
                                   str(len(fixture)), "1024", "16", "0", "0", "2"],
                                  input=auth + fixture, capture_output=True, timeout=45, check=True)
            return json.loads(data.stdout)

        upload()
        params = dict(device=DEVICE, session=SID, scope_id=g["scope_id"])
        for _ in range(100):
            meta = self.call("audio_info", **params)
            if meta["state"] != "preparing":
                break
            time.sleep(.1)
        self.assertEqual(meta["state"], "ready")
        self.assertEqual(meta["duration_ms"], 256000)
        history = self.call("list", device=DEVICE)
        self.assertEqual([item["session"] for item in history], [SID])
        self.assertEqual(history[0]["files"], 2)
        self.assertEqual(history[0]["duration_ms"], meta["duration_ms"])
        offset = 44 + 128 * 32000 - 400
        part = self.call("audio_read", offset=offset, length=1024, **params)
        self.assertEqual(len(base64.b64decode(part["base64"])), 1024)
        phones = [secrets.token_hex(32) for _ in range(5)]
        for index, phone in enumerate(phones):
            with self.connection(phone) as sock:
                def ask(cmd, **args):
                    return exchange(sock, dict(v=1, cmd=cmd, device=DEVICE, **args))
                self.assertEqual(ask("register")["error"], "unauthorized")
                self.assertEqual(ask("list")["error"], "unauthorized")
                start = ask("link_begin", scope_id=g["scope_id"])
                if index == 4:
                    self.assertEqual(start["error"], "phone_limit")
                    break
                ticket = start["data"]["ticket"]
                self.assertEqual(ask("link_finish", ticket=ticket)["error"], "verification_pending")
                self.assertEqual(upload()["new_bytes"], 0)
                self.assertEqual(ask("link_finish", ticket=ticket)["data"]["phone_count"], index + 2)
                self.assertTrue(ask("register")["data"]["registered"])
                self.assertFalse(ask("grant_status")["data"]["renewable"])
                self.assertEqual(ask("list")["data"], history)
                shared = ask("audio_read", scope_id=g["scope_id"], session=SID,
                             offset=offset, length=1024)["data"]
                self.assertEqual(shared, part)
        self.assertEqual(self.call("grant_status", device=DEVICE)["phone_count"], 5)
        # Each phone sees the same ordered rows, with exactly its own row marked.
        current_rows = set()
        dates = None
        for token in [self.token, *phones[:4]]:
            with self.connection(token) as sock:
                status = exchange(sock, dict(v=1, cmd="grant_status", device=DEVICE))["data"]
                rows = status["linked_phones"]
                self.assertEqual(len(rows), 5)
                self.assertTrue(all(set(row) == {"current", "linked_at"} for row in rows))
                linked = [row["linked_at"] for row in rows]
                self.assertEqual(linked, sorted(linked) if dates is None else dates)
                dates = linked
                marked = [i for i, row in enumerate(rows) if row["current"] is True]
                self.assertEqual(len(marked), 1)
                current_rows.update(marked)
        self.assertEqual(current_rows, set(range(5)))
        # A linked reader may request an ordinary grant with on-device approval.
        # Only the issuer can get a proof accepted by the silent renewal path.
        with self.connection(phones[0]) as sock:
            offered = exchange(sock, dict(v=1, cmd="grant", device=DEVICE,
                                          server=TARGET, port=self.udp,
                                          permission="clip.upload", rotate_scope=g["scope_id"]))
            self.assertNotIn("renewal", offered["data"])
        rotated = self.grant(rotate_scope=g["scope_id"])
        self.assert_renewal(g, rotated)
        auth = rotated["handle"].encode() + bytes.fromhex(rotated["key"] + DEVICE + g["scope_id"])
        self.assertEqual(upload()["new_bytes"], 0)
        self.assertEqual(self.call("list", device=DEVICE), history)
        self.assertEqual(self.call("grant_status", device=DEVICE)["phone_count"], 5)
        self.assertFalse(self.call("revoke", device=DEVICE)["released"])
        self.stop(self.child)
        self.start()
        with self.connection(phones[0]) as sock:
            self.assertEqual(exchange(sock, dict(v=1, cmd="list", device=DEVICE))["data"], history)
            self.assertEqual(exchange(sock, dict(v=1, cmd="audio_read", offset=offset,
                                                 length=1024, **params))["data"], part)
        data = self.root / "data"
        self.assertEqual(len(list(data.rglob("playback.wav"))), 1)
        self.assertEqual(len(list(data.rglob("*.opus"))), 2)

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_SAMPLE") and os.environ.get("CLIP_OPUS_FIXTURE"),
                         "build the NCS host client and Opus fixture")
    def test_upload_preview_before_commit_survives_restart_and_finishes_once(self):
        self.enable_mcp()
        g = self.grant()
        data = subprocess.check_output([os.environ["CLIP_OPUS_FIXTURE"]], timeout=80)
        proof = g["handle"].encode() + bytes.fromhex(g["key"] + DEVICE + g["scope_id"])
        args = dict(device=DEVICE, scope_id=g["scope_id"], session=SID)
        page = dict(device=DEVICE, include_live=True, include_uploads=True)

        def transfer(stop):
            p = subprocess.run([os.environ["CLIP_DTLS_SAMPLE"], HOST, str(self.udp), SID,
                                str(len(data)), "1024", "16", "0", str(stop), "2"],
                               input=proof + data, capture_output=True, timeout=45)
            self.assertEqual(p.returncode, 7 if stop else 0, p.stderr[:120])
            return json.loads(p.stdout)

        def playable(minimum):
            for _ in range(150):
                info = self.call("audio_info", **args)
                if info["state"] == "ready" and info["duration_ms"] >= minimum:
                    return info
                time.sleep(.04)
            self.fail("preview did not advance")

        transfer(64000)
        self.call("live_set", device=DEVICE, scope_id=g["scope_id"], allowed=False)
        first = playable(10000)
        self.assertLess(first["duration_ms"], 128000)
        self.assertTrue(first["uploading"])
        self.assertFalse(first["streaming"])
        row, = self.call("list", **page)
        self.assertTrue(row["uploading"])
        groups = self.call("list", grouped=True, **page)
        self.assertFalse(groups["recordings"])
        self.assertEqual([r["session"] for r in groups["previews"]], [SID])
        self.assertTrue(groups["previews"][0]["uploading"])
        self.assertFalse(self.call("list", device=DEVICE))
        self.assertFalse(self.call("list", before=SID, **page))
        self.assertFalse(list((self.root / "data").rglob("0001.opus")))
        pin = {k: first[k] for k in ("snapshot_id", "snapshot_bytes")}
        chunk = dict(offset=0, length=4096)
        prefix = self.call("audio_read", **args, **pin, **chunk)["base64"]
        wav = base64.b64decode(prefix, validate=True)
        self.assertTrue(wav.startswith(b"RIFF"))
        self.assertEqual(struct.unpack_from("<I", wav, 40)[0] + 44, pin["snapshot_bytes"])
        self.assertTrue(any(wav[44:]))
        token = self.authorize()["access_token"]

        def tool(name, **options):
            return self.rpc(token, "tools/call", {"name": name, "arguments": options})[2]["result"]["structuredContent"]

        preview, = tool("list_recordings")["recordings"]
        self.assertEqual(preview["state"], "uploading")
        self.assertEqual((preview["mark_count"], preview["marks"]), (0, []))
        self.assertEqual(tool("download_audio", recording_id=preview["id"], **pin, **chunk)["base64"], prefix)
        self.stop(self.child)
        self.start()
        self.assertEqual(self.call("audio_read", **args, **pin, **chunk)["base64"], prefix)
        self.assertGreater(transfer(700000)["resumed"], 0)
        self.assertGreater(playable(130000)["duration_ms"], first["duration_ms"])
        self.assertEqual(self.call("audio_read", **args, **pin, **chunk)["base64"], prefix)
        self.assertGreater(transfer(0)["resumed"], 0)
        final = playable(256000)
        self.assertNotIn("live", final)
        self.assertEqual(final["duration_ms"], 256000)
        self.assertEqual(self.call("audio_read", **args, **pin, **chunk)["base64"], prefix)
        self.assertEqual(base64.b64decode(self.call("audio_read", **args, **chunk)["base64"])[44:], wav[44:])
        saved, = self.call("list", **page)
        self.assertIn("committed_at", saved)
        groups = self.call("list", grouped=True, **page)
        self.assertFalse(groups["previews"])
        self.assertEqual([r["session"] for r in groups["recordings"]], [SID])
        complete, = tool("list_recordings")["recordings"]
        self.assertEqual(complete["id"], preview["id"])
        self.assertIn("uploaded_at", complete)
        self.assertEqual((complete["mark_count"], complete["marks"]), (1, [7]))
        self.call("revoke", device=DEVICE)
        self.assertFalse(list((self.root / "data").rglob("upload.wav")))

    @unittest.skipUnless(os.environ.get("CLIP_DTLS_SAMPLE"), "build NCS host client for interoperability")
    def test_firmware_dtls_resume_and_tls_history(self):
        g = self.grant()
        def upload(grant, cancel=0, expected=0):
            auth = grant["handle"].encode() + bytes.fromhex(grant["key"] + DEVICE + grant["scope_id"])
            proc = subprocess.run([os.environ["CLIP_DTLS_SAMPLE"], HOST, str(self.udp), SID,
                                   "131073", "1120", "16", "0", str(cancel)],
                                  input=auth, capture_output=True, timeout=30)
            self.assertEqual(proc.returncode, expected, proc.stderr[:120])
            return json.loads(proc.stdout) if proc.stdout else {}
        upload(g, 30000, 7)
        self.assertEqual(self.call("list", device=DEVICE), [])
        self.stop(self.child)
        self.start()
        self.assertGreater(upload(g)["resumed"], 0)
        self.assertEqual(upload(g)["new_bytes"], 0)
        receipt, = self.call("list", device=DEVICE, limit=1)
        self.assertEqual(receipt["session"], SID)
        self.assertEqual(receipt["audio_bytes"], 131073)
        self.assertEqual(self.call("list", device=DEVICE, before=SID), [])
        rows = self.call("receipts", device=DEVICE, session=SID, start=1)
        self.assertEqual([r["file"] for r in rows], ["0001.opus", "marks.bin"])
        audio = bytes((i*31+i//113+17) % 256 for i in range(131073))
        self.assertEqual(rows[0]["sha256"], hashlib.sha256(audio).hexdigest())
        # After a real DTLS HELLO, an unrelated phone cannot reclaim,
        # read or revoke even if it knows the recorder ID and session.
        other = secrets.token_hex(32)
        with self.connection(other) as sock:
            for op in ("grant_status", "grant", "list", "receipts", "audio_read", "live_set", "revoke"):
                request = dict(v=1, cmd=op, device=DEVICE)
                if op == "grant":
                    request.update(server=TARGET, port=self.udp, permission="clip.upload")
                sock.sendall(frame(request))
                self.assertEqual(response(sock)["error"], "unauthorized")
            sock.sendall(frame(dict(v=1, cmd="grant", device="feed0000000000cc",
                                    server=TARGET, port=self.udp, permission="clip.upload")))
            self.assertEqual(response(sock)["error"], "device_limit")
        rotated = self.grant(rotate_scope=g["scope_id"])
        self.assert_renewal(g, rotated)
        self.assertEqual(upload(rotated)["new_bytes"], 0)
        self.assertTrue(self.call("live_status", device=DEVICE)["allowed"])
        self.assertTrue(self.call("live_set", device=DEVICE, scope_id=g["scope_id"], allowed=True)["allowed"])
        # Membership must be checked again even on a TLS connection
        # authenticated before revocation.
        request = frame(dict(v=1, cmd="list", device=DEVICE, include_live=True))
        with self.connection() as reader:
            reader.sendall(request)
            self.assertEqual(response(reader)["data"], [receipt])
            self.assertTrue(self.call("revoke", device=DEVICE)["released"])
            reader.sendall(request)
            denied = response(reader)
            self.assertFalse(denied["ok"])
            self.assertEqual(denied["error"], "denied")
            self.assertNotIn("data", denied)
        upload(rotated, expected=3)


if __name__ == "__main__":
    unittest.main()
