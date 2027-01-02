---
title: RPM
sidebar_label: RPM
sidebar_position: 30
---

# RPM

Configure the source of motor speed, the drivetrain gear ratios and the motor pole count.
Saving reboots the flight controller.

## Where to find it

*Configuration* → *Setup* → *ESC & Motors* → *RPM*

In the menu from user level *Intermediate*.
Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| RPM Sensor | Enables the FC's RPM sensor feature. |
| DShot RPM Telemetry | Enables RPM telemetry for a DShot motor protocol. |
| Main Motor Ratio | Pinion and main gear tooth counts. |
| Tail Motor Ratio | Rear and front gear tooth counts. |
| Motor Pole Count | Even count from 2 to 254. |

## Saving

Both the complete Motor Configuration and Feature Configuration must be read from the same
flight controller before the page can be saved. If either read is incomplete, reload the page.
The throttle settings, other motor fields and other feature bits retain the values from those
reads. Saving stores both configurations and restarts the flight controller. The result remains
available if the page is left while the restart continues.

See [Saving configuration](../../../reference/saving.md) for what happens if a read, save or
restart cannot be confirmed.
