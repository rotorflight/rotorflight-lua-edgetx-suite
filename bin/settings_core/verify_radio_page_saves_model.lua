-- The radio settings of the audio, flight log and Model pages: one write for each Save, and the notice the pilot reads.
--   lua5.3 bin/settings_core/verify_radio_page_saves_model.lua [--source-root <checkout>]
local _ENV = assert(loadfile("bin/settings_core/save_notice_world.lua"))()

boot()

group("radio preferences", function()
  radioPages({ "settings/audio/volume", "settings/audio/events/connect", "tools/flight_log" })
  -- The Model page only names what happened; the host tells it and settles the radio edit (verify_page_states.lua).
  local model = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(root .. "/src/rfsuite/app/pages/setup/model/page.lua"))())
  local draft = assert(find(model.onSave, "prefs"))
  for _, status in ipairs({ "saved", "refused", "unconfirmed" }) do
    draft.changed = { syncparams = true }
    local writes, acknowledged = 0, 0
    state.saveOutcome = nil
    model.onSave({ preferences = state.preferences, i18n = state.i18n, reportSave = reportSave,
      savePreferences = function(changes, fcPending)
        check(changes.syncparams and not fcPending, "model radio-only write")
        writes = writes + 1
        return status == "saved", "io", status == "refused" and "refused" or nil,
          function() acknowledged = acknowledged + 1 end
      end })
    local expectedMessage = status == "saved" and "@i18n(app.save.done_message)@"
      or status == "unconfirmed" and "@i18n(app.save.radio_unconfirmed)@"
      or "@i18n(app.pages.settings_dashboard_settings.store_write_failed)@"
    check(writes == 1 and acknowledged == 0, "model radio result written once and left to the host to settle")
    check(state.saveOutcome and state.saveOutcome.message == expectedMessage, "model radio outcome " .. status)
  end
end)

finish()
