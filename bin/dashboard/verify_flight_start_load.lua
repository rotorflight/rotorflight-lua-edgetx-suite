-- What the start of a flight loads. A theme whose init.lua names one file for `preflight` and `inflight` and says
-- `inflightStays = true` keeps its module and its scene; without the word, or with two files, the file for the flight is loaded
-- as ever, with its own readings. The word does not take a try away: where the Default theme stands in for the theme, or a build
-- has raised, the start of the flight loads.
--   lua5.3 bin/dashboard/verify_flight_start_load.lua
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print
local USER = "/SCRIPTS/RFSUITE/user/dashboard/mine/"

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
end

-- One screen for both, which names another reading in flight, as a theme does that looks at the state for what to draw.
local ONE = [[local suite = ...
LOADS.one = (LOADS.one or 0) + 1
if BREAK and BREAK("one") then error("a fault", 0) end
return {
  sources = function(_, state) if BREAK and BREAK("sources") then error("a fault", 0) end return state.flightMode == "inflight" and { "rpm" } or { "voltage" } end,
  build = function()
    BUILDS = BUILDS + 1
    if RAISE and RAISE() then error("a fault", 0) end
    return { { type = "label", x = 0, y = 0, text = "one" } }
  end }]]
local OTHER = 'LOADS.other = (LOADS.other or 0) + 1 return { sources = { "current" }, build = function() return { { type = "label", x = 0, y = 0, text = "other" } } end }'
local function init(air, word)
  return 'return { name = "Mine", preflight = "one.lua", inflight = "' .. air .. '", postflight = "other.lua", ' .. (word and "inflightStays = true" or "") .. " }"
end

