return function(w)
  local L = w.L
  -- w:servos() counts the PWM outputs. With bus servo output on, every mixer servo also has its bus
  -- channel, so the PWM count is no limit.
  local function busOut()
    local _, on = w:servoLayout()
    return on
  end
  w.validate = function()
    if w.rebootPending then return w:ack("unplugged") end
    if not w:motorOutputsOk() then
      w:log("warn", "connect: a motor output is missing")
      w.message = L.motorFailed; return false
    end
    local needed = #w:neededServos()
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
  -- Servos that are in are not out: a restart asked about later asks for them again.
  local connected = w:check("connected", L.servosConnected)
  local answer = connected.set
  connected.set = function(v)
    answer(v)
    if v == 2 then w.checks.unplugged = nil end
  end
  -- The swash layout cannot change within this step: the list is built once. The row is named
  -- Servos, so the value lists their output numbers only; four names did not fit one line. With bus
  -- output the numbers are those of the servos the helicopter needs, bus channel n for servo n.
  local servoNumbers = {}
  for _, i in ipairs(busOut() and w:neededServos() or w:servos()) do servoNumbers[#servoNumbers + 1] = tostring(i + 1) end
  local servoNames = table.concat(servoNumbers, ", ")
  local cards = { w:cardDef(L.plugServos, L.connectHint, {
    w:value(L.motorOutputs, function() return w:motorOutputsOk() and L.ready or L.motorFailed end),
    w:value(L.servos, function() return servoNames end),
    connected, w:check("blades", L.bladesRemoved)
  }, nil, "servo") }
  cards[1].summary=L.plugServosShort
  return cards
end
