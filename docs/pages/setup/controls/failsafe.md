---
title: Failsafe
sidebar_label: Failsafe
sidebar_position: 30
---

# Failsafe

Configure each receiver channel's fallback mode and value for loss of RC signal.
The page lists as many channels as the flight controller's receiver delivers: 16 on
CRSF/ELRS, up to 18 otherwise.

## Where to find it

*Configuration* → *Setup* → *Controls* → *Failsafe*

Read-only while the model is armed.

## Settings

Each channel row has a Mode selector followed by a Value field; the `?` beside *Mode* and *Value*
above the columns explains each. Rows appear in this order:
Roll, Pitch, Yaw, Collective, Throttle, then the available AUX channels (AUX 1 to AUX 13).

| Setting | What it does |
| --- | --- |
| Mode | *Auto* uses the firmware's failsafe center for Roll, Pitch, Yaw and Collective, its failsafe throttle value for Throttle, and the last good value for AUX channels. *Hold* keeps the channel's last good value. *Set* uses the configured Value. |
| Value | The channel value used in *Set* mode, 875 to 2125 µs in steps of 5 µs; editable only when *Set* is selected. |

## Notes

- Changing a Mode or a Value leaves the page where it is: the Value field greys or frees itself,
  and the *Unsaved changes* line under the last channel appears at once.
- Save writes each edited channel separately through the shared save pipeline, bound to the controller that supplied the channel records.
- If the controller is identified after an initial unidentified read, reload the page before saving. An incomplete channel record requires another read.
- Reload discards unsaved edits and reads the channels again; rows above the reported channel
  count are removed.

## Related

- [Rotorflight Failsafe](https://doc.rotorflight.org/configurator/tabs/failsafe/)

*Documented against RFSuite 0.2.1.*
