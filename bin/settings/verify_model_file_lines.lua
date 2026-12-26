-- The writer of single lines (lib/settings_core/model_file_lines.lua) against the one that writes the file whole
-- (lib/config_store.lua, Store:serialize): byte for byte the same file, for values, keys and sections that could mislead a
-- search; a file put in by hand is changed rightly or left to the other writer; and a save broken off anywhere, by the
-- instruction limit or by the card, leaves the old settings or the new ones and never a part. Offline, from the repository root:
--   lua5.3 bin/settings/verify_model_file_lines.lua
local _ENV = assert(loadfile("bin/settings/model_changes_world.lua"))("model file lines")
local MP, CS, path = newWorld()
local SCHEMA = MP.MODEL_SCHEMA
local Lines = _G.rfsuite.require("lib/settings_core/model_file_lines.lua")

local seed = 1
local function random(n)
  seed = (seed * 1103515245 + 12345) % 2147483648
  return seed // 65536 % n + 1
end
local function pick(list) return list[random(#list)] end

local SECTIONS = {}
for name in pairs(SCHEMA) do SECTIONS[#SECTIONS + 1] = name end
table.sort(SECTIONS)
-- One key begins another, keys that are no names, keys that mean something to a pattern or to Lua.
local KEYS = { "x_1", "x_10", "x_100", "x", "cfg_a-b_c", "cfg_a.b_c", "cfg_%1", "end", "a b", "a = b", "= {", "},", "return", "Z", "_z", "name", "overrides" }
local AWKWARD = { 'say "x"', "back\\slash", "two\nlines" }
local VALUES = { 0, 1, -1, 19, 19.0, 19.5, 0.1, 1e15, true, false, "", "%1", "%", "%%d", '"', "\\", "a,", "a,\n", "\n", "\r\n", "\0x",
  "  },", "\n  },\n", "\n  battery = {\n", "\n    x_1 = 5,\n", "x\n    x_1 = 5,\n  },\n}\n-- generation 9 .\n", "}\n-- generation 9", "-- generation 9 .........", "true", "[[", "--[[" }

local function settings()
  local values = {}
  for _, name in ipairs(SECTIONS) do
    local spec, section = SCHEMA[name], {}
    for key, default in pairs(spec.keys or {}) do section[key] = default end
    if spec.open then
      for _ = 1, random(3) == 1 and 0 or random(8) do section[pick(KEYS)] = pick(VALUES) end
      if random(12) == 1 then section[pick(AWKWARD)] = pick(VALUES) end
    elseif spec.optional and random(2) == 1 then section[spec.optional[1]] = pick(VALUES) end
    values[name] = section
  end
  return values
end
local function equal(a, b) return a == b and math.type(a) == math.type(b) end
local function without(text) return (string.gsub(text, "%-%- generation %d+[^\n]*\n$", "")) end
local function newStore(generation)
  local store = CS.new({ name = "model preferences", schema = SCHEMA })
  store.generation = generation
  return store
end

do -- The same bytes as the whole file.
  local rounds, same, whole, differ, size, kinds = 0, 0, 0, nil, 0, { set = 0, new = 0, gone = 0, section = 0, emptied = 0 }
  for _ = 1, 6000 do
    local values, generation = settings(), random(32)
    local text = newStore(generation - 1):serialize(values)
    local changes, seen, awkward = {}, {}, false
    for _ = 1, random(4) do
      local name = pick(SECTIONS)
      local spec, section = SCHEMA[name], values[name]
      local key = spec.open and pick(KEYS) or spec.optional and spec.optional[1] or next(spec.keys)
      local declared = spec.keys and spec.keys[key] ~= nil
      local value
      if declared then value = type(spec.keys[key]) == "number" and random(99) or "text " .. random(99)
      elseif random(3) > 1 then value = pick(VALUES) end
      if not seen[name .. "." .. key] and not equal(section[key], value) then
        seen[name .. "." .. key] = true
        local kind = section[key] == nil and (next(section) == nil and "section" or "new") or value == nil and "gone" or "set"
        changes[#changes + 1] = { section = name, key = key, value = section[key] }
        section[key] = value
        if kind == "gone" and next(section) == nil then kind = "emptied" end
        kinds[kind] = kinds[kind] + 1
        for odd in pairs(section) do awkward = awkward or string.find(odd, '["\\\n]') ~= nil end
      end
    end
    if changes[1] then
      rounds = rounds + 1
      local store = newStore(generation)
      local body = Lines.edit(CS, store, text, changes, values)
      if not body then
        whole = whole + 1
        if not awkward then differ = differ or "left to the other writer\n" .. text end
      elseif without(body) == without(newStore(0):serialize(values)) then
        same = same + 1
        if #body == #text or store.generation == generation then size = size + 1 end
        if string.match(body, "\n%-%- generation (%d+) %.*\n$") ~= tostring(store.generation) then size = size + 1 end
      else differ = differ or text .. "\nbecame\n" .. body end
    end
  end
  local all = kinds.set > 500 and kinds.new > 500 and kinds.gone > 500 and kinds.section > 50 and kinds.emptied > 50
  check(rounds > 4000 and all, "values changed, new, gone, first and last ones of a section were all tried (control)")
  check(differ == nil, "the same bytes as the file written whole" .. (differ and ":\n" .. differ or ""))
  check(same > 4000 and whole > 0, "only a key that needs quoting is left to the other writer: " .. same .. " and " .. whole)
  check(size == 0, "the size of the file differs after every save, and the last line counts on: " .. size)
end

do -- Files put in by hand: the change and nothing else, or no answer.
  local END = "-- generation 3 ..\n"
  local HAND = {
    { "as the store writes it", 'return {\n  battery = {\n    a = 1,\n    b = 2,\n  },\n}\n' .. END, true },
    { "a comment behind the value", 'return {\n  battery = {\n    a = 1, -- mine\n    b = 2,\n  },\n}\n' .. END },
    { "a comment before the comma", 'return {\n  battery = {\n    a = 1 --[[ mine ]],\n    b = 2,\n  },\n}\n' .. END },
    { "a section on one line", 'return {\n  battery = { a = 1, b = 2 },\n}\n' .. END },
    { "two keys on a line", 'return {\n  battery = {\n    a = 1, b = 2,\n  },\n}\n' .. END },
    { "a key twice", 'return {\n  battery = {\n    a = 1,\n    b = 2,\n    a = 1,\n  },\n}\n' .. END },
    { "a section twice", 'return {\n  battery = {\n    a = 1,\n  },\n  battery = {\n    a = 1,\n    b = 2,\n  },\n}\n' .. END },
    { "another way to write the number", 'return {\n  battery = {\n    a = 0x1,\n    b = 2,\n  },\n}\n' .. END },
    { "other line ends", 'return {\r\n  battery = {\r\n    a = 1,\r\n    b = 2,\r\n  },\r\n}\r\n-- generation 3 ..\r\n' },
    { "no line break at the end", 'return {\n  battery = {\n    a = 1,\n    b = 2,\n  },\n}\n-- generation 3 ..' },
    { "no last line", 'return {\n  battery = {\n    a = 1,\n    b = 2,\n  },\n}\n' },
    { "the old lines inside a long comment", 'return {\n--[' .. '[\n  battery = {\n    a = 1,\n  },\n]]\n  battery = {\n    a = 1,\n    b = 2,\n  },\n}\n' .. END },
    { "the old lines inside a long string", 'return {\n  audio_events = {\n    z = [' .. '[\n  battery = {\n    a = 1,\n  },\n]],\n  },\n  battery = {\n    a = 1,\n    b = 2,\n  },\n}\n' .. END },
    { "a section nobody declares", 'return {\n  battery = {\n    a = 1,\n    b = 2,\n  },\n  other = {\n    c = 3,\n  },\n}\n' .. END, true },
  }
  for _, file in ipairs(HAND) do
    for _, case in ipairs({ { "a", 1, 7 }, { "a", 1, nil }, { "aa", nil, 7 } }) do
      local values = load(file[2])()
      values.battery[case[1]] = case[3]
      local body = Lines.edit(CS, newStore(3), file[2], { { section = "battery", key = case[1], value = case[2] } }, values)
      local good = body == nil and not file[3]
      if body then
        local now = load(body)()
        good = true
        for name, section in pairs(values) do
          for key, value in pairs(section) do good = good and now[name] ~= nil and equal(now[name][key], value) end
          for key, value in pairs(now[name] or {}) do good = good and equal(section[key], value) end
        end
      end
      check(good, file[1] .. ", " .. case[1] .. " to " .. tostring(case[3]) .. (body and ":\n" .. body or ""))
    end
  end
end

-- From here on through the save itself, with a file longer than three large themes make it.
local function long(count)
  collectgarbage() -- a file that a stopped save has left open cannot be removed everywhere
  local _, _, file, _, baseline, independent = newWorld()
  for i = 1, count do baseline.dashboard["cfg_system_urban_setting_" .. i] = i * 10 end
  assert(MP.saveByMcuId(A, baseline))
  local fresh = MP.loadByMcuId(A, true)
  _G.rfsuite.session.modelPreferences = fresh
  return file, fresh, independent
end
local CHANGES = function() return { { section = "battery", key = "pack", op = "set", value = 4711 }, { section = "battery", key = "alarm", op = "set", value = 30 } } end
MP = nil
local realNewWorld = newWorld
newWorld = function()
  local a, b, c, d, e, f = realNewWorld()
  MP, CS = a, b
  return a, b, c, d, e, f
end

do -- What it costs, and that this file is the one the other writer would have made.
  local file, fresh, independent = long(400)
  local writer, count = modelChanges(), 0
  local changes = CHANGES()
  debug.sethook(function()
    if string.find(debug.getinfo(2, "S").source, "src/rfsuite/", 1, true) then count = count + 1 end
  end, "", 1)
  local ok = writer.applyChanges(A, fresh, changes, "connected", file)
  debug.sethook()
  local after, store = independent(file)
  check(ok == true and after.battery.pack == 4711 and after.battery.alarm == 30 and after.battery.source == "old", "a long file is changed")
  check(without(bytes(file)) == without(store:serialize(after)), "and is what the store writes")
  check(count < 9000, "416 lines are changed for less than half of what one pass may cost: " .. count)
end

-- Old or new, whole: what the next start reads from the card.
local function reads(file, independent)
  local form = CS.whichFile(file)
  if form ~= "store" and form ~= "unfinished" then return "nothing: " .. tostring(form) end
  local store = CS.new({ name = "model preferences", schema = MP.MODEL_SCHEMA })
  local prefs, info = store:load(file)
  if not info.found or info.error or info.unread then return "unread" end
  for i = 1, 183 do if prefs.dashboard["cfg_system_urban_setting_" .. i] ~= i * 10 then return "a part" end end
  if prefs.battery.source ~= "old" or prefs.craft.name ~= "Alpha" then return "a part" end
  if prefs.battery.pack == 4000 and prefs.battery.alarm == nil then return "old" end
  if prefs.battery.pack == 4711 and prefs.battery.alarm == 30 then return "new" end
  return "a mixture"
end

do -- Stopped by the instruction limit: at every instruction from the first touch of the card to the last, and before them in steps.
  local first, last
  local function save(at)
    local file, fresh = long(183)
    local writer, count = modelChanges(), 0
    local changes = CHANGES()
    local open, move = io.open, rename
    if not at then
      io.open = function(name, mode)
        if mode == "w" then first = first or count end
        return open(name, mode)
      end
      rename = function(...)
        last = last or count
        return move(...)
      end
    end
    debug.sethook(function()
      if string.find(debug.getinfo(2, "S").source, "src/rfsuite/", 1, true) then
        count = count + 1
        if at and count >= at then error("CPU limit", 0) end
      end
    end, "", 1)
    pcall(writer.applyChanges, A, fresh, changes, "connected", file)
    debug.sethook()
    io.open, rename = open, move
    return reads(file), count
  end
  local whole, count = save()
  check(whole == "new", "the save goes through (control): " .. whole)
  local seen, bad = { old = 0, new = 0 }, nil
  check(first and last and last - first > 30 and last < count, "the save touches the card between (control): " .. tostring(first) .. " and " .. tostring(last))
  local stops = {}
  for at = 1, count, 211 do stops[#stops + 1] = at end
  for at = first - 5, last + 15 do stops[#stops + 1] = at end
  for _, at in ipairs(stops) do
    local got = save(at)
    if seen[got] then seen[got] = seen[got] + 1 else bad = bad or got .. " at " .. at end
  end
  check(seen.old > 10 and seen.new > 5, "stopped before and behind the write (control): " .. seen.old .. " old, " .. seen.new .. " new")
  check(bad == nil, "a stopped save leaves the old settings or the new ones: " .. tostring(bad))
end

do -- Broken off by the card: at every operation of the save, refused, or the power gone behind half of it.
  local operations = {}
  local function save(at, how)
    local file, fresh = long(183)
    local writer, count, off = modelChanges(), 0, false
    local real = { open = io.open, write = io.write, close = io.close, del = del, rename = rename }
    local function step(name, act, half)
      return function(...)
        if off then error("power gone", 0) end
        count = count + 1
        if not at then operations[#operations + 1] = name end
        if count ~= at then return act(...) end
        if how == "refused" then return name == "del" and 1 or name == "rename" and 1 or nil, "refused" end
        off = true
        if half then half(...) end
        error("power gone", 0)
      end
    end
    local open = real.open
    io.open = function(name, mode)
      if mode ~= "w" then return open(name, mode) end
      return step("open", open)(name, mode)
    end
    io.write = step("write", real.write, function(f, body) real.write(f, string.sub(body, 1, #body // 2)) real.close(f) end)
    del, rename = step("del", real.del), step("rename", real.rename)
    pcall(writer.applyChanges, A, fresh, CHANGES(), "connected", file)
    io.open, io.write, del, rename = real.open, real.write, real.del, real.rename
    return reads(file)
  end
  local whole = save()
  local list = table.concat(operations, " ")
  check(whole == "new" and string.find(list, "^open write del rename") ~= nil, "what the save does on the card (control): " .. whole .. ", " .. list)
  -- Behind the rename the file is the new one; what follows tells the dashboard.
  for at = 1, 4 do
    for _, how in ipairs({ "refused", "power" }) do
      local got = save(at, how)
      check(got == (operations[at] == "rename" and "new" or "old"),
        operations[at] .. " " .. how .. ": " .. got)
    end
  end
end

finish()
