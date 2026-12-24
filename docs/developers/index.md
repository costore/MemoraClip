---
description: "Use reSpeaker Clip 1.1 control, firmware update and Wi-Fi DTLS uploads from the main app and SDKs."
---

# For Developers

Clip 1.1 uses Bluetooth LE for AT control and signed firmware updates.
The Clip uploads completed recordings to an authorized server over Wi-Fi.
USB remains available for maintenance and recovery.

## Pick your path

| You want to… | Use | Written in |
|--------------|-----|------------|
| Control a Clip from a script, a notebook or a server | [Python SDK](python-sdk.md) | Python |
| Interpret old test scripts | [1.0 Python test helpers](python-lib.md) | Python |
| Integrate completed audio delivery | [DTLS upload](../protocol/udp.md) | C, C++20 |
| Build your own phone app | [Mobile SDK](mobile-sdk.md) — Flutter, Android, iOS | Dart, Kotlin, Swift |
| Write a client for another platform | [AT command protocol](../protocol/index.md) | any language |
| Change what the device itself does | [Firmware](../firmware/build.md) | C on Zephyr RTOS |
| Let an AI coding agent do the firmware work | the `skills/clip-dev` skill in this repository | — |

## How the pieces fit

An app sends a short command such as `AT+VERSION` and receives JSON.
Read [the protocol](../protocol/index.md) for command serialization and
chunked settings. The server validates a per-device grant and returns a
receipt only after persistence. The phone queries receipts, streams completed recordings and fetches signed firmware over TCP with TLS.
See [live audio capabilities](rtc-streaming.md) before integrating a recorder.

## The repository

| Directory | What it is |
|-----------|------------|
| `applications/clip/` | The firmware of the device: application, Kconfig, board linker scripts |
| `boards/seeed/clip/` | Board support: device trees, partitions, MCUboot and sysbuild configuration |
| `sdk/` | The Python SDK (`respeaker-clip-sdk`) with its command-line tools |
| `mobile/` | The SenseCraft Voice app and the Flutter, Android and iOS SDKs |
| `server/` | CMake/libhv DTLS receiver, TLS commands, audio transcoding, firmware and deployment tests |
| `applications/clip/tests/` | The older Python library, its command-line tools, and the host test suite |
| `lib/`, `drivers/` | Opus, SpeexDSP, Lua and the USB DFU trigger; the button and OLED drivers |
| `samples/` | Eleven enclosed-case-ready demos with a USB CDC console and `clip.dfu` flashing — see [`samples/README.md`](https://github.com/Seeed-Studio/reSpeaker_Clip/blob/main/samples/README.md) |
| `tests/` | Ten firmware test images: the hardware test, BLE DTM, Wi-Fi radio test, Wi-Fi shell, two throughput tests, Wi-Fi/BLE coexistence, battery cycling, suspend-to-RAM, the reference board |
| `patches/mcuboot/` | The MCUboot patches: OLED display, recovery rules, factory commands |
| `skills/` | Instructions for AI coding agents: `clip-dev` for firmware, `clip-sdk` for the Python SDK |
| `docs/` | This documentation |

## Ground rules

- **The firmware is the contract.** These pages describe the code in this
  repository. When a page and the source disagree, the source wins — and the
  page should be fixed.
- **Do not break the response shape.** Success is `{"ok":true,"data":{...}}`,
  failure is `{"ok":false,"msg":"..."}`. Every client depends on it.
- Check `AT+VERSION` on connection. Use 1.0 only for identification and
  the first signed upgrade. Rediscover services on reconnection. The 1.0
  router and UDP announcement commands are retired.

## Tutorials and examples

- [Set up Wi-Fi on the Clip](../guide/wifi.md) and check upload readiness.
- [Add a custom AT command](../firmware/extend-at.md) — the firmware side.
- [Tutorials and showcase](tutorials.md) — what other people built with the
  Clip, and where to find their guides.
