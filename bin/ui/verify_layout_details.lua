-- Where names and controls end, with the letter widths of EdgeTX's fonts and on the three screens the suite
-- targets:
--   the name of every menu tile, English and German, stands on two lines that fit the tile, and a word is
--   parted only with a hyphen between two syllables;
--   on pages whose rows hold one, two or four controls the last one ends in the same column;
--   a section's title ends above the bar below it.
--   on pages whose rows hold two fields no word is parted, and each field shows its widest value.
--   lua5.3 bin/ui/verify_layout_details.lua            the pages on all three screens
--   lua5.3 bin/ui/verify_layout_details.lua 480 272    the pages on one of them
-- For translators, any language file, finished or not:
--   lua5.3 bin/ui/verify_layout_details.lua --language src/rfsuite/i18n/de.lua
-- lists the texts of the tiles and of these rows that do not fit, on which screen, and how many letters would.
-- It ends with 1 where one is cut or a row's text takes more than two lines.
local LANGUAGE = arg[1] == "--language" and (arg[2] or error("--language needs a file")) or arg[3]
if not tonumber(arg[1]) then
  -- One screen in one run: the stubs, and with them the screen's size, stand for the whole program.
  local failed = false
  for _, screen in ipairs({ "800 480", "480 320", "480 272" }) do
    if not os.execute(string.format('%s %s %s%s', arg[-1], arg[0], screen, LANGUAGE and ' "' .. LANGUAGE .. '"' or "")) then
      failed = true
    end
  end
  if LANGUAGE and not failed then print("No text of a tile or of a row with two fields is too long.") end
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
-- A letter without a width is taken for an "n", and named at the end.
local unknown = {}
lcd.sizeText = function(text, font)
  local f, n = face(font), 0
  for _, c in utf8.codes(tostring(text or "")) do
    if not f[c] and c ~= 10 then unknown[utf8.char(c)] = true end
    n = n + (f[c] or f[110])
  end
  return n, f.line
end

local screenFonts = WIDTHS[LCD_W >= 800 and "lrg" or "std"]
fonts = screenFonts
local function load(path) return assert(loadfile("src/rfsuite/" .. path))() end
-- The pages are drawn by the tool itself.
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
-- 1. The tiles. The names are the menu's titles, read out of the manifest and the two language files.
local LANGUAGES = { en = load("i18n/en.lua"), de = load("i18n/de.lua") }
local function textAt(texts, key)
  local at = texts.strings or texts
  for part in string.gmatch(key, "[^.]+") do at = type(at) == "table" and at[part] or nil end
  return type(at) == "string" and at or nil
