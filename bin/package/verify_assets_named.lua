-- Fails on a packaged sound or picture that no code names.
--
--   lua5.3 bin/package/verify_assets_named.lua              the check
--   lua5.3 bin/package/verify_assets_named.lua --self-test  proves that it can fail
--
-- The packager copies the suite's folders as they are, so a sound or a picture whose last caller went
-- stays on every radio unnoticed. A file counts as named only by its whole path: written
-- out in the code, or made from the parts the code itself joins. Each rule below stands for one such
-- join, reads the parts from the source and insists that the join is still spelled there. A bare word
-- in the code that happens to equal a file's name does not count, and neither does a comment.
--
-- It proves that the code names a file, not that a pilot can get to the line that does.
--
-- Run from the repository root. Exit status: 0 green, 1 red, 2 the file list came back empty.

local CORE = "src/rfsuite/"
local AUDIO = CORE .. "lib/audio.lua"
local TELLER = CORE .. "tasks/events/telemetry_bg/adjustments.lua"
local WORDS = CORE .. "tasks/events/telemetry_bg/adjustment_words.lua"
local PAGES = CORE .. "app/pages/init.lua"
local PALETTE = CORE .. "ui/palette.lua"
local SCHEMES = CORE .. "lib/color_schemes.lua"
local THEME_SCAN = CORE .. "app/pages/settings/dashboard/lib.lua"
local MENU_LIST = CORE .. "widgets/dashboard/menu_list.lua"
local QUICK_MENU = CORE .. "widgets/dashboard/fullscreen_menu.lua"
local ROLL = CORE .. "widgets/dashboard/menu_roll_sources.lua"
local DIAGRAMS = CORE .. "app/pages/helicopter_setup/diagrams.lua"
local SERVO_TYPE = CORE .. "app/pages/helicopter_setup/steps/servoType.lua"
local WIZARD = "app/pages/helicopter_setup/gfx/"

-- Files no code names that stay in the package, each with the reason. `*` stands for one folder. An
-- entry is red once none of its files is left, or the code names one of them.
local ARTWORK = "a wizard drawing no card shows yet (docs/developer/helicopter-wizard-artwork.md)"
local RETURNS = "its page is commented out in app/pages/init.lua and is meant to return"
local DISABLED = "its page's entry in app/manifest.lua is disabled"
local KEPT = {
  ["app/pages/tools/diagnostics/fblsensors/icon.png"] = RETURNS,
  ["app/icons/*/tools_diagnostics_fblsensors_icon.png"] = RETURNS,
  ["widgets/dashboard/roll_icons/*/settings_shortcuts_page.png"] = DISABLED,
}
for _, set in ipairs({ "dark", "light", "small", "small_light" }) do
  for _, name in ipairs({ "rate-3d-yaw", "rate-sport-yaw", "rate-trainer-yaw", "tail-bidirectional-move", "tail-motor-move" }) do
    KEPT[WIZARD .. set .. "/" .. name .. ".png"] = ARTWORK
  end
end

local failures = 0
local function fail(...)
  failures = failures + 1
  print("FAIL " .. string.format(...))
end

-- ---------------------------------------------------------------------------------------------------
-- The files. git names them on every system, new ones not yet added included; a tree exported without
-- its .git falls back on `find`.

local EXTENSIONS = { wav = true, png = true, jpg = true, jpeg = true, bmp = true, gif = true }

