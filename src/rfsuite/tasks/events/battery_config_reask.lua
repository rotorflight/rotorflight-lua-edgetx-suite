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
--   * one request at a time, never a second copy while one is queued. Each request carries this
--     module's client name and its own id; only the callbacks of the request still outstanding
--     change anything. A request whose answer or give-up has not come back within
--     PENDING_LIMIT_SECONDS -- a callback stopped by the widget's instruction limit, an add
--     interrupted before or after the queue took it -- is removed from the queue by that id
--     (Queue:cancel) before anything is asked again, so a lost callback can neither stop the
--     re-ask nor put a second copy behind the first. A request stops being outstanding only as
--     the last step of its callback or once its cancel has returned;
--   * a single attempt per request (maxRetries 0), so an unanswered request holds the shared MSP
--     queue for one timeout rather than for the connect read's three;
--   * the first request FIRST_DELAY_SECONDS after the chain finished, then a pause that doubles
--     after every unanswered request, up to MAX_DELAY_SECONDS;
--   * only until the first arm of the connection. A configuration that arrived after a flight
--     would have the pack-not-full check judge the pack the craft has just flown and the capacity
--     callout speak after the landing. Where a pack swap power-cycles the board, the connect that
--     follows reads the configuration afresh;
--   * a read only: nothing is ever written to the flight controller.
--
-- A reply is parsed by the same API module the connect read uses and stored as that read stores it:
-- as `session.battery_config`, with nothing under the second name, `session.batteryConfig`. Most
-- readers take that one first, so a table left there would hide what a page reads later. The table is
-- noted as `session.reaskedBatteryConfig` as well: tasks/events/runtime.lua takes it out of the
-- session when the link it was read on ends, so the next flight controller never finds it there.
local M = {}

