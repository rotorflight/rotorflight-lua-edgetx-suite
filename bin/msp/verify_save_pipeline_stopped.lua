-- One stop at each instruction of the save pipeline over a whole save, as EdgeTX makes it at its
-- instruction limit, and the passes after it run on. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_save_pipeline_stopped.lua [another save_pipeline.lua]
--
-- The real pipeline and the real MSP queue run against a scripted flight controller. After every stop:
--   a  the run ends;
--   b  a notice, or the entry held for the page, says how;
--   c  the page's onDone has been called;
--   d  wakeup() raises nothing but the stop;
--   e  the flight controller is restarted once at most;
--   f  what is reported is true: "done" only with both values and the commit stored; "failed" of a save the
--      flight controller would have taken only where nothing was sent; a restart only and always after the
--      commit's own reply; one command at most is sent once more, and none after a stop in the ending;
--      nothing is stored on a flight controller that has restarted behind the writes.
-- Exit status: 0 green, 1 a failed check.
local PATH = (arg and arg[1]) or "src/rfsuite/tasks/msp/save_pipeline.lua"
local STOP = "CPU limit, put in by this test"
local newQueue = assert(loadfile("src/rfsuite/tasks/msp/queue.lua"))
local newPipeline = assert(loadfile(PATH))
local WRITE1, WRITE2, EEPROM, REBOOT, TX_INFO, STATUS, UID, READ1 = 78, 91, 250, 68, 187, 101, 160, 112
-- The questions nothing else asks (tasks/msp/runtime.lua, MARKERS), in front of a store that goes out again.
local MARKER = { [61] = true, [50] = true, [40] = true, [96] = true, [109] = true }
local uidReply = { 43, 0, 34, 0, 9, 81, 51, 52, 52, 56, 53, 49 }
local otherUid = { 44, 0, 34, 0, 9, 81, 51, 52, 52, 56, 53, 49 }
local statusReply = {}
for i = 1, 21 do statusReply[i] = 0 end
local apis = {}
for _, name in ipairs({ "eeprom_write", "reboot", "tx_info", "status", "uid" }) do
  local path = "tasks/msp/api/" .. name .. ".lua"
  apis[path] = assert(loadfile("src/rfsuite/" .. path))
end

