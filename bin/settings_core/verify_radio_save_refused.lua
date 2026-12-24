-- A save of the radio's settings that the card has not taken leaves nothing behind: the values stay on the page and are not
-- written with the next save of another page, and settings that were read while the card did not list the file never take the
-- place of the pilot's. The real settings library and the real writer on a stand-in card. Offline, from the repository root:
--   lua5.3 bin/settings_core/verify_radio_save_refused.lua
local checks, failures = 0, 0
local function check(ok, label, got)
  checks = checks + 1
  if not ok then failures = failures + 1 print("FAIL " .. label .. ": " .. tostring(got)) end
end
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FILE = "RFSUITE/user/preferences."

-- The card does not list the file (true: nor the temporary one beside it; "name": only the file itself); it takes no write.
local hidden, full = false, false
local function hides(path)
  return hidden and string.find(path, FILE, 1, true) ~= nil and (hidden == true or string.find(path, "%.lua$") ~= nil)
end
local cardOpen = io.open -- the card's own, not the one that a session before has put in its place
local function session()
  _G.rfsuite = nil
  Stubs.install(".")
  Stubs.reset()
  local open, stat = cardOpen, fstat
  io.open = function(path, mode, ...)
    if full and mode == "w" then return nil, "full" end
    if mode ~= "w" and hides(path) then return nil, "not there" end
    return open(path, mode, ...)
  end
  _G.fstat = function(path, ...)
    if hides(path) then return nil end
    if not string.find(path, FILE, 1, true) then return stat(path, ...) end
    local file = open(path, "rb")
    if not file then return nil end
    local size = file:seek("end")
    file:close()
    return { size = size }
  end
  -- As the radio's file system: no rename onto a name that exists, listed or not.
  local move = rename
  _G.rename = function(from, to, ...)
    local there = open(to, "rb")
    if there then there:close() return 8 end
    return move(from, to, ...)
  end
  loadScript("/SCRIPTS/RFSUITE/core/lib/require.lua", "bt")()
  return _G.rfsuite.require("lib/preferences.lua"), _G.rfsuite.require("app/pages/settings/common.lua")
end

-- The file is not listed as the tool opens, and there again when a page is saved.
Stubs.clearCard()
local radio = session()
local prefs = radio.load()
prefs.general.debug_level, prefs.flightlog.min_seconds = "trace", 77
assert(radio.save(prefs))
radio = session()
hidden = true
prefs = radio.load()
hidden = false
check(prefs.general.debug_level ~= "trace", "read while the card did not list the file: the defaults (control)", prefs.general.debug_level)
prefs.general.color_scheme = "dark"
local Common = _G.rfsuite.require("app/pages/settings/common.lua")
local ready, reason = Common.radioSaveReady(prefs)
check(ready == false and reason == "unread", "a page that writes the model's file first is told before it does", tostring(ready) .. " " .. tostring(reason))
local ok, why = radio.save(prefs)
check(ok == false and why == "unread", "not written over the settings the card lists again", tostring(ok) .. " " .. tostring(why))
check(radio.save(prefs) == false, "nor at the second press")
prefs = radio.load()
check(prefs.general.debug_level == "trace" and prefs.flightlog.min_seconds == 77, "the pilot's settings are still there", prefs.general.debug_level)
check(radio.save(prefs) == true, "read again they can be saved")

-- Still not listed at the first press, and there at the second. Also with the tool opened again in between.
for _, case in ipairs({ { true }, { "name" }, { "name", true } }) do
local label = (case[1] == true and "the file and the temporary one hidden" or "only the file hidden") .. (case[2] and ", opened again" or "")
Stubs.clearCard()
radio = session()
prefs = radio.load()
prefs.general.debug_level = "trace"
assert(radio.save(prefs))
radio = session()
hidden = case[1]
prefs = radio.load()
prefs.general.color_scheme = "dark"
ok, why = radio.save(prefs)
check(ok == false, label .. ": pressed while the card still does not list it: not stored", tostring(ok))
if case[2] then prefs = radio.load() end
hidden = false
ok, why = radio.save(prefs)
check(ok == false and why == "unread", label .. ": pressed again: not written over the settings that are there", tostring(ok) .. " " .. tostring(why))
check(radio.load().general.debug_level == "trace", label .. ": the pilot's settings are still there", radio.load().general.debug_level)
end