--- Connected on the ground, armed, spooled up, in flight, landed. Answers what was read from the card in each part, the widget,
--- and what the start of the flight found.
-- `before` runs ahead of the first load, `ground` on the connected ground screen.
local function fly(theme, files, before, ground)
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
    ["2RSS"] = -45, ["Vbec"] = 8.1, ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end
  _G.print = function() end
  local clock = 450
  _G.getTime = function() return clock end
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, 'return {\n  dashboard = { theme_preflight = "' .. theme .. '", standby_intro_seen = true },\n}\n-- generation 1 \n')
  io.close(file)
  LOADS, BUILDS, BREAK, RAISE, STOPS, FAULT = {}, 0, nil, nil, nil, nil
  if before then before() end
  local read, load = {}, _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    if string.find(path, "/dashboard/themes/", 1, true) then read[#read + 1] = string.match(path, "([^/]+)$") end
    local own = string.sub(path, 1, #USER) == USER and string.sub(path, #USER + 1)
    if own then return files[own] and assert(_G.load(files[own], "@" .. path)) or nil end
    return load(path, mode)
  end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  local outer = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  local w
  if STOPS or FAULT then
    -- The second half of a theme load, stopped at the instruction limit in its snapshot as often as that: each try moves the count.
    local Derived, seen = _G.rfsuite.require("widgets/dashboard/derived.lua"), nil
    local build = Derived.build
    Derived.build = function(...)
      local tries = (outer.createdLater or outer)._themeSourcesTries
      local new = tries ~= nil and tries ~= seen
      seen = tries
      if new and FAULT then FAULT = nil; error("a fault", 0) end
      if new and STOPS and STOPS > 0 then STOPS = STOPS - 1; error("CPU limit", 0) end
      return build(...)
    end
  end
  local function pass(n) for _ = 1, n do clock = clock + 10; main.refresh(outer, nil, nil); w = outer.createdLater or outer end end
  pass(300)
  if ground then ground(w, pass) end
  local r = { ground = w.flightMode, shownBefore = w._themeShown, faults = next(w._jobFaults) ~= nil }
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 1, 2, 900, 20
  pass(50)
  r.armed = w.flightMode
  local loads, builds = LOADS.one or 0, BUILDS
  for i = #read, 1, -1 do read[i] = nil end
  local alerts = w.state.alerts
  Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 4, 1700, 45
  pass(50)
  r.mode, r.shown, r.built, r.files = w.flightMode, w._themeShown, w.built, table.concat(read, " ")
  r.loads, r.builds, r.other, r.newAlerts = (LOADS.one or 0) - loads, BUILDS - builds, LOADS.other or 0, w.state.alerts ~= alerts
  r.faultsLeft, r.settled = next(w._jobFaults) ~= nil, w._partsFailedAtLoad == _G.rfsuite.partsFailed
  r.low = w.state.themeConfig.v_min
  r.sources, r.key = table.concat(w.boxSources or {}, ","), w.state.themePhase
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 0, 0, 0, 0
  pass(80)
  r.landed, r.otherLanded = w.flightMode, LOADS.other or 0
  return r
end

local function control(r, name, shown)
  check(r.ground == "preflight" and r.armed == "armed" and r.mode == "inflight" and r.landed == "postflight", name .. ": the flight was flown (control)",
    table.concat({ r.ground, r.armed, r.mode, r.landed }, " "))
  check(r.shown == shown and r.built == true, name .. ": the theme's screen stands in flight", tostring(r.shown) .. " " .. tostring(r.built))
end

for _, name in ipairs({ "deck", "grid", "urban" }) do
  local r = fly("system/" .. name, {})
  control(r, name, "system/" .. name)
  check(r.files == "", name .. ": nothing of the theme is read as the flight begins", r.files)
  check(r.newAlerts, name .. ": the announcements' levels are taken again then")
  local link = assert(loadScript("/SCRIPTS/RFSUITE/core/widgets/dashboard/theme_views/linkview.lua"))(name)
  check(link.renderKey(nil, { alerts = { tpwr = { max = 250 } } }) ~= link.renderKey(nil, { alerts = { tpwr = { max = 1000 } } }),
    name .. ": an open link page is built again for another maximum of the transmitter power")
end

local FILES = { ["one.lua"] = ONE, ["other.lua"] = OTHER }
local function files(air, word) local t = { ["init.lua"] = init(air, word) }; for k, v in pairs(FILES) do t[k] = v end; return t end

local r = fly("user/mine", files("one.lua", true))
control(r, "one file, with the word", "user/mine")
check(r.loads == 0 and r.builds == 0 and r.key == "preflight", "one file, with the word: neither loaded nor built again", r.loads .. " " .. r.builds .. " " .. r.key)
check(r.otherLanded == 1, "one file, with the word: the landing loads its own file", r.otherLanded)

-- The way of a theme that draws its flight from the same file.
r = fly("user/mine", files("one.lua", false))
control(r, "one file, without the word", "user/mine")
check(r.loads == 1 and r.builds >= 1 and r.sources == "rpm", "one file, without the word: loaded and built again, with the readings of the flight",
  r.loads .. " " .. r.builds .. " " .. r.sources)

r = fly("user/mine", files("other.lua", true))
control(r, "two files, with the word", "user/mine")
check(r.other == 1 and r.sources == "current", "two files, with the word: the file for the flight is loaded", r.other .. " " .. r.sources)

r = fly("user/mine", files("one.lua", true), function() local n = 0; BREAK = function() n = n + 1; return n == 1 end end)
control(r, "Default stands in on the ground", "user/mine")
check(r.shownBefore == "system/default" and r.loads == 1, "Default stands in on the ground: the start of the flight is another try", tostring(r.shownBefore) .. " " .. r.loads)

r = fly("user/mine", files("one.lua", true), function() BREAK = function() return true end end)
control(r, "a file that never loads", "system/default")
check(r.key == "inflight" and r.loads == 1, "a file that never loads: Default shows its screen for the flight", tostring(r.key) .. " " .. r.loads)

r = fly("user/mine", files("one.lua", true), function() local n = 0; BREAK = function(what) if what == "sources" then n = n + 1 end; return what == "sources" and n == 1 end end)
control(r, "readings that failed on the ground", "user/mine")
check(r.loads == 1 and r.sources == "rpm", "readings that failed on the ground: the start of the flight asks again", r.loads .. " " .. r.sources)

r = fly("user/mine", files("one.lua", true), function() RAISE = function() return BUILDS <= 3 end end)
control(r, "a build that raised on the ground", "user/mine")
check(r.faults and r.loads == 1 and r.builds >= 1, "a build that raised on the ground: the start of the flight is another try",
  tostring(r.faults) .. " " .. r.loads .. " " .. r.builds)

-- A view over the theme counts under its own name.
r = fly("system/deck", {}, nil, function(w) w._jobFaults.deck_link = 3 end)
control(r, "a view given up on the ground", "system/deck")
check(r.faults and not r.faultsLeft, "a view given up on the ground: the start of the flight gives it its tries back")

-- One given up at its first fault leaves no count of a build, and is refused until the theme is loaded again.
local refused
r = fly("system/deck", {}, nil, function(w)
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  Views.register(w, { { id = "deck_link", load = function() return nil end } })
  refused = Views.find(w, "deck_link")
  Views.load(w, refused)
end)
control(r, "a view that did not load", "system/deck")
check(refused.failed == true and r.files ~= "", "a view that did not load: the start of the flight is another try", tostring(refused.failed) .. " " .. r.files)

-- So is the theme's look for the views in detail, for which the suite's own stands in.
local tiles = files("one.lua", true)
tiles["init.lua"] = string.gsub(tiles["init.lua"], "inflightStays = true", 'inflightStays = true, look = "look.lua", fullscreen = "theme"')
for _, case in ipairs({ { "a look that loads", "return function() return {} end", true }, { "a look that does not load", nil, false },
    { "a look that raises", "return function() error('a fault', 0) end", false } }) do
  local name, there = case[1], case[3]
  tiles["look.lua"] = case[2]
  local seen
  r = fly("user/mine", tiles, nil, function(w)
    local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
    w.refresh(w, 0, nil)
    local entry = w._viewOnDemand(w, "detail_telemetry", Views.registry(w))
    seen = entry ~= nil and entry.load() ~= nil
  end)
  control(r, name, "user/mine")
  check(seen == true and (r.loads == 0) == there, name .. ": the start of the flight " .. (there and "loads nothing" or "is another try"),
    tostring(seen) .. " " .. r.loads)
end

-- Any part that the suite's loader does not get: a helper of a view, the layout of a theme.
r = fly("system/deck", {}, nil, function() _G.rfsuite.require("widgets/dashboard/not_there.lua") end)
control(r, "a part that is not there", "system/deck")
check(r.files ~= "" and r.settled, "a part that is not there: the start of the flight is another try, and one only", r.files .. " " .. tostring(r.settled))

-- A call that was stopped at the instruction limit, wherever that was taken for nothing: the radio tells it in the next one.
for _, used in ipairs({ 100, 101 }) do
  r = fly("system/deck", {}, nil, function(w)
    local usage = _G.getUsage
    _G.getUsage = function() return used end
    w.refresh(w, nil, nil)
    _G.getUsage = usage
  end)
  control(r, "a call at " .. used .. " percent", "system/deck")
  check((r.files == "") == (used < 101), "a call at " .. used .. " percent: the start of the flight " .. (used < 101 and "loads nothing" or "is another try"), r.files)
end

-- Off the screen the radio tells nobody what a call used.
r = fly("system/deck", {}, nil, function(w) w.background(w) end)
control(r, "a pass off the screen", "system/deck")
check(r.files ~= "" and r.settled, "a pass off the screen: the start of the flight loads, and the next one need not", r.files .. " " .. tostring(r.settled))

-- The cell limits were not known as the theme was loaded, and were read since: 3.5 V for the lowest cell instead of the fallback's 3.3 V.
for _, limit in ipairs({ 3.3, 3.5 }) do
  local before
  r = fly("system/urban", {}, nil, function(w, pass)
    local config = { batteryCellCount = 6, vbatmincellvoltage = 3.3, vbatmaxcellvoltage = 4.2 }
    _G.rfsuite.session.batteryConfig, _G.rfsuite.session.battery_config = config, config
    w._themeReloadPending = true
    pass(30)
    before = w.state.themeConfig.v_min
    config.vbatmincellvoltage = limit
  end)
  local name = "a lowest cell of " .. limit .. " V read after the load"
  control(r, name, "system/urban")
  check(math.abs(before - 19.8) < 0.01 and math.abs(r.low - 6 * limit) < 0.01, name .. ": the flight has the bounds of it", before .. " " .. r.low)
  check(r.files == "", name .. ": taken over as they are read, so the start of the flight loads nothing", r.files)
end

-- A view whose readings could not be asked for.
r = fly("system/deck", {}, nil, function(w)
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  local view = { build = function(nodes) nodes[1] = { type = "label", x = 0, y = 0, text = "view" } end, sources = function() error("a fault", 0) end }
  w.refresh(w, 0, nil)
  Views.register(w, { { id = "deck_link", load = function() return view end } })
  Views.navigate(w, "openView:deck_link")
  for _ = 1, 6 do w.refresh(w, 0, nil) end
  refused = w._viewSourcesMemo
end)
control(r, "a view's list of readings", "system/deck")
check(refused ~= nil and r.files ~= "", "a view's list of readings that failed: the start of the flight is another try", tostring(refused) .. " " .. r.files)

-- The second half of the load, which collects the readings, is tried three times where it is stopped.
for _, case in ipairs({ { 2, "stopped twice, then collected", true }, { 3, "stopped three times", false } }) do
  r = fly("system/deck", {}, function() STOPS = case[1] end)
  control(r, "readings " .. case[2], "system/deck")
  check(STOPS == 0 and (r.files == "") == case[3], "readings " .. case[2] .. ": the start of the flight " .. (case[3] and "loads nothing" or "is another try"),
    STOPS .. " stops left; " .. r.files)
end

r = fly("system/deck", {}, function() FAULT = true end)
control(r, "readings with one fault", "system/deck")
check(FAULT == nil and r.files ~= "", "readings with one fault: the start of the flight is another try", tostring(FAULT) .. " " .. r.files)

-- The same for a theme of tiles: its list is asked for its readings, and again for the scene, where a fault leaves the scene empty.
for _, at in ipairs({ 0, 2 }) do
  CALLS = 0
  r = fly("user/mine", { ["init.lua"] = init("one.lua", true), ["other.lua"] = OTHER,
    ["one.lua"] = 'LOADS.one = (LOADS.one or 0) + 1 return { layout = { cols = 1, rows = 1 }, boxes = function() CALLS = CALLS + 1 if CALLS == ' .. at
      .. ' then error("a fault", 0) end return { { col = 1, row = 1, type = "text", source = "voltage" } } end }' })
  local name = at == 0 and "tiles" or "tiles that failed for the scene"
  control(r, name, "user/mine")
  check((r.loads == 0) == (at == 0), name .. ": the start of the flight " .. (at == 0 and "loads nothing" or "is another try"), r.loads .. " " .. CALLS)
end

Stubs.releaseCard()
say(string.format("flight start load: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
