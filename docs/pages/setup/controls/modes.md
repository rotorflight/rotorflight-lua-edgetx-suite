---
title: Modes
sidebar_label: Modes
sidebar_position: 10
---

# Modes

The flight controller's mode ranges: each one switches a flight mode -- Arm, or any other the
flight controller reports -- on while an AUX channel of the radio is inside a window. The page
shows the ranges of one mode at a time and writes every range that was changed with a single
Save.

## Where to find it

*Configuration* → *Setup* → *Controls* → *Modes*

Read-only while the model is armed.

## Settings

The line below the mode shows how many ranges the selected mode has out of the flight
controller's slots (*Active ranges*), and whether there are unsaved changes.

| Setting | What it does |
| --- | --- |
| Mode | The flight mode whose ranges are shown, from the list the flight controller reports. |
| + Add | Adds a range to the selected mode in the first free slot: AUX 1, 1300 to 1700 µs. |
| Range | One row per range. The channel's live position, as the flight controller gets it, is shown beside it, with a `*` while it is inside the window (the start belongs to the window, the end does not). *Set* takes that position, 50 µs either side, as the window, after asking. |
| AUX channel | The AUX channel the range watches, AUX 1 to AUX 13, or *AUTO*: move the switch you want while the range is shown, and the page takes the AUX channel that moved. A range the flight controller holds with a channel outside AUX 1 to AUX 13 is shown as *AUTO* too. |
| Logic | *OR* or *AND*: how this range combines with the mode's other ranges. |
| Start / End | The window, 875 to 2125 µs in steps of 5 µs. |
| X | Deletes the range and frees its slot. |

## Notes

- The live position comes from the flight controller, which is asked again a quarter of a second after each answer
  (once the page is open, the first time after 1.3 seconds, or as soon as *AUTO* is picked),
  so it is the channel behind the direction, end points, subtrim and curve of the radio's outputs and
  behind what the radio link makes of it. ExpressLRS, for one, can send CH5 as 1000 or 2000 µs only.
- Wait a moment after picking *AUTO*, and after coming back to a range that is on *AUTO*: a switch moved before the first
  new value has come has to be moved once more. Two ranges on *AUTO* at the same time both take the switch that moves first.
- `--` stands there, and *Set* is off, while the flight controller has not given a value: before its first
  answer, without a link, with the model armed, for two seconds and more without an answer, while the page is read or saved,
  and for an AUX channel the receiver does not deliver.
- The flight controller takes a range as it is written, and would arm there and then where the switch stands in a range of
  ARM. So Save blocks arming while it writes: it asks the flight controller whether it is disarmed, sets the block, writes
  each range only behind an answer that the block stands, stores them and takes the block back. Where the switch stands in a
  range of ARM then, ARM has to be off once before the model can arm. With one range, or several joined by *OR*, that is where
  none of them shows its `*` any more. Where ARM stays on at each position of the switch, change the ranges first. Disconnect the motor all the same before changing ARM ranges.
- The block is taken back also behind a save that failed, and behind a lost link: that is tried for 20 seconds. Where it was
  not possible, the notice says that the model may stay blocked against arming. A restart of the flight controller ends that:
  disconnect the battery and any USB cable, then connect it again. The same holds
  without a notice where the radio was switched off in the middle of the save, and where the tool was closed and could not
  take the block back within some seconds. Closed behind many changed ranges on a slow link, the tool ends the save first.
- A block that stood before the save is not taken back, as it cannot be told whose it is: the Configurator's on a cable, or
  that of a setup assistant which was cut off. The save's own block stays with it, also once the Configurator has let
  go. The notice says that the model may stay blocked. A restart of the flight controller ends the block.
- The flight controller has no single command for "block arming unless armed". A switch moved to ARM in the moment between
  its answer and the block arms the model, and the block disarms it at once. The block follows only an answer that is at
  most two seconds old. Three that are older, or do not come, end the save: nothing is saved, and the notice says that the
  flight controller did not answer.
- Before each range the flight controller is asked whether the block still stands, as a restart of it ends the block. A range
  goes out at most three seconds behind that question. Three without an answer in time end the save there, and nothing is
  stored. A flight controller that restarts within those three seconds can still take the range without the block.
- Ranges set with an earlier version while an output was reversed, or its end points were changed, can hold the wrong
  place of the switch: disconnect the motor, move each switch through and check where the `*` stands. Wait about two
  seconds at each position first, as the one shown can be that old.
- Save writes each range that was changed, then one EEPROM write. A Save with nothing changed
  writes nothing. The shared save checks an identified flight controller before the first write
  and confirms success only when every changed range and the EEPROM write have been acknowledged.
- After 30 seconds without an answer, the save stops, and up to 20 seconds more go into taking the block back. If the
  EEPROM write was sent but its answer was not confirmed, reload to check the settings.
- A changed range on *AUTO* whose switch has not moved yet has no channel, so Save writes nothing
  at all, not even the other changed ranges. The notice names the mode and the range, at most the
  first three. Show that mode and move the switch, or pick a channel, and save again. A range with
  an empty window (*Start* equal to *End*) does nothing and does not hold the save up.
- A range the flight controller holds with a channel outside AUX 1 to AUX 13 is shown as *AUTO* and
  does not wait for a switch by itself: pick *AUTO* again for that, or a channel. Firmware from
  rotorflight-firmware#637 on ignores such a range.
- While the save runs the page is covered by its progress, so a range cannot be changed half-way
  through it; Save and Reload pressed in the header meanwhile do nothing. The page can be left: the
  save goes on with the values Save was pressed with. Opened again before it is over, the page shows
  *Saving* and then reads the ranges from the flight controller.
- If the page was read before the flight controller first identified itself, Reload the page before
  saving. The complete read must finish under that identity.
- Reload reads every range from the flight controller again and discards every unsaved change.
- If that read does not complete, only a sentence saying the settings could not be read is shown
  in place of the ranges. Reload reads again; Save stays refused until a read completes.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.1.7.*
