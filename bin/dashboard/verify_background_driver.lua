-- Who drives the widget state's background work, and who writes the card log, when the RFSuite
-- dashboard widget and the RFSuite Service widget are on the same model. Offline:
--
--   lua5.3 bin/dashboard/verify_background_driver.lua
--   lua5.3 bin/dashboard/verify_background_driver.lua --verbose
--
-- Both widgets' real runtimes are created and called through the entry points EdgeTX calls on a
-- widget that is not on screen (widget.background), one host cycle of the stub clock (0.1 s) per
-- round, in the order the two widgets happen to sit on the screens. The accounting stubs supply
-- EdgeTX, the flight controller and a temporary SD card. Events.wakeup and LogSink.tick are wrapped
-- on the module tables both widgets call through and each call is attributed to the widget whose
-- call is running. What is counted for the card log is who ticks the sink -- the call the dashboard
-- used to leave out for good once a service widget had attached; whether a tick then writes, and
-- what, is lib/log_sink.lua's own business and unchanged here (the option is off in this world).
--
-- What is checked, in one Lua state as on the radio:
--   both widgets      the event runtime is driven by the dashboard alone, never twice in a cycle,
--                     and the dashboard ticks the card log -- in either call order;
--   dashboard gone    the service widget takes the work over within a second, and not at once;
--   service gone      a dashboard that is still running (or added again) ticks the card log;
--   flight clock      an armed flight's clock follows the stub clock through all of the above.
--   left save         the owner drives the shared save's backstop and clears a success notice;
--                     an idle widget does not load the save pipeline, and the one that drove it to
--                     its end lets it go, with the notice kept for the tool; a stop at any instruction
--                     of loading it again costs a pass and never the save.
--
-- The stub clock steps 0.1 s per cycle and the widgets compare float seconds against 0.1 s, so a
-- widget skips some cycles' logic ticks; the checks count cycles and bounds, never exact rates.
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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_background_driver.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

Stubs.clearCard()
Stubs.install(ROOT)
FC.install(Stubs)
Stubs.reset()
FC.reset()
-- A helicopter idling on the bench, as the accounting world has it: the values only have to be
-- plausible and constant.
local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}
for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end

