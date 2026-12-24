---
description: "Use the local Python SDK for BLE control and USB recovery on Clip 1.1."
---

# Python SDK

Use the SDK in this checkout to control a device. The main app handles
Wi-Fi credentials, device grants and OTA. The server receives recordings
directly from the Clip.

## Install

```sh
cd sdk
python -m venv .venv
. .venv/bin/activate
python -m pip install -e '.[dev,ble]'
pytest
```
## First contact over Bluetooth

```python
import asyncio
from clip import BleTransport, ClipClient

async def main() -> None:
    async with ClipClient(BleTransport(name="Clip XXXX")) as clip:
        print(await clip.status())          # state, battery, session, free space
        print(await clip.battery())
        print(await clip.firmware_version())

asyncio.run(main())
```

Replace `Clip XXXX` with the selected advertised name, or use the address
reported by the OS. Close other controllers before connecting. Keep the
existing bond. Follow system pairing prompts and check the Clip display.

## Control and diagnostics

Use `await clip.request("AT+UP?")` for the upload state on 1.1.
A successful radio connection alone does not indicate a saved recording.
Read the [upload protocol](../protocol/udp.md) and the app's TLS receipt.

The BLE transport serializes commands and subscribes to the control
response only. Legacy download, bulk listing, RTC, password provisioning
through `AT+WSTA` and UDP announcement commands are rejected locally.
UDP test helpers are limited to loopback fixtures. Local parsers can still
process older files. Never log the contents of control writes.

## Recovery

Keep a verified signed image matching the board and bootloader before
using the serial recovery tools. See [firmware update](../guide/firmware-update.md).
