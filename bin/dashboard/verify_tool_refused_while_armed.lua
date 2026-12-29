-- The dashboard does not open the suite's tool while it shows the model as armed. Offline:
--
--   lua5.3 bin/dashboard/verify_tool_refused_while_armed.lua
--   lua5.3 bin/dashboard/verify_tool_refused_while_armed.lua --verbose
--
-- The real dashboard, MSP runtime and tool host run on the accounting stubs, at full screen, one host
-- cycle of the stub clock per pass. The model is armed; then its arming state cannot be read any more,
-- and the tool is asked for by the SYS key, by the action a theme's button sends, and as the rotary menu
-- visits a page.
--
-- What is checked, on two themes:
--   armed      control: with the reading there it is refused;
--   link       with the link lost it is refused, at once, behind it on the waiting screen, and 30 s later;
--   silent     with the arm sensors silent and the link up it is refused, also once the MSP runtime
--              has given its held answer up;
--   zero       at the moment the arm sensor is read as 0, before the dashboard takes it, it is refused;
--   disarmed   control: behind a disarm it opens and is up, each way;
--   connected  so it does behind a lost link, once the model has connected again and is disarmed.
-- No pixels and no timing are measured. Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_tool_refused_while_armed.lua [--verbose]\n")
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
local ARM_SENSORS = { ["ARM"] = true, ["ARMD"] = true }
local EVT_SYS = 0x0A05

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

local linkUp, armAnswers = true, "value"

-- An armed dashboard on `theme` at full screen. While the link is down the radio answers as EdgeTX does:
-- getValue() gives 0 for a telemetry source, getSourceValue() the last value, marked as not current.
local function armedOn(theme)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.installTool()
  for name, value in pairs(SENSORS) do Stubs.sensors[name] = value end
  linkUp, armAnswers = true, "value"
  _G.EVT_SYS_BREAK = EVT_SYS
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    if ARM_SENSORS[name] and armAnswers == "nothing" then return nil end
    if ARM_SENSORS[name] and armAnswers == "zero" then return 0 end
    if Stubs.sensors[name] ~= nil and not linkUp then return 0 end
    return stubValue(name)
  end
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil or (ARM_SENSORS[name] and armAnswers == "nothing") then return nil end
    if ARM_SENSORS[name] and armAnswers == "zero" then value = 0 end
    return value, linkUp, linkUp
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
  Stubs.sensors["Gov"], Stubs.sensors["ARM"] = 2, 1
  pass(20)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 4, 50
  pass(40)
  return widget, pass
end

local function runtimeArmed()
  return _G.rfsuite.require("tasks/msp/runtime.lua").getState().lastArmed == true
end

-- Asks for the tool each way; one that is let through is given the passes to come up and is taken back, so
-- every way is tried. Answers how many were let through, how many of them came up, and which.
local function ask(widget, pass)
  local ToolHost = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
  local Views = assert(_G.rfsuite.require("widgets/dashboard/views.lua"))
  local opened, up = {}, 0
  local function took(way)
    if widget._toolHost ~= nil then
      opened[#opened + 1] = way
      pass(10)
      if widget._toolHost ~= nil and widget._toolHost.phase == "run" then up = up + 1 end
      ToolHost.abandon(widget, "asked")
      pass(20)
    end
  end
  Views.navigate(widget, "openTool")
  took("button")
  Views.visit(widget, "setup_mixer_trims_page", {})
  took("visit")
  pass(1, EVT_SYS)
  took("key")
  return #opened, up, table.concat(opened, ", ")
end

local CASES = {
  { "armed, its reading there", 0, function() end },
  { "link lost, at once", 0, function() linkUp = false end },
  { "link lost, the waiting screen up", 10, function() linkUp = false end,
    function(widget) return widget._treeKind == "splash" end },
  { "link lost for 30 s", 300, function() linkUp = false end },
  { "arm sensors silent, at once", 0, function() armAnswers = "nothing" end },
  { "arm sensors silent for 8 s, given up by the runtime", 80, function() armAnswers = "nothing" end,
    function() return not runtimeArmed() end },
  { "arm sensor read as 0 at this moment", 0, function() armAnswers = "zero" end },
}

for _, theme in ipairs({ "system/default", "system/urban" }) do
  for _, case in ipairs(CASES) do
    local tag = theme .. ", " .. case[1]
    local widget, pass = armedOn(theme)
    check(widget.state.armed == true, tag .. ": the model is armed")
    case[3]()
    pass(case[2])
    check(widget.state.armed == true, tag .. ": the dashboard shows it as armed")
    if case[4] then check(case[4](widget), tag .. ": it has come to that") end
    local count, _, ways = ask(widget, pass)
    check(count == 0, tag .. ": the tool is refused", count > 0 and ("opened by " .. ways) or nil)
    Stubs.releaseCard()
  end

  local widget, pass = armedOn(theme)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 0, 0, 0
  pass(20)
  local count, up, ways = ask(widget, pass)
  check(count == 3 and up == 3, theme .. ", disarmed: the tool opens each way", ways .. "; " .. up .. " up")
  Stubs.releaseCard()

  widget, pass = armedOn(theme)
  linkUp = false
  pass(50)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 0, 0, 0
  linkUp = true
  pass(150)
  check(widget.state.fblConnected == true, theme .. ", connected again")
  count, up, ways = ask(widget, pass)
  check(count == 3 and up == 3, theme .. ", connected again, disarmed: the tool opens each way", ways .. "; " .. up .. " up")
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
