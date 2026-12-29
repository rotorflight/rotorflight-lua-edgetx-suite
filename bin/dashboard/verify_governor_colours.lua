-- Checks that the governor box's state colours match in every language, offline:
--
--   lua5.3 bin/dashboard/verify_governor_colours.lua
--
-- The real @AERC Nitro pre-flight theme and small user themes are built through the engine, with a
-- context from the real i18n/init.lua, and the governor box's colour is read for every state the
-- box can show. Each theme is checked in six worlds: the English bundle, the German bundle and a
-- German bundle whose governor words are replaced by marker words, each once with the bundle
-- present (a source tree) and once with the bundle withheld (an installed package, which carries no
-- bundle: the `@i18n(...)@` markers of the theme and of the box have been replaced by the package
-- builder, which this script does the way that builder does, including its one alias for the
-- governor). The marker words are
-- what shows a colour follows the state rather than a word: where a German word is the same as the
-- English one, only a changed bundle can tell the two apart.
--
-- Covered: every governor state of the shipped thresholds, including throttle off; the states no
-- threshold names keep the box's own colour; the two modes without a state do not take the OFF
-- colour; a model that is not armed is coloured as DISARMED whatever the state sensor says; a user
-- theme on the internal names matches every state in every world; a user theme on the displayed
-- words still matches where those words are displayed; a threshold on the text listing why arming is
-- blocked still wins over DISARMED while that text is shown; a bundle whose word for one state is
-- another state's internal name does not change which colour the state gets, and no shipped bundle
-- has such a word.
-- And on every page of @KEVD, @KSE4, @KSE5 and @AERC with the box, a lost headspeed signal has the box's warning
-- colour and not the colour of a governor at work, while every other state keeps the box's own; in a
-- user theme `lostsignalcolor` colours that state alone, a threshold on it wins, and a box without
-- the key keeps `activecolor`.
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

local function bundle(name)
  return assert(loadfile(ROOT .. "/src/rfsuite/i18n/" .. name .. ".lua"))()
end
local EN = bundle("en")

local function markedGerman()
  local b = bundle("de")
  for key in pairs(b.widgets.governor) do
    b.widgets.governor[key] = "GX_" .. key
  end
  return b
end

-- A context from the real i18n/init.lua. A fresh copy of the module each time, so its bundle cache
-- holds what is given here: the bundle for the locale file, or nothing for any locale file, which
-- is what an installed package has.
local function contextFor(locale, b)
  local savedLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.find(path, "/i18n/", 1, true) and string.find(path, "%.lua$") and not string.find(path, "init.lua", 1, true) then
      if b and string.find(path, "/i18n/" .. locale .. ".lua", 1, true) then
        return function() return b end
      end
      return nil
    end
    return savedLoad(path, mode)
  end
  local I18n = assert(loadfile(ROOT .. "/src/rfsuite/i18n/init.lua"))()
  local ctx = I18n.new(locale)
  _G.loadScript = savedLoad
  return ctx
end

local function lookup(root, key)
  local node = root
  for part in string.gmatch(key, "[^.]+") do
    if type(node) ~= "table" then return nil end
    node = node[part]
  end
  return node
end

-- The package builder's replacement of `@i18n(key)@`, `@i18n(key|English)@` and `@i18n(key):upper()@`,
-- with its alias for the governor's throttle-off marker, the locale's bundle first and English second.
local ALIASES = { ["widgets.governor.THR-OFF"] = "widgets.governor.THROFF" }
local function packagerResolve(text, b)
  local function word(key)
    key = ALIASES[key] or key
    local w = lookup(b, key)
    if w == nil then w = lookup(EN, key) end
    return w
  end
  text = string.gsub(text, "@i18n%(([^)]+)%):upper%(%)@", function(key)
    local w = word(key)
    return w and string.upper(w) or nil
  end)
  text = string.gsub(text, "@i18n%(([^)|]+)|?[^)]*%)@", function(key) return word(key) end)
  return text
end

