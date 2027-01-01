---
title: Adjustments
sidebar_label: Adjustments
sidebar_position: 20
---

# Adjustments

The flight controller's adjustment ranges: up to 42 slots, each tying a switch or a slider on
the radio to one parameter, so that parameter can be changed from the transmitter. The page
edits one slot at a time and writes every slot that was changed with a single Save.

## Where to find it

*Configuration* → *Setup* → *Controls* → *Adjustments*

In the menu from user level *Intermediate*.
Read-only while the model is armed.

## Settings

The line at the top shows how many of the 42 slots have a function (*Active ranges*), whether
there are unsaved changes, and the *Current Output* the selected slot produces from the channels as they
stand now (`-` while its enable channel is outside its range; a `*` marks an output that is live).
Where the line is too narrow for all three, *Unsaved changes* moves to a second line and the
settings below move down to make room.

| Setting | What it does |
| --- | --- |
| Range | The slot being edited, 1 to 42. A slot that has a function shows its name beside the number. |
| Type | *OFF*: the slot does nothing. *MAPPED*: the value channel's position sets the value directly. *STEPPED*: two windows of the value channel step the value down and up. |
| Enable Channel | The AUX channel that switches the slot on, *Always* for a slot that is always on, or *AUTO*: move the switch you want while the range is shown, and the page takes the AUX channel that moved. The live position of the channel, as the flight controller gets it, is shown beside it: AUX 1 to AUX 3 are the radio channels the flight controller's channel map gives them, AUX 4 and above are radio channels 9 and up. *Set* takes the channel's current position, 50 µs either side, as the enable range, after asking. |
| Enable Range | The window, in µs, inside which the enable channel switches the slot on. 875 to 2125 µs, in steps of 5 µs. |
| Value Channel | *MAPPED* and *STEPPED* only. The AUX channel that carries the value, or *AUTO* as above, with its live position. A slot the flight controller holds with a channel outside AUX 1 to AUX 13 is shown as *AUTO* too. |
| Step Size | *STEPPED* only. How far one step moves the value, 0 to 255. |
| Adjust Range | *MAPPED* only. The window of the value channel that is spread over the value range. *Set* works as on the enable channel. |
| Decrease Range / Increase Range | *STEPPED* only. The two windows of the value channel that step the value down and up. |
| Function | *MAPPED* and *STEPPED* only. The parameter the slot changes. The list holds the functions the connected flight controller's firmware offers. |
| Value Range | *MAPPED* and *STEPPED* only. The lowest and highest value the slot may set, bounded by what the chosen function allows. |

## Notes

- The live positions come from the flight controller, which is asked again a quarter of a second after each answer
  (once the page is open, the first time after 1.3 seconds, or as soon as *AUTO* is picked),
  so it is the channel behind the direction, end points, subtrim and curve of the radio's outputs and
  behind what the radio link makes of it. ExpressLRS, for one, can send CH5 as 1000 or 2000 µs only.
- Wait a moment after picking *AUTO*, and after coming back to a range that is on *AUTO*: a switch moved before the first
  new value has come has to be moved once more. Two channels on *AUTO* at the same time both take the switch that moves first.
- `--` stands there, and *Set* is off, while the flight controller has not given a value: before its first
  answer, without a link, with the model armed, for two seconds and more without an answer, while the page is read or saved,
  and for an AUX channel the receiver does not deliver.
- Ranges set with an earlier version while an output was reversed, or its end points were changed, can hold the wrong
  place of the switch: disconnect the motor, move each switch through and check them. Wait about two seconds at each
  position first, as the one shown can be that old. The start of a range belongs to it, its end does not.
- On a flight controller with MSP API 12.09 or later the page reads the function of every
  slot in one reply and the selected slot's own settings, and reads another slot when it is
  selected. An older firmware is read in one read of the whole table.
- A slot whose settings could not be read says so in the line at the top. The page stays usable:
  another slot can be selected and the changes in the others saved, and the slot is asked for again
  when it is selected again.
- *Cyclic Master Gain* (83) and *Yaw Master Gain* (84) are listed only on firmware that has
  them (rotorflight-firmware#538), which added them without changing the MSP API version; a
  firmware without them would skip a slot set to either one without a word. On MSP API 12.10,
  unless a PID profile has already been read on this connection, the page reads the PID
  profile once to find out. They are announced as "cyclic gain" and "yaw gain".
- Save writes each changed slot, then one EEPROM write, through the tool's shared save; every
  changed slot is copied when Save is pressed, and each slot's write is built from its copy when
  its turn comes, so a Save of every slot works in the tool opened from the dashboard too. While it
  runs, the page is covered by the save's
  progress, and Save or Reload pressed in the header has no effect until the save has finished.
  A save that worked reads *Settings saved.*; one that failed reads *Not saved*. A save the page
  is left during, or the tool opened from the dashboard closes during, still finishes with the
  values Save was pressed with.
- A changed slot with a channel on *AUTO* whose switch has not moved yet has no channel there, so
  Save writes nothing at all, not even the other changed slots. The notice names the slot and its
  function, at most the first three. Select that slot and move the switch, or pick a channel, and
  save again. A slot set to *OFF* does not hold the save up.
- The flight controller has no value for a missing channel in a slot that is *OFF*. After such a slot
  is saved and read again, it shows AUX 1, as an empty slot does.
- A slot the flight controller holds with a channel outside AUX 1 to AUX 13 is shown as *AUTO* and
  does not wait for a switch by itself: pick *AUTO* again for that, or a channel. Firmware from
  rotorflight-firmware#637 on ignores a slot whose value channel is outside.
- Reload discards every unsaved change, on every slot: a slot changed before Reload is not
  written by the next Save, and is read from the flight controller again when it is selected.
- The function names are shown in the radio's language.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.1.7.*
