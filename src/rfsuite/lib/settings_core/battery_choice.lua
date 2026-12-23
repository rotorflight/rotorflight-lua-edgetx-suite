local M = {}

local function state()
  local runtime = _G.__rfsuite_msp_runtime_module
  return runtime and runtime.getState and runtime.getState()
end

local function current(session, choice)
  local msp = state()
  local link = msp and msp.link
  return type(session) == "table" and link ~= nil and link == choice.link and link.up == true
    and link.cleaned == true and msp.lastConnected == true and msp.values ~= nil
    and msp.values.mcuId == choice.mcuId and session.mcu_id == choice.mcuId and link.id == choice.mcuId
    and (choice.path == nil or session.modelPreferencesFile == choice.path)
end

local function pending(session, id, choice)
  local record = type(session) == "table" and session.flightlog
  return type(record) == "table" and record.pendingSelection == choice and record.open ~= true
    and record.selection ~= choice and choice.id == id and current(session, choice) and state().lastArmed ~= true
end

--- Only an accepted named file can supply a scalar baseline. A later ACK cannot
--- acquire a replacement baseline. The first-model absence evidence is separate.
function M.capture(session, id)
  if type(session) ~= "table" then return false end
  if type(session.flightlog) ~= "table" then session.flightlog = {} end
  local record = session.flightlog
  local msp = state()
  local choice = { id = id, link = msp and msp.link, mcuId = session.mcu_id,
    path = session.modelPreferencesFile, current = current, pending = pending, record = M.record }
  record.pendingSelection = nil
  if record.open == true or not current(session, choice) or msp.lastArmed == true then return false end
  local prefs = session.modelPreferences
  choice.missing = choice.path == nil and type(prefs) == "table" and prefs.loadError == nil
    and prefs.modelStoreMissing == true
  if type(choice.path) == "string" and type(prefs) == "table" and prefs.loadError == nil and prefs.modelStoreRead == true
    and type(prefs.flightlog) == "table" then
    local value = prefs.flightlog.battery
    local kind = type(value)
    if value == nil or kind == "string" or kind == "number" or kind == "boolean" then
      choice.expected = { value = value }
    end
  end
  record.pendingSelection = choice
  return choice
end

-- Called in the disarmed job, after the accepted profile reply (if any). Publish the
-- live selection with provisional refusal before the card attempt. A later successful
-- write, conflict or newer file can supersede this one-flight attribution.
function M.record(session, choice, maintenance)
  local record = session.flightlog
  choice.outcome, choice.forNextFlight = "refused", not maintenance
  record.selection = choice
  record.pendingSelection = nil
  choice.pending, choice.record = nil, nil
  record.batteryId = choice.id
  local prefs = session.modelPreferences
  local why, fresh, path, adopt, conflict
  if choice.mcuId == nil then
    why = "nostore"
  elseif choice.missing and session.modelPreferencesFile ~= nil then
    why = "conflict"
  elseif (choice.expected == nil and not choice.missing) or type(prefs) ~= "table" or prefs.loadError ~= nil then
    why = "unread"
  else
    local Changes = _G.rfsuite.require("lib/settings_core/model_changes.lua")
    -- This writer is stateless and its returned adoption closure holds only the store
    -- generation. Release the module before executing so a stopped write cannot pin it.
    if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_changes.lua") end
    if Changes and type(Changes.applyChanges) == "function" then
      local change = {
        { section = "flightlog", key = "battery", op = "set", value = choice.id or "", expected = choice.expected }
      }
      local saved
      if choice.missing then
        saved, why, fresh, path, adopt = Changes.initializeChanges(choice.mcuId, prefs, change)
      else
        saved, why, fresh, path, adopt, conflict = Changes.applyChanges(choice.mcuId, prefs, change, "connected", choice.path)
      end
    else
      why = "unavailable"
    end
  end
  if fresh and type(adopt) == "function" then
    -- A completed or already present choice is answered by the durable file at disarm.
    choice.outcome, choice.forNextFlight = "stored", false
    adopt()
    local runtime = _G.__rfsuite_msp_runtime_module
    if type(runtime.setModelPreferences) == "function" then runtime.setModelPreferences(fresh, path)
    else session.modelPreferences, session.modelPreferencesFile = fresh, path end
    return true
  end
  if why == "conflict" then
    -- Publish the observation first. False means a conflicting file was found but
    -- no scalar was read (first-model initialization); nil means no conflict yet.
    choice.observed = conflict or false
    choice.outcome, choice.forNextFlight = "conflict", false
  end
  return false, why
end

return M
