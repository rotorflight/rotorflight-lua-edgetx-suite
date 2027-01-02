-- One save mechanism: writes -> EEPROM commit -> optional reboot -> reconnect -> reload.
--
-- Architectural Reboot Policy (Rotorflight 2 Lifecycle):
-- In Rotorflight 2, whether a reboot is required after saving comes down to whether hardware
-- drivers, DMA streams, timer allocations or core structures require full re-initialization
-- during board boot, vs runtime tuning parameters that are live-updated in memory:
--
-- 1. Reboot Required (Hardware drivers, DMA streams, timer allocations & core architecture):
--    - setup/ports: UART re-initialization, baud rates, DMA channels.
--    - setup/radio_config: Serial/SPI RX protocol drivers and hardware binding.
--    - setup/esc_motors (throttle, rpm, telemetry): DShot/PWM hardware timers, bidirectional
--      DShot DMA, and telemetry pin configurations.
--    - setup/alignment: Gyro/accelerometer sensor orientation matrices and low-level driver re-init.
--    - setup/configuration: Loop rates, system feature flags, and core task scheduler sizing.
--
-- 2. Conditional Reboot (Mixer structural changes vs geometry tuning):
--    - setup/mixer/swash: Reboots only if swashplate geometry type changed (swashTypeChanged).
--      Rate/direction changes are live runtime math and do not trigger a reboot.
--    - setup/mixer/tail: Reboots only if tail rotor mode changed (tailModeChanged, e.g. servo vs
--      motorized). Trims, yaw rates and limit adjustments do not trigger a reboot.
--    - setup/servos/pwm: Reboots only if the PWM rate changed; servoInit() sets the timers.
--    - setup/controls/blackbox/configuration: Reboots only if the device, the logging rate or a debug
--      value changed; blackboxInit() and the start of the firmware take them.
--    - tools/diagnostics/elrs_link, ELRS -> RF: Reboots behind the stored write (restartBehind)
--      if a value changed; initCrsfTelemetry() takes them. The setup assistant owes it to its own restart.
--
-- 3. No Reboot (Runtime tuning, mathematical filters & control loops):
--    - flight_tuning/advanced/filters: In RF2, gyro/D-term filter coefficients and state structures
--      are dynamically re-calculated in RAM upon MSP write without needing a reboot.
--    - flight_tuning/governor: Gains, feedforward, and target headspeed tables are active runtime tuning.
--    - flight_tuning (pids, rates, autolevel, rescue, etc.): Live in-memory updates.
--    - setup/servos (pwm, bus) & controls: Live trim/center/range updates.
--    - setup/model: Profile / model metadata changes only.
--
-- Note on MSP_STATUS.reboot_required: Although MSP_STATUS carries a reboot_required flag,
-- the firmware's MSP set-handlers do not currently set it (only CMS does). Therefore, the
-- suite explicitly defines and orchestrates this reboot policy on the client side.
--
-- Every page that ends a save in MSP_EEPROM_WRITE builds its own chain of nested queue:add
-- calls, each next step queued from the previous step's processReply. The pages that
-- append MSP_REBOOT queue it with an empty processReply, so the reboot is fire-and-forget:
-- nobody waits for the flight controller to come back, the page keeps displaying values the
-- board re-derived in validateAndFixConfig() while it was booting, and the save is reported
-- finished before its longest phase has started.
--
-- A page hands this module a descriptor instead and stops owning the process:
--
--   SavePipeline.start({
--     pageId = "setup_configuration",
--     steps  = {
--       { label = "...", command = NameApi.writeCommand, payload = ... },
--       ...
--     },
--     reboot = true,                              -- or false, or function() -> boolean
--     invalidateSessionKeys = { "setup_configuration" },
--     onDone = function(result) ... end,
--   })
-- A volatile operation uses startApply() with the same descriptor and guard. Its last
-- acknowledged write finishes the run without an EEPROM commit, restart or onSaved hook.
--
-- Before the first write (or a commit with no steps), a page read under a known flight controller
-- id asks for that id again. A matching answer starts the writes; another id or an unanswered read
-- fails the save before anything is written. A page whose link has never carried an id saves
-- without this check.
--
-- A step may carry `buildPayload = function() return { ... } end` instead of `payload`. It is
-- called inside start() for the first step, and when each later step is queued in the previous
-- step's reply handler -- so a save of many writes builds one payload per call
-- instead of all of them in the call that handles Save, where EdgeTX's instruction limit for a
-- widget call can stop it. The step is queued by then, not when Save was pressed: the page may
-- have been left or opened again since, so the builder works from a copy the page took at Save,
-- never from the page's live state. `payload` wins when a step carries both. A builder that
-- raises or returns no table ends the save as a refused write does: at the first step start()
-- refuses with "payload" and nothing is queued; at a later step the save fails at that step's
-- label. EdgeTX's instruction-limit stop is raised on instead, before anything is changed, so
-- the queue keeps the previous write's reply handler current and runs it again on a later pass,
-- when the write is sent again and answered again; for a write sent only once (below) the save goes
-- on when the queue gives it up, since its answer had come.
--
-- A step may also carry `check = { command = <read command>, holds = function(buf) }` for a write
-- that is only right while something on the board stays as it was -- a write that lands on
-- whichever profile is active, for one. The read goes out right before that step's write, and the
-- write is sent only when `holds` returns true for the reply. Anything else ends the save at that
-- step with nothing more sent and no EEPROM commit: `check = "refused"` in the result when `holds`
-- returned false (or raised), `check = "unanswered"` when it returned nil (a reply it cannot judge)
-- or the read got no reply; a read lost without either ends at the step backstop as a timeout. A
-- checked write is not retried after a lost reply, which would go out unchecked; the save ends as a
-- failed write instead. (The queue still repeats a send that an instruction-limit stop interrupted
-- before it was counted, a pass later.) A write acknowledged before such a stop has reached the
-- board (`sentAny`). The check may carry `simulatorResponse` as any read does; without one the
-- simulator cannot answer the read, and every checked step there ends as unanswered.
-- With `within` the write goes out only that many seconds behind the question, and no answer to an earlier one counts. With `again` one that is left unanswered goes
-- out again, three times at most, each behind a new answer to the question: what it asks for can have gone meanwhile.
-- `reason` is what the notice says where the answer is a "no" (lib/settings_core/save_reasons.lua).
-- A step with `readCommand` names a record whose read reply begins byte-for-byte with its write payload.
-- Verify it before moving on, even if the answer to the write was lost. A profile-bound record
-- checks MSP_STATUS both before sending the write and before reading it back.
--
-- A step may carry `release = { command, payload, check = { command, holds } }` for a write that has to be taken back
-- however the save ends, stored or not (the block against arming, lib/settings_core/arming_block.lua). From the moment that
-- step's write is handed to the queue, the run ends only once the release has gone out and `check` holds: the answer to a
-- write does not say which of two writes of one command it belongs to. Where that does not come about in time the run ends with `stillBlocked`. Such a write counts as no value left on the
-- board (`sentAny`). One such step for each save, as the run holds one release. With `release.kept` it is not taken back, and the run ends with `stillBlocked` as well.
--
-- A write changes only the flight controller's memory until the store. One that restarts in between has lost what was written,
-- and with its receiver still connected the link does not show it. So its clock, which the connection sets and a restart
-- clears, is asked about before the first write and again before each store: set at first and not any more, no store goes out.
-- Each such answer is good for one store, which goes out right behind it; a further one goes behind a new question. Where
-- the clock was not set at first, or nobody answered, it says nothing, and the save stores without the question. Not seen: a
-- restart behind which something else has set the clock again (a GPS), and one between the last answer and the store.
--
-- Progress is exposed through getProgress() and drawn by whoever is on screen, which is the
-- same split the start screen uses for the connect chain. Nothing here opens a native modal,
-- so the tool's run() and the MSP tick keep going for the whole pipeline.

local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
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

-- Give-up bounds, not wait durations. PROBE is left the moment the flight controller answers,
-- so RECONNECT_TIMEOUT_SECONDS is only ever spent in full on a board that does not come back --
-- including one that was simply unplugged. ONCONNECT_TIMEOUT_SECONDS exists because the connect
-- runner's own per-task timeout cannot be relied on to bound that chain.
local RECONNECT_TIMEOUT_SECONDS = 20
local ONCONNECT_TIMEOUT_SECONDS = 15
local PROBE_INTERVAL_SECONDS = 0.5

-- Backstop for the phases that wait on a queued message coming back at all. The queue's own
-- retries and give-up normally end such a step long before this; it exists so that a message
-- dropped without either a reply or an errorHandler cannot leave a blocking overlay standing
-- for the rest of the session.
local STEP_TIMEOUT_SECONDS = 30

-- How long a write that found the slot taken waits for it, counted from the press that asked for it.
local WAIT_SECONDS = 30
-- How long the restart behind a stored background write may wait for the slot; later nobody expects it any more.
local RESTART_OWED_SECONDS = 5

-- How long a SUCCESSFUL outcome stays on the notice before the notice clears itself. A save
-- that worked needs no acknowledgement -- the box says so and goes, and the button it already
-- draws stays as the earlier way out. A save that FAILED or timed out is never cleared here:
-- it stands until it is read, because an outcome that vanishes on its own leaves a failed
-- save looking exactly like a successful one.
local OUTCOME_LINGER_SECONDS = 2

local PHASE = {
  WRITE     = "write",
  COMMIT    = "commit",
  PREFLIGHT = "preflight",
  REBOOT    = "reboot",
  PROBE     = "probe",
  ONCONNECT = "onconnect",
  VERIFY    = "verify",
  RELOAD    = "reload",
}

M.PHASE = PHASE

local MspRuntime = nil
local Events = nil
local EepromApi = nil
local RebootApi = nil
local TxInfoApi = nil
local Log = nil
local Armed = nil
local StatusApi = nil
local UidApi = nil

-- How old the flight controller's own "disarmed" may be when the restart's reboot is sent, counted
-- from the MSP_STATUS request's send. The reboot is queued from the reply that carries it, so this
-- has to cover one round trip and one queue pass.
local DISARMED_EVIDENCE_SECONDS = 2

-- How often a store goes out behind a question of its own (askBeforeStore), and how long it and its question wait for their
-- answer: each is sent once, so the one reply window has to hold a slow link.
local STORE_TRIES = 4
local STORE_REPLY_SECONDS = 5

-- A step's release: how long behind the end of the writes it goes out, how long until it is tried again, and how long in all.
-- The first is for the flight controller, which has to have taken what was written before it is let go.
local RELEASE_DELAY_SECONDS = 0.5
local RELEASE_PACE_SECONDS = 1
local RELEASE_TIMEOUT_SECONDS = 20
local RELEASE_CLIENT = "save-release"

-- The two runtimes are in memory for as long as there is a link and are taken from there: compiling their sources once
-- more, about 130 kB, only to be handed the same tables was most of the pass that starts a save.
local function ensureDeps()
  if not MspRuntime then MspRuntime = _G.__rfsuite_msp_runtime_module or loadModule("tasks/msp/runtime.lua") end
  if not Events then Events = _G.__rfsuite_events_module or loadModule("tasks/events/runtime.lua") end
  if not EepromApi then EepromApi = loadModule("tasks/msp/api/eeprom_write.lua") end
  if not RebootApi then RebootApi = loadModule("tasks/msp/api/reboot.lua") end
  if not TxInfoApi then TxInfoApi = loadModule("tasks/msp/api/tx_info.lua") end
  if Log == nil then Log = (_G.rfsuite and _G.rfsuite.Log) or loadModule("lib/log.lua") or false end
  return MspRuntime ~= nil
end

local function logLine(msg, level)
  if type(Log) == "table" and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.save", tostring(msg), level or "debug")
  end
end

-- Formats on the far side of the level gate; see lib/log.lua. Used for the lines below that
-- carry several values, so that a card at the shipped setting builds none of them.
local function logf(level, fmt, ...)
  if type(Log) == "table" and type(Log.emitf) == "function" then
    pcall(Log.emitf, "rfsuite.save", level, fmt, ...)
  end
end

-- EdgeTX's instruction-limit stop. lib/log_sink.lua publishes the check; it is not loaded in every
-- Lua state this module runs in, so the same test stands in for it when it is absent.
local function isCpuLimitError(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) == true end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

--- A step's payload: its `payload`, or what its `buildPayload` returns. Returns nil and the reason
-- when the builder raised or returned no table; an instruction-limit stop is raised on.
local function stepPayload(step)
  if step.payload ~= nil or type(step.buildPayload) ~= "function" then
    return step.payload or {}
  end
  local ok, built = pcall(step.buildPayload)
  if not ok then
    if isCpuLimitError(built) then error(built, 0) end
    return nil, tostring(built)
  end
  if type(built) ~= "table" then
    return nil, "no table"
  end
  return built
end

local function getQueue()
  if not MspRuntime or type(MspRuntime.getState) ~= "function" then return nil end
  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then return nil, mspState end
  return queue, mspState
end

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

