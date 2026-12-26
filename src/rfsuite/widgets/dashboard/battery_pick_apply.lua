--- The existing dashboard job for recording a pick and taking a profile reply.
--- Loaded only on that job, so the ordinary dashboard and hosted tool do not hold its code.
local M = {}

function M.step(self, requireModule, widgetLog, batteryPickEntry, viewsModule, Log)
  if self._traceOn then Log.emitf("rfsuite.widget.view", "trace", "battery pick: applying") end
  local pick = self.state.batteryPick
  local BatteryPick = requireModule("lib/battery_pick.lua")
  if type(BatteryPick) ~= "table" then
    self._batteryPickRequest, self._batteryPickWritten, pick.writing = nil, nil, nil
    return true
  end
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil

  local function armed()
    return self.state.armed == true or (type(BatteryPick.armedOnLink) == "function" and BatteryPick.armedOnLink())
  end

  -- Answers whether the store refused the pack. With no model store yet it is kept for this connection,
  -- as it always was, and that is no refusal.
  local function record(id, choice)
    local stored, why = BatteryPick.select(session, id, choice)
    if why == "stale_selection" then return true, why end
    self._batteryPickPicked = true
    pick.pending = false
    pick.selectedId = id
    pick.applied = nil
    local entry = batteryPickEntry(pick, id)
    pick.selectedName = entry and entry.name or nil
    return stored == false and why ~= "nostore", why
  end

  -- A press that stayed up for an answer it now has: say so, and close what it left up.
  local function settled(press)
    if press == nil then return end
    press.report("ok")
    local Views = viewsModule()
    if Views then Views.finish(self, press.visit, press.top) end
  end
  -- A write still out, or answered and not booked yet, that this pick replaces: it records nothing, so its press is told now.
  local function supersede(earlier)
    pick.writing = nil
    if earlier ~= nil and earlier.press ~= nil then earlier.press.report("failed") end
    if earlier ~= nil then earlier.press = nil end
  end
  -- A later pick has come to nothing before any of it was sent: the write before it is what the flight controller is on,
  -- or will be, so that one is booked after all.
  local function giveBack(earlier)
    while earlier ~= nil and earlier.result ~= nil and earlier.stored == nil do earlier = earlier.earlier end
    if earlier == nil then return end
    local record = session and session.flightlog
    if type(record) == "table" then record.pendingSelection = earlier.choice end
    pick.selectionRequest = earlier.choice
    if earlier.stored ~= nil then self._batteryPickWritten = earlier.stored else pick.writing = earlier end
  end

  -- The pipeline publishes its terminal ticket before trying the callback. A separate job
  -- handles an answer whose two callback attempts were stopped, or an interrupted dispatch.
  local outstanding = pick.writing
  if self._batteryPickRequest == nil and outstanding and self._batteryPickWritten == nil
      and BatteryPick.profileResultReady(outstanding) then
    outstanding.answer(outstanding.result and outstanding.result.saved == true or false)
  end

  -- The board has answered a pick's write. The pilot may have closed the picker since: the profile
  -- has arrived all the same, so the pack is recorded, and only a picker still up is closed.
  local written = self._batteryPickWritten
  local earlier = pick.writing
  if written ~= nil and self._batteryPickRequest ~= nil then
    -- A later press was made before this job took the reply. Do not book the old pack first.
    earlier = { stored = written, choice = written.choice, press = written.press }
    written.press = nil
    self._batteryPickWritten, written = nil, nil
  end
  if written ~= nil then
    -- Taken: an answer that comes again from here on is that of a pick that is over, and records nothing.
    pick.writing = nil
    self._batteryPickWritten = nil
    if not BatteryPick.sameReadBoard(written.evidence) then
      widgetLog(self, "battery pick not recorded: its flight controller is no longer identified", "warn")
      pick.applied = "refused:board"
      if written.press ~= nil then written.press.report("failed") end
      return true
    end
    pick.boardProfileIdentity = nil
    pick.boardProfile = written.target
    pick.boardProfileIdentity = written.evidence
    -- Armed since the answer: a pack recorded now would be written against the flight in progress.
    if armed() then
      widgetLog(self, "battery pick not recorded: the model armed before the answer was taken", "warn")
      pick.applied = "refused:armed"
      if written.press ~= nil then written.press.report("failed") end
      return true
    end
    local refused, why = record(written.id, written.choice)
    if refused then
      -- In the session for this connection, not on the card: said, as the board has moved.
      widgetLog(self, "battery pick not stored on the card", "warn")
      pick.applied = why == "conflict" and "written:conflict" or "written:not stored"
      if written.press ~= nil then written.press.report("failed") end
      return true
    end
    pick.applied = "written"
    settled(written.press)
    return true
  end

  local request = self._batteryPickRequest
  self._batteryPickRequest = nil
  -- `false` is the "no battery" answer; nil would be indistinguishable from no request at all.
  if request == nil then return true end
  local choice = self._batteryPickChoice
  self._batteryPickChoice = nil
  pick.selectionRequest = choice
  local press = self._batteryPickPress
  self._batteryPickPress = nil
  local function refuse(why)
    pick.applied = "refused:" .. why
    if press ~= nil then press.report("failed") end
    giveBack(earlier)
    return true
  end

  -- Refused while armed, here as well as by hiding BATTERY: a picker that was already open when
  -- the model armed, or a caller of rfsuite.batteryPick, still arrives at this step, and a pack
  -- recorded now would be written against the flight in progress.
  if armed() then
    widgetLog(self, "battery pick refused: the model is armed", "warn")
    return refuse("armed")
  end
  -- Normalised here, before the candidate lookup below, and not only inside select(): an id
  -- handed in as a number would otherwise be recorded and still match no candidate, so the
  -- pack's profile would never be written. `false` and "" both come back as nil.
  local id = BatteryPick.normalizeId(request)
  if choice == nil then choice = BatteryPick.captureSelection(session, id) end
  pick.selectionRequest = choice
  if not BatteryPick.selectionCurrent(session, id, choice) then
    return refuse("stale_selection")
  end
  local entry = batteryPickEntry(pick, id)

  local _, setsProfile = BatteryPick.settings(self.preferences)
  -- A press left up that needed no write after all: told as the card answered, as a written one is.
  local function recorded()
    local refused, why = record(id, choice)
    if refused then
      widgetLog(self, "battery pick not stored on the card", "warn")
      pick.applied = why == "conflict" and "conflict" or "not stored"
      if press ~= nil then press.report("failed") end
      return false
    end
    return true
  end
  if entry == nil or setsProfile ~= true then
    supersede(earlier)
    if recorded() then settled(press) end
    return true
  end

  -- Resolved again here rather than reused from the load: the board's battery configuration
  -- may have arrived in between, and that is what turns a `cap=` into a profile.
  local config = self.state.battery_config
  local target, from = BatteryPick.targetProfile(entry, config)
  -- A profile the pilot wrote into the entry needs nothing from that configuration. Where it is missing, or was read on this
  -- link before the flight controller said who it is, the write is bound to the flight controller and the link of the press.
  -- A configuration read from a known one keeps its word: another one that has come since does not get the profile.
  local evidence = type(config) == "table" and config.readIdentity or nil
  if from == "profile" and (evidence == nil or evidence.id == nil and evidence.link == choice.link) then
    evidence = { link = choice.link, id = choice.mcuId }
  end
  entry.targetProfile = target
  -- Where the board has answered and is already on that profile, nothing is sent. Where it has
  -- NOT answered, the write of an entry's own profile goes out all the same: it is idempotent, and refusing
  -- it would lose the feature entirely on a board whose reads never came back. The picker offers no pack
  -- without a profile; the other route here, rfsuite.batteryPick, records it and sends nothing.
  -- While another write holds the slot or waits for it, what the board reported is not what it will be on.
  local tasks = _G.rfsuite and _G.rfsuite.tasks
  local shared = tasks and tasks.savePipeline
  if target == nil or (pick.boardProfile ~= nil and target == pick.boardProfile
      and not (shared and (shared.run or shared.waiting)) and BatteryPick.sameReadBoard(pick.boardProfileIdentity)) then
    -- Skipping a write because the board already reported the profile must not book a
    -- pack using that response once the configuration's identity is no longer current.
    if target ~= nil and not BatteryPick.sameReadBoard(evidence) then return refuse("read_required") end
    supersede(earlier)
    if recorded() then
      pick.applied = "skipped"
      settled(press)
    end
    return true
  end

  -- After the landing of a flight with a link loss the flight controller has not answered yet who it is: nothing is
  -- written before, as from the menus (updateConnectionState).
  if self.writesHeld == true then
    widgetLog(self, "battery pick refused: the flight controller has not answered yet", "warn")
    return refuse("not ready")
  end

  -- The reply is handled outside the job pass, so the card write waits for the next one, and that
  -- runs while the widget is on screen. A reply that outlives its connection, or one to a write a
  -- later pick has replaced, records nothing: each write is its own table, as the same pack can be
  -- picked twice.
  local write = { press = press, apply = M.step, choice = choice, earlier = earlier }
  write.answer = function(ok)
    local answered = ok and { id = id, target = target, press = write.press, evidence = evidence, choice = choice, apply = M.step } or nil
    if self.state.batteryPick ~= pick or pick.writing ~= write then
      widgetLog(self, "battery pick answer kept back: the pick was replaced", "debug")
      write.stored = answered
      return
    end
    -- Let go of last: where this is stopped in between, it is called once more and has to come through then.
    if ok then
      widgetLog(self, "battery pick: profile " .. tostring(target) .. " written", "debug")
      self._batteryPickWritten = answered
    else
      widgetLog(self, "battery pick not recorded: the profile write was given up", "warn")
      pick.applied = "failed"
      -- A failure can settle outside the job without a written handoff. Release
      -- only this ticket's pending event, keeping any newer press intact.
      if pick.selectionRequest == choice then
        local record = session and session.flightlog
        if type(record) == "table" and record.pendingSelection == choice then record.pendingSelection = nil end
        pick.selectionRequest = nil
      end
      if press ~= nil then press.report("failed") end
      if write.result ~= nil and not write.result.sentAny then
        pick.writing = nil
        return giveBack(earlier)
      end
    end
    pick.writing = nil
  end
  supersede(earlier)
  pick.writing = write
  -- The runtime may stop after accepting the write but before returning to this job.
  -- Take back the old profile report before dispatch, so another pick cannot use it.
  pick.boardProfile, pick.boardProfileIdentity = nil, nil
  local queued, why = BatteryPick.applyProfile(target, {
    reason = "battery pick", evidence = evidence, ticket = write, answer = write.answer,
  })
  -- A queued write can still be dropped, so the board's answer from the load no longer says which
  -- profile it is on. Forgotten rather than set to the target: the next pick then always writes.
  if queued then
    write.accepted = true
    pick.applied = "queued"
  else
    pick.writing = nil
    widgetLog(self, "battery pick: the profile write was refused: " .. tostring(why), "warn")
    return refuse(tostring(why))
  end
  return true
end

return M
