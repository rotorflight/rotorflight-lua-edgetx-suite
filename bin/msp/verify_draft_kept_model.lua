-- Changed values over a short link loss, on the model and power pages (bin/msp/draft_world.lua says what is checked):
--   lua5.3 bin/msp/verify_draft_kept_model.lua [--verbose]
assert(loadfile("bin/msp/draft_world.lua"))("draft kept over a link loss, model and power", {
  { "setup_model_page" }, { "setup_power_alerts_page" }, { "setup_power_battery_page" }, { "setup_power_preferences_page" },
  { "setup_power_smartfuel_page" }, { "setup_power_sources_page" }
})
