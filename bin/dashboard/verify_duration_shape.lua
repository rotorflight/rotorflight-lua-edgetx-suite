-- Checks the shape the time boxes print a duration in, offline:
--
--   lua5.3 bin/dashboard/verify_duration_shape.lua
--
-- The model's total prints as hours:minutes with an "h" at every value, in the total box and in
-- Deck, Grid and Urban (their common.lua longDuration); the flight box keeps minutes:seconds. Both
-- boxes go through objects/time.lua's Wrapper.render, and the label getter is called the way the
-- reactive sweep calls it. Every shipped postflight page with a total box is then built through the
-- engine at full screen on 800x480, 480x320 and 480x272, and the widest total it is checked for,
-- 999:59 h, is measured with the radio's own advance widths against the label it is drawn in. Deck,
-- Grid and Urban size their total for 999:59:59, the shape they printed before; the new text is
-- checked to be narrower in each font the width tables hold (small, standard, middle, double).
-- Last, the six pages are built again in narrower widget zones (a single widget with trims, the
-- half-width layouts): wherever the shape before this change fitted, the total fits, drawn in the
-- box's font or one size smaller.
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
  -- STDSIZE is not in that table; its advances, read the same way from EdgeTX's
  -- radio/src/fonts/lvgl/<set>/lv_font_en_STD.c (adv_w / 16): digit, colon, space, "h".
  local stdFont = {
    std = { digit = 144 / 16, [58] = 62 / 16, [32] = 63 / 16, [104] = 141 / 16 },
    lrg = { digit = 198 / 16, [58] = 85 / 16, [32] = 87 / 16, [104] = 194 / 16 },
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
        flights = 7, derived = {}, flight = { current = {}, last = {} }, themeConfig = {} }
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
  local stepDown = { [MIDSIZE] = 0, [0] = SMLSIZE, [DBLSIZE] = MIDSIZE }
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
              flights = 7, derived = {}, flight = { current = {}, last = {} }, themeConfig = {} }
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
  lcd.sizeText = savedSizeText
  LCD_W, LCD_H = savedW, savedH

  -- 5. Deck, Grid and Urban pick their total's font and width for 999:59:59: the new text is
  -- narrower than the old one for the same total in each font both sets hold here. Their font
  -- selector can also take XLSIZE, XXLSIZE and TINSIZE, which these tables do not hold.
  for _, setName in ipairs({ "lrg", "std" }) do
    for _, font in ipairs({ SMLSIZE, 0, MIDSIZE, DBLSIZE }) do
      for _, secs in ipairs({ 754, 45240, 445506, 3599999 }) do
        local old = string.format("%02d:%02d:%02d", math.floor(secs / 3600), math.floor((secs % 3600) / 60), secs % 60)
        local new = Themes.deck.longDuration(secs)
        local wOld, wNew = measure(setName, font, old), measure(setName, font, new)
        check(wOld ~= nil and wNew ~= nil and wNew <= wOld, string.format("%s font %d: %s (%s px) is no wider than %s (%s px)",
          setName, font, new, tostring(wNew), old, tostring(wOld)))
      end
    end
  end
end

Stubs.releaseCard()
print(string.format("%d duration shape checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
