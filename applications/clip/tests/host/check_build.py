"""Offline release checks and app-only packaging for a Clip sysbuild. Never opens a device."""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
import uuid

from elftools.elf.elffile import ELFFile
import yaml

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "mobile/app/tool"))
from clip_smp import MAX_APP, approve_package, validate_image  # noqa: E402


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def check_kconfig(path, settings):
    config = set((path / ".config").read_text().splitlines())
    for entry in settings:
        require("CONFIG_" + entry in config, f"{path.name} requires {entry}")


def check_pairing(app, version):
    slots = 5 if tuple(map(int, version.split("."))) >= (1, 4, 2) else 1
    check_kconfig(app, [f"BT_MAX_PAIRED={slots}", "BT_MAX_CONN=1",
                        "BT_SETTINGS=y", "BT_SMP=y", "BT_BONDABLE=y",
                        "BT_SMP_MIN_ENC_KEY_SIZE=16", "BT_SMP_SC_PAIR_ONLY=y"])
    require("CONFIG_BT_KEYS_OVERWRITE_OLDEST=y" not in
            (app / ".config").read_text().splitlines(),
            "A new pairing could evict an existing bond")


def audit(build, version, baseline):
    app = build / "clip/zephyr"
    binary = app / "zephyr.signed.bin"
    package = build / "dfu_application.zip"
    hashes, images = approve_package(package)
    data = binary.read_bytes()
    if tuple(map(int, version.split("."))) >= (1, 4, 11):
        check_kconfig(app, ["DNS_RESOLVER=y", "NET_DHCPV4_OPTION_DNS_ADDRESS=y"])
        require(b"clip.costore.cc" in data, "Missing cloud upload hostname")
    require(data == images[0], "ZIP application differs from signed binary")
    fw_version = ".".join(map(str, struct.unpack_from("<BBH", data, 20)))
    require(fw_version == version, f"Unexpected firmware version {fw_version}")
    # The signed payload including MCUboot header/TLVs ends before the SN page.
    partitions = yaml.safe_load((build / "partitions.yml").read_bytes())
    slot = partitions["mcuboot_primary"]
    require(slot["address"] == 0x16000 and slot["size"] == 0xEA000 and
            slot["address"] + MAX_APP == 0xFE000, "Slot layout / SN page changed")
    if baseline:
        for name in ("partitions.yml", "partitions_CPUNET.yml"):
            before = yaml.safe_load((baseline / name).read_bytes())
            require(yaml.safe_load((build / name).read_bytes()) == before,
                    f"Partition change since baseline in {name}")

    with (app / "zephyr.elf").open("rb") as stream:
        elf = ELFFile(stream)
        table = elf.get_section_by_name(".symtab")
        symbols = {s.name.split(".")[0]: s["st_value"] for s in table.iter_symbols()}
        require(symbols.get("__sn_backup_start") == 0xFE000, "SN page moved")
        forbidden = ("ble_send_file", "ble_send_stream", "ble_send_audio",
                     "rtc_stream", "wifi_udp", "udp_push", "transport_udp")
        old = sorted(name for name in symbols if name.startswith(forbidden))
        require(not old, f"Legacy transfer symbols present: {old}")
        # LTO inlines the stop wrapper into audio_stop_recording_internal.
        # The shared append routine is used by both stop and backlog discovery.
        queue = ("append_session", "scan_session_ids", "transfer_kick") if (
            tuple(map(int, version.split("."))) >= (1, 4, 5)) else ("transfer_enqueue",)
        for name in ("ble_send_for_epoch", *queue, "mbedtls_ssl_handshake",
                     "upload_dtls_close", "guard_smp", "fw_gate", "smp_guard"):
            require(name in symbols, f"Missing control or DTLS symbol {name}")
    # LTO may inline the policy functions, but must retain the callback,
    # state, command registry and physical display prompt.
    require(b"FWUP\0" in data and b"BLE Update\0" in data, "OTA confirmation path missing")
    gatt = [i for i in range(1, 6)
            if uuid.UUID(f"6e40000{i}-b5a3-f393-e0a9-e50e24dcca9e").bytes[::-1] in data]
    require(gatt == [1, 2, 3], f"Unexpected Clip GATT UUIDs: {gatt}")
    relay = uuid.UUID("6e40f004-b5a3-f393-e0a9-e50e24dcca9e").bytes[::-1] in data
    require(relay == (tuple(map(int, version.split("."))) >= (1, 4, 8)),
            "Unexpected BLE relay characteristic for this release")
    check_pairing(app, version)
    check_kconfig(app, ["BT_GATT_SERVICE_CHANGED=y", "BT_GATT_CACHING=y",
                        "MCUMGR_SMP_COMMAND_STATUS_HOOKS=y",
                        "MCUMGR_TRANSPORT_BT_PERM_RW_ENCRYPT=y", "MCUMGR_GRP_IMG=y",
                        "CLIP_USB_DFU=y", "CLIP_AT_MAX_CMD_LEN=256",
                        "MBEDTLS_SSL_PROTO_DTLS=y", "MBEDTLS_KEY_EXCHANGE_PSK_ENABLED=y",
                        "MBEDTLS_SSL_DTLS_ANTI_REPLAY=y", "MBEDTLS_SSL_EXTENDED_MASTER_SECRET=y",
                        "PSA_WANT_ALG_CCM=y", "PSA_WANT_AES_KEY_SIZE_128=y",
                        "PSA_WANT_AES_KEY_SIZE_256=y", "PSA_WANT_ALG_SHA_256=y"])
    check_kconfig(build / "mcuboot/zephyr",
                  ["BOOT_SIGNATURE_TYPE_RSA=y", "BOOT_SIGNATURE_TYPE_RSA_LEN=2048",
                   "BOOT_VALIDATE_SLOT0=y", "BOOT_UPGRADE_ONLY=y",
                   "BOOT_SERIAL_CDC_ACM=y", "BOOT_SERIAL_ENTRANCE_GPIO=y"])
    if tuple(map(int, version.split("."))) >= (1, 2, 1):
        selected = (app / ".config").read_text().splitlines()
        for option in ("NRF70_AP_MODE", "WIFI_NM_WPA_SUPPLICANT_AP", "NET_DHCPV4_SERVER"):
            require(f"CONFIG_{option}=y" not in selected, f"Unexpected AP option {option}")
        require(b"Clip-%.10s" not in data and b"wifi_mode" not in data,
                "Unexpected local hotspot control")
    if tuple(map(int, version.split("."))) >= (1, 4, 5):
        require(b'"backfill":true' in data and b'indexing\0' in data,
                "Automatic card scan not present in the signed application")
    if tuple(map(int, version.split("."))) >= (1, 4, 7):
        require(b'"wifi_probe":%s' in data,
                "Missing Wi-Fi probe state in the signed application")
    if tuple(map(int, version.split("."))) >= (1, 4, 9):
        check_kconfig(app, ["SPEEXDSP=y", "CLIP_DEFAULT_DEREVERB=y", "CLIP_DEFAULT_NOISE=12"])
        require(b'"denoise":%s' in data and b'"dereverb":%s' in data,
                "Signed application lacks recording DSP status")
    if relay:
        require(all(field in data for field in
                    (b'"wifi_edit":%s', b'"wifi_idle":%s', b'"relaying":%s')),
                "Missing relay or Wi-Fi status fields in the signed application")
    return dict(version=version, bytes=len(data), remaining=MAX_APP - len(data),
                clip_gatt=gatt, ble_relay=relay, signed_sha256=hashes[0],
                active_image_hash=validate_image(0, data).hex(),
                zip_sha256=hashlib.sha256(package.read_bytes()).hexdigest(),
                network_sha256=hashes[1] if len(hashes) == 2 else None)


