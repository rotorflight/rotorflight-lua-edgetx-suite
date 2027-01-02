---
title: Theme
sidebar_label: Theme
sidebar_position: 10
---

# Theme

Which dashboard theme the widget shows, when the battery turns yellow and red on it, and whether a model may
use a theme and theme settings of its own. The theme chosen here is the one every model shows unless it has a theme of its own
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

### Battery

| Setting | What it does |
| --- | --- |
| Battery yellow at | The battery percentage at and below which the dashboard shows the battery yellow (orange or amber in some themes), 0 % to 100 %, default 30 %. |
| Battery red at | The battery percentage at and below which it shows the battery red, default 15 %. It cannot be set above *Battery yellow at*; where yellow is lowered below it, red is shown and stored at the yellow level. |

One pair for every model on this radio and every theme that colours the battery percentage: Urban, Deck,
Grid, RF Status, @RT-RC, @AERC, @SRB-RC, @KSE4, @KSE5 and @Kevd, and the percentage arcs of a theme of your
own. Urban, Deck, Grid and @KSE4 can have levels of their own on their *Look* page; see
[the notes](#notes). Default and the two Nitro themes do not colour a battery percentage.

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

- **What the percentage counts from.** SmartFuel takes the [*Consumption reserve*](../../setup/power/battery.md)
  off first, so 0 % means that the reserve is reached.
- **The spoken fuel announcements do not follow the battery levels.** Their steps are set under
  [*Audio* → *Events* → *Fuel*](../audio/events/fuel.md).
- **Levels set in a theme before the radio had a pair of its own stay.** Urban, Deck and Grid started with
  20 % and 0 %, @KSE4 with 45 % and 25 %, and a save wrote them also where nobody had chosen them. So exactly
  that pair in the radio's file reads as *As in the suite*; any other stands, and so does every level in a
  model's file. A pilot who wants the old pair sets it once more on the theme's *Look* page.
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
  failed* with the reason: *The settings file could not be written to the SD card* where the card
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
  draws *Default* for it. The [standby screen](../../../dashboard/standby-screen.md) says so for the radio's *Theme*, and for a model's
  own once that model was connected; a phase override is not named there. Where RFSuite brings a theme under that folder name, that one is shown and drawn instead
  ([User themes](../../../dashboard/user-themes.md)). The stored choice stays until another theme is picked there, so saving the page for any
  other reason does not replace it (a model's own choice is also cleared by *Reset all* on its page); for the rest of the visit the entry stays in the list, so it
  can be picked back. A phase override keeps its stored choice also while *Per-Phase Themes* is
  off and its select is hidden.
- **A theme installed with the RFSuite updater** under the name of one that comes with RFSuite stands in that one's place, as
  *Urban (installed)* for example, with the settings made for it ([User themes](../../../dashboard/user-themes.md)).
- **A theme written for a newer RFSuite** can be chosen and is shown like any other. Under the selects the page then says
  *This theme is written for a newer RFSuite. Some of it may not work.*, and the dashboard says it once more
  ([Themes](../../../dashboard/themes.md)). An update of the suite helps.
- **The theme list is kept between visits.** The page lists the theme folders when it is first
  opened and keeps that list while the tool runs, until the tool drops the page from its cache of
  recently opened pages. The page has no *Reload*: a theme copied onto the card while the tool is
  open is offered once the tool has been closed and opened again.

## Related

- [Settings](settings.md) — the theme settings, standard and per model.
- [Dashboard themes](../../../dashboard/themes.md) — every theme that ships with the suite, with a
  picture of each of its three screens.

*Documented against RFSuite 0.1.7.*
