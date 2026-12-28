-- Smart sensor bridge for EdgeTX dashboard (ported from Ethos smart.lua flow)
local Smart = {}

local APPID_SMARTFUEL = 0x5FE1
local APPID_SMARTCONSUMPTION = 0x5FE0
local SENSOR_NAME_SMARTFUEL = "SmFt"
local SENSOR_NAME_SMARTCONSUMPTION = "SmCp"
local FORCE_REFRESH_INTERVAL = 2.0

local Sensors = nil
local MspRuntime = nil
local Log = nil
local ApiVersion = nil
local Reserve = nil

local lastWake = 0
local wakeInterval = 1.0

-- The five modules above, in the order they are loaded, and how far that has come. One that failed is
-- asked for again after LOAD_RETRY_SECONDS, as tasks.lua beside this file does for its own: the loader
-- also catches the radio's instruction limit stopping the pass while the module's chunk runs, so a
-- failure says little about the card. `false` in `loaded` is a module still missing.
local MODULES = {
  "lib/sensors.lua", "tasks/msp/runtime.lua", "lib/log.lua", "lib/api_version.lua", "lib/smartfuel_reserve.lua"
}
local LOAD_RETRY_SECONDS = 1.0
local loaded = { false, false, false, false, false }
local allLoaded = false
local nextModule = 1
local firstRound = true
local loadRetryAt = 0
-- Whether the last call was spent on asking again: the next one then does the work, so on a host whose
-- calls come a second or more apart a module that stays missing does not take every call.
local retriedLastCall = false
-- Set at the first call and when lib/api_version.lua has just been taken over, until the next estimate.
local versionCameLate = false

local state = {
  batterySignature = {},
  signatureValid = false,
  stabilizeUntil = 0,
  voltageSamples = {},
  voltageStable = false,
  startFuelPercent = nil,
  startConsumptionOffset = nil,
  virtualConsumption = nil,
  lastFilteredVoltage = nil,
  lastTimestamp = nil,
  lastFuelValue = nil,
  lastFuelPush = 0,
  lastConsumptionValue = nil,
  lastConsumptionPush = 0,
  lastFirmwareFuelMissingLog = 0,
  sensedCellCount = nil
}

-- Every module this file loads is a shared library, and the rest of the Lua state -- the
-- dashboard, the flight record -- takes it through lib/require.lua. A bare loadScript here
-- compiled a second copy of each one, and for lib/sensors.lua that copy kept a path cache, miss
-- records and a search throttle of its own, which the Sensors.reset() at the link edges never
-- reached. Only a table is taken from the memoizer: it stores `true` for a module that returned
-- nothing, and every slot below is indexed as a table. A load that fails prints
-- lib/require.lua's own line; an answer that is not a table is taken as absent without one, and
-- none of the five modules below returns anything else. Every shipped host sets
-- `rfsuite.require` before its event runners start, so the bare load below is a fallback only.
local function loadModule(path)
  local req = _G.rfsuite and _G.rfsuite.require
  if type(req) == "function" then
    local mod = req(path)
    if type(mod) == "table" then return mod end
    return nil
  end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, v = pcall(getTime)
    if ok and type(v) == "number" then return v / 100 end
  end
  if type(os) == "table" and type(os.clock) == "function" then return os.clock() end
  return 0
end

local function logSmart(msg, level)
  if not Log then return end
  if type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.smart", tostring(msg), level or "debug")
  end
end

local function clamp(v, minv, maxv)
  if v == nil then return nil end
  if v < minv then return minv end
  if v > maxv then return maxv end
  return v
end

local function roundInt(v)
  if type(v) ~= "number" then return nil end
  return math.floor(v + 0.5)
end

local function normalizeBatteryProfileIndex(value)
  local n = tonumber(value)
  if not n then return nil end
  n = math.floor(n)
  if n >= 1 and n <= 6 then return n - 1 end
  if n >= 0 and n <= 5 then return n end
  return nil
end

local function resetVoltageTracking()
  state.voltageSamples = {}
  state.voltageStable = false
end

local function resetComputedState()
  state.startFuelPercent = nil
  state.startConsumptionOffset = nil
  state.virtualConsumption = nil
  state.lastFilteredVoltage = nil
  state.lastTimestamp = nil
  resetVoltageTracking()
end

