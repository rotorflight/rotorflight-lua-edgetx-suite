local function definePage(path)
  return {
    pagePath = path .. "/page.lua",
    iconPath = path .. "/icon.png"
  }
end

local entries = {
  settings_general_page = definePage("settings/general"),
  developer_msp_speed_page = definePage("developer/msp_speed"),
  developer_api_tester_page = definePage("developer/api_tester"),
  developer_settings_page = definePage("developer/developer_settings"),
  developer_msp_experiments_page = definePage("developer/msp_experiments"),
  --settings_shortcuts_page = definePage("settings/shortcuts"),
  settings_dashboard_theme_page = definePage("settings/dashboard/theme"),
  settings_dashboard_settings_page = definePage("settings/dashboard/settings"),
  settings_dashboard_overrides_page = definePage("settings/dashboard/overrides"),
  settings_dashboard_inflight_page = definePage("settings/dashboard/inflight"),
  settings_dashboard_quick_menu_page = definePage("settings/dashboard/quick_menu"),
  settings_dashboard_keys_page = definePage("settings/dashboard/keys"),
  settings_dashboard_standby_page = definePage("settings/dashboard/standby"),
  --settings_activelook_page = definePage("settings/activelook"),
  settings_localization_page = definePage("settings/localization"),
  settings_audio_page = definePage("settings/audio"),
  settings_audio_events_page = definePage("settings/audio/events"),
  settings_audio_events_connect_page = definePage("settings/audio/events/connect"),
  settings_audio_events_arming_page = definePage("settings/audio/events/arming"),
  settings_audio_events_governor_page = definePage("settings/audio/events/governor"),
  settings_audio_events_voltage_page = definePage("settings/audio/events/voltage"),
  settings_audio_events_profiles_page = definePage("settings/audio/events/profiles"),
  settings_audio_events_esc_page = definePage("settings/audio/events/esc"),
  settings_audio_events_adjustment_page = definePage("settings/audio/events/adjustment"),
  settings_audio_events_fuel_page = definePage("settings/audio/events/fuel"),
  settings_audio_events_link_page = definePage("settings/audio/events/link"),
  settings_audio_events_rescue_page = definePage("settings/audio/events/rescue"),
  settings_audio_volume_page = definePage("settings/audio/volume"),
  helicopter_setup_page = definePage("helicopter_setup"),
  alerts_setup_page = definePage("alerts_setup"),
  alerts_setup_step_01_page = definePage("alerts_setup"),
  alerts_setup_step_02_page = definePage("alerts_setup"),
  alerts_setup_step_03_page = definePage("alerts_setup"),
  alerts_setup_step_04_page = definePage("alerts_setup"),
  alerts_setup_step_05_page = definePage("alerts_setup"),
  helicopter_setup_step_01_page = definePage("helicopter_setup"),
  helicopter_setup_step_02_page = definePage("helicopter_setup"),
  helicopter_setup_step_03_page = definePage("helicopter_setup"),
  helicopter_setup_step_04_page = definePage("helicopter_setup"),
  helicopter_setup_step_05_page = definePage("helicopter_setup"),
  helicopter_setup_step_06_page = definePage("helicopter_setup"),
  helicopter_setup_step_07_page = definePage("helicopter_setup"),
  helicopter_setup_step_08_page = definePage("helicopter_setup"),
  helicopter_setup_step_09_page = definePage("helicopter_setup"),
  helicopter_setup_step_10_page = definePage("helicopter_setup"),
  helicopter_setup_step_11_page = definePage("helicopter_setup"),
  helicopter_setup_step_12_page = definePage("helicopter_setup"),
  helicopter_setup_step_13_page = definePage("helicopter_setup"),
  helicopter_setup_step_14_page = definePage("helicopter_setup"),
  helicopter_setup_step_15_page = definePage("helicopter_setup"),
  helicopter_setup_step_16_page = definePage("helicopter_setup"),
  helicopter_setup_step_17_page = definePage("helicopter_setup"),
  helicopter_setup_step_18_page = definePage("helicopter_setup"),
  helicopter_setup_step_19_page = definePage("helicopter_setup"),
  helicopter_setup_history_page = definePage("helicopter_setup"),
  setup_configuration_page = definePage("setup/configuration"),
  setup_radio_config_page = definePage("setup/radio_config"),
  setup_model_page = definePage("setup/model"),
  setup_power_battery_page = definePage("setup/power/battery"),
  setup_power_alerts_page = definePage("setup/power/alerts"),
  setup_power_sources_page = definePage("setup/power/sources"),
  setup_power_smartfuel_page = definePage("setup/power/smartfuel"),
  setup_power_preferences_page = definePage("setup/power/preferences"),
  flight_tuning_pids_page = definePage("flight_tuning/pids"),
  flight_tuning_rates_page = definePage("flight_tuning/rates"),
  flight_tuning_tune_advisor_page = definePage("flight_tuning/tune_advisor"),
  flight_tuning_advanced_rescue_page = definePage("flight_tuning/advanced/rescue"),
  flight_tuning_advanced_tail_rotor_page = definePage("flight_tuning/advanced/tail_rotor"),
  flight_tuning_advanced_main_rotor_page = definePage("flight_tuning/advanced/main_rotor"),
  flight_tuning_advanced_filters_page = definePage("flight_tuning/advanced/filters"),
  flight_tuning_advanced_pid_controller_page = definePage("flight_tuning/advanced/pid_controller"),
  flight_tuning_advanced_pid_bandwidth_page = definePage("flight_tuning/advanced/pid_bandwidth"),
  flight_tuning_advanced_autolevel_page = definePage("flight_tuning/advanced/autolevel"),
  flight_tuning_advanced_rates_advanced_advanced_page = definePage("flight_tuning/advanced/rates_advanced/advanced"),
  flight_tuning_advanced_rates_advanced_cyclic_behaviour_page = definePage("flight_tuning/advanced/rates_advanced/cyclic_behaviour"),
  flight_tuning_advanced_rates_advanced_table_page = definePage("flight_tuning/advanced/rates_advanced/table"),
  flight_tuning_governor_page = definePage("flight_tuning/governor"),
  setup_telemetry_page = definePage("setup/telemetry"),
  setup_accelerometer_page = definePage("setup/accelerometer"),
  setup_alignment_page = definePage("setup/alignment"),
  setup_ports_page = definePage("setup/ports"),
  setup_gps_page = definePage("setup/gps"),
  setup_mixer_swash_page = definePage("setup/mixer/swash"),
  setup_mixer_swashgeometry_page = definePage("setup/mixer/swashgeometry"),
  setup_mixer_tail_page = definePage("setup/mixer/tail"),
  setup_mixer_trims_page = definePage("setup/mixer/trims"),
  setup_servos_pwm_page = definePage("setup/servos/pwm"),
  setup_servos_bus_page = definePage("setup/servos/bus"),
  setup_controls_modes_page = definePage("setup/controls/modes"),
  setup_controls_adjustments_page = definePage("setup/controls/adjustments"),
  setup_controls_failsafe_page = definePage("setup/controls/failsafe"),
  setup_controls_beepers_page = definePage("setup/controls/beepers"),
  setup_controls_beepers_configuration_page = definePage("setup/controls/beepers/configuration"),
  setup_controls_beepers_dshot_page = definePage("setup/controls/beepers/dshot"),
  setup_controls_blackbox_page = definePage("setup/controls/blackbox"),
  setup_controls_blackbox_configuration_page = definePage("setup/controls/blackbox/configuration"),
  setup_controls_blackbox_logging_page = definePage("setup/controls/blackbox/logging"),
  setup_controls_blackbox_status_page = definePage("setup/controls/blackbox/status"),
  setup_controls_stats_page = definePage("setup/controls/stats"),
  setup_esc_motors_throttle_page = definePage("setup/esc_motors/throttle"),
  setup_esc_motors_telemetry_page = definePage("setup/esc_motors/telemetry"),
  setup_esc_motors_rpm_page = definePage("setup/esc_motors/rpm"),
  setup_esc_motors_motor_override_page = definePage("setup/esc_motors/motor_override"),
  setup_esc_motors_srxl2_page = definePage("setup/esc_motors/srxl2"),
  setup_esc_motors_esc_tools_page = definePage("setup/esc_motors/esc_tools"),
  setup_esc_motors_esc_tools_am32_page = definePage("setup/esc_motors/esc_tools/escmfg/am32"),
  setup_esc_motors_esc_tools_blheli_s_page = definePage("setup/esc_motors/esc_tools/escmfg/blheli_s"),
  setup_esc_motors_esc_tools_bluejay_page = definePage("setup/esc_motors/esc_tools/escmfg/bluejay"),
  setup_esc_motors_esc_tools_flrtr_page = definePage("setup/esc_motors/esc_tools/escmfg/flrtr"),
  -- The AM32 page: a Goosky ESC runs AM32 firmware. Only the tile and the title differ.
  setup_esc_motors_esc_tools_goosky_page = definePage("setup/esc_motors/esc_tools/escmfg/am32"),
  setup_esc_motors_esc_tools_hw5_page = definePage("setup/esc_motors/esc_tools/escmfg/hw5"),
  setup_esc_motors_esc_tools_omp_page = definePage("setup/esc_motors/esc_tools/escmfg/omp"),
  setup_esc_motors_esc_tools_scorp_page = definePage("setup/esc_motors/esc_tools/escmfg/scorp"),
  setup_esc_motors_esc_tools_xdfly_page = definePage("setup/esc_motors/esc_tools/escmfg/xdfly"),
  setup_esc_motors_esc_tools_yge_page = definePage("setup/esc_motors/esc_tools/escmfg/yge"),
  setup_esc_motors_esc_tools_ztw_page = definePage("setup/esc_motors/esc_tools/escmfg/ztw"),
  setup_esc_motors_esc_tool_run_page = definePage("setup/esc_motors/esc_tools/run"),
  setup_governor_general_page = definePage("setup/governor/general"),
  setup_governor_time_page = definePage("setup/governor/time"),
  setup_governor_filters_page = definePage("setup/governor/filters"),
  setup_governor_curves_page = definePage("setup/governor/curves"),
  tools_select_profile_page = definePage("tools/select_profile"),
  tools_copy_profiles_page = definePage("tools/copy_profiles"),
  tools_flight_log_page = definePage("tools/flight_log"),
  -- Disabled for now since the FBL Sensor page is not fully implemented and we don't want users to get confused by a page that doesn't work yet. Will re-enable once the page is ready to be used.
  -- diagnostics_fblsensors_page = definePage("tools/diagnostics/fblsensors"),
  diagnostics_fblstatus_page = definePage("tools/diagnostics/fblstatus"),
  diagnostics_rfstatus_page = definePage("tools/diagnostics/rfstatus"),
  diagnostics_elrs_link_page = definePage("tools/diagnostics/elrs_link"),
  diagnostics_validate_sensors_page = definePage("tools/diagnostics/validate_sensors"),
  diagnostics_smartfuel_page = definePage("tools/diagnostics/smartfuel"),
  diagnostics_crsf_sensors_page = definePage("tools/diagnostics/crsf_sensors"),
  diagnostics_system_status_page = definePage("tools/diagnostics/system_status"),
  diagnostics_session_logs_page = definePage("tools/diagnostics/session_logs"),
  diagnostics_info_page = definePage("tools/diagnostics/info"),
  logs_page = definePage("logs")
}

