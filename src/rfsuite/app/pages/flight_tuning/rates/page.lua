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
local MspRuntime = nil
local RcTuningApi = nil
local SavePipeline = nil
local LoadingOverlay = nil
local Sensors = nil
local Profile = nil
local t = nil

-- Every cell carries the limits of its own rate type, in the RAW units the MSP field uses.
-- Two sources, because the two disagree and each is binding somewhere:
--   * The flight controller trims roll, pitch and yaw to its own per-type table at the EEPROM
--     write every Save performs -- validateAndFixRatesSettings, src/main/config/config.c,
--     against ratesSettingLimits in src/main/fc/rc_rates.c -- so a cell above that is a value
--     the pilot reads back changed after a save. Its loop runs FD_ROLL..FD_YAW and stops short
--     of FD_COLL, so the collective row is not trimmed and that bound has to come from
--     somewhere else.
--   * The Rotorflight Configurator applies its own limits to the same fields
--     (src/js/tabs/rates.js, tab.initRatesSystem), which is what a pilot sees on the other tool.
-- Roll, pitch and yaw take the flight controller's, so a cell shows every value the board can
-- hold -- one set over the CLI or by the Tune Advisor's Apply above the Configurator's 1000 deg/s
-- included -- instead of drawing it at a lower ceiling that an edit could then only go below.
-- The collective takes the Configurator's.
-- Both are converted out of display units with this cell's own scale and mult -- raw = display
-- * scale / mult, the arithmetic parseValue below performs. Stating them here is what keeps a
-- cell inside the single byte the field occupies on the wire (tasks/msp/api/rc_tuning.lua,
-- FIELD_SPEC); without them the cell falls back to 0..1000. Rate type 0 drives nothing and its
-- cells are read-only, so they carry the byte's own range rather than a limit taken from a
-- curve that is never applied.
local RATE_TABLES = {
  [0] = { -- None
    nameKey = "none",
    cols = { "rc_rate", "rate", "expo" },
    fields = {
      {
        { apikey="rcRates_1", scale=1, min=0, max=255 },
        { apikey="rates_1", scale=1, min=0, max=255 },
        { apikey="rcExpo_1", scale=1, min=0, max=255 }
      },
      {
        { apikey="rcRates_2", scale=1, min=0, max=255 },
        { apikey="rates_2", scale=1, min=0, max=255 },
        { apikey="rcExpo_2", scale=1, min=0, max=255 }
      },
      {
        { apikey="rcRates_3", scale=1, min=0, max=255 },
        { apikey="rates_3", scale=1, min=0, max=255 },
        { apikey="rcExpo_3", scale=1, min=0, max=255 }
      },
      {
        { apikey="rcRates_4", scale=1, min=0, max=255 },
        { apikey="rates_4", scale=1, min=0, max=255 },
        { apikey="rcExpo_4", scale=1, min=0, max=255 }
      }
    }
  },
  [1] = { -- Betaflight
    nameKey = "betaflight",
    cols = { "rc_rate", "superrate", "expo" },
    fields = {
      {
        { apikey="rcRates_1", scale=100, min=1, max=255 },
        { apikey="rates_1", scale=100, min=0, max=90 },
        { apikey="rcExpo_1", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_2", scale=100, min=1, max=255 },
        { apikey="rates_2", scale=100, min=0, max=90 },
        { apikey="rcExpo_2", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_3", scale=100, min=1, max=255 },
        { apikey="rates_3", scale=100, min=0, max=90 },
        { apikey="rcExpo_3", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_4", scale=100, min=1, max=220 },
        { apikey="rates_4", scale=100, min=0, max=99 },
        { apikey="rcExpo_4", scale=100, min=0, max=100 }
      }
    }
  },
  [2] = { -- Raceflight
    nameKey = "raceflight",
    cols = { "rc_rate", "acroplus", "expo" },
    fields = {
      {
        { apikey="rcRates_1", scale=1, mult=10, min=1, max=200 },
        { apikey="rates_1", scale=1, min=0, max=255 },
        { apikey="rcExpo_1", scale=1, min=0, max=100 }
      },
      {
        { apikey="rcRates_2", scale=1, mult=10, min=1, max=200 },
        { apikey="rates_2", scale=1, min=0, max=255 },
        { apikey="rcExpo_2", scale=1, min=0, max=100 }
      },
      {
        { apikey="rcRates_3", scale=1, mult=10, min=1, max=200 },
        { apikey="rates_3", scale=1, min=0, max=255 },
        { apikey="rcExpo_3", scale=1, min=0, max=100 }
      },
      {
        { apikey="rcRates_4", scale=4, min=0, max=100 },
        { apikey="rates_4", scale=1, min=0, max=255 },
        { apikey="rcExpo_4", scale=1, min=0, max=100 }
      }
    }
  },
  [3] = { -- KISS
    nameKey = "kiss",
    cols = { "rc_rate", "rate", "rc_curve" },
    fields = {
      {
        { apikey="rcRates_1", scale=100, min=1, max=255 },
        { apikey="rates_1", scale=100, min=0, max=90 },
        { apikey="rcExpo_1", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_2", scale=100, min=1, max=255 },
        { apikey="rates_2", scale=100, min=0, max=90 },
        { apikey="rcExpo_2", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_3", scale=100, min=1, max=255 },
        { apikey="rates_3", scale=100, min=0, max=90 },
        { apikey="rcExpo_3", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_4", scale=100, min=1, max=255 },
        { apikey="rates_4", scale=100, min=0, max=99 },
        { apikey="rcExpo_4", scale=100, min=0, max=100 }
      }
    }
  },
  [4] = { -- Actual
    nameKey = "actual",
    cols = { "center_sensitivity", "max_rate", "expo" },
    fields = {
      {
        { apikey="rcRates_1", scale=1, mult=10, min=1, max=200 },
        { apikey="rates_1", scale=1, mult=10, min=0, max=200 },
        { apikey="rcExpo_1", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_2", scale=1, mult=10, min=1, max=200 },
        { apikey="rates_2", scale=1, mult=10, min=0, max=200 },
        { apikey="rcExpo_2", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_3", scale=1, mult=10, min=1, max=200 },
        { apikey="rates_3", scale=1, mult=10, min=0, max=200 },
        { apikey="rcExpo_3", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_4", scale=4, step=2, min=0, max=100 },
        { apikey="rates_4", scale=4, step=2, min=0, max=100 },
        { apikey="rcExpo_4", scale=100, min=0, max=100 }
      }
    }
  },
  [5] = { -- Quick
    nameKey = "quick",
    cols = { "rc_rate", "max_rate", "expo" },
    fields = {
      {
        { apikey="rcRates_1", scale=100, min=1, max=255 },
        { apikey="rates_1", scale=1, mult=10, min=0, max=200 },
        { apikey="rcExpo_1", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_2", scale=100, min=1, max=255 },
        { apikey="rates_2", scale=1, mult=10, min=0, max=200 },
        { apikey="rcExpo_2", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_3", scale=100, min=1, max=255 },
        { apikey="rates_3", scale=1, mult=10, min=0, max=200 },
        { apikey="rcExpo_3", scale=100, min=0, max=100 }
      },
      {
        { apikey="rcRates_4", scale=100, min=1, max=255 },
        { apikey="rates_4", scale=1, mult=4.807, min=0, max=208 },
        { apikey="rcExpo_4", scale=100, min=0, max=100 }
      }
    }
  },
  [6] = { -- Rotorflight
    nameKey = "rotorflight",
    cols = { "rate", "shape", "expo" },
    fields = {
      {
        { apikey="rcRates_1", scale=1, mult=5, min=2, max=200 },
        { apikey="rates_1", scale=1, min=0, max=100 },
        { apikey="rcExpo_1", scale=1, min=0, max=100 }
      },
      {
        { apikey="rcRates_2", scale=1, mult=5, min=2, max=200 },
        { apikey="rates_2", scale=1, min=0, max=100 },
        { apikey="rcExpo_2", scale=1, min=0, max=100 }
      },
      {
        { apikey="rcRates_3", scale=1, mult=5, min=2, max=200 },
        { apikey="rates_3", scale=1, min=0, max=100 },
        { apikey="rcExpo_3", scale=1, min=0, max=100 }
      },
      {
        { apikey="rcRates_4", scale=40, mult=5, step=2, min=0, max=200 },
        { apikey="rates_4", scale=1, min=0, max=127 },
        { apikey="rcExpo_4", scale=1, min=0, max=100 }
      }
    }
  }
}

local ROWS_STANDARD = {
  { key = "roll", idx = 1 },
  { key = "pitch", idx = 2 },
  { key = "yaw", idx = 3 },
  { key = "collective", idx = 4 }
}
local ROWS_POLAR = {
  { key = "cyclic", idx = 2, linkedIdx = 1 },
  { key = "yaw", idx = 3 },
  { key = "collective", idx = 4 }
}

local function newRuntime()
  return {
    readPending = false,
    requestRebuild = nil,
    fieldSetters = {},
    lastSessionSignature = nil
  }
end

local ui = {
  loaded = false,
  dirty = false,
  config = {},
  runtime = newRuntime(),
  loading = false,
  progress = 0,
  baseTitle = nil
}

local function ensureRuntime()
  if type(ui.runtime) ~= "table" then
    ui.runtime = newRuntime()
  end
end

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not RcTuningApi then RcTuningApi = loadModule("tasks/msp/api/rc_tuning.lua") end
  if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
  if not Sensors then Sensors = loadModule("lib/sensors.lua") end
  if not Profile then Profile = loadModule("lib/profile.lua") end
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

local function getRcConfig(session)
  if type(session) ~= "table" then return nil end
  if type(session.rc_tuning) ~= "table" then
    if type(session.rcTuning) == "table" then
      session.rc_tuning = session.rcTuning
    else
      session.rc_tuning = {}
    end
  end
  session.rcTuning = session.rc_tuning
  return session.rc_tuning
end

local function markDirty()
  ui.dirty = true
end

-- Formats a raw value into a display string based on scale and mult
local function formatValue(val, scale, mult)
  val = tonumber(val) or 0
  scale = tonumber(scale) or 1
  mult = tonumber(mult) or 1
  
  local displayVal = (val * mult) / scale
  
  if scale == 100 then
    return string.format("%.2f", displayVal)
  elseif scale == 10 then
    return string.format("%.1f", displayVal)
  elseif scale == 4 then
    return string.format("%.2f", displayVal)
  elseif scale == 40 then
    return string.format("%.2f", displayVal)
  else
    return string.format("%.0f", displayVal)
  end
end

-- Parses a string input back into a raw value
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
      -- Raw number from scroll wheel (increment/decrement)
      rawVal = math.floor(value + 0.5)
    elseif type(value) == "string" then
      -- Manual text entry
      rawVal = parseValue(value, spec.scale, spec.mult)
    else
      rawVal = tonumber(value) or 0
    end
    
    if ui.config[fieldName] == rawVal then return end
    ui.config[fieldName] = rawVal
    markDirty()
  end
  ui.runtime.fieldSetters[fieldName] = setter
  return setter
end

local function getLiveProfile()
  return Profile and Profile.getActiveRateProfile(1) or 1
end

local function buildSessionSignature()
  return tostring(getLiveProfile())
end

local function loadFromSession()
  local session = getSession()
  local rcConfig = getRcConfig(session)
  if not rcConfig then return end
  
  -- We don't have a specific FIELD_KEYS array since it's dynamic, 
  -- but we can just copy the whole dict.
  for k, v in pairs(rcConfig) do
    ui.config[k] = v
  end
end

local function getBaseTitle()
  local root = _G and _G.rfsuite
  local app = root and root.app or nil
  local title = nil
  if app and type(app.getPageTitle) == "function" then
    title = app.getPageTitle()
  end
  return title or "Rates"
end

local function queueRcRead(isAutoReload)
  if ui.runtime.readPending then return false, "read_pending" end
  ui.runtime.readComplete = false
  if not RcTuningApi or not MspRuntime or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end

  local mspState = MspRuntime.getState()
  if mspState.lastConnected == false then
    return false, "disconnected"
  end

  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then
    return false, "msp_queue_unavailable"
  end

  local readValid = type(getSession()) == "table"
  -- The profile this read is for; M.canSave holds the values on screen to it.
  local readProfile = getLiveProfile()
  ui.runtime.readPending = true
  if not isAutoReload then
    ui.loading = true
    ui.progress = 0
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end

  queue:add({
    command = RcTuningApi.command,
    simulatorResponse = RcTuningApi.simulatorResponse,
    timeout = 5.0,
    processReply = function(self, buf)
      local parsed = RcTuningApi.parse(buf)
      if type(parsed) ~= "table" then return Common.failPageRead(ui) end
      if parsed then
        local session = getSession()
        if session then
          local rcConfig = getRcConfig(session)
          for k, v in pairs(parsed) do
            rcConfig[k] = v
          end
          -- A pending edit is not read over: M.canSave refuses until it is resolved.
          if not ui.dirty then
            loadFromSession()
            ui.runtime.readProfile = readProfile
          end
          ui.runtime.readPending = false
          ui.loading = false
          ui.progress = 100
          ui.runtime.readComplete = readValid
          
          -- Rebuilt after every read: the heading's profile number, the rates type and the
          -- polar/standard rows are all decided in build.
          if type(ui.runtime.requestRebuild) == "function" then
            ui.runtime.requestRebuild()
          end
        end
      end
    end,
    errorHandler = function()
      readValid = false
      ui.runtime.readPending = false
      ui.loading = false
      ui.progress = 1
      if not isAutoReload and type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  })

  return true, nil
end

local function ensureLoaded()
  ensureRuntime()
  if ui.loaded then return end
  loadFromSession()
  ui.loaded = true
  ui.dirty = false
  ui.runtime.lastSessionSignature = buildSessionSignature()
  ui.baseTitle = getBaseTitle()
  queueRcRead(false)
end

local function queueRcWrite(session)
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or not RcTuningApi then
    return false, "msp_runtime_unavailable"
  end

  local rcConfig = getRcConfig(session)
  if not rcConfig then
    return false, "rc_config_unavailable"
  end

  return SavePipeline.start({
    pageId = "flight_tuning_rates",
    profileCheck = { expected = ui.runtime.readProfile, read = Profile and Profile.getActiveRateProfile },
    steps = {
      {
        label = "MSP_SET_RC_TUNING",
        command = RcTuningApi.writeCommand,
        payload = RcTuningApi.buildWritePayload(rcConfig)
      }
    },
    reboot = false,
    onSaved = function()
      -- Cleared only here: the pipeline calls onSaved once the flight controller has acknowledged the write and the EEPROM commit.
      ui.dirty = false
    end,
    onDone = function(result)
      if not ui.runtime then return end
      if result.saved then queueRcRead(true) end
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  })
end

local function applyConfigToSession(session)
  local rcConfig = getRcConfig(session)
  if not rcConfig then return nil end
  for k, v in pairs(ui.config) do
    rcConfig[k] = v
  end
  session.rc_tuning = rcConfig
  session.rcTuning = rcConfig
  return rcConfig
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

local function getColumnTitle(i18n, key)
  if key == "rc_rate" then return pageText(i18n, "rc_rate") end
  if key == "rate" then return pageText(i18n, "rate") end
  if key == "expo" then return pageText(i18n, "expo") end
  if key == "superrate" then return pageText(i18n, "superrate") end
  if key == "acroplus" then return pageText(i18n, "acroplus") end
  if key == "rc_curve" then return pageText(i18n, "rc_curve") end
  if key == "center_sensitivity" then return pageText(i18n, "center_sensitivity") end
  if key == "max_rate" then return pageText(i18n, "max_rate") end
  if key == "shape" then return pageText(i18n, "shape") end
  return key
end

local function getRowTitle(i18n, key)
  if key == "roll" then return pageText(i18n, "roll") end
  if key == "pitch" then return pageText(i18n, "pitch") end
  if key == "yaw" then return pageText(i18n, "yaw") end
  if key == "collective" then return pageText(i18n, "collective") end
  if key == "cyclic" then return pageText(i18n, "cyclic") end
  return key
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
    local headerText = string.upper(getColumnTitle(i18n, cols[i]))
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

local function drawGrid(children, x, y, w, i18n, layoutParams, tableDef, rowsConfig)
  local labelW, gap, cellW = getGridMetrics(w, #tableDef.cols)
  local cursorY = y
  local rowH = (layoutParams and layoutParams.rowH) or 44
  local rowLabelY = (layoutParams and layoutParams.rowLabelY) or 8
  local cellTop = (layoutParams and layoutParams.cellTop) or 4

  for i = 1, #rowsConfig do
    local rowDef = rowsConfig[i]
    local rowKey = rowDef.key
    local fieldIdx = rowDef.idx
    local linkedIdx = rowDef.linkedIdx
    local labelText = getRowTitle(i18n, rowKey)

    children[#children + 1] = {
      type = "label",
      x = x,
      y = cursorY + rowLabelY,
      w = labelW,
      text = labelText,
      color = Palette.text,
      font = layoutParams and layoutParams.rowFont or MIDSIZE
    }

    local rowFields = tableDef.fields[fieldIdx]
    for j = 1, #rowFields do
      local spec = rowFields[j]
      local linkedSpec = linkedIdx and tableDef.fields[linkedIdx] and tableDef.fields[linkedIdx][j]
      local cellX = x + labelW + ((j - 1) * (cellW + gap))
      
      if spec and not spec.disable then
        local rawVal = ui.config[spec.apikey] or 0
        local displayVal = formatValue(rawVal, spec.scale, spec.mult)

        local stepSize = spec.step or 1
        local rawMin = spec.min or 0
        local rawMax = spec.max or 1000
        local isReadonly = tonumber(ui.config.rates_type) == 0

        children[#children + 1] = {
          type = "numberEdit",
          x = cellX,
          y = cursorY + cellTop,
          w = cellW,
          min = math.floor(rawMin / stepSize),
          max = math.ceil(rawMax / stepSize),
          active = function() return not isReadonly end,
          get = function()
            if isReadonly then return 0 end
            local rVal = ui.config[spec.apikey] or rawMin
            if rVal < rawMin then rVal = rawMin end
            if rVal > rawMax then rVal = rawMax end
            return math.floor(rVal / stepSize)
          end,
          set = function(val)
            if isReadonly then return end
            local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
            if rVal < rawMin then rVal = rawMin end
            if rVal > rawMax then rVal = rawMax end
            local setter = getFieldSetter(spec.apikey, spec, linkedSpec and linkedSpec.apikey)
            setter(rVal)
          end,
          display = function(val)
            if isReadonly then return "0" end
            local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
            return formatValue(rVal, spec.scale, spec.mult)
          end
        }
      end
    end
    cursorY = cursorY + rowH
  end

  return cursorY
end

function M.isPageOpen()
  return true
end

function M.getHeaderActions()
  return { reload = true, save = true, help = true }
end

function M.onReload(ctx)
  if SavePipeline and SavePipeline.isActive() then return end
  local session = getSession()
  if session then
    loadFromSession()
    ui.dirty = false
    local signature = buildSessionSignature()
    if queueRcRead() then ui.runtime.lastSessionSignature = signature end
  end
  return true
end

-- MSP_SET_RC_TUNING carries no profile index: the board stores the record in whichever rate profile
-- is active when it arrives. A profile switch after the read therefore refuses Save until the page
-- has read the active profile; the second value is the reason the host shows.
function M.canSave()
  if ui.runtime == nil or ui.runtime.readComplete ~= true or ui.runtime.readPending then return false end
  if ui.runtime.readProfile == nil then return false end
  if getLiveProfile() ~= ui.runtime.readProfile then return false, "profile_changed" end
  return true
end

function M.onSave(ctx)
  if not M.canSave() then return false, "loaded_data_missing" end
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if SavePipeline and SavePipeline.isActive() then return false end
  local session = getSession()
  if session then
    applyConfigToSession(session)
  end
  local ok, err = queueRcWrite(session)
  if not ok then
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({
        title = pageText(ctx and ctx.i18n, "save_error_title", "Error"),
        message = tostring(err or "MSP write failed")
      })
    end
    return false
  end
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/flight_tuning/rates/help.lua")
  if type(help) == "function" then
    ctx.ratesType = ui.config.rates_type or 6
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end

function M.build(ctx)
  ensureDeps()
  ui.runtime.requestRebuild = ctx.requestRebuild
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  ensureLoaded()

  if ui.runtime.readPending and ui.loading then
    if LoadingOverlay then
      LoadingOverlay.append(children, {
        x = x, y = y, w = w, h = h,
        title = pageText(i18n, "loading_title"),
        message = pageText(i18n, "loading_message"),
        progress = ui.progress
      })
    end
    return
  end

  -- Never taken over while an edit is pending: the signature is what M.canSave holds the edit to.
  local sig = buildSessionSignature()
  if sig ~= ui.runtime.lastSessionSignature and not ui.dirty then
    loadFromSession()
    if queueRcRead() then ui.runtime.lastSessionSignature = sig end
  end

  local ratesType = ui.config.rates_type or 6 -- Default Rotorflight
  local tableDef = RATE_TABLES[ratesType]
  
  if not tableDef then
    children[#children + 1] = {
      type = "label",
      x = x, y = y + 20, w = w,
      text = "Unsupported rates type",
      color = Palette.warning,
      align = CENTER
    }
    return
  end

  local isPolar = ui.config.cyclic_polarity == 1
  local rowsConfig = isPolar and ROWS_POLAR or ROWS_STANDARD
  
  -- Update title
  local typeName = getRatesTypeName(i18n, tableDef.nameKey)
  ui.baseTitle = typeName .. " " .. pageText(i18n, "title")

  if ui.runtime and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(ui.baseTitle, M.getHeaderActions())
  end

  -- The profile the values on screen were read from; a pending edit keeps it after a switch.
  local profileDisplay = ui.runtime.readProfile or getLiveProfile()
  local sectionHeaderH = (Controls and Controls.STATIC_SECTION_H) or 38
  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    local headingTitle = string.format("%s #%d - %s", pageText(i18n, "title"), profileDisplay, typeName)
    Controls.appendStaticSectionHeader(children, x, cursorY, w, headingTitle)
    cursorY = cursorY + sectionHeaderH
  end

  local layoutProfile = getLayoutProfile(w, h)
  local headerH = drawColumnHeader(children, x, cursorY, w, i18n, layoutProfile, tableDef.cols)
  cursorY = cursorY + headerH + (layoutProfile.afterHeaderGap or 6)

  cursorY = drawGrid(children, x, cursorY, w, i18n, layoutProfile, tableDef, rowsConfig)
end

function M.wakeup(ctx)
  ensureDeps()
  ensureLoaded()
  if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
    ui.runtime.requestRebuild = ctx.requestRebuild
  end

  -- A switch is not read over a pending edit; M.canSave refuses until Reload reads the new profile.
  if ui.dirty then return end

  local signature = buildSessionSignature()
  -- Taken over only with a read sent under it: a read already out belongs to the old profile.
  if signature ~= ui.runtime.lastSessionSignature and queueRcRead(true) then -- Silent auto-reload
    ui.runtime.lastSessionSignature = signature
  end

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(ui.baseTitle or getBaseTitle(), ctx and ctx.navButtons or nil)
  end
end

function M.paint()
end

function M.handleEvent(eventData)
  return eventData
end

function M.closePage()
  if ui.dirty then
    -- We could implement auto-save here, but Ethos typically uses confirmation dialogs.
  end
  ui.loaded = false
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
  MspRuntime = nil
  RcTuningApi = nil
  SavePipeline = nil
  LoadingOverlay = nil
  Sensors = nil
  Profile = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
