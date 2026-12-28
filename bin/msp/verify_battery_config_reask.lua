-- Whether the battery configuration is asked for again when its connect read went unanswered, and
-- whether the low-voltage alert then works. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_battery_config_reask.lua
--   lua5.3 bin/msp/verify_battery_config_reask.lua --verbose
--
-- The real dashboard runtime is driven through widget.background, one stub clock step (0.1 s) per
-- cycle, with the flight controller stub answering every MSP request from the API modules'
-- simulator responses. Each cycle the flight controller sends a custom telemetry frame with the
-- pack voltage and the arming flags. The radio's MSP_BATTERY_CONFIG requests (command 32) are
-- counted, and the first DROP of them are swallowed without an answer -- what a lost request looks
-- like to the radio.
--
-- What is checked:
--   answered        every request answered: one battery configuration request for the whole
--                   connection, also over two idle minutes after the connect (what a connect that
--                   went right costs), and the alert sounds when the pack drops under the
--                   warning line in flight -- the positive control for the alert;
--   re-asked        the connect read's three requests lost: the connect finishes without the
--                   configuration, then the radio asks again while disarmed, the answer reaches
--                   the session, and the alert sounds in the flight that follows;
--   one name        the answer is stored under the name the connect read uses and under no other, also
--                   where a page opened before had left an empty table under both;
--   never answered  every request lost: the requests after the connect come no closer together
--                   than the first pause and grow apart, one at a time;
--   armed           the connect read lost and the craft armed before the first re-ask: no
--                   request goes out while armed, and none after the disarm either -- the
--                   re-ask ends at the first arm of a connection. Also where the extra check of
--                   the armed state's sensor rows (Msp.armedReading, replaced here) finds none or
--                   only old ones: the arm the MSP runtime reads still ends it;
--   link down       a link that armed (which ended its re-ask) goes down: no request while it is
--                   down, and on the next link, whose connect read is lost too, the re-ask runs
--                   again and reads the configuration;
--   kept, ended     the link lost while armed, back with the craft disarmed: the kept flight is
--                   ended, so this is a new session, and its lost connect read is asked again;
--   kept, goes on   the link lost while armed, back still armed, then the disarm: the same flight
--                   on the same link, so its lost connect read is not asked again;
--   interrupted     the call that queues the request raises (as the widget's instruction limit
--                   does under the caller's pcall), once right after the queue took the request
--                   -- which then goes unanswered, so it is still out on the passes that follow --
--                   and once before it did: no second copy goes out while the first is out, and
--                   the configuration is still read;
--   not confirmed   the link lost while armed and back with frames that carry no armed state: the
--                   kept flight is ended after its wait as a new session, and its lost connect
--                   read is asked again -- also when the first armed-state check after the
--                   settlement raises;
--   kept, no rows   the link lost while armed and back armed on a radio with no armed sensor
--                   rows: the settlement cannot confirm the flight and ends it, but the armed
--                   state held through the flight still ends the re-ask, so after the landing a
--                   lost connect read is not asked again;
--   load fails      the re-ask's module fails to load once: it is loaded again a little later,
--                   and the configuration is read;
--   blocked queue   another client's unanswered request holds the queue for a minute and a half,
--                   longer than the re-ask waits for an answer, and the call that queues the re-ask
--                   raises after the queue took it: never two copies on the queue at once (the
--                   first is taken off by its id before the next goes on), and the configuration
--                   is read once the queue moves;
--   lost callback   the queue is cleared by a dropout too short to count as a disconnect, and the
--                   re-ask's "cleared" callback is stopped before it runs: the re-ask is not left
--                   waiting for it, and the configuration is read;
--   next board      a configuration the re-ask brought in, then the link down and another flight
--                   controller whose connect reads in front of the battery read go unanswered: the
--                   session and the dashboard hold no configuration until its own read answers,
--                   also where the disconnect was stopped part-way, where the link was lost while
--                   armed, and where the next one reads armed before it is disarmed;
--   next pack       the same with a pack of another cell count, no cell count sensor and a flight
--                   controller set to detect the count: the dashboard's count is the new pack's;
--   kept, held      the link lost while armed and back still flying: the configuration the re-ask
--                   brought in is there on every cycle of the rest of the flight and the low-voltage
--                   alert sounds, also where no armed reading confirms the flight;
--   kept, late      the same with the first armed reading 5.2 to 5.6 s after the link is back, when the MSP
--                   runtime no longer holds the armed state and the flight is not settled yet;
--   pause           the event runtime is not called for ten seconds: the same configuration is there on
--                   every pass after it, it is not asked for again, and the alert sounds in the next
--                   flight;
--   pause in flight the same pause while armed: nothing is dropped, and the alert sounds;
--   second flight   after such a flight and its landing, with the same craft on the same link: the
--                   configuration is read again, by the connect reads or, where those are lost or
--                   were never started, by the re-ask, and the alert sounds in the next flight;
--   API fails       the battery API never loads: it is tried after the pauses, not on every pass;
--   no write        no MSP_SET_BATTERY_CONFIG (command 33) leaves the radio in any scenario.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]msp$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/msp/verify_battery_config_reask.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local CMD_READ, CMD_WRITE = 32, 33
-- A read the connect never makes, so no reply to it is cached: the blocked-queue scenario's blocker.
local BLOCKER = 199

-- The most cycles a connect may take: the connect read waits 3 x 5 s when it is lost.
local CONNECT_LIMIT_CYCLES = 600
-- Idle time after the connect in the cost scenario: two minutes.
local IDLE_CYCLES = 1200
-- The re-ask's first pause (FIRST_DELAY_SECONDS in tasks/events/battery_config_reask.lua) plus
-- room for the request to go out and be answered.
local REASK_WITHIN_CYCLES = 100
-- The pack voltage in hundredths of a volt: full, and under the warning line of the simulated
-- configuration (6 cells x 3.50 V = 21.0 V) but above its minimum (6 x 3.30 V = 19.8 V).
local PACK_FULL, PACK_LOW = 2460, 2050
-- Cycles the low pack is held in flight; the alert's own hold is 2 s.
local LOW_CYCLES = 150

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
-- MSP_SET_BATTERY_CONFIG frames over all scenarios.
local allWrites = 0

