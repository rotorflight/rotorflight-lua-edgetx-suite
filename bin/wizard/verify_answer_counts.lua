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
-- stopped there once. Behind the stop the save goes on, or, at every fifth instruction, the link is lost and comes back.
--
-- What has to hold after every one of these:
--   told     "Saved", the step behind the save and the restart only where the EEPROM holds what the pilot set;
--   bytes    no profile and no row ever holds anything but its old or its new values;
--   ends     the save comes to its end, or the change still stands and the page shows a failure that Retry ends;
--   once     every request goes out as often as in the undisturbed save, the restart once at the most.
--
-- Not swept: the passes that only work off the wizard's own list, behind the last answer (counted with --table).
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

local function clone(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = clone(x) end
  return out
end
local function text(bytes) return table.concat(bytes, ",") end

-- The board: what is written goes to its RAM, 250 stores the RAM, a restart brings the stored back.
local function newBoard(fault)
  local b = { ram = { rates = {}, inputs = clone(mixer.simulatorResponse) }, rate = 2, blocked = true, stores = 0, restarts = 0,
    seen = {}, fault = fault }
  for i = 0, 2 do
    b.ram.rates[i] = clone(rates.simulatorResponse)
    b.ram.rates[i][5] = 10 * (i + 1) -- a value no style touches, so a profile is known by it
  end
  b.eeprom = clone(b.ram)
  function b.request(command, p, write)
    b.seen[command] = (b.seen[command] or 0) + 1
    local bad = b.fault and b.fault(command, b.seen[command], p, write)
    if bad then return nil end
    if command == 210 then b.rate = p[1] - 128
    elseif command == 204 then b.ram.rates[b.rate] = clone(p)
    elseif command == 111 then return clone(b.ram.rates[b.rate])
    elseif command == 171 then for i = 2, 7 do b.ram.inputs[p[1] * 6 + i - 1] = p[i] end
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
}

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
  -- Known by its bytes: what a profile and the table may hold, old or new.
  run.old, run.new = clone(board.ram), clone(board.ram)
  if course.styles then for i in pairs(STYLES) do run.new.rates[i] = styled(board.ram.rates[i], i) end end
  if course.rows then
    for i, rate in pairs(ROWS) do run.new.inputs[i * 6 + 1], run.new.inputs[i * 6 + 2] = rate & 255, (rate >> 8) & 255 end
  end
  if course.restart then w:reboot() else w:save(function() run.after = run.after + 1 end) end
  return run
end

local function lose()
  _G.rfsuite.session.fblConnected = false
  link = { up = true, cleaned = true, id = "test-board" }
  pcall(queue.dropBefore, queue, link)
end

local function stored(run)
  local e = run.board.eeprom
  for i = 0, 2 do if text(e.rates[i]) ~= text(run.new.rates[i]) then return false end end
  return text(e.inputs) == text(run.new.inputs)
end
-- What went out, by command. A stop costs a pass, never a second request.
local function requests(run)
  local out = {}
  for _, command in ipairs({ 68, 111, 171, 204, 210, 250 }) do out[#out + 1] = command .. ":" .. (run.board.seen[command] or 0) end
  return table.concat(out, " ")
end
-- A row and a profile each arrive as a whole: old or new.
local function sound(run)
  for _, memory in ipairs({ run.board.ram, run.board.eeprom }) do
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

-- One save. `stop`: { pass, at }, the instruction `at` of that pass. Answers the kinds of the passes and their length
-- for an undisturbed run, else the faults found and whether the stop was reached.
local function save(course, stop, lost)
  local run = newWorld(course)
  local w, passes, faults, hit, cutAt = run.w, {}, {}, false, nil
  local function fault(name) faults[name] = true end
  local function pass(fn, kind)
    run.handed, run.told = nil, nil
    local n, inside, here = 0, false, not stop or #passes + 1 == stop.pass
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
    passes[#passes + 1] = { kind = kind(), n = n }
  end
  local quiet = 0
  for _ = 1, 900 do
    -- Quick while something goes on: a failure lost here is not to be hidden by the STATUS that is too old three seconds later.
    ticks = ticks + (w.bus.pending and not w.bus.pending.done and 10 or 2)
    local answered = w.bus.pending ~= nil and w.bus.pending.done == true
    pass(function() w:tick() end, function() return answered and "answer" or run.handed and "hand-over" or "job" end)
    if w.message == L.saved then run.saved = true end
    if (run.saved or run.after > 0 or run.board.restarts > 0) and not stored(run) then fault("told") end
    if hit and lost and not cutAt then cutAt = #passes lose() end
    if _G.rfsuite.session.fblConnected then
      pass(function() queue:processQueue(ticks / 100) end, function() return run.told and "reply" or "queue" end)
      if hit and lost and not cutAt then cutAt = #passes lose() end
    elseif #passes > cutAt + 5 then _G.rfsuite.session.fblConnected = true end
    if w.bus:idle() and (w.error or not w.transition and not w.rebootPhase) then quiet = quiet + 1 else quiet = 0 end
    if quiet > 12 then break end
  end
  if not sound(run) then fault("bytes") end
  if run.board.restarts > 1 or stop and not lost and not w.error and requests(run) ~= course.requests then fault("once") end
  if quiet <= 12 then fault("ends") end
  -- The change is stored, or it still stands and the page says why; behind a lost link it may have read everything anew.
  if not stored(run) and not (next(w.dirty) and (w.error or lost and run.loads > 0)) then fault("ends") end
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
  end
  return faults, hit, passes, run
end

local ORDER = { "told", "bytes", "ends", "once", "error" }
local failures, swept = 0, 0
if only and not COURSES[only] then io.stderr:write("no such course\n") os.exit(2) end
for _, course in ipairs(only and { COURSES[only] } or COURSES) do
  local faults, _, passes, run = save(course)
  local good = course.fault == nil
  course.requests = requests(run)
  local ok = next(faults) == nil and stored(run) == good and (run.w.error ~= nil) == not good
    and run.board.restarts == (good and course.restart and 1 or 0) and run.loads == run.board.restarts
  if not ok then failures = failures + 1 end
  if not ok or tabled then
    print(string.format("%s %s, not stopped: stored=%s restarts=%d error=%s %s", ok and "ok  " or "FAIL", course.name,
      tostring(stored(run)), run.board.restarts, tostring(run.w.error), tostring(faults.text or "")))
  end
  for _, kind in ipairs(tabled and { "answer", "hand-over", "reply", "job" } or { "answer", "hand-over", "reply" }) do
    for _, lost in ipairs({ false, true }) do
      local row, stops, first, sample = {}, 0, nil, nil
      for index, p in ipairs(passes) do
        for at = 1, p.kind == kind and p.n or 0, lost and 5 or 1 do
          local found, hit = {}, nil
          if (index + at) % parts == part then
            found, hit = save(course, { pass = index, at = at }, lost)
            if not hit then break end
            stops = stops + 1
          end
          for name in pairs(found) do row[name] = (row[name] or 0) + 1 end
          if next(found) then first, sample = first or index .. ":" .. at, sample or found.text end
        end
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
