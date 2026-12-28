-- Endings that come rarely: an answer that finds its page elsewhere, a pass stopped at the wrong place, a flight controller that
-- does not say who it is. Each has to end all the same, once, and nothing may stay behind. On the real dashboard with the real tool.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_rare_endings.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("rare endings")

local function commands(from, cmd)
  local n, last = 0, nil
  for _, e in ipairs(w.log) do if e.at > from and e.cmd == cmd then n, last = n + 1, table.concat(e.bytes, ",") end end
  return n, last
end
local function switch(passes)
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  run(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  if yes then yes() end
  run(passes or 40)
end
local function failedSave()
  w.mute[EEPROM] = true
  save()
  local result = outcome()
  w.mute[EEPROM] = nil
  Pipeline().dismiss()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  run(10)
  return result
end

-- An ESC's write is out, another ESC is chosen, and only then the answer comes: Save must not stay dark.
do
  newWorld()
  FC.replies[244], FC.replies[218] = FC.replies[244] or {}, FC.replies[218] or {}
  reopenPage("esc_tools_menu", true, true)
  run(10)
  local menu = w.state.menu
  menu.setCondition("fblConnected", true)
  menu.setCondition("escProtoAm32", true)
  assert(menu.openEntry("am32"), "the tile did not open")
  w.state.pendingBuildUI = true
  run(4)
  w.page = assert(hidden("getActivePageModule")())
  local ui = find(w.page.onSave, "ui")
  assert(run(1500, function() return ui.parsedCache ~= nil and not ui.loading end), "the ESC was never read")
  ui.notice, ui.dirty = nil, true
  run(20)
  w.mute[218] = true
  save()
  run(200, function() local write = Msp().getState().pageWrite return write and write.message and write.message.__sentAt end)
  run(12)
  local message = Msp().getState().pageWrite.message
  check(hidden("saveHeld")() == true, "an ESC's write is out and Save is dark (control)")
  find(w.page.head, "restart")({ warn = true, target = 1 })
  w.queue.currentMessage = nil
  message.processReply(message, {})
  run(100)
  ui.notice = nil
  assert(run(1500, function() return ui.parsedCache ~= nil and not ui.loading end), "the other ESC was never read")
  run(20)
  check(hidden("saveHeld")() == false, "its answer behind the choice of another ESC: Save is offered again")
end

-- A write that waited for its turn is started, and the pass is stopped before it is taken off the list; it is through before
-- the pipeline has its next turn. Whoever asked for it is told once, and told the truth.
do
  newWorld()
  run(60)
  local link, told, tickets, pipeline = Msp().linkNow(), {}, { {}, {} }, Pipeline()
  for i, ticket in ipairs(tickets) do
    assert(pipeline.startBackground({ pageId = "write " .. i, ticket = ticket, waits = true, steps = { { command = 176, payload = { 1 } } },
      onDone = function(result) if i == 2 then told[#told + 1] = result.status end end }, { link = link, id = link.id }))
  end
  local drive, stopped = find(pipeline.wakeup, "driveWaiting"), false
  for i = 1, 40 do
    local name, take = debug.getupvalue(drive, i)
    if name == "takeWaiting" then
      debug.setupvalue(drive, i, function(...)
        if not stopped then stopped = true error("CPU limit", 0) end
        return take(...)
      end)
    end
  end
  check(run(400, function() return stopped end), "a pass stopped behind the start of a waiting write (control)")
  local wakeup = pipeline.wakeup
  pipeline.wakeup = function() end
  run(100)
  pipeline.wakeup = wakeup
  run(100)
  check(#told == 1 and told[1] == "done", "it is told once, as done", table.concat(told, ", "))
  check(tickets[2].result and tickets[2].result.saved == true, "and its result stays", tickets[2].result and tickets[2].result.reason)
end

-- The model's file is to be read again, and the module that reads such files does not load any more.
do
  newWorld()
  run(60)
  local Preferences = _G.rfsuite.require("lib/model_preferences.lua")
  local load = Preferences.loadByMcuId
  _G.rfsuite.session.modelPreferences.loadError = "not read"
  Preferences.loadByMcuId = function() return nil, nil end
  local ok, answer = pcall(Preferences.readAgain)
  Preferences.loadByMcuId = load
  check(ok and answer == false, "settings that cannot be read again stay marked, and nothing raises", answer)
end

-- A flight controller that does not say who it is, an override on it, and the link lost for a moment. An OFF does no harm to
-- any flight controller, so the one that is there gets it.
for _, page in ipairs({ { "setup_mixer_trims_page", OVERRIDE }, { "setup_servos_pwm_page", 196 } }) do
  newWorld(true)
  reopenPage(page[1], true)
  run(60)
  local isOn = find(w.page.getHeaderActions, "overrideActive")
  switch(160)
  check(Msp().getState().link.id == nil and isOn(), page[1] .. ": on, without an id (control)")
  local from = w.cycle
  w.linkDown = true
  w.forget()
  run(10)
  w.linkDown = false
  run(150)
  check(not isOn(), page[1] .. ": the page says that it is off")
  check(commands(from, page[2]) > 0, page[1] .. ": and the flight controller got its release")
  check(w.page.getViewState(function() end, nil) == "notice", page[1] .. ": and it is said")
end

-- The same, and the pass that ends the override is stopped at each of its lines in turn: the next one ends it.
do
  newWorld(true)
  reopenPage("setup_mixer_trims_page", true)
  run(60)
  switch(160)
  local override, before, reached = find(w.page.onSave, "ui").override, {}, nil
  for key, value in pairs(override) do before[key] = value end
  for at = 1, 3000 do
    for key, value in pairs(before) do override[key] = value end
    override.live, override.ended, override.releasing = function() end, nil, nil
    override.overrideIdentity, override.retired = { link = {} }, true -- as behind a link that is gone
    local from, n = w.cycle, 0
    pcall(function()
      debug.sethook(function() n = n + 1 if n == at then error("CPU limit", 0) end end, "l")
      override:isOn()
      debug.sethook()
    end)
    debug.sethook()
    local on = override:isOn()
    run(120, function() return commands(from, OVERRIDE) > 0 end) -- a question for the id may be out
    if on or commands(from, OVERRIDE) == 0 then
      check(false, "stopped at line " .. at .. " of the end: the override is off and its release is out", commands(from, OVERRIDE))
      break
    end
    if n < at then reached = at break end
  end
  check(reached ~= nil and reached > 10, "an override is ended wherever the pass is stopped", reached)
end

-- "Switch it off?" stands on the screen, and the link is lost for a moment: the override has ended by itself. A Yes to the question
-- does not switch it on.
for _, page in ipairs({ { "setup_mixer_trims_page", OVERRIDE }, { "setup_mixer_tail_page", OVERRIDE },
  { "setup_mixer_swashgeometry_page", OVERRIDE }, { "setup_servos_pwm_page", 196 }, { "setup_servos_bus_page", 196 } }) do
  newWorld()
  reopenPage(page[1], true)
  run(60)
  local isOn = find(w.page.getHeaderActions, "overrideActive")
  switch(60)
  check(isOn(), page[1] .. ": on (control)")
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  run(2)
  local yes = assert(w.confirm and (w.confirm.confirm or w.confirm.onConfirm), page[1] .. ": no question")
  lose(10)
  back("A")
  run(150)
  check(not isOn(), page[1] .. ": the lost link has ended it (control)")
  local from = w.cycle
  check(w.page.canSave() == true, page[1] .. ": and it could be switched on again (control)")
  yes()
  run(60)
  check(not isOn() and commands(from, page[2]) == 0, page[1] .. ": Yes to switching it off does not switch it on", commands(from, page[2]))
  switch(60)
  check(isOn(), page[1] .. ": and * switches it on as before (control)")
end

-- A Reload that is refused, as a save's notice stands, leaves the override alone: nothing that was tried live is taken back.
for _, id in ipairs({ "setup_mixer_trims_page", "setup_mixer_tail_page", "setup_mixer_swashgeometry_page", "setup_servos_pwm_page", "setup_servos_bus_page" }) do
  newWorld()
  reopenPage(id, true)
  run(60)
  local isOn, ui = find(w.page.getHeaderActions, "overrideActive"), find(w.page.onSave, "ui")
  switch(60)
  local key = ui.config.mid and "mid" or ui.config.swash_trim_0 and "swash_trim_0" or ui.config.tail_center_trim and "tail_center_trim" or "ail_direction"
  ui.config[key], ui.dirty = ui.config[key] + 7, true
  run(40)
  local shared, add, queued = _G.rfsuite.tasks.savePipeline, w.queue.add, 0
  local released = 0
  w.queue.add = function(self, message, ...)
    if message.isWrite then
      queued = queued + 1
      if message.command == OVERRIDE or message.command == 196 then released = released + 1 end
    end
    return add(self, message, ...)
  end
  shared.outcome = { result = { saved = false }, desc = { pageId = "another page" } }
  local on = isOn()
  w.page.onReload({})
  shared.outcome = nil
  check(on and isOn() and queued == 0 and ui.dirty, id .. ": a refused Reload leaves override and value alone", queued)
  w.page.onReload({})
  check(queued - released > 0, id .. ": one that reads takes the value back, and does not only end the override (control)", queued - released)
  w.queue.add = add
end

-- Reload while a slot's answer is out: it comes when the whole page has been read anew and the page has not had its next turn.
-- It belongs to no slot any more.
do
  newWorld()
  w.mute[156] = true
  reopenPage("setup_controls_adjustments_page", true, true)
  local record = find(w.page.onSave, "RECORD")
  local slotUi, show, shown = find(record.show, "slotUi"), record.show, false
  assert(run(600, function() return w.queue.currentMessage and w.queue.currentMessage.command == 156 end), "no slot was asked for")
  record.show = function(...) show(...) shown = true end
  -- The slot is asked for again behind a marker, so the page's own read needs a second question to end behind that: the one
  -- for the master gains, which API 12.10 asks while they are not known.
  local session = _G.rfsuite.session
  session.apiVersion, session.hasMasterGain = "12.10", nil
  w.page.onReload({})
  local wakeup, raised = w.page.wakeup, nil
  w.page.wakeup = function(...) if not shown then return wakeup(...) end end
  assert(run(400, function() return shown end), "the page was never read anew")
  local message = w.queue.currentMessage
  check(message and message.command == 156 and slotUi.slot == nil, "a slot's answer is out behind the page's new read (control)", message and message.command)
  -- What becomes of it: given to the page, or taken back by the queue as nobody waits for it any more.
  local given, takenBack = false, nil
  if message then
    local answer, failed = message.processReply, message.errorHandler
    message.processReply = function(...)
      given = true
      local ok, why = pcall(answer, ...)
      if not ok then raised = why end
    end
    message.errorHandler = function(self, reason, ...) takenBack = reason return failed(self, reason, ...) end
  end
  w.mute[156] = nil
  run(100)
  check(given or takenBack == "withheld", "that answer has come to its end (control)", takenBack)
  check(raised == nil and w.queue:isProcessed(), "it counts for no slot, and nothing raises", raised)
  w.page.wakeup = wakeup
  run(200)
  local ui = find(w.page.onSave, "ui")
  check(ui.slotLoaded[ui.selectedRangeIndex] == true, "and the slot shown is read")
end

-- Battery and SmartFuel write the model's file first. Right after the connect it is not known yet whether the model is armed, or
-- another save runs: the file is not touched, and the notice says that and not that the card has failed.
for _, id in ipairs({ "setup_power_battery_page", "setup_power_smartfuel_page" }) do
  for _, why in ipairs({ "armed_unknown", "busy" }) do
    newWorld()
    reopenPage(id, true)
    run(60)
    local ui, state = find(w.page.onSave, "ui"), Msp().getState()
    local Changes = _G.rfsuite.require("lib/settings_core/power_card_changes.lua")
    local known = state.armedKnown
    ui.cardDirty, ui.dirty = true, true
    ui.cardEdit = Changes.captureCardEdit(_G.rfsuite.session, { "consumption_warning_percentage" })
    check(ui.cardEdit ~= nil, id .. ": the card's values are there to change (control)")
    if why == "busy" then
      w.mute[176] = true
      assert(Pipeline().start({ pageId = "another page", steps = { { command = 176, payload = { 1 } } } }))
    else state.armedKnown = false end
    local ok, reason, store = w.page.onSave({})
    state.armedKnown = known
    check(ok == false and reason == why and (store == "model" or why == "busy"), id .. ": refused as " .. why, reason)
    local said = _G.rfsuite.require("lib/settings_core/save_reasons.lua").message({ ok = false, preferences = true, modelStore = true, reason = reason })
    check(string.find(said, "store_write_failed", 1, true) == nil, id .. ": and the card is not blamed", said)
  end
end

-- The link goes for a moment, and a value of the model's file is changed before the flight controller has said again who it is.
-- It is stored with the next Save. Where another flight controller has come, it is not.
for _, id in ipairs({ "setup_power_battery_page", "setup_power_smartfuel_page" }) do
  for _, comes in ipairs({ "A", "B" }) do
    newWorld()
    reopenPage(id, true)
    run(60)
    local ui, state = find(w.page.onSave, "ui"), Msp().getState()
    local Changes = _G.rfsuite.require("lib/settings_core/power_card_changes.lua")
    local values = { consumption_warning_percentage = 37 }
    lose(12)
    w.mute[160] = true
    back(comes)
    assert(run(300, function() return state.link.up and state.link.cleaned and state.lastConnected == true end), "the link never came back")
    check(state.link.id == nil and _G.rfsuite.session.mcu_id == nil, id .. ", " .. comes .. ": not known who it is (control)")
    local edit = Changes.captureCardEdit(_G.rfsuite.session, { "consumption_warning_percentage" })
    w.mute[160] = nil
    run(400, function() return state.link.id ~= nil and state.armedKnown == true and w.queue:isProcessed() end)
    local ok, why = Changes.saveCardChanges(_G.rfsuite.session, edit, values)
    if comes == "A" then
      check(ok == true and _G.rfsuite.session.modelPreferences.battery.consumption_warning_percentage == 37, id .. ": the change is stored", why)
    else check(ok == false, id .. ": nothing of it goes to another flight controller", why) end
  end
end

-- Battery: a profile is picked and saved, and a capacity is changed while the page reads back. The next save does not send that
-- profile once more, as the pilot may have switched with the transmitter since. One picked in the same moment is sent.
for _, picked in ipairs({ false, true }) do
  newWorld()
  reopenPage("setup_power_battery_page", true)
  run(60)
  local ui, name = find(w.page.onSave, "ui"), picked and "Battery, a second pick" or "Battery, a capacity"
  local from = w.cycle
  ui.config.selectedBatteryProfile, ui.profileDirty, ui.dirty = 2, true, true
  save()
  assert(run(600, function() return ui.runtime.needsRead or ui.runtime.readPending and ui.runtime.readPending.afterSave end), "never stored")
  check(commands(from, 176) == 1, name .. ": the profile goes out with its save (control)", commands(from, 176))
  ui.config.capacities[1], ui.dirty = ui.config.capacities[1] + 100, true
  if picked then ui.config.selectedBatteryProfile, ui.profileDirty = 4, true end
  assert(run(1500, function() return not ui.runtime.needsRead and not ui.runtime.readPending and w.queue:isProcessed() end), "never read back")
  check(ui.dirty == true, name .. ": what was changed meanwhile stays (control)")
  Pipeline().dismiss()
  w.state.saveOutcome = nil
  run(20)
  from = w.cycle
  save()
  run(600, function() return not Pipeline().isActive() and ui.runtime.readComplete end)
  local n, last = commands(from, 176)
  check(commands(from, 33) == 1, name .. ": the next save goes out (control)", commands(from, 33))
  check(n == (picked and 1 or 0) and (not picked or last == "4"), name .. ": with the profile only where it was picked since", tostring(n) .. ", " .. tostring(last))
end

-- The telemetry page's save is refused, as another one is under way: nothing was written, and what the ELRS page builds on stays.
do
  newWorld()
  reopenPage("setup_telemetry_page", true)
  run(60)
  local record = _G.rfsuite.session.telemetryConfigRecord
  w.mute[176] = true
  assert(Pipeline().start({ pageId = "another page", steps = { { command = 176, payload = { 1 } } } }))
  local ok, reason = w.page.onSave({})
  check(ok == false and reason == "busy", "the telemetry save is refused by the shared one (control)", reason)
  check(record ~= nil and _G.rfsuite.session.telemetryConfigRecord == record, "a refused telemetry save keeps the record read before", ok)
end

-- Reload while the ELRS page writes the module's values to the flight controller: refused until they are stored.
do
  newWorld()
  reopenPage("diagnostics_elrs_link_page", true)
  run(20)
  local task, session = find(w.page.wakeup, "ElrsTask"), _G.rfsuite.session
  assert(run(400, function() return session.telemetryConfigRecord ~= nil and w.queue:isProcessed() end), "the telemetry record was never read")
  check(w.page.getHeaderActions().reload == true, "ELRS: Reload is offered (control)")
  local function buttons()
    local ctx, found = { children = {}, x = 0, y = 0, w = 480, h = 260 }, {}
    w.page.build(ctx)
    for _, node in ipairs(ctx.children) do if node.type == "button" then found[#found + 1] = node end end
    assert(#found == 3, "ELRS: not three buttons")
    return found
  end
  local function press(button)
    w.confirm = nil
    button.press()
    run(1)
    return w.confirm and (w.confirm.confirm or w.confirm.onConfirm), w.confirm and (w.confirm.cancel or w.confirm.onCancel)
  end
  run(200, function() return not task.isRunning() end) -- the probe the page begins with
  local early, asked, declined = buttons(), {}, {}
  for i = 1, 3 do check(early[i].active() == true, "ELRS: button " .. i .. " is offered (control)") end
  for i = 2, 3 do asked[i], declined[i] = press(early[i]) check(asked[i] ~= nil, "ELRS: button " .. i .. " asks (control)") end
  task.start(task.MODE_ELRS_TO_ROTORFLIGHT)
  local finalize = find(task.wakeup, "finalize")
  for i = 1, 60 do
    local name = debug.getupvalue(finalize, i)
    if name == "moduleRateLabel" then debug.setupvalue(finalize, i, "500Hz") elseif name == "moduleRatioLabel" then debug.setupvalue(finalize, i, "1:4") end
  end
  w.mute[EEPROM] = true
  local from = w.cycle
  finalize()
  local ticket = assert(find(task.isRunning, "rfWrite"), "no write was begun").ticket
  assert(run(400, function() return w.requests[#w.requests].cmd == EEPROM end), "never came to the store")
  check(commands(from, 74) == 1, "ELRS: the write has gone out (control)", commands(from, 74))
  check(w.page.getHeaderActions().reload == false, "ELRS: no Reload while it is written")
  w.page.onReload({}) -- a Yes to Reload that was asked before
  check(ticket.result == nil and task.isRunning(), "ELRS: nor does one asked before end it", ticket.result and ticket.result.reason)
  -- The buttons are greyed out with the next build only: one drawn before it can still be pressed, and a question asked before
  -- the sync began can still get its Yes.
  local function goesOn(what)
    check(ticket.result == nil and task.isRunning() and task.getMode() == task.MODE_ELRS_TO_ROTORFLIGHT,
      "ELRS: " .. what .. " does not end the running sync", ticket.result and ticket.result.reason)
  end
  for i, name in ipairs({ "Probe", "RF to ELRS", "ELRS to RF" }) do
    local question = press(early[i])
    if i > 1 then check(question == nil, "ELRS: " .. name .. " asks nothing during a sync") end
    goesOn(name)
    if asked[i] then asked[i]() goesOn("a Yes to " .. name) end
  end
  local page = find(w.page.build, "state")
  page.notice = nil
  assert(declined[2], "ELRS: no way to say No")()
  check(page.notice == nil, "ELRS: a No to a question asked before says nothing over the running sync", page.notice)
  for i, button in ipairs(buttons()) do check(button.active() == false, "ELRS: button " .. i .. " is greyed out during a sync") end
  w.mute[EEPROM] = nil
  run(600, function() return ticket.result ~= nil and not task.isRunning() end)
  check(ticket.result and ticket.result.saved == true, "ELRS: the values are stored", ticket.result and ticket.result.reason)
  check(w.page.getHeaderActions().reload == true, "ELRS: behind that Reload is offered again")
end

-- The centre of a servo whose save has failed goes back once, and not again with the next servo that is left.
do
  newWorld()
  reopenPage("setup_servos_pwm_page", true)
  run(60)
  local ui, servos = find(w.page.onSave, "ui"), find(w.page.onSave, "Servos")
  switch()
  local read = ui.config.mid
  ui.config.mid, ui.dirty = read + 7, true
  run(30)
  check(failedSave().saved ~= true, "a servo's save that fails (control)")
  local from = w.cycle
  servos.discard()
  servos.select(1)
  run(100)
  local sent, bytes = commands(from, 213)
  check(sent == 1 and bytes == table.concat({ 0, read & 255, read >> 8 }, ","), "its centre goes back", bytes)
  from = w.cycle
  servos.discard()
  run(60)
  check(commands(from, 213) == 0, "and nothing goes out for the next servo, where nothing was changed", select(2, commands(from, 213)))
end
finish()
