-- A save checks the identity of the flight controller before writing a page's values.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save board identity")

-- Control, shared session identity, and the bytes of a complete save.
do
  readyTrims()
  local session = _G.rfsuite.session
  local prefs, signature = session.modelPreferences, session.signature
  local battery, name = session.battery_config, session.modelName
  local link = Msp().getState().link
  local from = w.cycle
  save()
  local result = outcome()
  local writes = got("A", from, PAGE_WRITES)
  check(writes == "43 250" and result and result.saved, "control: A receives the writes and stores the page", writes)
  local ordered = saveCommands("A", from)
  local received = got("A", from, { [UID] = true, [MIXER] = true, [EEPROM] = true })
  check(received == "160 43 250", "control: UID reaches A before the first write", received)
  check(type(prefs) == "table" and session.modelPreferences == prefs and session.signature == signature,
    "same id: model preferences and signature stay the same")

  local actual = pageWriteBytes("A", from)
  check(actual == ORIGINAL_WRITES, "wire bytes: all page-write payloads equal the original save", actual)
  check(ordered == "187 160 43 42 250" and bytes("A", from, UID) == "", "wire bytes: the clock, UID and fresh mixer verification precede EEPROM", ordered)
  check(Msp().getState().link == link, "same id: the runtime keeps its link")
  check(type(battery) == "table" and session.battery_config == battery and session.modelName == name,
    "same id: the connect chain keeps its configuration and name")
end

for _, olderLink in ipairs({ false, true }) do
  for _, silence in ipairs({ 0, 25 }) do
    readyTrims()
    local label = (olderLink and "older link" or "silent swap") .. ", " .. silence / PASSES_PER_SECOND .. " s"
    local link = Msp().pageLink()
    if olderLink then
      local session = _G.rfsuite.session
      local battery, name = session.battery_config, session.modelName
      lose(15)
      back("A")
      check(run(300, function()
        local current = Msp().getState().link
        return current ~= link and current.id == link.id and w.queue:isProcessed()
      end), label .. ": A identifies again on a new link")
      check(session.battery_config == battery and session.modelName == name,
        label .. ": the short same-board loss keeps the connect data")
    end
    silentSwap(silence)
    check(samePage() and Msp().pageLink() == link and link.id ~= nil
      and Msp().getState().link.id == link.id and (not olderLink or link ~= Msp().getState().link),
      label .. ": the page retains its original identified link")
    -- The link is replaced before the other_board result is reported.
    local lastLink, replacements = Msp().getState().link, 0
    w.watchLink = function()
      local current = Msp().getState().link
      if current ~= lastLink then
        replacements = replacements + 1
        lastLink = current
      end
    end
    local from = w.cycle
    save()
    local result = outcome()
    check(got("B", from, PAGE_WRITES) == "", label .. ": B receives no page write", got("B", from, PAGE_WRITES))
    check(result and result.status == "failed" and result.reason == "other_board", label .. ": reports another board",
      result and result.reason)

    Pipeline().dismiss()
    w.full = false
    assert(run(60, function() return not pageOpen() end), "the page did not close")
    local boardBId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
    check(run(300, function()
      return _G.rfsuite.session.mcu_id == boardBId and Msp().getState().link.id == boardBId and w.queue:isProcessed()
    end), label .. ": the runtime identifies B again", _G.rfsuite.session.mcu_id)
    reopenPage("setup_mixer_trims_page")
    editTrims()
    from = w.cycle
    save()
    result = outcome()
    local writes = got("B", from, PAGE_WRITES)
    check(writes == "43 250" and result and result.saved, label .. ": after reopening, B receives the writes and stores the page", writes)
    check(replacements == 1, label .. ": the runtime replaced its link exactly once", replacements)
    local atCompletion = replacements
    run(5 * PASSES_PER_SECOND)
    check(replacements == atCompletion, label .. ": the link stays the same for another 5 s", replacements)
  end
end

