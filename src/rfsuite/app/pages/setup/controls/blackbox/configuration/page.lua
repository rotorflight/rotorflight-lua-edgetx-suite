local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Controls = nil
local Common = nil
local ApiVersion = nil
local Reader = nil
local t = nil

-- The firmware's names in the firmware's order (debugType_e in its src/main/build/debug.h): the place is the number sent.
-- It adds new modes at the end and reports how many it has.
local DEBUG_MODES = {
  [0] = "NONE", "CYCLETIME", "BATTERY", "GYRO_FILTERED", "ACCELEROMETER", "PIDLOOP", "GYRO_SCALED", "RC_COMMAND", "RC_SETPOINT",
  "ESC_SENSOR", "SCHEDULER", "STACK", "ESC_SENSOR_DATA", "ESC_SENSOR_FRAME", "ALTITUDE", "DYN_NOTCH", "DYN_NOTCH_TIME",
  "DYN_NOTCH_FREQ", "RX_FRSKY_SPI", "RX_SFHSS_SPI", "GYRO_RAW", "DUAL_GYRO_RAW", "DUAL_GYRO_DIFF", "MAX7456_SIGNAL",
  "MAX7456_SPICLOCK", "SBUS", "FPORT", "RANGEFINDER", "RANGEFINDER_QUALITY", "LIDAR_TF", "ADC_INTERNAL", "GOVERNOR", "SDIO",
  "CURRENT_SENSOR", "USB", "SMARTAUDIO", "RTH", "ITERM_RELAX", "ACRO_TRAINER", "SETPOINT", "RX_SIGNAL_LOSS", "RC_RAW", "RC_DATA",
  "DYN_LPF", "RX_SPEKTRUM_SPI", "DSHOT_RPM_TELEMETRY", "RPM_FILTER", "RPM_SOURCE", "TTA", "AIRBORNE", "DUAL_GYRO_SCALED",
  "DSHOT_RPM_ERRORS", "CRSF_LINK_STATISTICS_UPLINK", "CRSF_LINK_STATISTICS_PWR", "CRSF_LINK_STATISTICS_DOWN", "BARO",
  "GPS_RESCUE_THROTTLE_PID", "FREQ_SENSOR", "FEEDFORWARD_LIMIT", "FEEDFORWARD", "BLACKBOX_OUTPUT", "GYRO_SAMPLE", "RX_TIMING",
  "D_LPF", "VTX_TRAMP", "GHST", "SCHEDULER_DETERMINISM", "TIMING_ACCURACY", "RX_EXPRESSLRS_SPI", "RX_EXPRESSLRS_PHASELOCK",
  "RX_STATE_TIME", "PITCH_PRECOMP", "YAW_PRECOMP", "RESCUE", "RESCUE_ALTHOLD", "CROSS_COUPLING", "ERROR_DECAY", "HS_OFFSET",
  "HS_BLEED", "GOV_MOTOR", "POLAR_RATE", "GYRO_CALIBRATION", "FBUS"
}

local RECORD = {
  key = "blackbox",
  pageId = "setup_controls_blackbox_configuration",
  reads = { { api = "status" }, { api = "feature_config" }, { api = "blackbox_config" }, { api = "debug_config" } },
  apply = function(_, records) return records end,
  show = function(ui, records)
    for key, value in pairs(records.blackbox_config) do ui.cfg[key] = value end
    for key, value in pairs(records.debug_config) do ui.debug[key] = value end
    ui.pidDeltaUs = tonumber(records.status.task_delta_time_pid) or 1000
  end,
}

