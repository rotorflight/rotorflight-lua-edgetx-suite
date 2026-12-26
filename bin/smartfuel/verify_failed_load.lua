-- Run from the repository root: lua5.3 bin/smartfuel/verify_failed_load.lua
--
-- Drives the real SmartFuel (tasks/events/telemetry_bg/smart.lua) with one or more of the five
-- modules it loads failing: a load can fail without the file being broken, since the loader also
-- catches the radio's instruction limit stopping the pass while the module's chunk runs.
-- lib/api_version.lua and lib/smartfuel_reserve.lua are the real ones; the sensors, the MSP state,
-- the logger and the clock are stand-ins.
--
-- Checked:
--   * nothing failing: each module is loaded once, one per call, and the fuel is handed over;
--   * each of the five failing once: it is asked for again after about a second and the fuel is right
--     afterwards -- with lib/api_version.lua late, the flight controller's own SmartFuel replaces the
--     estimate made without it;
--   * a module that never loads: at most one ask a second, and what does not need it goes on, also on
--     a host whose passes come a second or more apart;
--   * one that never loads does not keep another that failed once from being asked for again;
--   * lib/api_version.lua loading late on a model that uses the suite's own estimate: the estimate made
--     so far goes on, it does not start again from the voltage under load -- also when the instruction
--     limit stops the call that loads it or one of the two after it, at any point;
--   * a call that asks for a module does nothing else;
--   * the instruction limit stopping one of the first calls at any point, with every module there and with
--     one that never loads, and stopping the call in which a late one loads: the fuel is right afterwards.
-- Exit status: 0 green, 1 a FAIL line was printed.
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

local SENSORS, MSP, LOG = "lib/sensors.lua", "tasks/msp/runtime.lua", "lib/log.lua"
local API, RESERVE = "lib/api_version.lua", "lib/smartfuel_reserve.lua"
local ALL = { SENSORS, MSP, LOG, API, RESERVE }
local BOARD_FUEL = 57
-- Compiled once and run afresh for every case.
local smartChunk = assert(loadfile("src/rfsuite/tasks/events/telemetry_bg/smart.lua"))
local apiChunk, reserveChunk = assert(loadfile("src/rfsuite/" .. API)), assert(loadfile("src/rfsuite/" .. RESERVE))

