-- The board identity check before a save, on the setup pages and the ELRS sync.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity_setup.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save board identity, setup pages and the ELRS sync")

-- The single-record Controls pages must accept a fresh record when a late UID
-- arrives, reject partial replies, and ignore retained callbacks from older reads.
do
  local page = "flight_tuning_advanced_filters_page"
  local writes = { [93] = true, [EEPROM] = true, [REBOOT] = true }
  local function records()
    local raw = {2, 1, 123, 0, 2, 45, 1, 29, 1, 16, 1, 63, 1, 51, 1,
      89, 0, 231, 0, 3, 83, 55, 0, 173, 1, 3, 41}
    FC.replies[92] = raw
    return raw
  end
  for _, board in ipairs({ "A", "B" }) do
    newWorld(true)
    local raw = records()
    reopenPage(page, false)
    local label = page .. " late UID " .. board
    check(Msp().pageLink().id == nil and w.page.canSave(), label .. ": record read before UID")
    w.mute[92] = true
    w.board = board
    w.mute[UID] = nil
    assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end))
    check(Msp().pageReadNeedsRefresh(), label .. ": UID alone cannot renew record")
    checkReadRequired(label, writes)
    w.mute[92] = nil
    w.state.preferences.general.reload_confirm = false
    Pipeline().dismiss(); w.state.saveOutcome = nil
    hidden("onReload")()
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end))
    check(not Msp().pageReadNeedsRefresh(), label .. ": complete identified reply renews record")
    local session = _G.rfsuite.session
    check(session.filter_config ~= nil and session.filter_config == find(w.page.onSave, "ui").runtime.record, label .. ": the session holds the page's record")
    local ui = assert(find(w.page.onSave, "ui"))
    ui.config.gyro_lpf1_static_hz = 124; ui.dirty = true
    local expected = { table.unpack(raw) }; expected[3] = 124
    local from = w.cycle
    save()
    local result = outcome()
    check(result and result.saved and got(board, from, writes) == "93 250", label .. ": ordinary edit saves without reboot", got(board, from, writes))
    check(bytes(board, from, 93) == table.concat(expected, ","), label .. ": exact full record preserves all unedited raw fields", bytes(board, from, 93))
  end
  openPage(page, false)
  local session = _G.rfsuite.session
  local api = assert(_G.rfsuite.require("tasks/msp/api/filter_config.lua"))
  local accepted = session.filter_config
  local initial = table.concat(api.buildWritePayload(accepted), ",")
  local response = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = response(cmd, data)
    if cmd == 92 then return { table.unpack(reply, 1, 26) } end
    return reply
  end
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.queue:isProcessed() end))
  check(not w.page.canSave() and session.filter_config == accepted and table.concat(api.buildWritePayload(accepted), ",") == initial,
    page .. ": partial reply cannot replace accepted record")
  local from = w.cycle
  save(); run(80)
  check(got("A", from, writes) == "", page .. ": partial reply sends no settings write")
  FC.dynamicReply = response
  w.state.saveOutcome = nil; Pipeline().dismiss()
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end))
  w.mute[92] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 92 end))
  local oldMessage = w.queue.currentMessage
  local oldReply = assert(oldMessage.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end))
  w.mute[92] = nil
  local raw = records()
  reopenPage(page, false)
  accepted = session.filter_config
  initial = table.concat(api.buildWritePayload(accepted), ",")
  local old = { table.unpack(raw) }; old[3] = 155
  local ok = pcall(oldReply, oldMessage, old)
  check(ok and session.filter_config == accepted and table.concat(api.buildWritePayload(accepted), ",") == initial and w.page.canSave(),
    page .. ": closed visit cannot publish stale record")

  -- The peer preserves written settings and reports the RTC reset and its
  -- later restoration. A verified restart must refresh the notch baseline.
  newWorld(false)
  raw = records()
  reopenPage(page, false)
  local rtc, draft = true, nil
  response = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local answer = response(cmd, data)
    if cmd == 93 then draft = { table.unpack(data) }
    elseif cmd == EEPROM and draft then FC.replies[92] = draft
    elseif cmd == REBOOT then rtc = false
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return { 0, rtc and 1 or 0 } end
    return answer
  end
  local ui = assert(find(w.page.onSave, "ui"))
  local expectedQ = ui.config.dyn_notch_q + 1
  ui.config.dyn_notch_q = expectedQ; ui.dirty = true
  from = w.cycle
  save()
  local result = outcome()
  check(result and result.saved and result.rebootProven and result.rtcVerified and got("A", from, writes) == "93 250 68",
    page .. ": changed notch stored and restart verified", got("A", from, writes))
  Pipeline().dismiss(); w.state.saveOutcome = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end))
  check(got("A", from, { [92] = true }) == "92" and _G.rfsuite.session.filter_config.dyn_notch_q == expectedQ,
    page .. ": verified restart refreshes the accepted record exactly once", got("A", from, { [92] = true }))
  from = w.cycle
  save()
  result = outcome()
  check(result and result.saved and not result.reboot and got("A", from, writes) == "93 250",
    page .. ": second unchanged save does not restart again", got("A", from, writes))
end

-- GPS is a two-read visit: the feature bit and complete configuration must
-- belong to the same current controller before the identity may be renewed.
for _, board in ipairs({ "A", "B" }) do
  newWorld(true)
  reopenPage("setup_gps_page", false)
  assert(run(400, function() return type(_G.rfsuite.session.setup_gps) == "table" and _G.rfsuite.session.setup_gps.provider ~= nil and w.queue:isProcessed() end), "GPS did not finish its actual read")
  check(Msp().pageLink().id == nil and w.page.canSave(), "GPS initial unidentified read " .. board)
  w.mute[36] = true
  waitForIdentity(board)
  checkReadRequired("GPS late UID " .. board, {[223] = true, [250] = true, [68] = true})
  Pipeline().dismiss(); w.state.saveOutcome = nil
  w.mute[36] = nil
  -- The page has asked again by itself; left unanswered for so long it has given up, and Reload asks once more.
  check(find(w.page.onSave, "ui").runtime.idRead == Msp().getState().link.id, "GPS late UID " .. board .. ": the page has read again by itself")
  w.state.preferences.general.reload_confirm = false
  if not run(400, function() return w.page.canSave() and w.queue:isProcessed() end) then
    hidden("onReload")()
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "GPS Reload did not finish")
  end
  check(not Msp().pageReadNeedsRefresh(), "GPS fresh complete reads renew late UID " .. board)
  local from = w.cycle
  save()
  local result = outcome()
  check(got(board, from, {[223] = true, [250] = true, [68] = true}) == "223 250 68" and result and result.saved,
    "GPS fresh record stores and restarts " .. board, got(board, from, {[223] = true, [250] = true, [68] = true}))
end

do
  newWorld(false)
  local reply = FC.dynamicReply
  local shortSeen = false
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == 132 then shortSeen = true; return {1, 0, 1, 1, 0} end
    return response
  end
  reopenPage("setup_gps_page", false, true)
  assert(run(400, function() return shortSeen and w.queue:isProcessed() end), "GPS short wire read did not settle")
  check(not w.page.canSave(), "GPS five-byte record cannot be saved")
  local from = w.cycle
  save(); run(50)
  check(got("A", from, {[223] = true, [250] = true, [68] = true}) == "", "GPS short read cannot start a write")
end

do
  newWorld(false)
  reopenPage("setup_gps_page", false)
  assert(run(400, function() return w.queue:isProcessed() end), "GPS read not settled")
  w.state.preferences.general.reload_confirm = false
  w.mute[132] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 132 end), "GPS reload not in flight")
  local oldMessage = w.queue.currentMessage
  local oldReply = assert(oldMessage.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end), "old GPS visit did not close")
  w.mute[132] = nil
  reopenPage("setup_gps_page", false)
  assert(run(400, function() return w.queue:isProcessed() end), "new GPS read not settled")
  local current = _G.rfsuite.session.setup_gps
  local ok = pcall(oldReply, oldMessage, {3, 5, 0, 0, 1, 1})
  check(ok and _G.rfsuite.session.setup_gps == current and current.provider ~= 3,
    "GPS closed callback cannot change newer visit")
