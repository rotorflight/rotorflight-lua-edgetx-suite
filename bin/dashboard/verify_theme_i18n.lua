-- Checks that the dashboard theme strings a pilot reads come from the locale bundle, offline:
--
--   lua5.3 bin/dashboard/verify_theme_i18n.lua
--
-- The real theme modules are built through the engine, and the real theme settings pages through
-- their configure.lua, with a context from the real i18n/init.lua. Three bundles are used: the
-- German one as it ships, the English one as it ships, and the German one with the strings under
-- test replaced by marker words. The marker run is what shows a string follows its key: where the
-- German word is the same as the English one, only a changed bundle can tell a translated string
-- from a literal.
--
-- Covered: the short titles of the PID and rate profile boxes on @RT-RC and @RT-RC Nitro before
-- flight (zones up to 480 px wide), and that they fit where they are drawn; the maximum label of
-- the arcs on @AERC, @AERC Nitro and @Kevd in flight, and that a theme's own `maxprefix` is still
-- drawn in front of the value; the voltage section heading on the settings pages of @RT-RC, @RT-RC
-- Nitro and RF Status; the head speed limit rows on the settings pages of @AERC and @AERC Nitro,
-- and that they fit the row.
-- Exit status: 0 green, 1 failed expectations.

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

local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()

local EN = assert(loadfile(ROOT .. "/src/rfsuite/i18n/en.lua"))()
local DE = assert(loadfile(ROOT .. "/src/rfsuite/i18n/de.lua"))()

-- The marker words. Each differs from both shipped bundles, and the maximum pattern puts the value
-- first, which is the word order the pattern exists for.
local MARK = {
  profile_short = "PRFX",
  rates_short = "RTX",
  max_value = "%s MAXX",
  section_voltage = "VOLTX",
  rpm_min = "LOWX",
  rpm_max = "HIGHX",
}

local function markedGerman()
  local bundle = assert(loadfile(ROOT .. "/src/rfsuite/i18n/de.lua"))()
  local d = bundle.widgets.dashboard
  d.profile_short, d.rates_short, d.max_value = MARK.profile_short, MARK.rates_short, MARK.max_value
  d.rpm_min, d.rpm_max = MARK.rpm_min, MARK.rpm_max
  bundle.app.pages.settings_dashboard_settings.section_voltage = MARK.section_voltage
  return bundle
end

-- A context from the real i18n/init.lua. A fresh copy of the module each time, so its bundle cache
-- holds the bundle given here; loadScript answers that bundle for the locale file.
local function contextFor(locale, bundle)
  local savedLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if bundle and string.find(path, "/i18n/" .. locale .. ".lua", 1, true) then
      return function() return bundle end
    end
    return savedLoad(path, mode)
  end
  local I18n = assert(loadfile(ROOT .. "/src/rfsuite/i18n/init.lua"))()
  local ctx = I18n.new(locale)
  _G.loadScript = savedLoad
  return ctx
end

-- The marked bundle goes under a locale of its own: objects/common.lua caches a resolved title by
-- locale and marker, so under "de" it would answer the shipped German word cached by the run before.
local WORLDS = {
  { name = "en", ctx = contextFor("en"), bundle = EN },
  { name = "de", ctx = contextFor("de"), bundle = DE },
  { name = "de-marked", ctx = contextFor("de-x", markedGerman()), marked = true },
}

-- EdgeTX's advance widths, per glyph: lrg on 800x480, std on 480x320 and 480x272.
local function measure(set, font, text)
  local byFont = { [SMLSIZE] = Widths[set].XS, [MIDSIZE] = Widths[set].L, [DBLSIZE] = Widths[set].bold_XL }
  local table_ = byFont[font]
  if not table_ then return nil end
  local sum, i = 0, 1
  while i <= #text do
    local c = string.byte(text, i)
    if c >= 0xC0 then
      c = ((c - 0xC0) << 6) | (string.byte(text, i + 1) - 0x80)
      i = i + 1
    end
    if not table_[c] then return nil end
    sum = sum + table_[c]
    i = i + 1
  end
  return sum
end

local function textOf(node)
  if type(node.text) == "function" then return node.text() end
  return node.text
end

local function fontOf(node)
  if type(node.font) == "function" then return node.font() end
  return node.font
end

