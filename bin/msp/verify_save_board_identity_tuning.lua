-- The board identity check before a save, on the flight tuning and profile pages.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity_tuning.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save board identity, flight tuning and profile pages")

-- A profile can change while the UID request is pending, even on the same board.
-- Hold the first UID reply so the press and the first write cannot happen in one pass.
local profileCases = {
  { page = "flight_tuning_pids", field = "pid_0_P", sensor = "pid_profile", getter = "getActivePidProfile", read = 112, command = 202 },
  { page = "flight_tuning_rates", field = "rcRates_1", sensor = "rate_profile", getter = "getActiveRateProfile", read = 111, command = 204 },
}
local migratedProfileCases = {
  { page = "flight_tuning_advanced_rescue", field = "rescue_level_gain", sensor = "pid_profile", getter = "getActivePidProfile", read = 146, command = 147 },
  { page = "flight_tuning_advanced_autolevel", field = "trainer_gain", sensor = "pid_profile", getter = "getActivePidProfile", read = 94, command = 95 },
  { page = "flight_tuning_advanced_main_rotor", field = "pitch_collective_ff_gain", sensor = "pid_profile", getter = "getActivePidProfile", read = 94, command = 95 },
  { page = "flight_tuning_advanced_pid_bandwidth", field = "gyro_cutoff_0", sensor = "pid_profile", getter = "getActivePidProfile", read = 94, command = 95 },
  { page = "flight_tuning_advanced_pid_controller", field = "error_decay_time_ground", sensor = "pid_profile", getter = "getActivePidProfile", read = 94, command = 95 },
  { page = "flight_tuning_advanced_rates_advanced_advanced", field = "response_time_1", sensor = "rate_profile", getter = "getActiveRateProfile", read = 111, command = 204 },
  { page = "flight_tuning_advanced_rates_advanced_cyclic_behaviour", field = "cyclic_ring", sensor = "rate_profile", getter = "getActiveRateProfile", read = 111, command = 204 },
  { page = "flight_tuning_advanced_rates_advanced_table", sensor = "rate_profile", getter = "getActiveRateProfile", read = 111, command = 204 },
}
for _, spec in ipairs(migratedProfileCases) do profileCases[#profileCases + 1] = spec end

local function editProfile(spec)
  local ui = assert(find(w.page.onSave, "ui"), "profile page UI missing")
  -- The table can also submit its current rate type, without a reset confirmation.
  if spec.field then ui.config[spec.field] = ui.config[spec.field] + 1 end
  ui.dirty = true
  return ui
end
for _, spec in ipairs(profileCases) do
  local scenarios = { "none", "during_uid", "after_uid" }
  if spec.page == "flight_tuning_pids" or spec.page == "flight_tuning_rates" then
    scenarios = { "none", "during_uid", "after_uid", "refused_first_chunk", "refused_no_switch", "after_first_chunk",
      "lost_answer_switch", "lost_answer_no_switch", "slow_uplink" }
  end
  if spec.page == "flight_tuning_pids" then scenarios[#scenarios + 1] = "cached_match_board_differs" end
  for _, switched in ipairs(scenarios) do
    openPage(spec.page .. "_page", false)
    local ui = editProfile(spec)
    local profile = _G.rfsuite.require("lib/profile.lua")
    local expected = ui.runtime.readProfile
    assert(expected and profile[spec.getter](1) == expected, "page not read for the active profile")
    -- The fixture's custom frame carries arming but no profile number. Supply the
    -- live profile at the sensor boundary while keeping the real profile helper.
    local sensors = _G.rfsuite.require("lib/sensors.lua")
    local originalValue = sensors.getValue
    local liveProfile = expected
    sensors.getValue = function(source)
      if source == spec.sensor then return liveProfile end
      return originalValue(source)
    end
    assert(run(400, function() return w.queue:isProcessed() end), "PID page queue did not settle")
    w.mute[UID] = true
    local from = w.cycle
    save()
    assert(run(100, function()
      for _, request in ipairs(w.requests) do
        if request.at > from and request.cmd == UID and request.client == "save:" .. spec.page then return true end
      end
    end), "save did not request the UID")
    local originalAdd = w.queue.add
    local originalPush, refused, chunks = Stubs.onPush, 0, 0
    local originalReply, originalFrame, lost = FC.dynamicReply, Stubs.pushFrame, 0
    local storedRecord
    local cacheControl = false
    local function recordReply(cmd, data)
      local reply = originalReply(cmd, data)
      if cmd == spec.command then
        storedRecord = { table.unpack(data) }
        if switched == "cached_match_board_differs" then
          local cache = _G.rfsuite.require("tasks/msp/cache.lua")
          cache.put(spec.read, storedRecord, cache.keyFor(spec.read))
          cacheControl = cache.get(spec.read) ~= nil
          storedRecord = { table.unpack(storedRecord) }
          storedRecord[1] = (storedRecord[1] + 1) & 0xFF
        end
      elseif cmd == spec.read and storedRecord then
        return storedRecord
      elseif cmd == 101 and reply then
        local status = { table.unpack(reply) }
        status[spec.sensor == "pid_profile" and 24 or 26] = liveProfile - 1
        return status
      end
      return reply
    end
    FC.dynamicReply = recordReply
    local lostAnswer = switched == "lost_answer_switch" or switched == "lost_answer_no_switch"
    if switched == "during_uid" then
      liveProfile = expected % 6 + 1
      assert(profile[spec.getter](1) == liveProfile, "test did not present a different active profile")
    elseif switched == "after_uid" then
      -- The pipeline has received the matching UID when it queues the first write.
      -- Change the live profile at that boundary, before the queue can send it.
      w.queue.add = function(self, message)
        if message.command == spec.command and message.isWrite then liveProfile = expected % 6 + 1 end
        return originalAdd(self, message)
      end
    elseif switched == "refused_first_chunk" or switched == "refused_no_switch" or switched == "after_first_chunk" then
      -- refused_*: the one-slot uplink is busy when the first write's first chunk is handed over,
      -- so the frame stays in the transmit buffer and nothing of it has left the radio; the profile
      -- changes before the next flush (or, for the control, does not).
      -- after_first_chunk: the first chunk is taken and the profile changes before the rest is;
      -- the board acts on the request only when its last chunk arrives.
      local inWrite = false
      Stubs.onPush = function(frameType, p)
        if (frameType == 0x7A or frameType == 0x7C) and p[3] then
          if (p[3] & 0x10) ~= 0 then
            local compact = ((p[3] >> 5) & 3) == 3
            local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
            inWrite = cmd == spec.command
            if inWrite and refused == 0 and switched ~= "after_first_chunk" then
              refused = refused + 1
              if switched == "refused_first_chunk" then liveProfile = expected % 6 + 1 end
              return false
            end
          end
          if inWrite then
            chunks = chunks + 1
            if switched == "after_first_chunk" and chunks == 1 then
              local ok = originalPush(frameType, p)
              liveProfile = expected % 6 + 1
              return ok
            end
          end
        end
        return originalPush(frameType, p)
      end
    end
    local firstAt, lastAt
    if switched == "slow_uplink" then
      -- The uplink takes one push in eight while the first write goes out: every part is handed over
      -- in the end and the answer comes at once, but later than the queue's usual two seconds.
      local offered, inWrite = 0, false
      Stubs.onPush = function(frameType, p)
        if (frameType == 0x7A or frameType == 0x7C) and p[3] then
          if (p[3] & 0x10) ~= 0 then
            local compact = ((p[3] >> 5) & 3) == 3
            local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
            inWrite = cmd == spec.command
          end
          if inWrite then
            firstAt = firstAt or w.cycle
            offered = offered + 1
            if offered % 8 ~= 0 then return false end
            lastAt = w.cycle
          end
        end
        return originalPush(frameType, p)
      end
    end
    if lostAnswer then
      -- The board takes the first write and answers it; the answer never reaches the radio.
      local dropAnswer = false
      FC.dynamicReply = function(cmd, data)
        local reply = recordReply(cmd, data)
        if cmd == spec.command and lost == 0 then
          dropAnswer = true
          if switched == "lost_answer_switch" then liveProfile = expected % 6 + 1 end
        end
        return reply
      end
      Stubs.pushFrame = function(command, data)
        if dropAnswer and (command == 0x7B or command == 0x7D) then
          dropAnswer = false
          lost = lost + 1
          return
        end
        return originalFrame(command, data)
      end
    end
    w.mute[UID] = nil
    local result = outcome()
    local writes = got("A", from, { [spec.command] = true, [EEPROM] = true })
    local label = spec.page .. ": "
    if switched == "refused_first_chunk" or switched == "refused_no_switch" then
      check(refused == 1, label .. "control: the transport refused the first chunk once (" .. switched .. ")", refused)
    end
    if switched == "refused_no_switch" then
      check(chunks >= 2, label .. "control: the write takes more than one chunk", chunks)
    elseif switched == "after_first_chunk" then
      check(chunks == 1, label .. "after the first chunk: the rest of the write is not handed over", chunks)
    end
    if lostAnswer then
      -- Sent once: a second copy could reach a profile switched meanwhile, and the lost answer does
      -- not say whether the first was taken. The edit stays, and Save again asks and writes afresh.
      check(lost == 1, label .. "control: the answer to the first write was lost (" .. switched .. ")", lost)
      check((liveProfile ~= expected) == (switched == "lost_answer_switch"),
        label .. "control: the profile changed only where it should (" .. switched .. ")")
      if switched == "lost_answer_no_switch" then
        check(writes == tostring(spec.command) .. " 250" and result and result.saved,
          label .. "lost answer with matching values: one write and EEPROM succeed", writes)
      else
        check(result and result.reason == nil and Pipeline().offersRestart(result),
          label .. "lost answer after profile switch: the notice offers the restart", result and result.reason)
        check(writes == tostring(spec.command), label .. "lost answer after profile switch: one write, no EEPROM", writes)
        check(result and result.status == "failed" and result.sentAny == true and not result.saved,
          label .. "lost answer after profile switch: not saved, the write may have been taken")
        check(ui.dirty, label .. "lost answer after profile switch: keeps the edit")
      end
    elseif switched == "cached_match_board_differs" then
      check(cacheControl, label .. "control: a matching cached record was available")
      check(got("A", from, { [spec.read] = true }) == tostring(spec.read), label .. "verification actually reaches the controller")
      check(writes == tostring(spec.command) and result and result.verification and Pipeline().offersRestart(result),
        label .. "different board values prevent EEPROM despite the matching cache", writes)
    elseif switched == "slow_uplink" then
      check(firstAt and lastAt and lastAt - firstAt > 2 * PASSES_PER_SECOND,
        label .. "control: the write took longer than two seconds to hand over",
        firstAt and lastAt and (lastAt - firstAt) / PASSES_PER_SECOND)
      check(writes == tostring(spec.command) .. " 250" and result and result.saved,
        label .. "slow uplink: one write, and EEPROM succeeds", writes)
    elseif switched ~= "none" and switched ~= "refused_no_switch" then
      check(liveProfile ~= expected, label .. "control: active profile changed " .. switched)
      check(writes == "", label .. "profile switch while checking identity: no write or EEPROM", writes)
      check(result and result.status == "failed" and result.reason == "profile_changed" and not result.sentAny,
        label .. "profile switch while checking identity: reports the profile change", result and result.reason)
      check(ui.dirty, label .. "profile switch while checking identity: keeps the edit")
    else
      check(writes == tostring(spec.command) .. " 250" and result and result.saved, label .. "same profile (" .. switched .. "): write and EEPROM succeed", writes)
    end
    sensors.getValue = originalValue
    w.queue.add = originalAdd
    Stubs.onPush = originalPush
    FC.dynamicReply, Stubs.pushFrame = originalReply, originalFrame
  end
end

-- Copy Profiles requires explicit confirmation and writes one copy followed by EEPROM.
-- It must use the same identity guard as the other configuration saves.
for _, swapped in ipairs({ false, true }) do
  openPage("tools_copy_profiles_page", false)
  local state = find(w.page.onSave, "state")
  state.profileType, state.sourceIndex, state.destIndex = 0, 0, 1
  if swapped then silentSwap(20) end
  local from = w.cycle
  w.confirm = nil
  save()
  assert(w.confirm and type(w.confirm.confirm) == "function", "copy confirmation was not presented")
  check(got(swapped and "B" or "A", from, { [183] = true }) == "", "copy waits for confirmation")
  w.confirm.confirm()
  local callbackStopped = false
  if not swapped then
    assert(run(30, function() return Pipeline().isActive() end), "copy did not start")
    local active = _G.rfsuite.tasks.savePipeline.run
    local originalDone = active.desc.onDone
    active.desc.onDone = function(result)
      local rebuild = state.requestRebuild
      if not callbackStopped then
        state.requestRebuild = function()
          callbackStopped = true
          error("CPU limit, put in by copy callback test", 0)
        end
      end
      local ok, err = pcall(originalDone, result)
      state.requestRebuild = rebuild
      if not ok then error(err, 0) end
    end
  end
  run(150)
  local progress = Pipeline().getProgress()
  if swapped then
    check(got("B", from, { [183] = true, [EEPROM] = true }) == "", "copy: no write to another board")
    check(progress and progress.result and progress.result.reason == "other_board", "copy: reports another board")
  else
    check(got("A", from, { [UID] = true, [183] = true, [EEPROM] = true }) == "160 183 250",
      "copy: the identity check precedes the copy and EEPROM")
    check(bytes("A", from, 183) == "0,1,0", "copy: original profile payload is unchanged")
    check(callbackStopped, "copy: completion callback was stopped during the rebuild request")
    check(w.page.getHeaderActions().save and w.page.getHeaderActions().reload, "copy: completed save releases its header actions")
  end
end

-- An initially unknown FC can answer its first UID only after a page was read. The page's
-- old values must not then become bound to that answer, even when it is the same FC.
local PID_TUNING, SET_PID_TUNING = 112, 202
-- The basic profile pages must bind a new complete reply to the current read
-- and visit. Basic Rates also has to renew its provenance after a late UID.
local basicProfiles = {
  { page = "flight_tuning_pids_page", read = 112, write = 202, key = "pid_tuning", api = "pid_tuning" },
  { page = "flight_tuning_rates_page", read = 111, write = 204, key = "rc_tuning", api = "rc_tuning" }
}
for _, spec in ipairs(basicProfiles) do
  local writes = { [spec.write] = true, [EEPROM] = true }
  for _, board in ipairs({ "A", "B" }) do
    openPage(spec.page, false, true)
    local label = spec.page .. " late UID " .. board
    check(Msp().pageLink().id == nil and w.page.canSave(), label .. ": read before UID")
    w.mute[spec.read] = true -- the page reads once more as soon as the id is known: held back here, nothing may be saved before it
    waitForIdentity(board)
    checkReadRequired(label, writes)
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    w.state.preferences.general.reload_confirm = false
    w.mute[spec.read] = true
    hidden("onReload")()
    run(5)
    check(Msp().pageReadNeedsRefresh(), label .. ": starting Reload cannot renew the read")
    checkReadRequired(label .. " incomplete reload", writes)
    w.state.saveOutcome = nil
    w.mute[spec.read] = nil
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "basic profile reload did not finish")
    check(not Msp().pageReadNeedsRefresh(), label .. ": complete reply renews the read")
    local from = w.cycle
    save()
    local result = outcome()
    check(got(board, from, writes) == tostring(spec.write) .. " 250" and result and result.saved,
      label .. ": accepted record saves", got(board, from, writes))
  end

  openPage(spec.page, false)
  w.state.preferences.general.reload_confirm = false
  w.mute[spec.read] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == spec.read end), "basic reload not in flight")
  local oldMessage = w.queue.currentMessage
  local oldReply = assert(oldMessage.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end), "basic visit did not close")
  w.mute[spec.read] = nil
  reopenPage(spec.page, false)
  local session = _G.rfsuite.session
  local current = session[spec.key]
  local api = assert(_G.rfsuite.require("tasks/msp/api/" .. spec.api .. ".lua"))
  local expectedBytes = table.concat(api.buildWritePayload(current), ",")
  local oldRecord = { table.unpack(FC.replies[spec.read]) }
  local index = spec.read == 112 and 1 or 2
  oldRecord[index] = (oldRecord[index] + 1) % 256
  local ok = pcall(oldReply, oldMessage, oldRecord)
  check(ok and session[spec.key] == current and table.concat(api.buildWritePayload(current), ",") == expectedBytes and w.page.canSave(),
    spec.page .. ": closed visit cannot publish old profile data")

  -- Replay the current request while the runtime's UID has changed but the
  -- link and published session have not caught up.
  w.state.preferences.general.reload_confirm = false
  w.mute[spec.read] = true
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == spec.read end), "basic current reload not in flight")
  local message = w.queue.currentMessage
  local callback = assert(message.processReply)
  w.mute[spec.read] = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "basic read was not accepted")
  local mspState = Msp().getState()
  local currentId = mspState.values.mcuId
  assert(currentId ~= nil and message.__pageReadId == currentId and message.__for == mspState.pageVisit.link,
    "control: current profile callback carries actual UID/visit")
  current = session[spec.key]
  expectedBytes = table.concat(api.buildWritePayload(current), ",")
  mspState.values.mcuId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
  callback(message, oldRecord)
  mspState.values.mcuId = currentId
  check(session[spec.key] == current and table.concat(api.buildWritePayload(current), ",") == expectedBytes,
    spec.page .. ": mixed UID rejects a replayed current read")
