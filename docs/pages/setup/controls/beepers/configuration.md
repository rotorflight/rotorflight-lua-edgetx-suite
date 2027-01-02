---
title: Beepers Configuration
sidebar_label: Configuration
sidebar_position: 10
---

# Beepers Configuration

When the flight controller's buzzer sounds: one switch per condition the firmware sounds. A condition
that is switched off stays silent; the ESCs' own beacon is set on [ESC Beacon](dshot.md).

## Where to find it

*Configuration* → *Setup* → *Controls* → *Beepers* → *Configuration*

In the menu from user level *Advanced*.
Read-only while the model is armed.

## Settings

Every row has a `?` beside its switch with the same explanation.

| Setting | What it does |
| --- | --- |
| Gyro calibrated | Beeps when the gyro calibration has finished, normally shortly after the flight controller powers on. |
| RX lost | Beeps repeatedly while the receiver signal is lost, until the link returns, once the heli has been armed since power-up. |
| RX lost landing | Beeps an SOS pattern while the heli is still armed in the failsafe landing or GPS rescue stage after the signal was lost. |
| Disarming | Beeps when the flight controller is disarmed. |
| Arming | Beeps when the flight controller is armed; with the GPS feature enabled one of the two GPS arming tones plays instead. |
| Arming GPS fix | With GPS enabled, plays a special tone on arming when the GPS has a fix with at least five satellites. |
| Battery critical low | Longer warning beeps, repeated while the battery is at its critical level. |
| Battery low | Warning beeps, repeated while the battery is at its low warning level. |
| GPS status | Beeps out the number of GPS satellites while the GPS satellite-count mode is switched on and the GPS has a fix with five or more satellites. |
| RX set | Beeps while the Beeper mode is switched on from the radio. |
| Ready beep | Plays a tone once the GPS has a healthy fix with enough satellites, five or the GPS rescue minimum if rescue is set up. |
| Disarm repeat | With stick arming, repeats a tone while the disarm stick command (collective low, yaw left) is held and the heli is already disarmed. |
| Armed | Repeating warning beeps while the heli is armed and the throttle is off, until throttle is raised or it is disarmed. |
| System init | Plays the short start-up beeps when the flight controller powers on. |
| USB | Lets the buzzer sound while no flight battery is detected, as on USB power at the bench; off mutes it then, except the start-up beeps. |
| Blackbox erase | Beeps when erasing the onboard flash log memory starts and again when it has finished. |
| Arming GPS no fix | With GPS enabled, plays a special tone on arming when the GPS has no fix or fewer than five satellites. |

The firmware's two accelerometer calibration conditions are not shown: it never sounds them, and Save keeps
whatever the flight controller holds for them.

## Notes

- Save requires the complete beeper record. Read it again if the flight controller
  identifies itself after the page was read. The other page's settings and unedited bits are preserved.
- *Save* writes the conditions to the flight controller; it does not restart it. *Reload* reads
  them again and drops changes not saved.
- *Unsaved changes* shows under the last row as soon as a switch is changed, and goes once the
  change is saved or reloaded. A change leaves the page where it is: the next turn of the wheel
  goes to that row's `?`, the turn after it to the next row.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.4.0.*
