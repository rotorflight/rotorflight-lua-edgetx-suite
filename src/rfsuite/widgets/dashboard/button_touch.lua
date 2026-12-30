-- What a finger does on the buttons of the full screen, beyond the tap EdgeTX hands on to them. Nothing is drawn for it.
--
-- 1. A button that is HELD does what a tap on it does. EdgeTX drops the click of a button held longer than 400 ms that has
--    no function of its own for that: it takes the focus, its frame shows, and nothing happens. One that has a
--    `longpress` runs it and gets no click behind it (radio/src/gui/colorlcd/libui/button.cpp, onLongPress), so nothing
--    runs twice. This goes for every button of the tree, a pilot's own theme included; one with a `longpress` keeps it.
--
-- 2. A short tap just BESIDE a button named `wide` presses it. The menu and tool glyphs are as high as the top bar, 16 to
--    32 pixels, and a finger is wider than that. A tap that meets no button arrives in the widget's refresh, and
--    EVT_TOUCH_TAP carries its place on the screen (radio/src/lua/lua_widget.cpp, onClickedEvent; that of the other
--    touch events is relative to the object hit). One that meets another button never gets here. The name is the
--    one key EdgeTX takes on any object and does nothing with; another would raise "Invalid property". Such a button
--    stands in the root list of the tree, with its place and size as numbers and no `pos`, `size`, `visible` or `active`.
local M = {}
local Log = _G.rfsuite.require("lib/log.lua")
local FIRST, TAP = _G.EVT_TOUCH_FIRST, _G.EVT_TOUCH_TAP

local function said(what)
  if Log then Log.emitf("rfsuite.widget.view", "debug", "button %s, taken as a press", what) end
end

-- The functions made here, told from a theme's own. The key is weak: each goes with the button it was made for.
local made = setmetatable({}, { __mode = "k" })

-- Holds the press of this build, as EdgeTX does with the button's own: a theme may put another one into the same table
-- and raise before that tree is on the screen.
local function held(press)
  local run = function()
    said("held")
    return press()
  end
  made[run] = true
  return run
end

--- Readies the buttons of a tree from node `from` on, all of them without it, and answers those named `wide` for `touch`,
--- or nil. Written for a pass that builds a hundred nodes, most of them lines and labels: those take no press and no
--- children in EdgeTX (LvglSimpleWidgetObject, lua_lvgl_widget.h), so their type is all that is read of them.
function M.ready(nodes, from)
  local wide = nil
  for i = from or 1, #nodes do
    local node = nodes[i]
    local kind = node and node.type
    if kind and kind ~= "line" and kind ~= "label" then
      local press, own, children = node.press, node.longpress, node.children
      if press and kind == "button" then
        if own == nil or made[own] then node.longpress = held(press) end
        if node.name == "wide" and type(node.x) == "number" and type(node.y) == "number" and type(node.w) == "number"
          and type(node.h) == "number" and node.pos == nil and node.size == nil and node.visible == nil and node.active == nil then
          -- As it stands in this build: a theme may change the same table for the next one.
          wide = wide or {}
          wide[#wide + 1] = { x = node.x, y = node.y, w = node.w, h = node.h, press = press }
        end
      elseif own and made[own] then
        -- The same table without its press, taken away at arming for one: held it does nothing either.
        node.longpress = nil
      end
      if children and type(children) == "table" then M.ready(children) end
    end
  end
  return wide
end

--- A touch event that met no button, on a screen `height` high. Answers the press of the nearest button of `wide` where a
--- short tap lies within an eighteenth of the height of it, and nil for everything else. That makes a glyph of 16, 20 and
--- 32 pixels one of 46, 54 and 84 for the finger on the three screens, and leaves the clock beside it out.
function M.touch(wide, event, touch, height)
  if event == FIRST then
    -- One press a finger: EdgeTX tells some taps twice. And only on the tree the finger came down on, whose list this is.
    wide.down = true
  elseif event == TAP then
    local down, nearest, best = wide.down, height // 18 + 1, nil
    wide.down = nil
    if not down then return nil end
    local x, y = touch.x or 0, touch.y or 0
    for i = 1, #wide do
      local node = wide[i]
      local away = math.max(node.x - x, x - node.x - node.w + 1, node.y - y, y - node.y - node.h + 1, 0)
      if away < nearest then nearest, best = away, node end
    end
    if best then
      said("missed by a little")
      return best.press
    end
  end
  return nil
end

return M
