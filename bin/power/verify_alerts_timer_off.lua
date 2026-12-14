-- Behaviour check for Setup > Power > Alerts against what the radio actually announces.
--
-- Run it from the repository root:
--     lua5.3 bin/power/verify_alerts_timer_off.lua
--
-- 1. The flight timer. lib/audio.lua reads a model file without `flighttime` as 0 and announces
--    nothing. The page used to show 5:00 for such a file, and saving the page untouched then
--    switched on a 5:00 callout the pilot had never set. The page must show Off, keep 0 on an
--    untouched save, and still show and keep a stored time.
-- 2. The receiver voltage alert. With the alert type set to RX and no value stored, the radio
--    must judge against the 7.5 V the page shows and saves, not 7.4 V.
--
-- Both are driven through the real modules: the page's own build, getter, display and onSave,
-- and Audio.process over armed passes. The last section loads altered copies of both modules
-- (the old 300 s fallback, the old 7.4 V fallback) and requires each to turn a check red, so a
-- green run cannot be a check that never looked.
-- No string method calls: the suite's radio check refuses them in files under bin/ as well.

local SUITE = "src/rfsuite"
local PAGE_PATH = SUITE .. "/app/pages/setup/power/alerts/page.lua"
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

-- Replace exactly `count` occurrences of a plain string, or fail loudly: a mutation that matches
-- nothing would make its control pass for the wrong reason.
local function mutate(src, old, new, count)
  local out, n = "", 0
  local pos = 1
  while true do
    local s, e = string.find(src, old, pos, true)
    if not s then break end
    out = out .. string.sub(src, pos, s - 1) .. new
    pos = e + 1
    n = n + 1
  end
  out = out .. string.sub(src, pos)
  assert(n == count, "mutation expected " .. count .. " of '" .. old .. "', found " .. n)
  return out
end

-- ---------------------------------------------------------------------------
-- The page
-- ---------------------------------------------------------------------------

