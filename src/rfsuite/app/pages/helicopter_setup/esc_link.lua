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
    self.rangeChoice, self.rangeSource, self.escRangeExpected, self.escTake = nil, nil, nil, nil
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
      choose(v)
      if config.protocol ~= previous then self:escProtocolChosen(previous) end
    end
    return row
  end
  -- The check card opens with protocol and port and turns to the values once, when they arrive twice in a row. A single
  -- reading without values moves nothing: the flight controller sends 0 as soon as one frame is late. It turns back after
  -- ten seconds without any, and never while something is unsaved or a wiring is under test.
  function w:escCheckWatch()
    if not self.escShown then return end
    if self.card == 2 and not self.escWaitAt then self.escWaitAt = getTime() end
    local at, motor = self.motorTelemetryAt, self.data.motor_telemetry and self.data.motor_telemetry.motors[1]
    if not at or at == self.escSeenAt then return end
    self.escSeenAt = at
    if motor and (motor.voltage > 0 or motor.temperature > 0) then
      self.escSeen, self.escLostAt, self.escPortNew = (self.escSeen or 0) + 1, nil, nil
    else self.escSeen, self.escLostAt = 0, self.escLostAt or getTime() end
    local shown = self.escSeen >= 2 and "values" or self.escLostAt and getTime() - self.escLostAt > 1000 and "pick" or self.escShown
    if shown == self.escShown or self.escPickEdited and next(self.dirty) or self.trial and not self.trial.success then return end
    if self.logDebug then self:log("debug", "ESC telemetry check shows %s", shown) end
    self.escShown, self.escWaitAt = shown, nil
    self:escRefresh()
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
  -- Save & reboot after a detection that found telemetry only: now the pilot has chosen it.
  function w:escKeepWiring()
    local found = self.trial and self.trial.success and self.trial.telemetryOnly
    if not found then return end
    self:field("esc_sensor_config", "half_duplex", found.half_duplex, true)
    self:field("esc_sensor_config", "pin_swap", found.pin_swap, true)
    self.trial.telemetryOnly = nil
  end
  -- What the block says, named once per read.
  function w:escValues()
    local s = self.escParams
    if s.valuesOf ~= s.block then
      s.values, s.valuesOf = self:loadModule("app/pages/helicopter_setup/esc_values.lua")(self, self:escFamily(), s.block), s.block
    end
    return s.values
  end
  -- Whether the ESC answers, for the check card; nil where the wizard does not ask it.
  function w:escAnswer()
    local L, s = self.L, self.escParams
    if not self:escFamily() or self:escGovernorMode() == 4 or self.data.esc_sensor_config.half_duplex ~= 1 then return end
    if self.escBusy then return L.escAnswerReading end
    if s and s.changes then return L.escRestartTitle end
    if s and s.block then return string.format(L.escAnswerRead, tostring(self:escValues().model or L.unknown)) end
    if self.escAttempted then return L.escAnswerNone end
    return (self.rebootPending or self.trial) and "--" or L.escAnswerReading
  end
  function w:escRefresh()
    self.buildRequested = true; self:rebuild()
  end
  -- What a read or a write of the ESC ends with replaces its own "reading" or "saving", also where a late status keeps
  -- that aside to show it again. A message that came meanwhile stands. The card has the reason of a failure.
  function w:escSaid(text)
    local L = self.L
    if self.message == L.loading or self.message == L.saving then self.message = text end
    if self.beforeStatusWait == L.loading or self.beforeStatusWait == L.saving then self.beforeStatusWait = text end
  end
  function w:escResult(block, err)
    self.escBusy = nil
    if err then self:log("warn", "ESC %s not confirmed: %s", tostring(self.escOperation), err)
    elseif self.logInfo then self:log("info", "ESC %s confirmed", tostring(self.escOperation)) end
    self.escResultKey = err and "escLinkFailure" or "escVerified"
    if err == "cancelled" then self.escResultKey = "escNotWritten" end
    if err == "changed" then self.escResultKey = "rangeChanged" end
    -- A readback mismatch after an acknowledged write may need a battery restart.
    if err == "restart" or err == "mismatch" then self.escResultKey = "escRestart" end
    if err and self.escOperation == "range" then
      self.rangeSource = nil
      -- The flight controller is saved before the ESC is written; say so when only it took the values.
      if self.escFcWritten and err ~= "restart" and err ~= "mismatch" then self.escResultKey = "escRangeFcOnly" end
    end
    if not err and self.escOperation == "take" then
      self.rangeSource, self.escResultKey = "from_esc", "rangeTaken"
      self.escTake.saved = true
    elseif err == "fc_mismatch" and self.escOperation == "take" then self.escResultKey = "rangeNotTaken" end
    if not err and self.escOperation == "range" and self.escRangeExpected then
      local m, e = self.data.motor_config, self.escRangeExpected
      if m.mincommand == e.mincommand and m.minthrottle == e.minthrottle and m.maxthrottle == e.maxthrottle then
        self.rangeSource = "esc_link"
      end
    end
    local key = self.escResultKey
    self:escSaid((key == "escLinkFailure" or key == "escRangeFcOnly") and self.L.escNotDone or self.L[key])
    self:escRefresh()
  end
  -- Whether the pilot or a read-back vouches for the ESC's throttle range. A calibration counts for its own visit.
  function w:rangeConfirmed()
    local source = self.rangeSource
    return self.calibratedEsc or source == "asserted" or source == "esc_link" or source == "from_esc"
  end
  -- The range the ESC reports, as a proposal for the flight controller: start = its zero, full = zero + span.
  -- Other values in the ESC make a new proposal; what the pilot changed on the card stays while the ESC says the same.
  function w:escTakeDraft(family, block)
    local zero, span = block[family.range.zero], block[family.range.span]
    local take = self.escTake
    if not take or take.zero ~= zero or take.span ~= span then
      take = { zero = zero, span = span, min = zero, max = zero + span }
      self.escTake = take
    end
    return take
  end
  -- The stop pulse is 1000 as on every route here, so an ESC that starts at or below it cannot be followed.
  function w:escTakeAllowed(take)
    local limits = self.bus.apis.motor_config.limits
    return take.zero > 1000 and take.span > 0 and take.zero + take.span <= limits.maxthrottle.max
  end
  -- Takes the ESC's range into the flight controller. Nothing is written to the ESC.
  function w:takeEscRange()
    local family, take = self:escFamily(), self.escTake
    if self.rangeChoice ~= "from_esc" or not take or not self:analogThrottle() or not self:escCanWrite()
      or not params.hasRange(family, self.escParams.block) or not self:escTakeAllowed(take) then return end
    if take.min < take.zero or take.max > take.zero + take.span or take.max <= take.min then
      self.message = self.L.escRangeInvalid; return
    end
    local expected = { mincommand = 1000, minthrottle = take.min, maxthrottle = take.max }
    if self.logInfo then self:log("info", "ESC range taken over %s..%s", take.min, take.max) end
    self.escBusy, self.escOperation, self.rangeSource, take.saved = true, "take", nil, nil
    self.message = self.L.saving
    -- The ESC is asked once more: a value changed since the card was read is shown first, never saved unseen.
    self.escParams:read(function(block, err)
      if err then self:escResult(nil, err); return end
      if block[family.range.zero] ~= take.zero or block[family.range.span] ~= take.span then
        self:escResult(nil, "changed"); return
      end
      self:applyEdit(function()
        for key, value in pairs(expected) do self.data.motor_config[key] = value end
        self:touch("motor_config", true)
        self:save(function()
          self.message = self.L.saving
          self:read("motor_config", function(actual)
            self.data.motor_config = actual
            self:escResult(block, not params.matches(actual, expected) and "fc_mismatch" or nil)
          end)
        end)
      end, function() self:escResult(nil, "cancelled") end)
    end)
  end
  -- After a restart the range counts again only when the ESC and the flight controller still hold what was taken over.
  function w:escTakenHolds(block)
    local take, family, m = self.escTake, self:escFamily(), self.data.motor_config
    if self.rangeChoice ~= "from_esc" or not take or not take.saved then return end
    local holds = params.hasRange(family, block) and block[family.range.zero] == take.zero and block[family.range.span] == take.span
      and m.mincommand == 1000 and m.minthrottle == take.min and m.maxthrottle == take.max
    self.rangeSource = holds and "from_esc" or nil
    if not holds then take.saved = nil end
  end
  function w:readEsc()
    if self.escBusy or not self:escLinkReady() then return end
    if self.logDebug then self:log("debug", "ESC read") end
    self.escParams = self.escParams or params.new(self.bus, self:escFamily(), status)
    self.escBusy, self.escAttempted = true, true
    self.message = self.L.loading
    if self.escParams.changes or self.escParams.restart then
      self.escParams:verify(function(d, failure) self:escResult(d, failure) end)
      return
    end
    self.escParams:read(function(block, err)
      self.escBusy = nil
      if err then self:log("warn", "ESC read failed: %s", err) end
      self.escResultKey = err and "escLinkFailure" or nil
      if block then self:escTakenHolds(block) elseif self.rangeSource == "from_esc" then self.rangeSource = nil end
      if err and self.rangeSource == "esc_link" then
        self.rangeSource, self.rangeNeedsVerification = nil, self.escRangeExpected ~= nil
      end
      if block and self.rangeChoice == "esc_link" and self.escRangeExpected and self.rangeNeedsVerification then
        self.escOperation, self.rangeNeedsVerification = "range", nil
        self.escParams.changes = self.escRangeChanges
        self.escParams:verify(function(d, failure) self:escResult(d, failure) end)
        self.escBusy = true
      else
        self:escSaid(err and self.L.escNotDone or self.L.escReadDone)
        self:escRefresh()
      end
    end)
  end
  -- Runs after load/scene construction, never from the page's build path.
  function w:escTick()
    if self.step ~= 11 or self.overview then return end
    self:escCheckWatch()
    if not self:escLinkReady() then return end
    if not self.escAttempted then self:readEsc(); return true end
  end
  function w:escCanWrite()
    return self:usable() and self:escLinkReady() and not self.escBusy and self.escParams and self.escParams.block
      and not self.escParams.changes
  end
  function w:useEscRange()
    if self.rangeChoice ~= "esc_link" or not self:analogThrottle() or not self:escCanWrite() then return end
    local family, draft = self:escFamily(), self.escRangeDraft
    if not params.hasRange(family, self.escParams.block) or not draft or draft.minthrottle <= 1000 or draft.maxthrottle <= draft.minthrottle then
      if self.logDebug then self:log("debug", "ESC range refused") end
      self.message = self.L.escRangeInvalid; return
    end
    local limits = self.bus.apis.motor_config.limits
    for _, key in ipairs({"minthrottle", "maxthrottle"}) do
      if draft[key] < limits[key].min or draft[key] > limits[key].max then self.message = self.L.escRangeInvalid; return end
    end
    local expected = {mincommand = 1000, minthrottle = draft.minthrottle, maxthrottle = draft.maxthrottle}
    if self.logInfo then self:log("info", "ESC range write %s..%s", draft.minthrottle, draft.maxthrottle) end
    -- Assumption: stick_zero_us is the 0% pulse and stick_range_us is its span;
    -- the implied 100% point is zero + range.
    local changes = {[family.range.zero] = expected.minthrottle,
      [family.range.span] = expected.maxthrottle - expected.minthrottle}
    self.escBusy, self.escOperation, self.rangeSource, self.escFcWritten = true, "range", nil, nil
    self.escRangeExpected, self.escRangeChanges = expected, changes
    self.escParams:write(changes, function(d, err) self:escResult(d, err) end, function(send)
      self:applyEdit(function()
        for key, value in pairs(expected) do self.data.motor_config[key] = value end
        self:touch("motor_config", true)
        self:save(function()
          self.message = self.L.saving
          self:read("motor_config",function(actual)
            self.data.motor_config = actual
            if not params.matches(actual,expected) then self:escResult(nil,"fc_mismatch"); return end
            self.escFcWritten = true
            send()
          end)
        end)
      end, function() self:escResult(nil,"cancelled") end)
    end)
  end
  function w:setEscMode(value)
    if not self:escCanWrite() then return end
    local family = self:escFamily()
    local expected = params.expected(family, self:escGovernorMode())
    if not params.hasMode(family, self.escParams.block) or not expected then return end
    local valid = false; for _, mode in ipairs(expected) do if value == mode then valid = true end end
    if not valid then return end
    if self.logInfo then self:log("info", "ESC mode write %s", value) end
    self.escBusy, self.escOperation = true, "mode"
    self.message = self.L.saving
    self.escParams:write({[family.modeField] = value}, function(d, err) self:escResult(d, err) end,
      function(send) self:applyEdit(send, function() self:escResult(nil,"cancelled") end) end)
  end
  function w:verifyEscRestart()
    if self.escBusy or not self:usable() or not self.escParams or not self.checks.escBatteryCycle then return end
    self.checks.escBatteryCycle = nil
    self.escBusy = true
    self.message = self.L.loading
    self.escParams:verify(function(d, err) self:escResult(d, err) end, true)
  end
  function w:escModeName(value)
    local family = self:escFamily()
    local text = family and family.modes[value] or self.L.unknown
    return self.i18n and self.i18n.resolve and self.i18n.resolve(text) or text
  end
  function w:escCards(cards)
    local L, family = self.L, self:escFamily()
    if self:escGovernorMode() == 4 then return end
    local function add(title, detail, rows, summary)
      local card = self:cardDef(title, detail, rows); card.summary = summary
      cards[#cards + 1] = card
    end
    if self:analogThrottle() then
      local routes, labels = {}, {}
      local block = self.escParams and self.escParams.block
      local linked = family and family.range and (not block or params.hasRange(family, block))
      if linked then
        routes[1], labels[1] = "from_esc", L.rangeTake
        -- The gentler way comes first and preselected; only its button saves, and only that lets the motor turn.
        if block and not self.rangeChoice then self.rangeChoice = "from_esc" end
      end
      if self.data.motor_config.motor_pwm_protocol == 0 then routes[#routes+1], labels[#labels+1] = "calibrate", L.rangeCalibrate end
      routes[#routes+1], labels[#labels+1] = "asserted", L.rangeManual
      if linked then
        routes[#routes+1], labels[#labels+1] = "esc_link", L.rangeLink
      end
      add(L.throttleRange,L.rangeChoiceHelp,{{kind="choice", label=L.rangeQuestion, values=labels, fullWidth=true, allowUnset=true,
        get=function()
          for i,route in ipairs(routes) do if route == self.rangeChoice then return i end end
          return 0
        end,
        set=function(value)
          if not routes[value] or self.escBusy then return end
          self.rangeChoice, self.rangeSource, self.calibratedEsc = routes[value], nil, nil
          if self.logDebug then self:log("debug", "throttle range route %s", routes[value]) end
          self.escRangeExpected,self.escRangeChanges,self.escOperation=nil,nil,nil
          self.rangeNeedsVerification = nil
          self.checks.rangeAsserted = nil; self:escRefresh()
        end}},L.rangeQuestion)
      if self.rangeChoice == "asserted" then
        local confirm = self:check("rangeAsserted", L.rangeConfirm)
        confirm.fullWidth = true
        local set = confirm.set
        confirm.get = function() return self.rangeSource == "asserted" and 2 or 1 end
        confirm.set = function(value) set(value); self.rangeSource = value == 2 and "asserted" or nil end
        add(L.throttleRange,L.rangeManualHelp,{confirm},L.rangeConfirm)
      end
    end
    if not family then return end
    local s = self.escParams
    local block = s and s.block
    local function linkState()
      return self.escBusy and L.loading or self.escResultKey and L[self.escResultKey] or
        not self:escLinkReady() and L.escLinkPrerequisite or self.escParams and self.escParams.block and L.ready
        or L.escLinkFailure
    end
    local stateText = linkState()
    local selected = 1
    -- A move between cards builds them again when the link card would now read differently
    -- or a mode was picked but not written; both start from the current state then.
    cards.stale = function() return linkState() ~= stateText or selected ~= 1 end
    -- Shows what was read. The reading itself, and reading again, stand on the check card.
    local read = {}
    if block then
      local values = self:escValues()
      read[1] = self:value(L.escModel, function() return values.model or L.unknown end)
      read[2] = self:value(L.escFirmware, function() return values.firmware or L.unknown end)
      if values.bec then read[3] = self:value(L.escBec, function() return values.bec end) end
    end
    add(L.escLink,L.escLinkHelp,read, stateText)
    if s and s.changes then
      add(L.escRestartTitle,L.escRestartHelp,{
        self:check("escBatteryCycle",L.escBatteryCycle),
        self:button(L.escVerify,function() self:verifyEscRestart() end,function() return not self.escBusy end)
      },L.escRestart)
    end
    if not block then return end
    if params.hasMode(family, block) then
      local expected = params.expected(family,self:escGovernorMode())
      local matching = not expected
      for _,mode in ipairs(expected or {}) do if block[family.modeField] == mode then matching = true end end
      local currentMode = self:escModeName(block[family.modeField])
      local rows = {self:value(L.escCurrentMode,function() return currentMode end)}
      if not matching then
        local values = {}; for i,mode in ipairs(expected) do values[i] = self:escModeName(mode) end
        rows[#rows+1] = {kind="choice", label=L.escExpectedMode, values=values,
          get=function() return selected end, set=function(v) selected=v end}
        rows[#rows+1] = self:button(L.escSetMode,function() self:setEscMode(expected[selected]) end,
          function() return self:escCanWrite() end)
      end
      add(L.escMode,L.escModeHelp,rows,not matching and L.escModeWarning
        or expected and string.format(L.escModeFits,currentMode) or L.escModeShort)
    else
      -- HW1128/HW1132 have no mode field: report that on the link card, without a mode card.
      add(L.escLink,L.escLinkHelp,{self:value(L.escCurrentMode,function() return L.escModeUnavailable end)},L.escModeUnavailable)
    end
    if self:analogThrottle() and self.rangeChoice == "from_esc" and params.hasRange(family, block) then
      local take, m = self:escTakeDraft(family, block), self.data.motor_config
      local allowed, rows = self:escTakeAllowed(take), {}
      if allowed then
        for _, item in ipairs({{"min", L.rangeMin}, {"max", L.rangeMax}}) do
          local key, label = item[1], item[2]
          rows[#rows+1] = {kind="number",label=label,min=take.zero,max=take.zero+take.span,
            get=function() return take[key] end,
            set=function(v) if not self.escBusy then take[key] = v end end}
        end
      end
      rows[#rows+1] = self:value(L.rangeNow, function() return m.minthrottle .. " / " .. m.maxthrottle end)
      if allowed then rows[#rows+1] = self:button(L.rangeUse,function() self:takeEscRange() end,function() return self:escCanWrite() end) end
      add(L.throttleRange, L.rangeTakeHelp, rows,
        string.format(allowed and L.rangeTakeShort or L.rangeTakeLow, take.zero, take.zero + take.span))
    end
    if self:analogThrottle() and self.rangeChoice == "esc_link" and params.hasRange(family, block) then
      add(L.escCurrentRange,L.escCurrentHelp,{
        self:value(L.escZero,function() return block[family.range.zero] end),
        self:value(L.escFull,function() return block[family.range.zero] + block[family.range.span] end)
      },L.escCurrentShort)
      self.escRangeDraft = self.escRangeDraft or {minthrottle=1070,maxthrottle=2000}
      local rows = {self:value(L.rangeStop,function() return 1000 end)}
      for _, item in ipairs({{"minthrottle",L.rangeMin},{"maxthrottle",L.rangeMax}}) do
        local key, label = item[1], item[2]
        local limit = self.bus.apis.motor_config.limits[key]
        rows[#rows+1] = {kind="number",label=label,min=limit.min,max=limit.max,
          get=function() return self.escRangeDraft[key] end,
          set=function(v) if not self.escBusy then self.escRangeDraft[key]=v end end}
      end
      rows[#rows+1] = self:button(L.rangeUse,function() self:useEscRange() end,function() return self:escCanWrite() end)
      add(L.throttleRange,L.escRangeHelp,rows,L.escRangeShort)
    end
  end
end
return M
