-- Run the real SmartFuel module in local VOLTAGE mode across a step in the pack voltage, and check
-- how fast its voltage track may follow:
--   per cell  the flight controller's voltage drop rate limits each cell, as the firmware does, so
--             the same cell voltages fall in the same time whatever the cell count;
--   rate 0    no limit, as the firmware's slewDownLimit;
--   legacy    the older voltage_fall_limit preference (no voltage drop rate anywhere) stays a pack
--             rate in V/s, 0 included;
--   no count  no cell count and no valid maximum cell voltage gives no estimate; an inferred count
--             is used like a configured one.
local checks, failures = 0, 0
local legFailures = {}
local currentLeg = "setup"
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    legFailures[currentLeg] = (legFailures[currentLeg] or 0) + 1
    print("FAIL " .. currentLeg .. ": " .. label)
  end
end

local ROOT = "src/rfsuite/"
local SMART = ROOT .. "tasks/events/telemetry_bg/smart.lua"

-- Supply the radio clock, telemetry and armed state; load the real calculation helpers.
bit32 = { band = function(a, b) return a & b end }
UNIT_PERCENT, UNIT_MAH = 13, 4
function setTelemetryValue() end
function loadScript(path)
  return loadfile(ROOT .. string.gsub(path, "^/SCRIPTS/RFSUITE/core/", ""))
end
local clock = 0
function getTime() return clock end
local tele = {}
local SensorsStub = { getValue = function(name) return tele[name] end }
local mods = {}
rfsuite = {
  session = {},
  require = function(path)
    if path == "lib/sensors.lua" then return SensorsStub end
    if path == "tasks/msp/runtime.lua" then
      return { getState = function() return { lastArmed = true } end }
    end
    if path == "lib/log.lua" then return {} end
    if mods[path] == nil then mods[path] = assert(loadfile(ROOT .. path))() end
    return mods[path]
  end,
}

local STEP_AT = 30          -- seconds at the high cell voltage before the step
local HIGH, LOW = 4.00, 3.90 -- per cell
local TICKS = 120

