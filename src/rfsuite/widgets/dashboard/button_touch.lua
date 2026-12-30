-- What a finger does on the buttons of the full screen, beyond the tap EdgeTX hands on to them. Nothing is drawn for it.
--
-- 1. A button that is HELD does what a tap on it does. EdgeTX drops the click of a button held longer than 400 ms that has
--    no function of its own for that: it takes the focus, its frame shows, and nothing happens. One that has a
--    `longpress` runs it and gets no click behind it (radio/src/gui/colorlcd/libui/button.cpp, onLongPress), so nothing
--    runs twice. This goes for every button of the tree, a pilot's own theme included; one with a `longpress` keeps it.
--
-- 2. A finger just BESIDE a button named `wide` presses it, as it is lifted. The menu and tool glyphs are as high as the top
--    bar, 16 to 32 pixels, and a finger is wider than that. One that meets no button arrives in the widget's refresh:
--    EVT_TOUCH_FIRST, EVT_TOUCH_BREAK, and up to 250 ms an EVT_TOUCH_TAP behind them (radio/src/lua/lua_widget.cpp). The
--    TAP carries its place on the screen. That of FIRST counts from the corner of the object hit, so it is the screen's
--    only where that object begins there; a place that could as well lie in another one is left to the TAP, and does
--    nothing when it is held. Not behind a hold time: every pass would have to ask the clock, and a screen built under the
--    finger would get a new press at once (LVGL's indev_proc_press). One that meets another button never gets here. The name is the
--    one key EdgeTX takes on any object and does nothing with; another would raise "Invalid property". Such a button
--    stands in the root list of the tree, with its place and size as numbers and no `pos`, `size`, `visible` or `active`.
local M = {}
local Log = _G.rfsuite.require("lib/log.lua")
local FIRST, SLIDE, BREAK, TAP = _G.EVT_TOUCH_FIRST, _G.EVT_TOUCH_SLIDE, _G.EVT_TOUCH_BREAK, _G.EVT_TOUCH_TAP
-- What takes no press in EdgeTX's full screen: a finger on it meets what lies under it.
local PASSIVE = { image = true, arc = true, hline = true, vline = true, triangle = true, qrcode = true }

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

-- Notes the objects that hand a finger on to the widget and do not begin at the corner of the screen, by width and height:
-- FIRST names a place within them for one. `unknown` where they are not plain numbers, where its content sets them, and for
-- any other type, a circle for one, whose place is its middle. A button keeps the touches of what lies in it.
local function note(others, nodes, inside)
  for i = 1, #nodes do
    local node = nodes[i]
    local kind = node and node.type
    if kind and kind ~= "line" and kind ~= "label" and kind ~= "button" and not PASSIVE[kind] then
      local w, h = node.w, node.h
      if (kind ~= "rectangle" and kind ~= "box") or type(w) ~= "number" or type(h) ~= "number" or w == 0 or h == 0 or node.size ~= nil then
        others.unknown = true
        return
      elseif inside or w < 0 or h < 0 or node.pos ~= nil or (node.x or 0) ~= 0 or (node.y or 0) ~= 0 then
        others[#others + 1] = math.abs(w)
        others[#others + 1] = math.abs(h)
      end
      if type(node.children) == "table" then note(others, node.children, true) end
    end
  end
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

-- Whether the place of FIRST is the screen's: it lies in no object it could count from instead.
local function placed(wide)
  local others = wide.others
  if others.unknown then return false end
  for i = 1, #others, 2 do
    if wide.x < others[i] and wide.y < others[i + 1] then return false end
  end
  return true
end

-- The press of the button nearest to a place, none farther than `reach`, for a finger that came down on this tree and view.
local function pressed(wide, x, y, view, reach, what)
  wide.down = false
  if view ~= wide.view then return nil end
  local nearest, best = reach + 1, nil
  for i = 1, #wide do
    local node = wide[i]
    local away = math.max(node.x - x, x - node.x - node.w + 1, node.y - y, y - node.y - node.h + 1, 0)
    if away < nearest then nearest, best = away, node end
  end
  if best then said(what) end
  return best and best.press
end

--- A touch event that met no button, and besides, as `_touchDue` asks for, the first pass of a tree and the one behind an
--- EVT_TOUCH_BREAK, whatever they bring. The first looks at the other objects of the tree, which the pass that builds it need
--- not carry. EdgeTX puts the TAP right behind the BREAK, so a finger without one in that pass was held. Answers the press of the nearest of the widget's `wide`
--- buttons where a finger that stayed in its place is lifted within an eighteenth of the screen's height of it, and nil for
--- everything else. That makes a glyph of 16, 20 and 32 pixels one of 46, 54 and 84 for the finger on the three screens, and
--- leaves the clock beside it out.
function M.touch(self, event, touch)
  local wide, reach, stack = self._wideButtons, self.zone.h // 18, self._viewStack
  local view, lifted = stack and stack[#stack], wide.lifted
  self._touchDue, wide.lifted = nil, nil
  if wide.nodes then
    wide.others = {}
    note(wide.others, wide.nodes)
    wide.nodes = nil
  end
  if lifted and wide.down and event ~= TAP then
    if wide.before then
      wide.down = false
    elseif placed(wide) then
      local press = pressed(wide, wide.toX, wide.toY, view, reach, "missed by a little and held")
      if press then return press end
    elseif Log then
      Log.emitf("rfsuite.widget.view", "trace", "a finger held at %d,%d of an object not known presses nothing", wide.toX, wide.toY)
    end
    wide.down = false
  end
  if touch == nil then return nil end
  local x, y = touch.x or 0, touch.y or 0
  if event == FIRST then
    -- One press a finger, and only on the tree and the view it came down on. A finger that lies on the screen while a new tree
    -- is built is told as one that comes down on it: with the next reading, behind what waits in EdgeTX's queue of four events,
    -- of which a pass takes one. So one told that soon counts for a tap, but not as held.
    local passes = self._shmPass and wide.pass and self._shmPass - wide.pass or 5
    wide.down, wide.before = true, passes >= 0 and passes <= 4
    wide.x, wide.y, wide.toX, wide.toY, wide.view = x, y, x, y, view
  elseif wide.down then
    if event == TAP then return pressed(wide, x, y, view, reach, "missed by a little") end
    if event == BREAK then
      self._touchDue, wide.lifted = true, true
    elseif event == SLIDE then
      -- By the way it has gone, not by the event: a finger that rolls a little is told as a slide as well.
      if math.max(math.abs(x - wide.x), math.abs(y - wide.y)) > reach then wide.down = false end
      wide.toX, wide.toY = x, y
    end
  end
  return nil
end

return M
