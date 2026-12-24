"""Verify a selected Clip, read-only by default. No recording, config or reset commands."""
import argparse
import asyncio
import json
from pathlib import Path
import struct
import sys
import time

from bleak import BleakClient, BleakScanner
from clip_smp import SMP, SmpClient, approve_package, validate_image


def uuid(n):
    return f"6e40000{n}-b5a3-f393-e0a9-e50e24dcca9e"


def upload_metrics(data):
    # Keep both hardware versions readable without exposing arbitrary AT fields.
    fields = ("join_ms", "handshake_ms", "first_ms", "last_ms", "stable_ms",
              "elapsed_ms", "read_ms", "hash_ms", "send_ms", "new_bytes",
              "rtt_us", "sent", "retransmits", "crypto_peak", "stack_free",
              "payload", "window", "band_mhz", "channel", "rssi_dbm", "sd_kib_s",
              "wait_ms", "resumed", "backpressure", "timeouts")
    return {k: data[k] for k in fields if type(data.get(k)) is int}


def public_status(data):
    flags = ("charging", "vbus", "thermal_off", "recording", "wifi", "provisioned", "verified", "authorized",
             "auto", "active", "live", "joined", "persisted")
    values = {
        "state": ("UNINITIALIZED", "IDLE", "RECORDING", "TRANSMITTING", "WIFI_SYNC", "PAUSED", "ERROR", "OTA"),
        "phase": ("idle", "starting", "scanning", "joining", "handshake", "authorizing", "committing",
                  "sending", "streaming", "complete", "paused", "failed"),
        "reason": ("", "no_profile", "wrong_password", "ap_not_found", "dhcp_failed", "wifi_failed",
                   "server_unreachable", "server_identity", "authorization_required", "authorization_expired",
                   "authorization_denied", "storage_error", "file_changed", "paused", "low_battery",
                   "commit_failed", "link_lost", "no_memory", "busy", "queue_full", "live_denied", "invalid_state"),
        "protection": ("software", "kmu"),
    }
    return {k: v for k, v in data.items()
            if (k in flags and type(v) is bool)
            or (k in ("battery", "count", "queued", "chg_error", "temp", "voltage") and type(v) is int)
            or (k in values and v in values[k])}


async def check_disabled_paths(query):
    """No file ID, UDP target, credentials, RTC start or legacy subscription."""
    station = await query("WSTA?")
    data = station.get("data")
    if (station.get("ok") is not True or not isinstance(data, dict)
            or set(data) != {"running", "mode", "ip", "last_error"} or data["mode"] != "sta"
            or data["running"] is not False):
        raise RuntimeError("Unexpected Wi-Fi response or active connection")
    usb = await query("USB?")
    if usb.get("ok") is not True or usb.get("data") != {"status": "off"}:
        raise RuntimeError("Expected USB maintenance to be off")
    print("PASS station-only status, no network credentials, USB maintenance off")
    for command, rejection in (("UDP?", "Plain UDP unsupported"), ("DOWNLOAD", "Download unsupported")):
        reply = await query(command)
        if reply.get("ok") is not False or reply.get("msg") != rejection or reply.get("data"):
            raise RuntimeError("Unexpected legacy command response")
        print("PASS AT+" + command, rejection)


async def check_prompt_cancel(query, inspect, original):
    """Exercise only the firmware challenge/cancel pair on a verified idle Clip."""
    battery, status = await query("BATT"), await query("GSTAT")
    power, state = battery.get("data"), status.get("data")
    if (battery.get("ok") is not True or status.get("ok") is not True
            or not isinstance(power, dict) or not isinstance(state, dict)
            or power.get("vbus") is not True or power.get("thermal_off") is not False
            or power.get("chg_error") != 0 or state.get("state") != "IDLE"
            or state.get("recording") is not False):
        raise RuntimeError("Prompt check requires stable USB power and idle Clip")
    try:
        challenge = await query("FWUP")
    finally:
        # Even a timeout or unexpected response must not leave the prompt pending.
        cancelled = await query("FWUP=X")
    if any(msg != {"ok": True, "data": {}} for msg in (challenge, cancelled)):
        raise RuntimeError("Unexpected firmware prompt or cancel response")
    if await inspect(0, 1, 0, {}) != original:
        raise RuntimeError("Image state changed during prompt check")
    print("PASS firmware approval requested and cancelled, both responses empty")
    print("PASS identical image state, no code submitted, zero SMP writes or reset requests")


