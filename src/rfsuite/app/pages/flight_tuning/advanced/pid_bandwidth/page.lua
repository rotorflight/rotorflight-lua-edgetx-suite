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
  pageId = "flight_tuning_advanced_pid_bandwidth",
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
  if not t then t = Common and Common.pageT("flight_tuning_advanced_pid_bandwidth") or nil end
  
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
  return pageText(nil, "title", "PID Bandwidth")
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

local function getGridMetrics(w)
  local labelW = math.floor(w * 0.38)
  local gap = 8
  local cellW = math.floor((w - labelW - (gap * 2)) / 3)
  return labelW, gap, cellW
end

local function drawColumnHeader(children, x, y, w, i18n)
  local labelW, gap, cellW = getGridMetrics(w)
  local headerH = 34
  local headerLineY = 28
  local headerTextY = 0

  children[#children + 1] = {
    type = "rectangle",
    x = x, y = y + headerLineY,
    w = w, h = 1,
    color = Palette.border, filled = true
  }

  -- Whole keys: the package puts the language's word in only where it can read the key.
  local columns = { pageText(i18n, "roll", "Roll"), pageText(i18n, "pitch", "Pitch"), pageText(i18n, "yaw", "Yaw") }
  for i = 1, 3 do
    local cellX = x + labelW + ((i - 1) * (cellW + gap))
    local headerText = string.upper(columns[i])
    children[#children + 1] = {
      type = "label",
      x = cellX, y = y + headerTextY,
      w = cellW,
      text = headerText,
      color = Palette.text,
      font = SMLSIZE,
      align = CENTER
    }
  end

  return headerH
end

local function appendBandwidthRow(children, x, y, w, i18n, labelText, key0, key1, key2, spec)
  local rowH = (Controls and Controls.ROW_H) or 64
  local labelY = (Controls and Controls.labelY and Controls.labelY(y, rowH)) or (y + math.floor((rowH - 21) / 2))
  local cellTop = (Controls and Controls.controlY and Controls.controlY(y, rowH)) or (y + math.floor((rowH - 32) / 2))

  local labelW, gap, cellW = getGridMetrics(w)

  -- Row label
  children[#children + 1] = {
    type  = "label",
    x = x, y = labelY,
    w = labelW - 8,
    text  = labelText,
    color = Palette.text,
    font  = SMLSIZE
  }

  local keys = { key0, key1, key2 }
  local rawMin = spec.min or 0
  local rawMax = spec.max or 250
  local stepSize = spec.step or 1

  for i = 1, 3 do
    local key = keys[i]
    local cellX = x + labelW + ((i - 1) * (cellW + gap))
    
    children[#children + 1] = {
      type = "numberEdit",
      x = cellX,
      y = cellTop,
      w = cellW,
      min = math.floor(rawMin / stepSize),
      max = math.ceil(rawMax / stepSize),
      active = function() return true end,
      get = function()
        local rVal = ui.config[key] or rawMin
        if rVal < rawMin then rVal = rawMin end
        if rVal > rawMax then rVal = rawMax end
        return math.floor(rVal / stepSize)
      end,
      set = Reader.setter(ui, RECORD, function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
        if rVal < rawMin then rVal = rawMin end
        if rVal > rawMax then rVal = rawMax end
        ui.config[key] = rVal
        ui.dirty = true
      end),
      display = function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
        return formatValue(rVal, spec) .. spec.suffix
      end
    }
  end

  children[#children + 1] = {
    type   = "rectangle",
    x = x, y = y + rowH,
    w = w, h = 1,
    color  = Palette.border, filled = true
  }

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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading PID Bandwidth settings"), getBaseTitle())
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

  -- Column Headers: Roll, Pitch, Yaw
  cursorY = cursorY + drawColumnHeader(children, x, cursorY, w, i18n)

  -- Specs
  local specHz = { scale=1, mult=1, min=0, max=250, suffix="Hz", decimals=0 }

  -- 1) PID Bandwidth (gyro_cutoff_0 / 1 / 2)
  cursorY = cursorY + appendBandwidthRow(children, x, cursorY, w, i18n,
    pageText(i18n, "gyro_cutoff", "PID Bandwidth"),
    "gyro_cutoff_0", "gyro_cutoff_1", "gyro_cutoff_2", specHz
  )

  -- 2) D-term cut-off (dterm_cutoff_0 / 1 / 2)
  cursorY = cursorY + appendBandwidthRow(children, x, cursorY, w, i18n,
    pageText(i18n, "dterm_cutoff", "D-term cut-off"),
    "dterm_cutoff_0", "dterm_cutoff_1", "dterm_cutoff_2", specHz
  )

  -- 3) B-term cut-off (bterm_cutoff_0 / 1 / 2)
  cursorY = cursorY + appendBandwidthRow(children, x, cursorY, w, i18n,
    pageText(i18n, "bterm_cutoff", "B-term cut-off"),
    "bterm_cutoff_0", "bterm_cutoff_1", "bterm_cutoff_2", specHz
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
  local help = loadModule("app/pages/flight_tuning/advanced/pid_bandwidth/help.lua")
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

ui.runtimeBase = nil
M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
