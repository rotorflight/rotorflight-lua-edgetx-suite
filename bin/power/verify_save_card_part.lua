-- Battery and SmartFuel save two parts: the model's settings on the SD card and the flight controller's
-- settings over MSP. Each part is judged by its own state: a part that did not change is not written, a card
-- part that cannot be written ends the save before anything goes to the flight controller, and a flight
-- controller part that is refused after the card part was stored says so.
-- Run from the repository root: lua5.3 bin/power/verify_save_card_part.lua [--self-test]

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

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

local BATTERY, SMARTFUEL, UID, EEPROM = 32, 0x4000, 160, 250
local BATTERY_WRITE, SMARTFUEL_WRITE, PROFILE_WRITE = 33, 0x4001, 176
-- Byte positions in the write payloads: the reserve and the first capacity of MSP_SET_BATTERY_CONFIG,
-- the mode and the sag gain of MSP2_SET_SMARTFUEL_CONFIG.
local AT_RESERVE, AT_CAPACITY0 = 15, 16
local AT_MODE, AT_SAG = 1, 4
local SMARTFUEL_RECORD = { 1, 20, 60, 30 }

local SENTENCE = {
  -- A changed card part that could not be written: nothing goes to the flight controller.
  card_failed = "Nothing was sent to the flight controller: the settings file could not be written to the SD card",
  -- A board without an id: the card part is skipped, the flight controller's part goes out (as on master).
  no_id = "Model settings not saved: Connect the flight controller to save this model's settings",
  -- The card part was stored and the flight controller's part was refused before anything was sent.
  card_only = "The model's SD-card settings were saved; the flight controller's were not"
}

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

