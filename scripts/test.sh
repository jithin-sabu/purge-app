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
# without the change. It runs in one checkout of main that all worktrees of this
# clone share, with its own build folder, so main isn't built from nothing each
# time. Test files git doesn't track yet, and the ones that hold the suites you
# name, are copied from this checkout. If main has a different version of one, it
# stops, because it would run main's tests and not yours. A test
# can tell the two apart by the PURGE_TEST_SIDE environment variable, which is
# "main" there and "branch" here.
#
# That checkout is the script's own, but it never throws work away there. It
# removes only the copies it made, and only while they are unchanged. If it
# finds anything else, it stops and says so.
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
#                        Stopping and reporting can add up to two minutes.
set -uo pipefail

# Waits until no other run holds the open file $1, and says $2 if it has to. The
# lock lasts until every process that has the file open is gone.
take_lock() {
  python3 - "$1" "$2" <<'PY'
import fcntl, sys

file = int(sys.argv[1])
try:
    fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print(sys.argv[2], flush=True)
    fcntl.flock(file, fcntl.LOCK_EX)
PY
}

limit=${PURGE_TEST_LIMIT:-900}
case "$limit" in
  '' | *[!0-9]*) echo "PURGE_TEST_LIMIT is a whole number of seconds, not \"$limit\"." >&2; exit 2 ;;
esac

