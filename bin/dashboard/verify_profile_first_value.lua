-- The PID and rate profile and the governor announcements speak a switch, never what a board already has:
--   lua5.3 bin/dashboard/verify_profile_first_value.lua
--   lua5.3 bin/dashboard/verify_profile_first_value.lua --source-root <other-checkout>
-- Drives the real dashboard readTelemetry, the real Home.run and the real lib/audio.lua against
-- the accounting stubs. Every /SOUNDS/ file is answered as present, so a file the code asks for
-- is a file it plays; playFile and playNumber are recorded. Upvalue inspection reaches the
-- dashboard read function and the home state without modifying production source. No hardware,
-- no timing and no sound pack are measured. Exit 0 green, 1 failed cases, 2 bad CLI.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end
local root = ROOT
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 bin/dashboard/verify_profile_first_value.lua [--source-root <checkout>]\n")
  os.exit(2)
end
local THIS_FILE = (arg and arg[0]) or (ROOT .. "/bin/dashboard/verify_profile_first_value.lua")

local Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()
-- The stubs' own io.open, taken once: world() wraps this one, never its own earlier wrapper.
local stubOpen = io.open

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then
      local found = find(value, wanted, seen)
      if found ~= nil then return found end
    end
  end
end

-- What was handed to EdgeTX, in order: { kind = "file"|"number", value = ... }.
local played = {}

