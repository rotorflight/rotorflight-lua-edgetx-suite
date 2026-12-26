"""Census of settings and possible write sites in Lua source.

Counts are by file and kind. The opt-in check guards new direct write sites
against an explicit list of existing exceptions. Ambiguous sites still require
source review; this is a lexical check, not a Lua interpreter.
"""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin/docs"))
from lua_source import Lua, LuaSourceError, literal  # noqa: E402

BASELINE = ROOT / "bin/settings/write_sites_baseline.json"
POLICY = ROOT / "bin/settings/direct_write_exceptions.json"
DIRECT_WRITES = {"msp-queue-write", "msp-send-write", "model-store-call", "transport-parameter-write", "file-write-mode"}
IDENTIFIER = re.compile(r"[A-Za-z_]\w*\Z")
NUMBER = re.compile(r"(?:0[xX][0-9a-fA-F]+|[0-9]+)\Z")
API_DIRECTORY = "src/rfsuite/tasks/msp/api/"
MODEL_STORE_WRAPPERS = {"recordModelName", "applyChanges", "initializeChanges", "recordConnectedName"}


def compact(tokens):
    return "".join(token.value for token in tokens)


def number(tokens):
    # The shared lexer splits a hex literal into two tokens. Keep its lexical
    # value intact here. Expressions such as `command | 0x1000` stay unknown.
    raw = compact(tokens)
    if not NUMBER.fullmatch(raw):
        return None
    if raw.lower().startswith("0x"):
        return int(raw, 16)
    return int(raw, 10)


def call_name(tokens, opening):
    """Return a dotted/colon callee plus its first token. Ignore declarations."""
    end = opening - 1
    if end < 0 or not IDENTIFIER.fullmatch(tokens[end].value):
        return "", opening
    start = end
    while start >= 2 and tokens[start - 1].value in (".", ":") and IDENTIFIER.fullmatch(tokens[start - 2].value):
        start -= 2
    if start > 0 and tokens[start - 1].value == "function":
        return "", start
    return compact(tokens[start:opening]), start


def table_fields(parsed, start):
    """Literal named or string-key fields, including Lua's semicolon separator."""
    fields, begin, end = {}, start + 1, parsed.pairs[start]
    i = begin
    while i <= end:
        if i == end or parsed.tokens[i].value in (",", ";"):
            part = parsed.tokens[begin:i]
            if len(part) >= 3 and part[1].value == "=":
                fields[part[0].value] = part[2:]
            elif len(part) >= 5 and part[0].value == "[" and part[2].value == "]" and part[3].value == "=":
                key = literal(part[1:2])
                if key is not None:
                    fields[key] = part[4:]
            begin = i + 1
        i = parsed.pairs.get(i, i) + 1
    return fields


def api_module(path):
    if path and "tasks/msp/api/" in path and path.endswith(".lua"):
        return path.rsplit("/", 1)[-1][:-4]
    return None


def api_inventory(root):
    """Read literal API declarations, including MSP2 hexadecimal commands."""
    registry, unresolved = {}, []
    for path in sorted((root / API_DIRECTORY).glob("*.lua")):
        try:
            parsed = Lua(path.read_text(encoding="utf-8-sig"))
        except (OSError, UnicodeError, LuaSourceError) as err:
            unresolved.append((path.relative_to(root).as_posix(), str(err)))
            continue
        for i, t in enumerate(parsed.tokens):
            if t.value != "{":
                continue
            fields = table_fields(parsed, i)
            if "command" in fields or "writeCommand" in fields:
                command = number(fields.get("command", []))
                write = number(fields.get("writeCommand", []))
                if command is not None or write is not None:
                    registry[path.stem] = {"command": command, "write": write}
                    break
    return registry, unresolved


def alias_inventory(parsed, registry):
    """Only explicit imports of named API files; no scope/dataflow inference."""
    possibilities = defaultdict(set)
    ts = parsed.tokens
    for i, t in enumerate(ts):
        if t.value != "(":
            continue
        _, start = call_name(ts, i)
        if start < 2 or ts[start - 1].value != "=" or not IDENTIFIER.fullmatch(ts[start - 2].value):
            continue
        args = parsed.split(i + 1, parsed.pairs[i])
        module = api_module(literal(args[0])) if args else None
        if module in registry:
            possibilities[ts[start - 2].value].add(module)
    return {name: registry[next(iter(modules))] for name, modules in possibilities.items() if len(modules) == 1}


