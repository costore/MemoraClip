# Synthetic Opus upload benchmark

Each run uploads 1,049,600 bytes in 12,800 frames of 16 kHz mono audio lasting 256 seconds. Each frame has a 2-byte little-endian length followed by 80 bytes of Opus data.
Each run uses a new session. The sample’s SHA-256 digest is `5b2e6912590837b5a50f9046956b2eb3271ddf88635bf1ffa23efa5cd17285ce`.
In 40 of 40 runs, the server receipt matched the local file size and digest.
Failed runs count toward the success rate but contribute no bytes or throughput measurements. The [per-run CSV](./rounds.csv) contains only measurements, routes and test phases.

Every host client runs the firmware’s Mbed TLS transport code. The Mac and cloud loopback tests exercise each host’s own network stack. The Mac-to-cloud route crosses the public internet. These tests use no Clip radio, SD card or concurrent BLE connection, so frequency band, RSSI, network join time and control latency do not apply.

The client uses one monotonic clock. Throughput in Mbps is eight times the number of unique audio bytes divided by elapsed microseconds. Steady transfer starts just before the first DATA frame and ends when the server acknowledges durable storage of the last audio file. Total time runs from the DTLS connection request to the FINISH acknowledgment. It includes metadata and bookmarks and excludes sample generation, process startup and subsequent HTTPS checks. First packet measures time from the trigger to the first audio DATA frame. Tail measures time from the last audio DATA frame sent to FINISH. Both intervals overlap other stages.

The window column gives the maximum window size. Transfers start with at most 8 blocks. Pacing is the extra delay per block in microseconds. Values are medians of successful runs. The range spans the minimum and maximum. Retransmission percentage divides total retransmitted DATA frames by all DATA frames sent. RSS is the client process’s peak resident memory.

| Route | Phase | Payload B / window / pacing µs | Success | Steady Mbps | Range | Overall Mbps | Steady ms | Total ms | RTT ms | Retransmit % | RSS KiB |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Mac to cloud | Candidate | 768 / 4 / 0 | 5/5 | 0.882 | 0.865–0.890 | 0.851 | 9522.61 | 9871.37 | 27.30 | 0.000 | 2928 |
| Mac to cloud | Candidate | 1024 / 8 / 0 | 5/5 | 2.145 | 2.071–2.334 | 1.961 | 3913.74 | 4282.15 | 28.43 | 0.000 | 2960 |
| Mac to cloud | Candidate | 1120 / 16 / 0 | 5/5 | 4.454 | 4.319–4.553 | 3.825 | 1885.12 | 2195.35 | 28.11 | 0.000 | 2992 |
| Mac to cloud | Candidate | 1120 / 24 / 0 | 5/5 | 5.598 | 5.249–5.970 | 4.539 | 1499.87 | 1850.04 | 29.75 | 0.000 | 2992 |
| Mac to cloud | Candidate | 1120 / 32 / 0 | 5/5 | 6.356 | 6.153–6.497 | 5.092 | 1321.12 | 1649.18 | 32.69 | 0.000 | 2976 |
| Mac to cloud | Candidate | 1024 / 16 / 150 | 5/5 | 3.859 | 3.697–4.024 | 3.333 | 2175.74 | 2519.57 | 26.89 | 0.000 | 2992 |
| Mac to cloud | Candidate | 1120 / 16 / 200 | 5/5 | 4.005 | 3.980–4.246 | 3.477 | 2096.65 | 2414.89 | 27.62 | 0.000 | 2976 |
| Mac to cloud | Retest | 1120 / 32 / 0 | 5/5 | 6.572 | 6.080–6.593 | 5.188 | 1277.70 | 1618.57 | 31.85 | 0.000 | 2992 |

## Highest median steady throughput among candidates with five successful runs

- Mac to cloud reached 6.356 Mbps with 1120 / 32 / 0.

## Time by stage

All times are in milliseconds. Source reads use an in-memory sample. Writes include encryption and socket transmission. Wait time includes POLL, response waits and timeouts. RTT is the client’s final smoothed estimate of the ACK round trip. Server commit time sums file commits in this session, including metadata and bookmark processing, revalidation and durable storage. This receiver includes the length and SHA-256 checks for the entire session at FINISH and excludes the final transaction that writes the session receipt. Server and client stages overlap.

| Route | Phase | B / window / µs | Handshake | First packet | Tail | Source read | Hash | DTLS write | Wait | Server commit |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Mac to cloud | Candidate | 768 / 4 / 0 | 87.275 | 236.711 | 162.799 | 0.622 | 7.937 | 128.114 | 9468.533 | 21.815 |
| Mac to cloud | Candidate | 1024 / 8 / 0 | 85.250 | 226.960 | 160.196 | 0.394 | 6.641 | 95.553 | 3845.270 | 24.049 |
| Mac to cloud | Candidate | 1120 / 16 / 0 | 81.681 | 225.990 | 152.451 | 0.372 | 7.419 | 78.334 | 1824.237 | 21.222 |
| Mac to cloud | Candidate | 1120 / 24 / 0 | 89.127 | 217.840 | 158.643 | 0.350 | 8.160 | 91.894 | 1428.534 | 21.147 |
| Mac to cloud | Candidate | 1120 / 32 / 0 | 79.791 | 220.632 | 159.957 | 0.389 | 8.444 | 85.937 | 1263.117 | 22.953 |
| Mac to cloud | Candidate | 1024 / 16 / 150 | 86.291 | 226.869 | 152.919 | 0.565 | 3.018 | 98.827 | 1865.211 | 21.969 |
| Mac to cloud | Candidate | 1120 / 16 / 200 | 87.497 | 228.744 | 157.044 | 0.549 | 8.174 | 107.768 | 1727.263 | 22.089 |
| Mac to cloud | Retest | 1120 / 32 / 0 | 88.604 | 222.963 | 154.615 | 0.340 | 8.548 | 88.310 | 1224.179 | 21.127 |
