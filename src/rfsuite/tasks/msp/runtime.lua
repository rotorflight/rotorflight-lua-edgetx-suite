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
local PageIdentity = nil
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
  -- Goes up as tick() goes from disarmed to armed, and with every armed value the decoder takes in until then, and never
  -- down. So where it has moved an armed value has been read since, also if that is over by now or its link is gone.
  armings = 0,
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
  -- The link as it is now: one table per link, replaced in one assignment when a pass sees the link
  -- gone (lookAtLink). `up` while it stands; `id` the flight controller's own answer on this link, nil
  -- until then; `cleaned` once nothing of the link before is left (doDisconnect); `before` the one before
  -- it. A step that is missed costs a read and never permits a write. `unsure` once a request went unanswered
  -- through all its tries, until the flight controller has said again who it is (enqueueIdentityCheck).
  -- `dataOf` carries the id last accepted across ordinary losses of the link. Confirming a different id drops it when the
  -- link is replaced, and a completed disconnect of the event runtime clears it.
  link = { up = false, cleaned = true },
  -- The link the page that is up was opened on, nil without one (setDefaultClient), and the one of a page
  -- whose close hook runs right now (Runtime.closing).
  pageLink = nil,
  pageVisit = nil,
  closingLink = nil,
  -- Another flight controller has been on the link since that page was opened (giveUpPage).
  pageGivenUp = false,
  -- Something has changed what publish() copies, and publish() has not run to its end since. Set before the change.
  unpublished = false,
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
  -- An id in the session never stands beside settings that are not its own, also where a pass is stopped in
  -- between: a page saves them under it. So another id goes first and the new one comes last. Without an id
  -- there are none, and what stands there is an empty table a page has made for itself.
  local mcuId = state.values.mcuId
  if session.mcu_id ~= mcuId then session.mcu_id = nil end
  if session.mcu_id == nil or session.modelPreferences == nil then
    -- The path first: the table is what this asks for.
    session.modelPreferencesFile = mcuId and state.values.modelPreferencesFile or nil
    session.modelPreferences = mcuId and state.values.modelPreferences or nil
  end
  session.mcu_id = mcuId
  -- Which board the session's values came from. Pages keep what they read for as long as this
  -- stays the same and read again when it changes, so it names the board rather than the link:
  -- it moves when a flight controller identifies itself with another API version or MCU id, and
  -- stays put while none is identified, so a link that drops and comes back to the same board
  -- does not discard edits that have not been saved yet.
  local apiVersion = state.values.apiVersion
  if mcuId ~= nil and apiVersion ~= nil and apiVersion ~= "" and apiVersion ~= "0" then
    if mcuId ~= state.signatureMcuId or apiVersion ~= state.signatureApiVersion
      or session.signature == nil then
      -- What it is compared by is void while it changes, and set last: a pass stopped in between
      -- leaves a signature that is built again, never one that stands for the wrong flight controller.
      state.signatureMcuId = nil
      session.signature = tostring(apiVersion) .. ":" .. tostring(mcuId)
      state.signatureApiVersion = apiVersion
      state.signatureMcuId = mcuId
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
  -- Last: a pass stopped in the lines above publishes again.
  state.unpublished = false
end

-- Whether the session holds what there is to publish: no change is waiting (`unpublished`), and it
-- still holds what the last publish() left there, for the two fields that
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
  return not state.unpublished and session.mcu_id == state.values.mcuId and session.fblConnected == diagnostics.fblConnected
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
-- The third answer goes with a disarmed reading: received within the last third of a second (EdgeTX, isFresh). A sensor that
-- falls silent while the link goes on stays current for 20 s.
local function readArmedSources()
  local getSrcV = _G.getSourceValue
  if type(getSrcV) ~= "function" then return nil end
  local oldArmed = nil
  local disarmed, disarmedCurrent, disarmedFresh = nil, nil, nil
  for i = 1, #ARM_SOURCES do
    local ok, value, current, fresh = pcall(getSrcV, ARM_SOURCES[i])
    if ok and value ~= nil then
      local armed = armedFromValue(value)
      if armed ~= nil then
        if current ~= false then
          if armed then return true, current end
          if disarmed == nil then disarmed, disarmedCurrent, disarmedFresh = false, current, fresh end
        elseif oldArmed == nil then
          oldArmed = armed
        end
      end
    end
  end
  if disarmed ~= nil then return false, disarmedCurrent, disarmedFresh end
  if oldArmed ~= nil then return oldArmed, false end
  return nil
