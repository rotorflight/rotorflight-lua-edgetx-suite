-- Save on a page while another write holds the save pipeline (a battery pick, a set-up from the dashboard): the press waits
-- with the notice up and is carried out after it, Back takes it back and the values stay on the page, and where the other
-- one never ends the notice ends with a sentence. On the real dashboard, tool, pipeline and queue. Offline, from the root:
--   lua5.3 bin/msp/verify_save_waits_for_slot.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("a save waits for the slot")

local PAGE, WRITE = "flight_tuning_pids_page", 202

local function start()
  newWorld()
  reopenPage(PAGE, true)
  w.state.landingMenuId = nil
  run(60)
  local ui = find(w.page.onSave, "ui")
  ui.config.pid_0_P = ui.config.pid_0_P + 7
  ui.dirty = true
  w.mute[EEPROM] = true
  local link = Msp().linkNow()
  local ticket = {}
  assert(Pipeline().startBackground({ pageId = "another", ticket = ticket, steps = { { command = 176, payload = { 1 } } } }, { link = link, id = link.id }))
  assert(run(100, function() return got("A", 0, { [176] = true }) ~= "" end), "the other write never went out")
  local from = w.cycle
  save()
  run(6)
  check(got("A", from, { [WRITE] = true }) == "", "nothing of the page is sent while the other write is out (control)")
  check(w.state.saveOutcome == nil and w.state.saveOverlayVisible == true and w.state.pendingSaveAction ~= nil,
    "the notice is up and says no refusal", w.state.saveOutcome and w.state.saveOutcome.message)
  return ui, ticket, from
end

do
  local ui, ticket, from = start()
  w.mute[EEPROM] = nil
  run(200)
  check(ticket.result and ticket.result.saved == true, "the other write is stored")
  check(got("A", from, { [WRITE] = true }) == tostring(WRITE) and ui.dirty == false, "and then the page's", got("A", from, { [WRITE] = true, [EEPROM] = true }))
end

do
  local ui, _, from = start()
  local value = ui.config.pid_0_P
  hidden("onBack")("key")
  run(3)
  check(w.state.pendingSaveAction == nil and not w.state.saveOverlayVisible and samePage(), "Back takes the press back and stays on the page")
  w.mute[EEPROM] = nil
  run(200)
  check(got("A", from, { [WRITE] = true }) == "" and ui.dirty == true and ui.config.pid_0_P == value, "nothing is sent later, the value stands",
    got("A", from, { [WRITE] = true }))
end

do
  local ui = start()
  -- As if the other one never let go of the slot: every bound of its own is taken away.
  local shared = _G.rfsuite.tasks.savePipeline
  local stuck = shared.run
  local told
  for _ = 1, 900 do
    shared.run = stuck
    stuck.phaseStart.at, stuck.result = math.huge, nil
    run(1)
    told = w.state.saveOutcome
    if told then break end
  end
  check(told and string.find(tostring(told.message), "save_reason.busy", 1, true) and w.state.pendingSaveAction == nil,
    "the other write never ends: the notice ends and says so", told and told.message)
  check(ui.dirty == true and samePage(), "and the value stands")
end
finish()
