-- A store in the former INI format beside a save that stopped before its rename: each of the three
-- stores that bring a former file across (lib/config_store.lua Store:migrate) -- the radio's settings,
-- a model's settings, the replaced model names -- with the real modules on the accounting stubs' card.
-- Desktop Lua 5.3, from the repository root:
--
--   lua5.3 bin/core/verify_store_migration.lua
--   lua5.3 bin/core/verify_store_migration.lua --self-test
--
-- A save writes the new file under a temporary name, deletes the old one and renames. Stopped between
-- the two, the temporary file is the whole new store. With a former file still there, the next load must
-- keep the save and set the former file aside, not write the former values over it. Stopped while it writes,
-- the temporary file is torn and counts for nothing.

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()

local selfTest = arg[1] == "--self-test"
local CONFIG_STORE = "/lib/config_store.lua"
local mutation = nil
local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not selfTest then print("FAIL " .. label) end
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
  local plainLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if not mutation or string.sub(path, -#CONFIG_STORE) ~= CONFIG_STORE then return plainLoad(path, mode) end
    local text = string.gsub(assert(readFile("src/rfsuite" .. CONFIG_STORE)), "\r\n", "\n")
    local first, last = string.find(text, mutation[1], 1, true)
    assert(first and not string.find(text, mutation[1], last + 1, true), "anchor not found exactly once: " .. mutation[1])
    mutation.handedOut = true
    return assert(load(string.sub(text, 1, first - 1) .. mutation[2] .. string.sub(text, last + 1), "@config_store.lua"))
  end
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

local function run()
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

  -- The cut off save again, and one read of it comes back short while the tool loads it, where no directory entry
  -- can be asked for the size.
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  path = store.path()
  assert(os.rename(path, path .. ".tmp"))
  putFormer(store, path)
  fresh()
  store.path()
  local plainRead, shortened, tmpHandle, plainOpen, plainStat = io.read, false, nil, io.open, _G.fstat
  _G.fstat = nil
  io.open = function(name, mode, ...)
    local f, why = plainOpen(name, mode, ...)
    if f and not shortened and name == path .. ".tmp" and not string.find(mode or "r", "[wa+]") then tmpHandle = f end
    return f, why
  end
  io.read = function(f, ...)
    local part = plainRead(f, ...)
    if f == tmpHandle and not shortened and type(part) == "string" and #part > 40 then shortened = true return string.sub(part, 1, 20) end
    return part
  end
  got = store.read()
  io.open, io.read, _G.fstat = plainOpen, plainRead, plainStat
  check(shortened and got == store.new, store.name .. ", one short read of a cut off save: it still counts (" .. tostring(got) .. ")")

  -- A read the card breaks off after some bytes, which looks like the end of the file. While the tool loads:
  -- the cut off save beside its former file, its first opening refused and every read after it broken off; and
  -- the store alone, every read of it broken off. A later load finds what was there.
  for _, card in ipairs({ ".tmp", "" }) do
    fresh()
    Stubs.clearCard()
    store.save(store.new)
    path = store.path()
    if card == ".tmp" then
      assert(os.rename(path, path .. ".tmp"))
      putFormer(store, path)
    end
    fresh()
    store.path()
    local realOpen, realRead, realStat, opened, handles, given = io.open, io.read, _G.fstat, 0, {}, {}
    _G.fstat = function(name)
      if name == _G.rfsuite.paths.core then return { size = 0 } end
      local f = realOpen(name, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size }
    end
    io.open = function(name, mode, ...)
      local reads = name == path .. card and not string.find(mode or "r", "[wa+]")
      if reads then opened = opened + 1 end
      if reads and card == ".tmp" and opened == 1 then return nil, "io" end
      local f, why = realOpen(name, mode, ...)
      if f and reads then handles[f] = true end
      return f, why
    end
    io.read = function(f, ...)
      if not handles[f] then return realRead(f, ...) end
      if given[f] then return "" end
      given[f] = true
      local part = realRead(f, ...)
      return type(part) == "string" and string.sub(part, 1, 40) or part
    end
    store.read()
    io.open, io.read, _G.fstat = realOpen, realRead, realStat
    fresh()
    got = store.read()
    check(next(given) ~= nil and got == store.new, store.name .. ", every read of the " .. (card == "" and "store" or "cut off save") .. " broken off at a load: it is kept (" .. tostring(got) .. ")")
  end

  -- The last part of a save does not reach the card, and only the directory shows it: the save says so, and the
  -- store before it stays. Nothing of the file there, and a part of it.
  for _, lost in ipairs({ 0, 20, "not listed" }) do
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  path = store.path()
  fresh()
  store.path()
  do
    local realStat, realClose, short = _G.fstat, io.close, nil
    local names, realOpen = {}, io.open
    _G.fstat = function(name)
      local f = realOpen(name, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size }
    end
    io.open = function(name, mode, ...)
      local f, why = realOpen(name, mode, ...)
      if f and mode == "w" and string.sub(name, -4) == ".tmp" then names[f] = name end
      return f, why
    end
    io.close = function(f)
      realClose(f)
      if names[f] then
        short = names[f]
        if lost == "not listed" then
          assert(os.remove(short))
        else
          local e = assert(realOpen(short, "w"))
          e:write(string.rep("-", lost))
          e:close()
        end
      end
    end
    local wrote = store.save(store.own)
    _G.fstat, io.close, io.open = realStat, realClose, realOpen
    fresh()
    got = store.read()
    check(short ~= nil and not wrote and got == store.new, store.name .. ", a save lost with its close, " .. lost .. " bytes there: said, the store before it kept (" .. tostring(got) .. ")")
  end
  end

  -- The store is there under its temporary name alone and the card refuses to rename it: a save that the card
  -- then cannot write leaves it, and one after the card takes the rename again stores its value.
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  path = store.path()
  assert(os.rename(path, path .. ".tmp"))
  fresh()
  do
    local realRename, realWrite = _G.rename, io.write
    _G.rename = function() return 1 end
    io.write = function(f, ...) if io.type(f) == "file" then return nil, "full" end return realWrite(f, ...) end
    local wrote = store.save(store.own)
    _G.rename, io.write = realRename, realWrite
    fresh()
    got = store.read()
    check(not wrote and got == store.new, store.name .. ", a save over the only copy fails: the copy is kept (" .. tostring(got) .. ")")
    -- The same copy, and the card does not open it: nothing is written over it either.
    assert(os.rename(path, path .. ".tmp"))
    fresh()
    store.path()
    local realOpen, realStat = io.open, _G.fstat
    _G.fstat = function(name)
      if name == _G.rfsuite.paths.core then return { size = 0 } end
      local f = realOpen(name, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size }
    end
    io.open = function(name, mode, ...)
      -- The folder answers to two spellings, and the card refuses the file under both.
      if string.match(name, "[^/]+$") == string.match(path, "[^/]+$") .. ".tmp" and not string.find(mode or "r", "[wa+]") then return nil, "io" end
      return realOpen(name, mode, ...)
    end
    wrote = store.save(store.own)
    io.open, _G.fstat = realOpen, realStat
    fresh()
    got = store.read()
    check(not wrote and got == store.new, store.name .. ", a save over the only copy, which does not open: the copy is kept (" .. tostring(got) .. ")")
    assert(os.rename(path, path .. ".tmp"))
    fresh(true)
    wrote = store.save(store.own)
    fresh()
    got = store.read()
    check(wrote and got == store.own, store.name .. ", a save beside the only copy: stored (" .. tostring(got) .. ")")
  end

  -- The store is whole, and the card answers nothing at all for one load of the tool, neither an opening nor a
  -- directory entry, and is back where the tool would write. It writes nothing in the store's place: what that
  -- holds is there afterwards.
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  path = store.path()
  fresh()
  store.path()
  _G.rfsuite.require("lib/model_name_store.lua")
  do
    local realOpen, realStat, looks, dead = io.open, _G.fstat, 0, true
    local base = string.match(path, "([^/]+)%.lua$")
    _G.fstat = function(name)
      if dead then return nil end
      if name == _G.rfsuite.paths.core then return { size = 0 } end
      local f = realOpen(name, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size }
    end
    io.open = function(name, mode, ...)
      if string.find(mode or "r", "[wa+]") then dead = false end
      if dead and string.find(name, base, 1, true) then looks = looks + 1 return nil, "io" end
      return realOpen(name, mode, ...)
    end
    store.read()
    io.open, _G.fstat = realOpen, realStat
    fresh()
    got = store.read()
    check(looks > 0 and got == store.new, store.name .. ", a card that answered nothing for one load of the tool: the store is kept (" .. tostring(got) .. ")")
  end

  -- Only the former file is there and a widget's first opening of it is refused, though the directory lists it:
  -- the same load reads it all the same.
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  path = store.path()
  assert(os.remove(path))
  putFormer(store, path)
  fresh(true)
  store.path()
  do
    local realOpen, realStat, refused, loading = io.open, _G.fstat, 0, false
    local ini = string.gsub(path, "%.lua$", ".ini")
    _G.fstat = function(name)
      if name == _G.rfsuite.paths.core then return { size = 0 } end
      local f = realOpen(name, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size }
    end
    local Store = getmetatable(_G.rfsuite.require("lib/config_store.lua").new({})).__index
    local plain = Store.loadLegacy
    Store.loadLegacy = function(...)
      loading = true
      local a, b = plain(...)
      loading = false
      return a, b
    end
    io.open = function(name, mode, ...)
      if loading and refused == 0 and name == ini then refused = 1 return nil, "io" end
      return realOpen(name, mode, ...)
    end
    got = store.read()
    io.open, _G.fstat, Store.loadLegacy = realOpen, realStat, plain
    check(refused == 1 and got == store.old, store.name .. ", a widget's first opening of the former file refused: read all the same (" .. tostring(got) .. ")")
  end

  -- Only the former file is there, and the card answers nothing at all, neither an opening nor a directory
  -- entry, while a widget loads. Then it lists the file and does not open it: a model's settings say so. Once it
  -- answers again, the same widget finds the file.
  fresh()
  Stubs.clearCard()
  store.save(store.new)
  path = store.path()
  assert(os.remove(path))
  putFormer(store, path)
  fresh(true)
  store.path()
  local names = _G.rfsuite.require("lib/model_name_store.lua")
  do
    local realOpen, realStat, dead, shut, looks = io.open, _G.fstat, true, true, 0
    _G.fstat = function(name)
      if dead then return nil end
      if name == _G.rfsuite.paths.core then return { size = 0 } end
      local f = realOpen(name, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      return { size = size }
    end
    io.open = function(name, mode, ...)
      if dead then looks = looks + 1 return nil, "io" end
      if shut and string.sub(name, -4) == ".ini" then return nil, "io" end
      return realOpen(name, mode, ...)
    end
    local first = store.read()
    dead = false
    if store.name == "a model's settings" then
      local prefs = _G.rfsuite.require("lib/model_preferences.lua").loadByMcuId(MCU, true)
      check(prefs.loadError ~= nil, store.name .. ", a card that did not answer once and then does not open the former file: said to be unread")
    end
    shut = false
    names.invalidate()
    got = store.read()
    io.open, _G.fstat = realOpen, realStat
    check(looks > 0 and first ~= store.old, store.name .. ", a card that does not answer: nothing was read (instrument)")
    check(got == store.old, store.name .. ", a card that did not answer once: a widget finds the former file after it (" .. tostring(got) .. ")")
  end

  -- The card refuses some openings of one file in a row while the tool loads, whichever they are: the store
  -- beside its former file, the store alone, and the former file alone. What that file holds is what a later
  -- load answers; nothing older and no defaults are written in its place. The directory entry answers all the
  -- while, as on a radio.
  for _, card in ipairs({ "store and former", "store", "former" }) do
    for long = 1, 5 do for nth = 1, 10 do
      fresh()
      Stubs.clearCard()
      store.save(store.new)
      path = store.path()
      local ini = string.gsub(path, "%.lua$", ".ini")
      if card ~= "store" then
        assert(os.remove(path))
        putFormer(store, path)
      end
      if card == "store and former" then
        fresh(true)
        check(store.save(store.new) and readFile(path) ~= nil and readFile(ini) ~= nil,
          store.name .. ", a widget's save: the store stands beside the former file (instrument)")
      end
      local refused, want = card == "former" and ini or path, card == "former" and store.old or store.new
      fresh()
      store.path()
      local realOpen, asked, realStat = io.open, 0, _G.fstat
      _G.fstat = function(name)
        local f = realOpen(name, "rb")
        if not f then return nil end
        local size = f:seek("end")
        f:close()
        return { size = size }
      end
      io.open = function(name, mode, ...)
        if name == refused and not string.find(mode or "r", "[wa+]") then
          asked = asked + 1
          if asked >= nth and asked < nth + long then return nil, "io" end
        end
        return realOpen(name, mode, ...)
      end
      store.read()
      io.open, _G.fstat = realOpen, realStat
      if asked < nth then break end
      fresh()
      got = store.read()
      check(got == want, string.format("%s, %s on the card, openings %d to %d refused at a load: it is kept (%s)", store.name, card, nth, nth + long - 1, tostring(got)))
    end end
  end
end
end

if selfTest then
  local MUTATIONS = {
    { name = "migrated over a cut off save", 'if form == "unfinished" or form == "unread" then return false end', 'if form == "unread" then return false end' },
    { name = "migrated over a store the card does not give", 'if form == "unfinished" or form == "unread" then return false end', 'if form == "unfinished" then return false end' },
    { name = "a torn temporary file taken for the store", 'if text ~= nil and string.match(text,', 'if text ~= nil or string.match("",' },
    { name = "a part of a file taken for the whole", 'if not string.match(content, TRAILER) and (listedSize(path) or 0) > #content then return nil end', '' },
    { name = "a save lost with its close taken for written", 'if wrote and type(fstat) == "function" and listedSize(target) ~= #body then', 'if false then' },
    { name = "a save over the only copy where it does not open", 'if form == "unread" or (form == "unfinished" and', 'if (form == "unfinished" and' },
    { name = "a former file given up after one refusal", '    src = readWhole(iniPath)\n    if src == nil then\n', '    if src == nil then\n' },
    { name = "a save over the only copy", 'if atomic and not fileExists(path) and not hasContent(path) then', 'if false then' },
    { name = "a former file the card does not give taken for empty", 'if src == nil and hasContent(iniPath) then return false end', '' },
    { name = "a former file not given said to be missing", '    if src == nil then\n      info.unread = true\n', '    if src == nil then\n' },
    { name = "a former file kept in mind as missing from a look the card did not answer", 'if cardAnswers() then self.legacyGone[iniPath] = true end', 'self.legacyGone[iniPath] = true' },
    { name = "a store said to be missing by a card that does not answer", 'if form == "unread" or migrationAllowed and not (merged or cardAnswers()) then', 'if form == "unread" then' },
    { name = "a store not given said to be missing", 'if form == "unread" or migrationAllowed and not (merged or cardAnswers()) then', 'if migrationAllowed and not (merged or cardAnswers()) then' },
    { name = "one short read taken for a cut off file", 'for n = 1, 2 do\n    text', 'for n = 1, 1 do\n    text' },
    { name = "a store not recognised by the migration", 'if form == "store" then\n    if fileExists', 'if false then\n    if fileExists' },
  }
  run()
  if failures > 0 then print("FAIL self-test: " .. failures .. " checks fail without a change") os.exit(1) end
  local bad = 0
  for _, m in ipairs(MUTATIONS) do
    mutation, failures, checks = m, 0, 0
    local ok, err = pcall(run)
    print(string.format("self-test %s: %d of %d checks fail%s", m.name, failures, checks, ok and "" or (" (raised: " .. tostring(err) .. ")")))
    if failures == 0 or not m.handedOut then bad = bad + 1 end
  end
  Stubs.releaseCard()
  if bad > 0 then print("FAIL self-test: " .. bad .. " change(s) not caught") end
  os.exit(bad > 0 and 1 or 0)
end

run()

Stubs.releaseCard()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