end

-- Flight Tuning Governor and Tail Rotor read a PID-profile record only after
-- the global governor configuration. A new identity or profile cannot renew
-- an earlier reply, and Tail Rotor's optional governor failure remains PID-only.
for _, spec in ipairs({
  { page = "flight_tuning_governor_page", key = "governor_profile", field = "governor_gain", tail = false },
  { page = "flight_tuning_advanced_tail_rotor_page", key = "pid_profile", field = "yaw_cw_stop_gain", tail = true }
}) do
  local writes = { [95] = true, [149] = true, [EEPROM] = true, [REBOOT] = true }
  openPage(spec.page, false, true)
  w.mute[142] = true
  waitForIdentity("B")
  check(Msp().pageReadNeedsRefresh(), spec.page .. ": late UID requires full sequence")
  checkReadRequired(spec.page .. " late UID", writes)
  w.mute[142] = nil
  w.state.preferences.general.reload_confirm = false
  Pipeline().dismiss(); w.state.saveOutcome = nil
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "profile sequence reload did not settle")
  check(not Msp().pageReadNeedsRefresh(), spec.page .. ": complete identified sequence renews read")
  local ui = assert(find(w.page.onSave, "ui"))
  ui.config[spec.field] = ui.config[spec.field] + 1; ui.dirty = true
  local from = w.cycle
  save(); local result = outcome()
  check(result and result.saved and got("B", from, writes) == (spec.tail and "95 149 250" or "149 250"),
    spec.page .. ": original profile writes after complete identified reload", got("B", from, writes))

  -- A shortened supported 17-byte governor response cannot be interpreted as
  -- the old layout. Tail Rotor keeps its deliberate optional PID-only path.
  openPage(spec.page, false)
  local response = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = response(cmd, data)
    if cmd == 148 then return { table.unpack(reply, 1, 16) } end
    return reply
  end
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(400, function() return w.queue:isProcessed() end))
  ui = assert(find(w.page.onSave, "ui"))
  check(w.page.canSave() == spec.tail, spec.page .. ": incomplete governor profile permits only required PID path")
  if spec.tail then check(ui.governorRecord == nil, spec.page .. ": partial optional profile cannot authorize governor write") end
  from = w.cycle; save(); result = outcome()
  local expected = spec.tail and "95 250" or ""
  check(got("A", from, writes) == expected, spec.page .. ": no write from partial governor payload", got("A", from, writes))

  -- Retain the actual final callback while closing/reopening on the same board.
  openPage(spec.page, false)
  w.mute[148] = true
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 148 end), "final profile reply not held")
  local oldMessage = w.queue.currentMessage
  local callback = assert(oldMessage.processReply)
  w.full = false
  assert(run(60, function() return not pageOpen() end))
  w.mute[148] = nil
  reopenPage(spec.page, false)
  local session = _G.rfsuite.session
  local current = session.governor_profile
  local old = { table.unpack(FC.replies[148]) }; old[3] = (old[3] + 1) % 256
  local ok = pcall(callback, oldMessage, old)
  check(ok and session.governor_profile == current and w.page.canSave(), spec.page .. ": old visit profile reply cannot alter current record")

  -- Switch the profile while the final wire reply is held: the telemetry says it, and so does the flight controller, which is
  -- asked behind the records. Defer the ordinary signature refresh to isolate this chain.
  local profile = _G.rfsuite.require("lib/profile.lua")
  local sensors = _G.rfsuite.require("lib/sensors.lua")
  local originalValue = sensors.getValue
  local live = profile.getActivePidProfile(1)
  sensors.getValue = function(source) if source == "pid_profile" then return live end; return originalValue(source) end
  local boardReply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = boardReply(cmd, data)
    if cmd ~= 101 then return reply end
    reply = { table.unpack(reply) }
    reply[24] = live - 1
    return reply
  end
  w.mute[148] = true
  w.state.preferences.general.reload_confirm = false
  hidden("onReload")()
  assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == 148 end))
  current = session.governor_profile
  live = live % 6 + 1
  ui = assert(find(w.page.onSave, "ui"))
  local from = w.cycle
  w.mute[148] = nil
  assert(run(400, function()
    if ui.runtime.readProfile ~= live and session.governor_profile ~= current then return true end
    return w.page.canSave() and w.queue:isProcessed()
  end))
  check(ui.runtime.readProfile == live and w.page.canSave(), spec.page .. ": profile switch rejects mixed sequence publication")
  local asked = " " .. got("A", from, { [142] = true, [94] = true, [148] = true }) .. " "
  check(string.find(asked, spec.tail and " 142 94 148 " or " 142 148 ", 1, true), spec.page .. ": and reads every record again under the new one", asked)
