-- The look of a setup assistant's card, shared by the assistants built on card_flow.lua: a screen of
-- its own without the tool's header, a header box saying where the pilot is and opening the
-- overview, the card, a status line, and the footer with Back, Exit and Continue.
--
-- The measures are those of the helicopter setup (app/pages/helicopter_setup/view.lua), so the
-- assistants look alike; bin/alerts_setup/verify_frame.lua compares the two. That view cannot be
-- called from here: it draws from its own controller and its own nineteen steps.
--
-- Everything here only appends LVGL nodes to a list; what a button does comes with the call.
local M = {}

-- Where things go on a screen of this size. `rowH` is one row of the card, `labelW` the label
-- column, `editX`/`editW` the column the controls stand in.
function M.metrics(width, height)
  local large = width >= 700
  local controlH = large and 44 or width >= 480 and 32 or 26
  local formW = width - 10 - (large and 16 or 10)
  local labelW = large and 280 or math.floor(formW * 0.5)
  local statusY = height - controlH - (large and 40 or 27)
  return {
    width = width, height = height, large = large, controlH = controlH,
    cardTop = large and 50 or controlH + 3, cardBottom = statusY, statusY = statusY,
    footY = height - controlH - 6,
    textY = large and 56 or controlH + 6,
    rowH = large and 52 or height <= 272 and controlH + 2 or controlH + 6,
    labelX = 10, labelW = labelW, editX = 10 + labelW, editW = large and 270 or formW - labelW,
    -- The middle of a capital letter below the top of a small-font label.
    capMid = large and 11 or 6,
  }
end

local function textWidth(text, font)
  local size = lcd and lcd.sizeText
  if type(size) == "function" then
    local ok, w = pcall(size, text, font)
    if ok and type(w) == "number" then return w end
  end
  return #text * 9
end

