---
title: Select Profile
sidebar_label: Select Profile
sidebar_position: 20
---

# Select Profile

Switches the flight controller to another PID profile and another rate profile, so a different tune
can be flown without the Rotorflight Configurator.

## Where to find it

*Tools* → *Select Profile*

Greyed out until the flight controller answers. Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| PID Profile | The PID profile the flight controller flies after SAVE. |
| Rate Profile | The rate profile the flight controller flies after SAVE. |

Both lists offer the profiles the flight controller reports it has, and the two kinds are counted
separately: a board built with more than 256 kB of flash has six of each, one with more than 128 kB
has three PID profiles and six rate profiles, and a smaller one has two and three. A profile the board does
not have is not offered, because the board would not refuse it: it switches to profile 1 instead
and reports the change as done. Until the flight controller's status has been read, both lists
offer six and SAVE is held: pressed before that, the save notice asks for the read to finish, and
RELOAD asks the board again.

## Notes

**The page follows the board.** When the profile is changed from the transmitter, for example by a
switch, the lists follow within about a second (a few seconds right after a SAVE), as long as the telemetry carries the two profile
sensors and neither list has been changed since the page was opened, reloaded or saved. After SAVE
the page reads the board's status again, so the lists show what the board actually switched to.

**A SAVE that is not sent says so.** When the suite cannot queue the change at all, while the
previous change is still being sent, or when the board turns out to have fewer profiles than the
lists offered when the choice was made, nothing is written and the save notice says why. In the
last case the lists are redrawn to the board's size, so the choice can be checked and saved again.

The suite checks the controller's identity before sending the selected rate and PID profiles.
If the identity differs or does not answer, neither profile change is sent. A controller that
has never given its identity keeps the same behavior as before. If it identifies itself after
the page was read, open the page again and select the profiles again. This applies the chosen profiles
without storing them permanently or restarting the controller. If an answer to a profile change
is lost, the notice says the controller may already use some of the new values and the page
reads the active profiles again.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.1.7.*