-- The one active pipeline, and its state is SHARED rather than held in this file.
--
-- The tool's own loader memoizes through _G.rfsuite.require, but a page's local loadModule
-- calls loadScript directly and gets a fresh module table every time. State kept in upvalues
-- here would therefore exist once per caller: a page would start a save that the host, holding
-- a different instance, could neither draw nor hold the page for. Sharing it through _G is how
-- the rest of the suite shares state (_G.rfsuite.tasks.events, _G.rfsuite.session), and it
-- makes every instance a view of the same run.
--
-- There is one screen and one transmit slot, so a second save while one is running is refused
-- rather than interleaved. `pending` outlives a run, keyed by page, so a save the user walked
-- away from can report itself the next time that page is entered.
local function sharedState()
  _G.rfsuite = _G.rfsuite or {}
  _G.rfsuite.tasks = _G.rfsuite.tasks or {}
  local shared = _G.rfsuite.tasks.savePipeline
  if not shared then
    shared = { run = nil, pending = {}, outcome = nil, revision = 0 }
    _G.rfsuite.tasks.savePipeline = shared
  end
  return shared
end

local S = sharedState()

-- getProgress() builds a new table on every call, and whoever draws the notice asks on every run
-- of the tool. The revision lets it ask only when something it would report may have moved: it is
-- raised wherever a field getProgress() reads changes. Raising it without a visible change costs
-- one table; missing a change would leave a stale notice on screen, so when in doubt it is raised.
-- It lives in the shared state for the same reason the run does.
local function changed()
  S.revision = S.revision + 1
end

-- The notice has been read, or a new run takes its place: a save that arming has cut is not told on the dashboard any more, nor
-- is one of the page that `pageId` saves anew.
local function dropOutcome(pageId)
  local cut = S.cutByArm and S.cutByArm.result
  if cut and (S.outcome and cut == S.outcome.result or pageId and cut.pageId == pageId) then S.cutByArm = nil end
  S.failed = nil
  S.outcome = nil
end

local function stepExpired(run, now)
  if run.desc.strictStepDeadline then return now >= run.phaseStart.at + STEP_TIMEOUT_SECONDS end
  return now - run.phaseStart.at > STEP_TIMEOUT_SECONDS
end

--- Is the run that queued a message still the active one? A run that ended on the backstop leaves
-- its messages on the queue, and the next run starts at once. A late reply or give-up of the earlier
-- run must not drive the later one: it would advance its steps, mark it saved, or send its EEPROM
-- write -- after a failed save, the restart's run would store the very values it is meant to drop.
local function isCurrent(run, msg)
  if S.run ~= run or run.result ~= nil or run.verdict ~= nil or msg == nil or run.waitsFor ~= msg or run.phase == PHASE.RELOAD then return false end
  -- The dashboard's first MSP turn can run before wakeup() after a long pause.
  -- Modes already had a hard silence bound at the send and reply boundaries.
  if run.desc.strictStepDeadline and (run.phase == PHASE.WRITE or run.phase == PHASE.COMMIT)
    and stepExpired(run, nowSeconds()) then return false end
  return true
end

local function unsettledBackgroundIdentity(state)
  local session = _G.rfsuite and _G.rfsuite.session
  local link = state and state.link
  return not link or not state.values or not session
    or state.values.mcuId ~= link.id or session.mcu_id ~= link.id
end

local function lateIdentity(run)
  if run.readWithoutId == true and run.link ~= nil and run.link.id ~= nil then return true end
  return run.background and unsettledBackgroundIdentity(MspRuntime.getState()) or false
end

--- The `sendIf` of every message without one of its own: it goes out only while its run waits for it.
-- The queue asks it at every send
-- and before it flushes buffered bytes, so a message an ended run left behind is withheld at the
-- send, however far the drop of that run's messages got (timedOut) -- the drop cannot be the
-- guarantee, because an instruction-limit stop can interrupt it anywhere.
local function whileCurrent(run)
  return function(msg)
    if isCurrent(run, msg) then
      if lateIdentity(run) then return false end
      -- A caller-owned ground operation may lose its permission before its
      -- next send (including a retry or the EEPROM commit).
      local guard = run.background and run.desc.guard
      return not guard or guard() == true
    end
    if S.run ~= run or run.result then
      logf("debug", "send withheld, its run has ended page=%s", tostring(run.desc.pageId))
    end
    return false
  end
end

-- The message is noted after it is queued: stopped in between, the handler before it is still the one the run
-- waits for and queues it again, and this one is not sent (whileCurrent). The first step has no handler before it:
-- the run then waits for nothing and ends as not saved.
local function queueMessage(queue, run, msg, inFront)
  msg.sendIf = msg.sendIf or whileCurrent(run)
  queue:add(msg, inFront)
  run.waitsFor = msg
end

--- Was a message given up because it was taken off the queue (any clear: the link went, the model armed, another
-- flight controller answers), and not because the flight controller did not answer it?
local function wasDropped(reason)
  return reason == "cleared" or reason == "withheld"
end

--- Does this outcome need no acknowledgement? A save that asked for a restart is a plain success
-- only once the restart was seen. An answer after the reboot proves only that the board is usable:
-- a reboot command lost on the link leaves a board that never restarted answering just the same,
-- and the settings that take effect at boot are then not in effect. Such an outcome stands like a
-- failure, so that it cannot pass for a finished restart by clearing itself.
local function clearsItself(result)
  if type(result) ~= "table" or result.status ~= "done" or result.stillBlocked then return false end
  -- A restart after a failed save reports that nothing was saved; it stands until it is read.
  if result.restart == true then return false end
  -- The model settings could have been skipped even though the FC save succeeded.
  if result.modelSettingsMissingId then return false end
  if result.radioSettingsResult and result.radioSettingsResult ~= "saved" then return false end
  return result.reboot ~= true or result.rebootProven == true
end

-- May this message have gone out? The queue notes the start of a send before it hands the message over, and the time of it
-- after that: a pass stopped in between leaves only the first.
local function wentOut(msg)
  return msg ~= nil and (msg.__sentAt ~= nil or msg.__sendStarted == true)
end

-- Did this run's own restart go out, seen or not? Only the command itself counts: stopped between entering its phase and queueing it,
-- the run still waits for the question in front of it, which has gone out.
local function restartWentOut(run)
  local phase, msg = run.phase, run.waitsFor
  if phase == PHASE.REBOOT then return msg ~= nil and RebootApi ~= nil and msg.command == RebootApi.writeCommand and wentOut(msg) end
  return run.reboot == true and phase ~= PHASE.WRITE and phase ~= PHASE.COMMIT and phase ~= PHASE.PREFLIGHT
end

