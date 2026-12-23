-- The radio settings of the set-up and developer pages: one write for each Save, and the notice the pilot reads.
--   lua5.3 bin/settings_core/verify_radio_page_saves_setup.lua [--source-root <checkout>]
local _ENV = assert(loadfile("bin/settings_core/save_notice_world.lua"))()

boot()

group("radio preferences", function()
  radioPages({ "developer/developer_settings" })
end)

group("refused start", function()
  assert(reportSave and pipeline, "home setup failed")
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(root .. "/src/rfsuite/app/pages/setup/controls/beepers/configuration/page.lua"))())
  -- Load the real dependencies and give the page the state of a completed configuration read.
  -- The test is about the write refusal, so there is no need to emulate a beeper read reply.
  assert(find(page.wakeup, "ensureDeps"))()
  local ui = assert(find(page.onSave, "ui"))
  local record = { beeper_off_flags = 0, dshotBeaconTone = 1, dshotBeaconOffFlags = 0 }
  _G.rfsuite.session.setup_beepers = record
  ui.runtime.record, ui.runtime.readComplete = record, true
  check(page.canSave(), "beeper page ready to save")
  local runtime = _G.__rfsuite_msp_runtime_module
  local mspState = runtime.getState()
  local queue = mspState.queue
  mspState.queue = nil
  pipeline.reset()
  local ok, reason = pipeline.start({ steps = {} })
  check(ok == false and reason == "msp_queue_unavailable", "real pipeline refuses the missing queue", reason)
  state.saveOutcome = nil
  local result = page.onSave({ i18n = state.i18n, reportSave = reportSave })
  check(result == false and state.saveOutcome ~= nil, "real page reports refusal")
  check(not pipeline.isActive(), "no pipeline run was started")
  checkNotice(draw(), "msp_queue_unavailable", expected.msp_queue_unavailable, "beeper page")
  mspState.queue = queue
end)

finish()
