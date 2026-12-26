-- An unread model file must survive a Save, while FC writes still go through.
-- Run from the repository root: lua5.3 bin/power/verify_save_unread_settings.lua [--self-test]

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR = "src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local list = string.sub(package.config, 1, 1) == "\\" and 'dir /b "' or 'ls -1 "'
  local p = assert(io.popen(list .. API_DIR .. '"'))
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

local control = dofile("bin/settings_core/power_control.lua")
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local BATTERY, SMARTFUEL, UID, EEPROM = 32, 0x4000, 160, 250

local PAGES = {
  { name = "alerts", setter = "getFlightTimeSetter", value = 480, saved = { flighttime = 480 } },
  { name = "battery", setter = "reserve", value = 42, write = 33, at = 15,
    saved = { consumption_warning_percentage = 42 } },
  { name = "preferences", setter = "getPublishSetter", value = false, saved = { smartfuel_publish = false } },
  { name = "smartfuel", setter = "sag", value = 77, write = 0x4001, at = 4,
    saved = { voltage_drop_rate = 20, charge_drop_rate = 60, sag_gain = 77 } }
}
local SMARTFUEL_RECORD = { 1, 20, 60, 30 }
local w = nil
local frameId = 0

local function copy(list)
  local out = {}
  for i = 1, #list do out[i] = list[i] end
  return out