end

for _, board in ipairs({ "A", "B" }) do
  openPage("flight_tuning_pids_page", false, true)
  editPids()
  check(Msp().pageLink().id == nil and w.page.canSave(), "late UID " .. board .. ": values were read without identity")
  waitForIdentity(board)
  checkReadRequired("late UID " .. board)
  Pipeline().dismiss()
  w.state.saveOutcome = nil
  w.state.preferences.general.reload_confirm = false
  w.mute[PID_TUNING] = true
  hidden("onReload")()
  run(5)
  check(Msp().pageReadNeedsRefresh(), "late UID " .. board .. ": starting Reload does not renew the read")
  checkReadRequired("late UID " .. board .. ", incomplete reload")
  w.state.saveOutcome = nil
  w.mute[PID_TUNING] = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "reload did not read the PID page")
  check(not Msp().pageReadNeedsRefresh(), "late UID " .. board .. ": accepted new record renews the read")
  editPids()
  local from = w.cycle
  save()
  local result = outcome()
  check(got(board, from, PID_WRITES) == "202 250" and result and result.saved,
    "late UID " .. board .. ": completed reload allows the page's writes", got(board, from, PID_WRITES))
end

-- A migrated profile page renews its provenance only when its complete read is
-- accepted. Cover both the PID and RC tuning records at each actual hosted page.
for _, spec in ipairs(migratedProfileCases) do
  for _, board in ipairs({ "A", "B" }) do
    openPage(spec.page .. "_page", false, true)
    editProfile(spec)
    local label = spec.page .. " late UID " .. board
    local writes = { [spec.command] = true, [EEPROM] = true }
    check(Msp().pageLink().id == nil and w.page.canSave(), label .. ": values were read without identity")
    waitForIdentity(board)
    checkReadRequired(label, writes)
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    w.state.preferences.general.reload_confirm = false
    w.mute[spec.read] = true
    hidden("onReload")()
    run(5)
    check(Msp().pageReadNeedsRefresh(), label .. ": starting Reload does not renew the read")
    checkReadRequired(label .. ", incomplete reload", writes)
    w.state.saveOutcome = nil
    w.mute[spec.read] = nil
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), label .. ": reload did not read the page")
    check(not Msp().pageReadNeedsRefresh(), label .. ": accepted record renews the read")
    editProfile(spec)
    local from = w.cycle
    save()
    local result = outcome()
    check(got(board, from, writes) == tostring(spec.command) .. " 250" and result and result.saved,
      label .. ": completed reload allows the page's writes", got(board, from, writes))
  end