-- Sets the upvalue `wanted` of `fn` (or of a closure it holds), whether it is set yet or not.
local function replace(fn, wanted, value, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return false end
  seen[fn] = true
  local nested = {}
  for i = 1, 250 do
    local name, held = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then
      debug.setupvalue(fn, i, value)
      return true
    end
    if type(held) == "function" then nested[#nested + 1] = held end
  end
  for i = 1, #nested do
    if replace(nested[i], wanted, value, seen) then return true end
  end
  return false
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
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 100, -60
  pushFrame()
  w.widget.refresh(w.widget, 0)
end

local function run(n, stop)
  for _ = 1, n do
    pass()
    if stop and stop() then return true end
  end
  return false
end

local function session() return _G.rfsuite.session end

local cardOpen = io.open
local function bytes(path)
  local f = assert(cardOpen(path, "rb"))
  local text = f:read("*a")
  f:close()
  return text
end

local function modelStore() return _G.rfsuite.require("lib/model_preferences.lua") end

-- One flight controller on the link. `w.mute[cmd]` true for a request it never answers.
local function newWorld()
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  w = { cycle = 0, log = {}, mute = {}, cardWrites = 0, board = {
    [BATTERY] = copy(FC.replies[BATTERY]), [SMARTFUEL] = copy(SMARTFUEL_RECORD) } }
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end

  local publish, written = _G.setTelemetryValue, {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value written[name] = true end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    if name == "RQly" or name == "1RSS" then return v, true end
    return v, written[name] == true
  end
  _G.getRSSI = function() return 90, 45, 42 end

  FC.dynamicReply = function(cmd, data)
    local sent = copy(data)
    w.log[#w.log + 1] = { at = w.cycle, cmd = cmd, bytes = sent }
    local read = cmd == BATTERY_WRITE and BATTERY or cmd == SMARTFUEL_WRITE and SMARTFUEL or nil
    if read then w.board[read] = copy(sent) end
    return w.board[cmd] or FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      muted = w.mute[cmd] == true
    end
    if muted then return true end
    return toBoard(frameType, p)
  end

  -- Every write the card is asked for under this model's id is counted; `w.refuseWrites` makes the card
  -- refuse it, as a full or write-protected card does.
  io.open = function(path, mode)
    if w.id and type(mode) == "string" and string.sub(mode, 1, 1) == "w"
      and string.find(path, w.id, 1, true) then
      w.cardWrites = w.cardWrites + 1
      if w.refuseWrites then return nil, "card refused write" end
    end
    return cardOpen(path, mode)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
end

-- The model's file as a pilot's card holds it. `mirror` puts SmartFuel values in it that differ from the
-- flight controller's, as a card written by an older save does.
local function seed(mirror)
  local id = {}
  for i = 1, 12 do id[i] = string.format("%02x", FC.replies[UID][i]) end
  w.id = table.concat(id)
  local store = modelStore()
  local prefs = store.loadByMcuId(w.id, true)
  prefs.battery = {
    flighttime = 300, alert_type = 1, becalertvalue = 65, rxalertvalue = 75,
    consumption_warning_percentage = 39, smartfuel_model_type = 1, smartfuel_source = 1,
    calc_local = 1, smartfuel_publish = true
  }
  if mirror then
    prefs.battery.voltage_drop_rate, prefs.battery.charge_drop_rate, prefs.battery.sag_gain = 99, 99, 99
  end
  prefs.craft = { name = "Pilot" }
  assert(store.saveByMcuId(w.id, prefs))
  w.path = store.buildPath(w.id)
  w.before = bytes(w.path)
  w.cardWrites = 0
  os.remove(store.reloadRequestPath(store.getUserRoot(w.id)))
end

local function held() return assert(load(bytes(w.path)))() end

local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do if not same(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

-- The file as it was seeded, with only `battery` keys changed as given: a card write keeps everything else.
local function onlyChanged(changes)
  local expected = assert(load(w.before))()
  for key, value in pairs(changes) do expected.battery[key] = value end
  return same(held(), expected)
end

local function openPage(name)
  local host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  assert(host.request(w.widget, "setup_power_" .. name .. "_page", true), "tool refused " .. name)
  assert(run(60, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "tool did not open")
  w.home = w.widget._toolHost.home
  w.page = assert(find(w.home.run, "getActivePageModule") or find(w.home.init, "getActivePageModule"))()
  assert(w.page.canSave() or run(300, w.page.canSave), "FC record was never ready")
end

-- `withId` false: the board never answers its id, so the model's file cannot be named.
local function start(name, opts)
  opts = opts or {}
  newWorld()
  seed(opts.mirror)
  if opts.withId == false then
    w.mute[UID] = true
    assert(run(900, function() return session().modelPreferencesResolved == true end), "connect did not resolve without an id")
    run(100)
  else
    assert(run(600, function() return session().mcu_id == w.id end), "board ID did not arrive")
  end
  openPage(name)
  run(10)
end

local function pipeline() return _G.rfsuite.require("tasks/msp/save_pipeline.lua") end

local function edit(setter, value, index)
  local get = assert(find(w.page.build, setter), setter)
  local set = index and get(index) or get()
  set(value)
end

-- One Save press. Returns what the page answered, the notice it reported, and the writes and commits that
-- reached the flight controller, with the last payload of `write`. A save the flight controller does not
-- confirm is run until its outcome stands, and the outcome is read away, as the pilot does.
local function press(write)
  local reports = {}
  local logMark = #w.log
  local cardBefore = w.cardWrites
  local ok = w.page.onSave({ reportSave = function(outcome) reports[#reports + 1] = outcome end })
  local p = pipeline()
  run(3000, function() return not p.isActive() or p.hasOutcome() end)
  local outcome = p.hasOutcome() and p.getProgress() or nil
  if p.hasOutcome() then p.dismiss() end
  run(5)
  -- Every settings write this page can send counts, from the press on.
  local sent, writes, commits, anyWrites = nil, 0, 0, 0
  for index, entry in ipairs(w.log) do
    if index > logMark then
      if entry.cmd == write then
        writes = writes + 1
        sent = entry.bytes
      end
      if entry.cmd == BATTERY_WRITE or entry.cmd == SMARTFUEL_WRITE or entry.cmd == PROFILE_WRITE then
        anyWrites = anyWrites + 1
      end
      if entry.cmd == EEPROM then commits = commits + 1 end
    end
  end
  return {
    ok = ok, report = reports[#reports], reports = reports, sent = sent, writes = writes, commits = commits,
    anyWrites = anyWrites, card = w.cardWrites - cardBefore, saved = outcome and outcome.saved == true,
    finished = outcome ~= nil
  }
end

-- Exactly one notice, and it is this sentence.
local function said(r, sentence)
  return #r.reports == 1 and r.report.ok ~= true and r.report.message == sentence
end

local function message(r)
  if #r.reports == 0 then return "no notice" end
  local out = {}
  for i, report in ipairs(r.reports) do out[i] = tostring(report.message) end
  return #r.reports .. " notice(s): " .. table.concat(out, " | ")
end

local function u16(bytes, at) return bytes and ((bytes[at] or 0) | ((bytes[at + 1] or 0) << 8)) end

-- 1. The reserve is edited; the card stores it and the flight controller does not confirm. The card then
-- refuses writes, and Save is pressed again: the flight controller gets the reserve, the card is not asked
-- again (it holds the value already), and no warning stands.
local function case1()
  start("battery")
  edit("getReserveSetter", 42)
  w.mute[BATTERY_WRITE] = true
  local first = press(BATTERY_WRITE)
  check(first.card >= 1 and held().battery.consumption_warning_percentage == 42,
    "case 1: the first Save stores the reserve on the card", held().battery.consumption_warning_percentage)
  check(first.ok == true and first.finished and not first.saved,
    "case 1: the first Save started and the flight controller did not confirm it (control)")
  w.mute[BATTERY_WRITE] = nil
  w.refuseWrites = true
  local again = press(BATTERY_WRITE)
  check(again.card == 0, "case 1: the second Save does not write the card again", again.card .. " card writes")
  check(again.writes == 1 and again.sent and again.sent[AT_RESERVE] == 42 and again.commits == 1,
    "case 1: the second Save sends the reserve to the flight controller",
    again.writes .. " writes, reserve " .. tostring(again.sent and again.sent[AT_RESERVE]))
  check(again.saved, "case 1: the second Save is confirmed")
  check(#again.reports == 0, "case 1: no notice of the page's own", message(again))
end

-- 2. SmartFuel: the sag gain is edited and the card refuses the write. Nothing goes to the flight
-- controller, the pilot reads one sentence, and the session keeps what the card holds. Save again with the
-- card answering: the card gets all three values and the flight controller its part.
local function case2()
  start("smartfuel")
  edit("getSagSetter", 77)
  w.refuseWrites = true
  local before = session().modelPreferences.battery
  local sagBefore = before.sag_gain
  local first = press(SMARTFUEL_WRITE)
  check(first.anyWrites == 0 and first.commits == 0, "case 2: nothing is sent while the card refuses", first.anyWrites .. " writes")
  check(first.card >= 1, "case 2: the card was asked to store the part (control)", first.card)
  check(said(first, SENTENCE.card_failed), "case 2: one sentence says the card write failed", message(first))
  check(first.ok == false, "case 2: the page answers the Save as not done")
  check(session().modelPreferences.battery.sag_gain == sagBefore,
    "case 2: the session keeps the card's value", session().modelPreferences.battery.sag_gain)
  check(bytes(w.path) == w.before, "case 2: the file is unchanged")
  w.refuseWrites = nil
  local again = press(SMARTFUEL_WRITE)
  local card = held().battery
  check(again.card >= 1 and card.sag_gain == 77 and card.voltage_drop_rate == 20 and card.charge_drop_rate == 60,
    "case 2: the second Save writes the card's part again",
    tostring(card.voltage_drop_rate) .. "/" .. tostring(card.charge_drop_rate) .. "/" .. tostring(card.sag_gain))
  check(again.writes == 1 and again.sent and again.sent[AT_SAG] == 77 and again.sent[AT_MODE] == 1
    and again.sent[2] == 20 and again.sent[3] == 60 and again.saved,
    "case 2: and the flight controller gets the sag gain beside its own values", again.writes .. " writes")
  check(session().modelPreferences.battery.sag_gain == 77, "case 2: the session holds what the card holds now")
end

-- 3. Only a capacity changes, and the card refuses writes: the flight controller's part goes out and the
-- card is not asked.
local function case3()
  start("battery")
  edit("getCapacitySetter", 2222, 1)
  w.refuseWrites = true
  local r = press(BATTERY_WRITE)
  check(r.card == 0, "case 3: a flight-controller-only Save does not write the card", r.card .. " card writes")
  check(r.writes == 1 and u16(r.sent, AT_CAPACITY0) == 2222 and r.saved,
    "case 3: the capacity goes out", r.writes .. " writes")
  check(#r.reports == 0, "case 3: no notice of the page's own", message(r))
  check(bytes(w.path) == w.before, "case 3: the file is unchanged")
end

-- 4. A board without an id: the flight controller's part goes out. The card's sentence stands only where a
-- card value was changed.
local function case4()
  start("battery", { withId = false })
  edit("getCapacitySetter", 2222, 1)
  local r = press(BATTERY_WRITE)
  check(r.writes == 1 and u16(r.sent, AT_CAPACITY0) == 2222 and r.saved, "case 4a: without an id the capacity goes out", r.writes .. " writes")
  check(#r.reports == 0, "case 4a: no card sentence when no card value changed", message(r))
  start("battery", { withId = false })
  edit("getReserveSetter", 42)
  r = press(BATTERY_WRITE)
  check(r.writes == 1 and r.sent and r.sent[AT_RESERVE] == 42 and r.saved,
    "case 4b: without an id the reserve goes to the flight controller", r.writes .. " writes")
  check(said(r, SENTENCE.no_id), "case 4b: the card's sentence when its value changed", message(r))
end

-- 5. The reserve and a capacity change, and the card refuses the write: nothing is sent, one sentence,
-- and neither the session's record nor the model's settings take the values.
local function case5()
  start("battery")
  edit("getReserveSetter", 42)
  edit("getCapacitySetter", 2222, 1)
  w.refuseWrites = true
  local record = session().battery_config
  check(type(record) == "table", "case 5: the session holds the board's record before the Save (control)")
  local capacityBefore = record and record.batteryCapacity_0
  local reserveBefore = session().modelPreferences.battery.consumption_warning_percentage
  local r = press(BATTERY_WRITE)
  check(r.anyWrites == 0 and r.commits == 0, "case 5: nothing is sent", r.anyWrites .. " writes")
  check(r.ok == false, "case 5: the page answers the Save as not done")
  check(said(r, SENTENCE.card_failed), "case 5: one sentence says the card write failed", message(r))
  check(session().modelPreferences.battery.consumption_warning_percentage == reserveBefore,
    "case 5: the session's settings keep the card's reserve", session().modelPreferences.battery.consumption_warning_percentage)
  check(type(session().battery_config) == "table" and session().battery_config.batteryCapacity_0 == capacityBefore,
    "case 5: the session's record keeps the board's capacity", session().battery_config and session().battery_config.batteryCapacity_0)
  check(bytes(w.path) == w.before, "case 5: the file is unchanged")
end

-- 6. SmartFuel: only the firmware source changes, the card holds older tuning values than the flight
-- controller, and the card refuses writes: the flight controller's part goes out and the card is not asked.
local function case6()
  start("smartfuel", { mirror = true })
  edit("getFirmwareModeSetter", 3)
  w.refuseWrites = true
  local r = press(SMARTFUEL_WRITE)
  check(r.card == 0, "case 6: a mode-only Save does not write the card", r.card .. " card writes")
  check(r.writes == 1 and r.sent and r.sent[AT_MODE] == 3 and r.saved, "case 6: the mode goes out", r.writes .. " writes")
  -- The tuning values sent are the board's own, never the card's older copy.
  check(r.sent and r.sent[2] == SMARTFUEL_RECORD[2] and r.sent[3] == SMARTFUEL_RECORD[3] and r.sent[AT_SAG] == SMARTFUEL_RECORD[4],
    "case 6: the tuning values sent are the flight controller's",
    r.sent and (tostring(r.sent[2]) .. "/" .. tostring(r.sent[3]) .. "/" .. tostring(r.sent[AT_SAG])))
  check(#r.reports == 0, "case 6: no notice of the page's own", message(r))
  check(bytes(w.path) == w.before, "case 6: the file is unchanged")
end

-- 7. The card part is stored and the save pipeline refuses the flight controller's part before sending
-- anything: one sentence says which part was saved, and the outcome is not a success.
local function case7()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    start(name)
    if name == "battery" then edit("getReserveSetter", 42) else edit("getSagSetter", 77) end
    local real = pipeline()
    local starts = 0
    local refusing = setmetatable({ start = function() starts = starts + 1 return false, "payload" end }, { __index = real })
    assert(replace(w.page.onSave, "SavePipeline", refusing), "no SavePipeline upvalue")
    local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
    local card = held().battery
    check(r.anyWrites == 0 and r.commits == 0 and starts == 1, "case 7 " .. name .. ": the pipeline was asked once and nothing reached the flight controller (control)",
      r.anyWrites .. " writes, " .. starts .. " start(s)")
    check((name == "battery" and card.consumption_warning_percentage == 42) or (name == "smartfuel" and card.sag_gain == 77),
      "case 7 " .. name .. ": the card part was stored")
    check(said(r, SENTENCE.card_only), "case 7 " .. name .. ": the notice says the card part was saved and the flight controller's was not", message(r))
    check(r.ok == false, "case 7 " .. name .. ": the page answers the Save as not done")
    replace(w.page.onSave, "SavePipeline", real)
  end
end

-- 8. A board without an id: the reserve is changed and the flight controller confirms it, so the page's edit is
-- done although the card part could not be stored. The board then gives its id and the page shows the
-- model's settings again. A Save that changes only a capacity, with a card that refuses writes, goes out:
-- the card edit the page no longer shows does not hold it back.
local function case8()
  start("battery", { withId = false })
  edit("getReserveSetter", 42)
  local first = press(BATTERY_WRITE)
  check(first.saved and said(first, SENTENCE.no_id), "case 8: the first Save goes to the flight controller with the card's sentence (control)", message(first))
  w.mute[UID] = nil
  check(run(1500, function()
    local now = session().modelPreferences
    return session().mcu_id == w.id and type(now) == "table" and now.loadError == nil
  end), "case 8: the board's id and its settings arrive (control)")
  run(30)
  edit("getCapacitySetter", 2222, 1)
  w.refuseWrites = true
  local r = press(BATTERY_WRITE)
  check(r.card == 0, "case 8: the capacity Save does not write the card", r.card .. " card writes")
  check(r.writes == 1 and u16(r.sent, AT_CAPACITY0) == 2222 and r.saved, "case 8: the capacity goes out", r.writes .. " writes, " .. message(r))
  -- The board keeps the reserve it was sent by the first Save; the card still holds its older one.
  check(r.sent and r.sent[AT_RESERVE] == 42 and held().battery.consumption_warning_percentage == 39,
    "case 8: the capacity Save sends the board's own reserve, not the card's", r.sent and r.sent[AT_RESERVE])
end

-- 9. A board without an id, a card value changed, and the pipeline refuses to start: one notice carries both
-- the pipeline's reason and the card's sentence, as before.
local function case9()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    start(name, { withId = false })
    if name == "battery" then edit("getReserveSetter", 42) else edit("getSagSetter", 77) end
    local real = pipeline()
    local refusing = setmetatable({ start = function() return false, "payload" end }, { __index = real })
    assert(replace(w.page.onSave, "SavePipeline", refusing), "no SavePipeline upvalue")
    local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
    check(said(r, "payload\n" .. SENTENCE.no_id), "case 9 " .. name .. ": one notice with the reason and the card's sentence", message(r))
    replace(w.page.onSave, "SavePipeline", real)
  end
end

-- 10. SmartFuel, a board without an id: the sag gain is changed and the flight controller confirms it. The
-- page keeps showing the flight controller's 77 after the id arrives, so the card still owes it: the next
-- Save, a Firmware Source change, writes the card part. With a card that refuses, that Save ends at the card.
local function case10(refuse)
  local tag = refuse and "case 10b" or "case 10"
  start("smartfuel", { withId = false, mirror = true })
  edit("getSagSetter", 77)
  local first = press(SMARTFUEL_WRITE)
  check(first.saved and said(first, SENTENCE.no_id), tag .. ": the first Save goes to the flight controller with the card's sentence (control)", message(first))
  w.mute[UID] = nil
  check(run(1500, function()
    local now = session().modelPreferences
    return session().mcu_id == w.id and type(now) == "table" and now.loadError == nil
  end), tag .. ": the board's id and its settings arrive (control)")
  run(30)
  check(held().battery.sag_gain == 99, tag .. ": the card still holds its older copy (control)", held().battery.sag_gain)
  edit("getFirmwareModeSetter", 3)
  w.refuseWrites = refuse
  local r = press(SMARTFUEL_WRITE)
  if refuse then
    check(r.anyWrites == 0 and r.commits == 0, tag .. ": nothing is sent while the card refuses the owed part", r.anyWrites .. " writes")
    check(said(r, SENTENCE.card_failed), tag .. ": one sentence says the card write failed", message(r))
    check(r.ok == false and not r.finished, tag .. ": no save outcome stands, so nothing reads as saved")
  else
    check(r.card >= 1 and held().battery.sag_gain == 77 and session().modelPreferences.battery.sag_gain == 77,
      tag .. ": the owed card part is written", tostring(held().battery.sag_gain))
    check(r.writes == 1 and r.sent and r.sent[AT_MODE] == 3 and r.sent[AT_SAG] == 77 and r.saved,
      tag .. ": the mode goes out", r.writes .. " writes, " .. message(r))
  end
end

-- Controls: a Save with nothing refused stores both parts, on both pages.
local function controls()
  start("battery")
  edit("getReserveSetter", 42)
  local r = press(BATTERY_WRITE)
  check(r.writes == 1 and r.sent and r.sent[AT_RESERVE] == 42 and r.saved and held().battery.consumption_warning_percentage == 42,
    "control: battery stores the reserve on both")
  check(onlyChanged({ consumption_warning_percentage = 42 }), "control: battery's card write keeps the rest of the model's file")
  start("smartfuel")
  edit("getSagSetter", 77)
  r = press(SMARTFUEL_WRITE)
  check(r.writes == 1 and r.sent and r.sent[AT_SAG] == 77 and r.saved and held().battery.sag_gain == 77,
    "control: smartfuel stores the sag gain on both")
  check(onlyChanged({ sag_gain = 77, voltage_drop_rate = 20, charge_drop_rate = 60 }),
    "control: smartfuel's card write keeps the rest of the model's file")
end

-- 11. SmartFuel's other two tuning values are card values too: with a card that refuses writes, an edit of
-- either sends nothing. With a card that accepts writes, the edited value goes to both parts.
local function case11()
  for _, setter in ipairs({ "getVoltageSetter", "getChargeSetter" }) do
    start("smartfuel")
    edit(setter, 33)
    w.refuseWrites = true
    local r = press(SMARTFUEL_WRITE)
    check(r.anyWrites == 0 and said(r, SENTENCE.card_failed), "case 11 " .. setter .. ": a refused card write sends nothing", message(r))
  end
  start("smartfuel")
  edit("getVoltageSetter", 33)
  local r = press(SMARTFUEL_WRITE)
  check(r.card >= 1 and held().battery.voltage_drop_rate == 33, "case 11 voltage: the card stores the edited value")
  check(session().modelPreferences.battery.voltage_drop_rate == 33, "case 11 voltage: the session holds the edited value")
  check(r.writes == 1 and r.sent and r.sent[2] == 33 and r.sent[3] == SMARTFUEL_RECORD[3]
    and r.sent[AT_SAG] == SMARTFUEL_RECORD[4] and r.saved, "case 11 voltage: the flight controller gets the edited value")
  check(onlyChanged({ voltage_drop_rate = 33, charge_drop_rate = 60, sag_gain = 30 }),
    "case 11 voltage: the card write keeps the rest of the model's file")
  start("smartfuel")
  edit("getChargeSetter", 33)
  r = press(SMARTFUEL_WRITE)
  check(r.card >= 1 and held().battery.charge_drop_rate == 33, "case 11 charge: the card stores the edited value")
  check(session().modelPreferences.battery.charge_drop_rate == 33, "case 11 charge: the session holds the edited value")
  check(r.writes == 1 and r.sent and r.sent[3] == 33 and r.sent[2] == SMARTFUEL_RECORD[2]
    and r.sent[AT_SAG] == SMARTFUEL_RECORD[4] and r.saved, "case 11 charge: the flight controller gets the edited value")
  check(onlyChanged({ voltage_drop_rate = 20, charge_drop_rate = 33, sag_gain = 30 }),
    "case 11 charge: the card write keeps the rest of the model's file")
end

-- 12. A card edit is dropped with the page's edits: after Reload, or after the page is closed and opened again,
-- a Save that changes only a flight-controller value goes out with a card that refuses writes.
local function case12(name, how)
  local tag = "case 12 " .. name .. " " .. how
  start(name)
  if name == "battery" then edit("getReserveSetter", 42) else edit("getSagSetter", 77) end
  if how == "reload" then
    w.page.onReload()
    run(300, w.page.canSave)
  else
    local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
    Host.abandon(w.widget, "closed")
    check(run(100, function() return not Host.isOpen(w.widget) end), tag .. ": the page is closed (control)")
    openPage(name)
  end
  run(10)
  if name == "battery" then edit("getCapacitySetter", 2222, 1) else edit("getFirmwareModeSetter", 3) end
  w.refuseWrites = true
  local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
  check(r.card == 0 and r.writes == 1 and r.saved, tag .. ": the flight controller's part goes out, the card is not asked",
    r.card .. " card writes, " .. r.writes .. " writes, " .. message(r))
end

local CASES = { controls, case1, case2, case3, case4, case5, case6, case7, case8, case9,
  function() case10(false) end, function() case10(true) end, case11,
  function() case12("battery", "reload") end, function() case12("battery", "reopen") end,
  function() case12("smartfuel", "reload") end }

local function allCases()
  for _, c in ipairs(CASES) do
    c()
    io.open = cardOpen
  end
end

-- Each mutation runs with the other guards still in place.
local function undo(label, path, before, after, runChecks)
  local loadOriginal = loadfile
  local hit = false
  _G.loadfile = function(file, ...)
    local normalized = string.gsub(file, "^%./", "")
    if normalized ~= path then return loadOriginal(file, ...) end
    local source = bytes(file)
    local first, last = string.find(source, before, 1, true)
    assert(first, label .. ": guard not found")
    hit = true
    return load(string.sub(source, 1, first - 1) .. after .. string.sub(source, last + 1), "@" .. file, ...)
  end
  checks, failures = 0, 0
  runChecks()
  io.open = cardOpen
  _G.loadfile = loadOriginal
  assert(hit, label .. ": did not load " .. path)
  print(string.format("self-test %s: %d of %d checks fail", label, failures, checks))
  assert(failures > 0, label .. " did not go red")
end

if arg[1] == "--self-test" then
  local battery = "src/rfsuite/app/pages/setup/power/battery/page.lua"
  local smartfuel = "src/rfsuite/app/pages/setup/power/smartfuel/page.lua"
  undo("battery writes an unchanged card part", battery,
    "if ui.cardDirty then", "if true then", case3)
  undo("smartfuel writes an unchanged card part", smartfuel,
    "if ui.cardDirty then", "if true then", case6)
  undo("battery keeps the stored card part dirty", battery,
    "cardSaved = true", "cardSaved = true; ui.cardDirty = true", case1)
  undo("battery drops the FC reserve edit on card success", battery,
    "cardSaved = true", "cardSaved = true; ui.reserveDirty = false", case1)
  undo("battery refuses the FC part without an id", battery,
    'if errPrefs == "missing_mcu_id" then', "if false then", case4)
  for _, spec in ipairs({ { battery, "battery", case5 }, { smartfuel, "smartfuel", case2 } }) do
    local path, name, refused = spec[1], spec[2], spec[3]
    undo(name .. " edits the session's battery section before writing", path,
      "local settings = {}", "local settings = getBatteryPrefs(session) or {}", refused)
    undo(name .. " edits the session's preferences before writing", path,
      "prefs = {}", "prefs = held", refused)
    undo(name .. " proceeds after card failure", path,
      "\t\t\t\treturn false", "\t\t\t\t-- return false", refused)
    undo(name .. " loses the partial-save notice", path,
      "message = cardSaved", "message = false", case7)
  end
  undo("store writes the original preferences instead of the copy",
    "src/rfsuite/app/pages/setup/power/model_preferences.lua",
    "prefs or session.modelPreferences", "session.modelPreferences", case2)
  undo("smartfuel clears the card edit on failure", smartfuel,
    'logWarn("card settings save failed: " .. tostring(errPrefs))',
    'ui.cardDirty = false; logWarn("card settings save failed: " .. tostring(errPrefs))', case2)
  do
    local newline = string.find(bytes(battery), "\r\n", 1, true) and "\r\n" or "\n"
    undo("battery keeps a discarded card edit dirty after FC confirmation", battery,
      "\t\t\tui.dirty = false" .. newline .. "\t\t\tui.cardDirty = false", "\t\t\tui.dirty = false", case8)
    newline = string.find(bytes(smartfuel), "\r\n", 1, true) and "\r\n" or "\n"
    undo("smartfuel drops a card edit it still shows after FC confirmation", smartfuel,
      "\t\t\tui.dirty = false" .. newline .. "\t\t\tui.runtime.lastSessionSignature",
      "\t\t\tui.dirty = false" .. newline .. "\t\t\tui.cardDirty = false" .. newline .. "\t\t\tui.runtime.lastSessionSignature",
      function() case10(false) end)
  end
  for _, spec in ipairs({ { battery, "battery" }, { smartfuel, "smartfuel" } }) do
    local path, name = spec[1], spec[2]
    undo(name .. " reports the missing-id warning before the pipeline starts", path,
      '.. ": " .. modelSaveReason(ctx and ctx.i18n, errPrefs)',
      [=[.. ": " .. modelSaveReason(ctx and ctx.i18n, errPrefs)
        if ctx and type(ctx.reportSave) == "function" then
          ctx.reportSave({ title = pageText(ctx.i18n, "warning_title", "Warning"), message = cardWarning })
        end
        cardWarning = nil]=], case9)
    undo(name .. " card copy drops the other battery keys", path,
      "for key, value in pairs(getBatteryPrefs(session) or {}) do settings[key] = value end", "", controls)
    undo(name .. " card copy drops the other sections", path,
      "for key, value in pairs(held) do prefs[key] = value end", "", controls)
  end
  for _, setter in ipairs({ "voltage_drop_rate", "charge_drop_rate" }) do
    local newline = string.find(bytes(smartfuel), "\r\n", 1, true) and "\r\n" or "\n"
    undo("smartfuel " .. setter .. " is not a card value", smartfuel,
      "ui.config." .. setter .. " = nextValue" .. newline .. "\t\tui.cardDirty = true",
      "ui.config." .. setter .. " = nextValue", case11)
  end
  for _, spec in ipairs({ { "voltage_drop_rate", 20 }, { "charge_drop_rate", 60 } }) do
    local key, board = spec[1], spec[2]
    local cardAnchor = "settings." .. key .. " = ui.config." .. key
    local payloadAnchor = key .. " = ui.config." .. key .. ","
    local source = bytes(smartfuel)
    for _, anchor in ipairs({ cardAnchor, payloadAnchor }) do
      local first, last = string.find(source, anchor, 1, true)
      assert(first and not string.find(source, anchor, last + 1, true), "expected exactly one anchor: " .. anchor)
    end
    undo("smartfuel card copy keeps the board's " .. key, smartfuel,
      cardAnchor, "settings." .. key .. " = " .. board, case11)
    undo("smartfuel payload keeps the board's " .. key, smartfuel,
      payloadAnchor, key .. " = " .. board .. ",", case11)
  end
  do
    local newline = string.find(bytes(battery), "\r\n", 1, true) and "\r\n" or "\n"
    undo("battery keeps the card edit over Reload", battery,
      "\tui.cardDirty = false" .. newline .. "\tui.profileDirty = false" .. newline .. "\tui.config.editBatteryProfile = nil" .. newline .. "\tensureLoaded()",
      "\tui.profileDirty = false" .. newline .. "\tui.config.editBatteryProfile = nil" .. newline .. "\tensureLoaded()",
      function() case12("battery", "reload") end)
    -- No mutation for onClose's clear: a page closed by the host is loaded afresh when it is opened again, so the
    -- clear cannot be told from that (case 12's reopen leg checks the outcome).
    newline = string.find(bytes(smartfuel), "\r\n", 1, true) and "\r\n" or "\n"
    undo("smartfuel keeps the card edit over Reload", smartfuel,
      "\tui.dirty = false" .. newline .. "\tui.cardDirty = false" .. newline .. "\tqueueSmartfuelRead()",
      "\tui.dirty = false" .. newline .. "\tqueueSmartfuelRead()",
      function() case12("smartfuel", "reload") end)
  end
  undo("battery sends the card's reserve on every Save", battery,
    "elseif batteryConfig.consumptionWarningPercentage == nil then", "else", case8)
  Stubs.releaseCard()
  os.exit(0)
end
allCases()
Stubs.releaseCard()
print(string.format("%d card part checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
