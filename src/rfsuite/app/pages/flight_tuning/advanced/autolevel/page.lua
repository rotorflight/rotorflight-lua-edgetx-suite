local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Controls = nil
local Rows = nil
local Common = nil
local t = nil
local Reader = nil
local RECORD = {
  key = "pid_profile",
  pageId = "flight_tuning_advanced_autolevel",
  profile = "pid",
  reads = { { api = "pid_profile" } },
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
  if not t then t = Common and Common.pageT("flight_tuning_advanced_autolevel") or nil end
  
  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "pid" })
    end
    if type(ui.runtime) ~= "table" then
      ui.runtime = {}
      setmetatable(ui.runtime, { __index = ui.runtimeBase })
    end
  end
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

local function getBaseTitle()
  return pageText(nil, "title", "Autolevel")
end

local function field(label, key, spec)
  local made = Rows.field(ui, label, key, spec)
  made.set = Reader.setter(ui, RECORD, made.set)
  return made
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

local function displayTitle()
  -- The profile the values on screen were read from; a pending edit keeps it after a switch.
  return string.format("%s #%d", getBaseTitle(), Reader.profile(ui, RECORD))
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading Autolevel Settings"), displayTitle())
end

function M.build(ctx)
  if not Rows then Rows = loadModule("ui/field_rows.lua")(Controls) end
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local i18n = ctx.i18n

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(getBaseTitle(), M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle())
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 38)
  end

  -- Specs
  local specGain  = { scale=1, min=0, max=200, suffix="", decimals=0 }
  local specGainT = { scale=1, min=25, max=255, suffix="", decimals=0 }
  local specLimit = { scale=1, min=10, max=90, suffix="°", decimals=0 }
  local specLimitT = { scale=1, min=10, max=80, suffix="°", decimals=0 }

  Rows.appendAll(children, x, cursorY, w, {
    -- 1) Acro trainer (Gain & Max)
    { name = pageText(i18n, "acro_trainer", "Acro trainer"),
      left = field(pageText(i18n, "gain", "Gain"), "trainer_gain", specGainT),
      right = field(pageText(i18n, "max", "Max"), "trainer_angle_limit", specLimitT) },
    -- 2) Angle mode (Gain & Max)
    { name = pageText(i18n, "angle_mode", "Angle mode"),
      left = field(pageText(i18n, "gain", "Gain"), "angle_level_strength", specGain),
      right = field(pageText(i18n, "max", "Max"), "angle_level_limit", specLimit) },
    -- 3) Horizon mode (Gain only)
    { name = pageText(i18n, "horizon_mode", "Horizon mode"),
      left = field(pageText(i18n, "gain", "Gain"), "horizon_level_strength", specGain) }
  })
end

-- The write carries no profile index: the board stores the record in whichever profile is active
-- when it arrives. A profile switch after the read therefore refuses Save until the page has read
-- the active profile; the second value is the reason the host shows.
function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave(ctx)
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.saveRecord(ui, RECORD)
end

function M.onReload()
  if not Reader then return false end
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/flight_tuning/advanced/autolevel/help.lua")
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
  else ui.runtime = nil end
  Controls = nil
  Rows = nil
  Common = nil
  Reader = nil
  t = nil
end

ui.runtimeBase = nil
M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
