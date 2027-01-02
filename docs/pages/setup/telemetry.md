---
title: Telemetry
sidebar_label: Telemetry
sidebar_position: 30
---

# Telemetry

Configuration of flight controller telemetry sensors. The flight controller can stream real-time flight data to the transmitter over CRSF (Crossfire / ELRS) or FrSky SmartPort.

## Where to find it

*Configuration* → *Setup* → *Telemetry*

In the menu from user level *Intermediate*.
Read-only while the model is armed.

## Mode Awareness

With a CRSF receiver, the header of the page indicates the active telemetry mode configured on the flight controller:

- **CRSF Telemetry: Native**: The flight controller sends standard CRSF frames for the native sensors whose IDs occupy telemetry slots (e.g. Attitude, Flight Mode, Altitude). These sensors are locked on in the page because removing them from the slots would stop the flight controller from sending them. Additional custom sensors require Custom mode. Unmanaged sensor slots on the flight controller are preserved in place, and conflicting individual sub-axes (e.g. pitch/roll/yaw attitude) are disabled when their parent is native-locked.
- **CRSF Telemetry: Custom**: The flight controller transmits individual custom telemetry sensors selected from the catalog.

## Sensor Groups

The page opens on a list of sensor groups -- Battery, Voltage, Current, Temperatures, ESC 1,
ESC 2, RPM, Barometer, Gyro, GPS, Status, Profiles, Control, System and Debug. Each row shows how
many of the group's sensors are switched on, of all the group offers (for example `5 / 7`).
The chevron opens the group, which shows a switch for each of its sensors and nothing else; Back
returns to the list, and Back on the list leaves the page. A group and the list each open at their
top; a sensor switched on or off leaves the group where it is.
Sensor names are translated like the rest of the page.

Switches changed in one group are kept while another group is opened, and Save writes all of
them at once from either level. Leaving the page without saving discards them.

The mode header and the native-mode note are shown on the list only, with a CRSF receiver. With any other receiver, no CRSF header or warning is shown and the native sensors are ordinary switches.

## Status channels (System Status and System Config)

With firmware that has MSP API 12.10 or newer, the list of groups starts with one switch,
**Status channels**. It turns the two packed sensors **System Status** and **System Config** on or
off together; they are not rows of the Status group any more. On older firmware the switch is not
shown and the Star button does not select them. They pack the arm state, governor and rescue state,
failsafe phase, profile numbers and other flight controller status into two sensors (`STAT` and
`SCFG` on CRSF). The switch reads on only when both are selected; a flight controller set up with
just one of them shows it off, and a save that leaves the switch alone keeps that one as it was.
Below the switch the page says that the two are recommended for the suite and the dashboard (in the
warning colour while they are off): the Helicopter Setup wizard checks for both before its hints, and
the [System Status page](../tools/diagnostics/system_status.md) shows only the fields of the one that
arrives, and none without either.

Switching it off after a *Replace* (below) that has not been saved yet selects the replaced singles
again. A save that would leave any of the six readings below with neither a packed sensor nor its
single asks first and names them.

The two also carry six single sensors: Arming Flags, Rescue State, Governor State and the PID,
Rates and Battery Profile. While the two packed sensors arrive, the suite and the dashboard read
those values from them, whether or not the individual sensors are selected too; without them, from
the individual sensors. The model counts as armed when either says so. On CRSF custom telemetry the
suite also publishes them on the radio under their
own names (`ARM`, `Resc`, `Gov`, `PID#`, `RTE#`, `BAT#`) from the two packed sensors, so logical
switches, special functions, other scripts and the telemetry log that read them keep working. `ARM`
is the exception: it then reads 0 (disarmed) or 1 (armed) instead of the full flags, where 2 also
means *disarmed, armed before* and 3 *armed again*. A switch that tests for armed as `ARM` = 3, or
uses another of its values, has to be changed. A single the flight
controller still sends always wins over the derived value. The radio adds a sensor row only while
its sensors are being discovered, so a model that never had one of these rows gets it at the next
discovery.

### Replacing the single sensors

With the switch on, both packed sensors arriving on the radio and CRSF in custom mode, the list
shows how many of the six single sensors are also selected, and a **Replace** button. Replace
switches those singles off, freeing their slots on the flight controller; nothing changes until
Save. In their group a replaced single reads *(via status channels)*, and switching it on again
keeps it deliberately. When a save drops a single the flight controller was sending, its question
names the sensors as replaced, since the radio keeps them under the same names; it takes the place
of the usual save question and is asked even when *Confirm on Save* is off. With Arming Flags among
them it also says that `ARM` then reads only 0 or 1. Answering **No** writes nothing. The offer is not shown on S.Port, where the radio decodes the sensors itself, nor in native
CRSF mode, where no custom sensor is sent. The Star button still selects the singles as before.

## Sensor Slots & Limits

The flight controller provides up to 40 telemetry sensor slots (`telemetry_sensors[40]`).
Any sensor slot holding an ID outside the custom catalog (such as native CRSF sensors or aggregate sensors) is preserved in place upon saving. Saving writes selected catalog sensors to available slots while ensuring the total number of enabled sensors does not exceed the 40-slot hardware limit.

Both levels show a line `Sensors: n / 40`: the number of slots a save would fill. It counts
every switched-on sensor, the native sensors that are locked on in native mode, and the
preserved slots the page does not list. It updates as a switch is changed. Above 40 it is drawn
in the warning colour and says that more than 40 cannot be saved; Save then refuses with the
same message as before. The line and the save check use the same count.

## Actions

- **Save**: Writes the enabled telemetry sensors to the flight controller and saves to EEPROM.
  Save requires the complete telemetry record (all 40 slot bytes) and receiver configuration from the same
  flight controller on this visit. If its identity became known only after the reads, use Reload.
  Success is reported only after the telemetry write and EEPROM commit succeed; a refused or unanswered write or commit reports an error and keeps the selection unsaved. Once the values are stored, the save restarts the flight controller, because it sets up its telemetry sensors and the CRSF telemetry mode only at start-up; if that restart is not confirmed, the values are stored but may take effect only at the next power cycle (see Saving configuration).
  Save keeps every selected sensor in its existing slot. A switched-off sensor frees its slot without moving the others, and newly switched-on sensors fill the lowest free slots in catalogue order, which can be a slot freed in the same save.
  After the save settles, the page reads the configuration again before allowing another Save.
  ELRS -> RF sync obtains a current accepted telemetry record, keeping the stored sensor slots.
- **Reload**: Re-reads the current telemetry and receiver configuration from the flight controller.
- **Star (*)**: Loads default custom telemetry sensors into the selection. Which ones depends on the flight controller the page was read from, also while the link is away for a moment.

## Related

- [Custom telemetry sensors](../../reference/telemetry-sensors.md) — how the values selected here
  become sensors on the radio, and why an unrecognised sensor costs more than itself.
