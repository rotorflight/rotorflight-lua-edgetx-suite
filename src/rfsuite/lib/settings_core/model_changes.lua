local M = {}

local function loadShared(path)
  if _G.rfsuite and _G.rfsuite.require then return _G.rfsuite.require(path) end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if ok and type(mod) == "table" then return mod end
  return nil
end

local function validValue(value)
  local kind = type(value)
  return kind == "string" or kind == "boolean"
    or (kind == "number" and value == value and value ~= math.huge and value ~= -math.huge)
end

-- EdgeTX before 2.12.4 and 2.11.8 rounds the fractional side of `==` down when the other one is a whole
-- number. Compared as two fractional numbers, 19 and 19.5 differ on every version.
local function same(a, b)
  if type(a) == "number" and type(b) == "number" then return a + 0.0 == b + 0.0 end
  return a == b
end

-- Compare the two schema-shaped tables before any edit. This lets a refused write release
-- the connected table only when a read-back also proves the file has not moved.
local function sameSettings(schema, baseline, fresh)
  for section in pairs(schema) do
    local before, now = baseline[section], fresh[section]
    if type(before) ~= "table" or type(now) ~= "table" then return false end
    for key, value in pairs(before) do
      if not same(now[key], value) then return false end
    end
    for key, value in pairs(now) do
      if not same(before[key], value) then return false end
    end
  end
  return true
end

