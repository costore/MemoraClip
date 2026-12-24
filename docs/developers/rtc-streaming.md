---
description: "Clip 1.1 records offline and delivers completed audio over Wi-Fi DTLS. Live audio is unavailable."
---

# Live audio support

Clip 1.1 reports `live=false` in `AT+UP?`. Requests for RTC streaming
are rejected. Clients should hide the live preview and use the recording
state and elapsed time for feedback. Neither samples nor waveform data
are sent over BLE. There is no plain UDP endpoint.

Use [recording controls](../guide/recording.md) to finish a session,
then [upload over DTLS](../protocol/udp.md). Recording and upload
are mutually exclusive. A paused recording still owns the recorder.

A future live mode would require a separate Wi-Fi DTLS capability and
end-to-end latency and loss measurements. Completed-file throughput
does not establish live performance.
