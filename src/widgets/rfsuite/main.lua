-- Keep main.lua lightweight; it is loaded for all widgets at boot.
local name = "RFSuite"

if lvgl == nil then
  return {
    name = name,
    options = {},
    create = function() end,
    refresh = function()
      lcd.drawText(10, 10, "LVGL support required", COLOR_THEME_WARNING)
    end,
  }
end

local function logCreateFailure(err)
  local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.widget", "dashboard not created: " .. tostring(err), "error")
  end
  local fault = type(_G) == "table" and _G.rfsuite and _G.rfsuite.logFault
  if type(fault) == "function" then pcall(fault, "widget.create", err) end
end

local function isCpuLimitError(err)
  local fn = type(_G) == "table" and _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

-- One attempt at the dashboard: the widget, or nil and the reason.
local function build(zone, options)
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  -- Without the module loader nothing after it can work, so its error is the reason then.
  local reason = nil
  local requireChunk, err = loadScript("/SCRIPTS/RFSUITE/core/lib/require.lua", mode)
  if requireChunk then
    local okRequire, errRequire = pcall(requireChunk)
    if not okRequire then reason = errRequire end
  else
    reason = err
  end
  local appChunk, errApp = loadScript("/WIDGETS/rfsuite/app.lua", mode)
  if not appChunk then
    appChunk = loadScript("/SCRIPTS/RFSUITE/core/widgets/dashboard/runtime.lua", mode)
  end
  if not appChunk then return nil, errApp or reason or "app.lua did not load" end

  local ok, res = pcall(appChunk, zone, options)
  if ok and type(res) == "table" and type(res.new) == "function" then
    ok, res = pcall(res.new, zone, options)
  elseif ok and type(res) == "function" then
    ok, res = pcall(res, zone, options)
  end
  if not ok and isCpuLimitError(res) then return nil, res end
  if isCpuLimitError(reason) then return nil, reason end
  if ok and type(res) == "table" and type(res.refresh) == "function" then return res end
  if _G.rfsuite and type(_G.rfsuite.require) == "function" then reason = nil end
  return nil, reason or (not ok and res) or "no widget"
end

-- How often a dashboard that did not come up is tried again: a stopped one three times, since what the stopped call has
-- loaded stays loaded and the next one costs less, and one that raised another error once.
local RETRIES_STOPPED, RETRIES_FAILED = 3, 1

-- EdgeTX calls create() once and does not ask again until the model is loaded or the widget is added anew, so what a
-- failed create() leaves is what the pilot looks at. It leaves this: a widget that tries again from its next calls, one
-- attempt in each, and shows the reason once its tries are used up (refresh below).
local function create(zone, options)
  local ran, widget, reason = pcall(build, zone, options)
  if ran and widget then return widget end
  if not ran then reason = widget end
  logCreateFailure(reason)
  return { createError = tostring(reason), createZone = zone, createOptions = options,
    createRetries = isCpuLimitError(reason) and RETRIES_STOPPED or RETRIES_FAILED }
end

--- The next attempt of a widget create() has left. The count goes down before the work and never up, so a radio on which
--- the dashboard cannot come up stops trying.
local function createAgain(holder)
  local left = holder.createRetries - 1
  holder.createRetries = left
  local widget, reason = build(holder.createZone, holder.createOptions)
  if widget then
    holder.createdLater = widget
    return
  end
  holder.createError = tostring(reason)
  if left > RETRIES_FAILED and not isCpuLimitError(reason) then holder.createRetries = RETRIES_FAILED end
  logCreateFailure(reason)
end

-- What a call is for: the dashboard, which for a widget create() had to leave is the one that came up later. Nil where
-- the call has gone into an attempt.
local function dashboardOf(widget)
  if widget == nil or widget.createError == nil then return widget end
  if widget.createdLater then return widget.createdLater end
  if widget.createRetries <= 0 then return widget end
  local ok, err = pcall(createAgain, widget)
  if not ok then
    widget.createError = tostring(err)
    logCreateFailure(err)
  end
  return nil
end

-- The package builder writes the build's language in place of these calls; from a source tree the
-- English text stands. No file is read for them: what failed may be the reading of files.
local function tr(_, fallback) return fallback end

