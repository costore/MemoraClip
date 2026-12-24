"""Simulator radio and SMP regression tests. No BLE, pairing or flash access."""
import asyncio
import hashlib
import os
from pathlib import Path
import plistlib
import struct
import xml.etree.ElementTree as ET
from types import SimpleNamespace
from unittest.mock import Mock

import cbor2
import pytest
from cryptography.exceptions import InvalidSignature

import clip_ble_bridge as bridge
import clip_smp as smp


def test_memora_preserves_deep_links_without_provider_entitlements():
    runner = Path(__file__).resolve().parents[1] / "ios" / "Runner"
    config = plistlib.loads((runner / "Info.plist").read_bytes())
    schemes = [scheme for item in config["CFBundleURLTypes"] for scheme in item["CFBundleURLSchemes"]]
    assert config["CFBundleDisplayName"] == config["CFBundleName"] == "Memora Clip"
    project = (runner.parent / "Runner.xcodeproj" / "project.pbxproj").read_text()
    assert project.count("PRODUCT_BUNDLE_IDENTIFIER = cc.costore.memora.clip;") == 3
    assert "PRODUCT_BUNDLE_IDENTIFIER = cc.seeed.voice;" not in project
    # Keep the issuer-registered redirect stable across bundle IDs.
    assert schemes.count("cc.seeed.voice.upload") == 1
    assert {"sensecraftvoice", "respeaker"}.issubset(schemes)
    entitlements = plistlib.loads((runner / "Runner.entitlements").read_bytes())
    assert "com.apple.developer.networking.HotspotConfiguration" not in entitlements
    assert "com.apple.developer.applesignin" not in entitlements


def test_android_upload_callback_does_not_overlap_github():
    main = Path(__file__).resolve().parents[1] / "android" / "app" / "src" / "main"
    root = ET.parse(main / "AndroidManifest.xml").getroot()
    prefix = "{http://schemas.android.com/apk/res/android}"
    routes = {}
    for activity in root.findall(".//activity"):
        for data in activity.findall("./intent-filter/data"):
            scheme = data.get(prefix + "scheme")
            if scheme in ("cc.seeed.voice.upload", "sensecraftvoice"):
                routes.setdefault(scheme, []).append((activity.get(prefix + "name"), data.get(prefix + "host")))
                assert activity.get(prefix + "exported") == "true"
    assert routes["cc.seeed.voice.upload"] == [("com.linusu.flutter_web_auth_2.CallbackActivity", None)]
    assert routes["sensecraftvoice"] == [(".GithubOAuthCallbackActivity", "oauth-callback")]


def options(**updates):
    return SimpleNamespace(**dict({"name": "Clip synthetic", "approved": {},
                                  "provision": False, "record": False}, **updates))


def run(coro):
    return asyncio.run(coro)


@pytest.mark.parametrize("command", [
    b"AT+VERSION", b"AT+GSTAT", b"AT+UP?", b"AT+NET?", b"AT+UP=Q,2", b"AT+UP=M", b"AT+UP=V", b"AT+LS?", b"AT+LS=20260101000000",
])
def test_diagnostic_commands(command):
    assert bridge.permitted(command, options()) == command[3:].decode().split("?")[0].split("=")[0]


def test_deny_mutation_and_refuse_legacy_paths():
    for cmd in [b"AT+START", b"AT+STOP", b"AT+OWN", b"AT+CFG=B,R,120", b"AT+NET=D,0",
                b"AT+CFG=B,T,88", b"AT+UP=S", b"AT+UP=A,1", b"AT+UP=X", b"AT+UP=L,1", b"AT+UP=L,0"]:
        with pytest.raises(ValueError):
            bridge.permitted(cmd, options())
    enabled = options(provision=True, record=True)
    for cmd in [b"AT+UP=A,0", b"AT+UP=A,1", b"AT+START=rtc", b"AT+LIST", b"AT+LS", b"AT+LS=202601", b"AT+LS?1", b"AT+DOWNLOAD", b"AT+MARKS",
                b"AT+UDP=on", b"AT+WSTA=any", b"AT+LOG", b"AT+VIS", b"AT+PURGE",
                b"AT+PAIR=reset", b"AT+FACTORY=confirm", b"AT+USB=on", b"AT+DELETE",
                b"AT+FORMAT", b"AT+VERSION\nAT+UP=S", b"AT+GSTAT\x00", b"V"*256]:
        with pytest.raises(ValueError):
            bridge.permitted(cmd, enabled)
    assert bridge.permitted(b"AT+LS?", enabled) == "LS"
    assert bridge.permitted(b"AT+LS=20260101000000", enabled) == "LS"
    assert bridge.permitted(b"AT+CFG=B,R,120", enabled) == "CFG"
    for size in (2, 9, 10, 96):
        assert bridge.permitted(f"AT+CFG=B,H,{size}".encode(), enabled) == "CFG"
    for size in (0, 1, 97):
        with pytest.raises(ValueError):
            bridge.permitted(f"AT+CFG=B,H,{size}".encode(), enabled)
    assert bridge.permitted(b"AT+CFG=D,117,010203", enabled) == "CFG"
    assert bridge.permitted(b"AT+UP=X", enabled) == "UP"
    assert bridge.permitted(b"AT+START=normal", enabled) == "START"
    assert bridge.permitted(b"AT+NET=C,2", enabled) == "NET"


