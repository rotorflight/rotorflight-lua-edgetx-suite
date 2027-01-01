-- A model that arms while the suite's tool is open in the dashboard gets its dashboard back at once. Offline:
--
--   lua5.3 bin/dashboard/verify_tool_closes_at_arming.lua
--   lua5.3 bin/dashboard/verify_tool_closes_at_arming.lua --verbose
--
-- While the tool is open no pass of the dashboard runs: nothing is announced, and the flight's record is
-- not opened. So behind the arming each pass the tool still takes is missing in the flight, and a flight
-- that is over before the tool is gone leaves nothing behind. The real dashboard, event runtime, tool host
-- and tool run on the accounting stubs, at full screen, one host cycle of the stub clock per pass.
--
-- What is checked, on two themes, with the tool on its menu, on a page, just coming up, and asked for
-- in the very moment of the arming:
--   control  without a tool the flight's record opens within a few passes;
--   gone     the tool is gone, and the record open, a few passes later than that at most;
--   release  the pages are let go in a pass of their own, with a tick of the MSP queue behind it, also where
--            the MSP runtime knew of the arming before the tool did;
--   ground   control: closed disarmed, the tool still waits its fifteen passes.
-- That nothing of a save goes out to an armed model meanwhile: bin/msp/verify_armed_while_closing.lua.
-- Passes are counted, no time is measured. Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_tool_closes_at_arming.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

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

local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local apiFiles = {}
do
  local pipe = assert(io.popen('ls -1 "' .. API_DIR .. '" 2>/dev/null'))
  for line in pipe:lines() do
    local name = string.match(line, "^[%w_]+%.lua")
    if name then apiFiles[#apiFiles + 1] = name end
  end
  pipe:close()
  table.sort(apiFiles)
  assert(#apiFiles > 0, "no MSP api modules found under " .. API_DIR)
end

-- The passes from the switch until the tool is gone and the record is open: the tool sees the arming, puts up
-- its closing screen, lets its pages go and ends, and the dashboard's next logic tick opens the record.
local MAX_LATE = 8

-- A connected dashboard on `theme` at full screen, disarmed.
local function dashboardOn(theme)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.installTool()
  for name, value in pairs(SENSORS) do Stubs.sensors[name] = value end
  _G.getRSSI = function() return 90, 45, 42 end
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil then return nil end
    return value, true, true
  end
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  local function pass(count, event)
    for _ = 1, count or 1 do
      Stubs.tick()
      widget.refresh(widget, event or 0, nil)
    end
  end
  for _ = 1, 600 do
    pass()
    if widget.connectionReady == true and widget.built == true and widget.state.fblConnected == true then break end
  end
  assert(widget.connectionReady == true and widget.state.fblConnected == true, "the dashboard did not connect")
  pass(30)
  return widget, pass
end

local function recording()
  local flight = _G.rfsuite.session and _G.rfsuite.session.flight
  return type(flight) == "table" and flight.armed == true
end

local function navigate(widget)
  assert(_G.rfsuite.require("widgets/dashboard/views.lua")).navigate(widget, "openTool")
end
local function visit(widget)
  assert(_G.rfsuite.require("widgets/dashboard/views.lua")).visit(widget, "setup_mixer_trims_page", {})
end
local OPENED = {
  { "the tool on its menu", navigate, 40, "run" },
  { "the tool on a page", visit, 40, "run" },
  { "the tool asked for as the model arms", navigate, 0, "load" },
  { "the tool just loaded", navigate, 2, "run" },
}

-- Arms, and answers the pass in which the tool was gone and the one in which the record ran.
local function arm(widget, pass, most)
  Stubs.sensors["Gov"], Stubs.sensors["ARM"] = 2, 1
  local gone, open
  for i = 1, most do
    pass()
    if widget._toolHost == nil then gone = gone or i end
    if recording() then open = open or i end
  end
  return gone, open
end

for _, theme in ipairs({ "system/default", "system/urban" }) do
  local widget, pass = dashboardOn(theme)
  check(not recording(), theme .. ": no record before the arming (control)")
  local _, plain = arm(widget, pass, 40)
  check(plain ~= nil and plain <= MAX_LATE, theme .. ", no tool: the record opens (control)", plain)
  Stubs.releaseCard()

  for _, case in ipairs(OPENED) do
    local tag = theme .. ", " .. case[1]
    widget, pass = dashboardOn(theme)
    case[2](widget)
    pass(case[3])
    check(widget._toolHost ~= nil and widget._toolHost.phase == case[4], tag .. ": it is open (control)")
    local gone, open = arm(widget, pass, 40)
    check(gone ~= nil and gone <= MAX_LATE, tag .. ": it is gone soon behind the arming", gone)
    check(open ~= nil and open <= MAX_LATE, tag .. ": the flight's record opens soon", open)
    Stubs.releaseCard()
  end

  widget, pass = dashboardOn(theme)
  visit(widget)
  pass(40)
  local Runtime = _G.rfsuite.require("tasks/msp/runtime.lua")
  Stubs.sensors["Gov"], Stubs.sensors["ARM"] = 2, 1
  Runtime.tick()
  check(Runtime.getState().lastArmed == true and widget._toolHost ~= nil, theme .. ", the MSP runtime knows first (control)")
  local tick, ticked = Runtime.tick, {}
  Runtime.tick = function(...) ticked[#ticked + 1] = true return tick(...) end
  pass(2)
  check(widget._toolHost ~= nil and #ticked == 1, theme .. ", the MSP runtime knows first: the pages go in a pass of their own, one tick behind",
    #ticked)
  pass()
  check(widget._toolHost == nil, theme .. ", the MSP runtime knows first: then the tool is gone")
  Stubs.releaseCard()

  widget, pass = dashboardOn(theme)
  navigate(widget)
  pass(40)
  widget._toolHost.home.requestClose()
  local passes = 0
  while widget._toolHost ~= nil and passes < 60 do
    pass()
    passes = passes + 1
  end
  check(passes > 15 and passes < 30, theme .. ", closed on the ground: it waits its passes (control)", passes)
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
