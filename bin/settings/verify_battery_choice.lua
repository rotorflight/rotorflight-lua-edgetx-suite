-- The real battery picker, model store, arm/disarm tasks and flight log on the
-- accounting stubs' isolated card. Identity publication windows are controlled.
-- lua5.3 bin/settings/verify_battery_choice.lua
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local armTask = assert(loadfile("src/rfsuite/tasks/events/onarm/tasks/flight_log.lua"))
local disarmTask = assert(loadfile("src/rfsuite/tasks/events/ondisarm/tasks/flight_log.lua"))
local A, B = "0123456789ABCDEF01234567", "FEDCBA9876543210FEDCBA98"
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and ": " .. tostring(detail) or ""))
  end
end

local function newWorld()
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  local CS = _G.rfsuite.require("lib/config_store.lua")
  local FL = _G.rfsuite.require("lib/flight_log.lua")
  -- The accounting stub prices preferences, not flight-log file sizes.
  local stat = fstat
  _G.fstat = function(file)
    if string.find(file, "flight.log", 1, true) or string.find(file, "flight_log", 1, true)
      or string.find(file, "batteries.cfg", 1, true) or file == FL.csvPath() then
      local handle = io.open(file, "rb")
      if not handle then return nil end
      local size = handle:seek("end")
      handle:close()
      return { size = size }
    end
    return stat(file)
  end
  CS.allowMigration(true)
  assert(MP.saveByMcuId(A, { craft = { name = "Alpha" }, flightlog = { battery = "old" } }))
  assert(MP.saveByMcuId(B, { craft = { name = "Bravo" }, flightlog = { battery = "later" } }))
  FL.ensureDir()
  local f = assert(io.open(FL.registryPath(), "w"))
  for _, id in ipairs({ "old", "chosen", "newer", "later" }) do
    io.write(f, "id=" .. id .. ";name=" .. id .. ";cycles=0;models=*\n")
  end
  io.close(f)
  local session = _G.rfsuite.session
  local prefs, path = MP.loadByMcuId(A, true)
  session.mcu_id, session.modelPreferences, session.modelPreferencesFile, session.modelName = A, prefs, path, "Alpha"
  local state = { link = { id = A, up = true, cleaned = true }, values = { mcuId = A }, lastConnected = true,
    lastArmed = false, armedKnown = true }
  _G.__rfsuite_msp_runtime_module = {
    getState = function() return state end,
    setModelPreferences = function(table_, file)
      session.modelPreferences, session.modelPreferencesFile = table_, file
    end
  }
  local BP = _G.rfsuite.require("lib/battery_pick.lua")
  _G.rfsuite.preferences = { flightlog = { enabled = true, min_seconds = 0 } }
  local ticks = 100
  _G.getTime = function() return ticks end
  local world = { BP = BP, MP = MP, CS = CS, FL = FL, session = session, state = state, path = path }
  function world:fresh(id)
    local store = CS.new({ name = "model preferences", schema = MP.MODEL_SCHEMA })
    local file = MP.buildPath(id or A)
    local model, info = store:load(file, { recover = false, legacy = false })
    assert(info.found and not info.error and not info.unread)
    return model, store, file
  end
  function world:external(id, choice, name, set)
    local model, store, file = self:fresh(id)
    if set ~= false then model.flightlog.battery = choice end
    if name then model.craft.name = name end
    assert(store:save(file, model))
  end
  function world:arm()
    state.lastArmed = true
    local task = armTask()
    task.wakeup()
    assert(session.flightlog and session.flightlog.open, "flight record missing")
  end
  function world:land()
    ticks = ticks + 200
    state.lastArmed = false
    local task = disarmTask()
    task.wakeup()
    local rows = {}
    local reader = assert(FL.newReader(FL.csvPath()))
    while not FL.readerStep(reader, 100, function(row) rows[#rows + 1] = row end) do end
    assert(#rows > 0, "flight log row missing")
    return rows[#rows].battery
  end
  function world:fly()
    self:arm()
    return self:land()
  end
  function world:cycles(id)
    return FL.findById(FL.loadRegistry(), id).cycles
  end
  function world:connect(id)
    local loaded, file = MP.loadByMcuId(id, true)
    state.link = { id = id, up = true, cleaned = true }
    state.values.mcuId = id
    session.mcu_id, session.modelPreferences, session.modelPreferencesFile = id, loaded, file
  end
  function world:capture(id)
    if self.BP.captureSelection then return self.BP.captureSelection(session, id) end
  end
  function world:select(id, event)
    return BP.select(session, id, event)
  end
  return world
end

-- The model-target resolver can refuse to load for one pass. Exercise this
-- using a deliberate pick on the actual accepted model file and coherent link.
for _, missing in ipairs({ false, true }) do
  local w = newWorld()
  if missing then
    assert(os.remove(w.path))
    w.CS.allowMigration(false)
    w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
    assert(w.session.modelPreferencesFile == nil and w.session.modelPreferences.modelStoreMissing)
  end
  local otherPath = w.MP.buildPath(B)
  local beforeForm, beforeText = w.CS.whichFile(w.path)
  local otherForm, otherText = w.CS.whichFile(otherPath)
  assert((missing and beforeForm == nil or not missing and beforeForm == "store") and otherForm == "store")
  local original = _G.rfsuite.require
  local refused = 0
  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/model_target.lua" then
      refused = refused + 1
      return nil
    end
    return original(path, ...)
  end
  local called, saved, reason = pcall(w.BP.select, w.session, "chosen")
  _G.rfsuite.require = original
  check(refused > 0 and called, "battery picker gives a controlled refusal when the target resolver cannot load")
  check(saved == false, "battery picker does not report a stored choice")
  check(reason == "unavailable", "battery picker explains missing resolver", reason)
  check(w.session.flightlog and w.session.flightlog.batteryId == "chosen", "the refused pick still belongs to this connection")
  local afterForm, afterText = w.CS.whichFile(w.path)
  local otherAfterForm, otherAfterText = w.CS.whichFile(otherPath)
  check(afterForm == beforeForm and afterText == beforeText and otherAfterForm == otherForm and otherAfterText == otherText,
    "both model files unchanged on missing resolver")
  check(w:select("chosen") == true, "battery picker retries the module load on a fresh press")
  check(w:fresh().flightlog.battery == "chosen" and w:fresh(B).flightlog.battery == "later", "retry saves only the current model's choice")
end

-- A genuine refused pick is not the settings in a marked table: it is the event
-- for the next flight. Its choice must not become the durable choice on the card.
do
  local w = newWorld()
  w.session.modelPreferences.loadError = "the file could not be opened"
  local ok = w:select("chosen")
  check(ok == false and w:fresh().flightlog.battery == "old", "unread pick leaves the file untouched")
  local logged = w:fly()
  check(logged == "chosen" and w:cycles("chosen") == 1 and w:cycles("old") == 0,
    "same known-board flight uses the explicitly refused pick", logged)
  check(w:fresh().flightlog.battery == "old", "unread baseline never gets a deferred card write")
  local nextFlight = w:fly()
  check(nextFlight == "old", "the refused event authorizes only its first flight", nextFlight)
end

do
  local w = newWorld()
  w.session.modelPreferences.loadError = "the file could not be opened"
  w:select(nil)
  local logged = w:fly()
  check(logged == "" and w:cycles("old") == 0 and w:fresh().flightlog.battery == "old",
    "explicit no-battery is not the absence of an event", logged)
end

-- No current pick, even though a marked table and the live flight record hold an old choice.
do
  local w = newWorld()
  w.session.flightlog = { batteryId = "old" }
  w.session.modelPreferences.loadError = "older than the file"
  w:external(A, "newer")
  check(w:fly() == "newer", "stale marked table alone never overrides the fresh choice")
end

-- A successfully stored choice is not a refused event. In-flight changes to the store
-- (the previous regression) must still be read on disarm.
do
  local w = newWorld()
  check(w:select("chosen") == true, "control: pick wrote the file")
  w:arm()
  w:external(A, "newer")
  w.session.modelPreferences.loadError = "older than the file"
  check(w:land() == "newer", "saved pick and later unread mark do not override newer file")
end

-- Snapshot the scalar at the deliberate selection, before a delayed response.
do
  local w = newWorld()
  local intent = w:capture("chosen")
  w:external(A, "old", "Newer name")
  local ok = w:select("chosen", intent)
  local card = w:fresh()
  check(ok == true and card.flightlog.battery == "chosen" and card.craft.name == "Newer name",
    "explicit deferred scalar merge preserves unrelated changes", card.craft.name)
end
do
  local w = newWorld()
  local intent = w:capture("chosen")
  w:external(A, "newer", "Newer name")
  -- The runtime may have refreshed its published table between press and response.
  w.session.modelPreferences = w:fresh()
  local ok = w:select("chosen", intent)
  local card = w:fresh()
  check(ok == false and card.flightlog.battery == "newer" and card.craft.name == "Newer name",
    "deferred pick cannot acquire a newer scalar baseline at acknowledgement", card.flightlog.battery)
  check(w:fly() == "newer", "conflict attributes the flight to the newer stored selection")
end

-- A pick is not a substitute for coherent publication of the flight controller ID.
do
  local w = newWorld()
  w.state.values.mcuId = B
  local ok = w:select("chosen")
  check(ok == false and not (w.session.flightlog and w.session.flightlog.batteryId == "chosen"),
    "mixed publication refuses before mutating the live pick")
end

-- A pending press cannot outlive a later press or the flight boundary before its ACK.
do
  local w = newWorld()
  local first = w:capture("chosen")
  local second = w:capture("later")
  local ok = w:select("chosen", first)
  check(ok == false and w:fresh().flightlog.battery == "old", "superseded pending pick cannot write")
  check(w:select("later", second) == true and w:fresh().flightlog.battery == "later", "latest pick writes")
end
do
  local w = newWorld()
  local event = w:capture("chosen")
  w:fly()
  check(w:select("chosen", event) == false and w:fresh().flightlog.battery == "old",
    "late acknowledgement after arm/disarm is not a pick for the next flight")
end

-- The file may have landed just before an instruction stop. The old live table stays
-- marked and a newer accepted value still wins. A stop before the actual save preserves
-- the deliberate one-flight choice after the atomic selection publication.
do
  local w = newWorld()
  local original = w.CS.new
  local stopped = false
  w.CS.new = function(...)
    local store = original(...)
    store.save = function()
      stopped = true
      error("CPU limit")
    end
    return store
  end
  local ok = pcall(w.select, w, "chosen")
  w.CS.new = original
  check(not ok and stopped and w:fresh().flightlog.battery == "old", "control: stop before scalar write")
  check(w:fly() == "chosen" and w:fresh().flightlog.battery == "old", "stopped save retains one-flight attribution")
end
do
  local w = newWorld()
  local original = w.CS.new
  local stopped = false
  w.CS.new = function(...)
    local store = original(...)
    local save = store.save
    store.save = function(self, ...)
      assert(save(self, ...))
      stopped = true
      error("CPU limit")
    end
    return store
  end
  local ok = pcall(w.select, w, "chosen")
  w.CS.new = original
  check(not ok and stopped and w.session.modelPreferences.loadError ~= nil
      and w:fresh().flightlog.battery == "chosen", "control: stop after actual successful scalar write")
  w:arm()
  w:external(A, "newer")
  check(w:land() == "newer", "stopped publication does not turn a successful write into a refused pick")
end

-- A newer accepted file is authoritative at arm even when the link then drops and leaves
-- no UID to read on landing. Explicit stored no-battery must survive the same fallback.
for _, stored in ipairs({ "newer", "" }) do
  local w = newWorld()
  check(w:select("chosen") == true, "control: initial choice stored")
  w:external(A, stored)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  w:arm()
  w.state.link = { up = false }
  w.state.values.mcuId, w.session.mcu_id = nil, nil
  w.session.modelPreferences, w.session.modelPreferencesFile = nil, nil
  check(w:land() == stored, "newer accepted battery at arm survives absent UID on landing")
end
do
  local w = newWorld()
  w.session.modelPreferences.loadError = "the file could not be opened"
  w:select("chosen")
  w:arm()
  w.state.link.id = B
  check(w:land() == "" and w:cycles("chosen") == 0, "link ID publication before values/session refuses stale attribution")
end
do
  local w = newWorld()
  w.session.modelPreferences = w.CS.new({ schema = w.MP.MODEL_SCHEMA }):defaults()
  check(w:select("chosen") == false and w:fresh().flightlog.battery == "old",
    "default table with a named path cannot invent a scalar baseline")
  check(w:fly() == "chosen", "unread baseline in same flight retains the actual deliberate choice")
end
do
  local w = newWorld()
  w.CS.allowMigration(false)
  local f = assert(io.open(w.path, "w"))
  io.write(f, "broken model file\n")
  io.close(f)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  check(w.session.modelPreferencesFile == w.path and not w.session.modelPreferences.modelStoreRead,
    "control: broken file defaults have a path without read provenance")
  check(w:select("chosen") == false and select(2, w.CS.whichFile(w.path)) == "broken model file\n",
    "broken file is not guessed at the deliberate selection")
  w.CS.allowMigration(true)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  check(w.session.modelPreferences.modelStoreRead == true and w:select("chosen") == true
      and w:fresh().flightlog.battery == "chosen", "normal writable repair and deliberate repick still store")
end

-- Captured absence is different from defaults that were never read. Check the real
-- store again before initializing it, including a file created while the ACK was owed.
for _, intervening in ipairs({ false, true }) do
  local w = newWorld()
  assert(os.remove(w.path))
  w.CS.allowMigration(false)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  assert(w.session.modelPreferencesFile == nil and w.session.modelPreferences.modelStoreMissing)
  local event = w:capture("chosen")
  if intervening then assert(w.MP.saveByMcuId(A, { flightlog = { battery = "newer" } })) end
  local saved = w:select("chosen", event)
  check(saved == not intervening and w:fresh().flightlog.battery == (intervening and "newer" or "chosen"),
    "first-model initialization checks the actual absence again")
end
-- A vanished card can make the absence probe answer nil. Require a live card both
-- after scanning the roots and after the candidate root's last pre-write probe.
for _, atCandidate in ipairs({ false, true }) do
  local w = newWorld()
  assert(os.remove(w.path))
  w.CS.allowMigration(false)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  local event = w:capture("chosen")
  local probe, stat = w.CS.whichFile, fstat
  local probes, away = 0, false
  local stopAt = atCandidate and #w.MP.getUserRoots() + 1 or 1
  w.CS.whichFile = function(path)
    probes = probes + 1
    if probes == stopAt then away = true end
    if away then return nil end
    return probe(path)
  end
  _G.fstat = function(path)
    if away and path == _G.rfsuite.paths.core then return nil end
    return stat(path)
  end
  local ok, why = w:select("chosen", event)
  w.CS.whichFile, _G.fstat = probe, stat
  check(probes == stopAt and away and ok == false and why == "unread" and probe(w.path) == nil,
    "first-model initialization refuses a card outage during the absence check")
end
do
  local w = newWorld()
  assert(os.remove(w.path))
  w.CS.allowMigration(false)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  local event = w:capture("chosen")
  local probe = w.CS.whichFile
  local probes, lastProbe = 0, #w.MP.getUserRoots() + 1
  w.CS.whichFile = function(path)
    probes = probes + 1
    if probes == lastProbe then
      local fresh = w.CS.new({ schema = w.MP.MODEL_SCHEMA })
      assert(fresh:save(path, { flightlog = { battery = "newer" } }))
    end
    return probe(path)
  end
  local ok, why = w:select("chosen", event)
  w.CS.whichFile = probe
  check(probes == lastProbe and ok == false and why == "conflict" and w:fresh().flightlog.battery == "newer",
    "candidate root must still be absent immediately before first-model save")
end
do
  local w = newWorld()
  w.session.modelPreferences = w.CS.new({ schema = w.MP.MODEL_SCHEMA }):defaults()
  w.session.modelPreferencesFile = nil
  check(w:select("chosen") == false and w:fresh().flightlog.battery == "old",
    "unread defaults never initialize or replace an existing file")
end

-- A known baseline at the press remains known after an I/O refusal; a later conflicting
-- stored change at disarm supersedes that refused choice. No write is retried.
do
  local w = newWorld()
  local event = w:capture("chosen")
  w.session.modelPreferences.loadError = "the file could not be opened"
  check(w:select("chosen", event) == false, "control: durable choice refused")
  w:arm()
  w:external(A, "newer")
  check(w:land() == "newer" and w:fresh().flightlog.battery == "newer", "known conflict after refusal is preserved")
end
do
  local w = newWorld()
  local event = w:capture("chosen")
  w.state.link.up, w.state.lastConnected = false, false
  check(w:select("chosen", event) == false and w:fresh().flightlog.battery == "old",
    "disconnected acknowledgement cannot consume an earlier press")
end

-- A refused event from an earlier connection may not attach itself to a flight
-- before which either the same board or another board connected.
for _, id in ipairs({ A, B }) do
  local w = newWorld()
  w.session.modelPreferences.loadError = "the file could not be opened"
  w:select("chosen")
  w:connect(id)
  local expected = id == A and "old" or "later"
  local logged = w:fly()
  check(logged == expected, "reconnected board uses its own stored pack", logged)
end

-- A once unidentified choice cannot acquire its identity from a later answer.
do
  local w = newWorld()
  w.state.link.id, w.state.values.mcuId, w.session.mcu_id = nil, nil, nil
  w.session.modelPreferences, w.session.modelPreferencesFile = nil, nil
  local event = w:capture("chosen")
  w:select("chosen", event)
  w.state.link.id, w.state.values.mcuId, w.session.mcu_id = A, A, A
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  check(w:fly() == "old", "a later first UID does not bind an earlier unidentified event")
end

local function landingWithoutIdentity(w)
  w.state.link = { up = false }
  w.state.values.mcuId, w.session.mcu_id = nil, nil
  w.session.modelPreferences, w.session.modelPreferencesFile = nil, nil
  return w:land()
end

-- The conflict read a newer scalar even when the published table remained marked old.
-- Its actual value, including absence and explicitly no battery, is available at this arm.
for _, stored in ipairs({ "newer", "", false }) do
  local w = newWorld()
  local event = w:capture("chosen")
  local value = stored
  if value == false then value = nil end
  w:external(A, value)
  local saved = w:select("chosen", event)
  check(saved == false and w:fresh().flightlog.battery == value and w.session.modelPreferences.loadError ~= nil,
    "control: conflict detected while session table remains old")
  w:arm()
  local logged = landingWithoutIdentity(w)
  check(logged == (value or ""), "observed conflicting value survives loss after the arm", logged)
end

do
  local w = newWorld()
  local event = w:capture("chosen")
  w:external(A, "newer")
  local cutLine, lineNo = nil, 0
  for line in io.lines("src/rfsuite/lib/settings_core/battery_choice.lua") do
    lineNo = lineNo + 1
    if string.find(line, 'choice.outcome, choice.forNextFlight = "conflict", false', 1, true) then cutLine = lineNo; break end
  end
  assert(cutLine)
  debug.sethook(function(_, line)
    local info = debug.getinfo(2, "S")
    if line == cutLine and string.find(info.source, "lib/settings_core/battery_choice.lua", 1, true) then
      debug.sethook()
      error("CPU limit")
    end
  end, "l")
  local ok = pcall(w.select, w, "chosen", event)
  debug.sethook()
  check(not ok and event.observed and event.observed.value == "newer" and event.outcome == "refused",
    "control: stop after conflict observation before outcome publication")
  w:arm()
  check(landingWithoutIdentity(w) == "newer", "stopped conflict publication preserves the actual observation")
end

-- A newer accepted publication has precedence over the earlier conflict observation.
for _, value in ipairs({ "later", "" }) do
  local w = newWorld()
  local event = w:capture("chosen")
  w:external(A, "newer")
  assert(w:select("chosen", event) == false)
  w:external(A, value)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  w:arm()
  check(landingWithoutIdentity(w) == value, "latest accepted published choice wins earlier conflict after loss")
end

-- The observation is consumed by that arm. On a replacement link or a later flight
-- it cannot stand in for the actual current accepted store.
do
  local w = newWorld()
  local event = w:capture("chosen")
  w:external(A, "newer")
  assert(w:select("chosen", event) == false)
  check(w:fly() == "newer", "control: first conflicted flight uses current file")
  w:external(A, "later")
  w:arm()
  check(landingWithoutIdentity(w) == "", "second flight cannot inherit consumed conflict without accepted store")
end
do
  local w = newWorld()
  local event = w:capture("chosen")
  w:external(A, "newer")
  assert(w:select("chosen", event) == false)
  w:connect(B)
  w:arm()
  check(landingWithoutIdentity(w) == "later", "replacement link uses its own accepted choice instead of earlier conflict")
end
do
  local w = newWorld()
  local event = w:capture("chosen")
  w:external(A, "newer")
  assert(w:select("chosen", event) == false)
  w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
  check(w:select("later") == true, "new deliberate pick after conflict stores its own choice")
  w:arm()
  check(landingWithoutIdentity(w) == "later", "a later deliberate selection supersedes conflict before first flight")
end
do
  local w = newWorld()
  w.state.link.id, w.state.values.mcuId, w.session.mcu_id = nil, nil, nil
  w.session.modelPreferences, w.session.modelPreferencesFile = nil, nil
  w:select("chosen")
  check(w:fly() == "chosen", "a never-identified uninterrupted link still records its actual flight pick")
end

Stubs.releaseCard()
-- The model's settings are still in the former file and the widget may not convert it. The pick is stored in the new
-- format, with every setting the former file held, and that file stays. A real one costs too much to read twice.
do
  local function formerWorld(keys)
    local w = newWorld()
    local lines = { "[craft]", "name=Alpha", "[flightlog]", "battery=old", "[inflight]", "step=7", "[battery]" }
    for i = 1, keys do lines[#lines + 1] = "setting_" .. i .. "=" .. i end
    assert(os.remove(w.path))
    w.former = w.CS.legacyPath(w.path)
    w.text = table.concat(lines, "\n") .. "\n"
    local f = assert(io.open(w.former, "w")); io.write(f, w.text); io.close(f)
    w.CS.allowMigration(false)
    w.session.modelPreferences, w.session.modelPreferencesFile = w.MP.loadByMcuId(A, true)
    function w.pick() return w.BP.select(w.session, "chosen", w.BP.captureSelection(w.session, "chosen")) end
    function w.formerText() local h = io.open(w.former, "r") if not h then return nil end local x = io.read(h, 100000) io.close(h) return x end
    return w
  end
  local function counted(fn, at)
    local n, hit, result = 0, false, nil
    pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == at then hit = true debug.sethook() error("CPU limit", 0) end
      end, "", 1)
      result = fn()
      debug.sethook()
    end)
    debug.sethook()
    return n, hit, result
  end
  local w = formerWorld(170)
  check(w.session.modelPreferences.modelStoreFormer == true, "former file: accepted at connect")
  local cost, _, stored = counted(w.pick)
  local model = w:fresh()
  check(stored == true and model.flightlog.battery == "chosen", "former file: the pick is stored")
  check(model.battery.setting_170 == 170 and model.inflight.step == 7 and model.craft.name == "Alpha", "former file: every setting comes along")
  check(w.formerText() == w.text, "former file: it stays as it is")
  check(cost < 20000, "former file of 177 lines: the pick fits one pass", cost)

  -- The pack that is selected already, picked again: nothing is written, so the settings are still those of the former file.
  w = formerWorld(3)
  check(w.BP.select(w.session, "old", w.BP.captureSelection(w.session, "old")) ~= false and io.open(w.path, "r") == nil,
    "former file: the selected pack picked again writes nothing (control)")
  check(w.pick() == true and w:fresh().flightlog.battery == "chosen", "former file: another pack picked behind it is stored")

  w = formerWorld(3)
  local f = assert(io.open(w.path .. ".tmp", "w"))
  io.write(f, 'return { craft = { name = "Newer" }, flightlog = { battery = "old" } }\n-- generation 9 .\n'); io.close(f)
  check(w.pick() == false and io.open(w.path, "r") == nil, "former file: refused beside a newer unfinished file")
  w = formerWorld(3)
  w.session.modelPreferences.modelStoreFormer = nil
  check(w.pick() == false and io.open(w.path, "r") == nil, "former file: refused where the accepted settings are not from it")

  local lost, stops, at = 0, 0, 1
  while true do
    w = formerWorld(12)
    local _, hit = counted(w.pick, at)
    if not hit then break end
    stops = stops + 1
    local now = w.MP.loadByMcuId(A, true)
    local battery = now and now.flightlog and now.flightlog.battery
    if now.loadError ~= nil or now.battery.setting_12 ~= 12 or now.inflight.step ~= 7 or w.formerText() ~= w.text
      or (battery ~= "old" and battery ~= "chosen") then lost = lost + 1 end
    at = at + 23
  end
  check(stops > 200 and lost == 0, "former file: a stopped pick loses no setting", lost .. " of " .. stops)
end

print(string.format("%d battery choice checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
