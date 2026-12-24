# Test history for versions 1.0 through 1.2

> These results apply to historical builds. The direct AP connection in 1.2 was removed. Later releases use station mode only. The app, OAuth flow, endpoint settings, recovery packages and grants below are specific to the versions tested. For later results see the [next validation report](VALIDATION.md) and the [current service guide](../README.md).

Testing began at `ea4e9f2ea9bf83c1746853be7e2f9ff00fb04108`. Times are local to Shanghai unless the original evidence specifies UTC. Device and server checks were separate. Only transfers from physical hardware count as Clip recording uploads.

## Handoff status

- A single authorized USB Recovery application update took the physical Clip from 1.0.0 to **1.1.0**. The active slot digest and `AT+VERSION` matched. The bootloader, network core, pairings and storage were unchanged. Previous recordings stayed on the card without being uploaded.
- The iOS Simulator build of `mobile/app` was installed over the existing app in the Clip Test simulator. The bundle ID was `cc.seeed.voice` and the version was 1.0.1 (1). A debug-only loopback TLS bridge used the Mac’s Bluetooth adapter to reach a physical Clip. The iPhone’s own radio, signed installation and background behavior were untested.
- The physical Clip retained two access points and its original grant. It uploaded over DTLS 1.2 to the public IPv4 address of `claude_host` on **UDP 443**. The main app used **TCP 443** at the same address for HTTPS, OIDC and management. The temporary local AP receiver port was private.
- **Both button-initiated recordings reached durable storage. All six files matched.** With permission, automatic upload was temporarily enabled at 11:41:23. The main app exited at 11:41:36 and released BLE before the second recording. Cloud receipts arrived at 11:43:32–33. At 11:45 the app verified the results and disabled automatic upload. After safe ejection and exit from USB maintenance at 12:40, the device was IDLE on external power with 100% charge. Three queue entries remained, including one earlier manual job that had never been submitted. The grant was valid until 2026-12-29 00:30:32.
- **From 13:55 to 13:59 the physical Clip updated over BLE from 1.1.0 to 1.2.0 production.** The simulator app verified the new version after reboot. An independent read of active slot 0 confirmed the digest and no pending installation. Network order, grant ID and all three job receipts matched the pre-upgrade state. This version allowed either direct phone transfer over AP or direct cloud upload over STA. Automatic upload was off after switching modes.

[Two recordings and three-way verification](evidence/hardware.txt) · [Device, USB, simulator and HTTPS evidence](evidence/clip.txt) · [Reconnection, login and legacy paths](evidence/physical.txt) · [Host and service tests](evidence/host.txt) · [Image checks](evidence/firmware.json) · [SHA-256 manifest](SHA256SUMS) · [Client builds and tests](evidence/clients.txt) · [Public network benchmark](public/BENCHMARK.md) · [Earlier baseline](BENCHMARK.md)

## Resume the original test setup

1. Leave Clip running normally. Double-click [open_clip_simulator.command](../../mobile/app/tool/open_clip_simulator.command) to open the installed app. The launcher reuses the bridge or refreshes the temporary certificate. It allows only controls, settings that require on-screen confirmation and previews of signed packages. Leave the device in normal mode and keep the existing cloud ports.
2. On the historical login page, select **Reuse system login (test)**. If the system session has expired, first verify the test address `https://<CLIP_SERVER_IPV4>`, then sign in with the locally protected, isolated account. Keep passwords out of chat, screenshots, logs and the command line. Regular and isolated test accounts use separate local data directories.
3. Open Wi-Fi transfer in device details. Sign in again with the same test account only if the login has expired. One old manual task remained. **Do not start a bulk upload.** AP debugging required 1.2.0 and explicit enablement of the simulator network switch. See the [app testing guide](../../mobile/app/tool/README.md) for the bridge.

## Physical Clip with the main app in Simulator

