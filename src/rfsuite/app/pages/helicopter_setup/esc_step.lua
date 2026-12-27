-- The ESC telemetry step's own half of the ESC controls: what is read, said, taken over and written, and its cards.
-- esc_link.lua loads it on first use; w is the wizard's controller. Transactions live in lib/esc_params.lua.
return function(params, status)
  local S = {}
  -- The check card opens with protocol and port and turns to the values once, when they arrive twice in a row. A single
  -- reading without values moves nothing: the flight controller sends 0 once its last frame is too old. It turns back after
  -- ten seconds without any, and never while something is unsaved or a wiring is under test.
  function S.escCheckWatch(w)
    if not w.escShown then w.escPortNew = nil; return end
    if w.card == 2 and not w.escWaitAt then w.escWaitAt = getTime() end
    local at, motor = w.motorTelemetryAt, w.data.motor_telemetry and w.data.motor_telemetry.motors[1]
    if not at or at == w.escSeenAt then return end
    w.escSeenAt = at
    if motor and (motor.voltage > 0 or motor.temperature > 0) then
      w.escSeen, w.escLostAt, w.escPortNew = (w.escSeen or 0) + 1, nil, nil
    else w.escSeen, w.escLostAt = 0, w.escLostAt or getTime() end
    local shown = w.escSeen >= 2 and "values" or w.escLostAt and getTime() - w.escLostAt > 1000 and "pick" or w.escShown
    if shown == w.escShown or w.escPickEdited and (next(w.dirty) or w.rebootPending) or w.trial and not w.trial.success then return end
    if w.logDebug then w:log("debug", "ESC telemetry check shows %s", shown) end
    w.escShown, w.escWaitAt = shown, nil
    w:escRefresh()
  end
  -- What the block says, named once per read.
  function S.escValues(w)
    local s = w.escParams
    if s.valuesOf ~= s.block then
      s.values, s.valuesOf = w:loadModule("app/pages/helicopter_setup/esc_values.lua")(w, w:escFamily(), s.block), s.block
    end
    return s.values
  end
  -- Whether the ESC answers, for the check card; nil where the wizard does not ask it.
  function S.escAnswer(w)
    local L, s = w.L, w.escParams
    if not w:escFamily() or w:escGovernorMode() == 4 or w.data.esc_sensor_config.half_duplex ~= 1 then return end
    if w.escBusy then return L.escAnswerReading end
    if s and s.changes then return L.escRestartTitle end
    if s and s.block then return string.format(L.escAnswerRead, tostring(w:escValues().model or L.unknown)) end
    if w.escAttempted then return L.escAnswerNone end
    return (w.rebootPending or w.trial) and "--" or L.escAnswerReading
  end
  -- What a read or a write of the ESC ends with replaces its own "reading" or "saving", also where a late status keeps
  -- that aside to show it again. A message that came meanwhile stands. The card has the reason of a failure.
  function S.escSaid(w, text)
    local L = w.L
    if w.message == L.loading or w.message == L.saving then w.message = text end
    if w.beforeStatusWait == L.loading or w.beforeStatusWait == L.saving then w.beforeStatusWait = text end
  end
  -- Do the ESC, as it was just read, and the flight controller hold this range? Only that lets the motor turn.
  local function rangeHeld(w, block, zero, span, min, max)
    local family, m = w:escFamily(), w.data.motor_config
    return family and params.hasRange(family, block) and block[family.range.zero] == zero and block[family.range.span] == span
      and m.mincommand == 1000 and m.minthrottle == min and m.maxthrottle == max
  end
  local function writtenHeld(w, block)
    local e = w.escRangeExpected
    return e and rangeHeld(w, block, e.minthrottle, e.maxthrottle - e.minthrottle, e.minthrottle, e.maxthrottle)
  end
  -- A pass can be stopped behind any line, and the answer is then handled once more, with the proof set aside already. So it is
  -- set aside before the wizard is free again, and comes back only where the block that was read holds that range.
  local function setAside(w)
    local before = w.rangeSource
    if before ~= "esc_link" and before ~= "from_esc" then return end
    w.rangeSource = nil
    return before
  end
  -- The pilot's word was given beside what the ESC showed then, or without a reading. A later one that shows another range
  -- asks him anew.
  local function askAgain(w, block)
    local family, word, motor = w:escFamily(), w.rangeWord, w.data.motor_config
    if w.rangeSource ~= "asserted" or not word or not family or not params.hasRange(family, block) then return end
    local zero, span = word.zero or motor.minthrottle, word.span or motor.maxthrottle - motor.minthrottle
    if block[family.range.zero] ~= zero or block[family.range.span] ~= span then w.rangeSource, w.rangeWord = nil, nil end
  end
  -- What to say then: a range the ESC was never seen to hold has not changed, it never arrived.
  local function goneKey(w) return w.rangeChoice == "esc_link" and w.rangeSent and "escRangeFcOnly" or "rangeChanged" end
  -- True where the block shows that the range does not stand there. fresh: this block was read just now.
  local function giveBack(w, before, block, fresh)
    if before == "from_esc" then w:escTakenHolds(block); return not w.rangeSource end
    if w.rangeChoice ~= "esc_link" or not w.escRangeExpected then return false end
    if writtenHeld(w, block) then
      if (before or fresh) and not w.dirty.motor_config then w.rangeSource, w.rangeSent = "esc_link", nil end
      return false
    end
    -- Not asked for again and again: it has to be written once more. rangeOther: it had been there, and is another one now.
    w.escRangeExpected, w.rangeOther = nil, not w.rangeSent or nil
    return true
  end
  function S.escResult(w, block, err)
    local last, before = block or w.escParams and w.escParams.block
    -- Also where a write was dropped behind its own reading: what that one showed counts.
    askAgain(w, last)
    -- Also where no block came: an ESC that does not answer proves nothing.
    if w.escOperation ~= "take" and w.escOperation ~= "range" then before = setAside(w) end
    w.escBusy, w.escOwedAt = nil, getTime()
    -- A save that was cut off leaves the operation standing, and another answer of the ESC must not end it as done.
    local op, taken = w.escOperation, w.escTake
    if not err and (op == "take" or op == "range") and (w.dirty.motor_config
      or not (op == "range" and writtenHeld(w, block) or op == "take" and taken and rangeHeld(w, block, taken.zero, taken.span, taken.min, taken.max))) then
      err = "not_held"
    end
    if err then w:log("warn", "ESC %s not confirmed: %s", tostring(w.escOperation), err)
    elseif w.logInfo then w:log("info", "ESC %s confirmed", tostring(w.escOperation)) end
    w.escResultKey = err and "escLinkFailure" or "escVerified"
    local take = op == "take"
    if err == "cancelled" or err == "not_written" then w.escResultKey = "escNotWritten" end
    if err == "changed" then w.escResultKey = "rangeChanged" end
    -- A readback mismatch after an acknowledged write may need a battery restart.
    if err == "restart" or err == "mismatch" then w.escResultKey = "escRestart" end
    if err and w.escOperation == "range" then
      w.rangeSource = nil
      -- The flight controller is saved before the ESC is written; say so when only it took the values.
      if w.escFcWritten and err ~= "restart" and err ~= "mismatch" then w.escResultKey = "escRangeFcOnly" end
      -- Dropped before the flight controller was touched: nothing is expected of the ESC.
      if not w.rangeSent and not w.escFcWritten then w.escRangeExpected = nil end
    end
    if not err and take then
      w.rangeSource, w.escResultKey = "from_esc", "rangeTaken"
      -- What the flight controller holds, not the card's numbers: those can be turned on.
      w.escTake.saved, w.escTake.lost, w.escTake.other = { min = w.data.motor_config.minthrottle, max = w.data.motor_config.maxthrottle }, nil, nil
      w.rangeSent = nil
    elseif err == "not_held" or err == "fc_mismatch" and take then w.escResultKey = "rangeNotTaken" end
    if not err and op == "range" then w.rangeSource, w.rangeSent = "esc_link", nil end
    -- However another operation ended: the block read last says as well whether the confirmed range still stands.
    if not take and op ~= "range" and last and giveBack(w, before, last, block and not err) and not err then w.escResultKey = goneKey(w) end
    local key = w.escResultKey
    w:escSaid((key == "escLinkFailure" or key == "escRangeFcOnly") and w.L.escNotDone or w.L[key])
    w:escRefresh()
    -- Over with its first end, good or bad: a later confirmation of another write is not about the range. Last, because the
    -- same answer handled once more is still about it.
    if take then w.escOperation = nil end
  end
  -- The range the ESC reports, as a proposal for the flight controller: start = its zero, full = zero + span.
  -- Other values in the ESC make a new proposal; what the pilot changed on the card stays while the ESC says the same.
  function S.escTakeDraft(w, family, block)
    local zero, span = block[family.range.zero], block[family.range.span]
    local take = w.escTake
    if not take or take.zero ~= zero or take.span ~= span then
      -- The flight controller still holds what was taken before: unproven until this one is taken, or another way is chosen.
      take = { zero = zero, span = span, min = zero, max = zero + span, lost = take and (take.lost or take.saved ~= nil) or nil }
      -- The ESC itself has reported another range than the one that was taken.
      take.other = take.lost
      -- The proof goes first: with the new range noted, a build behind a stopped pass finds nothing to do here.
      if w.rangeSource == "from_esc" then w.rangeSource = nil end
      w.escTake = take
    end
    return take
  end
  -- The stop pulse is 1000 as on every route here, so an ESC that starts at or below it cannot be followed. As little as the
  -- ESC tools of all suites let a YGE span; less, and a small throttle would be nearly full power.
  local MIN_SPAN = 600
  function S.escTakeAllowed(w, take)
    local limits = w.bus.apis.motor_config.limits
    return take.zero > 1000 and take.span >= MIN_SPAN and take.zero + take.span <= limits.maxthrottle.max
  end
  -- Takes the ESC's range into the flight controller. Nothing is written to the ESC.
  function S.takeEscRange(w)
    local family, take = w:escFamily(), w.escTake
    if w.rangeChoice ~= "from_esc" or not take or not w:analogThrottle() or not w:escCanWrite()
      or not params.hasRange(family, w.escParams.block) or not w:escTakeAllowed(take) then return end
    if take.min < take.zero or take.max > take.zero + take.span or take.max - take.min < MIN_SPAN then
      w.message = w.L.rangeTooNarrow; return
    end
    local expected = { mincommand = 1000, minthrottle = take.min, maxthrottle = take.max }
    if w.logInfo then w:log("info", "ESC range taken over %s..%s", take.min, take.max) end
    -- What was taken before is unproven from here on, however this ends.
    take.lost = take.lost or take.saved ~= nil or nil
    w.escOperation, w.rangeSource, take.saved = "take", nil, nil
    w.message = w.L.saving
    -- The ESC is asked once more: a value changed since the card was read is shown first, never saved unseen.
    -- Once its save is on its way, this answer, handled once more, must not begin or call off another one.
    local begun
    w.escParams:read(function(block, err)
      if begun and w.transition then return end
      if err then w:escResult(nil, err); return end
      if block[family.range.zero] ~= take.zero or block[family.range.span] ~= take.span then
        w:escResult(nil, "changed"); return
      end
      w:applyEdit(function()
        begun = true
        take.lost, w.rangeSet = true, true
        for key, value in pairs(expected) do w.data.motor_config[key] = value end
        w:touch("motor_config", true)
        w:save(function()
          w.message = w.L.saving
          w:read("motor_config", function(actual)
            w.data.motor_config = actual
            w:escResult(block, not params.matches(actual, expected) and "fc_mismatch" or nil)
          end)
        end)
      end, function() if not (begun and w.transition) then w:escResult(nil, "cancelled") end end)
    end)
    -- Here and below: busy once the request is queued, see readEsc.
    w.escBusy = true
  end
  -- After a restart the range counts again only when the ESC and the flight controller still hold what was taken over.
  function S.escTakenHolds(w, block)
    local take, family, m = w.escTake, w:escFamily(), w.data.motor_config
    -- An ESC that has no such fields says nothing about the range, nor does an answer behind another telemetry protocol.
    if w.rangeChoice ~= "from_esc" or not take or not take.saved or not family or not family.range then return end
    local holds = params.hasRange(family, block) and block[family.range.zero] == take.zero and block[family.range.span] == take.span
      and m.mincommand == 1000 and m.minthrottle == take.saved.min and m.maxthrottle == take.saved.max
    w.rangeSource = holds and "from_esc" or nil
    if not holds then
      take.other = block[family.range.zero] ~= take.zero or block[family.range.span] ~= take.span
      take.saved, take.lost = nil, true
      -- In step 12 the calibration comes back on offer with PWM: from its first card, and with the reason.
      if w.step == 12 then w.card = 1; w:escSaid(w.data.motor_config.motor_pwm_protocol == 0 and w.L.calibrateEscFirst or w.L.rangeChanged) end
    end
  end
  function S.readEsc(w)
    if w.escBusy or not w:escLinkReady() then return end
    if w.logDebug then w:log("debug", "ESC read") end
    w.escParams = w.escParams or params.new(w.bus, w:escFamily(), status)
    w.escAttempted = true
    w.message = w.L.loading
    -- Busy only once the read is queued: a pass stopped in front of it would leave the wizard waiting for an answer to nothing.
    if w.escParams.changes or w.escParams.restart then
      w.escParams:verify(function(d, failure) w:escResult(d, failure) end)
      w.escBusy = true
      return
    end
    local asked = w.escParams
    w.escParams:read(function(block, err)
      -- Another telemetry protocol was chosen meanwhile: this answer is about the ESC of the one before.
      if w:escFamily() ~= asked.family or w.escParams ~= asked then w.escBusy = nil; return end
      askAgain(w, block)
      local before = setAside(w)
      w.escBusy = nil
      if err then w:log("warn", "ESC read failed: %s", err) end
      w.escOwedAt = getTime()
      -- Step 12 asks again by itself, and its card says so: nothing there is built anew under the pilot's hands.
      if err and w:escRangeOwed() then w:escSaid(w.L.ready); return end
      w.escResultKey = err and "escLinkFailure" or nil
      -- Written into another ESC, or one that was changed since: unproven again. So is every range behind a read that failed.
      if block then
        if giveBack(w, before, block, true) and before ~= "from_esc" then w.escResultKey = goneKey(w) end
        if before ~= "from_esc" then w:escTakenHolds(block) end
      end
      w:escSaid(err and w.L.escNotDone or w.L.escReadDone)
      w:escRefresh()
    end)
    w.escBusy = true
  end
  function S.escCanWrite(w)
    return w:usable() and w:escLinkReady() and not w.escBusy and w.escParams and w.escParams.block
      and not w.escParams.changes
  end
  function S.useEscRange(w)
    if w.rangeChoice ~= "esc_link" or not w:analogThrottle() or not w:escCanWrite() then return end
    local family, draft = w:escFamily(), w.escRangeDraft
    if not params.hasRange(family, w.escParams.block) or not draft or draft.minthrottle <= 1000 or draft.maxthrottle <= draft.minthrottle then
      if w.logDebug then w:log("debug", "ESC range refused") end
      w.message = w.L.escRangeInvalid; return
    end
    local limits = w.bus.apis.motor_config.limits
    for _, key in ipairs({"minthrottle", "maxthrottle"}) do
      if draft[key] < limits[key].min or draft[key] > limits[key].max then w.message = w.L.escRangeInvalid; return end
    end
    local expected = {mincommand = 1000, minthrottle = draft.minthrottle, maxthrottle = draft.maxthrottle}
    if w.logInfo then w:log("info", "ESC range write %s..%s", draft.minthrottle, draft.maxthrottle) end
    -- Assumption: stick_zero_us is the 0% pulse and stick_range_us is its span;
    -- the implied 100% point is zero + range.
    local changes = {[family.range.zero] = expected.minthrottle,
      [family.range.span] = expected.maxthrottle - expected.minthrottle}
    w.escOperation, w.rangeSource, w.escFcWritten = "range", nil, nil
    w.escRangeExpected, w.rangeOther = expected, nil
    w.message = w.L.saving
    local begun -- as above
    local queued = w.escParams:write(changes, function(d, err) w:escResult(d, err) end, function(send)
      if begun and w.transition then return end
      w:applyEdit(function()
        begun = true
        -- From here the flight controller runs with a range of the wizard's. rangeSent: not seen in the ESC yet.
        w.rangeSet, w.rangeSent = true, true
        for key, value in pairs(expected) do w.data.motor_config[key] = value end
        w:touch("motor_config", true)
        w:save(function()
          w.message = w.L.saving
          w:read("motor_config",function(actual)
            w.data.motor_config = actual
            if not params.matches(actual,expected) then w:escResult(nil,"fc_mismatch"); return end
            w.escFcWritten = true
            send()
          end)
        end)
      end, function() if not (begun and w.transition) then w:escResult(nil,"cancelled") end end)
    end)
    w.escBusy = queued or nil
  end
  function S.setEscMode(w, value)
    if not w:escCanWrite() then return end
    local family = w:escFamily()
    local expected = params.expected(family, w:escGovernorMode())
    if not params.hasMode(family, w.escParams.block) or not expected then return end
    local valid = false; for _, mode in ipairs(expected) do if value == mode then valid = true end end
    if not valid then return end
    if w.logInfo then w:log("info", "ESC mode write %s", value) end
    w.escOperation = "mode"
    w.message = w.L.saving
    w.escBusy = w.escParams:write({[family.modeField] = value}, function(d, err) w:escResult(d, err) end,
      function(send) w:applyEdit(send, function() w:escResult(nil,"cancelled") end) end) or nil
  end
  function S.verifyEscRestart(w)
    if w.escBusy or not w:usable() or not w.escParams or not w.checks.escBatteryCycle then return end
    w.message = w.L.loading
    w.escParams:verify(function(d, err) w:escResult(d, err) end, true)
    w.escBusy, w.checks.escBatteryCycle = true, nil
  end
  function S.escCards(w, cards)
    local L, family = w.L, w:escFamily()
    if w:escGovernorMode() == 4 then return end
    local function add(title, detail, rows, summary)
      local card = w:cardDef(title, detail, rows); card.summary = summary
      cards[#cards + 1] = card
    end
    if w:analogThrottle() then
      local routes, labels = {}, {}
      local block = w.escParams and w.escParams.block
      local linked = family and family.range and (not block or params.hasRange(family, block))
      if linked then
        routes[1], labels[1] = "from_esc", L.rangeTake
        -- The gentler way comes first and preselected; only its button saves, and only that lets the motor turn.
        if block and not w.rangeChoice then w.rangeChoice = "from_esc" end
      end
      if w.data.motor_config.motor_pwm_protocol == 0 then routes[#routes+1], labels[#labels+1] = "calibrate", L.rangeCalibrate end
      routes[#routes+1], labels[#labels+1] = "asserted", L.rangeManual
      if linked then
        routes[#routes+1], labels[#labels+1] = "esc_link", L.rangeLink
      end
      add(L.throttleRange,L.rangeChoiceHelp,{{kind="choice", label=L.rangeQuestion, values=labels, fullWidth=true, allowUnset=true,
        get=function()
          for i,route in ipairs(routes) do if route == w.rangeChoice then return i end end
          return 0
        end,
        set=function(value)
          if not routes[value] or w.escBusy then return end
          w.rangeChoice, w.rangeSource, w.calibratedEsc = routes[value], nil, nil
          if w.logDebug then w:log("debug", "throttle range route %s", routes[value]) end
          w.escRangeExpected,w.escOperation,w.rangeOther=nil,nil,nil
          w.checks.rangeAsserted = nil; w:escRefresh()
        end}},L.rangeQuestion)
      if w.rangeChoice == "asserted" then
        local confirm = w:check("rangeAsserted", L.rangeConfirm)
        confirm.fullWidth = true
        local set = confirm.set
        confirm.get = function() return w.rangeSource == "asserted" and w:rangeConfirmed() and 2 or 1 end
        confirm.set = function(value)
          set(value)
          local motor, shown = w.data.motor_config, w.escParams and w.escParams.block
          if not (family and params.hasRange(family, shown)) then shown = nil end
          w.rangeWord = value == 2 and { stop = motor.mincommand, min = motor.minthrottle, max = motor.maxthrottle,
            zero = shown and shown[family.range.zero], span = shown and shown[family.range.span] } or nil
          w.rangeSource = value == 2 and "asserted" or nil
        end
        add(L.throttleRange,L.rangeManualHelp,{confirm},L.rangeConfirm)
      end
    end
    -- Electric wants the ESC's own governor off, Direct leaves the headspeed to it or to a throttle curve in the radio.
    -- Where the mode cannot be read, only the pilot can look: the card says it and holds nothing.
    local governing = w:escGovernorMode()
    local wanted = governing == 3 and L.escGovernorOff or governing == 2 and L.escGovernorOn or nil
    local function governorCard()
      -- One that is only switched off in step 9 could be read: then the reminder stands alone.
      local switchedOff = family and w.data.esc_sensor_config.half_duplex ~= 1
      if wanted then add(L.escMode, L.escGovernorHelp, {}, switchedOff and wanted or L.escCannotRead .. " " .. wanted) end
    end
    if not family then governorCard(); return end
    local s = w.escParams
    local block = s and s.block
    local function linkState()
      return w.escBusy and L.loading or w.escResultKey and L[w.escResultKey] or
        not w:escLinkReady() and (w.rebootPending and L.pendingRestart or L.escLinkPrerequisite) or w.escParams and w.escParams.block and L.ready
        or L.escLinkFailure
    end
    local stateText = linkState()
    local selected = 1
    -- A move between cards builds them again when the link card would now read differently
    -- or a mode was picked but not written; both start from the current state then.
    -- Silent: no port, or ten seconds on the check without a value.
    local function silent() return w.escShown == "pick" and (not w:escPort() or w.escWaitAt ~= nil and getTime() - w.escWaitAt >= 1000) end
    local wasSilent = silent()
    local reminded
    cards.grown = function() return wanted ~= nil and not block and not reminded and silent() end
    cards.stale = function() return linkState() ~= stateText or selected ~= 1 or silent() ~= wasSilent end
    -- Shows what was read. The reading itself, and reading again, stand on the check card.
    local read = {}
    if block then
      local values = w:escValues()
      read[1] = w:value(L.escModel, function() return values.model or L.unknown end)
      read[2] = w:value(L.escFirmware, function() return values.firmware or L.unknown end)
      if values.bec then read[3] = w:value(L.escBec, function() return values.bec end) end
    end
    add(L.escLink,L.escLinkHelp,read, stateText)
    if s and s.changes then
      add(L.escRestartTitle,L.escRestartHelp,{
        w:check("escBatteryCycle",L.escBatteryCycle),
        w:button(L.escVerify,function() w:verifyEscRestart() end,function() return not w.escBusy end)
      },L.escRestart)
    end
    if not block then
      -- Not while the read is still to come: then nobody knows yet whether it can be read.
      if w.data.esc_sensor_config.half_duplex ~= 1 or wasSilent or w.escAttempted and not w.escBusy then reminded = true; governorCard() end
      return
    end
    if params.hasMode(family, block) then
      local expected = params.expected(family,w:escGovernorMode())
      local matching = not expected
      for _,mode in ipairs(expected or {}) do if block[family.modeField] == mode then matching = true end end
      -- Direct also goes with a throttle curve in the radio: then the ESC governor is off on purpose.
      local governorOff = false
      if governing == 2 then for _,mode in ipairs(family.linear) do governorOff = governorOff or block[family.modeField] == mode end end
      local currentMode = w:escModeName(block[family.modeField])
      local rows = {w:value(L.escCurrentMode,function() return currentMode end)}
      if not matching then
        local values = {}; for i,mode in ipairs(expected) do values[i] = w:escModeName(mode) end
        rows[#rows+1] = {kind="choice", label=L.escExpectedMode, values=values,
          get=function() return selected end, set=function(v) selected=v end}
        rows[#rows+1] = w:button(L.escSetMode,function() w:setEscMode(expected[selected]) end,
          function() return w:escCanWrite() end)
      end
      add(L.escMode,L.escModeHelp,rows,not matching and (governorOff and L.escGovernorIsOff or L.escModeWarning)
        or expected and string.format(L.escModeFits,currentMode) or L.escModeShort)
    else
      -- HW1128/HW1132 have no mode field: report that on the link card, without a mode card.
      add(L.escLink,L.escLinkHelp,{w:value(L.escCurrentMode,function() return L.escModeUnavailable end)},
        wanted and L.escModeUnavailable .. ". " .. wanted or L.escModeUnavailable)
    end
    if w:analogThrottle() and w.rangeChoice == "from_esc" and params.hasRange(family, block) then
      local take, m = w:escTakeDraft(family, block), w.data.motor_config
      local allowed, rows = w:escTakeAllowed(take), {}
      local narrow = take.zero > 1000 and take.span < MIN_SPAN
      if allowed or narrow then
        for _, item in ipairs({{"min", L.rangeMin}, {"max", L.rangeMax}}) do
          local key, label = item[1], item[2]
          local function get() return take[key] end
          -- A range of the ESC's that is too narrow can only be looked at.
          rows[#rows+1] = narrow and w:value(label, get) or {kind="number",label=label,min=take.zero,max=take.zero+take.span,
            get=get, set=function(v) if not w.escBusy then take[key] = v end end}
        end
      end
      rows[#rows+1] = w:value(L.rangeNow, function() return m.minthrottle .. " / " .. m.maxthrottle end)
      if allowed then rows[#rows+1] = w:button(L.rangeUse,function() w:takeEscRange() end,function() return w:escCanWrite() end) end
      add(L.throttleRange, L.rangeTakeHelp, rows,
        narrow and L.rangeTooNarrow
          or string.format(allowed and L.rangeTakeShort or take.zero <= 1000 and L.rangeTakeLow or L.rangeTakeHigh, take.zero, take.zero + take.span))
    end
    if w:analogThrottle() and w.rangeChoice == "esc_link" and params.hasRange(family, block) then
      add(L.escCurrentRange,L.escCurrentHelp,{
        w:value(L.escZero,function() return block[family.range.zero] end),
        w:value(L.escFull,function() return block[family.range.zero] + block[family.range.span] end)
      },L.escCurrentShort)
      w.escRangeDraft = w.escRangeDraft or {minthrottle=1070,maxthrottle=2000}
      local rows = {w:value(L.rangeStop,function() return 1000 end)}
      for _, item in ipairs({{"minthrottle",L.rangeMin},{"maxthrottle",L.rangeMax}}) do
        local key, label = item[1], item[2]
        local limit = w.bus.apis.motor_config.limits[key]
        rows[#rows+1] = {kind="number",label=label,min=limit.min,max=limit.max,
          get=function() return w.escRangeDraft[key] end,
          set=function(v) if not w.escBusy then w.escRangeDraft[key]=v end end}
      end
      rows[#rows+1] = w:button(L.rangeUse,function() w:useEscRange() end,function() return w:escCanWrite() end)
      add(L.throttleRange,L.escRangeHelp,rows,L.escRangeShort)
    end
  end
  return S
end
