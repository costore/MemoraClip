"""Real TLS handshakes against the server and a local ACME test authority."""
import base64
from datetime import datetime, timedelta, timezone
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization as pem
from cryptography.hazmat.primitives.asymmetric import ec, utils

HOST = "127.0.0.1"
NAME = "recorder.example.org"
ACCOUNT = "/account/42"
TOKEN = "test_validator_only_0123456789abcdef"


def b64(data):
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def unb64(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def key():
    return ec.generate_private_key(ec.SECP256R1())


def secret(k):
    return k.private_bytes(pem.Encoding.PEM, pem.PrivateFormat.PKCS8, pem.NoEncryption())


def free_port(kind):
    with socket.socket(socket.AF_INET, kind) as sock:
        sock.bind((HOST, 0))
        return sock.getsockname()[1]


class AcmeHandler(BaseHTTPRequestHandler):
    """Minimal RFC 8555 responder. No external requests or real credentials."""
    def log_message(self, *args):
        pass

    def reply(self, body, code=200, location=None, retry=None):
        fixture = self.server.fixture
        nonce = b64(os.urandom(20))
        fixture.nonces.add(nonce)
        is_cert = isinstance(body, bytes)
        if not is_cert:
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/pem-certificate-chain" if is_cert else
                         "application/problem+json" if code >= 400 else "application/json")
        self.send_header("Replay-Nonce", nonce)
        if location:
            self.send_header("Location", fixture.url + location)
        if retry:
            self.send_header("Retry-After", str(retry))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        f = self.server.fixture
        f.calls.append(self.path)
        if self.path == "/directory":
            self.reply({k: f.url + "/" + k for k in ("newAccount", "newNonce", "newOrder")})
        else:
            self.reply({}, 404)

    def do_HEAD(self):
        self.reply({}, 200 if self.path == "/newNonce" else 400)

    def do_POST(self):
        f = self.server.fixture
        f.calls.append(self.path)
        try:
            f.assertEqual(self.headers["Content-Type"], "application/jose+json")
            jws = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            hdr = json.loads(unb64(jws["protected"]))
            f.assertEqual(hdr["url"], f.url + self.path)
            f.assertEqual(hdr["alg"], "ES256")
            f.nonces.remove(hdr["nonce"])
            sig = unb64(jws["signature"])
            f.assertEqual(len(sig), 64)
            f.account.public_key().verify(utils.encode_dss_signature(
                int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big")),
                (jws["protected"] + "." + jws["payload"]).encode(), ec.ECDSA(hashes.SHA256()))
            body = json.loads(unb64(jws["payload"])) if jws["payload"] else None
            if self.path == "/newAccount":
                f.assertEqual(body, {"onlyReturnExisting": True})
                f.assertNotIn("kid", hdr)
                f.assertEqual(hdr["jwk"], f.jwk)
                self.reply({"status": "valid"}, location=ACCOUNT)
                return
            f.assertNotIn("jwk", hdr)
            f.assertEqual(hdr["kid"], f.url + ACCOUNT)
            identifier = {"type": "dns", "value": NAME}
            order = {"identifiers": [identifier], "authorizations": [f.url + "/authz"],
                     "finalize": f.url + "/finalize"}
            if self.path == "/newOrder":
                f.assertEqual(body["identifiers"], [identifier])
                if f.mode == "badNonce" and f.calls.count("/newOrder") == 1:
                    self.reply({"type": "urn:ietf:params:acme:error:badNonce"}, 400)
                    return
                if f.mode == "limited":
                    self.reply({"type": "urn:ietf:params:acme:error:rateLimited"}, 429, retry=7200)
                    return
                if f.mode == "off_origin":
                    order["finalize"] = "https://untrusted.invalid/finalize"
                self.reply(dict(order, status="pending"), 201, location="/order")
            elif self.path == "/authz":
                f.assertIsNone(body)
                if f.mode == "foreign":
                    identifier["value"] = "wrong.example.org"
                self.reply({"status": "valid" if f.proved else "pending", "identifier": identifier,
                            "challenges": [{"type": "tls-alpn-01", "token": TOKEN,
                                            "url": f.url + "/validate", "status": "pending"}]})
            elif self.path == "/validate":
                f.assertEqual(body, {})
                f.check_proof()
                f.proved = True
                self.reply({"status": "processing"})
            elif self.path == "/order":
                f.assertIsNone(body)
                if f.issued:
                    self.reply(dict(order, status="valid", certificate=f.url + "/cert"))
                else:
                    self.reply(dict(order, status="ready" if f.proved else "pending"))
            elif self.path == "/finalize":
                f.assertTrue(f.proved)
                csr = x509.load_der_x509_csr(unb64(body["csr"]))
                f.assertTrue(csr.is_signature_valid)
                f.assertEqual(list(csr.extensions.get_extension_for_class(
                    x509.SubjectAlternativeName).value), [x509.DNSName(NAME)])
                f.assertNotEqual(csr.public_key().public_numbers(), f.account.public_key().public_numbers())
                f.assertNotEqual(csr.public_key().public_numbers(), f.original.public_key().public_numbers())
                public = key().public_key() if f.mode == "wrong_key" else csr.public_key()
                san = x509.DNSName("other.example.org" if f.mode == "wrong_san" else NAME)
                f.issued = f.cert(public, san, days=1 if f.mode == "older" else 90,
                                  untrusted=f.mode == "untrusted")
                self.reply(dict(order, status="processing"), retry=1)
            elif self.path == "/cert":
                f.assertIsNone(body)
                f.assertTrue(f.issued)
                self.reply(f.issued + f.ca_pem)
            else:
                f.fail("unexpected POST")
        except Exception as error:
            f.errors.append(type(error).__name__ + " at " + self.path)
            self.reply({}, 400)

@unittest.skipUnless(os.environ.get("CLIP_RENEWAL_BIN"), "run with the loopback renewal fixture")
class Renewal(unittest.TestCase):
    def cert(self, public, san, days=90, untrusted=False):
        now = datetime.now(timezone.utc)
        ca = san is None
        return (x509.CertificateBuilder()
                .issuer_name(self.issuer)
                .subject_name(self.issuer if ca else x509.Name([x509.NameAttribute(
                    x509.NameOID.COMMON_NAME, str(san.value))]))
                .serial_number(x509.random_serial_number()).public_key(public)
                .not_valid_before(now - timedelta(days=90-days if days <= 90 else 1, minutes=1))
                .not_valid_after(now + timedelta(days=days))
                .add_extension(x509.BasicConstraints(ca=ca, path_length=None), True)
                .add_extension(x509.SubjectKeyIdentifier.from_public_key(public), False)
                .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(self.ca.public_key()), False)
                .add_extension(x509.SubjectAlternativeName([san or x509.DNSName("ca.example.org")]), False)
                .sign(key() if untrusted else self.ca, hashes.SHA256()).public_bytes(pem.Encoding.PEM))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.now = self.root / "issued"
        self.now.mkdir(mode=0o700)
        self.current = self.now / "current.pem"
        self.original, self.account, self.ca, local = key(), key(), key(), key()
        self.issuer = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Test root")])
        self.ca_pem = self.cert(self.ca.public_key(), None, days=365)
        self.calls, self.errors, self.nonces = [], [], set()
        self.mode, self.issued, self.proved = "normal", None, False
        self.validating = threading.Event()
        self.allow_proof = threading.Event()
        n = self.account.public_key().public_numbers()
        self.jwk = {"kty": "EC", "crv": "P-256",
                    "x": b64(n.x.to_bytes(32, "big")), "y": b64(n.y.to_bytes(32, "big"))}
        self.set_leaf(10)
        for filename, data in {"root.pem": self.ca_pem, "master": os.urandom(32),
                               "account.pem": secret(self.account), "boot.key": secret(self.original),
                               "test.pem": self.cert(local.public_key(), x509.IPAddress(ipaddress.ip_address(HOST))),
                               "test.key": secret(local)}.items():
            self.put(filename, data)
        self.tcp = free_port(socket.SOCK_STREAM)
        self.env = dict(CLIP_DATA_DIR=str(self.root / "data"), CLIP_MASTER_FILE=str(self.root / "master"),
                        CLIP_TLS_KEY_FILE=str(self.root / "boot.key"), CLIP_CERT_FILE=str(self.root / "boot.pem"),
                        CLIP_SERVER_IPV4="192.0.2.17", CLIP_UDP_PORT=str(free_port(socket.SOCK_DGRAM)),
                        CLIP_UDP_BIND=HOST, CLIP_TLS_LISTEN=f"{HOST}:{self.tcp}",
                        CLIP_MCP_ORIGIN="https://" + NAME, CLIP_MCP_CERT_FILE=str(self.root / "boot.pem"),
                        CLIP_MCP_KEY_FILE=str(self.root / "boot.key"),
                        CLIP_ACME_ACCOUNT_FILE=str(self.root / "account.pem"),
                        CLIP_ACME_DIR=str(self.now), PATH=os.environ["PATH"])
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(self.root / "test.pem", self.root / "test.key")
        self.http = ThreadingHTTPServer((HOST, 0), AcmeHandler)
        self.http.socket = ctx.wrap_socket(self.http.socket, server_side=True)
        self.http.fixture = self
        self.url = "https://%s:%d" % self.http.server_address
        thread = threading.Thread(target=self.http.serve_forever, args=(0.03,), daemon=True)
        thread.start()
        self.addCleanup(self.http.server_close)
        self.addCleanup(self.http.shutdown)

    def put(self, name, data):
        path = self.root / name
        path.write_bytes(data)
        path.chmod(0o600)

    def set_leaf(self, days):
        self.leaf = self.cert(self.original.public_key(), x509.DNSName(NAME), days)
        self.put("boot.pem", self.leaf + self.ca_pem)

    def wait_for(self, predicate, seconds=8):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            self.assertFalse(self.errors, self.errors)
            if self.child.poll() is not None:
                self.fail("fixture stopped: " + self.log.read_text()[:100])
            try:
                if predicate():
                    return
            except (OSError, ValueError):
                pass
            time.sleep(0.025)
        self.fail("timeout: " + repr(self.calls) + " " + self.log.read_text()[:180])

    def start(self, mode="normal", expired=False):
        self.mode = mode
        self.log = self.root / "progress.log"
        with self.log.open("wb") as out:
            self.child = subprocess.Popen([os.environ["CLIP_RENEWAL_BIN"], self.url + "/directory",
                                           str(self.root / "root.pem")], stdout=out, stderr=out, env=self.env)
        self.addCleanup(self.stop, self.child)
        self.wait_for(lambda: self.validating.is_set() if expired else self.serial("clip-control/1"))

    def stop(self, child):
        self.allow_proof.set()
        if child.poll() is None:
            child.terminate()
            self.assertEqual(child.wait(timeout=6), 0)
        log = self.log.read_text()
        for data in ("PRIVATE KEY", self.jwk["x"], TOKEN, ACCOUNT):
            self.assertNotIn(data, log)

    def connect(self, protocol, name=NAME):
        ctx = ssl.create_default_context(cafile=str(self.root / "root.pem"))
        if "acme-tls/1" in protocol:
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE  # Inspect the RFC 8737 self-signed proof directly.
        ctx.set_alpn_protocols(protocol.split(","))
        sock = socket.create_connection((HOST, self.tcp), timeout=2)
        return ctx.wrap_socket(sock, server_hostname=name)

    def serial(self, protocol):
        with self.connect(protocol) as sock:
            self.assertEqual(sock.selected_alpn_protocol(), protocol)
            return x509.load_der_x509_certificate(sock.getpeercert(True)).serial_number

    def check_proof(self):
        self.validating.set()
        self.assertTrue(self.allow_proof.wait(timeout=6))
        with self.connect("acme-tls/1") as sock:
            self.assertEqual(sock.selected_alpn_protocol(), "acme-tls/1")
            proof = x509.load_der_x509_certificate(sock.getpeercert(True))
            self.assertEqual(list(proof.extensions.get_extension_for_class(
                x509.SubjectAlternativeName).value), [x509.DNSName(NAME)])
            thumb = b64(hashlib.sha256(json.dumps(self.jwk, separators=(",", ":"), sort_keys=True).encode()).digest())
            expected = hashlib.sha256((TOKEN + "." + thumb).encode()).digest()
            ext = proof.extensions.get_extension_for_oid(x509.ObjectIdentifier("1.3.6.1.5.5.7.1.31"))
            self.assertTrue(ext.critical)
            self.assertEqual(ext.value.value, b"\x04\x20" + expected)
            proof.public_key().verify(proof.signature, proof.tbs_certificate_bytes, ec.ECDSA(hashes.SHA256()))
        self.reject_proof("acme-tls/1", "elsewhere.example.org")
        self.reject_proof("acme-tls/1,http/1.1", NAME)

    def reject_proof(self, alpn, name):
        with self.assertRaises((ssl.SSLError, ConnectionResetError)):
            with self.connect(alpn, name):
                self.fail("proof leaked")

    def assert_active(self, cert):
        for protocol in ("http/1.1", "clip-control/1"):
            self.assertEqual(self.serial(protocol), x509.load_pem_x509_certificate(cert).serial_number)
        self.reject_proof("acme-tls/1", NAME)

    def test_rollover_keeps_connection_and_survives_restart(self):
        self.start("badNonce")
        self.wait_for(self.validating.is_set)
        with self.connect("http/1.1") as live:
            old = self.serial("clip-control/1")
            self.assertEqual(old, x509.load_pem_x509_certificate(self.leaf).serial_number)
            self.allow_proof.set()
            self.wait_for(lambda: self.current.exists() and self.serial("clip-control/1") != old)
            self.assert_active(self.issued)
            live.sendall(("GET /.well-known/oauth-authorization-server HTTP/1.1\r\nHost: " + NAME +
                          "\r\nConnection: close\r\n\r\n").encode())
            self.assertIn(b" 200 ", live.recv(1024))
        self.assertEqual(self.calls.count("/newOrder"), 2)
        self.assertEqual(self.current.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(secret(self.account), self.current.read_bytes())
        self.assertEqual((self.root / "boot.key").read_bytes(), secret(self.original))
        self.stop(self.child)
        self.calls.clear()
        self.start()
        self.assert_active(self.issued)
        self.assertFalse(self.calls)

    def test_fresh_does_not_issue(self):
        self.set_leaf(89)
        self.start()
        self.assert_active(self.leaf)
        self.assertFalse(self.calls)
        self.assertFalse(self.current.exists())

    def test_offline_until_expired_recovers_on_boot(self):
        self.set_leaf(-1)
        self.start(expired=True)
        self.allow_proof.set()
        self.wait_for(self.current.exists)
        self.assert_active(self.issued)

    def test_blocked_storage_keeps_previous_certificate(self):
        self.start()
        self.wait_for(self.validating.is_set)
        self.current.mkdir()
        self.allow_proof.set()
        self.wait_for(lambda: "storage failed" in self.log.read_text())
        self.assert_active(self.leaf)
        self.assertTrue(self.current.is_dir())
        self.assertFalse(list(self.now.glob("current.pem.*")))

    def test_bad_cached_bundle_falls_back(self):
        self.set_leaf(85)
        self.put("issued/current.pem", self.leaf + secret(key()))
        self.start()
        self.assert_active(self.leaf)
        self.assertFalse(self.calls)

    def check_failure(self, mode):
        self.put("issued/current.pem", self.leaf + self.ca_pem + secret(self.original))
        before = self.current.read_bytes()
        self.allow_proof.set()
        self.start(mode)
        self.wait_for(lambda: "retry" in self.log.read_text())
        self.assert_active(self.leaf)
        self.assertEqual(self.current.read_bytes(), before)
        self.assertEqual(self.calls.count("/newOrder"), 1)
        self.assertEqual(self.calls.count("/validate"), int(mode in (
            "wrong_key", "wrong_san", "older", "untrusted")))
        if mode in ("off_origin", "foreign", "limited"):
            self.assertNotIn("/finalize", self.calls)

    def test_untrusted_chain(self):
        self.check_failure("untrusted")

    def test_wrong_key(self):
        self.check_failure("wrong_key")

    def test_wrong_name(self):
        self.check_failure("wrong_san")

    def test_shorter_validity(self):
        self.check_failure("older")

    def test_wrong_authz(self):
        self.check_failure("foreign")

    def test_off_origin(self):
        self.check_failure("off_origin")

    def test_rate_limit_survives_restart(self):
        self.check_failure("limited")
        self.assertIn("7200", self.log.read_text())
        self.stop(self.child)
        self.calls.clear()
        self.start()
        self.assert_active(self.leaf)
        self.assertFalse(self.calls)


if __name__ == "__main__":
    unittest.main()
