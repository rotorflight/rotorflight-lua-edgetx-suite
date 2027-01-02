-- A custom telemetry arm decoded between tick() and pump() must stop queued MSP in that pass.
-- Run from the repository root: lua5.3 bin/msp/verify_pump_arming_pass.lua [--without-cure]
-- The dashboard, event runtime, MSP runtime, queue and CRSF transport are real; only EdgeTX and
-- the flight controller are scripted. --without-cure restores the earlier startup, pump and landing behavior.
local withoutCure = false
for _, option in ipairs(arg or {}) do
  if option == "--without-cure" then withoutCure = true else error("unknown option: " .. option) end
end

local Stubs = dofile("bin/accounting/stubs/edgetx.lua")
local FC = dofile("bin/accounting/stubs/fc.lua")
local runtimePath = "src/rfsuite/tasks/msp/runtime.lua"
local file = assert(io.open(runtimePath, "rb"))
local source = string.gsub(file:read("*a"), "\r\n", "\n")
file:close()
local idleLine = '  if type(state.queue.isProcessed) == "function" and state.queue:isProcessed() then return true end'
local first = assert(string.find(source, idleLine, 1, true)) + #idleLine
local last = assert(string.find(source, "  state.queue:processQueue(nowSeconds())", first, true))
local original = string.sub(source, 1, first) .. "\n\n" .. string.sub(source, last)
local unmarkedRuntime, removed = string.gsub(original, "  state%.link%.armedInPass = nil\n", "")
assert(removed == 1, "missing tick mark reset")
local startupRuntime = source

if withoutCure then
  local function undo(cured, previous)
    local from, to = string.find(source, cured, 1, true)
    assert(from, "missing code for the negative control")
    source = string.sub(source, 1, from - 1) .. previous .. string.sub(source, to + 1)
  end
  undo([[
    -- Keep the radio-source retry until the regular reader confirms the arm.
    if armedUncertainSinceTicks == nil then state.readingArmed = false end
]], [[
    -- The regular reader has caught up, so its next disarm need not retry the radio sources.
    state.readingArmed = false
]])
  startupRuntime = source
  undo([[
  elseif armed then
    -- The regular reader has caught up, so its next disarm need not retry the radio sources.
    state.readingArmed = false
    if not state.armedKnown then
      state.armedKnown = true
      log("armed state known (armed)", "debug")
    end
]], [[
  elseif armed and not state.armedKnown then
    state.armedKnown = true
    log("armed state known (armed)", "debug")
]])
  undo([[
  local armed = state.link.armedInPass
  if armed and (afterEvents or armed == true) then
]], [[
  local armed = afterEvents and state.link.armedInPass
  if armed then
]])
end

local apiDir, apiFiles = "src/rfsuite/tasks/msp/api", {}
local list = string.sub(package.config, 1, 1) == "\\" and 'dir /b "src\\rfsuite\\tasks\\msp\\api\\*.lua"'
  or 'ls -1 "src/rfsuite/tasks/msp/api"'
