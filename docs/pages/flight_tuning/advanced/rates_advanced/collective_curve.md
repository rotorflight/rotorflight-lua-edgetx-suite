---
title: Collective Curve
sidebar_label: Collective Curve
sidebar_position: 25
---

# Collective Curve

Sets how much collective each stick position gives, with separate end points for positive and negative pitch. The curve belongs to the active rate profile, whose number appears in the page heading.

## Where to find it

*Configuration* → *Flight Tuning* → *Advanced* → *Rates (Advanced)* → *Collective Curve*

Shown from MSP API 12.10. Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| -100 to 100 (nine fields) | Collective at that stick position, in percent; -100 is full negative stick, 100 full positive. Range: -100 to 100. The default is a straight line: each field equals its stick position. |
| Refresh Graph | Redraws the graph with the values just entered. |
| Straight Lines | Draws straight lines from both end points to the middle point. |

The curve is applied to the stick before the collective rate and expo, so 100 is the maximum collective set on the [Rates](../../rates.md) page.

To set only the end points:

1. Set the maximum collective on the Rates page to the larger of the two pitch ranges you want. With rate type *None* that page is read-only: select another type on the [Rate Table](table.md) page first.
2. Change the first field (full negative) or the last field (full positive) for the smaller side. With 12° maximum collective and a linear collective rate, -75 gives -9° at full negative stick; with a softened centre (Expo) it is less.
3. Press *Straight Lines*, then Save.

The middle field is the collective at mid stick. Leave it at 0 unless you want pitch there.

The curve and the rate limit the stick only. The pitch at the blades also depends on the mixer's collective calibration and limits: check it with a pitch gauge.

## Saving

Save writes the nine points, commits them once to EEPROM, and reports success only once the flight controller has stored the values; a failed write or commit is reported, and a successful save re-reads the curve without a reboot. A profile switch the radio sees between pressing Save and the first write going out stops the save before anything is written.

## Related

- [Rates](../../rates.md)
- [Rotorflight documentation: Profiles](https://doc.rotorflight.org/configurator/tabs/profiles/)

*Documented against RFSuite 0.2.1.*