end
if LANGUAGE then LANGUAGES = { language = assert(loadfile(LANGUAGE))() } end
local manifest = assert(io.open("src/rfsuite/app/manifest.lua", "rb")):read("a")
local names, seen, numbered = {}, {}, 0
for step, key in string.gmatch(manifest, 'title = ([^"\n]*)"[^@\n]*@i18n%(([^)]+)%)@"') do
  -- The setup's menu numbers its steps: title = 8 .. ". " .. "@i18n(...)@".
  step = string.match(step, "%d+")
  for language, texts in pairs(LANGUAGES) do
    local at = textAt(texts, key)
    if at and step then at = step .. ". " .. at end
    local id = (step and step .. ". " or "") .. key
    if at and not seen[language .. id] then
      seen[language .. id] = true
      if step then numbered = numbered + 1 end
      names[#names + 1] = { text = at, language = language, key = id }
    end
  end
end

-- The pieces EdgeTX does not break: it breaks a line at a space and at , . ; : - _ (LV_TXT_BREAK_CHARS).
local function words(text) return string.gmatch(text, "[^ \n,.;:%-_]+[,.;:%-_]*") end
local function widest(text, font)
  local word, wide = "", 0
  for piece in words(text) do
    local w = lcd.sizeText(piece, font)
    if w > wide then word, wide = piece, w end
  end
  return word, wide
end

-- The lines a text takes in `width`; two fit a row, and a third would stand in the next one.
local function lineCount(text, font, width)
  local lines = 0
  for part in string.gmatch(text .. "\n", "([^\n]*)\n") do
    local line = ""
    lines = lines + 1
    for word, space in string.gmatch(part, "([^ ,.;:%-_]*[,.;:%-_]*)( *)") do
      if line ~= "" and lcd.sizeText(line .. word, font) > width then lines, line = lines + 1, "" end
      line = line .. word .. space
    end
  end
  return lines
end

-- The pages whose rows hold a name and two fields, drawn with the texts `texts` answers; a text it has not is
-- English, as in a package. Answers the page's labels, its fields, and the key behind each text.
local ROW_PAGES = { "flight_tuning_advanced_autolevel_page", "flight_tuning_advanced_filters_page",
  "flight_tuning_advanced_main_rotor_page", "flight_tuning_advanced_pid_controller_page",
  "flight_tuning_advanced_rescue_page", "flight_tuning_advanced_tail_rotor_page", "setup_radio_config_page" }
local ENGLISH = load("i18n/en.lua")
local function drawRows(id, texts)
  local keys, labels, fields = {}, {}, {}
  state.i18n = { t = function(key)
    local text = texts(key)
    if text then keys[text] = keys[text] or key end
    return text or textAt(ENGLISH, key) or key
  end }
  current = id
  registry.get(id)
  M.buildUI()
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  state.pendingBuildUI = false
  -- With a governor and with master gains, so that every row is drawn.
  local session = _G.rfsuite.session
  session.governorFeature, session.governorMode, session.hasMasterGain = true, 3, true
  M.buildUI()
  for _, node in ipairs(page().children) do
    if node.type == "label" and node.w and type(node.text) == "string" then labels[#labels + 1] = node end
    if node.type == "numberEdit" then fields[#fields + 1] = node end
  end
  state.i18n = nil
  return labels, fields, keys
end

if LANGUAGE then
  local cut = 0
  local function report(note, key, text, word, wide, room)
    if note == "cut" or note == "long" then cut = cut + 1 end
    local letters = utf8.len(word)
    print(string.format('%dx%d  %-7s %s = "%s": "%s" is %d wide, there is room for %d, about %d of its %d letters',
      LCD_W, LCD_H, note, key, text, word, wide, room, math.floor(letters * room / wide), letters))
  end
  local size = LCD_W >= 800 and 112 or LCD_H >= 320 and 100 or 104
  local Tiles = load("ui/tiles.lua")
  for _, name in ipairs(names) do
    local nodes = {}
    Tiles.append(nodes, 0, 0, size, nil, name.text, false, nil, true)
    local label, room = nodes[#nodes], size - 8
    local plain = string.gsub(label.text, "\n", " ") == name.text or string.gsub(label.text, "\n", "") == name.text
    local shown, wide = "", 0
    for line in string.gmatch(label.text, "[^\n]+") do
      if lcd.sizeText(line, label.font) > wide then shown, wide = line, (lcd.sizeText(line, label.font)) end
    end
    if wide > room then
      report("cut", name.key, name.text, shown, wide, room)
    elseif not plain or label.font == TINSIZE then
      local word, full = widest(name.text, SMLSIZE)
      if plain then word, full = shown, (lcd.sizeText(shown, SMLSIZE)) end
      report(plain and "small" or "parted", name.key, name.text, word, full, room)
    end
  end
  for _, id in ipairs(ROW_PAGES) do
    local labels, _, keys = drawRows(id, function(key) return textAt(LANGUAGES.language, key) end)
    for _, node in ipairs(labels) do
      local word, wide = widest(node.text, node.font)
      local lines = lineCount(node.text, node.font, node.w)
      if wide > node.w or lines > 2 then
        -- A label put together from two texts names both keys.
        local from = keys[node.text] and { keys[node.text] } or {}
        if #from == 0 then
          for text, key in pairs(keys) do if string.find(node.text, text, 1, true) then from[#from + 1] = key end end
          table.sort(from)
        end
        if #from > 0 and wide > node.w then
          report("cut", table.concat(from, " + "), node.text, word, wide, node.w)
        elseif #from > 0 then
          report("long", table.concat(from, " + "), node.text, node.text, (lcd.sizeText(node.text, node.font)), 2 * node.w)
        end
      end
    end
  end
  local missing = {}
  for letter in pairs(unknown) do missing[#missing + 1] = letter end
  table.sort(missing)
  if #missing > 0 then
    print("Letters without a width in bin/dashboard/edgetx_font_widths.lua, counted as an n: " .. table.concat(missing, " "))
  end
  os.exit((cut > 0 or #missing > 0) and 1 or 0)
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
  -- A French name: the smaller font at a space comes before a parted word.
  local nodes = {}
  Tiles.append(nodes, 0, 0, size, nil, "Bande Passante PID", false, nil, true)
  equal(nodes[#nodes].text, "Bande\nPassante PID", tag .. "a name with a space is broken at it")
  equal(nodes[#nodes].font, size == 112 and TINSIZE or SMLSIZE, tag .. "and only there in the smallest font")
end

-- 2. The pages.
fonts = screenFonts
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

-- 3. The rows with two fields. The German and the English names, and two French ones that are longer.
local FRENCH = {
  ["app.pages.flight_tuning_advanced_filters.dyn_notch"] = "Filtres Dynamiques",
  ["app.pages.flight_tuning_advanced_filters.notch_c"] = "Nombre de Notch",
}
for language, texts in pairs({ en = function(key) return textAt(LANGUAGES.en, key) end,
  de = function(key) return textAt(LANGUAGES.de, key) end, fr = function(key) return FRENCH[key] end }) do
  for _, id in ipairs(language == "fr" and { "flight_tuning_advanced_filters_page" } or ROW_PAGES) do
    local tag = language .. " " .. id
    local labels, fields, keys = drawRows(id, texts)
    local translated = 0
    for _, node in ipairs(labels) do
      if keys[node.text] then translated = translated + 1 end
      local word, wide = widest(node.text, node.font)
      equal(wide <= node.w, true, tag .. ": \"" .. word .. "\" is not parted (" .. wide .. " of " .. node.w .. ")")
      equal(lineCount(node.text, node.font, node.w) <= 2, true, tag .. ": \"" .. node.text .. "\" takes two lines at most")
      if lineCount(node.text, node.font, node.w) > 1 then
        for word in string.gmatch(node.text, "[^ ]+ ") do
          for piece in string.gmatch(word, "[^,.;:%-_]+[,.;:%-_]* ?") do
            equal(lcd.sizeText(piece, node.font) <= node.w, true, tag .. ": the space behind \"" .. piece .. "\" stays on its line")
          end
        end
      end
    end
    equal(translated >= (language == "fr" and 2 or 4), true, tag .. ": its names are in this language, " .. translated)
    -- EdgeTX keeps 14 pixels around the number, 18 on the largest screen (NumberEdit, PAD_MEDIUM, PAD_SMALL, PAD_BORDER).
    for _, node in ipairs(fields) do
      local value = lcd.sizeText(node.display(node.max), 0) + (LCD_W >= 800 and 18 or 14)
      equal(value <= node.w, true, tag .. ": " .. node.display(node.max) .. " fits its field (" .. value .. " of " .. node.w .. ")")
    end
  end
end
-- Texts nobody would write: every control stays on the screen, and no field covers another.
local LONG = { ["app.pages.flight_tuning_advanced_filters.notch_c"] = string.rep("W", 60),
  ["app.pages.flight_tuning_advanced_filters.dyn_notch"] = string.rep("W", 60) }
local labels, fields = drawRows("flight_tuning_advanced_filters_page", function(key) return LONG[key] end)
for _, list in ipairs({ labels, fields }) do
  for _, node in ipairs(list) do
    equal(node.x >= 0 and node.w > 20 and node.x + node.w <= LCD_W, true, "a control stays on the screen with texts too long, " .. node.x .. "+" .. node.w)
  end
end
for i = 2, #fields do
  equal(fields[i].y ~= fields[i - 1].y or fields[i].x >= fields[i - 1].x + fields[i - 1].w, true, "two fields of a row stand side by side")
end

-- 4. A section's title, and a text field among rows with a `?`.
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
  -- A value with fewer letters than the one before it can still be the wider one: the fields have room for it.
  do
    local Rows = load("ui/field_rows.lua")(Controls)
    local function shows(text) return { label = "Max", min = 0, max = 1, display = function() return text end } end
    local wide, narrow = "WWW", "iiiiii"
    equal(lcd.sizeText(wide, 0) > lcd.sizeText(narrow, 0), true, tag .. "control: the shorter value is the wider one")
    for _, row in ipairs({ { left = shows(narrow), right = shows(wide) }, { left = shows(wide), right = shows(narrow) } }) do
      row.name = string.rep("W", 60)
      local edit, need = Rows.columns(LCD_W - 20, { row }).edit, lcd.sizeText(wide, 0) + (LCD_W >= 800 and 18 or 14)
      equal(edit >= need and edit < math.floor((LCD_W - 20) * 0.24), true, tag .. row.left.display() .. ", " .. row.right.display()
        .. ": the fields give up width, but not for the wider value (" .. need .. " of " .. edit .. ")")
    end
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

equal(next(unknown), nil, "every letter has a width")
print(string.format("layout details: %d checks, %d failed", checks, failures))
if failures > 0 then os.exit(1) end