def test_upgrade_gate_only_for_an_approved_package():
    for cmd in (b"AT+FWUP", b"AT+FWUP=123456", b"AT+FWUP=X"):
        with pytest.raises(ValueError):
            bridge.permitted(cmd, options(provision=True, record=True))
        assert bridge.permitted(cmd, options(approved={("sample",): []})) == "FWUP"
    for cmd in (b"AT+FWUP=123", b"AT+FWUP?", b"AT+DFU", b"AT+REBOOT"):
        with pytest.raises(ValueError):
            bridge.permitted(cmd, options(approved={("sample",): []}))


def test_debug_path_ignores_extra_characteristics_and_redacts(capsys):
    class Radio:
        is_connected = True
        address = "synthetic"
        services = Mock()

        async def start_notify(self, uuid, callback):
            assert uuid == bridge.RESP

        async def write_gatt_char(self, uuid, data, response):
            assert uuid == bridge.CMD and not response
            assert data.startswith(b"AT+CFG=D,")

    link = bridge.Link(Mock(), options(provision=True))
    link.link = Radio()
    link.link.services.get_service.return_value.characteristics = [
        SimpleNamespace(uuid=u) for u in [bridge.CMD, bridge.RESP,
                                         bridge.CMD.replace("002-", "004-")]]
    link.link.services.get_characteristic.return_value.max_write_without_response_size = 20

    def send(op, **kwargs):
        return run(link.handle(dict(op=op, id="synthetic", **kwargs)))

    assert send("discover") == [bridge.CMD, bridge.RESP]
    assert send("notify", enable=True)
    assert send("write", value=b"AT+CFG=D,0,badbad")
    with pytest.raises(ValueError):
        send("write", value=b"AT+CFG=D,0," + b"a"*16)
    with pytest.raises(ValueError):
        send("ota", hashes=["unapproved"])
    with pytest.raises(ValueError):
        send("download")
    logs = capsys.readouterr().out
    assert "CFG" in logs and "badbad" not in logs and "AT+" not in logs