-- What was sent and not stored is what the flight controller runs now, and no longer what a page has read from it. Kept for
-- each flight controller by command, as pages share records, until a save that carries that very record has stored it.
-- Another save stores the whole configuration and this with it: a restart does not take it back then ("stored"), and the
-- page that sent it still compares with what it read before.
-- Where such a save wanted a restart, that one is owed beside it (`restartOwed`): it ends with a restart, not with a store, as a
-- save of the same command can carry another record and ask for none. A flight controller that has not said who it is and was
-- restarted is taken for the one it is owed for, or each save would restart it again.
local function noteUnstored(run, result)
  -- Pressed before the flight controller had said who it is, the run knows it by the link its question was asked on.
  local all, id = S.unstored or {}, run.mcuId or run.link and run.link.id or ""
  local marks = all[id] or {}
  local steps, taken = run.desc.steps, run.desc.restartBehind
  if result.saved then
    for i = 1, #steps do
      marks[steps[i].command] = nil
      if S.unstoredAny then S.unstoredAny[steps[i].command] = true end
    end
    for command in pairs(marks) do marks[command] = "stored" end
  elseif result.rebootProven then
    for command, mark in pairs(marks) do if mark ~= "stored" then marks[command] = nil end end
  elseif (result.sentAny or result.commitSent) and not run.applyOnly then
    if run.wantsRestart then
      S.restartOwed = S.restartOwed or {}
      S.restartOwed[id] = S.restartOwed[id] or {}
    end
    for i = 1, math.min(run.stepIndex or 0, #steps) do
      local command = steps[i].command
      if marks[command] ~= "stored" then marks[command] = result.commitSent and "stored" or "sent" end
      if run.wantsRestart then S.restartOwed[id][command] = true end
    end
  end
  all[id] = next(marks) and marks or nil
  S.unstored = next(all) and all or nil
  local owed = S.restartOwed
  if restartWentOut(run) then
    if owed then owed[id], owed[""] = nil, nil end
    if id == "" then S.restartOwed = nil end
    if S.unstoredAny then S.unstoredAny.restart = nil end
  elseif result.saved and type(taken) == "number" then -- the caller restarts for this command
    if owed and owed[id] then owed[id][taken] = nil end
    if S.unstoredAny then S.unstoredAny.restart = nil end
  end
end

-- Has the model's arming ended this save? It empties the queue as a lost link does. The runtime has noted the arm by then, and where
-- the open tool was first, that one has (noteArmed). The sensor is not asked here: a reading taken between theirs is kept for a
-- while, and they would see the arm later. A save that is stored and only waits for the restarted flight controller is not cut any more.
local function endedByArm(run)
  if run.background or run.applyOnly or run.restart then return false end
  local _, mspState = getQueue()
  if not run.armed and not (mspState and mspState.lastArmed == true) then return false end
  local phase = run.phase
  return not run.saved or run.reboot == true and (phase == PHASE.COMMIT or phase == PHASE.PREFLIGHT or phase == PHASE.REBOOT)
end

local settle
local function finish(status, extra)
  if not S.run or S.run.result then return end
  -- Asked at the first word only: a release still owed ends the run later, and the model can be armed or disarmed by then.
  -- The no goes first: stopped in the question every time, the save ends all the same.
  if S.run.cutByArm == nil then
    S.run.cutByArm = false
    S.run.cutByArm = endedByArm(S.run)
  end
  -- Something of this run has to be taken back first (driveRelease). What it has come to is kept, and the first word counts.
  if S.run.release then
    if not S.run.verdict then
      S.run.releaseAt, S.run.releaseBy = nowSeconds() + RELEASE_DELAY_SECONDS, nowSeconds() + RELEASE_TIMEOUT_SECONDS
      S.run.verdict = { status = status, extra = extra }
      logf("debug", "release owed before the end page=%s status=%s", tostring(S.run.desc.pageId), tostring(status))
    end
    S.run.waitsFor = nil
    return
  end
  -- A run whose screen went away before it could be dismissed (dismissWhenStored) ends as a
  -- dismissed one, a failure before the EEPROM commit included: it is held for its page.
  if S.run.dismissRequested == true then S.run.dismissed = true end
  local result = {
    status = status,
    saved = S.run.saved == true,
    modelSettingsSaved = S.run.desc.modelSettingsSaved,
    modelSettingsMissingId = S.run.desc.modelSettingsMissingId,
    radioSettingsResult = S.run.desc.radioSettingsResult,
    applyOnly = S.run.applyOnly == true or nil,
    background = S.run.background == true or nil,
    reboot = S.run.reboot == true,
    rebootProven = S.run.rebootProven,
    rtcVerified = S.run.rtcVerified,
    probeDegraded = S.run.probeDegraded == true,
    -- At least one write reached the board or may have: it was acknowledged, or it was sent and
    -- never answered (a lost reply looks the same as a lost request). The firmware applies most
    -- writes to its running configuration at once and only the EEPROM write makes them permanent,
    -- so a save that fails after this may leave the board running new values until it restarts.
    -- A write the board answered with an error was not taken and does not count.
    sentAny = S.run.sentAny == true,
    -- This run was the restart offered after such a failure, not a save.
    restart = S.run.restart == true,
    pageId = S.run.desc and S.run.desc.pageId or nil,
    -- The board the run wrote to (MSP_UID's MCU id at the start), nil if none had identified itself.
    mcuId = S.run.mcuId,
    link = S.run.link,
    -- Whoever asked for the save is not necessarily looking any more. A caller that reports its
    -- outcome in a dialog uses this to stay quiet and let takeResult() report on re-entry
    -- instead, so a message about one page cannot appear on top of another.
    dismissed = S.run.dismissed == true,
  }
  if type(extra) == "table" then
    for k, v in pairs(extra) do result[k] = v end
  end
  -- An earlier store of this save went out and was not acknowledged: whatever ended it since, it may be stored.
  if S.run.storeSent and not result.saved then result.commitSent = true end

  -- Stopped in there twice, the save ends all the same: of every record it is then taken to be so, until a
  -- save that carries that record has stored it (the commands in the table), and a restart to be owed (`restart`).
  -- Nothing is called there: a pass stopped in the same function each time would keep the save open for ever.
  S.run.notings = (S.run.notings or 0) + 1
  if S.run.notings > 2 then
    S.unstoredAny = { restart = S.run.wantsRestart or S.unstoredAny and S.unstoredAny.restart }
  else noteUnstored(S.run, result) end
  S.run.result = result
  settle()
end

settle = function()
  local run = S.run
  local desc, result = run.desc, run.result
  local status = result.status
  -- A dismissed save is held for its page. A callback that already started may have
  -- dismissed the outcome itself, so resuming settlement must not put its notice back.
  if run.background then
    -- The caller owns this result, including where both callback attempts are stopped.
    -- Publish it before releasing the slot or attempting to notify a view.
    run.ticket.result = result
  elseif result.dismissed then
    S.pending[desc.pageId or ""] = { result = result, onDone = desc.onDone }
  elseif not run.onDoneCalls then
    S.outcome = { status = status, result = result,
      clearAt = clearsItself(result) and (nowSeconds() + OUTCOME_LINGER_SECONDS) or nil }
  end

  if not result.dismissed and type(desc.onDone) == "function" and (run.onDoneCalls or 0) < 2 then
    -- The callback belongs to the page, not to the pipeline, so a fault in it must not take the
    -- save down with it -- but discarding the pcall result leaves it invisible everywhere: it
    -- raises no dialog, and the outcome line above still reads "done". Report it and carry on.
    run.onDoneCalls = (run.onDoneCalls or 0) + 1
    local ok, err = pcall(desc.onDone, result)
    if not ok then
      if run.onDoneCalls == 1 and isCpuLimitError(err) then error(err, 0) end
      logf("warn", "onDone failed page=%s err=%s", tostring(desc.pageId), tostring(err))
    end
  end
  -- Noted before the run is let go, so that no stopped pass loses it.
  if run.background and desc.restartBehind == true and result.saved == true and S.owedRestart == nil then
    S.owedRestart = { result = result, armed = run.armedCount, at = run.savedAt }
  end
  S.run = nil
  -- The outcome waits for the tool, or for its page: the dashboard tells the pilot behind the disarm (widgets/dashboard/cells_notice.lua).
  -- Behind the callback, since a page can take the notice down in there for words of its own, and the tool be closing over them.
  if run.cutByArm then S.cutByArm = { result = result } end
  -- An armed flight controller refuses the EEPROM write, and while it is logging it leaves its Blackbox configuration as it was.
  -- The radio can read the arm only behind that. So a save that has just failed is kept for the MSP runtime, which marks it if
  -- the model is read as armed right behind it (tasks/msp/runtime.lua, noteFailedSave).
  S.failed = nil
  if not run.cutByArm and not result.saved and not run.background and not run.applyOnly and not run.restart then
    S.failed = { result = result, at = nowSeconds() }
  end
  -- The notice is written above; the redraw it asks for comes after the run is let go, as the log line does.
  changed()
  -- info rather than debug: whether a save reached the board is not a detail, and this is the
  -- one line that says it. `saved` is the pipeline's own verdict, `reboot`/`rebootProven` say
  -- whether the board was asked to restart and whether it was seen to. Written after the run is let go: a pass
  -- stopped here every time costs this line, not the slot.
  logf("info", "pipeline %s page=%s saved=%s sent=%s restart=%s reboot=%s proven=%s rtc=%s step=%s phase=%s",
    tostring(status), tostring(desc.pageId), tostring(result.saved), tostring(result.sentAny),
    tostring(result.restart), tostring(result.reboot),
    tostring(result.rebootProven), tostring(result.rtcVerified),
    tostring(result.step), tostring(result.phase))
end

local function fail(step)
  finish("failed", { step = step })
end

--- Take back what a step has asked for (`release`), and end the run as it would have ended before. One attempt at a time, and
-- each is judged by what the flight controller says afterwards, not by its answer.
local function driveRelease(now)
  local run = S.run
  local release, verdict = run.release, run.verdict
  if release and (release.kept or now >= run.releaseBy) then
    logf("warn", "%s page=%s", release.kept and "not released" or "release not confirmed", tostring(run.desc.pageId))
    verdict.extra = verdict.extra or {}
    verdict.extra.stillBlocked = true
    run.release, release = nil, nil
  end
  if not release then return finish(verdict.status, verdict.extra) end
  local queue = getQueue()
  if not queue then return end
  local waits = run.waitsFor
  -- Its handler was stopped each time it was called, and is not called again.
  if waits and type(queue.holds) == "function" and not queue:holds(waits) then run.waitsFor, waits = nil, nil end
  if waits or now < run.releaseAt then return end

  local function mine(msg) return S.run == run and run.release ~= nil and run.waitsFor == msg end
  local function again(msg)
    if not mine(msg) then return end
    run.releaseAt = nowSeconds() + RELEASE_PACE_SECONDS
    run.waitsFor = nil
  end
  local function look(msg)
    if not mine(msg) then return end
    local check = release.check
    local question = { command = check.command, payload = {}, client = RELEASE_CLIENT, forLink = run.link, maxRetries = 0,
      simulatorResponse = check.simulatorResponse, sendIf = mine, errorHandler = again,
      processReply = function(given, buf)
        if not mine(given) then return end
        if check.holds(buf) ~= true then return again(given) end
        logf("debug", "released page=%s", tostring(run.desc.pageId))
        run.release = nil -- from here on the next pass ends the run
      end }
    queue:add(question)
    run.waitsFor = question
  end
  logf("trace", "release page=%s command=%s", tostring(run.desc.pageId), tostring(release.command))
  local message = { command = release.command, payload = release.payload, isWrite = true, client = RELEASE_CLIENT, forLink = run.link,
    maxRetries = 0, sendIf = mine, readBack = true,
    processReply = look, errorHandler = look }
  queue:add(message)
  run.waitsFor = message
end

--- Drop the queued messages of a run that ended on a backstop (timedOut). Housekeeping, not the
-- guarantee: what keeps such a message off the board is its sendIf (whileCurrent). Kept owed in the
-- shared state until a clear has run through, so a drop an instruction-limit stop interrupted (the
-- limit is raised on, as everywhere in this file) or one with no queue reachable is done on a later
-- call. Returns true when nothing is owed any more.
local function dropOwedMessages()
  local client = S.owedClear
  if not client then return true end
  local queue = getQueue()
  if not (queue and type(queue.clear) == "function") then return false end
  logf("debug", "timeout: dropping the ended run's queued messages client=%s", tostring(client))
  local ok, err = pcall(queue.clear, queue, client)
  if not ok then
    if isCpuLimitError(err) then error(err, 0) end
    logf("warn", "timeout: dropping the ended run's messages raised client=%s err=%s", tostring(client), tostring(err))
    return false
  end
  S.owedClear = nil
  return true
end

-- For a save that is ended while its message is still with the queue (timedOut, cutShort). A write that was
-- already sent then counts as reached here, because its own give-up will find no current run. Returns whether the commit is out.
local function noteInFlight()
  local msg = S.run.waitsFor
  if S.run.phase == PHASE.WRITE and msg and msg.isWrite and not msg.releases and wentOut(msg) then
    S.run.sentAny = true
  end
  if msg and msg.releases and not msg.triedBefore and not wentOut(msg) then S.run.release = nil end
  -- The same for the commit: one that went out may have been stored, and the notice says so (see its errorHandler). Only
  -- the commit itself: stopped between entering its phase and queueing it, the run still waits for the last write.
  return (S.run.phase == PHASE.COMMIT and msg and EepromApi and msg.command == EepromApi.command
    and wentOut(msg)) or nil
end

local function timedOut(phase)
  if not S.run or S.run.result then return end
  local commitSent = noteInFlight()
  -- A run that ends on a backstop leaves its own messages on the queue. Sent later, they would
  -- still act on the board: a queued EEPROM write would store what the notice calls not saved,
  -- a queued reboot would restart a board long after the pilot moved on. Each carries a sendIf that
  -- withholds it once its run has ended (whileCurrent); they are also dropped, so their handlers
  -- find no current run and change nothing. The drop is owed from before the run ends, and the next
  -- wakeup does what an instruction-limit stop left of it (dropOwedMessages).
  S.owedClear = S.run.client
  finish("timeout", { phase = phase, commitSent = commitSent })
  dropOwedMessages()
end

--- Enter a phase and restart its backstop.
local function enter(phase)
  -- One choke point for every transition in this file, so instrumenting it here reports the
  -- whole pipeline rather than the handful of places somebody remembered to write a line in.
  -- The elapsed time is the previous phase's, which is what tells a wait apart from a stall.
  local now = nowSeconds()
  local before, since = S.run.phase, S.run.phaseStart
  -- The start first, then the phase. Entered again (a handler run once more after a stop), the phase keeps its start,
  -- so its bound still runs out; stopped between the two, the old phase runs on with the new key, and the next entry
  -- keeps that start. A new phase never runs on the start of the one before, but for a commit that is the save's
  -- first write (nothing to write before it): like a first step, it keeps the save's start, so the id read before it
  -- counts against that bound. One assignment: a stop cannot fall between the start and the key it belongs to.
  local key = phase .. ":" .. tostring(S.run.stepIndex)
  if not since or since.key ~= key then
    local first = phase == PHASE.COMMIT and S.run.stepIndex == 0 and since and since.key == PHASE.WRITE .. ":0"
    S.run.phaseStart = { key = key, at = first and since.at or now }
  end
  S.run.phase = phase
  -- Also covers the step index, which queueStep sets just before it enters the write phase.
  changed()
  logf("debug", "phase %s -> %s after %.2fs page=%s",
    tostring(before or "-"), tostring(phase), since and (now - since.at) or 0,
    tostring(S.run.desc and S.run.desc.pageId))
end

local function invalidateSessionKeys()
  local keys = S.run.desc.invalidateSessionKeys
  if type(keys) ~= "table" then return end
  -- What another flight controller has put there meanwhile is not older than this save.
  local id = _G.rfsuite.session and _G.rfsuite.session.mcu_id
  if id and S.run.mcuId and tostring(id) ~= tostring(S.run.mcuId) then return end
  for i = 1, #keys do MspRuntime.retireRecord(keys[i]) end
end

local reload, probeOnce, queueStep

--- The last phase: drop what the page cached, so the values it shows next are read back from
-- the flight controller rather than from before the reboot. A stored save that ends without the restart drops it too.
reload = function()
  enter(PHASE.RELOAD)
  invalidateSessionKeys()
  finish("done")
end

local function startOnconnectWait()
  -- First: stopped behind it, the run waits in this phase and the steps are not run a second time.
  enter(PHASE.ONCONNECT)
  -- Scoped to the connect runner, and only now that the link answers, so its tasks do not burn
  -- their retries into a dead link. Events.reset() is deliberately not used here: it clears the
  -- link state without resetting any runner, so the tasks would keep complete = true and the
  -- clock would never be re-sent -- which is the one thing this step exists for.
  if Events and type(Events.rerunOnconnect) == "function" then
    pcall(Events.rerunOnconnect)
  end
end

--- Read MSP_TX_INFO once. Its second byte is rtcDateTimeIsSet, and the firmware derives that
-- from a RAM value which only MSP_SET_RTC sets and every reset clears -- so the same cheap read
-- serves as the pre-flight control, as the proof that the reset happened, and as the final
-- verification that the connect chain ran through. onValue(nil, reason) when there is no answer, with the
-- queue's reason if it gave the read up.
probeOnce = function(onValue, forLink)
  local queue = getQueue()
  if not queue or not TxInfoApi then
    onValue(nil)
    return
  end
  local run = S.run
  queueMessage(queue, run, {
    command = TxInfoApi.command,
    payload = {},
    client = run.client,
    simulatorResponse = TxInfoApi.simulatorResponse,
    forLink = forLink,
    processReply = function(msg, buf)
      if not isCurrent(run, msg) then return end
      local parsed = TxInfoApi.parse and TxInfoApi.parse(buf) or nil
      local value = parsed and parsed.rtc_datetime_set or nil
      onValue(tonumber(value))
    end,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) then return end
      onValue(nil, reason)
    end,
  })
end

--- The board on the link now, by the MCU id it answered MSP_UID with (tasks/msp/runtime.lua keeps it
-- in its values and drops it when the link goes; in a flight that goes on after a link loss it puts the one
-- from before back until the disarm, while nothing is sent). nil while no board has identified itself.
local function boardId()
  local _, mspState = getQueue()
  local values = mspState and mspState.values
  local id = type(values) == "table" and values.mcuId or nil
  if id == nil or id == "" then return nil end
  return tostring(id)
end

--- Is the board on the link the one a save wrote to? Both ids known and equal; anything else is no.
local function sameBoard(id)
  local now = boardId()
  return id ~= nil and now ~= nil and now == id
end

--- May the restart offered after a failed save reach the board now? A link that answers, the board
-- the save wrote to, and a craft read neither as armed nor of unknown arming state. lib/armed.lua is
-- asked as the screens ask it, through the shared instance when there is one: it keeps "last read
-- armed", which a fresh copy would not have. Returns the answer and a short reason for the log.
local function restartAllowed(run)
  local _, mspState = getQueue()
  if not mspState or mspState.lastConnected ~= true then return false, "no_link" end
  if not sameBoard(run and run.mcuId) then return false, "other_board" end
  if mspState.lastArmed == true then return false, "armed" end
  -- Fail closed: without the module that answers the arming question there is no restart. A
  -- failed load is not remembered, so the next ask tries again.
  if not Armed then
    local req = _G.rfsuite and _G.rfsuite.require
    Armed = (type(req) == "function" and req("lib/armed.lua")) or loadModule("lib/armed.lua")
  end
  if type(Armed) ~= "table" or type(Armed.isArmed) ~= "function" or type(Armed.isUncertain) ~= "function" then
    Armed = nil
    return false, "no_armed_module"
  end
  if Armed.isArmed() == true then return false, "armed" end
  if Armed.isUncertain() == true then return false, "uncertain" end
  -- The restart behind a background write counts from the start of that write: not behind a disarm either.
  if run.armedCount and Armed.changeCount() ~= run.armedCount then return false, "armed" end
  return true
end

--- Ask the flight controller itself whether it is armed: MSP_STATUS, flight-mode bit 0, which the
-- firmware packs from BOXARM = ARMING_FLAG(ARMED) (msp_box.c getBoxIdState). The arming sensor
-- on the radio can hold a stale 0; this answer is current. onResult(true) only for a reply that
-- proves disarmed, in the layout app/pages/setup/accelerometer/calibration.lua reads too: at least
-- 21 bytes, and no extra flight-mode flag bytes before the flags it parses.
-- The answer is dated by the request's send, not by the reply's arrival: the board cannot have
-- sampled its state before it was asked, and a reply read late -- a pass stopped by the instruction
-- limit, a slow link -- is as old as the request. Sent once, so the reply answers that one send;
-- a request the queue never sent (no `__sentAt`) proves nothing.
local function readFcDisarmed(onResult)
  local queue = getQueue()
  if not StatusApi then StatusApi = loadModule("tasks/msp/api/status.lua") end
  if not queue or type(StatusApi) ~= "table" or type(StatusApi.parse) ~= "function" then
    onResult(false, "no_status_api")
    return
  end
  local run = S.run
  queueMessage(queue, run, {
    command = StatusApi.command,
    payload = {},
    client = run.client,
    maxRetries = 0,
    processReply = function(given, buf)
      if not isCurrent(run, given) then return end
      local askedAt = type(given) == "table" and tonumber(given.__sentAt) or nil
      if not askedAt then
        onResult(false, "status_unsent")
        return
      end
      if type(buf) ~= "table" or #buf < 21 or buf[16] ~= 0 then
        onResult(false, "status_layout")
        return
      end
      local ok, status = pcall(StatusApi.parse, buf)
      if not ok or type(status) ~= "table" or type(status.flight_mode_flags) ~= "number" then
        onResult(false, "status_parse")
        return
      end
      if (status.flight_mode_flags & 1) ~= 0 then
        onResult(false, "fc_armed")
        return
      end
      onResult(true, nil, askedAt)
    end,
    errorHandler = function(msg)
      if not isCurrent(run, msg) then return end
      onResult(false, "status_unanswered")
    end,
  })
end

local function queueReboot()
  local queue = getQueue()
  if not queue or not RebootApi then
    fail("reboot")
    return
  end
  enter(PHASE.REBOOT)
  local run = S.run
  queueMessage(queue, run, {
    command = RebootApi.writeCommand,
    payload = RebootApi.buildWritePayload({ rebootMode = 0 }),
    isWrite = true,
    client = S.run.client,
    forLink = run.link,
    -- A board that is rebooting does not acknowledge the command that reboots it, so this
    -- message completes on silence rather than on a reply. Declaring that here is what lets the
    -- queue stop carrying MSP command 68 as a special case in its generic success test.
    -- The restart offered after a failed save sends it once: a second send would go out a queue
    -- timeout (2 s) after the flight controller's "disarmed" answer it rests on, and a frame lost
    -- on the way ends as "restart could not be confirmed" rather than as a later reboot.
    completeAfterAttempt = run.restart == true and 1 or 2,
    -- Its frame, if the transport has not taken it by the completion, is not left for a later flush.
    dropLeftoverOnComplete = run.restart == true or nil,
    -- The restart offered after a failed save is checked again at every send, not only when it is
    -- queued: the firmware takes MSP_REBOOT over telemetry without looking at the arming state.
    -- A withheld reboot ends the run through the errorHandler below. Any reboot goes out only while
    -- its run waits for it (isCurrent).
    sendIf = function(msg)
      if not isCurrent(run, msg) or run.phase ~= PHASE.REBOOT or lateIdentity(run) then return false end
      if not run.restart then return true end
      local allowed, why = restartAllowed(run)
      if allowed and not (run.fcDisarmedAt and (nowSeconds() - run.fcDisarmedAt) <= DISARMED_EVIDENCE_SECONDS) then
        allowed, why = false, "fc_evidence_old"
      end
      if not allowed then logf("warn", "restart withheld at the send reason=%s", tostring(why)) end
      return allowed
    end,
    processReply = function(msg)
      if not isCurrent(run, msg) or run.phase ~= PHASE.REBOOT then return end
      S.run.probeDeadline = nowSeconds() + RECONNECT_TIMEOUT_SECONDS
      S.run.nextProbeAt = 0
      enter(PHASE.PROBE)
      run.waitsFor = nil
    end,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) or run.phase ~= PHASE.REBOOT then return end
      -- The settings are stored and their flight controller has not come back, as far as can be told: the link went behind
      -- the command, another one has come, or one that does not say who it is. Reported as any that does not come back
      -- is: "not saved" would be wrong.
      if run.saved == true then
        logf("warn", "restart not seen to its end (%s) page=%s", tostring(reason), tostring(run.desc.pageId))
        finish("timeout", { phase = "reconnect" })
        return
      end
      fail("reboot")
    end,
  })
