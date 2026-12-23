-- The board identity check before a save, on the motor, governor, servo and ESC pages.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity_drive.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save board identity, motor, governor, servo and ESC pages")

-- The two Motor pages must retain the complete raw MOTOR_CONFIG record; RPM
-- additionally needs FEATURE_CONFIG from the same accepted read sequence.
local motorPages = {
  { page = "setup_esc_motors_throttle_page", key = "setup_esc_motors_throttle", reads = {131}, writes = "222 250 68" },
  { page = "setup_esc_motors_rpm_page", key = "setup_esc_motors_rpm", reads = {131, 36}, writes = "222 37 250 68" }
}
local MOTOR_WRITES = { [222] = true, [37] = true, [EEPROM] = true, [REBOOT] = true }
local motorReply = { 45, 4, 208, 7, 232, 3, 1, 14, 1, 6, 244, 1, 0,
  12, 14, 16, 18, 19, 20, 21, 22, 21, 0, 120, 0, 9, 0, 92, 0 }
local featureReply = { 0xA5, 0xC6, 0xF1, 0x89 }
for _, spec in ipairs(motorPages) do
  for _, command in ipairs(spec.reads) do
    openPage(spec.page, false)
    local old = _G.rfsuite.session[spec.key]
    local original = FC.dynamicReply
    FC.dynamicReply = function(cmd, data)
      local reply = original(cmd, data)
      local msg = w.queue.currentMessage
      if cmd == command and msg and msg.__pageVisit == Msp().getState().pageVisit then
        return { table.unpack(reply, 1, #reply - 1) }
      end
      return reply
    end
    local cache = _G.rfsuite.require("tasks/msp/cache.lua")
    for _, cmd in ipairs(spec.reads) do cache.clear(cmd) end
    w.state.preferences.general.reload_confirm = false
    hidden("onReload")()
    assert(run(400, function() return w.queue:isProcessed() end), "Motor partial read did not settle")
    local label = spec.key .. " partial " .. command
    check(not w.page.canSave() and _G.rfsuite.session[spec.key] == old, label .. ": incomplete read cannot replace complete record")
    local from = w.cycle
    save(); run(80)
    check(got("A", from, MOTOR_WRITES) == "", label .. ": no write, commit or reboot", got("A", from, MOTOR_WRITES))
    FC.dynamicReply = original
    for _, cmd in ipairs(spec.reads) do cache.clear(cmd) end
    w.state.saveOutcome = nil; Pipeline().dismiss()
    hidden("onReload")()
    check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), label .. ": complete retry restores readiness")
  end

  openPage(spec.page, false, true)
  check(Msp().pageLink().id == nil and w.page.canSave(), spec.key .. ": complete unidentified read")
  w.mute[131] = true
  w.mute[UID] = nil
  assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end), "Motor late UID missing")
  check(Msp().pageReadNeedsRefresh(), spec.key .. ": UID alone cannot renew page read")
  checkReadRequired(spec.key .. " late UID", MOTOR_WRITES)
  Pipeline().dismiss(); w.state.saveOutcome = nil
  w.state.preferences.general.reload_confirm = false
  FC.replies[131], FC.replies[36] = motorReply, featureReply
  local cache = _G.rfsuite.require("tasks/msp/cache.lua")
  for _, cmd in ipairs(spec.reads) do cache.clear(cmd) end
  w.mute[131] = nil
  assert(run(400, function() return w.queue:isProcessed() end), "Motor outstanding read did not settle")
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Motor identified read did not finish")
  check(not Msp().pageReadNeedsRefresh(), spec.key .. ": full identified retry renews provenance")
  local ui = assert(find(w.page.onSave, "ui"))
  local motor = _G.rfsuite.require("tasks/msp/api/motor_config.lua")
  local expected = motor.parse(motorReply)
  if #spec.reads == 1 then
    ui.config.mincommand = 1037; expected.mincommand = 1037
  else
    ui.config.motor_pole_count_0 = 24; expected.motor_pole_count_0 = 24
    ui.config.enabledFeatures = ui.config.enabledFeatures | (1 << 28)
  end
  ui.dirty = true
  local payload = table.concat(motor.buildWritePayload(expected), ",")
  local feature = { table.unpack(featureReply) }; feature[4] = feature[4] | 0x10
  local from = w.cycle
  save()
  local result = outcome()
  check(result and result.saved and got("A", from, MOTOR_WRITES) == spec.writes, spec.key .. ": original writes, commit and reboot", got("A", from, MOTOR_WRITES))
  check(bytes("A", from, 222) == payload, spec.key .. ": exact full motor payload", bytes("A", from, 222))
  if #spec.reads == 2 then check(bytes("A", from, 37) == table.concat(feature, ","), spec.key .. ": exact feature bitmap", bytes("A", from, 37)) end

  openPage(spec.page, false)
  silentSwap(0)
  from = w.cycle
  save(); result = outcome()
  check(result and result.reason == "other_board" and got("B", from, MOTOR_WRITES) == "", spec.key .. ": silent swapped board receives no write")

  -- The peer reports a verified restart and changes unexposed bytes. A second
  -- Save must use those bytes, even though the same identified link returns.
  newWorld(false)
  FC.replies[131], FC.replies[36] = {table.unpack(motorReply)}, {table.unpack(featureReply)}
  reopenPage(spec.page, false)
  local rtc, freshMotor, freshFeature = true, nil, nil
  local response = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local answer = response(cmd, data)
    if cmd == 222 then
      freshMotor = {table.unpack(data)}
      table.insert(freshMotor, 7, motorReply[7]) -- read includes the motor count
    elseif cmd == 37 then freshFeature = {table.unpack(data)}
    elseif cmd == 36 and freshFeature then return freshFeature
    elseif cmd == REBOOT then
      rtc = false
      freshMotor[16] = 67 -- unexposed motor 3 pole count
      FC.replies[131] = freshMotor
      if freshFeature then
        freshFeature[2] = freshFeature[2] ~ 2
        FC.replies[36] = freshFeature
      end
      w.mute[131] = true
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return {0, rtc and 1 or 0} end
    return answer
  end
  local current = assert(find(w.page.onSave, "ui"))
  if #spec.reads == 1 then current.config.mincommand = 1037 else current.config.motor_pole_count_0 = 24 end
  current.dirty = true
  save(); result = outcome()
  check(result and result.saved and result.rebootProven and result.rtcVerified, spec.key .. ": first restart is verified")
  check(not w.page.canSave(), spec.key .. ": previous raw record cannot authorize a second Save after reboot")
  Pipeline().dismiss(); w.state.saveOutcome = nil
  w.mute[131] = nil
  check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), spec.key .. ": fresh read after restart restores readiness")
  local expectedMotor = _G.rfsuite.require("tasks/msp/api/motor_config.lua").buildWritePayload(_G.rfsuite.require("tasks/msp/api/motor_config.lua").parse(freshMotor))
  local expectedFeature = freshFeature and table.concat(freshFeature, ",")
  from = w.cycle
  save(); result = outcome()
  check(bytes("A", from, 222) == table.concat(expectedMotor, ","), spec.key .. ": second Save preserves newly read unexposed motor bytes", bytes("A", from, 222))
  if #spec.reads == 2 then check(bytes("A", from, 37) == expectedFeature, spec.key .. ": second Save preserves newly read feature bits", bytes("A", from, 37)) end

  if #spec.reads == 2 then
    -- Let the actual queued UID reply arrive between the two required page
    -- reads. Suspend the signature refresh only to expose that mixed sequence;
    -- ordinary signature refresh and deliberate Reload are covered above.
    newWorld(true)
    local cache = _G.rfsuite.require("tasks/msp/cache.lua")
    cache.clear(131); cache.clear(36)
    w.mute[131] = true
    local evidence, last, early = {}, {}, false
    local add = w.queue.add
    w.queue.add = function(self, msg)
      local reply = msg.processReply
      if reply and (msg.command == 131 or msg.command == 36) then
        msg.processReply = function(message, buf)
          if message.__pageVisit == Msp().getState().pageVisit and evidence[message.command] == nil then
            evidence[message.command] = message.__pageReadId or false
          end
          last[message.command] = message.__pageReadId or false
          return reply(message, buf)
        end
      elseif reply and msg.command == UID then
        msg.processReply = function(message, buf)
          reply(message, buf)
          local pageUi = w.page and find(w.page.onSave, "ui")
          if pageUi then pageUi.runtime.lastSessionSignature = _G.rfsuite.session.signature end
        end
      end
      return add(self, msg)
    end
    reopenPage(spec.page, false, true)
    assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 131
      and w.queue.currentMessage.__pageVisit == Msp().getState().pageVisit and w.queue.retryCount == 1 end), "RPM first read not held")
    local state = Msp().getState()
    state.requestBackoffUntil = getTime() / 100
    state.pendingUidRead = true
    assert(run(30, function()
      local q = w.queue.queue
      for i = q.first, q.last do if q.data[i] and q.data[i].command == UID then return true end end
      return false
    end), "RPM identity not queued behind first read")
    w.mute[131], w.mute[UID] = nil, nil
    assert(run(400, function()
      early = early or w.page.canSave() and last[131] ~= last[36]
      return evidence[36] ~= nil and w.queue:isProcessed()
    end), "RPM mixed identity read not settled")
    check(evidence[131] == false and type(evidence[36]) == "string", "RPM actual UID arrived between Motor and Feature replies")
    check(not early, "RPM mixed sequence cannot authorize a save")
    check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end) and type(last[131]) == "string"
      and last[131] == last[36] and not Msp().pageReadNeedsRefresh(), "RPM mixed sequence is read again, both records under the id", last[131])
  end
