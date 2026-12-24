#!/usr/bin/env python3
"""Issue a Let's Encrypt domain certificate through the running Clip TLS listener.

Run this on the deployment host. No account or certificate key leaves the host.
The staging mode validates the real name without installing any untrusted chain.
"""
import argparse
from datetime import datetime, timedelta, timezone
import fcntl
import hashlib
import ipaddress
import os
from pathlib import Path
import socket
import ssl
import sys
import tempfile

from acme import challenges, client, errors, messages
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
import josepy

from acme_proof import create_proof, pem_key, subject_name
import configure_mcp as config


TERMS = "https://letsencrypt.org/documents/LE-SA-v1.8-July-06-2026.pdf"
LIVE = "https://acme-v02.api.letsencrypt.org/directory"
STAGING = "https://acme-staging-v02.api.letsencrypt.org/directory"
PROTOCOL = "acme-tls/1"


@challenges.ChallengeResponse.register
class AlpnResponse(challenges.KeyAuthorizationChallengeResponse):
    typ = "tls-alpn-01"


@challenges.Challenge.register
class AlpnChallenge(challenges.KeyAuthorizationChallenge):
    typ = "tls-alpn-01"
    response_cls = AlpnResponse

    def validation(self, account_key, **kwargs):
        return hashlib.sha256(self.key_authorization(account_key).encode("ascii")).digest()


def account(directory, staging, accept_terms, *, require_shortlived=True):
    name = "staging-account.pem" if staging else "account.pem"
    path = directory / name
    if path.is_symlink():
        raise ValueError("Unexpected account key link")
    if path.exists():
        if not path.is_file() or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077:
            raise ValueError("ACME account key is not private")
        key = serialization.load_pem_private_key(path.read_bytes(), password=None)
    else:
        if not accept_terms:
            raise ValueError("Initial registration requires --agree-tos after reviewing " + TERMS)
        key = ec.generate_private_key(ec.SECP256R1())
        config.put(path, pem_key(key))

    net = client.ClientNetwork(key=josepy.JWKEC(key=key), alg=josepy.ES256,
                               user_agent="MemoraClip-ACME/1", timeout=25)
    metadata = client.ClientV2.get_directory(STAGING if staging else LIVE, net)
    if metadata.meta.terms_of_service != TERMS:
        raise ValueError("Subscriber agreement changed. Review the new terms before proceeding")
    if require_shortlived and "shortlived" not in (metadata.meta.profiles or {}):
        raise ValueError("Issuer does not offer the shortlived profile")
    issuer = client.ClientV2(metadata, net=net)
    if accept_terms:
        try:
            issuer.new_account(messages.NewRegistration.from_data(terms_of_service_agreed=True))
        except errors.ConflictError:
            issuer.query_registration(messages.RegistrationResource(body=messages.Registration()))
    else:
        issuer.query_registration(messages.RegistrationResource(body=messages.Registration()))
    return issuer


def validate_dns(domain, ip):
    if not isinstance(subject_name(domain), x509.DNSName):
        raise ValueError("Expected a DNS name")
    answers = socket.getaddrinfo(domain, 443, type=socket.SOCK_STREAM)
    if {ipaddress.ip_address(answer[4][0]) for answer in answers} != {ip}:
        raise ValueError("DNS must resolve only to this Clip server's public IPv4 address")


def verify_proof(address, identifier, cert):
    # The proof is self-signed by definition. Pin its exact DER representation
    # only for the one-off ACME handshake. HTTPS always uses the system roots.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.set_alpn_protocols([PROTOCOL])
    expected = ssl.PEM_cert_to_DER_cert(cert.decode("ascii"))
    sni = identifier if isinstance(identifier, str) else identifier.reverse_pointer
    with socket.create_connection(address, timeout=6) as sock, \
         ctx.wrap_socket(sock, server_hostname=sni) as tls:
        if tls.selected_alpn_protocol() != PROTOCOL or tls.getpeercert(binary_form=True) != expected:
            raise ValueError("Listener did not serve the expected ACME proof")