end

--- The restart and the wait for the board: after a commit that asked for a reboot, and as the
-- restart offered after a failed save.
local function startReboot()
  -- Pre-flight, and it is a control rather than a step: the flag has to read 1 here, or the
  -- probe cannot tell a board that rebooted from one that never went down. A board answering
  -- RTC_NOT_SUPPORTED, or not answering at all, degrades the pipeline to responsiveness-only
  -- and says so in its result instead of silently claiming a verified reboot.
  enter(PHASE.PREFLIGHT)
  probeOnce(function(value, reason)
    if not S.run then return end
    -- Dropped, not unanswered: a restart queued now would go out whenever the link is back. The settings are
    -- stored, and the notice says that the restart was not confirmed.
    if wasDropped(reason) and not S.run.restart then
      logf("warn", "settings stored, no restart: the read before it was dropped (%s: link lost, armed or another flight controller) page=%s",
        tostring(reason), tostring(S.run.desc.pageId))
      invalidateSessionKeys()
      finish("done")
      return
    end
    -- Not answered, or answered with an error, while the link stays up: the board's id is not asked again before the
    -- restart, so a flight controller that answers behind the same receiver now would take the restart. None is sent; the
    -- notice says the restart was not confirmed.
    if value == nil and not S.run.restart then
      logf("warn", "settings stored, no restart: the read before it was not answered (%s) page=%s",
        tostring(reason), tostring(S.run.desc.pageId))
      invalidateSessionKeys()
      finish("done")
      return
    end
    S.run.probeDegraded = (value ~= 1)
    -- The restart offered after a failed save is checked again here, a round trip after the
    -- press: no reboot is queued into a link that went down, or for a craft that armed since.
    if S.run.restart then
      local allowed, why = restartAllowed(S.run)
      if not allowed then
        logf("warn", "restart abandoned before the reboot reason=%s", tostring(why))
        fail("reboot")
        return
      end
      -- The flight controller's own answer, last: the radio's arming sensor can be stale.
      readFcDisarmed(function(disarmed, reason, askedAt)
        if not S.run then return end
        if not disarmed then
          logf("warn", "restart abandoned before the reboot reason=%s", tostring(reason))
          fail("reboot")
          return
        end
        -- Dated by the request (readFcDisarmed); the reboot's sendIf measures the 2 s from here.
        S.run.fcDisarmedAt = askedAt
        queueReboot()
      end)
      return
    end
    queueReboot()
  end)
end

--- The settings are stored. `givenUp`: that is only found out as the queue gives the commit up; the restart is not
-- asked for then, and the notice says that it was not confirmed. A stopped pass can come here late: the store is
-- dated by the queue, as its answer arrived.
local function afterCommit(msg, givenUp)
  S.run.savedAt = msg.answeredAt or nowSeconds()
  S.run.saved = true
  if S.run.dismissRequested == true then S.run.dismissed = true end
  changed()
  if type(S.run.desc.onSaved) == "function" and not S.run.onSavedCalled then
    -- Read before the call: the callback runs while S.run is still live and may end the run.
    local pageId = S.run.desc.pageId
    local ok, err = pcall(S.run.desc.onSaved)
    if not ok then
      logf("warn", "onSaved failed page=%s err=%s", tostring(pageId), tostring(err))
    end
    if S.run then S.run.onSavedCalled = true end
  end

  if not S.run.reboot then
    reload()
    return
  end

  if givenUp then
    logf("warn", "settings stored, no restart: the commit was given up after its answer page=%s", tostring(S.run.desc.pageId))
    invalidateSessionKeys()
    finish("done")
  else
    startReboot()
  end
end

-- The descriptor carries the profile read by the page and its optional live sensor getter.
-- The current profile is confirmed on the controller, and an available sensor can veto the send.
local function profileMatches(profile)
  if not profile then return true end
  if profile.kind then
    local live = profile.live and profile.live(profile.kind)
    local rate = profile.rateExpected and profile.live and profile.live("rate")
    return (live == nil or live == profile.expected) and (rate == nil or rate == profile.rateExpected)
  end
  local current = type(profile.read) == "function" and profile.read(1) or 1
  return current == profile.expected
end

-- Verification reads must reach the controller, including if a reply handler was interrupted.
local function verifyRead(run, command, simulated, holds, onMatch, onFailure, timeout, quietOf)
  local queue = getQueue()
  if not queue then return onFailure("unanswered") end
  local function answered(msg, buf)
    if not isCurrent(run, msg) then return end
    local matches = holds(buf)
    if matches then
      onMatch()
    else
      onFailure(matches == nil and "unanswered" or "refused")
    end
  end
  queueMessage(queue, run, {
    command = command,
    payload = {},
    fresh = true,
    simulatorResponse = simulated,
    client = run.client,
    forLink = run.link,
    maxRetries = 0,
    timeout = timeout,
    quietOf = quietOf,
    processReply = answered,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) then return end
      if reason == "max_retries" and msg.buf then return answered(msg, msg.buf) end
      onFailure("unanswered", reason)
    end,
  })
end

-- `ahead`: a write follows. An armed flight controller says so in the same answer (byte 7, bit 0: BOXARM), before the radio's
-- sensor does, and the write would still be taken: the reason is "armed" then.
local function askProfile(run, profile, onMatch, onFailure, ahead)
  if type(profile.expected) ~= "number" then return onFailure("unanswered") end
  -- MSP_STATUS: zero extra mode flags at byte 16, PID and rate indices at 24 and 26.
  -- Only these bytes are needed for a profile check, including the simulator reply.
  local offset = profile.kind == "rate" and 26 or 24
  local last = profile.rateExpected and 26 or offset
  local simulated = {}
  for i = 1, last do simulated[i] = 0 end
  simulated[offset] = profile.expected - 1
  if profile.rateExpected then simulated[26] = profile.rateExpected - 1 end
  local armed
  verifyRead(run, 101, simulated, function(buf)
    if type(buf) ~= "table" or #buf < last or buf[16] ~= 0 then return nil end
    armed = ahead and buf[7] & 1 ~= 0
    return not armed and buf[offset] == profile.expected - 1
      and (not profile.rateExpected or buf[26] == profile.rateExpected - 1) and profileMatches(profile)
  end, onMatch, function(outcome, reason) onFailure(outcome, armed and "armed" or reason) end)
end

-- Another flight controller answered. `run.otherBoard` is noted first, with the link it answered on, which can be a later one
-- than the page was read on: a handler stopped after it, which the queue then gives up, comes here again from the request's
-- error handler.
local function otherBoard(run, id)
  if id then
    logf("warn", "identity changed read=%s answered=%s", run.link.id, id)
    run.otherBoard = { id = id, link = type(MspRuntime.linkNow) == "function" and MspRuntime.linkNow() or nil }
  end
  -- On retry after a stop, isCurrent rejects a finished run and otherBoardAnswered ignores a replaced link.
  if type(MspRuntime.otherBoardAnswered) == "function" then
    local ok, err = pcall(MspRuntime.otherBoardAnswered, run.otherBoard.link, run.otherBoard.id)
    if not ok then
      if isCpuLimitError(err) then error(err, 0) end
      logf("warn", "identity change notification failed: %s", tostring(err))
    end
  end
  finish("failed", { reason = "other_board" })
end

