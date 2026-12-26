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

local control = dofile("bin/settings_core/power_control.lua")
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
  card_failed = "The settings file could not be written to the SD card.",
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
  local stat = fstat
  _G.fstat = function(path)
    if w.refuseReads and path == _G.rfsuite.paths.core then return nil end
    return stat(path)
  end
  io.open = function(path, mode)
    if w.refuseReads and w.id and (mode == nil or string.sub(mode, 1, 1) == "r")
      and string.find(path, w.id, 1, true) then return nil, "card refused read" end
    if w.id and type(mode) == "string" and string.sub(mode, 1, 1) == "w"
      and string.find(path, w.id, 1, true) then
      w.cardWrites = w.cardWrites + 1
      if w.refuseWrites then
        local prefs = session().modelPreferences
        local battery = prefs and prefs.battery
        if battery then
          w.liveAtRefusal = {
            consumption_warning_percentage = battery.consumption_warning_percentage,
            sag_gain = battery.sag_gain
          }
        end
        return nil, "card refused write"
      end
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
  if type(w.page.canSave) == "function" then
    assert(w.page.canSave() or run(300, w.page.canSave), "FC record was never ready")
  end
end

-- `withId` false: the board never answers its id, so the model's file cannot be named.
local function start(name, opts)
  opts = opts or {}
  newWorld()
  seed(opts.mirror)
  if opts.broken then
    local file = assert(cardOpen(w.path, "w"))
    file:write("return { battery = {\n-- generation 1 \n")
    file:close()
  end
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
  local get = find(w.page.build, setter)
  local set = get and get() or control(w.page.build, setter, index)
  set(value)
end

