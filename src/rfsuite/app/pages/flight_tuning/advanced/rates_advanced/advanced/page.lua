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
local t = nil
local Reader = nil
local RECORD = {
  key = "rc_tuning",
  pageId = "flight_tuning_advanced_rates_advanced_advanced",
  profile = "rate",
  reads = { { api = "rc_tuning" } },
}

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

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_rates_advanced_advanced") or nil end
  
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

local function getBaseTitle()
  return pageText(nil, "title", "Dynamics")
end

local function isAtLeastVersion(req)
  local session = getSession()
  local rawApiVersion = session and session.apiVersion
  if not rawApiVersion or rawApiVersion == "" or tostring(rawApiVersion) == "0" then
    return true -- default true if offline/simulator
  end
  return ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(rawApiVersion, req)
end

local function formatValue(val, scale, mult)
  val = tonumber(val) or 0
  scale = tonumber(scale) or 1
  mult = tonumber(mult) or 1
  
  local displayVal = (val * mult) / scale
  if scale == 10 then
    return string.format("%.1f", displayVal)
  else
    return string.format("%.0f", displayVal)
  end
end

local function parseValue(str, scale, mult)
  local num = tonumber(str)
  if not num then return 0 end
  scale = tonumber(scale) or 1
  mult = tonumber(mult) or 1
  return math.floor((num * scale) / mult + 0.5)
end

local function getFieldSetter(fieldName, spec)
  local setter = ui.runtime.fieldSetters[fieldName]
  if setter then return setter end
  setter = function(value)
    local rawVal
    if type(value) == "number" then
      rawVal = math.floor(value + 0.5)
    elseif type(value) == "string" then
      rawVal = parseValue(value, spec.scale, spec.mult)
    else
      rawVal = tonumber(value) or 0
    end
    
    if ui.config[fieldName] == rawVal then return end
    ui.config[fieldName] = rawVal
    ui.dirty = true
  end
  ui.runtime.fieldSetters[fieldName] = setter
  return setter
end

local function getGridMetrics(w, numCols)
  local labelMin = 140
  local labelMax = 180
  local gapMin = 3
  local gapMax = 8
  local cellMin = 54
  if w >= 700 then
    labelMin = 140
    labelMax = 200
    gapMin = 5
    gapMax = 10
    cellMin = 62
  end

  if Controls and type(Controls.computeGridMetrics) == "function" then
    local m = Controls.computeGridMetrics(w, numCols, {
      labelRatio = 0.24,
      labelMin = labelMin,
      labelMax = labelMax,
      gapMin = gapMin,
      gapMax = gapMax,
      cellMin = cellMin
    })
    return m.labelW, m.gap, m.cellW
  end
  local labelW = math.floor(w * 0.24)
  local gap = 8
  local cellW = math.floor((w - labelW - (gap * (numCols - 1))) / numCols)
  return labelW, gap, cellW
end

local function getLayoutProfile(w, h)
  local profile = {
    headerFont = SMLSIZE,
    headerTextY = 0,
    headerLineY = 24,
    headerH = 30,
    rowFont = SMLSIZE,
    rowH = 42,
    rowLabelY = 10,
    cellTop = 5,
    afterHeaderGap = 6
  }

  if w >= 700 then
    profile.headerFont = SMLSIZE
    profile.headerTextY = 2
    profile.headerLineY = 32
    profile.headerH = 38
    profile.rowFont = SMLSIZE
    profile.rowH = 50
    profile.rowLabelY = 10
    profile.cellTop = 3
    profile.afterHeaderGap = 6
  elseif w < 560 then
    profile.headerFont = SMLSIZE
    profile.headerTextY = 0
    profile.headerLineY = 22
    profile.headerH = 26
    profile.rowFont = SMLSIZE
    profile.rowH = 40
    profile.rowLabelY = 9
    profile.cellTop = 4
    profile.afterHeaderGap = 4
  end

  return profile
end