end

-- A matching identified reply does not renew the visit if its record cannot be
-- parsed, or if pending edits prevent the new values from replacing the page.
for _, case in ipairs({ { spec = migratedProfileCases[1], rejected = "short reply" },
    { spec = migratedProfileCases[2], rejected = "short reply" },
    { spec = migratedProfileCases[6], rejected = "pending edit" } }) do
  local spec, rejected = case.spec, case.rejected
  openPage(spec.page .. "_page", false, true)
  editProfile(spec)
  waitForIdentity("A")
  local label = spec.page .. " " .. rejected
  local writes = { [spec.command] = true, [EEPROM] = true }
  w.state.preferences.general.reload_confirm = false
  local reply = FC.dynamicReply
  if rejected == "short reply" then
    FC.dynamicReply = function(cmd, data)
      local response = reply(cmd, data)
      if cmd == spec.read then return { 0 } end
      return response
    end
  else
    w.mute[spec.read] = true
  end
  hidden("onReload")()
  if rejected == "pending edit" then
    assert(run(80, function() return w.queue.currentMessage and w.queue.currentMessage.command == spec.read end), "reload did not start")
    editProfile(spec)
    w.mute[spec.read] = nil
  end
  assert(run(400, function() return w.queue:isProcessed() end), "rejected reload did not finish")
  check(Msp().pageReadNeedsRefresh(), label .. ": rejected reply keeps read requirement")
  checkReadRequired(label, writes)
  w.state.saveOutcome = nil
  FC.dynamicReply = reply
  hidden("onReload")()
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "valid reload did not finish")
  check(not Msp().pageReadNeedsRefresh(), label .. ": accepted clean record renews the read")
