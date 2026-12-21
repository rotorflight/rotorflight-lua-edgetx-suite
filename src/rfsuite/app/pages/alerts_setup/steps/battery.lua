-- Step "Battery" of the alerts setup: everything the suite says about the flight pack.
-- The rows live on three Events pages -- Voltage, SmartFuel and On Connect -- and are gathered
-- here because the pilot looks for them under one word. Every key is that page's own row.
-- `what` or `why` is the one sentence under a switch. `name` stands in for the row's own label where
-- that label is clear only under its Events page's title: two rows are called SmartFuel.
return {
  -- The texts below resolve in the assistant's own block of the translations.
  keyPrefix = "app.pages.alerts_setup",
  switches = {
    { section = "voltage", key = "voltage_alert",
      what = { labelKey = "what_voltage_alert", labelFallback = "Speaks when the pack falls to the voltages set under Setup > Power > Battery." } },
    { section = "voltage", key = "main_power_lost",
      why = { labelKey = "why_main_power_lost", labelFallback = "With a backup or receiver pack: if the main pack goes while the flight controller still runs on its BEC, you hear it, with the BEC voltage." } },
    { section = "fuel", key = "fuel_alerts",
      name = { labelKey = "name_fuel_alerts", labelFallback = "SmartFuel callouts" },
      what = { labelKey = "what_fuel_alerts", labelFallback = "Speaks the level as it falls past a step, and warns when it runs empty." } },
    { section = "connect", key = "battery_profile",
      what = { labelKey = "what_battery_profile", labelFallback = "The battery profile's capacity, or else its number, on connect and on a change." } },
    { section = "connect", key = "initial_fuel",
      name = { labelKey = "name_initial_fuel", labelFallback = "SmartFuel on connect" },
      what = { labelKey = "what_initial_fuel", labelFallback = "The SmartFuel level, said once after the model connects." } },
    { section = "connect", key = "pack_not_full",
      why = { labelKey = "why_pack_not_full", labelFallback = "Warns once on connect when the average cell voltage is below full, so an uncharged pack is caught before take-off." } },
  },
  levels = {
    { section = "voltage", alarm = "voltage_alert", keys = { "voltage_hold", "voltage_reset" },
      labelKey = "level_voltage", labelFallback = "Voltage",
      explain = { labelKey = "explain_voltage", labelFallback = "Hold (s): how long the voltage must stay at or below the warning line before it is spoken. Reset (mV/cell): how far above that line it must come back before the alert counts as cleared." } },
    { section = "fuel", alarm = "fuel_alerts", keys = { "fuel_callout_percent", "fuel_finer_below", "fuel_finer_step" },
      labelKey = "level_fuel", labelFallback = "SmartFuel callouts",
      explain = { labelKey = "explain_fuel", labelFallback = "Callout %: the normal steps. From Finer below down, that level and then multiples of Finer step are spoken instead." } },
    { section = "connect", alarm = "pack_not_full", keys = { "pack_not_full_margin" },
      labelKey = "level_pack_not_full", labelFallback = "Pack Not Full",
      explain = { labelKey = "explain_pack_not_full", labelFallback = "Margin (mV/cell): how far below full cell voltage the average cell may be and still count as full." } },
  },
  behaviour = {
    -- Announce as also decides how Pack Not Full speaks; Repeat and Haptic do not govern it, so
    -- they are offered only for the voltage page's own alarms. An entry without a name of its own
    -- goes on the card of the one before it.
    { section = "voltage", keys = { "voltage_announce" },
      labelKey = "level_voltage", labelFallback = "Voltage",
      explain = { labelKey = "repeat_announce", labelFallback = "Announce as: the pack voltage, or the voltage per cell." },
      when = { { "voltage", "voltage_alert" }, { "voltage", "main_power_lost" }, { "connect", "pack_not_full" } } },
    { section = "voltage", keys = { "voltage_repeat", "voltage_haptic" },
      explain = { labelKey = "repeat_voltage", labelFallback = "Repeat: how often these alerts and the BEC/RX alert speak at each level, every 10 s. Haptic: the transmitter vibrates with them." },
      when = { { "voltage", "voltage_alert" }, { "voltage", "main_power_lost" } } },
    { section = "fuel", keys = { "fuel_repeat_below_zero", "fuel_haptic_below_zero" },
      labelKey = "level_fuel", labelFallback = "SmartFuel callouts",
      explain = { labelKey = "repeat_fuel", labelFallback = "Repeat: how often the empty warning speaks while the level stays at 0 %, every 10 s. Haptic: the transmitter vibrates with it." },
      when = { { "fuel", "fuel_alerts" } } },
  },
}
