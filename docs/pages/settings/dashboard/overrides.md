---
title: Per-Model Settings
sidebar_label: Per-Model Settings
sidebar_position: 25
---

# Per-Model Settings

Every model the card holds settings for, with or without its flight controller connected, and
for each of them its own theme and theme settings: the ones it uses instead of the standard.

## Where to find it

*System* → *Settings* → *Dashboard* → *Settings* → *Per-Model Settings*, the first tile of that
grid. The tile is always there.

## The list

The page first reads the models on the card, one at a time, under a loading bar, and then lists
them: the connected model first, marked *(connected)*, then the models with settings of their
own, then the rest, each group by name. A model that connects while the list is open moves to the
top.

The list shows 25 models at a time. Where the card holds more, *Next >* shows the next 25 and
*< Back* the ones before, with the range shown beside them; the connected model is always on the
first page.

| Row | What it shows |
| --- | --- |
| *(the model's name)* | The craft name its flight controller reported when it was last connected. A model without one reads *Unnamed* and the first eight characters of its flight controller's id, for example *Unnamed (3a7f21c4)*; two models of the same name both get those eight characters. Where another model's id starts with the same eight, the whole id is shown. The button beside it says what the model uses and opens its page: *own theme:* and the theme, *own phase themes* where it chose a theme only for flying or after the flight, *theme missing* where a theme it chose for any phase is not installed, the number of theme settings that are *different*, *own settings off*, or *Standard*. |
| *Unreadable* | A model whose file on the card cannot be read, with the first eight characters of its id, or the whole id as above. It cannot be opened, with one exception: where the file itself is broken and the model is the connected one, its page starts from the standard values, and a *Save* writes the file anew. Where the card only did not give the file just then, nothing is written over it: open the page again, and take the card out and check it if the row stays. |

A model appears while its flight controller is connected, and stays in the list once it has a file on
the card. The file is written when the flight controller is connected with the tool opened on its own
or with the background script; with the tool opened from the dashboard alone, the model's first *Save*
writes it. A model whose settings are still in the file of an earlier release, or whose last save
was cut off, is listed with *Connect once to edit*: its next connection brings the file into its place,
and the model can be opened after that. The tool does this when it is opened on its own, and so does the
background script; with the tool opened from the dashboard alone, the model can be edited while it is
connected, and a *Save* there brings the file into its place as well. Looking at the list changes no file. With *Allow per-model settings* off on [*Theme*](theme.md), the list says so:
every model then uses the standard values, and its own settings can still be edited.

## A model's page

Under a coloured bar that names the model — *Per-model settings:* and its name, and *(connected)*
when it is the connected one. The page edits that model and no other, whether its flight
controller is connected or not, and connecting or unplugging a flight controller does not change
it.

| Setting | What it does |
| --- | --- |
| Own settings for this model | Turns the model's own theme and theme settings on. Off, the model shows the standard; what it stored is kept. |
| Theme | Only while *Own settings for this model* is on. The model's theme for the whole flight; *Disabled* keeps the standard theme. A stored theme that is not installed reads as its folder name and *(not installed)*, and stays stored until another theme is picked or *Reset all* clears it. Where RFSuite brings a theme under that folder name, that one stands for it ([User themes](../../../dashboard/user-themes.md)). For a theme written for a newer RFSuite a line under the selects says that some of it may not work. |
| Inflight Override, Postflight Override | Only while *Per-Phase Themes* is on, on *Theme*. A different theme for that phase; *Use theme above* is the model's theme where it has one, and otherwise the radio's theme for that phase. |
| *(one row per theme the model draws)* | Under *Edit for this model*. The flight phases the theme is drawn in and a button with the theme's name that opens its settings for this model, under the same coloured bar. A theme of the pilot's own whose settings cannot be edited for a model that is not connected reads *Only with this model connected* instead. |
| *(one row per setting)* | Under *Different from standard*. The theme, the setting and the model's value, followed by the standard value it replaces — *standard* and the radio's value, or *theme default* where the radio has none. |
| Reset | Removes this one value from the model. The model then uses the standard value, and follows it when the standard changes later. Saved at once. |
| Reset all | Removes all of the model's own dashboard settings — its theme settings and its theme — after asking. The model then uses the standard. Saved at once. |

The switch and the themes are saved with the header's *Save*. *Back* returns to the list, and asks
first where a change is not saved.

In the shipped theme editors, Save stores only the changed settings against the model
file read when the editor opened. A newer unrelated override is kept; a conflicting value
of the same setting asks for a fresh read before another save. An individual Reset similarly
checks the displayed value before removing that override.

Only the themes the model draws are listed under *Edit for this model*: its own theme for each
phase, or the standard theme where it has none. A setting of any other theme would be stored and
never shown.

*Different from standard* shows five settings at a time, with *< Back* and *Next >* to move between pages.

A setting from a theme's shared pages reads as those pages show it: the page and the tile's
caption, or *Key* and the key, then the chosen value by its name — for example
*Default / Statistics: MAX ESC TEMP = Max altitude* — rather than the name it is stored under.

Model and standard values retain up to two decimal places without trailing zeros (for example, 25.2 stays 25.2 and 18.0 appears as 18).

## Notes

- **A model's values go into its own file only.** A save stores them in that model's file on the
  card and nowhere else; saving a theme's settings for the connected model writes the radio's
  settings file as well, as on the standard pages. Editing a model while another one is connected does not reload the
  dashboard, which keeps showing the connected model; saving the connected model's page reloads
  it, as every save of the connected model does.
- **The list stays open when the link drops**; the model that was connected is then listed with the
  others, and moves back to the top when its flight controller connects again.
- **A model's page stays open when the link drops**, the connected model's too, and so do the theme
  settings opened from it: the changes do not need the link, and *Save* writes them to that
  model's file. A model that still has only the file of an earlier release, or whose last save was cut
  off, is the exception: without its flight controller it can be saved only once its file has been
  brought into its place (see above). The bar at the top keeps naming the model the page edits, also when another
  flight controller connects meanwhile. A theme of the pilot's own that can edit only the connected
  model says so while the link is gone; a change on it can be saved once that model is connected
  again. It is kept until then, unless such a theme makes its settings anew each time they are
  loaded.
- **After a flight**, with the battery unplugged, the dashboard keeps showing the flown model's
  post-flight screen. A change saved for that model here is not shown there until its flight
  controller connects again.
- **Only what differs is stored.** Saving a theme's page for a model stores the values that differ
  from the standard — the radio's value where it has one, the theme's default otherwise — and
  removes the ones that are equal. The list therefore shows what the model changes, and a later
  change of the standard reaches every value the model does not change.
- A card from an earlier version stored every value of a theme saved while a flight controller
  was connected, so its list can show rows whose value equals the standard. Saving that theme
  once from here, or resetting the rows, removes them.
- A reset is written to the model's file the moment it is pressed. Where that write fails, the
  page says *Not saved* with the reason, and leaves the setting in place, so the row stays and
  can be reset again. A write can also stop at its last step, with the new file complete on the card
  and only its name missing. The model's next connection finishes that step, and the new values then
  stand although the write was reported as failed. Until then such a model cannot be edited
  without its flight controller. The same holds for *Save*. A switch or theme changed on the page and not saved yet stays as it is
  after *Reset* and *Reset all*; *Reset all* removes the model's stored theme too.
- *Back* with changes not saved asks first. Where the radio cannot show that question, the page
  stays open and says so, and nothing is lost.
- *Own settings for this model* off is the way to stop using a model's own settings for a while:
  they stay stored. The model's file is never deleted from here — it also holds its battery,
  announcement and flight-log settings.
- A row whose theme is no longer installed is still listed, as *Theme not installed*, so it can be
  reset.

## Related

- [Theme](theme.md) — the standard theme and the switch that allows per-model settings.
- [Settings](settings.md) — the standard theme settings.

*Documented against RFSuite 0.1.7.*
