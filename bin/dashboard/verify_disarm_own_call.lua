-- The call that takes in a disarm closes the flight and loads nothing; the flight log stands one call later. Offline:
--
--   lua5.3 bin/dashboard/verify_disarm_own_call.lua
--   lua5.3 bin/dashboard/verify_disarm_own_call.lua --verbose
--
-- Where the radio calls the widget only every half second or later, the call that takes in the disarm also carries the
-- dashboard's telemetry read and the announcements. The code of the disarm's tasks loaded beside them brought that call
-- close to the instruction limit of EdgeTX, and a stop in the functions of the standing screen switches the widget off.
--
-- The dashboard's real runtime runs in the accounting world (bin/accounting/stubs) with the flight log switched on: armed,
-- flown, disarmed, with calls 0.1 s and 0.5 s apart and the disarm at five places of the read's cadence.
--
-- What is checked, counted in the calls that run the event runtime (a call that builds a scene does not):
--   light     the call of the disarm loads no file under tasks/events/ondisarm/ and no runner;
--   closed    the flight's record is closed in that call: `last` holds the flight, and neither its values nor its length
--             change behind it, whatever the sensors say then;
--   logged    the flight log's line is written in the very next call, once, with the flight's highest current;
--   whole     the disarm's other tasks run behind it to the end, none fails, and the Tune Advisor's numbers are owed;
--   again     armed again in the call behind the disarm, the first flight stays the last one, the new one has a record of
--             its own, and it is logged at its own disarm; armed again one call later, both flights are logged. The
--             second disarm finds its tasks loaded and done from the first one and runs them all again;
--   lost      with the link gone right behind the disarm the line is written all the same;
--   stopped   a close that is stopped in the call of the disarm is made again in that same call, and one that raises
--             there twice in the next one, before the log is written;
--             stopped at any single instruction and made again, it leaves the whole flight in `last`, and the next flight
--             tells the number of flights and their time with it in them, once; and a start of the tasks that is stopped
--             still runs them;
--   unloaded  where the event runtime could not load the flight record at its first try, a flight that was opened later is
--             closed at its disarm all the same.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_disarm_own_call.lua [--verbose]\n")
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

local realOpen = io.open
local linkUp = true
local loaded = {}
local refuseRecord = false

