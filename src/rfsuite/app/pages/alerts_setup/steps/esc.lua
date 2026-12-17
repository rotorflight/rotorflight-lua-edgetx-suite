-- Step "ESC & Temps" of the alerts setup: the rows of the Events page ESC.
-- The ESC temperature's own two levels are kept with the model (`scope = "model"` in the Events
-- schema) and belong to the step for model settings, so this step offers its switch and its repeat
-- rows but no card of levels; its sentence says where the levels are set.
return {
  keyPrefix = "app.pages.alerts_setup",
  switches = {
    { section = "esc", key = "esc_temperature",
      why = { labelKey = "why_esc_temperature", labelFallback = "Speaks the ESC temperature at its warning and critical levels. They are set under Settings > Audio > Events > ESC: radio-wide, or for a connected model its own." } },
    { section = "esc", key = "mcu_temperature",
      why = { labelKey = "why_mcu_temperature", labelFallback = "Speaks the flight controller's MCU temperature at its warning and critical levels." } },
    { section = "esc", key = "esc_load",
      why = { labelKey = "why_esc_load", labelFallback = "While armed: speaks the current as a share of the ESC Current Limit (Setup > Power > Preferences). Silent without a limit." } },
  },
  levels = {
    { section = "esc", alarm = "mcu_temperature", keys = { "mcu_threshold", "mcu_critical" },
      labelKey = "level_mcu", labelFallback = "MCU Temperature",
      explain = { labelKey = "explain_mcu", labelFallback = "Warning, and Critical as the higher one: the temperatures, in the unit set under Settings > Localization, at which it is spoken. Critical also vibrates if Haptic is on." } },
    { section = "esc", alarm = "esc_load", keys = { "esc_load_warn", "esc_load_critical", "esc_load_hold" },
      labelKey = "level_esc_load", labelFallback = "ESC Load",
      explain = { labelKey = "explain_esc_load", labelFallback = "Warning (%) and Critical (%): shares of the ESC Current Limit at which the load is spoken; above 100 % is past the limit. Hold (s): how long it must stay there first." } },
  },
  behaviour = {
    { section = "esc", keys = { "esc_repeat", "esc_haptic" },
      explain = { labelKey = "repeat_esc", labelFallback = "Repeat: how often an alert speaks at each level while it lasts, every 10 s. Haptic: the transmitter vibrates at the critical level." },
      when = { { "esc", "esc_temperature" }, { "esc", "mcu_temperature" }, { "esc", "esc_load" } } },
  },
}
