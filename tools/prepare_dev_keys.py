"""Restore the two published development fixtures for a stock Clip bootloader."""

import argparse
import hashlib
import os
from pathlib import Path
import tempfile
from urllib.request import urlopen


REVISION = "ea4e9f2ea9bf83c1746853be7e2f9ff00fb04108"
UPSTREAM = f"https://raw.githubusercontent.com/Seeed-Studio/reSpeaker_Clip/{REVISION}"
SUBDIR = Path("boards/seeed/clip/sysbuild")
OUTPUT = Path(__file__).resolve().parents[1] / SUBDIR
EXPECTED = {
    "root-rsa-2048.pem": "1fc912d30251b821f251e127d4daf7ba9338dd5c04e5af100abfb5b7c7d4c022",
    "b0-ecdsa-p256.pem": "c5c9c96869f42485948c5c1715ac7edb1ed2c3ce6bc9c6a14b38e93dc5e43752",
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--from-checkout", type=Path, help="Local upstream repository")
    source.add_argument("--upstream", action="store_true", help="Use the pinned public revision")
    args = parser.parse_args()
    pending = {}
    for name, expected in EXPECTED.items():
        target = OUTPUT / name
        if target.is_symlink():
            raise SystemExit(f"Refusing symlink at {target.name}")
        if target.exists():
            data = target.read_bytes()
        elif args.from_checkout is not None:
            data = (args.from_checkout / SUBDIR / name).read_bytes()
        else:
            with urlopen(f"{UPSTREAM}/{SUBDIR.as_posix()}/{name}", timeout=30) as response:
                data = response.read(4096)
        if hashlib.sha256(data).hexdigest() != expected:
            raise SystemExit(f"Unexpected key at {name}. No files changed.")
        if not target.exists():
            pending[target] = data

    for target, data in pending.items():
        # A hard link creates the final name atomically and never overwrites a key.
        with tempfile.NamedTemporaryFile(dir=OUTPUT, suffix=".pem") as tmp:
            tmp.write(data)
            tmp.flush()
            os.link(tmp.name, target)
    print("Verified the public Clip development keys. Use a dedicated trust root for production.")


if __name__ == "__main__":
    main()
