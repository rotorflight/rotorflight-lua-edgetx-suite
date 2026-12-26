#!/usr/bin/env python3
"""File the pending release notes under their release in `Releases.md`.

A pull request does not write into `Releases.md`. It adds one file under
`release-notes/`, and that file carries the entry exactly as it would have stood in
`Releases.md`. Nothing in it names a version: which release a change belongs to is only
known when it is released, and a pull request that waited past a version bump used to
carry its entry under the release before -- or collided in `Releases.md` with every
other open pull request, because all of them inserted at the same place.

The file name says the section:

    release-notes/<short-name>.feature.md   ->  ### Features & Enhancements
    release-notes/<short-name>.fix.md       ->  ### Bug Fixes & Improvements
    release-notes/<short-name>.build.md     ->  ### Performance & Build System

At release time this script moves every pending file into `Releases.md`, under the
header of the version in `src/rfsuite/lib/version.lua` (created at the top if it is not
there yet, appended to if it is), one `###` block per section in the order above, and
deletes the files it filed. A final version also takes over the sections of its release
candidates (`# 2.4.0-RC1`, `# 2.4.0-RC2` into `# 2.4.0`), whether or not anything is
pending, so its one section holds everything. Where the commit that added a file names its pull request
-- `subject (#123)` for a squash, `Merge pull request #123 ...` for a merge commit --
the number is added to the entry unless the entry already names it.

    python bin/release/collect_release_notes.py              # file them, delete the files
    python bin/release/collect_release_notes.py --dry-run    # print what would be filed
    python bin/release/collect_release_notes.py --check      # validate the pending files
    python bin/release/collect_release_notes.py --require-empty   # fail while anything is left to file
    python bin/release/collect_release_notes.py --require-version 2.4.0   # fail unless version.lua says so
    python bin/release/collect_release_notes.py --self-test
"""

import argparse
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
NOTES_DIR = "release-notes"
RELEASES = "Releases.md"
VERSION_LUA = os.path.join("src", "rfsuite", "lib", "version.lua")

#: File-name suffix -> section header, in the order the sections are written.
SECTIONS = (
    ("feature", "Features & Enhancements"),
    ("fix", "Bug Fixes & Improvements"),
    ("build", "Performance & Build System"),
)
KINDS = dict(SECTIONS)

NAME_RE = re.compile(r"^[a-z0-9][a-z0-9._-]*\.(%s)\.md$" % "|".join(KINDS))
SQUASH_RE = re.compile(r"\(#(\d+)\)\s*$")
MERGE_RE = re.compile(r"^Merge pull request #(\d+)\b")
#: The line that opens a fenced code block, and what stands before it: blanks and list markers.
#: Behind backticks no more of them may follow.
FENCE_RE = re.compile(r"^((?:[ \t]|[-*+][ \t]|\d+[.)][ \t])*)(`{3,}(?=[^`]*$)|~{3,})")


def read_text(path):
    with open(path, "rb") as fh:
        raw = fh.read()
    newline = "\r\n" if b"\r\n" in raw else "\n"
    return raw.decode("utf-8").replace("\r\n", "\n"), newline


def write_text(path, text, newline):
    with open(path, "wb") as fh:
        fh.write(text.replace("\n", newline).encode("utf-8"))


def read_version(root):
    """The version string lib/version.lua builds, read off its lines. SUITE_PATCH and RC are
    optional: a missing line counts as 0, and 0 is not shown."""
    text, _ = read_text(os.path.join(root, VERSION_LUA))

    def number(name, optional=False):
        m = re.search(r"^M\.%s\s*=\s*(\d+)" % name, text, re.MULTILINE)
        if not m and not optional:
            raise SystemExit("%s: no M.%s = <number>" % (VERSION_LUA, name))
        return int(m.group(1)) if m else 0

    version = "%d.%d.%d" % (number("MAJOR"), number("MINOR"), number("PATCH"))
    if number("SUITE_PATCH", optional=True):
        version += ".%d" % number("SUITE_PATCH")
    if number("RC", optional=True):
        version += "-RC%d" % number("RC")
    return version


