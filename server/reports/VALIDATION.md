# Memora Clip validation and retesting

This report covers the 2026-12-22 tests (Beijing time) against baseline `ea4e9f2`. It distinguishes the physical device, candidate firmware, simulator and host results. The [older test history](HISTORY-1.2.md) documents earlier artifacts and tests. By this point the firmware used station mode only. The iOS app reused the Flutter Runner with a new display name and bundle ID. Mobile testing paired the iOS Simulator with a physical Clip. For the current service, see the [TLS validation report](VALIDATION-TLS.md).

[iOS and red-screen regression](evidence/memora-ios.txt) · [BLE and hardware observations](evidence/memora-hardware.txt) · [Host tests for server and firmware](evidence/memora-host.txt) · [Firmware hashes](evidence/memora-signed.json) · [Checksums](SHA256SUMS)

## Handoff status

| Item | Result | Evidence and limitations |
|---|---|---|
| Physical Clip 1.0.0 → 1.1.0 | USB Recovery passed | The authorized write installed a signed application and left the bootloader, network core and partitions unchanged. The first upgrade from 1.0 over BLE was untested. |
| Physical Clip 1.1.0 → 1.2.0 → 1.3.0 | BLE passed with a reboot callback error on 1.3 | The main app used SMP through the Mac’s Bluetooth connection. A BleakError occurred during the 1.3 reboot. After reconnection, the version and active slot hash matched and `pending=false`. Pairing, the grant, two networks and three existing jobs survived. |
| OTA approval on Clip | Device-screen confirmation verified from 1.1 onward | Normal upgrades start in normal mode. Upgrade and setup codes are separate. Version 1.0 lacked this check. MCUboot overwrite mode provides no automatic rollback. |
| Physical Clip → claude_host | Passed | One button-initiated test enabled live streaming and the other disabled it. Each received its own complete receipt after recording stopped. Both ran without a phone relay. Automatic upload and live access were then disabled. One older manual job remained. |
| Signed 1.4.0 update, local list and cleanup after durable storage | Build and host passed. Hardware unverified. | The test unit remained on 1.3.0. No older files were uploaded or deleted to test cleanup. The cloud list alone cannot establish whether copies remain on the card. |
| New app identity and access without sign-in | Simulator passed | Memora Clip used `cc.costore.memora.clip`. The `cc.seeed.voice` installation and database remained in their own sandbox. No old data was copied to the new app. |
| Recordings | Cloud passed. Device list awaited a 1.4 hardware test. | The actual grant exposed four cloud recordings. Each session occupied one row, including a multi-segment recording. iOS did not download recordings. The 1.3 device page prompted for an upgrade. |
| Service and device limit | Deployment and tests passed | Public access used TCP/443 and UDP/443 on `claude_host`. Startup, certificate, management access and service status passed verification. The service allowed 100 authorized devices and separately limited concurrent DTLS connections to 32. |

## Recordings and throughput on hardware

[Device counters, files read back from the cloud and per-file SHA-256 digests](evidence/memora-clip-130.json) came from two authorized new recordings. The evidence omits user, device and session labels and network credentials. Each mode produced one final FINISH receipt. The same Clip timer measured steady transfer and total time. Only new Opus bytes durably stored count toward effective throughput. Effective Mbps equals new bytes × 8 ÷ milliseconds ÷ 1000.