async def cached_networks(query, profiles, *, rescan=False):
    """Compare saved names in memory. Start one scan only when explicitly requested."""
    if not 0 <= len(profiles) <= 5:
        raise RuntimeError("Invalid profile count")
    names = {bytes.fromhex(name) for name in profiles}
    if len(names) != len(profiles) or any(not 1 <= len(name) <= 32 for name in names):
        raise RuntimeError("Invalid profile name")
    page, seen, rows, five = 1, 0, [], 0
    started = time.monotonic()
    first = "WSCAN" if rescan else "WSCAN?"
    while True:
        message = await query(first if page == 1 else f"WSCAN?{page}")
        data = message.get("data")
        if (message.get("ok") is not True or not isinstance(data, dict)
                or any(type(data.get(key)) is not int for key in ("page", "total", "per_page", "age_s"))
                or data["page"] != page or not isinstance(data.get("networks"), list)):
            raise RuntimeError("Invalid scan page")
        if page == 1:
            total, size, age = data["total"], data["per_page"], data["age_s"]
            scan_ms = round((time.monotonic() - started) * 1000)
            if rescan and not 0 <= age <= 1:
                raise RuntimeError("Expected a fresh scan")
        if (not 0 <= total <= 128 or size < 1 or data["total"] != total or data["per_page"] != size
                or not age <= data["age_s"] <= age + 10
                or len(data["networks"]) != min(size, total - seen)):
            raise RuntimeError("Incomplete or changed scan cache")
        for item in data["networks"]:
            seen += 1
            if not isinstance(item, dict) or not isinstance(item.get("ssid"), str):
                raise RuntimeError("Invalid scan result")
            if item.get("band") == "5" and item.get("sec") == "wpa2":
                five += 1
            name = item["ssid"].encode()
            if name not in names:
                continue
            if (item.get("band") not in ("2.4", "5", "6") or type(item.get("rssi")) is not int
                    or not -128 <= item["rssi"] <= 0 or type(item.get("ch")) is not int
                    or not 1 <= item["ch"] <= 233):
                raise RuntimeError("Invalid scan diagnostics")
            names.remove(name)
            rows.append(dict(band=item["band"], channel=item["ch"], rssi_dbm=item["rssi"],
                             wpa2=item.get("sec") == "wpa2"))
        if seen == total:
            source = f"Active scan scan_ms={scan_ms}" if rescan else "Cached scan only"
            print(f"{source}, no association inferred: age_s={age} total={total} matches={len(rows)} 5GHz_WPA2={five}")
            for row in rows:
                print("Saved network candidate", row)
            return
        page += 1


