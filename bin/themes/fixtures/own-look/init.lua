-- A theme made of boxes that opens the battery view by a key and draws all four views in its own look.
return {
  name = "Own look",
  contract = 1,
  preflight = "flight.lua",
  inflight = "flight.lua",
  postflight = "flight.lua",
  fullscreen = "theme",
  look = "look.lua",
  -- MDL is the one key the radio-wide Keys page leaves to the theme from the start.
  keys = { mdl = "openView:detail_battery" },
}
