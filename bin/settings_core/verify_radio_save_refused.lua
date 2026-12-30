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
local radio, Common, prefs, ok, why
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

-- The file is not listed as the tool opens, and there again when a page is saved: the save alone, and a page that asks first.
for _, asks in ipairs({ false, true }) do
Stubs.clearCard()
radio = session()
prefs = radio.load()
prefs.general.debug_level, prefs.flightlog.min_seconds = "trace", 77
assert(radio.save(prefs))
radio = session()
hidden = true
prefs = radio.load()
hidden = false
check(prefs.general.debug_level ~= "trace", "read while the card did not list the file: the defaults (control)", prefs.general.debug_level)
prefs.general.color_scheme = "dark"
if asks then
  Common = _G.rfsuite.require("app/pages/settings/common.lua")
  ok, why = Common.radioSaveReady(prefs)
  check(ok == false and why == "unread", "a page that writes the model's file first is told before it does", tostring(ok) .. " " .. tostring(why))
end
ok, why = radio.save(prefs)
check(ok == false and why == "unread", "not written over the settings the card lists again", tostring(ok) .. " " .. tostring(why))
check(radio.save(prefs) == false, "nor at the second press")
prefs = radio.load()
check(prefs.general.debug_level == "trace" and prefs.flightlog.min_seconds == 77, "the pilot's settings are still there", prefs.general.debug_level)
check(radio.save(prefs) == true, "read again they can be saved")
end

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

-- A new card, and a first save that writes its temporary file and gets no further: the rename fails, or the pass is stopped
-- there. That file is the suite's own, and the next press stores. A settings file the card lists by then is the pilot's.
local STOP = "stopped"
for _, case in ipairs({ { "a rename that fails" }, { "a pass stopped" }, { "a rename that fails, the pilot's file there", true } }) do
  Stubs.clearCard()
  radio, Common = session()
  prefs = radio.load()
  prefs.general.color_scheme = "dark"
  local move, open, close, writes = rename, io.open, io.close, false
  _G.rename = function() return 8 end
  if case[1] == "a pass stopped" then -- as the temporary file is closed
    io.open = function(path, mode, ...) writes = mode == "w" return open(path, mode, ...) end
    io.close = function(file) close(file) if writes then error(STOP, 0) end end
  end
  local went, stored = pcall(radio.save, prefs)
  _G.rename, io.open, io.close = move, open, close
  if case[1] == "a pass stopped" then ok = not went and stored == STOP else ok = went and stored == false end
  check(ok, case[1] .. " (control)", tostring(stored))
  check(text(CARD .. "lua") == nil and text(CARD .. "lua.tmp") ~= nil, case[1] .. ": only the temporary file is there (control)")
  if case[2] then put(CARD .. "lua", (string.gsub(text(CARD .. "lua.tmp"), '"dark"', '"light"'))) end
  prefs.general.debug_level = "info"
  ok, why = Common.radioSaveReady(prefs)
  check(ok == not case[2], case[1] .. ": ready for the next press", tostring(why))
  ok, why = radio.save(prefs)
  local after = radio.load().general
  if case[2] then
    check(ok == false and why == "unread" and after.color_scheme == "light", case[1] .. ": is not written over", after.color_scheme)
  else
    check(ok == true, case[1] .. ": the next press stores", tostring(why))
    check(after.color_scheme == "dark" and after.debug_level == "info", case[1] .. ": both values are on the card", after.debug_level)
  end
end

