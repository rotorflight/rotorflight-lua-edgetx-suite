return function(w)
  local L = w.L
  local function output() return w.data.motor and w.data.motor.motor_1 or 0 end
  w.onLive = function(api, d)
    local hold = w.motorHold
    if api ~= "motor" or w.escStage ~= "full" or not hold or not d or not d.motor_1 then return end
    if d.motor_1 >= 2000 then hold.fullOutputReached = true
    elseif hold.fullOutputReached and d.motor_1 < 1995 then
      w:log("warn", "full throttle interrupted at output %s", d.motor_1)
      w:stopMotor(); w.escStage = "idle"; w.message = L.fullThrottleInterrupted
    end
  end
  local rows = {
    { kind = "toggle", label = L.bladesRemoved, values = { L.no, L.yes },
      get = function() return w.bladesOff and 2 or 1 end, set = function(v) w.bladesOff = v == 2; if v == 1 then w:stopMotor() end end },
    { kind = "number", label = L.powerPercent, min = 5, max = 50, get = function() return w.percent end,
      set = function(v) w.percent = v end },
    { kind = "hold", label = L.holdSpin, press = function() w:spin(0, 1) end, release = function() w:stopMotor() end,
      enabled=function() return w:canSpin(0) end },
    w:value(L.output, function() return output() end)
  }
  local cards = {}
  -- Taking the range over from the ESC is preselected: until it was done, the calibration stays on offer.
  local calibrating=w.data.motor_config.motor_pwm_protocol == 0 and w.rangeChoice ~= "asserted" and w.rangeChoice ~= "esc_link"
    and w.rangeSource ~= "from_esc" and not w:escRangeOwed()
  if calibrating then
    cards[1] = w:cardDef(L.fullThrottleTitle, L.fullThrottleHint, {
      w:check("escBlades", L.bladesRemoved),
      w:button(function() return w.escStage=="full" and L.cancelTest or L.fullThrottle end, function()
        if w.escStage=="full" then w:stopMotor();w.escStage="idle";w.message=L.ready;return end
        if not w:usable() or w.rebootPending or (w.data.status.motor_count or 0)<1 or not w.checks.escBlades then w.message = L.confirmCheck; return end
        if w.logDebug then w:log("debug", "ESC calibration: full throttle") end
        w.motorHold = { index = 0, value = 1000, due = 0 }; w.escStage = "full"
      end),
      w:value(L.output, function() return output() end)
    }, nil, "esc")
    cards[2] = w:cardDef(L.connectBattery, L.connectBatteryPwmHint, {
      w:button(L.cancelTest, function() w:stopMotor();w.escStage="idle";w.message=L.ready end,
        function() return w.escStage=="full" end),
      w:button(L.lowThrottle, function()
        if w.logDebug then w:log("debug", "ESC calibration: low throttle") end
        w:stopMotor(); w.escStage = "low"
      end,
        function() return w.escStage == "full" and output() >= 1995 end),
    })
    cards[3] = w:cardDef(L.lowThrottle, L.lowThrottleHint, {
      w:button(L.calibrationDone, function()
        if w.escStage == "low" and output() > 0 and output() <= 1005 then
          w.calibratedEsc, w.rangeSource = true, "calibrated"; w.message = L.ready
          if w.logInfo then w:log("info", "ESC calibration done") end
        end
      end),
      w:value(L.output, function() return output() end)
    })
    cards[1].summary=L.fullThrottleShort
    cards[2].summary=L.connectBatteryShort
    cards[3].summary=L.lowThrottleShort
  else
    cards[1] = w:cardDef(L.connectMotor, L.connectBatteryHint, {}, nil, "esc")
  end
  cards[#cards + 1] = w:cardDef(L.throttle, L.spinHint, rows, nil, "heliBladesOff")
  cards[#cards].meter=function() return math.max(-1,math.min(1,(output()-1000)/500-1)) end
  -- The motor stays off until then, and the card says why. The read builds the cards anew when it succeeds.
  if w:escRangeOwed() then cards[#cards].summary=L.spinReadEsc
  elseif w:escTakeOpen() and not calibrating then
    local family,way=w:escFamily(),w.rangeChoice
    if way=="asserted" then cards[#cards].summary=L.rangeManualShort
    -- Values to check are only there where an ESC with such a range was read.
    elseif w.escTake.lost and family and family.range and w.escParams and w.escParams.block then cards[#cards].summary=L.rangeChanged
    elseif way=="from_esc" or way=="esc_link" and w.escRangeExpected then cards[#cards].summary=L.spinReadEsc
    else cards[#cards].summary=L.rangeChoiceShort end
  -- The range written into the ESC is not there any more, and the calibration is not on offer on this way.
  elseif w.data.motor_config.motor_pwm_protocol==0 and w.rangeChoice=="esc_link" and w.escResultKey=="rangeChanged"
    and not w:rangeConfirmed() then cards[#cards].summary=L.rangeChanged
  end
  w.validate = function() return w:ack("motorDirection") end
  cards[#cards + 1] = w:cardDef(L.motorDirection, L.motorDirectionHint, { w:check("motorDirection", L.directionCorrect) })
  return cards
end