local function readFile(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local text = file:read("a")
  file:close()
  return (string.gsub(text, "\r", ""))
end

local function exists(path)
  local file = io.open(path, "rb")
  if file then file:close() end
  return file ~= nil
end

local function listFiles()
  local sources, assets = {}, {}
  for _, command in ipairs({ 'git -c core.quotepath=off ls-files -c -o --exclude-standard "src"', "find src -type f" }) do
    local pipe = io.popen(command)
    if pipe then
      for path in pipe:lines() do
        local extension = string.lower(string.match(path, "%.(%w+)$") or "")
        -- A file deleted but not yet committed is still in git's list.
        if extension == "lua" and exists(path) then
          sources[#sources + 1] = path
        elseif EXTENSIONS[extension] and exists(path) then
          assets[#assets + 1] = path
        end
      end
      pipe:close()
    end
    if #sources > 0 then break end
  end
  return sources, assets
end

-- ---------------------------------------------------------------------------------------------------
-- The code without its comments, and the strings in it.

local function longBracketEnd(text, at)
  local level = string.match(text, "^%[(=*)%[", at)
  if level == nil then return nil end
  local _, close = string.find(text, "]" .. level .. "]", at, true)
  return close or #text
end

local function scan(text)
  local kept, strings, at, from = {}, {}, 1, 1
  while true do
    local start = string.find(text, "[\"'%-%[]", at)
    if start == nil then break end
    local char = string.sub(text, start, start)
    if char == "-" then
      if string.sub(text, start, start + 1) == "--" then
        kept[#kept + 1] = string.sub(text, from, start - 1)
        local close = longBracketEnd(text, start + 2)
        at = close and close + 1 or (string.find(text, "\n", start, true) or #text + 1)
        from = at
      else
        at = start + 1
      end
    elseif char == "[" then
      local close = longBracketEnd(text, start)
      at = close and close + 1 or start + 1
    else
      local stop = start + 1
      while true do
        local hit = string.find(text, "[\\\n" .. char .. "]", stop)
        if hit == nil then stop = #text break end
        if string.sub(text, hit, hit) ~= "\\" then stop = hit break end
        stop = hit + 2
      end
      strings[#strings + 1] = string.sub(text, start + 1, stop - 1)
      at = stop + 1
    end
  end
  kept[#kept + 1] = string.sub(text, from)
  return table.concat(kept), strings
end

-- The names a theme's code gives its own pictures, as patterns for the end of a path: a whole name, or literal
-- parts with something joined between them. `dir .. "fade_" .. colour .. "_l" .. w .. ".png"` is fade_*_l*.png.
-- A name without a literal part of its own would be every picture, so it is none. What stands between the parts
-- is not known here: any word fits there.
local function pictureNames(text)
  local patterns = {}
  -- A call that holds no string is one of those words: tostring(w).
  text = string.gsub(text, '%f[%w_][%w_][%w_%.:]*%([^()"]*%)', "x")
  for run in string.gmatch(text, '[%w_%.%s"/@-]+%.png"') do
    local pattern, at = nil, 1
    while true do
      local start, stop, literal = string.find(run, '"([^"\n]*)"', at)
      if start == nil then break end
      local gap = string.sub(run, at, start - 1)
      if pattern == nil or not (string.match(gap, "^%s*%.%.") and string.match(gap, "%.%.%s*$")) then
        pattern = ""
      elseif not string.match(gap, "^%s*%.%.%s*$") then
        pattern = pattern .. "[%w_-]+"
      end
      pattern = pattern .. string.gsub(literal, "[%-%.]", "%%%0")
      if string.match(literal, "%.png$") then
        -- A folder spelled in the same join is part of the name. A variable in it can be empty, or hold a
        -- theme's name or a further folder. A name without a folder fits in each folder of the theme.
        local folder, name = string.match(pattern, "^/?(.-)([^/]*)$")
        if string.match((string.gsub(name, "%[%%w_%-%]%+", "")), "%w.*%%%.png$") then
          patterns[#patterns + 1] = "/" .. string.gsub(folder, "%[%%w_%-%]%+", "[%%w_/@-]*") .. name .. "$"
        end
        pattern = nil
      end
      at = stop + 1
    end
  end
  return patterns
end

-- ---------------------------------------------------------------------------------------------------
-- What the code names.

-- `extra` holds sources that are no files, path -> text, for the self-test.
local function collect(sources, assets, extra)
  local code, strings, missing = {}, {}, {}
  -- A source a rule reads that is not there is empty to the rule and a finding once.
  setmetatable(code, { __index = function(_, path)
    if not missing[path] then fail("%s, which a rule reads, is not there", path) end
    missing[path] = true
    return ""
  end })
  for i = 1, #sources do
    local path = sources[i]
    -- The translations are not packaged and name no file.
    if string.find(path, "/i18n/", 1, true) == nil then
      code[path], strings[path] = scan(readFile(path))
    end
  end

  for path, text in pairs(extra or {}) do code[path], strings[path] = scan(text) end

  local languages, named, current, hits = {}, {}, nil, 0
  local present = {}
  for i = 1, #assets do
    present[assets[i]] = true
    local language = string.match(assets[i], "^" .. CORE .. "audio/(%a+)/")
    if language then languages[language] = true end
  end
  local function name(path)
    path = CORE .. path
    named[path] = true
    if present[path] then hits = hits + 1 end
  end
  local function sound(path)
    -- The packager takes a language's `default` folder where there is one.
    for language in pairs(languages) do
      name("audio/" .. language .. "/" .. path)
      name("audio/" .. language .. "/default/" .. path)
    end
  end

  -- A rule that names no file that is there has lost its source, and a join that is no longer spelled
  -- the way the rule copies it names other files than the code does.
  local function rule(label, joins, run, mayBeEmpty)
    current, hits = label, 0
    for i = 1, #joins, 2 do
      if string.find(code[joins[i]], joins[i + 1], 1, true) == nil then
        fail("rule '%s': %s no longer spells %s", label, joins[i], joins[i + 1])
      end
    end
    run()
    if hits == 0 and not mayBeEmpty then fail("rule '%s' names no file that is there", label) end
  end
  local function evaluate(path, text)
    local chunk, message = load(text, "=" .. path, "t", { string = string, math = math, tonumber = tonumber })
    local ok, value = false, message
    if chunk then ok, value = pcall(chunk) end
    if ok and value ~= nil then return value end
    fail("rule '%s': cannot read %s (%s)", current, path, tostring(value))
    return nil
  end
  local function tableOf(path, declaration)
    local _, stop = string.find(code[path], declaration .. " = ", 1, true)
    local block = stop and string.match(code[path], "^%b{}", stop + 1)
    return evaluate(path, "return " .. (block or "nil")) or {}
  end

  -- Sounds.
  rule("a sound by its path", {}, function()
    for _, list in pairs(strings) do
      for i = 1, #list do
        local tone = string.match(list[i], "^/SOUNDS/rf/([%w_-]+%.wav)$")
        if tone then name("audio/" .. tone) end
        if string.match(list[i], "^[%w_-]+/[%w_/-]+%.wav$") then sound(list[i]) end
      end
    end
  end)
  rule("the arming sounds", { AUDIO, "ARM_FILE_MAP[value]", AUDIO, '"evt/" .. file' }, function()
    for _, file in pairs(tableOf(AUDIO, "local ARM_FILE_MAP")) do sound("evt/" .. file) end
  end)
  rule("the governor sounds", { AUDIO, "GOVERNOR_FILE_MAP[value]", AUDIO, '"gov/" .. file' }, function()
    for _, file in pairs(tableOf(AUDIO, "local GOVERNOR_FILE_MAP")) do sound("gov/" .. file) end
  end)
  local nameFile
  rule("the names of the adjustments", { TELLER, 'local file = nameFile(id)' }, function()
    local body = string.match(code[TELLER], "(local function nameFile%(id%).-\nend)\n")
    nameFile = evaluate(TELLER, (body or "local nameFile") .. "\nreturn nameFile")
    for id = 0, 255 do
      local file = nameFile and nameFile(id)
      if file then sound(file) end
    end
  end)
  -- Words are asked for only where the whole name has no recording.
  rule("the words of the adjustments", { TELLER, '"adj/" .. words[i] .. ".wav"' }, function()
    for id, words in pairs(evaluate(WORDS, code[WORDS]) or {}) do
      for i = 1, nameFile and nameFile(id) == nil and #words or 0 do sound("adj/" .. words[i] .. ".wav") end
    end
  end)

  -- Pictures.
  rule("a picture by its path", {}, function()
    -- Only what the code joins to the suite's own folder; any other absolute path is a place on the card.
    local function take(literal)
      local path, extension = string.match(literal, "^/([%w_/@-]+/[%w_-]+%.(%a+))$")
      if path and EXTENSIONS[extension] and extension ~= "wav" then name(path) end
    end
    for _, text in pairs(code) do
      for literal in string.gmatch(text, 'paths%.core %.%. "([^"]+)"') do take(literal) end
      for choice in string.gmatch(text, "paths%.core %.%. (%b())") do
        local _, list = scan(choice)
        for i = 1, #list do take(list[i]) end
      end
    end
  end)
  rule("the logo of a colour scheme", { SCHEMES, '"/widgets/dashboard/gfx/" .. M.LOGOS[' }, function()
    for _, file in pairs(tableOf(SCHEMES, "M.LOGOS")) do name("widgets/dashboard/gfx/" .. file) end
  end)
  local tiles = {}
  local function tile(folder, set, path)
    name(folder .. path)
    tiles[#tiles + 1] = { set, (string.gsub(path, "/", "_")) }
  end
  rule("a page's icon", { PAGES, 'iconPath = path .. "/icon.png"' }, function()
    for path in string.gmatch(code[PAGES], 'definePage%("([^"]+)"%)') do
      tile("app/pages/", "app/icons/", path .. "/icon.png")
    end
  end)
  rule("a tile's own picture", {}, function()
    for _, list in pairs(strings) do
      for i = 1, #list do
        local path = string.match(list[i], "^@pages/(.+%.%a+)$")
        if path then tile("app/pages/", "app/icons/", path) end
      end
    end
  end)
  -- Every theme's own init.lua names its page icons. theme_index.lua is made from those by the packager.
  rule("a theme's icons", {
    THEME_SCAN, 'local ICON_FILE = "icon.png"',
    THEME_SCAN, 'loadBasePath .. folder .. "/" .. ICON_FILE',
    THEME_SCAN, 'loadBasePath .. folder .. "/" .. entry.icon',
  }, function()
    local folder, set = "widgets/dashboard/themes/", "widgets/dashboard/theme_icons/"
    for path, list in pairs(strings) do
      local theme = string.match(path, "^" .. CORE .. folder .. "([^/]+)/init%.lua$")
      if theme then
        tile(folder, set, theme .. "/icon.png")
        for i = 1, #list do
          if string.match(list[i], "^[%w_/-]+%.png$") then tile(folder, set, theme .. "/" .. list[i]) end
        end
      end
    end
  end)
  -- What a theme draws itself lies in its folder or below it, apart from its icons; not every theme has some.
  rule("a theme's own pictures", {}, function()
    local patterns = {}
    for path, text in pairs(code) do
      local theme = string.match(path, "^" .. CORE .. "widgets/dashboard/themes/([^/]+)/.+%.lua$")
      if theme then
        patterns[theme] = patterns[theme] or {}
        for _, pattern in ipairs(pictureNames(text)) do table.insert(patterns[theme], pattern) end
      end
    end
    for path in pairs(present) do
      local theme, file = string.match(path, "^" .. CORE .. "widgets/dashboard/themes/([^/]+)/(.+)$")
      local own = theme and not string.match(file, "^icons/")
      for _, pattern in ipairs(own and patterns[theme] or {}) do
        -- Against the path from the suite's folder on, slash included: the code may spell all of it.
        if string.match(path, pattern, #CORE) then name(string.sub(path, #CORE + 1)) end
      end
    end
  end, true)
  rule("a tile's picture in a colour scheme", {
    PALETTE, '{ "/app/pages/", "/app/icons/" }',
    PALETTE, '{ "/widgets/dashboard/themes/", "/widgets/dashboard/theme_icons/" }',
    PALETTE, 'palette.scheme .. "/" .. joined',
  }, function()
    for scheme in pairs(tableOf(SCHEMES, "M.LOGOS")) do
      for i = 1, #tiles do name(tiles[i][1] .. scheme .. "/" .. tiles[i][2]) end
    end
  end)
  rule("a row of the rolling menu", { ROLL, 'tostring(row.icon or row.id) .. ".png"' }, function()
    local rows = {}
    local list = evaluate(MENU_LIST, code[MENU_LIST]) or {}
    local function take(menu)
      for i = 1, #menu do rows[menu[i].icon or menu[i].menuId] = true end
    end
    take(list.top or {})
    for _, menu in pairs(list.menus or {}) do take(menu) end
    for id in string.gmatch(code[QUICK_MENU], '%f[%w]id = "([%w_]+)"') do rows[id] = true end
    for scheme in pairs(tableOf(SCHEMES, "M.LOGOS")) do
      for row in pairs(rows) do name("widgets/dashboard/roll_icons/" .. scheme .. "/" .. row .. ".png") end
    end
  end)

  -- The wizard's drawings: diagrams.lua holds their names, or the parts it joins them from. A drawing
  -- has a set per colour scheme and size, but for the ONE_SET names and the three side views.
  rule("a wizard drawing", {
    DIAGRAMS, 'kind == "receiver" or kind == "esc" or kind == "servoArm"',
    DIAGRAMS, 'kind=="servoArm" and "servo-arm" or kind',
    DIAGRAMS, '(dark and (small and "small/" or "dark/")',
    DIAGRAMS, 'or small and "small_light/" or "light/") .. name .. ".png"',
    DIAGRAMS, 'local name = "swash-" .. SWASH[s]',
    DIAGRAMS, 'if s >= 2 and s <= 4 then name = name .. (w.swashRear ~= false and "-rear" or "-front") end',
    DIAGRAMS, 'name = name .. "-tail"',
    DIAGRAMS, 'GFX .. (small and "small/" or "") .. picture .. ".png"',
    SERVO_TYPE, 'return tail and "tail" or "cyclic"',
    SERVO_TYPE, '"servo-" .. group(tail) .. "-" .. preset.key',
  }, function()
    local oneSet = tableOf(DIAGRAMS, "local ONE_SET")
    local side = { ["heli-level"] = true, ["heli-remove-blades"] = true, ["heli-tail-lift"] = true }
    local function drawing(picture)
      if side[picture] then
        name(WIZARD .. picture .. ".png")
        name(WIZARD .. "small/" .. picture .. ".png")
        return
      end
      name(WIZARD .. "dark/" .. picture .. ".png")
      name(WIZARD .. "small/" .. picture .. ".png")
      if oneSet[picture] then return end
      name(WIZARD .. "light/" .. picture .. ".png")
      name(WIZARD .. "small_light/" .. picture .. ".png")
    end
    -- The names stand where a picture is chosen: in what image() is given, in the tables it picks from and
    -- in the function that puts a swashplate's name together. The rest of the file's words are no names.
    drawing("receiver")
    drawing("esc")
    for _, pattern in ipairs({ "image(%b())", "local pictures ?= ?(%b{})", "local TAIL = (%b{})",
      "local function picture%(%)(.-)\n    end\n", "local picture = (kind==.-)\n    children" }) do
      for place in string.gmatch(code[DIAGRAMS], pattern) do
        -- A card's kind it is compared with is no name, and neither is a part with an open end.
        local _, names = scan((string.gsub(place, 'kind%s*==%s*"[^"]*"', "")))
        for i = 1, #names do
          if string.match(names[i], "^%w[%w-]*%w$") then drawing(names[i]) end
        end
      end
    end
    for s, layout in ipairs(tableOf(DIAGRAMS, "local SWASH")) do
      local ends = (s >= 2 and s <= 4) and { "-rear", "-front" } or { "" }
      for i = 1, #ends do
        drawing("swash-" .. layout .. ends[i])
        drawing("swash-" .. layout .. ends[i] .. "-tail")
      end
    end
    for _, group in ipairs({ "cyclic", "tail" }) do
      local types = string.match(code[SERVO_TYPE], "\n    " .. group .. " = (%b{})") or ""
      for key in string.gmatch(types, '{ key = "([%w-]+)"') do drawing("servo-" .. group .. "-" .. key) end
    end
  end)
  return named
end

-- ---------------------------------------------------------------------------------------------------

local function keptPattern(entry)
  local pattern = string.gsub(entry, "[%-%.]", "%%%0")
  return "^" .. string.gsub(pattern, "%*", "[%%w_]+") .. "$"
end

-- The files nothing names, the kept ones apart; and the kept entries that hold no longer.
local function judge(assets, named, kept)
  local unnamed, stale, keptFiles = {}, {}, 0
  local patterns = {}
  for entry in pairs(kept) do patterns[entry] = { keptPattern(entry), 0, 0 } end
  for i = 1, #assets do
    local path, excused = assets[i], false
    local short = string.gsub(path, "^" .. CORE, "")
    for _, hit in pairs(patterns) do
      if string.match(short, hit[1]) then
        excused = true
        hit[2] = hit[2] + 1
        if named[path] then hit[3] = hit[3] + 1 end
      end
    end
    if not named[path] then
      if excused then keptFiles = keptFiles + 1 else unnamed[#unnamed + 1] = path end
    end
  end
  for entry, hit in pairs(patterns) do
    if hit[2] == 0 then
      stale[#stale + 1] = entry .. " is kept but is not there any more: take it off the list"
    elseif hit[3] > 0 then
      stale[#stale + 1] = entry .. " is kept but the code names it by now: take it off the list"
    end
  end
  table.sort(unnamed)
  table.sort(stale)
  return unnamed, stale, keptFiles
end

local sources, assets = listFiles()
if #sources == 0 or #assets == 0 then
  print("FAIL no files found: run from the repository root")
  os.exit(2)
end
if arg and arg[1] == "--self-test" then
  -- Every name below is one a looser rule would let through: a word of the code, a file named only in
  -- a comment or only in another folder, a drawing in a set it is not drawn from.
  local planted = {
    "audio/en/app/planted.wav", "audio/en/gov/battery.wav", "audio/en/adj/rescue_on.wav", "audio/en/inflight/fn/30.wav",
    "audio/planted.wav", "app/pages/setup/planted.png", "app/pages/settings/activelook/icon.png",
    "app/icons/dark/planted_icon.png", "app/pages/setup/esc_motors/esc_tools/escmfg/yge/gfx/basic.png",
    "widgets/dashboard/gfx/planted.png", "widgets/dashboard/themes/grid/icons/planted.png",
    "widgets/dashboard/themes/grid/gfx/planted.png", "widgets/dashboard/themes/grid/gfx/logo.png",
    "widgets/dashboard/themes/grid/gfx/tiles.png", "widgets/dashboard/themes/grid/icons/sub/tiles.png",
    "widgets/dashboard/themes/drawn/gfx/planted.png", "widgets/dashboard/themes/drawn/icons/sub/fade_red_l40.png",
    "widgets/dashboard/themes/drawn/other/ring.png", "widgets/dashboard/themes/drawn/planted.png",
    "widgets/dashboard/themes/drawn/other/arc_3.png", "widgets/dashboard/themes/drawn/other/dot.png",
    "widgets/dashboard/theme_icons/dark/grid_planted.png", "widgets/dashboard/roll_icons/dark/planted.png",
    WIZARD .. "light/rescue-up.png", WIZARD .. "dark/planted.png", WIZARD .. "dark/line.png",
    WIZARD .. "dark/swashRoll.png", WIZARD .. "dark/rotorDir.png", WIZARD .. "dark/servoArm.png", WIZARD .. "dark/swash-.png",
    "SCRIPTS/RFSUITE/core/assets/icon.png", "SOUNDS/rf/beep.wav", "assets/planted.jpg",
  }
  local list = {}
  for i = 1, #planted do list[i] = CORE .. planted[i] end
  local all = { table.unpack(assets) }
  for i = 1, #list do all[#all + 1] = list[i] end
  -- A theme that names its drawings by a join, with their folder, straight in its own folder, by their path in
  -- the suite, behind a slash and in a folder with an open end: those are named, planted.png beside them and the
  -- same name in another folder are not.
  local drawings = { "gfx/fade_red_l40.png", "gfx/ring.png", "head.png", "arts/arc_3.png", "gfx/bar_3.png", "set/dot.png",
    "set/small/dot.png" }
  for i = 1, #drawings do
    drawings[i] = CORE .. "widgets/dashboard/themes/drawn/" .. drawings[i]
    all[#all + 1] = drawings[i]
  end
  local named = collect(sources, all, {
    [CORE .. "widgets/dashboard/themes/drawn/page.lua"] = [[
      local fade = DIR .. GFX .. "fade_" .. colour .. "_l" .. w .. ".png"
      local ring, head = DIR .. "gfx/ring.png", DIR .. "head.png"
      local arc = paths.core .. "/widgets/dashboard/themes/drawn/arts/arc_" .. n .. ".png"
      local bar, dot = DIR .. "/bar_" .. n .. ".png", DIR .. "set" .. size .. "/dot.png"]],
  })
  for i = 1, #drawings do
    if not named[drawings[i]] then fail("self-test: %s, a theme's own drawing, is not named", drawings[i]) end
  end
  local unnamed = judge(list, named, {})
  local found = {}
  for i = 1, #unnamed do found[unnamed[i]] = true end
  for i = 1, #list do
    if not found[list[i]] then fail("self-test: %s passed as named", list[i]) end
  end
  local known = CORE .. "audio/en/gov/active.wav"
  if not exists(known) or #judge({ known }, named, {}) ~= 0 then
    fail("self-test: %s, made by a join, is not there or not named", known)
  end
  local sample = pictureNames([[
    file = dir .. R.GFX .. "fade_" .. colour .. "_l" .. w .. ".png"  other = dir .. name .. ".png"
    file = dir .. "arc_" .. tostring(n) .. "_x.png"  icon = "icons/tiles.png"
    file = dir.."bar_"..tostring(n).."_y.png"
    file = dir .. "arcs/" .. "arc_" .. n .. "_z.png"  file = dir .. "arcs/" .. n .. ".png"
    file = paths.core .. "/widgets/dashboard/themes/@x/dot_" .. n .. ".png"
    file = paths.core .. "/widgets/dashboard/themes/" .. theme .. "/pin_" .. n .. ".png"
    face(BUTTONS.head, "head.png"), dir .. "gfx/ring.png", "/widgets/dashboard/gfx/logo.png"]])
  for file, want in pairs({ ["fade_blue_l40.png"] = true, ["head.png"] = true, ["gfx/head.png"] = true,
    ["gfx/ring.png"] = true, ["ring.png"] = false, ["other/ring.png"] = false, ["other_gfx/ring.png"] = false,
    ["arcs/arc_3_z.png"] = true, ["arc_3_z.png"] = false, ["arcs/3.png"] = false,
    ["widgets/dashboard/themes/@x/dot_3.png"] = true, ["gfx/dot_3.png"] = false,
    ["widgets/dashboard/themes/@x/pin_3.png"] = true, ["gfx/pin_3.png"] = false,
    ["arc_3_x.png"] = true, ["bar_3_y.png"] = true, ["_y.png"] = false,
    ["fade_blue.png"] = false, ["_x.png"] = false, ["tiles.png"] = false,
    ["planted.png"] = false, ["logo.png"] = false, ["ahead.png"] = false }) do
    local is = false
    for i = 1, #sample do is = is or string.match("/" .. file, sample[i]) ~= nil end
    if is ~= want then fail("self-test: a theme's picture %s is %snamed", file, is and "" or "not ") end
  end
  local _, gone = judge({ known }, named, { ["audio/*/gone.wav"] = "x" })
  local _, back = judge({ known }, named, { ["audio/*/gov/active.wav"] = "x" })
  if #gone ~= 1 or #back ~= 1 then fail("self-test: a kept entry that holds no longer went unnoticed") end
  if failures > 0 then os.exit(1) end
  print(string.format("assets named: self-test, %d planted files and 2 stale entries found", #list))
  os.exit(0)
end

local unnamed, stale, keptFiles = judge(assets, collect(sources, assets), KEPT)
for i = 1, #unnamed do
  fail("%s is packaged and no code names it: use it, delete it, or keep it on the list with a reason", unnamed[i])
end
for i = 1, #stale do fail("%s", stale[i]) end
if failures > 0 then os.exit(1) end
print(string.format("assets named: %d sounds and pictures, %d of them kept without a name", #assets, keptFiles))
