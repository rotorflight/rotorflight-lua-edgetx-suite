-- Changed values over a short link loss, on the Setup pages (bin/msp/draft_world.lua says what is checked):
--   lua5.3 bin/msp/verify_draft_kept_setup.lua [--verbose]
assert(loadfile("bin/msp/draft_world.lua"))("draft kept over a link loss, Setup", {
  { "setup_accelerometer_page" }, { "setup_alignment_page", "display", "roll_degrees" },
  { "setup_configuration_page", "config", "pid_process_denom" },
  { "setup_controls_adjustments_page", "adjustmentRanges", 1, "adjStep" },
  { "setup_controls_beepers_configuration_page", "config", "beeper_off_flags" },
  { "setup_controls_blackbox_configuration_page", "cfg", "denom" }, { "setup_controls_blackbox_logging_page", "cfg", "gracePeriod" },
  { "setup_controls_failsafe_page", "channels", 5, "mode" }, { "setup_controls_modes_page", "modeRanges", 1, "auxChannelIndex" },
  { "setup_controls_stats_page" }, { "setup_gps_page", "config", "auto_baud" },
  { "setup_ports_page", "portsWorking", 1, "msp_baud_index" }, { "setup_radio_config_page" },
  { "setup_telemetry_page", "config", 4 }
})