end

-- The SRXL2 page is available only on an appropriate API and ESC protocol.
-- Exercise real MSP2 framing, late identity and a verified restart that
-- changes the hidden rate without changing the flight controller's identity.
do
  local page, read, write = "setup_esc_motors_srxl2_page", 0x5F16, 0x5F17
  local writes = { [write] = true, [EEPROM] = true, [REBOOT] = true }
  local function configure(replies)
    replies[1] = {0, 12, 10}
    replies[123][1] = 14
    replies[read] = {1, 0x4D, 1, 9, 4}
  end
  local function openSrxl2()
    reopenPage("esc_motors_menu", true, true)
    assert(run(400, function() return _G.rfsuite.session.esc4WayDetectedProto == 14
      and w.state.menu.isEntryEnabled("srxl2") end), "SRXL2 actual parent-menu protocol condition was not received")
    w.state.pendingMenuOpen = "srxl2"
    assert(run(100, function() return w.state.menu.getCurrentMenuId() == page end), "SRXL2 tile did not open")
    assert(run(400, function()
      w.page = hidden("getActivePageModule")()
      return w.page and w.page.canSave and w.page.canSave() and w.queue:isProcessed()
    end), "SRXL2 page did not settle")
  end
  newWorld(true, configure)
  openSrxl2()
  local ui = assert(find(w.page.onSave, "ui"))
  assert(run(400, function() return ui.config and w.queue:isProcessed() end), "SRXL2 initial record not read")
  check(Msp().pageLink().id == nil and w.page.canSave(), "SRXL2 complete unidentified record")
  w.mute[read] = true; w.mute[UID] = nil
  assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end), "SRXL2 late UID missing")
  checkReadRequired("SRXL2 late UID", writes)
  Pipeline().dismiss(); w.state.saveOutcome = nil
  w.state.preferences.general.reload_confirm = false
  w.mute[read] = nil
  run(20)
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "SRXL2 complete identified reload did not finish")
  check(not Msp().pageReadNeedsRefresh(), "SRXL2 identified full record renews provenance")
  ui.config.telem_interval_frames = 10; ui.dirty = true
  local from = w.cycle
  save(); local result = outcome()
  check(result and result.saved and got("A", from, writes) == tostring(write) .. " 250 68", "SRXL2 original write, commit and reboot", got("A", from, writes))
  check(bytes("A", from, write) == "77,1,10,4", "SRXL2 exact four-byte payload", bytes("A", from, write))

  newWorld(false, configure)
  openSrxl2()
  ui = assert(find(w.page.onSave, "ui"))
  assert(run(400, function() return ui.config and w.queue:isProcessed() end), "SRXL2 initial identified record not read")
  local response, rtc = FC.dynamicReply, true
  FC.dynamicReply = function(cmd, data)
    local answer = response(cmd, data)
    if cmd == REBOOT then
      FC.replies[read] = {1, 0xF4, 1, 22, 7}
      w.mute[read] = true; rtc = false
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return {0, rtc and 1 or 0} end
    return answer
  end
  ui.config.telem_interval_frames = 11; ui.dirty = true
  save(); result = outcome()
  check(result and result.saved and result.rebootProven and result.rtcVerified, "SRXL2 verified restart on same board")
  check(not w.page.canSave(), "SRXL2 previous rate cannot authorize second Save after reboot")
  Pipeline().dismiss(); w.state.saveOutcome = nil; w.mute[read] = nil
  check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "SRXL2 new complete read restores readiness")
  from = w.cycle
  save(); result = outcome()
  check(bytes("A", from, write) == "244,1,22,7", "SRXL2 next Save uses the newly read raw rate and values", bytes("A", from, write))
