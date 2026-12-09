return function(w)
  local L = w.L
  -- The mixer servos the helicopter needs, as w:servos() counts them: no cyclic servo without a
  -- swashplate, servo 4 for a servo tail.
  local function required()
    local swash = w.data.mixer_config.swash_type
    local list = {}
    for i = 0, (swash == 0 and 0 or swash >= 5 and 2 or 3) - 1 do list[#list + 1] = i end
    if not w:motorised() then list[#list + 1] = 3 end
    return list
  end
  -- w:servos() counts the PWM outputs. With bus servo output on (STATUS counts the PWM servos and
  -- 18 bus servos), every mixer servo also has its bus channel, so the PWM count is no limit.
  local function busOut()
    local configs = w.data.servo_configurations
    return configs ~= nil and configs.servo_count > 8
  end
  w.validate = function()
    if w.rebootPending then return w:ack("unplugged") end
    if not w:motorOutputsOk() then
      w:log("warn", "connect: a motor output is missing")
      w.message = L.motorFailed; return false
    end
    local needed = #required()
    local outputs = #w:servos()
    if outputs < needed and not busOut() then
      w:log("warn", "connect: %s servo outputs, %s needed", outputs, needed)
      w.message = L.servoMissing; return false
    end
    if outputs < needed and w.logDebug then
      w:log("debug", "connect: %s PWM servo outputs, %s needed: the bus servos carry them", outputs, needed)
    end
    return w:ack("connected") and w:ack("blades")
  end
  if w.rebootPending then
    return { w:cardDef(L.cardRestart, L.rebootGateHint, {
      w:check("unplugged", L.servosUnplugged),
      w:value(L.reboot, function() return L.required end)
    }, nil, "servo") }
  end
  -- The swash layout cannot change within this step: the list is built once. The row is named
  -- Servos, so the value lists their output numbers only; four names did not fit one line. With bus
  -- output the numbers are those of the servos the helicopter needs, bus channel n for servo n.
  local servoNumbers = {}
  for _, i in ipairs(busOut() and required() or w:servos()) do servoNumbers[#servoNumbers + 1] = tostring(i + 1) end
  local servoNames = table.concat(servoNumbers, ", ")
  local cards = { w:cardDef(L.plugServos, L.connectHint, {
    w:value(L.motorOutputs, function() return w:motorOutputsOk() and L.ready or L.motorFailed end),
    w:value(L.servos, function() return servoNames end),
    w:check("connected", L.servosConnected), w:check("blades", L.bladesRemoved)
  }, nil, "servo") }
  cards[1].summary=L.plugServosShort
  return cards
end
