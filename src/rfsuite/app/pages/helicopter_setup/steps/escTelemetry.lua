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
  -- The check: what arrives over the protocol and the port. While nothing does, both can be changed right here, the same
  -- settings as in the Motor step. The pilot chooses; no port is tried by itself.
  local config=w.data.esc_sensor_config
  local wire=not castle and w:escUsesPort()
  local function arrives() local m=motor(); return m and (m.voltage>0 or m.temperature>0) end
  if w.escResume then
    -- After the restart from this card a changed port or protocol is on trial.
    if w.escPickEdited and wire then w.escPortNew="new" end
    w.escPickEdited=nil
  end
  if not wire then w.escShown=nil elseif not w.escShown then w.escShown=arrives() and "values" or "pick" end
  local function testing() return w.trial and not w.trial.success end
  local rows={}
  if castle or config.protocol>0 and w.escShown~="pick" then
    rows[1]=w:value(L.escTelemetry, function()
      local m = motor()
      if not arrives() then return "--" end
      -- Some ESCs send no voltage, or it comes later than the rest: left out, not shown as 0.
      local volts, degrees = m.voltage > 0 and w.powerFields.reading(m.voltage, 1000, "V"), m.temperature > 0 and string.format("%.1f°C", m.temperature / 10)
      return volts and degrees and volts .. ", " .. degrees or volts or degrees
    end)
    if wire and w:escAnswer() then rows[2]=w:value(L.escSettings, function() return w:escAnswer() or "--" end) end
  end
  local function edited(row)
    local set=row.set
    -- Not while a wiring is under test or one that was found waits to be saved: it belongs to the port and protocol it ran on.
    row.enabled=function() return w.trial==nil end
    row.set=function(v)
      if w.trial then return end
      local before=row.get()
      -- First, so that the wiring a new protocol sets for itself stands on top.
      if v~=before then w:escForgetFound() end
      set(v)
      if row.get()~=before then w.escPickEdited=true end
    end
    rows[#rows+1]=row
  end
  if not castle and w.escShown~="values" then
    edited(w:escProtocolRow())
    if wire then edited(w:port(L.port,1024)) end
  end
  if wire then
    -- After a find the button detects again: what was found goes, the settings from before come back first.
    rows[#rows+1]=w:button(function() return testing() and L.cancelDetect or L.detectWiring end,
      function()
        local again=not testing()
        if w.trial then w:stopTrial(true) end
        if again then w:startTrial("esc_sensor_trial") end
      end,
      function() return w.trial ~= nil or w:canDetect(1024) end)
  end
  -- Offered while one is owed, and while nothing arrives: a restart left out in an earlier visit is known to nobody, and
  -- its save also puts the ESC telemetry feature right. Not while the detection runs: the flight controller holds a wiring
  -- under test then.
  -- The same place reads the ESC again after it did not answer; a restart that is owed comes first.
  local function owed() return w.rebootPending or w.trial and w.trial.success end
  local function again() return w.escShown=="values" and not owed() and w:escAnswer()==L.escAnswerNone end
  local last=w:button(function() return again() and L.escReadAgain or L.saveReboot end,
    function() if again() then w:readEsc() else w:reboot() end end,
    function()
      if again() then return w:escLinkReady() and true or false end
      return not testing() and not w.escBusy and not (w.escParams and w.escParams.changes) and (not wire or w:escPort()~=nil)
    end)
  last.visible=function() return owed() and true or again() or w.escShown~="values" and not arrives() end
  rows[#rows+1]=last
  cards[2]=w:cardDef(L.telemetryCheck,castle and L.castleTelemetryHint or L.escCheckHelp,rows)
  cards[2].fitRows=true
  -- A protocol chosen here without its port stays on this card: the cards behind it save as well.
  cards[2].missing=function() return w.escPickEdited and w:escUsesPort() and not w:escPort() and L.escCheckNoPort or nil end
  cards[2].summary=function()
    if w.trial and w.trial.telemetryOnly then return L.escCheckTelemetryOnly end
    if w.escParams and w.escParams.changes then return L.escRestart end
    -- What was changed here comes first: values that arrive now still come over the setting from before.
    if wire and not w:escPort() then return L.escCheckNoPort end
    if w.escPickEdited and (next(w.dirty) or w.rebootPending) and not w.trial then return L.escCheckSave end
    if w.escShown=="values" and w.escLostAt and getTime()-w.escLostAt>300 then return L.escCheckWait end
    if w.escShown=="values" or arrives() then
      return owed() and L.telemetryArrivesSave or wire and w:escAnswer()==L.escAnswerNone and L.escCheckNoAnswer or L.telemetryArrives
    end
    if castle then return L.castleTelemetryHint end
    if owed() then return L.escCheckSave end
    if config.protocol==0 then return L.escCheckOff end
    if not wire then return L.telemetryCheckShort end
    -- The flight controller itself asks most ESCs only five seconds after its start.
    if not w.escWaitAt or getTime()-w.escWaitAt<1000 then return L.escCheckWait end
    return w.escPortNew=="new" and L.escCheckAgain or L.escCheckNone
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
