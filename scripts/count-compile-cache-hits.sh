#!/bin/bash
# Counts Xcode compilation cache hits and misses in an xcodebuild log, and adds
# the counts to the job summary. The build must set
# COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES, which prints one note per
# cached compile job.
#
# Usage: scripts/count-compile-cache-hits.sh <xcodebuild log> <label>
set -euo pipefail

log=$1
label=$2

# The build step didn't run, for example because an earlier step failed.
if [ ! -f "$log" ]; then
  echo "$label: no build log, so no cache hits to count."
  exit 0
fi

# Each cached job prints "note: replay cache hit" or "note: replay cache miss",
# with "(in target ...)" after it for some jobs.
hits=$(grep -ciE '^note: replay cache hit' "$log" || true)
misses=$(grep -ciE '^note: replay cache miss' "$log" || true)
total=$((hits + misses))
if [ "$total" -gt 0 ]; then
  rate=$((hits * 100 / total))
else
  rate=0
fi

line="$label: $hits of $total compile jobs came from the cache ($rate%), $misses missed."
echo "$line"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "$line" >> "$GITHUB_STEP_SUMMARY"
fi