end

function Runtime.armedReading()
  local armed, current, fresh = readArmedSources()
  if armed == nil then return nil end
  return armed, current == true, fresh == true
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

-- A page from an earlier link may have taken in something of the flight controller on `link`: what it would save
-- cannot be told from that one's any more, so its Save is refused (checkPageSaveReady in ui/home.lua). Its link
-- stays: a trial value put back and an override released are still for its own flight controller.
local function giveUpPage(link)
  if state.pageLink and state.pageLink ~= link then state.pageGivenUp = true end
end

local function loseLink(otherBoard)
  local old = state.link
  -- Never said who it was, so it may have been another one.
  if old.id == nil then giveUpPage(old) end
  old.before = nil
  -- The confirmed-board token follows the new link, even if another loss happens before
  -- the event runtime has finished clearing its old connect chain.
  state.link = { up = false, before = old, boardChanged = otherBoard and {} or old.boardChanged,
    dataOf = not otherBoard and old.dataOf or nil }
end

-- The next tick runs doDisconnect, clearing the response cache, old queue entries and identity.
-- Its connect edge waits for the event runtime to clear the old board's tasks and data first.
function Runtime.otherBoardAnswered(link, id)
  if link == state.link and link.id ~= nil and id ~= nil and id ~= link.id then
    loseLink(true)
    return true
  end
  return false
end

-- Looks at the link, and is the only place that does. A loss is one assignment: the new table knows no
-- flight controller. A look the instruction limit stopped is made again by the next pass, and takes nothing
-- for lost: in flight that would cost the model's settings until the landing, with the link up all the time.
local function lookAtLink()
  -- A close hook never spans two calls: found set, the pass that ran it was stopped.
  state.closingLink = nil
  local connected = isConnected()
  if connected then
    state.link.up = true
  elseif state.link.up then
    loseLink()
  end
  return connected
end

-- The model is read as armed from here on. An armed flight controller refuses some writes before the radio has received the
-- arming, which it reports at once and repeats every three seconds. So a save that has failed up to three seconds ahead of it is
-- taken for one that the arming has ended, and told on the dashboard as such (widgets/dashboard/cells_notice.lua). One that is
-- to be told already stays. Only the shared state is asked, the save pipeline need not be loaded.
local function noteFailedSave()
  local saves = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
  local failed = saves and saves.failed
  if not failed then return end
  local ago = nowSeconds() - failed.at
  if ago <= 3 and not saves.cutByArm then
    saves.cutByArm = { result = failed.result }
    log(string.format("the model armed %.1f s behind a save that failed: told behind the disarm", ago), "info")
  end
  saves.failed = nil
end

-- May the queue send or take anything in this call? Asked by the queue itself, whoever drives it. It looks
-- again although tick() has looked: lib/armed.lua reads the signal in between, and may see it gone.
local function mayProcess()
  if not lookAtLink() then return false end
  return state.link.up and state.link.cleaned == true and state.lastConnected == true
    and state.armedKnown and state.lastArmed ~= true and not state.unsupportedApi
end

-- The link that what is asked for now is meant for: while it is down, or what is left of the one before is
-- not cleared away yet, that is the one before.
local function currentLink()
  local link = state.link
  if link.up and link.cleaned then return link end
  return link.before or link
end