do
  readyTrims()
  local session = _G.rfsuite.session
  local battery, name = session.battery_config, session.modelName
  w.mute[UID] = true
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PAGE_WRITES) == "", "lost UID answer: no page write reaches A", got("A", from, PAGE_WRITES))
  check(result and result.status == "failed" and result.reason == "fc_unanswered" and not result.saved and not result.sentAny,
    "lost UID answer: reports unanswered and nothing written", result and result.reason)
  check(session.battery_config == battery and session.modelName == name,
    "lost UID answer: no evidence of another board, connect data stays")
  w.mute[UID] = nil
  Pipeline().dismiss()
  hidden("scheduleBuildUI")(false)
  run(1)
  from = w.cycle
  save()
  result = outcome()
  local firstUid
  for _, e in ipairs(w.log) do
    if e.board == "A" and e.at > from and e.cmd == UID then firstUid = e.at break end
  end
  -- No backoff of the runtime's own id read applies (it waits 4 s and more after a failure). What remains is the
  -- queue's reply window for command 160 (queue.lua keepCommandQuiet: the request's timeout, 1.5 s, capped at 2 s),
  -- which keeps a late answer to the first read from being taken for the second.
  check(firstUid and firstUid - from <= 2 * PASSES_PER_SECOND, "retry: UID reaches A within the queue's reply window (2 s)",
    firstUid and (firstUid - from) / PASSES_PER_SECOND)
  check(got("A", from, PAGE_WRITES) == "43 250" and result and result.saved, "retry: A receives the writes and stores the page")
end

do
  readyTrims(true)
  check(_G.rfsuite.session.mcu_id == nil and Msp().pageLink().id == nil, "no id: the first connect finished without an id")
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PAGE_WRITES) == "43 250" and result and result.saved, "no id: A receives the writes and stores the page")
  check(saveCommands("A", from) == "187 43 42 250", "no id: Save verifies the record without a UID request", saveCommands("A", from))
  check(pageWriteBytes("A", from) == ORIGINAL_WRITES, "no id: the original page-write bytes are preserved", pageWriteBytes("A", from))
end

do
  readyTrims()
  w.noFrames = true
  run(3 * PASSES_PER_SECOND)
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PAGE_WRITES) == "43 250" and result and result.saved,
    "no telemetry frames: A still answers MSP and stores the page", got("A", from, PAGE_WRITES))
end