| Check | Result | Observations and limitations |
|---|---|---|
| Legacy device identification, connection, power and recovery materials | Passed | Before the update, `AT+VERSION` returned 1.0.0. The BLE MTU was 513 and SMP was available. Status was IDLE at 100% charge. Recovery VID:PID was 2886:8069. The digest of active slot 0 matched the original recovery image. |
| Initial USB update and restart | Passed | On 2026-12-21 at 23:59, application image 0 reached 100%. Verification took 69.0 s and a restart acknowledgment arrived. After BLE reconnection, slot 0 reported 1.1.0 with `pending=false`. The pairing survived. |
| BLE update from 1.1.0 to 1.2.0 | Passed on the Mac bridge and physical Clip | The user authorized only the specified signed BIN. The main app displayed 99%, rechecked after restart, reached 100% and reported success. After a brief scan miss it reconnected automatically with MTU 513 and SMP visible. The version, active slot 0 digest and settings were checked. |
| First BLE update from 1.0 and two consecutive BLE updates | Unverified | The initial 1.0.0 update used USB Recovery. Only one BLE write was performed on hardware. Native mcumgr_flutter on an iPhone was untested. |
| Simulator connection and rediscovery | Passed | The existing app established GATT through the Mac with the physical Clip, reading 1.1.0 before and 1.2.0 after the update, with MTU 513. |
| BIN and ZIP selection in the app | Passed | The update page previewed both 1.1.1 package types with installation disabled. A 1.1.2 production package was also used in SDK, app widget and bridge validation tests without flashing. |
| Simulator system login and automatic BLE reconnection | Passed | Checked first at 10:43 and again after an in-place install at 11:10. After isolated Keycloak login and a Keychain read, the app reconnected to Clip at 100% charge. The upload page showed a confirmed server, no receipts, 1/5 access points, zero pending jobs and automatic upload off. Login succeeded after one cancellation. Host tests separately covered account changes and expiry. |
| In-place installation and compatibility | Passed within scope | After `simctl install`, 376 bundled files matched the build output byte for byte. Three account databases and three device databases were nonempty. Their relative paths, sizes and modification times were unchanged. User databases stayed closed. A simulated Keychain covered four legacy token types, retention on failed migration, invalidation after logout and isolated test storage. Read-only preview had passed on early 1.1.0 hardware. Later flashing and local reception are listed separately. |
| Double-click launcher | Passed within scope | `--check` verified the installed app, preview files, temporary settings and TLS on this simulator. Xcode 27 Device Hub hosted Clip Test. Mocked Device Hub and older Simulator commands with real loopback TLS covered first launch, reuse, bad tokens, rebuilding after expiry, rejection of corrupt settings and preservation of unrelated processes. A Finder double-click was still untested. |
| Account and existing local data | Unverified | The installation, data directory, routes, account and databases stayed in place. Testing used an isolated account and did not read personal recordings, so the original user’s full history and playback remained unverified. |
| Network scan, save, association and DHCP | Passed after one DHCP failure | Went from 0 to 1 to 2 profiles. The second AP associated on the first try but returned no DHCP address. Retrying with the same credentials joined in 16,535 ms. Direct upload then succeeded. |
| Band and network switching | Partially verified | Five scans missed the first AP. The second advertised 5 GHz, WPA2, channel 161 and −44 dBm. Version 1.1.0 did not report the actual associated channel. Fallback from an unreachable preferred AP succeeded. Switching between two reachable APs was untested. |
| Five and six APs, persistence after reboot and wrong passwords | Unverified on hardware | Boundary and reboot tests ran on the host only. The user’s other credentials stayed unchanged. |
| System OAuth and Keychain | Passed | The existing simulator app used a system authorization session with isolated Keycloak on the same HTTPS origin. Authorization code, S256 PKCE, state, callback path, issuer and Keychain readback all passed. The production identity provider was outside scope. |
| Device ownership and binding | Passed | The user read the code on Clip and confirmed it in the app. An incorrect entry was rejected. After another confirmation, HELLO activated the grant on the server. Device and API agreed on ID, scope, destination, port, permissions and expiry. No grant awaited activation. |
| Physical Wi-Fi, DTLS and grant | Passed | The device received no account credentials. The last join took 13,532 ms and the handshake took 117 ms. A server observation at 00:32:47 recorded lengths of five incoming DTLS datagrams. The last verification was at 00:33:27. These separate observations were kept out of a combined latency calculation. |
| Button recording, phone absent, automatic upload and app verification | Passed | `sample-A` was 26,560 B and `sample-B` was 8,942 B. Both had bookmarks. The size and SHA-256 of each `session.json`, `0001.opus` and `marks.bin` matched across read-only SD, HTTPS and the cloud host’s stored files. The originals remained intact. |
| Manual upload and real resume | Unverified on hardware | The third recording lacked upload approval. No interruption was induced on the physical device. |
| 1.2.0 physical AP, switching and phone reception | Partially verified | The app switched to AP mode. The first attempt to enable the hotspot failed to display a code prompt because the page context became invalid after an asynchronous BLE wait. A regression test with a 120 ms delay passed after the fix. |
| Network or power loss, button preemption, low battery, target changes, expiry and revocation | Unverified | No destructive operation was run on this device. The user’s active binding stayed in place. Host coverage is listed separately. |
| BLE data and plaintext fallback | Passed within the observed scope | The physical 1.1.0 Clip service exposed only 002/003. Bridge logs showed control commands only, with no subscriptions to 004/005. The signed image had no old transfer symbols. The device rejected AT+UDP? and parameterless AT+DOWNLOAD. STA queries omitted credentials and USB maintenance was off. The actual server saw the DTLS handshake. No full over-the-air trace covered a physical recording. |
| Live audio | Passed | Capability `live=false`. Live transfer was disabled. There were no live latency, loss or waveform measurements. |
| Control latency and resources | Partially verified | The first six read-only commands took 62, 59, 59, 61, 60 and 59 ms. The second set took 63, 57, 59, 62, 60 and 57 ms. At 09:31 the times were 59, 60, 58, 61, 60 and 57 ms. All five idle BLE reconnects starting at 10:56 succeeded. Across 35 replies, median latency was 60 ms, range 51–68 ms and P95 63 ms. The device reported a 4,344 B Mbed TLS allocator peak and 3,508 / 7,168 B of upload thread stack free. Latency and memory peaks during a long transfer on hardware were unmeasured. |

## Service, host and automated tests

