-- Behaviour check for issue #1278: unplugging the flight pack on a model with a backup supply
-- announced Low voltage and Battery empty for as long as the ESC capacitors took to fall below
-- 1 V, and Main power lost only after that.
--
-- Run it from the repository root:
--     lua5.3 bin/audio/verify_main_power_unplug.lua
--
-- What it drives, all of it the real src/rfsuite/lib/audio.lua:
--   * Audio.mainPowerLost(state, memo) on its own: the per-cell threshold and its latch, and the
--     unplug pattern (the pack falls while the current reads idle) against the cases that must
--     not look like it -- a pack at rest, a recovering pack, a spool-up sag on a model whose
--     current reads 0, a lagging current reading, a step sag, an unknown arm state.
--   * Audio.process over a capacitor discharge: a 6S pack at rest, then unplugged, the voltage
--     decaying exponentially, quantised to 0.1 V like the telemetry, 0 A, BEC alive, disarmed.
--     The pilot must hear Main power lost first, and no Low voltage and no Battery empty while
--     the pack is gone.
--
-- A check that cannot fail proves nothing: the last section strips the unplug detection and the
-- hold-back from copies of the module and requires the discharge to go red with each.
-- No string method calls: the suite's radio check refuses them in files under bin/ as well.

local SUITE = "src/rfsuite"
local AUDIO_PATH = SUITE .. "/lib/audio.lua"

local checks, failures = 0, 0

local function check(label, ok, detail)
  checks = checks + 1
  if ok then
    print("  ok    " .. label)
  else
    failures = failures + 1
    print("  FAIL  " .. label)
    if detail then print("        " .. tostring(detail)) end
  end
end

local function readFile(path)
  local f = assert(io.open(path, "rb"))
  local content = f:read("*a")
  f:close()
  return (string.gsub(content, "\r\n", "\n"))
end

-- ---------------------------------------------------------------------------
-- The radio around the module. A fresh one per case: lib/audio_playback.lua keeps its state on
-- the suite's root table and the low-voltage throttle lives in _G.
-- ---------------------------------------------------------------------------

local tick = 0
local played = {}

getTime = function() return tick end
playFile = function(path) played[#played + 1] = path end
playNumber = function() end
playHaptic = function() end
getValue = function() return 0 end
getGeneralSettings = function() return { language = "en" } end

-- Every sound file resolves, so the dedicated main power word is the one played and can be told
-- apart from Battery empty, which is its fallback.
local realOpen, realClose = io.open, io.close
local fakeFile = { close = function() end, read = function() return nil end }
io.open = function(path, mode)
  if type(path) == "string" and (string.sub(path, 1, 8) == "/SOUNDS/" or string.sub(path, 1, 9) == "/SCRIPTS/") then
    return fakeFile
  end
  return realOpen(path, mode)
end
io.close = function(f)
  if f == fakeFile then return true end
  return realClose(f)
end

local function newAudio(cells, audioSource)
  tick = 0
  played = {}
  _G.__rfsuiteLastLowVoltageAt = nil
  local cache = {}
  rfsuite = { session = {} }
  if cells then
    rfsuite.session.batteryConfig = { batteryCellCount = cells, vbatwarningcellvoltage = 350,
      vbatmincellvoltage = 330, vbatmaxcellvoltage = 420, batteryCapacity = 2200 }
  end
  rfsuite.paths = dofile(SUITE .. "/lib/paths.lua")
  loadScript = function(path)
    return loadfile((string.gsub(path, "^/SCRIPTS/RFSUITE/core/", SUITE .. "/")))
  end
  rfsuite.require = function(path)
    if path == "lib/log.lua" then
      return { wanted = function() return false end, emit = function() end, emitf = function() end }
    end
    if not cache[path] then cache[path] = assert(loadfile(SUITE .. "/" .. path))() end
    return cache[path]
  end
  if audioSource then
    return assert(load(audioSource, "@" .. AUDIO_PATH))()
  end
  return rfsuite.require("lib/audio.lua")
end

-- The memo the module keeps its unplug history in, or an empty table where it keeps none.
local function mpOf(memo) return memo.mainPower or {} end

-- Telemetry resolution.
local function q(v) return math.floor(v * 10 + 0.5) / 10 end

-- ---------------------------------------------------------------------------
print("per-cell threshold")
-- ---------------------------------------------------------------------------

-- One reading at clock t (seconds). The arm state defaults to "read, disarmed".
local function ask(Audio, memo, t, voltage, opts)
  opts = opts or {}
  tick = math.floor(t * 100 + 0.5)
  local state = { voltage = voltage, bec_voltage = opts.bec == nil and 8.1 or opts.bec,
    current = opts.current, batteryCellCount = opts.cells, batteryCellSource = opts.source }
  if opts.sensed then rfsuite.session.cellsSensedAt = tick end
  if opts.armed == "unknown" then
    state.armed = false
    state.armedSeen = false
  elseif opts.armed == "refused" then
    -- The dashboard after the arm sensor answered with a value it refused: `armedSeen` set,
    -- `armed` still its seeded false, `armedTaken` false.
    state.armed = false
    state.armedSeen = true
    state.armedTaken = false
  elseif opts.armed == "tool" then
    -- The tool's shape: no armedSeen field, `armed` nil until the arm sensor answers.
    state.armed = opts.toolArmed
  else
    state.armed = opts.armed == true
    state.armedSeen = true
  end
  if opts.bec == false then state.bec_voltage = nil end
  return Audio.mainPowerLost(state, memo)
end

do
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 22.2, { cells = 6 })
  check("6S at 12.5 V is not lost", (ask(Audio, memo, 1, 12.5, { cells = 6, current = 30 })) == false)
  check("6S at 12.0 V is lost (with a load on, so the per-cell test alone)",
    (ask(Audio, memo, 2, 12.0, { cells = 6, current = 30 })) == true)
  check("6S at 12.0 V without a BEC is not lost",
    (ask(Audio, memo, 3, 12.0, { cells = 6, current = 30, bec = false })) == false)
  check("back to 22.2 V is not lost", (ask(Audio, memo, 4, 22.2, { cells = 6, current = 30 })) == false)
end