end

-- Setup Governor pages all write the full governor record. Only a complete
-- identified record from the current visit can renew their read provenance.
local GOV_READ, GOV_WRITE = 142, 143
local GOV_WRITES = { [GOV_WRITE] = true, [EEPROM] = true, [REBOOT] = true }
local governorPages = { "setup_governor_time_page", "setup_governor_filters_page", "setup_governor_curves_page", "setup_governor_general_page" }
for _, page in ipairs(governorPages) do
  for _, board in ipairs({ "A", "B" }) do
    openPage(page, false, true)
    local label = page .. " late UID " .. board
    check(Msp().pageLink().id == nil and w.page.canSave(), label .. ": record was read before UID")
    w.mute[GOV_READ] = true
    w.board = board
    w.mute[UID] = nil
    assert(run(500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end), "governor late UID missing")
    check(Msp().pageReadNeedsRefresh(), label .. ": identity alone does not renew record")
    checkReadRequired(label, GOV_WRITES)
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    w.state.preferences.general.reload_confirm = false
    w.mute[GOV_READ] = nil
    if not run(400, function() return w.page.canSave() and w.queue:isProcessed() end) then
      hidden("onReload")()
      assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "governor reload did not finish")
    end
    check(not Msp().pageReadNeedsRefresh(), label .. ": accepted record renews the read")
    local from = w.cycle
    save()
    local result = outcome()
    check(got(board, from, GOV_WRITES) == "143 250" and result and result.saved,
      label .. ": unchanged save writes complete record without reboot", got(board, from, GOV_WRITES))
  end

  -- A queued reply callback belonging to a closed visit must not publish the
  -- old FC record to the replacement visit or its session, even on the same board.
  openPage(page, false)
  w.state.preferences.general.reload_confirm = false
  w.mute[GOV_READ] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == GOV_READ end), "governor reload not in flight")
  local oldMessage = w.queue.currentMessage
  local oldReply = assert(oldMessage.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end), "governor visit did not close")
  w.mute[GOV_READ] = nil
  reopenPage(page, false)
  local session = _G.rfsuite.session
  local current = session.governor_config
  assert(type(current) == "table", "control: current visit read governor record")
  local oldRecord = { table.unpack(FC.replies[GOV_READ]) }
  oldRecord[4] = (oldRecord[4] + 1) % 256
  local ok = pcall(oldReply, oldMessage, oldRecord)
  check(ok and session.governor_config == current and w.page.canSave(), page .. ": closed visit reply does not affect current record")