| Check | Result | Evidence and limitations |
|---|---|---|
| Cloud deployment | Passed | The isolated Compose project `clip-dtls-test` exposed only the two service endpoints above on eth0. Both containers ran. Maintenance restarted only the receiver, keeping Keycloak online. Read-only checks covered the service, ports, CA, exact OIDC endpoints and rejection of anonymous API calls. |
| Linux amd64 service | Passed | A local rebuild with the deployment parameters matched the deployed SHA-256. The release tag was `fdc73c7e83c471c3` and the previous `c23c1ccbd73003d1` was retained for rollback. The Docker image ID was `sha256:b2a27439190a7055203abfae96bc9946e88ac713d1e5d7f15d57fa9a836e3b25`. The Keycloak 26.8.4 image was pinned by digest. |
| Go and C client | Passed | Go 1.26.6 ran `go mod verify`, `go vet` and `go test -race`. With C client and queue paths configured, all 21 tests and FuzzParse seeds ran without skips. Mbed TLS interoperated with Pion. The host prototype allocator peaked at 12,991 B. |
| Main app upgrades with simulated native responses | Passed within scope | A real signed ZIP, update page, SDK and mcumgr_flutter protobuf requests verified both images, device selection, `confirmOnly`, `eraseAppSettings=false` and manager disposal. The controller and native responses used test doubles. Cases included successful and unverified versions, events for another device, early termination, native errors, timeout and late completion. The success page required a verified version. |
| Simulated SMP slots | Passed on host | The bridge installed actual signed packages into simulated slots in order from 1.0.0 through 1.1.0, 1.1.1 and 1.1.2 to 1.2.0. A separate request and cancellation on hardware left the slots unchanged with no SMP write. |
| Transport faults | Passed | Loopback cases covered loss, reordering, duplicates, selective retransmission, sparse resume points, corrupted files, metadata and bookmarks, receiver reopening and interruption between rename and receipt. Losing the final block and first FINISH receipt caused one block to be resent and FINISH to run twice, producing one receipt. |
| Datagram observations | Passed | A host loopback test counted record headers on a real UDP socket. It sent 188 protected application records and received 24. The maximum UDP payload was 1,189 B with zero anomalies. An incorrect PSK produced zero application records. This was a host trace. |
| Device configuration and upgrade permissions | Passed | ASan/UBSan host tests covered 0/1/5/6 profiles, same-name updates, migration, special characters, priority, interrupted segmented writes, connection changes, expiry, PINs, error backoff and a single restart. Additional tests covered PSA sealed storage, reboot, corruption and mandatory HUK mode. |
| Firmware queue over the public network | Passed | After the Mac woke up, the real 1.1.2 C code ran against simulated Zephyr, radio, SD, clock and battery interfaces. Synthetic sessions covered offline and manual queues, new recordings after enabling automatic upload, card changes, mount failure, preemption, low battery and restarting an interrupted process. The transfer added 677,760 B of 1,049,600 B without a phone. Retrying a failed local receipt write avoided double-counting and preserved originals. All eight files across two sessions in the actual REC layout were verified. |
| 1.1.0 compatibility | Passed on host | A separate snapshot was restored to 1.1.0 and 1,099 inputs verified. The same queue test ran against the public receiver. It checked hashes for eight files in two sessions, pause and resume, manual and automatic modes, retries, original retention and revocation. No hardware was involved. A compiler warning for an unused local with memory debugging disabled was fixed in 1.1.2. |
| Independent synthetic session and service restart | Passed | The host C client sent two 524,800 B raw Opus files and bookmarks over public DTLS with a 299,008 B resume point. Evidence records the per-file receipt hashes. A cloud loopback upload to the new service was interrupted, the isolated receiver container restarted and the upload resumed at 299,008 B. Receipt verification passed and the test identity was revoked. |
| Main app receipt over the public network | Passed | A Flutter host widget test used the real management client, controller, page, SDK, test Keycloak and public service. Only browser interaction, BLE, Keychain and SD were simulated. With a 20 B write limit the credential took 22 chunks. After simulated departure and interruption, the resumed transfer added 740,480 B. Per-chunk digests, bookmarks, a single receipt and removal from the page after offline revocation passed. |
| Authorization limits | Passed | Service and controller tests covered wrong destinations, permission mismatches, rotation, account changes, expiry, rejection of stale sessions, revocation and scope isolation. Public tests used an independent random identity and left Clip’s grant intact. |
| Flutter | Passed | Flutter 3.44.9 ran 102 SDK tests and 49 app tests including signed packages. Both projects passed `pub get`, `analyze` and `test`. The upload-specific build ran another 13 compatibility and update page cases, including zero requests to the factory catalog. Some overlap the default suite. Explicit host network tests were counted separately. |
| Xcode | Passed | Xcode 27.0 27A266a built the existing Runner for the arm64 simulator and via `flutter build ios --no-codesign`. Both targeted iOS 15.6 or later. The arm64 simulator needed `ffmpeg_kit_flutter_new` 4.7.2 in place of 4.1.0 and a separate simulator build of the bundled libopus. The device build kept the native Opus framework. The simulator log reported a missing optional `NSBonjourServices` key. The local TLS bridge and device reads passed. Some plugins still relied on CocoaPods and Flutter flagged a future SwiftPM migration. |
| Cross-platform regression | Passed on hosts | Swift and Kotlin/JVM each passed 37 tests. Android coverage was limited to JVM control protocol tests and excluded packaging and hardware. The Python SDK passed 204 tests, the offline subset of older firmware tests passed 70, and the simulator bridge, platform configuration and launcher passed 52, including separation of legacy and new login callbacks on Android and iOS. |
| Deployment and report tools | Passed | The 28 Python tests covered grant matching, first test receipts, deduplicated throughput, retest selection, port conflicts, error mapping, issuer mismatch, invalid benchmark inputs, pagination across 101 segments, out-of-bounds filenames and read-only digest checks. The VitePress 1.6.4 site built successfully. |
| AP and STA exclusivity | Passed on host | A failed write preserved the original mode. A new process reloaded AP mode. New recordings stayed out of the cloud queue. STA scans, backfill and re-enabling automatic upload were blocked. Returning to STA preserved two jobs, credentials and priorities with automatic upload off. |
| Encrypted recording download over AP | Passed on host | Host-compiled firmware C code used Mbed TLS with Pion. A synthetic 1,049,600 B recording used two segments. Resume delivered 972,320 B with 0 B of duplicate audio. Switching accounts delivered the full recording. Unselected directories were absent. Tests covered disconnection, changed metadata and datagram interference. The feature was later removed, and the historical AP attachments are outside this distribution. |
### Failures and retests

