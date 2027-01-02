--[[
  Lightweight events manager for RFSuite (EdgeTX port)
  - Monitors MSP runtime and sets `rfsuite.session.isConnected` with hysteresis
  - Minimal dependency set to avoid heavy startup costs
]]

if type(_G) == "table" and type(_G.__rfsuite_events_module) == "table" then
  return _G.__rfsuite_events_module
end

local Events = {}

local function loadModule(path)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local MspRuntime = nil
local Log = nil
local Env = nil
local ModelNameStore = nil
local FlightRecord = nil
-- The Tune Advisor capture (tasks/events/tune_capture.lua), loaded only while a capture has work
-- and is due. See driveTuneCapture.
local TuneCapture = nil
-- The battery configuration re-ask (tasks/events/battery_config_reask.lua), loaded only once a
-- connect has finished without that configuration. See driveBatteryReask.
local BatteryReask = nil
-- Where the settings in the session were read from (lib/read_origin.lua).
local Origin = nil
-- The read of the cell count the flight controller detected (tasks/events/pack_cells_read.lua), loaded
-- only while a count is a guess. See drivePackCellsRead.
local PackCellsRead = nil

-- Per-category task runners cache will be stored at `_G.rfsuite.tasks.events`
local function ensureEventRunner(name)
  if type(name) ~= "string" then return nil end
  _G.rfsuite = _G.rfsuite or {}
  _G.rfsuite.tasks = _G.rfsuite.tasks or {}
  _G.rfsuite.tasks.events = _G.rfsuite.tasks.events or {}
  local cached = _G.rfsuite.tasks.events[name]
  if type(cached) == "table" then return cached end
  if cached == false then return nil end

  local ok, mod = pcall(loadModule, "tasks/events/" .. name .. "/tasks.lua")
  if not ok or type(mod) ~= "table" then
    if Log and type(Log.emit) == "function" then
      pcall(Log.emit, "rfsuite.events", "no runner for events/" .. tostring(name), "debug")
    end
    _G.rfsuite.tasks.events[name] = false
    return nil
  end

  _G.rfsuite.tasks.events[name] = mod
  return mod
end

local CONNECT_STABLE_SECONDS = 0.6
local DISCONNECT_STABLE_SECONDS = 2.0
-- How long a link that came back after a loss in flight waits for an armed reading the radio has
-- received since, before it is taken for a new session after all. See settleFlightAfterGap.
local FLIGHT_CONFIRM_SECONDS = 5.0

local state = {
  linkUpSince = nil,
  linkDownSince = nil,
  linkStableUp = false,
  lastArmed = nil,
  -- Which arm/disarm category still has work, if either does. See driveEdgeRunner below.
  edgeRunner = nil,
  -- The edge is taken in, but its runner has not been started yet: a disarm's waits for the next call.
  edgeStarts = false,
  -- This wakeup made the first call of a task marked `ownPass` (Events.passTaken).
  passTaken = false,
  -- The link went down while the craft was armed, and the flight was kept rather than dropped.
  flightKept = false,
  -- The link is back after such a loss, and whether the craft is still flying is not known yet:
  -- the time it came back, until settleFlightAfterGap decides.
  flightPendingSince = nil,
  -- The widget is running telemetry_bg's armed-state-only pass because the connect tasks hold the
  -- full one back. Kept only to log the change of pass once rather than on every wakeup.
  armingFlagsOnly = false,
  -- The connect-time pass has published the armed state since it began; logged once per connect.
  armedSourceSeen = false,
  -- The craft has armed on this link, so the battery configuration is not asked for again until
  -- the link goes down (see driveBatteryReask). Kept across a link loss in flight, with the flight.
  armedThisLink = false,
  -- The re-ask's code failed to load (a load stopped by the instruction limit, say); not tried
  -- again before this time. Cleared with the link and with a kept flight's end.
  reaskLoadAfter = 0,
  -- The same for the read of the cell count (drivePackCellsRead); cleared with that count (dropBoardCells).
  cellsLoadAfter = 0,
  -- A kept flight was just ended as a new session, and no disarmed pass has come since: the MSP
  -- runtime may still hold the old flight's armed state, so only a current armed reading counts as
  -- this session's first arm (stopBatteryReask).
  reaskAfterKept = false,
  -- The link was held down since the re-ask last had nothing to take back: a configuration it brought in
  -- is the ended link's (dropReaskedConfig).
  reaskLinkEnded = false,
  -- It was taken back: the craft may be armed any moment, so the re-ask does not wait before it asks.
  reaskAtOnce = false,
  -- Inside that window: since when the craft has been read as armed without a break.
  reaskKeptArmedSince = nil,
}

-- The argument a runner's wakeup is called with. One table for every call rather than a
-- constructor per call: onconnect is woken on every pass while the link is up, for as long as
-- the script runs. `context` is set immediately before each call. Reusing it is safe only while
-- no task keeps it or writes into it: runner.wakeup in common/runner.lua hands it to the task
-- as `pcall(module.wakeup, args)`, and every task under tasks/events/ either ignores it or hands
-- it to a task in common/ that ignores it. A task that stored it (`M.args = args`) would read what
-- the latest call set, and a field a task wrote into it would reach every later call, so a task
-- that needs `context` after its call copies the string.
local wakeupArgs = { context = nil }

-- One pass of an arm or disarm runner, and whether it still has work.
--
-- The runner completes AT MOST ONE task per wakeup by design: it takes the first eligible entry
-- of the manifest, calls it and returns. So an edge that wakes it exactly once runs the first
-- entry and nothing else -- and not even that one to the end, because a task waiting on an MSP
-- reply needs a later pass to report itself complete. Measured on the disarm chain: `flight_stats`
-- was started and never marked complete, and `dataflash_summary` behind it was never started at
-- all. `onconnect` above does not have this problem because it is called on every pass while it
-- says it is active; this is the same shape for the two edge categories.
local function driveEdgeRunner(category, context)
  local runner = ensureEventRunner(category)
  if not runner then return false end

  if state.edgeStarts then
    if type(runner.resetAllTasks) == "function" then
      -- Reset on BOTH edges, because neither is a one-off. The runner marks a task complete
      -- when it reports itself finished and never looks at it again; without this the first
      -- arm of a session would be the only one an onarm task ever saw. A task that does not
      -- report itself finished fares no better: it is re-queued on a timeout it can only meet
      -- by being called twice inside 25 s, and the runner gives up on it after three rounds.
      -- Made again at once where it was stopped: the instruction limit raises once in a widget call.
      local ok, err = pcall(runner.resetAllTasks)
      if not ok then ok, err = pcall(runner.resetAllTasks) end
      if not ok and Log and type(Log.emit) == "function" then
        pcall(Log.emit, "rfsuite.events", category .. ".resetAllTasks error: " .. tostring(err), "error")
      end
    end
    state.edgeStarts = false
  end

  if type(runner.wakeup) == "function" then
    wakeupArgs.context = context
    local ok, err = pcall(runner.wakeup, wakeupArgs)
    if ok and type(runner.passTaken) == "function" and runner.passTaken() == true then
      state.passTaken = true
    end
    if not ok and err ~= runner.lastWakeupError and Log and type(Log.emit) == "function" then
      runner.lastWakeupError = err
      pcall(Log.emit, "rfsuite.events", category .. ".wakeup error: " .. tostring(err), "error")
    end
  end

  if type(runner.active) == "function" then
    local ok, active = pcall(runner.active)
    return ok and active == true
  end
  return false