def pending(root):
    """Every file under release-notes/ except the README, sorted by name."""
    folder = os.path.join(root, NOTES_DIR)
    if not os.path.isdir(folder):
        return []
    return sorted(n for n in os.listdir(folder)
                  if n.lower() != "readme.md" and os.path.isfile(os.path.join(folder, n)))


def problems(name, text):
    """What is wrong with one pending file, as a list of sentences; empty when it is fine."""
    out = []
    if not NAME_RE.match(name):
        out.append("the name must be <short-name>.<%s>.md, lower case" % "|".join(KINDS))
    lines = text.strip("\n").split("\n") if text.strip() else []
    if not lines:
        out.append("the file is empty")
        return out
    if not lines[0].startswith("- "):
        out.append("the entry must start with a list item, '- '")
    for line in lines:
        if line.startswith("#"):
            out.append("no headers: the section comes from the file name, the version from the release")
            break
    for line in lines:
        if line.startswith("***"):
            out.append("no '***' line: the release-notes extractor reads it as the end of a section")
            break
    return out


def pr_number(root, relpath):
    """The pull request that added `relpath`, read off the first-parent history, or None."""
    out = subprocess.run(
        ["git", "log", "--first-parent", "--diff-filter=A", "--format=%s", "--", relpath],
        cwd=root, capture_output=True, text=True)
    if out.returncode != 0:
        return None
    subjects = [s for s in out.stdout.splitlines() if s.strip()]
    if not subjects:
        return None
    subject = subjects[-1]  # the oldest: the commit that first added the file
    m = SQUASH_RE.search(subject) or MERGE_RE.match(subject)
    return m.group(1) if m else None


def with_number(entry, number):
    """Add `(#N)` to the entry's bold title, the way the entries in Releases.md carry it,
    or to the end of the first line where the entry has no bold title."""
    if not number:
        return entry
    lines = entry.split("\n")
    first = lines[0]
    if re.search(r"#%s\b" % number, first):
        return entry
    m = re.match(r"^(- \*\*)(.+?)(\*\*.*)$", first)
    if m:
        lines[0] = "%s%s (#%s)%s" % (m.group(1), m.group(2).rstrip(), number, m.group(3))
    else:
        lines[0] = "%s (#%s)" % (first.rstrip(), number)
    return "\n".join(lines)


def render(entries):
    """entries: list of (kind, text). Returns the markdown of the new blocks."""
    blocks = []
    for kind, header in SECTIONS:
        items = [text for k, text in entries if k == kind]
        if items:
            blocks.append("### %s\n\n%s\n" % (header, "\n".join(items)))
    return "\n".join(blocks)


def insert(releases_text, version, blocks):
    """Put `blocks` at the end of the `# version` section, creating it at the top if absent."""
    lines = releases_text.split("\n")
    start = section_start(lines, version)
    if start is None:
        return "# %s\n\n%s\n%s" % (version, blocks, releases_text)
    end = section_end(lines, start)
    head = "\n".join(lines[:end]).rstrip("\n")
    tail = "\n".join(lines[end:])
    return "%s\n\n%s\n%s" % (head, blocks, tail)


def section_start(lines, version):
    """The line of the `# version` header, or None. A header starts its line, as the notes
    extractor and candidates() read it: indented, the same text belongs to a note."""
    return next((i for i, line in enumerate(lines)
                 if line.startswith("# ") and line.rstrip() == "# " + version), None)


def section_end(lines, start):
    return next((i for i in range(start + 1, len(lines))
                 if lines[i].startswith("# ") or lines[i].startswith("***")), len(lines))


def candidates(releases_text, version):
    """The release candidates of `version` that have a section of their own, lowest number
    first. A candidate has none itself, and 2.4.0 does not own 2.4.0.1-RC1."""
    found = re.findall(r"^# (%s-RC(\d+))[^\S\n]*$" % re.escape(version), releases_text, re.MULTILINE)
    return [name for name, _ in sorted(found, key=lambda m: int(m[1]))]


