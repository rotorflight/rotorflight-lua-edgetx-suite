-- For the tests of a group of pages: the files a page loads are stopped by the radio's instruction limit, one stop a call, and the page has
-- to answer all the same in that very call. Before the pages asked the module loader (lib/require.lua), such a file was taken for a
-- missing one, or the stop ended the call.
--   local check = assert(loadfile("bin/core/page_load_stops.lua"))()
--   check({ { file = "app/pages/logs/page.lua" }, ... })   prints the sum and ends the process
-- A page:
--   file   below src/rfsuite
--   arg    what its file is handed
--   ask    function(module, find): the calls that make the page load its modules; answers what shows that it has them. `find(name)` is a
--          local of the page's file, so that a load deep in a visit is reached without the visit. A load that the answer does not show is
--          not covered. Without `ask`: what getHeaderActions answers.
--   with   another file of the group whose loads count as the page's
--   stops  about how many are tried (default 150), each at another instruction of those loads
--   own    how many lines of it name loadScript for a reason of their own (default 0); looked at as well
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local CORE = "/SCRIPTS/RFSUITE/core/"
local atStart = {}
for name in pairs(_G) do atStart[name] = true end
local say = print

return function(pages)
  local checks, failures = 0, 0
  local function check(ok, label, detail)
    checks = checks + 1
    if not ok then
      failures = failures + 1
      say("FAIL " .. label .. (detail ~= nil and ": " .. tostring(detail) or ""))
    end
  end

  local function freshState()
    for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
    Stubs.install(".")
    Stubs.installTool()
    Stubs.reset()
    _G.rfsuite = nil
    _G.print = function() end
    assert(loadScript(CORE .. "lib/require.lua"))()
    _G.rfsuite.session = { apiVersion = "12.10", fblConnected = true, isConnected = true }
    _G.rfsuite.preferences = { general = {}, developer = {}, dashboard = {}, events = {} }
  end

  -- What a page answers, as text: functions by name alone, as each load makes new ones.
  local function text(value, depth)
    if type(value) ~= "table" then return type(value) == "function" and "function" or tostring(value) end
    if depth > 3 then return "{}" end
    local parts = {}
    for key, item in pairs(value) do parts[#parts + 1] = tostring(key) .. "=" .. text(item, depth + 1) end
    table.sort(parts)
    return "{" .. table.concat(parts, " ") .. "}"
  end

  -- A local of the page's file, through the functions the module hands out.
  local function finder(module)
    local function search(fn, name, seen)
      if seen[fn] then return nil end
      seen[fn] = true
      local nested = {}
      for i = 1, 255 do
        local found, value = debug.getupvalue(fn, i)
        if not found then break end
        if found == name and value ~= nil then return value end
        if type(value) == "function" then nested[#nested + 1] = value end
      end
      for i = 1, #nested do
        local value = search(nested[i], name, seen)
        if value ~= nil then return value end
      end
    end
    return function(name)
      local seen = {}
      for _, fn in pairs(module) do
        local value = type(fn) == "function" and search(fn, name, seen) or nil
        if value ~= nil then return value end
      end
    end
  end

  -- Whether a file that the page asked for is being loaded just now, or one that this file loads for itself. A stop in a function that the
  -- page calls, in the page's own lines or in the loader's is the host's matter: it builds the page again.
  local function loading(page)
    local whole = false
    for level = 3, 200 do
      local info = debug.getinfo(level, "S")
      if not info then return false end
      local with = page.with and string.find(info.source, "/" .. page.with, 1, true) and info.what ~= "main"
      if with or string.find(info.source, "/" .. page.file, 1, true) then return whole end
      if string.find(info.source, "src/rfsuite/", 1, true) and not string.find(info.source, "lib/require.lua", 1, true) then whole = info.what == "main" end
    end
  end

  local function visit(page, stopAt)
    freshState()
    local chunk = assert(loadScript(CORE .. page.file, "t"))
    local own, spent, stopped = "/" .. page.file, 0, nil
    debug.sethook(function()
      if stopped then return end
      local source = debug.getinfo(2, "S").source
      if not string.find(source, "src/rfsuite/", 1, true) or string.find(source, own, 1, true) or string.find(source, "lib/require.lua", 1, true)
        or not loading(page) then return end
      spent = spent + 1
      if spent == stopAt then
        stopped = string.gsub(source, "^.*src/rfsuite/", "")
        error("CPU limit", 0)
      end
    end, "", 1)
    local ok, answer = pcall(function()
      local module = chunk(page.arg)
      if page.ask then return page.ask(module, finder(module)) end
      return module.getHeaderActions()
    end)
    debug.sethook()
    return ok, text(answer, 1), spent, stopped
  end

  for _, page in ipairs(pages) do
    for _, name in ipairs({ page.file, page.with }) do
      local file = assert(io.open("src/rfsuite/" .. name, "rb"))
      local loaders = 0
      for line in file:lines() do
        if string.find(string.gsub(line, "%-%-.*$", ""), "%f[%w_]loadScript%f[^%w_]") then loaders = loaders + 1 end
      end
      file:close()
      check(loaders == (name == page.file and page.own or 0), name .. ": asks the module loader for every file", loaders)
    end

    local ok, whole, cost = visit(page, nil)
    check(ok and cost > 0, page.file .. ": undisturbed, the page answers and has loaded something (control)", whole)
    local stops, raised, other, where = 0, 0, 0, {}
    for at = 1, cost, math.max(1, cost // (page.stops or 150)) do
      local came, answer, _, stopped = visit(page, at)
      if stopped then
        stops = stops + 1
        if not came then raised = raised + 1 elseif answer ~= whole then other = other + 1 end
        if not came or answer ~= whole then where[#where + 1] = stopped end
      end
    end
    check(stops > 3, page.file .. ": the files it loads were stopped (control)", stops)
    check(raised == 0 and other == 0, page.file .. ": it answers in the same call, stopped in a file it loads",
      raised .. " raised and " .. other .. " other answers of " .. stops .. ", first in " .. tostring(where[1]))
  end
  _G.print = say
  say(string.format("pages stopped in what they load: %d pages, %d checks, %d failures", #pages, checks, failures))
  os.exit(failures == 0 and 0 or 1)
end