end

-- A reply with only three of the nine bypass curve points is a partial record,
-- not a complete identified read. Check the actual wire with all three consumers.
for _, page in ipairs(governorPages) do
  openPage(page, false, true)
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local response = reply(cmd, data)
    if cmd == GOV_READ then return { table.unpack(response, 1, 36) } end
    return response
  end
  waitForIdentity("B")
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.queue:isProcessed() end), "partial governor reload did not finish")
  check(not w.page.canSave() and Msp().pageReadNeedsRefresh(), page .. ": partial reply cannot renew record")
  checkReadRequired(page .. " partial reply", GOV_WRITES)
  FC.dynamicReply = reply
  w.state.saveOutcome = nil
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "governor valid reload did not finish")
  check(not Msp().pageReadNeedsRefresh(), page .. ": complete reply renews record")
end

-- General needs both complete records. An identified second response cannot
-- identify an earlier governor reply retroactively, and the disabled feature
-- must not replace the stored mode or unowned bytes on an unchanged save.
do
  local page = "setup_governor_general_page"
  local writes = { [143] = true, [37] = true, [EEPROM] = true, [REBOOT] = true }
  newWorld(true)
  local Cache = _G.rfsuite.require("tasks/msp/cache.lua")
  Cache.clear(142); Cache.clear(36)
  w.mute[142] = true
  local accepted, last, early = {}, {}, false
  local add = w.queue.add
  w.queue.add = function(self, msg)
    if msg.command == 142 or msg.command == 36 then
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
        local ui = w.page and find(w.page.onSave, "ui")
        if ui and ui.runtime then ui.runtime.lastSessionSignature = _G.rfsuite.session.signature end
      end
    end
    return add(self, msg)
  end
  reopenPage(page, false, true)
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 142
    and w.queue.currentMessage.__pageVisit == Msp().getState().pageVisit and w.queue.retryCount == 1 end), "General read not held")
  local state = Msp().getState()
  state.requestBackoffUntil = getTime() / 100
  state.pendingUidRead = true
  assert(run(30, function()
    local q = w.queue.queue
    for i = q.first, q.last do if q.data[i] and q.data[i].command == UID then return true end end
    return false
  end), "General UID not queued behind held read")
  w.mute[142], w.mute[UID] = nil, nil
  assert(run(400, function()
    early = early or w.page.canSave() and last[142] ~= last[36]
    return accepted[36] ~= nil and w.queue:isProcessed()
  end), "General mixed read did not settle")
  check(accepted[142] == false and type(accepted[36]) == "string", page .. ": UID actually arrived between records")
  check(not early, page .. ": mixed chain cannot authorize save")
  check(run(400, function() return w.page.canSave() and w.queue:isProcessed() end) and type(last[142]) == "string"
    and last[142] == last[36] and not Msp().pageReadNeedsRefresh(), page .. ": mixed chain is read again, both records under the id", last[142])

  newWorld(false)
  Cache = _G.rfsuite.require("tasks/msp/cache.lua")
  Cache.clear(142); Cache.clear(36)
  local rawGov = { table.unpack(FC.replies[142]) }
  rawGov[1], rawGov[12], rawGov[13], rawGov[35] = 3, 0xA7, 0xB6, 25
  FC.replies[142] = rawGov
  FC.replies[36] = { 0xA5, 0x35, 0x19, 0x90 }
  reopenPage(page, false)
  local ui = assert(find(w.page.onSave, "ui"))
  check(ui.config.gov_mode == 0 and ui.runtime.record.gov_mode == 3, page .. ": effective OFF retains raw mode")
  local from = w.cycle
  save(); local result = outcome()
  check(result and result.saved and not result.reboot and got("A", from, writes) == "143 250", page .. ": unedited disabled feature save stays unchanged", got("A", from, writes))
  check(bytes("A", from, 143) == table.concat(rawGov, ","), page .. ": full raw record preserved")
  Pipeline().dismiss(); w.state.saveOutcome = nil
  local previous = _G.rfsuite.session.governor_config
  local response = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = response(cmd, data)
    if cmd == 36 then return { 0xA5, 0x35, 0x19 } end
    return reply
  end
  Cache.clear(36)
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.queue:isProcessed() end))
  check(not w.page.canSave() and _G.rfsuite.session.governor_config == previous, page .. ": partial feature retains previous complete governor record")
  from = w.cycle; save(); run(80)
  check(got("A", from, writes) == "", page .. ": incomplete feature sends no write")

  -- The boot process can change an unedited raw field. A verified restart
  -- must refresh what the next Save sends, not retain the pre-restart copy.
  newWorld(false)
  Cache = _G.rfsuite.require("tasks/msp/cache.lua")
  Cache.clear(142); Cache.clear(36)
  reopenPage(page, false)
  local rtc, draft = true, nil
  response = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local answer = response(cmd, data)
    if cmd == 143 then draft = { table.unpack(data) }
    elseif cmd == EEPROM and draft then FC.replies[142] = draft
    elseif cmd == REBOOT then
      rtc = false
      FC.replies[142][35] = 27
    elseif cmd == 246 then rtc = true
    elseif cmd == 187 then return { 0, rtc and 1 or 0 } end
    return answer
  end
  ui = assert(find(w.page.onSave, "ui"))
  ui.config.gov_throttle_type = (ui.config.gov_throttle_type + 1) % 3; ui.dirty = true
  from = w.cycle; save(); result = outcome()
  check(result and result.saved and result.rebootProven and result.rtcVerified and got("A", from, writes) == "143 250 68",
    page .. ": verified restart stores General change", got("A", from, writes))
  Pipeline().dismiss(); w.state.saveOutcome = nil
  run(400, function() return w.page.canSave() and w.queue:isProcessed() end)
  check(w.page.canSave() and ui.runtime.record.gov_bypass_throttle_curve_2 == 27,
    page .. ": post-restart page adopts changed hidden raw byte")
  local expectedRecord = table.concat(FC.replies[142], ",")
  from = w.cycle; save(); result = outcome()
  local sent = bytes("A", from, 143)
  check(result and result.saved and not result.reboot and got("A", from, writes) == "143 250" and sent == expectedRecord,
    page .. ": next Save preserves actual post-restart record without another restart", sent)