-- The settings stand under the temporary name, where an interrupted save has left them, or in the former file. The card lists
-- neither at the load, though it answers for the suite's own folder, and gives them again at the save.
local CARD = "/SCRIPTS/" .. FILE
local function put(name, text)
  local file = assert(cardOpen(name, "wb"))
  file:write(text)
  file:close()
end
local function text(name)
  local file = cardOpen(name, "rb")
  local all = file and file:read("a")
  if file then file:close() end
  return all
end
for _, kind in ipairs({ "temporary", "former" }) do
  Stubs.clearCard()
  radio = session()
  prefs = radio.load()
  prefs.general.debug_level = "trace"
  assert(radio.save(prefs))
  local stored = assert(text(CARD .. "lua"), "the settings file is not where the check looks for it")
  _G.del(CARD .. "lua")
  if kind == "temporary" then put(CARD .. "lua.tmp", stored) else put(CARD .. "ini", "[general]\ndebug_level=trace\n") end
  radio = session()
  hidden = true
  prefs = radio.load()
  check(prefs.general.debug_level ~= "trace" and prefs.absentAtLoad == true, kind .. " file hidden: the defaults (control)", prefs.general.debug_level)
  hidden = false
  prefs.general.color_scheme = "dark"
  ok, why = radio.save(prefs)
  check(ok == false and why == "unread", kind .. " file there again: not written over it", tostring(ok) .. " " .. tostring(why))
  prefs = radio.load() -- the tool opened again, in the same Lua state
  check(prefs.general.debug_level == "trace", kind .. " file: opened again, the pilot's settings are read", prefs.general.debug_level)
  check(radio.save(prefs) == true, kind .. " file: and can be saved")
end
-- A first save cut off while it was written holds no settings and keeps nobody from saving.
Stubs.clearCard()
radio = session()
prefs = radio.load()
put(CARD .. "lua.tmp", "return {\n  general = {\n")
check(radio.save(prefs) == true, "a temporary file cut off does not count as settings")

-- A card without the file, new: written, and written again.
Stubs.clearCard()
radio = session()
prefs = radio.load()
prefs.general.debug_level = "info"
check(_G.rfsuite.require("app/pages/settings/common.lua").radioSaveReady(prefs) == true, "a new card is ready for its first save")
check(prefs.absentAtLoad == true and radio.save(prefs) == true and radio.save(prefs) == true, "a new card takes the first save and the second")
Stubs.clearCard()
radio = session()
prefs = radio.load()
full = true
check(radio.save(prefs) == false, "a new card that takes no write (control)")
full = false
check(radio.save(prefs) == true, "and takes it later")

-- A save the card refuses, and the page is left with Discard: the next save of another page does not carry it.
for _, case in ipairs({ { "refused", true }, { "unconfirmed", false }, { nil, false, "unanswered" } }) do
  case[3] = case[3] or case[1]
  Stubs.clearCard()
  radio, Common = session()
  prefs = radio.load()
  prefs.general.color_scheme, prefs.localizations = "auto", prefs.localizations or {}
  assert(radio.save(prefs))
  local ctx = { preferences = prefs, reportSave = function() end }
  function ctx.savePreferences() if full then return false, "io", case[1] end return radio.save(prefs) end
  local ui = { config = { color_scheme = "dark" } }
  full = true
  Common.saveRadio(ctx, ui, "general", { color_scheme = "dark" })
  full = false
  check(ui.dirty == true and ui.config.color_scheme == "dark", case[3] .. ": the page keeps the value", ui.config.color_scheme)
  Common.saveRadio(ctx, {}, "localizations", { temperature_unit = 1 })
  local stored = radio.load().general.color_scheme
  check((stored ~= "dark") == case[2], case[3] .. ": what the next save of another page stores", stored)
  -- A page that puts its values into the settings itself: changed, removed and new ones.
  prefs.dashboard = { kept = 1, gone = 2 }
  local undo = Common.radioUndo(prefs, "dashboard")
  prefs.dashboard.kept, prefs.dashboard.gone, prefs.dashboard.new = 9, nil, 3
  full = true
  Common.saveRadio(ctx, nil, nil, nil, nil, { undo = undo })
  full = false
  local d = prefs.dashboard
  check((d.kept == 1 and d.gone == 2 and d.new == nil) == case[2], case[3] .. ": and what such a page leaves", d.kept)
end
Stubs.releaseCard()
print(string.format("radio save refused: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