end

do
  newWorld(false)
  local raw = {3, 5, 0, 0, 1, 1}
  FC.replies[132] = raw
  reopenPage("setup_gps_page", false)
  local reply = FC.dynamicReply
  local rtc, restarted, readAfter, draft = true, false, false, nil
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == 223 then draft = { table.unpack(data) }
    elseif cmd == EEPROM and draft then raw = draft
    elseif cmd == REBOOT then
      restarted, rtc = true, false
      raw[3] = raw[3] == 0 and 1 or 0
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return {0, rtc and 1 or 0}
    elseif cmd == 132 and restarted then readAfter = true; return raw end
    return response
  end
  save()
  local result = outcome()
  check(result and result.saved and result.rebootProven and restarted, "GPS stored record restart verified")
  Pipeline().dismiss(); w.state.saveOutcome = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "GPS did not settle after restart")
  local expected = raw[3]
  local ui = assert(find(w.page.onSave, "ui"))
  check(readAfter and ui.config.auto_config == expected, "GPS refresh accepts changed hidden FBUS field")
  local from = w.cycle
  save(); result = outcome()
  local sent = bytes("A", from, 223)
  check(result and result.saved and sent and tonumber(string.match(sent, "^[^,]+,[^,]+,([^,]+)")) == expected,
    "GPS second Save preserves hidden byte after restart", sent)
end

local controlRecords = {
  { page = "setup_controls_beepers_configuration_page", read = 184, write = 185, key = "setup_beepers", short = 5, api = "beeper_config" },
  { page = "setup_controls_beepers_dshot_page", read = 184, write = 185, key = "setup_beepers", short = 8, api = "beeper_config" },
  { page = "setup_controls_stats_page", read = 14, write = 15, key = "setup_controls_stats", short = 12, api = "flight_stats" },
  { page = "setup_radio_config_page", read = 66, write = 67, key = "setup_radio_config", short = 11, api = "rc_config", reboot = true },
  { page = "setup_accelerometer_page", read = 240, write = 239, key = "setup_accelerometer", short = 3, api = "acc_trim" }
}
for _, spec in ipairs(controlRecords) do
  local writes = { [spec.write] = true, [EEPROM] = true, [REBOOT] = true }
  for _, board in ipairs({ "A", "B" }) do
    openPage(spec.page, false, true)
    local label = spec.page .. " late UID " .. board
    check(Msp().pageLink().id == nil and w.page.canSave(), label .. ": record was read before UID")
    w.mute[spec.read] = true
    w.board = board
    w.mute[UID] = nil
    assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end), "Controls late UID missing")
    check(Msp().pageReadNeedsRefresh(), label .. ": identity alone does not renew record")
    checkReadRequired(label, writes)
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    w.state.preferences.general.reload_confirm = false
    w.mute[spec.read] = nil
    if spec.read == 66 or spec.read == 240 then
      -- These static pages require an explicit Reload after the first UID; they do not
      -- automatically re-read merely because the session signature changed.
      hidden("onReload")()
      assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "static record Reload did not finish")
    elseif not run(400, function() return w.page.canSave() and w.queue:isProcessed() end) then
      hidden("onReload")()
      assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Controls reload did not finish")
    end
    check(not Msp().pageReadNeedsRefresh(), label .. ": accepted record renews the read")
    local from = w.cycle
    save()
    local result = outcome()
    local expected = tostring(spec.write) .. " 250" .. (spec.reboot and " 68" or "")
    check(got(board, from, writes) == expected and result and result.saved and result.reboot == (spec.reboot == true),
      label .. ": complete unchanged record saves with its original restart policy", got(board, from, writes))
  end

  openPage(spec.page, false, true)
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == spec.read then return { table.unpack(response, 1, spec.short) } end
    return response
  end
  waitForIdentity("B")
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.queue:isProcessed() end), "partial Controls reload did not finish")
  check(not w.page.canSave() and Msp().pageReadNeedsRefresh(), spec.page .. ": partial reply cannot renew record")
  checkReadRequired(spec.page .. " partial reply", writes)
  FC.dynamicReply = reply
  w.state.saveOutcome = nil
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "valid Controls reload did not finish")
  check(not Msp().pageReadNeedsRefresh(), spec.page .. ": complete reply renews record")

  -- Replay an actual old queued callback after a new visit has loaded its record.
  openPage(spec.page, false)
  local function firstNumberField()
    local children = {}
    w.page.build({children=children,x=0,y=0,w=700,h=400,i18n=w.state.i18n})
    for _, node in ipairs(children) do
      if node.type == "numberEdit" and type(node.set) == "function" then return node end
    end
  end
  local retainedField = (spec.read == 66 or spec.read == 240) and assert(firstNumberField()) or nil
  w.state.preferences.general.reload_confirm = false
  w.mute[spec.read] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == spec.read end), "Controls reload not in flight")
  local oldMessage = w.queue.currentMessage
  local oldReply = assert(oldMessage.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end), "Controls visit did not close")
  w.mute[spec.read] = nil
  reopenPage(spec.page, false)
  local session = _G.rfsuite.session
  local current = session[spec.key]
  assert(type(current) == "table", "control: new visit read Controls record")
  local api = assert(_G.rfsuite.require("tasks/msp/api/" .. spec.api .. ".lua"))
  local bytes = table.concat(api.buildWritePayload(current), ",")
  local oldRecord = { table.unpack(FC.replies[spec.read]) }
  oldRecord[1] = (oldRecord[1] + 1) % 256
  local ok = pcall(oldReply, oldMessage, oldRecord)
  check(ok and session[spec.key] == current and table.concat(api.buildWritePayload(current), ",") == bytes and w.page.canSave(),
    spec.page .. ": closed visit reply does not affect current record")
  if retainedField then
    local freshField=assert(firstNumberField())
    local before=freshField.get()
    retainedField.set(retainedField.get()+1)
    check(freshField.get()==before and not w.page.hasUnsavedChanges(),spec.page..": closed visit setter cannot change new record")
  end

  -- Replay the current request's actual callback after the runtime has learned
  -- a different UID but before that UID reaches the link/session publication.
  w.state.preferences.general.reload_confirm = false
  w.mute[spec.read] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == spec.read end), "Controls current reload not in flight")
  local message = w.queue.currentMessage
  local callback = assert(message.processReply)
  w.mute[spec.read] = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Controls current record not accepted")
  local mspState = Msp().getState()
  local currentId = mspState.values.mcuId
  assert(currentId ~= nil and message.__pageReadId == currentId and message.__for == mspState.pageVisit.link,
    "control: callback carries accepted actual UID and visit")
  current = session[spec.key]
  bytes = table.concat(api.buildWritePayload(current), ",")
  if spec.read == 66 or spec.read == 240 then
    local field=assert(firstNumberField())
    local nextValue=field.get()+1
    field.set(nextValue)
    check(field.get()==nextValue and w.page.hasUnsavedChanges(),spec.page..": current setter updates actual accepted record")
    callback(message,oldRecord)
    check(field.get()==nextValue and w.page.hasUnsavedChanges() and session[spec.key]==current,
      spec.page..": replay of already accepted read cannot discard later edit")
  end
  mspState.values.mcuId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
  callback(message, oldRecord)
  mspState.values.mcuId = currentId
  check(session[spec.key] == current and table.concat(api.buildWritePayload(current), ",") == bytes and find(w.page.onSave, "ui").runtime.record == current,
    spec.page .. ": mixed UID rejects a replayed current read")
end

