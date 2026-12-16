-- A store in the former INI format beside a save that stopped before its rename: each of the three
-- stores that bring a former file across (lib/config_store.lua Store:migrate) -- the radio's settings,
-- a model's settings, the replaced model names -- with the real modules on the accounting stubs' card.
-- Desktop Lua 5.3, from the repository root:
--
--   lua5.3 bin/core/verify_store_migration.lua
--
-- A save writes the new file under a temporary name, deletes the old one and renames. Stopped between
-- the two, the temporary file is the whole new store. With a former file still there, the next load must
-- keep the save and set the former file aside, not write the former values over it. Stopped while it writes,
-- the temporary file is torn and counts for nothing.

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()

local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local function writeFile(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
end

-- A Lua state that has loaded nothing of the suite yet and may bring a card across, as the tool's; a widget's may not.
local function fresh(widget)
  _G.__rfsuite_config_store, _G.__rfsuite_model_name_store = nil, nil
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  _G.rfsuite.require("lib/config_store.lua").allowMigration(not widget)
end

local MCU = "0123456789ABCDEF01234567"

-- Each store: where its file is, the former file, a save of the new value, and the value a load answers.
local STORES = {
  { name = "radio settings",
    path = function() return _G.rfsuite.require("lib/preferences.lua").getPath() end,
    former = "[dashboard]\ntheme_preflight = system/grid\n", old = "system/grid", new = "system/urban", own = "system/default",
    save = function(value)
      local P = _G.rfsuite.require("lib/preferences.lua")
      local prefs = P.load()
      prefs.dashboard.theme_preflight = value
      return P.save(prefs)
    end,
    read = function() return (_G.rfsuite.require("lib/preferences.lua").load()).dashboard.theme_preflight end },
  { name = "a model's settings",
    path = function() return _G.rfsuite.require("lib/model_preferences.lua").buildPath(MCU) end,
    former = "[dashboard]\nmodel_theme_preflight = system/grid\n", old = "system/grid", new = "system/urban", own = "system/default",
    save = function(value)
      local MP = _G.rfsuite.require("lib/model_preferences.lua")
      local prefs = MP.loadByMcuId(MCU, true)
      prefs.dashboard.model_theme_preflight = value
      return MP.saveByMcuId(MCU, prefs)
    end,
    read = function() return _G.rfsuite.require("lib/model_preferences.lua").loadByMcuId(MCU, true).dashboard.model_theme_preflight end },
  { name = "replaced model names",
    path = function() return _G.rfsuite.paths.user .. "/model_name_restore.lua" end,
    former = function() return "[" .. model.getInfo().filename .. "]\nprevious_name = Old name\n" end, old = "Old name", new = "New name", own = "Own name",
    save = function(value) return _G.rfsuite.require("lib/model_name_store.lua").remember(value) end,
    read = function() return _G.rfsuite.require("lib/model_name_store.lua").pending() end },
}

-- Which file is the store, for every state one interruption can leave: the file under its own name, else a
-- temporary file that is whole, else the former file, else none.
local function putFormer(store, path)
  writeFile((string.gsub(path, "%.lua$", ".ini")), type(store.former) == "function" and store.former() or store.former)
end

for _, store in ipairs(STORES) do
  fresh()
  Stubs.clearCard()
  local none = store.read()
  local text = {}
  for _, value in ipairs({ store.new, store.own }) do
    fresh()
    Stubs.clearCard()
    store.save(value)
    text[value] = readFile(store.path())
    check(text[value] ~= nil and string.find(text[value], value, 1, true) ~= nil, store.name .. ": the file of " .. value .. " was written (instrument)")
  end
  for _, own in ipairs({ false, true }) do
    for _, tmp in ipairs({ "none", "torn", "whole" }) do
      for _, former in ipairs({ false, true }) do
        for _, host in ipairs({ "the tool", "a widget" }) do
          local tag = string.format("%s, %s%s%s, read by %s first: ", store.name, own and ".lua " or "", tmp ~= "none" and tmp .. " .tmp " or "", former and ".ini" or "", host)
          local want = own and store.own or (tmp == "whole" and store.new) or (former and store.old) or none
          fresh()
          Stubs.clearCard()
          store.save(store.new)
          local path = store.path()
          assert(os.remove(path))
          if own then writeFile(path, text[store.own]) end
          if tmp ~= "none" then writeFile(path .. ".tmp", tmp == "whole" and text[store.new] or string.sub(text[store.new], 1, #text[store.new] // 2)) end
          if former then putFormer(store, path) end
          fresh(host == "a widget")
          local got = store.read()
          check(got == want, tag .. "answers " .. tostring(want) .. " (" .. tostring(got) .. ")")
          fresh()
          got = store.read()
          check(got == want, tag .. "and so does the tool after it (" .. tostring(got) .. ")")
          if want ~= none then
            check(readFile(path) ~= nil and readFile((string.gsub(path, "%.lua$", ".ini"))) == nil, tag .. "the store is under its name, no former file beside it")
          end
        end
      end
    end
  end

  -- The way there, through the stores' own calls: a widget reads the former file and saves, the card refuses
  -- the rename, and the tool loads next.
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  local path = store.path()
  assert(os.remove(path))
  putFormer(store, path)
  fresh(true)
  local rawRename = _G.rename
  _G.rename = function(from, to) if string.sub(to, -#string.match(path, "[^/]+$")) == string.match(path, "[^/]+$") then return 1 end return rawRename(from, to) end
  local saved = store.save(store.new)
  _G.rename = rawRename
  check(not saved and readFile(path) == nil and readFile(path .. ".tmp") ~= nil, store.name .. ", a widget's save cut off: left under the temporary name (instrument)")
  fresh()
  local got = store.read()
  check(got == store.new, store.name .. ", a widget's save cut off: the tool finds that save (" .. tostring(got) .. ")")
end

Stubs.releaseCard()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
