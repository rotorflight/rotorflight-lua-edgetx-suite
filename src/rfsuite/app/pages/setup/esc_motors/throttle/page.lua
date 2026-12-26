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

local RECORD = {
  key = "setup_esc_motors_throttle",
  pageId = "setup_esc_motors_throttle",
  -- Both pages hold the motor record: a save of the one makes the other's old.
  shared = { "setup_esc_motors_throttle", "setup_esc_motors_rpm" },
  reads = { { api = "motor_config" } },
}

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not ApiVersion then ApiVersion = (_G.rfsuite.require or loadModule)("lib/api_version.lua") end
  if not t then t = Common and Common.pageT("setup_esc_motors") or nil end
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

-- Protocol numbers of the two entries that are not always present. Both sit at a fixed
-- position in the flight controller's enum once the firmware has them; only the entries
-- behind them move. See PROTOCOL_HEAD below.
local PROTO_CASTLE = 9
local PROTO_SRXL2 = 10

local function isPwmRateEnabled(proto, hasCastle, hasSrxl2)
  if proto == 0 or proto == 1 or proto == 2 or proto == 3 or proto == 4 then return true end
  if hasCastle and proto == PROTO_CASTLE then return true end
  if hasSrxl2 and proto == PROTO_SRXL2 then return true end
  return false
end

local function isMincommandEnabled(proto, hasCastle, hasSrxl2)
  if proto == 0 or proto == 1 or proto == 2 or proto == 3 or proto == 4 then return true end
  if hasCastle and proto == PROTO_CASTLE then return true end
  if hasSrxl2 and proto == PROTO_SRXL2 then return true end
  return false
end

local function isMinthrottleEnabled(proto, hasCastle, hasSrxl2)
  if proto == 0 or proto == 1 or proto == 2 or proto == 3 or proto == 4 then return true end
  if hasCastle and proto == PROTO_CASTLE then return true end
  if hasSrxl2 and proto == PROTO_SRXL2 then return true end
  return false
end

local function isMaxthrottleEnabled(proto, hasCastle, hasSrxl2)
  if proto == 0 or proto == 1 or proto == 2 or proto == 3 or proto == 4 then return true end
  if hasCastle and proto == PROTO_CASTLE then return true end
  if hasSrxl2 and proto == PROTO_SRXL2 then return true end
  return false
end

local function isUnsyncedEnabled(proto)
  if proto == 1 or proto == 2 or proto == 3 or proto == 4 then return true end
  return false
end

-- The combo writes the position in this list, so the list has to be the flight controller's
-- own protocol enum: the same entries, in the same order, and no longer than the board's.
-- Both CASTLE and SRXL2 were added in front of DISABLED as the firmware gained them, which
-- moves DISABLED's number, so the tail is appended entry by entry instead of being written
-- out twice. A conditional entry in the middle of a positional list makes its gate part of
-- the wire format: a gate one release early shifts every number from the insertion point up,
-- in both directions at once.
local PROTOCOL_HEAD = {
  "PWM", "ONESHOT125", "ONESHOT42", "MULTISHOT", "BRUSHED",
  "DSHOT150", "DSHOT300", "DSHOT600", "PROSHOT"
}

