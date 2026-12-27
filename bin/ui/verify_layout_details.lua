-- Where names and controls end, with the letter widths of EdgeTX's fonts and on the three screens the suite
-- targets:
--   the name of every menu tile, English and German, stands on two lines that fit the tile, and a word is
--   parted only with a hyphen between two syllables;
--   on pages whose rows hold one, two or four controls the last one ends in the same column;
--   a section's title ends above the bar below it.
--   lua5.3 bin/ui/verify_layout_details.lua            the pages on all three screens
--   lua5.3 bin/ui/verify_layout_details.lua 480 272    the pages on one of them
if not arg[1] then
  -- One screen in one run: the stubs, and with them the screen's size, stand for the whole program.
  local failed = false
  for _, screen in ipairs({ "800 480", "480 320", "480 272" }) do
    if not os.execute(string.format('%s %s %s', arg[-1], arg[0], screen)) then failed = true end
  end
  os.exit(failed and 1 or 0)
end
local failures, checks = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local WIDTHS = dofile("bin/dashboard/edgetx_font_widths.lua")
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
LCD_W, LCD_H = tonumber(arg[1]), tonumber(arg[2])
Stubs.installTool()
for name in assert(io.popen('ls -1 "src/rfsuite/tasks/msp/api"')):lines() do
  local ok, api = pcall(function() return assert(loadfile("src/rfsuite/tasks/msp/api/" .. name))() end)
  if ok and type(api) == "table" and api.command and api.simulatorResponse then
    FC.replies[api.command] = api.simulatorResponse
  end
end

-- The accounting stubs have no smallest font; EdgeTX has one on every colour radio.
TINSIZE = TINSIZE or 0x7A00
local fonts
local function face(font)
  return font == MIDSIZE and fonts.L or font == TINSIZE and fonts.XXS or font == SMLSIZE and fonts.XS or fonts.STD
end
lcd.sizeText = function(text, font)
  local f, n = face(font), 0
  for _, c in utf8.codes(tostring(text or "")) do n = n + (f[c] or f[110]) end
  return n, f.line
end