-- A change names a single schema key and its operation. The baseline is the table the caller
-- actually read. The fresh table belongs to this attempt alone; it may be discarded after any
-- refusal, leaving the baseline and the card unchanged.
local function merge(schema, baseline, fresh, changes, undo)
  if type(changes) ~= "table" then return false, "invalid_change" end
  local count = 0
  for index in pairs(changes) do
    if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #changes then
      return false, "invalid_change"
    end
    count = count + 1
  end
  if count ~= #changes then return false, "invalid_change" end
  local seen, changed = {}, false
  for _, change in ipairs(changes) do
    if type(change) ~= "table" then return false, "invalid_change" end
    local section, key = change.section, change.key
    local spec = schema[section]
    if type(spec) ~= "table" or type(key) ~= "string" then return false, "invalid_change" end
    local declared = spec.keys and spec.keys[key]
    local allowed = declared ~= nil or spec.open == true
    if not allowed and spec.optional then
      for _, optional in ipairs(spec.optional) do
        if key == optional then allowed = true; break end
      end
    end
    if not allowed then return false, "invalid_change" end
    local desired
    if change.op == "set" then
      desired = change.value
      if not validValue(desired) or (declared ~= nil and type(desired) ~= type(declared)) then
        return false, "invalid_change"
      end
    elseif change.op ~= "delete" or declared ~= nil then
      -- Declared keys are restored to their default by the serializer; deletion is meaningful
      -- only for optional keys and the extra keys of open sections.
      return false, "invalid_change"
    end
    local baseSection = baseline[section]
    if type(baseSection) ~= "table" then return false, "unread" end
    -- A deferred edit may have captured the scalar before the live table was reread.
    -- An explicit empty expected table represents a key that was absent at that read. It stays with the edit, and
    -- `tried` is what the edit has last set out to write: a save stopped behind the write leaves that in the file.
    local expected = baseSection[key]
    local tried = change.expected and change.expected.tried
    if change.expected ~= nil then
      if type(change.expected) ~= "table" or (change.expected.value ~= nil and not validValue(change.expected.value)) then
        return false, "invalid_change"
      end
      expected = change.expected.value
    end
    if seen[section] == nil then seen[section] = {} end
    if seen[section][key] then return false, "invalid_change" end
    seen[section][key] = true
    local current = fresh[section][key]
    if not same(current, desired) then
      if not same(current, expected) and not (tried and same(current, tried.value)) then return false, "conflict", { section = section, key = key, value = current } end
      if undo then undo[#undo + 1] = { section = section, key = key, value = current } end
      fresh[section][key] = desired
      changed = true
      if change.expected then change.expected.value, change.expected.tried = current, { value = desired } end
    end
  end
  if not changed then return false, "unchanged" end
  return true
end

local function originalMatches(schema, baseline, fresh, undo)
  for _, change in ipairs(undo) do fresh[change.section][change.key] = change.value end
  return sameSettings(schema, baseline, fresh)
end

-- Check the table which a later whole-file save could use. The identity comes from the
-- connected target resolver; the table comparison is only to ensure we invalidate that exact
-- live table. An independent offline attempt may not address that board or its pending identity.
local function owned(ctx, runtime)
  local session = _G.rfsuite and _G.rfsuite.session
  if ctx.scope == "connected" then
    local Target = ctx.loadModule("lib/settings_core/model_target.lua")
    if type(Target) ~= "table" or type(Target.resolve) ~= "function" then return false, "unavailable" end
    local id, prefs, reason = Target.resolve(session, "connected")
    local ownPending = ctx.resume and reason == "unread" and prefs == ctx.baseline
      and prefs.modelStorePending == ctx.attempt
    return (not reason or ownPending) and id == ctx.mcuId and prefs == ctx.baseline and session.modelPreferencesFile == ctx.path
  end
  if ctx.scope ~= "offline" and ctx.scope ~= "picked" then return false end
  local state = runtime and runtime.getState and runtime.getState()
  local pending = state and state.values and state.values.mcuId
  local picked = session and session.dashboardEditTarget
  -- The dashboard permits a separately selected store to be edited while its
  -- board is identifying. The runtime invalidates any held copy before saving.
  if ctx.scope == "picked" then
    local Target = ctx.loadModule("lib/settings_core/model_target.lua")
    if type(Target) ~= "table" or type(Target.resolve) ~= "function" then return false, "unavailable" end
    local live, _, reason = Target.resolve(session, "connected", runtime)
    if not reason and live == ctx.mcuId then return false end
    return picked and picked.mcuId == ctx.mcuId and picked.prefs == ctx.baseline and picked.path == ctx.path
  end
  if session and session.mcu_id == ctx.mcuId then return false end
  if pending == ctx.mcuId then return false end
  if picked and picked.mcuId == ctx.mcuId and picked.prefs ~= nil then
    return picked.prefs == ctx.baseline and picked.path == ctx.path
  end
  return true
end

-- Read the exact file from which the target was read, without settling or repairing it. The
-- store for this attempt is independent until a committed or adopted connected table moves
-- the shared generation. The old connected or picked table is marked before a write so a
-- subsequent whole-file save cannot replace a merge that stopped before adoption. A refused
-- write releases that mark only if the original table and exact file are proven unchanged.
local function apply(ctx)
  local baseline, path, ConfigStore = ctx.baseline, ctx.path, ctx.ConfigStore
  local runtime = _G.__rfsuite_msp_runtime_module
  local current, ownerReason = owned(ctx, runtime)
  if not current then return false, ownerReason or "unread" end
  local userRoot
  for _, root in ipairs(ctx.roots) do
    if path == root .. "/" .. ctx.safeId .. ".lua" then userRoot = root; break end
  end
  if not userRoot then return false, "unread" end
  local form, text = ConfigStore.whichFile(path)
  -- The connected overview can explicitly save settings read from a former
  -- INI before its tool has migrated it. Never use a former file after a
  -- different store was the accepted source.
  -- An unfinished file is complete and only lacks its name, which the save gives it first;
  -- beside settings accepted from a former file it is a newer store.
  local connected = ctx.scope == "connected"
  local former = connected and baseline.modelStoreFormer == true and form == "former"
  -- A save in the widget takes the accepted table for the former file's content: parsing the file again and
  -- writing do not fit one of its passes. Nothing in the suite writes a former file, `owned` above has bound the
  -- table to the connected board and its path, and `form` says that no newer file stands beside it now.
  local accepted = former and not (ctx.attempt and ctx.attempt.dashboard == true)
  if form ~= "store" and not former
    and not (connected and form == "unfinished" and baseline.modelStoreFormer ~= true) then
    baseline.loadError = "the current file could not be read"
    return false, "unread"
  end
  local targetStore = ConfigStore.new({ name = "model preferences", schema = ctx.schema })
  local fresh, info
  if accepted then
    fresh, info = {}, { found = true, legacy = true }
    for name in pairs(ctx.schema) do
      local section = {}
      for key, value in pairs(type(baseline[name]) == "table" and baseline[name] or {}) do section[key] = value end
      fresh[name] = section
    end
  else
    fresh, info = targetStore:load(path, { text = text, recover = false, legacy = former == true })
  end
  if former and not info.legacy then
    baseline.loadError = "older than the file"
    return false, "conflict"
  end
  local repairing = ctx.repairBroken == true and baseline.modelStoreBroken == true
  local broken = info.found and not info.unread and info.error and not string.find(info.error, "CPU limit", 1, true)
  if not info.found or info.unread or (info.error and not broken) then
    baseline.loadError = "the current file could not be read"
    return false, "unread"
  end
  if repairing and not broken then
    baseline.loadError = "older than the file"
    return false, "conflict"
  end
  if broken and not repairing then
    baseline.loadError = "the current file could not be read"
    return false, "unread"
  end
  -- The whole-table comparison is needed only when refusing a write. Keep
  -- the changed scalars so the successful path need not walk all sections.
  local undo = {}
  local changed, reason, conflict = merge(ctx.schema, baseline, fresh, ctx.changes, undo)
  if not changed and not (repairing and reason == "unchanged") then
    if not originalMatches(ctx.schema, baseline, fresh, undo) then
      if ctx.attempt and reason == "unchanged" then baseline.modelStorePending = ctx.attempt end
      baseline.loadError = "older than the file"
    end
    fresh.modelStoreFormer = former or nil -- nothing was written, so it is still the former file that was read
    if reason == "unchanged" then return false, reason, fresh, targetStore.generation, userRoot end
    return false, reason, nil, nil, nil, conflict
  end

  -- Writing a long file whole does not fit one pass of the widget, so only the changed lines are written anew. A file that
  -- is not as the store writes it, or lacks a declared key, is still written whole: that puts it right.
  local body
  if not former and not repairing and info.complete then
    local Lines = ctx.loadModule("lib/settings_core/model_file_lines.lua")
    body = Lines and Lines.edit(ConfigStore, targetStore, text, undo, fresh)
    if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_file_lines.lua") end
  end
  if ctx.attempt then baseline.modelStorePending = ctx.attempt end
  baseline.loadError = "model settings write pending"
  if ctx.scope ~= "connected" and type(runtime) == "table" and type(runtime.modelFileChanging) == "function" then
    runtime.modelFileChanging(ctx.mcuId)
  end
  local ok, err = targetStore:save(path, fresh, body and { body = body })
  if not ok then
    local heldForm, heldText = ConfigStore.whichFile(path)
    if heldForm == form and heldText == text and originalMatches(ctx.schema, baseline, fresh, undo) then
      local unchanged = true
      if former and not accepted then
        local observed, read = targetStore:load(path, { recover = false, legacy = true })
        unchanged = read.legacy and not read.error and not read.unread and sameSettings(ctx.schema, baseline, observed)
      end
      if unchanged then
        baseline.loadError = nil
        if ctx.attempt then baseline.modelStorePending = nil end
      end
    end
    return false, err or "io"
  end
  return true, nil, fresh, targetStore.generation, userRoot
end

local function dependencies(mcuId)
  local Preferences = loadShared("lib/model_preferences.lua")
  if type(Preferences) ~= "table" or type(Preferences.normalizeMcuId) ~= "function"
    or type(Preferences.changesStore) ~= "function" or type(Preferences.adoptChangesGeneration) ~= "function" then
    return nil, "unavailable"
  end
  local safeId = Preferences.normalizeMcuId(mcuId)
  if not safeId then return nil, "missing_mcu_id" end
  local ConfigStore = Preferences.changesStore()
  if not ConfigStore then return nil, "unavailable" end
  return Preferences, ConfigStore, safeId
end

--- Apply explicit changes to a known model's exact file. The fifth result adopts the observed
--- connected generation before live publication. An offline editor must reread the settled
--- file with its own store before a subsequent legacy save.
--- The sixth result on conflict identifies the conflicting scalar as actually read.
function M.applyChanges(mcuId, baseline, changes, scope, path, repairBroken, attempt)
  local Preferences, ConfigStore, safeId = dependencies(mcuId)
  if not Preferences then return false, ConfigStore end
  if type(baseline) ~= "table" or baseline.loadError ~= nil then return false, "unread" end
  local ok, reason, fresh, generation, userRoot, conflict = apply({
    mcuId = mcuId, safeId = safeId, baseline = baseline, changes = changes, scope = scope, path = path,
    schema = Preferences.MODEL_SCHEMA, roots = Preferences.getUserRoots(), ConfigStore = ConfigStore, loadModule = loadShared,
    repairBroken = repairBroken == true and scope == "connected", attempt = scope == "connected" and attempt or nil
  })
  local adopt
  if fresh and scope == "connected" then
    fresh.modelStoreRead = true
    adopt = function() Preferences.adoptChangesGeneration(generation) end
  end
  if ok then
    Preferences.clearCache()
    if adopt then adopt(); Preferences.bumpReloadCounter(userRoot) end
    if scope == "picked" and _G.rfsuite.session.mcu_id == mcuId then Preferences.bumpReloadCounter(userRoot) end
  end
  return ok, reason, fresh, fresh and path or nil, adopt, conflict
end

-- An interrupted card write is settled by the cold recovery path.
function M.recoverPending(mcuId, baseline, path, attempt)
  local recovery = loadShared("lib/settings_core/model_change_recovery.lua")
  if type(recovery) ~= "table" then return false, "unavailable" end
  return recovery.recoverPending(mcuId, baseline, path, attempt, dependencies, owned, loadShared)
end

function M.observedAttempt(fresh, attempt)
  local recovery = loadShared("lib/settings_core/model_change_recovery.lua")
  return type(recovery) == "table" and recovery.observedAttempt(fresh, attempt)
end

--- The normal first-model creation, when its connected load actually found no store.
--- Check every root before using fresh schema defaults; an intervening file of any form
--- is a conflict, and an unread card cannot establish absence.
function M.initializeChanges(mcuId, baseline, changes, attempt)
  local Preferences, ConfigStore, safeId = dependencies(mcuId)
  if not Preferences then return false, ConfigStore end
  if type(baseline) ~= "table" or baseline.loadError ~= nil or baseline.modelStoreMissing ~= true then
    return false, "unread"
  end
  local current, ownerReason = owned({ scope = "connected", mcuId = mcuId, baseline = baseline, loadModule = loadShared },
    _G.__rfsuite_msp_runtime_module)
  if not current then return false, ownerReason or "unread" end
  local function cardAnswers()
    return type(fstat) == "function" and fstat(_G.rfsuite.paths.core) ~= nil
  end
  local function absent(path)
    local form = ConfigStore.whichFile(path)
    if form ~= nil then
      baseline.loadError = "older than the file"
      return false, form == "unread" and "unread" or "conflict"
    end
    if not cardAnswers() then
      baseline.loadError = "the current file could not be read"
      return false, "unread"
    end
    return true
  end
  if not cardAnswers() then
    baseline.loadError = "the current file could not be read"
    return false, "unread"
  end
  local roots = Preferences.getUserRoots()
  for _, root in ipairs(roots) do
    local missing, reason = absent(root .. "/" .. safeId .. ".lua")
    if not missing then return false, reason end
  end
  local targetStore = ConfigStore.new({ name = "model preferences", schema = Preferences.MODEL_SCHEMA })
  local fresh = targetStore:defaults()
  for _, change in ipairs(changes) do
    local section = fresh[change.section]
    if type(section) ~= "table" then return false, "invalid_change" end
    change.expected = change.expected or {}
    change.expected.value = section[change.key]
  end
  local changed, why = merge(Preferences.MODEL_SCHEMA, fresh, fresh, changes)
  if not changed and why ~= "unchanged" then return false, why end
  if not attempt then baseline.loadError = "model settings write pending" end
  for _, root in ipairs(roots) do
    local path = root .. "/" .. safeId .. ".lua"
    local missing, reason = absent(path)
    if not missing then return false, reason end
    if attempt then
      -- Publish the exact selected path before marking the accepted table or
      -- starting a write. Recovery may read this path only, never pick a root.
      attempt.firstPath = path
      baseline.modelStorePending = attempt
      baseline.loadError = "model settings write pending"
    end
    local saved, err = targetStore:save(path, fresh)
    if saved then
      fresh.modelStoreRead = true
      local adopt = function() Preferences.adoptChangesGeneration(targetStore.generation) end
      Preferences.clearCache()
      adopt()
      Preferences.bumpReloadCounter(root)
      return true, nil, fresh, path, adopt
    end
    -- An interrupted first write may have left a recoverable store on this root.
    -- Do not initialize a second copy of the same model if that happened.
    if ConfigStore.whichFile(path) ~= nil then return false, err or "io" end
    why = err
  end
  return false, why or "io"
end

--- A page's change of the connected model's file, made on `edit`: the model, path and values it was begun on. The edit stays with
--- the page until it is stored, so it knows after a stopped save what that one set out to write, also where it was
--- the model's first file. Answers true and "unchanged" where the file holds the values already, else false and why.
function M.saveEdit(session, runtime, id, prefs, edit, changes, repeatable)
  if edit.missing and prefs.modelStoreRead == true then edit.missing, edit.path = nil, session.modelPreferencesFile end
  if edit.id ~= id or edit.path ~= session.modelPreferencesFile or edit.missing and prefs.modelStoreMissing ~= true
    or edit.broken and prefs.modelStoreBroken ~= true
    or not edit.missing and not edit.broken and prefs.modelStoreRead ~= true then return false, "model_changed" end
  if not edit.expected then edit.expected, edit.first = {}, true end
  for _, change in ipairs(changes) do
    if not edit.expected[change.key] and edit.first then edit.expected[change.key] = {} end
    change.expected = edit.expected[change.key]
    if not change.expected then return false, "unread" end
  end
  if repeatable then
    repeatable.id, repeatable.path, repeatable.changes, repeatable.baseline = id, edit.path, changes, prefs
  end
  local ok, err, fresh, path, adopt
  if edit.missing then
    ok, err, fresh, path, adopt = M.initializeChanges(id, prefs, changes, repeatable)
  else
    ok, err, fresh, path, adopt = M.applyChanges(id, prefs, changes, "connected", edit.path, edit.broken, repeatable)
  end
  if not fresh or type(adopt) ~= "function" then return false, err == "conflict" and "model_changed" or err end
  adopt()
  runtime.setModelPreferences(fresh, path)
  return ok or err == "unchanged", err
end

--- The craft name is an immediate, connected change. A missing, unread or conflicting store
--- cannot be replaced with just the observed name. The caller adopts the fifth result before
--- publishing the returned third and fourth results to the runtime.
function M.recordModelName(mcuId, prefs, name, path)
  local Preferences, ConfigStore, safeId = dependencies(mcuId)
  if not Preferences then return false, ConfigStore end
  if type(name) ~= "string" then return false, "no_name" end
  local craftName = string.match(name, "^%s*(.-)%s*$")
  if craftName == "" then return false, "no_name" end
  if type(ConfigStore.migrationAllowed) ~= "function" or not ConfigStore.migrationAllowed() then return false, "not_allowed" end
  if type(prefs) ~= "table" or prefs.loadError ~= nil or type(prefs.craft) ~= "table" then return false, "unread" end
  if prefs.craft.name == craftName then return false, "unchanged" end
  local ok, reason, fresh, filePath, adopt = M.applyChanges(mcuId, prefs, {
    { section = "craft", key = "name", op = "set", value = craftName }
  }, "connected", path)
  if ok then
    local Log = _G.rfsuite and _G.rfsuite.Log
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.reload", "debug", "recordModelName: %s is called %s", safeId, craftName)
    end
  end
  return ok, reason, fresh, filePath, adopt
end

--- Called only in the Lua states that may write model files. Resolve the actual connected
--- target before reading or writing its file, and publish the successful fresh table.
function M.recordConnectedName(session, runtime, name)
  local Target = loadShared("lib/settings_core/model_target.lua")
  if type(Target) ~= "table" or type(Target.resolve) ~= "function" then return end
  local id, prefs, reason = Target.resolve(session, "connected")
  if not id or reason or type(session.modelPreferencesFile) ~= "string" then return end
  local called, _, _, fresh, path, adopt = pcall(M.recordModelName, id, prefs, name, session.modelPreferencesFile)
  if called and fresh and type(adopt) == "function" then
    adopt()
    if type(runtime.setModelPreferences) == "function" then
      runtime.setModelPreferences(fresh, path)
    else
      session.modelPreferencesFile, session.modelPreferences = path, fresh
    end
  end
end

return M
