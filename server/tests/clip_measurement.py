"""Account for a single authorized, completed Clip trial. No data plane access."""
import re
import time

from compare_session import components, receipts


def unsigned(value):
    return type(value) is int and value >= 0


def idle(bound):
    return (bound.get("paired") is True and bound.get("recording") is False
            and bound.get("state") == "IDLE" and bound.get("active") is False)


def wait_first(bound, api, timeout):
    """Observe only TLS after the initial BLE check releases the radio."""
    if (not idle(bound) or bound.get("auto") is not True or bound.get("queued") != 0
            or bound.get("count") != 0 or type(timeout) is not int or not 1 <= timeout <= 480):
        raise RuntimeError("Requires an idle paired Clip, automatic mode and an empty test queue")
    if api("list", device=bound["device"], limit=2) != []:
        raise RuntimeError("Requires an empty test receipt history")
    print("READY: BLE released. Waiting for the first authorized sample over TLS.", flush=True)
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        time.sleep(min(2, max(0, end - time.monotonic())))
        page = api("list", device=bound["device"], limit=2)
        if page == []:
            continue
        if not isinstance(page, list) or len(page) != 1 or not isinstance(page[0], dict):
            raise RuntimeError("Expected one new test receipt")
        sid = page[0].get("session")
        components(sid)
        return sid
    raise RuntimeError("No receipt within the observation period")


def measurement(bound, api, sid):
    """Use the Clip's monotonic clock, never the duration of the TLS poll."""
    components(sid)
    total = bound.get("total")
    if (not idle(bound) or bound.get("phase") != "complete" or bound.get("reason") != ""
            or bound.get("persisted") is not True or bound.get("session") != sid
            or not unsigned(total) or not total or bound.get("done") != total):
        raise RuntimeError("The last Clip operation does not confirm this completed recording")
    device = bound["device"]
    latest = api("list", device=device, limit=1)
    if not isinstance(latest, list) or len(latest) != 1 or not isinstance(latest[0], dict):
        raise RuntimeError("No current server receipt")
    summary = latest[0]
    files, marks = summary.get("files"), summary.get("marks")
    if (summary.get("session") != sid or summary.get("audio_bytes") != total
            or not unsigned(files) or not 1 <= files <= 9999 or type(marks) is not bool
            or not unsigned(summary.get("persist_us"))):
        raise RuntimeError("Latest server receipt and device session differ")
    rows = receipts(api, device, sid)
    names = ["session.json"] + [f"{i:04d}.opus" for i in range(1, files+1)]
    if marks:
        names.append("marks.bin")
    if ([row.get("file") for row in rows] != names
            or any(not unsigned(row.get("bytes")) or not row["bytes"]
                   or not re.fullmatch("[0-9a-f]{64}", row.get("sha256", "")) for row in rows)
            or sum(r["bytes"] for r in rows[1:files+1]) != total):
        raise RuntimeError("File receipt set or audio byte count mismatch")
    m = bound["metrics"]
    required = ("new_bytes", "stable_ms", "elapsed_ms", "sent", "retransmits")
    if not all(unsigned(m.get(k)) for k in required):
        raise RuntimeError("Missing or invalid device counters")
    fresh, stable, elapsed = m["new_bytes"], m["stable_ms"], m["elapsed_ms"]
    if (not 0 < fresh <= total or not 0 < stable <= elapsed or not m["sent"]
            or m["retransmits"] > m["sent"]
            or "resumed" in m and (not unsigned(m["resumed"]) or fresh + m["resumed"] != total)):
        raise RuntimeError("No valid rate for a duplicate or inconsistent trial")
    # 1.1.x keeps radio setup times for the whole batch, but resets the
    # per-recording timer after each commit. A later item can finish before
    # even the measured join interval. It cannot represent a cold start.
    setup = ("join_ms", "handshake_ms", "first_ms")
    if any(k in m and not unsigned(m[k]) for k in setup):
        raise RuntimeError("Invalid setup timing")
    reused = all(k in m for k in setup) and m["first_ms"] < m["join_ms"] + m["handshake_ms"]
    recording_mbps = 8*fresh/elapsed/1000
    # Never pass through untrusted fields, identifiers, or access credentials.
    return dict(audio_bytes=total, new_bytes=fresh, resumed=total-fresh,
                files=files, marks=marks, persist_us=summary["persist_us"],
                stable_ms=stable, elapsed_ms=elapsed,
                stable_mbps=8*fresh/stable/1000, recording_mbps=recording_mbps,
                total_mbps=None if reused else recording_mbps,
                setup_excluded=reused,
                retransmit_pct=100*m["retransmits"]/m["sent"]), rows