end

-- Opening before a UID alone does not make the page stale: no reply was accepted before
-- identification, and its first successful read is made with the FC identified.
do
  newWorld(true)
  local Cache = _G.rfsuite.require("tasks/msp/cache.lua")
  Cache.clear(PID_TUNING)
  w.mute[PID_TUNING] = true
  reopenPage("flight_tuning_pids_page", false, true)
  check(Msp().pageLink().id == nil and not w.page.canSave(), "open without UID: no PID record accepted")
  w.mute[UID] = nil
  assert(run(950, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil end), "UID did not arrive before the first PID reply")
  w.mute[PID_TUNING] = nil
  if not run(400, function() return w.page.canSave() and w.queue:isProcessed() end) then
    w.state.preferences.general.reload_confirm = false
    hidden("onReload")()
    assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "identified PID read did not finish")
  end
  check(not Msp().pageReadNeedsRefresh(), "open without UID: first accepted PID read is identified")
  editPids()
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PID_WRITES) == "202 250" and result and result.saved,
    "open without UID: known first read saves", got("A", from, PID_WRITES))
end

-- Select Profile applies two volatile commands, in the order and bytes chosen at Save.
-- It must share the same identity and run ownership without sending EEPROM or reboot.
local SELECT, STATUS = 210, 101
local SELECT_WRITES = { [SELECT] = true, [EEPROM] = true, [REBOOT] = true }
local function selectBytes(board, from)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and SELECT_WRITES[e.cmd] then
      out[#out + 1] = tostring(e.cmd) .. ":" .. table.concat(e.bytes, ",")
    end
  end
  return table.concat(out, " ")
end

local function readySelect(withoutId)
  openPage("tools_select_profile_page", false, withoutId)
  assert(run(400, function() return w.queue:isProcessed() end), "Select Profile read did not settle")
  local state = assert(find(w.page.onSave, "state"))
  assert(_G.rfsuite.session.pid_profile_count >= 2 and _G.rfsuite.session.control_rate_profile_count >= 3)
  state.uiPidProfileIndex, state.uiRateProfileIndex, state.isEditing = 1, 2, { pid = true, rate = true }
  local original = FC.dynamicReply
  local pid, rate = _G.rfsuite.session.activeProfile, _G.rfsuite.session.activeRateProfile
  FC.dynamicReply = function(cmd, data)
    local reply = original(cmd, data)
    if cmd == STATUS then
      local status = {}
      for i, b in ipairs(reply) do status[i] = b end
      status[24], status[26] = pid, rate
      return status
    elseif cmd == SELECT then
      if data[1] >= 128 then rate = data[1] - 128 else pid = data[1] end
    end
    return reply
  end
  return state
end

for _, mode in ipairs({ "same", "unknown", "swap", "close" }) do
  local state = readySelect(mode == "unknown")
  local board = mode == "swap" and "B" or "A"
  local refreshOwed = false
  local wakeup = w.page.wakeup
  if mode == "swap" then silentSwap(0) end
  if mode == "same" then
    -- The second payload must come from the press, even if an old UI callback changes
    -- the selected PID value while the rate command is being answered.
    FC.profileSelection = function(value)
      if value >= 128 then state.uiPidProfileIndex = 0 end
    end
    w.page.wakeup = function(ctx)
      if state.applyRefresh and not _G.rfsuite.tasks.savePipeline.run then
        refreshOwed = true
        return
      end
      return wakeup(ctx)
    end
  elseif mode == "close" then
    w.mute[SELECT] = true
  end
  local from = w.cycle
  save()
  if mode == "close" then
    run(6)
    w.full = false
    assert(run(60, function() return not pageOpen() end), "Select Profile tool did not close")
    w.mute[SELECT] = nil
  end
  local result = outcome()
  local actual = selectBytes(board, from)
  if mode == "same" then
    check(refreshOwed and not w.page.canSave() and not w.page.getHeaderActions().save,
      "Select Profile: completed run cannot save again before its status refresh")
    w.page.wakeup = wakeup
  end
  if mode == "swap" then
    check(actual == "" and result and result.reason == "other_board",
      "Select Profile: swapped board receives no volatile write", actual)
  else
    check(actual == "210:130 210:1", "Select Profile " .. mode .. ": exact rate/PID bytes, no commit or reboot", actual)
    check(result and result.status == "done" and result.applied and not result.saved,
      "Select Profile " .. mode .. ": applied result does not claim stored settings")
    if mode ~= "close" then
      check(run(100, function()
        return _G.rfsuite.session.activeProfile == 1 and _G.rfsuite.session.activeRateProfile == 2
          and got(board, from, { [STATUS] = true }) ~= ""
      end), "Select Profile " .. mode .. ": fresh status and session reflect the applied selection")
    end
    local expectedUid = mode == "unknown" and "" or "160"
    local commands = {}
    for _, request in ipairs(w.requests) do
      if request.at > from and request.cmd == UID and request.client == "save:tools_select_profile" then
        commands[#commands + 1] = tostring(request.cmd)
      end
    end
    check(table.concat(commands, " ") == expectedUid, "Select Profile " .. mode .. ": guarded UID behavior")
  end
  FC.profileSelection = nil
end

-- One of the two lists is changed while the first status is still out. The other one shows the active profile as it comes, and
-- a Save, which writes both, does not switch it to what the list happened to show before.
do
  newWorld()
  local original = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = original(cmd, data)
    if cmd ~= STATUS then return reply end
    local status = { table.unpack(reply) }
    status[23], status[24], status[25], status[26] = 6, 2, 6, 1
    return status
  end
  w.mute[STATUS] = true
  reopenPage("tools_select_profile_page", false, true)
  run(5)
  local state = assert(find(w.page.onSave, "state"))
  check(not w.page.canSave(), "Select Profile: nothing read yet (control)")
  local lists = {}
  w.page.build({ children = lists, x = 0, y = 0, w = 760, h = 380, i18n = w.state.i18n, requestRebuild = function() end })
  local choices = {}
  for _, node in ipairs(lists) do if node.set and node.get then choices[#choices + 1] = node end end
  assert(#choices == 2, "two lists expected, got " .. #choices)
  state.uiPidProfileIndex = 0
  choices[2].set(4)
  local rate = state.uiRateProfileIndex
  check(rate ~= 1, "Select Profile: the rate profile was changed before the first status (control)", rate)
  w.mute[STATUS] = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Select Profile status did not come")
  check(state.uiPidProfileIndex == 2 and state.uiRateProfileIndex == rate, "Select Profile: the list not touched shows the active profile",
    state.uiPidProfileIndex .. " " .. state.uiRateProfileIndex)
  local from = w.cycle
  save(); outcome()
  check(selectBytes("A", from) == "210:" .. 128 + rate .. " 210:2", "Select Profile: Save leaves the other one as it is", selectBytes("A", from))
end

do
  readySelect()
  w.mute[UID] = true
  local from = w.cycle
  save()
  local result = outcome()
  check(result and result.reason == "fc_unanswered" and not result.sentAny and selectBytes("A", from) == "",
    "Select Profile unanswered identity: no profile changes sent")
  check(run(30, function() return w.page.canSave() and w.page.getHeaderActions().save end),
    "Select Profile unanswered identity: the existing read remains ready for retry")
  w.mute[UID] = nil
end

-- A known identity cannot renew a profile choice made before identification. Only a
-- complete status read that replaces the displayed selection can renew it.
do
  local state = readySelect(true)
  waitForIdentity("B")
  local from = w.cycle
  save()
  run(80)
  local saveText = find(hidden("checkPageSaveReady"), "SAVE_TEXT")
  check(selectBytes("B", from) == "" and w.state.saveOutcome
      and w.state.saveOutcome.message == saveText.identity_read_required,
    "Select Profile late UID: unidentified choice is refused")
  w.state.saveOutcome = nil
  w.state.preferences.general.reload_confirm = false
  w.mute[STATUS] = true
  hidden("onReload")()
  run(5)
  check(Msp().pageReadNeedsRefresh() and not w.page.canSave(),
    "Select Profile late UID: pending status reload cannot renew the choice")
  w.mute[STATUS] = nil
  assert(run(400, function() return w.page.canSave() and w.queue:isProcessed() end), "Select Profile reload did not finish")
  check(not Msp().pageReadNeedsRefresh(), "Select Profile late UID: accepted status renews the choice")
  state.uiPidProfileIndex, state.uiRateProfileIndex, state.isEditing = 1, 2, { pid = true, rate = true }
  from = w.cycle
  save()
  local result = outcome()
  check(selectBytes("B", from) == "210:130 210:1" and result and result.applied,
    "Select Profile late UID: new selection is applied after reload", selectBytes("B", from))
end

-- The rate command already reached the FC, but the PID command does not. This is
-- a partial apply, never a failed persistent save offering to restart the craft.
do
  readySelect()
  FC.profileSelection = function(value) if value >= 128 then w.mute[SELECT] = true end end
  local from = w.cycle
  save()
  local result = outcome()
  check(selectBytes("A", from) == "210:130" and result and result.status == "failed"
      and result.applyOnly and result.sentAny and not result.saved and not result.applied,
    "Select Profile partial apply: failure reports possible changed values", selectBytes("A", from))
  check(result and not Pipeline().offersRestart(result) and not Pipeline().restartAfterFailure(),
    "Select Profile partial apply: the pipeline never offers or sends a restart")
  Pipeline().dismiss()
  check(run(100, function()
    return w.page.getHeaderActions().save and w.page.canSave()
      and _G.rfsuite.session.activeRateProfile == 2 and got("A", from, { [STATUS] = true }) ~= ""
  end), "Select Profile partial apply: the acknowledged rate is read back")
  FC.profileSelection = nil
end

-- Stop both real completion callback attempts before they can publish their result.
-- The header and the deferred status refresh must not depend on either callback completing.
do
  readySelect()
  w.mute[UID] = true
  local from = w.cycle
  save()
  assert(run(30, function() return _G.rfsuite.tasks.savePipeline.run ~= nil end), "Select Profile did not start")
  local callback = _G.rfsuite.tasks.savePipeline.run.desc.onDone
  local firstLine = debug.getinfo(callback, "S").linedefined + 1
  local stopped = 0
  w.mute[UID] = nil
  debug.sethook(function(_, line)
    if stopped < 2 and line == firstLine and debug.getinfo(2, "f").func == callback then
      stopped = stopped + 1
      error("CPU limit, select profile completion test", 0)
    end
  end, "l")
  for _ = 1, 150 do
    local ok, err = pcall(pass)
    if not ok then assert(string.find(tostring(err), "CPU limit", 1, true), err) end
    if not _G.rfsuite.tasks.savePipeline.run and stopped == 2 then break end
  end
  debug.sethook()
  check(stopped == 2 and not _G.rfsuite.tasks.savePipeline.run,
    "Select Profile stopped completion: both callback attempts really stopped", stopped)
  check(run(100, function()
    return w.page.getHeaderActions().save and w.page.canSave()
      and _G.rfsuite.session.activeProfile == 1 and _G.rfsuite.session.activeRateProfile == 2
      and got("A", from, { [STATUS] = true }) ~= ""
  end), "Select Profile stopped completion: header releases and fresh status recovers both profiles")
  check(selectBytes("A", from) == "210:130 210:1", "Select Profile stopped completion: no repeated write or EEPROM")
end

finish()
