-- ui/tiles.lua
-- Pure tile rendering helpers: layout calculation, text wrapping, tile widget builder.

local Tiles = {}

local function loadModule(path)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local Palette = _G.rfsuite and _G.rfsuite.palette or loadModule("ui/palette.lua")

-- EdgeTX marks a focused button with a border and an outline in the focus colour and keeps its fill
-- (libui/etx_lv_theme.cpp, etx_std_ctrl_colors), so a focused tile's text stays the text colour.
local function resolveTileTextColor(isEnabled)
  if not isEnabled then
    return Palette.tileMuted
  end
  return Palette.text
end

local function textWidth(text, font)
  local fn = lcd and lcd.sizeText
  if type(fn) == "function" then
    local ok, w = pcall(fn, text, font)
    if ok and type(w) == "number" then return w end
  end
  return nil
end

-- Breaks `text` in two lines of at most `room` pixels each, or answers nil: behind a space or a hyphen of its own,
-- or with `parted` between two syllables, with a hyphen put in. Of the breaks that fit it is the one with the
-- shortest longer line. A step's number is not put on a line of its own here.
-- A syllable begins with its last consonant, or with letters that stay together: "sch", "ch", "st", "pr" and
-- their like. That is right for German and for the few English names.
-- "\195" is the first byte of a German umlaut.
local function breakToFit(text, font, room, parted)
  local best, bestW
  local function try(first, second)
    local w = math.max(textWidth(first, font) or 0, textWidth(second, font) or 0)
    if w <= room and (bestW == nil or w < bestW) then best, bestW = first .. "\n" .. second, w end
  end
  if not parted then
    for at, mark in string.gmatch(text, "()([ %-])") do
      local first = string.sub(text, 1, mark == "-" and at or at - 1)
      if not string.find(first, "^%d+%.$") then try(first, string.sub(text, at + 1)) end
    end
    return best
  end
  -- Only the places where each line can fit, by the length: the room in characters, and a little more.
  local low, chars = string.lower(text), #text * room / math.max(1, textWidth(text, font) or 1) * 1.15
  if #text > 2 * chars then return nil end
  for at in string.gmatch(low, "()[b-df-hj-np-tv-xz][aeiouy\195]") do
    if at <= chars + 3 and #text - at <= chars then
      local head = string.sub(low, 1, at)
      local first = string.find(head, "sch[lmnrw]?$") or string.find(head, "[cpt]h$") or string.find(head, "s[tp]$")
        or string.find(head, "[bdfgkpt][lr]$") or string.find(head, "ck$") or at
      head = string.sub(low, 1, first - 1)
      -- At least two letters of the word, one of them a vowel, stay on the first line.
      if string.find(head, "[aeiouy\195][^ %-]+$") or string.find(head, "[^ %-][aeiouy]$") then
        try(string.sub(text, 1, first - 1) .. "-", string.sub(text, first))
      end
    end
  end
  return best
end

-- A tile's name on two lines, and the font it is drawn in. More than eleven characters are broken at the space
-- nearest the middle, as long as both lines fit the tile; EdgeTX would break a longer word at any letter.
-- A smaller font at a space comes before a parted word.
local function formatTileText(text, room)
  if type(text) ~= "string" then return "", SMLSIZE end
  local len = string.len(text)
  local whole = textWidth(text, SMLSIZE)
  if len <= 11 and (whole or 0) <= room then return text, SMLSIZE end
  local bestSpace, mid = nil, math.floor(len / 2)
  for i in string.gmatch(text, "() ") do
    if bestSpace == nil or math.abs(i - mid) < math.abs(bestSpace - mid) then bestSpace = i end
  end
  if bestSpace then
    local first, second = string.sub(text, 1, bestSpace - 1), string.sub(text, bestSpace + 1)
    if math.max(textWidth(first, SMLSIZE) or 0, textWidth(second, SMLSIZE) or 0) <= room then
      return first .. "\n" .. second, SMLSIZE
    end
  elseif whole == nil or whole <= room then
    return text, SMLSIZE
  end
  for _, parted in ipairs({ false, true }) do
    for _, font in ipairs({ SMLSIZE, TINSIZE }) do
      local broken = breakToFit(text, font, room, parted)
      if broken then return broken, font end
    end
  end
  return text, TINSIZE
end

-- The line height of one font, measured. `lcd.sizeText(text, flags)` answers for the font the
-- label is drawn in and is not gated on a drawing context, so it may be called while the child
-- list is being built. The fallback only has to be safe on a build that does not offer the call.
function Tiles.lineHeight(font, fallback)
  local fn = lcd and lcd.sizeText
  if type(fn) == "function" then
    local ok, _, th = pcall(fn, "0", font)
    th = tonumber(th)
    if ok and th and th > 0 then
      return th
    end
  end
  return fallback
end

local BADGE_INSET = 3

-- A badge in the tile's top-right corner. Drawn only for a tile whose card data asked for
-- one, on top of the disabled grey rather than instead of it: a tile a pilot cannot press
-- because nothing answered on MSP and a tile locked because the craft is flying are two
-- different answers to "why can I not press this", and they stay two different pictures.
local function appendCornerBadge(children, x, y, size, text)
  local diameter = math.max(14, math.floor(size * 0.22))
  local radius = math.floor(diameter / 2)
  Tiles.appendBadge(children, x + size - BADGE_INSET - radius, y + BADGE_INSET + radius, radius, text)
end

