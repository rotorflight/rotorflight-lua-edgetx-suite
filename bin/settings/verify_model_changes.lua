-- Changes to the model's file on real stores.
-- Desktop Lua 5.3: lua5.3 bin/settings/verify_model_changes.lua
local _ENV = assert(loadfile("bin/settings/model_changes_world.lua"))("model changes")

-- The connect's copy is older than another Lua state's write to an unrelated key.
do
  local MP, _, a, b, baseline, independent = newWorld()
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  local beforeB = bytes(b)
  local ok, reason, fresh = modelChanges().recordModelName(A, baseline, "Renamed", a)
  check(ok == true and reason == nil, "record name saves the changed key")
  local after = independent(a)
  check(after.craft.name == "Renamed" and after.battery.pack == 5000, "record name preserves the newer unrelated card value")
  check(baseline.craft.name == "Alpha" and baseline.loadError ~= nil and fresh and fresh.craft.name == "Renamed" and fresh.battery.pack == 5000, "success returns fresh settings and marks only the old baseline")
  check(bytes(b) == beforeB, "another board's file is untouched")
end

-- Exercise the real connect task's parsed reply, using a synthetic queue and real model files.
-- The fresh table must reach the session/runtime before later settings writers use it.
do
  local MP, _, a, _, baseline, independent = newWorld()
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  local entry, published
  local state = { values = { mcuId = A }, queue = { add = function(_, queued) entry = queued end } }
  _G.__rfsuite_msp_runtime_module = {
    getState = function() return state end,
    setModelPreferences = function(prefs, path)
      _G.rfsuite.session.modelPreferences, _G.rfsuite.session.modelPreferencesFile = prefs, path
      published = { prefs = prefs, path = path }
    end
  }
  local task = assert(loadfile("src/rfsuite/tasks/events/onconnect/tasks/name.lua"))()
  task.wakeup()
  check(entry ~= nil and entry.command == 10, "the connect task queues the name read")
  entry.processReply(entry, { 82, 101, 110, 97, 109, 101, 100 })
  local session = _G.rfsuite.session
  check(task.isComplete() and session.modelName == "Renamed", "the connect task handles the reply")
  check(session.modelPreferences.craft.name == "Renamed" and session.modelPreferences.battery.pack == 5000,
    "the connect task publishes the merged settings")
  check(published and published.prefs == session.modelPreferences and published.path == a,
    "the runtime receives the same fresh table and file")
  local mergedGeneration = generation(a)
  check(MP.saveByMcuId(A, session.modelPreferences) == true and independent(a).battery.pack == 5000,
    "a following legacy save keeps the newer unrelated value")
  check(generation(a) == mergedGeneration + 1, "the following connected save advances the merged generation")
  _G.__rfsuite_msp_runtime_module = nil
end

-- Widget states can receive the same craft-name reply while migration is disabled. Neither
-- the model writer nor the target resolution path should be loaded for that read-only reply.
do
  local _, CS, a, _, baseline = newWorld()
  CS.allowMigration(false)
  local before = bytes(a)
  local entry, writerLoads = nil, 0
  local state = { values = { mcuId = A }, queue = { add = function(_, queued) entry = queued end } }
  _G.__rfsuite_msp_runtime_module = { getState = function() return state end }
  local requireModule = _G.rfsuite.require
  _G.rfsuite.require = function(path, ...)
    if path == "lib/model_preferences.lua" or path == "lib/settings_core/model_target.lua" or path == "lib/settings_core/model_changes.lua" then
      writerLoads = writerLoads + 1
    end
    return requireModule(path, ...)
  end
  local task = assert(loadfile("src/rfsuite/tasks/events/onconnect/tasks/name.lua"))()
  task.wakeup()
  entry.processReply(entry, { 82, 101, 110, 97, 109, 101, 100 })
  _G.rfsuite.require = requireModule
  check(task.isComplete() and _G.rfsuite.session.modelName == "Renamed", "read-only state still receives the craft name")
  check(writerLoads == 0, "read-only name task does not request the model write path")
  check(bytes(a) == before and _G.rfsuite.session.modelPreferences == baseline and baseline.loadError == nil,
    "read-only name task leaves the model store and live table unchanged")
  _G.__rfsuite_msp_runtime_module = nil
