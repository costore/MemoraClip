# reSpeaker Clip SDK

The Python SDK exposes typed Clip control over BLE and a separate USB
recovery utility. Clip 1.1 uses the [main app](../mobile/app/README.md) to
authorize uploads. A Clip sends completed files directly to the
[DTLS service](../server/README.md). Neither a BLE connection nor a
fallback transport is used to transfer recordings to the phone.

Legacy RTC, file and UDP helpers in older examples describe 1.0. The BLE
transport rejects business-data commands before writing to the radio.
The retired UDP transport is restricted to loopback fixtures.
## Install for development

```sh
cd /path/to/reSpeaker_Clip/sdk
python -m pip install -e '.[dev,ble]'
pytest
```

## Check a selected Clip

```python
import asyncio
from clip import BleTransport, ClipClient

async def main():
    async with ClipClient(BleTransport(name="Clip XXXX")) as device:
        state = await device.status()
        print(state.state)
        pairing = await device.pairing_status()
        if pairing.capacity is not None:
            print(pairing.count, "of", pairing.capacity, "slots used")

asyncio.run(main())
```

Use the exact advertised name. Firmware 1.4.2 remembers up to five peers,
with one connection active at a time. Disconnect the previous client before
connecting. The BLE response identifies only the requesting peer. Earlier
firmware omits the slot counters. Keep its original pairing for the upgrade.
See [control protocol](../docs/protocol/index.md)
and [secure Wi-Fi setup](../docs/guide/wifi.md).

## Recovery

`clip.dfu` uses the existing MCUboot serial recovery path. Keep a trusted
original image, verify its hash, check device identity and power, and stop
all recording and upload work before any approved write. Use
[the recovery guide](../docs/guide/firmware-update.md). The USB update
does not require BLE approval. Reboot and verify the active digest and
`AT+VERSION`. Recording on a microphone or flashing hardware is never part
of the Python unit suite.
