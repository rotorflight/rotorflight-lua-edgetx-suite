-- The notice that the cell count is unclear, a line at the lower edge of the widget zone, over whatever theme
-- is on. Themes do nothing for it.
--
-- `state.cellsUnclear` says whether it is due (lib/pack_cells.lua, `unclearNow`). `widget._cellsTile` is the
-- line made for the zone, the language and the color scheme: made once in a job of its own, because fitting the text is most of its cost,
-- and laid again over every scene built after that. It goes with a new build of the scene. In full screen
-- there is none: the lower edge carries controls there.
local M = {}

local MARGIN = 4
local MAX_W = 560
-- The most of the zone it may take, and the most it needs for two rows.
local SHARE, MAX_H = 0.4, 64
local PADDING_Y = 5

local function log(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if Log and type(Log.emitf) == "function" then Log.emitf("rfsuite.widget", level, fmt, ...) end
end

local function scheme(widget)
  local general = widget.preferences and widget.preferences.general
  return general and general.color_scheme
end

-- Made for this zone, language and colors.
local function fits(tile, widget)
  return tile.w == widget.zone.w and tile.h == widget.zone.h and tile.i18n == widget.i18n and tile.scheme == scheme(widget)
end

--- Makes the line and puts it over the scene that is up. A zone too small for the text gets none.
function M.make(widget)
  local zone = widget.zone
  -- Noted first, so that a step that raises is not run again for the same.
  local tile = { w = zone.w, h = zone.h, i18n = widget.i18n, scheme = scheme(widget) }
  widget._cellsTile = tile
  local Notice = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/notice.lua", _G.rfsuite.loadMode or "t"))()
  local colors = _G.rfsuite.require("lib/color_schemes.lua").colors(tile.scheme)
  local t = widget.i18n and widget.i18n.t
  local text = (t and t("widgets.dashboard.cells_unclear")) or "Cell count unclear, please check the battery settings"
  local w = math.min(MAX_W, zone.w - 2 * MARGIN)
  local x = math.floor((zone.w - w) / 2)
  local room = math.min(MAX_H, math.floor(zone.h * SHARE))
  local nodes = {}
  if not Notice.append(nodes, x, 0, w, room, text, {}, colors) then
    log("debug", "cell count notice: no room in %sx%s", tostring(zone.w), tostring(zone.h))
    return
  end
  -- As high as its rows, down at the edge: it covers no more of the theme than it has to.
  local last = nodes[#nodes]
  local h = last.y + last.h + PADDING_Y
  for i = 1, #nodes do nodes[i].y = nodes[i].y + zone.h - h - MARGIN end
  nodes[1].h = h
  nodes[#nodes + 1] = { type = "rectangle", x = x, y = nodes[1].y, w = w, h = h, color = colors.warning,
    filled = false, thickness = 2, rounded = 7 }
  lvgl.build(nodes)
  tile.nodes = nodes
  log("debug", "cell count notice up, %dx%d", w, h)
end

--- Over a scene that has just been built, in the same pass. Always true: the scene's job is done.
function M.lay(widget)
  local tile = widget._cellsTile
  if not widget.state.cellsUnclear or not fits(tile, widget) then
    log("debug", "cell count notice gone")
    widget._cellsTile = nil
  elseif tile.nodes then
    lvgl.build(tile.nodes)
    log("trace", "cell count notice laid over the new scene")
  end
  return true
end

local function makeStep(widget)
  M.make(widget)
  return true
end

--- With the scene up and nothing else to do: makes the line, or has the scene built without it.
function M.step(widget)
  local tile = widget._cellsTile
  if widget.state.cellsUnclear and tile == nil then
    widget._job = { kind = "cells_notice", step = makeStep, oneShot = true }
  elseif tile ~= nil and not (widget.state.cellsUnclear and fits(tile, widget)) then
    -- The build of the scene drops it (`lay`); one that was never drawn needs none.
    if tile.nodes then widget.built = false else widget._cellsTile = nil end
  end
end

return M