def classify_command(tokens, aliases, writes, reads):
    """write, read or review. Ambiguous literal IDs count conservatively as writes."""
    if not tokens:
        return "review"
    if len(tokens) == 3 and tokens[1].value == ".":
        alias, member = tokens[0].value, tokens[2].value
        if member == "writeCommand":
            return "write"
        if member == "command" and alias in aliases:
            spec = aliases[alias]
            if spec["command"] is not None:
                return "write" if spec["command"] in writes else "read"
    if len(tokens) >= 2 and tokens[-2].value == "." and tokens[-1].value == "writeCommand":
        return "write"
    value = number(tokens)
    if value in writes:
        return "write"
    if value in reads:
        return "read"
    return "review"


def queue_message_index(name):
    """Message (or message-chain) position in known lexical queue helpers."""
    lower = name.lower().replace(":", ".")
    if lower in ("queuemessage", "enqueue"):
        return 2
    if lower == "queuechain":
        return 1
    if (lower.endswith(".add") and "queue" in lower) or lower == "q.add" or lower.endswith(".enqueue"):
        return 0
    return None


def pipeline_call(name):
    lower = name.lower().replace(":", ".")
    return lower.endswith(("pipeline.start", "pipeline.startapply", "pipeline.startbackground"))


def identity_call(name):
    return name.replace(":", ".").lower().endswith(".queueverifiedpagewrite")


def store_call(name):
    method = name.replace(":", ".").split(".")[-1]
    if method == "saveByMcuId":
        return "model-store-call"
    if method in MODEL_STORE_WRAPPERS:
        return "model-store-wrapper-call"
    if method == "savePreferences" or name in ("Preferences.save", "Preferences:save"):
        return "radio-settings-call"
    if method == "save" and "ModelPreferences" in name:
        return "model-store-wrapper-call"
    if method == "save" and ("." in name or ":" in name):
        return "save-method-review"
    return None


def scan(source, path, registry):
    parsed = Lua(source)
    ts = parsed.tokens
    aliases = alias_inventory(parsed, registry)
    writes = {v["write"] for v in registry.values() if v["write"] is not None}
    reads = {v["command"] for v in registry.values() if v["command"] is not None}
    sites = []
    groups = []
    recognized_refs = set()

    def add(kind, i):
        sites.append((kind, ts[i].line))

    def detect_call(name, args, i):
        kind = store_call(name)
        if kind:
            add(kind, i)
        elif name == "io.open":
            # Missing mode defaults to read; dynamic modes need inspection.
            if len(args) > 1:
                mode = literal(args[1])
                if mode is None:
                    add("file-mode-review", i)
                elif mode.startswith(("w", "a")) or "+" in mode:
                    add("file-write-mode", i)
        elif pipeline_call(name):
            add("save-pipeline-call", i)
        elif identity_call(name):
            if len(args) < 2 or not args[1] or args[1][0].value != "{":
                add("msp-identity-argument-review", i)
        elif queue_message_index(name) is not None:
            index = queue_message_index(name)
            if len(args) <= index or not args[index] or args[index][0].value != "{":
                add("msp-queue-argument-review", i)
        elif name.lower() == "queuewrite":
            # The known helpers build their messages later.
            add("msp-queue-argument-review", i)
        elif name.replace(":", ".").split(".")[-1] in ("mspSend", "sendRequest", "mspSendRequest", "crossfireTelemetryPush", "sportTelemetryPush"):
            command = args[0] if args else []
            if compact(command) == "CRSF_FRAMETYPE_PARAMETER_WRITE":
                add("transport-parameter-write", i)
            elif name.replace(":", ".").split(".")[-1] in ("sendRequest", "mspSendRequest") and classify_command(command, aliases, writes, reads) == "write":
                add("msp-send-write", i)
            else:
                add("transport-send-review", i)

    for i, token in enumerate(ts):
        while groups and i > groups[-1][0]:
            groups.pop()
        if token.value == "(":
            name, start = call_name(ts, i)
            groups.append((parsed.pairs[i], name))
            if not name:
                continue
            args = parsed.split(i + 1, parsed.pairs[i])
            detect_call(name, args, i)
            if store_call(name):
                recognized_refs.add(i - 1)
            # Protected calls to the named store/IO functions are writes too.
            if name in ("pcall", "xpcall") and args:
                callee = compact(args[0])
                if re.fullmatch(r"[A-Za-z_]\w*(?:[.:][A-Za-z_]\w*)*", callee):
                    detect_call(callee, args[1 if name == "pcall" else 2:], i)
                    if store_call(callee):
                        recognized_refs.add(i + len(args[0]))
        elif token.value == "{":
            fields = table_fields(parsed, i)
            if not ("command" in fields or "isWrite" in fields):
                continue
            context = [name for _, name in groups]
            via_pipeline = any(pipeline_call(name) for name in context)
            via_queue = any(queue_message_index(name) is not None for name in context)
            via_identity = any(identity_call(name) for name in context)
            # API tables declare command numbers. They are metadata, not actual
            # submitted messages. A nested call in an API module still counts.
            if path.startswith(API_DIRECTORY) and not via_pipeline and not via_queue and not via_identity:
                continue
            command = classify_command(fields.get("command", []), aliases, writes, reads)
            flag = compact(fields.get("isWrite", []))
            if command == "write" or flag == "true":
                kind = ("msp-pipeline-write" if via_pipeline else "msp-identity-write" if via_identity
                        else "msp-queue-write" if via_queue else "msp-write-descriptor")
                add(kind, i)
            elif (via_queue or via_pipeline or via_identity) and (command == "review" or flag not in ("", "false")):
                add("msp-command-review", i)
        elif token.value in ("command", "isWrite") and i >= 1 and i + 2 < len(ts) and ts[i - 1].value == "." and ts[i + 1].value == "=":
            # A post-construction assignment could complete a queued descriptor.
            # The report does not pretend to follow the object afterwards.
            if token.value == "isWrite" and ts[i + 2].value == "true":
                add("msp-field-review", i)
            elif token.value == "command":
                add("msp-field-review", i)

    for i, token in enumerate(ts):
        if token.value not in MODEL_STORE_WRAPPERS and token.value not in ("saveByMcuId", "savePreferences"):
            continue
        if i in recognized_refs:
            continue
        # A declaration is not by itself a caller. Any remaining reference may
        # be a type check, an indirect call or a function passed to an alias.
        if i + 1 < len(ts) and ts[i + 1].value == "(":
            continue
        if i + 1 < len(ts) and ts[i + 1].value == "=":
            continue
        add("store-reference-review", i)
    return sorted(sites, key=lambda site: (site[1], site[0]))


