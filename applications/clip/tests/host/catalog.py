#!/usr/bin/env python3
"""Compile the actual storage.c reader against the isolated host filesystem.
Zephyr disk, USB and audio drivers are not linked. All test data is synthetic.
"""
import datetime
import hashlib
import json
import os
from pathlib import Path
import random
import subprocess
import tempfile


def storage_reader(source):
    # Use the same implementation and struct layout as the target. Require
    # every boundary to stay unique so an unrelated refactor fails loudly.
    def section(begin, end):
        assert source.count(begin) == 1 and source.count(end) == 1, (begin, end)
        return source[source.index(begin):source.index(end, source.index(begin))]

    return "\n".join((
        "#define CONFIG_CLIP_STORAGE_FILES_PER_GROUP 100",
        section("static int validate_session_id(const char *session_id)\n{",
                "bool storage_session_exists("),
        section("static int storage_path_format(", "int storage_build_marks_path("),
        section("static bool is_decimal_name(", "int storage_list_sessions_paginated("),
        section("static int read_session_info(", "static bool session_is_metadata_only(const char *session_id)\n{"),
    ))


def snapshot(root):
    return {p: (p.stat().st_mtime_ns, hashlib.sha256(p.read_bytes()).digest())
            for p in root.rglob("*") if p.is_file()}


def main():
    project = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        (d / "catalog.inc").write_text(storage_reader((project / "src/storage.c").read_text()))
        out = d / "catalog"
        subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-Wall", "-Wextra",
                        "-Werror", "-fsanitize=address,undefined", "-fno-omit-frame-pointer",
                        "-Itests/host/posix", "-Iinclude", f"-I{d}", "tests/host/catalog_test.c",
                        "-o", out], cwd=project, check=True)
        base = datetime.datetime(2026, 1, 3)
        keys = [(base - datetime.timedelta(minutes=73 * i)).strftime("%Y%m%d%H%M%S")
                for i in range(245)]
        order = list(keys)
        random.Random(44).shuffle(order)
        card = d / "SD/REC"
        for sid in order:
            folder = card / sid[:8] / sid[8:10] / sid[10:12] / sid[12:]
            folder.mkdir(parents=True)
            (folder / "session.json").write_text(json.dumps(
                dict(id=sid, files=3, duration=25, size=4, recording=True),
                separators=(",", ":")))
            (folder / "0").mkdir()
            (folder / "0/0001.opus").write_bytes(b"data")
            (folder / "0/0002.opus").write_bytes(b"")
            (folder / "0/note.txt").write_bytes(b"unrelated")
        (card / "not-an-id").mkdir()
        (card / "20270101/00/00/00").mkdir(parents=True)
        before = snapshot(card)
        subprocess.run([out, keys[0], keys[4], keys[8], keys[-1]], check=True, cwd=d,
                       env={"PATH": os.environ["PATH"], "UBSAN_OPTIONS": "halt_on_error=1"})
        assert snapshot(card) == before
        print("PASS read-only catalog, 245 shuffled sessions, exclusive pages, SD errors, "
              "preemption, unfinished and partially released recordings")


if __name__ == "__main__":
    main()
