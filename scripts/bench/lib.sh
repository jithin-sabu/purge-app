T=$RUNNER_TEMP; S0=$(date +%s); mkdir -p "$T/out"
elapsed() { echo $(( $(date +%s) - S0 )); }
topstart() { top -l 0 -s 5 -n 6 -o cpu -stats pid,command,cpu,time,mem > "$T/top-$1.txt" 2>&1 & TOP=$!; }
topstop() { kill $TOP 2>/dev/null; echo "BENCH idle $1: $(grep '^CPU usage' "$T/top-$1.txt" | sed -E 's/.*, ([0-9]+)[0-9.]*% idle.*/\1/' | tr '\n' ' ')"; grep '^PhysMem' "$T/top-$1.txt" | sort | uniq | awk 'NR%8==1' | cut -c1-90; sysctl -n vm.swapusage; }
PRISTINE=$T/pristine-cache
build() { # id, settings...
  local id=$1; shift
  [ -d "$PRISTINE" ] || cp -cR "$DERIVED_DATA/CompilationCache.noindex" "$PRISTINE"
  rm -rf "$DERIVED_DATA"; mkdir -p "$DERIVED_DATA"
  [ "${CACHING:-YES}" = YES ] && cp -cR "$PRISTINE" "$DERIVED_DATA/CompilationCache.noindex"
  topstart "build-$id"; local s=$(date +%s)
  scripts/bench/orig.sh "$T/build-$id.log" build-for-testing -showBuildTimingSummary "$@" > "$T/build-$id.out" 2>&1; local st=$?
  echo "BENCH build $id: $(( $(date +%s) - s ))s exit $st   $(grep -E 'hits / ' "$T/build-$id.log" | tr '\n' ' ')"
  [ $st -ne 0 ] && tail -30 "$T/build-$id.out"
  topstop "build-$id"
  sed -n '/Build Timing Summary/,$p' "$T/build-$id.log" | grep task | sort -t'|' -k2 | head -24
  du -sh "$DERIVED_DATA/Build/Products" | cut -f1
  return $st
}
counts() { # dir
  for r in "$1"/*.xcresult; do
    b=$(basename "$r" .xcresult)
    xcrun xcresulttool get test-results summary --path "$r" --compact > "$T/s.json"
    python3 - "$T/s.json" "$b" <<'P'
import json,sys
d=json.load(open(sys.argv[1])); print("BENCH count",sys.argv[2],d.get("result"),"total",d.get("totalTestCount"),"pass",d.get("passedTests"),"fail",d.get("failedTests"),"skip",d.get("skippedTests"),"secs",round(d.get("finishTime",0)-d.get("startTime",0)))
for f in d.get("testFailures",[])[:12]: print("   FAIL",f.get("testIdentifierString"),(f.get("failureText")or"")[:240])
P
  done
}
tests() { # id n isolate
  local id=$1 n=$2 iso=${3:-}; local dir=$T/res-$id; rm -rf "$dir"; mkdir -p "$dir"
  local run=$(ls "$DERIVED_DATA"/Build/Products/*.xctestrun | head -1)
  one() { local name=$1; shift; local s=$(date +%s); local env=()
    if [ -n "$iso" ]; then mkdir -p "$T/home-$id-$name/Library/Preferences"; env=(TEST_RUNNER_CFFIXED_USER_HOME="$T/home-$id-$name"); fi
    env ${env[@]+"${env[@]}"} xcodebuild test-without-building -xctestrun "$run" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$T/dd-$id-$name" -resultBundlePath "$dir/$name.xcresult" "$@" > "$T/t-$id-$name.log" 2>&1
    local st=$?; echo "  shard $name exit $st $(( $(date +%s)-s ))s"; [ $st -ne 0 ] && tail -4 "$T/t-$id-$name.log"; return $st; }
  topstart "test-$id"; local s=$(date +%s); local pids=()
  for ((k=0;k<n;k++)); do
    local args=(); while IFS= read -r l; do args+=("$l"); done < <(python3 scripts/bench/shards.py "$n" "$k" 2>/dev/null)
    one "unit$k" "${args[@]}" & pids+=($!)
  done
  if [ "$n" = 1 ]; then wait ${pids[0]}; pids=(); fi
  ( one proc -only-testing:PurgeTests/ProcessRunnerTests; one folder -only-testing:PurgeTests/FolderSizingConcurrencyTests ) & pids+=($!)
  for p in "${pids[@]}"; do wait "$p"; done
  echo "BENCH tests $id n=$n iso=$iso: $(( $(date +%s)-s ))s"; topstop "test-$id"; counts "$dir"
}
