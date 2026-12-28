-- What stands on screen while the suite's tool opens inside the dashboard. Offline, from the repository
-- root:
--
--   lua5.3 bin/dashboard/verify_tool_open_cover.lua [--verbose]
--   lua5.3 bin/dashboard/verify_tool_open_cover.lua --self-test [n]   proves the checks can go red, for
--                                                        every planted fault or for the n-th alone
--
-- After a widget pass EdgeTX calls the functions that properties of the scene are bound to, on what the pass
-- left of its instruction limit, and disables the widget on a stop there. The tool does not draw before it has
-- loaded, been initialised and written its colours, so the scene the pilot pressed on must be gone by the
-- end of the first of those passes.
--
-- The real dashboard, the real rolling menu and the real tool, on the stub radio and the scripted flight
-- controller of bin/accounting/stubs. Checked: the menu's scene is taken down by the first pass of the
-- open and nothing binds a function until the tool draws, on the pass it drew on before; where the open ends
-- early -- full screen left, the model armed, the widget in the background, a tool that does not load, a
-- dashboard build still queued at the request, full screen left once the tool is initialised -- the dashboard
-- is built again; a stop in the taking down is tried again and given up after twelve; a notice that cannot be
-- made still takes the scene down.
--
-- No pixels, hardware or timing are measured. Exit status: 0 green, 1 failed expectations, 2 invalid
-- arguments.

local verbose, selfTest, only = false, false, nil
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then
    verbose = true
  elseif arg[i] == "--self-test" then
    selfTest = true
  elseif selfTest and only == nil and string.match(arg[i], "^[1-9]%d*$") then
    only = tonumber(arg[i])
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_tool_open_cover.lua [--verbose | --self-test [n]]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR = "src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

local HOST_FILE = "src/rfsuite/widgets/dashboard/tool_host.lua"
local HOST_PATH = "/SCRIPTS/RFSUITE/core/widgets/dashboard/tool_host.lua"
local HOME_PATH = "/SCRIPTS/RFSUITE/core/ui/home.lua"
local PAGE = "settings_dashboard_quick_menu_page"
local NOTICE = "Opening..."
local GIVE_UP = 12
-- Passes from the request to the tool's first own scene: load, init, the colours, the first build.
local DRAWN_ON = 4

