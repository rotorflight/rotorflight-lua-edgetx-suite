---
title: Background tasks
sidebar_label: Background tasks
---

# Background tasks

What the suite does on its own, without a page asking for it: which background jobs exist under
`src/rfsuite/tasks/events/`, when each one runs, what it does, and the rules a new task has to
follow. Other background work outside that folder is listed at the end.

## Who drives them

Nothing under `tasks/events/` runs by itself. `tasks/events/runtime.lua` (the event runtime) does
work only when something calls `Events.wakeup()`, and three hosts do. Each one first calls
`MspRuntime.tick()` (`tasks/msp/runtime.lua`) and then `Events.wakeup()`. The intervals below are
the shortest gap between two calls; a host can skip a pass for its own reasons.

| Host | How often | Context |
| --- | --- | --- |
| Dashboard widget (`widgets/dashboard/runtime.lua`) | every logic tick: 0.1 s, or 0.05 s while the link is up and the connection is not ready yet. Skipped while the startup compile holds the connect, on a pass that builds a scene, and while a tool is hosted (the tool then drives it) | `widget` |
| Service widget (`widgets/service/runtime.lua`) | every 0.1 s. Skipped on a pass that re-reads the settings, while the startup compile holds the connect, and while the dashboard's mark is fresh (below) | `widget` |
| The tool, while it is open (`ui/home.lua`) | every 5 `getTime()` ticks (50 ms). Not on a pass that changes menu, not while background work is deferred, and not on the MSP speed page | `tool` |

The service widget exists only to be a host. Put it on a model that does not use the dashboard
and the background work still runs. With both widgets on one model, the dashboard marks each
pass of its background step (`Events.markDriving`, also while its startup compile holds the
connect), and the service widget skips its runtime calls, its settings reload and its card-log tick
while that mark is younger than 0.5 s. When the mark goes stale -- the dashboard taken off the
model, its script stopped, or a tool open inside it -- the service widget resumes its own calls.
With a tool open inside the dashboard, the tool and the service widget then both drive the
runtimes, and before the dashboard's first mark both can run for a pass.

When either widget drives the background work, it also advances an unfinished save pipeline
after the MSP tick and before the events wakeup and second queue pump. The service widget loads
the pipeline only when it has a run, a notice that clears itself, or outstanding queue cleanup.

If a radio runs neither widget and the tool is closed, no connect chain runs and no flight is
recorded. Custom telemetry can still be decoded: the background function script
`SCRIPTS/FUNCTIONS/rfsbg.lua`, when the model runs it, loads `telemetry_bg/drain.lua` and
`telemetry_bg/adjustments.lua` itself, without the event runtime.

**Context.** `lib/env.lua` answers `Env.get()` from `rfsuite.session.event_context`. Both widgets
set it to `"widget"` around their call, and anything that sets nothing gets `"tool"`. A tool
opened from inside the dashboard (`widgets/dashboard/tool_host.lua`) runs its work in the
`widget` context.

**Lua states.** The standalone tool runs in its own Lua state, with its own copy of the event
runtime, every runner and `rfsuite.session`. The widgets share one state, so the dashboard, the
service widget and a tool hosted by the dashboard all use the same event runtime and session.

## What one wakeup does

`Events.wakeup(carry)` does the following, in this order:

1. **Link state, with hysteresis.** It reads `lastConnected` from the MSP runtime. The link has to
   stay up for 0.6 s before it counts as connected, and stay down for 2.0 s before it counts as
   disconnected. Within a wakeup, only those two edges change `session.isConnected`
   (`publishConnected`); `Events.reset()` also clears it directly.
   - On **connect** the previous session ends: the flight count is set to 0 and the flight
     record is reset. The exception is a link that came back after a loss in flight, covered
     below.
   - On **disconnect**, every cached runner is reset and a full garbage collection runs. So
     `onconnect` runs again after the next connect, and the arm and disarm runners start fresh
     on the next edge. Unless the craft was armed, `session.flightlog` is dropped and the
     arm-edge detector is cleared. The flight statistics are kept, so the post-flight screen
     still shows them after the pack comes off.
   - While the link is held down, the widget context puts back a model name that
     `model_name_sync` replaced (`restorePendingModelName`). Because this is a check of the
     current state rather than an event, it also catches a radio that was switched off while
     connected. It is not done in the call that publishes the disconnect, which already
     carries the runner resets, but on the next one.
