# Clip cloud upload and firmware update validation

All times are Shanghai local time. Recording regression tests use synthetic audio. The results distinguish host tests, simulator tests and physical device observations.

## December 24, 2026 · First-device initialization

### Service release

- All nine server tests passed on `claude_host` before the deployment.
  The `--service-only` update switched the single server process from
  `server:29c23a6942dfeae7` to `server:e5f17c02666d1096`. Checks before and
  after the switch matched for the SQLite file identity, phone links,
  upload grant count, recording file inventory, deployment configuration
  and signed firmware digest. Automatic certificate renewal stayed enabled.
- A fresh app identity with no linked recorders authenticated over TLS
  at `clip.costore.cc` and downloaded signed firmware 1.4.12. The bytes
  matched the published image. The phone stayed unlinked and a recording
  list request failed as expected. When the client reported 1.4.12 as
  installed, the app offered no repeat update.
- Public MCP discovery and the authorization challenge passed. A separate
  synthetic recorder completed a DTLS handshake and authenticated
  `HELLO` over UDP 443. The test revoked its temporary grant afterward.

### TestFlight release

- App Store Connect reported **Testing** for Memora Clip `1.0.1 (16)`
  in the existing `internal` group. The archive retained the app ID,
  Keychain access and Bluetooth background mode from build 15. All 38
  included dSYMs matched their binaries. Xcode reported missing dSYMs
  for the same nine third-party FFmpeg and Opus frameworks as build 15.
- The release passed 190 app tests, 101 Flutter SDK tests, 56 bridge and
  launcher tests and 85 server integration and tooling tests. The app and
  SDK passed static analysis. The app tests covered leaving initialization
  without saving the recorder and tapping **Add Clip** to start setup for
  the selected device.

### Local and simulated checks

- A new test identity signed a challenge against an isolated TLS server with no
  enrolled recorders. The app downloaded the entire 844,220-byte signed
  1.4.12 application and verified the image against the local release.
  Its SHA-256 was `caef67371044305ee2c3e0fa8f7526166cc052e24e19bb9851ae2c61d5e0e8d7`.
  The download created no links. Unsigned firmware requests and attempts
  to read recordings without a matching grant failed.
- A simulated SMP radio started with the original signed 1.0.0 recovery
  image. The downloaded application passed direct transfer, slot verification,
  confirmation and simulated reset at both 182-byte and 510-byte payloads.
  The app tests separately exercised its real OTA session with simulated
  platform events. A stale version, a different Bluetooth device and a
  missing recorder ID each blocked enrollment.