| Clip 1.3.0 on hardware | Live stream, then archive after stop | Entire upload after stop |
|---|---:|---:|
| Duration | 255.32 s | 307.56 s |
| Opus frames | 12766 | 15378 |
| Acknowledged Opus bytes | 1046812 | 1001177 |
| Original segments | 1 | 2 (971087 + 30090 bytes) |
| RSSI at 5 GHz on channel 161 | −61 dBm | −62 dBm |
| Payload per packet / window | 1120 / 16 | 1120 / 16 |
| Network join / DTLS handshake | 58058 / 52 ms | 59046 / 59 ms |
| Trigger to first packet / last packet to acknowledgment | 61836 / 100 ms | 62715 / 86 ms |
| Steady interval / effective throughput | 10.444 s / 0.8018 Mbps | 10.025 s / 0.7989 Mbps |
| Trigger to acknowledgment / effective throughput | 72.349 s / 0.1158 Mbps | 72.807 s / 0.1100 Mbps |
| Retransmissions / transmissions | 0 / 935 | 0 / 895 |
| RTT / server persistence | 11.913 / 22.958 ms | 9.364 / 26.756 ms |
| SD read speed / hashing time | 353 KiB/s / 734 ms | 351 KiB/s / 702 ms |
| Send time / acknowledgment wait | 6195 / 767 ms | 5941 / 635 ms |
| Observed peak cryptographic heap / worker stack remaining | 4344 / 3476 B | 4344 / 3476 B |
| BLE metrics query after completion | 60 ms | 60 ms |

In the upload-after-stop run, the device confirmed that live streaming was disabled and the radio was idle during recording. Across 430 HTTPS observations, no live frames appeared. Only one session was added at the end. The first network failed and the second succeeded. Joining the network dominated elapsed time. Testing network priority on hardware would be more useful than increasing the window alone. The user’s network order was left unchanged.

The server reread both sets of files. Sizes and SHA-256 digests matched the receipts the server had verified against the device uploads. These recordings had no independent USB comparison. Two previously authorized 1.1 recordings did, as documented in the [hardware log](evidence/hardware.txt).

### Live streaming and power

- Live mode batched 50 frames of 20 ms each. Each frame used an 80-byte payload and a 2-byte prefix for about 32.8 kbit/s continuously. Clip confirmed 10166 of 12766 frames in 814 datagrams with zero selective repairs. Network startup left a gap of 2600 frames, about 52 seconds. The first batch was acknowledged at 56.932 seconds. The last ACK took 71 ms.
- Receiver timing used only observations ending on full batches with consecutive batch numbers. The median across 183 adjacent intervals was 1000 ms, with a range of 824–1134 ms. All 185 complete batches observed matched the corresponding archived bytes by SHA-256. Exchanging the test access token left gaps in sampling, so unseen batches were not compared individually. These are batch intervals. Measuring one-way latency from capture to cloud for each frame would require synchronized clocks.
- The receiver kept live data in a bounded memory buffer. Gaps were possible before connection and during outages. A separate archive transfer filled them after recording stopped. This release added no app audio endpoint.
- Battery readings changed from 98% to 97%. Without a controlled comparison using a current meter, these readings cannot establish battery life. To prioritize power savings, disable live streaming and upload after stopping.

## iOS confirmation code error screen

**Initial verification missed a delayed red error screen. The fix passed a simulator retest.** At 17:25:24.593 the keyboard moved from y=572 to 874. About 43 ms later `RenderPadding` reported `value.isNonNegative`. Closing the page at 17:25:31.816 triggered `_dependents.isEmpty`. Passing a transient negative keyboard inset to the old `_ClipCodeSheet` reproduced both assertions in order.

- The [dialog](../../mobile/app/lib/src/features/device/presentation/clip_code_sheet.dart) accepts only finite, positive keyboard heights and treats other values as zero. The dialog and simulator-only keypad share that value. Permission checks and assertions remain enabled.
- The [regression test](../../mobile/app/test/clip_confirmation_test.dart) fills all six digits, waits through the 60-second timeout and simulates keyboard insets of 118, 7.25, −0.125 and 0 points in sequence. It checks that input clears, an expiry message appears and cancellation dismisses the sheet. Other cases cover upgrade and control codes, requesting a new code, small screens, large fonts, deletion and explicit confirmation.
- After installing the fixed app on the same simulator, SHA-256 digests for the previous app’s six database and log files and the new app’s two files were unchanged. All 377 app files matched build artifacts. No personal recordings were read. The original user’s recordings were not replayed in the older app.
- A physical Clip and the iOS 27 simulator exercised both entering the connection test after submission and leaving the sheet idle until expiration from 18:00:09 to 18:01:12. Canceling, returning home and reopening the cloud and device lists worked. The keyboard appeared and closed twice with no new FlutterError. The Bluetooth bridge ran in preview mode with recording controls and firmware writes disabled. Screenshot previews used Flutter widgets with simulated input and contained no real codes.
- The simulator used the Mac’s CoreBluetooth through the debug bridge. These results do not cover the native keyboard, pairing, Keychain, permissions, app signing or mcumgr_flutter transport on a physical iPhone.