end

-- An unchanged name in a writable state still takes the no-I/O path without loading the
-- lazy model writer. A positive control above exercises the actual changed-name path.
do
  local _, _, a, _, baseline = newWorld()
  local before = bytes(a)
  local entry, writerLoads = nil, 0
  local state = { values = { mcuId = A }, queue = { add = function(_, queued) entry = queued end } }
  _G.__rfsuite_msp_runtime_module = { getState = function() return state end }
  local requireModule = _G.rfsuite.require
  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/model_changes.lua" then writerLoads = writerLoads + 1 end
    return requireModule(path, ...)
  end
  local task = assert(loadfile("src/rfsuite/tasks/events/onconnect/tasks/name.lua"))()
  task.wakeup()
  entry.processReply(entry, { 65, 108, 112, 104, 97 })
  _G.rfsuite.require = requireModule
  check(task.isComplete() and _G.rfsuite.session.modelName == "Alpha" and writerLoads == 0,
    "unchanged name in a writable state does not request the lazy transaction")
  check(bytes(a) == before and _G.rfsuite.session.modelPreferences == baseline and baseline.loadError == nil,
    "unchanged name preserves the file and current table")
  _G.__rfsuite_msp_runtime_module = nil
end

-- A different state has already recorded the reported name. The actual task may adopt the
-- observed table without rewriting the file, but its next legacy save must advance that generation.
do
  local MP, _, a, _, baseline, independent = newWorld()
  local newer, store = independent(a)
  newer.craft.name, newer.battery.pack = "Renamed", 5100
  assert(store:save(a, newer))
  local before, observed = bytes(a), generation(a)
  local entry
  local state = { values = { mcuId = A }, queue = { add = function(_, queued) entry = queued end } }
  _G.__rfsuite_msp_runtime_module = { getState = function() return state end }
  local task = assert(loadfile("src/rfsuite/tasks/events/onconnect/tasks/name.lua"))()
  task.wakeup()
  entry.processReply(entry, { 82, 101, 110, 97, 109, 101, 100 })
  local session = _G.rfsuite.session
  check(bytes(a) == before and session.modelPreferences.craft.name == "Renamed" and session.modelPreferences.battery.pack == 5100,
    "already recorded name adopts current settings without a card write")
  check(MP.saveByMcuId(A, session.modelPreferences) == true and generation(a) == observed + 1,
    "adopted no-op advances generation on the following same-board legacy save")
  _G.__rfsuite_msp_runtime_module = nil
end

-- A newer writer already changed the same key; the older observation cannot overwrite it.
do
  local MP, _, a, _, baseline, independent = newWorld()
  local newer, store = independent(a)
  newer.craft.name = "Newer"
  assert(store:save(a, newer))
  local before = bytes(a)
  local ok, reason = modelChanges().recordModelName(A, baseline, "Older observation", a)
  check(ok == false and reason == "conflict", "record name refuses a changed owned key")
  check(bytes(a) == before and baseline.craft.name == "Alpha" and baseline.loadError ~= nil, "conflict leaves the file and settings unchanged and marks the stale baseline")
end

-- An unchanged name should keep the existing inexpensive path. A conflict or idempotent
-- operation must not move the shared writer's generation just by reading a newer store.
do
  local MP, _, a, b, baseline, independent = newWorld()
  local baseGeneration = generation(a)
  local idempotentBaseline = independent(a)
  local newer, store = independent(a)
  newer.craft.name = "Newer"
  assert(store:save(a, newer))
  local open, reads = io.open, 0
  io.open = function(path, mode)
    if string.find(path, A, 1, true) then reads = reads + 1 end
    return open(path, mode)
  end
  local ok, reason = modelChanges().recordModelName(A, baseline, "Alpha", a)
  io.open = open
  check(ok == false and reason == "unchanged" and reads == 0, "unchanged name is a no-I/O fast path")
  ok, reason = modelChanges().recordModelName(A, baseline, "Conflict", a)
  check(ok == false and reason == "conflict", "conflict detected before a shared writer change")
  _G.rfsuite.session.modelPreferences = idempotentBaseline
  ok, reason = modelChanges().recordModelName(A, idempotentBaseline, "Newer", a)
  check(ok == false and reason == "unchanged", "already-applied change detected without a save")
  assert(MP.saveByMcuId(B, independent(b)))
  check(generation(b) == baseGeneration + 1, "conflict and no-op leave the shared store generation unchanged")
