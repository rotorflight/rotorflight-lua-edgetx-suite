-- Behaviour check for Setup > Power > Alerts against what the radio actually announces.
--
-- Run it from the repository root:
--     lua5.3 bin/power/verify_alerts_timer_off.lua
--
-- 1. The flight timer. lib/audio.lua reads a model file without `flighttime` as 0 and announces
--    nothing. The page used to show 5:00 for such a file, and saving the page untouched then
--    switched on a 5:00 callout the pilot had never set. The page must show Off, keep the timer absent on an
--    untouched save, and still show and keep a stored time.
-- 2. The receiver voltage alert. With the alert type set to RX and no value stored, the radio
--    must judge against the 7.5 V the page shows and saves, not 7.4 V.
--
-- 3. The flight controller's id, which the stored settings hang on, can come after the page was
--    opened and changed. A save must then keep every stored value the pilot did not change, and must
--    not put one flight controller's changes into another one's file.
--
-- All are driven through the real modules: the page's own build, getter, display and onSave,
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
  rfsuite = { session = { mcu_id = "A1", modelPreferences = { battery = battery } }, palette = {} }
  rfsuite.paths = dofile(SUITE .. "/lib/paths.lua")
  local saved, attempts = battery, 0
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
      resetPageState = realCommon.resetPageState,
      modelTarget = realCommon.modelTarget
    },
    ["lib/settings_core/model_target.lua"] = dofile(SUITE .. "/lib/settings_core/model_target.lua"),
    ["ui/controls.lua"] = controls,
    ["lib/settings_core/model_page_changes.lua"] = {
      capture = function(session) return { id = session.mcu_id } end,
      link = function() return {} end,
      save = function(_, _, changes)
        attempts = attempts + #changes
        return true
      end
    },
    ["lib/log.lua"] = { emit = function() end }
  }
  modules["lib/settings_core/model_page_target.lua"] = modules["lib/settings_core/model_page_changes.lua"]
  loadScript = function(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    local mod = modules[relative]
    assert(mod, "unexpected module: " .. tostring(path))
    return function() return mod end
  end
  assert(loadfile(SUITE .. "/lib/require.lua"))() -- the real module loader, over the stand-in above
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
  return shown, value, saved.flighttime, page, attempts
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
  local shown, value, stored, _, attempts = openPage({}, pageSource)
  c("no flighttime stored: the Timer row shows OFF", shown == "OFF", "shown " .. tostring(shown))
  c("no flighttime stored: the Timer row holds 0", value == 0, "holds " .. tostring(value))
  c("no flighttime stored: untouched Save leaves the timer absent and writes no scalar", stored == nil and attempts == 0, "stored " .. tostring(stored))

  shown, value, stored = openPage({ flighttime = 300 }, pageSource)
  c("flighttime 300 stored: the Timer row shows 5:00", shown == "5:00", "shown " .. tostring(shown))
  c("flighttime 300 stored: an untouched save keeps 300", stored == 300, "stored " .. tostring(stored))

  shown, value, stored = openPage({ flighttime = 0 }, pageSource)
  c("flighttime 0 stored: the Timer row shows OFF", shown == "OFF", "shown " .. tostring(shown))
  c("flighttime 0 stored: an untouched save keeps 0", stored == 0, "stored " .. tostring(stored))

  shown, value, stored = openPage({ flighttime = 75 }, pageSource)
  c("flighttime 75 stored: the Timer row shows 1:15", shown == "1:15", "shown " .. tostring(shown))
  c("flighttime 75 stored: an untouched save keeps 75", stored == 75, "stored " .. tostring(stored))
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
-- `from`: the voltage of twenty passes before those.
local function rxAlertSpoken(battery, volts, audioSource, from)
  local Audio = newAudio(battery, audioSource)
  local events = { voltage_alert = false, fuel_alerts = false, main_power_lost = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false,
    rate_profile = false }
  local owner = { preferences = { audio_events = events },
    state = { armFlags = 1, armed = true, armedSeen = true, current = 0, bec_voltage = volts,
      profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local t = 0
  for pass = 1, from and 40 or 20 do
    owner.state.bec_voltage = (from and pass <= 20) and from or volts
    tick = math.floor(t * 100 + 0.5)
    Audio.process(owner)
    t = t + 0.25
  end
  for _, p in ipairs(played) do
    if string.find(p, "rxvolt.wav", 1, true) then return true end
  end
  return false
end

-- The same after 700 rounds of `high`, all above the level, then `n` passes of `last` in turn. The radio
-- calculates in single precision, so each reading is taken as the radio holds it.
local function single(v) return (string.unpack("<f", string.pack("<f", v))) end
local function rxAfterLong(battery, high, last, n, audioSource)
  local Audio = newAudio(battery, audioSource)
  local owner = { preferences = { audio_events = { voltage_alert = false, fuel_alerts = false, main_power_lost = false,
    governor_state = false, arming_flags = false, model_announcement = false, pid_profile = false, rate_profile = false } },
    state = { armFlags = 1, armed = true, armedSeen = true, current = 0, profile = 1, rateProfile = 1 },
    audioState = { initialized = true } }
  local pass = 0
  local function feed(v)
    owner.state.bec_voltage = single(v)
    tick = pass * 25
    pass = pass + 1
    Audio.process(owner)
  end
  for _ = 1, 700 do for i = 1, #high do feed(high[i]) end end
  for i = 1, n do feed(last[(i - 1) % #last + 1]) end
  for _, p in ipairs(played) do
    if string.find(p, "rxvolt.wav", 1, true) then return true end
  end
  return false
end

local function rxChecks(audioSource)
  local bad = 0
  local function c(label, ok, detail)
    if audioSource then
      if not ok then bad = bad + 1 end
    else
      check(label, ok, detail)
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
  local wrong = {}
  for centi = 751, 840 do
    if rxAlertSpoken({ alert_type = 2 }, 7.5, audioSource, centi / 100) then wrong[#wrong + 1] = centi / 100 end
  end
  c("RX alert, down to exactly 7.50 V from 7.51 to 8.40 V: silent", #wrong == 0, "spoken after " .. #wrong .. " of 90")
  -- A long flight: rounding must not add up, either way.
  local function long(high, last, n) return rxAfterLong({ alert_type = 2, rxalertvalue = 75 }, high, last, n, audioSource) end
  c("RX alert, 2800 readings above, then exactly 7.50 V: silent", long({ 7.53, 7.52, 7.53, 7.54 }, { 7.5 }, 50) == false)
  c("RX alert, 2800 readings above, then 7.498 V on average: spoken", long({ 7.57, 7.56, 7.57, 7.51 }, { 7.5, 7.5, 7.5, 7.5, 7.49 }, 50) == true)
  c("RX alert, from 7.70 V down to 7.49 V: spoken", rxAlertSpoken({ alert_type = 2 }, 7.49, audioSource, 7.7) == true)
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
-- The flight controller's id comes late
-- ---------------------------------------------------------------------------

-- The page, open and driven step by step. `session` is the suite's session as tasks/msp/runtime.lua
-- keeps it: mcu_id and modelPreferences are nil until the id was read, and a fresh table of settings
-- is put in place when it was.
local function drivePage(pageSource)
  local d = { rows = {}, files = {}, saves = {}, reports = {}, rebuilds = 0, session = {}, link = {} }
  rfsuite = { session = d.session, palette = {} }
  rfsuite.paths = dofile(SUITE .. "/lib/paths.lua")
  local realCommon = assert(loadfile(SUITE .. "/app/pages/settings/common.lua"))()
  local modules = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function(_, _, fallback) return fallback end end,
      resetPageState = realCommon.resetPageState,
      saveFailureReason = realCommon.saveFailureReason,
      modelTarget = realCommon.modelTarget
    },
    ["lib/settings_core/model_target.lua"] = dofile(SUITE .. "/lib/settings_core/model_target.lua"),
    ["ui/controls.lua"] = {
      STATIC_SECTION_H = 20,
      appendStaticSectionHeader = function() end,
      appendNumberField = function(_, _, _, _, label, opts)
        -- `set` is a click of the wheel and the end of the edit; `click` leaves the editor open.
        d.rows[label] = { get = opts.get, display = opts.display, click = opts.set, close = opts.edited,
          set = function(v) opts.set(v) if opts.edited then opts.edited(v) end end }
        return 30
      end,
      appendComboSelect = function(_, _, _, _, label, _, value, set)
        d.rows[label] = { get = function() return value end, set = function(v) value = v; set(v) end }
        return 30
      end
    },
    -- An independent card file and the accepted scalar baseline, as ModelPageChanges uses them.
    ["lib/settings_core/model_page_changes.lua"] = {
      link = function() return d.link end,
      capture = function(session)
        if not session.mcu_id or not session.modelPreferences or session.modelPreferences.loadError then return nil end
        local baseline = {}
        for k, v in pairs(session.modelPreferences.battery) do baseline[k] = v end
        return { id = session.mcu_id, baseline = baseline }
      end,
      save = function(session, edit, changes)
        if not edit then return false, "unread" end
        if edit.id ~= session.mcu_id then return false, "model_changed" end
        local file = {}
        for k, v in pairs(d.files[edit.id]) do file[k] = v end
        for _, change in ipairs(changes) do
          if file[change.key] ~= edit.baseline[change.key] then return false, "model_changed" end
          file[change.key] = change.value
        end
        if #changes == 0 then return true, "unchanged" end
        d.saves[#d.saves + 1] = { board = session.mcu_id, file = file }
        if d.failWrites then return false, "io" end
        d.files[edit.id] = file
        if d.stopAfterWrite then
          d.stopAfterWrite = nil
          session.modelPreferences.loadError = "write pending"
          error("CPU limit (simulated)")
        end
        session.modelPreferences = { battery = file }
        return true
      end
    }
  }
  modules["lib/settings_core/model_page_target.lua"] = modules["lib/settings_core/model_page_changes.lua"]
  loadScript = function(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    local mod = modules[relative]
    assert(mod, "unexpected module: " .. tostring(path))
    return function() return mod end
  end
  assert(loadfile(SUITE .. "/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = pageSource and assert(load(pageSource, "@" .. PAGE_PATH))() or assert(loadfile(PAGE_PATH))()
  local ctx = { requestRebuild = function() d.rebuilds = d.rebuilds + 1 end }
  getVersion = function() return "2.12.6", "stub", 2, 12, 6 end
  function d.build()
    page.build({ children = {}, x = 0, y = 0, w = 480, i18n = nil, requestRebuild = ctx.requestRebuild })
  end
  function d.pass()
    local before = d.rebuilds
    page.wakeup(ctx)
    if d.rebuilds > before then d.build() end
  end
  -- A pass whose drawing has not happened yet: the controls on screen are still the ones before.
  function d.wake() page.wakeup(ctx) end
  function d.identify(id, battery)
    d.session.mcu_id = id
    d.session.modelPreferences = { battery = battery, dashboard = {} }
    if not d.files[id] then d.files[id] = battery end
  end
  function d.linkLost()
    d.session.mcu_id = nil
    d.session.modelPreferences = nil
    d.link = {}
  end
  function d.save()
    d.last = nil
    local n = #d.saves
    d.answer = page.onSave({ reportSave = function(outcome) d.last = outcome end })
    return #d.saves > n and d.saves[#d.saves] or nil
  end
  assert(loadfile("bin/settings_core/page_host.lua"))()(page)
  d.dirty = page.hasUnsavedChanges
  d.close = page.onClose
  d.reload = page.onReload
  d.common = modules["app/pages/settings/common.lua"]
  return d
end

local function lateIdChecks(pageSource)
  local bad = 0
  local function c(label, ok, detail)
    if pageSource then
      if not ok then bad = bad + 1 end
    else
      check(label, ok, detail)
    end
  end
  local function stored(s, key) return s and s.file[key] end

  for _, seconds in ipairs({ 300, 120 }) do
    for _, seen in ipairs({ true, false }) do
      local d = drivePage(pageSource)
      d.build()
      d.pass()
      d.rows["Alert Type"].set(1)
      d.pass()
      d.identify("A", { flighttime = seconds, alert_type = 0, becalertvalue = 70, rxalertvalue = 80 })
      if seen then d.pass() end
      local how = "id late, " .. seconds .. " s stored, " .. (seen and "the page saw it" or "Save came first") .. ": "
      if seen then
        c(how .. "the Timer row shows the stored time", d.rows["Timer"].get() == seconds, d.rows["Timer"].get())
        c(how .. "the changed Alert Type stays", d.rows["Alert Type"].get() == 1, d.rows["Alert Type"].get())
        c(how .. "the change still counts as unsaved", d.dirty() == true)
      end
      local s = d.save()
      c(how .. "a save keeps the stored time", stored(s, "flighttime") == seconds, stored(s, "flighttime"))
      c(how .. "a save keeps the stored voltages",
        stored(s, "becalertvalue") == 70 and stored(s, "rxalertvalue") == 80,
        tostring(stored(s, "becalertvalue")) .. " and " .. tostring(stored(s, "rxalertvalue")))
      c(how .. "a save writes the changed Alert Type", stored(s, "alert_type") == 1, stored(s, "alert_type"))
    end
  end

  -- Setup > Power > Preferences, opened before the id is there, leaves an empty table in the session.
  for _, seen in ipairs({ true, false }) do
    local d = drivePage(pageSource)
    d.session.modelPreferences = { battery = {} }
    d.build()
    d.pass()
    d.rows["Alert Type"].set(1)
    local before = d.rebuilds
    d.pass()
    d.pass()
    c("after Preferences, id late: the page is not drawn again for nothing", d.rebuilds == before, d.rebuilds - before)
    d.identify("A", { flighttime = 300, alert_type = 0, rxalertvalue = 80 })
    if seen then d.pass() end
    local s = d.save()
    c("after Preferences, id late" .. (seen and "" or ", Save came first") .. ": a save keeps what is stored",
      stored(s, "flighttime") == 300 and stored(s, "rxalertvalue") == 80 and stored(s, "alert_type") == 1,
      tostring(stored(s, "flighttime")) .. " and " .. tostring(stored(s, "rxalertvalue")))
  end

  do
    local d = drivePage(pageSource)
    d.build()
    d.rows["Timer"].set(200)
    d.identify("A", { flighttime = 300, alert_type = 2 })
    d.pass()
    local s = d.save()
    c("id late, the Timer itself changed: the change is saved", stored(s, "flighttime") == 200, stored(s, "flighttime"))
    c("id late, the Timer itself changed: the stored Alert Type is kept", stored(s, "alert_type") == 2, stored(s, "alert_type"))
  end

  do
    local d = drivePage(pageSource)
    d.build()
    d.rows["Alert Type"].set(1)
    c("no id yet: a save writes nothing and says so", d.save() == nil and d.last ~= nil and d.last.ok ~= true)
    d.session.mcu_id = "A"
    d.pass()
    c("id there, its settings not: a save writes nothing and says so", d.save() == nil and d.last ~= nil and d.last.ok ~= true)
    c("id there, its settings not: no empty settings are put in their place", d.session.modelPreferences == nil)
    d.identify("A", { flighttime = 300, alert_type = 0, rxalertvalue = 80 })
    local s = d.save()
    c("the settings there as well: the next save keeps them and writes the change",
      stored(s, "flighttime") == 300 and stored(s, "rxalertvalue") == 80 and stored(s, "alert_type") == 1,
      tostring(stored(s, "flighttime")) .. " and " .. tostring(stored(s, "rxalertvalue")))
  end

  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.build()
    d.rows["Alert Type"].set(1)
    d.linkLost()
    d.pass()
    c("link away with a change: the rows stay", d.rows["Timer"].get() == 300 and d.dirty() == true, d.rows["Timer"].get())
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.pass()
    local s = d.save()
    c("the same one back: the change and the stored time are saved",
      stored(s, "alert_type") == 1 and stored(s, "flighttime") == 300,
      tostring(stored(s, "alert_type")) .. " and " .. tostring(stored(s, "flighttime")))
  end

  for _, seen in ipairs({ true, false }) do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.build()
    d.rows["Alert Type"].set(1)
    d.rows["Timer"].set(200)
    d.linkLost()
    d.pass()
    d.identify("B", { flighttime = 90, alert_type = 2 })
    if seen then d.pass() end
    if not seen then
      c("another one answers, Save came first: nothing is written and it does not say saved",
        d.save() == nil and d.answer == false and d.last ~= nil and d.last.ok ~= true, d.last and tostring(d.last.ok))
      d.pass()
    end
    local s = d.save()
    c("another one answers, " .. (seen and "the page saw it" or "Save came first") .. ": its file keeps its own values",
      s == nil and d.answer == true and d.files.B.flighttime == 90 and d.files.B.alert_type == 2,
      tostring(stored(s, "flighttime")) .. " and " .. tostring(stored(s, "alert_type")))
  end

  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.build()
    d.linkLost()
    d.pass()
    d.rows["Alert Type"].set(1)
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.pass()
    local s = d.save()
    c("changed while the link was away: a save keeps the stored time",
      stored(s, "flighttime") == 300 and stored(s, "alert_type") == 1, stored(s, "flighttime"))
  end

  -- After a short link loss the file did not open: the session holds nothing of it, and nothing says so.
  for _, seen in ipairs({ true, false }) do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0, rxalertvalue = 80 })
    d.build()
    d.rows["Alert Type"].set(2)
    d.linkLost()
    d.pass()
    d.identify("A", {})
    if seen then d.pass() end
    local s = d.save()
    c("the same one back with nothing stored" .. (seen and "" or ", Save came first") .. ": a save keeps the values the page has",
      stored(s, "flighttime") == 300 and stored(s, "rxalertvalue") == 80 and stored(s, "alert_type") == 2,
      tostring(stored(s, "flighttime")) .. " and " .. tostring(stored(s, "rxalertvalue")))
  end

  -- The same with an older copy of the file read instead.
  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0, rxalertvalue = 80 })
    d.build()
    d.rows["Alert Type"].set(2)
    d.linkLost()
    d.pass()
    d.identify("A", { flighttime = 0, alert_type = 0, rxalertvalue = 70 })
    d.pass()
    local s = d.save()
    c("the same one back with an older copy: a save keeps the values the page has",
      stored(s, "flighttime") == 300 and stored(s, "rxalertvalue") == 80 and stored(s, "alert_type") == 2,
      tostring(stored(s, "flighttime")) .. " and " .. tostring(stored(s, "rxalertvalue")))
  end

  -- A row changed before the id was there and saved is a stored one from then on: changed again later, the
  -- link lost, and an older copy of the file read or none.
  for _, old in ipairs({ { alert_type = 1, flighttime = 300 }, {} }) do
    local d = drivePage(pageSource)
    d.build()
    d.rows["Alert Type"].set(2)
    d.identify("A", { alert_type = 1, flighttime = 300 })
    d.pass()
    local first = d.save()
    d.rows["Timer"].set(120)
    d.linkLost()
    d.pass()
    d.identify("A", old)
    d.pass()
    local s = d.save()
    c("saved twice in one visit, " .. (old.alert_type and "an older copy" or "nothing") .. " read in between: the first change stays",
      stored(first, "alert_type") == 2 and stored(s, "alert_type") == 2 and stored(s, "flighttime") == 120,
      tostring(stored(first, "alert_type")) .. ", then " .. tostring(stored(s, "alert_type")))
  end

  -- The model's file could not be read, as lib/model_preferences.lua marks it.
  do
    local d = drivePage(pageSource)
    d.identify("A", {})
    d.session.modelPreferences.loadError = "CPU limit (simulated)"
    d.files.A = { flighttime = 300, alert_type = 0, rxalertvalue = 80 }
    d.build()
    d.pass()
    d.rows["Alert Type"].set(1)
    c("a file that was not read: a save writes nothing and says so", d.save() == nil and d.last ~= nil and d.last.ok ~= true)
    d.linkLost()
    d.identify("A", { flighttime = 300, alert_type = 0, rxalertvalue = 80 })
    d.pass()
    local s = d.save()
    c("and read on the next link: a save keeps what is stored and writes the change",
      stored(s, "flighttime") == 300 and stored(s, "rxalertvalue") == 80 and stored(s, "alert_type") == 1,
      tostring(stored(s, "flighttime")) .. " and " .. tostring(stored(s, "rxalertvalue")))
  end

  -- An older copy stands in for a file that could not be read: the radio announces by it, so the page shows it.
  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 60, alert_type = 2 })
    d.session.modelPreferences.loadError = "the current file could not be read"
    d.build()
    d.pass()
    c("settings that stand in for the file: the page shows what the radio goes by",
      d.rows["Timer"].get() == 60 and d.rows["Alert Type"].get() == 2, d.rows["Timer"].get())
    c("settings that stand in for the file: a save writes nothing", d.save() == nil)
    d.linkLost()
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.pass()
    c("the file read on the next link: the page shows it", d.rows["Timer"].get() == 300 and d.rows["Alert Type"].get() == 0, d.rows["Timer"].get())
  end

  -- Reload discards a change, also of a row with nothing stored.
  do
    local d = drivePage(pageSource)
    d.identify("A", {})
    d.build()
    d.rows["Alert Type"].set(2)
    d.rows["RX Voltage Alert"].set(70)
    d.reload()
    d.build()
    c("Reload: the change is gone", d.rows["Alert Type"].get() == 0 and d.rows["RX Voltage Alert"].get() == 75 and not d.dirty(),
      tostring(d.rows["Alert Type"].get()) .. " and " .. tostring(d.rows["RX Voltage Alert"].get()))
    d.rows["Timer"].set(120)
    local s = d.save()
    c("Reload: and is not saved later", stored(s, "alert_type") == nil and stored(s, "flighttime") == 120, stored(s, "alert_type"))
  end

  -- Stopped as the widget's instruction limit stops it: in the first read, after the write, in the close.
  -- Stopped inside one row of the first read, with a change waiting: the next pass reads all of them.
  do
    local d = drivePage(pageSource)
    d.build()
    d.rows["Alert Type"].set(1)
    d.identify("A", { flighttime = 120, alert_type = 0, rxalertvalue = 80 })
    local real, calls = math.floor, 0
    math.floor = function(v)
      calls = calls + 1
      if calls == 2 then error("CPU limit (simulated)") end
      return real(v)
    end
    pcall(d.pass)
    math.floor = real
    d.pass()
    local s = d.save()
    c("the first read stopped inside a row: the pass was stopped (control)", calls == 2, calls)
    c("the first read stopped inside a row: a save keeps what is stored",
      stored(s, "flighttime") == 120 and stored(s, "rxalertvalue") == 80 and stored(s, "alert_type") == 1, stored(s, "flighttime"))
  end
  -- Stopped right after the file was written, then an older copy of it.
  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 120, alert_type = 2 })
    d.build()
    d.rows["Timer"].set(180)
    d.stopAfterWrite = true
    local through = pcall(d.save)
    d.rows["Timer"].set(200)
    d.linkLost()
    d.pass()
    d.identify("A", { flighttime = 120, alert_type = 2, rxalertvalue = 65 })
    d.pass()
    local s = d.save()
    c("a save stopped after the write: it was stopped (control)", through == false and d.saves[1].file.rxalertvalue == nil and d.files.A.flighttime == 180)
    c("a save stopped after the write, then an older copy: the conflicting retry keeps the actual file",
      s == nil and d.answer == false and d.files.A.flighttime == 180 and d.files.A.rxalertvalue == nil, stored(s, "rxalertvalue"))
  end
  -- Stopped anywhere while it hands the settings to the announcements: they see the old ones or the new
  -- ones, never a type with the other one's levels.
  for _, start in ipairs({ { flighttime = 300, alert_type = 1, becalertvalue = 74, rxalertvalue = 74, smartfuel_source = 2 }, {} }) do
    local tag = start.alert_type and "BEC to RX" or "nothing stored, RX"
    local stops, mixed, through, kept = 0, 0, false, nil
    for line = 1, 600 do
      local d = drivePage(pageSource)
      local file = {}
      for k, v in pairs(start) do file[k] = v end
      d.identify("A", file)
      d.build()
      d.pass()
      if start.alert_type then d.rows["BEC Voltage Alert"].set(76) end
      d.rows["Timer"].set(45)
      d.rows["Alert Type"].set(2)
      local n, ok = 0, nil
      ok = pcall(function()
        debug.sethook(function()
          n = n + 1
          if n == line then debug.sethook() error("CPU limit (simulated)", 0) end
        end, "l")
        d.save()
        debug.sethook()
      end)
      local b = d.session.modelPreferences.battery
      local old = b.alert_type == start.alert_type and b.flighttime == start.flighttime and b.becalertvalue == start.becalertvalue and b.rxalertvalue == start.rxalertvalue
      local new = b.alert_type == 2 and b.flighttime == 45 and b.becalertvalue == (start.alert_type and 76 or nil) and b.rxalertvalue == (start.alert_type and 74 or nil)
      if not old and not new then mixed = mixed + 1 end
      if ok then through, kept = true, b.smartfuel_source break end
      stops = stops + 1
    end
    c("a save stopped at any line, " .. tag .. ": it was stopped and got through in the end (control)", stops > 10 and through, stops)
    c("a save stopped at any line, " .. tag .. ": the announcements never see a mix", mixed == 0, mixed .. " of " .. stops)
    c("a save, " .. tag .. ": the other settings of the model stay", kept == start.smartfuel_source, kept)
  end
  -- The id comes while a number is being turned.
  do
    local d = drivePage(pageSource)
    d.build()
    d.pass()
    d.rows["Timer"].click(5)
    d.identify("A", { flighttime = 300, alert_type = 1, becalertvalue = 70 })
    local before = d.rebuilds
    d.pass()
    d.pass()
    c("the id comes while a number is turned: the editor is left open", d.rebuilds == before, d.rebuilds - before)
    d.rows["Timer"].click(10)
    if d.rows["Timer"].close then d.rows["Timer"].close(10) end
    d.pass()
    c("and the page is drawn again once it is closed", d.rebuilds == before + 1 and d.rows["BEC Voltage Alert"].get() == 70, d.rebuilds - before)
    local s = d.save()
    c("and a save keeps the turned number and the stored rest",
      stored(s, "flighttime") == 10 and stored(s, "alert_type") == 1 and stored(s, "becalertvalue") == 70, stored(s, "flighttime"))
  end
  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.build()
    d.pass()
    d.rows["Timer"].click(200)
    d.identify("B", { flighttime = 90, alert_type = 0 })
    local before = d.rebuilds
    d.pass()
    c("another board while a number is turned: the page is drawn again at once", d.rebuilds == before + 1 and d.rows["Timer"].get() == 90,
      d.rows["Timer"].get())
  end
  -- Another board answers while the editor is open: what it still sends before the page is drawn again was
  -- meant for the one before.
  for _, turned in ipairs({ true, false }) do
    local d = drivePage(pageSource)
    local tag = "another board, the editor " .. (turned and "turned" or "only opened")
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.build()
    d.pass()
    if turned then d.rows["Timer"].click(200) end
    d.identify("B", { flighttime = 90, alert_type = 0 })
    d.wake()
    d.rows["Timer"].click(210)
    d.rows["Alert Type"].set(2)
    d.build()
    c(tag .. ": a click before the page is drawn again changes nothing", d.rows["Timer"].get() == 90 and d.dirty() == false,
      d.rows["Timer"].get())
    d.rows["Timer"].set(100)
    local s = d.save()
    c(tag .. ": after it a change is taken and saved", stored(s, "flighttime") == 100 and stored(s, "alert_type") == 0 and s.board == "B",
      stored(s, "flighttime"))
  end
  -- The pass that sees the other board is stopped at any line, and the first one is back on the next.
  do
    local stops, stuck, passedOff, through = 0, 0, 0, false
    for line = 1, 600 do
      local d = drivePage(pageSource)
      d.identify("A", { flighttime = 300, alert_type = 0 })
      d.build()
      d.pass()
      d.rows["Alert Type"].set(1)
      d.identify("B", { flighttime = 90, alert_type = 0 })
      local n = 0
      local ok = pcall(function()
        debug.sethook(function()
          n = n + 1
          if n == line then debug.sethook() error("CPU limit (simulated)", 0) end
        end, "l")
        d.wake()
        debug.sethook()
      end)
      d.identify("A", { flighttime = 300, alert_type = 0 })
      d.pass()
      d.pass()
      if d.rows["Alert Type"].get() ~= 0 and not d.dirty() then passedOff = passedOff + 1 end
      d.rows["Timer"].set(150)
      local s = d.save()
      if not (s and s.board == "A" and s.file.flighttime == 150 and d.answer == true) then stuck = stuck + 1 end
      if ok then through = true break end
      stops = stops + 1
    end
    c("another board's pass stopped at any line: it was stopped and got through in the end (control)", stops > 10 and through, stops)
    c("another board's pass stopped at any line, the first one back: the page takes a change and saves it", stuck == 0, stuck .. " of " .. stops)
    c("another board's pass stopped at any line, the first one back: no unsaved change is shown as a stored value", passedOff == 0,
      passedOff .. " of " .. stops)
  end
  -- Before EdgeTX 2.11.5 nothing tells that an editor was closed.
  do
    local d = drivePage(pageSource)
    getVersion = function() return "2.11.4", "stub", 2, 11, 4 end
    d.build()
    d.pass()
    d.rows["Timer"].click(5)
    d.identify("A", { flighttime = 300, alert_type = 1 })
    local before = d.rebuilds
    d.pass()
    c("EdgeTX 2.11.4, the id comes while a number is turned: the page is drawn again at once",
      d.rebuilds == before + 1 and d.rows["Alert Type"].get() == 1 and d.rows["Timer"].get() == 5, d.rebuilds - before)
  end
  do
    local d = drivePage(pageSource)
    d.build()
    d.rows["Timer"].set(200)
    d.common.resetPageState = function() error("CPU limit (simulated)") end
    local closed = pcall(d.close)
    d.identify("B", { flighttime = 90, alert_type = 0 })
    d.build()
    local s = d.save()
    c("a close that was stopped: the close was stopped (control)", closed == false)
    c("a close that was stopped: the next one keeps its own time", s == nil and d.answer == true and d.files.B.flighttime == 90, stored(s, "flighttime"))
  end

  do
    local d = drivePage(pageSource)
    d.identify("A", { flighttime = 300, alert_type = 0 })
    d.build()
    d.rows["Alert Type"].set(1)
    d.failWrites = true
    local tried = d.save()
    c("a write that fails: it was tried and is reported", tried ~= nil and d.last ~= nil and d.last.ok ~= true)
    c("a write that fails: the page answers false", d.answer == false, d.answer)
    local before = d.rebuilds
    d.pass()
    c("a write that fails: the change stays unsaved and the page is not drawn again",
      d.dirty() == true and d.rebuilds == before, (d.rebuilds - before) .. " rebuild(s)")
  end
  return bad
end

print("the flight controller's id comes late")
lateIdChecks(nil)

-- ---------------------------------------------------------------------------
print("controls: the old behaviour must turn these checks red")
-- ---------------------------------------------------------------------------

do
  local src = readFile(PAGE_PATH)
  -- The page as it was: a missing flighttime read as 300 s and shown as a time.
  local old = mutate(src, "ALERT_TIMER_MAX, ALERT_TIMER_OFF)", "ALERT_TIMER_MAX, 300)", 2)
  old = mutate(old, "display = formatTimer,", "display = formatSeconds,", 1)
  local bad = pageChecks(old)
  check("the page with the 300 s fallback fails the timer checks", bad >= 2, bad .. " check(s) failed")
end

do
  -- The page as it was: nothing stored is looked at while a change waits.
  local src = readFile(PAGE_PATH)
  local old = mutate(src, "if isEdited() and ui.config.read and not otherBoard then return end", "if isEdited() then return end", 1)
  local bad = lateIdChecks(old)
  check("a page that ignores the stored values while a change waits fails the late-id checks", bad >= 8, bad .. " check(s) failed")
end

do
  local src = readFile(AUDIO_PATH)
  local old = mutate(src, "batteryPrefs.rxalertvalue, 7.5)", "batteryPrefs.rxalertvalue, 7.4)", 1)
  local bad = rxChecks(old)
  check("lib/audio.lua with the 7.4 V fallback fails the receiver check", bad == 2, bad .. " check(s) failed")
end

do
  -- A runtime that took a missing timer as 5:00 would make the page's OFF a lie the other way.
  local src = readFile(AUDIO_PATH)
  local old = mutate(src, "batteryPrefs.flighttime) or 0", "batteryPrefs.flighttime) or 300", 1)
  local bad = timerAudioChecks(old)
  check("lib/audio.lua with a 300 s timer fallback fails the callout check in both shapes", bad == 2, bad .. " check(s) failed")
end

-- ---------------------------------------------------------------------------
print("the mark of a file that was not read, with the real store")
-- ---------------------------------------------------------------------------
do
  io.open, io.close = realOpen, realClose
  local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
  Stubs.clearCard()
  Stubs.install(".")
  Stubs.reset()
  rfsuite = { session = {}, paths = dofile(SUITE .. "/lib/paths.lua") }
  -- One copy of the store's module, so that the case at the end can let it write.
  local ConfigStore = assert(loadScript("/SCRIPTS/RFSUITE/core/lib/config_store.lua", "t"))()
  rfsuite.require = function(name)
    assert(name == "lib/config_store.lua", name)
    return ConfigStore
  end
  local Store = assert(loadScript("/SCRIPTS/RFSUITE/core/lib/model_preferences.lua", "t"))()
  check("a store is saved (control)", Store.saveByMcuId("A1", { battery = { flighttime = 300 } }) == true)
  local prefs, path = Store.loadByMcuId("A1", true)
  check("a file that is read: its values, no mark", prefs.battery.flighttime == 300 and prefs.loadError == nil)
  local f = assert(io.open(path, "r"))
  local text = io.read(f, 100000)
  io.close(f)
  -- The file runs in an environment of its own, so the stop comes from outside it.
  local realLoad, stopped = load, 0
  load = function(src, ...)
    if src ~= text then return realLoad(src, ...) end
    return function() stopped = stopped + 1 error("CPU limit") end
  end
  prefs = Store.loadByMcuId("A1", true)
  load = realLoad
  check("a file whose read is stopped: it was stopped (control)", stopped == 1, stopped)
  check("a file whose read is stopped: no values, and the mark", prefs.battery.flighttime == nil
    and string.find(tostring(prefs.loadError), "CPU limit", 1, true) ~= nil, tostring(prefs.loadError))
  -- Broken files: cut off in the middle, and the same left by an interrupted save with no file beside it.
  local function put(name, content)
    local h = assert(io.open(name, "w"))
    io.write(h, content)
    io.close(h)
  end
  local half = string.sub(text, 1, math.floor(#text / 2))
  put(path, half)
  prefs = Store.loadByMcuId("A1", true)
  check("a broken file: no values, and no mark", prefs.battery.flighttime == nil and prefs.loadError == nil)
  prefs.battery.flighttime = 90
  Store.saveByMcuId("A1", prefs)
  check("a broken file is repaired by a save", Store.loadByMcuId("A1", true).battery.flighttime == 90)
  assert(del(path) == 0)
  put(path .. ".tmp", half)
  prefs = Store.loadByMcuId("A1", true)
  check("a save cut off with no file beside it: no mark", prefs.battery.flighttime == nil and prefs.loadError == nil)
  put(path, text)
  -- The file is there and does not open. `card` is what fstat answers on the radio, where it reads the
  -- directory entry alone; the stub's own answers nil for every path.
  local stubOpen, stubStat = io.open, fstat
  -- The store tries two spellings of each path, so a name is judged by its last part.
  local there, core = nil, true
  local refused = 0
  fstat = function(p)
    if p == rfsuite.paths.core then return core and { size = 0 } or nil end
    if there and string.match(p, "[^/]+$") == there then return { size = #text } end
    return nil
  end
  io.open = function(p, mode)
    if string.match(p, "/A1%.[^/]+$") then refused = refused + 1 return nil end
    return stubOpen(p, mode)
  end
  -- An older copy in the former format opens while the current file does not. Nothing in the suite creates a
  -- former file, so a store remembers that there is none: it is put there before a fresh start.
  Store = assert(loadScript("/SCRIPTS/RFSUITE/core/lib/model_preferences.lua", "t"))()
  local ini = string.gsub(path, "%.lua$", ".ini")
  f = assert(stubOpen(ini, "w"))
  io.write(f, "[battery]\nflighttime=60\n")
  io.close(f)
  local all = io.open
  io.open = function(p, mode)
    if string.match(p, "/A1%.ini$") then return stubOpen(p, mode) end
    return all(p, mode)
  end
  there = "A1.lua"
  prefs = Store.loadByMcuId("A1", true)
  check("the older copy opens, the current file does not: the older values, and the mark",
    prefs.battery.flighttime == 60 and prefs.loadError ~= nil, tostring(prefs.battery.flighttime))
  there = nil
  prefs = Store.loadByMcuId("A1", true)
  check("only the older copy is there: its values, and no mark", prefs.battery.flighttime == 60 and prefs.loadError == nil)
  io.open = all
  for _, name in ipairs({ "A1.lua", "A1.lua.tmp", "A1.ini" }) do
    there = name
    Store = assert(loadScript("/SCRIPTS/RFSUITE/core/lib/model_preferences.lua", "t"))()
    prefs = Store.loadByMcuId("A1", true)
    check(name .. " is there and does not open: no values, and the mark", prefs.battery.flighttime == nil and prefs.loadError ~= nil)
  end
  there = nil
  prefs = Store.loadByMcuId("A1", true)
  check("a model without a file: no values, and no mark", prefs.battery.flighttime == nil and prefs.loadError == nil)
  core = false
  prefs = Store.loadByMcuId("A1", true)
  check("a card that does not answer: the mark", prefs.loadError ~= nil)
  check("the files were refused each time (control)", refused >= 10, refused)
  io.open, fstat = stubOpen, stubStat
  prefs.battery.flighttime = 120
  local saved, reason = Store.saveByMcuId("A1", prefs)
  check("the writer refuses marked settings", saved == false and reason == "unread", reason)
  f = assert(io.open(path, "r"))
  local written = io.read(f, 100000)
  io.close(f)
  check("the file is unchanged", written == text)
  -- The tool may write: only the older copy is there, and the card refuses it once, to the step that
  -- brings it across. The load reads it and writes the current file, which is then there and is what the
  -- table holds.
  local older = string.gsub(path, "A1%.lua$", "B2.ini")
  f = assert(io.open(older, "w"))
  io.write(f, "[battery]\nflighttime=60\n")
  io.close(f)
  local refusedOnce = 0
  io.open = function(p, mode)
    if refusedOnce == 0 and string.match(p, "/B2%.ini$") then refusedOnce = 1 return nil end
    return stubOpen(p, mode)
  end
  fstat = function(p)
    if p == rfsuite.paths.core then return { size = 0 } end
    local h = stubOpen(p, "r")
    if not h then return nil end
    local size = #(io.read(h, 100000) or "")
    io.close(h)
    return { size = size }
  end
  ConfigStore.allowMigration(true)
  prefs = Store.loadByMcuId("B2", true)
  ConfigStore.allowMigration(false)
  local current = (string.gsub(path, "A1%.lua$", "B2.lua"))
  check("the tool wrote the current file from the older copy (control)", refusedOnce == 1 and fstat(current) ~= nil)
  check("and what it wrote has no mark", prefs.battery.flighttime == 60 and prefs.loadError == nil, tostring(prefs.loadError))
  io.open, fstat = stubOpen, stubStat
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
