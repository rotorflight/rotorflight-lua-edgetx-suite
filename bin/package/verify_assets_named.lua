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

-- The code with every string in double quotes, whatever quotes it has. What no file name of ours holds stands
-- as `*` in it, and so does a number string.format puts in.
local function doubleQuoted(text)
  local function quoted(_, inner)
    inner = string.gsub(inner, "%%(%.%a+)$", "*%1")
    inner = string.gsub(inner, "%%[%d%.]*%a", "*")
    return "\1" .. string.gsub(inner, "[^%w_%./@%-]+", "*") .. "\1"
  end
  text = string.gsub(text, "\\.", "*")
  text = string.gsub(text, "%[(=*)%[([^\n]-)%]%1%]", quoted)
  text = string.gsub(text, "([\"'])([^\n]-)%1", quoted)
  -- A quote left over stands in a text of several lines.
  return (string.gsub(string.gsub(text, '"', "*"), "\1", '"'))
end

local function isPicture(literal)
  local extension = string.lower(string.match(literal, "%.(%w+)$") or "")
  return EXTENSIONS[extension] and extension ~= "wav"
end

local KEYWORDS = {}
for word in string.gmatch([[and break do else elseif end for function goto if in local not or repeat return then
  until while]], "%a+") do KEYWORDS[word] = true end

-- Whether the code between two strings joins them: `.. colour ..`, but not the end of one statement and the
-- start of the next.
local function isJoin(gap)
  if not string.match(gap, "^%s*%.%.") or not string.match(gap, "%.%.%s*$") then return false end
  if string.find(gap, "[,;={}()%[%]]") then return false end
  for word in string.gmatch(gap, "[%a_]+") do
    if KEYWORDS[word] then return false end
  end
  return true
end