do
  -- A cell count set too high: 12S configured, a 6S pack plugged in. It never reads a voltage
  -- plausible for 12 cells, so the per-cell test stays off.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 25.0, { cells = 12, current = 30 })
  check("12S configured, 6S pack at 20 V is not lost",
    (ask(Audio, memo, 1, 20.0, { cells = 12, current = 30 })) == false)
  check("... and the 1.0 V test still works for it",
    (ask(Audio, memo, 2, 0.5, { cells = 12, current = 30 })) == true)
end

do
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 25.0, { cells = 6 })
  ask(Audio, memo, 1, 25.0, { cells = 12 })
  check("a cell count change clears the per-cell latch", mpOf(memo).cellPackSeen == false)
end

do
  -- A pack changed on the ground while nothing here ran: the count of the 12S is still in use for a 7S. It is not
  -- plausible for 12 cells, so the per-cell test, passed by the pack before, ends with the gap.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 49.2, { cells = 12, current = 0 })
  check("12S on the ground: seen (control)", mpOf(memo).cellPackSeen == true)
  ask(Audio, memo, 200, 30.1, { cells = 12, current = 0 })
  ask(Audio, memo, 201, 30.0, { cells = 12, current = 30, armed = true })
  check("a 7S flown on the count of the 12S before is not lost at 23.9 V",
    (ask(Audio, memo, 202, 23.9, { cells = 12, current = 30, armed = true })) == false)
  check("... and lost below 1.0 V", (ask(Audio, memo, 203, 0.5, { cells = 12, current = 30, armed = true })) == true)
end

-- The same where the first reading behind the gap is still the last pack's, where the craft is armed by then or its arm
-- state is not known, and where the pack was taken off, and found gone, before the gap.
for _, case in ipairs({ { "the last pack's voltage first", { 200, 49.2 }, { 200.5, 30.1 } }, { "armed in the gap", { 200, 30.1, true } },
    { "no arm state", { 200, 30.1, "unknown" } }, { "gone before the gap", { 0.5, 0.5 }, { 200, 30.1 } } }) do
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 49.2, { cells = 12, current = 0 })
  for i = 2, #case do ask(Audio, memo, case[i][1], case[i][2], { cells = 12, current = 0, armed = case[i][3] }) end
  -- A reading every half second from here on: a longer pause would be a gap of its own.
  for i = 0, 6 do ask(Audio, memo, 201 + i / 2, 29.0, { cells = 12, current = 30, armed = true }) end
  check("a 7S on the count of the 12S before, " .. case[1] .. ": not lost at 23.9 V",
    (ask(Audio, memo, 204.5, 23.9, { cells = 12, current = 30, armed = true })) == false)
end

do
  -- The same gap with a pack that its count fits: seen again, and found gone in flight.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 49.2, { cells = 12, current = 0 })
  ask(Audio, memo, 200, 49.0, { cells = 12, current = 0 })
  for i = 1, 4 do ask(Audio, memo, 200 + i / 2, 48.0, { cells = 12, current = 30, armed = true }) end
  ask(Audio, memo, 202.5, 35.0, { cells = 12, current = 30, armed = true })
  check("a gap, then a 12S gone in flight, 23.9 V left: lost",
    (ask(Audio, memo, 203, 23.9, { cells = 12, current = 30, armed = true })) == true)
end

do
  -- Without a gap the test stands, also where the first armed reading is under 3.0 V per cell; and a pack that goes in
  -- a gap in flight is found on the first reading behind it, without an arm state as well.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 24.0, { cells = 6 })
  ask(Audio, memo, 1, 17.9, { cells = 6, armed = true })
  check("6S under 3.0 V per cell as it is armed, then gone: lost", (ask(Audio, memo, 2, 11.9, { cells = 6, armed = true })) == true)
  memo = {}
  for _, armed in ipairs({ true, "unknown", "refused" }) do
    memo = {}
    ask(Audio, memo, 0, 24.0, { cells = 6, armed = armed })
    check("gone in a gap in flight, arm state " .. tostring(armed) .. ": lost", (ask(Audio, memo, 5, 11.9, { cells = 6, armed = armed })) == true)
  end
  memo = {}
  ask(Audio, memo, 0, 24.0, { cells = 6, current = 30, armed = true })
  ask(Audio, memo, 5, 17.5, { cells = 6, current = 30, armed = true })
  ask(Audio, memo, 5.5, 18.5, { cells = 6, current = 20, armed = true })
  check("a gap in flight, a low reading, back over 3.0 V per cell, then gone: lost",
    (ask(Audio, memo, 6, 11.9, { cells = 6, current = 30, armed = true })) == true)
end

do
  -- A count that cannot be another pack's keeps the test behind a gap: one that is set, or that the sensor gives now.
  for _, case in ipairs({ { "set", 6 }, { "from the sensor", nil, "sensor", true } }) do
    for _, armed in ipairs({ true, "unknown" }) do
      local Audio, memo = newAudio(case[2]), {}
      local function read(t, volts) return (ask(Audio, memo, t, volts, { cells = 6, armed = armed, source = case[3], sensed = case[4] })) end
      read(0, 24.0)
      check("a count " .. case[1] .. ", a gap, 17.5 V: not lost, arm state " .. tostring(armed), read(5, 17.5) == false)
      check("... then gone, 11.9 V left: lost", read(5.5, 11.9) == true)
    end
  end
  -- Not one that the sensor gave before the gap and is silent about since: that can be the last pack's.
  local Audio, memo = newAudio(nil), {}
  ask(Audio, memo, 0, 49.2, { cells = 12, current = 0, source = "sensor", sensed = true })
  ask(Audio, memo, 200, 30.1, { cells = 12, current = 0, source = "sensor" })
  for i = 0, 6 do ask(Audio, memo, 201 + i / 2, 29.0, { cells = 12, current = 30, armed = true, source = "sensor" }) end
  check("a 7S on the count of the 12S before, the sensor silent: not lost at 23.9 V",
    (ask(Audio, memo, 204.5, 23.9, { cells = 12, current = 30, armed = true, source = "sensor" })) == false)
end

do
  -- A dashboard that is called once a second reads every two seconds: no gap, whatever the count came from.
  local Audio, memo, lost = newAudio(nil), {}, false
  for i, volts in ipairs({ 24.0, 22.0, 20.0, 17.5, 16.0, 14.5, 13.0, 11.9 }) do
    lost = ask(Audio, memo, 2 * i, volts, { cells = 6, current = 0, source = "board" })
  end
  check("readings two seconds apart, a 6S falling slowly: lost at 11.9 V", lost == true)
end