end

local function ensureDeps()
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not Log then Log = loadModule("lib/log.lua") end
  if not Env then Env = loadModule("lib/env.lua") end
  if not Origin then Origin = loadModule("lib/read_origin.lua") end
end

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, v = pcall(getTime)
    if ok and type(v) == "number" then return v / 100 end
  end
  if type(os) == "table" and type(os.clock) == "function" then return os.clock() end
  return 0
end

--- Collects the whole memory. That costs no instructions, but on a radio it can take longer than the mark of a widget's pass
--- counts, so the sensor search caps are told that the pass goes on (lib/sensors.lua).
local function collectAll()
  if type(collectgarbage) == "function" then collectgarbage("collect") end
  local Sensors = loadModule("lib/sensors.lua")
  if type(Sensors) == "table" and Sensors.passGoesOn then Sensors.passGoesOn() end
end

local function ensureSession()
  _G.rfsuite = _G.rfsuite or {}
  _G.rfsuite.session = _G.rfsuite.session or {}
end

local function modelNameStore()
  if ModelNameStore == nil then
    ModelNameStore = loadModule("lib/model_name_store.lua") or false
  end
  if type(ModelNameStore) ~= "table" then return nil end
  return ModelNameStore
end

-- The flight controller's cell count and the read that is out for it (drivePackCellsRead).
local function dropBoardCells(session)
  if PackCellsRead then PackCellsRead.stop() end
  PackCellsRead, session.boardCells, session.boardCellsWanted, session.cellsSensedAt = nil, nil, nil, nil
  session.packOffUnsure = nil -- of the pack before as well (lib/pack_cells.lua)
  state.cellsLoadAfter = 0
end

-- A link coming up is, as far as anything here can tell, a fresh pack and a fresh session, and
-- that is what ends the record of the one before it: the statistics and the flight clock go, and
-- the board's flight count is zeroed until the connect chain has read this board's. A record
-- still open has no honest end to it and goes with them.
local function endSession(session, strict)
  session.flightcount = 0
  if Origin then Origin.endSession(session, Log) end
  -- A flight controller that answered the Tune Advisor with "no such command" is asked again on
  -- the next connection: it may have been flashed in between.
  -- And a flight it saved is no longer taken to be held by the board's next reading: a fresh pack
  -- restarted the board, so that reading is saved beside it as before (tasks/events/tune_capture.lua).
  if type(session.tuneCapture) == "table" then
    session.tuneCapture.noCommand = nil
    if session.tuneCapture.held ~= nil and Log and type(Log.emit) == "function" then
      pcall(Log.emit, "rfsuite.events", "tune capture: new link, saved flights no longer taken as held", "debug")
    end
    session.tuneCapture.held = nil
  end
  if FlightRecord and type(FlightRecord.reset) == "function" then
    if strict then FlightRecord.reset() else pcall(FlightRecord.reset) end
  end
  -- The cell count belongs to the pack, and a new link may be a new pack.
  dropBoardCells(session)
end