-- Per world: the cycle count, the battery configuration requests by cycle, the writes, the files
-- played, and how many requests are still to be swallowed. Declared before pushFrame, which reads it.
local w = nil

-- A custom telemetry frame: the battery voltage (0x1011, hundredths of a volt) and the arming flags
-- (0x1202, one byte).
local frameId = 0
local function pushFrame(armed, decivolts)
  frameId = (frameId + 1) & 0xFF
  local f = { 0xEA, 0xC8, frameId, 0x10, 0x11, (decivolts >> 8) & 0xFF, decivolts & 0xFF }
  -- `w.noArm`: frames that carry no armed state at all.
  if not (w and w.noArm) then
    f[#f + 1], f[#f + 2], f[#f + 3] = 0x12, 0x02, armed and 1 or 0
  end
  Stubs.pushFrame(0x88, f)
end

-- The MSP command of the first chunk of a request, as tasks/msp/common.lua frames it (v1 and v3).
local function requestCommand(payload)
  local status = payload[3]
  if status == nil or (status & 0x10) == 0 then return nil end
  if ((status >> 5) & 0x03) == 3 then
    return (payload[4] or 0) | ((payload[5] or 0) << 8)
  end
  return (payload[5] or 0) | ((payload[6] or 0) << 8)
end

local function newWorld(drop)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  frameId = 0
  w = { cycle = 0, reads = {}, writes = 0, played = {}, drop = drop, block = {} }

  _G.playFile = function(path) w.played[#w.played + 1] = { path = path, cycle = w.cycle } end

  local publish = _G.setTelemetryValue
  local written = {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then
      Stubs.sensors[name] = value
      written[name] = true
    end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    return v, written[name] == true
  end
  -- A row counts as current once received since the link came up: a lost link forgets that.
  w.forget = function()
    for k in pairs(written) do written[k] = nil end
  end
  w.current = function(name) written[name] = true end

  local fcPush = Stubs.onPush
  Stubs.onPush = function(frameType, payload)
    if frameType == 0x7A or frameType == 0x7C then
      local cmd = requestCommand(payload)
      if cmd == CMD_WRITE then w.writes = w.writes + 1 allWrites = allWrites + 1 end
      if cmd == CMD_READ then
        w.reads[#w.reads + 1] = w.cycle
        if w.drop > 0 then
          w.drop = w.drop - 1
          return true
        end
      end
      -- `w.block[cmd]`: a command the flight controller never answers (a blocker on the queue).
      if cmd and w.block[cmd] then return true end
    end
    return fcPush(frameType, payload)
  end

  local runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  assert(type(Msp) == "table" and type(Msp.getState) == "function", "msp runtime did not load")
  return widget, Msp
end

-- One host cycle. `armed` nil is the link down: no frame, and the radio reads an RSSI of 0, which
-- is what tasks/msp/runtime.lua takes a lost link from.
local function cycle(widget, armed, decivolts)
  w.cycle = w.cycle + 1
  Stubs.tick()
  local rssi = _G.getRSSI
  if armed ~= nil then
    pushFrame(armed, decivolts or PACK_FULL)
  else
    _G.getRSSI = function() return 0, 45, 42 end
  end
  -- `w.catch`: the pass is protected as the widget's entry point protects it on the radio, which
  -- catches the instruction limit's error and runs the widget again later.
  if w.catch then
    local ok, err = pcall(widget.background, widget)
    if not ok then w.caught[#w.caught + 1] = tostring(err) end
  else
    widget.background(widget)
  end
  _G.getRSSI = rssi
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

local function configRead()
  local session = _G.rfsuite.session
  local config = session and (session.batteryConfig or session.battery_config)
  return type(config) == "table" and config.batteryCellCount ~= nil
end

-- Cycles until the connect chain has started and finished, disarmed, full pack.
local function connect(widget)
  local started = false
  for _ = 1, CONNECT_LIMIT_CYCLES do
    cycle(widget, false)
    local active = onconnectActive()
    if active == true then started = true end
    if started and active == false then return true end
  end
  return false
end

local function readsSince(c)
  local n = 0
  for i = 1, #w.reads do
    if w.reads[i] > c then n = n + 1 end
  end
  return n
end

-- Arms, holds a low pack for LOW_CYCLES, disarms. Whether the low-voltage alert was played.
--
-- Whoever speaks counts. The dashboard's own announcements run in some of these worlds and not in others
-- (its start-up is left to a foreground call this world never makes, or ends at its 25 s timeout), so
-- lib/audio.lua's Audio.process is called here as well, on an owner that carries only what telemetry
-- would put on the dashboard's state and has every other announcement off. Both take the warning line
-- from the session this world's connect and re-ask filled, and both note the alert in the one throttle
-- they share (`__rfsuiteLastLowVoltageAt`) when it is made, also where its sound file is missing.
-- `flying`: the craft is armed already, so the flight goes on rather than starting with an arm.
local function lowPackFlight(widget, flying)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local owner = {
    preferences = { audio_events = {
      voltage_alert = true, governor_state = false, arming_flags = false, model_announcement = false,
      pid_profile = false, rate_profile = false, battery_profile = false, pack_not_full = false,
      main_power = false, smartfuel = false, initial_fuel = false,
    } },
    state = { voltage = PACK_FULL / 100, batteryCellCount = 6, armed = false, armedSeen = true },
    audioState = {},
  }
  _G.__rfsuiteLastLowVoltageAt = nil
  local function sounded() return (tonumber(_G.__rfsuiteLastLowVoltageAt) or 0) > 0 end
  local opts = { log = function() end }
  local function step(armed, decivolts)
    cycle(widget, armed, decivolts)
    owner.state.armed = armed
    owner.state.voltage = decivolts / 100
    Audio.process(owner, opts)
  end
  if not flying then for _ = 1, 20 do step(false, PACK_FULL) end end
  for _ = 1, 40 do step(true, PACK_FULL) end
  -- A full pack is no reason for the alert: one that sounds here is not the one waited for.
  if sounded() then return false end
  for _ = 1, LOW_CYCLES do step(true, PACK_LOW) end
  local inFlight = sounded()
  for _ = 1, 20 do step(false, PACK_LOW) end
  return inFlight
end

-- answered: one request for the connection, and the alert as the positive control.
do
  local widget = newWorld(0)
  check(connect(widget), "answered: the connect finishes")
  check(configRead(), "answered: the configuration is in the session after the connect")
  local after = w.cycle
  for _ = 1, IDLE_CYCLES do cycle(widget, false) end
  check(#w.reads == 1, "answered: one battery configuration request for the whole connection",
    "requests: " .. #w.reads .. ", after the connect: " .. readsSince(after))
  check(lowPackFlight(widget), "answered: the low-voltage alert sounds in flight (control)")
  check(w.writes == 0, "answered: nothing is written", "writes: " .. w.writes)
end

-- re-asked: the connect read lost, the re-ask answered, the alert in the next flight.
do
  local widget = newWorld(3)
  check(connect(widget), "re-asked: the connect finishes")
  check(#w.reads == 3 and not configRead(),
    "re-asked: the connect read's three requests went unanswered and left no configuration",
    "requests: " .. #w.reads .. ", configuration read: " .. tostring(configRead()))
  local after, readAt = w.cycle, nil
  for i = 1, REASK_WITHIN_CYCLES do
    cycle(widget, false)
    if configRead() then readAt = i break end
  end
  check(readAt ~= nil, "re-asked: the configuration is asked again and read while disarmed",
    readAt and ("after " .. readAt .. " cycles, " .. readsSince(after) .. " request(s)")
      or ("not within " .. REASK_WITHIN_CYCLES .. " cycles, " .. readsSince(after) .. " request(s)"))
  local settled = w.cycle
  for _ = 1, 600 do cycle(widget, false) end
  check(readsSince(settled) == 0, "re-asked: no more requests once it is read",
    "requests: " .. readsSince(settled))
  check(lowPackFlight(widget), "re-asked: the low-voltage alert sounds in the next flight")
  check(w.writes == 0, "re-asked: nothing is written", "writes: " .. w.writes)
end

-- one name: stored as the connect read stores it, also over the empty table an opened page leaves under
-- both names; what a page reads afterwards is then what every reader gets.
for _, planted in ipairs({ false, true }) do
  local tag = planted and "one name, page opened before" or "one name"
  local widget = newWorld(3)
  check(connect(widget), tag .. ": the connect finishes")
  local session = _G.rfsuite.session
  if planted then
    session.battery_config = {}
    session.batteryConfig = session.battery_config
  end
  for _ = 1, REASK_WITHIN_CYCLES do
    if configRead() then break end
    cycle(widget, false)
  end
  check(configRead(), tag .. ": the configuration is read (control)")
  check(session.batteryConfig == nil and type(session.battery_config) == "table"
    and session.battery_config.batteryCellCount ~= nil, tag .. ": it is under the connect read's name alone")
end

-- never answered: a bounded, growing pace, one request at a time.
do
  local widget = newWorld(1000)
  check(connect(widget), "never answered: the connect finishes")
  local after = w.cycle
  for _ = 1, 3000 do cycle(widget, false) end
  local gaps, minGap, growing = {}, nil, true
  local prev = after
  for i = 1, #w.reads do
    if w.reads[i] > after then
      local gap = w.reads[i] - prev
      gaps[#gaps + 1] = gap
      if minGap == nil or gap < minGap then minGap = gap end
      if #gaps >= 2 and gap + 1 < gaps[#gaps - 1] then growing = false end
      prev = w.reads[i]
    end
  end
  local n = #gaps
  -- Five minutes: pauses of 5, 10, 20, 40 and then 60 s, each after a 5 s give-up.
  check(n >= 4 and n <= 8, "never answered: a bounded number of requests over five minutes",
    "requests: " .. n .. ", gaps (cycles): " .. table.concat(gaps, " "))
  check(minGap ~= nil and minGap >= 50, "never answered: requests no closer than the first pause",
    "smallest gap: " .. tostring(minGap))
  check(growing, "never answered: the pause does not shrink", table.concat(gaps, " "))
  check(w.writes == 0, "never answered: nothing is written", "writes: " .. w.writes)
end

-- armed: the craft armed before the first re-ask; nothing while armed, nothing after the disarm.
-- Three answers of the extra check of the armed state's sensor rows: the real one, none at all, old.
for _, rows in ipairs({ "rows", "no rows", "old rows" }) do
  local tag = rows == "rows" and "armed" or ("armed, " .. rows)
  local widget = newWorld(3)
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local reading = Msp.armedReading
  if rows == "no rows" then Msp.armedReading = function() return nil end end
  if rows == "old rows" then Msp.armedReading = function() return true, false end end
  check(connect(widget), tag .. ": the connect finishes")
  local armedFrom = w.cycle
  for _ = 1, 300 do cycle(widget, true) end
  check(readsSince(armedFrom) == 0, tag .. ": no request while armed", "requests: " .. readsSince(armedFrom))
  local disarmedFrom = w.cycle
  for _ = 1, 900 do cycle(widget, false) end
  Msp.armedReading = reading
  check(readsSince(disarmedFrom) == 0, tag .. ": none after the disarm either (first arm ends the re-ask)",
    "requests: " .. readsSince(disarmedFrom))
  check(w.writes == 0, tag .. ": nothing is written", "writes: " .. w.writes)
end

-- link down: the re-ask stops with the link, and the next link reads at its connect.
do
  local widget = newWorld(1000)
  check(connect(widget), "link down: the connect finishes")
  for _ = 1, 100 do cycle(widget, true) end
  for _ = 1, 100 do cycle(widget, false) end
  local before = #w.reads
  for _ = 1, 600 do cycle(widget, nil) end
  check(_G.rfsuite.session.isConnected == false, "link down: the link is held down",
    "isConnected = " .. tostring(_G.rfsuite.session.isConnected))
  check(#w.reads == before, "link down: no request while the link is down",
    "requests: " .. (#w.reads - before))
  w.drop = 3
  local from = w.cycle
  check(connect(widget), "link down: the next link connects")
  check(readsSince(from) == 3 and not configRead(), "link down: the next link's connect read is lost as well",
    "requests: " .. readsSince(from) .. ", configuration read: " .. tostring(configRead()))
  local readAt = nil
  for i = 1, REASK_WITHIN_CYCLES do
    cycle(widget, false)
    if configRead() then readAt = i break end
  end
  check(readAt ~= nil, "link down: the next link asks again and reads the configuration",
    readAt and ("after " .. readAt .. " cycles") or ("not within " .. REASK_WITHIN_CYCLES .. " cycles"))
end

-- Arms, loses the link while armed, and brings it back with the frames reading `back`.
local function keptFlight(widget, back)
  for _ = 1, 50 do cycle(widget, true) end
  for _ = 1, 60 do cycle(widget, nil) end
  w.forget()
  for _ = 1, 80 do cycle(widget, back) end
end

-- kept, ended: a new session after all, so the re-ask runs for it.
do
  local widget = newWorld(0)
  check(connect(widget), "kept, ended: the connect finishes")
  w.drop = 3
  local from = w.cycle
  keptFlight(widget, false)
  local done = connect(widget)
  check(done, "kept, ended: the connect after the gap finishes")
  -- The same flight controller: its old settings stand until the re-ask has read them.
  check(readsSince(from) == 3, "kept, ended: its connect read is lost",
    "requests: " .. readsSince(from) .. ", configuration read: " .. tostring(configRead()))
  local readAt, stood = nil, _G.rfsuite.session.battery_config
  for i = 1, REASK_WITHIN_CYCLES do
    cycle(widget, false)
    if configRead() and _G.rfsuite.session.battery_config ~= stood then readAt = i break end
  end
  check(readAt ~= nil and readsSince(from) == 4, "kept, ended: the configuration is asked again and read",
    readAt and ("after " .. readAt .. " cycles") or ("not within " .. REASK_WITHIN_CYCLES .. " cycles"))
end

-- kept, goes on: the same flight, so nothing is asked again after its disarm.
do
  local widget = newWorld(0)
  check(connect(widget), "kept, goes on: the connect finishes")
  w.drop = 1000
  keptFlight(widget, true)
  for _ = 1, 50 do cycle(widget, true) end
  local from = w.cycle
  local done = connect(widget)
  check(done, "kept, goes on: the connect after the disarm finishes")
  local after = w.cycle
  for _ = 1, 900 do cycle(widget, false) end
  check(readsSince(after) == 0, "kept, goes on: no request after the connect that follows the disarm",
    "requests after the connect: " .. readsSince(after) .. " (connect read: " .. (readsSince(from) - readsSince(after)) .. ")")
end

-- interrupted: queue:add raises once for the re-ask's request, after or before taking it.
for _, when in ipairs({ "after", "before" }) do
  local widget, Msp = newWorld(3)
  check(connect(widget), "interrupted " .. when .. ": the connect finishes")
  -- After: the interrupted request is lost too, so it stays out for its whole timeout.
  if when == "after" then w.drop = 1 end
  local queue = Msp.getState().queue
  local add = queue.add
  local raised = false
  -- The cycles the queue was handed a battery configuration request in: a second copy queued
  -- behind the first only reaches the wire after the first's timeout, so the frames alone could
  -- not show it.
  local queued = {}
  queue.add = function(self, msg)
    if type(msg) == "table" and msg.command == CMD_READ then queued[#queued + 1] = w.cycle end
    if not raised and type(msg) == "table" and msg.command == CMD_READ then
      raised = true
      if when == "after" then add(self, msg) end
      error("CPU limit (simulated)")
    end
    return add(self, msg)
  end
  -- Before: the request never reached the queue; it is given up on after the re-ask's 60 s limit.
  local after = w.cycle
  local readAt = nil
  for i = 1, 1000 do
    cycle(widget, false)
    if configRead() and readAt == nil then readAt = i end
  end
  queue.add = add
  check(raised, "interrupted " .. when .. ": the queueing call raised")
  check(readAt ~= nil, "interrupted " .. when .. ": the configuration is still read",
    readAt and ("after " .. readAt .. " cycles") or "not within 1000 cycles")
  -- Before: the first call queued nothing, so the first copy is the second call's.
  local first = queued[when == "after" and 1 or 2]
  local within = 0
  for i = 1, #queued do
    if first and queued[i] > first and queued[i] <= first + 50 then within = within + 1 end
  end
  check(first ~= nil and within == 0, "interrupted " .. when .. ": no second copy queued while the first is out",
    "handed to the queue at cycles: " .. table.concat(queued, " "))
  check(readsSince(after) == (when == "after" and 2 or 1),
    "interrupted " .. when .. ": " .. (when == "after" and "the lost request, then the one answered" or "one request"),
    "requests: " .. readsSince(after))
end

-- Counts the battery configuration requests on `queue` right now: one more when one is handed to
-- it, one less when its reply or give-up (a cancel included) comes back. `onAdd(msg)`, if given,
-- runs first and may raise. Returns the tracker and a function that puts the queue back.
local function trackCopies(queue, onAdd)
  local t = { queued = {}, live = 0, peak = 0 }
  local add = queue.add
  queue.add = function(self, msg)
    if type(msg) == "table" and msg.command == CMD_READ then
      t.queued[#t.queued + 1] = w.cycle
      local reply, err = msg.processReply, msg.errorHandler
      local done = false
      local function settle() if not done then done = true t.live = t.live - 1 end end
      msg.processReply = function(...) local r = reply(...) settle() return r end
      msg.errorHandler = function(...) local r = err(...) settle() return r end
      t.live = t.live + 1
      if t.live > t.peak then t.peak = t.live end
      if onAdd then return onAdd(self, msg, add) end
    end
    return add(self, msg)
  end
  return t, function() queue.add = add end
end

-- Cycles until the configuration is read, or nil within `limit`.
local function readWithin(widget, limit)
  for i = 1, limit do
    cycle(widget, false)
    if configRead() then return i end
  end
  return nil
end

-- not confirmed: no armed state after the gap, so the kept flight ends after its wait. Run twice:
-- the second time the first armed-state check after the settlement raises.
for _, interrupt in ipairs({ false, true }) do
  local tag = interrupt and "not confirmed, check raises" or "not confirmed"
  local widget = newWorld(0)
  local Log = _G.rfsuite.require("lib/log.lua")
  local emit, outcome = Log.emit, nil
  Log.emit = function(tag, msg, ...)
    if string.find(tostring(msg), "link back after a loss in flight", 1, true) then outcome = tostring(msg) end
    return emit(tag, msg, ...)
  end
  check(connect(widget), tag .. ": the connect finishes")
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local reading, raisedAt = Msp.armedReading, nil
  if interrupt then
    Msp.armedReading = function(...)
      if raisedAt == nil and outcome ~= nil then raisedAt = w.cycle error("CPU limit (simulated)") end
      return reading(...)
    end
  end
  w.drop = 3
  for _ = 1, 50 do cycle(widget, true) end
  for _ = 1, 60 do cycle(widget, nil) end
  w.forget()
  -- Back without any armed state for longer than the settlement waits, then disarmed frames.
  w.noArm = true
  local from = w.cycle
  for _ = 1, 80 do cycle(widget, false) end
  w.noArm = nil
  local done = connect(widget)
  check(done, tag .. ": the connect after the gap finishes")
  check(readsSince(from) == 3, tag .. ": its connect read is lost",
    "requests: " .. readsSince(from) .. ", configuration read: " .. tostring(configRead()))
  local stood, at = _G.rfsuite.session.battery_config, nil
  for i = 1, REASK_WITHIN_CYCLES do
    cycle(widget, false)
    if configRead() and _G.rfsuite.session.battery_config ~= stood then at = i break end
  end
  Log.emit = emit
  Msp.armedReading = reading
  check(outcome ~= nil and string.find(outcome, "not confirmed", 1, true) ~= nil,
    tag .. ": the kept flight was ended for want of an armed reading", tostring(outcome))
  if interrupt then
    check(raisedAt ~= nil, tag .. ": an armed-state check after the settlement raised", tostring(raisedAt))
  end
  check(at ~= nil, tag .. ": the configuration is asked again and read",
    at and ("after " .. at .. " cycles") or ("not within " .. REASK_WITHIN_CYCLES .. " cycles"))
end

-- kept, no rows: no current armed reading ever, the flight goes on and lands.
do
  local widget = newWorld(0)
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local reading = Msp.armedReading
  check(connect(widget), "kept, no rows: the connect finishes")
  Msp.armedReading = function() return nil end
  for _ = 1, 50 do cycle(widget, true) end
  for _ = 1, 60 do cycle(widget, nil) end
  w.forget()
  -- Back, still flying: five seconds and more with frames that carry no armed state, then armed
  -- frames for half a minute, then the landing.
  w.noArm = true
  for _ = 1, 70 do cycle(widget, true) end
  w.noArm = nil
  for _ = 1, 300 do cycle(widget, true) end
  w.drop = 1000
  local from = w.cycle
  local done = connect(widget)
  local after = w.cycle
  for _ = 1, 900 do cycle(widget, false) end
  Msp.armedReading = reading
  check(done, "kept, no rows: the connect after the landing finishes")
  check(readsSince(after) == 0, "kept, no rows: nothing is asked again after the landing",
    "requests after the connect: " .. readsSince(after) .. " (connect read: " .. (readsSince(from) - readsSince(after)) .. ")")
end

-- The re-ask's own configuration in the session of a connection whose connect read was lost.
local function reasked(tag, drop)
  local widget, Msp = newWorld(drop or 3)
  check(connect(widget), tag .. ": the connect finishes")
  check(readWithin(widget, REASK_WITHIN_CYCLES) ~= nil, tag .. ": the re-ask reads the configuration (control)")
  for _ = 1, 10 do cycle(widget, false) end
  check(widget.state.battery_config ~= nil, tag .. ": the dashboard has it (control)")
  return widget, Msp
end

-- Whether the session or the dashboard holds the first flight controller's configuration: the next one's
-- gives 5000 mAh for the first profile (the replies built below).
local function holdsOld(widget)
  local session = _G.rfsuite.session
  for _, config in ipairs({ session.batteryConfig or false, session.battery_config or false, widget.state.battery_config or false }) do
    if type(config) == "table" and config.batteryCellCount ~= nil and config.batteryCapacity_0 ~= 5000 then return true end
  end
  return false
end

-- next board: nothing of the last flight controller's configuration reaches the next one.
--   disarmed, armed  how the craft was when the link went;
--   stopped          the call that publishes the disconnect is stopped (the runtime catches that and
--                    the next pass goes on), in its first lines or behind the runner resets;
--   armed on return  the next one reads armed before it is disarmed, so it passes for the same flight.
for _, how in ipairs({ "disarmed", "disarmed, stopped", "armed", "armed, stopped", "armed on return" }) do
  local tag = "next board, " .. how
  local widget = reasked(tag)
  local wasArmed = string.sub(how, 1, 5) == "armed"
  if wasArmed then for _ = 1, 50 do cycle(widget, true) end end
  local session = _G.rfsuite.session
  local stops, wanted = 0, string.find(how, "stopped", 1, true) and 1 or 0
  if wanted == 1 then
    -- publishConnected(false) writes rfConnected right after isConnected: the write raises once.
    rawset(session, "rfConnected", nil)
    setmetatable(session, { __newindex = function(t, k, v)
      if k == "rfConnected" and v == false and stops == 0 then
        stops = 1
        error("CPU limit (simulated)")
      end
      rawset(t, k, v)
    end })
  end
  for _ = 1, 60 do cycle(widget, nil) end
  setmetatable(session, nil)
  check(stops == wanted, tag .. ": the disconnect was stopped as asked (control)", "stops: " .. stops)
  if not wasArmed then
    check(not configRead() and widget.state.battery_config == nil, tag .. ": no configuration is left once the link is down")
  end
  -- The next one: other capacities, and the two connect reads in front of its battery read are lost.
  w.forget()
  w.block[14], w.block[70] = true, true
  local reply = { table.unpack(FC.replies[CMD_READ]) }
  reply[16], reply[17] = 0x88, 0x13
  local previous = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    if cmd == CMD_READ then return reply end
    if previous then return previous(cmd, data) end
  end
  if how == "armed on return" then for _ = 1, 80 do cycle(widget, true) end end
  -- A lost flight is settled first, and the radio reads the armed state: two seconds at most.
  local settle = how == "disarmed" and 1 or 20
  for _ = 1, settle do cycle(widget, false) end
  local before, held, passes = #w.reads, 0, 0
  for _ = 1, 900 do
    cycle(widget, false)
    if #w.reads > before then break end
    passes = passes + 1
    if holdsOld(widget) then held = held + 1 end
  end
  if wanted == 0 then
    check(passes > 200, tag .. ": the battery read waits behind the two lost ones (control)", "cycles: " .. passes)
  end
  check(held == 0, tag .. ": the old configuration is not there", "held on " .. held .. " of " .. passes .. " cycles")
  readWithin(widget, 100)
  FC.dynamicReply = previous
  local config = session.batteryConfig or session.battery_config
  check(type(config) == "table" and config.batteryCapacity_0 == 5000, tag .. ": the configuration read then is its own",
    "capacity: " .. tostring(type(config) == "table" and config.batteryCapacity_0))
  check(w.writes == 0, tag .. ": nothing is written", "writes: " .. w.writes)
end

-- next pack: 6 cells configured on the first, 5 cells detected on the second.
do
  local widget = reasked("next pack")
  for _ = 1, 60 do cycle(widget, nil) end
  w.forget()
  Stubs.sensors["Cel#"] = nil
  local reply = { table.unpack(FC.replies[CMD_READ]) }
  reply[3] = 0
  for i = 28, 33 do reply[i] = 0 end
  local previous = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    if cmd == CMD_READ then return reply end
    -- MSP_BATTERY_STATE: the count this flight controller detected, at 20.90 V.
    if cmd == 130 then return { 0, 5, 136, 19, 0, 0, 2090 & 0xFF, 2090 >> 8, 0, 0, 100, 0 } end
    if previous then return previous(cmd, data) end
  end
  -- The connect tasks hold back every telemetry value but the armed state, so the voltage is put on the
  -- sensor here, as a radio with the sensor of its own has it. The two reads in front of the battery read
  -- are lost, so the voltage is there well before the configuration.
  w.block[14], w.block[70] = true, true
  local early = 0
  for _ = 1, 600 do
    Stubs.sensors["Vbat"] = 20.9
    w.current("Vbat")
    cycle(widget, false, 2090)
    if not configRead() and widget.state.voltage == 20.9 and widget.state.batteryCellSource == "voltage"
      and widget.state.batteryCellCount == 5 then early = early + 1 end
  end
  FC.dynamicReply = previous
  local config = _G.rfsuite.session.batteryConfig or _G.rfsuite.session.battery_config
  check(early > 0, "next pack: the count is taken from the voltage before the configuration is there (control)", "cycles: " .. early)
  check(type(config) == "table" and config.batteryCellCount == 0, "next pack: its flight controller detects the count (control)")
  check(widget.state.batteryCellCount == 5, "next pack: 20.9 V is taken for 5 cells",
    "cells: " .. tostring(widget.state.batteryCellCount) .. ", from the " .. tostring(widget.state.batteryCellSource))
end

-- kept, held: the same flight keeps its configuration, confirmed as armed or not.
for _, rows in ipairs({ "rows", "no rows" }) do
  local tag = "kept, held, " .. rows
  local widget, Msp = reasked(tag)
  local reading = Msp.armedReading
  if rows == "no rows" then Msp.armedReading = function() return nil end end
  local missing, cycles = 0, 0
  local function fly(n, armed)
    for _ = 1, n do
      cycle(widget, armed)
      cycles = cycles + 1
      if not configRead() then missing = missing + 1 end
    end
  end
  fly(50, true)
  fly(60, nil)
  w.forget()
  fly(150, true)
  check(missing == 0, tag .. ": the configuration is there on every cycle", "missing on " .. missing .. " of " .. cycles)
  check(widget.state.battery_config ~= nil, tag .. ": the dashboard has it")
  check(lowPackFlight(widget, true), tag .. ": the low-voltage alert sounds in the flight that goes on")
  Msp.armedReading = reading
end

-- kept, late: no armed state at all, neither a frame nor the radio's last value, until just before the
-- flight would be given up. `script`: the radio's background script decodes the frames, so the sensor is
-- there between two passes and the suite's own lookup finds it some passes later; the connect tasks run
-- until then and read the configuration anew, so it is compared with a connect whose read was answered.
for _, case in ipairs({ { 51 }, { 53 }, { 55 }, { 53, true }, { 55, true } }) do
  local silent, script = case[1], case[2]
  local tag = "kept, late, " .. silent / 10 .. " s" .. (script and ", script" or "")
  local function fly(widget, Msp)
    for _ = 1, 50 do cycle(widget, true) end
    for _ = 1, 60 do cycle(widget, nil) end
    w.forget()
    local missing, let, lag = 0, 0, 0
    w.noArm = true
    for _ = 1, silent do
      Stubs.sensors["ARM"], Stubs.sensors["STAT"] = nil, nil
      cycle(widget, true)
      if Msp.getState().lastArmed ~= true then let = let + 1 end
      if not configRead() then missing = missing + 1 end
    end
    if not script then w.noArm = nil end
    for i = 1, 100 do
      if script then
        Stubs.sensors["ARM"] = 1
        w.current("ARM")
      end
      cycle(widget, true)
      if Msp.getState().lastArmed ~= true then lag = i end
      if not configRead() then missing = missing + 1 end
    end
    w.noArm = nil
    return missing, let, lag
  end
  local allowed = 0
  if script then
    local widget, Msp = newWorld(0)
    check(connect(widget), tag .. ": the connect whose read is answered finishes")
    for _ = 1, 110 do cycle(widget, false) end
    allowed = fly(widget, Msp)
  end
  local widget, Msp = reasked(tag)
  local missing, let, lag = fly(widget, Msp)
  check(let > 0, tag .. ": the armed state was let go before (control)", "cycles: " .. let)
  if script then check(lag > 1, tag .. ": the MSP runtime sees the arm later (control)", "cycles: " .. lag) end
  -- One the re-ask brought in belongs to its link and goes with it (dropReaskedConfig): one pass without.
  check(missing <= math.max(allowed, script and 1 or 0), tag .. ": the configuration is there as after a connect whose read was answered",
    "missing on " .. missing .. " cycles, there on " .. allowed)
  check(lowPackFlight(widget, true), tag .. ": the low-voltage alert sounds in the flight that goes on")
end

-- pause: the tool was opened and closed, nothing else. No disconnect was seen, so the configuration
-- stays as one the connect read does: the same table from the first pass on, and nothing is asked.
do
  local widget = reasked("pause")
  local session = _G.rfsuite.session
  local kept = session.battery_config
  check(type(kept) == "table", "pause: the configuration is there before it (control)")
  for _ = 1, 100 do Stubs.tick() end
  local asked, other = #w.reads, 0
  for _ = 1, 300 do
    cycle(widget, false)
    if session.battery_config ~= kept or session.batteryConfig ~= nil then other = other + 1 end
  end
  check(other == 0, "pause: the same configuration is there on every pass", "not on " .. other .. " of 300")
  check(#w.reads == asked, "pause: it is not asked for again", "requests: " .. (#w.reads - asked))
  check(lowPackFlight(widget), "pause: the low-voltage alert sounds in the next flight")
end

-- pause in flight: nothing is dropped, and nothing is silenced.
do
  local widget = reasked("pause in flight")
  for _ = 1, 50 do cycle(widget, true) end
  for _ = 1, 100 do Stubs.tick() end
  local missing = 0
  for _ = 1, 100 do
    cycle(widget, true)
    if not configRead() or widget.state.battery_config == nil then missing = missing + 1 end
  end
  check(missing == 0, "pause in flight: the configuration is there on every cycle", "missing on " .. missing .. " of 100")
  check(lowPackFlight(widget, true), "pause in flight: the low-voltage alert sounds")
end

-- second flight: the configuration is back for it, whichever way.
for _, how in ipairs({ "read", "read lost", "disconnect stopped" }) do
  local tag = "second flight, " .. how
  local widget = reasked(tag)
  for _ = 1, 50 do cycle(widget, true) end
  local session, stops = _G.rfsuite.session, 0
  if how == "disconnect stopped" then
    rawset(session, "rfConnected", nil)
    setmetatable(session, { __newindex = function(t, k, v)
      if k == "rfConnected" and v == false and stops == 0 then
        stops = 1
        error("CPU limit (simulated)")
      end
      rawset(t, k, v)
    end })
  end
  for _ = 1, 60 do cycle(widget, nil) end
  setmetatable(session, nil)
  if how == "disconnect stopped" then check(stops == 1, tag .. ": the disconnect was stopped (control)") end
  w.forget()
  for _ = 1, 150 do cycle(widget, true) end
  local from = #w.reads
  if how == "read lost" then w.drop = 3 end
  for _ = 1, 600 do cycle(widget, false) end
  -- The connect read makes three requests; the fourth is the re-ask's.
  check(#w.reads - from >= (how == "read lost" and 4 or 1), tag .. ": the configuration is asked for after the landing",
    "requests: " .. (#w.reads - from))
  check(configRead(), tag .. ": and it is there before the next flight")
  check(lowPackFlight(widget), tag .. ": the low-voltage alert sounds in the next flight")
  check(w.writes == 0, tag .. ": nothing is written", "writes: " .. w.writes)
end

-- API fails: the battery API file never loads.
do
  local widget = newWorld(3)
  check(connect(widget), "API fails: the connect finishes")
  local utils = _G.rfsuite.utils
  local loader = utils.loadScriptUncached
  local tries = 0
  utils.loadScriptUncached = function(path, ...)
    if string.find(path, "api/battery_config.lua", 1, true) then tries = tries + 1 return nil end
    return loader(path, ...)
  end
  for _ = 1, 600 do cycle(widget, false) end
  utils.loadScriptUncached = loader
  check(tries >= 2 and tries <= 5, "API fails: tried a few times in a minute, not on every pass", "tries: " .. tries)
  check(readWithin(widget, 700) ~= nil, "API fails: the configuration is read once the file loads")
end

-- load fails: the module's first load raises.
do
  local widget = newWorld(3)
  local utils = _G.rfsuite.utils
  local loader = utils.loadScriptUncached
  local failed = 0
  utils.loadScriptUncached = function(path, ...)
    if failed == 0 and string.find(path, "battery_config_reask", 1, true) then
      failed = 1
      return function() error("CPU limit (simulated)") end
    end
    return loader(path, ...)
  end
  check(connect(widget), "load fails: the connect finishes")
  local at = readWithin(widget, 400)
  utils.loadScriptUncached = loader
  check(failed == 1, "load fails: the first load failed")
  check(at ~= nil, "load fails: the module is loaded again and the configuration read",
    at and ("after " .. at .. " cycles") or "not within 400 cycles")
end

-- blocked queue: a 90 s blocker in front, the re-ask's add raises after insertion.
do
  local widget, Msp = newWorld(3)
  check(connect(widget), "blocked queue: the connect finishes")
  local queue = Msp.getState().queue
  -- A command no reply is cached for (a cached read is served without going on the wire).
  w.block[BLOCKER] = true
  queue:add({ command = BLOCKER, timeout = 15.0, maxRetries = 5, processReply = function() end,
    errorHandler = function() end })
  local add = queue.add
  -- Copies on the queue right now: one more when handed to it, one less when its reply or give-up
  -- (a cancel included) comes back.
  local raised, queued, live, peak = false, {}, 0, 0
  queue.add = function(self, msg)
    if type(msg) == "table" and msg.command == CMD_READ then
      queued[#queued + 1] = w.cycle
      local reply, err = msg.processReply, msg.errorHandler
      local done = false
      local function settle() if not done then done = true live = live - 1 end end
      msg.processReply = function(...) settle() return reply(...) end
      msg.errorHandler = function(...) settle() return err(...) end
      live = live + 1
      if live > peak then peak = live end
    end
    if not raised and type(msg) == "table" and msg.command == CMD_READ then
      raised = true
      add(self, msg)
      error("CPU limit (simulated)")
    end
    return add(self, msg)
  end
  local at = readWithin(widget, 1800)
  queue.add = add
  w.block[BLOCKER] = nil
  check(raised, "blocked queue: the queueing call raised")
  check(peak == 1, "blocked queue: never two copies on the queue at once",
    "peak " .. peak .. ", handed to the queue at cycles: " .. table.concat(queued, " "))
  check(#queued >= 2, "blocked queue: the first copy was given up on and asked again",
    "handed to the queue at cycles: " .. table.concat(queued, " "))
  check(at ~= nil, "blocked queue: the configuration is read once the queue moves",
    at and ("after " .. at .. " cycles") or "not within 1800 cycles")
end

-- lost callback: a queue clear whose "cleared" callback for the re-ask never runs.
do
  local widget, Msp = newWorld(4)
  check(connect(widget), "lost callback: the connect finishes")
  local queue = Msp.getState().queue
  local add = queue.add
  local wrapped = false
  queue.add = function(self, msg)
    if not wrapped and type(msg) == "table" and msg.command == CMD_READ then
      wrapped = true
      msg.errorHandler = function() error("CPU limit (simulated)") end
    end
    return add(self, msg)
  end
  local sent = nil
  for _ = 1, 100 do
    cycle(widget, false)
    if wrapped and sent == nil then sent = w.cycle end
    if sent and w.cycle >= sent + 10 then break end
  end
  queue.add = add
  queue:clear()
  check(wrapped, "lost callback: the re-ask's request was queued and its callback replaced")
  local at = readWithin(widget, 1200)
  check(at ~= nil, "lost callback: the configuration is still read",
    at and ("after " .. at .. " cycles") or "not within 1200 cycles")
end

-- cancel fails once: the 60 s give-up's cancel raises on its first call, behind a long blocker.
do
  local widget, Msp = newWorld(3)
  check(connect(widget), "cancel fails: the connect finishes")
  local queue = Msp.getState().queue
  w.block[BLOCKER] = true
  queue:add({ command = BLOCKER, timeout = 15.0, maxRetries = 5, processReply = function() end,
    errorHandler = function() end })
  local cancel, raised = queue.cancel, 0
  queue.cancel = function(self, ...)
    if raised == 0 then raised = 1 error("CPU limit (simulated)") end
    return cancel(self, ...)
  end
  local t, restore = trackCopies(queue)
  local at = readWithin(widget, 1800)
  restore()
  queue.cancel = cancel
  w.block[BLOCKER] = nil
  check(raised == 1, "cancel fails: the first cancel raised")
  check(t.peak == 1, "cancel fails: never two copies on the queue at once",
    "peak " .. t.peak .. ", handed to the queue at cycles: " .. table.concat(t.queued, " "))
  check(at ~= nil, "cancel fails: the configuration is read once the queue moves",
    at and ("after " .. at .. " cycles") or "not within 1800 cycles")
end

-- parse fails once: the reply's parse raises; the reply is not answered again.
do
  local widget, Msp = newWorld(3)
  local utils = _G.rfsuite.utils
  local loader = utils.loadScriptUncached
  local raised = 0
  utils.loadScriptUncached = function(path, ...)
    local chunk = loader(path, ...)
    if string.find(path, "api/battery_config.lua", 1, true) and type(chunk) == "function" then
      return function()
        local api = chunk()
        local parse = api.parse
        api.parse = function(...)
          if raised == 0 then raised = 1 error("CPU limit (simulated)") end
          return parse(...)
        end
        return api
      end
    end
    return chunk
  end
  check(connect(widget), "parse fails: the connect finishes")
  w.catch, w.caught = true, {}
  local t, restore = trackCopies(Msp.getState().queue)
  local at = readWithin(widget, 1200)
  restore()
  utils.loadScriptUncached = loader
  w.catch = nil
  check(raised == 1 and #w.caught == 1, "parse fails: the re-ask's parse raised once, out of the pass",
    "raised " .. raised .. ", passes stopped: " .. #w.caught)
  check(t.peak == 1, "parse fails: never two copies on the queue at once",
    "peak " .. t.peak .. ", handed to the queue at cycles: " .. table.concat(t.queued, " "))
  check(at ~= nil, "parse fails: the configuration is still read",
    at and ("after " .. at .. " cycles") or "not within 1200 cycles")
end

-- loader raises: the loader call itself raises (not the chunk); the next try waits its hold.
do
  local widget = newWorld(3)
  local utils = _G.rfsuite.utils
  local loader = utils.loadScriptUncached
  local calls = {}
  utils.loadScriptUncached = function(path, ...)
    if string.find(path, "battery_config_reask", 1, true) then
      calls[#calls + 1] = w.cycle
      if #calls == 1 then error("CPU limit (simulated)") end
    end
    return loader(path, ...)
  end
  check(connect(widget), "loader raises: the connect finishes")
  local at = readWithin(widget, 400)
  utils.loadScriptUncached = loader
  check(#calls >= 2 and calls[2] - calls[1] >= 90, "loader raises: the second load waits its hold",
    "loads at cycles: " .. table.concat(calls, " "))
  check(at ~= nil, "loader raises: the configuration is read",
    at and ("after " .. at .. " cycles") or "not within 400 cycles")
end

check(allWrites == 0, "no scenario writes a battery configuration", "writes: " .. allWrites)
if failures > 0 then
  print(failures .. " of " .. checks .. " expectations failed")
  os.exit(1)
end
print("battery configuration re-ask: all " .. checks .. " expectations hold")
