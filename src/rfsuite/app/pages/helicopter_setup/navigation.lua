-- Complete setup and individual steps share one controller and cleanup path.
local M = {}
function M.attach(w, ctx)
  w.overview, w.selectedStep = true, 1
  local menu = ctx and ctx.menu
  local id = menu and menu.getCurrentMenuId and menu.getCurrentMenuId()
  local entry = type(id) == "string" and tonumber(string.match(id,"^helicopter_setup_step_(%d%d)_page$"))
  if id == "helicopter_setup_page" or id == "helicopter_setup_history_page" or entry and entry>=1 and entry<=19 then
    w.returnToSuite, w.overview = true, nil
    w.historyMode = id == "helicopter_setup_history_page"
    w.step, w.selectedStep = entry or 1, entry or 1
    w.singleStep = id ~= "helicopter_setup_page"
  end
  if ctx then
    w.modelPreparationRequired = not w.historyMode
    local info = type(model)=="table" and type(model.getInfo)=="function" and model.getInfo()
    w.activeModelName = type(info)=="table" and type(info.name)=="string" and info.name~="" and info.name or w.L.unknown
  end
  function w:showSteps()
    if self.logTrace then self:log("trace", "step list") end
    self:release()
    self.overview, self.singleStep, self.confirmExit, self.exitToSteps = true, nil, nil, nil
    self.stepMenu, self.jumpTarget, self.preparationStep = nil, nil, nil
    self.cards, self.commit, self.validate, self.onLive, self.buildRequested = nil, nil, nil, nil, nil
    self.checks, self.preparationDone, self.preparationCard = {}, nil, nil
    self.message = self.rebootPending and self.L.pendingReboot or self.L.ready
    self:rebuild()
  end
  function w:requestSteps()
    if not self.ready or self.transition or self.memoryStop or self:aligning() then return end
    self:release()
    if next(self.dirty) then
      self.confirmExit, self.exitToSteps = true, not self.returnToSuite; self:rebuild()
    elseif self.returnToSuite then self:close()
    else self:showSteps() end
  end
  -- The step menu behind a card's header. Opening it releases the card's holds and keeps the
  -- step as it is (cards, checks, staged changes), so Back returns to the same card and a jump
  -- leaves through the same save/discard question as Exit.
  function w:openStepMenu()
    if not self.ready or self.transition or self.memoryStop or not self.cards or self.stepMenu then return end
    if self.modelPreparationCard or self.recoveryCard or self.preparationCard or self.entryRebootGate then return end
    -- Not while an ESC read or write runs: its replies belong to this visit, as Back waits for them too.
    if self.escBusy then
      if self.logDebug then self:log("debug", "step menu waits for the ESC operation") end
      return
    end
    if self:aligning() then return end
    if self.logTrace then self:log("trace", "step menu opened on %s card %s", self.step, self.card) end
    self:release()
    self.stepMenu = true; self:rebuild()
  end
  function w:closeStepMenu()
    if not self.stepMenu then return end
    if self.logTrace then self:log("trace", "step menu closed, back to %s card %s", self.step, self.card) end
    self.stepMenu = nil
    -- A move to the same card runs its entry again, so a hold the card keeps is set again.
    self:navigate(self.step, self.card)
  end
  function w:jumpToStep(index)
    if not self.stepMenu or not self:usable() or type(index) ~= "number" or index < 1 or index > 19 or index % 1 ~= 0 then return end
    if self.escBusy then
      if self.logDebug then self:log("debug", "jump to step %s waits for the ESC operation", index) end
      return
    end
    if index == self.step then self:closeStepMenu(); return end
    if index >= 11 and self.rebootPending then
      if self.logDebug then self:log("debug", "jump to step %s waits for the owed restart", index) end
      self.message = self.step > 10 and self.L.pendingRestart or self.L.pendingReboot; self:rebuild(); return
    end
    if self.logInfo then self:log("info", "jump from step %s to %s", self.step, index) end
    self.stepMenu = nil
    if next(self.dirty) then
      self.confirmExit, self.jumpTarget = true, index; self:rebuild(); return
    end
    self:enterNewVisit(index)
  end
  -- A step reached from the step menu or by Next step is a new visit, as when it is started from
  -- the menu: no answer of the step left carries over, and its "Before this step" card is asked
  -- again, in Complete setup too (the steps in between, which would have asked, were skipped).
  function w:enterNewVisit(index)
    if self.logDebug then self:log("debug", "new visit of step %s", index) end
    self.checks, self.preparationDone, self.preparationCard = {}, nil, nil
    self.preparationStep = index
    self:resetVisit(index)
    self:navigate(index, 1)
  end
  -- Back to the step before. When this visit started at the current step (a jump, or a Back that
  -- was one), the step before was not walked in it, so it is a new visit with its own
  -- "Before this step" card; otherwise Back moves as it always did.
  function w:backToStep(index, anew)
    if anew then
      if self.logDebug then self:log("debug", "back from step %s, where this visit started", self.step) end
      self:enterNewVisit(index)
    else self:navigate(index, 1) end
  end
  function w:startStep(index, complete)
    if not self:usable() or not index or index < 1 or index > 19 or index % 1 ~= 0 then return end
    if index >= 11 and self.rebootPending then
      if self.logDebug then self:log("debug", "step %s waits for the owed restart", index) end
      self.message = self.L.pendingReboot; return
    end
    if self.logInfo then self:log("info", "start step %s, complete=%s", index, tostring(complete)) end
    self.overview, self.singleStep, self.selectedStep = nil, not complete, index
    self.stepMenu, self.jumpTarget, self.preparationStep = nil, nil, nil
    self.checks, self.preparationDone, self.preparationCard = {}, nil, nil
    -- Started from the menu, the step is a new visit even when it is the one just left.
    self:resetVisit(index)
    self:navigate(index, 1)
  end
  function w:standalonePreparation()
    if not self.singleStep and self.preparationStep ~= self.step then return false end
    return (self.step > 1 and self.step < 10) or self.step == 11 or (self.step >= 13 and self.step <= 16) or
      self.step == 17 or self.step == 18
  end
  -- A prerequisite row: the packed sensor is live, missing after four reads, or still being checked.
  function w:sensorState(value)
    if value ~= nil then return self.L.sensorLive end
    return (self.systemReads or 0) >= 4 and self.L.sensorMissing or self.L.sensorChecking
  end
  -- A state sensor's row: its name, OK or missing in the scheme's ok and error colours.
  function w:sensorRow(label, read)
    return { kind = "value", label = label, get = function() return self:sensorState(read()) end,
      color = function()
        if read() ~= nil then return "ok" end
        return (self.systemReads or 0) >= 4 and "error" or "muted"
      end }
  end
  -- The FC's own telemetry list (MSP telemetry_config): true when System Status (120) and System
  -- Config (121) are both in it, false when one is missing, nil when it was not read.
  local FC_SENSORS = { 120, 121 }
  function w:fcSensorsListed()
    local d = self.data.telemetry_config
    -- Only a complete reply counts: all 40 slots parsed and the raw buffer long enough to write back.
    if type(d) ~= "table" or type(d.buffer) ~= "table" or #d.buffer < 52 or d.telem_sensor_slot_40 == nil then return nil end
    for _, id in ipairs(FC_SENSORS) do
      local found = false
      for i = 1, 40 do if d["telem_sensor_slot_" .. i] == id then found = true end end
      if not found then return false end
    end
    return true
  end
  function w:sensorButton()
    return self:fcSensorsListed() == false or self.sensorRestart == true
  end
  -- Puts the missing sensors into free slots of the FC's raw telemetry buffer (the API's write
  -- builder knows no slots, so the FC's own bytes are written back), then saves and restarts.
  function w:addFcSensors()
    local d = self.data.telemetry_config
    if not self:usable() or self:fcSensorsListed() ~= false or type(d.buffer) ~= "table" then return end
    local payload, added = {}, {}
    for i, v in ipairs(d.buffer) do payload[i] = v end
    for _, id in ipairs(FC_SENSORS) do
      local present = false
      for i = 13, 52 do if payload[i] == id then present = true end end
      if not present then
        local free
        for i = 13, 52 do if free == nil and payload[i] == 0 then free = i end end
        if free == nil then
          self:log("warn", "no free telemetry slot for sensor %s", id)
          self.message = self.L.noSensorSlot; return
        end
        payload[free], added["telem_sensor_slot_" .. (free - 12)] = id, id
      end
    end
    if self.logInfo then self:log("info", "FC telemetry sensors queued, restart next") end
    -- Until a restart is seen: a list that holds them, now or read anew, still has to be saved and started.
    self.sensorRestart = true
    self:session().telemetryConfigRecord = nil
    self:action("telemetry_config", payload, function()
      -- Only what the flight controller has taken stands in the list. The card is built anew: its button now stands for
      -- the save and the restart alone, also when these fail.
      for key, id in pairs(added) do d[key] = id end
      d.buffer = payload
      if self.logDebug then self:log("debug", "FC telemetry sensors taken") end
      if self.modelPreparationCard then self:buildModelPreparation(); self:rebuild() end
    end)
    self:reboot()
  end
  function w:buildModelPreparation()
    if self.recoveryRequired then
      self.cards={self:cardDef(self.L.recoveryTitle,self.L.recoveryHint,{
        self:check("recoveryPowerCycle",self.L.fcPowerCycled)
      })}
      self.cards[1].summary=self.L.recoveryIntro
      self.card,self.recoveryCard=1,true;return true
    end
    if not self.modelPreparationRequired or self.modelPreparationDone then return false end
    -- Prepared before for this FC: a single step passes the card by itself once both state
    -- sensors are live. Complete setup always shows it.
    self.modelPreparationAuto = self.singleStep and self.history ~= nil and self.history.prepared == true
    -- A step behind Connect servos opened on its own never asks for the servos to go in: its card leaves them out.
    local behind = self.singleStep and self.step > 10
    self.cards={self:cardDef(self.L.modelPreparationTitle,(behind and self.L.modelPreparationAlone or self.L.modelPreparationIntro).."\n"..self.L.modelPreparationHint.."\n"..
      self.L.activeModel..": "..self.activeModelName.."\n"..self.L.craftNameHint.."\n\n"..self.L.sensorsHint,{
      -- The flight controller's own name, set here once so every later screen can show it.
      { kind = "text", label = self.L.craftName, length = 16,
        get = function() return self.data.name and self.data.name.name or "" end,
        set = function(v) if self.data.name then self:field("name", "name", v) end end },
      self:value(self.L.activeModel,function() return self.activeModelName end),
      self:check("modelReady",self.L.modelChecked),
      -- Prerequisites checked up front: the two packed FC state sensors the hints depend on.
      self:sensorRow(self.L.fcStatusSensor, function() return self.systemStatus end),
      self:sensorRow(self.L.fcConfigSensor, function() return self.systemConfig end),
      -- Offered only when the FC's own telemetry list lacks a sensor; a sensor that is listed but
      -- not live has nothing a button could add. Listed by this card and its restart not seen, the restart is offered.
      { kind = "button", label = self:fcSensorsListed() == false and self.L.addFcSensors or self.L.saveReboot,
        press = function() if self:fcSensorsListed() == false then self:addFcSensors() else self:reboot() end end,
        enabled = function() return self:sensorButton() end, visible = function() return self:sensorButton() end }
    })}
    -- Six rows: they share the space above the status line on every screen.
    self.cards[1].fitRows,self.cards[1].dense=true,true
    self.cards[1].summary=behind and self.L.modelPreparationAlone or self.L.modelPreparationShort
    self.card,self.modelPreparationCard=1,true
    return true
  end
  -- What a step opened on its own asks before it starts, in the order of its rows. Level and Blade pitch may take
  -- the blades to measure, so they ask for the motor instead; Tail and Gyro ask for both.
  local QUESTIONS = { blades = "bladesRemoved", unplugged = "servosUnplugged", motorUnplugged = "motorUnplugged",
    servoSettings = "servoSettingsChecked" }
  function w:preparationKeys()
    if self.step < 10 then return { "blades", "unplugged" } end
    if self.step == 15 or self.step == 16 then return { "motorUnplugged", "servoSettings" } end
    if self.step == 17 or self.step == 18 then return { "motorUnplugged", "blades", "servoSettings" } end
    return { "blades", "servoSettings" }
  end
  function w:buildPreparation()
    if self:standalonePreparation() and not self.preparationDone then
      local rows = {}
      -- With a motorised tail there are two motors, and the tail's is the one step 17 tests.
      local two = (self.step == 17 or self.step == 18) and self:motorised()
      for i, key in ipairs(self:preparationKeys()) do
        rows[i] = self:check(key, two and key == "motorUnplugged" and self.L.mainMotorUnplugged or self.L[QUESTIONS[key]])
      end
      if self.logTrace then self:log("trace", "preparation card, step %s", self.step) end
      self.cards = {self:cardDef(self.L.prepareStep, self.L.prepareStepHint, rows)}
      self.card, self.preparationCard = 1, true
      return true
    end
    return false
  end
  function w:preparationComplete()
    if self.preparationCard then
      for _, key in ipairs(self:preparationKeys()) do if not self:ack(key) then return false end end
    end
    return true
  end
  function w:finishStep()
    -- The last card's button moves on to the next step in both modes; a single step stays a
    -- single step, so its "Before this step" card is asked again. Step 19 finishes.
    local function after()
      if self.step == 19 then
        if self.singleStep and not self.returnToSuite then self:showSteps() else self:close() end
      elseif self.singleStep then
        if self.logDebug then self:log("debug", "step %s done, next step %s", self.step, self.step + 1) end
        self:enterNewVisit(self.step + 1)
      else
        self:navigate(self.step + 1, 1)
      end
    end
    if self.rememberStep then self:rememberStep(after) else after() end
  end
  function w:resolveExit(save)
    if self.transition then return end
    if self.logDebug then self:log("debug", "leaving a changed step, save=%s", tostring(save)) end
    local steps,target,jump = self.exitToSteps,self.backTarget,self.jumpTarget
    self.confirmExit, self.exitToSteps,self.backTarget,self.jumpTarget = nil, nil,nil,nil
    -- Decided now, on the step the question was asked on.
    local anew = self.preparationStep == self.step
    local after = jump and function() self:enterNewVisit(jump) end or
      target and function() self:backToStep(target, anew) end or
      steps and function() self:showSteps() end or function() self:close() end
    if save then self:save(after) else self:discard((steps or target or jump) and after or nil) end
  end
end
return M
