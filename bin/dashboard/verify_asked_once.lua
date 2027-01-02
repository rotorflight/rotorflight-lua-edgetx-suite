-- Two things a dashboard call does not work out again once they are known, through the real modules on a stubbed radio:
--   lua5.3 bin/dashboard/verify_asked_once.lua
--   the connection's gate   one reading of the pack or of its fuel, and one of the link, are enough for the whole connection. Every
--                           mix of the five readings, with each latch open and set: what is latched, and what the gate makes of it;
--   an alert's last time    an alert that has not spoken has none, and is told as soon, and repeated as often, as with a zero there.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR, apiFiles = "src/rfsuite/tasks/msp/api", {}
do
  local pipe = assert(io.popen("ls -1 " .. API_DIR))
  for name in pipe:lines() do if string.find(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
  table.sort(apiFiles)
end

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  if failures <= 20 then io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n") end
end

-- The gate. Each reading is put where the last telemetry read has left it, and the next call judges it before it reads anew.
do
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Bat%"] = 74, ["Cel#"] = 6, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45,
    ["ARM"] = 0, ["Gov"] = 0, ["Thr%"] = 0, ["Hspd"] = 0 }) do Stubs.sensors[k] = v end
  _G.getRSSI = function() return 100 end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 480 }, {})
  w.preferences = { general = {}, dashboard = { theme_preflight = "system/rfstatus", standby_intro_seen = true } }
  local function run() Stubs.tick() w:refresh(nil, nil) end
  for _ = 1, 500 do run() if w.connectionReady and w.built and w.startupComplete then break end end
  check(w.connectionReady == true and w.built == true, "control: the dashboard is up")
  check(w.state.batteryTelemetrySeen == true and w.state.rfTelemetrySeen == true, "control: both are latched by the connection's own readings")

  -- The gate asks for the board's progress each time it judges.
  local Msp, judged = _G.rfsuite.require("tasks/msp/runtime.lua"), 0
  local progress = Msp.getProgressValues
  Msp.getProgressValues = function(...) judged = judged + 1 return progress(...) end

  local NONE = {}
  local VOLTS, LINKS, latched, open, mixes = { 22.2, 0, -1, "22.2", NONE }, { { 90, -5, 0, "90", NONE }, { -50, 0, "-50", NONE }, { -60, 0, NONE } }, 0, 0, 0
  local function reading(v) if v == NONE then return nil end return v end
  for _, volts in ipairs(VOLTS) do for _, fuel in ipairs({ true, false }) do
    for _, lq in ipairs(LINKS[1]) do for _, rss1 in ipairs(LINKS[2]) do for _, rss2 in ipairs(LINKS[3]) do
      for seen = 0, 3 do
        local state, before = w.state, judged
        local battery, link = seen & 1 == 1, seen & 2 == 2
        -- A call that builds a scene, or comes right behind another, judges nothing.
        for _ = 1, 60 do
          state.voltage, state.fuelTelemetrySeen = reading(volts), fuel
          state.lq, state.rss1, state.rss2 = reading(lq), reading(rss1), reading(rss2)
          state.batteryTelemetrySeen, state.rfTelemetrySeen = battery, link
          w.pendingSince = nil
          run()
          if judged > before then break end
        end
        if judged == before + 1 then mixes = mixes + 1 end
        local wantBattery = battery or fuel or volts == 22.2
        local wantLink = link or lq == 90 or lq == -5 or rss1 == -50 or rss2 == -60
        local name = string.format("volts %s, fuel %s, lq %s, rss %s %s, latched before %s %s", tostring(reading(volts)), tostring(fuel),
          tostring(reading(lq)), tostring(reading(rss1)), tostring(reading(rss2)), tostring(battery), tostring(link))
        check(state.batteryTelemetrySeen == wantBattery, name .. ": the pack", state.batteryTelemetrySeen)
        check(state.rfTelemetrySeen == wantLink, name .. ": the link", state.rfTelemetrySeen)
        -- The gate counts its waiting time from the call in which something is missing.
        check((w.pendingSince == nil) == (wantBattery and wantLink), name .. ": the gate waits for what is missing", w.pendingSince)
        if wantBattery and wantLink then open = open + 1 end
        if wantBattery or wantLink then latched = latched + 1 end
      end
    end end end
  end end
  check(mixes == 2400 and open > 500 and open < mixes and latched < mixes, "control: open, shut and half open", mixes .. " " .. open .. " " .. latched)
  Stubs.releaseCard()
