-- What the pilot is told about a save, the cell count or the theme, a line at the lower edge of the widget zone, over
-- whatever theme is on. Themes do nothing for it. It is one of four, the first that is due:
--
--   a save that the model's arming has cut, once the model is read as disarmed again (`cutSave`);
--   the notice that the count is unclear, while `state.cellsUnclear` (lib/pack_cells.lua, `unclearNow`);
--   the count in use for a moment, while `state.cellsCounted` holds one (`countNow` there);
--   for a moment that the theme is written for a newer suite, while `widget._newerTheme` says so (`noteTheme`)
--   and the arm state is read as disarmed. Once for each theme while the radio is on.
--
-- `widget._cellsTile` is the line made for the zone, the language and the color scheme: made in a job of its
-- own, because fitting the text is most of its cost, and laid again over every scene built after that. The notice
-- goes with a new build of the scene. The others hide themselves instead, the count as it comes with every pack, the
-- save and the word on the theme as they must not stand over an armed model: their nodes stay in the scene unseen until
-- the next build. In full screen there is none of them: the lower edge carries controls there.
--
-- This file is loaded by the dashboard for a line that is due, and lets itself go with it (`drop`). Where the link is
-- lost or full screen opened meanwhile, that is with the next build of the zone's scene.
local M = {}

local MARGIN = 4
local MAX_W = 560
-- The most of the zone it may take, and the most it needs for two rows.
local SHARE, MAX_H = 0.4, 64
-- A cut save has more to say, and is worth more of it.
local CUT_SHARE, CUT_MAX_H, CUT_MAX_W = 0.6, 96, 720
local PADDING_X, PADDING_Y = 8, 5
-- How long the count and the word on the theme stand, in hundredths of a second from when it is drawn: the pilot
-- plugs the pack in at the model and looks at the radio after that.
local COUNT_SHOWN_TICKS = 1000
-- How often a line is begun that does not come to its end, as one stopped at the radio's instruction limit.
local TRIES = 3
local UNCLEAR = "unclear"