-- Cut off while it was written, such a file holds nothing, and a load would take the former file, which the card lists again.
Stubs.clearCard()
radio = session()
put(CARD .. "ini", "[general]\ndebug_level=trace\n")
hidden = true
prefs = radio.load()
local write = io.write
io.write = function(file, body) write(file, string.sub(body, 1, 200)) file:close() error(STOP, 0) end
ok, why = pcall(radio.save, prefs)
io.write, hidden = write, false
check(not ok and why == STOP and #(text(CARD .. "lua.tmp") or "") == 200, "a save cut off, the former file hidden (control)", tostring(why))
ok, why = radio.save(prefs)
check(ok == false and why == "unread", "the former file there again: not written over", tostring(why))
check(radio.load().general.debug_level == "trace", "and the tool opened again reads it")

-- Stopped behind the last rename: the file is on the card, and it is this table's own.
Stubs.clearCard()
radio = session()
prefs = radio.load()
prefs.general.color_scheme = "dark"
local collect = collectgarbage
collectgarbage = function(what, ...) if what == "collect" then error(STOP, 0) end return collect(what, ...) end
ok, why = pcall(radio.save, prefs)
collectgarbage = collect
check(not ok and why == STOP and text(CARD .. "lua") ~= nil, "a pass stopped behind the last rename (control)", tostring(why))
prefs.general.debug_level = "info"
ok, why = radio.save(prefs)
check(ok == true and radio.load().general.debug_level == "info", "its own file is no pilot's: the next press stores", tostring(why))

-- Two Lua states, the dashboard and the tool. The dashboard's save stops before its rename; the tool reads that file, changes a
-- value, and its own save stops there as well. What stands under the temporary name now is newer than what the dashboard holds.
Stubs.clearCard()
radio = session()
prefs = radio.load()
prefs.general.color_scheme = "dark"
local turn, refuse = rename, function() return 8 end
_G.rename = refuse
check(radio.save(prefs) == false, "the dashboard's save stops before its rename (control)")
_G.rename = turn
local tool = session()
local theirs = tool.load()
check(theirs.general.color_scheme == "dark", "the tool reads what it left (control)", theirs.general.color_scheme)
theirs.general.debug_level = "trace"
turn, _G.rename = rename, refuse
check(tool.save(theirs) == false and text(CARD .. "lua") == nil, "and its own save stops there too (control)")
_G.rename = turn
ok, why = radio.save(prefs)
check(ok == false and why == "unread", "the dashboard does not write its older values over the tool's", tostring(why))
check(tool.load().general.debug_level == "trace", "which are read at the next opening")

-- The settings were read from the temporary file, which could not take its name. A save goes through, also with an older
-- former file beside it. And where that file takes its name during a save whose own write then fails, the next press stores.
for _, case in ipairs({ { "read from the temporary file" }, { "with the former file beside it", former = true },
  { "and a save that fails once", fails = true } }) do
  Stubs.clearCard()
  radio = session()
  prefs = radio.load()
  prefs.general.debug_level = "trace"
  assert(radio.save(prefs))
  local stored = text(CARD .. "lua")
  _G.del(CARD .. "lua")
  put(CARD .. "lua.tmp", stored)
  if case.former then put(CARD .. "ini", "[general]\ndebug_level=info\n") end
  radio = session()
  local move = rename
  _G.rename = function() return 8 end
  prefs = radio.load()
  _G.rename = move
  check(prefs.general.debug_level == "trace" and prefs.absentAtLoad ~= nil, case[1] .. " (control)", tostring(prefs.absentAtLoad))
  prefs.general.color_scheme = "dark"
  if case.fails then
    full = true
    ok, why = radio.save(prefs)
    full = false
    check(ok == false and text(CARD .. "lua") == stored, case[1] .. ": the file has its name by then (control)", tostring(why))
  end
  ok, why = radio.save(prefs)
  check(ok == true, case[1] .. ": stored", tostring(why))
  local after = radio.load().general
  check(after.debug_level == "trace" and after.color_scheme == "dark", case[1] .. ": all values are on the card", after.color_scheme)
end

-- A write that comes back short and is taken off the card again: nothing of it is there, and what appears later is the pilot's.
Stubs.clearCard()
radio = session()
prefs = radio.load()
local size = fstat
_G.fstat = function(path, ...) local info = size(path, ...) if info and string.find(path, "%.tmp$") then info.size = info.size - 1 end return info end
local disposition
ok, why, disposition = radio.save(prefs)
_G.fstat = size
check(ok == false and disposition == "refused" and text(CARD .. "lua.tmp") == nil, "a short write is taken off the card and answers refused", tostring(disposition))
put(CARD .. "ini", "[general]\ndebug_level=trace\n")
ok, why = radio.save(prefs)
check(ok == false and why == "unread", "and a former file that appears then is not written over", tostring(why))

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
-- Taking back is itself stopped at the instruction limit, anywhere: nothing the pilot had stored may be missing then.
do
  local least, stops = nil, 0
  for limit = 1, 400 do
    prefs = { dashboard = { kept = 1, gone = 2, other = 4 } }
    local undo = Common.radioUndo(prefs, "dashboard")
    prefs.dashboard.kept, prefs.dashboard.gone, prefs.dashboard.new = 9, nil, 3
    local through = pcall(function()
      debug.sethook(function() debug.sethook() error("CPU limit", 0) end, "", limit)
      undo()
      debug.sethook()
    end)
    local d, there = prefs.dashboard, 0
    if d.kept ~= nil then there = there + 1 end
    if d.other == 4 then there = there + 1 end
    least = math.min(least or there, there)
    if through then
      check(d.kept == 1 and d.gone == 2 and d.other == 4 and d.new == nil, "taken back whole (control)", d.kept)
      break
    end
    stops = stops + 1
  end
  check(stops > 10, "taking back is stopped at many places (control)", stops)
  check(least == 2, "stopped while it is taken back: no stored setting is missing", least)
end
-- What the suite switches off by itself is no edit that could be discarded: it stays off where the card refuses the save.
do
  prefs = { inflight = { on_model = "Heli", enabled = true } }
  local ctx = { preferences = prefs, savePreferences = function() return false, "io", "refused" end }
  Common.saveRadio(ctx, nil, "inflight", { on_model = Common.UNSET, enabled = false }, nil, { report = false, keep = true })
  check(prefs.inflight.on_model == nil and prefs.inflight.enabled == false, "switched off by the suite: stays off", prefs.inflight.enabled)
end
Stubs.releaseCard()
print(string.format("radio save refused: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
