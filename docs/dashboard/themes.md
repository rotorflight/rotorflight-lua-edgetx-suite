---
title: Dashboard themes
sidebar_label: Themes
---

# Dashboard themes

A theme decides what the *RFSuite* dashboard widget draws. The suite ships thirteen of them, and
every theme draws three screens: one before the flight, one in flight and one after it. This page
shows each shipped theme on them, and says how to choose one.

## Choosing a theme

*System* → *Settings* → *Dashboard* → *Theme*. The theme chosen there is the one every model
shows. A different theme for the inflight or the postflight screen alone, and a theme of a
model's own, are switched on on the same page; [Theme](../pages/settings/dashboard/theme.md)
describes every row of it. A model's own theme and its model-specific settings stay on the
post-flight screen after the battery is unplugged, until the next flight controller connects.
The retained settings also apply when the model customizes the radio's selected theme. When a
flight controller connects, the theme is chosen once it has identified itself, so a model with a
theme of its own goes straight back to it; one that does not identify itself gets the radio's
theme. Where no post-flight screen is standing — the radio switched on with the model, say — the
switch to a model's own theme happens while the connecting screen is still up, so the first screen
the pilot sees after it is already the model's.

A theme's own settings, such as the voltage range its gauges span, are under
*System* → *Settings* → *Dashboard* → *Settings*, one tile per theme
([Settings](../pages/settings/dashboard/settings.md)).

## What every theme has in common