-- What stands where the dashboard could not be created. The radio's own colours on a ground of its
-- own, since the zone is transparent, and nothing of the suite's that could fail a second time. Not
-- under a pcall: should this fail as well, EdgeTX shows its own error text in the zone.
local function showCreateFailure(widget, event)
  local fullscreen = event ~= nil
  local zone = widget.createZone
  local w, h = fullscreen and LCD_W or zone.w, fullscreen and LCD_H or zone.h
  if widget.createShown == fullscreen and widget.createW == w and widget.createH == h then return end
  widget.createShown, widget.createW, widget.createH = fullscreen, w, h
  local font = fullscreen and 0 or SMLSIZE
  -- The file's name without its folders, which is what a zone has room for.
  local reason = string.gsub(widget.createError, "[%w_%-%.@/]*/(%w)", "%1")
  lvgl.clear()
  lvgl.build({
    { type = "rectangle", x = 0, y = 0, w = w, h = h, color = COLOR_THEME_SECONDARY3, filled = true },
    { type = "box", x = 6, y = 4, w = w - 12, h = h - 8, flexFlow = lvgl.FLOW_COLUMN, flexPad = 4, children = {
      { type = "label", w = w - 12, font = font, color = COLOR_THEME_WARNING,
        text = tr("widgets.dashboard.create_failed", "RFSuite could not start the dashboard") },
      { type = "label", w = w - 12, font = font, color = COLOR_THEME_PRIMARY1, text = reason },
      { type = "label", w = w - 12, font = font, color = COLOR_THEME_PRIMARY1,
        text = tr("widgets.dashboard.create_failed_hint", "Restart the radio. If it stays, report it with a photo of this text.") },
    } },
  })
end

local function nowSeconds()
  if getTime then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then
      return value / 100
    end
  end
  return 0
end

-- A caught error, on its way to the card, so the reason a pass failed outlives the pass. The
-- module is loaded here rather than at the top of the file because this one is read for every
-- widget at boot and a fault is not the common case; lib/log_sink.lua then makes the same check
-- again itself and writes nothing while the option is off.
--
-- `work`, where given, is the work class the dashboard last named for the pass (its `_passWork`,
-- the word its `long pass:` and `pass gap` lines carry), so the line says where the pass stopped and
-- not only why. The dashboard names it part way into a pass, so a stop before that point names the
-- previous pass's work; hence "last work". Only the log line carries it: the card's fault record
-- keeps the error text as it was.
local function logFault(context, err, work)
  local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emit) == "function" then
    local line = tostring(context) .. " stopped: " .. tostring(err)
    if work ~= nil then line = line .. " (last work " .. tostring(work) .. ")" end
    pcall(Log.emit, "rfsuite.widget", line, "error")
  end

  local fn = type(_G) == "table" and _G.rfsuite and _G.rfsuite.logFault
  if type(fn) == "function" then
    pcall(fn, context, err)
    return
  end

  local prefs = type(_G) == "table" and _G.rfsuite and _G.rfsuite.preferences or nil
  local general = prefs and prefs.general
  if type(general) ~= "table" or general.log_to_card ~= true then return end

  local requireModule = _G.rfsuite and _G.rfsuite.require
  if type(requireModule) ~= "function" then return end

  local okLoad, sink = pcall(requireModule, "lib/log_sink.lua")
  if okLoad and type(sink) == "table" and type(sink.fault) == "function" then
    pcall(sink.fault, context, err)
  end
end

local function update(widget, options)
  if widget and widget.createError then
    widget.createOptions = options
    widget = widget.createdLater
  end
  if widget and widget.update then
    local ok, err = pcall(widget.update, widget, options)
    if not ok then
      logFault("widget.update", err)
      if isCpuLimitError(err) then
        widget._cpuBackoffUntil = nowSeconds() + 0.8
      end
    end
  end
end

-- A widget that is holding something the radio must not be left holding, given the chance to let
-- go while it is backed off.
--
-- A back-off is not a pause. The dashboard's in-flight tuning overlay drives the flight
-- controller by writing two of the radio's global variables, and every path that takes them back
-- to zero lives inside widget.refresh or widget.background -- neither of which is called for the
-- 1.2 s below. Left standing, the flight controller goes on stepping that parameter roughly five
-- times a second with nothing driving it. The widget installs this closure itself and it does
-- nothing at all when there is nothing standing; the pcall is because a widget that has just
-- failed must not be able to fail here as well.
local function letGoWhileBackedOff(widget)
  local release = widget and widget._inflightPanic
  if type(release) == "function" then pcall(release) end
