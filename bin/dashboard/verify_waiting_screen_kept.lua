-- The screen that waits for the link is drawn on the pass after the link was lost. Offline:
--
--   lua5.3 bin/dashboard/verify_waiting_screen_kept.lua
--   lua5.3 bin/dashboard/verify_waiting_screen_kept.lua --verbose
--
-- The pass that sees the link go queues the waiting screen -- the splash in flight, the standby on
-- the ground -- and the next pass builds it. In full screen that next pass also finds that the
-- dashboard has stopped being ready and takes the full-screen mode again, which drops queued
-- full-screen jobs. With the waiting screen dropped as well, the pass went on as a state pass under
-- the old dashboard: with the link back by then, the reconnect's work and the getters of the whole
-- dashboard ran in one widget call. EdgeTX asks those getters after refresh() on the same
-- instruction limit and outside any pcall of the widget, and one stopped there switches the
-- widget off until the model is loaded again.
--
-- The dashboard's real runtime runs in the accounting world (bin/accounting/stubs), at full screen
-- and in its zone, on two themes, with passes 0.1 s apart so that every pass is a logic tick.
--
-- What is checked:
--   queued    the pass that sees the loss queues the waiting screen, with the dashboard still up;
--   drawn     the next pass starts that build and does no state work, whether the link is still
--             away or back;
--   stands    the build runs to its end and the waiting screen is on screen;
--   once      while the link stays away, the finished screen is not built again;
--   returns   the dashboard is on screen again after the link has come back;
--   dropped   what still has to drop a queued job does: opening a view between the two passes, a
--             key cleared between them, and a theme's own view that is named like the splash;
--   landing   a link lost once the dashboard has read the disarm ends on the flight's summary, also where it goes while
--             the disarm's tasks still run (at least one of the moments tried has to be such a one).
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_waiting_screen_kept.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail and ("  (" .. detail .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

local linkUp = true
local clears = 0

-- A connected dashboard on `theme`, at full screen (`event` 0) or in its zone (`event` nil).
local function start(theme, event, armed)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  linkUp = true
  -- What the suite takes the link from (tasks/msp/runtime.lua, isConnected).
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local clear = _G.lvgl.clear
  _G.lvgl.clear = function(...) clears = clears + 1; return clear(...) end
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  local function pass()
    Stubs.tick()
    widget.refresh(widget, event, nil)
  end
  for _ = 1, 400 do pass() end
  if armed then
    -- Spooled up, then under power: the flight phase, and not only the armed one.
    Stubs.sensors["Gov"] = 2
    Stubs.sensors["ARM"] = 1
    for _ = 1, 60 do pass() end
    Stubs.sensors["Gov"] = 4
    Stubs.sensors["Thr%"] = 50
    for _ = 1, 120 do pass() end
  end
  return widget, pass
end

local function lose(theme, surface, armed, backAtOnce)
  local tag = string.format("%s, %s, %s, link %s on the next pass", theme, surface,
    armed and "in flight" or "on the ground", backAtOnce and "back" or "still away")
  local widget, pass = start(theme, surface == "full screen" and 0 or nil, armed)
  local waiting = armed and "splash" or "standby"
  local dashboard = widget._treeKind
  check(widget.connectionReady == true and widget.built == true
    and widget.flightMode == (armed and "inflight" or "preflight"),
    tag .. ": the dashboard is up before the loss", tostring(widget.flightMode))

  linkUp = false
  pass()
  local job = widget._job
  check(job ~= nil and job.kind == waiting and widget._treeKind == dashboard,
    tag .. ": queued -- the pass that sees the loss queues the waiting screen under the dashboard",
    job and job.kind or "no job")

  if backAtOnce then linkUp = true end
  local tick0 = widget._lastLogicTick
  pass()
  -- The splash is built in this one pass; the standby takes several and keeps its job meanwhile.
  local started = widget._treeKind == waiting or (widget._job ~= nil and widget._job == job and (job.passes or 0) > 0)
  check(started, tag .. ": drawn -- the next pass builds it",
    "job " .. tostring(widget._job and widget._job.kind) .. ", on screen " .. tostring(widget._treeKind))
  check(widget._lastLogicTick == tick0, tag .. ": drawn -- and does no state work beside it")

  for _ = 1, 10 do
    if widget._treeKind == waiting then break end
    pass()
  end
  check(widget._treeKind == waiting and widget.built == true and widget._treeKey ~= nil,
    tag .. ": stands -- the waiting screen is on screen, under its key", tostring(widget._treeKey))
  if not backAtOnce then
    local clears0 = clears
    for _ = 1, 10 do pass() end
    check(clears == clears0, tag .. ": once -- it is not built again while the link stays away",
      (clears - clears0) .. " more")
  end

  linkUp = true
  for _ = 1, 400 do pass() end
  check(widget.connectionReady == true and widget.built == true and widget._treeKind == dashboard,
    tag .. ": returns -- the dashboard is on screen again", tostring(widget._treeKind))
  Stubs.releaseCard()
end

-- The three things that come between the loss and the next pass and still drop the queued screen.
local function dropped(theme)
  local function lost()
    local widget, pass = start(theme, 0, true)
    linkUp = false
    pass()
    return widget, pass, widget._job
  end

  local widget, pass, job = lost()
  _G.rfsuite.require("widgets/dashboard/views.lua").navigate(widget, "openView:menu")
  pass()
  check(job ~= nil and (job.passes or 0) == 0 and widget._job ~= job and widget._treeKind ~= "splash",
    theme .. ": dropped -- a menu opened between the two passes takes the waiting screen's place",
    "job " .. tostring(widget._job and widget._job.kind))
  for _ = 1, 5 do pass() end
  check(widget._treeKind == "menu" and widget.built == true, theme .. ": dropped -- and the menu is on screen",
    tostring(widget._treeKind))

  widget, pass, job = lost()
  widget.renderKey = nil
  pass()
  check(job ~= nil and (job.passes or 0) == 0 and widget._job ~= job,
    theme .. ": dropped -- a job whose key was cleared is queued afresh")
  for _ = 1, 3 do pass() end
  check(widget._treeKind == "splash" and widget._treeKey ~= nil, theme .. ": dropped -- and stands under a key then")

  widget, pass = lost()
  local ran = 0
  widget._job = { kind = "splash", fullscreen = true, step = function() ran = ran + 1; return true end }
  pass()
  check(ran == 0, theme .. ": dropped -- a theme's view named like the splash is not taken for it")
  Stubs.releaseCard()
end

-- The link goes `after` passes after the pass on which the dashboard read the disarm, at full screen.
local function landing(theme, after)
  local widget, pass = start(theme, 0, true)
  Stubs.sensors["ARM"] = 0
  Stubs.sensors["Gov"] = 0
  Stubs.sensors["Thr%"] = 0
  for _ = 1, 10 do
    if widget.state.armed ~= true then break end
    pass()
  end
  check(widget.state.armed ~= true, theme .. ": landing -- the dashboard has read the disarm")
  for _ = 1, after do pass() end
  local busy = _G.rfsuite.require("tasks/events/runtime.lua").edgeChainActive() == "ondisarm"
  linkUp = false
  for _ = 1, 80 do pass() end
  check(widget.flightMode == "offline" and widget.built == true and widget._treeKind == "fs_theme",
    string.format("%s: landing -- the link lost %d passes after the disarm was read ends on the summary", theme, after),
    tostring(widget.flightMode) .. ", " .. tostring(widget._treeKind) .. (busy and ", disarm tasks running" or ""))
  Stubs.releaseCard()
  return busy
end

for _, theme in ipairs({ "system/default", "system/urban" }) do
  dropped(theme)
  local during = 0
  for after = 0, 9 do if landing(theme, after) then during = during + 1 end end
  check(during > 0, theme .. ": landing -- the link was lost while the disarm's tasks ran", during .. " of 10")
  for _, surface in ipairs({ "full screen", "zone" }) do
    for _, armed in ipairs({ true, false }) do
      lose(theme, surface, armed, false)
      lose(theme, surface, armed, true)
    end
  end
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