-- The discharge curve: percent(v) = 100 / (1 + exp(-12 * (v - 3.7))), rounded to a whole
-- percent, over cell voltages 3.00 V to 4.20 V in steps of 0.01 V -- 121 entries, index 1 at
-- 3.00 V. Those two constants and that grid are its only inputs, so the curve is a constant
-- and is written as one. Built in a widget pass instead, it cost 3406 instructions in
-- whichever pass first estimated fuel from voltage, on top of whatever that pass already
-- carried and against the 20000 a widget call is billed at; as a table constructor it is one
-- to two instructions per entry, paid once when this module is loaded.
local dischargeCurveTable = {
    0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
    0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
    0,   0,   0,   0,   1,   1,   1,   1,   1,   1,   1,
    1,   1,   1,   2,   2,   2,   2,   3,   3,   3,   4,
    4,   5,   5,   6,   7,   7,   8,   9,  10,  12,  13,
   14,  16,  17,  19,  21,  23,  25,  28,  30,  33,  35,
   38,  41,  44,  47,  50,  53,  56,  59,  62,  65,  67,
   70,  72,  75,  77,  79,  81,  83,  84,  86,  87,  88,
   90,  91,  92,  93,  93,  94,  95,  95,  96,  96,  97,
   97,  97,  98,  98,  98,  98,  99,  99,  99,  99,  99,
   99,  99,  99,  99,  99, 100, 100, 100, 100, 100, 100,
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function getSensor(name)
  if not Sensors or type(Sensors.getValue) ~= "function" then return nil end
  return Sensors.getValue(name)
end

-- Hand a computed value to the rest of this Lua state, under rfsuite.session.smartfuel.
--
-- Everything inside the suite that wants these two numbers runs in the same Lua state as the
-- code that computes them: the dashboard widget's telemetry read, the flight record, and the
-- tool's own audio path each drive this module through tasks/events/runtime.lua. Writing the
-- value out as a telemetry sensor and reading it straight back is therefore a detour through
-- the radio, and it costs what any detour through the sensor table costs -- a model write per
-- publication, and a value that has been through a sensor of precision 0.
--
-- The sensor is the export for everything OUTSIDE this state, which the hand-over cannot reach
-- and which has no other way to the value: logical switches, special functions, the stock
-- telemetry screens and the radio's own telemetry log. SmFt in particular is not interchangeable
-- with Bat% there, because the reserve is already applied on the way to it and not on the way to
-- Bat%. It is published only where the model asks for it -- see `publishSensors` above -- because
-- once it is no longer the transport it is a cost paid for a reader who may not exist.
--
-- The fuel percentage is handed over as it was computed. Consumption is handed over rounded,
-- as the sensor publishes it: it is a milliamp-hour count, and no consumer of it asks for a
-- fraction.
-- Both keys are written together, and a key the pass did not compute is written as nil. A
-- value that is no longer being produced must not shadow the sensor chain behind it: the local
-- source can be switched from voltage to current mid-session, and the consumption the voltage
-- path estimates then stops existing while the flight controller's own count carries on.
-- `board`: the figure is the flight controller's own SmartFuel, which a lost radio link does not restart.
local function handOver(fuel, consumption, unavailable, board)
  local session = getSession()
  if type(session) ~= "table" then return end
  local values = session.smartfuel
  if type(values) ~= "table" then
    values = {}
    session.smartfuel = values
  end
  values.fuel = fuel
  values.consumption = consumption
  values.board = board == true
  -- An explicitly invalid estimate must not fall back to the last published sensor value.
  -- Keep that absence through recovery's stabilization, until a new estimate is ready.
  if unavailable then
    values.unavailable = true
  elseif type(fuel) == "number" then
    values.unavailable = nil
  end
end

local function clearHandOver()
  local session = getSession()
  if type(session) == "table" then
    session.smartfuel = nil
  end
end

local function readFirmwareFuelValue()
  -- Avoid feedback loops: never use SmFt (smartfuel alias) as input for SmFt calculation.
  -- Prefer the direct FC fuel percentage, then the battery percentage sensor.
  local value = tonumber(getSensor("fuel"))
  if type(value) == "number" then
    return value, "fuel"
  end

  value = tonumber(getSensor("Bat%"))
  if type(value) == "number" then
    return value, "Bat%"
  end

  return nil, nil
end

local function resolveReservePercent(session, batteryConfig)
  -- Fix for issue #52: do not write back into batteryConfig here. The session's
  -- battery_config must keep what the flight controller reported so that
  -- loadFromSession on the Battery page can display the board's actual value
  -- rather than the substituted preference. SmartFuel only needs the resolved
  -- number locally and is not authoritative for the page's display.
  return Reserve.resolve(session, batteryConfig)
end

local function scaleField(raw, fallback, minValue, maxValue, scale)
  local value = tonumber(raw)
  if value == nil then return fallback end

  if scale and scale > 1 and maxValue and value > maxValue then
    local guard = 0
    while value > maxValue and guard < 4 do
      value = value / scale
      guard = guard + 1
    end
  end

  if minValue and value < minValue then value = minValue end
  if maxValue and value > maxValue then value = maxValue end
  return value
end

local FIRMWARE_SOURCE_MIN_API = { 12, 0, 9 }

local function readLegacyLocalSource(batteryPrefs)
  local source = batteryPrefs and tonumber(batteryPrefs.smartfuel_source) or nil
  if source == nil then
    source = batteryPrefs and tonumber(batteryPrefs.calc_local) or nil
  end
  return source
end

local function getFirmwareSource(session, cfg)
  local apiVersion = ApiVersion and ApiVersion.parse and ApiVersion.parse(session and session.apiVersion)
  if not (ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(apiVersion, FIRMWARE_SOURCE_MIN_API)) then
    return nil
  end
  local mode = cfg and tonumber(cfg.smartfuel_mode) or nil
  if mode == nil then
    local batteryConfig = session and session.battery_config
    mode = batteryConfig and tonumber(batteryConfig.smartfuelRemoteSource) or nil
  end
  return mode
end

local function pick(cfg, batteryPrefs, key)
  if cfg and cfg[key] ~= nil then return cfg[key] end
  if batteryPrefs and batteryPrefs[key] ~= nil then return batteryPrefs[key] end
  return nil
end

-- The configuration is a function of the thirteen values read at the top of getSmartConfig and of
-- nothing else, and they change only when a setting or the flight controller's configuration does
-- -- while the configuration is read on every wake that computes. So the values it was last built
-- from are kept here, and the table is rebuilt only when one of them differs. They are compared by
-- value, not by the identity of the tables they come from: the SmartFuel and battery pages write
-- into the session's tables in place. The kept table is returned itself, not a copy: a caller
-- reads it and must not write into it, or every later wake gets the changed configuration.
local configInputs = {
  apiVersion = false, mode = false, remoteSource = false, localSource = false, calcLocal = false,
  publish = false, voltageDropRate = false, chargeDropRate = false, sagGain = false,
  voltageFallLimit = false, fuelDropRate = false, stabilizeDelay = false, stableWindow = false,
}
local smartConfig = nil

local function getSmartConfig(session)
  local cfg = session and session.smartfuel_config or nil
  local batteryPrefs = session and session.modelPreferences and session.modelPreferences.battery or nil
  local batteryConfig = session and session.battery_config

  local apiVersion = session and session.apiVersion
  local mode = cfg and cfg.smartfuel_mode
  local remoteSource = batteryConfig and batteryConfig.smartfuelRemoteSource
  local localSource = batteryPrefs and batteryPrefs.smartfuel_source
  local calcLocal = batteryPrefs and batteryPrefs.calc_local
  local publish = batteryPrefs and batteryPrefs.smartfuel_publish
  local voltageDropRate = pick(cfg, batteryPrefs, "voltage_drop_rate")
  local chargeDropRate = pick(cfg, batteryPrefs, "charge_drop_rate")
  local sagGain = pick(cfg, batteryPrefs, "sag_gain")
  local voltageFallLimit = pick(cfg, batteryPrefs, "voltage_fall_limit")
  local fuelDropRate = pick(cfg, batteryPrefs, "fuel_drop_rate")
  local stabilizeDelay = pick(cfg, batteryPrefs, "stabilize_delay")
  local stableWindow = pick(cfg, batteryPrefs, "stable_window")

  local last = configInputs
  if smartConfig
    and last.apiVersion == apiVersion and last.mode == mode and last.remoteSource == remoteSource
    and last.localSource == localSource and last.calcLocal == calcLocal and last.publish == publish
    and last.voltageDropRate == voltageDropRate and last.chargeDropRate == chargeDropRate
    and last.sagGain == sagGain and last.voltageFallLimit == voltageFallLimit
    and last.fuelDropRate == fuelDropRate and last.stabilizeDelay == stabilizeDelay
    and last.stableWindow == stableWindow then
    return smartConfig
  end
  -- Gone before the values are noted: a pass stopped in between builds it again instead of going on with the old one.
  smartConfig = nil
  last.apiVersion, last.mode, last.remoteSource = apiVersion, mode, remoteSource
  last.localSource, last.calcLocal, last.publish = localSource, calcLocal, publish
  last.voltageDropRate, last.chargeDropRate, last.sagGain = voltageDropRate, chargeDropRate, sagGain
  last.voltageFallLimit, last.fuelDropRate = voltageFallLimit, fuelDropRate
  last.stabilizeDelay, last.stableWindow = stabilizeDelay, stableWindow

  local source = readLegacyLocalSource(batteryPrefs)
  if source == nil then source = 0 end

  voltageDropRate = tonumber(voltageDropRate)
  chargeDropRate = tonumber(chargeDropRate)

  -- The flight controller's voltage drop rate (mV/s) limits the CELL voltage, and 0 sets no limit
  -- (firmware smartfuel.c, slewDownLimit), so computeVoltageMode applies it per cell. The older
  -- voltage_fall_limit preference is a pack rate in V/s and keeps its own meaning.
  local voltageFallPerSecond = nil
  local voltageFallPerCell = voltageDropRate ~= nil
  if voltageFallPerCell then
    voltageFallPerSecond = voltageDropRate / 1000
  else
    voltageFallPerSecond = scaleField(voltageFallLimit, 0.05, 0, 1, 100)
  end
  -- Said when it changes: Smart.reset() drops the built configuration, and a reset can follow
  -- every wake while no cell count is known.
  if last.loggedFall ~= voltageFallPerSecond or last.loggedPerCell ~= voltageFallPerCell then
    last.loggedFall, last.loggedPerCell = voltageFallPerSecond, voltageFallPerCell
    logSmart("smart config: voltage fall " .. tostring(voltageFallPerSecond) .. " V/s "
      .. (voltageFallPerCell and "per cell" or "per pack"), "debug")
  end

  local fuelDropPerSecond = nil
  if chargeDropRate ~= nil then
    fuelDropPerSecond = chargeDropRate / 100
  else
    fuelDropPerSecond = scaleField(fuelDropRate, 1.0, 0, 50, 10)
  end

  smartConfig = {
    firmwareSource = getFirmwareSource(session, cfg),
    source = source,
    -- Whether the two sensors are published at all. Read from the model's own preferences and
    -- deliberately NOT through `pick`: `pick` lets the flight controller's SmartFuel
    -- configuration win, and what the radio exports to its own logical switches and telemetry
    -- screens is not the board's to decide.
    --
    -- Absent means ON: this is what the suite has always done, and the setting exists to turn
    -- it off rather than to turn it on. Only an explicit `false` stops the publication, so a
    -- store written before the setting existed keeps publishing and a warning a pilot has built
    -- on SmFt survives the update. Nothing inside the suite depends on it either way -- those
    -- consumers are served by the hand-over below.
    publishSensors = (batteryPrefs and batteryPrefs.smartfuel_publish) ~= false,
    stabilizeDelaySeconds = scaleField(stabilizeDelay, 1.5, 0, 10, 1000),
    stableWindowVolts = scaleField(stableWindow, 0.15, 0, 1, 100),
    voltageFallPerSecond = voltageFallPerSecond,
    voltageFallPerCell = voltageFallPerCell,
    fuelDropPerSecond = fuelDropPerSecond,
    sagGain = tonumber(sagGain) or 40
  }
  return smartConfig
end

-- What the estimate is configured from. In a flight that went on after a link loss the version and the model's settings
-- are put back (tasks/msp/runtime.lua). The flight controller's SmartFuel goes on with them. The suite's own estimate has
-- started since the loss without them, and taking them in would start it once more, under load: it goes on with what the
-- radio and the flight controller say until the landing. Second, for such a flight, whether the model publishes the sensors:
-- that changes nothing about the estimate, so it counts at once.
local withoutModel = {}
local function knownSession(session)
  if not (MspRuntime and type(MspRuntime.getState) == "function" and MspRuntime.getState().identityRestored == true) then
    return session
  end
  if (tonumber(getFirmwareSource(session, session.smartfuel_config)) or 0) > 0 then return session end
  withoutModel.smartfuel_config, withoutModel.battery_config = session.smartfuel_config, session.battery_config
  local own = session.modelPreferences and session.modelPreferences.battery
  return withoutModel, (own and own.smartfuel_publish) ~= false
end

-- Firmware with per-profile battery cells (tasks/msp/api/battery_config.lua, `hasProfileCells`)
-- reports the single cell count and cell voltage fields for the profile that was active when the
-- configuration was read, and every reader in this Lua state -- the fallback below, the voltage
-- callouts, the flight record, the dashboard -- reads those single fields. So once the
-- battery_profile sensor names another profile they are set from that profile's own values, which
-- is what the board reports for them from then on. The sensor carries the profile the board is
-- running: a change made while armed is applied by the board at disarm, and the sensor follows it
-- then. On firmware without the per-profile values nothing is changed.
local PROFILE_CELL_KEYS = {}
do
  local fields = { "batteryCellCount", "vbatmincellvoltage", "vbatmaxcellvoltage", "vbatfullcellvoltage", "vbatwarningcellvoltage" }
  for f = 1, #fields do
    local keys = {}
    for profile = 0, 5 do keys[profile] = fields[f] .. "_" .. profile end
    PROFILE_CELL_KEYS[fields[f]] = keys
  end
end

-- Once per profile and per read: a fresh read is a new table, and the Battery page sets the single
-- fields itself when it saves.
local function applyProfileCells(config, profile)
  if type(config) ~= "table" or config.hasProfileCells ~= true or config.cellsProfile == profile then return end
  for field, keys in pairs(PROFILE_CELL_KEYS) do
    local value = config[keys[profile]]
    if value ~= nil then config[field] = value end
  end
  -- The flight controller counts the pack again for another profile, by that one's cell voltages.
  if config.cellsProfile ~= nil then _G.rfsuite.session.boardCells = nil end
  config.cellsProfile = profile
end

local function getActivePackCapacity(session, batteryConfig)
  local packCapacity = tonumber(batteryConfig and batteryConfig.batteryCapacity) or 0
  local raw = getSensor("battery_profile")
  local profile = normalizeBatteryProfileIndex(raw)
  if session then
    session.activeBatteryType = profile
  end

  -- Only a live reading: the sensor reads 0 once the radio stops receiving it, and that names no
  -- profile.
  if batteryConfig and batteryConfig.hasProfileCells == true then
    raw = tonumber(raw)
    if raw and raw >= 1 and raw <= 6 then
      applyProfileCells(batteryConfig, profile)
      -- The battery and sources pages keep a second name for the configuration, and a page that
      -- set it before a later read can leave it naming an older table.
      local other = session and session.batteryConfig
      if other and other ~= batteryConfig then
        applyProfileCells(other, profile)
      end
    end
  end

  if profile ~= nil and batteryConfig then
    local profileCapacity = tonumber(batteryConfig["batteryCapacity_" .. tostring(profile)])
    if profileCapacity and profileCapacity > 0 then
      packCapacity = profileCapacity
    end
  end

  return packCapacity
end

local function getUsableCapacity(packCapacity, reserve)
  local safeReserve = Reserve.sanitize(reserve)
  local usable = packCapacity * (1 - safeReserve / 100)
  if usable < 10 then usable = packCapacity end
  return usable, safeReserve
end

local function fuelPercentageFromVoltage(voltage, cellCount, batteryConfig, reserve)
  if not cellCount or cellCount <= 0 then return nil end

  local minV = (tonumber(batteryConfig and batteryConfig.vbatmincellvoltage) or 330) / 100
  local fullV = (tonumber(batteryConfig and batteryConfig.vbatfullcellvoltage) or 410) / 100
  local safeReserve = Reserve.sanitize(reserve)

  local voltagePerCell = voltage / cellCount
  if voltagePerCell >= fullV then return 100 end
  if voltagePerCell <= minV then return 0 end

  local sigmoidMin = 3.00
  local sigmoidMax = 4.20
  local scaledV = sigmoidMin + (voltagePerCell - minV) / (fullV - minV) * (sigmoidMax - sigmoidMin)
  scaledV = clamp(scaledV, sigmoidMin, sigmoidMax)
  local index = math.floor((scaledV - sigmoidMin) / 0.01) + 1
  index = clamp(index, 1, #dischargeCurveTable)

  local rawPercent = dischargeCurveTable[index]
  return Reserve.applyPercent(rawPercent, safeReserve)
end

local function isArmed()
  if MspRuntime and type(MspRuntime.getState) == "function" then
    local mspState = MspRuntime.getState()
    if type(mspState) == "table" and mspState.lastArmed ~= nil then
      return mspState.lastArmed == true
    end
  end

  local armFlags = tonumber(getSensor("armflags"))
  if type(armFlags) == "number" then
    if bit32 and type(bit32.btest) == "function" then
      return bit32.btest(armFlags, 1)
    end
    return armFlags ~= 0
  end
  return false
end

local function updateVoltageStability(voltage, now, stableWindowVolts)
  if now < state.stabilizeUntil then
    return false
  end

  local samples = state.voltageSamples
  samples[#samples + 1] = voltage
  if #samples > 5 then
    table.remove(samples, 1)
  end

  if #samples < 5 then
    return false
  end

  local vmin = samples[1]
  local vmax = samples[1]
  for i = 2, #samples do
    local v = samples[i]
    if v < vmin then vmin = v end
    if v > vmax then vmax = v end
  end

  state.voltageStable = (vmax - vmin) <= stableWindowVolts
  return state.voltageStable
end

local function computeCurrentMode(voltage, cellCount, batteryConfig, usableCapacity, stabilized, reserve)
  local consumption = tonumber(getSensor("consumption"))
  if not consumption then
    if not stabilized then return nil end
    return fuelPercentageFromVoltage(voltage, cellCount, batteryConfig, reserve)
  end

  if state.startConsumptionOffset == nil then
    -- Wait for stable voltage before estimating starting capacity
    if not stabilized then
       return nil
    end
    
    local startPercent = fuelPercentageFromVoltage(voltage, cellCount, batteryConfig, reserve) or 100
    state.startFuelPercent = startPercent
    local estimatedUsed = usableCapacity * (1 - startPercent / 100)
    state.startConsumptionOffset = consumption - estimatedUsed
    logSmart("smart capture: voltage=" .. string.format("%.2f", voltage) .. " (cell=" .. string.format("%.2f", voltage/cellCount) .. ") start=" .. tostring(roundInt(startPercent)) .. "% offset=" .. tostring(roundInt(state.startConsumptionOffset)), "info")
  end

  if usableCapacity <= 0 then
    return nil
  end

  local used = consumption - state.startConsumptionOffset
  local percentUsed = (used / usableCapacity) * 100
  local remaining = clamp(100 - percentUsed, 0, 100)
  return remaining
end

local function computeVoltageMode(now, voltage, cellCount, batteryConfig, usableCapacity, cfg, armed, reserve)
  if not state.voltageStable then return nil, nil end

  local previousVoltage = state.lastFilteredVoltage
  local dt = 0
  if state.lastTimestamp then
    dt = now - state.lastTimestamp
    if dt < 0 then dt = 0 end
  end

  local filteredVoltage = voltage
  if previousVoltage then
    local sagFactor = 1.0 - math.max(0, math.min(0.5, (cfg.sagGain or 40) / 100 * 0.5))
    if cfg.voltageFallPerCell then
      -- A per-cell rate on the pack voltage: cellCount times the cell's limit. 0 is no limit.
      if voltage < previousVoltage and cfg.voltageFallPerSecond > 0 then
        local maxDrop = dt * cfg.voltageFallPerSecond * cellCount * sagFactor
        filteredVoltage = math.max(voltage, previousVoltage - maxDrop)
      end
    else
      local maxDrop = dt * cfg.voltageFallPerSecond * sagFactor
      if voltage < previousVoltage then
        filteredVoltage = math.max(voltage, previousVoltage - maxDrop)
      end
    end
  end

  local targetPercent = fuelPercentageFromVoltage(filteredVoltage, cellCount, batteryConfig, reserve)
  if type(targetPercent) ~= "number" then
    return nil, nil
  end

  local targetConsumption = usableCapacity * (100 - targetPercent) / 100
  if state.virtualConsumption == nil then
    state.virtualConsumption = targetConsumption
  elseif armed and dt > 0 then
    local maxIncrease = dt * cfg.fuelDropPerSecond * usableCapacity / 100
    if targetConsumption > state.virtualConsumption then
      state.virtualConsumption = math.min(targetConsumption, state.virtualConsumption + maxIncrease)
    end
  end

  local percent = 100 - (state.virtualConsumption / usableCapacity * 100)
  percent = clamp(percent, 0, 100)

  state.lastFilteredVoltage = filteredVoltage
  state.lastTimestamp = now
  return percent, state.virtualConsumption
end

local function publishTelemetryValue(sid, value, unit, sensorName, cacheValueKey, cachePushKey)
  if type(setTelemetryValue) ~= "function" then return end
  if type(value) ~= "number" then return end

  local now = nowSeconds()
  local stale = (now - (state[cachePushKey] or 0)) >= FORCE_REFRESH_INTERVAL
  local rounded = roundInt(value)
  local previous = state[cacheValueKey]

  if previous ~= rounded or stale then
    setTelemetryValue(sid, 0, 0, rounded, unit, 0, sensorName)
    state[cacheValueKey] = rounded
    state[cachePushKey] = now
  end
end

local function takeLoaded()
  if ApiVersion ~= loaded[4] then
    -- Built from the version check too, which is not among the values it is compared by. Dropped first,
    -- so that a call stopped in between finds the two still different and does both again.
    smartConfig = nil
    versionCameLate = true
    ApiVersion = loaded[4]
  end
  Sensors, MspRuntime, Log, Reserve = loaded[1], loaded[2], loaded[3], loaded[5]
end

-- Asks for one module that is not loaded yet and returns true, or returns false where none is due.
--
-- One module per wakeup. In the widget the dashboard loads three of the five at its top level
-- and the MSP runtime's version read loads lib/api_version.lua, so those slots are normally
-- memoizer lookups. What still compiles here is lib/smartfuel_reserve.lua, which otherwise
-- only the tool's pages load, and without the memoizer every slot would. One per call keeps
-- that compile in a call of its own, as tasks.lua does with its modules.
--
-- The missing ones are asked for in turn, so one that is not on the card does not keep the others
-- from being asked for. Where to go on and the wait are set before the load, which may raise. The
-- instruction limit can stop the call at any line, so nothing here counts on two lines having run
-- together: what is there is read from `loaded`, and taken from it again on every step.
local function loadStep(now)
  if not firstRound and (retriedLastCall or now < loadRetryAt) then
    retriedLastCall = false
    return false
  end
  takeLoaded()
  local i = nextModule
  for _ = 1, #MODULES do
    if not loaded[i] then break end
    i = i % #MODULES + 1
  end
  if loaded[i] then
    allLoaded = true
    return false
  end
  local again = not firstRound
  retriedLastCall = again
  loadRetryAt = now + LOAD_RETRY_SECONDS
  if i == #MODULES then firstRound = false end
  nextModule = i % #MODULES + 1

  local mod = loadModule(MODULES[i])
  if not mod then return true end
  loaded[i] = mod
  takeLoaded()
  if again then logSmart("smart: " .. MODULES[i] .. " loaded after a failed attempt", "info") end
  return true
end

function Smart.wakeup()
  if not allLoaded and loadStep(nowSeconds()) then return end
  -- The other three are done without while they are missing.
  if not Sensors then return end
  if not Reserve then return end

  local session = getSession()
  if type(session) ~= "table" or session.isConnected ~= true then
    Smart.reset()
    return
  end

  local now = nowSeconds()
  if (now - lastWake) < wakeInterval then
    return
  end
  lastWake = now

  local batteryConfig = session.battery_config
  if type(batteryConfig) ~= "table" then
    Smart.reset()
    handOver(nil, nil, true)
    return
  end

  local known, publishes = knownSession(session)
  local cfg = getSmartConfig(known)
  if publishes == nil then publishes = cfg.publishSensors end
  local sourceMode = tonumber(cfg.source) or 0
  local firmwareSource = tonumber(cfg.firmwareSource)
  local firmwareActive = type(firmwareSource) == "number" and firmwareSource > 0
  local packCapacity = getActivePackCapacity(session, batteryConfig)
  -- A configured count of 0 is the board's auto-detect, and the count it then detects when the pack
  -- is plugged in is its Cel# sensor. That sensor reads nil while the radio is still searching for
  -- it and 0 before the board has latched a count, so the last count it gave is kept over such a
  -- gap: the count is part of the reset signature below, and a gap that changed it would restart
  -- the estimate. The kept count goes with the pack voltage and with the connection.
  local cellCount = tonumber(batteryConfig.batteryCellCount)
  if not cellCount or cellCount <= 0 then
    local sensed = tonumber(getSensor("battery_cell_count"))
    if sensed and sensed > 0 then state.sensedCellCount = sensed end
    cellCount = state.sensedCellCount or 0
  end

  local voltage = tonumber(getSensor("voltage"))
  
  -- Neither a configured nor a detected count: infer only with the board's valid maximum.
  -- BATTERY_CONFIG carries centivolts, in the firmware's 1.00..5.00 V range. A missing or
  -- invalid maximum is not a chemistry default, and must not leave the old estimate visible.
  if not firmwareActive and cellCount <= 0 then
    local maxCellV = tonumber(batteryConfig.vbatmaxcellvoltage)
    if not (maxCellV and maxCellV >= 100 and maxCellV <= 500) then
      Smart.reset()
      handOver(nil, nil, true)
      return
    end
    if voltage and voltage > 2 then
      cellCount = math.max(1, math.floor((voltage / (maxCellV / 100)) + 0.5))
    end
  end

  local reserve = resolveReservePercent(known, batteryConfig)
  local usableCapacity = getUsableCapacity(packCapacity, reserve)

  if not firmwareActive and (usableCapacity <= 0 or cellCount <= 0) then
    return
  end

  -- The estimate restarts when any of these differs from the values it was started with. Compared
  -- field by field: joining them into a string to compare cost a table and seven strings on every
  -- wake that got this far.
  local minCellVoltage = tonumber(batteryConfig.vbatmincellvoltage) or 0
  local fullCellVoltage = tonumber(batteryConfig.vbatfullcellvoltage) or 0
  local signature = state.batterySignature
  if versionCameLate then
    -- Without the module there was no source, and one of 0 now is the suite's own estimate as well: it goes
    -- on. Only here: after a link lost in flight the same change has to start it again.
    if signature.firmwareSource == nil and firmwareSource == 0 then signature.firmwareSource = 0 end
    versionCameLate = false
  end
  if not state.signatureValid
    or signature.firmwareSource ~= firmwareSource
    or signature.sourceMode ~= sourceMode
    or signature.cellCount ~= cellCount
    or signature.packCapacity ~= packCapacity
    or signature.reserve ~= reserve
    or signature.minCellVoltage ~= minCellVoltage
    or signature.fullCellVoltage ~= fullCellVoltage then
    signature.firmwareSource = firmwareSource
    signature.sourceMode = sourceMode
    signature.cellCount = cellCount
    signature.packCapacity = packCapacity
    signature.reserve = reserve
    signature.minCellVoltage = minCellVoltage
    signature.fullCellVoltage = fullCellVoltage
    state.signatureValid = true
    state.stabilizeUntil = now + cfg.stabilizeDelaySeconds
    resetComputedState()
    logSmart("smart reset source=" .. tostring(sourceMode) .. " cap=" .. tostring(packCapacity), "info")
  end

  if not firmwareActive then
    if not voltage or voltage <= 2 then
      state.sensedCellCount = nil
      resetComputedState()
      return
    end
  end

  local stabilized = false
  local armed = false
  if not firmwareActive then
    stabilized = updateVoltageStability(voltage, now, cfg.stableWindowVolts)
    armed = isArmed()
  end

  local fuelPercent = nil
  local virtualConsumption = nil
  if firmwareActive then
    local rawFuel, rawFuelSource = readFirmwareFuelValue()
    fuelPercent = Reserve.applyPercent(rawFuel, reserve)
    if type(fuelPercent) ~= "number" then
      if (now - (state.lastFirmwareFuelMissingLog or 0)) >= 5.0 then
        state.lastFirmwareFuelMissingLog = now
        logSmart("smart firmware fuel missing (reserve=" .. tostring(reserve) .. ")", "warn")
      end
    elseif (state.lastFirmwareFuelMissingLog or 0) ~= 0 then
      logSmart("smart firmware fuel recovered from " .. tostring(rawFuelSource) .. " raw=" .. tostring(rawFuel), "info")
      state.lastFirmwareFuelMissingLog = 0
    end
  else
    if sourceMode == 1 then
      fuelPercent, virtualConsumption = computeVoltageMode(now, voltage, cellCount, batteryConfig, usableCapacity, cfg, armed, reserve)
    elseif sourceMode == 2 then
      local voltagePercent, currentPercent
      voltagePercent = computeVoltageMode(now, voltage, cellCount, batteryConfig, usableCapacity, cfg, armed, reserve)
      if voltagePercent == nil and state.virtualConsumption ~= nil then
        voltagePercent = clamp(100 - state.virtualConsumption / usableCapacity * 100, 0, 100)
      end
      if tonumber(getSensor("consumption")) ~= nil then
        currentPercent = computeCurrentMode(voltage, cellCount, batteryConfig, usableCapacity, stabilized, reserve)
      end
      if voltagePercent ~= nil and currentPercent ~= nil then
        fuelPercent = math.min(voltagePercent, currentPercent)
      else
        fuelPercent = voltagePercent or currentPercent
      end
    else
      fuelPercent = computeCurrentMode(voltage, cellCount, batteryConfig, usableCapacity, stabilized, reserve)
    end
  end

  -- Behind the last of the reads: where the stream has ended among them, the level handed over before stands.
  if _G.rfsuite.streamGone then return end

  local percent = nil
  if type(fuelPercent) == "number" then
    percent = clamp(fuelPercent, 0, 100)
    if publishes then
      publishTelemetryValue(APPID_SMARTFUEL, percent, UNIT_PERCENT or 0, SENSOR_NAME_SMARTFUEL, "lastFuelValue", "lastFuelPush")
    end
  end

  -- SmCp carries the virtual consumption computed in voltage mode and nothing else. On the other
  -- paths the value would be the consumption the flight controller already publishes, so the
  -- sensor would spend a second slot -- and one model write per push -- on a copy of it.
  local consumed = nil
  if type(virtualConsumption) == "number" and virtualConsumption >= 0 then
    local mah = math.max(0, virtualConsumption)
    consumed = roundInt(mah)
    if publishes then
      publishTelemetryValue(APPID_SMARTCONSUMPTION, mah, UNIT_MAH or 0, SENSOR_NAME_SMARTCONSUMPTION,
        "lastConsumptionValue", "lastConsumptionPush")
    end
  end

  -- An invalid count inference publishes explicit absence above. Other early returns,
  -- including the cadence guard, keep the hand-over until the next computing wakeup.
  handOver(percent, consumed, nil, firmwareActive)
end

function Smart.reset()
  clearHandOver()
  state.signatureValid = false
  smartConfig = nil
  state.stabilizeUntil = 0
  state.lastFuelValue = nil
  state.lastFuelPush = 0
  state.lastConsumptionValue = nil
  state.lastConsumptionPush = 0
  state.lastFirmwareFuelMissingLog = 0
  state.sensedCellCount = nil
  resetComputedState()
end

return Smart
