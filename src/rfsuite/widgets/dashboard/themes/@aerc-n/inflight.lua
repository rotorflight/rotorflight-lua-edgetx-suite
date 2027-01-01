local Theme = {}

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

-- The max label sits in the arc opening, 300 px into the tile, where the zone is wide and tall
-- enough for it; elsewhere that spot falls below the screen or onto the title, so the label goes
-- to the bottom of the tile, above the title, centred.
local function maxInArcOpening(state)
  local h = tonumber(state and state.zoneH)
  return not isCompactDisplay(state) and h ~= nil and h >= 360
end

local function maxPosition(_, state)
  if maxInArcOpening(state) then return "top" end
  return "bottom"
end

local function maxPaddingSide(_, state)
  if maxInArcOpening(state) then return nil end
  return 0
end

Theme.layout = { cols = 6, rows = 12, padding = 1, bgcolor = WHITE }

Theme.boxes = {
  -- Left: RPM Arc Gauge
  {
    col = 1,
    colspan = 2,
    row = 1,
    rowspan = 12,
    type = "gauge",
    subtype = "arc",
    source = "rpm",
    arcmax = true,
    title = "@i18n(widgets.dashboard.headspeed):upper()@",
    titlepos = "bottom",
    min = function(_, state) return cfgValue("rpm_min", 0, state) end,
    max = function(_, state) return cfgValue("rpm_max", 3000, state) end,
    unit = "",
    transform = "floor",
    bgcolor = BLACK,
    titlecolor = COLOR_THEME_DISABLED,
    textcolor = WHITE,
    fillbgcolor = COLOR_THEME_SECONDARY2,
    maxtextcolor = YELLOW,
    maxfont = SMLSIZE,
    maxposition = maxPosition,
    maxalign = CENTER,
    maxpaddingtop = 300,
    maxpaddingbottom = 26,
    maxpaddingleft = maxPaddingSide,
    maxpaddingright = maxPaddingSide,
    thresholds = {
      { value = 500, fillcolor = BLUE },
      { value = 2000, fillcolor = GREEN },
      { value = 3000, fillcolor = YELLOW },
      { value = 10000, fillcolor = RED }
    }
  },

  -- Center top: Flight time
  {
    col = 3,
    colspan = 2,
    row = 1,
    rowspan = 2,
    type = "time",
    subtype = "flight",
    valueposition = "center",
    valuepaddingtop = function(_, state)
      if isCompactDisplay(state) then
        return -18
      end
      return -22
    end,
    bgcolor = BLACK,
    titlecolor = COLOR_THEME_DISABLED,
    textcolor = YELLOW
  },

  -- Center: BEC Voltage vertical
  {
    col = 3,
    colspan = 2,
    row = 3,
    rowspan = 10,
    type = "gauge",
    subtype = "bar",
    source = "bec_voltage",
    gaugeorientation = "vertical",
    battery = true,
    batterysegments = 5,
    title = "@i18n(widgets.dashboard.voltage):upper()@",
    titlepos = "bottom",
    decimals = 1,
    unit = "V",
    valueposition = "center",
    valuealign = CENTER,
    gaugepaddingtop = 6,
    gaugepaddingleft = 4,
    gaugepaddingright = 4,
    gaugepaddingbottom = 5,
    bgcolor = BLACK,
    fillbgcolor = COLOR_THEME_SECONDARY2,
    titlecolor = COLOR_THEME_DISABLED,
    textcolor = WHITE,
    min = function(_, state) return cfgValue("bec_min", 3.0, state) end,
    max = function(_, state) return cfgValue("bec_max", 13.0, state) end,
    thresholds = {
      { value = function(_, state) return cfgValue("bec_warn", 6.0, state) end, fillcolor = RED },
      { value = 8.0, fillcolor = YELLOW },
      { value = 1000, fillcolor = GREEN }
    }
  },

  -- Right: Throttle Arc Gauge
  {
    col = 5,
    colspan = 2,
    row = 1,
    rowspan = 12,
    type = "gauge",
    subtype = "arc",
    source = "throttle_percent",
    arcmax = true,
    title = "@i18n(widgets.dashboard.throttle):upper()@",
    titlepos = "bottom",
    min = 0,
    max = 100,
    unit = "%",
    transform = "floor",
    bgcolor = BLACK,
    titlecolor = COLOR_THEME_DISABLED,
    textcolor = WHITE,
    fillbgcolor = COLOR_THEME_SECONDARY2,
    maxtextcolor = YELLOW,
    maxfont = SMLSIZE,
    maxposition = maxPosition,
    maxalign = CENTER,
    maxpaddingtop = 300,
    maxpaddingbottom = 26,
    maxpaddingleft = maxPaddingSide,
    maxpaddingright = maxPaddingSide,
    value_offset_y = function(_, state)
      if isCompactDisplay(state) then
        return 6
      end
      return 0
    end,
    thresholds = {
      { value = 89, fillcolor = BLUE },
      { value = 100, fillcolor = GREEN }
    }
  }
}

return Theme
