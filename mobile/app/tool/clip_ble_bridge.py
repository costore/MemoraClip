#!/usr/bin/env python3
"""Local debug transport for the iOS Simulator. Every response comes from a real Clip.

Run after installing the debug Runner. The private rendezvous file contains
a short-lived loopback TLS trust anchor and a random per-launch capability.
Neither secret is supplied on a command line. There is no file-data API.
"""
import argparse
import asyncio
import base64
from datetime import datetime, timedelta, timezone
import hmac
import ipaddress
import json
import os
import re
from pathlib import Path
import secrets
import signal
import ssl
import subprocess
import struct
import tempfile

from clip_smp import SMP, SmpClient, approve_package
from bleak import BleakClient, BleakScanner
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

AT_SERVICE = "6e400001-b5a3-f393-e0a9-e50e24dcca9e"
CMD = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
RESP = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"
READ_ONLY = re.compile(
    r"AT\+(?:GSTAT|VERSION|DEVICE|BATT\??|STORAGE\??|MODE\?|WSCAN(?:\?[0-9]{0,3})?"
    r"|USB\?|SN\?|CAP\?|UP(?:\?|=[MV]|=Q,[0-9]{1,5})|NET\?|NAME\?|BRIGHTNESS\?"
    r"|TIME\?|AUTODEL\?|PAIR\?|LS(?:\?|=[0-9]{14}))")
CONTROL = re.compile(
    r"AT\+(?:OWN(?:=[0-9]{6})?|CFG=(?:B,H,(?:[2-9]|[1-8][0-9]|9[0-6])|B,T,88|B,R,120|D,[0-9]{1,3},[a-f0-9]+|C)"
    r"|NET=(?:[DC],[0-4]|M,[0-4],[0-4])|UP=(?:[STX]|L,[01]|R,[0-9]{1,5})"
    r"|TIME=[0-9]{10}|MODE=(?:normal|enhanced))")
RECORD = re.compile(r"AT\+(?:START(?:=normal|=enhanced)?|STOP|MARK|PAUSE|RESUME)")


def permitted(buf, options):
    if not 0 < len(buf) < 256:
        raise ValueError("Invalid command length")
    command = buf.decode("ascii")
    if not (READ_ONLY.fullmatch(command) or
            options.approved and re.fullmatch(r"AT\+FWUP(?:=(?:[0-9]{6}|X))?", command) or
            options.provision and CONTROL.fullmatch(command) or
            options.record and RECORD.fullmatch(command)):
        raise ValueError("Command disabled by simulator bridge")
    return re.match(r"AT\+([A-Z]+)", command).group(1)


def server_context():
    now = datetime.now(timezone.utc)
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Clip Simulator Bridge")])
    ca_key = ec.generate_private_key(ec.SECP256R1())
    ca_name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Clip local bridge CA")])
    ca = (x509.CertificateBuilder().subject_name(ca_name).issuer_name(ca_name)
          .public_key(ca_key.public_key()).serial_number(x509.random_serial_number())
          .not_valid_before(now - timedelta(minutes=1)).not_valid_after(now + timedelta(days=1))
          .add_extension(x509.BasicConstraints(ca=True, path_length=0), True)
          .add_extension(x509.SubjectKeyIdentifier.from_public_key(ca_key.public_key()), False)
          .sign(ca_key, hashes.SHA256()))
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(ca_name)
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - timedelta(minutes=1)).not_valid_after(now + timedelta(days=1))
            .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), False)
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), True)
            .add_extension(x509.ExtendedKeyUsage([x509.oid.ExtendedKeyUsageOID.SERVER_AUTH]), False)
            .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()), False)
            .sign(ca_key, hashes.SHA256()))
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    with tempfile.TemporaryDirectory() as tmp:
        pem = Path(tmp, "bridge.pem")
        pem.write_bytes(cert.public_bytes(serialization.Encoding.PEM) +
                        key.private_bytes(serialization.Encoding.PEM,
                                          serialization.PrivateFormat.PKCS8,
                                          serialization.NoEncryption()))
        ctx.load_cert_chain(pem)
    return ctx, base64.b64encode(ca.public_bytes(serialization.Encoding.DER)).decode()


