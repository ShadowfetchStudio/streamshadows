#!/usr/bin/env bash
# Repeatable stream-latency measurement over a modeled uplink. Everything stays on 127.0.0.1.
#
#   ./scripts/measure-uplink-latency.sh [runs] [seconds] [profile] [encoder] [preset] [out-dir]
#
# profile: congested (10 s at 110% of the stream bitrate, then 5 s at 60%), steady (no pacing), or slowPeer (healthy receiver beside a throttled peer)
# encoder: h264_videotoolbox or libx264. Writes one JSON report per run and prints a summary line each.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
runs="${1:-3}"; seconds="${2:-90}"; profile="${3:-congested}"; encoder="${4:-h264_videotoolbox}"
preset="${5:-1080p30}"; out="${6:-$PWD/.build/uplink-latency}"
if [[ ! "$runs" =~ ^[1-9][0-9]*$ ]]; then
    echo "Run count must be a positive integer." >&2
    exit 2
fi
mkdir -p "$out"
for run in $(seq 1 "$runs"); do
    report="$out/${encoder}-${preset}-${profile}-${run}.json"
    log="$out/${encoder}-${preset}-${profile}-${run}.log"
    if ! STREAMSHADOWS_UPLINK=1 STREAMSHADOWS_UPLINK_SECONDS="$seconds" STREAMSHADOWS_UPLINK_PROFILE="$profile" \
        STREAMSHADOWS_UPLINK_ENCODER="$encoder" STREAMSHADOWS_UPLINK_PRESET="$preset" STREAMSHADOWS_UPLINK_REPORT="$report" \
        swift test -c release --filter UplinkLatencyTests >"$log" 2>&1; then
        cat "$log" >&2
        exit 1
    fi
    # A skipped benchmark also exits zero from XCTest. Require a summary from this run.
    grep -E '^UPLINK (h264_videotoolbox|libx264) ' "$log"
done
