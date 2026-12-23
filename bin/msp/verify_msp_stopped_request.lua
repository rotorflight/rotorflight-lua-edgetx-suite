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

local requests = {
  { name = "one byte", command = 210, payload = { 130 } },
  { name = "several frames", command = 202, payload = { 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 } },
}
for _, version in ipairs({ 2, 3 }) do
  for _, request in ipairs(requests) do
    local label = "version " .. version .. ", " .. request.name
    local whole = new("crsf")
    whole.setProtocolVersion(version)
    sent = {}
    whole.sendRequest(request.command, request.payload, { write = true })
    flush(whole)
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
check(stops > 100, "the stops were reached")

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("%d checks passed, %d stops", checks, stops))
