#!/usr/bin/env python3
"""Build a sanitized, deterministic Opus benchmark report from remote_sample.py."""
import argparse
import csv
import json
from collections import defaultdict
from pathlib import Path
import re
from statistics import median

SIZE = 12800 * 82
FIELDS = ("round", "payload", "window", "pacing_us", "result", "new_bytes", "resumed",
          "handshake_us", "first_us", "stable_us", "tail_us", "total_us", "sent", "retransmits",
          "polls", "timeouts", "source_us", "hash_us", "write_us", "wait_us", "rtt_us", "peak_kib",
          "backpressure", "persist_us")
ROUTES = {"lan": "Mac loopback", "remote": "Cloud host loopback", "wan": "Mac to cloud"}
PHASES = {"before": "Before fix", "candidate": "Candidate", "retest": "Retest"}
METRICS = ("stable_mbps", "total_mbps", "retransmit_pct")
REQUIRED = {"round", "payload", "window", "pacing_us", "result", "new_bytes"}


def read_run(phase, path):
    lines = Path(path).read_text().strip().splitlines()
    matches = [m for line in lines if (m := re.fullmatch(
        r"Synthetic host: (lan|remote|wan) SHA256 ([0-9a-f]{64})", line))]
    if len(matches) != 1 or lines[-1] != "test binding revoked: PASS":
        raise ValueError("Require one synthetic Opus run with verified revocation")
    route, sha = matches[0].groups()
    data = []
    for line in lines:
        if not line.startswith("{"):
            continue
        result = json.loads(line)
        if not isinstance(result, dict) or not REQUIRED.issubset(result):
            raise ValueError("Incomplete benchmark result")
        row = {k: result[k] for k in FIELDS if k in result}
        if any(type(n) is not int for n in row.values()):
            raise ValueError("Only integer measurements are allowed")
        if not (256 <= row["payload"] <= 1120 and 1 <= row["window"] <= 32
                and 0 <= row["pacing_us"] <= 10000 and row["result"] in (0, -1)):
            raise ValueError("Bad configuration or result")
        if row["result"] == 0:
            if (len(row) != len(FIELDS) or min(row.values()) < 0 or row["new_bytes"] != SIZE
                    or row["resumed"] or row["stable_us"] <= 0 or row["sent"] <= 0
                    or row["stable_us"] > row["total_us"] or row["retransmits"] > row["sent"]):
                raise ValueError("Bad time, incomplete or duplicate receipt")
            row.update(stable_mbps=SIZE * 8 / row["stable_us"], total_mbps=SIZE * 8 / row["total_us"],
                       retransmit_pct=100 * row["retransmits"] / row["sent"])
        elif row["new_bytes"] or row.keys() != REQUIRED:
            raise ValueError("Cannot credit bytes or measurements from a failed upload")
        row.update(route=route, phase=phase)
        data.append(row)
    if not data:
        raise ValueError("Empty benchmark")
    return sha, data


