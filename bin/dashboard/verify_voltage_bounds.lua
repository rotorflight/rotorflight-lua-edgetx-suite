-- Checks automatic voltage bounds through the real exported dashboard runtime, offline:
--
--   lua5.3 bin/dashboard/verify_voltage_bounds.lua
--   lua5.3 bin/dashboard/verify_voltage_bounds.lua --verbose
--   lua5.3 bin/dashboard/verify_voltage_bounds.lua --runtime <pre-fix-runtime.lua>
--
-- The last form runs the same expectations against another runtime, so a pre-fix source
-- can prove the regression check goes red without changing the working tree.
-- The accounting stubs supply EdgeTX, telemetry, the flight controller and a temporary SD
-- card. Runtime.new(...):reload(false) and its cell-count/bounds calculation are real;
-- these are controlled missing-count states, not a hardware or timing measurement.
-- The last part moves the cell limits under bounds that stand.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local runtimePath = ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"
local verbose = false
local i = 1
while i <= #arg do
  if arg[i] == "--verbose" then
    verbose = true
  elseif arg[i] == "--runtime" and arg[i + 1] then
    i = i + 1
    runtimePath = arg[i]
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_voltage_bounds.lua [--verbose] [--runtime <file>]\n")
    os.exit(2)
  end
  i = i + 1
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

-- name, battery config, pack volts, held count, expected count/min/max, optional alias/custom bounds.
-- Expectations are literal values; no copy of the production count calculation lives here.
local cases = {
  { "centivolts", { vbatmincellvoltage = 330, vbatmaxcellvoltage = 430 }, 25.8, 0, 6, 19.8, 25.8 },
  { "volts", { vbatmincellvoltage = 3.3, vbatmaxcellvoltage = 4.3 }, 25.8, 0, 6, 19.8, 25.8 },
  { "decivolts", { vbatmincellvoltage = 33, vbatmaxcellvoltage = 43 }, 25.8, 0, 6, 19.8, 25.8 },
  { "millivolts", { vbatmincellvoltage = 3300, vbatmaxcellvoltage = 4300 }, 25.8, 0, 6, 19.8, 25.8 },
  { "numeric string", { vbatmincellvoltage = "330", vbatmaxcellvoltage = "430" }, "25.8", 0, 6, 19.8, 25.8 },
  { "held count priority", { batteryCellCount = 12, vbatmaxcellvoltage = 430 }, 51.6, 6, 6, 19.8, 25.8 },
  { "configured count priority", { batteryCellCount = 12, vbatmaxcellvoltage = 430 }, 25.8, 0, 12, 39.6, 51.6 },
  { "missing config", nil, 25.2, 0, 6, 19.8, 25.2 },
  { "missing cell limit", {}, 25.2, 0, 6, 19.8, 25.2 },
  { "zero cell limit", { vbatmaxcellvoltage = 0 }, 25.2, 0, 6, 19.8, 25.2 },
  { "negative cell limit", { vbatmaxcellvoltage = -430 }, 25.2, 0, 6, 19.8, 25.2 },
  { "invalid cell limit", { vbatmaxcellvoltage = "unknown" }, 25.2, 0, 6, 19.8, 25.2 },
  { "zero voltage", { vbatmaxcellvoltage = 430 }, 0, 0, nil, 18, 25.2 },
  { "missing voltage", { vbatmaxcellvoltage = 430 }, nil, 0, nil, 18, 25.2 },
  { "less than half a cell", { vbatmaxcellvoltage = 430 }, 2, 0, nil, 18, 25.2 },
  { "legacy session alias", { vbatmaxcellvoltage = 430 }, 25.8, 0, 6, 19.8, 25.8, "battery_config" },
  { "custom voltage bounds", { vbatmaxcellvoltage = 430 }, 25.8, 0, nil, 10, 30, nil, true },
}

local function near(actual, expected)
  return type(actual) == "number" and math.abs(actual - expected) < 0.000001
end

local failures = 0
for _, case in ipairs(cases) do
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  local Runtime = assert(loadfile(runtimePath))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  _G.rfsuite.session[case[8] or "batteryConfig"] = case[2]
  widget.state.voltage = case[3]
  widget.state.batteryCellCount = case[4]
  if case[9] then
    widget.dashboardLib.getThemeConfig = function() return { v_min = 10, v_max = 30 } end
  end
  widget:reload(false)
  local config = widget.state.themeConfig
  local correct = config._boundsCells == case[5] and near(config.v_min, case[6]) and near(config.v_max, case[7])
  if not correct then failures = failures + 1 end
  if verbose or not correct then
    print(string.format("%s: %s: cells=%s bounds=%s..%s (expected %s, %.3f..%.3f)",
      correct and "PASS" or "FAIL", case[1], tostring(config._boundsCells), tostring(config.v_min), tostring(config.v_max),
      tostring(case[5]), case[6], case[7]))
  end
