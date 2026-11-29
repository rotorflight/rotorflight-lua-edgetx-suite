---
title: The radio runs short of memory
sidebar_label: Low memory
---

# The radio runs short of memory

After a long session, with many connects, many pages opened and the wizard walked through, the
radio can grow slow, stall, or EdgeTX can stop a script with *not enough memory*.

## Use a current EdgeTX

EdgeTX releases before 2.12.6, and before 2.11.9 on the 2.11 line, lose a little of the radio's
memory each time a script clears a screen and builds it again. RFSuite does that each time it
opens a configuration page or a menu, and each time the dashboard builds a screen, so over a long
session the loss adds up. The fix, *memory leaks in Lua LVGL API*, is in the release notes of
[EdgeTX 2.12.6](https://github.com/EdgeTX/edgetx/releases/tag/v2.12.6) and
[EdgeTX 2.11.9](https://github.com/EdgeTX/edgetx/releases/tag/v2.11.9).

RFSuite runs on EdgeTX 2.11 and later, but 2.12.6 or later (2.11.9 or later on the 2.11 line)
is recommended. Until the radio is updated, restart it before a long session, so that it starts
without the memory an earlier session lost.

## How to see it coming

The `free` figure in the state lines is what the radio has left for every script, so a figure
that keeps falling over a session points to this. While the configuration tool is open, it also
writes `low heap: free_kb=…` as a warning when that figure falls below 64 kB, at every log level.
Both are described in [Collecting logs](collecting-logs.md).

## What to attach to a report

- The EdgeTX version the radio runs.
- The log files of the power-up in which it happened, with *Log Session To Card* on.
- How long the session ran and what was done in it: connects, pages, the wizard, flights.