-- Each world gets a locale name of its own: objects/common.lua caches resolved strings by locale.
local DE, DE_MARKED = bundle("de"), markedGerman()
local WORLDS = {
  { name = "en", bundle = EN, ctx = contextFor("en", EN) },
  { name = "de", bundle = DE, ctx = contextFor("de", DE) },
  { name = "de-marked", bundle = DE_MARKED, ctx = contextFor("de-x", DE_MARKED) },
  { name = "en packaged", bundle = EN, ctx = contextFor("en-p"), packaged = true },
  { name = "de packaged", bundle = DE, ctx = contextFor("de-p"), packaged = true },
  { name = "de-marked packaged", bundle = DE_MARKED, ctx = contextFor("de-xp"), packaged = true },
}

local function readFile(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

-- The box's own module as the world has it: from the source, or as the package builder leaves it.
-- The engine keeps the module it loaded, so it gets one that hands on to the world being drawn.
local GOVERNOR_FILE = "/widgets/dashboard/objects/text/governor.lua"
local GOVERNOR_SOURCE = readFile(ROOT .. "/src/rfsuite" .. GOVERNOR_FILE)
local drawnBy = nil
_G.rfsuite.modules[_G.rfsuite.paths.core .. GOVERNOR_FILE] = {
  render = function(...) return drawnBy.render(...) end
}
local function governorModule(world)
  if not world.governor then
    local text = GOVERNOR_SOURCE
    if world.packaged then text = packagerResolve(text, world.bundle) end
    world.governor = assert(load(text, "=text/governor.lua"))()
  end
  return world.governor
end

local AERCN_SOURCE = readFile(ROOT .. "/src/rfsuite/widgets/dashboard/themes/@aerc-n/preflight.lua")

local function aercNitro(world)
  local text = AERCN_SOURCE
  if world.packaged then text = packagerResolve(text, world.bundle) end
  return assert(load(text, "=@aerc-n/preflight.lua"))()
end

local function governorBoxOf(theme)
  for _, box in ipairs(theme.boxes) do
    if box.subtype == "governor" then return box end
  end
end

local function governorLabel(nodes, expectText)
  for _, node in ipairs(nodes) do
    if node.type == "label" and type(node.text) == "function" and node.text() == expectText then
      return node
    end
  end
end

-- The text the box is expected to show: the bundle's word, on an installed package as well.
local function shownWord(world, key)
  return world.bundle.widgets.governor[key]
end

local function colourValue(c)
  if type(c) == "function" then return c() end
  return c
end

-- Builds `theme` for `state` and returns the governor box's colour, and the label it was read from.
local function colourIn(world, theme, state, expectText)
  state.derived, state.flight, state.themeConfig = {}, { current = {}, last = {} }, {}
  state.i18n = world.ctx
  state.zoneW, state.zoneH = 800, 480
  state.fuelLevels = { low = 30, critical = 15 }
  LCD_W, LCD_H = 800, 480
  drawnBy = governorModule(world)
  local nodes = Engine.build({ x = 0, y = 0, w = 800, h = 480 }, state, theme)
  local node = governorLabel(nodes, expectText)
  if not node then return nil end
  return colourValue(node.color), node
end

-- The states, as the runtime hands them to the box. ELECTRIC (3) is a mode with a state machine.
local function armedIn(gov, mode) return { armFlags = 1, armed = true, governor = gov, governorMode = mode or 3 } end
local STATES = {
  { label = "disarmed", key = "DISARMED", state = function() return { armFlags = 0, armed = false, governor = 0, governorMode = 3 } end },
  { label = "OFF", key = "OFF", state = function() return armedIn(0) end },
  { label = "IDLE", key = "IDLE", state = function() return armedIn(1) end },
  { label = "SPOOLUP", key = "SPOOLUP", state = function() return armedIn(2) end },
  { label = "RECOVERY", key = "RECOVERY", state = function() return armedIn(3) end },
  { label = "ACTIVE", key = "ACTIVE", state = function() return armedIn(4) end },
  { label = "THROFF", key = "THROFF", state = function() return armedIn(5) end },
  { label = "LOSTHS", key = "LOSTHS", state = function() return armedIn(6) end },
  { label = "AUTOROT", key = "AUTOROT", state = function() return armedIn(7) end },
  { label = "BAILOUT", key = "BAILOUT", state = function() return armedIn(8) end },
  { label = "DISABLED", key = "DISABLED", state = function() return armedIn(100) end },
  { label = "DISARMED state while armed", key = "DISARMED", state = function() return armedIn(101) end },
  { label = "unknown state", key = "UNKNOWN", state = function() return armedIn(42) end },
  { label = "mode OFF", key = "MODE_OFF", state = function() return armedIn(0, 0) end },
  { label = "mode LIMIT", key = "MODE_LIMIT", state = function() return armedIn(0, 1) end },
  -- No arm flags reported, the armed flag off, the state sensor still on ACTIVE.
  { label = "not armed, sensor ACTIVE", key = "DISARMED", state = function() return { armed = false, governor = 4, governorMode = 3 } end },
}

local function colour(name) return Utils.normalizeColor(name, nil) end

-- 1. @AERC Nitro before flight, its own thresholds.
local SHIPPED = {
  DISARMED = colour("red"), OFF = colour("red"), IDLE = colour("blue"), SPOOLUP = colour("blue"),
  RECOVERY = colour("yellow"), ACTIVE = colour("green"), THROFF = colour("red"),
}

for _, world in ipairs(WORLDS) do
  for _, case in ipairs(STATES) do
    local where = "@aerc-n preflight " .. world.name .. " " .. case.label
    local expectText = shownWord(world, case.key)
    local got = colourIn(world, aercNitro(world), case.state(), expectText)
    check(got ~= nil, where .. ": the governor box shows " .. tostring(expectText))
    local want = SHIPPED[case.key]
    if want == nil then
      -- No threshold names this state: the box's own colour, as without thresholds.
      local bare = aercNitro(world)
      governorBoxOf(bare).thresholds = nil
      want = colourIn(world, bare, case.state(), expectText)
      check(want ~= nil, where .. ": the box without thresholds shows " .. tostring(expectText))
    end
    if got ~= nil then
      check(got == want, string.format("%s: colour %s, expected %s", where, tostring(got), tostring(want)))
    end
  end
end

-- The shipped thresholds name only internal state names: no marker is left for a build to resolve.
for _, threshold in ipairs(governorBoxOf(aercNitro(WORLDS[1])).thresholds) do
  check(not string.find(threshold.value, "@i18n(", 1, true),
    "@aerc-n preflight threshold " .. threshold.value .. " is an internal state name, not a marker")
end

-- 2. User themes.
local function userTheme(thresholds)
  return {
    layout = { cols = 1, rows = 1, padding = 0, bgcolor = BLACK },
    boxes = { { col = 1, row = 1, type = "text", subtype = "governor", title = "GOV", bgcolor = BLACK, thresholds = thresholds } },
  }
end

-- 2a. On the internal names, a colour of its own for every state: every world, every state.
local NAMES = { "DISARMED", "OFF", "IDLE", "SPOOLUP", "RECOVERY", "ACTIVE", "THROFF", "LOSTHS", "AUTOROT",
  "BAILOUT", "DISABLED", "UNKNOWN", "MODE_OFF", "MODE_LIMIT" }
local OWN = {}
local function onNames()
  local list = {}
  for i, key in ipairs(NAMES) do
    OWN[key] = 0x1000 + i
    list[#list + 1] = { value = key, textcolor = OWN[key] }
  end
  return list
end

for _, world in ipairs(WORLDS) do
  for _, case in ipairs(STATES) do
    local where = "user theme on names " .. world.name .. " " .. case.label
    local got = colourIn(world, userTheme(onNames()), case.state(), shownWord(world, case.key))
    check(got == OWN[case.key], string.format("%s: colour %s, expected %s", where, tostring(got), tostring(OWN[case.key])))
  end
end

-- 2b. On the displayed words: still matched, on an installed package as well.
for _, world in ipairs(WORLDS) do
  local list, own = {}, {}
  for i, key in ipairs(NAMES) do
    own[key] = 0x2000 + i
    list[#list + 1] = { value = world.bundle.widgets.governor[key], textcolor = own[key] }
  end
  for _, case in ipairs(STATES) do
    local where = "user theme on displayed words " .. world.name .. " " .. case.label
    local got = colourIn(world, userTheme(list), case.state(), shownWord(world, case.key))
    check(got == own[case.key], string.format("%s: colour %s, expected %s", where, tostring(got), tostring(own[case.key])))
  end
end

-- 2b'. A list naming one state both ways, with two colours: the internal name decides.
for _, world in ipairs(WORLDS) do
  local word = world.bundle.widgets.governor.THROFF
  local list = { { value = word, textcolor = 0x4001 }, { value = "THROFF", textcolor = 0x4002 } }
  local got = colourIn(world, userTheme(list), armedIn(5), word)
  check(got == 0x4002, string.format("user theme naming throttle off as %s and THROFF %s: colour %s, expected %s",
    tostring(word), world.name, tostring(got), tostring(0x4002)))
end

-- 2c. While the box lists why arming is blocked, a threshold on that text wins over DISARMED.
for _, world in ipairs(WORLDS) do
  local reason = lookup(world.bundle, "app.modules.fblstatus.arming_disable_flag_7")
  local list = { { value = "DISARMED", textcolor = 0x3001 }, { value = reason, textcolor = 0x3002 } }
  local state = { armFlags = 0, armed = false, governor = 0, governorMode = 3, armDisableFlags = 1 << 7 }
  local got = colourIn(world, userTheme(list), state, reason)
  check(got == 0x3002, string.format("user theme on the blocking reason %s: colour %s, expected %s",
    world.name, tostring(got), tostring(0x3002)))
  -- Without a threshold on the reason, the box is coloured as DISARMED.
  local got2 = colourIn(world, userTheme({ { value = "DISARMED", textcolor = 0x3001 } }), state, reason)
  check(got2 == 0x3001, string.format("user theme, blocking reason shown, DISARMED threshold %s: colour %s, expected %s",
    world.name, tostring(got2), tostring(0x3001)))
  -- The same box after the reason clears while the model stays disarmed: the colour follows the
  -- text back to DISARMED, and comes back with the reason.
  local _, node = colourIn(world, userTheme(list), state, reason)
  if node then
    state.armDisableFlags = 0
    local text, after = node.text(), colourValue(node.color)
    check(text == shownWord(world, "DISARMED"), string.format("reason cleared %s: text %s, expected %s",
      world.name, tostring(text), tostring(shownWord(world, "DISARMED"))))
    check(after == 0x3001, string.format("reason cleared %s: text %s, colour %s, expected %s",
      world.name, tostring(text), tostring(after), tostring(0x3001)))
    state.armDisableFlags = 1 << 7
    local textBack, back = node.text(), colourValue(node.color)
    check(textBack == reason, string.format("reason back %s: text %s, expected %s", world.name, tostring(textBack), tostring(reason)))
    check(back == 0x3002, string.format("reason back %s: colour %s, expected %s", world.name, tostring(back), tostring(0x3002)))
  else
    check(false, "the governor label with the blocking reason is found " .. world.name)
  end
end

-- 3. A bundle whose word for one state is another state's internal name: the state still decides.
do
  local b = bundle("de")
  b.widgets.governor.THROFF = "OFF"
  local world = { name = "de-collide", bundle = b, ctx = contextFor("de-c", b) }
  for _, case in ipairs(STATES) do
    if case.key == "THROFF" or case.key == "OFF" then
      local got = colourIn(world, userTheme(onNames()), case.state(), shownWord(world, case.key))
      check(got == OWN[case.key], string.format("user theme on names, THROFF translated as OFF, %s: colour %s, expected %s",
        case.label, tostring(got), tostring(OWN[case.key])))
    end
  end
end

-- 4. In the shipped bundles no displayed word is another state's internal name. A theme listing
-- the displayed words relies on that: the internal name is tried first, so such a word would be
-- taken for the other state.
local IS_NAME = {}
for _, key in ipairs(NAMES) do IS_NAME[key] = true end
for _, pair in ipairs({ { "en", EN }, { "de", DE } }) do
  for key, word in pairs(pair[2].widgets.governor) do
    check(not (IS_NAME[word] and word ~= key), string.format("%s bundle: the word for %s, %s, is not another state's internal name",
      pair[1], key, tostring(word)))
  end
end

-- 5. @KEVD, @KSE4, @KSE5 and @AERC: the lost headspeed signal, on every page that has the box.
local function without(text) return (string.gsub(text, "%s", "")) end

-- The colour of the governor box on `phase` of a shipped theme, and the box. A long text may be
-- drawn on two lines, so the label is found by its text without the blanks and breaks.
local function shippedColour(world, name, phase, state, expectText, bare)
  local theme = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/" .. phase .. ".lua")
  state.derived, state.flight, state.themeConfig = {}, { current = {}, last = {} }, {}
  state.i18n = world.ctx
  state.zoneW, state.zoneH = 800, 480
  state.fuelLevels = { low = 30, critical = 15 }
  local box
  local built = { layout = theme.layout, boxes = function(...)
    -- A theme hands over a list, or a function that makes one. The theme's own box is not touched.
    local boxes = {}
    for i, entry in ipairs(type(theme.boxes) == "function" and theme.boxes(...) or theme.boxes) do
      if entry.subtype == "governor" then
        box = {}
        for key, value in pairs(entry) do box[key] = value end
        if bare then box.lostsignalcolor = nil end
        entry = box
      end
      boxes[i] = entry
    end
    return boxes
  end }
  drawnBy = governorModule(world)
  for _, node in ipairs(Engine.build({ x = 0, y = 0, w = 800, h = 480 }, state, built)) do
    if node.type == "label" and type(node.text) == "function" and without(tostring(node.text())) == without(expectText) then
      return colourValue(node.color), box
    end
  end
  return nil, box
end

local PAGES = {}
for _, name in ipairs({ "@kevd", "@kse4", "@kse5", "@aerc" }) do
  for _, phase in ipairs({ "preflight", "inflight", "postflight" }) do
    local _, box = shippedColour(WORLDS[1], name, phase, armedIn(4), shownWord(WORLDS[1], "ACTIVE"))
    if box then PAGES[#PAGES + 1] = { name, phase } end
  end
end
check(#PAGES == 8, "@kevd has the governor box on three pages, @kse4 and @kse5 on two and @aerc on one, found " .. #PAGES)

for _, page in ipairs(PAGES) do
  for _, world in ipairs(WORLDS) do
    for _, case in ipairs(STATES) do
      local where = page[1] .. " " .. page[2] .. " " .. world.name .. " " .. case.label
      local expectText = shownWord(world, case.key)
      local got, box = shippedColour(world, page[1], page[2], case.state(), expectText)
      check(got ~= nil, where .. ": the governor box shows " .. tostring(expectText))
      if got ~= nil then
        local want = shippedColour(world, page[1], page[2], case.state(), expectText, true)
        if case.key == "LOSTHS" then
          want = Utils.normalizeColor(box.warningcolor, nil)
          check(box.warningcolor ~= nil and want ~= Utils.normalizeColor(box.activecolor, nil), where .. ": the box has a warning colour of its own")
        end
        check(got == want, string.format("%s: colour %s, expected %s", where, tostring(got), tostring(want)))
      end
    end
  end
end

-- 6. User themes: `lostsignalcolor` on the box, alone and beside thresholds.
local OWN_COLOURS = { warningcolor = 0x5001, activecolor = 0x5002, textcolor = 0x5003, bgcolor = 0x5004 }
local function ownBox(extra)
  local theme = userTheme(nil)
  for key, value in pairs(OWN_COLOURS) do theme.boxes[1][key] = value end
  for key, value in pairs(extra) do theme.boxes[1][key] = value end
  return theme
end

local LOST = 0x5005
for _, world in ipairs(WORLDS) do
  for _, case in ipairs(STATES) do
    local where = "user theme, lostsignalcolor " .. world.name .. " " .. case.label
    local expectText = shownWord(world, case.key)
    local bare = colourIn(world, ownBox({}), case.state(), expectText)
    local got = colourIn(world, ownBox({ lostsignalcolor = LOST }), case.state(), expectText)
    local want = case.key == "LOSTHS" and LOST or bare
    check(got ~= nil and got == want, string.format("%s: colour %s, expected %s", where, tostring(got), tostring(want)))
    if case.key == "LOSTHS" then
      check(bare == OWN_COLOURS.activecolor, where .. ": a box without the key keeps activecolor, got " .. tostring(bare))
    end
  end

  local word = shownWord(world, "LOSTHS")
  local function lost(what, extra, want, state, text)
    local got = colourIn(world, ownBox(extra), state or armedIn(6), text or word)
    check(got == want, string.format("%s %s: colour %s, expected %s", what, world.name, tostring(got), tostring(want)))
  end
  lost("a threshold on LOSTHS wins over lostsignalcolor",
    { lostsignalcolor = LOST, thresholds = { { value = "LOSTHS", textcolor = 0x5006 } } }, 0x5006)
  lost("a threshold on another state leaves lostsignalcolor",
    { lostsignalcolor = LOST, thresholds = { { value = "ACTIVE", textcolor = 0x5006 } } }, LOST)
  lost("a colour name in lostsignalcolor", { lostsignalcolor = "red" }, colour("red"))
  lost("a word that is no colour in lostsignalcolor", { lostsignalcolor = "nocolour" }, OWN_COLOURS.textcolor)
  lost("lostsignalcolor like the box's background", { lostsignalcolor = OWN_COLOURS.bgcolor }, OWN_COLOURS.textcolor)
  lost("the same, both by name", { lostsignalcolor = "red", bgcolor = "red" }, OWN_COLOURS.textcolor)
  lost("activecolor like the box's background, both by name", { activecolor = "green", bgcolor = "GREEN" },
    OWN_COLOURS.textcolor, armedIn(4), shownWord(world, "ACTIVE"))
  lost("a background by another name", { lostsignalcolor = "red", bgcolor = "blue" }, colour("red"))
  -- A box that names no background stands on a white tile, one with `false` on whatever lies under it.
  local function onWhite(what, extra, want, state, text)
    local theme = ownBox(extra)
    theme.boxes[1].bgcolor = nil
    local got = colourIn(world, theme, state or armedIn(6), text or word)
    check(got == want, string.format("no bgcolor, %s %s: colour %s, expected %s", what, world.name, tostring(got), tostring(want)))
  end
  onWhite("lostsignalcolor white", { lostsignalcolor = WHITE }, OWN_COLOURS.textcolor)
  onWhite("lostsignalcolor white by name", { lostsignalcolor = "white" }, OWN_COLOURS.textcolor)
  onWhite("lostsignalcolor red", { lostsignalcolor = "red" }, colour("red"))
  onWhite("activecolor white", { activecolor = WHITE }, OWN_COLOURS.textcolor, armedIn(4), shownWord(world, "ACTIVE"))
  onWhite("warningcolor white", { warningcolor = WHITE }, OWN_COLOURS.textcolor, armedIn(3), shownWord(world, "RECOVERY"))
  onWhite("warningcolor white, not armed", { warningcolor = WHITE }, OWN_COLOURS.textcolor,
    { armFlags = 0, armed = false, governor = 0, governorMode = 3 }, shownWord(world, "DISARMED"))
  lost("bgcolor false, lostsignalcolor white", { lostsignalcolor = WHITE, bgcolor = false }, WHITE)
  lost("a word that is no colour as the background", { lostsignalcolor = "white", bgcolor = "nocolour" }, colour("white"))
  -- The same box while it stands: the signal is lost and comes back.
  local flying = armedIn(4)
  local before, node = colourIn(world, ownBox({ lostsignalcolor = LOST }), flying, shownWord(world, "ACTIVE"))
  check(before == OWN_COLOURS.activecolor, "a standing box " .. world.name .. ": ACTIVE has activecolor, got " .. tostring(before))
  flying.governor = 6
  check(node and colourValue(node.color) == LOST, "a standing box " .. world.name .. ": the signal is lost, the colour follows")
  flying.governor = 4
  check(node and colourValue(node.color) == OWN_COLOURS.activecolor, "a standing box " .. world.name .. ": the signal is back, the colour too")
  -- An armed model whose box lists a reason against arming: the colour follows the state.
  local blocked = armedIn(6)
  blocked.armDisableFlags = 1 << 7
  lost("a blocking reason shown while the signal is lost", { lostsignalcolor = LOST }, LOST, blocked,
    lookup(world.bundle, "app.modules.fblstatus.arming_disable_flag_7"))
  -- The two modes without a state show the mode, whatever number the sensor was left on.
  lost("mode OFF, the sensor on LOSTHS", { lostsignalcolor = LOST }, OWN_COLOURS.activecolor, armedIn(6, 0), shownWord(world, "MODE_OFF"))
  lost("mode LIMIT, the sensor on LOSTHS", { lostsignalcolor = LOST }, OWN_COLOURS.activecolor, armedIn(6, 1), shownWord(world, "MODE_LIMIT"))
end

print(string.format("%d governor colour checks, %d failures", checks, failures))
Stubs.releaseCard()
os.exit(failures == 0 and 0 or 1)
