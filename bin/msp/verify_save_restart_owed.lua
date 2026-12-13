-- Drive the real save pipeline with a recorded MSP queue: a stored save that asked for a restart and
-- did not see one leaves that restart owed, so the next save of the same page on the same board
-- restarts the flight controller although nothing that needs a restart changed. A restart that is
-- seen -- a save's or Restart FC's -- settles it. A restart step that fails after the settings were
-- stored is reported as stored and offers Restart FC. Run from the repository root under lua5.3.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local CMD = { write1 = 201, eeprom = 250, reboot = 68, txinfo = 186, status = 101 }

local clock = 0
function getTime() return clock end

local queue = { entries = {} }
function queue:add(entry) self.entries[#self.entries + 1] = entry end
function queue:clear(client)
  for _, e in ipairs(self.entries) do
    if not e.cleared and not e.done and e.client == client then
      e.cleared = true
      if e.errorHandler then e.errorHandler(e, "cleared") end
    end
  end
end
local mspState = { queue = queue, lastArmed = false, lastConnected = true, values = { mcuId = "board-a" } }
local onconnectActive = false

local modules = {
  ["tasks/msp/runtime.lua"] = { getState = function() return mspState end },
  ["tasks/events/runtime.lua"] = {
    rerunOnconnect = function() end,
    isOnconnectActive = function() return onconnectActive end,
  },
  ["tasks/msp/api/eeprom_write.lua"] = { command = CMD.eeprom },
  ["tasks/msp/api/reboot.lua"] = {
    writeCommand = CMD.reboot,
    buildWritePayload = function() return { 0 } end,
  },
  ["tasks/msp/api/tx_info.lua"] = {
    command = CMD.txinfo,
    parse = function(buf) return { rtc_datetime_set = buf and buf[1] } end,
  },
  ["lib/log.lua"] = false,
  ["tasks/msp/api/status.lua"] = assert(loadfile("src/rfsuite/tasks/msp/api/status.lua"))(),
  ["lib/armed.lua"] = {
    isArmed = function() return false end,
    isUncertain = function() return false end,
  },
}

_G.rfsuite = { session = {}, paths = { core = "/SCRIPTS/RFSUITE/core" } }
function loadScript(path)
  local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
  local mod = modules[relative]
  assert(mod ~= nil, "unexpected module: " .. tostring(path))
  if mod == false then return nil end
  return function() return mod end
end

local Pipeline = assert(loadfile("src/rfsuite/tasks/msp/save_pipeline.lua"))()

local function last() return queue.entries[#queue.entries] end
local function ack(entry, bytes) entry.done = true; entry.processReply(entry, bytes or {}) end
local function countCommand(command)
  local n = 0
  for _, e in ipairs(queue.entries) do if e.command == command then n = n + 1 end end
  return n
end
local function statusReply()
  local b = {}
  for i = 1, 22 do b[i] = 0 end
  b[17] = 24
  return b
end

local function outcome()
  local p = Pipeline.getProgress()
  return p and p.terminal and p or nil, p and p.result or nil
end

-- A fresh world: no run, no outcome, nothing owed.
local function fresh()
  Pipeline.reset()
  queue.entries = {}
  mspState.lastArmed = false
  mspState.lastConnected = true
  mspState.values = { mcuId = "board-a" }
  onconnectActive = false
  clock = 0
end

-- Start a save of one write on `page`; `reboot` is what the page asks for. Returns whether the
-- run restarts the flight controller, as the pipeline decided at the start.
local function save(page, reboot)
  Pipeline.dismiss()
  local ok, why = Pipeline.start({
    pageId = page,
    steps = { { label = "W1", command = CMD.write1, payload = { 1 } } },
    reboot = reboot == true,
  })
  equal(ok, true, "start " .. tostring(page) .. " " .. tostring(why))
  return Pipeline.blocksNavigation()
end

-- The write and the EEPROM commit acknowledged: the settings are stored.
local function store()
  ack(last()); ack(last())
end

-- Store, and report whether the run then goes on to restart: its pre-flight clock read is what is on
-- the wire next (a save without a restart ends at the commit and queues nothing more).
local function storeRestarts()
  local before = #queue.entries
  store()
  return #queue.entries > before and last().command == CMD.txinfo
end

-- The rest of a restarting save: the pre-flight clock read, the reboot, the probe answer, the
-- connect steps and the verify read. `before` and `after` are the clock flag around the restart
-- (1 then 0: the board restarted; 1 then 1: it did not; 0 before: nothing can tell).
local function restart(before, after)
  equal(last().command, CMD.txinfo, "pre-flight read queued")
  ack(last(), { before })
  equal(last().command, CMD.reboot, "reboot queued")
  ack(last())
  clock = clock + 100
  Pipeline.wakeup()
  equal(last().command, CMD.txinfo, "probe queued")
  ack(last(), { after })
  Pipeline.wakeup()
  ack(last(), { 1 })                             -- the verify read
end

-- Drive a Restart FC from the notice to its end; the pre-flight answer, the FC's own disarmed
-- answer, the reboot and the probe.
local function restartFc(after)
  local ok, why = Pipeline.restartAfterFailure()
  equal(ok, true, "Restart FC started " .. tostring(why))
  ack(last(), { 1 })
  local e = last()
  if e.command == CMD.status then e.__sentAt = clock / 100; ack(e, statusReply()) end
  equal(last().command, CMD.reboot, "Restart FC: reboot queued")
  ack(last())
  clock = clock + 100
  Pipeline.wakeup()
  ack(last(), { after })
  Pipeline.wakeup()
  ack(last(), { 1 })
end

-- 1. A restart not seen (the clock flag still set after it): the settings are stored, the board may
--    still run the old start-up values. The next save of the same page restarts with no change.
fresh()
equal(save("swash", true), true, "1: a change that needs a restart restarts")
store()
restart(1, 1)
local p, r = outcome()
equal(p and p.status, "done", "1: done")
equal(r and r.rebootProven, false, "1: restart not seen")
equal(save("swash", false), true, "1: next save of the page, nothing changed: restarts again")
store()
restart(1, 0)
p, r = outcome()
equal(r and r.rebootProven, true, "1: this time the restart is seen")
equal(save("swash", false), false, "1: after a seen restart an unchanged save does not restart")

-- 2. Only that page and that board owe it.
fresh()
save("swash", true); store(); restart(1, 1)
equal(save("tail", false), false, "2: another page does not inherit the restart")
store()
mspState.values = { mcuId = "board-b" }
equal(save("swash", false), false, "2: another board does not inherit the restart")
store()
mspState.values = { mcuId = "board-a" }
equal(save("swash", false), true, "2: the board it was owed on, back on the link: restarts")
equal(storeRestarts(), true, "2: and the restart goes on the wire after the commit")
fresh()
save("swash", true); store(); restart(1, 1)
save("tail", false)
equal(storeRestarts(), false, "2: control: the other page's save ends at the commit")

-- 3. The debt is the pipeline's, not the page's: the page asks for no restart (as after a Reload or a
--    re-entry, where what it read equals what it writes), and nothing is held for the page.
fresh()
save("governor_general", true); store(); restart(1, 1)
Pipeline.dismiss()
equal(Pipeline.takeResult("governor_general"), nil, "3: nothing held for the page (the outcome was watched)")
equal(save("governor_general", false), true, "3: after a re-entry the unchanged save restarts")

-- 4. The restart step itself fails after the EEPROM write was acknowledged (the reboot is given up).
fresh()
save("tail", true); store()
ack(last(), { 1 })                               -- pre-flight
equal(last().command, CMD.reboot, "4: reboot queued")
last().done = true
last().errorHandler(last(), "max_retries")
p, r = outcome()
equal(p and p.status, "failed", "4: the restart step failed")
equal(r and r.saved, true, "4: the settings are stored")
equal(Pipeline.offersRestart(r), false, "4: not the unsaved-values offer")
equal(Pipeline.restartOwedAfterStore and Pipeline.restartOwedAfterStore(r), true,
  "4: the stored-but-not-restarted offer")
-- Restart FC from that notice settles it when the restart is seen.
restartFc(0)
p, r = outcome()
equal(r and r.restart, true, "4: Restart FC reported as the restart")
equal(r and r.rebootProven, true, "4: Restart FC seen")
equal(save("tail", false), false, "4: after Restart FC an unchanged save does not restart")

-- 5. Same failure, no Restart FC: the next save of the page restarts.
fresh()
save("tail", true); store()
ack(last(), { 1 })
last().done = true
last().errorHandler(last(), "max_retries")
equal(save("tail", false), true, "5: next unchanged save restarts")

-- 6. The board does not come back within the bound: nothing showed a restart, the debt stays.
fresh()
save("swash", true); store()
ack(last(), { 1 }); ack(last())                  -- pre-flight, reboot
clock = clock + 2200
Pipeline.wakeup()
p, r = outcome()
equal(p and p.status, "timeout", "6: the board did not come back")
equal(save("swash", false), true, "6: next unchanged save restarts")

-- 7. A restart seen, then the connect steps time out: the restart happened, nothing is owed.
fresh()
save("swash", true); store()
ack(last(), { 1 }); ack(last())
clock = clock + 100
Pipeline.wakeup()
onconnectActive = true
ack(last(), { 0 })
clock = clock + 1600
Pipeline.wakeup()
p, r = outcome()
equal(p and p.status, "timeout", "7: connect steps timed out")
equal(r and r.rebootProven, true, "7: the restart was seen")
onconnectActive = false
equal(save("swash", false), false, "7: nothing owed after a seen restart")

-- 8. A board whose clock flag was not set before the restart cannot show one. An answer after the
--    reboot is all it can give, so it settles the restart: a debt there could never be paid.
fresh()
save("governor_time", true); store()
restart(0, 0)
p, r = outcome()
equal(r and r.rebootProven, false, "8: nothing can prove the restart")
equal(save("governor_time", false), false, "8: an answered restart on such a board owes nothing")

-- 9. The notice was dismissed while the save ran (the page was left): the debt is kept all the same.
fresh()
save("swash", true); store()
equal(Pipeline.dismiss(), true, "9: dismissed once stored")
restart(1, 1)
equal(Pipeline.getProgress(), nil, "9: no notice on screen")
equal(save("swash", false), true, "9: the next unchanged save of the page restarts")

-- 10. A seen restart of any save settles every debt of that board.
fresh()
save("swash", true); store(); restart(1, 1)
save("tail", true); store(); restart(1, 1)
save("configuration", true); store(); restart(1, 0)
equal(save("swash", false), false, "10: swash settled by another page's seen restart")
store()
equal(save("tail", false), false, "10: tail settled too")

-- 12. The board had not identified itself at the save: nothing can be kept for a board nobody can
--     name (the stated limit), so the next save of the page does not restart.
fresh()
mspState.values = {}
save("swash", true); store(); restart(1, 1)
mspState.values = { mcuId = "board-a" }
equal(save("swash", false), false, "12: unidentified at the save: nothing owed (the limit)")

-- 13. Another board answers the probe while the first one is away: that says nothing about the first.
fresh()
save("swash", true); store()
ack(last(), { 1 }); ack(last())                  -- pre-flight, reboot
clock = clock + 100
Pipeline.wakeup()
mspState.values = { mcuId = "board-b" }          -- a different board on the link now
ack(last(), { 0 })                               -- it answers with its clock flag cleared
Pipeline.wakeup()
ack(last(), { 1 })
p, r = outcome()
equal(r and r.rebootProven, true, "13: the answer looked like a restart")
equal(save("swash", false), false, "13: the board that answered owes nothing")
store()
mspState.values = { mcuId = "board-a" }
equal(save("swash", false), true, "13: the board written to still owes its restart")

-- 14. A seen restart whose board has not identified itself again by the end (its MCU id read failed
--     after the reconnect): the answer cannot be attributed to this board, so the restart stays owed.
fresh()
save("swash", true); store()
ack(last(), { 1 }); ack(last())                  -- pre-flight, reboot
clock = clock + 100
Pipeline.wakeup()
mspState.values = {}                             -- the id is gone with the link and not read again
ack(last(), { 0 })
Pipeline.wakeup()
ack(last(), { 1 })
p, r = outcome()
equal(r and r.rebootProven, true, "14: the answer looked like a restart")
mspState.values = { mcuId = "board-a" }
equal(save("swash", false), true, "14: not attributable to this board: still owed")
store(); restart(1, 0)
equal(save("swash", false), false, "14: settled once this board is seen restarting")

-- 15. The pre-flight clock read got no answer: that says nothing about the board, so an answer after
--     the reboot with the flag still set does not settle the restart (only an answered "not set" does).
fresh()
save("governor_time", true); store()
equal(last().command, CMD.txinfo, "15: pre-flight read queued")
last().done = true
last().errorHandler(last(), "max_retries")       -- the pre-flight read is lost
equal(last().command, CMD.reboot, "15: reboot queued all the same")
ack(last())
clock = clock + 100
Pipeline.wakeup()
ack(last(), { 1 })                               -- the board answers, its flag still set
Pipeline.wakeup()
ack(last(), { 1 })
p, r = outcome()
equal(r and r.probeDegraded, true, "15: degraded")
equal(r and r.clockUnset, false, "15: but the clock was never read as unset")
equal(save("governor_time", false), true, "15: the restart stays owed")

-- 11. Control: a save that never asked for a restart leaves nothing owed.
fresh()
save("swash", false); store()
equal(save("swash", false), false, "11: no restart asked, none owed")

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
