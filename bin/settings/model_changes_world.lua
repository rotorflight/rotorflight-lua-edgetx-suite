-- Real model stores on the accounting stubs' isolated card, for the tests of changes to the model's file:
--   local _ENV = assert(loadfile("bin/settings/model_changes_world.lua"))("name of the test")
local TITLE = ...
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local A, B = "0123456789ABCDEF01234567", "FEDCBA9876543210FEDCBA98"
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end

local function modelChanges()
  return _G.rfsuite.require("lib/settings_core/model_changes.lua")
end

local function bytes(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local function generation(path)
  return tonumber(string.match(bytes(path) or "", "\n%-%- generation (%d+)[^\n]*\n$"))
end

local function write(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
end

local function newWorld()
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  local CS = _G.rfsuite.require("lib/config_store.lua")
  CS.allowMigration(true)
  assert(MP.saveByMcuId(A, { craft = { name = "Alpha" }, battery = { pack = 4000, source = "old" } }))
  assert(MP.saveByMcuId(B, { craft = { name = "Bravo" }, battery = { pack = 6000 } }))
  local a, b = MP.buildPath(A), MP.buildPath(B)
  local baseline = MP.loadByMcuId(A, true)
  _G.rfsuite.session.mcu_id, _G.rfsuite.session.modelPreferences, _G.rfsuite.session.modelPreferencesFile = A, baseline, a
  local function independent(path)
    local store = CS.new({ name = "model preferences", schema = MP.MODEL_SCHEMA })
    local prefs, info = store:load(path, { recover = false, legacy = false })
    assert(info.found and not info.error)
    return prefs, store
  end
  return MP, CS, a, b, baseline, independent
end

local function finish()
  Stubs.releaseCard()
  print(string.format("%s: %d checks, %d failures", TITLE, checks, failures))
  os.exit(failures == 0 and 0 or 1)
end

return setmetatable({
  check = check,
  modelChanges = modelChanges,
  bytes = bytes,
  generation = generation,
  write = write,
  newWorld = newWorld,
  Stubs = Stubs,
  A = A,
  B = B,
  finish = finish,
}, { __index = _G, __newindex = _G })
