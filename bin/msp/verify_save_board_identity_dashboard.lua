-- The board identity check before a save, on the battery pick and in-flight set-up.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity_dashboard.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save board identity, battery pick and in-flight set-up")

-- A battery-profile choice is made from the accepted battery CONFIG read. Both dashboard
-- writers must use that evidence, even where an RF receiver stays connected across a swap.
local BATTERY_PROFILE = 176
local BATTERY_WRITES = { [BATTERY_PROFILE] = true, [EEPROM] = true, [REBOOT] = true }
local function readyBattery(withoutId)
  newWorld(withoutId)
  w.full = true
  run(20)
  local config = w.widget.state.battery_config
  assert(type(config) == "table" and config.link, "control: battery configuration was not accepted")
  return config
end

local function batteryPress(kind, reports, keepOption, boardProfile, measure, packId)
  local function dispatch(fn, ...)
    if not measure then fn(...); return end
    local spent = 0
    debug.sethook(function() spent = spent + 1 end, "", 1)
    fn(...)
    debug.sethook()
    return spent
  end
  if kind == "menu" then
    local Menu = _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua")
    w.widget.connectionReady = true
    local options = Menu.entry(w.widget, "battery_profile").options(w.widget)
    local option = keepOption or options[1]
    assert(option, "control: battery menu offers a profile")
    local spent = dispatch(option.press, function(status) reports[#reports + 1] = status end)
    return option.id - 1, spent
  end
  local widget = w.widget
  local apply
  for _, method in pairs(widget) do apply = apply or find(method, "batteryPickApplyStep") end
  assert(type(apply) == "function", "battery pick's apply step not found")
  widget.preferences.flightlog = { enabled = true, set_fc_profile = true }
  local pick = widget.state.batteryPick
  pick.loaded, pick.byId, pick.boardProfile = true, { A1 = { id = "A1", profile = 2 }, A2 = { id = "A2", profile = 3 } }, boardProfile
  widget._batteryPickRequest = packId or "A1"
  widget._batteryPickPress = { report = function(status) reports[#reports + 1] = status end }
  return 1, dispatch(apply, widget)
end

-- The profile index of the last profile write the board got.
local function lastProfile()
  for i = #w.log, 1, -1 do
    if w.log[i].cmd == BATTERY_PROFILE then return w.log[i].bytes[1] end
  end
end

-- Real deferred pick: capture the accepted scalar in the public selection callback, then
-- change the file while the profile chain is still waiting for its UID answer.
for _, conflict in ipairs({ false, true }) do
  readyBattery()
  local root, widget = _G.rfsuite, w.widget
  local session = root.session
  local MP = root.require("lib/model_preferences.lua")
  local CS = root.require("lib/config_store.lua")
  assert(MP.saveByMcuId(session.mcu_id, { craft = { name = "Before" }, flightlog = { battery = "prior" } }))
  local prefs, path = MP.loadByMcuId(session.mcu_id, true)
  Msp().setModelPreferences(prefs, path)
  widget.preferences.flightlog = { enabled = true, set_fc_profile = true }
  local pick = widget.state.batteryPick
  pick.loaded, pick.byId, pick.boardProfile = true, { A1 = { id = "A1", profile = 2 } }, nil
  local from = w.cycle
  w.mute[UID] = true
  root.batteryPick.select("A1")
  assert(run(30, function() return root.tasks and root.tasks.savePipeline and root.tasks.savePipeline.run end),
    "control: deferred pack's profile chain owns the slot")
  local store = CS.new({ name = "model preferences", schema = MP.MODEL_SCHEMA })
  local card = store:load(path, { recover = false, legacy = false })
  card.craft.name = "Updated independently"
  if conflict then card.flightlog.battery = "newer" end
  assert(store:save(path, card))
  local observed, observedPath = MP.loadByMcuId(session.mcu_id, true)
  Msp().setModelPreferences(observed, observedPath)
  w.mute[UID] = nil
  run(150)
  local result = store:load(path, { recover = false, legacy = false })
  check(got("A", from, BATTERY_WRITES) == "176 250", "deferred pack: exact profile and EEPROM chain")
  check(result.craft.name == "Updated independently" and result.flightlog.battery == (conflict and "newer" or "A1"),
    "deferred pack: preserves unrelated and conflicting card changes", result.flightlog.battery)
  check(session.flightlog and session.flightlog.selection and session.flightlog.selection.outcome == (conflict and "conflict" or "stored"),
    "deferred pack: recording result separates conflict from successful storage")
end

-- The card may refuse the cold writer after the board has already applied its profile.
-- The accepted press and reply retain only the code needed to record that outcome.
do
  readyBattery()
  local root, widget = _G.rfsuite, w.widget
  local session = root.session
  local MP, FL = root.require("lib/model_preferences.lua"), root.require("lib/flight_log.lua")
  assert(MP.saveByMcuId(session.mcu_id, { flightlog = { battery = "prior" } }))
  local prefs, path = MP.loadByMcuId(session.mcu_id, true)
  Msp().setModelPreferences(prefs, path)
  FL.ensureDir()
  local f = assert(io.open(FL.registryPath(), "w"))
  io.write(f, "id=prior;name=Prior;cycles=0;models=*\nid=A1;name=Chosen;cycles=0;models=*\n")
  io.close(f)
  local stat = fstat
  _G.fstat = function(file)
    if file == FL.csvPath() or string.find(file, "batteries.cfg", 1, true) then
      local handle = io.open(file, "rb")
      if not handle then return nil end
      local size = handle:seek("end")
      handle:close()
      return { size = size }
    end
    return stat(file)
  end
  widget.preferences.flightlog = { enabled = true, set_fc_profile = true, min_seconds = 0 }
  local pick = widget.state.batteryPick
  pick.loaded, pick.byId, pick.boardProfile = true, { A1 = { id = "A1", profile = 2 } }, nil
  local reports = {}
  local from = w.cycle
  root.batteryPick.select("A1")
  widget._batteryPickPress = { report = function(status) reports[#reports + 1] = status end }
  assert(run(120, function() return widget._batteryPickWritten ~= nil end), "control: actual profile and EEPROM answered")
  local originalLoader, tries = loadScript, {}
  local modules = { "lib/settings_core/model_changes.lua", "lib/settings_core/battery_choice.lua", "widgets/dashboard/battery_pick_apply.lua" }
  for _, module in ipairs(modules) do assert(root.modules[root.paths.core .. "/" .. module] == nil, "control: module cache released") end
  _G.loadScript = function(file, mode)
    for _, module in ipairs(modules) do
      if file == root.paths.core .. "/" .. module then
        tries[module] = (tries[module] or 0) + 1
        return nil, "card refused module load"
      end
    end
    return originalLoader(file, mode)
  end
  run(20)
  _G.loadScript = originalLoader
  local record = session.flightlog
  check(got("A", from, BATTERY_WRITES) == "176 250" and tries[modules[1]] == 1 and not tries[modules[2]] and not tries[modules[3]],
    "post-ACK unavailable writer: only the cold durable module was attempted")
  check(reports[#reports] == "failed" and record and record.selection and record.selection.outcome == "refused"
    and not record.pendingSelection and not record.selection.record and not record.selection.pending and not pick.selectionRequest,
    "post-ACK unavailable writer: retains only the actual refused choice")
  check(MP.loadByMcuId(session.mcu_id, true).flightlog.battery == "prior", "post-ACK unavailable writer: previous durable choice unchanged")

  w.armed = true
  assert(run(120, function() return session.flightlog and session.flightlog.open end), "control: actual arm edge opened flight")
  w.armed = false
  run(150)
  local rows = {}
  local reader = assert(FL.newReader(FL.csvPath()), "control: actual flight CSV")
  while not FL.readerStep(reader, 100, function(row) rows[#rows + 1] = row end) do end
  check(#rows == 1 and rows[1].battery == "A1" and FL.findById(FL.loadRegistry(), "A1").cycles == 1,
    "post-ACK unavailable writer: actual same-flight CSV and cycle use the refused pick")
  _G.fstat = stat
end

for _, kind in ipairs({ "menu", "pick" }) do
  for _, mode in ipairs({ "same", "unknown", "swap", "unanswered", "write_failed", "armed" }) do
    readyBattery(mode == "unknown")
    local reports = {}
    if mode == "swap" then silentSwap(0)
    elseif mode == "unanswered" then w.mute[UID] = true
    elseif mode == "write_failed" then
      -- A lost write whose value is already active now verifies successfully. This refusal
      -- control starts on a different profile, so the muted write cannot reach that value.
      FC.replies[175] = { kind == "pick" and 0 or 1 }
      w.mute[BATTERY_PROFILE] = true
    elseif mode == "armed" then w.armed = true; run(20) end
    local from = w.cycle
    local index, spent = batteryPress(kind, reports, nil, nil, mode == "same")
    if mode == "same" then
      print(string.format("battery %s cold dispatch: %d instructions", kind, spent))
      check(spent > 0 and spent <= 10000, "battery " .. kind .. ": cold dispatch within the picker pass limit", spent)
    end
    run(150)
    local board = mode == "swap" and "B" or "A"
    local actual = got(board, from, BATTERY_WRITES)
    local label = "battery " .. kind .. " " .. mode .. ": "
    if mode == "same" or mode == "unknown" then
      check(actual == "176 250" and bytes(board, from, BATTERY_PROFILE) == tostring(index),
        label .. "exact payload followed by EEPROM", actual)
      check(reports[#reports] == "ok", label .. "terminal success", reports[#reports])
      if mode == "same" then
        local ordered = got("A", from, { [UID] = true, [BATTERY_PROFILE] = true, [EEPROM] = true })
        check(ordered == "160 176 250", label .. "UID precedes every write", ordered)
      end
    else
      check(actual == "", label .. "no profile write or EEPROM", actual)
      if mode == "write_failed" then
        local attempted = false
        for _, request in ipairs(w.requests) do
          if request.at > from and request.cmd == BATTERY_PROFILE then attempted = true end
        end
        check(attempted, label .. "the first profile command was sent into the muted link")
      end
      if mode == "armed" and kind == "menu" then
        check(reports[#reports] ~= "busy", label .. "inert press has no lingering busy report", reports[#reports])
      else
        check(reports[#reports] == "failed", label .. "terminal failure", reports[#reports])
      end
      if kind == "pick" then
        local flight = _G.rfsuite.session.flightlog
        check(not flight or flight.batteryId ~= "A1", label .. "failed profile does not record the pack")
        check(not w.widget.state.batteryPick.selectionRequest and (not flight or not flight.pendingSelection),
          label .. "failed profile releases the pending selection code")
      end
    end
  end
end

-- A menu option drawn against the unidentified configuration may not acquire the first later
-- identity. A pick whose entry names its profile takes nothing from that configuration: it is
-- pressed with the flight controller known by then, and goes to that one. Use the actual accepted
-- configuration table retained across the delayed identity (rather than fabricating one).
for _, kind in ipairs({ "menu", "pick" }) do
  local config = readyBattery(true)
  local Menu = _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua")
  local first = Menu.entry(w.widget, "battery_profile").options(w.widget)[1]
  assert(first and config.link.id == nil, "control: option read without identity")
  waitForIdentity("B")
  check(config.link.id ~= nil, "control: link received its first identity")
  -- The old capacities are still the ones selected, even if a redraw now holds another table.
  w.widget.state.battery_config = config
  local reports = {}
  local from = w.cycle
  batteryPress(kind, reports, first)
  run(100)
  if kind == "menu" then
    check(got("B", from, BATTERY_WRITES) == "" and reports[#reports] == "failed",
      "battery menu late first UID: refused old configuration", got("B", from, BATTERY_WRITES))
  else
    check(got("B", from, BATTERY_WRITES) == "176 250" and reports[#reports] == "ok",
      "battery pick late first UID: the entry's own profile goes to the one that was there at the press", got("B", from, BATTERY_WRITES))
  end
end

-- The first UID can arrive while a choice read without one is waiting in the same queue.
for _, kind in ipairs({ "menu", "pick" }) do
  readyBattery(true)
  assert(run(800, function()
    local msg = w.queue.currentMessage
    return msg and msg.command == UID and w.queue.retryCount == 1
  end), "control: runtime UID retry in flight")
  local from, reports = w.cycle, {}
  batteryPress(kind, reports)
  w.board, w.mute[UID] = "B", nil
  run(120)
  check(got("B", from, BATTERY_WRITES) == "" and reports[#reports] == "failed",
    "battery " .. kind .. " late UID during run: remaining writes withheld", got("B", from, BATTERY_WRITES))
end

-- A registry index needs no capacities to match, and no configuration at all: without one the
-- press binds it to the flight controller. The same with a record that has no capacities.
do
  local config = readyBattery()
  w.widget.state.battery_config = nil
  local reports, from = {}, w.cycle
  batteryPress("pick", reports)
  run(50)
  local flight = _G.rfsuite.session.flightlog
  check(reports[#reports] == "ok" and got("A", from, BATTERY_WRITES) == "176 250" and flight and flight.batteryId == "A1",
    "battery explicit index: written and booked without an accepted configuration", got("A", from, BATTERY_WRITES))
  local noCaps = {}
  for k, v in pairs(config) do noCaps[k] = v end
  for i = 0, 5 do noCaps["batteryCapacity_" .. i] = nil end
  w.widget.state.battery_config = noCaps
  reports, from = {}, w.cycle
  batteryPress("pick", reports)
  run(120)
  check(reports[#reports] == "ok" and got("A", from, BATTERY_WRITES) == "176 250",
    "battery explicit index: an accepted record with no matchable capacity still writes")
end

-- A cached in-force answer saves the write only while it is this flight controller's, and it
-- cannot bypass an identity that is only half published.
for _, mode in ipairs({ "absent", "late_uid", "pending_uid" }) do
  local config = readyBattery(mode == "late_uid")
  local state = Msp().getState()
  local original = state.values.mcuId
  if mode == "absent" then
    w.widget.state.battery_config = nil
  elseif mode == "late_uid" then
    waitForIdentity("B")
    w.widget.state.battery_config = config
  else
    state.values.mcuId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
  end
  local reports, from = {}, w.cycle
  batteryPress("pick", reports, nil, 1)
  if mode == "pending_uid" then state.values.mcuId = original end
  run(80)
  local flight = _G.rfsuite.session.flightlog
  if mode == "pending_uid" then
    check(reports[#reports] == "failed" and got(w.board, from, BATTERY_WRITES) == ""
        and (not flight or flight.batteryId ~= "A1"),
      "battery pick " .. mode .. ": cached matching profile cannot book an obsolete pack")
  else
    -- "absent": the answer is A's own. "late_uid": it was given before B had said who it is, so B is written.
    check(reports[#reports] == "ok" and got(w.board, from, BATTERY_WRITES) == (mode == "absent" and "" or "176 250")
        and flight and flight.batteryId == "A1",
      "battery pick " .. mode .. ": booked, and written unless this flight controller is on that profile", got(w.board, from, BATTERY_WRITES))
  end
end

-- The cache is invalidated before dispatch, not after the run is accepted. A stop
-- between the two cannot leave a later pick pretending its previously reported
-- profile is still in force while the menu's profile change is on the wire.
do
  readyBattery()
  w.widget.state.batteryPick.boardProfile = 1
  w.mute[UID] = true
  local BatteryPick = _G.rfsuite.require("lib/battery_pick.lua")
  local original = BatteryPick.applyProfile
  BatteryPick.applyProfile = function(...)
    assert(original(...))
    error("CPU limit after battery dispatch", 0)
  end
  local first, second = {}, {}
  local ok, err = pcall(batteryPress, "menu", first)
  BatteryPick.applyProfile = original
  local cached = w.widget.state.batteryPick.boardProfile
  check(not ok and string.find(tostring(err), "CPU limit", 1, true) and cached == nil
      and _G.rfsuite.tasks.savePipeline.run ~= nil,
    "battery menu: stop after dispatch invalidated the old profile report")
  -- The strongest form: the board's last report names the very profile this pick wants.
  local from = w.cycle
  w.widget.state.batteryPick.boardProfileIdentity = w.widget.state.battery_config.readIdentity
  batteryPress("pick", second, nil, 1)
  check(#second == 0, "battery pick: a cached match is not reported while another profile write is out", second[1])
  w.mute[UID] = nil
  run(150)
  local flight = _G.rfsuite.session.flightlog
  check(got("A", from, BATTERY_WRITES) == "176 250 176 250" and lastProfile() == 1,
    "battery pick: a cached match cannot skip a profile write still occupying the slot", got("A", from, BATTERY_WRITES))
  check(second[#second] == "ok" and flight and flight.batteryId == "A1", "battery pick: and its pack is booked after its own write")
end

-- A genuine current profile reply may avoid a redundant write. An old unidentified
-- profile reply cannot do so after the CONFIG itself is refreshed under a known UID.
do
  readyBattery()
  local pick = w.widget.state.batteryPick
  assert(run(80, function() return pick.boardProfile == 1 and pick.boardProfileIdentity and pick.boardProfileIdentity.id end),
    "control: a current profile reply was accepted")
  local reports, from = {}, w.cycle
  batteryPress("pick", reports, nil, 1)
  run(40)
  check(reports[#reports] == "ok" and got("A", from, BATTERY_WRITES) == "",
    "battery pick: current accepted matching profile avoids a redundant write")
end
do
  readyBattery(true)
  local oldPick = w.widget.state.batteryPick
  local accepted, oldEvidence = false, nil
  local BatteryPick = _G.rfsuite.require("lib/battery_pick.lua")
  assert(BatteryPick.readProfile(function(index, evidence)
    if index == 1 and evidence then
      accepted, oldEvidence = true, evidence
      oldPick.boardProfile, oldPick.boardProfileIdentity = index, evidence
    end
  end))
  assert(run(400, function() return accepted end) and oldEvidence.id == nil,
    "control: an actual unidentified profile reply was accepted")
  waitForIdentity("B")
  local api = _G.rfsuite.require("tasks/msp/api/battery_config.lua")
  local fresh
  w.queue:add({ client = "battery-test", command = api.command, simulatorResponse = api.simulatorResponse,
    processReply = function(_, buf) fresh = api.parse(buf) end })
  assert(run(80, function() return fresh and fresh.readIdentity.id == Msp().getState().link.id end),
    "control: B's fresh configuration was accepted")
  w.widget.state.battery_config = fresh
  w.widget.state.batteryPick.boardProfileIdentity = oldEvidence
  local reports, from = {}, w.cycle
  batteryPress("pick", reports, nil, 1)
  run(120)
  check(got("B", from, BATTERY_WRITES) == "176 250" and reports[#reports] == "ok",
    "battery pick: old unidentified profile cannot skip the guarded write after a fresh config read")
end

-- A background application must occupy the shared slot without replacing a foreground
-- failure (including its pending page result) or offering a restart behind that notice.
do
  readyBattery()
  local pipeline = Pipeline()
  local shared = _G.rfsuite.tasks.savePipeline
  local old = { status = "failed", result = { status = "failed", sentAny = true, mcuId = _G.rfsuite.session.mcu_id } }
  local pending = { result = old.result }
  shared.outcome, shared.pending.previous = old, pending
  w.mute[UID] = true
  local reports = {}
  batteryPress("menu", reports)
  check(shared.run and shared.run.background and pipeline.getProgress().result == old.result
      and not pipeline.restartPossible() and not pipeline.isDismissible(),
    "battery background slot: earlier page outcome remains visible; restart held while busy")
  w.mute[UID] = nil
  run(120)
  check(reports[#reports] == "ok" and shared.outcome == old and shared.pending.previous == pending,
    "battery background slot: success retains both earlier page results")
  pipeline.dismiss()
  w.mute[UID] = true
  reports = {}
  batteryPress("menu", reports)
  check(shared.run and pipeline.isActive() and not pipeline.isForegroundActive()
      and not pipeline.coversScreen() and pipeline.getProgress() == nil and not pipeline.dismiss(),
    "battery background slot: active write owns slot without a global notice")
  w.mute[UID] = nil
  run(120)
  check(reports[#reports] == "ok" and shared.outcome == nil and shared.pending.previous == pending,
    "battery background slot: terminal result belongs only to its caller")
end

-- A second actual press waits while the shared slot is occupied, and is carried out after it. A picker that
-- supersedes an earlier press must never book that earlier pack, even if its FC write finishes.
for _, kind in ipairs({ "menu", "pick" }) do
  readyBattery()
  w.mute[UID] = true
  local first, second = {}, {}
  local from = w.cycle
  batteryPress(kind, first)
  assert(_G.rfsuite.tasks.savePipeline.run ~= nil, "control: first battery run owns slot")
  local target = 2
  if kind == "menu" then
    local Menu = _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua")
    target = batteryPress(kind, second, assert(Menu.entry(w.widget, "battery_profile").options(w.widget)[2], "control: a second profile"))
  else
    batteryPress(kind, second, nil, nil, nil, "A2")
  end
  run(5)
  check(second[#second] ~= "failed" and second[#second] ~= "ok" and got("A", from, BATTERY_WRITES) == "",
    "battery " .. kind .. " busy: second press waits, neither refused nor said to be done", second[#second])
  w.mute[UID] = nil
  run(150)
  check(got("A", from, BATTERY_WRITES) == "176 250 176 250" and not _G.rfsuite.tasks.savePipeline.run
      and not _G.rfsuite.tasks.savePipeline.waiting,
    "battery " .. kind .. " busy: each chain finishes exactly once", got("A", from, BATTERY_WRITES))
  check(lastProfile() == target and second[#second] == "ok", "battery " .. kind .. " busy: the board ends on the second press",
    tostring(lastProfile()) .. " " .. tostring(second[#second]))
  local flight = _G.rfsuite.session.flightlog
  check(first[#first] ~= "ok" and ((kind == "menu" and w.widget._batteryProfileWrite == nil)
      or (kind == "pick" and w.widget.state.batteryPick.writing == nil and flight and flight.batteryId == "A2")),
    "battery " .. kind .. " busy: superseded ticket cannot record a pack or strand the view", flight and flight.batteryId)
  if kind == "pick" then
    check(not w.widget.state.batteryPick.selectionRequest and (not flight or not flight.pendingSelection),
      "battery pick busy: replacement releases both pending selection owners")
  end
end

-- Stop both callback attempts before either can report. The shared run still publishes the
-- ticket result, recovered by the existing dashboard job, without retransmitting anything.
for _, kind in ipairs({ "menu", "pick" }) do
  readyBattery()
  w.mute[UID] = true
  local reports, from = {}, w.cycle
  batteryPress(kind, reports)
  local callback = _G.rfsuite.tasks.savePipeline.run.desc.onDone
  local firstLine = debug.getinfo(callback, "S").linedefined + 1
  local stopped = 0
  w.mute[UID] = nil
  debug.sethook(function(_, line)
    if stopped < 2 and line == firstLine and debug.getinfo(2, "f").func == callback then
      stopped = stopped + 1
      error("CPU limit, battery completion test", 0)
    end
  end, "l")
  for _ = 1, 150 do
    local ok, err = pcall(pass)
    if not ok then assert(string.find(tostring(err), "CPU limit", 1, true), err) end
    if stopped == 2 and not _G.rfsuite.tasks.savePipeline.run then break end
  end
  debug.sethook()
  check(stopped == 2, "battery " .. kind .. " callback: both attempts really stopped", stopped)
  run(100)
  check(reports[#reports] == "ok" and not _G.rfsuite.tasks.savePipeline.run
      and got("A", from, BATTERY_WRITES) == "176 250",
    "battery " .. kind .. " callback: ticket settles without another write")
  check(kind == "menu" and w.widget._batteryProfileWrite == nil
      or kind == "pick" and w.widget.state.batteryPick.writing == nil
        and _G.rfsuite.session.flightlog.batteryId == "A1",
    "battery " .. kind .. " callback: no stranded reporter or pick")
end

-- An interrupted dispatch after the caller has published the ticket must fail with no
-- MSP write, rather than leaving its reporter or outstanding pick waiting forever.
for _, kind in ipairs({ "menu", "pick" }) do
  readyBattery()
  local BatteryPick = _G.rfsuite.require("lib/battery_pick.lua")
  local original = BatteryPick.applyProfile
  BatteryPick.applyProfile = function()
    error("CPU limit, battery dispatch test", 0)
  end
  local reports, from = {}, w.cycle
  local ok, err = pcall(batteryPress, kind, reports)
  BatteryPick.applyProfile = original
  check(not ok and string.find(tostring(err), "CPU limit", 1, true), "battery " .. kind .. " dispatch: stopped after ticket publication")
  run(100)
  local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
  check(reports[#reports] == "failed" and got("A", from, BATTERY_WRITES) == "" and not (shared and shared.run)
      and (kind == "menu" and w.widget._batteryProfileWrite == nil
        or kind == "pick" and w.widget.state.batteryPick.writing == nil),
    "battery " .. kind .. " dispatch: abandoned ticket terminal failure")
end

-- A successful FC write is carried to the next card job. Simulate an interrupted runtime
-- identity publication after the real wire answer, where the link/session still hold A but
-- the runtime's UID has moved to B. The old pack must not be booked to either model.
for _, unknown in ipairs({ false, true }) do
  readyBattery(unknown)
  local reports = {}
  batteryPress("pick", reports)
  assert(run(120, function() return w.widget._batteryPickWritten ~= nil end), "control: real profile write answered")
  local state = Msp().getState()
  assert(state.values.mcuId == state.link.id and _G.rfsuite.session.mcu_id == state.link.id)
  state.values.mcuId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
  local apply
  for _, method in pairs(w.widget) do apply = apply or find(method, "batteryPickApplyStep") end
  apply(w.widget)
  local flight = _G.rfsuite.session.flightlog
  check(reports[#reports] == "failed" and (not flight or flight.batteryId ~= "A1"),
    "battery pick: interrupted UID publication refuses the old pack before card record (" .. tostring(unknown) .. ")")
end

-- A stopped UID publication cannot let an old battery record enter the transmit slot, even
-- though the mutable link id and published session id still look like the record's own.
for _, unknown in ipairs({ false, true }) do
  readyBattery(unknown)
  local state = Msp().getState()
  local id = state.values.mcuId
  state.values.mcuId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
  local reports, from = {}, w.cycle
  batteryPress("menu", reports)
  state.values.mcuId = id
  run(80)
  check(reports[#reports] == "failed" and got("A", from, BATTERY_WRITES) == "",
    "battery menu: pending UID publication refuses dispatch (" .. tostring(unknown) .. ")")
end
do
  readyBattery()
  local state = Msp().getState()
  local add = w.queue.add
  w.queue.add = function(self, msg)
    if msg.command == BATTERY_PROFILE then
      state.values.mcuId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
    end
    return add(self, msg)
  end
  local reports, from = {}, w.cycle
  batteryPress("menu", reports)
  run(100)
  w.queue.add = add
  check(reports[#reports] == "failed" and got("A", from, BATTERY_WRITES) == "",
    "battery menu: pending UID publication between UID answer and first write withholds that write")
end

-- The dashboard's suggested-functions writer plans from two replies, then
-- changes only the planned slots. Its confirmation must not authorize a
-- different FC or a write beside an already active save.
local SET_ADJUSTMENT, ADJUSTMENT_RANGE = 53, 156
local ADJUSTMENT_WRITES = { [SET_ADJUSTMENT] = true, [EEPROM] = true }
local function adjustmentPlan()
  newWorld()
  local setup = _G.rfsuite.require("widgets/dashboard/inflight/fcsetup.lua")
  local prime = _G.rfsuite.require("widgets/dashboard/inflight/prime.lua")
  local records = {}
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local original = reply(cmd, data)
    if cmd == SET_ADJUSTMENT then
      local record = {}
      for i = 2, #data do record[i - 1] = data[i] end
      records[data[1]] = record
      return {}
    elseif cmd == ADJUSTMENT_RANGE then
      return records[data[1]] or original
    end
    return original
  end
  local action = setup.newRun({ bank_ch = 11, value_ch = 12, step = 2, step_headspeed = 25 })
  action.boardOnLink, action.board = prime.boardOnLink, prime.boardOnLink()
  assert(action.board, "adjustment setup requires an identified board")
  assert(setup.begin(action, {}), "adjustment plan did not start")
  assert(run(400, function()
    setup.tick(action, {})
    return action.phase == setup.PHASE_PLANNED
  end), "adjustment plan did not finish")
  assert(action.plan and action.plan.ok and #action.plan.slots == 36, "fixture needs a 36-slot plan")
  return setup, action
end

local function finishAdjustment(setup, action)
  return run(1200, function()
    setup.tick(action, {})
    return action.phase == setup.PHASE_DONE or action.phase == setup.PHASE_ERROR
  end)
end

do
  local setup, action = adjustmentPlan()
  local from = w.cycle
  check(setup.apply(action, {}) and finishAdjustment(setup, action), "adjustment setup: confirmed run finishes")
  local expected, actual, first = {}, {}, nil
  for _, entry in ipairs(action.plan.slots) do
    expected[#expected + 1] = table.concat(setup.encodeSlot(entry.slot0, entry.record), ",")
  end
  for _, entry in ipairs(w.log) do
    if entry.at > from and entry.board == "A" then
      if entry.cmd == UID or ADJUSTMENT_WRITES[entry.cmd] then first = first or entry.cmd end
      if entry.cmd == SET_ADJUSTMENT then actual[#actual + 1] = table.concat(entry.bytes, ",") end
    end
  end
  check(first == UID, "adjustment setup: fresh UID precedes every planned write", first)
  check(table.concat(actual, " ") == table.concat(expected, " "),
    "adjustment setup: exact 36 planned write payloads")
  check(got("A", from, { [EEPROM] = true }) == "250" and action.report and action.report.verdict == "match",
    "adjustment setup: one EEPROM and complete read-back")
end

for _, scenario in ipairs({ "swap", "unanswered" }) do
  local setup, action = adjustmentPlan()
  if scenario == "swap" then w.board = "B" else w.mute[UID] = true end
  local from = w.cycle
  setup.apply(action, {})
  finishAdjustment(setup, action)
  check(got(w.board, from, ADJUSTMENT_WRITES) == "",
    "adjustment setup " .. scenario .. ": no adjustment or EEPROM reaches the board")
  check(action.phase == setup.PHASE_ERROR,
    "adjustment setup " .. scenario .. ": the refused write ends visibly")
  check(action.error == (scenario == "swap" and "board_changed" or "fc_unanswered"),
    "adjustment setup " .. scenario .. ": distinguishes contrary and unanswered UID", action.error)
end

do
  local setup, action = adjustmentPlan()
  w.mute[SET_ADJUSTMENT] = true
  local from = w.cycle
  setup.apply(action, {})
  finishAdjustment(setup, action)
  check(got("A", from, { [EEPROM] = true }) == "" and action.phase == setup.PHASE_ERROR,
    "adjustment setup: a lost slot answer never commits the partial plan")
end

do
  local setup, action = adjustmentPlan()
  w.mute[UID] = true
  local link = Msp().getState().link
  local ticket = {}
  check(Pipeline().startBackground({
    pageId = "occupied_slot", ticket = ticket,
    steps = {{ command = 95, payload = {} }}
  }, { link = link, id = link.id }), "adjustment setup busy: positive control occupies the shared slot")
  local from = w.cycle
  check(setup.apply(action, {}) and action.phase == setup.PHASE_WRITING and Pipeline().isWaiting(action.ticket),
    "adjustment setup busy: the confirmed set-up waits for the slot", action.error)
  check(not Pipeline().cancelBackground({}), "adjustment setup busy: a different ticket cannot cancel the run")
  for _ = 1, 20 do setup.tick(action, {}); run(1) end
  check(got("A", from, ADJUSTMENT_WRITES) == "" and action.phase == setup.PHASE_WRITING,
    "adjustment setup busy: no slot write goes out beside the save", action.error)
  check(Pipeline().cancelBackground(ticket), "adjustment setup busy: the owner can release its own run")
  w.mute[UID] = nil
  local slots = #action.plan.slots
  finishAdjustment(setup, action)
  check(action.phase == setup.PHASE_DONE and got("A", from, ADJUSTMENT_WRITES) == string.rep("53 ", slots) .. "250",
    "adjustment setup busy: it is carried out once the slot is free, every slot once", tostring(action.phase) .. " " .. tostring(action.error))
end

-- Waiting, and closed by the pilot: the set-up is taken back, and nothing of it is written later.
do
  local setup, action = adjustmentPlan()
  w.mute[UID] = true
  local link, ticket = Msp().getState().link, {}
  assert(Pipeline().startBackground({ pageId = "occupied_slot", ticket = ticket, steps = {{ command = 95, payload = {} }} },
    { link = link, id = link.id }))
  local from = w.cycle
  assert(setup.apply(action, {}) and Pipeline().isWaiting(action.ticket), "control: the set-up waits")
  check(Pipeline().cancelBackground(action.ticket) and not Pipeline().isWaiting(action.ticket), "adjustment setup waiting: it can be taken back")
  Pipeline().cancelBackground(ticket)
  w.mute[UID] = nil
  finishAdjustment(setup, action)
  run(60)
  check(got("A", from, ADJUSTMENT_WRITES) == "" and action.phase == setup.PHASE_ERROR,
    "adjustment setup waiting: taken back, nothing of it is written later", got("A", from, ADJUSTMENT_WRITES))
end

for _, interrupted in ipairs({ false, true }) do
  local setup, action = adjustmentPlan()
  local from = w.cycle
  assert(setup.apply(action, {}))
  assert(run(400, function()
    setup.tick(action, {})
    return got("A", from, { [SET_ADJUSTMENT] = true }) == "53"
  end), "adjustment setup cancellation: first slot never went out")
  if interrupted then
    -- Cut the cancellation after its first assignment; the setup job is no
    -- longer driven, but the shared pipeline and its send guards are.
    action.cancelled = true
  else
    setup.cancel(action)
  end
  run(100)
  check(got("A", from, ADJUSTMENT_WRITES) == "53",
    "adjustment setup cancellation: no later slot or EEPROM is sent (stopped=" .. tostring(interrupted) .. ")")
  check(action.ticket and action.ticket.result and not action.ticket.result.saved
      and _G.rfsuite.tasks.savePipeline.run == nil,
    "adjustment setup cancellation: terminal ticket and released slot (stopped=" .. tostring(interrupted) .. ")")
end

do
  local setup, action = adjustmentPlan()
  local refusal
  action.groundRefusal = function() return refusal end
  local from = w.cycle
  assert(setup.apply(action, {}))
  assert(run(400, function()
    setup.tick(action, {})
    return got("A", from, { [SET_ADJUSTMENT] = true }) == "53"
  end), "adjustment setup rotor gate: first slot never went out")
  refusal = "rotor_running"
  -- The surface has not run since the ground permission changed.
  run(100)
  check(got("A", from, ADJUSTMENT_WRITES) == "53",
    "adjustment setup rotor gate: no further slot or EEPROM is sent without ground permission")
  check(action.ticket and action.ticket.result and not action.ticket.result.saved,
    "adjustment setup rotor gate: the shared run ends failed")
end

do
  local setup, action = adjustmentPlan()
  local add = w.queue.add
  local stopped = false
  w.queue.add = function(self, msg)
    if msg.command == EEPROM and msg.client == setup.CLIENT then
      msg.processReply = function()
        stopped = true
        error("CPU limit", 0)
      end
    end
    return add(self, msg)
  end
  local from = w.cycle
  assert(setup.apply(action, {}))
  for _ = 1, 800 do
    local ok, err = pcall(pass)
    if not ok then
      assert(stopped and err == "CPU limit", tostring(err))
      break
    end
    setup.tick(action, {})
  end
  assert(stopped, "adjustment setup cancel: commit reply was never interrupted")
  setup.cancel(action)
  w.queue.add = add
  check(action.ticket and action.ticket.result and action.ticket.result.saved
      and action.ticket.result.commitSent and action.ticket.result.reason == "cancelled",
    "adjustment setup cancel: an observed EEPROM acknowledgement survives a stopped callback")
  run(40)
  check(got("A", from, { [EEPROM] = true }) == "250"
      and _G.rfsuite.tasks.savePipeline.run == nil,
    "adjustment setup cancel: no duplicate commit and no occupied shared slot")
end

finish()
