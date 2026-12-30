-- What the pilot is told about the cell count or about the theme, a line at the lower edge of the widget zone, over whatever
-- theme is on. Themes do nothing for it. It is one of three, the first that is due:
--
--   the notice that the count is unclear, while `state.cellsUnclear` (lib/pack_cells.lua, `unclearNow`);
--   the count in use for a moment, while `state.cellsCounted` holds one (`countNow` there);
--   for a moment that the theme is written for a newer suite, while `widget._newerTheme` says so (`noteTheme`)
--   and the arm state is read as disarmed. Once for each theme while the radio is on.
--
-- `widget._cellsTile` is the line made for the zone, the language and the color scheme: made once in a job of its
-- own, because fitting the text is most of its cost, and laid again over every scene built after that. The notice
-- goes with a new build of the scene. The count comes with every pack, so it hides itself instead: its nodes stay in
-- the scene unseen until the next build. In full screen there is neither: the lower edge carries controls there.
--
-- This file is loaded by the dashboard for a line that is due, and lets itself go with it (`drop`). Where the link is
-- lost or full screen opened meanwhile, that is with the next build of the zone's scene.
local M = {}

local MARGIN = 4
local MAX_W = 560
-- The most of the zone it may take, and the most it needs for two rows.
local SHARE, MAX_H = 0.4, 64
local PADDING_X, PADDING_Y = 8, 5
-- How long the count and the word on the theme stand, in hundredths of a second from when it is drawn: the pilot
-- plugs the pack in at the model and looks at the radio after that.
local COUNT_SHOWN_TICKS = 1000
local UNCLEAR = "unclear"

