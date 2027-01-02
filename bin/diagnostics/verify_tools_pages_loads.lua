-- The pages under Tools ask the module loader for what they load (bin/core/page_load_stops.lua).
--   lua5.3 bin/diagnostics/verify_tools_pages_loads.lua
local check = assert(loadfile("bin/core/page_load_stops.lua"))()
local page = assert(loadfile("bin/core/page_modules.lua"))()
local FOLDER = "app/pages/tools/"

check({
  page(FOLDER .. "copy_profiles", { "Common", "Controls", "MspRuntime" }),
  page(FOLDER .. "select_profile", { "Common", "Controls", "MspRuntime", "Sensors", "Profile" }),
  page(FOLDER .. "flight_log", { "Common", "Controls", "FlightLog" }),
  page(FOLDER .. "diagnostics/crsf_sensors", { "Common", "MspRuntime", "StatusApi" }),
  page(FOLDER .. "diagnostics/elrs_link", { "Palette", "Common", "ElrsTask", "ConfirmDialog", "Armed" }),
  page(FOLDER .. "diagnostics/fblsensors", { "Common", "Controls", "MspRuntime", "RawImuApi" }),
  page(FOLDER .. "diagnostics/fblstatus", { "Common", "Controls", "MspRuntime", "AsyncLoadUi" }),
  { file = FOLDER .. "diagnostics/info/page.lua", ask = function(_, find)
    find("ensureLiveDeps")()
    local got = {}
    for _, name in ipairs({ "Version", "MspRuntime", "AsyncLoadUi", "VariantApi", "BoardInfoApi", "BuildInfoApi", "TelemetryConfigApi" }) do
      got[name] = find(name) and true or false
    end
    return got
  end },
  page(FOLDER .. "diagnostics/rfstatus", { "Common", "MspRuntime", "ValidateSensors" }),
  page(FOLDER .. "diagnostics/session_logs", { "Common" }),
  page(FOLDER .. "diagnostics/smartfuel", { "Common", "MspRuntime", "Sensors", "SmartfuelApi", "Log", "SmartFuelReserve" }),
  page(FOLDER .. "diagnostics/system_status", { "SystemState", "Common" }),
  page(FOLDER .. "diagnostics/validate_sensors", { "Common", "MspRuntime", "TelemetryApi" }),
})