-- A flight kept across a link loss that did not go on: what the disconnect and the connect edge
-- would have done to it, done now. The flight log's entry goes with the record -- the craft
-- disarmed somewhere in the gap, so there is no honest duration and no line. The arm-edge
-- detector is reset as the disconnect resets it (#278), so a craft that is armed after all opens
-- a record of its own from here.
-- Not through lib/require.lua, and not through the caching loader a tool hosted by the dashboard
-- puts over loadScript (widgets/dashboard/tool_host.lua): the capture's code leaves once it has
-- nothing left to do.
local function loadPlain(path)
  local utils = _G.rfsuite and _G.rfsuite.utils
  local loader = utils and utils.loadScriptUncached or loadScript
  local chunk = loader(_G.rfsuite.paths.core .. "/" .. path, (_G.rfsuite and _G.rfsuite.loadMode) or "bt")
  if type(chunk) ~= "function" then return false end
  local ok, mod = pcall(chunk)
  return ok and type(mod) == "table" and mod or false
end

-- Takes a configuration the re-ask brought in out of the session once the link it was read on has
-- ended. The next connect clears it only when its own battery read starts, which two lost reads in
-- front of it can put off past the opening of the dashboard: the battery profile menu would offer the
-- last flight controller's capacities, and a choice would send the wrong index to this one. One read
-- by the connect itself stays as before, and so does one a page has put in its place. A pause in which
-- the runtime is not called (the standalone tool open) ends nothing, as for the connect's own.
-- Never in flight, or the low-voltage alert would lose its line: where the craft was armed when the link
-- went, it goes on the first pass with the link back and the craft disarmed that may run the connect
-- tasks. It does not wait for the disarm's tasks, whose reads can take longer than the dashboard needs to
-- open; the flight log has its cell count from the flight itself. Whether that flight counted as the same one makes no difference: the connect
-- tasks run again after it and read the configuration afresh.
-- The re-ask is open again from here until the next arm: should that read be lost as well, or the
-- disconnect have been stopped before it reset the connect tasks, nothing else would fetch it and the
-- next flight would have no low-voltage alert.
-- The marks go last, so that a call stopped on the way is made again.
local function dropReaskedConfig()
  local session = _G.rfsuite and _G.rfsuite.session
  local reasked = type(session) == "table" and session.reaskedBatteryConfig or nil
  if reasked == nil then
    state.reaskLinkEnded = false
    return
  end
  if session.batteryConfig == reasked then session.batteryConfig = nil end
  if session.battery_config == reasked then session.battery_config = nil end
  state.armedThisLink = false
  state.reaskLoadAfter = 0
  state.reaskAtOnce = true
  if BatteryReask and type(BatteryReask.reset) == "function" then
    pcall(BatteryReask.reset, "its configuration was of the ended link")
  end
  session.reaskedBatteryConfig = nil
  state.reaskLinkEnded = false
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events", "battery configuration of the ended link dropped", "debug")
  end
end

-- Whether a flight can still be going on although the MSP runtime reads the craft as disarmed. It stops
-- holding its last armed state a little before settleFlightAfterGap gives a kept flight up, and it can see an
-- armed reading later than that one has (lib/sensors.lua waits before it looks again for a sensor it did not
-- find). A reading that could not be taken counts as one: asked again on the next pass.
local function flightMayGoOn()
  if state.flightPendingSince ~= nil then return true end
  if not (MspRuntime and type(MspRuntime.armedReading) == "function") then return false end
  local ok, armed, current = pcall(MspRuntime.armedReading)
  return not ok or (armed == true and current == true)
end

local function endKeptFlight(session)
  session.flightlog = nil
  endSession(session)
  state.lastArmed = false
  -- Not the same flight after all, so not the same link either: the battery configuration may be
  -- asked again until this session's first arm.
  state.armedThisLink = false
  state.reaskLoadAfter = 0
  state.reaskAfterKept = true
  state.reaskKeptArmedSince = nil
  if BatteryReask and type(BatteryReask.reset) == "function" then
    pcall(BatteryReask.reset, "kept flight ended")
  end
  -- The flight controller kept the Tune Advisor's numbers of the flight that ended in the gap,
  -- so they are still owed to the flight history -- the one thing of that flight that is.
  if Env and Env.get() == "widget" then
    local disarm = loadPlain("tasks/events/ondisarm/tasks/tune_history.lua")
    if disarm and type(disarm.owe) == "function" then
      pcall(disarm.owe, session, nowSeconds())
    end
  end
end

-- Whether a flight kept across a link loss went on. A sensor can keep the state from before the
-- loss until a decoder writes it again, so the armed state tick() reads cannot say; a reading
-- the radio has received since the link came back can (MspRuntime.armedReading). Armed: the same
-- flight, and nothing is done. Disarmed: endKeptFlight. No such reading within
-- FLIGHT_CONFIRM_SECONDS: endKeptFlight as well, which is what a reconnect did before a flight
-- was kept at all.
-- The MSP runtime also holds its last armed state while uncertain, bounded by FLIGHT_CONFIRM_SECONDS
-- of continuous uncertainty with the link up.
local function settleFlightAfterGap(t)
  if state.flightPendingSince == nil then return end
  local armed, current = nil, false
  if MspRuntime and type(MspRuntime.armedReading) == "function" then
    local ok, a, c = pcall(MspRuntime.armedReading)
    if ok then armed, current = a, c end
  end
  local outcome
  if current == true then
    outcome = (armed == true) and "armed, the flight goes on" or "disarmed, the flight is not logged"
  elseif (t - state.flightPendingSince) >= FLIGHT_CONFIRM_SECONDS then
    outcome = "not confirmed, a new session"
  else
    return
  end
  local waited = t - state.flightPendingSince
  state.flightPendingSince = nil
  if current ~= true or armed ~= true then
    endKeptFlight(_G.rfsuite.session)
  end
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events",
      string.format("link back after a loss in flight, after %.1fs: %s", waited, outcome), "info")
  end
end

local function publishConnected(val)
  ensureSession()
  local session = _G.rfsuite.session
  if session.isConnected == val then return end
  session.isConnected = val
  session.rfConnected = val
  if val == false then
    session.fblConnected = false
    -- Here as well as at the next link's up edge below: the tool looks at its pack before that edge.
    session.armedOnLink = nil
    -- A link lost while the craft is armed is a craft still in the air as far as anything here
    -- can tell -- the pack cannot have been swapped under a flying model -- so its flight is kept
    -- rather than ended here: the flight log's entry, the arm-edge detector and, on the connect
    -- edge below, the record and the flight count. Whether it really is the same flight is only
    -- known once the link is back; settleFlightAfterGap decides it then.
    local inFlight = state.lastArmed == true
    state.flightKept = inFlight
    state.flightPendingSince = nil
    -- The flight log's pending entry belongs to the connection: which battery was picked for it,
    -- and whether a use has already been counted against that pack. A link that comes back is, as
    -- far as anything here can tell, a fresh pack, so the entry is dropped rather than carried
    -- into it -- unless the craft was flying when it went.
    if not inFlight then
      session.flightlog = nil
    end
    -- The flight statistics and the board's flight count are deliberately NOT dropped here. The
    -- link going down is what unplugging the pack after a flight looks like, and the dashboard's
    -- post-flight page reads rfsuite.session.flight for its tiles: a reset at this edge blanked
    -- them the moment the battery came off. Both are dropped when the next session begins, below.
    -- The tool and each widget are separate Lua states holding their own copy of what the card
    -- said, and the state that renames is usually not the state that puts the name back. One
    -- that first read the file while it was still empty would answer "nothing to do" for the
    -- rest of its life, including for a record another state wrote in the meantime. The link
    -- going down is the one moment where re-reading it is both cheap and certain to be worth it,
    -- and it comes before the runner resets below, which read the store themselves.
    local nameStore = modelNameStore()
    if nameStore and type(nameStore.invalidate) == "function" then
      pcall(nameStore.invalidate)
    end
    -- Reset the arm-edge detector so that a reconnect while still armed is seen as a fresh
    -- arm edge (false → true) and triggers Record.open() via the onarm manifest.  Without this,
    -- both `armed` and `state.lastArmed` are still true on the reconnect, the condition
    -- `armed ~= state.lastArmed` is false, and the record is never reopened for the rest of the
    -- flight — leaving Record.close() at the real disarm to overwrite `flight.last` with an
    -- empty record. (#278)
    --
    -- `false` rather than `nil`: the nil-guard two lines above the edge condition silently
    -- initialises `state.lastArmed` to the current armed value without firing an edge, which
    -- would defeat the purpose of the reset.
    --
    -- A kept flight keeps its detector instead: the record is not reset on the reconnect, so
    -- there is nothing to reopen, and the next edge is the flight's own disarm. Where the flight
    -- turns out not to have gone on, endKeptFlight resets it then.
    if not inFlight then
      state.lastArmed = false
    end
  end
  if val == true then
    -- Whether the craft has been armed since this link came up (noteArmedOnLink).
    session.armedOnLink = nil
    if state.flightKept then
      -- The record, its clock and the flight count are left as they are until
      -- settleFlightAfterGap knows whether the craft is still flying.
      state.flightKept = false
      state.flightPendingSince = nowSeconds()
    else
      endSession(session)
    end
  end
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events", "session.isConnected=" .. tostring(val), "info")
  end
  -- The battery configuration re-ask belongs to the link it was asking: the next connect reads
  -- the configuration afresh. (Not a runner, so the loop below does not reach it.) A flight kept
  -- across the loss is still the same flight, and the re-ask stays ended for it.
  if val == false and not state.flightKept then
    state.armedThisLink = false
    state.reaskLoadAfter = 0
    state.reaskAfterKept = false
    state.reaskKeptArmedSince = nil
    if BatteryReask and type(BatteryReask.reset) == "function" then
      pcall(BatteryReask.reset, "link down")
    end
  end
  if val == false and _G.rfsuite and _G.rfsuite.tasks and _G.rfsuite.tasks.events then
    for name, runner in pairs(_G.rfsuite.tasks.events) do
      if type(runner) == "table" and type(runner.reset) == "function" then
        pcall(runner.reset)
        if Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "reset runner " .. tostring(name), "debug")
        end
      end
    end
    collectAll()
    if Log and type(Log.recording) == "function" and Log.recording() then
      pcall(Log.emit, "rfsuite.events", "link down, runners reset, after the GC: " .. Log.resources(), "info")
    end
  end
