#!/usr/bin/env python3
"""One-time isolated test deployment. Never print secrets or place them in git."""
import argparse
import ipaddress
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
from secrets import token_bytes

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

parser = argparse.ArgumentParser()
parser.add_argument("--ipv4", required=True, type=ipaddress.IPv4Address)
parser.add_argument("--private", required=True, type=Path)
parser.add_argument("--tunnel-only", action="store_true", help="add a separate test management identity to an existing deployment")
args = parser.parse_args()
os.umask(0o077)
root = args.private.resolve()
if root.is_relative_to(Path(__file__).resolve().parents[2]):
    parser.error("use an external private directory")
if args.tunnel_only:
    if not (root / "api/master").exists() or (root / "api/tunnel.key").exists():
        parser.error("requires an existing test instance and no previous tunnel key")
else:
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
api = root / "api"
if not args.tunnel_only:
    api.mkdir()
now = datetime.now(timezone.utc)
pem = serialization.Encoding.PEM


def name(cn):
    return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])


def base(cn, key):
    return (x509.CertificateBuilder().subject_name(name(cn)).issuer_name(name("Clip isolated test CA"))
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - timedelta(minutes=10)).not_valid_after(now + timedelta(days=30))
            .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), False))


# The CA signing key is intentionally ephemeral. Only the public anchor is retained.
ca_key = ec.generate_private_key(ec.SECP256R1())
ca = (base("Clip isolated test CA", ca_key)
      .add_extension(x509.BasicConstraints(ca=True, path_length=0), True)
      .add_extension(x509.KeyUsage(False, False, False, False, False, True, True, None, None), True)
      .sign(ca_key, hashes.SHA256()))
if args.tunnel_only:
    (root / "tunnel-ca.pem").write_bytes(ca.public_bytes(pem))
    (root / "tunnel-ca.cer").write_bytes(ca.public_bytes(serialization.Encoding.DER))
    identities = [(api, "127.0.0.1", x509.IPAddress(ipaddress.IPv4Address("127.0.0.1")))]
else:
    (api / "test-ca.pem").write_bytes(ca.public_bytes(pem))
    (root / "test-ca.cer").write_bytes(ca.public_bytes(serialization.Encoding.DER))
    identities = [(api, str(args.ipv4), x509.IPAddress(args.ipv4))]
stem = "tunnel" if args.tunnel_only else "server"
for location, cn, alt in identities:
    key = ec.generate_private_key(ec.SECP256R1())
    cert = (base(cn, key)
            .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()), False)
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), True)
            .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), False)
            .add_extension(x509.SubjectAlternativeName([alt]), False)
            .sign(ca_key, hashes.SHA256()))
    (location / f"{stem}.pem").write_bytes(cert.public_bytes(pem))
    (location / f"{stem}.key").write_bytes(key.private_bytes(
        pem, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
if args.tunnel_only:
    raise SystemExit(0)
(api / "master").write_bytes(token_bytes(32))
