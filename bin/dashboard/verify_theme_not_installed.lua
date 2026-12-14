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
-- --self-test runs the same checks on the page with its not-installed answer removed and expects
-- them to fail.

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

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

-- A source change applied to the page as it is loaded, for the self-test.
local mutation = nil

local function loadRel(rel)
  local text = readFile(SRC .. rel)
  if text == nil then return nil end
  if rel == PAGE and mutation then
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
  local world = { saves = {}, reports = {}, logs = {}, rebuilds = 0 }
  local Log = {
    wanted = function() return false end,
    emit = function(tag, msg, level) world.logs[#world.logs + 1] = { tag = tag, msg = msg, level = level } end,
  }
  local MP = {
    saveByMcuId = function(id, prefs)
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
          lib.listThemes = function() return THEMES end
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

local function build(world)
  local children = {}
  world.page.build({
    children = children, x = 0, y = 0, w = 800, i18n = nil, preferences = world.prefs,
    requestRebuild = function() world.rebuilds = world.rebuilds + 1 end,
  })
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

local function save(world)
  world.page.onSave({
    preferences = world.prefs, i18n = nil,
    savePreferences = function() return true end,
    reportSave = function(r) world.reports[#world.reports + 1] = r end,
  })
  local last = world.reports[#world.reports]
  return last and last.ok == true, last
end

local function stored(world, key)
  if string.sub(key, 1, 6) == "model_" then
    local s = world.saves[#world.saves]
    return s and s.prefs.dashboard[key]
  end
  return world.prefs.dashboard[key]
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
      check(shown(choice) == "Not installed: " .. missing.name, tag .. "shown as not installed (got " .. tostring(shown(choice)) .. ")")

      -- An unrelated edit, then Save: the stored value comes back unchanged.
      local other = key == "theme_postflight" and "theme_inflight" or "theme_postflight"
      local otherChoice = choices[CHOICE[other]]
      otherChoice.set(indexOf(otherChoice, "Default"))
      local ok = save(world)
      check(ok, tag .. "save reported ok")
      check(world.prefs.dashboard[other] == "system/default", tag .. "the unrelated edit was written")
      check(stored(world, key) == missing.path, tag .. "stored value kept by an unrelated save (got " .. tostring(stored(world, key)) .. ")")
      local warned = 0
      for _, line in ipairs(world.logs) do
        if line.level == "warn" and string.find(line.msg, key .. "=" .. missing.path, 1, true) then warned = warned + 1 end
      end
      check(warned == 1, tag .. "kept theme logged once at warn (got " .. warned .. ")")

      -- Picking a theme writes it; picking the not-installed entry again restores the stored value.
      choices = build(world)
      choice = choices[title]
      choice.set(indexOf(choice, "Mine"))
      save(world)
      check(stored(world, key) == "user/mine", tag .. "a picked theme is written")
      choices = build(world)
      choice = choices[title]
      local back = indexOf(choice, "Not installed: " .. missing.name)
      check(back ~= nil, tag .. "the not-installed entry stays offered after another pick")
      if back then choice.set(back) end
      save(world)
      check(stored(world, key) == missing.path, tag .. "the not-installed entry restores the stored value")
    end
  end

  -- Nothing stored for the radio's theme: Default, as the dashboard draws it, not the first folder.
  do
    local radio = { theme_per_phase = false, model_overrides = false }
    local world = newWorld(radio, nil, false)
    local choices = build(world)
    check(shown(choices["Theme#1"]) == "Default", "unset theme shown as Default (got " .. tostring(shown(choices["Theme#1"])) .. ")")
  end

  -- A missing phase override is kept while Per-Phase Themes is off (its select is not drawn).
  do
    local radio = { theme_preflight = "system/urban", theme_inflight = "user/old", theme_postflight = "nil",
      theme_per_phase = false, model_overrides = false }
    local world = newWorld(radio, nil, false)
    build(world)
    local ok, report = save(world)
    check(ok, "per-phase off: save ok (" .. tostring(report and report.message) .. ")")
    check(world.prefs.dashboard.theme_inflight == "user/old", "per-phase off: missing override kept (got " .. tostring(world.prefs.dashboard.theme_inflight) .. ")")
  end

  -- A missing radio theme with no flight controller: the save is no model edit and reports ok.
  do
    local radio = { theme_preflight = "user/old", theme_inflight = "nil", theme_postflight = "nil",
      theme_per_phase = true, model_overrides = true }
    local world = newWorld(radio, nil, false)
    build(world)
    local ok, report = save(world)
    check(ok, "no flight controller: save ok (" .. tostring(report and report.message) .. ")")
    check(world.prefs.dashboard.theme_preflight == "user/old", "no flight controller: missing theme kept")
    check(#world.saves == 0, "no flight controller: no model store written")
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
  -- The page answering for a missing theme as master does: the select's fallback id.
  mutation = {
    'if DashboardLib.notInstalledThemeName(ui.themes, path) then return NOT_INSTALLED_ID end',
    '',
  }
  run()
  if failures == 0 then
    print("FAIL self-test: the checks passed with the not-installed answer removed")
    os.exit(1)
  end
  print(string.format("self-test ok: %d of %d checks fail on the mutated page", failures, assertions))
  os.exit(0)
end

run()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, assertions))
  os.exit(1)
end
print(string.format("ok: %d checks", assertions))