end

-- Put a model name back that the disconnect hook never got to.
--
-- `model_name_sync` restores from its own reset, and that reset is reached only through
-- publishConnected(false) -- i.e. only where something was ticking at the moment the link went.
-- Nothing is ticking when the radio is switched off with a craft still connected, so the model
-- comes back up wearing the craft's name and no event is ever going to say so. The reading side
-- therefore cannot be an event: it is a STATE, checked on a tick that has established there is no
-- craft, which a cold start reaches on its first pass.
--
-- The cost on that tick is the context check below and one boolean. The store answers hasAny() from a flag after its first
-- call, and everything past it -- reading the model, writing to it, touching the card -- happens
-- only where a rename is actually outstanding.
--
-- Only in the context that renames. `model_name_sync` is a `widget` task
-- (tasks/events/onconnect/manifest.lua), so the configuration tool never writes the craft name,
-- and it must not take it off either. While a standalone tool is open EdgeTX runs no widget, so a
-- link that drops and comes back in that time is seen by the tool alone: a restore from the tool
-- puts the model's own name back and spends the record, the tool's reconnect cannot write the
-- craft name again, and the widget, resuming with the link up, has seen no disconnect and does
-- not either -- the model keeps its own name while the craft is connected. A link that is still
-- down when the tool closes is seen by the widget on its next ticks, and a cold start reaches a
-- widget tick like any other, so every case above still has a state that restores.
--
-- One case is left without one: a model that no longer carries the dashboard or the service widget
-- when the link goes, or when the radio starts. Its record stays on the card and the model keeps
-- the craft name until one of the two widgets is on it again, which puts the name back on its first
-- tick without a link; a rename in between takes the recorded name, not the current one, as the
-- original (tasks/events/onconnect/tasks/model_name_sync.lua).
local function restorePendingModelName()
  local context = Env and Env.get() or "tool"
  if context ~= "widget" then return end

  local nameStore = modelNameStore()
  if not nameStore then return end

  local okAny, any = pcall(nameStore.hasAny)
  if not okAny or not any then return end

  local ok, restored = pcall(nameStore.restore)
  if ok and restored and Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events", "model name put back: " .. tostring(restored), "info")
  end
end

-- Whether the session holds a battery configuration read from the flight controller: the readers
-- take `batteryConfig` first, and a table without a cell count is not a reply.
-- One that was kept because its read brought no answer is missing as well (lib/read_origin.lua).
local function batteryConfigMissing(session)
  local config = session.batteryConfig or session.battery_config
  if type(config) ~= "table" or config.batteryCellCount == nil then return true end
  return Origin ~= nil and config == session.battery_config and Origin.isUnconfirmed(session, "battery_config")
end

-- Asks for the battery configuration again while it is missing after a finished connect. Called
-- only on a pass where the connect chain may run (link held up, disarmed, version accepted, armed
-- state known) and has nothing left to do. A configuration that is there costs a few table
-- lookups. The re-ask's code is loaded, uncached, the first time one is missing, and let go again
-- once the configuration is there, so a connect that read it keeps nothing of it.
local function driveBatteryReask(t, mspState)
  if state.armedThisLink then return end
  local session = _G.rfsuite and _G.rfsuite.session
  if type(session) ~= "table" then return end
  if not batteryConfigMissing(session) then
    state.reaskAtOnce = false
    if BatteryReask then
      BatteryReask = nil
      if Log and type(Log.emitf) == "function" then
        pcall(Log.emitf, "rfsuite.events", "trace", "battery configuration in the session; re-ask released")
      end
    end
    return
  end
  if BatteryReask == nil then
    if t < state.reaskLoadAfter then return end
    -- Never kept as `false`: a load that fails -- or is stopped by the instruction limit, which may
    -- raise past loadPlain -- is tried again a little later. The hold is set before the attempt.
    state.reaskLoadAfter = t + 10
    BatteryReask = loadPlain("tasks/events/battery_config_reask.lua") or nil
    if not BatteryReask then
      if Log and type(Log.emit) == "function" then
        pcall(Log.emit, "rfsuite.events", "battery configuration re-ask failed to load; trying again in 10 s", "warn")
      end
      return
    end
    if Log and type(Log.emitf) == "function" then
      pcall(Log.emitf, "rfsuite.events", "trace", "battery configuration missing after the connect; re-ask loaded")
    end
  end
  if BatteryReask and type(BatteryReask.wakeup) == "function" then
    local ok, err = pcall(BatteryReask.wakeup, t, mspState, state.reaskAtOnce)
    if not ok and Log and type(Log.emit) == "function" then
      pcall(Log.emit, "rfsuite.events", "battery_config_reask.wakeup error: " .. tostring(err), "error")
    end
  end
end

-- Reads the flight controller's own cell count while lib/pack_cells.lua had to guess one. Called where the
-- battery configuration's re-ask is, so never while armed and never beside the connect tasks, but not
-- ended by the first arm: a craft armed before the answer flies on the guess, and its next flight need
-- not. A model whose count is known costs two table lookups.
local function drivePackCellsRead(t, mspState)
  local session = _G.rfsuite and _G.rfsuite.session
  if type(session) ~= "table" then return end
  if not session.boardCellsWanted or session.boardCells then
    if PackCellsRead then
      PackCellsRead.stop()
      PackCellsRead = nil
      if Log then pcall(Log.emitf, "rfsuite.events", "trace", "cell count %s; its read released", tostring(session.boardCells)) end
    end
    return
  end
  if not (mspState and mspState.queue) then return end
  if not PackCellsRead then
    if t < state.cellsLoadAfter then return end
    -- A load that fails, or is stopped by the instruction limit, is tried again a little later, as the re-ask's
    -- above. One that succeeds takes the hold back: the next pack's read is loaded anew, and is not to wait.
    state.cellsLoadAfter = t + 10
    PackCellsRead = loadPlain("tasks/events/pack_cells_read.lua") or nil
    if PackCellsRead then state.cellsLoadAfter = 0 end
    if Log then
      pcall(Log.emitf, "rfsuite.events", PackCellsRead and "trace" or "warn", "cell count is a guess; its read %s",
        PackCellsRead and "loaded" or "failed to load; trying again in 10 s")
    end
    return
  end
  local ok, err = pcall(PackCellsRead.wakeup, t, mspState.queue, loadPlain)
  if not ok and Log then pcall(Log.emit, "rfsuite.events", "pack_cells_read.wakeup error: " .. tostring(err), "error") end
