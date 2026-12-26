-- Whether a connect task whose request the flight controller never answered is counted as failed,
-- in the dashboard widget's Lua state. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_connect_task_failed.lua
--   lua5.3 bin/msp/verify_connect_task_failed.lua --verbose
--
-- The real dashboard runtime, MSP runtime, queue, CRSF transport and event runner run against the
-- scripted flight controller in bin/accounting/stubs/fc.lua, one stub clock step (0.1 s) per cycle.
-- The flight controller sends a telemetry frame every cycle (disarmed) and answers every MSP
-- request, except the commands a scenario drops: those it never answers, so the queue gives the
-- read up after its retries.
--
-- What is checked:
--   all answered   the control: the connect finishes with no task failed and the battery
--                  configuration in the session;
--   battery lost   BATTERY_CONFIG is never answered: the connect still finishes (the chain moves
--                  on), the battery task is counted as failed, the progress no longer reads as
--                  ready with no error, and the session holds no battery configuration;
--   governor lost  the same for GOVERNOR_CONFIG, a task that runs in both contexts through a
--                  wrapper module;
--   status lost    the same for MSP_STATUS, the other task behind a wrapper module;
--   name lost      the same for the craft name read (MSP_NAME), a task of the onconnect folder
--                  itself rather than a shared one;
--   refused        the flight controller answers BATTERY_CONFIG with an error reply on every attempt:
--                  the read every build offers was refused, so the task is counted as failed; the
--                  same error reply is a skip only where the firmware compiles the command with a
--                  feature (MSP_SET_RTC, MSP_ESC_SENSOR_CONFIG, the SmartFuel read);
--   every task     each of the eleven tasks that send a connect request, against a recording queue,
--                  its error handler called with max_retries, refused, withheld and cleared, its
--                  reply handler with its own canned reply (not failed) and, where a parser can
--                  reject the reply, with an empty one (failed);
--   cleared        the queue clears the battery read while it is in flight: the request is still
--                  owed, so it is asked again, answered, and nothing is counted as failed.
--
-- The connection state is the one lib/connection_status.lua gives the home menu's button and the
-- dashboard's rotary header: "ready" with nothing failed, "error" once a step was not completed.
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
    io.stderr:write("usage: lua5.3 bin/msp/verify_connect_task_failed.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"

-- The most cycles (0.1 s each) a connect may take to finish. A dropped read costs the queue its
-- retry ladder (5 s x 3 attempts) before the task moves on, so this leaves room for one of those.
local CONNECT_LIMIT_CYCLES = 1200

local MSP_NAME = 10
local MSP_BATTERY_CONFIG = 32
local MSP_STATUS = 101
local MSP_GOVERNOR_CONFIG = 142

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

-- A custom telemetry frame as crossfireTelemetryPop hands it to the script: the battery voltage
-- (0x1011) and the arming flags (0x1202) reading disarmed, so the link opens and the connect runs.
local frameId = 0
local function pushFrame()
  frameId = (frameId + 1) & 0xFF
  Stubs.pushFrame(0x88, { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, 0x00 })
end

-- Request frames per command that went unanswered on purpose, for the report.
local dropped = {}
-- The commands being held back from the flight controller in the current world.
local dropping = {}
-- Commands the flight controller answers with an error reply, and how often it did.
local refusing = {}
local refused = {}

local function newWorld(drop, refuse)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  frameId = 0
  dropped = {}
  dropping = drop or {}
  refusing = refuse or {}
  refused = {}

  -- The radio's sensor table: a published value is what getValue reads from then on.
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

  -- The command of the request being assembled, read off its first chunk (MSPv2 or the compact
  -- header, as bin/accounting/stubs/fc.lua reads it); a dropped command's chunks never reach the
  -- scripted flight controller, so nothing answers them.
  local fcPush = Stubs.onPush
  local current = nil
  Stubs.onPush = function(frameType, payload)
    if (frameType == 0x7A or frameType == 0x7C) then
      local status = payload[3]
      if status and (status & 0x10) ~= 0 then
        local version = (status >> 5) & 0x03
        if version == 3 then
          current = (payload[4] or 0) | ((payload[5] or 0) << 8)
        else
          current = (payload[5] or 0) | ((payload[6] or 0) << 8)
        end
      end
      if current and dropping[current] then
        dropped[current] = (dropped[current] or 0) + 1
        return true
      end
      -- A refused command is answered at once with an empty MSP error reply: the error bit (0x80)
      -- in the status byte of a first chunk, as the CRSF transport reads it (mspRxError).
      if current and refusing[current] and status and (status & 0x10) ~= 0 then
        refused[current] = (refused[current] or 0) + 1
        local version = (status >> 5) & 0x03
        local frame = { 0xEA, 0xC8, (version << 5) | 0x10 | 0x80 }
        if version == 3 then
          frame[4], frame[5], frame[6] = current & 0xFF, (current >> 8) & 0xFF, 0
        else
          frame[4], frame[5], frame[6], frame[7], frame[8] = 0, current & 0xFF, (current >> 8) & 0xFF, 0, 0
        end
        Stubs.pushFrame(0x7B, frame)
        return true
      end
    end
    return fcPush(frameType, payload)
  end

  local runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local Events = _G.rfsuite.require("tasks/events/runtime.lua")
  assert(type(Events) == "table", "events runtime did not load")
  return widget, Events
end

local function cycle(widget)
  Stubs.tick()
  pushFrame()
  widget.background(widget)
end

-- The onconnect runner's progress and the connection state drawn from it, asked in the widget's
-- context as tasks/events/runtime.lua asks it inside the widget call: outside one the session reads
-- as the tool, whose task list is longer. The state key is the one the home menu's button and the
-- dashboard's rotary header draw (lib/connection_status.lua read, then stateKey).
local function readInWidget(Events)
  local session = _G.rfsuite.session
  local saved = session.event_context
  session.event_context = "widget"
  local CS = _G.rfsuite.require("lib/connection_status.lua")
  local status, detail, _, done, total, failed = CS.read(session, true, true, Events)
  local key = CS.stateKey(status, detail, failed)
  session.event_context = saved
  return { done = done, total = total, failed = failed, key = key }
end

-- `during(cycleNo)` runs before every cycle, for a scenario that acts on the queue mid-connect.
local function connect(drop, during, refuse)
  local widget, Events = newWorld(drop, refuse)
  local p = nil
  for i = 1, CONNECT_LIMIT_CYCLES do
    if during then during(i) end
    cycle(widget)
    p = readInWidget(Events)
    if p.total > 0 and p.done >= p.total then
      if verbose then
        print(string.format("     finished at cycle %d: %d/%d done, %d failed, %s", i, p.done, p.total, p.failed, p.key))
      end
      return p, _G.rfsuite.session
    end
  end
  return p, _G.rfsuite.session
end

local function describe(p)
  if not p then return "no progress" end
  return string.format("%s/%s done, %s failed, state %s", tostring(p.done), tostring(p.total),
    tostring(p.failed), tostring(p.key))
end

-- The control: every request answered.
do
  local p, session = connect(nil)
  check(p and p.total > 0 and p.done >= p.total, "all answered: the connect finishes", describe(p))
  check(p and p.failed == 0, "all answered: no task is counted as failed", describe(p))
  check(type(session.batteryConfig or session.battery_config) == "table",
    "all answered: the battery configuration is in the session")
  check(session.governorMode ~= nil, "all answered: the governor mode is in the session",
    "governorMode = " .. tostring(session.governorMode))
  check(p and p.key == "ready", "all answered: the connection reads as ready", describe(p))
end

local function lostScenario(name, command, holeCheck)
  local p, session = connect({ [command] = true })
  check((dropped[command] or 0) > 0, name .. ": the request went out and was not answered",
    "request chunks dropped: " .. tostring(dropped[command] or 0))
  check(p and p.total > 0 and p.done >= p.total, name .. ": the connect still finishes", describe(p))
  check(p and p.failed == 1, name .. ": exactly one task is counted as failed", describe(p))
  check(p and p.key == "error", name .. ": the connection no longer reads as ready with no error", describe(p))
  holeCheck(session)
end

lostScenario("battery lost", MSP_BATTERY_CONFIG, function(session)
  check(session.batteryConfig == nil and session.battery_config == nil,
    "battery lost: the session holds no battery configuration")
end)

-- GOVERNOR_CONFIG and MSP_STATUS run through wrapper modules in the onconnect folder, which hand
-- the shared module's answers on.
lostScenario("governor lost", MSP_GOVERNOR_CONFIG, function(session)
  check(session.governor_config == nil, "governor lost: the session holds no governor configuration")
end)

lostScenario("status lost", MSP_STATUS, function() end)

lostScenario("name lost", MSP_NAME, function(session)
  check(session.modelName == nil, "name lost: the session holds no craft name",
    "modelName = " .. tostring(session.modelName))
end)

-- The flight controller answers BATTERY_CONFIG with an error reply on every attempt ("refused"). Every
-- build answers that read, so the task ends without its data and is counted as failed.
do
  local p, session = connect(nil, nil, { [MSP_BATTERY_CONFIG] = true })
  check((refused[MSP_BATTERY_CONFIG] or 0) > 0, "battery refused: the flight controller answered with an error reply",
    "error replies sent: " .. tostring(refused[MSP_BATTERY_CONFIG] or 0))
  check(p and p.total > 0 and p.done >= p.total, "battery refused: the connect finishes", describe(p))
  check(p and p.failed == 1, "battery refused: the task is counted as failed", describe(p))
  check(session.batteryConfig == nil and session.battery_config == nil,
    "battery refused: the session holds no battery configuration")
  check(p and p.key == "error", "battery refused: the connection no longer reads as ready", describe(p))
end

-- Every task that sends a connect request, one by one against a recording queue, its own error
-- handler called with each reason the queue gives. "cleared" leaves the request owed (not complete,
-- not failed); "refused" fails the task unless the firmware compiles its command only with a feature
-- (MSP_SET_RTC, MSP_ESC_SENSOR_CONFIG, the SmartFuel read): then a refusal is a build without it and
-- the task completes without failing; every other end fails the task.
-- The third field: the task's reply goes through a parser that can reject it (a reply too short to
-- hold the data); such a reply must fail the task, and the task's own canned reply must not. Every
-- flight controller the suite supports sends these replies at a fixed length at or above what the
-- parser needs (Rotorflight's msp.c writes them at a fixed length), so a rejected reply is a damaged
-- one. Status and name accept any reply.
local TASKS = {
  { "tasks/events/common/battery_config.lua", false, true },
  { "tasks/events/common/dataflash_summary.lua", false, true },
  { "tasks/events/common/flight_stats.lua", false, true },
  { "tasks/events/common/governor_config.lua", false, true },
  { "tasks/events/common/smartfuel_config.lua", true, true },
  { "tasks/events/common/status.lua", false, false },
  { "tasks/events/onconnect/tasks/esc_sensor_config.lua", true, true },
  { "tasks/events/onconnect/tasks/model_params_sync.lua", false, true },
  { "tasks/events/onconnect/tasks/name.lua", false, false },
  { "tasks/events/onconnect/tasks/rtc.lua", true, false },
  { "tasks/events/onconnect/tasks/telemetry.lua", false, true },
}
do
  connect(nil)
  local root = _G.rfsuite
  local queued = {}
  local realRequire = root.require
  local link = assert(realRequire("tasks/msp/runtime.lua").linkNow())
  local fakeRuntime = { linkNow = function() return link end, getState = function()
    return { link = link, lastConnected = true, values = {mcuId = root.session.mcu_id}, queue = { add = function(_, m)
      m.__for = link
      queued[#queued + 1] = m
    end } }
  end }
  -- This world installs no radio clock, so the RTC task would skip its write; a fixed one stands in.
  local realRtc = _G.getRtcTime
  _G.getRtcTime = function() return 1767268800 end
  root.require = function(path)
    if path == "tasks/msp/runtime.lua" then return fakeRuntime end
    return realRequire(path)
  end
  for _, spec in ipairs(TASKS) do
    local path, guarded, parses = spec[1], spec[2], spec[3]
    local name = string.match(path, "([^/]+)%.lua$")
    -- The reply: the task's own canned reply must complete it without a failure; where the reply
    -- goes through a parser, an empty one (too short for any of them) must fail it.
    local replies = { { "canned reply", nil, false } }
    if parses then replies[#replies + 1] = { "empty reply", {}, true } end
    for _, r in ipairs(replies) do
      local label, buf, fails = r[1], r[2], r[3]
      local chunk = loadScript(root.paths.core .. "/" .. path, "bt")
      local task = chunk and chunk()
      local before = #queued
      if type(task) == "table" then pcall(task.wakeup, { context = "widget" }) end
      local message = #queued > before and queued[#queued] or nil
      check(message ~= nil and type(message.processReply) == "function",
        name .. ": queues its request with a reply handler (" .. label .. ")")
      if message and type(message.processReply) == "function" then
        local reply = buf or message.simulatorResponse or {}
        local ok, err = pcall(message.processReply, message, reply)
        local gotFailed = nil
        if type(task.hasFailed) == "function" then gotFailed = task.hasFailed() end
        check(ok and task.isComplete() == true and gotFailed == fails,
          string.format("%s after the %s: complete=true failed=%s", name, label, tostring(fails)),
          string.format("handler ok=%s err=%s complete=%s failed=%s", tostring(ok), tostring(err),
            tostring(task.isComplete()), tostring(gotFailed)))
      end
    end
    for _, case in ipairs({ { "max_retries", true, true }, { "refused", true, not guarded },
                            { "withheld", true, true }, { "cleared", false, false } }) do
      local reason, completes, fails = case[1], case[2], case[3]
      local chunk = loadScript(root.paths.core .. "/" .. path, "bt")
      local task = chunk and chunk()
      local before = #queued
      local woke, wakeErr = false, "the module did not load"
      if type(task) == "table" then woke, wakeErr = pcall(task.wakeup, { context = "widget" }) end
      check(woke, name .. ": wakes without an error (" .. reason .. ")", tostring(wakeErr))
      local message = #queued > before and queued[#queued] or nil
      check(message ~= nil and type(message.errorHandler) == "function",
        name .. ": queues its request with an error handler (" .. reason .. ")")
      if message and type(message.errorHandler) == "function" then
        message.errorHandler(message, reason)
        local gotFailed = nil
        if type(task.hasFailed) == "function" then gotFailed = task.hasFailed() end
        check(task.isComplete() == completes and gotFailed == fails,
          string.format("%s after %s: complete=%s failed=%s", name, reason, tostring(completes), tostring(fails)),
          string.format("got complete=%s failed=%s", tostring(task.isComplete()), tostring(gotFailed)))
        if reason == "cleared" then
          -- Still owed: the next wakeup sends the request again.
          local again = #queued
          pcall(task.wakeup, { context = "widget" })
          check(#queued == again + 1, name .. ": a cleared request is sent again on the next wakeup",
            "requests queued by that wakeup: " .. tostring(#queued - again))
        end
      end
    end
  end
  -- The new telemetry write source must distinguish an unusable delivery
  -- from a valid short reply that only supplies the display fields.
  local telemetryTask = assert(loadScript(root.paths.core .. "/tasks/events/onconnect/tasks/telemetry.lua", "bt"))()
  telemetryTask.wakeup()
  local message = queued[#queued]
  local prior = root.session.telemetryConfigRecord
  message.__for = {id = "other-board"}
  message.processReply(message, message.simulatorResponse)
  check(telemetryTask.isComplete() and telemetryTask.hasFailed(), "telemetry: refused delivery fails the connect task")
  check(prior and root.session.telemetryConfigRecord == prior, "telemetry: refused delivery preserves the current accepted record")

  telemetryTask.reset()
  telemetryTask.wakeup()
  message = queued[#queued]
  local partial = {}
  for i = 1, 12 do partial[i] = message.simulatorResponse[i] end
  message.processReply(message, partial)
  check(telemetryTask.isComplete() and not telemetryTask.hasFailed(), "telemetry: valid partial display does not fail the task")
  check(root.session.crsfTelemetryConfig and root.session.crsfTelemetryConfig.linkRate == partial[9] + partial[10] * 256
    and root.session.telemetryConfigRecord == nil, "telemetry: valid partial display cannot become a write source")
  root.require = realRequire
  _G.getRtcTime = realRtc
end

-- The queue clears the battery read while it is in flight ("cleared"): nothing was answered, but
-- the request is still owed, so the task asks again and is not counted as failed. The first copy
-- is held back from the flight controller so the clear meets it in flight; the next is answered.
do
  local cleared = false
  local p, session = connect({ [MSP_BATTERY_CONFIG] = true }, function()
    if not cleared and (dropped[MSP_BATTERY_CONFIG] or 0) > 0 then
      cleared = true
      local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
      Msp.getState().queue:clear()
      dropping[MSP_BATTERY_CONFIG] = nil
    end
  end)
  check(cleared, "cleared: the battery read was cleared in flight")
  check(p and p.total > 0 and p.done >= p.total, "cleared: the connect finishes", describe(p))
  check(p and p.failed == 0, "cleared: no task is counted as failed", describe(p))
  check(type(session.batteryConfig or session.battery_config) == "table",
    "cleared: the battery configuration is read on the next request")
  check(p and p.key == "ready", "cleared: the connection reads as ready", describe(p))
end

Stubs.releaseCard()
if failures > 0 then
  print(failures .. " of " .. checks .. " expectations failed")
  os.exit(1)
end
print("connect task failed: all " .. checks .. " expectations hold")
