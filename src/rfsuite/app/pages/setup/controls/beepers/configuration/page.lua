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
local Reader = nil
local t = nil
local RECORD = { key = "setup_beepers", pageId = "setup_controls_beepers_configuration", reads = { { api = "beeper_config" } } }

-- Each label is a key and fallback pair in the form the packager translates in place, so an
-- installed suite shows it in the pilot's language.
-- Bits 10 and 11 (ACC calibration, ACC calibration fail) have no row: the firmware defines the two
-- conditions but never sounds them, so a switch for them would change nothing. The whole mask is
-- read and written back, so whatever the flight controller holds in those bits is kept on Save.
local BEEPER_FIELDS = {
  { bit = 0, labelKey = "field_gyro_calibrated", labelFallback = "Gyro calibrated",
    help = { labelKey = "help_field_gyro_calibrated", labelFallback = "Beeps when the gyro calibration has finished, normally shortly after the flight controller powers on." } },
  { bit = 1, labelKey = "field_rx_lost", labelFallback = "RX lost",
    help = { labelKey = "help_field_rx_lost", labelFallback = "Beeps repeatedly while the receiver signal is lost, until the link returns, once the heli has been armed since power-up." } },
  { bit = 2, labelKey = "field_rx_lost_landing", labelFallback = "RX lost landing",
    help = { labelKey = "help_field_rx_lost_landing", labelFallback = "Beeps an SOS pattern while the heli is still armed in the failsafe landing or GPS rescue stage after the signal was lost." } },
  { bit = 3, labelKey = "field_disarming", labelFallback = "Disarming",
    help = { labelKey = "help_field_disarming", labelFallback = "Beeps when the flight controller is disarmed." } },
  { bit = 4, labelKey = "field_arming", labelFallback = "Arming",
    help = { labelKey = "help_field_arming", labelFallback = "Beeps when the flight controller is armed; with the GPS feature enabled one of the two GPS arming tones plays instead." } },
  { bit = 5, labelKey = "field_arming_gps_fix", labelFallback = "Arming GPS fix",
    help = { labelKey = "help_field_arming_gps_fix", labelFallback = "With GPS enabled, plays a special tone on arming when the GPS has a fix with at least five satellites." } },
  { bit = 6, labelKey = "field_bat_crit_low", labelFallback = "Battery critical low",
    help = { labelKey = "help_field_bat_crit_low", labelFallback = "Longer warning beeps, repeated while the battery is at its critical level." } },
  { bit = 7, labelKey = "field_bat_low", labelFallback = "Battery low",
    help = { labelKey = "help_field_bat_low", labelFallback = "Warning beeps, repeated while the battery is at its low warning level." } },
  { bit = 8, labelKey = "field_gps_status", labelFallback = "GPS status",
    help = { labelKey = "help_field_gps_status", labelFallback = "Beeps out the number of GPS satellites while the GPS satellite-count mode is switched on and the GPS has a fix with five or more satellites." } },
  { bit = 9, labelKey = "field_rx_set", labelFallback = "RX set",
    help = { labelKey = "help_field_rx_set", labelFallback = "Beeps while the Beeper mode is switched on from the radio." } },
  { bit = 12, labelKey = "field_ready_beep", labelFallback = "Ready beep",
    help = { labelKey = "help_field_ready_beep", labelFallback = "Plays a tone once the GPS has a healthy fix with enough satellites, five or the GPS rescue minimum if rescue is set up." } },
  { bit = 14, labelKey = "field_disarm_repeat", labelFallback = "Disarm repeat",
    help = { labelKey = "help_field_disarm_repeat", labelFallback = "With stick arming, repeats a tone while the disarm stick command (collective low, yaw left) is held and the heli is already disarmed." } },
  { bit = 15, labelKey = "field_armed", labelFallback = "Armed",
    help = { labelKey = "help_field_armed", labelFallback = "Repeating warning beeps while the heli is armed and the throttle is off, until throttle is raised or it is disarmed." } },
  { bit = 16, labelKey = "field_system_init", labelFallback = "System init",
    help = { labelKey = "help_field_system_init", labelFallback = "Plays the short start-up beeps when the flight controller powers on." } },
  { bit = 17, labelKey = "field_usb", labelFallback = "USB",
    help = { labelKey = "help_field_usb", labelFallback = "Lets the buzzer sound while no flight battery is detected, as on USB power at the bench; off mutes it then, except the start-up beeps." } },
  { bit = 18, labelKey = "field_blackbox_erase", labelFallback = "Blackbox erase",
    help = { labelKey = "help_field_blackbox_erase", labelFallback = "Beeps when erasing the onboard flash log memory starts and again when it has finished." } },
  { bit = 21, labelKey = "field_arming_gps_no_fix", labelFallback = "Arming GPS no fix",
    help = { labelKey = "help_field_arming_gps_no_fix", labelFallback = "With GPS enabled, plays a special tone on arming when the GPS has no fix or fewer than five satellites." } }
}

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_beepers") or nil end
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

local function isBitSet(mask, bit)
  local m = tonumber(mask or 0) or 0
  return (m & (1 << bit)) ~= 0
end

local function setBit(mask, bit, set)
  local m = tonumber(mask or 0) or 0
  local f = (1 << bit)
  if set then
    return (m | f)
  end
  return (m & (~f))
end

local function isBeeperEnabled(bit)
  local offMask = tonumber(ui.config.beeper_off_flags or 0) or 0
  return not isBitSet(offMask, bit)
end

local function setBeeperEnabled(bit, enabled)
  ui.config.beeper_off_flags = setBit(ui.config.beeper_off_flags, bit, not enabled)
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading beeper configuration..."), pageText(i18n, "configuration", "Configuration"))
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

  local title = pageText(i18n, "configuration", "Configuration")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local visit, readToken = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, readToken)
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  for i = 1, #BEEPER_FIELDS do
    local def = BEEPER_FIELDS[i]
    local label = pageText(i18n, def.labelKey, def.labelFallback)
    
    cursorY = cursorY + Controls.appendRadioSwitch(
      children,
      x, cursorY, w,
      label,
      function()
        return isBeeperEnabled(def.bit)
      end,
      function(v)
        if not canEdit() then return end
        setBeeperEnabled(def.bit, v)
        ui.dirty = true
      end,
      {
        helpText = pageText(i18n, def.help.labelKey, def.help.labelFallback),
        helpTitle = label,
        onHelp = openHelp
      }
    )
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
  return Reader.saveRecord(ui, RECORD)
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/controls/beepers/configuration/help.lua")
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
  end
  Controls = nil
  Common = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
