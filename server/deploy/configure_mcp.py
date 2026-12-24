#!/usr/bin/env python3
"""Install or renew an operator-provided HTTPS chain on the existing Clip listener."""
import argparse
import fcntl
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import socket
import ssl
import subprocess
import tempfile
import time
from urllib.parse import urlsplit


def host_name(origin, port):
    parsed = urlsplit(origin)
    host = parsed.hostname
    if (not host or not re.fullmatch(r"[a-z0-9.-]{1,253}", host)
            or not all(label and len(label) <= 63 and not label.startswith("-") and
                       not label.endswith("-") for label in host.split("."))
            or origin != f"https://{host}" + ("" if port == 443 else f":{port}")):
        raise ValueError("Use the canonical HTTPS origin on the existing TCP port, without a path")
    return host


def validate(cert, key, host):
    # Verify both the key match and the full chain before restarting the service.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key, password=lambda: b"")
    try:
        ipaddress.ip_address(host)
        flag = "-verify_ip"
    except ValueError:
        flag = "-verify_hostname"
    for check in (["openssl", "verify", "-purpose", "sslserver", flag, host, "-untrusted", cert, cert],
                  ["openssl", "x509", "-in", cert, "-noout", "-checkend", "3600"]):
        if subprocess.run(check, capture_output=True).returncode:
            raise ValueError("Public certificate trust, hostname or expiry check failed")


def restart(root):
    subprocess.run(["sudo", "-n", "docker", "compose", "--env-file", ".env", "-f", "compose.yaml",
                    "up", "-d", "--force-recreate", "--no-build", "--no-deps", "server"],
                   cwd=root, check=True)


def settings(root):
    return dict(line.split("=", 1) for line in (root / ".env").read_text().splitlines()
                if line and not line.startswith("#") and "=" in line)


def probe(root, origin):
    env = settings(root)
    port = int(env["CLIP_TLS_PORT"])
    host = host_name(origin, port)
    address = (env["CLIP_TEST_BIND"], port)
    tls = ssl.create_default_context()
    tls.set_alpn_protocols(["clip-control/1"])
    public = ssl.create_default_context()
    public.set_alpn_protocols(["http/1.1"])
    for attempt in range(20):
        try:
            with socket.create_connection(address, 3) as sock, tls.wrap_socket(
                    sock, server_hostname=host) as conn:
                if conn.selected_alpn_protocol() != "clip-control/1":
                    raise ValueError("App protocol unavailable")
            for path in ("/.well-known/oauth-protected-resource/mcp", "/mcp"):
                with socket.create_connection(address, 3) as sock, public.wrap_socket(
                        sock, server_hostname=host) as conn:
                    if conn.selected_alpn_protocol() != "http/1.1":
                        raise ValueError("HTTPS unavailable")
                    client = http.client.HTTPConnection(host, port, timeout=4)
                    client.sock = conn
                    client.request("GET", path, headers={"Host": urlsplit(origin).netloc})
                    response = client.getresponse()
                    body = response.read(16384)
                    if path == "/mcp":
                        if response.status != 401 or "resource_metadata" not in response.getheader(
                                "WWW-Authenticate", ""):
                            raise ValueError("Missing authentication challenge")
                    elif response.status != 200 or json.loads(body)["resource"] != origin + "/mcp":
                        raise ValueError("Wrong MCP resource")
            return
        except OSError:
            if attempt == 19:
                raise
            time.sleep(0.4)


def put(path, data):
    if data is None:
        path.unlink(missing_ok=True)
        return
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(data)
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)


def activate(root, origin, chain, key):
    env = root / ".env"
    keys = root / "private/api"
    files = {keys / "mcp-fullchain.pem": chain, keys / "mcp.key": key}
    if any(p.is_symlink() for p in (*files, env, keys, keys.parent)):
        raise ValueError("Unexpected symlink in the instance")
    lines = [line for line in env.read_text().splitlines() if not line.startswith("CLIP_MCP_ORIGIN=")]
    files[env] = ("\n".join(lines) + "\nCLIP_MCP_ORIGIN=" + origin + "\n").encode()
    previous = {p: p.read_bytes() if p.exists() else None for p in files}
    try:
        for path, data in files.items():
            put(path, data)
        restart(root)
        probe(root, origin)
    except BaseException:
        for path, data in previous.items():
            put(path, data)
        restart(root)
        raise


def check(root):
    origin = settings(root).get("CLIP_MCP_ORIGIN")
    if not origin:
        print("Public MCP endpoint disabled")
        return
    probe(root, origin)
    print("Clip TLS, HTTPS discovery and MCP authentication challenge verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="probe the configured endpoint without changes")
    parser.add_argument("origin", nargs="?", help="https://your.host without /mcp or a trailing slash")
    parser.add_argument("fullchain", type=Path, nargs="?")
    parser.add_argument("private_key", type=Path, nargs="?")
    args = parser.parse_args()
    files = (args.origin, args.fullchain, args.private_key)
    if (args.check and any(files)) or (not args.check and not all(files)):
        parser.error("use --check or provide the HTTPS origin, full chain and private key")
    os.umask(0o077)
    root = Path.home() / "server"
    if (os.getuid() != 1000 or root.is_symlink() or not (root / ".clip-instance").is_file()
            or not (root / "data/clip.sqlite").is_file() or (root / "compose.yaml").is_symlink()
            or "CLIP_MCP_ORIGIN" not in (root / "compose.yaml").read_text()):
        raise ValueError("Unexpected Clip deployment")
    if args.check:
        check(root)
        return
    with (Path.home() / ".tls-test-release.lock").open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        host = host_name(args.origin, int(settings(root)["CLIP_TLS_PORT"]))
        if args.private_key.stat().st_mode & 0o077:
            raise ValueError("Private key must be accessible only to its owner")
        validate(args.fullchain, args.private_key, host)
        activate(root, args.origin, args.fullchain.read_bytes(), args.private_key.read_bytes())
    print("Verified Clip and ChatGPT on one TLS listener:", args.origin + "/mcp")


if __name__ == "__main__":
    main()
