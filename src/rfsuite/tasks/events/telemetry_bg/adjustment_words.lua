-- The names spoken word by word from adj/: the two adjustment functions without a recording of their own in
-- inflight/fn/. The firmware keeps their numbers without a function behind them, but a flight controller's slot
-- table can still hold them, and an older firmware reports them.
return {
  [30] = { "yaw", "collective", "dyn" },
  [31] = { "yaw", "collective", "decay" },
}
