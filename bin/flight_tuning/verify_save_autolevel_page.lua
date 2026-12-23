-- Reads and saves of Auto Level (scenarios: bin/flight_tuning/pid_profile_page_world.lua). Offline, from the repository root:
--   lua5.3 bin/flight_tuning/verify_save_autolevel_page.lua
assert(loadfile("bin/flight_tuning/pid_profile_page_world.lua"))({ { "autolevel", "trainer_gain" } }, true)