class Link:
    def __init__(self, writer, options):
        self.writer, self.options = writer, options
        self.scan = self.dev = self.link = None
        self.rssi = 0
        self.notifying = False

    def emit(self, **fields):
        if not self.writer.is_closing():
            self.writer.write(json.dumps(fields, separators=(",", ":")).encode() + b"\n")

    def found(self, device, advertisement):
        if device.name != self.options.name and advertisement.local_name != self.options.name:
            return
        if self.dev and device.address != self.dev.address:
            return
        if not self.dev:
            print("Matched real Clip advertisement, RSSI", advertisement.rssi, flush=True)
        self.dev = device
        self.rssi = advertisement.rssi
        self.emit(event="scan", id=device.address, name=self.options.name, rssi=self.rssi,
                  uuids=advertisement.service_uuids)

    async def stop_scan(self):
        if self.scan:
            await self.scan.stop()
            self.scan = None

    async def close(self):
        await self.stop_scan()
        if self.link and self.link.is_connected:
            await self.link.disconnect()
        self.link = None

    def disconnected(self, client):
        if self.link is client:
            self.notifying = False
            self.emit(event="disconnected", id=client.address)
            print("BLE disconnected", flush=True)

    async def connect(self, ident):
        await self.stop_scan()
        if self.link and self.link.is_connected:
            if self.link.address != ident:
                raise ValueError("wrong device")
            return self.link.mtu_size
        # Always rediscover services after DFU. Restrict direct reconnect to
        # a real advertisement matching the operator-selected device.
        device = await BleakScanner.find_device_by_filter(
            lambda d, a: d.address == ident and self.options.name in (d.name, a.local_name),
            timeout=10)
        if not device:
            raise ValueError("Clip is not advertising")
        self.dev = device
        self.link = BleakClient(device, disconnected_callback=self.disconnected, timeout=12)
        await self.link.connect()
        svc = self.link.services.get_service(AT_SERVICE)
        if not svc or not svc.get_characteristic(CMD) or not svc.get_characteristic(RESP):
            await self.close()
            raise ValueError("Clip control service missing")
        print("Connected to Clip, MTU", self.link.mtu_size, "SMP",
              self.link.services.get_characteristic(SMP) is not None, flush=True)
        return min(517, self.link.services.get_characteristic(CMD).max_write_without_response_size + 3)

    def notify(self, _, data):
        self.emit(event="notify", id=self.link.address, value=list(data))

    async def handle(self, req):
        op, ident = req["op"], req.get("id")
        if op == "scan":
            await self.stop_scan()
            self.scan = BleakScanner(self.found)
            await self.scan.start()
        elif op == "stop":
            await self.stop_scan()
        elif op == "connect":
            return await self.connect(ident)
        elif op == "disconnect":
            await self.close()
        elif not self.link or not self.link.is_connected or self.link.address != ident:
            raise ValueError("Not connected")
        elif op == "rssi":
            return self.rssi
        elif op == "discover":
            return [c.uuid for c in self.link.services.get_service(AT_SERVICE).characteristics
                    if c.uuid in (CMD, RESP)]
        elif op == "notify":
            enable = req["enable"]
            if enable and not self.notifying:
                await self.link.start_notify(RESP, self.notify)
            elif not enable and self.notifying:
                await self.link.stop_notify(RESP)
            self.notifying = enable
            print("Control notifications", "on" if enable else "off", flush=True)
        elif op == "ota":
            images = self.options.approved.get(tuple(req["hashes"]))
            if images is None or not self.link.services.get_characteristic(SMP):
                raise ValueError("Package not approved on Mac or missing SMP")
            def progress(sent, total):
                self.emit(event="ota", id=ident, sent=sent, total=total)
            print("Starting approved SMP upgrade", flush=True)
            await SmpClient(self.link).upload(images, progress, self.options.expected)
        elif op == "write":
            buf = bytes(req["value"])
            name = permitted(buf, self.options)
            if len(buf) > self.link.services.get_characteristic(CMD).max_write_without_response_size:
                raise ValueError("Control command exceeds ATT")
            await self.link.write_gatt_char(CMD, buf, response=False)
            print("BLE control", name, flush=True)
        else:
            raise ValueError("Unknown operation")
        return True


