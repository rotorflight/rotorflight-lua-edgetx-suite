local Render = {}

-- The next smaller font, for a total that does not fit its label in the box's own.
local SMALLER = {}
local function smaller(font, to)
  if font ~= nil and to ~= nil then SMALLER[font] = to end
end
smaller(XXLSIZE, DBLSIZE)
smaller(_G.XLSIZE, DBLSIZE)
smaller(DBLSIZE, MIDSIZE)
smaller(MIDSIZE, _G.STDSIZE or 0)
smaller(_G.STDSIZE or 0, SMLSIZE)
smaller(SMLSIZE, TINSIZE)

function Render.render(nodes, rect, box, state, _, utils)
  local lastSecs = nil
  local cachedText = nil
  -- Hours:minutes with an "h", as the Flight Log page and the Deck, Grid and Urban totals print
  -- it: without the unit, 12:34 would read like a flight's minutes:seconds.
  local textGetter = function()
    local val = (state and state.totalFlightSeconds) or 0
    if val == lastSecs and cachedText ~= nil then
      return cachedText
    end
    lastSecs = val
    local totalSecs = math.max(0, math.floor(tonumber(val) or 0))
    local valueText = string.format("%d:%02d h", math.floor(totalSecs / 3600), math.floor(totalSecs / 60) % 60)
    if utils and type(utils.applyLowResMaxChars) == "function" then
      valueText = utils.applyLowResMaxChars(valueText, box, state, "max_chars_lowres")
    end
    cachedText = valueText or "0:00 h"
    return cachedText
  end

  local fontRef = nil
  if utils and type(utils.staticFont) == "function" then
    fontRef = utils.staticFont(box, state, MIDSIZE, "font", "font_lowres")
  end
  if fontRef == nil then
    fontRef = function()
      if utils and type(utils.resolveFont) == "function" then
        return utils.resolveFont(box, state, MIDSIZE, "font", "font_lowres")
      end
      return (box and box.font) or MIDSIZE
    end
  end

  -- The "h" makes the total wider than the box was laid out for: where the total shown now does
  -- not fit the label, it is drawn one size smaller. Decided here, once per build, so no frame
  -- measures; a total that gains an hour digit while the page stands keeps the font until the
  -- next build.
  local labelW = rect.w - 8
  if type(fontRef) == "number" and SMALLER[fontRef] ~= nil and lcd and type(lcd.sizeText) == "function" then
    local ok, width = pcall(lcd.sizeText, textGetter(), fontRef)
    if ok and type(width) == "number" and width > labelW then
      fontRef = SMALLER[fontRef]
    end
  end

  -- Compiled once, here where the box is rendered, rather than on every value change in the
  -- reactive sweep -- the argument for why that is the same answer is on Utils.renderThresholds.
  local compiledThresholds = nil
  if utils and type(utils.renderThresholds) == "function" then
    compiledThresholds = utils.renderThresholds(box, state, false, WHITE)
  end

  local colorRef = nil
  if utils and type(utils.staticTextColor) == "function" then
    colorRef = utils.staticTextColor(box, state, WHITE)
  end
  if colorRef == nil then
    local lastColorSecs = nil
    local cachedColor = nil
    colorRef = function()
      local totalSecs = (state and state.totalFlightSeconds) or 0
      if totalSecs == lastColorSecs and cachedColor ~= nil then
        return cachedColor
      end
      lastColorSecs = totalSecs
      if utils and type(utils.resolveTextColor) == "function" then
        cachedColor = utils.resolveTextColor(box, state, WHITE, totalSecs, nil, compiledThresholds)
        return cachedColor
      end
      cachedColor = (box and box.textcolor) or WHITE
      return cachedColor
    end
  end

  if utils and type(utils.pushLabel) == "function" then
    utils.pushLabel(nodes, rect.x + 4, (utils.defaultValueY and utils.defaultValueY(rect, box)) or (rect.y + 4), labelW, textGetter, colorRef, box.valuealign or box.titlealign or CENTER, fontRef)
  end
end

return Render
