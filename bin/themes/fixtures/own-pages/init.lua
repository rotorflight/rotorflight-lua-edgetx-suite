-- A theme that draws the battery, link, status and telemetry pages itself, out of what the suite hands over (`ctx.page`).
return {
  name = "Own pages",
  contract = 1,
  preflight = "flight.lua",
  inflight = "flight.lua",
  postflight = "flight.lua",
  fullscreen = "theme",
  views = {
    { id = "detail_battery", module = "battery.lua" },
    { id = "detail_link", module = "link.lua" },
    { id = "detail_status", module = "status.lua" },
    { id = "detail_telemetry", module = "telemetry.lua" },
  },
}
