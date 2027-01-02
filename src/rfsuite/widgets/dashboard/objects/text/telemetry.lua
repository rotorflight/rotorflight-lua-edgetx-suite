local Render = {}

local Governor = _G.rfsuite.require("lib/governor.lua")

local boxConfigCache = setmetatable({}, { __mode = "k" })

local FAST_STATE_SOURCES = {
  pid_profile = "profile",
  rate_profile = "rateProfile",
  battery_profile = "batteryProfile",
  link = "lq",
  voltage = "voltage",
  rpm = "rpm",
  esc_temp = "escTemp",
  mcu_temp = "mcuTemp"
}

local function compileBoxConfig(box)
  local cfg = {
    source = box and box.source or nil,
    sourceDynamic = type(box and box.source) == "function",
    transform = box and box.transform or nil,
    transformDynamic = type(box and box.transform) == "function",
    decimals = box and box.decimals or nil,
    decimalsDynamic = type(box and box.decimals) == "function",
    unit = box and box.unit or nil,
    unitDynamic = type(box and box.unit) == "function",
    font = box and box.font or nil,
    fontDynamic = type(box and box.font) == "function",
    fontLowRes = box and box.font_lowres or nil,
    fontLowResDynamic = type(box and box.font_lowres) == "function",
    autoSizeChars = box and box.autosize_chars or nil,
    autoSizeCharsDynamic = type(box and box.autosize_chars) == "function",
    autoSizeFont = box and box.autosize_font or nil,
    autoSizeFontDynamic = type(box and box.autosize_font) == "function"
  }
  -- Whether the box can show an altitude: a source given as a function may resolve to one, a
  -- source named outright only if it is one. Only such a box reads the Altitude Unit setting.
  cfg.altitudeSource = cfg.sourceDynamic or cfg.source == "altitude" or cfg.source == "GAlt"
  boxConfigCache[box] = cfg
  return cfg
end

local function getBoxConfig(box)
  local cfg = box and boxConfigCache[box] or nil
  if cfg then return cfg end
  return compileBoxConfig(box)
end