do
  -- A pack gone before the gap is not back at 5 V behind it: the line stays the one of its cells.
  local Audio = newAudio(6)
  local owner = { preferences = { audio_events = { main_power_lost = true, voltage_alert = false, fuel_alerts = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false } },
    state = { armed = false, armedSeen = true, current = 0, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local function hear(t, volts)
    owner.state.voltage, tick = volts, math.floor(t * 100 + 0.5)
    Audio.process(owner)
  end
  hear(0, 24.0) hear(0.5, 24.0) hear(1, 0.5) hear(1.5, 0.5)
  check("gone before the gap (control)", owner.audioState.mainPowerLostActive == true)
  hear(20, 0.6) hear(20.5, 5.0) hear(21, 5.0)
  check("... and not back at 5 V behind it", owner.audioState.mainPowerLostActive == true)
  hear(22, 24.0) hear(22.5, 24.0) hear(23, 24.0)
  check("... but at 24 V", owner.audioState.mainPowerLostActive == false)
end

do
  -- No cell count at all (auto-detect with nothing detected): the total test alone.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 22.2, { current = 30 })
  check("no cell count: 12.0 V is not lost", (ask(Audio, memo, 1, 12.0, { current = 30 })) == false)
  check("no cell count: 0.8 V is lost", (ask(Audio, memo, 2, 0.8, { current = 30 })) == true)
end

-- ---------------------------------------------------------------------------
print("the unplug pattern")
-- ---------------------------------------------------------------------------

-- Feeds samples(t) every 0.5 s from t0 to t1 and returns when lost and falling first turned true
-- (nil if never), the voltage at the first loss, and the memo.
local function run(opts)
  local Audio = newAudio(nil)
  local memo = {}
  local firstLost, firstFalling, lostAt
  local t = opts.t0 or 0
  while t <= opts.t1 + 1e-9 do
    local v, current, armed = opts.samples(t)
    local lost, falling = ask(Audio, memo, t, v, { cells = opts.cells or 6, current = current,
      armed = armed, bec = opts.bec })
    if lost and not firstLost then firstLost = t; lostAt = v end
    if falling and not firstFalling then firstFalling = t end
    t = t + 0.5
  end
  return firstLost, firstFalling, lostAt, memo, Audio
end

local function decay(tau, current, armed)
  return function(t)
    if t < 5 then return 22.2, current, armed end
    return q(22.2 * math.exp(-(t - 5) / tau)), current, armed
  end
end

do
  local lost, falling, lostAt = run({ t1 = 60, samples = decay(20, 0, false) })
  check("unplugged: the fall is seen", falling ~= nil)
  check("unplugged: lost within 3 s of the unplug", lost ~= nil and lost <= 8.0, "lost at t=" .. tostring(lost))
  check("unplugged: lost while the pack still reads far above 2 V per cell",
    lostAt ~= nil and lostAt > 18.0, "voltage at loss " .. tostring(lostAt))
end

do
  -- 22.2 * exp(-x/120) = 21.0 at x = 6.7 s, so Low voltage (3.5 V/cell, 2 s hold) would fire at
  -- t = 13.7.
  local lost = run({ t1 = 120, samples = decay(120, 0, false) })
  check("slow unplug: lost before Low voltage could fire", lost ~= nil and lost < 13.7, "lost at t=" .. tostring(lost))
end

do
  local lost = run({ t1 = 30, samples = decay(20, nil, false) })
  check("disarmed without a current sensor: still found", lost ~= nil and lost <= 8.0, "lost at t=" .. tostring(lost))
end

do
  local lost, falling = run({ t1 = 600, samples = function(t)
    local i = math.floor(t * 2)
    return (i % 3 == 0) and 22.1 or 22.2, 0, false
  end })
  check("a pack at rest is never falling", falling == nil)
  check("a pack at rest is never lost", lost == nil)
end

do
  local lost, falling = run({ t1 = 120, samples = function(t)
    return q(21.0 + 1.0 * (1 - math.exp(-t / 30))), 0, false
  end })
  check("a pack recovering at rest is never falling", falling == nil and lost == nil)
end

do
  -- Armed, the current reads 0 the whole time. The spool-up sags 25.0 -> 23.5 V over 2 s, then
  -- the pack runs down slowly.
  local lost, falling = run({ t1 = 300, samples = function(t)
    if t < 5 then return 25.0, 0, true end
    if t < 7 then return q(25.0 - 0.75 * (t - 5)), 0, true end
    return q(23.5 - 0.01 * (t - 7)), 0, true
  end })
  check("armed with a current that never shows a load: a spool-up is not falling", falling == nil)
  check("armed with a current that never shows a load: a spool-up is not lost", lost == nil)
end

do
  -- The same spool-up with the arm state unknown (no arm telemetry): treated as armed.
  local lost, falling = run({ t1 = 300, samples = function(t)
    if t < 5 then return 25.0, 0, "unknown" end
    if t < 7 then return q(25.0 - 0.75 * (t - 5)), 0, "unknown" end
    return q(23.5 - 0.01 * (t - 7)), 0, "unknown"
  end })
  check("arm state unknown, current always 0: a spool-up is neither falling nor lost", falling == nil and lost == nil)
end

do
  -- Arm state unknown and the current always 0: the pattern cannot be told from a sag, so only
  -- the per-cell test finds the unplug (6S: 12 V).
  local lost, falling, lostAt = run({ t1 = 60, samples = decay(20, 0, "unknown") })
  check("arm state unknown, current always 0: the unplug is found by the per-cell test only",
    falling == nil and lost ~= nil and lostAt <= 12.0, "lost at " .. tostring(lostAt) .. " V")
end

do
  -- The tool's state shape: before the arm sensor answers (`armed` nil, no `armedSeen`) the arm
  -- state is unknown and a spool-up with a current that reads 0 is not a loss; once it reads
  -- disarmed, an unplug is found by the fall.
  local lostU = run({ t1 = 120, samples = function(t)
    if t < 5 then return 25.0, 0, "tool" end
    if t < 7 then return q(25.0 - 0.75 * (t - 5)), 0, "tool" end
    return q(23.5 - 0.01 * (t - 7)), 0, "tool"
  end })
  check("tool shape, arm sensor not answered yet: a spool-up sag is not lost", lostU == nil)
  local Audio = newAudio(nil)
  local memo = {}
  local lostD
  for i = 0, 40 do
    local t = i / 2
    local v = (t < 5) and 22.2 or q(22.2 * math.exp(-(t - 5) / 20))
    if ask(Audio, memo, t, v, { cells = 6, current = 0, armed = "tool", toolArmed = false }) and not lostD then lostD = t end
  end
  check("tool shape, read disarmed: the unplug is found by the fall", lostD ~= nil and lostD <= 8.0,
    "lost at t=" .. tostring(lostD))
end

do
  -- Armed, a real current sensor whose reading lags the voltage by a second.
  local lost = run({ t1 = 120, samples = function(t)
    if t < 10 then return 25.0, (t < 2) and 0 or 2.0, true end
    if t < 11 then return q(25.0 - 1.5 * (t - 10)), 0, true end
    return q(23.5 - 0.01 * (t - 11)), 40.0, true
  end })
  check("armed, current lagging by a second: a spool-up is not lost", lost == nil)
end

do
  -- Armed, a step sag that then stays flat while the current reading lags for 3 s.
  local lost, falling, _, memo = run({ t1 = 20, samples = function(t)
    if t < 2 then return 25.0, (t == 0) and 0 or 5.0, true end
    if t < 5 then return 25.0, 0, true end
    return 23.5, 0, true
  end })
  check("a step that stays flat may start a fall", falling ~= nil)
  check("a step that stays flat is never lost", lost == nil)
  check("a step that stays flat stops falling once it levels out", mpOf(memo).fallSince == nil)
end

do
  local _, _, _, memo, Audio = run({ t1 = 20, samples = decay(20, 0, false) })
  check("confirmed before the pack comes back", mpOf(memo).unplugged == true)
  local lost = ask(Audio, memo, 20.5, 25.1, { cells = 6, current = 0 })
  check("a pack plugged back in ends the loss", lost == false and mpOf(memo).unplugged == false)
end

do
  -- Armed, the current reading lags a step sag by 1.5 s and the voltage wobbles by one 0.1 V
  -- telemetry step: that is noise on a sag, not capacitors discharging.
  local lost = run({ t1 = 30, samples = function(t)
    -- The fall starts at 1.0 s; the first reading that may confirm it (armed, two seconds later)
    -- is the 0.1 V wobble at 3.0 s, with the current still idle -- so the noise margin decides.
    if t < 0.5 then return 25.0, 0, true end
    if t < 1 then return 25.0, 5.0, true end
    if t < 3 then return 23.5, 0, true end
    if t < 3.5 then return 23.4, 0, true end
    return 23.4, 40.0, true
  end })
  check("armed, a lagging current and a 0.1 V wobble on a step sag: not lost", lost == nil, "lost at t=" .. tostring(lost))
end

do
  -- The same, with the telemetry catching the sag half-way down: one reading on the way, then
  -- the settled one, then the wobble a second after the fall started.
  local lost = run({ t1 = 30, samples = function(t)
    if t < 0.5 then return 25.0, 0, true end
    if t < 1 then return 25.0, 5.0, true end
    if t < 1.5 then return 24.2, 0, true end
    if t < 3 then return 23.5, 0, true end
    if t < 3.5 then return 23.4, 0, true end
    return 23.4, 40.0, true
  end })
  check("armed, a lagging current, a sag caught half-way down and a 0.1 V wobble: not lost",
    lost == nil, "lost at t=" .. tostring(lost))
end

do
  -- The same at the slower 0.6 s pass cadence, the sag still settling when the first second ends:
  -- armed, the window is longer.
  local Audio = newAudio(nil)
  local memo = {}
  local seq = { { -1.2, 25.0, 0 }, { -0.6, 25.0, 5.0 }, { 0, 25.0, 0 }, { 0.6, 24.2, 0 }, { 1.2, 23.9, 0 }, { 1.8, 23.4, 0 }, { 2.4, 23.4, 40.0 },
    { 3.0, 23.4, 40.0 } }
  local anyLost = false
  for _, s in ipairs(seq) do
    if ask(Audio, memo, s[1], s[2], { cells = 6, current = s[3], armed = true }) then anyLost = true end
  end
  check("armed, 0.6 s cadence, a sag still settling after a second with a lagging current: not lost",
    anyLost == false)
end

do
  -- A loss confirmed disarmed with no load ever seen, ended by a load reading: that reading proves
  -- the current sensor, so an armed unplug later in the connection can use the falling pattern.
  local _, _, _, memo, Audio = run({ t1 = 8, samples = decay(20, 0, false) })
  ask(Audio, memo, 8.5, 22.0, { cells = 6, current = 30, armed = true })
  check("the load reading that ends a loss counts as the current sensor having shown a load",
    mpOf(memo).currentSeen == true)
end

do
  -- A loss confirmed, then a current that shows a load: only a pack supplies one.
  local _, _, _, memo, Audio = run({ t1 = 8, samples = decay(20, 0, false) })
  check("confirmed early in the discharge", mpOf(memo).unplugged == true, "low " .. tostring(mpOf(memo).lowV))
  local lost = ask(Audio, memo, 8.5, (mpOf(memo).lowV or 20.0) + 0.4, { cells = 6, current = 30, armed = true })
  check("a current that shows a load ends a confirmed loss", lost == false and mpOf(memo).unplugged == false)
end

do
  -- A fall starts, then the questions stop for minutes (a skipped poll, a silent flight
  -- controller) while a pack at rest drifts down. The fall is not carried across the gap.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 25.0, { cells = 6, current = 0 })
  local _, falling = ask(Audio, memo, 0.5, 24.4, { cells = 6, current = 0 })
  check("the pause case starts a fall", falling == true)
  local lost = ask(Audio, memo, 300, 23.5, { cells = 6, current = 0 })
  check("a reading after a long gap does not confirm a fall that began before it", lost == false)
