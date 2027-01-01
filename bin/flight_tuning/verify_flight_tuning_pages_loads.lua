-- The Flight Tuning pages ask the module loader for what they load (bin/core/page_load_stops.lua).
--   lua5.3 bin/flight_tuning/verify_flight_tuning_pages_loads.lua
local check = assert(loadfile("bin/core/page_load_stops.lua"))()
local page = assert(loadfile("bin/core/page_modules.lua"))()
local FOLDER = "app/pages/flight_tuning/"

-- The pages with rows of two fields load those as they are drawn.
local function drawn(module)
  local children = {}
  module.build({ children = children, x = 0, y = 0, w = 800, h = 480, requestRebuild = function() end })
  return #children
end

check({
  page(FOLDER .. "advanced/autolevel", { "Common", "Controls", "Reader", "Rows" }, drawn),
  page(FOLDER .. "advanced/main_rotor", { "Common", "Controls", "Reader", "Rows" }, drawn),
  page(FOLDER .. "advanced/pid_bandwidth", { "Palette", "Common", "Controls", "Reader" }),
  page(FOLDER .. "advanced/pid_controller", { "Palette", "Common", "Controls", "ApiVersion", "Reader", "Rows" }, drawn),
  page(FOLDER .. "advanced/rates_advanced/advanced", { "Palette", "Common", "Controls", "ApiVersion", "Reader" }),
  page(FOLDER .. "advanced/rates_advanced/cyclic_behaviour", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "advanced/rates_advanced/table", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "advanced/rescue", { "Common", "Controls", "Reader", "Rows" }, drawn),
  page(FOLDER .. "advanced/tail_rotor", { "Palette", "Common", "Controls", "Governor", "Reader", "ApiVersion", "Rows" }, drawn),
  page(FOLDER .. "governor", { "Palette", "Common", "Controls", "Governor", "Reader", "GovernorFields" }),
  page(FOLDER .. "pids", { "Palette", "Common", "Controls", "Reader" }),
  page(FOLDER .. "rates", { "Palette", "Common", "Controls", "Reader" }),
  -- The start afresh of the change journal, and what a Save needs: each on a visit of its own, as they share modules.
  page(FOLDER .. "tune_advisor", { "Palette", "Common", "Controls", "MspRuntime", "Profile", "ChangeJournal", "JournalCompact" }, function(_, find)
    local ui = find("ui")
    ui.mcu, ui.compactOwed = "abc123", true
    find("compactPass")()
    return { ui.compactJob ~= nil, ui.compactOwed }
  end),
  page(FOLDER .. "tune_advisor", { "ChangeJournal", "StatusApi", "RcTuningApi", "PidTuningApi", "PidProfileApi", "SavePipeline", "Cache", "Armed" },
    function(_, find) return find("ensureSaveDeps")() and true or false end),
})