end
-- The function the widget calls on every pass, reached through the load that calls it as well.
local function inner(fn, name)
  for n = 1, 60 do
    local upvalue, value = debug.getupvalue(fn, n)
    if upvalue == nil then return nil end
    if upvalue == name then return value end
  end
end

-- The limits move under bounds that stand: read after them, changed by the pilot, gone for a moment, and back.
local steps = {
  { "no settings yet", nil, 19.8, 25.2 },
  { "the settings are read", { vbatmincellvoltage = 350, vbatmaxcellvoltage = 430 }, 21.0, 25.8 },
  { "the lower limit alone is changed", { vbatmincellvoltage = 340, vbatmaxcellvoltage = 430 }, 20.4, 25.8 },
  { "the upper limit alone is changed", { vbatmincellvoltage = 340, vbatmaxcellvoltage = 435 }, 20.4, 26.1 },
  { "the settings are gone for a moment", nil, 20.4, 26.1 },
  { "and come back as they were", { vbatmincellvoltage = 340, vbatmaxcellvoltage = 435 }, 20.4, 26.1 },
  { "limits that give the unset pair", { vbatmincellvoltage = 300, vbatmaxcellvoltage = 420 }, 18.0, 25.2 },
  { "which stays while the settings are gone", nil, 18.0, 25.2 },
  { "and other ones after it", { vbatmincellvoltage = 330, vbatmaxcellvoltage = 420 }, 19.8, 25.2 },
}
do
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  local widget = assert(loadfile(runtimePath))().new({ x = 0, y = 0, w = 800, h = 480 }, {})
  widget.state.voltage, widget.state.batteryCellCount = 24, 6
  widget:reload(false)
  local load = inner(widget.reload, "reloadActiveTheme") or widget.reload
  local update = assert(inner(load, "updateVoltageThemeConfig"), "the runtime has no updateVoltageThemeConfig")
  for _, step in ipairs(steps) do
    _G.rfsuite.session.batteryConfig = step[2]
    update(widget)
    local config = widget.state.themeConfig
    local correct = near(config.v_min, step[3]) and near(config.v_max, step[4])
    -- A pass in which nothing has moved keeps the very table.
    update(widget)
    correct = correct and widget.state.themeConfig == config
    if not correct then failures = failures + 1 end
    if verbose or not correct then
      print(string.format("%s: %s: bounds=%s..%s (expected %.1f..%.1f)", correct and "PASS" or "FAIL", step[1],
        tostring(config.v_min), tostring(config.v_max), step[3], step[4]))
    end
  end
end
-- A call that ends at the instruction limit anywhere while the bounds move: the pass behind it holds the new ones and has the
-- scene built anew, so that no gauge keeps the scale of the old ones.
do
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  local widget = assert(loadfile(runtimePath))().new({ x = 0, y = 0, w = 800, h = 480 }, {})
  widget.state.voltage, widget.state.batteryCellCount = 24, 6
  widget:reload(false)
  local update = assert(inner(inner(widget.reload, "reloadActiveTheme") or widget.reload, "updateVoltageThemeConfig"))
  local at, stopped, kept = 0, true, 0
  while stopped do
    at = at + 1
    _G.rfsuite.session.batteryConfig = nil
    widget.state.themeConfig = { v_min = 19.8, v_max = 25.2, _boundsCells = 6 }
    _G.rfsuite.session.batteryConfig = { vbatmincellvoltage = 350, vbatmaxcellvoltage = 430 }
    widget.built = true
    stopped = not pcall(function()
      debug.sethook(function() debug.sethook(); error("CPU limit") end, "", at)
      update(widget)
      debug.sethook()
    end)
    debug.sethook()
    update(widget)
    if widget.built ~= false or not near(widget.state.themeConfig.v_min, 21) then kept = kept + 1 end
  end
  if kept > 0 or at < 100 then
    failures = failures + 1
    print(string.format("FAIL: a stop while the bounds move leaves the old scale: %d of %d places", kept, at - 1))
  end
end
-- The pair of the defaults, made from 3.0 / 4.2 V: with the count and the pack gone it is not waited for a second time.
do
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  local widget = assert(loadfile(runtimePath))().new({ x = 0, y = 0, w = 800, h = 480 }, {})
  _G.rfsuite.session.batteryConfig = { vbatmincellvoltage = 300, vbatmaxcellvoltage = 420 }
  widget.state.voltage, widget.state.batteryCellCount = 24, 6
  widget:reload(false)
  local update = assert(inner(inner(widget.reload, "reloadActiveTheme") or widget.reload, "updateVoltageThemeConfig"))
  _G.rfsuite.session.batteryConfig, widget.state.voltage, widget.state.batteryCellCount = nil, 0, 0
  update(widget)
  if widget._voltageBoundsPending or not near(widget.state.themeConfig.v_min, 18) then
    failures = failures + 1
    print("FAIL: a range that was made is waited for again: " .. tostring(widget._voltageBoundsPending))
  end
end
Stubs.releaseCard()
print(string.format("%d cases, %d failures", #cases + #steps + 2, failures))
os.exit(failures == 0 and 0 or 1)
