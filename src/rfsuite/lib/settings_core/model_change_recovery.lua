local M = {}

-- Consume a page's own interrupted attempt only by reading its exact file.
-- An intervening scalar different from both the original and the attempted
-- value is a conflict. The old table remains marked until the caller adopts
-- and publishes the fresh one, including when recovery itself is stopped.
function M.recoverPending(mcuId, baseline, path, attempt, dependencies, owned, loadShared)
  local Preferences, ConfigStore, safeId = dependencies(mcuId)
  if not Preferences then return false, ConfigStore end
  if type(baseline) ~= "table" or type(attempt) ~= "table" or baseline.modelStorePending ~= attempt
    or attempt.baseline ~= baseline or attempt.id ~= mcuId or (attempt.firstPath or attempt.path) ~= path
    or (baseline.loadError ~= "model settings write pending" and baseline.loadError ~= "older than the file") then return false, "unread" end
  local runtime = _G.__rfsuite_msp_runtime_module
  local state = runtime and runtime.getState and runtime.getState()
  local link = state and state.link
  if not link or link.up ~= true or link.cleaned ~= true or state.lastConnected ~= true
    or link.id ~= mcuId or not state.values or state.values.mcuId ~= mcuId then return false, "unread" end
  if not owned({scope = "connected", mcuId = mcuId, baseline = baseline, path = attempt.path,
      loadModule = loadShared, resume = true, attempt = attempt}, runtime) then return false, "unread" end
  local userRoot
  for _, root in ipairs(Preferences.getUserRoots()) do
    if path == root .. "/" .. safeId .. ".lua" then userRoot = root; break end
  end
  if not userRoot then return false, "unread" end
  local form, text = ConfigStore.whichFile(path)
  if form ~= "store" and form ~= "unfinished" then return false, "unread" end
  local targetStore = ConfigStore.new({name = "model preferences", schema = Preferences.MODEL_SCHEMA})
  local fresh, info = targetStore:load(path, {text = text, recover = false, legacy = false})
  if not info.found or info.unread or info.error then return false, "unread" end
  local observed, committed = M.observedAttempt(fresh, attempt)
  if not observed then return false, "conflict" end
  fresh.modelStoreRead = true
  local adopt = function() Preferences.adoptChangesGeneration(targetStore.generation) end
  if committed then
    Preferences.clearCache()
    adopt()
    Preferences.bumpReloadCounter(userRoot)
  end
  return true, nil, fresh, path, adopt
end

-- Applies also to a fresh accepted table published by a reconnect since the
-- interrupted attempt. This checks only the scalars that attempt could have set.
function M.observedAttempt(fresh, attempt)
  local committed = false
  for _, change in ipairs(attempt.changes) do
    local section = fresh[change.section]
    if type(section) ~= "table" or type(change.expected) ~= "table" then return false end
    local value, expected = section[change.key], change.expected.value
    local desired = change.op == "set" and change.value or nil
    if change.op == "set" and change.value == false then desired = false end
    if value ~= expected and value ~= desired then return false end
    if value == desired and value ~= expected then committed = true end
  end
  return true, committed
end

-- On an interrupted save the old connected copy may be marked stale. Only
-- the page's matching attempt can settle it by an exact fresh file read. A
-- reconnect that already supplied a new accepted copy can settle it too.
function M.recoverPage(session, attempt, keys, section, connected, changesWriter, capture)
  if not attempt.baseline then return true end -- stopped before dispatch
  local id, prefs, reason, runtime = connected(session, attempt)
  if reason then return false, reason end
  local acceptedPath = attempt.path
  if prefs ~= attempt.baseline and attempt.firstPath then acceptedPath = attempt.firstPath end
  if id ~= attempt.id or session.modelPreferencesFile ~= acceptedPath then return false, "model_changed" end
  if prefs == attempt.baseline and prefs.loadError == nil then return true end
  local writer = changesWriter()
  if type(writer) ~= "table" or type(writer.recoverPending) ~= "function" or type(writer.observedAttempt) ~= "function" then
    return false, "unavailable"
  end
  if prefs == attempt.baseline then
    local ok, err, fresh, path, adopt = writer.recoverPending(id, prefs, attempt.firstPath or attempt.path, attempt)
    if not ok then return false, err == "conflict" and "model_changed" or err end
    adopt()
    runtime.setModelPreferences(fresh, path)
  elseif prefs.modelStoreRead ~= true or not writer.observedAttempt(prefs, attempt) then
    return false, "model_changed"
  end
  local edit = capture(session, keys, section)
  if not edit then return false, "unread" end
  return true, nil, edit
end

return M
