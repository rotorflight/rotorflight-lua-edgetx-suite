-- The one card that sets the ESC telemetry: the protocol, the port and whether the ESC can be set up over it.
-- It belongs to the Motor step; the ESC telemetry step only checks what arrives.
return function(w, cards)
  local L = w.L
  local config = w.data.esc_sensor_config
  if w.data.motor_config.motor_pwm_protocol == 9 then
    cards[#cards + 1] = w:cardDef(L.escTelemetry, L.castleTelemetryHint, {
      w:value(L.protocol, function() return "Castle Link" end)
    })
    return
  end
  local protocol = w:enum("esc_sensor_config", "protocol", L.protocol, w:telemetryProtocols(), true)
  local choose = protocol.set
  protocol.set = function(v)
    local previous = config.protocol
    choose(v)
    if config.protocol ~= previous then w:escProtocolChosen(previous) end
  end
  local rows, summary = { protocol }, L.escTelemetryHintOff
  if w:escUsesPort() then
    -- No port is taken by itself: where the wire is plugged in, only the pilot can see. The row lists the free ones.
    rows[2], summary = w:port(L.port, 1024), L.escTelemetryHint
    if w:escFamily() then
      rows[3] = { kind = "toggle", label = L.escTwoWay, values = { L.no, L.yes },
        get = function() return config.half_duplex == 1 and 2 or 1 end,
        set = function(v) if v == 2 then w:escUseHalfDuplex() else w:escHalfDuplexOff() end end }
    end
  end
  local card = w:cardDef(L.escTelemetry, L.escTelemetryHelp, rows)
  card.summary = summary
  cards[#cards + 1] = card
end
