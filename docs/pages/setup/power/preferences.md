---
title: Power Preferences
sidebar_label: Preferences
sidebar_position: 50
---

# Power Preferences

The power settings that belong to the radio rather than to the flight controller: what kind of
model this is, which SmartFuel estimate to fall back on when the board computes none, whether
SmartFuel's two telemetry sensors are published, and the current limit the speed controller is
set to allow.

## Where to find it

*Configuration* → *Setup* → *Power* → *Preferences*

In the menu from user level *Intermediate*.
Always available.

## Settings

| Setting | What it does |
| --- | --- |
| Model Type | Which words the SmartFuel announcements use: *ELECTRIC* says *Battery* and *Battery Empty* (`evt/battery.wav`, `stat/alerts/lowbat.wav`), *NITRO* says *Fuel* and *Low Fuel* (`stat/alerts/fuel.wav`, `stat/alerts/lowfuel.wav`). Default *AUTO*, which counts the machine as electric when the flight controller's battery settings (*Setup* → *Power* → *Battery*) have a cell count or a capacity set, and as nitro when both are 0 -- Rotorflight's defaults. Until those settings have been read on a connect, the cell count the suite has from telemetry stands in -- the cell count sensor's, or one worked out from the pack voltage -- so a model with a pack voltage counts as electric until then. An electric helicopter left at both defaults therefore needs *ELECTRIC*. The setting does not change the fuel estimate, which is the same for either type. |
| Local SmartFuel Source | Which estimate the suite computes itself when the flight controller does not: *CURRENT*, *VOLTAGE* or *COMBINED*. Default *CURRENT*. Used where the board computes none itself (Firmware Source *OFF (LOCAL)*) — see the [SmartFuel page](smartfuel.md), whose three tuning values it unlocks when it is *VOLTAGE* or *COMBINED*. |
| Publish SmFt / SmCp | Whether the remaining fuel and the estimated consumption are published as the `SmFt` and `SmCp` telemetry sensors. **On by default**, which is what the suite has always done; turn it off on a machine whose sensors nothing reads. |
| ESC Current Limit | The current limit the speed controller is set to allow, in amps, and the figure the ESC load is a percentage of -- the dashboard's reading and the *ESC Load* announcement under *Settings* → *Audio* → *Events* → *ESC*. The label says where the figure came from: *(AM32)*, *(Scorpion)* or *(YGE)*, *(by hand)*, or *(unknown)*. *NOT SET* is the default and means there is no reading and no announcement. |

## The ESC current limit, and why it is usually already filled in

The dashboard can show the current as a percentage of what the speed controller allows rather
than as a number of amps, which is the figure a pilot can judge without knowing the controller.
That needs the limit, and the limit is not something to ask for where it can be read.

Three of the ten supported families carry the limit in their own parameter block — AM32,
Scorpion and YGE. Opening that family's page under *ESC Tools* reads the block anyway, and the
limit is taken from it and stored here in the same step. Nothing is asked of the flight
controller for it and nothing is added to the connect sequence; the figure is a by-product of a
page that was opened for another reason. A later visit that finds the same limit writes nothing.
The saved figure and its origin are merged into the connected model's file, preserving unrelated
settings. If that pair was changed on the card after the read was requested, the newer conflicting
pair stays. Only a read from the current identified connection is used, including the selected
ESC target where AM32 offers one. After a lost connection or a refused card write, open the page
again or Reload to take a fresh reading; an unread model file is left alone.

The remaining seven families do not report one, and that is what this row is for. Typed in by
hand it behaves in every other respect the same way.

A controller that reports no limit clears the figure its own family stored, and writes to the card
only when there is one to clear. No limit is an AM32 with its limit off (0, or anything above
200 A), a Scorpion at 0 or a YGE at 0. A figure typed in by hand, one from another family and one
marked *(unknown)* stay, and so does every figure when the read failed or the reply did not carry
the limit. A controller that reports a real limit replaces the figure read from the file before
the request, including a figure
typed in by hand.

Left at *NOT SET* — and that includes every machine until one of the two routes above has
supplied a figure — a dashboard tile whose source is `esc_load` shows `--` rather than a reading,
and the *ESC Load* announcement stays silent.

## Where the figure came from

The row's label names the origin of the figure beside it, because a limit reads the same whether
the controller reported it or somebody typed it in, and only one of the two is the controller's
own:

- *(AM32)*, *(Scorpion)*, *(YGE)* — taken from that family's settings page.
- *(by hand)* — typed in on this page. The label turns to *(by hand)* as soon as the figure is
  changed here, and the save stores it that way. Saving the page with the figure unchanged keeps
  its origin.
- *(unknown)* — stored before the suite kept the origin. Such a figure may have come from either
  route, so it is not called *by hand*; the next limit the controller reports, or a change here,
  settles it.

A controller page that reports the figure already on file still records itself as its origin,
so a figure first typed in by hand becomes the controller's once its page has been opened.

## Notes

- **The settings are stored per flight controller**, in this machine's own file on the card, not
  per radio and not per model. Plugging a different board in brings its own values up. A save
  that file does not take shows *Not saved* with the reason, for example *the settings file
  could not be written to the SD card*.
- **They can be saved once this model's settings have been loaded**, which can be a moment after the
  page opens. A page opened before that shows the defaults. What becomes of a change made that early
  is described under
  [Settings kept for the model](../../../reference/saving.md#settings-kept-for-the-model).
- If the model's settings have not been read from the SD card, Save refuses to write them and
  asks you to reconnect the flight controller, then open the page again.
- Save changes only the edited settings in a fresh read of that model's file. A newer setting
  unrelated to the edit stays intact. If the same setting has changed since the page read it,
  Save refuses and asks you to open the page again. An untouched page does not write the file.
- ***Publish SmFt / SmCp* only matters for things outside the suite.** The dashboard, the
  per-flight statistics and the spoken announcements read the value directly from the script that
  computes it and are unaffected by this setting either way. Logical switches, special functions,
  the radio's own telemetry screens and the telemetry log can only read a sensor, so they need it
  on. What the two sensors hold is described under
  [custom telemetry sensors](../../../reference/telemetry-sensors.md).
- **Turning it off is worth it only on a machine whose sensors nothing reads**, and what it saves
  is two of the model's telemetry slots plus a model write on every update of them.
- **Switching it off does not delete a sensor the model already has.** `SmFt` stops being
  updated and ages out like any sensor that has stopped arriving; remove the row on the radio's
  own telemetry page if you do not want it there.
- What the manufacturer means by the ESC current limit -- a continuous rating or a peak -- is not
  something the parameter block says, so it is described here as the limit the controller is set
  to allow and nothing more.
- The ESC current limit is the speed controller's, not the flight controller's. It is unrelated
  to the battery alerts under *Setup* → *Power* → *Alerts*, which are the radio's: they are
  kept in the same file on the card as these settings, checked by the suite on the radio, and
  nothing of them is written to the flight controller.
- An ESC load reading above 100 % is not an error: it means the controller is being asked for
  more than its configured limit, which is the condition worth seeing.

## Related

- [SmartFuel page](smartfuel.md) — the estimate the flight controller computes, and its tuning
- [Custom telemetry sensors](../../../reference/telemetry-sensors.md) — what `SmFt` and `SmCp` hold
- [Rotorflight documentation: SmartFuel](https://doc.rotorflight.org/setup/smartfuel/)
- [Dashboard themes](../../../developer/dashboard-themes.md) — the `esc_load` box source, its
  unit and a sensible gauge range.

*Documented against RFSuite 0.1.7.*