end

-- A refusal while writing, after a successful read, cannot make the edit look saved in memory.
do
  local MP, _, a, _, baseline = newWorld()
  local before = bytes(a)
  local open = io.open
  io.open = function(path, mode)
    if string.find(path, A, 1, true) and mode == "w" then return nil, "io" end
    return open(path, mode)
  end
  local ok = modelChanges().recordModelName(A, baseline, "Refused", a)
  io.open = open
  check(ok == false and bytes(a) == before, "refused name write leaves file unchanged")
  check(baseline.craft.name == "Alpha" and baseline.loadError == nil, "proven unchanged file releases the caller without editing it")
  check(modelChanges().recordModelName(A, baseline, "Refused", a) == true, "explicit retry after write refusal reaches the file")
end

-- If the call stops after a real store write, older table writers cannot replace the merge.
do
  local MP, CS, a, _, baseline, independent = newWorld()
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  local methods = getmetatable(CS.new({}))
  local save = methods.save
  methods.save = function(self, path, prefs, opts)
    local ok, err = save(self, path, prefs, opts)
    if ok and path == a then error("CPU limit", 0) end
    return ok, err
  end
  local called = pcall(modelChanges().recordModelName, A, baseline, "Stopped", a)
  methods.save = save
  local after = independent(a)
  check(not called and after.craft.name == "Stopped" and after.battery.pack == 5000, "injected stop followed a committed fresh merge")
  local committed = bytes(a)
  local ok, reason = MP.saveByMcuId(A, _G.rfsuite.session.modelPreferences)
  check(ok == false and reason == "unread" and bytes(a) == committed, "old live table cannot replace a stopped successful merge")
  local session = _G.rfsuite.session
  local requireModule = _G.rfsuite.require
  local power = requireModule("lib/settings_core/model_page_changes.lua")
  local powerSaved, powerReason = power.save(session, nil, {})
  check(powerSaved == false and powerReason == "unread" and bytes(a) == committed,
    "power card writer refuses old live table after stop")
  local refreshed = MP.loadByMcuId(A, true)
  check(refreshed.loadError == nil and refreshed.craft.name == "Stopped" and refreshed.battery.pack == 5000,
    "explicit reconnection read recovers the committed settings")
end

-- A card refusing the final rename has the new store only under its temporary name. This is
-- not a rollback to the old bytes: the baseline remains marked until the normal loader recovers.
do
  local MP, _, a, _, baseline = newWorld()
  local rename = _G.rename
  _G.rename = function(from, to)
    if from == a .. ".tmp" and to == a then return 1 end
    return rename(from, to)
  end
  local ok, reason = modelChanges().recordModelName(A, baseline, "Pending rename", a)
  _G.rename = rename
  local temp = bytes(a .. ".tmp")
  check(ok == false and reason == "rename" and bytes(a) == nil and temp ~= nil, "refused rename has a genuine unfinished store")
  check(baseline.loadError ~= nil and baseline.craft.name == "Alpha", "refused rename keeps stale mark and old values")
  ok, reason = MP.saveByMcuId(A, baseline)
  check(ok == false and reason == "unread" and bytes(a .. ".tmp") == temp, "whole-file writer cannot replace unfinished merged store")
  local refreshed = MP.loadByMcuId(A, true)
  check(refreshed.loadError == nil and refreshed.craft.name == "Pending rename", "normal connection loader recovers unfinished merge")
end