- **The screen follows the flight, not a switch.** The widget shows the preflight screen until
  the model is armed and flying — the governor active or the throttle above its threshold — then
  the inflight screen, and after disarming the postflight screen with the numbers of the flight that
  just ended. The postflight screen waits for the work that starts at the landing, the flight log
  entry among it, usually a second or two; the telemetry reading waits one moment while that entry is
  written, so the two do not load the same widget call. A model armed on the bench that never spools up goes back to the preflight screen
  and shows no postflight screen, because there was no flight. The exact rules are in
  [developer/dashboard-themes.md](../developer/dashboard-themes.md#what-puts-the-widget-into-each-phase).
- **Before the first screen, a connecting screen.** Until the flight controller answers, battery
  and link telemetry have arrived and the suite has finished its connection tasks, every theme shows
  *Connecting FBL...* with a line saying what it is still waiting for, in place of its preflight
  screen. The line changes without the screen being rebuilt, on this screen and on the standby screen.
  After an install or an update the suite first prepares its files, and nothing connects until that is
  done: this screen then reads *Preparing suite* over a progress bar, and the standby screen shows the
  same bar in its footer. After that it asks for the restart.
- **The same screen where the link is lost in flight.** It stands until the link is back and the
  dashboard is ready again, and the flight goes on in the background: the summary at the landing has
  its time, and the highest and lowest values read before the loss and behind it. A theme of a pilot's own can keep its in-flight page and show the lost link there
  ([for theme authors](../developer/dashboard-themes.md#a-link-lost-in-flight)); none of the themes that come with the suite does.
- **The PID and rate profile show no number until the flight controller has sent them.** Their
  tiles read `--` (`-` on Urban and Grid) after a connect until the profile sensors answer,
  as the battery profile already does, rather than showing profile 1 meanwhile.
- **A total time carries an "h".** Wherever a theme shows the model's total flight time, it reads
  hours and minutes followed by "h": 12:34 h is 12 hours 34 minutes, 0:05 h five minutes. The time
  tile of Default, @AERC, @AERC Nitro, @Kevd, @RT-RC and @RT-RC Nitro draws a total too wide for it,
  as in a half-width screen layout, one font size smaller. A flight's own time reads minutes and
  seconds, 12:34, and hours and minutes only once that flight reaches an hour.

When local SmartFuel cannot determine the cell count because the maximum cell voltage is
missing or invalid, current fuel and estimated consumption become unavailable. The dashboard
stops using the previous estimate or falling back to an older sensor reading. Valid historical
flight statistics are retained. See [SmartFuel](../pages/setup/power/smartfuel.md) for recovery
and the distinction between local and flight-controller estimates.

### Automatic voltage bounds

Unless the theme has saved voltage bounds, the dashboard scales its voltage range to the
battery cell count and the flight controller's minimum and maximum cell voltages. A cell
count from telemetry takes priority, except a count of one at the voltage of a larger pack (see
below). The configured cell count comes next. If neither is
available, the dashboard asks the flight controller for the count it detected, and until that is
there estimates it from the pack voltage and maximum cell voltage, including when the controller
supplies its cell limits in centivolts. Saved voltage bounds keep their configured range.

After a connect the battery can be reported before the pack voltage or the cell count is. While
no cell count is known yet and no voltage bounds are saved, the dashboard waits for one, for up to
five seconds, with *Dashboard startup is pending* on the standby, so that its gauges first
appear on the pack's range rather than on the default range and are drawn again a moment later.
A model that has reported no cell count and no pack voltage since the widget was loaded gets its
dashboard on the default range once those five seconds are over.

A count estimated from the pack voltage can be one cell short: a part-charged 6S pack at a
4.3 V maximum cell voltage reads as 5 cells. So an estimate only stands until a usable count of the
flight controller has been read, as a rule right after the connect: the gauges, the low-voltage alert
and *Pack Not Full* then go by that. An answer that does not fit the voltage, such as one cell for a 12S pack, leaves the
estimate in use and is asked for again, and *Pack Not Full* says nothing on an estimate. The dashboard sees a pack change by its voltage. While a tool from the
radio's own menu is open the radio does not run the dashboard, so with a backup supply, *Cell count* 0 and no
cell count sensor, a pack changed in that time keeps the last pack's count as long as that fits its voltage: a 7S
at 3.85 V per cell behind a 6S stays 6S, and the alert comes too late. A count that comes after the dashboard
has opened can draw it once more. A model that is armed before the count is there flies on the estimate, and its pack is not
judged by *Pack Not Full* on that connection.

The flight controller takes the lowest count that fits the voltage, by the *Min* and *Max cell voltage*
of the [Battery page](../pages/setup/power/battery.md). A pack that is nearly empty when it is plugged
in still counts too few: 6S and 12S below about 3.6 V per cell, 8S below about 3.8 V.

A 4S to 8S or 10S charged above *Max cell voltage* counts one or two cells too many: 6S at 4.35 V per
cell reads as 7S with the default 4.30 V. The alert then comes far too early, at about 4.1 V per cell in
this example, and *Pack Not Full* warns of a full pack. It knows no 9S and no 11S: a full one reads as
10S or 12S, with the same two effects, and one at about 3.8 V (9S) or 3.9 V (11S) per cell and below as
8S or 10S, with the alert too late. Where no count fits, it reports one cell: at the default voltages for
every pack above 51.6 V, so a charged 13S or 14S and a 12S at 4.35 V per cell, and for a 2S or 3S charged
above 4.30 V. No cell can have that voltage, so the dashboard does not take it, from the cell count sensor
either, and estimates the count. That is right for a charged pack; a part-used 14S comes out as 13S or
12S. For all such packs set *Cell count* on the Battery page.

With *Cell count* 0 the dashboard shows the count it works with after a pack has been plugged in, so that a
wrong one is noticed: *6S detected*, a line at the lower edge of the widget, over any theme, for ten seconds
from when it is drawn. Where the flight controller reports one cell for a pack of more, the line says *about 14S,
estimated*. It comes once per pack and connection: with every connect, also with the
same pack, and for a pack changed with the link up, once the voltage has been gone for two seconds. A count that
changes is shown again. It waits until the flight controller's count is there and shows
none if the flight controller does not answer. Arming ends it, and it does not come back on that connection unless
the pack is changed.

In the same place the dashboard says *This theme is written for a newer RFSuite. Some of it may not work.* where that is so, in a
very small widget *Theme for a newer RFSuite*. The theme is shown all the same. The line comes once for each such theme while the
radio is on, for ten seconds, behind the lines about the cell count, and only while the model is known to be disarmed. It is not
shown in full screen.

Where the count is in doubt at the connect, the dashboard says so before the flight instead: *Cell count unclear, please check
the battery settings*, a line in the same place. It comes when *Cell count*
is 0 and the voltage at the connect is a little above what a pack with fewer cells may have by *Max cell
voltage*, up to 0.2 V per cell above it and never above 4.40 V. Such a pack is a part-used one with the
detected count or a full one with fewer cells. At the default 4.30 V these are, but for packs near *Min
cell voltage*:

| Pack | Voltage per cell at the connect |
| --- | --- |
| 4S to 8S and 10S charged above 4.30 V | 4.31 to 4.40 V |
| 5S and 10S | 3.45 to 3.52 V |
| 6S and 12S | 3.59 to 3.66 V |
| 7S | 3.69 to 3.77 V |
| 8S | 3.77 to 3.85 V, so at storage voltage |
| 9S (read as 10S) | 3.83 to 3.91 V |
| 11S (read as 12S) | 3.91 to 4.00 V |

A charged 6S at 4.20 V per cell does not get it. The last count read without doubt, if it was not above 8, is
not doubted on a later connect with the same flight controller and *Max cell voltage*: an 8S at storage
voltage gets no notice after a full 8S, only its count. A 6S at 4.35 V flown after a full 7S gets none either, and
is shown as *7S detected*.

The notice goes when the model is armed, and does not come back on that connection; it also goes with the
pack, and once *Cell count* is set. A count set in the tool opened outside the dashboard reaches the
dashboard with the next connect. Neither line is shown in full screen, in a zone too small for the text, or on a
model that sends no arm state.

**A count that is too low mostly gets no such notice.** A 6S plugged in below about 3.6 V per cell reads
exactly like a full 5S, a 7S below about 3.7 V like a full 6S, and the alert comes too late. The dashboard then
shows *5S detected* or *6S detected*. A full 9S or 11S gets
no notice either, nor does a 13S or 14S. Setting *Cell count* is the only remedy for these.

On a model whose cell count sensor has already
reported a count since the widget was loaded, an estimate that differs from that count is
treated like a missing one after a connect: the dashboard waits for the sensor, for the same
five seconds at most, or until the sensor has reported one cell for a pack of more. An estimate that matches the sensor's last count is used at once, and a
model without a cell count sensor gets no wait for an estimate.
If the sensor stays silent through such a wait -- another flight controller on the model, or one
that no longer sends it -- its last count is forgotten, and the next connect is not held again
until the sensor has reported.

## The shipped themes

The pictures were taken on a TX16S MK3 (800x480) during a short simulated flight of a 6S
electric helicopter, left to right before, during and after the flight; for the two nitro themes,
during and after it. They come from several simulated flights, so some values in them come from
the simulation rather than from a model in the air, and *Total time* is the flight controller's
own lifetime counter. In the pictures of RF Status the head speed reads 0 throughout.
The pictures of @KSE4 and @KSE5 come from a flight that feeds head speed, current and throttle,
so those read values there. The other pictures were taken with the head spun up: wherever their
theme shows the head speed, it reads 1700 rpm in flight.

### Default

The theme a new installation starts with. Before the flight: the model picture and name, the
flight timer, the blackbox state, the PID and rate profile, the flight count, the link quality
and a voltage gauge. In flight it is reduced to the flight time, the link quality and the voltage
gauge; after the flight it shows the last flight's time, the total time, the lowest voltage per
cell and the lowest link quality.

Default's settings now open a grid of six pages: **Look**, **Before flight**, **In flight**,
**Statistics**, **Info bar** and **Keys**. Look holds the existing voltage range and link colours. Each
flight-phase page offers one dropdown per plain value tile, labelled with that tile's own
caption: choose a live reading before or during flight, or a figure from the last flight on
Statistics. Each choice starts on the theme's own value; choosing another changes the caption,
unit and decimals with it, while a tile without a caption keeps none. Gauges, timers, governor,
blackbox, flight count and the model image keep what the theme draws.

Keys assigns PAGE >, PAGE <, MDL, SYS and TELE to nothing, the quick menu, the suite tool,
Flight Log or leaving full screen. A key held by *Settings* → *Dashboard* → *Keys* is greyed
out and marked *(global)*; set it to **Theme** on that radio-wide page to use the theme's
binding. These choices are standard settings for the theme, and a model can override each
one through [Per-Model Settings](../pages/settings/dashboard/overrides.md).

Info bar chooses what the bar across the top of the full screen shows: the end its buttons sit
at, and what each of six positions shows. As it comes, the buttons are at the left and the bar
shows the radio battery symbol at the far right, the clock beside it and the link bars.

In fullscreen, Default shows the dashboard at the full screen size with the same layouts,
below an info bar that takes the place of the radio's own top bar, drawn in the colour of the
tiles. The bar's buttons open the suite tool (while disarmed), open the quick menu, and leave
fullscreen with **X**; at the left they sit mirrored, **X** in the corner. The other end
carries what the Info bar page chooses, from the far end inwards: the clock, the radio battery
as a symbol, a percentage or a voltage (in the warning colour below the radio's battery warning
level), and the link quality as four steps or as a percentage (on a receiver that reports only
a signal strength, the strength in dB). What does not fit before the buttons is left out. The
quick menu keeps its own **X** at the top right. A long press on the return key also leaves
fullscreen.
With the global [Keys](../pages/settings/dashboard/keys.md) choices as they come, SYS opens
the suite tool, and TELE and the page keys open the quick menu, also before the FC connects;
Default binds no key itself, so MDL, and any key put on **Theme**, does nothing while the
dashboard itself is showing.
That describes the initial settings; Default's **Keys** page can now bind those keys, and a
saved binding acts on the dashboard when the radio-wide page leaves that key on **Theme**.
With a view open, PAGE as it comes, or on **Theme**, closes the quick menu or opens it over
another view; PAGE set there to another action does that action, and on **Nothing** nothing. Closing the menu returns to the
dashboard.

![Default before, during and after the flight](../images/dashboard/themes/default.png)

### RF Status

Telemetry first. Before the flight: the model picture, the pack voltage, the battery percentage,
the link quality, the timer, the governor state, the current and the head speed. In flight: a
voltage gauge and a battery gauge above the governor state, the link quality, the head speed and
the timer. After the flight: the lowest and highest voltage and current, and the highest
temperature of the flight controller and of the ESC.

Like Default, RF Status takes the full screen with the same layouts and the same controls, and
its settings open the same six pages: **Look** (its voltage range), **Before flight**, **In
flight**, **Statistics**, **Info bar** and **Keys**, as described for [Default](#default).

![RF Status before, during and after the flight](../images/dashboard/themes/rfstatus.png)

### @AERC

Built around a battery bar that carries the percentage, the pack voltage, the voltage per cell,
the cell count and the capacity used. Before the flight: the model picture, the battery bar, the
BEC voltage and the ESC temperature as gauges, the rate and PID profile, the flight count, the
blackbox state and the governor state. In flight: the flight time, the battery bar, and the
throttle, the head speed and the ESC temperature as gauges, each with its highest value of the
flight. After the flight, twelve numbers: flight time, highest power, capacity used, total
time, highest current, fuel left, flight count, highest ESC temperature, voltage, highest head
speed, highest altitude and lowest link quality.

Before the flight the governor state is red while the model reads as not armed and during recovery. A
lost head speed signal is red there too, for the moment until the page in flight takes over, which
has no governor state.

Like Default, @AERC takes the full screen with the same layouts and the same controls, and
its settings open the same six pages: **Look** (its head speed, BEC and ESC temperature ranges and the BEC and ESC
warnings), **Before flight**, **In flight**, **Statistics**, **Info bar** and **Keys**, as described for
[Default](#default). Look keeps the minimum of a range below its maximum. The ESC temperature gauge starts at 20 °C,
so its maximum cannot be set below 21 °C.

![@AERC before, during and after the flight](../images/dashboard/themes/aerc.png)

### @AERC Nitro

The @AERC layout for a nitro helicopter: it shows the BEC voltage where @AERC shows the flight
pack. Before the flight: the throttle, the head
speed, the blackbox state, the governor state, the model picture, the rate and PID profile, the
flight count and a vertical BEC voltage bar. In flight: the head speed and the throttle as
gauges, each with its highest value of the flight, either side of the flight time and the voltage
bar. After the flight: flight time, lowest
and highest head speed, voltage and lowest voltage, total time, flight count, highest throttle
and highest altitude.

Like Default, @AERC Nitro takes the full screen with the same layouts and the same controls, and
its settings open the same six pages: **Look** (its head speed and BEC ranges and the BEC warning, the red
level of its voltage bar), **Before flight**, **In flight**, **Statistics**, **Info bar** and **Keys**, as described for
[Default](#default). Look keeps the minimum of a range below its maximum.

![@AERC Nitro during and after the flight](../images/dashboard/themes/aerc-n.png)

### @RT-RC

Large arc gauges. Before the flight: the model picture, the governor state, the head speed, the
battery percentage and the pack voltage as gauges, the PID and rate profile, the flight count,
the link quality, the flight time and the blackbox state. In flight: the voltage and battery
gauges above a row with the governor state, the link quality, the head speed and the flight
time. After the flight, twelve numbers: flight time, highest throttle, capacity used, total time,
highest current, fuel left, highest head speed, highest ESC temperature, lowest voltage per cell,
highest power, link quality and voltage.

Like Default, @RT-RC takes the full screen with the same layouts and the same controls, and
its settings open the same six pages: **Look** (its voltage range), **Before flight**, **In
flight**, **Statistics**, **Info bar** and **Keys**, as described for [Default](#default).

![@RT-RC before, during and after the flight](../images/dashboard/themes/rt-rc.png)

### @RT-RC Nitro

The @RT-RC layout for a nitro helicopter, on the BEC voltage instead of a flight pack. Before the
flight: the model picture, the governor state, the head speed, the PID and rate profile, the
flight count, the link quality, the flight time, the throttle and the BEC voltage as gauges, and
the blackbox state. In flight: the BEC voltage and the throttle as gauges above the governor
state, the link quality, the head speed and the flight time. After the flight: flight time,
lowest and highest link quality, voltage, total time, lowest voltage per cell, lowest and highest
head speed and highest throttle.

Like Default, @RT-RC Nitro takes the full screen with the same layouts and the same controls, and
its settings open the same six pages: **Look** (its voltage range), **Before flight**, **In
flight**, **Statistics**, **Info bar** and **Keys**, as described for [Default](#default).

![@RT-RC Nitro during and after the flight](../images/dashboard/themes/rt-rc-n.png)

### @SRB-RC

A grid of large numbers over a full-width battery bar. Before the flight: the craft name, the
BEC voltage, the link quality, the head speed, the PID and rate profile, the ESC temperature, the
current and the timer. In flight the craft name gives way to the governor state, with the rest
in the same places. After the flight: flight time, highest current, capacity used, fuel left,
highest ESC temperature, voltage at the end of the flight, flight count, lowest link quality and
voltage per cell at the end of the flight (V/CELL).

Like Default, @SRB-RC takes the full screen with the same layouts and the same controls, and
its settings open the same six pages: **Look** (its BEC warning), **Before flight**, **In
flight**, **Statistics**, **Info bar** and **Keys**, as described for [Default](#default).

![@SRB-RC before, during and after the flight](../images/dashboard/themes/srb-rc.png)

### @KSE4

After Kyle Stacy's KSE4 widget, by way of the Ethos suite's theme of that name: a grid of dark
tiles with a thin frame, each with its caption small at the top and its value as large as the tile
allows, over a full-width fuel bar. Before the flight: the model picture, the flight count, the
head speed, the timer, the current, the pack voltage, the BEC voltage, the ESC temperature and the
governor state. In flight the head speed and the timer take the top row, over the current, the
voltage per cell, the ESC temperature and the throttle. After the flight: flight time, capacity
used, fuel left, and the highest head speed, current, power, throttle and ESC temperature, the
lowest voltage per cell, the lowest BEC voltage and the lowest link quality.

The governor state is red while the model reads as not armed, during recovery, and in flight when the head
speed signal is lost.

@KSE4 takes the full screen like Default, and its settings open six pages: **Look** (the fuel
levels its fuel readings turn amber and red at, those of the suite unless set), **Before flight**,
**In flight**, **Statistics**, **Info bar** and **Keys**, as described for [Default](#default).

![@KSE4 before, during and after the flight](../images/dashboard/themes/kse4.png)

### @KSE5

After Kyle Stacy's KSE5 widget: @KSE4's tiles, with rings. Before the flight: rings for the fuel,
the head speed, the current and the ESC temperature over the model picture, the flight count, the
governor state, the BEC voltage, the voltage per cell and the capacity used. In flight: a large
fuel ring beside the head speed and ESC temperature rings, the timer and the governor state, over
the current, the voltage per cell, the BEC voltage and the throttle. After the flight: rings for
the fuel left and the highest head speed, current and ESC temperature, then the flight time, the
capacity used, the lowest voltage per cell and BEC voltage, the highest power and the lowest link
quality.

The current ring runs up to the speed controller's current limit where the model has one on file
(*Setup* → *Power* → *Preferences*, or read off an AM32, Scorpion or YGE controller).

The governor state is red while the model reads as not armed, during recovery, and in flight when the head
speed signal is lost.

@KSE5 takes the full screen like Default, and its settings open six pages: **Look** (the full
scale of its head speed, current and ESC temperature rings; the current figure applies where no
limit is on file), **Before flight**, **In flight**,
**Statistics**, **Info bar** and **Keys**, as described for [Default](#default).

![@KSE5 before, during and after the flight](../images/dashboard/themes/kse5.png)

### @Kevd

The Ethos suite's Kevd theme: gauges standing on the page, the smaller readings in tiles with a
light frame and the governor in a red one. Before the flight: the model picture, a battery bar
that carries the pack voltage, the voltage per cell, the cell count and the capacity used, the
BEC voltage and the ESC temperature as gauges, the rate and PID profile, the flight count, the
blackbox state and the governor state. In flight: the ESC temperature, the throttle and the head
speed as gauges in a framed panel, each with its highest value of the flight, beside a column of
the flight time, the battery as a vertical bar with the pack voltage, the voltage per cell and
the capacity used over it, and the governor state. After the flight the gauges give way to the
flight count, the total flight time and bars for the highest head speed, ESC temperature,
current, altitude and power and the lowest link quality, beside the same column. The current bar
runs up to the speed controller's current limit where the model has one on file, amber from 80 %
and red from 95 % of it; without one it runs to 300 A.

The governor state is red while the model reads as not armed, during recovery, and in flight when the head
speed signal is lost.

@Kevd takes the full screen like Default, and its settings open six pages: **Look** (its head
speed, BEC voltage and ESC temperature ranges), **Before flight**, **In flight**, **Statistics**,
**Info bar** and **Keys**, as described for [Default](#default).

![@Kevd before, during and after the flight](../images/dashboard/themes/kevd.png)

### Urban

A theme drawn from code rather than from a grid of boxes, which takes the whole screen in
fullscreen mode. It has a page of its own: [Urban theme](urban-theme.md).

![Urban before, during and after the flight](../images/dashboard/themes/urban.png)

### Grid

Built on Urban and drawn from code in the same way, taking the whole screen in fullscreen mode:
Urban's top bar over a battery panel down the left — the battery percentage, the cell voltage,
the capacity used and a fill bar — beside a grid of value tiles, and a status bar at the foot
with the model name, the arm state, the transmitter power and the skipped telemetry frames, or
the reasons arming is blocked. The screen keeps its shape in flight; after the flight it shows
Urban's statistics screen in Grid's colours. It has a page of its own:
[Grid theme](grid-theme.md).

![Grid before, during and after the flight](../images/dashboard/themes/grid.png)

### Deck

Built on Urban and drawn from code in the same way, taking the whole screen in fullscreen mode:
under a header with the model name, the link bars, the clock and the radio battery, a column of
three cards on the left — by default the model picture with the flight count, total time and
battery profile, the arm state, and the governor — a big card with the head speed, the least and
the most of the flight under it and its highest value and the throttle beside it, a row of four
value cards with the least and the most of the flight under each figure, and a battery strip
across the foot. The screen keeps its shape in flight; after the flight it shows Urban's
statistics screen under Deck's header. It has a page of its own: [Deck theme](deck-theme.md).

![Deck before, during and after the flight](../images/dashboard/themes/deck.png)

## Related

- [Theme](../pages/settings/dashboard/theme.md) — choosing the theme, per flight phase and per
  model.
- [User themes](user-themes.md) — copying a shipped theme and changing what it shows.
- [developer/dashboard-themes.md](../developer/dashboard-themes.md) — how a theme is built.

*Documented against RFSuite 0.2.0.*