end

-- Manufacturer configuration retains its own wire command and readback, but
-- the first write must now follow a fresh UID from the accepted page visit.
for _, swapped in ipairs({ false, true }) do
  local api = assert(loadfile(API_DIR .. "/esc_parameters_yge.lua"))()
  newWorld(false, function(replies)
    replies[api.command] = api.simulatorResponse
    replies[123][1] = 9
  end)
  reopenPage("esc_tools_menu", false, true)
  assert(run(400, function() return _G.rfsuite.session.esc4WayDetectedProto == 9 end), "YGE protocol not detected")
  run(5)
  assert(w.state.menu.openEntry("yge"), "YGE menu entry not enabled")
  hidden("requestRebuild")()
  assert(run(200, function() return hidden("getActivePageModule")() ~= nil end), "YGE page did not open")
  w.page = hidden("getActivePageModule")()
  local ui = assert(find(w.page.onSave, "ui"))
  assert(run(400, function() return ui.parsedCache ~= nil and w.queue:isProcessed() end), "YGE record not read")
  ui.config.current_limit = ui.config.current_limit + 1
  ui.dirty = true
  if swapped then silentSwap(0) end
  local from = w.cycle
  save(); run(300)
  local wire = got(swapped and "B" or "A", from, { [UID] = true, [api.writeCommand] = true })
  if swapped then
    check(string.find(wire, "160", 1, true) and not bytes("B", from, api.writeCommand), "YGE admits no write to silently swapped board", wire)
  else
    check(string.find(wire, "160 " .. api.writeCommand, 1, true) == 1, "YGE fresh UID precedes the original write", wire)
    check(bytes("A", from, api.writeCommand) ~= nil, "YGE positive write control")
  end