-- The card may refuse a fresh read even though the connect held a complete table.
do
  local MP, _, a, _, baseline = newWorld()
  local before = bytes(a)
  local open, stat = io.open, _G.fstat
  local writes = 0
  io.open = function(path, mode)
    if string.find(path, A, 1, true) then
      if mode == "w" then writes = writes + 1 else return nil, "io" end
    end
    return open(path, mode)
  end
  _G.fstat = function(path)
    if string.find(path, A .. ".lua", 1, true) and string.sub(path, -4) == ".lua" then return { size = #before } end
    return stat(path)
  end
  local ok, reason = modelChanges().recordModelName(A, baseline, "Refused read", a)
  io.open, _G.fstat = open, stat
  check(ok == false and reason == "unread" and writes == 0, "fresh refusal writes nothing")
  check(bytes(a) == before and baseline.craft.name == "Alpha", "fresh refusal leaves the file and caller unchanged")
  baseline.loadError = "older than file"
  local reads = 0
  io.open = function(path, mode)
    if string.find(path, A, 1, true) then reads = reads + 1 end
    return open(path, mode)
  end
  ok, reason = modelChanges().recordModelName(A, baseline, "Marked", a)
  io.open = open
  check(ok == false and reason == "unread" and reads == 0, "marked baseline refuses before any card access")
end

-- Explicit changes use an independently read target B while A remains connected.
do
  local MP, _, a, b, sessionPrefs, independent = newWorld()
  check(type(modelChanges().applyChanges) == "function", "the model store exposes an explicit changes API")
  if type(modelChanges().applyChanges) == "function" then
    local baseline = independent(b)
    local idempotentBaseline, deferredBaseline = independent(b), independent(b)
    local beforeA = bytes(a)
    local ok, reason, merged = modelChanges().applyChanges(B, baseline, {
      { section = "craft", key = "name", op = "delete" },
      { section = "battery", key = "publish", op = "set", value = false }
    }, "offline", b)
    local after = independent(b)
    check(ok and reason == nil and merged.craft.name == nil, "delete and false set succeed atomically")
    check(after.craft.name == nil and after.battery.publish == false and after.battery.pack == 6000, "deletion removes only the named key and false survives")
    check(baseline.craft.name == "Bravo" and baseline.battery.publish == nil and baseline.loadError ~= nil, "changes API marks the old offline table without editing its values")
    check(bytes(a) == beforeA and _G.rfsuite.session.modelPreferences == sessionPrefs and sessionPrefs.craft.name == "Alpha", "independent offline file does not touch the connected session")
    -- An already removed value is idempotent, with no second write or generation bump.
    local beforeB = bytes(b)
    ok, reason = modelChanges().applyChanges(B, idempotentBaseline, { { section = "craft", key = "name", op = "delete" } }, "offline", b)
    check(ok == false and reason == "unchanged" and bytes(b) == beforeB, "already accomplished delete is unchanged")
    -- A later writer set the deleted key again. A deferred deletion must not erase it.
    local newer, store = independent(b)
    newer.craft.name = "Newer"
    assert(store:save(b, newer))
    beforeB = bytes(b)
    ok, reason = modelChanges().applyChanges(B, deferredBaseline, {
      { section = "battery", key = "pack", op = "set", value = 7000 },
      { section = "craft", key = "name", op = "delete" }
    }, "offline", b)
    check(ok == false and reason == "conflict" and bytes(b) == beforeB, "one conflicted operation refuses the complete batch")
  end
end

-- A different model's path cannot address the requested target. The two permitted spellings
-- address the same stub card file; no fallback to another path follows a refusal.
do
  local MP, _, a, b, baseline, independent = newWorld()
  local beforeA, beforeB = bytes(a), bytes(b)
  local changes = { { section = "craft", key = "name", op = "set", value = "Updated" } }
  local ok, reason = modelChanges().recordModelName(A, baseline, "Path absent")
  check(ok == false and reason == "unread" and bytes(a) == beforeA, "supplied baseline requires its exact path")
  ok, reason = modelChanges().applyChanges(A, baseline, changes, "connected", b)
  check(ok == false and reason == "unread" and bytes(a) == beforeA and bytes(b) == beforeB, "wrong-model path refuses before writing")
  local other = independent(a)
  ok, reason = modelChanges().applyChanges(A, other, changes, "connected", a)
  check(ok == false and reason == "unread" and other.loadError == nil and baseline.loadError == nil and bytes(a) == beforeA, "connected scope refuses an independent table")
  ok, reason = modelChanges().recordModelName(A, nil, "No baseline", a)
  check(ok == false and reason == "unread" and bytes(a) == beforeA, "name write requires the published baseline")
  ok, reason = modelChanges().applyChanges(A, other, changes, "offline", a)
  check(ok == false and reason == "unread" and bytes(a) == beforeA, "offline scope cannot address the live board")
  local alias = MP.USER_ROOTS[2] .. "/" .. A .. ".lua"
  _G.rfsuite.session.modelPreferencesFile = alias
  ok = modelChanges().applyChanges(A, baseline, changes, "connected", alias)
  check(ok and independent(a).craft.name == "Updated" and bytes(b) == beforeB, "explicit volume spelling writes the same model only")
end

-- Existing valid-format stores with missing defaulted keys are still read by their schema.
-- A former, unreadable, malformed or unfinished store is not settled by the changes API.
do
  local MP, CS, a, _, baseline, independent = newWorld()
  local changes = { { section = "craft", key = "name", op = "set", value = "Updated" } }
  write(a, 'return { craft = { name = "Alpha" }, battery = { pack = 5100 } }\n-- generation 2 .\n')
  local ok = modelChanges().applyChanges(A, baseline, changes, "connected", a)
  local after = independent(a)
  check(ok and after.craft.name == "Updated" and after.battery.pack == 5100 and after.inflight.step == 5,
    "valid incomplete schema keeps existing values and supplies declared defaults")
  MP, CS, a, _, baseline = newWorld()
  local malformed = "return { craft = {"
  write(a, malformed)
  local reason
  ok, reason = modelChanges().applyChanges(A, baseline, changes, "connected", a)
  check(ok == false and reason == "unread" and bytes(a) == malformed, "malformed file is refused without repair")
  MP, CS, a, _, baseline = newWorld()
  assert(os.remove(a))
  local former = CS.legacyPath(a)
  write(former, "[craft]\nname = Alpha\n")
  ok, reason = modelChanges().applyChanges(A, baseline, changes, "connected", a)
  check(ok == false and reason == "unread" and bytes(a) == nil and bytes(former) ~= nil, "former file is left for the connection loader")
  MP, CS, a, _, baseline = newWorld()
  assert(os.remove(a))
  local unfinished = 'return { craft = { name = "Alpha" } }\n-- generation 2 .\n'
  write(a .. ".tmp", unfinished)
  -- It is whole and only lacks its name. Refused, every further Save would say that the settings could not be
  -- read, until the next connection; the save gives it its name before it writes.
  ok, reason = modelChanges().applyChanges(A, baseline, changes, "connected", a)
  check(ok == true and independent(a).craft.name == "Updated" and bytes(a .. ".tmp") == nil,
    "an unfinished file is finished by the next save of the connected model", reason)
  -- Every point of that save can be the last: one whole file with the old or the new name stays.
  local stops, lost, at = 0, 0, 1
  while true do
    MP, CS, a, _, baseline, independent = newWorld()
    assert(os.remove(a))
    write(a .. ".tmp", unfinished)
    CS.allowMigration(false)
    local writer, hit, n = modelChanges(), false, 0
    pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == at then hit = true debug.sethook() error("CPU limit", 0) end
      end, "", 1)
      writer.applyChanges(A, baseline, changes, "connected", a)
      debug.sethook()
    end)
    debug.sethook()
    if not hit then break end
    stops = stops + 1
    local kept = MP.loadByMcuId(A, true)
    local name = kept and kept.craft and kept.craft.name
    if kept.loadError ~= nil or (name ~= "Alpha" and name ~= "Updated") then lost = lost + 1 end
    at = at + 3
  end
  check(stops > 100 and lost == 0, "a stopped finish loses no settings: " .. lost .. " of " .. stops)
  MP, CS, a, _, baseline = newWorld()
  assert(os.remove(a))
  ok, reason = modelChanges().applyChanges(A, baseline, changes, "connected", a)
  check(ok == false and reason == "unread" and bytes(a) == nil, "missing file is left for the connection loader")
