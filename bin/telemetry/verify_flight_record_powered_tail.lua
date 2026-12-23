-- Run from the repository root: lua5.3 bin/telemetry/verify_flight_record_powered_tail.lua
--
-- Drives the real flight record through the end of a flight on a model whose flight controller sends
-- the governor state. The current and the headspeed fall when the throttle is cut, and the radio may
-- learn of that before it learns of the governor's new state: a sample taken in between must not
-- become the flight's lowest headspeed or current. Only the clock, the session and the sensors are
-- stand-ins.
--
-- The limit, asserted as well so that it is known: a state that trails the cut by more than a sample
-- (0.5 s) cannot be told from flight this way.
--
-- Checked:
--   * the state trailing the cut by up to 0.5 s, over every phase of the 0.5 s sampling: the lowest
--     headspeed, the lowest current and the profile's lowest headspeed are those of the flight;
--   * a dip during the flight is still recorded, also one a single sample long;
--   * the maxima are not held back: a peak on the last sample before the cut counts, also in the
--     profile's own headspeed maximum;
--   * a governor state that is received only during the flight: no reading from before the change is
--     taken for the one of the sample before;
--   * a second session whose headspeed sensor answers late gets nothing from the first one;
--   * after a headspeed change by a profile switch, each reading is booked to the profile it was
--     taken on;
--   * a headspeed sensor that answers late does no harm;
--   * the 2 s the state has to hold after a spool-up are kept.
-- Exit status: 0 green, 1 a FAIL line was printed.
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

local ACTIVE, THROTTLE_HOLD, SPOOLUP = 4, 5, 2
-- Compiled once and run afresh for every flight.
local recordChunk = assert(loadfile("src/rfsuite/tasks/events/telemetry/flight_record.lua"))
local TICK = 5 -- centiseconds between two wakeups

-- Flies `ticks` wakeups; `at(tick, sensors)` sets what the sensors read on that wakeup.
-- `earlier` flies another flight first, in a session of its own, with the same record.
local function fly(ticks, phase, at, earlier)
  local now = 1000 + phase
  local sensors = { rpm = 1700, current = 20, governor = ACTIVE, pid_profile = 1, throttle_percent = 60, voltage = 24 }
  _G.getTime = function() return now end
  _G.rfsuite = { session = {}, require = function(path)
    assert(path == "lib/sensors.lua", "unexpected module: " .. tostring(path))
    return { getValue = function(name) return sensors[name] end }
  end }
  local record = recordChunk()
  if earlier then
    record.open()
    for tick = 0, ticks do
      earlier(tick, sensors)
      record.wakeup(true, true)
      now = now + TICK
    end
    record.close()
    record.reset()
  end
  record.open()
  for tick = 0, ticks do
    at(tick, sensors)
    record.wakeup(true, true)
    now = now + TICK
  end
  record.close()
  return _G.rfsuite.session.flight.last
end

-- The cut, swept over one sampling interval.
for lagTicks = 0, 12, 2 do
  local caught = 0
  for onset = 0, 9 do
    for phase = 0, 4 do
      local cut = 200 + onset
      local last = fly(300, phase, function(tick, s)
        if tick >= cut then s.rpm, s.current = 300, 1.0 end
        if tick >= cut + lagTicks then s.governor = THROTTLE_HOLD end
      end)
      if last.minRpm ~= 1700 or last.minCurrent ~= 20 or last.minRpmP1 ~= 1700 then caught = caught + 1 end
    end
  end
  local label = string.format("the state trails the cut by %.1f s: ", lagTicks * TICK / 100)
  if lagTicks <= 10 then
    check(caught == 0, label .. "no minimum from the cut", caught .. " of 50 flights")
  else
    check(caught > 0, label .. "beyond one sample, some are still taken (the limit)", caught .. " of 50 flights")
  end
end

