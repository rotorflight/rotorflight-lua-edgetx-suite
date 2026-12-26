-- Lifetime ID reservation on the local radio, including stale model choices.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
Stubs.install("."); Stubs.installTool(); Stubs.reset(); Stubs.clearCard()
local A = "0123456789ABCDEF01234567"
local MP = rfsuite.require("lib/model_preferences.lua")
local CS = rfsuite.require("lib/config_store.lua")
local FlightLog = rfsuite.require("lib/flight_log.lua")
CS.allowMigration(true)
FlightLog.ensureDir()

local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end
local function bytes(path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("a")
  f:close()
  return data
end
local baseStat = _G.fstat
_G.fstat = function(path)
  if string.find(path, "/flightlog/", 1, true) then
    local f = io.open(path, "rb")
    if not f then return nil end
    local n = f:seek("end")
    f:close()
    return {size = n}
  end
  return baseStat(path)
end

assert(MP.saveByMcuId(A, {craft = {name = "Alpha"}, flightlog = {battery = "1"}, battery = {pack = 4000}}))
assert(FlightLog.createBattery({id = "1", name = "Removed", cap = 4000, cycles = 0}) == true)
local path = MP.buildPath(A)
local session = rfsuite.session
session.mcu_id, session.modelPreferences, session.modelPreferencesFile = A, MP.loadByMcuId(A, true), path
session.modelName = "Alpha"
rfsuite.preferences.flightlog = {enabled = true, min_seconds = 0}
_G.__rfsuite_msp_runtime_module = {getState = function()
  return {lastConnected = true, values = {mcuId = A}, link = {up = true, cleaned = true, id = A}}
end}
local function fly()
  local arm = assert(loadfile("src/rfsuite/tasks/events/onarm/tasks/flight_log.lua"))()
  arm.wakeup()
  for _ = 1, 20 do Stubs.tick() end
  local disarm = assert(loadfile("src/rfsuite/tasks/events/ondisarm/tasks/flight_log.lua"))()
  disarm.wakeup()
  assert(disarm.isComplete())
end

assert(FlightLog.deleteBattery("1") == true)
check(FlightLog.findById(FlightLog.loadRegistry(), "1") == nil, "deleted pack no longer appears in the registry")
local baseline = session.modelPreferences
baseline.loadError = "older than the file"
local before = bytes(path)
local open, stat = io.open, _G.fstat
io.open = function(p, mode)
  if string.find(p, A, 1, true) and mode ~= "w" then return nil, "io" end
  return open(p, mode)
end
_G.fstat = function(p)
  if string.find(p, A .. ".lua", 1, true) and string.sub(p, -4) == ".lua" then return {size = #before} end
  return stat(p)
end
fly()
io.open, _G.fstat = open, stat
check(bytes(path) == before, "unread model file was not overwritten")
local first = bytes(FlightLog.csvPath())
check(string.find(first, ",Alpha,,", 1, true) ~= nil, "removed pack is omitted on first disarm")

local registry = FlightLog.loadRegistry()
local freshId = FlightLog.freeId(registry, {})
check(freshId == "2", "deleted unflown ID stays reserved even with no flight history")
assert(FlightLog.createBattery({id = freshId, name = "New pack", cycles = 0}) == true)
session.modelPreferences = MP.loadByMcuId(A, true)
session.flightlog = nil
fly()
local final = bytes(FlightLog.csvPath())
local pack = FlightLog.findById(FlightLog.loadRegistry(), freshId)
check(string.sub(final, 1, #first) == first, "historical flight remains byte-identical")
check(string.find(string.sub(final, #first + 1), ",Alpha,,", 1, true) ~= nil and tonumber(pack.cycles) == 0,
  "stale choice cannot attribute a flight or a cycle to a new pack")

-- A fresh manual label is allowed, but retirement and recorded history apply
-- at the write boundary, not just to the page's suggested next number.
assert(FlightLog.createBattery({id = "USER-7", name = "Manual"}) == true)
check(FlightLog.findById(FlightLog.loadRegistry(), "USER-7") ~= nil, "manual unused ID is accepted")
local held = bytes(FlightLog.registryPath())
check(FlightLog.createBattery({id = "1", name = "Another"}) == "retired" and bytes(FlightLog.registryPath()) == held,
  "manually reusing a retired ID refuses before writing")
check(FlightLog.updateBattery("USER-7", {id = "1"}) == "retired" and bytes(FlightLog.registryPath()) == held,
  "renaming to a retired ID refuses before writing")
check(FlightLog.createBattery({id = "OLD-LOG", name = "Historical"}, {["OLD-LOG"] = 1}) == "retired",
  "an ID in existing logged flights is reserved even without a retirement marker")
check(FlightLog.updateBattery("USER-7", {id = "OLD-LOG"}, {["OLD-LOG"] = 1}) == "retired",
  "renaming cannot take a deleted historical identity")
check(FlightLog.updateBattery("USER-7", {id = "USER-8"}) == true, "renaming to an unused manual ID is allowed")
check(FlightLog.findById(FlightLog.loadRegistry(), "USER-8") ~= nil, "new manual ID is present after re-read")
check(FlightLog.createBattery({id = "USER-7", name = "Another"}) == "retired", "renaming reserves the former ID")
check(FlightLog.updateBattery("USER-8", {id = "USER-8", name = "Renamed"}) == true,
  "editing the same active ID remains allowed")
check(FlightLog.createBattery({id = "USER-8", name = "Duplicate"}) == "collision", "active duplicate stays refused")
check(FlightLog.createBattery({id = "10", name = "Prefix"}) == true, "retired ID 1 does not reserve the distinct ID 10")
check(FlightLog.updateBattery("USER-8", {id = false}) == false, "editing cannot silently remove an active ID")

-- A synchronizer or a manual edit might restore a registry line while still
-- preserving its retirement marker. A marked ID must not reappear as a pack
-- or accept a flight, regardless of the ordering of those two lines.
local registryFile = assert(io.open(FlightLog.registryPath(), "ab"))
registryFile:write("id=1;name=Resurrected;cycles=0\n")
registryFile:close()
local resurrected = bytes(FlightLog.registryPath())
check(FlightLog.findById(FlightLog.loadRegistry(), "1") == nil, "retirement takes priority over an externally restored line")
check(not FlightLog.hasBattery(resurrected, "1"), "a restored retired line is not eligible for flight attribution")
local marked = FlightLog.markUsed("1", {year = 2026, mon = 12, day = 20})
check(marked == false and bytes(FlightLog.registryPath()) == resurrected, "a restored retired line is not counted")

Stubs.releaseCard()
print(string.format("Battery retirement: %d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
