-- Run from the repository root: lua5.3 bin/telemetry/verify_status_first.lua
-- The packed status words come first. The real lib/sensors.lua and tasks/msp/runtime.lua:
--   words first    where System Status / System Config arrive, governor, rescue, the profiles and the
--                  arming state are read from them, whatever the radio's own sensors say;
--   fallback       without the words every one of them is read from its own sensor, and the words are
--                  not asked for on every read; a word that turns up later is taken;
--   stopped        a word that stops while the link stays up does not stand before a sensor that arrives;
--   link lost      a word the radio no longer receives is not taken up again after the reset;
--   armed          armed from either source is armed, in both directions: an older disarmed word must
--                  not hide armed flags, nor older disarmed flags an armed word; disarmed only when
--                  no current source says armed. An old reading hides no current one.
local checks, failures = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

bit32 = bit32 or {
  band = function(a, b) return a & b end, rshift = function(a, n) return a >> n end,
  btest = function(a, b) return (a & b) ~= 0 end, bor = function(a, b) return a | b end,
  lshift = function(a, n) return a << n end
}
local clock, values, live, asked = 1000, {}, {}, {}
function getTime() return clock end
function getVersion() return "2.12", "radio" end
function getRSSI() return 90 end
function getFieldInfo(name) asked[name] = (asked[name] or 0) + 1; if values[name] ~= nil then return { id = 1 } end end
function getValue(name) asked[name] = (asked[name] or 0) + 1; return values[name] end
function getSourceValue(name) return values[name], live[name] end
_G.rfsuite = { paths = dofile("src/rfsuite/lib/paths.lua") }

local Sensors
local function start(rows)
  values, live, asked, clock = {}, {}, {}, clock + 4000
  for name, value in pairs(rows) do values[name], live[name] = value, true end
  Sensors = assert(loadfile("src/rfsuite/lib/sensors.lua"))()
end
-- First searches are spaced over the passes, so a value may take a few reads to be found.
local function settled(source)
  local value
  for _ = 1, 30 do clock = clock + 5; value = Sensors.getValue(source) end
  return value
end

-- governor 4, rescue 2, armed; PID 3, rates 2, battery 4
local STAT = 1 | (2 << 21) | (4 << 25)
local SCFG = 3 | (2 << 3) | (4 << 6)
local SINGLES = { ARM = 2, Gov = 1, Resc = 0, ["PID#"] = 1, ["RTE#"] = 1, ["BAT#"] = 1 }
local function with(extra)
  local rows = {}
  for k, v in pairs(SINGLES) do rows[k] = v end
  for k, v in pairs(extra) do rows[k] = v end
  return rows
end
local FROM_WORDS = { governor = 4, rescue = 2, pid_profile = 3, rate_profile = 2, battery_profile = 4, armflags = 3 }
local FROM_SINGLES = { governor = 1, rescue = 0, pid_profile = 1, rate_profile = 1, battery_profile = 1, armflags = 2 }

start(with({ STAT = STAT, SCFG = SCFG }))
for source, value in pairs(FROM_WORDS) do eq(settled(source), value, "words first: " .. source) end
for source, value in pairs(FROM_WORDS) do eq(Sensors.getLiveValue(source), source == "armflags" and 1 or value, "words first, live: " .. source) end

start(with({}))
for source, value in pairs(FROM_SINGLES) do eq(settled(source), value, "fallback: " .. source) end
asked = {}
for _ = 1, 240 do clock = clock + 5; Sensors.getValue("pid_profile") end
eq((asked.SCFG or 0) > 0, true, "fallback: the absent word is asked for at all")
eq((asked.SCFG or 0) < 48, true, "fallback: the absent word is not asked for on every read (" .. tostring(asked.SCFG) .. ")")
eq((asked["PID#"] or 0) >= 200, true, "fallback: while the own sensor is read every time (" .. tostring(asked["PID#"]) .. ")")
values.SCFG, live.SCFG = SCFG, true
for _ = 1, 60 do clock = clock + 100; Sensors.getValue("pid_profile") end
eq(Sensors.getValue("pid_profile"), 3, "fallback: a word that turns up later is taken")

