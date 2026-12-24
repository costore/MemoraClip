# reSpeaker Clip Wi-Fi station throughput test

[Chinese translation](README_zh.md)

| Item | Details |
|----|-----|
| Purpose | Join an existing router in station (STA) mode and measure Wi-Fi throughput by sending UDP traffic to a host on the LAN. |
| Firmware | Standalone test image with MCUboot, application and network core. **Restore the production firmware after testing.** |
| Source | `tests/wifi_sta_iperf` at commit `0fab71d` on branch `release/0.1.5` |
| Images | Flash `clip-wifi-sta-iperf-merged.hex`. The backup image is `signed_by_mcuboot_and_b0_ipc_radio.hex`. |
| Hardware checks | Scanning, connecting, single runs and extended transfers were verified with an iperf2 server on Windows. |

---

## 1. Flash the test image

**Programming the full image over J-Link overwrites the production firmware.** Substitute the device serial number for `<SN>`.

```sh
nrfutil device program --firmware clip-wifi-sta-iperf-merged.hex --serial-number <SN>
nrfutil device reset --serial-number <SN>
```

After the test, restore the matching production image using the same commands. Use `output/<version>/clip-<version>-production-merged.hex`, for example `output/1.0.0/clip-1.0.0-production-merged.hex`, or download the corresponding image from GitHub Releases.

## 2. Connect and run the test

Open the single onboard USB serial port (`2886:0069`) at **921600 baud** in a serial terminal.
Check the build time in the startup banner to confirm the correct image is running.

| Command | Function |
|------|------|
| `wifi scan [band]` | Show channel, SSID, RSSI and band. Choose 0 for all bands, 1 for 2.4 GHz or 2 for 5 GHz. |
| `wifi connect <SSID> <password> [band]` | Join a WPA2-PSK network, wait for DHCP and print the assigned IP address. |
| `wifi status` | Show connection status and IP address. |
| `wifi disconnect` | Disconnect from the access point. |
| `iperf <host-ip> [seconds] [kbps]` | Send UDP traffic for up to 86400 seconds (24 hours). The default rate is 100000 kbps. |

This example joins a 2.4 GHz network and runs a 24-hour transfer.

```
wifi connect MyRouter mypassword 1
iperf 192.168.199.30 86400
```

## 3. Check progress every five seconds

zperf reports results when the run ends. The firmware also prints transmit statistics every five seconds.

```
[iperf] t=5096ms tx=2676KB rate=4280 kbps
```

The final report lists packets, packet loss and throughput. **The shell is busy throughout the iperf run.**
To stop early, press the device reset button.

## 4. Set up iperf v2 on the host

zperf uses the **iperf v2** UDP protocol. An **iperf3** server cannot interpret these packets
and may show no output even when the recorder is transmitting.

```
iperf -v          # Check for version 2.x
iperf -s -u -p 5001 -i 1
```

To allow inbound UDP on port 5001 in Windows Firewall, run this in an administrator PowerShell window.

```powershell
netsh advfirewall firewall add rule name="iperf2-udp" dir=in action=allow protocol=UDP localport=5001
```

### Interpret the results
- If the five-second report shows `rate>0` but the PC shows no traffic, check the iperf version
  and firewall. Use `ipconfig` to confirm the PC address is on the router’s subnet.
- If `rate=0` and the TX counter stays flat, use `wifi status` to verify the connection and DHCP address.
  Check whether the router has AP isolation enabled.

## 5. Limitations

- This image supports WPA2-PSK only. It takes the SSID and password as command arguments and does not persist them. Open networks and WPA3 are unsupported.
- Traffic is UDP uplink only, from the device to the PC.
- Power the device over USB. The test image has no battery monitor.
- Availability of 5 GHz depends on the router channel and the US regulatory domain.

## 6. Build from source (optional)

```sh
source ~/ncs/v3.3.0/zephyr/zephyr-env.sh
export ZEPHYR_EXTRA_MODULES="<repository root>"

west build --build-dir build-wifi-sta --board clip/nrf5340/cpuapp \
    --pristine=always tests/wifi_sta_iperf
```

The source and both language versions of this guide are in `tests/wifi_sta_iperf/`.
