-- The model's settings after a link loss in flight: the alerts set for the model, its fuel reserve and the
-- flight controller's own SmartFuel have to work again once the link is back, and nothing of them may
-- reach another craft. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_settings_after_link_loss.lua [--verbose]
--
-- The real dashboard and service widgets, MSP runtime, audio and SmartFuel run against the scripted flight
-- controller in bin/accounting/stubs/fc.lua, one stub clock step (0.1 s) per cycle. The settings lie in the
-- model's own file on the card and reach the session through a connect.
--
-- What is checked:
--   alerts       link away 0.2, 1 and 6 s while armed, the armed reading back with it: the BEC voltage alert,
--                the flight time and the ESC temperature alert are spoken as without a loss, and nothing is
--                sent in flight; without settings in the file none is spoken (the control);
--   late         the link goes after the flight time was spoken: it is spoken once;
--   fuel         nothing set for the model, the pack emptying: "battery empty" at the reserve after each loss,
--                as often as without one, also when the reserve is reached while the link is away;
--   no fuel      the flight goes on and no fuel reading comes before it ends: the fuel level is announced
--                after the landing and for the next connection, and in a flight that goes on it is not;
--   soon         a fault that is there from the loss on is spoken within seconds of the return, while the
--                version and id reads stay owed and the connect tasks run after the landing;
--   landing      after the landing the board is asked who it is, and an answer from another board brings
--                that board's settings;
--   disarmed     the link comes back disarmed: the settings are not put back, the board is asked;
--   no state     the link comes back without an armed state: the same once the armed state's hold is over;
--   other craft  another board comes back, its armed state at once, late or never: the first board's id and
--                settings are never in the session, its file is not written, and the other board's are read.
--                Where armed frames of the first craft still come in first, they go with the disarm;
--   twice        a second loss before the first is settled: the settings are back after it;
--   the rest     a link lost while disarmed keeps nothing; the settings put back are the session's own;
--   service      the service widget alone: the settings are back.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]msp$") or (dir .. "/../..") end
end
local HOST = "dashboard"
local verbose = false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/msp/verify_settings_after_link_loss.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local CONNECT_LIMIT_CYCLES = 1200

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

