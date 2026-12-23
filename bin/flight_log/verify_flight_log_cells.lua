-- The flight log's per-cell voltage columns, with the cell count the flight record resolved:
--   lua5.3 bin/flight_log/verify_flight_log_cells.lua
--
-- The flight record (tasks/events/telemetry/flight_record.lua) and the disarm task that writes
-- the flight's line (tasks/events/ondisarm/tasks/flight_log.lua) are real; the EdgeTX clock, the
-- sensor reads and the flight log's data core are stubbed, and the data core only keeps the
-- statistics it was handed. A configured cell count of 0 means the flight controller detects the
-- count and reports it in telemetry; the per-cell columns then divide by that count, which the
-- record already read while the craft was armed -- so the sensor is asked no more often than the
-- record asks it on master. Controlled checks, no hardware or timing claim.
-- Exit status: 0 green, 1 failed expectations.

local failures, checks = 0, 0
local function check(label, ok, detail)
  checks = checks + 1
  if ok then
    print("  ok    " .. label)
  else
    failures = failures + 1
    print("FAIL " .. label)
    if detail ~= nil then print("        " .. tostring(detail)) end
  end
end

local PATHS = dofile("src/rfsuite/lib/paths.lua")
local recordChunk = assert(loadfile("src/rfsuite/tasks/events/telemetry/flight_record.lua"))
local disarmChunk = assert(loadfile("src/rfsuite/tasks/events/ondisarm/tasks/flight_log.lua"))