end

-- The alerts. The same twenty-six seconds for each, its condition there from the second on or from the first call, with the table of last times as the first call
-- of a screen finds it: none, an empty one, the two names a callout outside makes, and a zero for every alert.
local SUITE, tick, played = "src/rfsuite", 0, {}
_G.getTime = function() return tick end
_G.playFile = function(path) played[#played + 1] = tick .. " " .. string.match(path, "[^/]+$") end
_G.playNumber, _G.playHaptic, _G.playDuration = function() end, function() end, function() end
_G.getValue = function() return 0 end
_G.getGeneralSettings = function() return { language = "en" } end
local realOpen, realClose = io.open, io.close
local sound = { close = function() end, read = function() return nil end }
io.open = function(path, mode) if string.sub(path, 1, 8) == "/SOUNDS/" then return sound end return realOpen(path, mode) end
io.close = function(f) if f == sound then return true end return realClose(f) end

local function told(battery, event, before, behind, times)
  tick, played = 0, {}
  _G.__rfsuiteLastLowVoltageAt = nil
  local cache = {}
  _G.rfsuite = { session = { modelPreferences = { battery = battery } } }
  _G.rfsuite.paths = dofile(SUITE .. "/lib/paths.lua")
  _G.loadScript = function(path) return loadfile((string.gsub(path, "^/SCRIPTS/RFSUITE/core/", SUITE .. "/"))) end
  _G.rfsuite.require = function(path)
    if path == "lib/log.lua" then return { wanted = function() return false end, emit = function() end, emitf = function() end } end
    if not cache[path] then cache[path] = assert(loadfile(SUITE .. "/" .. path))() end
    return cache[path]
  end
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local events = { voltage_alert = false, fuel_alerts = false, main_power_lost = false, governor_state = false, arming_flags = false,
    model_announcement = false, pid_profile = false, rate_profile = false }
  if event then events[event] = true end
  local owner = { preferences = { audio_events = events }, audioState = { initialized = true, lastAlertAt = times },
    state = { armFlags = 1, armed = true, armedSeen = true, current = 0, profile = 1, rateProfile = 1, rfConnected = true } }
  for pass = 0, 104 do
    tick = 5000 + pass * 25
    for k, v in pairs(pass < 4 and before or behind) do owner.state[k] = v end
    Audio.process(owner)
  end
  return table.concat(played, ", "), #played
end

local ALERTS = {
  { "BEC voltage", { alert_type = 1 }, nil, { bec_voltage = 8 }, { bec_voltage = 5 }, 3 },
  { "receiver voltage", { alert_type = 2 }, nil, { bec_voltage = 8 }, { bec_voltage = 5 }, 3 },
  -- Low from the first call on: nothing has written a time by then.
  { "BEC voltage at once", { alert_type = 1 }, nil, { bec_voltage = 5 }, { bec_voltage = 5 }, 3 },
  { "receiver voltage at once", { alert_type = 2 }, nil, { bec_voltage = 5 }, { bec_voltage = 5 }, 3 },
  { "link quality", {}, "lq_alert", { lq = 99 }, { lq = 20 }, 3 },
  { "MCU temperature", {}, "mcu_temperature", { mcuTemp = 40 }, { mcuTemp = 120 }, 3 },
  { "ESC temperature", {}, "esc_temperature", { escTemp = 40 }, { escTemp = 140 }, 3 },
  { "flight time", { flighttime = 3 }, nil, {}, {}, 1 },
  { "fuel empty", {}, "fuel_alerts", { fuel = 50, fuelTelemetrySeen = true }, { fuel = 0 }, 1 },
}
for _, alert in ipairs(ALERTS) do
  local name, battery, event, before, behind, least = table.unpack(alert)
  local function zeros()
    local t = {}
    for _, key in ipairs({ "voltage", "esc_temperature", "bec_voltage", "rx_voltage", "flight_time", "lq", "mcu_temperature", "main_power",
      "fuel_empty" }) do t[key] = 0 end
    return t
  end
  local want, n = told(battery, event, before, behind, zeros())
  check(n >= least, name .. ": told, and as often as it repeats (control)", want)
  for how, times in pairs({ none = false, empty = {}, two = { voltage = 0, esc_temperature = 0 } }) do
    local got = told(battery, event, before, behind, times or nil)
    check(got == want, name .. ", last times " .. how .. ": told like with a zero", got .. " / " .. want)
  end
end

print(string.format("asked once: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