local function apiFiles()
  local files = {}
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then files[#files + 1] = line end
  end
  p:close()
  table.sort(files)
  return files
end
local API_FILES = apiFiles()

-- Per world: the cycle count, the requests by command (the cycles their first chunk went out
-- in), the commands dropped (a number: that many first chunks, then answered; true: never
-- answered), the armed state the frames carry, and whether the radio's sensor rows read as current.
local w = nil

local frameId = 0
local function pushFrame()
  frameId = (frameId + 1) & 0xFF
  local frame = { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6 }
  local function add(...) for _, b in ipairs({ ... }) do frame[#frame + 1] = b end end
  -- `w.noArmSensor`: the arming flags' own sensor is not in the frame. `w.status`: the System Status
  -- word is, with this armed bit.
  if not w.noArmSensor then add(0x12, 0x02, w.armed and 1 or 0) end
  if w.status then add(0x12, 0x30, 0, 0, 0, w.status) end
  -- The pack's voltage and what is used of it, the board's own fuel figure, BEC voltage, ESC temperature.
  local function u16(id, v) add(id >> 8, id & 0xFF, (v >> 8) & 0xFF, v & 0xFF) end
  u16(0x1011, w.vbat or 2400)
  -- `w.noFuel`: neither the capacity used nor the fuel figure is in the frame (cycle() empties their rows).
  if not w.noFuel then
    u16(0x1013, w.used or 1500)
    if not w.noBat then add(0x10, 0x14, w.fuel or 60) end
  end
  u16(0x1081, w.bec or 800)
  add(0x10, 0xA0, w.esc or 50)
  Stubs.pushFrame(0x88, frame)
end

local function newWorld(drop)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  frameId = 0
  w = { cycle = 0, sent = {}, drop = drop or {}, armed = false, noCurrent = false }

  -- A radio clock, or the clock write is skipped for want of a time to send.
  _G.getRtcTime = function() return 1767268800 end

  local publish = _G.setTelemetryValue
  local written = {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    -- `w.noStatusRow`: the radio has no sensor for the status word, as when its list is full.
    if type(name) == "string" and name ~= "" and not (w.noStatusRow and name == "STAT") then
      Stubs.sensors[name] = value
      written[name] = true
    end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  -- A row counts as current once received since the link came up: a lost link forgets that.
  w.forget = function()
    for k in pairs(written) do written[k] = nil end
  end
  -- `w.noCurrent`: the radio has the rows but has not received them since the link came back.
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    if name == "RQly" or name == "1RSS" then return v, not w.linkDown end
    return v, (not w.noCurrent) and written[name] == true
  end

  local fcPush = Stubs.onPush
  local current = nil
  local swallow = false
  Stubs.onPush = function(frameType, payload)
    if frameType == 0x7A or frameType == 0x7C then
      local status = payload[3]
      if status and (status & 0x10) ~= 0 then
        local version = (status >> 5) & 0x03
        if version == 3 then
          current = (payload[4] or 0) | ((payload[5] or 0) << 8)
        else
          current = (payload[5] or 0) | ((payload[6] or 0) << 8)
        end
        local list = w.sent[current] or {}
        list[#list + 1] = w.cycle
        w.sent[current] = list
        local d = w.drop[current]
        swallow = d == true or (type(d) == "number" and d > 0)
        if type(d) == "number" and d > 0 then w.drop[current] = d - 1 end
      end
      if swallow then return true end
    end
    return fcPush(frameType, payload)
  end

  local runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/" .. HOST .. "/runtime.lua"))()
  local widget = runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local Events = _G.rfsuite.require("tasks/events/runtime.lua")
  assert(type(Events) == "table", "events runtime did not load")
  return widget, Events
end

-- `w.linkDown`: no frame, and the radio reads an RSSI of 0, which is what tasks/msp/runtime.lua
-- takes a lost link from.
local ruleSeen, ruleBroken = {}, 0
-- The announcements take a zero for an empty pack without a reading above it before.
local function zeroCounts(audioState)
  return type(audioState.fuelEstimate) == "number" and audioState.fuelEstimate <= 0
end
local function cycle(widget)
  w.cycle = w.cycle + 1
  Stubs.tick()
  -- The radio's own link rows, which the dashboard waits for beside the flight controller's.
  local linkRows = not w.linkDown and not w.noLinkRows
  Stubs.sensors["RQly"] = linkRows and 100 or 0
  Stubs.sensors["1RSS"] = linkRows and -60 or 0
  if w.noFuel then Stubs.sensors["Capa"], Stubs.sensors["Bat%"] = nil, nil end
  if w.noBat then Stubs.sensors["Bat%"] = nil end
  local rssi = _G.getRSSI
  if w.linkDown then
    -- EdgeTX marks every value old again every 10 ms while nothing is received (telemetryInterrupt10ms),
    -- what a script still writes in that time included.
    w.forget()
    _G.getRSSI = function() return 0, 45, 42 end
  else
    pushFrame()
  end
  widget.background(widget)
  if w.linkDown then w.forget() end
  _G.getRSSI = rssi
  -- The one rule behind every fuel case below: while the settings stand put back, the announcements are given the figure
  -- of the board's SmartFuel, and no other. A few passes are the two runtimes' different paces.
  local session, audioState = _G.rfsuite.session, widget.audioState
  local msp = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  local smart = session and session.smartfuel
  if audioState and widget.startupComplete == true then
    local want = msp.identityRestored == true
    local figure = type(smart) == "table" and smart.board == true and type(smart.fuel) == "number" and smart.fuel or nil
    local given = type(audioState.fuelEstimate) == "number" and audioState.fuelEstimate or nil
    if not want then figure = nil end
    w.apart = given ~= figure and (w.apart or 0) + 1 or 0
    ruleSeen[want] = (ruleSeen[want] or 0) + 1
    if w.apart > 3 then ruleBroken = ruleBroken + 1 end
  end
end

local function onconnectActive()
  local events = _G.rfsuite.tasks and _G.rfsuite.tasks.events
  local runner = events and events.onconnect
  if type(runner) ~= "table" or type(runner.active) ~= "function" then return nil end
  local session = _G.rfsuite.session
  local saved = session.event_context
  session.event_context = "widget"
  local active = runner.active() == true
  session.event_context = saved
  return active
end

local function connect(widget)
  local started = false
  for _ = 1, CONNECT_LIMIT_CYCLES do
    cycle(widget)
    local active = onconnectActive()
    if active == true then started = true end
    if started and active == false then return true end
  end
  return false
end


local SMARTFUEL_CONFIG = 0x4000
local MSP_API_VERSION = 1
local MSP_UID = 160
local MSP_BATTERY_CONFIG = 32

-- The sound pack is there, and every file written on the card is noted.
local stubOpen = io.open
local writes = {}
io.open = function(path, mode)
  if type(path) == "string" then
    if string.sub(path, 1, 8) == "/SOUNDS/" then return stubOpen("/dev/null", "r") end
    if mode and string.find(mode, "[wa+]") then writes[#writes + 1] = path end
  end
  return stubOpen(path, mode)
end

local sounds
local function spoken(name, from, to)
  local n = 0
  for _, s in ipairs(sounds) do
    if s.at > from and s.at <= to and string.find(s.path, name, 1, true) then n = n + 1 end
  end
  return n
end

-- The fuel levels spoken: the battery sound and, in the same pass, a number up to 100. The capacity, spoken
-- with the same sound, is above that.
local function levels(from, to)
  local out = {}
  for i = 2, #sounds do
    local a, b = sounds[i - 1], sounds[i]
    if b.at > from and b.at <= to and a.at == b.at and (string.find(a.path, "evt/battery", 1, true) or string.find(a.path, "alerts/fuel", 1, true))
      and type(b.value) == "number" and b.value <= 100 then out[#out + 1] = b.value end
  end
  return out
end

-- Passes until `cond` holds inside one, which is stopped there as the radio's instruction limit stops it.
-- `event`: "l" asks on every line, "c" on every call, with the function's name.
local function stopWhen(widget, passes, event, cond)
  local rssi, stopped = _G.getRSSI, false
  for _ = 1, passes do
    local ok, err = pcall(function()
      debug.sethook(function()
        local name = event == "c" and debug.getinfo(2, "n").name or nil
        if cond(name) then stopped = true debug.sethook() error("stopped", 0) end
      end, event)
      cycle(widget)
      debug.sethook()
    end)
    debug.sethook()
    if not ok and not stopped then error(err, 0) end
    _G.getRSSI = rssi
    if stopped then return true end
  end
  return false
end

local function requestsBetween(from, to)
  local n = 0
  for _, list in pairs(w.sent) do
    for _, at in ipairs(list) do if at > from and at <= to then n = n + 1 end end
  end
  return n
end

local function run(widget, n, each)
  for _ = 1, n do
    cycle(widget)
    if each then each() end
  end
end

local function saveSettings(mcu, alertVolts)
  local Store = _G.rfsuite.require("lib/model_preferences.lua")
  local prefs = Store.loadByMcuId(mcu, true)
  prefs.battery = prefs.battery or {}
  prefs.battery.alert_type, prefs.battery.becalertvalue = 1, alertVolts
  prefs.battery.flighttime = 40
  prefs.battery.consumption_warning_percentage = 10
  prefs.audio_events = prefs.audio_events or {}
  prefs.audio_events.esc_threshold, prefs.audio_events.esc_critical = 70, 80
  assert(Store.saveByMcuId(mcu, prefs))
end

-- A connected world with the board's SmartFuel on, the settings read from the card, one minute on.
-- `noFuel`: a craft that sends no fuel reading.
local function connected(host, withSettings, noFuel)
  HOST = host
  local widget = newWorld()
  w.noFuel = noFuel
  FC.replies[SMARTFUEL_CONFIG] = { 3, 10, 50, 40 }
  sounds = {}
  _G.playFile = function(path) sounds[#sounds + 1] = { at = w.cycle, path = tostring(path) } end
  _G.playNumber = function(value) sounds[#sounds + 1] = { at = w.cycle, path = "number", value = value } end
  _G.playHaptic = function() end
  assert(connect(widget), "the first connect did not finish")
  local mcu = _G.rfsuite.session.mcu_id
  assert(type(mcu) == "string" and mcu ~= "", "no board id after the connect")
  if withSettings then saveSettings(mcu, 6.5) end
  w.linkDown = true
  w.forget()
  run(widget, 60)
  w.linkDown = false
  run(widget, 600)
  if type(widget.preferences) == "table" then
    widget.preferences.audio_events = widget.preferences.audio_events or {}
    widget.preferences.audio_events.esc_temperature = true
  end
  writes = {}
  return widget, mcu
end

local function lose(widget, cycles)
  w.linkDown = true
  w.forget()
  run(widget, cycles)
  w.linkDown = false
end

local function alertType()
  local prefs = _G.rfsuite.session.modelPreferences
  return type(prefs) == "table" and type(prefs.battery) == "table" and prefs.battery.alert_type or nil
end

-- --- alerts, landing ------------------------------------------------------------------------
-- `at`: when the link goes, in cycles after the arming.
local function flight(loss, withSettings, at)
  local widget, mcu = connected("dashboard", withSettings)
  w.armed = true
  local armedAt = w.cycle
  run(widget, at or 50)
  local lostAt = w.cycle
  if loss > 0 then lose(widget, loss) end
  while w.cycle - armedAt < 250 do cycle(widget) end
  local faultAt = w.cycle
  w.bec, w.esc = 500, 85
  while w.cycle - armedAt < 850 do cycle(widget) end
  local result = {
    widget = widget, mcu = mcu, landedAt = w.cycle,
    bec = spoken("becvolt", faultAt, w.cycle), esc = spoken("esctemp", faultAt, w.cycle),
    time = spoken("elapsed", armedAt, w.cycle), sent = requestsBetween(lostAt, w.cycle),
    api = _G.rfsuite.session.apiVersion
  }
  w.bec, w.esc, w.armed = 800, 50, false
  return result
end

do
  local without = flight(0, false)
  check(without.bec == 0 and without.esc == 0 and without.time == 0, "control: nothing set for the model, nothing spoken",
    string.format("bec %d esc %d time %d", without.bec, without.esc, without.time))
  local base = flight(0, true)
  check(base.bec >= 5 and base.esc >= 5 and base.time == 1, "control: no loss, all three spoken",
    string.format("bec %d esc %d time %d", base.bec, base.esc, base.time))
  for _, loss in ipairs({ 2, 10, 60 }) do
    local name = string.format("alerts, link away %.1f s", loss / 10)
    local f = flight(loss, true)
    check(f.bec >= base.bec - 1, name .. ": BEC voltage alert", string.format("%d against %d", f.bec, base.bec))
    check(f.esc >= base.esc - 1, name .. ": ESC temperature alert", string.format("%d against %d", f.esc, base.esc))
    check(f.time == 1, name .. ": flight time once", tostring(f.time))
    check(f.sent == 0, name .. ": nothing sent in flight", tostring(f.sent))
    local landed = w.cycle
    run(f.widget, 600)
    check(#(w.sent[MSP_UID] or {}) > 0 and w.sent[MSP_UID][#w.sent[MSP_UID]] > landed, name .. ": the board is asked after the landing")
    check(_G.rfsuite.session.mcu_id == f.mcu and alertType() == 1, name .. ": the same settings after the landing",
      tostring(_G.rfsuite.session.mcu_id))
  end
end

-- The link goes after the flight time was spoken: it is not spoken a second time.
for _, loss in ipairs({ 2, 10, 60 }) do
  local f = flight(loss, true, 450)
  check(f.time == 1, string.format("late, link away %.1f s: the flight time is spoken once", loss / 10), tostring(f.time))
end

-- --- fuel -----------------------------------------------------------------------------------
-- `at`: when the link goes, in cycles after the arming; the reserve is reached after 600.
local emptyCalls
for _, case in ipairs({ { 0, 50 }, { 2, 50 }, { 10, 50 }, { 60, 50 }, { 2, 500 }, { 10, 500 }, { 60, 500 },
  { 2, 599 }, { 10, 595 }, { 20, 590 }, { 60, 570 }, { 60, 545 }, { 2, 650 }, { 10, 650 }, { 60, 650 } }) do
  local loss, at = case[1], case[2]
  local widget = connected("dashboard", false)
  w.vbat, w.used, w.fuel = 2460, 500, 90
  run(widget, 50)
  w.armed = true
  local armedAt = w.cycle
  for c = 1, 850 do
    w.used = 500 + 5 * c
    w.vbat = math.floor(2460 - 360 * c / 850 + 0.5)
    w.fuel = math.max(0, math.floor(100 - w.used / 50 + 0.5))
    if loss > 0 and c == at + 1 then w.linkDown = true w.forget() end
    if w.linkDown and c > at + loss then w.linkDown = false end
    cycle(widget)
  end
  local n = spoken("lowbat", armedAt, w.cycle)
  emptyCalls = emptyCalls or n
  local first
  for _, snd in ipairs(sounds) do
    if not first and snd.at > armedAt and string.find(snd.path, "lowbat", 1, true) then first = snd.at - armedAt end
  end
  check(first ~= nil and first >= 590 and first <= math.max(620, at + loss + 60), string.format("fuel, link away %.1f s from %.1f s: not before the reserve, not late",
    loss / 10, at / 10), tostring(first))
  -- The callouts go on downwards. A step that was spoken is not spoken again, which the flight controller's
  -- raw figure, without the reserve and so higher, would cause; and an empty pack has no level to announce.
  if loss > 0 then
    local said = levels(armedAt, armedAt + at)
    local before, wrong = said[#said], nil
    -- The steps are whole tens; another figure is the first level of a connection.
    for _, value in ipairs(levels(armedAt + at, w.cycle)) do
      if (before and value >= before) or at >= 590 or value % 10 ~= 0 then wrong = wrong or value end
      before = value
    end
    check(at >= 500 or before == 10, string.format("fuel, link away %.1f s from %.1f s: the callouts go on to the last step",
      loss / 10, at / 10), tostring(before))
    check(before ~= nil and wrong == nil, string.format("fuel, link away %.1f s from %.1f s: no step spoken twice", loss / 10, at / 10),
      tostring(before) .. ", then " .. tostring(wrong))
  end
  -- Reached before the loss: the announcement from then does not answer for the one after the return.
  if at > 600 then
    check(spoken("lowbat", armedAt + at + loss, w.cycle) == 1, string.format("fuel, link away %.1f s from %.1f s: battery empty once after the return",
      loss / 10, at / 10), tostring(spoken("lowbat", armedAt + at + loss, w.cycle)))
  end
  -- Spoken before the loss, it is spoken once more after it.
  check(n >= 1 and n <= emptyCalls + (at > 600 and 1 or 0), string.format("fuel, link away %.1f s from %.1f s: battery empty at the reserve, no oftener than without a loss",
    loss / 10, at / 10), string.format("%d against %d", n, emptyCalls))
end

-- --- no fuel reading before the flight ends -------------------------------------------------------
-- A craft that sends none. `how`: the first one comes in flight, after the landing, or with the next connection.
-- A flight of 10 s after the return lands before the start screen's own timeout of 25 s, one of 30 s after it.
for _, case in ipairs({ { "in flight", 100 }, { "after the landing", 100 }, { "after the landing", 300 },
  { "with the next connection", 100 }, { "with the next connection", 300 },
  -- The board does not answer who it is after the landing, so the dashboard stays up as it is.
  { "after the landing", 100, true }, { "after the landing", 300, true } }) do
  local how, rest = case[1], case[2]
  local name = string.format("no fuel, %d s in flight after the return, %sfirst reading %s", rest // 10,
    case[3] and "no id after the landing, " or "", how)
  local widget = connected("dashboard", false, true)
  w.armed = true
  run(widget, 100)
  w.linkDown = true
  w.forget()
  run(widget, 60)
  w.linkDown = false
  run(widget, rest)
  local audioState = widget.audioState
  check(widget.connectionReady == true and audioState.initialFuelAnnounced ~= true, name .. ": the dashboard is up and no fuel level was taken")
  if how ~= "in flight" then
    if case[3] then w.drop[MSP_UID] = true end
    w.armed = false
    run(widget, 100)
  end
  if how == "with the next connection" then
    w.linkDown = true
    w.forget()
    run(widget, 60)
    w.linkDown = false
  end
  local from = w.cycle
  -- A full pack: the flight controller's raw figure and the one without the reserve are the same then, and no
  -- step is crossed between the two.
  w.noFuel, w.used, w.fuel = false, 0, 100
  run(widget, how == "in flight" and 200 or 600)
  local said = levels(from, w.cycle)
  if how == "in flight" then
    check(audioState.initialFuelAnnounced == true and #said == 0, name .. ": taken, and not announced", table.concat(said, " "))
  else
    check(widget.connectionReady == true and #said == 1 and said[1] == 100, name .. ": the level is announced once", table.concat(said, " "))
  end
end

-- --- how soon after the return ---------------------------------------------------------------------
-- The fault is there from the loss on; without the pause of a connect the alert comes within seconds.
for _, loss in ipairs({ 2, 10, 60 }) do
  local widget = connected("dashboard", true)
  w.armed = true
  run(widget, 100)
  w.bec = 500
  lose(widget, loss)
  local back = w.cycle
  run(widget, 150)
  local first
  for _, snd in ipairs(sounds) do
    if not first and snd.at > back and string.find(snd.path, "becvolt", 1, true) then first = snd.at - back end
  end
  check(first ~= nil and first <= 60, string.format("soon, link away %.1f s: the alert within 6 s of the return", loss / 10), tostring(first))
  local state = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  check(state.versionReadCompleted == false and state.uidReadSettled == false and state.pendingUidRead == true,
    string.format("soon, link away %.1f s: the reads themselves stay owed", loss / 10))
  -- The connect tasks run after the landing as after any loss held as one.
  local landed = w.cycle
  w.bec, w.armed = 800, false
  check(widget.connectionReady == true, string.format("soon, link away %.1f s: the dashboard is up in flight", loss / 10))
  -- The reads that were owed take a moment; the gate closes for its hold at most, as after the timeout.
  local shut = 0
  run(widget, 600, function() if widget.connectionReady ~= true then shut = shut + 1 end end)
  check(shut <= 12, string.format("soon, link away %.1f s: the landing does not bring the start screen back", loss / 10), shut .. " passes")
  local battery = w.sent[MSP_BATTERY_CONFIG] or {}
  -- A loss shorter than two seconds is not held as one, and no connect task runs after it.
  if loss >= 20 then
    check(#battery > 0 and battery[#battery] > landed, string.format("soon, link away %.1f s: the connect tasks run after the landing", loss / 10))
  end
end

-- --- another board after the landing ----------------------------------------------------------
local function otherBoard(mcu)
  local reply = {}
  for i, b in ipairs(FC.replies[MSP_UID]) do reply[i] = b end
  reply[1] = (reply[1] + 1) % 256
  local Api = assert(loadfile(API_DIR .. "/uid.lua"))()
  local id = tostring(Api.parse(reply).mcuId)
  assert(id ~= mcu, "the other board has the same id")
  saveSettings(id, 5.5)
  writes = {}
  return reply, id
end

local function settingsVolts()
  local prefs = _G.rfsuite.session.modelPreferences
  return type(prefs) == "table" and type(prefs.battery) == "table" and tonumber(prefs.battery.becalertvalue) or nil
end

do
  local widget, mcu = connected("dashboard", true)
  local reply, id = otherBoard(mcu)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  run(widget, 50)
  check(_G.rfsuite.session.mcu_id == mcu, "landing: the board's id is back in flight", tostring(_G.rfsuite.session.mcu_id))
  FC.replies[MSP_UID] = reply
  w.armed = false
  run(widget, 600)
  check(_G.rfsuite.session.mcu_id == id and settingsVolts() == 5.5, "landing: another board's answer brings its settings",
    tostring(_G.rfsuite.session.mcu_id) .. " " .. tostring(settingsVolts()))
end

-- --- disarmed, no state, other craft ----------------------------------------------------------
-- `prepare` sets what comes back with the link; `late` is the number of cycles without an armed state.
local function ended(name, loss, late, other, stalePasses)
  local widget, mcu = connected("dashboard", true)
  local reply, id
  if other then reply, id = otherBoard(mcu) end
  w.armed = true
  run(widget, 50)
  check(_G.rfsuite.session.mcu_id == mcu, name .. ": the first board's id before the loss")
  w.linkDown = true
  w.forget()
  run(widget, loss)
  if other then FC.replies[MSP_UID] = reply end
  w.linkDown = false
  local back, old, oldFrom, disarmedAt = w.cycle, 0, nil, w.cycle
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  w.armed = false
  w.noArmSensor = late ~= 0
  -- Until the board has answered; its answer may be the same id.
  local function watch()
    local answered = w.cycle > back + 1 and Msp.getState().uidReadSettled == true
    if disarmedAt and w.cycle > disarmedAt + (stalePasses and 2 or 0) and (other or not answered) and (_G.rfsuite.session.mcu_id == mcu or settingsVolts() == 6.5) then
      old = old + 1
      oldFrom = oldFrom or w.cycle - back
    end
    if late > 0 and w.cycle - back >= late then w.noArmSensor = false end
  end
  -- Armed frames of the first craft that still arrive: while they do, it is the same flight.
  if stalePasses then
    -- The other board's id takes its time, so what is left standing after the disarm is seen.
    w.drop[MSP_UID] = 2
    w.armed = true
    disarmedAt = nil
    run(widget, stalePasses, watch)
    check(_G.rfsuite.session.mcu_id == mcu, name .. ": the first board's settings apply while it reads armed")
    w.armed = false
    disarmedAt = w.cycle
  end
  run(widget, 700, watch)
  if late == -1 and loss >= 20 then
    -- Without an armed state the craft counts as armed for 5 s and then as disarmed: asked after that, not before.
    local api, firstAsk = w.sent[1] or {}, nil
    for _, at in ipairs(api) do if not firstAsk and at > back then firstAsk = at - back end end
    check(firstAsk ~= nil and firstAsk >= 50 and firstAsk <= 70, name .. ": the board is asked once the 5 s are over", tostring(firstAsk))
  end
  check(old == 0, name .. ": the first board's settings stay away", string.format("%d passes, from %s", old, tostring(oldFrom)))
  -- After a loss too short to be held as one, the old arming flags stay the last word and the board is
  -- not asked until it reports a state; only the loss of 6 s has an end without one.
  local asked = late >= 0 or loss >= 20
  if other then
    local hit = 0
    for _, path in ipairs(writes) do if string.find(path, mcu, 1, true) then hit = hit + 1 end end
    check(hit == 0, name .. ": the first board's file is not written", tostring(hit))
    if asked then
      check(_G.rfsuite.session.mcu_id == id and settingsVolts() == 5.5, name .. ": the other board's settings are read",
        tostring(_G.rfsuite.session.mcu_id) .. " " .. tostring(settingsVolts()))
      w.noArmSensor, w.armed = false, true
      run(widget, 20)
      check(_G.rfsuite.session.mcu_id == id, name .. ": and stay when it arms", tostring(_G.rfsuite.session.mcu_id))
    end
  elseif asked then
    check(_G.rfsuite.session.mcu_id == mcu and settingsVolts() == 6.5, name .. ": the board is asked and answers",
      tostring(_G.rfsuite.session.mcu_id))
  end
end

for _, loss in ipairs({ 2, 10, 60 }) do
  local s = string.format(", link away %.1f s", loss / 10)
  ended("disarmed" .. s, loss, 0, false)
  ended("no state" .. s, loss, -1, false)
  ended("other craft" .. s, loss, 0, true)
  ended("other craft, armed state 3 s late" .. s, loss, 30, true)
  ended("other craft, no armed state" .. s, loss, -1, true)
end
ended("other craft, old armed frames first", 60, 0, true, 20)

-- --- twice, service ---------------------------------------------------------------------------
do
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  w.noArmSensor = true
  run(widget, 20)
  check(_G.rfsuite.session.mcu_id == nil, "twice: not settled without an armed state", tostring(_G.rfsuite.session.mcu_id))
  lose(widget, 10)
  w.noArmSensor = false
  run(widget, 20)
  check(_G.rfsuite.session.mcu_id == mcu and alertType() == 1, "twice: the settings are back after the second loss",
    tostring(_G.rfsuite.session.mcu_id))
end
-- The pass that sees the loss is stopped before the runtime has put the settings aside, as the radio's
-- instruction limit can stop it: the next pass without a link does it.
do
  local widget, mcu = connected("dashboard", true)
  local reply, id = otherBoard(mcu)
  w.armed = true
  run(widget, 50)
  w.linkDown = true
  w.forget()
  local rssi = _G.getRSSI
  local fired = false
  for _ = 1, 3 do
    debug.sethook(function()
      local info = debug.getinfo(2, "n")
      if info.name == "holdIdentity" or info.name == "clearIdentity" then fired = true debug.sethook() error("stopped", 0) end
    end, "c")
    pcall(cycle, widget)
    debug.sethook()
    _G.getRSSI = rssi
    if fired then break end
  end
  check(fired, "stopped at the loss: the pass was stopped")
  run(widget, 3)
  check(_G.rfsuite.session.mcu_id == nil, "stopped at the loss: the id goes with the next passes", tostring(_G.rfsuite.session.mcu_id))
  run(widget, 10)
  w.linkDown, w.armed = false, false
  FC.replies[MSP_UID] = reply
  run(widget, 600)
  check(_G.rfsuite.session.mcu_id == id, "stopped at the loss: the other board is read", tostring(_G.rfsuite.session.mcu_id))
end
-- The pass that puts the settings back is stopped, and the link goes again before the next one. `early`: stopped
-- before the first of them is back, and the second loss is stopped too, so only the passes without a link
-- can take back that a flight went on.
for _, early in ipairs({ false, true }) do
  local name = early and "half back, nothing back yet" or "half back"
  local widget, mcu = connected("dashboard", true)
  local msp = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  local values = msp.values
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  check(stopWhen(widget, 30, "l", function()
    if early then return msp.identityRestored == true and values.apiVersion == "0" end
    return values.apiVersion ~= "0" and values.mcuId == nil
  end), name .. ": the pass was stopped there")
  w.linkDown = true
  w.forget()
  if early then
    check(stopWhen(widget, 3, "c", function(fn) return fn == "setFraming" end), name .. ": the second loss was stopped")
  end
  run(widget, 10)
  check(_G.rfsuite.session.mcu_id == nil and not msp.identityRestored, name .. ": nothing stands while the link is away",
    tostring(msp.identityRestored))
  w.linkDown, w.noArmSensor = false, true
  run(widget, 10)
  check(not msp.identityRestored and widget.connectionReady ~= true, name .. ": no flight goes on before it is known",
    tostring(msp.identityRestored))
  w.noArmSensor = false
  run(widget, 30)
  check(_G.rfsuite.session.mcu_id == mcu and alertType() == 1, name .. ": the whole settings are back after the second loss",
    tostring(_G.rfsuite.session.mcu_id))
end
-- The loss is stopped before the version read is owed again: with the settings back in flight, the board must
-- not count as read on this link.
do
  local widget, mcu = connected("dashboard", true)
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  w.armed = true
  run(widget, 50)
  w.linkDown = true
  w.forget()
  check(stopWhen(widget, 3, "c", function(fn) return fn == "setFraming" end), "loss cut short: the pass was stopped")
  run(widget, 10)
  w.linkDown = false
  run(widget, 30)
  check(_G.rfsuite.session.mcu_id == mcu and Msp.isFblConnected() == false, "loss cut short: the settings are back, the board is not taken as read",
    tostring(Msp.isFblConnected()))
end
-- The disarm is stopped before the settings are gone, and the craft reads armed again at once.
do
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  run(widget, 30)
  check(_G.rfsuite.session.mcu_id == mcu, "disarm cut short: the settings are back", tostring(_G.rfsuite.session.mcu_id))
  w.armed = false
  check(stopWhen(widget, 20, "c", function(fn) return fn == "clearIdentity" end), "disarm cut short: the pass was stopped")
  -- Known before the next pass: the function script can decode the frame between two passes of the widget.
  local Armed = _G.rfsuite.require("lib/armed.lua")
  local isArmed = Armed.isArmed
  w.armed, Stubs.sensors["ARM"] = true, 1
  Armed.isArmed = function() return true end
  run(widget, 5)
  Armed.isArmed = isArmed
  check(_G.rfsuite.session.mcu_id == nil and _G.rfsuite.session.modelPreferences == nil, "disarm cut short: they go all the same",
    tostring(_G.rfsuite.session.mcu_id))
end
-- The other craft says disarmed in the System Status word, and arms before anything else is known of it.
do
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  w.linkDown = true
  w.forget()
  run(widget, 10)
  w.linkDown, w.noArmSensor, w.status, w.armed = false, true, 0, false
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local said = false
  for _ = 1, 40 do
    cycle(widget)
    local armed, current = Msp.armedReading()
    if current == true and armed == false then said = true break end
  end
  check(said, "disarmed for a moment: the reading was there")
  cycle(widget)
  w.noArmSensor, w.status, w.armed = false, 1, true
  w.drop[MSP_UID] = true
  local seen = 0
  run(widget, 40, function() if _G.rfsuite.session.mcu_id == mcu then seen = seen + 1 end end)
  check(seen == 0, "disarmed for a moment: the first board's settings stay away", tostring(seen))
end
-- Another craft that is armed with its first telemetry is taken for the same flight until it disarms.
-- Even then nothing is written to the first board's file.
do
  local widget, mcu = connected("dashboard", true)
  local reply, id = otherBoard(mcu)
  w.armed = true
  run(widget, 50)
  w.linkDown = true
  w.forget()
  run(widget, 60)
  FC.replies[MSP_UID] = reply
  w.linkDown, w.noArmSensor = false, true
  run(widget, 20)
  w.noArmSensor = false
  run(widget, 300)
  check(_G.rfsuite.session.mcu_id == mcu, "armed other craft: taken for the same flight", tostring(_G.rfsuite.session.mcu_id))
  w.armed = false
  run(widget, 600)
  local hit = 0
  for _, path in ipairs(writes) do if string.find(path, mcu, 1, true) then hit = hit + 1 end end
  check(hit == 0, "armed other craft: the first board's file is not written", tostring(hit))
  check(_G.rfsuite.session.mcu_id == id and settingsVolts() == 5.5, "armed other craft: its own settings after the landing",
    tostring(_G.rfsuite.session.mcu_id))
end
-- A pack that is empty from its first reading on is not announced for a craft that never had a fuller one,
-- whatever the craft before it still had to say.
do
  local widget = connected("dashboard", false)
  w.vbat, w.used, w.fuel = 2400, 500, 90
  run(widget, 50)
  w.armed = true
  run(widget, 100)
  w.linkDown = true
  w.forget()
  run(widget, 60)
  w.linkDown, w.noArmSensor, w.armed = false, true, false
  w.vbat, w.used, w.fuel = 2100, 5000, 0
  local back = w.cycle
  run(widget, 600)
  check(widget.connectionReady == true, "empty from the start: the dashboard is up")
  check(spoken("lowbat", back, w.cycle) == 0, "empty from the start: nothing left over from the craft before", tostring(spoken("lowbat", back, w.cycle)))
end
-- The same craft or another, no armed state and no answer from the board: the dashboard opens on its timeout, and
-- nothing is left over there either.
do
  local widget = connected("dashboard", false)
  w.armed = true
  run(widget, 100)
  w.linkDown = true
  w.forget()
  run(widget, 60)
  w.linkDown, w.noArmSensor, w.armed = false, true, false
  w.drop[MSP_API_VERSION] = true
  w.vbat, w.used, w.fuel = 2100, 5000, 0
  local back = w.cycle
  run(widget, 600)
  check(widget.startupComplete == true and widget.lastFblConnected ~= true, "no answer, no armed state: opened on the timeout (control)",
    tostring(widget.startupComplete) .. " " .. tostring(widget.lastFblConnected))
  check(spoken("lowbat", back, w.cycle) == 0, "no answer, no armed state: nothing left over", tostring(spoken("lowbat", back, w.cycle)))
end
-- Spoken before the loss, and the pack stays empty: spoken once more, not on and on. After charge, the next empty is too.
do
  local widget = connected("dashboard", false)
  w.armed = true
  run(widget, 100)
  local from = w.cycle
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, "spoken before: spoken (control)")
  lose(widget, 10)
  from = w.cycle
  run(widget, 150)
  check(widget.connectionReady == true and spoken("lowbat", from, w.cycle) == 1, "spoken before: battery empty is spoken once more after the loss",
    tostring(spoken("lowbat", from, w.cycle)))
  w.used, w.fuel = 500, 90
  run(widget, 30)
  from = w.cycle
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, "spoken before: after charge it is", tostring(spoken("lowbat", from, w.cycle)))
end
-- "Battery empty" spoken in flight, and the pass stopped before it is booked: as above.
do
  local widget = connected("dashboard", false)
  w.armed = true
  run(widget, 100)
  local from = w.cycle
  w.used, w.fuel = 5000, 0
  check(stopWhen(widget, 100, "c", function(fn) return fn == "alertSpoken" and spoken("lowbat", from, w.cycle) > 0 end),
    "spoken, not booked: the pass was stopped")
  w.linkDown = true
  w.forget()
  run(widget, 30)
  w.linkDown = false
  from = w.cycle
  run(widget, 150)
  check(widget.connectionReady == true and spoken("lowbat", from, w.cycle) == 1, "spoken, not booked: spoken once more after the loss",
    tostring(spoken("lowbat", from, w.cycle)))
  -- And the disarm stopped as it is noted: the next flight has its own.
  w.armed = false
  local audioState = widget.audioState
  check(stopWhen(widget, 20, "l", function() return audioState.flightArmed == false end), "disarm noted: the pass was stopped")
  w.used, w.fuel = 500, 90
  run(widget, 10)
  w.armed = true
  -- Armed again a second after the landing: no fuel figure is judged before the start screen's own timeout, as on a connect.
  for _ = 1, 300 do if widget.startupComplete == true and audioState.fuelEstimate ~= false and w.cycle > from + 60 then break end cycle(widget) end
  check(widget.startupComplete == true and audioState.fuelEstimate == nil, "disarm noted: the timeout is over (control)", tostring(audioState.fuelEstimate))
  run(widget, 50)
  from = w.cycle
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, "disarm noted: the next flight has its own battery empty")
end
-- The reset at the loss, stopped at every line of it and then done again: the repeat count is the new connection's, so
-- that "battery empty" may speak again.
do
  newWorld()
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local lines, counted = 0, 0
  for at = 1, 500 do
    local audioState = { flightArmed = true, fuelSeenPositive = true, alertRepeats = { fuel_empty = 9 }, lastAlertAt = { fuel_empty = 1 } }
    local n, stopped = 0, false
    pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == at then stopped = true debug.sethook() error("stopped", 0) end
      end, "l")
      Audio.resetConnectionState(audioState)
      debug.sethook()
    end)
    debug.sethook()
    Audio.resetConnectionState(audioState)
    if audioState.alertRepeats.fuel_empty or audioState.lastAlertAt.fuel_empty ~= 0 then counted = counted + 1 end
    if not stopped then break end
    lines = at
  end
  check(lines > 20 and lines < 499, "reset cut short: stopped at every line (control)", tostring(lines))
  check(counted == 0, "reset cut short: battery empty may speak", tostring(counted))
end
-- Owed, spoken after the loss, landed: the next flight with a fresh pack has its own, and nothing is carried into it.
do
  local widget = connected("dashboard", false)
  local audioState = widget.audioState
  w.armed = true
  run(widget, 100)
  w.linkDown = true
  w.forget()
  run(widget, 10)
  w.used, w.fuel = 5000, 0
  w.linkDown = false
  local from = w.cycle
  run(widget, 100)
  check(zeroCounts(audioState) and spoken("lowbat", from, w.cycle) == 1, "owed, then the next flight: spoken after the loss (control)")
  w.armed = false
  run(widget, 100)
  check(not zeroCounts(audioState), "owed, then the next flight: zero does not count by itself after the landing")
  w.used, w.fuel = 500, 90
  run(widget, 400)
  w.armed = true
  run(widget, 50)
  from = w.cycle
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, "owed, then the next flight: it has its own battery empty", tostring(spoken("lowbat", from, w.cycle)))
end
-- Disarmed and armed again between two passes of the announcements, which never see the disarm. `spokenBefore`:
-- "battery empty" was spoken before the loss; else the pack was not empty yet. `late`: the receiver's readings stay
-- away after the return, so the dashboard opens on its timeout only.
for _, case in ipairs({ { true, false }, { false, false }, { true, true } }) do
  local spokenBefore, late = case[1], case[2]
  local name = (spokenBefore and "short disarm, spoken before the loss" or "short disarm, owed") .. (late and ", opened on the timeout" or "")
  local widget = connected("dashboard", false)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local audioState, process = widget.audioState, Audio.process
  w.armed = true
  run(widget, 100)
  if spokenBefore then w.used, w.fuel = 5000, 0 run(widget, 100) end
  if late then
    -- From just before the loss on, so that the dashboard's last reading of them is an empty one.
    w.noLinkRows = true
    run(widget, 10)
    lose(widget, 10)
    run(widget, 300)
  else
    lose(widget, 10)
    run(widget, 100)
  end
  check(widget.connectionReady == true and (late and 1 or 0) == (widget._flightWentOn and 0 or 1), name .. ": opened as meant (control)",
    tostring(widget.connectionReady) .. " " .. tostring(widget._flightWentOn))
  check(_G.rfsuite.require("tasks/msp/runtime.lua").getState().identityRestored == true and (zeroCounts(audioState)) == spokenBefore,
    name .. ": the flight before went on, zero counts where the pack is empty (control)", tostring(audioState.fuelEstimate))
  Audio.process = function() end
  w.armed = false
  for _ = 1, 30 do cycle(widget) if _G.rfsuite.session.mcu_id == nil then break end end
  w.armed = true
  run(widget, 3)
  Audio.process = process
  check(audioState.flightArmed == true, name .. ": the announcements saw no disarm (control)")
  w.used, w.fuel = 500, 90
  -- No fuel figure is judged before the start screen's own timeout, counted from the return.
  for _ = 1, 300 do if audioState.fuelEstimate ~= false then break end cycle(widget) end
  check(audioState.fuelEstimate == nil, name .. ": the timeout is over (control)", tostring(audioState.fuelEstimate))
  run(widget, 50)
  local from = w.cycle
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, name .. ": the next flight has its own battery empty", tostring(spoken("lowbat", from, w.cycle)))
end
-- The same with the board answering who it is in between: the connection after it is a new one, and owes nothing from
-- the flight before. `fresh`: a pack that shows charge, which has its own "battery empty"; else the one that ran empty.
for _, fresh in ipairs({ false, true }) do
  local name = "short disarm, the board answers, " .. (fresh and "fresh pack" or "the empty pack stays")
  local widget = connected("dashboard", false)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local audioState, process = widget.audioState, Audio.process
  w.armed = true
  run(widget, 100)
  w.linkDown = true
  w.forget()
  run(widget, 10)
  w.used, w.fuel = 5000, 0
  w.linkDown = false
  run(widget, 100)
  check(zeroCounts(audioState) and not Msp.isFblConnected(), name .. ": zero counts in the flight before (control)",
    tostring(audioState.fuelEstimate))
  Audio.process = function() end
  w.armed = false
  for _ = 1, 100 do cycle(widget) if widget.lastFblConnected == true then break end end
  w.armed = true
  run(widget, 10)
  Audio.process = process
  check(widget.lastFblConnected == true and audioState.flightArmed == true, name .. ": the board has answered, no disarm seen (control)",
    tostring(widget.lastFblConnected) .. " " .. tostring(audioState.flightArmed))
  check(not zeroCounts(audioState), name .. ": nothing is left of the flight before", tostring(audioState.fuelEstimate))
  local from = w.cycle
  if fresh then w.used, w.fuel = 500, 90 end
  run(widget, 300)
  check(widget.startupComplete == true and spoken("lowbat", from, w.cycle) == 0, name .. ": battery empty is not spoken for it",
    tostring(widget.startupComplete) .. " " .. spoken("lowbat", from, w.cycle))
  if fresh then
    from = w.cycle
    w.used, w.fuel = 5000, 0
    run(widget, 100)
    check(spoken("lowbat", from, w.cycle) >= 1, name .. ": the next flight has its own battery empty", tostring(spoken("lowbat", from, w.cycle)))
  end
end
-- The link is lost right after the arming, before the announcements have seen it: the flight goes on, and what they had
-- noted by then is not what decides. The pack reaches the reserve in the gap.
do
  local widget = connected("dashboard", false)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local msp = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  local audioState, process = widget.audioState, Audio.process
  Audio.process = function() end
  w.armed = true
  for _ = 1, 30 do cycle(widget) if msp.lastArmed == true then break end end
  check(msp.lastArmed == true and audioState.flightArmed ~= true, "lost right after the arming: only the MSP runtime knows it (control)",
    tostring(msp.lastArmed) .. " " .. tostring(audioState.flightArmed))
  w.linkDown = true
  w.forget()
  run(widget, 10)
  Audio.process = process
  w.used, w.fuel = 4000, 20
  w.linkDown = false
  local from = w.cycle
  run(widget, 150)
  check(msp.identityRestored == true and widget.state.fuel == 0, "lost right after the arming: the flight goes on, at the reserve (control)",
    tostring(msp.identityRestored) .. " " .. tostring(widget.state.fuel))
  check(spoken("lowbat", from, w.cycle) == 1, "lost right after the arming: battery empty is spoken", tostring(spoken("lowbat", from, w.cycle)))
end
-- What the raw figure and the estimate say apart from each other. `own`: the suite's estimate, which needs some seconds
-- after the return and the start screen does not wait for it; else the board's SmartFuel, where the estimate follows the
-- raw figure. The estimate by the pack: half full, empty, or never steady enough for one. A zero is announced where the
-- board's SmartFuel reads it. The suite's estimate starts anew after the loss and can take a voltage that sags under load
-- for an empty pack, so nothing is judged by it until the 25 s of the start screen are over, and then as after any connect:
-- here a pack that runs empty later on, and one whose low start is used up before. The return is shifted against the
-- telemetry reads, which come every 0.5 s.
for _, case in ipairs({
  { true, "positive", 0 }, { true, "positive", 60 }, { true, "positive", false },
  { true, "zero", 0 }, { true, "zero", 60 }, { true, "zero", false },
  { true, "none", 0 }, { true, "none", 60 }, { true, "none", false },
  -- The raw figure falls: before the estimate is there; after the 25 s, without one.
  { true, "positive", "falling", 45 }, { true, "positive", "falling", 55 }, { true, "positive", "falling", 65 }, { true, "none", "falling", 300, true },
  -- The estimate comes only after the 25 s, over a raw figure of zero.
  { true, "late", 0 },
  { true, "runs empty", 0, nil, true }, { true, "runs empty", 60, nil, true },
  { true, "used up early", 0 }, { true, "used up early", 60 },
  { false, "zero", 0 }, { false, "positive", 60 }, { false, "none", false } }) do
  local own, estimate, raw, fallsAt, speaks = case[1], case[2], case[3], case[4], case[5]
  if fallsAt then raw = 60 end
  local name = string.format("%s, estimate %s, raw figure %s", own and "the suite's estimate" or "the board's SmartFuel", estimate, fallsAt and string.format("falling to 0 at %.1f s", fallsAt / 10) or raw and raw .. " %" or "missing")
  local heard, expected, before, early = 0, 0, 0, 0
  for phase = 0, 4 do
    local widget = connected("dashboard", false)
    local session = _G.rfsuite.session
    if own then session.smartfuel_config.smartfuel_mode = 0 end
    w.noBat, w.fuel = raw == false, raw or 60
    w.used = 1500
    local function pack()
      w.vbat = estimate == "zero" and own and 2100 or 2300
      if estimate == "none" and own then w.vbat = w.cycle % 7 < 3 and 2300 or 2360 end
      if estimate == "used up early" then w.vbat = 2238 end
      if estimate == "late" then w.vbat = (not w.back or w.cycle - w.back < 270) and w.cycle % 7 < 3 and 2360 or 2300 end
    end
    run(widget, 150, pack)
    w.armed = true
    run(widget, 100 + phase, pack)
    w.linkDown = true
    w.forget()
    run(widget, 25, pack)
    w.linkDown = false
    w.back = w.cycle
    local from, figure = w.cycle, nil
    for c = 1, 400 do
      pack()
      if c == fallsAt then w.fuel = 0 end
      if estimate == "runs empty" and c > 270 or estimate == "used up early" then w.used = w.used + 20 end
      cycle(widget)
      local smart = session.smartfuel
      local now = type(smart) == "table" and type(smart.fuel) == "number" and smart.fuel or nil
      if widget.startupComplete == true and now == nil and figure == nil then before = before + 1 end
      figure = figure or now
      if (own and c < 250 or not own and figure == nil) and spoken("lowbat", from, w.cycle) > 0 then early = early + 1 end
    end
    heard = heard + (spoken("lowbat", from, w.cycle) > 0 and 1 or 0)
    expected = expected + ((estimate == "zero" and not own or speaks) and 1 or 0)
    local as = figure == nil and "none" or figure <= 0 and "zero" or "positive"
    check(as == ((estimate == "late" or estimate == "runs empty" or estimate == "used up early") and "positive" or estimate), name .. ": staged as meant (control)", as)
  end
  check(heard == expected, name .. ": battery empty in " .. expected .. " of 5 flights", tostring(heard))
  check(early == 0, name .. ": not before the estimate" .. (own and ", nor within the 25 s" or ""), tostring(early))
  if own then check(before > 0, name .. ": the announcements were open before the estimate (control)", tostring(before)) end
end
-- The suite's own estimate in a flight that goes on: it starts once, without the model's own mode and reserve, whatever these
-- are, because taking them in would start it again under load. The voltage sags 6 s after the return. After the landing they
-- apply again.
do
  local inFlight = {}
  for _, case in ipairs({ { "no setting" }, { "VOLTAGE mode", 1 }, { "a reserve of 10 %", nil, 10 }, { "a reserve of 45 %", nil, 45 } }) do
    local name = "the suite's estimate, " .. case[1]
    local widget, mcu = connected("dashboard", false)
    local Store = _G.rfsuite.require("lib/model_preferences.lua")
    local prefs = Store.loadByMcuId(mcu, true)
    prefs.battery = prefs.battery or {}
    prefs.battery.smartfuel_source, prefs.battery.consumption_warning_percentage = case[2], case[3]
    assert(Store.saveByMcuId(mcu, prefs))
    FC.replies[SMARTFUEL_CONFIG] = { 0, 10, 50, 40 }
    w.vbat, w.fuel = 2430, 0
    lose(widget, 60)
    run(widget, 600)
    local session = _G.rfsuite.session
    local function own()
      local battery = type(session.modelPreferences) == "table" and session.modelPreferences.battery or {}
      return battery.smartfuel_source == case[2] and battery.consumption_warning_percentage == case[3]
    end
    check(own(), name .. ": read from the card (control)")
    w.armed = true
    run(widget, 100)
    lose(widget, 10)
    w.vbat = 2340
    local from, figures = w.cycle, {}
    for c = 1, 400 do
      if c == 60 then w.vbat = 2244 end
      w.used = (w.used or 1500) + 1
      cycle(widget)
      if c % 50 == 0 then
        local smart = session.smartfuel
        figures[#figures + 1] = type(smart) == "table" and type(smart.fuel) == "number" and string.format("%.1f", smart.fuel) or "-"
      end
    end
    local line = table.concat(figures, " ")
    inFlight[1] = inFlight[1] or line
    check(_G.rfsuite.require("tasks/msp/runtime.lua").getState().identityRestored == true, name .. ": the flight goes on (control)")
    check(line == inFlight[1] and string.find(line, "%d") ~= nil, name .. ": the same figures as without a setting", line)
    check(spoken("lowbat", from, w.cycle) == 0, name .. ": a pack that is not empty is not called empty")
    w.armed, w.vbat = false, 2340
    run(widget, 600)
    check(own(), name .. ": applies again after the landing")
  end
end
-- Landed without an answer of the board and armed again within the 25 s: the raw figure is not judged before they are over.
for _, falls in ipairs({ 100, 200 }) do
  local name = string.format("armed again after the landing, raw figure 0 from %d s on", falls // 10)
  local widget = connected("dashboard", false)
  _G.rfsuite.session.smartfuel_config.smartfuel_mode = 0
  local function pack() w.vbat = w.cycle % 7 < 3 and 2300 or 2360 end
  w.fuel = 60
  run(widget, 150, pack)
  w.armed = true
  run(widget, 100, pack)
  w.drop[MSP_API_VERSION] = true
  lose(widget, 25)
  local from, open = w.cycle, false
  for c = 1, 240 do
    pack()
    if c == 50 then w.armed = false elseif c == 80 then w.armed = true end
    if c == falls then w.fuel = 0 end
    cycle(widget)
    if c > 80 and widget.startupComplete == true then open = true end
  end
  check(open, name .. ": the announcements are open (control)")
  check(spoken("lowbat", from, w.cycle) == 0, name .. ": not announced")
end
-- A craft that gets no estimate: the first call of the announcements after the 25 s judges the raw figure, whatever their pace
-- was before. Where they open only then, as after a connect, the first call does as well.
for phase = 0, 4 do
  local name = "the end of the 25 s, return shifted by " .. phase
  local widget = connected("dashboard", false)
  _G.rfsuite.session.smartfuel_config.smartfuel_mode = 0
  local function pack() w.vbat = w.cycle % 7 < 3 and 2300 or 2360 end
  w.fuel = 60
  run(widget, 150, pack)
  w.armed = true
  run(widget, 100 + phase, pack)
  lose(widget, 25)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local audioState, process, calls, judged = widget.audioState, Audio.process, 0, nil
  Audio.process = function(...)
    local released = audioState.fuelEstimate ~= false
    if released then calls = calls + 1 end
    local a, b = process(...)
    if released and judged == nil and audioState.fuelSeenPositive == true then judged = calls end
    return a, b
  end
  run(widget, 300, pack)
  Audio.process = process
  check(judged == 1, name .. ": judged with the first call", tostring(judged))
end
-- A local function of the dashboard's runtime by its name, through the functions that use it.
local function runtimeLocal(fn, name, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if n == nil then return nil end
    if type(v) == "function" then
      if n == name then return v end
      local found = runtimeLocal(v, name, seen)
      if found then return found end
    end
  end
end
-- After the landing of such a flight: the menus write nothing and erase nothing before the board has answered, or the start
-- screen's own timeout is over; what is spoken does not wait. The link knows no board before it has answered itself.
for _, answers in ipairs({ true, false }) do
  local name = "menus after the landing, the board " .. (answers and "answers" or "does not answer")
  local widget, mcu = connected("dashboard", true)
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  local msp = _G.rfsuite.require("tasks/msp/runtime.lua").getState
  local function offered() return Views.condition("connectionReadyDisarmed", widget) or Views.condition("batteryProfileOffered", widget) end
  check(offered(), name .. ": offered before the flight (control)")
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  local back = w.cycle
  run(widget, 80)
  check(_G.rfsuite.session.mcu_id == mcu and msp().link.id == nil, name .. ": the settings are back, the link knows no board")
  -- Over the radio-wide level as well: the model's own goes with the landing.
  w.armed, w.esc = false, 150
  w.drop[MSP_API_VERSION] = true
  local landed, early, openAt = w.cycle, 0, nil
  -- A pack picked now would be written to a board that has not said who it is.
  run(widget, 20)
  local pick, apply = widget.state.batteryPick, runtimeLocal(widget.refresh, "batteryPickApplyStep")
  check(type(apply) == "function", name .. ": the battery pick's step is found (control)")
  widget.preferences = widget.preferences or {}
  widget.preferences.flightlog = { enabled = true, set_fc_profile = true }
  pick.loaded, pick.byId, widget._batteryPickRequest = true, { A1 = { id = "A1", profile = 2 } }, "A1"
  apply(widget)
  check(pick.applied == "refused:not ready", name .. ": a battery pick is refused", tostring(pick.applied))
  for _ = 1, 300 do
    if answers and w.cycle == landed + 50 then w.drop[MSP_API_VERSION] = nil end
    cycle(widget)
    if offered() then
      openAt = openAt or w.cycle
      if msp().link.id == nil and w.cycle - back < 250 then early = early + 1 end
    end
  end
  check(widget.connectionReady == true, name .. ": the dashboard is open (control)")
  check(early == 0, name .. ": nothing offered before", tostring(early))
  check(openAt ~= nil and (answers and msp().link.id == mcu or not answers and openAt - back >= 250), name .. ": offered after it", tostring(openAt and openAt - back))
  check(spoken("esctemp", landed, landed + 100) >= 1, name .. ": an ESC far too hot is spoken meanwhile")
end
-- A model that keeps the suite's fuel figures off the radio's telemetry keeps them off after a loss in flight as well, while
-- the estimate itself goes on.
for _, case in ipairs({ { "published", nil }, { "switched on", true }, { "switched off", false } }) do
  local name = "the fuel sensors, " .. case[1]
  local widget, mcu = connected("dashboard", false)
  local Store = _G.rfsuite.require("lib/model_preferences.lua")
  local prefs = Store.loadByMcuId(mcu, true)
  prefs.battery = prefs.battery or {}
  prefs.battery.smartfuel_publish = case[2]
  assert(Store.saveByMcuId(mcu, prefs))
  FC.replies[SMARTFUEL_CONFIG] = { 0, 10, 50, 40 }
  w.vbat, w.fuel = 2430, 0
  lose(widget, 60)
  run(widget, 600)
  w.armed = true
  run(widget, 100)
  lose(widget, 10)
  local Runtime = _G.rfsuite.require("tasks/msp/runtime.lua")
  for _ = 1, 60 do cycle(widget) if Runtime.getState().identityRestored == true then break end end
  check(Runtime.getState().identityRestored == true, name .. ": the flight goes on (control)")
  local pushed, plain = 0, _G.setTelemetryValue
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, label)
    if label == "SmFt" or label == "SmCp" then pushed = pushed + 1 end
    return plain(id, sub, instance, value, unit, prec, label)
  end
  run(widget, 200, function() w.used = (w.used or 1500) + 5 end)
  _G.setTelemetryValue = plain
  local smart = _G.rfsuite.session.smartfuel
  check(type(smart) == "table" and smart.board == false and type(smart.fuel) == "number", name .. ": the suite estimates (control)")
  check((pushed > 0) == (case[2] ~= false), name .. ": as the model has it", tostring(pushed))
end
-- The flight controller's SmartFuel until the landing, 27 s after the return; then no answer, armed again, and the suite's own
-- estimate starts under load at zero: the figure above zero was the other one's. Also where the flight controller's SmartFuel
-- has given no figure since the return.
for _, silent in ipairs({ false, true }) do
  local name = "armed again after the landing, SmartFuel " .. (silent and "without a figure " or "") .. "before it"
  local widget = connected("dashboard", false)
  w.used, w.fuel = 1500, 60
  w.armed = true
  run(widget, 100)
  w.noBat = silent
  lose(widget, 25)
  local figures = 0
  run(widget, 270, function()
    local given = _G.rfsuite.session.smartfuel
    if type(widget.audioState.fuelEstimate) == "number" or (w.linkDown ~= true and type(given) == "table" and type(given.fuel) == "number") then
      figures = figures + 1
    end
  end)
  check(_G.rfsuite.session.smartfuel.board == true and (figures == 0) == silent, name .. ": as meant (control)", tostring(figures))
  if not silent then check(widget.audioState.fuelSeenPositive == true, name .. ": its figure was judged (control)") end
  w.noBat = nil
  w.drop[MSP_API_VERSION] = true
  w.armed = false
  run(widget, 10)
  w.armed, w.vbat, w.fuel = true, 2100, 0
  local from = w.cycle
  run(widget, 120)
  local smart = _G.rfsuite.session.smartfuel
  check(widget.audioState.fuelEstimate == false, name .. ": it waits", tostring(widget.audioState.fuelEstimate))
  check(type(smart) == "table" and smart.board == false and smart.fuel == 0, name .. ": the suite's own estimate is at zero (control)", tostring(type(smart) == "table" and smart.fuel))
  check(spoken("lowbat", from, w.cycle) == 0, name .. ": not announced")
end
-- A pass stopped between the early opening and the guard of the fuel announcements, then a landing without an answer and armed
-- again: the raw figure is still not judged within the 25 s.
do
  local name = "early opening cut short"
  local widget = connected("dashboard", false)
  _G.rfsuite.session.smartfuel_config.smartfuel_mode = 0
  local function pack() w.vbat = w.cycle % 7 < 3 and 2300 or 2360 end
  w.fuel = 60
  run(widget, 150, pack)
  w.armed = true
  run(widget, 100, pack)
  w.drop[MSP_API_VERSION] = true
  lose(widget, 25)
  local from = w.cycle
  check(stopWhen(widget, 60, "l", function() return widget._flightWentOn == true end), name .. ": the pass was stopped")
  -- Known before the next pass: the function script can decode the frame between two passes of the widget.
  w.armed, Stubs.sensors["ARM"] = false, 0
  run(widget, 20, pack)
  w.armed = true
  run(widget, 60, pack)
  check(widget.startupComplete == true, name .. ": the announcements are open (control)")
  w.fuel = 0
  while w.cycle - from < 240 do pack() cycle(widget) end
  check(spoken("lowbat", from, w.cycle) == 0, name .. ": not announced")
end
-- A pass stopped while the settings are put back into the session, before the id that comes last: the next pass finishes it.
-- It needs no new armed reading for that: all values were taken back on a current one, only showing them was left.
do
  local name = "putting back cut short"
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  local session = _G.rfsuite.session
  local state = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  check(stopWhen(widget, 60, "l", function()
    return state.identityRestored == true and session.mcu_id == nil and session.modelPreferences ~= nil
  end), name .. ": the pass was stopped")
  w.noCurrent = true
  run(widget, 1)
  check(session.mcu_id == mcu and settingsVolts() == 6.5, name .. ": finished by the next pass", tostring(session.mcu_id))
  run(widget, 4)
  w.noCurrent = false
  run(widget, 5)
  check(settingsVolts() == 6.5 and type(session.modelPreferencesFile) == "string", name .. ": the settings are back with their file")
end
-- The same, stopped between two of the values: nothing half is shown, and the next current armed reading brings all of it.
do
  local name = "putting back cut short between the values"
  local widget, mcu = connected("dashboard", true)
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  local session = _G.rfsuite.session
  check(stopWhen(widget, 60, "l", function()
    local values = Msp.getState().values
    return Msp.getState().identityRestored == true and values.modelPreferences ~= nil and values.mcuId == nil
  end), name .. ": the pass was stopped")
  w.noCurrent = true
  run(widget, 5)
  check(session.mcu_id == nil and session.modelPreferences == nil, name .. ": no id and no settings shown", tostring(session.mcu_id))
  w.noCurrent = false
  run(widget, 5)
  check(session.mcu_id == mcu and settingsVolts() == 6.5 and type(session.modelPreferencesFile) == "string", name .. ": all of it is back")
end
-- A settings page that is open over the loss makes itself an empty table in the session, on each of its passes without one.
do
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  local session, made = _G.rfsuite.session, 0
  run(widget, 40, function()
    if session.modelPreferences == nil then session.modelPreferences, made = { battery = {} }, made + 1 end
  end)
  check(made > 0, "a page's empty table: made after the return (control)")
  check(_G.rfsuite.session.mcu_id == mcu and settingsVolts() == 6.5, "a page's empty table: the model's settings are back all the same", tostring(settingsVolts()))
end
-- A pass stopped while SmartFuel's configuration is built anew for the settings put back: the flight controller's SmartFuel is
-- used all the same.
do
  local name = "SmartFuel's configuration cut short"
  local widget = connected("dashboard", true)
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  w.armed = true
  run(widget, 50)
  lose(widget, 30)
  -- The armed state comes later than the rest, so the configuration is built once without what is put back.
  w.noArmSensor = true
  run(widget, 25)
  w.noArmSensor = nil
  local before = _G.rfsuite.session.smartfuel
  check(type(before) == "table" and before.board == false, name .. ": one without the settings is there (control)")
  check(stopWhen(widget, 60, "c", function(fn) return fn == "scaleField" and Msp.getState().identityRestored == true end), name .. ": the pass was stopped")
  run(widget, 40)
  local smart = _G.rfsuite.session.smartfuel
  check(type(smart) == "table" and smart.board == true, name .. ": the flight controller's SmartFuel is used")
end
-- The landing is stopped while the settings are taken out of the session, and the craft is armed again at once. The flight
-- goes on as after any loss, on the consumption the flight controller counts: an own VOLTAGE mode that stood on would put its
-- estimate into the flight log.
do
  local name = "landing cut short"
  local widget, mcu = connected("dashboard", false)
  _G.fstat = function(path)
    if path == _G.rfsuite.paths.core then return { size = 0 } end
    local f = io.open(path, "r")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return { size = size }
  end
  _G.getDateTime = function() return { year = 2026, mon = 1, day = 1, hour = 12, min = 0, sec = 0 } end
  local FlightLog = _G.rfsuite.require("lib/flight_log.lua")
  local Store = _G.rfsuite.require("lib/model_preferences.lua")
  local prefs = Store.loadByMcuId(mcu, true)
  prefs.battery = prefs.battery or {}
  prefs.battery.smartfuel_source, prefs.battery.smartfuel_publish = 1, false
  assert(Store.saveByMcuId(mcu, prefs))
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  local radio = Preferences.load()
  radio.flightlog = radio.flightlog or {}
  radio.flightlog.enabled, radio.flightlog.min_seconds = true, 5
  assert(Preferences.save(radio))
  _G.rfsuite.preferences, widget.preferences = radio, radio
  FC.replies[SMARTFUEL_CONFIG] = { 0, 10, 50, 40 }
  -- Full, so that the VOLTAGE mode itself counts nothing before the loss.
  w.vbat, w.used = 2520, 10
  lose(widget, 60)
  run(widget, 600)
  Stubs.sensors["SmCp"] = nil
  w.armed = true
  run(widget, 60)
  lose(widget, 10)
  run(widget, 60)
  local session = _G.rfsuite.session
  check(session.mcu_id == mcu, name .. ": the flight goes on (control)")
  w.armed = false
  check(stopWhen(widget, 20, "l", function() return session.mcu_id == nil and session.modelPreferences ~= nil end), name .. ": the pass was stopped")
  local Armed = _G.rfsuite.require("lib/armed.lua")
  local isArmed = Armed.isArmed
  w.armed, Stubs.sensors["ARM"] = true, 1
  Armed.isArmed = function() return true end
  run(widget, 5)
  Armed.isArmed = isArmed
  check(session.modelPreferences == nil, name .. ": the settings go all the same")
  w.vbat, w.used = 2250, 300
  run(widget, 300)
  w.armed = false
  run(widget, 300)
  local f = io.open(FlightLog.csvPath and FlightLog.csvPath() or FlightLog.flightsPath(), "r")
  local text = f and f:read("a") or ""
  if f then f:close() end
  local header, line = string.match(text, "^([^\n]*)\n.-([^\n]+)\n?$")
  local columns, values = {}, {}
  for c in string.gmatch((header or "") .. ",", "([^,]*),") do columns[#columns + 1] = c end
  for v in string.gmatch((line or "") .. ",", "([^,]*),") do values[#values + 1] = v end
  local mah = nil
  for i, c in ipairs(columns) do if c == "mah" then mah = tonumber(values[i]) end end
  check(mah == 300, name .. ": the flight log has the consumption counted, 300 mAh", tostring(line))
end
-- A craft that measures no battery: no estimate, and the raw figure is always zero. Never announced, a loss or not.
do
  local widget = connected("dashboard", false)
  local session = _G.rfsuite.session
  for _, config in ipairs({ session.battery_config, session.batteryConfig }) do
    config.batteryCapacity = 0
    for profile = 0, 5 do config["batteryCapacity_" .. profile] = 0 end
  end
  session.smartfuel_config.smartfuel_mode = 0
  if type(session.smartfuel) == "table" then session.smartfuel.fuel = nil end
  w.used, w.fuel = 0, 0
  w.armed = true
  run(widget, 100)
  local from = w.cycle
  lose(widget, 10)
  run(widget, 150)
  local smart = session.smartfuel
  check(widget.connectionReady == true and widget.state.fuel == 0 and widget.state.fuelTelemetrySeen == true
    and not (type(smart) == "table" and type(smart.fuel) == "number"), "no battery measured: a raw zero, no estimate (control)",
    tostring(widget.state.fuel) .. " " .. tostring(type(smart) == "table" and smart.fuel))
  check(spoken("lowbat", from, w.cycle) == 0, "no battery measured: not announced", tostring(spoken("lowbat", from, w.cycle)))
end
-- Charge seen after the return counts by itself, and after a disarm too short for the announcements to see the pack is
-- empty without having shown charge again. Where the board did not answer in between, the suite's own estimate starts
-- under load in place of the board's SmartFuel: nothing is spoken within 25 s of the arming, and after them a figure above
-- zero has to come first. Where it did, this is a new connection, which has to see charge first, as after any connect.
for _, answers in ipairs({ false, true }) do
  local name = "charge after the return, the board " .. (answers and "answers" or "does not answer")
  local widget = connected("dashboard", false)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local audioState, process = widget.audioState, Audio.process
  w.armed = true
  run(widget, 100)
  lose(widget, 10)
  run(widget, 300)
  check(audioState.fuelSeenPositive == true, name .. ": seen (control)")
  Audio.process = function() end
  if not answers then w.drop[MSP_API_VERSION] = true end
  w.armed = false
  for _ = 1, 30 do cycle(widget) if _G.rfsuite.session.mcu_id == nil then break end end
  -- Answered: the id as well. Armed before that, nothing more is asked of the board in this flight.
  if answers then for _ = 1, 100 do cycle(widget) if widget.lastFblConnected == true and _G.rfsuite.session.mcu_id ~= nil then break end end end
  w.armed = true
  -- By voltage too: without an answer the suite estimates the fuel itself, anew from here on.
  w.vbat, w.used, w.fuel = 2100, 5000, 0
  -- Until the new estimate is in: the figure from before would show the announcements charge once more.
  for i = 1, 120 do cycle(widget) if i >= 20 and (answers or widget.state.fuel == 0) then break end end
  Audio.process = process
  check(answers or widget.state.fuel == 0, name .. ": empty when they go on (control)", tostring(widget.state.fuel))
  check(audioState.flightArmed == true, name .. ": the announcements saw no disarm (control)")
  check((widget.lastFblConnected == true) == answers, name .. ": as meant (control)", tostring(widget.lastFblConnected))
  local from = w.cycle
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) == 0, name .. ": battery empty waits", tostring(spoken("lowbat", from, w.cycle)))
  check((audioState.fuelEstimate == false) == (not answers), name .. ": for the 25 s where it did not answer alone", tostring(audioState.fuelEstimate))
  if not answers then
    run(widget, 200)
    check(audioState.fuelEstimate == nil, name .. ": the 25 s are over", tostring(audioState.fuelEstimate))
    w.vbat = 2430
    lose(widget, 25)
    w.used, w.fuel = 500, 90
    run(widget, 350)
    w.used, w.fuel = 5000, 0
    from = w.cycle
    run(widget, 100)
    check(spoken("lowbat", from, w.cycle) >= 1, name .. ": spoken after charge", tostring(spoken("lowbat", from, w.cycle)))
  end
end
-- Whom that wait does not touch: a landing after such a flight, armed again after the answer, a flight without a loss, and a
-- craft whose fuel the suite estimates all along.
for _, case in ipairs({ "landed, no answer", "armed again after the answer", "no loss", "the suite's own estimate" }) do
  local widget = connected("dashboard", false)
  local audioState = widget.audioState
  if case == "the suite's own estimate" then _G.rfsuite.session.smartfuel_config.smartfuel_mode = 0 end
  w.armed = true
  run(widget, 100)
  if case ~= "no loss" then lose(widget, 25) end
  run(widget, 300)
  if case ~= "armed again after the answer" then w.drop[MSP_API_VERSION] = true end
  w.armed = false
  run(widget, case == "armed again after the answer" and 100 or 15)
  local held = 0
  if case ~= "landed, no answer" then w.armed = true end
  run(widget, 100, function() if audioState.fuelEstimate == false then held = held + 1 end end)
  check(held == 0, "no wait for the fuel: " .. case, tostring(held))
end
-- "Battery empty" spoken on the ground, then a fresh pack: the flight has its own, also after a loss in it.
do
  local widget = connected("dashboard", false)
  local audioState = widget.audioState
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", 0, w.cycle) >= 1, "spoken on the ground: spoken (control)")
  w.used, w.fuel = 500, 90
  run(widget, 50)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  run(widget, 100)
  local from = w.cycle
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, "spoken on the ground: the flight has its own battery empty", tostring(spoken("lowbat", from, w.cycle)))
end
-- That one was spoken never keeps the next pack silent, whatever else was missed: here the disarm and the arming between
-- two flights, with no loss in the first. `charge`: the tenths of a second the new pack shows charge before the loss;
-- `during`: it runs empty while the link is away, else 8 s after the return.
for _, case in ipairs({ { 0, false }, { 10, false }, { 140, false }, { 200, false }, { 30, true }, { 200, true } }) do
  local charge, during = case[1], case[2]
  local name = string.format("new pack, %.0f s of charge before the loss, empty %s", charge / 10, during and "in it" or "after it")
  local widget = connected("dashboard", false)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local audioState, process = widget.audioState, Audio.process
  w.armed = true
  run(widget, 100)
  w.used, w.fuel = 5000, 0
  run(widget, 100)
  Audio.process = function() end
  w.armed = false
  run(widget, 5)
  w.armed = true
  run(widget, 5)
  Audio.process = process
  check(spoken("lowbat", 0, w.cycle) >= 1 and audioState.flightArmed == true, name .. ": spoken, and no disarm seen (control)")
  if charge > 0 then w.used, w.fuel = 500, 90 run(widget, charge) end
  w.linkDown = true
  w.forget()
  run(widget, 10)
  if during then w.used, w.fuel = 5000, 0 else w.used, w.fuel = 500, 90 end
  w.linkDown = false
  local from = w.cycle
  if not during then
    run(widget, 80)
    w.used, w.fuel = 5000, 0
  end
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, name .. ": battery empty is spoken", tostring(spoken("lowbat", from, w.cycle)))
end
-- A second loss in a flight that went on: what is owed is still owed after it.
do
  local widget = connected("dashboard", false)
  w.armed = true
  run(widget, 100)
  lose(widget, 10)
  run(widget, 100)
  w.linkDown = true
  w.forget()
  run(widget, 10)
  w.used, w.fuel = 5000, 0
  w.linkDown = false
  local from = w.cycle
  run(widget, 100)
  check(spoken("lowbat", from, w.cycle) >= 1, "second loss: battery empty is spoken after it", tostring(spoken("lowbat", from, w.cycle)))
end
-- The receiver's own readings stay away after the return, so the dashboard opens on its timeout only: the flight
-- goes on all the same, and what is owed stays owed.
do
  local widget = connected("dashboard", false)
  w.armed = true
  run(widget, 100)
  w.noLinkRows = true
  run(widget, 10)
  lose(widget, 10)
  w.used, w.fuel = 5000, 0
  local from = w.cycle
  run(widget, 200)
  check(widget.connectionReady ~= true and not widget._flightWentOn, "no receiver readings: shut before the timeout (control)")
  run(widget, 120)
  check(widget.connectionReady == true and spoken("lowbat", from, w.cycle) >= 1, "no receiver readings: battery empty is spoken once the dashboard is open",
    tostring(widget.connectionReady) .. " " .. spoken("lowbat", from, w.cycle))
end
-- The flight goes on, and the pass in which the dashboard opens is stopped: the level is still not announced as
-- that of a new connection.
do
  local widget = connected("dashboard", false)
  w.armed = true
  run(widget, 100)
  lose(widget, 10)
  local from = w.cycle
  check(stopWhen(widget, 100, "l", function() return widget.connectionReady == true and widget.startupComplete ~= true end),
    "opening cut short: the pass was stopped")
  run(widget, 200)
  check(widget.audioState.initialFuelAnnounced == true and #levels(from, w.cycle) == 0, "opening cut short: the level is not announced",
    table.concat(levels(from, w.cycle), " "))
end
-- The first reading in a flight that goes on, stopped while it is taken.
do
  local widget = connected("dashboard", false, true)
  w.armed = true
  run(widget, 100)
  lose(widget, 60)
  run(widget, 100)
  local from, audioState = w.cycle, widget.audioState
  w.noFuel, w.used, w.fuel = false, 0, 100
  check(stopWhen(widget, 60, "l", function() return (audioState.initialFuelAnnounced == true) ~= (audioState.seedInitialFuel == nil) end),
    "first reading cut short: the pass was stopped")
  run(widget, 200)
  check(#levels(from, w.cycle) == 0, "first reading cut short: the level is not announced", table.concat(levels(from, w.cycle), " "))
end
-- The settings are back, and the disarm is in the readings before the armed state of the runtime follows.
do
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  lose(widget, 10)
  run(widget, 40)
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local Armed = _G.rfsuite.require("lib/armed.lua")
  local isArmed, isUncertain = Armed.isArmed, Armed.isUncertain
  Armed.isArmed = function() return false end
  Armed.isUncertain = function() return true end
  check(_G.rfsuite.session.mcu_id == mcu, "late disarm: the settings are back", tostring(_G.rfsuite.session.mcu_id))
  w.armed = false
  for _ = 1, 10 do
    cycle(widget)
    local armed, current = Msp.armedReading()
    if current == true and armed == false then break end
  end
  run(widget, 2)
  check(_G.rfsuite.session.mcu_id == nil, "late disarm: they go with the reading", tostring(_G.rfsuite.session.mcu_id))
  Armed.isArmed, Armed.isUncertain = isArmed, isUncertain
end
-- The link goes while the craft is disarmed: nothing is kept, also when it comes back armed.
do
  local widget, mcu = connected("dashboard", true)
  lose(widget, 10)
  w.armed = true
  run(widget, 100)
  check(_G.rfsuite.session.mcu_id == nil, "lost disarmed, back armed: nothing is put back", tostring(_G.rfsuite.session.mcu_id))
end
-- A page or the dashboard replaces the session's table when it saves or reads the file again.
do
  local widget = connected("dashboard", true)
  local newer = { battery = { alert_type = 2 } }
  w.armed = true
  run(widget, 50)
  _G.rfsuite.session.modelPreferences = newer
  lose(widget, 10)
  run(widget, 20)
  check(_G.rfsuite.session.modelPreferences == newer, "newer settings in the session are the ones put back", tostring(alertType()))
end
-- The model's page saves the model's file while the link is away in flight: what is put back is what the file
-- holds then, so a later save of the session does not take the page's change back. The file is read on a pass
-- without a link, or where the link is back at once on a pass of its own before the settings are put back.
-- `stale`: the disconnect was stopped between the id and the settings, so the session still has the older table.
-- `refused`: the card does not give the file that many times; at last the flight has the older settings, marked.
for _, case in ipairs({ { away = 5 }, { away = 0 }, { away = 0, stale = true }, { away = 0, refused = 3 }, { away = 5, refused = 1000 } }) do
  local away = case.away
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  local older = _G.rfsuite.session.modelPreferences
  local olderTheme = older.dashboard.model_theme_preflight
  w.linkDown = true
  run(widget, 10)
  if case.stale then _G.rfsuite.session.modelPreferences = older end
  local Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  local Store = _G.rfsuite.require("lib/model_preferences.lua")
  check(_G.rfsuite.session.mcu_id == nil and Target.set(mcu) == true, "saved while away: the model is edited without its board")
  local prefs = Target.tableFor(mcu)
  prefs.dashboard.model_theme_preflight = "system/grid"
  check(Target.save(mcu) == true, "saved while away: written")
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  check(Msp.getState().heldIdentity ~= nil and Msp.getState().heldIdentity.fileChanged == true, "saved while away: noted beside what was put aside")
  local reads, together, load = 0, false, Store.loadByMcuId
  Store.loadByMcuId = function(...)
    reads = reads + 1
    local got, path = load(...)
    if reads <= (case.refused or 0) then got.loadError = "refused" end
    return got, path
  end
  run(widget, away)
  w.linkDown = false
  for _ = 1, 40 do
    local before, was = reads, Msp.getState().identityRestored
    cycle(widget)
    if reads > before and was ~= true and Msp.getState().identityRestored == true then together = true end
  end
  Store.loadByMcuId = load
  check((case.refused and reads == math.min(case.refused + 1, 20) or reads == 1) and not together, "saved while away: read once, not on the pass that puts the settings back", reads .. ", " .. tostring(together))
  run(widget, 40)
  local session = _G.rfsuite.session
  local function theme(p) return type(p) == "table" and type(p.dashboard) == "table" and p.dashboard.model_theme_preflight or nil end
  if case.refused == 1000 then
    check(session.mcu_id == mcu and alertType() == 1 and session.modelPreferences.loadError ~= nil, "saved while away, never read: the older settings, marked")
    check(olderTheme ~= "system/grid" and theme(session.modelPreferences) == olderTheme, "saved while away, never read: the older theme, not the one of the read that failed",
      tostring(theme(session.modelPreferences)))
    check(select(2, Target.current()) ~= session.modelPreferences, "saved while away, never read: the page does not take them")
    Target.clear()
    goto next
  end
  check(session.mcu_id == mcu and alertType() == 1 and theme(session.modelPreferences) == "system/grid",
    "saved while away: the settings put back are the file's", tostring(theme(session.modelPreferences)))
  assert(Store.saveByMcuId(mcu, session.modelPreferences))
  check(theme(Store.loadByMcuId(mcu, true)) == "system/grid", "saved while away: a save of the session keeps the change")
  Target.clear()
  ::next::
end
-- The file saved while the link is away and the card refusing it, on passes where the radio's reading alone says armed and
-- lib/armed.lua has not caught up: the pass that only reads the file counts as armed as well, so nothing is sent.
do
  local widget, mcu = connected("dashboard", true)
  w.armed = true
  run(widget, 50)
  w.linkDown = true
  w.forget()
  run(widget, 10)
  local Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  local Store, Msp = _G.rfsuite.require("lib/model_preferences.lua"), _G.rfsuite.require("tasks/msp/runtime.lua")
  Target.set(mcu)
  Target.tableFor(mcu).dashboard.model_theme_preflight = "system/grid"
  check(Target.save(mcu) == true, "saved while away, read before lib/armed.lua: written (instrument)")
  local load = Store.loadByMcuId
  Store.loadByMcuId = function(id, ...)
    local got, path = load(id, ...)
    if id == mcu then got.loadError = "refused" end
    return got, path
  end
  w.linkDown = false
  local Armed = _G.rfsuite.require("lib/armed.lua")
  local from, late, names = w.cycle, 0, {}
  for k, v in pairs(Armed) do if type(v) == "function" then names[k] = v end end
  for _ = 1, 8 do
    cycle(widget)
    -- What tick() knew of the reading is taken back, so that the next pass has lib/armed.lua's answer alone.
    local state = Msp.getState()
    if state.heldIdentity ~= nil then late = late + 1 state.readingArmed, state.armedKnown, state.lastArmed = false, true, false end
    for k in pairs(names) do Armed[k] = function() return false end end
  end
  for k, v in pairs(names) do Armed[k] = v end
  Store.loadByMcuId = load
  local sent = 0
  for _, list in pairs(w.sent) do for _, at in ipairs(list) do if at > from then sent = sent + 1 end end end
  check(late >= 5, "saved while away, read before lib/armed.lua: the file is owed for several passes (instrument)", tostring(late))
  check(sent == 0, "saved while away, read before lib/armed.lua: nothing is sent to the armed craft", tostring(sent))
  Target.clear()
end
-- The file saved while the link is away, the card refusing it, and another board comes back disarmed: what was
-- put aside ends with that reading, although the file is still owed, and does not come over that craft when it arms.
-- The dashboard leaves a pass out that comes less than its LOGIC_TICK_SECONDS after the last one, and on this clock of 0.1 s
-- steps the rounding decides. So what is counted is the passes on which the runtime ran: the first of them still has the
-- radio's old reading, the second drops it. Of the three lengths one or two
-- have their return on a pass that is left out; all three would mean that the dashboard leaves out more than its tick asks for.
local returnLeftOut = 0
for _, away in ipairs({ 10, 11, 12 }) do
  local widget, mcu = connected("dashboard", true)
  local reply = otherBoard(mcu)
  w.armed = true
  run(widget, 50)
  w.linkDown = true
  w.forget()
  run(widget, away)
  local Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  local Store, Msp = _G.rfsuite.require("lib/model_preferences.lua"), _G.rfsuite.require("tasks/msp/runtime.lua")
  Target.set(mcu)
  Target.tableFor(mcu).dashboard.model_theme_preflight = "system/grid"
  check(Target.save(mcu) == true and Msp.getState().heldIdentity.fileChanged == true, "saved while away, another board: the file is owed (instrument)")
  local load, refused = Store.loadByMcuId, 0
  Store.loadByMcuId = function(id, ...)
    local got, path = load(id, ...)
    if id == mcu then refused = refused + 1 got.loadError = "refused" end
    return got, path
  end
  FC.replies[MSP_UID] = reply
  w.drop[MSP_UID] = true
  w.linkDown, w.armed = false, false
  local first, kept = 0, 0
  local function watch()
    if _G.rfsuite.session.mcu_id == mcu then first = first + 1 end
  end
  local tick, ran, passes = Msp.tick, false, 0
  Msp.tick = function(...) ran, passes = true, passes + 1 return tick(...) end
  run(widget, 3, function()
    watch()
    if passes == 0 then returnLeftOut = returnLeftOut + 1 end
    if ran and Msp.getState().heldIdentity ~= nil then kept = kept + 1 end
    ran = false
  end)
  Msp.tick = tick
  local atArming = Msp.getState().heldIdentity
  w.armed = true
  run(widget, 60, watch)
  Store.loadByMcuId = load
  check(atArming == nil and passes >= 2 and kept <= 1, string.format("saved while away, another board disarmed, link away %d passes: what was put aside is gone at once", away),
    string.format("%d of %d", kept, passes))
  check(first == 0, string.format("saved while away, another board, link away %d passes: the first board's id and settings do not come over it", away), tostring(first))
  Target.clear()
end
check(returnLeftOut == 1 or returnLeftOut == 2, "saved while away, another board disarmed: one or two of the three returns were on a pass that is left out", tostring(returnLeftOut))
for _, loss in ipairs({ 2, 10, 60 }) do
  local widget, mcu = connected("service", true)
  w.armed = true
  run(widget, 50)
  lose(widget, loss)
  run(widget, 100)
  check(_G.rfsuite.session.mcu_id == mcu and alertType() == 1, string.format("service, link away %.1f s: the settings are back", loss / 10),
    tostring(_G.rfsuite.session.mcu_id))
end

check(ruleBroken == 0 and (ruleSeen[true] or 0) > 1000 and (ruleSeen[false] or 0) > 1000,
  "in every case above: the announcements are given the estimate exactly while the settings stand put back",
  string.format("%d wrong, %d with, %d without", ruleBroken, ruleSeen[true] or 0, ruleSeen[false] or 0))

Stubs.releaseCard()
if failures > 0 then
  print(string.format("settings after a link loss: %d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("settings after a link loss: %d checks hold", checks))