2. **A flight kept across a link loss.** If the link dropped while the craft was armed, the
   flight is kept. Once the link is back, the runtime waits up to 5 s for an armed reading
   received since then (`settleFlightAfterGap`). If the craft is armed, it is the same flight. If
   it is disarmed, or no such reading arrives in time, the kept flight is ended.
3. **`onconnect`.** This runs while the link is held up, the craft is not armed, the MSP API
   version was not refused, and the MSP runtime knows this link's armed state (`armedKnown`: a
   current reading of `ARM` or `STAT` has arrived since the link came up, or 5 s have passed
   without one; the MSP runtime's own version and UID reads wait for the same). When the chain
   finishes, a garbage collection runs. Once it has finished, if the session still holds no battery
   configuration (the `battery_config` read went unanswered), `battery_config_reask.lua` asks for
   it again under the same conditions, from the next pass on: one request at a time with a single
   5 s attempt, the first 5 s after the chain; after each unanswered one the next follows after a
   pause that doubles, up to 60 s, until the configuration is read. The first arm on the link
   ends it for that link. Right after a kept flight is ended as a new session (2. above), the MSP
   runtime can still hold the old flight's armed state, so until the next disarmed pass an arm
   counts only once a current armed reading confirms it or the armed state has held for 10 s. A disconnect resets it, except for a flight kept across the link loss
   (2. above): the re-ask stays ended if the flight goes on, and is reset when the kept flight is
   ended. Each request carries the client name `battery_config_reask` and its own id; one whose
   answer or give-up has not come back within 60 s (a callback stopped by the instruction limit)
   is removed from the queue by that id (`Queue:cancel`) before the next is asked. Its code is
   loaded only when the configuration is missing (a failed load is tried again 10 s later) and is
   dropped once it is there or the craft arms. A configuration it read is taken out of the session
   when the link it was read on ends, so the next connection starts without one
   (`dropReaskedConfig`): at the disconnect, or, where the link was lost while armed, on the first pass
   with the craft disarmed that meets the conditions of this step. The re-ask is open again from then until the next arm, in case the connect read
   that follows is lost too, and its first request goes without the first pause. A pause in which the event runtime is
   not called ends no link: the configuration stays, as one the connect read does.

   In the same place, and under the same conditions, `pack_cells_read.lua` reads the cell count the
   flight controller detected (`MSP_BATTERY_STATE`), but only while `lib/pack_cells.lua` had to guess
   one from the pack voltage (`session.boardCellsWanted`): *Cell count* is 0 and no cell count sensor has
   answered, or not for two seconds. Its code is loaded only then; a failed load is tried again 10 s later. One request at a time with a single 2 s attempt. An answer without a usable count -- the
   flight controller has not detected the pack yet, or its count is too low for the voltage -- is asked
   again like no answer, after 1 s and then after a pause that doubles, up to 60 s. An answer that comes after the
   pack was seen to be taken off is ignored, and the count is asked for anew at once; one that comes later still, when that
   new question is out, cannot be told from its answer. The first answer that names another battery profile is left aside
   too, and asked for again at once; a further one is taken if it fits the voltage it came with, as the profile's sensor can be silent. The answer does not say which pack it is for: where no reading showed the change, it is taken if it fits the
   voltage it came with. An arm does not end
   it: it goes on after the disarm. Where the answer is one cell for a pack of more,
   `session.boardCellsWanted` holds the pack voltage of that answer: the estimate stays until a usable
   count comes, the read goes on, and the dashboard may show the estimate. The count, `session.boardCells`, stays through a link loss in flight.
   It is dropped while disarmed when the voltage is none of a pack or, while the sensor gives no count, does not fit this one, as a new
   session begins, when the connect tasks are run again after a restart, when another battery profile is
   active, and by the tool where its telemetry stops being ready on the ground.

   The event runtime also notes on the session that the craft has been armed since the link came up
   (`session.armedOnLink`), on a reading received since then. *Pack Not Full* judges no pack after that.
