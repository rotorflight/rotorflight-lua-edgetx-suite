-- Whether the amber words of Deck, Grid and Urban can be read on their backgrounds. Offline, from the
-- repository root:
--
--   lua5.3 bin/dashboard/verify_theme_amber_text.lua
--
-- The pages are built from the shipped files with every warning up at once: an ESC status with a warning,
-- live and latched, a temperature at its warning step, the arm state with *Arm state colours* on *Amber
-- and grey*, a battery profile still to be picked, the lost connection in the statistics, the event log
-- and the ESC's verdict on the Status page. Then the colour of every label is read, and each yellow or
-- amber one is held against what it stands on, the theme's background or the filled area last drawn
-- under it, by the WCAG formula, which asks for 3 : 1 at least for large text. Bars and battery fills
-- are areas, not words, and are not judged.
--
-- Exit status: 0 green, 1 failed expectations.

local Stubs = assert(loadfile("./bin/accounting/stubs/edgetx.lua"))()
Stubs.install(".")
Stubs.reset()
-- The palette's colours as the numbers they are written as.
_G.lcd = _G.lcd or {}
_G.lcd.RGB = function(r, g, b)
  if g == nil then return r end
  return (r << 16) | (g << 8) | b
end

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  end
end

local function luminance(color)
  local sum = 0
  for i, weight in ipairs({ 0.2126, 0.7152, 0.0722 }) do
    local v = ((color >> (24 - 8 * i)) & 0xFF) / 255
    sum = sum + weight * (v <= 0.03928 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4)
  end
  return sum
end
local function contrast(a, b)
  local x, y = luminance(a), luminance(b)
  if x < y then x, y = y, x end
  return (x + 0.05) / (y + 0.05)
end
check(contrast(0x000000, 0xFFFFFF) == 21, "control: black on white is 21 : 1")
check(contrast(0xF0C000, 0xFFFFFF) < 2, "control: a bright amber on white is not readable")

