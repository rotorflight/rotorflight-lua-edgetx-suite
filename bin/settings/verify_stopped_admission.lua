-- A read or a live override whose start is cut short by the instruction limit can be started again. Every start
-- keeps a mark that it is under way; a mark set before its request is on the queue would wait for good.
-- Offline, from the repository root:
--   lua5.3 bin/settings/verify_stopped_admission.lua
-- The real record modules, live override and in-flight setup; each start is stopped at every instruction in turn.
local ROOT = "src/rfsuite/"
local PATHS = dofile(ROOT .. "lib/paths.lua")
function getTime() return 100 end
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end
local function chunk(path) return assert(loadfile(ROOT .. path)) end

-- Runs `fn` and stops it at instruction `at`. True when the stop was reached.
local function stopAt(fn, at)
  local n, hit = 0, false
  pcall(function()
    debug.sethook(function()
      n = n + 1
      if n == at then hit = true debug.sethook() error("CPU limit", 0) end
    end, "", 1)
    fn()
    debug.sethook()
  end)
  debug.sethook()
  return hit
end

local function newSuite()
  _G.rfsuite = { paths = PATHS, session = {}, modules = {} }
  _G.rfsuite.require = function(path)
    if path == "lib/log.lua" then return { wanted = function() return false end } end
    if not _G.rfsuite.modules[path] then _G.rfsuite.modules[path] = chunk(path)() end
    return _G.rfsuite.modules[path]
  end
  _G.rfsuite.loadForVisit = function(path) return chunk(path)() end
