local Render = {}

-- The states' internal names, the same in every language: a theme's thresholds are matched against
-- them (stateKey below). What the box shows for a state stands in STATE_TEXT.
local GOVERNOR_LABELS = {
  [0] = "OFF",
  [1] = "IDLE",
  [2] = "SPOOLUP",
  [3] = "RECOVERY",
  [4] = "ACTIVE",
  [5] = "THROFF",
  [6] = "LOSTHS",
  [7] = "AUTOROT",
  [8] = "BAILOUT",
  [100] = "DISABLED",
  [101] = "DISARMED"
}

-- The texts the box shows, each a complete build marker. An installed package carries no language
-- bundle: the package builder writes the text in place of the marker, and it cannot follow a key
-- that is put together at run time -- such a text reaches the screen in English in every language.
-- So no key is assembled here (bin/dashboard/verify_governor_texts.lua). Behind the bar stands the
-- English text, for a source tree without a language context; the builder replaces it with the rest
-- of the marker, so an installed package does not carry it.
local STATE_TEXT = {
  [0] = "@i18n(widgets.governor.OFF|OFF)@",
  [1] = "@i18n(widgets.governor.IDLE|IDLE)@",
  [2] = "@i18n(widgets.governor.SPOOLUP|SPOOLUP)@",
  [3] = "@i18n(widgets.governor.RECOVERY|RECOVERY)@",
  [4] = "@i18n(widgets.governor.ACTIVE|ACTIVE)@",
  [5] = "@i18n(widgets.governor.THROFF|THR-OFF)@",
  [6] = "@i18n(widgets.governor.LOSTHS|LOST-HS)@",
  [7] = "@i18n(widgets.governor.AUTOROT|AUTOROT)@",
  [8] = "@i18n(widgets.governor.BAILOUT|BAILOUT)@",
  [100] = "@i18n(widgets.governor.DISABLED|DISABLED)@",
  [101] = "@i18n(widgets.governor.DISARMED|DISARMED)@"
}
local TEXT_UNKNOWN = "@i18n(widgets.governor.UNKNOWN|UNKNOWN)@"
local TEXT_MODE_OFF = "@i18n(widgets.governor.MODE_OFF|Gov. Off)@"
local TEXT_MODE_LIMIT = "@i18n(widgets.governor.MODE_LIMIT|Gov. Limit)@"

-- The flight controller's governor MODES, in the order it numbers them (govMode_e: NONE,
-- LIMIT, DIRECT, ELECTRIC, NITRO). Only the first two are named here, and only because they are
-- the two in which the board never runs a governor state machine at all: it leaves the state
-- sensor this box otherwise shows standing at THROTTLE_OFF for the whole flight, so the box
-- would report "throttle off" over a hovering helicopter. In DIRECT and above the state sensor
-- is maintained and is what the box should show, exactly as it does today.
local GOV_MODE_NONE = 0
local GOV_MODE_LIMIT = 1