start({ STAT = STAT, SCFG = SCFG })
for source, value in pairs(FROM_WORDS) do eq(settled(source), source == "armflags" and 1 or value, "words only: " .. source) end

-- The flight controller restarts without the words: the radio keeps the rows, with old values.
start(with({ STAT = STAT, SCFG = SCFG }))
eq(settled("governor"), 4, "link lost: from the word before")
live.STAT, live.SCFG = false, false
Sensors.reset("link_lost"); Sensors.reset()
eq(settled("governor"), 1, "link lost: from its own sensor after")
eq(settled("armflags"), 2, "link lost: the old armed word is not taken up again")

-- A word stops while the link stays up: the own sensor that still arrives answers, and the word
-- again once it is back. With nothing else arriving its last value stands, as for any sensor.
start(with({ STAT = STAT, SCFG = SCFG }))
eq(settled("pid_profile"), 3, "stopped: from the word before")
eq(settled("governor"), 4, "stopped: governor from the word before")
live.STAT, live.SCFG, values["PID#"], values.Gov = false, false, 2, 5
eq(settled("pid_profile"), 2, "stopped: from its own sensor after")
eq(settled("governor"), 5, "stopped: governor from its own sensor after")
live.STAT, live.SCFG = true, true
eq(settled("pid_profile"), 3, "stopped: from the word again once it is back")
live.SCFG, live["PID#"] = false, false
eq(settled("pid_profile"), 3, "stopped: the word's last value stands where its own sensor has stopped too")
-- The same with the own sensor taken up before the word first came.
start({ ["PID#"] = 1 })
eq(settled("pid_profile"), 1, "stopped: the own sensor before the word first comes")
values.SCFG, live.SCFG = SCFG, true
for _ = 1, 60 do clock = clock + 100; Sensors.getValue("pid_profile") end
eq(settled("pid_profile"), 3, "stopped: then the word")
live.SCFG, live["PID#"] = false, false
eq(settled("pid_profile"), 3, "stopped: both stopped, no older single comes back")
-- Every state of the two against every other: arriving, held (answered since the reset, stopped
-- now), kept (the radio's row from before, stopped all along) and none. The answer, and the same
-- one on every read.
local STATES = { "arriving", "held", "kept", "none" }
for _, word in ipairs(STATES) do
  for _, own in ipairs(STATES) do
    local rows = {}
    if word ~= "none" then rows.SCFG = SCFG end
    if own ~= "none" then rows["PID#"] = 1 end
    start(rows)
    -- Each side is taken up on its own first, so that the held one really is.
    live.SCFG, live["PID#"] = false, own == "held" or own == "arriving"
    if own == "held" then eq(settled("pid_profile"), 1, "states: the own sensor taken up, word " .. word) end
    if word == "held" or word == "arriving" then
      live.SCFG = true
      for _ = 1, 60 do clock = clock + 100; Sensors.getValue("pid_profile") end
    end
    live.SCFG, live["PID#"] = word == "arriving", own == "arriving"
    local expected = nil
    if word == "arriving" then expected = 3
    elseif own == "arriving" then expected = 1
    elseif word == "held" then expected = 3
    elseif own == "held" then expected = 1 end
    for _ = 1, 60 do clock = clock + 100; Sensors.getValue("pid_profile") end
    local odd = 0
    for _ = 1, 60 do
      clock = clock + 100
      if Sensors.getValue("pid_profile") ~= expected then odd = odd + 1 end
    end
    eq(odd, 0, "states: word " .. word .. ", own " .. own .. ", reads other than " .. tostring(expected))
  end
end

start({ STAT = STAT, SCFG = SCFG })
settled("governor"); live.STAT, live.SCFG = false, false
eq(settled("governor"), 4, "stopped: the last value stands where nothing else arrives")

-- Armed, both directions, through lib/sensors.lua.
local ARMED = {
  { "word disarmed, flags armed", 0, 3, true }, { "word armed, flags disarmed", 1, 2, true },
  { "both armed", 1, 3, true }, { "both disarmed", 0, 2, false },
}
for _, c in ipairs(ARMED) do
  start({ STAT = c[2], ARM = c[3] })
  eq((settled("armflags") or 0) & 1 == 1, c[4], "armed (sensors): " .. c[1])
  eq(Sensors.getLiveValue("armflags") & 1 == 1, c[4], "armed (sensors, live): " .. c[1])
end

-- The word goes silent while it says armed: the flags, still arriving, disarm the craft.
start({ STAT = 1, ARM = 3 })
eq(settled("armflags"), 3, "silent: armed before")
values.ARM, live.STAT = 2, false
eq(settled("armflags") & 1, 0, "silent: a word that went silent while armed does not hold the craft armed")

-- The flags keep their other bits, so nothing that compares the whole value sees a change but the edge.
start({ STAT = 1, ARM = 2 })
eq(settled("armflags"), 3, "flags: the word adds the armed bit to disarmed flags")
start({ STAT = 1, ARM = 3 })
eq(settled("armflags"), 3, "flags: armed flags are handed on as they are")

-- Two rows labelled STAT on the model, the first one old: the row the radio receives counts.
start({ ARM = 2, RxBt = 12, STAT = 0, telem1 = 0, telem2 = 1 })
live.STAT, live.telem1 = false, false
model = { getSensor = function(i) if i < 2 then return { name = "STAT" } end end }
settled("armflags")
for _ = 1, 10 do clock = clock + 100; Sensors.getValue("armflags") end
eq(Sensors.getValue("armflags") & 1, 1, "duplicate rows: the word of the row being received")
model = nil

-- The very first read after a reset, behind as many other first searches as the pass allows.
for _, c in ipairs(ARMED) do
  start({ STAT = c[2], ARM = c[3], RQly = 90, Vbat = 24, Hspd = 2000, Curr = 10, Capa = 100, Thr = 50 })
  Sensors.passBegins(clock / 100)
  for _, source in ipairs({ "voltage", "current", "rpm", "link", "consumption", "throttle_percent" }) do Sensors.getValue(source) end
  eq((Sensors.getValue("armflags") or 0) & 1 == 1, c[4], "first read: " .. c[1])
end

-- And through tasks/msp/runtime.lua, which asks the radio itself.
local Runtime
do
  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.rfsuite = { session = {}, paths = _G.rfsuite.paths }
  env.system = { getVersion = function() return { simulation = false } end }
  env.loadScript = function() return function() return {} end end
  Runtime = assert(loadfile("src/rfsuite/tasks/msp/runtime.lua", "t", env))()
end
local function reading(rows, old)
  values, live = {}, {}
  for name, value in pairs(rows) do values[name], live[name] = value, not (old and old[name]) end
  return Runtime.armedReading()
end
for _, c in ipairs(ARMED) do
  local armed, current = reading({ STAT = c[2], ARM = c[3] })
  eq(armed, c[4], "armed (runtime): " .. c[1])
  eq(current, true, "armed (runtime): " .. c[1] .. " is current")
end
eq((reading({ STAT = 1 })), true, "armed (runtime): the word alone")
eq((reading({ ARM = 1 })), true, "armed (runtime): the flags alone")
eq((reading({ STAT = 0, ARM = 1 }, { ARM = true })), false, "armed (runtime): old armed flags do not hide a current disarmed word")
eq((reading({ STAT = 1, ARM = 0 }, { STAT = true })), false, "armed (runtime): an old armed word does not hide current disarmed flags")
local armed, current = reading({ STAT = 1, ARM = 0 }, { STAT = true, ARM = true })
eq(current, false, "armed (runtime): old readings only are marked old")
eq(reading({}), nil, "armed (runtime): no source, no answer")

if failures > 0 then
  print(string.format("FAILED %d of %d checks", failures, checks))
  os.exit(1)
end
print(string.format("PASS %d checks", checks))