def inventory(root):
    registry, problems = api_inventory(root)
    counts = {}
    for path in sorted((root / "src").rglob("*.lua")):
        relative = path.relative_to(root).as_posix()
        try:
            sites = scan(path.read_text(encoding="utf-8-sig"), relative, registry)
        except (OSError, UnicodeError, LuaSourceError) as err:
            problems.append((relative, str(err)))
            continue
        if sites:
            counts[relative] = dict(sorted(Counter(kind for kind, _ in sites).items()))
    return counts, problems, registry


def deviations(actual, baseline):
    for path in sorted(actual.keys() | baseline.keys()):
        kinds = actual.get(path, {}).keys() | baseline.get(path, {}).keys()
        for kind in sorted(kinds):
            old = baseline.get(path, {}).get(kind, 0)
            new = actual.get(path, {}).get(kind, 0)
            if old != new:
                yield path, kind, old, new


def direct_write_violations(actual, exceptions):
    """Require explicit review of additions and removal of obsolete exceptions."""
    for path, entry in exceptions.items():
        if not isinstance(entry.get("reason"), str) or not entry["reason"].strip():
            raise ValueError(f"Missing exception rationale: {path}")
        for kind, count in entry["counts"].items():
            if kind not in DIRECT_WRITES or type(count) is not int or count < 1:
                raise ValueError(f"Invalid direct write exception: {path}: {kind}")
    for path in sorted(actual.keys() | exceptions.keys()):
        counts = actual.get(path, {})
        allowed = exceptions.get(path, {}).get("counts", {})
        for kind in sorted((counts.keys() | allowed.keys()) & DIRECT_WRITES):
            count = counts.get(kind, 0)
            if count != allowed.get(kind, 0):
                yield path, kind, allowed.get(kind, 0), count


