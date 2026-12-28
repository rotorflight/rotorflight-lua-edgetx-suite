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
local t = nil
local Reader = nil
local RECORD = {
  key = "pid_profile",
  pageId = "flight_tuning_advanced_main_rotor",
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
  if not t then t = Common and Common.pageT("flight_tuning_advanced_main_rotor") or nil end
  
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
  return pageText(nil, "title", "Main Rotor")
end

local function formatValue(val, spec)
  val = tonumber(val) or 0
  local scale = spec.scale or 1
  local mult = spec.mult or 1
  local decimals = spec.decimals or 0
  
  local displayVal = (val * mult) / scale
  local fmt = "%." .. tostring(decimals) .. "f"
  return string.format(fmt, displayVal)
end

local function appendDualFieldRow(children, x, y, w, rowLabel, label1, key1, spec1, label2, key2, spec2, noSeparator)
  local rowH = (Controls and Controls.ROW_H) or 40
  local labelY = (Controls and Controls.labelY and Controls.labelY(y, rowH)) or (y + math.floor((rowH - 21) / 2))
  local cellTop = (Controls and Controls.controlY and Controls.controlY(y, rowH)) or (y + math.floor((rowH - 32) / 2))
  
  local editW1   = math.floor(w * 0.24)
  local labelW1  = math.floor(w * 0.14)
  local gap      = 8
  local labelGap = 4
  
  local xEdit1, xLabel1, mainW
  
  if label2 and key2 and spec2 then
    -- Traditional dual field coordinates
    mainW   = math.floor(w * 0.18)
    labelW1 = math.floor(w * 0.14)
    xLabel1 = x + mainW
    xEdit1  = xLabel1 + labelW1
  else
    -- Right-aligned single field coordinates
    xEdit1  = x + w - editW1 - 10
    xLabel1 = xEdit1 - labelW1
    mainW   = xLabel1 - x
  end
  
  -- Left main label
  children[#children + 1] = {
    type  = "label",
    x = x, y = labelY,
    w = mainW,
    text  = rowLabel,
    color = Palette.text,
    font  = SMLSIZE
  }
  
  -- Column 1
  children[#children + 1] = {
    type  = "label",
    x = xLabel1, y = labelY,
    w = labelW1 - labelGap,
    text  = label1,
    color = Palette.text,
    font  = SMLSIZE,
    align = RIGHT
  }
  
  local spec = spec1
  local rawMin = spec.min or 0
  local rawMax = spec.max or 1000
  local stepSize = spec.step or 1
  children[#children + 1] = {
    type = "numberEdit",
    x = xEdit1,
    y = cellTop,
    w = editW1,
    min = math.floor(rawMin / stepSize),
    max = math.ceil(rawMax / stepSize),
    active = function() return true end,
    get = function()
      local rVal = ui.config[key1] or rawMin
      if rVal < rawMin then rVal = rawMin end
      if rVal > rawMax then rVal = rawMax end
      return math.floor(rVal / stepSize)
    end,
    set = Reader.setter(ui, RECORD, function(val)
      local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
      if rVal < rawMin then rVal = rawMin end
      if rVal > rawMax then rVal = rawMax end
      ui.config[key1] = rVal
      ui.dirty = true
    end),
    display = function(val)
      local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
      return formatValue(rVal, spec) .. spec.suffix
    end
  }

  -- Column 2
  if label2 and key2 and spec2 then
    local labelW2 = math.floor(w * 0.14)
    local editW2  = math.floor(w * 0.24)
    local xLabel2 = xEdit1 + editW1 + gap
    local xEdit2  = xLabel2 + labelW2

    children[#children + 1] = {
      type  = "label",
      x = xLabel2, y = labelY,
      w = labelW2 - labelGap,
      text  = label2,
      color = Palette.text,
      font  = SMLSIZE,
      align = RIGHT
    }
    
    local specB = spec2
    local rawMinB = specB.min or 0
    local rawMaxB = specB.max or 1000
    local stepSizeB = specB.step or 1
    children[#children + 1] = {
      type = "numberEdit",
      x = xEdit2,
      y = cellTop,
      w = editW2,
      min = math.floor(rawMinB / stepSizeB),
      max = math.ceil(rawMaxB / stepSizeB),
      active = function() return true end,
      get = function()
        local rVal = ui.config[key2] or rawMinB
        if rVal < rawMinB then rVal = rawMinB end
        if rVal > rawMaxB then rVal = rawMaxB end
        return math.floor(rVal / stepSizeB)
      end,
      set = Reader.setter(ui, RECORD, function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMinB / stepSizeB)) * stepSizeB)
        if rVal < rawMinB then rVal = rawMinB end
        if rVal > rawMaxB then rVal = rawMaxB end
        ui.config[key2] = rVal
        ui.dirty = true
      end),
      display = function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMinB / stepSizeB)) * stepSizeB)
        return formatValue(rVal, specB) .. specB.suffix
      end
    }
  end

  if not noSeparator then
    children[#children + 1] = {
      type   = "rectangle",
      x = x, y = y + rowH,
      w = w, h = 1,
      color  = Palette.border, filled = true
    }
  end

  return rowH + 1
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading Main Rotor Settings"), getBaseTitle())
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
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 38)
  end

  -- Specs
  local specComp   = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0 }
  local specGain   = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0 }
  local specRatio  = { scale=1, mult=1, min=0, max=200, suffix="%", decimals=0 }
  local specCutoff = { scale=10, mult=1, min=0, max=250, suffix="Hz", decimals=1 }

  -- 1) Col. Pitch Compensation
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
    pageText(i18n, "collective_pitch_comp_short", "Col. Pitch Comp"), 
    "", "pitch_collective_ff_gain", specComp, 
    nil, nil, nil, false
  )

  -- 2) Cyclic Cross coupling - Gain
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
    pageText(i18n, "cyclic_cross_coupling", "Cyclic Cross coupling"), 
    pageText(i18n, "gain", "Gain"), "cyclic_cross_coupling_gain", specGain, 
    nil, nil, nil, true
  )

  -- 3) Cyclic Cross coupling - Ratio
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
    "", 
    pageText(i18n, "ratio", "Ratio"), "cyclic_cross_coupling_ratio", specRatio, 
    nil, nil, nil, true
  )

  -- 4) Cyclic Cross coupling - Cutoff
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
    "", 
    pageText(i18n, "cutoff", "Cutoff"), "cyclic_cross_coupling_cutoff", specCutoff, 
    nil, nil, nil, false
  )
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
  local help = loadModule("app/pages/flight_tuning/advanced/main_rotor/help.lua")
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
