#!/bin/bash
# Runs xcodebuild the way CI does, with the settings every CI step shares.
#
# The whole log goes to a file, which the workflow uploads when a step fails.
# The step's own output shows only errors, failed or crashed tests, and the
# result line. A test run prints one line per test case, about 5,000 lines,
# and the runner took up to 24 s to take them in after the tests had ended.
#
# Code coverage and the index store are off. Nothing on CI reads either.
# Coverage put profiling counters in every target and took 17 to 23 s per
# test run to collect afterwards. Neither changes what the tests check.
#
# Test diagnostics are off too. xcodebuild gathered them after the tests had
# ended, also when every test passed, and two of the three test runs sat idle
# for 10 to 15 s each. Failures, their messages and the test times are still in
# the result bundle.
#
# Usage: scripts/ci-xcodebuild.sh <log file> <xcodebuild action and arguments...>
# Needs DERIVED_DATA in the environment.
set -uo pipefail

log=$1
shift

# Errors from the compiler, linker and xcodebuild, issues and failures the
# tests record, a crashed or stuck test host, and xcodebuild's result line.
# Swift 6 warnings end "this is an error in the Swift 6 language mode", so
# the pattern looks for "error:" rather than the word.
show="(^|[ :])error: |^Test case '[^']*' failed|^Testing failed|^Failing tests|crashed|unexpected exit|timed out|^\*\* .* \*\*\$"

# xcodebuild refuses -enableCodeCoverage outside the test actions.
coverage=()
case "$1" in
  build-for-testing | test | test-without-building) coverage=(-enableCodeCoverage NO) ;;
esac

diagnostics=()
case "$1" in
  test | test-without-building) diagnostics=(-collect-test-diagnostics never) ;;
esac

# -disableAutomaticPackageResolution builds with exactly the Sparkle version
# in Package.resolved, and fails if the project asks for another.
xcodebuild "$@" \
  -project purge.xcodeproj \
  -scheme purge \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED_DATA" \
  -disableAutomaticPackageResolution \
  ${coverage[@]+"${coverage[@]}"} \
  ${diagnostics[@]+"${diagnostics[@]}"} \
  COMPILATION_CACHE_ENABLE_CACHING=YES \
  COMPILER_INDEX_STORE_ENABLE=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  2>&1 | tee "$log" | grep --line-buffered -E "$show"
status=${PIPESTATUS[0]}

if [ "$status" -ne 0 ]; then
  echo "xcodebuild exited with $status. The last 60 lines of $log:"
  tail -n 60 "$log"
fi
exit "$status"