local checks, failures, quiet = 0, 0, false
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not quiet then print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "")) end
  elseif verbose then
    print("ok   " .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

-- ---------------------------------------------------------------------------
-- The world
-- ---------------------------------------------------------------------------

local widget, Views, Host, frameId
-- The arming flags the flight controller sends.
local armed = 0

local function pass(event)
  Stubs.tick()
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 100, -60
  frameId = (frameId + 1) & 0xFF
  Stubs.pushFrame(0x88, { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, armed })
  widget.refresh(widget, event, nil)
end

local function run(n, event, stop)
  for i = 1, n do
    pass(event)
    if stop and stop() then return i end
  end
  return nil
end

-- What is on screen: how many properties are bound to a function, a press among them, and whether the
-- opening notice stands.
local function screen()
  local bound, nodes, notice = 0, 0, false
  local function walk(node)
    for key, value in pairs(node) do
      if type(value) == "function" then
        bound = bound + 1
      elseif type(value) == "table" then
        walk(value)
      elseif key == "text" and value == NOTICE then
        notice = true
      elseif key == "type" then
        nodes = nodes + 1
      end
    end
  end
  for _, tree in ipairs(Stubs.lvgl.trees) do walk(tree) end
  return bound, nodes, notice
end

--- A connected dashboard at full screen with the rolling menu up. `mutate` rewrites the tool host's
--- source, for the self-test.
local function newWorld(mutate)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId, armed = 0, 0
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  -- What the dashboard decodes from the frames reaches the radio's sensors.
  local publish = _G.setTelemetryValue
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  if mutate then
    local load_ = _G.loadScript
    _G.loadScript = function(path, mode)
      if path ~= HOST_PATH then return load_(path, mode) end
      local f = assert(io.open(HOST_FILE, "rb"))
      local text = string.gsub(f:read("a"), "\r\n", "\n")
      f:close()
      return assert(load(mutate(text), "@" .. HOST_FILE))
    end
  end
  widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 480 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.general = widget.preferences.general or {}
  widget.preferences.general.menu_style = "rotary"
  widget.preferences.dashboard = widget.preferences.dashboard or {}
  widget.preferences.dashboard.standby_intro_seen = true
  run(400, nil)
  assert(_G.rfsuite.session.mcu_id, "the connect did not finish")
  Views = assert(_G.rfsuite.require("widgets/dashboard/views.lua"))
  Host = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
  run(5, 0)
  Views.navigate(widget, "openView:menu")
  assert(run(40, 0, function()
    return widget.built == true and widget._job == nil and Views.topRoll(widget) ~= nil and Views.topRoll(widget).levels ~= nil
  end), "the rolling menu did not come up")
end

-- The press on a page's row, from where the roll hands it on (menu_roll_sources.lua, `act`).
local function press()
  local Roll = assert(_G.rfsuite.require("widgets/dashboard/menu_roll.lua"))
  assert(Views.visit(widget, PAGE, Roll.place(Views.topRoll(widget))) == true, "the visit was refused")
end

-- Whether the dashboard stands again: the tool gone, a scene built, and not the notice.
local function dashboardBack()
  local _, nodes, notice = screen()
  return widget._toolHost == nil and widget.built == true and widget._job == nil and nodes > 0 and not notice
end

-- ---------------------------------------------------------------------------
-- The cases
-- ---------------------------------------------------------------------------

local function openCase(mutate)
  newWorld(mutate)
  local before = screen()
  check(before > 20, "control: the rolling menu binds functions", before)
  press()
  pass(0)
  local host = widget._toolHost
  local bound, nodes, notice = screen()
  check(host ~= nil and host.home ~= nil, "the first pass loads the tool, as before")
  check(bound == 0, "the first pass leaves nothing on screen that calls back", bound)
  check(notice and nodes == 2, "the opening notice stands, on a page of its own", nodes)
  check(widget._treeKind == nil and widget._treeKey == nil, "the scene is off the dashboard's record", widget._treeKind)
  pass(0)
  check(host ~= nil and host.phase == "run", "the second pass brings the tool up, as before", host and host.phase)
  check((screen()) == 0, "nothing calls back on the pass that initialises the tool", (screen()))
  -- Until the tool draws, the notice is the one scene.
  local drawn = run(20, 0, function()
    local now, _, stands = screen()
    if stands then check(now == 0, "nothing calls back while the notice stands", now) end
    return not stands
  end)
  check(drawn ~= nil and 2 + drawn == DRAWN_ON, "the tool draws on the pass it drew on before", drawn and 2 + drawn)
  check(widget._toolHost == host and host ~= nil, "the tool is open on the page")
end

local function leaveCase(name, mutate, leave)
  newWorld(mutate)
  press()
  pass(0)
  local _, _, notice = screen()
  check(notice, name .. ": the notice stands")
  leave()
  check(widget._toolHost == nil, name .. ": the open has ended")
end

local function endingCases(mutate)
  leaveCase("full screen left", mutate, function() pass(nil) end)
  check(run(60, nil, dashboardBack) ~= nil, "full screen left: the dashboard is built again")

  -- Armed and staying so: the dashboard comes back as an armed one. Here the widget decodes the telemetry
  -- itself, its decoded value stands before the radio's sensor (lib/sensors.lua, `directValue`), and nothing
  -- decodes before the tool runs: the arm state is answered for that pass, and the frames carry it on.
  leaveCase("armed", mutate, function()
    local Armed = _G.rfsuite.require("lib/armed.lua")
    local isArmed = Armed.isArmed
    check(isArmed() == false, "armed: disarmed before (control)")
    armed = 1
    Armed.isArmed = function() return true end
    pass(0)
    Armed.isArmed = isArmed
  end)
  check(run(100, 0, dashboardBack) ~= nil and widget.state.armed == true, "armed: the dashboard is built again, armed",
    widget.state.armed)

  leaveCase("background", mutate, function() widget.background(widget) end)
  check(run(60, nil, dashboardBack) ~= nil, "background: the dashboard is built again")

  -- Full screen left once the tool is initialised and has not drawn: its own closing sequence.
  newWorld(mutate)
  press()
  pass(0)
  pass(0)
  check(widget._toolHost ~= nil and widget._toolHost.phase == "run", "left after init: the tool is up")
  check(run(120, nil, dashboardBack) ~= nil, "left after init: the dashboard is built again")

  -- A tool that does not load.
  newWorld(mutate)
  press()
  local load_ = _G.loadScript
  _G.loadScript = function(path, mode)
    if path == HOME_PATH then return nil, "not there" end
    return load_(path, mode)
  end
  pass(0)
  _G.loadScript = load_
  check(widget._toolHost == nil, "not loaded: the open has ended")
  check(run(60, 0, dashboardBack) ~= nil, "not loaded: the dashboard is built again")

  -- A request that leaves the dashboard's queued build where it is. The views drop theirs on every way in
  -- (views.lua, `invalidate`), so this asks the host itself.
  newWorld(mutate)
  widget.built, widget.renderKey = false, nil
  local queued = run(10, 0, function() return widget._job ~= nil end)
  check(queued ~= nil, "mid-build: a build is queued")
  check(Host.request(widget, PAGE, true) == true and widget._job ~= nil, "mid-build: the request leaves it queued")
  pass(0)
  local _, _, notice = screen()
  check(notice, "mid-build: the notice stands")
  check(widget._treeKind == nil and widget._treeKey == nil, "mid-build: the scene is off the dashboard's record")
  pass(nil)
  check(widget._toolHost == nil and widget._job == nil, "mid-build: the open has ended, no build is left over")
  check(run(60, nil, dashboardBack) ~= nil, "mid-build: the dashboard is built again")
end

local function stoppedCases(mutate)
  -- Once at the clear, once at the build after it.
  for _, name in ipairs({ "clear", "build" }) do
    newWorld(mutate)
    press()
    local real, fired = lvgl[name], false
    lvgl[name] = function(...)
      if not fired then
        fired = true
        error("CPU limit")
      end
      return real(...)
    end
    pass(0)
    local host = widget._toolHost
    check(fired, "stopped at the " .. name .. ": the stop happened")
    check(host ~= nil and host.phase == "load" and host.home == nil, "stopped at the " .. name .. ": the open waits", host and host.phase)
    pass(0)
    lvgl[name] = real
    local bound, _, notice = screen()
    check(notice and bound == 0, "stopped at the " .. name .. ": the next pass takes the scene down", bound)
    check(host ~= nil and host.home ~= nil, "stopped at the " .. name .. ": and loads the tool")
  end

  newWorld(mutate)
  press()
  local real = lvgl.build
  lvgl.build = function() error("CPU limit") end
  local ended = run(GIVE_UP + 5, 0, function() return widget._toolHost == nil end)
  lvgl.build = real
  check(ended == GIVE_UP, "stopped every time: given up", ended)
  check(run(60, 0, dashboardBack) ~= nil, "stopped every time: the dashboard is built again")

  -- The colours cannot be read: no notice, and the scene goes all the same.
  newWorld(mutate)
  press()
  local Schemes = _G.rfsuite.require("lib/color_schemes.lua")
  local colors = Schemes.colors
  Schemes.colors = function() error("no colours") end
  pass(0)
  Schemes.colors = colors
  local bound, nodes = screen()
  check(bound == 0 and nodes == 0, "no notice: the scene goes all the same", bound)
  check(widget._toolHost ~= nil and widget._toolHost.home ~= nil, "no notice: the tool loads")
end

local function all(mutate)
  openCase(mutate)
  endingCases(mutate)
  stoppedCases(mutate)
end

-- ---------------------------------------------------------------------------

local function swap(from, to)
  return function(text)
    local at, last = string.find(text, from, 1, true)
    assert(at, "the planted fault's place is not in the file: " .. from)
    assert(not string.find(text, from, last + 1, true), "the planted fault's place is there twice: " .. from)
    return string.sub(text, 1, at - 1) .. to .. string.sub(text, last + 1)
  end
end

if selfTest then
  local faults = {
    { "the scene stays", swap("  if not coverScene(widget, host) then return end\n", "") },
    { "the notice calls back", swap("color = colors.text, align = CENTER", "color = function() return colors.text end, align = CENTER") },
    { "the open takes a pass more", swap("  host.covered = true\n  if not ok then\n",
      "  host.covered = true\n  if ok then return false end\n  if not ok then\n") },
    { "the record stays", swap("  widget._treeKind, widget._treeKey = nil, nil\n", "") },
    { "a stop is not tried again", swap("    stopped(widget, host, err, \"cover\")\n    return false\n",
      "    host.covered = true\n") },
    { "a stop is not counted", swap("    stopped(widget, host, err, \"cover\")\n", "") },
    { "no notice, and the scene stays", swap("    pcall(lvgl.clear)\n", "") },
  }
  if only then
    faults = { faults[only] }
    if #faults == 0 then
      io.stderr:write("verify_tool_open_cover: there is no planted fault " .. only .. "\n")
      os.exit(2)
    end
  end
  -- A fault counts as seen by a failed check, so the file as it stands has to pass every one of them.
  all(nil)
  if failures > 0 then
    print("verify_tool_open_cover self-test: " .. failures .. " checks fail without a planted fault")
    os.exit(1)
  end
  local missed = 0
  quiet = true
  for _, fault in ipairs(faults) do
    checks, failures = 0, 0
    local ok, err = pcall(all, fault[2])
    -- A fault that stops the cases counts as seen only through a failed check before it.
    if failures == 0 then
      missed = missed + 1
      print("NOT SEEN " .. fault[1] .. (ok and "" or (": " .. tostring(err))))
    elseif verbose then
      print("seen " .. fault[1] .. "  (" .. failures .. " of " .. checks .. ")")
    end
  end
  Stubs.releaseCard()
  print(string.format("verify_tool_open_cover self-test: %d planted faults, %d not seen", #faults, missed))
  os.exit(missed == 0 and 0 or 1)
end

all(nil)
Stubs.releaseCard()
print(string.format("verify_tool_open_cover: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