-- Radio Config keeps the full 12-byte record. Older firmware has the editable arming
-- throttle and the minimum-throttle clamp; on supported newer firmware the hidden field
-- remains exactly as read and does not impose that legacy clamp.
for _, legacy in ipairs({ true, false }) do
  local raw = {220,5,254,1,176,4,76,4,208,7,9,13} -- arm 1200, min 1100
  newWorld(false, function(replies)
    replies[66] = {table.unpack(raw)}
  end)
  -- The suite refuses API 12.08 at connection. Exercise the retained legacy clamp
  -- by supplying that version to the already connected page's local fixture only.
  if legacy then
    Msp().getState().values.apiVersion = "12.08"
    _G.rfsuite.session.apiVersion = "12.08"
  end
  reopenPage("setup_radio_config_page",false)
  local label = legacy and "legacy Radio" or "modern Radio"
  local ui = assert(find(w.page.onSave,"ui"))
  check(ui.config.rc_min_throttle == (legacy and 1210 or 1100), label .. ": only legacy read applies clamp")
  local session = _G.rfsuite.session
  check(session.setup_radio_config.rc_min_throttle == 1100, label .. ": raw read cache preserves unmodified minimum")
  local children={}
  w.page.build({children=children,x=0,y=0,w=700,h=400,i18n=w.state.i18n})
  local arming
  for i,node in ipairs(children) do if node.type=="label" and node.text=="Arming" then arming=children[i+1] end end
  check((arming~=nil)==legacy,label..": arming control matches API")
  if arming then arming.set(1450) end
  local expected={table.unpack(raw)}
  if legacy then expected[5],expected[6],expected[7],expected[8]=170,5,180,5 end -- arm 1450, min 1460
  local from=w.cycle
  local rtc,draft=true,nil
  local original=FC.dynamicReply
  FC.dynamicReply=function(cmd,data)
    local reply=original(cmd,data)
    if cmd==67 then draft={table.unpack(data)}
    elseif cmd==EEPROM and draft then FC.replies[66]=draft
    elseif cmd==REBOOT then rtc=false
    elseif cmd==246 then rtc=true
    elseif cmd==187 then return {0,rtc and 1 or 0} end
    return reply
  end
  save();local result=outcome()
  check(result and result.saved and result.rebootProven and result.rtcVerified and got("A",from,{[67]=true,[250]=true,[68]=true})=="67 250 68",
    label..": write, commit and original restart are verified")
  check(bytes("A",from,67)==table.concat(expected,","),label..": payload preserves raw untouched fields and expected clamp",bytes("A",from,67))
  Pipeline().dismiss(); w.state.saveOutcome=nil
  check(run(400,function()return w.page.canSave() and w.queue:isProcessed() and type(session.setup_radio_config)=="table" end),
    label..": stored reboot reads a fresh accepted record")
  check(type(session.setup_radio_config)=="table" and table.concat(_G.rfsuite.require("tasks/msp/api/rc_config.lua").buildWritePayload(session.setup_radio_config),",")==table.concat(expected,","),
    label..": reboot publishes actual new record")
end

-- A committed radio record is invalidated across restart even if both terminal
-- page callbacks are interrupted by the instruction budget. Read the actual
-- newly reported record before a second save; do not rely on an old UI draft.
do
  newWorld(false)
  reopenPage("setup_radio_config_page", false)
  local raw = { table.unpack(FC.replies[66]) }
  local rtc, restarted, readAfter, draft = true, false, false, nil
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == 67 then draft = { table.unpack(data) }
    elseif cmd == EEPROM and draft then raw = draft
    elseif cmd == REBOOT then
      restarted, rtc = true, false
      raw[11] = (raw[11] + 1) % 100
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return {0, rtc and 1 or 0}
    elseif cmd == 66 and restarted then readAfter = true; return raw end
    return response
  end
  save()
  local shared = assert(_G.rfsuite.tasks.savePipeline)
  assert(run(80, function() return shared.run ~= nil end), "Radio save did not reach actual shared dispatcher")
  local callback = assert(shared.run.desc.onDone)
  local info = debug.getinfo(callback, "SL")
  local firstLine
  for line in pairs(info.activelines) do
    if line > info.linedefined and (not firstLine or line < firstLine) then firstLine = line end
  end
  local stops = 0
  debug.sethook(function(_, line)
    if stops < 2 and line == firstLine and debug.getinfo(2, "f").func == callback then
      stops = stops + 1
      error("CPU limit, Radio terminal callback test", 0)
    end
  end, "l")
  for _ = 1, 650 do
    local ok, err = pcall(pass)
    if not ok then assert(string.find(tostring(err), "CPU limit", 1, true), err) end
    if shared.run == nil and shared.outcome then break end
  end
  debug.sethook()
  local result = shared.outcome and shared.outcome.result
  check(stops == 2 and result and result.saved and result.rebootProven and restarted and not shared.run,
    "Radio both terminal callbacks stopped after a verified restart", stops)
  Pipeline().dismiss(); w.state.saveOutcome = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Radio post-restart page did not settle")
  local ui = assert(find(w.page.onSave,"ui"))
  local expectedDeadband = raw[11]
  local record = _G.rfsuite.session.setup_radio_config
  check(readAfter and record and record.rc_deadband == expectedDeadband and ui.config.rc_deadband == expectedDeadband,
    "Radio recovers actual new record after both stopped terminal callbacks")
  local from = w.cycle
  save(); result = outcome()
  local sent = {}
  for field in string.gmatch(bytes("A",from,67) or "", "[^,]+") do sent[#sent + 1] = tonumber(field) end
  check(result and result.saved and sent[11] == expectedDeadband,
    "Radio second save uses fresh post-restart record after stop", bytes("A",from,67))
end

-- Both Blackbox pages write the entire configuration record; the Configuration
-- page also writes the debug record after reading STATUS and FEATURE_CONFIG.
-- Every required reply must belong to the same current identified sequence.
local blackboxPages = {
  { page = "setup_controls_blackbox_configuration_page", reads = {101, 36, 80, 59}, commands = "81 60 250 68" },
  { page = "setup_controls_blackbox_logging_page", reads = {36, 80}, commands = "81 250" }
}
local BLACKBOX_WRITES = { [81] = true, [60] = true, [EEPROM] = true, [REBOOT] = true }
for _, spec in ipairs(blackboxPages) do
  local page = spec.page
  for _, board in ipairs({ "A", "B" }) do
    openPage(page, false, true)
    local label = page .. " late UID " .. board
    check(Msp().pageLink().id == nil and w.page.canSave(), label .. ": complete record before UID")
    w.mute[80] = true
    w.board = board
    w.mute[UID] = nil
    assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end), "Blackbox late UID missing")
    check(Msp().pageReadNeedsRefresh(), label .. ": UID alone cannot renew the record")
    checkReadRequired(label, BLACKBOX_WRITES)
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    w.state.preferences.general.reload_confirm = false
    w.mute[80] = nil
    if not run(400, function() return w.page.canSave() and w.queue:isProcessed() end) or Msp().pageReadNeedsRefresh() then
      hidden("onReload")()
      assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Blackbox identified reload did not finish")
    end
    check(not Msp().pageReadNeedsRefresh(), label .. ": complete identified sequence renews provenance")
    local ui = assert(find(w.page.onSave, "ui"))
    local expected = assert(_G.rfsuite.require("tasks/msp/api/blackbox_config.lua"))
    local record = ui.cfg
    if #spec.reads == 4 then
      record.gracePeriod = (record.gracePeriod + 1) % 256
      ui.debug.debug_axis = (ui.debug.debug_axis + 3) % 256
    else
      record.fields = record.fields ~ 1
    end
    ui.dirty = true
    local payload = table.concat(expected.buildWritePayload(record), ",")
    local debugPayload = ui.debug and table.concat(_G.rfsuite.require("tasks/msp/api/debug_config.lua").buildWritePayload(ui.debug), ",")
    local from = w.cycle
    save()
    local result = outcome()
    check(got(board, from, BLACKBOX_WRITES) == spec.commands and result and result.saved, label .. ": original writes and EEPROM", got(board, from, BLACKBOX_WRITES))
    check(bytes(board, from, 81) == payload, label .. ": exact full configuration payload", bytes(board, from, 81))
    if debugPayload then check(bytes(board, from, 60) == debugPayload, label .. ": exact debug payload", bytes(board, from, 60)) end
  end

  -- A short reply in any required record must keep the previous complete
  -- session copy and cannot authorize a write. STATUS's generic parser accepts
  -- shortened payloads, but this page requires its complete record.
  for _, command in ipairs(spec.reads) do
    openPage(page, false)
    local label = page .. " short " .. command
    local session = _G.rfsuite.session
    local before = session.blackbox
    local response = FC.dynamicReply
    FC.dynamicReply = function(cmd, data)
      local reply = response(cmd, data)
      local msg = w.queue.currentMessage
      if cmd == command and msg and msg.__pageVisit == Msp().getState().pageVisit then
        local n = cmd == 101 and 1 or #reply - 1
        return { table.unpack(reply, 1, n) }
      end
      return reply
    end
    _G.rfsuite.require("tasks/msp/cache.lua").clear(command)
    w.state.preferences.general.reload_confirm = false
    hidden("onReload")()
    assert(run(400, function() return w.queue:isProcessed() end), "Blackbox partial read not settled")
    check(not w.page.canSave() and session.blackbox == before, label .. ": incomplete sequence cannot replace the accepted record")
    local from = w.cycle
    save(); run(80)
    check(got("A", from, BLACKBOX_WRITES) == "", label .. ": no write or commit")
    FC.dynamicReply = response
    _G.rfsuite.require("tasks/msp/cache.lua").clear(command)
    w.state.saveOutcome = nil
    Pipeline().dismiss()
    hidden("onReload")()
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Blackbox complete read retry failed")
  end

  -- The runtime's real pending UID request is put between the first and the
  -- second page replies, so the resulting chain has mixed delivery evidence.
  do
    newWorld(true)
    local first, second = spec.reads[1], spec.reads[2]
    local Cache = _G.rfsuite.require("tasks/msp/cache.lua")
    for _, cmd in ipairs(spec.reads) do Cache.clear(cmd) end
    w.mute[first] = true
    local accepted, last, early = {}, {}, false
    local add = w.queue.add
    w.queue.add = function(self, msg)
      if msg.command == first or msg.command == second then
        local reply = msg.processReply
        if reply then
          msg.processReply = function(message, buf)
            if message.__pageVisit == Msp().getState().pageVisit and accepted[message.command] == nil then
              accepted[message.command] = message.__pageReadId or false
            end
            last[message.command] = message.__pageReadId or false
            return reply(message, buf)
          end
        end
      elseif msg.command == UID and msg.processReply then
        local reply = msg.processReply
        msg.processReply = function(message, buf)
          reply(message, buf)
          -- The ordinary signature-driven refresh is tested above. Hold that
          -- page trigger here to exercise the exact in-progress mixed chain.
          local ui = w.page and find(w.page.onSave, "ui")
          if ui and ui.runtime then ui.runtime.lastSessionSignature = _G.rfsuite.session.signature end
        end
      end
      return add(self, msg)
    end
    reopenPage(page, false, true)
    assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == first
      and w.queue.currentMessage.__pageVisit == Msp().getState().pageVisit and w.queue.retryCount == 1 end), "Blackbox first read not held")
    local state = Msp().getState()
    state.requestBackoffUntil = getTime() / 100
    state.pendingUidRead = true
    assert(run(30, function()
      local q = w.queue.queue
      for i = q.first, q.last do if q.data[i] and q.data[i].command == UID then return true end end
      return false
    end), "Blackbox UID was not queued behind the held first read")
    w.mute[first], w.mute[UID] = nil, nil
    assert(run(400, function()
      early = early or w.page.canSave() and last[first] ~= last[second]
      return accepted[second] ~= nil and w.queue:isProcessed()
    end), "Blackbox mixed identity read did not settle")
    check(accepted[first] == false and type(accepted[second]) == "string", page .. ": actual UID arrived between the first and second replies", tostring(accepted[first]) .. "/" .. tostring(accepted[second]))
    check(not early, page .. ": mixed sequence cannot enable Save")
    check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end) and type(last[first]) == "string"
      and last[first] == last[second] and not Msp().pageReadNeedsRefresh(), page .. ": it is read again, both records under the id", last[first])
  end

  -- Retained callbacks from a closed visit must not publish into the current
  -- visit or add a step to its pending read chain.
  do
    openPage(page, false)
    local first = spec.reads[1]
    local Cache = _G.rfsuite.require("tasks/msp/cache.lua")
    Cache.clear(first)
    w.state.preferences.general.reload_confirm = false
    w.mute[first] = true
    hidden("onReload")()
    assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == first
      and w.queue.currentMessage.__pageVisit == Msp().getState().pageVisit end), "Blackbox old read not in flight")
    local oldMessage = w.queue.currentMessage
    local callback = assert(oldMessage.processReply)
    w.full = false
    assert(run(60, function() return not pageOpen() end), "Blackbox visit did not close")
    Cache.clear(first)
    reopenPage(page, false, true)
    assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == first
      and w.queue.currentMessage.__pageVisit == Msp().getState().pageVisit end), "Blackbox new read not held")
    local ui = assert(find(w.page.onSave, "ui"))
    local feature, pidDelta = ui.featureBitmap, ui.pidDeltaUs
    local q = w.queue.queue
    local count = q.last - q.first + 1
    local reply = { table.unpack(FC.replies[first]) }
    reply[1] = (reply[1] + 1) % 256
    local ok = pcall(callback, oldMessage, reply)
    check(ok and ui.featureBitmap == feature and ui.pidDeltaUs == pidDelta and q.last - q.first + 1 == count,
      page .. ": closed visit cannot publish or append to the new chain")
    w.mute[first] = nil
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Blackbox replacement visit read failed")
  end