# A relative build folder starts from where the script was called.
dd=${PURGE_TEST_BUILD_DIR:-}
case "$dd" in
  '' | /*) ;;
  *) dd=$PWD/$dd ;;
esac

cd "$(dirname "$0")/.." || exit 1
root=$PWD
scripts=$root/scripts

builds=$HOME/Library/Developer/Xcode/DerivedData/purge-tests.noindex

side=branch
if [ "${1:-}" = --main ]; then
  side=main
  shift
  # A git hook, for one, sets GIT_DIR. Git would then act on that checkout, even
  # when told to work in this script's own.
  unset $(git rev-parse --local-env-vars)
  # One checkout for each clone, shared by all its worktrees. Another clone has
  # its own, because git can only check out commits its own clone has. It is in
  # the clone's git folder and not in DerivedData, because Purge and Xcode clear
  # that, and someone's edits in the checkout would go with it.
  clone=$(cd "$(git rev-parse --git-common-dir)" && pwd -P) || exit 1
  main=$clone/purge-tests-main
  root=$main
  copies=$main-copies
  # A build folder set by hand is split too, so main and the branch don't undo
  # each other's builds.
  [ -z "$dd" ] || dd=$dd/main

  # Git can leave a process running in the background, such as its file watcher.
  # Without the locks' files, it can't keep a lock after this script ends. They
  # are closed in a subshell, because bash would otherwise pass on a spare copy.
  git() { (exec 8>&- 9>&-; exec git "$@"); }

  # One --main run at a time, because they share the checkout.
  exec 9>"$main.lock"
  take_lock 9 "Waiting for another --main run to finish." || exit 1

  # From the project itself, not from origin, which is your own copy in a fork.
  latest=refs/purge-tests/main
  if ! git fetch -q https://github.com/jithin-sabu/purge-app.git "+refs/heads/main:$latest"; then
    git rev-parse -q --verify "$latest" >/dev/null || { echo "Can't reach GitHub to get main." >&2; exit 1; }
    echo "Can't reach GitHub, so this uses the last main it fetched." >&2
  fi

  if [ ! -e "$root" ] && [ ! -L "$root" ]; then
    # -f, because git may still list a checkout that someone deleted.
    git worktree add -q -f --detach "$root" "$latest" || exit 1
  else
    # It has to be a checkout, at exactly this place, that belongs to this clone.
    top=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)
    owner=$(cd "$root" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)
    if [ "$top" != "$root" ] || [ "$owner" != "$clone" ]; then
      echo "$root isn't a checkout this script made. Move it away and try again." >&2
      exit 1
    fi
    # Take out the copies the last run made, if nobody changed them since, or
    # staged or committed them.
    if [ -f "$copies" ]; then
      while IFS= read -r -d '' sum && IFS= read -r -d '' file; do
        git --literal-pathspecs -C "$root" ls-files --error-unmatch -- "$file" >/dev/null 2>&1 </dev/null && continue
        if [ -f "$root/$file" ] && [ "$(shasum <"$root/$file")" = "$sum" ]; then rm "$root/$file"; fi
      done <"$copies"
    fi
    # Files git ignores count too: they could be someone's, and could change the
    # build. Finder's own files don't.
    found=$(git -C "$root" status --porcelain --ignored --untracked-files=all) || exit 1
    # Git says nothing about a change in a file marked assume-unchanged or
    # skip-worktree, so a file with either mark counts as changed.
    marked=$(git -C "$root" ls-files -v) || exit 1
    found=$(printf '%s\n%s\n' "$found" "$(grep '^[a-zS]' <<<"$marked")" | grep -v -e '\.DS_Store$' -e '^$')
    if [ -n "$found" ]; then
      echo "Someone changed files in $root, so this stops here and leaves them alone:" >&2
      printf '%s\n' "$found" >&2
      echo "Move what you need out of there, then undo the changes and try again." >&2
      exit 1
    fi
    if ! git -C "$root" merge-base --is-ancestor HEAD "$latest"; then
      echo "$root has commits that aren't on main, so this stops here and leaves them alone." >&2
      exit 1
    fi
    git -C "$root" checkout -q --no-overwrite-ignore --detach "$latest" || exit 1
  fi

  # Copies in the test files git doesn't track, and the ones that hold the suites
  # you named. Every one has to get there, as you wrote it. Otherwise the run
  # could pass and say nothing about your test.
  : >"$copies" || exit 1
  wanted=()
  for name in "$@"; do
    name=${name#PurgeTests/}
    wanted+=("${name%%/*}")
  done
  git ls-files -z --others --exclude-standard PurgeTests >"$main-files" || exit 1
  # With no names too, because this reads every file and git skips a folder it
  # can't read.
  python3 "$scripts/files-for-suites.py" --declaring PurgeTests ${wanted[@]+"${wanted[@]}"} >>"$main-files" || {
    echo "Couldn't read every test file in PurgeTests, so nothing ran." >&2
    exit 1
  }
  extra=$(python3 "$scripts/files-for-suites.py" --extra PurgeTests "$root/PurgeTests" ${wanted[@]+"${wanted[@]}"}) || exit 1
  if [ -n "$extra" ]; then
    echo "main has more of a suite you named, in files that aren't here or don't hold it here:" >&2
    printf '%s\n' "$extra" >&2
    echo "This would run those tests too. Put yours in a suite with a new name and try again." >&2
    exit 1
  fi
  while IFS= read -r -d '' file; do
    case "$file" in
      */.DS_Store) continue ;;
    esac
    if [ -e "$root/$file" ]; then
      cmp -s "$file" "$root/$file" && continue
      echo "main has a different $file, so this would run main's tests and not yours." >&2
      echo "Put your test in a new file, in a suite with a new name, and try again." >&2
      exit 1
    fi
    # Copied next to the checkout and moved in whole, so a copy that is cut short
    # never ends up inside. The record comes first, so none is left without one.
    # -p keeps the dates, so an unchanged file isn't compiled again.
    cp -p "$file" "$main-copying" && cmp -s "$file" "$main-copying" &&
      printf '%s\0%s\0' "$(shasum <"$main-copying")" "$file" >>"$copies" &&
      mkdir -p "$root/$(dirname "$file")" && mv "$main-copying" "$root/$file" || {
      echo "Couldn't copy $file to main's checkout, so nothing ran." >&2
      exit 1
    }
    echo "Copied $file"
  done <"$main-files"
  helpers=$(git diff --name-only "$latest" -- PurgeTests/Support)
  if [ -n "$helpers" ]; then
    echo "Note: these test helpers aren't the same on main, and main's are used there:"
    printf '%s\n' "$helpers"
  fi
  cd "$root" || exit 1
  echo "main is at $(git log -1 --format='%h %s')"
fi

if [ -z "$dd" ]; then
  key=$(basename "$root")-$(printf '%s' "$root" | shasum | cut -c1-8)
  dd=$builds/$key
fi
# One spelling of the path, with no link and no trailing slash. The time limit
# below looks for it on the compilers' command lines.
mkdir -p "$dd/purge-runs" && dd=$(cd "$dd" && pwd -P) || exit 1

only=()
suites=()
names=()
for name in "$@"; do
  case "$name" in
    -*) sed -n '2,/^set /p' "$scripts/test.sh" | sed -e '/^set /d' -e 's/^# \{0,1\}//' >&2; exit 2 ;;
  esac
  name=${name#PurgeTests/}
  # A Swift Testing function needs its parentheses here, or 0 tests run and
  # xcodebuild calls that a success.
  case "$name" in
    */*\)) ;;
    */*) name="$name()" ;;
  esac
  names+=("$name")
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