- These checks covered software and image compatibility. No physical Clip
  was flashed. A factory unit still needs a real BLE update and boot check.
  See [initialization and verification](../../mobile/app/docs/ota_firmware_update.md#initialize-a-new-clip-before-adding-it).

## December 24, 2026 · Domain name, automatic renewal and cloud updates

### Service and certificates

- While recorder uploads were idle, `claude_host` switched to `server:2c0ed759df223973` with `--service-only`. Docker Compose continued to run one container with one C++ service process. Checks before and after deployment matched for the SQLite file, phone links, upload grants, recording and playback directories and firmware manifest. The same database file stayed in place.
- Both the app's `clip-control/1` and MCP's `http/1.1` verified the same `clip.costore.cc` certificate over TLS 1.3 on TCP 443. Verification failed for clients using the old address and trusting only the previous private CA. Recorders use DTLS on UDP 443 with the existing upload keys.
- Startup logs scheduled the first automatic renewal for **February 22, 2027 at 00:28:00**. The certificate is valid through **March 24, 2027 at 00:27:59**. Checks covered the read-only account file, separate certificate directory and HTTPS access to the issuer's directory. The certificate was early in its lifetime, so the test made no repeat request to the production issuer.
- All 9 CTest suites passed on both the local host and Linux. The 12 renewal tests used a local HTTPS issuer, test CA and real TLS handshakes to verify preservation of existing connections, simultaneous certificate changes for both protocols, recovery after restart or expiration, rate limit delays, certificate and domain checks, write failures and challenge isolation. Another 80 Python regression tests and 8 initial issuance tool tests passed. These suites overlap.

### iOS and firmware

- TestFlight `1.0.1 (13)` showed **Testing** in the existing `internal` group. The distributed build included the default hostname and Bluetooth background mode. Runner and App dSYMs matched. Xcode reported missing debug symbols for 9 third-party FFmpeg and Opus frameworks. All 163 app tests and 100 Flutter SDK tests passed, with clean static analysis for both.
- Cloud test firmware [1.4.11](../../docs/release_notes/v1.4.11.md) was 843,196 bytes. SHA-256 checks covered the published file and manifest. The Mac performed no recorder installation. Phone installation and transfers with a locked physical phone remained to be tested.
- The issuing phone on the original service can renew the 365-day DTLS upload key from **Device settings → Cloud uploads → Server & security**. Verified renewal proof for the same scope preserves the queue and requires no additional confirmation code.
- A simulated Bluetooth live upload lasting 130.34 seconds reused all 534,394 audio bytes after recording stopped. A separate 50,695-frame synthetic recording had 1,084 scattered missing frames. Archival resent only 138,880 bytes in blocks with gaps and reused 4,018,110 bytes. Both cases verified the final audio. Actual network conditions can change verification time and the amount of data sent after recording stops.
- Host checks using app code covered DNS resolution, system trust and the MCP address. The public OAuth discovery document returned 200. An unauthorized MCP request returned 401.

### Private ChatGPT plugin test

Between 02:58 and 03:01 on December 24, a private ChatGPT connection used `https://clip.costore.cc/mcp`. ChatGPT discovered the authorization, token and registration endpoints and selected `recordings.read`. Dynamic client registration returned 201. After the user scanned the QR code and approved access on the phone, the browser callback returned 303 and token exchange returned 200. The server then received an authorized MCP request and returned 200.

ChatGPT recognized three read-only tools, `list_recorders`, `list_recordings` and `download_audio`. A temporary chat called the first two and found the linked recorder. With a page size of one, the first page returned one recording and indicated another page was available. The test left user audio untouched, with no downloads, playback or transcription. Temporary diagnostics were disabled afterward.

## December 24, 2026 · Clip 1.4.10 and iOS 1.0.1 (12)

### Internal TestFlight testing

The upload succeeded at 00:21. At 00:26 App Store Connect showed build 12 as **Testing** in the existing `internal` group, with 2 invitations. The retry used the same signed archive. Xcode reported missing dSYMs for 9 third-party audio frameworks, as in build 11. The main executable and App.framework each matched their dSYM.

### Cloud test firmware

At 00:03 `claude_host` switched to 1.4.10 and retained the previous image. The application image was 834,724 bytes with SHA-256 `b04f119edfee3a5d54ea06d07769329c8b1d38091e2ce897deffb1995be01e24`. The service process, SQLite file, 2 phone links, 20 recordings, 93 file index entries and recording and playback directories matched before and after publication. The service kept running with its data intact.

Two public network tests on the iOS simulator started with 1.4.8 and 1.4.9 respectively. Each fetched the image in 17 chunks over TCP/TLS and verified SHA-256, MCUboot signature and version. Neither prompted for another update at 1.4.10. Both temporary test registrations were released. The partition layouts on both cores, pairing record lengths and persistent settings matched 1.4.8 and 1.4.9. Static RAM usage was 449,552 / 450,560 bytes. Runtime stack measurements still require hardware. The physical recorder received no installation and `hardware_verified=false` remained in effect.

### Bluetooth upload and screen lock

| Condition | Result |
| --- | --- |
| First activation without Wi-Fi settings | An isolated service, real DTLS, the app's Dart relay and a simulated Bluetooth connection activated the device automatically. After disabling the feature, the recorder's confirmation code enabled it again. Clip made no Wi-Fi connection attempt. |
| Second phone | The request failed without a confirmation code. The temporary channel verified the link only. Existing queued jobs remained intact. The service confirmed two linked phones and preserved the original credentials. |
| Locked screen and background execution | Flutter lifecycle tests covered locking, unlocking, interruption during authorization reads, connection replacement and disabling fallback. Locking the screen suspended UI polling. Existing connections needed no new Keychain read. The channel stayed active while receiving replies for 240 seconds on a simulated clock. |
| Recording started after screen lock | After 180 simulated idle seconds the recorder requested one new channel. It sent 6,517 frames at recording speed in 260 half-second batches and a final 17 frames. ACKs arrived at 30, 60, 90 and 120 seconds. The preview lasted 130.34 seconds. After recording stopped, 534,394 bytes were reused and 0 audio bytes were retransmitted. The archive and preview PCM matched after the receipt. The library showed one item. |
| Interruption and recovery | Tests passed for Wi-Fi preference, recording preemption, Wi-Fi edits during transfer, phone departure, reconnection, reuse of acknowledged data, cloud receipts and local cleanup. |

Build 12 passed 146 regular Flutter tests and 157 with signed update packages. Another 100 Flutter SDK tests passed. Static analysis found no issues. UI tests tapped the iOS switch itself and covered no saved networks, background status requests, switching connections, network probes and periodic refresh while a confirmation dialog was open. The add-device flow could open the cloud update page for earlier firmware.

Both randomized runs of the 88 Bluetooth relay, upload control and device UI tests passed with seeds `141012` and `1248`. The main executable, compiled Flutter artifacts and signed resources in the Xcode Organizer distribution archive matched the locally verified archive. Phone identity, Keychain group, upload destination and trust roots matched build 11. All 27 privacy declarations and background modes remained unchanged, with `bluetooth-central` enabled.

**Pending hardware checks.** Record a non-private sample using Bluetooth fallback on this build. Lock the screen for over two minutes, then check duration and playback on another authorized client. Verify a single archive after stopping. Leave the locked phone idle for one minute and record again to check automatic recovery. A simulated link cannot verify background scheduling on a particular iPhone.

### MCP previews and QR authorization

On the local host, 7 C++ tests, 21 cross-process protocol tests and 1 integration test with Python MCP SDK 1.30.0 and the Flutter client passed. Cross-process tests used real TLS and DTLS with an isolated database and synthetic audio. QR tests used a test phone identity. After authorization a second recorder joined. Pagination distinguished recordings that started in the same second on different devices. Unlinking invalidated the previous recording IDs.

Firmware sent 25 frames every 500 ms. MCP read a complete 16,044-byte WAV after the first batch. After the second, the same recording grew to 1 second and an incremental read returned 16,000 bytes. The same checks passed for the protocol's 50-frame, one-second batches. Earlier snapshots stayed readable in both cases. Revoking live permission prevented further preview downloads.

When the plugin was created manually, ChatGPT assigned a callback URL specific to the plugin. Local regression tests covered rejection before registration, exact matching, QR approval and denial, and rejection of an authorization code presented with a different valid callback. During public discovery checks, unauthenticated queries still returned 401.

At 00:45 the Linux build passed 8 CTest suites. After confirming uploads were idle, `--service-only` switched to `server:98ecf3c2c9790f36`. The service kept one process. SQLite file identity, 2 phone links, 21 recordings, 95 file index entries, upload grants, 95 files in the recording directory, 21 files in the playback directory and the 1.4.10 firmware directory matched before and after deployment. Public TLS, ALPN, MCP discovery and anonymous request rejection passed. Chrome showed the QR authorization option on the actual plugin consent page.

## December 23, 2026 · iOS 1.0.1 (11)

TestFlight received the upload at 23:19. At 23:29 the existing `internal` group showed **Testing**, with 2 invitations. This build corrected the description of live uploads in 1.4.9 enhanced mode. All 128 regular tests and 139 tests with signed packages passed. Phone identity, Keychain, service address, trust roots and permissions in the archive matched build 10. Xcode reported missing dSYMs for 9 third-party frameworks. The main app and App.framework matched their dSYMs.

## December 23, 2026 · Clip 1.4.9 cloud test firmware

- At 22:40 `claude_host` switched to the new cloud test firmware. The signed application was 834,092 bytes with SHA-256 `3f3f973df2001d428de4e23b8089b039608dbc42243ebba911b61c4ce051f267`. The layouts for both cores, five-phone pairing table and persistent configuration matched 1.4.8. The previous signed image was retained.
- A public TCP/TLS read matched the package byte for byte. Using the app's firmware catalog and download code, the iOS simulator found 1.4.9 from 1.4.8, downloaded 17 chunks and verified SHA-256 and the MCUboot signature. Checking again from 1.4.9 offered no repeat upgrade. This operation published firmware only. The physical recorder received no installation. App build 11 was distributed separately afterward.
- The service process and SQLite file identity stayed the same. Checks matched for 1 phone link, 18 recordings, 82 file index entries, 46 Opus files and 18 playback files. Public network tests used only temporary grants and created no new recordings.
- On the host, direct Wi-Fi and simulated Bluetooth relay tests each used 217 frames of enhanced audio in 8 batches of 25 frames plus 17 frames at stop. After acknowledgment, both reused 17,794 bytes and retransmitted zero audio after recording stopped. The preview WAV matched the archive and each session appeared once. Another public network test sent 200 frames and checked the displayed duration, playback and snapshot reads every half second from 0 to 4 seconds. The 500 ms interval controls batching. Network conditions and buffering also affect playback.

### Recording processing checks

Both normal and enhanced modes align the two microphones, filter low frequencies, smooth gain and limit peaks on Clip. Enhanced mode uses consecutive 10 ms SpeexDSP windows before encoding to reduce noise and suppress late reflections. Host tests processed 3,000 frames with live uploads on and off for each mode. Within each mode the samples entering the encoder matched exactly. Live encoding uses a constant bit rate and offline encoding uses a variable bit rate.

In 1.4.9 both modes use the firmware's automatic gain control (AGC), including during live upload. Gain follows the peak envelope every 20 ms, with a maximum boost of 16× (about 24 dB). Loud transients reduce gain quickly. Slower recovery for quiet signals reduces noise floor fluctuations during pauses. Enhanced mode applies SpeexDSP noise reduction and dereverberation before this AGC. SpeexDSP's own AGC stays disabled.

| Host test | Result |
| --- | --- |
| Two microphones, quiet then loud, encoded and decoded live in normal mode | With the same 14-second synthetic signal, samples reaching 16-bit full scale fell from 401 to 0. |
| Pre-encoding AGC with 12 seconds of quiet input followed by 1 loud second on both microphones | Normal mode gain fell from 5.46× to 0.27×. Enhanced mode gain fell from 12.74× to 0.28×. Peak absolute sample values in the loud segment were 23,832 and 21,170, both under the 24,000 limit. |
| Dereverberation on and off with other processing unchanged | On an independent multitone signal, the reflected tail fell by 2.76 dB and the direct portion fell by 0.35 dB. |
| 4 synthetic voices in Chinese and English, 6 conditions each | Average STOI in enhanced mode rose from 0.949 to 0.954 with live encoding and from 0.954 to 0.958 offline. The final version had no full-scale clipping in any of the four mode combinations. |
| 4 synthetic voices with 4 simulated room responses each and all other parameters fixed | In enhanced mode, live decoded audio averaged 0.840 STOI with late reflection suppression on and 0.836 with it off. |
| Allocation failures simulated individually at 30 points during SpeexDSP initialization | Every case released partially allocated state, preserved basic recording and recovered on the next initialization. |

The application core linked with 449,552 / 450,560 bytes of RAM. The live buffer shrank by 4,104 bytes, returning 4,096 bytes to the system heap, which grew to 75,008 bytes. Host SpeexDSP initialization requests fell from 35,056 to 18,416 bytes before allocator overhead. Microphone buffers and the audio thread stack kept their original sizes.

Synthetic signal measurements cannot predict subjective listening quality in real environments. Long recordings, peak heap and stack usage while connected, power draw and quiet voices still need hardware testing. During recording inspect `denoise` and `dereverb` in `AT+GSTAT` to see which functions are active. Run `applications/clip/tests/host/denoise.sh` and `applications/clip/tests/host/live.sh` from the repository root to repeat the signal and batching tests.

## iOS 1.0.1 (10) and server release

- Apple received MemoraClip 1.0.1 (10) at 21:14. At 21:21 App Store Connect showed the build in the existing `internal` group with status **Testing** and 2 invitations. Distribution was limited to internal TestFlight testing.
- This release restored access to **Linked phones**. For live and post-recording uploads, the cloud library shows the recording during transfer and allows playback as soon as playable audio arrives. The dSYMs for Runner and App.framework matched the archive. Missing dSYMs for 9 third-party frameworks, including FFmpegKit and Opus, may limit crash stack symbolication.
- `claude_host` switched to `server:fb1b24f8ed586e9d` with `--service-only`. The Linux build passed 8 CTest suites. A single `server` process ran after the change. TCP/TLS certificate, ALPN, anonymous access rejection, MCP discovery and authorization challenge checks passed.
- Temporary public test identities for a recorder and phone confirmed that the linked phone list marks the current phone and limits membership to 5. A 200-frame synthetic DTLS upload produced TLS library durations of 0, 1, 2, 3 and 4 seconds. WAV range reads worked during upload. The test cleared the preview and revoked the temporary grant without creating a permanent recording.
- SQLite file identity matched before deployment and after online verification, with 1 phone link, 17 recordings and 70 file index entries. The recording directory held 36 Opus files and the playback directory held 17 files. Checks matched for links, recording indexes, recording and playback file metadata and the firmware directory. Cloud firmware stayed at 1.4.8.

## Local validation of playback during upload and the linked phone page

These tests used an isolated service, a temporary phone identity and a simulated recorder. The iOS simulator ran the app's library, player, TLS client and actual route navigation. The test harness supplied Bluetooth state. The user's iPhone and recorder received no installation.

- **Live upload.** The library showed a 6-second recording. More data arrived after playback started. The player reached a duration of 14 seconds and playback advanced past 6 seconds.
- **Upload after recording.** With live upload off, the first 10.48 seconds played before the first file was committed. When the player reached the end, more audio arrived and playback resumed at the same position in the complete 256-second recording. One entry remained after archival.
- **Pagination and resume.** Among 41 recordings, item 26 appeared on the first page during backfill and returned to position 26 in the expanded list after archival. Other tests covered concurrent paging and archival, waiting for the first frame, stereo variable bit rate, out-of-order chunks, failed verification, service restart, revocation, pausing and dismissing the player.
- **Linked phones.** The previous iOS router redirected the detail page to the device dashboard. After the fix, the simulator opened the Chinese detail page both online and offline. It showed two phones, their association times and one current-phone marker. Widget tests also covered **Cloud uploads → Server & security → Linked phones**.
- **Local iOS build.** The arm64 Release archive and code signature for 1.0.1 (10) passed verification. App identifier, signing team, Keychain group and other entitlements matched build 9. The archive retained the service address and trusted certificate. This check covered the local build only.
- **Automated checks.** Flutter static analysis and 128 tests passed. The Debug, Release and combined ASan/UBSan server builds each passed 8 CTest suites. Protocol and recording library tests passed 12 repetitions each. All 59 Python tests, MCP SDK checks, firmware host queue tests, simulated Bluetooth relay tests and Flutter upload integration passed.
- **Library indexes.** SQLite query plans were checked with 100 and 10,000 synthetic archives. Preview, saved recordings, cursor pagination and combined queries used composite primary key range reads or exact lookups. No full table scans or temporary sorts occurred.

## Clip 1.4.8 and iOS 1.0.1 (9)

### Deployment and data retention

- `claude_host` used `--service-only` to deploy `server:4c28d6a18e359599`. The database file retained its identity. After online integration and removal of the temporary account, 1 phone link, 15 recordings, 49 file index entries and 19 Opus files remained. The container ran one `server` process.
- App TCP/TLS certificate verification, ALPN, rejection of anonymous requests, MCP HTTPS discovery and authorization challenges all passed. A 4-second public network DTLS test with synthetic audio received all 200 frames without retransmissions or timeouts. WAV reads worked while recording. Disabling live reception blocked preview access. The test committed no permanent archive.
- The cloud test channel published `clip-1.4.8-production-signed.bin`, 833,076 bytes with SHA-256 `4a7a28c009e3947b6782916a5876d66df378f298187af7a486baefc1d33309c3`. Starting at 1.4.7, the iOS simulator downloaded the public image in 17 chunks and verified SHA-256 and MCUboot. Checking from 1.4.8 produced no repeat prompt. The image went only to the server. The Mac performed no recorder installation and the manifest retained `hardware_verified=false`.
- The signed archive for build 9 retained the application identifier, team and Keychain group from build 8. Debug symbols matched Runner and App.framework. Apple received the internal-only build at 17:41. At 17:48 App Store Connect showed 1.0.1 (9) assigned to the existing `internal` group with status **Testing** and 2 invitations. Missing dSYMs for 9 third-party frameworks including FFmpegKit and Opus may leave their crash stacks incomplete.

### Synthetic recordings and queue

- Local integration used the firmware C code, simulated BLE fragments, Dart UDP relay and C++ service. Both direct Wi-Fi and Bluetooth relay verified a 217-frame recording across two audio parts. Each reused all 17,794 audio bytes, with zero audio retransmitted after stop. Preview and final WAV matched, bookmarks remained, the library held one entry and the card copy was removed after complete verification.
- In another test, starting a recording interrupted a 1,049,600-byte transfer over Bluetooth. The file survived disconnection. Resume reused 213,920 bytes and transferred 835,680 bytes. Status requests and network configuration edits worked during live relay. New scans, connection tests and firmware updates retained their respective busy checks.
- During consecutive Wi-Fi failures, Clip tried one network per attempt and waited 30, 60, 120, 180, 240, 300 and 300 seconds. Automatic probing yielded to manual operations. Live upload defaulted to on. Disabling it manually persisted through reboot and renewal within the same scope.
- All 127 app tests and 98 Flutter SDK tests passed, with clean static analysis. C++ Debug, Release and combined address and undefined behavior sanitizer builds each passed 8 CTest suites. All 58 server Python tests passed. MCP SDK interoperability, reads during recording, revocation and pagination across devices passed.
- Static firmware usage was 449,560 / 450,560 bytes of SRAM. The remaining 1,000 bytes call for on-device measurements of stack and heap headroom during concurrent handshakes, recording, Bluetooth relay and control.

### Direct SQLite recording queries

At 18:22 checks confirmed `claude_host` had switched to `server:395b30f5c7276ee3`. The update changed only the service and preserved the firmware and app versions. Deployment waited for live writes to stop. After checking the WAV headers of 16 online archives, one SQLite transaction populated `duration_ms`. All other receipt fields matched individually. Database file identity, 1 phone link, 52 file index entries and metadata for archived and playback files matched before and after the switch.

An isolated online test used 4 seconds of synthetic audio to verify live listings, previews and revocation. All 200 frames were acknowledged with no gaps, timeouts or retries. The test created no archive and released the temporary phone and recorder grants.

A separate local test simulated a middle gap of 12,258 frames after reconnecting. The upload filled 1,005,312 bytes in 256-byte blocks and reused the complete blocks on both sides. After archival the file passed SHA-256 verification. The app and MCP returned the same single recording. This verified the resume path. The final archive receipt establishes completeness for a real recording.

The app and MCP no longer use the server's list cache, periodic refresh thread or in-memory duration table. Queries use the `(bucket, k)` composite primary key in `kv`. On the live database `EXPLAIN QUERY PLAN` showed `MERGE (UNION ALL)` for the first page and cursor pagination. Both recording groups used primary key range lookups and archived duplicates used exact primary key lookups. There were no full table scans or temporary sorts. Device lookups by phone used the `device_phones_by_phone` covering index. Device and phone association checks used the primary key.

The local Release build read 10,000 synthetic archives and one live preview over authenticated loopback TLS. At both 20 and 100 items per page, descending pagination reached the last page with all 10,001 items and no duplicates. Another 1,000 first-page requests at each page size had medians of 0.130 and 0.328 ms respectively, excluding the public network, initial handshake and UI rendering.

After another connection committed a duration change, the next query on the original connection saw it immediately. A live recording occupied one row after archival. Revocation also blocked further reads on an open connection. The duration written by the transcoder remained queryable after removing the test WAV and restarting. Debug, Release, sanitizer and remote Linux builds each passed 8 CTest suites. All 58 Python tests, MCP SDK interoperability and the simulated card upload queue passed.

### Retired list cache experiment

An earlier experiment used a separate thread to refresh recently accessed list pages every 30 seconds. The measurements below preserve that comparison.

Each method ran 1,000 times locally on 10,000 synthetic records. The table includes only SQLite scanning and metadata parsing or copying the same number of rows on a cache hit. Authorization, duration merging, networking and rendering are excluded.

| Rows per page | SQLite median | Memory median | SQLite P95 | Memory P95 |
|---|---:|---:|---:|---:|
| 20 | 40.83 µs | 2.33 µs | 97.29 µs | 5.83 µs |
| 100 | 179.08 µs | 11.13 µs | 349.33 µs | 23.33 µs |

A Dart AOT client compiled with the app's `ClipTlsChannel` queried two CMake Release services over loopback. The control read the requested number of rows from SQLite on each request. The experimental service used the actual list cache. Each service had 10,000 synthetic archives and one live preview. Each of the 100 newest archives had a 1-second test WAV. The client alternated services and verified identical records. The table shows the median of three round medians at 20 rows per page.

| Request | Calls per round | SQLite per request | List cache |
|---|---:|---:|---:|
| List on an authenticated TLS connection | 500 | 0.204 ms | 0.154 ms |
| Open a TLS connection, authenticate and list | 150 | 4.937 ms | 4.869 ms |
| List on a new connection, then read 8 durations on another | 70 | 12.789 ms | 12.825 ms |
| Separate new connections for target, grant and list | 70 | 14.688 ms | 14.846 ms |
| One new connection shared by target, grant and list in the comparison | 70 | 5.285 ms | 5.182 ms |

The list cache reduced repeated queries and JSON parsing. Connection setup and phone authentication took substantial time. In some scenarios variation between rounds exceeded the difference between groups. Build 9 used durations returned in the list to skip `audio_info` for known items. It still opened a connection for each list request. Connection reuse was measured only in the comparison. These numbers exclude public network delay, iOS Keychain access and UI rendering.

### Hardware checklist for 1.4.8

1. Update in place through TestFlight. Confirm that the original phone can still read the original recorder's library. Install firmware from **Device settings → Firmware version → Cloud update**. Reconnect and confirm 1.4.8.
2. Use a non-private test recording to check preview during capture, backfill after stop, bookmarks, duration, streaming and card cleanup. Scrolling the list should preserve playback. Swiping down to dismiss the player should stop playback.
3. Scan under **Nearby networks** and retain the results. Make the saved network temporarily unavailable, keep the app connected to Clip and confirm uploads over the phone's current network. Check status reads, recording controls and saving settings from **Last scan** during transfer. Restore Wi-Fi and confirm direct uploads resume and probing stops.
4. On a separate test phone, check resume after Bluetooth disconnection, iOS suspension and recovery. Then check the effects of disabling Bluetooth fallback, disabling live uploads and revoking permission. Measure runtime memory headroom and battery drain.

See [firmware 1.4.8](../../docs/release_notes/v1.4.8.md), the [transfer protocol](../PROTOCOL.md) and [integration tests](../README.md#integration-tests).

## Earlier release · Clip 1.4.7 and iOS 1.0.1 (8)

- At 15:40 `claude_host` published test firmware 1.4.7. Only the firmware manifest changed. The single `server` process, phone links, recordings and playback cache stayed in place. Service health checks and 7 local CTest tests passed.
- A host test made all 4 saved networks unavailable. Automatic retries tried one network per attempt with delays of 10, 20, 40, 60, 60 and 60 seconds. Neither recording completion nor early timer events shortened the wait. Manual scanning, saving settings in fragments and connection tests could preempt background probes. An active transfer kept priority. A timeout during a fragmented save or a Bluetooth disconnect preserved the original password and allowed the queue to recover.
- All 77 Python firmware unit tests passed. Other host tests covered cancellation during radio cold start, pairing, update permission, configuration persistence and capture of 1 million live frames. No test changed a physical recorder.
- After adding a fifth network, the pending queue tried it first. The local C++ service verified DTLS upload and the receipt for a synthetic recording. Another 8 complete recordings uploaded successfully. The simulated card retained 39 empty or incomplete recordings.
- All 114 app tests, 100 SDK tests and app static analysis passed. The signed archive for build 8 was valid and retained the app identifier, signing team, Keychain group and Wi-Fi permission from build 7. Checks confirmed that the signed firmware emitted `wifi_probe` and build 8 handled it.
- Apple received 1.0.1 (8) at 15:48. At 16:07 App Store Connect showed **Testing**. The internal-only build was assigned to the existing `internal` group with 2 invitations. Runner and App.framework matched their dSYMs. Missing debug symbols for 9 third-party frameworks, including FFmpegKit and Opus, may limit crash stack symbolication.
- With 1.4.6 as the current version, the iOS simulator downloaded 1.4.7 from the live service in 17 chunks over TCP/TLS. It verified all 830012 bytes, SHA-256 and the MCUboot signature. Checking again at 1.4.7 gave no repeat prompt. The temporary test link was released.
- Installation through the phone and reboot of the recorder remained pending. The manifest retained `hardware_verified=false`. See the hardware checks below.

SHA-256 of the signed image `clip-1.4.7-production-signed.bin`
`2d0c2932eac7a65ed8d90733861f4486d08177599ad98faf2fc95861edcdc75c`。

## Earlier release · Clip 1.4.6 and iOS 1.0.1 (7)

| Component | Result |
|---|---|
| `claude_host` | The `server:1455fd004efe2ce6` container ran one `server` process. The app used TLS with `clip-control/1` on TCP 443. Recorders continued uploading with DTLS on UDP 443. Upload grants defaulted to 365 days. |
| Firmware | `clip/nrf5340/cpuapp` 1.4.6 used a development signature on the test channel. The cloud manifest and application-core image matched the local package. Switching the firmware manifest alone preserved the server database, recordings and playback cache. |
| iOS | TestFlight 1.0.1 (7) was assigned to `internal`. App Store Connect confirmed 2 invited testers on December 23 at 11:23. Missing debug symbols for 9 third-party frameworks including FFmpegKit and Opus may limit crash stack symbolication. Runner and App.framework symbols matched build 7. |
| Hardware | A physical Clip running 1.4.3 had connected successfully. Phone installation of 1.4.6 over BLE, reboot and confirmation of the running version remained pending. The manifest retained `hardware_verified=false`. |

The signed image `clip-1.4.6-production-signed.bin` contained 828956 bytes with SHA-256
`11769f613c974b58341031cae02c37294743b4de3b2353757d7e78c3b3b32249`。
The private TLS certificate then used for app control was due to expire on January 20, 2027 at 20:57 Beijing time and required earlier replacement. MCP used a separate public certificate with the renewal dates below. DTLS upload grants had independent lifetimes.

## Adding a device and playing recordings

- This release checked Wi-Fi first and cloud upload second. A new device could reach the dashboard only after both steps. A temporary SQLite database verified creation, upgrade from schema version 1, preservation of incomplete setup across restarts, retention of existing devices and rejection of completion for a mismatched hardware ID. Archives for builds 5, 6 and 7 matched on application identifier, signing team and Keychain group. Runner symbols matched each respective archive.
- Tapping the device name on the home screen offered disconnect, unlink and reset. A separate Wi-Fi page managed networks. With permission, the app read only the name of the iPhone's current network. Users could leave the password blank for an open network. Simulated permission results covered denial, duplicate networks, password entry spanning a refresh cycle and retry after a failed connection test following a save.
- The 1.4.6 host tests passed for short names, empty passwords, priority and WPA2 password length validation. The update kept the partition layout and five Bluetooth pairing slots. Actual iPhone permission, joining an open network and reconnecting after upgrade still needed hardware confirmation.
- Two synthetic Opus parts uploaded in one session yielded a single recording lasting 4 minutes 16 seconds. The library read the duration from `audio_info` and reused it during scrolling and background refresh. Muted playback on the iOS simulator crossed the part boundary. A short drag preserved playback. Swiping down to dismiss stopped playback immediately and released the player once. A widget test also confirmed that dismissal during loading prevented playback from starting on exit.

## Single-process deployment and ChatGPT authorization

- This release renamed `tls_server` to `server` and updated only the executable. Checks compared database file identity, phone links, indexes and media file metadata before and after the switch. The existing 1 phone link, 34 files in the recording directory and 11 playback cache files remained. File counts do not represent the number of recordings. Read-only deployment checks confirmed one `server` process in the container. A regression test blocked publication when another service process appeared in the container.
- **Linked phones** shows up to 5 phones in association order, marks the current phone and provides no removal action. The database held no phone names, so the list distinguished phones by number.
- The app control connection and MCP ran on loopback in one process on one TCP port with two certificates. Apple Vision and an independent decoder read the QR code generated by the server. The actual Flutter client and Python MCP SDK 1.30.0 tested registration, preview, approval, read-only tool queries and revocation. Additional tests covered denial, expiry, repeated redemption, permission isolation and refresh token rotation.
- Two test recorders each uploaded two synthetic Opus parts under the same local session time. The second joined after authorization. The SDK paged through two distinct recordings and checked their durations and WAV headers. Unlinking the second invalidated its original recording ID. The first remained accessible. Protected WAV tests also covered full downloads, single-range requests and chunked reads. Revoking access on the phone after reading a WAV header stopped further delivery. Reusing the previous token returned 401. Authorizing again restored access to the same recording. All audio was synthetic.
- Temporary certificates on loopback tested initial setup and rotation. Checks covered the app connection, HTTPS metadata and a 401 response without authorization. A simulated health check failure verified rollback of keys and configuration.
- The second switch changed only the executable and public certificate. Before deployment the service had 1 phone link, 44 files in the recording directory and 14 playback cache files. Database file identity, phone link digests, index counts, file metadata, original keys, configuration and firmware matched across both switches. The existing service on port 80 remained untouched.
- Both staging and production issuance through Let’s Encrypt used TLS-ALPN-01 on TCP 443. The production IP certificate was valid through December 30, 2026 at 01:59:04 Beijing time. The historical renewal command `bash server/deploy/ip-certificate.sh --live` became eligible on December 27 at 01:59:04. Checks confirmed early execution skipped issuance and a read-only query verified the production account. Automatic renewal had not yet been configured. See [current domain certificate management](../mcp/README.md#public-domain-certificates).
- Public checks verified system trust for the certificate chain and IP address. Discovery returned 200, dynamic registration returned 201 and unauthenticated tool and audio requests returned 401. The build 7 Flutter control connection and private app CA returned the correct public address. The MCP SDK retrieved the authorization page. Apple Vision and an independent decoder read the same request. This test stopped before phone approval. It granted no access on the user's behalf and read no actual recordings. The real ChatGPT account and iPhone camera still required user verification at that stage.

## Automatic backfill and deletion safeguards

Integration used the firmware's directory reader, transfer queue, Mbed TLS client and local C++ receiver. A temporary host file system represented the memory card, with simulated radio and button operations.

- All 8 complete recordings uploaded automatically, covering recordings made before setup, earlier manual tasks, no phone connection, network loss and reboot. Repeated scans produced no duplicate queue entries. The card retained 39 empty or incomplete recordings.
- A failed marker read for one recording allowed the rest to proceed. After recovery the remaining recording uploaded. Completing a new recording woke the queue. An activated Clip with nothing pending needed no network connection at startup.
- Recording, low battery and firmware updates paused uploads. After simulated power loss the transfer resumed from the offset confirmed by the server. Missing receipts, a changed card or modified file contents triggered protection. Per-file verification and cleanup could resume after interruption.
- Live upload required separate authorization. Four live batches and the last 17 frames arrived successfully. Live receipts triggered no archive deletion.

## App, server and firmware tests

| Area | Result |
|---|---|
| C++ | Regular local, ASan/UBSan and Linux deployment builds each passed 7 CTest tests. Server Python tests passed 57 tests and 100 subtests. Another 4 offline certificate client tests covered terms acceptance, destination addresses, failure cleanup and early renewal protection. |
| Firmware | 77 Python unit tests passed and 220 were deselected. All 54 bridge tests passed. Host C tests covered pairing, credentials, the recording directory and the queue. |
| Flutter | 108 app tests and 100 SDK tests passed, with clean static analysis. End-to-end direct upload checked two Opus parts, bookmarks, the receipt for the entire recording and signed firmware. |
| iOS simulator | Starting at 1.4.5, the simulator downloaded 1.4.6 from the cloud in 17 chunks and verified length, SHA-256 and MCUboot signature. The current version produced no repeat prompt. Earlier synthetic WAV playback tests on the same service verified seeking and replay. |

## Hardware checklist for 1.4.7

1. Update in place through TestFlight. Connect Clip, open **Device settings → Firmware version → Cloud update**, download the image and start the update. Enter the recorder's BLE Update code when prompted.
2. Reconnect and confirm 1.4.7. Check the cloud upload destination and Wi-Fi. Configured devices automatically check for pending recordings. Before the test, save separate copies of anything you need to retain.
3. Make the saved network temporarily unavailable and complete one test recording. During a background connection attempt, open **Wi-Fi settings**, scan and manually add an available network. Confirm connection and automatic backfill. In **Recordings → Cloud**, check the two recordings made before setup and during the outage. Confirm that each appears once and plays. Check that the device removes only copies with confirmed receipts and matching digests.
4. Complete setup with a new test device. After granting access to the current Wi-Fi network, verify that the app receives only the name. Test ordinary WPA2 and an open network without a captive portal. Dismiss the player with a downward swipe and confirm playback stops.
5. Open **Linked phones** and check the current phone and association time. Copy the MCP address under **Settings → ChatGPT** and scan the QR code using the [connection instructions](../mcp/README.md). Compare the codes on both sides before approving with a test phone containing only synthetic recordings. After disconnection verify that ChatGPT can no longer read them.

See [server build and integration tests](../README.md#integration-tests) to repeat the host checks. Also see the [transfer protocol](../PROTOCOL.md), [firmware release procedure](../../docs/firmware/release.md) and [release notes](../../docs/release_notes/v1.4.7.md).