-- One Save press. Returns what the page answered, the notice it reported, and the writes and commits that
-- reached the flight controller, with the last payload of `write`. A save the flight controller does not
-- confirm is run until its outcome stands, and the outcome is read away, as the pilot does.
local function noticeText()
  Stubs.lvgl.trees = {}
  assert(find(w.home.run, "M"), "home module missing").buildUI()
  local out, seen = {}, {}
  local function collect(node)
    if seen[node] then return end
    seen[node] = true
    for _, value in pairs(node) do
      if type(value) == "string" then out[#out + 1] = value
      elseif type(value) == "table" then collect(value) end
    end
  end
  collect(Stubs.lvgl.trees)
  return table.concat(out, "\n")
end

local function press(write, inspectNotice)
  local reports = {}
  local logMark = #w.log
  local cardBefore = w.cardWrites
  assert(loadfile("bin/settings_core/page_host.lua"))()(w.page)
  local ok = w.page.onSave({ reportSave = function(outcome) reports[#reports + 1] = outcome end })
  local p = pipeline()
  run(3000, function() return not p.isActive() or p.hasOutcome() end)
  local outcome = p.hasOutcome() and p.getProgress() or nil
  local notice, lingered
  if inspectNotice and outcome then
    notice = noticeText()
    run(250)
    lingered = p.hasOutcome()
  end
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
    finished = outcome ~= nil, notice = notice, lingered = lingered,
    result = outcome and outcome.result
  }
end

local function shows(r, text)
  return r.notice and string.find(r.notice, text, 1, true) ~= nil
end

local function warnedMissingId(r)
  return r.result and r.result.modelSettingsMissingId == true
    and shows(r, "app.save.model_skipped_id") and shows(r, "app.save.fc_saved_message")
    and shows(r, "app.save.partial_title") and r.lingered and #r.reports == 0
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
  edit("reserve", 42)
  w.mute[BATTERY_WRITE] = true
  local first = press(BATTERY_WRITE, true)
  check(first.card >= 1 and held().battery.consumption_warning_percentage == 42,
    "case 1: the first Save stores the reserve on the card", held().battery.consumption_warning_percentage)
  check(first.ok == true and first.finished and not first.saved,
    "case 1: the first Save started and the flight controller did not confirm it (control)")
  check(shows(first, "app.save.model_saved_fc_not") and shows(first, "app.save.partial_title")
    and not shows(first, "app.save.failed_title") and first.lingered,
    "case 1: terminal notice distinguishes the stored card and failed FC save", first.notice)
  w.mute[BATTERY_WRITE] = nil
  w.refuseWrites = true
  local again = press(BATTERY_WRITE, true)
  check(again.card == 0, "case 1: the second Save does not write the card again", again.card .. " card writes")
  check(again.writes == 1 and again.sent and again.sent[AT_RESERVE] == 42 and again.commits == 1,
    "case 1: the second Save sends the reserve to the flight controller",
    again.writes .. " writes, reserve " .. tostring(again.sent and again.sent[AT_RESERVE]))
  check(again.saved, "case 1: the second Save is confirmed")
  check(shows(again, "app.save.done_message") and shows(again, "app.save.saved_title") and not again.lingered
    and not shows(again, "app.save.partial_title"), "case 1: ordinary success still clears itself", again.notice)
  check(#again.reports == 0, "case 1: no notice of the page's own", message(again))
end

-- 2. SmartFuel: the sag gain is edited and the card refuses the write. Nothing goes to the flight
-- controller, the pilot reads one sentence, and the session keeps what the card holds. Save again with the
-- card answering: the card gets all three values and the flight controller its part.
local function case2()
  start("smartfuel")
  edit("sag", 77)
  w.refuseWrites = true
  local before = session().modelPreferences.battery
  local sagBefore = before.sag_gain
  local first = press(SMARTFUEL_WRITE)
  check(first.anyWrites == 0 and first.commits == 0, "case 2: nothing is sent while the card refuses", first.anyWrites .. " writes")
  check(first.card >= 1, "case 2: the card was asked to store the part (control)", first.card)
  check(w.liveAtRefusal and w.liveAtRefusal.sag_gain == sagBefore,
    "case 2: the live settings do not adopt the new sag gain before a successful card write")
  check(said(first, SENTENCE.card_failed), "case 2: one sentence says the card write failed", message(first))
  check(first.ok == false, "case 2: the page answers the Save as not done")
  check(session().modelPreferences.battery.sag_gain == sagBefore,
    "case 2: the session keeps the card's value", session().modelPreferences.battery.sag_gain)
  check(bytes(w.path) == w.before, "case 2: the file is unchanged")
  w.refuseWrites = nil
  local again = press(SMARTFUEL_WRITE, true)
  local card = held().battery
  check(again.card >= 1 and card.sag_gain == 77 and card.voltage_drop_rate == 20 and card.charge_drop_rate == 60,
    "case 2: the second Save writes the card's part again",
    tostring(card.voltage_drop_rate) .. "/" .. tostring(card.charge_drop_rate) .. "/" .. tostring(card.sag_gain))
  check(again.writes == 1 and again.sent and again.sent[AT_SAG] == 77 and again.sent[AT_MODE] == 1
    and again.sent[2] == 20 and again.sent[3] == 60 and again.saved,
    "case 2: and the flight controller gets the sag gain beside its own values", again.writes .. " writes")
  check(shows(again, "app.save.done_message") and not again.lingered and not shows(again, "app.save.partial_title"),
    "case 2: two stored parts are an ordinary success", again.notice)
  check(session().modelPreferences.battery.sag_gain == 77, "case 2: the session holds what the card holds now")
end

-- 3. Only a capacity changes, and the card refuses writes: the flight controller's part goes out and the
-- card is not asked.
local function case3()
  start("battery")
  edit("capacity", 2222, 1)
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
  edit("capacity", 2222, 1)
  local r = press(BATTERY_WRITE)
  check(r.writes == 1 and u16(r.sent, AT_CAPACITY0) == 2222 and r.saved, "case 4a: without an id the capacity goes out", r.writes .. " writes")
  check(#r.reports == 0, "case 4a: no card sentence when no card value changed", message(r))
  start("battery", { withId = false })
  edit("reserve", 42)
  edit("capacity", 2222, 1)
  r = press(BATTERY_WRITE, true)
  check(r.writes == 1 and r.sent and r.sent[AT_RESERVE] == 42 and r.saved,
    "case 4b: without an id the reserve goes to the flight controller", r.writes .. " writes")
  check(r.sent and u16(r.sent, AT_CAPACITY0) == 2222 and r.commits == 1,
    "case 4b: the other FC edit is also committed despite the missing model id")
  check(r.card == 0 and bytes(w.path) == w.before,
    "case 4b: the card is untouched when its model id is missing")
  check(warnedMissingId(r), "case 4b: the terminal notice says both the FC and card outcomes and stays visible", r.notice)
  for _, name in ipairs({ "battery", "smartfuel" }) do
    start(name)
    if name == "battery" then edit("reserve", 42) else edit("sag", 77) end
    w.mute[EEPROM] = true
    r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE, true)
    check(r.result and r.result.commitSent and not r.saved and r.card >= 1,
      name .. ": the card is stored and the EEPROM confirmation is lost (control)")
    check(shows(r, "app.save.model_saved_fc_unconfirmed") and shows(r, "app.save.not_confirmed_title")
      and not shows(r, "app.save.model_saved_fc_not") and r.lingered,
      name .. ": the terminal notice distinguishes an uncertain FC commit", r.notice)
  end
end

local function casePartialIdentity()
  start("battery")
  edit("reserve", 42)
  w.mute[UID] = true
  local r = press(BATTERY_WRITE, true)
  check(r.card >= 1 and held().battery.consumption_warning_percentage == 42 and r.anyWrites == 0
    and r.result and r.result.reason == "fc_unanswered", "partial identity: card saved and FC refused before writes (control)")
  check(shows(r, "app.save.model_saved_fc_not") and shows(r, "app.save.partial_fc_unanswered")
    and not shows(r, "@i18n(app.save_reason.fc_unanswered)@"), "partial identity: the identity notice preserves the card outcome", r.notice)
  start("smartfuel", { withId = false })
  edit("sag", 77)
  w.mute[SMARTFUEL_WRITE] = true
  r = press(SMARTFUEL_WRITE, true)
  check(r.finished and not r.saved and r.card == 0 and bytes(w.path) == w.before,
    "partial failure without ID: neither part was stored (control)")
  check(r.result and r.result.modelSettingsMissingId and shows(r, "app.save.model_skipped_id")
    and shows(r, "app.save.partial_running") and r.lingered and #r.reports == 0,
    "partial failure without ID: terminal notice retains both reasons", r.notice)
end

-- 5. The reserve and a capacity change, and the card refuses the write: nothing is sent, one sentence,
-- and neither the session's record nor the model's settings take the values.
local function case5()
  start("battery")
  -- The connect task clears the session's record while it reads it itself, right behind the page.
  run(300, function() return session().battery_config ~= nil end)
  edit("reserve", 42)
  edit("capacity", 2222, 1)
  w.refuseWrites = true
  local record = session().battery_config
  check(type(record) == "table", "case 5: the session holds the board's record before the Save (control)")
  local capacityBefore = record and record.batteryCapacity_0
  local reserveBefore = session().modelPreferences.battery.consumption_warning_percentage
  local r = press(BATTERY_WRITE)
  check(r.anyWrites == 0 and r.commits == 0, "case 5: nothing is sent", r.anyWrites .. " writes")
  check(w.liveAtRefusal and w.liveAtRefusal.consumption_warning_percentage == reserveBefore,
    "case 5: the live settings do not adopt the new reserve before a successful card write")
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
  edit("mode", 3)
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
    if name == "battery" then edit("reserve", 42) else edit("sag", 77) end
    local real, starts = pipeline(), 0
    local begin = real.start
    real.start = function() starts = starts + 1 return false, "payload" end
    local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
    local card = held().battery
    check(r.anyWrites == 0 and r.commits == 0 and starts == 1, "case 7 " .. name .. ": the pipeline was asked once and nothing reached the flight controller (control)",
      r.anyWrites .. " writes, " .. starts .. " start(s)")
    check((name == "battery" and card.consumption_warning_percentage == 42) or (name == "smartfuel" and card.sag_gain == 77),
      "case 7 " .. name .. ": the card part was stored")
    -- The host makes "Partly saved" and both sentences of it (bin/settings_core/verify_page_states.lua, "half done").
    check(said(r, "payload") and r.report.other == "model", "case 7 " .. name .. ": the notice says the card part was saved and the flight controller's was not", message(r))
    check(r.ok == false, "case 7 " .. name .. ": the page answers the Save as not done")
    real.start = begin
  end
end

-- 8. A board without an id: the reserve is changed and the flight controller confirms it, so the page's edit is
-- done although the card part could not be stored. The board then gives its id and the page shows the
-- model's settings again. A Save that changes only a capacity, with a card that refuses writes, goes out:
-- the card edit the page no longer shows does not hold it back.
local function case8()
  start("battery", { withId = false })
  edit("reserve", 42)
  local first = press(BATTERY_WRITE, true)
  check(first.saved and warnedMissingId(first), "case 8: the first Save goes to the flight controller with the card's sentence (control)", first.notice)
  w.mute[UID] = nil
  check(run(1500, function()
    local now = session().modelPreferences
    return session().mcu_id == w.id and type(now) == "table" and now.loadError == nil
  end), "case 8: the board's id and its settings arrive (control)")
  run(30)
  edit("capacity", 2222, 1)
  w.refuseWrites = true
  local r = press(BATTERY_WRITE)
  check(r.card == 0, "case 8: the capacity Save does not write the card", r.card .. " card writes")
  check(r.result and not r.result.modelSettingsSaved, "case 8: and does not say that it had a part for the card")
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
    if name == "battery" then edit("reserve", 42) else edit("sag", 77) end
    local real = pipeline()
    local begin = real.start
    real.start = function() return false, "payload" end
    local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
    check(said(r, "payload") and r.report.other == "model_skipped", "case 9 " .. name .. ": one notice with the reason and the skipped card part", message(r))
    real.start = begin
  end
end

-- 10. SmartFuel, a board without an id: the sag gain is changed and the flight controller confirms it. The
-- page keeps showing the flight controller's 77 after the id arrives, so the card still owes it: the next
-- Save, a Firmware Source change, writes the card part. With a card that refuses, that Save ends at the card.
local function case10(refuse)
  local tag = refuse and "case 10b" or "case 10"
  start("smartfuel", { withId = false, mirror = true })
  edit("sag", 77)
  local first = press(SMARTFUEL_WRITE, true)
  check(first.saved and warnedMissingId(first), tag .. ": the first Save goes to the flight controller with the card's sentence (control)", first.notice)
  check(first.sent and first.sent[AT_SAG] == 77 and first.commits == 1 and first.card == 0
    and bytes(w.path) == w.before, tag .. ": the FC value is committed while the card remains untouched")
  w.mute[UID] = nil
  check(run(1500, function()
    local now = session().modelPreferences
    return session().mcu_id == w.id and type(now) == "table" and now.loadError == nil
  end), tag .. ": the board's id and its settings arrive (control)")
  run(30)
  check(held().battery.sag_gain == 99, tag .. ": the card still holds its older copy (control)", held().battery.sag_gain)
  edit("mode", 3)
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
  edit("reserve", 42)
  local r = press(BATTERY_WRITE)
  check(r.writes == 1 and r.sent and r.sent[AT_RESERVE] == 42 and r.saved and held().battery.consumption_warning_percentage == 42,
    "control: battery stores the reserve on both")
  check(onlyChanged({ consumption_warning_percentage = 42 }), "control: battery's card write keeps the rest of the model's file")
  start("smartfuel")
  edit("sag", 77)
  r = press(SMARTFUEL_WRITE)
  check(r.writes == 1 and r.sent and r.sent[AT_SAG] == 77 and r.saved and held().battery.sag_gain == 77,
    "control: smartfuel stores the sag gain on both")
  check(onlyChanged({ sag_gain = 77, voltage_drop_rate = 20, charge_drop_rate = 60 }),
    "control: smartfuel's card write keeps the rest of the model's file")
end

-- 11. SmartFuel's other two tuning values are card values too: with a card that refuses writes, an edit of
-- either sends nothing. With a card that accepts writes, the edited value goes to both parts.
local function case11()
  for _, setter in ipairs({ "voltage_drop", "charge_drop" }) do
    start("smartfuel")
    edit(setter, 33)
    w.refuseWrites = true
    local r = press(SMARTFUEL_WRITE)
    check(r.anyWrites == 0 and said(r, SENTENCE.card_failed), "case 11 " .. setter .. ": a refused card write sends nothing", message(r))
  end
  start("smartfuel")
  edit("voltage_drop", 33)
  local r = press(SMARTFUEL_WRITE)
  check(r.card >= 1 and held().battery.voltage_drop_rate == 33, "case 11 voltage: the card stores the edited value")
  check(session().modelPreferences.battery.voltage_drop_rate == 33, "case 11 voltage: the session holds the edited value")
  check(r.writes == 1 and r.sent and r.sent[2] == 33 and r.sent[3] == SMARTFUEL_RECORD[3]
    and r.sent[AT_SAG] == SMARTFUEL_RECORD[4] and r.saved, "case 11 voltage: the flight controller gets the edited value")
  check(onlyChanged({ voltage_drop_rate = 33, charge_drop_rate = 60, sag_gain = 30 }),
    "case 11 voltage: the card write keeps the rest of the model's file")
  start("smartfuel")
  edit("charge_drop", 33)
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
  if name == "battery" then edit("reserve", 42) else edit("sag", 77) end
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
  if name == "battery" then edit("capacity", 2222, 1) else edit("mode", 3) end
  w.refuseWrites = true
  local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
  check(r.result and not r.result.modelSettingsSaved, tag .. ": the save has no part for the card")
  check(r.card == 0 and r.writes == 1 and r.saved, tag .. ": the flight controller's part goes out, the card is not asked",
    r.card .. " card writes, " .. r.writes .. " writes, " .. message(r))
end

-- 13. A stop after the actual rename but before session publication must not leave
-- an old live table eligible for a later unrelated whole-file writer.
local function case13()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    local battery = name == "battery"
    local key = battery and "consumption_warning_percentage" or "sag_gain"
    local target = battery and 42 or 77
    for _, interrupted in ipairs({ false, true }) do
      start(name, { mirror = true })
      local old = session().modelPreferences
      local before = old.battery[key]
      edit(battery and "reserve" or "sag", target)
      if interrupted then
        local cut, count, inside = nil, 0, false
        for line in io.lines("src/rfsuite/lib/settings_core/model_changes.lua") do
          count = count + 1
          inside = inside or string.find(line, "function M.saveEdit", 1, true) ~= nil
          if inside and string.find(line, "runtime.setModelPreferences(fresh, path)", 1, true) then cut = count; break end
        end
        assert(cut, "publication line not found")
        local stopped = false
        debug.sethook(function(_, line)
          if line == cut and string.find(debug.getinfo(2, "S").source, "settings_core/model_changes.lua", 1, true) then
            debug.sethook(); stopped = true; error("CPU limit", 0)
          end
        end, "l")
        local called, why = pcall(w.page.onSave, { reportSave = function() end })
        debug.sethook()
        check(not called and stopped and why == "CPU limit", "case 13 " .. name .. ": stopped at the real post-file publication")
        check(held().battery[key] == target and session().modelPreferences == old and old.battery[key] == before,
          "case 13 " .. name .. ": actual file committed while old live table remained")
        check(old.loadError ~= nil and not pipeline().isActive(), "case 13 " .. name .. ": stale live table marked and no FC run acquired")
      else
        local r = press(battery and BATTERY_WRITE or SMARTFUEL_WRITE)
        check(r.saved and r.card > 0 and held().battery[key] == target and session().modelPreferences.battery[key] == target,
          "case 13 " .. name .. ": normal save publishes the new scalar (control)")
      end
      local esc = _G.rfsuite.require("app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua")
      local saved, why = esc.remember(session(), 120, "am32")
      check(held().battery[key] == target, "case 13 " .. name .. ": unrelated ESC writer preserves committed scalar")
      check(interrupted and not saved and why == "unread" or not interrupted and saved and held().battery.esc_current_limit == 120,
        "case 13 " .. name .. ": unrelated writer refused only while marked", why)
      if interrupted then
        local committed = bytes(w.path)
        check(modelStore().saveByMcuId(session().mcu_id, session().modelPreferences) == false and bytes(w.path) == committed,
          "case 13 " .. name .. ": remaining whole-file writer still refuses marked old table")
      end
    end
  end
end

-- 14. A new accepted file may differ from the live table while the edit is open.
-- Preserve other keys and refuse a conflicting changed scalar, without a FC write.
local function case14()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    local battery = name == "battery"
    local key = battery and "consumption_warning_percentage" or "sag_gain"
    local target = battery and 42 or 77
    for _, conflict in ipairs({ false, true }) do
      start(name, { mirror = true })
      edit(battery and "reserve" or "sag", target)
      local store = modelStore()
      local newer = assert(store.loadByMcuId(w.id, true))
      newer.craft.name = "New name"
      -- SmartFuel sends three tuning fields as a group. A concurrent change to
      -- an unedited field of that group also refuses the group rather than overwriting it.
      if conflict then newer.battery[battery and key or "voltage_drop_rate"] = 51 end
      assert(store.saveByMcuId(w.id, newer))
      local prior = bytes(w.path)
      local r = press(battery and BATTERY_WRITE or SMARTFUEL_WRITE)
      if conflict then
        check(r.anyWrites == 0 and r.commits == 0 and r.card == 0 and bytes(w.path) == prior,
          "case 14 " .. name .. ": conflicting new scalar and other keys preserved")
        check(r.ok == false and r.report ~= nil, "case 14 " .. name .. ": conflict reported")
      else
        check(r.saved and held().battery[key] == target and held().craft.name == "New name"
          and session().modelPreferences.craft.name == "New name", "case 14 " .. name .. ": merged with the actual newer file")
      end
    end
  end
end

-- 15. A dirty page read without an ID cannot be refreshed silently into a different
-- read source. Before an identified reread no card part or FC write is authorized.
local function case15()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    local battery = name == "battery"
    local setter = battery and "reserve" or "sag"
    local target = battery and 42 or 77
    local command = battery and BATTERY_WRITE or SMARTFUEL_WRITE
    start(name, { withId = false, mirror = true })
    edit(setter, target)
    w.mute[UID] = nil
    local msp = _G.rfsuite.require("tasks/msp/runtime.lua")
    check(run(1500, function() return session().mcu_id == w.id and msp.pageReadNeedsRefresh() end),
      "case 15 " .. name .. ": first UID arrived while the dirty unidentified read still stands")
    local prior = bytes(w.path)
    local r = press(command)
    check(r.anyWrites == 0 and r.commits == 0 and r.card == 0 and bytes(w.path) == prior and r.ok == false,
      "case 15 " .. name .. ": before fresh identified read neither part was stored")
    w.page.onReload()
    check(run(300, function() return w.page.canSave() and not msp.pageReadNeedsRefresh() end),
      "case 15 " .. name .. ": actual fresh identified read accepted")
    edit(setter, target)
    r = press(command)
    check(r.saved and held().battery[battery and "consumption_warning_percentage" or "sag_gain"] == target,
      "case 15 " .. name .. ": fresh deliberate edit stores both parts")
  end
end

-- 16. The untouched card part cannot prevent a genuine FC-only edit, even if the
-- model's accepted settings were subsequently marked unread and writes fail.
local function case16()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    local battery = name == "battery"
    start(name)
    local prefs = session().modelPreferences
    prefs.loadError = "CPU limit"
    local prior = bytes(w.path)
    edit(battery and "capacity" or "mode", battery and 2222 or 3, battery and 1 or nil)
    w.refuseWrites = true
    local r = press(battery and BATTERY_WRITE or SMARTFUEL_WRITE)
    check(r.saved and r.card == 0 and bytes(w.path) == prior and prefs.loadError ~= nil,
      "case 16 " .. name .. ": FC-only edit ignores unread untouched card part")
  end
end

-- 17. An identified reload retires every old editor, including one retained by
-- a scene built before the first UID. An omitted optional reply never renews an old primary record.
local function case17(refuseOptionalLoader)
  local tag = refuseOptionalLoader and "case 17 optional loader" or "case 17 held primary"
  start("battery", { withId = false })
  local oldSetter = control(w.page.build, "reserve")
  local msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local oldLoad = loadScript
  if refuseOptionalLoader then
    find(w.page.hasUnsavedChanges, "ui").runtime.apis.smartfuel_config = nil
    loadScript = function(path, ...)
      if string.find(path, "tasks/msp/api/smartfuel_config.lua", 1, true) then return nil end
      return oldLoad(path, ...)
    end
  end
  w.mute[BATTERY] = true
  w.mute[UID] = nil
  check(run(1500, function() return session().mcu_id == w.id and msp.pageReadNeedsRefresh() and not w.page.canSave() end),
    tag .. ": identified primary read is pending")
  oldSetter(42)
  check(not w.page.hasUnsavedChanges() and msp.pageReadNeedsRefresh(), tag .. ": old retained setter ignored during reload")
  local prior = bytes(w.path)
  local r = press(BATTERY_WRITE)
  check(r.anyWrites == 0 and r.card == 0 and bytes(w.path) == prior, tag .. ": no premature card or FC write")
  if not refuseOptionalLoader then
    -- Simulate a stop leaving an independently dirty old record while the identified
    -- reply is held. Its mere arrival must not renew this still-unapplied record.
    local ui = assert(find(w.page.hasUnsavedChanges, "ui"))
    ui.dirty = true
    w.mute[BATTERY] = nil
    check(run(600, w.page.canSave), tag .. ": identified primary arrived (control)")
    run(30)
    check(msp.pageReadNeedsRefresh(), tag .. ": arrival alone cannot renew dirty old record")
    local blocked = press(BATTERY_WRITE)
    check(blocked.anyWrites == 0 and blocked.card == 0 and bytes(w.path) == prior,
      tag .. ": old record still refused after identified reply")
    w.page.onReload()
  end
  w.mute[BATTERY] = nil
  check(run(600, function() return w.page.canSave() and not msp.pageReadNeedsRefresh() end), tag .. ": fresh primary applied, optional result settled")
  oldSetter(42)
  check(not w.page.hasUnsavedChanges(), tag .. ": retired editor cannot edit the newly read record")
  edit("reserve", 42)
  r = press(BATTERY_WRITE)
  check(r.saved and held().battery.consumption_warning_percentage == 42, tag .. ": new editor durably saves")
  if refuseOptionalLoader then check(r.anyWrites == 1, tag .. ": no unaccepted optional payload sent") end
  loadScript = oldLoad
end

-- 18. An unread model at the first UID does not prevent an explicit FC-only reload
-- from establishing fresh identified provenance for the FC part.
local function case18()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    local battery = name == "battery"
    start(name, { withId = false })
    w.refuseReads = true
    w.mute[UID] = nil
    local msp = _G.rfsuite.require("tasks/msp/runtime.lua")
    check(run(1500, function()
      return session().mcu_id == w.id and session().modelPreferences and session().modelPreferences.loadError
        and msp.pageReadNeedsRefresh()
    end), "case 18 " .. name .. ": first UID with actually unread file")
    w.page.onReload()
    check(run(300, function() return w.page.canSave() and not msp.pageReadNeedsRefresh() end),
      "case 18 " .. name .. ": manual reload accepts fresh FC record despite unread card")
    local prior = bytes(w.path)
    w.refuseWrites = true
    edit(battery and "capacity" or "mode", battery and 2222 or 3, battery and 1 or nil)
    local r = press(battery and BATTERY_WRITE or SMARTFUEL_WRITE)
    check(r.saved and r.card == 0 and bytes(w.path) == prior, "case 18 " .. name .. ": FC-only edit saved")
  end
end

-- 19. Deliberate repair is allowed for the selected proven broken store, and ceases
-- to be authorized if a valid file has appeared before the actual repair.
local function case19()
  for _, name in ipairs({ "battery", "smartfuel" }) do
    local battery = name == "battery"
    start(name, { broken = true })
    check(session().modelPreferences.modelStoreBroken == true, "case 19 " .. name .. ": actual broken store was accepted as broken")
    edit(battery and "reserve" or "sag", battery and 42 or 77)
    local store = modelStore()
    local repaired = assert(store.loadByMcuId(w.id, true))
    repaired.craft.name = "Other repair"
    assert(store.saveByMcuId(w.id, repaired))
    local prior = bytes(w.path)
    local r = press(battery and BATTERY_WRITE or SMARTFUEL_WRITE)
    check(r.card == 0 and r.anyWrites == 0 and r.commits == 0 and bytes(w.path) == prior,
      "case 19 " .. name .. ": intervening repair preserved")
  end
end

-- Card-only pages must merge the rows actually edited, not publish or write the entire old
-- model table. Exercise real hosted controls and a second model-file writer before Save.
-- 20. The model's file could not be read as the value was changed, and can be when Save is pressed: it is stored.
local function case20(name, setter, value, key)
  start(name)
  session().modelPreferences.loadError = "the file could not be read"
  edit(setter, value)
  local edited = find(w.page.onSave, "ui")
  check(edited.cardDirty == true and edited.cardEdit == nil, name .. " case 20: changed without the file (control)")
  session().modelPreferences.loadError = nil
  local r = press(name == "battery" and BATTERY_WRITE or SMARTFUEL_WRITE)
  check(held().battery[key] == value, name .. " case 20: Save stores the value in the model's file", message(r))
end

local function cardOnlyCases()
  for _, spec in ipairs({
    { name = "preferences", setter = "getEscCurrentLimitSetter", key = "esc_current_limit", value = 120,
      conflict = 60, other = "smartfuel_source", otherValue = 2 },
    { name = "alerts", setter = "getFlightTimeSetter", key = "flighttime", value = 480,
      conflict = 540, other = "becalertvalue", otherValue = 82 }
  }) do
    for _, conflict in ipairs({ false, true }) do
      start(spec.name)
      edit(spec.setter, spec.value)
      local store = modelStore()
      local newer = assert(store.loadByMcuId(w.id, true))
      newer.craft.name = "New name"
      newer.battery[spec.other] = spec.otherValue
      if conflict then newer.battery[spec.key] = spec.conflict end
      assert(store.saveByMcuId(w.id, newer))
      local prior = bytes(w.path)
      local r = press(nil)
      check(r.anyWrites == 0 and r.commits == 0, spec.name .. ": card-only save sends no FC settings")
      if conflict then
        check(r.ok == false and r.report ~= nil and r.card == 0 and bytes(w.path) == prior,
          spec.name .. ": changed row conflicts with a newer stored value")
      else
        check(r.ok and held().battery[spec.key] == spec.value and held().battery[spec.other] == spec.otherValue
          and held().craft.name == "New name" and session().modelPreferences.craft.name == "New name",
          spec.name .. ": merges only edited rows into the newer store and publishes the fresh value")
      end
    end
    start(spec.name)
    local untouched = bytes(w.path)
    local noEdit = press(nil)
    check(noEdit.ok and noEdit.card == 0 and bytes(w.path) == untouched and noEdit.anyWrites == 0 and noEdit.commits == 0,
      spec.name .. ": unchanged page leaves the card and FC untouched")
    local oldSetter = assert(find(w.page.build, spec.setter))()
    w.page.onReload()
    run(10)
    oldSetter(spec.value)
    local retired = press(nil)
    check(retired.ok and retired.card == 0 and bytes(w.path) == untouched,
      spec.name .. ": retained setter of the reloaded visit cannot edit the new draft")

    start(spec.name)
    local old = session().modelPreferences
    edit(spec.setter, spec.value)
    local cut, count, inside = nil, 0, false
    for line in io.lines("src/rfsuite/lib/settings_core/model_changes.lua") do
      count = count + 1
      inside = inside or string.find(line, "function M.saveEdit", 1, true) ~= nil
      if inside and string.find(line, "runtime.setModelPreferences(fresh, path)", 1, true) then cut = count; break end
    end
    assert(cut, "card-only publication line not found")
    local stopped = false
    debug.sethook(function(_, line)
      if line == cut and string.find(debug.getinfo(2, "S").source, "settings_core/model_changes.lua", 1, true) then
        debug.sethook(); stopped = true; error("CPU limit", 0)
      end
    end, "l")
    local called, why = pcall(w.page.onSave, { reportSave = function() end })
    debug.sethook()
    check(not called and stopped and why == "CPU limit" and held().battery[spec.key] == spec.value,
      spec.name .. ": stopped after the durable card change (control)")
    check(session().modelPreferences == old and old.loadError ~= nil and old.battery[spec.key] ~= spec.value,
      spec.name .. ": interrupted publication marks the old live table")
    local committed = bytes(w.path)
    check(modelStore().saveByMcuId(session().mcu_id, session().modelPreferences) == false and committed == bytes(w.path),
      spec.name .. ": a later whole-file writer cannot undo the committed scalar")
    start(spec.name)
    edit(spec.setter, spec.value)
    local prior = bytes(w.path)
    local before = session().modelPreferences
    local baseline = before.battery[spec.key]
    w.refuseWrites = true
    local r = press(nil)
    check(r.ok == false and r.report and bytes(w.path) == prior and session().modelPreferences == before
      and before.battery[spec.key] == baseline, spec.name .. ": refused write leaves confirmed live and stored values alone")
    w.refuseWrites = nil
    r = press(nil)
    check(r.ok and held().battery[spec.key] == spec.value, spec.name .. ": refused edit can be retried on the same board")
  end
  start("preferences")
  edit("getEscCurrentLimitSetter", 120)
  check(press(nil).ok and held().battery.esc_current_limit_origin == "hand", "preferences: explicit positive limit records manual origin")
  edit("getEscCurrentLimitSetter", 0)
  check(press(nil).ok and held().battery.esc_current_limit == 0 and held().battery.esc_current_limit_origin == nil,
    "preferences: clearing the limit removes its origin")
  start("alerts", { withId = false })
  edit("getFlightTimeSetter", 480)
  w.mute[UID] = nil
  check(run(900, function() return session().mcu_id == w.id and session().modelPreferences ~= nil end), "alerts: pending UID eventually resolves (control)")
  run(20)
  check(press(nil).ok and held().battery.flighttime == 480 and held().battery.becalertvalue == 65,
    "alerts: a preliminary timer edit belongs to the first accepted identity on the same link")

end

local CASES = { controls, case1, case2, case3, case4, case5, case6, case7, case8, case9,
  function() case10(false) end, function() case10(true) end, case11,
  function() case12("battery", "reload") end, function() case12("battery", "reopen") end,
  function() case12("smartfuel", "reload") end, case13, case14, case15, case16,
  function() case17(false) end, function() case17(true) end, case18, case19,
  function() case20("battery", "reserve", 42, "consumption_warning_percentage") end,
  function() case20("smartfuel", "sag", 77, "sag_gain") end, casePartialIdentity, cardOnlyCases }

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
  -- A page that comes to a standstill under the fault is as red as a failed check.
  local ok, err = pcall(runChecks)
  if not ok then checks, failures = checks + 1, failures + 1 print("FAIL " .. label .. ": " .. tostring(err)) end
  io.open = cardOpen
  _G.loadfile = loadOriginal
  assert(hit, label .. ": did not load " .. path)
  print(string.format("self-test %s: %d of %d checks fail", label, failures, checks))
  assert(failures > 0, label .. " did not go red")
end

if arg[1] == "--self-test" then
  undo("card-only pages accept conflicting newer scalars", "src/rfsuite/lib/settings_core/model_changes.lua",
    'if not same(current, expected) and not (tried and same(current, tried.value)) then return false, "conflict",', 'if false then return false, "conflict",', cardOnlyCases)
  local battery = "src/rfsuite/app/pages/setup/power/battery/page.lua"
  local smartfuel = "src/rfsuite/app/pages/setup/power/smartfuel/page.lua"
  local core = "src/rfsuite/lib/settings_core/model_changes.lua"
  local cardPart = "src/rfsuite/lib/settings_core/power_card_changes.lua"
  local batteryNL = string.find(bytes(battery), "\r\n", 1, true) and "\r\n" or "\n"
  local smartfuelNL = string.find(bytes(smartfuel), "\r\n", 1, true) and "\r\n" or "\n"
  undo("battery writes an unchanged card part", battery,
    "if ui.cardDirty then" .. batteryNL .. "\t\tlocal okPrefs", "if true then" .. batteryNL .. "\t\tlocal okPrefs", case3)
  undo("smartfuel writes an unchanged card part", smartfuel,
    "if ui.cardDirty then" .. smartfuelNL .. "\t\tlocal settings", "if true then" .. smartfuelNL .. "\t\tlocal settings", case6)
  undo("battery keeps the stored card part dirty", battery,
    "cardSaved = true", "cardSaved = true; ui.cardDirty = true", case1)
  undo("battery drops the FC reserve edit on card success", battery,
    "cardSaved = true", "cardSaved = true; ui.reserveDirty = false", case1)
  undo("battery refuses the FC part without an id", battery,
    'if errPrefs == "missing_mcu_id" then', "if false then", case4)
  for _, spec in ipairs({ { battery, "battery", case5 }, { smartfuel, "smartfuel", case2 } }) do
    local path, name, refused = spec[1], spec[2], spec[3]
    undo(name .. " edits the session's battery section before writing", core,
      "fresh[section][key] = desired", "baseline[section][key] = desired; fresh[section][key] = desired", refused)
    undo(name .. " edits the session's preferences before writing", core,
      "local changed, reason, conflict = merge(ctx.schema, baseline, fresh, ctx.changes, undo)",
      "local changed, reason, conflict = merge(ctx.schema, baseline, fresh, ctx.changes, undo); baseline.battery = fresh.battery", refused)
    undo(name .. " proceeds after card failure", path,
      "\t\t\t\treturn false", "\t\t\t\t-- return false", refused)
    undo(name .. " loses the partial-save notice", path,
      'cardSaved and "model"', 'false and "model"', case7)
  end
  undo("store writes the original preferences instead of the scalar merge", core,
    "targetStore:save(path, fresh, body and { body = body })", "targetStore:save(path, baseline)", case2)
  undo("smartfuel clears the card edit on failure", smartfuel,
    'logWarn("card settings save failed: " .. tostring(errPrefs))',
    'ui.cardDirty = false; logWarn("card settings save failed: " .. tostring(errPrefs))', case2)
  local forget = "ui.reserveDirty, ui.profileDirty, ui.cardDirty, ui.cardEdit = false, false, false, nil"
  undo("battery keeps a discarded card edit dirty after FC confirmation", battery,
    forget, "ui.reserveDirty, ui.profileDirty = false, false", case8)
  undo("smartfuel drops a card edit it still shows after FC confirmation", smartfuel,
    "ui.runtime.cardSignature = cardSignature()", "ui.runtime.cardSignature = cardSignature() ui.cardDirty = false",
    function() case10(false) end)
  for _, spec in ipairs({ { battery, "battery" }, { smartfuel, "smartfuel" } }) do
    local path, name = spec[1], spec[2]
    undo(name .. " reports the missing-id warning before the pipeline starts", path,
      'cardSkipped = true',
      [=[if ctx and type(ctx.reportSave) == "function" then
          ctx.reportSave({ title = "Warning", message = "Model settings not saved" })
        end]=], case9)
    undo(name .. " card merge drops the other battery keys", core,
      "fresh[section][key] = desired", "fresh[section] = {[key] = desired}", controls)
    undo(name .. " card merge drops the other sections", core,
      "local ok, err = targetStore:save(path, fresh, body", "fresh.craft = nil; body = nil; local ok, err = targetStore:save(path, fresh, body", controls)
  end
  for _, setter in ipairs({ "voltage_drop_rate", "charge_drop_rate" }) do
    local newline = string.find(bytes(smartfuel), "\r\n", 1, true) and "\r\n" or "\n"
    undo("smartfuel " .. setter .. " is not a card value", smartfuel,
      "ui.config[field] = nextValue" .. newline .. "\t\tui.cardDirty = true",
      "ui.config[field] = nextValue" .. newline .. "\t\tui.cardDirty = ui.cardDirty or field ~= \"" .. setter .. "\"", case11)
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
  undo("battery keeps the card edit over Reload", battery,
    forget, "ui.reserveDirty, ui.profileDirty = false, false", function() case12("battery", "reload") end)
  -- No mutation for onClose's clear: a page closed by the host is loaded afresh when it is opened again, so the
  -- clear cannot be told from that (case 12's reopen leg checks the outcome).
  undo("smartfuel keeps the card edit over Reload", smartfuel,
    "if Reader.reload(ui, RECORD) then ui.cardDirty, ui.cardEdit = false, nil end", "Reader.reload(ui, RECORD)",
    function() case12("smartfuel", "reload") end)
  undo("battery sends the card's reserve on every Save", battery,
    "if ui.reserveDirty then batteryConfig", "if true then batteryConfig", case8)
  undo("stopped post-write live table remains writable", core,
    'baseline.loadError = "model settings write pending"', 'baseline.loadError = nil', case13)
  undo("newer scalar conflict is silently overwritten", core,
    "if not same(current, expected) and not (tried and same(current, tried.value)) then", "if false then", case14)
  undo("late first identity retroactively owns a card edit", cardPart,
    "or MspRuntime.pageGivenUp() or MspRuntime.pageReadNeedsRefresh()", "or MspRuntime.pageGivenUp()", case15)
  undo("FC-only edit depends on unread card", battery,
    "if ui.cardDirty then", "if true then", case16)
  local reader = "src/rfsuite/lib/settings_core/record_reader.lua"
  undo("a reply under a changed value renews page identity", reader,
    'if pending.keep ~= "all" then', "if true then", function() case17(false) end)
  undo("a refused optional loader strands the primary read", reader,
    "if read.optional and", "if false and", function() case17(true) end)
  undo("a retained reserve setter edits a retired read", battery,
    "if canEdit(visit, token) then change(value) end", "change(value)", function() case17(false) end)
  undo("an already repaired store is overwritten", core,
    "if repairing and not broken then", "if false then", case19)
  local save = "src/rfsuite/tasks/msp/save_pipeline.lua"
  undo("the result forgets the stored card", save,
    "modelSettingsSaved = S.run.desc.modelSettingsSaved,", "", casePartialIdentity)
  undo("the result forgets the missing-id warning", save,
    "modelSettingsMissingId = S.run.desc.modelSettingsMissingId,", "", case8)
  undo("a partial success dismisses itself", save,
    "if result.modelSettingsMissingId then return false end", "", case8)
  undo("a card success still says nothing was saved when identity is unanswered", "src/rfsuite/ui/home.lua",
    'fc_unanswered = "partial_fc_unanswered",', "", casePartialIdentity)
  Stubs.releaseCard()
  os.exit(0)
end
if arg[1] == "--card-only" then cardOnlyCases() else allCases() end
Stubs.releaseCard()
print(string.format("%d card part checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