def take_section(releases_text, version):
    """Cut the `# version` section out. Returns the text without it, and its body."""
    lines = releases_text.split("\n")
    start = section_start(lines, version)
    end = section_end(lines, start)
    return "\n".join(lines[:start] + lines[end:]), "\n".join(lines[start + 1:end])


def split_sections(body):
    """`body` cut in front of each `### ` line. Not inside a fenced code block at the left edge,
    where such a line is text: the fence ends with its own character, at least as many of them and
    nothing behind, or with the body. An indented fence holds no header back, as a line at the left
    edge ends the list item it belongs to; it is followed so that its end is not taken for a start."""
    parts, fence, indented = [[]], None, False
    for line in body.split("\n"):
        if line.startswith("### ") and (not fence or indented):
            parts.append([])
            fence = None
        elif fence:
            # At most three blanks before the end, but in a list item they count from its own edge.
            if re.match(r"^%s%s{%d,}[ \t]*$" % (r"[ \t]*" if indented else " {0,3}", fence[0], len(fence)), line):
                fence = None
        else:
            opened = FENCE_RE.match(line)
            if opened:
                indented, fence = opened.group(1) != "", opened.group(2)
        parts[-1].append(line)
    return ["\n".join(lines) for lines in parts]


def merge(bodies):
    """One body out of several, each `###` header once: the sections in the order above,
    after anything a maintainer wrote under a header of its own or under none."""
    order = [header for _, header in SECTIONS]
    groups = {}
    for body in bodies:
        for part in split_sections(body):
            header, text = None, part
            if part.startswith("### "):
                header, _, text = part[4:].partition("\n")
                header = header.strip()
            if header:
                groups.setdefault(header, [])  # stays without any text too
            if text.strip():
                groups.setdefault(header, []).append(text.strip("\n"))
    blocks = []
    for header in sorted(groups, key=lambda h: order.index(h) if h in order else -1 if h else -2):
        text = ""
        for more in groups[header]:
            text += ("" if not text else "\n" if more.startswith("- ") else "\n\n") + more
        blocks.append("\n\n".join(part for part in ("### " + header if header else "", text) if part) + "\n")
    return "\n".join(blocks)


def collect(root, version, dry_run=False, out=sys.stdout):
    names = pending(root)
    path = os.path.join(root, RELEASES)
    text, newline = read_text(path)
    earlier = candidates(text, version)
    if not names and not earlier:
        print("no pending release notes under %s/" % NOTES_DIR, file=out)
        return 0
    bad = 0
    entries = []
    for name in names:
        rel = "%s/%s" % (NOTES_DIR, name)
        note, _ = read_text(os.path.join(root, rel))
        issues = problems(name, note)
        if issues:
            bad += 1
            print("%s: %s" % (rel, "; ".join(issues)), file=out)
            continue
        kind = NAME_RE.match(name).group(1)
        entries.append((kind, with_number(note.strip("\n"), pr_number(root, rel))))
    if bad:
        print("%d file(s) refused, nothing filed" % bad, file=out)
        return 1

    blocks = render(entries)
    if earlier:
        bodies = []
        for name in earlier:
            text, body = take_section(text, name)
            bodies.append(body)
        blocks = merge(bodies + [blocks])
    if dry_run:
        print("# %s\n\n%s" % (version, blocks), file=out)
        return 0

    write_text(path, insert(text, version, blocks), newline)
    for name in names:
        os.remove(os.path.join(root, NOTES_DIR, name))
    print("filed %d release note(s)%s under # %s in %s" % (
        len(names), " and the sections of " + ", ".join(earlier) if earlier else "", version, RELEASES), file=out)
    return 0


def check(root, out=sys.stdout):
    names = pending(root)
    bad = 0
    for name in names:
        rel = "%s/%s" % (NOTES_DIR, name)
        text, _ = read_text(os.path.join(root, rel))
        issues = problems(name, text)
        if issues:
            bad += 1
            print("FAIL  %s: %s" % (rel, "; ".join(issues)), file=out)
    print("%d pending release note(s), %d refused" % (len(names), bad), file=out)
    return 1 if bad else 0


