---
description: "Memora Clip on iOS and SenseCraft Voice on Android."
---

# Memora Clip on iOS

The existing Flutter app uses the name **Memora Clip** on iOS and the
bundle ID `cc.costore.memora.clip`. Keep the older app installed for its
account and phone recordings. Its data is separate.

1. Tap **+** and connect the Clip. No account sign-in is needed.
2. For a new Clip, complete [Wi-Fi setup](../guide/wifi.md) and tap **Next**.
   Confirm the destination under **Cloud uploads**. The service registers
   the recorder automatically. Tap **Start using Clip** once the Clip and
   service have verified access. Closing the app leaves setup unfinished.
3. **Recordings** shows cloud sessions and their duration, including
   playable previews during capture. Tap Play to stream one session.
   Swipe the player down to stop. Scrolling the list keeps audio playing.
4. Status, recordings, Wi-Fi settings and a verified same-phone renewal
   on the same server need no additional code on 1.4.3 or later. Confirm
   the first destination, a change of destination or an additional phone
   on the Clip. Firmware updates have a separate **BLE Update** code.

Open **Linked phones** to check which phones share the selected recorder.
The list shows link times and marks **This phone**.

Tap the **Clip name** for **Disconnect**, **Unbind** or
**Reset device**. Use **Device settings → Firmware version → Cloud update**
to install the signed application published to your TLS server.

## Optional ChatGPT connection

In **Settings → ChatGPT**, copy the MCP address. In [ChatGPT Plugins](https://chatgpt.com/plugins)
add a custom MCP server with that address and select OAuth. Scan the QR
code in Clip or choose a screenshot from the same iPhone. Only approve
a request you started and check that both screens show the same number.

ChatGPT can list and download recordings uploaded by all recorders linked
to this phone, including ones linked later. You can disconnect under
**Settings → ChatGPT**. Disconnecting keeps recordings and phone links.
The server must have a publicly trusted HTTPS certificate for this feature.

## Android and earlier installations

The following library, account and cloud provider features describe
SenseCraft Voice. They remain separate from the iOS device experience.

<div class="shot-row">
  <img src="../assets/app/add-device.jpg" alt="SenseCraft Voice home screen with the Add Device button">
  <img src="../assets/app/transcribe.jpg" alt="A recording in SenseCraft Voice before transcription">
  <img src="../assets/app/summary.jpg" alt="The Transcribe & Summarize sheet with template, language and model selection">
</div>

The screenshots were taken on Android; iOS looks slightly different, and
labels change between app versions.

## What it does


| Area | Details |
|------|---------|
| **Devices** | Find and pair a Clip, see battery and firmware version, rename it, switch the recording mode, update the firmware, unbind or reset it |
| **Recording** | Start, pause and stop a recording on the Clip from the phone, drop bookmarks — or record with the phone's own microphone |
| **Files** | All recordings in one list, with folders, search, filter and sort, a recycle bin and batch transcription |
| **Cloud uploads** | The Clip sends completed recordings directly to the authorized DTLS service and resumes interrupted jobs |
| **Playback and export** | Waveform player, trimming, export of the recording (Opus, MP3, WAV), the transcript or the summary |
| **AI** | Speech-to-text and summaries with the provider of your choice, prompt templates, speaker labelling |
| **Updates** | Verify a signed package, approve it on the device and check the new version after reboot |

The app is open source and lives in this repository, in
[`mobile/app`](https://github.com/Seeed-Studio/reSpeaker_Clip/tree/main/mobile/app).
Device communication lives in the Flutter SDK, including the control
commands and firmware update transport. The main app handles phone authentication, receipt verification, playback and firmware downloads over TLS. Use the current Wi-Fi guide for firmware-specific behavior.
An older store release may still require the legacy file characteristic.
## Install

Scan the code or open the
[SenseCraft Voice download page](https://sensecraft-voice-download.seeed.cc/)
on your phone.

<img src="../assets/product/app-qr.png" alt="QR code for the SenseCraft Voice download page" width="300">

| | Requirement |
|---|---|
| Android | Android 7.0 or later |
| iOS | iOS 15.6 or later |
| Account | A SenseCraft account — sign in with Apple, Google or GitHub, or with your e-mail address |

The app asks for a few permissions the first time you use them:

- **Bluetooth**, to find and connect the Clip.
- **Nearby devices** on Android for Bluetooth discovery and control.
- **Microphone**, only if you record with the phone.
- **Notifications** (Android), to show a running recording.

## Sign in and set up

1. Open the app and sign in. You can register with your e-mail address inside
   the app.
2. The first time, the app walks you through its **AI CONFIG** page: add a
   speech-to-text service and a language model there, or skip it and do it
   later. Nothing is sent anywhere until you configure a provider and allow it.
3. Tap **Add Device** to connect your Clip — see
   [Connect a device](connect.md).

## Where do the recordings and keys live?

- **Clip recordings** stay on the card until verified. Eligible 1.4 jobs
  release their copies after server verification. The upload queue and server receipts
  belong to the recorder and its current upload scope. Linked phones share access. See
  [recording uploads](recordings.md#after-the-sync).
- **Local recordings** stay in their original app account. A server receipt
  does not create a local file.
- **Transcription and summaries** are computed by the providers you
  configured. Their access keys are saved with your SenseCraft account, not
  only on the phone, so they are available on every device you sign in to.
- **Before any audio or text leaves the phone** for the first time, the app
  asks for your consent to share AI data. You can decline; transcription and
  summaries then stay off.

## In this section

- [Connect a device](connect.md) — pairing, and what to do when the Clip does
  not show up.
- [Recordings and uploads](recordings.md) covers the queue, receipts, local files and export.
- [AI: transcribe and summarize](ai.md) — providers, templates, consent.
- [Device management](device.md) — battery, recording mode, firmware updates,
  unbind and reset.
- [App FAQ](faq.md) — the questions that come up most often.