local function world(tool)
  Stubs.clearCard()
  Stubs.install(root); FC.install(Stubs); Stubs.reset(); FC.reset()
  if tool then Stubs.installTool() end
  Stubs.sensors.Vbat = 25.8
  Stubs.sensors.RQly = 100
  played = {}
  _G.playFile = function(path) played[#played + 1] = { kind = "file", value = path } end
  _G.playNumber = function(value) played[#played + 1] = { kind = "number", value = value } end
  -- Every sound file is there. The stub answers /SOUNDS/ as absent, which would leave the
  -- recovery sound unplayed and its cooldown unstarted: the case under test would never arise.
  io.open = function(path, mode)
    if type(path) == "string" and string.sub(path, 1, 8) == "/SOUNDS/" then
      return stubOpen(THIS_FILE, "r")
    end
    return stubOpen(path, mode)
  end
end

local function seconds(n)
  for _ = 1, n * 10 do Stubs.tick() end
end

local function count(pattern)
  local n = 0
  for i = 1, #played do
    if played[i].kind == "file" and string.find(played[i].value, pattern, 1, true) then n = n + 1 end
  end
  return n
end

-- The number spoken right after the last file matching `pattern`, or nil.
local function numberAfter(pattern)
  for i = #played, 1, -1 do
    if played[i].kind == "file" and string.find(played[i].value, pattern, 1, true) then
      local nxt = played[i + 1]
      return nxt and nxt.kind == "number" and nxt.value or nil
    end
  end
  return nil
end

local function profileCalls()
  return count("evt/profile.wav") + count("evt/rates.wav")
end

-- Only the profile announcements: the rest of the announcer is quiet so nothing else holds a
-- cooldown that could stand in for the one under test.
local function quietEvents(extra)
  local events = {
    governor_state = false, arming_flags = false, model_announcement = false, voltage_alert = false,
    battery_profile = false, initial_fuel = false, pack_not_full = false, main_power_lost = false,
    pid_profile = true, rate_profile = true,
  }
  for k, v in pairs(extra or {}) do events[k] = v end
  return events
end

local function loadAudio()
  return assert(_G.rfsuite.require("lib/audio.lua"), "lib/audio.lua did not load")
end

local failures = 0
local function fail(label)
  failures = failures + 1
  print("FAIL " .. label)
end
local function check(ok, label)
  if not ok then fail(label) end
  return ok
end

-- The dashboard: the real readTelemetry fills the state, the real announcer reads it. One read
-- and one announcement pass every 0.6 s. The PID and rate profile sensors answer `pid` / `rate`
-- from pass `from` on (nil before).
local function dashboardConnect(label, pid, rate, from)
  world()
  local Runtime = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  local read = assert(find(widget.refresh, "readTelemetry"), "real dashboard readTelemetry missing")
  local Audio = loadAudio()
  widget.preferences = widget.preferences or {}
  widget.preferences.audio_events = quietEvents()
  check(widget.state.profile == nil and widget.state.rateProfile == nil,
    label .. ": a fresh dashboard holds no PID or rate profile before a sensor has answered")
  local function pass(n)
    if n >= from then Stubs.sensors["PID#"], Stubs.sensors["RTE#"] = pid, rate end
    seconds(0.6)
    read(widget.state, {})
    Audio.process(widget)
  end
  for n = 1, from - 1 do pass(n) end
  check(widget.state.profile == nil and widget.state.rateProfile == nil,
    label .. ": the tiles stay empty while the profile sensors have not answered")
  -- What a box tile draws for that state, through the real source map and value format.
  local Utils = _G.__rfsuiteObjectsCommonModule
    or assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/objects/common.lua"))()
  for _, source in ipairs({ "pid_profile", "rate_profile" }) do
    local text = Utils.formatDisplayValue(Utils.applyTransform(Utils.mapTelemetrySource(source, widget.state), "floor"))
    check(text == "--", label .. ": a " .. source .. " box reads -- before the sensor answers (reads " .. tostring(text) .. ")")
  end
  local n = from
  while n < from + 60 and not (widget.state.profile == pid and widget.state.rateProfile == rate) do
    pass(n); n = n + 1
  end
  if not check(widget.state.profile == pid and widget.state.rateProfile == rate,
      label .. ": positive control, the state reached PID " .. pid .. " / rate " .. rate) then
    return
  end
  for _ = 1, 6 do pass(n); n = n + 1 end
  check(profileCalls() == 0, label .. ": the profile the board already has is not announced (heard "
    .. profileCalls() .. ")")
  -- A real switch afterwards is still spoken, once, with its number.
  played = {}
  pid = pid + 1
  for _ = 1, 60 do pass(n); n = n + 1; if widget.state.profile == pid then break end end
  for _ = 1, 4 do pass(n); n = n + 1 end
  check(count("evt/profile.wav") == 1 and numberAfter("evt/profile.wav") == pid,
    label .. ": control, a switch to PID " .. pid .. " is announced once")
  return widget, read, Audio, n
end

local cases = {}

cases[#cases + 1] = { name = "dashboard, first connect, profile sensors late", run = function()
  dashboardConnect("dashboard late 2/2", 2, 2, 4)
end }

cases[#cases + 1] = { name = "dashboard, first connect, profile sensors there from the first pass", run = function()
  dashboardConnect("dashboard sensors from pass 1, 2/2", 2, 2, 1)
end }

cases[#cases + 1] = { name = "dashboard, board on profile 1, sensors late", run = function()
  dashboardConnect("dashboard late 1/1", 1, 1, 4)
end }

cases[#cases + 1] = { name = "dashboard, reconnect, profile sensors late", run = function()
  local widget, read, Audio, n = dashboardConnect("dashboard reconnect first leg", 2, 2, 1)
  if not widget then return end
  -- The connect edge as runtime.lua takes it: the profile fields dropped, the sensor search and
  -- the announcer's connection state reset. The sensors stay silent for three passes.
  widget.state.profile, widget.state.rateProfile = nil, nil
  local Sensors = _G.rfsuite.require("lib/sensors.lua")
  if Sensors and type(Sensors.reset) == "function" then Sensors.reset() end
  Audio.resetConnectionState(widget.audioState)
  Stubs.sensors["PID#"], Stubs.sensors["RTE#"] = nil, nil
  played = {}
  for _ = 1, 3 do seconds(0.6); read(widget.state, {}); Audio.process(widget); n = n + 1 end
  check(widget.state.profile == nil and widget.state.rateProfile == nil,
    "dashboard reconnect: the tiles are empty again until the sensors answer")
  local function passes(k, untilFn)
    for _ = 1, k do
      seconds(0.6); read(widget.state, {}); Audio.process(widget)
      if untilFn and untilFn() then break end
    end
  end
  Stubs.sensors["PID#"], Stubs.sensors["RTE#"] = 3, 2
  passes(60, function() return widget.state.profile == 3 and widget.state.rateProfile == 2 end)
  passes(6)
  if not check(widget.state.profile == 3 and widget.state.rateProfile == 2,
      "dashboard reconnect: positive control, the state reached PID 3 / rate 2") then
    return
  end
  check(profileCalls() == 0, "dashboard reconnect: the profile the board has after a reconnect is not announced (heard "
    .. profileCalls() .. ")")
  -- Both announcements are live after the reconnect: each switch is spoken once, with its number.
  played = {}
  Stubs.sensors["PID#"] = 4
  passes(60, function() return widget.state.profile == 4 end)
  passes(4)
  check(count("evt/profile.wav") == 1 and numberAfter("evt/profile.wav") == 4 and count("evt/rates.wav") == 0,
    "dashboard reconnect: control, a switch to PID 4 is announced once")
  played = {}
  Stubs.sensors["RTE#"] = 3
  passes(60, function() return widget.state.rateProfile == 3 end)
  passes(4)
  check(count("evt/rates.wav") == 1 and numberAfter("evt/rates.wav") == 3 and count("evt/profile.wav") == 0,
    "dashboard reconnect: control, a switch to rate 3 is announced once")
end }

-- The governor's state: the first one read is where the governor stands, however late it comes and whatever the last
-- connection's was, and the one behind it is spoken once.
local GOVERNOR_ONLY = { governor_state = true, pid_profile = false, rate_profile = false }

-- `step` passes until the state holds what the sensor sends, and a while longer.
local function governorLate(label, state, step, first, second)
  Stubs.sensors["Gov"] = first
  for _ = 1, 60 do step(); if state.governor == first and state.governorSeen ~= false then break end end
  for _ = 1, 6 do step() end
  if not check(state.governor == first and state.governorSeen ~= false, label .. ": positive control, the state reached " .. first) then return end
  check(count("gov/") == 0, label .. ": the first governor state is not announced (heard " .. count("gov/") .. ")")
  played = {}
  Stubs.sensors["Gov"] = second
  for _ = 1, 60 do step(); if state.governor == second then break end end
  for _ = 1, 6 do step() end
  check(count("gov/") == 1, label .. ": the next one is announced once (heard " .. count("gov/") .. ")")
  played = {}
end

cases[#cases + 1] = { name = "dashboard, governor sensor late, first connect and reconnect", run = function()
  world()
  local Runtime = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  local read = assert(find(widget.refresh, "readTelemetry"), "real dashboard readTelemetry missing")
  local Audio = loadAudio()
  widget.preferences = widget.preferences or {}
  widget.preferences.audio_events = quietEvents(GOVERNOR_ONLY)
  local function step() seconds(0.6); read(widget.state, {}); Audio.process(widget) end
  for _ = 1, 4 do step() end
  check(widget.audioState.initialized == true, "dashboard governor: positive control, the announcer has run its first pass")
  governorLate("dashboard governor", widget.state, step, 4, 5)
  -- The connect edge as runtime.lua takes it, and a board whose sensor is silent at first.
  local function connectAgain()
    local state = widget.state
    Stubs.sensors["Gov"], state.governorSeen, state.governorFirst, state.eventGovernor = nil, false, nil, nil
    _G.rfsuite.require("lib/sensors.lua").reset()
    Audio.resetConnectionState(widget.audioState)
    for _ = 1, 4 do step() end
  end
  connectAgain()
  governorLate("dashboard governor behind a reconnect", widget.state, step, 1, 4)
  -- Once more, and the state moves before the announcer has looked at the first one.
  connectAgain()
  Stubs.sensors["Gov"] = 1
  for _ = 1, 60 do
    seconds(0.6); read(widget.state, widget.audioState)
    if widget.state.governorSeen then break end
    Audio.process(widget)
  end
  Stubs.sensors["Gov"] = 6
  for _ = 1, 4 do seconds(0.6); read(widget.state, widget.audioState); Audio.process(widget) end
  check(widget.state.governor == 6 and count("gov/lost") == 1 and count("gov/") == 1,
    "dashboard governor: the state right behind the first is announced (heard " .. count("gov/") .. ")")
end }

-- The tool: the real Home.run reads the sensors into its own state and runs the announcer. Connected, its first pass of
-- announcements done.
local function toolHome(events)
  world(true)
  local Home = assert(loadfile(root .. "/src/rfsuite/ui/home.lua"))()
  Home.init({})
  local state = assert(find(Home.run, "state"), "home state missing")
  check(state.telemetryState and state.telemetryState.profile == nil and state.telemetryState.rateProfile == nil,
    "tool home: a fresh tool holds no PID or rate profile before a sensor has answered")
  for _ = 1, 40 do Stubs.tick(); Home.run(0) end
  local msp = assert(find(Home.run, "MspRuntime"), "home MSP runtime missing")
  local ms = msp.getState()
  ms.lastConnected = true
  ms.lastArmed = false
  msp.isFblConnected = function() return true end
  assert(find(Home.run, "Events"), "home event runtime missing").wakeup = function() end
  _G.rfsuite.session.isConnected = true
  _G.rfsuite.preferences = _G.rfsuite.preferences or {}
  _G.rfsuite.preferences.audio_events = events
  state.preferences = state.preferences or {}
  state.preferences.audio_events = _G.rfsuite.preferences.audio_events
  state.initialLoad = false
  played = {}
  for _ = 1, 30 do Stubs.tick(); Home.run(0) end
  local audioState = assert(state.audioState, "home audio state missing")
  check(audioState.initialized == true, "tool home: positive control, the announcer has run its first pass")
  return Home, state.telemetryState, audioState
end

-- The announcer looks at every second reading, so the second state can be there before it has seen the first: its turn is
-- moved on until it falls between the two.
cases[#cases + 1] = { name = "tool home, the governor's state moves right behind the first reading", run = function()
  for wait = 0, 3 do
    local Home, ts, audioState = toolHome(quietEvents(GOVERNOR_ONLY))
    local function ticks(n, done)
      for _ = 1, n do Stubs.tick(); Home.run(0); if done and done() then break end end
    end
    audioState.nextProcessAt = audioState.nextProcessAt + wait / 10
    Stubs.sensors["Gov"] = 4
    ticks(600, function() return ts.governor == 4 end)
    Stubs.sensors["Gov"] = 6
    ticks(100)
    check(ts.governor == 6 and count("gov/") == 1 and count("gov/lost") == 1,
      "tool home governor, turn " .. wait .. " ticks later: the state behind the first is announced (heard " .. count("gov/") .. ")")
  end
end }

cases[#cases + 1] = { name = "tool home, governor sensor late", run = function()
  local Home, ts = toolHome(quietEvents(GOVERNOR_ONLY))
  governorLate("tool home governor", ts, function() for _ = 1, 10 do Stubs.tick(); Home.run(0) end end, 4, 5)
end }

cases[#cases + 1] = { name = "tool home, profile sensors late", run = function()
  local Home, ts = toolHome(quietEvents())
  check(ts.profile == nil and ts.rateProfile == nil, "tool home: no profile while the sensors have not answered")
  Stubs.sensors["PID#"], Stubs.sensors["RTE#"] = 2, 2
  for _ = 1, 600 do
    Stubs.tick(); Home.run(0)
    if ts.profile == 2 and ts.rateProfile == 2 then break end
  end
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  if not check(ts.profile == 2 and ts.rateProfile == 2, "tool home: positive control, the state reached PID 2 / rate 2") then
    return
  end
  check(profileCalls() == 0, "tool home: the profile the board already has is not announced (heard "
    .. profileCalls() .. ")")
  played = {}
  Stubs.sensors["PID#"] = 3
  for _ = 1, 600 do Stubs.tick(); Home.run(0); if ts.profile == 3 then break end end
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  check(count("evt/profile.wav") == 1 and numberAfter("evt/profile.wav") == 3,
    "tool home: control, a switch to PID 3 is announced once")
end }

-- The announcer alone, through the telemetry recovery: the flight controller fell silent while
-- armed with the link up (Telemetry Lost), the connection was reset, and its frames return.
local function recovery(withLoss)
  world()
  local Audio = loadAudio()
  local owner = {
    state = { profile = 1, rateProfile = 1 },
    audioState = {},
    preferences = { audio_events = quietEvents({ telemetry_lost = true }) },
  }
  local function now() return getTime() / 100 end
  local function pass() seconds(0.6); Audio.process(owner) end
  _G.rfsuite.session.telemetryFrameAt = now()
  for _ = 1, 4 do _G.rfsuite.session.telemetryFrameAt = now(); pass() end
  owner.audioState.flightArmed = true
  if withLoss then Audio.announceConnectionLost(owner, true) end
  Audio.resetConnectionState(owner.audioState)
  seconds(2)
  played = {}
  for _ = 1, 8 do _G.rfsuite.session.telemetryFrameAt = now(); pass() end
  return owner, pass, now
end

cases[#cases + 1] = { name = "telemetry recovery on profile 1", run = function()
  local owner, pass, now = recovery(true)
  check(count("stat/alerts/telemetryok.wav") == 1,
    "recovery: positive control, the recovery sound played once (played " .. count("stat/alerts/telemetryok.wav") .. ")")
  check(profileCalls() == 0, "recovery: the profiles are not announced again after a telemetry recovery (heard "
    .. profileCalls() .. ")")
  played = {}
  owner.state.rateProfile = 2
  for _ = 1, 4 do _G.rfsuite.session.telemetryFrameAt = now(); pass() end
  check(count("evt/rates.wav") == 1 and numberAfter("evt/rates.wav") == 2,
    "recovery: control, a switch to rate 2 is announced once")
end }

cases[#cases + 1] = { name = "plain reconnect on profile 1 (control)", run = function()
  recovery(false)
  check(count("stat/alerts/telemetryok.wav") == 0, "plain reconnect: no recovery sound")
  check(profileCalls() == 0, "plain reconnect: nothing announced (heard " .. profileCalls() .. ")")
end }

for _, case in ipairs(cases) do
  local before = failures
  local ok, err = pcall(case.run)
  if not ok then fail(case.name .. ": " .. tostring(err)) end
  if failures == before then print("PASS " .. case.name) end
end

-- The accounting stubs hold a temporary card directory for this process; give it back.
if type(Stubs.releaseCard) == "function" then Stubs.releaseCard() end

if failures > 0 then
  print(failures .. " announcement check(s) failed")
  os.exit(1)
end
print(#cases .. " announcement cases passed, each with its positive control")
