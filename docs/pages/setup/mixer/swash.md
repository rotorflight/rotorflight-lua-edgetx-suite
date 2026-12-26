---
title: Swashplate
sidebar_label: Swashplate
sidebar_position: 10
---

# Swashplate

Select the rotor head type, the direction of the main rotor, and the directions of the aileron,
elevator and collective mixer inputs.

## Where to find it

*Configuration* → *Setup* → *Mixer* → *Swashplate*

Read-only while the model is armed.

## Settings

| Setting | What it does |
| --- | --- |
| Swashplate type | Selects None, Direct, CPPM 120/135/140, FPM 90 L or FPM 90 V. |
| Main rotor direction | CW or CCW. |
| Aileron direction | Normal or Reversed. |
| Elevator direction | Normal or Reversed. |
| Collective direction | Normal or Reversed. |

## Notes

Save requires the complete mixer configuration and all three indexed input records from the current
controller and page visit. A failed or partial read requires Reload. Save preserves the other fields
of those records, stores the configuration and restarts the controller when the swashplate type changed.
A direction-only save does not request a restart. The page reads the settings again after a stored save.

See [Saving configuration](../../../reference/saving.md).
