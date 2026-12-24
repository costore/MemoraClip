"""Read-only matching of a single, explicitly selected Clip test session.

Never discover sessions, upload bytes, or use server-supplied filesystem paths.
For the Clip 1.1 builds here CONFIG_CLIP_STORAGE_FILES_PER_GROUP is 100.
"""
from contextlib import ExitStack, contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import stat


def components(sid):
    if not re.fullmatch(r"[0-9]{14}", sid):
        raise ValueError("Expected the 14 ASCII digits of one test session")
    return sid[:8], sid[8:10], sid[10:12], sid[12:]


@contextmanager
def directory(path, parent=None):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


@contextmanager
def regular(parent, name, limit):
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    with os.fdopen(fd, "rb") as stream:
        attrs = os.fstat(fd)
        if not stat.S_ISREG(attrs.st_mode) or not 0 < attrs.st_size <= limit:
            raise RuntimeError("Expected a bounded non-empty test file")
        yield stream, attrs.st_size
        end = os.fstat(fd)
        if attrs.st_size != end.st_size or attrs.st_mtime_ns != end.st_mtime_ns:
            raise RuntimeError("Test file changed during verification")


def receipts(api, device, sid):
    if not re.fullmatch("[0-9a-f]{16}", device):
        raise ValueError("Expected a verified device")
    rows = []
    while True:
        page = api("receipts", device=device, session=sid, start=len(rows))
        if (not isinstance(page, list) or len(page) > 64 or len(rows) + len(page) > 10001 or
                any(not isinstance(r, dict) for r in page)):
            raise RuntimeError("Malformed receipt page")
        rows.extend(page)
        if len(page) < 64:
            return rows


def compare_session(rec_root, sid, device, api):
    """Read only the selected session and compare each server hash locally."""
    parts = components(sid)
    root = Path(rec_root)
    if root.name != "REC":
        raise ValueError("Select the mounted Clip's REC directory")
    remote = receipts(api, device, sid)
    if len(remote) < 2:
        raise RuntimeError("No completed recording receipt")
    audio_bytes = 0
    with ExitStack() as stack:
        parent = stack.enter_context(directory(root))
        for part in parts:
            parent = stack.enter_context(directory(part, parent))

        def verify(i, folder, name, limit):
            entry = remote[i]
            if entry.get("file") != name or type(entry.get("bytes")) is not int:
                raise RuntimeError("Receipt order or length mismatch")
            with regular(folder, name, limit) as (data, size):
                metadata = data.read(limit+1) if i == 0 else None
                digest = hashlib.sha256(metadata) if metadata is not None else hashlib.file_digest(data, "sha256")
                if entry["bytes"] != size or entry.get("sha256") != digest.hexdigest():
                    raise RuntimeError(f"Length or SHA-256 mismatch for {name}")
            return size if metadata is None else json.loads(metadata)

        # A post-enrollment recording has a private tag. Never send it to the server.
        with regular(parent, "clip.tag", 16) as (_, size):
            if size != 16:
                raise RuntimeError("Missing recording marker")
        info = verify(0, parent, "session.json", 4096)
        if (not isinstance(info, dict) or info.get("id") != sid or info.get("recording") is not False
                or type(info.get("files")) is not int or not 1 <= info["files"] <= 9999
                or type(info.get("size")) is not int):
            raise RuntimeError("Test metadata mismatch")
        count = info["files"]
        try:
            marks = os.stat("marks.bin", dir_fd=parent, follow_symlinks=False)
            if not stat.S_ISREG(marks.st_mode):
                raise RuntimeError("Unexpected bookmark file type")
            bookmarked = marks.st_size > 0
        except FileNotFoundError:
            bookmarked = False
        if len(remote) != 1 + count + int(bookmarked):
            raise RuntimeError("Test file count mismatch")
        for start in range(1, count + 1, 100):
            with directory(str((start-1)//100), parent) as folder:
                for i in range(start, min(start+100, count+1)):
                    audio_bytes += verify(i, folder, f"{i:04d}.opus", 64*1024*1024)
        if audio_bytes != info["size"]:
            raise RuntimeError("Test recording size mismatch")
        if bookmarked:
            verify(count+1, parent, "marks.bin", 1024*1024)
    return audio_bytes, remote