-- luacheck: globals loadScript getTime
--- One connection: a record, a session, sensors that count their reads, and a data core that keeps
--- what the disarm task appends.
local function newWorld(config, sensors)
  _G.__rfsuite_msp_runtime_module = nil
  local world = { now = 0, reads = {}, appended = nil, sensors = sensors, logs = {} }
  local core = {
    storedBatteryId = function(prefs)
      local value = prefs and prefs.flightlog and prefs.flightlog.battery
      if type(value) == "string" and value ~= "" then return value end
    end,
    readRegistry = function() return {} end,
    hasBattery = function(_, id) return world.knownBattery == id end,
    appendFlight = function(_, _, batteryId, _, stats)
      world.appendedBattery = batteryId
      world.appended = stats or {}
      return true
    end,
  }
  local modules = {
    ["lib/settings_core/model_target.lua"] = dofile("src/rfsuite/lib/settings_core/model_target.lua"),
    ["lib/sensors.lua"] = { getValue = function(name)
      world.reads[name] = (world.reads[name] or 0) + 1
      return world.sensors[name]
    end },
    ["lib/log.lua"] = { emit = function(tag, msg, level)
      world.logs[#world.logs + 1] = { tag = tag, msg = msg, level = level }
    end },
  }
  _G.getTime = function() return world.now * 100 end
  _G.loadScript = function(path)
    if path == PATHS.core .. "/lib/flight_log.lua" then return function() return core end end
    if path == PATHS.core .. "/lib/model_preferences.lua" then return function() return world.modelStore end end
    return nil
  end
  _G.rfsuite = {
    paths = PATHS,
    session = { batteryConfig = config },
    preferences = { flightlog = { enabled = true, min_seconds = 0 } },
    require = function(path) return assert(modules[path], path) end,
  }
  world.session = _G.rfsuite.session
  world.record = recordChunk()

  --- Arm, 25 samples 0.5 s apart, disarm; then the disarm task writes the flight's line.
  function world:fly()
    self.reads, self.appended, self.logs = {}, nil, {}
    self.session.flightlog = { open = true, startTicks = self.now * 100, startDate = { year = 2026, mon = 11, day = 2 },
      model = "goblin" }
    self.record.open()
    for sample = 1, 25 do
      if self.onSample then self.onSample(sample) end
      self.record.wakeup(true, true)
      if sample < 25 then self.now = self.now + 0.5 end
    end
    self.record.close()
    local task = disarmChunk()
    task.reset()
    task.wakeup()
    return self.appended or {}
  end
  return world
end

local function sensors(cellCount)
  return { rpm = 2000, link = 100, current = 10, voltage = 24.6, throttle_percent = 60, governor = 4,
    battery_cell_count = cellCount }
end

local function near(a, b) return type(a) == "number" and math.abs(a - b) < 1e-9 end

-- The board detects the count (configured 0) and telemetry reports 6.
do
  local world = newWorld({ batteryCellCount = 0, vbatmincellvoltage = 330 }, sensors(6))
  local stats = world:fly()
  check("configured 0, telemetry 6: the per-cell columns divide by 6",
    near(stats.vcel_min, 4.1) and near(stats.vcel_max, 4.1),
    string.format("vcel_min=%s vcel_max=%s", tostring(stats.vcel_min), tostring(stats.vcel_max)))
  check("configured 0, telemetry 6: the record asked the cell-count sensor once, as it does to arm the sag detector",
    world.reads.battery_cell_count == 1, tostring(world.reads.battery_cell_count))
  check("configured 0, telemetry 6: the flight closes with that count", world.session.flight.lastCells == 6,
    tostring(world.session.flight.lastCells))
end

-- The same, with a minimum cell voltage outside 1.00 to 5.00 V: the sag detector stays off, and
-- the count still reaches the per-cell columns.
do
  local world = newWorld({ batteryCellCount = 0, vbatmincellvoltage = 0 }, sensors(6))
  local stats = world:fly()
  check("configured 0, no valid minimum cell voltage: the per-cell columns still divide by 6",
    near(stats.vcel_min, 4.1) and near(stats.vcel_max, 4.1),
    string.format("vcel_min=%s vcel_max=%s", tostring(stats.vcel_min), tostring(stats.vcel_max)))
  check("configured 0, no valid minimum cell voltage: no sag figures", stats.sags == nil and stats.sag_min == nil,
    string.format("sags=%s sag_min=%s", tostring(stats.sags), tostring(stats.sag_min)))
  -- The sag detector is never armed here. The count is still taken once per flight: master asked
  -- the sensor on every sample on this path, and the latch stops that.
  check("configured 0, no valid minimum cell voltage: the sensor is asked once per flight",
    world.reads.battery_cell_count == 1, tostring(world.reads.battery_cell_count))
  local mine = {}
  for _, line in ipairs(world.logs) do
    if line.tag == "rfsuite.flight_record" then mine[#mine + 1] = line end
  end
  check("configured 0: one debug line names the count and where it came from",
    #mine == 1 and mine[1].level == "debug" and mine[1].msg == "pack 6 cell(s) from telemetry",
    #mine .. " line(s)" .. (mine[1] and (": " .. mine[1].level .. " " .. mine[1].msg) or ""))
end

-- The telemetry count changes during the flight (a late or different reading before disarm): the
-- per-cell columns keep the count the flight started with.
do
  local world = newWorld({ batteryCellCount = 0, vbatmincellvoltage = 0 }, sensors(6))
  world.onSample = function(sample)
    if sample == 25 then world.sensors.battery_cell_count = 12 end
  end
  local stats = world:fly()
  check("count changes on the last sample: the flight keeps the first count, 6",
    world.session.flight.lastCells == 6 and near(stats.vcel_min, 4.1),
    string.format("lastCells=%s vcel_min=%s", tostring(world.session.flight.lastCells), tostring(stats.vcel_min)))
  world.onSample = nil
  world.sensors.battery_cell_count = 12
  local next_ = world:fly()
  check("count changes on the last sample: the next flight starts fresh and takes 12",
    world.session.flight.lastCells == 12 and near(next_.vcel_min, 2.05),
    string.format("lastCells=%s vcel_min=%s", tostring(world.session.flight.lastCells), tostring(next_.vcel_min)))
end

-- A configured count answers without the sensor, as before.
do
  local world = newWorld({ batteryCellCount = 6, vbatmincellvoltage = 330 }, sensors(nil))
  local stats = world:fly()
  check("configured 6: the per-cell columns divide by 6", near(stats.vcel_min, 4.1) and near(stats.vcel_max, 4.1),
    string.format("vcel_min=%s vcel_max=%s", tostring(stats.vcel_min), tostring(stats.vcel_max)))
  check("configured 6: the cell-count sensor is not asked", world.reads.battery_cell_count == nil,
    tostring(world.reads.battery_cell_count))
end

-- Neither the board nor telemetry gives a count: the columns stay empty, and so does the next flight
-- after a reconnect.
do
  local world = newWorld({ batteryCellCount = 0, vbatmincellvoltage = 330 }, sensors(nil))
  local stats = world:fly()
  check("no count anywhere: the per-cell columns stay empty", stats.vcel_min == nil and stats.vcel_max == nil,
    string.format("vcel_min=%s vcel_max=%s", tostring(stats.vcel_min), tostring(stats.vcel_max)))
  check("no count anywhere: positive control, the line was written with other statistics", stats.curr_max == 10,
    tostring(stats.curr_max))
end
-- Two flights on one connection: the second one, whose count never answers, does not inherit the
-- first one's.
do
  local world = newWorld({ batteryCellCount = 0, vbatmincellvoltage = 330 }, sensors(6))
  check("first of two flights: positive control, divided by 6", near(world:fly().vcel_min, 4.1))
  world.sensors.battery_cell_count = nil
  local stats = world:fly()
  check("second flight on the same connection without a count: the per-cell columns stay empty",
    stats.vcel_min == nil and world.session.flight.lastCells == nil,
    string.format("vcel_min=%s lastCells=%s", tostring(stats.vcel_min), tostring(world.session.flight.lastCells)))
end
do
  local world = newWorld({ batteryCellCount = 0, vbatmincellvoltage = 330 }, sensors(6))
  world:fly()
  world.record.reset()
  check("a reconnect forgets the count of the flight before it", world.session.flight.lastCells == nil,
    tostring(world.session.flight.lastCells))
  world.sensors.battery_cell_count = nil
  local stats = world:fly()
  check("the next flight without a count leaves the per-cell columns empty", stats.vcel_min == nil,
    tostring(stats.vcel_min))
end

-- Disarm reads the connected model's file afresh, even if its session table is marked unread.
-- The file may contain a newer choice written by the standalone tool.
do
  local world = newWorld({ batteryCellCount = 6 }, sensors(nil))
  local card = { modelStoreRead = true, flightlog = { battery = "deleted-pack" }, craft = { name = "Current" } }
  local picked = { flightlog = { battery = "other-pack" } }
  local readId, writeId, written
  world.session.mcu_id = "connected"
  world.session.modelPreferences = { loadError = "older than the file", flightlog = { battery = "old-pack" } }
  world.session.dashboardEditTarget = { mcuId = "picked", prefs = picked }
  world.modelStore = {
    loadByMcuId = function(id) readId = id; return card end,
    saveByMcuId = function(id, prefs) writeId, written = id, prefs; return true end
  }
  world:fly()
  check("disarm reads the connected id while the session's settings are marked", readId == "connected")
  check("disarm clears the stale pack in the freshly read file",
    writeId == "connected" and written == card and card.flightlog.battery == "")
  check("disarm keeps the other settings in the freshly read file", card.craft.name == "Current")
  check("disarm leaves the offline edit target alone", picked.flightlog.battery == "other-pack")
end

-- Synthetic intermediate publication: B's settings are in the session, A is still the
-- last published ID. Neither file may be addressed until publication is complete.
do
  local world = newWorld({ batteryCellCount = 6 }, sensors(nil))
  local readId, writeId
  world.session.mcu_id = "A"
  world.session.modelPreferences = { flightlog = { battery = "pack-B" } }
  world.knownBattery = "pack-B"
  _G.__rfsuite_msp_runtime_module = { getState = function() return { values = { mcuId = "B" } } end }
  world.modelStore = {
    loadByMcuId = function(id) readId = id; return { flightlog = { battery = "pack-A" } } end,
    saveByMcuId = function(id) writeId = id; return true end
  }
  world:fly()
  check("disarm does not address either model's file during mismatched publication", readId == nil and writeId == nil)
  check("disarm leaves the unpaired session preferences untouched", world.session.modelPreferences.flightlog.battery == "pack-B")
  check("the flight is still logged without attributing B's pack to it",
    world.appended and world.appended.curr_max == 10 and world.appendedBattery == "")
end

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
