-- The model a theme's settings are edited for (app/pages/settings/dashboard/edit_target.lua), with
-- the real model store, config store and theme configure modules on the accounting stubs' card.
-- Desktop Lua 5.3, from the repository root:
--
--   lua5.3 bin/dashboard/verify_model_edit_target.lua
--   lua5.3 bin/dashboard/verify_model_edit_target.lua --self-test
--
-- What is checked:
--   * every shipped theme's configure module declares offlineEdit and no longer reads the
--     session's board or saves through saveByMcuId itself;
--   * with model A connected and model B picked, each of the shipped modules reads B's values
--     (a marker only B's file holds) and its save writes B's file, keeps every other section of
--     B's file, leaves A's file and the reload request untouched, and does not move the shared
--     store's generation counter (A's next save is numbered from A's file);
--   * with nothing picked, each module reads and saves the connected model's own table through
--     saveByMcuId, as before -- the reload request moves once per save;
--   * the picked board connecting: its values are then edited in the session's table and saved
--     as the connected board's; its id known but its store not loaded yet, the save goes to its
--     own file and nowhere else;
--   * values read for one model are never saved for another (the target changed in between);
--   * a store that does not parse, or is not there, is not picked and is never written;
--   * the settings page clears a pick when it opens the standard values, and refuses a module
--     that does not declare offlineEdit for a picked model that is not connected.
--
-- --self-test runs the checks with parts of edit_target.lua changed and expects each to fail.

local selfTest = false
for i = 1, #arg do
  if arg[i] == "--self-test" then selfTest = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_model_edit_target.lua [--self-test]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()

local THEMES = { "@aerc", "@aerc-n", "@kevd", "@kse4", "@kse5", "@rt-rc", "@rt-rc-n", "@srb-rc",
  "deck", "default", "grid", "rfstatus", "urban" }
local MCU_A = "0123456789ABCDEF01234567"
local MCU_B = "FEDCBA9876543210FEDCBA98"
local TARGET = "src/rfsuite/app/pages/settings/dashboard/edit_target.lua"

local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not selfTest then print("FAIL " .. label) end
  end
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = copy(v) end
  return out
end

local function same(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do if not same(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

-- A source change applied to edit_target.lua as it is loaded, for the self-test.
local mutation = nil

local PAGE = "src/rfsuite/app/pages/settings/dashboard/settings/page.lua"
local OVERVIEW = "src/rfsuite/app/pages/settings/dashboard/overrides/page.lua"

-- A file's chunk with the self-test's change applied where it names that file.
local function mutated(file)
  local text = string.gsub(assert(readFile(file)), "\r\n", "\n")
  if mutation and mutation.file == file then
    local first, last = string.find(text, mutation[1], 1, true)
    if first == nil or string.find(text, mutation[1], last + 1, true) ~= nil then
      error("mutation anchor not found exactly once: " .. mutation[1])
    end
    text = string.sub(text, 1, first - 1) .. mutation[2] .. string.sub(text, last + 1)
    mutation.handedOut = true
  end
  return assert(load(text, "@" .. file))
end

local function generationOf(text)
  return tonumber(string.match(text or "", "\n%-%- generation (%d+)[^\n]*\n$"))
end

-- One world: a fresh card holding the stores of A and B, A connected.
local function newWorld()
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  -- A real size for every file, so the reload request's rotating counter moves as on the radio
  -- (the stub answers one fixed stat for every path, and the counter then never moves).
  _G.fstat = function(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return { size = size }
  end
  local realLoadScript = _G.loadScript
  _G.loadScript = function(path, mode)
    if mutation and mutation.file == TARGET and string.find(path, "settings/dashboard/edit_target.lua", 1, true) then
      return mutated(TARGET)
    end
    local chunk = realLoadScript(path, mode)
    -- Every copy of the dashboard library a module loads reports what it reads for the model.
    if chunk and string.find(path, "settings/dashboard/lib.lua", 1, true) then
      return function(...)
        local lib = chunk(...)
        -- A fixed theme list where a case gives one: this card cannot list the shipped themes
        -- beside a theme of the pilot's own (the stub dir() lists the card only).
        local listThemes = lib.listThemes
        lib.listThemes = function(...)
          local w = _G.__verifyEditTargetWorld
          if w and w.themes then return w.themes end
          return listThemes(...)
        end
        local getThemeConfig = lib.getThemeConfig
        lib.getThemeConfig = function(prefs, p, defaults, modelPrefs)
          local out = getThemeConfig(prefs, p, defaults, modelPrefs)
          if _G.__verifyEditTargetWorld then _G.__verifyEditTargetWorld.lastRead = { modelPrefs = modelPrefs, cfg = out } end
          return out
        end
        return lib
      end
    end
    return chunk
  end
  local world = { saveCalls = {} }
  _G.__verifyEditTargetWorld = world
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  world.MP = MP
  -- Every save through saveByMcuId, recorded; the call goes through.
  local saveByMcuId = MP.saveByMcuId
  MP.saveByMcuId = function(id, prefs)
    world.saveCalls[#world.saveCalls + 1] = { id = id, prefs = prefs }
    return saveByMcuId(id, prefs)
  end
  assert(MP.saveByMcuId(MCU_A, { dashboard = { overrides = true, model_theme_preflight = "system/urban" },
    craft = { name = "Alpha" } }))
  local b = { dashboard = { overrides = true, model_theme_preflight = "system/grid" }, craft = { name = "Bravo" },
    battery = { pack1_capacity = 5000 }, audio_events = { armed = false }, flightlog = { last = "pack1" },
    inflight = { step = 7, step_headspeed = 40, flight_list = "x" }, widgets = { w1 = "kept" },
    setup_wizard = { done = true }, model = { previous_name = "Old" } }
  for _, theme in ipairs(THEMES) do
    local key = "cfg_system_" .. string.gsub(theme, "[^%w]", "_") .. "_zzmarker"
    b.dashboard[key] = "B"
  end

  assert(MP.saveByMcuId(MCU_B, b))
  world.saveCalls = {}
  world.pathA, world.pathB = MP.buildPath(MCU_A), MP.buildPath(MCU_B)
  world.reqPath = MP.reloadRequestPath(MCU_A)
  local session = _G.rfsuite.session
  session.mcu_id = MCU_A
  session.modelPreferences, session.modelPreferencesFile = MP.loadByMcuId(MCU_A, true)
  world.session = session
  world.Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  world.Lib = _G.rfsuite.require("app/pages/settings/dashboard/lib.lua")
  -- A reader of its own for this check's looks at a file, so they move no counter the suite uses.
  local ConfigStore = _G.rfsuite.require("lib/config_store.lua")
  function world.readStore(path)
    local reader = ConfigStore.new({ name = "check", schema = MP.MODEL_SCHEMA })
    return (reader:load(path, { recover = false, messages = {} }))
  end
  world.radio = { dashboard = {} }
  return world
end

local function req(world)
  local text = readFile(world.reqPath)
  return text and #text or 0
end

-- One theme's settings, opened, built and saved as the settings page does it.
local function openTheme(world, theme, scope)
  world.Lib.setEditScope(scope)
  local path = "system/" .. theme
  local chunk = assert(loadfile("src/rfsuite/widgets/dashboard/themes/" .. theme .. "/configure.lua"))
  local loaded = chunk()
  if type(loaded) == "function" then
    loaded = loaded({ theme = { path = path, folder = theme, source = "system" }, preferences = world.radio,
      dashboardLib = world.Lib })
  end
  world.lastRead = nil
  local children = {}
  loaded.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = world.radio, i18n = nil,
    requestRebuild = function() end })
  return loaded, children
end

-- An edit as the pilot makes it: the page's last number field moved one step.
local function editOne(children)
  local field = nil
  for _, c in ipairs(children) do
    if type(c) == "table" and c.type == "numberEdit" and type(c.set) == "function" then field = c end
  end
  if not field then return false end
  local idx = field.get()
  field.set(idx < field.max and idx + 1 or idx - 1)
  return true
end

-- The theme's own keys in a dashboard section, as text, for a before/after comparison.
local function themeKeys(dashboard, theme)
  local prefix = "cfg_system_" .. string.gsub(theme, "[^%w]", "_") .. "_"
  local keys = {}
  for k, v in pairs(dashboard or {}) do
    if string.sub(k, 1, #prefix) == prefix and k ~= prefix .. "zzmarker" then keys[#keys + 1] = k .. "=" .. tostring(v) end
  end
  table.sort(keys)
  return table.concat(keys, ",")
end

-- What editOne moves on Urban's settings: its last number field, the battery's red level. It follows the radio's unless set,
-- the field's first step; the next one is 0 %.
local URBAN_EDITED = "cfg_system_urban_fuel_crit"

-- A list themeKeys made, as key and value.
local function split(text)
  local out = {}
  for key, value in string.gmatch(text, "([^,=]+)=([^,]*)") do out[key] = value end
  return out
end

local SECTIONS = { "battery", "audio_events", "flightlog", "inflight", "craft", "widgets", "setup_wizard", "model" }

local function saveTheme(world, module)
  local report = nil
  module.onSave({ preferences = world.radio, i18n = nil, savePreferences = function() return true end,
    reportSave = function(r) report = r end })
  return report
end

local function run()
  -- 0. The module under test is there at all (it is not on a tree before this change).
  if readFile(TARGET) == nil then
    check(false, "app/pages/settings/dashboard/edit_target.lua is present")
    return
  end
  -- 1. Every shipped module declares it and reads no session board itself.
  for _, theme in ipairs(THEMES) do
    local text = string.gsub(assert(readFile("src/rfsuite/widgets/dashboard/themes/" .. theme .. "/configure.lua")), "\r\n", "\n")
    check(string.find(text, "\nM.offlineEdit = true\n", 1, true) ~= nil, theme .. ": declares offlineEdit")
    check(string.find(text, "session.mcu_id", 1, true) == nil, theme .. ": reads no session.mcu_id")
    check(string.find(text, "saveByMcuId", 1, true) == nil, theme .. ": calls no saveByMcuId")
  end

  -- Retained editors of the same theme may have different page defaults. A later
  -- read through the shared library cannot change what the first editor compares.
  do
    local world = newWorld()
    local IO = _G.rfsuite.require("app/pages/settings/dashboard/theme_settings_io.lua")
    local first, second = {}, {}
    world.Lib.setEditScope("model")
    IO.load(world.Lib, world.radio, "system/default", { example = 10 }, first)
    IO.load(world.Lib, world.radio, "system/default", { example = 20 }, second)
    local report
    IO.save(world.Lib, {
      preferences = world.radio, savePreferences = function() return true end,
      reportSave = function(result) report = result end,
    }, "system/default", first, { example = 10 })
    check(report and report.ok and #world.saveCalls == 0, "retained theme editor: unchanged model edit requires no whole-file save")
    check(world.readStore(world.pathA).dashboard.cfg_system_default_example == nil,
      "retained theme editor: equal to its own default leaves no override")
  end

  -- The actual shipped editor submits only fields changed from its own read.
  -- The store is independently edited after that read, including the same key
  -- in the conflict control.
  for _, connected in ipairs({ false, true }) do
    for _, conflict in ipairs({ false, true }) do
      local world = newWorld()
      local id, path = connected and MCU_A or MCU_B, connected and world.pathA or world.pathB
      assert(world.Target.set(id))
      local IO = _G.rfsuite.require("app/pages/settings/dashboard/theme_settings_io.lua")
      world.Lib.setEditScope("model")
      local editor = {}
      IO.load(world.Lib, world.radio, "system/default", { one = 10, two = 20 }, editor)
      local CS = _G.rfsuite.require("lib/config_store.lua")
      local external = CS.new({ name = "independent", schema = world.MP.MODEL_SCHEMA })
      local newer = external:load(path, { recover = false })
      newer.dashboard.cfg_system_default_two = 22
      if conflict then newer.dashboard.cfg_system_default_one = 12 end
      assert(external:save(path, newer))
      local before = readFile(path)
      local result
      IO.save(world.Lib, { preferences = world.radio, savePreferences = function() return true end,
        reportSave = function(value) result = value end }, "system/default", editor, { one = 11, two = 20 })
      local actual = world.readStore(path).dashboard
      local label = (connected and "connected" or "picked") .. (conflict and " conflict" or " disjoint")
      check(result and (result.ok == true) == not conflict, label .. ": correct save outcome")
      check(actual.cfg_system_default_two == 22, label .. ": newer untouched scalar survives")
      check(actual.cfg_system_default_one == (conflict and 12 or 11), label .. ": only the chosen scalar may change")
      if conflict then check(readFile(path) == before, label .. ": conflict leaves the file byte-identical") end
    end
  end

  -- The direct target interface remains available to older user themes and
  -- to the overview's existing offline lifecycle. Keep those controls live
  -- even though shipped theme editors use the scalar writer above.
  do
    local world = newWorld()
    assert(world.Target.set(MCU_B))
    check(world.Target.tableFor(MCU_A) == nil, "legacy target refuses another model's read")
    local before = readFile(world.pathA)
    local otherBefore = readFile(world.pathB)
    check(world.Target.save(MCU_A) == false and readFile(world.pathB) == otherBefore,
      "legacy target refuses a save read for another model")
    local draft = assert(world.Target.tableFor(MCU_B))
    draft.dashboard.cfg_legacy = 1
    check(world.Target.save(MCU_B) == true and readFile(world.pathA) == before
      and world.readStore(world.pathB).dashboard.cfg_legacy == 1 and #world.saveCalls == 0,
      "legacy offline save uses only the picked store")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, nil, nil
    local reqBefore = req(world)
    draft = assert(world.Target.tableFor(MCU_B)); draft.dashboard.cfg_legacy = 2
    check(world.Target.save(MCU_B) == true and req(world) == (reqBefore % 32) + 1,
      "legacy identifying save signals exactly once")
    world.Target.clear()
    world.session.mcu_id = nil
    check(world.Target.save(MCU_B) == false, "legacy save refuses a departed model")
  end

  -- 2. A connected, B picked: each module edits B in B's file, quietly. The self-test's mutations
  -- are in the shared code, so two themes carry them there.
  local driven = selfTest and { "urban", "@aerc" } or THEMES
  for _, theme in ipairs(driven) do
    local tag = "picked B, " .. theme .. ": "
    local world = newWorld()
    local ok = world.Target.set(MCU_B)
    check(ok == true, tag .. "B picked")
    local aBefore, bBefore = readFile(world.pathA), readFile(world.pathB)
    local reqBefore = req(world)
    local genA = generationOf(aBefore)
    local otherBefore = world.readStore(world.pathB)
    if theme == THEMES[1] then
      for _, section in ipairs(SECTIONS) do
        check(next(otherBefore[section] or {}) ~= nil, "fixture: B's " .. section .. " seeded and read back")
      end
    end
    local sessionBefore = copy(world.session.modelPreferences)
    local module, children = openTheme(world, theme, "model")
    check(module.offlineEdit == true, tag .. "module declares offlineEdit")
    local read = world.lastRead
    check(read ~= nil and read.modelPrefs ~= world.session.modelPreferences, tag .. "not the connected model's table")
    check(read ~= nil and read.cfg.zzmarker == "B", tag .. "B's values read (got " .. tostring(read and read.cfg.zzmarker) .. ")")
    check(editOne(children), tag .. "a number field edited")
    local radioBefore = copy(world.radio)
    local report = saveTheme(world, module)
    check(report ~= nil and report.ok == true, tag .. "save reported ok (" .. tostring(report and report.message) .. ")")
    check(same(world.radio, radioBefore), tag .. "the radio's values untouched by a model-scope save")
    check(#world.saveCalls == 0, tag .. "no saveByMcuId")
    check(same(world.session.modelPreferences, sessionBefore), tag .. "the connected model's table untouched")
    check(readFile(world.pathA) == aBefore, tag .. "A's file untouched")
    check(req(world) == reqBefore, tag .. "no reload request")
    local bAfter = readFile(world.pathB)
    check(bAfter ~= nil and bAfter ~= bBefore, tag .. "B's file written")
    local after = world.readStore(world.pathB)
    for _, section in ipairs(SECTIONS) do
      check(same(after[section], otherBefore[section]), tag .. "B's " .. section .. " kept")
    end
    check(themeKeys(after.dashboard, theme) ~= themeKeys(otherBefore.dashboard, theme), tag .. "the edit is in B's file")
    check(after.dashboard["cfg_system_" .. string.gsub(theme, "[^%w]", "_") .. "_zzmarker"] == "B", tag .. "B's own value kept")
    -- The shared store saves A next, numbered from A's own file.
    assert(world.MP.saveByMcuId(MCU_A, world.session.modelPreferences))
    local genAfter = generationOf(readFile(world.pathA))
    check(genA ~= nil and genAfter == genA + 1, tag .. "A's next generation follows A's file ("
      .. tostring(genA) .. " -> " .. tostring(genAfter) .. ")")
    world.Target.clear()
  end

  -- 2b. The values a module SHOWS are the edited model's: A and B hold different battery bounds for
  -- Default; opened for B the field shows B's, opened with nothing picked it shows A's.
  do
    local world = newWorld()
    world.session.modelPreferences.dashboard.cfg_system_default_v_min = 21.0
    local bTable = world.MP.loadByMcuId(MCU_B, true)
    bTable.dashboard.cfg_system_default_v_min = 17.5
    assert(world.MP.saveByMcuId(MCU_B, bTable))
    -- The Min row's number field, which answers the position in its range from 5.0 V: 17.5 V is 125.
    local function shows(children, want)
      local after = false
      for _, c in ipairs(children) do
        if type(c) == "table" and c.type == "label" and c.text == "Min" then after = true end
        if after and type(c) == "table" and c.type == "numberEdit" and type(c.get) == "function" then return c.get() == want end
      end
      return false
    end
    world.Target.set(MCU_B)
    local _, childrenB = openTheme(world, "default", "model")
    check(shows(childrenB, 125) and not shows(childrenB, 160), "values shown: B picked, Default shows B's minimum")
    world.Target.clear()
    local _, childrenA = openTheme(world, "default", "model")
    check(shows(childrenA, 160) and not shows(childrenA, 125), "values shown: nothing picked, Default shows A's minimum")
    world.Lib.setEditScope(nil)
  end

  -- 3. Nothing picked: the connected model's own table, saved as before.
  for _, scope in ipairs({ "model", "standard" }) do
    for _, theme in ipairs(driven) do
      local tag = "nothing picked, " .. scope .. ", " .. theme .. ": "
      local world = newWorld()
      local reqBefore = req(world)
      local module, children = openTheme(world, theme, scope)
      check(world.lastRead ~= nil and world.lastRead.modelPrefs == world.session.modelPreferences, tag .. "the session's table read")
      local sessionBefore = themeKeys(world.session.modelPreferences.dashboard, theme)
      local radioBefore = themeKeys(world.radio.dashboard, theme)
      check(editOne(children), tag .. "a number field edited")
      saveTheme(world, module)
      if scope == "model" then
        check(themeKeys(world.session.modelPreferences.dashboard, theme) ~= sessionBefore, tag .. "the edit is in the session's table")
        check(#world.saveCalls == 0 and same(world.session.modelPreferences.dashboard, world.readStore(world.pathA).dashboard),
          tag .. "shared scalar save publishes A's actual stored dashboard")
        check(req(world) == (reqBefore % 32) + 1, tag .. "the reload request moved once")
      else
        check(themeKeys(world.radio.dashboard, theme) ~= radioBefore, tag .. "the edit is in the radio's values")
        check(#world.saveCalls == 0 and themeKeys(world.session.modelPreferences.dashboard, theme) == sessionBefore,
          tag .. "no model save or model change")
        check(req(world) == reqBefore, tag .. "no model reload request")
      end
    end
  end

  -- 4. The picked board connects before the save: the session's table, the connected save, and
  -- the edit made before the connect is in B's file.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local module, children = openTheme(world, "urban", "model")
    local before = themeKeys(world.readStore(world.pathB).dashboard, "urban")
    editOne(children)
    world.session.mcu_id = MCU_B
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_B, true)
    saveTheme(world, module)
    check(#world.saveCalls == 0 and same(world.session.modelPreferences.dashboard, world.readStore(world.pathB).dashboard),
      "B connects: shared scalar save publishes the stored dashboard")
    check(themeKeys(world.readStore(world.pathB).dashboard, "urban") ~= before, "B connects: the edit is in B's file")
  end

  -- 4c. A read that failed, then the board connected and unplugged again: its file is read again.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local good = readFile(world.pathB)
    local bad = assert(io.open(world.pathB, "w")) bad:write("not a store {") bad:close()
    world.session.dashboardEditTarget.prefs = nil
    world.Target.current()
    local fix = assert(io.open(world.pathB, "w")) fix:write(good) fix:close()
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    world.Target.current()
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    local id, prefs = world.Target.current()
    check(id == MCU_B and type(prefs) == "table", "unreadable, then connected, then unplugged: B can be edited again")
  end

  -- 4b. B picked, then connected: its session saves another section; after the unplug a theme edit
  -- of B keeps what the connection saved (the copy read at the pick is not written back).
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    world.session.mcu_id = MCU_B
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_B, true)
    world.session.modelPreferences.craft.name = "Bravo renamed"
    assert(world.MP.saveByMcuId(MCU_B, world.session.modelPreferences))
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    local module, children = openTheme(world, "urban", "model")
    editOne(children)
    saveTheme(world, module)
    local after = world.readStore(world.pathB)
    check(after.craft and after.craft.name == "Bravo renamed", "connected then unplugged: what the connection saved is kept (got "
      .. tostring(after.craft and after.craft.name) .. ")")
  end

  -- 5. Its id known, its store not loaded yet: the save goes to B's own file, nowhere else, and the
  -- dashboard is told to read it.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local module, children = openTheme(world, "urban", "model")
    local aBefore = readFile(world.pathA)
    world.session.mcu_id = MCU_B
    world.session.modelPreferences = nil
    local reqBefore = req(world)
    local expected = world.readStore(world.pathB)
    check(editOne(children), "B identifying: a value edited")
    local report = saveTheme(world, module)
    check(report ~= nil and report.ok == true, "B identifying: save ok")
    -- One step from following the radio's level is 0 %. Nothing else of B's store changes.
    local after = world.readStore(world.pathB)
    check(after.dashboard.cfg_system_urban_fuel_crit == "0%", "B identifying: the edited value is in B's file (got "
      .. tostring(after.dashboard.cfg_system_urban_fuel_crit) .. ")")
    expected.dashboard.cfg_system_urban_fuel_crit = "0%"
    check(same(after, expected), "B identifying: and nothing else in B's file changed")
    check(#world.saveCalls == 0, "B identifying: no saveByMcuId")
    check(readFile(world.pathA) == aBefore, "B identifying: A's file untouched")
    check(req(world) == (reqBefore % 32) + 1, "B identifying: the reload request moved once")
  end

  -- Synthetic incomplete publication: B has been identified and its table is on the session,
  -- whose previous ID is still A. A picked while connected must now be edited from its card copy.
  do
    local world = newWorld()
    local previousRuntime = _G.__rfsuite_msp_runtime_module
    check(world.Target.set(MCU_A) == true, "mismatched publication: A explicitly picked")
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_B, true)
    _G.__rfsuite_msp_runtime_module = { getState = function() return { values = { mcuId = MCU_B } } end }
    local bBefore, sessionBefore = readFile(world.pathB), copy(world.session.modelPreferences)
    local reqBefore = req(world)
    local id, prefs, connected = world.Target.current()
    check(id == MCU_A and connected == false, "mismatched publication: A resolves as offline")
    check(prefs and prefs.craft.name == "Alpha", "mismatched publication: A is read from its own file")
    prefs = world.Target.tableFor(MCU_A)
    if prefs then prefs.craft.name = "Alpha edited" end
    check(world.Target.save(MCU_A) == true, "mismatched publication: the explicit picked file saves")
    local after = world.readStore(world.pathA)
    check(after and after.craft.name == "Alpha edited", "mismatched publication: A alone receives the edit")
    check(readFile(world.pathB) == bBefore, "mismatched publication: B's file is unchanged")
    check(same(world.session.modelPreferences, sessionBefore), "mismatched publication: the unpaired session table untouched")
    check(#world.saveCalls == 0, "mismatched publication: independent store, no connected writer")
    check(req(world) == reqBefore, "mismatched publication: no reload for the offline board")
    _G.__rfsuite_msp_runtime_module = previousRuntime
  end

  -- 5b. A save of B that stops between the old file and the new one leaves the new one under its
  -- temporary name, the only copy there is. Nothing here writes over it: a Save pressed again is
  -- refused, a pick made anew too, and the connect of B brings the file back with the edit.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local id = world.Target.current()
    local prefs = world.Target.tableFor(id)
    local craft = prefs.craft.name
    prefs.dashboard.cfg_system_grid_scheme = "dark"
    local realRename = _G.rename
    _G.rename = function(from, to)
      if to == world.pathB then return 1 end
      return realRename(from, to)
    end
    local ok, err = world.Target.save(id)
    _G.rename = realRename
    local kept = readFile(world.pathB .. ".tmp")
    check(ok == false and err == "rename" and readFile(world.pathB) == nil and kept ~= nil,
      "save cut off: the failure is said, the new file kept (" .. tostring(err) .. ")")
    check(world.Target.tableFor(id) == nil and world.Target.save(id) == false, "save cut off: the next Save is refused")
    check(world.Target.set(MCU_B) == false, "save cut off: B cannot be picked anew")
    check(readFile(world.pathB .. ".tmp") == kept and readFile(world.pathB) == nil, "save cut off: the only copy is untouched")
    local back = world.MP.loadByMcuId(MCU_B, true)
    check(back.dashboard.cfg_system_grid_scheme == "dark" and back.craft.name == craft and readFile(world.pathB) ~= nil,
      "save cut off: the connect brings the file back with the edit")
  end

  -- 5d. A save of B that the card refuses before anything was replaced: the table the next use gets is the
  -- file's, without the edit that was not stored.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local id = world.Target.current()
    world.Target.tableFor(id).dashboard.cfg_system_grid_scheme = "dark"
    local realOpen = io.open
    io.open = function(path, mode) if mode == "w" and path == world.pathB .. ".tmp" then return nil, "full" end return realOpen(path, mode) end
    local ok = world.Target.save(id)
    io.open = realOpen
    local _, now = world.Target.current()
    check(ok == false and type(now) == "table" and now.dashboard.cfg_system_grid_scheme == nil, "save refused: the edit is not in the table read next")
  end

  -- 5c. A read of B that fails at the Save and works again: the Save pressed again goes through.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local id = world.Target.current()
    local good = readFile(world.pathB)
    local function put(text) local f = assert(io.open(world.pathB, "w")) f:write(text) f:close() end
    put("not a store {")
    check(world.Target.tableFor(id) == nil and world.Target.current() == nil, "read failed at the Save: no table")
    check(readFile(world.pathB) == "not a store {", "read failed at the Save: the file untouched")
    put(good)
    check(world.Target.tableFor("another") == nil and world.Target.current() == nil, "read failed at the Save: not tried again for another model")
    local again = world.Target.tableFor(id)
    check(type(again) == "table" and world.Target.save(id) == true, "read works again: the next Save goes through")
  end

  -- 6. Values read for B, the pick changed to nothing before the save: nothing of B's reaches A's
  -- table or file.
  do
    local world = newWorld()
    world.Target.set(MCU_B)
    local module, children = openTheme(world, "urban", "model")
    local aBefore = readFile(world.pathA)
    local sessionBefore = copy(world.session.modelPreferences)
    world.Target.clear()
    editOne(children)
    local report = saveTheme(world, module)
    check(report ~= nil and report.ok ~= true, "pick dropped: the save is refused")
    check(#world.saveCalls == 0 and readFile(world.pathA) == aBefore, "pick dropped: A's file untouched")
    check(same(world.session.modelPreferences, sessionBefore), "pick dropped: A's table untouched")
  end

  -- 6b. A standard edit remains radio-wide when a controller connects before the save.
  do
    local world = newWorld()
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    local module, children = openTheme(world, "urban", "standard")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    local modelBefore = readFile(world.pathA)
    local reqBefore = req(world)
    editOne(children)
    saveTheme(world, module)
    check(#world.saveCalls == 0 and readFile(world.pathA) == modelBefore and req(world) == reqBefore,
      "standard, connected late: A's file and reload request untouched")
  end

  -- 7. A store that does not parse, or is not there, is not picked and not written.
  do
    local world = newWorld()
    -- Picked while readable, unreadable afterwards: no model to edit, so nothing is read for it.
    world.Target.set(MCU_B)
    local gf = io.open(world.pathB, "w") gf:write("this is not a store {") gf:close()
    world.session.dashboardEditTarget.prefs = nil
    local idNow, tableNow = world.Target.current()
    check(idNow == nil and tableNow == nil, "picked, then unreadable: no model to edit (" .. tostring(idNow) .. ")")
    world.Target.clear()
    local f = io.open(world.pathB, "w")
    f:write("this is not a store {")
    f:close()
    local before = readFile(world.pathB)
    local ok, why = world.Target.set(MCU_B)
    check(ok == false and why == "unreadable", "unreadable store: not picked (" .. tostring(why) .. ")")
    check(world.Target.picked() == nil, "unreadable store: nothing picked")
    check(readFile(world.pathB) == before, "unreadable store: its file untouched")
    -- Only the former format on the card, the store itself missing: not picked either.
    local legacyId = "00000000000000000000BBBB"
    local legacyPath = world.MP.buildPath(legacyId)
    local lf = assert(io.open(string.gsub(legacyPath, "%.lua$", ".ini"), "w"))
    lf:write("[dashboard]\noverrides = true\n")
    lf:close()
    local okLegacy, whyLegacy = world.Target.set(legacyId)
    check(okLegacy == false and readFile(legacyPath) == nil, "former format only: not picked, no store written (" .. tostring(whyLegacy) .. ")")
    -- A read cut off at the instruction limit is raised on, and is no verdict on the file.
    assert(world.MP.saveByMcuId(MCU_B, { dashboard = { overrides = true } }))
    local okB = world.Target.set(MCU_B)
    check(okB == true, "limit case: B picked while readable")
    -- The store's load answers a stop inside the file's chunk as its error (lib/config_store.lua
    -- runs the chunk under pcall); one is put in that place here.
    local CS = _G.rfsuite.require("lib/config_store.lua")
    local realNew = CS.new
    CS.new = function(...)
      local store = realNew(...)
      store.load = function(self, path)
        return self:defaults(), { path = path, found = true, error = "CPU limit exceeded" }
      end
      return store
    end
    local raised, stop = pcall(world.Target.tableFor, MCU_B)
    CS.new = realNew
    check(not raised and string.find(tostring(stop), "CPU limit", 1, true) ~= nil, "a read stopped at the limit is raised on (" .. tostring(stop) .. ")")
    local ok2 = world.Target.set("00000000000000000000AAAA")
    check(ok2 == false and readFile(world.MP.buildPath("00000000000000000000AAAA")) == nil, "absent store: not picked, not created")
  end

  -- 8. The settings page: the standard values clear a pick; a module without offlineEdit is refused
  -- for a picked model that is not connected, and is opened as before for the connected one.
  do
    local world = newWorld()
    -- A theme of the pilot's own whose module predates the edit target, on the card.
    local userDir = _G.rfsuite.paths.user .. "/dashboard/older"
    _G.mkdir(_G.rfsuite.paths.user .. "/dashboard")
    _G.mkdir(userDir)
    local f = assert(io.open(userDir .. "/configure.lua", "w"))
    f:write("local s = _G.rfsuite.session\nlocal madeFor = s and s.mcu_id or \"none\"\n_G.__olderFactoryRead = madeFor\n_G.__olderRuns = (_G.__olderRuns or 0) + 1\n"
      .. "local M = {}\nlocal run = _G.__olderRuns\nfunction M.build(ctx) _G.__olderBuilt = (_G.__olderBuilt or 0) + 1 _G.__olderShown = run end\n"
      .. "function M.onSave(ctx) _G.__olderSaved = (_G.__olderSaved or 0) + 1 _G.__olderSavedBy = madeFor return true end\n"
      .. "function M.onReload(ctx) _G.__olderReloaded = (_G.__olderReloaded or 0) + 1 return true end\nreturn M\n")
    f:close()
    f = assert(io.open(userDir .. "/init.lua", "w"))
    f:write("return { name = \"Older\", configure = \"configure.lua\", preflight = \"preflight.lua\" }\n")
    f:close()
    world.themes = {
      { id = 1, path = "system/urban", name = "Urban", source = "system", folder = "urban",
        configurePath = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/urban/configure.lua" },
      { id = 2, path = "user/older", name = "Older", source = "user", folder = "older",
        configurePath = userDir .. "/configure.lua" },
    }
    local Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    local function hex(s)
      local out = ""
      for c in string.gmatch(s, ".") do out = out .. string.format("%02x", string.byte(c)) end
      return out
    end
    local function build(menuId)
      local children = {}
      local ok, err = pcall(Page.build, { children = children, x = 0, y = 0, w = 800, h = 400,
        preferences = world.radio, i18n = nil, requestRebuild = function() end,
        menu = { getCurrentMenuId = function() return menuId end } })
      local texts = {}
      for _, c in ipairs(children) do if c.type == "label" then texts[#texts + 1] = tostring(c.text) end end
      return ok, err, table.concat(texts, " | ")
    end
    local function saveOn(menuId)
      local report = nil
      Page.onSave({ preferences = world.radio, i18n = nil, savePreferences = function() return true end,
        reportSave = function(r) report = r end, menu = { getCurrentMenuId = function() return menuId end } })
      return report
    end

    world.Target.set(MCU_B)
    _G.__olderBuilt, _G.__olderSaved = 0, 0
    local ok, err, text = build("settings_dashboard_model_" .. hex("user/older") .. "_page")
    check(ok, "settings page, older module, B picked: build ran (" .. tostring(err) .. ")")
    check(string.find(text, "Only with this model connected", 1, true) ~= nil, "settings page, older module, B picked: refused (" .. text .. ")")
    check(_G.__olderBuilt == 0, "settings page, older module, B picked: its build not called")
    local report = saveOn("settings_dashboard_model_" .. hex("user/older") .. "_page")
    check(_G.__olderSaved == 0 and report ~= nil and report.ok ~= true, "settings page, older module, B picked: its save refused")
    _G.__olderReloaded = 0
    pcall(Page.onReload, { preferences = world.radio, i18n = nil, requestRebuild = function() end,
      menu = { getCurrentMenuId = function() return "settings_dashboard_model_" .. hex("user/older") .. "_page" end } })
    check(_G.__olderReloaded == 0, "settings page, older module, B picked: its reload not called")

    -- Urban for B through the page's save: the radio's preferences are not written.
    local menuB = "settings_dashboard_model_" .. hex("system/urban") .. "_page"
    build(menuB)
    local radioWrites = 0
    local pageReport = nil
    Page.onSave({ preferences = world.radio, i18n = nil, savePreferences = function() radioWrites = radioWrites + 1 return true end,
      reportSave = function(r) pageReport = r end, menu = { getCurrentMenuId = function() return menuB end } })
    check(radioWrites == 0 and pageReport ~= nil and pageReport.ok == true, "settings page, urban, B picked: saved without the radio's preferences ("
      .. radioWrites .. " radio write(s))")
    -- A save of B that did not reach the card left its edit in B's copy; a Reload shows the file.
    local copyB = world.Target.tableFor(MCU_B)
    local fileValue = world.readStore(world.pathB).dashboard.model_theme_preflight
    copyB.dashboard.model_theme_preflight = "system/rejected"
    -- And a third value in B's file, so only a read of the file can find it.
    local onCard = world.MP.loadByMcuId(MCU_B, true)
    onCard.dashboard.model_theme_preflight = "system/third"
    assert(world.MP.saveByMcuId(MCU_B, onCard))
    fileValue = "system/third"
    world.lastRead = nil
    local reloadOk, reloadErr = pcall(Page.onReload, { preferences = world.radio, i18n = nil, requestRebuild = function() end,
      menu = { getCurrentMenuId = function() return menuB end } })
    check(reloadOk and reloadErr == true, "reload after a rejected save: the reload ran and answered true (" .. tostring(reloadErr) .. ")")
    -- What the theme itself read on the reload, not what this check reads afterwards.
    local seen = world.lastRead and world.lastRead.modelPrefs
    check(type(seen) == "table" and seen.dashboard.model_theme_preflight == fileValue,
      "reload after a rejected save: the theme read B's file again (" .. tostring(seen and seen.dashboard.model_theme_preflight) .. ")")
    -- B's file unreadable between the read and the save: the save says it did not save. The page is drawn again behind
    -- the Reload first, as the tool does: a Save before that is refused without a look at the file.
    build(menuB)
    local goodB = readFile(world.pathB)
    local badB = assert(io.open(world.pathB, "w"))
    badB:write("not a store {")
    badB:close()
    pageReport = nil
    Page.onSave({ preferences = world.radio, i18n = nil, savePreferences = function() return true end,
      reportSave = function(r) pageReport = r end, menu = { getCurrentMenuId = function() return menuB end } })
    check(pageReport ~= nil and pageReport.ok ~= true, "settings page, urban, B unreadable at the save: reported not saved ("
      .. tostring(pageReport and pageReport.message) .. ")")
    local restoreB = assert(io.open(world.pathB, "w"))
    restoreB:write(goodB)
    restoreB:close()
    world.Target.set(MCU_B)

    ok, err, text = build("settings_dashboard_model_" .. hex("system/urban") .. "_page")
    check(ok and string.find(text, "Per-model settings: Bravo", 1, true) ~= nil, "settings page, urban, B picked: opened for Bravo (" .. tostring(err or text) .. ")")

    ok, err = build("settings_dashboard_settings_" .. hex("system/urban") .. "_page")
    check(ok and world.Target.picked() == nil, "settings page: the standard values clear the pick (" .. tostring(err) .. ")")

    -- The Per-Model Settings list clears a pick made elsewhere: it edits no model.
    world.Target.set(MCU_B)
    local Overview = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(OVERVIEW)())
    pcall(Overview.build, { children = {}, x = 0, y = 0, w = 800, h = 400, preferences = world.radio,
      requestRebuild = function() end })
    check(world.Target.picked() == nil, "the list: a pick made elsewhere is cleared")

    -- The older module made while A was connected and B picked (refused), then B connects with the
    -- page open: the module is made again, so what it read at its making is B's.
    -- One page kept while the edited model changes (B picked, then the pick gone with A connected):
    -- the theme's module is made again for A, so it holds A's values and not B's.
    do
      local P2 = mutated(PAGE)()
      world.Target.set(MCU_B)
      local menuU = "settings_dashboard_model_" .. hex("system/urban") .. "_page"
      local function buildP2()
        pcall(P2.build, { children = {}, x = 0, y = 0, w = 800, h = 400, preferences = world.radio,
          requestRebuild = function() end, menu = { getCurrentMenuId = function() return menuU end } })
      end
      buildP2()
      world.Target.clear()
      world.lastRead = nil
      buildP2()
      check(world.lastRead ~= nil and world.lastRead.modelPrefs == world.session.modelPreferences,
        "one page, the edited model changed: the theme's module reads the model edited now")
    end

    -- A fresh page, as the host gives one on every open (it drops the page when it is left).
    Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    world.Target.set(MCU_B)
    local menuOlder = "settings_dashboard_model_" .. hex("user/older") .. "_page"
    _G.__olderFactoryRead = nil
    build(menuOlder)
    check(_G.__olderFactoryRead == MCU_A, "older module refused: made while A was connected (" .. tostring(_G.__olderFactoryRead) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    _G.__olderBuilt = 0
    build(menuOlder)
    check(_G.__olderFactoryRead == MCU_B and _G.__olderBuilt == 1, "older module allowed once B connects: made again for B ("
      .. tostring(_G.__olderFactoryRead) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    world.Target.clear()

    -- The same older module refused for B, then B connects and Reload is the first thing pressed:
    -- the module the file returned is made again, for B.
    Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    world.Target.set(MCU_B)
    build(menuOlder)
    check(_G.__olderFactoryRead == MCU_A, "reload first: the older module was made while A was connected")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    _G.__olderReloaded = 0
    local reloadOk, reloadErr = pcall(Page.onReload, { preferences = world.radio, i18n = nil, requestRebuild = function() end,
      menu = { getCurrentMenuId = function() return menuOlder end } })
    check(reloadOk, "reload first: the reload ran (" .. tostring(reloadErr) .. ")")
    check(_G.__olderFactoryRead == MCU_B, "reload first: the older module made again for B (" .. tostring(_G.__olderFactoryRead) .. ")")
    check(_G.__olderReloaded == 1, "reload first: B's module reloaded once (" .. tostring(_G.__olderReloaded) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    world.Target.clear()

    -- The same older module refused for B, and the build stopped before the page recorded it (as at
    -- the instruction limit); B connects: the module is made again for B, not taken from the cache.
    Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    world.Target.set(MCU_B)
    build(menuOlder)
    for i = 1, 200 do
      local name, value = debug.getupvalue(Page.build, i)
      if not name then break end
      if name == "ui" then value.activeModule, value.activeRefused = nil, nil end
    end
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    build(menuOlder)
    check(_G.__olderFactoryRead == MCU_B, "stopped before recorded: the older module made again for B (" .. tostring(_G.__olderFactoryRead) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    world.Target.clear()

    -- B picked and not connected, a value edited on Urban's page; B connects before the Save: the
    -- edit is saved into B's file (the module holding it is kept, it edits through the edit target).
    Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    world.Target.set(MCU_B)
    local urbanChildren = {}
    pcall(Page.build, { children = urbanChildren, x = 0, y = 0, w = 800, h = 400, preferences = world.radio,
      requestRebuild = function() end, menu = { getCurrentMenuId = function() return menuB end } })
    local before = world.readStore(world.pathB).dashboard
    local beforeKeys = themeKeys(before, "urban")
    check(editOne(urbanChildren), "connect before Save: a field edited on Urban")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    local connectReport = saveOn(menuB)
    -- Exactly the edited setting moved, under its own key, and nothing else of Urban's.
    local after = world.readStore(world.pathB).dashboard
    local stored = after[URBAN_EDITED]
    after[URBAN_EDITED] = before[URBAN_EDITED]
    check(connectReport ~= nil and connectReport.ok == true and stored == "0%" and themeKeys(after, "urban") == beforeKeys,
      "connect before Save: the edited setting and no other reached B's file (" .. tostring(stored) .. "; "
      .. tostring(connectReport and connectReport.message) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    world.Target.clear()

    -- B picked and connected, the same model before and after: a Reload runs the theme's file again,
    -- so a module that read its values when its file ran reads them afresh.
    Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    world.Target.set(MCU_B)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    local builtOk = build(menuOlder)
    local runsBefore = _G.__olderRuns or 0
    _G.__olderReloaded = 0
    local sameOk, sameResult = pcall(Page.onReload, { preferences = world.radio, i18n = nil, requestRebuild = function() end,
      menu = { getCurrentMenuId = function() return menuOlder end } })
    check(builtOk and sameOk and sameResult == true, "reload, same model: built and reloaded (" .. tostring(sameResult) .. ")")
    check((_G.__olderRuns or 0) == runsBefore + 1 and _G.__olderReloaded == 1, "reload, same model: the file run again and its reload called once ("
      .. tostring((_G.__olderRuns or 0) - runsBefore) .. " run(s), " .. tostring(_G.__olderReloaded) .. " reload(s))")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    world.Target.clear()

    -- B picked, Default's Info bar page, a choice changed; B's file cannot be read at the Save nor when the page
    -- is drawn again, and then it can: the change is still there, and the next Save stores it.
    do
      world.themes[#world.themes + 1] = { id = 3, path = "system/default", name = "Default", source = "system", folder = "default",
        configurePath = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/default/configure.lua", pages = { { id = "bar", title = "Info bar" } } }
      local menuBar = "settings_dashboard_model_" .. hex("system/default") .. "_bar_page"
      local function drawBar()
        local children = {}
        local ok, err = pcall(Page.build, { children = children, x = 0, y = 0, w = 800, h = 400, preferences = world.radio, i18n = nil,
          requestRebuild = function() end, menu = { getCurrentMenuId = function() return menuBar end } })
        check(ok, "Info bar: drawn (" .. tostring(err) .. ")")
        for _, c in ipairs(children) do if c.type == "choice" then return c end end
        return nil
      end
      Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
      world.Target.set(MCU_B)
      local side = drawBar()
      check(side ~= nil, "Info bar: a choice to change (instrument)")
      if side then
        local was = side.get()
        local want = was == 1 and 2 or 1
        side.set(want)
        local good = readFile(world.pathB)
        local function put(text) local h = assert(io.open(world.pathB, "w")) h:write(text) h:close() end
        put("not a store {")
        local refused = saveOn(menuBar)
        check(refused ~= nil and refused.ok ~= true and drawBar() == nil, "Info bar, file unreadable: the Save is refused, no field drawn")
        put(good)
        refused = saveOn(menuBar)
        check(refused ~= nil and refused.ok ~= true and string.find(tostring(refused.message), "not on the page", 1, true) ~= nil,
          "Info bar, readable again and not drawn: nothing saved, and the model is not said to have changed (" .. tostring(refused and refused.message) .. ")")
        side = drawBar()
        check(side ~= nil and side.get() == want, "Info bar, file readable again: the change is still on the page")
        local report = saveOn(menuBar)
        Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
        world.Target.set(MCU_B)
        side = drawBar()
        check(report ~= nil and report.ok == true and side ~= nil and side.get() == want, "Info bar: the next Save stores it ("
          .. tostring(report and report.message) .. ")")
      end
      world.Target.clear()
      world.themes[#world.themes] = nil
    end

    -- A picked and connected, its Urban page open, and A's link drops with a change unsaved: the page
    -- stays open, keeps the change and saves it into A's file without a reload; a change made in the
    -- gap is saved after A is back; and with B's board connected instead, the page still names and
    -- saves A, and B's file and table are not touched.
    for _, back in ipairs({ "A", "B" }) do
      local tag = "A's link drops, then " .. back .. " connects: "
      Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
      local pathA = world.MP.buildPath(MCU_A)
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
      world.session.isConnected = true
      world.Target.set(MCU_A)
      local rebuilds = 0
      local function draw()
        local children, texts = {}, {}
        local drawn, why = pcall(Page.build, { children = children, x = 0, y = 0, w = 800, h = 400, preferences = world.radio,
          i18n = nil, requestRebuild = function() rebuilds = rebuilds + 1 end,
          menu = { getCurrentMenuId = function() return menuB end } })
        for _, c in ipairs(children) do if c.type == "label" then texts[#texts + 1] = tostring(c.text) end end
        check(drawn, tag .. "the page was drawn (" .. tostring(why) .. ")")
        return children, table.concat(texts, " | ")
      end
      -- Whether the edited setting, under its own key, is what the field showed and Urban's only change.
      local function holds(before, after, shownAt)
        local b4, af = split(before), split(after)
        local value = af[URBAN_EDITED]
        b4[URBAN_EDITED], af[URBAN_EDITED] = nil, nil
        return value == (shownAt - 1) .. "%" and same(b4, af), tostring(value)
      end
      local function field(children)
        local f
        for _, c in ipairs(children) do
          if type(c) == "table" and c.type == "numberEdit" and type(c.set) == "function" then f = c end
        end
        return f
      end
      local children, shown = draw()
      check(Page.handlesDisconnect == true and string.find(shown, "(connected)", 1, true) ~= nil, tag .. "held and shown connected before")
      check(editOne(children), tag .. "a field edited")
      local edit1 = field(children) and field(children).get()
      local bFile = readFile(world.pathB)
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
      Page.wakeup()
      check(rebuilds > 0, tag .. "drawn again when the link drops")
      children, shown = draw()
      check(Page.handlesDisconnect == true, tag .. "held with A's id gone")
      world.session.isConnected = false
      children, shown = draw()
      check(Page.handlesDisconnect == true and string.find(shown, "Per-model settings:", 1, true) ~= nil
        and string.find(shown, "(connected)", 1, true) == nil, tag .. "held, the bar not saying connected (" .. shown .. ")")
      check(field(children) ~= nil and field(children).get() == edit1, tag .. "the unsaved value kept")
      local keys0, req0 = themeKeys(world.readStore(pathA).dashboard, "urban"), readFile(world.MP.reloadRequestPath(MCU_A))
      local inGap = saveOn(menuB)
      local keys1 = themeKeys(world.readStore(pathA).dashboard, "urban")
      local right, what = holds(keys0, keys1, edit1)
      check(inGap ~= nil and inGap.ok == true and right, tag .. "the edited value saved in the gap into A's file ("
        .. tostring(inGap and inGap.message) .. ", " .. what .. ", shown " .. tostring(edit1) .. ")")
      check(readFile(world.MP.reloadRequestPath(MCU_A)) == req0, tag .. "no reload asked for in the gap")
      -- A second change, still in the gap, then a board connects.
      children = draw()
      check(editOne(children), tag .. "a field edited in the gap")
      local edit2 = field(children).get()
      -- The file cannot be read at a Save and can again at the next one: said, then saved.
      local goodA = readFile(pathA)
      local function putA(text) local f = assert(io.open(pathA, "w")) f:write(text) f:close() end
      putA("not a store {")
      local unread = saveOn(menuB)
      check(unread ~= nil and unread.ok ~= true and readFile(pathA) == "not a store {", tag .. "a Save that cannot read the file writes nothing")
      -- The host draws the page again after the message, with the file still unreadable and once it is not.
      if back == "B" then draw() end
      putA(goodA)
      children = draw()
      check(field(children) ~= nil and field(children).get() == edit2, tag .. "the change is kept through the failed read")
      local again = saveOn(menuB)
      check(again ~= nil and again.ok == true and holds(keys1, themeKeys(world.readStore(pathA).dashboard, "urban"), edit2),
        tag .. "the next Save reads it and goes through (" .. tostring(again and again.message) .. ")")
      -- And a change that is not saved when the board connects.
      children = draw()
      check(editOne(children), tag .. "another field edited in the gap")
      local saved2 = edit2
      edit2 = field(children).get()
      check(edit2 ~= saved2, tag .. "and different from the one saved (instrument)")
      local id = back == "A" and MCU_A or MCU_B
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = id, world.MP.loadByMcuId(id, true)
      world.session.isConnected = true
      Page.wakeup()
      children, shown = draw()
      check(field(children).get() == edit2, tag .. "the change from the gap kept")
      check(string.find(shown, "Per-model settings: Alpha", 1, true) ~= nil
        and (string.find(shown, "(connected)", 1, true) ~= nil) == (back == "A"), tag .. "the bar names A, connected only when it is (" .. shown .. ")")
      local bKeys = themeKeys(world.MP.loadByMcuId(MCU_B, true).dashboard, "urban")
      local bTable = back == "B" and copy(world.session.modelPreferences) or nil
      local after = saveOn(menuB)
      right, what = holds(keys1, themeKeys(world.readStore(pathA).dashboard, "urban"), edit2)
      check(after ~= nil and after.ok == true and right, tag .. "the value from the gap saved into A's file ("
        .. tostring(after and after.message) .. ", " .. what .. ", shown " .. tostring(edit2) .. ")")
      if back == "A" then
        check(themeKeys(world.session.modelPreferences.dashboard, "urban") == themeKeys(world.readStore(pathA).dashboard, "urban"),
          tag .. "A's table holds what its file holds")
      end
      check(readFile(world.pathB) == bFile and themeKeys(world.MP.loadByMcuId(MCU_B, true).dashboard, "urban") == bKeys,
        tag .. "B's file untouched")
      if back == "B" then
        check(same(world.session.modelPreferences, bTable), tag .. "B's table untouched")
      end
      world.Target.clear()
    end

    -- A theme of the pilot's own that edits only the connected model: in the gap its page says so and
    -- saves nothing, and once A is back the same module, with what was changed on it, is shown again.
    do
      Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
      world.Target.set(MCU_A)
      build(menuOlder)
      local runs = _G.__olderRuns or 0
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
      local _, _, gapText = build(menuOlder)
      check(Page.handlesDisconnect == true and string.find(gapText, "Only with this model connected", 1, true) ~= nil,
        "older module, A's link drops: held, and the page says it needs A (" .. gapText .. ")")
      _G.__olderSaved = 0
      local gapReport = saveOn(menuOlder)
      check(_G.__olderSaved == 0 and gapReport ~= nil and gapReport.ok ~= true, "older module, A's link drops: its save refused")
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
      build(menuOlder)
      check((_G.__olderRuns or 0) == runs, "older module, A back: the module with its changes kept")
      -- The same with A's file unreadable in the gap: the page then stands on no model, and what was
      -- made for that is dropped, not the module that holds A's changes.
      for _, other in ipairs({ false, true }) do
        local tag = "older module" .. (other and ", another theme opened meanwhile, " or ", ")
        local pathA = world.MP.buildPath(MCU_A)
        local good = readFile(pathA)
        local bad = assert(io.open(pathA, "w"))
        bad:write("not a store {")
        bad:close()
        local shownBefore = _G.__olderShown
        world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
        -- Another theme's page in between: this one is then made anew for no model, and refused.
        if other then build(menuB) end
        local gapOk, gapErr, text2 = build(menuOlder)
        check(gapOk and string.find(text2, "Connect the flight controller to save this model's settings", 1, true) ~= nil
          and _G.__olderShown == shownBefore, tag .. "A's file unreadable in the gap: nothing to edit, and said (" .. tostring(gapErr or text2) .. ")")
        local fix = assert(io.open(pathA, "w"))
        fix:write(good)
        fix:close()
        local inBetween = _G.__olderRuns or 0
        world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
        _G.__olderShown = nil
        local backOk, backErr = build(menuOlder)
        check(backOk and (_G.__olderRuns or 0) == inBetween and _G.__olderShown ~= nil and _G.__olderShown == shownBefore,
          tag .. "A's file unreadable in the gap, A back: A's module is shown again, not made anew (" .. tostring(backErr or _G.__olderShown) .. ")")
      end
      world.Target.clear()
    end

    -- Nothing picked, the older module drawn for A in the model scope; B connects before the Save:
    -- the page drew A's values, so nothing is saved and the pilot is told. Drawn again, the Save
    -- reaches the module made for B and no other.
    Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE)())
    build(menuOlder)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    _G.__olderSaved, _G.__olderSavedBy = 0, nil
    local swapReport = saveOn(menuOlder)
    check(_G.__olderSaved == 0 and swapReport ~= nil and swapReport.ok ~= true
        and string.find(tostring(swapReport.message), "The model edited here changed", 1, true) ~= nil,
      "board swapped before Save: nothing saved, said (" .. tostring(swapReport and swapReport.message) .. ")")
    build(menuOlder)
    saveOn(menuOlder)
    check(_G.__olderSaved == 1 and _G.__olderSavedBy == MCU_B, "board swapped, drawn again: the Save reaches B's module ("
      .. tostring(_G.__olderSavedBy) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)

    _G.__olderBuilt = 0
    ok, err, text = build("settings_dashboard_model_" .. hex("user/older") .. "_page")
    check(ok and _G.__olderBuilt == 1, "settings page, older module, nothing picked: opened for the connected model as before (" .. tostring(err or text) .. ")")
  end
end

if selfTest then
  local MUTATIONS = {
    { name = "a Reload keeps a picked model's copy", file = PAGE,
      '    editTarget().forget()\n', '' },
    { name = "the settings page saves values drawn for another model", file = PAGE,
      'if type(module) == "table" and ui.builtKey ~= drawnKey() then', 'if false then' },
    { name = "a Reload keeps the modules the theme files returned", file = PAGE,
      '    for key in pairs(loadedThemeConfigs) do loadedThemeConfigs[key] = nil end\n', '' },
    { name = "the picked model read through the session",
      'if not reason then return id, prefs, false end', 'if not reason then return live, livePrefs, true end' },
    { name = "another board saved with the reload signal",
      'local ok, err = target.store:save(target.path, prefs)', 'local ok, err = MP.saveByMcuId(id, prefs)' },
    { name = "the picked file read and saved with one section declared",
      'local store = CS.new({ name = "model preferences", schema = P.MODEL_SCHEMA })',
      'local store = CS.new({ name = "model preferences", schema = { craft = P.MODEL_SCHEMA.craft } })' },
    { name = "the table handed out for another model than read for",
      'if id == nil or id ~= readFor then return nil end', 'if id == nil then return nil end' },
    { name = "the copy read at the pick written back after its board was connected",
      '    prefs = readPicked(s.dashboardEditTarget)\n', '' },
    { name = "a board identifying saved with the reload signal twice",
      '    P.bumpReloadCounter(P.getUserRoot(id))\n', '    P.bumpReloadCounter(P.getUserRoot(id))\n    P.bumpReloadCounter(P.getUserRoot(id))\n' },
    { name = "a read stopped at the limit taken for an unreadable store",
      '      error(err, 0)\n', '' },
    { name = "an unreadable picked store still answered as a model",
      '    if target.prefs == nil then return nil, nil end\n', '    if target.prefs == nil then return target.mcuId, nil, false end\n' },
    { name = "the settings page keeps a refused module once it is allowed", file = PAGE,
      'if refusedBefore and type(ui.activeModule) == "table" and not editRefused(ui.activeModule) then', 'if false then' },
    { name = "a table module made while the picked model was offline kept once it connects", file = PAGE,
      'if connectedNow == true and madeOffline[cacheKey] and', 'if false and' },
    -- (A mark set after the load instead cannot be told apart here: no check stops the build between
    -- the cache insertion and the mark, so the mark is set before the load in the page.)
    { name = "the offline mark never set", file = PAGE,
      '  if loadedThemeConfigs[cacheKey] == nil then madeOffline[cacheKey] = (connectedNow == false) or nil end\n  local loaded, loadErr = loadThemeConfig(theme.configurePath, scope, edited)\n',
      '  local loaded, loadErr = loadThemeConfig(theme.configurePath, scope, edited)\n  if loaded ~= nil and false then madeOffline[cacheKey] = true end\n' },
    { name = "a failed read stays latched after the board connected",
      '      target.unreadable = nil\n', '' },
    { name = "the settings page keeps one module copy for every model", file = PAGE,
      'local cacheKey = configurePath .. "|" .. tostring(scope) .. "|" .. tostring(edited)', 'local cacheKey = configurePath .. "|" .. tostring(scope)' },
    { name = "a save with no model left reported as done",
      '    if readFor ~= nil then', '    if false then' },
    { name = "a store found only in the former format picked",
      '{ recover = false, legacy = false, messages = {} }', '{ recover = false, messages = {} }' },
    { name = "a failed save's copy kept", 'target.prefs, target.store = nil, nil\n    log("error"', 'log("error"' },
    { name = "a failed read not tried again by the Save", 'if picked and picked.mcuId == readFor then picked.unreadable = nil end', '' },
    { name = "a failed read not tried again by the theme settings page", file = PAGE,
      'if pickOnSession() and editTarget().current() == nil then editTarget().forget() end', '' },
    { name = "the theme's module made anew after a failed read", file = PAGE,
      'if edited == nil and scope == "model" and pickOnSession() and ui.activeModule ~= nil', 'if false and ui.activeModule ~= nil' },
    { name = "a failed read not tried again by the page's build", file = PAGE, '  ensureDeps()\n  retryFailedRead()\n  ui.builtKey = nil', '  ensureDeps()\n  ui.builtKey = nil' },
    { name = "a page not drawn said to be another model's", file = PAGE, 'return false, ui.builtKey == nil', 'return false, false' },
    { name = "a failed read tried again for any model", 'if picked and picked.mcuId == readFor then', 'if picked then' },
    { name = "a board identifying saved without the reload signal",
      'if connected == id and type(P.bumpReloadCounter) == "function" then', 'if false then' },
    { name = "the settings page writes the radio's preferences for a picked model", file = PAGE,
      'ctx = setmetatable({ savePreferences = function() return true end }, { __index = ctx })', '' },
    { name = "the settings page reloads a refused module", file = PAGE,
      'type(module.onReload) == "function" and not editRefused(module)\n', 'type(module.onReload) == "function"\n' },
    { name = "a save for another model than read for",
      'if readFor ~= id then', 'if false then' },
    { name = "the settings page opens an older module for a picked model", file = PAGE,
      'if ui.activeScope ~= "model" or type(module) ~= "table" or module.offlineEdit == true then return false end',
      'do return false end' },
    { name = "the module kept for the model dropped with the refused one", file = PAGE,
      'if type(kept) ~= "table" or kept == ui.activeModule or madeOffline[key] then loadedThemeConfigs[key] = nil end', 'loadedThemeConfigs[key] = nil' },
    { name = "the settings page not held for the connected model", file = PAGE,
      '    M.handlesDisconnect = true\n', '    M.handlesDisconnect = (connected == false) or nil\n' },
    { name = "the settings page leaves with a lost link", file = PAGE,
      '    M.handlesDisconnect = true\n', '    M.handlesDisconnect = connected == true or nil\n' },
    { name = "the list keeps a pick made elsewhere", file = OVERVIEW,
      '    -- The list edits no model: a model picked before is not edited any more.\n    EditTarget.clear()\n', '' },
    { name = "the settings page keeps a pick on the standard values", file = PAGE,
      'if scope ~= "model" and pickOnSession() then editTarget().clear() end', '' },
    { name = "a save cut off finished without its board",
      '{ recover = false, legacy = false, messages = {} }', '{ legacy = false, messages = {} }' },
    { name = "an unreadable store picked",
      'if type(info) ~= "table" or not info.found or info.error or type(prefs) ~= "table" then', 'if false then' },
  }
  -- The code as it is first: a check that fails without any change would count every change as caught.
  local clean, cleanErr = pcall(run)
  if not clean or failures > 0 then
    Stubs.releaseCard()
    print(string.format("FAIL self-test: %d of %d checks fail without a change%s", failures, checks, clean and "" or (" (raised: " .. tostring(cleanErr) .. ")")))
    os.exit(1)
  end
  local bad = 0
  for _, m in ipairs(MUTATIONS) do
    mutation = { m[1], m[2], file = m.file or TARGET }
    failures, checks = 0, 0
    -- Loaded once by itself first: a change that does not apply or compile is no catch, whatever check
    -- fails after it, since the code under test may swallow that error.
    local applies, setupErr = pcall(mutated, mutation.file)
    local ok, err = true, nil
    mutation.handedOut = nil
    if applies then ok, err = pcall(run) end
    if applies and not mutation.handedOut then applies, setupErr = false, "the changed source was never loaded" end
    print(string.format("self-test %s: %d of %d checks fail%s", m.name, failures, checks, ok and "" or (" (raised: " .. tostring(err) .. ")")))
    -- Caught is a check that failed. A raise alone is not: the change may not compile or apply.
    if not applies then print("  not set up: " .. tostring(setupErr)) end
    if not applies or failures == 0 then bad = bad + 1 end
  end
  Stubs.releaseCard()
  if bad > 0 then
    print("FAIL self-test: " .. bad .. " mutation(s) passed every check")
    os.exit(1)
  end
  os.exit(0)
end

local ran, runErr = pcall(run)
Stubs.releaseCard()
if not ran then error(runErr, 0) end
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