-- One run, one wakeup per second. opts: cells (configured count), voltageCells (cells in the fed
-- voltage), rate (FC voltage drop rate, mV/s; nil = none), fallLimit (legacy preference, raw),
-- startLow (fed LOW from the start), high and low (the cell voltages, default HIGH and LOW),
-- charge (charge drop rate, raw, default 250 = 2.50 %/s), sag (sag gain, default 0), maxCell
-- (centivolts), bare (the model's preferences hold the local source and nothing else).
local function run(opts)
  local Smart = assert(loadfile(SMART))()
  local fcField = opts.rate ~= nil
  rfsuite.session = {
    isConnected = true,
    apiVersion = fcField and "12.09" or "12.08",
    smartfuel_config = fcField and {
      smartfuel_mode = 0, voltage_drop_rate = opts.rate, charge_drop_rate = opts.charge or 250, sag_gain = opts.sag or 0,
    } or nil,
    battery_config = {
      batteryCellCount = opts.cells,
      vbatmaxcellvoltage = opts.maxCell or 430,
      vbatmincellvoltage = 330,
      vbatfullcellvoltage = 410,
      batteryCapacity = 5000,
    },
    modelPreferences = { battery = opts.bare and { smartfuel_source = 1 } or {
      smartfuel_source = 1, stable_window = 100, sag_gain = opts.sag or 0, charge_drop_rate = 250,
      voltage_fall_limit = opts.fallLimit,
    } },
  }
  local n = opts.voltageCells or opts.cells
  clock = 0
  local fuel = {}
  for t = 1, TICKS do
    clock = clock + 100
    local cell = (opts.startLow or t > STEP_AT) and (opts.low or LOW) or (opts.high or HIGH)
    tele = { voltage = cell * n }
    Smart.wakeup()
    local sf = rfsuite.session.smartfuel
    fuel[t] = sf and sf.fuel
  end
  return fuel
end

local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= 0.05 end
-- Equal ticks: both settling (no estimate yet) or both within 0.05.
local function same(a, b) return (a == nil and b == nil) or near(a, b) end
local function fmt(v) return type(v) == "number" and string.format("%.4f", v) or tostring(v) end
local function fingerprint(fuel)
  local sum, missing = 0, 0
  for t = 1, TICKS do
    if type(fuel[t]) == "number" then sum = sum + fuel[t] else missing = missing + 1 end
  end
  return string.format("sum=%.6f missing=%d end=%s", sum, missing, fmt(fuel[TICKS]))
end

-- The value the estimate settles to at the low voltage, from runs that start there.
local settled = {}
for _, n in ipairs({ 2, 4, 8 }) do
  settled[n] = run({ cells = n, rate = 5, startLow = true })[TICKS]
end
local high = run({ cells = 4, rate = 5 })[STEP_AT]

currentLeg = "anchors"
check(type(settled[4]) == "number" and type(high) == "number" and high > settled[4] + 1,
  "the high voltage reads at least one point above the low one (high=" .. fmt(high) .. ", low=" .. fmt(settled[4]) .. ")")
check(near(settled[2], settled[4]) and near(settled[8], settled[4]),
  "the low voltage settles to the same value at 2, 4 and 8 cells")

-- Per cell: 5 mV/s per cell over a 0.10 V step per cell takes 20 s at any cell count.
currentLeg = "per cell"
local perCell = {}
for _, n in ipairs({ 2, 4, 8 }) do
  local fuel = run({ cells = n, rate = 5 })
  perCell[n] = fuel
  check(type(fuel[STEP_AT + 10]) == "number" and fuel[STEP_AT + 10] > settled[n] + 0.5,
    string.format("%dS: still limited half-way through the fall (t=%ds fuel=%s, settled=%s)",
      n, STEP_AT + 10, fmt(fuel[STEP_AT + 10]), fmt(settled[n])))
  check(near(fuel[STEP_AT + 30], settled[n]),
    string.format("%dS: settled 30 s after the step (fuel=%s, settled=%s)", n, fmt(fuel[STEP_AT + 30]), fmt(settled[n])))
end
for t = 1, TICKS do
  check(same(perCell[2][t], perCell[4][t]) and same(perCell[8][t], perCell[4][t]),
    string.format("t=%ds: the same cell voltages give the same estimate at 2, 4 and 8 cells (%s, %s, %s)",
      t, fmt(perCell[2][t]), fmt(perCell[4][t]), fmt(perCell[8][t])))
end

-- The sag gain still slows the limit: at 100 it halves it, so the same fall takes 40 s.
currentLeg = "sag gain"
do
  local fuel = run({ cells = 4, rate = 5, sag = 100 })
  check(type(fuel[STEP_AT + 30]) == "number" and fuel[STEP_AT + 30] > settled[4] + 0.5,
    string.format("per cell, sag gain 100: still limited 30 s after the step (fuel=%s)", fmt(fuel[STEP_AT + 30])))
  check(near(fuel[STEP_AT + 50], settled[4]),
    string.format("per cell, sag gain 100: settled 50 s after the step (fuel=%s)", fmt(fuel[STEP_AT + 50])))
  -- The older pack limit the same way: 0.02 V/s halved on 4 cells (0.4 V) takes 40 s.
  local legacy = run({ cells = 4, fallLimit = 2, sag = 100 })
  check(type(legacy[STEP_AT + 30]) == "number" and legacy[STEP_AT + 30] > settled[4] + 0.5,
    string.format("legacy 0.02 V/s, sag gain 100: still limited 30 s after the step (fuel=%s)", fmt(legacy[STEP_AT + 30])))
  check(near(legacy[STEP_AT + 50], settled[4]),
    string.format("legacy 0.02 V/s, sag gain 100: settled 50 s after the step (fuel=%s)", fmt(legacy[STEP_AT + 50])))
end

-- Rate 0: no limit, so the estimate follows the voltage, held back only by the charge drop rate.
currentLeg = "rate 0"
do
  local fuel = run({ cells = 4, rate = 0 })
  -- With no voltage limit the first wake after the step reaches the low voltage. Seen on one cell,
  -- stepping 0.30 V, with the charge drop rate out of the way: even the highest rate the page offers,
  -- 250 mV/s, covers only 0.25 V of that step in that one second.
  local quickSettled = run({ cells = 1, high = 4.10, low = 3.80, charge = 100000, rate = 0, startLow = true })[TICKS]
  local unlimited = run({ cells = 1, high = 4.10, low = 3.80, charge = 100000, rate = 0 })
  local highest = run({ cells = 1, high = 4.10, low = 3.80, charge = 100000, rate = 250 })
  check(near(unlimited[STEP_AT + 1], quickSettled),
    string.format("one cell, 4.10 to 3.80 V: settled on the first wake after it (fuel=%s, settled=%s)",
      fmt(unlimited[STEP_AT + 1]), fmt(quickSettled)))
  check(type(highest[STEP_AT + 1]) == "number" and highest[STEP_AT + 1] > quickSettled + 0.5,
    string.format("control: at 250 mV/s it is not settled on that wake (fuel=%s)", fmt(highest[STEP_AT + 1])))
  check(near(fuel[STEP_AT + 10], settled[4]),
    string.format("settled 10 s after the step (fuel=%s, settled=%s)", fmt(fuel[STEP_AT + 10]), fmt(settled[4])))
  check(near(fuel[TICKS], settled[4]),
    string.format("still settled at the end (fuel=%s, settled=%s)", fmt(fuel[TICKS]), fmt(settled[4])))
end

-- Legacy: no voltage drop rate anywhere, voltage_fall_limit is a pack rate in V/s.
currentLeg = "legacy"
do
  -- 0.02 V/s on the pack: 2 cells (0.2 V) settle after 10 s, 4 cells (0.4 V) after 20 s.
  local two = run({ cells = 2, fallLimit = 2 })
  local four = run({ cells = 4, fallLimit = 2 })
  check(near(two[STEP_AT + 15], settled[2]),
    string.format("0.02 V/s, 2S: settled 15 s after the step (fuel=%s)", fmt(two[STEP_AT + 15])))
  check(type(four[STEP_AT + 15]) == "number" and four[STEP_AT + 15] > settled[4] + 0.5,
    string.format("0.02 V/s, 4S: still limited 15 s after the step (fuel=%s)", fmt(four[STEP_AT + 15])))
  check(near(four[STEP_AT + 30], settled[4]),
    string.format("0.02 V/s, 4S: settled 30 s after the step (fuel=%s)", fmt(four[STEP_AT + 30])))
  -- The default, 0.05 V/s on the pack: 8 cells (0.8 V) take 16 s.
  local default8 = run({ cells = 8 })
  check(type(default8[STEP_AT + 8]) == "number" and default8[STEP_AT + 8] > settled[8] + 0.5,
    string.format("default, 8S: still limited 8 s after the step (fuel=%s)", fmt(default8[STEP_AT + 8])))
  check(near(default8[STEP_AT + 30], settled[8]),
    string.format("default, 8S: settled 30 s after the step (fuel=%s)", fmt(default8[STEP_AT + 30])))
  -- 0 holds the voltage track where it was, as it always has for this preference.
  local zero = run({ cells = 4, fallLimit = 0 })
  check(near(zero[TICKS], high),
    string.format("0: the estimate stays at the high voltage's value (fuel=%s, high=%s)", fmt(zero[TICKS]), fmt(high)))
  print("legacy trace 0.02 V/s 2S: " .. fingerprint(two))
  print("legacy trace 0.02 V/s 4S: " .. fingerprint(four))
  print("legacy trace default 8S: " .. fingerprint(default8))
  print("legacy trace 0 4S: " .. fingerprint(zero))
  -- A model whose preferences hold nothing but the local source: every other value at its default.
  print("legacy trace bare 8S: " .. fingerprint(run({ cells = 8, bare = true })))
  print("legacy trace bare 2S: " .. fingerprint(run({ cells = 2, bare = true })))
end

-- No cell count: with no valid maximum there is no estimate; with one, the inferred count is used.
currentLeg = "no count"
do
  local none = run({ cells = 0, voltageCells = 4, rate = 5, maxCell = 0 })
  local seen = 0
  for t = 1, TICKS do if none[t] ~= nil then seen = seen + 1 end end
  check(seen == 0, "no count and no valid maximum: no estimate (" .. seen .. " ticks had one)")
  local noneLegacy = run({ cells = 0, voltageCells = 4, maxCell = 0 })
  seen = 0
  for t = 1, TICKS do if noneLegacy[t] ~= nil then seen = seen + 1 end end
  check(seen == 0, "no count and no valid maximum, legacy: no estimate (" .. seen .. " ticks had one)")
  -- 16.0 V and 15.6 V both infer 4 cells from a 4.30 V maximum.
  local inferred = run({ cells = 0, voltageCells = 4, rate = 5 })
  check(near(inferred[STEP_AT + 30], settled[4]),
    string.format("inferred 4S: settled 30 s after the step (fuel=%s)", fmt(inferred[STEP_AT + 30])))
  for t = 1, TICKS do
    check(same(inferred[t], perCell[4][t]),
      string.format("t=%ds: an inferred 4S count gives the configured 4S estimate (%s, %s)",
        t, fmt(inferred[t]), fmt(perCell[4][t])))
  end
end

for _, leg in ipairs({ "anchors", "per cell", "sag gain", "rate 0", "legacy", "no count" }) do
  print(string.format("leg %s: %d failures", leg, legFailures[leg] or 0))
end
print(string.format("SmartFuel voltage drop rate per cell: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
