#!/usr/bin/env python3
"""Check existing Clip data for a program update or validate an explicit test reset."""
import argparse
from pathlib import Path
import sqlite3
import stat


def verify(data, *, empty=False, preserve=False):
    marker = data.parent / ".clip-instance"
    if (data.name not in {"data", ".retired-test-data"} or not marker.is_file()
            or marker.is_symlink() or data.parent.is_symlink() or data.is_symlink()
            or not data.is_dir() or data.is_mount()):
        raise ValueError("unrecognized test instance")
    database = data / "clip.sqlite"
    if not database.is_file():
        raise ValueError("missing Clip database")
    allowed = {"clip.sqlite", "clip.sqlite-wal", "clip.sqlite-shm", "clip.sqlite-journal"}
    for child in data.iterdir():
        if child.name in allowed and stat.S_ISREG(child.lstat().st_mode):
            continue
        if child.name not in {"recordings", "playback"} or not stat.S_ISDIR(child.lstat().st_mode):
            raise ValueError("unexpected item in test storage")
        if child.is_mount():
            raise ValueError("unexpected volume in test storage")
        for path in child.rglob("*"):
            mode = path.lstat().st_mode
            if empty or not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)) or path.is_mount():
                raise ValueError("unexpected media or link in test storage")
    if preserve:
        conn = sqlite3.connect(database.absolute().as_uri() + "?mode=ro", uri=True)
        try:
            if (conn.execute("PRAGMA user_version").fetchone() != (2,) or
                    conn.execute("PRAGMA quick_check").fetchone() != ("ok",)):
                raise ValueError("unexpected Clip database schema or integrity failure")
            conn.execute("SELECT device_id,phone_id,linked_at FROM device_phones LIMIT 0")
            conn.execute("SELECT bucket,k,v FROM kv LIMIT 0")
        finally:
            conn.close()
        print("Existing Clip database v2, phone table and media directories verified")
    if empty:
        conn = sqlite3.connect(database.absolute().as_uri() + "?mode=ro", uri=True)
        try:
            if (conn.execute("PRAGMA user_version").fetchone() != (2,) or
                    conn.execute("PRAGMA quick_check").fetchone() != ("ok",) or
                    conn.execute("SELECT 1 FROM kv LIMIT 1").fetchone() or
                    conn.execute("SELECT 1 FROM device_phones LIMIT 1").fetchone()):
                raise ValueError("new database failed clean-start check")
        finally:
            conn.close()
        print("Empty Clip database v2, no phone links, grants, recordings or playback cache")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--empty", action="store_true")
    mode.add_argument("--preserve", action="store_true")
    verify(**vars(parser.parse_args()))