-- Each call, index and parenthesis that names no picture as one word: tostring(w), SET[1]. A parenthesis or a
-- string.format with text in it is one string, "?1?", and its texts stand in the list: (dark and "a_" or "b_").
local function flattened(text)
  local texts = {}
  local function group(before, bracket)
    local found = {}
    for literal in string.gmatch(bracket, '"([^"]*)"') do
      if isPicture(literal) then return nil end
      -- The texts of a bracket inside this one are texts of this one.
      for _, spelled in ipairs(texts[tonumber(string.match(literal, "^%?(%d+)%?$") or 0)] or { literal }) do
        if string.find(spelled, "%w") then found[#found + 1] = spelled end
      end
    end
    -- What is called or indexed goes with it.
    local kept, called = string.match(before, "^(.*%.%.)(.*)$")
    kept, called = kept or "", called or before
    if KEYWORDS[called] then kept, called = kept .. called .. " ", "" end
    local spelled = string.sub(bracket, 1, 1) == "(" and (called == "" or called == "string.format")
    if #found == 0 or not spelled then return kept .. "x" end
    texts[#texts + 1] = found
    return kept .. '"?' .. #texts .. '?"'
  end
  repeat
    local last = text
    for _, bracket in ipairs({ "(%([^%[%]()]*%))", "(%[[^%[%]()]*%])" }) do
      text = string.gsub(text, "%f[%w_%.:]([%w_%.:]+)" .. bracket, group)
      text = string.gsub(text, "([%w_%.:]?)" .. bracket, function(called, alone)
        if called == "" then return group("", alone) end
      end)
    end
    text = string.gsub(text, '("%?%d+%?")x%f[^%w_]', "%1")
  until text == last
  return text, texts
end

-- The names a theme's code gives its own pictures: a whole name, or literal parts with something joined between
-- them. `dir .. "fade_" .. colour .. "_l" .. w .. ".png"` is fade_*_l*.png. What stands between the parts is not
-- known here: anything fits there, a folder and nothing at all included. So the check would rather miss a picture
-- nobody uses than report one that is drawn. A name without any part of its own is none, since it would be every
-- picture. Each name is the list of its parts, for the end of a path; `joined` where something stands in front.
local function pictureNames(text)
  local names, texts, joined = {}, nil, false
  local function add(name, extension)
    local own = string.gsub(name, "%?%d+%?", "*")
    if string.find(string.sub(own, 1, #own - #extension), "%w") then
      local parts = { joined = joined }
      for part in string.gmatch(string.gsub(own, "%*+", "*") .. "*", "([^*]*)%*") do parts[#parts + 1] = part end
      names[#names + 1] = parts
    else
      -- The only spelled part of the name is in a bracket: one name for each text of each bracket.
      for first, index, last in string.gmatch(name, "()%?(%d+)%?()") do
        for _, literal in ipairs(texts[tonumber(index)]) do
          add(string.sub(name, 1, first - 1) .. "*" .. literal .. "*" .. string.sub(name, last), extension)
        end
      end
    end
  end
  text, texts = flattened(doubleQuoted(text))
  local name, at = nil, 1
  while true do
    local start, stop, literal = string.find(text, '"([^"]*)"', at)
    if start == nil then break end
    local gap = string.sub(text, at, start - 1)
    if name and isJoin(gap) then
      if not string.match(gap, "^%s*%.%.%s*$") then name = name .. "*" end
    else
      -- The name goes on in a bracket that holds the rest of it: "ring" .. (on and "_on.png" or ".png").
      local head = string.gsub(string.match(gap, "^([^({%[]*)[({%[]") or "", "%f[%w_][%w_][%w_%.:]*$", "")
      local goesOn = name and string.find(name, "%w") and isJoin(head)
      if goesOn then add(name .. "*", "") end
      -- What stands in front of a bracket stands in front of each text in it.
      local inBracket = string.find(string.gsub(gap, "[=~<>]=", ""), "[)%]}=;]") == nil
      joined = string.match(gap, "%.%.%s*$") ~= nil
        or not goesOn and (string.match(head, "%.%.%s*$") ~= nil or joined and inBracket)
      name = "/"
    end
    name = string.gsub(name .. literal, "^//", "/")
    if isPicture(literal) then
      add(name, string.match(literal, "%.%w+$"))
      name = nil
    end
    at = stop + 1
  end
  return names
end

-- Part after part from the left, the last one at the end.
local function fits(path, parts)
  local at = 1
  for i = 1, #parts - 1 do
    local _, stop = string.find(path, parts[i], at, true)
    if stop == nil then return false end
    at = stop + 1
  end
  local last = parts[#parts]
  return #path - #last + 1 >= at and string.sub(path, #path - #last + 1) == last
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
      text = doubleQuoted(text)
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
    local names = {}
    for path, text in pairs(code) do
      local theme = string.match(path, "^" .. CORE .. "widgets/dashboard/themes/([^/]+)/.+%.lua$")
      if theme then
        names[theme] = names[theme] or {}
        for _, parts in ipairs(pictureNames(text)) do table.insert(names[theme], parts) end
      end
    end
    local pictures = {}
    for path in pairs(present) do
      local theme, file = string.match(path, "^" .. CORE .. "widgets/dashboard/themes/([^/]+)/(.+)$")
      if names[theme] and not string.match(file, "^icons/") then
        local list = pictures[theme] or { path = {}, file = {} }
        pictures[theme] = list
        list.path[#list.path + 1] = string.sub(path, #CORE)
        list.file[#list.file + 1] = string.match(path, "[^/]*$")
      end
    end
    for theme, list in pairs(pictures) do
      for _, parts in ipairs(names[theme]) do
        local found = false
        local function look(at)
          for i = 1, #at do
            if fits(at[i], parts) then
              found = true
              name(string.sub(list.path[i], 2))
            end
          end
        end
        -- Against the path from the suite's folder on, since the code may spell all of it.
        look(list.path)
        -- A name that fits no picture there does not begin at a folder: colour .. "_ring.png", w .. "x" .. h .. ".png".
        if not found and parts.joined then
          parts[1] = string.gsub(parts[1], "^/", "")
          look(list.file)
          if not found then look(list.path) end
        end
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
    "widgets/dashboard/themes/drawn/other/index.png", "widgets/dashboard/themes/drawn/other/either.png",
    "widgets/dashboard/themes/drawn/other/single.png", "widgets/dashboard/themes/drawn/other/photo.jpg",
    "widgets/dashboard/themes/drawn/other/lamp_on.png", "widgets/dashboard/themes/drawn/other/text.png",
    "widgets/dashboard/themes/drawn/standby/lone.png",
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
  local drawings = { "gfx/fade_red_l40.png", "gfx/ring.png", "head.png", "arts/arc_3.png", "gfx/bar_3.png",
    "set/dot.png", "set/small/dot.png", "gfx/a_index.png", "gfx/a/index.png", "gfx/index.png", "gfx/b_either.png",
    "gfx/single.png", "gfx/face.png", "gfx/photo.jpg", "gfx/red_tint.png", "gfx/num_07.png", "gfx/step_3.png",
    "gfx/last.png", "all/any.png", "gfx/lamp_on.png", "gfx/lamp.png", "gfx/no_07.png",
    "gfx/40by20.png", "gfx/lit_red_on.png", "gfx/red_up.png", "gfx/red_down.png", "gfx/7_big.png",
    "gfx/logo_dark.png", "gfx/dark_dial.png", "800px/dark/pin.png", "gfx/half_50%.png", "gfx/text.png",
    "gfx/red_low.png", "gfx/red_mid.png", "gfx/red_high.png", "gfx/red_b.png", "gfx/night.png", "gfx/small/day.png",
    "480x320/dark/bg.png", "gfx/bat_full.png" }
  for i = 1, #drawings do
    drawings[i] = CORE .. "widgets/dashboard/themes/drawn/" .. drawings[i]
    all[#all + 1] = drawings[i]
  end
  local named = collect(sources, all, {
    [CORE .. "widgets/dashboard/themes/drawn/page.lua"] = [[
      local fade = DIR .. GFX .. "fade_" .. colour .. "_l" .. w .. ".png"
      local ring, head = DIR .. "gfx/ring.png", DIR .. "head.png"
      local arc = paths.core .. "/widgets/dashboard/themes/drawn/arts/arc_" .. n .. ".png"
      local bar, dot = DIR .. "/bar_" .. n .. ".png", DIR .. "set" .. size .. "/dot.png"
      local index = DIR .. "gfx/" .. SET[mode][1] .. "index.png"
      local either = DIR .. "gfx/" .. (dark and "a_" or pick("b_", 1)) .. "either.png"
      local single, photo = DIR .. 'gfx/single.png', DIR .. "gfx/photo.jpg"
      face(BUTTONS.head, 'face.png')
      local tint, num = DIR .. GFX .. colour .. "_tint.png", DIR .. string.format("gfx/num_%02d.png", n)
      local step, all = DIR .. "gfx/step_" .. n + 1 .. ".png", DIR .. "all/" .. name .. ".png"
      local lamp = DIR .. "gfx/lamp" .. (on and "_on.png" or ".png")
      local no = DIR .. GFX .. ("no_%02d")]] .. ":format" .. [[(n) .. ".png"
      local logo = DIR .. GFX .. (dark and "logo_dark" or "logo_light") .. ".png"
      local dial = DIR .. GFX .. ({ "dark_", "light_" })[mode] .. "dial.png"
      local size = DIR .. GFX .. w .. "by" .. h .. ".png"
      local lit = DIR .. "gfx/lit_" .. colour .. (on and "_on.png" or ".png")
      local way = DIR .. GFX .. colour .. (up and "_up.png" or "_down.png")
      local big = DIR .. GFX .. "/" .. n .. (large and "_big.png" or ".png")
      local pin, half = DIR .. LCD_W .. "px/" .. SET[mode] .. "/pin.png", DIR .. 'gfx/half_50%.png'
      print("=================================== no gfx/ring.png")
      local level = DIR .. GFX .. colour .. (n == 1 and "_low.png" or n == 2 and "_mid.png" or "_high.png")
      local pair = DIR .. GFX .. colour .. ({ "_a.png", "_b.png" })[i]
      local time = DIR .. GFX .. (small and "small/" or "") .. (dark and "night" or "day") .. ".png"
      local back = DIR .. LCD_W .. "x" .. LCD_H .. SUB[i] .. "bg.png"
      local bat = DIR .. "gfx/bat_" .. pick(getValue(id), "low") .. ".png"
      local sign = DIR .. GFX .. (dark and "-" or "/") .. ".png"
      local text = "a" .. n
      if n then return DIR .. "last.png" end
      log("]] .. string.rep("\195\188", 40) .. [[ " .. DIR .. "gfx/text.png")
      deep = DIR]] .. string.rep([=[ .. ((dark and "deep_a" or "deep_b"))]=], 12) .. [[ .. ".png"]],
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
    ["arcs/arc_3_z.png"] = true, ["arc_3_z.png"] = false, ["arcs/3.png"] = true, ["other/3.png"] = false,
    ["widgets/dashboard/themes/@x/dot_3.png"] = true, ["gfx/dot_3.png"] = false,
    ["widgets/dashboard/themes/@x/pin_3.png"] = true, ["gfx/pin_3.png"] = false,
    ["arc_3_x.png"] = true, ["bar_3_y.png"] = true, ["_y.png"] = false,
    ["fade_blue.png"] = false, ["_x.png"] = false, ["tiles.png"] = false,
    ["planted.png"] = false, ["logo.png"] = false, ["ahead.png"] = false }) do
    local is = false
    for i = 1, #sample do is = is or fits("/" .. file, sample[i]) end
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
  fail("%s is packaged and no code names it: use it, teach this check how the code names it, "
    .. "delete it, or keep it on the list with a reason", unnamed[i])
end
for i = 1, #stale do fail("%s", stale[i]) end
if failures > 0 then os.exit(1) end
print(string.format("assets named: %d sounds and pictures, %d of them kept without a name", #assets, keptFiles))
