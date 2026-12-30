-- What the views in detail take from this theme: colours for each scheme, faces one size up, closer distances, eight tiles.
local LIGHT = {
  page = 0xFFF8E7, text = 0x20160A, label = 0x5A4630, line = 0x9A7A4C, track = 0xEADBC0, mark = 0x7A5C34,
  ok = 0x2F6B2F, warning = 0x8A5200, error = 0xA82020,
  ink = 0x20160A, empty = 0xD8C49E, full = 0x7FC06A, notFull = 0xE8A050, low = 0xF0CC50, critical = 0xE8806E,
}
local DARK = {
  page = 0x1A120A, text = 0xFFF3DC, label = 0xD0B68E, line = 0x8A6E48, track = 0x33261A, mark = 0xD0B68E,
  ok = 0x8FD67A, warning = 0xF0CC50, error = 0xFF8A78,
  ink = 0x1A120A, empty = 0x9A835E, full = 0x8FD67A, notFull = 0xF0A858, low = 0xF0CC50, critical = 0xFF8A78,
}
for _, scheme in ipairs({ LIGHT, DARK }) do
  for role, hex in pairs(scheme) do scheme[role] = lcd.RGB(hex) end
end

return function(state)
  return {
    colors = state.scheme == "dark" and DARK or LIGHT,
    textStep = 1,
    spacing = 0.75,
    telemetry = { "voltage", "current", "rpm", "esc_temp", "bec_voltage", "tail_speed", "esc_status", "link" },
  }
end
