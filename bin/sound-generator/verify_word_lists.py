#!/usr/bin/env python3
"""The word lists of the announcements hold what the packs play, entry by entry.

    python3 bin/sound-generator/verify_word_lists.py
    python3 bin/sound-generator/verify_word_lists.py --self-test    each fault below goes red

Red are: no English list or an empty one, a pack without a list, a list that is no JSON, two entries run into one (JSON readers keep the second and drop the
first without a word), a file named twice or unknown to en.json, and a pack whose recordings are not
the ones its list names. What a list lacks against en.json and what has no translation yet is said,
not refused: an unfinished list is no fault. A list without a pack is a language still to be recorded.
"""

import argparse
import contextlib
import io
import json
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read_list(path):
    """The entries of a list, and what is wrong with it as text."""
    problems = []

    def entry(pairs):
        if len(dict(pairs)) != len(pairs):
            files = " and ".join(str(value) for key, value in pairs if key == "file")
            problems.append(f"an entry names a key twice, often two entries run into one that need braces of their own: {files}")
        return dict(pairs)

    try:
        entries = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=entry)
    except (OSError, ValueError) as error:
        return [], [f"cannot be read: {error}"]
    if not isinstance(entries, list):
        return [], problems + ["is no list of announcements"]
    usable = []
    for number, item in enumerate(entries, 1):
        if isinstance(item, dict) and isinstance(item.get("file"), str) and item["file"]:
            usable.append(item)
        else:
            problems.append(f"names no file in entry {number}: {json.dumps(item, ensure_ascii=False)[:80]}")
    entries = usable
    names = [item["file"] for item in entries]
    problems += [f"names {name} twice" for name in sorted({n for n in names if names.count(n) > 1})]
    return entries, problems


def verify(lists, packs):
    """(problems, one line for each list) of the lists in one folder and the packs in another."""
    problems, lines = [], []
    master = {item.get("file") for item in read_list(lists / "en.json")[0]}
    if not master:
        problems.append("en.json names no announcement, and every other list is compared with it")
    recorded = sorted(folder.name for folder in packs.iterdir() if folder.is_dir()) if packs.is_dir() else []
    if "en" not in recorded:
        problems.append("there is no English pack to compare the lists with")
    problems += [f"the pack {name} has no list {name}.json" for name in recorded if not (lists / f"{name}.json").is_file()]
    for path in sorted(lists.glob("*.json")):
        entries, wrong = read_list(path)
        names = {item.get("file") for item in entries}
        wrong += [f"names {name}, which en.json does not" for name in sorted(names - master)]
        pack = packs / path.stem
        if pack.is_dir():
            there = {file.relative_to(pack).as_posix() for file in pack.rglob("*.wav") if file.is_file()}
            wrong += [f"names {name}, and the pack has no such file" for name in sorted(names - there)]
            wrong += [f"has no entry for {name}, which the pack holds" for name in sorted(there - names)]
        problems += [f"{path.name} {text}" for text in wrong]
        untranslated = sum(item.get("translation") is None for item in entries)
        lines.append(f"{path.name}: {len(entries)} entries, {untranslated} without a translation"
                     + ("" if pack.is_dir() else ", no pack yet")
                     + "".join(f"\n    not in this list: {name}" for name in sorted(master - names)))
    return problems, lines


def report(lists, packs):
    """Print what `verify` finds; the exit status, 1 with a problem or without a single list."""
    problems, lines = verify(lists, packs)
    print("\n".join(lines))
    for problem in problems:
        print("FAIL " + problem)
    return 1 if problems or not lines else 0


def self_test():
    good = [{"file": name, "english": name, "translation": name, "needs_translation": False} for name in ("a.wav", "b.wav")]
    text = json.dumps(good)
    merged = text.replace("}, {", ", ")
    cases = (
        ("lists and packs that agree", text, ("a.wav", "b.wav"), None),
        ("two entries run into one", merged, ("a.wav", "b.wav"), "a.wav and b.wav"),
        ("a file named twice", json.dumps(good + good[:1]), ("a.wav", "b.wav"), "names a.wav twice"),
        ("a recording without an entry", text, ("a.wav", "b.wav", "c.wav"), "no entry for c.wav"),
        ("an entry without a recording", text, ("a.wav",), "names b.wav, and the pack"),
        ("a folder in place of a recording", text, ("a.wav",), "names b.wav, and the pack"),
        ("a list that is an object", "{}", ("a.wav", "b.wav"), "xx.json is no list of announcements"),
        ("an entry that is only a name", '["a.wav"]', ("a.wav", "b.wav"), "names no file in entry 1"),
        ("an entry without a file", json.dumps(good + [{"english": "c"}]), ("a.wav", "b.wav"), "names no file in entry 3"),
        ("a file en.json does not know", json.dumps(good + [dict(good[0], file="c.wav")]), ("a.wav", "b.wav", "c.wav"),
         "names c.wav, which en.json does not"),
        ("green on a shorter list with its own recordings", json.dumps(good[:1]), ("a.wav",), None),
        ("a pack without a list", text, ("a.wav", "b.wav"), "the pack xx has no list"),
        ("an empty English list", text, ("a.wav", "b.wav"), "en.json names no announcement"),
        ("no recordings at all", text, ("a.wav", "b.wav"), "no English pack"),
        ("a list that is no JSON", text[:-1], ("a.wav", "b.wav"), "cannot be read"),
    )
    failed = 0
    for label, other, files, want in cases:
        with tempfile.TemporaryDirectory() as folder:
            lists, packs = Path(folder) / "json", Path(folder) / "audio"
            for code, names, content in (("en", ("a.wav", "b.wav"), text), ("xx", files, other)):
                (packs / code).mkdir(parents=True)
                lists.mkdir(exist_ok=True)
                (lists / f"{code}.json").write_text(content, encoding="utf-8")
                for name in names:
                    (packs / code / name).write_bytes(b"x")
            if label == "a pack without a list":
                (lists / "xx.json").unlink()
            if label == "an empty English list":
                (lists / "en.json").write_text("[]", encoding="utf-8")
            if label == "no recordings at all":
                shutil.rmtree(packs)
            if label == "a folder in place of a recording":
                (packs / "xx" / "b.wav").mkdir()
            problems = verify(lists, packs)[0]
            with contextlib.redirect_stdout(io.StringIO()) as printed:
                status = report(lists, packs)
        found = not problems if want is None else any(want in problem for problem in problems)
        # What is found has to be printed and to end the run red, or CI would not see it.
        ok = found and status == (want is not None) and (want is None or f"FAIL {problems[0]}" in printed.getvalue())
        print(f"{'ok  ' if ok else 'FAIL'} {label}" + ("" if ok else f": {problems}"))
        failed += not ok
    return failed


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--self-test", action="store_true")
    if parser.parse_args().self_test:
        return 1 if self_test() else 0
    return report(ROOT / "bin/sound-generator/json", ROOT / "src/rfsuite/audio")


if __name__ == "__main__":
    sys.exit(main())
