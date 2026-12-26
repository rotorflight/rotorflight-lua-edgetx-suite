---
title: Alerts
sidebar_label: Alerts
sidebar_position: 20
---

# Alerts

Two announcements the radio makes for this machine: a flight timer that says *Timer elapsed*
once the armed time reaches a set value, and a voltage alert on the BEC or the receiver battery.
Both are kept on the radio, in this flight controller's own file on the card; nothing here is
written to the flight controller.

## Where to find it

*Configuration* → *Setup* → *Power* → *Alerts*

Always available. The page itself adds no condition; *Setup* above it is greyed out until the flight
controller answers. While the tool reads the model as armed, *Setup* is locked and a Save is refused.

## Settings

| Setting | What it does |
| --- | --- |
| Timer | How long the model has to be armed before the radio says *Timer elapsed*. 0:00 to 60:00 in steps of one second. *OFF* (0) makes no callout, and is what a machine shows until a time has been saved here. |
| Alert Type | Whether a low voltage is announced while the model is armed, and as which: *OFF*, *BEC* or *RX BATT*. Default *OFF*. Only one of the two can be on at a time. |
| BEC Voltage Alert | The level below which *BEC Voltage Warning* is spoken. 3.0 V to 14.0 V, default 6.5 V. Greyed out unless *Alert Type* is *BEC*. |
| RX Voltage Alert | The level below which *RX Batt Voltage Warning* is spoken. 3.0 V to 14.0 V, default 7.5 V. Greyed out unless *Alert Type* is *RX BATT*. |

## Notes

- **No saved timer, no callout.** A machine whose file holds no timer makes no callout, and the
  page shows *OFF* for it. Set a time and save to switch the callout on. A time whose save fails
  because the file cannot be written leaves the previously accepted timer in force.
- **The stored values can come a moment after the page.** Opened before the flight controller has been
  identified, the page shows the defaults; the rows take the stored values as soon as it has
  (while a number is being turned, once that is done), and a row changed until then keeps the change
  on the same connection. If another flight controller answers, or the unidentified connection is
  lost and replaced, unsaved changes are dropped, a Save made at that moment says
  *Not saved*, and the page shows that one's values.
- **The timer counts armed time.** On the dashboard it reads the flight's own armed time, which
  starts again from zero on the next flight, so the callout can come again there. Each RFSuite dashboard
  on the radio makes it for itself. Where the tool runs on its own, it counts from the moment it first sees the model armed. A tool opened in the
  middle of a flight, with the radio already showing the model armed, makes no callout: it first has to
  identify the flight controller, and nothing is asked of an armed one.
- **They need the stored settings.** The timer and the voltage alerts go by the settings the radio has read
  for the identified flight controller. A model armed before that flies without them: the flight
  controller is identified after the disarm.
- **Both voltage alerts read the same telemetry value**, the BEC voltage the flight controller
  reports, averaged over its most recent samples (up to five). *RX BATT* only changes the level
  and the words.
- **They take the voltage settings of the audio events.** How often the voltage alert repeats,
  whether the radio vibrates with it and whether it raises the volume are set under *Settings* →
  *Audio* → *Events* → *Voltage* (*Repeat*, *Haptic*, *Raise Volume BEC/RX*); see
  [audio events](../../../audio/events.md).
- **The settings are stored per flight controller**, in this machine's own file on the card, not
  per radio. A save that file does not take shows *Not saved* with the reason.
- If the model's settings have not been read from the SD card, Save refuses to write them and
  asks you to reconnect the flight controller, then open the page again.
- Save merges only changed alert rows into a fresh read of that model's file. It keeps unrelated
  newer settings, refuses a conflicting change to the same row, and publishes accepted values to the
  announcements after the card accepts them. An untouched page does not write the file.

## Related

- [Audio events](../../../audio/events.md) — the voltage page whose repeat, haptic and volume
  settings these alerts use
- [Power preferences](preferences.md) — the other per-machine power settings kept in the same file

*Documented against RFSuite 0.3.1.*
