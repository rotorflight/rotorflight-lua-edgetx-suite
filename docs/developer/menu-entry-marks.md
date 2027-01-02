---
title: Marks on menu tiles
sidebar_label: Menu tile marks
---

# Marks on menu tiles

A tile on a menu page can carry a mark in its top-right corner. The menu draws the mark; the
page behind the entry decides when it applies, through a condition on its entry in
`app/manifest.lua`.

| Mark | Entry attribute | Drawn when |
| --- | --- | --- |
| Red badge with the armed glyph | `lockedWhileArmed = true` | the craft is armed (condition `modelArmed`); the tile is also disabled |
| Green disc with a check | `doneWhen = "<condition>"` | the named condition is true |

A tile that opens a menu is locked as well while armed where every tile that menu shows is locked, without
an attribute of its own: it would open onto a screen of locks. What the user level hides does not count, so
*Tools* is locked on *Beginner*, and open from *Intermediate* on, where *Diagnostics* > *Session Logs* shows.

The armed badge wins when both apply, so a locked tile always says why it cannot be pressed.

## `doneWhen`

`doneWhen` takes the same forms as `visibleWhen`: the name of a condition, or a function
`function(conditions, entry)` that returns `true` for done. The condition is published with
`menu.setCondition(name, value)`; setting a changed value rebuilds the menu cards, so the mark
appears on the next draw. The menu never decides what "done" means and reads nothing else:
a page that wants the mark keeps its own record and publishes the condition, for example when
a flight controller connects and when the page records a completion.

```lua
{ id = "step_01", title = "@i18n(...)@", menuId = "...", doneWhen = "exampleStep01Done" }
```

The check is drawn as two line strokes rather than a glyph, because the radio fonts carry no
check-mark character.

## `quickMenu`

This one draws nothing on the tile. It offers a page to the pilot as an entry of the dashboard's
[quick menu](../dashboard/quick-menu.md), on *Settings* → *Dashboard* → *Quick Settings*:

```lua
{ id = "pids", title = "@i18n(...)@", menuId = "flight_tuning_pids_page", quickMenu = true, lockedWhileArmed = true }
```

`true` stores the choice under the entry's `menuId`. A string is the id of the quick menu's own entry
that opens the page already, as *Flight Log* has. The area the pilot picks the page from is the entry of
the suite's top menu it is under, and what an entry above it asks for (`enabledWhen`, `visibleWhen`,
`minApiVersion`) holds for the page too. The generator below refuses a mark on a menu, on an entry that
stands in no menu, on a `menuId` that does not end in `_page`, on a way with two different conditions of
one kind, with an `enabledWhen` other than `fblConnected` or a `visibleWhen` that is a function, on a
title without a text in English or German, and on a second page of the same name in one area.

## `minLevel`

The lowest [user level](../pages/settings/general.md#user-levels) that shows the entry: 2 for *Intermediate*,
3 for *Advanced*, nothing for every level. It goes on the entry that opens a menu only where everything in
that menu needs it, and is not repeated below. Every menu keeps at least one entry without it, because a menu
can be opened from outside the menus on every level. So does a page the pilot has put in the quick menu. `bin/ui/verify_user_level.lua` holds the list of all
levels, and a new level goes there too.

## Related

- `app/menu_registry.lua` -- `isEntryLockedByArm`, `isEntryDone`, `makeCard`
- `ui/tiles.lua` -- `appendCornerBadge`, `appendDoneBadge`

A change to `app/manifest.lua` also owes `lua5.3 bin/dashboard/make_menu_list.lua`: the quick menu reads the lists it makes,
`widgets/dashboard/menu_list.lua` and `widgets/dashboard/menu_targets.lua`, and CI's `bin/dashboard/verify_menu_list.lua` goes red where it was forgotten.