class SmpRadio:
    is_connected = True

    def __init__(self, images, digests, issue=None, *, active=None):
        self.images, self.digests, self.issue = images, digests, issue
        self.active = active
        self.limit = 182
        self.services = SimpleNamespace(get_characteristic=lambda uuid: SimpleNamespace(
            max_write_without_response_size=self.limit) if uuid == smp.SMP else None)
        self.slot = {}
        self.confirmed = []
        self.reboot = self.closed = False
        self.sequence = None

    async def start_notify(self, uuid, callback):
        assert uuid == smp.SMP
        self.callback = callback

    async def stop_notify(self, uuid):
        self.closed = True

    async def write_gatt_char(self, uuid, packet, response):
        assert uuid == smp.SMP and len(packet) <= self.limit and not response
        op, flags, size, group, seq, cmd = smp.HEADER.unpack_from(packet)
        assert not flags and size == len(packet) - 8
        if self.sequence is not None:
            assert seq == (self.sequence + 1) % 256
        self.sequence = seq
        req = cbor2.loads(packet[8:])
        reply = {}
        if (op, group, cmd) == (0, 1, 0):
            reply["images"] = [dict(image=i, hash=b"" if self.issue == "hash" else d, slot=1)
                               for i, d in enumerate(self.digests) if i in self.slot]
            if self.active is not None:
                reply["images"].append(dict(image=0, hash=self.active, slot=0, active=True))
                if self.issue == "pending":
                    reply["images"].append(dict(image=0, hash=b"other", slot=1, pending=True))
            if self.issue == "active":
                reply["images"] = [dict(image=i, hash=d, slot=0, active=True)
                                   for i, d in enumerate(self.digests)]
        elif (op, group, cmd) == (2, 1, 1):
            if req["off"] == 0:
                self.index = req["image"]
                expected = self.images[self.index]
                assert req["len"] == len(expected)
                assert req["sha"] == hashlib.sha256(expected).digest()
                self.slot[self.index] = bytearray()
            current = self.slot[self.index]
            assert req["off"] == len(current)
            current.extend(req["data"])
            reply["off"] = len(current)
            if self.issue == "offset":
                reply["off"] = req["off"]
            if self.issue == "match":
                reply["match"] = False
        elif (op, group, cmd) == (2, 1, 0):
            assert req["confirm"] is True and req["hash"] in self.digests
            self.confirmed.append(req["hash"])
        elif (op, group, cmd) == (2, 0, 5):
            assert self.confirmed == self.digests
            self.reboot = True
        else:
            pytest.fail("unexpected SMP request")
        if self.issue == "seq":
            seq ^= 1
        if self.issue == "rc":
            reply["rc"] = 8
        data = cbor2.dumps(reply)
        raw = smp.HEADER.pack(op + 1, 0, len(data), group, seq, cmd) + data
        # Header split and MTU-fragmented notifications.
        for block in [raw[:3], raw[3:19], raw[19:]]:
            if block:
                self.callback(uuid, block)


def upload(images, digests, issue=None):
    air = SmpRadio(images, digests, issue)
    progress = []
    if issue:
        with pytest.raises(ValueError):
            run(smp.SmpClient(air).upload(images, lambda *_: None))
        assert not air.reboot and not air.confirmed and air.closed
    else:
        run(smp.SmpClient(air).upload(images, lambda n, t: progress.append((n, t))))
        assert list(air.slot.values()) == images
        assert air.reboot and air.closed
        assert progress == sorted(progress)
        assert progress[-1] == (sum(map(len, images)),) * 2


@pytest.mark.parametrize("issue", ["seq", "rc", "offset", "match", "hash", "active", None])
def test_smp_protocol(monkeypatch, issue):
    # Protocol tests supply known slot digests independently of image signing.
    images = [b"\x9b"*51389, b"\x77"*803]
    digests = [hashlib.sha256(data).digest() for data in images]
    monkeypatch.setattr(smp, "validate_image", lambda index, data: digests[index])
    upload(images, digests, issue)


@pytest.mark.skipif(not os.getenv("CLIP_TEST_OTA"), reason="set CLIP_TEST_OTA to a signed package")
def test_approved_real_signed_package(tmp_path):
    hashes, images = smp.approve_package(os.environ["CLIP_TEST_OTA"])
    assert tuple(hashlib.sha256(data).hexdigest() for data in images) == hashes
    digests = [smp.validate_image(i, data) for i, data in enumerate(images)]
    upload(images, digests)
    corrupt = bytearray(images[0])
    corrupt[-1] ^= 1
    candidate = tmp_path / "tampered.bin"
    candidate.write_bytes(corrupt)
    with pytest.raises(InvalidSignature):
        smp.approve_package(candidate)



@pytest.mark.skipif(not os.getenv("CLIP_TEST_OTA"), reason="set CLIP_TEST_OTA to a signed package")
def test_staging_never_approves_preview(tmp_path):
    path = os.environ["CLIP_TEST_OTA"]
    preview = options(preview_image=[path], ota_image=[])
    entries = bridge.stage_packages(tmp_path, preview)
    assert len(entries) == 1 and not entries[0]["enabled"] and not preview.approved
    assert smp.approve_package(tmp_path.parent / entries[0]["file"]) == smp.approve_package(path)
    with pytest.raises(ValueError):
        bridge.stage_packages(tmp_path, options(ota_image=[path], expect_active=None))
    _, images = smp.approve_package(path)
    previous = tmp_path.parent / "previous.bin"
    previous.write_bytes(images[0])
    update = options(preview_image=[], ota_image=[path], expect_active=previous)
    allowed = bridge.stage_packages(tmp_path, update)
    assert allowed[0]["enabled"] and smp.approve_package(path)[0] in update.approved
    assert update.expected == smp.validate_image(0, images[0])