-- `fails` maps a module to how many of its first loads fail; `step` is the time between two calls.
local function newWorld(fails, step, mode)
  local w = { voltage = 25.8, now = 100, step = step or 0.1, loads = {}, readsInLoadCall = 0, lines = {} }
  local session = {
    isConnected = true, apiVersion = { 12, 0, 9 },
    battery_config = { batteryCapacity = 5000, batteryCellCount = 6,
      vbatmincellvoltage = 330, vbatmaxcellvoltage = 430, vbatfullcellvoltage = 410 },
    smartfuel_config = { smartfuel_mode = mode or 1 },
    modelPreferences = { battery = { smartfuel_source = 1, smartfuel_publish = false, stabilize_delay = 0 } },
  }
  local reads = 0
  local modules = {
    [SENSORS] = { getValue = function(name)
      reads = reads + 1
      if name == "fuel" then return BOARD_FUEL end
      if name == "voltage" then return w.voltage end
      return nil
    end },
    [MSP] = { getState = function() return { lastArmed = false } end },
    [LOG] = { emit = function(tag, msg, level) w.lines[#w.lines + 1] = { tag = tag, msg = msg, level = level } end },
    [API] = apiChunk(),
    [RESERVE] = reserveChunk(),
  }
  _G.getTime = function() return math.floor(w.now * 100 + 0.5) end
  _G.setTelemetryValue = function() end
  local loadsInCall = 0
  _G.rfsuite = { session = session, require = function(path)
    assert(modules[path], "unexpected module: " .. tostring(path))
    w.loads[path] = (w.loads[path] or 0) + 1
    loadsInCall = loadsInCall + 1
    if w.loads[path] <= (fails[path] or 0) then return nil end
    return modules[path]
  end }
  local smart = smartChunk()
  w.mostLoadsInCall = 0
  function w:run(seconds)
    for _ = 1, math.floor(seconds / self.step + 0.5) do
      self.now = self.now + self.step
      reads, loadsInCall = 0, 0
      smart.wakeup()
      if loadsInCall > self.mostLoadsInCall then self.mostLoadsInCall = loadsInCall end
      if loadsInCall > 0 then self.readsInLoadCall = self.readsInLoadCall + reads end
    end
    return self
  end
  -- One call that is stopped after `count` instructions, as the radio does.
  function w:cut(count)
    self.now = self.now + self.step
    local stopped = false
    pcall(function()
      debug.sethook(function()
        debug.sethook()
        stopped = true
        error("CPU limit", 0)
      end, "", count)
      smart.wakeup()
      debug.sethook()
    end)
    debug.sethook()
    return stopped
  end
  function w:handed() return session.smartfuel or {} end
  function w:oneThingACall(label)
    check(self.mostLoadsInCall == 1, label .. ": one module a call", self.mostLoadsInCall)
    check(self.readsInLoadCall == 0, label .. ": a call that asks for a module reads nothing", self.readsInLoadCall)
  end
  return w
end

-- Counts the calls spent waiting for a module to be asked for again, and gives up where that never happens.
local function waited(calls)
  if calls >= 1000 then
    print("FAIL a module that did not load is not asked for again in 1000 calls, the rest is not run")
    os.exit(1)
  end
  return calls + 1
end

-- What the flight controller's own SmartFuel comes out as with this reserve, from a clean run.
local expected
do
  local w = newWorld({}):run(5)
  expected = w:handed().fuel
  check(type(expected) == "number" and w:handed().board == true, "clean: the board's fuel is handed over", expected)
  for _, path in ipairs(ALL) do check(w.loads[path] == 1, "clean: " .. path .. " loaded once", w.loads[path]) end
  w:oneThingACall("clean")
end

for _, path in ipairs(ALL) do
  local label = path .. " fails once"
  local w = newWorld({ [path] = 1 }):run(5)
  check(w.loads[path] == 2, label .. ": asked for again, once", w.loads[path])
  check(w:handed().fuel == expected and w:handed().board == true, label .. ": the board's fuel is handed over",
    tostring(w:handed().fuel) .. ", board " .. tostring(w:handed().board))
  w:oneThingACall(label)
end

-- The estimate made without the API version really differs, or the api_version case above says nothing.
do
  local w = newWorld({ [API] = math.huge }):run(20)
  check(w:handed().board ~= true, "control: without the API version the board's own SmartFuel is not used",
    tostring(w:handed().fuel))
end

do
  local w = newWorld({ [API] = 20 }, 0.1, 0):run(15)
  local before = w:handed().fuel
  check(type(before) == "number" and w.loads[API] < 20, "own estimate, control: made without the API version", before)
  w.voltage = 21.0
  w:run(20)
  check(w.loads[API] == 21, "own estimate: the API version came late", w.loads[API])
  local always = newWorld({}, 0.1, 0):run(15)
  always.voltage = 21.0
  always:run(20)
  check(w:handed().fuel == always:handed().fuel, "own estimate: goes on as if it had been there",
    tostring(w:handed().fuel) .. " against " .. tostring(always:handed().fuel))
end

-- The same with the call that loads it, or one of the two after it, stopped at any point.
do
  -- Under load since before the module came; `calls` counts the calls up to the one that loads it.
  local function underLoad(fails)
    local w = newWorld({ [API] = fails }, 0.1, 0):run(6)
    w.voltage = 21.0
    return w
  end
  local calls, trial = 0, underLoad(9)
  check(type(trial:handed().fuel) == "number" and trial.loads[API] < 9, "own estimate, stopped: control, made without the API version")
  while trial.loads[API] < 10 do trial:run(0.1); calls = waited(calls) end
  local always = underLoad(0):run(12):handed().fuel
  local cuts, wrong = 0, 0
  for after = 0, 2 do
    for count = 1, 2000 do
      local w = underLoad(9)
      for _ = 1, calls - 1 + after do w:run(0.1) end
      if not w:cut(count) then break end
      cuts = cuts + 1
      w:run(8)
      if w:handed().fuel ~= always then wrong = wrong + 1 end
    end
  end
  check(cuts > 100, "own estimate, stopped by the instruction limit: control, calls were stopped", cuts)
  check(wrong == 0, "own estimate, stopped by the instruction limit: goes on", wrong .. " of " .. cuts)
end

for _, step in ipairs({ 0.1, 1.0, 1.5 }) do
  for _, path in ipairs(ALL) do
    local label = string.format("%s never loads, a call every %.1f s", path, step)
    local w = newWorld({ [path] = math.huge }, step):run(30)
    check(w.loads[path] >= 5 and w.loads[path] <= 32, label .. ": asked for again, at most once a second", w.loads[path])
    if path ~= SENSORS and path ~= RESERVE then
      check(type(w:handed().fuel) == "number", label .. ": the fuel is still computed", w:handed().fuel)
    end
    w:oneThingACall(label)
  end
end

for _, step in ipairs({ 0.1, 1.5 }) do
  local label = string.format("one never loads, another failed twice, a call every %.1f s", step)
  local w = newWorld({ [SENSORS] = 2, [MSP] = math.huge, [RESERVE] = 2 }, step):run(30)
  check(w.loads[SENSORS] == 3 and w.loads[RESERVE] == 3, label .. ": both are asked for until they load",
    tostring(w.loads[SENSORS]) .. "/" .. tostring(w.loads[RESERVE]))
  check(w:handed().fuel == expected, label .. ": the fuel is handed over", w:handed().fuel)
end

-- The call in which a module loads at last is stopped at any point, while another one never loads.
for _, late in ipairs({ API, RESERVE, SENSORS }) do
  local cuts, wrong = 0, 0
  for count = 1, 400 do
    local w = newWorld({ [late] = 2, [LOG] = math.huge })
    local before = 0
    while (w.loads[late] or 0) < 2 do w:run(w.step); before = waited(before) end
    -- Up to the call before the one that asks for it again: a trial world tells how many that are.
    local trial = newWorld({ [late] = 2, [LOG] = math.huge })
    local calls = 0
    while (trial.loads[late] or 0) < 3 do trial:run(trial.step); calls = waited(calls) end
    w = newWorld({ [late] = 2, [LOG] = math.huge })
    for _ = 1, calls - 1 do w:run(w.step) end
    if not w:cut(count) then break end
    cuts = cuts + 1
    w:run(8)
    if w:handed().fuel ~= expected or w:handed().board ~= true then wrong = wrong + 1 end
  end
  check(cuts > 20, late .. " late, stopped by the instruction limit: control, calls were stopped", cuts)
  check(wrong == 0, late .. " late, stopped by the instruction limit: the fuel is right afterwards", wrong .. " of " .. cuts)
end

do
  local cuts, wrong = 0, 0
  for callsBefore = 0, 5 do
    local count = 1
    while count < 400 do
      local w = newWorld({ [RESERVE] = callsBefore % 2 })
      for _ = 1, callsBefore do w:run(w.step) end
      if not w:cut(count) then break end
      cuts = cuts + 1
      w:run(5)
      if w:handed().fuel ~= expected or w:handed().board ~= true then wrong = wrong + 1 end
      count = count + 1
    end
  end
  check(cuts > 100, "stopped by the instruction limit: control, calls were stopped", cuts)
  check(wrong == 0, "stopped by the instruction limit: the fuel is right afterwards", wrong .. " of " .. cuts)
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
