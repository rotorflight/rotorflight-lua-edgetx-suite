-- The Helicopter Setup wizard takes its overrides back one after another, each queued by the answer to the one
-- before. A pass stopped by the instruction limit anywhere in that may not end it half way. Offline, from the
-- repository root:
--
--   lua5.3 bin/wizard/verify_cleanup_stopped.lua [--table]
--
-- The real controller and the real MSP queue, against a board that answers at once. One answer is handled with
-- the pass stopped at an instruction, at every one in turn, the queueing of the next release included, and right
-- behind it. Then the queue goes on: nothing more happens, the link is lost, or the model is armed.
--
-- What has to hold after every one of these:
--   settled   nothing is counted as outstanding any more, so the page is not blocked;
--   released  every release has reached the board, or the page knows that the cleanup failed and owes it; the page
--             knows it in any case where the one that is stopped was not answered;
--   closed    leaving the page then ends, with the page closed or the failure shown.
--
-- Not swept: a stop in Queue:clear() itself, outside a handler.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local tabled = false
for i = 1, #(arg or {}) do
  if arg[i] == "--table" then tabled = true else
    io.stderr:write("usage: lua5.3 bin/wizard/verify_cleanup_stopped.lua [--table]\n")
    os.exit(2)
  end
end

local ROOT = "src/rfsuite/"
local PATHS = dofile(ROOT .. "lib/paths.lua")
local BASE = PATHS.core .. "/"
local ticks, armed = 100, false
function getTime() return ticks end
_G.rfsuite = { paths = PATHS, Log = { wanted = function() return true end, emitf = function() end } }
local runtime, queue = { armedReading = function() return armed, true end }, nil
local link, reply, got
-- The board the wizard was admitted to: connected, and it has said which one it is.
runtime.getState = function()
  return { queue = queue, link = link, values = { mcuId = link.id }, lastConnected = _G.rfsuite.session.fblConnected == true,
    lastArmed = armed, armedKnown = true }
end
runtime.linkNow = function() return link end
runtime.pageIdentity = function()
  return assert(loadfile(ROOT .. "tasks/msp/page_identity.lua"))().new(runtime, runtime.getState())