def test_different_active_image_refuses_before_upload():
    air = SmpRadio([b"image"], [b"digest"], "active")
    with pytest.raises(ValueError, match="Unexpected active"):
        run(smp.SmpClient(air).upload([b"image"], lambda *_: None, b"previous"))
    assert not air.slot and not air.reboot and not air.confirmed


def test_pending_image_stops_before_first_write():
    air = SmpRadio([b"image"], [b"digest"], "pending", active=b"previous")
    with pytest.raises(ValueError, match="pending upgrade"):
        run(smp.SmpClient(air).upload([b"image"], lambda *_: None, b"previous"))
    assert not air.slot and not air.reboot and not air.confirmed and air.closed


@pytest.mark.skipif(not os.getenv("CLIP_TEST_RELEASE_DIR"),
                    reason="set CLIP_TEST_RELEASE_DIR to the extracted build-work folder")
def test_signed_upgrade_sequence_with_simulated_slots(tmp_path):
    """Real package validation and SMP encoding, simulated radio and reboot."""
    root = Path(os.environ["CLIP_TEST_RELEASE_DIR"])
    previous = root / "recovery" / "clip-1.0.0-production-signed.bin"
    active = smp.validate_image(0, previous.read_bytes())
    assert struct.unpack_from("<BBH", previous.read_bytes(), 20) == (1, 0, 0)
    for minor, patch in [(1, 0), (1, 1), (1, 2), (2, 0), (2, 1), (3, 0), (4, 0)]:
        target = root / "ota" / f"clip-1.{minor}.{patch}-production-signed.bin"
        staging = tmp_path / f"{minor}.{patch}"
        staging.mkdir()
        approved = options(preview_image=[], ota_image=[target], expect_active=previous)
        entry, = bridge.stage_packages(staging, approved)
        assert entry["enabled"] and approved.expected == active
        hashes, images = smp.approve_package(target)
        assert approved.approved[hashes] == images and len(images) == 1
        digest = smp.validate_image(0, images[0])
        assert digest != active
        air = SmpRadio(images, [digest], active=active)
        air.limit = 510
        progress = []
        run(smp.SmpClient(air).upload(images, lambda n, t: progress.append((n, t)),
                                       approved.expected))
        assert air.confirmed == [digest] and air.reboot and air.closed
        assert list(air.slot) == [0] and air.slot[0] == target.read_bytes()
        assert progress == sorted(progress) and progress[-1] == (target.stat().st_size,) * 2
        active = smp.validate_image(0, bytes(air.slot[0]))
        assert struct.unpack_from("<BBH", air.slot[0], 20) == (1, minor, patch)
        previous = target


@pytest.mark.skipif(not all(os.getenv(k) for k in
                            ("CLIP_TEST_RELEASE_DIR", "CLIP_TEST_BIN", "CLIP_TEST_VERSION")),
                    reason="supply the factory recovery image and cloud release")
@pytest.mark.parametrize("payload", (182, 510))
def test_factory_to_cloud_image_without_intermediate_firmware(payload):
    """Check the signed application directly against the original active slot."""
    factory = Path(os.environ["CLIP_TEST_RELEASE_DIR"]) / "recovery" / "clip-1.0.0-production-signed.bin"
    original = factory.read_bytes()
    assert struct.unpack_from("<BBH", original, 20) == (1, 0, 0)
    active = smp.validate_image(0, original)
    target = Path(os.environ["CLIP_TEST_BIN"])
    _, images = smp.approve_package(target)
    assert len(images) == 1 and images[0] == target.read_bytes()
    version = tuple(map(int, os.environ["CLIP_TEST_VERSION"].split(".")))
    assert version > (1, 0, 0)
    digest = smp.validate_image(0, images[0])
    air = SmpRadio(images, [digest], active=active)
    air.limit = payload
    run(smp.SmpClient(air).upload(images, lambda *_: None, active))
    assert air.confirmed == [digest] and air.reboot and air.closed
    assert list(air.slot) == [0] and air.slot[0] == images[0]
    assert smp.validate_image(0, bytes(air.slot[0])) == digest
    assert struct.unpack_from("<BBH", air.slot[0], 20) == version


