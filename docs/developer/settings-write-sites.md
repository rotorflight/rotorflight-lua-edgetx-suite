---
title: Settings write site report
sidebar_label: Settings write site report
---

# Settings write site report

`python bin/settings/report_write_sites.py` inventories Lua source sites that write
settings, submit probable MSP writes, or warrant inspection during consolidation
of settings read and save logic. CI uses the same-stem Python3 test job registration
and runs the classifier self-test and the report. The report is informational: it does not fail for a count that
changed. `--check` does, for use by hand. The
checked-in `bin/settings/write_sites_baseline.json` preserves the initial count
per file and kind, so an added use in an already-listed file is visible.

## What the counts mean

- Model/settings store calls include `saveByMcuId`, `savePreferences`,
  `Preferences.save`, the named model-store wrappers and protected calls to those
  methods (including `applyChanges` and `recordConnectedName`). Other member calls named `save` and indirect references to specific
  store methods are review candidates.
- Direct `io.open` calls (including protected calls) with literal writing,
  append or update modes are counted. A non-literal mode is a review candidate.
- A message table with `isWrite = true`, a `command` assigned from
  `.writeCommand`, or a literal command number declared as a write by the shipped
  MSP API files is counted once. Decimal and hexadecimal command literals are
  recognized, including literal string-key fields. A literal import of a named API module can also resolve
  `api.command` when the declared command is a write.
- MSP write tables lexically inside a recognized queue call, a recognized
  save-pipeline call or `queueVerifiedPageWrite` have separate kinds. The latter
  records the page identity admission entry point as `msp-identity-write`. A write descriptor in
  another context is a candidate for semantic review. Known read command tables
  are excluded. The argument-review check uses the message or chain position
  of the known helpers `queueMessage(queue, run, message)`,
  `enqueue(run, queue, message)` and `queueChain(queue, chain, report)`; the helicopter setup
  `q:add` spelling is recognized lexically. Calls to `queueWrite` and dynamic
  message or chain arguments remain review candidates. Dynamic identity-write
  descriptors are also review candidates. Unresolved commands, property assignments
  to a message command or write flag, and raw transport sends get review kinds.
  The raw CRSF parameter-write frame is identified by its explicit frame constant.
- Save-pipeline invocation sites (`start`, `startApply` and `startBackground`) are counted independently. API declaration
  tables themselves are metadata rather than call sites.

The report shares the documentation generators' Lua source reader. It excludes
comments and quoted strings from code matching, recognizes balanced table/call
shapes, and reads only the checked-out source. It does not execute Lua, evaluate
expressions, follow scope or data flow, distinguish every write from read for
ambiguous protocols, or decode a payload. A helper's table may be sent later
through a different function, and a call through an arbitrary alias may escape
classification. All nested tables in a recognized queue or pipeline call use
that lexical context, even a table in another argument. Named store methods
are matched by spelling, which can include unrelated methods with the same name.
A lexical queue, identity or pipeline context is evidence for review,
not a proof of runtime dispatch. Source the reader cannot parse is listed
explicitly as unscanned. These limits prevent the report from claiming that every
settings write is identified or that every review candidate writes settings.

## Direct write exceptions

`--check` compares literal direct queue and send writes, model store calls,
CRSF parameter writes and literal file-write modes against
`bin/settings/direct_write_exceptions.json`. Each existing exception names the
file, counts by kind and its rationale. The list includes both intentional low-level
writers and pending migrations. An addition should use an existing shared save API, or be added here with its reason. Remove an exception or reduce its count when
its writer is migrated. The check fails for changed counts and unscanned source.

Ambiguous descriptors, generic save methods and indirect references remain in
the census for review. The exception check cannot detect a same-count replacement
of one direct site by another in the same file and category, so source review is
still required. Central save-pipeline calls, verified page writes and model-changes wrappers do not
require a direct write exception.

To regenerate a baseline deliberately, use `--record-baseline`. This writes the
current inventory rather than checking it and must not run as part of CI. Use
`--root` and `--baseline` to inspect another checkout or snapshot without
modifying the tracked reference. When classifier rules change, regenerate the
tracked baseline against the original source revision (`d95e32f85`) so that
migration deltas remain comparable. `--self-test` exercises positive and negative
classifier controls and changes in existing, added and removed file counts.
