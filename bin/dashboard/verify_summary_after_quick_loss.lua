-- The flight's summary comes up when the link goes right after the disarm. Offline:
--
--   lua5.3 bin/dashboard/verify_summary_after_quick_loss.lua
--   lua5.3 bin/dashboard/verify_summary_after_quick_loss.lua --verbose
--   lua5.3 bin/dashboard/verify_summary_after_quick_loss.lua system/urban      (one theme alone)
--
-- The MSP runtime reads the armed state on every logic tick, the dashboard with its telemetry read
-- every half second, and that read stops once the link is gone after a flight. With the link lost
-- between the two, the dashboard went on holding the flight as armed, and the screen that waits for
-- the link stood where the summary belongs.
--
-- The dashboard's real runtime runs in the accounting world (bin/accounting/stubs), at full screen
-- and in its zone, on two themes. While the link is down the radio answers as EdgeTX does: getValue()
-- gives 0 for every telemetry source, the arm sensor included, and getSourceValue() the last value
-- received, marked as not current. So a disarm cannot be read off the sensor after the loss.
--
-- What is checked:
--   window    the disarm comes right after a telemetry read, and the link goes one or four passes
--             later: before the next read by the interval, with the runtime knowing of the disarm;
--   inside    or it goes inside the very pass that reads the disarm, during the event runner's part of
--             it (telemetry decoding, the disarm's first task), before the dashboard takes the disarm;
--   summary   at each of them the dashboard ends on the summary, on the screen that shows it;
--   landed    the disarm is taken whole: its time, the landing voltage last read, the flight's length;
--   values    the summary still has the flight's highest and lowest values once the link is held to be
--             down, also where that came while the disarm's tasks were running;
--   taken     and as a reading: the announcements ask whether `armed` is one, and after an arm value the
--             dashboard had refused it is one again;
--   history   the event history holds one disarm for the flight;
--   flight    a link lost in flight keeps the screen that waits for it, however long it is away;
--   gap       so does one where the runtime read the arm sensor as 0 in the moment the link went,
--             also with a second arm sensor whose old row says disarmed;
--   old row   with the link up, an old row that says disarmed is not taken while the sensor that says
--             armed has stopped for a moment, or is gone for one;
--   two rows  two arm sensors that both arrive and disagree in flight are no disarm, and neither is a
--             disarm the sensor behind the telemetry read does not confirm;
--   unread    arm sensors that are gone from the radio with the link up are not taken for a disarm,
--             although the runtime gives its own answer up after five seconds.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
local themes = { "system/default", "system/urban" }
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  elseif string.match(arg[i], "^system/[%w@_%-]+$") then
    themes = { arg[i] }
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_summary_after_quick_loss.lua [--verbose] [system/<theme>]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail and ("  (" .. detail .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

local linkUp = true
local armReadsZero = false
local oldRows = {}

-- A dashboard on `theme` in flight, at full screen (`event` 0) or in its zone (`event` nil).
local function flying(theme, event)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  linkUp, armReadsZero, oldRows = true, false, {}
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    if Stubs.sensors[name] ~= nil and (not linkUp or (armReadsZero and name == "ARM")) then return 0 end
    return stubValue(name)
  end
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil then return nil end
    -- The value itself is kept here, also in the moment getValue() answers 0 for it.
    local current = linkUp and oldRows[name] ~= true
    return value, current, current
  end
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  local function pass()
    Stubs.tick()
    widget.refresh(widget, event, nil)
  end
  local function passUntil(what, limit)
    for _ = 1, limit do
      if what() then return end
      pass()
    end
  end
  passUntil(function() return widget.connectionReady == true and widget.built == true end, 400)
  for _ = 1, 30 do pass() end
  Stubs.sensors["Gov"] = 2
  Stubs.sensors["ARM"] = 1
  for _ = 1, 20 do pass() end
  Stubs.sensors["Gov"] = 4
  Stubs.sensors["Thr%"] = 50
  for _ = 1, 60 do pass() end
  -- What comes next comes right after a telemetry read, so the next one is half a second away.
  local readAt = widget._lastTelemetryReadAt
  passUntil(function() return widget._lastTelemetryReadAt ~= readAt end, 20)
  return widget, pass
end

local function runtimeArmed()
  return _G.rfsuite.require("tasks/msp/runtime.lua").getState().lastArmed == true
end

local function disarms(widget)
  local n = 0
  for _, entry in pairs(widget.state.eventLog or {}) do
    if type(entry) == "table" and entry.kind == "disarmed" then n = n + 1 end
  end
  return n
end

-- The link goes `after` passes after the arm sensor says disarmed; 0 is inside the pass that reads it.
local function landing(theme, surface, after)
  local event = surface == "full screen" and 0 or nil
  local tag = string.format("%s, %s, link lost %s", theme, surface,
    after == 0 and "inside the pass that reads the disarm" or string.format("%d passes after the disarm", after))
  local widget, pass = flying(theme, event)
  local inflightTree = widget._treeKind
  check(widget.flightMode == "inflight" and widget.built == true, tag .. ": the dashboard is up in flight",
    tostring(widget.flightMode) .. ", " .. tostring(inflightTree))
  Stubs.sensors["ARM"] = 0
  Stubs.sensors["Gov"] = 0
  Stubs.sensors["Thr%"] = 0
  local voltage = widget.state.voltage
  widget.state.armedTaken = false -- as an arm value the dashboard refuses leaves it
  if after == 0 then
    local events = _G.rfsuite.require("tasks/events/runtime.lua")
    local wakeup, inside = events.wakeup, false
    events.wakeup = function(...)
      wakeup(...)
      if not runtimeArmed() and linkUp then linkUp, inside = false, widget.state.armed == true end
    end
    for _ = 1, 3 do
      if not linkUp then break end
      pass()
    end
    events.wakeup = wakeup
    check(inside, tag .. ": inside -- the dashboard still held the flight as armed when the link went")
  end
  for _ = 1, after do pass() end
  check(not runtimeArmed(), tag .. ": window -- the runtime knows of the disarm")
  if after > 0 then voltage = widget.state.voltage end
  linkUp = false
  check(widget.state.armedTaken == true, tag .. ": taken -- the disarm counts as a reading")
  for _ = 1, 40 do pass() end
  check(widget.flightMode == "offline" and widget.built == true and widget._treeKind == inflightTree,
    tag .. ": summary", tostring(widget.flightMode) .. ", " .. tostring(widget._treeKind))
  local state = widget.state
  check(type(state.lastDisarmAt) == "number" and state.lastFlightEndingVoltage == voltage
    and state.flight ~= nil and state.flight.armed ~= true and (tonumber(state.lastFlightSeconds) or 0) > 0
    and state.flightSeconds == state.lastFlightSeconds,
    tag .. ": landed", string.format("at %s, %s V, %s s", tostring(state.lastDisarmAt),
    tostring(state.lastFlightEndingVoltage), tostring(state.lastFlightSeconds)))
  local last = state.flight and state.flight.last or {}
  check(last.maxCurrent == SENSORS["Curr"] and last.maxRpm == SENSORS["Hspd"] and last.maxVoltage == SENSORS["Vbat"]
    and state.flight.lastSeconds == state.lastFlightSeconds, tag .. ": values", string.format("current %s, headspeed %s, %s s",
    tostring(last.maxCurrent), tostring(last.maxRpm), tostring(state.flight and state.flight.lastSeconds)))
  check(disarms(widget) == 1, tag .. ": history -- one disarm", tostring(disarms(widget)))
  Stubs.releaseCard()
end

local function lostInFlight(theme, surface, gap, oldRow)
  local tag = string.format("%s, %s, link lost in flight%s%s", theme, surface, gap and ", arm sensor read as 0 at that moment" or "",
    oldRow and ", an old second row says disarmed" or "")
  local widget, pass = flying(theme, surface == "full screen" and 0 or nil)
  if gap then
    if oldRow then Stubs.sensors["STAT"], oldRows["STAT"] = 0, true end
    armReadsZero = true
    -- Up to the pass on which the runtime has taken the 0 and the dashboard has not.
    for _ = 1, 3 do
      if not runtimeArmed() then break end
      pass()
    end
    check(not runtimeArmed() and widget.state.armed == true, tag .. ": the runtime took the 0, the dashboard not")
  end
  linkUp = false
  armReadsZero = false
  for _ = 1, 60 do pass() end
  check(widget.flightMode == "inflight" and widget._treeKind == "splash", tag .. ": flight -- the waiting screen stays",
    tostring(widget.flightMode) .. ", " .. tostring(widget._treeKind))
  check(disarms(widget) == 0, tag .. ": history -- no disarm", tostring(disarms(widget)))
  Stubs.releaseCard()
end

-- Two arm sensors in flight: ARM is an old row that says disarmed, STAT says armed and pauses for three
-- passes, between two telemetry reads.
local function oldRowInFlight(theme, gone)
  local widget, pass = flying(theme, nil)
  Stubs.sensors["STAT"] = 1
  Stubs.sensors["ARM"], oldRows["ARM"] = 0, true
  for _ = 1, 30 do pass() end
  local readAt = widget._lastTelemetryReadAt
  for _ = 1, 20 do
    if widget._lastTelemetryReadAt ~= readAt then break end
    pass()
  end
  local before = widget.state.armed == true and widget.flightMode == "inflight"
  oldRows["STAT"] = true
  if gone then Stubs.sensors["STAT"] = nil end
  for _ = 1, 3 do pass() end
  Stubs.sensors["STAT"], oldRows["STAT"] = 1, nil
  for _ = 1, 10 do pass() end
  check(before and widget.state.armed == true and widget.flightMode == "inflight" and disarms(widget) == 0,
    theme .. ": old row -- not taken for a disarm" .. (gone and ", the other sensor gone" or ""), tostring(before) .. ", " .. tostring(widget.flightMode) .. ", " .. disarms(widget))
  Stubs.releaseCard()
end

-- Two arm sensors in flight, both current. In the first case the runtime itself goes by the one that says
-- armed. In the second the runtime's two answers are replaced by a disarm, so that only the sensor behind
-- the telemetry read still says armed.
local function twoRowsInFlight(theme)
  local widget, pass = flying(theme, nil)
  Stubs.sensors["STAT"], Stubs.sensors["ARM"] = 1, 0
  for _ = 1, 10 do pass() end
  check(widget.state.armed == true and widget.flightMode == "inflight" and disarms(widget) == 0,
    theme .. ": two rows -- armed beside disarmed is no disarm", tostring(widget.flightMode) .. ", " .. disarms(widget))
  Stubs.releaseCard()
  widget, pass = flying(theme, nil)
  local runtime = _G.rfsuite.require("tasks/msp/runtime.lua")
  local reading, state = runtime.armedReading, runtime.getState
  runtime.armedReading = function() return false, true end
  runtime.getState = function() local s = state(); s.lastArmed = false; return s end
  for _ = 1, 3 do pass() end
  runtime.armedReading, runtime.getState = reading, state
  check(widget.state.armed == true and disarms(widget) == 0,
    theme .. ": two rows -- a disarm the read's own sensor does not confirm is not taken", tostring(disarms(widget)))
  Stubs.releaseCard()
end

-- The arm sensors are gone from the radio in flight, the link stays. After five seconds the runtime gives
-- its held answer up, which looks like a disarm, and no read can take one.
local function unread(theme)
  local widget, pass = flying(theme, nil)
  Stubs.sensors["ARM"] = nil
  Stubs.sensors["ARMD"] = nil
  for _ = 1, 90 do pass() end
  check(not runtimeArmed(), theme .. ": unread -- the runtime gave the armed state up")
  check(widget.state.armed == true and widget.flightMode == "inflight" and disarms(widget) == 0,
    theme .. ": unread -- the dashboard did not take it for a disarm", tostring(widget.flightMode))
  Stubs.releaseCard()
end

for _, theme in ipairs(themes) do
  for _, surface in ipairs({ "full screen", "zone" }) do
    landing(theme, surface, 0)
    landing(theme, surface, 1)
    landing(theme, surface, 4)
    lostInFlight(theme, surface, false)
    lostInFlight(theme, surface, true)
  end
  lostInFlight(theme, "zone", true, true)
  oldRowInFlight(theme, false)
  oldRowInFlight(theme, true)
  twoRowsInFlight(theme)
  unread(theme)
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