-- The link a message is meant for. What a page queues is meant for the flight controller the page was read
-- from, however much later it is queued: the queue files the page's own requests under its default client
-- (setDefaultClient), and the few that name another one say `ofPage`. A save says which page it is for (`forLink`).
local function linkFor(message)
  local ofPage = message.client == state.queue.defaultClient or message.ofPage
  local link = message.forLink
  if not link and ofPage then link = state.closingLink or state.pageLink end
  link = link or currentLink()
  -- Associate reads with a visit, not just its client name: a page can have reopened
  -- on the same link by the time an earlier read answers. Closing cleanup is not a read.
  local visit = state.pageVisit
  message.__pageVisit = ofPage and not state.closingLink and visit and visit.link == link and visit or nil
  message.__pageReadId = nil
  return link
end

local function notePageRead(message, id)
  local visit = state.pageVisit
  if not visit or message.__pageVisit ~= visit or message.__for ~= visit.link then return end
  message.__pageReadId = id
  if visit.identityTracking and not message.identityAdmission then
    visit.lastReadLink, visit.lastReadId = state.link, id
    visit.readSerial = (visit.readSerial or 0) + 1
  end
  if id == nil then visit.readWithoutId = true end
end

-- Is the flight controller on the link now the one of `link`? nil: it has not said who it is and still may.
-- Once its first round of answers is over without an id, or the link is up for 30 s without one, that is a no.
-- Asking goes on, and an id that comes later counts for what is queued then.
local ID_WAIT_SECONDS = 30
local function meantFor(link)
  if link == state.link then return true end
  if not link or link.id == nil then return false end
  if state.link.id ~= nil then return link.id == state.link.id end
  if state.uidReadSettled or state.consecutiveApiVersionFailures > 0
    or nowSeconds() - (state.linkUpAt or 0) >= ID_WAIT_SECONDS then return false end
  return nil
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
  if not state.queue or not (state.queue:isProcessed() or state.queue:waitsForId()) then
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
  state.queue:add({
    client = HOUSEKEEPING_CLIENT,
    command = ApiVersionApi.command,
    simulatorResponse = ApiVersionApi.simulatorResponse,
    timeout = 1.5,
    maxRetries = 3,
    processReply = function(_, buf)
      state.unpublished = true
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
        -- enqueueVersionReads() clears this flag once it has queued and consults nothing else, so
        -- without this line the handshake is over for the rest of the Lua state. It belongs
        -- here rather than beside any one caller of Queue:clear, because every caller has the
        -- same effect on this read: the armed gate in tick(), a developer page clearing the
        -- whole queue, and the unsupported-API path in the reply handler above.
        state.pendingVersionRead = true
        return
      end
      state.unpublished = true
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
      state.unpublished = true
      local parsed = FcVersionApi.parse(buf)
      if parsed then
        state.values.fcVersion = parsed.fcVersion or state.values.fcVersion
        state.values.rfVersion = parsed.rfVersion or state.values.rfVersion
      end
      publish()
    end
  })
  -- After the add, here and for the id: a pass stopped in between asks twice rather than never.
  state.pendingVersionRead = false

  return true
end

-- A request was given up without any answer. The flight controller may only be slow, or it may have been swapped
-- behind a receiver that stayed on: it is asked who it is. Nothing is held or refused for that.
local function noteUnanswered(message)
  local link = state.link
  if link.id == nil or link.unsure or meantFor(message.__for) ~= true then return end
  if UidApi and message.command == UidApi.command then return end
  link.unsure = true
  log("cmd=" .. tostring(message.command) .. " unanswered through all tries; asking for the id again", "info")
end