-- A dip under load, one sample long, in the middle of the flight.
do
  local last = fly(300, 0, function(tick, s)
    local dip = tick >= 100 and tick < 110
    s.rpm, s.current = dip and 1500 or 1700, dip and 12 or 20
  end)
  check(last.minRpm == 1500 and last.minCurrent == 12, "a dip in flight is recorded",
    tostring(last.minRpm) .. "/" .. tostring(last.minCurrent))
end

-- A peak on the last sample before the state changes.
do
  local last = fly(300, 0, function(tick, s)
    local peak = tick >= 200 and tick < 210
    s.current, s.rpm = peak and 90 or 20, peak and 1900 or 1700
    if tick >= 210 then s.governor = THROTTLE_HOLD end
  end)
  check(last.maxCurrent == 90, "a peak on the last sample counts", last.maxCurrent)
  check(last.maxRpm == 1900 and last.maxRpmP1 == 1900, "a headspeed peak on the last sample counts, in the profile too",
    tostring(last.maxRpm) .. "/" .. tostring(last.maxRpmP1))
end

-- Under power for just the 2 s the state has to hold: its peak still is the profile's maximum.
do
  local last = fly(100, 0, function(tick, s)
    s.governor = tick < 20 and SPOOLUP or tick < 60 and ACTIVE or THROTTLE_HOLD
    s.rpm = (tick >= 50 and tick < 60) and 1900 or 1700
  end)
  check(last.maxRpmP1 == 1900 and last.minRpm == nil, "2 s under power: the maximum of the profile, no minimum",
    tostring(last.maxRpmP1) .. "/" .. tostring(last.minRpm))
end

-- The governor state is received only after a few samples; the head was still spooling up before. Up to
-- seven: from the eighth on the rule without a governor state has taken a reading of its own by then.
for samples = 1, 7 do
  local last = fly(300, 0, function(tick, s)
    local known = tick >= samples * 10
    s.governor = known and ACTIVE or nil
    s.rpm = known and 1700 or 900 + 80 * math.floor(tick / 10)
  end)
  local floor = 900 + 80 * (samples - 1)
  check(last.minRpm == 1700 or last.minRpm == floor,
    "the state comes after " .. samples .. " samples: nothing older than the sample before is taken", last.minRpm)
end

-- A first session at a low headspeed, then one whose headspeed sensor answers only after 5 s.
do
  local last = fly(300, 0, function(tick, s) s.rpm = tick >= 100 and 1700 or nil end,
    function(_, s) s.rpm = 300 end)
  check(last.minRpm == 1700 and last.minRpmP1 == 1700, "nothing of the session before is taken",
    tostring(last.minRpm) .. "/" .. tostring(last.minRpmP1))
end

-- A switch to a slower profile in flight.
do
  local last = fly(400, 0, function(tick, s)
    if tick >= 200 then s.rpm, s.pid_profile = 1400, 2 end
  end)
  check(last.minRpmP1 == 1700 and last.maxRpmP1 == 1700, "profile 1 keeps its own headspeed",
    tostring(last.minRpmP1) .. "/" .. tostring(last.maxRpmP1))
  check(last.minRpmP2 == 1400 and last.maxRpmP2 == 1400, "profile 2 keeps its own headspeed",
    tostring(last.minRpmP2) .. "/" .. tostring(last.maxRpmP2))
end

-- A headspeed sensor that answers for the first time while the state already reads ACTIVE.
do
  local ok, last = pcall(fly, 300, 0, function(tick, s) s.rpm = tick >= 200 and 1700 or nil end)
  check(ok and last.minRpm == 1700, "a headspeed that comes late is taken", ok and last.minRpm or last)
end

-- The headspeed still settling in the first 2 s after the spool-up is not the flight's lowest.
do
  local last = fly(300, 0, function(tick, s)
    if tick < 100 then s.governor, s.rpm = SPOOLUP, 900
    elseif tick < 129 then s.governor, s.rpm = ACTIVE, 1650
    else s.rpm = 1700 end
  end)
  check(last.minRpm == 1700, "the first 2 s after a spool-up do not count", last.minRpm)
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
