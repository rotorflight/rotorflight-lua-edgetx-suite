---
title: Blackbox Logging
sidebar_label: Logging
sidebar_position: 20
---

# Blackbox Logging

Which groups of values the flight controller writes to its Blackbox log. What a group records
depends on the sensors and features present: most groups are left out without their sensor, and
the second ESC's values are logged as zero while no data comes from it.

## Where to find it

*Configuration* → *Setup* → *Controls* → *Blackbox* → *Logging*

Read-only while the model is armed. The switches can be changed only while the flight controller
supports the Blackbox and a logging device and a logging mode are set on
*Blackbox* → *Configuration*; otherwise they are greyed.

## Settings

Every row has a `?` beside its switch with the same explanation.

| Setting | What it does |
| --- | --- |
| Command | Logs the stick commands for roll, pitch, yaw and collective, plus the throttle command. |
| Setpoint | Logs the setpoints the flight controller aims for on roll, pitch, yaw and collective. |
| Mixer | Logs the stabilized roll, pitch, yaw and collective values the flight controller feeds into the mixer. |
| PID | Logs the P, I, D and feedforward terms for roll, pitch and yaw, plus boost and offset terms when those gains are set. |
| Attitude | Logs the attitude angles the flight controller estimates for all three axes. |
| Gyro Raw | Logs the gyro rates for all three axes before the main gyro filters. |
| Gyro | Logs the filtered gyro rates for all three axes. |
| Acc | Logs the accelerometer readings for all three axes, if the board has an accelerometer. |
| Mag | Logs the magnetometer (compass) readings, if a magnetometer is present. |
| Alt | Logs the estimated altitude and climb rate, if a barometer is present; the estimate can also use GPS. |
| Battery | Logs the battery voltage and current, each only if its sensor is configured. |
| RSSI | Logs the receiver signal strength (RSSI), if an RSSI source is configured. |
| GPS | Logs the GPS satellite count, position, altitude, speed and course, if the GPS feature is enabled. Shown only while the GPS feature is on. |
| RPM | Logs the headspeed and, with a second motor output, the tail speed. |
| Motors | Logs the output value the flight controller sends to each motor. |
| Servos | Logs the output value of each servo, up to eight servos. |
| VBEC | Logs the BEC voltage measured by the flight controller, if the board can measure it. |
| VBUS | Logs the +5 V supply voltage measured by the flight controller, if the board can measure it. |
| Temps | Logs the flight controller's processor temperature, plus the ESC temperature when ESC telemetry is on. |
| ESC | Logs the ESC telemetry: voltage, current, consumption, RPM, throttle, PWM and temperature. Shown with MSP API 12.07 and later and the ESC sensor feature on. |
| BEC | Logs the BEC voltage and current reported by the ESC telemetry. Shown with MSP API 12.07 and later and the ESC sensor feature on. |
| ESC2 | Logs the telemetry of a second ESC: voltage, current, consumption, RPM and temperature. Shown with MSP API 12.07 and later and the ESC sensor feature on. |
| Governor | Logs the governor's target and requested headspeed and its P, I, D, feedforward and sum terms. Shown with MSP API 12.09 and later and the governor feature on. |

## Notes

- While the controller logs, during the grace period after a flight and while it erases its flash, it does not take a new Blackbox configuration. Save reads the configuration back and says that it was not saved; try again when logging has ended.
- *Save* writes the selection to the flight controller; it does not restart it. *Unsaved changes*
  shows under the last row as soon as a switch is changed. A change leaves the page where it is:
  the next turn of the wheel goes to that row's `?`, the turn after it to the next row.
- Save requires a complete feature and Blackbox configuration read from the current controller. A missing or incomplete reply requires another read. If the controller identifies itself after an initial unidentified read, reload before saving.
- Changing the logging groups preserves the remaining Blackbox configuration and any flags the page does not display.
- What is logged is decided by the flight controller; the page only selects the groups.

## Related

- [Rotorflight Blackbox](https://doc.rotorflight.org/)

*Documented against RFSuite 0.3.1.*