def order(issuer, identifier, address, proof_file):
    san = subject_name(identifier)
    is_ip = isinstance(san, x509.IPAddress)
    key = ec.generate_private_key(ec.SECP256R1())
    csr = (x509.CertificateSigningRequestBuilder().subject_name(x509.Name([]))
           .add_extension(x509.SubjectAlternativeName([san]), critical=False)
           .sign(key, hashes.SHA256()).public_bytes(serialization.Encoding.PEM))
    pending = issuer.new_order(csr, profile="shortlived" if is_ip else None)
    if len(pending.authorizations) != 1:
        raise ValueError("Expected one ACME authorization")
    auth = pending.authorizations[0].body
    kind = messages.IDENTIFIER_IP if is_ip else messages.IDENTIFIER_FQDN
    if auth.identifier.typ != kind or auth.identifier.value != str(identifier):
        raise ValueError("Issuer returned a different identifier")
    if auth.status != messages.STATUS_VALID:
        challenge = next((c for c in auth.challenges if isinstance(c.chall, AlpnChallenge)), None)
        if challenge is None:
            raise ValueError("Issuer did not offer TLS-ALPN-01")
        answer, digest = challenge.chall.response_and_validation(issuer.net.key)
        cert, private = create_proof(identifier, digest)
        if proof_file.is_symlink():
            raise ValueError("Unexpected challenge file link")
        config.put(proof_file, cert + private)
        try:
            verify_proof(address, identifier, cert)
            print("Checked the disposable proof on the existing TCP listener", flush=True)
            issuer.answer_challenge(challenge, answer)
            pending = issuer.poll_authorizations(pending, datetime.now() + timedelta(seconds=150))
        finally:
            proof_file.unlink(missing_ok=True)
    issued = issuer.finalize_order(pending, datetime.now() + timedelta(seconds=120))
    chain = issued.fullchain_pem.encode("ascii")
    leaf = x509.load_pem_x509_certificate(chain)
    names = leaf.extensions.get_extension_for_class(x509.SubjectAlternativeName).value
    if list(names) != [san] or leaf.public_key() != key.public_key():
        raise ValueError("Issued leaf does not match the requested identifier or key")
    return chain, pem_key(key), leaf.not_valid_after_utc


DEFAULT_DOMAIN = "clip.costore.cc"


def run(root, staging, agree, domain=DEFAULT_DOMAIN):
    env = config.settings(root)
    ip = ipaddress.IPv4Address(env["CLIP_SERVER_IPV4"])
    origin = "https://" + domain
    if not ip.is_global or int(env["CLIP_TLS_PORT"]) != 443:
        raise ValueError("A public IPv4 address with TCP port 443 is required")
    if env.get("CLIP_MCP_ORIGIN") not in (None, "", origin):
        raise ValueError("Refusing to replace a different configured MCP origin")
    validate_dns(domain, ip)
    private = root / "private"
    state = private / "acme"
    api = private / "api"
    if any(path.is_symlink() for path in (root, private, state, api, root / ".env", root / "compose.yaml")):
        raise ValueError("Unexpected link in deployment paths")
    compose = root / "compose.yaml"
    if compose.is_file() and "CLIP_ACME_ACCOUNT_FILE:" in compose.read_text():
        if staging:
            raise ValueError("The running server owns ACME validation. Use an isolated staging host.")
        config.check(root)
        print("Automatic renewal is enabled in server. Live certificate checked, no order created.")
        return
    state.mkdir(mode=0o700, exist_ok=True)
    if state.stat().st_uid != os.getuid() or state.stat().st_mode & 0o077:
        raise ValueError("ACME state directory must be private")
    live = api / "mcp-fullchain.pem"
    if not staging and env.get("CLIP_MCP_ORIGIN") == origin and live.is_file():
        current = x509.load_pem_x509_certificate(live.read_bytes())
        window = timedelta(days=14)
        if current.not_valid_after_utc > datetime.now(timezone.utc) + window:
            config.check(root)
            print("Existing certificate is not due for renewal until",
                  (current.not_valid_after_utc - window).isoformat())
            return
    issuer = account(state, staging, agree, require_shortlived=False)
    chain, key, expiry = order(issuer, domain, (env["CLIP_TEST_BIND"], 443), api / "mcp-alpn.pem")
    if staging:
        print("Staging validation and issuance succeeded. No certificate was installed.")
        return
    with tempfile.TemporaryDirectory(dir=state) as temp:
        cert_file, key_file = Path(temp) / "chain.pem", Path(temp) / "key.pem"
        config.put(cert_file, chain)
        config.put(key_file, key)
        config.validate(cert_file, key_file, domain)
    config.activate(root, origin, chain, key)
    print("Trusted public MCP origin active", origin + "/mcp")
    print("Certificate expires", expiry.isoformat())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--staging", action="store_true", help="test without installing a certificate")
    mode.add_argument("--live", action="store_true", help="issue or renew the trusted certificate")
    parser.add_argument("--domain", default=DEFAULT_DOMAIN, help="use one public DNS name pointing to the Clip host")
    parser.add_argument("--agree-tos", action="store_true", help="agree to " + TERMS)
    args = parser.parse_args()
    os.umask(0o077)
    root = Path.home() / "server"
    if (os.getuid() != 1000 or not (root / ".clip-instance").is_file()
            or not (root / "data/clip.sqlite").is_file() or root.is_symlink()
            or "CLIP_MCP_ORIGIN" not in (root / "compose.yaml").read_text()):
        raise ValueError("Expected the existing Clip deployment")
    with (root.parent / ".tls-test-release.lock").open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        run(root, args.staging, args.agree_tos, args.domain)


if __name__ == "__main__":
    try:
        main()
    except errors.ValidationError as err:
        for auth in err.failed_authzrs:
            for item in auth.body.challenges:
                if item.error:
                    print("ACME validation failed:", item.error.code, str(item.error.detail)[:220],
                          file=sys.stderr)
        sys.exit(1)
    except messages.Error as err:
        sys.exit("ACME request failed: " + str(err.code) + " " + str(err.detail)[:220])
    except (ValueError, OSError, errors.Error) as err:
        sys.exit(type(err).__name__ + ": " + str(err)[:180])
