-- A save on Modes holds the flight controller's block against arming around its writes, and takes it back however it ends.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_arming_block.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("arming block of a Modes save")

local STATUS, RANGE, BLOCK = 101, 35, 99
local PAGE = "setup_controls_modes_page"
local WRITES = { [BLOCK] = true, [RANGE] = true, [EEPROM] = true }

-- The flight controller as it was measured: it arms where the switch stands in a range of ARM, unless it is blocked, or was
-- blocked while ARM was on. It works that out in its own pass, behind the messages, and not as a range comes in.
local board
local function on()
  for _, r in pairs(board.ranges) do
    if r.id == 0 and r.start < r.stop and board.switch >= r.start and board.switch < r.stop then return true end
  end
  return false
end
local function boardPass()
  if not on() then board.latch, board.armed = false, false
  elseif board.blocked then board.latch = true
  elseif not board.latch and not board.armed then board.armed, board.armings = true, board.armings + 1 end
end
local function us(byte) return 1500 + 5 * (byte < 128 and byte or byte - 256) end

-- Modes up, slot 1 a range of ARM without the switch, slot 2 one of another mode; the switch at 2012.
local function ready(withoutId)
  board = { ranges = {}, switch = 2012, blocked = false, latch = false, armed = false, armings = 0, disarms = 0, lost = {}, deaf = {} }
  newWorld(withoutId == true, function(replies)
    local ranges, extra = {}, { 20 }
    for slot = 1, 20 do
      local id, a, b = 0, 136, 136
      if slot == 1 then a, b = 216, 236 elseif slot == 2 then id, a, b = 1, 216, 236 end
      for _, v in ipairs({ id, 0, a, b }) do ranges[#ranges + 1] = v end
      for _, v in ipairs({ id, 0, 0 }) do extra[#extra + 1] = v end
      board.ranges[slot] = { id = id, start = us(a), stop = us(b) }
    end
    replies[34], replies[238] = ranges, extra
  end)
  local reply, push, drop = FC.dynamicReply, Stubs.pushFrame, false
  FC.dynamicReply = function(cmd, data)
    local out = reply(cmd, data)
    if cmd == BLOCK and not board.deaf[cmd] then
      board.own = data[1] == 1
      board.blocked = board.own or board.cable == true -- one bit for each connection, and one flag for all (msp.c)
      if data[1] == 1 and board.armed then board.disarms = board.disarms + 1 end
    elseif cmd == RANGE and not board.deaf[cmd] then
      board.ranges[data[1] + 1] = { id = data[2], start = us(data[4]), stop = us(data[5]) }
    elseif cmd == STATUS then
      out = { table.unpack(FC.replies[STATUS]) }
      out[7] = board.armed and 1 or 0
      out[20], out[21] = board.blocked and 1 or 0, board.latch and 4 or 0
    end
    -- Taken, and the answer to it is lost.
    drop = (board.lost[cmd] or 0) > 0
    if drop then board.lost[cmd] = board.lost[cmd] - 1 end
    return out
  end
  Stubs.pushFrame = function(frameType, data)
    if frameType == 0x7B and drop then return end
    return push(frameType, data)
  end
  w.watchLink = boardPass
  reopenPage(PAGE, true)
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Modes read did not finish")
  local ui = assert(find(w.page.onSave, "ui"))
  for i = 1, 2 do
    ui.modeRanges[i].range = { start = 1950, ["end"] = 2050 }
    ui.dirtySlots[i] = true
  end
  ui.dirty = true
  return w.cycle
end
local function shared() return _G.rfsuite.tasks.savePipeline end
local function ended() return shared().run == nil end
-- Never armed by the save, not blocked behind it, and able to arm once the switch has been at OFF.
local function free(label)
  check(board.armings == 0, label .. ": the save did not arm")
  check(board.blocked == false, label .. ": the block is taken back")
  board.switch = 988; run(3); check(not board.armed, label .. ": OFF"); board.switch = 2012; run(3)
  local stored = board.ranges[1].start == 1950
  check(board.armed == stored, label .. ": the switch arms as the ranges have it")
end
local function told(result) return result and result.stillBlocked end

do
  local from = ready()
  save()
  local result = outcome()
  check(result and result.saved and result.status == "done" and not told(result), "stored: said so")
  check(got("A", from, WRITES) == "99 35 35 250 99", "stored: the order on the wire", got("A", from, WRITES))
  local seen, last = nil, nil
  for _, e in ipairs(w.log) do
    if e.at > from and WRITES[e.cmd] then
      if e.cmd == RANGE then check(last == STATUS, "stored: a range goes out right behind a look at the block") end
      if e.cmd == BLOCK then seen = (seen or "") .. e.bytes[1] end
    end
    if e.at > from then last = e.cmd end
  end
  check(seen == "10", "stored: blocked, then released", seen)
  check(board.latch and not board.armed, "stored: the switch at ON is held")
  free("stored")
end
do
  -- The flight controller is armed, and the radio does not know yet: 99 would disarm it.
  local from = ready()
  board.ranges[1] = { id = 0, start = 1950, stop = 2050 }; boardPass(); board.armings = 0
  save()
  local result = outcome()
  check(result and result.reason == "armed" and not result.sentAny, "armed: refused", result and result.reason)
  check(got("A", from, WRITES) == "" and board.disarms == 0 and board.armed, "armed: nothing is sent, and it stays armed", got("A", from, WRITES))
end
do
  -- The block is acknowledged and does not stand.
  local from = ready()
  board.deaf[BLOCK] = true
  save()
  local result = outcome()
  check(result and result.reason == "arming_block" and not result.sentAny, "no block: refused", result and result.reason)
  check(not string.find(got("A", from, WRITES), "35", 1, true), "no block: no range is written", got("A", from, WRITES))
  check(not Pipeline().offersRestart(result), "no block: no restart is offered for values that were not changed")
end
for _, case in ipairs({ { "every answer to the block", BLOCK, 9 }, { "the answer to the commit", EEPROM, 9 } }) do
  local from = ready()
  board.lost[case[2]] = case[3]
  save()
  local result = outcome()
  check(result and not result.saved and not told(result), case[1] .. " lost: not saved, and nothing left to say of the block")
  check(string.find(got("A", from, WRITES), " 99$") ~= nil, case[1] .. " lost: released at the end", got("A", from, WRITES))
  free(case[1] .. " lost")
end
do
  -- One lost answer to the block is made good: it is set again behind a new look, and what that look sees is our own.
  local from = ready()
  board.lost[BLOCK] = 1
  save()
  local result = outcome()
  check(result and result.saved and not told(result) and got("A", from, WRITES) == "99 99 35 35 250 99", "the answer to the block lost once: set again and saved", got("A", from, WRITES))
  free("the answer to the block lost once")
end
do
  -- The second attempt never goes out: what the first one has set is taken back all the same.
  local from = ready()
  board.lost[BLOCK] = 1
  local add, tries = w.queue.add, 0
  w.queue.add = function(self, msg, inFront)
    if msg.command == BLOCK and msg.payload[1] == 1 then
      tries = tries + 1
      if tries == 2 then msg.sendIf = function() return false end end
    end
    return add(self, msg, inFront)
  end
  save()
  local result = outcome()
  check(tries == 2 and result and not result.saved and not told(result), "the block's second attempt withheld: not saved")
  free("the block's second attempt withheld")
end
do
  -- One lost answer to a range is asked for again, as on every page.
  local from = ready()
  board.lost[RANGE] = 1
  save()
  local result = outcome()
  check(result and result.saved and got("A", from, WRITES) == "99 35 35 35 250 99", "the answer to a range lost once: sent again and saved", got("A", from, WRITES))
  free("the answer to a range lost once")
end
do
  -- Behind a block whose answer was lost, the next save clears up what may still answer first, then asks whether the flight
  -- controller is disarmed, and sets the block right behind that: here the pilot arms while it clears up.
  local from = ready()
  board.lost[BLOCK] = 4
  save()
  local result = outcome()
  check(result and not result.saved, "the block's answers lost: not saved (control)")
  Pipeline().dismiss()
  local add, asked = w.queue.add, false
  w.queue.add = function(self, msg, inFront)
    if msg.client == "save:setup_controls_modes" and msg.command ~= UID and not asked then
      asked = true
      check(msg.command ~= STATUS and msg.command ~= BLOCK, "the next save: cleared up first", msg.command)
      board.ranges[1] = { id = 0, start = 1950, stop = 2050 }; board.latch, board.armed, board.armings = false, true, 0
    end
    return add(self, msg, inFront)
  end
  from = w.cycle
  save()
  result = outcome()
  w.queue.add = add
  check(asked and result and result.reason == "armed" and board.disarms == 0 and got("A", from, WRITES) == "", "armed meanwhile: the block is not sent",
    result and result.reason)
end
for _, case in ipairs({ { BLOCK, 1 }, { BLOCK, 3 }, { RANGE, 1 }, { RANGE, 3 } }) do
  -- The radio stalls between the answer and the write behind it, so that the answer is too old when the block, or the first
  -- range, could go out. It does not, and the question is asked anew, twice at most.
  local command, times = case[1], case[2]
  local from = ready()
  local label = string.format("%d on an answer that was too old, %d times", command, times)
  local add, holding, given = w.queue.add, times, 0
  w.queue.add = function(self, msg, inFront)
    if msg.command == command and msg.payload[1] ~= (command == BLOCK and 0 or 1) then
      local ask = msg.sendIf
      msg.sendIf = function(m)
        if holding > 0 and ask(m) then
          holding = holding - 1
          for _ = 1, command == BLOCK and 25 or 35 do Stubs.tick() end
          if ask(m) then given = given + 1 end
        end
        return ask(m)
      end
    end
    return add(self, msg, inFront)
  end
  save()
  local result = outcome()
  check(holding == 0 and given == 0, label .. ": it does not go out", given)
  if times == 1 then
    check(result and result.saved and not told(result) and got("A", from, WRITES) == "99 35 35 250 99", label .. ": asked anew and saved", got("A", from, WRITES))
  else
    check(result and not result.saved and not result.sentAny and not told(result)
      and got("A", from, WRITES) == (command == BLOCK and "" or "99 99"), label .. ": nothing is written", got("A", from, WRITES))
    check(result and result.reason == "fc_unanswered", label .. ": the notice says why", result and result.reason)
  end
end
do
  -- A range goes out in two parts. The radio stalls behind the first, so that the answer is too old for the second: the flight
  -- controller takes nothing of it, and the range goes out whole behind a new look.
  local from = ready()
  local push, held, stalled = Stubs.pushFrame, {}, 0
  Stubs.pushFrame = function(frameType, data) -- each answer 0.2 s late, or both parts go out in one pass
    if frameType == 0x7B then held[#held + 1] = { at = w.cycle + 2, data = data } return end
    return push(frameType, data)
  end
  w.watchLink = function()
    while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
    local msg = w.queue.currentMessage
    if stalled == 0 and msg and msg.command == RANGE and msg.__sendStarted and w.queue.common.txPending() then
      stalled = 1
      for _ = 1, 35 do Stubs.tick() end
    end
    boardPass()
  end
  save()
  local result = outcome()
  Stubs.pushFrame = push
  check(stalled == 1, "a range half sent: the radio stalls behind the first part (control)", stalled)
  check(result and result.saved and not told(result) and got("A", from, WRITES) == "99 35 35 250 99", "a range half sent: asked anew and saved", got("A", from, WRITES))
  w.watchLink = boardPass
  free("a range half sent")
end
do
  -- EdgeTX's simulator without a flight controller: every message is answered in the pass it is due, with its simulatorResponse.
  ready()
  w.queue.isSimulator = true
  save()
  local result = outcome()
  check(result and result.saved and not told(result), "EdgeTX's simulator: saved", result and result.reason)
end
do
  -- The first answer to "disarmed?" is lost: asked anew, as the one to a question sent again would be too old.
  local from = ready()
  board.lost[STATUS] = 1
  save()
  local result = outcome()
  check(result and result.saved and not told(result) and got("A", from, WRITES) == "99 35 35 250 99", "the first look lost: saved", got("A", from, WRITES))
  free("the first look lost")
end
do
  -- Each answer to "disarmed?" takes 2.5 s: given up behind the third, before anything has gone out, and the notice says why.
  local from = ready()
  local push, reply, add = Stubs.pushFrame, FC.dynamicReply, w.queue.add
  local asked, slow, held = 0, false, {}
  w.queue.add = function(self, msg, inFront)
    if msg.client == "save:setup_controls_modes" and msg.command == STATUS then asked = asked + 1; msg.timeout = 5 end
    return add(self, msg, inFront)
  end
  FC.dynamicReply = function(cmd, data)
    local mine = w.queue.currentMessage
    slow = cmd == STATUS and mine ~= nil and mine.client == "save:setup_controls_modes"
    return reply(cmd, data)
  end
  Stubs.pushFrame = function(frameType, data)
    if frameType == 0x7B and slow then held[#held + 1] = { at = w.cycle + 25, data = data } return end
    return push(frameType, data)
  end
  w.watchLink = function()
    while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
    boardPass()
  end
  save()
  local result = outcome()
  Stubs.pushFrame = push
  check(asked == 3 and result and not result.saved and not result.sentAny and not told(result) and got("A", from, WRITES) == "",
    "every look answered too late: nothing sent", asked .. " " .. got("A", from, WRITES))
  check(result and result.reason == "fc_unanswered", "every look answered too late: the notice says why", result and result.reason)
end
do
  -- A pass stopped by the instruction limit right behind the send of "disarmed?", before the queue has noted its time. The first
  -- answer takes 2.2 s and comes behind the second send; the pilot has armed meanwhile. The block would disarm the model.
  local from = ready()
  local common, push, reply = w.queue.common, Stubs.pushFrame, FC.dynamicReply
  local send, stopped, slow, held = common.sendRequest, false, false, {}
  local function mine()
    local msg = w.queue.currentMessage
    return msg and msg.client == "save:setup_controls_modes" and msg.command == STATUS
  end
  common.sendRequest = function(...)
    local ok = send(...)
    if mine() and not stopped then stopped = w.cycle; error("CPU limit", 0) end
    return ok
  end
  FC.dynamicReply = function(cmd, data)
    slow = cmd == STATUS and mine() and not held.done
    return reply(cmd, data)
  end
  Stubs.pushFrame = function(frameType, data)
    if frameType == 0x7B and slow then held[#held + 1] = { at = w.cycle + 22, data = data } return end
    return push(frameType, data)
  end
  w.watchLink = function()
    if stopped and w.cycle == stopped + 10 then board.ranges[1] = { id = 0, start = 1950, stop = 2050 } end
    while held[1] and held[1].at <= w.cycle do held.done = true; push(0x7B, table.remove(held, 1).data) end
    boardPass()
  end
  save()
  local progress
  for _ = 1, 600 do
    local ok, err = pcall(run, 1)
    if not ok and not string.find(tostring(err), "CPU limit", 1, true) then error(err, 0) end
    progress = Pipeline().hasOutcome() and Pipeline().getProgress() or nil
    if progress then break end
  end
  Stubs.pushFrame, common.sendRequest = push, send
  local result = progress and progress.result
  check(stopped and held.done and board.armings == 1, "stopped behind the question: armed before its answer (control)", tostring(stopped) .. " " .. board.armings)
  check(board.disarms == 0 and board.armed and got("A", from, WRITES) == "", "stopped behind the question: the block does not go out on the old answer", got("A", from, WRITES))
  check(result and result.reason == "armed", "stopped behind the question: asked anew and refused", result and result.reason)
end
for _, late in ipairs({ 10, 21, 30, 50 }) do
  -- From the save's first question behind the identity on, every answer comes late, in order, and the radio does not hear of an
  -- arming, as without the sensor for it. Whenever the pilot arms: the block goes out on no answer that is older than two
  -- seconds. An old one looks like that to a question asked since.
  local longest, sent = 0, 0
  for arm = 1, 200, 10 do
    local from = ready()
    local push, add = Stubs.pushFrame, w.queue.add
    local first, armedAt, held = nil, nil, {}
    w.queue.add = function(self, msg, inFront)
      if msg.client == "save:setup_controls_modes" and msg.command ~= 160 then first = first or w.cycle end
      return add(self, msg, inFront)
    end
    Stubs.pushFrame = function(frameType, data)
      if frameType == 0x7B and first then held[#held + 1] = { at = w.cycle + late, data = data } return end
      return push(frameType, data)
    end
    w.watchLink = function()
      if first and w.cycle == first + arm then board.ranges[1] = { id = 0, start = 1950, stop = 2050 } end
      while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
      boardPass()
      if board.armed and not armedAt then armedAt = w.cycle end
    end
    save()
    outcome()
    Stubs.pushFrame = push
    for _, e in ipairs(w.log) do
      if e.at > from and e.cmd == BLOCK and e.bytes[1] == 1 then
        sent = sent + 1
        if board.disarms > 0 then longest = math.max(longest, e.at - armedAt) end
        break
      end
    end
  end
  local label = string.format("answers %.1f s late, armed at any moment", late / 10)
  check((sent > 0) == (late <= 20), label .. ": the block goes out only where they are young enough", sent .. " of 20")
  check(longest <= 20, label .. ": no model that was armed for longer is disarmed", longest / 10 .. " s")
end
do
  -- The page was read before the flight controller had said who it is, and it says so right in front of the save's first message.
  local from = ready(true)
  local add, told = w.queue.add, false
  w.queue.add = function(self, msg, inFront)
    if msg.client == "save:setup_controls_modes" and not told then
      told = true
      local ask = msg.sendIf
      msg.sendIf = function(given) Msp().getState().link.id = "late" return ask(given) end
    end
    return add(self, msg, inFront)
  end
  save()
  local result = outcome()
  check(told and result and result.reason == "read_required" and got("A", from, WRITES) == "", "the id comes in front of the first message: read again first", result and tostring(result.reason) .. " " .. got("A", from, WRITES))
end
do
  -- The block never went out, as it was withheld at its send: nothing is owed, and nothing said of a block.
  local from = ready()
  local add, cleared = w.queue.add, false
  w.queue.add = function(self, msg, inFront)
    if msg.command == BLOCK and not cleared then
      cleared = true
      msg.sendIf = function() return false end
    end
    return add(self, msg, inFront)
  end
  save()
  local started = w.cycle
  local result = outcome()
  check(cleared and result and not result.saved and not told(result), "the block never sent: not saved, nothing said of a block")
  check(w.cycle - started < 60 and got("A", from, WRITES) == "", "the block never sent: ended at once", got("A", from, WRITES))
end
do
  -- What is queued meanwhile does not come between the answer and the block.
  local from = ready()
  local add = w.queue.add
  w.queue.add = function(self, msg, inFront)
    if msg.client == "save:setup_controls_modes" and msg.command == STATUS then
      add(self, msg, inFront)
      return add(self, { command = 1, payload = {}, client = "other", fresh = true })
    end
    return add(self, msg, inFront)
  end
  save()
  outcome()
  local before
  for i, e in ipairs(w.log) do
    if e.at > from and e.cmd == BLOCK then before = before or w.log[i - 1].cmd end
  end
  check(before == STATUS, "the block goes out right behind the look", before)
end
for _, cable in ipairs({ true, false }) do
  -- A block stands before the save: of a computer on a cable, or of the setup assistant that was cut off, on this connection.
  local label = cable and "a computer blocks" or "the setup assistant's block"
  local from = ready()
  board.cable, board.own, board.blocked = cable or nil, not cable, true
  save()
  local started = w.cycle
  local result = outcome()
  check(result and result.saved and told(result), label .. ": saved, and said that the model may stay blocked")
  check(w.cycle - started < 80, label .. ": it does not wait for it", w.cycle - started)
  check(board.armings == 0 and board.blocked and got("A", from, WRITES) == "99 35 35 250", label .. ": it is not taken back", got("A", from, WRITES))
  if cable then
    -- The one flag does not tell whose block it is, so the save's own stays as well: to the safe side, and the notice says so.
    board.cable, board.blocked = nil, board.own
    board.switch = 988; run(3); board.switch = 2012; run(3)
    check(board.blocked and not board.armed, label .. ": it lets go, and the model stays blocked as the notice has it")
    board.own, board.blocked = false, false -- the battery is reconnected
    free(label .. ", restarted")
  end
end
do
  -- No Continue while the release is owed: what it comes to would be told to nobody.
  local from = ready()
  save()
  assert(run(200, function() return string.find(got("A", from, WRITES), "250", 1, true) ~= nil end), "no commit went out")
  local offered = false
  for _ = 1, 40 do
    if shared().run and shared().run.release and (Pipeline().isDismissible() or Pipeline().dismiss()) then offered = true end
    pass()
  end
  check(not offered, "the release owed: no Continue")
end
do
  -- The first release does not arrive, the answer to the second is lost.
  local from = ready()
  local toBoard, n = Stubs.onPush, 0
  Stubs.onPush = function(frameType, p)
    if frameType == 0x7A or frameType == 0x7C then
      local current = w.queue.currentMessage
      if current and current.command == BLOCK and current.payload[1] == 0 then
        n = n + 1
        if n == 1 then return true end
        if n == 2 then board.lost[BLOCK] = 1 end
      end
    end
    return toBoard(frameType, p)
  end
  save()
  local result = outcome()
  check(result and result.saved and not told(result), "a release lost once: saved, nothing to say")
  check(n >= 2, "a release lost once: sent again", n)
  free("a release lost once")
end
do
  -- It never arrives: the save ends in time, says so, and the notice stands.
  local from = ready()
  local toBoard = Stubs.onPush
  Stubs.onPush = function(frameType, p)
    local current = w.queue.currentMessage
    if (frameType == 0x7A or frameType == 0x7C) and current and current.command == BLOCK and current.payload[1] == 0 then return true end
    return toBoard(frameType, p)
  end
  save()
  local result = outcome()
  check(result and result.saved and told(result), "never released: saved, and said to be blocked")
  check(shared().outcome and shared().outcome.clearAt == nil, "never released: the notice stands until it is read")
  Stubs.onPush = toBoard
  board.blocked = false -- the battery is reconnected
  free("never released, restarted")
end
for _, seconds in ipairs({ 4, 40 }) do
  -- The link goes behind the first range and comes back.
  local label = "link lost for " .. seconds .. " s"
  local from = ready()
  save()
  assert(run(200, function() return string.find(got("A", from, WRITES), "99 35", 1, true) ~= nil end), "no range went out")
  lose(seconds * PASSES_PER_SECOND)
  check(board.blocked and board.armings == 0, label .. ": blocked meanwhile")
  back("A")
  assert(run(600, ended), "the save did not end")
  local result = shared().outcome and shared().outcome.result or (shared().pending[ "setup_controls_modes" ] or {}).result
  check(result and not result.saved, label .. ": not saved")
  if seconds == 4 then check(not told(result), label .. ": nothing left to say"); free(label)
  else check(told(result) and board.blocked and board.armings == 0, label .. ": said to be blocked, and it did not arm") end
end
do
  -- The flight controller restarts in the middle: the block has gone, and no range is written without it.
  local from = ready()
  save()
  assert(run(200, function() return string.find(got("A", from, WRITES), "99 35", 1, true) ~= nil end), "no range went out")
  local ranges = got("A", from, { [RANGE] = true })
  board.blocked, board.ranges[1] = false, { id = 0, start = 1700, stop = 1800 }
  local result = outcome()
  check(result and not result.saved and result.reason == "arming_block", "restarted: refused", result and result.reason)
  check(got("A", from, { [RANGE] = true }) == ranges, "restarted: no further range")
  free("restarted")
end
do
  -- The same with answers that come late, each look's by a time of its own, and ARM in the range that is still to go out. An
  -- answer to an earlier look says that the block stands; the flight controller has restarted since and would arm as the range
  -- comes in. A range goes out at most three seconds behind the question, so no longer behind the restart either.
  local restarts, longest = 0, 0
  for _, late in ipairs({ { 0, 0, 45 }, { 0, 0, 60 }, { 0, 10, 60 }, { 0, 25, 0, 60 }, { 0, 35, 10, 60 } }) do
    for _, at in ipairs({ 1, 6, 28 }) do
      local from = ready()
      local ui = find(w.page.onSave, "ui")
      ui.modeRanges[1].id, ui.modeRanges[2].id = ui.modeRanges[2].id, ui.modeRanges[1].id
      board.ranges[1].id, board.ranges[2].id = 1, 0
      local push, reply = Stubs.pushFrame, FC.dynamicReply
      local n, look, held, first, gone = 0, false, {}, nil, nil
      FC.dynamicReply = function(cmd, data)
        local mine = w.queue.currentMessage
        look = cmd == STATUS and mine ~= nil and mine.client == "save:setup_controls_modes"
        if look then n = n + 1 end
        if cmd == RANGE then
          first = first or w.cycle
          if gone then longest = math.max(longest, w.cycle - gone) end
        end
        return reply(cmd, data)
      end
      Stubs.pushFrame = function(frameType, data)
        if frameType == 0x7B and (look or held[1]) then
          local before = held[#held] and held[#held].at or 0 -- in order: nothing overtakes an answer on its way
          held[#held + 1] = { at = math.max(before, w.cycle + (look and (late[n] or 60) or 0)), data = data }
          return
        end
        return push(frameType, data)
      end
      w.watchLink = function()
        if first and not gone and w.cycle >= first + at then
          gone = w.cycle
          board.blocked, board.own, board.latch = false, false, false
          board.ranges[1] = { id = 1, start = 1700, stop = 1800 }
        end
        while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
        boardPass()
      end
      save()
      outcome()
      Stubs.pushFrame = push
      if gone then restarts = restarts + 1 end
    end
  end
  check(restarts > 5, "restarted, late answers: it did restart between two ranges (control)", restarts)
  check(longest <= 30, "restarted, late answers: no range goes out longer than that behind the restart", longest / 10 .. " s")
end
for _, late in ipairs({ 0, 18 }) do
  -- Each look answered late, and one of them so late that it is asked anew: that is each range's own, however many went before.
  local from = ready()
  local ui = find(w.page.onSave, "ui")
  local push, reply = Stubs.pushFrame, FC.dynamicReply
  local n, look, held = 0, false, {}
  FC.dynamicReply = function(cmd, data)
    local mine = w.queue.currentMessage
    look = cmd == STATUS and mine ~= nil and mine.client == "save:setup_controls_modes"
    if look then n = n + 1 end
    return reply(cmd, data)
  end
  Stubs.pushFrame = function(frameType, data)
    if frameType == 0x7B and (look or held[1]) then
      local before = held[#held] and held[#held].at or 0
      held[#held + 1] = { at = math.max(before, w.cycle + (look and (n % 2 == 1 and 24 or late) or 0)), data = data }
      return
    end
    return push(frameType, data)
  end
  w.watchLink = function()
    while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
    boardPass()
  end
  save()
  local result = outcome()
  Stubs.pushFrame = push
  check(result and result.saved and not told(result) and got("A", from, WRITES) == "99 35 35 250 99",
    string.format("every other look 2.4 s late, the rest %.1f s: saved", late / 10), tostring(result and result.reason) .. " " .. n .. " " .. got("A", from, WRITES))
  free("every other look late")
end
for _, stands in ipairs({ true, false }) do
  -- The first answer to "disarmed?" is read in the last pass before the question is given up, and is too old by then. By the
  -- second one another tool's block has come, or gone. Whose it is goes by the answer the save's own goes out on.
  -- That is two seconds sharp, and whether the answer counts as too old then goes by the fraction the clock stands at. So the
  -- save is begun a pass later each time until it does, which shows in one look more.
  local label = "a block that " .. (stands and "came" or "went") .. " behind an answer that was too late"
  local met = false
  for later = 0, 19 do
    ready()
    run(later)
    local from = w.cycle
    board.cable, board.blocked = not stands or nil, not stands
    local push, reply = Stubs.pushFrame, FC.dynamicReply
    local n, look, held = 0, false, {}
    FC.dynamicReply = function(cmd, data)
      local mine = w.queue.currentMessage
      look = cmd == STATUS and mine ~= nil and mine.client == "save:setup_controls_modes"
      local out = reply(cmd, data)
      if look then
        n = n + 1
        if n == 1 then board.cable = stands or nil; board.blocked = stands end
      end
      return out
    end
    Stubs.pushFrame = function(frameType, data)
      if frameType == 0x7B and look and n == 1 then held[#held + 1] = { at = w.cycle + 19, data = data } return end
      return push(frameType, data)
    end
    w.watchLink = function()
      while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
      boardPass()
    end
    save()
    local result = outcome()
    Stubs.pushFrame = push
    if n > 3 then
      check(n > 1 and result and result.saved and (told(result) == true) == stands, label .. ": saved, and the notice fits", n .. " " .. tostring(told(result)))
      check(got("A", from, WRITES) == (stands and "99 35 35 250" or "99 35 35 250 99"), label .. ": taken back only where it was not there", got("A", from, WRITES))
      met = true
      break
    end
  end
  check(met, label .. ": one was too late (control)")
end
do
  -- A range does not arrive, and the flight controller restarts before it is sent again: the block has gone with it, and the
  -- range goes out only behind a new look at it.
  local from = ready()
  local toBoard, lost = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    local current = w.queue.currentMessage
    if not lost and (frameType == 0x7A or frameType == 0x7C) and current and current.command == RANGE then
      lost, board.blocked, board.latch = true, false, false
      return true
    end
    return toBoard(frameType, p)
  end
  save()
  local result = outcome()
  check(lost and board.armings == 0, "a range lost and a restart: the range sent again does not arm", board.armings)
  check(result and not result.saved and result.reason == "arming_block" and not told(result), "a range lost and a restart: refused", result and result.reason)
  check(got("A", from, { [RANGE] = true }) == "", "a range lost and a restart: no range without the block", got("A", from, WRITES))
  Stubs.onPush = toBoard
end
for _, way in ipairs({ "Back", "the tool closed", "the notice dismissed" }) do
  -- At every step of the save: the run goes on without its page.
  for at = 1, 40, 3 do
    local from = ready()
    save()
    run(at)
    if way == "Back" then hidden("leaveCurrentPage")(false)
    elseif way == "the tool closed" then w.full = false
    else Pipeline().dismiss() end
    assert(run(900, ended), way .. ": the save did not end")
    check(board.armings == 0 and not board.blocked, way .. " after " .. at .. " passes: not armed, not blocked", got("A", from, WRITES))
  end
end
do
  -- The page is left for the dashboard, which lets go of it: the block's module goes too, also from under a save that is still
  -- out, and keeps nothing else in the shared cache.
  ready()
  local root = _G.rfsuite
  local function kept(name) return root.modules[root.paths.core .. "/" .. name] ~= nil end
  local before = kept("tasks/msp/api/status.lua")
  save()
  run(4)
  check(kept("lib/settings_core/arming_block.lua"), "the module is there while its page saves (control)")
  hidden("leaveCurrentPage")(false)
  local gone = run(40, function() return not kept("lib/settings_core/arming_block.lua") end)
  check(gone and shared().run ~= nil, "left during the save: the module is let go while it is still out")
  assert(run(900, ended), "left during the save: it did not end")
  check(board.armings == 0 and not board.blocked, "left during the save: not armed, not blocked")
  check(not kept("lib/settings_core/arming_block.lua") and kept("tasks/msp/api/status.lua") == before, "left during the save: nothing of it stays")
end
do
  -- A second save while the first still owes its release has to wait: the block has one owner.
  local from = ready()
  save()
  assert(run(200, function() return string.find(got("A", from, WRITES), "250", 1, true) ~= nil end), "no commit went out")
  check(Pipeline().start({ pageId = "other", steps = { { command = 43, payload = {} } } }) == false, "a second save is refused until the release")
  outcome()
  free("a second save refused")
end
do
  -- What a running change may not send as a step, it may not send as a release either: the commit and the restart.
  ready()
  local function apply(back)
    local ok, why = Pipeline().startApply({ pageId = "other", steps = { { command = 43, payload = {}, release = { command = back, payload = {} } } } })
    return tostring(ok) .. " " .. tostring(why)
  end
  check(apply(EEPROM) == "false descriptor" and apply(68) == "false descriptor", "a commit or a restart as a release is refused", apply(EEPROM) .. ", " .. apply(68))
end
do
  -- A pass stopped by the instruction limit anywhere in the pipeline or the block.
  local stops, wrong = 0, ""
  for at = 1, 60000, 1777 do
    local from = ready()
    local hit = false
    local function stop()
      local source = debug.getinfo(2, "S").source
      if not string.find(source, "msp/save_pipeline.lua", 1, true) and not string.find(source, "settings_core/arming_block.lua", 1, true) then
        return debug.sethook(stop, "", 1)
      end
      debug.sethook()
      hit = true
      error("CPU limit", 0)
    end
    save()
    debug.sethook(stop, "", at)
    pcall(run, 60)
    debug.sethook()
    if hit then
      stops = stops + 1
      run(900, ended)
      if not ended() or board.armings > 0 or board.blocked then wrong = wrong .. " " .. at end
    end
  end
  check(stops > 15, "stopped passes", stops)
  check(wrong == "", "stopped passes: ended, not armed, not blocked", wrong)
end
do
  -- A save without a release is what it was.
  readyTrims()
  local from = w.cycle
  save()
  local result = outcome()
  check(result and result.saved and pageWriteBytes("A", from) == ORIGINAL_WRITES, "another page's save: the same bytes", pageWriteBytes("A", from))
  check(got("A", from, { [BLOCK] = true }) == "", "another page's save: no block")
end
finish()
