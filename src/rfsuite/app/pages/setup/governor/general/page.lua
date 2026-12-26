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
local FEATURE_GOVERNOR = 1 << 26
local FIELDS = { "gov_throttle_type", "governor_idle_throttle", "governor_auto_throttle", "gov_handover_throttle", "gov_throttle_hold_timeout",
  "gov_autorotation_timeout" }
local RECORD = {
  key = "governor_config",
  pageId = "setup_governor_general",
  reads = { { api = "governor_config", timeout = 5.0 }, { api = "feature_config", timeout = 5.0 } },
  apply = function(ui, records, session)
    local config, features = records.governor_config, records.feature_config
    ui.runtime.features = features
    session.governorMode = config.gov_mode
    session.governorFeature = (features.enabledFeatures & FEATURE_GOVERNOR) ~= 0
    return config
  end,
  show = function(ui, config)
    for _, key in ipairs(FIELDS) do ui.config[key] = config[key] end
    -- The control shows the effective mode; the stored one is kept even while the feature is off.
    ui.config.gov_mode = (ui.runtime.features.enabledFeatures & FEATURE_GOVERNOR) ~= 0 and config.gov_mode or 0
    ui.modeChanged = false
  end,
}

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  config = {},
  modeChanged = false,
  runtime = {}
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_governor") or nil end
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

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading governor configuration..."), pageText(i18n, "general", "General"))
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

  local title = pageText(i18n, "general", "General")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  -- Mode Options
  local modeOptions = {
    { value = 0, label = pageText(i18n, "mode_off", "OFF") },
    { value = 1, label = pageText(i18n, "mode_limit", "LIMIT") },
    { value = 2, label = pageText(i18n, "mode_direct", "DIRECT") },
    { value = 3, label = pageText(i18n, "mode_electric", "ELECTRIC") },
    { value = 4, label = pageText(i18n, "mode_nitro", "NITRO") }
  }

  -- Throttle Type Options
  local throttleTypeOptions = {
    { value = 0, label = pageText(i18n, "throttle_type_normal", "NORMAL") },
    { value = 1, label = pageText(i18n, "throttle_type_switch", "SWITCH") },
    { value = 2, label = pageText(i18n, "throttle_type_function", "FUNCTION") }
  }

  -- 1. Mode
  -- A row's ? opens its line in the tool's help view, titled with the row's label.
  local openHelp = ctx and ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end

  local modeLabel = pageText(i18n, "mode", "Mode")
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    modeLabel,
    modeOptions,
    ui.config.gov_mode,
    function(newVal)
      if not canEdit() then return end
      local val = tonumber(newVal) or 0
      if ui.config.gov_mode ~= val then
        -- Marked first: a stop after the value alone would leave the new mode on screen and unsaved.
        ui.modeChanged = true
        ui.dirty = true
        ui.config.gov_mode = val
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    end,
    {
      helpText = pageText(i18n, "help_mode",
        "OFF passes throttle through, LIMIT applies the throttle limits, DIRECT only spools up and recovers, ELECTRIC and NITRO govern fully; OFF while the feature is off."),
      helpTitle = modeLabel,
      onHelp = onRowHelp
    }
  )

  -- 2. Throttle type
  local throttleTypeLabel = pageText(i18n, "throttle_type", "Throttle type")
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    throttleTypeLabel,
    throttleTypeOptions,
    ui.config.gov_throttle_type,
    function(newVal)
      if not canEdit() then return end
      local val = tonumber(newVal) or 0
      if ui.config.gov_throttle_type ~= val then
        ui.config.gov_throttle_type = val
        ui.dirty = true
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    end,
    {
      helpText = pageText(i18n, "help_throttle_type",
        "NORMAL hands control to the governor once headspeed is reached, SWITCH above the handover level (ELECTRIC and NITRO only), and FUNCTION selects the governor mode from the throttle input."),
      helpTitle = throttleTypeLabel,
      onHelp = onRowHelp
    }
  )

  -- 3. Idle throttle (stored in 0.1%, e.g. 10 = 1.0%)
  local idleLabel = pageText(i18n, "idle_throttle", "Idle throttle")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    idleLabel,
    {
      helpText = pageText(i18n, "help_idle_throttle",
        "Minimum throttle output while the governor is not actively controlling the headspeed."),
      helpTitle = idleLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      get = function() return ui.config.governor_idle_throttle end,
      set = function(v)
        if not canEdit() then return end
        ui.config.governor_idle_throttle = tonumber(v) or 0
        ui.dirty = true
      end,
      display = function(v)
        return string.format("%.1f%%", (tonumber(v) or 0) / 10)
      end
    }
  )

  -- 4. Auto throttle (stored in 0.1%, e.g. 10 = 1.0%)
  local autoLabel = pageText(i18n, "auto_throttle", "Auto throttle")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    autoLabel,
    {
      helpText = pageText(i18n, "help_auto_throttle",
        "With NORMAL or SWITCH, throttle below this cancels autorotation and prevents a bailout; with FUNCTION it is the throttle output in autorotation."),
      helpTitle = autoLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      get = function() return ui.config.governor_auto_throttle end,
      set = function(v)
        if not canEdit() then return end
        ui.config.governor_auto_throttle = tonumber(v) or 0
        ui.dirty = true
      end,
      display = function(v)
        return string.format("%.1f%%", (tonumber(v) or 0) / 10)
      end
    }
  )

  -- 5. Handover throttle%
  local handoverLabel = pageText(i18n, "handover_throttle", "Handover throttle%")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    handoverLabel,
    {
      helpText = pageText(i18n, "help_handover_throttle",
        "Above this throttle input the governor controls the motor, below it the input goes straight to the motor; the motor must be able to start below it."),
      helpTitle = handoverLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 100,
      step = 1,
      suffix = "%",
      get = function() return ui.config.gov_handover_throttle end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_handover_throttle = tonumber(v) or 20
        ui.dirty = true
      end,
      display = function(v)
        return tostring(tonumber(v) or 0) .. "%"
      end
    }
  )

  -- 6. Throttle hold timeout (stored in 0.1s, e.g. 50 = 5.0s)
  local holdLabel = pageText(i18n, "throttle_hold_timeout", "Throttle hold timeout")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    holdLabel,
    {
      helpText = pageText(i18n, "help_hold_timeout",
        "Grace period after throttle hold while governing: throttle restored within it gives a recovery spoolup, guarding against an accidental cut."),
      helpTitle = holdLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      get = function() return ui.config.gov_throttle_hold_timeout end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_throttle_hold_timeout = tonumber(v) or 50
        ui.dirty = true
      end,
      display = function(v)
        return string.format("%.1fs", (tonumber(v) or 0) / 10)
      end
    }
  )

  -- 7. Autorotation timeout (stored in whole seconds, unlike the timeout above; 0 = no autorotation state)
  local autorotationLabel = pageText(i18n, "autorotation_timeout", "Autorotation timeout")
  local offText = pageText(i18n, "timeout_off", "Off")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    autorotationLabel,
    {
      helpText = pageText(i18n, "help_autorotation_timeout",
        "The maximum duration autorotation mode may remain engaged. When it expires, bailout is no longer available, and starting the motor will result in a normal spoolup. With 0 (Off) there is no autorotation mode."),
      helpTitle = autorotationLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      get = function() return ui.config.gov_autorotation_timeout end,
      set = function(v)
        if not canEdit() then return end
        ui.dirty = true
        ui.config.gov_autorotation_timeout = tonumber(v) or 0
      end,
      display = function(v)
        return v == 0 and offText or string.format("%ds", v)
      end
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
  local read, config, features = ui.runtime.record, {}, ui.runtime.features.enabledFeatures
  for key, value in pairs(read) do config[key] = value end
  for _, key in ipairs(FIELDS) do config[key] = ui.config[key] end
  if ui.modeChanged then
    config.gov_mode = ui.config.gov_mode
    features = config.gov_mode > 0 and features | FEATURE_GOVERNOR or features & ~FEATURE_GOVERNOR
  end
  local steps = { Reader.step(ui, RECORD, "governor_config", config) }
  if features ~= ui.runtime.features.enabledFeatures or Reader.unstored(ui, "feature_config") then
    steps[2] = Reader.step(ui, RECORD, "feature_config", { enabledFeatures = features })
  end
  -- The firmware copies the governor configuration into the running governor only at start-up (governorInit());
  -- MSP_SET_GOVERNOR_CONFIG stores it and nothing more. So a save that changes any of it restarts the flight controller, and
  -- so does a change of the GOVERNOR feature.
  return Reader.save(ui, RECORD, { steps = steps, reboot = steps[2] ~= nil
    or Reader.api(ui, "governor_config").payloadDiffers(read, config) or Reader.unstored(ui, "governor_config") })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/governor/general/help.lua")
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
    ui.runtime, ui.dirty = nil, false
  end
  ui.loading = false
  ui.modeChanged = false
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