local function newWorld(kind)
  local w = { time = 0, rtc = 1, silentUntil = 0, writes = {}, stored = {}, sends = 0, count = {},
    reboots = 0, clockWrites = 0, savedCalls = 0, callbacks = 0, completedCallbacks = 0, ordinary = {}, wakeErrors = 0,
    otherBoardCalls = {} }
  local reply, onconnectUntil
  local transport = {
    sendRequest = function(cmd, payload)
      w.sends = w.sends + 1
      w.count[cmd] = (w.count[cmd] or 0) + 1
      if kind.identity and (cmd == WRITE1 or cmd == WRITE2 or cmd == EEPROM) then
        if not w.uidAnswered or kind.status == "failed" then w.uncheckedWrite = true end
      end
      if w.time < w.silentUntil then return true end
      if w.restartsNext and cmd ~= WRITE2 then w.restartsNext, w.rtc, w.writes = nil, 0, {} end
      if cmd == REBOOT then
        w.reboots = w.reboots + 1
        w.rtc, w.silentUntil = 0, w.time + (kind.slowRestart and 1700 or 250)
        w.writes = { w.stored[1], w.stored[2] }
      else
        local buf = {}
        if cmd == WRITE1 then
          w.writes[1] = payload[1]
          if kind.readback == "lost" then return true end
        elseif cmd == READ1 then
          if kind.readback == "silent" then return true end
          buf = { kind.readback == "different" and 99 or w.writes[1] }
        elseif cmd == WRITE2 then
          if kind.silentWrite then return true end
          w.writes[2] = payload[1]
          -- It restarts behind its answer, and the link stays up.
          if kind.restarts then w.restartsNext = true end
        elseif cmd == EEPROM then
          if kind.refuses and w.count[EEPROM] == 1 then
            reply = { cmd, buf, true }
            return true
          end
          w.stored = { w.writes[1], w.writes[2] }
        elseif MARKER[cmd] then
          buf = {}
        elseif cmd == TX_INFO then
          if w.shared.run and w.shared.run.phase == "preflight" then w.askedBeforeRestart = true end
          -- The read before the restart goes unanswered, with the link up.
          if kind.silentPreflight and w.shared.run and w.shared.run.phase == "preflight" then return true end
          buf = { 0, w.rtc }
        elseif cmd == STATUS then
          if kind.readback then
            for i = 1, 27 do buf[i] = 0 end
            if kind.readback == "switched" or (kind.readback == "during" and w.count[WRITE1]) then
              buf[24] = 1
            end
          else
            buf = statusReply
          end
        elseif cmd == UID then
          if kind.identity == "silent" then return true end
          if kind.identity == "other" or (kind.identity == "swapped" and w.count[WRITE1]) then buf = otherUid
          elseif kind.identity ~= "empty" then buf = uidReply end
        else error("unexpected MSP command " .. tostring(cmd)) end
        reply = { cmd, buf, at = kind.slow and w.time + kind.slow }
      end
      return true
    end,
    pollReply = function()
      if not reply or reply.at and w.time < reply.at then return end
      local cmd, buf, refused = reply[1], reply[2], reply[3]
      reply = nil
      if cmd == EEPROM and not refused then w.commitAnswered = true end
      if cmd == UID and not refused then w.uidAnswered = true end
      return cmd, buf, refused
    end,
  }
  local function logf(_, _, fmt, ...)
    if string.find(fmt, " handler raised", 1, true) or string.find(fmt, "onDone failed", 1, true) then
      local err = select(select("#", ...), ...)
      if err ~= STOP then w.ordinary[#w.ordinary + 1] = string.format(fmt, ...) end
    end
  end
  local link = {}
  if kind.identity then link.id = apis["tasks/msp/api/uid.lua"]().parse(uidReply).mcuId end
  w.queue = newQueue().new(transport, { maxRetries = 1, interMessageDelay = 0.1, linkNow = function() return link end,
    isSimulator = kind.simulator,
    logf = function(level, fmt, ...) logf(nil, level, fmt, ...) end })
  local add = w.queue.add
  function w.queue:add(msg)
    w.lastAdded = msg
    if kind.simulator then
      msg.simulatorResponse = msg.command == UID and uidReply or {}
      local processReply = msg.processReply
      local answered = false
      msg.processReply = function(given, buf)
        -- Account for the simulated exchange once, even if its handler is run again after a stop.
        if not answered then
          answered = true
          local active = w.shared.run
          if active and not active.result and active.waitsFor == given then
            transport.sendRequest(given.command, given.payload)
            transport.pollReply()
          end
        end
        return processReply(given, buf)
      end
    end
    -- The commit's answer came at its last try: stopped in it, the queue has none left and gives it up.
    if kind.oneCommit and msg.command == EEPROM then msg.maxRetries = 0 end
    -- The same for the board's id.
    if msg.command == UID then
      w.asking = w.shared.run
      if kind.lastTry then msg.maxRetries = 0 end
    end
    if msg.command == EEPROM then
      local giveUp = msg.errorHandler
      msg.errorHandler = function(given, reason)
        local active = w.shared.run
        if active and active.waitsFor == given and given.buf then w.givenUp = true end
        return giveUp(given, reason)
      end
    end
    return add(self, msg)
  end
  local msp = { queue = w.queue, values = { mcuId = "board" }, lastConnected = true, link = link }
  -- The link goes for a second, and the same flight controller comes back. Nothing is sent in between, and what was
  -- queued before is dropped, again on the next pass where that was stopped (tasks/msp/runtime.lua).
  function w.loseLink()
    link, reply, msp.lastConnected = {}, nil, false
    msp.link = link
    w.downUntil, w.cleaning = w.time + 100, true
  end
  function w.arm() msp.lastArmed = true end
  function w.linkDown()
    if not w.downUntil then return false end
    if w.cleaning and pcall(w.queue.dropBefore, w.queue, link) then w.cleaning = false end
    if w.cleaning or w.time < w.downUntil then return true end
    w.downUntil, msp.lastConnected = nil, true
    return false
  end
  local answeredLinks = {}
  local modules = {
    ["tasks/msp/runtime.lua"] = dofile("bin/settings_core/page_record_rule.lua")({ getState = function() return msp end,
      pageLink = kind.identity and function() return link end or nil,
      linkNow = function() return link end,
      otherBoardAnswered = function(answeredLink, id)
        w.otherBoardCalls[#w.otherBoardCalls + 1] = { link = answeredLink, id = id }
        -- As the runtime: only the current link with its id is replaced, and the next pass drops what was queued on it.
        if answeredLink ~= link or link.id == nil or id == nil or id == link.id or answeredLinks[answeredLink] then
          return false
        end
        answeredLinks[answeredLink] = true
        w.loseLink()
        return true
      end }),
    ["tasks/events/runtime.lua"] = {
      -- Each run of the connect steps writes the clock (MSP_SET_RTC) to the flight controller once.
      rerunOnconnect = function()
        onconnectUntil = w.time + 30
        w.clockWrites = w.clockWrites + 1
      end,
      isOnconnectActive = function() return onconnectUntil ~= nil end,
    },
    ["lib/armed.lua"] = { isArmed = function() return false end, isUncertain = function() return false end },
    ["lib/log.lua"] = { emitf = logf },
  }
  -- What the page keeps in the session for its next open; a stored save drops it, so the next open reads the board.
  w.session = { kept = true }
  _G.rfsuite = { paths = { core = "src/rfsuite" }, require = function() return nil end, session = w.session }
  _G.getTime = function() return w.time end
  _G.loadScript = function(file)
    local path = string.sub(file, #"src/rfsuite/" + 1)
    return apis[path] or function() return modules[path] end
  end
  w.pipeline = newPipeline()
  w.shared = _G.rfsuite.tasks.savePipeline
  -- Observe the first verdict even if finish is stopped before either notice is written.
  local function watchFinish(fn, seen)
    if seen[fn] then return false end
    seen[fn] = true
    for i = 1, math.huge do
      local name, value = debug.getupvalue(fn, i)
      if not name then return false end
      if name == "finish" then
        debug.setupvalue(fn, i, function(status, extra)
          w.firstStatus = w.firstStatus or status
          return value(status, extra)
        end)
        return true
      end
      if type(value) == "function" and watchFinish(value, seen) then return true end
    end
  end
  assert(watchFinish(w.pipeline.wakeup, {}), "could not observe finish")
  w.advance = function()
    w.passStopped = nil
    w.time = w.time + 10
    if onconnectUntil and w.time >= onconnectUntil then
      w.rtc, onconnectUntil = 1, nil
    end
  end
  w.desc = { pageId = "page", reboot = kind.reboot, invalidateSessionKeys = { "kept" },
    modelSettingsSaved = kind.modelSettingsSaved, modelSettingsMissingId = kind.modelSettingsMissingId,
    radioSettingsResult = kind.radioSettingsResult,
    steps = kind.noSteps and {} or { { command = WRITE1, payload = { 11 } }, { command = WRITE2, payload = { 22 } } },
    onSaved = function() w.savedCalls = w.savedCalls + 1 end,
    onDone = function(result)
      w.callbacks = w.callbacks + 1
      w.callbackResult = result
      -- The page can see the outcome and ask for a redraw from inside its callback.
      local progress = w.pipeline.getProgress()
      assert(progress and progress.result == result, "callback has no outcome")
      assert(w.pipeline.hasOutcome() and w.pipeline.coversScreen() and w.pipeline.isActive(), "callback lost its notice")
      assert(not w.pipeline.blocksNavigation() and not w.pipeline.isDismissible(), "callback sees a running save")
      w.completedCallbacks = w.completedCallbacks + 1
    end,
  }
  if kind.profile then
    w.desc.profileCheck = { expected = 1, read = function()
      if kind.profile == "changed" or (kind.profile == "queued" and w.lastAdded and w.lastAdded.command == WRITE1) then
        return 2
      end
      return 1
    end }
  end
  if kind.readback then
    w.desc.profileCheck = { expected = 1, kind = "pid", live = function() return nil end }
    w.desc.steps = { { command = WRITE1, payload = { 11 }, readCommand = READ1 } }
  end
  return w
end

local function call(w, fn, ...)
  local ok, value = pcall(fn, ...)
  if ok or value == STOP then return ok, value end
  w.ordinary[#w.ordinary + 1] = value
  if fn == w.pipeline.wakeup then w.wakeErrors = w.wakeErrors + 1 end
  return false, value
end

-- When a kind of save loses its link or its queue.
local DROPS = {
  ["identity"] = function(w) return w.count[UID] ~= nil end,
  ["commit, armed"] = function(w) return w.stopped() and w.commitAnswered and not w.askedBeforeRestart end,
  ["commit, link"] = function(w) return w.stopped() and w.commitAnswered and not w.askedBeforeRestart end,
  ["first probe"] = function(w) return w.askedBeforeRestart end,
  ["restart"] = function(w) return w.shared.run ~= nil and w.shared.run.phase == "probe" end,
}

local function drive(w, kind)
  repeat
    w.advance()
    if not kind.queueFirst then call(w, w.pipeline.wakeup) end
    if w.drops and DROPS[w.drops](w) then
      if w.drops ~= "restart" and w.drops ~= "identity" then w.sentBefore = w.sends end
      if w.drops == "commit, armed" then
        -- The model arms: the runtime clears the queue twice on that pass and on every one after it.
        w.arm()
        call(w, w.queue.clear, w.queue)
        call(w, w.queue.clear, w.queue)
      else
        w.loseLink()
      end
      w.drops = nil
    end
    if not w.linkDown() then call(w, w.queue.processQueue, w.queue, w.time / 100) end
    if kind.queueFirst then call(w, w.pipeline.wakeup) end
    local outcome = w.shared.outcome
    if outcome and outcome ~= w.oldOutcome then w.outcome = outcome end
    local active = w.shared.run
    if not active then
      w.endedAt = w.endedAt or w.time
    elseif active.phaseStart and not active.result then
      if active.phase == "commit" and not w.commitStart then w.commitStart = active.phaseStart.at end
      local deadline = active.phaseStart.at + (active.phase == "onconnect" and 15 or 30)
      if active.phase == "probe" then deadline = active.probeDeadline end
      if deadline and w.time / 100 > deadline + 0.2 then w.overdue = true end
    end
  until (not w.shared.run and w.queue:isProcessed()) or w.time - w.started > 7000
end

local function entryPoint(kind, w)
  if kind.restore then return w.pipeline.restartAfterFailure end
  if kind.apply then return w.pipeline.startApply end
  return w.pipeline.start
end

local function run(kind, hook, count, stopped)
  local w = newWorld(kind)
  w.drops, w.stopped = kind.drops, stopped
  if kind.restore then
    w.started = w.time
    assert(w.pipeline.start(w.desc))
    drive(w, kind)
    assert(w.pipeline.offersRestart(w.shared.outcome and w.shared.outcome.result), "restart setup did not fail")
    w.sends, w.count, w.callbacks, w.callbackResult = 0, {}, 0, nil
    w.oldOutcome = w.shared.outcome
    w.firstStatus, w.outcome, w.endedAt, w.completedCallbacks = nil, nil, nil, 0
  end
  w.started = w.time
  local entry = entryPoint(kind, w)
  local args = kind.restore and nil or w.desc
  debug.sethook(hook, "", count)
  w.startedNormally = call(w, entry, args)
  w.published = w.shared.run ~= nil
  if kind.dismiss then
    -- Request dismissal before the writes, so even an early failure is reported on re-entry.
    local ok = call(w, w.pipeline.dismissWhenStored)
    if not ok then call(w, w.pipeline.dismissWhenStored) end
  end
  if w.published then drive(w, kind) end
  debug.sethook()
  local pending = w.shared.pending.page
  w.held = pending and pending.result
  if w.held then
    w.beforeClaim = w.callbacks
    local _, claimed = call(w, w.pipeline.takeResult, "page")
    w.claimed = claimed
    w.outcome = w.shared.outcome
  end
  return w
end

-- The FC answers reads for its active PID profile, including when a write's answer was lost.
-- The radio has no live profile sensor in these scenarios.
for _, case in ipairs({ "lost", "during", "switched", "different", "silent", "matching" }) do
  local w = run({ readback = case }, function() end, 1000000000, function() return false end)
  local result = assert(w.outcome and w.outcome.result, case .. ": no terminal outcome")
  local saved = case == "lost" or case == "matching"
  assert(result.saved == saved, case .. ": unexpected save result")
  assert((w.count[EEPROM] or 0) == (saved and 1 or 0), case .. ": EEPROM count")
  assert((w.count[WRITE1] or 0) == (case == "switched" and 0 or 1), case .. ": write count")
  assert((w.count[STATUS] or 0) == (case == "switched" and 1 or 2), case .. ": profile checks")
  assert((w.count[READ1] or 0) == ((case == "switched" or case == "during") and 0 or 1), case .. ": record read count")
  if not saved and case ~= "switched" then
    assert(result.status == "failed" and result.sentAny and w.pipeline.offersRestart(result), case .. ": restart notice")
  end
end
print("read-back: six profile and record cases passed")

-- The write's answer is lost and another flight controller answers behind the same receiver, with the same profile
-- and the same values. They are not this save's: nothing is stored there. The board itself still is asked and stored.
for _, case in ipairs({ "swapped", "known" }) do
  local w = run({ readback = "lost", identity = case }, function() end, 1000000000, function() return false end)
  local result = assert(w.outcome and w.outcome.result, case .. ": no terminal outcome")
  local saved = case == "known"
  assert((w.count[WRITE1] or 0) == 1, case .. ": the write goes out once")
  assert((w.count[EEPROM] or 0) == (saved and 1 or 0), case .. ": EEPROM count after a lost answer")
  assert(result.saved == saved and (saved or result.reason == "other_board"), case .. ": outcome after a lost answer")
end
print("read-back after a lost answer: only the board of the save is stored")

-- Every page's onSaved may add to what it keeps (a journal): it is called once, or twice where the stop fell
-- between its end and the note of it. Counted, for it is the one place where that is so.
local savedTwice = 0
local restartsLost = 0
local ACTING = { WRITE1, WRITE2, EEPROM, REBOOT }
local function untrue(kind, w, result)
  if not result or not w.published then return false end
  if not kind.restore and result.saved and w.savedCalls == 0 or w.savedCalls > 2 then return true end
  if w.savedCalls == 2 then savedTwice = savedTwice + 1 end
  -- Stored and ended: what the page kept from before the save is dropped, however the run ended -- with the restart,
  -- without it, or with the restart not confirmed.
  if not kind.restore and result.status == "done" and result.saved and w.session.kept ~= nil then return true end
  -- Stored, then dropped by the arming or with the link before the restart was asked for: told as stored, and
  -- nothing goes out, also when the flight controller is back.
  if w.sentBefore then
    return w.sends ~= w.sentBefore or w.reboots > 0 or result.status ~= "done" or not result.saved
      or result.rebootProven ~= nil
  end
  -- Stored, but the queue gave the commit up, as the handling of its answer was stopped: never a restart from there,
  -- whatever reason the queue has, for what was stopped with it is not known. The pilot is told to see to it.
  if w.givenUp and kind.reboot then
    restartsLost = restartsLost + 1
    return w.reboots > 0 or result.status ~= "done" or not result.saved or result.rebootProven ~= nil
  end
  -- The connect steps run once after the restart: no second clock write.
  if w.clockWrites > kind.clockWrites then return true end
  local restarts = kind.reboot or kind.restore
  if kind.restarts then
    -- Gone with the restart: never stored, and never called so.
    if (w.count[EEPROM] or 0) > 0 or w.reboots > 0 or result.saved or result.status ~= "failed" then return true end
  elseif result.status == "failed" then
    -- Only the silent write makes a save fail here; any other failure is one that never began.
    -- The questions about the clock and the identity may have been sent without any write reaching the flight controller.
    local sent = w.sends - (w.count[TX_INFO] or 0) - (kind.identity and (w.count[UID] or 0) or 0)
    if w.reboots > 0 or result.saved or (not kind.silentWrite and sent > 0) then return true end
  elseif kind.silentPreflight then
    -- Nobody answered for the board before the restart, so none is sent: stored, not confirmed.
    if w.reboots > 0 or result.status ~= "done" or not result.saved or result.rebootProven ~= nil then return true end
  elseif restarts and w.reboots ~= 1 then
    return true
  end
  -- A stopped reply leaves its message current, and the queue sends that one again. Nothing else goes out twice.
  local again = 0
  for _, cmd in ipairs(ACTING) do again = again + math.max(0, (w.count[cmd] or 0) - (kind.count[cmd] or 0)) end
  return again > (w.endingStopped and 0 or 1)
end

local function violations(kind, w)
  local result = w.outcome and w.outcome.result
  local a = w.shared.run ~= nil
  local b = (w.published or w.firstStatus) and not a and not result
  local c = result and not kind.restore and w.callbacks == 0
  local d = w.wakeErrors > 0
  local e = w.reboots > ((kind.reboot or kind.restore) and 1 or 0)
  local other = w.overdue or w.uncheckedWrite or #w.ordinary > w.wakeErrors
    or (result and w.callbacks > 0 and (w.completedCallbacks == 0 or w.callbacks > 2))
    or (w.sends == 0 and w.published
      and ((w.endedAt or w.time) - w.started > 300 or (result and result.status ~= "failed")))
    or (result and result.status == "done" and not kind.restore and not kind.apply and not kind.noSteps
      and (w.stored[1] ~= 11 or w.stored[2] ~= 22))
    or (kind.apply and ((w.count[EEPROM] or 0) > 0 or w.reboots > 0 or w.savedCalls > 0
      or (result and (result.saved or not result.applyOnly or w.pipeline.offersRestart(result)
        or (result.status == "done" and (not result.applied or w.writes[1] ~= 11 or w.writes[2] ~= 22))
        or (result.status ~= "done" and result.applied)))))
    or (result and w.firstStatus and result.status ~= w.firstStatus)
    or (result and w.callbackResult and result.status ~= w.callbackResult.status)
    or (result and (result.modelSettingsSaved ~= kind.modelSettingsSaved
      or result.modelSettingsMissingId ~= kind.modelSettingsMissingId or result.radioSettingsResult ~= kind.radioSettingsResult))
    or (result and result.modelSettingsMissingId and w.outcome.clearAt ~= nil)
    or (result and result.radioSettingsResult and result.radioSettingsResult ~= "saved" and w.outcome.clearAt ~= nil)
    or (result and result.radioSettingsResult == "saved" and result.saved and result.status == "done"
      and not result.reboot and w.outcome.clearAt == nil)
    or untrue(kind, w, result)
    or (w.held and (w.beforeClaim ~= 0 or w.shared.pending.page or w.claimed ~= w.held or w.callbacks ~= 1))
  return { a or false, b or false, c or false, d or false, e or false, other or false }
end

local function discover(exercise)
  local targets, instructions = {}, 0
  local function record()
    instructions = instructions + 1
    local site = debug.getinfo(2, "Sl")
    if site.source == "@" .. PATH then targets[#targets + 1] = { instructions, site.currentline } end
  end
  -- Asked the same way as in interrupt(), so that the instructions before a stop are the same ones.
  local site
  return exercise(record, 1, function() return site ~= nil end), targets
end

local function interrupt(exercise, target, label)
  local n, line = target[1], target[2]
  local site, endingStopped
  local function stop()
    debug.sethook()
    site = debug.getinfo(2, "Sl")
    local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
    local active = shared and shared.run
    endingStopped = active ~= nil and active.result ~= nil
    error(STOP, 0)
  end
  local world = exercise(stop, n, function() return site ~= nil end)
  assert(site and site.source == "@" .. PATH and site.currentline == line,
    string.format("%s instruction %d expected line %d, hit %s:%s", label, n, line,
      tostring(site and site.source), tostring(site and site.currentline)))
  world.endingStopped = endingStopped
  return world, line
end

local dismissedKind = { name = "dismissed", reboot = true, dismiss = true, status = "done" }
local kinds = {
  { name = "plain", status = "done" },
  { name = "reboot", reboot = true, status = "done" },
  { name = "unanswered", silentWrite = true, status = "failed" },
  -- Each answer takes 1.95 s, just inside what the queue waits for one.
  { name = "a slow link", slow = 195, status = "done" },
  { name = "restarted in front of the store", restarts = true, status = "failed" },
  { name = "reboot, restarted in front of the store", restarts = true, reboot = true, status = "failed" },
  { name = "restart after failure", silentWrite = true, restore = true, status = "done" },
  { name = "reboot, commit at its last try", reboot = true, oneCommit = true, status = "done" },
  { name = "reboot, commit refused before it is taken", reboot = true, refuses = true, status = "done" },
  { name = "reboot, armed as the commit is answered", reboot = true, drops = "commit, armed", status = "done" },
  { name = "reboot, link lost as the commit is answered", reboot = true, drops = "commit, link", status = "done" },
  { name = "reboot, link lost under the read before the restart", reboot = true, drops = "first probe", status = "done" },
  { name = "reboot, link lost with the restart", reboot = true, drops = "restart", queueFirst = true, status = "done" },
  { name = "reboot, the flight controller back after 17 s", reboot = true, slowRestart = true, status = "done" },
  { name = "reboot, the read before the restart not answered", reboot = true, silentPreflight = true, status = "done" },
  dismissedKind,
  { name = "identity matches", identity = "same", status = "done" },
  { name = "identity matches, simulator", identity = "same", simulator = true, status = "done" },
  -- Nothing to write (an unchanged page): the commit is the first write, and the id read counts against its bound.
  { name = "identity matches, nothing to write", identity = "same", noSteps = true, status = "done" },
  { name = "identity differs", identity = "other", status = "failed", reason = "other_board" },
  { name = "identity differs, answered at the last try", identity = "other", lastTry = true, status = "failed", reason = "other_board" },
  { name = "identity reply empty", identity = "empty", status = "failed", reason = "fc_unanswered" },
  { name = "identity unanswered", identity = "silent", status = "failed", reason = "fc_unanswered" },
  { name = "identity and profile match", identity = "same", profile = "same", status = "done" },
  { name = "identity matches, profile changed", identity = "same", profile = "changed", status = "failed", reason = "profile_changed" },
  { name = "identity matches, profile changed before send", identity = "same", profile = "queued", status = "failed", reason = "profile_changed" },
  { name = "identity dropped with the link", identity = "same", drops = "identity", status = "failed", step = "identity" },
  { name = "volatile apply, identity matches", identity = "same", apply = true, status = "done" },
  { name = "volatile apply, identity differs", identity = "other", apply = true, status = "failed", reason = "other_board" },
  { name = "volatile apply, partial and unconfirmed", silentWrite = true, apply = true, status = "failed" },
  { name = "model settings stored, FC unanswered", silentWrite = true, status = "failed", modelSettingsSaved = true },
  { name = "model settings skipped, FC stored", status = "done", modelSettingsMissingId = true },
  { name = "dismissed model settings warning", reboot = true, dismiss = true, status = "done", modelSettingsMissingId = true },
  { name = "radio settings stored, FC unanswered", silentWrite = true, status = "failed", radioSettingsResult = "saved" },
  { name = "radio settings refused, FC stored", status = "done", radioSettingsResult = "refused" },
  { name = "radio settings unconfirmed, FC stored", status = "done", radioSettingsResult = "unconfirmed" },
  { name = "both radio and FC stored", status = "done", radioSettingsResult = "saved" },
  { name = "dismissed radio settings warning", reboot = true, dismiss = true, status = "done", radioSettingsResult = "unconfirmed" },
}
local total, failing = 0, 0
local totals = { 0, 0, 0, 0, 0, 0 }
local firstBoundLost, boardReasonLost = 0, 0
local verbose = os.getenv("SAVE_STOP_DETAILS") ~= nil
local measuredAt = os.clock()
for _, kind in ipairs(kinds) do
  local function exercise(hook, count, stopped) return run(kind, hook, count, stopped) end
  local clean, targets = discover(exercise)
  local cleanResult = clean.shared.outcome and clean.shared.outcome.result
  kind.count, kind.clockWrites = clean.count, clean.clockWrites
  local cleanChecks = violations(kind, clean)
  assert(cleanResult and cleanResult.status == kind.status and clean.startedNormally, kind.name .. ": undisturbed verdict")
  if kind.identity then
    assert(clean.count[UID] and cleanResult.reason == kind.reason, kind.name .. ": undisturbed identity check")
    assert(kind.step == nil or cleanResult.step == kind.step,
      kind.name .. ": undisturbed failed step " .. tostring(cleanResult.step))
    if kind.identity == "other" then
      assert(#clean.otherBoardCalls == 1, kind.name .. ": undisturbed board change notification")
    end
    if kind.status == "failed" then
      assert(not clean.count[WRITE1] and not clean.count[EEPROM] and not cleanResult.sentAny,
        kind.name .. ": writes before identity confirmed")
    end
  end
  if kind.noSteps and not (clean.commitStart and clean.commitStart == clean.started / 100) then
    print(string.format("%s: commit bound starts at %s, the save at %s", kind.name, tostring(clean.commitStart),
      tostring(clean.started / 100)))
    firstBoundLost = firstBoundLost + 1
  end
  local cleanFails = 0
  for _, failed in ipairs(cleanChecks) do if failed then cleanFails = 1 end end
  if cleanFails > 0 then
    print(string.format("%s: FAILED without a stop, %s, %d restarts", kind.name, cleanResult.status, clean.reboots))
    failing = failing + 1
  end
  if (kind.reboot or kind.restore) and kind.drops ~= "first probe" and not kind.silentPreflight and not kind.restarts then
    assert(clean.reboots == 1 and cleanResult.rebootProven == true and cleanResult.rtcVerified == true,
      kind.name .. ": undisturbed restart was not verified")
  end
  assert(not kind.dismiss or clean.held, kind.name .. ": undisturbed save was not held")
  local counts = { 0, 0, 0, 0, 0, 0 }
  local scenarios = 0
  for _, target in ipairs(targets) do
    local world, line = interrupt(exercise, target, kind.name)
    local any = false
    -- Another board answered: once the run has noted it, it ends saying so and the runtime is told, however it was stopped.
    local ended = world.shared.outcome and world.shared.outcome.result
    local noted = world.asking and world.asking.otherBoard
    if kind.identity == "other" and (world.otherBoardCalls[1] or noted) and ended
      and (ended.status ~= "failed" or ended.reason ~= "other_board" or not world.otherBoardCalls[1]) then
      boardReasonLost = boardReasonLost + 1
      if verbose then print(kind.name, line, "board change reported, reason", tostring(ended.reason)) end
    end
    for i, bad in ipairs(violations(kind, world)) do
      if bad then
        counts[i], totals[i], any = counts[i] + 1, totals[i] + 1, true
        if verbose then
          local result = world.shared.outcome and world.shared.outcome.result
          print(kind.name, line, i, world.time - world.started, world.sends,
            world.firstStatus, result and result.status, world.callbacks, world.ordinary[1])
        end
      end
    end
    if any then scenarios = scenarios + 1 end
  end
  total, failing = total + #targets, failing + scenarios
  print(string.format("%s: %d stops, %d failed (a=%d b=%d c=%d d=%d e=%d f=%d)",
    kind.name, #targets, scenarios, table.unpack(counts)))
end

-- Stopped behind the hand-over of the first write, before the queue has noted its time, and the link goes then: the write may
-- have gone out, so the save must not be told as one that sent nothing.
do
  local kind = { name = "stopped behind the hand-over", status = "failed" }
  local w = newWorld(kind)
  w.started = w.time
  assert(w.pipeline.start(w.desc))
  local common = w.queue.common
  local send = common.sendRequest
  common.sendRequest = function(cmd, ...)
    local ok = send(cmd, ...)
    if cmd ~= WRITE1 then return ok end
    common.sendRequest = send
    error(STOP, 0)
  end
  for _ = 1, 50 do
    if w.count[WRITE1] then break end
    w.advance()
    call(w, w.pipeline.wakeup)
    call(w, w.queue.processQueue, w.queue, w.time / 100)
  end
  assert(w.count[WRITE1] == 1, "the first write was not handed over")
  w.loseLink()
  drive(w, kind)
  local result = w.shared.outcome and w.shared.outcome.result
  assert(result and result.status == "failed" and w.count[WRITE1] == 1, "stopped behind the hand-over: the save has not failed")
  total = total + 1
  if not result.sentAny then failing = failing + 1 print("stopped behind the hand-over: told as if nothing had been sent") end
end

-- The same stop in every pass: a radio at its limit stops each pass at the same place. Armed once the run is in a phase,
-- at each line the pipeline runs there, outside the helpers every way to the end goes through, and outside the lines of
-- wakeup() that every pass of that phase runs up to its bound (a radio stopped in one of those every time cannot end
-- anything, before this change either). The identity cases also include the lines of start() before a run exists.
-- The save ends within its bound, restarts once at most, and Save works again.
local source = {}
for l in io.lines(PATH) do source[#source + 1] = l end
local HELPERS = { changed = true, logf = true, nowSeconds = true, ensureDeps = true, finish = true,
  getQueue = true, whileCurrent = true }
local function functionAt(line)
  local text = source[line] or ""
  return string.match(text, "function%s+([%w_%.:]+)") or string.match(text, "([%w_%.]+)%s*=%s*function") or "?"
end
local function phaseOf(w) local active = w and w.shared.run return active and not active.result and active.phase or nil end
local repeatedSites, repeatedBad = 0, 0
local repeatedKinds = { kinds[2], kinds[4] }
for _, kind in ipairs(kinds) do if kind.identity then repeatedKinds[#repeatedKinds + 1] = kind end end
for _, kind in ipairs(repeatedKinds) do
  local sites, seen, every, passes = {}, {}, {}, {}
  do
    local w
    w = newWorld(kind)
    w.drops, w.stopped = kind.drops, function() return false end
    if kind.restore then w.started = w.time assert(w.pipeline.start(w.desc)) drive(w, kind) end
    debug.sethook(function(_, line)
      local info = debug.getinfo(2, "S")
      if info.source ~= "@" .. PATH then return end
      local fn = functionAt(info.linedefined)
      local phase = phaseOf(w)
      if not phase and kind.identity and fn == "M.start" then phase = "start" end
      if not phase then return end
      if fn == "M.wakeup" then
        -- Passes of the phase that ran this line, counted once per pass.
        local key = phase .. line
        if every[key] ~= w.time then every[key] = w.time passes[key] = (passes[key] or 0) + 1 end
        if passes[phase] == nil or passes[phase][1] ~= w.time then
          passes[phase] = { w.time, ((passes[phase] or {})[2] or 0) + 1 }
        end
      end
      if not seen[phase .. line] and not HELPERS[fn] then
        seen[phase .. line] = true
        sites[#sites + 1] = { phase, line, fn }
      end
    end, "l")
    w.started = w.time
    entryPoint(kind, w)(kind.restore and nil or w.desc)
    drive(w, kind)
    debug.sethook()
  end
  for _, site in ipairs(sites) do
    if site[3] == "M.wakeup" and passes[site[1] .. site[2]] == (passes[site[1]] or {})[2] then goto continue end
    local w = newWorld(kind)
    w.drops, w.stopped = kind.drops, function() return true end
    if kind.restore then w.started = w.time assert(w.pipeline.start(w.desc)) drive(w, kind) w.reboots = 0 end
    local armed = false
    debug.sethook(function(_, line)
      if line ~= site[2] or w.passStopped then return end
      if debug.getinfo(2, "S").source ~= "@" .. PATH then return end
      if not armed then
        local phase = phaseOf(w)
        if not phase and site[1] == "start" then phase = "start" end
        if phase ~= site[1] then return end
        armed = true
      end
      w.passStopped = true
      error(STOP, 0)
    end, "l")
    w.started = w.time
    call(w, entryPoint(kind, w), (not kind.restore) and w.desc or nil)
    w.published = w.shared.run ~= nil
    if w.published then drive(w, kind) end
    debug.sethook()
    repeatedSites = repeatedSites + 1
    local ended = w.shared.run == nil and not w.overdue and not w.uncheckedWrite and w.reboots <= 1
    if ended then
      if w.shared.outcome then w.pipeline.dismiss() end
      w.shared.pending.page = nil
      ended = (kind.apply and w.pipeline.startApply or w.pipeline.start)(w.desc) == true
    end
    if not ended then
      repeatedBad = repeatedBad + 1
      if verbose then print("repeated", kind.name, site[1], site[2], phaseOf(w), w.reboots) end
    end
    ::continue::
  end
end
-- The end of a save, stopped every pass at its log line, at the page's callback or at the redraw it asks for (from the
-- moment its outcome stands): the slot is free and Save works again.
for _, text in ipairs({ 'logf("info", "pipeline %s', "local ok, err = pcall(desc.onDone, result)", "S.revision = S.revision + 1" }) do
  local at
  for i, l in ipairs(source) do if string.find(l, text, 1, true) then at = i end end
  assert(at, "no line " .. text)
  for _, kind in ipairs({ kinds[1], kinds[2] }) do
    local w = newWorld(kind)
    debug.sethook(function(_, line)
      if line ~= at or w.passStopped or debug.getinfo(2, "S").source ~= "@" .. PATH then return end
      if not (w.shared.run and w.shared.run.result) and not string.find(text, "pipeline", 1, true) then
        if not string.find(text, "onDone", 1, true) then return end
      end
      w.passStopped = true
      error(STOP, 0)
    end, "l")
    w.started = w.time
    call(w, w.pipeline.start, w.desc)
    drive(w, kind)
    debug.sethook()
    repeatedSites = repeatedSites + 1
    -- At the callback itself it is given up after its second try (it may never have run): the slot is what counts.
    if w.shared.run or not w.pipeline.start(w.desc) then
      repeatedBad = repeatedBad + 1
      if verbose then print("repeated at the end", kind.name, text) end
    end
  end
end
print(string.format("the same stop in every pass: %d sites, %d left a save open, late, or restarted twice", repeatedSites, repeatedBad))
failing = failing + repeatedBad

-- Claiming a held result is a separate page action. A stop may leave the handoff still owed,
-- but the page must be able to find the original result in the entry or in the notice.
local function claim(hook, count, missingId, radioStatus)
  local w = newWorld(dismissedKind)
  w.held = { status = "done", saved = true, reboot = true, rebootProven = true, dismissed = true,
    modelSettingsMissingId = missingId or nil, radioSettingsResult = radioStatus }
  w.shared.pending.page = { result = w.held }
  debug.sethook(hook, "", count)
  local _, result = call(w, w.pipeline.takeResult, "page")
  debug.sethook()
  w.claimed = result
  return w
end
local lost, claimStops = 0, 0
for _, spec in ipairs({ { false }, { true }, { false, "saved" }, { false, "unconfirmed" } }) do
  local missingId, radioStatus = spec[1], spec[2]
  local requiresAcknowledgement = missingId or (radioStatus ~= nil and radioStatus ~= "saved")
  local function exercise(hook, count) return claim(hook, count, missingId, radioStatus) end
  local cleanClaim, claimTargets = discover(exercise)
  assert(cleanClaim.claimed == cleanClaim.held and cleanClaim.shared.outcome.result == cleanClaim.held
    and cleanClaim.shared.pending.page == nil, "undisturbed claim")
  assert((cleanClaim.shared.outcome.clearAt == nil) == requiresAcknowledgement, "claim acknowledges a mixed save warning")
  claimStops = claimStops + #claimTargets
  for _, target in ipairs(claimTargets) do
    local w = interrupt(exercise, target, "takeResult")
    local entry, outcome = w.shared.pending.page, w.shared.outcome
    assert(#w.ordinary == 0, w.ordinary[1])
    if not (entry and entry.result == w.held) and not (outcome and outcome.result == w.held) then lost = lost + 1 end
    if outcome and requiresAcknowledgement and outcome.clearAt ~= nil then lost = lost + 1 end
  end
end
-- What an ended run left behind comes late: it moves neither the next run of the same page, which waits for
-- the same command, nor that page, and it is not sent any more. Once for the question about the clock, which both begin
-- with, and once for the first write.
local late = 0
for index = 0, 1 do
  local command = index == 0 and TX_INFO or WRITE1
  local w = newWorld(kinds[1])
  local function begin()
    assert(w.pipeline.start(w.desc))
    for _ = 1, 50 do
      if w.lastAdded.command == command then return w.lastAdded end
      w.advance()
      w.queue:processQueue(w.time / 100)
    end
    error("the run never came to " .. command)
  end
  local first = begin()
  w.queue.clear = function() end
  w.time = w.time + 3100
  w.pipeline.wakeup()
  local told = w.callbacks
  assert(not w.shared.run and w.shared.outcome.status == "timeout" and told == 1, "the first run did not time out")
  local second = begin()
  local run = w.shared.run
  local sends = first.sendIf(first)
  first.processReply(first, { 0, 1 })
  first.errorHandler(first, "cleared")
  if first == second or sends or w.shared.run ~= run or w.lastAdded ~= second or run.stepIndex ~= index or run.sentAny
    or w.shared.outcome or w.callbacks ~= told then late = 1 end
  w.started = w.time
  drive(w, kinds[1])
  if not w.outcome or w.outcome.status ~= "done" or w.stored[1] ~= 11 or w.stored[2] ~= 22
    or w.count[WRITE1] ~= 1 or w.count[EEPROM] ~= 1 then late = 1 end
end
print(string.format("onSaved called twice after %d stops", savedTwice))
print(string.format("commit given up after its answer, no restart: %d stops", restartsLost))
-- A page's restart decision stopped by the instruction limit: the stop goes on to the caller and no save starts that
-- would skip the restart the page asked for; the next press saves with it.
local decision = 0
do
  local w = newWorld(kinds[2])
  local asked = 0
  local desc = { pageId = "page", steps = w.desc.steps, onDone = function() end,
    reboot = function() asked = asked + 1 if asked == 1 then error(STOP, 0) end return true end }
  local ok, err = pcall(w.pipeline.start, desc)
  if ok or err ~= STOP or w.shared.run ~= nil then decision = decision + 1 end
  if not w.pipeline.start(desc) or not (w.shared.run and w.shared.run.reboot == true) then decision = decision + 1 end
end
-- A commit that went out and whose answer was lost with the link is told apart from one that never went out.
local sentApart = 0
for _, sent in ipairs({ true, false }) do
  local w = newWorld(kinds[1])
  w.started = w.time
  assert(w.pipeline.start(w.desc))
  local lost = false
  repeat
    w.advance()
    call(w, w.pipeline.wakeup)
    if not lost and ((sent and w.count[EEPROM]) or (not sent and w.count[WRITE2])) then w.loseLink() lost = true end
    if not w.linkDown() then call(w, w.queue.processQueue, w.queue, w.time / 100) end
  until not w.shared.run or w.time - w.started > 7000
  local result = w.shared.outcome and w.shared.outcome.result
  if not result or result.status ~= "failed" or (result.commitSent == true) ~= sent then sentApart = sentApart + 1 end
end
-- The same where the commit's backstop ends the run first: the queue is held from the moment the commit is due (not
-- sent) or from the moment it went out (sent, no answer), so its own give-up never comes.
for _, sent in ipairs({ true, false }) do
  local w = newWorld(kinds[1])
  w.started = w.time
  assert(w.pipeline.start(w.desc))
  repeat
    w.advance()
    call(w, w.pipeline.wakeup)
    local commitDue = w.shared.run and w.shared.run.phase == "commit" and w.lastAdded.command == EEPROM
    if commitDue then w.silentUntil = math.huge end
    local held = (sent and w.count[EEPROM]) or (not sent and commitDue)
    if not held then call(w, w.queue.processQueue, w.queue, w.time / 100) end
  until not w.shared.run or w.time - w.started > 7000
  local result = w.shared.outcome and w.shared.outcome.result
  if not result or result.status ~= "timeout" or result.saved or (result.commitSent == true) ~= sent
    or (w.count[EEPROM] ~= nil) ~= sent then
    sentApart = sentApart + 1
  end
end
-- And where a stop falls in the queue between the start of the commit's send and the note of it, and the link goes
-- before a later pass notes it: its bytes may be out by then (a later pass flushes them first), so it counts as sent.
do
  local QUEUE_PATH, sendLine = "src/rfsuite/tasks/msp/queue.lua", nil
  local n = 0
  for l in io.lines(QUEUE_PATH) do
    n = n + 1
    if not sendLine and string.find(l, "local okSend =", 1, true) then sendLine = n end
  end
  assert(sendLine, "no send line in the queue")
  local w = newWorld(kinds[1])
  w.started = w.time
  assert(w.pipeline.start(w.desc))
  local stopped = false
  repeat
    w.advance()
    call(w, w.pipeline.wakeup)
    if not stopped and w.shared.run and w.shared.run.phase == "commit" and w.lastAdded.command == EEPROM then
      debug.sethook(function(_, line)
        if line == sendLine and debug.getinfo(2, "S").source == "@" .. QUEUE_PATH then
          debug.sethook()
          stopped = true
          error(STOP, 0)
        end
      end, "l")
    end
    if not w.linkDown() then call(w, w.queue.processQueue, w.queue, w.time / 100) end
    debug.sethook()
    if stopped and not w.downUntil and not w.lostAtSend then w.loseLink() w.lostAtSend = true end
  until not w.shared.run or w.time - w.started > 7000
  local result = w.shared.outcome and w.shared.outcome.result
  if not stopped or not result or result.status ~= "failed" or result.commitSent ~= true then sentApart = sentApart + 1 end
end
-- And where the run is stopped after it has entered the commit phase and before the commit is queued, and the queue is
-- held from then on, so the bound ends it: the message the run waits for is still the last write, which went out, and
-- the commit never does. Not counted as sent.
do
  local enterLine
  for i = 1, #source do
    if string.find(source[i], "enter(PHASE.COMMIT)", 1, true) then enterLine = i break end
  end
  assert(enterLine, "no commit phase entry")
  local w = newWorld(kinds[1])
  w.started = w.time
  assert(w.pipeline.start(w.desc))
  local stops = 0
  repeat
    w.advance()
    debug.sethook(function(_, line)
      if line == enterLine + 1 and debug.getinfo(2, "S").source == "@" .. PATH then
        stops = stops + 1
        error(STOP, 0)
      end
    end, "l")
    call(w, w.pipeline.wakeup)
    if stops == 0 then call(w, w.queue.processQueue, w.queue, w.time / 100) end
    debug.sethook()
  until not w.shared.run or w.time - w.started > 7000
  local result = w.shared.outcome and w.shared.outcome.result
  if stops == 0 or not result or result.status ~= "timeout" or not result or result.commitSent == true or w.count[EEPROM] ~= nil then sentApart = sentApart + 1 end
end
print(string.format("the id read counts against a first commit's bound: %s", firstBoundLost == 0 and "yes" or "FAILED"))
print(string.format("another board, stopped after the report: %s", boardReasonLost == 0 and "ends as other_board" or
  string.format("FAILED (%d stops end without the reason)", boardReasonLost)))
failing = failing + firstBoundLost + boardReasonLost
print(string.format("a stopped restart decision: %s", decision == 0 and "raised, the next press restarts" or "FAILED"))
print(string.format("a commit sent and its answer lost: %s", sentApart == 0 and "told apart" or "FAILED"))
failing = failing + decision + sentApart
print(string.format("late answers of an ended run: %s", late == 0 and "ignored" or "FAILED"))
print(string.format("%d save stops, %d failed (a=%d b=%d c=%d d=%d e=%d f=%d)",
  total, failing, table.unpack(totals)))
print(string.format("takeResult: %d stops, %d lost outcomes; total time %.2fs", claimStops, lost, os.clock() - measuredAt))
failing = failing + lost + late
os.exit(failing == 0 and 0 or 1)
