#!/usr/bin/env python3
"""Estimate individual ARM frame sizes from an existing Clip build.

Compiles only temporary objects and deliberately disables LTO for GCC .su
files. These are individual frame sizes, NOT a thread stack high-water test.
"""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    args = parser.parse_args()
    entries = json.loads((args.build / "clip/compile_commands.json").read_bytes())
    source = Path(__file__).resolve().parents[2] / "src"
    frames = []
    with tempfile.TemporaryDirectory() as tmp:
        for entry in entries:
            path = Path(entry["file"])
            if path.parent != source or path.suffix != ".c":
                continue
            flags = [i for i in shlex.split(entry["command"]) if not i.startswith("-flto")]
            if not flags[0].endswith("arm-zephyr-eabi-gcc") or "-c" not in flags:
                raise SystemExit("Requires the Zephyr ARM GCC build")
            output = Path(tmp, path.stem + ".o")
            flags[flags.index("-o") + 1] = str(output)
            subprocess.run([*flags, "-fno-lto", "-fstack-usage"], cwd=entry["directory"], check=True)
            for line in output.with_suffix(".su").read_text().splitlines():
                name, size, kind = line.split("\t")
                frames.append((int(size), path.name, name.split(":")[-1], kind))
    if not frames:
        raise SystemExit("No Clip source files in this build")
    print("Frame bytes\tFile\tFunction\tGCC classification")
    for frame in sorted(frames, reverse=True):
        print(*frame, sep="\t")


if __name__ == "__main__":
    main()
