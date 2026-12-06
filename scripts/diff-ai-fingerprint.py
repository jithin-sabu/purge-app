#!/usr/bin/env python3
"""Show what a macOS build changed in Apple's Apple Intelligence setup (#387).

Each file is a report from the Apple Intelligence row's Save Report button,
kept in PurgeTests/Fixtures/AppleIntelligence/<macOS>-<build>.json. Run it on
a new report before adding the file:

    python3 scripts/diff-ai-fingerprint.py OLD.json NEW.json

With no arguments it compares the two newest files in that folder. It prints
what changed in the order to read it: calls Purge makes, the asset sets Remove
checks, the alias values Download Again sends, and the models behind them.
It exits 0 whatever it finds; the tests decide what breaks.
"""

import json
import os
import sys

FOLDER = os.path.join(os.path.dirname(__file__), "..", "PurgeTests", "Fixtures", "AppleIntelligence")


def version_key(name):
    version, _, build = name[: -len(".json")].partition("-")
    return [int(part) for part in version.split(".") if part.isdigit()], build


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def table(fingerprint, part):
    """alias -> value -> set -> models, from the stored-once lists."""
    lists = fingerprint["aliases"]["lists"]
    out = {}
    for alias, values in fingerprint["aliases"][part].items():
        for value, sets in values.items():
            for set_name, slot in sets.items():
                out.setdefault(alias, {}).setdefault(value, {})[set_name] = lists[slot]
    return out


def models_by_set(current):
    out = {}
    for values in current.values():
        for sets in values.values():
            for set_name, models in sets.items():
                out.setdefault(set_name, set()).update(models)
    return out


def section(title, lines):
    if lines:
        print(f"\n{title}")
        for line in lines:
            print(f"  {line}")
    return len(lines)


def main():
    if len(sys.argv) == 3:
        old_path, new_path = sys.argv[1], sys.argv[2]
    elif len(sys.argv) == 1:
        names = sorted((n for n in os.listdir(FOLDER) if n.endswith(".json")), key=version_key)
        if len(names) < 2:
            print("Only one report so far; nothing to compare.")
            return 0
        old_path, new_path = (os.path.join(FOLDER, n) for n in names[-2:])
    else:
        print(__doc__)
        return 2

    old, new = load(old_path), load(new_path)
    print(f"{old['macOS']} ({old['build']}) -> {new['macOS']} ({new['build']})")
    changes = 0

    old_worker, new_worker = old["worker"], new["worker"]
    lines = []
    if new_worker.get("error"):
        lines.append(f"worker failed: {new_worker['error']}")
    for call in sorted(set(old_worker["interface"]) | set(new_worker["interface"])):
        before, after = old_worker["interface"].get(call), new_worker["interface"].get(call)
        if before != after:
            lines.append(f"{call}: {before} -> {after}")
    changes += section("Calls Purge makes", lines)

    lines = []
    for set_name in sorted(set(old_worker["assetTypes"]) | set(new_worker["assetTypes"])):
        before, after = old_worker["assetTypes"].get(set_name), new_worker["assetTypes"].get(set_name)
        if before != after:
            lines.append(f"{set_name}: {before} -> {after}  (Remove refuses a set whose type changed)")
    changes += section("Asset sets Remove checks", lines)

    # A report whose alias plists couldn't be read has an empty table, which
    # would read as every alias removed. Reports from before the field were read.
    unread = [r["build"] for r in (old, new) if r.get("aliasTableRead") is False]
    if unread:
        print(f"\nAlias table not read in {', '.join(unread)}: alias and model changes not compared.")
    old_current, new_current = table(old, "current"), table(new, "current")
    new_deprecated = table(new, "deprecated")
    lines = []
    for alias in sorted(set(old_current) - set(new_current)):
        where = "moved to Deprecated" if alias in new_deprecated else "removed"
        lines.append(f"- {alias} ({where})")
    for alias in sorted(set(new_current) - set(old_current)):
        lines.append(f"+ {alias}: {', '.join(sorted(new_current[alias]))}")
    for alias in sorted(set(old_current) & set(new_current)):
        gone = sorted(set(old_current[alias]) - set(new_current[alias]))
        added = sorted(set(new_current[alias]) - set(old_current[alias]))
        if gone:
            moved = [v for v in gone if v in new_deprecated.get(alias, {})]
            lines.append(f"{alias}: values gone {gone}" + (f", of which in Deprecated {moved}" if moved else ""))
        if added:
            lines.append(f"{alias}: values added {added}")
    if unread:
        lines = []
    changes += section("Usage aliases naming Purge's sets", lines)

    # What each alias value brings into each set: two aliases can swap their
    # models and leave both the names and the totals as they were.
    lines = []
    for alias in sorted(set(old_current) & set(new_current)):
        for value in sorted(set(old_current[alias]) & set(new_current[alias])):
            old_sets, new_sets = old_current[alias][value], new_current[alias][value]
            for set_name in sorted(set(old_sets) | set(new_sets)):
                before, after = set(old_sets.get(set_name, [])), set(new_sets.get(set_name, []))
                if before != after:
                    lines.append(f"{alias} = {value} in {set_name}: {len(before - after)} gone, {len(after - before)} added")
    if unread:
        lines = []
    changes += section("Models each alias value brings in", lines)

    lines = []
    old_accepted, new_accepted = old_worker["acceptedValues"], new_worker["acceptedValues"]
    for alias in sorted(set(old_accepted) | set(new_accepted)):
        before, after = set(old_accepted.get(alias, [])), set(new_accepted.get(alias, []))
        gone, added = sorted(before - after), sorted(after - before)
        if before and not after:
            where = "accepts no value now" if alias in new_accepted else "not checked now"
            lines.append(f"{alias}: {where} (was {len(before)})")
        elif gone:
            lines.append(f"{alias}: no longer accepted {gone}")
        if added:
            lines.append(f"{alias}: newly accepted {added}")
    if new_worker.get("probeError"):
        lines.append(f"checking stopped: {new_worker['probeError']}")
    changes += section("Alias values isValid:error: accepts", lines)

    lines = []
    old_models, new_models = models_by_set(old_current), models_by_set(new_current)
    for set_name in sorted(set(old_models) | set(new_models)):
        gone = sorted(old_models.get(set_name, set()) - new_models.get(set_name, set()))
        added = sorted(new_models.get(set_name, set()) - old_models.get(set_name, set()))
        if gone or added:
            lines.append(f"{set_name}: {len(gone)} gone, {len(added)} added")
            lines += [f"  - {m}" for m in gone] + [f"  + {m}" for m in added]
    if unread:
        lines = []
    changes += section("Models the aliases name", lines)

    old_rows = {row["name"] for row in old["subscriptions"]}
    new_rows = {row["name"] for row in new["subscriptions"]}
    lines = [f"- {n}" for n in sorted(old_rows - new_rows)] + [f"+ {n}" for n in sorted(new_rows - old_rows)]
    changes += section("Apple's subscriptions feeding Purge's sets", lines)

    lines = [f"- {k}" for k in sorted(set(old["recordKeys"]) - set(new["recordKeys"]))]
    lines += [f"+ {k}" for k in sorted(set(new["recordKeys"]) - set(old["recordKeys"]))]
    changes += section("Keys in the asset records", lines)

    if not changes:
        print("\nNo changes.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
