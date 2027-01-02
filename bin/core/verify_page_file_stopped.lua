-- The page registry (app/pages/init.lua) runs a page's own file. In the tool opened from the dashboard the radio's instruction
-- limit can stop it: the error is raised once in a widget call, the innermost pcall takes it, and the rest of the call runs on
-- without a limit. Before, the page was then taken for one that cannot be loaded, until the pilot had left it.
--   1. every page of the registry, stopped at instructions spread over its own file: the page is there in that same call, with the
--      names, values and functions it has undisturbed (what the functions do is not run);
--   2. a page that shares its code with others (AM32), stopped at every instruction that opening it runs in the registry and in the
--      page files: stopped in its file or in one that this loads, it is there in that same call, else in it or in the next one;
--   3. a page file that is missing, does not compile or raises is a failure screen with the reason, as before, and is run once; one
--      that is stopped each time is run twice and no more;
--   4. the next visit after a failure reads the card again, as before.
--   lua5.3 bin/core/verify_page_file_stopped.lua
local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
  end
end

local PAGES = "/SCRIPTS/RFSUITE/core/app/pages/"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local atStart = {}
for name in pairs(_G) do atStart[name] = true end
local realPrint = print

-- A fresh Lua state with the registry. `files`: what the card holds in place of a page's file, false for nothing at all.
local reads
local function registry(files)
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  Stubs.reset()
  _G.rfsuite = nil
  _G.print = function() end
  reads = {}
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    reads[path] = (reads[path] or 0) + 1
    local source = files and files[path]
    if source == nil then return load(path, mode) end
    if source == false then return nil, "no such file" end
    return _G.load(source, "@" .. path)
  end
  assert(loadScript("/SCRIPTS/RFSUITE/core/lib/require.lua"))()
  return _G.rfsuite.require("app/pages/init.lua")
end

-- One widget call: `fn` with the one stop at the `at`-th instruction that `counts` says yes to.
local function call(at, counts, fn)
  local spent, hit = 0, false
  debug.sethook(function()
    if hit or not counts(debug.getinfo(2, "S")) then return end
    spent = spent + 1
    if spent == at then hit = true; error("CPU limit", 0) end
  end, "", 1)
  local ok, result = pcall(fn)
  debug.sethook()
  return hit, ok, result, spent
end

-- What a page module has: its names and values, a function by the place it is written at, tables to the fourth level.
local function shape(value, depth)
  depth = depth or 0
  if type(value) == "function" then
    local info = debug.getinfo(value, "S")
    return info.source .. ":" .. info.linedefined
  end
  if type(value) ~= "table" then return type(value) .. ":" .. tostring(value) end
  if depth == 4 then return "table" end
  local names = {}
  for name, part in pairs(value) do names[#names + 1] = tostring(name) .. "=" .. shape(part, depth + 1) end
  table.sort(names)
  return "{" .. table.concat(names, " ") .. "}"
end
local function ends(info, path) return string.sub(info.source, -#path) == path end

-- 1.
do
  local menus = {}
  for menuId in pairs(registry().pagePathByMenuId) do menus[#menus + 1] = menuId end
  table.sort(menus)
  local seen, files, stops, wrong, first = {}, 0, 0, 0, nil
  for number, menuId in ipairs(menus) do
    local path = registry().pagePathByMenuId[menuId]
    -- An entry can name a page that has no file: it gives a menu its icon.
    local file = not seen[path] and io.open("src/rfsuite/app/pages/" .. path, "rb")
    if file then
      file:close()
      seen[path] = true
      local function own(info) return info.what == "main" and ends(info, "app/pages/" .. path) end
      local Registry = registry()
      local _, ok, whole, cost = call(nil, own, function() return Registry.get(menuId) end)
      check(ok and type(whole) == "table" and cost > 0, path .. ": undisturbed, the page is there (control)", tostring(whole))
      files = files + 1
      local stride = math.max(1, cost // 12)
      for at = 1 + number % stride, cost, stride do
        Registry = registry()
        local hit, went, page = call(at, own, function() return Registry.get(menuId) end)
        if hit then
          stops = stops + 1
          if not went or shape(page) ~= shape(whole) or Registry.get(menuId) ~= page then
            wrong = wrong + 1
            first = first or (path .. " at " .. at .. ": " .. shape(page))
          end
        end
      end
    end
  end
  check(files > 50 and stops > 5 * files, "every page's file was stopped at several points (control)", files .. " files, " .. stops .. " stops")
  check(wrong == 0, "a page whose file is stopped is there whole in that same call", wrong .. " of " .. stops .. ", first " .. tostring(first))
end

-- 2.
do
  local menuId
  for id, path in pairs(registry().pagePathByMenuId) do if string.find(path, "escmfg/am32/page.lua", 1, true) then menuId = id end end
  local inRegistry
  local function counted(info)
    inRegistry = ends(info, "app/pages/init.lua")
    return string.find(info.source, "app/pages/", 1, true) ~= nil
  end
  local Registry = registry()
  local _, _, whole, cost = call(nil, counted, function() return Registry.get(menuId) end)
  local stops, sameCall, wrong, first = 0, 0, 0, nil
  for at = 1, cost do
    Registry = registry()
    local hit, went, page = call(at, counted, function() return Registry.get(menuId) end)
    if hit then
      local inFile = not inRegistry
      stops = stops + 1
      if went then sameCall = sameCall + 1 else page = Registry.get(menuId) end
      if inFile and not went or shape(page) ~= shape(whole) or Registry.get(menuId) ~= page then
        wrong = wrong + 1
        first = first or (at .. ": " .. shape(page))
      end
    end
  end
  check(stops == cost and sameCall > 0 and sameCall < stops, "stopped at every instruction, in the file and around it (control)",
    sameCall .. " of " .. stops)
  check(wrong == 0, "wherever the call is stopped, the page is whole in it or in the next one", wrong .. " of " .. stops .. ", first at " .. tostring(first))
end

-- 3. and 4.
do
  local menuId, path
  for id, file in pairs(registry().pagePathByMenuId) do if string.find(file, "escmfg/am32/page.lua", 1, true) then menuId, path = id, PAGES .. file end end
  local function broken(what, source, reason, runs)
    local files = { [path] = source }
    local Registry = registry(files)
    local page = Registry.get(menuId)
    local ok, err = pcall(type(page) == "table" and page.build or error, {})
    check(not ok and string.find(tostring(err), reason, 1, true) ~= nil, what .. ": a failure screen with the reason", tostring(err))
    check((_G.RUNS or 0) == runs, what .. ": run " .. runs .. " time(s)", _G.RUNS)
    Registry.get(menuId)
    check(reads[path] == 1, what .. ": not read again during the visit", reads[path])
    files[path] = "return { wakeup = function() end }"
    Registry.release(menuId)
    page = Registry.get(menuId)
    check(type(page) == "table" and type(page.wakeup) == "function", what .. ": the next visit reads the card again")
  end
  broken("a page file that is missing", false, "no such file", 0)
  broken("a page file that does not compile", "return {", "expected", 0)
  broken("a page file that raises", 'RUNS = (RUNS or 0) + 1; error("a fault", 0)', "a fault", 1)
  broken("a page file that is stopped each time", 'RUNS = (RUNS or 0) + 1; error("CPU limit", 0)', "CPU limit", 2)
end

_G.print = realPrint
print(string.format("page file stopped: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