-- A flight controller that left a request unanswered through all its tries may have been swapped behind its
-- receiver. It is asked once who it is, without a save: the same one changes nothing, another one is a new link.
do
  -- The page is opened while the board is silent, and its read is given up.
  local function givenUp()
    newWorld()
    w.silent = true
    reopenPage("setup_mixer_trims_page", false, true)
    assert(run(100, function() return not w.queue:isProcessed() end), "the page asked for nothing")
    local asked = w.cycle
    assert(run(400, function() return w.queue:isProcessed() end), "the page's read was not given up")
    assert(w.cycle - asked > 5 * PASSES_PER_SECOND, "the page's read did not go through its tries")
    assert(w.page.canSave() ~= true, "the page's read was answered")
  end
  local function uidReads(board, from)
    local _, count = string.gsub(got(board, from, { [UID] = true }), "160", "")
    return count
  end
  local boardB = function() return _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId end

  givenUp()
  local oldLink, prefs = Msp().getState().link, _G.rfsuite.session.modelPreferences
  w.board, w.silent = "B", false
  local from = w.cycle
  check(run(300, function() return _G.rfsuite.session.mcu_id == boardB() and Msp().getState().link.id == boardB() end),
    "swap after an unanswered request: B is identified without a save", _G.rfsuite.session.mcu_id)
  check(Msp().getState().link ~= oldLink and oldLink.id ~= boardB(), "swap after an unanswered request: B gets a link of its own")
  check(_G.rfsuite.session.modelPreferences ~= prefs, "swap after an unanswered request: A's model settings are gone")
  check(got("B", from, PAGE_WRITES) == "", "swap after an unanswered request: B receives no page write", got("B", from, PAGE_WRITES))

  givenUp()
  local session = _G.rfsuite.session
  local link, battery, name = Msp().getState().link, session.battery_config, session.modelName
  prefs = session.modelPreferences
  local cache, clears = _G.rfsuite.require("tasks/msp/cache.lua"), 0
  local clear = cache.clear
  cache.clear = function(...) clears = clears + 1 return clear(...) end
  w.silent = false
  from = w.cycle
  run(60 * PASSES_PER_SECOND)
  cache.clear = clear
  check(uidReads("A", from) == 1, "same board after an unanswered request: asked exactly once", uidReads("A", from))
  check(Msp().getState().link == link and session.modelPreferences == prefs and session.battery_config == battery
    and session.modelName == name, "same board after an unanswered request: link and settings stay the same")
  check(clears == 0, "same board after an unanswered request: the response cache is kept", clears)

  givenUp()
  w.armed, w.silent = true, false
  assert(run(50, function() return Msp().getState().lastArmed == true end), "the arming was not seen")
  from = w.cycle
  run(10 * PASSES_PER_SECOND)
  check(got("A", from) == "", "armed after an unanswered request: nothing is sent", got("A", from))
  w.armed = false
  run(30 * PASSES_PER_SECOND)
  check(uidReads("A", from) == 1, "armed after an unanswered request: asked once after the disarm", uidReads("A", from))

  -- The first question goes unanswered as well, as when a board is away for longer.
  for _, board in ipairs({ "A", "B" }) do
    givenUp()
    local label = "silent through the first question, then " .. board
    link, prefs = Msp().getState().link, _G.rfsuite.session.modelPreferences
    local id = link.id
    assert(run(300, function() return link.checkTries == 1 end), "the first question was not given up")
    w.board, w.silent = board, false
    from = w.cycle
    run(60 * PASSES_PER_SECOND)
    if board == "A" then
      check(uidReads("A", from) == 1 and Msp().getState().link == link and _G.rfsuite.session.modelPreferences == prefs
        and link.id == id, label .. ": asked once more and nothing changes", uidReads("A", from))
    else
      check(_G.rfsuite.session.mcu_id == boardB() and Msp().getState().link ~= link and link.id == id,
        label .. ": B is identified without a save", _G.rfsuite.session.mcu_id)
    end
  end

  -- A message that is sent only once and gets no answer: one lost frame. The same message with repeats is the control.
  for _, retries in ipairs({ 0, 1 }) do
    openPage("setup_mixer_trims_page")
    local reason
    w.silent = true
    Msp().getState().queue:add({ command = 101, payload = {}, client = "test", maxRetries = retries,
      processReply = function() end, errorHandler = function(_, why) reason = why end })
    assert(run(300, function() return reason ~= nil end), "the request was not given up")
    w.silent = false
    from = w.cycle
    run(30 * PASSES_PER_SECOND)
    check(reason == "max_retries" and uidReads("A", from) == retries,
      "unanswered after " .. (retries + 1) .. " tries: " .. retries .. " questions", uidReads("A", from))
  end

  -- A save that restarts the board. Back before the save gives up its first request: no question. Away for longer:
  -- one question, the same id, and the save ends as it does without it.
  for _, case in ipairs({ { 6, 0 }, { 15, 1 } }) do
    openPage("setup_radio_config_page")
    local label = "restart, away for " .. case[1] .. " s"
    local response, rtc, away = FC.dynamicReply, true, nil
    FC.dynamicReply = function(cmd, data)
      local answer = response(cmd, data)
      if cmd == REBOOT then rtc, away = false, w.cycle elseif cmd == 246 then rtc = true
      elseif cmd == 187 then return { 0, rtc and 1 or 0 } end
      return answer
    end
    w.watchLink = function()
      if away then w.silent = w.cycle - away < case[1] * PASSES_PER_SECOND end
    end
    link = Msp().getState().link
    from = w.cycle
    save()
    local result = outcome()
    check(away ~= nil and result and result.saved and result.rebootProven, label .. ": the restart is verified",
      result and result.reason)
    check(uidReads("A", from) == 1 + case[2] and Msp().getState().link == link and not link.unsure,
      label .. ": " .. case[2] .. " questions beside the save's own", uidReads("A", from))
  end

  newWorld(true)
  w.silent = true
  reopenPage("setup_mixer_trims_page", false, true)
  run(30 * PASSES_PER_SECOND)
  check(Msp().getState().link.id == nil and not Msp().getState().link.unsure, "a board without an id is not put in doubt")

  newWorld()
  from = w.cycle
  run(60 * PASSES_PER_SECOND)
  check(uidReads("A", from) == 0, "an answering board is not asked again", uidReads("A", from))