local function label(all, x, y, w, h, text, color, font)
  all[#all + 1] = { type = "label", x = x, y = y, w = w, h = h, text = text, color = color, font = font or SMLSIZE }
end

local function button(all, m, palette, x, y, w, text, press, accent)
  all[#all + 1] = { type = "button", x = x, y = y, w = w, h = m.controlH, text = text, press = press,
    color = accent and palette.accent or palette.card, textColor = accent and palette.onAccent or palette.text }
end

local function stroke(all, x1, y1, x2, y2, color)
  all[#all + 1] = { type = "line", pts = { { x1, y1 }, { x2, y2 } }, color = color, thickness = 2 }
end

-- Appends everything around a card's own content. `s`:
--   title            the topic, or the assistant's name
--   card, place      the card's name and a text or function giving its place, "(2/6)"; both optional
--   counter          "Topic 1/5"; left out where the line is too short for it
--   onHeader         opens the overview; without it the header is plain text
--   status           text or function for the line above the footer; without it the caller appends the
--                    line itself (M.appendStatus)
--   back, exit, forward   { text =, press = }; the last two are optional
function M.append(all, m, palette, s)
  local width, large, controlH = m.width, m.large, m.controlH
  all[#all + 1] = { type = "rectangle", x = 0, y = 0, w = width, h = m.height, filled = true, color = palette.page }
  all[#all + 1] = { type = "rectangle", x = 6, y = m.cardTop, w = width - 12, h = m.cardBottom - m.cardTop,
    filled = true, color = palette.card }
  -- Back is first in the focus order, as in the helicopter setup.
  button(all, m, palette, 8, m.footY, math.floor(width * 0.22), s.back.text, s.back.press)
  if s.exit then
    local w = large and 160 or 100
    button(all, m, palette, math.floor((width - w) / 2), m.footY, w, s.exit.text, s.exit.press)
  end

  -- The header box runs to the right edge: the assistants on this frame have no `?` beside it.
  if s.onHeader then button(all, m, palette, 8, 2, width - 16, "", s.onHeader) end
  local nameX = s.onHeader and 18 or 10
  local arrowW = s.onHeader and (large and 12 or 9) or 0
  local arrowX = width - 18 - arrowW
  local font = large and MIDSIZE or SMLSIZE
  local counter, name = s.counter, s.card
  local place = s.place
  local placeText = type(place) == "function" and place() or place or ""
  -- Room for one digit more, since a switch on the card can add cards.
  local placeW = placeText ~= "" and textWidth(placeText .. "0", SMLSIZE) + 4 or 0
  local function fits(titleFont, withCounter, withName)
    local right = arrowX - (arrowW > 0 and 6 or 0) - (withCounter and counter and textWidth(counter, SMLSIZE) or 0)
    local used = nameX + textWidth(s.title, titleFont)
    if name then used = used + (large and 22 or 15) + (withName and textWidth(name .. " ", SMLSIZE) or 0) + placeW end
    return used + 8 <= right
  end
  -- Too long a line gives up the large font, then the counter, then the card's name.
  if name and not fits(font, true, true) then
    if large and fits(SMLSIZE, true, true) then font = SMLSIZE
    elseif fits(font, false, true) then counter = nil
    elseif large and fits(SMLSIZE, false, true) then font, counter = SMLSIZE, nil
    elseif fits(font, true, false) then name = ""
    else name, counter = "", nil end
  end
  local middle = 2 + math.floor(controlH / 2)
  local big = large and font == MIDSIZE
  local titleY = math.max(2, middle - (big and 21 or m.capMid))
  -- On the title's baseline: the small text sits lower beside the large font.
  local smallY = big and titleY + 15 or titleY
  local smallH = large and 24 or 18
  local titleW = textWidth(s.title, font)
  label(all, nameX, titleY, titleW + 4, large and 32 or 20, s.title, s.onHeader and palette.accentInk or palette.text, font)
  if name then
    local x, k = nameX + titleW + (large and 8 or 5), large and 5 or 4
    stroke(all, x, middle - k, x + k, middle, palette.muted)
    stroke(all, x + k, middle, x, middle + k, palette.muted)
    x = x + (large and 14 or 10)
    if name ~= "" then
      local w = textWidth(name .. " ", SMLSIZE)
      label(all, x, smallY, w, smallH, name, palette.muted)
      x = x + w
    end
    if placeW > 0 then label(all, x, smallY, placeW, smallH, place, palette.muted) end
  end
  if counter then
    local w = textWidth(counter, SMLSIZE)
    label(all, arrowX - (arrowW > 0 and 6 or 0) - w, smallY, w + 4, smallH, counter, palette.muted)
  end
  if s.onHeader then
    local k = math.floor(arrowW / 2)
    local up, down = middle - math.floor(k / 2), middle + math.floor(k / 2) + 1
    stroke(all, arrowX, up, arrowX + k, down, palette.accentInk)
    stroke(all, arrowX + k, down, arrowX + 2 * k, up, palette.accentInk)
  end
  if s.status then M.appendStatus(all, m, palette, s.status) end
end

-- The line above the footer: a text, or a function giving it.
function M.appendStatus(all, m, palette, status)
  label(all, 10, m.statusY, m.width - 20, m.large and 24 or 18, status, palette.muted)
end

-- The forward button, in the accent colour. Appended after the card's rows, so the wheel reaches it
-- after them.
function M.appendForward(all, m, palette, text, press)
  local w = math.floor(m.width * 0.30)
  button(all, m, palette, m.width - w - 8, m.footY, w, text, press, true)
end

-- A line of text across the card; returns the y below it. `h` is the height it was measured with;
-- without one the text may fill the card.
function M.appendText(all, m, palette, text, y, h)
  h = h or m.cardBottom - y
  label(all, m.labelX, y, m.width - 20, h, text, palette.muted)
  return y + h
end

-- Puts rows a settings page built (ui/controls.lua: per row a label, then its control, then a
-- divider) into the card's two columns and returns the y below them. Only the place and the label's
-- colour change: the control keeps its range, its getter and setter and what greys it.
function M.placeRows(all, m, palette, nodes, y)
  local top = y - m.rowH
  for i = 1, #nodes do
    local n = nodes[i]
    local kind = n.type
    if kind == "label" then
      top = top + m.rowH
      n.x, n.y, n.w = m.labelX, top + math.floor(m.controlH / 2) - m.capMid, m.labelW - 8
      n.color = palette.text
      all[#all + 1] = n
    elseif kind == "toggle" then
      -- EdgeTX gives a Lua switch its own size; it is centred on the row with that size.
      n.x, n.y = m.editX, top + math.floor((m.controlH - (m.large and 44 or 28)) / 2)
      n.w, n.h = m.large and 72 or 48, m.large and 44 or 28
      all[#all + 1] = n
    elseif kind ~= "rectangle" then
      n.x, n.y, n.w, n.h = m.editX, top, m.editW, m.controlH
      all[#all + 1] = n
    end
  end
  return top + m.rowH
end

-- The overview: every topic as a button, the one the pilot came from in the accent colour.
function M.appendOverview(all, m, palette, hint, names, current, choose)
  label(all, 10, m.textY, m.width - 20, m.large and 28 or 18, hint, palette.muted)
  local top, gap = m.textY + (m.large and 34 or 22), m.large and 8 or 4
  local w = math.floor((m.width - 20 - gap) / 2)
  for i = 1, #names do
    button(all, m, palette, 10 + (i - 1) % 2 * (w + gap), top + (i - 1) // 2 * (m.controlH + gap), w, names[i],
      function() choose(i) end, i == current)
    all[#all].font = SMLSIZE
  end
end

return M