end

-- Failsafe records may have a variable channel count. A framed sequence of
-- whole channels belongs to its accepted page read and can renew provenance.
do
  local page, read, write = "setup_controls_failsafe_page", 77, 78
  local writes = { [write] = true, [EEPROM] = true }
  for _, board in ipairs({ "A", "B" }) do
    openPage(page, false, true)
    check(Msp().pageLink().id == nil and w.page.canSave(), "Failsafe initially read without UID " .. board)
    -- The page also refreshes on a changed session signature. Hold that
    -- actual read through identity publication so Save is tested before it
    -- can accept a new record from the identified controller.
    w.mute[read] = true
    w.board = board
    w.mute[UID] = nil
    assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end),
      "Failsafe late UID missing")
    check(Msp().pageReadNeedsRefresh(), "Failsafe UID alone cannot renew provenance " .. board)
    checkReadRequired("Failsafe late " .. board, writes)
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    w.state.preferences.general.reload_confirm = false
    w.mute[read] = nil
    if not run(400, function() return w.page.canSave() and w.queue:isProcessed() end) then
      hidden("onReload")()
      assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Failsafe identified reload did not finish")
    end
    check(not Msp().pageReadNeedsRefresh(), "Failsafe identified read renews provenance " .. board)
    local ui = assert(find(w.page.onSave, "ui"))
    ui.channels[2], ui.dirtyChannels[2], ui.dirty = { mode = 2, value = 1700 }, true, true
    ui.channels[4], ui.dirtyChannels[4] = { mode = 1, value = 1500 }, true
    local from = w.cycle
    save()
    local result = outcome()
    check(got(board, from, writes) == "78 78 250" and result and result.saved, "Failsafe dirty slots and commit " .. board, got(board, from, writes))
    check(bytes(board, from, write) == "1,2,164,6", "Failsafe first slot bytes", bytes(board, from, write))
  end
  openPage(page, false)
  w.state.preferences.general.reload_confirm = false
  w.mute[read] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == read end), "Failsafe old read not in flight")
  local message = w.queue.currentMessage
  local callback = assert(message.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end), "Failsafe visit did not close")
  w.mute[read] = nil
  reopenPage(page, false)
  local session = _G.rfsuite.session
  local current = session.setup_controls_failsafe
  local ok = pcall(callback, message, { 2, 164, 6 })
  check(ok and session.setup_controls_failsafe == current and w.page.canSave(), "Failsafe closed-visit reply cannot replace accepted record")

  openPage(page, false, true)
  check(Msp().pageLink().id == nil and w.page.canSave(), "Failsafe initial complete unidentified record")
  w.state.preferences.general.reload_confirm = false
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == read then return { table.unpack(response, 1, 47) } end
    return response
  end
  -- The malformed response must also cover the automatic signature refresh.
  waitForIdentity("B")
  hidden("onReload")()
  assert(run(400, function() return w.queue:isProcessed() end), "Failsafe truncated record did not settle")
  check(not w.page.canSave() and Msp().pageReadNeedsRefresh(), "Failsafe truncated channel cannot renew record")
  checkReadRequired("Failsafe truncated channel", writes)
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == read then return { table.unpack(response, 1, 48) } end
    return response
  end
  w.state.saveOutcome = nil
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Failsafe valid variable record did not settle")
  local ui = assert(find(w.page.onSave, "ui"))
  check(#ui.channels == 16 and not Msp().pageReadNeedsRefresh(), "Failsafe complete 16-channel record renews provenance")
  FC.dynamicReply = reply
end

-- Modes writes only the edited ranges, in their original slot order. The entire
-- five-reply read belongs to the visit, including the RX map at the end.
local MODE_WRITE = 35
local MODE_WRITES = { [MODE_WRITE] = true, [EEPROM] = true }
local MODE_PAGE = "setup_controls_modes_page"
local function editModes(two)
  local ui = assert(find(w.page.onSave, "ui"))
  for i = 1, two and 2 or 1 do
    local range = ui.modeRanges[i]
    range.auxChannelIndex = i + 5
    range.range = {start = 1300, ["end"] = 1700}
    ui.modeRangesExtra[i] = {id = range.id, modeLogic = 1, linkedTo = 0}
    ui.dirtySlots[i] = true
  end
  ui.dirty = true
end
local function readyModes(withoutId)
  openPage(MODE_PAGE, false, withoutId)
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Modes read did not finish")
  editModes(true)
end
for _, unknown in ipairs({false, true}) do
  readyModes(unknown)
  local from = w.cycle
  save()
  local result = outcome()
  local actual = got("A", from, MODE_WRITES)
  check(actual == "35 35 250" and result and result.saved, "Modes dirty slots and commit, unknown=" .. tostring(unknown), actual)
  check(bytes("A", from, MODE_WRITE) == "0,1,6,216,40,1,0", "Modes first edited slot bytes", bytes("A", from, MODE_WRITE))
  local second
  for _, e in ipairs(w.log) do
    if e.at > from and e.cmd == MODE_WRITE and e.bytes[1] == 1 then second = table.concat(e.bytes, ",") end
  end
  check(second == "1,0,7,216,40,1,0", "Modes second edited slot bytes", second)
end
do
  readyModes(false)
  silentSwap(0)
  local from = w.cycle
  save()
  local result = outcome()
  check(got("B", from, MODE_WRITES) == "" and result and result.reason == "other_board", "Modes silent swap refuses all writes", got("B", from, MODE_WRITES))
end
do
  readyModes(false)
  w.mute[UID] = true
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, MODE_WRITES) == "" and result and result.reason == "fc_unanswered",
    "Modes known controller that no longer answers UID refuses writes", got("A", from, MODE_WRITES))
