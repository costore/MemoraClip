---
description: "The reSpeaker Clip firmware: a Zephyr RTOS application for the nRF5340 with a nRF7002 Wi-Fi radio. What it does, its layers, its limits, where to read more."
---

# Firmware

The reSpeaker Clip runs a Zephyr RTOS application on the nRF5340 — the
application core for everything the device does, the network core as its
Bluetooth controller — with an nRF7002 for Wi-Fi. The firmware is in this
repository, builds with the nRF Connect SDK, and is organised so that the
device can be changed at every level: the audio path, the user interface, the
protocol, the power behaviour.

The [firmware architecture](architecture/index.md) describes firmware updates,
account isolation, the recording queue and the outbound DTLS connection.

## What the firmware does

| Capability | How it is used | Main source |
|------------|----------------|-------------|
| **Recording** | Action Button or `AT+START` / `AT+STOP`, pause and resume, bookmarks with `AT+MARK`; two modes, *normal* and *enhanced* | `clip_event.c`, `audio.c`, `button.c` |
| **Audio** | PDM microphones → delay-aligned merge → high-pass → integer AGC → limiter → noise suppression and dereverberation in enhanced mode → Opus, 32 kbps mono at 16 kHz | `audio.c` |
| **Storage** | One session per recording on the microSD card: five-minute files, `session.json`, `marks.bin`; the card is powered down when idle | `storage.c` |
| **Direct upload** | Closed SD sessions, selective retransmission, SHA-256 checks and durable receipts | `transfer.c`, `upload_protocol.c`, `upload_dtls.c` |
| **Wi-Fi** | Clip stores up to five WPA2 Personal or open networks in priority order | `wifi.c`, `upload_config.c` |
| **Commands** | AT/JSON control on BLE, local USB maintenance, separate screen approvals | `at_server.c`, `at_commands.c`, `upload_control.c` |
| **Display and haptics** | OLED status bar, recording animation, pairing guide, power-off screen, error text, update progress; vibration patterns | `display.c`, `haptic.c` |
| **Live upload** | Opus bursts over DTLS, with optional Bluetooth forwarding via a connected phone | `transfer.c`, `upload_relay.c`, `ble.c` |
| **Power** | Idle radio shutdown, fuel gauge, low-battery pauses, recording priority | `battery.c`, `clip_event.c`, `transfer.c` |
| **Updates** | MCUboot overwrite-only, authenticated BLE OTA during normal operation, USB recovery | `ota_gate.c`, `clip_event.c`, `patches/mcuboot/` |
| **Settings** | Retain existing settings and bonding. Store sealed Wi-Fi profiles and the device grant separately | `config.c`, `upload_store.c` |

## Two images from one source

| Variant | Console | Use |
|---------|---------|-----|
| **Debug** | UART console on; logs also written to the SD card | Development, field debugging |
| **Production** | Console off | Battery life, the shipped firmware |

Both are sysbuild images — bootloader, application core and network-core
controller — produced by one `west build`; see [Build and Flash](build.md).

## Limits to keep in mind

- **Image size.** The signed application must fit in 950,272 bytes.
  The factory serial-number page starts at `0xFE000`. Production 1.4.11
  uses 843,196 bytes including the MCUboot header and signature.
- **Memory.** The application has 450,560 bytes of SRAM. The 1.4.11
  production link leaves 1,856 bytes free. The shared system heap is
  75,008 bytes. Static spare space and runtime stack use are distinct.
- **Five bonds.** Both profiles allow one active BLE link. Stay
  on the matching production configuration for a normal upgrade.
  Check the current version and power before approving the install.
- **Recording priority.** Archive uploads pause during recording. Live upload defaults to on after setup.
  A new recording request preempts an active upload. The Clip closes
  its connection and retains the unfinished job for a later retry.
- **Network choice.** Clip prefers Wi-Fi. When it cannot join, a linked
  iPhone can [relay encrypted datagrams](../guide/wifi.md#bluetooth-fallback).
  Clip keeps unconfirmed recordings on its card.

## In this section

- [Build and Flash](build.md) — toolchain, build, flash, console, image budget.
- [Architecture](architecture/index.md) — the overview, with links to its
  pages: modules, data flow and state machines, threads and memory, hardware
  interfaces and configuration.
- [Power Management](power.md) — the idle budget and the regulator map.
- [Add a Custom AT Command](extend-at.md) — the protocol from the firmware side.
- [Custom App Guide](custom-app.md) — your own application on this board:
  sysbuild defaults, signing, OTA, recovery.
- [Testing](testing.md) — host test suites, the hardware test images, audio
  quality.
- [Release Process](release.md) — versions, artifacts, tagging and CI.
- [Troubleshooting](troubleshooting.md) — build, console, runtime, storage,
  recovery.

For the device in the field, start with the
[Firmware Upgrade guide](../guide/firmware-update.md) instead.
