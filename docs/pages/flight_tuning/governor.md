---
title: Governor
sidebar_label: Governor
sidebar_position: 40
---

# Governor

Tune headspeed, throttle limits, governor gains, precompensation, Tail Torque Assist and the
governor's behaviour in the active PID profile. The heading shows the profile number and the governor mode the flight
controller runs: OFF while the GOVERNOR feature is off, whatever mode is stored (when the flight controller reported its feature setting at connect).

## Where to find it

*Configuration* → *Flight Tuning* → *Governor*

Read-only while the model is armed.
Needs MSP API 12.09; hidden on an older flight controller.

With governor mode OFF the page shows a disabled message instead of fields, and Save and
Reload are disabled. LIMIT and DIRECT show only the two throttle limits. ELECTRIC shows all
fields below, NITRO all but the last two switches. The heading names the mode as *Setup* → *Governor* → *General* lists it,
in the suite's language (*Settings* → *Localization* → *Language*).

With the flight controller's GOVERNOR feature off, no governor runs regardless of the stored
mode. The page shows the mode as OFF and hides the governor gains, as *Setup* → *Governor* →
*General* does. The stored mode is kept and returns when the feature is switched on. If the
feature setting could not be read at connect, the page shows the stored mode until *Setup* →
*Governor* → *General* has been opened.

## Settings

Values are read from the flight controller. All fields except the throttle limits are shown
only in ELECTRIC and NITRO modes.

| Setting | What it does |
| --- | --- |
| Full headspeed (rpm) | Target headspeed is the full headspeed times the throttle input. Page range: 0 to 30000 rpm, in steps of 10. |
| Min throttle (%) | The minimum throttle output the governor may use. Page range: 10 to 100%; also shown in LIMIT and DIRECT. |
| Max throttle (%) | The maximum throttle output the governor may use. Page range: 10 to 100%; also shown in LIMIT and DIRECT. |
| Throttle fallback drop (%) | When the RPM signal is lost while the governor is active, it goes into the state FALLBACK. There the throttle output is lowered by this share, so that the pilot notices, but not below *Min throttle*. It comes on top of what is lost with *Fallback precompensation* off. 0 to 50 %, in steps of 1 %. Firmware default: 10 %. |
| Master gain | Master PID loop gain, usually 10..100. Page range: 0 to 255. |
| Gains / P | PID loop P-term gain, usually 10..100. Page range: 0 to 255. |
| Gains / I | PID loop I-term gain, usually 10..100. Page range: 0 to 255. |
| Gains / D | PID loop D-term gain, usually 0..100. Page range: 0 to 255. |
| Gains / FF | Collective/cyclic feedforward gain, usually 0..100. Page range: 0 to 255. |
| Precomp / YAW | How much yaw is mixed into the feedforward, usually 20..100. Page range: 0 to 255. |
| Precomp / CYC | How much cyclic is mixed into the feedforward, usually 20..100. Page range: 0 to 255. |
| Precomp / COL | How much collective is mixed into the feedforward, usually 20..100. Page range: 0 to 255. |
| Tail Torque Assist / MASTER GAIN | Tail Torque Assist gain; raises headspeed to control the tail in the negative direction, usually 50..150. Page range: 0 to 255. |
| Tail Torque Assist / LIMIT | Maximum Tail Torque Assist headspeed increase over Full headspeed, usually 20..50%. Page range: 0 to 255%, in steps of 1%. |
| Behaviour / Fallback precompensation | On: in the state FALLBACK the throttle still follows collective, cyclic and yaw through the precompensation. Off: it no longer follows them. |
| Behaviour / Governed spoolup | On: the governor's PID controller already runs during spoolup, once the throttle input and the throttle output are above the handover throttle. Off: the throttle is only ramped up. |
| Behaviour / Voltage compensation | Corrects the throttle for the battery voltage, up as it sags. ELECTRIC only, and only with ADC as the voltage source. |
| Behaviour / Dynamic minimum throttle | Raises the lowest throttle the governor may use while it holds the headspeed, so that the throttle does not drop far when the headspeed goes above its target. ELECTRIC only. |

The four switches are off in the firmware's defaults. Each has a **?** of its own.

## Notes

- *Voltage compensation* needs ADC as the voltage source under *Setup* → *Power* → *Sources*. With another source the
  flight controller ignores the switch, and the row is named *Voltage compensation (needs ADC)*. If the suite could not
  read the source, the row has its plain name. The flight controller looks at the source when it loads the profile: after
  a change of the source, save this page, switch the profile or restart the flight controller.
- In LIMIT and DIRECT the flight controller switches the four itself off when it loads the profile.
- In NITRO, *Voltage compensation* and *Dynamic minimum throttle* are not shown; a save stores them as they were read. So
  it does with the governor flags that no row shows.
- Set the operating mode under *Setup* → *Governor* → *General*; this page changes only the
  governor profile, including the fields shared with *Flight Tuning* → *Advanced* → *Tail Rotor*.
- Changing headspeed can require the PID controller gains to be tuned again.
- A profile switch keeps unsaved edits on screen and refuses Save until the original profile
  is selected again or Reload reads the new one.
- Save requires complete governor configuration and governor profile records from the current
  flight controller and the captured active PID profile. A profile change during a read or a
  reply from an old visit cannot authorize a save. If the controller identifies itself after an
  earlier read, the page reads the records again by itself while nothing is changed on it; with a
  change on it, Reload does.
- A profile switch between pressing Save and the first write going out stops the save before
  anything is written. One right before the write arrives stops it before it is stored.
- Save writes the values present when pressed, then commits them to EEPROM without a restart;
  success is reported only after the flight controller confirms storage, and the page reads
  back the values. A refused or failed save keeps the edits unsaved.
  See [Saving configuration](../../reference/saving.md).

## Related

- [Rotorflight governor documentation](https://doc.rotorflight.org/docs/configurator/tabs/governor)
- [Rotorflight governor profile settings](https://doc.rotorflight.org/docs/configurator/tabs/governor#governor-profile-settings)

*Documented against RFSuite 0.4.0.*
