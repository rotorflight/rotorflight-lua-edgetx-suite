---
title: MSP Experiments
sidebar_label: MSP Experiments
sidebar_position: 30
---

# MSP Experiments

Shows the experimental bytes of the flight controller, for somebody who develops the firmware.
Changes made on the page are not sent.

## Where to find it

*System* → *Developer* → *MSP Experiments*

Not listed at all until *Developer Tools* is switched on under *System* → *Settings* →
*General*. Greyed out until the flight controller answers, and while the model is armed.

## What it shows

| Row | What it shows |
| --- | --- |
| Byte 1 to Byte 16 | The value the flight controller sent for this byte, 0 to 255. It reads 0 until an answer with all 16 bytes has come. A lower number as `mspexpbytes` under `developer` in the suite's settings file shows fewer rows. |

## Notes

- **The page reads, it never writes.** A value can be changed on the screen, but nothing sends it,
  and *Save* in the header stays greyed out. *Reload* reads the bytes again.

*Documented against RFSuite 0.4.1.*
