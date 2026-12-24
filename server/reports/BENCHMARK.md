# Synthetic Opus upload benchmark

Each run uploads 1,049,600 bytes in 12,800 frames of 16 kHz mono audio lasting 256 seconds. Each frame has a 2-byte little-endian length followed by 80 bytes of Opus data.
Each run uses a new session. The sample’s SHA-256 digest is `5b2e6912590837b5a50f9046956b2eb3271ddf88635bf1ffa23efa5cd17285ce`.
In 187 of 190 runs, the server receipt matched the local file size and digest.
Failed runs count toward the success rate but contribute no bytes or throughput measurements. The [per-run CSV](./rounds.csv) contains only measurements, routes and test phases.

Every host client runs the firmware’s Mbed TLS transport code. The Mac and cloud loopback tests exercise each host’s own network stack. The Mac-to-cloud route crosses the public internet. These tests use no Clip radio, SD card or concurrent BLE connection, so frequency band, RSSI, network join time and control latency do not apply.

The client uses one monotonic clock. Throughput in Mbps is eight times the number of unique audio bytes divided by elapsed microseconds. Steady transfer starts just before the first DATA frame and ends when the server acknowledges durable storage of the last audio file. Total time runs from the DTLS connection request to the FINISH acknowledgment. It includes metadata and bookmarks and excludes sample generation, process startup and subsequent HTTPS checks. First packet measures time from the trigger to the first audio DATA frame. Tail measures time from the last audio DATA frame sent to FINISH. Both intervals overlap other stages.

The window column gives the maximum window size. Transfers start with at most 8 blocks. Pacing is the extra delay per block in microseconds. Values are medians of successful runs. The range spans the minimum and maximum. Retransmission percentage divides total retransmitted DATA frames by all DATA frames sent. RSS is the client process’s peak resident memory.

