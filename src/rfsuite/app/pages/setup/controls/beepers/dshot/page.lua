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
local RECORD = { key = "setup_beepers", pageId = "setup_controls_beepers_dshot", reads = { { api = "beeper_config" } } }

-- Each label is a key and fallback pair in the form the packager translates in place, so an
-- installed suite shows it in the pilot's language.
local DSHOT_FIELDS = {
  { bit = 1, labelKey = "field_rx_lost", labelFallback = "RX lost",
    help = { labelKey = "help_dshot_rx_lost", labelFallback = "Lets the ESCs beep through the motors after signal loss, once armed since power-up, while disarmed with the motors stopped." } },
  { bit = 9, labelKey = "field_rx_set", labelFallback = "RX set",
    help = { labelKey = "help_dshot_rx_set", labelFallback = "Lets the ESCs beep through the motors while the Beeper mode is switched on from the radio, disarmed with the motors stopped." } }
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

local function isDshotConditionEnabled(bit)
  local offMask = tonumber(ui.config.dshotBeaconOffFlags or 0) or 0
  return not isBitSet(offMask, bit)
end

local function setDshotConditionEnabled(bit, enabled)
  ui.config.dshotBeaconOffFlags = setBit(ui.config.dshotBeaconOffFlags, bit, not enabled)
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading beeper configuration..."), pageText(i18n, "title_dshot", "ESC Beacon"))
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

  local title = pageText(i18n, "title_dshot", "ESC Beacon")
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

  -- Tone options dropdown (choices 1 to 5)
  local toneOptions = {
    { label = "1", value = 1 },
    { label = "2", value = 2 },
    { label = "3", value = 3 },
    { label = "4", value = 4 },
    { label = "5", value = 5 }
  }

  cursorY = cursorY + Controls.appendComboSelect(
    children,
    x, cursorY, w,
    pageText(i18n, "dshot_tone", "ESC beacon tone"),
    toneOptions,
    ui.config.dshotBeaconTone,
    function(val)
      if not canEdit() then return end
      ui.config.dshotBeaconTone = val
      ui.dirty = true
    end,
    {
      helpText = pageText(i18n, "help_dshot_tone", "Selects which of the five DShot beacon tones the ESCs play through the motors."),
      helpTitle = pageText(i18n, "dshot_tone", "ESC beacon tone"),
      onHelp = openHelp
    }
  )

  -- Condition switches
  for i = 1, #DSHOT_FIELDS do
    local def = DSHOT_FIELDS[i]
    local label = pageText(i18n, def.labelKey, def.labelFallback)
    
    cursorY = cursorY + Controls.appendRadioSwitch(
      children,
      x, cursorY, w,
      label,
      function()
        return isDshotConditionEnabled(def.bit)
      end,
      function(v)
        if not canEdit() then return end
        setDshotConditionEnabled(def.bit, v)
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
  local help = loadModule("app/pages/setup/controls/beepers/dshot/help.lua")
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
