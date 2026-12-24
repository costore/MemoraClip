---
layout: home
description: "reSpeaker Clip documentation: the open wearable AI recorder — the SenseCraft Voice app, the user guide, the AT command protocol, the Python and mobile SDKs, and the Zephyr firmware."

hero:
  name: reSpeaker Clip
  text: Open Wearable AI Recorder
  tagline: A clip-on recorder that captures speech on its own and turns it into transcripts, summaries and structured notes — with open firmware, open SDKs and one documented protocol.
  image:
    src: /images/hero.webp
    alt: reSpeaker Clip, front and back
  actions:
    - theme: brand
      text: Quick Start
      link: /product/quick-start
    - theme: alt
      text: SenseCraft Voice App
      link: /app/
    - theme: alt
      text: Buy
      link: https://www.seeedstudio.com/respeaker-clip-wearable-ai-recorder.html
    - theme: alt
      text: GitHub
      link: https://github.com/Seeed-Studio/reSpeaker_Clip
---

<div class="card-grid">
  <a href="/product/overview">
    <h3>Product</h3>
    <p>What the reSpeaker Clip is, what is in the box, how to wear and charge it, and the hardware behind it.</p>
  </a>
  <a href="/app/">
    <h3>SenseCraft Voice App</h3>
    <p>Pair the Clip, authorize uploads and check saved recordings on your server.</p>
  </a>
  <a href="/guide/buttons-and-display">
    <h3>User Guide</h3>
    <p>The button and the display, recording, Wi-Fi, USB and firmware updates.</p>
  </a>
  <a href="/developers/">
    <h3>Developers</h3>
    <p>Control SDKs for Python and mobile, upload integration and firmware development.</p>
  </a>
  <a href="/protocol/">
    <h3>Protocol</h3>
    <p>JSON control over Bluetooth and USB, signed OTA and DTLS uploads over Wi-Fi.</p>
  </a>
  <a href="/firmware/build">
    <h3>Firmware</h3>
    <p>Build and flash the Zephyr firmware, its architecture, power, updates and release process.</p>
  </a>
  <a href="/release_notes/">
    <h3>Releases</h3>
    <p>What changed in each version, with the firmware images of every release.</p>
  </a>
</div>

## One button, then your choice of tools

Hold the Action Button for a second to record offline. After stopping,
keep the file on the Clip or authorize direct Wi-Fi uploads.

- **Use the app.** Pair, install an update, choose networks, sign in,
  confirm the target and check server receipts.
- **Script it.** Query device status from the Python SDK.
- **Build on it.** Use the Flutter, Android and iOS SDKs for BLE control.
- **Change the device.** The firmware is a Zephyr application in this
  repository — the audio pipeline, the button behaviour, the display and the
  protocol are all yours to modify.

## Pick your path

| I want to… | Start here |
|------------|-----------|
| Set the device up and verify an upload | [Quick Start](./product/quick-start.md) |
| Know what is in the box, and the specifications | [Hardware](./product/hardware.md) |
| Use the phone app | [SenseCraft Voice App](./app/index.md) |
| Understand the button and the display | [Buttons and display](./guide/buttons-and-display.md) |
| Know about recordings, bookmarks and storage | [Recording](./guide/recording.md) |
| Set up direct Wi-Fi uploads | [Wi-Fi](./guide/wifi.md) |
| Use the USB serial port or the storage as a drive | [USB](./guide/usb.md) |
| Update the firmware | [Firmware Upgrade](./guide/firmware-update.md) |
| Control the Clip from Python | [Python SDK](./developers/python-sdk.md), [Python library and tools](./developers/python-lib.md) |
| Build a phone app | [Mobile SDK](./developers/mobile-sdk.md) |
| Check live audio support | [Capabilities](./developers/rtc-streaming.md) |
| Write a client for the device | [AT Command Protocol](./protocol/index.md) |
| Build the firmware from source | [Firmware](./firmware/index.md), [Build and Flash](./firmware/build.md) |
| Fix a problem | [Device FAQ](./guide/faq.md), [App FAQ](./app/faq.md), [Firmware Troubleshooting](./firmware/troubleshooting.md) |
| See what changed in a version | [Release Notes](./release_notes/index.md) |

## Open by design

The firmware, the Python SDK, the mobile SDKs and the app are in
[this repository](https://github.com/Seeed-Studio/reSpeaker_Clip) under the
Apache 2.0 license. See `server/` in this checkout for the DTLS
receiver, TCP/TLS commands, online playback, signed firmware distribution and test deployment.
