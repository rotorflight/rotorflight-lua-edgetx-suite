return function(w)
  local L = w.L
  w.validate = function()
    w:escFamily()
    if w.escParams and (w.escParams.changes or w.escParams.restart) then w.message=L.escRestart; return false end
    return not w.escBusy
  end
  local function motor() return w.data.motor_telemetry and w.data.motor_telemetry.motors[1] end
  w.commit = function() w:fixMotor() end
  local protocols = w:telemetryProtocols()
  local castle=w.data.motor_config.motor_pwm_protocol==9
  local cards={ w:cardDef(L.connectBattery, L.telemetryBatteryHint, {}, nil, "esc") }
  -- Protocol, port and two-way link are set in the Motor step; here is only what arrives over them.
  local rows={
    w:value(L.voltage, function() local m = motor(); return m and w.powerFields.reading(m.voltage, 1000, "V") or "--" end),
    w:value(L.temperature, function() local m = motor(); return m and string.format("%.1f°C", m.temperature / 10) or "--" end),
  }
  local function arrives() local m=motor(); return m and (m.voltage>0 or m.temperature>0) end
  local chosen=w.data.esc_sensor_config.protocol>0
  local telemetry=castle or chosen and (w:hasPort(1024) or not w:escUsesPort())
  local hint=castle and L.castleTelemetryHint or not chosen and L.telemetryNone or L.telemetryCheckShort
  if not castle and w:escUsesPort() then
    hint=w:hasPort(1024) and L.telemetryCheckHint or L.telemetryNoPort
    if w:hasPort(1024) then
      rows[3]=w:button(function() return w.trial and L.cancelDetect or L.detectWiring end,
        function() if w.trial then w:stopTrial(true) else w:startTrial("esc_sensor_trial") end end,
        function() return w.trial ~= nil or w:canDetect(1024) end)
    end
  end
  cards[2]=w:cardDef(L.telemetryCheck,hint,rows)
  cards[2].fitRows=true
  if telemetry then
    -- Offered while one is owed, and while nothing arrives: a restart left out in an earlier visit is known to nobody, and
    -- its save also puts the ESC telemetry feature right.
    -- Not while the detection runs: the flight controller holds a wiring under test then.
    local function testing() return w.trial and not w.trial.success end
    local restart=w:button(L.saveReboot, function() w:reboot() end,
      function() return not testing() and not w.escBusy and not (w.escParams and w.escParams.changes) end)
    restart.visible=function() return w.rebootPending==true or not arrives() end
    rows[#rows+1]=restart
    cards[2].summary=function()
      -- While a restart is owed there is no detection: the restart comes first.
      return not arrives() and (w.rebootPending and L.pendingRestart or hint) or (w.rebootPending or w.trial and w.trial.success) and L.telemetryArrivesSave or L.telemetryArrives
    end
  end
  -- A restart from this step comes back on the check, where its result shows.
  if w.escResume then
    w.escResume, w.card = nil, #cards
    if w.logDebug then w:log("debug", "ESC telemetry resumes at card %s", w.card) end
  end
  cards[#cards+1]=w:cardDef(L.telemetryStatus,L.telemetryStatusHint,{
    w:value(L.current, function() local m = motor(); return m and w.powerFields.reading(m.current, 1000, "A") or "--" end),
    w:value(L.rpm, function() local m = motor(); return m and m.rpm or "--" end),
    w:value(L.active,function()
      local m=motor();return m and (m.voltage>0 or m.temperature>0) and L.receiving or L.noTelemetry
    end),
    w:value(L.protocol,function()
      if castle then return "Castle Link" end
      local entry=protocols[w.data.esc_sensor_config.protocol+1]
      return entry and entry[2] or L.on
    end)
  })
  w:loadModule("app/pages/helicopter_setup/power_cards.lua")(w, cards)
  w:escCards(cards)
  return cards
end
