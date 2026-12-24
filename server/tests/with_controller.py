#!/usr/bin/env python3
"""Exercise normal first setup with a disposable phone key and synthetic Clip."""
import argparse
import contextlib
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time

from control_client import Controller, synthetic_device
from tls_client import identity


def free_port(kind):
    with socket.socket(socket.AF_INET, kind) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@contextlib.contextmanager
def local(root):
    private = root / "keys"
    generator = Path(__file__).resolve().parents[1] / "deploy/create-test-keys.py"
    subprocess.run([sys.executable, generator, "--private", private, "--ipv4", "127.0.0.1"], check=True)
    api = private / "api"
    cert, key, master = api / "server.pem", api / "server.key", api / "master"
    (root / "tunnel-ca.pem").write_bytes((api / "test-ca.pem").read_bytes())
    tcp, udp = free_port(socket.SOCK_STREAM), free_port(socket.SOCK_DGRAM)
    bind = f"127.0.0.1:{tcp}"
    # The host queue uses the firmware's unchanged IPv4 checks and cannot
    # provision a loopback address. For that test bind UDP on a local NIC.
    nic = os.environ.get("CLIP_TEST_QUEUE_BIND")
    os.environ.update(CLIP_UDP_PORT=str(udp), CLIP_SERVER_IPV4=nic or "192.0.2.8",
                      CLIP_TEST_PRIVATE=str(root), CLIP_PUBLIC_ORIGIN="tls://" + bind,
                      CLIP_API_ORIGIN="tls://" + bind)
    env = dict(os.environ, CLIP_TLS_LISTEN=bind, CLIP_UDP_BIND=nic or "127.0.0.1",
               CLIP_MASTER_FILE=str(master), CLIP_DATA_DIR=str(root / 'data'),
               CLIP_CERT_FILE=str(cert), CLIP_TLS_KEY_FILE=str(key))
    with subprocess.Popen([env["CLIP_SERVER_BIN"]], env=env) as server:
        try:
            for _ in range(100):
                if server.poll() is not None:
                    raise RuntimeError("server did not start")
                try:
                    Controller().target()
                    break
                except ConnectionRefusedError:
                    time.sleep(.05)
            else:
                raise RuntimeError("local TLS timeout")
            yield
        finally:
            server.terminate()
            server.wait(timeout=10)


@contextlib.contextmanager
def remote(token):
    host = "clip.costore.cc"
    if os.environ.get("CLIP_PUBLIC_ORIGIN") not in ("tls://" + host, "tls://" + host + ":443"):
        raise RuntimeError("use the dedicated public TLS origin")
    if os.environ.get("CLIP_API_ORIGIN", os.environ["CLIP_PUBLIC_ORIGIN"]) != os.environ["CLIP_PUBLIC_ORIGIN"]:
        raise RuntimeError("unexpected origin override")
    expected = identity(token)
    if Controller().target()['account_id'] != expected:
        raise RuntimeError("unexpected phone identity")
    try:
        yield
    finally:
        Controller().revoke(synthetic_device())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--remote", action="store_true", help="use the deployed server on claude_host")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("provide a test command after --")
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        path = root / "controller"
        token = secrets.token_hex(32)
        path.write_text(token)
        device = "feed" + secrets.token_hex(6)
        os.environ.update(CLIP_TEST_DEVICE=device, CLIP_TEST_CONTROLLER_FILE=str(path),
                          CLIP_TEST_PUBLIC="1")
        with (remote(token) if args.remote else local(root)):
            return subprocess.run(command).returncode


if __name__ == "__main__":
    sys.exit(main())
