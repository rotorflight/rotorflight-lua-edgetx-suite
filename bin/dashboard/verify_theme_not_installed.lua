-- A stored dashboard theme that is not installed, on Settings > Dashboard > Theme. Desktop Lua 5.3,
-- from the repository root:
--
--   lua5.3 bin/dashboard/verify_theme_not_installed.lua
--   lua5.3 bin/dashboard/verify_theme_not_installed.lua --self-test
--
-- The real page, the real dashboard library, the real settings common module and the real
-- controls build the page; only the theme scan (a fixed list whose first entry is not Default),
-- the log and the model store's card write are stubbed. The choices are driven as EdgeTX drives
-- them, through their get and set.
--
-- What is checked, for each of the six theme selects (Theme and its two phase overrides, the
-- connected model's Theme and its two) and for a missing system and a missing user theme: the
-- select names the stored theme as not installed instead of showing another one; a Save made for
-- another reason writes the stored value back unchanged, to the radio's file or the model's;
-- picking a theme writes it, and picking the not-installed entry again restores the stored value.
-- Also: nothing stored shows Default, not the first theme listed; a missing phase override is
-- kept while Per-Phase Themes is off; a missing radio theme with no flight controller connected
-- saves without an error; the page logs the kept theme once at warn.
--
-- --self-test runs the same checks on the page with one part of the change removed at a time --
-- the not-installed answer, the clearing of a model's entries when another model is read, the
-- unsaved mark of a pick, the Default for nothing stored -- and expects each to fail.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local selfTest = false
for i = 1, #arg do
  if arg[i] == "--self-test" then selfTest = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_theme_not_installed.lua [--self-test]\n")
    os.exit(2)
  end
end

local SRC = ROOT .. "/src/rfsuite/"
local CORE = "/SCRIPTS/RFSUITE/core/"
local PAGE = "app/pages/settings/dashboard/theme/page.lua"
local LOAD = "app/pages/settings/dashboard/theme_load.lua"

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

-- A source change applied to the page as it is loaded, for the self-test.
local mutation = nil

-- What the theme scan answers; a case may replace it.
local themesNow = nil

local function loadRel(rel)
  local text = readFile(SRC .. rel)
  if text == nil then return nil end
  if mutation and rel == (mutation.file or PAGE) then
    text = string.gsub(text, "\r\n", "\n")
    local first, last = string.find(text, mutation[1], 1, true)
    if first == nil or string.find(text, mutation[1], last + 1, true) ~= nil then
      error("mutation anchor not found exactly once in " .. rel)
    end
    text = string.sub(text, 1, first - 1) .. mutation[2] .. string.sub(text, last + 1)
  end
  return assert(load(text, "@" .. rel))
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, child in pairs(value) do result[key] = copy(child) end
  return result
end

-- The scan as a card can list it: dir() order, and the first folder is not Default.
local THEMES = {
  { id = 1, path = "system/@aerc", name = "AeRC" },
  { id = 2, path = "system/urban", name = "Urban" },
  { id = 3, path = "system/default", name = "Default" },
  { id = 4, path = "user/mine", name = "Mine" },
}

local MCU = "0123456789ABCDEF01234567"

local assertions, failures = 0, 0
local function check(condition, name)
  assertions = assertions + 1
  if not condition then
    failures = failures + 1
    if not selfTest then print("FAIL " .. name) end
  end
end

-- One visit to the page: a fresh module, a fresh library and a fresh session.
local function newWorld(radio, modelDashboard, connected)
  local world = { saves = {}, reports = {}, logs = {}, rebuilds = 0, radioSaves = 0, radioSaved = nil,
    failModel = false }
  local Log = {
    wanted = function() return false end,
    emit = function(tag, msg, level) world.logs[#world.logs + 1] = { tag = tag, msg = msg, level = level } end,
  }
  local MP = {
    saveByMcuId = function(id, prefs)
      if world.failModel then return false, "io" end
      world.saves[#world.saves + 1] = { id = id, prefs = copy(prefs) }
      return true
    end,
  }
  local lib = nil
  _G.LCD_W, _G.LCD_H = 800, 480
  _G.SMLSIZE = 0
  _G.lvgl = { UI_ELEMENT_HEIGHT = 32 }
  _G.loadScript = function(path)
    local rel = string.sub(path, 1, #CORE) == CORE and string.sub(path, #CORE + 1) or nil
    if rel == nil then return nil end
    if rel == "lib/log.lua" then return function() return Log end end
    if rel == "lib/model_preferences.lua" then return function() return MP end end
    if rel == "app/pages/settings/dashboard/lib.lua" then
      return function()
        if not lib then
          lib = loadRel(rel)()
          -- The whole list in one call is what the page must not ask for; the scan takes three steps.
          lib.listThemes = function() world.whole = (world.whole or 0) + 1 return themesNow or THEMES end
          lib.newThemeScan = function()
            world.scans = (world.scans or 0) + 1
            local scan, left = { themes = nil }, 3
            world.lastScan = scan
            scan.step = function()
              if scan.themes then return true end
              world.steps = (world.steps or 0) + 1
              left = left - 1
              if left > 0 then return false end
              scan.themes = themesNow or THEMES
              return true
            end
            return scan
          end
          lib.invalidateThemeCache = function() end
        end
        return lib
      end
    end
    return loadRel(rel)
  end
  local session = {}
  if connected then
    session.mcu_id = MCU
    session.modelPreferences = { dashboard = modelDashboard, craft = { name = "Test" } }
  end
  _G.rfsuite = {
    palette = { text = 1, border = 2, accent = 3 },
    session = session,
    paths = dofile(SRC .. "lib/paths.lua"),
  }
  world.prefs = { dashboard = radio }
  world.session = session
  world.page = loadRel(PAGE)()
  return world
end

local function choicesIn(children)
  local n = 0
  for _, child in ipairs(children) do if child.type == "choice" then n = n + 1 end end
  return n
end

local function showsText(children, text)
  for _, child in ipairs(children) do
    if child.text == text then return true end
    if type(child.children) == "table" and showsText(child.children, text) then return true end
  end
  return false
end

local function buildOnce(world, width, armed)
  local children = {}
  world.page.build({
    children = children, x = 0, y = 0, w = width or 800, i18n = nil, preferences = world.prefs, armed = armed == true,
    requestRebuild = function() world.rebuilds = world.rebuilds + 1 end,
  })
  return children
end

-- The page as the pilot gets it: built, and built again as its wakeups ask for it, until the
-- installed themes are read.
local function build(world, width)
  local children = buildOnce(world, width)
  for _ = 1, 20 do
    if choicesIn(children) > 0 then break end
    local asked = world.rebuilds
    world.page.wakeup()
    if world.rebuilds > asked then children = buildOnce(world, width) end
  end
  -- The selects in the order the page draws them; a title occurs once per section.
  local seen, choices = {}, {}
  for _, child in ipairs(children) do
    if child.type == "choice" then
      seen[child.title] = (seen[child.title] or 0) + 1
      choices[child.title .. "#" .. seen[child.title]] = child
    end
  end
  return choices
end

local CHOICE = {
  theme_preflight = "Theme#1",
  theme_inflight = "Inflight Override#1",
  theme_postflight = "Postflight Override#1",
  model_theme_preflight = "Theme#2",
  model_theme_inflight = "Inflight Override#2",
  model_theme_postflight = "Postflight Override#2",
}

local function shown(choice)
  if not choice then return nil end
  return choice.values[choice.get()]
end

local function indexOf(choice, label)
  for i, v in ipairs(choice.values) do
    if v == label then return i end
  end
  return nil
end

-- One Save, and the report THIS save made: a save that reports nothing answers nil, never an
-- earlier save's report.
local function save(world)
  local before = #world.reports
  world.page.onSave({
    preferences = world.prefs, i18n = nil,
    savePreferences = function()
      world.radioSaves = world.radioSaves + 1
      world.radioSaved = copy(world.prefs)
      return true
    end,
    reportSave = function(r) world.reports[#world.reports + 1] = r end,
  })
  check(#world.reports == before + 1, "a save reports exactly once (" .. (#world.reports - before) .. " report(s))")
  if #world.reports ~= before + 1 then return nil, nil end
  local last = world.reports[#world.reports]
  return last and last.ok == true, last
end

local function stored(world, key)
  if string.sub(key, 1, 6) == "model_" then
    local s = world.saves[#world.saves]
    return s and s.prefs.dashboard[key]
  end
  return world.radioSaved and world.radioSaved.dashboard[key]
end

local function unsaved(world)
  return world.page.hasUnsavedChanges() == true
end

local function freshValues()
  local radio = {
    theme_preflight = "system/urban", theme_inflight = "nil", theme_postflight = "nil",
    theme_per_phase = true, model_overrides = true,
  }
  local model = {
    overrides = true, model_theme_preflight = "system/urban",
    model_theme_inflight = "nil", model_theme_postflight = "nil",
  }
  return radio, model
end

local MISSING = {
  { path = "system/gone", name = "gone" },
  { path = "user/old", name = "old" },
}

local function run()
  -- The themes are read a step per pass: the first build draws the loading bar and no select, every
  -- wakeup takes one step, the build after the last one draws the page once, and a Save in between
  -- writes nothing. A second visit has the list; Reload reads it again.
  do
    local radio, model = freshValues()
    radio.theme_preflight = "user/old"
    local world = newWorld(radio, model, true)
    world.steps, world.whole = 0, 0
    local first = buildOnce(world)
    check(showsText(first, "Reading the installed themes") and choicesIn(first) == 0,
      "loading: the first build draws the notice and no select (" .. choicesIn(first) .. ")")
    check((world.steps or 0) == 0 and (world.whole or 0) == 0, "loading: the first build reads no theme itself")
    -- The host asks for the header before it builds the page, so the answer may not wait for the list.
    check(world.page.getHeaderActions().save == true, "loading: Save stands in the header from the first build on")
    local reports = #world.reports
    world.page.onSave({ preferences = world.prefs, i18n = nil,
      savePreferences = function() world.radioSaves = world.radioSaves + 1 return true end,
      reportSave = function(r) world.reports[#world.reports + 1] = r end })
    check(world.radioSaves == 0 and #world.saves == 0 and #world.reports == reports, "loading: a Save writes nothing and reports nothing")
    for pass = 1, 3 do
      local asked = world.rebuilds
      world.page.wakeup()
      check(world.steps == pass, "loading: one step per pass (" .. world.steps .. " after " .. pass .. ")")
      check((world.rebuilds > asked) == (pass == 3), "loading: the build is asked for after the last step, pass " .. pass)
    end
    -- A view over the page keeps that build from it: it is not asked for on every pass.
    local asked = world.rebuilds
    world.page.wakeup()
    world.page.wakeup()
    check(world.rebuilds == asked, "loading: the build is asked for once, not on every pass")
    local drawn = buildOnce(world)
    check(choicesIn(drawn) == 6, "loading: the page is drawn with its six selects (" .. choicesIn(drawn) .. ")")
    check((world.whole or 0) == 0, "loading: the whole scan never in one call")
    world.page.onClose()
    check(choicesIn(buildOnce(world)) == 6 and world.scans == 1, "second visit: the list is kept, no loading bar")
    world.page.onReload({ preferences = world.prefs })
    check(choicesIn(buildOnce(world)) == 0 and world.scans == 2, "Reload: the themes are read again under the bar")
    check(choicesIn(buildOnce(world)) == 0 and world.scans == 2, "Reload: a build in between does not start over")
    check(shown(build(world)["Theme#1"]) == "old (not installed)", "Reload: the missing theme is still named")
    -- Left while the themes are read: the next visit starts the scan again.
    world.page.onReload({ preferences = world.prefs })
    buildOnce(world)
    world.page.wakeup()
    world.page.onClose()
    local steps, rebuilds = world.steps, world.rebuilds
    world.page.wakeup()
    check(world.steps == steps and world.rebuilds == rebuilds, "left while loading: nothing runs on after the page is closed")
    check(shown(build(world)["Theme#1"]) == "old (not installed)" and world.scans == 4, "left while loading: read again on the next visit")
  end

  -- The last step's pass stopped before it asked for the build: the next pass asks.
  do
    local radio, model = freshValues()
    local world = newWorld(radio, model, true)
    buildOnce(world)
    world.page.wakeup()
    world.page.wakeup()
    local real = world.lastScan.step
    world.lastScan.step = function() real() world.lastScan.step = real error("CPU limit", 0) end
    check(not pcall(world.page.wakeup), "loading, stopped: the stop is raised on")
    local asked = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > asked, "loading, stopped: the next pass asks for the build")
    check(choicesIn(buildOnce(world)) == 6, "loading, stopped: the page is drawn")
  end

  -- Armed, the host calls no page's wakeup: the page is drawn by its build alone, also where the
  -- craft is armed while the themes are read.
  do
    local radio, model = freshValues()
    local world = newWorld(radio, model, true)
    check(choicesIn(buildOnce(world, nil, true)) == 6, "armed: the page is drawn without a wakeup")
    world = newWorld(radio, model, true)
    buildOnce(world)
    world.page.wakeup()
    check(choicesIn(buildOnce(world, nil, true)) == 6 and world.scans == 1, "armed while loading: the same scan is finished by the build")
  end

  -- A flight controller that identifies itself while the themes are read: its model half is on the page.
  do
    local radio, model = freshValues()
    model.model_theme_preflight = "user/mine"
    local world = newWorld(radio, nil, false)
    buildOnce(world)
    world.page.wakeup()
    world.session.mcu_id = MCU
    world.session.modelPreferences = { dashboard = model, craft = { name = "Test" } }
    local choices = build(world)
    check(shown(choices["Theme#2"]) == "Mine", "identified while loading: the model's own theme is shown (" .. tostring(shown(choices["Theme#2"])) .. ")")
    save(world)
    check(stored(world, "model_theme_preflight") == "user/mine", "identified while loading: a save keeps it")
  end

  for key, title in pairs(CHOICE) do
    for _, missing in ipairs(MISSING) do
      local tag = key .. " " .. missing.path .. ": "
      local radio, model = freshValues()
      if string.sub(key, 1, 6) == "model_" then model[key] = missing.path else radio[key] = missing.path end

      -- Shown as not installed, not as another theme.
      local world = newWorld(radio, model, true)
      local choices = build(world)
      local choice = choices[title]
      check(choice ~= nil, tag .. "select drawn")
      check(shown(choice) == missing.name .. " (not installed)", tag .. "shown as not installed (got " .. tostring(shown(choice)) .. ")")

      check(not unsaved(world), tag .. "nothing unsaved after the build")

      -- An unrelated edit, then Save: the stored value comes back unchanged.
      local other = key == "theme_postflight" and "theme_inflight" or "theme_postflight"
      local otherChoice = choices[CHOICE[other]]
      otherChoice.set(indexOf(otherChoice, "Default"))
      check(unsaved(world), tag .. "the unrelated edit counts as unsaved")
      local ok = save(world)
      check(ok, tag .. "save reported ok")
      check(not unsaved(world), tag .. "nothing unsaved after the save")
      check(world.radioSaves == 1, tag .. "the radio's file was written once")
      check(stored(world, other) == "system/default", tag .. "the unrelated edit was written")
      check(stored(world, key) == missing.path, tag .. "stored value kept by an unrelated save (got " .. tostring(stored(world, key)) .. ")")
      local warned = 0
      for _, line in ipairs(world.logs) do
        if line.level == "warn" and string.find(line.msg, key .. "=" .. missing.path, 1, true) then warned = warned + 1 end
      end
      check(warned == 1, tag .. "kept theme logged once at warn (got " .. warned .. ")")

      -- Picking a theme writes it; picking the not-installed entry again restores the stored value.
      choices = build(world)
      local again = 0
      for _, line in ipairs(world.logs) do
        if line.level == "warn" and string.find(line.msg, key .. "=" .. missing.path, 1, true) then again = again + 1 end
      end
      check(again == 1, tag .. "not logged again by a later build (got " .. again .. ")")
      choice = choices[title]
      choice.set(indexOf(choice, "Mine"))
      check(unsaved(world), tag .. "a picked theme counts as unsaved")
      save(world)
      check(stored(world, key) == "user/mine", tag .. "a picked theme is written")
      choices = build(world)
      choice = choices[title]
      local back = indexOf(choice, missing.name .. " (not installed)")
      check(back ~= nil, tag .. "the not-installed entry stays offered after another pick")
      if back then choice.set(back) end
      check(unsaved(world), tag .. "picking the entry back counts as unsaved")
      save(world)
      check(stored(world, key) == missing.path, tag .. "the not-installed entry restores the stored value")
    end
  end

  -- Two different missing themes at once, one in the radio's and one in the model's phase select:
  -- each select names its own, and picking each back stores each one's own path in its own file.
  do
    local radio, model = freshValues()
    radio.theme_inflight = "user/alpha"
    model.model_theme_inflight = "user/beta"
    local world = newWorld(radio, model, true)
    local choices = build(world)
    local r, m = choices[CHOICE.theme_inflight], choices[CHOICE.model_theme_inflight]
    check(shown(r) == "alpha (not installed)" and shown(m) == "beta (not installed)",
      "two missing: each named (" .. tostring(shown(r)) .. ", " .. tostring(shown(m)) .. ")")
    check(indexOf(r, "beta (not installed)") == nil and indexOf(m, "alpha (not installed)") == nil,
      "two missing: neither list offers the other's entry")
    -- Two different installed themes saved first, so a select that ignored its edit would show.
    r.set(indexOf(r, "Urban")); m.set(indexOf(m, "Mine"))
    save(world)
    check(stored(world, "theme_inflight") == "system/urban" and stored(world, "model_theme_inflight") == "user/mine",
      "two missing: both replacements saved (" .. tostring(stored(world, "theme_inflight")) .. ", "
      .. tostring(stored(world, "model_theme_inflight")) .. ")")
    -- One back at a time: the other file keeps its replacement.
    choices = build(world)
    r = choices[CHOICE.theme_inflight]
    r.set(indexOf(r, "alpha (not installed)") or 1)
    save(world)
    check(stored(world, "theme_inflight") == "user/alpha" and stored(world, "model_theme_inflight") == "user/mine",
      "two missing: the radio's picked back, the model's kept (" .. tostring(stored(world, "theme_inflight")) .. ", "
      .. tostring(stored(world, "model_theme_inflight")) .. ")")
    choices = build(world)
    m = choices[CHOICE.model_theme_inflight]
    m.set(indexOf(m, "beta (not installed)") or 1)
    save(world)
    check(stored(world, "theme_inflight") == "user/alpha" and stored(world, "model_theme_inflight") == "user/beta",
      "two missing: the model's picked back, the radio's kept (" .. tostring(stored(world, "theme_inflight")) .. ", "
      .. tostring(stored(world, "model_theme_inflight")) .. ")")
  end

  -- The label keeps "(not installed)": the theme selects are wider than a select's default, and a
  -- folder name too long for the select is cut with "..." before the remark, never inside a UTF-8
  -- character. Text measured with the standard font's glyph widths (bin/dashboard/
  -- edgetx_font_widths.lua): the lrg set at 800x480, the std set at 480x320.
  do
    local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
    -- Byte by byte, as the font draws it: half a UTF-8 character draws nothing, so a cut that
    -- ends inside one always looks as if it fits and only the character check can see it.
    local function widthIn(font, text)
      text = tostring(text)
      local w, i = 0, 1
      while i <= #text do
        local b = string.byte(text, i)
        local c = string.byte(text, i + 1)
        if b < 0x80 then
          w, i = w + (font[b] or 10), i + 1
        elseif b >= 0xC2 and b < 0xE0 and c and c >= 0x80 and c < 0xC0 then
          w, i = w + (font[(b - 0xC0) * 64 + (c - 0x80)] or 10), i + 2
        else
          i = i + 1
        end
      end
      return w
    end
    local SUFFIX = "... (not installed)"
    for _, screen in ipairs({ { w = 780, font = Widths.lrg.STD }, { w = 470, font = Widths.std.STD } }) do
      _G.lcd = _G.lcd or {}
      local realSize = lcd.sizeText
      lcd.sizeText = function(text) return widthIn(screen.font, text), screen.font.line end
      for _, folder in ipairs({ "mytheme", "competition-night-contrast-v2", "aaaaa\195\188berlang-very-long-theme-name", string.rep("\195\188", 40) }) do
        local radio = { theme_preflight = "user/" .. folder, theme_per_phase = false, model_overrides = false }
        local world = newWorld(radio, nil, false)
        local choices = build(world, screen.w)
        local select = choices["Theme#1"]
        local label = shown(select)
        local room = (select and select.w or 0) - 36
        local tag = "label at " .. screen.w .. " wide, " .. folder .. ": "
        check(select ~= nil and select.w > 172, tag .. "the select is wider than the default (" .. tostring(select and select.w) .. ")")
        check(type(label) == "string" and utf8.len(label) ~= nil, tag .. "whole UTF-8 characters (" .. tostring(label) .. ")")
        check(type(label) == "string" and string.sub(label, -15) == "(not installed)", tag .. "ends with (not installed) (" .. tostring(label) .. ")")
        check(type(label) == "string" and widthIn(screen.font, label) <= room, tag .. "fits the select's text room (" .. tostring(label) .. ")")
        if folder == "mytheme" then
          check(label == "mytheme (not installed)", tag .. "a short name whole")
        elseif type(label) == "string" then
          -- The longest prefix of whole characters that fits, then "...", then the remark.
          local prefix = string.sub(label, 1, #label - #SUFFIX)
          check(string.sub(label, -#SUFFIX) == SUFFIX, tag .. "cut with ... before the remark (" .. label .. ")")
          check(#prefix > 0 and string.sub(folder, 1, #prefix) == prefix, tag .. "keeps the start of the name (" .. label .. ")")
          local nextChar = string.match(string.sub(folder, #prefix + 1), "^[\0-\127\194-\244][\128-\191]*")
          check(nextChar ~= nil and widthIn(screen.font, prefix .. nextChar .. SUFFIX) > room,
            tag .. "the next character would not fit (" .. label .. ")")
        end
      end
      lcd.sizeText = realSize
    end
  end

  -- A stop at the instruction limit while a label is measured is raised on, not measured around.
  do
    _G.lcd = _G.lcd or {}
    local realSize = lcd.sizeText
    lcd.sizeText = function(text)
      if string.find(tostring(text), "(not installed)", 1, true) then error("CPU limit", 0) end
      return #tostring(text) * 8, 20
    end
    local radio = { theme_preflight = "user/missing-theme", theme_per_phase = false, model_overrides = false }
    local world = newWorld(radio, nil, false)
    local ok, err = pcall(build, world, 780)
    lcd.sizeText = realSize
    check(not ok and string.find(tostring(err), "CPU limit", 1, true) ~= nil,
      "a stop while a label is measured is raised on (" .. tostring(ok) .. ", " .. tostring(err) .. ")")
  end

  -- Nothing stored for the radio's theme: Default, as the dashboard draws it, not the first folder.
  do
    local radio = { theme_per_phase = true, model_overrides = false }
    local world = newWorld(radio, nil, false)
    local choices = build(world)
    check(shown(choices["Theme#1"]) == "Default", "unset theme shown as Default (got " .. tostring(shown(choices["Theme#1"])) .. ")")
    -- An unrelated edit saved first, the Theme select untouched: what is written is what is shown.
    choices["Inflight Override#1"].set(indexOf(choices["Inflight Override#1"], "Urban"))
    local writes = world.radioSaves
    local ok = save(world)
    check(ok == true and world.radioSaves == writes + 1 and world.radioSaved.dashboard.theme_preflight == "system/default"
      and world.radioSaved.dashboard.theme_inflight == "system/urban",
      "unset theme: an unrelated save stores system/default beside the edit (" .. tostring(world.radioSaved and world.radioSaved.dashboard.theme_preflight) .. ")")
    choices = build(world)
    choices["Theme#1"].set(indexOf(choices["Theme#1"], "Urban"))
    writes = world.radioSaves
    ok = save(world)
    check(ok == true and world.radioSaves == writes + 1 and world.radioSaved.dashboard.theme_preflight == "system/urban", "unset theme: Urban saved")
    choices = build(world)
    choices["Theme#1"].set(indexOf(choices["Theme#1"], "Default"))
    writes = world.radioSaves
    ok = save(world)
    check(ok == true and world.radioSaves == writes + 1 and stored(world, "theme_preflight") == "system/default"
      and stored(world, "theme_inflight") == "system/urban", "unset theme: a save stores system/default and keeps the inflight edit")
  end

  -- The same with Per-Phase Themes off: nothing stored is shown and saved as Default.
  do
    local radio = { theme_per_phase = false, model_overrides = false }
    local world = newWorld(radio, nil, false)
    local choices = build(world)
    check(shown(choices["Theme#1"]) == "Default", "unset theme, phases off: shown as Default (got " .. tostring(shown(choices["Theme#1"])) .. ")")
    local writes = world.radioSaves
    local ok = save(world)
    check(ok == true and world.radioSaves == writes + 1 and world.radioSaved.dashboard.theme_preflight == "system/default",
      "unset theme, phases off: a save stores system/default")
  end

  -- Nothing stored and Default not in the scan (its init.lua missing): still system/default,
  -- named as not installed, never the first folder listed.
  do
    themesNow = { THEMES[1], THEMES[2], THEMES[4] }
    local radio = { theme_per_phase = true, model_overrides = false }
    local world = newWorld(radio, nil, false)
    local choices = build(world)
    check(shown(choices["Theme#1"]) == "default (not installed)", "no Default listed: shown as not installed (got " .. tostring(shown(choices["Theme#1"])) .. ")")
    local inflight = choices["Inflight Override#1"]
    inflight.set(indexOf(inflight, "Urban"))
    save(world)
    check(stored(world, "theme_preflight") == "system/default", "no Default listed: an unrelated save stores system/default (got " .. tostring(stored(world, "theme_preflight")) .. ")")
    themesNow = nil
  end

  -- "nil" or "" stored as the radio's theme selects none: Default, with and without Default in the
  -- scan, and a save stores system/default, the theme the dashboard draws for it.
  for _, value in ipairs({ "nil", "" }) do
    for _, withDefault in ipairs({ true, false }) do
      local tag = "stored '" .. value .. "'" .. (withDefault and "" or ", no Default listed") .. ": "
      themesNow = (not withDefault) and { THEMES[1], THEMES[2], THEMES[4] } or nil
      local radio = { theme_preflight = value, theme_per_phase = true, model_overrides = false }
      local world = newWorld(radio, nil, false)
      local choices = build(world)
      local want = withDefault and "Default" or "default (not installed)"
      check(shown(choices["Theme#1"]) == want, tag .. "shown as " .. want .. " (got " .. tostring(shown(choices["Theme#1"])) .. ")")
      local inflight = choices["Inflight Override#1"]
      inflight.set(indexOf(inflight, "Urban"))
      save(world)
      check(stored(world, "theme_preflight") == "system/default", tag .. "a save stores system/default (got " .. tostring(stored(world, "theme_preflight")) .. ")")
      themesNow = nil
    end
  end

  -- A missing phase override is kept while Per-Phase Themes is off (its select is not drawn).
  do
    local radio = { theme_preflight = "system/urban", theme_inflight = "user/old", theme_postflight = "nil",
      theme_per_phase = false, model_overrides = false }
    local world = newWorld(radio, nil, false)
    build(world)
    local writes = world.radioSaves
    local ok, report = save(world)
    check(ok, "per-phase off: save ok (" .. tostring(report and report.message) .. ")")
    check(world.radioSaves == writes + 1 and world.radioSaved.dashboard.theme_inflight == "user/old",
      "per-phase off: missing override kept in the file (got " .. tostring(world.radioSaved and world.radioSaved.dashboard.theme_inflight) .. ")")
  end

  -- A missing radio theme with no flight controller: the save is no model edit and reports ok.
  do
    local radio = { theme_preflight = "user/old", theme_inflight = "nil", theme_postflight = "nil",
      theme_per_phase = true, model_overrides = true }
    local world = newWorld(radio, nil, false)
    build(world)
    local writes = world.radioSaves
    local ok, report = save(world)
    check(ok, "no flight controller: save ok (" .. tostring(report and report.message) .. ")")
    check(world.radioSaves == writes + 1 and world.radioSaved.dashboard.theme_preflight == "user/old",
      "no flight controller: missing theme kept in the file")
    check(#world.saves == 0, "no flight controller: no model store written")
  end

  -- Another flight controller identified while the page is open: the first model's missing theme
  -- is neither offered on the second one's select nor written into the second one's file.
  do
    local radio, model = freshValues()
    model.model_theme_preflight = "system/gone"
    local world = newWorld(radio, model, true)
    local choices = build(world)
    check(shown(choices["Theme#2"]) == "gone (not installed)", "model switch: first model's theme shown as not installed")
    local otherMcu = "FEDCBA9876543210FEDCBA98"
    world.session.mcu_id = otherMcu
    world.session.modelPreferences = { dashboard = { overrides = true, model_theme_preflight = "system/urban",
      model_theme_inflight = "nil", model_theme_postflight = "nil" } }
    choices = build(world)
    local choice = choices["Theme#2"]
    check(choice ~= nil and indexOf(choice, "gone (not installed)") == nil, "model switch: the first model's entry is not offered for the second")
    check(shown(choice) == "Urban", "model switch: the second model's own theme shown (got " .. tostring(shown(choice)) .. ")")
    local inflight = choices["Inflight Override#1"]
    inflight.set(indexOf(inflight, "Default"))
    save(world)
    local s = world.saves[#world.saves]
    check(s ~= nil and s.id == otherMcu, "model switch: saved to the second model's store")
    check(s ~= nil and s.prefs.dashboard.model_theme_preflight == "system/urban", "model switch: the second model's theme kept (got " .. tostring(s and s.prefs.dashboard.model_theme_preflight) .. ")")
  end

  -- Model A with one missing theme, then model B with another, for each of the model's three
  -- selects: B offers only its own, and a save writes B's path into B's file.
  for _, key in ipairs({ "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }) do
    local tag = "A to B, " .. key .. ": "
    local radio, model = freshValues()
    model[key] = "user/old"
    local world = newWorld(radio, model, true)
    build(world)
    local otherMcu = "FEDCBA9876543210FEDCBA98"
    local dashB = { overrides = true, model_theme_preflight = "system/urban", model_theme_inflight = "nil",
      model_theme_postflight = "nil" }
    dashB[key] = "system/gone"
    world.session.mcu_id = otherMcu
    world.session.modelPreferences = { dashboard = dashB }
    local choices = build(world)
    local choice = choices[CHOICE[key]]
    check(shown(choice) == "gone (not installed)", tag .. "B's own missing theme shown (got " .. tostring(shown(choice)) .. ")")
    for _, k in ipairs({ "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }) do
      check(indexOf(choices[CHOICE[k]], "old (not installed)") == nil, tag .. "A's missing theme not offered on B's " .. k)
    end
    local inflight = choices["Inflight Override#1"]
    inflight.set(indexOf(inflight, "Default"))
    save(world)
    local s = world.saves[#world.saves]
    check(s ~= nil and s.id == otherMcu and s.prefs.dashboard[key] == "system/gone", tag .. "B's own path saved into B's file")
  end

  -- Opened before the flight controller answered: its missing theme is named once it is read.
  do
    local radio, model = freshValues()
    model.model_theme_inflight = "user/old"
    local world = newWorld(radio, nil, false)
    build(world)
    world.session.mcu_id = MCU
    world.session.modelPreferences = { dashboard = model }
    local choices = build(world)
    check(shown(choices["Inflight Override#2"]) == "old (not installed)", "late identification: named once read (got " .. tostring(shown(choices["Inflight Override#2"])) .. ")")
    save(world)
    local s = world.saves[#world.saves]
    check(s ~= nil and s.prefs.dashboard.model_theme_inflight == "user/old", "late identification: kept by a save")
  end

  -- The same flight controller back after a dropped link: the entry is still offered and kept.
  do
    local radio, model = freshValues()
    model.model_theme_preflight = "user/old"
    local world = newWorld(radio, model, true)
    build(world)
    local prefsTable = world.session.modelPreferences
    world.session.mcu_id, world.session.modelPreferences = nil, nil
    build(world)
    world.session.mcu_id, world.session.modelPreferences = MCU, prefsTable
    local choice = build(world)["Theme#2"]
    check(shown(choice) == "old (not installed)", "reconnect: still named (got " .. tostring(shown(choice)) .. ")")
  end

  -- A pick and the pick back on the model's missing theme, then the link lost: no model edit is
  -- left, so the save reports ok; a pick left standing reports the model unsaved.
  do
    local radio, model = freshValues()
    model.model_theme_preflight = "user/old"
    local world = newWorld(radio, model, true)
    local choice = build(world)["Theme#2"]
    choice.set(indexOf(choice, "Urban"))
    choice = build(world)["Theme#2"]
    choice.set(indexOf(choice, "old (not installed)"))
    world.session.mcu_id, world.session.modelPreferences = nil, nil
    build(world)
    local ok, report = save(world)
    check(ok, "pick back, link lost: save ok (" .. tostring(report and report.message) .. ")")
    check(not unsaved(world), "pick back, link lost: nothing unsaved")

    local radio2, model2 = freshValues()
    model2.model_theme_preflight = "user/old"
    local world2 = newWorld(radio2, model2, true)
    choice = build(world2)["Theme#2"]
    choice.set(indexOf(choice, "Urban"))
    world2.session.mcu_id, world2.session.modelPreferences = nil, nil
    build(world2)
    ok = save(world2)
    check(not ok, "pick left, link lost: save reported failed")
    check(unsaved(world2), "pick left, link lost: still unsaved")
  end

  -- The model's theme edited, its save failed, the link lost, Save again: still failed, still
  -- unsaved -- the edit is not taken for written by the failed attempt.
  do
    local radio, model = freshValues()
    model.model_theme_preflight = "user/old"
    local world = newWorld(radio, model, true)
    world.failModel = true
    local choice = build(world)["Theme#2"]
    choice.set(indexOf(choice, "Urban"))
    local ok = save(world)
    check(not ok, "model edit, failed save: reported failed")
    world.session.mcu_id, world.session.modelPreferences = nil, nil
    build(world)
    ok = save(world)
    check(not ok, "model edit, failed save, link lost: still reported failed")
    check(unsaved(world), "model edit, failed save, link lost: still unsaved")
  end

  -- A model save that fails: reported, and the page stays unsaved.
  do
    local radio, model = freshValues()
    model.model_theme_preflight = "user/old"
    local world = newWorld(radio, model, true)
    world.failModel = true
    local choices = build(world)
    local inflight = choices["Inflight Override#1"]
    inflight.set(indexOf(inflight, "Urban"))
    local ok = save(world)
    check(not ok, "failed model save: reported failed")
    check(unsaved(world), "failed model save: still unsaved")
  end

  -- Closed and opened again: the page reads the stored theme again and still names it.
  do
    local radio, model = freshValues()
    radio.theme_preflight = "user/old"
    local world = newWorld(radio, model, true)
    build(world)
    world.page.onClose()
    local choices = build(world)
    check(shown(choices["Theme#1"]) == "old (not installed)", "reopened: still shown as not installed (got " .. tostring(shown(choices["Theme#1"])) .. ")")
    local ok = save(world)
    check(ok and world.prefs.dashboard.theme_preflight == "user/old", "reopened: a save keeps the stored theme")
    -- A replacement saved: the entry stays for this visit, and the next visit no longer has it.
    choices = build(world)
    choices["Theme#1"].set(indexOf(choices["Theme#1"], "Urban"))
    local writes = world.radioSaves
    save(world)
    check(world.radioSaves == writes + 1 and world.radioSaved.dashboard.theme_preflight == "system/urban",
      "replaced: the replacement reached the radio's file (" .. tostring(world.radioSaved and world.radioSaved.dashboard.theme_preflight) .. ")")
    choices = build(world)
    check(indexOf(choices["Theme#1"], "old (not installed)") ~= nil, "replaced: the entry stays for the visit")
    world.page.onClose()
    -- Opened again from what the file holds, not from the table the page wrote into.
    world.prefs = copy(world.radioSaved)
    choices = build(world)
    check(indexOf(choices["Theme#1"], "old (not installed)") == nil, "replaced and reopened: the entry is gone")
    check(shown(choices["Theme#1"]) == "Urban", "replaced and reopened: the replacement shown")
  end

  -- Connected, nothing edited: the model store receives exactly what it held.
  do
    local radio, model = freshValues()
    model.model_theme_inflight = "system/gone"
    local before = copy(model)
    local world = newWorld(radio, model, true)
    build(world)
    save(world)
    local s = world.saves[#world.saves]
    local same = s ~= nil
    if s then
      for k, v in pairs(before) do
        if k ~= "model_override" and s.prefs.dashboard[k] ~= v then same = false end
      end
    end
    check(same, "connected, no edit: model store written back unchanged")
  end
end

if selfTest then
  local MUTATIONS = {
    { name = "the whole scan in one build", file = LOAD,
      'ui.themes = ui.themeScan.themes', 'ui.themes = lib.listThemes()' },
    { name = "a finished scan asks on every pass", file = LOAD, '    scan.asked = true\n', '' },
    { name = "the request noted before it is made", file = LOAD,
      'if scan.step() and not scan.asked and requestRebuild then', 'if not scan.themes and scan.step() and requestRebuild then' },
    { name = "armed, the scan waits for a wakeup", file = LOAD, 'if armed then', 'if false then' },
    { name = "every build starts the scan over", file = LOAD,
      'ui.themeScan = ui.themeScan or lib.newThemeScan()', 'ui.themeScan = lib.newThemeScan()' },
    { name = "a Save taken before the themes are read",
      '  if not ui.themes then return true end\n', '' },
    { name = "a scan left behind by a visit", '  ui.notInstalled = nil\n  ui.themeScan = nil\n', '  ui.notInstalled = nil\n' },
    { name = "the not-installed remark cut instead of the name",
      'label = notInstalledLabel(folderOf(stored), " (" .. t(i18n, "theme_not_installed", "not installed") .. ")",', 'label = (folderOf(stored) .. " (" .. t(i18n, "theme_not_installed", "not installed") .. ")") or notInstalledLabel("", "",' },
    { name = "a cut that ends on half a UTF-8 character",
      'if not b or b < 0x80 or b >= 0xC0 then break end', 'if true then break end' },
    { name = "a stop at the instruction limit measured around",
      'string.find(tostring(w), "CPU limit", 1, true) then error(w, 0) end', 'string.find(tostring(w), "CPU limit", 1, true) then w = nil end' },
    { name = "the whole name dropped for the remark",
      'return string.sub(folder, 1, best) .. "..." .. suffix', 'return "..." .. suffix' },
    { name = "the theme selects at the default width",
      'lastW, lastComboW = w, math.max(172, math.floor((tonumber(w) or 0) * COMBO_SHARE))', 'lastW, lastComboW = w, 172' },
    { name = "one list of options shared by every select whatever its stored theme",
      'local own = byPath[cacheKey]\n  if own then return own end', 'local own = byPath[next(byPath) or cacheKey]\n  if own then return own end' },
    { name = "not-installed answer removed",
      'if theme == false then return NOT_INSTALLED_ID end', '' },
    { name = "model entries not cleared on another model's read",
      'for i = 1, #MODEL_KEYS do ui.notInstalled[MODEL_KEYS[i]] = nil end', '' },
    { name = "a pick not marked unsaved",
      '    ui.config[key] = nextPath\n    ui.runtime.markDirty()', '    ui.config[key] = nextPath' },
    { name = "the model half taken for saved after a failed write",
      'if modelOk ~= false then snapshotModelHalf() end', 'snapshotModelHalf()' },
    { name = "nothing stored answered by the first theme listed",
      'isSelection(src.theme_preflight) and src.theme_preflight or DEFAULT_THEME', 'src.theme_preflight or "system/@aerc"' },
  }
  local bad = 0
  for _, m in ipairs(MUTATIONS) do
    mutation = { m[1], m[2], file = m.file }
    failures, assertions = 0, 0
    local ok, err = pcall(run)
    print(string.format("self-test %s: %d of %d checks fail%s", m.name, failures, assertions,
      ok and "" or (" (raised: " .. tostring(err) .. ")")))
    -- A mutation that does not apply proves nothing; one that makes the run raise is caught.
    if (ok and failures == 0) or (not ok and string.find(tostring(err), "mutation anchor", 1, true)) then bad = bad + 1 end
  end
  if bad > 0 then
    print("FAIL self-test: " .. bad .. " mutation(s) passed every check")
    os.exit(1)
  end
  os.exit(0)
end

run()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, assertions))
  os.exit(1)
end
print(string.format("ok: %d checks", assertions))