def self_test():
    registry = {"select": {"command": 210, "write": 210}, "smart": {"command": 94, "write": 0x4001}}
    source = """
-- MP.saveByMcuId('a', {})
--[=[queue:add({command = 210})]=]
local text = "Preferences.save(prefs)"
local long = [==[io.open('somewhere', 'w')]==]
function Store:save(path) end
function MP.saveByMcuId(id, prefs) end
MP.saveByMcuId(id, prefs); pcall(MP.saveByMcuId, id, prefs)
ctx.savePreferences(); Preferences.save(prefs)
PowerModelPreferences.save(session)
pcall(MP.recordModelName, id, prefs, name)
store:save(path, prefs)
io.open(path, 'wb'); io.open(path, 'r+'); io.open(path, 'a'); io.open(path, 'r')
io.open(path); io.open(path, mode); pcall(io.open, path, 'w')
local SelectApi = loadModule('tasks/msp/api/select.lua')
local SmartApi = loadModule('tasks/msp/api/smart.lua')
queue:add({command=210, isWrite=true})
queue:add({command=0x4001})
queue:add({["command"]=210; ["isWrite"]=true})
queue:add({command=SelectApi.command})
queue:add({command=SmartApi.writeCommand})
queue:add({command=SmartApi.command})
queue:add({command=94})
queue:add({command=unknownCommand})
queue:add({command=unknownCommand, isWrite=true})
queue:add(msg)
local something = {command=SmartApi.writeCommand}
SavePipeline.start({steps={{command=SmartApi.writeCommand}, {command=210}}})
SavePipeline.startApply({steps={{command=210}, {command=210}}})
msg.isWrite = true
msg.command = value
transport.sendRequest(210, {})
crossfireTelemetryPush(CRSF_FRAMETYPE_PARAMETER_WRITE, {})
crossfireTelemetryPush(frame, {})
local fn = MP.saveByMcuId
"""
    counts = Counter(k for k, _ in scan(source, "src/test.lua", registry))
    expected = {
        "model-store-call": 2, "radio-settings-call": 2, "model-store-wrapper-call": 2,
        "save-method-review": 1, "file-write-mode": 4, "file-mode-review": 1,
        "msp-queue-write": 6, "msp-command-review": 1, "msp-queue-argument-review": 1,
        "msp-write-descriptor": 1, "save-pipeline-call": 2, "msp-pipeline-write": 4,
        "msp-field-review": 2, "msp-send-write": 1, "transport-parameter-write": 1,
        "transport-send-review": 1, "store-reference-review": 1,
    }
    if counts != expected:
        raise AssertionError(f"classifier control mismatch: {counts - Counter(expected)} / {Counter(expected) - counts}")
    if scan("local Api = {command=210, writeCommand=210}", API_DIRECTORY + "select.lua", registry):
        raise AssertionError("API declarations counted as writers")
    helpers = """
function enqueue(run, queue, message) end
function queueChain(queue, chain, report) end
function ModelChanges.applyChanges(id, changes) end
function ModelChanges.recordConnectedName(name) end
enqueue(run, queue, {command=210})
enqueue(run, queue, {command=94})
enqueue(run, queue, message)
queueMessage(queue, run, {command=0x4001})
queueMessage(queue, run, msg)
queueChain(queue, {{command=210}, {command=94}}, report)
queueChain(queue, chain, report)
q:add({command=unknownCommand, isWrite=true})
q:add({command=unknownCommand})
queueWrite(run, index, step, payload)
SavePipeline.startBackground({steps={{command=210}}}, ticket)
ModelChanges.applyChanges(id, changes)
pcall(ModelChanges.recordConnectedName, name)
xpcall(ModelChanges.applyChanges, onError, id, changes)
local fn = ModelChanges.applyChanges
"""
    expected_helpers = {
        "msp-queue-write": 4, "msp-command-review": 1,
        "msp-queue-argument-review": 4, "save-pipeline-call": 1,
        "msp-pipeline-write": 1, "model-store-wrapper-call": 3,
        "store-reference-review": 1,
    }
    counts = Counter(k for k, _ in scan(helpers, "src/test.lua", registry))
    if counts != expected_helpers:
        raise AssertionError(f"helper control mismatch: {counts - Counter(expected_helpers)} / {Counter(expected_helpers) - counts}")
    initialization = """
function ModelChanges.initializeChanges(id, prefs, changes) end
ModelChanges.initializeChanges(id, prefs, changes)
pcall(ModelChanges.initializeChanges, id, prefs, changes)
xpcall(ModelChanges.initializeChanges, onError, id, prefs, changes)
local initialize = ModelChanges.initializeChanges
"""
    if Counter(k for k, _ in scan(initialization, "src/test.lua", registry)) != {
        "model-store-wrapper-call": 3, "store-reference-review": 1,
    }:
        raise AssertionError("model-store initialization control mismatch")
    read_helpers = """
queueMessage(queue, run, {command=94})
enqueue(run, queue, {command=94})
queueChain(queue, {{command=94}}, report)
q:add({command=94})
SavePipeline.startBackground({steps={{command=94}}}, ticket)
"""
    if Counter(k for k, _ in scan(read_helpers, "src/test.lua", registry)) != {"save-pipeline-call": 1}:
        raise AssertionError("read-only helper control mismatch")
    guarded = """
Runtime.queueVerifiedPageWrite(evidence, {command=210, isWrite=true}, owner)
Runtime.queueVerifiedPageWrite(evidence, message, owner)
queue:add({command=210, isWrite=true})
"""
    if Counter(k for k, _ in scan(guarded, "src/test.lua", registry)) != {
        "msp-identity-write": 1, "msp-identity-argument-review": 1, "msp-queue-write": 1,
    }:
        raise AssertionError("identity wrapper control mismatch")
    old = {"src/a.lua": {"model-store-call": 1}, "src/b.lua": {"file-write-mode": 1}}
    new = {"src/a.lua": {"model-store-call": 2}, "src/c.lua": {"msp-queue-write": 1}}
    if list(deviations(new, old)) != [
        ("src/a.lua", "model-store-call", 1, 2),
        ("src/b.lua", "file-write-mode", 1, 0),
        ("src/c.lua", "msp-queue-write", 0, 1),
    ]:
        raise AssertionError("site-count delta control mismatch")
    exceptions = {"src/a.lua": {"counts": {"model-store-call": 1}, "reason": "existing writer"}}
    if list(direct_write_violations(old, exceptions)) != [("src/b.lua", "file-write-mode", 0, 1)]:
        raise AssertionError("existing direct writer control mismatch")
    if list(direct_write_violations(new, exceptions)) != [
        ("src/a.lua", "model-store-call", 1, 2),
        ("src/c.lua", "msp-queue-write", 0, 1),
    ]:
        raise AssertionError("new direct writer control mismatch")
    if list(direct_write_violations({}, exceptions)) != [("src/a.lua", "model-store-call", 1, 0)]:
        raise AssertionError("obsolete exception control mismatch")
    if list(direct_write_violations({"src/a.lua": {"model-store-call": 1, "msp-pipeline-write": 1}}, exceptions)):
        raise AssertionError("shared pipeline positive control mismatch")
    print("Self-test passed: classified sites, ignored comments/strings/declarations, and detected count changes in existing, removed and new files.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="exercise classifier and delta controls")
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--baseline", type=Path, default=BASELINE)
    parser.add_argument("--record-baseline", action="store_true", help="explicitly write a fresh report baseline")
    parser.add_argument("--check", action="store_true", help="check direct write exceptions")
    parser.add_argument("--policy", type=Path, default=POLICY)
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    actual, problems, registry = inventory(args.root.resolve())
    if args.record_baseline:
        args.baseline.write_text(json.dumps({"schema": 1, "counts": actual}, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"Recorded {len(actual)} files in {args.baseline}")
        for path, error in problems:
            print(f"Not scanned (review before using this baseline): {path}: {error}")
        return
    baseline = json.loads(args.baseline.read_text(encoding="utf-8"))["counts"]
    print("Settings write site census" + (" with direct write exception check" if args.check else " (report only)"))
    api_files = {p.stem for p in (args.root / API_DIRECTORY).glob("*.lua")}
    write_ids = {v["write"] for v in registry.values() if v["write"] is not None}
    print(f"API registry: {len(registry)}/{len(api_files)} files with literal command declarations; {len(write_ids)} distinct write IDs")
    if api_files - registry.keys():
        print("API files without literal declarations: " + ", ".join(sorted(api_files - registry.keys())))
    print(f"Lua files under src: {sum(1 for _ in (args.root / 'src').rglob('*.lua'))}")
    totals = Counter()
    for path, counts in actual.items():
        totals.update(counts)
        print(path + ": " + ", ".join(f"{kind}={n}" for kind, n in counts.items()))
    print(f"\n{len(actual)} files, {sum(totals.values())} classified or review sites")
    for kind, count in sorted(totals.items()):
        print(f"  {kind}: {count}")
    changes = list(deviations(actual, baseline))
    print(f"\n{len(changes)} file/kind count changes from baseline (report only)")
    for path, kind, old, new in changes:
        print(f"  {path}: {kind} {old} -> {new}")
    if problems:
        print(f"\n{len(problems)} files requiring manual source review (not scanned)")
        for path, error in problems:
            print(f"  {path}: {error}")
    print("Review sites are candidates, not proof of settings writes. Only literal API imports are resolved; dynamic values and payloads are not interpreted.")
    if args.check:
        exceptions = json.loads(args.policy.read_text(encoding="utf-8"))["exceptions"]
        violations = list(direct_write_violations(actual, exceptions))
        for path, kind, allowed, found in violations:
            print(f"Direct write exception changed: {path}: {kind} {allowed} -> {found}", file=sys.stderr)
        if problems or violations:
            sys.exit(1)
        print("Direct write exceptions check passed. Ambiguous sites remain in the report for source review.")


if __name__ == "__main__":
    main()
