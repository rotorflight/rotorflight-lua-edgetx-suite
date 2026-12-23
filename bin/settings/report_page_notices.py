#!/usr/bin/env python3
"""Count the pages that draw a loading view, a failed read or the notice of a save themselves.

The host draws all three from what a page answers (docs/reference/page-states.md). This report compares the calls in
the page and theme files with a baseline, file by file, and names each change. It is a report: it fails only where a
file it has to read is missing or its own controls do not hold.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASELINE = ROOT / "bin/settings/page_notices_baseline.json"
FOLDERS = ("src/rfsuite/app/pages", "src/rfsuite/widgets/dashboard/themes")
KINDS = {
    "loading-view": re.compile(r"\b(?:LoadingOverlay|overlay)\.append(?:Notice)?\s*\("),
    "save-notice": re.compile(r"\b(?:reportSave|report)\s*\(\s*(?:\{|outcome\b)"),
    "read-failed": re.compile(r"\bappendReadFailedNotice\s*\("),
}


def without_comments(source: str) -> str:
    source = re.sub(r"--\[(=*)\[.*?\]\1\]", "", source, flags=re.S)
    return re.sub(r"--[^\n]*", "", source)


def count(source: str) -> dict[str, int]:
    code = without_comments(source)
    found = {kind: len(pattern.findall(code)) for kind, pattern in KINDS.items()}
    return {kind: number for kind, number in found.items() if number}


def inventory(root: Path) -> dict[str, dict[str, int]]:
    result = {}
    for folder in FOLDERS:
        base = root / folder
        if not base.is_dir():
            raise SystemExit(f"missing folder: {folder}")
        for path in sorted(base.rglob("*.lua")):
            found = count(path.read_text(encoding="utf-8"))
            if found:
                result[path.relative_to(root).as_posix()] = found
    return result


def self_test() -> None:
    planted = """
      LoadingOverlay.append(children, { title = "Loading" })
      overlay.appendNotice(children, { title = "x" })
      ctx.reportSave({ title = "Error" })
      Common.appendReadFailedNotice(children, x, y, w)
    """
    assert count(planted) == {"loading-view": 2, "save-notice": 1, "read-failed": 1}, count(planted)
    clean = """
      -- LoadingOverlay.append(children, {}) in a comment
      --[[ ctx.reportSave({ title = "Error" }) ]]
      return "loading", ui.progress, text
    """
    assert count(clean) == {}, count(clean)
    print("Self-test passed: planted copies are found, comments and answers are not.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--record-baseline", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    actual = inventory(ROOT)
    if args.record_baseline:
        BASELINE.write_text(json.dumps(actual, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
        print(f"Recorded {len(actual)} files.")
        return 0
    baseline = json.loads(BASELINE.read_text(encoding="utf-8"))
    changes = 0
    for path in sorted(actual.keys() | baseline.keys()):
        for kind in KINDS:
            now, before = actual.get(path, {}).get(kind, 0), baseline.get(path, {}).get(kind, 0)
            if now != before:
                changes += 1
                print(f"  {path}: {kind} {before} -> {now}")
    totals = {kind: sum(entry.get(kind, 0) for entry in actual.values()) for kind in KINDS}
    print(f"{len(actual)} files with a notice of their own: " + ", ".join(f"{k} {v}" for k, v in totals.items()))
    print(f"{changes} changes from the baseline (report only).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