4. **`telemetry_bg`.** This runs while the link is held up. In the widget context the full pass
   waits until `onconnect` has finished, and until the armed state is known, unless the craft is
   armed. The wait exists because of the
   firmware's per-call instruction limit for widgets. While it waits, the widget runs a smaller
   pass instead (`wakeupConnecting`): it takes the custom telemetry frames off the link and
   publishes the armed state only -- the arming flags (`ARM`), or the System Status word (`STAT`)
   where the flight controller sends that instead -- so the MSP runtime still sees an arming and
   stops sending during the connect sequence. The tool does not wait: a standalone script has no such
   limit, and while the tool is open the background function script is paused, so this is the
   only decoder running.
5. **Arm and disarm edges.** These are detected while the link is held up and no kept flight is
   still being settled. The first armed reading only sets the baseline and fires nothing. A change
   of the armed state resets that edge's runner (`onarm` or `ondisarm`), which is then called on
   every following wakeup until it reports no remaining work, not just once on the edge. The arming's
   runner starts in the call that sees the edge. A disarm closes the flight record in that call and
   starts its runner in the next one, because the dashboard's telemetry read and announcements can
   be in the call of the disarm as well, and the tasks' code loaded beside them brought it to the
   firmware's instruction limit. `Events.edgeChainActive()` names the edge from its own call on. A newer
   edge replaces an edge runner that has not finished.
6. **Widget context only:** the flight record samples the flight in progress
   (`telemetry/flight_record.lua`): its clock runs while armed, and its statistics are sampled at
   most every 0.5 s while the link is up. Then the Tune Advisor capture advances
   (`tune_capture.lua`, see below).

`carry` comes from the dashboard. It is set on a pass that is going to run the dashboard's
telemetry read, when logic ticks come closer together than the read interval, so the next tick is
free. Work that does not need that pass waits one logic tick: the SmartFuel wake and the Tune
Advisor capture. Every other host passes nothing.

The two full collections above run inside the widget's pass, and on a radio one can take longer than a second. Right behind
each, the runtime says that the pass goes on (`Sensors.passGoesOn()`), so that the caps on sensor searches per pass
(`lib/sensors.lua`) still hold for what is read behind it in the same pass.

`Events.passTaken()` answers the other way round: it is true after a wakeup that made the first
call of an `onarm` or `ondisarm` task marked `ownPass` (see below). The dashboard then leaves its
telemetry read for the next logic tick, which finds it due, so that call and the read never share a
widget call, however far apart the ticks are.

While the craft is disarmed the read leaves other calls to the next tick as well, because EdgeTX asks the
functions of the standing scene behind `refresh()` on the same instruction limit, and a stop there disables
the widget instead of being caught: a call that has taken in an MSP answer (`Runtime.passNews()` of
`tasks/msp/runtime.lua` tells it), one that a theme load was carried to and one that has to run the
announcements. So does the call of a disarm that ends a flight which went on over a lost link: the flight controller is asked
anew who it is there. The disarm itself is taken in that call all the same, with the landing voltage (`utils.takeDisarm` in
`widgets/dashboard/runtime.lua`), and the announcements run in it. The read is never put off twice in a row, except around two calls that are always kept free of
it: the event task's, and the one that takes in the flight controller's id and has the model's settings
read. A read made up for within half a second counts for the tick it was due in, so the reads behind it
keep their times. The flight record's sampling and `carry` are decided ahead of this: the record keeps its
times, and the work that waits for `carry` can wait one tick more.

