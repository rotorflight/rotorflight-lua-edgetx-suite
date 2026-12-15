-- Step "Connect & Switching" of the alerts setup: what the suite says when the model connects and
-- when the pilot switches something in flight -- the model's name, the PID and rate profile, and an
-- adjustment function's new value. The rows live on the Events pages On Connect, Profiles and
-- Adjustments. Switches only: none of them has levels or repeats.
return {
  keyPrefix = "app.pages.alerts_setup",
  switches = {
    { section = "connect", key = "model_announcement",
      why = { labelKey = "why_model_announcement", labelFallback = "Plays SOUNDS/<name>.wav once on connect, so you hear which model was found. <name> is the craft name in the flight controller, or the radio's model name while that is not known." } },
    { section = "profiles", key = "pid_profile",
      what = { labelKey = "what_pid_profile", labelFallback = "Speaks the PID profile's number when it changes." } },
    { section = "profiles", key = "rate_profile",
      what = { labelKey = "what_rate_profile", labelFallback = "Speaks the rate profile's number when it changes." } },
    { section = "adjustment", key = "adjustment_events",
      why = { labelKey = "why_adjustment_events", labelFallback = "Speaks the new value once it has held for a second when an adjustment function changes a setting, so you know what you just set." } },
  },
  levels = {},
  behaviour = {},
}