- **Fixed after a failure.** At 10:53 a short-lived login expired and an inaccessible queue appeared empty. Automatic upload could also appear disabled incorrectly. The fix reads the switch from the device and hides the queue and receipts without permission. The original bound user can disable automatic upload on the same recorder with a new device code. Enabling uploads, backfilling and reading the queue still require server authorization. Controller regression tests cover the case.
- **Resolved.** During simulator login debugging, a tool preview exposed an isolated test password. In a separate case a focus change sent part of a test password to the visible username field. Both credentials were replaced, other sessions ended and isolated import copies updated. The last incident occurred at 10:55. The code flow and app login passed with the new passwords. No password was committed or included in the report. Only isolated test accounts were affected. The original account and Wi-Fi credentials were unchanged. Old access tokens had at most 600 seconds left and have expired.

- **Passed on retest.** The initial public UDP connection timed out despite TCP connectivity. After enabling UDP 443, the public synthetic transfer, device handshake and authentication passed.
- **Fixed after a failure.** Three of the first 70 host runs failed. With orderly DTLS association closure and cleanup, 35 consecutive reconnects, candidate runs and retests passed. The failed rows were retained with no bytes credited.
- **Fixed after a failure.** The first page integration test could read the receipt but could not find the title before scrolling because the list built items lazily. The revised test scrolls to the entry, checks the title, session ID and size, then verifies removal after revocation.
- **Passed on retest.** The update page overflowed by 86 pixels in a 390-pixel window. A scrollable progress and result view replaced the fixed countdown. The retest at 340 pixels passed. A connection change cancels confirmation, rejected codes can be retried and selecting an invalid package clears the previous selection.
- **Fixed after a failure.** The iOS plugin reads parameters, bootloader and slot status before upload. The previous UI reported 100% for those stages. A regression test reproduced the error and verified that all three now show 0%. Combined progress for two images handles duplicate, decreasing and out-of-range reports. A 20-minute timeout covers both the native request and status stream.
- **Timing limitation in older firmware.** A standalone connectivity test in 1.1.0 could reuse the last file’s time and byte count. Confirm storage using the service receipt and persisted state. The restored 1.1.0 test reproduced this. The 1.1.2 counter reset test passed.
- **Fixed and deployed.** The old receiver could issue a session receipt after an extra segment, truncation or modification between file and session acknowledgment. The new FINISH check requires the exact segment set, rereads each file, recalculates length and SHA-256, then rechecks authorization, connection and expiry before writing the receipt. Six file anomalies and three mid-transfer permission changes produced no new receipt. Keycloak, the database and device bindings stayed in place.
- **Unverified.** Two successive BLE updates starting from 1.0, a full hardware performance comparison and access to existing private data still required separate verification. The user’s private audio was left unread.

## Images, capacity and delivered files

The build used NCS v3.3.0, Zephyr SDK 0.17.0, west 1.5.0, `clip/nrf5340/cpuapp` and sysbuild. Each of the five MCUboot patches passed a reverse-apply check. The static RAM limit was 450,560 B. The serial number backup page starts at 0xFE000. Image sizes include headers and signatures and were checked against the 950,272 B limit. ZIP files include multiple images, so their compressed size cannot determine application size.

| Build | Signed application (B) | Flash remaining (B) | Static RAM (B) | RAM remaining (B) | Result |
|---|---:|---:|---:|---:|---|
| 1.0.0 production source baseline | 923,764 | 26,508 | 447,920 | 2,640 | Comparison only. No rollback. |
| Minimal DTLS prototype | 809,356 | 140,916 | 439,184 | 11,376 | Build and host verification only |
| 1.1.0 production | 820,828 | 129,444 | 439,760 | 10,800 | First USB update |
| 1.1.0 debug | 824,124 | 126,148 | 440,008 | 10,552 | Signature verified |
| 1.1.1 production | 820,828 | 129,444 | 439,760 | 10,800 | Signature verified |
| 1.1.2 production | 821,348 | 128,924 | 439,792 | 10,768 | Signature verified |
| 1.1.2 debug | 824,644 | 125,628 | 440,040 | 10,520 | Signature verified |
| 1.2.0 AP driver prototype | 938,348 | 11,924 | 441,952 | 8,608 | Link only |
| 1.2.0 production | 945,268 | 5,004 | 442,632 | 7,928 | Hardware BLE update and active slot verification passed |
| 1.2.0 debug | 948,580 | 1,692 | 442,880 | 7,680 | Signature verified |

These paths are relative to the ignored local `build-work/` directory. The delivered binaries correspond to the report manifest. Back them up separately before cleaning the build directory. Signature salts and ZIP timestamps can change hashes on a rebuild. MCUboot’s active slot digest covers a different range from the SHA-256 of the entire signed file.