def summarize(runs, *, legacy=False, selected=None):
    by_config = defaultdict(list)
    rows, sample = [], None
    for phase, path in runs:
        if phase not in PHASES:
            raise ValueError("Bad phase")
        sha, data = read_run(phase, path)
        if sample and sha != sample:
            raise ValueError("Cannot compare different audio")
        sample = sha
        for row in data:
            rows.append(row)
            by_config[(row["route"], phase, row["payload"], row["window"], row["pacing_us"])].append(row)
    if not rows:
        raise ValueError("Require at least one benchmark")
    lines = [
        "# Synthetic Opus upload benchmark", "",
        f"Each run uploads {SIZE:,} bytes in 12,800 frames of 16 kHz mono audio lasting 256 seconds. "
        "Each frame has a 2-byte little-endian length followed by 80 bytes of Opus data.",
        f"Each run uses a new session. The sample’s SHA-256 digest is `{sample}`.",
        f"In {sum(r['result'] == 0 for r in rows)} of {len(rows)} runs, the server receipt matched "
        "the local file size and digest.",
        "Failed runs count toward the success rate but contribute no bytes or throughput measurements. "
        "The [per-run CSV](./rounds.csv) contains only measurements, routes and test phases.", "",
        "Every host client runs the firmware’s Mbed TLS transport code. The Mac and cloud loopback "
        "tests exercise each host’s own network stack. The Mac-to-cloud route crosses the public internet. "
        "These tests use no Clip radio, SD card or concurrent BLE connection, so frequency band, RSSI, "
        "network join time and control latency do not apply.", "",
        "The client uses one monotonic clock. Throughput in Mbps is eight times the number of unique "
        "audio bytes divided by elapsed microseconds. "
        "Steady transfer starts just before the first DATA frame and ends when the server acknowledges "
        "durable storage of the last audio file. "
        "Total time runs from the DTLS connection request to the FINISH acknowledgment. It includes "
        "metadata and bookmarks and excludes sample generation, process startup and subsequent TLS checks. "
        "First packet measures time from the trigger to the first audio DATA frame. Tail measures time "
        "from the last audio DATA frame sent to FINISH. Both intervals overlap other stages.", "",
        "The window column gives the maximum window size. Transfers start with at most 8 blocks. "
        "Pacing is the extra delay per block in microseconds. Values are medians of successful runs. "
        "The range spans the minimum and maximum. Retransmission percentage divides total retransmitted "
        "DATA frames by all DATA frames sent. RSS is the client process’s peak resident memory.", "",
        "| Route | Phase | Payload B / window / pacing µs | Success | Steady Mbps | Range | Overall Mbps "
        "| Steady ms | Total ms | RTT ms | Retransmit % | RSS KiB |",
        "|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|"
    ]
    details = []
    winners = {}
    for (route, phase, block, window, pace), group in by_config.items():
        if sorted(row["round"] for row in group) != list(range(1, 6)):
            raise ValueError("Require five distinct rounds for each configuration")
        valid = [row for row in group if row["result"] == 0]
        label = f"{block} / {window} / {pace}"
        prefix = f"| {ROUTES[route]} | {PHASES[phase]} | {label} |"
        if not valid:
            lines.append(prefix + " 0/5 |" + " — |" * 8)
            continue
        stable = [row["stable_mbps"] for row in valid]
        mid = median(stable)
        if phase == "candidate" and len(valid) == 5 and mid > winners.get(route, (0, ""))[0]:
            winners[route] = (mid, label)
            if selected is not None:
                selected[route] = f"{block},{window},{pace}"
        retrans = 100 * sum(r["retransmits"] for r in valid) / sum(r["sent"] for r in valid)

        def midpoint(field):
            return median(r[field] for r in valid)

        def ms(key):
            return midpoint(key + "_us") / 1000

        lines.append(prefix + f" {len(valid)}/5 | {mid:.3f} | {min(stable):.3f}–{max(stable):.3f} | "
                     f"{midpoint('total_mbps'):.3f} | {ms('stable'):.2f} | {ms('total'):.2f} | {ms('rtt'):.2f} | "
                     f"{retrans:.3f} | {max(r['peak_kib'] for r in valid)} |")
        details.append(prefix + "".join(f" {ms(k):.3f} |" for k in
                                          ("handshake", "first", "tail", "source", "hash", "write", "wait", "persist")))
    lines += ["", "## Highest median steady throughput among candidates with five successful runs", ""]
    for route, (speed, label) in winners.items():
        lines.append(f"- {ROUTES[route]} reached {speed:.3f} Mbps with {label}.")
    timing = ("The original receiver measured file commits and excluded FINISH. " if legacy else
              "This receiver includes the length and SHA-256 checks for the entire session at FINISH "
              "and excludes the final transaction that writes the session receipt. ")
    lines += ["", "## Time by stage", "",
              "All times are in milliseconds. Source reads use an in-memory sample. Writes include "
              "encryption and socket transmission. Wait time includes POLL, response waits and timeouts. "
              "RTT is the client’s final smoothed estimate of the ACK round trip. Server commit time "
              "sums file commits in this session, including metadata and bookmark processing, "
              "revalidation and durable storage. " + timing +
              "Server and client stages overlap.", "",
              "| Route | Phase | B / window / µs | Handshake | First packet | Tail | Source read | Hash "
              "| DTLS write | Wait | Server commit |",
              "|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|", *details]
    return rows, "\n".join(lines) + "\n"


def select_candidate(path):
    selected = {}
    summarize([("candidate", path)], selected=selected)
    if not selected:
        raise ValueError("No configuration completed all five rounds")
    return next(iter(selected.values()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--run", action="append", nargs=2, metavar=("PHASE", "LOG"))
    mode.add_argument("--select", type=Path, metavar="LOG", help="Print the best eligible config for --retest")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--legacy", action="store_true", help="Describe pre-manifest service timings")
    args = parser.parse_args()
    if args.select:
        print(select_candidate(args.select))
        raise SystemExit(0)
    if args.out is None:
        parser.error("--out is required with --run")
    rows, markdown = summarize(args.run, legacy=args.legacy)
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "BENCHMARK.md").write_text(markdown)
    with (args.out / "rounds.csv").open("w", newline="") as out:
        csvout = csv.DictWriter(out, fieldnames=("route", "phase", *FIELDS, *METRICS), lineterminator="\n")
        csvout.writeheader()
        for row in rows:
            csvout.writerow({k: f"{v:.6f}" if k in METRICS else v for k, v in row.items()})
