-- Whether Deck, Grid and Urban show their temperatures in the unit of Settings > Localization >
-- Temperature Unit. Offline, from the repository root:
--
--   lua5.3 bin/dashboard/verify_theme_temperature_unit.lua
--
-- Four temperatures can stand in a row or a tile of these themes: the ESC's and the flight
-- controller's, which the host has as fields, and the two BEC temperatures straight off a sensor. Each
-- comes in Celsius. The flight page, the telemetry view and the statistics are built from the shipped
-- files, full screen on 800x480, 480x320 and 480x272 and in half a zone, once per unit, and every text
-- they draw is read: in Fahrenheit no figure, range or maximum is left in Celsius, and the unit beside
-- a figure reads F. The colour of a row stays a judgement of the reading in Celsius. The altitude's own
-- setting has no part in it, nor the other way round.
--
-- Exit status: 0 green, 1 failed expectations.

local ROOT = "."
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

local function setUnits(fahrenheit, feet)
  _G.rfsuite.preferences = _G.rfsuite.preferences or {}
  _G.rfsuite.preferences.localizations = { altitude_unit = feet and 1 or 0, temperature_unit = fahrenheit and 1 or 0 }
end

local function texts(nodes, out)
  out = out or {}
  for _, n in ipairs(nodes) do
    local text = n.text
    if type(text) == "function" then text = text() end
    if type(text) == "string" then out[#out + 1] = text end
    if type(n.children) == "table" then texts(n.children, out) end
  end
  return out
end

-- The figure on its own: "80", not the 80 in "180".
local function figure(list, number)
  for _, t in ipairs(list) do
    if string.find(t, "%f[%d]" .. number .. "%f[^%d]") then return t end
  end
  return nil
end
local function exact(list, text)
  for _, t in ipairs(list) do
    if t == text then return true end
  end
  return false
end

-- Celsius beside Fahrenheit, whole. No figure of one list is one of the other.
local LIVE = { { 80, 176 }, { 47, 117 }, { 58, 136 }, { 63, 145 } }
local MOST = { { 91, 196 }, { 52, 126 }, { 66, 151 }, { 71, 160 } }
local LEAST = { { 21, 70 }, false, { 23, 73 }, { 26, 79 } }

local function newState(cfg, w, h)
  return {
    escTemp = 80, mcuTemp = 47, altitude = 1000,
    derived = { Tbec = 58, ["Tbec-"] = 23, ["Tbec+"] = 66, BecT = 63, ["BecT-"] = 26, ["BecT+"] = 71 },
    flight = { current = {}, last = { minEscTemp = 21, maxEscTemp = 91, maxMcuTemp = 52 } },
    themeConfig = cfg, zoneW = w, zoneH = h,
  }
end

local IDS = { "esc_temp", "mcu_temp", "bec_temp", "esc_bec_temp" }
local function config(theme)
  local cfg = { units = "on", temp_colors = "standard" }
  for i, id in ipairs(IDS) do
    cfg["tile" .. i], cfg["slot" .. i], cfg["value" .. i] = id, id, id
    if theme == "deck" then cfg["card" .. (i + 1)] = id end
  end
  return cfg
end

local ctx = { action = function() end, entry = function() end, keys = {} }
local SCREENS = { { 800, 480, 800, 480 }, { 480, 320, 480, 320 }, { 480, 272, 480, 272 }, { 480, 320, 240, 275 } }

for _, theme in ipairs({ "deck", "grid", "urban" }) do
  local prefix = "widgets/dashboard/themes/" .. theme
  local L = _G.rfsuite.require(prefix .. "/layout.lua")
  local View = _G.rfsuite.require(prefix .. "/telemview.lua")
  assert(type(L) == "table" and type(L.buildFlight) == "function" and type(L.buildStats) == "function"
    and type(View) == "table", theme .. ": the theme did not load")
  -- Short names, so that a caption and its unit fit together: nothing is translated here, and the
  -- untranslated marker is cut before its unit.
  for _, def in ipairs(L.SOURCES) do
    for i, id in ipairs(IDS) do
      if def.id == id then def.label = "T" .. string.char(64 + i) end
    end
  end
  for _, fahrenheit in ipairs({ false, true }) do
    setUnits(fahrenheit, false)
    local own, other = fahrenheit and 2 or 1, fahrenheit and 1 or 2
    local unit = fahrenheit and "F" or "C"

    -- The rows and tiles as the theme hands them out.
    local state = newState(config(theme), 800, 480)
    local rows = L.tileRows(state)
    for i = 1, #IDS do
      local row = rows[i]
      local at = theme .. " tile " .. IDS[i] .. " in " .. unit
      check(row.value() == tostring(LIVE[i][own]), at .. " reads " .. LIVE[i][own] .. " (" .. tostring(row.value()) .. ")")
      check(row.unit == unit, at .. " carries that unit (" .. tostring(row.unit) .. ")")
      local want = (LEAST[i] and LEAST[i][own] or "-") .. " .. " .. MOST[i][own]
      check(row.range() == want, at .. " ranges " .. want .. " (" .. tostring(row.range()) .. ")")
    end
    -- 80 C is no warning on the standard ladder, 95 C is one, in either unit.
    local calm = rows[1].color()
    state.escTemp = 200
    check(rows[1].color() ~= calm, theme .. " in " .. unit .. ": a hot ESC is coloured (control)")
    state.escTemp = 80
    check(rows[1].color() == calm, theme .. " in " .. unit .. ": 80 C is not")

    for _, z in ipairs(SCREENS) do
      _G.LCD_W, _G.LCD_H = z[1], z[2]
      local zone = { x = 0, y = 0, w = z[3], h = z[4] }
      local where = string.format("%s %dx%d in %s", theme, z[3], z[4], unit)
      local flight = texts(L.buildFlight(zone, newState(config(theme), z[3], z[4]), ctx))
      local view = {}
      View.build(view, zone, newState(config(theme), z[3], z[4]), ctx)
      view = texts(view)
      -- Every figure that belongs on a page, so that one gone missing does not pass for one converted.
      local function shows(page, list, set, from, to)
        for i = from, to do
          if set[i] then check(figure(list, set[i][own]) ~= nil, where .. ": " .. page .. " shows " .. set[i][own]) end
        end
      end
      shows("the flight page", flight, LIVE, 1, #IDS)
      if theme == "deck" then
        -- Its cards carry the range too: all four on 800x480, the two in the middle on less.
        local large = z[3] == 800
        shows("a card", flight, MOST, large and 1 or 2, large and #IDS or 3)
        shows("a card", flight, LEAST, large and 1 or 3, large and #IDS or 3)
      end
      for _, set in ipairs({ LIVE, MOST, LEAST }) do shows("the telemetry view", view, set, 1, #IDS) end
      local stats = texts(L.buildStats(zone, newState(config(theme), z[3], z[4]), ctx))
      -- The table prints the ESC temperature with one decimal.
      local highest = fahrenheit and "195.8" or "91.0"
      check(exact(stats, highest), where .. ": the statistics show the highest ESC temperature " .. highest)
      local lowest = fahrenheit and "69.8" or "21.0"
      check(exact(stats, lowest), where .. ": the statistics show the lowest ESC temperature " .. lowest)
      local bar = MOST[2][own] .. "\u{B0}" .. unit
      local barText = figure(stats, MOST[2][own])
      check(barText and string.find(barText, bar, 1, true), where .. ": the statistics' status bar reads " .. bar .. " (" .. tostring(barText) .. ")")
      check(figure(stats, MOST[2][own]) ~= nil, where .. ": the statistics show the highest MCU temperature " .. MOST[2][own])
      for name, list in pairs({ flight = flight, view = view, statistics = stats }) do
        for _, set in ipairs({ LIVE, MOST, LEAST }) do
          for i = 1, #IDS do
            local left = set[i] and figure(list, set[i][other])
            check(not left, where .. ", " .. name .. ": no " .. (set[i] and set[i][other] or "") .. " (" .. tostring(left) .. ")")
          end
        end
        -- The unit written into a text: "(C)" in Deck's captions, "52°C" in the statistics' status bar.
        for _, form in ipairs({ "(%s)", "\u{B0}%s" }) do
          local text = string.format(form, fahrenheit and "C" or "F")
          for _, t in ipairs(list) do
            check(not string.find(t, text, 1, true), where .. ", " .. name .. ": no " .. text .. " (" .. t .. ")")
          end
        end
        check(not exact(list, fahrenheit and "C" or "F"), where .. ", " .. name .. ": no unit " .. (fahrenheit and "C" or "F"))
      end
    end
  end

  -- Each setting moves its own readings only.
  setUnits(true, false)
  local cfg = config(theme)
  cfg.tile2 = "altitude"
  local rows = L.tileRows(newState(cfg, 800, 480))
  check(rows[1].unit == "F" and rows[2].unit == "m" and rows[2].value() == "1000.0", theme .. ": Fahrenheit leaves the altitude in metres")
  setUnits(false, true)
  rows = L.tileRows(newState(cfg, 800, 480))
  check(rows[1].unit == "C" and rows[1].value() == "80" and rows[2].unit == "ft" and rows[2].value() == "3281",
    theme .. ": feet leave the temperature in Celsius")
end

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
