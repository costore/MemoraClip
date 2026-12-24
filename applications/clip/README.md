# Clip Application

The Clip 1.4.10 application records Opus on the SD card and controls the OLED,
buttons and battery. Encrypted BLE carries controls, approved firmware
updates and a relay for encrypted DTLS datagrams. Wi-Fi profiles are
optional with Memora Clip for iOS build 12 and Bluetooth fallback enabled.
Clip sends live audio and completed sessions to a
[TLS control and DTLS upload server](../../server/README.md).

## Build

The app builds as a Zephyr **sysbuild** (MCUboot + app core + network-core
radio) — no per-app sysbuild config is needed, the board provides it all.
The NCS tree must carry the board's **MCUboot patches** (`patches/mcuboot/`),
or the bootloader in that image has no OLED UI, no VBUS gate on recovery and
no erase commands — see
[Build and Flash](../../docs/firmware/build.md#the-mcuboot-patches).

```sh
# 1. Source NCS v3.3.0 (the only supported SDK)
source ~/ncs/v3.3.0/zephyr/zephyr-env.sh

# 2. Module path (REQUIRED, must be an env var — Kconfig runs before CMake)
export ZEPHYR_EXTRA_MODULES=$(pwd)   # run from the repo root

# 3. Debug build (UART console + SD log on)
west build --build-dir build-clip --board clip/nrf5340/cpuapp applications/clip
```

**Production build** (low power, console off — about 350 µA at idle, 3.7 V) —
the snippet lives in `applications/clip/snippets/`; under sysbuild the app dir
is not on the snippet search path, so `SNIPPET_ROOT` (absolute) must point at
it:

```sh
west build --build-dir build-clip-prod --board clip/nrf5340/cpuapp applications/clip \
  -- -DSNIPPET_ROOT=$(pwd)/applications/clip -DSNIPPET=production
```

The signed image must stay at or below 950 272 bytes: the factory
serial-number page sits inside the primary slot (`linker/sn_reserve.ld`).

## Flash

```sh
west flash --build-dir build-clip && nrfutil device reset
```

> `west flash --reset` does NOT work on this board — always reset with
> `nrfutil device reset` after flashing.

A device in its housing is updated over BLE or USB instead — see
[Firmware Update](../../docs/guide/firmware-update.md).

## Serial Console

```sh
minicom -D /dev/ttyACM0 -b 921600
```

If a J-Link probe is also connected it takes `ttyACM0`; the Clip's USB serial
bridge is then `ttyACM1` — use whichever is the "USB Single Serial" port.
Logs are also written to the SD card (`/SD:/LOG`, rotating files) and can be
read after a fault; `AT+LOG=off|info|debug` sets the level.

## What is in `src/`

Event-driven, with one AT server in front of three transports:

| Area | Files |
|------|-------|
| Start-up and events | `main.c`, `clip_event.c` (the central dispatcher: async from button ISRs, sync from AT commands) |
| Audio | `audio_pcm.c` aligns the microphones and controls gain and peaks. `audio_denoise.c` adds noise and reflection suppression in Enhanced mode, including during uploads. `audio.c` encodes mono Opus. `live_audio.h` groups 25 frames (500 ms) for Wi-Fi and the phone relay. |
| Recording storage and jobs | `storage.c`, `transfer.c` and `upload_store.c` |
| Control and maintenance | `transport.c`, `transport_ble.c`, `usb_cdc.c` and `upload_control.c` |
| AT commands | `at_server.c` (queue, parser, dispatch), `at_commands.c` (the handlers) |
| Connectivity | `ble.c`, `wifi.c`, `upload_config.c`, `upload_protocol.c`, `upload_dtls.c` and `upload_relay.c` |
| Update approval | `ota_gate.c` and MCUmgr callbacks in `clip_event.c` |
| UI and power | `display.c`, `icons.c`, `button.c`, `haptic.c`, `battery.c` (nPM1300 + fuel gauge), `config.c`, `fault_record.c` |

Recording preempts an archive upload. Live upload defaults to on after
setup. Profile edits can proceed during capture and transfer. A fresh scan,
connection test or OTA requires the corresponding resources to be free.

- `Kconfig` — the application's options (`CONFIG_CLIP_*`)
- `prj.conf` — the enabled set
- `snippets/production/` — console and UART log backend off
- `linker/` — the bound under the serial-number page

The design is described in
[docs/firmware/architecture/index.md](../../docs/firmware/architecture/index.md).

## Connecting

| Channel | Purpose |
|---|---|
| BLE | `Clip XXXX` control and signed SMP updates. Save up to five bonds with one active connection. Each new peer needs the displayed passkey. A sixth peer cannot replace a saved one. A separate code confirms sensitive configuration and another approves an update. |
| Wi-Fi | `AT+WSCAN` scans on the Clip. Provision up to five networks (WPA2 Personal or, from 1.4.6, open Wi-Fi) via the [control protocol](../../docs/protocol/at-commands.md). Clip 1.4.1 and later accept device grants lasting up to 365 days. The Clip initiates the [DTLS association](../../server/PROTOCOL.md). |
| USB | CDC ACM and mass storage for maintenance. USB Recovery belongs to MCUboot. |

For a production deployment, change the development signing root through a
planned boot-chain provisioning process. Existing 1.0 units retain their
original signing root. See [firmware updates](../../docs/guide/firmware-update.md).

## Documentation

- [docs/firmware/index.md](../../docs/firmware/index.md) — what the firmware does
- [docs/firmware/architecture/index.md](../../docs/firmware/architecture/index.md) — system architecture
- [docs/firmware/build.md](../../docs/firmware/build.md) — toolchain, build, flash, image size budget
- [docs/firmware/power.md](../../docs/firmware/power.md) — idle power budget and regulators
- [docs/firmware/custom-app.md](../../docs/firmware/custom-app.md) — custom apps, OTA, DFU recovery
- [docs/firmware/troubleshooting.md](../../docs/firmware/troubleshooting.md) — symptom, cause, fix
- [docs/protocol/at-commands.md](../../docs/protocol/at-commands.md) — every AT command
- [CLAUDE.md](../../CLAUDE.md) — build guidance and the known pitfalls

## Python

- [`tests/`](tests/README.md) — the first Python library, its command-line
  tools and the host test suite
- [`sdk/`](../../sdk/README.md) — the newer Python SDK (`respeaker-clip-sdk`);
  prefer it for new code