def stage_packages(directory, options):
    """Copy only operator-selected packages into the isolated simulator.

    The origin and any parent directory are never accessible to the app.
    Validation on the staged bytes also pins the exact images for SMP.
    """
    staged = []
    options.approved = {}
    options.expected = None
    if options.ota_image:
        if not options.expect_active:
            raise ValueError("Supply the previously verified active signed .bin")
        _, previous = approve_package(options.expect_active)
        if len(previous) != 1:
            raise ValueError("Expected a single application image")
        from clip_smp import validate_image
        options.expected = validate_image(0, previous[0])
    for mode, paths in (("preview", options.preview_image), ("install", options.ota_image)):
        for path in paths:
            path = Path(path)
            if not path.is_file() or path.stat().st_size > 2 * 1024 * 1024:
                raise ValueError("Invalid package size")
            with path.open("rb") as source:
                data = source.read(2 * 1024 * 1024 + 1)
            out = directory / (str(len(staged)) + path.suffix.lower())
            out.write_bytes(data)
            hashes, images = approve_package(out)
            major, minor, patch = struct.unpack_from("<BBH", images[0], 20)
            name = f"clip-{major}.{minor}.{patch}-{len(staged)+1}{out.suffix}"
            out.rename(directory / name)
            enabled = mode == "install"
            if enabled:
                options.approved[hashes] = images
            staged.append({"file": directory.name + "/" + name, "enabled": enabled})
    return staged


async def main(options):
    os.umask(0o077)
    loop = asyncio.get_running_loop()
    task = asyncio.current_task()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, task.cancel)
    ctx, cert = server_context()
    token = secrets.token_hex(32)
    lock = asyncio.Lock()

    async def serve(reader, writer):
        print('TLS connection accepted', flush=True)
        link = Link(writer, options)
        try:
            hello = await asyncio.wait_for(reader.readline(), 4)
            if not hmac.compare_digest(hello.strip(), token.encode()) or lock.locked():
                return
            print("Authenticated simulator", flush=True)
            async with lock:
                try:
                    while raw := await reader.readline():
                        req = json.loads(raw)
                        try:
                            data = await link.handle(req)
                            link.emit(seq=req["seq"], data=data)
                        except Exception as exc:
                            message = "BLE operation failed"
                            if "Code=14 " in str(exc):
                                message = "Stale Mac pairing (CoreBluetooth 14)"
                            elif isinstance(exc, ValueError):
                                message = "Unavailable or disallowed Clip operation"
                            print(message, type(exc).__name__, flush=True)
                            link.emit(seq=req["seq"], error=message)
                        await writer.drain()
                finally:
                    await link.close()
        except (TimeoutError, ConnectionError, ValueError, KeyError, TypeError):
            pass
        finally:
            writer.close()

    container = subprocess.check_output([
        "xcrun", "simctl", "get_app_container", options.simulator, "cc.costore.memora.clip", "data"
    ], text=True).strip()
    rendezvous = Path(container, "Library", "Caches", "clip-bridge.json")
    rendezvous.parent.mkdir(exist_ok=True, parents=True)
    cache = tempfile.TemporaryDirectory(dir=rendezvous.parent, prefix="clip-ota-")
    packages = stage_packages(Path(cache.name), options)
    server = await asyncio.start_server(serve, "127.0.0.1", 0, ssl=ctx, ssl_handshake_timeout=5)
    port = server.sockets[0].getsockname()[1]
    with tempfile.NamedTemporaryFile(dir=rendezvous.parent, delete=False, mode="w") as f:
        json.dump(dict(port=port, cert=cert, token=token, probe=options.probe,
                       provision=options.provision, record=options.record, packages=packages), f)
    os.replace(f.name, rendezvous)
    try:
        print("Clip BLE bridge ready. Launch the simulator Runner.", flush=True)
        async with server:
            await server.serve_forever()
    finally:
        cache.cleanup()
        try:
            if json.loads(rendezvous.read_text()).get("token") == token:
                rendezvous.unlink(missing_ok=True)
        except (OSError, ValueError):
            pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--simulator", default="booted", help="simctl UDID")
    parser.add_argument("--name", required=True, help="exact advertised Clip name")
    parser.add_argument("--probe", action="store_true", help="run a read-only SDK scan and version check")
    parser.add_argument("--provision", action="store_true", help="permit confirmed control writes")
    parser.add_argument("--preview-image", action="append", default=[], help="stage signed package for inspection only")
    parser.add_argument("--expect-active", help="previously verified active signed .bin, required for OTA")
    parser.add_argument("--ota-image", action="append", default=[], help="approve exact signed .bin/.zip for test OTA")
    parser.add_argument("--record", action="store_true", help="permit recording controls on the test device")
    try:
        asyncio.run(main(parser.parse_args()))
    except (KeyboardInterrupt, asyncio.CancelledError):
        pass
