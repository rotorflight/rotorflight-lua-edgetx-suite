---
title: System Status
sidebar_label: System Status
sidebar_position: 57
---

# System Status

The two packed status sensors of the flight controller, decoded: *System Status* (CRSF `STAT`,
S.Port `5140`) carries the live state -- armed, airborne, failsafe, rescue, governor state and
more -- and *System Config* (CRSF `SCFG`, S.Port `5141`) the slower configuration -- the three
profiles, the flight mode, unsaved changes, which sensors the board has, the governor mode, and what
blocks the arming. The page to open when a
value the suite takes from these sensors looks wrong, or to see whether the two sensors arrive at
all.

## Where to find it

*System* → *Tools* → *Diagnostics* → *System Status*

In the menu from user level *Intermediate*.
Available without a connection to the flight controller: the page reads the radio's telemetry
sensors and sends nothing. Read-only while armed, like the other diagnostics pages: the tool
pauses its pages while the model is armed, so a page left open keeps the values of its last read
until the model is disarmed. The flight controller sends the two sensors from MSP API 12.10 on,
when they are in its telemetry sensor list.

## What it shows

The page has no settings. It reads the sensors twice a second while it is open, and the values
change in place.

**For each of the two sensors:**

| Row | What it shows |
| --- | --- |
| System Status / System Config | *Receiving* while values arrive; *Not current* once the sensor has stopped arriving or the link is down (the last value stays on the page); *Not received* when the model has the sensor but no value has arrived since the model was loaded; *No sensor* when the model has no such sensor. |
| Sensor | The name of the radio sensor that is read: `STAT` / `SCFG` on CRSF, `5140` / `5141` on S.Port. |
| Raw value | The 32-bit value as it arrived, in hexadecimal. |

**How the values are packed.** Each of the two sensors is one 32-bit number made of bit fields.
A *flag* is one bit and reads *Yes* (1) or *No* (0). A *number* field holds a small integer, and
the page shows it as the name the flight controller gives that value; a number the page has no name
for is shown as the number itself. Bits not listed below are reserved and read 0. The layout is the
firmware's own (`src/main/telemetry/status.h` in the Rotorflight firmware).

### System Status (`STAT` / `5140`)

The live state of the craft.

| Row | Bits | Kind | What it means |
| --- | --- | --- | --- |
| Armed | 0 | flag | The flight controller is armed. |
| Airborne | 1 | flag | The flight controller considers the craft in the air. |
| Motors running | 2 | flag | A motor is being driven. |
| RX link up | 3 | flag | The flight controller is receiving the radio's signal. |
| Failsafe phase | 6-8 | number | Where the flight controller's failsafe stands, see below. |
| GPS fix | 9-10 | number | 0 *None*, 1 *Fix*, 2 *Fix and home* (a fix, and the home position is set). |
| GPS healthy | 11 | flag | The GPS module is talking to the flight controller. |
| Spooled up | 12 | flag | The rotor has reached its spooled-up state. |
| Battery state | 14-16 | number | The battery monitor's verdict, see below. |
| Control saturated | 17 | flag | Cyclic, yaw or collective hit a mixer limit within the last half second. |
| Gyro overflow | 18 | flag | The gyro reported an overflow. |
| ACC not calibrated | 19 | flag | The board has an accelerometer and it has never been calibrated. |
| Override active | 20 | flag | A servo, motor or mixer override from the Configurator is on. |
| Rescue state | 21-23 | number | Where the rescue mode stands, see below. |
| Blackbox logging | 24 | flag | The Blackbox is writing a log. |
| Governor state | 25-28 | number | The governor's state, see below. |

**Failsafe phase**

| Value | Shown as | Meaning |
| --- | --- | --- |
| 0 | Idle | No failsafe; the signal is good. |
| 1 | RX loss detected | The signal has been lost long enough to start the failsafe procedure. |
| 2 | Landing | The auto-landing failsafe procedure is running. |
| 3 | Landed | The failsafe procedure has finished and the craft is disarmed. |
| 4 | RX loss monitoring | The signal is back; the flight controller waits for it to stay good before it allows arming again. |
| 5 | RX loss recovered | The signal has recovered and the failsafe is over. |
| 6 | GPS rescue | The GPS rescue failsafe procedure is running. |

**Battery state.** The worse of the voltage verdict and the charge verdict.

| Value | Shown as | Meaning |
| --- | --- | --- |
| 0 | OK | Neither the voltage nor the charge has reached its warning level. |
| 1 | Warning | The voltage has stayed at or below the warning level for the set time, or the charge has dropped to the warning percentage. |
| 2 | Critical | The voltage has stayed at or below the critical level for the set time, or the charge is used up. |
| 3 | Not present | No battery is detected. |
| 4 | Init | The battery monitor is starting up, or re-evaluating the battery after a battery profile change. |