-- `lost`: the write's reply did not arrive. Another flight controller may answer behind the same
-- receiver by then, so the board is asked who it is before its record counts as this save's.
local function verifyWrite(run, index, step, payload, profile, lost)
  local function failed()
    if run.otherBoard then return otherBoard(run) end
    finish("failed", { step = step.label or tostring(step.command), verification = true })
  end
  if not step.readCommand then
    local following = run.desc.steps[index + 1]
    if not (profile and profile.kind) or following and following.profileCheck then return queueStep(index + 1) end
    -- Switched between the question and the write, it went into the other profile: not stored there.
    return askProfile(run, profile, function() queueStep(index + 1) end, failed)
  end
  local readId = lost and run.link and run.link.id
  if readId and UidApi then
    local answered
    return verifyRead(run, UidApi.command, UidApi.simulatorResponse, function(buf)
      local parsed = UidApi.parse(buf)
      answered = type(parsed) == "table" and parsed.mcuId or nil
      if not answered or answered == "" then return nil end
      return answered == readId
    end, function() verifyWrite(run, index, step, payload, profile) end, function(reason)
      if reason == "refused" then return otherBoard(run, answered) end
      failed()
    end)
  end
  local function readRecord()
    -- `readSkip`: that many bytes the reply has in front of what was written.
    local skip = step.readSkip or 0
    local expected = payload
    if skip > 0 then expected = table.move(payload, 1, #payload, skip + 1, {}) for i = 1, skip do expected[i] = 0 end end
    verifyRead(run, step.readCommand, expected, function(buf)
      -- A later firmware can answer fields behind these, which a shorter write leaves as they are. A shorter reply is no answer.
      if type(buf) ~= "table" or #buf < #expected then return false end
      for i = 1, #payload do
        if buf[i + skip] ~= bit32.band(payload[i], 0xFF) then return false end
      end
      return true
    end, function() queueStep(index + 1) end, failed)
  end
  if profile and profile.kind then
    askProfile(run, profile, readRecord, failed)
  else
    readRecord()
  end
end

-- An answer to a write that was sent more than once, or was given up, may still come. It names only its command, so the next
-- write of that command would be taken for stored on the strength of it, and may never have arrived. Which commands that
-- holds for is kept with the link, beyond this save.
local function noteRepeated(command)
  local link = MspRuntime.getState().link
  if not link then return end
  link.repeatedWrites = link.repeatedWrites or {}
  link.repeatedWrites[command] = true
end

-- Behind the answer to another question nothing older comes any more (Runtime.nextMarker).
local function askMarker(run, step, onward, try)
  local queue = getQueue()
  if not queue or try > MspRuntime.MARKER_COUNT then
    return finish("failed", { step = step.label or tostring(step.command),
      reason = step.check and step.check.within and "fc_unanswered" or nil })
  end
  local function answered(msg) if isCurrent(run, msg) then onward() end end
  queueMessage(queue, run, {
    command = MspRuntime.nextMarker(),
    payload = {},
    fresh = true,
    simulatorResponse = {},
    client = run.client,
    forLink = run.link,
    maxRetries = 0,
    processReply = answered,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) then return end
      if reason == "refused" or (reason == "max_retries" and msg.buf) then return answered(msg) end
      if reason == "max_retries" then return askMarker(run, step, onward, try + 1) end
      finish("failed", { step = step.label or tostring(step.command),
        reason = reason == "withheld" and lateIdentity(run) and "read_required" or nil })
    end,
  })
end

local askBeforeStore

-- `try`: the store goes out once, on the answer to a question (askBeforeStore); nil for one without, which the queue repeats.
local function queueStore(run, try)
  local queue = getQueue()
  if not queue then return fail("commit") end
  queueMessage(queue, run, {
    command = EepromApi.command,
    payload = {},
    isWrite = true,
    client = S.run.client,
    forLink = run.link,
    maxRetries = try and 0 or nil,
    timeout = try and STORE_REPLY_SECONDS or nil,
    processReply = function(msg)
      if not isCurrent(run, msg) then return end
      afterCommit(msg)
    end,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) then return end
      -- With `buf` its answer had come (tasks/msp/queue.lua), and the handling of it was stopped.
      -- Stored then, but no restart from here, whatever the reason: the clean-up behind it can have been stopped too,
      -- and the model been armed in between. A restart follows only from the commit's own reply.
      if msg.buf then
        afterCommit(msg, true)
      elseif try and (reason == "max_retries" or reason == "refused") then
        run.storeSent = run.storeSent or wentOut(msg) or nil
        askBeforeStore(run, try + 1, true)
      else
        -- Sent and its answer lost (cleared with an arming or a link loss, or given up), or refused, which the firmware
        -- does only while armed and then stores the settings at the disarm: the flight controller may have stored them.
        -- Told apart from a commit that never went out. Its send counts from its start (`__sendStarted`, tasks/msp/queue.lua):
        -- a stop after it can leave the bytes to be flushed on a later pass, before the send is noted.
        finish("failed", { step = "commit", commitSent = wentOut(msg),
          reason = reason == "withheld" and lateIdentity(run) and "read_required" or nil })
      end
    end,
  }, try ~= nil)
end

-- Is its clock set (MSP_TX_INFO)? onward(set), or onLost(reason) without an answer that says so: nil where it can be asked
-- again, else the question was taken away. A restart clears the clock.
local function askClock(run, simulated, onward, onLost, timeout, quietOf)
  verifyRead(run, TxInfoApi.command, simulated, function(buf)
    local clock = type(buf) == "table" and buf[2] or nil
    if clock == nil then return nil end
    return clock == 1
  end, function() onward(true) end,
    function(outcome, reason)
      if outcome == "refused" then return onward(false) end
      onLost(reason ~= "max_retries" and reason ~= "refused" and reason or nil)
    end, timeout, quietOf)
end

-- The question before the store, and the store right behind its answer. Behind the answers to the writes no earlier one about
-- the clock comes any more; asked again (`again`), a marker sees to that. Behind a lost store the queue holds the next one back
-- for a while, and the question waits that out. `try` counts the stores; the phase's bound and the marker's own end a flight
-- controller that does not answer.
askBeforeStore = function(run, try, again)
  local function ends(why, reason)
    logf("warn", "not stored: %s page=%s", why, tostring(run.desc.pageId))
    finish("failed", { step = "commit", reason = reason == "withheld" and lateIdentity(run) and "read_required" or nil })
  end
  if try > STORE_TRIES then return ends("no answer to it") end
  local function ask()
    askClock(run, { 0, 1 }, function(set)
      if not set then return ends("the flight controller has restarted") end
      logf("trace", "the clock stands, the store goes out page=%s", tostring(run.desc.pageId))
      queueStore(run, try)
    end, function(reason)
      if reason then return ends(reason, reason) end
      askBeforeStore(run, try, true)
    end, STORE_REPLY_SECONDS, EepromApi.command)
  end
  if again then askMarker(run, { label = "commit" }, ask, 1) else ask() end
end

local function queueCommit()
  if not getQueue() or not EepromApi then
    fail("commit")
    return
  end
  enter(PHASE.COMMIT)
  if S.run.clockSet then askBeforeStore(S.run, 1) else queueStore(S.run) end
end

-- A further answer to an earlier write of this command can still come: cleared up first, then `onward`. True where it is.
local function clearsUp(run, index, step, onward)
  local link = MspRuntime.getState().link
  local repeated = link and link.repeatedWrites
  -- A write that is read back proves itself.
  if not repeated or not repeated[step.command] or step.readCommand then return false end
  logf("debug", "write waits for an earlier answer page=%s step=%d", tostring(run.desc.pageId), index)
  askMarker(run, step, function()
    repeated[step.command] = nil
    onward()
  end, 1)
  return true
end

local queueWrite, queueCheck
-- The answer a step rests on (`within`) did not come in time, or was too old when its write could go out: asked anew, twice
-- at most for each step.
local function askAnew(run, index, step, payload, queue, why)
  run.staleAnswers = (run.staleAnswers or 0) + 1
  logf("debug", "check %s page=%s step=%d", why, tostring(run.desc.pageId), index)
  if run.staleAnswers <= 2 then return queueCheck(run, index, step, payload, queue) end
  finish("failed", { step = step.label or tostring(step.command), check = "unanswered", reason = "fc_unanswered" })
end

queueWrite = function(run, index, step, payload)
  local queue = getQueue()
  if not queue then
    fail(step.label or tostring(step.command))
    return
  end
  if clearsUp(run, index, step, function() queueWrite(run, index, step, payload) end) then return end
  local profile = step.profileCheck or (index == 1 and run.desc.profileCheck or nil)
  local msg = {
    command = step.command,
    payload = payload,
    isWrite = true,
    client = run.client,
    forLink = run.link,
    releases = step.release ~= nil or nil,
    triedBefore = step.tries ~= nil or nil,
    -- Checked and verified writes are sent once. A lost reply says nothing about whether the board
    -- took the values, and a retry could write into another profile. Verified records can establish
    -- that the values were taken by reading them back.
    maxRetries = (step.check ~= nil or profile ~= nil or step.readCommand ~= nil) and 0 or nil,
    -- Sent once, so the one reply window has to hold a slow link: it opens at the first part of the
    -- record, which goes out in up to seven.
    timeout = profile ~= nil and 5.0 or nil,
    -- A lost answer is made up for by the read, or by the question behind the release, see writesLost in the queue.
    readBack = step.readCommand ~= nil or step.release ~= nil,
    processReply = function(given)
      if (given.__retryCount or 0) > 1 then noteRepeated(step.command) end
      if not isCurrent(run, given) then return end
      if not S.run.sentAny then
        logf("trace", "first write acknowledged page=%s step=%d", tostring(S.run.desc.pageId), index)
      end
      S.run.sentAny = S.run.sentAny or step.release == nil
      verifyWrite(run, index, step, payload, profile)
    end,
    errorHandler = function(given, reason)
      if wentOut(given) then noteRepeated(step.command) end
      if not isCurrent(run, given) then return end
      if not wentOut(given) and step.release and not step.tries then run.release = nil end -- never sent, so there is nothing to take back
      if given.profileChanged then
        finish("failed", { reason = "profile_changed" })
        return
      end
      -- With `buf` its answer had come (tasks/msp/queue.lua) and the handling of it was stopped; a
      -- write sent once gets no second answer to go on from. It is taken, so the save goes on here.
      if reason == "max_retries" and (given.buf ~= nil or (step.readCommand and wentOut(given))) then
        logf("debug", "write given up, checking the save result page=%s step=%d",
          tostring(S.run.desc.pageId), index)
        S.run.sentAny = S.run.sentAny or step.release == nil
        verifyWrite(run, index, step, payload, profile, given.buf == nil)
        return
      end
      -- "refused" means the board answered this write with an error on some attempt. The
      -- firmware's refusals of a write are a function of its payload, apart from the armed-gated
      -- ones, and an armed craft clears the queue first; so a write refused once was refused on
      -- every attempt and was not taken. A write given up unanswered, or cleared after it was
      -- sent, may have been taken.
      if reason ~= "refused" and wentOut(given) then
        logf("debug", "write unanswered after it was sent page=%s step=%d reason=%s",
          tostring(S.run.desc.pageId), index, tostring(reason))
        S.run.sentAny = S.run.sentAny or step.release == nil
        if reason == "max_retries" and step.check and step.check.again and (step.tries or 0) < 3 then
          step.tries = (step.tries or 0) + 1
          return queueCheck(run, index, step, payload, queue)
        end
      end
      if reason == "withheld" and lateIdentity(run) then
        finish("failed", { step = step.label or tostring(step.command), reason = "read_required" })
      elseif given.tooOld then
        askAnew(run, index, step, payload, queue, "too old for its write")
      else
        fail(step.label or tostring(step.command))
      end
    end,
  }
  -- The UID reply can queue this write in a different pass from its first send. Check again at
  -- every send and every flush of it: the queue asks `sendIf` for each while bytes of it are still
  -- to go, a chunk the transport refused stays in the transmit buffer, and the board acts on the
  -- request only once its last chunk arrives. It is sent once (maxRetries above).
  if profile then
    local current = whileCurrent(run)
    msg.sendIf = function(given)
      if not current(given) or given.profileChanged then return false end
      if not profileMatches(profile) then
        logf("warn", "profile changed before the first send page=%s expected=%s", tostring(run.desc.pageId),
          tostring(profile.expected))
        given.profileChanged = true
        return false
      end
      return true
    end
  end
  if step.check and step.check.within then
    local current, askedAt = whileCurrent(run), run.checkedAt
    msg.sendIf = function(given)
      if not current(given) then return false end
      given.tooOld = askedAt == nil or nowSeconds() - askedAt > step.check.within
      return not given.tooOld
    end
  end
  -- Before it is handed over: from here on it may be out.
  if step.release then run.release = step.release end
  -- One that has to follow its check at once goes before what was queued meanwhile.
  queueMessage(queue, run, msg, step.check ~= nil and step.check.within ~= nil)
end

