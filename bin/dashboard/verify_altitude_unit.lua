-- Checks that the dashboard's altitude readouts follow Settings > Localization > Altitude Unit,
-- offline:
--
--   lua5.3 bin/dashboard/verify_altitude_unit.lua
--
-- The altitude and the GPS altitude are readings in metres. With the unit on Meter (0, the default)
-- every readout prints what it printed before; on Feet (1) it prints the same altitude in whole feet,
-- followed by "ft":
--
--   1. the text boxes (telemetry and stats), the gauge bar and the gauge arc, rendered through their
--      objects the way the reactive sweep calls the label getters; the fill of the bar stays where
--      the metres put it;
--   2. every shipped page with an altitude box (@AERC, @AERC Nitro and @Kevd post-flight), built
--      through the engine, at full screen and in narrower widget zones on 800x480, 480x320 and
--      480x272: the box reads in feet, and for every whole-metre altitude up to 304 m the feet text
--      fits its label wherever the metre text fitted, in EdgeTX's own advance widths;
--   3. Deck, Grid and Urban with their value positions, telemetry view tiles and statistics set to
--      the altitude and the GPS altitude: in feet no figure, range or maximum still shows metres,
--      and the unit beside the caption reads ft. In metres the same pages read as before;
--   4. a figure in whole feet is no wider than the same altitude in metres at one decimal, the
--      shape those three themes size their rows for;
--   5. a text box naming a source other than the altitude never reads the setting, while one whose
--      source is a function still converts.
--
-- The accounting stubs supply EdgeTX and the module loader. Exit status: 0 green, 1 failed
-- expectations.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.install(ROOT)
Stubs.reset()

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  end
end

local FT = 3.28084

local function setUnit(feet)
  _G.rfsuite.preferences = _G.rfsuite.preferences or {}
  _G.rfsuite.preferences.localizations = { altitude_unit = feet and 1 or 0, temperature_unit = 0 }
end

local function walk(nodes, visit)
  for _, n in ipairs(nodes) do
    visit(n)
    if type(n.children) == "table" then walk(n.children, visit) end
  end
end

-- Every text a tree draws, a getter's answer included.
local function texts(nodes)
  local out = {}
  walk(nodes, function(n)
    local text = n.text
    if type(text) == "function" then text = text() end
    if type(text) == "string" then out[#out + 1] = text end
  end)
  return out
end

local function has(list, pattern, plain)
  for _, t in ipairs(list) do
    if string.find(t, pattern, 1, plain) then return t end
  end
  return nil
end

-- A label that reads `text` and nothing more.
local function exact(list, text)
  for _, t in ipairs(list) do
    if t == text then return true end
  end
  return false
end

local Text = _G.rfsuite.require("widgets/dashboard/objects/text.lua")
local Gauge = _G.rfsuite.require("widgets/dashboard/objects/gauge.lua")
local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
assert(type(Text) == "table" and type(Gauge) == "table" and type(Engine) == "table", "dashboard objects did not load")

-- 1. The objects. 123.4 m live, 150.2 m the flight's highest, 512.3 m above sea level by GPS.
local RECT = { x = 0, y = 0, w = 300, h = 120 }
local function newState()
  return { altitude = 123.4, derived = { altitude = 123.4, GAlt = 512.3 },
    flight = { current = {}, last = { maxAltitude = 150.2 } }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 } }
end
local OBJECTS = {
  { "stats max altitude, floored", Text,
    { type = "text", subtype = "stats", stattype = "max", unit = "m", source = "altitude", transform = "floor" },
    "150m", "492ft" },
  { "stats max altitude, one decimal", Text,
    { type = "text", subtype = "stats", stattype = "max", unit = "m", source = "altitude", decimals = 1 },
    "150.2m", "493ft" },
  { "telemetry altitude", Text, { type = "text", subtype = "telemetry", source = "altitude", unit = "m", decimals = 1 },
    "123.4m", "405ft" },
  { "telemetry GPS altitude", Text, { type = "text", subtype = "telemetry", source = "GAlt", unit = "m", decimals = 1 },
    "512.3m", "1681ft" },
  { "gauge bar max altitude", Gauge,
    { type = "gauge", subtype = "bar", source = "altitude", stattype = "max", unit = "m", min = 0, max = 150 },
    "150m", "493ft" },
  { "gauge bar, vertical", Gauge,
    { type = "gauge", subtype = "bar", gaugeorientation = "vertical", source = "altitude", unit = "m", min = 0, max = 300 },
    "123m", "405ft" },
  { "gauge arc", Gauge,
    { type = "gauge", subtype = "arc", source = "altitude", unit = "m", min = 0, max = 300, decimals = 1 },
    "123.4m", "405ft" },
}
for _, case in ipairs(OBJECTS) do
  local name, mod, box, metres, feet = case[1], case[2], case[3], case[4], case[5]
  for _, useFeet in ipairs({ false, true }) do
    setUnit(useFeet)
    local nodes = {}
    mod.render(nodes, RECT, box, newState())
    local list = texts(nodes)
    local want = useFeet and feet or metres
    check(exact(list, want), string.format("%s in %s reads %s (%s)", name, useFeet and "feet" or "metres",
      want, table.concat(list, " | ")))
    if useFeet then
      check(has(list, "%d+%.?%d*m$") == nil, name .. " in feet prints no metres (" .. table.concat(list, " | ") .. ")")
    end
  end