def require_empty(root, out=sys.stdout):
    names = pending(root)
    version = read_version(root)
    earlier = candidates(read_text(os.path.join(root, RELEASES))[0], version)
    if not names and not earlier:
        print("no pending release notes", file=out)
        return 0
    if names:
        print("%d release note(s) are still pending under %s/ and would be missing from this "
              "release:" % (len(names), NOTES_DIR), file=out)
        for name in names:
            print("  %s/%s" % (NOTES_DIR, name), file=out)
    if earlier:
        print("%s still has the notes of %s in sections of their own; they would be missing from "
              "%s." % (RELEASES, ", ".join(earlier), version), file=out)
    print("Run python bin/release/collect_release_notes.py and commit the result before tagging.",
          file=out)
    return 1


def require_version(root, version, out=sys.stdout):
    found = read_version(root)
    if found == version:
        print("version.lua names %s" % version, file=out)
        return 0
    print("The tag names %s, %s names %s: the installed suite would show another version than its "
          "release." % (version, VERSION_LUA.replace(os.sep, "/"), found), file=out)
    return 1


# --- self-test ---------------------------------------------------------------------------

def _git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True)


def _write(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


def self_test():
    """Build a throw-away repository with a squash merge, a merge commit and a direct
    commit, collect, and compare against what is known without running anything. The
    refusal cases are the point: a check that cannot go red proves nothing."""
    failures = []

    def expect(what, ok):
        print("  %s  %s" % ("ok  " if ok else "FAIL", what))
        if not ok:
            failures.append(what)

    # Pure cases first: the file checks.
    expect("a well-formed file is accepted",
           problems("x.fix.md", "- **A fix (`lib/a.lua`)**: it works.\n") == [])
    expect("an unknown section suffix is refused",
           problems("x.misc.md", "- entry\n") != [])
    expect("an empty file is refused", problems("x.fix.md", "\n") != [])
    expect("a version header inside the file is refused",
           problems("x.fix.md", "- entry\n# 0.2.1\n") != [])
    expect("a '***' line is refused", problems("x.fix.md", "- entry\n***\n") != [])
    expect("an entry that is not a list item is refused",
           problems("x.fix.md", "Some prose.\n") != [])
    expect("(#N) goes inside the closing bold marker",
           with_number("- **Title (`a.lua`)**:", "12") == "- **Title (`a.lua`) (#12)**:")
    expect("an entry that already names its number keeps it as it is",
           with_number("- **Title (#12)**:", "12") == "- **Title (#12)**:")
    expect("no number, no change", with_number("- **Title**:", None) == "- **Title**:")

    with tempfile.TemporaryDirectory() as root:
        _git(root, "init", "-q", "-b", "master")
        _git(root, "config", "user.email", "test@example.invalid")
        _git(root, "config", "user.name", "test")
        _git(root, "config", "commit.gpgsign", "false")
        _write(root, VERSION_LUA, "local M = {}\nM.MAJOR = 0\nM.MINOR = 2\nM.PATCH = 1\nreturn M\n")
        _write(root, RELEASES, "# 0.2.1\n\n### Features & Enhancements\n\n- **Existing (#1)**:\n"
                               "  - kept.\n\n# 0.2.0\n\n### Bug Fixes & Improvements\n\n- **Old**\n")
        _write(root, NOTES_DIR + "/README.md", "how to\n")
        _git(root, "add", "-A")
        _git(root, "commit", "-q", "-m", "base")

        # A squash merge: the subject ends in (#41).
        _write(root, NOTES_DIR + "/squash.feature.md", "- **Squashed (`lib/a.lua`)**:\n  - detail.\n")
        _git(root, "add", "-A")
        _git(root, "commit", "-q", "-m", "feat: a squashed change (#41)")

        # A merge commit: the file is added on a side branch whose own commit names nothing.
        _git(root, "checkout", "-q", "-b", "side")
        _write(root, NOTES_DIR + "/merged.fix.md", "- **Merged (`lib/b.lua`)**: fixed.\n")
        _git(root, "add", "-A")
        _git(root, "commit", "-q", "-m", "fix: the side change")
        _git(root, "checkout", "-q", "master")
        _git(root, "merge", "-q", "--no-ff", "side", "-m", "Merge pull request #42 from someone/side")

        # A direct commit with no number at all.
        _write(root, NOTES_DIR + "/direct.build.md", "- **Direct**: built.\n")
        _git(root, "add", "-A")
        _git(root, "commit", "-q", "-m", "build: a direct commit")

        expect("the squash merge's number is found",
               pr_number(root, NOTES_DIR + "/squash.feature.md") == "41")
        expect("the merge commit's number is found, not the side commit's subject",
               pr_number(root, NOTES_DIR + "/merged.fix.md") == "42")
        expect("a commit that names no pull request gives no number",
               pr_number(root, NOTES_DIR + "/direct.build.md") is None)
        expect("the version is read from version.lua", read_version(root) == "0.2.1")
        base = "local M = {}\nM.MAJOR = 2\nM.MINOR = 4\nM.PATCH = 0\n"
        for lines, want in (("M.SUITE_PATCH = 0\nM.RC = 0\n", "2.4.0"),
                            ("M.SUITE_PATCH = 0\nM.RC = 1\n", "2.4.0-RC1"),
                            ("M.SUITE_PATCH = 1\nM.RC = 0\n", "2.4.0.1"),
                            ("M.SUITE_PATCH = 12\nM.RC = 2\n", "2.4.0.12-RC2")):
            with tempfile.TemporaryDirectory() as other:
                _write(other, VERSION_LUA, base + lines + "return M\n")
                expect("version.lua reads as %s" % want, read_version(other) == want)
                with open(os.devnull, "w") as null:
                    expect("--require-version accepts %s" % want, require_version(other, want, null) == 0)
                    expect("--require-version refuses anything longer or shorter than %s" % want,
                           all(require_version(other, tag, null) == 1 for tag in (want + "-RC9", want[:-1], "2.4", "")))

        # Through the command line, on a copy: a mode that is not reached would file the notes instead.
        with tempfile.TemporaryDirectory() as other:
            _write(other, VERSION_LUA, base + "M.SUITE_PATCH = 0\nM.RC = 1\nreturn M\n")
            script = os.path.join(other, "bin", "release", "collect.py")
            _write(other, "bin/release/collect.py", read_text(os.path.abspath(__file__))[0])
            codes = [subprocess.run([sys.executable, script, "--require-version", tag], capture_output=True).returncode
                     for tag in ("2.4.0-RC1", "2.4.0", "")]
        expect("the command line passes the verdict of --require-version on", codes == [0, 1, 1])

        with open(os.devnull, "w") as null:
            expect("--require-empty fails while files are pending", require_empty(root, null) == 1)
            expect("--check accepts the pending files", check(root, null) == 0)
            rc = collect(root, read_version(root), out=null)
        expect("collecting succeeds", rc == 0)

        text, _ = read_text(os.path.join(root, RELEASES))
        want = ("# 0.2.1\n\n### Features & Enhancements\n\n- **Existing (#1)**:\n  - kept.\n\n"
                "### Features & Enhancements\n\n- **Squashed (`lib/a.lua`) (#41)**:\n  - detail.\n\n"
                "### Bug Fixes & Improvements\n\n- **Merged (`lib/b.lua`) (#42)**: fixed.\n\n"
                "### Performance & Build System\n\n- **Direct**: built.\n\n"
                "# 0.2.0\n\n### Bug Fixes & Improvements\n\n- **Old**\n")
        expect("the entries land at the end of the 0.2.1 section, in section order", text == want)
        if text != want:
            print("        got:")
            print("\n".join("        | " + l for l in text.split("\n")))
        expect("the filed files are deleted and the README stays",
               os.listdir(os.path.join(root, NOTES_DIR)) == ["README.md"])
        with open(os.devnull, "w") as null:
            expect("--require-empty passes once they are filed", require_empty(root, null) == 0)

        # A version with no header yet gets one at the top.
        _write(root, NOTES_DIR + "/next.fix.md", "- **Next**: fixed.\n")
        with open(os.devnull, "w") as null:
            collect(root, "0.2.2", out=null)
        text, _ = read_text(os.path.join(root, RELEASES))
        expect("a release with no header yet gets one at the top",
               text.startswith("# 0.2.2\n\n### Bug Fixes & Improvements\n\n- **Next**: fixed.\n\n# 0.2.1\n"))

        # From candidate to final: the final's section holds every note, whatever came before it.
        def release(patch, rc, notes=()):
            """Set version.lua, add `notes`, collect. Returns the version and Releases.md."""
            _write(root, VERSION_LUA, base + "M.SUITE_PATCH = %d\nM.RC = %d\nreturn M\n" % (patch, rc))
            for name, entry in notes:
                _write(root, "%s/%s.md" % (NOTES_DIR, name), entry + "\n")
            with open(os.devnull, "w") as null:
                before = require_empty(root, null)
                collect(root, read_version(root), out=null)
                after = require_empty(root, null)
            return read_text(os.path.join(root, RELEASES))[0], before, after

        def reset(text=""):
            _write(root, RELEASES, text + "# 0.2.2\n\n- old\n")

        rc1 = (("one.fix", "- **One**"), ("two.build", "- **Two**:\n  - detail."))
        rc2 = (("three.feature", "- **Three**"), ("four.fix", "- **Four**"))
        both = ("# 2.4.0\n\n### Features & Enhancements\n\n- **Three**\n\n"
                "### Bug Fixes & Improvements\n\n- **One**\n- **Four**\n%s\n"
                "### Performance & Build System\n\n- **Two**:\n  - detail.\n\n# 0.2.2\n\n- old\n")
        reset()
        release(0, 1, rc1)
        text, _, after = release(0, 2, rc2)
        expect("each candidate keeps a section of its own until the final",
               text.startswith("# 2.4.0-RC2\n") and "\n# 2.4.0-RC1\n" in text and after == 0)
        text, before, after = release(0, 0)
        expect("a final with nothing pending gets the notes of all its candidates in one section",
               text == both % "")
        expect("--require-empty fails on a final until the candidates are taken over", (before, after) == (1, 0))
        expect("collecting a final twice changes nothing", release(0, 0)[0] == text)
        reset()
        release(0, 1, rc1)
        release(0, 2, rc2)
        text = release(0, 0, (("late.fix", "- **Late**"),))[0]
        expect("a note still pending at the final joins the candidates' notes", text == both % "- **Late**\n")
        reset()
        release(1, 1, rc1)
        text, before, _ = release(0, 0)
        expect("2.4.0 leaves the notes of 2.4.0.1-RC1 alone", text.startswith("# 2.4.0.1-RC1\n") and before == 0)
        text = release(1, 0)[0]
        expect("2.4.0.1 takes them over", text.startswith("# 2.4.0.1\n") and "-RC" not in text)
        reset("# 2.4.0-RC10\n\n### Bug Fixes & Improvements\n\n- ten\n\n"
              "# 2.4.0-RC9\n\nHello.\n\n### Please test\n\nThis.\n\n### Bug Fixes & Improvements\n\n- nine\n\n")
        expect("candidates are read in the order of their numbers, and a maintainer's own words stay on top",
               release(0, 0)[0] == "# 2.4.0\n\nHello.\n\n### Please test\n\nThis.\n\n"
                                   "### Bug Fixes & Improvements\n\n- nine\n- ten\n\n# 0.2.2\n\n- old\n")
        # A header line in a fenced example is text. Both candidates have fixes, so a header that is taken for text,
        # or text that is taken for a header, puts them in another place.
        fixes = "### Bug Fixes & Improvements\n\n"
        for what, text, ends in (
                ("in backticks", "```\n### Example\nprint(1)\n```", True),
                ("in tildes, with backticks inside", "~~~\n### Example\n```\n### More\n~~~", True),
                ("in a longer fence, with a shorter one inside", "````md\n### Example\n```\n### More\n````", True),
                ("in a fence with a longer end", "```\n### Example\n`````  ", True),
                ("behind a line that only looks like the end", "```\n### Example\n``` no\n### More\n```", True),
                ("behind a fence in a list item",
                 "1. so\n    ```lua\n    x = 1\n    ```\n\n```\n### Example\n```", True),
                ("behind one left open there and a header",
                 "- so\n  ```lua\n  x = 1\n\n### Known issues\n\n```\n### Example\n```", True),
                ("in a fence that shows a list item with one",
                 "```md\n1. so\n    ```lua\n    x = 1\n    ```\n### Example\n```", True),
                ("in a fence left open", "```\n### Example\nprint(1)", False)):
            reset("# 2.4.0-RC2\n\n### Please test\n\n%s\n\n%s- two\n\n# 2.4.0-RC1\n\n%s- one\n\n" % (text, fixes, fixes))
            tail = "%s- one\n- two\n\n" % fixes if ends else "%s- two\n\n%s- one\n\n" % (fixes, fixes)
            expect("a header line %s stays text" % what,
                   release(0, 0)[0] == "# 2.4.0\n\n### Please test\n\n%s\n\n%s# 0.2.2\n\n- old\n" % (text, tail))
        # And what is no fence, or one that ends with its list item, holds no header back.
        for what, text in (("backticks in a line", "- ```inline``` words"),
                           ("a line of backticks around words", "```inline``` words"),
                           ("a fence as a list item", "- ```lua\n  x = 1\n  ```"),
                           ("a fence in a list item", "- so\n  ```lua\n  x = 1\n  ```"),
                           ("one left open there", "- so\n  ```lua\n  x = 1"),
                           ("one with its end further in", "- so\n  ```lua\n  x = 1\n    ```"),
                           ("one with its end at the left edge", "- so\n  ```lua\n  x = 1\n```"),
                           ("a fence as a list item, its end at the left edge", "- ```lua\n  x = 1\n```"),
                           ("the same with tildes in a numbered list", "- so\n  1. ~~~\n     x = 1\n~~~")):
            features = "### Features & Enhancements\n\n"
            reset("# 2.4.0-RC2\n\n%s- more\n\n%s- two\n\n# 2.4.0-RC1\n\n%s%s\n\n%s- one\n\n" % (
                features, fixes, features, text, fixes))
            expect("%s: the sections behind it stay sections" % what,
                   release(0, 0)[0] == "# 2.4.0\n\n%s%s\n- more\n\n%s- one\n- two\n\n# 0.2.2\n\n- old\n" % (
                       features, text, fixes))
        reset("# 2.4.0-RC2\n\n### Please test\n\n```\n  # 2.4.0-RC1\n```\n\n"
              "# 2.4.0-RC1\n\n### Bug Fixes & Improvements\n\n- one\n\n")
        text, _, after = release(0, 0)
        expect("an indented version line in a code example is no header of a candidate",
               text == "# 2.4.0\n\n### Please test\n\n```\n  # 2.4.0-RC1\n```\n\n"
                       "### Bug Fixes & Improvements\n\n- one\n\n# 0.2.2\n\n- old\n" and after == 0)
        reset("# 2.4.0-RC1\n\n### Bug Fixes & Improvements\n\n- one\n\n# 0.2.3\n\n```\n  # 2.4.0\n```\n\n")
        expect("nor is one the header of the final",
               release(0, 0)[0] == "# 2.4.0\n\n### Bug Fixes & Improvements\n\n- one\n\n"
                                   "# 0.2.3\n\n```\n  # 2.4.0\n```\n\n# 0.2.2\n\n- old\n")
        expect("a blank of any kind behind the version changes nothing",
               candidates("# 2.4.0-RC1\u00a0\n# 2.4.0-RC2 \t\n", "2.4.0") == ["2.4.0-RC1", "2.4.0-RC2"])
        reset("# 2.4.0-RC2\n\n### Known issues\n\n### Please test\n\nTwo.\n\n"
              "# 2.4.0-RC1\n\n### Please test\n\n### Bug Fixes & Improvements\n\n- one\n\n")
        expect("a header without text stays, once",
               release(0, 0)[0] == "# 2.4.0\n\n### Please test\n\nTwo.\n\n### Known issues\n\n"
                                   "### Bug Fixes & Improvements\n\n- one\n\n# 0.2.2\n\n- old\n")
        # Three candidates, a final header that is there already, CRLF, and --dry-run first.
        three = ("# 2.4.0-RC3\n\n### Please test\n\nThree.\n\n# 2.4.0-RC2\n\n### Please test\n\nTwo.\n\n"
                 "# 2.4.0-RC1\n\n### Bug Fixes & Improvements\n\n- one\n\n# 0.2.2\n\n- old\n")
        want = ("# 2.4.0\n\n### Bug Fixes & Improvements\n\n- zero\n\n### Please test\n\nTwo.\n\nThree.\n\n"
                "### Bug Fixes & Improvements\n\n- one\n\n# 0.2.2\n\n- old\n")
        path = os.path.join(root, RELEASES)
        write_text(path, "# 2.4.0\n\n### Bug Fixes & Improvements\n\n- zero\n\n" + three, "\r\n")
        with open(path, "rb") as fh:
            before = fh.read()
        with open(os.devnull, "w") as null:
            collect(root, "2.4.0", dry_run=True, out=null)
        with open(path, "rb") as fh:
            expect("--dry-run on a final writes nothing", fh.read() == before)
        release(0, 0)
        with open(path, "rb") as fh:
            expect("a final section that exists keeps its place and its text, and the line ends stay",
                   fh.read() == want.replace("\n", "\r\n").encode("utf-8"))
        reset()
        text, before, _ = release(0, 0)
        expect("a final with no candidate and nothing pending gets no section", "# 2.4.0" not in text and before == 0)

        # A refused file stops the whole run: nothing is half filed.
        reset("# 0.2.2-RC1\n\n- candidate\n\n")
        _write(root, NOTES_DIR + "/Bad Name.md", "- entry\n")
        _write(root, NOTES_DIR + "/good.fix.md", "- **Good**: fine.\n")
        before, _ = read_text(os.path.join(root, RELEASES))
        with open(os.devnull, "w") as null:
            expect("--check fails on a refused file", check(root, null) == 1)
            expect("collecting refuses when any file is refused", collect(root, "0.2.2", out=null) == 1)
        after, _ = read_text(os.path.join(root, RELEASES))
        expect("a refused run leaves Releases.md and the files untouched",
               before == after and "good.fix.md" in os.listdir(os.path.join(root, NOTES_DIR)))

    if failures:
        print("\n%d self-test case(s) failed -- this script proves nothing." % len(failures))
        return 1
    print("\nAll cases passed, and the refusals were reached: the checks can go red.")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="print what would be filed")
    mode.add_argument("--check", action="store_true", help="validate the pending files")
    mode.add_argument("--require-empty", action="store_true",
                      help="fail while a release note or a candidate's section is not filed yet (used on a release tag)")
    mode.add_argument("--require-version", metavar="VERSION",
                      help="fail unless version.lua names VERSION (used on a release tag)")
    mode.add_argument("--self-test", action="store_true", help="run the control and exit")
    ap.add_argument("--version", help="the release to file under (default: version.lua)")
    args = ap.parse_args(argv)

    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    if args.self_test:
        return self_test()
    if args.check:
        return check(ROOT)
    if args.require_empty:
        return require_empty(ROOT)
    if args.require_version is not None:
        return require_version(ROOT, args.require_version)
    return collect(ROOT, args.version or read_version(ROOT), dry_run=args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