- The OTA files use `ota/clip-<version>-<profile>-signed.bin` and `-ota.zip`. The 1.1.0 BIN used for the first USB installation had SHA-256 `33d3a88c47cead41e43ed553fb57dea16ad383b240b14c3c7c7e796be82da8c8` and active slot digest `c052fd241ea30db185d2a1ae326426882ed774497f28263b71c20e0ea9ff3960`.
- `recovery/clip-1.0.0-production-signed.bin` is the [original recovery package](https://github.com/Seeed-Studio/reSpeaker_Clip/releases/tag/v1.0.0) matching the factory active image. It is 923,804 B with SHA-256 `dfdbfc6153833f019a80e5330ab976a1974091e3f02a2697e424717cb80013a8`. Keep this original even if you rebuild the baseline.
- `recovery/source-1.1.2.patch` restores 1.1.2 from 1.2.0. Then `recovery/source-1.1.0.patch` restores 1.1.0. Apply these in order in an independent copy only, checking the input manifest at each step. Version 1.1.1 changed only `applications/clip/VERSION` relative to 1.1.0.
- The installed 1.2.0 production BIN had SHA-256 `7434a923be95d47abebbff3f66e59200031a61a43e19bc62af5ff530be4c40dc` and MCUboot digest `76308d1d0660b0db43dea459467c10f16e418bf0804b41bd0a595b72b3517fba`. Development signing is unsuitable as a commercial trust root.
- `delivery/cc.seeed.voice-1.0.1-ios-simulator.zip` contains the main app for an Apple Silicon simulator. `delivery/cc.seeed.voice-1.0.1-unsigned-device.zip` is the unsigned arm64 device build. The Mac process creates the bridge configuration at runtime. The app package excludes it.
- `Clip-1.2.0-delivery.zip` contains the incremental patch against the original baseline, the binaries above, the receiver and validation records. Start with `START-HERE.md` inside the package. Use a separate clean checkout when applying patches. This repository already contains the changes. The archive digest is in the adjacent `Clip-1.2.0-delivery.zip.sha256`.
- `delivery/clip-tone-10s.wav` is a 10-second, 16 kHz mono PCM test signal without speech. For comparison, play it at a fixed level and distance in a quiet environment. Digest verification compares the original Opus captured by Clip with the file stored by the server. The speaker’s WAV is only the playback source.
- `delivery/clipd-linux-amd64` matched the program in the release directory. See the [service guide](../README.md) for deployment and certificate information.

Verify the historical delivery at the repository root on the original machine. A source checkout alone lacks the delivered binaries. The checksum manifest in this checkout uses the current server directory. The remaining examples below use historical paths.

```bash
shasum -a 256 -c server/reports/SHA256SUMS
(cd build-work/ota && shasum -a 256 -c SHA256SUMS)
```

## Performance and contributing factors

### Physical Clip 1.1.0 to the cloud

Both recordings arrived intact (2/2), with 35,502 B in total verified by length and SHA-256. They used one connection in sequence. Firmware retained details only for the final transfer. The last 8,942 B took 98 ms from the first audio packet until durable audio storage, for **0.730 Mbps** of goodput. The interval from the previous completion to this one was 317 ms, or **0.226 Mbps**. These times exclude joining the network and the shared handshake. The first recording's details had been overwritten, so the total rate from trigger to acknowledgment could not be calculated on one monotonic clock. These results cannot establish optimal settings for a physical Clip.

- The shared network join took 58,757 ms, including failover from the unavailable preferred network. The handshake took 48 ms. For the final recording the first packet took 156 ms and the final acknowledgment took 85 ms. RTT was 8.942 ms. Eight audio datagrams used a 1,120 B payload and a window limit of 16, with 0 retransmissions. Server persistence took 14,759 µs.
- For the final recording, SD reads totaled 46 ms, SHA-256 took 6 ms and sending took 54 ms. The device reported `crypto_peak=4344` B and `stack_free=3508` B. Send time includes waits in lower layers. Two short button recordings cannot isolate encryption time or demonstrate sustained throughput.

### Independent host tests with synthetic audio

Goodput counts new audio bytes saved successfully to disk, using `8 × bytes ÷ seconds ÷ 1,000,000`. Each round uses the same 1,049,600 B synthetic sample and one monotonic client clock. The steady interval starts with the first audio DATA packet and ends at the durable audio acknowledgment. The overall interval runs from connection initiation through the FINISH acknowledgment and includes metadata and bookmarks. Server commit time is reported separately and overlaps the end-to-end interval. See the [current public network report](public/BENCHMARK.md), [current CSV](public/rounds.csv), [earlier comparison](BENCHMARK.md) and [earlier CSV](rounds.csv) for definitions, windows, pacing, individual timings, retransmissions and RSS.

| Test path | Successes | Best candidate median (Mbps) | Retest median and range with the same settings (Mbps) | Overall retest (Mbps) |
|---|---:|---:|---:|---:|
| Earlier Mac to its own local address | Candidates 35/35, retest 5/5 | 51.447 | 51.476, 49.959–54.176 | 34.884 |
| Cloud host to itself | Candidates 35/35, retest 5/5 | 59.834 | 58.756, 51.567–60.686 | 47.091 |
| Mac to cloud over the public network before the update | Candidates 35/35, retest 5/5 | 5.144 | 5.659, 5.339–6.344 | 4.541 |
| Current Mac to cloud over the public network | Candidates 35/35, retest 5/5 | 6.356 | **6.572**, 6.080–6.593 | **5.188** |

**Receiver `fdc73c7e83c471c3`** added verification of the full file set and SHA-256 before the first FINISH. Seven configurations ran for 5 rounds each, followed by 5 retests of the best configuration. All 40/40 passed. The best settings were 1,120 B, a window limit of 32 and no extra delay. Retest medians were 1,277.70 ms for steady transfer, 1,618.57 ms overall, 88.604 ms for the handshake, 222.963 ms to the first packet, 154.615 ms for the tail, 31.85 ms smoothed RTT, 0.340 ms for source reads, 8.548 ms for hashing, 88.310 ms for DTLS writes and 1,224.179 ms waiting. The 21.127 ms server commit includes file verification during FINISH and excludes the final receipt transaction. Retransmissions were 0% and peak client RSS was 2,992 KiB. Different RTTs between these and earlier public network measurements prevent attributing the entire throughput change to software.

**The earlier comparison** included 190 rounds, 187 successful, with failures before fixes retained. On all three paths the qualifying candidate with the highest median used 1,120 B, a window limit of 32 and no additional pacing delay. Public network retest medians were 93.150 ms for the handshake, 234.122 ms to the first packet, 173.620 ms for the final acknowledgment, 35.35 ms smoothed RTT, 0.329 ms for source reads, 7.660 ms for hashing, 93.269 ms for DTLS writes, 1,421.488 ms waiting and 18.031 ms for server commit. First packet and acknowledgment times overlap the steady interval. Sender RSS peaked at 2,992 KiB and retransmissions were 0%.

- The paths differ substantially. Neither of the first two tests crossed a real LAN. The public network tests used the Mac's existing route and do not characterize the Clip radio, 5 GHz operation or SD read speed. The local application server stayed offline after the switch to the cloud.
- Most time on the public path went to waiting for ACKs. Each packet carries 1,120 B plus a 32 B application header, 37 B of DTLS overhead and 28 B for IPv4/UDP, for a total of 1,217 B. The physical Clip still uses 1,120 B, a limit of 16 and 200 µs pacing. The window starts at up to 8 and shrinks on gaps, queue backpressure or timeout. One connection can serve multiple files and sessions. Validate stability on a real device with limited memory before considering a limit of 32.
- Physical SD bandwidth, encryption alone, pipelining gains, peak usage during a complete handshake and upload, BLE latency during transfer, path MTU discovery, a matched comparison with the original protocol and five physical LAN and WAN trials remained unverified. The Clip retained its installed firmware and the old plaintext protocol stayed disabled. In 1.1.2, `AT+UP=M` reports the actual associated channel, signal, SD reads, waits and backpressure. DTLS write time includes encryption and socket sends.

## Security boundaries

Start a normal BLE update from the running application. Only USB serial recovery requires Recovery mode. Preserve the partition layout, SN page and boot chain. MCUboot uses overwrite mode, so automatic rollback is unavailable. Set `eraseAppSettings: false` to retain settings. Recording and upload are blocked during OTA. Rediscover services and check the version after the update. See [BLE OTA](../../docs/protocol/ble-ota.md) and [building MCUboot](https://docs.mcuboot.com/readme-zephyr.html).

- **Nearby wireless access.** Version 1.1 requires an encrypted connection and a displayed passkey for new pairings. Existing 1.0 bonds with a 16-byte key can reconnect with encryption. Configuration changes require a `Confirm code`. Three consecutive failures trigger a 1-minute cooldown. Firmware writes also require a `BLE Update` code valid only on the current connection. Three errors trigger a 5-minute cooldown. The first write must begin within 60 seconds. The idle limit during writes is 90 seconds and the total window is 20 minutes. Disconnection, stopping or rebooting revokes approval. The device checks at the SMP command entry point and when writing fragments. Version 1.0 had no such on-screen approval.
- **Production signing.** Public source code contains the board's development signing key. A signature made with it cannot establish the publisher's identity. Check the trusted digest offline and retain on-screen approval. Restricting the boot chain to a dedicated release key requires a trusted boot public key and a device migration plan. This work left the bootloader unchanged. See [MCUboot signing and keys](https://docs.mcuboot.com/signed_images.html).
- **Accounts and devices.** System browser sessions and authorization codes followed [RFC 8252](https://www.rfc-editor.org/rfc/rfc8252.html) and [RFC 9700](https://www.rfc-editor.org/rfc/rfc9700.html). iOS stored tokens in Keychain. Devices received only a destination-specific PSK and scope. The user token and account password stayed off the device. Grants required activation within an hour and lasted seven days. Expiration paused uploads for user renewal, with no indefinite unattended renewal. The service enforced expiration in UTC. A power loss required the device to obtain authenticated time again. The app could use HTTPS to distinguish expiration from revocation when a rejected handshake appeared as an authentication failure.
- **Storage.** This device reported `software`. PSA AES-CCM and a separate software key protected the internal LittleFS configuration. This arrangement offers no resistance to extraction after disassembly. The test programmed no one-time hardware key. The server encrypted device credentials with an external master key and kept recordings in their original form. A production service also needs controlled storage, backups, access audits and retention policies.
- **Test isolation.** The test used a dedicated Keycloak instance, test root certificate and fixed IPv4 address. The service leaf certificate expired at 2027-01-20 20:57:26 Shanghai time. The test root was installed only on the dedicated simulator. Production needs a recognized issuer, client registration, certificate rotation and independent key custody.
- **Datagram reliability.** The test negotiated DTLS 1.2 with a distinct random PSK per device and full-tag AES-128-CCM. See [datagram semantics in RFC 9147](https://www.rfc-editor.org/rfc/rfc9147.html#section-1) and [bulk transfer guidance in RFC 8085](https://www.rfc-editor.org/rfc/rfc8085.html#section-3.1.2). The application handles resume offsets, range ACKs, retransmissions, deduplication and durable acknowledgments. The [protocol](../PROTOCOL.md) defines the fields.

## Reproduction

Run from the repository root at the historical revision. The original Mac environment is in `build-work/env.sh`. On another machine follow the [NCS setup and build guide](../../docs/firmware/build.md), [five patch notes](../../patches/mcuboot/README.md) and [SDK setup instructions](../../sdk/README.md) to reproduce the environment. These steps check the patched toolchain and leave the installed SDK unchanged.

```bash
source build-work/env.sh
export ROOT="$PWD" WORK="$PWD/build-work"
export ZEPHYR_EXTRA_MODULES="$ROOT"
for p in "$ROOT"/patches/mcuboot/0*.patch; do
  git -C "$ZEPHYR_BASE/../bootloader/mcuboot" apply --reverse --check "$p" || exit 1
done
# Use a fresh directory to preserve the previously verified binaries.
OUT=$(mktemp -d "$WORK/rebuild.XXXXXXXX")
(
  cd "$ZEPHYR_BASE/.." || exit 1
  west build -d "$OUT/debug" -b clip/nrf5340/cpuapp "$ROOT/applications/clip"
  west build -d "$OUT/production" -b clip/nrf5340/cpuapp "$ROOT/applications/clip" -- \
    -DSNIPPET_ROOT="$ROOT/applications/clip" -DSNIPPET=production
)
for profile in debug production; do
  python applications/clip/tests/host/check_build.py "$OUT/$profile" 1.2.0 --baseline "$WORK/fw-base"
  python "$ZEPHYR_BASE/../bootloader/mcuboot/scripts/imgtool.py" verify \
    -k boards/seeed/clip/sysbuild/root-rsa-2048_pub.pem \
    "$OUT/$profile/clip/zephyr/zephyr.signed.bin"
done
```

To reconstruct the build inputs for the installed version, copy and verify the files listed in the manifest in a new temporary directory. These commands do not access hardware. The temporary copy contains the board development key from the repository. Keep it separate from dedicated production signing.

```bash
OUT=$(mktemp -d "$WORK/source.XXXXXXXX")
cut -c67- "$WORK/recovery/source-1.2.0.sha256" | tar -cf - -T - | tar -C "$OUT" -xf -
(
  cd "$OUT" || exit 1
  shasum -a 256 -c "$WORK/recovery/source-1.2.0.sha256" >/dev/null &&
    patch -f -p1 < "$WORK/recovery/source-1.1.2.patch" &&
    shasum -a 256 -c "$WORK/recovery/source-1.1.2.sha256" >/dev/null &&
    patch -f -p1 < "$WORK/recovery/source-1.1.0.patch" &&
    shasum -a 256 -c "$WORK/recovery/source-1.1.0.sha256" >/dev/null
)
```

While that snapshot directory is available, use the same 1.1.0 inputs to test the public receiver. Follow the [integration test instructions](../README.md#integration-tests) to build Mbed TLS for the host and the Opus generator, and to configure an isolated test service and account. The following commands send synthetic sessions and revoke the temporary device credentials.

```bash
CLIP_QUEUE_SNAPSHOT="$OUT" CLIP_OPUS_FIXTURE="$WORK/opus-fixture" \
  bash applications/clip/tests/host/queue.sh --wan
```

See the [simulator instructions](../../mobile/app/tool/README.md) for the main app build, simulator installation, launch and bridge permissions. The [server test instructions](../README.md#integration-tests) cover deployment, shutdown, rollback, public network retests, synthetic samples and host tests. The commands below use the local environment. Repeating the network tests creates separate receipts for synthetic samples and uploads no local files.

```bash
export CLIP_TEST_OTA="$WORK/ota/clip-1.2.0-production-ota.zip"
export CLIP_TEST_VERSION=1.2.0
(cd mobile/sdk/flutter && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter test --no-pub --dart-define="CLIP_AUTH_ORIGIN=$CLIP_PUBLIC_ORIGIN" test/clip_account_compatibility_test.dart test/firmware_update_page_test.dart)
(cd mobile/app && flutter build ios --no-codesign --dart-define="CLIP_AUTH_ORIGIN=$CLIP_PUBLIC_ORIGIN")
(cd mobile/sdk/ios && swift test --scratch-path "$WORK/swift-sdk")
# Local JDK 17 and prefetched Maven dependencies for the SDK JVM tests.
JAVA_HOME=/opt/homebrew/opt/openjdk@17 bash mobile/sdk/android/tools/test-jvm.sh
(cd sdk && DYLD_LIBRARY_PATH="$WORK/opus" PYTHONPATH=src python -m pytest -q tests)
(cd applications/clip/tests && CLIP_SKIP_DEVICE_TESTS=1 CLIP_TEST_DESTRUCTIVE=0 \
    python -m pytest -m unit tests/test_reply_pairing.py tests/test_unit.py -q)
CLIP_TEST_RELEASE_DIR="$WORK" python -m pytest -q mobile/app/tool/test_clip_bridge.py mobile/app/tool/test_simulator_launcher.py
bash applications/clip/tests/host/queue.sh --direct
CLIP_OPUS_FIXTURE="$WORK/opus-fixture" bash applications/clip/tests/host/queue.sh --runner
(cd docs && npm ci --no-fund --no-audit --ignore-scripts && npm run build)

bash mobile/app/tool/open_clip_simulator.command --check
bash dtls_server/deploy/publish-test.sh --check
export CLIP_DTLS_SAMPLE="$WORK/dtls-sample" CLIP_OPUS_FIXTURE="$WORK/opus-fixture"
(cd mobile/app && CLIP_TEST_PUBLIC=1 flutter test --no-pub -r expanded tool/verify_upload_flow_test.dart)
```

A running physical Clip can be checked in read-only mode. Disconnect other BLE clients first. The commands below read the version, status and slot digest and verify the same binding over HTTPS without requesting a new grant.

```bash
python dtls_server/tests/check_bound_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" \
  --expect "$WORK/ota/clip-1.2.0-production-signed.bin"
```

With a paired, idle Clip, check the old transfer paths and the existing scan cache at the same time. After reboot, before DTLS has authenticated again, inspect the saved device configuration and HTTPS grant separately. The second check does not verify a fresh handshake. After an upgrade set `EXPECTED` to the corresponding signed application.

```bash
export EXPECTED="$WORK/ota/clip-1.2.0-production-signed.bin"
python mobile/app/tool/verify_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" --expect "$EXPECTED" \
  --cached-networks --check-disabled-paths
python dtls_server/tests/check_bound_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" --expect "$EXPECTED" --stored-grant
```

### Verify test recordings without modifying them

Observe the first automatic upload only with permission to record, after the user has enabled automatic uploads and when the current scope is empty on both the Clip and the server. Quit the simulator app and leave Clip running. Run the first command. When `READY` appears, use the physical button to record a non-private test sample. During the wait the script reads only HTTPS receipts. It reconnects over BLE to check status only after a single new receipt arrives. The maximum wait is 480 seconds. For an existing authorized test recording, run only the second command. Supply the 14-digit test session ID for the last completion on this device, which must also be the latest on the server. Neither command starts recording, changes settings or requests a retry.

```bash
python dtls_server/tests/check_bound_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" --expect "$EXPECTED" --wait-first 420
python dtls_server/tests/check_bound_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" --expect "$EXPECTED" \
  --measure-session "${CLIP_TEST_SESSION:?Select the authorized 14-digit session ID}"
```

The `AT+UP?` response must match before and after `AT+UP=M`. Then verify the HTTPS receipt's file set, lengths and digest format. Use `stable_ms` and `elapsed_ms` from the same device clock and count only new audio bytes in this transfer. Exclude duplicate-only runs, handshake-only runs, zero durations, mismatched sessions and data without durable storage. Compare receipt hashes with the original files separately.

Run this check only for an authorized test recording with a durable receipt already visible in the app. Select `REC` on the mounted volume and one unique test session ID. Prefer a read-only copy. This check reads from the server without changing it. It verifies the device and grant match and pages through the HTTPS lengths and hashes for the specified session. Local reads are limited to metadata, bookmarks and files grouped by 100 parts under `REC/YYYYMMDD/HH/MM/SS`, such as `0/0001.opus` and `1/0101.opus`. Private markers stay local. Without arguments the tool does not search for the SD path.

```bash
python dtls_server/tests/check_bound_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" \
  --expect "$WORK/ota/clip-1.2.0-production-signed.bin" \
  --rec-root "${CLIP_REC_ROOT:?Select the REC directory on the test card}" \
  --test-session "${CLIP_TEST_SESSION:?Select the authorized 14-digit session ID}"
```

### USB maintenance and recovery

A normally running device can stay out of Recovery. Only after confirming the need for recovery and obtaining permission, provide stable power, hold the button while connecting the dock with a data cable and verify the serial number, VID:PID and port. Compare the original package, active slot and signature first. If the active slot is damaged or unexpected, stop and review the discrepancy manually using [serial recovery](../../docs/guide/firmware-update.md#usb-serial-recovery). Keep all verification steps enabled.

```bash
# Read-only. Select the target Recovery device from the list first.
python -m serial.tools.list_ports -v
python applications/clip/tests/host/usb_preflight.py --port "${CLIP_RECOVERY_PORT:?Select the verified port}" \
  --expect "$WORK/ota/clip-1.2.0-production-signed.bin"
```

The following **destructive recovery example was never executed in this test**. Use it only with explicit rollback permission after assessing configuration and privacy risks in the earlier release. Version 1.0 restores legacy transfer behavior and lacks the new grants and approvals. Revoke the server grant first, save necessary offline copies, isolate the wireless network and check power and board type. The command overwrites the main application and reboots. It leaves the bootloader and SD card intact.

```bash
python applications/clip/tests/host/usb_preflight.py --port "${CLIP_RECOVERY_PORT:?Select the verified port}" \
  --expect "$WORK/ota/clip-1.2.0-production-signed.bin" \
  --install "$WORK/recovery/clip-1.0.0-production-signed.bin"
python mobile/app/tool/verify_clip.py --name "${CLIP_NAME:?Select the verified test recorder}" \
  --expect "$WORK/recovery/clip-1.0.0-production-signed.bin"
```

### Subsequent hardware acceptance tests

1. After obtaining authorization to flash this release, check the signature, active slot, recovery options, USB maintenance setting (off) and power. Run a BLE update with Clip booted normally. Verify the hardware version, existing pairing, two networks, three tasks and disabled automatic uploads.
2. Select AP in the main app and confirm on the device. A simulator test may temporarily switch the Mac's network only with separate permission. Select only the two authorized samples above. Compare sizes and hashes on the SD card, in the receiving directory and in playback copies. Cloud tasks must remain unchanged. After hotspot shutdown, the mode stays AP. Switching back to STA still requires explicitly enabling automatic uploads.
3. With separate permission, use reproducible new samples to test manual retries, network loss, preemption on the physical device, power loss and revocation. Avoid the retry-all action and leave existing manually queued items out of these tests.
4. Record the trigger time, acknowledgment time and `AT+UP=M` for each session. Run at least 5 rounds per candidate at the same location, on the same band and with the same sample and power conditions. Obtain separate permission for each firmware or benchmark image. Finish with revocation, unbinding and account isolation checks. Testing the first BLE update from the old firmware requires a second test device still on 1.0 or a separately authorized rollback.
