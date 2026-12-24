"""Inspect one Clip in USB recovery. No writes unless --boot or --install."""
import argparse
from pathlib import Path
import struct
import sys
import time

sys.dont_write_bytecode = True
root = Path(__file__).resolve().parents[4]
sys.path[:0] = [str(root / "sdk/src"), str(root / "mobile/app/tool")]
from clip.dfu import SerialDfuClient, list_clip_ports  # noqa: E402
from clip_smp import approve_package, validate_image  # noqa: E402


def signed(path):
    if path.suffix.lower() != ".bin":
        raise ValueError("Use the signed application BIN")
    hashes, images = approve_package(path)
    version = ".".join(map(str, struct.unpack_from("<BBH", images[0], 20)))
    print(f"Verified {version} bytes={len(images[0])} SHA-256={hashes[0]}", flush=True)
    return images[0], validate_image(0, images[0]).hex(), version


def check_slot(usb, expected):
    _, digest, version = expected
    slots = usb.list_images()
    primary = [s for s in slots if s.image == 0 and s.slot == 0]
    if len(primary) != 1 or primary[0].version.split("+")[0] != version or \
            primary[0].hash != digest or any(i.pending for i in slots):
        raise ValueError("Unexpected image state. Leave Clip in recovery and inspect it.")
    print(f"MCUboot application {version} hash matches {digest}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True, help="Select an enumerated 2886:8069 port")
    parser.add_argument("--expect", required=True, type=Path, help="Currently installed signed BIN")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--boot", action="store_true", help="Exit recovery with the current firmware")
    mode.add_argument("--install", type=Path, help="Overwrite application with the signed BIN and reboot")
    args = parser.parse_args()
    if not any(p.device == args.port and p.kind == "bootloader" for p in list_clip_ports()):
        parser.error("Selected Clip USB recovery port unavailable")
    old = signed(args.expect)
    new = signed(args.install) if args.install else None
    if new and new[1] == old[1]:
        parser.error("Already installed")
    with SerialDfuClient(args.port) as usb:
        check_slot(usb, old)
        if new:
            reported = -1

            def progress(done, total):
                nonlocal reported
                pct = done * 100 // total
                if pct // 5 != reported:
                    reported = pct // 5
                    print(f"Application upload {pct}%", flush=True)

            start = time.monotonic()
            usb.upload_image(new[0], image=0, progress=progress)
            check_slot(usb, new)
            print(f"Image verified after {time.monotonic() - start:.1f} s", flush=True)
        if args.boot or new:
            usb.reset()
            print("Reset acknowledged. Reconnect and verify AT+VERSION.")


if __name__ == "__main__":
    main()
