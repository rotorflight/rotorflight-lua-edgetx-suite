-- Opens a flight record on the arm edge.
--
-- Nothing is written here and nothing is read off the card. The record is a handful of values in
-- the session that the disarm task turns into a line, and the arm edge is the wrong moment to be
-- touching the card at all -- the pilot is taking off.
--
-- The record is opened whether or not the flight log is switched on, because the setting is read
-- where the line would be written. Turning the log on between arming and disarming then records
-- the whole flight rather than half of it.
--
-- The start time is taken here rather than at disarm on purpose: a flight is filed under when it
-- began, which is also what lets a row be matched against a radio log of the same flight.

local M = {}

local recorded = false

-- The pack the model's store held when the craft armed, out of the copy already in memory -- no
-- card read. Only the disarm task's last resort: the MSP runtime drops the board's identity, and
-- the store with it, the moment the link goes, and reads it again only once the craft has
-- disarmed, so after a dropout in flight the disarm finds no store to ask. The same conversion
-- as lib/flight_log.lua's storedBatteryId, which this task does not load.
local function packId(value)
  if type(value) == "number" then value = string.format("%s", value) end
  if type(value) ~= "string" then return nil end
  value = string.match(value, "^%s*(.-)%s*$")
  if value == "" then return nil end
  return value
end

local function storedPick(modelPreferences)
  local section = type(modelPreferences) == "table" and modelPreferences.flightlog or nil
  return packId(type(section) == "table" and section.battery or nil)
end

local function acceptedStore(session)
  local prefs = session.modelPreferences
  local runtime = _G.__rfsuite_msp_runtime_module
  local state = runtime and runtime.getState and runtime.getState()
  local link = state and state.link
  return type(prefs) == "table" and prefs.modelStoreRead == true and prefs.loadError == nil
    and session.mcu_id ~= nil and link and link.up and link.cleaned and state.lastConnected
    and state.values and state.values.mcuId == session.mcu_id and link.id == session.mcu_id
end

function M.wakeup()
  if recorded then return end
  recorded = true

  local root = _G and _G.rfsuite
  local session = type(root) == "table" and root.session or nil
  if type(session) ~= "table" then return end

  local startTicks = nil
  if type(getTime) == "function" then
    local ok, ticks = pcall(getTime)
    if ok and type(ticks) == "number" then startTicks = ticks end
  end

  local startDate = nil
  if type(getDateTime) == "function" then
    local ok, dt = pcall(getDateTime)
    if ok and type(dt) == "table" then startDate = dt end
  end

  -- The pack chosen for the connection, and the pack a use has already been counted against,
  -- both outlive one flight. They are carried over from the record the previous flight left.
  local previous = type(session.flightlog) == "table" and session.flightlog or nil
  local batteryId = previous and previous.batteryId or nil
  local choice = previous and previous.selection
  local flightChoice
  local conflictAtArm = choice and (choice.outcome == "conflict" or choice.observed ~= nil)
  local afterConflict = not choice and previous and previous.conflictAtArm
  if conflictAtArm or afterConflict then
    batteryId = nil
    local accepted = acceptedStore(session)
    if accepted then
      batteryId = storedPick(session.modelPreferences)
    elseif conflictAtArm and choice.current(session, choice) and choice.observed then
      -- The scalar was actually read by the failed merge. It can supply this arm's
      -- fallback if no newer accepted publication is available, even for an empty key.
      batteryId = packId(choice.observed.value)
    end
    choice = nil
  elseif choice then
    if not choice.current(session, choice) or (choice.mcuId ~= nil and choice.outcome == "refused"
        and (not choice.forNextFlight or previous.flightChoice == choice)) then
      -- A link replacement or the next arm after a refused pick cannot inherit that event.
      choice, batteryId = nil, nil
    elseif choice.outcome == "refused" and choice.forNextFlight and previous.flightChoice ~= choice then
      flightChoice = choice
    end
  end
  local batteryAtArm = batteryId or storedPick(session.modelPreferences)
  if conflictAtArm or afterConflict then
    batteryAtArm = batteryId
  elseif choice then
    batteryId = choice.id
    if flightChoice or choice.mcuId == nil then
      batteryAtArm = choice.id
    elseif choice.outcome == "stored" then
      local prefs = session.modelPreferences
      if type(prefs) == "table" and prefs.modelStoreRead == true and prefs.loadError == nil then
        batteryAtArm = storedPick(prefs)
        batteryId = batteryAtArm
      else
        batteryAtArm = choice.id
      end
    else
      batteryId, batteryAtArm = nil, storedPick(session.modelPreferences)
    end
  end

  session.flightlog = {
    open = true,
    startTicks = startTicks,
    startDate = startDate,
    model = session.modelName,
    batteryId = batteryId,
    selection = choice,
    flightChoice = flightChoice,
    conflictAtArm = conflictAtArm or afterConflict,
    modelIdAtArm = session.mcu_id,
    countedFor = previous and previous.countedFor or nil,
    batteryAtArm = batteryAtArm
  }
end

function M.isComplete()
  return recorded
end

function M.reset()
  recorded = false
end

return M