**Rescue state**

| Value | Shown as | Meaning |
| --- | --- | --- |
| 0 | Off | Rescue is not active. |
| 1 | Pull-up | Rescue is pulling the craft up. |
| 2 | Flip | Rescue is flipping the craft upright. |
| 3 | Climb | Rescue is climbing. |
| 4 | Hover | Rescue is holding a hover. |
| 5 | Exit | Rescue is handing control back to the pilot. |

**Governor state.** The names are the ones the suite already uses for its governor announcements.

| Value | Shown as | Firmware state | Meaning |
| --- | --- | --- | --- |
| 0 | Off | `THROTTLE_OFF` | Throttle is off. |
| 1 | Idle | `THROTTLE_IDLE` | Throttle is at idle. |
| 2 | Spool-up | `SPOOLUP` | The rotor is spooling up to the target headspeed. |
| 3 | Recovery | `RECOVERY` | A fast re-spool after a throttle hold or a fallback, which assumes the craft is in the air. |
| 4 | Active | `ACTIVE` | The governor holds the headspeed. |
| 5 | Throttle off | `THROTTLE_HOLD` | Throttle hold is on. |
| 6 | Lost headspeed | `FALLBACK` | The RPM signal is gone; the governor falls back and drops throttle on purpose, to warn the pilot. |
| 7 | Autorotation | `AUTOROTATION` | Autorotation. |
| 8 | Bailout | `BAILOUT` | An autorotation is being abandoned and the rotor spools back up. |
| 9 | Bypass | `BYPASS` | The governor passes throttle straight through, without its safeguards. |

### System Config (`SCFG` / `5141`)

Configuration and hardware state, which changes rarely.

| Row | Bits | Kind | What it means |
| --- | --- | --- | --- |
| PID profile | 0-2 | number | The active PID profile, counted from 1. |
| Rate profile | 3-5 | number | The active rate profile, counted from 1. |
| Battery profile | 6-8 | number | The active battery profile, counted from 1. |
| Flight mode | 9-10 | number | The flight mode in use, see below. |
| Unsaved changes | 12 | flag | Settings were changed on the flight controller and not saved yet. |
| Saving | 13 | flag | The flight controller is writing its settings right now. |
| Reboot required | 14 | flag | A changed setting takes effect only after a reboot. |
| Beeper on | 15 | flag | The flight controller's beeper is sounding, for example the lost-model alarm. |
| ACC present | 16 | flag | The board has an accelerometer. |
| Baro present | 17 | flag | The board has a barometer. |
| Mag present | 18 | flag | The board has a magnetometer. |
| GPS present | 19 | flag | A GPS is configured. |
| Blackbox full | 21 | flag | The Blackbox storage is full. |
| RPM source active | 22 | flag | An RPM source is configured for motor 1. It does not say that RPM is arriving. |
| Governor mode | 23-25 | number | The configured governor mode, see below. Unlike the governor state, this is a setting. |
| Arming blocked by | 26-30 | number | The most critical reason against arming, see below. |

**Governor mode**

| Value | Shown as | Meaning |
| --- | --- | --- |
| 0 | OFF | No governor. |
| 1 | LIMIT | Limit mode. |
| 2 | DIRECT | Direct mode. |
| 3 | ELECTRIC | Electric mode. |
| 4 | NITRO | Nitro mode. |

What each governor mode does is in the Rotorflight documentation.

**Flight mode**

| Value | Shown as | Meaning |
| --- | --- | --- |
| 0 | Acro | None of the three modes below is in use. |
| 1 | Angle | Angle mode. |
| 2 | Horizon | Horizon mode. |
| 3 | Trainer | Acro trainer. |

Angle and Horizon count while the craft is disarmed or in the air: armed on the ground, neither is in use although
its switch is on. Failsafe and rescue take over from the mode shown here.