local failures = 0
local checks = 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail and ("  (" .. detail .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

local requireModule = _G.rfsuite.require
local Events = requireModule("tasks/events/runtime.lua")
local Sink = requireModule("lib/log_sink.lua")
assert(type(Events) == "table" and type(Events.wakeup) == "function", "events runtime did not load")
assert(type(Sink) == "table" and type(Sink.tick) == "function", "log sink did not load")

local DashboardRuntime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
local ServiceRuntime = requireModule("widgets/service/runtime.lua")
assert(type(ServiceRuntime) == "table" and type(ServiceRuntime.new) == "function", "service runtime did not load")

-- Attribution: the widget whose call is running.
local caller = "none"
local wakes = { dashboard = 0, service = 0 }
local sinks = { dashboard = 0, service = 0 }
local cycleWakes = 0
local realWakeup, realSinkTick = Events.wakeup, Sink.tick
Events.wakeup = function(...)
  wakes[caller] = (wakes[caller] or 0) + 1
  cycleWakes = cycleWakes + 1
  return realWakeup(...)
end
Sink.tick = function(...)
  sinks[caller] = (sinks[caller] or 0) + 1
  return realSinkTick(...)
end

local function nowSeconds() return getTime() / 100 end

local dashboard = DashboardRuntime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
local service = ServiceRuntime.new({ x = 0, y = 0, w = 200, h = 100 }, {})

-- One host cycle: the clock moves once, then every widget on the model is called once, in screen
-- order. Returns how many times the event runtime ran in the cycle.
local function cycle(order)
  Stubs.tick()
  cycleWakes = 0
  for i = 1, #order do
    local name = order[i]
    caller = name
    if name == "dashboard" then
      dashboard.background(dashboard)
    else
      service.background(service)
    end
    caller = "none"
  end
  return cycleWakes
end

-- Run `n` cycles; returns per-widget counts over the run, the largest number of wakeups any one
-- cycle saw, and the stub time of the first cycle in which each widget ran the event runtime and
-- of the last.
local function run(n, order, onCycle)
  local before = { wd = wakes.dashboard, ws = wakes.service, sd = sinks.dashboard, ss = sinks.service }
  local most, first, last = 0, {}, {}
  for k = 1, n do
    if onCycle then onCycle(k) end
    local wd, ws = wakes.dashboard, wakes.service
    local c = cycle(order)
    if c > most then most = c end
    local t = nowSeconds()
    if wakes.dashboard > wd then first.dashboard = first.dashboard or t; last.dashboard = t end
    if wakes.service > ws then first.service = first.service or t; last.service = t end
  end
  return {
    dashboard = wakes.dashboard - before.wd, service = wakes.service - before.ws,
    sinkDashboard = sinks.dashboard - before.sd, sinkService = sinks.service - before.ss,
    most = most, first = first, last = last,
  }
end

local function flightSeconds()
  local session = _G.rfsuite and _G.rfsuite.session
  local flight = session and session.flight
  return flight and tonumber(flight.seconds) or nil
end

-- Warm-up: both widgets, the dashboard first. The link comes up and the connect chain runs.
run(60, { "dashboard", "service" })

-- Arm, and let the arm edge open the flight record.
Stubs.sensors["ARM"] = 1
Stubs.sensors["ARMD"] = 1
run(20, { "dashboard", "service" })
local flightStart, clockStart = flightSeconds(), nowSeconds()
check(flightStart ~= nil, "control: the arm edge opened a flight record", "seconds=" .. tostring(flightStart))

-- Both widgets on the model, the dashboard first in each cycle.
local a = run(100, { "dashboard", "service" })
check(a.dashboard > 0, "control: the dashboard ran the event runtime with both widgets on the model",
  "dashboard=" .. a.dashboard)
check(a.service == 0, "both widgets, dashboard first: the service widget does not run the event runtime as well",
  "dashboard=" .. a.dashboard .. " service=" .. a.service)
check(a.most <= 1, "both widgets, dashboard first: the event runtime runs at most once per cycle",
  "most in one cycle=" .. a.most)
check(a.sinkDashboard > 0, "both widgets, dashboard first: the dashboard ticks the card log",
  "dashboard=" .. a.sinkDashboard .. " service=" .. a.sinkService)
check(a.sinkService == 0, "both widgets, dashboard first: the service widget leaves the card log tick to it",
  "service=" .. a.sinkService)

-- The same, the service widget first in each cycle (it sits on an earlier screen, or in the top bar).
local b = run(100, { "service", "dashboard" })
check(b.dashboard > 0, "control: the dashboard ran the event runtime, service widget first", "dashboard=" .. b.dashboard)
check(b.service == 0, "both widgets, service first: the service widget does not run the event runtime as well",
  "dashboard=" .. b.dashboard .. " service=" .. b.service)
check(b.most <= 1, "both widgets, service first: the event runtime runs at most once per cycle",
  "most in one cycle=" .. b.most)
check(b.sinkService == 0, "both widgets, service first: the service widget leaves the card log tick to the dashboard",
  "service=" .. b.sinkService)

-- The dashboard is taken off the model (or its script has stopped): only the service widget is
-- called from here on. It has to notice and take the work over -- not on the next cycle, and
-- within the flight clock's largest step (one second), so the flight loses no time.
local dashboardLast = nowSeconds()
local c = run(100, { "service" })
local takeover = c.first.service and (c.first.service - dashboardLast) or nil
check(takeover ~= nil, "dashboard gone: the service widget takes the background work over",
  "service wakeups=" .. c.service)
check(takeover == nil or takeover <= 1.0 + 1e-6, "dashboard gone: the take-over comes within one second",
  "after " .. tostring(takeover) .. " s")
check(takeover == nil or takeover > 0.15, "dashboard gone: the service widget does not take over on the very next cycle",
  "after " .. tostring(takeover) .. " s")
check(c.service >= 50, "dashboard gone: the service widget keeps driving on its own", "service wakeups=" .. c.service)
check(c.sinkService > 0, "dashboard gone: the service widget ticks the card log", "service=" .. c.sinkService)

-- The flight clock through both widgets and the hand-over: neither doubled nor dropped.
local flightNow, clockNow = flightSeconds(), nowSeconds()
local credited = (flightNow or 0) - (flightStart or 0)
local elapsed = clockNow - clockStart
check(flightNow ~= nil and math.abs(credited - elapsed) <= 0.25,
  "flight clock: an armed flight is credited the time that passed, through both widgets and the hand-over",
  string.format("credited %.2f s of %.2f s", credited, elapsed))

-- The service widget is taken off the model, and a dashboard is placed again. The service widget
-- had attached to the MSP runtime while it drove, and EdgeTX gives a removed widget no call to
-- detach with.
Stubs.sensors["ARM"] = 0
Stubs.sensors["ARMD"] = 0
dashboard = DashboardRuntime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
local d = run(60, { "dashboard" })
check(d.dashboard > 0, "control: the dashboard alone runs the event runtime", "dashboard=" .. d.dashboard)
check(d.sinkDashboard > 0, "service widget gone: the dashboard ticks the card log",
  "dashboard=" .. d.sinkDashboard)

-- The widgets' ordinary background work has no reason to load a save pipeline. Load it here as
-- the page would when it starts a save, then leave the tool behind and drive the real shared run.
check(not (_G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline), "idle background does not load the save pipeline")
local Pipeline = requireModule("tasks/msp/save_pipeline.lua")
local shared = _G.rfsuite.tasks.savePipeline
local saveWakes = { dashboard = 0, service = 0 }
local realSaveWakeup = Pipeline.wakeup
Pipeline.wakeup = function(...)
  saveWakes[caller] = (saveWakes[caller] or 0) + 1
  return realSaveWakeup(...)
end
-- The widget that drove a save lets the module go. The counted instance goes back into the cache for the
-- next case, where the page that starts a save would have loaded one.
local PIPELINE_PATH = _G.rfsuite.paths.core .. "/tasks/msp/save_pipeline.lua"
local function held() return _G.rfsuite.modules[PIPELINE_PATH] ~= nil end
local function putBack() _G.rfsuite.modules[PIPELINE_PATH] = Pipeline end

-- No request can leave the stub transport here. Advance the real run to its documented 30 s
-- backstop so a successful queue reply cannot stand in for the time-driven background wakeup.
local realPush = Stubs.onPush
Stubs.onPush = function() return false end
local function startOverdueSave()
  putBack()
  local ok, err = Pipeline.start({ pageId = "background-test", steps = {}, reboot = false })
  assert(ok, tostring(err))
  assert(shared.run and shared.run.phaseStart, "control: the shared save did not start")
  shared.run.phaseStart.at = nowSeconds() - 31
end

startOverdueSave()
run(20, { "dashboard", "service" })
check(shared.run == nil and shared.outcome and shared.outcome.result.status == "timeout",
  "control: dashboard ownership finishes the overdue save")
check(saveWakes.dashboard > 0 and saveWakes.service == 0,
  "dashboard owner: service leaves the save wakeup to it")
check(not held(), "dashboard owner: the ended save's module is let go")
check(requireModule("tasks/msp/save_pipeline.lua").hasOutcome(), "a module loaded again still has the notice")
Pipeline.dismiss()

startOverdueSave()
saveWakes.dashboard, saveWakes.service = 0, 0
run(20, { "service" })
check(shared.run == nil and shared.outcome and shared.outcome.result.status == "timeout",
  "service takeover: the overdue save finishes without a dashboard or tool")
check(saveWakes.service > 0 and saveWakes.dashboard == 0, "service takeover: it owns the save wakeup")
check(not held(), "service takeover: the ended save's module is let go")

-- The success notice's expiry and the ended run's outstanding queue cleanup are independently
-- driven even though no save remains active. Leave a non-expiring notice alone.
for _, name in ipairs({ "service", "dashboard" }) do
  Pipeline.reset()
  putBack()
  shared.outcome = { status = "done", result = { status = "done", saved = true }, clearAt = nowSeconds() + 3 }
  run(10, { name })
  check(shared.outcome ~= nil and held(), name .. ": the module stays while a success notice still has to clear")
  shared.outcome.clearAt = nowSeconds() - 1
  run(10, { name })
  check(shared.outcome == nil and not held(), name .. ": expired success notice clears without the tool")
  putBack()
  shared.owedClear = "background-test"
  run(10, { name })
  check(shared.owedClear == nil and not held(), name .. ": ended run's owed queue cleanup completes")
  -- A restart owed behind a stored write, too late to be sent: the pilot is told, whichever widget drives.
  putBack()
  shared.owedRestart = { result = { status = "done", saved = true, pageId = "background-test" }, at = nowSeconds() - 60 }
  run(10, { name })
  local told = shared.outcome and shared.outcome.result
  check(shared.owedRestart == nil and told and told.reboot == true and told.rebootProven ~= true,
    name .. ": an owed restart that comes too late is told")
end

shared.outcome = { status = "failed", result = { status = "failed", saved = false } }
local notice = shared.outcome
local before = saveWakes.service
run(10, { "service" })
check(shared.outcome == notice and saveWakes.service == before, "service: persistent notice does not drive an idle save")
Pipeline.reset()

-- The module is not in memory and a save is there to drive. EdgeTX's instruction limit may stop the pass at any
-- instruction of the load or behind it: the run stays, and a later pass ends it and tells the pilot.
do
  local function upvalue(fn, wanted, seen)
    if type(fn) ~= "function" or seen[fn] then return nil end
    seen[fn] = true
    local nested = {}
    for i = 1, 255 do
      local name, value = debug.getupvalue(fn, i)
      if not name then break end
      if name == wanted then return value end
      nested[#nested + 1] = value
    end
    for i = 1, #nested do
      local found = upvalue(nested[i], wanted, seen)
      if found ~= nil then return found end
    end
  end
  -- Compiled once each: the sweep loads the module and what it needs some thousand times, and running the chunk is
  -- what a load is about here.
  local realLoad, compiled = _G.loadScript, {}
  _G.loadScript = function(path, ...)
    if compiled[path] == nil then compiled[path] = realLoad(path, ...) end
    return compiled[path]
  end
  for name, widget in pairs({ dashboard = dashboard, service = service }) do
    local drive = assert(upvalue(widget.background, "driveLeftSave", {}), name .. ": driveLeftSave not found")
    local at, stops, lost, whole = 0, 0, nil, nil
    repeat
      at = at + 1
      Pipeline.reset()
      startOverdueSave()
      _G.rfsuite.modules[PIPELINE_PATH] = nil
      local stopped = false
      pcall(function()
        debug.sethook(function() debug.sethook() stopped = true error("CPU limit", 0) end, "", at)
        drive()
        debug.sethook()
      end)
      debug.sethook()
      if stopped then
        stops = stops + 1
        for _ = 1, 3 do if shared.run or shared.owedClear then pcall(drive) end end
      else
        whole = at
      end
      -- Ended and told as not stored, which is what this overdue save is, with nothing owed any more.
      local result = shared.outcome and shared.outcome.result
      if shared.run ~= nil or shared.owedClear ~= nil or not result or result.saved
        or not (result.status == "timeout" or result.status == "failed") then
        lost = lost or at
      end
    until not stopped or at > 20000
    check(whole ~= nil and stops > 200, name .. ": every instruction of the load and the drive was stopped once (control)", stops)
    check(lost == nil, name .. ": a stop while the module loads again loses no save", "first at " .. tostring(lost))
    check(whole < 5000, name .. ": loading it again and driving the save stays far inside one pass", whole .. " instructions")

    -- The same for a save that is stored: the commit's answer comes while the module is out of memory. The result is
    -- told once, stands until its notice clears, and the module leaves again.
    local wrong
    at, stops = 0, 0
    repeat
      at = at + 1
      Pipeline.reset()
      putBack()
      local told = {}
      assert(Pipeline.start({ pageId = "background-test", steps = {}, reboot = false,
        onDone = function(result) told[#told + 1] = result end }))
      -- The question in front of it: the clock is not set, so the store goes out without another one.
      local question = assert(shared.run.waitsFor, "control: the question is not waited for")
      question.processReply(question, { 0, 0 })
      local commit = assert(shared.run.waitsFor, "control: the commit is not waited for")
      assert(commit ~= question and commit.command == 250, "control: another request than the commit is waited for")
      local client = shared.run.client
      local stopped = false
      local function stoppedDrive()
        _G.rfsuite.modules[PIPELINE_PATH] = nil
        pcall(function()
          debug.sethook(function() debug.sethook() stopped = true error("CPU limit", 0) end, "", at)
          drive()
          debug.sethook()
        end)
        debug.sethook()
      end
      stoppedDrive()
      local waiting = shared.run ~= nil and shared.outcome == nil
      commit.processReply(commit, {})
      local result = shared.outcome and shared.outcome.result
      local stored = shared.run == nil and result ~= nil and result.saved == true and #told == 1 and told[1] == result
      stoppedDrive()
      local stands = shared.outcome ~= nil and shared.outcome.result == result
      if stands then shared.outcome.clearAt = nowSeconds() - 1 end
      stoppedDrive()
      for _ = 1, 2 do if shared.outcome then pcall(drive) end end
      if stopped then stops = stops + 1 end
      if not (waiting and stored and stands and shared.outcome == nil and #told == 1) then wrong = wrong or at end
      requireModule("tasks/msp/runtime.lua").getState().queue:clear(client)
    until not stopped or at > 20000
    check(stops > 200, name .. ": every instruction beside the stored save was stopped once (control)", stops)
    check(wrong == nil, name .. ": a save stored while the module loads again is told once and its notice clears",
      "first at " .. tostring(wrong))
  end
  _G.loadScript = realLoad
  Pipeline.reset()
end

-- Once armed, the normal runtime must still refuse writes. The service can drive notice expiry
-- while armed without sending any MSP request. Test the actual CRSF push boundary.
local pushes = 0
putBack()
Stubs.onPush = function() pushes = pushes + 1; return false end
local ok, err = Pipeline.start({ pageId = "background-arming-test", steps = {}, reboot = false })
assert(ok, tostring(err))
check(shared.run ~= nil, "control: a service-driven save is active before arming")
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 1, 1
run(20, { "service" })
check(requireModule("tasks/msp/runtime.lua").getState().lastArmed == true,
  "control: service runtime detected arming")
check(pushes == 0, "armed service: an already active save sends no MSP traffic")
Pipeline.reset()
pushes = 0
shared.outcome = { status = "done", result = { status = "done", saved = true }, clearAt = nowSeconds() - 1 }
run(10, { "service" })
check(shared.outcome == nil and pushes == 0, "armed service: save notice clears without MSP traffic")
Pipeline.wakeup = realSaveWakeup
Stubs.onPush = realPush

Events.wakeup, Sink.tick = realWakeup, realSinkTick
Stubs.releaseCard()

if verbose then
  print(string.format("both/dashboard first: wakeups dashboard=%d service=%d; service first: dashboard=%d service=%d",
    a.dashboard, a.service, b.dashboard, b.service))
end
if failures > 0 then
  print(string.format("%d of %d background-driver checks failed", failures, checks))
  os.exit(1)
end
print(string.format("%d background-driver checks, 0 failures", checks))
