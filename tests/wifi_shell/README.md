# Wi-Fi shell firmware for certification tests

This port of Nordic’s NCS `nrf/samples/wifi/shell` with the zperf overlay runs on reSpeaker Clip.
The Nordic adaptivity test procedure uses a device under test (DUT) that joins the lab access point
as a station, sends UDP traffic upstream with zperf and fixes the transmit rate with `nrf70 util tx_rate`.

> The Nordic procedure is in `nrf/doc/nrf/protocols/wifi/regulatory_certification/adaptivity_test_procedure.rst`.
> The Chinese translation is in `output/adaptivity_test_procedure.zh-CN.md`.

The driver and radio settings follow production. Coexistence is off for this single-radio test.
The build uses NEWLIB and WPA2-PSK for secured networks. Board DTS properties
`wifi-max-tx-pwr-*` cap transmit power across builds at 9 dBm for 2.4 GHz and 6 dBm for 5 GHz.
The test image adds the Wi-Fi shell, zperf and `nrf70 util` for both nRF7002 bands.

## Firmware details

| Item | Details |
|---|---|
| Image | `wifi_shell_clip.hex` without MCUboot. **Flash directly with J-Link.** |
| Programming | Full erase and write through J-Link using nrfutil or west flash with the nRF7002 DK |
| Console | UART0 at **921600 baud**, P1.05 (TX) and P1.04 (RX) |
| Power | 2.4 GHz ≤9 dBm (DSSS/HT), 5 GHz ≤6 dBm, set in the same board DTS as production |
| MAC | Random on every boot because the board has no OTP MAC. Old DHCP leases may accumulate in the router’s client list. |
| Regulatory domain | Defaults to **DE (EU)**. After association, the country code in the AP beacon takes precedence. |

## Adaptivity retest for EN 300 328 and EN 301 893

Follow the Nordic procedure. Connect the DUT to the lab AP as a station and **fix a low transmit rate** to maintain a transmit duty cycle above 30%.

```sh
# 1. The default regulatory domain is DE (EU). If the lab specifies another
#    EU country code, set it before connecting.
wifi reg_domain DE          # Use wifi reg_domain -v to inspect the channel table.
#    The supplicant sets the country. The driver does not receive the -f flag.
#    The RPU gives the AP beacon priority after association. Set the lab AP
#    to DE or omit its country code, then verify the result in step 2.

# 2. Join the lab AP on the channel under interference. Choose one band.
#    -k 1 selects WPA/WPA2-PSK. The build supports 0 (open) and 1 (WPA2-PSK) only.
#    -b 2 selects 2.4 GHz, -b 5 selects 5 GHz, and -c sets the channel. Use 20 MHz.
wifi connect -s <SSID> -b 2 -c <channel> -k 1 -p <passphrase>
wifi connect -s <SSID> -b 5 -c <channel> -k 1 -p <passphrase>
wifi status                 # Look for COMPLETED and check the band and channel.
wifi reg_domain -v          # Check the country, power, passive scan and DFS flags.

# 3. Fix the transmit rate as required by the Nordic procedure.
nrf70 util tx_rate 0 6       # Legacy group 0, fixed at the recommended 6 Mbps OFDM
#    To reproduce the lab's 11b DSSS mode, use 1 / 2 / 55 (=5.5) / 11.
#    For HT/VHT/HE, use nrf70 util tx_rate 1 0 for MCS0 at about 6.5 Mbps.
#    To release the fixed rate, use nrf70 util tx_rate 0 -1.
wifi status                  # Current PHY TX rate should match the fixed rate.

# 4. Start an iperf2 server on the AP or PC first, then send UDP continuously.
zperf udp upload -a <server-ip> 5001 600 1k 20M
#    -a returns the shell prompt immediately so you can run diagnostics.
#    The 600-second run must cover the observation window of at least 60 s.
```

**After applying interference**, run the following checks in the same serial console.

| Command | What to check |
|---|---|
| `wifi status` | Check whether the device is still connected. After a disconnect, residual transmissions are scan or reconnect frames. |
| `wifi statistics` | Retransmission counters |
| `wifi reg_domain -v` | Active country code. The AP may override DE. |
| `nrf70 util show_vers` | RPU firmware version to report to Nordic |
| `zperf jobs all` | Whether the traffic generator is still running |

During transmission, verify that `Current PHY TX rate` in `wifi status` matches the selected rate.
A fixed rate of 6 Mbps produced about 4–5 Mbps of zperf throughput in testing.

## Host requirements for iperf

- Use **iperf v2**. zperf speaks the v2 protocol. An iperf3 server silently discards the packets.
- Use **`-s -u -i 1 -p 5001`**. The `-i` flag requires a number.
  Passing `-i -u` can silently start a TCP server.