end

-- Non-reboot saves keep their outcome when the tool closes (even if no write was sent).
-- A held outcome, e.g. one dismissed during a stopped settlement, is also claimable on reentry.
do
  openPage("tools_copy_profiles_page", false)
  local state = find(w.page.onSave, "state")
  state.profileType, state.sourceIndex, state.destIndex = 0, 0, 1
  w.mute[UID] = true
  w.confirm = nil
  local from = w.cycle
  save()
  assert(w.confirm and type(w.confirm.confirm) == "function", "copy confirmation was not presented")
  w.confirm.confirm()
  assert(run(30, function() return Pipeline().isActive() end), "copy did not start")
  check(not w.page.getHeaderActions().save, "copy: active save owns the header actions")
  w.full = false
  assert(run(60, function() return not pageOpen() end), "copy tool did not close")
  local shared = _G.rfsuite.tasks.savePipeline
  assert(run(600, function() return shared.run == nil end), "left copy did not settle")
  check(shared.outcome and shared.outcome.result.reason == "fc_unanswered", "copy: left non-reboot failure retains its notice")
  local held = shared.outcome and shared.outcome.result
  -- Stage the pipeline's supported held-result representation in the fixture. The
  -- ordinary non-reboot close above intentionally keeps the outcome on screen.
  Pipeline().dismiss()
  shared.pending.tools_copy_profiles = { result = held }
  reopenPage("tools_copy_profiles_page", false)
  run(30, function() return shared.pending.tools_copy_profiles == nil end)
  local result = Pipeline().getProgress()
  check(result and result.result and result.result.reason == "fc_unanswered", "copy: reentry shows the held failure")
  check(not shared.pending.tools_copy_profiles, "copy: held failure is consumed once")
  check(got("A", from, { [183] = true, [EEPROM] = true }) == "", "copy: unanswered identity writes nothing")
end

-- A cache entry from the unidentified board cannot answer a fresh page read once the first UID
-- arrives; use a cacheable connection-scoped record so telemetry/profile is not a variable.
do
  newWorld(true)
  local Cache = _G.rfsuite.require("tasks/msp/cache.lua")
  Cache.put(10, { 65 }, Cache.keyFor(10))
  check(Cache.get(10) ~= nil, "cache control: unidentified connection holds a cached name")
  waitForIdentity("B")
  check(Cache.get(10) == nil, "first UID drops unidentified connection's cached name")
end

-- A save started while a UID retry is already waiting must retain the unidentified
-- read even if the tool closes before that UID arrives. The run's own guard owns this.
for _, close in ipairs({ false, true }) do
  openPage("flight_tuning_pids_page", false, true)
  editPids()
  assert(run(800, function()
    local msg = w.queue.currentMessage
    return msg and msg.command == UID and w.queue.retryCount == 1
  end), "unanswered runtime UID was not in flight")
  local from = w.cycle
  save()
  assert(run(5, function() return _G.rfsuite.tasks.savePipeline.run ~= nil end), "save did not start behind unanswered UID")
  if close then
    w.full = false
    assert(run(30, function() return not pageOpen() end), "tool did not close during the unidentified save")
    check(_G.rfsuite.tasks.savePipeline.run ~= nil, "control: save survives tool closure")
  end
  w.board = "B"
  w.mute[UID] = nil
  local result = outcome()
  local label = close and "late UID after closing the tool" or "late UID during unidentified save"
  check(got("B", from, PID_WRITES) == "", label .. ": no page write or commit", got("B", from, PID_WRITES))
  check(result and result.status == "failed" and result.reason == "read_required" and not result.sentAny,
    label .. ": run reports nothing written", result and result.reason)
end

