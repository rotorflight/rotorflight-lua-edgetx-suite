-- The settings libraries stay loaded for a whole session. Where lib/config_store.lua could not be loaded under one of them once,
-- the settings are read and saved all the same as soon as it can be. Offline, from the repository root:
--   lua5.3 bin/settings_core/verify_store_asked_again.lua
local checks, failures = 0, 0
local function check(ok, label, got)
  checks = checks + 1
  if not ok then failures = failures + 1 print("FAIL " .. label .. ": " .. tostring(got)) end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local ID = "0123456789abcdef01234567"

-- A session on an empty card with both libraries' settings stored; then a new one, in which the store does not load `failing` times.
local function session(failing)
  _G.rfsuite = nil
  Stubs.install(".")
  Stubs.reset()
  loadScript("/SCRIPTS/RFSUITE/core/lib/require.lua", "bt")()
  local load = loadScript
  _G.loadScript = function(path, ...)
    if failing > 0 and string.find(path, "lib/config_store.lua", 1, true) then failing = failing - 1 return nil, "stopped" end
    return load(path, ...)
  end
  _G.rfsuite.session = { mcu_id = ID }
end

for _, case in ipairs({ { 0, "loaded at once" }, { 1, "loaded at the second try" }, { 2, "loaded at the third try" } }) do
  Stubs.clearCard()
  session(0)
  local radio, model = _G.rfsuite.require("lib/preferences.lua"), _G.rfsuite.require("lib/model_preferences.lua")
  local prefs, own = radio.load(), model.loadByMcuId(ID, true)
  prefs.general.debug_level, own.battery.flighttime = "trace", 451
  assert(radio.save(prefs) ~= false and model.saveByMcuId(ID, own))

  session(case[1])
  radio = _G.rfsuite.require("lib/preferences.lua")
  prefs = radio.load()
  if case[1] == 2 then
    -- The defaults that are answered meanwhile are not the pilot's settings: a save that finds the store must not write them.
    prefs.general.debug_level = "info"
    local stored, why = radio.save(prefs)
    prefs = radio.load()
    check(stored == false and why == "unread" and prefs.general.debug_level == "trace", case[2] .. ": defaults are not saved over the settings", why)
  end
  check(prefs.general.debug_level == "trace", case[2] .. ": the radio's settings are read", prefs.general.debug_level)
  prefs.general.debug_level = "info"
  check(radio.save(prefs) ~= false and radio.load().general.debug_level == "info", case[2] .. ": and saved")

  session(case[1])
  model = _G.rfsuite.require("lib/model_preferences.lua")
  own = model.loadByMcuId(ID, true)
  if case[1] == 2 then own = model.loadByMcuId(ID, true) end
  check(own ~= nil and own.battery.flighttime == 451, case[2] .. ": the model's settings are read", own and own.battery.flighttime)
  check(own ~= nil and model.saveByMcuId(ID, own), case[2] .. ": and saved")
end
Stubs.releaseCard()
print(string.format("store asked again: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