-- A dashboard in flight, its calls `gap` tenths of a second apart. Returns the call and what the tests look at.
local function flying(gap, pad)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  -- The flight controller answers the two reads that follow a disarm.
  FC.loadReplies(ROOT .. "/src/rfsuite/tasks/msp/api", { "flight_stats.lua", "dataflash_summary.lua" })
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  linkUp = true
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    if Stubs.sensors[name] ~= nil and not linkUp then return 0 end
    return stubValue(name)
  end
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil then return nil end
    return value, linkUp, linkUp
  end
  _G.getDateTime = function() return { year = 2026, mon = 1, day = 1, hour = 12, min = 0, sec = 0 } end
  -- The stub answers fstat for the preference files only; the flight log verifies its own write.
  local stubFstat = _G.fstat
  _G.fstat = function(path, ...)
    if type(path) == "string" and string.find(path, "flightlog", 1, true) then
      local f = realOpen(path, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size, attrib = 0, time = { year = 2026, mon = 1, day = 1, hour = 12, min = 0, sec = 0 } }
    end
    return stubFstat(path, ...)
  end
  local load = _G.loadScript
  _G.loadScript = function(path, ...)
    loaded[#loaded + 1] = path
    if refuseRecord and string.find(path, "telemetry/flight_record", 1, true) then
      refuseRecord = false
      return nil, "refused"
    end
    return load(path, ...)
  end

  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  local flightlog = { enabled = true, min_seconds = 5, ask_on_connect = false, set_fc_profile = false }
  widget.preferences.flightlog = flightlog
  _G.rfsuite.preferences.flightlog = flightlog
  for _ = 1, 400 do Stubs.tick() widget.refresh(widget, nil, nil) end

  _G.rfsuite.session.batteryConfig = { batteryCellCount = 6 }
  local Events = _G.rfsuite.require("tasks/events/runtime.lua")
  local woke, wakeup = 0, Events.wakeup
  Events.wakeup = function(...) woke = woke + 1 return wakeup(...) end

  local w = { Events = Events, calls = 0 }
  -- One call that runs the event runtime; a call that builds a scene comes in between and counts for nothing.
  function w.call()
    loaded = {}
    local before = woke
    for _ = 1, 20 do
      for _ = 1, gap do Stubs.tick() end
      widget.refresh(widget, nil, nil)
      if woke ~= before then return end
    end
    error("the event runtime does not run any more")
  end
  function w.flight() return _G.rfsuite.session.flight end
  -- The lines of the flight log on the card, without its header.
  function w.lines()
    local FlightLog = _G.rfsuite.require("lib/flight_log.lua")
    local f = realOpen(FlightLog.csvPath(), "rb")
    if not f then return {} end
    local out = {}
    for line in string.gmatch(f:read("a"), "[^\r\n]+") do if string.find(line, "^%d%d%d%d") then out[#out + 1] = line end end
    f:close()
    return out
  end
  -- One column of the log's last line, by the name in its header.
  function w.column(name)
    local FlightLog = _G.rfsuite.require("lib/flight_log.lua")
    local lines, at, n = w.lines(), nil, 0
    for column in string.gmatch(FlightLog.CSV_HEADER, "[^,\n]+") do n = n + 1 if column == name then at = n end end
    n = 0
    for value in string.gmatch((lines[#lines] or "") .. ",", "([^,]*),") do n = n + 1 if n == at then return tonumber(value) end end
  end
  -- Runs what is left of the disarm's tasks; true where all of them ended with what they were to do.
  function w.finish()
    for _ = 1, 120 do
      if Events.edgeChainActive() == nil then break end
      w.call()
    end
    -- The tasks belong to the widget, and the runner answers for whoever asks.
    local session, asked = _G.rfsuite.session, _G.rfsuite.session.event_context
    session.event_context = "widget"
    local at = _G.rfsuite.tasks.events.ondisarm.getProgress()
    session.event_context = asked
    local capture = _G.rfsuite.session.tuneCapture
    return Events.edgeChainActive() == nil and at.total >= 4 and at.done == at.total and at.failed == 0
      and capture ~= nil and capture.pending == true,
      string.format("%s of %s, %s failed, owed %s", tostring(at.done), tostring(at.total), tostring(at.failed), tostring(capture and capture.pending))
  end
  function w.arm(current)
    Stubs.sensors["Gov"], Stubs.sensors["ARM"], Stubs.sensors["Curr"], Stubs.sensors["Thr%"] = 4, 1, current, 40
  end
  function w.disarm() Stubs.sensors["Gov"], Stubs.sensors["ARM"], Stubs.sensors["Thr%"] = 0, 0, 0 end
  -- The calls until the event runtime has seen the switch.
  function w.seen(armed)
    local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
    for n = 1, 40 do
      w.call()
      if Msp.getState().lastArmed == armed then return n end
    end
    error("the switch was not seen")
  end
  w.arm(31)
  w.seen(true)
  for _ = 1, math.ceil(80 / gap) + pad do w.call() end
  assert(w.flight().armed == true, "control: no flight")
  return w
end

local function loads(what)
  local out = {}
  for _, path in ipairs(loaded) do if string.find(path, what, 1, true) then out[#out + 1] = string.match(path, "[^/]+/[^/]+$") end end
  return out
end

-- A copy of what a finished flight holds, to compare with.
local function picture(flight)
  local out = { "seconds=" .. tostring(flight.lastSeconds) }
  for k, v in pairs(flight.last) do out[#out + 1] = tostring(k) .. "=" .. tostring(v) end
  table.sort(out)
  return table.concat(out, " ")
end

for _, gap in ipairs({ 1, 5 }) do for pad = 0, 4 do
  local tag = string.format("%.1f s apart, place %d: ", gap / 10, pad)
  local w = flying(gap, pad)
  w.disarm()
  w.seen(false)
  local flight = w.flight()
  local early = loads("tasks/events/ondisarm/")
  for _, one in ipairs(loads("tasks/events/common/runner")) do early[#early + 1] = one end
  check(#early == 0, tag .. "light -- the call of the disarm loads none of its tasks' code", table.concat(early, " "))
  check(flight.armed == false and flight.last.maxCurrent == 31 and flight.lastCells == 6,
    tag .. "closed -- the flight's record is closed in that call",
    string.format("%s %s %s", tostring(flight.armed), tostring(flight.last.maxCurrent), tostring(flight.lastCells)))
  check(w.Events.edgeChainActive() == "ondisarm", tag .. "the tasks count as running from that call on")
  check(#w.lines() == 0, tag .. "control -- the line is not there yet")
  local held = picture(flight)
  Stubs.sensors["Curr"], Stubs.sensors["Vbat"], Stubs.sensors["EscT"] = 90, 3, 120
  w.call()
  check(#w.lines() == 1 and w.column("curr_max") == 31, tag .. "logged -- the line is written in the very next call",
    w.lines()[1] or "no line")
  local whole, how = w.finish()
  check(whole, tag .. "whole -- the other tasks run behind it to the end", how)
  check(#w.lines() == 1, tag .. "one flight, one line", tostring(#w.lines()))
  check(picture(w.flight()) == held, tag .. "closed -- the flight's figures stay those of the disarm")
end end

for _, behind in ipairs({ 0, 1 }) do
  local tag = "armed again " .. (behind == 0 and "in the next call: " or "one call later: ")
  local w = flying(5, 0)
  w.disarm()
  w.seen(false)
  for _ = 1, behind do w.call() end
  w.arm(52)
  local n = w.seen(true)
  check(n == 1, "control -- " .. tag .. "the arming is seen at once", tostring(n))
  local flight = w.flight()
  check(flight.armed == true and flight.last.maxCurrent == 31 and flight.lastSeconds >= 5,
    tag .. "the first flight is the last one, and the new one has its own record",
    string.format("%s %s %s", tostring(flight.armed), tostring(flight.last.maxCurrent), tostring(flight.lastSeconds)))
  for _ = 1, 18 do w.call() end
  w.disarm()
  w.seen(false)
  check(w.flight().last.maxCurrent == 52 and w.flight().armed == false, tag .. "the second flight is closed at its own disarm",
    tostring(w.flight().last.maxCurrent))
  w.call()
  check(#w.lines() == behind + 1 and w.column("curr_max") == 52,
    tag .. (behind == 0 and "the second flight is logged" or "both flights are logged"), tostring(#w.lines()) .. " " .. tostring(w.lines()[#w.lines()]))
  local whole, how = w.finish()
  check(whole, tag .. "the second disarm's tasks run to the end", how)
end

for _, gap in ipairs({ 1, 5 }) do
  local w = flying(gap, 0)
  w.disarm()
  w.seen(false)
  linkUp = false
  w.call()
  check(#w.lines() == 1 and w.flight().last.maxCurrent == 31,
    string.format("%.1f s apart, the link gone right behind the disarm: lost -- the line is written all the same", gap / 10), tostring(#w.lines()))
end

do
  local w = flying(5, 0)
  local Record = _G.rfsuite.require("tasks/events/telemetry/flight_record.lua")
  local close, stops = Record.close, 0
  Record.close = function(...)
    stops = stops + 1
    if stops == 1 then error("CPU limit", 0) end
    return close(...)
  end
  w.disarm()
  w.seen(false)
  check(stops == 2 and w.flight().armed == false and w.flight().last.maxCurrent == 31,
    "stopped -- a close that is stopped in the call of the disarm is made again in that same call", tostring(stops))
  w.call()
  check(w.flight().armed == false and w.flight().last.maxCurrent == 31 and #w.lines() == 1 and w.column("curr_max") == 31,
    "stopped -- the next call logs the flight with its values", w.lines()[1] or "no line")
  Record.close = close
  w.finish()

  -- The second landing finds the tasks loaded and done; a stop as they are set back must not leave them done.
  w.arm(52)
  w.seen(true)
  for _ = 1, 18 do w.call() end
  local runner = _G.rfsuite.tasks.events.ondisarm
  local reset, tries = runner.resetAllTasks, 0
  runner.resetAllTasks = function(...)
    tries = tries + 1
    if tries == 1 then error("CPU limit", 0) end
    return reset(...)
  end
  w.disarm()
  w.seen(false)
  check(tries == 0, "control -- the tasks are not set back in the call of the disarm", tostring(tries))
  w.call()
  check(tries == 2 and #w.lines() == 2 and w.column("curr_max") == 52, "stopped -- a stopped start of the tasks is made again, and the flight is logged",
    tostring(tries) .. " " .. tostring(#w.lines()))
  runner.resetAllTasks = reset
  local whole, how = w.finish()
  check(whole, "stopped -- and its other tasks run to the end", how)

  -- The close alone, stopped at each of its instructions in turn and made again, for a flight that counts and for one too short
  -- to. What it counted is read in the next flight, without a count of the flight controller's.
  local session = _G.rfsuite.session
  local function nextFlight()
    session.flightcount, session.totalflighttime = nil, nil
    Record.open()
    Record.wakeup(true, true)
    return w.flight()
  end
  for seconds, counts in pairs({ [100] = 1, [0.5] = 0 }) do
    local at, lost = 0, {}
    local flight = nextFlight()
    while true do
      at = at + 1
      local record, count, total = { maxCurrent = at }, flight.flights, flight.totalSeconds
      flight.current, flight.seconds = record, seconds
      local n, stopped = 0, false
      debug.sethook(function()
        if stopped or not string.find(debug.getinfo(2, "S").source, "telemetry/flight_record.lua", 1, true) then return end
        n = n + 1
        if n == at then stopped = true error("CPU limit", 0) end
      end, "", 1)
      local ok, err = pcall(close)
      debug.sethook()
      if not stopped then
        check(ok and at > 20, "control -- the close was stopped at every one of its instructions", tostring(at - 1) .. " " .. tostring(err))
        break
      end
      close()
      local whole = flight.armed == false and flight.last == record and flight.lastSeconds == seconds and flight.lastCells == 6
        and flight.current ~= record and next(flight.current) == nil and flight.seconds == 0
      flight = nextFlight()
      if not whole or flight.flights ~= count + counts or flight.totalSeconds ~= total + seconds then lost[#lost + 1] = at end
    end
    check(#lost == 0, "stopped -- wherever the close is stopped, a flight of " .. seconds .. " s is whole and counted once", table.concat(lost, " "))
  end
end

do
  local w = flying(5, 0)
  local Record = _G.rfsuite.require("tasks/events/telemetry/flight_record.lua")
  local close, calls = Record.close, 0
  Record.close = function(...)
    calls = calls + 1
    if calls <= 2 then error("a fault", 0) end
    return close(...)
  end
  w.disarm()
  w.seen(false)
  check(calls == 2 and w.flight().armed == true, "control -- the close raises twice in the call of the disarm", tostring(calls))
  w.call()
  check(calls == 3 and w.flight().armed == false and w.flight().last.maxCurrent == 31 and #w.lines() == 1 and w.column("curr_max") == 31,
    "raised -- the next call closes the flight and then logs it with its values", w.lines()[1] or "no line")
end

do
  refuseRecord = true
  local w = flying(5, 0)
  check(refuseRecord == false, "control -- the first load of the flight record was refused")
  w.disarm()
  w.seen(false)
  check(w.flight().armed == false, "unloaded -- the flight opened since is closed at its disarm")
  w.call()
  check(#w.lines() == 1, "unloaded -- and its line is written", tostring(#w.lines()))
end

Stubs.releaseCard()
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
