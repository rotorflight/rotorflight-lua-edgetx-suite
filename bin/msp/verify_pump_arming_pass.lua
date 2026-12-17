-- A custom telemetry arm decoded between tick() and pump() must stop queued MSP in that pass.
-- Run from the repository root: lua5.3 bin/msp/verify_pump_arming_pass.lua [--without-cure]
-- The dashboard, event runtime, MSP runtime, queue and CRSF transport are real; only EdgeTX and
-- the flight controller are scripted. --without-cure removes the pump's added check in memory.
local withoutCure = false
for _, option in ipairs(arg or {}) do
  if option == "--without-cure" then withoutCure = true else error("unknown option: " .. option) end
end

local Stubs = dofile("bin/accounting/stubs/edgetx.lua")
local FC = dofile("bin/accounting/stubs/fc.lua")
local runtimePath = "src/rfsuite/tasks/msp/runtime.lua"
local file = assert(io.open(runtimePath, "rb"))
local source = file:read("*a")
file:close()
local idleLine = '  if type(state.queue.isProcessed) == "function" and state.queue:isProcessed() then return true end'
local first = assert(source:find(idleLine, 1, true)) + #idleLine
local last = assert(source:find("  state.queue:processQueue(nowSeconds())", first, true))
local original = source:sub(1, first) .. "\n\n" .. source:sub(last)
local stoppedProbe = [[    -- A stopped probe must not turn a current arm into a missing source and allow a send.
    if not ok and type(value) == "string" and string.find(value, "CPU limit", 1, true) then
      error(value, 0)
    end
]]
-- Strip the probe safeguard too, so the control restores the original executable code.
original = original:gsub("\r\n", "\n")
local probeFirst, probeLast = original:find(stoppedProbe, 1, true)
if probeFirst then original = original:sub(1, probeFirst - 1) .. original:sub(probeLast + 1) end

local apiDir, apiFiles = "src/rfsuite/tasks/msp/api", {}
local list = package.config:sub(1, 1) == "\\" and 'dir /b "src\\rfsuite\\tasks\\msp\\api\\*.lua"'
  or 'ls -1 "src/rfsuite/tasks/msp/api"'
