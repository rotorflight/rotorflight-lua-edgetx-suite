-- A module that the radio's instruction limit stops while it loads is handed out whole all the same (lib/require.lua). The
-- limit raises once in a widget call and the innermost pcall takes it, the loader's own around a module's chunk; before, the
-- module that asked went on without what it asked for, and was kept like that.
--   1. every seventh instruction of the real load of widgets/dashboard/derived.lua, which reads through objects/common.lua:
--      stopped there, the caller gets a snapshot module that reads.
--   2. a stopped file of the suite is run again at once and not more than once; a pilot's file and one with an error are not.
--   3. a file that is not there is asked for again each time and costs what it did.
--   4. the two users of lib/model_name_store.lua: the one renames the model, the other puts its own name back.
--   5. what used to remember a stop as "missing", "off" or "none": the dashboard's tiles, the speed controller's status, the
--      flag of in-flight tuning and the model names. A theme's own function that was stopped is not called again for it.
--      And the file of a view a shipped theme registers; a pilot's is run once.
--   6. whether a model was deleted since tuning was switched on for it.
--   lua5.3 bin/core/verify_require_stopped_load.lua [--verbose]
local verbose = arg and arg[1] == "--verbose"
local STRIDE = 7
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
local realPrint = print

local function freshState()
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  Stubs.reset()
  _G.rfsuite = nil
  _G.print = function() end
  assert(loadScript("/SCRIPTS/RFSUITE/core/lib/require.lua"))()
end

-- One widget call: `fn` under a hook that counts the suite's own instructions and raises the limit once, at `stopAt`.
local stoppedIn = nil
local function call(stopAt, fn)
  local spent, raised = 0, false
  debug.sethook(function()
    if raised or not string.find(debug.getinfo(2, "S").source, "src/rfsuite/", 1, true) then return end
    spent = spent + 1
    if spent == stopAt then
      raised = true
      stoppedIn = debug.getinfo(2, "S").source .. ":" .. tostring(debug.getinfo(2, "l").currentline)
      error("CPU limit", 0)
    end
  end, "", 1)
  local ok, result = pcall(fn)
  debug.sethook()
  return ok, result, spent, raised
end

-- 1. derived.lua
local DERIVED = "widgets/dashboard/derived.lua"
local function reads(Derived)
  if type(Derived) ~= "table" then return false end
  local state = { voltage = 23.5 }
  Derived.build(state, { "voltage" })
  return type(state.derived) == "table" and state.derived.voltage ~= nil
end
freshState()
local _, whole, cost = call(nil, function() return rfsuite.require(DERIVED) end)
check(reads(whole), "undisturbed, the snapshot module reads (control)")
local stops, holed, firstHole, out = 0, 0, nil, 0
for at = 1, cost, STRIDE do
  freshState()
  local ok, got, _, raised = call(at, function() return rfsuite.require(DERIVED) end)
  if raised then
    stops = stops + 1
    -- Where the stop lands in the loader itself, outside any file, it goes on to the caller; the next load is whole then.
    if not ok then out = out + 1; got = rfsuite.require(DERIVED) end
    if not reads(got) then holed = holed + 1; firstHole = firstHole or at end
  end
end
check(stops > 20, "the load was stopped at many points (control)", stops)
check(out * 4 < stops, "few stops go past the loader to the caller", out .. " of " .. stops)
check(holed == 0, "a stopped load gives a module that reads", holed .. " of " .. stops .. " stop points, first " .. tostring(firstHole))

-- 2. and 3. planted files: how often each one is run and asked for.
local function planted(files)
  local load = _G.loadScript
  local loads = {}
  _G.loadScript = function(path, mode)
    for name, source in pairs(files) do
      if path == name or path == "/SCRIPTS/RFSUITE/core/" .. name then
        loads[name] = (loads[name] or 0) + 1
        if source == false then return nil, "no such file" end
        return assert(_G.load(source, "@src/rfsuite/" .. name))
      end
    end
    return load(path, mode)
  end
  return loads
end
freshState()
local USER_FILE = "/SCRIPTS/RFSUITE/user/dashboard/mine/part.lua"
local loads = planted({
  ["planted/once.lua"] = 'onceRuns = (onceRuns or 0) + 1\nif onceRuns == 1 then error("CPU limit", 0) end\nreturn { whole = true }',
  ["planted/always.lua"] = 'alwaysRuns = (alwaysRuns or 0) + 1\nerror("CPU limit", 0)',
  ["planted/broken.lua"] = 'brokenRuns = (brokenRuns or 0) + 1\nerror("a fault", 0)',
  [USER_FILE] = 'userRuns = (userRuns or 0) + 1\nerror("CPU limit", 0)', ["planted/none.lua"] = false })