-- The badge itself, placed by its CENTRE. Public because the same mark is drawn twice -- once
-- per locked tile, and once at the left of the armed strip ui/home.lua puts above the content
-- -- and two drawings of one badge would drift apart.
function Tiles.appendBadge(children, cx, cy, radius, text)
  -- `circle` takes its CENTRE in x/y, unlike every other element in this file:
  -- LvglWidgetRoundObject::setPos subtracts the radius before placing the object
  -- (lua/lua_lvgl_widget.cpp), and LvglWidgetCircle::build sets width and height from it.
  children[#children + 1] = {
    type = "circle",
    x = cx, y = cy, radius = radius,
    color = Palette.error,
    filled = true
  }

  local textH = Tiles.lineHeight(SMLSIZE, 14)
  children[#children + 1] = {
    type  = "label",
    x = cx - radius, y = cy - math.floor(textH / 2),
    w = radius * 2,
    text  = text,
    font  = SMLSIZE,
    color = Palette.accentText,
    align = CENTER
  }
end

-- The done mark: a green disc with a check drawn as two strokes. Drawn rather than written,
-- because the radio fonts carry no check-mark glyph.
local function appendDoneBadge(children, x, y, size)
  local diameter = math.max(14, math.floor(size * 0.22))
  local radius = math.floor(diameter / 2)
  local cx, cy = x + size - BADGE_INSET - radius, y + BADGE_INSET + radius
  children[#children + 1] = {
    type = "circle",
    x = cx, y = cy, radius = radius,
    color = Palette.ok,
    filled = true
  }
  local s = math.max(3, math.floor(radius * 0.55))
  children[#children + 1] = {
    type = "line",
    pts = { { cx - s, cy }, { cx - math.floor(s / 3), cy + math.floor(s * 2 / 3) }, { cx + s, cy - math.floor(s * 2 / 3) } },
    thickness = math.max(2, math.floor(radius / 4)),
    color = Palette.accentText
  }
end

function Tiles.computeColumns(width, minCardWidth, maxColumns)
  local cols = math.floor(width / minCardWidth)
  if cols < 1 then cols = 1 end
  if cols > maxColumns then cols = maxColumns end
  return cols
end

function Tiles.flattenRootCards(groups)
  local flat = {}
  for i = 1, #groups do
    local cards = groups[i].cards or {}
    for j = 1, #cards do flat[#flat + 1] = cards[j] end
  end
  return flat
end

-- Append LVGL widgets for a single tile into `children`.
-- LVGL handles focus/ENTER natively between button tiles via its built-in focus box.
-- `focused` is accepted for API compatibility but visual focus is handled by LVGL.
-- `badge` is the glyph of an optional corner badge, already resolved by the caller; nil draws
-- none. It is a string rather than a flag so this file stays a pure renderer with no i18n of
-- its own. `done` draws the done mark in the same corner when there is no badge.
-- `enabled` is a boolean, or a function the firmware asks on its own refresh pass: such a tile
-- enables and greys out where it stands, with nothing rebuilding the scene, so the tile the wheel
-- is on keeps the focus.
function Tiles.append(children, x, y, size, iconFile, text, focused, pressHandler, enabled, badge, done)
  local live = type(enabled) == "function"
  local isEnabled = enabled ~= false
  local active = live and enabled or function() return isEnabled end
  local press = isEnabled and pressHandler or nil
  if live and pressHandler then
    press = function(...)
      if enabled() then return pressHandler(...) end
    end
  end

  children[#children + 1] = {
    type  = "button",
    x = x, y = y, w = size, h = size,
    text  = "",
    -- Disabled tiles must be excluded from wheel focus traversal.
    active = active,
    press = press
  }

  if live then
    children[#children + 1] = {
      type = "rectangle", x = x + 1, y = y + 1, w = size - 2, h = size - 2,
      color = Palette.tile, filled = true,
      visible = function() return not enabled() end
    }
  elseif not isEnabled then
    children[#children + 1] = {
      type = "rectangle", x = x + 1, y = y + 1, w = size - 2, h = size - 2,
      color = Palette.tile, filled = true
    }
  end

  if iconFile then
    local iconSize = math.max(16, math.floor(size * 0.36))
    local iconX, iconY = x + math.floor((size - iconSize) / 2), y + math.max(5, math.floor(size * 0.08))
    children[#children + 1] = {
      type = "image",
      x = iconX, y = iconY,
      w = iconSize, h = iconSize,
      file = Palette.iconPath(iconFile)
    }
    -- A disabled tile's icon fades into the face: the face colour laid over it at the scheme's fade.
    -- A scheme with no fade draws nothing here.
    local fade = Palette.iconFade or 0
    if fade > 0 and (live or not isEnabled) then
      children[#children + 1] = {
        type = "rectangle", x = iconX, y = iconY, w = iconSize, h = iconSize,
        color = Palette.tile, filled = true, opacity = fade,
        visible = live and function() return not enabled() end or nil
      }
    end
  end

  local name, font = formatTileText(text, size - 8)
  children[#children + 1] = {
    type  = "label",
    x = x + 4,
    y = y + math.floor(size * 0.56),
    w = size - 8,
    text  = name,
    font  = font,
    color = live and function() return resolveTileTextColor(enabled()) end
      or resolveTileTextColor(isEnabled),
    align = CENTER
  }

  -- Last, so it is the topmost child and nothing above draws over it.
  if type(badge) == "string" and badge ~= "" then
    appendCornerBadge(children, x, y, size, badge)
  elseif done == true then
    appendDoneBadge(children, x, y, size)
  end
end

return Tiles