local function log(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if Log and type(Log.emitf) == "function" then Log.emitf("rfsuite.widget", level, fmt, ...) end
end

local function scheme(widget)
  local general = widget.preferences and widget.preferences.general
  return general and general.color_scheme
end

-- What is due: the notice, the count or the theme to tell of (a table), or nil.
local function due(widget)
  local state, newer = widget.state, widget._newerTheme
  if state.cellsUnclear then return UNCLEAR end
  if state.cellsCounted or newer == nil then return state.cellsCounted end
  -- Over, or shown by another dashboard before this one came to it.
  if newer.till and getTime() >= newer.till or not newer.till and _G.rfsuite.newerThemes[newer.path] == true then
    widget._newerTheme = nil
    return nil
  end
  return state.armedTaken == true and state.armed ~= true and newer or nil
end

-- Made for this zone, language and colors.
local function fits(tile, widget)
  return tile.w == widget.zone.w and tile.h == widget.zone.h and tile.i18n == widget.i18n and tile.scheme == scheme(widget)
end

-- The line is over: nothing of it is kept, this file neither. One due again loads it anew.
local function drop(widget, tile)
  log("debug", "cell count %s gone", tile.what == UNCLEAR and "notice" or "line")
  -- A line still in the scene hides itself by this, and holds no more than its empty table.
  tile.what, tile.nodes = nil, nil
  widget._cellsTile = nil
  if _G.rfsuite.clearModule then _G.rfsuite.clearModule("widgets/dashboard/cells_notice.lua") end
end

--- The dashboard has loaded the theme at `path`, written for version `contract` of the theme contract, a newer one than this
--- suite's: a line in the log, and the word on it is due, once for each theme while the radio is on.
function M.noteTheme(widget, path, contract)
  local told = _G.rfsuite.newerThemes or {}
  _G.rfsuite.newerThemes = told
  if told[path] == nil then
    told[path] = false
    log("info", "%s is written for version %s of the theme contract, newer than this suite's", path, tostring(contract))
  end
  if told[path] == false then widget._newerTheme = { path = path } end
end

--- Makes the line and puts it over the scene that is up. A zone too small for the text gets none.
function M.make(widget)
  local zone, what = widget.zone, due(widget)
  if not what then return end
  local count = what ~= UNCLEAR and what or nil
  -- Noted first, so that a step that raises is not run again for the same.
  local tile = { w = zone.w, h = zone.h, i18n = widget.i18n, scheme = scheme(widget), what = what }
  widget._cellsTile = tile
  if count then count.till = count.till or getTime() + COUNT_SHOWN_TICKS end
  local newer = count and count.path
  local Notice = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/notice.lua", _G.rfsuite.loadMode or "t"))()
  local colors = _G.rfsuite.require("lib/color_schemes.lua").colors(tile.scheme)
  local t = widget.i18n and widget.i18n.t
  local text, short
  if newer then
    text = (t and t("widgets.dashboard.theme_newer")) or "This theme is written for a newer RFSuite. Some of it may not work."
    short = (t and t("widgets.dashboard.theme_newer_short")) or "Theme for a newer RFSuite"
  elseif not count then
    text = (t and t("widgets.dashboard.cells_unclear")) or "Cell count unclear, please check the battery settings"
  elseif count.estimated then
    text = (t and t("widgets.dashboard.cells_estimated")) or "about %dS, estimated"
  else
    text = (t and t("widgets.dashboard.cells_detected")) or "%dS detected"
  end
  local w = math.min(MAX_W, zone.w - 2 * MARGIN)
  if count and not newer then
    text = string.format(text, count.cells)
    -- No wider than its few words.
    local textW = lcd.sizeText(text, _G.STDSIZE or 0)
    w = math.min(w, textW + 2 * PADDING_X)
  end
  local x = math.floor((zone.w - w) / 2)
  local room = math.min(MAX_H, math.floor(zone.h * SHARE))
  local nodes = {}
  if not (Notice.append(nodes, x, 0, w, room, text, {}, colors) or short and Notice.append(nodes, x, 0, w, room, short, {}, colors)) then
    log("debug", "cell count notice: no room in %sx%s", tostring(zone.w), tostring(zone.h))
    return
  end
  -- As high as its rows, down at the edge: it covers no more of the theme than it has to.
  local last = nodes[#nodes]
  local h = last.y + last.h + PADDING_Y
  for i = 1, #nodes do nodes[i].y = nodes[i].y + zone.h - h - MARGIN end
  nodes[1].h = h
  nodes[#nodes + 1] = { type = "rectangle", x = x, y = nodes[1].y, w = w, h = h,
    color = count and colors.accent or colors.warning, filled = false, thickness = 2, rounded = 7 }
  if count then
    -- The arm state as well: taking the line off can wait for a scene in work.
    local state = widget.state
    local function visible() return tile.what ~= nil and state.armed ~= true and (not newer or state.armedTaken == true) end
    for i = 1, #nodes do nodes[i].visible = visible end
  end
  lvgl.build(nodes)
  tile.nodes = nodes
  if newer then _G.rfsuite.newerThemes[newer] = true end
  log("debug", "%s up, %dx%d", newer and "word on a newer theme" or count and "cell count line" or "cell count notice", w, h)
end

--- Over a scene that has just been built, in the same pass. Always true: the scene's job is done.
function M.lay(widget)
  local tile = widget._cellsTile
  if tile.what ~= due(widget) or not fits(tile, widget) then
    drop(widget, tile)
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

--- With the scene up and nothing else to do: makes the line, or takes it off.
function M.step(widget)
  local tile, what = widget._cellsTile, due(widget)
  if what and tile == nil then
    widget._job = { kind = "cells_notice", step = makeStep, oneShot = true }
  elseif tile ~= nil and not (tile.what == what and fits(tile, widget)) then
    if tile.nodes and tile.what == UNCLEAR then
      -- The build of the scene drops it (`lay`); one that was never drawn needs none.
      widget.built = false
    else
      drop(widget, tile)
    end
  elseif tile == nil and widget._newerTheme == nil and _G.rfsuite.clearModule then
    -- Asked for a word whose time was over by then, and not for one that waits for the arm state.
    _G.rfsuite.clearModule("widgets/dashboard/cells_notice.lua")
  end
end

return M
