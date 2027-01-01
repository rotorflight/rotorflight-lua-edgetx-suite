-- Telemetry Lost speaks a radio link lost in flight, once, and its return once:
--   lua5.3 bin/audio/verify_link_loss_spoken.lua [--verbose] [dashboard|tool]
-- The real dashboard, the real tool and the real lib/audio.lua on a stubbed radio (bin/accounting/stubs). Every sound file is
-- there, and what is handed to playFile is counted. The radio answers as EdgeTX does without a telemetry stream: getRSSI() and
-- getValue() say 0, getSourceValue() keeps the last value received and says that it is an old one.
-- Exit status: 0 green, 1 failed expectations.
local verbose, only = false, nil
for i = 1, #(arg or {}) do if arg[i] == "--verbose" then verbose = true else only = arg[i] end end
local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if ok and not verbose then return end
  print((ok and "ok   " or "FAIL ") .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local stubOpen = io.open
local apiFiles = {}
do
  local pipe = assert(io.popen("ls -1 src/rfsuite/tasks/msp/api"))
  for name in pipe:lines() do if string.find(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
end

local ROWS = { ["Vbat"] = 24.6, ["Curr"] = 0, ["Capa"] = 0, ["Bat%"] = 100, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
  ["2RSS"] = -45, ["Vbec"] = 8.1, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }

local w
local function now() return getTime() / 100 end
-- The radio's rows take what the model sends, whether anybody reads them or not. `w.old` are rows it does not send.
local function receive()
  for name, value in pairs(Stubs.sensors) do
    if not (w.old and w.old[name]) then w.held[name] = value end
  end
  w.received, w.gotAt = true, w.count
end
local function streams() return w.linkUp and not w.silent and not w.frameAt and w.count - w.backAt >= 2 end
local function pass()
  Stubs.tick()
  w.count = w.count + 1
  w.asked = 0
  if streams() then receive() end
  -- The flight controller's frames, as the drain notes them (tasks/events/telemetry_bg/tasks.lua).
  if w.linkUp and not w.silent and not w.unstamped then _G.rfsuite.session.telemetryFrameAt = now() end
  w.step()
  if w.flags and w.flags() == 0 then w.toldDisarmed = true end
  if w.dropAt then w.linkUp, w.dropAt = false, nil end
end
local function run(seconds) for _ = 1, math.floor(seconds * 10 + 0.5) do pass() end end
local function heard(name)
  local n = 0
  for i = 1, #w.played do if string.find(w.played[i].path, name, 1, true) then n = n + 1 end end
  return n
end
local function lost() return heard("telemetrylost.wav") end
local function back() return heard("telemetryok.wav") end

-- `volume` is Settings > Audio > Volume, and nil for its default, which drives nothing.
local function radio(events, volume)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies("src/rfsuite/tasks/msp/api", apiFiles)
  w = { linkUp = true, count = 0, backAt = -100, board = 0, asked = 0, played = {}, held = {} }
  for name, value in pairs(ROWS) do Stubs.sensors[name] = value end
  FC.dynamicReply = function(cmd)
    local reply = FC.replies[cmd]
    if cmd ~= 160 or w.board == 0 or reply == nil then return reply end
    local other = {}
    for i = 1, #reply do other[i] = reply[i] end
    other[1] = (other[1] + w.board) & 0xFF
    return other
  end
  local push = Stubs.onPush
  Stubs.onPush = function(frameType, payload)
    if not w.linkUp then return true end
    return push(frameType, payload)
  end
  w.events = { arming_flags = false, governor_state = false, voltage_alert = false, pid_profile = false, rate_profile = false,
    battery_profile = false, initial_fuel = false }
  for key, value in pairs(events or {}) do w.events[key] = value end
  w.volume, w.gvar, w.writes = volume or {}, 0, {}
end

-- Behind what the tool's stubs put in place of it.
local function answers()
  -- The link can go at any reading of a pass (`dropAt`).
  local function look()
    w.asked = w.asked + 1
    if w.dropAt and w.asked >= w.dropAt then w.linkUp, w.dropAt = false, nil end
  end
  _G.getRSSI = function() look() return w.linkUp and 90 or 0, 45, 42 end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    look()
    if Stubs.sensors[name] ~= nil and not w.linkUp then return 0 end
    return stubValue(name)
  end
  _G.getSourceValue = function(name)
    if Stubs.sensors[name] == nil then return nil end
    -- A row stays current through a silence of the flight controller, and is old from a lost link to its next frame.
    local current = w.linkUp and w.gotAt ~= nil and w.gotAt > w.backAt
    -- The first frame behind a loss can be decoded in the middle of a pass (`frameAt`, counted in such questions).
    if w.frameAt and w.linkUp then
      w.rows = (w.rows or 0) + 1
      current = w.rows >= w.frameAt
      if current then receive() end
    end
    current = current and not (w.old and w.old[name])
    -- An old row says what was received last, and not what the model has become since.
    return w.held[name], current, current
  end
  _G.playFile = function(path, level)
    w.played[#w.played + 1] = { path = tostring(path), at = now(), received = w.received, gvar = w.gvar, level = level }
  end
  model.setGlobalVariable = function(_, _, value) w.gvar = value; w.writes[#w.writes + 1] = value end
  model.getGlobalVariable = function() return w.gvar end
  io.open = function(path, mode)
    if w.lacks and type(path) == "string" and string.find(path, w.lacks, 1, true) then return nil end
    if type(path) == "string" and string.sub(path, 1, 8) == "/SOUNDS/" then return stubOpen("bin/audio/verify_link_loss_spoken.lua", "r") end
    return stubOpen(path, mode)
  end
end

local function dashboard(events, volume)
  radio(events, volume)
  answers()
  local widget = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.audio_events, widget.preferences.audio = w.events, w.volume
  w.step = function() if not w.asleep then widget.refresh(widget, nil, nil) end end
  w.ready = function() return widget.connectionReady == true and widget.state.fblConnected == true end
  w.audio = function() return widget.audioState end
  w.flags = function() return widget.state.armFlags end
  for _ = 1, 900 do if w.ready() then break end pass() end
  run(6)
  expect(w.ready(), "control: the dashboard is connected")
end

local function upvalue(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then return nil end
    if name == wanted and value ~= nil then return value end
    if type(value) == "function" then
      local found = upvalue(value, wanted, seen)
      if found ~= nil then return found end
    end
  end
end

-- The tool with its connect chain taken as done; the link is the radio's.
local function tool(events, volume)
  radio(events, volume)
  Stubs.installTool()
  answers()
  local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
  Home.init({})
  w.step = function() if not w.asleep then Home.run(0) end end
  run(4)
  local state = assert(upvalue(Home.run, "state"), "home state missing")
  local Msp = assert(upvalue(Home.run, "MspRuntime"), "home MSP runtime missing")
  -- Behind a link lost armed the version is read again with the disarm only (tasks/msp/runtime.lua), and the tool waits for it.
  Msp.isFblConnected = function()
    if not w.linkUp then w.unread = true elseif Stubs.sensors["ARM"] == 0 then w.unread = false end
    return w.linkUp and not w.unread
  end
  assert(upvalue(Home.run, "Events"), "home event runtime missing").wakeup = function()
    -- Told to the tool when it has held for a while, as tasks/events/runtime.lua does: 0.6 s up and 2 s down.
    if w.linkUp ~= w.toldUp then
      w.turnedAt = w.turnedAt or now()
      if now() - w.turnedAt >= (w.linkUp and 0.6 or 2) then w.toldUp, w.turnedAt = w.linkUp, nil end
    else
      w.turnedAt = nil
    end
    _G.rfsuite.session.isConnected = w.toldUp
  end
  w.toldUp = true
  state.preferences = state.preferences or {}
  state.preferences.audio_events, state.preferences.audio = w.events, w.volume
  state.initialLoad = false
  w.ready = function() return state.lastAudioReady == true end
  w.audio = function() return state.audioState end
  w.flags = function() return state.telemetryState.armFlags end
  run(6)
  expect(w.ready(), "control: the tool is connected")
end

local function arm(on) Stubs.sensors["ARM"] = on and 1 or 0 end
local function fly(seconds) arm(true); run(seconds or 15) end
local function away(seconds) w.linkUp, w.lostAt = false, now(); run(seconds) end
local function returns(seconds) w.linkUp, w.backAt = true, w.count + 1; run(seconds) end

local OPEN = { dashboard = dashboard, tool = tool }
for _, name in ipairs(only and { only } or { "dashboard", "tool" }) do
  local open = assert(OPEN[name], "dashboard or tool")
  local function case(label, events, volume)
    open(events, volume)
    return function(ok, what) expect(ok, name .. ": " .. label .. ": " .. what, "lost " .. lost() .. ", back " .. back()) end
  end

  local is = case("lost in flight, as shipped")
  fly()
  is(w.audio().flightArmed == true and lost() == 0, "control: armed, and nothing said")
  away(20)
  is(lost() == 1, "said once")
  if lost() > 0 then
    local after = w.played[#w.played].at - w.lostAt
    expect(after >= 2.9 and after <= 4, name .. ": three to four seconds behind the last word of the model", after)
  end
  returns(20)
  is(back() == 1 and lost() == 1, "its return said once")
  away(10)
  is(lost() == 2, "the next loss of the flight is said again")
  returns(20)
  is(back() == 2, "and its return")

  -- ExpressLRS 4.1 and later: the module holds a good link's last quality for some seconds before it reports the loss.
  is = case("the radio finds the loss 4.5 s late")
  fly()
  w.silent = true
  local silentAt = now()
  run(4.5)
  is(lost() == 0, "control: nothing said while the radio has a link")
  away(10)
  w.silent = false
  is(lost() == 1, "said once")
  expect(lost() > 0 and w.played[#w.played].at - silentAt <= 6.2, name .. ": and within two seconds of that finding")

  is = case("lost again five seconds behind the return")
  fly()
  away(10)
  returns(5)
  is(lost() == 1 and back() == 1, "control: the first loss and its return")
  away(10)
  is(lost() == 2, "said again")

  is = case("the link back right behind the word")
  fly()
  w.linkUp = false
  for _ = 1, 100 do if lost() > 0 then break end pass() end
  w.linkUp, w.backAt = true, w.count - 5
  run(20)
  is(lost() == 1 and back() == 1, "the return is said")

  -- The drain of this Lua state did not load, and the background function script decodes for it.
  is = case("no time of the last telemetry frame")
  w.unstamped, _G.rfsuite.session.telemetryFrameAt = true, nil
  fly()
  away(10)
  is(_G.rfsuite.session.telemetryFrameAt == nil and lost() == 1, "said once")
  returns(20)
  is(back() == 1, "and its return")

  is = case("switched on by the pilot", { telemetry_lost = true })
  fly()
  away(20)
  is(lost() == 1, "said once")

  is = case("switched off by the pilot", { telemetry_lost = false })
  fly()
  away(20)
  returns(20)
  is(lost() == 0 and back() == 0, "silent")

  is = case("short gaps")
  fly()
  for _ = 1, 5 do away(1.5); returns(6) end
  is(lost() == 0 and back() == 0, "silent")

  is = case("on the ground")
  run(15)
  away(20)
  returns(20)
  is(lost() == 0 and back() == 0, "silent")

  -- The pack taken off behind the landing. The suite reads the armed state within a second, and nobody is at the pack by then.
  for delay = 10, 30, 2 do
    is = case("pack off " .. delay / 10 .. " s behind the disarm")
    fly()
    arm(false)
    run(delay / 10)
    away(20)
    is(lost() == 0, "silent")
  end
  -- The link goes at each reading of the pass behind the disarm: silent where the caller has read the disarm.
  local wrong, told = {}, 0
  for at = 1, 60, 3 do
    if at == 1 then case("the link goes in the pass of the disarm") end
    fly()
    w.played, w.toldDisarmed = {}, nil
    arm(false)
    w.dropAt = at
    run(10)
    if w.toldDisarmed then told = told + 1 end
    if w.toldDisarmed and lost() > 0 then wrong[#wrong + 1] = at end
    returns(15)
  end
  expect(told > 0 or name == "tool", name .. ": control: the disarm is read in some of these passes", told)
  expect(#wrong == 0, name .. ": a disarm that was read is no loss", table.concat(wrong, " "))

  is = case("the disarm never came in")
  fly()
  away(20)
  is(lost() == 1, "said, as the last word was armed")
  arm(false)
  returns(30)
  is(back() == 0, "the next pack says nothing of a recovery")
  fly()
  away(10)
  is(lost() == 2, "and its own loss is said")

  -- ExpressLRS, telemetry ratio Race: the stream ends some moments behind each arming.
  for delay = 0, 8, 2 do
    is = case("telemetry that stops " .. delay .. " s behind the arming")
    for _ = 1, 2 do
      fly(delay)
      away(30)
      arm(false)
      returns(20)
    end
    is(lost() == 0 and back() == 0, "silent")
  end

  -- The last arming is the one before: the dashboard has not come back to its announcements when the next one is made.
  is = case("the same, armed again before the dashboard is ready")
  fly(3)
  away(30)
  arm(false)
  returns(0.5)
  fly(2)
  away(20)
  is(lost() == 0, "silent")

  -- One radio model for two helicopters: the row of the first one stands, and says disarmed.
  is = case("a helicopter that sends its arm state in another row")
  Stubs.sensors["STAT"], w.held["STAT"] = 0, 0
  w.old = { STAT = true }
  fly()
  away(10)
  is(lost() == 1, "said")
  Stubs.sensors["STAT"] = nil

  -- The arming flags have stopped and stand at armed for the caller, and the status word goes on and says the landing. The
  -- pack comes off: the frames stop, and the radio finds the link gone a second later.
  is = case("landed by the status word alone")
  Stubs.sensors["STAT"] = 1
  fly()
  w.old = { ARM = true }
  Stubs.sensors["STAT"] = 0
  run(3)
  w.silent = true
  run(1)
  away(20)
  is(lost() == 0, "silent")
  Stubs.sensors["STAT"] = nil

  is = case("a short gap between two frames that lie apart")
  fly()
  w.silent = true
  run(2.4)
  w.linkUp = false
  run(0.7)
  w.linkUp, w.backAt, w.silent = true, w.count + 1, false
  run(6)
  is(lost() == 0, "silent")

  is = case("two short gaps with nothing heard between them")
  fly()
  w.silent = true
  run(0.5)
  w.linkUp = false
  run(0.5)
  w.linkUp = true
  run(2)
  w.linkUp = false
  run(0.7)
  w.linkUp, w.backAt, w.silent = true, w.count + 1, false
  run(6)
  is(lost() == 0, "silent")

  is = case("landed right behind a short gap, and the pack off")
  fly()
  away(1.5)
  returns(0.5)
  arm(false)
  run(1)
  away(20)
  is(lost() == 0, "silent")

  -- The first armed frame behind the loss comes in between any two questions for the armed state.
  local unsaid = {}
  for at = 1, 40 do
    if at == 1 then case("the first armed frame at any point of a pass"); fly() end
    away(10)
    w.played, w.rows, w.frameAt, w.received = {}, 0, at, nil
    returns(15)
    w.frameAt = nil
    if back() ~= 1 or not w.played[1].received then unsaid[#unsaid + 1] = at .. "=" .. back() end
  end
  expect(#unsaid == 0, name .. ": the return is said once wherever the first armed frame comes in, and not before it", table.concat(unsaid, " "))

  -- Landed behind a short gap and armed again, each as soon as the next, so that the announcements can miss the landing.
  local missed = {}
  for down = 1, 12 do
    if down == 1 then case("landed behind a short gap and armed again at once") end
    fly()
    away(1.5)
    returns(0.3)
    arm(false)
    run(down / 10)
    w.played = {}
    fly()
    away(10)
    if lost() ~= 1 then missed[#missed + 1] = down .. "=" .. lost() end
    arm(false)
    returns(20)
  end
  expect(#missed == 0, name .. ": the next flight's loss is said", table.concat(missed, " "))

  is = case("another helicopter, armed, behind the loss")
  fly()
  away(20)
  w.board = 1
  arm(false)
  returns(2)
  arm(true)
  run(40)
  is(lost() == 1 and back() == 0, "nothing said of the first one")

  is = case("a link that comes and goes before the return is said")
  fly()
  away(10)
  returns(0.1)
  away(20)
  is(lost() == 1 and back() == 0, "one loss")
  returns(20)
  is(back() == 1, "and one return")

  is = case("another helicopter behind the loss")
  fly()
  away(20)
  w.board = 1
  arm(false)
  returns(40)
  is(lost() == 1 and back() == 0, "nothing said of the first one")

  is = case("a loss of more than two minutes")
  fly()
  away(200)
  is(lost() == 1, "said once")
  returns(20)
  is(lost() == 1 and back() == 0, "no recovery that late")

  is = case("flight controller silent first, the link gone behind it")
  fly()
  w.silent = true
  run(10)
  is(lost() == 1, "control: the silence is said")
  away(150)
  is(lost() == 1, "the link is no second loss")
  w.silent = false

  is = case("flight controller silent first, and another helicopter behind the lost link")
  fly()
  w.silent = true
  run(10)
  away(20)
  w.board, w.silent = 1, false
  arm(false)
  returns(40)
  is(lost() == 1 and back() == 0, "nothing said of the first one")

  -- The gate is open again before the flight controller has said anything on the new link.
  is = case("flight controller silent, a link gone for a moment, and both back in flight")
  fly()
  w.silent = true
  run(10)
  is(lost() == 1, "control: the silence is said")
  away(0.4)
  returns(12)
  is(back() == 0, "no return while it is still silent")
  w.silent = false
  run(20)
  is(lost() == 1 and back() == 1, "the return is said")
  away(10)
  is(lost() == 2, "and the next loss")

  -- Settings > Audio > Volume with Connected only on: without the link the volume is the radio's, but for these words.
  local MASTER = { volume_mode = 2, master_gvar = 9, master_normal = 60, master_alert = 100, connected_only = true }
  local NORMAL, ALERT, POT = 205, 1024, -1024
  local function wrote() return table.concat(w.writes, " ") end
  local function word(file)
    for i = #w.played, 1, -1 do if string.find(w.played[i].path, file, 1, true) then return w.played[i] end end
    return {}
  end
  local function volume(label, events, audio)
    case(label, events, audio)
    fly()
    expect(w.volume.volume_mode ~= 2 or w.gvar == NORMAL, name .. ": " .. label .. ": control: the Normal Level in flight", w.gvar)
    w.writes = {}
    return function(ok, what) expect(ok, name .. ": " .. label .. ": " .. what, "wrote " .. wrote()) end
  end
  local loud = volume("Master volume, connected only", nil, MASTER)
  away(9)
  loud(word("telemetrylost.wav").gvar == ALERT, "the loss is said at the Alert Level")
  loud(w.gvar == ALERT, "which stands for its eight seconds")
  run(11)
  loud(wrote() == "-1024 1024 -1024", "and the pot rules again behind them, in no more writes than that")
  w.writes = {}
  returns(20)
  loud(word("telemetryok.wav").gvar == NORMAL and wrote() == "205", "the return is said at the Normal Level")

  loud = volume("Master volume, the link back within the eight seconds", nil, MASTER)
  away(5)
  returns(20)
  loud(back() == 1 and word("telemetryok.wav").gvar == ALERT, "the return is said while the loss still holds the volume")
  loud(wrote() == "-1024 1024 205", "and the Normal Level follows")

  loud = volume("Master volume, Raise Volume off", { telemetry_lost_raise = false }, MASTER)
  away(20)
  loud(word("telemetrylost.wav").gvar == NORMAL and wrote() == "-1024 205 -1024", "the loss is said at the Normal Level")

  loud = volume("Callout level, connected only", nil, { volume_mode = 1, level = 4, connected_only = true })
  away(20)
  loud(word("telemetrylost.wav").level == 4, "the loss is said at the level")
  loud(_G.rfsuite.require("lib/audio_playback.lua").state.level == nil, "and the level is the radio's again behind it")
  returns(20)
  loud(word("telemetryok.wav").level == 4 and #w.writes == 0, "and so is the return")

  loud = volume("Master volume, landed right behind the return and the pack off", nil, MASTER)
  away(20)
  returns(2)
  loud(back() == 1, "control: the return is said")
  arm(false)
  run(1)
  away(3)
  loud(w.gvar == POT, "the pot rules, and not the rest of the eight seconds")

  loud = volume("Master volume, no file for the return", nil, MASTER)
  away(20)
  w.lacks, w.writes = "telemetryok.wav", {}
  returns(0.5)
  w.linkUp = false
  run(3)
  loud(back() == 0 and w.gvar == POT, "nothing is said and the volume stays with the pot")
  -- The tool is told of a link that short not at all. The dashboard is, and sets the Normal Level for it as for any link.
  loud(name == "dashboard" or #w.writes == 0, "and nothing is written for a word that is not there")

  loud = volume("Master volume, landed and the pack off", nil, MASTER)
  arm(false)
  run(2)
  away(20)
  loud(lost() == 0 and wrote() == "-1024", "the pot rules at once")

  loud = volume("Master volume, the loss switched off", { telemetry_lost = false }, MASTER)
  away(20)
  loud(wrote() == "-1024", "the pot rules at once")

  is = case("a pass that stood still over the beginning of the loss")
  fly()
  w.asleep = true
  away(20)
  w.asleep = false
  run(20)
  is(lost() == 0, "not told by who has not seen it")

  -- The link goes at each reading of a pass in turn.
  local quiet = {}
  for at = 1, 60, name == "dashboard" and 1 or 3 do
    if at == 1 then case("the link goes within a pass"); fly() end
    w.played = {}
    w.dropAt = at
    run(10)
    if lost() ~= 1 then quiet[#quiet + 1] = at .. "=" .. lost() end
    returns(12)
    w.played = {}
    run(1)
  end
  expect(#quiet == 0, name .. ": the link gone at each of 60 readings is said once", table.concat(quiet, " "))
end

-- Without the MSP runtime, which a stop or the card can keep from loading, the other announcements go on.
do
  radio()
  answers()
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local load = _G.rfsuite.require
  _G.rfsuite.require = function(path, ...) if path ~= "tasks/msp/runtime.lua" then return load(path, ...) end end
  local owner = { state = { armFlags = 0 }, audioState = {}, preferences = { audio_events = { arming_flags = true } } }
  local raised
  for i = 1, 60 do
    if i == 30 then owner.state.armFlags = 1 end
    Stubs.tick()
    for _, door in ipairs({ Audio.process, Audio.refreshConnectionVolume }) do
      local ok, err = pcall(door, owner)
      if not ok then raised = err end
    end
  end
  _G.rfsuite.require = load
  expect(raised == nil and heard("armed.wav") == 1, "without the MSP runtime: the arming is still announced", raised)
end

-- The pass that says the loss, stopped at every third of its instructions, as EdgeTX stops a call at its limit: no later pass leaves
-- the volume up, and what was said was said loud.
do
  local stops, up, quiet = 0, {}, {}
  for at = 1, 4000, 3 do
    radio(nil, { volume_mode = 2, master_gvar = 9, master_normal = 60, master_alert = 100, connected_only = true })
    answers()
    local Audio = _G.rfsuite.require("lib/audio.lua")
    w.linkUp = false
    local owner = { state = { rfConnected = false, armFlags = 1 }, preferences = { audio_events = w.events, audio = w.volume },
      audioState = { flightArmed = true, heardArmedAt = now() - 60, linkSeenAt = now(), lastAlertAt = {} } }
    Audio.refreshConnectionVolume(owner)
    for _ = 1, 35 do Stubs.tick() end
    _G.rfsuite.session.telemetryFrameAt = now() - 3.5
    local left = at
    -- From the limit on each instruction of the pass raises, so no pcall inside it goes on; none outside of it does.
    local function inPass()
      for level = 3, 60 do
        local info = debug.getinfo(level, "f")
        if not info then return false end
        if info.func == Audio.refreshConnectionVolume then return true end
      end
    end
    local stopped = false
    debug.sethook(function()
      if inPass() then
        left = left - 1
        if left <= 0 then stopped = true error("CPU limit") end
      end
    end, "", 1)
    pcall(Audio.refreshConnectionVolume, owner)
    debug.sethook()
    for _ = 1, 15 do for _ = 1, 10 do Stubs.tick() end Audio.refreshConnectionVolume(owner) end
    if w.gvar ~= -1024 then up[#up + 1] = at end
    for i = 1, #w.played do if w.played[i].gvar ~= 1024 then quiet[#quiet + 1] = at end end
    if not stopped then
      expect(lost() == 1, "control: the pass says the loss where nothing stops it", lost())
      break
    end
    stops = at
  end
  expect(stops > 100 and stops < 4000, "control: the pass was stopped all through", stops)
  expect(#up == 0, "the volume comes down behind any stop", table.concat(up, " ", 1, math.min(#up, 20)))
  expect(#quiet == 0, "and nothing is said before it is up", table.concat(quiet, " ", 1, math.min(#quiet, 20)))
end

if type(Stubs.releaseCard) == "function" then Stubs.releaseCard() end
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
