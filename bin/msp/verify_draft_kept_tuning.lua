-- Changed values over a short link loss, on the Flight Tuning pages (bin/msp/draft_world.lua says what is checked):
--   lua5.3 bin/msp/verify_draft_kept_tuning.lua [--verbose]
assert(loadfile("bin/msp/draft_world.lua"))("draft kept over a link loss, Flight Tuning", {
  { "flight_tuning_advanced_autolevel_page" }, { "flight_tuning_advanced_filters_page" },
  { "flight_tuning_advanced_main_rotor_page" }, { "flight_tuning_advanced_rescue_page" },
  { "flight_tuning_advanced_tail_rotor_page" }, { "flight_tuning_governor_page" }, { "flight_tuning_pids_page" },
  { "flight_tuning_rates_page" }
})
