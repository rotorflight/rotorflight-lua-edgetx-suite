-- Reads and saves of the pages that hold a part of the PID profile (scenarios: bin/flight_tuning/pid_profile_page_world.lua). Offline, from the repository root:
--   lua5.3 bin/flight_tuning/verify_save_pid_profile_pages.lua
assert(loadfile("bin/flight_tuning/pid_profile_page_world.lua"))({
  { "main_rotor", "pitch_collective_ff_gain" },
  { "pid_bandwidth", "gyro_cutoff_0" },
  { "pid_controller", "error_decay_time_ground" }
})