end

-- A CPU stop at any line of the actual setter may leave only the session updated. It must not
-- leave only the runtime updated, and a same-ID publish must keep the new session table.
do
  local _, _, a, _, baseline = newWorld()
  _G.__rfsuite_msp_runtime_module = nil
  local Runtime = assert(loadfile("src/rfsuite/tasks/msp/runtime.lua"))()
  local state, session = Runtime.getState(), _G.rfsuite.session
  local publish
  for index = 1, 50 do
    local name, value = debug.getupvalue(Runtime.pump, index)
    if name == "publish" then publish = value; break end
  end
  assert(type(publish) == "function", "runtime publish entry not found")
  local fresh = { craft = { name = "Renamed" } }
  local stops, sessionOnly = 0, 0
  for cut = 1, 12 do
    state.values.mcuId = A
    state.values.modelPreferences, state.values.modelPreferencesFile = baseline, a
    session.mcu_id, session.modelPreferences, session.modelPreferencesFile = A, baseline, a
    local count = 0
    debug.sethook(function()
      if debug.getinfo(2, "f").func == Runtime.setModelPreferences then
        count = count + 1
        if count == cut then error("CPU limit", 0) end
      end
    end, "l")
    local completed = pcall(Runtime.setModelPreferences, fresh, a)
    debug.sethook()
    if not completed then stops = stops + 1 end
    check(not (state.values.modelPreferences == fresh and session.modelPreferences ~= fresh), "runtime never publishes before the session at cut " .. cut)
    if session.modelPreferences == fresh and state.values.modelPreferences ~= fresh then
      sessionOnly = sessionOnly + 1
      publish()
      check(session.modelPreferences == fresh, "same-ID publish keeps the fresh session at cut " .. cut)
    end
  end
  check(stops > 0 and sessionOnly > 0, "setter stop sweep reaches a partial publication")
  _G.__rfsuite_msp_runtime_module = nil
