-- The installed themes for a settings page, read a few folders per pass under a loading bar.
--
-- The theme scan loads every installed theme's init.lua. Opened from the dashboard, the tool runs
-- inside the widget's per-call instruction limit, and a page that takes the whole scan in its build
-- pays for it in the same call that lays the page out. This takes it in the steps dashboard/lib.lua
-- offers (newThemeScan), each reading a few themes; the build that draws the page still goes through
-- the finished list.
--
-- `ui` is the page's own state: `ui.themes` is the finished list, `ui.themeScan` the scan under way.
-- The page asks ready() in its getViewState, answers the loading view with progress() until it is, and calls
-- step() in its wakeup.

local M = {}

-- How often in a row the scan may be stopped at one place before the build takes it over.
local STOPS_AT_ONE_PLACE = 5

--- Whether the list is there.
--- `armed` is the host's: it calls no page's wakeup while the craft is armed, so the scan is
--- then taken here in one go. That is the tool on its own, which has no such limit; the dashboard
--- closes the tool on arming.
function M.ready(ui, lib, armed)
  if not ui.themes then
    ui.themeScan = ui.themeScan or lib.newThemeScan()
    -- Stuck: one theme costs more than a call may, so no wakeup gets past it. Taken here, the stop is
    -- the build's, and the host says that the page could not be drawn instead of loading for ever.
    if armed or ui.themeScan.stuck then
      while not ui.themeScan.step() do end
    end
    ui.themes = ui.themeScan.themes
  end
  if not ui.themes then return false end
  ui.themes = lib.currentThemes(ui.themes)
  ui.themeScan = nil
  return true
end

--- How far the scan is, 0 to 1.
function M.progress(ui)
  return ui.themeScan and ui.themeScan.progress() or 1
end

--- One step of the scan under way; true while there is one. A finished scan asks once for the build
--- that takes it over: the host makes a stopped build again itself, and a view over the page (the help
--- sheet, a notice) would be drawn again on every pass if this went on asking. Noted after the request,
--- so a pass stopped before it asks on the next one.
function M.step(ui, requestRebuild)
  local scan = ui.themeScan
  if not scan then return false end
  if scan.stuck then
    if not scan.asked and requestRebuild then
      requestRebuild()
      scan.asked = true
    end
    return true
  end
  -- Counted before the step, since a stopped one does not come back here, and taken off after it.
  local at = scan.progress()
  if scan.stoppedAt ~= at then scan.stoppedAt, scan.stops = at, 0 end
  scan.stops = scan.stops + 1
  if scan.stops > STOPS_AT_ONE_PLACE then
    scan.stuck = true
    return M.step(ui, requestRebuild)
  end
  local done = scan.step()
  scan.stops = 0
  if done and not scan.asked and requestRebuild then
    requestRebuild()
    scan.asked = true
  end
  return true
end

return M
