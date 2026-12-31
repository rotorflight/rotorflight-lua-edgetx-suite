-- rfsuite.loadForVisit (lib/require.lua), the entry for a module that belongs to one page visit, beside rfsuite.require,
-- which keeps one instance for the Lua state.
--   1. every call runs the file, hands on the arguments and keeps nothing.
--   2. a missing or broken file answers nil and the reason, and is reported once, however often it is asked for.
--   3. a file of the suite that the instruction limit stops is run again at once, with its arguments, and is not reported; one
--      from outside the suite's folder is not, since it may not end: there the stop goes on to the caller.
--   4. the same at every point of the load of a real page module, which loads a shared one itself.
--   5. the same at every point of a load that fails, the log's own lines among them; and lib/require.lua is whole wherever
--      its own load is stopped.
--   6. a load that fails moves the count of failed parts once, whichever entry was asked; one that was only stopped leaves it.
--   lua5.3 bin/core/verify_load_for_visit.lua
local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
  end
end

local CORE = "/SCRIPTS/RFSUITE/core/"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local atStart = {}
for name in pairs(_G) do atStart[name] = true end
local realPrint = print
local printed, logged = {}, {}

local function freshState()
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  Stubs.reset()
  _G.rfsuite = nil
  printed, logged = {}, {}
  _G.print = function(line) printed[#printed + 1] = tostring(line) end
  assert(loadScript(CORE .. "lib/require.lua"))()
  _G.rfsuite.Log = { emit = function(tag, message, level, console)
    logged[#logged + 1] = tostring(tag) .. "|" .. tostring(level) .. "|" .. tostring(message) .. "|" .. tostring(console)
  end }
  check(type(_G.rfsuite.loadForVisit) == "function", "the entry is there")
  return _G.rfsuite.loadForVisit or function() end
end

-- Files that exist only here. The loader is replaced after lib/require.lua ran, as the dashboard's tool does it.
local function planted(files)
  local load, loads = _G.loadScript, {}
  _G.loadScript = function(path, mode)
    for name, source in pairs(files) do
      if path == name or path == CORE .. name then
        loads[name] = (loads[name] or 0) + 1
        loads.mode = mode
        if source == false then return nil, "no such file" end
        if source == "" then return nil end
        return assert(_G.load(source, "@src/rfsuite/" .. name))
      end
    end
    return load(path, mode)
  end
  return loads
end

-- One widget call: `fn` under a hook that counts the suite's own instructions and raises the limit once, at `stopAt`.
local function call(stopAt, fn)
  local spent, raised = 0, false
  debug.sethook(function()
    if raised or not string.find(debug.getinfo(2, "S").source, "src/rfsuite/", 1, true) then return end
    spent = spent + 1
    if spent == stopAt then raised = debug.traceback("", 2); error("CPU limit", 0) end
  end, "", 1)
  local ok, result = pcall(fn)
  debug.sethook()
  return ok, result, spent, raised
end

-- 1. a new instance on every call
do
  local visit = freshState()
  local loads = planted({
    ["planted/part.lua"] = "runs = (runs or 0) + 1\nlocal a, b = ...\nreturn { a = a, b = b, n = select('#', ...) }",
    ["planted/nothing.lua"] = "local x = 1",
    ["planted/no.lua"] = "return false",
    ["/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua"] = "return { mine = true }",
  })
  _G.rfsuite.loadMode = "planted mode"
  local given = {}
  local first, second = visit("planted/part.lua", given, false), visit(CORE .. "planted/part.lua")
  check(type(first) == "table" and type(second) == "table" and first ~= second, "two calls give two modules")
  check(_G.runs == 2, "the file is run on every call", _G.runs)
  check(first and first.a == given and first.b == false and first.n == 2, "the arguments behind the path reach the file", first and first.n)
  check(second and second.n == 0, "and none where none are given", second and second.n)
  check(loads.mode == _G.rfsuite.loadMode, "the file is read with the suite's load mode", loads.mode)
  check(next(_G.rfsuite.modules) == nil, "nothing is kept in the module cache", next(_G.rfsuite.modules))
  local kept = _G.rfsuite.require("planted/part.lua")
  check(type(kept) == "table" and kept == _G.rfsuite.require("planted/part.lua"), "rfsuite.require keeps one (control)")
  local third = visit("planted/part.lua")
  check(type(third) == "table" and third ~= kept and third ~= first, "which a visit does not get")
  check(_G.rfsuite.require("planted/part.lua") == kept, "nor replace")
  check(visit("planted/nothing.lua") == nil and visit("planted/no.lua") == false, "what the file returns is handed out as it is")
  local own = visit("/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua")
  check(own ~= nil and own.mine, "a full path is taken as it stands")
  check(#printed == 0 and #logged == 0, "a load that works says nothing", printed[1] or logged[1])
end

-- 2. a file that fails
for _, case in ipairs({ { "planted/none.lua", false, "no such file", "failed to load" },
  { "planted/mute.lua", "", "no reason given", "failed to load" },
  { "planted/broken.lua", 'error("a fault", 0)', "a fault", "error executing" } }) do
  local path, source, reason, what = case[1], case[2], case[3], case[4]
  local visit = freshState()
  local loads = planted({ [path] = source })
  for _ = 1, 3 do
    local got, why = visit(path)
    check(got == nil and why == reason, path .. ": nil and the reason", why)
  end
  check(loads[path] == 3, path .. ": is asked for again each time", loads[path])
  check(#printed == 1 and #logged == 1, path .. ": reported once", #printed .. " printed, " .. #logged .. " logged")
  check(logged[1] == "rfsuite.require|error|" .. what .. " " .. CORE .. path .. ": " .. reason .. "|false",
    path .. ": the line names the file and the reason", logged[1])
end
do
  -- rfsuite.require as it always was: a line on the console each time, one in the log, the same answers.
  for _, case in ipairs({ { false, "no such file", "Failed to load" }, { 'error("a fault", 0)', "a fault", "Error executing" } }) do
    freshState()
    planted({ ["planted/bad.lua"] = case[1] })
    local line = " " .. CORE .. "planted/bad.lua: " .. case[2]
    for _ = 1, 2 do
      local got, why = _G.rfsuite.require("planted/bad.lua")
      check(got == nil and why == case[2], "rfsuite.require: nil and the reason", why)
    end
    check(#printed == 2 and printed[1] == "[require] " .. case[3] .. line and printed[2] == printed[1],
      "rfsuite.require prints each time", printed[1])
    check(#logged == 1 and logged[1] == "rfsuite.require|error|" .. string.lower(case[3]) .. line .. "|false",
      "and logs once", logged[1])
  end
end

-- 3. a stopped file
do
  local visit = freshState()
  local OWN = "/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua"
  local stoppedOnce = '%s = (%s or 0) + 1\nif %s == 1 then error("CPU limit", 0) end\nlocal a, b = ...\n'
    .. "return { whole = true, a = a, b = b, n = select('#', ...) }"
  planted({ ["planted/once.lua"] = string.gsub(stoppedOnce, "%%s", "onceRuns"),
    ["planted/inner.lua"] = string.gsub(stoppedOnce, "%%s", "innerRuns"),
    [OWN] = string.gsub(stoppedOnce, "%%s", "ownRuns"),
    ["planted/outer.lua"] = 'outerRuns = (outerRuns or 0) + 1\nreturn { inner = rfsuite.loadForVisit("planted/inner.lua") }' })
  local given = {}
  local got = visit("planted/once.lua", given, false)
  check(type(got) == "table" and got.whole and _G.onceRuns == 2, "a stopped file is run again at once and handed out", _G.onceRuns)
  check(got and got.a == given and got.b == false and got.n == 2, "with the arguments it was asked for with", got and got.n)
  check(#printed + #logged == 0 and _G.rfsuite.requireFailures == nil, "a stop is not reported as a failure", printed[1] or logged[1])
  check(next(_G.rfsuite.modules) == nil, "and nothing is kept in the module cache")
  local outer = visit("planted/outer.lua")
  check(type(outer) == "table" and type(outer.inner) == "table" and outer.inner.whole and _G.outerRuns == 1,
    "a stop in a file it loads for itself is made good there, the outer file runs once", _G.outerRuns)

  local ok, err = pcall(visit, OWN)
  check(not ok and err == "not run again: CPU limit" and _G.ownRuns == 1, "a pilot's file is not run again, the stop goes on to the caller", _G.ownRuns)
  check(#printed + #logged == 0 and _G.rfsuite.requireFailures == nil, "and is not reported either", printed[1] or logged[1])
  -- The same file by a way that begins in the suite's folder, through both entries.
  for _, name in ipairs({ "../user/dashboard/mine/part.lua", "widgets/dashboard/objects/../../../../user/dashboard/mine/part.lua",
    "lib//..//../user/dashboard/mine/part.lua" }) do
    planted({ [name] = 'wayRuns = (wayRuns or 0) + 1\nerror("CPU limit", 0)' })
    _G.wayRuns = nil
    ok, err = pcall(visit, name)
    check(not ok and err == "not run again: CPU limit" and _G.wayRuns == 1, "nor by the way of " .. name, _G.wayRuns)
    _G.wayRuns = nil
    local kept, why = _G.rfsuite.require(name)
    check(kept == nil and why == "CPU limit" and _G.wayRuns == 1, "nor by rfsuite.require by the way of " .. name, _G.wayRuns)
  end
  -- Nor by a file of the suite that loads it while it is itself loading, one or two files up.
  planted({ ["planted/holds.lua"] = 'holdsRuns = (holdsRuns or 0) + 1\nreturn { own = rfsuite.loadForVisit("' .. OWN .. '") }',
    ["planted/above.lua"] = 'aboveRuns = (aboveRuns or 0) + 1\nreturn { holds = rfsuite.loadForVisit("planted/holds.lua") }',
    -- One that takes the error and raises it again with its own line in front.
    ["planted/wraps.lua"] = 'aboveRuns = (aboveRuns or 0) + 1\nlocal ok, why = pcall(rfsuite.loadForVisit, "planted/holds.lua")\nerror(why)',
    [OWN] = 'ownRuns = ownRuns + 1\nerror("CPU limit", 0)' })
  for _, name in ipairs({ "planted/holds.lua", "planted/above.lua", "planted/wraps.lua" }) do
    local want = string.find(name, "wraps", 1, true) and "planted/wraps.lua:3: not run again: CPU limit" or "not run again: CPU limit"
    local above = name ~= "planted/holds.lua" and 1 or nil
    for _, entry in ipairs({ "loadForVisit", "require" }) do
      _G.ownRuns, _G.holdsRuns, _G.aboveRuns = 0, nil, nil
      local came, answer, why = pcall(_G.rfsuite[entry], name)
      check(_G.ownRuns == 1 and _G.holdsRuns == 1 and _G.aboveRuns == above, entry .. " of " .. name .. " runs a pilot's file once", _G.ownRuns)
      if entry == "require" then
        check(came and answer == nil and string.sub(why, -#want) == want, "and rfsuite.require answers nil and the reason", why)
      else
        check(not came and string.sub(answer, -#want) == want, "and the stop goes on to the caller", answer)
      end
    end
  end
  planted({ [OWN] = "return { whole = true }" })
  printed, logged, _G.rfsuite.requireFailures = {}, {}, nil
  local own = visit(OWN)
  check(own ~= nil and own.whole, "a later call has the pilot's file")

  _G.onceRuns = nil
  _G.rfsuite.logModuleLoads = true
  _G.rfsuite.Log.emitf = function(tag, level, text, ...)
    logged[#logged + 1] = tag .. "|" .. level .. "|" .. string.format(text, ...)
  end
  got = visit("planted/once.lua")
  check(got and got.whole
    and logged[1] == "rfsuite.require|debug|" .. CORE .. "planted/once.lua stopped at the instruction limit, run again",
    "with the lines per load on, the log names the stopped file", logged[1])
end

-- 4. a real page module, stopped at every instruction of its load. It takes ui/palette.lua through rfsuite.require.
do
  local PAGE = "app/pages/setup/esc_motors/esc_tools/esc_page.lua"
  local function whole(module)
    return type(module) == "table" and type(module.new) == "function" and type(module.pageT) == "function"
  end
  local visit = freshState()
  local _, module, cost = call(nil, function() return visit(PAGE) end)
  check(whole(module) and _G.rfsuite.palette ~= nil, "undisturbed, the page module and its shared one are there (control)")
  local stops, up, inPage, holed, spoke, after = 0, 0, 0, 0, 0, 0
  for at = 1, cost do
    visit = freshState()
    local ok, got, _, raised = call(at, function() return visit(PAGE) end)
    if raised then
      stops = stops + 1
      -- Only a stop in the loader's own lines, outside every file, reaches the caller.
      if not ok and string.find(raised, PAGE, 1, true) then inPage = inPage + 1 end
      if not ok and got == "CPU limit" then up = up + 1 elseif not (ok and whole(got)) then holed = holed + 1 end
      if #printed + #logged > 0 or _G.rfsuite.requireFailures ~= nil then spoke = spoke + 1 end
      if not whole(visit(PAGE)) or _G.rfsuite.palette == nil then after = after + 1 end
    end
  end
  check(stops > 50 and up > 0, "the load was stopped at many points (control)", stops .. " stops, " .. up .. " handed up")
  check(inPage == 0, "a stop in the page's file or in one it loads never reaches the caller", inPage .. " of " .. stops)
  check(up * 4 < stops, "few stops land in the loader itself", up .. " of " .. stops)
  check(holed == 0, "a stopped load is a stop or a whole module, never nil", holed .. " of " .. stops)
  check(spoke == 0, "and is not reported", spoke .. " of " .. stops)
  check(after == 0, "the next call has the page module and the shared one", after .. " of " .. stops)
end

-- 5. a load that fails, with the suite's own log
for _, source in ipairs({ false, 'error("a fault", 0)' }) do
  local function visitBad(stopAt)
    local visit = freshState()
    planted({ ["planted/bad.lua"] = source })
    _G.rfsuite.Log = nil
    _G.rfsuite.require("lib/log.lua")
    return visit, call(stopAt, function() return visit("planted/bad.lua") end)
  end
  local function lines()
    local n = 0
    for _, entry in ipairs(_G.rfsuite.log_history or {}) do
      if string.find(entry.msg, "planted/bad.lua", 1, true) then n = n + 1 end
    end
    return n
  end
  local _, ok, got, cost = visitBad(nil)
  check(ok and got == nil and lines() == 1, "undisturbed, the failed file is in the log once (control)", lines())
  local stops, wrong, lost, often = 0, 0, 0, 0
  for at = 1, cost do
    local visit, answered, answer, _, raised = visitBad(at)
    if raised then
      stops = stops + 1
      if answered and answer ~= nil or not answered and answer ~= "CPU limit" then wrong = wrong + 1 end
      visit("planted/bad.lua"); visit("planted/bad.lua")
      if lines() == 0 then lost = lost + 1 end
      if lines() > 2 then often = often + 1 end
    end
  end
  check(stops > 50, "the failing load was stopped at many points (control)", stops)
  check(wrong == 0, "a failed file answers nil, or the stop where it lands in the loader", wrong .. " of " .. stops)
  check(lost == 0, "and the file is named in the log all the same", lost .. " of " .. stops)
  check(often == 0, "at worst twice, where the stop landed behind the line", often .. " of " .. stops)
end

-- One mark for both entries, set behind the line: a report of rfsuite.require that was stopped in the log is made by the
-- next load, whichever entry asks.
do
  local visit = freshState()
  planted({ ["planted/bad.lua"] = false })
  local emit, stopped = _G.rfsuite.Log.emit, false
  _G.rfsuite.Log.emit = function(...)
    if not stopped then stopped = true; error("CPU limit", 0) end
    return emit(...)
  end
  local got, why = _G.rfsuite.require("planted/bad.lua")
  check(stopped and got == nil and why == "no such file" and #logged == 0, "rfsuite.require answers all the same, without a line", why)
  visit("planted/bad.lua")
  check(#logged == 1, "the next load of the file says it", #logged)
  _G.rfsuite.require("planted/bad.lua")
  visit("planted/bad.lua")
  check(#logged == 1 and #printed == 3, "once in the log for both, on the console with each rfsuite.require", #logged .. ", " .. #printed)
end

do
  local entries = { "loadForVisit", "clearModule", "clearAllModules", "notePartFailed" }
  local function boot(stopAt)
    freshState()
    _G.rfsuite = nil
    return call(stopAt, function() assert(loadScript(CORE .. "lib/require.lua"))() end)
  end
  local _, _, cost = boot(nil)
  check(type(_G.rfsuite.require) == "function", "undisturbed, rfsuite.require is there (control)")
  local tried, half = 0, 0
  for at = 1, cost do
    local _, _, _, raised = boot(at)
    local root = _G.rfsuite
    if raised then
      tried = tried + 1
      if root and root.require then for i = 1, #entries do if root[entries[i]] == nil then half = half + 1 end end end
    end
  end
  check(tried > 20 and half == 0, "a state that has rfsuite.require has the other entries as well", half .. " in " .. tried .. " stops")
end

-- 6. the count a dashboard compares, to load its theme again at the start of a flight where a part of it had failed
for _, entry in ipairs({ "require", "loadForVisit" }) do
  freshState()
  local own = "/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua"
  planted({ ["planted/gone.lua"] = false, ["planted/silent.lua"] = "", ["planted/bad.lua"] = 'error("a fault", 0)', ["planted/good.lua"] = "return {}",
    ["planted/twice.lua"] = 'twiceRuns = (twiceRuns or 0) + 1 error(twiceRuns == 1 and "CPU limit" or "a fault", 0)',
    ["planted/stopped.lua"] = 'stoppedRuns = (stoppedRuns or 0) + 1 if stoppedRuns == 1 then error("CPU limit", 0) end return {}', [own] = 'error("CPU limit", 0)' })
  local function moved(path)
    local before = _G.rfsuite.partsFailed or 0
    local ok, got, why = pcall(_G.rfsuite[entry], path)
    return (_G.rfsuite.partsFailed or 0) - before, ok, got, why
  end
  local silent = entry == "loadForVisit" and "no reason given" or nil
  for _, case in ipairs({ { "planted/gone.lua", "no such file" }, { "planted/silent.lua", silent }, { "planted/bad.lua", "a fault" },
    { "planted/bad.lua", "a fault" }, { "planted/twice.lua", "a fault" }, { own, "CPU limit" } }) do
    local path = case[1]
    local n, ok, got, why = moved(path)
    check(n == 1, entry .. ": a failed load counts once: " .. path, n)
    if path == own and entry == "loadForVisit" then
      check(not ok and got == "not run again: CPU limit", "loadForVisit: the stop goes on, counted", got)
    else
      check(ok and got == nil and why == case[2], entry .. ": and answers nil and the reason: " .. path, why)
    end
  end
  for _, path in ipairs({ "planted/good.lua", "planted/stopped.lua" }) do
    local n, ok, got = moved(path)
    check(n == 0 and ok and type(got) == "table", entry .. ": a load that comes through does not: " .. path, n)
  end
  check(_G.twiceRuns == 2 and _G.stoppedRuns == 2, entry .. ": the two stopped files were run twice (control)", _G.twiceRuns)
end

_G.print = realPrint
print(string.format("load for a visit: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