-- A confirmed different FC requires fresh connect data, despite an unbroken receiver link.
-- The two boards reply differently to the same commands; MSP_NAME is cacheable by connection.
do
  readyTrims()
  local session = _G.rfsuite.session
  local name, battery = session.modelName, session.battery_config
  assert(type(name) == "string" and type(battery) == "table", "control: A's connect data is missing")
  local nameB = "Board B"
  local batteryReplyB = {}
  for i, b in ipairs(FC.replies[32]) do batteryReplyB[i] = b end
  batteryReplyB[1], batteryReplyB[2], batteryReplyB[3] = 208, 7, 4 -- 2000 mAh, four cells
  assert(battery.batteryCapacity ~= 2000 and name ~= nameB, "control: the boards must differ")
  -- The legacy alias can be populated by an ordinary page read; it must not shadow B's reply.
  session.batteryConfig = battery
  local previousReply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = previousReply(cmd, data)
    if w.board == "B" then
      if cmd == 10 then return { string.byte(nameB, 1, #nameB) } end
      if cmd == 32 then return batteryReplyB end
    end
    return reply
  end

  local boardBId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
  local stale = false
  local runtime = Msp()
  local events = _G.rfsuite.require("tasks/events/runtime.lua")
  local service = _G.rfsuite.require("tasks/msp/service.lua")
  local resetPasses, stopped, sentDuringReset = 0, 0, false
  -- Interrupt both the event-session reset and an actual connect-runner reset after they
  -- have changed state, but before resetOtherBoard has advanced its stage.
  local stopMessage = "injected stop of board reset"
  local resetEvents, resetConnect = events.reset, _G.rfsuite.tasks.events.onconnect.reset
  local eventAttempts, connectAttempts = 0, 0
  events.reset = function(strict)
    resetEvents(strict)
    if strict then
      eventAttempts = eventAttempts + 1
      if eventAttempts == 1 then error(stopMessage) end
    end
  end
  _G.rfsuite.tasks.events.onconnect.reset = function()
    resetConnect()
    connectAttempts = connectAttempts + 1
    if connectAttempts == 1 then error(stopMessage) end
  end
  w.resetPass = function()
    if not runtime.getState().link.boardChanged then return false end
    resetPasses = resetPasses + 1
    local requestCount = #w.requests
    local ok, err = pcall(service.pump)
    if not ok then
      assert(string.find(tostring(err), stopMessage, 1, true), err)
      stopped = stopped + 1
    end
    runtime.pump(true)
    if #w.requests ~= requestCount then sentDuringReset = true end
    return true
  end
  local oldLink, lastLink, replacements = Msp().getState().link, nil, 0
  lastLink = oldLink
  w.watchLink = function()
    local link = Msp().getState().link
    if link ~= lastLink then replacements = replacements + 1; lastLink = link end
    if session.mcu_id == boardBId and (session.batteryConfig == battery
        or session.battery_config == battery or session.modelName == name) then
      stale = true
    end
  end
  silentSwap(0)
  local from = w.cycle
  save()
  local result = outcome()
  check(result and result.reason == "other_board" and got("B", from, PAGE_WRITES) == "",
    "new connect data: the swapped board receives no old page write")
  Pipeline().dismiss()
  w.full = false
  assert(run(60, function() return not pageOpen() end), "the page did not close")
  local fresh = run(600, function()
    return session.mcu_id == boardBId and connected() == false
      and session.modelName == nameB and session.battery_config ~= nil
      and session.battery_config.batteryCapacity == 2000
  end)
  check(fresh, "new connect data: B's connect chain finishes with its own battery and name",
    tostring(session.modelName) .. "/" .. tostring(session.battery_config and session.battery_config.batteryCapacity))
  check(got("B", from, { [32] = true }) == "32", "new connect data: B's battery record is actually read", got("B", from, { [32] = true }))
  check(got("B", from, { [10] = true }) == "10", "new connect data: B's name is read on the wire, not from A's cache", got("B", from, { [10] = true }))
  check(not stale, "new connect data: B's published identity has no stale A name or battery aliases")
  check(replacements == 1, "new connect data: exactly one link replacement", replacements)
  check(stopped == 2 and eventAttempts == 2 and connectAttempts == 2,
    "new connect data: an interrupted event and runner reset each resume", stopped)
  check(resetPasses > 0 and not runtime.getState().link.boardChanged and not sentDuringReset,
    "new connect data: public MSP-only passes complete the reset without sending", resetPasses)
  w.resetPass = nil
  w.watchLink = nil
end

-- ---------------------------------------------------------------------------------------------
-- A save that writes only the model's file asks the flight controller who it is as well
-- ---------------------------------------------------------------------------------------------
do
  local function readyCard()
    openPage("setup_power_preferences_page")
    assert(run(200, function() return w.page.hasUnsavedChanges() == false and find(w.page.onSave, "ui").config.loaded end), "preferences not read")
    local ui = find(w.page.onSave, "ui")
    ui.config.esc_current_limit = ui.config.esc_current_limit == 77 and 78 or 77
    ui.dirty = true
    check(w.page.savesModelFile() == true, "card save: an edited page says that it writes the model's file")
    local card = { path = _G.rfsuite.session.mcu_id, writes = 0, want = ui.config.esc_current_limit }
    local open = io.open
    card.release = function() io.open = open end
    io.open = function(path, mode)
      if type(mode) == "string" and string.find(mode, "w", 1, true) and string.find(path, card.path, 1, true) then
        card.writes = card.writes + 1
        card.uid = got("A", card.from, { [UID] = true })
      end
      return open(path, mode)
    end
    card.from = w.cycle
    return card
  end
  local function settled() return w.state.saveOutcome ~= nil or Pipeline().hasOutcome() end
  local function reason()
    local progress = Pipeline().getProgress()
    return progress and progress.result and progress.result.reason
  end

  local card = readyCard()
  save()
  run(400, settled)
  check(card.writes == 1 and card.uid == "160", "card save: the id is answered before the file is written",
    tostring(card.writes) .. " after " .. tostring(card.uid))
  check(got("A", card.from, PAGE_WRITES) == "", "card save: nothing is written to the flight controller")
  check(w.state.saveOutcome and w.state.saveOutcome.clearAt ~= nil and not Pipeline().hasOutcome(),
    "card save: one notice, Saved")
  check(_G.rfsuite.session.modelPreferences.battery.esc_current_limit == card.want, "card save: the value is taken over")
  card.release()

  card = readyCard()
  local stored = _G.rfsuite.session.modelPreferences.battery.esc_current_limit
  silentSwap(3)
  save()
  run(400, settled)
  check(card.writes == 0 and stored ~= card.want, "card save, silent swap: no file is written", card.writes)
  check(reason() == "other_board", "card save, silent swap: refused for another flight controller", reason())
  card.release()

  card = readyCard()
  w.mute[UID] = true
  save()
  run(400, settled)
  check(card.writes == 0 and reason() == "fc_unanswered", "card save, no answer: refused and nothing written", reason())
  w.mute[UID] = nil
  Pipeline().dismiss()
  save()
  run(400, function() return card.writes > 0 or settled() end)
  check(card.writes == 1, "card save, no answer: the next Save asks again and writes",
    tostring(card.writes) .. " " .. tostring(reason()) .. " " .. tostring(w.state.saveOutcome and w.state.saveOutcome.message))
  card.release()

  -- The pass that takes the answer is stopped at any point: the save still ends, written or refused.
  local open, stops, at = 0, 0, 1
  while true do
    card = readyCard()
    local n, hit = 0, false
    local add = w.queue.add
    w.queue.add = function(self, message)
      if message.client == "save:board:setup_power_preferences_page" then
        local reply = message.processReply
        message.processReply = function(...)
          if hit then return reply(...) end
          local args = { ... }
          local ok, err = pcall(function()
            debug.sethook(function()
              n = n + 1
              if n == at then hit = true debug.sethook() error("CPU limit", 0) end
            end, "", 1)
            reply(table.unpack(args))
            debug.sethook()
          end)
          debug.sethook()
          if not ok then error(err, 0) end
        end
      end
      return add(self, message)
    end
    save()
    run(500, settled)
    local ended = settled() and not Pipeline().isActive()
    card.release()
    if not hit then break end
    stops = stops + 1
    if not ended or card.writes > 1 or (card.writes == 0) ~= Pipeline().hasOutcome() then open = open + 1 end
    at = at + 9
  end
  check(stops > 5 and open == 0, "card save: a stopped answer still ends the save once", open .. " of " .. stops)
end

finish()