end
for _, board in ipairs({"A", "B"}) do
  readyModes(true)
  waitForIdentity(board)
  checkReadRequired("Modes late " .. board, MODE_WRITES)
  Pipeline().dismiss()
  w.state.saveOutcome = nil
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "identified Modes reload did not finish")
  check(not Msp().pageReadNeedsRefresh(), "Modes complete identified sequence renews read, board " .. board)
  editModes(false)
  local from = w.cycle
  save()
  local result = outcome()
  check(got(board, from, MODE_WRITES) == "35 250" and result and result.saved, "Modes identified reload permits only its edited slot", got(board, from, MODE_WRITES))
end
do
  newWorld(true)
  _G.rfsuite.require("tasks/msp/cache.lua").clear(119)
  w.mute[119] = true
  local accepted, last, early = {}, {}, false
  local add = w.queue.add
  w.queue.add = function(self, msg)
    if msg.command == 119 or msg.command == 116 or msg.command == 238 then
      local reply = msg.processReply
      msg.processReply = function(message, buf)
        if accepted[message.command] == nil then accepted[message.command] = message.__pageReadId or false end
        last[message.command] = message.__pageReadId or false
        return reply(message, buf)
      end
    end
    return add(self, msg)
  end
  reopenPage(MODE_PAGE, false, true)
  assert(run(80, function()
    return w.queue.currentMessage and w.queue.currentMessage.command == 119 and w.queue.retryCount == 1
  end), "Modes first read was not held")
  -- Move the runtime retry's timer to this pass so its real UID message goes
  -- behind the held first read but before the remaining three requests.
  local state = Msp().getState()
  state.requestBackoffUntil = getTime() / 100
  state.pendingUidRead = true
  w.mute[119], w.mute[UID] = nil, nil
  assert(run(400, function()
    early = early or w.page.canSave() and last[119] ~= last[238]
    return accepted[238] ~= nil and w.queue:isProcessed()
  end), "Modes mixed identity read did not finish")
  check(accepted[119] == false and type(accepted[116]) == "string",
    "Modes mixed sequence control: UID arrived between the first and later replies")
  check(not early, "Modes mixed sequence cannot authorize a save")
  check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end) and type(last[119]) == "string"
    and last[119] == last[116] and last[119] == last[238] and not Msp().pageReadNeedsRefresh(),
    "Modes mixed sequence is read again, every record under the id", last[119])
end
for _, partial in ipairs({
  {extra = {20, 1, 0, 0}},
  {extra = {1, 1, 0, 0}},
  {ranges = {1, 0, 216, 40}, extra = {1, 1, 0, 0}}
}) do
  readyModes(true)
  waitForIdentity("A")
  w.state.preferences.general.reload_confirm = false
  local goodRanges, goodExtra = FC.replies[34], FC.replies[238]
  FC.replies[34] = partial.ranges or goodRanges
  FC.replies[238] = partial.extra
  local Cache = _G.rfsuite.require("tasks/msp/cache.lua")
  Cache.clear(34)
  Cache.clear(238)
  hidden("onReload")()
  local ui = assert(find(w.page.onSave, "ui"))
  check(run(400, function() return ui.runtime.readFailed == true and w.queue:isProcessed() end), "Modes short range record fails the read")
  check(Msp().pageReadNeedsRefresh() and not w.page.canSave(), "Modes partial identified sequence cannot renew the read")
  FC.replies[34], FC.replies[238] = goodRanges, goodExtra
  Cache.clear(34)
  Cache.clear(238)
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Modes complete read retry failed")
  check(not Msp().pageReadNeedsRefresh(), "Modes retry of complete sequence renews the read")
end
do
  readyModes(false)
  w.state.preferences.general.reload_confirm = false
  _G.rfsuite.require("tasks/msp/cache.lua").clear(116)
  w.mute[116] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 116 end), "Modes old read not in flight")
  local oldMessage = w.queue.currentMessage
  local oldReply = oldMessage.processReply
  w.full = false
  assert(run(60, function() return not pageOpen() end), "Modes visit did not close")
  w.mute[116] = nil
  reopenPage(MODE_PAGE, false)
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "replacement Modes read failed")
  local ui = assert(find(w.page.onSave, "ui"))
  local current = ui.boxNames
  local from = w.cycle
  local ok = pcall(oldReply, oldMessage, {65, 59, 66, 59})
  run(40)
  check(ok and ui.boxNames == current and w.page.canSave() and got("A", from, {[34] = true}) == "",
    "Modes closed visit reply does not change current record or queue another read")
end
for _, slot in ipairs({0, 1}) do
  readyModes(false)
  local add = w.queue.add
  w.queue.add = function(self, msg)
    if msg.command == MODE_WRITE and msg.payload[1] == slot then w.mute[MODE_WRITE] = true end
    return add(self, msg)
  end
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, MODE_WRITES) == (slot == 0 and "" or "35") and result and not result.saved,
    "Modes failed slot " .. slot .. " has no EEPROM commit", got("A", from, MODE_WRITES))
  check(w.page.hasUnsavedChanges(), "Modes failed slot " .. slot .. " keeps unsaved changes")
