-- Changed values over a short link loss, on the governor, mixer, servos and ESC pages (bin/msp/draft_world.lua says what is checked):
--   lua5.3 bin/msp/verify_draft_kept_drive.lua [--verbose]
assert(loadfile("bin/msp/draft_world.lua"))("draft kept over a link loss, governor, mixer, servos and ESC", {
  { "setup_esc_motors_rpm_page", "config", "motor_pole_count_0" }, { "setup_esc_motors_telemetry_page" },
  { "setup_esc_motors_throttle_page", "config", "maxthrottle" }, { "setup_governor_curves_page", "config", "curve", 1 },
  { "setup_governor_filters_page" }, { "setup_governor_general_page" }, { "setup_governor_time_page" }, { "setup_mixer_swash_page" },
  { "setup_mixer_swashgeometry_page" }, { "setup_mixer_tail_page" }, { "setup_mixer_trims_page" },
  { "setup_servos_pwm_page", "config", "mid" }, { "setup_servos_bus_page", "config", "mid" },
  { "setup_esc_motors_srxl2_page", menu = "esc_motors_menu", tile = "srxl2", replies = function(replies)
    replies[1] = { 0, 12, 10 }
    replies[123][1] = 14 -- the ESC protocol: SRXL2
    replies[0x5F16] = { 1, 0x4D, 1, 9, 4 }
  end }
})
