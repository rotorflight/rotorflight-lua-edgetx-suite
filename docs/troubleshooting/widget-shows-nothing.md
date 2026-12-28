---
title: The widget shows a message instead of the dashboard
sidebar_label: No dashboard
---

# The widget shows a message instead of the dashboard

## *RFSuite could not start the dashboard*

The dashboard could not be created when the model was loaded or the radio started. The second line
is the reason, as the radio gave it. The suite has tried again by then, up to three times. In a small zone the text can be
cut off below; in full screen all of it is there.

1. Restart the radio.
2. If the message comes back, take a photo of it. The second line is what a report needs most.
3. If it started after an update, install the release again: a file that is missing or damaged on the
   card can give this message too.

| The second line contains | What it means |
| --- | --- |
| `CPU limit` | The start needed more work than EdgeTX allows a widget in one call. |
| `not enough memory` | The radio had no memory left for the dashboard. See [Low memory](low-memory.md). |
| A file name and `did not load`, `cannot open` or `is not the dashboard` | A file of the suite is missing, damaged or from another release. |
| Anything else | An error in the suite. Where the line names a file and a number, that is the place. |

## *LVGL support required*

The EdgeTX release on the radio is older than the suite supports. RFSuite needs EdgeTX 2.11 or later.

## *ERROR in …* in small print

EdgeTX itself has stopped the widget and shows the error it gave. The widget stays off until the
model is loaded again or the radio is restarted.

## The zone stays empty

- The *RFSuite Service* widget has no dashboard. While it works it draws a small status tile, see
  [the service widget](../dashboard/service-widget.md). If its zone is empty, the service did not start:
  restart the radio, and if it stays empty, install the release again.
- If the *RFSuite* widget is in the zone and nothing is drawn at all, report it with the log files.

## What to attach to a report

- A photo of the message.
- The EdgeTX version and the RFSuite release, and the theme that was chosen.
- The log files, if there are any: a dashboard that could not be created may not have written one. See
  [Collecting logs](collecting-logs.md).
