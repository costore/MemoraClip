#!/usr/bin/env python3
"""Compare explicitly selected Clip receipts with the files on claude_host.

The isolated server runs with the SSH account's uid. No sudo, path discovery,
audio download, raw device identifier in output or secret on the command line.
"""
import argparse
import asyncio
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

from check_bound_clip import check
from compare_session import components, receipts

# This program runs in the deployment directory, under the unprivileged SSH
# account. Send a single bounded request on stdin. Return only a match count.
RECHECK = r"""
import hashlib, json, os, re, stat, sys
def require(condition):
    if not condition:
        raise ValueError()
def verify():
    req = json.load(sys.stdin)
    dirs = ['data', 'recordings']
    for key,n in [('account',64),('device',16),('scope',32),('session',14)]:
        value = req[key]
        require(len(value) == n and re.fullmatch('[0-9]+' if n == 14 else '[0-9a-f]+', value))
        dirs.append(value)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    directory = os.open('.', flags)
    try:
        for part in dirs:
            parent = directory
            directory = os.open(part, flags, dir_fd=parent)
            os.close(parent)
        rows = req['files']
        require(2 <= len(rows) <= 10001)
        count = len(rows) - 1 - int(rows[-1]['file'] == 'marks.bin')
        require(1 <= count <= 9999)
        for index, row in enumerate(rows):
            name = 'session.json' if index == 0 else ('marks.bin' if index > count else f'{index:04d}.opus')
            require(row['file'] == name)
            handle = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
            with os.fdopen(handle,'rb') as f:
                before = os.fstat(f.fileno())
                require(stat.S_ISREG(before.st_mode) and 0 < before.st_size == row['bytes'] <= 67108864)
                h = hashlib.sha256()
                for data in iter(lambda:f.read(65536), b''):
                    h.update(data)
                after = os.fstat(f.fileno())
                require(after.st_size == before.st_size and before.st_mtime_ns == after.st_mtime_ns)
                require(h.hexdigest() == row['sha256'])
    finally:
        os.close(directory)
    return len(rows)
try:
    print(verify())
except Exception:
    sys.exit(1)
"""


def selected_files(rows):
    if not 2 <= len(rows) <= 10001:
        raise RuntimeError("No complete receipt or too many files")
    count = len(rows) - 1 - int(rows[-1].get("file") == "marks.bin")
    if not 1 <= count <= 9999:
        raise RuntimeError("Invalid segment count")
    request = []
    for index, row in enumerate(rows):
        name = "session.json" if index == 0 else ("marks.bin" if index > count else f"{index:04d}.opus")
        if (row.get("file") != name or type(row.get("bytes")) is not int
                or not 0 < row["bytes"] <= 67108864
                or not re.fullmatch("[0-9a-f]{64}", row.get("sha256", ""))):
            raise RuntimeError("Invalid file metadata")
        request.append({k: row[k] for k in ("file", "bytes", "sha256")})
    return request


def verify_cloud(account, device, scope, sid, rows):
    components(sid)
    if (not re.fullmatch("[0-9a-f]{64}", account) or not re.fullmatch("[0-9a-f]{16}", device)
            or not re.fullmatch("[0-9a-f]{32}", scope)):
        raise RuntimeError("Invalid binding")
    body = dict(account=account, device=device, scope=scope, session=sid, files=selected_files(rows))
    command = "cd ~/server && test -f .clip-instance && python3 -c " + shlex.quote(RECHECK)
    result = subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "claude_host", command],
                            text=True, input=json.dumps(body), capture_output=True, timeout=120)
    if result.returncode or result.stdout.strip() != str(len(rows)):
        raise RuntimeError("SSH check failed or server files did not match receipts")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--expect", type=Path, required=True)
    parser.add_argument("--test-session", action="append", required=True, help="One approved 14-digit session")
    args = parser.parse_args()
    for sid in args.test_session:
        components(sid)
    if len(set(args.test_session)) != len(args.test_session):
        parser.error("duplicate test session")
    from control_client import Controller
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "mobile/app/tool"))
    from verify_clip import verify
    bound = asyncio.run(verify(args))
    realm = Controller()
    device = check(bound, realm, stored_only=True, latest=False)
    account = realm.api("target")["account_id"]
    print("Checked", datetime.now(timezone.utc).isoformat())
    for sid in args.test_session:
        rows = receipts(realm.api, device, sid)
        verify_cloud(account, device, bound["scope_id"], sid, rows)
        print("PASS server on-disk hashes match TLS for", sid)
        for row in rows:
            print("SERVER", row["file"], row["bytes"], row["sha256"])


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(str(exc) if type(exc) is RuntimeError else type(exc).__name__, file=sys.stderr)
        sys.exit(1)
