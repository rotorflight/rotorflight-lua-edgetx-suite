-- A save of several rows with the same command (the mode ranges, the adjustment slots, the swashplate's inputs): the answer to
-- a write names only its command. Where a row was sent twice, the second answer to it can still be on its way when a later row
-- is out, and must not pass for that one's: "saved" is said only with every row stored. On the real pipeline, queue and message
-- layer against a scripted board that answers in order. Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_rows.lua [--verbose]
bit32 = bit32 or { band = function(a, b) return a & b end, bor = function(a, b) return a | b end, bxor = function(a, b) return a ~ b end,
  lshift = function(a, n) return (a << n) & 0xFFFFFFFF end, rshift = function(a, n) return (a & 0xFFFFFFFF) >> n end,
  btest = function(a, b) return (a & b) ~= 0 end }
local ROW, EEPROM, ROWS = 35, 250, 5
local core, radio = "src/rfsuite/", "/SCRIPTS/RFSUITE/core/"
local clock, inbox, onRequest = 0, {}, nil
local transport = { maxTxBufferSize = 58, maxRxBufferSize = 58, mspSend = function(p) onRequest(p) return true end,
  mspPoll = function() if inbox[1] and inbox[1].at <= clock then return table.remove(inbox, 1).frame end end }
function getTime() return math.floor(clock * 100 + 0.5) end
function getRSSI() return 100 end
function getValue() return 0 end
system = { getVersion = function() return { simulation = false } end }
local log = { tagged = function() return function() end end, emit = function() end, emitf = function() end, wanted = function() return false end }
local state = {}
local runtime = dofile("bin/settings_core/page_record_rule.lua")
local stubs = {
  ["tasks/msp/transports/stub.lua"] = transport, ["lib/log.lua"] = log, ["tasks/events/runtime.lua"] = {},
  ["tasks/msp/protocols.lua"] = function() return "stub" end,
  ["lib/sensors.lua"] = { isSimulator = function() return false end, getValue = function() end },
}
function loadScript(path)
  local relative = string.sub(path, #radio + 1)
  if stubs[relative] then return function() return stubs[relative] end end
  return assert(loadfile(core .. relative))
end

-- One save after the other on one link. `board(command, row, nth, total)` for the nth request of a command, and the total-th of
-- the save, says what the board does with it: how much later than its turn it answers, or nil where the request is lost.
local function world()
  _G.rfsuite = { session = {}, diagnostics = {}, tasks = {}, paths = { core = "/SCRIPTS/RFSUITE/core" }, Log = log }
  assert(loadfile(core .. "lib/require.lua"))()
  clock, inbox = 0, {}
  local link = { up = true, cleaned = true }
  state = { link = link, lastConnected = true, lastArmed = false, armedKnown = true, values = {}, pageVisit = { link = link } }
  local w = { stored = {}, sent = {} }
  stubs["tasks/msp/runtime.lua"] = runtime({ getState = function() return state end, linkNow = function() return link end,
    pageLink = function() return link end, pageReadNeedsRefresh = function() return false end })
  local Queue = assert(loadfile(core .. "tasks/msp/queue.lua"))()
  state.queue = Queue.new(assert(assert(loadfile(core .. "tasks/msp/common.lua"))().new("stub")), { isSimulator = false, maxRetries = 5,
    commandInterval = 0.15, linkNow = function() return link end, linkFor = function() return link end, meantFor = function() return true end })
  local pipeline = assert(loadfile(core .. "tasks/msp/save_pipeline.lua"))()
  local seq, lastAt = 0, 0
  onRequest = function(p)
    if (p[1] & 0x10) == 0 then return end
    local command, first = p[3] | p[4] << 8, p[7]
    -- The save's question about the clock, which is not set here: answered in its turn, and none of the requests `board` is asked about.
    if command == 187 then
      lastAt = math.max(clock + 0.1, lastAt)
      inbox[#inbox + 1] = { at = lastAt, frame = { (seq & 15) | (2 << 5) | 0x10, 0, command, 0, 2, 0, 0, 0 } }
      seq = seq + 1
      return
    end
    w.sent[command] = (w.sent[command] or 0) + 1
    w.total = w.total + 1
    local delay = w.board(command, first, w.sent[command], w.total)
    if not delay then return end
    if command == ROW then w.stored[first + 1] = true elseif command == EEPROM then w.kept = true end
    lastAt = math.max(clock + 0.1, lastAt) + delay
    inbox[#inbox + 1] = { at = lastAt, frame = { (seq & 15) | (2 << 5) | 0x10, 0, command, 0, 0, 0 } }
    seq = seq + 1
  end
  function w.save(board)
    w.board, w.sent, w.stored, w.kept, w.total = board, {}, {}, false, 0
    local steps, result = {}, nil
    for row = 1, ROWS do steps[row] = { label = "row", command = ROW, payload = { row - 1, 1, 2, 3 } } end
    pipeline.dismiss()
    assert(pipeline.start({ pageId = "rows", steps = steps, reboot = false, onDone = function(r) result = r end }))
    for _ = 1, 9000 do
      clock = clock + 0.02
      pipeline.wakeup()
      state.queue:processQueue(clock)
      if result then break end
    end
    local all = true
    for row = 1, ROWS do all = all and w.stored[row] == true end
    return result and result.saved == true, all
  end
  return w
end
local verbose = arg and arg[1] == "--verbose"
local checks, failures = 0, 0
local function check(ok, label, got)
  checks = checks + 1
  if not ok then failures = failures + 1 print("FAIL " .. label .. (got ~= nil and ": " .. tostring(got) or "")) end
  if ok and verbose then print("ok   " .. label) end
end

do
  local w = world()
  local saved, all = w.save(function() return 0 end)
  check(saved and all and w.kept and w.total == ROWS + 1, "a plain save: every row once, and the EEPROM", w.total)
  saved, all = w.save(function(command, row) if command == ROW and row == 2 then return nil end return 0 end)
  check(not saved and not all and not w.kept, "a row that never arrives: not saved (control)")
  saved, all = w.save(function(command, row, nth) if command == ROW and nth == 3 then return nil end return 0 end)
  check(saved and all, "a row lost once is sent again and stored")
end

-- The first row's answer is held back until it has been sent again; its second answer lags `gap` behind; the third row is lost
-- the first time (or each time) it is sent.
for _, gap in ipairs({ 0, 1.0, 1.9, 2.1, 2.5, 4.0 }) do
  for _, always in ipairs({ false, true }) do
    local wrong, stored = 0, 0
    for hold = 0, 6, 0.1 do
      local w, lost = world(), false
      local saved, all = w.save(function(command, row, _, total)
        if command == ROW and row == 2 and (always or not lost) then lost = true return nil end
        return total == 1 and hold or total == 2 and gap or 0
      end)
      if saved and not all then wrong = wrong + 1 end
      if saved and all then stored = stored + 1 end
    end
    local label = string.format("second answer %.1f s behind, the third row lost %s", gap, always and "each time" or "once")
    check(wrong == 0, label .. ": never said to be saved without it", wrong .. " of 61")
    if always then check(stored == 0, label .. ": not saved") else check(stored > 40, label .. ": and mostly stored all the same", stored .. " of 61") end
  end
end

-- The late answer belongs to a save that was given up, and the pilot has pressed Save again.
for _, late in ipairs({ 0.5, 1.0, 2.0, 3.0, 5.0, 8.0 }) do
  local w = world()
  local saved = w.save(function(command) return command == ROW and 12 + late or 0 end)
  local again, all = w.save(function(command, row, nth) if command == ROW and nth == 1 then return nil end return 0 end)
  check(not saved and (not again or all), "an answer to the save before, " .. late .. " s late: the next save is not taken for stored by it")
end

print(string.format("save of several rows: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
