---
title: ESC Beacon
sidebar_label: ESC Beacon
sidebar_position: 20
---

# ESC Beacon

The DShot beacon: the ESCs make the sound through the motors. It sounds only while the motors are
stopped. The flight controller's own buzzer is set on
[Beepers Configuration](configuration.md).

## Where to find it

*Configuration* → *Setup* → *Controls* → *Beepers* → *ESC Beacon*

Read-only while the model is armed.

## Settings

Every row has a `?` beside its control with the same explanation.

| Setting | What it does |
| --- | --- |
| ESC beacon tone | Selects which of the five DShot beacon tones the ESCs play through the motors. |
| RX lost | Lets the ESCs beep through the motors after signal loss, once armed since power-up, while disarmed with the motors stopped. |
| RX set | Lets the ESCs beep through the motors while the Beeper mode is switched on from the radio, disarmed with the motors stopped. |

## Notes

- The beacon needs ESCs driven by DShot; how loud it is, is set in the ESC itself.
- *Save* writes the settings to the flight controller; it does not restart it. *Unsaved changes*
  shows under the last row as soon as a setting is changed. A change leaves the page where it is.

## Related

- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.3.1.*
