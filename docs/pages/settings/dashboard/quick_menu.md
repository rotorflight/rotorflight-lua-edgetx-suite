---
title: Quick Settings
sidebar_label: Quick Settings
sidebar_position: 28
---

# Quick Settings

Which entries the dashboard widget's [quick menu](../../../dashboard/quick-menu.md) — the list
headed *QUICK SETTINGS* at full screen — shows, and in which order. The choice belongs to the
radio and applies to every model on it, so no flight controller has to be connected to change it.

## Where to find it

*System* → *Settings* → *Dashboard* → *Quick Settings*

Always available.

## Settings

| Setting | What it does |
| --- | --- |
| Position 1 … Position 6: area | Where the entry in that place of the quick menu comes from; the places are counted row by row, left to right. *Quick actions* are the menu's own entries, *Flight Tuning*, *Setup*, *Tools* and *Settings* are pages of the suite. A dash leaves the place empty, and it then has no second row. |
| Entry | What the place does or opens, out of the area above it. A place given another area starts on the first entry of it that no other place has. |

| Area | Entries |
| --- | --- |
| Quick actions | *ERASE BLACKBOX*, *IN-FLIGHT TUNING*, *BATTERY*, *MAIN MENU* |
| Flight Tuning | *PIDs*, *Rates*, *Tune Advisor*, *Governor*, and from *Advanced* *Filters* and *Rescue* |
| Setup | *Telemetry*, *Alignment*, from *Mixer* *Trims*, from *Controls* *Modes*, *Adjustments* and *Failsafe*, from *Power* *Battery* |
| Tools | *Copy Profiles*, *Select Profile*, *Flight Log*, and from *Diagnostics* *FBL Status*, *ELRS Link* and *System Status* |
| Settings | *General*, from *Dashboard* *Theme*, from *Audio* *Volume* |

As it comes, the menu holds *ERASE BLACKBOX*, *IN-FLIGHT TUNING*, *BATTERY* and *MAIN MENU*, in that order.

Empty places are skipped, so the menu has no gaps: a dash in *Position 1* and *BATTERY* in
*Position 2* puts *BATTERY* in the first place.

## Notes

- **The choice takes effect with the widget's next reload of the settings**, which follows a save
  on its own. With the tool opened from the widget at full screen, the menu shows the new order
  once the tool is closed.
- **An entry chosen twice counts at its first place.** After a save the page shows it there only.
- **A chosen entry still hides where it does not apply.** The menu asks each entry's own
  condition on top of this list: *IN-FLIGHT TUNING* only while its preview is on, *BATTERY* only
  with a pack for this model while disarmed, *ERASE BLACKBOX* only with a ready connection while disarmed,
  *MAIN MENU* and every page of the suite only while disarmed, and a page that needs the flight
  controller only once it has answered with firmware new enough for the page. In the rotary style an entry that is only waiting for the connection
  or for the model to be disarmed stays, grey, and says why. Taking an entry
  out here hides it always.
- **A page the connected flight controller's firmware is too old for** is missing from the quick menu in
  both styles, while the suite's own menu shows its tile greyed out; *Tune Advisor* and *Governor* need newer firmware than the
  other pages. It can be chosen here all the same, and it shows with a model whose firmware has it.
- **BATTERY PROFILE is not a position.** The menu always draws it as its last row or entry, under the
  entries chosen here, while the connection is ready, the model is disarmed and the flight controller has reported a
  battery profile with a capacity. In the rotary style it stays, grey, without a connection or while armed, and is
  left out only when a connected flight controller reports no profile with a capacity.
- **A list saved by an earlier version that names BATTERY PROFILE** reads without it. One that
  named BATTERY PROFILE alone names nothing that can be placed, and reads as the default.
- **A dash in every place empties the menu.** The header and its close box stay, so full screen
  can still be left.
- **A save the card refuses** shows *Not saved*: *The settings file could not be written to the
  SD card*, and the order is not stored.
- **Saved with the default order, the page stores nothing**, and the menu then follows whatever
  default a later release brings. Any other order is stored as it stands.
- **A dashboard theme that draws the quick menu itself** follows this list — Urban does. A theme
  that places a single entry among its own controls, such as Urban's *Profile & Tuning* page, is
  not affected by it.

## Related

- [Quick menu](../../../dashboard/quick-menu.md) — what each entry does.

*Documented against RFSuite 0.2.1.*