local function buildProtocolOptions(hasCastle, hasSrxl2)
  local labels = {}
  for i = 1, #PROTOCOL_HEAD do
    labels[i] = PROTOCOL_HEAD[i]
  end
  if hasCastle then labels[#labels + 1] = "CASTLE" end
  if hasSrxl2 then labels[#labels + 1] = "SRXL2" end
  labels[#labels + 1] = "DISABLED"

  local options = {}
  for idx, label in ipairs(labels) do
    options[idx] = { label = label, value = idx - 1 }
  end
  return options
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading throttle configuration..."), pageText(i18n, "title_throttle", "Throttle"))
end

function M.build(ctx)
  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local title = pageText(i18n, "title_throttle", "Throttle")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  local limits = Reader.api(ui, "motor_config").limits
  -- Of the flight controller the values came from, not the one of this moment: the position in the list is what is written.
  local rawApiVersion = Reader.apiVersion(ui)
  local hasCastle = false
  local hasSrxl2 = false
  if rawApiVersion and ApiVersion then
    -- CASTLE reached the firmware while the API was already at 12.8, SRXL2 while it was at
    -- 12.9 and before the bump to 12.10. These are the two floors the Configurator gates the
    -- same list on.
    hasCastle = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 8})
    hasSrxl2 = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 10})
  end

  local protocolOptions = buildProtocolOptions(hasCastle, hasSrxl2)

  local proto = ui.config.motor_pwm_protocol

  -- A row's ? opens its line in the tool's help view, titled with the row's label.
  local openHelp = ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end

  -- 1. Throttle Protocol
  local label = pageText(i18n, "throttle_protocol", "Throttle Protocol")
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    label,
    protocolOptions,
    proto,
    function(newVal)
      if not canEdit() then return false end
      local val = tonumber(newVal) or 0
      if ui.config.motor_pwm_protocol ~= val then
        ui.config.motor_pwm_protocol = val
        ui.dirty = true
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    end,
    {
      helpText = pageText(i18n, "help_throttle_protocol",
        "The protocol the flight controller drives the ESC with; DISABLED stops the motor output. CASTLE needs API 12.08, SRXL2 12.10."),
      helpTitle = label,
      onHelp = onRowHelp
    }
  )

  -- 2. Update frequency
  label = pageText(i18n, "motor_pwm_rate", "Update frequency")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_motor_pwm_rate",
        "Output rate of the unsynchronised PWM protocols, 50 to 8000 Hz. Greyed out for DSHOT, PROSHOT and DISABLED."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = 50,
      max = 8000,
      suffix = "Hz",
      active = function() return isPwmRateEnabled(proto, hasCastle, hasSrxl2) end,
      get = function() return ui.config.motor_pwm_rate end,
      set = function(v)
        if not canEdit() then return end
        ui.config.motor_pwm_rate = tonumber(v) or 250
        ui.dirty = true
      end
    }
  )

  -- 3. Motor Stop PWM Value
  label = pageText(i18n, "mincommand", "Motor Stop PWM Value")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_mincommand",
        "Pulse width sent while the motor is stopped, 50 to 2250 us."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = limits.mincommand.min,
      max = limits.mincommand.max,
      suffix = "us",
      active = function() return isMincommandEnabled(proto, hasCastle, hasSrxl2) end,
      get = function() return ui.config.mincommand end,
      set = function(v)
        if not canEdit() then return end
        ui.config.mincommand = tonumber(v) or 1000
        ui.dirty = true
      end
    }
  )

  -- 4. 0% Throttle PWM Value
  label = pageText(i18n, "min_throttle", "0% Throttle PWM Value")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_min_throttle",
        "Pulse width at zero throttle, 50 to 2250 us."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = limits.minthrottle.min,
      max = limits.minthrottle.max,
      suffix = "us",
      active = function() return isMinthrottleEnabled(proto, hasCastle, hasSrxl2) end,
      get = function() return ui.config.minthrottle end,
      set = function(v)
        if not canEdit() then return end
        ui.config.minthrottle = tonumber(v) or 1070
        ui.dirty = true
      end
    }
  )

  -- 5. 100% Throttle PWM Value
  label = pageText(i18n, "max_throttle", "100% Throttle PWM Value")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_max_throttle",
        "Pulse width at full throttle, 50 to 2250 us."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = limits.maxthrottle.min,
      max = limits.maxthrottle.max,
      suffix = "us",
      active = function() return isMaxthrottleEnabled(proto, hasCastle, hasSrxl2) end,
      get = function() return ui.config.maxthrottle end,
      set = function(v)
        if not canEdit() then return end
        ui.config.maxthrottle = tonumber(v) or 2000
        ui.dirty = true
      end
    }
  )

  -- 6. Unsynced ESC Update
  label = pageText(i18n, "unsynced", "Unsynced ESC Update")
  cursorY = cursorY + Controls.appendRadioSwitch(
    children, x, cursorY, w,
    label,
    function() return ui.config.use_unsynced_pwm ~= 0 end,
    function(nextBool)
      if not canEdit() then return end
      ui.config.use_unsynced_pwm = nextBool and 1 or 0
      ui.dirty = true
    end,
    function() return isUnsyncedEnabled(proto) end,
    {
      helpText = pageText(i18n, "help_unsynced",
        "Sends the output at a fixed rate instead of with the control loop; for the ONESHOT, MULTISHOT and BRUSHED protocols."),
      helpTitle = label,
      onHelp = onRowHelp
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
  return Reader.saveRecord(ui, RECORD, nil, true)
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/esc_motors/throttle/help.lua")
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
