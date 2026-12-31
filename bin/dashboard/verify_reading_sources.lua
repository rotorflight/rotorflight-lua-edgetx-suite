-- What the dashboard answers for each reading a theme can name (widgets/dashboard/objects/common.lua, mapTelemetrySource), and
-- the snapshot made of them (widgets/dashboard/derived.lua).
--   lua5.3 bin/dashboard/verify_reading_sources.lua
--   by name     a reading the state holds comes from its field, and one that is worked out from what it is worked out from;
--               none of them asks a sensor;
--   sensors     any other name is a sensor of the radio's, and keeps its last value where the stream ends in that call;
--   one verdict the speed controller's status is read once for a snapshot, so its text and its level never come from two reads.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()

local failures, checks = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual == expected then return end
  failures = failures + 1
  io.stderr:write("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual) .. "\n")
end

local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
local Derived = _G.rfsuite.require("widgets/dashboard/derived.lua")
local Sensors = _G.rfsuite.require("lib/sensors.lua")
local asked = {}
local real = Sensors.getValue
Sensors.getValue = function(name) asked[#asked + 1] = name return real(name) end

-- Every field another value, so a name that reads a wrong one is seen.
local FIELDS = {
  pid_profile = "profile", rate_profile = "rateProfile", battery_profile = "batteryProfile", link = "lq", voltage = "voltage",
  bec_voltage = "bec_voltage", rpm = "rpm", esc_temp = "escTemp", mcu_temp = "mcuTemp", throttle_percent = "throttlePercent",
  current = "current", watts = "watts", altitude = "altitude", smartconsumption = "consumedMah", esc_load = "escLoad",
}
local state, n = {}, 100
for _, field in pairs(FIELDS) do n = n + 1; state[field] = n end
local count = 0
for source, field in pairs(FIELDS) do
  count = count + 1
  eq(Utils.mapTelemetrySource(source, state), state[field], source .. " is the state's " .. field)
  eq(Utils.mapTelemetrySource(source, {}), nil, source .. ", not read yet")
  eq(Utils.mapTelemetrySource(source, nil), nil, source .. ", without a state")
end
eq(count, 15, "every reading the state holds was looked at (control)")

state.fuel, state.fuelTelemetrySeen = 63, true
eq(Utils.mapTelemetrySource("fuel", state), 63, "fuel")
eq(Utils.mapTelemetrySource("smartfuel", state), 63, "smartfuel")
state.fuelTelemetrySeen = false
eq(Utils.mapTelemetrySource("smartfuel", state), nil, "smartfuel, not read yet")
state.governor, state.governorSeen = 4, true
eq(Utils.mapTelemetrySource("governor", state), 4, "governor")
eq(Utils.mapTelemetrySource("main_power_lost", state), 0, "main_power_lost, not lost")
eq(Utils.mapTelemetrySource("main_power_lost", nil), 0, "main_power_lost, without a state")
state.mainPowerLost = true
eq(Utils.mapTelemetrySource("main_power_lost", state), 1, "main_power_lost")
eq(#asked, 0, "none of these asks a sensor (" .. table.concat(asked, " ") .. ")")
_G.rfsuite.session.modelName = "Craft"
eq(Utils.mapTelemetrySource("model_name", state), "Craft", "model_name")
eq(Utils.mapTelemetrySource(nil, state), nil, "no name")

-- The link's own three.
Stubs.sensors["RFMD"], Stubs.sensors["ANT"], Stubs.sensors["2RSS"] = 6, 1, -60
asked = {}
Utils.mapTelemetrySource("link_diversity", state)
eq(table.concat(asked, " "), "2RSS ANT", "link_diversity asks the second antenna and the one in use")
asked = {}
Utils.mapTelemetrySource("link_packet_rate", state)
Utils.mapTelemetrySource("link_floor", state)
local others = 0
for _, name in ipairs(asked) do if name ~= "RFMD" then others = others + 1 end end
eq(others, 0, "the air rate and its floor ask the radio's rate and nothing else")

-- A sensor of the radio's.
Stubs.sensors["TPWR"] = 250
for _ = 1, 40 do Stubs.tick() Sensors.passBegins() Utils.mapTelemetrySource("TPWR", state) end
eq(Utils.mapTelemetrySource("TPWR", state), 250, "a sensor by its name")
state.derived = { TQly = 77 }
eq(Utils.mapTelemetrySource("TQly", state), nil, "a sensor that is not there")
_G.rfsuite.streamGone = true
eq(Utils.mapTelemetrySource("TQly", state), 77, "a sensor behind the end of the stream keeps what it said")
_G.rfsuite.streamGone = nil

-- One verdict for a snapshot. The clock moves with each look at it, as it does in a long call, and the controller's word with
-- each read, so two reads would give two verdicts.
do
  local Esc = _G.rfsuite.require("lib/esc_status.lua")
  local decode, clock, words = Esc.decode, 1000, 0
  Esc.decode = function(signature, word)
    return { text = "text " .. word, level = word, known = true }
  end
  _G.getTime = function() clock = clock + 1 return clock end
  Sensors.getValue = function(name)
    if name == "EscF" then words = words + 1 return words end
    if name == "Esc#" then return 7 end
    return real(name)
  end
  local craft = {}
  Derived.build(craft, { "esc_status_live", "voltage", "esc_status_live_level", "esc_status", "esc_status_level" })
  eq(words, 1, "the controller is read once for a snapshot that names four of its sources")
  eq(craft.derived.esc_status_live, "text 1", "the text")
  eq(craft.derived.esc_status_live_level, 1, "and the level of the same read")
  eq(craft.derived.esc_status_level, 1, "the level on file")
  Derived.build(craft, { "esc_status_live_level" })
  eq(words .. " " .. tostring(craft.derived.esc_status_live_level), "2 2", "the next snapshot reads anew")
  Derived.build(craft, { "voltage" })
  eq(words, 2, "a theme that names none of them reads neither sensor")
  eq(Utils.mapTelemetrySource("esc_status_live_level", craft), 3, "asked for by itself it is the live level")
  Sensors.getValue = function() return nil end
  local none = {}
  Esc.decode = decode
  Derived.build(none, { "esc_status_live", "esc_status_live_level" })
  eq(none.derived.esc_status_live, nil, "no controller, no text")
  eq(none.derived.esc_status_live_level, nil, "and no level")
end

Stubs.releaseCard()
say(string.format("reading sources: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
