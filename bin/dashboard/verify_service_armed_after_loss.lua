-- How long a model with the RFSuite Service widget alone counts as armed after the link was lost in flight. Offline:
--
--   lua5.3 bin/dashboard/verify_service_armed_after_loss.lua
--   lua5.3 bin/dashboard/verify_service_armed_after_loss.lua --verbose
--
-- The widget's real runtime is refreshed as EdgeTX refreshes a widget on screen, over the accounting stubs
-- (EdgeTX, the flight controller, a temporary SD card). The sensors are the radio's own rows, as they are
-- where the background function script decodes the telemetry: without a link getValue() answers 0 and every
-- row is old (getSourceValue's second result), and a row is current again, with its new value, with its next frame.
-- What is checked, each time after a link lost while armed:
--   never identified         armed since before the first link, with the armed state found before the loss, so the flight
--                            controller could not be asked who it is: the model stays armed, and nothing is sent;
--   no armed state follows   the model stays armed for the five seconds the MSP runtime holds it, then the
--                            flight controller is asked again;
--   still armed              nothing is sent, also where the armed state comes late within the five seconds;
--   disarmed meanwhile       nothing is sent before the disarm is received, and it is taken with the next search of
--                            the sensor, two seconds apart;
--   the edges                with a disarm in between, the sensors are forgotten once as the flight controller is gone and
--                            once as it is identified, also where one call loses the link and finds it again;
--   beside a dashboard       the dashboard forgets them, not this widget, and taking over in flight repeats nothing.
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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_service_armed_after_loss.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install(ROOT)
FC.install(Stubs)
Stubs.reset()
FC.reset()
-- The flight controller's answers: the canned one of every API module.
do
  local dir, files = ROOT .. "/src/rfsuite/tasks/msp/api", {}
  local windows = string.sub(package.config, 1, 1) == "\\"
  local pipe = assert(io.popen(windows and 'dir /b "' .. string.gsub(dir, "/", "\\") .. '"' or "ls -1 " .. dir .. " 2>/dev/null"))
  for name in pipe:lines() do
    if string.match(name, "%.lua$") then files[#files + 1] = name end
  end
  pipe:close()
  table.sort(files)
  FC.loadReplies(dir, files)
end
for k, v in pairs({
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 1750,
  ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1, ["EscT"] = 48, ["Tmcu"] = 39,
  ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1, ["ARM"] = 0, ["Gov"] = 4,
}) do Stubs.sensors[k] = v end

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then
    print((ok and "ok   " or "FAIL ") .. label .. (detail and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

-- The radio.
local linkUp, old = true, {}
getRSSI = function() return linkUp and 96 or 0, 45, 42 end
getValue = function(name)
  local value = Stubs.sensors[name]
  if value ~= nil and not linkUp then return 0 end
  return value
end
_G.getSourceValue = function(name)
  local value = Stubs.sensors[name]
  if value == nil then return nil end
  local current = linkUp and not old[name]
  return value, current, current
end
local function loseLink()
  linkUp = false
  for name in pairs(Stubs.sensors) do old[name] = true end
end
-- Every row but the armed state's arrives with the link.
local function findLink()
  linkUp = true
  for name in pairs(old) do if name ~= "ARM" then old[name] = nil end end
end
local function armFrame(value) Stubs.sensors["ARM"], old["ARM"] = value, nil end

local sent, push = 0, Stubs.onPush
Stubs.onPush = function(...)
  sent = sent + 1
  return push(...)
end

local requireModule = _G.rfsuite.require
local Msp = requireModule("tasks/msp/runtime.lua")
local Sensors = requireModule("lib/sensors.lua")
local ServiceRuntime = requireModule("widgets/service/runtime.lua")
local DashboardRuntime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()

-- Who forgets the sensors, and for what reason.
local caller, resets, reasons = nil, { service = 0, dashboard = 0 }, {}
local realReset = Sensors.reset
Sensors.reset = function(reason)
  resets[caller] = resets[caller] + 1
  reasons[#reasons + 1] = reason or "identified"
  return realReset(reason)
end

local service = ServiceRuntime.new({ x = 0, y = 0, w = 200, h = 100 }, {})
local dashboard

-- Runs `seconds` in cycles of 0.1 s; `each` is called ahead of every cycle with the time since the start.
-- Returns when the model stopped counting as armed and when the first request went out.
local function run(seconds, each)
  local before, asked, released = sent, nil, nil
  for i = 1, math.floor(seconds * 10 + 0.5) do
    if each then each(i) end
    Stubs.tick()
    if dashboard then
      caller = "dashboard"
      dashboard.background(dashboard)
    end
    caller = "service"
    service.refresh(service)
    if not asked and sent > before then asked = i / 10 end
    if not released and Msp.getState().lastArmed ~= true then released = i / 10 end
  end
  return released, asked
end

-- On the ground, connected, then armed.
local function fly(label)
  findLink()
  armFrame(0)
  run(40)
  check(_G.rfsuite.session.fblConnected == true, label .. ": connected (control)")
  armFrame(1)
  run(10)
  check(Msp.getState().lastArmed == true, label .. ": armed (control)")
end

local function at(seconds, value)
  return function(i) if i == math.floor(seconds * 10 + 0.5) then armFrame(value) end end
end

armFrame(1)
run(5)
check(Msp.getState().lastArmed == true and not Msp.isFblConnected(), "never identified: armed, and not asked who it is (control)")
loseLink()
run(6)
findLink()
do
  local released, asked = run(30)
  check(released == nil, "never identified: the model counts as armed throughout", released)
  check(asked == nil, "never identified: nothing is sent", asked)
end

fly("no armed state")
loseLink()
run(6)
findLink()
local released, asked = run(60)
check(released ~= nil and released >= 5 and released <= 5.3, "no armed state: armed for five seconds more, then not", released)
check(asked ~= nil and asked >= 5, "no armed state: the flight controller is asked again behind them", asked)

for _, seconds in ipairs({ 0.1, 1, 3, 4.5, 4.9 }) do
  local label = "still armed, received after " .. seconds .. " s"
  fly(label)
  loseLink()
  run(6)
  findLink()
  released, asked = run(30, at(seconds, 1))
  check(released == nil, label .. ": the model counts as armed throughout", released)
  check(asked == nil, label .. ": nothing is sent", asked)
end

fly("disarmed meanwhile")
loseLink()
run(6)
findLink()
released, asked = run(30, at(3, 0))
check(asked ~= nil and asked >= 3, "disarmed meanwhile: nothing is sent before the disarm is received", asked)
check(released ~= nil and released >= 3 and released <= 5, "disarmed meanwhile: the disarm is taken within two seconds", released)

-- What was forgotten since the last time this was asked.
local function forgotten()
  local said = table.concat(reasons, " ")
  reasons = {}
  return said
end
fly("the edges")
forgotten()
loseLink()
run(6)
local said = forgotten()
check(said == "link_lost", "the edges: once as the flight controller is gone", said)
findLink()
armFrame(0)
for _ = 1, 100 do
  run(0.1)
  if Msp.isFblConnected() then break end
end
run(0.1)
said = forgotten()
check(Msp.isFblConnected() and said == "identified", "the edges: once as it is identified", said)
-- On the ground, where the queue has something to send, it looks at the link itself: a loss it sees is over by the next tick.
do
  local queue, link, due = Msp.getState().queue, nil, true
  local process = queue.processQueue
  queue.processQueue = function(...)
    if not due or queue:isProcessed() or not Msp.isFblConnected() then return process(...) end
    due, link = false, Msp.getState().link
    linkUp = false
    process(...)
    linkUp = true
  end
  run(20)
  queue.processQueue = process
  check(link ~= nil and Msp.getState().link ~= link and Msp.isFblConnected(), "the edges: a loss within one call was seen (control)")
  said = forgotten()
  check(said == "link_lost identified", "the edges: it counts as well", said)
end

fly("beside a dashboard")
dashboard = DashboardRuntime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
run(10)
resets.service, resets.dashboard = 0, 0
loseLink()
run(6)
findLink()
released, asked = run(10, at(1, 1))
check(released == nil and asked == nil, "beside a dashboard: still armed, and nothing is sent",
  tostring(released) .. ", " .. tostring(asked))
check(resets.dashboard > 0, "beside a dashboard: the dashboard forgets the sensors (control)", resets.dashboard)
check(resets.service == 0, "beside a dashboard: the service widget does not", resets.service)
dashboard = nil
released, asked = run(30)
check(released == nil and asked == nil, "taking over in flight: still armed, and nothing is sent",
  tostring(released) .. ", " .. tostring(asked))
check(resets.service == 0, "taking over in flight: what the dashboard has found is kept", resets.service)

print(string.format("service widget after a lost link: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
