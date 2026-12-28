-- Reads the cell count the flight controller detected, for a model that cannot tell it otherwise.
--
-- A flight controller with a configured cell count of 0 counts the cells when it detects the pack, and
-- reports the count in its cell count sensor. Where the model has no such sensor, lib/pack_cells.lua can
-- only guess from the pack voltage, and says so with `session.boardCellsWanted`. tasks/events/runtime.lua
-- then loads this module and calls `wakeup` while the connect tasks are through, the link is held up and
-- the craft is disarmed; once `session.boardCells` is there, or nobody wants it any more, it lets the
-- module go. A model with a configured count never loads it, nor does one whose sensor has answered by then.
--
-- The flight controller answers 0 until it has seen a steady pack voltage, so an answer without a usable
-- count is asked again after a pause that doubles, like no answer at all. One request at a time, one
-- send each: a lost one holds the shared MSP queue for one timeout. Nothing is ever written.
local M = {}

local FIRST_DELAY_SECONDS = 1
local MAX_DELAY_SECONDS = 60
local READ_TIMEOUT_SECONDS = 2.0
-- Far above one send plus the wait behind another client's request: only a request whose callback was
-- lost, stopped by the instruction limit for one, stays out this long.
local PENDING_LIMIT_SECONDS = 60
local CLIENT = "pack_cells_read"
local LOG_TAG = "rfsuite.tasks.battery"

local STATE_NO_BATTERY = 3

local req = _G.rfsuite.require
local Log = req("lib/log.lua")
local PackCells = req("lib/pack_cells.lua")
local Api = nil

local serial = 0
local pending = nil
local pendingUntil = 0
local nextAt = 0
local delay = FIRST_DELAY_SECONDS
-- The battery profile the count was last asked for: the flight controller counts anew for another one.
local askedProfile = nil
-- Whether an answer that named another profile has been left aside since.
local otherProfileSeen = false

local function currentProfile()
  local session = _G.rfsuite.session
  local config = session.batteryConfig or session.battery_config
  return config and config.cellsProfile
end

local function emit(level, fmt, ...)
  if Log then pcall(Log.emitf, LOG_TAG, level, fmt, ...) end
end

-- The pause before the next request, counted from `now`. A request stops being out only here or with
-- its answer, as the last step.
local function again(now)
  nextAt = now + delay
  delay = math.min(delay * 2, MAX_DELAY_SECONDS)
  pending = nil
end

--- One pass. `now` in seconds of getTime(), `queue` the MSP queue, `loadApi` loads a file uncached.
function M.wakeup(now, queue, loadApi)
  local profile = currentProfile()
  if profile ~= askedProfile then
    -- An answer still out is the last profile's, and so is the voltage noted with an answer of one cell. Asked anew at
    -- once, without the pause that has grown.
    local session, id = _G.rfsuite.session, pending
    if session.boardCellsWanted then session.boardCellsWanted = true end
    pending, nextAt, delay = nil, 0, FIRST_DELAY_SECONDS
    askedProfile, otherProfileSeen = profile, false
    if id then queue:cancel(CLIENT, id) end
  end
  if pending then
    if now < pendingUntil then return end
    -- Neither answered nor given up: off the queue by its id before another one goes out.
    local id = pending
    queue:cancel(CLIENT, id)
    if pending == id then
      emit("warn", "cell count request unresolved after %d s", PENDING_LIMIT_SECONDS)
      again(now)
    end
    return
  end
  if now < nextAt then return end
  -- Set before the load: one stopped on the way waits the pause out as well.
  nextAt = now + delay
  Api = Api or loadApi("tasks/msp/api/battery_state.lua") or nil
  if not Api then
    emit("warn", "cell count API did not load")
    again(now)
    return
  end

  serial = serial + 1
  local id, packOffSeen = serial, _G.rfsuite.session.packOffSeen
  pending = id
  pendingUntil = now + PENDING_LIMIT_SECONDS
  emit("debug", "asking the flight controller for its cell count")
  queue:add({
    command = Api.command,
    simulatorResponse = Api.simulatorResponse,
    timeout = READ_TIMEOUT_SECONDS,
    maxRetries = 0,
    client = CLIENT,
    requestId = id,
    processReply = function(_, buf)
      -- With another battery profile since, the next pass asks anew.
      if pending ~= id or currentProfile() ~= askedProfile then return end
      local data = Api.parse(buf)
      local session = _G.rfsuite.session
      if not session.boardCellsWanted or session.packOffSeen ~= packOffSeen then
        -- The pack it was asked for has been taken off meanwhile, or the count is known otherwise. The next one is
        -- asked for without a pause.
        emit("debug", "cell count reply not wanted any more")
        nextAt, delay, pending = 0, FIRST_DELAY_SECONDS, nil
        return
      elseif not data then
        emit("warn", "cell count reply unreadable")
      elseif not otherProfileSeen and askedProfile and data.batteryProfile and data.batteryProfile ~= askedProfile then
        -- It can be an answer to the question before, come a second time: the queue tells answers apart by their command
        -- alone. Once only, and asked again without a pause: the profile's sensor can be silent since the flight
        -- controller has changed it, and the answer right.
        emit("debug", "cell count reply for battery profile %d, not %d: asked again", data.batteryProfile, askedProfile)
        nextAt, delay, pending = 0, FIRST_DELAY_SECONDS, nil
        otherProfileSeen = true
        return
      elseif data.state >= STATE_NO_BATTERY or data.cellCount == 0 then
        emit("debug", "the flight controller has not counted the pack yet (state %d)", data.state)
      elseif not PackCells.plausible(data.cellCount, data.voltage, session.batteryConfig or session.battery_config) then
        emit("info", "cell count %d of the flight controller refused at %.2f V", data.cellCount, data.voltage)
        -- One cell for a pack of more: it knows no count for this voltage, so the estimate stays, and the wish
        -- notes the voltage. Still asked again, since it counts anew when the pack is changed.
        if data.cellCount == 1 then session.boardCellsWanted = data.voltage end
      else
        emit("info", "cell count from the flight controller: %d at %.2f V", data.cellCount, data.voltage)
        session.boardCells = data.cellCount
        session.boardCellsWanted = true
        pending = nil
        return
      end
      again(getTime() / 100)
    end,
    errorHandler = function(_, reason)
      if pending ~= id then return end
      emit("debug", "cell count request not answered (%s)", tostring(reason))
      again(getTime() / 100)
    end,
  })
end

--- Forgets the request that is out, so that its answer changes nothing: the link or the pack it was
--- asked on is gone.
function M.stop()
  pending = nil
end

return M
