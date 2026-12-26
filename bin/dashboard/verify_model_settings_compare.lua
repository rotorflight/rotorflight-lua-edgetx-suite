-- The dashboard's pass behind a save of a model's settings, with three large themes on that model (162 lines in its file): it
-- compares the settings it draws with the ones it had, and that must not bring the pass over the radio's instruction limit.
-- And what the comparison answers: a theme is built again where a value, a key more or a key less differs, and not for the
-- same content in another table. On the real dashboard, tool and card. Offline, from the repository root:
--   lua5.3 bin/dashboard/verify_model_settings_compare.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("settings of a model compared")
local LIMIT, THEME_SETTINGS = 20000, 146

-- The settings as the card gives them, in the session.
local function fromCard(change)
  local MP, session = _G.rfsuite.require("lib/model_preferences.lua"), _G.rfsuite.session
  local prefs = MP.loadByMcuId(session.mcu_id, true) or session.modelPreferences
  prefs.dashboard = prefs.dashboard or {}
  change(prefs.dashboard)
  prefs.modelStoreMissing = nil
  assert(MP.saveByMcuId(session.mcu_id, prefs))
  local fresh, path = MP.loadByMcuId(session.mcu_id, true)
  fresh.modelStoreRead = true
  Msp().setModelPreferences(fresh, path)
  return path
end
local function manySettings(dashboard)
  for i = 1, THEME_SETTINGS do dashboard["cfg_grid_setting_number_" .. i] = i * 10 end
end

-- The dearest pass, every instruction of the suite's own files.
local function dearest(passes)
  local worst = 0
  for _ = 1, passes do
    local spent = 0
    debug.sethook(function()
      local file = debug.getinfo(2, "S").source
      if string.find(file, "src/rfsuite/", 1, true) then spent = spent + 1 end
    end, "", 1)
    run(1)
    debug.sethook()
    worst = math.max(worst, spent)
  end
  return worst
end

do
  newWorld()
  local path = fromCard(manySettings)
  local file = assert(_G.io.open(path, "r"))
  local lines = select(2, string.gsub(_G.io.read(file, 1000000), "\n", ""))
  _G.io.close(file)
  check(lines >= 162, "the model's file is as long as with three large themes (control)", lines)
  reopenPage("setup_power_preferences_page", true)
  w.state.landingMenuId = nil
  run(60)
  local ui = find(w.page.onSave, "ui")
  ui.config.esc_current_limit, ui.dirty = 77, true
  save()
  run(2)
  w.left = true -- fullscreen left behind the press: the tool closes, the dashboard draws again
  local worst = dearest(60)
  check(not pageOpen(), "the tool is closed (control)")
  local stored = _G.rfsuite.require("lib/model_preferences.lua").loadByMcuId(_G.rfsuite.session.mcu_id, true)
  check(stored.battery.esc_current_limit == 77, "the save is on the card (control)", stored.battery.esc_current_limit)
  check(worst < LIMIT, "no pass behind it comes over the limit", worst)
end

do
  newWorld()
  fromCard(manySettings)
  w.full = true
  run(80)
  local widget, times = w.widget, 0
  -- A theme that is built again starts from a page that is not built.
  local function builds(change)
    fromCard(change)
    times = 0
    for _ = 1, 40 do
      widget.built = widget.built and "seen"
      run(1)
      if widget.built ~= "seen" then times = times + 1 end
    end
    return times > 0
  end
  run(20)
  check(not builds(function() end), "the same content in another table: nothing is built again", times)
  check(builds(function(d) d.cfg_grid_setting_number_7 = 71 end), "one value differs: built again")
  check(builds(function(d) d.cfg_grid_setting_more = 1 end), "one key more: built again")
  check(builds(function(d) d.cfg_grid_setting_more = nil end), "one key less: built again")
  check(not builds(function() end), "and then not any more", times)
end
finish()
