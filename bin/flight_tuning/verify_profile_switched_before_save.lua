-- The radio has no live reading of the profile. A page is read on one profile, the pilot switches to another one, changes a value
-- and presses Save: the page still believes in the first. The flight controller is asked before the write, nothing goes out, and
-- the pilot is told why. Without the switch the save goes through. On the real dashboard with a scripted board. Offline, from the
-- repository root:
--   lua5.3 bin/flight_tuning/verify_profile_switched_before_save.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("profile switched before Save, without a reading")
-- The page, its write, and the byte of MSP_STATUS that names the active PID (24) or rate profile (26).
for _, page in ipairs({ { "flight_tuning_pids_page", 202, 24 }, { "flight_tuning_rates_page", 204, 26 }, { "flight_tuning_governor_page", 149, 24 }, { "flight_tuning_advanced_rescue_page", 147, 24 },
  { "flight_tuning_advanced_autolevel_page", 95, 24 }, { "flight_tuning_advanced_main_rotor_page", 95, 24 } }) do
  for _, switched in ipairs({ false, true }) do
    openPage(page[1], true)
    run(60)
    local sensors = _G.rfsuite.require("lib/sensors.lua")
    local value = sensors.getValue
    sensors.getValue = function(name, ...) if name == "pid_profile" or name == "rate_profile" then return nil end return value(name, ...) end
    local Profile = _G.rfsuite.require("lib/profile.lua")
    local kind = page[3] == 26 and "rate" or "pid"
    local believed = kind == "rate" and Profile.getActiveRateProfile(1) or Profile.getActivePidProfile(1)
    local inner = FC.dynamicReply
    FC.dynamicReply = function(cmd, data)
      local reply = inner(cmd, data)
      if cmd ~= 101 then return reply end
      reply = { table.unpack(reply) }
      reply[page[3]] = believed - 1 + (switched and 1 or 0)
      return reply
    end
    find(w.page.onSave, "ui").dirty = true
    local from = w.cycle
    save()
    local result = outcome()
    local label = page[1] .. (switched and ", switched without a reading" or ", not switched (control)")
    check(Profile.getLive(kind) == nil, label .. ": no live reading (control)", Profile.getLive(kind))
    if switched then check(got("A", from, { [page[2]] = true, [EEPROM] = true }) == "" and result and result.reason == "profile_changed", label .. ": nothing written, and said", got("A", from, { [page[2]] = true, [EEPROM] = true }) .. " " .. tostring(result and result.reason))
    else check(result and result.saved, label .. ": saved", result and result.status) end
    sensors.getValue = value
  end
end
finish()
