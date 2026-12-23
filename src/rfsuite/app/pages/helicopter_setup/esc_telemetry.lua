-- The one card that sets the ESC telemetry: the protocol, the port and the two-way link.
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
  local rows, summary = { protocol }, L.escTelemetryHint
  if w:escUsesPort() then
    local port = w:port(L.port, 1024)
    rows[2] = port
    -- No port is taken by itself: where the wire is plugged in, only the pilot can see. The free ones are named as the
    -- board prints them, and the one a board prints as its telemetry port first of all.
    if port.get() == 0 and port.values[1] ~= L.noPort then
      -- Those with a printed name, or all where the board has none; six at most, the list below has every one.
      local names, plain = {}, {}
      for _, value in ipairs(port.values) do
        local name = string.match(value, "^(.-) %[")
        if name == "TELEM" then table.insert(names, 1, string.format(L.escPortMeant, name))
        elseif name then names[#names + 1] = name else plain[#plain + 1] = value end
      end
      if #names == 0 then names = plain end
      if #names > 6 then names = { names[1], names[2], names[3], names[4], names[5], names[6] .. " ..." } end
      local free = L.escTelemetryHint .. " " .. string.format(L.escPortFree, table.concat(names, ", "))
      summary = function() return port.get() == 0 and free or L.escTelemetryHint end
    end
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