end

do
  -- The dashboard's telemetry read asks after it has taken this read's arm state, so a pass
  -- that arms sees itself armed.
  local src = readFile(SUITE .. "/widgets/dashboard/runtime.lua")
  local armAt = string.find(src, "setField(\"armed\", armTaken ~= 0)", 1, true)
  local askAt = string.find(src, "state.mainPowerLost = DashboardAudio.mainPowerLost(state, audioState)", 1, true)
  check("the dashboard asks Audio.mainPowerLost after it has read the arm state",
    armAt ~= nil and askAt ~= nil and askAt > armAt)
end

do
  local lost, falling = run({ bec = -1, t1 = 30, samples = decay(20, 0, false) })
  check("no BEC: not lost and not falling", lost == nil and falling == nil)
end

do
  -- Both callers may ask in one pass (the dashboard publishes, the announcement reads): the
  -- second question on the same clock and reading changes nothing.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 22.2, { cells = 6, current = 0 })
  ask(Audio, memo, 0.5, 21.7, { cells = 6, current = 0 })
  local before = mpOf(memo).lowT
  local l1, f1 = ask(Audio, memo, 0.5, 21.7, { cells = 6, current = 0 })
  check("a second question in the same pass returns the same answer and moves nothing",
    mpOf(memo).lowT == before and l1 == mpOf(memo).lost and f1 == mpOf(memo).falling)
