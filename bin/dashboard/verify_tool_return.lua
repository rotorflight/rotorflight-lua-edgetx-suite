-- A tool closed in the dashboard is given back by the dashboard's own passes, so that it opens again without
-- a full collection. Offline:
--
--   lua5.3 bin/dashboard/verify_tool_return.lua
--   lua5.3 bin/dashboard/verify_tool_return.lua --verbose
--
-- The real dashboard, MSP runtime, tool host and tool run on the accounting stubs, at full screen, one host cycle
-- of the stub clock per pass. Lua's own collector is stopped, so nothing but the calls under test gives anything back.
--
-- What is checked, on two themes: the closed tool is gone after a number of passes and the next open collects nothing.
-- No step is taken before the arming sensor has said "disarmed" behind the close, nor on a pass that builds or reads
-- the telemetry, before the dashboard stands, for a second behind a touch, or while armed, the pass that learns of the
-- arming included. A touch counts on whatever pass it comes. An arming ends it, whoever saw it and when: also one that came
-- and went between two shares, off screen or in a pass that was stopped. A link that goes ends the steps. No pass with steps is dearer in
-- instructions than the dearest one without, or near the 20 000 a widget call may take. A share ends with the step that
-- used up its time, a stop inside it is made good by the next pass, and a tool something still holds is given up after
-- 30 s. Which figure of free memory lets a tool open on top of the last one's garbage. A finger resting on a control
-- while shares are taken still presses it. The log line tells a dear end of the marking from dear freeing.
-- No time of a radio is measured. Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_tool_return.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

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

