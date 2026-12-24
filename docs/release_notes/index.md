---
description: "Release notes of the reSpeaker Clip firmware, one page per version, with the artifacts of each release."
---

# Release Notes

One page per firmware version, newest first. Memora Clip releases use a
separate distribution channel. Upstream reSpeaker Clip images are on the
[GitHub Releases page](https://github.com/Seeed-Studio/reSpeaker_Clip/releases);
see [Firmware Upgrade](../guide/firmware-update.md) for which file to use. How a version is
cut and published is in the [Release Process](../firmware/release.md).

| Version | What it is |
|---------|------------|
| [1.4.11](./v1.4.11.md) | Clip resolves the cloud hostname on Wi-Fi. Your iPhone resolves it over Bluetooth. After a live recording, the app shows what reached the server before you stopped. |
| [1.4.10](./v1.4.10.md) | Set up Clip and turn live upload back on without Wi-Fi. Bluetooth traffic keeps the transfer active while the iPhone is locked. |
| [1.4.9](./v1.4.9.md) | Enhanced noise and reflection suppression during recording, improved peak control and 500 ms live uploads. |
| [1.4.8](./v1.4.8.md) | Play audio during capture, reuse uploaded frames at stop and relay encrypted uploads through an iPhone when Wi-Fi fails. |
| [1.4.7](./v1.4.7.md) | Pause between Wi-Fi retries and let the phone add or test a new network during reconnection. |
| [1.4.6](./v1.4.6.md) | Save open Wi-Fi networks without a password and verify the new profile after edits. |
| [1.4.5](./v1.4.5.md) | Automatically upload completed recordings from before setup and every new recording after stop. |
| [1.4.4](./v1.4.4.md) | Re-pair a saved phone without losing the passkey prompt to the ten-second reconnect timeout. |
| [1.4.3](./v1.4.3.md) | Paired status, recording lists, Wi-Fi configuration and same-phone DTLS renewal without repeated codes. |
| [1.4.2](./v1.4.2.md) | Up to five remembered Bluetooth peers and one active connection. |
| [1.4.0](./v1.4.0.md) | Memora Clip test release with an on-device recording list and local cleanup after verified cloud storage. |
| [1.0.0](./v1.0.0.md) | Feature release: live audio over Wi-Fi, pause from the button, `clip.dfu`; experimental: router mode (`AT+WSTA`) with a list of networks to choose from, phone-less LAN sync (`AT+UDP`); a hardening pass over Wi-Fi, the SD card, charging and the update path. |
| [0.1.5](./v0.1.5.md) | Stability release: reliability, battery experience and Wi-Fi robustness; RTC live listening; the factory serial number and its hardening; on-demand storage cleanup (`AT+GC`). |
| [0.1.4](./v0.1.4.md) | Follow-up for one field bug: after the rapid-click power-off fix, the confirming button release was still occasionally not recognized on the power-off screen. |
| [0.1.3](./v0.1.3.md) | Accumulated fix round since 0.1.0: interaction latency, fuel-gauge accuracy, display integrity, boot robustness, OTA input gating and the power-off flow; per-device identities in the test firmware, a Python API sync and a documentation overhaul. |
| [0.1.0](./v0.1.0.md) | First release built and published by CI. Firmware-side, fixes the close-range Wi-Fi transfer packet loss seen on some phones. |
| [0.0.9](./v0.0.9.md) | Battery display stability, UDP transfer reliability (selective-repeat bitmap NACK, paced retransmit), CI infrastructure, Apache-2.0 license. |
| [0.0.8](./v0.0.8.md) | Battery state-of-charge accuracy: direct fuel-gauge SoC, charge-complete 100 % display, cached storage status, faster boot with many sessions. |
| [0.0.7](./v0.0.7.md) | Bug fixes and reliability: BLE identity rotation for the iOS stale-bond pairing failure, HFXO/LFXO load-capacitor tuning, a settings-loader stack overflow, jumping battery percentage. Product name unified to reSpeaker. |
| [0.0.6](./v0.0.6.md) | Pairing and recovery robustness, battery display accuracy, and the BLE AT protocol specification corrected to match the real JSON responses. |
| [0.0.5](./v0.0.5.md) | Idle power optimization: steady-state idle current from about 1.5 mA to about 170 µA on the production image, and the first debug/production firmware split. |

Versions 0.1.0 to 0.1.4 were published as pre-releases by CI. There are no
separate notes for versions before 0.0.5.
