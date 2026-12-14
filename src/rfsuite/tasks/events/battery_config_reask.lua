-- Asks the flight controller for its battery configuration again when the connect read went
-- unanswered.
--
-- The low-voltage alert takes its threshold from that configuration, and the battery capacity
-- callout, the pack-not-full check and SmartFuel read it too (lib/audio.lua,
-- tasks/events/telemetry_bg/smart.lua). The connect chain reads it once
-- (tasks/events/common/battery_config.lua); when that read is lost, nothing else asks again until
-- the next connect, and a pilot who flies from the dashboard flies without those callouts.
--
-- tasks/events/runtime.lua calls `wakeup` only while the link is held up, the craft is disarmed,
-- the board's MSP version was accepted, the connect chain has finished and the session still
-- holds no configuration. It calls `stop` when the craft arms and `reset` when the link goes down.
-- This module therefore only decides WHEN to ask and how often:
--
--   * one request at a time, never a second copy while one is queued;
--   * a single attempt per request (maxRetries 0), so an unanswered request holds the shared MSP
--     queue for one timeout rather than for the connect read's three;
--   * the first request FIRST_DELAY_SECONDS after the chain finished, then a pause that doubles
--     after every unanswered request, up to MAX_DELAY_SECONDS;
--   * only until the first arm of the connection. A configuration that arrived after a flight
--     would have the pack-not-full check judge the pack the craft has just flown and the capacity
--     callout speak after the landing; a pack swap power-cycles the board, and the connect that
--     follows reads the configuration afresh;
--   * a read only: nothing is ever written to the flight controller.
--
-- A reply is parsed by the same API module the connect read uses and stored under both names the
-- session keeps the configuration by, so every reader sees it from the next pass on.
local M = {}

local FIRST_DELAY_SECONDS = 5
local MAX_DELAY_SECONDS = 60
local READ_TIMEOUT_SECONDS = 5.0
local LOG_TAG = "rfsuite.tasks.battery"

local Api = nil
local Log = nil

-- A request is on the MSP queue and its answer or its give-up has not come back.
local inFlight = false
-- When the next request may go, in seconds of getTime(); nil until the next pass sets it.
local nextAt = nil
local delay = FIRST_DELAY_SECONDS
local attempts = 0
-- Raised by reset(). A reply or a give-up for a request sent before it belongs to an episode that
-- is over and changes nothing.
local epoch = 0
-- The craft has armed since the link came up: nothing more is asked until the link goes down.
local stopped = false

-- The logger is one instance per Lua state, so it comes through lib/require.lua. The API module is
-- loaded uncached and let go once the configuration is read, as the connect task's own copy is.
local function loadShared(path)
  local req = _G.rfsuite and _G.rfsuite.require
  if type(req) == "function" then return req(path) end
  return nil
end

local function loadUncached(path)
  local utils = _G.rfsuite and _G.rfsuite.utils
  local loader = utils and utils.loadScriptUncached or loadScript
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loader(_G.rfsuite.paths.core .. "/" .. path, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local function emit(level, fmt, ...)
  if Log == nil then Log = loadShared("lib/log.lua") or false end
  if Log and type(Log.emitf) == "function" then
    pcall(Log.emitf, LOG_TAG, level, fmt, ...)
  end
end

-- The next request waits one pause longer than the last one did.
local function backOff()
  delay = delay * 2
  if delay > MAX_DELAY_SECONDS then delay = MAX_DELAY_SECONDS end
  nextAt = nil
end

--- One pass. `now` is in seconds of getTime(); `mspState` is the MSP runtime's state.
function M.wakeup(now, mspState)
  if inFlight or stopped then return end

  if nextAt == nil then
    nextAt = now + delay
    if attempts == 0 then
      emit("info", "battery configuration not read at connect; asking again in %d s", delay)
    else
      emit("debug", "battery configuration still missing; asking again in %d s", delay)
    end
    return
  end
  if now < nextAt then return end

  local queue = mspState and mspState.queue
  if type(queue) ~= "table" or type(queue.add) ~= "function" then return end
  if not Api then Api = loadUncached("tasks/msp/api/battery_config.lua") end
  if not Api then return end
  local api = Api

  attempts = attempts + 1
  local mine = epoch
  local attempt = attempts
  -- The latch is set only once the queue holds the request, and the next request is held back
  -- past this one's answer first. A call stopped in between (the widget's instruction limit,
  -- caught by the caller's pcall) then leaves either nothing queued, and this asks again after the
  -- hold, or a queued request whose answer or give-up resets the hold -- never a latch that no
  -- callback will release, and never a second copy beside the first.
  nextAt = now + READ_TIMEOUT_SECONDS + delay
  queue:add({
    command = api.command,
    simulatorResponse = api.simulatorResponse,
    timeout = READ_TIMEOUT_SECONDS,
    maxRetries = 0,
    processReply = function(_, buf)
      if mine ~= epoch then return end
      inFlight = false
      local data = type(api.parse) == "function" and api.parse(buf) or nil
      local session = _G.rfsuite and _G.rfsuite.session
      if type(data) ~= "table" or type(session) ~= "table" then
        emit("warn", "battery configuration reply unreadable (attempt %d)", attempt)
        backOff()
        return
      end
      session.battery_config = data
      session.batteryConfig = data
      Api = nil
      emit("info", "battery configuration read on attempt %d after connect", attempt)
    end,
    errorHandler = function(_, reason)
      if mine ~= epoch then return end
      inFlight = false
      -- "cleared" is the queue dropping the request, not the board refusing it: nothing was
      -- answered, so it is asked again after the same pause.
      if reason == "cleared" then
        nextAt = nil
        emit("trace", "battery configuration request dropped by the queue (attempt %d)", attempt)
        return
      end
      emit("debug", "battery configuration request unanswered (attempt %d, %s)", attempt, tostring(reason))
      backOff()
    end,
  })
  inFlight = true
  emit("debug", "asking for the battery configuration again (attempt %d)", attempt)
end

-- Drops the episode in progress. A request still on the queue is left to the queue, which clears
-- it on an arm and on a disconnect alike; its answer is no longer waited for.
local function endEpisode()
  epoch = epoch + 1
  inFlight = false
  nextAt = nil
  delay = FIRST_DELAY_SECONDS
  attempts = 0
end

--- The craft armed: nothing more is asked on this connection. Called on every armed pass, so it
--- is a comparison once it has stopped.
function M.stop(why)
  if stopped then return end
  stopped = true
  if inFlight or nextAt ~= nil or attempts > 0 then
    emit("info", "battery configuration re-ask ended (%s) after %d attempt(s), no configuration", tostring(why), attempts)
  end
  endEpisode()
  Api = nil
end

--- The link went down: the next connect reads the configuration afresh, and its re-ask starts
--- from the beginning.
function M.reset(why)
  if not stopped and not inFlight and nextAt == nil and attempts == 0 then return end
  emit("debug", "battery configuration re-ask reset (%s)", tostring(why))
  stopped = false
  endEpisode()
end

return M