def export_release(build, report, output):
    """Prepare an audited APP-only test release for publish_firmware.py."""
    cache = set((build / "CMakeCache.txt").read_text().splitlines())
    board = "clip/nrf5340/cpuapp"
    require(f"BOARD:STRING={board}" in cache and "SNIPPET:STRING=production" in cache,
            "Expected a Clip production sysbuild")
    version = report["version"]
    image = (build / "clip/zephyr/zephyr.signed.bin").read_bytes()
    digest = hashlib.sha256(image).hexdigest()
    require(digest == report["signed_sha256"] and len(image) == report["bytes"],
            "Image changed since validation")
    name = f"clip-{version}-production-signed.bin"
    manifest = dict(schema=1, product="Memora Clip", board=board, version=version,
                    recommended=name, channel="test", hardware_verified=False,
                    active_image_sha256=report["active_image_hash"],
                    artifacts={name: dict(sha256=digest, size=len(image))})
    files = {name: image, "manifest.json": (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode()}
    files["SHA256SUMS"] = "".join(f"{hashlib.sha256(data).hexdigest()}  {filename}\n"
                                   for filename, data in sorted(files.items())).encode()
    output.mkdir(parents=True, exist_ok=True)
    dest = output / version
    if dest.exists() or dest.is_symlink():
        require(dest.is_dir() and not dest.is_symlink() and all(
            not (dest / key).is_symlink() and (dest / key).is_file() and (dest / key).read_bytes() == data
            for key, data in files.items()), "A different release already exists at this version")
        return dest
    with tempfile.TemporaryDirectory(dir=output) as temp:
        stage = Path(temp) / version
        stage.mkdir(mode=0o700)
        for filename, data in files.items():
            (stage / filename).write_bytes(data)
        stage.rename(dest)
    return dest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("version")
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--export", type=Path, help="export a test firmware release to OUTPUT/VERSION")
    args = parser.parse_args()
    report = audit(args.build, args.version, args.baseline)
    if args.export:
        export_release(args.build, report, args.export)
    print(json.dumps(report, indent=2))
