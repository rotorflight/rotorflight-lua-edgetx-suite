local M = {}

local function loadModule(path)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local Palette = _G.rfsuite and _G.rfsuite.palette or loadModule("ui/palette.lua")

local function clamp01(v)
  local n = tonumber(v) or 0
  if n < 0 then return 0 end
  if n > 1 then return 1 end
  return n
end

-- The measured width and line height of a string in one font. `lcd.sizeText(text, flags)` is
-- the EdgeTX name and it takes the font flags, so the answer is for the font the label is
-- actually drawn in; it is not gated on a drawing context, so it may be called while the child
-- list is being built. The fallback is deliberately crude and only has to be safe on a build
-- that does not offer the call at all.
local function textSize(text, font, fallbackCharW, fallbackLineH)
  local fn = lcd and lcd.sizeText
  if type(fn) == "function" then
    local ok, tw, th = pcall(fn, tostring(text or ""), font)
    tw, th = tonumber(tw), tonumber(th)
    if ok and tw and th and th > 0 then
      return tw, th
    end
  end

  return #tostring(text or "") * fallbackCharW, fallbackLineH
end

-- The least that stands free between the message and the bar or the button under it.
local MESSAGE_GAP = 8

--- The longest prefix of `text` that still counts as `lines` lines, with an ellipsis on it.
--
-- Bisected rather than walked: `count` measures a whole string, and calling it once per
-- character on a long stack trace is the kind of loop this tool has a budget for. The cut is
-- moved back off a UTF-8 continuation byte, so a truncated string cannot end in half a
-- character on a locale that has any.
local ELLIPSIS = "..."

local function truncateToLines(text, lines, count)
  local best = ELLIPSIS
  local lo, hi = 0, #text
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local cut = mid
    while cut > 0 do
      local b = string.byte(text, cut + 1)
      if b and b >= 0x80 and b < 0xC0 then cut = cut - 1 else break end
    end
    local candidate = string.sub(text, 1, cut) .. ELLIPSIS
    if count(candidate) <= lines then
      best = candidate
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return best
end

