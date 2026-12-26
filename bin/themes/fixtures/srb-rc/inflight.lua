local suite = ...

local Theme = {}

local function rgb(r, g, b, fallback)
  if lcd and type(lcd.RGB) == "function" then
    local ok, col = pcall(lcd.RGB, r, g, b)
    if ok and col then return col end
  end
  return fallback
end

local OLIVE = rgb(128, 128, 0, YELLOW)

local SrbCommon = suite.load("common.lua")

local function cfgValue(key, fallback, state)
  local cfg = state and state.themeConfig or nil
  local value = cfg and cfg[key] or nil
  if type(value) == "number" then
    return value
  end
  return fallback
end

local function isCompactDisplay(state)
  local w = tonumber(state and state.zoneW) or tonumber(LCD_W)
  return not (w and w >= 760)
end

-- The link box's unit. The search for the link sensor ends in 1RSS and 2RSS (lib/sensors.lua),
-- which carry a signal strength in dBm rather than a quality in percent; the runtime publishes the
-- sensor that answered as state.lqSource. Printed as dB, as widgets/dashboard/fullscreen_controls.lua
-- prints the same reading. Resolved with the text, two comparisons.
local function linkUnit(_, state)
  local s = state and state.lqSource
  if s == "1RSS" or s == "2RSS" then return "dB" end
  return "%"
end

Theme.layout = { cols = 13, rows = 10, padding = 1, bgcolor = WHITE }

Theme.boxes = {
  { col = 1, row = 1, colspan = 4, rowspan = 3, type = "text", subtype = "governor", title = "GOVERNOR", titlepos = "top", titlealign = CENTER, titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, warningcolor = WHITE, activecolor = WHITE, bgcolor = OLIVE },

  { col = 1, row = 4, colspan = 2, rowspan = 3, type = "text", subtype = "telemetry", source = "pid_profile", title = "PROFILE", titlepos = "top", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 3, row = 4, colspan = 2, rowspan = 3, type = "text", subtype = "telemetry", source = "rate_profile", title = "RATE", titlepos = "top", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },

  { col = 5, row = 1, colspan = 3, rowspan = 3, type = "text", subtype = "telemetry", source = "bec_voltage", title = "BEC VOLTAGE", titlepos = "top", decimals = 1, unit = "V", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK, thresholds = { { value = function(_, state) return cfgValue("bec_warn", 6.5, state) end, textcolor = RED } } },
  { col = 5, row = 4, colspan = 3, rowspan = 3, type = "text", subtype = "telemetry", source = "esc_temp", title = "ESC TEMP", titlepos = "top", unit = "°C", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },

  { col = 8, row = 1, colspan = 3, rowspan = 3, type = "text", subtype = "telemetry", source = "link", title = "LQ", titlepos = "top", unit = linkUnit, transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 8, row = 4, colspan = 3, rowspan = 3, type = "text", subtype = "telemetry", source = "current", title = "CURRENT", titlepos = "top", unit = "A", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },

  { col = 11, row = 1, colspan = 3, rowspan = 3, type = "text", subtype = "telemetry", source = "rpm", title = "RPM", titlepos = "top", titlealign = CENTER, transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = BLACK, titlecolor = BLACK, bgcolor = WHITE },
  { col = 11, row = 4, colspan = 3, rowspan = 3, type = "time", subtype = "flight", title = "TIMER", titlepos = "top", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },

  SrbCommon.batteryBar("smartfuel", {
    col = 1,
    row = 7,
    colspan = 13,
    rowspan = 4,
    valuepaddingtop = function(_, state)
      if isCompactDisplay(state) then
        return -16
      end
      return -22
    end,
    title = "FLIGHT BATTERY",
    titlepos = "top",
    titlefont = SMLSIZE,
    font = DBLSIZE
  })
}

return Theme
