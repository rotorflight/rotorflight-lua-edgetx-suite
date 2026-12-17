if type(_G) == "table" and type(_G.__rfsuite_msp_runtime_module) == "table" then
  return _G.__rfsuite_msp_runtime_module
end

local Runtime = {}

-- The runtime's own reads are filed under a client of their own, so that a page giving up, or
-- closing, cannot take the link's version and identity reads down with it.
local HOUSEKEEPING_CLIENT = "msp-runtime"

local function loadModule(path)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then
    return nil
  end
  local ok, mod = pcall(chunk)
  if not ok then
    return nil
  end
  return mod
end

local DetectProtocol = nil
local CommonModule = nil
local QueueModule = nil
local ApiVersionApi = nil
local FcVersionApi = nil
local UidApi = nil
local Log = nil
local Version = nil
local ApiVersion = nil
local ModelPreferences = nil
local Armed = nil
local armedLoadFailureLogged = false
local armedLoadBackoffUntil = 0
local consecutiveArmedLoadFailures = 0

local state = {
  initialized = false,
  available = false,
  protocol = nil,
  isSimulator = false,
  queue = nil,
  clients = {},
  values = {
    apiVersion = "",
    fcVersion = "",
    rfVersion = "",
    mcuId = nil,
    modelPreferences = nil,
    modelPreferencesFile = nil
  },
  unsupportedApi = false,
  -- The version a refused board answered with. Kept apart from `values.apiVersion`, which the
  -- refusal resets to "0" like any disconnect, so the notices can still name it.
  refusedApiVersion = nil,
  limitedApi = false,
  unsupportedApiLogged = false,
  _disconnectHandled = false,
  requestBackoffUntil = 0,
  consecutiveApiVersionFailures = 0,
  consecutiveUidFailures = 0,
  mspLastError = nil,
  mspErrorKind = nil,
  mspLastErrorAt = 0,
  pendingVersionRead = true,
  pendingUidRead = true,
  -- True once this link's UID read has an outcome: answered, answered without a UID, given up
  -- after its retries, or not possible at all. The onconnect `uid` task waits on it instead of
  -- sending a read of its own. "Given up" and "without a UID" mean at least once, not for good:
  -- the read is re-armed after its backoff, and a later answer still reaches the session through
  -- applyModelPreferencesForMcu() and publish().
  uidReadSettled = false,
  versionReadCompleted = false,
  lastArmed = nil,
  lastConnected = nil,
  -- Whether this link's armed state is known: a current reading of the arming flags or the System
  -- Status word has arrived since the link came up, or ARMED_STATE_WAIT_SECONDS have passed without
  -- one. Nothing is sent before -- not the core reads, and (tasks/events/runtime.lua) no connect
  -- task -- so a craft that is already armed when the link comes up gets no MSP at all.
  armedKnown = false,
  linkUpAt = nil,
  -- The last current reading said armed; polled until lib/armed.lua says the same.
  readingArmed = false,
  -- What was known about the board when the link was lost while the craft was armed: versions, MCU id
  -- and model settings. Put aside, not published; see settleIdentity().
  heldIdentity = nil,
  -- The values in use were put back for a flight that went on; this link's board has not been asked.
  identityRestored = false,
  -- The identity `session.signature` was last built from; see publish().
  signatureApiVersion = nil,
  signatureMcuId = nil
}

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then
      return value / 100
    end
  end
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock()
  end
  return 0
end

-- The logging core's tagged emitter, bound on first use: the default level and the
-- console flag are lib/log.lua's, and this file states only its tag.
local taggedLog = nil
local function log(msg, level)
  if not taggedLog then
    if not Log then Log = loadModule("lib/log.lua") end
    if not (Log and type(Log.tagged) == "function") then return end
    taggedLog = Log.tagged("rfsuite.msp")
  end
  taggedLog(msg, level)
end

-- The transport does not load the log module itself -- it takes what it needs through the
-- options table, the same way it takes `common` -- so the three below are injected beside
-- `log` in the constructor at the bottom of this file.
--
-- `logf` differs from `log` in where the string is built: `log` takes a finished one, so its
-- caller concatenates whether or not anything is emitted. On the send path that happens on
-- every request and every retry, at `debug_level = off`, on every radio.
local function logf(level, fmt, ...)
  if not Log then
    Log = loadModule("lib/log.lua")
  end
  if Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.msp", level, fmt, ...)
  end
end

-- For the sites where GATHERING the arguments is the cost, which is what a hex dump of a
-- response buffer is. They ask first and build second.
local function logWanted(level)
  if not Log then
    Log = loadModule("lib/log.lua")
  end
  return Log ~= nil and type(Log.wanted) == "function" and Log.wanted(level) == true
end

local function logHex(buf, limit)
  if Log and type(Log.hex) == "function" then
    return Log.hex(buf, limit)
  end
  return "-"
end

local function ensureBaseDeps()
  if not DetectProtocol then
    DetectProtocol = loadModule("tasks/msp/protocols.lua")
  end
  if not CommonModule then
    CommonModule = loadModule("tasks/msp/common.lua")
  end
  if not QueueModule then
    QueueModule = loadModule("tasks/msp/queue.lua")
  end
end

local function ensureVersionDeps()
  if not ApiVersionApi then
    ApiVersionApi = loadModule("tasks/msp/api/api_version.lua")
  end
  if not FcVersionApi then
    FcVersionApi = loadModule("tasks/msp/api/fc_version.lua")
  end
  if not Version then
    Version = loadModule("lib/version.lua")
  end
  if not ApiVersion then
    ApiVersion = loadModule("lib/api_version.lua")
  end
  return ApiVersionApi ~= nil and FcVersionApi ~= nil and Version ~= nil and ApiVersion ~= nil
end

local function ensureUidDep()
  if not UidApi then
    UidApi = loadModule("tasks/msp/api/uid.lua")
  end
  if not ModelPreferences then
    ModelPreferences = loadModule("lib/model_preferences.lua")
  end
  return UidApi ~= nil and ModelPreferences ~= nil
end

local function ensureRootState()
  _G.rfsuite = _G.rfsuite or {}
  _G.rfsuite.session = _G.rfsuite.session or {}
  _G.rfsuite.diagnostics = _G.rfsuite.diagnostics or {}
end

-- The request facade is loaded once, on the first publish, and never again whether it loaded or
-- not. It is loaded here rather than at the top of this file because it loads this module in
-- turn: by the time anything publishes, both are past their own chunk and the lookup is a table
-- read.
local serviceLoadAttempted = false

