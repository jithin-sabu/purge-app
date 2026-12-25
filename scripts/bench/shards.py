#!/usr/bin/env python3
"""Prints xcodebuild test filters. usage: shards.py <n> <k>   (k from 0; shard 0 is the catch-all)"""
import re, sys, pathlib
n, k = int(sys.argv[1]), int(sys.argv[2])
STRESS = {"ProcessRunnerTests", "FolderSizingConcurrencyTests"}
root = pathlib.Path("PurgeTests")
suites = {}
home = set()
for f in sorted(root.rglob("*.swift")):
    text = f.read_text()
    cur = None
    for line in text.splitlines():
        m = re.match(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:nonisolated |private |fileprivate |final |internal )*(?:struct|class|actor|enum|extension)\s+(\w+)", line)
        if m: cur = m.group(1)
        if re.search(r"@Test\b", line) and cur:
            suites[cur] = suites.get(cur, 0) + 1
            if "RealHomeFolders(" in text: home.add(cur)
for s in STRESS: suites.pop(s, None)
bins = [[0, []] for _ in range(n)]
# Suites that make folders in the real home stay in one process (shard 0).
for s in home:
    bins[0][0] += suites[s]; bins[0][1].append(s)
for s, w in sorted(suites.items(), key=lambda x: (-x[1], x[0])):
    if s in home: continue
    b = min(bins, key=lambda b: b[0]); b[0] += w; b[1].append(s)
if k == 0:
    out = [f"-skip-testing:PurgeTests/{s}" for b in bins[1:] for s in b[1]] + [f"-skip-testing:PurgeTests/{s}" for s in STRESS]
else:
    out = [f"-only-testing:PurgeTests/{s}" for s in bins[k][1]]
print("\n".join(out))
print([b[0] for b in bins], len(suites), file=sys.stderr)