def test_counter_and_status_output_is_restricted():
    from verify_clip import public_status, upload_metrics
    assert public_status(dict(battery=38, recording=False, active="redacted", wifi={"secret": 5},
                              state="IDLE", reason="not_releasable", session="redacted", pair="hidden")) == {
        "battery": 38, "recording": False, "state": "IDLE"}
    assert upload_metrics(dict(band_mhz=5000, channel=149, rssi_dbm=-56, sd_kib_s=63,
                               wait_ms=321, resumed=12, timeouts=0, backpressure=4,
                               profile=1, sent=None, stack_free=True, token="hidden")) == dict(
        band_mhz=5000, channel=149, rssi_dbm=-56, sd_kib_s=63, wait_ms=321, resumed=12,
        timeouts=0, backpressure=4)


@pytest.mark.parametrize("changed", [True, False])
def test_measurement_brackets_metrics_and_uses_control_only(changed, monkeypatch, capsys):
    import json
    import verify_clip as check

    class Reader(SmpRadio):
        mtu_size = 185

        def __init__(self):
            super().__init__([], [], active=b"known")
            self.commands = []
            self.get_char = self.services.get_characteristic
            self.services.get_characteristic = lambda uuid: (
                True if uuid in (bridge.CMD, bridge.RESP) else self.get_char(uuid))

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_):
            self.closed = True

        async def start_notify(self, uuid, callback):
            if uuid == bridge.RESP:
                self.control = callback
            else:
                await super().start_notify(uuid, callback)

        async def write_gatt_char(self, uuid, packet, response):
            if uuid == smp.SMP:
                assert smp.HEADER.unpack_from(packet)[0] == 0
                return await super().write_gatt_char(uuid, packet, response)
            assert uuid == bridge.CMD and response is False
            cmd = packet.decode()
            self.commands.append(cmd)
            status = {"device": "private-device", "session": "private-session", "scope_id": "hidden"}
            if changed and self.commands.count("AT+UP?") == 2:
                status["session"] = "different"
            data = {"AT+VERSION": {"firmware": "1.1.2"}, "AT+GSTAT": {"recording": False, "state": "IDLE"},
                    "AT+BATT": {"vbus": True, "battery": 100, "charging": False, "thermal_off": False},
                    "AT+PAIR?": {"value": "paired"}, "AT+UP?": status,
                    "AT+UP=M": {"sent": 14, "rssi_dbm": -30, "new_bytes": 777},
                    "AT+NET?": {"profiles": ["private-network"]}}[cmd]
            msg = b'{"event":"idle"}' + json.dumps({"ok": True, "data": data}).encode()
            self.control(uuid, msg[:17])
            self.control(uuid, msg[17:])

    async def scan(name, timeout):
        return name

    radio = Reader()
    monkeypatch.setattr(check.BleakScanner, "find_device_by_name", scan)
    monkeypatch.setattr(check, "BleakClient", lambda *a, **kw: radio)
    monkeypatch.setattr(check, "approve_package", lambda _: ((), [b"\0"*20 + b"\1\1\2\0"]))
    monkeypatch.setattr(check, "validate_image", lambda i, data: b"known")
    opt = options(expect="synthetic", wait_first=5)
    if changed:
        with pytest.raises(RuntimeError, match="changed"):
            run(check.verify(opt))
    else:
        result = run(check.verify(opt))
        assert result["paired"] and result["state"] == "IDLE"
        assert result["metrics"] == dict(sent=14, rssi_dbm=-30, new_bytes=777)
        assert radio.commands == ["AT+VERSION", "AT+GSTAT", "AT+PAIR?", "AT+BATT", "AT+UP?", "AT+UP=M",
                                  "AT+UP?", "AT+NET?"]
    log = capsys.readouterr().out
    assert radio.closed and "private-" not in log and "hidden" not in log and "'vbus': True" in log


@pytest.mark.parametrize("bad", [None, "WSTA?", "USB?", "UDP?", "DOWNLOAD"])
def test_status_and_legacy_rejection_checks_do_not_request_files(bad, capsys):
    from verify_clip import check_disabled_paths

    async def query(cmd):
        replies = {
            "WSTA?": {"ok": True, "data": {"running": False, "mode": "sta", "ip": "", "last_error": ""}},
            "USB?": {"ok": True, "data": {"status": "off"}},
            "UDP?": {"ok": False, "msg": "Plain UDP unsupported"},
            "DOWNLOAD": {"ok": False, "msg": "Download unsupported"},
        }
        answer = replies[cmd]
        if bad == cmd:
            answer.setdefault("data", {})["unexpected"] = "private-sentinel"
        return answer

    if bad is not None:
        with pytest.raises(RuntimeError):
            run(check_disabled_paths(query))
    else:
        run(check_disabled_paths(query))
    assert "private-sentinel" not in capsys.readouterr().out


