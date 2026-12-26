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
local Reader = nil
local t = nil

local function u16_to_s16(u)
  if u >= 0x8000 then
    return u - 0x10000
  else
    return u
  end
end

local function s16_to_u16(s)
  if s < 0 then return s + 0x10000 end
  return s
end

local function rateToDir(u16rate)
  return (u16_to_s16(u16rate) < 0) and 0 or 1
end

local function dirSign(d)
  return (d == 0) and -1 or 1
end

local function applyDirectionToRate(u16rate, dir01)
  if u16rate == nil then return nil end
  local s = u16_to_s16(u16rate)
  local mag = math.abs(s)
  local signed = mag * dirSign(dir01)
  return s16_to_u16(signed)
end

local RECORD = {
  key = "setup_mixer_swash",
  pageId = "setup_mixer_swash",
  reads = {
    { api = "mixer_config" },
    { api = "get_mixer_input_pitch", payload = { 2 } },
    { api = "get_mixer_input_roll", payload = { 1 } },
    { api = "get_mixer_input_collective", payload = { 4 } }
  },
  apply = function(_, records) return records end,
  show = function(ui, records)
    ui.config.swash_type = records.mixer_config.swash_type
    ui.config.main_rotor_dir = records.mixer_config.main_rotor_dir
    ui.config.ail_direction = rateToDir(records.get_mixer_input_roll.rate_stabilized_roll)
    ui.config.ele_direction = rateToDir(records.get_mixer_input_pitch.rate_stabilized_pitch)
    ui.config.col_direction = rateToDir(records.get_mixer_input_collective.rate_stabilized_collective)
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
  if not t then t = Common and Common.pageT("setup_mixer") or nil end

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

local function stepOf(name, change)
  local data = {}
  for key, value in pairs(ui.runtime.record[name]) do data[key] = value end
  change(data)
  return Reader.step(ui, RECORD, name, data)
end

local function getBaseTitle()
  return pageText(nil, "swash", "Swashplate")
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
    menu = true
  }
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Reading swashplate configuration..."), getBaseTitle())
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

  local displayTitle = getBaseTitle()

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(displayTitle, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  cursorY = cursorY + 10
  -- 1) Swashplate Type
  local swashTypeChoices = {
    { value = 0, label = pageText(i18n, "swash_none", "None") },
    { value = 1, label = pageText(i18n, "swash_direct", "Direct") },
    { value = 2, label = "CPPM 120" },
    { value = 3, label = "CPPM 135" },
    { value = 4, label = "CPPM 140" },
    { value = 5, label = "FPM 90 L" },
    { value = 6, label = "FPM 90 V" }
  }
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "swash_type", "Swashplate type"),
    swashTypeChoices,
    ui.config.swash_type,
    function(newVal)
      if not canEdit() then return end
      if ui.config.swash_type ~= newVal then
        ui.config.swash_type = newVal
        ui.dirty = true
      end
    end
  )

  -- 2) Rotor Direction
  local rotorDirChoices = {
    { value = 0, label = pageText(i18n, "cw", "CW") },
    { value = 1, label = pageText(i18n, "ccw", "CCW") }
  }
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "main_rotor_dir", "Main rotor direction"),
    rotorDirChoices,
    ui.config.main_rotor_dir,
    function(newVal)
      if not canEdit() then return end
      if ui.config.main_rotor_dir ~= newVal then
        ui.config.main_rotor_dir = newVal
        ui.dirty = true
      end
    end
  )

  -- 3) Aileron Direction
  local dirChoices = {
    { value = 0, label = pageText(i18n, "reversed", "Reversed") },
    { value = 1, label = pageText(i18n, "normal", "Normal") }
  }
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "aileron_direction", "Aileron direction"),
    dirChoices,
    ui.config.ail_direction,
    function(newVal)
      if not canEdit() then return end
      if ui.config.ail_direction ~= newVal then
        ui.config.ail_direction = newVal
        ui.dirty = true
      end
    end
  )

  -- 4) Elevator Direction
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "elevator_direction", "Elevator direction"),
    dirChoices,
    ui.config.ele_direction,
    function(newVal)
      if not canEdit() then return end
      if ui.config.ele_direction ~= newVal then
        ui.config.ele_direction = newVal
        ui.dirty = true
      end
    end
  )

  -- 5) Collective Direction
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "collective_direction", "Collective direction"),
    dirChoices,
    ui.config.col_direction,
    function(newVal)
      if not canEdit() then return end
      if ui.config.col_direction ~= newVal then
        ui.config.col_direction = newVal
        ui.dirty = true
      end
    end
  )
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.save(ui, RECORD, {
    steps = {
      stepOf("mixer_config", function(data)
        data.swash_type, data.main_rotor_dir = ui.config.swash_type, ui.config.main_rotor_dir
      end),
      stepOf("get_mixer_input_pitch", function(data)
        data.rate_stabilized_pitch = applyDirectionToRate(data.rate_stabilized_pitch, ui.config.ele_direction)
      end),
      stepOf("get_mixer_input_roll", function(data)
        data.rate_stabilized_roll = applyDirectionToRate(data.rate_stabilized_roll, ui.config.ail_direction)
      end),
      stepOf("get_mixer_input_collective", function(data)
        data.rate_stabilized_collective = applyDirectionToRate(data.rate_stabilized_collective, ui.config.col_direction)
      end)
    },
    -- Only a restart applies another swashplate type.
    reboot = ui.runtime.record.mixer_config.swash_type ~= ui.config.swash_type or Reader.unstored(ui, "mixer_config")
  })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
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
