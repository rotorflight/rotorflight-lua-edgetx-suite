-- Run from the repository root: lua5.3 bin/msp/verify_msp_stopped_request.lua
-- An instruction-limit stop can land on any instruction of a request being put together. What was
-- put together until then must never go out: padded to a full frame it is a valid request with
-- zeros where its payload should be. Drives the real framing engine, stopped at every instruction.
local failures, checks, stops = 0, 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if failures <= 10 then print("FAIL " .. label) end
  end
end

bit32 = {
  band = function(a, b) return a & b end,
  bor = function(a, b) return a | b end,
  bxor = function(a, b) return a ~ b end,
  lshift = function(a, n) return (a << n) & 0xFFFFFFFF end,
  rshift = function(a, n) return (a & 0xFFFFFFFF) >> n end,
  btest = function(a, b) return (a & b) ~= 0 end,
}

local sent = {}
local transport = {
  maxTxBufferSize = 8,
  maxRxBufferSize = 58,
  mspSend = function(payload)
    -- The status byte carries the running sequence and is not compared.
    sent[#sent + 1] = table.concat(payload, " ", 2)
    return true
  end,
  mspPoll = function() return nil end,
}
_G.rfsuite = { paths = { core = "/core" } }
function loadScript(path)
  if string.find(path, "transports", 1, true) then return function() return transport end end
  return loadfile("src/rfsuite/" .. string.sub(path, 7))
end
local module = assert(loadfile("src/rfsuite/tasks/msp/common.lua"))()
local new = type(module) == "table" and module.new or module

local function flush(common)
  local passes = 0
  while common.txPending() and passes < 20 do
    common.processTxQ()
    passes = passes + 1
  end
end

local whole = {
  { name = "one byte", command = 210, payload = { 130 } },
  { name = "several frames", command = 202, payload = { 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 } },
}
for _, version in ipairs({ 2, 3 }) do
  for _, request in ipairs(whole) do
    local label = "version " .. version .. ", " .. request.name
    local first = new("crsf")
    first.setProtocolVersion(version)
    sent = {}
    first.sendRequest(request.command, request.payload, { write = true })
    flush(first)
    local expected = table.concat(sent, " | ")
    check(#sent > 0, label .. ": the control goes out")

    for at = 1, 1000 do
      local common = new("crsf")
      common.setProtocolVersion(version)
      sent = {}
      local count, stopped = 0, false
      pcall(function()
        debug.sethook(function()
          count = count + 1
          if count == at then stopped = true debug.sethook() error("CPU limit", 0) end
        end, "", 1)
        common.sendRequest(request.command, request.payload, { write = true })
        debug.sethook()
      end)
      debug.sethook()
      if not stopped then break end
      stops = stops + 1
      flush(common)
      local early = table.concat(sent, " | ")
      check(early == "" or early == expected, label .. ": stop " .. at .. " sent " .. early)
      -- The next request goes out whole, whatever the stopped one left behind.
      sent = {}
      check(common.sendRequest(request.command, request.payload, { write = true }) == true, label .. ": stop " .. at .. " blocks the next request")
      flush(common)
      check(table.concat(sent, " | ") == expected, label .. ": the request after stop " .. at)
    end
  end
end
-- The real queue in front of it: a pass stopped anywhere while a request goes out leaves at most one of it on its way until its
-- reply window has passed. Two would bring two answers, and the second is taken for that of the next request of the command,
-- which can be the next servo or the next axis.
local Queue = assert(loadfile("src/rfsuite/tasks/msp/queue.lua"))()
local none, once, twice = 0, 0, 0
-- The request itself. Stopped behind the last part of it, the sender adds an empty part without a start mark, which the flight
-- controller drops.
local function requests()
  local n = 0
  for _, frame in ipairs(sent) do if string.find(frame, "[1-9]") then n = n + 1 end end
  return n
end
for at = 1, 4000 do
  local common = new("crsf")
  common.setProtocolVersion(2)
  local queue = Queue.new(common, { commandInterval = 0, interMessageDelay = 0, timeout = 2, maxRetries = 2 })
  sent = {}
  queue:add({ command = 174, payload = { 2 }, isWrite = false, maxRetries = 0, processReply = function() end })
  local stopped = false
  pcall(function()
    debug.sethook(function() stopped = true debug.sethook() error("CPU limit", 0) end, "", at)
    for pass = 1, 3 do queue:processQueue(pass / 10) end
    debug.sethook()
  end)
  debug.sethook()
  if not stopped then break end
  stops = stops + 1
  for pass = 4, 12 do queue:processQueue(pass / 10) end
  if requests() == 0 then none = none + 1 elseif requests() == 1 then once = once + 1 else twice = twice + 1 end
end
check(once > 100, "a stopped request went out once from most places (control)")
check(twice == 0, "a request is sent twice within its reply window, from " .. twice .. " of " .. none + once + twice .. " places")

check(stops > 100, "the stops were reached")

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("%d checks passed, %d stops", checks, stops))
