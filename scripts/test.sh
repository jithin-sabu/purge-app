#!/bin/bash
# Runs the unit tests on this Mac without the parts of xcodebuild nobody reads.
#
# Usage: scripts/test.sh                          every test
#        scripts/test.sh <suite>...               only these suites
#        scripts/test.sh '<suite>/<test>()'...    only these tests
#        scripts/test.sh --main <suite>...        the same, on GitHub's main
# Example: scripts/test.sh FolderWalkerTests SharedBlocksTests
#
# --main is for "before" screenshots and for showing that a new test fails
# without the change. It runs in one checkout of main that every session
# shares, with its own build folder, so main isn't built from nothing each
# time. Test files git doesn't track yet are copied from this checkout. A test
# can tell the two apart by the PURGE_TEST_SIDE environment variable, which is
# "main" there and "branch" here.
#
# It prints compile errors, failed tests with their messages, and one summary
# line. The full log and the result bundle stay in the build folder, and the
# last lines say where.
#
# What it leaves out:
# - Test files the named suites don't need. Xcode compiles about 15 of the 260
#   or so, picked by scripts/files-for-suites.py. So a green run of some suites
#   doesn't prove the other tests still compile. Run every test before you push.
# - Code coverage and the index store, as scripts/ci-xcodebuild.sh does.
# - The system log archive. xcodebuild saved about 345 MB of macOS logs with
#   every full run, passing or not.
# - Code signing, which fails without a Mac Development certificate.
#
# Each checkout has one build folder, so only the first run there compiles
# everything. It is in Xcode's DerivedData, so Xcode, macOS and Purge all treat
# it as build output that is safe to clear. .noindex keeps the built Purge.app
# out of Spotlight.
#
# PURGE_TEST_BUILD_DIR   puts the build folder somewhere else.
# PURGE_TEST_LIMIT       stops the run after this many seconds. Default 900.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
root=$PWD
scripts=$root/scripts
builds=$HOME/Library/Developer/Xcode/DerivedData/purge-tests.noindex

side=branch
if [ "${1:-}" = --main ]; then
  side=main
  shift
  root=$builds/main-checkout
  mkdir -p "$builds"
  # One --main run at a time, because they share the checkout. The lock goes
  # away with this script.
  exec 9>"$builds/main.lock"
  if ! lockf -s -t 0 9; then
    echo "Waiting for another --main run to finish."
    lockf -s 9
  fi
  git fetch -q origin main || echo "Can't reach GitHub, so this uses the last fetched main." >&2
  if [ "$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" = "$root" ]; then
    # Only this script writes here, so whatever the last run copied in can go.
    git -C "$root" reset -q --hard && git -C "$root" clean -fdq && git -C "$root" checkout -q --detach origin/main || exit 1
  elif [ -e "$root" ]; then
    echo "$root isn't a checkout. Move it away and try again." >&2
    exit 1
  else
    # -f, because git may still list the checkout after DerivedData was cleared.
    git worktree add -q -f --detach "$root" origin/main || exit 1
  fi
  # -p keeps the dates, so an unchanged file isn't compiled again.
  git ls-files -z --others --exclude-standard PurgeTests | while IFS= read -r -d '' file; do
    mkdir -p "$root/$(dirname "$file")" && cp -p "$file" "$root/$file" && echo "Copied $file"
  done
  cd "$root" || exit 1
  echo "main is at $(git log -1 --format='%h %s')"
fi

key=$(basename "$root")-$(printf '%s' "$root" | shasum | cut -c1-8)
dd=${PURGE_TEST_BUILD_DIR:-$builds/$key}
limit=${PURGE_TEST_LIMIT:-900}

only=()
suites=()
for name in "$@"; do
  case "$name" in
    -*) sed -n '2,/^set /p' "$0" | sed -e '/^set /d' -e 's/^# \{0,1\}//' >&2; exit 2 ;;
  esac
  name=${name#PurgeTests/}
  # A Swift Testing function needs its parentheses here, or 0 tests run and
  # xcodebuild calls that a success.
  case "$name" in
    */*\)) ;;
    */*) name="$name()" ;;
  esac
  only+=("-only-testing:PurgeTests/$name")
  suites+=("${name%%/*}")
done