local registry = {}
local loadedByMenuId = {}
local loadedByPagePath = {}
local iconByMenuId = {}
local pagePathByMenuId = {}
local cacheOrder = {}
local failedByMenuId = {}
local MAX_CACHED_PAGE_MODULES = 2
local closePageModule

-- Runs a page file and returns what it returns, or false and the message when the file cannot
-- be loaded -- a card that cannot be read, a missing file, no memory left -- or its top level
-- raises.
-- A stop at the radio's instruction limit is no fault of the file. In the tool opened from the dashboard it is raised once in a
-- widget call, this pcall takes it, and the rest of the call runs on without a limit: so the file is run again at once. Taken for
-- a broken file, it left the page a failure screen until the pilot had left it.
local function runPageFile(fullPath)
  local chunk, err = loadScript(fullPath, "t")
  if not chunk then
    return false, err
  end
  local ok, module = pcall(chunk)
  if not ok and type(module) == "string" and string.find(module, "CPU limit", 1, true) then
    local Log = _G.rfsuite.require("lib/log.lua")
    if Log then pcall(Log.emitf, "rfsuite.pages", "debug", "%s stopped at the instruction limit, run again", fullPath) end
    return pcall(chunk)
  end
  return ok, module
end

-- What the registry hands out for a page whose file could not be run. Raising here would end the
-- tool, since none of the registry's callers is inside a pcall, and nil already means "this id
-- is a menu" to the host. The stand-in's build raises the loader's message instead, so the host
-- shows the page-build failure screen with it. It is kept until the page is released, so every
-- caller during one visit gets the same answer and the next visit reads the card again.
local function failedPage(menuId, err)
  local message = tostring(err)
  local module = {
    build = function()
      error(message, 0)
    end
  }
  failedByMenuId[menuId] = module
  return module