local FIRST_DELAY_SECONDS = 5
local MAX_DELAY_SECONDS = 60
local READ_TIMEOUT_SECONDS = 5.0
-- Far above one attempt's reply window plus the wait behind another client's request on the
-- shared queue (a page read with the transport's own retries); only a request that lost its
-- callback stays outstanding this long.
local PENDING_LIMIT_SECONDS = 60
local CLIENT = "battery_config_reask"
local LOG_TAG = "rfsuite.tasks.battery"

local Api = nil
local Log = nil

-- The id of the request handed to the queue whose answer or give-up has not come back, and when
-- it is given up on. Ids are never reused, so a callback of an older request changes nothing.
local pending = nil
local pendingUntil = 0
local serial = 0
-- When the next request may go, in seconds of getTime(); nil until the next pass sets it.
local nextAt = nil
local delay = FIRST_DELAY_SECONDS
local attempts = 0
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

-- Answered, but not with the settings: one that was only kept while it was read again goes, as at the connect read.
local function dropKept()
  local Origin = loadShared("lib/read_origin.lua")
  local session = _G.rfsuite and _G.rfsuite.session
  if type(session) == "table" and type(Origin) == "table" and Origin.isUnconfirmed(session, "battery_config") then
    session.battery_config = nil
  end
end

-- The next request waits one pause longer than the last one did.
local function backOff()
  delay = delay * 2
  if delay > MAX_DELAY_SECONDS then delay = MAX_DELAY_SECONDS end
  nextAt = nil
end

--- One pass. `now` is in seconds of getTime(); `mspState` is the MSP runtime's state. `atOnce`: the first
--- request goes without the first pause, for a configuration that was there and was taken back.
function M.wakeup(now, mspState, atOnce)
  if stopped then return end
  local queue = mspState and mspState.queue

  if pending ~= nil then
    if now < pendingUntil then return end
    -- No answer and no give-up came back for it: taken off the queue by its id. It stays
    -- outstanding until that returns, so a cancel stopped part-way is simply made again on the
    -- next pass. If it was still queued, its "cancelled" callback runs from inside cancel() and
    -- settles it like any give-up; if not, it is settled here.
    local id = pending
    if type(queue) == "table" and type(queue.cancel) == "function" then
      queue:cancel(CLIENT, id)
    end
    if pending == id then
      emit("warn", "battery configuration request %d unresolved after %d s and no longer queued", id,
        PENDING_LIMIT_SECONDS)
      backOff()
      pending = nil
    end
    return
  end

  if nextAt == nil then
    nextAt = (atOnce and attempts == 0) and now or now + delay
    if attempts == 0 then
      emit("info", "battery configuration not there; asking again in %d s", atOnce and 0 or delay)
    else
      emit("debug", "battery configuration still missing; asking again in %d s", delay)
    end
    return
  end
  if now < nextAt then return end

  if type(queue) ~= "table" or type(queue.add) ~= "function" then return end
  -- The pause is set before the load: one that raises (the instruction limit) waits it out as well.
  nextAt = now + delay
  if not Api then Api = loadUncached("tasks/msp/api/battery_config.lua") end
  if not Api then
    -- Tried again after the same growing pause as an unanswered request, not on every pass.
    emit("warn", "battery configuration API did not load; trying again later")
    attempts = attempts + 1
    backOff()
    return
  end
  local api = Api

  attempts = attempts + 1
  serial = serial + 1
  local id = serial
  local attempt = attempts
  -- Outstanding from before the add, and cleared by a callback only as its LAST step: a call
  -- stopped anywhere in between -- the add, a reply's parse, a give-up's handling -- leaves the
  -- request outstanding, and the limit above settles it without a second copy.
  pending = id
  pendingUntil = now + PENDING_LIMIT_SECONDS
  queue:add({
    command = api.command,
    simulatorResponse = api.simulatorResponse,
    timeout = READ_TIMEOUT_SECONDS,
    maxRetries = 0,
    client = CLIENT,
    requestId = id,
    processReply = function(_, buf)
      if pending ~= id then return end
      local data = type(api.parse) == "function" and api.parse(buf) or nil
      local session = _G.rfsuite and _G.rfsuite.session
      if type(data) ~= "table" or type(session) ~= "table" then
        emit("warn", "battery configuration reply unreadable (attempt %d)", attempt)
        dropKept()
        backOff()
        pending = nil
        return
      end
      -- Noted first: a call stopped in between leaves a note without a configuration, never the reverse.
      session.reaskedBatteryConfig = data
      session.batteryConfig = nil
      session.battery_config = data
      Api = nil
      emit("info", "battery configuration read on attempt %d after connect", attempt)
      pending = nil
    end,
    errorHandler = function(_, reason)
      if pending ~= id then return end
      -- "cleared" is the queue dropping the request, not the board refusing it: nothing was
      -- answered, so it is asked again after the same pause.
      if reason == "cleared" then
        nextAt = nil
        emit("trace", "battery configuration request dropped by the queue (attempt %d)", attempt)
      else
        emit("debug", "battery configuration request unanswered (attempt %d, %s)", attempt, tostring(reason))
        if reason == "refused" then dropKept() end
        backOff()
      end
      pending = nil
    end,
  })
  emit("debug", "asking for the battery configuration again (attempt %d)", attempt)
end

-- Drops the episode in progress. A request still on the queue is left to the queue, which clears
-- it on an arm and on a disconnect alike; forgetting its id makes its answer change nothing.
local function endEpisode()
  pending = nil
  nextAt = nil
  delay = FIRST_DELAY_SECONDS
  attempts = 0
end

--- The craft armed: nothing more is asked on this connection.
function M.stop(why)
  if stopped then return end
  stopped = true
  if pending ~= nil or nextAt ~= nil or attempts > 0 then
    emit("info", "battery configuration re-ask ended (%s) after %d attempt(s), no configuration", tostring(why), attempts)
  end
  endEpisode()
  Api = nil
end

--- The link went down: the next connect reads the configuration afresh, and its re-ask starts
--- from the beginning.
function M.reset(why)
  if not stopped and pending == nil and nextAt == nil and attempts == 0 then return end
  emit("debug", "battery configuration re-ask reset (%s)", tostring(why))
  stopped = false
  endEpisode()
end

return M