-- Opens the page once over the given battery preferences and returns what the Timer row shows,
-- the value it holds, and the flighttime an untouched Save stores.
-- `reuse` hands in a module already opened and closed, as app/pages/init.lua keeps it.
local function openPage(battery, pageSource, reuse)
  rfsuite = { session = { modelPreferences = { battery = battery } }, palette = {} }
  rfsuite.paths = dofile(SUITE .. "/lib/paths.lua")
  local saved
  local rows = {}
  -- The page's close hook runs the real settings/common.lua resetPageState, as in the tool.
  local realCommon = assert(loadfile(SUITE .. "/app/pages/settings/common.lua"))()
  local controls = {
    STATIC_SECTION_H = 20,
    appendStaticSectionHeader = function() end,
    appendNumberField = function(_, _, _, _, label, opts)
      rows[label] = opts
      return 30
    end,
    appendComboSelect = function() return 30 end
  }
  local modules = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function(_, _, fallback) return fallback end end,
      resetPageState = realCommon.resetPageState
    },
    ["ui/controls.lua"] = controls,
    ["app/pages/setup/power/model_preferences.lua"] = {
      save = function(session)
        saved = {}
        for k, v in pairs(session.modelPreferences.battery) do saved[k] = v end
        return true
      end
    },
    ["lib/log.lua"] = { emit = function() end }
  }
  loadScript = function(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    local mod = modules[relative]
    assert(mod, "unexpected module: " .. tostring(path))
    return function() return mod end
  end
  local page = reuse
  if page then
    -- the same module, opened again
  elseif pageSource then
    page = assert(load(pageSource, "@" .. PAGE_PATH))()
  else
    page = assert(loadfile(PAGE_PATH))()
  end
  page.build({ children = {}, x = 0, y = 0, w = 480, i18n = nil })
  local timer = assert(rows["Timer"], "no Timer row was built")
  local value = timer.get()
  local shown = timer.display(value)
  page.onSave({})
  page.onClose()
  return shown, value, saved and saved.flighttime, page
end

local function pageChecks(pageSource)
  local bad = 0
  local function c(label, ok, detail)
    if pageSource then
      if not ok then bad = bad + 1 end
    else
      check(label, ok, detail)
    end
  end
  local shown, value, stored = openPage({}, pageSource)
  c("no flighttime stored: the Timer row shows OFF", shown == "OFF", "shown " .. tostring(shown))
  c("no flighttime stored: the Timer row holds 0", value == 0, "holds " .. tostring(value))
  c("no flighttime stored: an untouched save stores 0, no callout", stored == 0, "stored " .. tostring(stored))

  shown, value, stored = openPage({ flighttime = 300 }, pageSource)
  c("flighttime 300 stored: the Timer row shows 5:00", shown == "5:00", "shown " .. tostring(shown))
  c("flighttime 300 stored: an untouched save keeps 300", stored == 300, "stored " .. tostring(stored))

  shown, value, stored = openPage({ flighttime = 0 }, pageSource)
  c("flighttime 0 stored: the Timer row shows OFF", shown == "OFF", "shown " .. tostring(shown))
  c("flighttime 0 stored: an untouched save keeps 0", stored == 0, "stored " .. tostring(stored))

  shown = openPage({ flighttime = 75 }, pageSource)
  c("flighttime 75 stored: the Timer row shows 1:15", shown == "1:15", "shown " .. tostring(shown))
  return bad
end

print("Setup > Power > Alerts: the flight timer")
pageChecks(nil)

-- ---------------------------------------------------------------------------
-- The receiver voltage alert
-- ---------------------------------------------------------------------------

local tick = 0
local played = {}

getTime = function() return tick end
playFile = function(path) played[#played + 1] = path end
playNumber = function() end
playHaptic = function() end
getValue = function() return 0 end
getGeneralSettings = function() return { language = "en" } end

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

local function newAudio(battery, audioSource)
  tick = 0
  played = {}
  _G.__rfsuiteLastLowVoltageAt = nil
  local cache = {}
  rfsuite = { session = { modelPreferences = { battery = battery } } }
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

-- Twenty armed passes, a quarter of a second apart, at a steady receiver voltage. True when the
-- receiver voltage alert was spoken.
local function rxAlertSpoken(battery, volts, audioSource)
  local Audio = newAudio(battery, audioSource)
  local events = { voltage_alert = false, fuel_alerts = false, main_power_lost = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false,
    rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armFlags = 1, armed = true, armedSeen = true, current = 0, bec_voltage = volts,
      profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local t = 0
  for _ = 1, 20 do
    tick = math.floor(t * 100 + 0.5)
    Audio.process(owner)
    t = t + 0.25
  end
  for _, p in ipairs(played) do
    if string.find(p, "rxvolt.wav", 1, true) then return true end
  end
  return false
end

local function rxChecks(audioSource)
  local bad = 0
  local function c(label, ok)
    if audioSource then
      if not ok then bad = bad + 1 end
    else
      check(label, ok)
    end
  end
  c("RX alert, no value stored, 7.45 V: spoken (judged against 7.5 V)",
    rxAlertSpoken({ alert_type = 2 }, 7.45, audioSource) == true)
  c("RX alert, no value stored, 7.6 V: silent",
    rxAlertSpoken({ alert_type = 2 }, 7.6, audioSource) == false)
  c("RX alert, 7.5 V stored, 7.45 V: spoken",
    rxAlertSpoken({ alert_type = 2, rxalertvalue = 75 }, 7.45, audioSource) == true)
  c("RX alert, 7.4 V stored, 7.45 V: silent (a stored value still wins)",
    rxAlertSpoken({ alert_type = 2, rxalertvalue = 74 }, 7.45, audioSource) == false)
  c("alert type OFF, 7.0 V: silent",
    rxAlertSpoken({ alert_type = 0 }, 7.0, audioSource) == false)
  return bad
end

print("the receiver voltage alert")
rxChecks(nil)

-- One armed flight of `seconds`, then disarmed, then a second flight of the same length, in one
-- of the two state shapes Audio.process is handed: "dashboard" carries the flight record
-- (widgets/dashboard/runtime.lua sets `state.flight` and `flightSeconds`), "tool" carries neither
-- (ui/home.lua hands its telemetry table), so the module keeps its own clock from getTime().
-- Returns how many times "Timer elapsed" was said in the first flight and in the second.
local function timerCallouts(battery, seconds, audioSource, shape)
  local Audio = newAudio(battery, audioSource)
  local events = { voltage_alert = false, fuel_alerts = false, main_power_lost = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false,
    rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armFlags = 1, armed = true, armedSeen = true, current = 0, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local record = shape == "dashboard" and { armed = false, seconds = 0 } or nil
  owner.state.flight = record
  local t = 0
  local function fly()
    local before = #played
    owner.state.armFlags, owner.state.armed = 1, true
    for s = 0, seconds do
      if record then
        record.armed, record.seconds = true, s
        owner.state.flightSeconds = s
      end
      tick = math.floor(t * 100 + 0.5)
      Audio.process(owner)
      t = t + 1
    end
    local n = 0
    for i = before + 1, #played do
      if string.find(played[i], "elapsed.wav", 1, true) then n = n + 1 end
    end
    owner.state.armFlags, owner.state.armed = 0, false
    if record then record.armed, record.lastSeconds = false, record.seconds end
    for _ = 1, 5 do
      tick = math.floor(t * 100 + 0.5)
      Audio.process(owner)
      t = t + 1
    end
    return n
  end
  local first = fly()
  local second = fly()
  return first, second
end

local function timerAudioChecks(audioSource)
  local bad = 0
  local function c(label, ok, detail)
    if audioSource then
      if not ok then bad = bad + 1 end
    else
      check(label, ok, detail)
    end
  end
  for _, shape in ipairs({ "dashboard", "tool" }) do
    local a, b = timerCallouts({}, 400, audioSource, shape)
    c(shape .. ": no flighttime stored, two 400 s flights: no timer callout", a == 0 and b == 0, a .. " and " .. b)
    a, b = timerCallouts({ flighttime = 0 }, 400, audioSource, shape)
    c(shape .. ": flighttime 0 stored, two 400 s flights: no timer callout", a == 0 and b == 0, a .. " and " .. b)
    a, b = timerCallouts({ flighttime = 300 }, 400, audioSource, shape)
    c(shape .. ": flighttime 300 stored: one callout in each of two 400 s flights", a == 1 and b == 1, a .. " and " .. b)
    a, b = timerCallouts({ flighttime = 300 }, 250, audioSource, shape)
    c(shape .. ": flighttime 300 stored, two 250 s flights: no callout", a == 0 and b == 0, a .. " and " .. b)
  end
  return bad
end

print("the flight timer callout")
timerAudioChecks(nil)

-- The page is a module that survives being left (app/pages/init.lua keeps it): a second visit
-- after onClose has to build and read again.
do
  local _, _, _, kept = openPage({ flighttime = 120 })
  local shown = openPage({}, nil, kept)
  check("a page closed after 2:00 reopens over a model without a timer as OFF", shown == "OFF",
    "shown " .. tostring(shown))
end

-- ---------------------------------------------------------------------------
print("controls: the old behaviour must turn these checks red")
-- ---------------------------------------------------------------------------

do
  local src = readFile(PAGE_PATH)
  -- The page as it was: a missing flighttime read, kept and saved as 300 s, shown as a time.
  local old = mutate(src, "ALERT_TIMER_MAX, ALERT_TIMER_OFF)", "ALERT_TIMER_MAX, 300)", 3)
  old = mutate(old, "display = formatTimer,", "display = formatSeconds,", 1)
  local bad = pageChecks(old)
  check("the page with the 300 s fallback fails the timer checks", bad >= 3, bad .. " check(s) failed")
end

do
  local src = readFile(AUDIO_PATH)
  local old = mutate(src, "batteryPrefs.rxalertvalue, 7.5)", "batteryPrefs.rxalertvalue, 7.4)", 1)
  local bad = rxChecks(old)
  check("lib/audio.lua with the 7.4 V fallback fails the receiver check", bad == 1, bad .. " check(s) failed")
end

do
  -- A runtime that took a missing timer as 5:00 would make the page's OFF a lie the other way.
  local src = readFile(AUDIO_PATH)
  local old = mutate(src, "batteryPrefs.flighttime) or 0", "batteryPrefs.flighttime) or 300", 1)
  local bad = timerAudioChecks(old)
  check("lib/audio.lua with a 300 s timer fallback fails the callout check in both shapes", bad == 2, bad .. " check(s) failed")
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
