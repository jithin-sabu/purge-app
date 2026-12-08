#!/bin/bash
# Reads Xcode's compilation cache count from an xcodebuild log, and adds it to
# the job summary. xcodebuild prints the count once per build, after
# "CompilationCacheMetrics", as "note: <hits> hits / <total> cacheable tasks".
# A log with more than one build gets the counts added up.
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

read -r hits total < <(
  grep -E '^note: [0-9]+ hits / [0-9]+ cacheable tasks' "$log" |
    awk '{ hits += $2; total += $5 } END { print hits + 0, total + 0 }'
)
misses=$((total - hits))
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