**Arming blocked by.** The flight controller keeps a list of reasons against arming, in the order of how critical
they are, and sends the first one that applies. So there can be more behind it: when one is gone, the next one
shows. The names are the ones the dashboard uses. What each flag
means and what to do about it is in the Rotorflight documentation under
[Arming disable flags](https://doc.rotorflight.org/stable/getting-started/arming/#arming-disable-flags). While the craft is armed, a reason counts for the next arming.

| Value | Shown as | Flag |
| --- | --- | --- |
| 0 | Nothing | none set |
| 1 | No Gyro | `NO_GYRO` |
| 2 | Fail Safe | `FAILSAFE` |
| 3 | RX Fail Safe | `RX_FAILSAFE` |
| 4 | Bad RX Recovery | `BAD_RX_RECOVERY` |
| 5 | Box Fail Safe | `BOXFAILSAFE` |
| 6 | Governor | `GOVERNOR` |
| 7 | RPM Signal | `RPM_SIGNAL` |
| 8 | Throttle | `THROTTLE` |
| 9 | Angle | `ANGLE` |
| 10 | Boot Grace Time | `BOOT_GRACE_TIME` |
| 11 | No Pre Arm | `NOPREARM` |
| 12 | Load | `LOAD` |
| 13 | Calibrating | `CALIBRATING` |
| 14 | CLI | `CLI` |
| 15 | CMS Menu | `CMS_MENU` |
| 16 | BST | `BST` |
| 17 | MSP | `MSP` |
| 18 | Paralyze | `PARALYZE` |
| 19 | GPS | `GPS` |
| 20 | Resc | `RESC` |
| 21 | RPM Filter | `RPMFILTER` |
| 22 | Reboot Required | `REBOOT_REQ` |
| 23 | DSHOT Bitbang | `DSHOT_BITBANG` |
| 24 | Acc Calibration | `ACC_CALIB` |
| 25 | Motor Protocol | `MOTOR_PROTO` |
| 26 | Override | `OVERRIDE` |
| 27 | Arm Switch | `ARM_SWITCH` |

A reason that is not in this list is shown as its number.

**"or not sent".** The first firmware versions with System Config do not send these two fields yet and leave
both at 0, which is also the value for *Acro* and for *Nothing*. The page cannot tell the two cases apart at once,
so it shows *Acro or not sent* and *Nothing or not sent* until one of the two fields has had another value. From
then on this firmware is known to send them, and the page shows *Acro* and *Nothing*, for as long as it sees the
sensor arrive: behind a lost link, a Reload or a pause of more than two seconds, as in a flight, it starts again. To see it, switch Angle mode or rescue on
with the craft disarmed, where the model has a switch for it: firmware that sends the fields then names the mode or a
reason.

**An example.** A raw System Status value of `0x00000008` has only bit 3 set: *RX link up* is
*Yes*, every other flag is *No*, and every number field is 0 -- failsafe *Idle*, GPS fix *None*,
battery *OK*, rescue *Off*, governor *Off*.

A field the firmware was built without (no GPS, no accelerometer) reads *No*, or its first value. The flight mode
and the arming block say so where that is possible, see above.

**Shared fields.** Five fields are also sent as sensors of their own: arm state (`ARM`), governor
state (`Gov`), PID profile (`PID#`), rate profile (`RTE#`) and battery profile (`BAT#`). Each is
shown twice, *Packed* as decoded from the packed sensor and *Own sensor* as its own sensor reads,
so the two sources can be compared on a real link. A value that disagrees reads *(differs)*; an
own sensor the model does not have, or that has not arrived, says so instead of a value. For
`ARM`, only its ARMED bit is compared: the sensor carries all arming flags, the packed sensor only
that one.

When neither packed sensor has a value, the page shows only the first two rows of each and one line
below them. Where the model lacks one of the sensors, the line says to press *Discover new* on
the model's telemetry page; where it has both and nothing arrives, it says that neither is received.

## Notes

- **A sensor the model does not have is not read.** The radio creates a telemetry sensor when the
  first value arrives while sensor discovery is on. If the flight controller sends both sensors and
  the page still says *No sensor*, press *Discover new* on the model's telemetry page.
- **Which sensors the flight controller sends is set on the flight controller.** This suite's
  *Telemetry* page (*Configuration* → *Setup* → *Telemetry*) offers *System Status* and *System
  Config* on MSP API 12.10 and later.
- **Reload looks for every sensor again**, after one was discovered or deleted while the page was
  open. A sensor the model does not have is otherwise looked for again every two seconds.
- **Where the suite uses these sensors:** governor state, the rescue state and the three profiles are read from
  the packed sensors first, and from their own sensors where the packed one does not arrive. The craft counts as
  armed when either says so. The flight mode and the arming block are shown on this page only.
  This page shows both for the five shared fields above, whichever the suite uses; the rescue state it shows
  from the packed sensor only.
- **The field layout has one owner in the suite**, `lib/system_state.lua`, and this page decodes
  through it. A value that is not a whole number from 0 to `0x7FFFFFFF` is not decoded: its raw
  value and its rows read `-`. The *Own sensor* column still reads each own sensor directly rather than through
  the packed word, so a disagreement between the two still shows.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.1.7.*