function M.append(children, opts)
  if type(children) ~= "table" or type(opts) ~= "table" then return end

  local x = tonumber(opts.x) or 0
  local y = tonumber(opts.y) or 0
  local w = tonumber(opts.w) or 0
  local h = tonumber(opts.h) or 0
  if w <= 0 or h <= 0 then return end

  local title = tostring(opts.title or "Loading")
  local message = tostring(opts.message or "")
  -- `progress` is a number, or a function returning one. A function is read by the firmware on
  -- its own refresh pass, so a caller whose reads arrive one at a time can move the bar without
  -- clearing and rebuilding the whole scene for every step.
  local progressFn = type(opts.progress) == "function" and opts.progress or nil
  local progress = progressFn and clamp01(progressFn()) or clamp01(opts.progress)

  local action = type(opts.action) == "table" and opts.action or nil
  -- A question with more than one answer passes them all as `actions`, in the order they are
  -- drawn and focused. `action` stays the one-button form every other caller uses.
  local actions = type(opts.actions) == "table" and #opts.actions > 0 and opts.actions or nil
  local actionCount = actions and #actions or (action and 1 or 0)

  -- A box that reports no progress. A notice waiting to be acknowledged has none to
  -- report, and a bar sitting at zero or at full under it says something untrue; without
  -- one the box is the same shape, one row shorter.
  local showBar = opts.bar ~= false

  local boxW = math.min(420, math.max(220, w - 40))
  local innerW = boxW - 28

  -- Several buttons share one row while every label fits its share of it, and stand one under
  -- the other where one does not: a narrow screen with a long translated label. One button is
  -- the width it always had.
  local btnW = math.min(180, boxW - 32)
  local buttonRows = 1
  if actions and actionCount > 1 then
    btnW = math.floor((boxW - 32 - (actionCount - 1) * 8) / actionCount)
    for i = 1, actionCount do
      local labelW = textSize(actions[i].text, 0, 9, 20)
      if labelW + 16 > btnW then
        buttonRows = actionCount
      end
    end
    if buttonRows > 1 then
      btnW = math.min(180, boxW - 32)
    end
  end

  -- The title is drawn in MIDSIZE into `innerW` and wraps when it does not fit, while
  -- everything under it sat at a fixed offset from the top of the box -- so a title of two
  -- lines was drawn ON the message. Each extra line now moves the message, the bar and the
  -- button down by one line height and makes the box that much taller. A one-line title, which
  -- is what every caller in the tree passes, leaves `extra` at 0 and reproduces the geometry
  -- this file had before, arithmetic for arithmetic.
  local titleW, titleLineH = textSize(title, MIDSIZE, 12, 24)
  local titleLines = 1
  if innerW > 0 and titleW > innerW then
    titleLines = math.ceil(titleW / innerW)
  end
  local extra = (titleLines - 1) * titleLineH

  -- And the FIRST title line needs its own line height too. The message started a fixed 32 px
  -- below the top of the title, and 32 px is less than the MIDSIZE line height on the large
  -- font set: radio/src/fonts/CMakeLists.txt compiles fonts/lvgl/lrg for an 800 px target and
  -- its lv_font_en_L.c is generated at 33 ppem with .line_height = 42 (.base_line = 9), so the
  -- title's line box ran 10 px into the message's there -- and the default title has a
  -- descender to put in that overlap. `titleLineH` above is already the number to use: it is
  -- lv_font_get_line_height() of that font. The 32 px stays as the lower bound, so the font
  -- sets whose MIDSIZE already fits keep the spacing this box was drawn with -- lvgl/std
  -- declares 29 and lvgl/sml declares 23 -- and only the large set moves.
  local titleStep = math.max(32, titleLineH)
  local titleShift = titleStep - 32

  -- The message is given a fixed 68 px between its own top and whatever comes next -- one
  -- SMLSIZE line plus the gap this box is drawn with -- and one line is not what every
  -- caller passes. app/pages/logs/page.lua passes the message from i18n/en.lua that carries
  -- an explicit newline and a second sentence wider than the box, so the label is broken
  -- into three lines on the large font set and the last one reached into the progress bar;
  -- the ESC pages' safety warning is two lines on every set but the standard one. The label
  -- has a width and no height, so LVGL sizes it to its own text with LV_LABEL_LONG_WRAP,
  -- which breaks on a newline and on the width -- count both, the same way the title is
  -- counted above, and grow the box by the amount those lines do not fit in. Most of the
  -- multi-line cases still fit, and those do not move.
  local _, messageLineH = textSize("", SMLSIZE, 6, 14)
  -- `string.gmatch(s, ...)`, not `s:gmatch(...)`. Indexing a string needs the string
  -- metatable, and this tree does not rely on it having one: every other split here goes
  -- through the library form.
  --
  -- The words are walked rather than the width divided. A division answers "how many line
  -- widths of text is this", and LV_LABEL_LONG_WRAP breaks at word boundaries -- so every line
  -- that breaks early at a long word leaves slack the division does not see, and the count comes
  -- out LOW. It was low enough on a runtime error string to put the button on top of the text.
  -- A word wider than the line is broken inside the word, which the inner loop follows.
  local spaceW = textSize(" ", SMLSIZE, 6, 14)
  local function countMessageLines(text)
    local n = 0
    for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
      n = n + 1
      local used = 0
      for word in string.gmatch(line, "%S+") do
        local wordW = textSize(word, SMLSIZE, 6, 14)
        local add = used > 0 and spaceW + wordW or wordW
        if used > 0 and used + add > innerW then
          n = n + 1
          used = wordW
        else
          used = used + add
        end
        while innerW > 0 and used > innerW do
          n = n + 1
          used = used - innerW
        end
      end
    end
    return n
  end
  local messageLines = countMessageLines(message)
  -- The room the layout gives the message: from its own top to the top of the bar, which is
  -- where the button goes when there is no bar. Written as the difference of the two offsets
  -- this file already uses rather than as a number, so it stays correct if either moves.
  local messageTop = 10 + titleStep + extra
  local messageRoom = (110 + extra + titleShift) - messageTop
  local barBlock = showBar and 0 or -32
  local baseBoxH = (actionCount > 0 and 208 or 154) + (buttonRows - 1) * 40 + extra + barBlock + titleShift

  -- A message has no length of its own to rely on: a runtime error string is whatever was
  -- raised. The box grows by every line that does not fit in `messageRoom`, so past a certain
  -- length it grows off the bottom of the screen and takes the acknowledging button with it --
  -- and a modal whose only button is off-screen cannot be dismissed at all. Cap what is DRAWN
  -- instead. Nothing is lost by it: whoever raises one of these has already written the full
  -- text to the card log, so the short form here is a summary rather than the only copy.
  local maxLines = (h >= 400) and 6 or 3
  -- And never more lines than the box can grow by while still fitting on the screen, whatever
  -- the cap above says: the geometry is the hard constraint, the cap is the readable one.
  local roomForLines = math.floor((messageRoom + math.max(0, h - 16 - baseBoxH)) / messageLineH)
  if maxLines > roomForLines then maxLines = roomForLines end
  if maxLines < 1 then maxLines = 1 end

  if messageLines > maxLines then
    message = truncateToLines(message, maxLines, countMessageLines)
    messageLines = countMessageLines(message)
  end

  -- Lines that just fill the room leave nothing between their last row and the button, which then
  -- touches the descenders. The box grows by that gap as well, as far as the screen has the height
  -- for it: no line is given up for it.
  local over = messageLines * messageLineH - messageRoom
  local messageShift = math.max(0, over, math.min(over + MESSAGE_GAP, h - 16 - baseBoxH))
  local boxH = baseBoxH + messageShift
  local boxX = x + math.floor((w - boxW) / 2)
  -- Centred in the area it is given, the same way it is centred across. A fixed lift of 64 px
  -- has no screen-size term: on 800x480 it put the box 64 px above the centre, and on 480x320
  -- and 480x272 it pushed every box with a button up against the clamp below -- the box sat on
  -- the top edge with the rest of the screen empty under it.
  local boxY = y + math.floor((h - boxH) / 2)
  -- Centred, the box can only reach this clamp where the area is shorter than `baseBoxH + 16`:
  -- `roomForLines` above lets a message grow the box to `h - 16` at most, which centres at
  -- `y + 8` or further down. Where the area is that short the box cannot fit at all, and the clamp
  -- keeps its top -- the title -- inside the area and lets the bottom run past it instead.
  if boxY < y + 8 then
    boxY = y + 8
  end

  local barX = boxX + 16
  local barY = boxY + 110 + extra + titleShift + messageShift
  local barW = boxW - 32
  local barH = 16
  local fillW = math.floor((barW - 4) * progress + 0.5)

  children[#children + 1] = {
    type = "rectangle",
    x = boxX,
    y = boxY,
    w = boxW,
    h = boxH,
    color = Palette.background,
    filled = true
  }

  children[#children + 1] = {
    type = "label",
    x = boxX + 14,
    y = boxY + 10,
    w = innerW,
    text = title,
    color = Palette.text,
    font = MIDSIZE
  }

  children[#children + 1] = {
    type = "label",
    x = boxX + 14,
    y = boxY + messageTop,
    w = innerW,
    text = message,
    color = Palette.text,
    font = SMLSIZE
  }

  -- The track, and it needs a colour of its own. GREY_DEFAULT is exported to Lua only when
  -- LCD_DEPTH > 1 and COLORLCD is NOT defined (radio/src/lua/api_general.cpp), so on every
  -- radio this overlay can run on it is nil -- and a rectangle with no colour is drawn in
  -- COLOR_THEME_SECONDARY1, which is what the filled part uses. Track and fill were therefore
  -- the same colour, and the bar read as full from the first frame to the last.
  if showBar then
    children[#children + 1] = {
      type = "rectangle",
      x = barX,
      y = barY,
      w = barW,
      h = barH,
      color = Palette.progressTrack,
      filled = true
    }

    if progressFn then
      -- Always present, because its width is the firmware's to update. A width of 0 draws
      -- nothing, which is what the numeric path below gets by leaving the rectangle out.
      local fillMaxW, fillH = barW - 4, barH - 4
      children[#children + 1] = {
        type = "rectangle",
        x = barX + 2,
        y = barY + 2,
        w = math.max(1, fillW),
        h = fillH,
        color = Palette.accent,
        filled = true,
        size = function()
          return math.floor(fillMaxW * clamp01(progressFn()) + 0.5), fillH
        end
      }
    elseif fillW > 0 then
      children[#children + 1] = {
        type = "rectangle",
        x = barX + 2,
        y = barY + 2,
        w = fillW,
        h = barH - 4,
        color = Palette.accent,
        filled = true
      }
    end
  end

  -- An optional way out of the notice. A loading box normally has none, because there is
  -- nothing to decide while something is being read; a caller that CAN be left early -- a save
  -- whose settings are already stored, waiting on a flight controller that may never come back
  -- -- passes one, and it is drawn here so the box geometry stays in one place.
  if actionCount > 0 then
    local btnY = showBar and (barY + barH + 14) or barY
    local perRow = buttonRows > 1 and 1 or actionCount
    local rowX = boxX + math.floor((boxW - (perRow * btnW + (perRow - 1) * 8)) / 2)
    for i = 1, actionCount do
      local a = actions and actions[i] or action
      local slot = buttonRows > 1 and 0 or (i - 1)
      children[#children + 1] = {
        type = "button",
        x = rowX + slot * (btnW + 8),
        y = btnY + (buttonRows > 1 and (i - 1) * 40 or 0),
        w = btnW,
        h = 32,
        text = tostring(a.text or "OK"),
        press = type(a.press) == "function" and a.press or function() end
      }
    end
  end
end

-- A notice the pilot has to acknowledge: the same box, without a progress bar it has no
-- progress to put in, and with exactly one button. This exists so that nothing in the
-- tool has to reach for lvgl.message, which is a native modal outside the tool's own
-- run loop -- while one stands, run() is not reached, and which key or touch closes it
-- depends on whether anything focusable was created after it in the same build.
function M.appendNotice(children, opts)
  if type(opts) ~= "table" then return end

  local press = type(opts.press) == "function" and opts.press or function() end
  M.append(children, {
    x = opts.x,
    y = opts.y,
    w = opts.w,
    h = opts.h,
    title = opts.title,
    message = opts.message,
    bar = false,
    action = { text = opts.buttonText or "OK", press = press }
  })
end

return M
