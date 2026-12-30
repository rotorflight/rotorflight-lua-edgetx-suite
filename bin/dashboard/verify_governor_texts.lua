-- The governor box of the classic themes speaks the language of the installed package. Offline:
--
--   lua5.3 bin/dashboard/verify_governor_texts.lua
--   lua5.3 bin/dashboard/verify_governor_texts.lua --verbose
--
-- An installed package carries no locale bundle: the builder replaces every `@i18n(key)@` marker by
-- the text and the lookup at run time finds nothing. A key put together at run time has no marker,
-- so its text stays English in every language. Here the box's module is taken through the same
-- replacement and drawn with an empty bundle, as on a radio, and once more from the source with the
-- bundle there, as in the simulator.
--
-- What is checked, in English and German, for the governor states, the two modes without a state
-- and the 27 reasons that keep a model from arming:
--   packaged  the box shows the bundle's text on an installed package;
--   source    and the same text from a source tree;
--   several   two reasons at once are both translated, in the order of their bits;
--   beyond    a set bit no reason is known for shows nothing of its own;
--   unread    before the arm state was read a dash stands there, in no language a word, and it goes with the first reading;
--             a reason against arming, or a model known to be armed, is shown all the same;
--   bare      a source tree without a language context, or with one that found no bundle, shows the
--             English texts, and those are the ones of en.lua;
--   fits      in every shipped theme with this box, on the three screen sizes and with the radio's own
--             font widths: the whole text is drawn, no line is wider than its label or broken inside
--             a word, and it covers neither the caption nor the edge of the box;
--   readable  no state is drawn in the smallest font on a flight page;
--   largest   in a box of any size, the font is the largest in which the text fits in width and height;
--   still     a text that fits as it is keeps the box's font and place, also after a longer one was
--             shown, and nothing is measured while the text stands.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_governor_texts.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.install(ROOT)
Stubs.reset()
-- The font names the stub leaves out, set before the box is loaded (radio/src/lua/api_general.cpp).
TINSIZE, STDSIZE, XLSIZE = 0x200, 0, 0x700

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")

local function lookup(root, key)
  local node = root
  for part in string.gmatch(key, "[^.]+") do
    if type(node) ~= "table" then return nil end
    node = node[part]
  end
  return node
end

