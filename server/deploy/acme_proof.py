"""Generate only the short-lived, self-signed RFC 8737/8738 validation leaf."""
from datetime import datetime, timedelta, timezone
import ipaddress
import re

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec


def pem_key(key):
    return key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                             serialization.NoEncryption())


def subject_name(identifier):
    if isinstance(identifier, ipaddress.IPv4Address):
        return x509.IPAddress(identifier)
    if (not isinstance(identifier, str) or not 1 <= len(identifier) <= 253 or "." not in identifier
            or identifier.rsplit(".", 1)[-1].isdigit()
            or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                       for part in identifier.split("."))):
        raise ValueError("Expected one canonical DNS name or IPv4 address")
    return x509.DNSName(identifier)


def create_proof(identifier, digest):
    san = subject_name(identifier)
    if len(digest) != 32:
        raise ValueError("Expected a SHA-256 digest")
    key = ec.generate_private_key(ec.SECP256R1())
    now = datetime.now(timezone.utc)
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Clip ACME proof")])
    # RFC 8737 section 3. The extension encloses a DER OCTET STRING of length 32.
    extension = x509.UnrecognizedExtension(x509.ObjectIdentifier("1.3.6.1.5.5.7.1.31"),
                                           b"\x04\x20" + digest)
    proof = (x509.CertificateBuilder().issuer_name(name).subject_name(name)
             .serial_number(x509.random_serial_number()).public_key(key.public_key())
             .not_valid_before(now - timedelta(minutes=2)).not_valid_after(now + timedelta(minutes=10))
             .add_extension(x509.SubjectAlternativeName([san]), critical=True)
             .add_extension(extension, critical=True).sign(key, hashes.SHA256()))
    return proof.public_bytes(serialization.Encoding.PEM), pem_key(key)