-- Yellow to amber: red high, green well up, blue low.
local function isAmber(color)
  local r, g, b = (color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF
  return r >= 0x90 and g >= 0x50 and g > r * 0.4 and b < 0x60
end
check(isAmber(0xF0C000) and isAmber(0xFFFF00) and isAmber(0xA06800) and isAmber(0xFFD24A), "control: the ambers are found")
check(not (isAmber(0xE03030) or isAmber(0x20B020) or isAmber(0xF83C00) or isAmber(0xFFFFFF)), "control: nothing else is")

-- The words a tree draws in amber, each with its colour and the colour under it. `areas` holds the filled
-- rectangles and the coloured buttons drawn so far, which cover what was drawn before them; Deck's cards
-- are such buttons in full screen.
local function amberWords(nodes, out, ground, areas, dx, dy)
  areas, dx, dy = areas or {}, dx or 0, dy or 0
  for _, n in ipairs(nodes) do
    local x, y = dx + (tonumber(n.x) or 0), dy + (tonumber(n.y) or 0)
    local color = type(n.color) == "function" and n.color() or n.color
    if (n.type == "rectangle" and n.filled or n.type == "button") and type(color) == "number" then
      local w, h = n.w, n.h
      if type(n.size) == "function" then w, h = n.size() end
      areas[#areas + 1] = { x, y, x + (tonumber(w) or 0), y + (tonumber(h) or 0), color }
    elseif n.type == "label" then
      local text = type(n.text) == "function" and n.text() or n.text
      if type(color) == "number" and type(text) == "string" and text ~= "" and isAmber(color) then
        local under = ground
        -- The middle of the label's own box; a label without a size is asked at its corner.
        local px, py = x + (tonumber(n.w) or 0) / 2, y + (tonumber(n.h) or 0) / 2
        for _, area in ipairs(areas) do
          if px >= area[1] and px < area[3] and py >= area[2] and py < area[4] then under = area[5] end
        end
        out[#out + 1] = { text, color, under }
      end
    end
    if type(n.children) == "table" then amberWords(n.children, out, ground, areas, x, y) end
  end
  return out
end

local function has(words, part)
  for _, word in ipairs(words) do
    if string.find(word[1], part, 1, true) then return true end
  end
  return false
end

local ctx = { action = function() end, entry = function() end, keys = {} }
local function newState(scheme)
  local cfg = { scheme = scheme, arm_colors = "amber", temp_colors = "standard", units = "on" }
  for i = 1, 6 do
    local id = i % 2 == 1 and "esc_temp" or "esc_status"
    cfg["slot" .. i], cfg["value" .. i], cfg["tile" .. i] = id, id, id
  end
  -- Deck's cards keep their defaults; the arm card among them gives the live ESC status.
  return {
    rfConnected = true, armed = true, armedSeen = true, escTemp = 95, voltage = 24, batteryCellCount = 6,
    batteryPick = { pending = true },
    derived = { esc_status_level = 2, esc_status = "LATCHED", esc_status_live_level = 2, esc_status_live = "LIVE" },
    flight = { current = {}, last = { maxEscTemp = 95 } }, themeConfig = cfg, zoneW = 800, zoneH = 480,
    eventLog = { { kind = "armed", level = 1, time = "00:00:01" }, { kind = "disconnected", level = 2, time = "00:00:02" } },
  }
end

_G.LCD_W, _G.LCD_H = 800, 480
local ZONE = { x = 0, y = 0, w = 800, h = 480 }
for _, theme in ipairs({ "deck", "grid", "urban" }) do
  local prefix = "widgets/dashboard/themes/" .. theme
  local Common = _G.rfsuite.require(prefix .. "/common.lua")
  local L = _G.rfsuite.require(prefix .. "/layout.lua")
  local Status = _G.rfsuite.require(prefix .. "/statusview.lua")
  assert(type(Common) == "table" and type(L) == "table" and type(Status) == "table", theme .. " did not load")
  for _, scheme in ipairs({ "light", "dark" }) do
    local at = theme .. " " .. scheme
    check(Common.applyScheme(scheme) == scheme, at .. ": the scheme is applied (control)")
    local pages, bg = {}, Common.C.bg
    -- Twice: while a profile is still to be picked, a theme may ask for it in place of the arm state.
    local picked = newState(scheme)
    picked.batteryPick = nil
    pages.flight = amberWords(L.buildFlight(ZONE, newState(scheme), ctx), {}, bg)
    amberWords(L.buildFlight(ZONE, picked, ctx), pages.flight, bg)
    local offline = newState(scheme)
    offline.flightMode, offline.armed, offline.rfConnected = "offline", false, false
    pages.statistics = amberWords(L.buildStats(ZONE, offline, ctx), {}, bg)
    local children = {}
    Status.build(children, ZONE, newState(scheme), ctx)
    pages.status = amberWords(children, {}, bg)
    -- What has to be among them, or the page was not built with its warnings.
    check(has(pages.flight, "LIVE"), at .. ": the flight page warns with the live ESC status (control)")
    check(has(pages.flight, "LATCHED"), at .. ": and with the latched one in a row (control)")
    check(has(pages.flight, "95"), at .. ": and with the temperature (control)")
    check(#pages.statistics >= 1, at .. ": the statistics name the lost connection (control)")
    check(#pages.status >= 1, at .. ": the Status page warns (control)")
    check(has(pages.status, "urban_disconnected"), at .. ": and its event log does (control)")
    if theme == "deck" then
      local onCard = false
      for _, word in ipairs(pages.flight) do onCard = onCard or word[3] == Common.C.card end
      check(onCard, at .. ": a word on a card is held against the card (control)")
    end
    for name, words in pairs(pages) do
      for _, word in ipairs(words) do
        local c = contrast(word[2], word[3])
        check(c >= 3, string.format("%s %s: %s reads at %.2f : 1 (%06X on %06X)", at, name, word[1], c, word[2], word[3]))
      end
    end
  end
end

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
