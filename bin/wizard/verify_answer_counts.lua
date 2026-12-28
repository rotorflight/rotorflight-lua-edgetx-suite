-- Every answer of the flight controller counts in the Helicopter Setup wizard, wherever a pass is stopped by the
-- instruction limit. Offline, from the repository root:
--
--   lua5.3 bin/wizard/verify_answer_counts.lua [--table] [--course <n>] [--part <k>/<of>]
--
-- The real controller, transport and MSP queue against a board with a RAM and an EEPROM of its own. A save runs to its
-- end once undisturbed. Then it runs again for every instruction of every pass that
--   answer     handles an answer,
--   hand-over  makes a request and hands it to the queue,
--   reply      is the queue's own and calls the wizard's handler,
--   end        works off the last job of a save in the ESC step, which asks for the reading behind it,
-- stopped there once. Behind the stop the save goes on, or, at every fifth instruction, the link is lost and comes back.
--
-- What has to hold after every one of these:
--   told     "Saved", the step behind the save and the restart only where the EEPROM holds what the pilot set;
--   bytes    no profile and no row ever holds anything but its old or its new values;
--   ends     the save comes to its end, or the change still stands and the page shows a failure that Retry ends;
--   once     every request goes out as often as in the undisturbed save, the restart once at the most.
-- And in the ESC step, against an ESC of its own:
--   told     "confirmed" and a range that counts only where the ESC and the EEPROM hold it;
--   denied   "not written" never beside a save that goes on or came through;
--   proof    what came through is said as that;
--   asked    a restart the ESC asks for behind the write is passed on to the pilot;
--   idle     the step is given up as a failure only behind a stop in the end of its save, and the button then does it all.
--
-- Not swept: the other passes that only work off the wizard's own list (counted with --table).
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local tabled, only, part, parts, at = false, nil, 0, 1, 1
while arg and arg[at] do
  if arg[at] == "--table" then tabled = true
  elseif arg[at] == "--course" and math.tointeger(tonumber(arg[at + 1])) then
    at = at + 1
    only = math.tointeger(tonumber(arg[at]))
  elseif arg[at] == "--part" and string.match(arg[at + 1] or "", "^%d+/[1-9]%d*$") then
    at = at + 1
    part, parts = string.match(arg[at], "^(%d+)/(%d+)$")
    part, parts = tonumber(part) % tonumber(parts), tonumber(parts)
  else
    io.stderr:write("usage: lua5.3 bin/wizard/verify_answer_counts.lua [--table] [--course <n>] [--part <k>/<of>]\n")
    os.exit(2)
  end
  at = at + 1
end

local ROOT = "src/rfsuite/"
local PATHS = dofile(ROOT .. "lib/paths.lua")
local BASE = PATHS.core .. "/"
local ticks = 1000
function getTime() return ticks end
_G.rfsuite = { paths = PATHS, Log = { wanted = function() return true end, emitf = function() end } }
local link, queue
local runtime = { armedReading = function() return false, true end }
runtime.getState = function()
  return { queue = queue, link = link, values = { mcuId = link.id }, lastConnected = _G.rfsuite.session.fblConnected == true,
    lastArmed = false, armedKnown = true }
end
runtime.linkNow = function() return link end
runtime.pageIdentity = function()
  return assert(loadfile(ROOT .. "tasks/msp/page_identity.lua"))().new(runtime, runtime.getState())
