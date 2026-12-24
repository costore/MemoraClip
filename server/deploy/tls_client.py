"""Small framed TCP+TLS client used for deployment and integration checks."""
import ipaddress
import json
import re
import socket
import ssl
import struct
from urllib.parse import urlsplit

PROTOCOL = "clip-control/1"


def endpoint(origin):
    parts = urlsplit(origin)
    if parts.scheme != "tls" or not parts.hostname:
        raise ValueError("expected tls://host[:port]")
    host = parts.hostname
    if re.fullmatch(r"[0-9.]+", host):
        host = str(ipaddress.IPv4Address(host))
    elif len(host) > 253 or not all(
            re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part) for part in host.split(".")):
        raise ValueError("invalid DNS name")
    port = parts.port if parts.port is not None else 443
    if not port or origin not in ("tls://" + host, f"tls://{host}:{port}"):
        raise ValueError("invalid origin")
    return host, port


def connect(origin, ca, *, address=None, timeout=12):
    host, port = endpoint(origin)
    ctx = ssl.create_default_context(cafile=str(ca) if ca else None)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.set_alpn_protocols([PROTOCOL])
    with socket.create_connection((address or host, port), timeout=timeout) as raw:
        conn = ctx.wrap_socket(raw, server_hostname=host)
        if conn.selected_alpn_protocol() != PROTOCOL:
            conn.close()
            raise ValueError("protocol mismatch")
        return conn


def read_exact(conn, length):
    data = bytearray()
    while len(data) < length:
        chunk = conn.recv(length - len(data))
        if not chunk:
            raise ConnectionError("incomplete frame")
        data.extend(chunk)
    return data


def exchange(conn, request):
    data = json.dumps(request, separators=(",", ":")).encode()
    if not 0 < len(data) <= 16384:
        raise ValueError("request size")
    conn.sendall(struct.pack("!I", len(data)) + data)
    length, = struct.unpack("!I", read_exact(conn, 4))
    if not 0 < length <= 256 * 1024:
        raise ValueError("response size")
    response = json.loads(read_exact(conn, length))
    if (not isinstance(response, dict) or response.get("v") != 1
            or type(response.get("ok")) is not bool):
        raise ValueError("bad response")
    return response


def identity(seed):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
    private = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(seed))
    return private.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()


def proof(conn, seed, nonce):
    import base64
    import hashlib
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    if len(nonce) != 64 or any(c not in "0123456789abcdef" for c in nonce):
        raise ValueError("invalid phone challenge")
    private = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(seed))
    cert = hashlib.sha256(conn.getpeercert(binary_form=True)).hexdigest()
    message = f"{PROTOCOL} phone {nonce} {cert}".encode("ascii")
    return dict(v=1, cmd="authenticate",
                public_key=base64.b64encode(bytes.fromhex(identity(seed))).decode(),
                signature=base64.b64encode(private.sign(message)).decode())


def authenticate(conn, seed):
    challenge = exchange(conn, {"v": 1, "cmd": "challenge"})
    if not challenge.get("ok"):
        raise ValueError("server did not provide a challenge")
    reply = exchange(conn, proof(conn, seed, challenge["data"]["nonce"]))
    if not reply["ok"] or reply.get("data", {}).get("phone_id") != identity(seed):
        raise ValueError("phone authentication failed")
    return identity(seed)