- Allow inbound UDP on port 5001 through Windows Firewall.
- UDP is connectionless. The server prints one-second statistics only after packets arrive. Expect no connection banner at startup.

## Troubleshooting on hardware

1. **Run `zperf udp upload` with `-a`.** Without it the shell waits synchronously for the transfer
   to finish and stops printing a prompt while the device transmits. An unlimited run (`-1`)
   can occupy the shell until reset or power-off. Use asynchronous mode during adaptivity tests
   to keep diagnostics available under interference.
2. **Watch the PC for progress.** zperf prints device statistics only at the end of the session.
3. **Expect a different MAC on each boot.** Each new address receives a new DHCP lease.
   Old client entries expire on the router and do not affect the test.
4. **Wait 10 seconds after a failed connection.** The supplicant temporarily blocks the SSID
   (`SSID-TEMP-DISABLED`). Reconnection attempts during that interval will fail.
   A weak signal can cause the four-way handshake to time out and produce the message
   “pre-shared key may be incorrect” even when the key is correct.
5. **Check the band and antenna for 5 GHz.** The default DE domain uses EU channels such as
   36–48 and 52–64. DFS channels allow passive scanning only. The board’s 6 dBm limit can
   restrict range. If no 5 GHz APs appear, verify that the antenna is dual-band. There is no firmware
   switch for 5 GHz. After connection, use `wifi reg_domain -v` to see if the AP overrode DE.
6. Quote passwords containing spaces, for example `-p "my pass"`.

## Command reference

```sh
wifi scan [-b 5]                 # Scan the 2.4 GHz or 5 GHz band
wifi status                      # Connection state and current PHY transmit rate
wifi statistics                  # Driver statistics, including retransmissions
wifi disconnect
wifi reg_domain                  # Current country code
net ip                           # Device IP assigned by DHCP
net ping <ip>                    # First check for link problems
nrf70 util show_config           # Current configuration, including the fixed rate
nrf70 util tx_rate 0 -1          # Release the fixed rate
kernel reboot
```

## Background on the CE test result

The v0.1.x station image (`tests/wifi_sta_iperf`) measured 20% in the EN 300 328
adaptivity AWGN test in 11B mode, against a 10% limit. Nordic’s procedure fixes the DUT
at 6 Mbps OFDM and omits 11B mode. This shell image supports a retest under that procedure.
Use `nrf70 util tx_rate 0 1` to reproduce the 11B test at 1 Mbps for comparison.
The lab should also check the reported AWGN level of −63.86 dBm. Using the TL formula,
this corresponds to roughly 14 dBm output, while the board caps the 2.4 GHz transmitter at 9 dBm.
Use the measured output power when determining TL for the retest.

### Interference levels and interpretation for the lab

- TL denotes **power spectral density** in dBm/MHz at the DUT antenna port. Add **13 dB**
  for total power over 20 MHz. The band-limited AWGN has a 100% duty cycle and no preamble.
  The chip relies on energy detection (802.11 threshold of −62 dBm/20 MHz or −75 dBm/MHz).
- For 2.4 GHz, EN 300 328 clause 4.3.2.6.3.2.3 gives `TL = −70 dBm/MHz + 10·log10(100 mW / P_eirp)`.
  The values for 9, 10 and 14 dBm are −59, −60 and −64 dBm/MHz respectively. Match the declaration
  to actual power. The test notes cite clause 4.3.2.6.1 for the exemption below 10 dBm declared maximum e.i.r.p.
- For 5 GHz, EN 301 893 clause 4.2.7.3.2.5 specifies −75 dBm/MHz (−62 dBm/20 MHz).
- The 10% limit applies to Short Control Signalling in a 50 ms observation window. Once interference
  starts, the DUT should stop transmitting within the maximum channel occupancy time (COT) of 13 ms.
- If the signal generator uses TL directly as total power, the received level is 13 dB too low.
  Below the detection threshold the DUT will continue transmitting. Follow EN 300 328 B.7 or
  EN 301 893 B.7.4 and measure spectral density at the antenna port with **RBW = 1 MHz**.
- To isolate the cause, power off the DUT and repeat with AWGN alone at the same instrument settings.
  A reading near 20% suggests the analyzer threshold is close to the noise level. Then test the DUT
  with AWGN raised by 13 dB. If it stops, check the units. Use the higher level for diagnosis only and TL for the formal test.

## Internal build

```sh
source ~/ncs/v3.3.0/zephyr/zephyr-env.sh
export ZEPHYR_EXTRA_MODULES=/home/lht/clip
west build --build-dir build-wifi-shell --pristine \
    --board clip/nrf5340/cpuapp tests/wifi_shell
west flash --build-dir build-wifi-shell
```

The image omits MCUboot and the network core (`sysbuild.conf`). Flash it directly with J-Link.
Certification and factory images use wired programming only.