end

-- The craft armed: the re-ask ends for the rest of this link, whether or not it had started. A
-- configuration first read after a flight would have the pack-not-full check judge the pack just
-- flown and the capacity callout speak after the landing. Where a pack swap power-cycles the
-- board, the connect after it reads the configuration afresh; on a model whose board stays powered
-- across the swap (a backup supply), the link does not go down and the re-ask stays ended.
-- Inside the window after a kept flight ends, an armed state held this long without a break is a
-- flight, not the old one's leftover: the leftover goes as soon as a disarmed frame is read, while
-- a radio with no armed sensor rows can never give the current reading the window otherwise waits for.
local REASK_KEPT_ARMED_SECONDS = 10

local function stopBatteryReask(why, t)
  if state.armedThisLink then return end
  -- Right after a kept flight is ended for want of a reading (settleFlightAfterGap), the MSP
  -- runtime can still hold the old flight's armed state; until a disarmed pass, only an armed
  -- reading received since the link came back counts. A check that did not finish (the
  -- instruction limit) decides nothing and is made again on the next armed pass. Everywhere else
  -- the runtime's armed state stands: a dashboard that decodes its own telemetry may have no
  -- radio sensor rows for armedReading() to read.
  if state.reaskAfterKept then
    state.reaskKeptArmedSince = state.reaskKeptArmedSince or t
    local held = t - state.reaskKeptArmedSince >= REASK_KEPT_ARMED_SECONDS
    if not held then
      if not (MspRuntime and type(MspRuntime.armedReading) == "function") then return end
      local ok, armedNow, current = pcall(MspRuntime.armedReading)
      if not ok or armedNow ~= true or current ~= true then return end
    end
  end
  state.armedThisLink = true
  if BatteryReask and type(BatteryReask.stop) == "function" then
    pcall(BatteryReask.stop, why)
  end
  -- Its code is not needed again on this link. Logged only when a re-ask was running: this is the
  -- arming pass, and a connect that read the configuration pays nothing more on it.
  if BatteryReask then
    BatteryReask = nil
    if Log and type(Log.emitf) == "function" then
      pcall(Log.emitf, "rfsuite.events", "trace", "first arm on this link (%s): battery configuration re-ask released", tostring(why))
    end
  end
end

-- Notes on the session that the craft has been armed since the link came up, for the pack check of
-- lib/audio.lua. Only on a reading received since then: the armed state itself can be the last flight's
-- for a few seconds, and the next pack would then never be judged. Asked for until it is noted.
local function noteArmedOnLink()
  local session = _G.rfsuite.session
  if session.armedOnLink or not (MspRuntime and type(MspRuntime.armedReading) == "function") then return end
  local ok, armed, current = pcall(MspRuntime.armedReading)
  if ok and armed == true and current == true then
    session.armedOnLink = true
    if Log then pcall(Log.emitf, "rfsuite.events", "trace", "armed on this link: its pack is not judged any more") end
  end
end

-- The Tune Advisor capture's passes. Its state is the session's (rfsuite.session.tuneCapture),
-- which a disarm creates, so a radio that never flew a craft with the command pays one table
-- lookup per pass here.
--
-- Its code is loaded only once the capture is DUE: the first read waits five seconds after the
-- disarm, so nothing of it is compiled or run on the disarm edge or the passes right after it,
-- where the disarm chain does its own work. The load is a pass of its own, and the capture
-- takes no pass the dashboard spends on its telemetry read (`carry`). Once it reports no work
-- left the module is dropped again.
--
-- Arming ends any capture in progress: the flight controller keeps adding to its numbers, so
-- the next disarm reads this flight together with the one it was still reading. A clear still
-- owed for a saved flight is dropped too: sent after the next disarm, it would erase that new
-- flight unread. The same holds across a link loss and across a stretch with no pass (the
-- configuration tool open stops the widgets), through which the craft may have flown unseen. The
-- next disarm reads first, saves, and clears then. A clear already queued is stopped by its own
-- sendIf (tasks/events/tune_capture.lua).
--
-- The link loss is the held one below, on purpose. A shorter gap (RSSI 0 for less than
-- DISCONNECT_STABLE_SECONDS) keeps an owed clear that is not queued yet: no arm, flight and disarm
-- fit into it. The gap drops the board's identity (tasks/msp/runtime.lua), so the clear waits
-- until it is read again and goes only to the flight controller that flew the flight, and an arm
-- seen meanwhile drops it. Only an arm the radio never sees (no armed state reported after the gap,
-- so the MSP runtime goes on without it) together with an identity read left unanswered for a
-- whole flight could let it erase that flight. Dropping the clear on every gap instead leaves the
-- saved flight in the flight controller, read again with the next one.
local function dropOwedClear(capture, why)
  if not capture.clearPending then return end
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events", "tune capture: clear owed dropped (" .. why .. "); the next disarm reads first", "debug")
  end
  capture.clearPending, capture.clearMcu = false, nil
  -- The capture's own module may not be loaded to say so: with no flight to read, nothing is owed
  if not capture.pending then capture.state = "idle" end
end

local function driveTuneCapture(capture, armed, linkUp, t, carry, mspState)
  local seen = capture.seenAt
  capture.seenAt = t
  if seen ~= nil and (t < seen or t - seen > 5) then dropOwedClear(capture, "no pass for a while") end
  if armed then
    dropOwedClear(capture, "armed")
    capture.pending = false
    capture.state = "idle"
    TuneCapture = nil
    return
  end
  if linkUp ~= true then dropOwedClear(capture, "link lost") end
  if carry then return end
  if TuneCapture == nil then
    local work = capture.pending or (capture.clearPending and not capture.refusedOnFc)
      or capture.contextPending
    if not work or t < (capture.nextAt or 0) then return end
    TuneCapture = loadPlain("tasks/events/tune_capture.lua")
    return
  end
  -- A capture whose code cannot be loaded is dropped rather than asked for from the card on
  -- every pass; the next arm lets the next disarm try again.
  if not TuneCapture then
    -- A saved flight whose settings were owed is complete as it is: a reader is told
    if capture.contextPending and type(capture.context) == "table" then
      capture.saved = (capture.saved or 0) + 1
      capture.savedMcu = capture.context.mcuId
    end
    capture.pending, capture.clearPending, capture.contextPending = false, false, false
    capture.state = "idle"
    return
  end
  local ok, more = pcall(TuneCapture.tick, capture, mspState, linkUp, t)
  if not ok and Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events", "tune capture error: " .. tostring(more), "error")
  end
  if not ok or not more then TuneCapture = nil end
