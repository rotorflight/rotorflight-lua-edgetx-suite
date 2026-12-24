-- Run from the repository root: lua5.3 bin/telemetry/verify_current_age.lua
--
-- One sensor stops arriving while the others go on. Sensors.getValue keeps answering with its last
-- value, so a reader that takes the value as evidence has to be able to ask whether it still arrives.
-- The real telemetry pass, drain, decoder table, lib/sensors.lua and lib/audio.lua run; the radio's
-- calls are stand-ins.
--
-- Checked:
--   * this state decodes: a current that is sent goes on counting as arriving, also when it is unchanged
--     and the flight controller repeats it only every 3 s; once it is no longer sent it stops counting
--     within 11 s, while its last value is still answered;
--   * the radio's sensor is read (another state decodes): it goes by the radio's sensor timeout;
--   * lib/audio.lua, armed, after a load: a voltage falling at an arriving current near 0 A is an
--     unplugged pack; the same fall with a current that stopped arriving is not, and the pack is still
--     called lost once the voltage itself says so. A verdict made while the current still counted
--     stands: a pack that is really gone takes the ESC's telemetry with it;
--   * a read that answers nothing for a pass changes nothing about what is known of the current.
-- Exit status: 0 green, 1 a FAIL line was printed.
local realPrint = print
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    realPrint("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

bit32 = {
  band = function(a, b) return a & b end,
  bor = function(a, b) return a | b end,
  bxor = function(a, b) return a ~ b end,
  lshift = function(a, n) return (a << n) & 0xFFFFFFFF end,
  rshift = function(a, n) return (a & 0xFFFFFFFF) >> n end,
  extract = function(a, f, w) return (a >> f) & ((1 << w) - 1) end,
  btest = function(a, b) return (a & b) ~= 0 end,
}

local CORE = "/SCRIPTS/RFSUITE/core/"
local ticks, rows, silent, frames, shm, frameId
getTime = function() return ticks end
getRSSI = function() return 80 end
getShmVar = function(id) return shm[id] or 0 end
setShmVar = function(id, v) shm[id] = v end
crossfireTelemetryPop = function()
  local f = table.remove(frames, 1)
  if f then return 0x88, f end
  return nil
end
setTelemetryValue = function(_, _, _, value, _, prec, name)
  if name and name ~= "" then rows[name] = value / (10 ^ (prec or 0)) end
end
getValue = function(name) return rows[name] end
_G.getSourceValue = function(name)
  if rows[name] == nil then return nil end
  return rows[name], not silent[name], true
end
getFieldInfo = function(name) return rows[name] ~= nil and { id = 1, name = name } or nil end
getVersion = function() return "2.12.5", "tx16s", 2, 12, 5 end
model = {}
playFile, playNumber, playHaptic = function() end, function() end, function() end
print = function() end
loadScript = function(path)
  local relative = assert(string.match(path, "^" .. CORE .. "(.+)$"), "unexpected path: " .. tostring(path))
  if relative == "tasks/events/telemetry_bg/smart.lua" then
    return function() return { wakeup = function() end, reset = function() end } end
  end
  return loadfile("src/rfsuite/" .. relative)
end

local function newSuite()
  ticks, rows, silent, frames, shm, frameId = 1000, {}, {}, {}, {}, 0
  _G.rfsuite = { session = {}, preferences = { general = { debug_level = "off" }, audio_events = {} } }
  assert(loadScript(CORE .. "lib/require.lua"))()
  _G.rfsuite.require("lib/log.lua")
  return _G.rfsuite.require("tasks/events/telemetry_bg/tasks.lua"), _G.rfsuite.require("lib/sensors.lua")
end

-- `s` seconds at 10 passes a second with the voltage in every frame and the current, 0 A, in a frame
-- every `every` seconds (nil: not at all). `remote`: another Lua state decodes.
local function fly(tasks, sensors, s, every, remote)
  for i = 1, s * 10 do
    ticks = ticks + 10
    if remote then
      shm[16] = (shm[16] or 0) + 1
      rows.Vbat, rows.Curr = 24, rows.Curr or 0
    else
      frameId = (frameId + 1) % 256
      local f = { 0xC8, 0, frameId, 0x10, 0x11, 0x09, 0x60 }
      if every and i % (every * 10) == 0 then
        f[#f + 1], f[#f + 2], f[#f + 3], f[#f + 4] = 0x10, 0x12, 0, 0
      end
      frames[#frames + 1] = f
    end
    tasks.wakeup()
    sensors.getValue("voltage")
    sensors.getValue("current")
  end
end

local function arriving(sensors) return type(sensors.isArriving) == "function" and sensors.isArriving("current") end

do
  local tasks, sensors = newSuite()
  fly(tasks, sensors, 10, 0.1)
  check(sensors.getValue("current") == 0, "control: the current is read", sensors.getValue("current"))
  check(arriving(sensors) == true, "sent in every frame: arriving", arriving(sensors))
  local always = true
  for _ = 1, 30 do
    fly(tasks, sensors, 3, 3)
    always = always and arriving(sensors) == true
  end
  check(always, "unchanged and repeated every 3 s: arriving all the time")
  fly(tasks, sensors, 11, nil)
  check(arriving(sensors) == false, "no longer sent: not arriving after 11 s", arriving(sensors))
  check(sensors.getValue("current") == 0, "no longer sent: the last value is still answered", sensors.getValue("current"))
  fly(tasks, sensors, 1, 0.1)
  check(arriving(sensors) == true, "sent again: arriving", arriving(sensors))
end

-- The value was stored and the pass stopped before its time was.
do
  local tasks, sensors = newSuite()
  fly(tasks, sensors, 10, 0.1)
  local decoder = _G.rfsuite.telemetryDecoder
  local real = decoder.publishedAt
  if real then decoder.publishedAt = function() return nil end end
  check(arriving(sensors) == false, "a value without a time is not taken for arriving", arriving(sensors))
  decoder.publishedAt = real
end

-- What the dashboard and the tool hand on, the statement itself taken from each file.
for _, file in ipairs({ "widgets/dashboard/runtime.lua", "ui/home.lua" }) do
  local source = assert(io.open("src/rfsuite/" .. file, "rb")):read("a")
  local statement = string.match(source, "if currentValue ~= nil then (%w+%.currentStopped = [^\r\n]-) end")
  local ask = statement and load("local currentValue, Sensors, before = ... local state = { currentStopped = before } "
    .. "local ts = state if currentValue ~= nil then " .. statement .. " end return state.currentStopped")
  local yes, no = { isArriving = function() return true end }, { isArriving = function() return false end }
  check(ask ~= nil and ask(0, no, false) == true and ask(0, yes, true) == false, file .. ": a value counts by whether it arrives")
  check(ask ~= nil and ask(nil, yes, true) == true and ask(nil, no, false) == false, file .. ": an empty read changes nothing")
end

do
  local tasks, sensors = newSuite()
  fly(tasks, sensors, 10, nil, true)
  check(arriving(sensors) == true, "the radio's sensor: arriving", arriving(sensors))
  silent.Curr = true
  check(arriving(sensors) == false, "the radio's sensor timed out: not arriving", arriving(sensors))
end

-- Armed, 30 A for 5 s, then the current reads 0 A and the voltage falls 0.1 V every half second.
local function fall(stopped, volts)
  newSuite()
  _G.rfsuite.session.batteryConfig = { batteryCellCount = 6, vbatwarningcellvoltage = 350, vbatmincellvoltage = 330,
    vbatmaxcellvoltage = 420, batteryCapacity = 2200 }
  local audio, memo = _G.rfsuite.require("lib/audio.lua"), {}
  local lostAt
  local function ask(voltage, current, currentStopped)
    ticks = ticks + 50
    local lost = audio.mainPowerLost({ voltage = voltage, bec_voltage = 8.1, current = current, armed = true,
      armedSeen = true, currentStopped = currentStopped }, memo)
    if lost and not lostAt then lostAt = voltage end
  end
  for i = 1, 10 do ask(23.0, 30 + i % 2, false) end
  for _, v in ipairs(volts) do ask(v, 0, stopped) end
  return lostAt
end

local sag = {}
for i = 0, 14 do sag[#sag + 1] = 23.0 - 0.1 * i end
check(fall(false, sag) ~= nil, "control: falling at an arriving 0 A is an unplugged pack", fall(false, sag))
check(fall(true, sag) == nil, "falling at a current that stopped arriving is not", fall(true, sag))
sag[#sag + 1] = 11.0
check(fall(true, sag) == 11.0, "the voltage alone still says it", fall(true, sag))

-- The pattern is confirmed while the frozen current still counts, then the current is known to have stopped.
for _, armed in ipairs({ true, false }) do
  newSuite()
  _G.rfsuite.session.batteryConfig = { batteryCellCount = 6, vbatwarningcellvoltage = 350, vbatmincellvoltage = 330,
    vbatmaxcellvoltage = 420, batteryCapacity = 2200 }
  local audio, memo = _G.rfsuite.require("lib/audio.lua"), {}
  local lost
  local function ask(voltage, current, stopped)
    ticks = ticks + 50
    lost = audio.mainPowerLost({ voltage = voltage, bec_voltage = 8.1, current = current, armed = armed,
      armedSeen = true, currentStopped = stopped }, memo)
  end
  for i = 1, 10 do ask(23.0, 30 + i % 2, false) end
  for i = 0, 14 do ask(23.0 - 0.1 * i, 0, false) end
  check(lost == true, "control: called lost before the current is known to have stopped", lost)
  for _ = 1, 4 do ask(21.6, 0, true) end
  check(lost == true, (armed and "armed" or "disarmed") .. ": stands when the current stops afterwards", lost)
end

realPrint(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
