local M = {}
function M.attach(w)
  function w:serialReceiver()
    if self.logDebug then self:log("debug", "receiver set to serial") end
    local d=self.data.feature_config
    d.enabledFeatures=(d.enabledFeatures & (~((1<<0)|(1<<3)|(1<<13)|(1<<14)|(1<<25)))) | (1<<3)
    self:touch("feature_config", true)
  end
  function w:hasPort(bit)
    for i=1,12 do
      if ((self.data.serial_config["port_"..i.."_function_mask"] or 0) & bit) ~= 0 then return true end
    end
    return false
  end
  function w:canDetect(bit)
    if self.rebootPending or self.trial or self.dirty.serial_config then return false end
    if bit==64 then return not self.dirty.rx_config and self:hasPort(bit) end
    return not self.dirty.esc_sensor_config and self:hasPort(bit) and
      self.data.esc_sensor_config.protocol > 0 and self.data.motor_config.motor_pwm_protocol ~= 9 and
      not (self:apiAtLeast(10) and self.data.motor_config.motor_pwm_protocol==10)
  end
  function w:modeActive(id)
    for i,box in ipairs(self.data.boxids.box_ids) do
      if box==id then return (self.data.status.flight_mode_flags & (1 << (i-1))) ~= 0 end
    end
    return false
  end
  function w:toggleHold(kind,index,value)
    local h=self.holds[kind..index]
    self:hold(kind,index,h and h.value==value and 0 or value)
  end
  function w:rpmStatus()
    local m, features = self.data.motor_config, self.data.feature_config.enabledFeatures
    local freq = (features & (1 << 28)) ~= 0
    -- DShot150 ESCs send no bidirectional DShot RPM.
    local dshot = m.motor_pwm_protocol >= 6 and m.motor_pwm_protocol <= 8
    if not freq and m.use_dshot_telemetry ~= 0 and not dshot then return self.L.rpmNeedsDshot end
    local configured = freq or (dshot and m.use_dshot_telemetry ~= 0)
    local missing = not configured and self.L.rpmMissing
    -- Without a pole count the firmware selects no source: there is no verdict to show, and a restart brings
    -- none. The count is set in the Motor step, which says so, as the summary does.
    if m.motor_pole_count_0 == 0 then return missing or self.L.rpmConfigured end
    if self.rebootPending or self.dirty.feature_config or self.dirty.motor_config then return missing or self.L.rpmAfterReboot end
    -- The source is selected at boot; a configured frequency sensor still needs a FREQ resource.
    local mode = (features & (1 << 26)) ~= 0 and self.data.governor_config.gov_mode or 0
    if mode==3 or mode==4 then
      if (self.data.status.arming_disable_flags & (1 << 6)) ~= 0 then return missing or self.L.rpmFcMissing end
      return self.L.rpmFcFast, true
    end
    return missing or self.L.rpmConfigured, configured
  end
  function w:fastRpm()
    local _, fast = self:rpmStatus()
    return fast == true
  end
  function w:fixMotor()
    local castle = self.data.motor_config.motor_pwm_protocol == 9
    if castle then self.data.esc_sensor_config.protocol = 0; self:touch("esc_sensor_config") end
    self:feature(27, castle or self.data.esc_sensor_config.protocol > 0, true)
    -- DShot150 ESCs send no bidirectional DShot RPM, and one that does not answer the request
    -- may not arm; a stored combination is cleared when the Motor step is saved.
    local m = self.data.motor_config
    if m.motor_pwm_protocol == 5 and m.use_dshot_telemetry ~= 0 then
      self:field("motor_config", "use_dshot_telemetry", 0, true)
    end
  end
  function w:canSpin(index)
    local m=self.data.motor
    local output=m and m["motor_"..(index+1)] or 0
    return self.bladesOff and not self.rebootPending and output>0 and
      not (self.escParams and self.escParams.changes) and
      index<(self.data.status.motor_count or 0) and
      (index~=0 or not self:escTakeOpen() and (self.data.motor_config.motor_pwm_protocol~=0 or self:rangeConfirmed()))
  end
  function w:motorOutputsOk()
    -- With the motor protocol off the firmware drives no motor output, so there is nothing to find.
    -- Read on every refresh, so the off value is taken from the list once.
    if not self.motorOffId then
      local entries = self:motorProtocols()
      self.motorOffId = entries[#entries][1]
    end
    if self.data.motor_config.motor_pwm_protocol == self.motorOffId then return true end
    local m = self.data.motor
    return m and m.motor_1 > 0 and (not self:motorised() or m.motor_2 > 0)
  end
  function w:servoLabels()
    local result = {}; for _, i in ipairs(self:servos()) do result[#result + 1] = self.L.servo .. " " .. (i + 1) end
    return result
  end
  -- The flight controller looks for the mounting for up to 15 s after the start, takes no cancel, and writes the angles
  -- it finds by itself. So the card is not left before its answer: any other movement would be taken for the lifted tail.
  local ALIGN_TIME = 2000
  function w:aligning()
    if not self.alignAt or not self.ready or self.error or getTime()-self.alignAt >= ALIGN_TIME then return false end
    if self.logDebug then self:log("debug", "waits for the mounting detection to end") end
    self.message = self.L.detecting
    return true
  end
  function w:trialRequest(api,action,after)
    self.bus:add({api=api,write=action~=0,optional=true,decode=action~=0,after=after,
      payload=function() return self.bus.apis[api].buildPayload(action) end})
  end
  function w:startTrial(api)
    -- A receiver wiring trial reopens the UART carrying this MSP connection.
    if api == "rx_serial_trial" then self.message=self.L.receiverUsbHint;return end
    if not self:usable() or self.trial then return end
    if self.logDebug then self:log("debug", "trial %s start", api) end
    if api ~= "board_auto_align" and not self:canDetect(api == "rx_serial_trial" and 64 or 1024) then
      self.message=self.L.saveFirst;return
    end
    self.trial = { api = api, untilAt = getTime() + 6000, due = 0,
      rebootBefore=self.rebootPending }
    -- Until the flight controller has answered nobody knows whether the start arrived, also when a release ends the trial.
    if api == "board_auto_align" then self.alignAt, self.alignOpen = getTime(), true; self.trial.untilAt = self.alignAt + ALIGN_TIME end
    if api ~= "board_auto_align" then
      local name=api=="rx_serial_trial" and "rx_config" or "esc_sensor_config"
      local keys=api=="rx_serial_trial" and {"serialrx_inverted","halfDuplex","pinSwap"} or {"half_duplex","pin_swap"}
      self.trial.config,self.trial.keys,self.trial.before,self.trial.dirtyBefore=name,keys,{},self.dirty[name]
      for _,key in ipairs(keys) do self.trial.before[key]=self.data[name][key] end
    end
    self:trialRequest(api,1,function(d,error)
      if error then
        -- Without a reply the start may have arrived all the same: the flight controller is asked.
        if api == "board_auto_align" and error == "max_retries" then return end
        if api == "board_auto_align" then self.alignAt = nil end
        self:stopTrial()
        self.message = api == "board_auto_align" and self.L.manualAlign or self.L.unsupported
      else
        if api == "board_auto_align" then
          -- Running, or refused as armed, without samples or uncalibrated: with nothing else does the flight controller
          -- answer a start. An end found or timed out is a late answer about the detection before: it is asked on.
          if d.state == 0 or d.state == 2 or d.state == 4 then return end
          self.alignOpen = nil
        end
        if self.trial then self:trialReply(d)
        elseif d.state ~= 1 then self.alignAt = nil; self:alignEnded(d) end
      end
    end)
  end
  function w:takeAngles(d)
    local a = self.data.board_alignment_config
    a.roll_degrees, a.pitch_degrees, a.yaw_degrees = d.roll_degrees, d.pitch_degrees, d.yaw_degrees
    self.checks.orientation = nil
    self:touch("board_alignment_config", false, true)
  end
  function w:readAngles()
    self.bus:add({ api = "board_alignment_config", optional = true, after = function(d)
      -- An angle the pilot has changed and that is still to be written is newer than what the flight controller has.
      if not d or self.live.board_alignment_config then return end
      local a, own = self.data.board_alignment_config, {}
      for _, key in ipairs({ "roll_degrees", "pitch_degrees", "yaw_degrees" }) do own[key] = self.math.signed(d[key]) end
      if own.roll_degrees ~= a.roll_degrees or own.pitch_degrees ~= a.pitch_degrees or own.yaw_degrees ~= a.yaw_degrees then
        -- Angles the wizard does not know are what a detection has found and stored there.
        self:takeAngles(own); self.message = self.L.detected
      end
    end })
  end
  function w:alignEnded(d)
    self:log("warn", "mounting detection ended in state %s", d.state)
    self.message = d.state == 6 and self.L.calibrateFirst or d.state == 4 and self.L.detectTimeout or
      d.state == 5 and self.L.orientationUnknown or self.L.trialRejected
  end
  function w:trialReply(d)
    local trial = self.trial; if not trial then return end
    if trial.api == "board_auto_align" and (not d or d.state ~= 1) then self.alignAt = nil end
    if not d then self.message = self.L.unsupported; self:stopTrial(); return end
    -- The start went unanswered, and what comes back is no running detection: that is the end of an earlier one. The
    -- angles the flight controller has are read, in case this one was quicker than the question.
    if trial.api == "board_auto_align" and self.alignOpen and d.state ~= 1 then
      self:log("warn", "mounting detection did not start, state %s", d.state)
      self.message = d.state == 6 and self.L.calibrateFirst or self.L.trialRejected; self:stopTrial(); self:readAngles(); return
    end
    if trial.api == "board_auto_align" then self.alignOpen = nil end
    -- Asked about again behind a restart or a lost link: nothing runs any more. Said only where the line still asks for the tail.
    if trial.resumed and d.state ~= 1 and d.state ~= 2 and self.message ~= self.L.liftTail and self.message ~= self.L.detecting then
      self.trial = nil; return
    end
    self.trialDetails=d.elapsedMs and string.format("%d ms",d.elapsedMs) or nil
    if d.frameDelta then
      self.trialDetails=(self.trialDetails or "")..string.format(" / %d frames",d.frameDelta)
      if d.portOpen~=nil then self.trialDetails=self.trialDetails..string.format(" / port %d",d.portOpen) end
    end
    if self.logTrace then self:log("trace", "trial %s state %s", trial.api, d.state) end
    if d.state == 1 then
      trial.due=getTime()+20
      self.message=trial.api=="board_auto_align" and self.L.liftTail or
        self.L.detecting.." "..tostring((d.comboIndex or 0)+1).."/"..(trial.api=="rx_serial_trial" and "8" or "4")
      if self.logInfo then self:keyMessage("detecting") end
      return
    end
    if d.state ~= 2 then
      if trial.api == "board_auto_align" then self:alignEnded(d)
      else
        self:log("warn", "trial %s ended in state %s", trial.api, d.state)
        self.message = d.state == 3 and self.L.wiringNotFound or self.L.trialRejected
      end
      self:stopTrial(); return
    end
    if trial.api == "board_auto_align" then self:takeAngles(d)
    elseif trial.api == "rx_serial_trial" then
      local a = self.data.rx_config
      a.serialrx_inverted, a.halfDuplex, a.pinSwap = d.inverted, d.half_duplex, d.pin_swap
      self:touch("rx_config", true)
    else
      local a = self.data.esc_sensor_config
      -- A wiring that brings telemetry but cannot set up the ESC is not taken against the pilot's wish: it is kept beside
      -- it until Save & reboot, and another detection forgets it.
      if self:escFamily() and trial.before.half_duplex == 1 and d.half_duplex ~= 1 then
        trial.telemetryOnly = { half_duplex = d.half_duplex, pin_swap = d.pin_swap }
      else
        self.escFoundBefore = self.escFoundBefore or trial.before
        a.half_duplex, a.pin_swap = d.half_duplex, d.pin_swap
        self:touch("esc_sensor_config", true)
      end
    end
    if self.logInfo then self:log("info", "trial %s found", trial.api) end
    self.message = trial.api == "board_auto_align" and self.L.detected or
      trial.api == "esc_sensor_trial" and (trial.telemetryOnly or self:escTelemetryOnly()) and self.L.detectedTelemetryOnly or self.L.detectedSave
    if trial.api == "board_auto_align" then self.trial = nil
    else trial.success = true end
  end
  function w:stopTrial(discard)
    local trial = self.trial; self.trial = nil
    if self.logTrace and trial then self:log("trace", "trial %s stop", trial.api) end
    if trial and trial.success and discard and trial.before then
      for _,key in ipairs(trial.keys) do self.data[trial.config][key]=trial.before[key] end
      self.escFoundBefore = nil
      self.dirty[trial.config]=trial.dirtyBefore
      self.rebootPending=trial.rebootBefore
      self.message=self.L.ready
    end
    if trial and trial.api ~= "board_auto_align" and self:allowed() then
      self.bus:dropApi(trial.api)
      local api,identity=self.bus.apis[trial.api],self.runtime.pageIdentity()
      if api and identity then
        local evidence={link=self.runtime.linkNow(),id=self.identity}
        local ok,reason=identity.queueSessionWrite(evidence,{command=api.command,payload=api.buildPayload(2),isWrite=true,
          client="helicopter-cleanup",ofPage=true,maxRetries=0})
        -- Nothing is owed: the flight controller puts the wiring back by itself once nobody asks for the trial any more.
        if not ok then self:log("warn","trial %s: its end was not sent: %s",trial.api,tostring(reason)) end
      end
    end
  end
  function w:trialTick()
    -- A release (a late status, a lost link) ends the trial here and not in the flight controller: it is asked on.
    -- Its time over meanwhile, it is asked once more for how it ended.
    if not self.trial and self.alignAt then
      local over = getTime() - self.alignAt >= ALIGN_TIME
      self.trial = { api = "board_auto_align", untilAt = over and getTime() + 600 or self.alignAt + ALIGN_TIME, due = 0, resumed = true }
      if over then self.alignAt = nil end
    end
    if not self.trial or self.trial.success then return false end
    if getTime() > self.trial.untilAt then
      self:log("warn", "trial %s timed out", self.trial.api)
      -- The flight controller's own time is over as well, so there is nothing left to ask it for.
      -- What it may have found meanwhile is read from the flight controller itself.
      if self.trial.api == "board_auto_align" then self.alignAt = nil; self:readAngles() end
      self.message = self.L.detectTimeout; self:stopTrial(); return true
    end
    if getTime() < self.trial.due then return true end
    local api = self.trial.api
    self:trialRequest(api,0,function(d,err)
      if err and api == "board_auto_align" then
        -- One lost answer says nothing about the detection, which goes on.
        if self.trial then self.trial.due = getTime() + 50 end
      elseif err then self.message = self.L.unsupported; self:stopTrial() else self:trialReply(d) end
    end)
    return true
  end
end
return M