@pytest.mark.parametrize("mode", ["ok", "changed", "short", "bad-rssi", "empty", "fresh"])
def test_scan_cache_reads_only_pages_never_names(mode, capsys):
    from verify_clip import cached_networks

    calls = []
    name = 'private-网络",'
    nearby = {"ssid": "private-neighbor", "band": "2.4", "rssi": -77, "ch": 6, "sec": "open"}
    selected = {"ssid": name, "band": "5", "rssi": -56, "ch": 48, "sec": "wpa2"}
    if mode == "bad-rssi":
        selected["rssi"] = "private-metadata"

    async def query(command):
        calls.append(command)
        page = {"WSCAN" if mode == "fresh" else "WSCAN?": 1, "WSCAN?2": 2}[command]
        entries = [nearby] if page == 1 else [selected]
        total = 2
        if mode == "empty":
            entries, total = [], 0
        if mode == "changed" and page == 2:
            total = 3
        if mode == "short":
            entries = []
        return {"ok": True, "data": dict(total=total, per_page=1, page=page,
                                         age_s=0 if mode == "fresh" else 128, networks=entries)}

    if mode in ("ok", "empty", "fresh"):
        run(cached_networks(query, [name.encode().hex()], rescan=mode == "fresh"))
    else:
        with pytest.raises(RuntimeError):
            run(cached_networks(query, [name.encode().hex()]))
    out = capsys.readouterr().out
    assert "private" not in out and name.encode().hex() not in out
    if mode == "ok":
        assert calls == ["WSCAN?", "WSCAN?2"] and "matches=1" in out
        assert "'wpa2': True" in out and "'rssi_dbm': -56" in out
    if mode == "empty":
        assert calls == ["WSCAN?"] and "matches=0" in out
    if mode == "fresh":
        assert calls == ["WSCAN", "WSCAN?2"] and "matches=1" in out
        assert "scan_ms=" in out and "5GHz_WPA2=1" in out


@pytest.mark.parametrize("bad", [None, "challenge", "cancel", "timeout", "changed", "busy", "battery"])
def test_ota_cancel_requests_no_code_or_privilege(bad, capsys):
    from verify_clip import check_prompt_cancel
    calls = []
    slot = {"images": [{"slot": 0, "active": True, "hash": b"same"}]}
    power = {"vbus": True, "battery": 100, "thermal_off": False, "chg_error": 0}

    async def query(name):
        calls.append(name)
        if name == "FWUP" and bad == "timeout":
            raise asyncio.TimeoutError
        if ((name == "FWUP" and bad == "challenge")
                or (name == "FWUP=X" and bad == "cancel")):
            return {"ok": True, "data": {"unexpected": "not-for-logs"}}
        if name == "BATT":
            return {"ok": True, "data": dict(power, vbus=bad != "battery")}
        if name == "GSTAT":
            return {"ok": True, "data": {"state": "IDLE", "recording": bad == "busy"}}
        return {"ok": True, "data": {}}

    async def inspect(op, group, cmd, data):
        assert (op, group, cmd, data) == (0, 1, 0, {})
        calls.append("inspect")
        return {} if bad == "changed" else slot

    if bad:
        with pytest.raises((RuntimeError, asyncio.TimeoutError)):
            run(check_prompt_cancel(query, inspect, slot))
    else:
        run(check_prompt_cancel(query, inspect, slot))
    assert "not-for-logs" not in capsys.readouterr().out
    if bad in ("battery", "busy"):
        assert "FWUP" not in calls
    else:
        assert calls[:4] == ["BATT", "GSTAT", "FWUP", "FWUP=X"]
        assert all(c in ("FWUP", "FWUP=X", "inspect", "BATT", "GSTAT") for c in calls)
        if not bad:
            assert "inspect" in calls


def test_station_only_rejects_hotspot_and_plaintext_commands():
    for value in (b"AT+AP?", b"AT+AP=A", b"AT+CFG=B,P,64", b"AT+WIFI=on", b"AT+UDP=on"):
        with pytest.raises(ValueError):
            bridge.permitted(value, options(provision=True))
