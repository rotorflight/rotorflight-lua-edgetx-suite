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
local Common = nil
local t = nil
local Reader = nil
local RECORD = {
  key = "rc_tuning",
  pageId = "flight_tuning_advanced_rates_advanced_cyclic_behaviour",
  profile = "rate",
  reads = { { api = "rc_tuning" } },
}

local CYCLIC_RING_DEFAULT = 150

local function newRuntime()
  return {
    fieldSetters = {},
  }
end

local ui = {
  dirty = false,
  config = {},
  runtime = newRuntime(),
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_rates_advanced_cyclic_behaviour") or nil end
  
  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "rate" })
    end
    if type(ui.runtime) ~= "table" then
      ui.runtime = newRuntime()
    end
    if getmetatable(ui.runtime) == nil then
      setmetatable(ui.runtime, { __index = ui.runtimeBase })
    end
  end
end

local function pageText(i18n, key, fallback)
  if t then
    local translated = t(i18n, key)
    if translated ~= nil and translated ~= "" and translated ~= key then
      return translated
    end
  end
  return fallback or key
end

local function mergeConfig(record)
  record.cyclic_polarity = ui.config.cyclic_polarity
  record.cyclic_ring = ui.config.cyclic_ring
end

local function getBaseTitle()
  return pageText(nil, "title", "Cyclic Behaviour")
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message"), getBaseTitle())
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n
  
  local title = getBaseTitle()
  -- The profile the values on screen were read from; a pending edit keeps it after a switch.
  local profile = Reader.profile(ui, RECORD)
  local displayTitle = string.format("%s #%d", title, profile)

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  cursorY = cursorY + 10

  -- 1) Polar Coordinates Switch
  local polarValue = (tonumber(ui.config.cyclic_polarity) or 0) == 1
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, pageText(i18n, "cyclic_polarity"), polarValue, Reader.setter(ui, RECORD, function(nextBool)
    ui.config.cyclic_polarity = nextBool and 1 or 0
    ui.dirty = true
  end), { helpText = pageText(i18n, "help_p1") })

  -- 2) Cyclic Ring Switch
  local ringValue = tonumber(ui.config.cyclic_ring) or 0
  local ringEnabled = ringValue > 0
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, pageText(i18n, "cyclic_ring"), ringEnabled, Reader.setter(ui, RECORD, function(nextBool)
    if nextBool then
      if (tonumber(ui.config.cyclic_ring) or 0) <= 0 then
        ui.config.cyclic_ring = CYCLIC_RING_DEFAULT
      end
    else
      ui.config.cyclic_ring = 0
    end
    ui.dirty = true
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end), { helpText = pageText(i18n, "help_p2") })

  -- 3) Cyclic Ring % Number Field (only if Ring is enabled)
  if ringEnabled then
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "cyclic_ring_value"), {
      helpText = pageText(i18n, "help_p3"),
      min = 50,
      max = 250,
      step = 1,
      suffix = "%",
      get = function()
        return tonumber(ui.config.cyclic_ring) or CYCLIC_RING_DEFAULT
      end,
      set = Reader.setter(ui, RECORD, function(val)
        ui.config.cyclic_ring = val
        ui.dirty = true
      end)
    })
  end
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
  return Reader.saveRecord(ui, RECORD, mergeConfig)
end

function M.onReload()
  if not Reader then return false end
  Reader.reload(ui, RECORD)
  return true
end


function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  else ui.runtime = nil end
  Controls = nil
  Common = nil
  Reader = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