## Versions, service and resources

The build used NCS v3.3.0, Zephyr SDK 0.17.0, `clip/nrf5340/cpuapp` and five project MCUboot patches. The signed application limit was 950272 bytes. See the [build manifest](evidence/memora-signed.json) for BIN, ZIP, active image and network core digests.

| Version | Signed application (B) | Flash margin (B) | Static RAM (B) | RAM margin (B) |
|---|---:|---:|---:|---:|
| 1.3.0 production on device | 824540 | 125732 | 448136 | 2424 |
| 1.4.0 production candidate | 826828 | 123444 | 448136 | **2424** |
| 1.4.0 debug candidate | 830156 | 120116 | 448376 | **2184** |

The 1.4.0 production signed BIN had SHA-256 `2245c972ab1988ef94976ae7493b7737f1d29cd3770c681f174e34c694a50c20`. The expected MCUboot active digest was `8e9d8b8521b06ad0fb22a682e2b5bf6f7298a86604fde09c2a06a3ba7f3f970d`. The active 1.3.0 digest was `56f4efffbab8a459c238542610476db22b5fe35a845ce62452b7915be2bc299c`. The full package hash and active image digest cover different byte ranges.

GCC estimated per-function stack usage in 1.4.0 at 1136 B for `read_session_info`, 984 B for `scan_session_ids`, 936 B for `control_handler` and 392 B for `send_file`. Actual peaks were unmeasured. With little static RAM remaining, 1.4.0 still needed on-board stack and heap checks during concurrent pagination, cleanup and Wi-Fi handshakes.

- The deployment directory was `~/clip-dtls-test`. The image tag was `8ac79ce7357532bf` and its predecessor was `4eb5349cabb7b379`. Both the locally rebuilt Linux amd64 binary and the deployed version had SHA-256 `8ac79ce7357532bfed5157f53939ce016a7d1d007bf82fd0d63dfd5f672fd5a4`. See the [deployment guide](../README.md) for service configuration and operations. Script checks passed. No rollback ran. The test HTTPS certificate and CA expired at 2027-01-20 12:57:26 UTC.
- This iOS build required no Google or OAuth sign-in. It generated a separate random phone management key for each HTTPS origin, protected by Keychain. First use and phone replacement required administrator confirmation of the phone fingerprint, device and destination. The older authorization service remained for compatible clients and isolated tests. Earlier system OAuth session tests were independent of this sign-in-free flow.
- The service issued separate seven-day device credentials with a random PSK per device, DTLS 1.2, AES-128-CCM, EMS and replay protection. Expiry paused the device. Rotation required a valid grant and the same scope. Revocation of phone management access was separate from revocation of Clip access. Clip protected storage with a software key and had no provisioned HUK. The old bootloader trusted a development signing key. A signature alone could not establish exclusive control by the issuer. External releases would require a protected signing key and matching boot trust root. This update left MCUboot unchanged.
- In two early isolated tests a test password appeared in tool output. In both cases it was promptly rotated and other sessions were signed out. Another simulator entry might have reached the username field, so that credential was also rotated and checked. The report and archives omit passwords, phone management keys, grants, PSKs, on-screen codes, full access logs and private recordings. The production account was unchanged.

## Test results and limits

