-- The pages of Setup ask the module loader for what they load (bin/core/page_load_stops.lua).
--   lua5.3 bin/setup/verify_setup_pages_loads.lua
local check = assert(loadfile("bin/core/page_load_stops.lua"))()
local page = assert(loadfile("bin/core/page_modules.lua"))()
local FOLDER = "app/pages/setup/"

-- The servo pages and what they share; the card's part of the two power pages.
local SERVOS = { with = "app/pages/setup/servos/servo_records.lua" }
local CARD = { with = "app/pages/setup/power/card_part.lua" }
local function card(_, find)
  local part = find("PowerCardPart")
  part.resolve(_G.rfsuite.session)
  return assert(part.captureCardEdit(_G.rfsuite.session, {}), "there is no edit of the card's part")
end
-- Radio Configuration loads what draws its rows as it is built.
local function built(module) module.build({ children = {}, x = 0, y = 0, w = 480, h = 272 }) end

check({
  page(FOLDER .. "accelerometer", { "Common", "Controls", "MspRuntime", "Reader", "StatusApi", "Calibration", "ConfirmDialog" }),
  page(FOLDER .. "alignment", { "Common", "Controls", "MspRuntime", "BoardAutoAlignApi", "ApiVersion", "Armed", "AutoAlignLifecycle", "Reader",
    "ConfirmDialog" }),
  page(FOLDER .. "configuration", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "gps", { "Common", "Controls", "Reader", "ApiVersion" }),
  page(FOLDER .. "mixer/swash", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "mixer/swashgeometry", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "mixer/tail", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "mixer/trims", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "model", { "Common", "Controls", "MspRuntime", "SavePipeline", "PilotConfigApi" }),
  page(FOLDER .. "ports", { "Common", "Controls", "Reader", "PortLabels", "ApiVersion" }),
  page(FOLDER .. "power/alerts", { "Common", "Controls", "ModelPageTarget" }),
  page(FOLDER .. "power/battery", { "PowerFields", "Common", "Controls", "PowerCardPart", "MspRuntime", "Reader", "Sensors", "SmartFuelReserve" }, card, CARD),
  page(FOLDER .. "power/preferences", { "Common", "Controls", "ModelPageTarget" }),
  page(FOLDER .. "power/smartfuel", { "PowerFields", "Common", "Controls", "PowerCardPart", "MspRuntime", "Log", "Reader" }, card, CARD),
  page(FOLDER .. "power/sources", { "Common", "Controls", "ApiVersion", "PowerFields", "Reader" }),
  page(FOLDER .. "radio_config", { "Common", "Controls", "ApiVersion", "Reader", "Rows" }, built),
  page(FOLDER .. "servos/bus", { "Common", "Controls", "Servos" }, nil, SERVOS),
  page(FOLDER .. "servos/pwm", { "Common", "Controls", "Servos" }, nil, SERVOS),
  page(FOLDER .. "telemetry", { "Common", "Controls", "Reader", "ConfirmDialog", "ApiVersion" }),
})