end

-- EdgeTX stops every widget's refresh while a tool window is open, so a refresh after a pause is the
-- first moment after the suite's tool may have ended without putting the radio's theme colours back
-- (an exhausted memory, an error in its finaliser). The marker it leaves is read then, on the pass
-- after the pause is seen, and never during the pause: the tool's own background work may still run
-- (lib/theme_slots.lua, recover).
local REFRESH_PAUSE_S = 2
-- Only a marker on the card loads the module, and it is let go again unless this state holds colours
-- of its own, so a pause costs one fstat and keeps nothing. Never while the tool is open in this widget:
-- that tool owns the marker and the module instance (widgets/dashboard/tool_host.lua). A recover that
-- stops part way (the instruction limit) leaves the marker, and is tried again on the next passes, at
-- most RECOVER_TRIES times per pause, so one that keeps stopping does not load the module every pass.
local RECOVER_TRIES = 3
local function recoverThemeSlots(widget)
  local root = _G.rfsuite
  local user = root and root.paths and root.paths.user
  if widget._toolHost ~= nil then return end
  if not (type(user) == "string" and type(fstat) == "function" and type(root.require) == "function") then return end
  if fstat(user .. "/theme_slots.txt") == nil then return end
  -- The load can stop as well as the recover (the instruction limit): either one is tried again.
  local ok, ThemeSlots = pcall(root.require, "lib/theme_slots.lua")
  local loaded = ok and type(ThemeSlots) == "table" and type(ThemeSlots.recover) == "function"
  -- rfsuite.require answers nil for a chunk that raised rather than raising itself.
  local done, err = false, ok and "module not loaded" or ThemeSlots
  if loaded then done, err = pcall(ThemeSlots.recover) end
  -- A recover that went through can still leave the marker (the card did not answer the read): that is
  -- unfinished too. Not a marker this state holds as its own, which recover leaves alone on purpose.
  if done then err = "the marker is still there" end
  if fstat(user .. "/theme_slots.txt") ~= nil and not (loaded and ThemeSlots.holding()) then
    local tries = (widget._themeRecoverTries or 0) + 1
    widget._themeRecoverTries = tries
    if tries < RECOVER_TRIES then widget._themeRecoverOwed = true end
    local Log = root.Log
    if type(Log) == "table" and type(Log.emit) == "function" then
      pcall(Log.emit, "rfsuite.widget", "theme slot recovery stopped (try " .. tries .. " of " .. RECOVER_TRIES
        .. "): " .. tostring(err), "warn")
    end
  end
  if loaded and not ThemeSlots.holding() and type(root.clearModule) == "function" then
    root.clearModule("lib/theme_slots.lua")
  end
end

-- A restore the hosted tool's close could not finish (the instruction limit): called again, pass by
-- pass, until it goes through -- on a background pass too, since a close while the widget is off
-- screen would otherwise leave the radio's own screens in the scheme until it is shown again.
local function finishThemeRestore(widget)
  local root = _G.rfsuite
  local ok, ThemeSlots = pcall(root.require, "lib/theme_slots.lua")
  if not (ok and type(ThemeSlots) == "table") then widget._themeRestoreOwed = nil; return end
  if pcall(ThemeSlots.restore, "owed by the hosted tool's close") then widget._themeRestoreOwed = nil end
end