local ui = {
  dirty = false,
  pidDeltaUs = 1000,
  cfg = {},
  debug = {},
  runtime = {},
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not ApiVersion then ApiVersion = (_G.rfsuite.require or loadModule)("lib/api_version.lua") end
  if not t then t = Common and Common.pageT("setup_blackbox") or nil end
  if type(ui.runtime) ~= "table" then ui.runtime = {} end
end

local function pageText(i18n, key, fallback)
  if t then
    local translated = t(i18n, key, fallback)
    if translated ~= nil and translated ~= "" and translated ~= key then
      return translated
    end
  end
  return fallback
end

local function canEdit()
  return tonumber(ui.cfg.blackbox_supported or 0) == 1
end

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
end

function M.getHeaderActions()
  return {
    save = true,
    reload = true,
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading blackbox configuration..."), pageText(i18n, "title", "Configuration"))
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local visit, token = ui.runtime, ui.runtime.readToken
  local function editorAllowed()
    return canEdit() and Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end

  local displayTitle = ui.baseTitle or "Configuration"
  local title = pageText(i18n, "title", displayTitle)
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  local edit = canEdit()
  local session = _G.rfsuite.session
  local rawApiVersion = session and session.apiVersion
  local isV12_0_8 = rawApiVersion and ApiVersion and ApiVersion.isAtLeast(rawApiVersion, {12, 0, 8})

  -- Device options
  local deviceOptions = {
    { label = pageText(i18n, "device_disabled", "Disabled"), value = 0 },
    { label = pageText(i18n, "device_onboard_flash", "Onboard Flash"), value = 1 },
    { label = pageText(i18n, "device_sdcard", "SD Card"), value = 2 },
    { label = pageText(i18n, "device_serial_port", "Serial Port"), value = 3 }
  }

  -- Mode options
  local modeOptions = {
    { label = pageText(i18n, "mode_off", "Off"), value = 0 },
    { label = pageText(i18n, "mode_normal", "Normal"), value = 1 },
    { label = pageText(i18n, "mode_armed", "Armed"), value = 2 },
    { label = pageText(i18n, "mode_switch", "Switch"), value = 3 }
  }

  -- Denom options
  local function formatRateHz(denom)
    local d = tonumber(denom or 1) or 1
    if d < 1 then d = 1 end
    local delta = ui.pidDeltaUs or 1000
    local base = 1000000 / (delta > 0 and delta or 1000)
    local hz = base / d
    if math.floor(hz) == hz then
      return string.format("%dHz", hz)
    end
    return string.format("%.1fHz", hz)
  end

  local function getDenomOptions(currentDenom)
    local presets = {1, 2, 4, 10, 20, 40, 100}
    local options = {}
    local seen = false
    local current = tonumber(currentDenom or 1) or 1
    if current < 1 then current = 1 end

    for i = 1, #presets do
      local d = presets[i]
      if d == current then seen = true end
      options[#options + 1] = { label = formatRateHz(d), value = d }
    end

    if not seen then
      local customFmt = pageText(i18n, "rate_custom", "Custom %s [1/%d]")
      local label = string.format(customFmt, formatRateHz(current), current)
      options[#options + 1] = { label = label, value = current }
    end

    return options
  end

  -- Check if value is present in options
  local function isValuePresent(opts, val)
    for i = 1, #opts do
      if opts[i].value == val then return true end
    end
    return false
  end

  local deviceDisplay = isValuePresent(deviceOptions, ui.cfg.device) and ui.cfg.device or 0

  -- 1. Logging device
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    pageText(i18n, "device", "Logging device"),
    deviceOptions,
    deviceDisplay,
    function(v)
      if not editorAllowed() then return end
      ui.cfg.device = tonumber(v) or 0
      ui.dirty = true
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    { active = function() return edit end,
      helpText = pageText(i18n, "help_device",
        "Logging device: The onboard flash chip, the SD card, or an external logger on a serial port that is set to Blackbox on Ports. Changing it, the rate or a debug value restarts the flight controller on Save.") }
  )

  -- 2. Logging mode
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    pageText(i18n, "logging_mode", "Logging mode"),
    modeOptions,
    ui.cfg.mode,
    function(v)
      if not editorAllowed() then return end
      ui.cfg.mode = tonumber(v) or 0
      ui.dirty = true
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    { active = function() return edit end,
      helpText = pageText(i18n, "help_logging_mode",
        "Logging mode: Normal logs while armed with the BLACKBOX switch on, Armed while armed, Switch while the BLACKBOX switch is on.") }
  )

  -- 3. Logging rate
  local denomOpts = getDenomOptions(ui.cfg.denom)
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    pageText(i18n, "logging_rate", "Logging rate"),
    denomOpts,
    ui.cfg.denom,
    function(v)
      if not editorAllowed() then return end
      ui.cfg.denom = tonumber(v) or 8
      ui.dirty = true
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    { active = function() return edit end,
      helpText = pageText(i18n, "help_logging_rate",
        "Logging rate: An external device may need a lower one.") }
  )

  -- 4. Disarm grace period
  local isGraceEnabled = edit and ui.cfg.device ~= 0 and (ui.cfg.mode == 1 or ui.cfg.mode == 2) and isV12_0_8
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "disarm_grace_period", "Disarm grace period"),
    {
      min = 0,
      max = 255,
      suffix = "s",
      helpText = pageText(i18n, "help_disarm_grace_period",
        "Disarm grace period: Continues logging briefly after disarming, useful for crash data; 0 is off."),
      active = function() return isGraceEnabled == true end,
      get = function() return ui.cfg.gracePeriod end,
      set = function(v)
        if not editorAllowed() then return end
        ui.cfg.gracePeriod = tonumber(v) or 5
        ui.dirty = true
      end
    }
  )

  -- 5. Initial erase
  local isOnboardFlashActive = edit and ui.cfg.device == 1 and isV12_0_8
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "initial_erase", "Initial erase"),
    {
      min = 0,
      max = 65535,
      suffix = "KiB",
      helpText = pageText(i18n, "help_initial_erase",
        "Initial erase: Free space ensured before recording starts, by erasing old logs; 0 is off."),
      active = function() return isOnboardFlashActive == true end,
      get = function() return ui.cfg.initialEraseFreeSpaceKiB end,
      set = function(v)
        if not editorAllowed() then return end
        ui.cfg.initialEraseFreeSpaceKiB = tonumber(v) or 0
        ui.dirty = true
      end
    }
  )

  -- 6. Rolling erase
  cursorY = cursorY + Controls.appendRadioSwitch(
    children, x, cursorY, w,
    pageText(i18n, "rolling_erase", "Rolling erase"),
    function()
      return tonumber(ui.cfg.rollingErase or 0) == 1
    end,
    function(v)
      if not editorAllowed() then return end
      ui.cfg.rollingErase = v and 1 or 0
      ui.dirty = true
    end,
    function() return isOnboardFlashActive == true end,
    {
      helpText = pageText(i18n, "help_rolling_erase",
        "Rolling erase: Overwrites old logs when the storage is full.")
    }
  )

  -- 7. Debug Mode
  local debugModeOptions = {}
  local debugCount = tonumber(ui.debug.debug_count) or 8
  if debugCount < 1 then debugCount = 8 end
  for i = 0, debugCount - 1 do
    local label = DEBUG_MODES[i] or ("Custom " .. tostring(i))
    debugModeOptions[#debugModeOptions + 1] = { label = label, value = i }
  end

  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    pageText(i18n, "debug_mode", "Debug Mode"),
    debugModeOptions,
    ui.debug.debug_mode,
    function(v)
      if not editorAllowed() then return end
      ui.debug.debug_mode = tonumber(v) or 0
      ui.dirty = true
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    { active = function() return edit end,
      helpText = pageText(i18n, "help_debug_mode",
        "Debug Mode: Which extra data is logged.") }
  )

  -- 8. Debug Selection (Axis)
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "debug_selection", "Debug Selection"),
    {
      min = 0,
      max = 255,
      step = 1,
      helpText = pageText(i18n, "help_debug_selection",
        "Debug Selection: Which axis is debugged, in some debug modes."),
      get = function() return ui.debug.debug_axis end,
      set = function(v)
        if not editorAllowed() then return end
        ui.debug.debug_axis = tonumber(v) or 0
        ui.dirty = true
      end,
      enabled = edit
    }
  )

  if ui.dirty then
    children[#children + 1] = {
      type = "label",
      x = x + 16, y = cursorY + 10,
      text = pageText(i18n, "unsaved_changes", "Unsaved changes"),
      color = Palette.accent,
      font = SMLSIZE
    }
  end
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  -- blackboxInit() takes the device and the rate, the start of the firmware the debug values: the rest is live.
  local read = ui.runtime.record
  local reboot = ui.cfg.device ~= read.blackbox_config.device or ui.cfg.denom ~= read.blackbox_config.denom
    or ui.debug.debug_mode ~= read.debug_config.debug_mode or ui.debug.debug_axis ~= read.debug_config.debug_axis
    or Reader.unstored(ui, "blackbox_config") or Reader.unstored(ui, "debug_config")
  return Reader.save(ui, RECORD, { reboot = reboot, steps = {
    Reader.step(ui, RECORD, "blackbox_config", ui.cfg),
    Reader.step(ui, RECORD, "debug_config", ui.debug)
  } })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/controls/blackbox/configuration/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end


function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  else
    ui.dirty = false
    ui.runtime = nil
  end
  Controls = nil
  Common = nil
  ApiVersion = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
