---
title: Blackbox Configuration
sidebar_label: Configuration
sidebar_position: 10
---

# Blackbox Configuration

Configure the flight controller's Blackbox device, logging mode, sampling rate and debug values.

## Where to find it

*Configuration* → *Setup* → *Controls* → *Blackbox* → *Configuration*

Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Logging device | Selects Disabled, Onboard Flash, SD Card or Serial Port from the available devices. |
| Logging mode | Selects Off, Normal, Armed or Switch. |
| Logging rate | Sets the sampling rate, calculated from the flight controller's PID task interval and the selected divisor. A divisor already on the controller appears as a custom rate if it is outside the presets. |
| Disarm grace period | How many seconds logging continues after disarming, for Normal and Armed modes with a device set. |
| Initial erase | How much onboard flash space to erase initially, in KiB. |
| Rolling erase | Whether onboard flash uses rolling erase. |
| Debug Mode | Which extra data is logged, by the flight controller's own name for it. The list offers the modes the controller reports; one that the suite has no name for yet reads *Custom* and its number. A stored number beyond them reads *Unknown* and the number, and Save leaves it as it is. |
| Debug Selection | Selects the debug axis or value used by the selected debug mode. |

The grace period and flash erase fields are enabled on supported firmware. Flash erase applies to onboard flash only.

## Notes

- While the controller logs, during the grace period after a flight and while it erases its flash, it does not take a new Blackbox configuration. Save reads the configuration back and says that it was not saved; try again when logging has ended.
- Save writes the Blackbox and debug configurations and commits them to EEPROM. It restarts the flight controller where the logging device, the logging rate, Debug Mode or Debug Selection was changed, because the flight controller takes these over only as it starts: with the device on *Disabled* at power-on, for example, nothing is logged before the next start. The other settings count at once.
- Save requires complete STATUS, feature, Blackbox and debug replies from the current controller. A missing or incomplete reply requires another read. If the controller identifies itself after an initial unidentified read, reload before saving.
- Configuration and Logging share the Blackbox record. Values outside the edited fields are carried through the save so the separate Logging selection stays intact.

## Related

- [Blackbox Logging](logging.md)
- [Blackbox Status](status.md)
- [Saving configuration](../../../../reference/saving.md)

*Documented against RFSuite 0.4.0.*