end
-- A value held by a closure of the tool, found by its name.
local function find(fn, wanted, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted and value ~= nil then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local function pushFrame()
  frameId = (frameId + 1) & 0xFF
  local f = { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6 }
  for _, b in ipairs({ 0x12, 0x02, 0, 0x10, 0x11, 0x09, 0x60, 0x10, 0x14, 60 }) do f[#f + 1] = b end
  Stubs.pushFrame(0x88, f)
end

local function pass()
  w.cycle = w.cycle + 1
  Stubs.tick()
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = w.linkDown and 0 or 100, w.linkDown and 0 or -60
  if w.linkDown then w.forget() else pushFrame() end
  w.widget.refresh(w.widget, 0)
  if w.linkDown then w.forget() end
end

local function run(n, stop)
  for _ = 1, n do
    pass()
    if stop and stop() then return true end
  end
  return false
end

local function session() return _G.rfsuite.session end

-- One flight controller on the link, and the connect chain as far as its id. `w.board[cmd]` is what it
-- answers, `w.mute[cmd]` true for a request it never gets.
local function newWorld()
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  w = { cycle = 0, log = {}, mute = {}, board = {
    [BATTERY] = copy(FC.replies[BATTERY]), [SMARTFUEL] = copy(SMARTFUEL_RECORD) } }
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end

  local publish, written = _G.setTelemetryValue, {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value written[name] = true end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  w.forget = function() for k in pairs(written) do written[k] = nil end end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    if name == "RQly" or name == "1RSS" then return v, not w.linkDown end
    return v, written[name] == true
  end
  _G.getRSSI = function() return w.linkDown and 0 or 90, 45, 42 end

  FC.dynamicReply = function(cmd, data)
    local sent = copy(data)
    w.log[#w.log + 1] = { at = w.cycle, cmd = cmd, bytes = sent }
    local read = cmd == 33 and BATTERY or cmd == 0x4001 and SMARTFUEL or nil
    if read then w.board[read] = copy(sent) end
    return w.board[cmd] or FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if w.linkDown then return true end
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      muted = w.mute[cmd] == true
    end
    if muted then return true end
    return toBoard(frameType, p)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
end

local sourceRoot = "src/rfsuite/"
local runtimePath = sourceRoot .. "tasks/msp/runtime.lua"
local stopLine
do
  local n = 0
  for line in io.lines(runtimePath) do
    n = n + 1
    if string.find(line, "link.id = state.values.mcuId", 1, true) then stopLine = n end
  end
  assert(stopLine, "UID assignment not found")
end

local cardOpen = io.open
local function bytes(path)
  local f = assert(cardOpen(path, "rb"))
  local text = f:read("*a")
  f:close()
  return text
end

local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do if not same(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function clone(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = clone(v) end
  return out
end

local function modelStore() return _G.rfsuite.require("lib/model_preferences.lua") end

local function seed()
  local id = {}
  for i = 1, 12 do id[i] = string.format("%02x", FC.replies[UID][i]) end
  w.id = table.concat(id)
  local store = modelStore()
  local prefs = store.loadByMcuId(w.id, true)
  prefs.battery = {
    flighttime = 300, alert_type = 1, becalertvalue = 65, rxalertvalue = 75,
    esc_current_limit = 77, esc_current_limit_origin = "hand",
    consumption_warning_percentage = 39, smartfuel_model_type = 1, smartfuel_source = 1,
    calc_local = 1, smartfuel_publish = true
  }
  prefs.dashboard.model_theme_preflight = "system/kept"
  prefs.audio_events = { esc_threshold = 81 }
  prefs.craft = { name = "Pilot" }
  assert(store.saveByMcuId(w.id, prefs))
  w.path = store.buildPath(w.id)
  w.before = bytes(w.path)
  os.remove(store.reloadRequestPath(store.getUserRoot(w.id)))
end

-- Both volume spellings of the file are unreachable, and the card cannot answer a directory probe.
local function guardReads()
  local stat = fstat
  _G.fstat = function(path)
    if w.refuse and path == _G.rfsuite.paths.core then return nil end
    return stat(path)
  end
  io.open = function(path, mode)
    if w.refuse and not w.saving and string.sub(path, -#w.id - 5) == "/" .. w.id .. ".lua" and mode == "r" then
      w.refusals = (w.refusals or 0) + 1
      return nil, "card refused read"
    end
    return cardOpen(path, mode)
  end
end

-- Throw once, into the actual pcall of the store reader or of the late reply.
local function stopAt(where, refuseNext)
  debug.sethook(function(_, line)
    local source = debug.getinfo(2, "S").source
    local hit = where == "id" and line == stopLine and string.find(source, "msp/runtime", 1, true)
      or where == "chunk" and source == "=model preferences"
    if hit then
      debug.sethook()
      w.stopped = true
      w.refuse = refuseNext
      if where == "id" then w.mute[UID] = true end
      error("CPU limit", 0)
    end
  end, "l")
end

local function openPage(spec)
  local host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  assert(host.request(w.widget, "setup_power_" .. spec.name .. "_page", true), "tool refused " .. spec.name)
  assert(run(60, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "tool did not open")
  w.home = w.widget._toolHost.home
  w.page = assert(find(w.home.run, "getActivePageModule") or find(w.home.init, "getActivePageModule"))()
  if spec.write then assert(w.page.canSave() or run(200, w.page.canSave), "FC record was never ready") end
end

local function press(spec)
  local edit = find(w.page.build, spec.setter) or function() return control(w.page.build, spec.setter) end
  edit()(spec.value)
  local report
  local started = w.cycle
  w.saving = true
  assert(loadfile("bin/settings_core/page_host.lua"))()(w.page)
  local ok = w.page.onSave({ reportSave = function(outcome) report = outcome end })
  w.saving = nil
  local sent, writes, commits = nil, 0, 0
  run(300, function()
    for _, entry in ipairs(w.log) do
      if entry.at > started then
        if entry.cmd == spec.write then sent = entry.bytes end
        if entry.cmd == EEPROM then return true end
      end
    end
    return not spec.write
  end)
  for _, entry in ipairs(w.log) do
    if entry.at > started then
      if entry.cmd == spec.write then writes = writes + 1 end
      if entry.cmd == EEPROM then commits = commits + 1 end
    end
  end
  return ok, report, sent, writes, commits
end

local unread = "This model's settings have not been read from the SD card, so they were not saved. Reconnect the flight controller, then open this page again."

-- `writes`: the state may write the card as the tool opened on its own does (lib/config_store.lua
-- allowMigration); the hosted tool's state may not.
local function scenario(spec, case, wait, writes)
  local label = spec.name .. " " .. case .. " +" .. wait .. (writes and ", a state that may write" or "")
  newWorld()
  if writes then _G.rfsuite.require("lib/config_store.lua").allowMigration(true) end
  seed()
  if case == "broken file" or case == "no file" then
    assert(os.remove(w.path))
    if case == "broken file" then
      local f = assert(cardOpen(w.path, "w"))
      f:write("return { battery = {\n-- generation 1 \n")
      f:close()
    end
  end
  guardReads()
  local store = modelStore()
  local loadPrefs = store.loadByMcuId
  w.reads = 0
  store.loadByMcuId = function(...)
    w.reads = w.reads + 1
    return loadPrefs(...)
  end
  if case == "late" or case == "stopped" then
    w.mute[UID] = true
    assert(run(900, function() return session().modelPreferencesResolved == true end), "connect did not resolve without UID")
    run(200)
    openPage(spec)
    stopAt(case == "late" and "id" or "chunk", case == "stopped")
    w.mute[UID] = nil
    assert(run(2500, function() return w.stopped end), "late UID stop was not reached")
    assert(session().mcu_id == w.id or run(10, function() return session().mcu_id == w.id end), "late UID was not published")
  else
    if case == "refused" then w.refuse = true end
    assert(run(600, function() return session().mcu_id == w.id end), "board ID did not arrive")
    openPage(spec)
  end
  run(wait)
  -- The page reads the flight controller once more by itself behind a late id; Save waits for that.
  if case == "stopped" and spec.write and not w.page.canSave() then assert(run(60, w.page.canSave), "the page did not read again") end
  -- The session lost the id and the settings, as a reconnect leaves it, and the MSP runtime still holds the id.
  if case == "runtime id" then session().mcu_id, session().modelPreferences = nil, nil end
  local anew = case == "broken file" or case == "no file"
  local success = case == "control" or anew
  local prefs = session().modelPreferences
  local snapshot = clone(prefs)
  if case == "runtime id" then
    local held = _G.rfsuite.require("tasks/msp/runtime.lua").getState().values.mcuId
    check(session().mcu_id == nil and held == w.id, label .. " the id is the MSP runtime's alone", tostring(held))
  elseif case == "late" then
    check(session().mcu_id == w.id and prefs == nil, label .. " has an ID and no settings")
  elseif not success then
    check((case == "stopped" or w.refusals and w.refusals > 0) and prefs and prefs.loadError ~= nil,
      label .. " settings still marked", prefs and prefs.loadError)
  end
  local ok, report, sent, writes, commits = press(spec)
  local after = bytes(w.path)
  if success then
    local expected = assert(load(w.before))()
    for key, value in pairs(spec.saved) do expected.battery[key] = value end
    local held = assert(load(after))()
    if anew then
      for key, value in pairs(spec.saved) do check(ok and held.battery[key] == value, label .. " stores the page's " .. key, held.battery[key]) end
    else
      check(ok and same(held, expected), label .. " saved only the page's values")
    end
  else
    check(after == w.before, label .. " kept the whole file byte for byte")
    -- After a press the runtime publishes the id and its table again, which is no page's doing.
    check(same(prefs, snapshot) and (prefs ~= nil or case == "runtime id" or session().modelPreferences == nil),
      label .. " left unread session settings alone")
    -- The page names its reason; the host's title says that nothing was saved.
    local expected = unread
    check(report and report.message == expected and not report.ok, label .. " reports unread", report and report.message)
  end
  if spec.write and success then
    check(sent and sent[spec.at] == spec.value and writes == 1 and commits == 1,
      label .. " wrote the edit and committed it on the FC",
      (sent and tostring(sent[spec.at]) or "no payload") .. ", writes " .. writes .. ", commits " .. commits)
  elseif spec.write then
    check(ok == false and writes == 0 and commits == 0, label .. " refused Save and sent nothing to the FC", writes .. " " .. commits)
  elseif not success then
    check(ok == false, label .. " refused Save")
  end
  -- What the notice tells the pilot to do: the link goes and comes back, the page stands open or is opened
  -- again, and the same Save stores.
  if not success and wait == 10 then
    local pipeline = _G.rfsuite.require("tasks/msp/save_pipeline.lua")
    local function idle() return not pipeline.isActive() end
    check(idle() or run(900, idle), label .. " the first Save has ended")
    -- In the mutation that admits an unpublished ID, the erroneous save leaves its terminal
    -- warning awaiting acknowledgement. Record the failed checks above, then clear the notice
    -- as a pilot would so the reconnect assertions still run in that mutation.
    if pipeline.hasOutcome() then pipeline.dismiss() end
    w.refuse, w.mute = nil, {}
    w.linkDown = true
    run(60)
    w.linkDown = nil
    check(run(900, function()
      local now = session().modelPreferences
      return session().mcu_id == w.id and session().fblConnected and session().modelPreferencesResolved and now and now.loadError == nil
    end), label .. " a reconnect reads the settings")
    -- What the notice asks: the page is opened again.
    local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
    if Host.isOpen(w.widget) then Host.abandon(w.widget, "opened again") end
    check(run(100, function() return not Host.isOpen(w.widget) end), label .. " the page is closed")
    openPage(spec)
    if spec.write then run(300, w.page.canSave) end
    run(20)
    check(idle() or run(900, idle), label .. " nothing is being saved after the reconnect")
    local _, _, again, writes2, commits2 = press(spec)
    if spec.write then
      check(again and again[spec.at] == spec.value and writes2 == 1 and commits2 == 1, label .. " and the flight controller gets its part with it",
        "writes " .. writes2 .. ", commits " .. commits2)
    end
    local expected = assert(load(w.before))()
    for key, value in pairs(spec.saved) do expected.battery[key] = value end
    check(same(assert(load(bytes(w.path)))(), expected), label .. " and the Save after it stores only the page's values")
  end
  io.open = cardOpen
end

local function writerChecks()
  newWorld()
  seed()
  for _, input in ipairs({ { "nil" }, { "string", "not settings" }, { "marked", { loadError = false } } }) do
    local ok, reason = modelStore().saveByMcuId(w.id, input[2])
    check(ok == false and reason == "unread", "writer refuses " .. input[1], reason)
    check(bytes(w.path) == w.before, "writer leaves the file unchanged for " .. input[1])
  end
  local ok = modelStore().saveByMcuId(w.id, {})
  check(ok == true and bytes(w.path) ~= w.before, "writer accepts an explicit empty table")
end

local function driveChecks()
  newWorld()
  seed()
  session().mcu_id = w.id
  local drive = _G.rfsuite.require("widgets/dashboard/inflight/drive.lua")
  local ok, reason = drive.saveFlightList("test-list")
  check(ok == false and reason == "unread", "flight list refuses missing settings", reason)
  check(bytes(w.path) == w.before and session().modelPreferences == nil,
    "flight list leaves the file and missing session settings alone")
end

-- The other writers of a model's file, each with no settings in the session and with marked ones: the file stays
-- as it is, and nothing is put into the session in their place.
local function otherWriters()
  for _, marked in ipairs({ false, true }) do
    newWorld()
    seed()
    local label = marked and "marked settings: " or "no settings: "
    local s = session()
    -- This is a genuine pick on the identified board, not a synthetic session ID
    -- with no link yet. The other writers still see the same missing/marked settings.
    assert(run(900, function()
      local state = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
      return s.mcu_id == w.id and state.link and state.link.id == w.id and state.link.cleaned and state.lastConnected
    end), "connection did not identify the model")
    s.mcu_id, s.modelPreferences = w.id, nil
    if marked then s.modelPreferences = modelStore().loadByMcuId("ffffffffffffffffffffffff", true) s.modelPreferences.loadError = "CPU limit" end
    local load = _G.rfsuite.require
    check(load("lib/battery_pick.lua").select(s, "pack-1") == false and s.flightlog.batteryId == "pack-1", label .. "a battery pick stays in this connection")
    load("app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua").remember(s, 120, "am32")
    load("app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua").forget(s, "hand")
    load("widgets/dashboard/inflight/drive.lua").saveFlightList("", { step = 2, step_headspeed = 20 })
    local target = load("app/pages/settings/dashboard/edit_target.lua")
    target.forget()
    local _, prefs = target.current()
    if type(prefs) == "table" then target.save(w.id) end
    check(bytes(w.path) == w.before, label .. "no writer touches the file")
    check(marked or s.modelPreferences == nil, label .. "no writer makes any up")
  end
end

-- The load itself, in a state that may write the card (the tool opened on its own, the background script) and in
-- one that may not (the dashboard): a read stopped at the instruction limit keeps the file and is marked, with the
-- card answering normally after the stop; a broken file and a file missing a key are completed by the load where
-- it may write, and a new model gets its file there.
local function loadChecks()
  for _, writes in ipairs({ true, false }) do
    local tag = writes and "a state that may write: " or "a state that may not write: "
    newWorld()
    seed()
    _G.rfsuite.require("lib/config_store.lua").allowMigration(writes)
    local store = modelStore()
    stopAt("chunk", false)
    local prefs = store.loadByMcuId(w.id, true)
    debug.sethook()
    check(w.stopped and prefs.loadError ~= nil, tag .. "a stopped read is marked")
    check(bytes(w.path) == w.before, tag .. "a stopped read keeps the file")
    local f = assert(cardOpen(w.path, "w")) f:write("return { battery = {\n") f:close()
    prefs = store.loadByMcuId(w.id, true)
    local held = assert(load(bytes(w.path)) or function() end)()
    check(prefs.loadError == nil and (not writes or type(held) == "table"), tag .. "a broken file is not marked" .. (writes and ", and the load writes it anew" or ""))
    local text, cut = string.gsub(w.before, "\n%s*model_theme_inflight = [^\n]*", "")
    assert(cut == 1, "model_theme_inflight not in the file")
    f = assert(cardOpen(w.path, "w")) f:write(text) f:close()
    prefs = store.loadByMcuId(w.id, true)
    held = assert(load(bytes(w.path)))()
    check(prefs.loadError == nil and (held.dashboard.model_theme_inflight ~= nil) == writes, tag .. "a file missing a key " .. (writes and "is completed" or "is left as it is"))
    assert(os.remove(w.path))
    prefs = store.loadByMcuId(w.id, true)
    local made = cardOpen(w.path, "rb")
    if made then made:close() end
    check(prefs.loadError == nil and (made ~= nil) == writes, tag .. "a new model " .. (writes and "gets its file" or "is answered from the defaults"))
  end
end

local function allCases()
  for _, spec in ipairs(PAGES) do
    scenario(spec, "control", 10)
    for _, wait in ipairs({ 0, 1, 2, 10, 300 }) do
      scenario(spec, "stopped", wait)
      scenario(spec, "late", wait)
    end
    -- Battery and SmartFuel decide by the id themselves; the other two pages refuse by their own key there.
    if spec.write then scenario(spec, "runtime id", 10) end
    scenario(spec, "no file", 10)
    scenario(spec, "broken file", 10)
    scenario(spec, "refused", 10)
  end
  for _, spec in ipairs(PAGES) do
    for _, case in ipairs({ "control", "stopped", "late", "refused" }) do scenario(spec, case, 10, true) end
  end
  writerChecks()
  driveChecks()
  -- The model-target module may fail to load for one pass. The flight-list writer must
  -- refuse without changing the model's file, and try loading the module on the next save.
  do
    newWorld()
    seed()
    local s = session()
    s.mcu_id, s.modelPreferences, s.modelPreferencesFile = w.id, modelStore().loadByMcuId(w.id, true), w.path
    local load = _G.rfsuite.require
    local unavailable = true
    _G.rfsuite.require = function(path)
      if path == "lib/settings_core/model_target.lua" and unavailable then return nil end
      return load(path)
    end
    local drive = _G.rfsuite.require("widgets/dashboard/inflight/drive.lua")
    local called, saved, reason = pcall(drive.saveFlightList, "test-list")
    check(called and saved == false and reason == "unavailable", "flight-list writer refuses failed resolver load", reason)
    check(bytes(w.path) == w.before, "failed resolver leaves the flight-list file unchanged")
    unavailable = false
    check(drive.saveFlightList("test-list") == true, "flight-list writer retries the resolver load")
    check(bytes(w.path) ~= w.before, "retried flight-list save reaches the file")
    _G.rfsuite.require = load
  end
  otherWriters()
  loadChecks()
end

-- Each mutation runs with the other guards still in place.
local function undo(label, paths, before, after, runChecks)
  local loadOriginal = loadfile
  local changed = {}
  for _, path in ipairs(paths) do changed[sourceRoot .. path] = false end
  _G.loadfile = function(path, ...)
    local normalized = string.gsub(path, "^%./", "")
    if changed[normalized] == nil then return loadOriginal(path, ...) end
    local source = bytes(path)
    local first, last = string.find(source, before, 1, true)
    assert(first, label .. " guard not found")
    changed[normalized] = true
    return load(string.sub(source, 1, first - 1) .. after .. string.sub(source, last + 1), "@" .. path, ...)
  end
  checks, failures = 0, 0
  runChecks()
  _G.loadfile = loadOriginal
  for path, hit in pairs(changed) do assert(hit, label .. " did not load " .. path) end
  print(string.format("self-test %s: %d of %d checks fail", label, failures, checks))
  assert(failures > 0, label .. " did not go red")
end

if arg[1] == "--self-test" then
  undo("writer accepts unread values", { "lib/model_preferences.lua" },
    'if type(prefs) ~= "table" or prefs.loadError ~= nil then', 'if false then', writerChecks)
  for _, i in ipairs({ 2, 4 }) do
    local spec = PAGES[i]
    undo(spec.name .. " invents missing settings", { "app/pages/setup/power/" .. spec.name .. "/page.lua" },
      'if type(session.modelPreferences) ~= "table" or session.modelPreferences.loadError ~= nil then return nil end',
      'if type(session.modelPreferences) ~= "table" then session.modelPreferences = {} end',
      function()
        scenario(spec, "late", 0)
        scenario(spec, "stopped", 0)
      end)
  end
  for _, i in ipairs({ 2, 4 }) do
    local spec = PAGES[i]
    undo(spec.name .. " sends its part while the model's are not read", { "app/pages/setup/power/" .. spec.name .. "/page.lua" },
      -- The write of the card part resolves the model itself and refuses: past it the flight controller's part goes out.
      'return false, errPrefs, "model"', 'logDebug("unread")',
      function() scenario(spec, "stopped", 0) end)
    undo(spec.name .. " ignores an unpublished id", { "lib/settings_core/model_target.lua" },
      'if type(pending) == "string" and pending ~= "" then reason = "unread" end', 'if false then reason = "unread" end',
      function() scenario(spec, "runtime id", 10) end)
  end
  undo("the load writes over a stopped read", { "lib/model_preferences.lua" },
    "not info.unread and not stopped and", "not info.unread and", loadChecks)
  undo("flight list invents missing settings", { "widgets/dashboard/inflight/drive.lua" },
    'if reason then return false, reason end',
    'if reason == "missing_mcu_id" then return false, reason end; if not prefs then prefs = {} session.modelPreferences = prefs end', driveChecks)
  Stubs.releaseCard()
  os.exit(0)
end
allCases()
Stubs.releaseCard()
print(string.format("%d unread model settings checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)

