---
title: FBL Status
sidebar_label: FBL Status
sidebar_position: 20
---

# FBL Status

The flight controller's clock, what keeps it from arming, the room left for logs and how busy its
processor is. Open it when the model does not arm, or before a flight that is to be logged.

## Where to find it

*System* → *Tools* → *Diagnostics* → *FBL Status*

In the menu from user level *Intermediate*.
Greyed out until the flight controller answers. Read-only while the model is armed.

## What it shows

The page has no settings. It asks the flight controller once when it opens; *Reload* in the header
asks again, and so does the page itself behind a short gap in the connection. The page closes when the
suite ends the connection or confirms that a different flight controller has taken over after a short gap. A
dash stands for what could not be read. The `?` in the header explains the rows.

| Row | What it shows |
| --- | --- |
| Date, Time | The flight controller's clock. The suite sets it from the radio's clock when it connects. Also a dash where the flight controller has no time. |
| Arming Flags | *OK* where the flight controller reports nothing that blocks arming; otherwise all its reasons together as one hexadecimal number, one bit for each. |
| Dataflash Free | The room left for blackbox logs in the flight controller's onboard flash. *0 B* where it has none, or where it is full. |
| Real-time Load | The largest share of its cycle that the time-critical work took lately. |
| CPU Load | How busy the processor is on average. |

## Notes

- **A figure is never older than the read it belongs to.** Every read starts with all rows empty, and a
  lost connection empties them too, so what is shown comes from the flight controller that is
  connected now. *OK* for the arming flags is its answer, not the lack of one.
- **Above 75 % the model does not arm.** That holds for either of the two loads: the flight
  controller then reports its load as a reason that blocks arming.
- The SD card of a flight controller that logs to one is not part of *Dataflash Free*; see
  [Blackbox status](../../setup/controls/blackbox/status.md).

*Documented against RFSuite 0.4.0.*
