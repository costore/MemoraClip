"""Exercise the installed-App launcher with fake Apple tools and real loopback TLS.

No CoreSimulator, BLE operations, device, Keychain or remote endpoint are used.
"""
import base64
import json
import os
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import sys
import time
import uuid

import pytest

pytestmark = pytest.mark.skipif(sys.platform != "darwin", reason="Finder launcher is macOS-only")
ENTRY = Path(__file__).resolve().with_name("open_clip_simulator.command")


@pytest.fixture(params=["DeviceHub", "Simulator"])
def launcher(tmp_path, request):
    work = tmp_path / "work"
    run = tmp_path / "bin"
    data = tmp_path / "test simulator"
    for directory in (work, run, data):
        directory.mkdir()
    developer = tmp_path / "Xcode Test" / "Contents" / "Developer"
    developer.mkdir(parents=True)
    if request.param == "DeviceHub":
        (developer.parent / "Applications" / "DeviceHub.app").mkdir(parents=True)
    sim = str(uuid.uuid4()).upper()
    name = "Clip test only"
    (work / "sim-id").write_text(sim)
    (work / "clip-name").write_text(name)
    calls = tmp_path / "calls"
    calls.touch()
    (run / "python3").symlink_to(sys.executable)
    (run / "xcrun").write_text("""#!/bin/bash
set -eu
case "$*" in
    'simctl list devices booted') echo "Test ($TEST_SIM) (Booted)" ;;
    "simctl get_app_container $TEST_SIM cc.costore.memora.clip data") echo "$TEST_DATA" ;;
    "simctl launch $TEST_SIM cc.costore.memora.clip"|"simctl launch --terminate-running-process $TEST_SIM cc.costore.memora.clip")
        echo "$*" >> "$TEST_CALLS" ;;
    *) exit 3 ;;
esac
""")
    (run / "open").write_text("""#!/bin/bash
set -eu
if [[ $TEST_UI == DeviceHub ]]; then
    [[ $# == 2 && "$1" == "-a" && "$2" == "$DEVELOPER_DIR/../Applications/DeviceHub.app" ]] || exit 4
else
    [[ "$*" == "-a Simulator --args -CurrentDeviceUDID $TEST_SIM" ]] || exit 4
fi
echo open >> "$TEST_CALLS"
""")
    for cmd in ("xcrun", "open"):
        (run / cmd).chmod(0o700)
    env = dict(os.environ, PATH=f"{run}:{os.environ['PATH']}", WORK=str(work),
               DEVELOPER_DIR=str(developer), TEST_UI=request.param,
               TEST_SIM=sim, TEST_DATA=str(data), TEST_CALLS=str(calls), SIM="", CLIP_NAME="")
    env.pop("BASH_ENV", None)
    # Preserve the active Python environment even when pytest has its own venv.
    (work / "venv").symlink_to(sys.prefix, target_is_directory=True)
    cache = data / "Library" / "Caches" / "clip-bridge.json"
    pidfile = work / "bridge-pid"

    def start(*args, ok=True):
        result = subprocess.run(["/bin/bash", str(ENTRY), *args], check=False,
                                env=env, text=True, capture_output=True, timeout=35)
        assert (result.returncode == 0) == ok, (result.stdout, result.stderr)
        return result

    try:
        yield start, cache, calls, pidfile
    finally:
        if pidfile.exists():
            pid = int(pidfile.read_text())
            # Never signal an unrelated PID, including the current test process.
            cmd = subprocess.run(["ps", "-ww", "-p", str(pid), "-o", "command="],
                                 capture_output=True, text=True, check=False).stdout
            if f"clip_ble_bridge.py --simulator {sim} --name {name} " in cmd:
                os.kill(pid, signal.SIGTERM)
                for _ in range(60):
                    if not cache.exists():
                        break
                    time.sleep(0.05)


def test_check_never_starts_a_bridge_or_replaces_another_process(launcher):
    start, cache, calls, pidfile = launcher
    start("--check", ok=False)
    assert not pidfile.exists()
    pidfile.write_text(str(os.getpid()))
    start(ok=False)
    assert not cache.exists() and not calls.read_text()


def test_start_reuse_tls_and_renew_expired_config(launcher):
    start, cache, calls, pidfile = launcher
    start()
    before = pidfile.read_bytes()
    assert not cache.stat().st_mode & 0o077
    config = json.loads(cache.read_text())
    assert config["probe"] and config["provision"] and not config["packages"]
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cadata=base64.b64decode(config["cert"]))

    def connect():
        sock = socket.create_connection(("127.0.0.1", config["port"]), timeout=3)
        return ctx.wrap_socket(sock, server_hostname="127.0.0.1")

    with connect() as client:
        client.sendall(b"untrusted\n")
        assert not client.recv(1)
    with connect() as client:
        client.sendall(config["token"].encode() + b'\n{"op":"stop","seq":1}\n')
        reply = json.loads(client.makefile("rb").readline())
        assert reply["seq"] == 1 and reply["data"] is True
        start("--check")
        start()
        assert pidfile.read_bytes() == before
        assert calls.read_text().count("simctl launch") == 2
        assert calls.read_text().count("--terminate-running-process") == 1
    os.utime(cache, (1, 1))
    start("--check", ok=False)
    assert pidfile.read_bytes() == before
    start()
    assert pidfile.read_bytes() != before
    new = json.loads(cache.read_text())
    assert new["token"] != config["token"] and new["cert"] != config["cert"]
    assert calls.read_text().count("--terminate-running-process") == 2


def test_missing_or_corrupt_config_does_not_report_ready(launcher):
    start, cache, calls, pidfile = launcher
    start()
    cache.write_text("{")
    start("--check", ok=False)
    cache.unlink()
    start("--check", ok=False)
    assert calls.read_text().count("simctl launch") == 1