end
-- One chunk per file: a sweep opens the wizard some ten thousand times.
local chunks = {}
function loadScript(path)
  local relative = string.sub(path, #BASE + 1)
  if relative == "tasks/msp/runtime.lua" then return function() return runtime end end
  chunks[relative] = chunks[relative] or assert(loadfile(ROOT .. relative))
  return chunks[relative]
end
local function load(path) return loadScript(BASE .. path)() end
local Queue = load("tasks/msp/queue.lua")
local controllerChunk = loadScript(BASE .. "app/pages/helicopter_setup/controller.lua")
local Transport = load("app/pages/helicopter_setup/transport.lua")
local H, L = load("app/pages/helicopter_setup/math.lua"), load("app/pages/helicopter_setup/labels.lua")
local rates, mixer, status = load("tasks/msp/api/rc_tuning.lua"), load("tasks/msp/api/mixer_input.lua"), load("tasks/msp/api/status.lua")
local motor, yge = load("tasks/msp/api/motor_config.lua"), load("tasks/msp/api/esc_parameters_yge.lua")
local escParams, escStatus, escLink = load("lib/esc_params.lua"), load("lib/esc_status.lua"), load("app/pages/helicopter_setup/esc_link.lua")

local function clone(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = clone(x) end
  return out
end
local function text(bytes) return table.concat(bytes, ",") end

-- A speed controller of its own beside it: a throttle from 1110 to 1900, and governor mode 0.
local function escBytes(changes)
  local d = yge.parse(yge.simulatorResponse)
  d.stick_zero_us, d.stick_range_us, d.governor = 1110, 790, 0
  for key, value in pairs(changes or {}) do d[key] = value end
  return yge.buildWritePayload(d)
end

-- The board: what is written goes to its RAM, 250 stores the RAM, a restart brings the stored back.
local function newBoard(fault)
  local b = { ram = { rates = {}, inputs = clone(mixer.simulatorResponse), motor = clone(motor.simulatorResponse) }, esc = escBytes(),
    rate = 2, blocked = true, stores = 0, restarts = 0, seen = {}, fault = fault }
  for i = 0, 2 do
    b.ram.rates[i] = clone(rates.simulatorResponse)
    b.ram.rates[i][5] = 10 * (i + 1) -- a value no style touches, so a profile is known by it
  end
  b.ram.motor[10] = 1 -- an analog protocol, which has a throttle range
  b.eeprom = clone(b.ram)
  function b.request(command, p, write)
    b.seen[command] = (b.seen[command] or 0) + 1
    local bad = b.fault and b.fault(command, b.seen[command], p, write)
    if bad then return nil end
    if command == 210 then b.rate = p[1] - 128
    elseif command == 204 then b.ram.rates[b.rate] = clone(p)
    elseif command == 111 then return clone(b.ram.rates[b.rate])
    elseif command == 171 then for i = 2, 7 do b.ram.inputs[p[1] * 6 + i - 1] = p[i] end
    elseif command == 131 then return clone(b.ram.motor)
    elseif command == 222 then for i = 1, #p do b.ram.motor[i < 7 and i or i + 1] = p[i] end -- the write has no motor count
    elseif command == 217 then return clone(b.esc)
    elseif command == 218 then b.esc = clone(p)
    elseif command == 250 then b.eeprom, b.stores = clone(b.ram), b.stores + 1
    elseif command == 68 then b.ram, b.restarts, b.blocked = clone(b.eeprom), b.restarts + 1, false
    elseif command == 99 then b.blocked = p[1] == 1
    elseif command == 119 then return { 0, 1, 2 }
    elseif command == 101 then
      local s = clone(status.simulatorResponse)
      s[20], s[22], s[26], s[27] = b.blocked and 1 or 0, 0, b.rate, 3
      return s
    end
    return {}
  end
  return b
end

-- What the pilot has changed, per course: two styles on two profiles, or three rows of one table.
local STYLES = { [0] = 1, [1] = 3 }
local function styled(bytes, index)
  local d = rates.parse(bytes)
  H.style(d, STYLES[index], 6)
  return rates.buildWritePayload(d)
end
local ROWS = { [1] = 700, [2] = -800, [4] = 900 }

local COURSES = {
  { name = "EEPROM write not answered", rows = true, fault = function(c) return c == 250 end },
  { name = "EEPROM write good, restart", rows = true, restart = true },
  { name = "one row of three not answered", rows = true, restart = true, fault = function(c, n) return c == 171 and n == 2 end },
  { name = "two rate profiles, restart", styles = true, restart = true },
  { name = "second profile's read not answered", styles = true, restart = true, fault = function(c, n) return c == 111 and n == 2 end },
  -- The ESC step, with what it says at the end and what the range then rests on. `late`: the STATUS is too old when the ESC
  -- answers, so the edit waits for a fresh one.
  { name = "ESC range taken over", esc = "take", key = "rangeTaken", source = "from_esc" },
  { name = "ESC range taken over, late STATUS", esc = "take", late = true, key = "rangeTaken", source = "from_esc" },
  { name = "range written into the ESC", esc = "range", key = "escVerified", source = "esc_link" },
  { name = "ESC mode written", esc = "mode", key = "escVerified" },
  -- Behind the stop, as soon as the wizard is free, the pilot writes another one; not in the very next pass, in which the
  -- answer that was cut off is still to be handled once more.
  { name = "ESC mode written, then another", esc = "mode", another = true, key = "escVerified" },
  -- In the pass behind the stop the ESC asks for its restart, seen in that one pass only.
  { name = "ESC mode, restart asked", esc = "mode", signature = true, key = "escVerified" },
  -- Behind its battery cycle the ESC is read once more: a restart it had asked for is done with, a new one is not.
  { name = "ESC battery cycle", esc = "cycle", key = "escVerified" },
  { name = "ESC battery cycle, restart asked", esc = "cycle", signature = true, key = "escVerified" },
}

-- Where a function keeps the local `name` of the one around it, and what stands there.
local function upvalue(fn, name)
  for i = 1, 20 do
    local n, v = debug.getupvalue(fn, i)
    if n == name then return i, v end
  end
  error("no " .. name .. " in the handler", 0)
end

local function newWorld(course)
  local board = newBoard(course.fault)
  link = { up = true, cleaned = true, id = "test-board" }
  _G.rfsuite.session = { fblConnected = true, mcu_id = "test-board", apiVersion = "12.10" }
  local reply = nil
  queue = Queue.new({
    sendRequest = function(command, payload, o)
      local b = board.request(command, payload, o and o.write)
      reply = b and { command, b } or nil
      return true
    end,
    pollReply = function()
      local r = reply
      reply = nil
      if r then return r[1], r[2] end
    end,
  }, { linkNow = function() return link end })
  queue._simDetectDone = true
  local w = controllerChunk().new(runtime, Transport, H, L)
  for _, name in ipairs({ "servo_override", "mixer_override", "motor_override" }) do w.bus:load(name) end
  local run = { w = w, board = board, after = 0, loads = 0, answers = 0 }
  local add = queue.add
  function queue:add(message)
    if message.client == "helicopter-setup" then
      run.handed = true
      for _, name in ipairs({ "processReply", "errorHandler" }) do
        local handler = message[name]
        message[name] = function(...) run.told = true return handler(...) end
      end
    end
    return add(self, message)
  end
  w.ready, w.locked, w.identity, w.step, w.statusAt = true, true, "test-board", 6, ticks
  w.requestRebuild, w.poll, w.escKeepWiring = function() end, function() end, function() end
  -- Behind the restart everything is read anew. Here that is only noted; the real load has a case in contracts.lua.
  function w:load()
    run.loads = run.loads + 1
    self.ready, self.transition, self.error, self.locked = true, nil, nil, true
    self.rebootPending, self.statusAt = nil, ticks
    self.escBusy, self.rangeSource = nil, nil
    board.blocked = true
  end
  w.data.status = status.parse(board.request(101, {}))
  board.seen = {}
  w.data.mixer_input = mixer.parse(board.ram.inputs)
  w.saved.mixer_input = clone(w.data.mixer_input)
  w.sent.mixer_input = w.saved.mixer_input
  if course.rows then
    for i, rate in pairs(ROWS) do w.data.mixer_input.inputs[i].rate = rate end
    w.dirty.mixer_input = true
  end
  if course.styles then
    w.dirty.rc_tuning = true
    w.commit = function()
      w:profileLoop("rates", 2, function(d, i) H.style(d, STYLES[i], 6) end, { 0, 1 })
    end
  end
  if course.esc then
    w.step, w.escAttempted, w.hasPort = 11, true, function() return true end
    w.data.motor_config, w.saved.motor_config = motor.parse(board.ram.motor), motor.parse(board.ram.motor)
    w.data.esc_sensor_config, w.data.feature_config = { protocol = 9, half_duplex = 1 }, { enabledFeatures = 1 << 26 }
    w.data.governor_config = { gov_mode = (course.esc == "mode" or course.esc == "cycle") and 2 or 3 }
    w.data.motor_telemetry, w.motorTelemetryAt = { motors = { { voltage = 24000, temperature = 400 } } }, ticks
    escLink.attach(w, escParams, escStatus)
    w.escRefresh = function() end
    w.bus:load("motor_config")
    w.bus:load("esc_parameters_yge")
    w.escParams = escParams.new(w.bus, w:escFamily(), escStatus)
    w.escParams.block = yge.parse(board.esc)
  end
  -- Known by its bytes: what a profile and the table may hold, old or new.
  run.old, run.new = clone(board.ram), clone(board.ram)
  if course.styles then for i in pairs(STYLES) do run.new.rates[i] = styled(board.ram.rates[i], i) end end
  if course.rows then
    for i, rate in pairs(ROWS) do run.new.inputs[i * 6 + 1], run.new.inputs[i * 6 + 2] = rate & 255, (rate >> 8) & 255 end
  end
  run.oldEsc, run.newEsc = board.esc, board.esc
  if course.esc == "take" or course.esc == "range" then
    local min = course.esc == "take" and 1110 or 1200
    for i, v in ipairs({ min, 1900, 1000 }) do run.new.motor[i * 2 - 1], run.new.motor[i * 2] = v & 255, v >> 8 end
    if course.esc == "range" then run.newEsc = escBytes({ stick_zero_us = min, stick_range_us = 1900 - min }) end
  end
  function run.press()
    w.motorTelemetryAt = ticks
    if course.esc == "take" then
      w.rangeChoice, w.escTake = "from_esc", { zero = 1110, span = 790, min = 1110, max = 1900 }
      w:takeEscRange()
    elseif course.esc == "range" then
      w.rangeChoice, w.escRangeDraft = "esc_link", { minthrottle = 1200, maxthrottle = 1900 }
      w:useEscRange()
    elseif course.esc == "cycle" then
      w.checks.escBatteryCycle = true
      w:verifyEscRestart()
    else w:setEscMode(2) end
  end
  if course.esc == "cycle" then
    -- The mode is written, the ESC has asked for its restart, and the battery was off since.
    local s = w.escParams
    s.lastChanges = { governor = 0 }
    s:observe(255)
  elseif course.esc == "mode" then run.newEsc = escBytes({ governor = 2 }) end
  if course.esc then
    run.press()
    if course.esc == "cycle" then
      -- What the wizard's library has noted as the verdict, nil until then: a local of the handler of the reading that is out.
      local _, handler = upvalue(w.bus.jobs[w.bus.first].after, "after")
      local index = upvalue(handler, "verdict")
      function run.verdict() return select(2, debug.getupvalue(handler, index)) end
    end
  elseif course.restart then w:reboot() else w:save(function() run.after = run.after + 1 end) end
  return run
end

local function lose()
  _G.rfsuite.session.fblConnected = false
  link = { up = true, cleaned = true, id = "test-board" }
  pcall(queue.dropBefore, queue, link)
end

local function stored(run)
  local e = run.board.eeprom
  if text(e.motor) ~= text(run.new.motor) or text(run.board.esc) ~= text(run.newEsc) then return false end
  for i = 0, 2 do if text(e.rates[i]) ~= text(run.new.rates[i]) then return false end end
  return text(e.inputs) == text(run.new.inputs)
end
-- What went out, by command. A stop costs a pass, never a second request.
local function requests(run)
  local out = {}
  for _, command in ipairs({ 68, 111, 131, 171, 204, 210, 217, 218, 222, 250 }) do out[#out + 1] = command .. ":" .. (run.board.seen[command] or 0) end
  return table.concat(out, " ")
end
-- A row and a profile each arrive as a whole: old or new.
local function sound(run)
  if text(run.board.esc) ~= text(run.oldEsc) and text(run.board.esc) ~= text(run.newEsc) then return false end
  for _, memory in ipairs({ run.board.ram, run.board.eeprom }) do
    if text(memory.motor) ~= text(run.old.motor) and text(memory.motor) ~= text(run.new.motor) then return false end
    for i = 0, 2 do
      local now = text(memory.rates[i])
      if now ~= text(run.old.rates[i]) and now ~= text(run.new.rates[i]) then return false end
    end
    for row = 0, #memory.inputs / 6 - 1 do
      local now = table.concat(memory.inputs, ",", row * 6 + 1, row * 6 + 6)
      if now ~= table.concat(run.old.inputs, ",", row * 6 + 1, row * 6 + 6)
        and now ~= table.concat(run.new.inputs, ",", row * 6 + 1, row * 6 + 6) then return false end
    end
  end
  return true
end

-- What the ESC step says, looked at behind every pass. `events`: how often what is to happen behind a stop came about.
local events = 0
local function judge(run, course, hit, fault)
  local w = run.w
  w.motorTelemetryAt = ticks
  local key = w.escResultKey
  -- Good, or the motor free to turn: only with both sides holding it.
  if (key == "escVerified" or key == "rangeTaken" or w.rangeSource ~= nil) and not run.second and not stored(run) then fault("told") end
  -- "Not written", and it goes on all the same or was written.
  if key == "escNotWritten" and not w.error and (w.transition or not w.bus:idle() or stored(run)) then run.denied = true end
  if run.second and not w.escBusy and not run.ended then
    run.ended = true
    if not w.error and yge.parse(run.board.esc).governor ~= 3 then fault("told") end
  end
  if not hit then return end
  run.since = (run.since or 0) + 1
  if course.another and not run.second and run.since > 1 and w:escCanWrite() then
    run.oldEsc, run.newEsc, run.second = run.board.esc, escBytes({ governor = 3 }), true
    w.escResultKey = nil
    w:setEscMode(3)
    events = events + 1
  end
  if course.signature then
    w.escSignature = run.since == 1 and 255 or 165
    if run.since == 1 and run.board.seen[218] then run.owed, events = true, events + 1 end
    -- Behind the battery cycle a request is a new one where the ESC has been judged already, or the old one is closed. Until
    -- then it is the one the battery was off for.
    if course.esc == "cycle" and run.since == 1 and (run.verdict() ~= nil or not w.escParams.restart) then
      run.owed, events = true, events + 1
    end
  end
end

-- What the ESC step says of an operation that did not come through.
local FAILED = { escNotWritten = true, escLinkFailure = true, rangeNotTaken = true, escRangeFcOnly = true, escRestart = true, rangeChanged = true }
-- One save. `stop`: { pass, at }, the instruction `at` of that pass. Answers the kinds of the passes and their length
-- for an undisturbed run, else the faults found and whether the stop was reached.
local function save(course, stop, lost)
  local run = newWorld(course)
  local w, passes, faults, hit, cutAt = run.w, {}, {}, false, nil
  local function fault(name) faults[name] = true end
  local function pass(fn, kind)
    run.handed, run.told = nil, nil
    local n, inside, here, saving = 0, false, not stop or #passes + 1 == stop.pass, w.transition
    if here then
      debug.sethook(function()
        if not inside then return end
        n = n + 1
        if stop and n == stop.at then hit, inside = true, false debug.sethook() error("CPU limit", 0) end
      end, "", 1)
    end
    local ok, err = pcall(function() inside = true fn() inside = false end)
    debug.sethook()
    -- An error of another kind is a fault of the wizard or of this test, never a quiet pass.
    if not ok and not string.find(tostring(err), "CPU limit", 1, true) then fault("error") faults.text = err end
    passes[#passes + 1] = { kind = kind(saving and not w.transition), n = n }
  end
  local quiet = 0
  for _ = 1, 900 do
    -- Quick while something goes on: a failure lost here is not to be hidden by the STATUS that is too old three seconds later.
    ticks = ticks + (w.bus.pending and not w.bus.pending.done and 10 or 2)
    if course.late and not run.late and w.bus.pending and w.bus.pending.done and w.bus.pending.job.api == "esc_parameters_yge" then
      run.late, w.statusAt = true, ticks - 301
    end
    local answered = w.bus.pending ~= nil and w.bus.pending.done == true
    pass(function() w:tick() end, function(ended)
      return answered and "answer" or run.handed and "hand-over" or course.esc and ended and "end" or "job"
    end)
    if w.message == L.saved then run.saved = true end
    if (run.saved or run.after > 0 or run.board.restarts > 0) and not stored(run) and not course.esc then fault("told") end
    if course.esc then judge(run, course, hit, fault) end
    if hit and lost and not cutAt then cutAt = #passes lose() end
    if _G.rfsuite.session.fblConnected then
      pass(function() queue:processQueue(ticks / 100) end, function() return run.told and "reply" or "queue" end)
      if hit and lost and not cutAt then cutAt = #passes lose() end
    elseif #passes > cutAt + 5 then _G.rfsuite.session.fblConnected = true end
    if w.bus:idle() and (w.error or not w.transition and not w.rebootPhase) then quiet = quiet + 1 else quiet = 0 end
    if quiet > 12 then break end
  end
  if not sound(run) then fault("bytes") end
  if run.denied then fault("denied") end
  if course.esc and w.escBusy then fault("ends") end
  -- Everything arrived and nothing failed: said as that, and the range counts.
  if course.esc and stop and not lost and not w.error and stored(run) and not run.owed
    and not course.signature and not course.another and (w.rangeSource ~= course.source
      -- Handled once more behind its last line, "taken over" is said as "confirmed".
      or w.escResultKey ~= course.key and not (course.key == "rangeTaken" and w.escResultKey == "escVerified"))
    -- An answer the queue itself lost is a write without one: not confirmed, and said so.
    and not (stop.kind == "reply" and (w.escResultKey == "escLinkFailure" or w.escResultKey == "escRangeFcOnly")) then fault("proof") end
  if run.owed and not w.error and not (w.escParams.changes and (w.escResultKey == "escRestart" or w.escResultKey == "escLinkFailure")) then fault("asked") end
  -- Where the queue lost an answer of the ESC, it reads once more, or not behind a write without one. And where a late STATUS
  -- lets go of what is held, a stop between the two stores of dropOverrides asks once more. A reading does no harm.
  if stop and (stop.kind == "reply" or course.late) then run.board.seen[217] = course.reads end
  if (run.board.seen[218] or 0) > (run.second and 2 or 1) then fault("once") end
  if run.board.restarts > 1 or stop and not lost and not w.error and not course.another and requests(run) ~= course.requests then fault("once") end
  if quiet <= 12 then fault("ends") end
  -- The change is stored, or it still stands and the page says why; behind a lost link it may have read everything anew.
  if not stored(run) and not (next(w.dirty) and (w.error or lost and run.loads > 0))
    and not (course.esc and (w.error or run.loads > 0 or FAILED[w.escResultKey])) then fault("ends") end
  -- The step itself is given up only where the end of its save was cut off.
  local idle = w.error and string.find(w.error, "^esc_parameters:") ~= nil
  if idle and not (stop and stop.kind == "end") then fault("idle") end
  if idle then events = events + 1 end
  -- A failure is left by Retry, and the page can be used again.
  if stop and w.error and quiet > 12 then
    w:retry()
    for _ = 1, 200 do
      ticks = ticks + 2
      pcall(w.tick, w)
      pcall(queue.processQueue, queue, ticks / 100)
      if not w.transition and w.bus:idle() then break end
    end
    if w.error or w.transition or not w.locked then fault("ends") end
    -- The restart that is owed, and the same button: now it all comes through, with one write into the ESC at the most.
    if idle then
      w:reboot()
      for i = 1, 2 do
        if i == 2 then run.press() end
        for _ = 1, 400 do
          ticks = ticks + 2
          pcall(w.tick, w)
          pcall(queue.processQueue, queue, ticks / 100)
          if i == 1 and run.loads > 0 or i == 2 and w.bus:idle() and not w.escBusy then break end
        end
      end
      if w.error or w.escResultKey ~= course.key or w.rangeSource ~= course.source or not stored(run)
        or (run.board.seen[218] or 0) > 1 then fault("idle") end
    end
  end
  return faults, hit, passes, run
end

local ORDER = { "told", "bytes", "ends", "once", "denied", "proof", "asked", "idle", "error" }
local failures, swept = 0, 0
if only and not COURSES[only] then io.stderr:write("no such course\n") os.exit(2) end
for _, course in ipairs(only and { COURSES[only] } or COURSES) do
  local faults, _, passes, run = save(course)
  local good = course.fault == nil
  course.requests, course.reads = requests(run), run.board.seen[217]
  -- What the undisturbed run says is held against the table above, not taken as the measure for the others.
  local ok = next(faults) == nil and stored(run) == good and (run.w.error ~= nil) == not good
    and run.w.escResultKey == course.key and run.w.rangeSource == course.source
    and run.board.restarts == (good and course.restart and 1 or 0) and run.loads == run.board.restarts
  if not ok then failures = failures + 1 end
  if not ok or tabled then
    print(string.format("%s %s, not stopped: stored=%s restarts=%d error=%s %s", ok and "ok  " or "FAIL", course.name,
      tostring(stored(run)), run.board.restarts, tostring(run.w.error), tostring(faults.text or run.w.escResultKey or "")))
  end
  for _, kind in ipairs(tabled and { "answer", "hand-over", "reply", "end", "job" } or { "answer", "hand-over", "reply", "end" }) do
    for _, lost in ipairs((course.another or course.signature) and { false } or { false, true }) do
      events = 0
      local row, stops, first, sample = {}, 0, nil, nil
      for index, p in ipairs(passes) do
        for at = 1, p.kind == kind and p.n or 0, lost and 5 or 1 do
          local found, hit = {}, nil
          if (index + at) % parts == part then
            found, hit = save(course, { pass = index, at = at, kind = kind }, lost)
            if not hit then break end
            stops = stops + 1
          end
          for name in pairs(found) do row[name] = (row[name] or 0) + 1 end
          if next(found) then first, sample = first or index .. ":" .. at, sample or found.text end
        end
      end
      -- What is to happen behind a stop has to have happened, or nothing was tried.
      if parts == 1 and events == 0 and ((course.another or course.signature) and kind == "answer" or kind == "end" and stops > 0 and not lost) then
        row.error = 1
      end
      local bad = next(row) ~= nil
      if bad and kind ~= "job" then failures = failures + 1 end
      swept = swept + stops
      if bad or tabled then
        local parts = {}
        for _, name in ipairs(ORDER) do parts[#parts + 1] = name .. " " .. (row[name] or 0) end
        print(string.format("%s %-35s %-9s %-9s %5d stops: %s%s%s", bad and (kind == "job" and "seen" or "FAIL") or "ok  ",
          course.name, kind, lost and "link lost" or "goes on", stops, table.concat(parts, ", "),
          first and "  (first at " .. first .. ")" or "", sample and "  " .. tostring(sample) or ""))
      end
    end
  end
end
print(string.format("%d stops swept, %d expectations failed", swept, failures))
os.exit(failures == 0 and 0 or 1)
