-- What a finger does on the buttons of the full screen, beyond the tap EdgeTX hands on. Two things, both without anything
-- drawn, for every tree of the full screen that is handed in, the ones of a pilot's own theme included.
--
-- 1. A button that is HELD does what a tap on it does. EdgeTX drops the click of a button held longer than 400 ms that has
--    no function of its own for that: it takes the focus, its frame shows, and nothing happens. One that has a
--    `longpress` runs it and gets no click behind it (radio/src/gui/colorlcd/libui/button.cpp, onLongPress), so nothing
--    runs twice. A button that names a `longpress` keeps it.
--
-- 2. A finger that lands just BESIDE a small button presses it. The menu and tool glyphs are as high as the top bar, 16 to
--    32 pixels, and a finger is wider than that. Empty boxes lie around such buttons and take the touch, which then
--    arrives in the widget's refresh. They never lie over a button, whose own touches stay its.
--    EdgeTX hands a touch over with its place relative to the object it landed on (radio/src/lua/lua_widget.cpp,
--    event_cb), so one in the corner of any card would look like one beside a glyph. The boxes that take it here begin FAR
--    pixels off the screen, inside one that cuts them to their part, so only their touches have places beyond FAR.
local M = {}
local FAR = 2000
local Log = _G.rfsuite.require("lib/log.lua")

local function said(what)
  if Log then Log.emitf("rfsuite.widget.view", "debug", "button %s, taken as a press", what) end
end

local function held(press)
  return function()
    said("held")
    return press()
  end
end

--- The first of the two alone, for a tree that has touches of its own (the quick menu). Written for a pass that builds a
--- hundred nodes: two reads a node, and more only for one that has a press or children.
function M.hold(nodes)
  for i = 1, #nodes do
    local node = nodes[i]
    if node then
      local press, children = node.press, node.children
      if press and node.type == "button" and node.longpress == nil then node.longpress = held(press) end
      if children then M.hold(children) end
    end
  end
end

local function collect(nodes, ox, oy, out)
  for i = 1, #nodes do
    local node = nodes[i]
    if node then
      local press, children = node.press, node.children
      if press or children then
        local x, y = ox + (node.x or 0), oy + (node.y or 0)
        if press and node.type == "button" then
          if node.longpress == nil then node.longpress = held(press) end
          out[#out + 1] = { x = x, y = y, r = x + (node.w or 0), b = y + (node.h or 0), press = press }
        end
        if children then collect(children, x, y, out) end
      end
    end
  end
  return out
end

-- What is left of the area `a` beside the button `b`: the largest of the four parts.
local function cut(a, b)
  if b.x >= a.r or b.r <= a.x or b.y >= a.b or b.b <= a.y then return end
  local left, right, above, below = (b.x - a.x) * (a.b - a.y), (a.r - b.r) * (a.b - a.y),
    (b.y - a.y) * (a.r - a.x), (a.b - b.b) * (a.r - a.x)
  local most = math.max(left, right, above, below)
  if most <= 0 then a.r = a.x
  elseif most == above then a.b = b.y
  elseif most == below then a.y = b.b
  elseif most == right then a.x = b.r
  else a.r = b.x end
end

--- Both, for the tree `nodes` of a full screen `w` by `h`: appends the boxes to it. Answers the small buttons for `touch`, or nil where
--- the tree has none. Small: no side over a ninth of the screen's height; the boxes reach a twelfth of it.
function M.around(nodes, w, h)
  local all, small = collect(nodes, 0, 0, {}), nil
  local size, reach = h // 9, h // 12
  for i = 1, #all do
    local b = all[i]
    if b.r - b.x <= size and b.b - b.y <= size then
      small = small or {}
      small[#small + 1] = b
    end
  end
  if small == nil then return nil end
  -- Buttons side by side share one set of boxes.
  local groups = {}
  for i = 1, #small do
    local b, home = small[i], nil
    for j = 1, #groups do
      local g = groups[j]
      if b.x <= g.r + reach and b.r >= g.x - reach and b.y < g.b and b.b > g.y then home = g end
    end
    if home then
      home.x, home.y, home.r, home.b = math.min(home.x, b.x), math.min(home.y, b.y), math.max(home.r, b.r), math.max(home.b, b.b)
    else
      groups[#groups + 1] = { x = b.x, y = b.y, r = b.r, b = b.b }
    end
  end
  for i = 1, #groups do
    local g = groups[i]
    local x0, y0, x1, y1 = math.max(g.x - reach, 0), math.max(g.y - reach, 0), math.min(g.r + reach, w), math.min(g.b + reach, h)
    local parts = { { x = x0, y = g.b, r = x1, b = y1 }, { x = x0, y = y0, r = x1, b = g.y },
      { x = x0, y = g.y, r = g.x, b = g.b }, { x = g.r, y = g.y, r = x1, b = g.b } }
    local close = {}
    for j = 1, #all do
      local b = all[j]
      if b.x < x1 and b.r > x0 and b.y < y1 and b.b > y0 then close[#close + 1] = b end
    end
    for p = 1, 4 do
      local a = parts[p]
      for j = 1, #close do cut(a, close[j]) end
      if a.r > a.x and a.b > a.y then
        nodes[#nodes + 1] = { type = "box", x = a.x, y = a.y, w = a.r - a.x, h = a.b - a.y, borderPad = 0, scrollDir = 0,
          scrollBar = false, children = { { type = "box", x = -FAR - a.x, y = -FAR - a.y, w = FAR + a.r, h = FAR + a.b,
            borderPad = 0, scrollDir = 0, scrollBar = false, children = {} } } }
      end
    end
  end
  small.reach = reach
  return small
end

--- A touch event of the radio's. Answers the button's press where a finger that went down beside it is lifted, and nil
--- for everything else.
function M.touch(small, event, touch)
  if event == EVT_TOUCH_FIRST then
    small.at = nil
    local x, y = (touch.x or 0) - FAR, (touch.y or 0) - FAR
    if x < 0 or y < 0 then return nil end
    local best = small.reach + 1
    for i = 1, #small do
      local b = small[i]
      local dx, dy = math.max(b.x - x, x - b.r, 0), math.max(b.y - y, y - b.b, 0)
      local away = math.max(dx, dy)
      if away < best then best, small.at = away, b end
    end
  elseif event == EVT_TOUCH_BREAK then
    local b = small.at
    small.at = nil
    if b == nil then return nil end
    said("missed by a little")
    return b.press
  end
  return nil
end

return M