end

-- Before the first reading the box draws its dashes with the unit it will print the reading in.
for _, useFeet in ipairs({ false, true }) do
  setUnit(useFeet)
  local nodes = {}
  local st = newState()
  st.derived.altitude = nil
  Text.render(nodes, RECT, { type = "text", subtype = "telemetry", source = "altitude", unit = "m", decimals = 1 }, st)
  local want = useFeet and "--ft" or "--m"
  check(exact(texts(nodes), want), "telemetry altitude without a reading reads " .. want .. " ("
    .. table.concat(texts(nodes), " | ") .. ")")
end

-- A temperature box, which the altitude unit does not touch. (An arc labels its flight maximum only
-- for the sources objects/gauge.lua lists in GAUGE_MAX_SOURCES, and the altitude is not one.)
do
  setUnit(true)
  local nodes = {}
  local st = newState()
  st.derived.esc_temp = 61
  Text.render(nodes, RECT, { type = "text", subtype = "telemetry", source = "esc_temp", transform = "floor" }, st)
  check(has(texts(nodes), "61°C", true) ~= nil, "an ESC temperature box keeps its reading with the altitude in feet")
end

-- The bar's fill is a fraction of the range the theme gives in metres, so it is the same in feet.
do
  local box = { type = "gauge", subtype = "bar", source = "altitude", stattype = "max", unit = "m", min = 0, max = 300 }
  local widths = {}
  for _, useFeet in ipairs({ false, true }) do
    setUnit(useFeet)
    local nodes = {}
    Gauge.render(nodes, RECT, box, newState())
    local w
    walk(nodes, function(n)
      if n.type == "rectangle" and (type(n.size) == "function" or type(n.w) == "function") and w == nil then
        if type(n.size) == "function" then w = n.size() else w = n.w() end
      end
    end)
    widths[#widths + 1] = w
  end
  check(widths[1] ~= nil and widths[1] == widths[2], string.format("gauge bar fill is %s in metres and %s in feet",
    tostring(widths[1]), tostring(widths[2])))
end

-- EdgeTX's advance widths, for the fit checks of sections 2 and 4.
local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
-- STDSIZE is not in that table; its advances, read the same way from EdgeTX's
-- radio/src/fonts/lvgl/<set>/lv_font_en_STD.c (adv_w / 16): digit, "m", "f", "t", ".", "-".
local stdFont = {
  std = { digit = 144 / 16, [109] = 224 / 16, [102] = 89 / 16, [116] = 84 / 16, [46] = 67 / 16, [45] = 71 / 16 },
  lrg = { digit = 198 / 16, [109] = 309 / 16, [102] = 122 / 16, [116] = 115 / 16, [46] = 93 / 16, [45] = 97 / 16 },
}
local function measure(setName, font, text)
  local set = Widths[setName]
  local byFont = { [SMLSIZE] = set.XS, [MIDSIZE] = set.L, [DBLSIZE] = set.bold_XL }
  local widths, width = byFont[font], 0
  for i = 1, #text do
    local code = string.byte(text, i)
    if widths ~= nil then
      if widths[code] == nil then return nil end
      width = width + widths[code]
    elseif font == 0 then
      width = width + (stdFont[setName][code] or stdFont[setName].digit)
    else
      return nil
    end
  end
  return math.ceil(width)
end

-- 2. The shipped post-flight altitude boxes, through the engine, full screen and in narrow zones.
do
  local zoneSets = {
    { 800, 480, "lrg", 62, { 800, 754, 400, 377 } },
    { 480, 320, "std", 45, { 480, 446, 240, 223 } },
    { 480, 272, "std", 45, { 480, 446, 240, 223 } },
  }
  local savedW, savedH = LCD_W, LCD_H
  for _, zs in ipairs(zoneSets) do
    LCD_W, LCD_H = zs[1], zs[2]
    for _, zw in ipairs(zs[5]) do
      local zh = zs[2] - zs[4]
      for _, name in ipairs({ "@aerc", "@aerc-n", "@kevd" }) do
        local theme = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/postflight.lua")
        local label = string.format("%dx%d zone %d %s post-flight", zs[1], zs[2], zw, name)
        local found = {}
        for _, useFeet in ipairs({ false, true }) do
          setUnit(useFeet)
          local state = { zoneW = zw, zoneH = zh, totalFlightSeconds = 100, flightSeconds = 10, flights = 1,
            derived = {}, flight = { current = {}, last = { maxAltitude = 150.2 } }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 } }
          -- 492.8 ft: the @AERC boxes floor it, @Kevd's gauge bar rounds it.
          local want = useFeet and ((name == "@kevd") and "493ft" or "492ft") or "150m"
          for _, n in ipairs(Engine.build({ x = 0, y = 0, w = zw, h = zh }, state, theme)) do
            if n.type == "label" and type(n.text) == "function" and n.text() == want then found[useFeet] = n end
          end
          check(found[useFeet] ~= nil, label .. " highest altitude reads " .. want)
        end
        local m, f = found[false], found[true]
        if m and f then
          local fontM = type(m.font) == "function" and m.font() or m.font
          local fontF = type(f.font) == "function" and f.font() or f.font
          check(fontM == fontF and m.w == f.w, label .. ": the label keeps its font and width in feet")
          local bad = nil
          -- The rounded figure, which is never shorter than the floored one.
          for a = 0, 304 do
            local ft = math.floor(a * FT + 0.5)
            local before = measure(zs[3], fontM, tostring(a) .. "m")
            local after = measure(zs[3], fontF, tostring(ft) .. "ft")
            if before == nil or after == nil then bad = "font " .. tostring(fontF) .. " not in the width tables" break end
            if before <= m.w and after > f.w then
              bad = string.format("%d m: %dft is %d px, the label %d px", a, ft, after, f.w)
              break
            end
          end
          check(bad == nil, label .. ": the feet text fits wherever the metre text fitted, up to 304 m (" .. tostring(bad) .. ")")
        end
      end
    end
  end
  LCD_W, LCD_H = savedW, savedH