# One run at a time in a build folder. Xcode refuses two builds there, clearing
# old runs mustn't touch one that is still going, and stopping a run mustn't
# reach the compile jobs of the next.
exec 8>"$dd/purge-runs/lock"
take_lock 8 "Waiting for another run in this build folder to finish." || exit 1

stamp=$(date +%Y%m%d-%H%M%S)-$$
log=$dd/purge-runs/$stamp.log
result=$dd/purge-runs/$stamp.xcresult

# Keep the last 10 runs: nine old ones and this one. Only names in exactly the
# form this script writes, date-time-process, can go.
ls -1t "$dd/purge-runs" | grep -E '^[0-9]{8}-[0-9]{6}-[0-9]+\.log$' | tail -n +10 | while IFS= read -r old; do
  rm -rf "$dd/purge-runs/$old" "$dd/purge-runs/${old%.log}.xcresult"
done

settings=()
# From this checkout for --main too, so both sides build with the same settings.
[ -f "$scripts/local-build.xcconfig" ] && settings=(-xcconfig "$scripts/local-build.xcconfig")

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
  >"$log" 2>&1 8>&- 9>&- &
build=$!

# Stops xcodebuild and the compile jobs it leaves behind.
stop_build() {
  # Ask first, and insist after 15 s.
  kill "$build" 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    kill -0 "$build" 2>/dev/null || break
    sleep 1
  done
  kill -KILL "$build" 2>/dev/null
  wait "$build" 2>/dev/null

  # Compile jobs outlive xcodebuild, and an endless one never finishes. This
  # stops only jobs with an argument that starts with the Build folder inside
  # this build folder, so no other project's jobs can match, even with a broad
  # build folder or a path that ends the same way. Xcode writes /private/tmp as
  # /tmp there.
  sleep 2
  folder=$(printf '%s' "${dd#/private}" | sed 's/[][\.*^$+?(){}|]/\\&/g')
  pkill -f "swift-frontend (.*[ =])?(/private)?$folder/Build/"
}

# macOS has no timeout command, and a type check can run without end: on
# December 8 one was still at full speed after 33 minutes. This tells the script
# when time is up. If someone force-kills the script, nobody will read the
# result and nothing else would stop the build, so this does. It holds the lock
# until then, so the next run can't start on a build that is still stopping.
#
# The first reason to stop is the one that counts.
stop=
trap 'stop=${stop:-cancelled}' INT TERM
trap 'stop=${stop:-limit}' USR1
(
  trap - INT TERM USR1
  told=
  while kill -0 $$ 2>/dev/null; do
    if [ -z "$told" ] && [ $((SECONDS - start)) -ge "$limit" ]; then
      told=1
      kill -USR1 $$
    fi
    sleep 1 8>&- 9>&-
  done
  stop_build
) >/dev/null 2>&1 &
watchdog=$!

wait "$build"
status=$?
[ -z "$stop" ] || stop_build
# Only now is the watchdog done: until here it finishes the job if this script
# is killed, even halfway through stopping.
kill "$watchdog" 2>/dev/null
took=$((SECONDS - start))

if [ "$stop" = cancelled ]; then
  echo "Cancelled after $took s. Log: $log"
  [ "$status" -ne 0 ] || status=143
  exit "$status"
elif [ "$stop" = limit ]; then
  echo "Stopped after $limit s. Set PURGE_TEST_LIMIT to allow more."
  status=124
fi

python3 - "$result" "$log" "$status" "$took" ${names[@]+"${names[@]}"} <<'PY'
import json, re, subprocess, sys

result, log, status, took, names = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5:]


def results(kind):
    try:
        out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", result],
                             capture_output=True, text=True, timeout=45).stdout
        return json.loads(out)
    except (ValueError, subprocess.TimeoutExpired):
        # No results is never a pass, see below.
        return {}


def identifiers(node):
    if node.get("nodeType") == "Test Case":
        yield node.get("nodeIdentifier", "")
    for child in node.get("children", []):
        yield from identifiers(child)


summary = results("summary")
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
if total and names:
    # xcodebuild skips a name that matches no test and says nothing.
    ran = {i for node in results("tests").get("testNodes", []) for i in identifiers(node)}
    for name in names:
        if not any(i == name or i.startswith(name + "/") for i in ran):
            print(f"No test matched {name}. A test that takes arguments needs their labels, like test(path:).")
            status = status or 1
if names:
    print("Only the suites or tests you named ran. Before you push, run scripts/test.sh with no names.")
print(f"Log: {log}")
sys.exit(status or (0 if total else 1))
PY