## The ordered runners: `onconnect`, `onarm`, `ondisarm`

Each of these categories is a folder with a `manifest.lua`, a `tasks.lua` that returns
`Runner.new("<category>")`, and a `tasks/` folder. The runner is `tasks/events/common/runner.lua`.

**How a runner works:**

- The manifest is an ordered list. An entry is either a name or
  `{ name = ..., context = "both" | "tool" | "widget", ownPass = true }`. A plain name means
  `both`. A task runs only in a context its entry allows.
- An entry marked `ownPass` does heavy work in its first call. The runner reports that call
  (`runner.passTaken()`, read by the event runtime as `Events.passTaken()`), so the host can keep its
  own heavy work out of the same widget call. The task itself runs exactly as an unmarked one.
- Each wakeup, the runner takes the **first** eligible task that is neither complete nor failed,
  calls its `wakeup(args)`, and then asks `isComplete()`. That makes at most one task per wakeup,
  so the tasks run strictly one after another.
- A task's module is loaded from `<category>/tasks/<name>.lua`. If that cannot be loaded, the
  runner loads `common/<name>.lua` instead. The module is released once the task completes or
  fails.
- A task that is still not complete more than **25 s** after it started is retried after 1 s,
  2 s and then 4 s, each time with a fresh module instance. Nothing behind it in the list runs
  while it waits. If the fourth attempt also times out, the task is marked failed and skipped. A
  failed task counts towards `done` in `getProgress()`, and `failed` says how many of those gave
  up.
- A task that completes while its optional `hasFailed()` returns true is marked failed rather than
  complete, in the same pass. The chain moves on as it does after a timeout, and the task counts
  towards `failed`.