local function readFile(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

local BUNDLES = {
  en = assert(loadfile(ROOT .. "/src/rfsuite/i18n/en.lua"))(),
  de = assert(loadfile(ROOT .. "/src/rfsuite/i18n/de.lua"))(),
}
local SOURCE = readFile(ROOT .. "/src/rfsuite/widgets/dashboard/objects/text/governor.lua")

-- What the package builder does to a marker: the bundle's text in place of all of it, the English
-- behind the bar included.
local function packaged(bundle)
  return (string.gsub(SOURCE, "@i18n%(([^)|]+)|?[^)]*%)@", function(key)
    return lookup(bundle, key) or lookup(BUNDLES.en, key)
  end))
end

-- The widget's language context: with the bundle as in a source tree, without one as on a radio.
-- A locale of its own per world, because the object layer keeps resolved texts by locale.
local function context(locale, bundle)
  return {
    getLocale = function() return locale end,
    t = function(key, fallback) return bundle and lookup(bundle, key) or fallback or key end,
    resolve = function(raw)
      return (string.gsub(raw, "@i18n%(([^)]+)%)@", function(key) return bundle and lookup(bundle, key) or nil end))
    end,
  }
end

-- The text the box shows for `state`.
local function shown(module, ctx, state)
  state.i18n, state.zoneW, state.zoneH = ctx, 800, 480
  local nodes = {}
  module.render(nodes, { x = 0, y = 0, w = 300, h = 80 }, { type = "text", subtype = "governor" }, state, {}, Utils)
  for _, node in ipairs(nodes) do
    if type(node.text) == "function" then return node.text() end
  end
end

local function armedIn(governor, mode) return { armFlags = 1, armed = true, governor = governor, governorMode = mode or 3 } end
local function blockedBy(flags) return { armFlags = 0, armed = false, governor = 0, governorMode = 3, armDisableFlags = flags } end

local STATES = {
  { "OFF", armedIn(0) }, { "IDLE", armedIn(1) }, { "SPOOLUP", armedIn(2) }, { "RECOVERY", armedIn(3) },
  { "ACTIVE", armedIn(4) }, { "THROFF", armedIn(5) }, { "LOSTHS", armedIn(6) }, { "AUTOROT", armedIn(7) },
  { "BAILOUT", armedIn(8) }, { "DISABLED", armedIn(100) }, { "DISARMED", armedIn(101) }, { "UNKNOWN", armedIn(42) },
  { "MODE_OFF", armedIn(0, 0) }, { "MODE_LIMIT", armedIn(0, 1) },
  { "DISARMED", { armed = false, governor = 4, governorMode = 3 } },
}
local REASON = "app.modules.fblstatus.arming_disable_flag_"

for _, locale in ipairs({ "en", "de" }) do
  local bundle = BUNDLES[locale]
  local worlds = {
    { "packaged", assert(load(packaged(bundle), "=governor.lua (packaged)"))(), context(locale .. "-packaged", nil) },
    { "source", assert(load(SOURCE, "=governor.lua"))(), context(locale .. "-source", bundle) },
  }
  for _, world in ipairs(worlds) do
    local where = locale .. " " .. world[1] .. " "
    local function expect(state, want, label)
      local got = shown(world[2], world[3], state)
      check(got == want, where .. label, string.format("shows %s, expected %s", tostring(got), tostring(want)))
    end
    for _, case in ipairs(STATES) do
      expect(case[2], lookup(bundle, "widgets.governor." .. case[1]), "state " .. case[1])
    end
    for bit = 0, 26 do
      expect(blockedBy(1 << bit), lookup(bundle, REASON .. bit), "reason " .. bit)
    end
    expect(blockedBy(1 << 7 | 1 << 1), lookup(bundle, REASON .. 1) .. "," .. lookup(bundle, REASON .. 7), "two reasons")
    expect(blockedBy(1 << 27), lookup(bundle, "widgets.governor.DISARMED"), "a bit beyond the reasons")
    -- Nothing read yet: the fields stand at their first values, and the governor's can be another model's.
    local function unread(values)
      local state = { armFlags = 0, armed = false, armedTaken = false, governor = 4, governorMode = 3, governorSeen = true }
      for key, value in pairs(values) do state[key] = value end
      return state
    end
    expect(unread({}), "--", "arm state not read")
    expect(unread({ governorMode = 0 }), "--", "arm state not read, governor off")
    expect(unread({ armDisableFlags = 1 << 7 }), lookup(bundle, REASON .. 7), "arm state not read, a reason read")
    expect(unread({ armed = true, armFlags = 1 }), lookup(bundle, "widgets.governor.ACTIVE"), "a reading refused, the model known to be armed")
    expect(unread({ armed = true, armFlags = 1, armedTaken = true, governor = 0, governorSeen = false }),
      lookup(bundle, "widgets.governor.UNKNOWN"), "armed, the governor not read")
    -- One box through the first readings: its text is kept while nothing moves.
    local state, nodes = unread({ i18n = world[3], zoneW = 800, zoneH = 480 }), {}
    world[2].render(nodes, { x = 0, y = 0, w = 300, h = 80 }, { type = "text", subtype = "governor" }, state, {}, Utils)
    local text
    for _, node in ipairs(nodes) do if type(node.text) == "function" then text = node.text end end
    local before = text()
    state.armedTaken = true
    local read = text()
    state.armed, state.armFlags = true, 1
    check(before == "--" and read == lookup(bundle, "widgets.governor.DISARMED") and text() == lookup(bundle, "widgets.governor.ACTIVE"),
      where .. "the dash goes with the first reading", before .. ", " .. read .. ", " .. text())
  end
end

-- The box in the shipped themes, measured with the radio's font widths.
do
  local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
  local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
  local FACES = { [TINSIZE] = "XXS", [SMLSIZE] = "XS", [STDSIZE] = "STD", [MIDSIZE] = "L",
    [DBLSIZE] = "bold_XL", [XLSIZE] = "bold_LXL", [XXLSIZE] = "bold_XXL" }
  local THEMES = { "@aerc", "@aerc-n", "@kevd", "@kse4", "@kse5", "@rt-rc", "@rt-rc-n", "@srb-rc", "rfstatus" }
  local SCREENS = { { 800, 480, "lrg" }, { 480, 320, "std" }, { 480, 272, "std" } }

  local set, measured = "lrg", 0
  local function size(text, font)
    local face, width = Widths[set][FACES[font]], 0
    for _, code in utf8.codes(text) do
      width = width + assert(face[code], "no width for a character of " .. text)
    end
    return width, face.line
  end
  local savedW, savedH, savedSize = LCD_W, LCD_H, lcd.sizeText
  lcd.sizeText = function(text, font) measured = measured + 1 return size(text, font) end

  local function now(value) if type(value) == "function" then return value() end return value end
  -- Whether `text` is `want` with line breaks: each in place of a blank, or behind a comma or a hyphen.
  local function whole(text, want)
    local at = 1
    for line in string.gmatch(text, "[^\n]+") do
      if at > 1 then
        if string.sub(want, at, at) == " " then
          at = at + 1
        elseif not string.find(string.sub(want, at - 1, at - 1), "[,%-]") then
          return false
        end
      end
      if string.sub(want, at, at + #line - 1) ~= line then return false end
      at = at + #line
    end
    return at == #want + 1
  end
  check(whole("A\nB-\nC", "A B-C") and not whole("A\nB", "AB") and not whole("AB", "A B") and not whole("A", "A B"),
    "the comparison knows a break inside a word, a lost blank and a lost end")

  local seen = {}
  for _, locale in ipairs({ "en", "de" }) do
    local bundle = BUNDLES[locale]
    for _, screen in ipairs(SCREENS) do
      LCD_W, LCD_H, set = screen[1], screen[2], screen[3]
      for _, name in ipairs(THEMES) do
        for _, phase in ipairs({ "preflight", "inflight", "postflight" }) do
          local theme = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/" .. phase .. ".lua")
          local state = { zoneW = LCD_W, zoneH = LCD_H, themeConfig = {}, derived = {},
            fuelLevels = { low = 30, critical = 15 },
            flight = { current = {}, last = {} }, i18n = context(locale .. "-fits", bundle) }
          local build = Engine.beginBuild({ x = 0, y = 0, w = LCD_W, h = LCD_H }, state, theme)
          for _, rect in ipairs(build.rects) do
            local box = rect.box
            if box.subtype == "governor" then
              seen[name] = (seen[name] or 0) + 1
              local where = string.format("%s %s %s %dx%d ", locale, name, phase, LCD_W, LCD_H)
              local one = { rects = { rect }, nodes = {}, cursor = 1 }
              Engine.stepBuild(one, state, 1)
              local label
              for _, node in ipairs(one.nodes) do
                if node.type == "label" and type(node.text) == "function" then label = node end
              end
              local function drawn(values)
                for _, key in ipairs({ "armFlags", "armed", "governor", "governorMode", "armDisableFlags" }) do
                  state[key] = values[key]
                end
                -- In the order the radio asks a label: its place, its text, its font.
                local y = label.y
                if label.pos then y = select(2, label.pos()) end
                return now(label.text), now(label.font), y
              end
              local top, bottom = rect.y, rect.y + rect.h
              if box.title and box.titlepos == "bottom" then
                bottom = bottom - 24
              elseif box.title then
                top = top + 4 + select(2, size("", box.titlefont or SMLSIZE))
              end
              local function fits(values, want, what)
                local text, font, y = drawn(values)
                check(whole(text, want), where .. what .. " is drawn whole", text)
                local lines = 0
                for line in string.gmatch(text, "[^\n]+") do
                  lines = lines + 1
                  local width = size(line, font)
                  check(width <= label.w, where .. what .. " is not wider than the label",
                    string.format("%s: %d of %d px", line, width, label.w))
                end
                local height = lines * select(2, size("", font))
                -- A single line in the box's own font stands where the theme puts it.
                if lines > 1 or y ~= label.y then
                  check(y >= top and y + height <= bottom, where .. what .. " stays in its space",
                    string.format("%d to %d in %d to %d", y, y + height, top, bottom))
                end
                return font
              end

              for _, case in ipairs(STATES) do
                local font = fits(case[2], lookup(bundle, "widgets.governor." .. case[1]), "state " .. case[1])
                if phase == "inflight" then
                  check(font ~= TINSIZE, where .. "state " .. case[1] .. " is not in the smallest font")
                end
              end
              for bit = 0, 26 do
                fits(blockedBy(1 << bit), lookup(bundle, REASON .. bit), "reason " .. bit)
              end

              local text, font, y = drawn(armedIn(4))
              drawn(blockedBy(0x7FFFFFF))
              local text2, font2, y2 = drawn(armedIn(4))
              check(text == text2 and font == font2 and y == y2, where .. "the same after a long list of reasons")
              check(y == label.y and font == Utils.resolveFont(box, state, 0, "font", "font_lowres"),
                where .. "a short state keeps the box's font and place")
              local before = measured
              drawn(armedIn(4))
              check(measured == before, where .. "nothing is measured while the text stands")
            end
          end
        end
      end
    end
  end
  for _, name in ipairs(THEMES) do check(seen[name] ~= nil, name .. " shows the box") end

  -- A pilot's theme may move the caption; the text keeps clear of where it then is.
  LCD_W, LCD_H, set = 480, 272, "std"
  for _, case in ipairs({ { "bottom", -10, nil }, { "bottom", 0, -10 }, { "top", 10, nil } }) do
    local state = { zoneW = LCD_W, zoneH = LCD_H, i18n = context("de-caption", BUNDLES.de) }
    for key, value in pairs(armedIn(6)) do state[key] = value end
    local box = { type = "text", subtype = "governor", title = "G", titlepos = case[1], title_offset_y = case[2],
      title_offset_y_lowres = case[3], font = MIDSIZE }
    local nodes = {}
    _G.rfsuite.require("widgets/dashboard/objects/text/governor.lua").render(nodes,
      { x = 0, y = 0, w = 118, h = 70 }, box, state, {}, Utils)
    local node = nodes[#nodes]
    local y, text = node.pos and select(2, node.pos()) or node.y, node.text()
    local _, lines = string.gsub(text, "\n", "")
    local foot = y + (lines + 1) * select(2, size("", now(node.font)))
    local moved = case[3] or case[2]
    local ok = case[1] == "bottom" and foot <= 70 - 24 + moved or case[1] == "top" and y >= 4 + moved + 17 and foot <= 70
    check(ok, string.format("a caption at the %s moved by %d stays clear", case[1], moved), string.format("%d to %d", y, foot))
  end

  -- A theme's own box may be any size. Each case stands beside the same text in a box a little
  -- larger or narrower, where the other font is the right one: { text, state, font, title, w, h,
  -- the font it is drawn in }.
  LCD_W, LCD_H, set = 800, 480, "lrg"
  for _, case in ipairs({
    { "ACTIVE", armedIn(4), DBLSIZE, "G", 128, 60, STDSIZE },
    { "ACTIVE", armedIn(4), DBLSIZE, "G", 128, 72, MIDSIZE },
    { "Gov.\nLimit", armedIn(0, 1), MIDSIZE, nil, 82, 84, MIDSIZE },
    { "Gov.\nLimit", armedIn(0, 1), MIDSIZE, nil, 81, 84, STDSIZE },
  }) do
    local want, state, own, title, w, h, font = table.unpack(case, 1, 7)
    state.zoneW, state.zoneH, state.i18n = LCD_W, LCD_H, context("en-size", BUNDLES.en)
    local nodes = {}
    _G.rfsuite.require("widgets/dashboard/objects/text/governor.lua").render(nodes, { x = 0, y = 0, w = w, h = h },
      { type = "text", subtype = "governor", title = title, titlepos = title and "top", font = own }, state, {}, Utils)
    local node = nodes[#nodes]
    local y, text, drawnIn = select(2, node.pos()), node.text(), now(node.font)
    local _, breaks = string.gsub(text, "\n", "")
    local foot = y + (breaks + 1) * select(2, size("", drawnIn))
    check(text == want and drawnIn == font and foot <= h, string.format("%s takes the largest font that fits %dx%d",
      string.gsub(want, "\n", " "), w, h), string.format("%s in font %s down to %d", text, drawnIn, foot))
  end
  LCD_W, LCD_H, lcd.sizeText = savedW, savedH, savedSize
end

-- A source tree whose language did not load: no context at all, and the suite's own without a bundle.
do
  local savedLoad = _G.loadScript
  _G.loadScript = function() return nil end
  local empty = assert(loadfile(ROOT .. "/src/rfsuite/i18n/init.lua"))().new("de")
  _G.loadScript = savedLoad
  check(empty.t("widgets.governor.ACTIVE") == "widgets.governor.ACTIVE", "bare: the context found no bundle")
  local module = assert(load(SOURCE, "=governor.lua"))()
  for _, case in ipairs({ { "no context", nil }, { "no bundle", empty } }) do
    local function expect(state, key)
      local got, want = shown(module, case[2], state), lookup(BUNDLES.en, key)
      check(got == want, "bare: " .. case[1] .. " " .. key, string.format("shows %s, expected %s", tostring(got), tostring(want)))
    end
    for _, state in ipairs(STATES) do expect(state[2], "widgets.governor." .. state[1]) end
    for bit = 0, 26 do expect(blockedBy(1 << bit), REASON .. bit) end
  end
  -- An installed package carries none of it: no marker is left, and no English beside the German.
  local german = packaged(BUNDLES.de)
  check(not string.find(german, "@i18n%(%w"), "packaged: no marker is left")
  check(not string.find(german, "Bad RX Recovery", 1, true), "packaged: the English text went with its marker")
end

print(string.format("%d checks, %d failed", checks, failures))
Stubs.releaseCard()
os.exit(failures == 0 and 0 or 1)
