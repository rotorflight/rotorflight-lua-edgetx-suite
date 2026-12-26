-- Between the press of Save and its first write, on the pages that save into the model's file (bin/msp/press_window_world.lua):
--   lua5.3 bin/msp/verify_press_window_model.lua [--verbose]
local control = dofile("bin/settings_core/power_control.lua")
assert(loadfile("bin/msp/press_window_world.lua"))("press window, model's file", {
  { "setup_power_preferences_page", card = "esc_current_limit", set = function(ui) ui.config.esc_current_limit = 77 end },
  { "setup_power_alerts_page", card = "flighttime", set = function(ui)
    ui.config.flighttime = 77
    ui.runtime.edited = { flighttime = true }
  end },
  { "setup_power_battery_page", card = "consumption_warning_percentage", set = function(_, env)
    control(env.w.page.build, "reserve")(27)
  end },
  { "setup_power_smartfuel_page", card = "voltage_drop_rate", set = function(_, env)
    control(env.w.page.build, "voltage_drop")(27)
  end },
})
