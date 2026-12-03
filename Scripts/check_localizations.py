#!/usr/bin/env python3
"""Checks that every string Xcode extracted from the Swift sources has a German
translation in Localizable.xcstrings.

Usage (after a build):
    python3 Scripts/check_localizations.py <DerivedData path>

The Swift compiler writes one *.stringsdata file per source file when
SWIFT_EMIT_LOC_STRINGS is enabled; these list the exact catalog keys,
including format specifiers. Exit status 1 lists missing or untranslated keys.
"""
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "Kernfield - Open Engineering Workbench", "Localizable.xcstrings")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    derived = sys.argv[1]
    files = glob.glob(os.path.join(derived, "**", "Kernfield - Open Engineering Workbench.build", "**", "*.stringsdata"), recursive=True)
    if not files:
        print(f"No .stringsdata found under {derived}. Build the app first.")
        return 2
    used = {}
    for path in files:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        for table, items in data.get("tables", {}).items():
            if table != "Localizable":
                continue
            for item in items:
                used.setdefault(item["key"], os.path.basename(data.get("source", path)))
    with open(CATALOG, encoding="utf-8") as handle:
        strings = json.load(handle)["strings"]
    problems = []
    for key, source in sorted(used.items()):
        entry = strings.get(key)
        unit = (entry or {}).get("localizations", {}).get("de", {}).get("stringUnit", {})
        if entry is None:
            problems.append(f"missing     {source}: {key!r}")
        elif unit.get("state") != "translated":
            problems.append(f"untranslated {source}: {key!r}")
    for line in problems:
        print(line)
    print(f"{len(used)} keys used, {len(problems)} problems.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
