---
title: Theme
sidebar_label: Theme
sidebar_position: 10
---

# Theme

Which dashboard theme the widget shows, and whether a model may use a theme and theme settings
of its own. The theme chosen here is the one every model shows unless it has a theme of its own
switched on; theme settings of its own alone do not change which theme it shows. A model's own theme
is set on its page under [*Per-Model Settings*](overrides.md).

## Where to find it

*System* → *Settings* → *Dashboard* → *Theme*

Always available, with or without a flight controller connected.

The first time the page is opened, a loading bar is shown while the installed themes are read, a few
per step. With theme files the radio has not opened before this can take several seconds. The settings
appear when the last one is read. While the craft is armed they are read in one go, without the bar.

## Settings

### Dashboard Theme

| Setting | What it does |
| --- | --- |
| Theme | The dashboard theme of every model without a theme of its own. A theme covers all three flight phases — before, during and after the flight — itself. With nothing stored it is *Default*, the theme the dashboard draws then. |
| Inflight Override, Postflight Override | Only while *Per-Phase Themes* is on. A different theme for that one phase; left at *Use theme above*, the phase keeps the theme above. |

### Per-Model Settings

| Setting | What it does |
| --- | --- |
| Allow per-model settings | Whether any model on this radio may use its own theme and its own theme settings. Off, every model shows the theme above with the standard theme settings, whatever its own file holds. |
| *(a note)* | Where a model's own theme and theme settings are set: *Settings* → *Per-Model Settings*. |

A model's own theme and theme settings are set under
[*Dashboard* → *Settings* → *Per-Model Settings*](overrides.md), for any model the card holds
settings for, with or without its flight controller connected.

### Advanced

| Setting | What it does |
| --- | --- |
| Per-Phase Themes | Adds the inflight and postflight overrides to the theme above and to each model's own theme. Off by default; turning it off keeps the overrides stored and ignores them. |

## Notes

- **Switching off keeps the values.** Turning *Allow per-model settings* off does not delete
  anything: every model's own theme and theme settings stay in its file and are ignored until the
  switch is on again.
- **A card from an earlier version** has neither switch stored. A model keeps what it already
  used: one that had a theme of its own (the former *Model Override* switch) or any theme setting
  of its own still uses them. The page shows *Allow per-model settings* on, as the dashboard
  treats a switch that was never stored, and stores it only once it is changed, so saving the page
  for another reason leaves every model as it was. Switching it off and saving turns the per-model
  values off for every model on this radio, without deleting them.
- Saving writes the radio's file only; a model's file is written from its page under
  *Per-Model Settings*. The page reports *Saved* when the file was written, and otherwise *Save
  failed* with the reason: *the settings file could not be written to the SD card* where the card
  refused it.
- **The post-flight screen keeps the model's theme after the battery is unplugged.** A model with
  a theme of its own shows that theme on its post-flight screen also once the flight controller
  has stopped answering, until the next flight controller connects, also when a Setup > Power
  page is opened from the dashboard in that stretch. Its model-specific theme settings stay
  too, even when the disconnected session has released the model's file. Settings the model
  does not override still follow the radio's values. The next connection clears this retained
  context before loading another model.
- **On a reconnect the dashboard chooses its theme once the flight controller has identified
  itself.** Until then the connection screen stays up, so a model with a theme of its own goes
  straight back to that theme instead of passing through the radio's theme first and loading its
  own from the SD card again. A flight controller that does not identify itself gets the radio's
  theme. A model armed before it has identified itself keeps the connection screen until the
  disarm: the flight controller is asked again then, and its theme follows.
- **A stored theme that is not on the card** — a user theme deleted or renamed, or a card moved
  between versions — is shown as its folder name followed by *(not installed)*, in whichever select stores
  it: the theme, a phase override, or the model's own theme. A folder name too long for the
  select is cut with `...` before *(not installed)*, so the remark is kept before any of the name. The dashboard
  draws *Default* for it. The stored choice stays until another theme is picked there, so saving the page for any
  other reason does not replace it (a model's own choice is also cleared by *Reset all* on its page); for the rest of the visit the entry stays in the list, so it
  can be picked back. A phase override keeps its stored choice also while *Per-Phase Themes* is
  off and its select is hidden.
- **The theme list is kept between visits.** The page lists the theme folders when it is first
  opened and keeps that list while the tool runs, until the tool drops the page from its cache of
  recently opened pages. The page has no *Reload*: a theme copied onto the card while the tool is
  open is offered once the tool has been closed and opened again.

## Related

- [Settings](settings.md) — the theme settings, standard and per model.
- [Dashboard themes](../../../dashboard/themes.md) — every theme that ships with the suite, with a
  picture of each of its three screens.

*Documented against RFSuite 0.1.7.*
