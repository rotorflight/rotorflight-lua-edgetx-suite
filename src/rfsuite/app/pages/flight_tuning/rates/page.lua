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
local RECORD = {
  key = "rc_tuning",
  pageId = "flight_tuning_rates",
  profile = "rate",
  reads = { { api = "rc_tuning", timeout = 5.0 } }
}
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
-- * scale / mult, the arithmetic used to display the raw values below. Stating them here is what keeps a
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
  -- Polar cyclic uses the pitch curve; keep the unedited roll bytes intact.
  { key = "cyclic", idx = 2 },
  { key = "yaw", idx = 3 },
  { key = "collective", idx = 4 }
}

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0,
  baseTitle = nil
}

local function ensureRuntime()
  if type(ui.runtime) ~= "table" then
    ui.runtime = {}
  end
end

local function ensureDeps()
  ensureRuntime()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_rates") or nil end
  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "rate" })
    end
    if type(ui.runtime) ~= "table" then
      ui.runtime = {}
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

local function getBaseTitle()
  local root = _G and _G.rfsuite
  local app = root and root.app or nil
  local title = nil
  if app and type(app.getPageTitle) == "function" then
    title = app.getPageTitle()
  end
  return title or "Rates"
end

local function prepare()
  ensureDeps()
  ui.baseTitle = ui.baseTitle or getBaseTitle()
  return Reader ~= nil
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

local function drawGrid(children, x, y, w, i18n, layoutParams, tableDef, rowsConfig, canEdit)
  local labelW, gap, cellW = getGridMetrics(w, #tableDef.cols)
  local cursorY = y
  local rowH = (layoutParams and layoutParams.rowH) or 44
  local rowLabelY = (layoutParams and layoutParams.rowLabelY) or 8
  local cellTop = (layoutParams and layoutParams.cellTop) or 4

  for i = 1, #rowsConfig do
    local rowDef = rowsConfig[i]
    local rowKey = rowDef.key
    local fieldIdx = rowDef.idx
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
      local cellX = x + labelW + ((j - 1) * (cellW + gap))
      
      if spec and not spec.disable then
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
            if isReadonly or not canEdit() then return end
            local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
            if rVal < rawMin then rVal = rawMin end
            if rVal > rawMax then rVal = rawMax end
            if ui.config[spec.apikey] == rVal then return end
            ui.config[spec.apikey] = rVal
            ui.dirty = true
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

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

-- MSP_SET_RC_TUNING carries no profile index: the board stores the record in whichever rate profile
-- is active when it arrives. A profile switch after the read therefore refuses Save until the page
-- has read the active profile; the second value is the reason the host shows.
function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.saveRecord(ui, RECORD)
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/flight_tuning/rates/help.lua")
  if type(help) == "function" then
    ctx.ratesType = ui.config.rates_type or 6
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end

function M.getViewState(requestRebuild, i18n)
  if not prepare() then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message"), ui.baseTitle)
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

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
  local profileDisplay = Reader.profile(ui, RECORD)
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

  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end
  cursorY = drawGrid(children, x, cursorY, w, i18n, layoutProfile, tableDef, rowsConfig, canEdit)
end

function M.wakeup(ctx)
  if not prepare() then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(ui.baseTitle, ctx and ctx.navButtons or nil)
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
end

function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  else
    ui.dirty = false
    ui.runtime = nil
  end
  ui.runtimeBase = nil
  ui.baseTitle = nil
  ui.loading = false
  ui.progress = 0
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
