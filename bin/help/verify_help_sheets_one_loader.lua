-- The help sheets take what they share (app/pages/settings/common.lua, lib/api_version.lua) through rfsuite.require. All sheets
-- in ONE Lua state, as a pilot opens them one after the other, in German and English, on two versions of the flight controller:
--   1. each sheet shows what it shows when it is the only one ever opened, so nothing of one sheet stays in the next;
--   2. each shared file runs once for all of them;
--   3. common.lua or api_version.lua stopped once at the radio's instruction limit, at its first, its middle or its last
--      instruction, changes no sheet, whichever is opened first;
--   4. common.lua that cannot be read: every sheet still opens with a title or a text, and the console names the file.
--   lua5.3 bin/help/verify_help_sheets_one_loader.lua
local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local atStart = {}
for name in pairs(_G) do atStart[name] = true end
local realPrint, printed = print, {}
local COMMON, VERSION = "app/pages/settings/common.lua", "lib/api_version.lua"

local function sources()
  local list = {}
  for _, command in ipairs({ 'git ls-files --cached --others --exclude-standard "src/rfsuite/app/pages/*help.lua"',
    "find src/rfsuite/app/pages -name help.lua" }) do
    local pipe = io.popen(command)
    if pipe then
      for path in pipe:lines() do list[#list + 1] = path end
      pipe:close()
    end
    if #list > 0 then break end
  end
  return list
end

-- The sheets this is about: those that ask for common.lua.
local sheets, users = {}, 0
for _, path in ipairs(sources()) do
  local file = assert(io.open(path, "rb"))
  local text = file:read("a")
  file:close()
  if string.find(text, COMMON, 1, true) then sheets[#sheets + 1] = path end
  if string.find(text, VERSION, 1, true) then users = users + 1 end
end
table.sort(sheets)
if #sheets == 0 then
  print("help sheets: did not run, no sheet found (git or find lists them)")
  os.exit(2)
end

-- `refused`: a file the card cannot read. `runs` counts how often a shared file was run.
local runs
local function freshState(refused)
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  Stubs.reset()
  _G.rfsuite = nil
  printed = {}
  _G.print = function(line) printed[#printed + 1] = tostring(line) end
  runs = {}
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    for _, file in ipairs({ COMMON, VERSION }) do
      if string.sub(path, -#file) == file then
        if file == refused then return nil, "not enough memory" end
        local chunk = assert(load(path, mode))
        return function(...) runs[file] = (runs[file] or 0) + 1; return chunk(...) end
      end
    end
    return load(path, mode)
  end
  assert(loadScript("/SCRIPTS/RFSUITE/core/lib/require.lua"))()
end

-- `fn` with the radio's one stop at the `at`-th instruction of the file's own chunk; how many it has, and whether it was stopped.
local function stoppedIn(file, at, fn)
  local spent, hit = 0, false
  debug.sethook(function()
    local info = debug.getinfo(2, "S")
    if hit or info.what ~= "main" or string.sub(info.source, -#file) ~= file then return end
    spent = spent + 1
    if spent == at then hit = true; error("CPU limit", 0) end
  end, "", 1)
  local shown = fn()
  debug.sethook()
  return shown, spent, hit
end

local LANGUAGES = {}
for _, language in ipairs({ "en", "de" }) do
  local texts = assert(loadfile("src/rfsuite/i18n/" .. language .. ".lua"))()
  LANGUAGES[#LANGUAGES + 1] = { name = language, t = function(key)
    local at = texts
    for part in string.gmatch(key, "[^.]+") do at = type(at) == "table" and at[part] or nil end
    return type(at) == "string" and at or key
  end }
end

local function open(path, language, version)
  _G.rfsuite.session = { apiVersion = version, fblConnected = true, isConnected = true }
  local ok, sheet = pcall(function() return assert(loadfile(path))()({ i18n = language, preferences = {} }) end)
  if not ok or type(sheet) ~= "table" or (sheet.title == nil and sheet.message == nil) then return "RAISED " .. tostring(sheet) end
  return tostring(sheet.title) .. "\n" .. tostring(sheet.message)
end

local function each(fn)
  for _, version in ipairs({ "12.09", "12.10", "12.09" }) do
    for _, language in ipairs(LANGUAGES) do
      for _, path in ipairs(sheets) do fn(path, language, version, language.name .. " " .. version .. " " .. path) end
    end
  end
end

local alone, languagesDiffer = {}, false
each(function(path, language, version, id)
  if alone[id] == nil then
    freshState()
    alone[id] = open(path, language, version)
    check(not string.find(alone[id], "RAISED", 1, true), id .. ": opens", alone[id])
  end
end)
for _, path in ipairs(sheets) do
  if alone["en 12.09 " .. path] ~= alone["de 12.09 " .. path] then languagesDiffer = true end
end
check(languagesDiffer, "the language makes a difference (control)")

freshState()
local wrong, first = 0, nil
each(function(path, language, version, id)
  if open(path, language, version) ~= alone[id] then wrong = wrong + 1; first = first or id end
end)
check(wrong == 0, "one after the other in one state, every sheet shows what it shows alone", wrong .. " differ, first " .. tostring(first))
check(runs[COMMON] == 1, COMMON .. " ran once for all sheets", runs[COMMON])
check(users == 0 or runs[VERSION] == 1, VERSION .. " ran once for the sheets that ask for it", runs[VERSION])

for _, file in ipairs(users > 0 and { COMMON, VERSION } or { COMMON }) do
  -- Each sheet as the first one opened, since the radio stops a call once.
  local length = 0
  each(function(path, language, version)
    freshState()
    local _, spent = stoppedIn(file, nil, function() return open(path, language, version) end)
    if spent > length then length = spent end
  end)
  check(length > 3, file .. " is long enough to be stopped at three places (control)", length)
  for _, at in ipairs({ 1, length // 2, length }) do
    local hits = 0
    wrong, first = 0, nil
    each(function(path, language, version, id)
      freshState()
      local shown, _, hit = stoppedIn(file, at, function() return open(path, language, version) end)
      if hit then hits = hits + 1 end
      if shown ~= alone[id] then wrong = wrong + 1; first = first or id end
    end)
    check(hits > 0, file .. " was stopped at instruction " .. at .. " (control)", hits)
    check(wrong == 0, file .. " stopped at instruction " .. at .. ": every sheet is the same",
      wrong .. " differ, first " .. tostring(first))
  end
end

freshState(COMMON)
local opened = 0
each(function(path, language, version)
  if not string.find(open(path, language, version), "RAISED", 1, true) then opened = opened + 1 end
end)
check(opened == #sheets * 6, "without common.lua every sheet still opens", opened)
check(printed[1] ~= nil and string.find(printed[1], COMMON, 1, true) ~= nil, "and the console names the file", printed[1])

_G.print = realPrint
print(string.format("help sheets: %d sheets, %d checks, %d failures", #sheets, checks, failures))
os.exit(failures == 0 and 0 or 1)
