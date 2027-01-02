-- ui/field_rows.lua
-- The rows of a page that hold a name and up to two number fields. In a file of its own, so that only the pages
-- with such rows hold it. The file answers a function that takes the page's Controls:
--   Rows = rfsuite.require("ui/field_rows.lua")(Controls)
--
-- A row's name on the left, then up to two number fields, each with a short name of its own. A page lists its
-- rows and draws them together, so that they share their columns:
--   cursorY = cursorY + Rows.appendAll(children, x, cursorY, w, {
--     { name = "Pull-up", left = field, right = field }, ... })
-- With something else between its rows it asks Rows.columns once and draws each with Rows.append.
-- A field is `label` with what a numberEdit takes: min, max, get, set, display, active. A row with `right` alone
-- has the room of `left` for its name; `open` leaves out the line below the row. A row is drawn once: its fields
-- become the controls.
-- Names in any language decide the columns: a word that is wider than its column would be broken at any letter,
-- so the fields give up width for it, down to the widest value they show.

local Palette = _G.rfsuite.palette or _G.rfsuite.require("ui/palette.lua")

local floor, max, min = math.floor, math.max, math.min

return function(Controls)
  local Rows = {}
  local textSize = lcd and lcd.sizeText or Controls.textSize or function(text) return #text * 8, 16 end
  -- A row's height, and where one line of text and a field stand below its upper edge.
  local rowH, labelH = Controls.ROW_H or 40, Controls.LABEL_H or 21
  local lineY = Controls.labelY and Controls.labelY(0, rowH) or floor((rowH - labelH) / 2)
  local fieldY = Controls.controlY and Controls.controlY(0, rowH) or floor((rowH - 32) / 2)

  local FIELD_GAP = 8
  -- What EdgeTX keeps free around a number: two borders of 2 and the padding, 14 or 18 by the screen.
  local FIELD_FRAME = 20

  -- The widest piece EdgeTX does not break, and the lines `text` takes in `width`: it breaks a line at a space and
  -- at these marks. A mark and the spaces behind a word are measured with it: without room for them EdgeTX would
  -- begin the next line with them.
  local function measureWords(text, width)
    local widest, lines, line = 0, 1, ""
    for word, space in string.gmatch(text, "([^ ,.;:%-_]*[,.;:%-_]*)( *)") do
      local wide = textSize(word .. space, SMLSIZE)
      if wide > widest then widest = wide end
      if width and line ~= "" and textSize(line .. word, SMLSIZE) > width then
        lines, line = lines + 1, ""
      end
      line = line .. word .. space
    end
    return widest, lines
  end

  -- The widths the rows of one page share, and `second`, the way from the left field to the right one. `wide`
  -- keeps the width of each whole text for drawing it.
  function Rows.columns(w, rows)
    local wide = {}
    local function widthOf(text)
      local known = wide[text]
      if not known then
        known = textSize(text, SMLSIZE)
        wide[text] = known
      end
      return known
    end
    local label, edit = floor(w * 0.14) - 4, floor(w * 0.24)
    -- The right edge is the one of the other rows' controls.
    local free = w - 10 - 2 * FIELD_GAP - 8
    local name = free - 2 * (label + edit)
    for i = 1, #rows do
      local row = rows[i]
      local left, right = row.left, row.right
      local long = widthOf(row.name)
      if left then
        if long > name then name = max(name, (measureWords(row.name))) end
        label = max(label, widthOf(left.label))
      end
      if right then label = max(label, widthOf(right.label)) end
    end
    if name + 2 * (label + edit) > free then
      -- What the fields need: the widest text among their largest values, each text measured once.
      local value, measured = 0, {}
      for i = 1, #rows do
        for side = 1, 2 do
          local field = side == 1 and rows[i].left or side == 2 and rows[i].right
          local text = field and field.display(field.max)
          if text and not measured[text] then value, measured[text] = max(value, (textSize(text, 0))), true end
        end
      end
      local half = floor((free - name) / 2)
      edit = min(edit, max(value + FIELD_FRAME, half - label))
      if label + edit > half then
        -- The names of the fields take two lines before a word of them is cut.
        local word = 0
        for i = 1, #rows do
          local left, right = rows[i].left, rows[i].right
          if left then word = max(word, (measureWords(left.label))) end
          if right then word = max(word, (measureWords(right.label))) end
        end
        -- However long the texts are, a row's name keeps the share a field's name has.
        label = min(max(word, half - edit), floor((free - floor(w * 0.14)) / 2) - edit)
      end
    end
    return { name = free - 2 * (label + edit), label = label, edit = edit, wide = wide,
      second = label + 4 + edit + FIELD_GAP }
  end

  -- One field alone, for the rows a page lays out itself. The field's own table becomes the control.
  function Rows.place(children, x, y, w, field)
    field.type, field.label = "numberEdit", nil
    field.x, field.y, field.w = x, y, w
    children[#children + 1] = field
  end

  -- `top` is where one line stands; more lines stand around the same middle.
  local function label(children, x, top, columns, w, text, align)
    if text == "" then return end
    if columns.wide[text] > w then
      local _, lines = measureWords(text, w)
      local _, lineH = textSize(text, SMLSIZE)
      if lines > 1 then top = top + floor((labelH - lines * lineH) / 2) end
    end
    children[#children + 1] = {
      type  = "label",
      x = x, y = top,
      w = w,
      text  = text,
      color = Palette.text,
      font  = SMLSIZE,
      align = align
    }
  end

  function Rows.append(children, x, y, w, columns, row)
    local left, right, name, labelW, second = row.left, row.right, columns.name, columns.label, columns.second
    local top, cell, at = y + lineY, y + fieldY, x + name + FIELD_GAP
    label(children, x, top, columns, left and name or name + second, row.name)
    if left then
      label(children, at, top, columns, labelW, left.label, RIGHT)
      Rows.place(children, at + labelW + 4, cell, columns.edit, left)
    end
    if right then
      at = at + second
      label(children, at, top, columns, labelW, right.label, RIGHT)
      Rows.place(children, at + labelW + 4, cell, columns.edit, right)
    end
    if not row.open then
      children[#children + 1] = {
        type   = "rectangle",
        x = x, y = y + rowH,
        w = w, h = 1,
        color  = Palette.border, filled = true
      }
    end
    return rowH + 1
  end

  -- Rows that follow one another, with the columns they share.
  function Rows.appendAll(children, x, y, w, rows)
    local columns, height = Rows.columns(w, rows), 0
    for i = 1, #rows do
      height = height + Rows.append(children, x, y + height, w, columns, rows[i])
    end
    return height
  end

  -- The field of one number the page keeps in `ui.config[key]`. `spec`: min, max, suffix, and where they are not 1 or
  -- 0 the step, the scale the number is stored in and the decimals it is shown with; `active = false` greys it out.
  -- The page wraps `set` in its reader's setter, which refuses a change that must not be taken.
  function Rows.field(ui, label, key, spec)
    local rawMin, rawMax, step = spec.min, spec.max, spec.step or 1
    local shown = "%." .. (spec.decimals or 0) .. "f"
    local first = floor(rawMin / step)
    local function clamp(value)
      return max(rawMin, min(rawMax, value))
    end
    return {
      label = label,
      min = first,
      max = math.ceil(rawMax / step),
      active = function() return spec.active ~= false end,
      get = function() return floor(clamp(ui.config[key] or rawMin) / step) end,
      set = function(val)
        if spec.active == false then return end
        ui.config[key] = clamp(floor((tonumber(val) or first) * step))
        ui.dirty = true
      end,
      display = function(val)
        return string.format(shown, floor((tonumber(val) or first) * step) / (spec.scale or 1)) .. spec.suffix
      end
    }
  end

  return Rows
end
