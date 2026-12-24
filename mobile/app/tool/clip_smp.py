"""Restricted SMP transport for the Simulator's debug-only Mac BLE bridge.

Accepts image hashes, never arbitrary SMP frames. Images are independently
approved by an operator at bridge startup. No settings or FS operations.
"""
import asyncio
import hashlib
import json
from pathlib import Path
import struct
import zipfile

import cbor2
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

SMP = "da2e7828-fbce-4e01-ae9e-261174997c48"
BOARD_PUBLIC = Path(__file__).resolve().parents[3] / "boards/seeed/clip/sysbuild/root-rsa-2048_pub.pem"
HEADER = struct.Struct(">BBHHBB")
MAX_APP = 950272
MAX_NET = 222 * 1024


def validate_image(index, data):
    if not 848 < len(data) <= (MAX_APP, MAX_NET)[index]:
        raise ValueError("Invalid signed length")
    magic, address, header, protected, size, flags = struct.unpack_from("<IIHHII", data)
    end = header + size
    if (magic != 0x96F3B83D or address != (0, 0x1008800)[index] or header != 512 or
            protected or flags != (0, 0x100)[index] or end + 336 != len(data)):
        raise ValueError("Wrong Clip image header")
    public = serialization.load_pem_public_key(BOARD_PUBLIC.read_bytes())
    der = public.public_bytes(serialization.Encoding.DER, serialization.PublicFormat.PKCS1)
    digest = hashlib.sha256(data[:end]).digest()
    tlvs = (struct.pack("<HHHH", 0x6907, 336, 0x10, 32) + digest +
            struct.pack("<HH", 1, 32) + hashlib.sha256(der).digest() +
            struct.pack("<HH", 0x20, 256))
    if data[end:-256] != tlvs:
        raise ValueError("Wrong Clip image digest or boot key")
    public.verify(data[-256:], data[:end],
                  padding.PSS(mgf=padding.MGF1(hashes.SHA256()), salt_length=32),
                  hashes.SHA256())
    return digest


def approve_package(path):
    """Copy into memory once to avoid a file replacement during upload."""
    path = Path(path)
    if not path.is_file() or path.stat().st_size > 2 * 1024 * 1024:
        raise ValueError("Invalid package size")
    if path.suffix.lower() == ".bin":
        images = [path.read_bytes()]
    elif path.suffix.lower() == ".zip":
        with zipfile.ZipFile(path) as z:
            names = ["manifest.json", "clip.signed.bin"]
            if "ipc_radio.bin" in z.namelist():
                names.append("ipc_radio.bin")
            if sorted(z.namelist()) != sorted(names):
                raise ValueError("Unexpected Clip archive contents")
            raw = []
            for name, limit in zip(names, (16384, MAX_APP, MAX_NET)):
                with z.open(name) as stream:
                    data = stream.read(limit + 1)
                    if len(data) > limit:
                        raise ValueError("Oversize ZIP member")
                    raw.append(data)
            manifest = json.loads(raw[0])
            if manifest["format-version"] != 1 or manifest["name"] != "clip":
                raise ValueError("Invalid Clip manifest")
            images = raw[1:]
            files = sorted(manifest["files"], key=lambda f: int(f["image_index"]))
            if len(files) != len(images):
                raise ValueError("Missing image")
            for i, entry in enumerate(files):
                if (int(entry["image_index"]) != i or entry["file"] != names[i + 1] or
                        entry["board"] != ("clip", "clip/nrf5340/cpunet")[i] or
                        entry["soc"] != "nrf5340" or entry["size"] != len(images[i])):
                    raise ValueError("Wrong image target")
    else:
        raise ValueError("Expected a signed .bin or .zip")
    for i, data in enumerate(images):
        validate_image(i, data)
    return tuple(hashlib.sha256(data).hexdigest() for data in images), images


class SmpClient:
    def __init__(self, link):
        self.link = link
        self.seq = 0
        self.buffer = bytearray()
        self.responses = asyncio.Queue(maxsize=8)
        self.limit = min(480, link.services.get_characteristic(SMP).max_write_without_response_size)

    def notify(self, _, data):
        self.buffer.extend(data)
        if len(self.buffer) >= HEADER.size:
            _, _, size, _, _, _ = HEADER.unpack_from(self.buffer)
            if size > 4096 or len(self.buffer) >= HEADER.size + size:
                if not self.responses.full():
                    self.responses.put_nowait(bytes(self.buffer))
                self.buffer.clear()

    async def request(self, op, group, command, args):
        payload = cbor2.dumps(args)
        self.seq = (self.seq + 1) & 255
        packet = HEADER.pack(op, 0, len(payload), group, self.seq, command) + payload
        if len(packet) > self.limit:
            raise ValueError("SMP packet larger than negotiated ATT")
        await self.link.write_gatt_char(SMP, packet, response=False)
        response = await asyncio.wait_for(self.responses.get(), 30)
        header = HEADER.unpack_from(response)
        if header != (op + 1, 0, len(response) - 8, group, self.seq, command):
            raise ValueError("Mismatched SMP reply")
        body = cbor2.loads(response[8:])
        if not isinstance(body, dict) or body.get("rc", 0) or body.get("err"):
            raise ValueError("SMP request rejected")
        return body

    async def upload(self, images, progress, expected=None):
        if self.limit < 96:
            raise ValueError("MTU too small for SMP")
        total = sum(map(len, images))
        done = 0
        await self.link.start_notify(SMP, self.notify)
        try:
            current = (await self.request(0, 1, 0, {}))["images"]
            # Never write a byte to an unrecognized active version or
            # overwrite an existing pending upgrade belonging to another run.
            if expected is not None and (any(i.get("pending") for i in current) or
                    not any(i.get("active") and i.get("image", 0) == 0 and
                            i.get("slot") == 0 and i.get("hash") == expected for i in current)):
                raise ValueError("Unexpected active image or pending upgrade")
            pending = []
            for index, image in enumerate(images):
                digest = validate_image(index, image)
                if any(info.get("image", 0) == index and info.get("active")
                       and info.get("hash") == digest for info in current):
                    done += len(image)
                    progress(done, total)
                    continue
                offset = 0
                while offset < len(image):
                    args = {"off": offset}
                    if not offset:
                        args.update(image=index, len=len(image), sha=hashlib.sha256(image).digest())
                    size = (self.limit - HEADER.size - len(cbor2.dumps({**args, "data": b""})) - 2) & ~3
                    if size <= 0:
                        raise ValueError("MTU too small")
                    args["data"] = image[offset:offset + size]
                    reply = await self.request(2, 1, 1, args)
                    next_offset = reply.get("off")
                    if (type(next_offset) is not int or not offset < next_offset <= len(image)
                            or (offset and next_offset > offset + size) or reply.get("match") is False):
                        raise ValueError("Invalid upload acknowledgement")
                    offset = next_offset
                    progress(done + offset, total)
                done += len(image)
                pending.append((index, digest))
            if not pending:
                raise ValueError("Images already active")
            slots = (await self.request(0, 1, 0, {}))["images"]
            for index, digest in pending:
                if not any(info.get("image", 0) == index and info.get("slot") == 1 and
                           info.get("hash") == digest for info in slots):
                    raise ValueError("Uploaded slot does not match")
            for _, digest in pending:
                await self.request(2, 1, 0, {"hash": digest, "confirm": True})
            await self.request(2, 0, 5, {})
        finally:
            if self.link.is_connected:
                try:
                    await self.link.stop_notify(SMP)
                except Exception:
                    pass