end

function Events.reset(strict)
  state.linkUpSince = nil
  state.linkDownSince = nil
  state.linkStableUp = false
  -- A flight kept across a link loss belongs to the link this forgets.
  state.flightKept = false
  state.flightPendingSince = nil
  -- So does the battery configuration re-ask: its first-arm end and its load hold. And the cell count's.
  state.armedThisLink = false
  state.reaskLoadAfter = 0
  state.cellsLoadAfter = 0
  state.reaskAfterKept = false
  state.reaskKeptArmedSince = nil
  if BatteryReask and type(BatteryReask.reset) == "function" then
    if strict then BatteryReask.reset("events reset") else pcall(BatteryReask.reset, "events reset") end
  end
  state.reaskLinkEnded = true
  dropReaskedConfig()
  ensureSession()
  _G.rfsuite.session.isConnected = false
  _G.rfsuite.session.rfConnected = false
  _G.rfsuite.session.fblConnected = false
  _G.rfsuite.session.modelName = nil
  _G.rfsuite.session.readFrom = nil
end

local otherBoardRunners = {"onconnect", "onarm", "ondisarm", "telemetry_bg"}

-- A different UID is conclusive even when the link never stayed down long enough for the
-- normal disconnect edge. Reset the old session and its existing runners before MSP starts
-- the new link. Each stage advances only after its work completes, including after a
-- stopped pass. No category is loaded here merely to reset it.
function Events.resetOtherBoard(marker)
  local reset = state.otherBoardReset
  if not reset or reset.marker ~= marker then
    reset = {marker = marker, index = 0}
    state.otherBoardReset = reset
  end
  if reset.done then return true end
  if reset.index == 0 then
    Events.reset(true)
    local session = _G.rfsuite.session
    endSession(session, true)
    session.flightlog = nil
    if type(session.tuneCapture) == "table" then dropOwedClear(session.tuneCapture, "different flight controller") end
    state.lastArmed = false
    state.edgeStarts = false
    state.edgeRunner = nil
    state.armingFlagsOnly = false
    state.armedSourceSeen = false
    state.reaskAtOnce = false
    local nameStore = modelNameStore()
    if nameStore and type(nameStore.invalidate) == "function" then nameStore.invalidate() end
    state.restoreOtherName = true
    reset.index = 1
    return false
  end
  local category = otherBoardRunners[reset.index]
  if category then
    local tasks = _G.rfsuite.tasks
    local runner = tasks and tasks.events and tasks.events[category]
    if type(runner) == "table" and type(runner.reset) == "function" then runner.reset() end
    reset.index = reset.index + 1
    return false
  end
  reset.done = true
  return true
end

--- Make the connect tasks run again, and nothing else.
--
-- After a reboot the tasks are all still marked complete, so the work they do at connect --
-- sending the clock among it -- is not redone unless something resets them. The only place
-- that resets a runner today is publishConnected(false), which is reached from the link
-- detector: a reboot short enough not to hold the link down for DISCONNECT_STABLE_SECONDS
-- never gets there. Events.reset() looks like the way to force it and is not -- it clears the
-- link state directly, without touching a single runner.
--
-- This resets the connect runner alone. It leaves session state, the link detector and every
-- other category untouched, and it is idempotent: if the detector did notice the reboot and
-- already reset the runner, calling it again costs one pass over a queue that is going to be
-- rerun anyway.
function Events.rerunOnconnect()
  local onconnect = ensureEventRunner("onconnect")
  if onconnect and type(onconnect.reset) == "function" then
    pcall(onconnect.reset)
    -- A flight controller that restarted has counted the pack again, by the settings it has now.
    ensureSession()
    dropBoardCells(_G.rfsuite.session)
    return true
  end
  return false
end

function Events.isOnconnectActive()
  local onconnect = ensureEventRunner("onconnect")
  if onconnect and type(onconnect.active) == "function" then
    return onconnect.active()
  end
  return false
end

--- The edge whose tasks are still being driven ("onarm" or "ondisarm"), or nil once its runner
-- reports nothing left. The dashboard keeps its post-flight theme reload out of the disarm's passes.
function Events.edgeChainActive()
  return state.edgeRunner
end

function Events.getOnconnectProgress()
  local onconnect = ensureEventRunner("onconnect")
  if onconnect and type(onconnect.getProgress) == "function" then
    return onconnect.getProgress()
  end
  return nil
end

function Events.getOnconnectPendingTaskName()
  local onconnect = ensureEventRunner("onconnect")
  if onconnect and type(onconnect.getPendingTaskName) == "function" then
    return onconnect.getPendingTaskName()
  end
  return nil
end

-- Who is driving this runtime, by the time each driver last did.
--
-- The dashboard widget and the service widget both drive the background work -- the MSP tick, this
-- runtime's wakeup and the card log -- and on a model that carries both they run in the one widget
-- Lua state, where this module and everything it drives is a single instance. Driven by both, the
-- work ran twice per tick. The dashboard marks each pass it drives, and the service widget stands
-- down for as long as that mark is fresh. EdgeTX gives a widget no call when it is taken off a
-- screen, so a widget that is gone can only be told apart from one that is running by the mark
-- going stale; a registration such as the MSP runtime's client list stays behind it.
--
-- A plain table here is enough: both widgets read and write this one instance. The tool script
-- runs in a Lua state of its own with an instance of its own, and nothing there marks.
--
-- How old a mark may be and still count as a running driver, in seconds. The dashboard marks on
-- its logic tick, every 0.1 s (0.05 s while it connects), so five ticks in a row have to be
-- missed before a running dashboard reads as gone. A take-over then comes 0.5 to 0.6 s after the
-- last mark: inside the flight record's largest clock step (1.0 s, MAX_CLOCK_STEP in
-- tasks/events/telemetry/flight_record.lua), so the flight clock is credited the whole gap, and
-- well inside the card log's flush interval (3 s, lib/log_sink.lua).
local DRIVER_STALE_SECONDS = 0.5
local driverMarks = {}

--- Record that `driver` is driving the background work on this pass.
function Events.markDriving(driver)
  driverMarks[driver] = nowSeconds()
end

