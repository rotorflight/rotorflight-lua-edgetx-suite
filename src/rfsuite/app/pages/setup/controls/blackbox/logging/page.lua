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

local FEATURE_BITS = {
  gps = 7,
  governor = 26,
  esc_sensor = 27
}

-- Each label is a key and fallback pair in the form the packager translates in place, so an
-- installed suite shows it in the pilot's language.
local FIELD_DEFS = {
  { labelKey = "log_command", labelFallback = "Command", bit = 0,
    help = { labelKey = "help_log_command", labelFallback = "Logs the stick commands for roll, pitch, yaw and collective, plus the throttle command." } },
  { labelKey = "log_setpoint", labelFallback = "Setpoint", bit = 1,
    help = { labelKey = "help_log_setpoint", labelFallback = "Logs the setpoints the flight controller aims for on roll, pitch, yaw and collective." } },
  { labelKey = "log_mixer", labelFallback = "Mixer", bit = 2,
    help = { labelKey = "help_log_mixer", labelFallback = "Logs the stabilized roll, pitch, yaw and collective values the flight controller feeds into the mixer." } },
  { labelKey = "log_pid", labelFallback = "PID", bit = 3,
    help = { labelKey = "help_log_pid", labelFallback = "Logs the P, I, D and feedforward terms for roll, pitch and yaw, plus boost and offset terms when those gains are set." } },
  { labelKey = "log_attitude", labelFallback = "Attitude", bit = 4,
    help = { labelKey = "help_log_attitude", labelFallback = "Logs the attitude angles the flight controller estimates for all three axes." } },
  { labelKey = "log_gyro_raw", labelFallback = "Gyro Raw", bit = 5,
    help = { labelKey = "help_log_gyro_raw", labelFallback = "Logs the gyro rates for all three axes before the main gyro filters." } },
  { labelKey = "log_gyro", labelFallback = "Gyro", bit = 6,
    help = { labelKey = "help_log_gyro", labelFallback = "Logs the filtered gyro rates for all three axes." } },
  { labelKey = "log_acc", labelFallback = "Acc", bit = 7,
    help = { labelKey = "help_log_acc", labelFallback = "Logs the accelerometer readings for all three axes, if the board has an accelerometer." } },
  { labelKey = "log_mag", labelFallback = "Mag", bit = 8,
    help = { labelKey = "help_log_mag", labelFallback = "Logs the magnetometer (compass) readings, if a magnetometer is present." } },
  { labelKey = "log_alt", labelFallback = "Alt", bit = 9,
    help = { labelKey = "help_log_alt", labelFallback = "Logs the estimated altitude and climb rate, if a barometer is present; the estimate can also use GPS." } },
  { labelKey = "log_battery", labelFallback = "Battery", bit = 10,
    help = { labelKey = "help_log_battery", labelFallback = "Logs the battery voltage and current, each only if its sensor is configured." } },
  { labelKey = "log_rssi", labelFallback = "RSSI", bit = 11,
    help = { labelKey = "help_log_rssi", labelFallback = "Logs the receiver signal strength (RSSI), if an RSSI source is configured." } },
  { labelKey = "log_gps", labelFallback = "GPS", bit = 12,
    help = { labelKey = "help_log_gps", labelFallback = "Logs the GPS satellite count, position, altitude, speed and course, if the GPS feature is enabled." }, featureBit = FEATURE_BITS.gps },
  { labelKey = "log_rpm", labelFallback = "RPM", bit = 13,
    help = { labelKey = "help_log_rpm", labelFallback = "Logs the headspeed and, with a second motor output, the tail speed." } },
  { labelKey = "log_motors", labelFallback = "Motors", bit = 14,
    help = { labelKey = "help_log_motors", labelFallback = "Logs the output value the flight controller sends to each motor." } },
  { labelKey = "log_servos", labelFallback = "Servos", bit = 15,
    help = { labelKey = "help_log_servos", labelFallback = "Logs the output value of each servo, up to eight servos." } },
  { labelKey = "log_vbec", labelFallback = "VBEC", bit = 16,
    help = { labelKey = "help_log_vbec", labelFallback = "Logs the BEC voltage measured by the flight controller, if the board can measure it." } },
  { labelKey = "log_vbus", labelFallback = "VBUS", bit = 17,
    help = { labelKey = "help_log_vbus", labelFallback = "Logs the +5 V supply voltage measured by the flight controller, if the board can measure it." } },
  { labelKey = "log_temps", labelFallback = "Temps", bit = 18,
    help = { labelKey = "help_log_temps", labelFallback = "Logs the flight controller's processor temperature, plus the ESC temperature when ESC telemetry is on." } },
  { labelKey = "log_esc", labelFallback = "ESC", bit = 19,
    help = { labelKey = "help_log_esc", labelFallback = "Logs the ESC telemetry: voltage, current, consumption, RPM, throttle, PWM and temperature." }, apiversiongte = { 12, 0, 7 }, featureBit = FEATURE_BITS.esc_sensor },
  { labelKey = "log_bec", labelFallback = "BEC", bit = 20,
    help = { labelKey = "help_log_bec", labelFallback = "Logs the BEC voltage and current reported by the ESC telemetry." }, apiversiongte = { 12, 0, 7 }, featureBit = FEATURE_BITS.esc_sensor },
  { labelKey = "log_esc2", labelFallback = "ESC2", bit = 21,
    help = { labelKey = "help_log_esc2", labelFallback = "Logs the telemetry of a second ESC: voltage, current, consumption, RPM and temperature." }, apiversiongte = { 12, 0, 7 }, featureBit = FEATURE_BITS.esc_sensor },
  { labelKey = "log_governor", labelFallback = "Governor", bit = 22,
    help = { labelKey = "help_log_governor", labelFallback = "Logs the governor's target and requested headspeed and its P, I, D, feedforward and sum terms." }, apiversiongte = { 12, 0, 9 }, featureBit = FEATURE_BITS.governor }
}