| Test | Results and limits |
|---|---|
| Flutter app and SDK | `pub get`, `analyze` and `test` passed in both projects. The SDK passed 99 tests and the fixed app passed 66. The 19 management-entry regression tests overlap the full suite. The existing Runner’s simulator install and unsigned build were separate checks. |
| Device identification and previous BLE path | Hardware evidence covered 1.0.0 identification, MTU 513, SMP, the initial USB update and two later BLE updates. Simulated slots covered compatibility from 1.0.0 to 1.4.0. At the user’s request, native iPhone testing was omitted. |
| No BLE audio or plaintext fallback | The 1.3.0 unit exposed only custom control characteristics 002/003. File and waveform characteristics were absent. The device rejected legacy UDP and download commands. Bridge logs showed no file subscriptions or audio. The 1.4 symbol check passed. No over-the-air trace covered the entire radio session. |
| Physical Wi-Fi | Verified 0→1→2 networks, recovery after one DHCP failure, a real 5 GHz WPA2 transfer and fallback when the preferred network was unreachable. Hardware checks were still needed for five profiles, rejection of a sixth, incorrect passwords and switching between two reachable APs. |
| Firmware host tests | Cases with 0/1/5/6 profiles, migration, reordering, interrupted segmented writes, encrypted persistence, restart, HUK requirements and OTA gating passed. A set of 245 shuffled simulated sessions covered read-only pagination, exclusion of unfinished sessions, preemption and SD errors. |
| Host against public service | Synthetic data only. Low battery, recording preemption, process restart, resume, card replacement, modified files, interrupted deletion, recovery, lost receipts, repeated submissions, retention of unrelated files and revocation passed. An early null pointer error during cleanup was fixed and retested under ASan/UBSan. |
| Server failures and authorization | Go race checks, reordered and lost packets, poor connectivity, hashes and idempotence, wrong PSKs, revocation, expiry, permission isolation, a default limit of 100, rejection of device 101 and concurrent requests for seven slots passed. An earlier isolated synthetic test restarted the receiver. The cloud service stayed up during user transfers. |
| Recovery on hardware | Forced power loss, button preemption during transfers, wrong identity, expiry, revocation, low battery, outage retries, manual resume and 1.4 cleanup recovery were untested on the physical device. The active grant and existing manual job were preserved. |
| Throughput comparison | The [public-network runs](public/rounds.csv) and [summary](public/BENCHMARK.md) used a synthetic host client. The 1120 / 32 / 0 candidate passed 5/5, median 6.356 Mbps, range 6.153–6.497. The independent retest passed 5/5, median 6.572, range 6.080–6.593. Hardware settings were not chosen solely from these results. |
| Live host comparison | [Five live runs](evidence/memora-live-host.json) covered 1500 frames with none missing. Median ACK time was 14.78 ms, range 12.31–24.22 ms. These measurements exclude physical device startup. |
| Outstanding performance work | All traffic went to the designated cloud host. There was no hardware LAN run, comparable plaintext baseline, five-run hardware sweep, path MTU probe, isolated encryption timing, memory pipeline comparison or BLE timing during sync. The recorder retained its regular image. Optimal hardware throughput and battery life remain unknown. |

## Reproduce the historical tests

These commands describe the prepared toolchain and paths used at the time, including the former `dtls_server` directory. Run them from the repository root of the matching revision. For a new machine, see the [build guide](../../docs/firmware/build.md), [five patches](../../patches/mcuboot/README.md), [app and simulator](../../mobile/app/tool/README.md) and [deployment guide](../README.md). The delivery excludes private configuration and hardware identities. Run network tests only on an authorized test instance.

```bash
set -eu
umask 077
source build-work/env.sh
export ROOT="$PWD" WORK="$PWD/build-work" ZEPHYR_EXTRA_MODULES="$PWD"
for p in "$ROOT"/patches/mcuboot/0*.patch; do
  git -C "$ZEPHYR_BASE/../bootloader/mcuboot" apply --reverse --check "$p"
done
shasum -a 256 -c "$WORK/recovery/source-1.4.0.sha256"
OUT=$(mktemp -d "$WORK/rebuild.XXXXXXXX")
(
  cd "$ZEPHYR_BASE/.."
  west build -d "$OUT/debug" -b clip/nrf5340/cpuapp "$ROOT/applications/clip"
  west build -d "$OUT/production" -b clip/nrf5340/cpuapp "$ROOT/applications/clip" -- \
    -DSNIPPET_ROOT="$ROOT/applications/clip" -DSNIPPET=production
)
for profile in debug production; do
  python applications/clip/tests/host/check_build.py "$OUT/$profile" 1.4.0 --baseline "$WORK/fw-base"
  python "$ZEPHYR_BASE/../bootloader/mcuboot/scripts/imgtool.py" verify \
    -k boards/seeed/clip/sysbuild/root-rsa-2048_pub.pem \
    "$OUT/$profile/clip/zephyr/zephyr.signed.bin"
done
```