--- True while `driver` has marked within DRIVER_STALE_SECONDS; false for a driver that never did.
function Events.isDriving(driver)
  local at = driverMarks[driver]
  if at == nil then return false end
  local age = nowSeconds() - at
  return age >= 0 and age < DRIVER_STALE_SECONDS
end

--- One pass of the event runtime.
--
-- `carry` is the dashboard widget's: true on a pass that also runs its telemetry read, so that the
-- work in here that need not share that pass waits one logic tick -- today SmartFuel's wake, in
-- telemetry_bg/tasks.lua. Every other caller passes nothing.
--- Whether the latest Events.wakeup made the first call of an arm or disarm task marked `ownPass`
--- (ondisarm/manifest.lua: the flight log). The dashboard then leaves its telemetry read for the next
--- call, so that call does not also carry the read. False after any other wakeup.
function Events.passTaken()
  return state.passTaken == true
end

--- Takes the waiting telemetry frames and publishes the armed state alone: while the connect tasks run, and for a tool that
--- closes, whose last writes still go out until MspRuntime.tick reads the craft as armed. Returns the source it published.
function Events.readArming()
  local telemetry_bg = ensureEventRunner("telemetry_bg")
  if not telemetry_bg or type(telemetry_bg.wakeupConnecting) ~= "function" then return nil end
  local ok, published = pcall(telemetry_bg.wakeupConnecting)
  if ok then return published end
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.events", "telemetry_bg.wakeupConnecting error: " .. tostring(published), "error")
  end
end

