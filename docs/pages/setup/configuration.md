---
title: Configuration
sidebar_label: Configuration
sidebar_position: 10
---

# Configuration

Set the craft name, control-loop frequency and flight-controller features.
The PID loop and feature switches have inline help; the header help explains the name limit
and saving.

## Where to find it

*Configuration* → *Setup* → *Configuration*

Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Craft name | The helicopter's name for the OSD, Blackbox logs and diff/dump output, with at most 16 characters. |
| PID loop speed | How often the PID loop runs. Choices divide the board's gyro sample rate by 1, 2, 3 or 4 and are labelled in kHz with two decimals (a 3.2 kHz gyro gives 3.20, 1.60, 1.07 and 0.80 kHz). Until the board has reported that rate, the labels are rounded from the measured gyro interval instead. A stored divisor outside this list is also shown. Rotorflight recommends 1 to 2 kHz; higher rates increase CPU load with little or no benefit, and Realtime Load should stay at or below 70%. |
| GPS | Enables GPS telemetry support; assign the port the GPS uses under [Ports](ports.md) first; which function that is depends on the protocol on the [GPS](gps.md) page, and *MSP* needs none. GPS is not used for flight control. |
| LED_STRIP | Enables support for WS2811/2812 RGB LED strips. |
| CMS | Enables the firmware's Configuration Menu System. |

## Notes

Save writes these settings to EEPROM and restarts the flight controller, so the link drops
briefly. Save waits for the page's STATUS, craft name, advanced configuration and feature
records to be accepted together from the same controller and page visit. Use Reload if a read
fails or the controller is identified after the read. The page reads the settings again after
a stored save. See [Saving configuration](../../reference/saving.md).

The gyro sample rate is asked for after the settings are shown, so the PID loop labels may
change once, shortly after the page opens.

## Related

- [Rotorflight documentation: Configuration tab](https://doc.rotorflight.org/configurator/tabs/configuration/)

*Documented against RFSuite 0.2.1.*
