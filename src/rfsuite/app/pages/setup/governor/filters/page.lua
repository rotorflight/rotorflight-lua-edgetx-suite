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
local RECORD = {
  key = "governor_config",
  pageId = "setup_governor_filters",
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading governor configuration..."), pageText(i18n, "filters", "Filters"))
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

  local title = pageText(i18n, "filters", "Filters")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  -- A row's ? opens its line in the tool's help view, titled with the row's label.
  local openHelp = ctx and ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end

  -- 1. Headspeed Filter Cutoff
  local rpmLabel = pageText(i18n, "gov_rpm_filter", "Headspeed Filter Cutoff")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    rpmLabel,
    {
      helpText = pageText(i18n, "help_rpm_filter",
        "Cutoff of the lowpass filter on the headspeed signal the governor regulates on."),
      helpTitle = rpmLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      suffix = "Hz",
      get = function() return ui.config.gov_rpm_filter end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_rpm_filter = tonumber(v) or 20
        ui.dirty = true
      end,
      display = function(v)
        return tostring(tonumber(v) or 0) .. "Hz"
      end
    }
  )

  -- 2. Voltage Filter Cutoff
  local pwrLabel = pageText(i18n, "gov_pwr_filter", "Voltage Filter Cutoff")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pwrLabel,
    {
      helpText = pageText(i18n, "help_pwr_filter",
        "Cutoff of the lowpass filter on the battery voltage the governor compensates for."),
      helpTitle = pwrLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      suffix = "Hz",
      get = function() return ui.config.gov_pwr_filter end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_pwr_filter = tonumber(v) or 20
        ui.dirty = true
      end,
      display = function(v)
        return tostring(tonumber(v) or 0) .. "Hz"
      end
    }
  )

  -- 3. TTA Bandwidth
  local ttaLabel = pageText(i18n, "gov_tta_filter", "TTA Bandwidth")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    ttaLabel,
    {
      helpText = pageText(i18n, "help_tta_filter",
        "Cutoff of the lowpass filter on the Tail Torque Assist input."),
      helpTitle = ttaLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      suffix = "Hz",
      get = function() return ui.config.gov_tta_filter end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_tta_filter = tonumber(v) or 0
        ui.dirty = true
      end,
      display = function(v)
        return tostring(tonumber(v) or 0) .. "Hz"
      end
    }
  )

  -- 4. Precomp Bandwidth
  local ffLabel = pageText(i18n, "gov_ff_filter", "Precomp Bandwidth")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    ffLabel,
    {
      helpText = pageText(i18n, "help_ff_filter",
        "Cutoff of the lowpass filter on the cyclic and collective precompensation."),
      helpTitle = ffLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      suffix = "Hz",
      get = function() return ui.config.gov_ff_filter end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_ff_filter = tonumber(v) or 10
        ui.dirty = true
      end,
      display = function(v)
        return tostring(tonumber(v) or 0) .. "Hz"
      end
    }
  )

  -- 5. D-Term Cutoff (stored in 0.1Hz, e.g. 50 = 5.0Hz)
  local dLabel = pageText(i18n, "gov_d_filter", "D-Term Cutoff")
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    dLabel,
    {
      helpText = pageText(i18n, "help_d_filter",
        "Cutoff of the lowpass filter on the governor's D-term, in 0.1 Hz steps."),
      helpTitle = dLabel,
      onHelp = onRowHelp,
      min = 0,
      max = 250,
      step = 1,
      get = function() return ui.config.gov_d_filter end,
      set = function(v)
        if not canEdit() then return end
        ui.config.gov_d_filter = tonumber(v) or 50
        ui.dirty = true
      end,
      display = function(v)
        return string.format("%.1fHz", (tonumber(v) or 0) / 10)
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
  -- The firmware takes the governor configuration over only as it starts (governorInit()).
  return Reader.saveRecord(ui, RECORD, nil, "changed")
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/governor/filters/help.lua")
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
