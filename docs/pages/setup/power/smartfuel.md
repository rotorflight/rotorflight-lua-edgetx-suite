---
title: SmartFuel
sidebar_label: SmartFuel
sidebar_position: 40
---

# SmartFuel

How the remaining fuel of the pack is estimated: from the current drawn, from the pack
voltage, or from whichever of the two is more pessimistic, and how quickly a voltage-based
estimate may fall under load.

## Where to find it

*Configuration* → *Setup* → *Power* → *SmartFuel*

In the menu from user level *Intermediate*.
Needs MSP API 12.09; hidden on an older flight controller. Read-only while the model is
armed.

## Settings

| Setting | What it does |
| --- | --- |
| Firmware Source | Which estimate the flight controller computes: *OFF (LOCAL)*, *VOLTAGE*, *CURRENT* or *COMBINED*. Combined takes the more pessimistic of voltage and current. Every mode other than *OFF (LOCAL)* needs the flight controller to measure the pack voltage. The four names follow the radio's language; the Helicopter Setup wizard's ESC step offers the same list. |
| Voltage drop rate | How fast the filtered voltage of each cell may fall in voltage mode, so that a brief sag under load does not pull the estimate down. 0 to 250 mV/s per cell, default 10; 0 sets no limit. On a 6S pack the flight controller lets the pack voltage fall 60 mV/s at the default; the radio's own estimate slows that by the sag gain (see Notes). |
| Charge drop rate | How fast the reported fuel may drop in voltage mode once the model has been armed. 0.00 to 2.50 %/s in steps of 0.01, default 0.50. |
| Sag gain | Strength of the load-sag compensation in voltage mode; higher compensates more aggressively. Raise it if the estimate reads too low under load in flight, lower it if it reads too high. 0 to 100 %, default 40. |

The three tuning values apply to an estimate with a voltage track, and are greyed out
elsewhere: they can be edited with Firmware Source *VOLTAGE* or *COMBINED*, and with *OFF (LOCAL)*
when the local source under *Power* → *Preferences* is *VOLTAGE* or *COMBINED*.

## Notes

- Saving reports success after the flight controller acknowledges the settings and their EEPROM
  commit, without a restart. It waits until the page has read the flight controller's settings on
  this visit: until then what it shows may be an earlier read, or its own defaults with the source
  *OFF (LOCAL)*.
- When a tuning value (voltage drop rate, charge drop rate, sag gain) was changed, all three are
  also kept in this model's settings on the SD card, written before anything goes to the flight
  controller. If the card cannot be written, nothing is sent to the flight controller either, and
  the notice says the settings file could not be written to the SD card; Save again once the card
  takes writes. A save that changes only the *Firmware Source* does not use the card, so the
  card's copy of the tuning values is brought up to date only when one of them is changed here.
  These three values form one group. They are merged into a fresh read of the model's file,
  preserving other settings. If another writer changed any of the three to a conflicting value
  since the edit, Save refuses the group; reopen the page and enter the intended values again.
- On a flight controller that gives no id, the tuning values cannot be kept on the card: the
  flight controller still gets them, and the notice says the model's settings were not saved.
  The card still owes them until the page is reloaded or closed (the page does not count this as
  an unsaved change): once the id has arrived and the page has accepted a fresh complete identified
  read, the next Save writes the values it still shows to the card first, a
  *Firmware Source* change included, and if the card refuses that write, nothing is sent and the
  notice says so.
- If the card part was stored and the flight controller's save fails, the notice reports both outcomes.
  If the FC EEPROM write was sent but its acknowledgement was lost, the notice says the FC save
  could not be verified. The missing-id warning also stays in the final notice until acknowledged.
- If a tuning value was changed and the identified flight controller's model settings have not been
  read from the SD card, Save writes nothing, to the flight controller neither, and asks you to reconnect the flight
  controller, then open the page again. The page then shows the stored values again: enter the changes
  once more and save, and both parts are saved together.
- While the suite reads the same settings itself after connecting, the page keeps showing, and saves,
  the ones it has read.
- With *OFF (LOCAL)* the radio computes the estimate itself, from the local source set under
  *Power* → *Preferences*. Its voltage estimate (local source *VOLTAGE*) uses the same three
  tuning values, and the voltage drop rate in the same way: per cell, 0 for no limit. The sag gain
  works differently there: it slows that limit, down to half at 100 %, so with a voltage drop rate
  of 0 it has no effect. While the radio knows no voltage drop rate (before it has read the flight
  controller's SmartFuel settings after connecting, or if that read fails, on a model never saved on
  this page), it uses its older limit on the pack voltage, 0.05 V/s by default.
- The radio's own estimate takes the cell count configured on the flight controller's *Battery*
  page. Where that is 0 (auto-detect), it takes the count the flight controller detected when the
  pack was plugged in (sensor `Cel#`), and infers one from the pack voltage only where neither is
  available. Inferring the count needs the flight controller's maximum cell voltage in
  its valid 1.00–5.00 V range. If that value is missing or invalid, the local estimate
  becomes unavailable: the suite clears its current fuel and estimated consumption instead
  of keeping an old reading. It resumes after valid data returns and voltage stabilizes.
  Configured or detected cell counts still take priority; their estimate does not need
  the maximum-cell-voltage fallback. Firmware-computed fuel is unaffected.
- While the local estimate is unavailable, updates to the radio's `SmFt` and `SmCp` sensors
  stop. Readers outside the suite follow the radio's normal telemetry timeout.
- The level the suite shows and speaks is this estimate rescaled to the *Consumption reserve* set on
  the [Battery](battery.md) page: it reads 0 % at the reserve and 100 % on a full pack, whichever
  source computes it. Until the first estimate after connecting, the dashboard can show the flight
  controller's charge level as it is. The SmartFuel callouts and the warning at 0 % are set under
  [Audio → Events → SmartFuel](../../settings/audio/events/fuel.md).

## Related

- [Battery](battery.md) — the *Consumption reserve*, where the level reads 0 %
- [Audio → Events → SmartFuel](../../settings/audio/events/fuel.md) — the callouts and the warning at 0 %
- [Custom telemetry sensors](../../../reference/telemetry-sensors.md) — what `SmFt` and `SmCp` are, and what can read them
- [Rotorflight documentation: SmartFuel](https://doc.rotorflight.org/setup/smartfuel/)

*Documented against RFSuite 0.1.6.*