--- The read a step's `check` asks for, and its write only when the answer holds.
-- With `within`, the answer has to be the one to this very question, or it says nothing of now: an earlier one, of whoever
-- asked, is told from it by its command alone. So a marker goes first, behind which nothing older can come, the question
-- is sent once, and one that gets no answer in time is asked anew, with a marker of its own, twice at most.
queueCheck = function(run, index, step, payload, queue, marked)
  local check = step.check
  local label = step.label or tostring(step.command)
  if type(check) == "table" and check.within and not marked then
    return askMarker(run, step, function()
      local link = MspRuntime.getState().link
      if link and link.repeatedWrites then link.repeatedWrites[step.command] = nil end
      queueCheck(run, index, step, payload, queue, true)
    end, 1)
  end
  -- Before the question and not behind it where the write has to follow the answer at once.
  if type(check) == "table" and (check.within or check.again) and clearsUp(run, index, step, function() queueCheck(run, index, step, payload, queue) end) then return end
  -- A check that cannot be asked fails closed: the write it guards is not sent unchecked.
  if type(check) ~= "table" or check.command == nil or type(check.holds) ~= "function" then
    logf("warn", "check malformed page=%s step=%d", tostring(run.desc.pageId), index)
    finish("failed", { step = label, check = "refused" })
    return
  end
  logf("trace", "check before write page=%s step=%d command=%s", tostring(run.desc.pageId), index,
    tostring(check.command))
  queueMessage(queue, run, {
    command = check.command,
    payload = {},
    simulatorResponse = check.simulatorResponse,
    client = run.client,
    forLink = run.link,
    fresh = check.within ~= nil or nil,
    maxRetries = check.within and 0 or nil,
    processReply = function(msg, buf)
      if not isCurrent(run, msg) then return end
      local ok, holds = pcall(check.holds, buf)
      if not ok and isCpuLimitError(holds) then error(holds, 0) end
      -- No time noted: the pass was stopped right behind the send.
      if ok and holds == true and check.within and (not msg.__sentAt or nowSeconds() - msg.__sentAt > check.within) then
        return askAnew(run, index, step, payload, queue, "answered too late")
      end
      if ok and holds == true then
        logf("trace", "check held page=%s step=%d", tostring(run.desc.pageId), index)
        run.checkedAt = msg.__sentAt
        queueWrite(run, index, step, payload)
        return
      end
      -- nil: the reply could not be judged (too short, unreadable), which is not a "no"
      local outcome = (ok and holds == nil) and "unanswered" or "refused"
      logf("warn", "check %s the write page=%s step=%d err=%s", outcome == "refused" and "refused" or "could not judge",
        tostring(run.desc.pageId), index, ok and "-" or tostring(holds))
      finish("failed", { step = label, check = outcome, reason = outcome == "refused" and check.reason or nil })
    end,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) then return end
      if check.within and reason == "max_retries" then return askAnew(run, index, step, payload, queue, "unanswered") end
      logf("warn", "check unanswered page=%s step=%d reason=%s", tostring(run.desc.pageId), index,
        tostring(reason))
      finish("failed", { step = label, check = "unanswered",
        reason = reason == "withheld" and lateIdentity(run) and "read_required" or nil })
    end,
  }, check.within ~= nil)
end

-- `payload` is given for the first step only: start() resolves it before the run exists.
queueStep = function(index, payload)
  local steps = S.run.desc.steps
  if index > #steps then
    if S.run.applyOnly then
      finish("done", { applied = true })
    else
      queueCommit()
    end
    return
  end

  local step = steps[index]
  local queue = getQueue()
  if not queue then
    fail(step.label or tostring(step.command))
    return
  end

  if payload == nil then
    local reason
    payload, reason = stepPayload(step)
    if not payload then
      logf("warn", "step payload failed page=%s step=%d err=%s", tostring(S.run.desc.pageId),
        index, tostring(reason))
      fail(step.label or tostring(step.command))
      return
    end
  end

  S.run.stepIndex, S.run.staleAnswers = index, nil
  if index > 1 then enter(PHASE.WRITE) end
  local run = S.run
  if step.check ~= nil then
    queueCheck(run, index, step, payload, queue)
    return
  end
  local profile = step.profileCheck or (index == 1 and run.desc.profileCheck or nil)
  if profile and profile.kind then
    askProfile(run, profile, function() queueWrite(run, index, step, payload) end,
      function(outcome, reason)
        local why = outcome == "refused" and (reason or "profile_changed") or nil
        if reason == "withheld" and lateIdentity(run) then why = "read_required" end
        finish("failed", { reason = why,
          step = step.label or tostring(step.command), check = outcome })
      end, true)
    return
  end
  queueWrite(run, index, step, payload)
end

local function queueIdentity(queue, run, readId)
  queueMessage(queue, run, {
    command = UidApi.command,
    payload = {},
    client = run.client,
    forLink = run.link,
    simulatorResponse = UidApi.simulatorResponse,
    maxRetries = 2,
    timeout = 1.5,
    processReply = function(msg, buf)
      if not isCurrent(run, msg) then return end
      local ok, parsed = pcall(UidApi.parse, buf)
      if not ok and isCpuLimitError(parsed) then error(parsed, 0) end
      local id = ok and type(parsed) == "table" and parsed.mcuId or nil
      if id == readId then
        logf("trace", "identity matched id=%s", readId)
        if run.confirm then
          -- The caller's own save follows. Let go only after it was told: stopped before, the answer comes again.
          run.desc.onConfirmed()
          S.run = nil
          changed()
          return
        end
        -- A profile can change during the UID round trip.
        if not profileMatches(run.desc.profileCheck) then
          logf("warn", "profile changed during the identity read page=%s expected=%s", tostring(run.desc.pageId),
            tostring(run.desc.profileCheck.expected))
          finish("failed", { reason = "profile_changed" })
          return
        end
        queueStep(1, run.firstPayload)
        run.firstPayload = nil
      elseif id and id ~= "" then
        otherBoard(run, id)
      else
        logf("warn", "identity unanswered id=%s", readId)
        finish("failed", { reason = "fc_unanswered" })
      end
    end,
    errorHandler = function(msg, reason)
      if not isCurrent(run, msg) then return end
      if run.otherBoard then
        -- Dropped: the link has gone, by what the runtime was told or by itself. Else it has not been told yet.
        if wasDropped(reason) then finish("failed", { reason = "other_board" }) else otherBoard(run) end
      elseif wasDropped(reason) then
        -- No write was sent yet, so the step that did not complete is the identity read itself.
        finish("failed", { step = "identity" })
      else
        logf("warn", "identity unanswered id=%s reason=%s", readId, tostring(reason))
        finish("failed", { reason = "fc_unanswered" })
      end
    end,
  })
end

-- Before the first write, and before the id, which stays the last question in front of it. Asked twice; the id tells of a
-- flight controller that does not answer.
local function askFirst(run, begin, again)
  askClock(run, TxInfoApi.simulatorResponse, function(set)
    run.clockSet = set
    begin()
  end, function(reason)
    if reason then
      finish("failed", { step = "identity", reason = reason == "withheld" and lateIdentity(run) and "read_required" or nil })
    elseif again then begin()
    else askFirst(run, begin, true) end
  end)
end

local APPLY_ONLY = {}
local BACKGROUND = {}
local CONFIRM = {}

-- A background write that found the slot taken (`desc.waits`). It is given up where it can no longer be what was asked
-- for: a newer one of its kind, the model armed since the press, even if it is disarmed again, a lost link, or too late.
-- The caller learns every end from its ticket, as of a run.
local function endWaiting(entry, reason)
  local desc = entry.desc
  desc.ticket.result = { status = "failed", saved = false, sentAny = false, background = true, reason = reason, pageId = desc.pageId }
  logf("info", "waiting write given up page=%s reason=%s", tostring(desc.pageId), tostring(reason))
  if type(desc.onDone) == "function" then
    local ok, err = pcall(desc.onDone, desc.ticket.result)
    if not ok then logf("warn", "onDone failed page=%s err=%s", tostring(desc.pageId), tostring(err)) end
  end
end

local function armedChanges()
  local req = _G.rfsuite and _G.rfsuite.require
  local shared = type(req) == "function" and req("lib/armed.lua") or nil
  return type(shared) == "table" and type(shared.changeCount) == "function" and shared.changeCount() or nil
end

-- The list is never there without an entry, wherever a pass is stopped: whoever asks whether something waits asks for the list.
local function takeWaiting(ticket, pageId)
  local list = S.waiting or {}
  for i = 1, #list do
    local desc = list[i].desc
    if desc.ticket == ticket or (pageId ~= nil and desc.pageId == pageId) then
      local entry = list[i]
      if #list == 1 then S.waiting = nil else table.remove(list, i) end
      return entry
    end
  end
end