- `reset()` (on disconnect, and on every arm or disarm edge for that edge's runner) marks every
  task as not done and calls each loaded module's `reset()`.

**The task module contract:**

```lua
local M = {}
function M.wakeup(args) end   -- called once per wakeup while this task is the current one;
                              -- args.context is "tool" or "widget". Do not keep `args` and do
                              -- not write to it: the same table is reused for every call.
function M.isComplete() end   -- true once the work is finished or deliberately stopped
function M.hasFailed() end    -- optional; true when it finished without what it asked for
function M.reset() end        -- optional; forget everything, so the next run starts fresh
return M
```

`isComplete()` returning true means the task is finished with, not that its read succeeded. A task
whose request the flight controller never answered also completes, so the chain is not held up,
and so does one whose reply its parser rejects (a reply too short for the data; the firmware's
`msp.c` writes these replies at a fixed length the parsers accept, so such a reply is a damaged
one); both say so through `hasFailed()`: the runner then counts it in `failed`, and the connection status
shows the warning symbol with the number of steps not completed. A task that skips its read on
purpose, for an MSP API version that has no such read, completes without failing. So does a task
whose command the firmware compiles only with a feature (`rtc`, `esc_sensor_config`,
`smartfuel_config`) when the queue gives its request up as `"refused"` (an error reply came back):
that is a build without the feature. For every other task an error reply is a failed read.
A wrapper in the category folder that hands `isComplete()` on to a shared module hands
`hasFailed()` on as well (`onconnect/tasks/status.lua`).

A task that sends an MSP request latches it in a module-local flag, so it does not send the
request again on the next wakeup. If the queue drops the request (reason `"cleared"`), it
releases the latch so the next wakeup sends again, and that is not a failure. Any other reason
the queue gives up the request for ends the task with `hasFailed()` true (`common/status.lua`
shows the pattern), apart from `"refused"` in the three feature-dependent tasks above.
A request a task queues after it has completed, such as
the governor feature read that trails `governor_config`, cannot fail the task and only logs. The
runner's 25 s start when the task starts, and the queue starts a message's timeout only when the
message is sent, so a request's waiting time and all of its retries have to fit inside the 25 s.
Otherwise the runner retries the task while its first request is still in flight.

### `onconnect`: once per connection

Runs in manifest order after each connect. Every task in this table reads from the flight
controller unless it says otherwise:

| Task | Context | What it does |
| --- | --- | --- |
| `apiversion` | both | Waits for the MSP runtime's API version read. A refused version stops the whole chain, and the tool and the dashboard report it. |
| `uid` | both | Waits for the MSP runtime's MCU UID read and resolves the per-model preferences file from it. |
| `rtc` | both | Sends the radio's clock to the flight controller (`MSP_SET_RTC`). |
| `status` | both | `MSP_STATUS`: the active PID and rate profiles and the profile counts. |
| `telemetry` | both | `TELEMETRY_CONFIG`: the telemetry port settings, the enabled sensors and the CRSF telemetry mode and rate. |
| `flight_stats` | widget | The board's flight count and total flight time. |
| `dataflash_summary` | widget | The state of the blackbox flash. |
| `battery_config` | both | The battery settings. If the read goes unanswered, it is asked again after the chain (step 3 above). |
| `governor_config` | both | The governor settings. The governor feature flag is read too, and its reply may arrive after the task has completed. |
| `esc_sensor_config` | tool | The ESC telemetry protocol and ESC type. |
| `smartfuel_config` | both | The SmartFuel settings, from MSP API 12.0.9. On an older or still unknown version it completes without a read. |
| `name` | both | The craft name (`session.modelName`). |
| `model_params_sync` | widget | Reads the pilot configuration and keeps it in `session.pilotConfig` for `model_name_sync`. When *Synchronize Model Parameters* is on, writes the three model parameters onto the radio model: a timer's start value or a global variable in flight mode 0. |
| `model_name_sync` | widget | Renames the radio model to the craft name and puts the model's own name back when the link goes. Whether to rename is the flight controller's `MODEL_SET_NAME` flag (MSP API 12.09 and later), or the radio's *Synchronize Model Name* setting where there is no flag. |
| `function_script` | widget | Adds an always-on special function that runs `rfsbg` when the model has none, an empty slot exists, and no competing decoder such as `rf2bg` is active (`lib/competing_decoder.lua`, which the dashboard's waiting screen uses as well). It reads eight of the 64 slots per wakeup, reads nothing from the flight controller, and the entry takes effect the next time the model is loaded. |

`battery_config`, `smartfuel_config` and `governor_config` clear the session's value as their read starts,
because it can be the last flight controller's, unless it is proven to be this one's own: then it stays until
the answer, and a model armed before that flies on it. The proof (`lib/read_origin.lua`, `session.readFrom`)
is the table the reply set and the link it came on: the same link, or two links whose boards gave the same id.
A read that brings no answer, or that the end of the link cut off, leaves the value until the session ends, and
the battery settings are asked for again as if they were missing;
a refused or damaged answer drops it, at the second request as well. Until the answer no battery profile is
written by the kept table, because the profiles may have other capacities by now, and the pack is not judged
full or not by it, since that is done once per connection. A table a page has put there has no proof. `name` and
`model_params_sync` always clear, because what they read decides what is written to the radio's model.

The last three are `widget` because they change the pilot's model. That is background work that
belongs to whatever runs during flight. If they ran in both contexts, the tool and the widgets
would each attempt the same rename from Lua states that cannot see each other.

Both widgets show the chain's progress through `Events.getOnconnectProgress()`. Its `total` is 0 until the
manifest has been read, and for good where it cannot be loaded; `listed` tells the two apart. The dashboard
also names the task that is still running, through `Events.getOnconnectPendingTaskName()`. A
reboot of the flight controller that is too short to bring the link down does not re-run the
chain on its own. `Events.rerunOnconnect()` resets this runner only.

A link lost for less than two seconds does not re-run it either, unless another flight controller gives its id
behind it. The MSP runtime carries the id it last accepted from link to link (`dataOf`) and compares the next one
with it; without one from before there is nothing to compare.
Another one begins the connection anew: the session's connect data is cleared, `Events.resetOtherBoard()` resets the
event runners, and then the versions, the id and the connect tasks start as on any new link.

### `onarm`: on every arm edge

Widget only.

| Task | What it does |
| --- | --- |
| `flight_record` | Opens the flight record. It is first so that the record is open before anything behind it looks at it. |
| `flight_log` | Notes the start of the flight for the flight log. It writes nothing to the card while the pilot is taking off. |

### `ondisarm`: on every disarm edge

Widget only. The list starts one call behind the disarm. The flight record is closed before it, by the
event runtime itself in the call that sees the disarm (`Record.close()`), so the flight log reads a
finished flight in `last`.

| Task | What it does |
| --- | --- |
| `flight_log` | When the flight log is on and the flight lasted at least the minimum duration (30 s by default), writes its line to the card and counts a use of the selected battery, once per battery per connection. It is first because a pack unplugged soon after the disarm drops `session.flightlog`. It is marked `ownPass`: the dashboard's telemetry read steps aside for the call in which it loads its modules and writes the card; the two together, with the reactive sweep after them, came to the instruction limit a widget call is stopped at. |
| `flight_stats` | Reads the board's flight count and total flight time again. |
| `dataflash_summary` | Reads the blackbox flash state again. |
| `tune_history` | Marks the flight's Tune Advisor numbers as owed. It completes in the same call, so it never holds up the chain. |

## The continuous job: `telemetry_bg`

`tasks/events/telemetry_bg/tasks.lua` is not a runner. Its `wakeup` runs on every eligible pass
(see step 4 above) and never completes. On its first three passes it loads one module each, so no
single pass loads all three. After that, each pass runs them in this order:

| Module | What it does |
| --- | --- |
| `drain.lua` | Takes the flight controller's custom telemetry frames off the CRSF link and publishes the sensors they carry. Per pass it takes at most 15 frames and fully decodes the newest 4. |
| `smart.lua` | Updates the SmartFuel values in the session at most once a second, from the flight controller's own fuel value or from a local estimate, with the reserve applied. It skips the dashboard's `carry` passes. |
| `adjustments.lua` | Announces an in-flight adjustment (the function and its new value) once the value has settled, when the adjustment announcements are switched on. It reads what the drain has just published. `adjustment_words.lua` beside it supplies the words for the two function ids without a recording of their name. |

`tasks.lua` also sets `session.telemetryFrameAt` whenever frames arrived on this pass or the
background function script is decoding them.

While a widget's `onconnect` holds this pass back, or the link is still waiting for its armed
state, `tasks.lua`'s `wakeupConnecting` runs in its place. It loads `drain.lua` alone and calls its `wakeupArmingFlags`, which takes the frames off the
link as the full pass does (at most 15) and walks the newest 4, newest first, until it finds the
arming flags, publishing the newest System Status word it meets on the way; it publishes those and
nothing else -- the decoders it
walks past that publish a group of their own (cells, GPS, attitude and the like) are told not to.
`smart.lua` and `adjustments.lua` are loaded and run by the full pass once the connect sequence is
through. It also steps aside while the background function script is decoding, and like the full
pass it sets `session.telemetryFrameAt` when frames arrived or that script is decoding them.

Both passes take a *disarmed* arming flags or System Status value only from frames popped after an
earlier pass emptied the queue; an armed value is taken at once. The radio keeps only a few custom
frames for a script and drops the new one when that queue is full, so after a stretch in which
nothing popped -- a link that came back, the compile pass holding the event runtime -- the frames
waiting are the oldest, and an old "disarmed" would end the MSP runtime's wait for the armed state.
That trust is cleared when the drain starts and on every link loss (`M.reset()`), not on a slow
pass -- except in the background function script, where it is also cleared after a gap of more than
a second: that script runs on every cycle of the radio's script loop, so a gap there means a tool
had it paused, not a slow radio.

When MSP and the decoder share a Lua state, only the publishers for `ARM` and `STAT` can mark the
current pass for the MSP pump. A current `ARM` single takes precedence over `STAT`. A qualifying
publisher marks the reading as pending before it hands the value to the radio and records the
verdict after updating the publication caches. It also records the verdict when the value is
unchanged and no radio refresh is due.

The armed-state walk also does not publish an older *disarmed* arming flags value once a newer frame of
the same pass carried an armed System Status word: the MSP runtime takes the arming flags over the
word, so that value would read a craft that has just armed as disarmed. If a decoder raises during
the walk, the adjustment pair is still put back before the error goes on.

`tasks.lua` asks for `drain.lua`, `smart.lua` and `adjustments.lua` again once a second when one
does not load (the loader's `pcall` also catches the instruction limit, so a failure can be one pass
that ran out rather than a missing file). Each retry takes a pass of its own, as the first load did;
the other modules keep running meanwhile. `adjustments.lua` is asked for again only while the
adjustment announcements are on. A failed load is logged once as a warning, its recovery once as
info.

When the background function script (`rfsbg.lua`) is decoding for the whole radio, `drain.lua`
and `adjustments.lua` step aside together, so sensors are not published twice and adjustments are
not announced twice. The script signals that through a counter it advances when it takes frames;
when the counter has not moved for 1 s, both take over again. `smart.lua` keeps running because
its state is per Lua state.

## Not a runner: the Tune Advisor capture

`tune_history` marks the flight as owed on the disarm, and so does a kept flight that turns out to
have ended during a link loss. Five seconds later the runtime loads
`tasks/events/tune_capture.lua`, so that the disarm chain has the link to itself first. The
capture needs MSP API 12.10 or later and a known MCU UID. It reads the three axes with 2 s between
the requests, saves them on the radio, then clears the flight controller and reads the tuning
context that goes with the saved flight. A failed save does not clear the flight controller.
Arming stops a capture in progress. The module is released when nothing is left to do. It runs in
the widget context only and skips the dashboard's `carry` passes.

## Adding a task

- **Put it in the right category.** Work per connection goes in `onconnect`, work per flight in
  `onarm` or `ondisarm`, and work on every pass in `telemetry_bg`. A new continuous job costs
  instructions on every pass, so measure it with `bin/accounting/measure.lua`.
- **Pick the context deliberately.** A task that writes to the radio model is `widget`. A task
  only a configuration page needs is `tool`. Everything else is `both`.
- **Mind the order.** A task that reads what another task fills in goes after it in the manifest.
- **If it shares a read with another category**, put it in `common/<name>.lua` and give each
  category a manifest entry with that name. The runner falls back to `common/`, as
  `flight_stats` does. A wrapper in the category folder works as well, as
  `onconnect/tasks/status.lua` shows.
- **Keep each wakeup short.** It runs inside a widget call that the firmware stops at its
  instruction limit. Do one step per wakeup and return, rather than waiting in a loop.

## Other background work

These run on the same hosts but are not part of `tasks/events/`:

- **The MSP runtime** (`tasks/msp/runtime.lua`) reads the API version, the flight controller
  version and the MCU UID by itself, works through the MSP queue, and empties the queue while the
  craft is armed.
- **The background function script** (`src/functions/rfsbg.lua`, installed as
  `SCRIPTS/FUNCTIONS/rfsbg.lua`) decodes custom telemetry for the whole radio. See
  [Background decoder](../reference/background-decoder.md).
- **Announcements** (`lib/audio.lua`) run from the dashboard and the tool. See
  [Audio announcements](audio-announcements.md).
- **The card log** (`lib/log_sink.lua`) is flushed from the widgets, the tool and the background
  function script.
- **What these tasks log**, at which level and under which tag, is in
  [Collecting logs](../troubleshooting/collecting-logs.md#reading-a-dashboard-log).

## Related

- [Connection status](../reference/connection-status.md)
- [Flight statistics](../reference/flight-statistics.md)
- [Background decoder](../reference/background-decoder.md)
- [Saving](../reference/saving.md)
