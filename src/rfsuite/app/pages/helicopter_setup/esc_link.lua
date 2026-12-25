-- Visit-local ESC controls. Transactions and family capabilities live in esc_params.
local M = {}
function M.attach(w, params, status)
  function w:analogThrottle()
    local protocol = self.data.motor_config.motor_pwm_protocol
    return protocol >= 0 and protocol <= 3
  end
  function w:escGovernorMode()
    return (self.data.feature_config.enabledFeatures & (1 << 26)) ~= 0 and self.data.governor_config.gov_mode or 0
  end
  function w:escFamily()
    local family = params.families[self.data.esc_sensor_config.protocol]
    if self.escParams and self.escParams.family ~= family then self.escParams = nil end
    return family
  end
  function w:escLinkReady()
    local config = self.data.esc_sensor_config
    local motor = self.data.motor_telemetry and self.data.motor_telemetry.motors[1]
    return self:escFamily() and self:escGovernorMode() ~= 4 and config.half_duplex == 1 and self:hasPort(1024)
      and not self.rebootPending and not self.trial and not self.dirty.esc_sensor_config and not self.dirty.serial_config
      and motor and (motor.voltage > 0 or motor.temperature > 0)
      and self.motorTelemetryAt and getTime() - self.motorTelemetryAt <= 300
  end
  -- Wiring detection walks outward from the configured wiring and keeps the first one that delivers
  -- frames, and an ESC that sends telemetry by itself delivers them without half-duplex too. So an ESC
  -- this page can program is configured half-duplex, an ordinary edit saved with the restart, and the
  -- search then reaches the wirings that can program it first. F4 boards have no pin swap.
  function w:escPinSwap()
    local target = self.data.board_info and self.data.board_info.target_name
    return type(target) == "string" and string.find(target, "F4", 1, true) and 0 or 1
  end
  function w:escUseHalfDuplex()
    local config = self.data.esc_sensor_config
    if not params.families[config.protocol] or config.half_duplex == 1 then return end
    local swap = self:escPinSwap()
    if self.logDebug then self:log("debug", "ESC wiring set half-duplex, pin swap %s", swap) end
    self:field("esc_sensor_config", "half_duplex", 1, true)
    self:field("esc_sensor_config", "pin_swap", swap, true)
  end
  -- Switching half-duplex off: the port goes back to receive-only telemetry. The pin swap this page
  -- sets with it is taken back to what the FC had when half-duplex was off there, else to none.
  function w:escHalfDuplexOff()
    local config, saved = self.data.esc_sensor_config, self.saved.esc_sensor_config
    if config.half_duplex ~= 1 then return end
    local swap = saved and saved.half_duplex ~= 1 and saved.pin_swap or 0
    if self.logDebug then self:log("debug", "ESC wiring set receive-only, pin swap %s", swap) end
    self:field("esc_sensor_config", "half_duplex", 0, true)
    self:field("esc_sensor_config", "pin_swap", swap, true)
  end
  -- Moving from an ESC this page can program to one it cannot takes back the wiring choosing it set.
  -- Any other wiring, a detected one for instance, stays.
  function w:escRestoreWiring(previous)
    local config, saved = self.data.esc_sensor_config, self.saved.esc_sensor_config
    if not saved or not params.families[previous] or params.families[config.protocol] then return end
    if config.half_duplex ~= 1 or config.pin_swap ~= self:escPinSwap() then return end
    -- Saved for the ESC before as well: the wiring this page set for it, which the next ESC has no switch to turn off.
    if params.families[saved.protocol] then self:escHalfDuplexOff(); return end
    self:field("esc_sensor_config", "half_duplex", saved.half_duplex, true)
    self:field("esc_sensor_config", "pin_swap", saved.pin_swap, true)
  end
  -- FBUS (13) and SRXL2 (14) telemetry uses a port function of its own; the firmware opens no ESC port for them.
  function w:escUsesPort()
    local p = self.data.esc_sensor_config.protocol
    return p > 0 and p ~= 13 and p ~= 14
  end
  -- Another telemetry protocol was chosen: what belonged to the one before goes. No port is taken here.
  function w:escProtocolChosen(previous)
    self.escParams, self.escAttempted, self.escResultKey, self.escBusy = nil, nil, nil, nil
    self.rangeSource, self.escRangeExpected = nil, nil
    -- The flight controller still runs with a range that was taken over: that is not forgotten with the protocol.
    local take = self.escTake
    if take and (take.saved or take.lost) then self:log("info", "ESC range taken over, to be proven again")
    else take, self.escTake = nil, nil end
    if not take or self.rangeChoice ~= "from_esc" then self.rangeChoice = nil end
    self:escRestoreWiring(previous)
    self:escUseHalfDuplex()
    if not self:escUsesPort() then
      for i = 1, 12 do
        local key = "port_" .. i .. "_function_mask"
        local mask = self.data.serial_config[key]
        if mask and (mask & 1024) ~= 0 then self.data.serial_config[key] = mask & (~1024); self:touch("serial_config", true) end
      end
    end
    if self.logDebug then self:log("debug", "ESC telemetry protocol %s, was %s", self.data.esc_sensor_config.protocol, previous) end
    self:escRefresh()
  end
  -- The port of the ESC telemetry as the flight controller's entry number, nil without one.
  function w:escPort()
    for i = 1, 12 do
      if ((self.data.serial_config["port_" .. i .. "_function_mask"] or 0) & 1024) ~= 0 then return i end
    end
  end
  -- The protocol row of the Motor step and of the check card: one value, one behaviour.
  function w:escProtocolRow()
    local config, row = self.data.esc_sensor_config, self:enum("esc_sensor_config", "protocol", self.L.protocol, self:telemetryProtocols(), true)
    local choose = row.set
    row.set = function(v)
      local previous = config.protocol
      -- First: a pass can be stopped behind any line, and then nobody comes back for the rest.
      if v ~= row.get() and self:usable() then self.rangeSource = nil end
      choose(v)
      if config.protocol ~= previous then self:escProtocolChosen(previous) end
    end
    return row
  end
  -- Another port or protocol was chosen on the check card and restarted. Many ESCs start their telemetry only at power-up, so the
  -- pilot is asked to unplug the battery, and a link that goes then is no fault: the wizard reads again and goes on here.
  function w:escAwaitsPower()
    return self.step == 11 and not self.overview and self.escPortNew == "new" and not next(self.dirty)
  end
  function w:escTelemetryOnly()
    local config = self.data.esc_sensor_config
    return params.families[config.protocol] ~= nil and config.half_duplex ~= 1
  end
  -- A wiring the detection found belongs to the port and protocol it ran on; another choice takes it back.
  function w:escForgetFound()
    local before, config = self.escFoundBefore, self.data.esc_sensor_config
    self.escFoundBefore = nil
    if not before then return end
    -- As edits: the found wiring may have been saved in between, then the flight controller has to get the old one back.
    for _, key in ipairs({ "half_duplex", "pin_swap" }) do
      if config[key] ~= before[key] then self:field("esc_sensor_config", key, before[key], true) end
    end
  end
  -- Save & reboot after a detection that found telemetry only: now the pilot has chosen it.
  function w:escKeepWiring()
    local found = self.trial and self.trial.success and self.trial.telemetryOnly
    if not found then return end
    self:field("esc_sensor_config", "half_duplex", found.half_duplex, true)
    self:field("esc_sensor_config", "pin_swap", found.pin_swap, true)
    self.trial.telemetryOnly = nil
  end
  function w:escRefresh()
    -- Named here, after a reply, not in a text the screen asks for.
    if self.escParams and self.escParams.block and self.step == 11 then self:escValues() end
    self.buildRequested = true; self:rebuild()
  end
  -- Whether the pilot or a read-back vouches for the ESC's throttle range. A calibration counts for its own visit.
  -- The pilot's word is for the values the flight controller held when it was given, not for others that come later.
  function w:rangeConfirmed()
    local source, motor, word = self.rangeSource, self.data.motor_config, self.rangeWord
    return self.calibratedEsc
      or source == "asserted" and word ~= nil and word.stop == motor.mincommand and word.min == motor.minthrottle
        and word.max == motor.maxthrottle
      or source == "esc_link" or source == "from_esc"
  end
  -- Step 12 has the battery taken off to connect the motor, and all is read anew behind it: a range that was taken over
  -- from the ESC, or written into it, is then confirmed there, by reading the ESC again. Only where it can still be asked.
  function w:escRangeOwed()
    local motor, take, way = self.data.motor_config, self.escTake, self.rangeChoice
    return self.step == 12 and motor ~= nil and self:analogThrottle()
      and (way == "from_esc" and take ~= nil and take.saved ~= nil
        or way == "esc_link" and self.rangeSet and self.escRangeExpected ~= nil and not (self.escParams and self.escParams.changes))
      and not self:rangeConfirmed() and self:escFamily() ~= nil and self:escFamily().range ~= nil
      and self:escGovernorMode() ~= 4
      and self.data.esc_sensor_config.half_duplex == 1 and self:hasPort(1024)
  end
  -- The wizard itself has put a range into the flight controller in this visit, taken over from the ESC or to be written into
  -- it. From then on, until the visit ends, the motor turns only with a proof, with every analog protocol, also where the
  -- others ask for no confirmation: by the ESC read again, a write that was verified, or the pilot's own word.
  -- Another way chosen in step 11, or another telemetry protocol, proves nothing.
  -- A governor set to Nitro has no range card to prove it on and is not part of this lock.
  function w:escTakeOpen()
    return self.rangeSet == true
      and self:analogThrottle() and self:escGovernorMode() ~= 4 and not self:rangeConfirmed()
  end
  -- What only the ESC telemetry step needs is loaded with its first use there, not with every visit.
  local step
  for _, name in ipairs({ "escCheckWatch", "escValues", "escAnswer", "escSaid", "escResult", "escTakeDraft", "escTakeAllowed", "takeEscRange", "escTakenHolds", "readEsc", "escCanWrite", "useEscRange", "setEscMode", "verifyEscRestart", "escCards" }) do
    w[name] = function(self, ...)
      step = step or self:loadModule("app/pages/helicopter_setup/esc_step.lua")(params, status)
      return step[name](self, ...)
    end
  end
  -- Another step does without it; a write that is still to be confirmed loads it again.
  function w:escReleaseStep() step = nil end
  -- Runs after load/scene construction, never from the page's build path.
  function w:escTick()
    if self.overview then return end
    if self:escRangeOwed() then
      -- Until it answers, with a pause behind the end of each try: Next and Back wait for a read.
      if self.escBusy or not self:escLinkReady() or self.escOwedAt and getTime() - self.escOwedAt < 500 then return end
      self:readEsc(); return true
    end
    if self.step ~= 11 then return end
    self:escCheckWatch()
    if not self:escLinkReady() then return end
    if not self.escAttempted then self:readEsc(); return true end
  end
  function w:escModeName(value)
    local family = self:escFamily()
    local text = family and family.modes[value] or self.L.unknown
    return self.i18n and self.i18n.resolve and self.i18n.resolve(text) or text
  end
end
return M
