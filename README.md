<img src="docs/assets/product/banner.webp" alt="reSpeaker Clip — Open Wearable AI Recorder: noise suppression with a two-microphone array, BLE 5.3 and Wi-Fi 6, 2 GB of local storage, open SDK and firmware" width="100%">

# Memora Clip

[Firmware](applications/clip/) · [iOS app](mobile/app/) · [Server](server/) · [ChatGPT connection](server/mcp/README.md) · [Documentation](docs/) · [License](LICENSE)

**Clip firmware and Memora Clip on iOS.** Record offline, manage
the device and upload sessions directly from the Clip to a verified DTLS
server. Live upload defaults to on and sends half a second of audio per batch.
Select **Continue with Bluetooth** during setup to use a connected
iPhone's network without saving any Wi-Fi profiles. If you add Wi-Fi
later, Clip prefers it and uses the phone when Wi-Fi is unavailable.
The [iOS app](mobile/app/README.md) uses TCP with TLS to control uploads,
stream one playable recording per session and fetch signed firmware from
the [C++ server](server/README.md). See the [current validation results](server/reports/VALIDATION-TLS.md). The [earlier verification record](server/reports/VALIDATION.md) covers firmware 1.4.0.
**Linked phones** shows which phones can read the recorder’s cloud library.
The optional [ChatGPT integration](server/mcp/README.md) uses QR consent
and OAuth for read-only access to all recorders linked to this phone.
The same C++ process serves the app, the recorders and MCP.

Clip remembers up to five paired phones or computers and connects to one at a time.
Published 1.0 documentation describes the earlier protocol.

