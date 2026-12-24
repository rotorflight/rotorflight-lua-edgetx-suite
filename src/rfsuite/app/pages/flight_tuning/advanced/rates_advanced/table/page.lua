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
  pageId = "flight_tuning_advanced_rates_advanced_table",
  profile = "rate",
  reads = { { api = "rc_tuning" } },
  show = function(ui, record)
    for key, value in pairs(record) do ui.config[key] = value end
    ui.runtime.resetRates = false -- a table chosen before a Reload went with it, one that was saved is stored
  end
}

local RATE_TABLE_DEFAULTS = {
  [0] = { -- None
    rcRates_1 = 0, rcRates_2 = 0, rcRates_3 = 0, rcRates_4 = 0,
    rates_1 = 0, rates_2 = 0, rates_3 = 0, rates_4 = 0,
    rcExpo_1 = 0, rcExpo_2 = 0, rcExpo_3 = 0, rcExpo_4 = 0
  },
  [1] = { -- Betaflight
    rcRates_1 = 120, rcRates_2 = 120, rcRates_3 = 200, rcRates_4 = 203,
    rates_1 = 0, rates_2 = 0, rates_3 = 0, rates_4 = 1,
    rcExpo_1 = 0, rcExpo_2 = 0, rcExpo_3 = 0, rcExpo_4 = 0
  },
  [2] = { -- Raceflight
    rcRates_1 = 24, rcRates_2 = 24, rcRates_3 = 40, rcRates_4 = 50,
    rates_1 = 0, rates_2 = 0, rates_3 = 0, rates_4 = 0,
    rcExpo_1 = 0, rcExpo_2 = 0, rcExpo_3 = 0, rcExpo_4 = 0
  },
  [3] = { -- KISS
    rcRates_1 = 120, rcRates_2 = 120, rcRates_3 = 200, rcRates_4 = 250,
    rates_1 = 0, rates_2 = 0, rates_3 = 0, rates_4 = 0,
    rcExpo_1 = 0, rcExpo_2 = 0, rcExpo_3 = 0, rcExpo_4 = 0
  },
  [4] = { -- Actual
    rcRates_1 = 18, rcRates_2 = 18, rcRates_3 = 18, rcRates_4 = 50,
    rates_1 = 24, rates_2 = 24, rates_3 = 40, rates_4 = 50,
    rcExpo_1 = 0, rcExpo_2 = 0, rcExpo_3 = 0, rcExpo_4 = 0
  },
  [5] = { -- Quick
    rcRates_1 = 120, rcRates_2 = 120, rcRates_3 = 200, rcRates_4 = 250,
    rates_1 = 24, rates_2 = 24, rates_3 = 40, rates_4 = 104,
    rcExpo_1 = 0, rcExpo_2 = 0, rcExpo_3 = 0, rcExpo_4 = 0
  },
  [6] = { -- Rotorflight, the firmware's own defaults (src/main/pg/rates.c)
    rcRates_1 = 50, rcRates_2 = 50, rcRates_3 = 80, rcRates_4 = 100,
    rates_1 = 12, rates_2 = 12, rates_3 = 12, rates_4 = 12,
    rcExpo_1 = 40, rcExpo_2 = 40, rcExpo_3 = 50, rcExpo_4 = 0
  }
}

local RATE_TABLE_NAMES = {
  [0] = "NONE",
  [1] = "BETAFLIGHT",
  [2] = "RACEFLIGHT",
  [3] = "KISS",
  [4] = "ACTUAL",
  [5] = "QUICK",
  [6] = "ROTORFLIGHT"
}

local function newRuntime()
  return {
    fieldSetters = {},
    resetRates = false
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
  if not t then t = Common and Common.pageT("flight_tuning_rates") or nil end
  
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

local function getRatesTypeName(i18n, key)
  if key == "none" then return pageText(i18n, "none") end
  if key == "betaflight" then return pageText(i18n, "betaflight") end
  if key == "raceflight" then return pageText(i18n, "raceflight") end
  if key == "kiss" then return pageText(i18n, "kiss") end
  if key == "actual" then return pageText(i18n, "actual") end
  if key == "quick" then return pageText(i18n, "quick") end
  if key == "rotorflight" then return pageText(i18n, "rotorflight") end
  return key
end

-- The reset the pilot has confirmed: the defaults are the page's values from here on, so a save that fails and is pressed
-- again still carries them.
local function applyReset()
  if not ui.runtime.resetRates then return end
  for k, v in pairs(RATE_TABLE_DEFAULTS[ui.config.rates_type] or {}) do ui.config[k] = v end
  ui.runtime.resetRates = false
end

local function mergeConfig(record)
  for k in pairs(RATE_TABLE_DEFAULTS[6]) do record[k] = ui.config[k] end
  record.rates_type = ui.config.rates_type
end

local function getBaseTitle()
  return pageText(nil, "rate_table", "Rate Table")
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

  -- Help context
  ctx.ratesType = ui.config.rates_type or 6
  
  local ratesKeys = { "none", "betaflight", "raceflight", "kiss", "actual", "quick", "rotorflight" }
  local ratesOptions = {}
  for i = 0, 6 do
    ratesOptions[#ratesOptions + 1] = { label = getRatesTypeName(i18n, ratesKeys[i + 1]), value = i }
  end

  cursorY = cursorY + 10
  Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "rates_type"), ratesOptions, ui.config.rates_type or 6, Reader.setter(ui, RECORD, function(value)
    if ui.config.rates_type == value then return end
    ui.config.rates_type = value
    ui.runtime.resetRates = true
    ui.dirty = true
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end), { helpText = pageText(i18n, "table_help_p2") })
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
  if ui.runtime.resetRates then
    local ConfirmDialog = loadModule("ui/confirm_dialog.lua")
    if ConfirmDialog and type(ConfirmDialog.show) == "function" then
      ConfirmDialog.show({
        title = pageText(ctx and ctx.i18n, "warning_title", "@i18n(app.pages.flight_tuning_rates.warning_title)@"),
        message = pageText(ctx and ctx.i18n, "msg_reset_to_defaults", "@i18n(app.pages.flight_tuning_rates.msg_reset_to_defaults)@"),
        onConfirm = function()
          -- The question can stand across a profile switch: check again before the write goes out.
          local ready, reason = M.canSave()
          if not ready then
            if ctx and ctx.reportSave then ctx.reportSave({ ok = false, reason = reason or "loaded_data_missing" }) end
            return
          end
          applyReset()
          local ok, err = Reader.saveRecord(ui, RECORD, mergeConfig)
          -- Behind the question onSave has long returned: the reason goes to the host by itself.
          if not ok and ctx and ctx.reportSave then ctx.reportSave({ ok = false, reason = err or "write_failed" }) end
        end
      })
      return true
    end
  end

  applyReset()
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
