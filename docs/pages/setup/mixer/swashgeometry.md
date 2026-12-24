---
title: Swashplate Geometry
sidebar_label: Geometry
sidebar_position: 20
---

# Swashplate Geometry

The swashplate's gains, pitch limits, phase and tilt correction. The header `*` lets the sticks
move the swashplate through the mixer while these values are set, so every change can be watched
on the model as it is made.

## Where to find it

*Configuration* → *Setup* → *Mixer* → *Geometry*

Read-only while the model is armed.

Starting live adjustments first requests a fresh flight-controller UID for the current page
read. A controller without a UID can continue only on its original uninterrupted connection.
A changed connection ends the live adjustment, and the page says so. With the same flight controller back
it can be started again; values changed meanwhile stay on the page.
The title shows the `*` once the flight controller has confirmed it; if it does not, the page takes it back and says so.

The flight controller also lets go by itself, about three seconds after the radio falls silent: switched
off, out of range, or the tool closed by the radio. On a slow link it takes up to nine seconds. Older firmware
cannot do this and holds until `*` is switched off or the flight controller restarts. On the radio's own
*Tools* page a question that stays open for longer than that, such as *Save?*, ends it too. The page says so.

## Settings

| Setting | What it does |
| --- | --- |
| Cyclic Calibration | Cyclic gain, 20.0% to 200.0%, matched to the mechanical gain of the rotor head. |
| Collective Calibration | Collective gain, 20.0% to 200.0%, matched to the mechanical gain of the rotor head. |
| Geo Correction | -25.0% to +25.0%, in steps of 0.2%. Adjust until the positive and negative collective deflections are equal. |
| Cyclic Pitch Limit | The most cyclic blade pitch the mixer commands, 0.0° to 20.0°. |
| Collective Pitch Limit | The most collective blade pitch the mixer commands, 0.0° to 20.0°. |
| Total Pitch Limit | The most total blade pitch, cyclic and collective together, 0.0° to 36.0°. |
| Phase Angle | Phase offset of the swashplate controls, -180.0° to +180.0°. |
| Collective Tilt Correction + | -100% to +100%. At full positive collective, adjust until the swashplate pivot ball stays still while cyclic is added. |
| Collective Tilt Correction - | -100% to +100%. The same at full negative collective. |
| Save | Writes the geometry to EEPROM. |
| Reload | Reads the geometry from the flight controller again. |
| Star (`*`) | Switches swash setup mode on, after confirmation. Pressed again, it switches it off. |

## Swash setup mode

With `*` on, the flight controller passes the sticks through the mixer for setup, and the title
shows a `*`. A changed value is sent at most every 200 ms and applied at once, without an EEPROM
write. Save keeps it; leaving the page or Reload without Save puts back the geometry the flight
controller had before, and leaving the page also switches setup mode off. If a save fails after
`*` was used on the visit, the page stays unsaved, and leaving it puts back the geometry the flight
controller has stored; without `*`, **Restart FC** in the notice after the failed save does that.

While setup mode is on, the flight controller refuses to arm. Nothing is sent while the model is
armed. If the flight controller does not report whether it is armed, the confirmation says so:
make sure the rotors cannot spin before you confirm.

## Related

- *Configuration* → *Setup* → *Mixer* → *Trims* trims the swashplate with the servos held at
  centre.
- [Rotorflight documentation](https://doc.rotorflight.org/)

*Documented against RFSuite 0.2.2.*
