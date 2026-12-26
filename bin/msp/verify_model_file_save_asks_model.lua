-- Power and audio pages ask the board before they write the connected model's file.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_model_file_save_asks_model.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/model_file_save_world.lua"))("model file save asks, model's settings")

local control = dofile("bin/settings_core/power_control.lua")
local PAGES = {
  { id = "setup_power_alerts_page", edit = row("getFlightTimeSetter", 420) },
  { id = "setup_power_preferences_page", edit = row("getPublishSetter", false) },
  { id = "setup_power_battery_page", edit = function() control(w.page.build, "reserve")(42) end },
  { id = "setup_power_smartfuel_page", edit = function() control(w.page.build, "sag")(77) end },
  { id = "settings_audio_events_esc_page", edit = function()
    ui().config.esc_threshold, ui().dirty = 99, true
  end },
}

savePages(PAGES)

-- A page whose answer raises is asked for its board all the same, and the fault is told.
do
  openStored("setup_power_alerts_page")
  PAGES[1].edit()
  w.page.savesModelFile = function() error("a fault of the page", 0) end
  local file = watchFile()
  file.from = w.cycle
  save()
  run(600, settled)
  file.release()
  check(file.asked ~= nil and string.sub(file.asked, 1, 3) == tostring(UID), "a page that cannot answer: the id is asked before the file is written", file.asked)
end


check(scanPages(MODEL_PAGES) >= 5, "the pages that write the model's file were found")

finish()