local RECORD = {
  key = "blackbox",
  pageId = "setup_controls_blackbox_logging",
  reads = { { api = "feature_config" }, { api = "blackbox_config" } },
  apply = function(_, records) return records end,
  show = function(ui, records)
    for key, value in pairs(records.blackbox_config) do ui.cfg[key] = value end
    ui.featureBitmap = records.feature_config.enabledFeatures
  end,
}

local ui = {
  dirty = false,
  featureBitmap = 0,
  cfg = {},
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

local function hasBit(mask, bit)
  local b = tonumber(bit or 0) or 0
  return (((tonumber(mask or 0) or 0) & (1 << b)) ~= 0)
end

local function setBit(mask, bit, enable)
  local m = tonumber(mask or 0) or 0
  local b = tonumber(bit or 0) or 0
  local f = (1 << b)
  if enable then
    return (m | f)
  end
  return (m & (~f))
end

local function supportsField(def, rawApiVersion)
  if def.apiversiongte and ApiVersion then
    if not ApiVersion.isAtLeast(rawApiVersion, def.apiversiongte) then
      return false
    end
  end
  if def.featureBit and not hasBit(ui.featureBitmap, def.featureBit) then
    return false
  end
  return true
end

local function canEdit()
  local supported = tonumber(ui.cfg.blackbox_supported or 0) == 1
  local device = tonumber(ui.cfg.device or 0) or 0
  local mode = tonumber(ui.cfg.mode or 0) or 0
  return supported and device ~= 0 and mode ~= 0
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_logging", "Loading blackbox logging..."), pageText(i18n, "title_logging", "Logging"))
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n
  -- The suite's own help view for the rows' `?`. Without it the control opens the radio's message box,
  -- which stops the tool's run() while it is up: a link that goes and comes back behind it is not seen.
  local openHelp = ctx.openHelp

  local visit, token = ui.runtime, ui.runtime.readToken
  local function editorAllowed()
    return canEdit() and Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end

  local displayTitle = ui.baseTitle or "Logging"
  local title = pageText(i18n, "title_logging", displayTitle)
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  local session = _G.rfsuite.session
  local rawApiVersion = session and session.apiVersion

  for i = 1, #FIELD_DEFS do
    local def = FIELD_DEFS[i]
    if supportsField(def, rawApiVersion) then
      local label = pageText(i18n, def.labelKey, def.labelFallback)
      cursorY = cursorY + Controls.appendRadioSwitch(
        children, x, cursorY, w,
        label,
        function()
          return hasBit(ui.cfg.fields, def.bit)
        end,
        function(v)
          if not editorAllowed() then return end
          ui.cfg.fields = setBit(ui.cfg.fields, def.bit, v)
          ui.dirty = true
        end,
        function() return canEdit() end,
        {
          helpText = pageText(i18n, def.help.labelKey, def.help.labelFallback),
          helpTitle = label,
          onHelp = openHelp
        }
      )
    end
  end

  -- Always drawn, empty while nothing is unsaved: a function text follows ui.dirty on every pass,
  -- so a change does not have to rebuild the page to show it (a rebuild puts the page back at its
  -- top and the rotary focus on its first control).
  local unsavedText = pageText(i18n, "unsaved_changes", "Unsaved changes")
  children[#children + 1] = {
    type = "label",
    x = x + 16, y = cursorY + 10,
    text = function()
      return ui.dirty and unsavedText or ""
    end,
    color = Palette.accent,
    font = SMLSIZE
  }
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.save(ui, RECORD, { steps = { Reader.step(ui, RECORD, "blackbox_config", ui.cfg) } })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/controls/blackbox/logging/help.lua")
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
