-- The settings are stored and the link goes behind the restart command: the flight controller has not come back, but the
-- notice must not say "Not saved". On the real dashboard, tool, pipeline and queue. Offline, from the repository root:
--   lua5.3 bin/msp/verify_stored_without_restart_seen.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("stored, restart not seen")
newWorld()
reopenPage("setup_esc_motors_throttle_page", true)
run(40)
local ui = find(w.page.onSave, "ui")
ui.dirty = true
local from = w.cycle
save()
check(run(300, function() return got("A", from, { [REBOOT] = true }) ~= "" end), "the restart command went out (control)", got("A", from))
check(got("A", from, { [EEPROM] = true }) ~= "", "behind the EEPROM write (control)")
w.linkDown = true
w.forget()
run(12)
w.linkDown = false
local result = outcome()
check(result and result.saved == true, "the settings are stored", result and result.status)
check(result and result.status ~= "failed", "and the outcome does not say that they are not", result and result.status)
finish()