local pipe = assert(io.popen(list))
for name in pipe:lines() do if string.sub(name, -4) == ".lua" then apiFiles[#apiFiles + 1] = name end end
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

local function pass(armed, source)
  Stubs.tick()
  frame(armed, source or w.startupSource)
  w.widget.background(w.widget)
end

local function newWorld(baseline, startupSource, skipConnect)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(apiDir, apiFiles)
  w = { frameId = 0, sent = {}, wire = {}, outgoing = {}, written = {}, probes = 0,
    startupSource = startupSource }
  local loader = _G.loadScript
  local runtimeSource = source
  if baseline == "unmarked" then
    runtimeSource = unmarkedRuntime
  elseif baseline then
    runtimeSource = original
  elseif skipConnect then
    runtimeSource = startupRuntime
  end
  _G.loadScript = function(path, mode)
    if string.find(path, "/tasks/msp/runtime.lua", 1, true) then
      return assert(load(runtimeSource, "@" .. runtimePath, "t"))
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
  if skipConnect then
    w.msp = _G.rfsuite.require("tasks/msp/runtime.lua")
    return
  end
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
  if kind == "save" or kind == "save, after its id answer" then
    assert(w.pipeline.start({ pageId = "arming-test", reboot = false,
      steps = { { command = 43, payload = { 7, 8, 9 } } }, onDone = handler }))
  else
    assert(w.msp.enqueue({ command = kind == "EEPROM" and 250 or 43,
      payload = kind == "EEPROM" and {} or { 7, 8, 9 }, write = true,
      errorHandler = handler }))
  end
end

-- A read already in flight completes in tick(), leaving the queued write for pump().
-- The arm frame is decoded by the event runtime between that reply and the pump.
local function startBetween(kind, startupSource)
  newWorld(false, startupSource)
  local queue = w.msp.getState().queue
  _G.rfsuite.require("tasks/msp/cache.lua").clear()
  assert(w.msp.enqueue({ command = 160 }))
  w.msp.pump()
  assert(queue.currentMessage, "the preceding read was not sent")
  w.calls, w.reason = 0, nil
  request(kind, function(result, reason) w.calls, w.reason, w.result = w.calls + 1, reason, result end)
  Stubs.tick()
  w.msp.tick()
  assert(w.msp.getState().lastArmed ~= true, "tick already saw arming")
  assert(not queue.currentMessage, "tick did not finish the preceding read")
  w.sent, w.wire, w.outgoing = {}, {}, {}
  if kind == "save, after its id answer" then
    local nextMessage
    for _ = 1, 30 do
      Stubs.tick()
      w.msp.tick()
      nextMessage = queue.queue.data[queue.queue.first]
      if not queue.currentMessage and nextMessage and nextMessage.command == 43 then break end
    end
    assert(not queue.currentMessage and nextMessage and nextMessage.command == 43 and nextMessage.isWrite,
      "the first save write was not queued after the id answer")
    assert(table.concat(w.sent, " ") == "187: 160:" and table.concat(w.outgoing, " ") == "187 160",
      "only the save's questions about the clock and the id should have been sent")
    w.sent, w.wire, w.outgoing = {}, {}, {}
  end
end

local function decode(flagsOnly)
  if flagsOnly then
    return _G.rfsuite.telemetryDecoder.wakeupArmingFlags(getTime() / 100)
  end
  _G.rfsuite.session.event_context = "widget"
  w.events.wakeup()
  _G.rfsuite.session.event_context = nil
end

local function armBetween(kind, armSource, flagsOnly)
  startBetween(kind, armSource)
  frame(true, armSource)
  local _, published = decode(flagsOnly)
  if flagsOnly then assert(published == armSource, "armed walk did not publish " .. armSource) end
  local armed, current = w.msp.armedReading()
  assert(armed == true and current == true, "event runtime did not publish the arm frame")
end

for _, kind in ipairs({ "plain", "EEPROM", "save", "save, after its id answer" }) do
  for _, armSource in ipairs({ "ARM", "STAT" }) do
    armBetween(kind, armSource, kind == "EEPROM")
    w.probes = 0
    w.msp.pump(true)
    print("arming pass " .. kind .. "/" .. armSource .. " requests=[" .. table.concat(w.outgoing, " ")
      .. "] frames=[" .. table.concat(w.wire, "|") .. "]")
    check(#w.wire == 0, kind .. "/" .. armSource .. " sends no MSP after publication")
    check(w.probes == 0, kind .. "/" .. armSource .. " pump does not ask the radio", w.probes)
    check(w.msp.getState().queue:isProcessed(), kind .. "/" .. armSource .. " queue cleared")
    if kind ~= "save" and kind ~= "save, after its id answer" then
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
local actual, actualWire = disarmed()
print("disarmed sent=[" .. actual .. "]")
-- The save asks the board for its clock (187) and its id (160) before its first write; the two plain requests do not.
check(expected == "43:7,8,9 250: 187: 160: 43:7,8,9 250:", "disarmed positive control", expected)
check(actual == expected and actualWire == wire, "disarmed bytes and order equal the unmodified pump")

for _, flagsOnly in ipairs({ false, true }) do
  local label = flagsOnly and "armed walk" or "full drain"
  startBetween("plain", "ARM")
  frame(true, "STAT")
  decode(flagsOnly)
  w.msp.pump(true)
  check(table.concat(w.outgoing, " ") == "43", label .. " respects prior disarmed ARM over new STAT")

  startBetween("plain", "STAT")
  frame(true, "STAT")
  frame(false, "ARM")
  decode(flagsOnly)
  w.msp.pump(true)
  check(table.concat(w.outgoing, " ") == "43", label .. " respects disarmed ARM over STAT in the pass")

  startBetween("plain", "STAT")
  frame(true, "ARM")
  frame(false, "STAT")
  decode(flagsOnly)
  w.msp.pump(true)
  check(#w.wire == 0 and w.msp.getState().queue:isProcessed(), label .. " respects armed ARM over STAT")
end

startBetween("plain", "ARM")
-- A background function in another Lua state can write this radio row without running the local drain.
setTelemetryValue(0x1202, 0, 0, 1, 0, 0, "ARM")
setShmVar(_G.rfsuite.telemetryDecoder.SHM_LIVENESS_ID, 1)
decode(false)
w.msp.pump(true)
check(table.concat(w.outgoing, " ") == "43", "radio-only publication leaves the same-pass pump unchanged")
Stubs.tick()
w.msp.tick()
check(w.msp.getState().lastArmed == true, "tick sees the other state's radio publication")

newWorld()
local wakeEvents = w.events.wakeup
w.events.wakeup = function(...)
  request("plain")
  return wakeEvents(...)
end
pass(true)
check(#w.wire == 0 and w.msp.getState().queue:isProcessed(), "dashboard pairs its wakeup with the marked pump")

armBetween("plain", "ARM")
w.msp.pump()
check(#w.wire == 0 and w.msp.getState().queue:isProcessed(),
  "an unpaired pump honors a completed arm mark", table.concat(w.outgoing, " "))

newWorld(false, "ARM")
local idleState = w.msp.getState()
w.msp.tick()
frame(true, "ARM")
decode(false)
assert(idleState.link.armedInPass == true and w.msp.pump(true) == true
  and idleState.lastArmed ~= true and idleState.queue:isProcessed(),
  "the state pass did not leave the idle pump before applying the arm")
request("plain")
w.msp.pump()
print("idle arm then write: requests=[" .. table.concat(w.outgoing, " ") .. "]")
check(#w.wire == 0 and idleState.lastArmed and idleState.queue:isProcessed(),
  "a job pump clears a write queued after the idle arming pass")

armBetween("plain", "ARM")
w.msp.getState().queue:clear()
setTelemetryValue(0x1202, 0, 0, 0, 0, 0, "ARM")
_G.rfsuite.telemetryDecoder.reset()
Stubs.tick()
w.msp.tick()
request("plain")
w.msp.pump(true)
check(table.concat(w.outgoing, " ") == "43", "tick forgets a previous pass's unconsumed mark")

armBetween("plain", "ARM")
Stubs.tick()
frame(false, "ARM")
decode(false)
w.msp.tick()
w.msp.pump(true)
check(table.concat(w.outgoing, " ") == "43", "disarm and the next tick leave no arming mark")

startBetween("plain", "ARM")
frame(true, "ARM")
frame(false, "ARM")
decode(false)
w.msp.pump(true)
check(table.concat(w.outgoing, " ") == "43", "a newer disarm cancels the mark in the same pass")

startBetween("plain", "ARM")
local publish = _G.setTelemetryValue
_G.setTelemetryValue = function(id, sub, instance, value, ...)
  publish(id, sub, instance, value, ...)
  if id == 0x1202 and value == 0 then error("CPU limit", 0) end
end
frame(true, "ARM")
frame(false, "ARM")
decode(false)
_G.setTelemetryValue = publish
w.msp.pump(true)
check(#w.wire == 0 and w.calls == 0, "interrupted disarm waits without clearing pending work")
Stubs.tick()
frame(false, "ARM")
decode(false)
w.msp.tick()
w.msp.pump(true)
check(table.concat(w.outgoing, " ") == "43", "the next completed disarm sends the pending request")

armBetween("plain", "ARM")
local linkBeforeLoss = w.msp.getState().link
_G.getRSSI = function() return 0 end
w.msp.pump(true)
check(#w.wire == 0 and w.calls == 0 and w.msp.getState().link ~= linkBeforeLoss,
  "link loss leaves the old request for disconnect handling")
_G.getRSSI = function() return 90 end
frame(true, "ARM")
decode(true)
w.msp.pump(true)
check(#w.wire == 0 and w.calls == 0, "a returning link must settle before its mark can clear work")
_G.getRSSI = function() return 0 end
w.msp.tick()
w.written = {}
_G.getRSSI = function() return 90 end
FC.replies[160] = { 9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 0, 1 }
for _ = 1, 80 do pass(false) end
check(w.msp.getState().link.id ~= nil and w.msp.getState().link.id ~= linkBeforeLoss.id,
  "a different flight controller is identified after the lost pass")
w.outgoing = {}
request("plain")
w.msp.pump(true)
check(table.concat(w.outgoing, " ") == "43", "the new flight controller inherits no mark")

newWorld()
local identity = _G.rfsuite.session.mcu_id
for _ = 1, 4 do pass(true) end
_G.getRSSI = function() return 0 end
Stubs.tick()
w.msp.tick()
w.written = {}
decode(false)
_G.rfsuite.telemetryDecoder.reset()
local held = w.msp.getState()
assert(held.heldIdentity and not held.identityRestored, "loss did not hold identity")
_G.getRSSI = function() return 90 end
Stubs.tick()
w.msp.tick()
assert(held.heldIdentity and not held.identityRestored, "identity settled before current arming")
frame(true, "ARM")
decode(true)
w.wire = {}
w.msp.pump(true)
w.msp.tick()
check(held.heldIdentity == nil and held.identityRestored == true and _G.rfsuite.session.mcu_id == identity
  and #w.wire == 0, "the next tick restores the held identity from the current arm",
  tostring(held.identityRestored) .. "/" .. tostring(_G.rfsuite.session.mcu_id) .. "/" .. #w.wire)
for _ = 1, 4 do pass(false) end
check(held.identityRestored == false and held.lastArmed ~= true, "disarm ends the restored identity")

-- A handler can queue work and drive the queue while the arm clear is still running.
armBetween("plain", "ARM")
w.msp.getState().queue:clear()
request("plain", function()
  w.msp.enqueue({ command = 250, write = true })
  w.msp.getState().queue:processQueue(getTime() / 100)
end)
w.msp.pump(true)
check(#w.wire == 0, "a clear handler cannot send new work on the arming pass")

-- Stop once at each instruction in the pump and its callees. The paired pump is
-- followed by normal recovery, where tick() can see the arm in the radio's sensors.
startBetween("plain", "ARM")
local state, queue = w.msp.getState(), w.msp.getState().queue
local function stopTrial(at)
  queue:clear()
  -- Each trial starts before the first send, with no reply window from the previous trial.
  queue.quietUntil = nil
  state.lastArmed, state.readingArmed = false, false
  frame(true, "ARM")
  decode(true)
  request("plain")
  w.wire = {}
  local n, hit = 0, false
  debug.sethook(function()
    if debug.getinfo(2, "f").func ~= stopTrial then
      n = n + 1
      if n == at then
        hit = true
        debug.sethook()
        error("CPU limit", 0)
      end
    end
  end, "", 1)
  local ok, err = pcall(w.msp.pump, true)
  debug.sethook()
  assert(ok or string.find(tostring(err), "CPU limit", 1, true), tostring(err))
  local sent = #w.wire
  w.msp.tick()
  return hit, n, sent == 0 and #w.wire == 0 and queue:isProcessed()
end
local _, stopCount = stopTrial(math.huge)
local unsafe, reached = 0, 0
for at = 1, stopCount do
  local hit, _, safe = stopTrial(at)
  if hit then
    reached = reached + 1
    if not safe then unsafe = unsafe + 1 end
  end
end
print(string.format("one-shot CPU stops: %d/%d instructions, %d unsafe recoveries", reached, stopCount, unsafe))
check(reached == stopCount, "all pump instruction stops reached")
check(unsafe == 0, "instruction-limit stops preserve the armed gate")

-- A stop can be caught by the event runner and leave the pump running. Walk every
-- instruction through each drain and its publishers, including the radio stub.
local function drainStops(flagsOnly, armSource)
  startBetween("plain", armSource)
  local drain = _G.rfsuite.telemetryDecoder
  local wake = flagsOnly and drain.wakeupArmingFlags or drain.wakeup
  local s = w.msp.getState()
  local function drainTrial(at)
    s.queue:clear()
    s.queue.quietUntil = nil
    s.lastArmed, s.readingArmed = false, false
    drain.reset()
    w.written = {}
    while _G.rfsuite.crsf_manager.popFrame(0x88) do end
    w.msp.tick()
    request("plain")
    frame(true, armSource)
    w.wire, w.probes = {}, 0
    local n, hit = 0, false
    local now = getTime() / 100
    debug.sethook(function()
      if debug.getinfo(2, "f").func == drainTrial then return end
      n = n + 1
      if n == at then
        hit = true
        debug.sethook()
        error("CPU limit", 0)
      end
    end, "", 1)
    pcall(wake, now)
    debug.sethook()
    local published = w.written.STAT or w.written.ARM
    w.msp.pump(true)
    return hit, n, published, #w.wire == 0
  end
  local _, count, published, safe = drainTrial(math.huge)
  assert(published, "unstopped drain did not publish")
  local unsafeDrains, reached = 0, 0
  for at = 1, count do
    local hit, _, wrote, stopped = drainTrial(at)
    if hit then
      reached = reached + 1
      if wrote and not stopped then unsafeDrains = unsafeDrains + 1 end
    end
  end
  print(string.format("%s/%s one-shot CPU stops: %d/%d instructions, %d unsafe sends",
    flagsOnly and "armed walk" or "full drain", armSource, reached, count, unsafeDrains))
  return reached == count, safe and unsafeDrains == 0
end
for _, flagsOnly in ipairs({ false, true }) do
  local armReached, armSafe = drainStops(flagsOnly, "ARM")
  local statReached, statSafe = drainStops(flagsOnly, "STAT")
  check(armReached and statReached, "all drain instruction stops reached")
  check(armSafe and statSafe, "published arm blocks the pump after an interrupted drain")
end

local function instructions(fn)
  local n = 0
  debug.sethook(function() n = n + 1 end, "", 1)
  fn()
  debug.sethook()
  return n
end

newWorld(false, "ARM", true)
local startupState = w.msp.getState()
_G.getRSSI = function() return 0 end
w.msp.tick()
assert(not startupState.lastConnected, "runtime did not start with the link down")

-- The radio can answer by name while its sensor lookup has yet to find that row.
local value, readSource = 1, _G.getSourceValue
_G.getSourceValue = function(name)
  if name == "ARM" then return value, true end
  return readSource(name)
end
_G.getRSSI = function() return 90 end
Stubs.tick()
local linkAt = getTime()
w.msp.tick()
assert(startupState.readingArmed and startupState.lastArmed, "the first tick did not take the radio's arm")

local firstDisarm, heldInstructions
while getTime() - linkAt < 800 do
  Stubs.tick()
  local elapsed = getTime() - linkAt
  if elapsed == 510 then
    assert(w.msp.enqueue({ command = 32 }) and not startupState.queue:isProcessed(), "read not queued")
  end
  if not heldInstructions then
    heldInstructions = instructions(w.msp.tick)
  else
    w.msp.tick()
  end
  w.msp.pump()
  if startupState.lastArmed ~= true and not firstDisarm then firstDisarm = elapsed end
end
assert(_G.rfsuite.require("lib/armed.lua").isUncertain(), "the regular reader found an armed-state sensor")
print(string.format("armed link through 8 s: first disarm tick=%s MSP frames=%d held tick instructions=%d",
  tostring(firstDisarm), #w.wire, heldInstructions))
check(not firstDisarm, "link stays armed on every tick while the radio says armed", firstDisarm)
check(#w.wire == 0, "armed link sends no MSP while the regular reader is uncertain", #w.wire)

value = 0
w.outgoing = {}
assert(w.msp.enqueue({ command = 32 }))
Stubs.tick()
w.msp.tick()
check(startupState.lastArmed == false, "the startup link sees the radio's disarm")
for _ = 1, 15 do
  Stubs.tick()
  w.msp.tick()
end
print("after the radio reports disarm: requests=[" .. table.concat(w.outgoing, " ") .. "]")
check(string.match(table.concat(w.outgoing, " "), "%f[%d]32%f[%D]"), "the disarmed link sends the queued read")

local function landing(baseline)
  newWorld(baseline, "ARM")
  local state = w.msp.getState()
  w.msp.tick()
  if not baseline then request("plain") end
  frame(true, "STAT")
  frame(true, "ARM")
  decode(false)
  w.msp.pump(true)
  if not baseline then
    assert(state.lastArmed and #w.wire == 0, "pump did not catch the arm")
  end
  for _ = 1, 5 do pass(true, "ARM") end
  assert(state.lastArmed and not state.heldIdentity and not state.identityRestored, "flight did not settle")
  if not baseline then
    print(string.format("confirmed armed tick: instructions=%d", instructions(w.msp.tick)))
  end

  Stubs.tick()
  -- The radio keeps the last STAT value after that sensor has stopped reporting.
  w.written.STAT = nil
  frame(false, "ARM")
  decode(false)
  assert(Stubs.sensors.ARM == 0 and Stubs.sensors.STAT == 1, "landing sensor values not reproduced")
  w.probes = 0
  local count = instructions(w.msp.tick)
  return state.lastArmed, w.probes, count
end

local baselineArmed, baselineProbes, baselineInstructions = landing(true)
local landedArmed, landingProbes, landingInstructions = landing()
print(string.format("landing tick: armed=%s/%s source-reads=%d/%d instructions=%d/%d (baseline/current)",
  tostring(baselineArmed), tostring(landedArmed), baselineProbes, landingProbes,
  baselineInstructions, landingInstructions))
check(baselineArmed == false and baselineProbes > 0, "landing baseline sees the disarm and reads sources")
check(landedArmed == baselineArmed, "disarm is seen on the same tick as the baseline")
check(landingProbes == baselineProbes, "landing tick reads as many sources as the baseline", landingProbes)

for _, queued in ipairs({ false, true }) do
  local ticks, pumps, probes = {}, {}, {}
  for i, baseline in ipairs({ "unmarked", false }) do
    newWorld(baseline)
    if queued then request("plain") end
    ticks[i] = instructions(w.msp.tick)

    -- Give pump the same starting queue, since tick can send the request itself.
    newWorld(baseline)
    if queued then request("plain") end
    w.probes = 0
    pumps[i] = instructions(function() w.msp.pump(true) end)
    probes[i] = w.probes
  end
  local label = queued and "queued" or "idle"
  print(string.format("tick instructions %s baseline=%d current=%d added=%d",
    label, ticks[1], ticks[2], ticks[2] - ticks[1]))
  print(string.format("pump instructions %s baseline=%d current=%d added=%d source-probes=%d/%d",
    label, pumps[1], pumps[2], pumps[2] - pumps[1], probes[1], probes[2]))
  check(probes[2] == 0, "pump reads no armed sources")
end

print(string.format("pump arming pass: %d checks, %d failures", checks, failures))
Stubs.releaseCard()
os.exit(failures == 0 and 0 or 1)
