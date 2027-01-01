-- rfsuite.loadForVisit (lib/require.lua), the entry for a module that belongs to one page visit, beside rfsuite.require,
-- which keeps one instance for the Lua state.
--   1. every call runs the file, hands on the arguments and keeps nothing.
--   2. a missing or broken file answers nil and the reason, and is reported once, however often it is asked for.
--   3. a file of the suite that the instruction limit stops is run again at once, with its arguments, and is not reported; one
--      from outside the suite's folder is not, since it may not end: there the stop goes on to the caller. Nor is one started
--      while a file of the suite is run again, wherever the stop fell and however the file that loads it passes the error on.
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
local stopSpent = false
local function call(stopAt, fn)
  local spent, raised = 0, false
  stopSpent = false
  debug.sethook(function()
    if raised or not string.find(debug.getinfo(2, "S").source, "src/rfsuite/", 1, true) then return end
    spent = spent + 1
    if spent == stopAt then raised = debug.traceback("", 2); stopSpent = true; error("CPU limit", 0) end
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
  check(not ok and err == "CPU limit" and _G.ownRuns == 1, "a pilot's file is not run again, the stop goes on to the caller", _G.ownRuns)
  check(#printed + #logged == 0 and _G.rfsuite.requireFailures == nil, "and is not reported either", printed[1] or logged[1])
  -- The same file by a way that begins in the suite's folder, through both entries.
  for _, name in ipairs({ "../user/dashboard/mine/part.lua", "widgets/dashboard/objects/../../../../user/dashboard/mine/part.lua",
    "lib//..//../user/dashboard/mine/part.lua" }) do
    planted({ [name] = 'wayRuns = (wayRuns or 0) + 1\nerror("CPU limit", 0)' })
    _G.wayRuns = nil
    ok, err = pcall(visit, name)
    check(not ok and err == "CPU limit" and _G.wayRuns == 1, "nor by the way of " .. name, _G.wayRuns)
    _G.wayRuns = nil
    local kept, why = _G.rfsuite.require(name)
    check(kept == nil and why == "CPU limit" and _G.wayRuns == 1, "nor by rfsuite.require by the way of " .. name, _G.wayRuns)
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

-- A pilot's file that a file of the suite loads while it is itself being loaded. One stop in the call, in the pilot's file, behind it or in
-- front of it; the error is passed on in every way a file can. Wherever it falls, the pilot's file is started once at most and never
-- behind the stop, where nothing would end it. The caller has a stop or a module that is whole, and the next call has it whole.
do
  local OWN = "/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua"
  local WAYS = {
    { "assert", 'local part = assert(rfsuite.require("' .. OWN .. '"))' },
    { "the reason raised", 'local part, why = rfsuite.require("' .. OWN .. '") if not part then error(why) end' },
    { "handed up", 'local part = rfsuite.loadForVisit("' .. OWN .. '")' },
    { "other words", 'local ok, part = pcall(rfsuite.loadForVisit, "' .. OWN .. '") if not ok then error("a part: CPU limit", 0) end' },
    { "words without the limit", 'local ok, part = pcall(rfsuite.loadForVisit, "' .. OWN .. '") if not ok then error("no part", 0) end' },
    -- Goes on without the part, which is its own matter.
    { "swallowed", 'local ok, part = pcall(rfsuite.loadForVisit, "' .. OWN .. '") if not ok then part = nil end', true },
    { "nil taken as it is", 'local part = rfsuite.require("' .. OWN .. '")', true },
  }
  for _, entry in ipairs({ "require", "loadForVisit" }) do
    for _, way in ipairs(WAYS) do
      for _, top in ipairs({ "planted/holds.lua", "planted/above.lua" }) do
        for _, at in ipairs({ "in it", "behind it", "in front of it", "nowhere" }) do
          freshState()
          local spent, starts, late = false, 0, 0
          _G.stopHere = function(place) if at == place and not spent then spent = true; error("CPU limit", 0) end end
          _G.pilotStarts = function() starts = starts + 1; if spent then late = late + 1 end end
          local files = {
            [OWN] = 'pilotStarts() stopHere("in it") return { mine = true }',
            ["planted/holds.lua"] = 'stopHere("in front of it")\n' .. way[2] .. '\nstopHere("behind it")\nreturn { part = part }',
            ["planted/above.lua"] = 'local holds = rfsuite.require("planted/holds.lua") if not holds then error("CPU limit in holds", 0) end return holds',
          }
          planted(files)
          local label = entry .. " of " .. top .. ", " .. way[1] .. ", stopped " .. at .. ": "
          local failed = _G.rfsuite.partsFailed or 0
          local ok, got, why = pcall(_G.rfsuite[entry], top)
          check(starts <= 1 and late == 0, label .. "a pilot's file is never started behind the stop, nor twice", starts .. " starts, " .. late .. " behind it")
          local whole = ok and type(got) == "table" and got.part ~= nil
          if at == "nowhere" then
            check(whole and starts == 1, label .. "it is there (control)", starts)
          else
            check(spent, label .. "the stop fell (control)")
            if not ok then why = got end
            check(whole or way[3] and ok or why == "no part" or string.find(tostring(why), "CPU limit", 1, true) ~= nil, label .. "a stop or a whole module", why)
            check(whole or (_G.rfsuite.partsFailed or 0) > failed, label .. "what is missing is counted")
            check(whole or way[3] or _G.rfsuite.modules[CORE .. top] == nil, label .. "and nothing is kept of it")
            if not way[3] then
              spent, late = true, 0
              at = "nowhere"
              _G.pilotStarts = function() end
              ok, got = pcall(_G.rfsuite[entry], top)
              check(ok and type(got) == "table" and got.part ~= nil, label .. "the next call has it whole", got)
            end
          end
        end
      end
    end
  end

  -- A file that is run again loads another one that is refused the pilot's file, goes on, and asks for the pilot's file itself.
  do
    freshState()
    local spent, late = false, 0
    _G.stopHere = function() if not spent then spent = true; error("CPU limit", 0) end end
    _G.pilotStarts = function() if spent then late = late + 1 end end
    planted({ [OWN] = "pilotStarts() return { mine = true }", ["planted/holds.lua"] = 'return { part = rfsuite.loadForVisit("' .. OWN .. '") }',
      ["planted/two.lua"] = 'stopHere()\npcall(rfsuite.loadForVisit, "planted/holds.lua")\nlocal ok, part = pcall(rfsuite.loadForVisit, "' .. OWN .. '")\nreturn { part = part }' })
    local ok, got = pcall(_G.rfsuite.loadForVisit, "planted/two.lua")
    check(spent and late == 0, "refused below a file that is run again, the pilot's file is refused behind that as well", late)
    check(ok and type(got.part) == "string" and string.find(got.part, "CPU limit", 1, true) ~= nil, "with a stop each time", got)
  end

  -- Each widget runs lib/require.lua for itself, and a module keeps the entry it found as it was loaded: two loaders, one mark.
  for _, held in ipairs({ "require", "loadForVisit" }) do
    freshState()
    local first = _G.rfsuite[held]
    assert(loadScript(CORE .. "lib/require.lua"))()
    check(first ~= _G.rfsuite[held], "a second widget brings a loader of its own (control)")
    local spent, starts, late = false, 0, 0
    _G.stopHere = function() if not spent then spent = true; error("CPU limit", 0) end end
    _G.pilotStarts = function() starts = starts + 1; if spent then late = late + 1 end end
    _G.helper = function() return pcall(first, OWN) end
    _G.rfsuite.modules[OWN] = nil
    planted({ [OWN] = "pilotStarts() return nil", ["planted/helped.lua"] = "helper()\nstopHere()\nhelper()\nreturn { done = true }" })
    local got = _G.rfsuite.loadForVisit("planted/helped.lua")
    check(got and got.done and starts == 1 and late == 0, "the first widget's " .. held .. " starts no pilot's file in the second one's second run", starts)
  end

  -- The same with the stop at every instruction, the loader's own among them.
  for _, entry in ipairs({ "require", "loadForVisit" }) do
    local late, starts = 0, 0
    local function load(stopAt)
      freshState()
      _G.pilotStarts = function() starts = starts + 1; if stopSpent then late = late + 1 end end
      planted({ [OWN] = "pilotStarts() local sum = 0 for i = 1, 5 do sum = sum + i end return { sum = sum }",
        ["planted/holds.lua"] = 'local before = { 1, 2 }\nlocal part = rfsuite.' .. entry .. '("' .. OWN .. '")\nif not part then error("CPU limit", 0) end\n'
          .. "local after = #before\nreturn { part = part, after = after }" })
      starts = 0
      return call(stopAt, function() return _G.rfsuite[entry]("planted/holds.lua") end)
    end
    local _, whole, cost = load(nil)
    check(type(whole) == "table" and whole.part.sum == 15 and starts == 1, entry .. ": undisturbed, both are there (control)", starts)
    local stops, twice, holed, after = 0, 0, 0, 0
    for at = 1, cost do
      local ok, got, _, raised = load(at)
      if raised then
        stops = stops + 1
        if starts > 1 then twice = twice + 1 end
        if ok and got ~= nil and not (type(got) == "table" and got.part and got.after == 2) then holed = holed + 1 end
        if not ok and not string.find(got, "CPU limit", 1, true) then holed = holed + 1 end
        stopSpent = false
        local again, next = pcall(_G.rfsuite[entry], "planted/holds.lua")
        if not again or type(next) ~= "table" or not next.part then after = after + 1 end
      end
    end
    check(stops > 50, entry .. ": stopped at many points (control)", stops)
    check(late == 0 and twice == 0, entry .. ": a pilot's file is never started behind the stop, nor twice", late .. " and " .. twice .. " of " .. stops)
    check(holed == 0, entry .. ": a stop or a whole module", holed .. " of " .. stops)
    check(after == 0, entry .. ": the next call has both", after .. " of " .. stops)
  end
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
  local stops, up, inPage, holed, spoke, alone, after = 0, 0, 0, 0, 0, 0, 0
  for at = 1, cost do
    visit = freshState()
    local ok, got, _, raised = call(at, function() return visit(PAGE) end)
    if raised then
      stops = stops + 1
      -- Only a stop in the loader's own lines, outside every file, reaches the caller.
      if not ok and string.find(raised, PAGE, 1, true) then inPage = inPage + 1 end
      if not ok and got == "CPU limit" then up = up + 1 elseif not (ok and whole(got)) then holed = holed + 1 end
      if #printed + #logged > 0 or _G.rfsuite.requireFailures ~= nil then spoke = spoke + 1 end
      -- Looked at before the next call, which would load it if the page had gone on without it.
      if ok and (_G.rfsuite.palette or {}).scheme == nil then alone = alone + 1 end
      if not whole(visit(PAGE)) or _G.rfsuite.palette == nil then after = after + 1 end
    end
  end
  check(stops > 50 and up > 0, "the load was stopped at many points (control)", stops .. " stops, " .. up .. " handed up")
  check(inPage == 0, "a stop in the page's file or in one it loads never reaches the caller", inPage .. " of " .. stops)
  check(up * 4 < stops, "few stops land in the loader itself", up .. " of " .. stops)
  check(holed == 0, "a stopped load is a stop or a whole module, never nil", holed .. " of " .. stops)
  check(alone == 0, "a page module that is handed out has the shared one it asks for", alone .. " of " .. stops)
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

-- A stop is said once by rfsuite.require and does not count as the fault of the file: one that the file shows later is in the log as well.
for _, entry in ipairs({ "require", "loadForVisit" }) do
  local OWN = "/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua"
  freshState()
  local source = 'error("CPU limit", 0)'
  planted({ [OWN] = "return outcome()" })
  _G.outcome = function() return assert(_G.load(source))() end
  for _ = 1, 3 do pcall(_G.rfsuite[entry], OWN) end
  check(#logged == (entry == "require" and 1 or 0), entry .. ": a file stopped each time is in the log once at most", #logged)
  local stops = #logged
  source = 'error("a fault", 0)'
  for _ = 1, 3 do pcall(_G.rfsuite[entry], OWN) end
  check(#logged == stops + 1 and string.find(logged[#logged], "a fault", 1, true) ~= nil, entry .. ": a fault behind a stop is logged, once", logged[#logged])
  source = 'error("CPU limit", 0)'
  pcall(_G.rfsuite[entry], OWN)
  check(#logged == stops + 1, entry .. ": and a stop behind it says nothing new", #logged)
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
      check(not ok and got == "CPU limit", "loadForVisit: the stop goes on, counted", got)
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
