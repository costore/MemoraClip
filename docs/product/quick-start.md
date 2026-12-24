---
description: "Set up Clip 1.1, configure Wi-Fi in the main app and verify an authorized recording upload."
---

# Quick Start

Begin offline. Set up the server before making a recording for upload.

You need the Clip itself ([buy it at Seeed Studio](https://www.seeedstudio.com/respeaker-clip-wearable-ai-recorder.html)), its charging
base and cable, and a phone. No programmer, no opened case.

## 1. Charge it

Connect the charging base to a USB power adapter or a computer with the
USB-C cable and place the Clip on it, contacts facing down. The OLED shows
that it is charging. Details are in [Hardware](hardware.md#charging).

## 2. Turn it on and put it on

Press and hold the **Action Button** until the display lights up. Clip it to
your collar with the lapel clip, attach it with the magnetic patch, or hang it
around your neck with the lanyard — whichever suits the situation.

## 3. Install the app

Use the build from `mobile/app` that matches your TLS management
service. The publicly distributed app may lack these controls.
Keep the same bundle identifier to preserve existing app data.

## 4. Add the Clip in the app

For a new Clip, tap **Initialize** beside **+** on the iOS home screen.
Choose the recorder and follow the [first update instructions](../guide/firmware-update.md#initialize-a-new-clip).
After verification, tap **Add Clip**. You can also add a prepared Clip
from **+**. Confirm the Bluetooth pairing request when it appears.

<div class="shot-row">
  <img src="../assets/app/add-device.jpg" alt="Home screen with the Add Device button">
  <img src="../assets/app/scan.jpg" alt="Searching for devices: one Clip found, with a Connect button">
  <img src="../assets/app/pair.jpg" alt="Bluetooth pairing request for the Clip">
</div>

If the Clip does not appear, switch it on, keep the phone within half a metre
of it and scan again. More help is in [Connect a device](../app/connect.md).

## 5. Prepare a test and record

Complete [network and upload setup](../guide/wifi.md). Choose Wi-Fi
or **Continue with Bluetooth**, then confirm **Cloud uploads**. A configured Clip on 1.4.5 or later uploads all
complete pending recordings, including sessions made before setup.
Use a card containing only approved samples for a test.

Hold the **Action Button** for about a second, until the device vibrates once,
and release. The display shows a recording animation. Hold it again to stop.
A single click marks the current moment, and a double-click pauses the
recording — double-click again to continue.

![Button gestures: start and stop a recording by holding for a second, mark a moment with a click](../assets/product/recording-ops.webp)

The recording is stored on the Clip itself, so the phone does not have to stay
connected while you record.

## 6. Verify the upload

Let the Clip connect to a saved Wi-Fi network. Open **Recordings**
to check the session. Tap **Retry** in the upload queue if needed.
Check the saved recording receipt in the app. Wi-Fi and handshake success
alone do not prove persistence. See [upload status](../app/recordings.md).

## 7. Transcribe and summarize an existing phone file

The upload queue does not copy audio to the phone. The steps below apply
only to recordings already available locally.

Transcription needs a speech-to-text service and a language model. Open
**AI CONFIG** at the bottom of the app and check that both **STT Service** and
**LLM Service** are configured. If one shows *Not configured*, tap it, choose a
provider, enter its access key and tap **Test Connection**.

<div class="shot-row">
  <img src="../assets/app/ai-config.jpg" alt="AI Configuration page with STT and LLM services">
  <img src="../assets/app/llm-form.jpg" alt="Form for a new language model provider">
</div>

Then open a recording and tap **Transcribe & Summarize**. Pick a template —
meeting summary, class summary, daily conversation — and tap **Generate Now**.

<div class="shot-row">
  <img src="../assets/app/transcribe.jpg" alt="A recording without a transcript, with the Transcribe & Summarize button">
  <img src="../assets/app/summary.jpg" alt="Transcribe and summarize: template, audio language, STT and LLM model">
</div>

The whole flow, including the providers you can choose and where your keys are
kept, is in [AI: transcribe and summarize](../app/ai.md).

## Without the app

- The [Python SDK](../developers/python-sdk.md) controls the Clip over Bluetooth.
- [USB](../guide/usb.md) provides storage access, maintenance and recovery.
- **Buttons only**: everything about the one button and the display is in
  [Buttons and display](../guide/buttons-and-display.md).

## Next steps

- [Recording](../guide/recording.md) — the two modes, bookmarks, storage
- [Wi-Fi](../guide/wifi.md) — manage networks and upload without a phone
- [AI: transcribe and summarize](../app/ai.md)
- [Device management](../app/device.md) — battery, recording mode, firmware updates
- [Firmware upgrade](../guide/firmware-update.md) — the other ways to update
- [AT command protocol](../protocol/index.md) — for your own client