local function mapSourceFast(source, state, utils)
  if type(source) ~= "string" then
    return nil
  end

  if source == "governor" then return Governor.reading(state) end
  if source == "fuel" then return utils.batteryLevel(state) end
  local stateKey = FAST_STATE_SOURCES[source]
  if stateKey and type(state) == "table" then
    local direct = state[stateKey]
    if direct ~= nil then
      return direct
    end
  end

  -- Everything else comes out of the derived snapshot: this runs per frame in the
  -- reactive sweep, where a probe is forbidden (see GEMINI.md, "Dashboard reactive
  -- closures"); the snapshot is rebuilt on the telemetry-read cadence.
  local derived = type(state) == "table" and state.derived or nil
  if derived ~= nil then
    return derived[source]
  end
  return nil
end

local function useFahrenheit()
  local prefs = type(_G) == "table" and _G.rfsuite and _G.rfsuite.preferences or nil
  local localizations = prefs and prefs.localizations or nil
  return tonumber(localizations and localizations.temperature_unit) == 1
end

-- Settings > Localization > Altitude Unit, 1 being feet. An altitude is a reading in metres; with
-- feet chosen the box prints it in whole feet. Read where the box is rendered, not per frame: a
-- change of the setting reloads the preferences and rebuilds the dashboard.
local FEET_PER_METRE = 3.28084

local function useFeet()
  local prefs = type(_G) == "table" and _G.rfsuite and _G.rfsuite.preferences or nil
  local localizations = prefs and prefs.localizations or nil
  return tonumber(localizations and localizations.altitude_unit) == 1
end

function Render.render(nodes, rect, box, state, themeCommon, utils)
  local cfg = getBoxConfig(box)
  local feet = cfg.altitudeSource and useFeet()
  local lastRaw = nil
  local lastSource = nil
  local lastUnit = nil
  local lastDecimals = nil
  local lastTransform = nil
  local cachedText = nil

  -- Where the box gives none of its parts as a function, its text goes by the reading alone: the units are settings, and
  -- saving one builds the dashboard again. So a reading that has not moved is seen as such before anything is worked out.
  local still = type(cfg.source) == "string"
    and not (cfg.unitDynamic or cfg.transformDynamic or cfg.decimalsDynamic)
  local lastRead = nil

  local textGetter = function()
    local source = cfg.source
    if cfg.sourceDynamic then
      source = utils.resolveValue(source, box, state)
    end

    local raw = source ~= nil and mapSourceFast(source, state, utils) or nil
    if still and raw == lastRead and cachedText ~= nil then return cachedText end
    local read = raw

    local unit = cfg.unit
    if cfg.unitDynamic then
      unit = utils.resolveValue(unit, box, state)
    end

    local isTemp = (source == "esc_temp" or source == "mcu_temp" or source == "temp_esc" or source == "temp_mcu")
    local isFahr = isTemp and useFahrenheit()
    if isTemp then
      if isFahr and type(raw) == "number" then
        raw = (raw * 9 / 5) + 32
        unit = "°F"
      else
        unit = "°C"
      end
    end
    local wholeFeet = feet and (source == "altitude" or source == "GAlt")
    if wholeFeet then
      if type(raw) == "number" then raw = raw * FEET_PER_METRE end
      unit = "ft"
    end

    local transform = cfg.transform
    if cfg.transformDynamic then
      transform = utils.resolveValue(transform, box, state)
    end
    raw = utils.applyTransform(raw, transform)

    local decimals = cfg.decimals
    if wholeFeet then
      decimals = nil
    elseif cfg.decimalsDynamic then
      decimals = utils.resolveValue(decimals, box, state)
    end

    if raw == lastRaw and source == lastSource and unit == lastUnit and decimals == lastDecimals and transform == lastTransform and cachedText ~= nil then
      lastRead = read
      return cachedText
    end

    lastRaw = raw
    lastSource = source
    lastUnit = unit
    lastDecimals = decimals
    lastTransform = transform

    local valueText = nil
    if source == "voltage" and themeCommon and type(themeCommon.formatVoltage) == "function" then
      local ok, res = pcall(themeCommon.formatVoltage, raw)
      if ok and res ~= nil then valueText = res end
    end

    if valueText == nil then
      valueText = utils.formatDisplayValue(raw, decimals)
      valueText = utils.appendUnit(valueText, unit)
    end

    valueText = utils.applyLowResMaxChars(valueText, box, state, "max_chars_lowres")
    cachedText = valueText or "--"
    lastRead = read
    return cachedText
  end

  -- Without autosize_chars the font never depends on the text, so a font that is not a function
  -- leaves nothing for a getter to answer. This getter calls textGetter, which the label's own
  -- text reference calls again on the same pass, so where the font is fixed the value is also
  -- computed once per pass instead of twice.
  local fontRef = nil
  if cfg.autoSizeChars == nil then
    fontRef = utils.staticFont(box, state, MIDSIZE)
  end
  if fontRef == nil then
    local lastFontText = nil
    local cachedFont = nil

    fontRef = function()
      local valueText = textGetter()
      if valueText == lastFontText and cachedFont ~= nil then
        return cachedFont
      end
      lastFontText = valueText

      local autoSizeChars = cfg.autoSizeChars
      if cfg.autoSizeCharsDynamic then
        autoSizeChars = utils.resolveValue(autoSizeChars, box, state)
      end

      if type(autoSizeChars) == "number" and type(valueText) == "string" and #valueText > autoSizeChars then
        local autoSizeFont = cfg.autoSizeFont
        if cfg.autoSizeFontDynamic then
          autoSizeFont = utils.resolveValue(autoSizeFont, box, state)
        end
        cachedFont = autoSizeFont or SMLSIZE
        return cachedFont
      end

      local valueFont = cfg.font
      if cfg.fontDynamic then
        valueFont = utils.resolveValue(valueFont, box, state)
      end
      if utils.isLowResolution(state) then
        local lowFont = cfg.fontLowRes
        if cfg.fontLowResDynamic then
          lowFont = utils.resolveValue(lowFont, box, state)
        end
        if lowFont ~= nil then
          valueFont = lowFont
        end
      end
      cachedFont = valueFont or MIDSIZE
      return cachedFont
    end
  end

  -- Compiled once, here where the box is rendered, rather than on every value change in the
  -- reactive sweep -- the argument for why that is the same answer is on Utils.renderThresholds.
  local renderSource = cfg.source
  if cfg.sourceDynamic then renderSource = utils.resolveValue(renderSource, box, state) end
  local renderIsTemp = (renderSource == "esc_temp" or renderSource == "mcu_temp" or
                        renderSource == "temp_esc" or renderSource == "temp_mcu")
  local compiledThresholds = utils.renderThresholds(box, state, renderIsTemp and useFahrenheit(), WHITE)

  local colorRef = utils.staticTextColor(box, state, WHITE)
  if colorRef == nil then
    local lastColorRaw = nil
    local cachedColor = nil
    local lastColorRead = nil
    colorRef = function()
      local source = cfg.source
      if cfg.sourceDynamic then
        source = utils.resolveValue(source, box, state)
      end
      local raw = source ~= nil and mapSourceFast(source, state, utils) or nil
      if still and raw == lastColorRead and cachedColor ~= nil then return cachedColor end
      local read = raw
      local isTemp = (source == "esc_temp" or source == "mcu_temp" or source == "temp_esc" or source == "temp_mcu")
      local isFahr = isTemp and useFahrenheit()
      if isTemp and isFahr and type(raw) == "number" then
        raw = (raw * 9 / 5) + 32
      end
      local transform = cfg.transform
      if cfg.transformDynamic then
        transform = utils.resolveValue(transform, box, state)
      end
      raw = utils.applyTransform(raw, transform)

      if raw == lastColorRaw and cachedColor ~= nil then
        lastColorRead = read
        return cachedColor
      end
      lastColorRaw = raw
      cachedColor = utils.resolveTextColor(box, state, WHITE, raw, isFahr, compiledThresholds)
      lastColorRead = read
      return cachedColor
    end
  end

  utils.pushLabel(
    nodes,
    rect.x + 4,
    utils.defaultValueY(rect, box),
    rect.w - 8,
    textGetter,
    colorRef,
    box.valuealign or box.titlealign or CENTER,
    fontRef
  )
end

return Render
