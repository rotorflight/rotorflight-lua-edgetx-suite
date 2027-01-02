---
title: Adding a dashboard theme
sidebar_label: Dashboard themes
sidebar_position: 60
---

# Adding a dashboard theme

A dashboard theme is a folder with a manifest and one module per flight phase. The manifest
says what the theme is called and which module belongs to which phase; each module declares a
grid and a list of boxes, and the engine turns that into the LVGL node list the widget hands
to the radio. A declarative theme draws nothing itself; a free-form one (below) builds its own
node list.

This page is the contract: the folder, the manifest keys, **what puts the widget into each
flight phase**, the shape a phase module returns, the box vocabulary, the rule for a value
given as a function, the per-theme settings page, **a theme that takes fullscreen**, and what a
theme can read of the battery prompt. What a pilot needs in order to copy and
edit a theme is [user themes](../dashboard/user-themes.md); this page is the source-level
version of the same thing, plus what a theme shipped in this repository additionally owes.

## Where a theme lives

| Kind | In this repository | On the card |
| --- | --- | --- |
| Shipped | `src/rfsuite/widgets/dashboard/themes/<folder>/` | `/SCRIPTS/RFSUITE/core/widgets/dashboard/themes/<folder>/` |
| User | not in this repository | `/SCRIPTS/RFSUITE/user/dashboard/<folder>/` |

Both are scanned the same way, shipped first, and a theme is addressed everywhere by the path
`<source>/<folder>` — `system/default`, `user/mytheme`. That string is what a preference
stores, what the theme selector resolves and what the per-theme settings are keyed on.

**An installed theme takes a shipped one's place.** Where the RFSuite updater has installed a theme of the themes repository
under the folder name of a shipped one, `RFSUITE/user/dashboard/urban/` for example, there is one theme and not two: the path
stays `system/urban`, and only its files come out of the user folder. So what a pilot has chosen, for the radio, for a model or
for a phase, and every setting of the theme stand as they are, also when the installed one is taken away again. The updater
leaves `installed.json` in the folder; that together with `init.lua` is the sign (`widgets/dashboard/theme_api.lua`,
`files`), and the suite does not read what is in it. A folder without that file is a pilot's own theme, `user/urban`, with
settings of its own, also where it is a copy of ours put on by hand. A choice stored as `user/urban` with no `init.lua` left in that
folder stands for `system/urban`; what is stored is not changed for it. The files are read from their source and run like those
of any theme in the user folder. In the theme's own files `suite.path` is `system/urban` and `suite.dir` the user folder.

An installed theme that does not load gives its place back to the shipped one until the radio is started again, with a line in
the log; one whose `init.lua` or phase file is stopped at the instruction limit in the first load or behind a change of theme is asked for
three times first, as any theme of the user folder is. Inside the dashboard the two are two themes: it goes by the path of the
files, `user/urban` while the installed one stands, and by `system/urban` for the settings alone. So giving the place back is a
change of theme like any other, and what was drawn before stands until the shipped one is there.

The scan (`app/pages/settings/dashboard/lib.lua`, `scanThemes`) takes every entry of the
folder that is not `.` or `..` and whose name does not end in a dotted extension, loads
`<folder>/init.lua`, and accepts the folder as a theme when that returns a table with a
string `name`. A folder with no readable `init.lua` is skipped silently — it is named, with the
reason, in the one line the scan writes to the log at *DEBUG*, and nowhere else.

`app/pages/settings/dashboard/theme_index.lua` is a checked-in list of the shipped themes and
is read **only when the scan found nothing at all**, which is the case on a radio whose
firmware offers neither `dir()` nor `system.listFiles`. A new shipped theme therefore needs a
row there as well, or it is invisible on exactly those radios.

## The manifest: `init.lua`

`init.lua` returns a flat table. It is loaded by the theme selector to list the theme, and by
the widget to find the module for the phase it is in.

