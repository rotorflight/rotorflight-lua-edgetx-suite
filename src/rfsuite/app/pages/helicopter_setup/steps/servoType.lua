return function(w)
  local L = w.L
  local function unplugged() return w.checks.unplugged == true end
  -- Servo types per group: centre pulse (1520 us wide band, 760 us narrow band) and frame rate.
  -- The cyclic and the tail group each offer the types made for them; nothing else is offered.
  local TYPES = {
    cyclic = {
      { key = "analog", name = L.servoAnalog, mid = 1520, rate = 50 },
      { key = "digital", name = L.servoDigital, mid = 1520, rate = 165 },
      { key = "hiend-digital", name = L.servoHiendDigital, mid = 1520, rate = 333 },
      { key = "narrow-band", name = L.servoNarrowBand, mid = 760, rate = 560 },
    },
    tail = {
      { key = "digital", name = L.servoDigital, mid = 1520, rate = 200 },
      { key = "specific-digital", name = L.servoSpecificDigital, mid = 760, rate = 333 },
      { key = "hiend-specific-digital", name = L.servoHiendSpecificDigital, mid = 760, rate = 560 },
    },
  }
  local function group(tail) return tail and "tail" or "cyclic" end
  -- The frame rates a band allows by hand: wide band (1520 us) and narrow band (760 us).
  local BAND_HZ = { wide = { min = 50, max = 333 }, narrow = { min = 200, max = 560 } }
  local function band(servo) return w.math.narrowServo(servo.mid) and "narrow" or "wide" end
  -- The servos of each group, read once: the swash layout cannot change within this step, and
  -- w:servos() builds a new list, too costly for a getter the screen calls on every refresh.
  local members = { [false] = {}, [true] = {} }
  for _, index in ipairs(w:servos()) do local list = members[index == 3]; list[#list + 1] = index end
  -- The firmware's own values, 1500 us at 333 Hz, are no choice of the pilot's, on the swash as on the tail, although they
  -- fit a type of the swash. The list opens on its placeholder until a type or a frame rate is set, and the card
  -- waits for that: a rate the servo is not made for can destroy it. A pilot who wants exactly these values says
  -- so with Custom. Any other stored setting counts as chosen.
  local KEPT = { [true] = "tailServoKept", [false] = "swashServosKept" }
  local function factory(tail)
    if #members[tail] == 0 then return false end
    for _, index in ipairs(members[tail]) do
      local s = w.data.servo_configurations.servos[index]
      if s.mid ~= 1500 or s.rate ~= 333 then return false end
    end
    return true
  end
  local function untouched(tail) return not w.checks[KEPT[tail]] and factory(tail) end
  local function apply(tail, kind)
    if not w.checks.unplugged then w.message = L.confirmCheck; return end
    local preset = TYPES[group(tail)][kind]
    if not preset then w.message=L.servoHzQuick;return end
    if w.logDebug then w:log("debug", "servo type %s on %s", preset.key, group(tail)) end
    local bandChanged
    local fresh = factory(tail)
    for _, index in ipairs(members[tail]) do
      do
        local servo = w.data.servo_configurations.servos[index]
        local narrow = preset.mid == 760
        if (w.math.narrowServo(servo.mid)) ~= narrow then
          bandChanged = true
          servo.mid, servo.min, servo.max = narrow and 760 or 1520, narrow and -250 or -700, narrow and 250 or 700
          servo.rneg, servo.rpos = narrow and 250 or 500, narrow and 250 or 500
        end
        -- Where the firmware's own values still stand, Custom chosen before or not, the type sets the centre as well; a
        -- centre trimmed since stays.
        if fresh then servo.mid = preset.mid end
        if servo.rate ~= preset.rate then w.rebootPending = true end
        servo.rate = preset.rate
      end
    end
    w:touch("servo_configurations", false, true)
    if w.refreshPulse then w.refreshPulse() end
    -- A new band changes the frame-rate field's limits: the card is built again.
    if bandChanged then w.buildRequested = true; w:rebuild() end
  end
  -- The type every servo of the group matches, or 0 when they differ or match none.
  local function current(tail)
    local result
    for _, index in ipairs(members[tail]) do
      do
        local s = w.data.servo_configurations.servos[index]
        local kind = 0
        for n, preset in ipairs(TYPES[group(tail)]) do
          if s.rate == preset.rate and (w.math.narrowServo(s.mid)) == (preset.mid == 760) then kind = n end
        end
        if result and result ~= kind then return 0 end
        result = kind
      end
    end
    return result or 0
  end
  -- Whether every servo of the group has the same band and frame rate (a single setting).
  local function uniform(tail)
    local first = w.data.servo_configurations.servos[members[tail][1]]
    for _, index in ipairs(members[tail]) do
      local s = w.data.servo_configurations.servos[index]
      if s.rate ~= first.rate or band(s) ~= band(first) then return false end
    end
    return first ~= nil
  end
  -- Custom is always listed: it is what servos matching no type show, a hand-set frame rate
  -- among them; picking it changes nothing. Servos that differ open on the neutral placeholder.
  local function row(tail, label)
    local values = {}
    for n, preset in ipairs(TYPES[group(tail)]) do values[n] = preset.name end
    values[#values + 1] = L.servoCustom
    local custom = #values
    return { kind = "choice", label = label, enabled = unplugged, values = values, allowUnset = true,
      get = function()
        if untouched(tail) then return 0 end
        local kind = current(tail)
        if kind == 0 and uniform(tail) then return custom end
        -- Kept on purpose, the firmware's values read Custom, not the type they happen to fit.
        if w.checks[KEPT[tail]] == "values" then return custom end
        return kind
      end,
      set = function(v)
        local fresh, kept = untouched(tail), w.checks[KEPT[tail]]
        if v < custom and values[v] then apply(tail, v) end
        if v == custom then
          if fresh then w.checks[KEPT[tail]] = "values" end
        elseif values[v] and unplugged() then w.checks[KEPT[tail]] = true end
        -- The placeholder leaves the list with the first choice, and the caption follows a Custom taken back.
        if kept ~= w.checks[KEPT[tail]] then w.buildRequested = true; w:rebuild() end
      end }
  end
  -- The frame rate by hand, within the band the group is on. Writes every servo of the group.
  local function rateRow(tail)
    local first = function() return w.data.servo_configurations.servos[members[tail][1]] end
    local range = BAND_HZ[band(first())]
    return { kind = "number", label = L.servoFrameRate, min = range.min, max = range.max,
      enabled = function() return unplugged() and uniform(tail) end,
      get = function() return first().rate end,
      set = function(v)
        if not w.checks.unplugged then w.message = L.confirmCheck; return end
        local r = BAND_HZ[band(first())]
        if v < r.min or v > r.max then return end
        local fresh = untouched(tail)
        for _, index in ipairs(members[tail]) do
          local servo = w.data.servo_configurations.servos[index]
          if servo.rate ~= v then servo.rate = v; w.rebootPending = true end
        end
        w.checks[KEPT[tail]] = true
        w:touch("servo_configurations", false, true)
        if w.refreshPulse then w.refreshPulse() end
        -- The type list shows its placeholder for the firmware's own values alone.
        if fresh ~= untouched(tail) then w.buildRequested = true; w:rebuild() end
      end }
  end
  -- The type to picture: the matched one, or for a hand-set rate the nearest type of its band.
  local function shownType(tail)
    local kind = current(tail)
    if untouched(tail) then return nil end
    if kind > 0 or not uniform(tail) then return TYPES[group(tail)][kind] end
    local first = w.data.servo_configurations.servos[members[tail][1]]
    local best, diff
    for _, preset in ipairs(TYPES[group(tail)]) do
      if (preset.mid == 760) == (band(first) == "narrow") then
        local d = math.abs(preset.rate - first.rate)
        if not diff or d < diff then best, diff = preset, d end
      end
    end
    return best
  end
  -- The picture and its caption: the type's servo picture with its name and values, or, while no
  -- type is chosen, the live pulse train of what the servos hold. Texts change only with the setting.
  local function captions(tail, indices)
    local shownKey, long, short
    return function(isShort)
      local first = w.data.servo_configurations.servos[indices[1]]
      local kind = current(tail)
      local key = (kind * 10000 + first.rate) * 10000 + first.mid
      if key ~= shownKey then
        local preset = TYPES[group(tail)][kind]
        local name = untouched(tail) and L.servoNoType or w.checks[KEPT[tail]] == "values" and L.servoCustom or preset and preset.name or uniform(tail) and L.servoCustom or L.servoNoType
        local values = string.format(L.servoSpec, first.mid, first.rate)
        shownKey, long, short = key, name .. "\n" .. values, name .. "  " .. values
      end
      return isShort and short or long
    end
  end
  -- Geometry correction is bit 1; bit 0 reverses the servo. The firmware reads it on every servo
  -- update, so it is written without a restart. A group whose servos disagree has no single
  -- answer: the list then opens on its placeholder.
  local function geometryRow(indices)
    return {kind="choice",label=L.geometryCorrection,values={L.off,L.on},allowUnset=true,
      get=function()
        local result
        for _,index in ipairs(indices) do
          local on=(w.data.servo_configurations.servos[index].flags & 2)~=0 and 2 or 1
          if result and result~=on then return 0 end
          result=on
        end
        return result or 0
      end,
      set=function(v)
        if v~=1 and v~=2 then return end
        for _,index in ipairs(indices) do
          local s=w.data.servo_configurations.servos[index]
          s.flags=v==2 and (s.flags | 2) or (s.flags & ~2)
        end
        w:touch("servo_configurations",false,true)
      end}
  end
  -- One card per group: the servo type and its geometry correction (a motorised tail has neither).
  local cards={}
  for _,tail in ipairs({false,true}) do
    local indices=members[tail]
    if #indices>0 and not (tail and w:motorised()) then
      local rows={w:check("unplugged",L.servosUnplugged),row(tail,tail and L.tailServo or L.cyclicServos),rateRow(tail),geometryRow(indices)}
      local card=w:cardDef(tail and L.tailServo or L.cyclicServos,L.servoHzHint.."\n"..L.geometryHint,rows,nil,"pulses")
      card.summary=function() return unplugged() and L.servoCardQuick or L.servoUnpluggedRequired end
      card.missing=function() return untouched(tail) and (tail and L.tailServoTypeMissing or L.swashServoTypeMissing) or nil end
      card.servoIndex,card.servoIndices=indices[1],indices
      local text = captions(tail, indices)
      card.caption, card.captionShort = function() return text(false) end, function() return text(true) end
      card.captionLines, card.wideText = 2, true
      -- The type's picture while the group matches a type, else the nearest type of its band.
      card.servoPicture=function()
        local preset = shownType(tail)
        return preset and ("servo-" .. group(tail) .. "-" .. preset.key) or nil
      end
      cards[#cards+1]=card
    end
  end
  if #cards==0 then cards[1]=w:cardDef(L.cardNoServos,L.servoTypeHint,{w:value(L.servo,function() return L.unavailable end)},nil,"servo") end
  return cards
end
