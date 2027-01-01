-- The pages of Setup > ESC & Motors and Setup > Governor ask the module loader for what they load (bin/core/page_load_stops.lua).
--   lua5.3 bin/esc/verify_esc_and_governor_pages_loads.lua
local check = assert(loadfile("bin/core/page_load_stops.lua"))()
local page = assert(loadfile("bin/core/page_modules.lua"))()
local FOLDER = "app/pages/setup/"
local MAKERS = FOLDER .. "esc_motors/esc_tools/escmfg/"
local function nothing() end

-- A maker's page is made by esc_page.lua, which loads for it: the modules every page shares, a file of the maker's folder, the ESC's own
-- current limit, and behind the four-way link the message that selects an ESC and the one that counts the motors.
local function maker(id, names, more)
  return { file = MAKERS .. id .. "/page.lua", with = FOLDER .. "esc_motors/esc_tools/esc_page.lua", ask = function(module, find)
    local sent = {}
    local state = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
    state.queue = { add = function(_, message) sent[#sent + 1] = message.command end, isProcessed = function() return true end }
    local view = module.getViewState(nothing)
    local answer = more and more(module, find)
    local sheet = module.onHelp and module.onHelp({})
    for _, name in ipairs(names) do assert(find(name), name .. " is not there") end
    return { view, answer, sheet, sent }
  end }
end
local SHARED = { "Common", "Controls", "Runtime", "Reader" }
local function part(module) return type(assert(module.part("init"))) end
local function fourWay(module, find)
  find("askMotorCount")()
  find("selectEsc")(_G.rfsuite.require("tasks/msp/runtime.lua").getState().queue, 0)
  return part(module)
end

check({
  page(FOLDER .. "esc_motors/esc_tools/run", { "Common" }),
  page(FOLDER .. "esc_motors/motor_override", { "Common", "Controls", "Reader", "ConfirmDialog" }),
  page(FOLDER .. "esc_motors/rpm", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "esc_motors/srxl2", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "esc_motors/telemetry", { "Common", "Controls", "Reader", "MspRuntime", "ApiVersion", "EscSensorTrialApi", "Armed" }),
  page(FOLDER .. "esc_motors/throttle", { "Common", "Controls", "Reader", "ApiVersion" }),
  page(FOLDER .. "governor/curves", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "governor/filters", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "governor/general", { "Common", "Controls", "Reader" }),
  page(FOLDER .. "governor/time", { "Common", "Controls", "Reader", "GovernorFields" }),
  maker("am32", SHARED, fourWay), maker("blheli_s", SHARED, fourWay), maker("bluejay", SHARED, fourWay),
  maker("flrtr", SHARED, part), maker("hw5", SHARED, part), maker("omp", SHARED, part), maker("scorp", SHARED, part), maker("xdfly", SHARED, part),
  maker("yge", SHARED, part), maker("ztw", SHARED, part),
})