local once = rfsuite.require("planted/once.lua")
check(once ~= nil and once.whole and _G.onceRuns == 2, "a stopped module is run again at once and handed out", _G.onceRuns)
check(rfsuite.require("planted/once.lua") == once and loads["planted/once.lua"] == 1, "read from the card once, and kept", loads["planted/once.lua"])
local always, why = rfsuite.require("planted/always.lua")
check(always == nil and _G.alwaysRuns == 2 and why == "CPU limit", "not more than once", _G.alwaysRuns)
rfsuite.require("planted/broken.lua")
check(_G.brokenRuns == 1, "an error that is not the limit is not run again", _G.brokenRuns)
rfsuite.require(USER_FILE)
check(_G.userRuns == 1, "nor a pilot's file, which may not end", _G.userRuns)
for _ = 1, 2 do
  local got, err = rfsuite.require("planted/none.lua")
  check(got == nil and err == "no such file", "a file that is not there answers nil and the reason", err)
end
check(loads["planted/none.lua"] == 2, "and is asked for again", loads["planted/none.lua"])
local _, _, plain = call(nil, function() return rfsuite.require("planted/none.lua") end)
if verbose then
  _G.print = realPrint
  print(string.format("derived.lua: %d instructions, %d stop points; a file that is not there: %d instructions", cost, stops, plain))
  _G.print = function() end
end

-- A file's chunk as a stop leaves it: the limit is raised once, and the same chunk run again is the file.
local function onceStopped(chunk)
  local stopped = false
  return function(...)
    if not stopped then stopped = true; error("CPU limit", 0) end
    return chunk(...)
  end
end

-- 4. the model name store
local function upvalue(fn, name, depth, seen)
  seen = seen or {}
  if seen[fn] or depth < 0 then return nil end
  seen[fn] = true
  local i = 1
  while true do
    local key, value = debug.getupvalue(fn, i)
    if key == nil then return nil end
    if key == name then return value end
    if type(value) == "function" then
      local found = upvalue(value, name, depth - 1, seen)
      if found ~= nil then return found end
    end
    i = i + 1
  end
end
for _, case in ipairs({ { "tasks/events/runtime.lua", "modelNameStore", "wakeup" },
  { "tasks/events/onconnect/tasks/model_name_sync.lua", "store", "wakeup" } }) do
  local path, name, entry = case[1], case[2], case[3]
  freshState()
  local user = rfsuite.require(path)
  local ask = type(user) == "table" and upvalue(user[entry], name, 6)
  check(type(ask) == "function", path .. ": its way to the store is found (control)", ask)
  if type(ask) == "function" then
    rfsuite.clearModule("lib/config_store.lua")
    _G.__rfsuite_config_store = nil
    local load, stopped = _G.loadScript, false
    _G.loadScript = function(file, mode)
      if not stopped and string.find(file, "lib/config_store.lua", 1, true) then
        stopped = true
        return onceStopped(assert(load(file, mode)))
      end
      return load(file, mode)
    end
    local store = ask()
    check(stopped and type(store) == "table" and store.remember("My model") == true, path .. ": a store whose part was stopped can write", store)
    _G.loadScript = load
  end