end

-- One UID for the live session, then its existing live cadence. A confirmed
-- link change retires that admission even if the old page is still retained.
for _, swapped in ipairs({ false, true }) do
  openPage("setup_mixer_trims_page", false)
  assert(run(100, function() return w.queue:isProcessed() end))
  local ui = assert(find(w.page.onStar, "ui"))
  w.confirm = nil
  assert(w.page.onStar({ requestRebuild = function() end }))
  assert(w.confirm and w.confirm.confirm, "live confirmation not presented")
  if swapped then silentSwap(0) end
  local from = w.cycle
  w.confirm.confirm()
  check(ui.override.active == false, "live override awaits UID before enabling")
  run(120)
  local wire = got(swapped and "B" or "A", from, { [UID] = true, [OVERRIDE] = true })
  if swapped then
    check(not bytes("B", from, OVERRIDE) and string.find(wire, "160", 1, true), "live swap receives no override", wire)
  else
    check(ui.override.active and string.find(wire, "160 " .. OVERRIDE, 1, true) == 1, "live UID precedes override enable", wire)
    ui.config.swash_trim_0 = ui.config.swash_trim_0 + 1
    ui.dirty = true
    local editAt = w.cycle
    run(60)
    check(bytes("A", editAt, MIXER) ~= nil and not bytes("A", editAt, UID), "admitted live update keeps its cadence without another UID")
    local oldOverride = ui.override
    lose(20); local lostAt = w.cycle; back("B"); run(150)
    check(not bytes("B", lostAt, MIXER) and not bytes("B", lostAt, OVERRIDE), "retired live session sends no values or hold to another board")
    local releaseAt = w.cycle
    oldOverride:disable(w.queue)
    run(60)
    check(not bytes("B", releaseAt, OVERRIDE), "retired live session sends no release to another board")
  end