async def verify(args):
    _, images = approve_package(args.expect)
    expected = validate_image(0, images[0])
    version = ".".join(map(str, struct.unpack_from("<BBH", images[0], 20)))
    negative = getattr(args, "check_disabled_paths", False)
    cached = getattr(args, "cached_networks", False)
    rescan = getattr(args, "scan_networks", False)
    prompt = getattr(args, "cancel_update_prompt", False)
    extra = negative or cached or rescan or prompt
    release = tuple(map(int, version.split(".")))
    if extra and version not in ("1.1.0", "1.1.1", "1.1.2", "1.2.0", "1.2.1", "1.3.0",
                                 "1.4.0", "1.4.1", "1.4.2"):
        raise RuntimeError("Extra diagnostics require a known 1.1 test release")
    device = await BleakScanner.find_device_by_name(args.name, timeout=20)
    if device is None:
        raise RuntimeError("Selected Clip not advertising")
    async with BleakClient(device, timeout=25) as radio:
        found = [n for n in range(2, 6) if radio.services.get_characteristic(uuid(n))]
        print("connected MTU", radio.mtu_size, "Clip characteristics", found, flush=True)
        if 2 not in found or 3 not in found:
            raise RuntimeError("Control characteristics missing")
        inbox = asyncio.Queue()
        buf = bytearray()

        def notify(_, value):
            buf.extend(value)
            if len(buf) > 8192:
                buf.clear()
                return
            # Events do not always have delimiters. Parse complete objects.
            while buf:
                try:
                    line = buf.decode().lstrip()
                    msg, end = json.JSONDecoder().raw_decode(line)
                except (UnicodeDecodeError, ValueError):
                    return
                buf[:] = line[end:].lstrip().encode()
                if isinstance(msg, dict) and "ok" in msg:
                    inbox.put_nowait(msg)

        async def query(name):
            await radio.write_gatt_char(uuid(2), ("AT+" + name).encode(), response=False)
            return await asyncio.wait_for(inbox.get(), 30 if name == "WSCAN" else 12)

        await radio.start_notify(uuid(3), notify)
        # Keep linkage fields in memory for the optional TLS receipt check.
        # Do not print the device ID, scope or the profile names.
        link = {}
        queries = ["VERSION", "GSTAT", "PAIR?"]
        if not version.startswith("1.0."):
            queries.extend(["BATT", "UP?", "UP=M"])
            if release >= (1, 3, 0):
                queries.append("UP=V")
            if getattr(args, "measure_session", None) or getattr(args, "wait_first", None):
                # The metrics reply has no session number. Bracket it with
                # status, rejecting a reconnect or operation change mid-read.
                queries.append("UP?")
            queries.append("NET?")
        for name in queries:
            start = time.monotonic()
            msg = await query(name)
            data = msg.get("data") or {}
            if msg.get("ok") is not True or not isinstance(data, dict):
                raise RuntimeError("AT control query failed")
            if name == "VERSION":
                if msg.get("firmware", data.get("firmware")) != version:
                    raise RuntimeError("Version does not match signed image")
                print("AT+VERSION", version, flush=True)
            summary = public_status(data)
            if name == "PAIR?":
                summary = dict(paired=msg.get("value", data.get("value")) == "paired")
                link["paired"] = summary["paired"]
                if release >= (1, 4, 2):
                    count = data.get("count")
                    if (not summary["paired"] or not data.get("addr")
                            or data.get("capacity") != 5 or type(count) is not int
                            or not 1 <= count <= 5):
                        raise RuntimeError("Invalid saved bond count or BLE peer")
                    summary.update(count=count, capacity=5)
            if name == "GSTAT":
                link["recording"] = data.get("recording")
                link["state"] = data.get("state")
            if name == "UP?":
                snapshot = {k: data.get(k) for k in (
                    "device", "scope_id", "server", "port", "expires", "provisioned", "verified",
                    "authorized", "auto", "active", "phase", "reason", "session", "done", "total",
                    "persisted", "count", "queued", "live", "wifi")}
                if "metrics" in link and any(link[k] != v for k, v in snapshot.items()):
                    raise RuntimeError("Clip status changed during metrics read")
                if release >= (1, 4, 0) and (data.get('catalog') != 1 or
                        data.get('archive_cleanup') is not True or type(data.get('cleaning')) is not int):
                    raise RuntimeError('Missing session listing or cleanup status')
                if release >= (1, 4, 5) and (data.get("backfill") is not True or
                        data.get("auto") is not data.get("provisioned")):
                    raise RuntimeError("Automatic backlog upload unavailable")
                link["cleaning"] = data.get("cleaning", 0)
                link.update(snapshot)
            if name == "UP=V":
                if link.get("live") is not True or data.get("v") != 1:
                    raise RuntimeError("Missing live audio capability")
                summary = {k: data[k] for k in ("enabled", "streaming", "recording")
                           if type(data.get(k)) is bool}
                if len(summary) != 3:
                    raise RuntimeError("Invalid live audio state")
                link["streaming"] = summary["streaming"]
                link["live_enabled"] = summary["enabled"]
            if name == "NET?":
                if set(data) != {"profiles"} or not isinstance(data["profiles"], list):
                    raise RuntimeError("Unexpected profile response shape")
                summary = {"profile_count": len(data["profiles"])}
                profiles = data["profiles"]
            if name == "UP=M":
                summary = upload_metrics(data)
                link["metrics"] = summary
            print("AT+" + name, "ms=%d" % ((time.monotonic() - start) * 1000), summary, flush=True)
        smp = SmpClient(radio)
        await radio.start_notify(SMP, smp.notify)
        state = await smp.request(0, 1, 0, {})
        app = [i for i in state["images"] if i.get("active") and i.get("image", 0) == 0]
        if (len(app) != 1 or app[0].get("slot") != 0 or app[0].get("hash") != expected
                or any(i.get("pending") for i in state["images"])):
            raise RuntimeError("Active image mismatch or pending update")
        print("Active application slot 0 verified", expected.hex(), "pending=false")
        if not version.startswith("1.0.") and found != [2, 3]:
            raise RuntimeError("Legacy characteristics still reported")
        print("PASS signed version, BLE control, service discovery and active digest")
        if extra:
            if (link.get("paired") is not True or link.get("state") != "IDLE"
                    or any(link.get(k) is not False for k in ("recording", "active", "wifi"))
                    or link.get("live") is not (release >= (1, 3, 0))
                    or link.get("streaming", False)):
                raise RuntimeError("Expected an idle, paired device with live audio and Wi-Fi off")
            if negative:
                await check_disabled_paths(query)
            if rescan and (link.get("queued") != 0 or link.get("cleaning", 0) or
                           (release < (1, 4, 5) and link.get("auto") is not False)):
                raise RuntimeError("Scan trial requires an idle Clip with no pending archive work")
            if cached or rescan:
                await cached_networks(query, profiles, rescan=rescan)
            if rescan:
                start = time.monotonic()
                result = await query("UP?")
                elapsed = round((time.monotonic() - start) * 1000)
                status = result.get("data")
                if (result.get("ok") is not True or not isinstance(status, dict)
                        or any(status.get(k) != link[k] for k in (
                            "device", "scope_id", "server", "port", "expires", "auto", "verified",
                            "authorized", "active", "wifi", "count", "queued", "persisted"))):
                    raise RuntimeError("Link, binding or queue changed during scan")
                print(f"PASS post-scan BLE control ms={elapsed} same binding and queue, station offline")
            if prompt:
                await check_prompt_cancel(query, smp.request, state)
        return link


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--expect", type=Path, required=True)
    parser.add_argument("--check-disabled-paths", action="store_true",
                        help="Check STA and reject legacy commands on an idle, verified Clip 1.1")
    scans = parser.add_mutually_exclusive_group()
    scans.add_argument("--cached-networks", action="store_true",
                       help="Show RF readings for matching saved profiles from the previous scan")
    scans.add_argument("--scan-networks", action="store_true",
                       help="Start a dual-band scan without joining. Report only aggregate and matched RF data")
    parser.add_argument("--cancel-update-prompt", action="store_true",
                        help="Display and immediately cancel one update prompt. No code entry or SMP writes")
    try:
        asyncio.run(verify(parser.parse_args()))
    except Exception as exc:
        print(str(exc) if type(exc) is RuntimeError else type(exc).__name__, file=sys.stderr)
        sys.exit(1)
