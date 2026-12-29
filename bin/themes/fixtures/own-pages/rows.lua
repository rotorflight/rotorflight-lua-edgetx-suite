-- One page as rows: the word, the reading in the colour of its verdict, and a bar where the reading fills one.
local COLORS = { ok = lcd.RGB(60, 200, 110), warning = lcd.RGB(240, 170, 50), error = lcd.RGB(240, 90, 80) }
local GREY = lcd.RGB(120, 126, 134)

return function(name)
  local M = {}

  function M.build(children, zone, state, ctx)
    local page = ctx.page(name)
    local function add(node) children[#children + 1] = node end
    add({ type = "rectangle", x = 0, y = 0, w = zone.w, h = zone.h, color = BLACK, filled = true })
    add({ type = "button", x = zone.w - 60, y = 2, w = 56, h = 34, text = "X", press = function() ctx.action("closeView") end })
    if page == nil then return children end
    add({ type = "label", x = 8, y = 4, w = zone.w - 80, h = 30, text = page.title, color = WHITE })

    local height = (zone.h - 40) // #page.rows
    for i, row in ipairs(page.rows) do
      local y, half = 40 + (i - 1) * height, zone.w // 2
      add({ type = "label", x = 8, y = y, w = half - 8, h = height, text = row.label, color = GREY, font = SMLSIZE })
      add({ type = "label", x = half, y = y, w = half - 8, h = height, font = SMLSIZE,
        text = function() return row.value() .. " " .. row.unit end,
        color = function() return row.level and COLORS[row.level()] or WHITE end })
      if row.percent then
        add({ type = "rectangle", x = 8, y = y + height - 3, w = 1, h = 2, color = GREY, filled = true,
          size = function() return 1 + math.floor((zone.w - 17) * (row.percent() or 0) / 100), 2 end })
      end
    end
    return children
  end

  return M
end
