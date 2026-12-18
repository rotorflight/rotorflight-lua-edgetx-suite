-- The pack a flight is booked to after a pick made while the model's settings were not read from the card:
--   lua5.3 bin/flight_log/verify_flight_log_unread_pick.lua [--self-test]
--
-- The disarm task (tasks/events/ondisarm/tasks/flight_log.lua), lib/model_preferences.lua and lib/battery_pick.lua are
-- real, on the accounting stubs' card; the flight log's file side (append, registry, cycle count) only keeps what it is
-- handed. A pick on settings marked as not read is refused by the store and held in the session. Where the card gives
-- the file again by the disarm, the flight is booked to the pack the pilot picked, not to the one the file still names.
-- Exit status: 0 green, 1 failed expectations.

local selfTest = arg and arg[1] == "--self-test"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local TASK = "src/rfsuite/tasks/events/ondisarm/tasks/flight_log.lua"
local ID = "0123456789abcdef01234567"

local failures, checks = 0, 0
local function check(label, ok, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not selfTest then print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "")) end
  end
end

local mutation = nil
local function taskChunk()
  local f = assert(io.open(TASK, "rb")) local text = string.gsub(f:read("a"), "\r\n", "\n") f:close()
  if mutation then
    local a, b = string.find(text, mutation[1], 1, true)
    assert(a and not string.find(text, mutation[1], b + 1, true), "anchor not found exactly once: " .. mutation[1])
    text = string.sub(text, 1, a - 1) .. mutation[2] .. string.sub(text, b + 1)
  end
  return assert(load(text, "@" .. TASK))
end

-- One model whose file names `stored`; a session with settings `state` ("read" or "marked") and a pick `pick`
-- ("none" for no battery, nil for no pick made); then one flight is written. Answers the battery it was booked to.
local function flight(stored, state, pick, flights, heldBattery)
  Stubs.clearCard()
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  local Pick = _G.rfsuite.require("lib/battery_pick.lua")
  local prefs = MP.loadByMcuId(ID, true)
  prefs.flightlog = prefs.flightlog or {}
  prefs.flightlog.battery = stored
  prefs.flightlog.enabled = true
  assert(MP.saveByMcuId(ID, prefs))
  local held
  if state == "marked" then
    held = MP.loadByMcuId("ffffffffffffffffffffffff", true)
    held.loadError = "the file could not be opened"
    -- A marked table can carry a pack from a file, not from a pick: an older copy read in place of the current one.
    if heldBattery then held.flightlog = held.flightlog or {} held.flightlog.battery = heldBattery end
  else
    held = MP.loadByMcuId(ID, true)
  end
  local session = { mcu_id = ID, modelPreferences = held }
  _G.rfsuite.session = session
  _G.rfsuite.preferences = { flightlog = { enabled = true, min_seconds = 0 } }
  if pick ~= nil then Pick.select(session, pick ~= "none" and pick or nil) end
  _G.getTime = function() return 6000 end
  local core = _G.rfsuite.require("lib/flight_log.lua")
  local booked
  core.appendFlight = function(_, _, batteryId) booked = batteryId return true end
  core.readRegistry = function() return {}, nil end
  core.hasBattery = function() return true end
  core.markUsed = function() return true end
  local plain = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, -#"/lib/flight_log.lua") == "/lib/flight_log.lua" then return function() return core end end
    return plain(path, mode)
  end
  -- Each flight: the arm task opens its record from the one before, the disarm task writes the line.
  local arm = assert(loadfile("src/rfsuite/tasks/events/onarm/tasks/flight_log.lua"))
  local lines = {}
  for _ = 1, flights or 1 do
    local opener = arm()
    if opener.reset then opener.reset() end
    _G.getTime = function() return 0 end
    opener.wakeup()
    session.flightlog.startDate = session.flightlog.startDate or { year = 2026, mon = 12, day = 18 }
    _G.getTime = function() return 6000 end
    local task = taskChunk()()
    task.reset()
    task.wakeup()
    lines[#lines + 1] = tostring(booked)
  end
  _G.loadScript = plain
  return flights and table.concat(lines, ",") or booked
end

local function run()
  check("a pick made while the settings were not read: the flight is booked to that pack",
    flight("packA", "marked", "packB") == "packB", flight("packA", "marked", "packB"))
  check("no battery picked while the settings were not read: the flight is booked to none",
    flight("packA", "marked", "none") == "", flight("packA", "marked", "none"))
  check("settings not read and no pick made: the file's choice", flight("packA", "marked", nil) == "packA",
    flight("packA", "marked", nil))
  check("settings read, a pick made: the pick is stored and the flight booked to it", flight("packA", "read", "packB") == "packB",
    flight("packA", "read", "packB"))
  check("settings read, no pick: the file's choice", flight("packA", "read", nil) == "packA", flight("packA", "read", nil))
  check("settings not read, holding an older file's pack, no pick: the file's choice",
    flight("packA", "marked", nil, nil, "packOld") == "packA", flight("packA", "marked", nil, nil, "packOld"))
  check("settings not read, one pick, two flights: both booked to it",
    flight("packA", "marked", "packB", 2) == "packB,packB", flight("packA", "marked", "packB", 2))
end

if selfTest then
  mutation = { "held.loadError ~= nil and record.picked == true then", "false then" }
  run()
  Stubs.releaseCard()
  print(string.format("self-test the session's pick ignored while unread: %d of %d checks fail", failures, checks))
  os.exit(failures > 0 and 0 or 1)
end
run()
Stubs.releaseCard()
print(string.format("flight log after a pick on unread settings: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
