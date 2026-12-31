#!/usr/bin/env python3
"""Compares the texts of the interface with their French translations.

Usage: build the app, then: scripts/check-translations.py [build folder]
The compiler lists every text it can translate (SWIFT_EMIT_LOC_STRINGS). A text without a French version, or a
translation whose values (%@, %lld) are not those of the text, is an error.
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOGUE = os.path.join(ROOT, "macos/Playfin/Localizable.xcstrings")
VALUES = re.compile(r"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(lld|llu|ld|lu|lf|[@dufs])")


def values(text):
    """Kind of each value, by its place: "%2$@ %1$lld" and "%lld %@" have the same ones."""
    kinds = {}
    for order, match in enumerate(VALUES.finditer(text.replace("%%", "")), start=1):
        kinds.setdefault(int(match[1] or order), set()).add(match[2])
    return kinds


def texts_in_code(folder):
    pattern = "Build/Intermediates.noindex/Playfin.build/*/Playfin.build/Objects-normal/*/*.stringsdata"
    files = glob.glob(os.path.join(folder, pattern))
    if not files:
        sys.exit(f"No list of texts in {folder}: build the app first.")
    found = {}
    for file in files:
        with open(file, encoding="utf-8") as content:
            data = json.load(content)
        # A file removed since keeps its old list.
        if not os.path.exists(data["source"]):
            continue
        for item in data.get("tables", {}).get("Localizable", []):
            found[item["key"]] = os.path.relpath(data["source"], ROOT)
    return found


def main():
    default = os.path.expanduser("~/Library/Caches/Playfin/DerivedData")
    found = texts_in_code(sys.argv[1] if len(sys.argv) > 1 else default)
    with open(CATALOGUE, encoding="utf-8") as content:
        strings = json.load(content)["strings"]
    problems = []
    for key, source in sorted(found.items()):
        entry = strings.get(key)
        if entry is None:
            problems.append(f"{source}: not in the catalogue: {key!r}")
        elif entry.get("shouldTranslate", True):
            french = entry.get("localizations", {}).get("fr", {}).get("stringUnit", {}).get("value", "")
            if not french:
                problems.append(f"{source}: no French text: {key!r}")
            elif values(key) != values(french):
                problems.append(f"{source}: other values in French: {key!r}")
    for key in sorted(set(strings) - set(found)):
        problems.append(f"no longer in the code: {key!r}")
    if problems:
        print("\n".join(problems))
        sys.exit(f"❌ {len(problems)} text(s) to look at.")
    print(f"✔ {len(found)} texts, all translated.")


if __name__ == "__main__":
    main()