end

local function legacyWorld()
  local MP, _, a, _, baseline, independent = newWorld()
  baseline.model.previous_name = "Old radio name"
  assert(MP.saveByMcuId(A, baseline))
  baseline = MP.loadByMcuId(A, true)
  local session = _G.rfsuite.session
  session.modelPreferences = baseline
  session.modelName = "Alpha"
  _G.rfsuite.preferences.general = { syncname = true }
  Stubs.modelInfo.name = "Alpha"
  local function connect()
    local task = assert(loadfile("src/rfsuite/tasks/events/onconnect/tasks/model_name_sync.lua"))()
    task.wakeup()
    check(task.isComplete(), "name synchronization completes")
    return task
  end
  return MP, a, baseline, independent, session, connect
end

-- A former temporary rename is still in the board's file after a marked connected read.
-- Restore it, let the pilot rename the radio model, then connect to the same craft again.
do
  local MP, a, baseline, independent, session, connect = legacyWorld()
  baseline.loadError = "older than the file"
  local before = bytes(a)
  connect()
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  check(names.restore() == "Old radio name" and Stubs.modelInfo.name == "Old radio name",
    "an actual outstanding legacy temporary rename is restored")
  check(bytes(a) == before, "marked model file is preserved")
  Stubs.modelInfo.name = "New radio name"
  session.modelPreferences = MP.loadByMcuId(A, true)
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  connect()
  check(Stubs.modelInfo.name == "Alpha", "a later valid connection synchronizes its craft name")
  check(names.pending() == "New radio name", "stale legacy name does not replace the pilot's new name")
  for _ = 1, 11 do Stubs.tick() end
  check(names.restore() == "New radio name" and Stubs.modelInfo.name == "New radio name",
    "the second disconnect restores the pilot's new name")
  local stored = independent(a)
  check(not stored.model.previous_name or stored.model.previous_name == "", "settled legacy key is removed")
  check(stored.battery.pack == 5000, "legacy clear preserves a newer unrelated stored choice")
end

