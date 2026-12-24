---
description: "What the reSpeaker Clip is: an open wearable AI recorder with two microphones, Bluetooth LE and Wi-Fi. Who it is for, how it works with the app, the SDKs and AI services."
---

# reSpeaker Clip

The reSpeaker Clip records speech to local storage with two microphones.
Clip uploads to a trusted server over Wi-Fi. Firmware 1.4.8 can use
a connected iPhone as a relay when Wi-Fi is unavailable. The firmware,
app, SDKs and protocol are open.

![reSpeaker Clip: 14 hours in enhanced mode, 18 hours in endurance mode — the normal mode of the firmware — per charge](../assets/product/intro.webp)

## At a glance

| Area | What it is |
|---|---|
| **Pickup** | Two PDM microphones, 360° omnidirectional, up to 3 metres |
| **Recording** | Works without a phone: 2 GB of internal storage, 14–18 hours of recording per charge |
| **Feedback** | 0.5-inch OLED display and a vibration motor |
| **Connectivity** | Bluetooth LE 5.3, Wi-Fi 6 (2.4 GHz and 5 GHz), USB |
| **Audio** | 16 kHz mono Opus. *Enhanced* reduces noise and room reflections even during live uploads. |
| **AI** | Speech-to-text and summaries with the provider of your choice — or with a model on your own machine |
| **Open** | Zephyr firmware, Python SDK, Flutter / Android / iOS SDKs and the companion app, under the Apache 2.0 license |

## Who it is for

- **Meetings and classes** — put it on the table or on your collar, mark the
  important moments with a click, and walk away with a transcript and meeting
  minutes.
- **Interviews and research** — capture the raw voice data first, then turn it
  into searchable text and notes.
- **Retail and service training** — record conversations on the floor and
  review them afterwards for coaching and quality control.
- **Developers and enterprises** — build your own app on the SDKs, connect the
  device to internal systems or privately deployed models, or change the
  device behaviour in the firmware.

## How it works

1. **Record.** Hold the Action Button for about a second and release. The
   device vibrates and records to its own storage — no phone has to be
   nearby. Click the button to mark a moment, double-click to pause and to
   continue; hold it again to stop.
2. **Authorize.** Set up [Wi-Fi](../guide/wifi.md), verify the destination
   and approve it on the Clip. Versions 1.4.5 and later automatically upload complete
   recordings still on the card and each newly finished recording.
3. **Verify.** Open **Recordings** to play a saved session. The
   recorder checks the receipt and each file before removing its copy.

Local playback, transcription and summaries for existing phone files are
separate from device uploads.

## Connections

| Transport | Use it for |
|-----------|------------|
| Bluetooth LE | Pairing, recording control, configuration, status, signed OTA and encrypted upload relay |
| Wi-Fi | The Clip joins a saved network and connects to the DTLS service |
| USB | Serial maintenance, storage access and firmware recovery |

The details are in the [AT command protocol](../protocol/index.md).

## What is in the ecosystem

| Piece | What it is |
|-------|------------|
| [The device](hardware.md) | nRF5340 + nRF7002 wearable recorder with OLED, haptics and 2 GB of storage |
| [SenseCraft Voice app](../app/index.md) | Pairing, configuration, firmware updates, upload management and local playback |
| [Python SDK](../developers/python-sdk.md) | Control the device and query status from a computer |
| [Mobile SDKs](../developers/mobile-sdk.md) | Flutter, Android and iOS SDKs for building your own app |
| [AT command protocol](../protocol/index.md) | BLE and USB control capabilities |
| [Firmware](../firmware/build.md) | The Zephyr RTOS firmware of the device, buildable from this repository |

## Where to go next

- [Buy at Seeed Studio](https://www.seeedstudio.com/respeaker-clip-wearable-ai-recorder.html) — the product page (SKU 100020126).
- [Seeed Wiki: Getting Started](https://wiki.seeedstudio.com/respeaker_clip_getting_started/) — the official getting-started notes, the firmware
  update guide and the Q&A.
- [Hardware](hardware.md) — parts, wearing, specifications.
- [Quick Start](quick-start.md) — from the box to a first summary in ten minutes.
- [SenseCraft Voice app](../app/index.md) — what the app can do.
- [AT command protocol](../protocol/index.md) — if you are writing a client.