local function waitForSlot(desc, evidence)
  local _, mspState = getQueue()
  if type(evidence) ~= "table" or type(desc.ticket) ~= "table" or desc.ticket.result ~= nil or desc.ticket.accepted then
    return false, "descriptor"
  end
  if not mspState then return false, "msp_queue_unavailable" end
  if mspState.lastArmed == true then return false, "armed" end
  local older = takeWaiting(nil, desc.pageId)
  local entry = { desc = desc, evidence = evidence, link = MspRuntime.linkNow(), armed = armedChanges(), at = nowSeconds() }
  local list = S.waiting or {}
  list[#list + 1] = entry
  S.waiting = list
  logf("info", "waiting for the slot page=%s running=%s", tostring(desc.pageId), tostring(S.run and S.run.desc.pageId))
  if older then endWaiting(older, "replaced") end
  return true
end

--- Begin a save. Returns false and a reason when the pipeline refuses to start one.
function M.start(desc, mode, evidence, waited)
  local applyOnly = mode == APPLY_ONLY
  local background = mode == BACKGROUND
  local confirm = mode == CONFIRM
  -- Every refusal below says so. A save that never started is what a pilot reports as "it did
  -- not save", and until now the five paths out of this function were silent -- so the record
  -- of a refused save and the record of a save that failed on the wire looked the same:
  -- nothing at all.
  if type(desc) ~= "table" or type(desc.steps) ~= "table" then
    logf("warn", "refused reason=descriptor")
    return false, "descriptor"
  end
  -- Settlement owns the slot until the previous page has been notified.
  if S.run then
    if background and desc.waits and ensureDeps() then return waitForSlot(desc, evidence) end
    logf("warn", "refused reason=busy page=%s running=%s", tostring(desc.pageId),
      tostring(S.run.desc and S.run.desc.pageId))
    return false, "busy"
  end
  if not ensureDeps() then
    logf("warn", "refused reason=msp_runtime_unavailable page=%s", tostring(desc.pageId))
    return false, "msp_runtime_unavailable"
  end
  -- The wizard may explicitly commit an already matching running configuration.
  -- An accidental empty background descriptor continues to be refused.
  local commitOnly = background and desc.commitOnly == true and next(desc.steps) == nil and type(desc.guard) == "function"
  if desc.commitOnly ~= nil and not commitOnly then return false, "descriptor" end
  if background and (type(evidence) ~= "table" or type(evidence.link) ~= "table"
      or type(desc.ticket) ~= "table" or desc.ticket.result ~= nil or (desc.ticket.accepted and not waited)
      or (#desc.steps == 0 and not commitOnly) or desc.reboot or (desc.guard ~= nil and type(desc.guard) ~= "function")) then
    return false, "descriptor"
  end
  if applyOnly or background then
    if (#desc.steps == 0 and not commitOnly) or desc.reboot or not EepromApi or not RebootApi then
      return false, "descriptor"
    end
    for _, step in ipairs(desc.steps) do
      local back = step.release and step.release.command
      if step.command == EepromApi.command or step.command == RebootApi.writeCommand
          or back and (back == EepromApi.command or back == RebootApi.writeCommand) then
        return false, "descriptor"
      end
    end
  end

  local queue, mspState = getQueue()
  if not queue then
    logf("warn", "refused reason=msp_queue_unavailable page=%s", tostring(desc.pageId))
    return false, "msp_queue_unavailable"
  end
  -- An ended run's drop still owed goes first, and ends here either way: the client name may be this
  -- save's own, so a drop left for later could take this save's messages. What it could not drop is
  -- withheld at the send (whileCurrent).
  dropOwedMessages()
  S.owedClear = nil

  -- While the model is armed the firmware only marks the configuration dirty and answers the
  -- EEPROM write with an error, so a save started here would report a failure the pilot cannot
  -- act on. Refuse it in one place instead of in none.
  if mspState and mspState.lastArmed == true then
    logf("warn", "refused reason=armed page=%s", tostring(desc.pageId))
    return false, "armed"
  end

  if not background and not confirm and type(MspRuntime.pageReadNeedsRefresh) == "function" and MspRuntime.pageReadNeedsRefresh() then
    logf("warn", "refused reason=read_required page=%s", tostring(desc.pageId))
    return false, "read_required"
  end

  -- The first step's payload is resolved before the run exists, so a builder that fails here is a
  -- refusal with nothing queued, and an instruction-limit stop leaves no run behind.
  local firstPayload = nil
  if #desc.steps > 0 then
    local reason
    firstPayload, reason = stepPayload(desc.steps[1])
    if not firstPayload then
      logf("warn", "refused reason=payload page=%s err=%s", tostring(desc.pageId), tostring(reason))
      return false, "payload"
    end
  end

  local reboot = desc.reboot
  if type(reboot) == "function" then
    local ok, value = pcall(reboot)
    -- Stopped by the instruction limit, the page's answer is not known: raised on before the run exists, as for the
    -- payload above, so no save starts without a restart the page asked for, and the next press asks again.
    if not ok and isCpuLimitError(value) then error(value, 0) end
    reboot = ok and value == true
  else
    reboot = reboot == true
  end

  local link, readId
  if background then
    link, readId = evidence.link, evidence.id
    -- The identity of an unidentified read cannot be acquired retroactively when the first
    -- UID comes in. A formerly identified link can still wait for the same board to return.
    if readId ~= link.id or unsettledBackgroundIdentity(mspState) then return false, "read_required" end
  elseif confirm then
    -- The model's file follows the flight controller on the link now, not the one the page was opened on.
    link = evidence
    readId = link.id
  else
    link = type(MspRuntime.pageLink) == "function" and MspRuntime.pageLink() or nil
    readId = link and link.id
  end
  if readId and readId ~= "" then
    if not UidApi then UidApi = loadModule("tasks/msp/api/uid.lua") end
    if type(UidApi) ~= "table" or type(UidApi.parse) ~= "function" or UidApi.command == nil then
      logf("warn", "refused reason=identity_unavailable page=%s", tostring(desc.pageId))
      return false, "identity_unavailable"
    end
  end

  local mcuId = readId
  if not background then mcuId = boardId() end
  S.run = {
    desc = desc,
    applyOnly = applyOnly,
    background = background,
    confirm = confirm,
    ticket = background and desc.ticket or nil,
    client = desc.client or ("save:" .. tostring(desc.pageId or "page")),
    reboot = reboot,
    -- Of its own or behind it: owed where the save is lost (noteUnstored).
    wantsRestart = (reboot or desc.restartBehind) and true or nil,
    saved = false,
    dismissed = false,
    stepIndex = 0,
    phase = PHASE.WRITE,
    phaseStart = { key = PHASE.WRITE .. ":0", at = nowSeconds() },
    -- The board the writes go to; a restart offered after this save fails reaches only that one.
    mcuId = mcuId,
    -- Armed since then, no restart goes out behind the save (driveOwedRestart), however late a stopped pass ends it.
    armedCount = background and desc.restartBehind == true and armedChanges() or nil,
    -- The link the page was opened on. The queue sends the run's writes to that flight controller only.
    link = link,
    -- An unidentified read cannot be renewed in a run that waits behind the UID request.
    -- Keep this evidence with the run even after the page/tool has closed.
    readWithoutId = link ~= nil and (readId == nil or readId == ""),
  }
  if not background then
    S.pending[desc.pageId or ""] = nil
    dropOutcome(desc.pageId)
  end
  changed()

  logf("info", "start page=%s steps=%d reboot=%s client=%s",
    tostring(desc.pageId), #desc.steps, tostring(reboot), tostring(S.run.client))
  local run = S.run
  local function begin()
    if readId and readId ~= "" then
      run.firstPayload = firstPayload
      queueIdentity(getQueue(), run, readId)
    else
      queueStep(1, firstPayload)
    end
  end
  -- Only these two store nothing. A save without a step does: what the flight controller runs, and a restart takes that away.
  if applyOnly or confirm or not (TxInfoApi and TxInfoApi.command) then begin() else askFirst(run, begin) end
  return true
end

--- Apply volatile changes with the same identity, link and queue guards as a Save.
function M.startApply(desc)
  return M.start(desc, APPLY_ONLY)
end

-- Started from here and not as the run before it settles: that one's pass has done its work.
local function driveWaiting()
  local list = S.waiting
  local _, mspState = getQueue()
  local now = nowSeconds()
  for i = #list, 1, -1 do
    local entry = list[i]
    local reason = nil
    if (mspState and mspState.lastArmed == true) or armedChanges() ~= entry.armed then reason = "armed"
    elseif MspRuntime.linkNow() ~= entry.link then reason = "no_link"
    elseif now - entry.at > WAIT_SECONDS then reason = "expired" end
    -- Started in a pass that was stopped before it was taken off the list, and perhaps through by now.
    local started = S.run ~= nil and S.run.ticket == entry.desc.ticket or entry.desc.ticket.result ~= nil
    if started or reason then
      takeWaiting(entry.desc.ticket)
      if not started then endWaiting(entry, reason) end
    end
  end
  local first = S.waiting and S.waiting[1]
  if not first or S.run then return end
  local ok, reason = M.start(first.desc, BACKGROUND, first.evidence, true)
  takeWaiting(first.desc.ticket)
  if not ok then endWaiting(first, reason) end
end

--- Does this background write still wait for the slot?
function M.isWaiting(ticket)
  for _, entry in ipairs(S.waiting or {}) do
    if entry.desc.ticket == ticket then return true end
  end
  return false
end

--- A persisted, callback-owned write from a read outside the tool. A background operation
-- occupies the same transmit slot and uses the same UID and link checks, without the page notice.
-- The caller owns the ticket and can recover the terminal result after a stopped callback. With `desc.waits` it is never
-- refused as busy: it waits for the slot, and a newer one of the same `pageId` takes its place.
function M.startBackground(desc, evidence)
  return M.start(desc, BACKGROUND, evidence)
end

--- Ask the flight controller on the link who it is before a save that writes only its model's file: another one
-- can have taken its place behind a receiver that stayed on. `desc.onConfirmed` runs once the known id has
-- answered. Another id, or none, ends as a failed save with the notice of one. Returns false alone where there is
-- nobody to ask (no link, or a flight controller without an id), and false with a reason where it is refused.
function M.confirmBoard(desc)
  if not ensureDeps() then return false end
  local _, mspState = getQueue()
  local link = mspState and mspState.link
  if not link or link.up ~= true or link.cleaned ~= true or mspState.lastConnected ~= true
    or link.id == nil or link.id == "" then return false end
  desc.steps = {}
  return M.start(desc, CONFIRM, link)
end

--- End only the caller's own background run. Any message still queued for it
--- is withheld by whileCurrent; no unrelated foreground save is affected.
function M.cancelBackground(ticket)
  local run = S.run
  local waiting = type(ticket) == "table" and takeWaiting(ticket)
  if waiting then endWaiting(waiting, "cancelled") return true end
  if type(ticket) ~= "table" or not run or not run.background or run.ticket ~= ticket then return false end
  -- Ended by a pass that was stopped before the caller got its result.
  if run.result then
    ticket.result = run.result
    return true
  end
  local msg = run.waitsFor
  local sent = wentOut(msg)
  local commit = run.phase == PHASE.COMMIT and msg and msg.command == 250
  if sent and msg.isWrite and not commit then run.sentAny = true end
  -- The queue may already possess the EEPROM acknowledgement even though
  -- its callback was stopped. Preserve the observed board outcome.
  if commit and msg.buf then run.saved, run.savedAt = true, msg.answeredAt or nowSeconds() end
  finish("failed", { reason = "cancelled", commitSent = commit and (sent or msg.buf ~= nil) or nil })
  return true
end

--- Does this outcome leave the board running values that are not stored? A save that failed or
-- timed out before its EEPROM commit was acknowledged, after at least one of its writes was.
-- Such a board runs those values until it restarts and the stored ones after, so the notice
-- offers the restart that ends the difference.
function M.offersRestart(result)
  return type(result) == "table" and result.restart ~= true and result.applyOnly ~= true and result.background ~= true
    and (result.status == "failed" or result.status == "timeout")
    and result.saved ~= true and result.sentAny == true
end

-- Behind a lost link the flight controller has to say first who it is: until then the answer is yes, for any of them.
local function isKept(boards, command)
  if not boards or not ensureDeps() then return false end
  local id = boardId()
  for board, marks in pairs(boards) do
    if marks[command] and (id == nil or board == id or board == "") then return true end
  end
  return false
end

--- Did a save leave values of this write command on the flight controller without storing them, or a restart owed for them? A page
-- that writes, or asks for a restart, only where something differs from what it read does it then in any case.
-- `restartOnly`: only the restart, for a caller that has just read what the flight controller runs.
function M.unstored(command, restartOnly)
  local any = S.unstoredAny
  if any and (any.restart or not restartOnly and not any[command]) then return true end
  return isKept(S.restartOwed, command) or not restartOnly and isKept(S.unstored, command)
end

--- Can a restart be sent right now? A link that answers, the board the failed save wrote to, and a
-- craft not read as armed -- the pipeline's own half of the check; the screen adds the arming
-- sensor's uncertain state.
function M.restartPossible()
  if S.run and S.run.background then return false end
  if not ensureDeps() then return false end
  local queue, mspState = getQueue()
  local result = S.outcome and S.outcome.result or nil
  return queue ~= nil and mspState ~= nil and mspState.lastConnected == true
    and mspState.lastArmed ~= true
    and sameBoard(type(result) == "table" and result.mcuId or nil)
end

-- MSP_REBOOT for the board `result` names, then the same wait for it that a save asking for a reboot goes
-- through. Nothing is written or stored. Returns false and a reason when it refuses.
local function restartBoard(result, why, armedCount)
  if not ensureDeps() then
    logf("warn", "restart refused reason=msp_runtime_unavailable")
    return false, "msp_runtime_unavailable"
  end
  local queue, mspState = getQueue()
  if not queue then
    logf("warn", "restart refused reason=msp_queue_unavailable")
    return false, "msp_queue_unavailable"
  end
  dropOwedMessages()
  S.owedClear = nil
  -- The same refusal start() makes: a board that is armed is not restarted from here.
  if mspState and mspState.lastArmed == true then
    logf("warn", "restart refused reason=armed")
    return false, "armed"
  end
  -- A restart needs a board that answers; without a link the reboot could only wait in the queue.
  if not mspState or mspState.lastConnected ~= true then
    logf("warn", "restart refused reason=no_link")
    return false, "no_link"
  end
  -- Only the board the failed save wrote to: another one connected since runs nothing unsaved of
  -- this save. An id that is not known on either side refuses as well.
  if not sameBoard(result.mcuId) then
    logf("warn", "restart refused reason=other_board")
    return false, "other_board"
  end

  local pageId = result.pageId
  S.run = {
    desc = { pageId = pageId, steps = {} },
    client = "save:" .. tostring(pageId or "page") .. ":restart",
    reboot = true,
    restart = true,
    saved = false,
    dismissed = false,
    stepIndex = 0,
    phase = PHASE.PREFLIGHT,
    phaseStart = { key = PHASE.PREFLIGHT .. ":0", at = nowSeconds() },
    mcuId = result.mcuId,
    link = result.link,
    armedCount = armedCount,
  }
  dropOutcome()
  changed()
  logf("info", "restart after %s page=%s", why, tostring(pageId))
  startReboot()
  return true
end

--- The restart offered after such a failure.
function M.restartAfterFailure()
  if S.run then
    logf("warn", "restart refused reason=busy")
    return false, "busy"
  end
  local result = S.outcome and S.outcome.result or nil
  if not M.offersRestart(result) then
    logf("warn", "restart refused reason=nothing_to_restore")
    return false, "nothing_to_restore"
  end
  return restartBoard(result, "a failed save")
end

-- The restart behind a background write that is stored (`desc.restartBehind = true`; a command: the caller restarts for it), where the
-- flight controller takes the values over only as it starts. A run of its own: a background write has no page to hold and no notice.
-- Not once the model was armed since the save began, nor late: then the notice of a save whose restart was not seen tells the pilot.
local function driveOwedRestart()
  local owed = S.owedRestart
  if S.run then
    -- Begun by a pass that was stopped before it had said so.
    if S.run.restart == true then S.owedRestart = nil end
    return
  end
  local ok, why = false, nil
  if armedChanges() ~= owed.armed then why = "armed"
  elseif nowSeconds() - owed.at > RESTART_OWED_SECONDS then why = "late"
  else ok, why = restartBoard(owed.result, "a stored background write", owed.armed) end
  if not ok then
    logf("warn", "restart behind a stored write not sent page=%s reason=%s", tostring(owed.result.pageId), tostring(why))
    S.outcome = { status = "done", result = { status = "done", saved = true, reboot = true, refused = true, pageId = owed.result.pageId } }
    changed()
  end
  S.owedRestart = nil
end

--- The read after the connect steps: whether they set the clock again.
local function askLastRead(forLink)
  probeOnce(function(value)
    if not S.run then return end
    S.run.rtcVerified = (value == 1)
    reload()
  end, forLink)
end

--- Drive the phases that wait on time rather than on a reply. Called from the run loop.
function M.wakeup()
  if S.run and S.run.result then settle() end
  -- A successful save's notice still needs a tick after its run ends.
  if S.outcome and S.outcome.clearAt and nowSeconds() >= S.outcome.clearAt then
    S.outcome = nil
    changed()
  end
  if S.owedClear then
    ensureDeps()
    dropOwedMessages()
  end
  if S.owedRestart then driveOwedRestart() end
  if S.waiting and ensureDeps() then driveWaiting() end
  if not S.run then return end
  -- The run state is shared and the module handles above are NOT: they are upvalues of THIS
  -- instance, and there is more than one. A page starts the save through its own copy, loaded
  -- with loadScript; the host drives this function through a copy the memoizer handed it. So an
  -- instance that never ran start() has every handle at nil -- and the probe below would then
  -- take its "no API module" branch, report the board unanswerable, and keep doing so until the
  -- bound expired. Measured: one MSP_TX_INFO on the wire, the pre-flight, and none after the
  -- reboot, on a board that had already come back.
  ensureDeps()
  local now = nowSeconds()
  if S.run.verdict then return driveRelease(now) end

  if S.run.phase == PHASE.PROBE then
    if now > S.run.probeDeadline then
      timedOut("reconnect")
      return
    end
    -- A stop entering this phase can leave the reboot in the slot instead of a probe.
    local waiting = S.run.waitsFor
    if (not waiting or waiting.isWrite) and now >= S.run.nextProbeAt then
      S.run.nextProbeAt = now + PROBE_INTERVAL_SECONDS
      probeOnce(function(value)
        if not S.run or S.run.phase ~= PHASE.PROBE then return end
        if value == nil then
          -- Unanswered, so the board is not back yet. Keep probing until the bound.
          S.run.waitsFor = nil
          return
        end
        -- Answered, so the flight controller is usable again. A flag of 0 additionally proves
        -- the reset really happened; a flag of 1 means it could not be proven from here. That is
        -- not a failure -- the settings are stored -- and it is not reported as a finished
        -- restart either: see clearsItself() and the outcome the host draws for it. The error is
        -- one-sided: a GPS that sets the clock from its own date before this answer, or the connect
        -- chain re-sending it after a link drop, makes a restarted board read 1 as well, but once
        -- the pre-flight read 1, only a reset clears the flag.
        S.run.rebootProven = S.run.rebootProven == true or ((not S.run.probeDegraded) and value == 0)
        -- Nothing is asked in the next phase yet; a message noted there is its own read.
        S.run.waitsFor = nil
        startOnconnectWait()
      end)
    end
    return
  end

  if S.run.phase == PHASE.ONCONNECT then
    -- The bound first, as in every other phase: a pass stopped every time on the way out must not keep it open.
    if (now - S.run.phaseStart.at) > ONCONNECT_TIMEOUT_SECONDS then
      timedOut("onconnect")
      return
    end
    -- The probe takes the answer of whichever flight controller is there. The connect tasks ask who it is, and another one
    -- says nothing about the restart of the one that was saved to.
    if S.run.rebootProven and S.run.mcuId and boardId() and not sameBoard(S.run.mcuId) then S.run.rebootProven = false end
    local active = Events and type(Events.isOnconnectActive) == "function"
      and Events.isOnconnectActive() == true
    if not active then
      enter(PHASE.VERIFY)
      askLastRead()
    end
    return
  end

  if S.run.phase == PHASE.RELOAD then
    -- Stopped there every time: the settings are stored and read again when the page opens, so it ends.
    if (now - S.run.phaseStart.at) > STEP_TIMEOUT_SECONDS then finish("done") else reload() end
    return
  end

  if S.run.phase == PHASE.WRITE or S.run.phase == PHASE.COMMIT
    or S.run.phase == PHASE.PREFLIGHT or S.run.phase == PHASE.REBOOT
    or S.run.phase == PHASE.VERIFY then
    -- The bound first: a pass stopped at the same place every time must not keep the phase open.
    if stepExpired(S.run, now) then
      timedOut(S.run.phase)
    -- The last read is asked again where a stop came between the phase and the question, at the probe's pace: a read
    -- queued and stopped before it was noted stays queued until it is withheld at its send.
    elseif not S.run.waitsFor and S.run.phase == PHASE.VERIFY then
      if now >= (S.run.nextAskAt or 0) then
        S.run.nextAskAt = now + PROBE_INTERVAL_SECONDS
        -- Only to the flight controller of this save: another one connected since says nothing about it.
        askLastRead(S.run.link)
      end
    elseif not S.run.waitsFor then
      fail(S.run.phase)
    end
  end
end

--- The run that still has something to send, or nil. Behind the restart's command a save only waits for the flight controller.
-- The run keeps its result as it ends, see leftUndone. One that stands here with its result was stopped as it ended: what it
-- owes comes with the next wakeup.
function M.stillSending()
  if S.owedRestart then driveOwedRestart() end
  local run = S.run
  if run and (run.result or run.release or run.phase ~= PHASE.PROBE and run.phase ~= PHASE.ONCONNECT and run.phase ~= PHASE.VERIFY) then
    return run
  end
end

--- Whether an ended run did less than was asked for: nothing taken or stored, or stored without the restart it needs. Told
-- by the closing tool, as no page is left to show the outcome. A block against arming that may still stand counts as well, and
-- so does a restart behind a stored write that was refused: it had no run, its notice stands until it has been read.
function M.leftUndone(run)
  local refused = S.outcome and S.outcome.result
  if refused and refused.refused then return true end
  local result = run and run.result
  return result ~= nil and (result.stillBlocked or not (result.saved or result.applied or result.rebootProven)
    or result.status == "done" and result.reboot and result.rebootProven == nil)
end

--- Has a step of the save set something that is still to be taken back? The closing tool stays for it (ui/home.lua).
function M.owesRelease()
  return S.run ~= nil and S.run.result == nil and S.run.release ~= nil
end

--- End a save that takes too long for a closing tool; true where there was one to end. What it has set is taken back all the same.
function M.cutShort()
  if M.owesRelease() and not S.run.verdict then
    logf("warn", "cut short by the closing tool page=%s", tostring(S.run.desc.pageId))
    finish("failed", { commitSent = noteInFlight() })
    return true
  end
end

function M.isActive()
  return S.outcome ~= nil or (S.run ~= nil and S.run.result == nil)
end

function M.isForegroundActive()
  return S.outcome ~= nil or (S.run ~= nil and not S.run.background and S.run.result == nil)
end

--- Does the notice of a save cover the screen: a run that was not dismissed, or an outcome that still stands?
-- getProgress() answers a table then.
function M.coversScreen()
  return S.outcome ~= nil or (S.run ~= nil and not S.run.background and not S.run.result and S.run.dismissed ~= true)
end

--- Is a finished save still waiting to be read? The page is free to change at that point --
-- what is held is only the notice.
function M.hasOutcome()
  return S.outcome ~= nil
end

--- The page must not change under a save that reboots: whoever entered the values waits for the
-- outcome rather than walking away from a flight controller that is mid-restart. Blocking here
-- means the page does not change, not that the script is suspended -- run() and the MSP tick
-- keep going, which is the whole difference from a native modal.
--
-- From the EEPROM acknowledgement onward the settings are stored, so nothing is protected by
-- holding the user any longer and the overlay becomes dismissible; the pipeline then finishes
-- headless and reports itself the next time the page is entered.
--
-- The same while the flight controller is asked who it is before the model's file is written (confirmBoard): the page
-- holds the values, and nothing of them is on its way yet. The question ends by itself.
function M.blocksNavigation()
  return S.run ~= nil and not S.run.result and (S.run.reboot == true or S.run.confirm == true) and S.run.dismissed ~= true
end

function M.isDismissible()
  -- Not while something is still to be taken back: what that comes to has to be told.
  return S.run ~= nil and not S.run.background and not S.run.result and not S.run.release and S.run.saved == true and S.run.dismissed ~= true
end

function M.dismiss()
  if S.outcome then
    dropOutcome()
    changed()
    return true
  end
  if not S.run or S.run.background or S.run.result or S.run.release or S.run.saved ~= true then return false end
  S.run.dismissed = true
  changed()
  return true
end

--- The screen showing a save that holds the page goes away without the press that would dismiss it:
-- the tool opened from the dashboard closes when fullscreen is left or the model arms, and it cannot
-- refuse to. Such a run is dismissed as Back dismisses it -- at once if its settings are stored, else
-- the moment the EEPROM commit is acknowledged -- and one that ends before that is held for its page
-- all the same, so its outcome is reported where Back's would be: when that page is entered again.
-- A run that does not hold the page (no restart) is left alone, as Back leaves it.
function M.dismissWhenStored()
  if not M.blocksNavigation() or S.run.confirm then return false end
  -- The restart offered after a failed save stores nothing, so there is no moment at which it
  -- could be dismissed as stored, and it belongs to no page that would claim it on re-entry. It
  -- finishes without a screen and its outcome stands in the notice the next time the tool opens.
  if S.run.restart == true then return false end
  if S.run.saved == true then
    S.run.dismissed = true
    changed()
  else
    S.run.dismissRequested = true
  end
  return true
end

--- The tool has read the model as armed and empties the queue next: what that ends, the arming has ended.
function M.noteArmed()
  if S.run then S.run.armed = true end
end

--- The tool goes, and a save it was asked for has not reached its first write (`pressed`: not even this pipeline). It needs
-- the page and ends here; the notice says so when the tool is opened again. `armed`: it is the model's arming that ends it.
function M.endUnsent(pressed, armed)
  if S.run and S.run.confirm then
    S.run.cutByArm = armed == true
    finish("failed", { reason = "page_changed" })
  elseif pressed and not S.outcome then
    ensureDeps() -- this instance need not have run a save yet, and the id is asked through them
    local result = { status = "failed", saved = false, reason = "page_changed", mcuId = boardId() }
    if armed then S.cutByArm = { result = result } end
    S.outcome = { status = "failed", result = result }
    changed()
  end
end

--- The screen comes back before a dismissal asked for by dismissWhenStored could be applied (the
-- tool is opened again during the writes or the EEPROM commit): the request is withdrawn, so the
-- run reports in the notice on that screen, a failure included, instead of being held for its page.
-- A run that is already dismissed stays dismissed, as after Back.
function M.reclaim()
  if S.run and S.run.dismissed ~= true then S.run.dismissRequested = nil end
end

--- Whoever is on screen renders this; the pipeline draws nothing itself.
--
-- It also reports a FINISHED save, once, until somebody dismisses it. The outcome of a save is
-- the same subject as its progress and belongs in the same box; a second surface for it is what
-- put a native dialog on top of this one.
function M.getProgress()
  if not S.run or S.run.background or S.run.result then
    if not S.outcome then return nil end
    return {
      phase = "outcome",
      status = S.outcome.status,
      result = S.outcome.result,
      done = 1,
      total = 1,
      fraction = 1,
      indeterminate = false,
      saved = S.outcome.result and S.outcome.result.saved == true,
      dismissible = true,
      terminal = true,
    }
  end
  if S.run.dismissed == true then return nil end

  local steps = S.run.desc.steps
  local total = #steps + (S.run.applyOnly and 0 or 1)
  local done = S.run.stepIndex or 0
  local label = nil
  local indeterminate = false

  if S.run.phase == PHASE.WRITE then
    label = steps[S.run.stepIndex] and steps[S.run.stepIndex].label or nil
  elseif S.run.phase == PHASE.COMMIT then
    label = nil
  else
    -- Past the commit there is nothing left to count: what remains is a wait on the flight
    -- controller. The phase is reported and whoever draws it names it.
    done = total
    indeterminate = true
  end

  return {
    phase = S.run.phase,
    label = label,
    done = done,
    total = total,
    fraction = total > 0 and (done / total) or 0,
    indeterminate = indeterminate,
    saved = S.run.saved == true,
    restart = S.run.restart == true,
    dismissible = M.isDismissible(),
    title = S.run.desc.title,
  }
end

--- Claim the outcome of a save that finished while nobody was looking, once. Called by a page
-- when it is entered. The outcome goes into the same box a save that was watched to the end
-- reports in (see finish()), which the host draws over the page that is now on screen. The
-- callback the save was started with is still called, but the page has just reloaded, so what it
-- does to the page's own state is not what reports the outcome.
function M.takeResult(pageId)
  -- While another save runs, the box shows that save's progress, and its own finish() would
  -- replace an outcome put there now. The entry stays held for the next time the page is entered.
  if S.run then return nil end
  local key = pageId or ""
  local entry = S.pending[key]
  if type(entry) ~= "table" then return nil end
  local result = entry.result
  if type(result) == "table" then
    S.outcome = { status = result.status, result = result,
      clearAt = clearsItself(result) and (nowSeconds() + OUTCOME_LINGER_SECONDS) or nil }
    changed()
  end
  S.pending[key] = nil
  if type(entry.onDone) == "function" then
    local ok, err = pcall(entry.onDone, entry.result)
    if not ok then
      logf("warn", "pending onDone failed page=%s err=%s", tostring(key), tostring(err))
    end
  end
  return entry.result
end

--- Moves whenever anything getProgress() reports may have changed. A caller that redraws on a
-- change compares this number and asks getProgress() for the table only when it moved.
function M.getRevision()
  return S.revision
end

--- Lets this module leave memory once there is nothing left for it to drive. The run, the outcome and the
-- results held for a page are in the shared state and stay; the next caller loads the module again. Answers
-- whether it went, for a caller that has to drop a reference of its own.
function M.release()
  if S.run or S.waiting or S.owedClear or S.owedRestart or (S.outcome and S.outcome.clearAt) then return false end
  if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("tasks/msp/save_pipeline.lua") end
  return true
end

function M.reset()
  while S.waiting do endWaiting(takeWaiting(S.waiting[1].desc.ticket), "cancelled") end
  S.run = nil
  S.owedClear, S.owedRestart = nil, nil
  S.pending = {}
  S.outcome, S.cutByArm, S.failed = nil, nil, nil
  changed()
end

return M