-- A genuinely outstanding rename across an update is still migrated. The accepted scalar
-- clear publishes the fresh table and advances the generation used by a following legacy save.
do
  local MP, a, baseline, independent, session, connect = legacyWorld()
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  local published
  _G.__rfsuite_msp_runtime_module = {
    getState = function() return { values = { mcuId = A } } end,
    setModelPreferences = function(fresh, path)
      session.modelPreferences, session.modelPreferencesFile = fresh, path
      published = fresh
    end
  }
  connect()
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  check(names.pending() == "Old radio name", "outstanding temporary name has a new durable per-radio record")
  names.invalidate()
  check(names.restore() == "Old radio name", "fresh per-radio store restores the original name")
  check(published == session.modelPreferences and published ~= baseline and baseline.loadError ~= nil,
    "legacy clear publishes the fresh table and invalidates the old one")
  local after = independent(a)
  check(after.model.previous_name == nil and after.battery.pack == 5000, "legacy clear deletes only the captured scalar")
  local gen = generation(a)
  check(MP.saveByMcuId(A, published) and generation(a) == gen + 1 and independent(a).battery.pack == 5000,
    "following whole-file save retains the merged settings and advances the observed generation")
  _G.__rfsuite_msp_runtime_module = nil
end

-- A newer same-key value must not be deleted and a per-radio pending restore remains authoritative.
do
  local _, a, baseline, independent, session, connect = legacyWorld()
  local newer, store = independent(a)
  newer.model.previous_name = "Externally recorded"
  assert(store:save(a, newer))
  local before = bytes(a)
  Stubs.modelInfo.name = "Pilot current name"
  connect()
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  check(names.pending() == "Pilot current name" and bytes(a) == before and baseline.loadError ~= nil,
    "newer legacy scalar is not deleted or used to rename the pilot's current model")
  session.modelName = "New craft name"
  connect()
  check(Stubs.modelInfo.name == "New craft name" and names.pending() == "Pilot current name",
    "existing per-radio pending record survives a changed craft name")
  check(names.restore() == "Pilot current name", "independent pending record restores the pilot's name")
end

-- A refused write with an accepted baseline leaves the card unchanged, and an actual stop
-- after file commit but before the task can adopt the result blocks a later stale whole-file save.
for _, stopAfterSave in ipairs({ false, true }) do
  local MP, a, baseline, independent, _, connect = legacyWorld()
  local CS = _G.rfsuite.require("lib/config_store.lua")
  local methods = getmetatable(CS.new({}))
  local save = methods.save
  local before = bytes(a)
  local reached = false
  methods.save = function(self, path, prefs, opts)
    if path == a and not stopAfterSave then reached = true; return false, "io" end
    local ok, err = save(self, path, prefs, opts)
    if path == a and ok then reached = true; error("CPU limit", 0) end
    return ok, err
  end
  connect()
  methods.save = save
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  names.invalidate()
  check(reached and names.restore() == "Old radio name", "durable restore survives legacy clear refusal or interruption")
  if stopAfterSave then
    local committed = bytes(a)
    check(independent(a).model.previous_name == nil and baseline.loadError ~= nil,
      "interrupted clear was durable before publication")
    check(MP.saveByMcuId(A, baseline) == false and bytes(a) == committed,
      "stale whole-file save cannot undo the interrupted clear")
  else
    check(bytes(a) == before and baseline.model.previous_name == "Old radio name" and baseline.loadError == nil,
      "refused legacy clear leaves caller and card unchanged")
  end
end

-- A UID publication interrupted between boards must not turn a former board's legacy name
-- into a restore for the radio model that is now connected elsewhere.
for _, wrongPath in ipairs({ false, true }) do
  local MP, a, _, _, session, connect = legacyWorld()
  local before = bytes(a)
  if wrongPath then session.modelPreferencesFile = MP.buildPath(B) end
  local pending = wrongPath and A or B
  _G.__rfsuite_msp_runtime_module = { getState = function() return { values = { mcuId = pending } } end }
  connect()
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  check(names.pending() == nil and bytes(a) == before and Stubs.modelInfo.name == "Alpha",
    "conflicting identity or path refuses the old board's legacy record")
  _G.__rfsuite_msp_runtime_module = nil
end

finish()
