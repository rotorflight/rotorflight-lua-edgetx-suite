local M = {}

-- The connection publishes the id last, beside the settings for that id. Never take
-- an id from the MSP runtime and pair it with the session's table.
-- Return the id even if the table is unread: the disarm task reads the file itself.
-- The edit scope may use a separately loaded copy belonging to a picked model.
function M.resolve(session, scope, runtime)
  if type(session) ~= "table" then return nil, nil, "missing_mcu_id" end
  local id = session.mcu_id
  local prefs = session.modelPreferences
  runtime = runtime or _G.__rfsuite_msp_runtime_module
  local state = runtime and runtime.getState and runtime.getState()
  local pending = state and state.values and state.values.mcuId
  local reason
  if type(id) ~= "string" or id == "" then
    id, prefs, reason = nil, nil, "missing_mcu_id"
    -- A UID answer may have arrived without its settings having been published yet.
    -- This is a read still owed, even though no id can address a file at this point.
    if type(pending) == "string" and pending ~= "" then reason = "unread" end
  elseif type(pending) == "string" and pending ~= "" and pending ~= id then
    -- Publication may have been interrupted between replacing the settings and publishing the ID.
    -- Neither ID can safely address the session table until the runtime and session agree.
    id, prefs, reason = nil, nil, "unread"
  elseif type(prefs) ~= "table" or prefs.loadError ~= nil then
    reason = "unread"
  end

  if scope == "edit" then
    local target = session.dashboardEditTarget
    if target and (reason or target.mcuId ~= id) then
      if type(target.prefs) == "table" and target.prefs.loadError == nil then
        return target.mcuId, target.prefs, nil, "offline"
      end
      return target.mcuId, nil, "unread", "offline"
    end
  end
  return id, prefs, reason, "connected"
end

return M
