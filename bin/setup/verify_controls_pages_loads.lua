-- The pages of Setup > Controls ask the module loader for what they load (bin/core/page_load_stops.lua).
--   lua5.3 bin/setup/verify_controls_pages_loads.lua
local check = assert(loadfile("bin/core/page_load_stops.lua"))()
local page = assert(loadfile("bin/core/page_modules.lua"))()
local FOLDER = "app/pages/setup/controls/"

-- Blackbox Status, stopped as it hands its question to the queue: it has asked for nothing then, and the next poll asks.
local function asksAgain(module, find)
  local asked, stopped = 0, false
  _G.rfsuite.require("tasks/msp/runtime.lua").getState().queue = { add = function()
    if not stopped then stopped = true; error("CPU limit", 0) end
    asked = asked + 1
  end }
  find("ui").runtime = {}
  local poll = find("pollSummaries")
  pcall(poll, true)
  poll(true)
  assert(asked == 1, "the next poll does not ask")
  return asked
end

check({
  page(FOLDER .. "adjustments", { "Palette", "Common", "Controls", "Reader", "Channels", "ConfirmDialog", "ApiVersion" }),
  page(FOLDER .. "beepers", { "Palette", "Common" }),
  page(FOLDER .. "beepers/configuration", { "Palette", "Common", "Controls", "Reader" }),
  page(FOLDER .. "beepers/dshot", { "Palette", "Common", "Controls", "Reader" }),
  page(FOLDER .. "blackbox", { "Palette", "Common" }),
  page(FOLDER .. "blackbox/logging", { "Palette", "Common", "Controls", "Reader", "ApiVersion" }),
  page(FOLDER .. "blackbox/status", { "Palette", "Common", "Controls", "MspRuntime", "DataflashSummaryApi", "SdcardSummaryApi",
    "DataflashEraseApi", "ConfirmDialog" }, asksAgain),
  page(FOLDER .. "failsafe", { "Palette", "Common", "Controls", "Reader" }),
  page(FOLDER .. "modes", { "Palette", "Common", "Controls", "Reader", "Channels", "ConfirmDialog" }),
  page(FOLDER .. "stats", { "Palette", "Common", "Controls", "Reader" }),
})
