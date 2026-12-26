#!/usr/bin/env python3
"""Prints the PurgeTests files some test suites need, so scripts/test.sh can
compile those and skip the rest.

Usage: scripts/files-for-suites.py <tests folder> <suite>...
       scripts/files-for-suites.py --declaring <tests folder> <suite>...
       scripts/files-for-suites.py --extra <tests folder> <other tests folder> <suite>...
Example: scripts/files-for-suites.py PurgeTests FolderWalkerTests

Most of the wait after editing one test is a single compiler job that expands
the @Test macro in every file of the target, on one core.

The files are found by name, not by compiling. It starts from the files that
declare or extend the suites and everything in PurgeTests/Support, and adds any
file that declares a name those files mention, until nothing new turns up. A
name that only looks the same adds a file too many, which is harmless.

--declaring prints only the files that declare or extend the suites, each with
the folder in front and a NUL at the end. It skips a suite it doesn't find.

--extra prints the files that hold one of the suites in the other folder only,
one on each line. It skips a suite the first folder doesn't have.

Exits with 2 when a suite doesn't exist: xcodebuild would run 0 tests and call
that a success.
"""

import os
import re
import sys
from pathlib import Path

ATTRIBUTES = r"(?:@\w+(?:\([^)\n]*\))?\s+)*"
MODIFIERS = r"(?P<modifiers>(?:(?:private|fileprivate|internal|public|package|final|nonisolated|indirect|static|mutating)(?:\(\w+\))?\s+)*)"
TOP_LEVEL = re.compile(
    rf"^{ATTRIBUTES}{MODIFIERS}(?:struct|class|enum|actor|protocol|typealias|func|let|var|macro)\s+(?P<name>\w+)", re.M
)
EXTENSION = re.compile(rf"^{ATTRIBUTES}{MODIFIERS}extension\s+(?P<name>[\w.]+)(?P<rest>[^{{]*)\{{(?P<body>.*?)^\}}", re.M | re.S)
# One indent, so the variables inside a method don't count.
MEMBER = re.compile(rf"^(?: {{4}}|\t){ATTRIBUTES}{MODIFIERS}(?:struct|class|enum|actor|typealias|func|let|var|case)\s+(?P<name>\w+)", re.M)
SUITE = r"\b(?:struct|class|enum|actor|extension)\s+(?:\w+\.)*{}\b"


def private(match):
    return "private" in match["modifiers"]


def without_comments(text):
    return re.sub(r"//.*", "", text)


def shared_names(text):
    """The names a file gives to other files."""
    names = {m["name"] for m in TOP_LEVEL.finditer(text) if not private(m)}
    for extension in EXTENSION.finditer(text):
        if not private(extension):
            names |= {m["name"] for m in MEMBER.finditer(extension["body"]) if not private(m)}
    return names


def adds_conformance(text):
    """A conformance is used without being named, so its file always counts."""
    return any(":" in m["rest"] and not private(m) for m in EXTENSION.finditer(text))


def declaring(suite, sources):
    """The files that declare or extend a suite, so the ones that hold its tests."""
    pattern = re.compile(SUITE.format(re.escape(suite)))
    return {path for path, text in sources.items() if pattern.search(without_comments(text))}


def extra(suites, here, there):
    """The files that hold a suite only in `there`, for the suites in `here`."""
    found = set()
    for suite in suites:
        if mine := declaring(suite, here):
            found |= declaring(suite, there) - mine
    return found


def files_for(suites, sources):
    """The files to compile for some suites. `sources` maps a path to its text."""
    sources = {path: without_comments(text) for path, text in sources.items()}
    owners = {}
    for path, text in sources.items():
        for name in shared_names(text):
            owners.setdefault(name, set()).add(path)

    needed = {path for path, text in sources.items() if "Support" in path.parts[:-1] or adds_conformance(text)}
    for suite in suites:
        found = declaring(suite, sources)
        if not found:
            raise LookupError(suite)
        needed |= found

    queue = list(needed)
    while queue:
        for word in set(re.findall(r"\w+", sources[queue.pop()])):
            new = owners.get(word, set()) - needed
            needed |= new
            queue += new
    return needed


def read(folder):
    def stop(error):
        # A folder that can't be read could hold some of a suite's tests.
        raise error

    return {
        (Path(root) / name).relative_to(folder): (Path(root) / name).read_text()
        for root, _, names in os.walk(folder, onerror=stop)
        for name in names
        if name.endswith(".swift")
    }


def main(folder, suites):
    sources = read(folder)
    try:
        needed = files_for(suites, sources)
    except LookupError as error:
        missing = str(error.args[0])
        print(f"No test suite named {missing} in {folder}/.", file=sys.stderr)
        every = {m for text in sources.values() for m in re.findall(r"\b(?:struct|class|actor|enum)\s+(\w+)", text)}
        close = sorted(name for name in every if missing.removesuffix("Tests").lower() in name.lower())[:5]
        if close:
            print("Close matches: " + ", ".join(close), file=sys.stderr)
        return 2
    print(" ".join(sorted(path.name for path in needed)))
    return 0


if __name__ == "__main__":
    if sys.argv[1] == "--declaring":
        texts = read(sys.argv[2])
        for file in sorted({file for suite in sys.argv[3:] for file in declaring(suite, texts)}):
            print(Path(sys.argv[2]) / file, end="\0")
        sys.exit(0)
    if sys.argv[1] == "--extra":
        for file in sorted(extra(sys.argv[4:], read(sys.argv[2]), read(sys.argv[3]))):
            print(file)
        sys.exit(0)
    sys.exit(main(sys.argv[1], sys.argv[2:]))