# For some suites, compile only the files they need. These settings apply to
# every target, so each one goes through a variable that only exists for
# PurgeTests, and the app builds the same way as always.
#
# The two kinds of run keep the test target's build files apart, and outside
# Xcode's Build folder. Inside it, Xcode deletes whatever the current run didn't
# plan for, so each kind would wipe the other's files and compile them again.
if [ ${#only[@]} -gt 0 ]; then
  files=$(python3 "$scripts/files-for-suites.py" PurgeTests "${suites[@]}") || exit 2
  only+=(
    'EXCLUDED_SOURCE_FILE_NAMES=$(PURGE_TEST_EXCLUDED_$(TARGET_NAME))'
    'INCLUDED_SOURCE_FILE_NAMES=$(PURGE_TEST_INCLUDED_$(TARGET_NAME))'
    'PURGE_TEST_EXCLUDED_PurgeTests=*.swift'
    "PURGE_TEST_INCLUDED_PurgeTests=$files"
    "PURGE_TEST_TEMP_PurgeTests=$dd/purge-tests-some.build"
  )
else
  only=(-only-testing:PurgeTests "PURGE_TEST_TEMP_PurgeTests=$dd/purge-tests-all.build")
fi
only+=('TARGET_TEMP_DIR=$(PURGE_TEST_TEMP_$(TARGET_NAME):default=$(CONFIGURATION_TEMP_DIR)/$(TARGET_NAME).build)')

mkdir -p "$dd/purge-runs"
stamp=$(date +%Y%m%d-%H%M%S)-$$
log=$dd/purge-runs/$stamp.log
result=$dd/purge-runs/$stamp.xcresult

# Keep the last 10 runs.
ls -1td "$dd"/purge-runs/*.log 2>/dev/null | tail -n +11 | while IFS= read -r old; do
  rm -rf "$old" "${old%.log}.xcresult"
done

settings=()
[ -f scripts/local-build.xcconfig ] && settings=(-xcconfig scripts/local-build.xcconfig)

# xcodebuild hands TEST_RUNNER_ variables to the tests without the prefix.
export TEST_RUNNER_PURGE_TEST_SIDE=$side
start=$SECONDS
xcodebuild test \
  -project purge.xcodeproj \
  -scheme purge \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$dd" \
  -resultBundlePath "$result" \
  -disableAutomaticPackageResolution \
  -enableCodeCoverage NO \
  -collect-test-diagnostics never \
  "${only[@]}" \
  ${settings[@]+"${settings[@]}"} \
  COMPILER_INDEX_STORE_ENABLE=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  >"$log" 2>&1 9>&- &
build=$!

# macOS has no timeout command, and a type check can run without end: on
# December 8 one was still at full speed after 33 minutes.
(
  while kill -0 "$build" 2>/dev/null; do
    if [ $((SECONDS - start)) -ge "$limit" ]; then
      echo "Stopped after $limit s. Set PURGE_TEST_LIMIT to allow more."
      kill "$build"
      # Compile jobs outlive xcodebuild, and the endless one never finishes.
      # Only this build's jobs have its build folder on their command line,
      # where Xcode writes /private/tmp as /tmp.
      sleep 2
      pkill -f "swift-frontend .*${dd#/private}/"
      exit
    fi
    sleep 1
  done
) &
trap 'kill "$build" 2>/dev/null' INT TERM
wait "$build"
status=$?
took=$((SECONDS - start))

python3 - "$result" "$log" "$status" "$took" <<'PY'
import json, re, subprocess, sys

result, log, status, took = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result],
                     capture_output=True, text=True).stdout
try:
    summary = json.loads(out)
except ValueError:
    summary = {}
total = summary.get("totalTestCount", 0)
passed = summary.get("passedTests", 0)
failed = summary.get("failedTests", 0)

if total == 0 and status != 0:
    # The build failed. Each error is printed once per compile job.
    errors = [l for l in open(log, errors="replace") if re.search(r"(^|[ :])error: ", l)]
    print("".join(dict.fromkeys(errors)) or "".join(open(log, errors="replace").readlines()[-40:]), end="")
failures = summary.get("testFailures", [])
for failure in failures[:30]:
    print(f"FAILED {failure.get('testIdentifierString', failure.get('testName'))}: {failure.get('failureText', '').strip()}")
if len(failures) > 30:
    print(f"And {len(failures) - 30} more. That many at once is often the test app crashing.")
if total:
    print(f"{passed} of {total} tests passed, {failed} failed, {total - passed - failed} skipped, in {took} s.")
    print(f"Results: {result}")
else:
    print(f"No test ran, in {took} s, so this is not a pass.")
print(f"Log: {log}")
sys.exit(status or (0 if total else 1))
PY
