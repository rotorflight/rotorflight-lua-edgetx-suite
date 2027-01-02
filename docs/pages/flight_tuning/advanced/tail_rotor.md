---
title: Tail Rotor
sidebar_label: Tail Rotor
sidebar_position: 60
---

# Tail Rotor

Fine-tunes the yaw axis: stop acceleration, feedforward precompensation from cyclic and collective inputs, inertia precompensation, and motorized-tail torque assist.

## Where to find it

*Configuration* → *Flight Tuning* → *Advanced* → *Tail Rotor*

In the menu from user level *Advanced*.
Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Yaw stop gain (CW / CCW) | Higher stop gain makes the tail stop more aggressively upon releasing the yaw stick. Adjust CW and CCW independently to make clockwise and counter-clockwise yaw stops symmetric. Range: 0 to 250. |
| Precomp Cutoff | Frequency filter cutoff for yaw precompensation actions. Range: 0 to 250 Hz. |
| Cyclic FF gain | Tail precompensation gain for cyclic stick movements. Counteracts main-rotor torque changes caused by cyclic inputs before yaw error develops. Range: 0 to 250. |
| Collective FF gain | Tail precompensation gain for collective pitch changes. Counteracts main-rotor drag changes caused by collective pitch changes. Range: 0 to 250. |
| Inertia Precomp (Gain / Cutoff) | *MSP API 12.08 and later.* Precompensation for rotor inertia during rapid headspeed or load transients. Range: Gain 0 to 250, Cutoff 0.0 to 25.0 Hz. |
| Collective Impulse FF (Gain / Decay) | *MSP API 12.07 and earlier.* Impulse precompensation at the onset of sudden collective stick movements. Range: Gain 0 to 250, Decay 0 to 250. |
| Tail Torque Assist (Gain / Limit) | *MSP API 12.09 and later.* Assists motorized tails by temporarily raising main-rotor headspeed to produce counter-torque. Gain sets the response strength; Limit caps the maximum headspeed boost (0 to 100%). Active only when the governor mode is enabled. |

## Notes

- Save builds the writes from the values held when it is pressed: the active PID profile (`MSP_SET_PID_PROFILE`) first, then the governor profile (`MSP_SET_GOVERNOR_PROFILE`) on MSP API 12.09 and later if that profile was read successfully and its write payload can be built; Tail Torque Assist belongs to the governor profile.
- The shared save shows progress and reports success only after the profile writes and one EEPROM commit are acknowledged; a refused or unanswered write or commit reports a failure. Save does not reboot the flight controller, and a successful save reads the page again if it is still open.
- Both writes land in whichever PID profile is active when they arrive, and the governor profile write carries the whole governor profile (head speed, gains, weights), not only Tail Torque Assist. So before each write Save asks the flight controller for its active PID profile and stops, with nothing more written and nothing stored, when the answer names another PID profile than the one the page recorded at its read, including radios without a live PID profile sensor. A write whose reply is lost is not sent again. A save stopped after the first write reports a failure.
- After a save that stopped after its first write, that write can stay active on the flight controller until it restarts, and anything that makes the flight controller store its settings, such as a later save on any page that goes through, stores it too. So restart the flight controller before saving again or flying: with *Restart FC* on the failure notice where it is offered, otherwise by powering it off and on.
- With the GOVERNOR feature off, the governor mode reads OFF and the Tail Torque Assist fields are hidden regardless of the stored mode, as on *Setup* → *Governor* → *General*. If the feature setting
  could not be read at connect, the stored mode is used until *Setup* → *Governor* → *General* is opened.
- If the governor profile cannot be read from the flight controller during page load, the Tail Torque Assist controls are disabled to protect unread governor settings from being overwritten with default values.
- Save needs complete global governor configuration and PID profile records from the current
  flight controller and the captured PID profile. Tail Torque Assist additionally requires the
  complete governor profile. If its optional read fails, only the complete PID record can be
  saved, provided the board, link and profile are still the ones read.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.4.0.*
