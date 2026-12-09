-- An arm-fitting introduction precedes one direction and centre card per servo; with bus servo
-- output on, a choice of the servo outputs sits between them. Every
-- servo is held at centre while the current servo is tested and nudged in microseconds.
return function(w)
  local L = w.L
  local TEST = 400 -- override units: 1000 is 50 degrees on a PWM servo
  local FAR = 100  -- a centre further than this from the band's should move the arm a spline
  w.servoTest = w.servoTest or {}
  local t = w.servoTest
  -- With bus servo output on, the flight controller counts its PWM servos and then 18 bus servos,
  -- and bus servo n follows mixer servo n as PWM servo n does. Which of the two has a servo cannot
  -- be read, so the pilot picks; bus by default. A bus servo takes its override at the raw index
  -- 8 + n and its record at the packed index PWM count + n, the two index spaces
  -- app/pages/setup/servos/bus/page.lua describes.
  local count = w.data.servo_configurations.servo_count
  local busOut = count > 8
  local pwmCount = busOut and count - 18 or count
  local function onBus() return busOut and w.servoOutputs ~= "pwm" end
  -- The override index and the record index of the output that mixer servo n drives here.
  local function overrideIndex(n) return onBus() and 8 + n or n end
  local function recordIndex(n) return onBus() and pwmCount + n or n end
  -- The mixer servos the cards are for. w:servos() counts the PWM outputs, and the other steps
  -- rely on that; on the bus every mixer servo has its channel, so the swash type and the tail
  -- decide, whatever the PWM count (a PWM index past it would name a bus record instead).
  -- The mixer servos the helicopter needs; on the bus every one of them has its channel.
  local function required()
    local swashType = w.data.mixer_config.swash_type
    local cyclic = swashType == 0 and 0 or (swashType == 5 or swashType == 6) and 2 or 3
    local list = {}
    for i = 0, cyclic - 1 do list[#list + 1] = i end
    if not w:motorised() then list[#list + 1] = 3 end
    return list
  end
  local function identities()
    if not onBus() then
      -- A PWM index at or past the PWM count would name a bus record in the packed table.
      local list = {}
      for _, i in ipairs(w:servos()) do if i < pwmCount then list[#list + 1] = i end end
      return list
    end
    return required()
  end
  local roles = {
    { L.rolePitch, L.roleRoll, L.roleCollective },
    { L.roleCentreLine, L.roleLeft, L.roleRight },
    { L.roleCentreLine, L.roleLeft, L.roleRight },
    { L.roleCentreLine, L.roleLeft, L.roleRight },
    { L.roleFront, L.roleLeft },
    { L.roleFrontLeft, L.roleFrontRight }
  }
  local function holdAll()
    t.testing = nil
    for _, i in ipairs(identities()) do w:hold("servo", overrideIndex(i), 0) end
  end
  local function centreOf(s) return w.math.narrowServo(s.mid) and 760 or 1520 end
  local function servo(index)
    -- The record is looked up on every use: the output choice can change while the cards stand.
    local tail = index == 3
    local c = { index = index, tail = tail, title = L.servo .. " " .. (index + 1) }
    c.role = tail and L.roleTail or (roles[w.data.mixer_config.swash_type] or {})[index + 1] or ""
    c.testing = function() return t.testing == index end
    c.confirmed = function() return tail or w.checks["servoUp" .. index] == true end
    c.far = function()
      local s = w.data.servo_configurations.servos[recordIndex(index)]
      return math.abs(s.mid - centreOf(s)) > FAR
    end
    c.live = function()
      local v = w.data.servo and w.data.servo.servos and w.data.servo.servos[recordIndex(index) + 1]
      return (v and (v .. " us") or "--") .. (c.reversed() and ("  " .. L.reversed) or "")
    end
    c.reversed = function() return (w.data.servo_configurations.servos[recordIndex(index)].flags & 1) ~= 0 end
    c.status = function()
      if tail then return "" end
      if c.testing() then return L.servoQuestion end
      return c.confirmed() and L.directionOk or L.directionOpen
    end
    c.offset = function()
      local s = w.data.servo_configurations.servos[recordIndex(index)]
      return string.format(L.offsetFrom, s.mid, s.mid - centreOf(s))
    end
    c.test = function()
      if w.logTrace then w:log("trace", "servo %s test, override %s", index, overrideIndex(index)) end
      if t.testing ~= nil then w:hold("servo", overrideIndex(t.testing), 0) end
      if t.testing == index then t.testing = nil; return end
      t.testing = index
      w:hold("servo", overrideIndex(index), TEST)
    end
    c.up = function()
      w.checks["servoUp" .. index] = true
      t.testing = nil
      w:hold("servo", overrideIndex(index), 0)
    end
    -- Reversed: flip only the reverse bit and keep the test running so the change shows.
    c.down = function()
      local s = w.data.servo_configurations.servos[recordIndex(index)]
      if w.logDebug then w:log("debug", "servo %s reversed, record %s", index, recordIndex(index)) end
      s.flags = s.flags ~ 1
      w.checks["servoUp" .. index] = nil
      w:touch("servo_configurations", false, true)
    end
    c.nudge = function(delta)
      local s = w.data.servo_configurations.servos[recordIndex(index)]
      local centre = centreOf(s)
      local range = centre == 760 and 200 or 400
      local v = math.max(centre - range, math.min(centre + range, s.mid + delta))
      if v ~= s.mid then
        if w.logTrace then w:log("trace", "servo %s centre %s, record %s", index, v, recordIndex(index)) end
        s.mid = v; w:touch("servo_configurations", false, true)
      end
    end
    return c
  end
  local swash, tailServo = {}, nil
  for _, i in ipairs(identities()) do
    if i == 3 then tailServo = servo(i) else swash[#swash + 1] = servo(i) end
  end
  if w.logDebug then w:log("debug", "servo step: %s PWM servos, bus output %s", pwmCount, tostring(busOut)) end
  local function card(c)
    local d = w:cardDef(c.title .. " " .. c.role, L.servoGridHint, {}, holdAll, "servoArm")
    d.servo = c
    return d
  end
  local intro = w:cardDef(L.servoArmsTitle, L.servoArmsHint, {}, nil, "servoArm")
  intro.summary = L.servoArmsShort
  intro.instructions = string.match(L.servoArmsHint, "^[^\n]*\n(.*)$")
  -- Another output is another servo: its direction is not confirmed yet.
  local function forgetDirections()
    for i = 0, 3 do w.checks["servoUp" .. i] = nil end
  end
  -- Only with bus servo output on: which outputs the next cards work on.
  local outputs = busOut and w:cardDef(L.servoOutputsTitle, L.servoOutputsHint, {
    { kind = "choice", label = L.servoOutputsRow, values = { L.servoOutputsBus, L.servoOutputsPwm },
      get = function() return onBus() and 1 or 2 end,
      set = function(picked)
        local choice = picked == 2 and "pwm" or nil
        if choice == w.servoOutputs then return end
        w.servoOutputs = choice
        forgetDirections()
        if w.logInfo then w:log("info", "servo step works on the %s servos", choice or "bus") end
        -- With fewer PWM outputs than the helicopter needs, the two outputs have different cards.
        w.buildRequested = true; w:rebuild()
      end }
  }, nil, "servoArm") or nil
  if outputs then outputs.summary = L.servoOutputsShort end
  local cards = { intro, outputs }
  for _, c in ipairs(swash) do cards[#cards + 1] = card(c) end
  if tailServo then cards[#cards + 1] = card(tailServo) end
  -- Done as in the Configurator: every swash servo's direction is confirmed, and no centre is
  -- further than FAR from its band's centre.
  w.validate = function()
    -- Connect lets a bus helicopter through on few PWM outputs; with PWM picked here, the servos
    -- past the PWM count have no card and cannot be checked.
    if busOut and not onBus() and #swash + (tailServo and 1 or 0) < #required() then
      w.message = L.servoMissing
      if w.logInfo then w:log("info", "servo step: PWM picked, %s PWM servo outputs for %s servos", pwmCount, #required()) end
      return false
    end
    for _, c in ipairs(swash) do
      if not c.confirmed() then
        w.message = string.format(L.servoBlocked, c.title, c.role, L.servoDirectionMissing)
        if w.logInfo then w:keyMessage("servoBlocked") end
        return false
      end
    end
    for i = 2, #cards do
      local c = cards[i].servo
      if c and c.far() then
        w.message = string.format(L.servoBlocked, c.title, c.role, L.servoFar)
        if w.logInfo then w:keyMessage("servoBlocked") end
        return false
      end
    end
    return true
  end
  return cards
end