| Route | Phase | Payload B / window / pacing µs | Success | Steady Mbps | Range | Overall Mbps | Steady ms | Total ms | RTT ms | Retransmit % | RSS KiB |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Mac loopback | Before fix | 768 / 4 / 0 | 5/5 | 31.570 | 30.373–32.492 | 24.207 | 265.98 | 346.87 | 0.65 | 0.000 | 2976 |
| Mac loopback | Before fix | 1024 / 8 / 0 | 5/5 | 43.444 | 41.190–43.920 | 31.254 | 193.28 | 268.67 | 1.62 | 0.000 | 2992 |
| Mac loopback | Before fix | 1120 / 16 / 0 | 3/5 | 48.160 | 46.300–48.219 | 33.617 | 174.35 | 249.78 | 2.22 | 0.000 | 2976 |
| Mac loopback | Before fix | 1120 / 24 / 0 | 5/5 | 50.282 | 48.798–51.000 | 33.659 | 167.00 | 249.47 | 3.09 | 0.000 | 2976 |
| Mac loopback | Before fix | 1120 / 32 / 0 | 5/5 | 51.783 | 50.614–53.179 | 33.933 | 162.15 | 247.45 | 4.07 | 0.000 | 2976 |
| Mac loopback | Before fix | 1024 / 16 / 150 | 5/5 | 22.392 | 22.154–22.557 | 18.618 | 375.00 | 451.01 | 1.90 | 0.000 | 2992 |
| Mac loopback | Before fix | 1120 / 16 / 200 | 5/5 | 20.340 | 20.089–20.532 | 17.154 | 412.82 | 489.50 | 2.27 | 0.000 | 2976 |
| Mac loopback | Candidate | 768 / 4 / 0 | 5/5 | 38.278 | 29.050–44.298 | 27.143 | 219.36 | 309.36 | 0.47 | 0.000 | 2976 |
| Mac loopback | Candidate | 1024 / 8 / 0 | 5/5 | 48.766 | 37.982–55.720 | 34.725 | 172.19 | 241.81 | 1.27 | 0.000 | 2976 |
| Mac loopback | Candidate | 1120 / 16 / 0 | 5/5 | 46.135 | 41.793–60.610 | 31.423 | 182.00 | 267.22 | 2.22 | 0.000 | 2976 |
| Mac loopback | Candidate | 1120 / 24 / 0 | 5/5 | 47.851 | 45.594–64.630 | 32.764 | 175.48 | 256.28 | 2.91 | 0.000 | 2976 |
| Mac loopback | Candidate | 1120 / 32 / 0 | 5/5 | 51.447 | 44.070–57.090 | 36.094 | 163.21 | 232.63 | 3.37 | 0.000 | 2976 |
| Mac loopback | Candidate | 1024 / 16 / 150 | 5/5 | 23.396 | 22.789–23.888 | 19.423 | 358.89 | 432.31 | 1.69 | 0.000 | 2976 |
| Mac loopback | Candidate | 1120 / 16 / 200 | 5/5 | 21.000 | 19.849–21.958 | 17.545 | 399.85 | 478.59 | 1.79 | 0.000 | 2992 |
| Mac loopback | Retest | 1120 / 32 / 0 | 5/5 | 51.476 | 49.959–54.176 | 34.884 | 163.12 | 240.71 | 4.13 | 0.000 | 2960 |
| Cloud host loopback | Before fix | 768 / 4 / 0 | 5/5 | 38.563 | 31.436–41.823 | 33.583 | 217.75 | 250.03 | 0.38 | 0.000 | 5132 |
| Cloud host loopback | Before fix | 1024 / 8 / 0 | 4/5 | 50.589 | 49.076–51.835 | 42.521 | 165.99 | 197.51 | 0.74 | 0.000 | 5132 |
| Cloud host loopback | Before fix | 1120 / 16 / 0 | 5/5 | 56.063 | 47.918–57.599 | 45.479 | 149.77 | 184.63 | 0.95 | 0.000 | 5132 |
| Cloud host loopback | Before fix | 1120 / 24 / 0 | 5/5 | 54.485 | 47.924–61.347 | 45.249 | 154.11 | 185.57 | 1.42 | 0.000 | 5132 |
| Cloud host loopback | Before fix | 1120 / 32 / 0 | 5/5 | 57.004 | 53.085–61.153 | 46.956 | 147.30 | 178.82 | 1.79 | 0.000 | 5132 |
| Cloud host loopback | Before fix | 1024 / 16 / 150 | 5/5 | 21.135 | 20.394–21.688 | 19.696 | 397.30 | 426.33 | 0.96 | 0.000 | 5132 |
| Cloud host loopback | Before fix | 1120 / 16 / 200 | 5/5 | 20.264 | 20.098–20.764 | 18.799 | 414.37 | 446.65 | 1.01 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 768 / 4 / 0 | 5/5 | 38.437 | 30.746–38.859 | 33.782 | 218.46 | 248.56 | 0.32 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 1024 / 8 / 0 | 5/5 | 50.344 | 41.071–52.326 | 42.227 | 166.79 | 198.85 | 0.72 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 1120 / 16 / 0 | 5/5 | 58.229 | 47.268–60.607 | 48.064 | 144.20 | 174.70 | 0.98 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 1120 / 24 / 0 | 5/5 | 59.065 | 51.604–60.192 | 48.419 | 142.16 | 173.42 | 1.33 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 1120 / 32 / 0 | 5/5 | 59.834 | 48.787–63.818 | 49.193 | 140.33 | 170.69 | 1.72 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 1024 / 16 / 150 | 5/5 | 20.761 | 19.983–21.480 | 19.136 | 404.46 | 438.80 | 0.89 | 0.000 | 4988 |
| Cloud host loopback | Candidate | 1120 / 16 / 200 | 5/5 | 20.361 | 19.565–20.495 | 18.893 | 412.39 | 444.43 | 1.00 | 0.000 | 4988 |
| Cloud host loopback | Retest | 1120 / 32 / 0 | 5/5 | 58.756 | 51.567–60.686 | 47.091 | 142.91 | 178.31 | 1.72 | 0.000 | 4988 |
| Mac to cloud | Candidate | 768 / 4 / 0 | 5/5 | 0.792 | 0.773–0.835 | 0.763 | 10602.91 | 11008.32 | 29.33 | 0.000 | 2960 |
| Mac to cloud | Candidate | 1024 / 8 / 0 | 5/5 | 1.855 | 1.751–2.024 | 1.711 | 4525.62 | 4907.89 | 32.92 | 0.000 | 2976 |
| Mac to cloud | Candidate | 1120 / 16 / 0 | 5/5 | 3.839 | 3.615–3.935 | 3.297 | 2187.16 | 2546.97 | 35.38 | 0.000 | 2976 |
| Mac to cloud | Candidate | 1120 / 24 / 0 | 5/5 | 4.862 | 4.706–5.272 | 3.992 | 1727.16 | 2103.44 | 34.19 | 0.000 | 2992 |
| Mac to cloud | Candidate | 1120 / 32 / 0 | 5/5 | 5.144 | 5.038–5.697 | 4.232 | 1632.47 | 1984.27 | 40.10 | 0.000 | 2992 |
| Mac to cloud | Candidate | 1024 / 16 / 150 | 5/5 | 3.417 | 2.520–3.465 | 2.976 | 2457.05 | 2821.64 | 32.79 | 0.000 | 2992 |
| Mac to cloud | Candidate | 1120 / 16 / 200 | 5/5 | 3.733 | 3.460–3.804 | 3.190 | 2249.40 | 2632.11 | 29.45 | 0.000 | 2992 |
| Mac to cloud | Retest | 1120 / 32 / 0 | 5/5 | 5.659 | 5.339–6.344 | 4.541 | 1483.88 | 1849.01 | 35.35 | 0.000 | 2992 |