end
function loadScript(path)
  local relative = string.sub(path, #BASE + 1)
  if relative == "tasks/msp/runtime.lua" then return function() return runtime end end
  return loadfile(ROOT .. relative)
end
local function load(path) return assert(loadfile(ROOT .. path))() end
local Queue = load("tasks/msp/queue.lua")
local controllerChunk = assert(loadfile(ROOT .. "app/pages/helicopter_setup/controller.lua"))
local Transport = load("app/pages/helicopter_setup/transport.lua")
local H, L = load("app/pages/helicopter_setup/math.lua"), load("app/pages/helicopter_setup/labels.lua")

-- The instruction the next handler is stopped at (`at`), counted over that one call only.
local stop = nil
local function stoppable(fn)
  return function(...)
    local s = stop
    if not s or s.done then return fn(...) end
    s.done = true
    local n = 0
    debug.sethook(function()
      n = n + 1
      if n == s.at then s.hit = true debug.sethook() error("CPU limit", 0) end
    end, "", 1)
    fn(...)
    debug.sethook()
    -- The last one of the sweep: the handler has come through and the pass stops behind it.
    if not s.hit then s.hit, s.last = true, true error("CPU limit", 0) end
  end
end

local function boardLink() return { up = true, cleaned = true, id = "test-board" } end
local function newWorld(all)
  link, reply, got, armed, stop = boardLink(), nil, {}, false, nil
  _G.rfsuite.session = { fblConnected = true, mcu_id = "test-board", apiVersion = "12.10" }
  queue = Queue.new({
    sendRequest = function(command, payload)
      got[command .. ":" .. tostring(payload[1])] = true
      reply = command
      return true
    end,
    pollReply = function() local command = reply reply = nil return command, command and {} end,
  }, { linkNow = function() return link end })
  queue._simDetectDone = true
  local add = queue.add
  function queue:add(message)
    if message.client == "helicopter-cleanup" then
      message.processReply, message.errorHandler = stoppable(message.processReply), stoppable(message.errorHandler)
    end
    return add(self, message)
  end
  local w = controllerChunk().new(runtime, Transport, H, L)
  for _, name in ipairs({ "servo_override", "mixer_override", "motor_override", "arming_disable" }) do w.bus:load(name) end
  w.ready, w.locked, w.identity = true, true, "test-board"
  w.data.status = { servo_count = 4 }
  w.requestRebuild = function() end
  local wanted = {}
  if all then
    for i = 0, 7 do wanted[#wanted + 1] = w.bus.apis.servo_override.writeCommand .. ":" .. i end
    for i = 1, 4 do wanted[#wanted + 1] = w.bus.apis.mixer_override.writeCommand .. ":" .. i end
    for i = 0, 3 do wanted[#wanted + 1] = w.bus.apis.motor_override.writeCommand .. ":" .. i end
  else
    for _, i in ipairs({ 1, 2, 4 }) do
      w.holds["mixer" .. i] = { kind = "mixer", index = i }
      wanted[#wanted + 1] = w.bus.apis.mixer_override.writeCommand .. ":" .. i
    end
  end
  w:release(all)
  return w, wanted
end

-- One pass of the queue, as the runtime has it: the stop ends this pass and the next one runs.
local function pass()
  ticks = ticks + 10
  if armed then pcall(queue.clear, queue) return end
  if _G.rfsuite.session.fblConnected then pcall(queue.processQueue, queue, ticks / 100) end
end
local function passes(n) for _ = 1, n do pass() end end

local function lose()
  _G.rfsuite.session.fblConnected, reply = false, nil
  link = boardLink()
  local ok
  if queue.dropBefore then ok = pcall(queue.dropBefore, queue, link) else ok = pcall(queue.clear, queue) end
  -- The runtime sees the loss through on its next pass.
  if not ok and queue.dropBefore then pcall(queue.dropBefore, queue, link) end
end
local function back() _G.rfsuite.session.fblConnected = true end
local function arm() armed, reply = true, nil passes(3) end

-- The second name is the one this had before it was kept for each release.
local function pending(w)
  if w.cleanupLeft then return w:cleanupLeft() end
  return w.cleanupPending or 0
end

local ENDS = {
  answered = function() pass() end,
  unanswered = function() passes(60) end,
  ["link lost"] = function() lose() passes(3) back() end,
  ["model armed"] = function() arm() armed = false end,
}
local THEN = {
  ["goes on"] = function() end,
  ["link lost"] = function() lose() passes(3) back() end,
  ["model armed"] = function() arm() armed = false end,
}

-- One cell: answer number i of a release is handled with a stop at instruction `at`.
local function one(all, i, how, next, at)
  local w, wanted = newWorld(all)
  local count = 0
  -- Every release before this one is answered.
  local seen = {}
  for _ = 1, 400 do
    if queue.currentMessage and not seen[queue.currentMessage] then
      seen[queue.currentMessage] = true
      count = count + 1
    end
    if count == i and queue.retryCount == 1 then break end
    pass()
  end
  assert(count == i, "release " .. i .. " never went out")
  if how ~= "answered" then reply = nil end
  stop = { at = at }
  ENDS[how]()
  local s = stop
  THEN[next]()
  passes(1200)
  if not s.hit then return nil end
  local faults = {}
  if pending(w) ~= 0 then faults[#faults + 1] = "settled" end
  local missing = 0
  for _, key in ipairs(wanted) do if not got[key] then missing = missing + 1 end end
  if (missing > 0 or how == "unanswered") and not (w.cleanupFailed and w.needsRelease) then faults[#faults + 1] = "released" end
  w:close()
  for _ = 1, 400 do
    if not w.active or w.error then break end
    w.statusAt = ticks
    pcall(w.tick, w)
    pass()
  end
  if w.active and not w.error then faults[#faults + 1] = "closed" end
  return faults, s.last
end

local failures, cells = 0, 0
for _, kind in ipairs({ { "held", false, { 1, 2, 3 } }, { "all", true, { 1, 8, 16 } } }) do
  for _, i in ipairs(kind[3]) do
    for _, how in ipairs({ "answered", "unanswered", "link lost", "model armed" }) do
      for _, next in ipairs({ "goes on", "link lost", "model armed" }) do
        local row = { settled = 0, released = 0, closed = 0 }
        local at, first, last = 0, nil, false
        while not last do
          at = at + 1
          local faults, behind = one(kind[2], i, how, next, at)
          assert(faults, "the handler was not reached")
          assert(at < 5000, "the sweep does not end")
          last = behind
          for _, f in ipairs(faults) do row[f] = row[f] + 1 end
          if #faults > 0 then first = first or at end
        end
        cells = cells + at
        local name = string.format("%-4s release %2d of %2d, %-11s, then %-11s", kind[1], i, kind[2] and 16 or 3, how, next)
        local bad = row.settled + row.released + row.closed > 0
        if bad then failures = failures + 1 end
        if bad or tabled then
          print(string.format("%s %s: %3d stops, not settled %3d, not released %3d, not closed %3d%s", bad and "FAIL" or "ok  ",
            name, at, row.settled, row.released, row.closed, first and ("  (first at " .. first .. ")") or ""))
        end
      end
    end
  end
end
print(string.format("%d stops swept, %d of 72 courses red", cells, failures))
os.exit(failures == 0 and 0 or 1)
