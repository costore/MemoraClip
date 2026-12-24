#!/usr/bin/env python3
"""Verify a signed Clip APP release locally. Activate it atomically on claude_host."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import struct
import subprocess
import sys
import tempfile

BOARD = "clip/nrf5340/cpuapp"


def check(condition):
    if not condition:
        raise ValueError("firmware does not match release")


def stage(source, dest):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "mobile/app/tool"))
    from clip_smp import validate_image, MAX_APP
    from cryptography.exceptions import InvalidSignature

    m = json.loads((source / "manifest.json").read_text())
    version = m["version"]
    name = m["recommended"]
    check(m["board"] == BOARD and m["schema"] == 1 and m["product"] == "Memora Clip")
    check(re.fullmatch(r"[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,5}", version))
    check(m["channel"] in ("test", "stable") and type(m["hardware_verified"]) is bool)
    check(name == f"clip-{version}-production-signed.bin")
    image = source / name
    check(not image.is_symlink() and image.is_file() and 848 < image.stat().st_size <= MAX_APP)
    data = image.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    check(m["artifacts"][name]["size"] == len(data) and m["artifacts"][name]["sha256"] == digest)
    check(".".join(map(str, struct.unpack_from("<BBH", data, 20))) == version)
    try:
        check(validate_image(0, data).hex() == m["active_image_sha256"])
    except InvalidSignature:
        raise ValueError("firmware signature invalid") from None
    info = dict(version=version, sha256=digest, bytes=len(data), board=BOARD,
                channel=m["channel"], hardware_verified=m["hardware_verified"])
    dest.mkdir(mode=0o700)
    for filename, content in ((digest + ".bin", data), ("current.json", json.dumps(info).encode())):
        with (dest / filename).open("xb") as out:
            os.fchmod(out.fileno(), 0o600)
            out.write(content)
    return info


# The SSH account owns the deployment. No upload endpoint, credentials or
# firmware signing keys are needed inside the runtime container.
ACTIVATE = """
import hashlib, json, os, pathlib, sys, tempfile
base = pathlib.Path.home() / 'server'
folder = base / 'firmware'
if base.is_symlink() or folder.is_symlink() or not (base / '.clip-instance').is_file():
    sys.exit('Unrecognized deployment')
meta = sys.stdin.buffer.readline(4096)
image = sys.stdin.buffer.read(950273)
info = json.loads(meta)
digest = hashlib.sha256(image).hexdigest()
if len(image) != info['bytes'] or info['sha256'] != digest or len(image) > 950272:
    sys.exit('Firmware transfer failed')
with tempfile.TemporaryDirectory(dir=folder) as tmp:
    for name, content in ((digest + '.bin', image), ('current.json', meta)):
        path = pathlib.Path(tmp) / name
        with path.open('xb') as fp:
            os.fchmod(fp.fileno(), 0o600)
            fp.write(content)
            fp.flush()
            os.fsync(fp.fileno())
        os.replace(path, folder / name)
        fd = os.open(folder, os.O_DIRECTORY | os.O_RDONLY)
        os.fsync(fd)
        os.close(fd)
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("release", type=Path)
    parser.add_argument("--stage", type=Path, help="only prepare a new local staging directory")
    args = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        dest = args.stage or Path(tmp) / "firmware"
        info = stage(args.release, dest)
        if not args.stage:
            payload = json.dumps(info).encode() + b"\n" + (dest / (info["sha256"] + ".bin")).read_bytes()
            subprocess.run(["ssh", "-T", "-o", "BatchMode=yes", "claude_host",
                            "python3 -c " + shlex.quote(ACTIVATE)], input=payload, check=True, timeout=90)
        print("Staged" if args.stage else "Published", json.dumps(info))


if __name__ == "__main__":
    main()
