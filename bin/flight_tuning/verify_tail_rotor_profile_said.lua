-- Tail Rotor: the profile is switched after the page was read. Its save is refused before the first write, and the notice
-- names the profile as on every other tuning page. Offline, from the repository root:
--   lua5.3 bin/flight_tuning/verify_tail_rotor_profile_said.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("Tail Rotor, profile switched")
newWorld()
reopenPage("flight_tuning_advanced_tail_rotor_page", true)
run(60)
local ui = find(w.page.onSave, "ui")
ui.dirty = true
-- The radio shows no profile, so only the flight controller's own status can say it.
local status = {}
for i, v in ipairs(FC.replies[101]) do status[i] = v end
status[24] = (status[24] or 0) == 0 and 1 or 0
FC.replies[101] = status
local from = w.cycle
save()
local result = outcome()
check(result and result.saved ~= true and got("A", from, { [EEPROM] = true }) == "", "nothing is stored", result and result.status)
check(result and result.reason == "profile_changed", "and the reason is the profile", result and tostring(result.reason) .. ", step " .. tostring(result.step))
finish()