local function getDynamicsColumnTitle(i18n, key)
  if key == "roll" then return pageText(i18n, "roll") end
  if key == "pitch" then return pageText(i18n, "pitch") end
  if key == "yaw" then return pageText(i18n, "yaw") end
  if key == "col" then return pageText(i18n, "col") end
  return key
end

local function getDynamicsRowTitle(i18n, key)
  if key == "response_time" then return pageText(i18n, "response_time") end
  if key == "acc_limit" then return pageText(i18n, "acc_limit") end
  if key == "setpoint_boost_gain" then return pageText(i18n, "setpoint_boost_gain") end
  if key == "setpoint_boost_cutoff" then return pageText(i18n, "setpoint_boost_cutoff") end
  if key == "dyn_ceiling_gain" then return pageText(i18n, "dyn_ceiling_gain") end
  if key == "dyn_deadband_gain" then return pageText(i18n, "dyn_deadband_gain") end
  if key == "dyn_deadband_filter" then return pageText(i18n, "dyn_deadband_filter") end
  return key
end

local function drawColumnHeader(children, x, y, w, i18n, layout, cols)
  local labelW, gap, cellW = getGridMetrics(w, #cols)
  local headerFont = (layout and layout.headerFont) or MIDSIZE
  local headerTextY = (layout and layout.headerTextY) or 0
  local headerLineY = (layout and layout.headerLineY) or 28
  local headerH = (layout and layout.headerH) or 34

  children[#children + 1] = {
    type = "rectangle",
    x = x,
    y = y + headerLineY,
    w = w,
    h = 1,
    color = Palette.border,
    filled = true
  }

  for i = 1, #cols do
    local cellX = x + labelW + ((i - 1) * (cellW + gap))
    local headerText = string.upper(getDynamicsColumnTitle(i18n, cols[i]))
    children[#children + 1] = {
      type = "label",
      x = cellX,
      y = y + headerTextY,
      w = cellW,
      text = headerText,
      color = Palette.text,
      font = headerFont,
      align = CENTER
    }
  end
  return headerH
end

local DYNAMICS_TABLE = {
  cols = { "roll", "pitch", "yaw", "col" },
  fields = {
    -- row 1 (Response Time)
    { { apikey="response_time_1", scale=1, mult=1, min=0, max=250, suffix="ms" }, { apikey="response_time_2", scale=1, mult=1, min=0, max=250, suffix="ms" }, { apikey="response_time_3", scale=1, mult=1, min=0, max=250, suffix="ms" }, { apikey="response_time_4", scale=1, mult=1, min=0, max=250, suffix="ms" } },
    -- row 2 (Accel Limit)
    { { apikey="accel_limit_1", scale=1, mult=10, min=0, max=5000, suffix="°/s" }, { apikey="accel_limit_2", scale=1, mult=10, min=0, max=5000, suffix="°/s" }, { apikey="accel_limit_3", scale=1, mult=10, min=0, max=5000, suffix="°/s" }, { apikey="accel_limit_4", scale=1, mult=10, min=0, max=5000, suffix="°/s" } },
    -- row 3 (Setpoint boost gain)
    { { apikey="setpoint_boost_gain_1", scale=1, mult=1, min=0, max=250, suffix="" }, { apikey="setpoint_boost_gain_2", scale=1, mult=1, min=0, max=250, suffix="" }, { apikey="setpoint_boost_gain_3", scale=1, mult=1, min=0, max=250, suffix="" }, { apikey="setpoint_boost_gain_4", scale=1, mult=1, min=0, max=250, suffix="" } },
    -- row 4 (Setpoint boost cutoff)
    { { apikey="setpoint_boost_cutoff_1", scale=1, mult=1, min=0, max=250, suffix="Hz" }, { apikey="setpoint_boost_cutoff_2", scale=1, mult=1, min=0, max=250, suffix="Hz" }, { apikey="setpoint_boost_cutoff_3", scale=1, mult=1, min=0, max=250, suffix="Hz" }, { apikey="setpoint_boost_cutoff_4", scale=1, mult=1, min=0, max=250, suffix="Hz" } },
    -- row 5 (Dynamic ceiling gain)
    { nil, nil, { apikey="yaw_dynamic_ceiling_gain", scale=1, mult=1, min=0, max=250, suffix="" }, nil },
    -- row 6 (Dynamic deadband gain)
    { nil, nil, { apikey="yaw_dynamic_deadband_gain", scale=1, mult=1, min=0, max=250, suffix="" }, nil },
    -- row 7 (Dynamic deadband filter)
    { nil, nil, { apikey="yaw_dynamic_deadband_filter", scale=10, mult=1, min=0, max=250, suffix="Hz" }, nil }
  }
}

local function drawGrid(children, x, y, w, i18n, layoutParams, rowsConfig)
  local labelW, gap, cellW = getGridMetrics(w, #DYNAMICS_TABLE.cols)
  local cursorY = y
  local rowH = (layoutParams and layoutParams.rowH) or 44
  local rowLabelY = (layoutParams and layoutParams.rowLabelY) or 8
  local cellTop = (layoutParams and layoutParams.cellTop) or 4

  for i = 1, #rowsConfig do
    local rowDef = rowsConfig[i]
    local rowKey = rowDef.key
    local fieldIdx = rowDef.idx
    local labelText = getDynamicsRowTitle(i18n, rowKey)

    children[#children + 1] = {
      type = "label",
      x = x,
      y = cursorY + rowLabelY,
      w = labelW,
      text = labelText,
      color = Palette.text,
      font = layoutParams and layoutParams.rowFont or MIDSIZE
    }

    local rowFields = DYNAMICS_TABLE.fields[fieldIdx]
    for j = 1, #DYNAMICS_TABLE.cols do
      local spec = rowFields[j]
      local cellX = x + labelW + ((j - 1) * (cellW + gap))
      
      if spec then
        local rawVal = ui.config[spec.apikey] or 0
        local stepSize = spec.step or 1
        local rawMin = spec.min or 0
        local rawMax = spec.max or 1000

        children[#children + 1] = {
          type = "numberEdit",
          x = cellX,
          y = cursorY + cellTop,
          w = cellW,
          min = math.floor(rawMin / stepSize),
          max = math.ceil(rawMax / stepSize),
          active = function() return true end,
          get = function()
            local rVal = ui.config[spec.apikey] or rawMin
            if rVal < rawMin then rVal = rawMin end
            if rVal > rawMax then rVal = rawMax end
            return math.floor(rVal / stepSize)
          end,
          set = Reader.setter(ui, RECORD, function(val)
            local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
            if rVal < rawMin then rVal = rawMin end
            if rVal > rawMax then rVal = rawMax end
            local setter = getFieldSetter(spec.apikey, spec)
            setter(rVal)
          end),
          display = function(val)
            local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
            return formatValue(rVal, spec.scale, spec.mult) .. spec.suffix
          end
        }
      end
    end
    cursorY = cursorY + rowH
  end

  return cursorY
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
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 38)
  end

  local rowsConfig = {
    { key = "response_time", idx = 1 },
    { key = "acc_limit", idx = 2 }
  }

  if isAtLeastVersion({12, 0, 8}) then
    rowsConfig[#rowsConfig + 1] = { key = "setpoint_boost_gain", idx = 3 }
    rowsConfig[#rowsConfig + 1] = { key = "setpoint_boost_cutoff", idx = 4 }
    rowsConfig[#rowsConfig + 1] = { key = "dyn_ceiling_gain", idx = 5 }
    rowsConfig[#rowsConfig + 1] = { key = "dyn_deadband_gain", idx = 6 }
    rowsConfig[#rowsConfig + 1] = { key = "dyn_deadband_filter", idx = 7 }
  end

  local layoutProfile = getLayoutProfile(w, h)
  local headerH = drawColumnHeader(children, x, cursorY, w, i18n, layoutProfile, DYNAMICS_TABLE.cols)
  cursorY = cursorY + headerH + (layoutProfile.afterHeaderGap or 6)

  cursorY = drawGrid(children, x, cursorY, w, i18n, layoutProfile, rowsConfig)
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
  ApiVersion = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