end
-- 5. The first run of `file` is stopped, every later one is not.
local function stopFirst(file)
  local load, stopped = _G.loadScript, false
  _G.loadScript = function(path, mode)
    if not stopped and string.sub(path, -#file) == file then
      stopped = true
      return onceStopped(assert(load(path, mode)))
    end
    return load(path, mode)
  end
  return function() return stopped end
end
local OBJECTS = "widgets/dashboard/objects/"
for _, case in ipairs({ { "gauge", nil, "gauge.lua" }, { "text", "telemetry", "text.lua" }, { "text", "telemetry", "text/telemetry.lua" },
  { "text", "stats", "text/stats.lua" }, { "image", "model", "image/model.lua" }, { "time", "flight", "time/flight.lua" } }) do
  local theme = { layout = { cols = 1, rows = 1 }, boxes = { { type = case[1], subtype = case[2], source = "voltage", col = 1, row = 1 } } }
  local function tiles(stop)
    freshState()
    local Engine = rfsuite.require("widgets/dashboard/engine.lua")
    local hit = stop and stopFirst(OBJECTS .. stop)
    local state = { derived = { voltage = 23.5 }, themeConfig = {} }
    local ok, nodes = pcall(Engine.build, { x = 0, y = 0, w = 200, h = 100 }, state, theme)
    local again, second = pcall(Engine.build, { x = 0, y = 0, w = 200, h = 100 }, state, theme)
    return ok, nodes, again and #second, hit and hit()
  end
  local _, nodes = tiles(nil)
  local ok, err, second, hit = tiles(case[3])
  check(hit and #nodes > 1, case[3] .. ": the tile's file was stopped (control)", #nodes)
  check(ok and type(err) == "table" and #err == #nodes, case[3] .. ": the build that was stopped has the whole tile", ok and type(err) == "table" and #err or err)
  check(second == #nodes, case[3] .. ": the next build has the whole tile", tostring(second) .. " of " .. #nodes .. " nodes")
end
do
  freshState()
  local Engine = rfsuite.require("widgets/dashboard/engine.lua")
  local function once(answer)
    local calls = 0
    return function() calls = calls + 1; if calls == 1 then error("CPU limit", 0) end return answer end
  end
  local tile = { { type = "text", subtype = "telemetry", source = "voltage", col = 1, row = 1 } }
  local grid = { cols = 1, rows = 1, bgcolor = 5 }
  local function nodesOf(theme)
    local ok, nodes = pcall(Engine.build, { x = 0, y = 0, w = 200, h = 100 }, { derived = { voltage = 23.5 }, themeConfig = {} }, theme)
    return ok and #nodes or tostring(nodes)
  end
  -- A build does not call a function again that was stopped: one that does not end would not be stopped the second time.
  local calls = 0
  local ok = pcall(Engine.build, { x = 0, y = 0, w = 200, h = 100 }, { derived = {}, themeConfig = {} }, { boxes = tile,
    layout = function() calls = calls + 1; error("CPU limit", 0) end })
  check(calls == 1 and not ok, "a build does not call a theme's function again that was stopped", calls)
  local whole = nodesOf({ layout = grid, boxes = tile, header_layout = grid, header_boxes = tile })
  check(type(whole) == "number" and whole > 4, "a scene with a header (control)", whole)
  for _, key in ipairs({ "boxes", "layout" }) do
    local theme = { layout = grid, boxes = tile, header_layout = grid, header_boxes = tile }
    theme[key] = once(theme[key])
    check(string.find(tostring(nodesOf(theme)), "CPU limit", 1, true) ~= nil, "a theme's " .. key .. " stopped: the build is not a finished one")
    local got = nodesOf(theme)
    check(got == whole, "a theme's " .. key .. ": the next build has it", tostring(got) .. " of " .. tostring(whole))
  end
end

-- The views a theme registers (link, battery, ...): the file of a shipped one that was stopped is loaded all the same, a pilot's is run once.
do
  freshState()
  local Runtime = assert(loadScript("/SCRIPTS/RFSUITE/core/widgets/dashboard/runtime.lua"))()
  local viewList = upvalue(Runtime.new, "themeViewList", 8)
  check(type(viewList) == "function", "the list of a theme's views is found (control)", viewList)
  if type(viewList) == "function" then
    local declared = { views = { { id = "one", module = "linkview.lua" } } }
    local hit = stopFirst("themes/deck/linkview.lua")
    local shipped = viewList(declared, "/SCRIPTS/RFSUITE/core/widgets/dashboard/themes/", "deck", "fullscreen")[1].load()
    check(hit() and type(shipped) == "table", "a shipped theme's view that was stopped is there", shipped)
    planted({ ["/SCRIPTS/RFSUITE/user/dashboard/mine/linkview.lua"] = 'viewRuns = (viewRuns or 0) + 1\nerror("CPU limit", 0)' })
    local own = viewList(declared, "/SCRIPTS/RFSUITE/user/dashboard/", "mine", "fullscreen")[1].load()
    check(own == nil and _G.viewRuns == 1, "a pilot's view is not run again in the same call", _G.viewRuns)
  end
end

-- The speed controller's status, stopped at every point of its first reading.
do
  freshState()
  local Esc = rfsuite.require("lib/esc_status.lua")
  local signature = nil
  for s = 1, 254 do local v = Esc.decode(s, 0); if signature == nil and v and v.word ~= nil then signature = s end end
  check(signature ~= nil, "a signature with a status is found (control)")
  local tick = 100
  local function reading(stopAt)
    freshState()
    Stubs.sensors["Esc#"], Stubs.sensors["EscF"] = signature, 0
    _G.getTime = function() return tick end
    local Utils = rfsuite.require("widgets/dashboard/objects/common.lua")
    rfsuite.require("lib/sensors.lua"); rfsuite.require("lib/esc_status.lua")
    local state = {}
    for _ = 1, 3 do tick = tick + 300; Utils.mapTelemetrySource("voltage", state) end
    tick = tick + 300
    local _, _, spent, raised = call(stopAt, function() return Utils.mapTelemetrySource("esc_status_live", state) end)
    local last
    for _ = 1, 4 do tick = tick + 300; last = Utils.mapTelemetrySource("esc_status_live", state) end
    return last, spent, raised
  end
  local wholeText, spent = reading(nil)
  check(type(wholeText) == "string" and wholeText ~= "--", "the status is read (control)", wholeText)
  local tried, lost = 0, 0
  for at = 1, spent, 3 do
    local text, _, raised = reading(at)
    if raised then tried = tried + 1; if text ~= wholeText then lost = lost + 1 end end
  end
  check(tried > 20 and lost == 0, "a stopped reading of the status is taken again", lost .. " of " .. tried)
end

-- In-flight tuning, switched on for a model that wears its craft's name: the name store has to answer.
do
  local function settle(stopAt)
    freshState()
    Stubs.clearCard()
    Stubs.modelInfo.name = "Mine"
    rfsuite.require("lib/model_name_store.lua").remember("Mine")
    freshState()
    Stubs.modelInfo.name = "Craft"
    local Preferences = rfsuite.require("lib/preferences.lua")
    local prefs = { inflight = { ["on_" .. Stubs.modelInfo.filename] = "Mine" } }
    local ok, _, spent, raised = call(stopAt, function() return Preferences.settleInflight(prefs) end)
    local pending = rfsuite.require("lib/model_name_store.lua").pending()
    return ok, prefs.inflight.enabled, pending, spent, raised
  end
  local _, enabled, pending, spent = settle(nil)
  check(enabled == true and pending == "Mine", "tuning is on under the craft's name (control)", tostring(enabled) .. " " .. tostring(pending))
  local tried, off, forgotten, where = 0, 0, 0, {}
  for at = 1, spent, tonumber(os.getenv("NEAR") or "23") do
    local ok, on, name, _, raised = settle(at)
    if raised then
      tried = tried + 1
      if ok and on ~= true then off = off + 1; where[#where + 1] = stoppedIn end
      if name ~= "Mine" then forgotten = forgotten + 1 end
    end
  end
  check(tried > 20 and off == 0, "a stop does not pass for tuning switched off", off .. " of " .. tried .. " " .. table.concat(where, " "))
  check(forgotten == 0, "nor for a model without a name of its own", forgotten .. " of " .. tried)
  Stubs.modelInfo.name = "Bench"
end

-- A new model with the file and the name of a deleted one: a stop while the card is asked about the deleted one does not pass
-- for "not deleted", which would leave tuning on for the new model.
do
  local function settle(stopAt, deleted)
    freshState()
    Stubs.modelInfo.name = "Mine"
    local file = Stubs.modelInfo.filename
    _G.fstat = function(path)
      if string.find(path, "/DELETED/", 1, true) then return deleted and { size = 900, time = {} } or nil end
      return { size = 800, time = {} }
    end
    local Preferences = rfsuite.require("lib/preferences.lua")
    local prefs = { inflight = { ["on_" .. file] = "Mine", ["gone_" .. file] = "-" } }
    local ok, _, spent, raised = call(stopAt, function() return Preferences.settleInflight(prefs) end)
    return ok, prefs.inflight.enabled, spent, raised
  end
  local _, kept = settle(nil, false)
  local _, enabled, spent = settle(nil, true)
  check(kept == true and enabled == false, "tuning is on for the same model and off for the new one (control)", tostring(kept) .. " " .. tostring(enabled))
  local tried, on = 0, 0
  for at = 1, spent do
    local ok, got, _, raised = settle(at, true)
    if raised then tried = tried + 1; if ok and got ~= false then on = on + 1 end end
  end
  check(tried > 100 and on == 0, "a stop does not leave tuning on for a new model", on .. " of " .. tried)
  Stubs.modelInfo.name = "Bench"
end

_G.print = realPrint
print(string.format("stopped loads: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