local function publishService()
  if serviceLoadAttempted then
    return
  end
  serviceLoadAttempted = true

  local Service = loadModule("tasks/msp/service.lua")
  if type(Service) == "table" then
    _G.rfsuite.msp = Service
  end
end

local function computeFblConnected(s)
  local target = s or state
  if type(target) ~= "table" then return false end
  return (target.lastConnected == true)
    and (target.versionReadCompleted == true)
    and (not target.unsupportedApi)
    and (type(target.values) == "table" and type(target.values.apiVersion) == "string" and target.values.apiVersion ~= "" and target.values.apiVersion ~= "0")
end

local function publish()
  ensureRootState()
  publishService()
  local session = _G.rfsuite.session
  local diagnostics = _G.rfsuite.diagnostics

  local isFblConnected = computeFblConnected(state)

  session.fblConnected = isFblConnected
  session.rawRfConnected = state.lastConnected == true
  session.apiVersion = state.values.apiVersion
  session.fcVersion = state.values.fcVersion
  session.rfVersion = state.values.rfVersion
  session.mcu_id = state.values.mcuId
  if state.values.mcuId == nil then
    session.modelPreferences = nil
    session.modelPreferencesFile = nil
  elseif session.modelPreferences == nil then
    -- The path first: the table is what this asks for.
    session.modelPreferencesFile = state.values.modelPreferencesFile
    session.modelPreferences = state.values.modelPreferences
  end
  -- Which board the session's values came from. Pages keep what they read for as long as this
  -- stays the same and read again when it changes, so it names the board rather than the link:
  -- it moves when a flight controller identifies itself with another API version or MCU id, and
  -- stays put while none is identified, so a link that drops and comes back to the same board
  -- does not discard edits that have not been saved yet.
  local apiVersion = state.values.apiVersion
  local mcuId = state.values.mcuId
  if mcuId ~= nil and apiVersion ~= nil and apiVersion ~= "" and apiVersion ~= "0" then
    if mcuId ~= state.signatureMcuId or apiVersion ~= state.signatureApiVersion
      or session.signature == nil then
      state.signatureMcuId = mcuId
      state.signatureApiVersion = apiVersion
      session.signature = tostring(apiVersion) .. ":" .. tostring(mcuId)
    end
  end
  session.apiSupported = not state.unsupportedApi
  session.refusedApiVersion = state.refusedApiVersion
  session.apiLimited = state.limitedApi == true
  session.mspLastError = state.mspLastError
  session.mspLastErrorAt = state.mspLastErrorAt
  session.mspErrorKind = state.mspErrorKind
  session.telemetryType = state.protocol
  diagnostics.fblConnected = isFblConnected
  diagnostics.rawRfConnected = state.lastConnected == true
  diagnostics.apiVersion = state.values.apiVersion
  diagnostics.fcVersion = state.values.fcVersion
  diagnostics.rfVersion = state.values.rfVersion
  diagnostics.mcu_id = state.values.mcuId
  diagnostics.apiSupported = not state.unsupportedApi
  diagnostics.apiLimited = state.limitedApi == true
  diagnostics.mspLastError = state.mspLastError
  diagnostics.mspLastErrorAt = state.mspLastErrorAt
  diagnostics.mspErrorKind = state.mspErrorKind
end