function Events.wakeup(carry)
  state.passTaken = false
  ensureDeps()
  if not MspRuntime or type(MspRuntime.getState) ~= "function" then return end
  local mspState = MspRuntime.getState()
  if type(mspState) ~= "table" then return end
  if mspState.link and mspState.link.boardChanged then return end

  local connected = mspState.lastConnected == true
  local t = nowSeconds()

  if connected then
    state.linkDownSince = nil
    if not state.linkUpSince then state.linkUpSince = t end
    if not state.linkStableUp and (t - state.linkUpSince) >= CONNECT_STABLE_SECONDS then
      state.linkStableUp = true
      publishConnected(true)
    end
  else
    state.linkUpSince = nil
    if not state.linkDownSince then state.linkDownSince = t end
    local publishedDown = false
    if state.linkStableUp and (t - state.linkDownSince) >= DISCONNECT_STABLE_SECONDS then
      -- First: the two lines after it run once, and a call stopped in them is not made again.
      state.reaskLinkEnded = true
      state.linkStableUp = false
      publishConnected(false)
      -- The connect tasks are reset, so the next id is compared with nothing. Last: a call stopped above leaves the
      -- comparison, and with it a clean start for another flight controller.
      if mspState.link then mspState.link.dataOf = nil end
      publishedDown = true
    end
    if state.reaskLinkEnded and state.lastArmed ~= true then dropReaskedConfig() end
    -- Only once the link is HELD to be down. The two seconds above exist because a brief
    -- telemetry dropout is not a disconnect, and a restore inside one would rename the model in
    -- flight and spend the record -- while linkStableUp never changed, so the returning link
    -- publishes no connect and nothing writes the craft name back for the rest of the flight. A
    -- cold start is unaffected: linkStableUp starts false, so the first pass still restores.
    --
    -- Not in the call that published the disconnect: that call has already reset every runner
    -- and re-read the name store, and the restore writes the model and the store as well. It
    -- runs on the next call instead, one logic tick later.
    if not state.linkStableUp then
      if publishedDown then
        if Log and type(Log.wanted) == "function" and Log.wanted("trace") then
          pcall(Log.emit, "rfsuite.events", "model name restore waits for the next call after the link-down work", "trace")
        end
      elseif not (state.restoreOtherName and mspState.link and mspState.link.up) then
        restorePendingModelName()
      end
    end
  end
  if state.flightPendingSince ~= nil and state.linkStableUp then
    settleFlightAfterGap(t)
  end
  -- Trigger per-category runners
  do
    -- onconnect: call runner while linkStableUp is true (runner progresses internally)

    -- Determine context: widget/tool/both
    local context = Env and Env.get() or "tool"

    local armed = mspState and mspState.lastArmed == true

    -- A board whose MSP API version was refused gets no connect chain: the MSP runtime sends
    -- nothing to it, so every task would only wait out its timeout and retries in turn. The
    -- refusal is reported by the tool's notice and the dashboard's status line instead.
    local refused = mspState.unsupportedApi == true

    -- The connect tasks wait until the MSP runtime knows this link's armed state (see armedKnown in
    -- tasks/msp/runtime.lua): a craft armed before the link came up must get no connect read either.
    local armedKnown = not mspState or mspState.armedKnown ~= false

    local onconnectActive = false
    if state.linkStableUp and not armed and not refused and armedKnown then
      if state.restoreOtherName then
        restorePendingModelName()
        state.restoreOtherName = nil
        return
      end
      if state.reaskLinkEnded and not flightMayGoOn() then dropReaskedConfig() end
      state.reaskAfterKept = false
      state.reaskKeptArmedSince = nil
      local onconnect = ensureEventRunner("onconnect")
      if onconnect then
        local wasActive = false
        if type(onconnect.active) == "function" then
          wasActive = onconnect.active()
        end
        if type(onconnect.wakeup) == "function" then
          wakeupArgs.context = context
          local ok, err = pcall(onconnect.wakeup, wakeupArgs)
          if not ok and Log and type(Log.emit) == "function" then
            pcall(Log.emit, "rfsuite.events", "onconnect.wakeup error: " .. tostring(err), "error")
          end
        end
        if type(onconnect.active) == "function" then
          onconnectActive = onconnect.active()
        end
        if wasActive and not onconnectActive then
          if Log and type(Log.emit) == "function" then
            pcall(Log.emit, "rfsuite.events", "onconnect tasks finished, running GC", "info")
          end
          collectAll()
          if Log and type(Log.recording) == "function" and Log.recording() then
            pcall(Log.emit, "rfsuite.events", "after the GC: " .. Log.resources(), "info")
          end
        elseif not onconnectActive then
          -- Not on the pass the chain finished: that pass has just run the GC above.
          driveBatteryReask(t, mspState)
          drivePackCellsRead(t, mspState)
        end
      end
    elseif armed then
      stopBatteryReask("armed", t)
      if state.linkStableUp then noteArmedOnLink() end
    end

    -- Defer telemetry_bg until onconnect tasks are done to avoid blocking the Lua VM during startup
    -- Also run telemetry_bg when armed so CRSF custom frames are parsed to keep telemetry active and update disarm state
    --
    -- The deferral is a WIDGET one, and the third term is what keeps it from reaching the tool.
    -- What it protects is the per-call instruction ceiling the firmware puts on a widget:
    -- lua_widget.cpp arms lsWidgets with a count hook of 20000/100 before every call, and
    -- standalone_lua.cpp creates lsStandalone with no count hook at all, so a tool call is not
    -- billed against that ceiling and has nothing to be deferred out of.
    --
    -- What a tool does have instead is a monopoly on the interpreter. Starting a standalone
    -- script sets luaState = INTERPRETER_PAUSED ("Pause function and mixer scripts"), and
    -- interface.cpp runs nothing in that state -- so SCRIPTS/FUNCTIONS/rfsbg.lua, which decodes
    -- the same custom telemetry frames for the rest of the radio, is stopped for as long as the
    -- tool is open. This drain is then the only decoder there is, and the tool runs it in full.
    --
    -- A widget is in the same position whenever that function script is not running, and what
    -- the deferral must not hold back there is ARM: tasks/msp/runtime.lua reads the armed state
    -- off that sensor and empties the MSP queue on it, so with nothing decoding it the gate cannot
    -- fire for as long as the connect tasks wait -- and a task waiting on an unanswered read waits
    -- 25 s, three times over. So while the deferral holds, the widget runs a pass that takes the
    -- frames off the wire and publishes the armed state alone (telemetry_bg/tasks.lua,
    -- wakeupConnecting): the decode of every other sensor, SmartFuel and the adjustment teller
    -- still wait for the connect to finish. When the function script is running, that pass stands
    -- aside for it like the full one does. The same pass runs while the link waits for its armed
    -- state before the connect starts (`armedKnown`): it publishes that state in fewer load steps
    -- than the full pass would.
    if state.linkStableUp and ((not onconnectActive and armedKnown) or armed or context == "tool") then
      if state.armingFlagsOnly then
        state.armingFlagsOnly = false
        if Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "custom telemetry: full decode resumes", "debug")
        end
      end
      local telemetry_bg = ensureEventRunner("telemetry_bg")
      if telemetry_bg and type(telemetry_bg.wakeup) == "function" then
        local ok, err = pcall(telemetry_bg.wakeup, carry)
        if not ok and Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "telemetry_bg.wakeup error: " .. tostring(err), "error")
        end
      end
    elseif state.linkStableUp then
      if not state.armingFlagsOnly then
        state.armingFlagsOnly = true
        state.armedSourceSeen = false
        if Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "custom telemetry: armed state only while the connect tasks run", "debug")
        end
      end
      local published = Events.readArming()
      if published and not state.armedSourceSeen then
        -- Once per connect: the moment the armed state first reached the radio from this pass.
        state.armedSourceSeen = true
        if Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "custom telemetry: armed state published from " .. tostring(published), "debug")
        end
      end
    end

    -- arm/ disarm transitions: detect changes and call corresponding runners (linkStableUp only).
    -- Not while a flight kept across a link loss is still being settled: `armed` may be the
    -- reading from before the loss, and an edge taken off it would open or close a flight that
    -- nothing has seen.
    local edgeNow = false
    if state.linkStableUp and state.flightPendingSince == nil then
      if state.lastArmed == nil then
        state.lastArmed = armed
      end
      if armed ~= state.lastArmed then
        -- `lastArmed` last: a call stopped ahead of it sees the edge again.
        state.edgeStarts = true
        state.edgeRunner = armed and "onarm" or "ondisarm"
        state.lastArmed = armed
        edgeNow = true
        if _G.rfsuite.logSteps and Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "armed edge: running " .. state.edgeRunner .. " tasks"
            .. (armed and "" or " from the next call on"), "debug")
        end
      end
    end

    -- A disarm closes the flight's record in its own call and starts its tasks in the next one. Where
    -- calls come half a second or more apart, the dashboard's telemetry read and its announcements are in
    -- this call too, and the tasks' code loaded beside them brought it to the instruction limit. The flight
    -- log is written as early as before: it is the first of the tasks, and the record is closed already.
    -- Made again at once where it was stopped, and asked once more as the tasks start: a closed record stays as it is.
    if state.edgeStarts and state.edgeRunner == "ondisarm" and context == "widget" then
      -- A record whose first load failed here can have been opened by the arming's task since.
      FlightRecord = FlightRecord or loadModule("tasks/events/telemetry/flight_record.lua") or false
      local ok, err = true, nil
      if FlightRecord and type(FlightRecord.close) == "function" then
        ok, err = pcall(FlightRecord.close)
        if not ok then ok, err = pcall(FlightRecord.close) end
      end
      if not ok and Log and type(Log.emit) == "function" then
        pcall(Log.emit, "rfsuite.events", "flight_record.close error: " .. tostring(err), "error")
      end
    end

    -- Driven until it says it has nothing left, not once at the edge -- see driveEdgeRunner.
    if state.edgeRunner and not (edgeNow and state.edgeRunner == "ondisarm") then
      if not driveEdgeRunner(state.edgeRunner, context) then
        state.edgeRunner = nil
      end
    end

    -- The flight record, last: on the arm edge the runner above has just opened it in this same
    -- wakeup, so the first sample belongs to the new flight and not to the one before it; on the
    -- disarm edge it has been closed above, and `armed` is already false, so nothing is sampled
    -- into a record that has been put away.
    --
    -- Widget context only. The record belongs to the widget that runs this work; the tool has a
    -- clock of its own and is not a second writer.
    --
    -- `connected` is this pass's raw link state, not the held one: the MSP runtime ticked just
    -- before this wakeup, and EdgeTX answers getRSSI() with 0 on the same condition on which it
    -- answers every telemetry source with 0. The record samples nothing while it is false. Where the
    -- stream ends between the two, lib/sensors.lua gives no answer for such a 0.
    if context == "widget" then
      if FlightRecord == nil then
        FlightRecord = loadModule("tasks/events/telemetry/flight_record.lua") or false
      end
      if FlightRecord then
        local ok, err = pcall(FlightRecord.wakeup, armed, connected)
        if not ok and Log and type(Log.emit) == "function" then
          pcall(Log.emit, "rfsuite.events", "flight_record.wakeup error: " .. tostring(err), "error")
        end
      end
      -- After the record, so a disarm's own work keeps the order it had. `armed` is only taken
      -- as the craft's state while the link is held up and no kept flight is being settled,
      -- the same condition the edge detector above runs under. The session is there: the widget
      -- context is read off it.
      local capture = _G.rfsuite.session.tuneCapture
      if capture ~= nil then
        local trusted = state.linkStableUp and state.flightPendingSince == nil
        driveTuneCapture(capture, armed and trusted, trusted, t, carry, mspState)
      end
    end
  end
end

if type(_G) == "table" then
  _G.__rfsuite_events_module = Events
end

return Events