local function refresh(widget, event, touchState)
  widget = dashboardOf(widget)
  if widget and widget.refresh then
    local now = nowSeconds()
    if widget._themeRestoreOwed and widget._toolHost == nil then
      finishThemeRestore(widget)
    end
    if widget._themeRecoverOwed then
      widget._themeRecoverOwed = nil
      recoverThemeSlots(widget)
    end
    local last = widget._lastRefreshAt
    widget._lastRefreshAt = now
    if last == nil or now - last > REFRESH_PAUSE_S then
      widget._themeRecoverOwed = true
      widget._themeRecoverTries = nil
    end
    local backoffUntil = tonumber(widget._cpuBackoffUntil) or 0
    if backoffUntil > 0 and now < backoffUntil then
      letGoWhileBackedOff(widget)
      -- The dashboard gets no pass here, and a touch still holds off its steps for a closed tool: noted, no step is taken.
      local note = touchState ~= nil and _G.rfsuite and _G.rfsuite.returnTool
      if type(note) == "function" then pcall(note, widget, touchState, true) end
      return
    end

    -- Read before the call: a job step that raises has its job dropped by the dashboard before the
    -- error reaches this point.
    local jobBefore = widget._job
    local ok, err = pcall(widget.refresh, widget, event, touchState)
    if not ok then
      logFault("widget.refresh", err, widget._passWork)
      if isCpuLimitError(err) then
        widget._cpuBackoffUntil = now + 1.2
        letGoWhileBackedOff(widget)
      end
      -- Clear any pending job so the widget cannot be pinned in the JOB branch
      -- for ever when a job step raises and unwinds past refresh (see #280).
      --
      -- The tree is kept only where nothing it shows can have moved: no job pending, before the
      -- pass or after it (what stands may be half built), a tree still marked built (one marked
      -- unbuilt is owed a build, whatever its key says), and the standby screen on record as
      -- the build for the key that stands, or for a key some path has cleared. The standby's key
      -- names everything its build reads, so a pass that changed what it shows has moved the key
      -- away from the record, however far it got before it stopped; a cleared key is computed
      -- again by the next pass, which keeps the standby or builds it by that key. Building it
      -- again there made the next pass draw the same screen -- after a stop on connect, for one --
      -- for nothing but the memory a rebuild costs. Any other surface is given up as before: a
      -- scene can change without its key moving (a zone view, a view's outcome, a theme load),
      -- and a pass stopped part way through such a change may not have marked the tree unbuilt.
      local job = jobBefore or widget._job
      widget._job = nil
      local key = widget.renderKey
      local kept = job == nil and widget.built == true and widget._treeKind == "standby"
        and widget._treeKey ~= nil and (key == nil or key == widget._treeKey)
      if kept then
        -- Its key is cleared, so the next pass takes the standby's keep path: the tree stays, and the
        -- texts its per-pass caches are keyed on are handed over afresh, which drops a cached ELRS or
        -- GPS answer the stopped pass had begun to replace -- the part of a rebuild a kept tree needs.
        widget.renderKey = nil
      else
        local wasBuilt = widget.built
        widget.built = false
        local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
        if (job ~= nil or wasBuilt) and type(Log) == "table" and type(Log.emit) == "function" then
          local why = job ~= nil and ("job " .. tostring(job.kind))
            or ("the " .. tostring(widget._treeKind or "screen") .. " is not kept")
          pcall(Log.emit, "rfsuite.widget", "rebuild: after a stopped pass, " .. why, "debug")
        end
      end
    end
  elseif widget and widget.createError then
    showCreateFailure(widget, event)
  end
end

-- The back-off is honoured here as well as in refresh(), because this is the path that can
-- loop. A background pass that hits the instruction limit is called again on the very next
-- host cycle with the same work in front of it, so a flag that is only read by refresh()
-- suppresses the pass the pilot is looking at and leaves the one that failed running. The
-- release is for the same reason it is in refresh(): a back-off is not a pause, and whatever
-- the widget was holding when it failed must not be left standing for the duration.
local function background(widget)
  -- Tried from here too: a dashboard on a screen page nobody looks at still makes the announcements.
  widget = dashboardOf(widget)
  if widget and widget.background then
    local now = nowSeconds()
    if widget._themeRestoreOwed and widget._toolHost == nil then
      finishThemeRestore(widget)
    end
    local backoffUntil = tonumber(widget._cpuBackoffUntil) or 0
    if backoffUntil > 0 and now < backoffUntil then
      letGoWhileBackedOff(widget)
      return
    end

    local ok, err = pcall(widget.background, widget)
    if not ok then
      logFault("widget.background", err)
      if isCpuLimitError(err) then
        widget._cpuBackoffUntil = now + 0.8
        letGoWhileBackedOff(widget)
      end
    end
  end
end

return {
  useLvgl = true,
  name = name,
  options = {},
  create = create,
  update = update,
  refresh = refresh,
  background = background,
}