[Upstream documentation](https://seeed-studio.github.io/reSpeaker_Clip/) ·
[Quick Start](docs/product/quick-start.md) ·
[AT Command Reference](docs/protocol/at-commands.md) ·
[Product page](https://www.seeedstudio.com/respeaker-clip-wearable-ai-recorder.html) ·
[Seeed Wiki](https://wiki.seeedstudio.com/respeaker_clip_getting_started/)

## Highlights

| | |
|---|---|
| **One button, works alone** | Hold the Action Button for about a second to record; click it to mark a moment, double-click to pause. Recordings are stored on the device as Opus; the OLED and a vibration motor give feedback. |
| **Clearer speech** | Two PDM microphones with automatic gain and peak control. *Enhanced* reduces noise and late room reflections during both live and offline recording. |
| **Memora Clip** | Manage Clip without a login. Browse a single cloud library and play live previews or complete recordings on demand. |
| **Connectivity** | Bluetooth LE for control, signed updates and encrypted upload relay, Wi-Fi STA for direct DTLS upload, USB for maintenance and recovery |
| **Open SDKs** | A Python SDK with command-line tools; Flutter, Android and iOS SDKs; the existing Flutter app. |
| **Updatable in the field** | Signed firmware updates over Bluetooth or USB — no probe, no opened case. |
| **Built for battery** | Wi-Fi powers down between archive attempts. Live mode increases radio use. Battery life with live audio has not been measured. |

## How it works

1. **Initialize a new Clip** with the **Initialize** button next to **+**. [Install the signed firmware](docs/guide/firmware-update.md#initialize-a-new-clip) and tap **Add Clip** after verification. Use **+** to add an already prepared recorder.
2. **Complete setup** by choosing Wi-Fi or **Continue with Bluetooth** and confirming the destination under **Cloud uploads**. The iOS home screen opens after both steps pass. Clip tries to activate its DTLS credential automatically. Use **Verify and activate** within the first hour if needed.
3. **Record** offline. Once configured, Clip automatically uploads complete recordings still on the card as well as newly finished sessions. Live audio has a separate switch.
4. **Open Recordings** to see each recording’s duration and play it. Swipe down to dismiss the player and stop playback. The server keeps the original files and creates one seekable WAV for playback. The phone can leave during a direct Wi-Fi upload.
5. **Check Cloud uploads** for pending work. Clip releases each verified local copy after checking the cloud receipt and file digests. Interrupted and unverified recordings stay on the card.

## Documentation

This project is based on [Seeed Studio reSpeaker Clip at ea4e9f2](https://github.com/Seeed-Studio/reSpeaker_Clip/tree/ea4e9f2ea9bf83c1746853be7e2f9ff00fb04108).
The [documentation in this repository](docs/README.md) covers the Memora Clip changes.
GitHub Pages publishing requires a manual action.

| Section | What is in it | Start with |
|---------|---------------|------------|
| Product | What the Clip is, its hardware, what is in the box | [Quick Start](docs/product/quick-start.md) |
| App | Device management, saved recordings and upload receipts | [App](docs/app/index.md) |
| Guide | Buttons and display, recording, Wi-Fi, USB, firmware updates, FAQ | [Firmware Update](docs/guide/firmware-update.md) |
| Developers | Control SDKs and simulator instructions | [Mobile](mobile/app/tool/README.md) |
| Protocol | Control commands, events, DTLS and BLE OTA | [Protocol](docs/protocol/index.md) |
| Firmware | Build and flash, architecture, power, extending and custom apps, testing, troubleshooting, release process | [Firmware](docs/firmware/index.md) |
| Release notes | One page per version | [Releases](docs/release_notes/index.md) |

## Get started

### Use the device

Use the main app with your Clip. See [Wi-Fi and upload](docs/guide/wifi.md)
and [BLE updates](docs/protocol/ble-ota.md).

### Control it from code

The Python SDK (`sdk/`) supports Bluetooth control and USB recovery.

```sh
cd sdk && python -m pip install -e '.[ble]'
```

```python
import asyncio
from clip import BleTransport, ClipClient

async def main() -> None:
    async with ClipClient(BleTransport(name="Clip")) as clip:
        print(await clip.status())                      # state, battery, free space

asyncio.run(main())
```

The [Python SDK](sdk/README.md) includes a control terminal and a USB
recovery utility. File pull, plaintext sync and BLE streaming are retired.

### Build your own app

The [Flutter SDK](mobile/sdk/flutter/README.md) provides typed upload control,
MTU-aware provisioning and signed OTA. [The app](mobile/app/README.md) handles
phone authentication, device grants and TLS receipts. Native control SDKs live under
`mobile/sdk/`.

### Build the firmware

The two original development signing keys are publicly available upstream.
The setup script below verifies their pinned hashes and stores them outside
Git tracking. See [development signing](docs/firmware/build.md#development-signing)
for offline setup and the limits of the original trust root.

You need an nRF Connect SDK **v3.3.0** workspace and the Zephyr SDK 0.17.0;
this repository is a Zephyr module, not a west workspace. The board's five
**MCUboot patches** go into that workspace once: they give the bootloader its
OLED status screen, its recovery rules and its erase commands.

```sh
west init -m https://github.com/nrfconnect/sdk-nrf --mr v3.3.0 ~/ncs/v3.3.0
cd ~/ncs/v3.3.0 && west update && west sdk install --sdk-version 0.17.0
pip install -r zephyr/scripts/requirements-base.txt -r nrf/scripts/requirements.txt
git clone git@github.com:matrix-agent116/Clip.git
python3 Clip/tools/prepare_dev_keys.py --upstream

for p in "$PWD"/Clip/patches/mcuboot/0*.patch; do
  git -C bootloader/mcuboot apply --check "$p" 2>/dev/null && git -C bootloader/mcuboot apply "$p"
done
git -C bootloader/mcuboot status --short     # eight lines: six patched files, two new ones
```

The loop skips a patch silently when its check fails, so count the lines.
**Without the patches the build still succeeds** — with a bootloader that has
no screen, enters recovery on a long press even on battery, and cannot erase
the card or the settings. Apply them again after a fresh NCS install or a
`west update` that moved `bootloader/mcuboot`.

```sh
source ~/ncs/v3.3.0/zephyr/zephyr-env.sh
cd Clip
export ZEPHYR_EXTRA_MODULES=$(pwd)     # required: an env var, not a -D

# Debug image: UART console on, logs also written to the SD card
west build --build-dir build-clip --board clip/nrf5340/cpuapp applications/clip

# Production image: console off, lowest idle power
west build --build-dir build-clip-prod --board clip/nrf5340/cpuapp applications/clip \
  -- -DSNIPPET_ROOT=$(pwd)/applications/clip -DSNIPPET=production

# Flash with a J-Link probe on the SWD pads
west flash --build-dir build-clip && nrfutil device reset
```

`west flash --reset` does not work on this board. The board identifier is
`clip/nrf5340/cpuapp`. What each patch changes, and how to change one:
[Build and Flash](docs/firmware/build.md#the-mcuboot-patches)
and [patches/mcuboot/README.md](patches/mcuboot/README.md).

A device in the field is updated over Bluetooth or USB instead — the Clip
ships in a closed housing:
[Firmware Update](docs/guide/firmware-update.md).

## The protocol in one look

BLE carries AT control and replies. Each command is serialized. Recording
bytes travel via [DTLS over UDP](server/PROTOCOL.md).

```text
App:    AT+GSTAT
Device: {"ok":true,"data":{"state":"IDLE","recording":false,"battery":85,"charging":true,"mode":"normal",...}}

App:    AT+START
Device: {"ok":true,"data":{"session":"20240203100000",...}}
Device: {"event":"state","state":"RECORDING","session":"20240203100000"}

App:    AT+MARK
Device: {"ok":true,"data":{"offset":45}}

App:    AT+STOP
Device: {"ok":true,"data":{"duration":600,...}}

App:    AT+UP?
Device: {"ok":true,"data":{"phase":"idle","queued":1,"auto":false,...}}
```

See the [AT reference](docs/protocol/at-commands.md) for command permissions
and the [server guide](server/README.md) for upload and recovery tests.

## Hardware

| | |
|---|---|
| Main controller | nRF5340 — the application core runs the firmware, the network core the Bluetooth LE 5.3 controller |
| Wi-Fi | nRF7002 — Wi-Fi 6, 2.4 and 5 GHz, station mode in Clip 1.1 |
| Microphones | 2 × PDM, merged to 16 kHz mono |
| Display and feedback | CH1115 OLED, 88 × 48 pixels; vibration motor |
| Storage | microSD card inside the housing (FAT32; 2 GB in the product) and 8 MB of SPI flash for settings and firmware update slots |
| Power | nPM1300 power manager with the nRF Fuel Gauge; 240 mAh Li-Po battery |
| USB | CDC ACM serial port (AT commands) and SD-card mass storage, through the magnetic charging base |

Pins, buses and regulators:
[Architecture](docs/firmware/architecture/index.md)
and [Power Management](docs/firmware/power.md).
Drawings and the 3D model: [Hardware](docs/product/hardware.md).

## Repository layout

| Path | What it is |
|------|------------|
| `applications/clip/` | Firmware, recording, storage, controls, DTLS client and OTA gate |
| `server/` | C++20, CMake and libhv service for TLS control, DTLS ingest, playback and firmware |
| `boards/seeed/clip/` | Board support: device trees, partitions, MCUboot and sysbuild configuration |
| `patches/mcuboot/` | The MCUboot patches: OLED display, recovery rules, factory commands |
| `lib/`, `drivers/` | Opus, SpeexDSP, Lua, the USB DFU trigger; the button driver |
| `sdk/` | The Python SDK (`respeaker-clip-sdk`) and its command-line tools |
| `mobile/` | The SenseCraft Voice app, and the Flutter, Android and iOS SDKs |
| `applications/clip/tests/` | The older Python library, its tools, and the host test suite |
| `samples/` | Eleven enclosed-case-ready demos (USB CDC console + `clip.dfu` flashing), from `hello_world` to Wi-Fi, BLE, Opus and Lua — see [`samples/README.md`](samples/README.md) |
| `tests/` | Hardware test images: hardware test, BLE DTM, Wi-Fi radio, Wi-Fi shell, battery cycling |
| `skills/` | Instructions for AI coding agents: `clip-dev` for the firmware, `clip-sdk` for the Python SDK |
| `docs/` | This documentation |

## Testing

```sh
(cd sdk && python -m pytest -q)
(cd applications/clip/tests && CLIP_SKIP_DEVICE_TESTS=1 python -m pytest -m unit tests/test_reply_pairing.py tests/test_unit.py)
(cd mobile/sdk/flutter && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter pub get && flutter analyze && flutter test)
bash applications/clip/tests/host/test.sh
cmake -S server -B build-work/tls-build -DCMAKE_BUILD_TYPE=Release
cmake --build build-work/tls-build --parallel 4
ctest --test-dir build-work/tls-build --output-on-failure
```

For cross-language and interrupted upload tests, see [host tests](server/README.md).
None of these commands flashes a board.

CI runs on pull requests and on pushes to `main` and the release branches:
it compiles the application and every sample and test image, runs both Python
host suites, and analyzes and unit-tests the mobile SDKs and the app. The
device suites are not run there. What each image is for, and the audio quality
standard: [Testing](docs/firmware/testing.md).

## Contributing

Code must compile with zero warnings, and documentation is updated together
with the code it describes. See [CONTRIBUTING.md](CONTRIBUTING.md) and
[CLAUDE.md](CLAUDE.md), which also lists the known pitfalls of the board.

The product name is spelled **reSpeaker** (lowercase *r*).

## License

The firmware, the SDKs and the app are licensed under the
[Apache License 2.0](LICENSE). The mobile SDKs carry the same license in
`mobile/sdk/*/LICENSE`. Third-party libraries — Opus, SpeexDSP, Lua — keep
their own licenses.

## Acknowledgements

- [Nordic Semiconductor](https://www.nordicsemi.com/) — nRF Connect SDK, nRF5340, nRF7002, nPM1300
- [Zephyr Project](https://zephyrproject.org/) — RTOS
- [Seeed Studio](https://www.seeedstudio.com/) — reSpeaker Clip hardware

## References

- [nRF Connect SDK](https://docs.nordicsemi.com/bundle/ncs-latest/page/nrf/index.html) — this firmware targets NCS v3.3.0
- [Zephyr Project](https://docs.zephyrproject.org/) — Zephyr RTOS documentation
- [nRF5340](https://www.nordicsemi.com/Products/nRF5340) · [nRF7002](https://www.nordicsemi.com/Products/nRF7002) · [nPM1300](https://www.nordicsemi.com/Products/nPM1300) — product pages