-- 1. The tiles. The names are the menu's titles, read out of the manifest and the two language files.
local function load(path) return assert(loadfile("src/rfsuite/" .. path))() end
local LANGUAGES = { en = load("i18n/en.lua"), de = load("i18n/de.lua") }
local manifest = assert(io.open("src/rfsuite/app/manifest.lua", "rb")):read("a")
local names, seen, numbered = {}, {}, 0
for step, key in string.gmatch(manifest, 'title = ([^"\n]*)"[^@\n]*@i18n%(([^)]+)%)@"') do
  -- The setup's menu numbers its steps: title = 8 .. ". " .. "@i18n(...)@".
  step = string.match(step, "%d+")
  for language, texts in pairs(LANGUAGES) do
    local at = texts.strings or texts
    for part in string.gmatch(key, "[^.]+") do at = type(at) == "table" and at[part] or nil end
    if type(at) == "string" and step then at = step .. ". " .. at end
    local id = (step and step .. ". " or "") .. key
    if type(at) == "string" and not seen[language .. id] then
      seen[language .. id] = true
      if step then numbered = numbered + 1 end
      names[#names + 1] = { text = at, language = language, key = id }
    end
  end
end
equal(#names > 150, true, "the menu's names were read (" .. #names .. ")")
equal(numbered, 48, "with the numbered steps of both setups, nineteen and five, in both languages")

-- German names whose place was read by a person: how many characters stand on the first line before the
-- hyphen, a step's number among them,
-- at 800x480 and at 480 wide; 0 where the name stands on one line.
local READ = {
  ["app.modules.accelerometer.name"] = { 6, 0 },
  ["app.modules.audio_events_adjustment.name"] = { 7, 0 },
  ["app.modules.flight_tuning.name"] = { 6, 6 },
  ["app.modules.helicopter_setup.governor"] = { 8, 0 },
  ["8. app.modules.helicopter_setup.governor"] = { 7, 0 },
  ["app.modules.helicopter_setup.gyroCheck"] = { 7, 0 },
  ["18. app.modules.helicopter_setup.gyroCheck"] = { 8, 0 },
  ["app.modules.helicopter_setup.swash"] = { 6, 0 },
  ["6. app.modules.helicopter_setup.swash"] = { 9, 0 },
}
for _, screen in ipairs({ { "lrg", 112, 1 }, { "std", 104, 2 }, { "std", 100, 2 } }) do
  fonts = WIDTHS[screen[1]]
  local size, room = screen[2], screen[2] - 8
  local tag = "tile " .. size .. " "
  local Tiles = load("ui/tiles.lua")
  local readSeen = 0
  for _, name in ipairs(names) do
    local nodes = {}
    Tiles.append(nodes, 0, 0, size, nil, name.text, false, nil, true)
    local label = nodes[#nodes]
    local lines, wide = 0, 0
    for line in string.gmatch(label.text .. "\n", "([^\n]*)\n") do
      lines = lines + 1
      wide = math.max(wide, (lcd.sizeText(line, label.font)))
    end
    equal(wide <= room, true, tag .. name.language .. " " .. name.text .. ": each line fits (" .. wide .. " of " .. room .. ")")
    equal(lines <= 2, true, tag .. name.language .. " " .. name.text .. ": two lines at most")
    -- Broken at a space, behind a hyphen of its own, or with a hyphen that was put in.
    local whole = string.gsub(label.text, "\n", " ") == name.text or string.gsub(label.text, "\n", "") == name.text
      or string.gsub(label.text, "%-\n", "") == name.text
    equal(whole, true, tag .. name.language .. " " .. name.text .. ": no letter is lost")
    local read = name.language == "de" and READ[name.key]
    if read then
      readSeen = readSeen + 1
      local at = string.find(label.text, "-\n", 1, true)
      -- One of them fits the larger tile of the 480 wide screens whole.
      local whole = lcd.sizeText(name.text, SMLSIZE) <= room
      equal(at and at - 1 or 0, whole and 0 or read[screen[3]], tag .. name.key .. ": where it is parted")
    end
  end
  equal(readSeen, 9, tag .. "the names read by a person are among them")
end

-- 2. The pages.
local Home = load("ui/home.lua")
Home.init({})
for _ = 1, 40 do Stubs.tick(); Home.run(0) end
local state = assert(find(Home.run, "state"), "home state missing")
local M = assert(find(Home.run, "M"), "home module table missing")
assert(find(Home.run, "ensurePageRegistry"), "page registry loader missing")()
local registry = assert(find(Home.run, "PageRegistry"), "page registry missing")
state.initialLoad, state.hosted = false, false
local current
state.menu.getCurrentMenuId = function() return current end
state.menu.isRoot = function() return false end
local function page()
  local trees = Stubs.lvgl.trees
  for t = #trees, 1, -1 do
    for _, node in ipairs(trees[t]) do if node.type == "page" then return node end end
  end
end
local CONTROLS = { numberEdit = true, choice = true, textEdit = true }
for _, id in ipairs({ "flight_tuning_governor_page", "flight_tuning_advanced_rescue_page", "setup_radio_config_page" }) do
  current = id
  registry.get(id)
  M.buildUI()
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  state.pendingBuildUI = false
  -- A governor that is on, so that its page shows its rows.
  local session = _G.rfsuite.session
  session.governorFeature, session.governorMode = true, 3
  M.buildUI()
  local rows, count, order, bar = {}, {}, {}, nil
  for _, node in ipairs(page().children) do
    if node.type == "rectangle" and node.h == 3 then bar = node end
    local help = node.type == "button" and node.text == "?"
    if CONTROLS[node.type] or help then
      if not rows[node.y] then order[#order + 1] = node.y end
      rows[node.y] = math.max(rows[node.y] or 0, node.x + node.w)
      count[node.y] = (count[node.y] or 0) + 1
    end
  end
  equal(#order >= 3 and bar ~= nil, true, id .. ": its rows are drawn")
  local column = bar and bar.x + bar.w - 10 or 0
  for _, y in ipairs(order) do
    -- Whole pixels: four fields share the width, so up to three may be left over. On Rescue one row holds the
    -- first field of two alone.
    if count[y] > 1 or rows[y] > column / 2 + 100 then
      equal(rows[y] <= column and rows[y] >= column - 3, true, id .. ": the row at " .. y .. " ends at " .. column .. ", " .. rows[y])
    end
  end
end

-- 3. A section's title, and a text field among rows with a `?`.
for _, screen in ipairs({ { 800, 480, "lrg" }, { 480, 320, "std" }, { 480, 272, "std" } }) do
  LCD_W, LCD_H = screen[1], screen[2]
  lvgl.UI_ELEMENT_HEIGHT = LCD_W >= 760 and 44 or 32
  fonts = WIDTHS[screen[3]]
  local modules = {}
  _G.rfsuite.require = function(path)
    modules[path] = modules[path] or load(path)
    return modules[path]
  end
  local tag = LCD_W .. "x" .. LCD_H .. " "
  local Controls = _G.rfsuite.require("ui/controls.lua")
  for _, name in ipairs({ "appendStaticSectionHeader", "appendSectionHeader" }) do
    local nodes = {}
    Controls[name](nodes, 6, 100, LCD_W - 20, "Telemetry", true, function() end)
    local title, bar
    for _, node in ipairs(nodes) do
      if node.text == "Telemetry" then title = node end
      if node.type == "rectangle" and node.h == 3 then bar = node end
    end
    equal(title.y + fonts.L.line <= bar.y, true, tag .. name .. ": the title ends at " .. (title.y + fonts.L.line) .. ", the bar is at " .. bar.y)
  end
  -- The setup's tables: the name of a row fits its column, and a table of four profiles keeps the room its
  -- longest value needs.
  local function table_(row, columns)
    local names = setmetatable({ steps = {}, numberedSteps = {}, cardCount = "(%d/%d)", cardPlace = "%s (%d/%d)",
      stepCounter = "Step %d/19" }, { __index = function(_, key) return key end })
    for i = 1, 19 do names.numberedSteps[i], names.steps[i] = i .. ". step", "step" end
    local cells, heads = {}, {}
    for i = 1, columns do cells[i], heads[i] = "1000°/s 100%", "Profile " .. i end
    local card = { title = "Card", rows = {}, table = { columns = heads, rows = { { label = row, cells = cells } } } }
    local job = load("app/pages/helicopter_setup/view.lua").new({ L = names, step = 5, card = 1, cards = { card },
      palette = setmetatable({}, { __index = function(_, role) return role end }), canEdit = true, canNext = true,
      dirty = {}, openStepMenu = function() end, requestSteps = function() end }, { w = LCD_W, h = LCD_H }, {})
    while not job:step() do end
    local fits, seenCells = true, 0
    for _, node in ipairs(job.children) do
      if node.type == "label" and (node.text == row or node.text == cells[1]) then
        seenCells = seenCells + 1
        if lcd.sizeText(node.text, SMLSIZE) > node.w then fits = false end
      end
    end
    return seenCells == columns + 1 and fits
  end
  equal(table_("Collective", 4), true, tag .. "the setup's table of four profiles shows its longest value")
  equal(table_(LANGUAGES.de.app.modules.helicopter_setup.linkRatio, 2), true, tag .. "the link table shows its longest name")
  local text, number = {}, {}
  Controls.appendTextField(text, 6, 100, LCD_W - 20, "Name", { besideHelp = true })
  Controls.appendNumberField(number, 6, 100, LCD_W - 20, "Cells", { helpText = "Text" })
  local function field(list) for _, n in ipairs(list) do if CONTROLS[n.type] then return n.x .. "+" .. n.w end end end
  equal(field(text), field(number), tag .. "a text field stands in the column of the fields with a ?")
end

print(string.format("layout details: %d checks, %d failed", checks, failures))
if failures > 0 then os.exit(1) end
