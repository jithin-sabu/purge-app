#!/usr/bin/env python3
"""Runs the unit tests as several xcodebuild processes at once, on one machine.

Most of a CI test run is waiting, not computing. Swift gives each process as many
worker threads as the machine has cores, which is 3 on GitHub's runner, and tests
that block a thread hold up all the others. Each process here gets worker threads
of its own.

The suites are split like this:

- Each stress suite fills the worker threads on purpose, so it gets a process to
  itself. The two run one after the other.
- Suites that make folders in the real home folder stay together in the first
  process, because RealHomeFolders counts its shared folders per process.
- The rest are spread evenly by number of tests.

The first process is told what to skip, not what to run. It runs every test the
others don't name, so a new, renamed or misread suite still runs.

Usage: scripts/ci-run-tests.py <results folder>
Needs DERIVED_DATA, with a finished build-for-testing in it, and RUNNER_TEMP.
"""
import json
import os
import pathlib
import re
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
TARGET = "PurgeTests"
STRESS_SUITES = ("ProcessRunnerTests", "FolderSizingConcurrencyTests")
PROCESSES = 3
TIMEOUT = 15 * 60

# A type declared at the start of a line. Nested suites run with the outer one.
TYPE = re.compile(
    r"^(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:nonisolated|private|fileprivate|internal|public|final)\s+)*"
    r"(?:struct|class|actor|enum|extension)\s+(\w+)"
)
TEST = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*@Test\b")
# What to show from the log of a process that failed.
SHOW = re.compile(r"(^|[ :])error: |^Test case '[^']*' failed|^Failing tests|crashed|unexpected exit|timed out")


def find_suites(folder):
    """Returns {suite: number of @Test lines} and the suites that use the real home."""
    counts, home = {}, set()
    for path in sorted(pathlib.Path(folder).rglob("*.swift")):
        text = path.read_text(encoding="utf-8")
        suite = None
        for line in text.splitlines():
            if match := TYPE.match(line):
                suite = match.group(1)
            if suite and TEST.match(line):
                counts[suite] = counts.get(suite, 0) + 1
                if "RealHomeFolders(" in text:
                    home.add(suite)
    return counts, home


def split(counts, home, processes):
    """Spreads the suites over `processes` lists. Real-home suites go in the first."""
    groups = [[] for _ in range(processes)]
    sizes = [0] * processes
    for suite in sorted(home):
        groups[0].append(suite)
        sizes[0] += counts[suite]
    rest = [s for s in counts if s not in home and s not in STRESS_SUITES]
    for suite in sorted(rest, key=lambda s: (-counts[s], s)):
        smallest = sizes.index(min(sizes))
        groups[smallest].append(suite)
        sizes[smallest] += counts[suite]
    return groups


def filters(groups):
    """Returns [(name, xcodebuild arguments)]. The first one runs everything unnamed."""
    named = [suite for group in groups[1:] for suite in group]
    skip = [f"-skip-testing:{TARGET}/{suite}" for suite in [*named, *STRESS_SUITES]]
    runs = [("UnitTests1", skip)]
    for number, group in enumerate(groups[1:], start=2):
        runs.append((f"UnitTests{number}", [f"-only-testing:{TARGET}/{suite}" for suite in group]))
    return runs


def tests_run(bundle):
    """How many tests a result bundle holds, or 0 when it can't be read."""
    result = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle, "--compact"],
        capture_output=True, text=True,
    )
    try:
        return json.loads(result.stdout)["totalTestCount"]
    except (ValueError, KeyError):
        return 0


def run(name, arguments, xctestrun, results, temp, report):
    log = temp / f"{name}.log"
    bundle = results / f"{name}.xcresult"
    started = time.monotonic()
    with open(log, "wb") as output:
        try:
            status = subprocess.run(
                ["xcodebuild", "test-without-building", "-xctestrun", xctestrun,
                 "-destination", "platform=macOS,arch=arm64",
                 "-collect-test-diagnostics", "never",
                 "-derivedDataPath", temp / f"DerivedData-{name}",
                 "-resultBundlePath", bundle, *arguments],
                stdout=output, stderr=subprocess.STDOUT, timeout=TIMEOUT,
            ).returncode
        except subprocess.TimeoutExpired:
            status = "timeout"
    seconds = round(time.monotonic() - started)
    report[name] = {"status": status, "seconds": seconds, "tests": tests_run(bundle), "log": log}


def main():
    results = pathlib.Path(sys.argv[1]).resolve()
    results.mkdir(parents=True, exist_ok=True)
    temp = pathlib.Path(os.environ["RUNNER_TEMP"])
    found = list((pathlib.Path(os.environ["DERIVED_DATA"]) / "Build/Products").glob("*.xctestrun"))
    if len(found) != 1:
        sys.exit(f"Expected one .xctestrun file from build-for-testing, found {len(found)}.")

    counts, home = find_suites(ROOT / TARGET)
    lanes = [[each] for each in filters(split(counts, home, PROCESSES))]
    lanes.append([(suite, [f"-only-testing:{TARGET}/{suite}"]) for suite in STRESS_SUITES])

    report = {}

    def work(lane):
        for name, arguments in lane:
            run(name, arguments, found[0], results, temp, report)

    threads = [threading.Thread(target=work, args=(lane,)) for lane in lanes]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()

    failed = False
    for name, _ in [each for lane in lanes for each in lane]:
        outcome = report.get(name)
        if outcome is None:
            print(f"{name}: did not run")
            failed = True
            continue
        # xcodebuild says TEST SUCCEEDED when its filters match no test at all.
        ok = outcome["status"] == 0 and outcome["tests"] > 0
        print(f"{name}: {'passed' if ok else 'FAILED'}, {outcome['tests']} tests in {outcome['seconds']} s")
        if not ok:
            failed = True
            lines = outcome["log"].read_text(errors="replace").splitlines()
            print(f"xcodebuild ended with {outcome['status']}. Errors, then the last 40 lines of its log:")
            print("\n".join([line for line in lines if SHOW.search(line)][:60] + ["---"] + lines[-40:]))
    total = sum(outcome["tests"] for outcome in report.values())
    line = f"{total} tests ran in {len(report)} processes."
    print(line)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as output:
            output.write(line + "\n")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