-- Why the flight controller refuses to arm, by the bit it sets.
local ARMING_DISABLE_TEXT = {
  [0] = "@i18n(app.modules.fblstatus.arming_disable_flag_0|No Gyro)@",
  [1] = "@i18n(app.modules.fblstatus.arming_disable_flag_1|Fail Safe)@",
  [2] = "@i18n(app.modules.fblstatus.arming_disable_flag_2|RX Fail Safe)@",
  [3] = "@i18n(app.modules.fblstatus.arming_disable_flag_3|Bad RX Recovery)@",
  [4] = "@i18n(app.modules.fblstatus.arming_disable_flag_4|Box Fail Safe)@",
  [5] = "@i18n(app.modules.fblstatus.arming_disable_flag_5|Governor)@",
  [6] = "@i18n(app.modules.fblstatus.arming_disable_flag_6|RPM Signal)@",
  [7] = "@i18n(app.modules.fblstatus.arming_disable_flag_7|Throttle)@",
  [8] = "@i18n(app.modules.fblstatus.arming_disable_flag_8|Angle)@",
  [9] = "@i18n(app.modules.fblstatus.arming_disable_flag_9|Boot Grace Time)@",
  [10] = "@i18n(app.modules.fblstatus.arming_disable_flag_10|No Pre Arm)@",
  [11] = "@i18n(app.modules.fblstatus.arming_disable_flag_11|Load)@",
  [12] = "@i18n(app.modules.fblstatus.arming_disable_flag_12|Calibrating)@",
  [13] = "@i18n(app.modules.fblstatus.arming_disable_flag_13|CLI)@",
  [14] = "@i18n(app.modules.fblstatus.arming_disable_flag_14|CMS Menu)@",
  [15] = "@i18n(app.modules.fblstatus.arming_disable_flag_15|BST)@",
  [16] = "@i18n(app.modules.fblstatus.arming_disable_flag_16|MSP)@",
  [17] = "@i18n(app.modules.fblstatus.arming_disable_flag_17|Paralyze)@",
  [18] = "@i18n(app.modules.fblstatus.arming_disable_flag_18|GPS)@",
  [19] = "@i18n(app.modules.fblstatus.arming_disable_flag_19|Resc)@",
  [20] = "@i18n(app.modules.fblstatus.arming_disable_flag_20|RPM Filter)@",
  [21] = "@i18n(app.modules.fblstatus.arming_disable_flag_21|Reboot Required)@",
  [22] = "@i18n(app.modules.fblstatus.arming_disable_flag_22|DSHOT Bitbang)@",
  [23] = "@i18n(app.modules.fblstatus.arming_disable_flag_23|Acc Calibration)@",
  [24] = "@i18n(app.modules.fblstatus.arming_disable_flag_24|Motor Protocol)@",
  [25] = "@i18n(app.modules.fblstatus.arming_disable_flag_25|Override)@",
  [26] = "@i18n(app.modules.fblstatus.arming_disable_flag_26|Arm Switch)@"
}

-- The marker resolved. On an installed package it already is the text and is handed back as it
-- stands; from a source tree the widget's own language context looks the key up, and where that did
-- not load or does not have the key, the marker's own English is shown.
local function shown(state, text)
  if string.sub(text, 1, 6) ~= "@i18n(" then return text end
  local key, english = string.match(text, "^@i18n%(([^|]+)|(.+)%)@$")
  local i18n = state and state.i18n
  if type(i18n) == "table" and type(i18n.t) == "function" then
    local ok, translated = pcall(i18n.t, key, english)
    if ok and type(translated) == "string" and translated ~= "" then return translated end
  end
  return english
end