`fw-base` is a separate build of the original 1.0 release. On a new machine, build it from a clean, separate baseline checkout. Compare partitions, the serial number page, signing key, GATT and old symbols. After signing again, check the actual new image hash. The previous file digest applies only to the original artifact.

```bash
export CLIP_TEST_OTA="$WORK/ota/clip-1.4.0-production-ota.zip"
export CLIP_TEST_VERSION=1.4.0 CLIP_TEST_RELEASE_DIR="$WORK"
(cd mobile/sdk/flutter && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter pub get && flutter analyze && flutter test)
(cd mobile/app && flutter test --no-pub --dart-define="CLIP_API_ORIGIN=$CLIP_PUBLIC_ORIGIN" \
  test/clip_account_compatibility_test.dart test/firmware_update_page_test.dart test/clip_confirmation_test.dart)
(cd mobile/app && flutter build ios --no-codesign --no-pub --dart-define="CLIP_API_ORIGIN=$CLIP_PUBLIC_ORIGIN")
(cd mobile/app && flutter build ios --simulator --debug --no-pub \
  --dart-define=CLIP_SIM_BRIDGE=true --dart-define="CLIP_API_ORIGIN=$CLIP_PUBLIC_ORIGIN")
DYLD_LIBRARY_PATH="$WORK/opus" PYTHONPATH="sdk/src:dtls_server/tests:mobile/app/tool" \
  python -m pytest -q mobile/app/tool/test_clip_bridge.py mobile/app/tool/test_simulator_launcher.py dtls_server/tests sdk/tests
(cd docs && npm run build)
bash mobile/app/tool/open_clip_simulator.command --check
bash dtls_server/deploy/publish-test.sh --check
```

The `--check` commands require a running test bridge and service. For a clean environment, follow their installation instructions first. The build used the CocoaPods compatibility path and succeeded despite Flutter’s notice that some plugins did not yet support Swift Package Manager. The Android workflow was unchanged. Earlier Kotlin JVM and Swift SDK suites each passed 37 tests. There was no installation on Android hardware.

- The historical DTLS retest rebuilt the Mbed TLS client and exercised real codecs, Go race checks, the firmware queue, failure recovery, five live runs and a public-network candidate retest. Synthetic devices used an isolated scope. Temporary grants were revoked afterward. The test service retained synthetic files. See the [current integration tests](../README.md#integration-tests) for the present service.
- For a read-only check, quit the main app to release Bluetooth and run `python mobile/app/tool/verify_clip.py --name "$CLIP_NAME" --expect "$WORK/ota/clip-1.3.0-production-signed.bin"`. Always match the expected version to the installed image. Keep existing pairings intact.
- For [USB recovery](../../docs/guide/firmware-update.md#usb-serial-recovery), use a verified signed application BIN for the correct version. Maintain stable power. First run the read-only Recovery check `python applications/clip/tests/host/usb_preflight.py --port "$CLIP_RECOVERY_PORT" --expect "$EXPECTED"`. Add `--install "$RECOVERY_BIN"` only with explicit approval and after verifying the current slot and recovery file. If a faulty device fails preflight, follow the recovery guide separately. Restoring the application cannot recover deleted SD files.
- The first 1.4.0 hardware test required separate approval. Prepare the actual 1.3.0 recovery package. Verify the device, power, partitions, signature, idle state and existing jobs. Upgrade over BLE in normal mode. Check the new version, active digest, pairing, networks, existing manual queue and both disabled upload switches. Use only authorized new test recordings to check cloud receipts, individual file digests and changes in free space. Turn the test switches off afterward. Leave old jobs untouched.
