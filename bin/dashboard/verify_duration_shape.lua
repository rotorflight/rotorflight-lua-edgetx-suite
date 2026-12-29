-- Checks the shape the time boxes print a duration in, offline:
--
--   lua5.3 bin/dashboard/verify_duration_shape.lua
--
-- The model's total prints as hours:minutes with an "h" at every value, in the total box and in
-- Deck, Grid and Urban (their common.lua longDuration); the flight box keeps minutes:seconds. Both
-- boxes go through objects/time.lua's Wrapper.render, and the label getter is called the way the
-- reactive sweep calls it. Every shipped postflight page with a total box is then built through the
-- engine at full screen on 800x480, 480x320 and 480x272, and the widest total it is checked for,
-- 999:59 h, is measured with the radio's own advance widths against the label it is drawn in. The
-- six pages are built again in narrower widget zones (a single widget with trims, the half-width
-- layouts): wherever the shape before this change fitted, the total fits, drawn in the box's font or
-- one size smaller.
-- Deck, Grid and Urban draw their total in their own layouts and size it for 999:59:59, the shape
-- they printed before. The new text is checked to be narrower in each of the radio's fonts, and the
-- total is measured in every view of theirs that can show it, in English and German, on the same
-- screens and zones.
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
-- The font sizes the stubs do not name, with the values the radio gives them.
_G.STDSIZE, _G.TINSIZE, _G.XLSIZE = 0, 0x200, 0x700

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  end
end

local Time = _G.rfsuite.require("widgets/dashboard/objects/time.lua")
local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
assert(type(Time) == "table" and type(Time.render) == "function", "objects/time.lua did not load")
assert(type(Engine) == "table" and type(Engine.build) == "function", "engine.lua did not load")
local Themes = {}
for _, name in ipairs({ "deck", "grid", "urban" }) do
  Themes[name] = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/common.lua")
  assert(type(Themes[name]) == "table" and type(Themes[name].longDuration) == "function",
    "themes/" .. name .. "/common.lua did not load")
end

local RECT = { x = 0, y = 0, w = 200, h = 100 }

local function shown(subtype, state)
  local nodes = {}
  Time.render(nodes, RECT, { type = "time", subtype = subtype }, state)
  for _, n in ipairs(nodes) do
    if n.type == "label" and type(n.text) == "function" then return n.text() end
  end
end

-- 1. The model's total: hours:minutes and an "h" at every value, the same string in the total box
-- and in Deck, Grid and Urban.
for _, case in ipairs({
  { 0, "0:00 h" }, { 59, "0:00 h" }, { 754, "0:12 h" }, { 3599, "0:59 h" }, { 3600, "1:00 h" },
  { 45240, "12:34 h" }, { 445506, "123:45 h" }, { 59.9, "0:00 h" }, { -5, "0:00 h" },
}) do
  local text = shown("total", { totalFlightSeconds = case[1] })
  check(text == case[2], string.format("total at %s s reads %s (%s)", tostring(case[1]), case[2], tostring(text)))
  for _, name in ipairs({ "deck", "grid", "urban" }) do
    local themed = Themes[name].longDuration(case[1])
    check(themed == case[2], string.format("%s total at %s s reads %s (%s)", name, tostring(case[1]), case[2],
      tostring(themed)))
  end
end
check(shown("total", {}) == "0:00 h", "a total not reported yet reads 0:00 h")

-- 2. The flight box keeps minutes:seconds.
check(shown("flight", { flightSeconds = 0 }) == "00:00", "flight at 0 s reads 00:00")
check(shown("flight", { flightSeconds = 754 }) == "12:34", "flight at 754 s reads 12:34")

-- 3. The two units no longer share a string: 12 h 34 min of total against 12 min 34 s of flight.
do
  local total = shown("total", { totalFlightSeconds = 45240 })
  local flight = shown("flight", { flightSeconds = 754 })
  check(total ~= flight, string.format("a 12 h 34 min total (%s) differs from a 12 min 34 s flight (%s)",
    tostring(total), tostring(flight)))
end