local pipe = assert(io.popen(list))
for name in pipe:lines() do if name:sub(-4) == ".lua" then apiFiles[#apiFiles + 1] = name end end
assert(pipe:close())
table.sort(apiFiles)
assert(#apiFiles > 0, "no API fixtures found")

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local w
local function frame(armed, kind)
  w.frameId = (w.frameId + 1) & 255
  local bytes = { 0xEA, 0xC8, w.frameId }
  local values = kind == "STAT" and { 0x12, 0x30, 0, 0, 0, armed and 1 or 0 }
    or { 0x12, 0x02, armed and 1 or 0 }
  for _, b in ipairs(values) do bytes[#bytes + 1] = b end
  Stubs.pushFrame(0x88, bytes)
end

local function pass(armed)
  Stubs.tick()
  frame(armed)
  w.widget.background(w.widget)
end

local function newWorld(baseline)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(apiDir, apiFiles)
  w = { frameId = 0, sent = {}, wire = {}, outgoing = {}, written = {}, probes = 0 }
  local loader = _G.loadScript
  _G.loadScript = function(path, mode)
    if path:find("/tasks/msp/runtime.lua", 1, true) then
      return assert(load(baseline and original or source, "@" .. runtimePath, "t"))
    end
    return loader(path, mode)
  end
  local publish = _G.setTelemetryValue
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then
      Stubs.sensors[name], w.written[name] = value, true
    end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  _G.getSourceValue = function(name)
    w.probes = w.probes + 1
    return Stubs.sensors[name], w.written[name] == true
  end
  _G.getRSSI = function() return 90, 45, 42 end
  Stubs.sensors.RQly, Stubs.sensors["1RSS"] = 100, -60
  FC.dynamicReply = function(cmd, bytes)
    local data = {}
    for _, b in ipairs(bytes) do data[#data + 1] = tostring(b) end
    w.sent[#w.sent + 1] = tostring(cmd) .. ":" .. table.concat(data, ",")
    return FC.replies[cmd]
  end
  local push = Stubs.onPush
  Stubs.onPush = function(cmd, bytes)
    if cmd == 0x7A or cmd == 0x7C then
      w.wire[#w.wire + 1] = tostring(cmd) .. ":" .. table.concat(bytes, ",")
      if (bytes[3] & 0x10) ~= 0 then
        local compact = ((bytes[3] >> 5) & 3) == 3
        local command = compact and (bytes[4] | (bytes[5] << 8)) or (bytes[5] | (bytes[6] << 8))
        w.outgoing[#w.outgoing + 1] = tostring(command)
      end
    end
    return push(cmd, bytes)
  end
  w.widget = dofile("src/rfsuite/widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local started = false
  for _ = 1, 1500 do
    pass(false)
    local events = _G.rfsuite.tasks and _G.rfsuite.tasks.events
    local runner = events and events.onconnect
    if runner then
      _G.rfsuite.session.event_context = "widget"
      local active = runner.active()
      _G.rfsuite.session.event_context = nil
      if active then started = true end
      if started and not active then break end
    end
  end
  w.msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  w.events = _G.rfsuite.require("tasks/events/runtime.lua")
  w.pipeline = _G.rfsuite.require("tasks/msp/save_pipeline.lua")
  for _ = 1, 30 do pass(false) end
  assert(started and _G.rfsuite.session.mcu_id, "connect did not finish")
  assert(w.msp.getState().queue:isProcessed(), "startup queue not idle")
  w.sent, w.wire, w.outgoing = {}, {}, {}
  return w
end

local function request(kind, handler)
  if kind == "save" then
    assert(w.pipeline.start({ pageId = "arming-test", reboot = false,
      steps = { { command = 43, payload = { 7, 8, 9 } } }, onDone = handler }))
  else
    assert(w.msp.enqueue({ command = kind == "EEPROM" and 250 or 43,
      payload = kind == "EEPROM" and {} or { 7, 8, 9 }, write = true,
      errorHandler = handler }))
  end
end

-- A read already in flight completes in tick(), leaving the queued write for pump().
-- The arm frame waits behind that reply and is decoded by the real event runtime afterwards.
local function armBetween(kind, armSource)
  newWorld(withoutCure)
  local queue = w.msp.getState().queue
  _G.rfsuite.require("tasks/msp/cache.lua").clear()
  assert(w.msp.enqueue({ command = 160 }))
  w.msp.pump()
  assert(queue.currentMessage, "the preceding read was not sent")
  w.calls, w.reason = 0, nil
  request(kind, function(result, reason) w.calls, w.reason, w.result = w.calls + 1, reason, result end)
  Stubs.tick()
  frame(true, armSource)
  w.msp.tick()
  assert(w.msp.getState().lastArmed ~= true, "tick already saw arming")
  assert(not queue.currentMessage, "tick did not finish the preceding read")
  _G.rfsuite.session.event_context = "widget"
  w.events.wakeup()
  _G.rfsuite.session.event_context = nil
  local armed, current = w.msp.armedReading()
  assert(armed == true and current == true, "event runtime did not publish the arm frame")
  w.sent, w.wire, w.outgoing = {}, {}, {}
end

for _, kind in ipairs({ "plain", "EEPROM", "save" }) do
  for _, armSource in ipairs({ "ARM", "STAT" }) do
    armBetween(kind, armSource)
    w.msp.pump()
    print("arming pass " .. kind .. "/" .. armSource .. " requests=[" .. table.concat(w.outgoing, " ")
      .. "] frames=[" .. table.concat(w.wire, "|") .. "]")
    check(#w.wire == 0, kind .. "/" .. armSource .. " sends no MSP after publication")
    check(w.msp.getState().queue:isProcessed(), kind .. "/" .. armSource .. " queue cleared")
    if kind ~= "save" then
      check(w.calls == 1 and w.reason == "cleared", kind .. "/" .. armSource .. " handler told once", w.calls)
    else
      local p = w.pipeline.getProgress()
      check(p and p.terminal and p.result.saved == false and w.calls == 1 and w.result.saved == false,
        "save ends once without storing settings")
    end
    w.sent, w.wire, w.outgoing = {}, {}, {}
    for _ = 1, 5 do
      pass(true)
      w.msp.enqueue({ command = 43, payload = { 1 }, write = true })
      w.msp.pump()
    end
    check(#w.wire == 0, kind .. "/" .. armSource .. " no new traffic in flight")
    check(w.calls == 1, kind .. "/" .. armSource .. " not told twice by tick")
  end
end

-- The same disarmed commands and full CRSF frames must be identical, including ordering.
local function disarmed(baseline)
  newWorld(baseline)
  request("plain")
  request("EEPROM")
  for _ = 1, 15 do pass(false) end
  request("save")
  for _ = 1, 30 do pass(false) end
  return table.concat(w.sent, " "), table.concat(w.wire, "|")
end
local expected, wire = disarmed(true)
local actual, actualWire = disarmed(withoutCure)
print("disarmed sent=[" .. actual .. "]")
check(expected == "43:7,8,9 250: 43:7,8,9 250:", "disarmed positive control", expected)
check(actual == expected and actualWire == wire, "disarmed bytes and order equal the unmodified pump")

-- Stale armed rows cannot stand for a new arm; the one-result radio API is also supported.
for _, reading in ipairs({ "old", "one-result", "absent" }) do
  newWorld(withoutCure)
  if reading == "old" then
    for _, name in ipairs({ "STAT", "5140", "ARM", "Arm", "ARMF", "ArmF" }) do
      Stubs.sensors[name], w.written[name] = 1, nil
    end
  elseif reading == "one-result" then
    _G.getSourceValue = function(name) return Stubs.sensors[name] end
  else
    _G.getSourceValue = nil
  end
  request("plain")
  w.msp.pump()
  check(table.concat(w.outgoing, " ") == "43", reading .. " reading preserves disarmed sends")
end

armBetween("plain", "ARM")
_G.getSourceValue = function(name) return Stubs.sensors[name] end
w.msp.pump()
check(#w.wire == 0, "one-result current armed reading stops the pump")

-- A handler can queue work and drive the queue while the arm clear is still running.
armBetween("plain", "ARM")
w.msp.getState().queue:clear()
request("plain", function()
  w.msp.enqueue({ command = 250, write = true })
  w.msp.getState().queue:processQueue(getTime() / 100)
end)
w.msp.pump()
check(#w.wire == 0, "a clear handler cannot send new work on the arming pass")

-- Stop once at each instruction in the pump and its runtime helpers, including inside the
-- sensor probe's pcall. The remainder of that call runs as on EdgeTX; then another pump and
-- tick must recover. Only the pre-pump snapshot is restored between independent trials.
armBetween("plain", "ARM")
local state, queue, getter = w.msp.getState(), w.msp.getState().queue, _G.getSourceValue
local function stopTrial(at)
  queue:clear()
  state.lastArmed, state.readingArmed = false, false
  request("plain")
  w.wire = {}
  local n, hit = 0, false
  debug.sethook(function()
    local info = debug.getinfo(2, "Sf")
    if info.func == getter or info.source == "@" .. runtimePath then
      n = n + 1
      if n == at then
        hit = true
        debug.sethook()
        error("CPU limit", 0)
      end
    end
  end, "", 1)
  local ok, err = pcall(w.msp.pump)
  debug.sethook()
  assert(ok or tostring(err):find("CPU limit", 1, true), tostring(err))
  local sent = #w.wire
  w.msp.pump()
  w.msp.tick()
  return hit, n, sent == 0 and #w.wire == 0 and queue:isProcessed()
end
local _, stopCount = stopTrial(math.huge)
local unsafe = 0
for at = 1, stopCount do
  local hit, _, safe = stopTrial(at)
  assert(hit, "instruction stop not reached: " .. at)
  if not safe then unsafe = unsafe + 1 end
end
print(string.format("one-shot CPU stops: %d instructions, %d unsafe recoveries", stopCount, unsafe))
check(unsafe == 0, "instruction-limit stops preserve the armed gate")

local function instructions(fn)
  local n = 0
  debug.sethook(function() n = n + 1 end, "", 1)
  fn()
  debug.sethook()
  return n
end
for _, queued in ipairs({ false, true }) do
  local counts, probes = {}, {}
  for i, baseline in ipairs({ true, withoutCure }) do
    newWorld(baseline)
    if queued then request("plain") end
    w.probes = 0
    counts[i] = instructions(w.msp.pump)
    probes[i] = w.probes
  end
  print(string.format("instructions %s baseline=%d current=%d added=%d source-probes=%d/%d",
    queued and "queued" or "idle", counts[1], counts[2], counts[2] - counts[1], probes[1], probes[2]))
  if not queued then check(probes[2] == 0 and counts[2] == counts[1], "idle pump adds no work") end
end

print(string.format("pump arming pass: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