end

-- 3. Deck, Grid and Urban.
local function themeState(config)
  return {
    altitude = 123.4, derived = { GAlt = 512.3, ["GAlt-"] = 500.1, ["GAlt+"] = 530.3 },
    flight = { current = {}, last = { maxAltitude = 150.2 } },
    themeConfig = config, zoneW = 800, zoneH = 480,
  }
end
local ctx = { action = function() end, entry = function() end, keys = {} }
local CONFIGS = {
  deck = { card2 = "altitude", card3 = "gps_alt", card4 = "altitude", value1 = "altitude", value2 = "gps_alt",
    value3 = "altitude", value4 = "gps_alt", tile1 = "altitude", tile2 = "gps_alt", units = "on" },
  grid = { slot1 = "altitude", slot2 = "gps_alt", tile1 = "altitude", tile2 = "gps_alt", units = "on" },
  urban = { slot1 = "altitude", slot2 = "gps_alt", tile1 = "altitude", tile2 = "gps_alt", units = "on" },
}
local METRES = { "123.4", "150.2", "512.3", "500.1", "530.3" }
local FEET = { "405", "493", "1681", "1641", "1740" }
for _, theme in ipairs({ "deck", "grid", "urban" }) do
  local prefix = "widgets/dashboard/themes/" .. theme
  local L = _G.rfsuite.require(prefix .. "/layout.lua")
  local View = _G.rfsuite.require(prefix .. "/telemview.lua")
  assert(type(L) == "table" and type(L.buildFlight) == "function", theme .. ": layout.lua did not load")
  -- Short captions for the two altitude rows, so that a caption and its unit fit together: the
  -- stubs translate nothing, and the untranslated marker is cut before its unit.
  local savedLabels = {}
  for _, def in ipairs(L.SOURCES) do
    if def.id == "altitude" or def.id == "gps_alt" then
      savedLabels[def] = def.label
      def.label = (def.id == "altitude") and "ALT" or "GALT"
    end
  end
  for _, useFeet in ipairs({ false, true }) do
    setUnit(useFeet)
    local unitName = useFeet and "feet" or "metres"
    local all = {}
    -- Full screen on both screen widths, and half-width zones, where Deck's cards print only the
    -- maximum under a figure (the GPS altitude's at 240 px, both at 223 px).
    for _, z in ipairs({ { 800, 480, 800, 480 }, { 480, 320, 480, 320 }, { 480, 320, 240, 275 }, { 480, 320, 223, 275 } }) do
      _G.LCD_W, _G.LCD_H = z[1], z[2]
      local zone = { x = 0, y = 0, w = z[3], h = z[4] }
      local cfg = {}
      for k, v in pairs(CONFIGS[theme]) do cfg[k] = v end
      local flight = texts(L.buildFlight(zone, themeState(cfg), ctx))
      for _, t in ipairs(flight) do all[#all + 1] = t end
      -- The flight page on its own: every value position shows an altitude here, so the unit it
      -- draws beside a caption -- a label of its own, or "(m)" on Deck -- is the altitude's.
      local where = string.format("%s %s flight page %dx%d", theme, unitName, z[3], z[4])
      local metreUnit = has(flight, "^m$") or has(flight, "%(m%)")
      local feetUnit = has(flight, "^ft$") or has(flight, "%(ft%)")
      if useFeet then
        check(metreUnit == nil, where .. " draws no unit m (" .. tostring(metreUnit) .. ")")
      else
        check(feetUnit == nil, where .. " draws no unit ft (" .. tostring(feetUnit) .. ")")
      end
      if z[3] >= 480 then
        check((useFeet and feetUnit or metreUnit) ~= nil, where .. " draws the unit " .. (useFeet and "ft" or "m"))
      end
      if type(View) == "table" and type(View.build) == "function" then
        local children = {}
        View.build(children, zone, themeState(cfg), ctx)
        for _, t in ipairs(texts(children)) do all[#all + 1] = t end
      end
      -- The tiles and the panel rows as the theme hands them out, reactive getters included.
      local rows = L.tileRows(themeState(cfg))
      if type(L.slotRows) == "function" then
        for _, r in ipairs(L.slotRows(themeState(cfg))) do rows[#rows + 1] = r end
      end
      for _, r in ipairs(rows) do
        local value = type(r.value) == "function" and r.value() or nil
        if value then all[#all + 1] = value end
        if type(r.range) == "function" then all[#all + 1] = r.range() end
        -- An altitude row's unit, told by its figure: the two altitudes read 123.4 / 405 and
        -- 512.3 / 1681.
        if value == "123.4" or value == "512.3" or value == "405" or value == "1681" then
          all[#all + 1] = "unit:" .. tostring(r.unit)
        end
      end
    end
    local want, other = useFeet and FEET or METRES, useFeet and METRES or FEET
    for i = 1, #want do
      -- 512.3 m and its range only exist where a GPS altitude is shown; every theme shows one here.
      check(has(all, want[i], true) ~= nil, string.format("%s in %s shows %s", theme, unitName, want[i]))
      check(has(all, other[i], true) == nil, string.format("%s in %s shows no %s (%s)", theme, unitName, other[i],
        tostring(has(all, other[i], true))))
      -- In feet not even the whole metres: a figure drawn in whole feet but not converted reads 150.
      if useFeet then
        local whole = "%f[%d]" .. string.match(METRES[i], "^(%d+)") .. "%f[^%d]"
        check(has(all, whole) == nil, string.format("%s in feet shows no %s m in any form (%s)", theme,
          string.match(METRES[i], "^(%d+)"), tostring(has(all, whole))))
      end
    end
    check(has(all, useFeet and "unit:ft" or "unit:m", true) ~= nil, string.format("%s in %s: the altitude rows carry the unit %s",
      theme, unitName, useFeet and "ft" or "m"))
    check(has(all, useFeet and "unit:m" or "unit:ft", true) == nil, string.format("%s in %s: no altitude row carries the other unit",
      theme, unitName))
    -- The unit as the page draws it beside a caption: "(ft)" on Deck, a label of its own elsewhere.
    local drawn = has(all, "^ft$") or has(all, "%(ft%)")
    if useFeet then
      check(drawn ~= nil, theme .. " in feet draws the unit ft beside a caption")
    else
      check(drawn == nil, theme .. " in metres draws no ft (" .. tostring(drawn) .. ")")
    end
  end
  for def, label in pairs(savedLabels) do def.label = label end
end

-- 4. Deck, Grid and Urban pick a row's font for its sample, 888.8 for both altitudes, and keep it in
-- feet. A figure in whole feet is no wider than the same altitude at one decimal in metres, from
-- -999.9 m to 9999.9 m, nor "ft" wider than "m", in each font the width tables hold: wherever the
-- metres fitted, the feet fit.
for _, setName in ipairs({ "lrg", "std" }) do
  for _, font in ipairs({ SMLSIZE, 0, MIDSIZE, DBLSIZE }) do
    local bad = nil
    for tenth = -9999, 99999 do
      local metres = string.format("%.1f", tenth / 10)
      local feet = string.format("%d", math.floor(tenth / 10 * FT + 0.5))
      if measure(setName, font, feet) > measure(setName, font, metres) then bad = metres .. " m as " .. feet .. " ft" break end
    end
    check(bad == nil, string.format("%s font %d: whole feet no wider than metres at one decimal (%s)", setName, font,
      tostring(bad)))
    check(measure(setName, font, "ft") <= measure(setName, font, "m"), string.format("%s font %d: ft no wider than m",
      setName, font))
  end
end

-- 5. Only a box that can show an altitude reads the setting. Every read of altitude_unit is
-- counted while a box is rendered and its labels are read: none for a box naming another source,
-- at least one for the altitude, the GPS altitude and a source given as a function, which may
-- resolve to either -- and that one still prints feet.
do
  local reads = 0
  local function spyUnit()
    _G.rfsuite.preferences = _G.rfsuite.preferences or {}
    local values = { altitude_unit = 1, temperature_unit = 0 }
    _G.rfsuite.preferences.localizations = setmetatable({}, { __index = function(_, key)
      if key == "altitude_unit" then reads = reads + 1 end
      return values[key]
    end })
  end
  local altitudeBySource = function() return "altitude" end
  local SPIED = {
    { "telemetry voltage", Text, { type = "text", subtype = "telemetry", source = "voltage", unit = "V", decimals = 1 }, false },
    { "telemetry ESC temperature", Text, { type = "text", subtype = "telemetry", source = "esc_temp" }, false },
    { "stats max voltage", Text, { type = "text", subtype = "stats", stattype = "max", unit = "V", source = "voltage" }, false },
    { "telemetry altitude", Text, { type = "text", subtype = "telemetry", source = "altitude", unit = "m" }, true },
    { "telemetry GPS altitude", Text, { type = "text", subtype = "telemetry", source = "GAlt", unit = "m" }, true },
    { "telemetry source by function", Text,
      { type = "text", subtype = "telemetry", source = altitudeBySource, unit = "m", decimals = 1 }, true, "405ft" },
    { "stats max altitude", Text, { type = "text", subtype = "stats", stattype = "max", unit = "m", source = "altitude" }, true },
    { "stats source by function", Text,
      { type = "text", subtype = "stats", stattype = "max", unit = "m", source = altitudeBySource }, true, "493ft" },
  }
  for _, case in ipairs(SPIED) do
    local name, mod, box, reads_setting, want = case[1], case[2], case[3], case[4], case[5]
    spyUnit()
    reads = 0
    local st = newState()
    st.derived.voltage, st.derived.esc_temp = 22.2, 61
    st.flight.last.maxVoltage = 25.1
    local nodes = {}
    mod.render(nodes, RECT, box, st)
    local list = texts(nodes)
    if reads_setting then
      check(reads > 0, name .. " reads the altitude unit (" .. reads .. " reads)")
    else
      check(reads == 0, name .. " does not read the altitude unit (" .. reads .. " reads)")
    end
    if want then
      check(exact(list, want), string.format("%s in feet reads %s (%s)", name, want, table.concat(list, " | ")))
    end
  end

  -- The stats box reads its source on every frame, so a box whose source becomes the altitude
  -- after it was rendered prints the altitude in feet from then on.
  spyUnit()
  local box = { type = "text", subtype = "stats", stattype = "max", source = "voltage",
    unit = function(b) return b.source == "voltage" and "V" or "m" end }
  local st = newState()
  st.flight.last.maxVoltage = 25.1
  local nodes = {}
  Text.render(nodes, RECT, box, st)
  local before = table.concat(texts(nodes), " | ")
  box.source = "altitude"
  local after = texts(nodes)
  check(exact(after, "493ft"), string.format("a stats box whose source becomes the altitude reads 493ft (%s, then %s)",
    before, table.concat(after, " | ")))
end

setUnit(false)
Stubs.releaseCard()
print(string.format("%d altitude unit checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