-- Whether the session still holds what the last publish() left there, for the two fields that
-- are written over from outside this file while the link stays up: Events.reset() sets
-- `session.fblConnected` to false (the tool's close sequence, which goes on ticking this runtime),
-- and the onconnect `uid` task's reset clears `session.mcu_id` with the model preferences. Neither
-- touches `diagnostics.fblConnected`, which publish() writes beside it. Every other writer of a
-- published field outside this file writes a value publish() would not change, or one it leaves
-- alone itself (`modelPreferences` while it is set).
local function publishedStateIntact()
  local root = _G.rfsuite
  local session = root and root.session
  local diagnostics = root and root.diagnostics
  if not session or not diagnostics then return false end
  return session.mcu_id == state.values.mcuId and session.fblConnected == diagnostics.fblConnected
end

local function setMspError(message, now, kind)
  state.mspLastError = tostring(message or "")
  state.mspLastErrorAt = now or nowSeconds()
  state.mspErrorKind = kind or (message and "error" or nil)
end

-- A reply that broke off is asked for again at once only where the firmware answers a replacing
-- request from the start (MSP API 12.10 and later); see Queue:setResendOnBreak. `nil` turns it off.
local RESEND_ON_BREAK_API = { 12, 0, 10 }

local function setResendOnBreak(apiVersion)
  local queue = state.queue
  if type(queue) ~= "table" or type(queue.setResendOnBreak) ~= "function" then return end
  queue:setResendOnBreak(apiVersion ~= nil and ApiVersion ~= nil
    and ApiVersion.isAtLeast(apiVersion, RESEND_ON_BREAK_API) == true)
end

local function isApiVersionSupported(version)
  if type(version) ~= "string" or version == "" then
    return false
  end

  if not Version then
    Version = loadModule("lib/version.lua")
  end

  if not Version or type(Version.getSupportedMspApiVersions) ~= "function" then
    return true
  end

  local supported = Version.getSupportedMspApiVersions()
  if type(supported) ~= "table" then
    return true
  end

  for i = 1, #supported do
    if tostring(supported[i]) == version then
      return true
    end
  end

  return false
end

local function getOldestSupportedApiVersionParsed()
  if not Version then
    Version = loadModule("lib/version.lua")
  end
  if not ApiVersion then
    ApiVersion = loadModule("lib/api_version.lua")
  end
  if not Version or not ApiVersion then
    return nil
  end
  if type(Version.getSupportedMspApiVersions) ~= "function" or type(ApiVersion.parse) ~= "function" then
    return nil
  end

  local supported = Version.getSupportedMspApiVersions()
  if type(supported) ~= "table" or #supported == 0 then
    return nil
  end

  local oldest = nil
  for i = 1, #supported do
    local parsed = ApiVersion.parse(supported[i])
    if type(parsed) == "table" then
      if not oldest then
        oldest = parsed
      elseif ApiVersion.isAtLeast and ApiVersion.isAtLeast(oldest, parsed) then
        oldest = parsed
      end
    end
  end

  return oldest
end

local function isApiVersionLimitedCompatible(version)
  if type(version) ~= "string" or version == "" then
    return false
  end
  if not Version then
    Version = loadModule("lib/version.lua")
  end
  if not ApiVersion then
    ApiVersion = loadModule("lib/api_version.lua")
  end
  if not Version or not ApiVersion then
    return false
  end
  if type(ApiVersion.parse) ~= "function" or type(ApiVersion.isAtLeast) ~= "function" then
    return false
  end
  if type(Version.getLatestSupportedMspApiVersion) ~= "function" then
    return false
  end

  local current = ApiVersion.parse(version)
  local latest = ApiVersion.parse(Version.getLatestSupportedMspApiVersion())
  if type(current) ~= "table" or type(latest) ~= "table" then
    return false
  end

  local oldest = getOldestSupportedApiVersionParsed() or latest

  local currentMajor = tonumber(current[1]) or -1
  local latestMajor = tonumber(latest[1]) or -2
  return currentMajor == latestMajor
    and ApiVersion.isAtLeast(current, oldest)
end

local function isSimulator()
  if type(system) == "table" and type(system.getVersion) == "function" then
    local ok, info = pcall(system.getVersion)
    if ok and type(info) == "table" then
      local sim = info.simulation
      if sim ~= nil and sim ~= false and sim ~= 0 then
        return true
      end
    end
  end
  if type(getVersion) == "function" then
    local ok, _, fw = pcall(getVersion)
    if ok and type(fw) == "string" then
      local fwl = string.lower(fw)
      if string.find(fwl, "simu", 1, true) ~= nil then
        return true
      end
    end
  end
  return false
end

-- STAT / 5140 is the packed System Status word (CRSF / S.Port name), whose
-- bit 0 is ARMED like the arming flags' bit 0, so the same bit test applies.
local ARM_SOURCES = { "STAT", "5140", "ARM", "Arm", "ARMF", "ArmF" }

-- One source's value as the armed state, or nil for a value that says nothing.
local function armedFromValue(value)
  if type(value) == "number" then
    if type(bit32) == "table" and type(bit32.btest) == "function" then
      return bit32.btest(value, 1)
    end
    return value ~= 0
  end
  if type(value) == "boolean" then
    return value
  end
  if type(value) == "string" then
    local n = tonumber(value)
    if type(n) == "number" then
      return n ~= 0
    end
  end
  return nil
end

-- Match FLIGHT_CONFIRM_SECONDS in tasks/events/runtime.lua, which confirms a flight after a gap.
local FLIGHT_CONFIRM_SECONDS = 5.0
-- How long a new link waits for a current armed state before it sends anyway: a flight controller
-- that reports neither the arming flags nor the System Status word never answers the question.
local ARMED_STATE_WAIT_SECONDS = 5.0
local armedUncertainSinceTicks = nil

local function holdArmedWhileUncertain(now)
  if state.lastArmed ~= true then
    armedUncertainSinceTicks = nil
    return false
  end
  -- Compare in getTime() ticks so rounding seconds cannot delay the boundary by one tick.
  local ticks = math.floor(now * 100 + 0.5)
  if armedUncertainSinceTicks == nil then
    armedUncertainSinceTicks = ticks
  end
  return (ticks - armedUncertainSinceTicks) < FLIGHT_CONFIRM_SECONDS * 100
end

local function readArmedState(now)
  if not Armed then
    if now < armedLoadBackoffUntil then
      return holdArmedWhileUncertain(now)
    end
    Armed = loadModule("lib/armed.lua")
  end
  if type(Armed) ~= "table" or type(Armed.isArmed) ~= "function" then
    Armed = nil
    -- As for a failed UID module load, leave the read owed without hitting the card every tick.
    consecutiveArmedLoadFailures = consecutiveArmedLoadFailures + 1
    armedLoadBackoffUntil = now + math.min(30, 2 + consecutiveArmedLoadFailures * 2)
    if not armedLoadFailureLogged then
      armedLoadFailureLogged = true
      log("Armed reader unavailable; retrying after backoff", "warn")
    end
    return holdArmedWhileUncertain(now)
  end
  consecutiveArmedLoadFailures = 0

  local ok, armed = pcall(Armed.isArmed)
  if not ok then
    return holdArmedWhileUncertain(now)
  end
  if armed == true then
    armedUncertainSinceTicks = nil
    return true
  end
  if state.lastArmed == true then
    local okUncertain, uncertain = pcall(Armed.isUncertain)
    if not okUncertain or uncertain == true then
      return holdArmedWhileUncertain(now)
    end
  end
  armedUncertainSinceTicks = nil
  return false
end

--- The armed state off named radio sources, and whether it was written since the link last
--- came back.
--
-- getValue() answers a sensor that has stopped arriving with its last value, so once a lost link
-- returns, a reading can still be the armed state the craft had BEFORE the loss until a decoder
-- writes the sensor again. getSourceValue()'s second result tells the two apart: EdgeTX marks
-- every sensor old once the link stops streaming, and the next value written clears the mark.
-- Answers `armed, current`, `current` true only for a reading written since; nil where no source
-- answers or the radio has no getSourceValue().
-- tick() instead reads armflags through lib/armed.lua and holds its last armed state while
-- uncertain, until disarm is current or uncertainty lasts FLIGHT_CONFIRM_SECONDS with the link up.
-- Armed from any source with a current reading is armed: the word and the flags arrive in frames of
-- their own, and for a moment one can still say disarmed while the other already says armed. Failing
-- that, the first source with a current reading; failing one, the first with any reading, marked
-- old. An old row from before the link must not hide a current one.
local function readArmedSources()
  local getSrcV = _G.getSourceValue
  if type(getSrcV) ~= "function" then return nil end
  local oldArmed = nil
  local disarmed, disarmedCurrent = nil, nil
  for i = 1, #ARM_SOURCES do
    local ok, value, current = pcall(getSrcV, ARM_SOURCES[i])
    if ok and value ~= nil then
      local armed = armedFromValue(value)
      if armed ~= nil then
        if current ~= false then
          if armed then return true, current end
          if disarmed == nil then disarmed, disarmedCurrent = false, current end
        elseif oldArmed == nil then
          oldArmed = armed
        end
      end
    end
  end
  if disarmed ~= nil then return false, disarmedCurrent end
  if oldArmed ~= nil then return oldArmed, false end
  return nil
end

function Runtime.armedReading()
  local armed, current = readArmedSources()
  if armed == nil then return nil end
  return armed, current == true
end

local function isConnected()
  if state.isSimulator then
    return true
  end
  if type(getRSSI) ~= "function" then
    return true
  end
  local ok, rssi = pcall(getRSSI)
  if not ok or type(rssi) ~= "number" then
    return true
  end
  return rssi > 0
end

local function applyModelPreferencesForMcu(mcuId)
  if type(mcuId) ~= "string" or mcuId == "" then
    state.values.modelPreferences = nil
    state.values.modelPreferencesFile = nil
    if _G and _G.rfsuite and _G.rfsuite.session then
      _G.rfsuite.session.modelPreferences = nil
      _G.rfsuite.session.modelPreferencesFile = nil
    end
    return
  end

  if not ModelPreferences then
    ModelPreferences = loadModule("lib/model_preferences.lua")
  end

  if not ModelPreferences or type(ModelPreferences.loadByMcuId) ~= "function" then
    state.values.modelPreferences = nil
    state.values.modelPreferencesFile = nil
    return
  end

  local prefs, filePath = ModelPreferences.loadByMcuId(mcuId, true)
  state.values.modelPreferences = prefs
  state.values.modelPreferencesFile = filePath
  if _G and _G.rfsuite and _G.rfsuite.session then
    _G.rfsuite.session.modelPreferences = prefs
    _G.rfsuite.session.modelPreferencesFile = filePath
  end
end

-- The compact MSP-over-telemetry framing (version 3 in the status byte) is used with a board
-- whose API version is 12.10 or later (Rotorflight 4.7); every link starts in MSPv2, so the
-- version read itself works on any firmware. `nil` returns to MSPv2.
local COMPACT_FRAMING_API = { 12, 0, 10 }

local function setFraming(apiVersion)
  local common = state.common
  if type(common) ~= "table" or type(common.setProtocolVersion) ~= "function" then return end
  local compact = apiVersion ~= nil and ApiVersion ~= nil
    and ApiVersion.isAtLeast(apiVersion, COMPACT_FRAMING_API) == true
  common.setProtocolVersion(compact and 3 or 2)
end

-- How long the version read waits before asking the loader again for a module that did not load.
-- Short on purpose, and flat: this read holds the whole connection, so a failure that does not
-- last has to be recovered within about a second, while a module that keeps failing is asked
-- for once a second instead of on every tick.
local VERSION_DEPS_RETRY_SECONDS = 1

local function enqueueVersionReads(now)
  if not state.pendingVersionRead then
    return true
  end
  if not state.queue or not state.queue:isProcessed() then
    return true
  end
  if state.requestBackoffUntil and now < state.requestBackoffUntil then
    return true
  end

  if not ensureVersionDeps() then
    -- The loader does not remember a module that failed to load, so every call here asks it for
    -- the module again. The read stays owed and is tried again after a short wait; the link
    -- coming up again clears the wait. Not the board's failure, so neither its counter nor its
    -- notice is touched.
    state.requestBackoffUntil = now + VERSION_DEPS_RETRY_SECONDS
    return false
  end
  state.pendingVersionRead = false
  state.queue:add({
    client = HOUSEKEEPING_CLIENT,
    command = ApiVersionApi.command,
    simulatorResponse = ApiVersionApi.simulatorResponse,
    timeout = 1.5,
    maxRetries = 3,
    processReply = function(_, buf)
      local parsed = ApiVersionApi.parse(buf)
      if parsed and parsed.version then
        state.consecutiveApiVersionFailures = 0
        state.requestBackoffUntil = 0
        state.mspLastError = nil
        state.mspLastErrorAt = 0
        state.mspErrorKind = nil
        state.values.apiVersion = parsed.version
        local fullySupported = isApiVersionSupported(parsed.version)
        local limitedCompatible = (not fullySupported) and isApiVersionLimitedCompatible(parsed.version)
        state.unsupportedApi = not (fullySupported or limitedCompatible)
        state.refusedApiVersion = state.unsupportedApi and parsed.version or nil
        setResendOnBreak(parsed.version)
        state.limitedApi = limitedCompatible
        setFraming(parsed.version)
        if limitedCompatible then
          log("MSP API version " .. tostring(parsed.version) .. " accepted in limited compatibility mode", "warn")
        end
        if state.unsupportedApi and not state.unsupportedApiLogged then
          state.unsupportedApiLogged = true
          log("Unsupported MSP API version " .. tostring(parsed.version) .. " (supported: " .. tostring(Version and Version.getSupportedMspApiVersionsString and Version.getSupportedMspApiVersionsString() or "-") .. ")", "warn")
          state.queue:clear()
        end
      end
      state.versionReadCompleted = true
      publish()
    end,
    errorHandler = function(msg, reason)
      if reason == "cleared" then
        -- The request was taken off the queue, not refused by the board: nothing was sent, so
        -- there is no failure to count and no error to report. The read itself is still owed.
        -- enqueueVersionReads() clears this flag before it queues and consults nothing else, so
        -- without this line the handshake is over for the rest of the Lua state. It belongs
        -- here rather than beside any one caller of Queue:clear, because every caller has the
        -- same effect on this read: the armed gate in tick(), a developer page clearing the
        -- whole queue, and the unsupported-API path in the reply handler above.
        state.pendingVersionRead = true
        return
      end
      state.consecutiveApiVersionFailures = (state.consecutiveApiVersionFailures or 0) + 1
      local backoff = math.min(30, 2 + state.consecutiveApiVersionFailures * 2)
      state.requestBackoffUntil = nowSeconds() + backoff
      setMspError("No MSP reply from flight controller (cmd=1). Check that FEATURE_TELEMETRY is enabled and the MSP serial port is configured.", nowSeconds(), "no_reply")
      log("API_VERSION read failed repeatedly (no MSP reply); backoff " .. tostring(backoff) .. "s", "warn")
      state.pendingVersionRead = true
      publish()
    end
  })

  state.queue:add({
    client = HOUSEKEEPING_CLIENT,
    command = FcVersionApi.command,
    simulatorResponse = FcVersionApi.simulatorResponse,
    timeout = 1.5,
    maxRetries = 3,
    processReply = function(_, buf)
      local parsed = FcVersionApi.parse(buf)
      if parsed then
        state.values.fcVersion = parsed.fcVersion or state.values.fcVersion
        state.values.rfVersion = parsed.rfVersion or state.values.rfVersion
      end
      publish()
    end
  })
  
  return true
end

local function enqueueUidRead(now)
  if not state.pendingUidRead then
    return true
  end
  -- UID read must only be enqueued AFTER API version read has completed successfully.
  -- The API version determines whether the suite can communicate with the FC at all.
  if not state.versionReadCompleted or state.unsupportedApi then
    return true
  end
  if not state.values.apiVersion or state.values.apiVersion == "" or state.values.apiVersion == "0" then
    -- The version read finished without a version it could parse, and nothing reads it again
    -- on this link, so no UID read follows either.
    state.uidReadSettled = true
    return true
  end
  -- Unlike the version read, this one does not wait for an idle queue. The onconnect `uid` task
  -- waits on this read and holds the connect sequence behind it, so a page that keeps the queue
  -- busy would otherwise hold both. Queued behind that page's reads, it goes out in turn.
  if not state.queue then
    return true
  end
  if state.requestBackoffUntil and now < state.requestBackoffUntil then
    return true
  end
  if not ensureUidDep() then
    -- The loader does not remember a module that failed to load, so every call here goes back to
    -- the card for it, and rfsuite.require prints the failure again. The failure need not last --
    -- in a widget, a module whose execution runs into the CPU limit can load on a later pass -- so
    -- the read stays owed, but it waits out the same backoff as a read the board did not answer
    -- instead of retrying on every tick.
    state.consecutiveUidFailures = (state.consecutiveUidFailures or 0) + 1
    state.requestBackoffUntil = now + math.min(30, 2 + state.consecutiveUidFailures * 2)
    state.uidReadSettled = true
    return false
  end
  if not UidApi or type(UidApi.parse) ~= "function" then
    state.pendingUidRead = false
    state.uidReadSettled = true
    return true
  end

  state.pendingUidRead = false
  state.queue:add({
    client = HOUSEKEEPING_CLIENT,
    command = UidApi.command,
    simulatorResponse = UidApi.simulatorResponse,
    timeout = 1.5,
    maxRetries = 2,
    processReply = function(_, buf)
      local parsed = UidApi.parse(buf)
      if parsed and parsed.mcuId and parsed.mcuId ~= "" then
        state.consecutiveUidFailures = 0
        state.values.mcuId = tostring(parsed.mcuId)
        applyModelPreferencesForMcu(state.values.mcuId)
      else
        -- An answer that carries no UID identifies nothing, and the queue counts it as done, so
        -- its own retries never run. Treat it like a read the board did not answer: owed again
        -- after the same backoff. Settled stays true, as on a failure, so nothing that waits on
        -- this read holds the connect sequence for the retry.
        state.consecutiveUidFailures = (state.consecutiveUidFailures or 0) + 1
        local backoff = math.min(30, 2 + state.consecutiveUidFailures * 2)
        state.requestBackoffUntil = nowSeconds() + backoff
        state.pendingUidRead = true
        log("UID read answered without a UID (cmd=160); backoff " .. tostring(backoff) .. "s", "warn")
      end
      state.uidReadSettled = true
      publish()
    end,
    errorHandler = function(msg, reason)
      if reason == "cleared" then
        -- As for the API version read above: dropped rather than answered, so the read is still
        -- owed and the flag enqueueUidRead() gates on has to say so.
        state.pendingUidRead = true
        return
      end
      state.consecutiveUidFailures = (state.consecutiveUidFailures or 0) + 1
      local backoff = math.min(30, 2 + state.consecutiveUidFailures * 2)
      state.requestBackoffUntil = nowSeconds() + backoff
      state.pendingUidRead = true
      state.uidReadSettled = true
      log("UID read failed (cmd=160); backoff " .. tostring(backoff) .. "s", "warn")
      publish()
    end
  })
  
  return true
end

-- The id last: publish() shows the settings only beside an id, so a pass stopped while these are put back shows none.
local IDENTITY_FIELDS = { "apiVersion", "fcVersion", "rfVersion", "modelPreferencesFile", "modelPreferences", "mcuId" }

-- Puts the board's identity and the model's settings aside on a link lost while the craft was armed.
-- A second loss before the first is settled leaves what is there, which is whole: the values in use can
-- be half put back.
local function holdIdentity()
  if state.lastArmed ~= true or state.identityRestored == "ending" then
    state.heldIdentity = nil
    return
  end
  local values = state.values
  if state.heldIdentity ~= nil or values.apiVersion == "0" or values.apiVersion == "" then return end
  local held = {}
  for i = 1, #IDENTITY_FIELDS do held[IDENTITY_FIELDS[i]] = values[IDENTITY_FIELDS[i]] end
  -- A page or the dashboard can have put a newer table into the session than the one read here.
  local session = _G.rfsuite and _G.rfsuite.session
  if values.mcuId ~= nil and type(session) == "table" and session.mcu_id == values.mcuId
    and type(session.modelPreferences) == "table" then
    held.modelPreferences = session.modelPreferences
    held.modelPreferencesFile = session.modelPreferencesFile
  end
  state.heldIdentity = held
end

-- `identityRestored` is taken back by the caller, after the publish(): a pass stopped before that clears again.
local function clearIdentity()
  state.values.apiVersion = "0"
  state.values.fcVersion = "0"
  state.values.rfVersion = "0"
  state.values.mcuId = nil
  state.values.modelPreferences = nil
  state.values.modelPreferencesFile = nil
end

-- The identity goes with the link. Asked again on every pass without a link and where it comes back: a
-- pass stopped in doDisconnect() is not run a second time, and the id of the board before would stand
-- for the next one.
local function dropIdentityWithLink()
  local values = state.values
  if values.mcuId == nil and (values.apiVersion == "0" or values.apiVersion == "")
    and not state.identityRestored then return end
  -- With the identity back in flight, a read that still counted as done would pass for one of this link.
  state.versionReadCompleted = false
  holdIdentity()
  clearIdentity()
  publish()
  state.identityRestored = false
end

-- The settings put aside are older than the model's file: it was written while the link was away
-- (modelFileChanging). Read again on a pass without a link, else on one of its own before they are put
-- back: that pass is a dear one already. A stopped pass reads again, and so does the next one where the
-- card does not give the file. After HELD_READS of them the flight gets the older settings, for its alerts,
-- marked as unread so that the model's page does not save them over the file.
local HELD_READS = 20
local function readHeldSettings(held)
  if not ModelPreferences then ModelPreferences = loadModule("lib/model_preferences.lua") end
  local prefs, filePath
  if ModelPreferences and type(ModelPreferences.loadByMcuId) == "function" then
    prefs, filePath = ModelPreferences.loadByMcuId(held.mcuId, true)
  end
  if type(prefs) == "table" and prefs.loadError == nil then
    held.modelPreferences, held.modelPreferencesFile = prefs, filePath
  else
    held.reads = (held.reads or 0) + 1
    if held.reads < HELD_READS then return end
    if type(held.modelPreferences) == "table" then held.modelPreferences.loadError = "older than the file" end
  end
  -- A disconnect stopped between the id and the settings leaves the older table in the session, and publish()
  -- keeps a table that stands there.
  local session = _G.rfsuite and _G.rfsuite.session
  if type(session) == "table" and session.mcu_id == nil then session.modelPreferences = nil end
  held.fileChanged, held.reads = nil, nil
end

-- Decides on the identity put aside, once the link is back. Nothing can be asked of an armed craft,
-- so without this the alerts and the board's SmartFuel would be without their settings until the
-- landing. A reading received since the link came back that says armed is the same flight: a pack or
-- a board is not changed under an armed craft. Anything else -- disarmed, or no armed state for as
-- long as tick() holds the last one -- can be another craft, so the identity is dropped. Until then it
-- stays unpublished: nothing reads or saves the settings of a model that may be gone.
-- What was put back serves the flight only. With the disarm it goes as well, and the board is asked
-- who it is, as after any link loss in flight.
-- Answers the armed state for the rest of the tick: what put the settings back counts as armed there
-- too, also while lib/armed.lua has not caught up (readingArmed).
local function settleIdentity(armed)
  local reading, current = readArmedSources()
  -- The disarm ends it by the reading itself as well: tick() can hold the old armed state a little longer.
  -- "ending" first: a pass stopped below goes on with it, whatever the next reading says.
  if state.identityRestored == "ending"
    or state.identityRestored and (not armed or (reading == false and current == true)) then
    state.identityRestored = "ending"
    state.heldIdentity = nil
    clearIdentity()
    publish()
    state.identityRestored = false
    return armed
  end
  -- Still there after a pass stopped while putting it back: done again, but never without a current armed reading.
  local held = state.heldIdentity
  if held == nil then return armed end
  if held.fileChanged then
    readHeldSettings(held)
    return armed
  end
  if reading == true and current == true then
    state.identityRestored = true
    for i = 1, #IDENTITY_FIELDS do state.values[IDENTITY_FIELDS[i]] = held[IDENTITY_FIELDS[i]] end
    -- The session has had no settings since the loss. A table that stands there is an empty one a page has made for itself.
    local session = _G.rfsuite and _G.rfsuite.session
    if type(session) == "table" then session.modelPreferences = nil end
    publish()
    state.heldIdentity = nil
    state.readingArmed = true
    log("link back, still armed: the model's settings apply again", "info")
    return true
  end
  -- A current disarmed reading ends it at once, also while tick() still holds the old armed state.
  if (reading == false and current == true) or (not armed and state.armedKnown) then
    state.heldIdentity = nil
    log("link back, not armed: the board is identified anew", "debug")
  end
  return armed
end

-- `keepLink` is for a refusal rather than a loss: everything a disconnect does to the runtime's
-- own state still happens, but the link is NOT reported as gone.
--
-- Reporting it as gone while it is up is what made the unsupported-API path cycle. `tick`
-- compares `isConnected()` against `lastConnected`, so setting the latter to false on a live
-- link makes the very next tick a fresh CONNECT edge -- and that edge resets `unsupportedApi`,
-- `unsupportedApiLogged` and `_disconnectHandled`, i.e. exactly the three latches this path
-- depends on. The version is then read again, parses fine, is refused again, and the whole thing
-- repeats at MSP round-trip period with a queue clear and a warning every lap. Backoff cannot
-- catch it either: the read SUCCEEDS, so `processReply` zeroes the failure counters first.
local function doDisconnect(now, reason, keepLink)
  -- Make disconnect idempotent to avoid log spam when called repeatedly.
  if state._disconnectHandled then
    return
  end
  state._disconnectHandled = true
  -- A refused board keeps its link (keepLink), and no new link edge would start the wait again, so
  -- what is known about this link's armed state stays.
  if not keepLink then
    state.armedKnown = false
    state.linkUpAt = nil
    state.readingArmed = false
  end
  -- Ensure runtime reflects disconnected state.
  if not keepLink then
    state.lastConnected = false
    state.mspLastError = nil
    state.mspLastErrorAt = 0
    state.mspErrorKind = nil
    state.consecutiveApiVersionFailures = 0
    state.requestBackoffUntil = 0
  else
    if type(reason) == "string" and reason ~= "" then
      setMspError("Unsupported MSP API version " .. tostring(state.refusedApiVersion or "?"), now, "refused")
    end
  end

  if type(reason) == "string" and reason ~= "" then
    log("MSP link disconnected (" .. tostring(reason) .. ")", "info")
  else
    log("MSP link disconnected", "info")
  end
  if state.queue and type(state.queue.clear) == "function" then
    state.queue:clear()
  end
  -- Nothing read from the previous link may answer for the next one: a reconnect can be the
  -- same board after a reboot, a different profile, or a different board entirely.
  local cache = loadModule("tasks/msp/cache.lua")
  if type(cache) == "table" and type(cache.clear) == "function" then
    cache.clear()
  end
  -- The same holds for what the last PID profile reply said about the master gains
  -- (tasks/msp/api/pid_profile.lua): a reflashed board may no longer have them.
  local root = _G.rfsuite
  if type(root) == "table" and type(root.session) == "table" then
    root.session.hasMasterGain = nil
  end
  setFraming(nil)
  state.pendingVersionRead = true
  state.pendingUidRead = true
  -- A refusal (`keepLink`) is an outcome for the UID read as well: tick() stops at the
  -- unsupported-API check before enqueueUidRead() for as long as this link stays up, so no read
  -- follows, and the connect task waiting on this flag would otherwise wait out its timeout.
  state.uidReadSettled = keepLink == true
  setResendOnBreak(nil)
  state.versionReadCompleted = false
  state.limitedApi = false
  state.consecutiveApiVersionFailures = 0
  state.consecutiveUidFailures = 0
  state.requestBackoffUntil = 0
  if keepLink then state.heldIdentity = nil else holdIdentity() end
  clearIdentity()
  publish()
  state.identityRestored = false
end

local function initIfNeeded()
  if state.initialized then
    return state.available
  end

  ensureBaseDeps()

  state.isSimulator = isSimulator()
  state.protocol = type(DetectProtocol) == "function" and DetectProtocol() or nil

  local common = nil
  if state.protocol and CommonModule and type(CommonModule.new) == "function" then
    common = CommonModule.new(state.protocol)
  end

  if not common and not state.isSimulator then
    state.available = false
    state.initialized = true
    log("MSP transport unavailable (no CRSF/GHST/SP)", "warn")
    return false
  end

  state.common = common

  if not common then
    common = {
      sendRequest = function() end,
      processTxQ = function() end,
      pollReply = function() return nil end,
      clearTxBuf = function() end,
      clearRxBuf = function() end,
    }
  end

  if not QueueModule or type(QueueModule.new) ~= "function" then
    state.available = false
    state.initialized = true
    log("MSP queue module unavailable", "error")
    return false
  end

  state.queue = QueueModule.new(common, {
    log = log,
    logf = logf,
    wanted = logWanted,
    hex = logHex,
    isSimulator = state.isSimulator,
    maxRetries = state.protocol == "crsf" and 5 or 3,
    commandInterval = state.protocol == "crsf" and 0.15 or 0.25,
  })

  state.available = true
  state.initialized = true

  local proto = state.protocol or (state.isSimulator and "simulator") or "none"
  log("MSP runtime initialized via " .. tostring(proto), "info")
  publish()
  return true
end

--- Name the client that a request is filed under when its caller does not name one.
--
-- The pages reach the queue through getState() and queue their reads directly, and not one of
-- them says who it is. Rather than every call site having to be changed, the host names the
-- caller once when the screen changes: whatever is queued from then on belongs to the page that
-- is up, and clearing that client is enough to take its work back.
--
-- Brings the runtime up, because the queue it writes to does not exist before that.
function Runtime.setDefaultClient(clientId)
  if not initIfNeeded() then
    return false
  end
  if not state.queue then
    return false
  end
  state.queue.defaultClient = tostring(clientId or "default")
  return true
end

--- Drop a client's queued reads and leave its writes alone.
--
-- For a page that is being torn down. Its reads exist to fill widgets that are about to be
-- destroyed, and a reply arriving afterwards runs a processReply that closes over them. Its
-- writes are a different thing: those are changes asked of the flight controller, and they are
-- still wanted when nobody is looking at the page that asked for them.
function Runtime.dropClientReads(clientId)
  if clientId == nil then
    return false
  end
  if not state.queue or type(state.queue.clear) ~= "function" then
    return false
  end
  state.queue:clear(tostring(clientId), { keepWrites = true })
  return true
end

function Runtime.attach(clientId)
  local id = tostring(clientId or "unknown")
  state.clients[id] = true
  initIfNeeded()
end

function Runtime.detach(clientId)
  local id = tostring(clientId or "unknown")
  local wasAttached = state.clients[id] == true
  state.clients[id] = nil
  -- A client that has gone is not there to be told about its requests any more, and its reply
  -- handlers close over state it is in the middle of tearing down. Its queued work goes with
  -- it; work belonging to anything still attached keeps its place in the queue.
  if wasAttached and state.queue and type(state.queue.clear) == "function" then
    state.queue:clear(id)
  end
end

--- Put a message on the queue without handing out the queue itself.
--
-- Callers inside this package reach the queue through getState(), which returns the live state
-- table and everything in it. That is more than a caller outside the package should be given,
-- and more than one inside needs: queueing is the whole of what they do with it.
--
-- Returns false when the runtime could not be brought up, so a caller can tell "not sent" from
-- "sent and unanswered" instead of waiting for a reply that was never asked for.
function Runtime.enqueue(message)
  if type(message) ~= "table" then
    return false
  end
  if not initIfNeeded() then
    return false
  end
  if not state.queue or type(state.queue.add) ~= "function" then
    return false
  end
  state.queue:add(message)
  return true
end

--- Drop one queued message, named by its client and the id that client gave it.
function Runtime.cancel(clientId, requestId)
  if not state.queue or type(state.queue.cancel) ~= "function" then
    return false
  end
  return state.queue:cancel(clientId, requestId) == true
end

function Runtime.tick()
  if not initIfNeeded() then
    return false
  end

  local now = nowSeconds()
  local connected = isConnected()
  local linkCameUp = false

  if state.lastConnected ~= connected then
    if connected then
      dropIdentityWithLink()
      linkCameUp = true
      -- Reset disconnect guard when link becomes active again
      state._disconnectHandled = false
      -- Re-negotiate API support on each fresh connect.
      state.unsupportedApi = false
      state.refusedApiVersion = nil
      state.limitedApi = false
      state.unsupportedApiLogged = false
      state.mspLastError = nil
      state.mspLastErrorAt = 0
      state.mspErrorKind = nil
      state.consecutiveApiVersionFailures = 0
      state.requestBackoffUntil = 0
      log("MSP link connected", "info")
      state.pendingVersionRead = true
      state.pendingUidRead = true
      state.uidReadSettled = false
      state.armedKnown = false
      state.linkUpAt = now
      state.readingArmed = false
      -- Last: a pass stopped in the lines above does them again, and the settings put aside are not
      -- judged by what was known about the link before.
      state.lastConnected = true
    else
      state.lastConnected = false
      -- A real loss of the link. `lastConnected` is already false from the line above, so the
      -- refusal form is not wanted here.
      doDisconnect(now, state.unsupportedApi and "unsupported API" or nil)
    end
  end

  if not connected then
    dropIdentityWithLink()
    if state.heldIdentity and state.heldIdentity.fileChanged then readHeldSettings(state.heldIdentity) end
    -- Only continuous uncertainty with the link up spends the hold; a reconnect starts afresh.
    armedUncertainSinceTicks = nil
    return false
  end

  local armed = readArmedState(now)
  -- The radio's own answer, read directly: lib/armed.lua goes through lib/sensors.lua, which asks
  -- again only after a second for a sensor it was asked for before it first arrived -- and on a new
  -- link that is every armed sensor. Asked only while this link's armed state is not known yet, or
  -- while its last answer was armed and lib/armed.lua has not caught up.
  if not armed and (not state.armedKnown or state.readingArmed) then
    -- A getSourceValue() that answers with the value alone (no second result) is taken as current,
    -- as lib/sensors.lua takes it; only an explicit false is an old reading.
    local reading, raw = readArmedSources()
    local current = reading ~= nil and raw ~= false
    state.readingArmed = current and reading == true
    if state.readingArmed then armed = true end
    if not state.armedKnown then
      if current or type(_G.getSourceValue) ~= "function" then
        -- A radio without getSourceValue() cannot tell a current reading from an old one, so it
        -- does not wait for one.
        state.armedKnown = true
        log("armed state known (" .. (state.readingArmed and "armed" or "disarmed") .. ")", "debug")
      elseif state.linkUpAt ~= nil and (now - state.linkUpAt) >= ARMED_STATE_WAIT_SECONDS then
        state.armedKnown = true
        log("armed state not reported within " .. ARMED_STATE_WAIT_SECONDS .. " s; connecting without it", "info")
      end
    end
  elseif armed and not state.armedKnown then
    state.armedKnown = true
    log("armed state known (armed)", "debug")
  end
  if state.heldIdentity or state.identityRestored then armed = settleIdentity(armed) end
  if armed then
    if state.lastArmed ~= true then
      state.lastArmed = true
      state.queue:clear()
      log("MSP paused while ARMED", "info")
    end
    state.queue:clear()
  else
    if state.lastArmed == true then
      state.lastArmed = false
      log("MSP resumed after DISARM", "info")
    end
  end

  if state.unsupportedApi then
    -- Refuse to use this board, and say so once. The link is left reported as it is: it has not
    -- gone anywhere, and claiming it has is what used to restart the negotiation every tick.
    doDisconnect(now, "unsupported API", true)
    return false
  end

  -- Core startup reads (API version + UID), once the armed state is known.
  if not armed and state.armedKnown then
    enqueueVersionReads(now)
    enqueueUidRead(now)
  end

  -- The publish below has news on the tick the link came up, whose block above changes published
  -- values without publishing, and on a tick whose queue had work. Everything else in this file
  -- that changes one publishes itself or writes the session itself, so on an idle tick it would
  -- copy what the last publish copied -- unless something outside this file has written over it.
  -- Nothing goes out before this link's armed state is known: not the core reads above, and not a
  -- message another client has put on the queue meanwhile -- it waits there.
  if not state.armedKnown then
    if linkCameUp or not publishedStateIntact() then publish() end
    return true
  end

  local queueWasIdle = state.queue:isProcessed()
  state.queue:processQueue(now)
  if linkCameUp or not queueWasIdle or not publishedStateIntact() then
    publish()
  end
  -- If the version read cleared/marked unsupported during processing, ensure we
  -- treat the runtime as disconnected so callers see a consistent state.
  if state.unsupportedApi then
    doDisconnect(now, "unsupported API", true)
    return false
  end

  return true
end

--- Give the queue a second turn inside the same host pass, after its callers have filled it.
--
-- Every host ticks this runtime FIRST and wakes the event runners after it, so a request an
-- onconnect task enqueues is not looked at until the next pass. The connect chain is a dozen
-- round trips run strictly one after another, so that is a whole host tick lost per reply on
-- the one path a start waits for.
--
-- This is the queue half of tick() and nothing else -- no link detection, no arm handling, no
-- version re-negotiation and no enqueueing of its own -- so running it a second time in a pass
-- cannot move any state that tick() owns. It refuses where tick() would not have reached
-- processQueue either, and while armed, where tick() reaches it only with a queue it has just
-- cleared. It never initialises the runtime: a host that has not ticked yet has nothing queued
-- to pump.
--
-- A queue it finds idle -- the common case once the connect chain is done -- ends the turn
-- without a publish. processQueue would only run the queue's lazy simulator detection and then
-- return at its own isProcessed() test, so the skip defers that detection to the first turn
-- that finds work -- which changes nothing, because every host ticks this runtime before it
-- pumps and tick() calls processQueue itself. And publish() would copy the values the last
-- publish copied: while the link is up, everything in this file that changes them publishes
-- itself, writes the session itself, or runs before tick()'s own publish. That is not a
-- refusal -- the turn was there, nothing was on it -- so it returns true.
function Runtime.pump()
  if not state.initialized or not state.available then return false end
  if not state.queue or type(state.queue.processQueue) ~= "function" then return false end
  if state.lastConnected ~= true then return false end
  if state.lastArmed == true then return false end
  if not state.armedKnown then return false end
  if state.unsupportedApi then return false end
  if type(state.queue.isProcessed) == "function" and state.queue:isProcessed() then return true end

  state.queue:processQueue(nowSeconds())
  publish()
  return true
end

function Runtime.isFblConnected()
  return computeFblConnected(state)
end

function Runtime.setModelPreferences(prefs, filePath)
  state.values.modelPreferences = prefs
  state.values.modelPreferencesFile = filePath
  if _G and _G.rfsuite and _G.rfsuite.session then
    _G.rfsuite.session.modelPreferences = prefs
    _G.rfsuite.session.modelPreferencesFile = filePath
  end
end

--- Said before a model's file is written past the session, which a page does for a model without its board.
--- Settings put aside for that model on a link lost in flight are then read from the file again when they
--- are put back: published as they were, the next save of the session would write them over the file.
function Runtime.modelFileChanging(mcuId)
  local held = state.heldIdentity
  if held ~= nil and held.mcuId == mcuId then held.fileChanged = true end
end

function Runtime.getState()
  return state
end

--- Startup progress as four plain results: done, total, active, queueIdle.
--
-- The dashboard asks this on every logic tick to learn whether the startup reads are done; a
-- table per call would be garbage at the tick rate for as long as the widget runs, so the values
-- come back as results. getProgress() below wraps them in a table for callers that want one.
function Runtime.getProgressValues()
  local total = 0
  local done = 0

  -- Core startup reads (API version + UID) are always tracked.
  total = total + 1
  if state.versionReadCompleted == true then
    done = done + 1
  end

  total = total + 1
  if state.values.mcuId ~= nil then
    done = done + 1
  end

  local queueIdle = true
  if state.queue and type(state.queue.isProcessed) == "function" then
    queueIdle = state.queue:isProcessed() == true
  end

  local active = (state.available == true) and ((done < total) or (queueIdle == false))
  return done, total, active, queueIdle
end

--- The same values as getProgressValues(), in a new table on every call.
function Runtime.getProgress()
  local done, total, active, queueIdle = Runtime.getProgressValues()
  return {
    active = active,
    done = done,
    total = total,
    queueIdle = queueIdle,
  }
end

if type(_G) == "table" then
  _G.__rfsuite_msp_runtime_module = Runtime
end

return Runtime