end

for _, swapped in ipairs({ false, true }) do
  openPage("setup_esc_motors_motor_override_page", false)
  local ui = assert(find(w.page.wakeup, "ui"))
  assert(run(400, function() return ui.runtime.readComplete and w.queue:isProcessed() end), "motor override record not read")
  local children = {}
  w.page.build({children = children, x = 0, y = 0, w = 800, h = 400, requestRebuild = function() end})
  local toggle
  for _, child in ipairs(children) do if child.type == "toggle" then toggle = child; break end end
  assert(toggle, "motor override switch missing")
  w.confirm = nil; toggle.set(true)
  assert(w.confirm and w.confirm.confirm, "motor override confirmation missing")
  if swapped then silentSwap(0) end
  local from = w.cycle
  w.confirm.confirm()
  check(ui.inOverride == false, "motor override waits for UID admission")
  run(120)
  local wire = got(swapped and "B" or "A", from, { [UID] = true, [195] = true })
  if swapped then
    check(string.find(wire, "160", 1, true) and not bytes("B", from, 195), "motor override does not reach swapped FC", wire)
  else
    check(ui.inOverride and string.find(wire, "160 195", 1, true) == 1, "motor refresh is admitted by fresh UID", wire)
    local editAt = w.cycle
    ui.percent[ui.selected] = 10
    run(60)
    check(bytes("A", editAt, 195) ~= nil and not bytes("A", editAt, UID), "admitted motor refresh continues without per-frame UID")
  end
end

finish()