local function labels(nodes)
  local out = {}
  for _, node in ipairs(nodes) do
    if node.type == "label" then
      local text = textOf(node)
      if type(text) == "string" then out[#out + 1] = { node = node, text = text } end
    end
  end
  return out
end

local function freshTheme(path)
  _G.package.loaded[path] = nil
  local chunk = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/themes/" .. path))
  return chunk()
end

local function build(themeFile, w, h, state)
  local theme = freshTheme(themeFile)
  state.zoneW, state.zoneH = w, h
  return Engine.build({ x = 0, y = 0, w = w, h = h }, state, theme)
end

-- 1. The short titles of the profile boxes, @RT-RC and @RT-RC Nitro before flight.
local SCREENS = {
  { 800, 480, "lrg", 62, { 800, 754, 400, 377 } },
  { 480, 320, "std", 45, { 480, 446, 240, 223 } },
  { 480, 272, "std", 45, { 480, 446, 240, 223 } },
}

for _, themeName in ipairs({ "@rt-rc", "@rt-rc-n" }) do
  for _, screen in ipairs(SCREENS) do
    LCD_W, LCD_H = screen[1], screen[2]
    for _, zoneW in ipairs(screen[5]) do
      local zoneH = screen[2] - screen[4]
      local lowres = zoneW <= 480
      local widths = {}
      for _, world in ipairs(WORLDS) do
        local state = { derived = {}, flight = { current = {}, last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, i18n = world.ctx }
        local nodes = build(themeName .. "/preflight.lua", zoneW, zoneH, state)
        local where = string.format("%s %dx%d zone %d %s", themeName, screen[1], screen[2], zoneW, world.name)
        -- A key the bundle does not carry is expected as the word "nil", which no label shows.
        local d = world.marked and MARK or world.bundle.widgets.dashboard
        local full = world.bundle and world.bundle.widgets.dashboard or DE.widgets.dashboard
        local expectProfile, expectRates
        if lowres then
          expectProfile, expectRates = tostring(d.profile_short), tostring(d.rates_short)
        else
          expectProfile, expectRates = string.upper(full.profile), string.upper(full.rates)
        end
        local profileNode, ratesNode
        for _, l in ipairs(labels(nodes)) do
          if l.text == expectProfile and not profileNode then profileNode = l.node end
          if l.text == expectRates and l.node ~= profileNode and not ratesNode then ratesNode = l.node end
          check(not string.find(l.text, "@i18n(", 1, true) and not string.find(l.text, "_short", 1, true),
            where .. " no label shows an unresolved marker (" .. l.text .. ")")
        end
        check(profileNode ~= nil, where .. " the PID profile box is titled " .. expectProfile)
        check(ratesNode ~= nil, where .. " the rate profile box is titled " .. expectRates)
        if lowres and not world.marked and profileNode and ratesNode then
          widths[world.name] = {
            profile = { measure(screen[3], fontOf(profileNode), expectProfile), profileNode.w },
            rates = { measure(screen[3], fontOf(ratesNode), expectRates), ratesNode.w },
          }
        end
      end
      -- German fits wherever English does: on full-width zones the short titles fit, on
      -- half-width zones neither language fits the narrow box.
      local en, de = widths.en, widths.de
      if en and de then
        for _, which in ipairs({ "profile", "rates" }) do
          local enFits = en[which][1] and en[which][1] <= en[which][2]
          local deFits = de[which][1] and de[which][1] <= de[which][2]
          check(not enFits or deFits, string.format("%s %dx%d zone %d German %s short title fits where English does (%s of %s px)",
            themeName, screen[1], screen[2], zoneW, which, tostring(de[which][1]), tostring(de[which][2])))
          if zoneW >= 446 then
            check(deFits, string.format("%s %dx%d zone %d German %s short title fits its box (%s of %s px)",
              themeName, screen[1], screen[2], zoneW, which, tostring(de[which][1]), tostring(de[which][2])))
          end
        end
      end
    end
  end
end

-- A short title that is not a marker is drawn as given and kept out of the shared title cache,
-- so a theme whose short title changes does not leave every old text behind.
do
  local cache
  for i = 1, 255 do
    local name, value = debug.getupvalue(Utils.normalizeTitle, i)
    if not name then break end
    if name == "titleCache" then cache = value end
  end
  check(type(cache) == "table", "the shared title cache is found")
  local function size()
    local n = 0
    for _ in pairs(cache or {}) do n = n + 1 end
    return n
  end
  LCD_W, LCD_H = 480, 272
  local function lowState()
    return { derived = {}, flight = { current = {}, last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, i18n = WORLDS[2].ctx,
      zoneW = 480, zoneH = 227 }
  end
  local function drawnTexts(theme)
    local seen = {}
    for _, l in ipairs(labels(Engine.build({ x = 0, y = 0, w = 480, h = 227 }, lowState(), theme))) do
      seen[l.text] = true
    end
    return seen
  end
  -- The box's own title enters the cache on its first build; take the baseline after a build
  -- without a short title, before any short title has been drawn.
  drawnTexts({ layout = { cols = 1, rows = 1, padding = 0 }, boxes = {
    { col = 1, row = 1, type = "text", subtype = "text", value = "", title = "Plain" } } })
  local before = size()
  local reading = 0
  local theme = { layout = { cols = 1, rows = 1, padding = 0 }, boxes = {
    { col = 1, row = 1, type = "text", subtype = "text", value = "", title = "Plain",
      title_lowres = function() return "R" .. reading end } } }
  local drawn = true
  for n = 1, 20 do
    reading = n
    drawn = drawn and drawnTexts(theme)["R" .. n]
  end
  check(drawn, "a changing plain short title is drawn as given")
  check(size() == before, string.format("a changing plain short title adds nothing to the title cache (%d -> %d)", before, size()))
  -- Fresh boxes, each with its own first short title, add nothing either.
  local fresh = true
  for n = 1, 20 do
    local text = "F" .. n
    fresh = fresh and drawnTexts({ layout = { cols = 1, rows = 1, padding = 0 }, boxes = {
      { col = 1, row = 1, type = "text", subtype = "text", value = "", title = "Plain", title_lowres = text } } })[text]
  end
  check(fresh, "a fresh box's plain short title is drawn as given")
  check(size() == before, string.format("fresh boxes' plain short titles add nothing to the title cache (%d -> %d)", before, size()))
end

-- 2. The maximum label of the arcs in flight.
for _, world in ipairs({ WORLDS[1], WORLDS[2] }) do
  local pattern = world.bundle.widgets.dashboard.max_value
  check(type(pattern) == "string", world.name .. " the maximum pattern exists")
  if type(pattern) == "string" then
    local _, placeholders = string.gsub(pattern, "%%s", "")
    local _, percents = string.gsub(pattern, "%%", "")
    check(placeholders == 1 and percents == 1,
      world.name .. " the maximum pattern carries exactly one %s and no other % (" .. pattern .. ")")
  end
end

local function maxRecord()
  local record = {}
  for _, source in ipairs({ "throttle_percent", "rpm", "esc_temp", "temp_esc", "current" }) do
    local key = Utils.statFields(source, "max")
    if key then record[key] = 85 end
  end
  return record
end

local ARC_THEMES = { { "@aerc/inflight.lua", 3 }, { "@aerc-n/inflight.lua", 2 }, { "@kevd/inflight.lua", 3 } }
for _, arcTheme in ipairs(ARC_THEMES) do
  for _, screen in ipairs(SCREENS) do
    LCD_W, LCD_H = screen[1], screen[2]
    local zoneW, zoneH = screen[1], screen[2] - screen[4]
    for _, world in ipairs(WORLDS) do
      local state = { derived = {}, flight = { armed = false, current = maxRecord(), last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, i18n = world.ctx }
      local nodes = build(arcTheme[1], zoneW, zoneH, state)
      local where = string.format("%s %dx%d %s", arcTheme[1], screen[1], screen[2], world.name)
      local pattern = world.marked and MARK.max_value or world.bundle.widgets.dashboard.max_value or "(no pattern)"
      local word = string.gsub(pattern, "%%s", "")
      local count, englishWord = 0, 0
      for _, l in ipairs(labels(nodes)) do
        if string.find(l.text, "85", 1, true) and string.find(l.text, word, 1, true) then count = count + 1 end
        if string.find(l.text, "Max: ", 1, true) then englishWord = englishWord + 1 end
      end
      check(count == arcTheme[2], string.format("%s labels %d maxima with the pattern '%s' (%d)", where, arcTheme[2], pattern, count))
      if world.marked then
        check(englishWord == 0, where .. " no maximum keeps the literal English prefix (" .. englishWord .. ")")
      end
    end
  end
end

-- The throttle maximum in English reads as it did before the pattern; in the marked bundle the
-- value comes first.
do
  LCD_W, LCD_H = 800, 480
  local function throttleMax(world)
    local state = { derived = {}, flight = { armed = false, current = maxRecord(), last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, i18n = world.ctx }
    local nodes = build("@aerc/inflight.lua", 800, 418, state)
    local seen = {}
    for _, l in ipairs(labels(nodes)) do seen[l.text] = true end
    return seen
  end
  check(throttleMax(WORLDS[1])["Max: 85%"], "@aerc English throttle maximum reads Max: 85%")
  check(throttleMax(WORLDS[3])["85% MAXX"], "@aerc marked throttle maximum reads 85% MAXX")
end

-- A theme's own prefix is drawn as written, in front of the value, in every bundle.
do
  local theme = { layout = { cols = 1, rows = 1, padding = 0 }, boxes = {
    { col = 1, row = 1, type = "gauge", subtype = "arc", source = "throttle_percent", unit = "%", min = 0, max = 100,
      transform = "floor", arcmax = true, maxprefix = "Peak ", title = "T" } } }
  for _, world in ipairs(WORLDS) do
    local state = { derived = {}, flight = { armed = false, current = maxRecord(), last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, i18n = world.ctx,
      zoneW = 400, zoneH = 300 }
    local nodes = Engine.build({ x = 0, y = 0, w = 400, h = 300 }, state, theme)
    local seen = {}
    for _, l in ipairs(labels(nodes)) do seen[l.text] = true end
    check(seen["Peak 85%"], world.name .. " a theme's own maxprefix stays in front of the value")
  end
  -- A prefix of false, given or returned, selects the default as it did before: the pattern.
  local box = theme.boxes[1]
  for _, falsePrefix in ipairs({ { "false", false }, { "a function returning false", function() return false end } }) do
    box.maxprefix = falsePrefix[2]
    local world = WORLDS[3]
    local state = { derived = {}, flight = { armed = false, current = maxRecord(), last = {} }, themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, i18n = world.ctx,
      zoneW = 400, zoneH = 300 }
    local ok, nodes = pcall(Engine.build, { x = 0, y = 0, w = 400, h = 300 }, state, theme)
    local seen = {}
    if ok then
      for _, node in ipairs(nodes) do
        if node.type == "label" then
          local okText, text = pcall(textOf, node)
          if okText and type(text) == "string" then seen[text] = true end
        end
      end
    end
    check(ok and seen["85% MAXX"], "a maxprefix of " .. falsePrefix[1] .. " draws the translated pattern")
  end
end

-- 3. The theme settings pages: the voltage heading and the head speed limit rows.
local function settingsLabels(themeFolder, world, w)
  local factory = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/themes/" .. themeFolder .. "/configure.lua"))()
  local module = factory({})
  local children = {}
  module.build({ children = children, x = 6, y = 0, w = w, i18n = world.ctx, preferences = { dashboard = {} } })
  return labels(children)
end

for _, themeFolder in ipairs({ "@rt-rc", "@rt-rc-n", "rfstatus", "default" }) do
  for _, world in ipairs(WORLDS) do
    LCD_W, LCD_H = 800, 480
    local heading
    for _, l in ipairs(settingsLabels(themeFolder, world, 788)) do
      if fontOf(l.node) == MIDSIZE and heading == nil then heading = l.text end
    end
    local expect
    if themeFolder == "default" then
      -- The Default theme's own heading is unchanged.
      expect = (world.bundle or DE).app.pages.settings_dashboard_settings.section_default_voltage
    elseif world.marked then
      expect = MARK.section_voltage
    else
      expect = world.bundle.app.pages.settings_dashboard_settings.section_voltage
    end
    check(heading == expect, string.format("%s settings %s voltage heading reads %s (%s)", themeFolder, world.name,
      tostring(expect), tostring(heading)))
  end
end
check(EN.app.pages.settings_dashboard_settings.section_voltage == "Voltage"
  and DE.app.pages.settings_dashboard_settings.section_voltage == "Spannung",
  "the voltage heading is Voltage / Spannung")

for _, themeFolder in ipairs({ "@aerc", "@aerc-n" }) do
  for _, size in ipairs({ { 800, 480, "lrg", 788 }, { 480, 320, "std", 468 }, { 480, 272, "std", 468 } }) do
    LCD_W, LCD_H = size[1], size[2]
    for _, world in ipairs(WORLDS) do
      local d = world.bundle and world.bundle.widgets.dashboard
      local low = world.marked and MARK.rpm_min or d.rpm_min
      local high = world.marked and MARK.rpm_max or d.rpm_max
      local lowNode, highNode
      for _, l in ipairs(settingsLabels(themeFolder, world, size[4])) do
        if l.text == low then lowNode = l.node end
        if l.text == high then highNode = l.node end
      end
      local where = string.format("%s settings %dx%d %s", themeFolder, size[1], size[2], world.name)
      check(lowNode ~= nil, where .. " the lower head speed row reads " .. low)
      check(highNode ~= nil, where .. " the upper head speed row reads " .. high)
      if not world.marked then
        for _, row in ipairs({ { lowNode, low }, { highNode, high } }) do
          if row[1] then
            local width = measure(size[3], fontOf(row[1]), row[2])
            check(width and width <= row[1].w, string.format("%s '%s' fits its row (%s of %s px)", where, row[2],
              tostring(width), tostring(row[1].w)))
          end
        end
      end
    end
  end
end
check(EN.widgets.dashboard.rpm_min == "MIN RPM" and EN.widgets.dashboard.rpm_max == "MAX RPM",
  "English head speed rows read MIN RPM / MAX RPM as before")

Stubs.releaseCard()
print(string.format("%d theme i18n checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