local function armingDisableFlagsToText(state)
  local rawFlags = state and state.armDisableFlags
  local flags = tonumber(rawFlags)
  if flags == nil and type(rawFlags) == "string" then
    flags = tonumber(rawFlags, 16)
  end
  if flags == nil then
    return nil
  end

  flags = math.floor(flags)
  if flags < 0 then
    flags = flags + 4294967296
  end
  if flags == 0 then
    return nil
  end

  local labels = {}
  for bitIndex = 0, 26 do
    local isSet = false
    if bit32 then
      isSet = bit32.band(flags, bit32.lshift(1, bitIndex)) ~= 0
    else
      isSet = (flags % (2 ^ (bitIndex + 1))) >= (2 ^ bitIndex)
    end
    if isSet then
      labels[#labels + 1] = shown(state, ARMING_DISABLE_TEXT[bitIndex])
    end
  end

  if #labels == 0 then
    return nil
  end

  return table.concat(labels, ",")
end

local function armFlagsToIsArmed(value)
  local numeric = tonumber(value)
  if numeric == nil then
    return nil
  end
  numeric = math.floor(numeric)
  if numeric == 1 or numeric == 3 then return true end
  if numeric == 0 or numeric == 2 then return false end
  return nil
end

local function resolveArmedState(state)
  local fromArmFlags = armFlagsToIsArmed(state and state.armFlags)
  if fromArmFlags ~= nil then
    return fromArmFlags
  end
  return state and state.armed == true
end

-- Whether the arm state was never read, or a reading was refused, with the model not known to be armed (`armedTaken`,
-- widgets/dashboard/runtime.lua): `armed` and the arm flags stand at their first values then and say nothing.
local function armUnknown(state)
  return state ~= nil and state.armedTaken == false and state.armed ~= true
end

-- The governor's state, nil until it was read (`governorSeen`): 0 is one of its states.
local function governorValue(state)
  return state and state.governorSeen ~= false and tonumber(state.governor) or nil
end

local function governorText(state)
  local disableReason = armingDisableFlagsToText(state)
  if disableReason then
    return disableReason
  end
  if armUnknown(state) then return "--" end

  local armed = resolveArmedState(state)
  if not armed then
    return shown(state, STATE_TEXT[101])
  end
  -- The mode decides before the state does, because in these two there is no state to read.
  -- The wording follows the configurator's own names for the modes, so that a pilot reads the
  -- same word here as on the page the mode was set on.
  local mode = tonumber(state and state.governorMode)
  if mode == GOV_MODE_NONE then
    return shown(state, TEXT_MODE_OFF)
  end
  if mode == GOV_MODE_LIMIT then
    return shown(state, TEXT_MODE_LIMIT)
  end
  local raw = governorValue(state)
  return shown(state, raw and STATE_TEXT[raw] or TEXT_UNKNOWN)
end

-- The internal name of the state governorText shows, reached by the same decisions in the same
-- order: UNKNOWN while the arm state was not read, DISARMED whenever the model is not armed, the mode's name in the two modes that keep no
-- state, else the state's own name. A theme's thresholds are matched against this name, which is
-- the same in every language, so the colour depends neither on the words of the bundle the theme
-- was built with nor on whether the box's text was translated at all. In the two modes the name
-- is MODE_OFF or MODE_LIMIT, so the state sensor's constant 0 does not match a threshold on OFF.
local function stateKey(state)
  if armUnknown(state) then return "UNKNOWN" end
  if not resolveArmedState(state) then
    return "DISARMED"
  end
  local mode = tonumber(state and state.governorMode)
  if mode == GOV_MODE_NONE then
    return "MODE_OFF"
  end
  if mode == GOV_MODE_LIMIT then
    return "MODE_LIMIT"
  end
  local raw = governorValue(state)
  return raw and GOVERNOR_LABELS[raw] or "UNKNOWN"
end

local function governorColor(state, box, utils, compiled)
  local armed = resolveArmedState(state)
  local value = governorValue(state)

  if type(box and box.thresholds) == "table" and #box.thresholds > 0 and utils and type(utils.resolveThresholdColor) == "function" then
    -- The state's internal name first, then the text the box shows, which keeps a theme that
    -- lists the displayed words working. While the box shows the reasons arming is blocked, that
    -- text is what it shows, so there the text comes first, as it always has. The second try is
    -- only worked out when the first has matched nothing.
    local reasons = armingDisableFlagsToText(state)
    local threshColor = utils.resolveThresholdColor(reasons or stateKey(state), box.thresholds, nil, false, box, state, nil, compiled)
    if threshColor == nil then
      local second = reasons and stateKey(state) or governorText(state)
      threshColor = utils.resolveThresholdColor(second, box.thresholds, nil, false, box, state, nil, compiled)
    end
    if threshColor ~= nil then
      return threshColor
    end
  end

  local defaultText = (utils and utils.resolveTextColor
    and utils.resolveTextColor(box, state, WHITE, nil, nil, compiled)) or (box and box.textcolor) or WHITE
  local warningColor = box and box.warningcolor or COLOR_THEME_WARNING or RED or defaultText
  local activeColor = box and box.activecolor or COLOR_THEME_PRIMARY1 or GREEN or defaultText
  if utils and utils.normalizeColor then
    warningColor = utils.normalizeColor(warningColor, defaultText)
    activeColor = utils.normalizeColor(activeColor, defaultText)
  end

  -- Nothing is drawn in the colour it stands on. A background given by name is compared as the colour it
  -- names; a word that names none equals no colour. A box that names no background stands on the white
  -- tile of objects/common.lua's drawContainer; `false` draws no tile, and what lies under it is not known.
  local background = box and box.bgcolor
  if background == nil then
    background = WHITE
  elseif type(background) == "string" and utils and utils.normalizeColor then
    background = utils.normalizeColor(background, -1)
  end
  if warningColor == background then warningColor = defaultText end
  if activeColor == background then activeColor = defaultText end

  if armUnknown(state) and not armingDisableFlagsToText(state) then
    return defaultText
  end
  if not armed then
    return warningColor
  end

  if value and value >= 4 and value <= 8 then
    -- A lost headspeed signal, in the colour a theme gives it. A theme that gives it none keeps the
    -- colour of a governor at work. In the two modes without a state the box shows the mode, so there
    -- the sensor's number is not asked.
    if value == 6 and box and box.lostsignalcolor ~= nil and stateKey(state) == "LOSTHS" then
      local lostColor = box.lostsignalcolor
      if utils and utils.normalizeColor then
        lostColor = utils.normalizeColor(lostColor, defaultText)
      end
      return lostColor == background and defaultText or lostColor
    end
    return activeColor
  end

  if value == 3 then
    return warningColor
  end

  return defaultText
end

-- The fonts a text steps down through where the box's own is too large for it, largest first.
local FONTS = {}
for _, name in ipairs({ "XXLSIZE", "XLSIZE", "DBLSIZE", "MIDSIZE", "STDSIZE", "SMLSIZE", "TINSIZE" }) do
  FONTS[#FONTS + 1] = _G[name] or (name == "STDSIZE" and 0 or nil)
end

-- `text` with its line breaks for a label `w` wide, and the number of lines. It breaks after a
-- blank, a comma or a hyphen and never inside a word: nil where a word is wider than the label.
local function brokenInto(text, w, font)
  local lines, line = {}, ""
  for piece in string.gmatch(text, "[^ ,%-]*[ ,%-]?") do
    if piece ~= "" then
      local longer = line .. piece
      if line ~= "" and lcd.sizeText(string.match(longer, "^(.-) ?$"), font) > w then
        lines[#lines + 1] = string.match(line, "^(.-) ?$")
        longer = piece
      end
      if longer == piece and lcd.sizeText(string.match(piece, "^(.-) ?$"), font) > w then return nil end
      line = longer
    end
  end
  lines[#lines + 1] = line
  return table.concat(lines, "\n"), #lines
end

-- `text` made to fit a space `w` by `h`: in the largest font, `own` or a smaller one, in which it
-- fits on as many lines as there is room for. Returns the text with its line breaks, the font and
-- the height it takes. What fits in no font is left to the label to wrap, in the smallest one and
-- without a height: a long list of reasons on a small box. Nil where `own` is none of FONTS.
local function fitted(text, w, h, own)
  local font
  for i = 1, #FONTS do
    if font ~= nil or FONTS[i] == own then
      font = FONTS[i]
      local textW, lineH = lcd.sizeText(text, font)
      if textW <= w and lineH <= h then return text, font, lineH end
      local most = math.floor(h / lineH)
      -- The blank at a break is not drawn: a text that fits can be that much wider than its lines.
      if textW <= most * (w + lcd.sizeText(" ", font)) then
        local broken, count = brokenInto(text, w, font)
        if broken and count <= most then return broken, font, count * lineH end
      end
    end
  end
  return font and text, font
end

function Render.render(nodes, rect, box, state, _, utils)
  -- Read on every frame by the getters below, so they need not ask whether it is there.
  state = state or {}
  local lastFlags = nil
  local lastArmFlags = nil
  local lastArmed = nil
  local lastTaken = nil
  local lastGov = nil
  local lastMode = nil
  local cachedText = nil

  local fontRef = utils.staticFont(box, state, 0, "font", "font_lowres")
  if fontRef == nil then
    fontRef = function()
      return utils.resolveFont(box, state, 0, "font", "font_lowres")
    end
  end
  local labelX, labelY, labelW = rect.x + 4, utils.defaultValueY(rect, box), rect.w - 8
  local fits = type(fontRef) == "number" and lcd ~= nil and type(lcd.sizeText) == "function"
  local drawnFont, drawnY = fontRef, labelY

  -- The words are as long as the language makes them, so the box makes room: a text wider than
  -- the label is drawn on more lines or in a smaller font, in what the caption leaves of the box.
  -- One that fits as it is keeps the font and the place the theme gave it.
  local function makeRoom(text)
    drawnFont, drawnY = fontRef, labelY
    local textW, ownH = lcd.sizeText(text, fontRef)
    if textW <= labelW then return text end
    local top, bottom = rect.y, rect.y + rect.h
    if box.title then
      -- The caption's place, as objects/common.lua's drawContainer finds it.
      local moved = utils.toNumber(utils.resolveValue(box.title_offset_y, box, state), 0)
      if utils.isLowResolution(state) then
        moved = utils.toNumber(utils.resolveValue(box.title_offset_y_lowres, box, state), moved)
      end
      if box.titlepos == "bottom" then
        bottom = bottom - 24 + moved
      else
        local _, captionH = lcd.sizeText("", utils.resolveFont(box, state, SMLSIZE, "titlefont", "titlefont_lowres"))
        top = top + 4 + moved + captionH
      end
    end
    local drawn, font, height = fitted(text, labelW, bottom - top, fontRef)
    if not drawn then return text end
    drawnFont, drawnY = font, top
    if height then
      -- Centred on the line the box's own font would have stood on, inside the space.
      drawnY = math.max(top, math.min(labelY + math.floor((ownH - height) / 2), bottom - height))
    end
    return drawn
  end

  local textGetter = function()
    local flags = state.armDisableFlags
    local armFlags = state.armFlags
    local armed = state.armed
    local gov = governorValue(state)
    local mode = state.governorMode

    local taken = state and state.armedTaken

    if flags == lastFlags and armFlags == lastArmFlags and armed == lastArmed and gov == lastGov
        and mode == lastMode and taken == lastTaken and cachedText ~= nil then
      return cachedText
    end

    lastFlags = flags
    lastArmFlags = armFlags
    lastArmed = armed
    lastTaken = taken
    lastGov = gov
    lastMode = mode

    local valueText = governorText(state)
    valueText = utils.applyLowResMaxChars(valueText, box, state, "max_chars_lowres")
    valueText = valueText or "--"
    cachedText = fits and makeRoom(valueText) or valueText
    return cachedText
  end

  -- Compiled once, here where the box is rendered, rather than on every value change in the
  -- reactive sweep -- the argument for why that is the same answer is on Utils.renderThresholds.
  local compiledThresholds = utils.renderThresholds(box, state, false, WHITE)

  -- The blocking reasons belong in this key too: while they are shown they are what the
  -- thresholds are matched against first, so a new reason can need a new colour.
  local lastColorFlags = nil
  local lastColorArmFlags = nil
  local lastColorArmed = nil
  local lastColorTaken = nil
  local lastColorGov = nil
  -- The mode belongs in this key as well as in the text one: where a box carries thresholds,
  -- governorColor matches them against the text, and the text now depends on the mode.
  local lastColorMode = nil
  local cachedColor = nil

  local colorGetter = function()
    local flags = state.armDisableFlags
    local armFlags = state.armFlags
    local armed = state.armed
    local gov = governorValue(state)
    local mode = state.governorMode

    local taken = state and state.armedTaken

    if flags == lastColorFlags and armFlags == lastColorArmFlags and armed == lastColorArmed
        and gov == lastColorGov and mode == lastColorMode and taken == lastColorTaken
        and cachedColor ~= nil then
      return cachedColor
    end

    lastColorFlags = flags
    lastColorArmFlags = armFlags
    lastColorArmed = armed
    lastColorTaken = taken
    lastColorGov = gov
    lastColorMode = mode

    cachedColor = governorColor(state, box, utils, compiledThresholds)
    return cachedColor
  end

  utils.pushLabel(nodes, labelX, labelY, labelW, textGetter, colorGetter, box.valuealign or box.titlealign or CENTER,
    fits and function() return drawnFont end or fontRef)
  if fits then
    -- The radio asks a label for its place before its text, so the place works the text out first.
    nodes[#nodes].pos = function()
      textGetter()
      return labelX, drawnY
    end
  end
end

return Render
