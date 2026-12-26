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
local GovernorFields = nil
local Reader = nil
local t = nil
local RECORD = {
  key = "governor_config",
  pageId = "setup_governor_time",
  reads = { { api = "governor_config", timeout = 5.0 } },
  apply = function(_, records, session)
    session.governorMode = records.governor_config.gov_mode
    return records.governor_config
  end,
}

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  config = {},
  runtime = {}
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not GovernorFields then GovernorFields = loadModule("lib/governor_fields.lua") end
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading governor configuration..."), pageText(i18n, "time", "Ramp Time"))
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

  local title = pageText(i18n, "time", "Ramp Time")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  -- A row's ? opens its line in the tool's help view, titled with the row's label.
  local openHelp = ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  -- 1. Startup time (stored in 0.1s, e.g. 200 = 20.0s)
  local label = pageText(i18n, "startup_time", "Startup time")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_startup_time",
        "The ramp for throttle changes below handover, at idle, such as starting the motor."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = 0,
      max = 600,
      step = 1,
      get = function() return ui.config.gov_startup_time end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_startup_time = tonumber(v) or 200
        ui.dirty = true
      end,
      display = function(v)
        return string.format("%.1f", (tonumber(v) or 0) / 10)
      end
    }
  )

  -- 2. Spoolup time (stored in 0.1s, e.g. 100 = 10.0s)
  label = pageText(i18n, "spoolup_time", "Spoolup time")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_spoolup_time",
        "The throttle ramp from idle up to the target headspeed; long enough to be gentle on the drivetrain, about 10 s."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = GovernorFields.gov_spoolup_time.min,
      max = GovernorFields.gov_spoolup_time.max,
      step = GovernorFields.gov_spoolup_time.step,
      get = function() return ui.config.gov_spoolup_time end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_spoolup_time = tonumber(v) or 100
        ui.dirty = true
      end,
      display = GovernorFields.seconds
    }
  )

  -- 3. Spooldown time (stored in 0.1s, e.g. 30 = 3.0s)
  label = pageText(i18n, "spooldown_time", "Spooldown time")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_spooldown_time",
        "The ramp for throttle reductions at idle."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = GovernorFields.gov_spooldown_time.min,
      max = GovernorFields.gov_spooldown_time.max,
      step = GovernorFields.gov_spooldown_time.step,
      get = function() return ui.config.gov_spooldown_time end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_spooldown_time = tonumber(v) or 30
        ui.dirty = true
      end,
      display = GovernorFields.seconds
    }
  )

  -- 4. Tracking time (stored in 0.1s, e.g. 20 = 2.0s)
  label = pageText(i18n, "tracking_time", "Tracking time")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_tracking_time",
        "The ramp for changes of the target headspeed in flight, such as a profile switch."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = 0,
      max = 100,
      step = 1,
      get = function() return ui.config.gov_tracking_time end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_tracking_time = tonumber(v) or 20
        ui.dirty = true
      end,
      display = GovernorFields.seconds
    }
  )

  -- 5. Recovery time (stored in 0.1s, e.g. 20 = 2.0s)
  label = pageText(i18n, "recovery_time", "Recovery time")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    label,
    {
      helpText = pageText(i18n, "help_recovery_time",
        "The ramp for fast spool-ups in flight: recovery after throttle hold or a fallback, and autorotation bailout."),
      helpTitle = label,
      onHelp = onRowHelp,
      min = GovernorFields.gov_recovery_time.min,
      max = GovernorFields.gov_recovery_time.max,
      step = GovernorFields.gov_recovery_time.step,
      get = function() return ui.config.gov_recovery_time end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_recovery_time = tonumber(v) or 20
        ui.dirty = true
      end,
      display = GovernorFields.seconds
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
  -- The firmware takes the governor configuration over only as it starts (governorInit()).
  return Reader.saveRecord(ui, RECORD, nil, "changed")
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/governor/time/help.lua")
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
  GovernorFields = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
