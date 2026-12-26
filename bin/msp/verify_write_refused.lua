-- What is told of an ESC page's write that did not come through: "refused" only where the flight controller has refused it each
-- time it was sent. One try without an answer may have been taken, and then the outcome is not known. On the real MSP queue and
-- the real gate in front of the write (tasks/msp/page_identity.lua). Offline, from the repository root:
--   lua5.3 bin/msp/verify_write_refused.lua
local checks, failures = 0, 0
local UID, WRITE = 160, 218

-- `stopAt`: the pass is stopped at this instruction of the whole way. Answers what was told, how often it was sent, whether the
-- stop was reached, and whether a write still counts as under way at the end, which holds the pilot's Reload back.
local function outcome(answers, stopAt)
  local id = "0123"
  local link = { id = id, up = true, cleaned = true }
  local visit = { link = link, readSerial = 1 }
  local state = { link = link, pageVisit = visit, values = { mcuId = id }, lastConnected = true, lastArmed = false, armedKnown = true }
  _G.rfsuite = { session = { mcu_id = id }, require = function() return nil end, paths = { core = "core" } }
  _G.loadScript = function() return nil end
  local now, reply, sends = 0, nil, 0
  local common = { txPending = function() return false end, processTxQ = function() end,
    sendRequest = function(command)
      if command == UID then reply = { UID, { 1 }, false } return true end
      sends = sends + 1
      reply = answers[sends] and { WRITE, {}, answers[sends] == "error" } or nil
      return true
    end,
    pollReply = function()
      if not reply then return end
      local r = reply
      reply = nil
      return r[1], r[2], r[3]
    end }
  state.queue = assert(loadfile("src/rfsuite/tasks/msp/queue.lua"))().new(common, { isSimulator = false, commandInterval = 0,
    interMessageDelay = 0, timeout = 0.3, maxRetries = 2, drainMaxPolls = 0, linkNow = function() return state.link end,
    linkFor = function() return link end, meantFor = function() return true end })
  local runtime = { getState = function() return state end, pageReadNeedsRefresh = function() return false end, otherBoardAnswered = function() end }
  local gate = assert(loadfile("src/rfsuite/tasks/msp/page_identity.lua"))().new(runtime, state, function()
    return { command = UID, parse = function() return { mcuId = id } end }
  end)
  local told
  assert(gate.queueVerifiedPageWrite({ visit = visit, link = link, id = id, readSerial = 1 }, { command = WRITE, payload = { 1 }, isWrite = true,
    processReply = function() told = "stored" end, errorHandler = function(_, reason) told = reason end }, function() return true end))
  local hit = false
  local function drive()
    for _ = 1, 60 do
      now = now + 0.1
      state.queue:processQueue(now)
      if told and not stopAt then break end
    end
    debug.sethook()
  end
  pcall(function()
    if stopAt then debug.sethook(function() debug.sethook() hit = true error("CPU limit", 0) end, "", stopAt) end
    drive()
  end)
  if hit then drive() end
  return told, sends, hit, state.pageWrite ~= nil
end

for _, case in ipairs({
  { { "error", "error", "error" }, "write_refused", "refused each time" },
  { { false, "error", "error" }, "write_unconfirmed", "the first try not answered, then refused" },
  { { "error", false, "error" }, "write_unconfirmed", "one try between not answered" },
  { { false, false, false }, "write_unconfirmed", "never answered" },
  { { false, "ok" }, "stored", "taken at the second try" },
}) do
  checks = checks + 1
  local told, sends = outcome(case[1])
  if told ~= case[2] or sends ~= #case[1] then
    failures = failures + 1
    print("FAIL " .. case[3] .. ": told " .. tostring(told) .. " after " .. tostring(sends) .. " tries")
  end
end
-- Stopped anywhere, the write is over in the end.
local held, stops, at = 0, 0, 0
repeat
  at = at + 1
  local _, _, hit, under = outcome({ "ok", "ok", "ok" }, at)
  if hit then stops = stops + 1 end
  if hit and under then held = held + 1 end
until not hit
checks = checks + 1
if held > 0 or stops < 500 then failures = failures + 1 print("FAIL stopped at " .. stops .. " places: still under way behind " .. held) end
print(string.format("write refused: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
