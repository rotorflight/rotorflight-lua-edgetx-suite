-- The installed themes for a settings page, read a few folders per pass under a loading bar.
--
-- The theme scan loads every installed theme's init.lua. Opened from the dashboard, the tool runs
-- inside the widget's per-call instruction limit, and a page that takes the whole scan in its build
-- pays for it in the same call that lays the page out. This takes it in the steps dashboard/lib.lua
-- offers (newThemeScan), each reading a few themes; the build that draws the page still goes through
-- the finished list.
--
-- `ui` is the page's own state: `ui.themes` is the finished list, `ui.themeScan` the scan under way.
-- The page calls ready() in its build and step() in its wakeup.

local M = {}

-- How often in a row the scan may be stopped at one place before the build takes it over.
local STOPS_AT_ONE_PLACE = 5

--- Whether the list is there. Until it is, the loading bar is appended to `children` and the page
--- draws nothing else. `bar` is what ui/loading_overlay.lua takes, and shows how far the scan is;
--- `bar.share` is the part of it the scan fills where the page reads something else after it.
--- `bar.onward`, where the page gives one, turns the place reached into what the bar shows.
--- `armed` is the build's: the host calls no page's wakeup while the craft is armed, so the scan is
--- then taken here in one go. That is the tool on its own, which has no such limit; the dashboard
--- closes the tool on arming.
function M.ready(ui, lib, children, bar, armed)
  if not ui.themes then
    ui.themeScan = ui.themeScan or lib.newThemeScan()
    -- Stuck: one theme costs more than a call may, so no wakeup gets past it. Taken here, the stop is
    -- the build's, and the host says that the page could not be drawn instead of loading for ever.
    if armed or ui.themeScan.stuck then
      while not ui.themeScan.step() do end
    end
    ui.themes = ui.themeScan.themes
  end
  if ui.themes then
    ui.themeScan = nil
    return true
  end
  local scan, share, onward = ui.themeScan, bar.share or 1, bar.onward
  bar.progress = function()
    local at = scan.progress() * share
    return onward and onward(at) or at
  end
  local load = _G.rfsuite.require
  local overlay = load and load("ui/loading_overlay.lua")
    or assert(loadScript(_G.rfsuite.paths.core .. "/ui/loading_overlay.lua", "t"))()
  overlay.append(children, bar)
  return false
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
