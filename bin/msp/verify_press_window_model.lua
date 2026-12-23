-- Between the press of Save and its first write, on the pages that save into the model's file (bin/msp/press_window_world.lua):
--   lua5.3 bin/msp/verify_press_window_model.lua [--verbose]
local control = dofile("bin/settings_core/power_control.lua")
assert(loadfile("bin/msp/press_window_world.lua"))("press window, model's file", {
  { "setup_power_preferences_page", card = "esc_current_limit", set = function(ui) ui.config.esc_current_limit = 77 end },
})
