-- Step "Link" of the alerts setup: the radio link and the telemetry over it.
-- Every key is a row of Settings > Audio > Events > Link (category_page.lua, section "link").
-- `why` is the one sentence an alarm that is off from the factory gets on the switches card.
return {
  -- The texts below resolve in the assistant's own block of the translations.
  keyPrefix = "app.pages.alerts_setup",
  switches = {
    { section = "link", key = "lq_alert",
      why = { labelKey = "why_lq_alert", labelFallback = "Speaks the link quality in percent when it falls to your levels." } },
    { section = "link", key = "telemetry_lost",
      why = { labelKey = "why_telemetry_lost", labelFallback = "While armed: tells you when the flight controller stops sending while the radio link is still up." } },
    { section = "link", key = "dropouts_alert",
      why = { labelKey = "why_dropouts_alert", labelFallback = "While armed: tells you when the flight controller's telemetry frames go missing too often." } },
    { section = "link", key = "tpwr_alert",
      why = { labelKey = "why_tpwr_alert", labelFallback = "While armed, with ExpressLRS dynamic power: tells you when the transmitter must send at a high share of its maximum." } },
    { section = "link", key = "rssi_alert",
      why = { labelKey = "why_rssi_alert", labelFallback = "While armed: tells you when the signal at the model's active antenna nears the weakest the air rate can receive." } },
    { section = "link", key = "trss_alert",
      why = { labelKey = "why_trss_alert", labelFallback = "While armed: tells you when the signal back at your transmitter module nears the weakest the air rate can receive." } },
    { section = "link", key = "rsnr_alert",
      why = { labelKey = "why_rsnr_alert", labelFallback = "While armed: tells you when the signal-to-noise ratio at the model nears the point where ExpressLRS asks for more power." } },
    { section = "link", key = "tsnr_alert",
      why = { labelKey = "why_tsnr_alert", labelFallback = "While armed: tells you when your transmitter module hears the model less and less clearly above the noise." } },
  },
  -- One card per alarm that is on; Telemetry Lost has no level of its own.
  levels = {
    { section = "link", alarm = "lq_alert", keys = { "lq_warn", "lq_critical" },
      labelKey = "level_lq", labelFallback = "Link Quality",
      explain = { labelKey = "explain_lq", labelFallback = "Warning (%): link quality at or below which it is spoken. Critical (%): the lower, more urgent level." } },
    { section = "link", alarm = "dropouts_alert", keys = { "dropouts_count", "dropouts_window" },
      labelKey = "level_dropouts", labelFallback = "Telemetry Dropouts",
      explain = { labelKey = "explain_dropouts", labelFallback = "Spoken when at least Dropouts gaps fall within Window (s)." } },
    { section = "link", alarm = "tpwr_alert", keys = { "tpwr_warn", "tpwr_critical", "tpwr_hold", "tpwr_limit", "tpwr_max" },
      labelKey = "level_tpwr", labelFallback = "TX Power",
      explain = { labelKey = "explain_tpwr", labelFallback = "Warning (%) and Critical (%): shares of the maximum power the transmitter must reach and hold for Hold (s). Own Maximum: Maximum (mW) counts as 100 % instead of the module's own maximum." } },
    { section = "link", alarm = "rssi_alert", keys = { "rssi_warn", "rssi_critical", "rssi_hold" },
      labelKey = "level_rssi", labelFallback = "RSSI",
      explain = { labelKey = "explain_rssi", labelFallback = "Warning (%) and Critical (%): how much signal the model's active antenna has to spare; 0 % is the weakest signal the air rate can receive. Hold (s): how long it must stay at or below." } },
    { section = "link", alarm = "trss_alert", keys = { "trss_warn", "trss_critical", "trss_hold" },
      labelKey = "level_trss", labelFallback = "Downlink",
      explain = { labelKey = "explain_trss", labelFallback = "Warning (%) and Critical (%): how much signal your transmitter module has to spare; 0 % is the weakest signal the air rate can receive. Hold (s): how long it must stay at or below." } },
    { section = "link", alarm = "rsnr_alert", keys = { "rsnr_warn", "rsnr_critical", "rsnr_hold" },
      labelKey = "level_rsnr", labelFallback = "SNR",
      explain = { labelKey = "explain_rsnr", labelFallback = "Warning (%) and Critical (%): how far the signal at the model is from the point where the link asks for more power; 0 % is that point. Hold (s): how long it must stay at or below." } },
    { section = "link", alarm = "tsnr_alert", keys = { "tsnr_warn", "tsnr_critical", "tsnr_hold" },
      labelKey = "level_tsnr", labelFallback = "Downlink SNR",
      explain = { labelKey = "explain_tsnr", labelFallback = "Warning (%) and Critical (%): how clearly your transmitter module hears the model, on the same scale as SNR; 0 % is the worst. Hold (s): how long it must stay at or below." } },
  },
  -- Repeat and Haptic are offered where they act: Telemetry Lost speaks once per loss, Telemetry
  -- Dropouts never vibrates.
  behaviour = {
    { section = "link", keys = { "link_repeat" },
      explain = { labelKey = "repeat_link", labelFallback = "Repeat: how often an alert speaks at each level while it lasts, every 10 s. Telemetry Lost speaks once." },
      when = { { "link", "lq_alert" }, { "link", "dropouts_alert" }, { "link", "tpwr_alert" },
        { "link", "rssi_alert" }, { "link", "trss_alert" }, { "link", "rsnr_alert" }, { "link", "tsnr_alert" } } },
    { section = "link", keys = { "link_haptic" },
      explain = { labelKey = "haptic_link", labelFallback = "Haptic: the transmitter vibrates at the critical level and with Telemetry Lost, never with Telemetry Dropouts." },
      when = { { "link", "lq_alert" }, { "link", "telemetry_lost" }, { "link", "tpwr_alert" },
        { "link", "rssi_alert" }, { "link", "trss_alert" }, { "link", "rsnr_alert" }, { "link", "tsnr_alert" } } },
  },
}
