---
title: GPS
sidebar_label: GPS
sidebar_position: 140
---

# GPS

Where the flight controller takes its GPS data from, and how it sets the receiver up.

## Where to find it

*Configuration* → *Setup* → *GPS*

In the menu from user level *Intermediate*.
Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Protocol | Where the GPS data comes from. *NMEA* and *UBLOX* read a GPS receiver on a port with the *GPS* function. *MSP* takes data sent to the flight controller over MSP. *FBUS* takes it from a sensor on an *FBus Out* or *S.PORT Master* port, *CRSF* from a sensor on a *CRSF Sensors* port. *CRSF* is offered from MSP API 12.10, and on an older flight controller only where it is already stored. Default *NMEA*. |
| Auto-baud | Tries the other baud rates while the receiver does not answer. Not shown for *FBUS* and *CRSF*. Default off. |
| Auto-config | Lets the flight controller set up a u-blox receiver at power-up. Not shown for *FBUS* and *CRSF*. Default on. |
| SBAS mode | The correction satellites a u-blox receiver uses: *Auto-detect*, the system of one region (EGNOS, WAAS, MSAS or GAGAN), or *None*, the default. Shown for *UBLOX* with *Auto-config* on. |
| Use Galileo | Uses the European Galileo satellites in place of the Japanese QZSS. Shown for *UBLOX* with *Auto-config* on. Default off. |
| Set home point once | On, only the first arming after power-up sets the home point; off, every arming sets it. Default off. |

## Notes

- The GPS feature has to be on, under [Configuration](configuration.md); this page says so where it is
  off.
- The port is set under [Ports](ports.md), with its baud rate for a GPS receiver. The flight
  controller turns the GPS feature off when it finds neither a *GPS* port nor, for *FBUS* and
  *CRSF*, the sensor's port; *MSP* needs none.
- Choosing *FBUS* or *CRSF* turns *Auto-baud* and *Auto-config* off, as neither opens a GPS port.
- [CRSF Sensors](../tools/diagnostics/crsf_sensors.md) shows what a CRSF sensor sends, whichever
  protocol is set here.
- **Save stores the settings and restarts the flight controller.** Save requires complete Feature and GPS configuration reads from the same flight controller on this visit. If its identity became known only after the reads, use Reload before saving. A verified restart refreshes the GPS configuration. See [Saving configuration](../../reference/saving.md).
- A flight controller firmware built without GPS support has nothing to set: the page says so.

## Related

- [Rotorflight documentation: GPS tab](https://doc.rotorflight.org/configurator/tabs/gps/)

*Documented against RFSuite 0.4.0.*
