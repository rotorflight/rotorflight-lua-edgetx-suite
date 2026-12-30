-- The scene: a press opens the battery page, another the quick menu. In the widget's zone nothing can be pressed.
local M = {}

function M.build(zone, state, ctx)
  local nodes = {
    { type = "rectangle", x = 0, y = 0, w = zone.w, h = zone.h, color = BLACK, filled = true },
    { type = "label", x = 8, y = 8, w = zone.w - 16, h = 30, color = WHITE,
      text = function() return state.armed and "ARMED" or "READY" end },
  }
  if ctx then
    ctx.keys.exit = "exitFullscreen"
    local half = zone.w // 2
    nodes[#nodes + 1] = { type = "button", x = 0, y = 50, w = half, h = 50, text = "Battery",
      press = function() ctx.action("openView:detail_battery") end }
    nodes[#nodes + 1] = { type = "button", x = half, y = 50, w = half, h = 50, text = "Menu",
      press = function() ctx.action("openView:menu") end }
  end
  return nodes
end

return M
