-- The installed themes for a settings page, read a few folders per pass under a loading bar.
--
-- The theme scan loads every installed theme's init.lua. Opened from the dashboard, the tool runs
-- inside the widget's per-call instruction limit, and a page that takes the whole scan in its build
-- pays for it in the same call that lays the page out. This takes it in the steps dashboard/lib.lua
-- offers (newThemeScan), so no pass grows with the number of themes installed.
--
-- `ui` is the page's own state: `ui.themes` is the finished list, `ui.themeScan` the scan under way.
-- The page calls ready() in its build and step() in its wakeup.

local M = {}

--- Whether the list is there. Until it is, the loading bar is appended to `children` and the page
--- draws nothing else; `bar` is what ui/loading_overlay.lua takes.
function M.ready(ui, lib, children, bar)
  if not ui.themes then
    ui.themeScan = ui.themeScan or lib.newThemeScan()
    ui.themes = ui.themeScan.themes
  end
  if ui.themes then
    ui.themeScan = nil
    return true
  end
  local load = _G.rfsuite.require
  local overlay = load and load("ui/loading_overlay.lua")
    or assert(loadScript(_G.rfsuite.paths.core .. "/ui/loading_overlay.lua", "t"))()
  overlay.append(children, bar)
  return false
end

--- One step of the scan under way; true while there is one. A finished scan asks for the build that
--- takes it over, on every pass until that build has run, so a build that was stopped is asked again.
function M.step(ui, requestRebuild)
  if not ui.themeScan then return false end
  if ui.themeScan.step() and requestRebuild then requestRebuild() end
  return true
end

return M
