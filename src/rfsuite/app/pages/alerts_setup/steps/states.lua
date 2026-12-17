-- Step "Flight States" of the alerts setup: what the suite says when the flight controller's state
-- changes -- arming, the governor and a rescue. The rows live on the Events pages Arming, Governor
-- and Rescue. They are announcements, not alerts, so the step has no repeat card.
return {
  keyPrefix = "app.pages.alerts_setup",
  switches = {
    { section = "arming", key = "arming_flags",
      what = { labelKey = "what_arming_flags", labelFallback = "Speaks when the model is armed and when it is disarmed." } },
    { section = "governor", key = "governor_state",
      what = { labelKey = "what_governor_state", labelFallback = "Speaks the governor's state when it changes. Its own card picks the states." } },
    { section = "rescue", key = "rescue_active",
      why = { labelKey = "why_rescue_active", labelFallback = "Confirms once when the flight controller starts a rescue." } },
    { section = "rescue", key = "rescue_off",
      why = { labelKey = "why_rescue_off", labelFallback = "Confirms once when the flight controller ends the rescue." } },
  },
  levels = {
    { section = "governor", alarm = "governor_state",
      keys = { "governor_state_off", "governor_state_idle", "governor_state_spoolup", "governor_state_recovery",
        "governor_state_active", "governor_state_thr_off", "governor_state_lost_hs", "governor_state_autorot",
        "governor_state_bailout", "governor_state_bypass" },
      labelKey = "level_governor", labelFallback = "Governor",
      explain = { labelKey = "explain_governor", labelFallback = "Each state switched on here is spoken when the governor changes to it and holds it for a moment." } },
  },
  behaviour = {},
}