end
for _, holdCommand in ipairs({MODE_WRITE, EEPROM}) do
  readyModes(false)
  local push = Stubs.pushFrame
  local held = {}
  Stubs.pushFrame = function(frameType, data)
    local msg = w.queue.currentMessage
    if frameType == 0x7B and msg and msg.command == holdCommand then
      held[#held + 1] = {frameType, data}
      return
    end
    return push(frameType, data)
  end
  local from = w.cycle
  save()
  assert(run(80, function() return #held > 0 end), "Modes ACK was not held")
  local expected = holdCommand == MODE_WRITE and "35" or "35 35 250"
  check(got("A", from, MODE_WRITES) == expected, "Modes delayed ACK control: request reached the board " .. holdCommand)
  w.full = false
  assert(run(60, function() return not pageOpen() end), "Modes did not close while reply was held")
  local active = assert(_G.rfsuite.tasks.savePipeline.run, "Modes run ended before clock jump")
  for _ = 1, 310 do Stubs.tick() end
  check(getTime() / 100 - active.phaseStart.at > 30, "Modes delayed ACK control: first turn is past the deadline")
  Stubs.pushFrame = push
  for _, frame in ipairs(held) do push(frame[1], frame[2]) end
  local result = outcome()
  check(got("A", from, MODE_WRITES) == expected and result and result.status == "timeout" and not result.saved,
    "Modes delayed ACK after closed interval cannot advance or falsely confirm " .. holdCommand, got("A", from, MODE_WRITES))
  check(result and (result.commitSent == true) == (holdCommand == EEPROM),
    "Modes delayed ACK distinguishes uncertain commit from uncommitted ranges " .. holdCommand)
end
do
  readyModes(false)
  w.mute[43] = true
  assert(Pipeline().start({pageId = "other", steps = {{command = 43, payload = {}}}}), "other foreground save did not start")
  local from = w.cycle
  save()
  run(40)
  check(got("A", from, MODE_WRITES) == "", "Modes cannot start beside another shared save", got("A", from, MODE_WRITES))
end

-- ELRS-to-FC sync changes only the link fields of the actual accepted MSP 73
-- buffer. The receiver's parameter conversation is tested separately; supply
-- that conversation's completed labels here, then exercise the actual FC wire.
do
  -- The telemetry page waits for 73 and 44 together. Retain the actual
  -- second wire reply until the initial UID arrives, then replay its callback.
  newWorld(true)
  local delayed
  local add = w.queue.add
  w.queue.add = function(self, msg)
    if msg.command == 44 then
      local reply = msg.processReply
      msg.processReply = function(message, buf) delayed = {message = message, buf = buf, reply = reply} end
    end
    return add(self, msg)
  end
  w.queue.holds = function() return true end -- the reply kept back is on its way, not lost
  reopenPage("setup_telemetry_page", false, true)
  assert(run(400, function() return delayed and w.queue:isProcessed() end), "telemetry page's second wire reply not retained")
  check(Msp().pageLink().id == nil and not w.page.canSave(), "telemetry delayed-read control: both initial requests unbound, page not ready")
  w.queue.add = add
  waitForIdentity("A")
  local session = _G.rfsuite.session
  local telemetry, rx, record = session.telemetry_config, session.rx_config, session.telemetryConfigRecord
  delayed.reply(delayed.message, delayed.buf)
  check(session.telemetry_config == telemetry and session.rx_config == rx and session.telemetryConfigRecord == record,
    "telemetry page's late mixed read cannot replace the current display or accepted record")
  check(not w.page.canSave(), "telemetry page's late mixed read does not mark the page ready")
  w.queue.holds = nil
end
-- A replay after a newer accepted read of the same visit may not republish
-- the previous telemetry raw record or affect the user's current selection.
do
  newWorld(false)
  local retained
  local add = w.queue.add
  w.queue.add = function(self, msg)
    if msg.command == 73 and not retained then
      local reply = msg.processReply
      msg.processReply = function(message, buf)
        retained = { message = message, reply = reply, bytes = { table.unpack(buf) } }
        return reply(message, buf)
      end
    end
    return add(self, msg)
  end
  reopenPage("setup_telemetry_page", false)
  assert(retained, "telemetry first wire read retained")
  w.queue.add = add
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "telemetry newer read not settled")
  local session = _G.rfsuite.session
  local record, raw, parsed = session.telemetryConfigRecord, session.telemetryConfigBuffer, session.telemetry_config
  retained.bytes[13] = (retained.bytes[13] + 1) % 256
  local ok = pcall(retained.reply, retained.message, retained.bytes)
  check(ok and session.telemetryConfigRecord == record and session.telemetryConfigBuffer == raw and session.telemetry_config == parsed
    and w.page.canSave(), "telemetry retained same-visit read cannot change newer accepted buffers")
end

do
  newWorld(false)
  local reply = FC.dynamicReply
  local shortSeen = false
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == 44 then shortSeen = true; return {9} end
    return response
  end
  reopenPage("setup_telemetry_page", false, true)
  assert(run(400, function() return shortSeen and w.queue:isProcessed() end), "telemetry truncated receiver wire read did not settle")
  check(not w.page.canSave(), "telemetry truncated receiver record cannot be saved")
  local from = w.cycle
  save(); run(50)
  check(got("A", from, {[74] = true, [250] = true, [68] = true}) == "", "telemetry truncated receiver reply starts no save")
end

-- A restarted board can report changed raw fields, including unlisted sensor
-- slots. A second Save must use a fresh accepted record of that restart.
do
  openPage("setup_telemetry_page", false)
  local raw = { table.unpack(FC.replies[73]) }
  local reply = FC.dynamicReply
  local restarted, freshRead, rtc, draft = false, false, true, nil
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == 74 then draft = { table.unpack(data) }
    elseif cmd == EEPROM and draft then raw = draft
    elseif cmd == REBOOT then
      restarted, rtc = true, false
      raw[7] = raw[7] == 0 and 1 or 0
      raw[52] = 254
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return {0, rtc and 1 or 0}
    elseif cmd == 73 and restarted then freshRead = true; return raw end
    return response
  end
  local from = w.cycle
  save()
  local first = outcome()
  check(first and first.saved and first.rebootProven and restarted, "telemetry first restart proven")
  Pipeline().dismiss(); w.state.saveOutcome = nil
  assert(run(400, function() return w.queue:isProcessed() and w.page.canSave() end), "telemetry page did not settle after restart")
  local ui = assert(find(w.page.onSave, "ui"))
  check(freshRead and ui.telemetryBuffer[7] == raw[7] and ui.telemetryBuffer[52] == raw[52],
    "telemetry page accepts new raw fields after restart")
  local expectedPin = raw[7]
  local again = w.cycle
  save()
  local second = outcome()
  local payload = bytes("A", again, 74)
  local sent = {}
  for field in string.gmatch(payload or "", "[^,]+") do sent[#sent + 1] = tonumber(field) end
  check(got("A", from, {[74] = true, [250] = true, [68] = true}) == "74 250 68 74 250 68" and second and second.saved
    and sent[7] == expectedPin and sent[52] == 254,
    "telemetry second save preserves raw fields read after first reboot", payload)
end

local ELRS_PAGE = "diagnostics_elrs_link_page"
local ELRS_WRITE = 74
local ELRS_WRITES = {[ELRS_WRITE] = true, [EEPROM] = true}
local function readyElrs(withoutId, short, matching)
  newWorld(withoutId)
  if matching then
    local raw = {table.unpack(FC.replies[73])}
    raw[8], raw[9], raw[10], raw[11], raw[12] = 1, 244, 1, 4, 0
    FC.replies[73] = raw
  end
  if short then
    local raw = FC.replies[73]
    local shortRaw = {}
    for i = 1, 12 do shortRaw[i] = raw[i] end
    FC.replies[73] = shortRaw
  end
  reopenPage(ELRS_PAGE, false)
  local state = assert(find(w.page.build, "state"))
  assert(run(400, function() return state.answered and w.queue:isProcessed() end), "ELRS diagnostic telemetry read did not finish")
  return assert(find(w.page.build, "ElrsTask")), _G.rfsuite.session.telemetryConfigBuffer
end
local function syncElrs(task, forceCommit)
  task.start(task.MODE_ELRS_TO_ROTORFLIGHT, nil, forceCommit)
  local finalize = assert(find(task.wakeup, "finalize"))
  for i = 1, 100 do
    local name = debug.getupvalue(finalize, i)
    if not name then break end
    if name == "moduleRateLabel" then debug.setupvalue(finalize, i, "500Hz") end
    if name == "moduleRatioLabel" then debug.setupvalue(finalize, i, "1:4") end
  end
  finalize()
end
local function finishElrs(task)
  run(600, function() return not task.isRunning() and w.queue:isProcessed() end)
  return task.getStatus()
end
for _, force in ipairs({false, true}) do
  local task = readyElrs(false, false, true)
  local from = w.cycle
  syncElrs(task, force)
  local status = finishElrs(task)
  check(got("A", from, ELRS_WRITES) == (force and "250" or "")
    and status == (force and "status_rotorflight_updated" or "status_rf_matches_elrs"),
    "ELRS matching FC direct no-op and wizard explicit commit " .. tostring(force), got("A", from, ELRS_WRITES))
end
do
  readyElrs(false)
  local record = _G.rfsuite.session.telemetryConfigRecord
  local ok = Pipeline().startBackground({steps = {}, ticket = {}}, record.readIdentity)
  check(ok == false, "ELRS empty background steps remain refused by default")
  ok = Pipeline().startBackground({steps = {}, ticket = {}, commitOnly = true}, record.readIdentity)
  check(ok == false, "ELRS explicit commit-only also requires caller guard")
  ok = Pipeline().startBackground({steps = {unexpected = true}, ticket = {}, commitOnly = true,
    guard = function() return true end}, record.readIdentity)
  check(ok == false, "ELRS explicit commit-only rejects a nonempty map descriptor")
end
do
  local task = readyElrs(false, false, true)
  w.mute[EEPROM] = true
  local from = w.cycle
  syncElrs(task, true)
  local status = finishElrs(task)
  check(got("A", from, ELRS_WRITES) == "" and status == "status_rotorflight_save_failed",
    "ELRS failed explicit commit never claims saved", status)
end
do
  local task = readyElrs(false, false, true)
  silentSwap(0)
  local from = w.cycle
  syncElrs(task, true)
  finishElrs(task)
  check(got("B", from, ELRS_WRITES) == "", "ELRS explicit commit still checks the board identity")
end
do
  local task = readyElrs(false)
  -- Let the real driver finish while the caller has not yet consumed its ticket. The restart behind it is a run of its own.
  local wakeup = task.wakeup
  local from = w.cycle
  syncElrs(task)
  task.wakeup = function() end
  local write = assert(find(wakeup, "rfWrite"))
  local callback = assert(_G.rfsuite.tasks.savePipeline.run.desc.onDone)
  local firstLine = debug.getinfo(callback, "S").linedefined + 1
  local callbackStops = 0
  debug.sethook(function(_, line)
    if callbackStops < 2 and line == firstLine and debug.getinfo(2, "f").func == callback then
      callbackStops = callbackStops + 1
      error("CPU limit, ELRS completion test", 0)
    end
  end, "l")
  for _ = 1, 150 do
    local ok, err = pcall(pass)
    if not ok then assert(string.find(tostring(err), "CPU limit", 1, true), err) end
    if write.ticket.result and not (_G.rfsuite.tasks.savePipeline.run or {}).background then break end
  end
  debug.sethook()
  check(callbackStops == 2 and write.ticket.result ~= nil and not (_G.rfsuite.tasks.savePipeline.run or {}).background,
    "ELRS terminal ticket survives both interrupted callbacks", callbackStops)
  task.wakeup = wakeup
  local session = _G.rfsuite.session
  local stopped = false
  debug.sethook(function()
    if session.telemetry_config == write.stored.parsed and session.telemetryConfigRecord == nil then
      debug.sethook()
      stopped = true
      error("CPU limit", 0)
    end
  end, "", 1)
  local ok, err = pcall(wakeup)
  debug.sethook()
  check(stopped and not ok and err == "CPU limit", "ELRS terminal publication was actually interrupted")
  wakeup()
  check(task.getStatus() == "status_rotorflight_updated" and session.telemetryConfigRecord == write.stored,
    "ELRS terminal ticket recovers its interrupted session publication")
  check(got("A", from, ELRS_WRITES) == "74 250", "ELRS terminal retry sends no further FC message")
end
do
  local task = readyElrs(false)
  local from = w.cycle
  syncElrs(task)
  local write = assert(find(task.wakeup, "rfWrite"))
  local complete = assert(find(task.wakeup, "completeTask"))
  local callback = assert(_G.rfsuite.tasks.savePipeline.run.desc.onDone)
  local provider = assert(_G.rfsuite.elrs_config)
  -- The receiver walk is represented by its completed labels in this wire
  -- test. Establish the lease and a stale provider snapshot it would hold.
  provider.cancel(nil, "fixture")
  local drain = {owner = "diagnostics", crsf = {popFrame = function() end}, now = getTime() / 100}
  provider.drain(drain)
  drain.now = drain.now + 2
  provider.drain(drain)
  assert(provider.acquire("diagnostics"), "ELRS cleanup control did not acquire the provider")
  local identity = provider.currentIdentity()
  provider.publish(identity, {status = "ready", packetRate = "old"}, getTime() / 100)
  local taskCompleteIndex
  for i = 1, 100 do
    local name = debug.getupvalue(complete, i)
    if name == "taskComplete" then taskCompleteIndex = i; break end
  end
  assert(taskCompleteIndex, "ELRS terminal latch not found")
  local callbackLine = debug.getinfo(callback, "S").linedefined + 1
  local stops = 0
  debug.sethook(function(_, line)
    local fn = debug.getinfo(2, "f").func
    local _, completeFlag = debug.getupvalue(complete, taskCompleteIndex)
    if (stops == 0 and fn == complete and completeFlag == true)
      or (stops == 1 and fn == callback and line == callbackLine) then
      stops = stops + 1
      error("CPU limit, ELRS terminal cleanup test", 0)
    end
  end, "l")
  for _ = 1, 150 do
    local ok, err = pcall(pass)
    if not ok then assert(string.find(tostring(err), "CPU limit", 1, true), err) end
    if write.ticket.result and not _G.rfsuite.tasks.savePipeline.run and stops == 2 then break end
  end
  debug.sethook()
  check(stops == 2 and write.ticket.result ~= nil, "ELRS stopped after the done latch and on both callback attempts", stops)
  run(20)
  local _, held = provider.idle()
  check(not held and provider.snapshot(identity).packetRate ~= "old" and not task.isRunning(),
    "ELRS terminal cleanup releases its lease and invalidates the old provider snapshot")
  check(got("A", from, ELRS_WRITES) == "74 250", "ELRS terminal cleanup retry does not repeat wire writes")
end
do
  local task, raw = readyElrs(false)
  local from = w.cycle
  syncElrs(task)
  check(_G.rfsuite.tasks.savePipeline.run ~= nil, "ELRS control: FC sync owns shared save slot")
  local status = finishElrs(task)
  check(status == "status_rotorflight_updated" and got("A", from, ELRS_WRITES) == "74 250",
    "ELRS control: exact two acknowledged writes", got("A", from, ELRS_WRITES))
  local expected = {table.unpack(raw)}
  expected[8], expected[9], expected[10], expected[11], expected[12] = 1, 244, 1, 4, 0
  check(bytes("A", from, ELRS_WRITE) == table.concat(expected, ","), "ELRS preserves all non-link raw bytes")
end
do
  local task = readyElrs(true)
  local from = w.cycle
  syncElrs(task)
  check(finishElrs(task) == "status_rotorflight_updated" and got("A", from, ELRS_WRITES) == "74 250"
    and _G.rfsuite.session.mcu_id == nil, "ELRS same never-identified link retains its supported save behavior")
end
do
  local task = readyElrs(false)
  local state = Msp().getState()
  state.lastConnected = false
  local from = w.cycle
  syncElrs(task)
  state.lastConnected = true
  finishElrs(task)
  check(got("A", from, ELRS_WRITES) == "", "ELRS rejects unsettled physical connection evidence")
end
do
  local task = readyElrs(false)
  silentSwap(0)
  local from = w.cycle
  syncElrs(task)
  finishElrs(task)
  check(got("B", from, ELRS_WRITES) == "", "ELRS silent swap cannot receive FC sync writes", got("B", from, ELRS_WRITES))
end
do
  local task = readyElrs(false)
  w.mute[UID] = true
  local from = w.cycle
  syncElrs(task)
  finishElrs(task)
  check(got("A", from, ELRS_WRITES) == "", "ELRS known board with unanswered UID cannot receive writes", got("A", from, ELRS_WRITES))
end
for _, board in ipairs({"A", "B"}) do
  local task = readyElrs(true)
  waitForIdentity(board)
  local from = w.cycle
  syncElrs(task)
  finishElrs(task)
  check(got(board, from, ELRS_WRITES) == "", "ELRS late identity cannot bind previous raw buffer " .. board, got(board, from, ELRS_WRITES))
end
do
  local task = readyElrs(false, true)
  local from = w.cycle
  syncElrs(task)
  finishElrs(task)
  check(got("A", from, ELRS_WRITES) == "", "ELRS short telemetry buffer cannot be written", got("A", from, ELRS_WRITES))
end
do
  local task = readyElrs(false)
  w.mute[43] = true
  assert(Pipeline().start({pageId = "other", steps = {{command = 43, payload = {}}}}), "other foreground save did not start")
  local from = w.cycle
  syncElrs(task)
  run(40)
  local queued = false
  for i = w.queue.queue.first, w.queue.queue.last do
    local msg = w.queue.queue.data[i]
    if msg and msg.command == ELRS_WRITE then queued = true end
  end
  check(not queued and got("A", from, ELRS_WRITES) == "" and task.isRunning() and _G.rfsuite.tasks.savePipeline.waiting ~= nil,
    "ELRS sync waits for the slot and queues no FC writes meanwhile")
  w.mute[43] = nil
  local status = finishElrs(task)
  check(status == "status_rotorflight_updated" and got("A", from, {[43] = true, [ELRS_WRITE] = true, [EEPROM] = true}) == "43 250 74 250",
    "ELRS sync is carried out after the other save", tostring(status) .. " " .. got("A", from, {[43] = true, [ELRS_WRITE] = true, [EEPROM] = true}))
end
-- The sync's bytes are those of the last read. Where the save it waits for stores the same record, they are not that any
-- more, and sending them would put the old settings back.
do
  local task = readyElrs(false)
  w.mute[ELRS_WRITE] = true
  assert(Pipeline().start({pageId = "setup_telemetry", steps = {{command = ELRS_WRITE, payload = {9}}},
    invalidateSessionKeys = {"telemetry_config", "telemetryConfigBuffer", "telemetryConfigRecord", "crsfTelemetryConfig"}}),
    "the telemetry save did not start")
  local from = w.cycle
  syncElrs(task)
  run(20)
  check(_G.rfsuite.tasks.savePipeline.waiting ~= nil, "ELRS sync waits behind a save of the same record (control)")
  w.mute[ELRS_WRITE] = nil
  local status = finishElrs(task)
  check(got("A", from, ELRS_WRITES) == "74 250" and bytes("A", from, ELRS_WRITE) == "9" and status == "status_rotorflight_write_failed",
    "ELRS sync behind a save of the same record does not write the old bytes over it, and says so",
    tostring(status) .. " " .. got("A", from, ELRS_WRITES))
end
for _, ending in ipairs({"close", "arm", "commit-close"}) do
  local commitOnly = ending == "commit-close"
  local holdCommand = commitOnly and EEPROM or ELRS_WRITE
  local task = readyElrs(false, false, commitOnly)
  local push = Stubs.pushFrame
  local held = {}
  Stubs.pushFrame = function(frameType, data)
    local msg = w.queue.currentMessage
    if frameType == 0x7B and msg and msg.command == holdCommand then
      held[#held + 1] = {frameType, data}
      return
    end
    return push(frameType, data)
  end
  local from = w.cycle
  syncElrs(task, commitOnly)
  local write = assert(find(task.wakeup, "rfWrite"))
  assert(run(80, function() return #held > 0 end), "ELRS actual requested ACK was not held")
  if ending == "arm" then
    w.armed = true
    run(20)
  else
    w.full = false
    assert(run(60, function() return not pageOpen() end), "ELRS diagnostic owner did not close")
  end
  Stubs.pushFrame = push
  for _, frame in ipairs(held) do push(frame[1], frame[2]) end
  run(120)
  local expected = commitOnly and "250" or "74"
  check(got("A", from, ELRS_WRITES) == expected, "ELRS late reply after " .. ending .. " sends no further FC message", got("A", from, ELRS_WRITES))
  check(write.ticket.result and not _G.rfsuite.tasks.savePipeline.run and _G.rfsuite.session.telemetryConfigRecord == nil,
    "ELRS stopped owner releases its exact slot and cannot publish old config: " .. ending)
  if commitOnly then check(write.ticket.result.commitSent == true, "ELRS cancelled commit reports uncertain EEPROM") end
end
do
  local task = readyElrs(false, false, true)
  local add = w.queue.add
  local stopped, commitMessage = false
  w.queue.add = function(self, msg)
    if msg.command == EEPROM then
      local reply = msg.processReply
      msg.processReply = function(message, buf)
        commitMessage = message
        if not stopped then stopped = true; error("CPU limit, ELRS commit reply test", 0) end
        return reply(message, buf)
      end
    end
    return add(self, msg)
  end
  local from = w.cycle
  syncElrs(task, true)
  local write = assert(find(task.wakeup, "rfWrite"))
  for _ = 1, 120 do
    local ok, err = pcall(pass)
    if not ok then assert(string.find(tostring(err), "CPU limit", 1, true), err) end
    if stopped then break end
  end
  check(stopped and commitMessage and commitMessage.buf ~= nil and write.ticket.result == nil,
    "ELRS cancellation control: commit ACK observed before its callback finished")
  Pipeline().cancelBackground(write.ticket)
  run(40)
  check(write.ticket.result and write.ticket.result.saved == true and task.getStatus() == "status_rotorflight_updated",
    "ELRS retains a confirmed commit when the visible same owner is cancelled after its ACK")
  check(got("A", from, ELRS_WRITES) == "250", "ELRS observed commit recovery never repeats the wire")
end

-- A legacy record left on card after a refused clear must not become the radio model's
-- name again when the actual onconnect and disconnect runners execute a later rename.
do
  newWorld(false)
  local session = _G.rfsuite.session
  local id, craft = assert(session.mcu_id), assert(session.modelName)
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  lose(50)
  local prefs = MP.loadByMcuId(id, true)
  prefs.model.previous_name = "Old radio name"
  assert(MP.saveByMcuId(id, prefs))
  Stubs.modelInfo.name = "Pilot current name"
  -- The simulated pilot-config message has the actual MODEL_SET_NAME bit set.
  assert(FC.replies[12][11] & 1 == 1)
  back("A")
  local started, worst = false, 0
  for _ = 1, 1500 do
    local instructions = 0
    debug.sethook(function() instructions = instructions + 1 end, "", 1)
    pass()
    debug.sethook()
    worst = math.max(worst, instructions)
    local active = connected()
    if active then started = true end
    if started and active == false then break end
  end
  check(started and connected() == false and Stubs.modelInfo.name == craft,
    "legacy name reconnect: actual hosted runner synchronizes the craft's name")
  check(worst > 0 and worst <= 20000, "legacy name reconnect: accepted migration stays below the widget limit", worst)
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  names.invalidate()
  check(names.pending() == "Pilot current name", "legacy name reconnect: durable restore is the pilot's current name")
  lose(50)
  check(Stubs.modelInfo.name == "Pilot current name", "legacy name disconnect: actual runner restores the pilot's name")
  local reread = MP.loadByMcuId(id, true)
  check(reread.model.previous_name == nil or reread.model.previous_name == "",
    "legacy name reconnect: stale key is cleared on the card")
end

finish()