-- 4. Every shipped total box, at full screen on the three screen sizes: it shows the total in the
-- same shape, and 999:59 h fits its label in the font it is drawn with.
do
  local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
  local FACES = { [TINSIZE] = "XXS", [SMLSIZE] = "XS", [STDSIZE] = "STD", [MIDSIZE] = "L",
    [DBLSIZE] = "bold_XL", [XLSIZE] = "bold_LXL", [XXLSIZE] = "bold_XXL" }
  local function measure(setName, font, text)
    local widths, width = Widths[setName][FACES[font]], 0
    if widths == nil then return nil end
    for i = 1, #text do
      local code = string.byte(text, i)
      if widths[code] == nil then return nil end
      width = width + widths[code]
    end
    return width
  end

  local savedW, savedH, savedSizeText = LCD_W, LCD_H, lcd.sizeText
  -- The total box measures its text with lcd.sizeText while it builds: answer with the radio's
  -- own advance widths for the screen size under test.
  local currentSet = "lrg"
  lcd.sizeText = function(text, font)
    return measure(currentSet, font, tostring(text)) or 0, 20
  end
  local themes = { "default", "@aerc", "@aerc-n", "@kevd", "@rt-rc", "@rt-rc-n" }
  for _, screen in ipairs({ { 800, 480, "lrg" }, { 480, 320, "std" }, { 480, 272, "std" } }) do
    LCD_W, LCD_H = screen[1], screen[2]
    currentSet = screen[3]
    for _, name in ipairs(themes) do
      local label = string.format("%dx%d %s", screen[1], screen[2], name)
      local theme = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/postflight.lua")
      local state = { zoneW = screen[1], zoneH = screen[2], totalFlightSeconds = 445506, flightSeconds = 754,
        flights = 7, derived = {}, flight = { current = {}, last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 } }
      local nodes = Engine.build({ x = 0, y = 0, w = screen[1], h = screen[2] }, state, theme)
      local node
      for _, n in ipairs(nodes) do
        if n.type == "label" and type(n.text) == "function" and n.text() == "123:45 h" then node = n end
      end
      check(node ~= nil, label .. " post-flight total reads 123:45 h")
      if node then
        local font = node.font
        if type(font) == "function" then font = font() end
        local width = measure(screen[3], font, "999:59 h")
        check(width ~= nil, label .. " the total's font is one the width tables hold (" .. tostring(font) .. ")")
        if width then
          check(width <= node.w, string.format("%s 999:59 h fits the total's label (%d of %d px)", label, width, node.w))
        end
      end
    end
  end

  -- 6. Narrower widget zones: full width, a single widget with trims, and the half-width layouts
  -- without and with trims (EdgeTX: the trim and slider bars are 17 px on 480 px screens, about
  -- 23 px on 800 px ones; the top bar takes 45 and 62 px of height). Wherever the shape before
  -- this change fitted the label in the box's font, the total fits its label in the font it is
  -- drawn with, and that font is the box's own or one size smaller.
  local function masterText(secs)
    local h, m, sec = math.floor(secs / 3600), math.floor((secs % 3600) / 60), secs % 60
    if h > 0 then return string.format("%d:%02d", h, m) end
    return string.format("%02d:%02d", m, sec)
  end
  local function totalLabel(nodes, text)
    for _, n in ipairs(nodes) do
      if n.type == "label" and type(n.text) == "function" and n.text() == text then return n end
    end
  end
  local stepDown = { [MIDSIZE] = 0, [0] = SMLSIZE, [DBLSIZE] = MIDSIZE, [SMLSIZE] = TINSIZE }
  local zoneSets = {
    { 800, 480, "lrg", 62, { 800, 754, 400, 377 } },
    { 480, 320, "std", 45, { 480, 446, 240, 223 } },
    { 480, 272, "std", 45, { 480, 446, 240, 223 } },
  }
  local shrunk = 0
  for _, zs in ipairs(zoneSets) do
    LCD_W, LCD_H = zs[1], zs[2]
    currentSet = zs[3]
    for _, zw in ipairs(zs[5]) do
      local zh = zs[2] - zs[4]
      for _, name in ipairs(themes) do
        local theme = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/postflight.lua")
        for _, secs in ipairs({ 3599, 45240, 445506 }) do
          local label = string.format("%dx%d zone %d %s at %d s", zs[1], zs[2], zw, name, secs)
          local function build(sizeText)
            lcd.sizeText = sizeText
            local state = { zoneW = zw, zoneH = zh, totalFlightSeconds = secs, flightSeconds = 754,
              flights = 7, derived = {}, flight = { current = {}, last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 } }
            return Engine.build({ x = 0, y = 0, w = zw, h = zh }, state, theme)
          end
          -- The box's own font: the build where nothing is too wide.
          local own = totalLabel(build(function() return 0, 20 end), shown("total", { totalFlightSeconds = secs }))
          local drawn = totalLabel(build(function(text, font)
            return measure(currentSet, font, tostring(text)) or 0, 20
          end), shown("total", { totalFlightSeconds = secs }))
          check(own ~= nil and drawn ~= nil, label .. ": the total box is drawn")
          if own and drawn then
            local ownFont = type(own.font) == "function" and own.font() or own.font
            local font = type(drawn.font) == "function" and drawn.font() or drawn.font
            check(font == ownFont or font == stepDown[ownFont],
              string.format("%s: drawn in the box's font or one size smaller (%s, own %s)", label, tostring(font),
                tostring(ownFont)))
            if font ~= ownFont then shrunk = shrunk + 1 end
            local before = measure(currentSet, ownFont, masterText(secs))
            if before and before <= own.w then
              local width = measure(currentSet, font, drawn.text())
              check(width ~= nil and width <= drawn.w, string.format("%s: %s fits where %s fitted (%s of %d px)",
                label, drawn.text(), masterText(secs), tostring(width), drawn.w))
            end
          end
        end
      end
    end
  end
  check(shrunk > 0, "some narrow zone draws the total one size smaller (" .. shrunk .. " cases)")

  -- 5. Deck, Grid and Urban pick their total's font and width for 999:59:59: the new text is
  -- narrower than the old one for the same total in each of the radio's fonts.
  for _, setName in ipairs({ "lrg", "std" }) do
    for font, face in pairs(FACES) do
      for _, secs in ipairs({ 754, 45240, 445506, 3599999 }) do
        local old = string.format("%02d:%02d:%02d", math.floor(secs / 3600), math.floor((secs % 3600) / 60), secs % 60)
        for _, name in ipairs({ "deck", "grid", "urban" }) do
          local new = Themes[name].longDuration(secs)
          local wOld, wNew = measure(setName, font, old), measure(setName, font, new)
          check(wOld ~= nil and wNew ~= nil and wNew < wOld, string.format("%s %s %s: %s (%s px) is narrower than %s (%s px)",
            name, setName, face, new, tostring(wNew), old, tostring(wOld)))
        end
      end
    end
  end

  -- 7. Every view of Deck, Grid and Urban that can show the total, with the total on every card,
  -- slot and tile that takes it: 999:59 h fits its label in the font it is drawn with at full
  -- width, and 12:34 h in every zone. The layouts measure their captions too, so each is built with
  -- the captions of both languages.
  local function radioSize(text, font)
    local widths, width = Widths[currentSet][FACES[font or 0]] or Widths[currentSet].STD, 0
    for _, code in utf8.codes(tostring(text)) do width = width + (widths[code] or widths[48]) end
    return width, widths.line
  end
  local function caption(bundle, marker)
    local key = string.match(marker, "^@i18n%((.-)%)@$")
    if not key then return nil end
    local value = bundle
    for part in string.gmatch(key, "[^.]+") do value = type(value) == "table" and value[part] or nil end
    return type(value) == "string" and value or nil
  end
  local function totals(nodes, text, found)
    for _, n in ipairs(nodes) do
      if n.type == "label" and type(n.text) == "function" then
        local ok, shownText = pcall(n.text)
        if ok and shownText == text then found[#found + 1] = n end
      end
      if type(n.children) == "table" then totals(n.children, text, found) end
    end
    return found
  end
  local GridTelemetry = _G.rfsuite.require("widgets/dashboard/themes/grid/telemview.lua")
  local function telemetryTiles(zone, state)
    local nodes = {}
    GridTelemetry.build(nodes, zone, state, nil)
    return nodes
  end
  local deckConfig, gridConfig = { card1 = "image" }, {}
  for i = 2, 4 do deckConfig["card" .. i] = "ttime" end
  for i = 1, 6 do gridConfig["slot" .. i] = "total_time" end
  for i = 1, 12 do gridConfig["tile" .. i] = "total_time" end
  -- How many totals each view shows with that configuration, so a place that stops being reached
  -- fails rather than going unmeasured.
  local views = {
    { theme = "deck", view = "flight", config = deckConfig, count = 4 },
    { theme = "deck", view = "statistics", config = deckConfig, count = 1 },
    { theme = "grid", view = "flight", config = gridConfig, count = 6 },
    { theme = "grid", view = "telemetry", config = gridConfig, count = 12 },
    { theme = "grid", view = "statistics", config = gridConfig, count = 1 },
    { theme = "urban", view = "flight", config = {}, count = 1 },
    { theme = "urban", view = "statistics", config = {}, count = 1 },
  }
  local markers = {}
  for name, theme in pairs(Themes) do
    markers[name] = {}
    -- A list of names, as the governor's states, is a table of its own among the texts.
    for key, marker in pairs(theme.T) do
      if type(marker) == "table" then
        for i, entry in pairs(marker) do markers[name][#markers[name] + 1] = { marker, i, entry } end
      else
        markers[name][#markers[name] + 1] = { theme.T, key, marker }
      end
    end
  end
  lcd.sizeText = radioSize
  for _, locale in ipairs({ "en", "de" }) do
    local bundle = assert(loadfile(ROOT .. "/src/rfsuite/i18n/" .. locale .. ".lua"))()
    for name in pairs(Themes) do
      for _, m in ipairs(markers[name]) do m[1][m[2]] = caption(bundle, m[3]) or m[3] end
    end
    for _, v in ipairs(views) do
      local layout = _G.rfsuite.require("widgets/dashboard/themes/" .. v.theme .. "/layout.lua")
      local build = v.view == "flight" and layout.buildFlight or v.view == "statistics" and layout.buildStats
        or telemetryTiles
      for _, zs in ipairs(zoneSets) do
        LCD_W, LCD_H = zs[1], zs[2]
        currentSet = zs[3]
        local zones = { { zs[1], zs[2] } }
        for _, zw in ipairs(zs[5]) do zones[#zones + 1] = { zw, zs[2] - zs[4] } end
        for _, zone in ipairs(zones) do
          for _, case in ipairs({ { 45240, "12:34 h" }, { 3599999, "999:59 h", fullWidth = true } }) do
            if not case.fullWidth or zone[1] > zs[1] / 2 then
              local label = string.format("%s %s %s %dx%d zone %dx%d", v.theme, v.view, locale, zs[1], zs[2],
                zone[1], zone[2])
              local state = { zoneW = zone[1], zoneH = zone[2], totalFlightSeconds = case[1], flightSeconds = 754,
                flights = 9999, derived = {}, flight = { current = {}, last = {} }, themeConfig = v.config,
                fuelLevels = { low = 30, critical = 15 } }
              local found = totals(build({ x = 0, y = 0, w = zone[1], h = zone[2] }, state), case[2], {})
              check(#found == v.count, string.format("%s shows %d totals as %s (%d)", label, v.count, case[2], #found))
              for _, n in ipairs(found) do
                local font = type(n.font) == "function" and n.font() or n.font
                local width = measure(currentSet, font, case[2])
                check(width ~= nil and width <= n.w, string.format("%s: %s fits its label (%s of %d px)", label,
                  case[2], tostring(width), n.w))
              end
            end
          end
        end
      end
    end
  end
  for name in pairs(Themes) do
    for _, m in ipairs(markers[name]) do m[1][m[2]] = m[3] end
  end

  lcd.sizeText = savedSizeText
  LCD_W, LCD_H = savedW, savedH
end

Stubs.releaseCard()
print(string.format("%d duration shape checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
