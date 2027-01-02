-- What the RFSuite Service widget's tile says about the connection. Offline:
--
--   lua5.3 bin/dashboard/verify_service_tile.lua
--   lua5.3 bin/dashboard/verify_service_tile.lua --verbose
--
-- The widget's real runtime is created and refreshed as EdgeTX refreshes a widget on screen, over the
-- accounting stubs (EdgeTX, the flight controller, a temporary SD card), and the status line is read off
-- the tree it builds. What is checked:
--   service alone     the tile counts the connect tasks the widget runs, says Connected once they are
--                     through, and never before;
--   link lost         it says so, and comes back to Connected with the next link;
--   with a dashboard  the same, while the dashboard drives the work and this widget only draws;
--   armed at link-up  the connect tasks wait for the disarm, and the tile does not say Connected meanwhile;
--   short gap         a link gone for a second in flight: not Connected before the flight controller has
--                     answered again;
--   no answer         a flight controller that answers nothing usable, or not one of the connect tasks, is
--                     not called Connected once the tasks have been given up;
--   no list           the list of connect tasks cannot be loaded: not Connected before the runner has tried,
--                     Connected from then on, since nothing is left to wait for; and a model armed before the
--                     list was ever read is not called Connected until the disarm.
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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_service_tile.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()
local apiDir, apiFiles = ROOT .. "/src/rfsuite/tasks/msp/api", {}
do
  local windows = string.sub(package.config, 1, 1) == "\\"
  local pipe = assert(io.popen(windows and 'dir /b "' .. string.gsub(apiDir, "/", "\\") .. '"' or "ls -1 " .. apiDir .. " 2>/dev/null"))
  for name in pipe:lines() do
    if string.match(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end
  end
  pipe:close()
  table.sort(apiFiles)
end
local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0,
  ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1, ["EscT"] = 48, ["Tmcu"] = 39,
  ["Thr%"] = 0, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0,
}

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then
    print((ok and "ok   " or "FAIL ") .. label .. (detail and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

local Events, service, dashboard, tile
local linkUp = true

-- A radio just switched on, with the service widget alone. `list`: what the card gives for the connect
-- runner's list instead of the real one, `false` for nothing.
local asked = 0
local function start(list)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  -- The flight controller's answers: the canned one of every API module.
  FC.loadReplies(apiDir, apiFiles)
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  getRSSI = function() return linkUp and 96 or 0, 45, 42 end
  asked = 0
  local load = loadScript
  loadScript = function(path, ...)
    if string.find(path, "onconnect/manifest", 1, true) then
      asked = asked + 1
      if list ~= nil then return list or nil end
    end
    return load(path, ...)
  end
  -- The tile's status line: the third child of the one tree that starts with the SERVICE title.
  tile, dashboard = nil, nil
  local realBuild = lvgl.build
  lvgl.build = function(children, ...)
    if type(children) == "table" and children[2] and children[2].text == "SERVICE" and children[3] then
      tile = children[3].text
    end
    return realBuild(children, ...)
  end
  Events = _G.rfsuite.require("tasks/events/runtime.lua")
  service = _G.rfsuite.require("widgets/service/runtime.lua").new({ x = 0, y = 0, w = 200, h = 100 }, {})
end
start()

-- The connect tasks as the widgets run them, and whether their list has been asked for.
local function chain()
  local session = _G.rfsuite.session
  if not session then return 0, 0, 0, false end
  local saved = session.event_context
  session.event_context = "widget"
  local progress = Events.getOnconnectProgress()
  session.event_context = saved
  return progress.done, progress.total, progress.failed, progress.listed
end

-- Runs `n` cycles of 0.1 s. Returns whether the tile said Connected while tasks were still to do, and the
-- largest task count it named.
local function run(n)
  local early, named
  for _ = 1, n do
    Stubs.tick()
    if dashboard then dashboard.background(dashboard) end
    service.refresh(service)
    local done, total = chain()
    if tile == "Connected" and (total == 0 or done < total) then early = early or (done .. " of " .. total) end
    local m = string.match(tostring(tile), "%(%d+/(%d+)%)")
    if m then named = math.max(named or 0, tonumber(m)) end
    if _G.rfsuite.session and _G.rfsuite.session.event_context ~= nil then early = "the context was left set" end
  end
  return early, named
end

local function connects(label)
  local early, named = run(300)
  local done, total, failed = chain()
  check(total > 0 and done == total and failed == 0 and _G.rfsuite.session.fblConnected == true,
    label .. ": the connect tasks are through, each with its answer (control)", done .. " of " .. total .. ", failed " .. failed)
  check(named == total, label .. ": the tile counts the tasks the widget runs", tostring(named) .. " against " .. total)
  check(early == nil, label .. ": the tile does not say Connected before they are through", early)
  check(tile == "Connected", label .. ": the tile says Connected once they are through", tile)
end

local function loses(label)
  linkUp = false
  run(60)
  check(tile == "Waiting for MSP link", label .. ": a lost link is said", tile)
  linkUp = true
end

connects("service alone")
loses("service alone")
connects("service alone, second link")
loses("with a dashboard")
dashboard = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
connects("with a dashboard")

loses("armed at link-up")
dashboard = nil
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 1, 1
local early = run(100)
local done, total = chain()
check(done < total, "armed at link-up: the connect tasks wait (control)", done .. " of " .. total)
check(early == nil and tile ~= "Connected", "armed at link-up: the tile does not say Connected", tile)
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 0, 0
run(300)
check(tile == "Connected", "armed at link-up: Connected behind the disarm", tile)

-- A second without the link, armed: the connect runner is not reset for so short a loss.
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 1, 1
run(20)
linkUp = false
run(10)
linkUp = true
local said
for _ = 1, 20 do
  run(1)
  if tile == "Connected" and _G.rfsuite.session.fblConnected ~= true then said = tile end
end
check(_G.rfsuite.session.fblConnected ~= true, "short gap: the flight controller has not answered again (control)")
check(said == nil and tile ~= "Connected", "short gap: the tile does not say Connected on any pass", tile)
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 0, 0
run(300)
check(tile == "Connected", "short gap: Connected behind the disarm", tile)

-- One task without a usable answer, MSP_BATTERY_CONFIG; then a flight controller that answers nothing.
local API_VERSION, BATTERY_CONFIG = 1, 32
for _, case in ipairs({
  { "one task without its answer", BATTERY_CONFIG, "No MSP reply",
    function(failed) return failed > 0 and _G.rfsuite.session.fblConnected == true end },
  { "no usable API version", API_VERSION, "Loading data...", function() return _G.rfsuite.session.fblConnected ~= true end },
}) do
  local label, command, expected, missing = case[1], case[2], case[3], case[4]
  loses(label)
  local answer = FC.replies[command]
  assert(answer, "control: the stub answers command " .. command)
  FC.replies[command] = nil
  local connected = 0
  for _ = 1, 2000 do
    run(1)
    if tile == "Connected" then connected = connected + 1 end
  end
  local done, total, failed = chain()
  check(missing(failed), label .. ": what is meant to be missing is missing (control)",
    done .. " of " .. total .. ", failed " .. failed)
  check(connected == 0, label .. ": the tile does not say Connected on any pass", connected .. " passes")
  check(tile == expected, label .. ": the tile says " .. expected, tile)
  FC.replies[command] = answer
end

-- The list cannot be loaded: it is not there, or what is there gives no table. The runner tries once, on its first call.
for _, case in ipairs({ { "no list", false }, { "a broken list", function() end } }) do
  local label = case[1]
  start(case[2])
  -- The tile reads its status twice a second, so it may follow up to five passes behind.
  local before, passesBefore, since, left, passesAfter = 0, 0, nil, 0, 0
  for _ = 1, 260 do
    run(1)
    local connected = tile == "Connected"
    if asked > 0 then
      passesAfter = passesAfter + 1
      if connected then since = since or passesAfter elseif since then left = left + 1 end
    else
      passesBefore, before = passesBefore + 1, before + (connected and 1 or 0)
    end
  end
  local _, count, _, listed = chain()
  check(asked == 1 and listed == true and count == 0 and passesBefore > 0 and _G.rfsuite.session.fblConnected == true,
    label .. ": asked for once and empty, and the flight controller has answered (control)", asked .. " times, " .. count .. " tasks")
  check(before == 0, label .. ": the tile does not say Connected before it was asked for", before .. " of " .. passesBefore)
  check(since ~= nil and since <= 5 and left == 0, label .. ": the tile says Connected within half a second, and stays there",
    "from pass " .. tostring(since) .. " of " .. passesAfter .. ", left " .. left .. " times, " .. tostring(tile))
end

-- Armed before the list was ever read. The radio tells the arm with the first packet, as EdgeTX does.
start()
getSourceValue = function(name)
  local value = Stubs.sensors[name]
  if value ~= nil then return value, linkUp, linkUp end
end
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 1, 1
early = run(200)
local _, count, _, listed = chain()
check(asked == 0 and listed == false and count == 0,
  "armed at the first link: the list is not read (control)", asked .. " times, " .. count .. " tasks")
check(early == nil and tile == "Loading data...", "armed at the first link: the tile says Loading data...", tile)
Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 0, 0
run(300)
check(tile == "Connected", "armed at the first link: Connected behind the disarm", tile)

print(string.format("service tile: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
