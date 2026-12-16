#!/usr/bin/env bash
# Run the fault-injection soak (FaultSoakTests) against local receivers only.
#
#   ./scripts/fault-soak.sh <seconds> [outputs: 1|2] [encoder: vt|x264]
#
#   ./scripts/fault-soak.sh 1800 2 vt     # 30 minutes, two destinations
#   ./scripts/fault-soak.sh 3600 1 vt     # 1 hour, one destination
#   ./scripts/fault-soak.sh 28800 2 vt    # 8 hours
#
# Runs at low priority. Build output goes to STREAMSHADOWS_BUILD_DIR (default .build).
# Media, soak-events.log and soak-metrics.csv go to ss-fault-soak-* under
# STREAMSHADOWS_TEST_DIRECTORY (default: the system temporary folder).
# Run one soak at a time, away from other media tests and builds.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
seconds="${1:?Usage: $0 <seconds> [1|2] [vt|x264]}"
outputs="${2:-1}"
encoder="${3:-vt}"
[[ "$outputs" == 1 || "$outputs" == 2 ]] || { echo "outputs must be 1 or 2" >&2; exit 2; }
[[ "$encoder" == vt || "$encoder" == x264 ]] || { echo "encoder must be vt or x264" >&2; exit 2; }
command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || { echo "ffmpeg and ffprobe must be on PATH" >&2; exit 1; }

echo "Fault soak: ${seconds} s, ${outputs} output(s), ${encoder}. Started $(date -u +%FT%TZ); $(uptime)"
STREAMSHADOWS_FAULT_SOAK_SECONDS="$seconds" \
STREAMSHADOWS_FAULT_SOAK_OUTPUTS="$outputs" \
STREAMSHADOWS_FAULT_SOAK_ENCODER="$encoder" \
    nice -n 10 swift test -c release --scratch-path "${STREAMSHADOWS_BUILD_DIR:-.build}" \
    --filter 'FaultSoakTests/testStreamSurvivesInjectedNetworkFaults'
echo "Finished $(date -u +%FT%TZ); $(uptime)"