## Highest median steady throughput among candidates with five successful runs

- Mac loopback reached 51.447 Mbps with 1120 / 32 / 0.
- Cloud host loopback reached 59.834 Mbps with 1120 / 32 / 0.
- Mac to cloud reached 5.144 Mbps with 1120 / 32 / 0.

## Time by stage

All times are in milliseconds. Source reads use an in-memory sample. Writes include encryption and socket transmission. Wait time includes POLL, response waits and timeouts. RTT is the client’s final smoothed estimate of the ACK round trip. Server commit time sums file commits in this session, including metadata and bookmark processing, revalidation and durable storage. The original receiver measured file commits and excluded FINISH. Server and client stages overlap.

| Route | Phase | B / window / µs | Handshake | First packet | Tail | Source read | Hash | DTLS write | Wait | Server commit |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Mac loopback | Before fix | 768 / 4 / 0 | 1.859 | 49.080 | 42.958 | 0.183 | 3.999 | 38.027 | 237.474 | 38.392 |
| Mac loopback | Before fix | 1024 / 8 / 0 | 1.812 | 47.568 | 39.980 | 0.151 | 4.464 | 34.229 | 168.844 | 35.508 |
| Mac loopback | Before fix | 1120 / 16 / 0 | 1.971 | 39.769 | 36.530 | 0.117 | 4.148 | 33.616 | 151.853 | 36.455 |
| Mac loopback | Before fix | 1120 / 24 / 0 | 2.088 | 44.817 | 43.125 | 0.135 | 4.684 | 32.131 | 144.260 | 37.479 |
| Mac loopback | Before fix | 1120 / 32 / 0 | 1.885 | 50.471 | 41.979 | 0.107 | 3.202 | 31.730 | 141.053 | 36.001 |
| Mac loopback | Before fix | 1024 / 16 / 150 | 2.007 | 47.095 | 40.223 | 0.200 | 4.231 | 30.130 | 161.205 | 35.288 |
| Mac loopback | Before fix | 1120 / 16 / 200 | 2.068 | 46.782 | 39.863 | 0.172 | 3.180 | 31.197 | 157.315 | 35.549 |
| Mac loopback | Candidate | 768 / 4 / 0 | 1.984 | 49.305 | 36.482 | 0.211 | 6.462 | 51.898 | 191.327 | 30.064 |
| Mac loopback | Candidate | 1024 / 8 / 0 | 2.004 | 45.631 | 42.105 | 0.181 | 6.144 | 45.657 | 136.495 | 33.919 |
| Mac loopback | Candidate | 1120 / 16 / 0 | 2.114 | 50.307 | 38.349 | 0.183 | 6.122 | 47.435 | 154.655 | 39.041 |
| Mac loopback | Candidate | 1120 / 24 / 0 | 1.769 | 48.868 | 42.983 | 0.200 | 7.683 | 49.422 | 129.496 | 33.612 |
| Mac loopback | Candidate | 1120 / 32 / 0 | 2.017 | 45.570 | 41.281 | 0.181 | 6.180 | 47.515 | 125.817 | 34.051 |
| Mac loopback | Candidate | 1024 / 16 / 150 | 1.831 | 46.814 | 41.202 | 0.229 | 6.075 | 30.536 | 144.753 | 35.252 |
| Mac loopback | Candidate | 1120 / 16 / 200 | 1.963 | 49.697 | 43.115 | 0.268 | 5.484 | 43.035 | 123.325 | 36.489 |
| Mac loopback | Retest | 1120 / 32 / 0 | 2.228 | 44.949 | 44.023 | 0.160 | 2.964 | 28.647 | 143.665 | 36.211 |
| Cloud host loopback | Before fix | 768 / 4 / 0 | 1.139 | 22.592 | 17.986 | 0.463 | 5.257 | 97.708 | 126.262 | 18.507 |
| Cloud host loopback | Before fix | 1024 / 8 / 0 | 1.104 | 21.912 | 17.406 | 0.402 | 5.638 | 84.557 | 88.022 | 16.122 |
| Cloud host loopback | Before fix | 1120 / 16 / 0 | 1.269 | 24.114 | 18.131 | 0.387 | 5.530 | 85.560 | 70.992 | 16.694 |
| Cloud host loopback | Before fix | 1120 / 24 / 0 | 1.270 | 22.522 | 17.956 | 0.391 | 5.385 | 91.904 | 68.610 | 17.141 |
| Cloud host loopback | Before fix | 1120 / 32 / 0 | 1.119 | 22.674 | 17.617 | 0.379 | 5.361 | 87.930 | 65.467 | 16.947 |
| Cloud host loopback | Before fix | 1024 / 16 / 150 | 1.179 | 20.950 | 19.238 | 0.458 | 5.305 | 91.467 | 81.770 | 17.381 |
| Cloud host loopback | Before fix | 1120 / 16 / 200 | 1.150 | 23.930 | 18.147 | 0.450 | 6.227 | 89.656 | 73.741 | 17.038 |
| Cloud host loopback | Candidate | 768 / 4 / 0 | 1.197 | 21.733 | 18.173 | 0.473 | 5.532 | 91.952 | 133.587 | 15.965 |
| Cloud host loopback | Candidate | 1024 / 8 / 0 | 1.119 | 21.662 | 16.186 | 0.410 | 5.531 | 85.459 | 87.003 | 16.667 |
| Cloud host loopback | Candidate | 1120 / 16 / 0 | 1.214 | 21.743 | 18.160 | 0.361 | 5.318 | 75.902 | 71.643 | 16.985 |
| Cloud host loopback | Candidate | 1120 / 24 / 0 | 1.201 | 21.496 | 18.194 | 0.354 | 5.222 | 81.349 | 66.307 | 17.539 |
| Cloud host loopback | Candidate | 1120 / 32 / 0 | 1.181 | 21.734 | 17.331 | 0.326 | 5.237 | 82.869 | 64.658 | 16.405 |
| Cloud host loopback | Candidate | 1024 / 16 / 150 | 1.320 | 24.422 | 18.337 | 0.470 | 5.382 | 96.288 | 79.841 | 18.246 |
| Cloud host loopback | Candidate | 1120 / 16 / 200 | 1.139 | 24.496 | 17.695 | 0.457 | 5.194 | 89.955 | 75.295 | 17.589 |
| Cloud host loopback | Retest | 1120 / 32 / 0 | 1.129 | 22.429 | 18.229 | 0.410 | 5.598 | 81.598 | 66.977 | 18.080 |
| Mac to cloud | Candidate | 768 / 4 / 0 | 115.126 | 279.542 | 163.576 | 0.837 | 8.187 | 124.990 | 10508.110 | 18.524 |
| Mac to cloud | Candidate | 1024 / 8 / 0 | 103.092 | 246.221 | 166.122 | 0.389 | 3.317 | 100.042 | 4461.431 | 18.096 |
| Mac to cloud | Candidate | 1120 / 16 / 0 | 106.394 | 261.844 | 161.333 | 0.408 | 8.688 | 90.137 | 2149.228 | 17.719 |
| Mac to cloud | Candidate | 1120 / 24 / 0 | 124.981 | 289.752 | 184.254 | 0.477 | 8.353 | 77.723 | 1685.863 | 18.130 |
| Mac to cloud | Candidate | 1120 / 32 / 0 | 100.895 | 252.854 | 185.244 | 0.376 | 7.394 | 96.718 | 1563.376 | 20.298 |
| Mac to cloud | Candidate | 1024 / 16 / 150 | 108.933 | 254.762 | 183.554 | 0.598 | 9.040 | 89.249 | 2184.054 | 17.811 |
| Mac to cloud | Candidate | 1120 / 16 / 200 | 99.339 | 267.074 | 168.466 | 0.591 | 10.611 | 114.870 | 1913.410 | 18.089 |
| Mac to cloud | Retest | 1120 / 32 / 0 | 93.150 | 234.122 | 173.620 | 0.329 | 7.660 | 93.269 | 1421.488 | 18.031 |