| Key | Type | What it does |
| --- | --- | --- |
| `name` | string | The name in the theme selector. Required: a table without it is not a theme. |
| `preflight` | string | File name of the preflight module, relative to the theme folder. |
| `armed` | string | Optional. File name of the module for the armed-but-not-flying phase. Omit it and that phase draws the preflight module. |
| `inflight` | string | File name of the inflight module. |
| `postflight` | string | File name of the postflight module. |
| `offline` | string | Optional. File name of the module for the post-flight phase once the flight controller has stopped answering. Omit it and that phase draws the postflight module. |
| `configure` | string | File name of the per-theme settings module. Omit it and the theme has no settings page. |
| `pages` | table | Optional. Splits the theme's settings into pages, one tile each. See [Splitting the settings into pages](#splitting-the-settings-into-pages). |
| `standalone` | boolean | `true` keeps the theme off the *Dashboard* → *Settings* page even if it declares `configure`. |
| `fullscreen` | string | Optional. `"theme"` makes fullscreen show this theme at the fullscreen size instead of the quick menu. See [A theme that takes fullscreen](#a-theme-that-takes-fullscreen). Omit it and fullscreen is what it has always been. |
| `keys` | table | Optional fullscreen bindings for `pageDown`, `pageUp`, `mdl`, `sys`, `tele`, and `exit` (short RTN with the theme itself showing). Host shortcut actions (`widgets/dashboard/keys.lua`): `"none"`, `"openView:menu"`, `"openTool"`, `"openTool:tools_flight_log_page"`, `"exitFullscreen"`; theme views and [the views in detail](#the-views-in-detail) can use `"openView:<id>"` (see [actions](dashboard-views.md#what-follows-a-press)). A non-Theme choice on the global Keys page wins, including the PAGE/SYS/TELE defaults; on Theme, base-layer resolution is `ctx.keys[key]`, then `init.keys[key]`, then nothing. No shipped theme declares this table. |
| `contract` | number | Optional. The version of the [contract](#the-version-of-the-contract) the theme is written for. The pilot is told where it is higher than the suite's. What a view in the widget is handed goes by it, and so does what `state` holds where a value was not read, see [there](#facts-on-state-that-are-not-a-box-source). |
| `fullscreenExit` | string | Optional, read only by `bin/themes/validate.lua`. `"longRtn"` declares that the theme binds no control that leaves fullscreen and relies on a long press on RTN. |
| `look` | string | Optional. File name of the theme's look for [the views in detail](#the-views-in-detail). |
| `details` | string | Optional, for a free-form theme that has views in detail of its own: what their ids start with. See [the views in detail](#the-views-in-detail). |
| `inflightStays` | boolean | Optional. `true` promises that the one file named for `preflight` and `inflight` draws the same screen in both, so nothing is loaded when the flight begins. See [One screen for the ground and the flight](#one-screen-for-the-ground-and-the-flight). |
| `linkLost` | boolean | Optional, for a free-form theme. `true` promises that the inflight page shows a link lost in flight itself; it then stays in place of the widget's waiting screen. See [A link lost in flight](#a-link-lost-in-flight). |
| `views` | table | Optional, for a free-form theme. Views of the theme's own, and looks for the widget's: see [Views of a theme's own](#views-of-a-themes-own). |

Beside it, `icon.png` is the tile the theme selector draws. The path is built from the folder
name and is not checked before use, so a theme without one shows an empty tile rather than an
error.

Since version 2 a theme in `RFSUITE/user/dashboard/` can bring each picture of its tiles a second time for the dark colour
scheme, under the same name with `_dark` behind it: `icon_dark.png` beside `icon.png`, `icons/look_dark.png` beside
`icons/look.png`. Where there is none the first is drawn in both. The shipped themes have their pictures for each scheme from
the build.

```lua
local init = {
  name = "Default",
  preflight = "preflight.lua",
  inflight = "inflight.lua",
  postflight = "postflight.lua",
  configure = "configure.lua",
  standalone = false,
}

return init
```

## What a theme's files are handed: `suite`

The suite runs a theme's Lua files, `init.lua` aside, with one argument
(`widgets/dashboard/theme_api.lua`): the phase modules, the modules of its views, `configure.lua`,
and each file the theme loads through that argument. A file takes it in its first line; one that
does not is run as before.

```lua
local suite = ...
local Common = suite.load("common.lua")
```

| `suite.` | What it is |
| --- | --- |
| `contract` | The version of the contract this suite keeps. See [below](#the-version-of-the-contract). |
| `path` | The theme as the settings name it: `system/<folder>` or `user/<folder>`. |
| `dir` | The theme's folder on the card, ending in `/`. |
| `load(file)` | What `file`, a path inside the theme's folder, returned. It is run once, with the same `suite`, and kept: the phases, the views and a settings page opened from the dashboard then get the same value. Name a file the same way everywhere. A file that is missing or raises raises here too, and is not kept; one that returns nothing is run again at each call. |
| `logo(scheme)` | The path of the suite's logo that can be read on a `"light"` or on a `"dark"` ground; anything else gives the light one. `suite.logo(state.scheme)` is the one for the scheme the pilot has chosen. |
| `log(level, text, ...)` | Since version 2. A line in the suite's log under the theme's name; `...` is put into `text` as `string.format` does it, and only where the line is written. The levels are `"error"`, `"warn"`, `"info"`, `"debug"` and `"trace"`; another one is taken for `"debug"`. The log keeps the first three also while the pilot has it switched off, so a theme has nineteen lines of them, and a twentieth says that there are no more. It has them again once the suite has let go of the theme, not with a setting that is saved. `debug` and `trace` cost about sixty instructions a call where they are off: not in a function that is asked on every frame. |

So a theme names neither its own folder nor the suite's: a copy under another name loads its own
files. What `load` keeps goes when the dashboard changes to another theme and no dashboard on the
radio uses this one any more. The settings page may share it with the dashboard, so nothing that
belongs to one page or one widget should be kept in such a file. A theme that remembers something, the
highest value of a session for example, therefore keeps it by the `state` it was handed: two dashboards
have two, and one dashboard keeps its own through all phases.

### The version of the contract

What this page promises a theme through `suite` and the context of its settings module has a version
of its own, a whole number: `suite.contract`, today `2`. A theme says in `init.lua` which one it is
written for, `contract = 2`.

The number rises when a theme can rely on something more, or on something else, and not with a
release. A suite serves themes of every lower number as well, so a theme that finds a higher one than
its own has nothing to do. One that finds a lower one is on a suite too old for it. From version 2 on
the suite loads it all the same and tells the pilot that some of it may not work: beside the choice of
the theme, and on the dashboard once for each theme while the radio is on, for ten seconds and only
while the model is known to be disarmed. So where a theme can do without what is missing, it asks for
the number before it uses it, `suite.contract >= 2`.
Something that is to go is announced here a release before it does.

| Version | What a theme can rely on from it on |
| --- | --- |
| 1 | What this page says without naming a version. |
| 2 | `suite.log`; `state.writesHeld`, `state.inflight`, `state.rss1` and `state.rss2`; `ctx.fuelLevels`, `ctx.keyHeld` and own actions in `ctx.phasePages` in the settings module; [tile pictures](#the-manifest-initlua) for the dark scheme; [`ctx.page`](#a-theme-that-draws-the-pages-itself) for a view in the widget; `state.derived.model_image_size`; `units` and `tempColors` in a [look](#the-views-in-detail). |

An older suite, from before the contract, hands over nothing: `suite` is `nil` there. A phase module
that uses it without asking raises, and the widget draws the Default theme in its place.

## What puts the widget into each phase

The phase is not something a theme chooses or a pilot sets. It is computed once per background
pass from the flight controller's own telemetry, in `computeFlightMode`
(`src/rfsuite/widgets/dashboard/runtime.lua`), out of four readings: the arm flag, the governor
state, the throttle percentage, and — with the governor off — headspeed and current.

The arm flag is the spine. It comes from the `armflags` sensor, and the widget keeps the
previous pass's value beside it, so an arm and a disarm are edges rather than states.
The MSP runtime uses the shared arming reader and sensor mapping for its queue clear and save
refusal. An uncertain reading counts as disarmed only for a craft never read armed; a craft last
read armed stays armed until a current reading says disarmed or the reading stays uncertain
continuously for `FLIGHT_CONFIRM_SECONDS` (5 seconds) with the link up. A link loss resets that
timer, so reconnecting in flight leaves time for the arming flags to arrive.

A reading that says *disarmed* is not taken while the MSP runtime still reads the model as armed.
The runtime reads the same sensor at the top of the same pass, ahead of the custom-telemetry
drain, so a disagreement between two current readings means the sensor changed between the
two reads of one pass -- and a real disarm is taken by the first read after the runtime has seen
it too. A reading that says *armed* is always taken. Both `armed` and the raw `armFlags` a theme
can read follow this rule.

| Phase | Reached when |
| --- | --- |
| `preflight` | Not armed and no inflight phase has been reached in this armed session. This is also the phase the widget starts in, and the phase a model returns to after an arm that never spooled up. |
| `armed` | Armed, and none of the inflight conditions below has been met yet. The arm edge itself enters this phase and clears the inflight latch. |
| `inflight` | Armed, and — on a later pass than the arm edge — the governor is active, or the throttle is above its threshold, or the direct-drive condition is met. |
| `postflight` | Not armed, the inflight phase had been reached in the armed session that just ended, and the flight controller is still answering. |
| `offline` | As `postflight`, but the flight controller has stopped answering — the battery is unplugged, the model is out of range, or the radio's link to it is gone. The widget cannot tell those apart. |

**Two of the five are refinements, and a theme does not have to draw them.** `armed` refines the
ground screen and `offline` refines the post-flight one; a theme that declares no module for
them draws the module it declares for the phase they refine. A theme written against the three
original phases therefore keeps behaving exactly as it did, and the widget does not rebuild the
scene for a phase change that resolves to the module already on screen.

**Arming is not flight.** The pass on which the arm flag goes from false to true enters `armed`
and clears the inflight latch, so the model is up, the blades may be turning and the phase is
still not `inflight`. A model armed on the bench that never spools up therefore stays in `armed`
for the whole arming and returns to `preflight` on disarm — it produces no postflight screen,
because there was no flight.

The three inflight conditions, any one of which is enough:

| Condition | Reading | Trigger |
| --- | --- | --- |
| Governor active | `governor` state | between `4` and `8` inclusive |
| Throttle | `throttle_percent` | above `35` |
| Direct drive | `governor` state `0` or `100` (off/disabled) **and** any of headspeed `rpm` ≥ `500`, `current` ≥ `8` A, `throttle_percent` ≥ `8` | any one of the three |

Once any of them has been true, a latch is set and the phase stays `inflight` for the rest of
the armed session — a governor dropping out or the throttle coming back through the threshold
in autorotation does not send the screen back to `armed`. The latch is cleared on the next
arm edge, and on the edge of a new flight controller connection; the disarm hands it to the
postflight phase, which is what makes a landing produce a summary screen and a bench arm not produce
one.

**A flight that goes on over a lost link keeps the latch.** The flight controller is asked who it
is only once the model is disarmed, so after a loss in flight the reconnect edge comes with the
landing. Where the link came back with the model still armed and the flight controller's id had been
read before the loss (`MspRuntime.flightWentOn()`), that edge does not reset the session: the summary,
the theme and the battery pick stay those of the flight that has just ended. Without an id from before
the loss there is nothing to compare, and the landing starts the session afresh. The version is read
before the id; a load of the summary's module that falls due between the two waits for the id. An id of
another flight controller, or a read that ends without one, starts the session afresh then. A link that
goes while the id is still owed leaves the summary standing, as after any flight; whatever connects next
is a new session.

**The postflight module waits for the disarm's event tasks, up to three seconds.** The disarm
closes the flight record and, one call later, starts the `ondisarm` tasks
(`tasks/events/ondisarm/manifest.lua`: the flight log entry, the flight statistics, the dataflash
summary and the tune history, which only schedules its own reads for later). While that runner still has tasks, the widget keeps the
inflight screen and holds the reload of the postflight module, until three seconds after the hold
began, whether or not the tasks have finished by then. The tasks run in the widget's own calls,
one logic tick after another, and the phase change follows the telemetry read cadence, so
without the hold the theme load can fall into the same widget call as the flight log write and,
together with the read and the first postflight reads, run into the instruction limit. The hold does not use up the one
carry a reload gets off a telemetry-read pass, so a reload released on a read pass can still move
one logic tick further. In practice the hold ends after one to two seconds; at the three-second
limit, with that carry and the logic tick on top, it can last a little longer.
The flight log write itself does not share a widget call with the telemetry read either: when the
`ondisarm` flight log task makes its first call (`Events.passTaken()`), the read steps aside to the
next call (see `docs/developer/background-tasks.md`).

Three consequences worth knowing before writing a theme:

- **The post-flight screen outlives the link, and that is what `offline` names.** While the
  inflight latch is set and the flight controller is no longer answering, the widget stops
  reading telemetry rather than letting the values decay, so the summary a pilot walks back to
  the bench with keeps standing. A postflight or offline module can rely on the last flight's
  numbers still being there; it cannot rely on anything live. The split exists so that a theme
  can say which of the two it is showing — in `postflight` the model is still on the link and
  can be armed again, in `offline` nothing on the screen can change any more. The theme outlives
  the link too: a model's own theme stays on the post-flight screen once its preferences have gone
  with the link, until the next flight controller connects (see below).
- **A link lost in flight is not `offline`.** While the model counts as armed the phase stays
  `inflight`, and until the dashboard is ready again the widget draws its own waiting screen in place of the
  theme; the quick menu or in-flight tuning opened before stays, a view with readings closes. A theme that says `linkLost = true` keeps its
  page and shows the loss itself: see [A link lost in flight](#a-link-lost-in-flight).
- **A model that never publishes `armflags` never leaves preflight.** The arm reading is what
  every phase decision is built on, and the widget deliberately distinguishes *read as disarmed*
  from *never read at all*.

### A link lost in flight

By default the widget's waiting screen takes the place of the theme when the link goes in flight, and
the theme's page comes back once the dashboard is ready again: usually one and a half to five seconds
behind the link. A free-form theme can keep its page instead. It says so in `init.lua`:

```lua
return {
  name = "Mine",
  inflight = "inflight.lua",
  linkLost = true,
}
```

That is a promise: **the inflight page shows that the link is lost, so that no old figure looks like a
current one.** The page stays as it was built, and its functions are asked on, so the theme reads the loss
in them. The first two are there only for a theme that says `linkLost = true`:

| Field | What it holds |
| --- | --- |
| `state.linkLostSeconds` | `nil` while nothing is lost. From the loss on the whole seconds without a link, a number from 0. It counts while the link is gone, stands still from its return until the dashboard is ready again, and is then `nil`. If the link goes again before that, it counts on. |
| `state.fuelBeforeLoss` | The level `state.fuel` had when the link went, `nil` where none had been read, and `nil` again together with `state.linkLostSeconds`. Read this one while the link is lost: `state.fuel` itself can be 0 then, and is read again before the dashboard is ready. |
| `state.flightSeconds` | Runs on: the flight does. |

```lua
local function lost(state) return state.linkLostSeconds ~= nil end

-- in build(zone, state, ctx)
{ type = "label", x = 10, y = 10, text = function()
  if not lost(state) then return "" end
  return string.format("LINK LOST %d:%02d", state.linkLostSeconds // 60, state.linkLostSeconds % 60)
end },
{ type = "label", x = 10, y = 40,
  text = function()
    local fuel = nil
    if lost(state) then fuel = state.fuelBeforeLoss elseif state.fuelTelemetrySeen then fuel = state.fuel end
    return fuel and string.format("%d%%", math.floor(fuel)) or "--"
  end,
  color = function() return lost(state) and GREY or WHITE end },
```

- **Show it as long as `state.linkLostSeconds` is not `nil`,** at 0 as well, and also where it stands still: the link is
  back then, but the figures are not all read again yet.
- **Voltage, current, headspeed, the temperatures and the capacity used are the last ones** and stand still without a
  link, and so does `state.derived`, unless the theme is loaded anew meanwhile. `state.packNotFull` is `nil`.
- **The page is not built again for the loss.** What is worked out in `build` stays as it was, so the sign of the loss has
  to be in a function. A theme that wants another layout besides lets its `renderKey` change with
  `state.linkLostSeconds ~= nil`, not with the number, which would have the page built every second.
- **It lasts until something connects again, without a time limit.** Nothing tells the radio that the model
  has landed and was switched off meanwhile, so the page goes on counting there.
- **It ends with the flight.** Once the model is read as disarmed, or the flight controller turns out to be
  another one or one the suite does not talk to, the page is taken off the screen
  with the widget's next call, both fields are `nil` from then on, and the waiting screen or the page of the next phase follows.
- **The waiting screen comes all the same** where the model was armed but not in flight yet, where no theme
  was loaded when the link went, where the module has no `build`, and where the Default theme stands in for one that did
  not load.
- **At full screen the page is there where the theme draws that itself** (`fullscreen = "theme"`); under any other the
  waiting screen stands there. Presses and keys go on working. The model counts as armed, so the tool and in-flight tuning
  do not open, and what is not offered while armed is refused.
- **Views with readings close.** Only the inflight page has promised to show the loss. So the theme's own views, in the zone
  too, and the widget's [pages in detail](#the-views-in-detail) close as the link goes and do not open before the dashboard
  is ready again; one whose `openWhen` still holds opens by itself then,
  over a view that is open. The quick menu opens as ever.

The announcements do not depend on any of this. `bin/themes/validate.lua` refuses a theme that says
`linkLost = true` and whose page looks the same with `state.linkLostSeconds` as without it, or shows it only once it is
built anew. The page has to show the loss without the optional facts as well: a sign that needs `state.txBattery`, a picture
of the model's own or an ESC status is missing on a radio without them. `state.txBattery` itself goes to `nil` once the
waiting screen has taken the place of a view that alone names it.

### What a phase change costs

A phase change that changes the module is a full theme reload, not a redraw. The widget resolves
the theme path for the new phase, loads that phase's module, rebuilds the box list and tears the
standing LVGL tree down; the scene is then built in chunks of eight boxes, one chunk per pass,
and swapped in at the end. So the modules of one theme are independent screens that share
nothing at runtime except what they both read off the state table.

An `armed` module of its own is loaded in the dearest pass of a flight: the one that also starts the tasks of the
arming, with a telemetry read in it where the widget's calls come half a second or more apart. A theme that only
wants another picture while the model is armed saves that load by declaring no `armed` module and letting its
`preflight` module look at `state.armed`, in `renderKey` and in `build`; its `sources` then name the readings of
both pictures.

A reload that moves to another theme is spread over two logic ticks of the widget's background
work: the module is loaded on the first — with the shared modules of the new theme — and the
readings its boxes and `sources` name are collected, with the first snapshot of them, on the next;
where that tick reads the telemetry while ticks come closer together than the read interval, or
reads as the first tick after a scene build (never two ticks in a row), on a later tick, and where every
tick would read (ticks half a second or more apart) the read steps aside for it once, on the ground;
armed, it runs beside the read rather than wait without end. No
scene is queued in between. A phase change within one theme loads in one tick, too. A reload that
falls due in the tick that reads the telemetry, or, not carried before, in one that took in an MSP
answer, is carried to the next tick; it is carried at most twice. The answer with the flight controller's
id, which brings the model's preferences and a theme of its own in, carries it once more and lets the read
behind it do so again, so four times is the most. On the ground a reload carried off a read has the next read
step aside for it, unless that read was put off in the tick before already; then, and armed, the two can
still share a call where ticks come further apart than the telemetry read.
Together these keep the largest pieces of a theme switch in widget calls of their own wherever
ticks come closer together than the telemetry read.

A load that the radio stops at its instruction limit is not taken for done. Stopped in its first
tick, the whole load runs again after the widget's pause, three runs in all; if the third is stopped
too, the theme before stays on the screen until the next change. Where no theme stands yet, the load is
asked for until one does. Stopped while the readings are collected, that half runs again, and after the
third time the scene is built without them. A user theme's `init.lua` or phase module that is stopped in its first load, or in
the load after a change of theme, is asked for again on the widget's next ticks, three times in a row at most and without a
pause; after that the Default theme stands in its place until the next load, or the shipped theme where an installed one has
taken its place (see [above](#where-a-theme-lives)). It does so at once for a file that is stopped
in a change of phase and for one with a fault: a fault in a theme is not tried again. A `boxes` or `sources` function of a user theme that is stopped leaves its
readings out until then. `bin/dashboard/verify_theme_load_stopped.lua` stops
both halves at many points.

The radio stops `create()` at the same instruction limit as every other call and does not repeat it. So no theme is loaded
there, neither a shipped one nor a user theme: the widget asks for it on its first logic ticks, in the two halves of a change
of theme, behind the waiting screen. `bin/dashboard/verify_create_budget.lua` holds both `create()` and the first refreshes for
the shipped themes and for a user theme.

A phase change that resolves to the *same* module does not reload anything, and does not rebuild
the scene either. What counts is the phase a module is declared for, not its file: a theme that names one
file for `preflight` and for `inflight` has it loaded again, and the scene rebuilt, when the flight begins,
unless it says [`inflightStays`](#one-screen-for-the-ground-and-the-flight).
That is what keeps the two optional phases free for a theme that does not
declare them: entering `armed` on a theme without an `armed` module leaves the preflight scene
standing rather than rebuilding it into itself.

#### One screen for the ground and the flight

A theme that draws the same screen on the ground and in flight names one file for both and may say so in its `init.lua`:

```lua
return {
  name = "Mine",
  preflight = "flight.lua",
  inflight = "flight.lua",
  inflightStays = true,
  postflight = "postflight.lua",
}
```

The module and the scene then stay as they stand when the flight begins, which saves the load in one of the dearest calls of a flight. An open
view in detail is built again only where its own key changes, as at any other time.
It is a promise, and the theme keeps it itself:

- **What changes in flight is in a function.** What `build` or the file worked out stays as it was on the ground.
- **`sources` names the readings of both.** It is not asked again when the flight begins. A theme of boxes offers no page for the
  tiles of the flight: its tiles are the ones of the ground.
- **`state.themePhase` stays `preflight`** in flight; `state.flightMode` says `inflight`.

`state.alerts` is taken anew at that moment all the same, so read it from `state` each time. The word counts only where both keys name the
same file.

**The start of the flight still loads, as it does without the word, where anything of the theme failed on the ground:** a file, a view, a
look or a helper that did not load, a build or a list of readings that raised, a switch that was not found, or the Default theme standing in.
It is another try for all of them, but not for a view in the widget that was given up: that one is asked for again once another theme
was chosen in between. It also loads where an `armed` module of its own stands. A theme that looks at the state for which
screen to draw does without the word. A suite that does not know it loads as ever. Deck, Grid and Urban say it.

Two state fields carry this, and they are not the same question:

| Field | What it says |
| --- | --- |
| `state.flightMode` | The phase the widget is in — one of the five above. This is what a theme reads to know what the model is doing. |
| `state.themePhase` | The phase whose module is on screen, after the fallback. The engine's render key is built from this one, which is why a fallback phase costs no rebuild. |

So a declarative theme whose box *values* depend on the phase — one that draws the same boxes in
`preflight` and `armed` but wants a different text in each — has to say so, by giving its module
a `renderKey(zone, state)` function that includes `state.flightMode`. Without that, the scene it
built for the previous phase keeps standing, which is exactly the saving described above.

The pass that loads a new module writes both fields before the render key is computed, so the
scene the dashboard queues for a phase change is keyed on the new module, and a theme's own
`renderKey(zone, state)` sees the new phase the first time it is called after the change.

The path is resolved per phase as well (`resolveThemePathForState`), which is what the
*Per-Phase Themes* switch under *System* → *Settings* → *Dashboard* → *Theme* acts on. There
are three theme slots, not five: `armed` resolves through the preflight slot and `offline`
through the postflight one, because each is a refinement of that screen rather than a screen
beside it. With the switch off, one theme covers every phase and the phase keys keep their
values for whoever turns it back on. With it on, the first of these that names a theme wins: the
model's phase override, then the model's own theme — both only while per-model settings are allowed
on the radio and on for that model (`DashboardLib.modelOverridesActive`) — then the global phase override, then the global theme, then `system/default`. A
model theme is a context of its own, so an unset phase override falls back to the model's theme
rather than jumping to the global one. The model's preferences leave with the link, so the widget
keeps the path its model's own theme resolved for the post-flight slot, and the `postflight` and
`offline` screens use it while no model preferences are present; only the path is kept, the
model's theme settings are not, and the next connect edge drops it. Preferences without a
`dashboard` table count as none: the Setup > Power pages create such a table in the session when
there is none, so opening one in the tool after the unplug neither clears the kept path nor
replaces it.

### How long a theme stays loaded

A module a theme loads through `rfsuite.require` is kept in the suite's module cache, and a
shipped theme also caches its shared modules in a global of its own,
`__rfsuiteTheme<Folder><File>Module` (`urban/layout.lua` as `__rfsuiteThemeUrbanLayoutModule`,
`@aerc/common.lua` as `__rfsuiteThemeAercCommonModule`: a leading `@` dropped, the folder cut at
its first `-`). When a widget moves to a theme in another folder, every theme folder that no
dashboard widget in the Lua state uses — on screen, or chosen for any of the three slots above — is
released: its module cache entries, and each global named after one of them that still holds that
module. The next time that theme is shown it is read from the card again, as on its
first load. `default` is never released: the box objects of every declarative theme draw with its
`common.lua`, and its phase modules are the fallback when another theme does not load.

So keep nothing at module level that has to outlive the theme being left: a cache derived from the
inputs of a build is fine, because it is rebuilt on the first build after a reload; a reading
that has to persist across a theme switch belongs on the host's `state`. A phase change within one
theme, and a settings save that keeps the theme, release nothing. A tree on screen, an open view
and the settings page each keep the module they already hold; only the shared roots are dropped. A
global named any other way is not released, and stays loaded for the life of the Lua state as
before. "In use" goes by folder: a theme that loads modules from another folder (`@aerc-n` draws with
`@aerc/common.lua`, a user copy of Urban with the shipped Urban's modules) does not keep that folder
in use, so those modules are read from the card again on its next load after a release.

On a reconnect the widget resolves no theme while the link is up and the board's UID read has no
outcome yet, and a preferences reload that falls due in that window waits for it too: the model's
preferences are loaded by that UID, and a theme resolved without them would be the radio's, release
the model's theme and read it from the card again seconds later. The read has an outcome once it is
answered or has given up after its retries; without a UID the radio's theme is resolved then.
The connection screen's soft timeout does not end the wait. A read that cannot go out does not
settle: arming takes a read still on the queue off it and MSP sends nothing while armed, so a model
armed before its UID was read keeps the connection screen until the disarm, when the read is sent
again and settles. A dashboard built during the wait waits as well: EdgeTX builds every widget again when it loads the
screens' layout again (a model selected, the screens edited), and the link and the MSP runtime carry
on through that, so the new widget starts without a theme and takes it through the same wait.
Losing the link releases nothing either: the per-model file drops out of the widget's check of the
preferences files when the board's id goes with the link, and that is not taken as a change. The
model's preferences stay in hand until the next board connects -- a board whose API version is
refused does not, so they also stay behind its refusal screen -- so its theme stays loaded across a
disconnect on the ground as it does after a flight, and a reload for a radio setting saved while the
link is down reads the radio's file alone. A change found while its reload waits (armed, offline
after a flight, off screen, or for the UID) is not looked for again until the reload has run; the
reload then checks the files once and reads only the one that moved since the last reload, as an
undeferred reload does; both where both moved, the check cannot tell which, or a change was
signalled only by the reload request, which names no file -- when it was found, or while it waited.
The first connect after the radio is switched on reloads nothing either: the widget's first look
was taken with no board identified, so the model's file joins the check only once the UID is read,
and that read has already loaded the model's preferences from it, so with the radio's file and the
reload request unmoved the new stamp is taken as it stands, as a reconnect does. Where the reload
request moved in the same look both files are read; where the session holds no preferences for
that file, the model's file alone.
A battery picked on the dashboard is saved to the model's preferences and moves the reload request
like any save, so that the tool and the other widgets read it. The dashboard that saved it already
holds what it wrote: it looks at the files just before and just after its own save, and where they
stood before it as it last saw them, it takes them as they stand after it, without a reload or a
theme resolve. A save made elsewhere since its last look (once a second) that the look can see -- the
reload request, or a preference file's size or time, moved -- leaves nothing taken, and the pick is
reloaded with it; one made after the pick is found at the next look, as any save is. Where it cannot
take its save as its own (a reload already waiting, a preference file it cannot stat), the pick is
reloaded. Without `fstat` the dashboard sees no save at all, its own or another's, so no save is reloaded for.

A theme that takes [`suite`](#what-a-themes-files-are-handed-suite) loads its shared modules with
`suite.load` everywhere; what follows is for one that does not. Load a shared module through
`rfsuite.require` wherever the theme loads it, `configure.lua`
included. A module loaded with `loadScript` alone has no cache entry, so its global cannot be
released with the rest, and the next load of the theme would pair it with fresh copies of the
modules it requires. A module loaded this way returns its table: one that returns nothing gets
no cache entry either, `rfsuite.require` hands out `nil` for it as for a file that did not load,
and every load runs it again ([the module loader](../reference/module-loader.md)).

### The full screen views Deck, Grid and Urban share

The battery, link, status and telemetry views, the themes' own menu and the view kit are the same in
Deck, Grid and Urban, so each stands once, in `widgets/dashboard/theme_views/`. The file of the same
name in the theme's folder loads it and hands it the theme's name; `init.lua` names those files for the
five views as before. Each view then draws through the kit of that theme, which brings its
`common.lua`; the link and telemetry views also read its `layout.lua`. A change to one of these views changes
it in all three themes. `bin/dashboard/verify_shared_theme_views.lua` holds the three folders to it.

What the views draw with stands there once as well, and the three themes start from it:

| File | What it holds | Loaded by |
| --- | --- | --- |
| `theme_views/helpers.lua` | the words of the four views and the kit, the text metrics, the nodes, the readers and formats of the values, the colours a reading takes | each theme's `common.lua`, which adds the palettes, the battery's steps, the arm colours in force without a choice, and what only that theme draws |
| `theme_views/readings.lua` | the list of readings a card, a slot, a row or a telemetry tile can show, and the telemetry view's tiles | each theme's `layout.lua`; Grid adds seven readings of its own |

`theme_views/detail.lua` makes the same four views for every other theme ([the views in detail](#the-views-in-detail)).
Deck, Grid and Urban answer those names with their own views, by `details` in their `init.lua`.

A new reading is one entry in `readings.lua`: the settings pages and the screens of all three themes offer it. Its `id`
has to be free in all three: Deck's cards have kinds with ids of their own (`L.KINDS`), and Grid its seven readings.

- The shared file is loaded with `loadScript` and gets no entry of its own in the module cache, so the
  release described above has nothing more to drop: a theme's kit stands under the theme's own path and
  global, as before. Each load runs the file anew, so no two themes share its state, and with two or
  three of these themes loaded at once each holds its own copy in memory, as before.
- `flight.lua` and `postflight.lua` stay in each theme's folder although they are alike as well. They
  load in the widget call that brings a screen of the theme up (at connect, when the model goes into
  flight, after a landing, and when it is armed again from the statistics), one of the calls closest to
  the instruction limit, and a second file would add to it. `helpers.lua` and `readings.lua` load wherever
  `common.lua` and `layout.lua` do, once with each of them, and stay with those two.
- A copy of one of these themes in the user folder holds the loaders, so its views are the suite's and
  change with it. To give the copy a view of its own, put the file from `theme_views/` in the loader's
  place and write the shipped theme's name for the `...` in its first line of code, as
  `local theme = "urban"`. This holds for the five views; the kit is always the shipped theme's. A copy
  that carries its own view code from before keeps it.

## What a phase module returns

A phase module returns a table, and there are two kinds of theme. The widget decides which by
what the table carries.

**Declarative** — `layout` and `boxes`. This is what all shipped themes are. The engine
(`widgets/dashboard/engine.lua`) computes the grid, renders each box into plain Lua tables and
hands the result to LVGL, and because it renders box by box it can spread a build over several
passes.

**Free-form** — a `build(zone, state)` function returning an LVGL node list. The widget calls
it and builds the result in one step. For a theme that takes fullscreen, the fullscreen build
passes a third argument, `ctx`; the zone build never does. Nothing chunks it, so the whole scene is constructed
inside a single instruction budget; a free-form theme of any size is the surest way to a CPU
limit fault on a slower radio. The widget takes in no answer of the flight controller in that
pass: one that has arrived by then waits for the queue's next turn, as a rule with the next logic tick.

A module that carries neither is not a theme: the loader falls through to
`system/default/<phase>.lua`, and to `system/default/preflight.lua` if even that is missing.
The same fallback catches a module that fails to compile. A theme whose `init.lua` names no
module for the phase is looked for under `widget.lua` in the theme folder first — which is how
a single-screen theme covers every phase with one file. The two optional phases resolve before
any of this: `armed` looks for the theme's `armed` module and then for its `preflight` one,
`offline` for its `offline` module and then for its `postflight` one, so what reaches the
loader is always one of the three phases every theme declares.

A module that loads but raises while the widget builds its scene — a free-form `build` that
throws is the plain case — has nothing to fall back to. Two more cases count as a raise: a
free-form `build` that returns anything but a node list (a missing `return` is enough), and a
build the radio stops at its instruction limit. The widget tries that build three
times in a row, then stops trying and shows *Dashboard error* in its place; the error is in
the log, and the first of the three goes to the card as a fault when *Log to card* is on (a
stop at the instruction limit goes to the card every time, as the widget's own `widget.refresh`
fault, and the widget waits 1.2 s before the next try). A stop that falls outside a build while
the standby screen stands leaves it standing, unless the pass had already changed what it shows;
a theme's screen is built again after any stop, as is a build that was under way or queued. A
build that is stopped at the limit only sometimes is drawn again as soon as one try completes,
which starts the count over; one that is stopped three times in a row stays *Dashboard error*. A
theme reload starts over: choosing a theme, any change to the preferences (a battery picked on the
dashboard itself, taken as its own, is not one, see above), the flight
controller reconnecting, or a flight phase that brings up another of the theme's modules. Until
then the error stays on screen, even if the cause has gone away by itself: a build that raises
for as little as three tries in a row in flight can leave *Dashboard error* up for the rest of
the flight. If *Dashboard error* cannot be drawn either, the widget falls back to the same title
as a single label, drawn without the splash builder, and stops only if that raises three times
too. The theme at full screen ([`fullscreen = "theme"`](#a-theme-that-takes-fullscreen)), the fullscreen
menu and the in-flight tuning surface are given up the same way, each on its own count, and at
full screen *Dashboard error* carries the tool control, as the connect splash does there. The
views a theme registers are not counted for a raise: one whose `build` raises is given up on its first
raise, as [Views of a theme's own](#views-of-a-themes-own) describes. A view whose `build` the
radio stops at its instruction limit is counted like the other surfaces, on a count of its own.

### `layout`

| Key | Default | What it does |
| --- | --- | --- |
| `cols` | `1` | Grid columns. |
| `rows` | `1` | Grid rows. |
| `padding` | `0` | Pixels between tracks. |
| `bgcolor` | black | The full-zone rectangle drawn under every box. `false` draws none, and the radio's own theme background shows through the gaps. |

The grid divides the zone evenly and gives the remainder pixels to the right and bottom edges,
so early tracks keep their size when the zone changes. `padding` is spacing only — nothing
draws in it, which is why the background rectangle exists.

`header_layout` and `header_boxes` declare a second grid across the top sixteen per cent of the
zone, at least 24 px, drawn after the main grid and therefore above it. No shipped theme uses
them.

### `boxes`

`boxes` is either a list or a function `(box, state)` returning one. A function is called once
per build, which is where a theme resolves anything that depends on the zone size or on its own
configuration.

Every box takes its place from four fields — `col`, `row`, `colspan`, `rowspan`, all
1-based and clamped to the grid — and its content from `type` and `subtype`:

| `type` | `subtype` | Shows |
| --- | --- | --- |
| `text` | `telemetry` (default) | A telemetry value, formatted. |
| `text` | `governor` | The governor state as a label — or, in the two modes that have no state, the mode. See below. |
| `text` | `blackbox` | Blackbox state, the same wording in every theme: `objects/text.lua` hands every text box `themes/default/common.lua`, whose `blackboxLabel(state)` gives REC while armed, the used and total size while the flight controller reports a dataflash, LOGGED after an armed flight, and READY otherwise -- also on a board without a dataflash. |
| `text` | `stats` | One flight statistic, chosen with `stattype`. |
| `text` | `text` | Nothing — a decorative container. |
| `gauge` | `arc`, `bar` | The value between `min` and `max`; `arc` is the default. |
| `time` | `flight`, `count`, `total` | The flight clock (minutes:seconds, hours:minutes from an hour on), the flight count, the lifetime total (always hours:minutes followed by `h`, as `12:34 h`; one font size smaller when the total shown at the build does not fit the box). |
| `image` | `image`, `model` | A file from the card, or the model picture. |
| `dial` | — | Container only: no subrenderer ships for this type. |

An unknown `type` draws a container with `--` in it, which is the shape a typo takes on the
radio.

### `text` / `stats`, and which voltage values outlive the pack

A post-flight page is read after the landing, often with the pack already unplugged. For the
recorded extremes and for the pack voltage, what a `stats` box shows then depends on its
`stattype`:

| `stattype` | `source` | Shows | After the pack comes off |
| --- | --- | --- | --- |
| `max`, `min` | a recorded source, see [Flight statistics](../reference/flight-statistics.md) | The flight's extreme. | kept |
| `last` | `voltage` | The landing voltage, taken at the disarm. | kept until the next arming |
| `lastcell` | `voltage` | The landing voltage per cell, divided by the cell count taken with it at the disarm. | kept until the next arming |
| `cell` | `voltage` | The live voltage per cell, divided by the live cell count, or by an estimate from the theme's voltage range while no count is known. | follows the pack |

A `telemetry` box is live as well. A flight controller that stays powered without its main pack
reports the pack at zero volts, so a live voltage box reads `--.-V` once the pack is unplugged and
shows the next pack as soon as one is plugged in. Use `last` or `lastcell` for a voltage on a
post-flight page. `lastcell` does not use the live count for the same reason: the next pack can
have a different number of cells.

The `stats` source `min_voltage_cell` (no `stattype`) shows the flight's minimum pack voltage per
cell. After a landing it divides by the same count `lastcell` uses, the one taken at the disarm;
during a flight, and where the pack read 0 V at the disarm, it divides by the live count.

### `text` / `governor`, and the two modes that have no state

The box reads the governor STATE sensor and shows its name, in the language of the installed
package. The flight controller runs a
governor state machine in modes DIRECT, ELECTRIC and NITRO only; in OFF and LIMIT it never
enters one, and the state sensor stays at its initial value — throttle off — from power-up to
the end of the flight. Read literally, the box would report a hovering helicopter as having its
throttle off, and there would be nothing on screen to say why.

So in those two modes the box shows the mode instead, `Gov. Off` and `Gov. Limit`, under the
names the mode is set by. It reads `state.governorMode`, which the widget carries over from the
`gov_mode` the connect chain reads once over MSP; until that has answered the field is `nil` and
the box behaves as it always did. The earlier branches are unchanged and still come first: an
arming-disabled reason, and the disarmed label while the model is not armed. Until the arm state was read
(`state.armedTaken`) the box shows `--`, unless a reason was read.

A box's `thresholds` are matched against the internal name of what the box shows first, and
against the text it shows second: `UNKNOWN` until the arm state or a reason against arming was read (and while armed in a mode with states, until the governor's was), `DISARMED` while the model is not armed, the state's name
(`OFF`, `IDLE`, `SPOOLUP`, `RECOVERY`, `ACTIVE`, `THROFF`, `LOSTHS`, `AUTOROT`, `BAILOUT`,
`DISABLED`, `UNKNOWN`), or the mode's. The name is the same in every language and whether or not
the text was translated, so a theme, shipped or not, writes its thresholds on these names rather
than as `@i18n(...)@` markers: a marker becomes the build's word, which the text matches only
where it is translated in that build. The one exception is the list of reasons arming is
blocked: while the box shows it, that text is tried first and the internal name second
(`DISARMED`, also before the arm state was read), so a threshold on a reason's words wins over one on
the state.

What no threshold names takes one of the box's own colours: `warningcolor` while the model reads as
not armed, and also in the state `RECOVERY`; `activecolor` in the states 4 to 8, which are `ACTIVE`,
`THROFF`, `LOSTHS`, `AUTOROT` and `BAILOUT`; the text colour otherwise, the dash of an unread arm state included, and in place of a colour
that is the same as the box's `bgcolor`, or white where the box names none and stands on the white
tile. A box that sets `lostsignalcolor` takes that instead of `activecolor` in the state `LOSTHS`, the
lost headspeed signal, as in @KSE4, @KSE5, @Kevd and @AERC.
In the two modes above that keep no state the key has no effect. A theme that only wants this state to
stand out uses the key: a `thresholds` list is searched whenever the state, the mode, the arming or
a blocking reason changes, the key is read in this one state.

Two things follow for a theme. A box with a `thresholds` list matching governor state names will
not match in these modes: the name is the mode's (`MODE_OFF`, `MODE_LIMIT`), not the state
sensor's `OFF`. Such a box falls back to its plain text colour. A theme that wants to colour the
two modes adds a threshold on the names `MODE_OFF` and `MODE_LIMIT`, the way it names the states.
And the mode is configuration, not a reading: it changes only when the flight controller is
reconfigured, so it costs one comparison per value change and nothing per frame.

The words are as long as the language makes them, so the box makes room instead of the word: a
text wider than the label is drawn in the largest font, the box's own or a smaller one, in which
it fits, on two or more lines where the height allows it. It breaks after a blank, a comma or a
hyphen, never inside a word, and stays clear of the caption. Only a text that fits in no font, such
as several reasons at once in a small box, is left to the label to wrap in the smallest one and can
run into the caption. A text that fits as it is keeps the theme's font and place. This is worked out
when the text changes, not per frame, and only where the box's font is one of the sizes from
`XXLSIZE` to `TINSIZE`; `BOLD` and a `font` given as a function are used as they stand. So a theme sets
the font the short states should have and no `max_chars_lowres`, which would cut the word.
`bin/dashboard/verify_governor_texts.lua` checks every state and reason in every shipped theme
with this box on the three screen sizes.

The value a box reads is `source`, and the names are resolved in
`widgets/dashboard/objects/common.lua`, `mapTelemetrySource`: a fixed set that comes straight
off the widget state — `voltage`, `bec_voltage`, `current`, `watts`, `rpm`, `fuel`,
`smartfuel`, `smartconsumption`, `altitude`, `governor`, `esc_temp`, `mcu_temp`,
`throttle_percent`, `link`, `pid_profile`, `rate_profile`, `battery_profile`, `model_name`,
`link_packet_rate`, `link_floor`, `link_diversity`, `esc_load`,
`esc_status`, `esc_status_level`, `esc_status_live`, `esc_status_live_level` — and, for anything
else, the sensor of that name from `lib/sensors.lua`. `governor` has no value until the governor's state was read, so a
box shows `--` then and no threshold matches; `state.governor` itself is 0 until then. Nor have `fuel` and
`smartfuel`, the battery level, a value before a level was read, while `state.fuel` itself starts at 0. Under a theme for
version 1 of the contract such a box shows `state.fuel` as it stands.

`model_name` is resolved by the snapshot itself (`widgets/dashboard/derived.lua`, `Derived.build`):
one `model.getInfo()` per build serves the name, `edgetx_model_name` and `edgetx_model_bitmap`, and
the name is the craft name, then the EdgeTX model name, then `--`. `mapTelemetrySource` keeps the
same order for a caller outside the snapshot; a change to one belongs in both.

### `link_packet_rate`, `link_floor`, `link_diversity`

Not sensors. The three are read out of the CRSF link-statistics frame the *transmitter module*
sends the radio — the frame the radio creates `1RSS`, `2RSS`, `RSNR`, `ANT`, `RFMD`, `TPWR`,
`TRSS`, `TQly` and `TSNR` from — and they say what the link is doing rather than what the
helicopter is doing.

**`link_packet_rate` rather than `link_rate`, and the name is deliberate.** *Link rate* is
already taken in this repository for something else: `session.crsfTelemetryConfig.linkRate` is
the flight controller's own telemetry link rate in hertz, read over MSP `telemetry_config` and
set from *Tools* → *Diagnostics* → *ELRS Link*. The air rate is what that same page calls
`packetRate`, reading it off the module's parameter list rather than off the link-statistics
frame, so this source takes the page's word for the same quantity.

| source | type | what it is | nil when |
| --- | --- | --- | --- |
| `link_packet_rate` | string | the air rate the link is running, spelled as ExpressLRS spells it: `50Hz`, `150Hz`, `100Hz Full`, `D250`, `F1000`, `K1000` | the link is down; no `RFMD` reading; the transmitter module has not yet said which ExpressLRS it runs, or is not ExpressLRS 3.x or 4.x; a byte that release leaves unused |
| `link_floor` | number | the receiver sensitivity that rate is specified down to, in dBm and negative (`-108`) | the rate is unknown; a rate ExpressLRS declares and ships no radio configuration for; on 3.x, a rate whose figure depends on the band (see below) |
| `link_diversity` | number | `1` once the readings have proved a second antenna, `0` while they have not | the receiver has reported neither `2RSS` nor `ANT`, so there is nothing to say yet |

**`link_packet_rate` and `link_floor` need to know which ExpressLRS the transmitter module runs,
and the frame does not say.** `RFMD` carries an enumeration value whose meaning belongs to
whichever module filled it, and ExpressLRS renumbered that enumeration between 3.x and 4.x: the
same byte is a different rate on each, and the common rates are exactly where the two overlap
(byte 10 is `D250` on 3.x and `D50Hz` on 4.x). So the widget asks the module. Once the link is
up and `RFMD` has a reading — and only for a theme that declares one of these two sources, or while
one of the audio's RSSI and Downlink alerts is on — it sends the transmitter module one CRSF device
ping (`LinkRates.resolveGeneration`, which the theme and the audio run on the same widget state, so
they share the one ping and the one answer), and the device-information frame the module
answers with carries its release number. `lib/link_rates.lua` holds a table for each generation
(3.0.0 to 3.6.4, and 4.0.0 to 4.1.0; neither changed within its generation) and names its
sources line by line.

What follows from that, for a theme author:

- **Both sources draw `--` until the module has answered.** That is normally the first pass
  after the ping, but it is a pass, and it is repeated when the widget starts a new
  flight-controller session.
- **A module that is not ExpressLRS 3.x or 4.x resolves to nothing**, rather than to a rate it is
  not running: another make of CRSF module, ExpressLRS 2.x, or a radio with no CRSF module at all.
- **On 3.x, `50Hz` and `250Hz` carry no floor.** In the 3.x numbering those two rates share one
  value across the 900 MHz and 2.4 GHz bands, with a different sensitivity on each (`-120` against
  `-115` dBm, and `-111` against `-108` dBm from 3.4.0), and the band is not in the frame. 4.x put
  the band into the value, which is why every configured 4.x rate has one floor.
- **Nothing is resolved while the link is down.** The radio answers every telemetry value with `0`
  then, and `0` is an air rate in both tables.
- The ping is the same device ping a module's own configuration script sends when it opens,
  addressed to the transmitter module only. ExpressLRS answers it the same way, and — as it does
  when that script opens — clears the module's critical-warning flags.

**The headroom arithmetic is the theme's.** `link_floor` is the floor as ExpressLRS states it, a
negative dBm figure, and nothing here divides anything. `1RSS`, `2RSS` and `TRSS` carry the same
sign: the CRSF field is specified as `dBm × -1`, and the transmitter module negates it on the way
to the handset for exactly this reason — *"OpenTX's value is signed and will display +dBm and
-dBm properly"* — so both numbers are negative dBm and directly comparable. `rssi - floor` is
therefore the headroom in dB, and `(rssi - floor) / (-30 - floor)` a fraction of the way from the
floor to a -30 dBm best case. A theme clamps that itself: an RSSI below the floor is a link that
is still working past what the rate is specified for, which happens. `LinkRates.headroom(rssi,
floor)` in `lib/link_rates.lua` is that arithmetic with -40 dBm as the top instead of -30, clamped to 0..100 and rounded
down, as the audio's RSSI and Downlink alerts and the Urban theme's link bars compute it.

**`link_diversity` only ever rises, and that is deliberate.** A receiver with one radio and two
antennas spends most of its packets on one of them, so a pass that sees only the first antenna
is not evidence against the second; the value latches at `1` and is cleared where the widget
starts a new flight-controller session. `ANT` alone is not evidence either — the field is in
every frame and a single-antenna receiver reports a constant `0` in it, so what counts is a
reading only a second antenna can produce: a non-zero `2RSS`, or `ANT` naming the second one.
The test is `ANT ~= 0` and never `ANT == 1`: the specification counts the antennas from nought
(*"Diversity active antenna ( enum ant. 1 = 0, ant. 2 )"*), and nought is the value that means
nothing has been proved whatever the numbering above it turns out to be. `2RSS` is the half of
the test that does not depend on that at all.

**What they cost.** Nothing at all on a theme that names none of them: they resolve at the end
of `mapTelemetrySource`, so an absent name is never compared for, and no ping is ever sent. A
theme that names one pays one sensor read per telemetry pass, and a theme that names both
`link_packet_rate` and `link_floor` pays the same one — the reading is memoised on the widget
state for the pass. Until the module has answered, a pass also looks for the answer in the
widget's CRSF frame queue. No box, no threshold and no formatter changed, and no shipped theme
declares any of the three.

Give a `link_floor` box `unit = "dBm"` and a `link_packet_rate` box no unit; `link_diversity` is a flag
rather than a reading and reads better through a threshold colour than as a number.

### `esc_load`

Not a sensor. It is the current as a percentage of the current limit the speed controller is
set to allow, and it exists so that a tile can show a figure a pilot can judge without knowing
the controller. The limit is kept per flight controller, in its preferences file on the radio: an AM32, Scorpion or
YGE controller reports its own and the suite takes it from the parameter block when that
family's page is opened, and for the other seven families it is typed in under *Setup* →
*Power* → *Preferences* ([page](../pages/setup/power/preferences.md)).

Where no limit is on file the source resolves to `nil`, which a box draws as `--`. That is the
state every model is in until one of the two routes has supplied a figure, so a theme shipping
an `esc_load` box should expect `--` to be what most radios show.

Give the box `unit = "%"`, and for a gauge a range of `min = 0, max = 150`: the interesting part
is above 100, where the controller is being asked for more than it is set to allow, and a gauge
ending at 100 has nowhere to draw that.

### `main_power_lost`

Not a sensor. It is `1` while the main pack is gone and the flight controller is still
answering, and `0` otherwise: the pack reads as gone rather than merely low (1.0 V or less; 2.0 V
per cell or less once the pack has read 3.0 V per cell with the same cell count in this
connection; behind a gap of three seconds or more in the readings, a reading between the two within the next two seconds
takes that back until it has read 3.0 V per cell again, unless the count is configured or was just read from the
sensor; or a fall at idle current that has been confirmed -- an unplugged pack whose reading follows the speed controller's capacitors down. While such a fall is still being judged -- at
least the first second or two, longer for a slow fall -- it stays `0`), it had read a real voltage earlier in
this connection, and a BEC voltage is there beside it. It is the test
`lib/audio.lua` makes for its *Main power lost* announcement, decided in one place
(`Audio.mainPowerLost`); it does **not** depend on that announcement being switched on. It is
refreshed on the telemetry cadence, so like every other reading it stands still on a post-flight
screen whose link is gone.

It is never `nil`, so it never draws `--`: before any telemetry has arrived it is `0`, because
the field it reads starts out as *not lost*.

It is a number rather than a yes or no because a threshold limit takes a number or a string, and
a gauge a number only. Like `link_diversity` it is a flag rather than a reading, so it reads
better as a colour than as a digit. Give it both limits: thresholds match with `<=`, so a list
holding only `{ value = 1 }` colours `0` as well. For example:

```lua
{ type = "text", source = "main_power_lost", title = "MAIN PACK",
  thresholds = { { value = 0, textcolor = "green" }, { value = 1, textcolor = "red" } } }
```

A free-form module is handed the widget state and reads the same fact as `state.mainPowerLost`,
a boolean. A theme drawing it would show the voltage slot as running on the reserve and the fuel
reading as unknown, because neither is being measured any more.
### The speed controller's health: two pairs, and which one a surface owes

The speed controller's health, in words. There are four names and they are **two pairs**. In each
pair the first is a translated **string** for a `text` box — the same shape `model_name` already
has — and the second is a **number** for colouring it: 1 nothing wrong, 2 a warning, 3 a fault,
and `nil` where nothing answered, which is the same reading as the string being `nil`. There is no
level 0.

| Source | Level source | What it answers |
| --- | --- | --- |
| `esc_status` | `esc_status_level` | the worst the controller has reported since the flight controller connected |
| `esc_status_live` | `esc_status_live_level` | what the controller is reporting on this pass |

All four come out of one decode, so a theme may declare any of them, or all of them, without
paying for the sensors more than once.

Neither is a sensor. Both are decoded from two that the flight controller publishes — `Esc#`,
which says which telemetry protocol the controller speaks, and `EscF`, its status word — and the
layouts are in `lib/esc_status.lua`, one table per protocol. There is no common layout, which is
why the signature is needed to read the word at all, and why several protocols decode to *no
status*: they fill no status word, so their zero is not a clean bill of health. Which protocols
those are, and what the two sensors need on the flight controller before they exist on the radio,
is in [ESC status](../reference/esc-status.md).

**Level 1 is not always "all is well".** It also stands beside *NO STATUS* and *UNKNOWN ESC*. So a theme does
not draw an "all is well" from the level alone: it shows the text, or asks a third name of each pair:
`esc_status_known` beside `esc_status`, `esc_status_live_known` beside `esc_status_live`. It is `true` where the
text says something about the controller, `false` where it only says that there is no status to read, and `nil`
where nothing answers. It is not declared with its pair, so name it as well. No sensor is read for it that the
pair does not read.

Three properties a theme has to know:

- **`esc_status` keeps the worst reading.** What that box shows is the worst the controller has
  reported since the flight controller connected, not what it is reporting this second, and it is
  dropped where the widget starts a new session with a flight controller. A fault the controller
  has since cleared is still the reason a flight ended early, and a pass is slower than a fault.
- **`esc_status_live` keeps nothing.** It follows the status word down as well as up, so a fault
  the controller has cleared stops being shown on the next pass. A request to restart the
  controller — which the flight controller withdraws on the very next telemetry frame, and which
  is therefore never put on file — is part of this reading and of no other.
- **`nil` where nothing answered**, on both pairs, which a box draws as `--`: no controller, or
  neither sensor on this radio.

**Pick by what the surface promises, and do not treat one as a cheaper version of the other.** A
line a pilot reads as *what is wrong now* takes the live pair, or it holds an alarm the controller
withdrew. A row a pilot reads as *what this flight has seen* takes the pair on file, or it loses
the fault that ended the flight. A theme wanting both shows both, and pays one decode for it.

The level is a separate source rather than a threshold on the text, because thresholds match a
value and the value here is already translated. Colour a box from it with a `textcolor` function:

```lua
{
  col = 1, row = 1, type = "text", subtype = "telemetry",
  source = "esc_status",
  title = "ESC",
  textcolor = function(box, state)
    local level = state.derived and state.derived.esc_status_level
    if level == 3 then return RED end
    if level == 2 then return COLOR_THEME_WARNING end
    return WHITE
  end
}
```

That closure runs in the reactive sweep, so it reads `state.derived` and nothing else. **Naming
either half of a pair declares both halves of that pair**: they are one reading, so a box that
shows the text can colour itself from the level without declaring it separately, and the level
costs a cache read on the pass that resolved the text rather than a second pair of sensor reads.
**The two pairs stand alone**, so naming `esc_status_live` does not also resolve `esc_status`; a
theme that wants both names both. A theme that names none of the four reaches none of it and reads
neither sensor.

The rest of a box is presentation and is shared across the types that can use it: `title`,
`titlepos`, `titlealign`, `titlecolor`, `textcolor`, `bgcolor`, `bordercolor`, `borderwidth`,
`rounded`, `font`, `unit`, `decimals`, `transform`, `autosize_chars`, `thresholds`.

The tile under a box is `objects/common.lua`'s `drawContainer`: a rectangle filled with `bgcolor`
(`WHITE` when nil), then, where the box gives `bordercolor`, a frame `borderwidth` pixels wide (2
by default) in that colour, named colours included; given as functions, the three are called
with the box and the state when the box is built. `rounded` is the corner radius of both.
`bgcolor = false` draws no fill, so the box lies on whatever was drawn before it — a panel box
declared first in the same cells, as @Kevd's in-flight arcs stand in their frame. Such a box is
not counted when the full-screen info bar takes the colour most tiles are filled with. Each is
fixed when the box is built, so none of them costs anything per frame.

A `gauge` reads the live value of its `source` unless it carries `stattype` `"min"` or `"max"`:
then every getter reads that extreme of the flight out of the flight record, with the key
`Utils.statFields` resolves once at render — the same record, and the same rule for which flight
it answers for, as a `stats` text box. Only a source with a recorded extreme has one (see
[flight statistics](../reference/flight-statistics.md)); for any other pair — `esc_temp` with
`"min"`, say — the gauge draws no value, the `--` a `stats` box draws for it, and not the live
reading under a caption that names an extreme. A horizontal `bar` is half its panel high, centred, and 4 px
in from each side; its paddings act per axis. Given `gaugepaddingtop` or `gaugepaddingbottom` it
spans the panel's height less them (an absent one of the two counts 0), given `gaugepaddingleft`
or `gaugepaddingright` its width (an absent one counts 4), and an axis given neither keeps the
default — the fields a vertical bar has always read. Both are clamped to the panel, so paddings
larger than it leave a 1 px bar inside the tile. Thresholds — the dynamic colour lists and how a
temperature limit is converted for a radio set to Fahrenheit — are described once, in
[user themes](../dashboard/user-themes.md); they behave identically in a shipped theme.

### Facts on `state` that are not a box source

A free-form module is handed the widget state and may read more than the value list above. Four
of those are worth naming, because nothing else in the tree says them -- and a theme that works
the first out for itself will not agree with the announcement that speaks it:

| Field | What it says |
| --- | --- |
| `state.mainPowerLost` | The main pack is gone while the flight controller is still answering — it reads as gone rather than merely low (1.0 V or less; 2.0 V per cell or less once the pack has read 3.0 V per cell with the same cell count; behind a gap of three seconds or more in the readings, a reading between the two within the next two seconds takes that back until it has read 3.0 V per cell again, unless the count is configured or was just read from the sensor; or a confirmed fall at idle current, `false` while the fall is still being judged), it had read a real voltage earlier in this connection, and a BEC voltage is there beside it. It is the test `lib/audio.lua` makes for its *Main power lost* announcement, decided in one place (`Audio.mainPowerLost`) and published here; it does **not** depend on that announcement being switched on. A theme drawing it would show the voltage slot as running on the reserve and the fuel reading as unknown, because neither is being measured any more. It is refreshed on the telemetry cadence, so like every other reading it stands still on a post-flight screen whose link is gone. |
| `state.packNotFull` | The pack plugged in was not full: `true` when its voltage per cell was below the flight controller's *Full cell voltage* less the *Margin* of the *Pack Not Full* announcement, `false` once it was judged full, `nil` until it has been judged -- which waits for the connect chain to finish and for a pack voltage, a cell count and the battery configuration read over MSP, so it arrives after the first fuel reading. A cell count estimated from the pack voltage is not enough: the verdict waits for the flight controller's, and stays `nil` where *Cell count* is 0 and the flight controller reports one cell for a pack of more, and for a connection on which the model was armed first (`session.armedOnLink`), a link that comes back in flight included. Judged once per connection and kept for the rest of it, so a pack running down in flight does not turn it `true`; judged again after a reconnect. It is the verdict `lib/audio.lua` speaks for that announcement, decided in one place (`Audio.packNotFull`) and published here on the telemetry cadence; it does **not** depend on that announcement being switched on. Read it with `== true`: `nil` and `false` both mean "nothing to say". Urban, Grid and Deck draw their fuel gauge orange instead of green while it is `true`. |
| `state.cellsUnclear` | The cell count the flight controller detected is in doubt. While it is `true` the widget lays the line *Cell count unclear, please check the battery settings* over the lower edge of the zone (`widgets/dashboard/cells_notice.lua`), except in full screen and where the text does not fit. The rule is in `lib/pack_cells.lua` (`unclear`, `unclearNow`): taken once per connection with the verdict above, over with the first arm. A theme needs to do nothing for it. |
| `state.cellsCounted` | The cell count the pilot is told for a moment after a pack has been plugged in: a table with `cells` and `estimated`, or `nil`. While it is there the widget lays *6S detected* or *about 14S, estimated* over the lower edge of the zone (`widgets/dashboard/cells_notice.lua`), except in full screen and where the text does not fit. The rule is in `lib/pack_cells.lua` (`countNow`): only with *Cell count* 0, once per pack and connection, once the count has been read for two seconds (a cell count sensor that is silent for up to two seconds in between does not start them again), not while the model is armed, an estimate only once the flight controller has answered one cell for a pack estimated about the same, and `nil` while `state.cellsUnclear` is due. A theme needs to do nothing for it; the count itself is `state.batteryCellCount`. |
| `state.alerts` | The levels of the announcements under *Settings* → *Audio* → *Events*, one entry per alert, resolved the way the alert itself resolves them — the connected model's own ESC temperature levels where it has them, a pair entered the wrong way round put in order — so a theme colouring the same reading agrees with the voice. `lq`, `rssi`, `trss`, `rsnr`, `tsnr`, `tpwr`, `escTemp`, `mcuTemp` and `escLoad` are each `{ on, warn, critical }`; `skipped` is `{ on, count, window }`, the telemetry dropouts alert. Units are the alert's own: percent for the link entries — the link quality, the headroom over the air rate's sensitivity floor (`rssi`, `trss`), the position between its two SNR thresholds (`rsnr`, `tsnr`) and the share of the TX power maximum (`tpwr`, where higher is worse) — degrees Celsius for the temperatures and percent of the ESC's current limit for `escLoad`. `tpwr` also carries `max`, the maximum in mW its shares are of: the pilot's *Maximum (mW)* where *Own Maximum* is on, otherwise the module's Max Power where the TX power alert (which reads it only while it is on) had read it when the theme was loaded, and *Maximum (mW)* otherwise — a read that finishes later is taken at the next load or start of a flight. `on` is the alert's own switch; whether a theme colours a reading whose alert is off is the theme's choice. Resolved when the theme is loaded and as a flight begins — saving the announcement settings reloads it, as saving the theme's own settings does — so a box may read it in a threshold's limit; read-only, a fresh table each time, nothing per frame. An alert the suite does not have is absent rather than a placeholder. Urban's link bars read it, and so does the Default theme's link quality box where its *Colour at alert levels* is on. |
| `state.eventLog` | What changed on the craft and when: the last thirty transitions, oldest first, each `{ kind, value, text, level, time }`. `kind` is `"armed"`, `"disarmed"`, `"connected"`, `"disconnected"`, `"governor"` or `"esc"`; `value` is the governor state index for `"governor"`; `text` is the speed controller's own verdict for `"esc"`, already in the package's language, and nil otherwise, so the theme names every other kind in its own words; `level` is 1 information, 2 warning, 3 error (the speed controller's levels, which `"esc"` carries and a disconnect takes as 2); `time` is the radio's clock as `HH:MM:SS`, empty on a radio without one. A connection's first governor state is its starting point and is not an entry; its speed controller's first verdict is. An `"esc"` entry exists only while the active theme declares `esc_status_live` — the history reads the verdict the snapshot already resolved and never the sensors. The table is never nil, is kept across connections, and changes only on a transition, so a closure reading the newest entries (`log[#log]`, `log[#log - 1]`, ...) reads a few fields per frame and allocates nothing. |

The plain readings below are for a theme that draws itself. Most are refreshed on the telemetry
cadence. Once the model has been in the phase `inflight`, the telemetry read stops while the link is
down, so what was last read stays for the post-flight page; three fields say what became of a flight whose link
was lost, see [A link lost in flight](#a-link-lost-in-flight). A reading that does not arrive leaves
the one before it standing, so around the end of a connection or a flight a value can be older than the others. As soon
as the flight controller has been identified, the last helicopter's are gone; the link lost in a flight that went on is no new
connection. *Not read* in the table means `nil` for a theme that says `contract = 2` or higher, and 0 for any other theme from
outside the suite, which cannot tell it from a reading of 0. `state.scheme`, `state.units` and `state.fuelLevels` follow the settings: once the
dashboard has read saved ones, which waits while the model is armed, the theme is loaded anew with them.

| Field | What it holds |
| --- | --- |
| `state.rfConnected` | `true` while the radio link is up. It does not say that the flight controller has answered. |
| `state.linkSeconds` | For how many whole seconds the radio link has been up, `nil` without one. Each return of the link starts it at 0 again. It is a time, not a proof: a reading not received again since then still holds its old value, and nothing says so for a single reading. A theme decides from when on it shows its figures as fresh. For how long a link has been gone in flight is another value, `state.linkLostSeconds`, see [A link lost in flight](#a-link-lost-in-flight). |
| `state.txBattery` | The transmitter's own battery: `volts`, `percent` between the battery limits set on the radio, and `low`, `true` from about the battery warning set there on down, as the suite's own screens show it. There while the phase module on screen, or a view open at full screen, names `tx_battery` in its `sources` (a view that alone names it has it behind its first build, not in it); `nil` otherwise, and where the radio gives no voltage. Read every five seconds, also while the telemetry read stands still. It is no box `source`. |
| `state.armed` | `true` while the model is armed, as last read. It starts as `false`, also where the arm state never arrives. |
| `state.armedSeen` | `true` once the arm state has been read since the flight controller connected. While it is `false`, `armed` being `false` says nothing. |
| `state.armedTaken` | `true` while `state.armed` is the arm state as last read; `false` before one was read, and while a reading is refused because the flight controller says otherwise. A theme that calls a model disarmed or safe asks this. |
| `state.armDisableSeen` | `true` once `state.armDisableFlags` has been read since the flight controller connected. While it is not, 0 says nothing. |
| `state.voltage`, `state.current`, `state.watts`, `state.bec_voltage` | The pack voltage, the current, the power and the BEC voltage, in V, A and W; not read until a sensor gives them. Where no sensor gives the power it is voltage times current. |
| `state.rpm`, `state.governor` | The headspeed in rpm, not read until a sensor gives it, and the number of the governor state, 0 until read. `state.governorSeen` is `true` once the governor state has been read; until then its 0 says nothing. A new connection clears it, but for one behind a link lost in a flight that went on. In the modes without a state, `state.governorMode` says more; see the section on `text` / `governor` above. |
| `state.escTemp`, `state.mcuTemp`, `state.altitude` | The temperatures, as whole numbers, and the altitude; not read until a sensor gives them. The suite takes them as degrees Celsius and metres. A theme that draws them itself converts them to what the pilot has chosen, `state.units`; a box or gauge that names one of them as its `source` does it by itself. |
| `state.units` | The units chosen on *Settings* → *Localization*: `state.units.temperature` is `"C"` or `"F"`, `state.units.altitude` is `"m"` or `"ft"`. Read only. |
| `state.scheme` | The colour scheme chosen on *Settings* → *General* → *Appearance*, `"light"` or `"dark"`, for a theme that has colours for both. Nothing makes a theme follow it. |
| `state.fuelLevels` | When the battery turns yellow and red, in percent of `state.fuel`, as chosen on *Settings* → *Dashboard* → *Theme*: `state.fuelLevels.low` is yellow at and below, `state.fuelLevels.critical` red. Both are whole numbers from 0 to 100, `critical` is not above `low`, and they are there with nothing chosen, 30 and 15. The suite's own percentage arcs take them for the battery. A theme with levels of its own puts them over these where the pilot has set them. Read only. |
| `state.lqSource` | The name of the sensor `state.lq` was read from last, `nil` until one has answered. On `"1RSS"` and `"2RSS"` the figure is a signal strength in dBm, on the others a link quality in percent. |
| `state.rss1`, `state.rss2` | Since version 2. The signal strength at the receiver's first and second antenna in dBm, whichever of its names the sensor has (`1RSS`, `RSS1`, `rssi1`); not read until a sensor gives it. A receiver with one antenna can send 0 for the second. Read for every theme, so there is no need to name `1RSS` and `2RSS` in `sources` for it. |
| `state.linkRfMode`, `state.linkGeneration` | The air-rate number the receiver reports (`RFMD`) and the ExpressLRS generation it has to be read by: 3, 4, or 0 for anything else. The first is read only while the theme names `link_packet_rate` or `link_floor`; the second is `nil` until that is known. |
| `state.profile`, `state.rateProfile` | The numbers of the active PID profile and of the active rate profile as last read, `nil` until then. |
| `state.batteryProfile` | The number of the battery profile as last read, `nil` until then. The profiles are 1 to 6. |
| `state.battery_config` | The battery settings of the flight controller, `nil` until they have been read: `batteryCapacity` in mAh, and where the firmware sends them, the capacities of the six profiles as `batteryCapacity_0` to `batteryCapacity_5`, so that of `state.batteryProfile` is found one lower. The limits for one cell are `vbatmincellvoltage`, `vbatwarningcellvoltage`, `vbatfullcellvoltage` and `vbatmaxcellvoltage`, in hundredths of a volt, and `batteryCellCount` is the cell count set there, 0 where the flight controller counts by itself. The reserve set there is `consumptionWarningPercentage`, in percent; one set for the model on the radio goes before it. Read only: it is the suite's own table. |
| `state.writesHeld` | Since version 2. `true` for a while after a link lost in flight has come back: the suite then still holds back what writes to the flight controller, the battery profiles among it. A theme that draws the menu's entries itself (`ctx.visible`) puts it into its `renderKey`, beside `state.batteryProfile` and whether there is a `state.battery_config`, as the suite's own menu does; else a button there stays as it was until the menu is opened again. |
| `state.inflight` | Since version 2. A table while the surface of the in-flight tuning is open, `nil` otherwise. What is in it is the suite's own. |
| `state.consumedMah` | The capacity used, in mAh. Not read until a sensor or the suite's own fuel estimate gives it, and `nil` for every theme while that estimate says it has none. |
| `state.fuelTelemetrySeen` | `true` once a fuel reading has arrived on this connection, `false` again when the link is lost or the suite's fuel estimate says it has none. `state.fuel` starts at 0, so a theme asks this first to tell an empty pack from one not read yet. |
| `state.throttlePercent` | The throttle in percent, a whole number; not read until a sensor gives it. |
| `state.armDisableFlags` | The reasons that block arming, one bit each, as the flight controller numbers them; 0 where nothing blocks, and also until the sensor has been read. Otherwise as last read. |
| `state.flights` | The number of flights the flight controller counts. |
| `state.flightSeconds` | How long the model has been armed in this flight, in seconds; while disarmed, the figure of the last flight. It stands still while the link is lost, but for a theme that says `linkLost = true`. |
| `state.linkLostSeconds`, `state.fuelBeforeLoss` | For a theme that says `linkLost = true`: how long the link has been lost in flight and the fuel level from before, `nil` while nothing is lost. See [A link lost in flight](#a-link-lost-in-flight). |
| `state.totalFlightSeconds` | The armed seconds the flight controller counts over all flights, with the flight in progress added. Where it gives none, those since the link came up. |
| `state.flight` | The record of the current and the last flight with their highest and lowest values; see [Flight statistics](../reference/flight-statistics.md). The capacity used, for a page after the flight, is `state.flight.last.maxConsumedMah`: the highest count reached in that flight, not what the flight alone used, see there. |
| `state.derived.model_name` | The name of the helicopter from the flight controller. Until that has been read in a connection, and where the flight controller has none, it is the name of the radio's model, or `"--"`. So a theme that remembers something for a helicopter does not take the first name it sees for it. |
| `state.derived.model_image`, `state.derived.model_image_own` | The path of the model's picture. It always holds one: where the model has none it is the suite's logo for a dark ground. `model_image_own` is `true` for a picture of the model's own and `false` for the logo, so a theme can show something else then, or `suite.logo(state.scheme)`. |
| `state.derived.model_image_size` | Since version 2. The size of the picture `model_image` names, in pixels: `w` and `h`, for a theme that places it by its shape. There while the phase module on screen, or a view open at full screen, names `model_image_size` in its `sources`; `nil` otherwise, and where the radio cannot read the file. The radio reads the whole picture for it, each time the picture changes. Read only. |
| `state.lastFlightSeconds` | How long the last flight was armed, in seconds. It is kept after the link is lost and goes back to 0 when a link comes up. |
| `state.lastFlightEndingCells` | The cell count taken together with the landing voltage at the disarm; `nil` from the next arming on, and where no count was known. |
| `state.hadArmedFlight` | `true` from the first arming on, until a flight controller connects again. A flight that went on over a lost link keeps it, unless the flight controller's id was unknown before the loss, or the id read after the landing is another one or does not come. |
| `state.hadInflightFlight` | `true` once the model has reached the phase `inflight` since it was last armed; `false` again at the next arming, and when a flight controller connects again. A flight that went on over a lost link keeps it, unless the flight controller's id was unknown before the loss, or the id read after the landing is another one or does not come. |
| `state.dataflash` | The flight controller's log memory as last read, `nil` until then: `total` and `used` in bytes. |
| `state.zoneW`, `state.zoneH` | The size of the widget's zone in pixels, for a function that is handed only `state`. |

**`source` is read as a literal, once, at theme load.** When a theme is loaded the widget walks
its boxes and collects every `source` that is a string into the list the derived snapshot is
built from, and it is that snapshot a box reads per frame. A `source` given as a function is
resolved at render time but is not in the list, so unless some other box names the same source
as a literal, it resolves against a snapshot that does not carry it and the box shows `--`.
Give `source` as a plain string.

## `sources`: telemetry no box of yours names

A phase module may carry a `sources` key beside `boxes` or `build`: a plain list of source
strings the module reads and the boxes do not name.

```lua
local M = {}

M.sources = { "TPWR", "TPWR+", "RQly", "RQly-", "Tmcu+" }

function M.build(zone, state)
  local peak = function() return (state.derived or {})["TPWR+"] end
  ...
end

return M
```

Everything in the list is resolved into `state.derived` on the same cadence as the collected box
sources -- twice a second, in the widget's own pass -- and is read from there by name. It is the
only way a **free-form** theme gets at anything beyond the fixed state fields, because a
free-form theme declares no boxes for the widget to walk. A declarative theme needs it wherever
one tile shows more than one reading: a box has a single `source`, so a tile drawing a session
minimum and maximum beside a live value names the other two here.

`sources` may also be a function `(box, state)` returning the list, called once per theme load
exactly like `boxes` -- which is how a theme whose `configure.lua` lets the pilot choose what to
show builds the list from its own configuration.

**It is per phase, and that is structural rather than a setting.** The list belongs to the phase
module, the widget loads only the module for the phase it is drawing, and it rebuilds the list with
every module it loads. A source a statistics screen needs after the flight therefore costs nothing
while the aircraft is in the air. A theme that covers all three phases from one `widget.lua`
declares one list, which is read in all three.

**A fullscreen view may name readings of its own the same way.** A view module (see
[Views of a theme's own](#views-of-a-themes-own)) may have `sources(zone, state)`, returning a list
of the same shape. While that view is on top in fullscreen, the widget resolves its list after the
phase module's, without duplicates; on every other surface it does not. A reading only a view
shows is then read only while the view is open, where a phase module naming it would have it read
for the whole phase. The list is asked for once per view module and per theme load, after the
view's first build, so the first build of a view finds its own readings not yet resolved and
draws them as absent until the next read. A pair the widget completes for a phase module -- a
status and its level -- is not completed for a view; name both halves.

**What may go in the list.** The source vocabulary of `source` above, and any telemetry sensor of
the radio's by its own name -- the flight controller's custom sensors (`Vesc`, `Iesc`, `EscF`,
`Es2T` and the rest; see [telemetry sensors](../reference/telemetry-sensors.md)), and the link
statistics the radio makes itself (`RQly`, `1RSS`, `TPWR`, `RSNR`, `RFMD`). A name may carry a
trailing `-` or `+` for the session minimum or maximum the radio keeps for every sensor, which is
what the example above reads. A name the model has no sensor for resolves to `nil` and is then
searched for less and less often rather than on every pass; a tile reading it draws `--`.

**What it costs.** One resolved read per source per telemetry pass, and nothing per frame -- the
sweep reads the snapshot and never probes. Declaring nothing costs exactly what it did before:
the list is only walked when the module carries one. Declared sources do **not** enter the render
key, so a value changing redraws rather than rebuilding the scene.

`Sensors.getMetadata(name)` in `lib/sensors.lua` answers the unit and the number of decimals a
sensor is sent with, for the names the suite catalogues. Ask it when the theme builds, not per
frame, and title the tile in your own translated string -- the catalogue holds no labels.

**One case where a declared source stands still.** After a flight, once the flight controller has
stopped answering, the widget stops reading telemetry altogether so that the post-flight numbers
do not decay into zeroes. The snapshot is frozen with them, declared sources included.

## A value given as a function

Almost every field of a box may be a function `(box, state)` instead of a value, and the two
are resolved at different moments:

- **Structure is resolved once, when the box is built** — `layout`, `boxes`, `subtype`, a
  gauge's `min` and `max`, a threshold's limit and its colours, a named colour string. Anything
  such a function reads must be something whose change rebuilds the screen. The theme
  configuration is: saving it reloads the active theme. So are the announcement levels in
  `state.alerts`, for the same reason. Live telemetry is not.
- **Display is resolved per frame, in the firmware's reactive sweep** — every function field
  handed to `lvgl.build()`. That sweep runs on whatever instruction budget the widget's own
  pass left over, outside the widget's `pcall`, so the rule in [GEMINI.md](../../GEMINI.md)
  under *Dashboard Reactive Closures* applies to a theme's closures exactly as it applies to
  the object modules: read precomputed state, probe nothing, no unbounded loop, format at most
  one string per value change.

A function that raises is caught and resolves to `nil`, which on the radio looks like a box
that draws its container and no value.

## `configure.lua`

A theme with settings returns a function that is called with a context and returns the page module:
`build(ctx)` draws the page, `onSave(ctx)` stores it. The suite loads and saves the options and
brings the rows; the theme says which options there are and what the page looks like. It may draw
anything beside the rows, pictures of its own included.

```lua
local DEFAULTS = { warn = 90, mode = "a" }
local PHASES = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }

return function(ctx)
  local pages = ctx.phasePages(PHASES, DEFAULTS)   -- only for a theme that offers these pages
  local M = { offlineEdit = true }

  function M.build(ctx)
    if pages.build(ctx) then return end
    local options, controls = ctx.options.load(DEFAULTS), ctx.controls
    controls.appendNumberField(ctx.children, ctx.x, ctx.y, ctx.w, "Warning", {
      min = 0, max = 200,
      get = function() return options.warn end,
      set = function(value) options.warn = value end,
    })
  end

  function M.onSave(ctx)
    if pages.save() then return true end
    return ctx.options.save({ warn = ctx.options.load(DEFAULTS).warn })
  end

  return M
end
```

Every context, the function's own and that of each call, carries these; a file that returns the
page module itself, without a function, does not get them
(`app/pages/settings/dashboard/theme_options.lua`):

| `ctx.` | What it does |
| --- | --- |
| `options.load(defaults)` | The theme's options for what the page edits: the radio's standard values, or one model's. A name in `defaults` that was never stored has the value given there; those of the first call count. It reads once and answers the same table until the page is left or reloaded, so an edit written into it stands on the next build; nothing is stored by that. The table may hold further names, such as the choices of the phase pages. |
| `options.save(values)` | Stores the values given by name, and nothing else, and tells the pilot the outcome. Load first; `onSave` returns its answer. |
| `options.voltageEdited()` | Call it where the pilot changes `v_min` or `v_max`. Until then a save leaves both as they are stored, so a range the dashboard takes from the pack stays automatic. Store both together. |
| `controls` | The rows of the suite's own pages (`ui/controls.lua`). For a theme: `appendNumberField`, `appendComboSelect` and `appendRadioSwitch`, which add a row to the list they are given and answer its height; `appendSectionHeader`, whose height is `SECTION_H`; and `ROW_H`, `controlY` and `labelY` for a row the theme makes itself. |
| `fuelLevels` | Since version 2. When the battery turns yellow and red for the suite, `low` and `critical` as in [`state.fuelLevels`](#facts-on-state-that-are-not-a-box-source), for a row that says what "as in the suite" stands for. Read only. |
| `keyHeld(key)` | Since version 2. Whether the radio's own [*Keys*](../pages/settings/dashboard/keys.md) page holds `"pageDown"`, `"pageUp"`, `"mdl"`, `"sys"` or `"tele"`, so that what a theme stores for that key has no effect. For a theme that draws a page for its keys itself. |
| `phasePages(files, defaults, actions)` | The pages for the tiles of each phase, the keys and the info bar ([below](#choosing-what-a-tile-shows)): `files` names the phase modules in the theme's folder, `defaults` the theme's own options, and `actions`, since version 2, what a key can do beside the suite's actions ([the Keys page](#choosing-what-a-tile-shows)). Its `build(ctx)` and `save()` answer `false` where the page open is one of the theme's own. Call it once, in the function. The pages named `keys` and `bar` and those of `files` are the suite's then: a theme that draws one of them itself does not call it there. |

A module that edits through `ctx.options` alone sets `offlineEdit = true`: its settings can then be
opened for a model that is not connected.

### A module that loads and saves by itself

The shipped themes do not use `ctx.options` yet: they call the settings library and
`theme_settings_io.lua` themselves, and so do copies of them. What follows is that older way, which
goes on working.

Voltage forms may pass a fifth argument to `setThemeConfig`,
`{ voltageEdited = false }`, to leave both stored voltage limits unchanged. Pass `true` after
either bound is edited: an explicit model range is then retained even when it equals numeric
theme defaults and the radio has no explicit bounds. Omit the option for the original write
contract. Clear the edit flag on reload and after a successful save, retaining it on failure.
The shipped voltage forms use this to keep an automatic range automatic on unrelated saves.

A theme with settings returns a **factory**: a function taking the page context and returning
the page module. The context carries the theme the page was opened for, and the factory takes
the theme's path out of it. That is what makes a copied theme store its own values instead of
writing over the original's.

```lua
local THEME_PATH = "system/default"    -- fallback for a caller that passes no theme

-- ... the page module M, with getHeaderActions, onReload, onSave and build ...

return function(ctx)
  local theme = ctx and ctx.theme
  if type(theme) == "table" and type(theme.path) == "string" and theme.path ~= "" then
    THEME_PATH = theme.path
  end
  return M
end
```

Values are read and written with `DashboardLib.getThemeConfig(prefs, path, defaults, modelPrefs)`
and `setThemeConfig`, which store them under `cfg_<path with every non-alphanumeric character
replaced by an underscore>_<key>` — `system/default` and the key `v_min` give
`cfg_system_default_v_min`. Two themes therefore cannot collide, and a theme copied to a
different folder starts from the defaults rather than inheriting.

Where the values go is decided by the page the module is opened from, not by the module. The
settings page sets an edit scope in the library before it runs anything of the module
(`DashboardLib.setEditScope`): the theme tiles edit `"standard"`, the radio's preferences, and
*Per-Model Settings* edits `"model"`, the connected model's preferences on top of the standard ones.
In the model scope `setThemeConfig` stores only the values that differ from the standard — the
radio's value, else the default the module passed to `getThemeConfig` — and removes the others
from the model, so a module has to read through `getThemeConfig` before it saves. The module
still hands both tables over and saves the model's whenever there is a model to edit; which of
the two actually changes is the library's decision.

**Which model.** The model the page edits is the connected one, or one picked from the models the
card holds a store for, with or without a connection. A module reaches it through
`app/pages/settings/dashboard/edit_target.lua`, never through the session's `mcu_id` and
`modelPreferences`, which are the connected board:

```lua
-- `suite.load` reads the theme's own files; a module of the suite is still loaded by its path
local function loadModule(path)
  return assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))()
end
local EditTarget = loadModule("app/pages/settings/dashboard/edit_target.lua")

-- where the values are read
local modelReadFor, modelPrefs = EditTarget.current()
ui.modelReadFor = modelReadFor
local cfg = DashboardLib.getThemeConfig(prefs, THEME_PATH, THEME_DEFAULTS, modelPrefs)

-- where they are saved: the table only while it is still the model read for
local modelPrefs = EditTarget.tableFor(ui.modelReadFor)
DashboardLib.setThemeConfig(prefs, THEME_PATH, values, modelPrefs)
local modelScope = DashboardLib.getEditScope() == "model"
local saved, err = EditTarget.save(ui.modelReadFor, not modelScope)
if saved ~= nil and modelScope then return saved, err end
return true
```

`current()` answers the model's id and the table its values live in: the session's table for the
connected model -- also when the picked model connects while its page is open -- and otherwise the
picked model's store, read from its file when it was picked and read again where a module writes
into it, so that what a connection of that model saved in between -- other sections of its store,
other themes' settings -- is not written over; the module's own values are written as the page
shows them. Asking it again at the save is
what keeps a connect in between from writing the wrong table: `tableFor(readFor)` answers the table only while the edited model is still the one the values were read for, and nothing otherwise, so another model's table is never written into. `save(readFor)` writes that table
and refuses with `missing_mcu_id` when the model is no longer the one the values were read for; it
answers `false, "unavailable"` where values were read for a model that can no longer be edited, and
`nil` where nothing was read for a model and there is no model store at all. Which model is picked
is the business of the page that opens the theme's settings: it picks one with `set` and clears the
pick with `clear`. The settings page clears a pick left over when the standard values are opened,
and a Reload reads the file of a picked model that is not connected again (a connected one is the
session's table); the theme's module itself never changes the pick. A save of the standard values passes `true` as the second argument: it carries nothing of the model's, so the model's file is not written. For a picked model that is not connected the settings page does not write the radio's preferences either, since its model-scope save changes nothing of them and that write would make the dashboard reload. The connected model is saved as before and the
dashboard reads it again; another model is written to its own file without telling the dashboard,
which keeps drawing the connected one. The exception is a picked model that is just connecting, its
id known and its settings not read yet: its own file is written and the dashboard is told to read it.

A module that works this way says so, so its settings can be edited for a model that is not
connected:

```lua
local M = {}
M.offlineEdit = true
```

A module without it is opened for the connected model exactly as before; for a picked model that
is not connected the settings page shows *Only with this model connected* instead, because such a
module reads the session and would edit the connected model. Every shipped theme declares it;
`bin/dashboard/verify_model_edit_target.lua` checks that each one reads and saves the picked model,
keeps every other section of its file, and leaves the connected model and the dashboard alone.
With no scope set, as in the widget, `getThemeConfig` returns what applies: the model's values
only while per-model settings are on for that model (`DashboardLib.modelOverridesActive`).

`onSave` reports the save itself, through `ctx.reportSave`, and it reports success only when the
store that carries the values was written. Which store that is depends on the scope, so read it
with `DashboardLib.getEditScope()` when the save is made:

- `"model"` — the values are in the model's preferences, and `EditTarget.save` answers whether its
  file was written (`ok, err`). That answer decides the save: a failure is reported as *Save
  failed* with its reason, and so is a `lib/model_preferences.lua` that will not load, which
  `EditTarget.save` answers as `"unavailable"`, the word `saveByMcuId` uses for a store it cannot load.
  For the connected model `ctx.savePreferences()` writes the radio's preferences as well, and a failure
  there is reported too; for a picked model that is not connected it writes nothing and answers true.
- `"standard"` — the values are in the radio's preferences, which `ctx.savePreferences()`
  writes, and its answer decides the save. The model's file is left untouched.

The shipped themes use `theme_settings_io.lua` for the model binding and form defaults,
routing page values to the appropriate store, the radio save and the combined outcome.
The shared module delegates model targeting to `edit_target.lua`. Theme modules supply
their own defaults, edited values and any voltage edit options. The common save reports a
failure if either applicable store refuses the write.

What a store answers is not for the screen. A refused write comes back as a token of
`lib/config_store.lua` (`io`, `write`, `delete`, `rename`), or as the error text `io.open` gave,
which is the file's path followed by `file error`; the model's store adds `unavailable` and
`missing_mcu_id`. `onSave` therefore shows the sentence `DashboardLib.saveFailureReason(i18n, err,
modelStore)` maps the answer to, with `modelStore` true for the answer of the model's store:
`unavailable` from the model's store reads as `model_store_unavailable` (*This model's settings could
not be opened for saving*), `missing_mcu_id` as `model_store_missing` (*Connect the flight controller to save
this model's settings*), and every other answer of either store as `store_write_failed` (*The
settings file could not be written to the SD card*), all under
`app.pages.settings_dashboard_settings`. The *Theme* page reports its two stores the same way. The settings page refuses a model-scope
save without a model to edit before `onSave` runs, so a module is not asked to save the model
scope with neither a connected nor a picked model.

`bin/themes/verify_save_scope.lua` drives every shipped theme's module through this contract
offline, in both scopes and both shipped locales; see
[README](../../bin/themes/README.md#what-a-save-reports).

The widget hands the resolved configuration to the theme as `state.themeConfig`, which is where
a box's `min`, `max` or threshold limit reads it from.

Where the configuration sets no voltage bounds of its own, the widget fills in `v_min` and `v_max`
from the pack's cell count and the flight controller's minimum and maximum cell voltage, and fills
them in again whenever the bounds it holds are still the unset defaults, no longer fit the cell
count, or were filled in for a different cell count or from other cell voltages than the flight controller has now. A move of those bounds rebuilds the scene, and
the render key is computed again in the pass that moves them, so the scene is queued under the key
for the new bounds.

**`v_min` need not be the flight controller's limit.** Where the settings have not been read yet, it is filled in from 3.3 V for each
cell, and where the pilot has set a range for the theme it is that one. A theme that needs the limit itself takes
`state.battery_config.vbatmincellvoltage / 100`, in volts for one cell, once `state.battery_config` is there,
or on a page of its own the verdict of [`ctx.page("battery")`](#a-theme-that-draws-the-pages-itself).

The ESC current limit the model has on file, `state.escCurrentLimit` (nil without one), is part
of the render key too, so a box that takes its `max` from it is rebuilt when the limit arrives
after the first build or the stored figure changes.

The cell count is the one the flight controller reports in telemetry, unless no cell can have the voltage
that count leaves: more than 4.5 V, or than *Max cell voltage* where that is higher. A count of the last
pack is refused that way, such as 5 at 26.1 V, and so is the one cell the flight controller reports where no
count fits: one cell is taken only from 3.0 V up to *Max cell voltage*, and up to 6 V the count in use stays. Where the count is refused, while it reads 0 -- as for the
moment after a pack is plugged in, until the board has detected the pack -- and
on a model without that sensor, the widget takes the cell count configured on the flight controller
(*Setup* → *Power* → *Battery*), which is the count the board itself uses for any pack plugged in.
Where that is 0, which leaves the detection to the board, it reads the count the board detected over
MSP, and only until a usable one is there does it estimate the count from the pack voltage. An answer that does not fit the
voltage, such as one cell for a 12S pack, leaves the estimate in use and is asked for again. Where the sensor reports one cell for a pack of more it does not ask, since the board
would answer the same: it takes the configured count, and with that at 0 one read before, or estimates. `state.batteryCellSource` says which it is: `"sensor"`, `"config"`, `"board"`
or, for an estimate, `"voltage"`. An estimate cannot tell every pack apart: 42 V is a full
10S pack and a 12S pack at 3.5 V per cell. A voltage below half a cell gives no estimate at all:
it is no pack, not a 1S pack, so it never sets `state.batteryCellCount` and the bounds are not
fitted to one cell. A count already held -- a pack that was detected and is then pulled -- is kept.

## Splitting the settings into pages

A theme with more settings than one screen carries may declare `pages` in its `init.lua`. Its
tile under *Dashboard* → *Settings* then opens a grid of those pages instead of the settings
page itself, and each tile opens the same `configure.lua` with the page it stands for named on
the context. There is one level of it: a page holds settings, never a further grid.

```lua
pages = {
  { id = "look", title = "Look",       icon = "icons/look.png" },
  { id = "rows", title = "Value Rows", icon = "icons/rows.png" },
},
```

| Key | Type | What it does |
| --- | --- | --- |
| `id` | string | Lowercase letters, digits and underscores. It becomes part of the menu id, and it is what the module reads to tell the pages apart. Unique within the theme; a repeat of one is dropped. |
| `title` | string | The tile label and the page's header title. Required, and it takes the same `@i18n(key)@` form a theme's `name` takes. |
| `icon` | string | Optional, relative to the theme folder. |

**Fewer than two usable entries and the theme behaves as though it declared none**, because a
grid holding a single tile is a press a pilot pays for nothing. An entry missing its `id` or
`title`, or carrying an `id` the menu cannot hold, is dropped rather than costing the theme its
settings page.

Icons are resolved against the folder the theme was found in and looked up before use: a page
icon that is not there falls back to the theme's own `icon.png`, and that to the settings
icon of the tool. The theme's own tile follows the same chain, so a configurable theme is now
listed under *Settings* with its `icon.png` rather than with the settings icon.

The page is handed to `configure.lua` as `ctx.page` — on the factory context beside `theme`,
and on the context of every `build`, `onReload` and `onSave` call, because a module returned as
a plain table never sees a factory context:

```lua
ctx.page = { id = "rows", title = "Value Rows" }   -- nil when the theme declares no pages
```

Each page loads and saves the whole configuration: `loadConfig` and `saveConfig` are unchanged,
and a page is expected to build the controls belonging to `ctx.page.id` and to leave the rest of
the values as it found them. **Leaving a page discards the module.** The page registry drops the
settings module when the menu id changes (`app/pages/init.lua`, `closePageModule`), so switching
between two pages of one theme re-loads `configure.lua` and calls the factory again — an edit
that has not been saved is gone. Save before leaving a page, or keep what must survive in the
preferences.

Opened from the dashboard, a page runs under the widget's per-call instruction limit. A stop at
that limit inside the module's load or factory is not a load failure: the settings page raises it
on and builds again on the next pass. A *Reload* that the settings page has begun but that was
stopped before it finished is completed by the next build: if the stop came before the page had
discarded the module, the build discards it, so the factory runs again; and if the module's own
`onReload` had not run, the build calls it first. It then gets the build's context, which has no `refresh` (the context *Reload*
passes has one). An `onReload` should therefore only read `ctx.preferences` and `ctx.page` and
may run more than once; the shipped themes reset their loaded flag and read the configuration
again. A stop that lands before the settings page has begun the Reload leaves the page as it was,
as though *Reload* had not been pressed.

For the shared phase and Keys pages below, saving passes only the open page's settings to
`DashboardLib.setThemeConfig`, which merges them into the stored configuration and preserves
the other pages' values.

A radio that offers no directory enumeration reads the theme list from
`theme_index.lua` instead of from `init.lua`, and the packager copies the declared pages into
it, so the split is there as well.

## Choosing what a tile shows

A theme that declares boxes can let the pilot choose the value of each plain value tile.
Only `type = "text"` boxes with `subtype = "telemetry"` or `subtype = "stats"` are reassignable:
telemetry chooses a live reading, and stats chooses a figure of the flight. Gauges, timers,
governor, blackbox, flight count and model images retain their declared behaviour.

The catalogue is `widgets/dashboard/fields.lua`: `M.LIVE` holds the live readings and
`M.STATS` the flight figures. Each entry has a stable `id` stored as the choice, a `source`
and, for statistics, a `stattype`, together with its unit, decimals and transform where
needed. Its `label` is sentence case for the dropdown; its `title` is the short uppercase
caption drawn on the tile. Both use i18n in shipped themes.

A box is named by its non-empty string `id`, or by `col_row` formed from its `col` and `row`
when no id is given. That name must be unique within its phase: give boxes sharing a cell
distinct ids. The setting key is `field_<phase>_<box>`, for example
`field_preflight_2_3` for the box at column 2, row 3, or `field_postflight_peak` for a box
with `id = "peak"`. Keep names stable when changing a layout if saved choices should follow
the same tiles. A box with neither an id nor a grid cell has no settings row.

The theme continues to declare each box's original value. The dropdown starts on the
catalogue entry matching that source and, for stats, its stattype; recognised aliases match
too. A box whose source is computed or absent from the catalogue gets no row: its choice would have
to start on a value it does not show, so it keeps its declaration. Missing or unknown saved choices, and
choices matching the original value, leave the box unchanged.

At theme load, `applyFieldChoices` in `widgets/dashboard/runtime.lua` applies the resolved
theme configuration to a boxes table, or wraps a boxes function to apply it to the returned
list. It delegates to `Fields.apply`, which copies reassigned boxes and updates `source`,
`stattype`, `title`, `unit`, `decimals` and `transform` without changing geometry. A box
without a title keeps none; a changed title clears its old `title_lowres`. Reassignment also
clears `thresholds`, `min` and `max`, which belonged to the original reading. These are
ordinary theme settings, so the standard values and Per-Model Settings use the same storage
and override rules as the theme's other settings.

A theme that uses `ctx.phasePages` declares the pages in `init.lua` as the next paragraph says; the
work it leaves to `configure.lua` is done for it.

To offer the shared pages, declare `pages` in `init.lua` with the ids `preflight`, `inflight`,
`postflight`, `bar` and `keys`, alongside any pages the theme owns. Use the phase titles **Before
flight**, **In flight** and **Statistics**, **Info bar** for the bar page and **Keys** for the
key page, with literal i18n
markers for shipped themes as in `themes/default/init.lua`. The manifest selects the pages;
`configure.lua` must delegate them to `app/pages/settings/dashboard/fields_form.lua` as
`themes/default/configure.lua` does:

- Create a form with `FieldsForm.new(folder, phases)`, passing the theme's own folder with
  a trailing slash and a map such as `{ preflight = "preflight.lua", inflight = "inflight.lua",
  postflight = "postflight.lua" }`.
- Read `ctx.page.id` and use `form.owns(page)` to distinguish shared pages from the theme's
  own pages. Add `form.defaults(page, config, defaults)` to the defaults passed through
  `DashboardLib.getThemeConfig`, then call `form.load(page, config)` with the resolved values.
  Registering those defaults lets a model save discard values equal to the standard.
- Delegate rendering to `form.build(page, children, x, cursorY, w, config, dashboard)`,
  passing the radio's dashboard preferences for global key ownership, and save
  `form.save()` through `theme_settings_io.lua` in the current edit scope. The shared editor
  captures raw model values and submits changed scalars through the model changes store.
  The theme's own pages keep their controls and save values.

The shared form reads only the phase module needed for the open page. A boxes function is
called with a nil zone and a state containing `themeConfig`, so it must be able to enumerate
the same named boxes with those inputs. Rows use the box's own caption, then its default
entry's label, then Tile as a fallback.

The Info bar page holds `bar_buttons` (`"left"` or `"right"`) and `bar_slot1` to `bar_slot6`,
each one of `none`, `clock`, `battery_icon`, `battery_percent`, `battery_volts`, `link_bars` and
`link_value`, position 1 at the end away from the buttons. A key never stored, or holding a value
not in that list, takes its default (`left`; `battery_icon`, `clock`, `link_bars`, then `none`),
so a theme that takes fullscreen gets the default bar even without the page.

The Keys page binds PAGE >, PAGE <, MDL, SYS and TELE to the host actions defined in
`widgets/dashboard/keys.lua`: nothing, quick menu, suite tool, Flight Log and exit full
screen. The choices are stored as `theme_key_page_down`, `theme_key_page_up`, `theme_key_mdl`, `theme_key_sys`
and `theme_key_tele`, each `none`, `menu`, `suite_tool`, `flight_log` or `exit`. For a theme that declares
boxes the widget binds them; a theme that draws itself finds them in `state.themeConfig` and puts them into
`ctx.keys` itself, as the [actions](dashboard-views.md#what-follows-a-press) they stand for. Bindings start unbound. The radio-wide Keys page takes priority; rows for keys it
holds are greyed out and marked *(global)*, and become editable when that page sets the key
to Theme. Per-model theme bindings obey the same priority.

Since version 2 a theme that draws itself can offer actions of its own there, a view it brings for example. They stand behind
the suite's in each row and are stored under the same names:

```lua
local pages = ctx.phasePages({}, DEFAULTS, { { value = "link", label = "Link page" }, { value = "tools", label = "Own menu" } })
```

`value` is what is stored, a word that none of the suite's Keys pages stores; an entry without a `value` or a `label`, or with one of
theirs, is left out. The widget does not know these words: the theme binds them in its build, `ctx.keys.mdl = "openView:link"`
where `state.themeConfig.theme_key_mdl` is `"link"`. A theme made of boxes has no build of its own, so an action of its own
would do nothing there.

## A theme that takes fullscreen

By default fullscreen shows the widget's own [quick menu](../dashboard/quick-menu.md), whatever
the theme. A theme whose `init.lua` says `fullscreen = "theme"` is shown there itself instead,
built at the fullscreen size, and the quick menu and the battery picker open **over** it. In the
terms of [dashboard views](dashboard-views.md) the theme is the base layer under the view stack.
A theme without the key is not affected in any way: its zone, its fullscreen and every key are
exactly what they were.

The mode follows the theme's `init.lua`, not the module on screen: a phase whose module falls
back to the default theme's inside a theme that opted in is drawn full screen as well.

The build is the theme's own. A declarative theme is built by the engine from the same boxes as
in the zone, at the larger size, laid out below an info bar the widget draws across the top of
the screen: the place the radio's own top bar takes on a normal screen, which fullscreen hides.
The bar is drawn in the colour most of the theme's boxes are filled with (`bgcolor`; a box
without one counts as `WHITE`, a function is not counted; the radio's title bar colour where no
box has a literal fill), with dark text on `WHITE` and light text on anything else. It carries
the controls at one end and, from the other end inwards, the readings the pilot chooses on the
shared **Info bar** page (theme configuration keys `bar_buttons` and `bar_slot1` to
`bar_slot6`, described above); a reading that would reach the controls is left out, with every one after
it. A free-form theme's `build(zone, state, ctx)` receives the
fullscreen zone and a third argument, `ctx`, which it never receives in the zone. The render key
is the theme's, taken at the fullscreen size and under the same 2 Hz throttle as in the zone.

### `ctx`

One per widget, handed to every fullscreen build of the theme, and made new when the theme on
screen changes:

| | |
| --- | --- |
| `ctx.action(after)` | performs an action: `openView:<id>`, `closeView`, `done`, `exitFullscreen`, `openTool`, `openTool:<menuId>` or `none` (see [what follows a press](dashboard-views.md#what-follows-a-press)) |
| `ctx.page(name)` | what the widget's `"battery"`, `"link"`, `"status"` or `"telemetry"` page says, as data for a view of the theme's own; see [a theme that draws the pages itself](#a-theme-that-draws-the-pages-itself) |
| `ctx.keys` | a table the theme fills with actions for the keys, `exit`, `pageDown`, `pageUp`, `mdl`, `sys` and `tele`; see below |
| `ctx.condition(name)` | whether a named condition holds, from the list in [dashboard views](dashboard-views.md#conditions) |
| `ctx.entries()` | the quick menu's entries, as `fullscreen_menu.lua` returns them: the ones the pilot has put in it, in the pilot's order |
| `ctx.menu(children, entries)` | the quick menu's builder: appends the menu for `entries` (the menu's own when omitted) to `children`; a list handed in chooses and orders the menu's own entries by id and cannot bring a press of its own |
| `ctx.entry(id)` | the quick menu's record `id` — `erase_blackbox`, `inflight_tuning`, `battery_pick`, `tool`, `flight_log`, `battery_profile`, or a page of the suite by its id in `menu_targets.lua` — or `nil`, for such a page also where this radio or its firmware does not have it; whether or not the pilot has put it in the quick menu (`battery_profile` is never in the pilot's list: the quick menu draws it as a row of its own) |
| `ctx.list(name)` | the records of a named menu, in its order: `"quick"` is the quick menu as the pilot has arranged it on *Settings* → *Dashboard* → *Quick Settings*; any other name gives an empty list |
| `ctx.visible(entry)` | whether the entry is offered now — the test the quick menu makes before drawing the row |
| `ctx.run(entry, option, after)` | the entry's work, or `option`'s when one is given, and then what follows it — the menu's own record and option of that id, whatever table is handed in; `after` replaces the entry's own follow-up, `nil` keeps it |
| `ctx.status(id)` | what became of the last `ctx.run` of that entry in this visit to fullscreen: `nil`, `"busy"`, `"ok"` or `"failed"` |
| `ctx.info(entry)` | what the entry knows about the state it acts on, read now: `{ used, total }` of the blackbox for `erase_blackbox`, `nil` for the others |

### A button that is held, and a tap beside a small one

EdgeTX drops the click of a button that is held longer than 400 ms, unless the button has a `longpress`. The widget
therefore gives every `button` with a `press` in a fullscreen tree, a theme's own views included, a `longpress` that does
what `press` does. A theme that wants something else there sets `longpress` itself, and that one stays.

A small button can take a tap beside it as well: give it `name = "wide"`, in the root list of the tree and with `x`,
`y`, `w` and `h` as numbers, without `pos`, `size`, `visible` or `active`. A short tap that meets no button and lies within an eighteenth of the screen's height of it,
across and down, then runs its `press`; between two, the nearer one. A tap on another button stays that button's; something drawn over it that is no button does
not keep a short tap away, only a held one.

A finger held beside it, longer than 250 ms, does the same as it is lifted, unless it slid away, another view opened
meanwhile or it came down in the first four passes of the screen: such a finger lay there before the screen was built. EdgeTX names the place of a held finger from the corner of the object it met, though, not of the screen. So it
is answered only where no other `box` or `rectangle` of the tree could have such a place: a background that begins at 0,0
is in nobody's way, a card of 200 by 100 elsewhere takes the first 200 by 100 pixels of the screen out. One without its
place and size as numbers takes out all of it, and so does a `circle`.

### The theme draws, the widget acts

A theme may draw the quick menu's entries itself — all of them in its own layout, or a few of
them among its own controls — and the widget still does what they do. Take the records with
`ctx.list("quick")` or `ctx.entry(id)`, draw a row for each one `ctx.visible` offers, and give
its button a press that calls `ctx.run(entry)`, or `ctx.run(entry, option)` for one of the
options of a `choice` (`entry.options()` lists them as they stand now; see
[quick menu](../dashboard/quick-menu.md#for-contributors) for the fields). The work and the
action that follows it are the widget's, in one place, so a theme's ERASE BLACKBOX sends what
the quick menu's sends. A theme adds no entry of its own, and changes none: `ctx.run` looks
the entry up again by its `id` among the menu's records and the option by its `id` among that
record's options as they stand now (NO BATTERY by `none`, the picker's close by being the
entry's `close`), and runs those — never a `press` out of the table it was handed. An entry or
an option the menu does not have is refused, and so is an entry the menu does not offer now
(`ctx.visible` would answer false for it) -- except the picks and the close of an entry that
names a `view`, which the battery picker and the battery profile page run whatever the state; a
battery profile's own press queues nothing while the model is armed. `ctx.visible` and `ctx.info` answer for the menu's
record of that id as well, and a list handed to `ctx.menu` draws the menu's records of the ids
it names, in its order, and nothing else but the BATTERY PROFILE row the menu always draws.

What a theme can show beside an entry is read on each build:

- **State** — whether it is offered (`ctx.visible`), which profile is in force (the option's
  `current`), how full the blackbox is (`ctx.info`).
- **Outcome** — `ctx.status(id)`, for work that talks to the flight controller: `"busy"` once
  its messages are queued, `"ok"` once the last of them has been answered, `"failed"` if any of
  them was given up (out of retries, timed out, or dropped by a clear of the queue). A new
  outcome rebuilds the screen. Work that sends nothing has none, and the quick menu's own
  buttons never set one — the quick menu closes at once and shows none. The widget's battery
  profile page does set one for each profile pressed, and shows it in its foot line.

The outcome belongs to the visit to fullscreen it was started in, and lapses with the stack:
on `done`, on `exitFullscreen`, on leaving fullscreen and on a reconnect, and when another
theme is selected. ERASE BLACKBOX is followed by `done`, so a theme that
wants to show how it went runs it with an `after` of its own, `ctx.run(entry, nil,
"none")`, and closes the surface itself. A battery profile is followed by `none`, so the surface
that ran it stays up and can show its outcome. A message that is dropped without being answered or
reported — the queue drops one that carries no simulator reply while it runs in the simulator —
leaves the outcome at `"busy"`.

A control is a node with a `press` that calls `ctx.action`, for example
`{ type = "button", x = ..., y = ..., w = 44, h = 44, press = function() ctx.action("openView:menu") end }`.
A press does its own work and then names what follows, the same way the quick menu's entries
do. Draw a glyph or a label over a button as `label` or `line` nodes, not as a `rectangle`: a
rectangle built in fullscreen takes the press and hands it to its parent, so it swallows every
press that lands on it. That same hand-over is what lets a picture made of rectangles take a press
of its own: build it as the button's `children`, and a press on any of them reaches the button.
The children are placed against the button's content area, inside the button's padding and its
2 px frame, so they have to be drawn that far up and to the left to sit where the button starts --
Urban's battery gauge does so (`themes/urban/layout.lua`, `L.gauge`).

### The controls, and what a theme owes

**The theme decides which controls it shows and what they do, including whether one leaves
fullscreen.** Two duties come with that:

- **A way into the quick menu.** It is where ERASE BLACKBOX, BATTERY and the battery profiles
  are; the page keys reach it on a radio that has them, but a touch radio needs a control.
- **A way out of fullscreen** — a control with `exitFullscreen`, or RTN bound to it with
  `ctx.keys.exit = "exitFullscreen"` (every radio has RTN) — or the author's decision to rely on
  a long press on RTN, which always leaves fullscreen in the firmware.

A fullscreen tree that binds **no press anywhere** gets the widget's own two controls, appended
after the theme's nodes so they lie above them: a menu glyph that opens the quick menu over the
theme, and an X, where the quick menu's X is, that leaves fullscreen. A declarative theme always
gets them, since a box cannot take a tap. A theme that binds even one press gets neither, and
owes both duties itself.

`bin/themes/validate.lua` checks a theme folder for both duties offline, fires every press, and
refuses a `rectangle` drawn over a pressable node and an action the widget does not know, in a
press or in `ctx.keys`; see `bin/themes/README.md`. A press that opens the menu is the menu
access it looks for. A press with `exitFullscreen` or `ctx.keys.exit = "exitFullscreen"` is a way
out; a theme that relies on a long press on RTN instead declares it with
`fullscreenExit = "longRtn"` in its `init.lua`.

### Keys

In this mode the widget answers six keys (a theme without the key answers none, as before).
The pilot's radio-wide choices on *Settings → Dashboard →*
[*Keys*](../pages/settings/dashboard/keys.md) come first: a key not left on **Theme** there does
the chosen action whatever the theme binds, with a view on top as well. As it comes, SYS opens
the suite tool, and TELE and both page keys the quick menu that way, so a theme's
`ctx.keys.pageDown`, `ctx.keys.pageUp`, `ctx.keys.sys` and `ctx.keys.tele` act only once the
pilot has put those keys on **Theme**. On **Theme**, the host reads `ctx.keys[key]`
first, then `init.keys[key]` if the build supplies no binding. With the theme base showing and
no view on top, an unbound key on **Theme** is consumed and does nothing, PAGE down/up included.
Without a theme base, keys on **Theme** return false and reach LVGL as before.
`"none"` is an explicit binding and stops
resolution. The table is what a key on **Theme** does:

| Key | With a view on top | With the theme showing |
| --- | --- | --- |
| PAGE down, PAGE up | the quick menu on top: close it; any other view: open the menu over it | `ctx.keys.pageDown` / `ctx.keys.pageUp`, then `init.keys` for that key, else nothing |
| RTN, short | the view's `back` — the picker: its close box; the battery profile page: its back box, back to the menu; the menu: close it | `ctx.keys.exit`, then `init.keys.exit`, else nothing |
| RTN, long | leaves fullscreen, in the firmware | leaves fullscreen, in the firmware |
| MDL, SYS, TELE, short | nothing, unless bound to the view on top (see below) | `ctx.keys.mdl` / `ctx.keys.sys` / `ctx.keys.tele`, then `init.keys` for that key, else nothing |

A key bound to `openView:<id>`, RTN aside, closes that view again while it is on top, rather
than doing what the first column says: pressed twice, it opens the view and closes it.

The keys are not answered while the in-flight tuning surface or the suite tool is up. On the
connect splash `ctx.keys` is still empty until the theme has built; radio-wide choices and
manifest bindings to the host's actions and views already act. A manifest binding to one of the
theme's own views acts once the connection is ready: the theme's views are registered then, and
before it the host refuses to open a view it does not have. With the theme base showing and no
view on top, an unbound
Theme key does not open the quick menu as a fallback.

MDL, SYS and TELE open the radio's own menus everywhere but in a widget's fullscreen, where the
widget gets them and the radio opens nothing. On **Theme** and unbound they do nothing there; as
the radio comes, SYS, TELE and the page keys are not on Theme (see above). Not
every radio has them, so a binding is a shortcut, never the only way to something: the menu
access and the way out a theme owes are a press, the page keys or RTN.

```lua
ctx.keys.tele = "openView:link"    -- a view the theme registers
ctx.keys.mdl = "openView:menu"
```

### What the pilot sees

The quick menu's X, and every entry that used to leave fullscreen, now close the menu and put
the theme back. The battery picker's packs, NO BATTERY and its X do the same. Only a control
that says `exitFullscreen` — the widget's own X on the theme, or one of the theme's — a short
press on RTN where the theme bound `ctx.keys.exit` to it, and a long press on RTN leave fullscreen.

### EdgeTX's menu button in App mode

In the screen layout *App mode* EdgeTX draws its own menu button over the top left corner of the widget: 45 x 45 pixels, on
an 800x480 screen 62 x 62. It is there in the zone only, not in full screen. EdgeTX does not tell a script of it, but
`lvgl.isAppMode()` says whether the layout is that one. A theme that draws itself and has something in this corner asks it
in `build` where it gets no `ctx`, and starts beside the button, as the headers of Deck, Grid and Urban do
(`lib/app_mode.lua`). A copy of one of the three made from now on does so as well.

## Views of a theme's own

A free-form theme may list views in its `init.lua`. Each is a module in the theme's folder that
draws a whole fullscreen surface, opened over whatever fullscreen shows — the theme, where it
takes fullscreen, or the quick menu — the way the menu and the battery picker are
([dashboard views](dashboard-views.md)):

```lua
views = {
  { id = "link",         module = "link.lua" },            -- a view of the theme's own
  { id = "menu",         module = "menu.lua" },            -- the quick menu, drawn by the theme
  { id = "battery_pick", module = "picker.lua" },          -- the battery picker, drawn by the theme
  { id = "battery_profile", module = "profiles.lua" },     -- the battery profile page, drawn by the theme
},
```

| Key | What it says |
| --- | --- |
| `id` | The view's name. An id the widget already has — `menu`, `battery_pick`, `battery_profile` — replaces that view's **look** and nothing else; any other id is a view of the theme's own. A repeated id counts once. |
| `module` | The file that draws it, relative to the theme folder. |
| `openWhen` | Optional. What opens the view on its own: the name of a condition, a switch position (`{ switch = "SA", pos = "up" }`, `{ switch = "L01" }`), a switch the theme's own settings name (`{ switch = { pref = "<key>", default = "SA" }, pos = "down" }`), or a function of the state. See [what else a theme's view may open on](dashboard-views.md#what-else-a-themes-view-may-open-on); the view opens when it rises, [not while it holds](dashboard-views.md#views-that-open-themselves). Ignored where the id replaces a look. |
| `where` | Optional. `"fullscreen"` (the default), `"zone"` for a view that takes the widget zone instead ([zone views](dashboard-views.md#zone-views)), or `"both"`. |

The quick menu, the picker and the battery profile page are meant to look the same on every theme, and
no shipped theme replaces them; a look of a theme's own stays possible and is the exception.

The list is read on the first fullscreen pass after the theme on screen has changed, with the
`fullscreen` key and for the same reason, and only where the phase module on screen is
free-form: a declarative phase draws no view. The module is loaded the first time its view is
built, through the loader that loads the rest of the theme — from the theme's own folder, a
user theme from source — so registering a view costs nothing until it is opened, and a module
that fails to load, or whose `build` raises, is not asked for again (a replaced look falls back
to the widget's own; a view of the theme's own is closed and refused), with one log line. A
`build` the radio stops at its instruction limit is not a raise here: it is tried again, and after
three stops in a row the view shows *Dashboard error* until the theme is reloaded. A view of the previous theme's that is still open
when the theme changes is closed.

A theme's view module has `build(children, zone, state, ctx)` — it appends the whole tree to
`children`, at the fullscreen zone, and gets the same `ctx` as the theme's fullscreen build — and
optionally `renderKey(zone, state)`, appended to the view's key so that the view is rebuilt when
it changes, and `sources(zone, state)`, the readings it needs beyond the phase module's, resolved
only while it is on top ([`sources`](#sources-telemetry-no-box-of-yours-names)). A view of the
theme's own may have `back(ctx)`, what a short press on RTN does while
it is on top; without one RTN closes it (`closeView`). A view opens with `ctx.action("openView:<id>")`.

**A replaced look is the look only.** What the menu or the picker offers, when it opens, what RTN
does on it and what follows each press stay the widget's: draw the records through `ctx` and run
them with `ctx.run` ([the theme draws, the widget acts](#the-theme-draws-the-widget-acts)). For the
picker that is `ctx.entry("battery_pick")`: `entry.options()` are the packs and *NO BATTERY*,
each run with `ctx.run(entry, option)`, and `ctx.run(entry, entry.close)` is its close — the
theme never writes the pick or the prompt's state itself. RTN on it is the widget picker's own
close. A theme that replaces the picker's look owes it a way out, as the widget's picker has.
For the battery profile page it is `ctx.entry("battery_profile")`: `entry.options()` are the
profiles, each with its capacity as `label` and, where the flight controller reports them, its
cell count and warning voltage as `detail`, and each is run with `ctx.run(entry, option, "none")`
so the page stays up and `ctx.status("battery_profile")` can be shown on it. While the model is
armed the options are drawn without a press and `entry.armedNote` says why. Its way back to the
menu is `ctx.action("closeView")`, its way out `ctx.action("done")`; RTN on it is the widget
page's own back.

`bin/themes/validate.lua` checks the `views` of any theme, whether it takes fullscreen or not:
every module is built — a fullscreen view with a recording `ctx` whose presses are fired, a zone
view without one — and it is red on a zone view that binds a press, an `openWhen` that names a
condition, a switch or a setting the widget or the theme does not have, and a condition function
that raises or costs more than 35 instructions a call. A setting counts as the theme's where its
settings page names it — the `configure` module or a theme file that module loads. A number where
a switch name goes is a stored switch position, and a setting's `default` may be `0`, "no
switch", for a view that opens on a switch only once the pilot has picked one. A theme that
builds its own node list is also built in each flight phase, with the facts that can be missing on a radio
and without them, and is red where the module or one of its getters raises. See its
[README](../../bin/themes/README.md#a-themes-views).

### The views in detail

Every theme can open four views the widget brings, whatever the theme is made of:

| Action | The view |
| --- | --- |
| `openView:detail_battery` | The battery profile in force with its cells and its capacity, and the name of the pack the pilot picked where it belongs to that profile, shortened where it is too long for the title's line; the cell voltage on a scale of the flight controller's limits, the battery with its level, the cell count and the capacity used of the profile's, the pack voltage, the lowest cell voltage of the flight and the reserve. |
| `openView:detail_link` | Both directions of the ELRS link: link quality, signal, signal-to-noise ratio, air rate and transmit power. |
| `openView:detail_status` | The arm state and what stands in its way, governor, throttle and speed controller, and what happened last. |
| `openView:detail_telemetry` | Up to twelve readings as tiles, each with the lowest and the highest of the flight where the suite keeps them. |

A theme that draws itself opens one with `ctx.action("openView:detail_battery")`. A theme made of boxes has no
press of its own and names it in its manifest, `keys = { mdl = "openView:detail_battery" }`; the same key closes the view
again. Both need `fullscreen = "theme"`. As the radio comes, MDL is the only key left to the theme. The views only show,
so they open while the model is armed as well. They are there once the connection is ready, and not while
the link is lost in flight. In a theme that brings no
views of its own nothing is loaded for them before one is opened.

**On a suite from before the contract** the action is refused with a line in the log and `look` is not read. A theme that
shows a button for one of the views and wants to run there as well draws it only where it has been handed
[`suite`](#what-a-themes-files-are-handed-suite).

**The look.** Without a word from the theme the views stand in the suite's colours for `state.scheme`. A theme that wants its
own names a file, `look = "look.lua"`, which returns a function:

```lua
local page, text = lcd.RGB(26, 18, 10), lcd.RGB(255, 243, 220)

return function(state)
  return {
    colors = { page = page, text = text },
    textStep = 1,
    telemetry = { "voltage", "current", "rpm", "esc_temp" },
  }
end
```

| Field | What it says |
| --- | --- |
| `colors` | Colours as `lcd.RGB` gives them. `page` is the ground, `text` the figures, `label` the words beside them, `line` the outlines and the X of the close box, `track` the empty part of a bar and the ground of a tile's lowest and highest value, `mark` the limits on it and the units, `ok`, `warning` and `error` the three verdicts. For the battery: `full`, `notFull` (a pack that was not full when it was plugged in), `low` and `critical` are its fills, `empty` its empty part, and `ink` the percentage that stands across all of them. |
| `textStep` | `-1`, `0` or `1`: the text one size smaller, as the suite picks it for the screen, or one size larger. |
| `spacing` | `0.5` to `1.5`, times the suite's distances. With `textStep = 1` they are not widened. The close box keeps its size, it is made for a finger. |
| `telemetry` | One to twelve readings for the tiles, by their `id` in `widgets/dashboard/theme_views/readings.lua`. Without it: voltage, cell voltage, current, capacity used, level, headspeed, the temperatures of the speed controller and the flight controller, BEC voltage, throttle, power and link quality. |
| `units` | Since version 2. `false` leaves the units off the tiles. |
| `tempColors` | Since version 2. `"standard"` colours the temperatures of the speed controller from 90 °C on as a warning and from 110 °C on as an error, those of the flight controller from 75 and 90 °C on; `"early"` ten degrees sooner. Without it they stand in the text's colour. |

The function is asked each time a view is built, so it can answer for `state.scheme`; the tiles are taken once, when the
telemetry view is first opened, and stand until the widget loads the theme again, as it does for a
phase with a module of its own. What is missing or wrong is the suite's, item by item. A look that raises or answers no table is not used,
with one line in the log. The battery turns at `state.fuelLevels`. Which parts a view has and where they stand is not the
theme's to choose.

**A theme's own view under one of these names** stays that theme's, with its `openWhen`: the widget adds only a name the
theme's `views` do not use. A theme that has such views under other names, as Deck, Grid and Urban do, says how they
start: with `details = "deck_"` the view `deck_battery` answers for `detail_battery` too, and so on; one it does not have
is the widget's.

`bin/themes/validate.lua` asks the look for both schemes and every phase, builds the four views with it, and is red on a colour, a size or
a reading that is wrong, on a text or a line that cannot be seen on its ground, on `details` that fits no view, and on a key bound to an action the widget does not know. It names
each text that stands at less than 4.5 : 1 on its ground, and lines at less than 3 : 1. `bin/themes/fixtures/own-look` is a small theme with all of it.

#### A theme that draws the pages itself

A theme that wants another picture than the look can give takes the readings and the words from the widget and draws the page
itself: a [view of its own](#views-of-a-themes-own) under the page's name, whose build asks `ctx.page`:

```lua
-- init.lua:  views = { { id = "detail_battery", module = "battery.lua" } }
local M = {}

function M.build(children, zone, state, ctx)
  local page = ctx.page("battery")
  if page == nil then return children end
  local capacity, used = page.by.capacity, page.by.used
  children[1] = { type = "label", x = 8, y = 8, w = zone.w - 16, h = 40, text = page.title }
  children[2] = { type = "label", x = 8, y = 56, w = zone.w - 16, h = 40,
    text = function() return used.value() .. " / " .. capacity.value() .. " " .. capacity.unit end }
  return children
end

return M
```

`page.title` is the page's name, `page.rows` its readings in order, `page.by` the same readings by their `id`. A reading has

| Field | What it is |
| --- | --- |
| `id`, `label`, `unit` | Its name, its word in the package's language, and its unit, `""` without one. |
| `sample` | A text about as wide as the reading gets, to choose a font by. |
| `value()` | The reading as text, without its unit; `-` while there is none, also where the model has no such sensor. The throttle is a word while the model is disarmed, so its text carries the per cent sign itself. |
| `number()` | The same as a number, `nil` where it is none. |
| `percent()` | How far a bar for it is filled, 0 to 100, `nil` while there is no reading. The field is missing where a bar says nothing. `warning` and `error` are the places of the two limits on that bar, where there are any. |
| `level()` | The suite's verdict: `"ok"`, `"warning"` or `"error"`, `nil` without one. The field is missing where the suite gives none. The battery's `level` is a warning as well while `state.packNotFull` says the pack was not full when it was plugged in, as the suite's own battery is orange then. |
| `lowest()`, `highest()` | Of the flight, as `value()`; missing where they are not kept. |

| Page | Its readings |
| --- | --- |
| `battery` | `level`, `profile`, `pack` (the name of the picked pack, where it belongs to that profile), `cells`, `capacity` (of the profile; the words *no capacity set* where there is none), `used` (its bar is the part of the capacity), `cell_voltage`, `voltage`, the flight controller's limits `cell_critical`, `cell_low` and `cell_full`, and `reserve`. |
| `link` | `rate`, `rq`, `tq`, `rss1`, `rss2` (with a second antenna), `trss`, `snr`, `power`, and `rq_min`, the lowest link quality of the flight. `rq` is `-` where the radio has a signal strength and no quality (`state.lqSource`). |
| `status` | `model`, `arm`, `arming` (every reason in the way of arming, one by one from its `list()`), `governor`, `throttle` and `esc`. Until the arm state has been read, `arm` and `throttle` are `-`. `arming` says each reason that was read, and that there is none only when the reasons and the arm state were both read; else it is `-`. While the model is armed it is empty, and without a link it says that no flight controller is connected. `page.events(i)` answers the time, the words and the level of the `i`-th last event, nothing where there is none. |
| `telemetry` | The tiles, by their `id` in `widgets/dashboard/theme_views/readings.lua`: those the theme's look names under `telemetry`, else the standard twelve. |

Call `ctx.page` in the build and use the functions in the tree. They make a text only when the reading has changed, and are asked
only while the view is on screen; what a view puts together out of two of them, as above, is put together at each call. Everything else is the widget's: the telemetry the page needs beyond the theme's is read while the view is
open, and the view is built again when something the page took once has changed, such as the battery profile. Before the view is
opened nothing of it is loaded.

**The first time a page is asked for after the theme was loaded, its code is read and the build ends there; the next pass begins it
again.** `ctx.page` raises for that, so a build must not count how often it runs, and need not catch anything: one that does is built
again all the same. Reading the code and building in one pass is more than some views have room for.

Since version 2 a view with `where = "zone"` or `"both"` can ask for a page in the widget as well: a theme that says
`contract = 2` in its `init.lua` is handed a `ctx` there that has `page` and nothing else. So `ctx` alone does not say full
screen there, `ctx.action` does. The view's own `sources` are read in full screen only, as before. A theme that says less gets no `ctx` in the widget, as before.

**`ctx.page` works only in the build of one of the theme's `views`, not in the scene under them, because the scene is built in the pass
that begins a flight, which has no room for it.** There, and for another name, it answers `nil` with a line in the log.
What a scene shows of the battery it takes from [`state`](#facts-on-state-that-are-not-a-box-source): `state.batteryProfile`, `state.battery_config`, `state.consumedMah`.

A suite from before this has no `ctx.page`; a theme that runs there as well asks for it first.
`bin/themes/validate.lua` builds such a view with the real page and is red on a name there is no page of. `bin/themes/fixtures/own-pages` is a small
theme that draws all four.

## The battery prompt

With *Write a flight log* on (the [Flight Log](../pages/tools/flight_log.md) page,
*Settings*), the widget offers the pilot's battery registry once per connection — in fullscreen,
because a widget zone receives no touch and Lua can leave fullscreen but not enter it. The
picker is the widget's for every theme that does not register a look for it, so its way out is
always there; a free-form theme may draw it instead ([views of a theme's
own](#views-of-a-themes-own)), and what a pick does stays the widget's either way. A theme may
read what the prompt knows, and anything on the radio may drive it.

### `state.batteryPick`

A table from the widget's first pass on, replaced rather than emptied on a reconnect, so a
closure may index it without guarding. A theme reads it and never writes it.

| Field | |
| --- | --- |
| `loaded` | the registry has been read for this connection |
| `pending` | the flight log is on, this model has packs, and this connection the pilot has neither picked nor closed it and the model has not been armed |
| `candidates` | the registry entries for this model: `id`, `name`, `cap`, `cells`, `profile`, `cycles`, `last`, plus `targetProfile` |
| `selectedId`, `selectedName` | the pack picked this connection, else the one stored for the model, else `nil` |
| `boardProfile` | the battery profile the flight controller reported on connecting, 0-based; `nil` until it has answered, and again after any profile write, which is not confirmed |
| `dismissed` | the pilot closed the picker without picking, this connection |
| `applied` | what became of the profile write: `nil`, `"queued"`, `"skipped"` or `"refused:<why>"` |

`targetProfile` is 0-based like `boardProfile`, and is `nil` where the pack names a profile outside
1-6, or names none and none can be derived for it: no board profile matches it, more than one does
([the rules](../pages/tools/flight_log.md#the-battery-profile)), or the board's battery
configuration was not there when the registry was read. With *Set the pack's battery profile* on it
is resolved again for the picked pack when the pick is applied. The BatP telemetry sensor is
1-based and is a different number; do not mix the two.

### `rfsuite.batteryPick`

Three actions for anything on the radio that is not the picker itself — a theme, or another
widget:

| | |
| --- | --- |
| `rfsuite.batteryPick.select(id)` | record a pick; `nil` is *no battery* |
| `rfsuite.batteryPick.dismiss()` | close the prompt for this connection |
| `rfsuite.batteryPick.open()` | put the picker on screen: at once while the widget is fullscreen, otherwise the next time fullscreen is entered — unless the model is armed by then or has flown since the call, or the link has been re-established |

They are bound to the dashboard widget that published them last, and they record rather than
perform, exactly as a press does.

## Checklist for a theme shipped in this repository

1. `src/rfsuite/widgets/dashboard/themes/<folder>/` with `init.lua`, the three phase modules
   and `icon.png`.
2. A row in `app/pages/settings/dashboard/theme_index.lua`, or the theme is missing on a radio
   without directory enumeration.
3. `configure.lua` as a factory, or no `configure` key at all.
4. For a theme shipped from this repository, route every string a pilot reads through i18n. Box
   titles take the `@i18n(key)@` form and the packager replaces the marker while building each locale.
   The short `title_lowres` a box shows on zones up to 480 px wide takes the same form. A gauge arc
   with `arcmax` labels its maximum with the translated `Max: <value>` when `maxprefix` is not set;
   a `maxprefix` is drawn as written, in front of the value, so a shipped theme leaves it out.
   An installed archive contains only `i18n/init.lua`, not the locale bundles, so a theme copied
   into `RFSUITE/user` cannot resolve a new marker at runtime. User themes use plain text for box
   and page titles. Governor threshold values use the internal names documented in
   [User themes](../dashboard/user-themes.md), which remain stable across radio languages.
5. A budget row. `bin/accounting/measure.lua` prices every shipped theme — its worst pass and
   one full sweep of the tree it leaves standing — and every box type the shipped themes
   declare. A theme or a box type with no row in `budgets.lua` fails `--check`, which is what
   makes a new theme ship its cost with the pull request that adds it. See
   `bin/accounting/README.md`.
6. The documentation: this page for a change to the contract, `docs/dashboard/` for what a pilot
   sees, and a release note under `release-notes/` (see `release-notes/README.md`).

## Related

- [User themes](../dashboard/user-themes.md) — copying and editing a theme on the card, box
  styling, named colours and threshold lists.
- [Dashboard widget](../dashboard/README.md) — the pilot-facing side of the widget.
- [GEMINI.md](../../GEMINI.md) — the code conventions, and the reactive-closure rule in full.

*Documented against RFSuite 0.1.7.*
