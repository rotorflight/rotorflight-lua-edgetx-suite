-- A settings file with only its changed lines written anew. What comes out is, to the byte, what lib/config_store.lua would
-- write whole (Store:serialize), for a small part of the instructions: the searching is done by the string library.
--
-- It reads nothing but that writer's own form. Anything else -- a value or a comment put in by hand, a key twice, other line
-- ends -- answers nil, and the caller writes the file whole.
--
-- What makes the search safe: "%q" writes a line break inside a string as a backslash and the break. So a line that ends in
-- "{", "}," or a value's "," is never the inside of a string, and a line that begins behind a backslash always is.
local M = {}

local BACKSLASH = 92

local function same(a, b)
  if type(a) == "number" and type(b) == "number" then return a + 0.0 == b + 0.0 end
  return a == b
end

-- Where the line of this key begins (its line break) and its value.
local function lineOf(block, token)
  local head, from = "\n    " .. token .. " = ", 1
  while true do
    local at, last = string.find(block, head, from, true)
    if not at then return nil end
    if string.byte(block, at - 1) ~= BACKSLASH then return at, last + 1 end
    from = last
  end
end

-- The order of the keys in a section: declared ones, optional ones, and those built at runtime, each by name.
local function rank(spec, key)
  if spec.keys and spec.keys[key] ~= nil then return "1" .. key end
  for _, optional in ipairs(spec.optional or {}) do
    if key == optional then return "2" .. key end
  end
  return "3" .. key
end

-- New lines, each at its place. Every line of the section is looked at once, however many are new.
local function insert(block, spec, new)
  table.sort(new, function(a, b) return a.rank < b.rank end)
  local out, from, n = {}, 1, 1
  for at, line in string.gmatch(block, "()\n    ([^\n]+)") do
    if string.byte(block, at - 1) ~= BACKSLASH then
      local key = string.match(line, "^([%a_][%w_]*) = ") or string.match(line, '^%["([^"\\]*)"%] = ')
      if not key then return nil end
      local place = rank(spec, key)
      while new[n] and new[n].rank < place do
        out[#out + 1] = string.sub(block, from, at - 1)
        out[#out + 1] = new[n].line
        from, n = at, n + 1
      end
      if not new[n] then break end
    end
  end
  out[#out + 1] = string.sub(block, from, -2)
  for i = n, #new do out[#out + 1] = new[i].line end
  return table.concat(out) .. "\n"
end

-- One section with its changes. `block` runs from the line break behind its "{" to the one in front of its "}".
local function editSection(Store, block, spec, changes, values)
  local new = {}
  for _, change in ipairs(changes) do
    local token, value = Store.keyToken(change.key), Store.literal(values[change.key])
    local at, from = lineOf(block, token)
    if (at ~= nil) ~= (change.value ~= nil) then return nil end
    if at then
      local last = string.find(block, ",\n", from, true)
      if not last or string.sub(block, from, last - 1) ~= Store.literal(change.value) then return nil end
      block = string.sub(block, 1, value and from - 1 or at - 1) .. (value and value .. "," or "") .. string.sub(block, last + 1)
    elseif value then
      new[#new + 1] = { rank = rank(spec, change.key), line = "\n    " .. token .. " = " .. value .. "," }
    end
  end
  if new[1] then return insert(block, spec, new) end
  return block
end

-- Where a section that is not in the file goes: in front of the next one by name, or of the end.
local function placeOf(Store, schema, text, name)
  local names = {}
  for other in pairs(schema) do
    if other > name then names[#names + 1] = other end
  end
  table.sort(names)
  for _, other in ipairs(names) do
    local at = string.find(text, "\n  " .. Store.keyToken(other) .. " = {\n", 1, true)
    if at then return at end
  end
  return (string.find(text, "\n}\n-- generation ", 1, true))
end

--- The text of the file with these changes, or nil. `text`: the file as it was read. `changes`: { section, key, value } with the
--- value the file holds, nil for none. `values`: the settings as they are to be, by section.
function M.edit(Store, store, text, changes, values)
  local before = text
  if string.find(text, "\r", 1, true) then return nil end
  local sections = {}
  for _, change in ipairs(changes) do
    local list = sections[change.section]
    if not list then
      list = {}
      sections[change.section] = list
    end
    list[#list + 1] = change
  end
  for name, list in pairs(sections) do
    local head = "\n  " .. Store.keyToken(name) .. " = {"
    local at = string.find(text, head .. "\n", 1, true)
    local first = at and at + #head
    local last = first and string.find(text, "\n  },\n", first, true)
    if at and not last then return nil end
    if not at then
      -- Not found is not absent: a section that holds more than what is new stands there in another form.
      local held = 0
      for _ in pairs(values[name]) do held = held + 1 end
      for _, change in ipairs(list) do
        if values[name][change.key] ~= nil then held = held - 1 end
      end
      if held > 0 then return nil end
    end
    local block = editSection(Store, at and string.sub(text, first, last) or "\n", store.schema[name], list, values[name])
    if not block then return nil end
    if not at then
      at = placeOf(Store, store.schema, text, name)
      if not at then return nil end
      last = at - 5
    end
    -- The store writes no empty section.
    if block == "\n" then head, block = "", "" else block = block .. "  }," end
    text = string.sub(text, 1, at - 1) .. head .. block .. string.sub(text, last + 5)
  end
  local at = string.find(text, "\n%-%- generation %d+[^\n]*\n$")
  if not at then return nil end
  local body = string.sub(text, 1, at)
  text = body .. store:nextGeneration()
  -- A value shorter by what the last line grew: a reader that goes by the size would see no change.
  if #text == #before then text = body .. store:nextGeneration() end
  -- The proof of all of the above is what the radio will read.
  local chunk = load(text, "=lines", "t", {})
  local ok, result = pcall(chunk or error)
  if not ok or type(result) ~= "table" then return nil end
  for _, change in ipairs(changes) do
    local section = result[change.section] or {}
    if type(section) ~= "table" or not same(section[change.key], values[change.section][change.key]) then return nil end
  end
  return text
end

return M