end

do
  local _, _, _, memo, Audio = run({ t1 = 20, samples = decay(20, 0, false) })
  Audio.resetConnectionState(memo)
  check("a connection reset clears the whole memo", memo.mainPower == nil and memo.packVoltageSeen == false)
end

-- ---------------------------------------------------------------------------
print("the announcements over an unplug")
-- ---------------------------------------------------------------------------

-- A voltage-based fuel estimate: 3.3 V/cell is 0 %, 4.2 V/cell is 100 %.
local function fuelFor(v)
  local p = (v / 6 - 3.3) / 0.9 * 100
  if p < 0 then p = 0 elseif p > 100 then p = 100 end
  return p
end

-- The pack rests at 22.2 V, is unplugged at t = 5 and decays with the capacitors; at t = 90 a
-- fresh pack goes in.
local function issueVoltage(tau)
  return function(t)
    if t < 5 then return 22.2 end
    if t >= 90 then return 25.1 end
    return q(22.2 * math.exp(-(t - 5) / tau))
  end
end

-- Audio.process every 0.25 s, the way both callers hand it their state. Returns the sound names
-- in the order they played, with the clock of each.
local function discharge(opts)
  local Audio = newAudio(6, opts.audioSource)
  local events = { main_power_lost = opts.mainPowerLost ~= false, voltage_alert = true, fuel_alerts = true,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false,
    rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armFlags = 0, armed = false, armedSeen = true, current = 0, fuelTelemetrySeen = true,
      batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  if opts.bec ~= false then owner.state.bec_voltage = 8.1 end
  local names, times = {}, {}
  local t = 0
  while t <= opts.t1 + 1e-9 do
    local v = opts.voltage(t)
    owner.state.voltage = v
    owner.state.fuel = fuelFor(v)
    if opts.becAt then owner.state.bec_voltage = opts.becAt(t) end
    if opts.currentAt then owner.state.current = opts.currentAt(t) end
    tick = math.floor(t * 100 + 0.5)
    local before = #played
    Audio.process(owner)
    for i = before + 1, #played do
      names[#names + 1] = string.match(played[i], "([^/]+)%.wav$") or played[i]
      times[#times + 1] = t
    end
    t = t + 0.25
  end
  local parts = {}
  for i = 1, #names do parts[i] = string.format("%.2f %s", times[i], names[i]) end
  return names, times, table.concat(parts, ", ")
end

local function count(names, name)
  local n = 0
  for _, x in ipairs(names) do if x == name then n = n + 1 end end
  return n
end

local ALERTS = { mainpower = true, lowvbat = true, lowbat = true }

local function first(names)
  for _, x in ipairs(names) do if ALERTS[x] then return x end end
  return nil
end

-- Fuel step callouts between the unplug (t = 5) and the first Main power lost.
local function callsBeforeLoss(names, times)
  local n = 0
  for i, x in ipairs(names) do
    if x == "mainpower" then break end
    if x == "battery" and times[i] >= 5 then n = n + 1 end
  end
  return n
end

local function unplugChecks(label, tau)
  local names, times, summary = discharge({ t1 = 95, voltage = issueVoltage(tau) })
  check(label .. ": Main power lost is the first alert", first(names) == "mainpower", summary)
  check(label .. ": no Low voltage while the pack is gone", count(names, "lowvbat") == 0, summary)
  check(label .. ": no Battery empty while the pack is gone", count(names, "lowbat") == 0, summary)
  check(label .. ": Main power lost repeats while the pack is gone", count(names, "mainpower") >= 5, summary)
  check(label .. ": the new pack is announced once", count(names, "mainpowerok") == 1, summary)
  -- The fall is flagged 2 % below the resting reading, and a voltage-shaped fuel estimate can
  -- cross a step before that: at most that one callout comes first.
  check(label .. ": at most one fuel step callout before the fall is flagged",
    callsBeforeLoss(names, times) <= 1, summary)
end

unplugChecks("unplug (20 s decay)", 20)
unplugChecks("unplug (120 s decay)", 120)

do
  local names, _, summary = discharge({ t1 = 60, voltage = issueVoltage(20), mainPowerLost = false })
  check("main power alert off: Low voltage still sounds", count(names, "lowvbat") >= 1, summary)
  check("main power alert off: no Main power lost", count(names, "mainpower") == 0, summary)
end

do
  local names, _, summary = discharge({ t1 = 60, voltage = issueVoltage(20), bec = false })
  check("no BEC: Low voltage still sounds", count(names, "lowvbat") >= 1, summary)
end

do
  local names, _, summary = discharge({ t1 = 30, voltage = function(t)
    if t < 5 then return 21.3 end
    return 20.7
  end })
  check("a low pack at rest still gets Low voltage", count(names, "lowvbat") >= 1, summary)
  check("a low pack at rest gets no Main power lost", count(names, "mainpower") == 0, summary)
end

do
  -- After a loss found by the falling pattern the BEC reading goes away while the pack is still
  -- gone: that is no pack coming back, so no recovery is announced.
  local names, _, summary = discharge({ t1 = 40, voltage = issueVoltage(20), becAt = function(t)
    -- The loss is confirmed at about 6.5 s; at 8 s the pack still reads ~19 V, far above the
    -- 12 V per-cell line, so only the latch keeps a recovery from being announced.
    if t >= 8 then return nil end
    return 8.1
  end })
  check("BEC reading lost after an unplug: no Main power back", count(names, "mainpowerok") == 0, summary)
  check("BEC reading lost after an unplug: the battery warnings stay held",
    count(names, "lowvbat") == 0 and count(names, "lowbat") == 0, summary)
end

do
  -- A pack that stays under the warning line while a fall candidate starts and is rejected again
  -- and again (0 A, then a load) still gets Low voltage once the hold is met.
  local names, _, summary = discharge({ t1 = 30, voltage = function(t)
    if t < 5 then return 22.2 end
    local phase = (t - 5) % 1.5
    if phase < 0.5 then return 20.9 elseif phase < 1.0 then return 20.3 end
    return 20.9
  end, currentAt = function(t)
    if t < 2 then return (t == 0) and 0 or 5.0 end
    local phase = (t - 5) % 1.5
    if t >= 5 and phase >= 1.0 then return 30.0 end
    return 0
  end })
  check("repeated rejected fall candidates under the line: Low voltage still sounds",
    count(names, "lowvbat") >= 1, summary)
  check("repeated rejected fall candidates under the line: no Main power lost",
    count(names, "mainpower") == 0, summary)
end

do
  -- After a reconnect the first current can still be the value kept from the last connection;
  -- the sensor then reads 0 A for good. That kept value is no load seen in this connection, so an
  -- armed sag that keeps going down is not taken for an unplug.
  local Audio = newAudio(nil)
  local memo = {}
  local seq = { { 0, 25.0, 5.0 }, { 0.5, 25.0, 0 }, { 1.0, 24.4, 0 }, { 1.5, 24.2, 0 }, { 2.0, 23.9, 0 },
    { 2.5, 23.7, 0 }, { 3.0, 23.5, 0 }, { 3.5, 23.5, 0 }, { 6.0, 23.5, 0 } }
  local anyLost = false
  for _, s in ipairs(seq) do
    if ask(Audio, memo, s[1], s[2], { cells = 6, current = s[3], armed = true }) then anyLost = true end
  end
  check("a current kept from the last connection is not a load seen in this one", anyLost == false)
end

do
  -- A refused arm reading is no disarm: with no load ever seen on the current sensor, a step sag
  -- that keeps going down for a while is not taken for an unplug.
  local Audio = newAudio(nil)
  local memo = {}
  local anyLost = false
  local seq = { { 0, 25.0 }, { 0.5, 24.4 }, { 1.0, 24.1 }, { 1.5, 23.8 }, { 2.0, 23.5 }, { 2.5, 23.3 }, { 3.0, 23.1 } }
  for _, s in ipairs(seq) do
    if ask(Audio, memo, s[1], s[2], { cells = 6, current = 0, armed = "refused" }) then anyLost = true end
  end
  check("a refused arm reading is treated as an unknown arm state, not as disarmed", anyLost == false)
end

do
  -- A per-cell loss, then the guessed cell count drops (6 -> 3) at the same voltage: the pack has
  -- not come back, so no Main power back.
  local Audio = newAudio(nil)
  local played0 = #played
  local owner = { preferences = { audio_events = { main_power_lost = true, voltage_alert = false, fuel_alerts = false,
      governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false } },
    state = { armed = false, armedSeen = true, current = 30, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local t = 0
  while t <= 30 do
    local v = (t < 3) and 22.2 or 11.8
    owner.state.voltage = v
    if t >= 15 then owner.state.batteryCellCount = 3 end
    tick = math.floor(t * 100 + 0.5)
    Audio.process(owner)
    t = t + 0.25
  end
  local lostN, backN, lateLost = 0, 0, 0
  for i = played0 + 1, #played do
    local name = string.match(played[i], "([^/]+)%.wav$")
    if name == "mainpower" then lostN = lostN + 1 elseif name == "mainpowerok" then backN = backN + 1 end
  end
  local stillLost = Audio.mainPowerLost(owner.state, owner.audioState)
  check("a per-cell loss is announced", lostN >= 1, "mainpower " .. lostN)
  check("a guessed cell count that drops after a per-cell loss announces no Main power back", backN == 0, "mainpowerok " .. backN)
  check("... and the loss stands (repeats go on, the flag stays true)", lostN >= 3 and stillLost == true,
    "mainpower " .. lostN .. ", lost " .. tostring(stillLost))
end

do
  -- A first current of 5 A, idle, then 5 A again: the second load follows an idle reading, so it
  -- proves the sensor even though it equals the first value.
  local Audio = newAudio(nil)
  local memo = {}
  ask(Audio, memo, 0, 25.0, { cells = 6, current = 5.0, armed = true })
  ask(Audio, memo, 0.5, 25.0, { cells = 6, current = 0, armed = true })
  ask(Audio, memo, 1.0, 25.0, { cells = 6, current = 5.0, armed = true })
  check("a load after an idle reading proves the current sensor even when it equals the first value",
    mpOf(memo).currentSeen == true)
end

do
  -- The dashboard's wiring of `armedTaken`, read from the source because the widget needs the
  -- whole radio around it: set true where a reading is taken into `armed` (both branches), false
  -- where an answered reading is refused, false in the seeded state and on the reconnect edge.
  local src = readFile(SUITE .. "/widgets/dashboard/runtime.lua")
  local _, taken = string.gsub(src, "state%.armedTaken = true", "")
  local _, refused = string.gsub(src, "\n    state%.armedTaken = false", "")
  local _, seeded = string.gsub(src, "armedTaken = false,", "")
  local _, reset = string.gsub(src, "self%.state%.armedTaken = false", "")
  check("the dashboard marks a taken arm reading (both branches), a refused one, the seed and the reconnect",
    taken == 2 and refused == 1 and seeded == 1 and reset == 1,
    "taken " .. taken .. ", refused " .. refused .. ", seeded " .. seeded .. ", reset " .. reset)
end

do
  -- A fall that starts disarmed and continues once the model is armed: the armed window starts
  -- with the arm, so the first spool-up reading at 0 A does not confirm it.
  local Audio = newAudio(nil)
  local memo = {}
  -- Disarmed the fall creeps by a telemetry step at a time and is not confirmed (no step more
  -- than 0.15 V below the first second's low); two seconds in, the model arms and the first armed
  -- reading, current still 0 A, sits 0.8 V lower.
  ask(Audio, memo, -0.5, 25.0, { cells = 6, current = 0, armed = false })
  ask(Audio, memo, 0, 25.0, { cells = 6, current = 5.0, armed = false })
  ask(Audio, memo, 0.5, 25.0, { cells = 6, current = 0, armed = false })
  ask(Audio, memo, 1.0, 24.4, { cells = 6, current = 0, armed = false })
  ask(Audio, memo, 1.5, 24.3, { cells = 6, current = 0, armed = false })
  ask(Audio, memo, 2.0, 24.3, { cells = 6, current = 0, armed = false })
  ask(Audio, memo, 2.5, 24.2, { cells = 6, current = 0, armed = false })
  local lost = ask(Audio, memo, 3.0, 23.5, { cells = 6, current = 0, armed = true })
  check("a fall begun disarmed is not confirmed by the first armed reading", lost == false)
end

do
  -- The first fuel reading arrives while a fall is pending (held); the fall then turns out to be
  -- a sag (a load reading) and SmartFuel reads 0 %: the empty alarm still sounds.
  local Audio = newAudio(6)
  local events = { main_power_lost = true, voltage_alert = false, fuel_alerts = true, governor_state = false,
    arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armed = false, armedSeen = true, current = 0, bec_voltage = 8.1, batteryCellCount = 6, profile = 1,
      rateProfile = 1, voltage = 22.2 }, audioState = { initialized = true } }
  local names = {}
  local t = 0
  while t <= 30 do
    local v, fuel, cur, seen
    -- The fall is flagged about 0.75 s after it starts at 3 s (2 % below 22.2 V); the first fuel
    -- reading comes after that, while the warnings are held.
    if t < 3 then v, fuel, cur, seen = 22.2, nil, 0, false
    elseif t < 4.5 then v, fuel, cur, seen = q(22.2 - (t - 3) * 0.6), (t >= 4.0) and 40 or nil, 0, t >= 4.0
    else v, fuel, cur, seen = 21.3, 0, 30, true end
    owner.state.voltage, owner.state.current = v, cur
    owner.state.fuel, owner.state.fuelTelemetrySeen = fuel, seen
    tick = math.floor(t * 100 + 0.5)
    local before = #played
    Audio.process(owner)
    for i = before + 1, #played do names[#names + 1] = string.match(played[i], "([^/]+)%.wav$") or played[i] end
    t = t + 0.25
  end
  check("a positive fuel reading taken while held keeps the empty alarm armed", count(names, "lowbat") >= 1,
    table.concat(names, ","))
end

do
  -- The same fall with the first fuel reading arriving while the warnings are held: the one-time
  -- fuel callout waits for the hold to end (the load at 4.5 s) instead of being spoken during it.
  local Audio = newAudio(6)
  local events = { main_power_lost = true, voltage_alert = false, fuel_alerts = false, initial_fuel = true,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armed = false, armedSeen = true, current = 0, bec_voltage = 8.1, batteryCellCount = 6, profile = 1,
      rateProfile = 1, voltage = 22.2 }, audioState = { initialized = true } }
  local heldAt, firstAt, calloutN = nil, nil, 0
  local t = 0
  while t <= 30 do
    local v, fuel, cur, seen
    if t < 3 then v, fuel, cur, seen = 22.2, nil, 0, false
    elseif t < 4.5 then v, fuel, cur, seen = q(22.2 - (t - 3) * 0.6), (t >= 4.0) and 40 or nil, 0, t >= 4.0
    else v, fuel, cur, seen = 21.3, 40, 30, true end
    owner.state.voltage, owner.state.current = v, cur
    owner.state.fuel, owner.state.fuelTelemetrySeen = fuel, seen
    tick = math.floor(t * 100 + 0.5)
    local before = #played
    Audio.process(owner)
    if owner.audioState.batteryWarningsHeld == true and heldAt == nil then heldAt = t end
    for i = before + 1, #played do
      if string.match(played[i], "battery%.wav$") then
        calloutN = calloutN + 1
        if firstAt == nil then firstAt = t end
      end
    end
    t = t + 0.25
  end
  check("the first fuel callout waits while the warnings are held, and is made once the hold ends",
    heldAt ~= nil and heldAt <= 4.0 and firstAt ~= nil and firstAt >= 4.5 and calloutN == 1,
    "held at " .. tostring(heldAt) .. ", callout at " .. tostring(firstAt) .. ", made " .. calloutN .. " time(s)")
end

do
  -- A per-cell loss, the pack reading above its line while a cooldown puts the return off by a
  -- pass, then back below it with the guessed count dropped to 3: the line of the episode still
  -- decides, so no Main power back at 11.8 V.
  local Audio = newAudio(nil)
  local played0 = #played
  local owner = { preferences = { audio_events = { main_power_lost = true, voltage_alert = false, fuel_alerts = false,
      governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false } },
    state = { armed = false, armedSeen = true, current = 30, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local t = 0
  while t <= 30 do
    local v = (t < 3) and 22.2 or 11.8
    if t >= 15.25 then owner.state.batteryCellCount = 3 end
    tick = math.floor(t * 100 + 0.5)
    if t >= 15 and t < 15.25 then
      v = 12.2
      -- Another announcement has just been made: the return is refused by the cooldown for this
      -- pass only.
      owner.audioState.nextAllowedAt = t + 0.1
    end
    owner.state.voltage = v
    Audio.process(owner)
    t = t + 0.25
  end
  local lostN, backN = 0, 0
  for i = played0 + 1, #played do
    if string.match(played[i], "mainpowerok%.wav$") then backN = backN + 1
    elseif string.match(played[i], "mainpower%.wav$") then lostN = lostN + 1 end
  end
  check("a return put off by the cooldown keeps the episode's line: no Main power back below it",
    lostN >= 1 and backN == 0, "mainpower " .. lostN .. ", mainpowerok " .. backN)
end

-- A per-cell loss announced on 6S, then Main Power Lost switched off and a 3S pack fitted while the
-- backup keeps the model connected: the old episode's 12 V line must not call the 3S pack lost at
-- 11.8 V under load. The dashboard asks on every read with the same audio state, whatever the switch
-- says, and either of the two can come first; only one reading is above the line.
for _, dashboardFirst in ipairs({ false, true }) do
  local Audio = newAudio(nil)
  local events = { main_power_lost = true, voltage_alert = false, fuel_alerts = false, governor_state = false,
    arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armed = false, armedSeen = true, current = 0, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local lostN, falseLost = 0, false
  local t = 0
  while t <= 30 do
    local v, cur = 22.2, 0
    if t >= 3 then v = 11.8 end
    if t >= 10 then
      events.main_power_lost = t >= 20
      owner.state.batteryCellCount, cur = 3, 20
      if t < 10.25 then v, cur = 12.6, 0 end
    end
    owner.state.voltage, owner.state.current = v, cur
    tick = math.floor(t * 100 + 0.5)
    local before = #played
    if dashboardFirst then Audio.mainPowerLost(owner.state, owner.audioState) end
    Audio.process(owner)
    local lost = Audio.mainPowerLost(owner.state, owner.audioState)
    if t >= 10.25 and lost then falseLost = true end
    for i = before + 1, #played do
      if t < 10 and string.match(played[i], "mainpower%.wav$") then lostN = lostN + 1 end
    end
    t = t + 0.25
  end
  check("switched off after an announced loss, the old return line does not call a smaller pack lost"
    .. (dashboardFirst and " (dashboard first)" or " (audio first)"),
    lostN >= 1 and not falseLost and mpOf(owner.audioState).returnLine == nil,
    "mainpower " .. lostN .. ", called lost " .. tostring(falseLost)
      .. ", return line " .. tostring(mpOf(owner.audioState).returnLine))
end

do
  -- Switched off and on again while the pack stays away, Repeat at once: switched on, the loss is
  -- announced afresh and at once, neither the spent count nor the interval holding it back.
  local Audio = newAudio(nil)
  local events = { main_power_lost = true, voltage_repeat = 1, voltage_alert = false, fuel_alerts = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armed = false, armedSeen = true, current = 0, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local firstN, againN = 0, 0
  local t = 0
  while t <= 20 do
    events.main_power_lost = not (t >= 5 and t < 6)
    owner.state.voltage = (t < 3) and 22.2 or 11.8
    tick = math.floor(t * 100 + 0.5)
    local before = #played
    Audio.process(owner)
    for i = before + 1, #played do
      if string.match(played[i], "mainpower%.wav$") then
        if t < 5 then firstN = firstN + 1 elseif t < 8 then againN = againN + 1 end
      end
    end
    t = t + 0.25
  end
  check("switched on again while the pack is away, the loss is announced afresh", firstN == 1 and againN == 1,
    "before " .. firstN .. ", after " .. againN)
end

do
  -- Repeat set to once: a loss is announced, Main Power Lost is switched off and on again while the
  -- pack is away, the pack comes back, and it is lost a second time. The first loss must not have
  -- used up the second one's announcement.
  local Audio = newAudio(nil)
  local events = { main_power_lost = true, voltage_repeat = 1, voltage_alert = false, fuel_alerts = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armed = false, armedSeen = true, current = 0, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local firstN, secondN = 0, 0
  local t = 0
  while t <= 60 do
    local v = 22.2
    if (t >= 3 and t < 20) or t >= 30 then v = 11.8 end
    -- Switched off for a while inside the first loss, with the pack back only once it is on again.
    events.main_power_lost = not (t >= 8 and t < 19.75)
    owner.state.voltage = v
    tick = math.floor(t * 100 + 0.5)
    local before = #played
    Audio.process(owner)
    for i = before + 1, #played do
      if string.match(played[i], "mainpower%.wav$") then
        if t < 8 then firstN = firstN + 1 elseif t >= 30 then secondN = secondN + 1 end
      end
    end
    t = t + 0.25
  end
  check("switched off and on during a loss, with Repeat at once, the next loss is announced",
    firstN == 1 and secondN == 1, "first loss " .. firstN .. ", second loss " .. secondN)
end

do
  -- A return put off by the cooldown keeps the 6S line; the guessed count then drops to 3 and the
  -- reading falls under the 3S line too, then rises a little above it, with a load on the current
  -- sensor. The return still waits for the episode's highest line, so no Main power back at 6.2 V.
  local Audio = newAudio(nil)
  local played0 = #played
  local owner = { preferences = { audio_events = { main_power_lost = true, voltage_alert = false, fuel_alerts = false,
      governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false } },
    state = { armed = false, armedSeen = true, current = 30, bec_voltage = 8.1, batteryCellCount = 6, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local t = 0
  while t <= 30 do
    local v = (t < 3) and 22.2 or 11.8
    if t >= 15.25 then owner.state.batteryCellCount = 3 end
    if t >= 16 then v = 5.8 end
    if t >= 17 then v = 6.2 end
    tick = math.floor(t * 100 + 0.5)
    if t >= 15 and t < 15.25 then
      v = 12.2
      owner.audioState.nextAllowedAt = t + 0.1
    end
    owner.state.voltage = v
    Audio.process(owner)
    t = t + 0.25
  end
  local lostN, backN = 0, 0
  for i = played0 + 1, #played do
    if string.match(played[i], "mainpowerok%.wav$") then backN = backN + 1
    elseif string.match(played[i], "mainpower%.wav$") then lostN = lostN + 1 end
  end
  check("a return put off by the cooldown keeps the episode's highest line when a lower one follows",
    lostN >= 1 and backN == 0, "mainpower " .. lostN .. ", mainpowerok " .. backN)
end

-- ---------------------------------------------------------------------------
print("can-fail")
-- ---------------------------------------------------------------------------

do
  local source = readFile(AUDIO_PATH)
  local n1, n2, n3
  local stripped
  stripped, n1 = string.gsub(source, "    elseif mp%.unplugged then\n      lost, reason = true, \"falling at idle current\"\n", "", 1)
  stripped, n2 = string.gsub(stripped, "elseif mp%.cellPackSeen and voltage <= cells %* MAIN_POWER%.CELL_VOLTS then",
    "elseif false then", 1)
  stripped, n3 = string.gsub(stripped, "      falling = mp%.fallSince ~= nil\n", "", 1)
  check("the new detection could be located in Audio.mainPowerLost", n1 == 1 and n2 == 1 and n3 == 1)
  local names, _, summary = discharge({ t1 = 95, voltage = issueVoltage(20), audioSource = stripped })
  check("without it the unplug announces a battery warning first (this check can go red)",
    first(names) == "lowvbat" or first(names) == "lowbat", summary)
end

do
  local source = readFile(AUDIO_PATH)
  local stripped, n = string.gsub(source, "local function batteryWarningsHeld%(events, memo%)\n",
    "local function batteryWarningsHeld(events, memo)\n  do return false end\n", 1)
  check("the hold-back could be located in lib/audio.lua", n == 1)
  local names, _, summary = discharge({ t1 = 95, voltage = issueVoltage(20), audioSource = stripped })
  check("without it a battery warning sounds while the pack is gone (this check can go red)",
    count(names, "lowvbat") > 0 or count(names, "lowbat") > 0, summary)
end

io.open = realOpen
io.close = realClose

print("")
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