local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local apiFiles = {}
do
  local pipe = assert(io.popen('ls -1 "' .. API_DIR .. '" 2>/dev/null'))
  for line in pipe:lines() do
    local name = string.match(line, "^[%w_]+%.lua")
    if name then apiFiles[#apiFiles + 1] = name end
  end
  pipe:close()
  table.sort(apiFiles)
  assert(#apiFiles > 0, "no MSP api modules found under " .. API_DIR)
end


-- The radio's side of the arming sensor. The flight controller sends the value at once when it changes and every 3 s while it
-- stands. EdgeTX calls it fresh for a third of a second, and old once the link is gone or nothing has come for 20 s.
-- `radio.silent`: the sensor sends nothing more, and the value it had stays. The model's own arming is Stubs.sensors.ARM.
local radio = { rssi = 90 }
local function installRadio()
  radio.rssi, radio.silent, radio.value, radio.at = 90, false, nil, nil
  _G.getRSSI = function() return radio.rssi, 45, 42 end
  local stubValue = _G.getValue
  local function arm()
    local now, real = getTime(), Stubs.sensors["ARM"]
    if radio.rssi > 0 and not radio.silent and real ~= nil
        and (real ~= radio.value or radio.at == nil or now - radio.at >= 300 or now < radio.at) then
      radio.value, radio.at = real, now
    end
    return radio.value, now
  end
  _G.getValue = function(name)
    if name ~= "ARM" and name ~= "ARMD" then return stubValue(name) end
    return radio.rssi > 0 and arm() or 0
  end
  _G.getSourceValue = function(name)
    if name ~= "ARM" then
      if name == "ARMD" then return nil end
      return Stubs.sensors[name], radio.rssi > 0, radio.rssi > 0
    end
    local value, now = arm()
    if value == nil then return nil end
    local on = radio.rssi > 0
    return value, on and now - radio.at < 2000, on and now - radio.at <= 32
  end
end

local realCollect = collectgarbage
local steps, collects, wrong = 0, 0, {}
local readBefore = nil
local widget, stepHook, afterStep

-- Counts the collector calls of the suite, and looks at what the dashboard is doing at each step.
local function watchCollector()
  steps, collects, wrong = 0, 0, {}
  _G.collectgarbage = function(opt, ...)
    if opt == nil or opt == "collect" then collects = collects + 1 end
    if opt == "step" then
      steps = steps + 1
      if (... or 0) ~= 0 then wrong[#wrong + 1] = "more than the smallest step" end
      if widget._job ~= nil then wrong[#wrong + 1] = "a build is due" end
      if widget.built ~= true then wrong[#wrong + 1] = "nothing stands" end
      if widget.state.armed == true or Stubs.sensors["ARM"] == 1 then wrong[#wrong + 1] = "armed" end
      if widget._lastTelemetryReadAt ~= readBefore then wrong[#wrong + 1] = "the telemetry was read" end
      if widget._toolHost ~= nil then wrong[#wrong + 1] = "the tool is open" end
      if stepHook then stepHook() end
      if afterStep then
        local before = realCollect("count")
        local ended = realCollect(opt, ...)
        afterStep(before, realCollect("count"))
        return ended
      end
    end
    return realCollect(opt, ...)
  end
end

local function pass(count, touch)
  for _ = 1, count or 1 do
    Stubs.tick()
    readBefore = widget._lastTelemetryReadAt
    widget.refresh(widget, 0, touch)
  end
end

local function connectedOn(theme)
  _G.collectgarbage = realCollect
  realCollect("restart")
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.installTool()
  for name, value in pairs(SENSORS) do Stubs.sensors[name] = value end
  installRadio()
  stepHook = nil
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  for _ = 1, 600 do
    pass()
    if widget.connectionReady == true and widget.built == true and widget.state.fblConnected == true then break end
  end
  assert(widget.connectionReady == true and widget.state.fblConnected == true, "the dashboard did not connect")
  pass(30)
end

-- Opens the tool as its button does, and closes it. `Host` is this world's tool host, `atOpen` the full collections
-- the open ran before it loaded; the tool's own pages collect as well once it is up, which is not looked at.
local Host
local atOpen
local function visit()
  Host = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
  local Views = assert(_G.rfsuite.require("widgets/dashboard/views.lua"))
  Views.navigate(widget, "openTool")
  local before = collects
  pass(1)
  atOpen = collects - before
  pass(11)
  assert(widget._toolHost ~= nil and widget._toolHost.phase == "run", "the tool is not up")
  Host.abandon(widget, "closed by the check")
end

local function passesUntilGone(limit)
  for n = 1, limit do
    pass()
    if not Host.garbagePending() then return n end
  end
  return nil
end

for _, theme in ipairs({ "system/default", "system/urban" }) do
  -- Left alone, it goes by itself.
  connectedOn(theme)
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  pass(5)
  check(steps == 0 and collects == 0, theme .. ": no step without a closed tool", steps .. " steps")
  visit()
  check(Host.garbagePending(), theme .. ": the closed tool waits")
  local gone = passesUntilGone(200)
  check(gone ~= nil and steps > 0, theme .. ": it is gone", tostring(gone) .. " passes, " .. steps .. " steps")
  check(#wrong == 0, theme .. ": every step on a pass that has nothing else to do", wrong[1])
  check(_G.rfsuite.returnTool == nil, theme .. ": the dashboard is asked for nothing more")
  local before = steps
  pass(10)
  check(steps == before, theme .. ": and takes no further step")
  visit()
  check(atOpen == 0, theme .. ": the next open collects nothing", atOpen)

  -- Armed half way through.
  for _ = 1, 20 do if steps == before then pass() end end
  check(Host.garbagePending() and steps > before, theme .. ": the second one is on its way out", steps - before)
  Stubs.sensors["Gov"], Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 2, 1, 1
  before = steps
  pass(60)
  check(widget.state.armed == true and steps == before and #wrong == 0, theme .. ": no step from the arming on",
    (steps - before) .. " steps, " .. tostring(wrong[1]))
  Stubs.sensors["Gov"], Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 0, 0, 0
  pass(60)
  check(widget.state.armed ~= true and steps == before and _G.rfsuite.returnTool == nil,
    theme .. ": and none behind the disarm, the rest is the radio's", steps - before)
  realCollect("collect")
  check(not Host.garbagePending(), theme .. ": the radio's collector finds it")

  -- A finger on the screen.
  visit()
  pass(6)
  before = steps
  pass(1, { x = 400, y = 200 })
  local at = getTime()
  while getTime() - at < 90 do pass() end
  check(steps == before and Host.garbagePending(), theme .. ": no step for a second behind a touch", steps - before)
  check(passesUntilGone(200) ~= nil, theme .. ": and then it goes on")
  Stubs.releaseCard()
end

-- The dearest pass of a standing dashboard, with a closed tool on its way out and without one.
do
  connectedOn("system/urban")
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  local count
  local limit = 0
  local function dearest(n)
    local worst, shares = 0, 0
    for _ = 1, n do
      local before = steps
      count = 0
      debug.sethook(function() count = count + 1 end, "", 1)
      pass()
      debug.sethook()
      -- A pass with steps counts whatever came behind them, a build queued in it included.
      if steps > before or (widget._job == nil and widget.built == true) then worst = math.max(worst, count) end
      if steps > before then shares, limit = shares + 1, math.max(limit, count) end
    end
    return worst, shares
  end
  local alone = dearest(40)
  visit()
  for _ = 1, 60 do if steps == 0 then pass() end end
  local with, shares = dearest(12)
  check(shares > 5 and with <= alone, "a pass with steps is no dearer than the dearest without",
    with .. " against " .. alone .. ", " .. shares .. " passes with steps")
  -- What EdgeTX asks the scene behind the pass comes on top (bin/accounting: up to 2 500 in the shipped themes).
  check(limit > 0 and limit < 20000 - 2500, "and stays under the limit of a widget call", limit)
  Stubs.releaseCard()
end

-- One share, asked for directly.
do
  connectedOn("system/default")
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  visit()
  for _ = 1, 80 do if steps == 0 then pass() end end
  readBefore = widget._lastTelemetryReadAt
  local share, clock = _G.rfsuite.returnTool, _G.getTime
  assert(type(share) == "function", "no closed tool is waiting")
  local ahead = 0
  _G.getTime = function() return clock() + ahead end
  local function taken(ticksAStep)
    stepHook = function() ahead = ahead + ticksAStep end
    local before = steps
    share(widget, nil)
    stepHook = nil
    return steps - before
  end
  check(taken(90) == 1, "a step that takes 900 ms is the only one of its pass")
  check(taken(1) == 2, "two steps of 10 ms are a share")
  local many = taken(0)
  check(many > 2 and many <= 48, "a share of quick steps is bounded by their count", many)

  widget.inflightFullscreen = true
  check(taken(0) == 0, "none while tuning is up")
  widget.inflightFullscreen = nil
  widget._job = { kind = "scene" }
  check(taken(0) == 0, "none while a build is queued")
  widget._job, widget.built = nil, false
  check(taken(0) == 0, "none before the dashboard stands")
  widget.built = true
  share(widget, { x = 400, y = 200 }, false)
  ahead = ahead + 99
  check(taken(0) == 0, "none 990 ms behind a touch")
  ahead = ahead + 1
  check(taken(1) == 2, "and one again behind a second")
  stepHook = function() error("CPU limit") end
  check(not pcall(share, widget, nil), "control: a stop inside a step comes out of the share")
  check(taken(1) == 2, "and the next pass goes on")

  -- A second dashboard on the same Lua state, its passes between those of the first: neither takes a step on a pass that
  -- read the telemetry, and the other's reads keep neither from its share.
  local first = widget
  local second = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  second.preferences = second.preferences or {}
  second.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  widget = second
  for _ = 1, 600 do pass() if second.connectionReady == true and second.built == true then break end end
  pass(30)
  widget = first
  visit()
  pass(6)
  wrong = {}
  local by = { 0, 0 }
  for _ = 1, 80 do
    -- Both in one tick of the clock, as EdgeTX calls the widgets of one screen.
    Stubs.tick()
    for i, w in ipairs({ first, second }) do
      local before = steps
      widget, readBefore = w, w._lastTelemetryReadAt
      w.refresh(w, 0, nil)
      if steps > before then by[i] = by[i] + 1 end
    end
    if not Host.garbagePending() then break end
  end
  widget = first
  check(#wrong == 0 and by[1] > 0 and by[2] > 0, "two dashboards: both take shares, and none on a pass that read",
    by[1] .. " and " .. by[2] .. ", " .. tostring(wrong[1]))

  -- Something else still holds a part of it: a dropped module, as a save that runs on does.
  assert(passesUntilGone(200))
  local held = {}
  _G.rfsuite.modules[_G.rfsuite.paths.core .. "/app/verify_held.lua"] = held
  visit()
  local heldAt = getTime()
  check(passesUntilGone(200) == nil, "a held part keeps it waiting", type(held))
  local closedAt = heldAt
  ahead = ahead + closedAt + 2950 - getTime()
  pass(1)
  check(_G.rfsuite.returnTool ~= nil, "not given up before 30 s", getTime() - closedAt)
  ahead = ahead + closedAt + 3001 - getTime()
  pass(3)
  check(_G.rfsuite.returnTool == nil, "given up after 30 s")
  _G.getTime = clock
  Stubs.releaseCard()
end

-- A closed tool on its way out, and what the radio can tell of the arming. In every case the model arms in truth, and the
-- control before it shows that steps were under way or would have been.
local function closedTool(before)
  connectedOn("system/default")
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  if before then before() end
  visit()
end
local function untilSteps(limit)
  for n = 1, limit do if steps > 0 then return n - 1 end pass() end
  return steps > 0 and limit or nil
end
do
  closedTool()
  local waited = untilSteps(60)
  check(waited ~= nil, "control: a sensor that says disarmed lets it begin", tostring(waited) .. " passes")
  Stubs.releaseCard()

  -- The model has no arming sensor: the dashboard shows it as disarmed all the time.
  closedTool(function() Stubs.sensors["ARM"], Stubs.sensors["ARMD"], radio.value, radio.at = nil, nil, nil, nil end)
  check(widget.state.armed ~= true, "no arming sensor: the dashboard does not know it as armed")
  pass(120)
  check(steps == 0, "no arming sensor: no step", steps)
  Stubs.releaseCard()

  -- The sensor falls silent, the link goes on, and the model arms. At the close, and with steps under way.
  closedTool(function() radio.silent = true Stubs.sensors["ARM"] = 1 end)
  pass(120)
  check(steps == 0, "a sensor silent since the close: its kept value lets no step begin", steps)
  Stubs.releaseCard()

  closedTool()
  untilSteps(60)
  radio.silent = true
  local at = getTime()
  while getTime() - at < 360 do pass() end
  local before = steps
  pass(60)
  check(steps == before, "a sensor that falls silent on the way: none once its value is 3.5 s old", steps - before)
  Stubs.releaseCard()

  -- A frame from before the close that is written only when the dashboard passes again, and the armed one behind it lost.
  closedTool(function() radio.silent = true end)
  Stubs.sensors["ARM"] = 1
  radio.value, radio.at = 0, getTime()
  pass(120)
  check(steps == 0, "a value written late, right behind the close: no step", steps)
  Stubs.releaseCard()

  -- By the clock: nothing counts in the first second the dashboard stands.
  closedTool()
  local Msp, clock, share = _G.rfsuite.require("tasks/msp/runtime.lua"), _G.getTime, _G.rfsuite.returnTool
  local reading, now = Msp.armedReading, clock() + 1
  local function takes()
    local had = steps
    share(widget, nil, false)
    return steps > had
  end
  _G.getTime = function() return now end
  Msp.armedReading = function() return false, true, true end
  widget.built, widget._job = true, nil
  local early = takes()
  now = now + 100
  early = takes() or early
  now = now + 1
  check(not early and takes(), "a fresh value counts from the first tick behind the first second on, and not before")
  _G.getTime, Msp.armedReading = clock, reading
  Stubs.releaseCard()

  -- The bound itself, by the clock: the last moment a value is called fresh is 0.32 s behind its arrival.
  closedTool()
  untilSteps(60)
  Msp, clock, share = _G.rfsuite.require("tasks/msp/runtime.lua"), _G.getTime, _G.rfsuite.returnTool
  local fresh = true
  reading, now = Msp.armedReading, clock() + 200
  _G.getTime = function() return now end
  Msp.armedReading = function() return false, true, fresh end
  widget.built, widget._job = true, nil
  local first = takes()
  now, fresh = now + 318, false
  local atBound = takes()
  now = now + 1
  check(first and atBound and not takes(), "3.5 s behind the arrival of the value it is over, to the tick")
  _G.getTime, Msp.armedReading = clock, reading
  Stubs.releaseCard()

  -- The link goes with steps under way, the model arms, and the link comes back.
  closedTool()
  untilSteps(60)
  before = steps
  radio.rssi = 0
  Stubs.sensors["ARM"] = 1
  pass(60)
  check(before > 0 and steps == before, "a link that goes: no step without it", steps - before)
  radio.rssi = 90
  pass(60)
  check(steps == before and _G.rfsuite.returnTool == nil, "it is back and the model armed: none, and it is over", steps - before)
  Stubs.releaseCard()

  -- No link at the close, and it comes back with the model disarmed.
  closedTool(function() radio.rssi = 0 end)
  pass(60)
  check(steps == 0, "no link behind the close: no step", steps)
  radio.rssi = 90
  -- The dashboard runs a full collection of its own when a link is lost, so there may be nothing left to begin with.
  check(untilSteps(100) ~= nil or not Host.garbagePending(), "it is back and the model disarmed: it begins, or the tool is gone")
  Stubs.releaseCard()
end

-- Each of the readers alone sees the arming, once, and nobody afterwards: no step then, and none later.
for _, who in ipairs({ "the dashboard", "the MSP runtime", "the sensor of the moment" }) do
  closedTool()
  untilSteps(60)
  local share, before = _G.rfsuite.returnTool, steps
  assert(before > 0 and type(share) == "function" and Host.garbagePending(), "no return under way")
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local passNews, armedReading = Msp.passNews, Msp.armedReading
  widget.state.armed = who == "the dashboard"
  Msp.passNews = function() local a, b, _, armings = passNews() return a, b, who == "the MSP runtime", armings end
  Msp.armedReading = function() return who == "the sensor of the moment", true, true end
  -- The first two are asked on every call, so also behind a read of the telemetry.
  share(widget, nil, who ~= "the sensor of the moment")
  Msp.passNews, Msp.armedReading = passNews, armedReading
  widget.state.armed = false
  pass(60)
  check(steps == before and _G.rfsuite.returnTool == nil, who .. " alone sees the arming: no step, and it is over", steps - before)
  Stubs.releaseCard()
end

-- A touch on a pass that returns ahead of the shares: one that builds, and one that has another thing to do. The control is
-- the same pass without a touch, behind which the steps go on at once.
for _, case in ipairs({ "builds", "closes the first-start tile" }) do
  for _, touch in ipairs({ false, { x = 400, y = 200 } }) do
    closedTool()
    untilSteps(60)
    assert(steps > 0 and Host.garbagePending(), "no return under way")
    local ran = false
    if case == "builds" then
      widget._job = { kind = "check", oneShot = true, step = function() ran = true return true end }
    else
      widget._standbyIntroOwed = true
    end
    local before = steps
    pass(1, touch or nil)
    if case ~= "builds" then ran = widget._standbyIntroOwed == nil end
    check(ran and steps == before and Host.garbagePending(), "a pass that " .. case .. ": it runs, without a step", steps - before)
    local at = getTime()
    while getTime() - at < 90 do pass() end
    if touch then
      check(steps == before and Host.garbagePending(), "touched on a pass that " .. case .. ": no step for a second", steps - before)
      check(passesUntilGone(200) ~= nil, "touched on a pass that " .. case .. ": and then it goes on")
    else
      check(steps > before, "control: behind a pass that " .. case .. " without a touch the steps go on", steps - before)
    end
    Stubs.releaseCard()
  end
end

-- A touch in the pause behind a stopped pass, in which the widget's entry point gives the dashboard no pass. The control is the
-- same pause without a touch.
for _, touch in ipairs({ false, { x = 400, y = 200 } }) do
  closedTool()
  untilSteps(60)
  assert(steps > 0 and Host.garbagePending(), "no return under way")
  local entry = assert(loadfile(ROOT .. "/src/widgets/rfsuite/main.lua"))()
  local refresh, passes = widget.refresh, 0
  widget.refresh = function() passes = passes + 1 end
  local before = steps
  widget._cpuBackoffUntil = getTime() / 100 + 0.2
  Stubs.tick()
  local at = getTime()
  entry.refresh(widget, 0, touch or nil)
  widget.refresh = refresh
  check(passes == 0 and steps == before, "in the pause behind a stopped pass: no pass and no step", passes .. ", " .. (steps - before))
  while getTime() - at < 90 do
    Stubs.tick()
    readBefore = widget._lastTelemetryReadAt
    entry.refresh(widget, 0, nil)
  end
  if touch then
    check(steps == before and Host.garbagePending(), "touched in that pause: no step for a second", steps - before)
    check(passesUntilGone(200) ~= nil, "touched in that pause: and then it goes on")
  else
    check(steps > before, "control: behind that pause without a touch the steps go on", steps - before)
  end
  Stubs.releaseCard()
end

-- The model arms and is disarmed again between two shares, each time told by something else: the sensor off screen; the
-- sensor in a pass that is stopped behind the reading, once behind the MSP runtime and once inside it, ahead of its count; two frames the decoder takes in within one pass, of the arming flags,
-- and of the status word beside flags that say disarmed; one frame off screen with which the link goes, until the decoder has
-- forgotten it. Something holds the tool, so it still waits.
for _, case in ipairs({ "nothing", "off screen", "in a stopped pass", "in a stopped tick",
  "two frames in one pass", "two status words in one pass",
  "with the link gone" }) do
  local held = {}
  closedTool(function() _G.rfsuite.modules[_G.rfsuite.paths.core .. "/app/verify_held.lua"] = held end)
  untilSteps(60)
  assert(steps > 0 and type(held) == "table" and Host.garbagePending(), "no return under way")
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local tick, publish = Msp.tick, _G.setTelemetryValue
  local seen, byTick, before = false, false, nil
  local function offScreen(count)
    for _ = 1, count do
      Stubs.tick()
      widget.background(widget)
      byTick = byTick or Msp.getState().lastArmed == true
    end
  end
  local function frame(id, armed, status)
    Stubs.pushFrame(0x88, status and { 0xEA, 0xC8, id, 0x12, 0x30, 0, 0, 0, armed } or { 0xEA, 0xC8, id, 0x12, 0x02, armed })
  end
  if case == "nothing" then
    -- The decoder goes on taking in what a disarmed model sends.
    for n = 1, 8 do
      frame(n, 0, n % 2 == 0)
      offScreen(5)
    end
  elseif case == "off screen" then
    Stubs.sensors["ARM"] = 1
    offScreen(20)
    seen = byTick
    Stubs.sensors["ARM"] = 0
    offScreen(20)
  elseif case == "in a stopped pass" then
    Stubs.sensors["ARM"] = 1
    Msp.tick = function()
      tick()
      if Msp.getState().lastArmed == true then seen = true error("CPU limit") end
    end
    for _ = 1, 20 do
      Stubs.tick()
      if not pcall(widget.refresh, widget, 0, nil) then break end
    end
    Stubs.sensors["ARM"] = 0
  elseif case == "in a stopped tick" then
    local Armed = _G.rfsuite.require("lib/armed.lua")
    local isArmed, counted = Armed.isArmed, Msp.getState().armings
    Stubs.sensors["ARM"] = 1
    Msp.tick = function()
      Armed.isArmed = function()
        local answer = isArmed()
        if answer then debug.sethook(function() debug.sethook() error("CPU limit") end, "", 15) end
        return answer
      end
      local ok, err = pcall(tick)
      debug.sethook()
      Armed.isArmed = isArmed
      if not ok then
        -- Stopped by this case, behind the answer and ahead of the runtime's own count.
        seen = string.find(tostring(err), "CPU limit", 1, true) ~= nil and Msp.getState().armings == counted
        -- A share in this very pass counts.
        before = before or steps
        error(err, 0)
      end
    end
    for _ = 1, 20 do
      Stubs.tick()
      if not pcall(widget.refresh, widget, 0, nil) then break end
    end
    Stubs.sensors["ARM"] = 0
  else
    local values, status = {}, case == "two status words in one pass"
    _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
      if name == (status and "STAT" or "ARM") then
        values[#values + 1] = value & 1
        -- A share in this very pass counts.
        if value & 1 == 1 then before = before or steps end
        if case == "with the link gone" and value == 1 then radio.rssi = 0 end
      end
      return publish(id, sub, instance, value, unit, prec, name)
    end
    frame(1, 0)
    pass(3)
    values = {}
    frame(2, 1, status)
    if case ~= "with the link gone" then
      frame(3, 0, status)
      for _ = 1, 3 do if #values == 0 then pass() end end
      seen = values[1] == 1 and values[2] == 0
    else
      offScreen(40)
      radio.rssi = 90
      offScreen(20)
      seen = values[1] == 1 and not byTick
    end
  end
  Msp.tick, _G.setTelemetryValue = tick, publish
  before = before or steps
  pass(80)
  check(Msp.getState().lastArmed ~= true and widget.state.armed ~= true and Host.garbagePending(),
    "armed between two shares (" .. case .. "): disarmed again, and the tool still waits")
  if case == "nothing" then
    check(steps > before, "control: passes off screen with frames of a disarmed model, and the steps go on", steps - before)
  else
    check(seen, "armed between two shares (" .. case .. "): it was told so")
    check(steps == before and _G.rfsuite.returnTool == nil, "armed between two shares (" .. case .. "): no step behind it, it is over",
      steps - before)
  end
  Stubs.releaseCard()
end

-- Armed as the tool closes, and disarmed before the dashboard's next pass: nothing behind the close reads it as armed.
for _, armed in ipairs({ 0, 1 }) do
  connectedOn("system/default")
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  Host = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
  assert(_G.rfsuite.require("widgets/dashboard/views.lua")).navigate(widget, "openTool")
  pass(12)
  assert(widget._toolHost ~= nil and widget._toolHost.phase == "run", "the tool is not up")
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  Stubs.sensors["ARM"] = armed
  Stubs.tick()
  Msp.tick()
  assert((Msp.getState().lastArmed == true) == (armed == 1), "the arming is not read as meant")
  steps = 0
  Host.abandon(widget, "closed by the check")
  Stubs.sensors["ARM"] = 0
  pass(60)
  if armed == 1 then
    check(steps == 0 and _G.rfsuite.returnTool == nil, "armed as the tool closes: no step, also once it is disarmed", steps)
  else
    check(steps > 0, "control: disarmed as the tool closes, and the steps come", steps)
  end
  Stubs.releaseCard()
end

-- The model arms while the tool is open: the tool closes itself, and no step is taken behind it. The link stays, goes with
-- the arming, or goes on any later pass of the closing sequence, and comes back at last.
do
  local worst, runs, closed = 0, 0, 0
  for drop = -1, 24, 1 do
    connectedOn("system/default")
    realCollect("collect")
    realCollect("stop")
    watchCollector()
    Host = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
    assert(_G.rfsuite.require("widgets/dashboard/views.lua")).navigate(widget, "openTool")
    pass(20)
    assert(widget._toolHost ~= nil and widget._toolHost.phase == "run", "the tool is not up")
    steps = 0
    Stubs.sensors["ARM"] = 1
    for n = 0, 60 do
      if n == drop then radio.rssi = 0 end
      pass()
    end
    -- A link that goes with the arming itself tells the tool nothing of it: that one closes once the link is back.
    radio.rssi = 90
    pass(60)
    if widget._toolHost == nil then closed = closed + 1 end
    runs, worst = runs + 1, math.max(worst, steps)
    Stubs.releaseCard()
  end
  check(closed == runs, "armed while the tool is open: it closes itself", closed .. " of " .. runs)
  check(worst == 0, "and no step is taken behind it, wherever the link goes", worst)
end

-- A finger that rests on the tool's control for longer than the second in which a touch holds the shares off: EdgeTX tells
-- the script nothing of it meanwhile. The screen it rests on stays, so the lift finds the control it came down on.
do
  connectedOn("system/urban")
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  local builds, tree = 0, nil
  local realBuild, realClear = lvgl.build, lvgl.clear
  lvgl.build = function(...)
    builds = builds + 1
    for i = 1, select("#", ...) do if type(select(i, ...)) == "table" then tree = select(i, ...) end end
    return realBuild(...)
  end
  lvgl.clear = function(...) builds = builds + 1 return realClear(...) end
  visit()
  for _ = 1, 80 do if steps == 0 then pass() end end
  local presses = {}
  local function collectPresses(node)
    if type(node) ~= "table" then return end
    if type(node.press) == "function" then presses[#presses + 1] = node.press end
    for _, child in pairs(node.children or node) do if type(child) == "table" then collectPresses(child) end end
  end
  collectPresses(tree)
  check(#presses > 0, "the screen behind the close has its controls", #presses)
  pass(1, { x = 30, y = 12 })
  local down, stepsDown, at = builds, steps, getTime()
  while getTime() - at < 200 do pass() end
  check(steps > stepsDown, "a finger that rests for 2 s: shares are taken meanwhile", steps - stepsDown)
  check(builds == down, "and the screen under it is neither cleared nor built", builds - down)
  for i = 1, #presses do if widget._toolHost == nil then pcall(presses[i]) end end
  check(widget._toolHost ~= nil, "the lift presses the control it came down on: the tool is asked for")
  pass(12)
  check(widget._toolHost ~= nil and widget._toolHost.phase == "run", "and it opens")
  lvgl.build, lvgl.clear = realBuild, realClear
  Stubs.releaseCard()
end

-- What the log line says of a step that took 870 ms: the end of the marking, or freeing.
for _, case in ipairs({ "the end of the marking", "freeing" }) do
  connectedOn("system/default")
  local Log = assert(_G.rfsuite.require("lib/log.lua"))
  local realEmit, realWanted, line = Log.emit, Log.wanted, nil
  -- The dashboard asks this once a report window and keeps the answer as rfsuite.logSteps.
  Log.wanted = function(level) return level == "debug" or realWanted(level) end
  Log.emit = function(tag, msg, ...)
    if string.find(tostring(msg), "closed tool ", 1, true) == 1 then line = msg end
    return realEmit(tag, msg, ...)
  end
  pass(60)
  assert(_G.rfsuite.logSteps, "the steps are not logged")
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  Host = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
  assert(_G.rfsuite.require("widgets/dashboard/views.lua")).navigate(widget, "openTool")
  pass(12)
  if case == "freeing" then
    -- Garbage of the dashboard's own, found dead while the tool was still open: its freeing falls into the shares.
    local seen = setmetatable({ {} }, { __mode = "v" })
    for i = 1, 20000 do seen[1][i] = { string.rep("x", 200) .. i } end
    for _ = 1, 1000000 do if seen[1] == nil then break end realCollect("step") end
    assert(seen[1] == nil, "the marking did not end")
  end
  Host.abandon(widget, "closed by the check")
  local stepsAtClose, passesWith = steps, 0
  local clock, ahead = _G.getTime, 0
  _G.getTime = function() return clock() + ahead end
  afterStep = function(before, behind)
    if ahead == 0 and (case == "freeing" and before - behind > 20 or case ~= "freeing" and not Host.garbagePending()) then
      ahead = 87
    end
  end
  for _ = 1, 400 do
    local before = steps
    pass()
    if steps > before then passesWith = passesWith + 1 end
    if not Host.garbagePending() then break end
  end
  afterStep = nil
  pass(2)
  local dear, from, to = string.match(line or "", "dearest (%d+) ms %(lua (%d+) %-> (%d+) kB%)")
  local last = string.match(line or "", "the last one ended the marking, (%d+) ms %(lua %d+ %-> %d+ kB%)")
  dear, last = tonumber(dear), tonumber(last)
  local said, saidPasses = string.match(line or "", ": (%d+) steps in (%d+) passes")
  check(tonumber(said) == steps - stepsAtClose and tonumber(saidPasses) == passesWith,
    case .. ": the line counts the steps and their passes", (steps - stepsAtClose) .. " in " .. passesWith .. ": " .. tostring(line))
  if case == "freeing" then
    check(ahead == 87 and dear and dear >= 870 and tonumber(from) - tonumber(to) > 20 and last and last < 870,
      case .. ": the line has it as the dearest, with the memory that fell, and not as the last", line)
  else
    check(ahead == 87 and last and last >= 870 and dear and dear < 870,
      case .. ": the line has it as the last, and not as the dearest", line)
  end
  _G.getTime, Log.emit, Log.wanted = clock, realEmit, realWanted
  Stubs.releaseCard()
end

-- Opened again at once, by what the radio says is free. The simulator says 1000 bytes, whatever is free.
for _, case in ipairs({ { nil, 1, "no figure of" }, { 1000 / 1024, 1, "the simulator's figure of" }, { 300, 1 }, { 1000, 1 },
  { 1049, 1 }, { 1050, 0 }, { 4000, 0 } }) do
  connectedOn("system/default")
  local free = 4000
  _G.getAvailableMemory = function() return free and free * 1024 end
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  visit()
  free = case[1]
  collects = 0
  assert(_G.rfsuite.require("widgets/dashboard/views.lua")).navigate(widget, "openTool")
  pass(1)
  check(collects == case[2], "opened at once with " .. (case[3] or free) .. " kB free", collects)
  Stubs.releaseCard()
end

-- With nothing waiting only low memory has an open collect.
for _, case in ipairs({ { 349, 1 }, { 350, 0 } }) do
  connectedOn("system/default")
  local free = 4000
  _G.getAvailableMemory = function() return free * 1024 end
  realCollect("collect")
  realCollect("stop")
  watchCollector()
  visit()
  assert(passesUntilGone(200))
  free = case[1]
  collects = 0
  assert(_G.rfsuite.require("widgets/dashboard/views.lua")).navigate(widget, "openTool")
  pass(1)
  check(collects == case[2], "opened with the last tool gone and " .. free .. " kB free", collects)
  Stubs.releaseCard()
end

_G.collectgarbage = realCollect
realCollect("restart")
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