end
function loadScript(path) return loadfile(ROOT .. string.sub(path, #PATHS.core + 2)) end

-- ─── The record modules: a second start queues the read the stopped one did not ─────────────────
for _, name in ipairs({ "record_reader" }) do
  local bad, stops, at = 0, 0, 1
  while true do
    newSuite()
    local Record = _G.rfsuite.require("lib/settings_core/" .. name .. ".lua")
    local queue = { count = 0 }
    function queue:add() self.count = self.count + 1 end
    function queue:holds() return true end
    local state = { queue = queue, lastConnected = true }
    local msp = { getState = function() return state end }
    _G.rfsuite.modules["tasks/msp/runtime.lua"] = msp
    local ui = { config = {}, runtime = { requestRebuild = function() end } }
    local function read()
      return Record.wakeup(ui, { key = "pid", pageId = "pid", reads = { { api = "pid_profile" } } })
    end
    if not stopAt(read, at) then break end
    stops = stops + 1
    read()
    if queue.count == 0 then bad = bad + 1 end
    at = at + 1
  end
  check(stops > 20, name .. ": the start was stopped")
  check(bad == 0, name .. ": " .. bad .. " of " .. stops .. " stops leave the page waiting for a read nobody asked")
end

-- ─── The live override: stopped while it asks who the board is, and while it takes the answer ───
local function newOverride()
  newSuite()
  local o = { sent = {}, probes = {}, asked = nil }
  local gate = { captureLiveIdentity = function() return {} end, pageIdentityCurrent = function() return true end }
  function gate.admitPageIdentity(_, ready, refused) o.asked = { ready = ready, refused = refused } return true end
  -- First the question whether the firmware lets an override end by itself, then the writes.
  function gate.queueSessionWrite(_, message)
    local to = message.completeOnErrorReplyAttempt and o.probes or o.sent
    to[#to + 1] = message
    return true
  end
  gate.queueSessionRelease = gate.queueSessionWrite
  _G.__rfsuite_msp_runtime_module = { pageIdentity = function() return gate end }
  o.override = chunk("app/pages/lib/live_override.lua")().new({ api = "mixer_override", inputs = { 1, 2, 3 }, on = 1, off = 0 })
  function o.enable() return o.override:enable({}, function() return true end) end
  -- What the queue answers, each question that still wants to go out.
  function o.answer()
    for i = 1, #o.probes do
      local probe = o.probes[i]
      if probe.sendIf() then probe.processReply({ __errorReply = true }) end
    end
  end
  -- The writes the queue would let out now.
  function o.open()
    local n = 0
    for _, m in ipairs(o.sent) do if m.sendIf() then n = n + 1 end end
    return n
  end
  return o
end
do
  local bad, stops, at = 0, 0, 1
  while true do
    local o = newOverride()
    if not stopAt(o.enable, at) then break end
    stops = stops + 1
    -- A question that reached the queue is answered; one that did not is asked by the next press.
    if o.asked and o.override.admission and o.override.admission.asked then o.asked.ready()
    else o.asked = nil; o.enable(); if o.asked then o.asked.ready() end end
    o.answer()
    if not o.override.active or o.open() < 3 then bad = bad + 1 end
    at = at + 1
  end
  check(stops > 20, "override: the start was stopped")
  check(bad == 0, "override: " .. bad .. " of " .. stops .. " stops keep it from being switched on")

  stops, at, bad = 0, 1, 0
  while true do
    local o = newOverride()
    o.enable()
    if not stopAt(o.asked.ready, at) then break end
    stops = stops + 1
    o.asked.ready() -- the queue hands a stopped answer in again
    o.answer()
    if not o.override.active or o.open() < 3 or #o.sent > 3 then bad = bad + 1 end
    at = at + 1
  end
  check(stops > 20, "override, who the board is: it was stopped")
  check(bad == 0, "override, who the board is: " .. bad .. " of " .. stops .. " stops keep it off, or send it twice")

  local half, stuck, again = 0, 0, 0
  stops, at = 0, 1
  while true do
    local o = newOverride()
    o.enable()
    o.asked.ready()
    local ready = o.answer
    if not stopAt(ready, at) then break end
    stops = stops + 1
    local on, open = o.override.active, o.open()
    if (on and open < 3) or (not on and open > 0) then half = half + 1 end
    ready() -- the queue hands a stopped answer in again
    if not o.override.active or o.open() < 3 then stuck = stuck + 1 end
    if on and #o.sent > 3 then again = again + 1 end
    at = at + 1
  end
  check(stops > 20, "override answer: it was stopped")
  check(half == 0, "override answer: " .. half .. " of " .. stops .. " stops show on without its writes, or write without on")
  check(stuck == 0, "override answer: " .. stuck .. " of " .. stops .. " stops keep it off for good")
  check(again == 0, "override answer: " .. again .. " of " .. stops .. " stops send it once more though it was on")
end

-- ─── The in-flight setup's read: a stopped start or step ends as a failure, never as waiting ─────
do
  local function newSetup()
    newSuite()
    local s = { queue = {}, message = nil }
    function s.queue:add(message) s.message = message end
    function s.queue:holds() return true end
    function s.queue:clear() s.message = nil end
    local link = { up = true, cleaned = true, id = "board-a" }
    local state = { queue = s.queue, link = link, values = { mcuId = link.id }, lastConnected = true, lastArmed = false }
    local Runtime = { getState = function() return state end }
    _G.__rfsuite_msp_runtime_module = Runtime
    _G.rfsuite.modules["tasks/msp/runtime.lua"] = Runtime
    _G.rfsuite.modules["lib/sensors.lua"] = { getValue = function() return 0 end }
    _G.rfsuite.session = { mcu_id = link.id, apiVersion = { 12, 0, 9 } }
    s.setup = _G.rfsuite.require("widgets/dashboard/inflight/fcsetup.lua")
    s.run = s.setup.newRun({})
    function s.begin() return s.setup.begin(s.run, {}) end
    function s.tick() return s.setup.tick(s.run, {}) end
    -- What the queue does with a waiting message: held back it is handed to its error handler.
    function s.waiting()
      if s.run.phase == s.setup.PHASE_ERROR then return true end
      return s.run.next ~= nil or (s.message ~= nil and s.message.sendIf() == true)
    end
    return s
  end
  local s = newSetup()
  check(s.begin() == true and s.waiting() and s.message ~= nil, "in-flight setup: a start that is not stopped waits for its answer")
  local bad, stops, at = 0, 0, 1
  while true do
    s = newSetup()
    if not stopAt(s.begin, at) then break end
    stops = stops + 1
    local begun = s.run.inStep ~= nil or s.run.phase ~= s.setup.PHASE_IDLE
    s.tick()
    -- Before its first mark nothing has begun, and the surface still holds the request.
    if (begun or at > 12) and not s.waiting() then bad = bad + 1 end
    at = at + 1
  end
  check(stops > 20, "in-flight setup: the start was stopped")
  check(bad == 0, "in-flight setup: " .. bad .. " of " .. stops .. " stops of the start wait for nothing")
  bad, stops, at = 0, 0, 1
  while true do
    s = newSetup()
    s.begin()
    s.message.processReply(s.message, { 0, 1, 2, 3, 4, 5, 6, 7 })
    s.message = nil
    s.tick()
    if not stopAt(s.tick, at) then break end
    stops = stops + 1
    s.tick()
    if not s.waiting() then bad = bad + 1 end
    at = at + 1
  end
  check(stops > 20, "in-flight setup: the next request was stopped")
  check(bad == 0, "in-flight setup: " .. bad .. " of " .. stops .. " stops of the next request wait for nothing")
end

print(string.format("stopped admissions: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