local function log(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if Log and type(Log.emitf) == "function" then Log.emitf("rfsuite.widget", level, fmt, ...) end
end

local function scheme(widget)
  local general = widget.preferences and widget.preferences.general
  return general and general.color_scheme
end

-- Is the model read as disarmed at this moment? Off the radio's own rows, which keeps nothing: what the dashboard and the
-- runtime hold is from their last pass, and a pass with a job does not read the arm.
local function disarmedNow(Msp)
  local armed, current = Msp.armedReading()
  return armed == false and current and Msp.getState().lastArmed ~= true
end

-- The save to tell of (tasks/msp/save_pipeline.lua, `cutByArm`), or nil. It ends with its notice read in the tool, with another
-- flight controller, and with a link lost behind it (the dashboard's runtime.lua): what was not stored can be gone then.
-- Told only on a disarm that is read now. What the dashboard holds can be from before the save, as the tool ran in its place.
local function cutSave(widget)
  local tasks = _G.rfsuite.tasks
  local shared = tasks and tasks.savePipeline
  local cut = shared and shared.cutByArm
  if not cut then return nil end
  local state, id, savedTo = widget.state, _G.rfsuite.session and _G.rfsuite.session.mcu_id, cut.result.mcuId
  if savedTo and id and id ~= savedTo then
    log("debug", "cut save: not told any more")
    shared.cutByArm = nil
    return nil
  end
  if state.fblConnected ~= true or state.armed == true then return nil end
  -- A zone without room for it leaves its place to the cell count, for as long as it has that size.
  local tooBig = widget._cutTooBig
  if tooBig and tooBig.cut == cut and tooBig.w == widget.zone.w and tooBig.h == widget.zone.h then return nil end
  return disarmedNow(_G.rfsuite.require("tasks/msp/runtime.lua")) and cut or nil
end

-- What is due: the cut save (a table with `result`), the notice, the count to tell (one with `cells`), the theme to tell of
-- (one with `path`), or nil.
local function due(widget)
  local cut, state, newer = cutSave(widget), widget.state, widget._newerTheme
  if cut then return cut end
  if state.cellsUnclear then return UNCLEAR end
  if state.cellsCounted or newer == nil then return state.cellsCounted end
  -- Over, or shown by another dashboard before this one came to it.
  if newer.till and getTime() >= newer.till or not newer.shown and _G.rfsuite.newerThemes[newer.path] == true then
    widget._newerTheme = nil
    return nil
  end
  return state.armedTaken == true and state.armed ~= true and newer or nil
end

-- What the log calls it.
local function kind(what)
  if what == UNCLEAR then return "cell count notice" end
  return what.cells and "cell count line" or what.path and "word on a newer theme" or "cut save line"
end

-- Made for this zone, language and colors.
local function fits(tile, widget)
  return tile.w == widget.zone.w and tile.h == widget.zone.h and tile.i18n == widget.i18n and tile.scheme == scheme(widget)
end

-- The line is over: nothing of it is kept, this file neither. One due again loads it anew.
local function drop(widget, tile)
  -- Nil where the radio has stopped this at its instruction limit before.
  if tile.what ~= nil then log("debug", "%s gone", kind(tile.what)) end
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
  local told = what ~= UNCLEAR and what or {}
  local count, newer, cut = told.cells and told, told.path and told, told.result and told
  -- Noted first, with the tries that are left, so that a step that raises is not run again for the same without end.
  local last = widget._cellsTile
  local tile = { w = zone.w, h = zone.h, i18n = widget.i18n, scheme = scheme(widget), what = what,
    tries = (last and last.what == what and last.tries or TRIES) - 1 }
  widget._cellsTile = tile
  if count or newer then told.till = told.till or getTime() + COUNT_SHOWN_TICKS end
  local Notice = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/notice.lua", _G.rfsuite.loadMode or "t"))()
  local colors = _G.rfsuite.require("lib/color_schemes.lua").colors(tile.scheme)
  local t = widget.i18n and widget.i18n.t
  local text, more, short
  local result = cut and cut.result
  if cut and result.saved then
    -- Stored, and only the restart is missing: saving again would find nothing changed.
    text = (t and t("app.save.restart_unconfirmed")) or "Settings saved, but the flight controller's restart could not be confirmed. Power it off and on before flying."
  elseif cut and result.commitSent then
    -- The EEPROM write was out: its answer can have been on the way, and one refused for the arm is made up for at the disarm.
    text = (t and t("widgets.dashboard.save_unconfirmed")) or "Armed before the save was confirmed. Please check the settings."
    if result.reboot then
      more = (t and t("app.save.restart_unconfirmed_failed")) or "The flight controller's restart could not be confirmed. Power it off and on before flying."
    end
  elseif cut then
    text = (t and t("widgets.dashboard.save_cut")) or "Save cut short by arming. Please save again."
    if result.sentAny then more = (t and t("widgets.dashboard.save_cut_running")) or "Some of the new values may already be in use." end
  elseif newer then
    text = (t and t("widgets.dashboard.theme_newer")) or "This theme is written for a newer RFSuite. Some of it may not work."
    short = (t and t("widgets.dashboard.theme_newer_short")) or "Theme for a newer RFSuite"
  elseif not count then
    text = (t and t("widgets.dashboard.cells_unclear")) or "Cell count unclear, please check the battery settings"
  elseif count.estimated then
    text = (t and t("widgets.dashboard.cells_estimated")) or "about %dS, estimated"
  else
    text = (t and t("widgets.dashboard.cells_detected")) or "%dS detected"
  end
  local w = math.min(cut and CUT_MAX_W or MAX_W, zone.w - 2 * MARGIN)
  if count then
    text = string.format(text, count.cells)
    -- No wider than its few words.
    local textW = lcd.sizeText(text, _G.STDSIZE or 0)
    w = math.min(w, textW + 2 * PADDING_X)
  end
  local x = math.floor((zone.w - w) / 2)
  local room = math.min(cut and CUT_MAX_H or MAX_H, math.floor(zone.h * (cut and CUT_SHARE or SHARE)))
  local nodes = {}
  local shown
  if cut then
    -- The first sentence is the title, and the rest one paragraph under it. In a small zone without what is said beside it, or alone.
    local title, rest = string.match(text, "^(.-%.) (.+)$")
    title = title or text
    shown = more and Notice.append(nodes, x, 0, w, room, title, { (rest and rest .. " " or "") .. more }, colors)
      or rest and Notice.append(nodes, x, 0, w, room, title, { rest }, colors)
      or Notice.append(nodes, x, 0, w, room, title, {}, colors)
  else
    -- In a small zone the short words.
    shown = Notice.append(nodes, x, 0, w, room, text, {}, colors) or short and Notice.append(nodes, x, 0, w, room, short, {}, colors)
  end
  if not shown then
    -- For the cut save alone: another kind that finds no room either would call it back, and the two would take turns for ever.
    if cut then widget._cutTooBig = { cut = cut, w = zone.w, h = zone.h } end
    tile.tries = 0
    log("debug", "line at the lower edge: no room in %sx%s", tostring(zone.w), tostring(zone.h))
    return
  end
  -- As high as its rows, down at the edge: it covers no more of the theme than it has to.
  local last = nodes[#nodes]
  local h = last.y + last.h + PADDING_Y
  for i = 1, #nodes do nodes[i].y = nodes[i].y + zone.h - h - MARGIN end
  nodes[1].h = h
  nodes[#nodes + 1] = { type = "rectangle", x = x, y = nodes[1].y, w = w, h = h,
    color = (count or newer) and colors.accent or colors.warning, filled = false, thickness = 2, rounded = 7 }
  if what ~= UNCLEAR then
    -- The arm state as well: taking the line off can wait for a scene in work.
    local Msp, state = cut and _G.rfsuite.require("tasks/msp/runtime.lua"), widget.state
    local function visible()
      return tile.what ~= nil and state.armed ~= true and (not newer or state.armedTaken == true) and (not Msp or disarmedNow(Msp))
    end
    for i = 1, #nodes do nodes[i].visible = visible end
  end
  lvgl.build(nodes)
  tile.nodes = nodes
  if newer then
    -- Its time runs from here. Until now it was that of a word without room, which ends as well.
    if not newer.shown then newer.shown, newer.till = true, getTime() + COUNT_SHOWN_TICKS end
    _G.rfsuite.newerThemes[newer.path] = true
  end
  if cut then
    cut.told = true
    log("info", "the pilot is told of the save that arming cut, page=%s stored=%s sent=%s",
      tostring(result.pageId), tostring(result.saved), tostring(result.sentAny or result.commitSent))
  else
    log("debug", "%s up, %dx%d", kind(what), w, h)
  end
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
  local current = tile ~= nil and tile.what == what and fits(tile, widget)
  if what and (tile == nil or current and not tile.nodes and tile.tries > 0) then
    widget._job = { kind = "cells_notice", step = makeStep, oneShot = true, fullscreen = false }
  elseif tile ~= nil and not current then
    if tile.nodes and tile.what == UNCLEAR then
      -- The build of the scene drops it (`lay`); one that was never drawn needs none.
      widget.built = false
    else
      drop(widget, tile)
    end
  elseif tile == nil and widget._newerTheme == nil and _G.rfsuite.clearModule then
    -- Asked for a word whose time was over by then, and not for one or for a cut save that waits for the arm state.
    local saves = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
    if not (saves and saves.cutByArm) then _G.rfsuite.clearModule("widgets/dashboard/cells_notice.lua") end
  end
end

return M