end

local function isDynamicDashboardSettingsPage(menuId)
  if type(menuId) ~= "string" then return false end
  -- `settings_` ids edit the radio's standard values and `model_` ids the connected model's
  -- overrides. Both open the same page, which reads the scope off the id.
  if string.match(menuId, "^settings_dashboard_settings_[0-9a-f]+_page$") ~= nil
    or string.match(menuId, "^settings_dashboard_model_[0-9a-f]+_page$") ~= nil then
    return true
  end
  -- A theme that splits its settings into pages puts the page id between the theme token and
  -- the suffix. The grid holding those pages ends in `_menu` and is deliberately not a page:
  -- the menu id that answers with a page module here is the one that renders as a page, so a
  -- grid answering would replace itself with the settings page of its first theme.
  return string.match(menuId, "^settings_dashboard_settings_[0-9a-f]+_[a-z0-9_]+_page$") ~= nil
    or string.match(menuId, "^settings_dashboard_model_[0-9a-f]+_[a-z0-9_]+_page$") ~= nil
end

local function isCacheableMenuId(menuId)
  -- Dynamic dashboard settings IDs can grow over time; do not retain them.
  return not isDynamicDashboardSettingsPage(menuId)
end

local function touchCache(menuId)
  for i = #cacheOrder, 1, -1 do
    if cacheOrder[i] == menuId then
      table.remove(cacheOrder, i)
      break
    end
  end
  cacheOrder[#cacheOrder + 1] = menuId
end

local function removeFromCacheOrder(menuId)
  for i = #cacheOrder, 1, -1 do
    if cacheOrder[i] == menuId then
      table.remove(cacheOrder, i)
    end
  end
end

local function evictIfNeeded(keepMenuId, ctx)
  while #cacheOrder > MAX_CACHED_PAGE_MODULES do
    local victim = table.remove(cacheOrder, 1)
    if victim and victim ~= keepMenuId then
      closePageModule(victim, ctx)
    end
  end
end

-- The page that is open and the link it was opened on (registry.open). The link is kept on the module, as
-- `visitLink`: what a page has read is from the flight controller on that link.
local openMenuId, openLink = nil, nil

-- Calls a module's close hook. A closed module stays in the cache and is closed once more when it leaves it,
-- which can be after another flight controller has connected: what the hook queues is for the one of its visit
-- all the same. Opened from the dashboard, the instruction limit can stop the hook anywhere, and what a page
-- lets go of there -- an override, a value tried live -- would stay on the flight controller. So it is called
-- once more at once: the radio raises the limit only once in a pass. The mark stays on a module whose hook
-- did not come through then either, and may still hold what its page had read.
local function closeHook(module, ctx)
  local hook = module.onClose or module.close or module.closePage or module.destroy
  if type(hook) ~= "function" then return end
  local MspRuntime = module.visitLink and _G.rfsuite.require("tasks/msp/runtime.lua")
  if MspRuntime then MspRuntime.closing(module.visitLink) end
  module.closeUnfinished = true
  local ok, err = pcall(hook, ctx or {})
  if not ok then
    ok = pcall(hook, ctx or {})
    local Log = _G.rfsuite.Log
    if type(Log) == "table" and type(Log.emitf) == "function" then
      pcall(Log.emitf, "rfsuite.pages", "warn", "close stopped (%s), called again: %s", tostring(err), ok and "done" or "stopped again")
    end
  end
  if ok then module.closeUnfinished = nil end
  if MspRuntime then MspRuntime.closing(nil) end
end

local function loadPageModule(menuId)
  local entry = entries[menuId]
  if not entry and isDynamicDashboardSettingsPage(menuId) then
    entry = entries.settings_dashboard_settings_page
    iconByMenuId[menuId] = entry.iconPath
    pagePathByMenuId[menuId] = entry.pagePath
  end
  if not entry then
    return nil
  end

  local fullPath = _G.rfsuite.paths.core .. "/app/pages/" .. entry.pagePath

  -- Special cache for dashboard settings page: always cache by file path
  if entry.pagePath == "settings/dashboard/settings/page.lua" then
    if loadedByPagePath[fullPath] then
      return loadedByPagePath[fullPath]
    end
    local ok, module = runPageFile(fullPath)
    if not ok then
      return failedPage(menuId, module)
    end
    loadedByPagePath[fullPath] = module
    return module
  end

  local ok, module = runPageFile(fullPath)
  if not ok then
    return failedPage(menuId, module)
  end
  if isCacheableMenuId(menuId) then
    if type(module) == "table" and menuId == openMenuId then module.visitLink = openLink end
    loadedByMenuId[menuId] = module
    touchCache(menuId)
  end
  return module
end

-- What the pages share stays until a page module is let go. One still open, or a save under way, holds its own reference;
-- the next page loads it again from the chunk the tool keeps.
local SHARED_RECORDS = { "record_reader", "arming_block" }
local function releaseSharedRecords()
  local modules = _G.rfsuite and _G.rfsuite.modules
  if type(modules) ~= "table" then return end
  for i = 1, #SHARED_RECORDS do modules[_G.rfsuite.paths.core .. "/lib/settings_core/" .. SHARED_RECORDS[i] .. ".lua"] = nil end
end

closePageModule = function(menuId, ctx)
  -- Special handling: dashboard settings page module is cached by file path
  local entry = entries[menuId]
  if not entry and isDynamicDashboardSettingsPage(menuId) then
    entry = entries.settings_dashboard_settings_page
  end
  if entry and entry.pagePath == "settings/dashboard/settings/page.lua" then
    local fullPath = _G.rfsuite.paths.core .. "/app/pages/" .. entry.pagePath
    local module = loadedByPagePath[fullPath]
    if type(module) == "table" then
      closeHook(module, ctx)
      loadedByPagePath[fullPath] = nil
      releaseSharedRecords()
      return true
    end
    return false
  end
  -- Default: cache by menuId
  local module = loadedByMenuId[menuId]
  if type(module) ~= "table" then
    loadedByMenuId[menuId] = nil
    removeFromCacheOrder(menuId)
    return false
  end
  closeHook(module, ctx)
  loadedByMenuId[menuId] = nil
  removeFromCacheOrder(menuId)
  releaseSharedRecords()
  return true
end

for menuId, entry in pairs(entries) do
  iconByMenuId[menuId] = entry.iconPath
  pagePathByMenuId[menuId] = entry.pagePath
end

function registry.get(menuId)
  if type(menuId) ~= "string" or menuId == "" then
    return nil
  end

  local module = loadedByMenuId[menuId]
  if module ~= nil then
    touchCache(menuId)
    return module
  end

  local failed = failedByMenuId[menuId]
  if failed ~= nil then
    return failed
  end

  local loaded = loadPageModule(menuId)
  if loaded and isCacheableMenuId(menuId) then
    evictIfNeeded(menuId)
  end
  return loaded
end

--- A page opens on `link` (tasks/msp/runtime.lua). One kept from a visit on an earlier link, or whose close
-- did not come through, is let go and loaded anew, so it starts without anything it had read there.
function registry.open(menuId, link, ctx)
  openMenuId, openLink = menuId, link
  local module = loadedByMenuId[menuId]
  if type(module) ~= "table" then return end
  if module.closeUnfinished or (module.visitLink ~= nil and module.visitLink ~= link) then
    closePageModule(menuId, ctx)
  else
    module.visitLink = link
  end
end

-- Pages whose code leaves the tool's loader once the pilot has left their area.
--
-- The tool's loader keeps the compiled chunk of every file it loads, except a page's own
-- page.lua, until the tool closes (src/main.lua, widgets/dashboard/tool_host.lua). That makes a
-- second load of a shared file cheap, and it also keeps a large page's helpers in memory after
-- the pilot has moved on. A page that sets `visitMenu` to the id of the menu its entries sit in
-- asks for the chunks under its own folder to be let go once the pilot is neither on that menu
-- nor on a page of that folder. Several menu entries opening the same page (the helicopter
-- setup's steps) therefore keep their code while the pilot moves between them, and the next
-- visit after leaving the area reads the files from the card again. Files outside the page's
-- folder -- MSP APIs, libraries shared with other pages -- are never let go here, and module
-- instances are not touched: a page drops its own in its onClose.
local openVisits = {}

local function noteVisit(menuId, module)
  if type(module) ~= "table" or type(module.visitMenu) ~= "string" then return end
  local pagePath = pagePathByMenuId[menuId]
  local folder = type(pagePath) == "string" and string.match(pagePath, "^(.*/)[^/]+$") or nil
  if folder then
    openVisits[_G.rfsuite.paths.core .. "/app/pages/" .. folder] = module.visitMenu
  end
end

--- Ends the visits whose area the pilot has left, now that `currentMenuId` is on screen (a page
--- or a menu id). Returns how many visits ended and how many chunks the loader let go. The tool
--- calls it after releasing the outgoing page; without a loader hook (an older host) the visits
--- still end and nothing is let go.
function registry.endVisits(currentMenuId)
  if next(openVisits) == nil then return 0, 0 end
  local currentPath = currentMenuId ~= nil and pagePathByMenuId[currentMenuId] or nil
  local currentFull = type(currentPath) == "string" and (_G.rfsuite.paths.core .. "/app/pages/" .. currentPath) or nil
  local utils = _G.rfsuite and _G.rfsuite.utils
  local releaseChunksUnder = type(utils) == "table" and utils.releaseChunksUnder or nil
  local ended, chunks = 0, 0
  for folder, visitMenu in pairs(openVisits) do
    local inside = currentMenuId == visitMenu
      or (currentFull ~= nil and string.sub(currentFull, 1, #folder) == folder)
    if not inside then
      -- Ended only once the release has returned: a pass stopped inside it leaves the visit
      -- open, and the next change of menu or page finishes it.
      if type(releaseChunksUnder) == "function" then
        chunks = chunks + (releaseChunksUnder(folder) or 0)
      end
      openVisits[folder] = nil
      ended = ended + 1
    end
  end
  return ended, chunks
end

function registry.release(menuId, ctx)
  if menuId ~= nil then
    failedByMenuId[menuId] = nil
    noteVisit(menuId, loadedByMenuId[menuId])
  end
  local released = false
  if not isCacheableMenuId(menuId) then
    released = closePageModule(menuId, ctx)
  else
    local module = loadedByMenuId[menuId]
    if type(module) == "table" then
      closeHook(module, ctx)
      released = true
    end
  end
  -- Do NOT force collectgarbage() here.
  -- Forcing GC before lvgl.build() replaces the scene can collect Lua closures
  -- that LVGL still holds raw references to, causing a crash in lvgl.build().
  return released
end

function registry.releaseAll(ctx)
  local released = false
  for menuId in pairs(loadedByMenuId) do
    if closePageModule(menuId, ctx) then
      released = true
    end
  end
  -- The dashboard settings page is cached by its file rather than by a menu id (loadPageModule),
  -- so the walk above never reaches it. Its onClose ends the theme edit scope it set on the
  -- session, and the session outlives the tool when the tool runs inside the dashboard.
  for fullPath, module in pairs(loadedByPagePath) do
    if type(module) == "table" then
      closeHook(module, ctx)
      released = true
    end
    loadedByPagePath[fullPath] = nil
  end

  return released
end

registry.byMenuId = setmetatable({}, {
  __index = function(_, menuId)
    return registry.get(menuId)
  end
})

registry.iconByMenuId = iconByMenuId
registry.pagePathByMenuId = pagePathByMenuId

return registry