-- Asks the flight controller on an identified link again who it is. The answer is only compared: the same id
-- changes nothing, another one replaces the link. Without an answer the question stays open for a later try.
local function enqueueIdentityCheck(now)
  local link = state.link
  -- A question the queue dropped while a stop kept its handler from running is asked again after a while.
  if not link.unsure or link.id == nil or now < (link.checkAt or 0)
    or (link.checking and now - link.checking < 30) then return end
  if not state.queue or not ensureUidDep() or type(UidApi.parse) ~= "function" then return end
  local function again()
    link.checkTries = (link.checkTries or 0) + 1
    link.checkAt = nowSeconds() + math.min(30, 2 + link.checkTries * 2)
    link.checking = nil
    log("no id in answer to the repeated question; try " .. tostring(link.checkTries), "debug")
  end
  state.queue:add({
    client = HOUSEKEEPING_CLIENT,
    command = UidApi.command,
    simulatorResponse = UidApi.simulatorResponse,
    timeout = 1.5,
    maxRetries = 2,
    forLink = link,
    processReply = function(_, buf)
      local parsed = UidApi.parse(buf)
      local id = parsed and parsed.mcuId
      if not id or id == "" then return again() end
      if tostring(id) ~= link.id then
        log("another flight controller answers on this link", "warn")
        Runtime.otherBoardAnswered(link, tostring(id))
        return
      end
      log("the same flight controller answers again", "debug")
      link.unsure, link.checkTries, link.checkAt, link.checking = nil, nil, nil, nil
    end,
    errorHandler = function(_, reason)
      -- Dropped rather than unanswered: asked again as soon as the queue may send.
      if reason == "cleared" then link.checking = nil return end
      again()
    end
  })
  link.checking = now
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

  local link = state.link
  state.queue:add({
    client = HOUSEKEEPING_CLIENT,
    command = UidApi.command,
    simulatorResponse = UidApi.simulatorResponse,
    timeout = 1.5,
    maxRetries = 2,
    processReply = function(_, buf)
      state.unpublished = true
      local parsed = UidApi.parse(buf)
      if parsed and parsed.mcuId and parsed.mcuId ~= "" then
        state.consecutiveUidFailures = 0
        -- The previous id survived the gap, so a mismatch starts a fresh connection. Nothing of the new id is noted before:
        -- it is asked for again there, and who looks at the link that goes finds no flight controller that it never served.
        if link == state.link and link.dataOf ~= nil and link.dataOf ~= tostring(parsed.mcuId) then
          loseLink(true)
          log("another flight controller behind a short loss of the link; the connection begins anew", "info")
          return
        end
        state.values.mcuId = tostring(parsed.mcuId)
        if link.id == nil then
          -- A read cached before the first UID was not proved to belong to this board.
          local cache = loadModule("tasks/msp/cache.lua")
          if type(cache) == "table" and type(cache.clear) == "function" then cache.clear() end
        end
        if state.pageLink and state.pageLink.id ~= state.values.mcuId then giveUpPage(link) end
        link.id = state.values.mcuId
        link.dataOf = link.id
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
  state.pendingUidRead = false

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
  state.unpublished = true
  state.values.apiVersion = "0"
  state.values.fcVersion = "0"
  state.values.rfVersion = "0"
  state.values.mcuId = nil
  state.values.modelPreferences = nil
  state.values.modelPreferencesFile = nil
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
  local same = reading == true and current == true
  -- A current disarmed reading ends it at once, also while tick() still holds the old armed state.
  if not same and ((reading == false and current == true) or (not armed and state.armedKnown)) then
    state.heldIdentity = nil
    log("link back, not armed: the board is identified anew", "debug")
    return armed
  end
  if held.fileChanged then
    readHeldSettings(held)
    -- Armed for the rest of the tick by the reading too, as below: nothing is sent.
    return armed or same
  end
  if same then
    -- On the link and not in `state`: whatever ends this link ends it with it (flightWentOn).
    state.link.flight = { id = held.mcuId }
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
  -- Once per loss and once per refusal, and to the end: both marks are set last, so one that the
  -- instruction limit stopped is done again before anything is sent.
  local link = state.link
  if state._disconnectHandled and link.cleaned then
    return
  end
  -- A refused board keeps its link (keepLink), and no new link edge would start the wait again, so
  -- what is known about this link's armed state stays.
  if not keepLink then
    state.armedKnown = false
    state.linkUpAt = nil
    state.readingArmed = false
    -- Only continuous uncertainty with the link up spends the hold; a reconnect starts afresh, also where the
    -- link is back before a tick has seen it gone.
    armedUncertainSinceTicks = nil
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
  if state.queue and not keepLink and type(state.queue.dropBefore) == "function" then
    state.queue:dropBefore(link)
  elseif state.queue and type(state.queue.clear) == "function" then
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
    -- And for what would be written back from here without being read again first: the telemetry
    -- configuration the ELRS sync starts from, and what the setup pages keep between two visits.
    root.session.telemetryConfigBuffer = nil
    root.session.crsfTelemetryConfig = nil
    root.session.telemetryConfigRecord = nil
    for field in pairs(root.session) do
      if type(field) == "string" and string.sub(field, 1, 6) == "setup_" then root.session[field] = nil end
    end
    if link.boardChanged then
      -- A short loss alone normally keeps the connect data. A confirmed different board
      -- must not inherit it, even if its own connect reads are slow or fail. Completed
      -- tasks release their modules, so resetting the runner cannot clear these fields.
      local session = root.session
      session.modelName, session.modelPreferencesResolved = nil, nil
      session.batteryConfig, session.battery_config, session.reaskedBatteryConfig = nil, nil, nil
      session.governor_config, session.governorMode, session.governorFeature = nil, nil, nil
      session.smartfuel_config, session.telemetry_config = nil, nil
      session.activeProfile, session.activeRateProfile, session.status = nil, nil, nil
      session.pid_profile_count, session.control_rate_profile_count = nil, nil
      session.esc_sensor_config, session.esc4WayDetectedProto, session.pilotConfig = nil, nil, nil
      session.flightcount, session.totalflighttime, session.dataflash = 0, nil, nil
      session.flightlog = nil
    end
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
  if keepLink or link.boardChanged then state.heldIdentity = nil else holdIdentity() end
  clearIdentity()
  publish()
  state.identityRestored = false
  state._disconnectHandled = true
  link.cleaned = true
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
    linkNow = function() return state.link end,
    mayProcess = mayProcess,
    linkFor = linkFor,
    notePageRead = notePageRead,
    notePageFailure = Runtime.notePageFailure,
    noteUnanswered = noteUnanswered,
    meantFor = meantFor,
    askFirst = HOUSEKEEPING_CLIENT,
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
-- them, but for a few, says who it is. Rather than every call site having to be changed, the host names the
-- caller once when the screen changes: whatever is queued from then on belongs to the page that
-- is up, and clearing that client is enough to take its work back.
--
-- `isPage`: the client is a page that opens now. Its writes are then meant for the flight controller on the
-- link at this moment, until the next call.
--
-- Brings the runtime up, because the queue it writes to does not exist before that.
function Runtime.setDefaultClient(clientId, isPage)
  if PageIdentity then
    PageIdentity = nil
    if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("tasks/msp/page_identity.lua") end
  end
  state.pageLink = isPage and currentLink() or nil
  state.pageGivenUp = false
  if not initIfNeeded() then
    return false
  end
  if not state.queue then
    return false
  end
  state.queue.defaultClient = tostring(clientId or "default")
  -- Replace the visit in one assignment after the client/link are installed. Until then
  -- the old visit still carries any read requirement if this transition is interrupted.
  state.pageVisit = state.pageLink and { link = state.pageLink } or nil
  return true
end

--- The link the page that is up was opened on, for a message that names its own client (`forLink`).
-- Without a page it is the link now.
function Runtime.pageLink()
  return state.pageLink or currentLink()
end

--- Has another flight controller been there since the page that is up was opened (giveUpPage), or does the one
-- on the link not say who it is? What the page queues is not sent to that one.
function Runtime.pageGivenUp()
  return state.pageGivenUp or (state.pageLink ~= nil and state.link.up and state.link.cleaned == true
    and meantFor(state.pageLink) == false)
end

--- A page read while the FC had no ID cannot acquire the first ID retroactively.
function Runtime.pageReadNeedsRefresh()
  local visit = state.pageVisit
  return visit ~= nil and visit.readWithoutId == true and visit.link.id ~= nil
end

--- This visit of the page takes `record` for the one its values belong to.
function Runtime.acceptRecord(key, record)
  local visit = state.pageVisit
  if not visit then return end
  visit.accepted = visit.accepted or {}
  visit.accepted[key], visit.acceptedFrom = record, _G.rfsuite.session.signature
end

--- Is `record`, which the page that is up has read and put into the session as `key`, still the one its values belong to?
-- Asked before the page reads again by itself, before a control is changed and before a Save.
-- The session gives a record up when the link is lost, and a connect task can put a newer one there. Neither takes
-- values away that the pilot has changed (`edited`) since this visit of the page accepted the record: they stay, and
-- Save asks which flight controller is there now. A save that stored ends it (retireRecord), and so does another
-- flight controller or another API version, which the session's signature names.
function Runtime.pageRecordStands(key, record, edited)
  local session = _G.rfsuite and _G.rfsuite.session
  if record == nil or type(session) ~= "table" then return false end
  local visit = state.pageVisit
  if session[key] == record then
    Runtime.acceptRecord(key, record)
    return true
  end
  return edited == true and visit ~= nil and visit.accepted ~= nil and visit.accepted[key] == record
    and visit.acceptedFrom == session.signature
end

--- What a save has stored is read again before it is shown or saved once more, also where the link was lost before.
--- The command of a question that nothing else in the suite asks. An answer names the command it belongs to and not the
-- request, so after a request was sent more than once a further answer to it can still be on its way, and would be taken for
-- the answer to the next request of that command. Answers come in the order of the questions: once this question is
-- answered, nothing older comes any more. The questions take turns, so that a late answer to one is not taken for the next
-- one's: MSP_ARMING_CONFIG, MSP_RSSI_CONFIG, MSP_CURRENT_METER_CONFIG, MSP_SENSOR_CONFIG, MSP_ALTITUDE.
local MARKERS = { 61, 50, 40, 96, 109 }
Runtime.MARKER_COUNT = #MARKERS
function Runtime.nextMarker()
  local link = state.link
  -- The turn is noted first: stopped behind it, it is only one further.
  link.markerTurn = (link.markerTurn or 0) % #MARKERS + 1
  return MARKERS[link.markerTurn]
end
function Runtime.retireRecord(key)
  if type(_G.rfsuite.session) == "table" then _G.rfsuite.session[key] = nil end
  if state.pageVisit and state.pageVisit.accepted then state.pageVisit.accepted[key] = nil end
end

--- Called by a page after it has accepted its complete new record, replacing the values
-- it held. A reload request, a partial read or a reply for a closed visit cannot renew it.
function Runtime.completePageRead(message)
  local visit = state.pageVisit
  if visit and visit.readWithoutId and message and message.__pageVisit == visit
    and message.__for == visit.link and message.__pageReadId ~= nil
    and message.__pageReadId == visit.link.id and message.__pageReadId == state.link.id then
    visit.readWithoutId = false
  end
end

--- A page's read has failed: given up by the queue, or answered with what the page cannot read (no `message`: the one
-- being handled). Noted on the visit the message was queued on, so one of an earlier visit says nothing about this one.
function Runtime.notePageFailure(message)
  local visit = state.pageVisit
  message = message or state.queue and state.queue.currentMessage
  if visit and message and message.__pageVisit == visit then visit.readFailed = true end
end

-- Only pages with identity-gated protocol or live operations retain this module.
function Runtime.pageIdentity()
  if not PageIdentity then
    local factory = loadModule("tasks/msp/page_identity.lua")
    if factory then
      PageIdentity = factory.new(Runtime, state, function()
        if not UidApi then UidApi = loadModule("tasks/msp/api/uid.lua") end
        return UidApi
      end)
    end
  end
  return PageIdentity
end

--- How far is the write the page that is up has handed over (tasks/msp/page_identity.lua queueVerifiedPageWrite)? "asking"
-- while nothing of it is out, "sent" until its answer has been taken, nil without one. What the pilot presses in the
-- meantime comes after it (ui/home.lua).
function Runtime.pageWrite()
  local write = state.pageWrite
  if write == nil or write.visit ~= state.pageVisit then return nil end
  local message = write.message
  return message and (message.__sendStarted or message.__sentAt ~= nil) and "sent" or "asking"
end

--- The link now, for what is chosen now and queued later (`forLink`).
function Runtime.linkNow()
  return currentLink()
end

--- A page's close hook runs now, and what it queues is for the link of its own visit, whichever page is up;
-- nil once it has run (app/pages/init.lua).
function Runtime.closing(link)
  state.closingLink = link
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
  state.link.armedInPass = nil
  if not initIfNeeded() then
    return false
  end

  local now = nowSeconds()
  local connected = lookAtLink()
  -- For Sensors.streamEnded. The simulator has no stream, and its link counts as up without one.
  local root = _G.rfsuite
  root.linkInPass, root.streamGone = connected and not state.isSimulator, nil

  -- A loss this pass or another one saw (lookAtLink), also where the link is back by now.
  if not state.link.cleaned then
    doDisconnect(now, state.unsupportedApi and "unsupported API" or nil)
    if state.link.boardChanged then return connected end
  end

  -- A confirmed change must clear the old event chain before any startup read reaches the
  -- next board. Drive the cleanup here, even when a host only pumps MSP. An event runtime
  -- that was never loaded has no old runners to clear. Keep lastConnected false during the
  -- cleanup so a second queue pump in the same pass cannot send either.
  local boardChanged = state.link.boardChanged
  if boardChanged then
    local events = _G.__rfsuite_events_module
    if not events or (type(events.resetOtherBoard) == "function" and events.resetOtherBoard(boardChanged)) then
      state.link.boardChanged = nil
    end
    return connected
  end

  if state.lastConnected ~= connected then
    if connected then
      state.unpublished = true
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
    if state.heldIdentity and state.heldIdentity.fileChanged then readHeldSettings(state.heldIdentity) end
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
  elseif armed then
    -- Keep the radio-source retry until the regular reader confirms the arm.
    if armedUncertainSinceTicks == nil then state.readingArmed = false end
    if not state.armedKnown then
      state.armedKnown = true
      log("armed state known (armed)", "debug")
    end
  end
  if state.heldIdentity or state.identityRestored then armed = settleIdentity(armed) end
  if armed then
    if state.lastArmed ~= true then
      state.lastArmed, state.armings = true, state.armings + 1
      state.queue:clear()
      log("MSP paused while ARMED", "info")
      noteFailedSave()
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
    enqueueIdentityCheck(now)
  end

  -- The publish below has news where something in this file has changed a published value since the
  -- last one (`unpublished`): the block above on the tick the link came up, or a handler that was
  -- stopped before it published. On any other tick it would copy what the last publish copied --
  -- unless something outside this file has written over it.
  -- Nothing goes out before this link's armed state is known: not the core reads above, and not a
  -- message another client has put on the queue meanwhile -- it waits there.
  if not state.armedKnown then
    if not publishedStateIntact() then publish() end
    return true
  end

  state.queue:processQueue(now)
  if not publishedStateIntact() then publish() end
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
-- This is the queue half of tick(). Where something is queued the link is looked at as in tick(): a host
-- can run passes that only pump. What a loss asks for stays with tick() -- here nothing is sent until that is done.
-- No version re-negotiation and no enqueueing of its own. It refuses where tick() would not have reached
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
-- A completed arm also stops a pump-only turn, since work can arrive after an idle pump.
-- An unfinished publication blocks only the turn immediately after the event wakeup.
function Runtime.pump(afterEvents)
  if not state.initialized or not state.available then return false end
  if not state.queue or type(state.queue.processQueue) ~= "function" then return false end
  if state.link.boardChanged then return false end
  if state.lastConnected ~= true then return false end
  if state.lastArmed == true then return false end
  if not state.armedKnown then return false end
  if state.unsupportedApi then return false end
  if type(state.queue.isProcessed) == "function" and state.queue:isProcessed() then return true end

  local armed = state.link.armedInPass
  if armed and (afterEvents or armed == true) then
    if not lookAtLink() or not state.link.cleaned or armed ~= true then return false end
    -- Let tick settle any held identity with its normal readings. Set the retry before the
    -- gate so a stop between them still leaves tick looking for the newly reported arm.
    state.readingArmed = true
    state.lastArmed = true
    state.queue:clear()
    log("MSP paused while ARMED", "info")
    noteFailedSave()
    return false
  end

  state.queue:processQueue(nowSeconds())
  if not publishedStateIntact() then publish() end
  return true
end

--- Does the link need tick() now? True after a loss until the flight controller has said who it is, or
-- will not, and while it is armed or not known to be disarmed: only tick() finds out that it no longer is.
-- For a host that leaves tick() out while a page drives the queue itself.
function Runtime.needsTick()
  return not state.link.cleaned or state.lastConnected ~= true or state.uidReadSettled ~= true
    or not state.armedKnown or state.lastArmed == true or state.link.unsure == true
end

--- What a host keeps other heavy work out of a call for: how many MSP answers have been handed to whoever asked since
--- the radio was started, and the id the flight controller has given on this link, nil until then. The dashboard
--- compares both around its turns of tick() and pump(). Third, whether the craft is known to be armed, by the reading
--- of tick() or by an arm the event runtime has decoded behind it in this same call. Fourth, a count that has moved where
--- an armed value has been read in between, however short it stood: state.armings, and the changes lib/armed.lua counts as it
--- answers, for a tick() that is stopped between that answer and its own count.
function Runtime.passNews()
  return state.queue and state.queue.answersTaken or 0, state.link.id,
    state.lastArmed == true or (state.link.armedInPass or false) ~= false,
    state.armings + (Armed and Armed.changeCount and Armed.changeCount() or 0)
end

--- Did a flight go on over this link? True where the link came back with the craft still armed and the flight controller
--- is the one it had before; nil while it has not said yet who it is; false for any other link, also where the read of
--- the id ended without one. Not timed as meantFor() is: the id is asked for only behind the landing, however long the
--- flight. Stays true until the link is lost again: a pack changed on the ground comes in on a new one.
--- A loss that was seen in the middle of a call is worked off by the next tick(). Until then the flight controller can
--- still count as connected, and the answer is that of the link before: the new one knows nothing of the flight.
function Runtime.flightWentOn()
  local link = state.link
  if not link.cleaned then link = link.before or link end
  local flight, id = link.flight, link.id
  if flight == nil or flight.id == nil then return false end
  if id ~= nil then return id == flight.id end
  if state.uidReadSettled then return false end
  return nil
end

function Runtime.isFblConnected()
  return computeFblConnected(state)
end

function Runtime.setModelPreferences(prefs, filePath)
  -- The published table is the one subsequent settings writers use. Adopt it first: if a pass
  -- stops before the runtime copy is updated, publish() keeps this table while the ID matches.
  if _G and _G.rfsuite and _G.rfsuite.session then
    _G.rfsuite.session.modelPreferencesFile = filePath
    _G.rfsuite.session.modelPreferences = prefs
  end
  state.values.modelPreferencesFile = filePath
  state.values.modelPreferences = prefs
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
