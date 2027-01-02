-- A pilot's theme with a file or function that never ends, or with a broken one, in every state the dashboard is looked at: the
-- widget goes on working, the full screen has its menu, and the picture is the one that stood there while every theme was
-- loaded as the dashboard is created (theme_stopped_states_expected.lua, recorded with --record).
-- EdgeTX stops it at the instruction limit, once in a call; behind that the call runs without a limit, so the same function
-- run a second time in that call would never come back. Here every such function raises the limit the first time in a call, and a
-- second time counts as a hang.
-- For 15 s in the zone and in full screen (the menu, the theme where it asks for that, the battery question), on the ground and in the air: the
-- working ticks, the runs of the announcements and the requests to the flight controller are held to FLOOR.
--   lua5.3 bin/dashboard/verify_theme_stopped_states.lua [--table]          everything, two processes at a time
--   lua5.3 bin/dashboard/verify_theme_stopped_states.lua --part <1 to 3> [--table | --record]
local PARTS = 3
local part = arg and arg[1] == "--part" and assert(tonumber(arg[2])) or nil
local table_ = arg and (arg[1] == "--table" or arg[3] == "--table")
local record = arg and arg[3] == "--record"
if part == nil then
  local failed = 0
  for first = 1, PARTS, 2 do
    local running = {}
    for i = first, math.min(first + 1, PARTS) do
      running[#running + 1] = assert(io.popen("lua5.3 bin/dashboard/verify_theme_stopped_states.lua --part " .. i .. (table_ and " --table" or "") .. " 2>&1"))
    end
    for _, run in ipairs(running) do
      io.write(run:read("a"))
      if not run:close() then failed = failed + 1 end
    end
  end
  print(string.format("theme stopped states: %d parts, %d failed", PARTS, failed))
  os.exit(failed == 0 and 0 or 1)
end
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print
local USER = "/SCRIPTS/RFSUITE/user/dashboard/mine/"
local PASSES = 150

local BOX = "{ type = 'text', subtype = 'telemetry', source = 'voltage', col = 1, row = 1 }"
local function screen(over)
  local t = { layout = "{ cols = 1, rows = 1 }", boxes = "{ " .. BOX .. " }" }
  for k, v in pairs(over or {}) do t[k] = v end
  local out = {}
  for k, v in pairs(t) do if v ~= "" then out[#out + 1] = k .. " = " .. v end end
  return "return { " .. table.concat(out, ", ") .. " }"
end
local FN = "function() ENDLESS() end"
-- Stopped where the load asks for the list, beside a tick's other work, and fine where the scene is built from it.
local IN_TICK = "function() if not BUILDING() then ENDLESS() end return { " .. BOX .. " } end"
local FREE = { layout = "", boxes = "", build = "function(zone) return { { type = 'label', x = 0, y = 0, text = 'mine' } } end" }
local INIT = "return { name = 'Mine', preflight = 'ground.lua', inflight = 'air.lua', postflight = 'ground.lua' }"
local function free(over) local t = {}; for k, v in pairs(FREE) do t[k] = v end; for k, v in pairs(over) do t[k] = v end; return screen(t) end
-- What never ends, or is broken: init.lua, the screens, the view. `broken`: nothing in it runs without an end.
local CASES = {
  { "nothing", {} },
  -- Shipped themes, which the creation leaves to the first ticks: the same pictures as well.
  { "shipped deck", { theme = "system/deck", broken = true } },
  { "shipped @kse5", { theme = "system/@kse5", broken = true } },
  { "init.lua", { init = "ENDLESS()" } },
  { "screen file", { file = "ENDLESS()" } },
  { "boxes", { file = screen({ boxes = FN }) } },
  { "boxes in the tick", { file = screen({ boxes = IN_TICK }) } },
  { "header_boxes in the tick", { file = screen({ header_layout = "{ cols = 1, rows = 1 }", header_boxes = IN_TICK }) } },
  { "draws itself, boxes", { file = free({ boxes = FN }) } },
  { "draws itself, boxes and sources", { file = free({ boxes = FN, sources = "function() return { 'voltage' } end" }) } },
  { "init.lua once", { init = "if not ONCE then ONCE = true; ENDLESS() end " .. INIT } },
  { "screen file once", { file = "if not ONCE then ONCE = true; ENDLESS() end " .. screen() } },
  { "layout", { file = screen({ layout = FN }) } },
  { "bgcolor", { file = screen({ layout = "{ cols = 1, rows = 1, bgcolor = " .. FN .. " }" }) } },
  { "header_boxes", { file = screen({ header_layout = "{ cols = 1, rows = 1 }", header_boxes = FN }) } },
  { "header_layout", { file = screen({ header_layout = FN, header_boxes = "{ " .. BOX .. " }" }) } },
  { "header_boxes and renderKey", { file = free({ header_boxes = FN, renderKey = FN }) } },
  { "header_boxes and sources", { file = screen({ header_layout = "{ cols = 1, rows = 1 }", header_boxes = FN, sources = FN }) } },
  { "sources", { file = screen({ sources = FN }) } },
  { "build", { file = free({ build = FN }) } },
  { "renderKey", { file = free({ renderKey = FN }) } },
  { "broken entry", { file = screen({ boxes = "{ 5 }" }), broken = true } },
  { "broken entry in the air", { file = screen({ boxes = "{ 5 }" }), ground = screen(), broken = true } },
  { "broken header entry", { file = screen({ header_boxes = "{ 5 }" }), broken = true } },
  { "broken boxes function", { file = screen({ boxes = "function() error('a fault', 0) end" }), broken = true } },
  { "broken init.lua", { init = "error('a fault', 0)", broken = true } },
  { "broken screen file", { file = "error('a fault', 0)", broken = true } },
  { "no theme module", { file = "return 5", broken = true } },
  { "view file", { file = free({}), views = true, view = "ENDLESS()" } },
  { "view build", { file = free({}), views = true, view = "return { build = " .. FN .. " }" } },
  { "view sources", { file = free({}), views = true, view = "return { sources = " .. FN .. ", build = " .. FREE.build .. " }" } },
  -- The file a theme is run by where its init.lua names none.
  { "init.lua, and a widget.lua", { init = "ENDLESS()", widget = "ENDLESS()" } },
  { "view renderKey", { file = free({}), views = true, view = "return { renderKey = " .. FN .. ", build = " .. FREE.build .. " }" } },
}
local PLACES = { { "zone" }, { "menu", full = true }, { "theme", full = true, mode = "theme" },
  -- Full screen opened with a question for the battery waiting. Asked on the ground only.
  { "battery", full = true, ask = true } }

--- One case in one place. `also(main, widget, pass, clock)` takes the place of the count, for the checks at the end.
local function run(case, place, air, also)
  Stubs.clearCard()
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
    ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1, ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 0, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
    ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end
  _G.print = function() end
  local clock = { at = 450 }
  _G.getTime = function() return clock.at end
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, 'return {\n  dashboard = { theme_preflight = "' .. (case.theme or "user/mine") .. '", standby_intro_seen = true },\n}\n-- generation 1 \n')
  io.close(file)
  _G.RUNS = 0
  local left, r = true, { calls = 0, hangs = 0, reads = 0, behind = 0, both = 0 }
  _G.ENDLESS = function()
    r.calls = r.calls + 1
    if left then left = false; error("CPU limit", 0) end
    r.hangs = r.hangs + 1
    if table_ then r.trace = r.trace or debug.traceback("", 2) end
    error("a second run in one call: this would hang", 0)
  end
  _G.ONCE = nil
  _G.BUILDING = function() return string.find(debug.traceback("", 2), "dashboard/engine.lua", 1, true) ~= nil end
  local views = case.views and ", views = { { id = 'mine', module = 'view.lua', where = 'both', openWhen = function() return true end } }" or ""
  local init = "return { name = 'Mine', preflight = 'ground.lua', inflight = 'air.lua', postflight = 'ground.lua'"
    .. (place.mode and ", fullscreen = 'theme'" or "") .. views .. " }"
  local planted = { [USER .. "init.lua"] = case.init or init, [USER .. "ground.lua"] = case.ground or case.file or screen(), [USER .. "air.lua"] = case.file or screen(),
    [USER .. "view.lua"] = case.view, [USER .. "widget.lua"] = case.widget }
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    if planted[path] then return assert(_G.load(planted[path], "@" .. path)) end
    return load(path, mode)
  end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  left = true
  local widget = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  local inner = function() return widget.createdLater or widget end
  local ticks, alerts, requests, held = 0, 0, 0, 0
  -- With nothing to ask, the link's own work on a tick stands for the requests: it is what sends them and takes the answers.
  local Msp = rfsuite.require("tasks/msp/runtime.lua")
  local tick = Msp.tick
  Msp.tick = function(...) requests = requests + 1; return tick(...) end
  local Audio = rfsuite.require("lib/audio.lua")
  local process = Audio.process
  Audio.process = function(...) alerts = alerts + 1; return process(...) end
  local function pass(event)
    clock.at = clock.at + 10
    left = true
    local before, readAt = inner()._lastLogicTick, inner()._lastTelemetryReadAt
    main.refresh(widget, event, nil)
    if inner()._lastLogicTick ~= before then
      ticks = ticks + 1
      -- What the setup of in-flight tuning keeps its dearest step off.
      local read, behind = inner()._readLastTick == true, inner()._readTickBefore == true
      -- A read made up for is dated back to the tick it was due in, so it shows by the date having moved.
      if read ~= (inner()._lastTelemetryReadAt ~= readAt) then r.both = r.both + 1 end
      if read then r.reads = r.reads + 1 end
      if behind then r.behind = r.behind + 1 end
    end
    if (inner()._cpuBackoffUntil or 0) > clock.at / 100 then held = held + 1 end
  end
  local function count(n, event)
    ticks, alerts, requests, held = 0, 0, 0, 0
    for _ = 1, n do pass(event) end
    return { ticks, alerts, requests, held }
  end
  if also then return also(main, inner, pass, clock) end
  r.start = count(300, nil)
  if air then
    -- Armed, five seconds of spooling up, and the flight: its screen is loaded inside the count.
    Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 1, 2, 900, 20
    for _ = 1, 50 do pass(place.full and 0 or nil) end
    Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 4, 1700, 45
  end
  if place.ask then inner().state.batteryPick.openRequest = { disarmAt = inner().state.lastDisarmAt } end
  r.after = count(PASSES, place.full and 0 or nil)
  r.view = inner()._viewId
  r.kind, r.menu = inner()._treeKind, 0
  local function words(node, depth)
    if type(node) ~= "table" or depth > 8 then return end
    if type(node.text) == "string" and #node.text > 2 then r.menu = r.menu + 1 end
    for _, child in pairs(node) do if type(child) == "table" then words(child, depth + 1) end end
  end
  local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees]
  words(tree, 0)
  r.nodes = type(tree) == "table" and #tree or 0
  local readings = {}
  for i, name in ipairs(inner().boxSources or {}) do readings[i] = name end
  table.sort(readings)
  r.readings = table.concat(readings, ",")
  r.mode, r.shown, r.ready, r.built = inner().flightMode, inner()._themeShown, inner().connectionReady, inner().built
  return r
end

-- Ticks, announcements and link work in the 150 calls, held to what the dashboard did before it loaded its themes in steps.
-- Lower where the scene itself is stopped: three times, each with a hold-back of 1.2 s, then "Dashboard error" stands. A key that
-- never ends is asked for in every call, before the scene and behind it; that has been so all along.
local FULL, THREE_STOPS, EVERY_CALL = { 118, 88, 118 }, { 90, 68, 90 }, { 12, 12, 12 }
-- On the ground the telemetry read and the announcements take turns where the calls are half a second or more apart, as behind
-- each hold-back: at most half the announcements then.
local ON_THE_GROUND = { [THREE_STOPS] = { 90, 67, 90 }, [EVERY_CALL] = { 12, 6, 12 } }
-- One call more for the scene, or for its error.
local ONE_CALL = { 117, 87, 117 }
-- A view is read in a call of its own, so one tick less.
local VIEW_READ = { 89, 67, 89 }
local FLOOR = { ["header_boxes and renderKey"] = EVERY_CALL, boxes = THREE_STOPS, ["broken entry in the air"] = ONE_CALL, ["broken header entry"] = ONE_CALL, ["shipped @kse5"] = ONE_CALL, layout = THREE_STOPS, build = THREE_STOPS, ["view build"] = VIEW_READ, renderKey = EVERY_CALL, ["view renderKey"] = EVERY_CALL }
local EXPECTED = {}
if not record then EXPECTED = assert(loadfile("bin/dashboard/theme_stopped_states_expected.lua"))() end
local HANGS = { ["init.lua, menu, air"] = 1, ["init.lua, theme, air"] = 1,
  ["init.lua, and a widget.lua, menu, air"] = 1, ["init.lua, and a widget.lua, theme, air"] = 1, ["header_boxes and renderKey, zone, air"] = 1, ["header_boxes and renderKey, theme, air"] = 1 }
for _, place in ipairs({ "zone", "menu", "theme", "battery" }) do
  HANGS["header_boxes and sources, " .. place .. ", ground"], HANGS["header_boxes and sources, " .. place .. ", air"] = 1, 2
end
local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
end
for index, case in ipairs(CASES) do
  if index % PARTS + 1 == part then
  for _, place in ipairs(PLACES) do
    for _, air in ipairs(place.ask and { false } or { false, true }) do
      local label = string.format("%s, %s, %s", case[1], place[1], air and "air" or "ground")
      local r = run(case[2], place, air)
      local floor = FLOOR[case[1]] or FULL
      check(r.ready and (r.mode == "inflight") == air or floor == EVERY_CALL, label .. ": the phase is reached (control)", r.mode)
      -- A view is asked for its readings in full screen only, a header without a layout and the menu's scene not at all.
      check(case[1] == "nothing" or case[2].broken or r.calls > 0 or case[1] == "view sources" and not place.full, label .. ": it was run (control)", r.calls)
      -- A screen file that is always stopped is asked for three times in the first load, and once more where the flight begins.
      if case[1] == "screen file" then check(r.calls == (air and 4 or 3), label .. ": it is asked for three times, and once for the flight", r.calls) end
      -- So is an init.lua, which the dashboard in the zone has no other use for.
      if case[1] == "init.lua" and not place.full and not air then check(r.calls == 3, label .. ": it is asked for three times", r.calls) end
      -- The quick menu where the theme does not ask for the full screen, or has no init.lua that says so. A view of the theme's
      -- own opens over it.
      -- A view of the theme's own that is always open lies over the question.
      if place.ask and floor ~= EVERY_CALL and not case[2].views then check(r.view == "battery_pick" and r.built and r.menu > 0, label .. ": the question stands", r.view) end
      if place.full and not place.ask and not case[2].theme and not case[2].views and (place.mode == nil or case[2].init) and floor ~= EVERY_CALL then
        check(r.kind == "menu" and r.built and r.menu > 0, label .. ": the menu stands", tostring(r.kind) .. ", " .. r.menu .. " texts")
      end
      if case[1] == "nothing" then
        check(r.reads > 10 and r.behind > 10 and r.both == 0, label .. ": the ticks that read are marked, and the ones behind them", r.reads .. " " .. r.behind .. " " .. r.both)
      end
      if not air then floor = ON_THE_GROUND[floor] or floor end
      check(r.after[1] >= floor[1] and r.after[2] >= floor[2] and r.after[3] >= floor[3], label .. ": the widget goes on working",
        string.format("%d ticks, %d announcements, %d link work, at least %d %d %d", r.after[1], r.after[2], r.after[3], floor[1], floor[2], floor[3]))
      -- What stands: the kind of the drawn screen and its nodes, the theme, the view; and none of its readings is lost.
      local picture = string.format("%s %d %s %s %s", tostring(r.kind), r.nodes, tostring(r.shown), tostring(r.view), tostring(r.built))
      if record then
        say(string.format("  [%q] = { %q, %q },", label, picture, r.readings))
      else
        local before = EXPECTED[label] or {}
          check(picture == before[1], label .. ": the picture is the one from before", picture .. ", before: " .. tostring(before[1]))
          local lost = {}
          for name in string.gmatch(before[2] or "?", "[^,]+") do
            if not string.find("," .. r.readings .. ",", "," .. name .. ",", 1, true) then lost[#lost + 1] = name end
          end
          check(#lost == 0, label .. ": no reading is lost", table.concat(lost, ","))
      end
      -- Two that never end, one behind the other in a call: known, and not more often than before.
      check(r.hangs <= (HANGS[label] or 0), label .. ": nothing that never ends runs behind a stop in the same call", r.hangs)
      if table_ then
        say("  " .. tostring(r.kind) .. " " .. r.menu .. " view " .. tostring(r.view))
        say(string.format("%-40s ticks %3d alerts %3d requests %3d held %3d | start %3d %3d %3d %3d | runs %3d hangs %d | %s %s ready %s built %s", label,
          r.after[1], r.after[2], r.after[3], r.after[4], r.start[1], r.start[2], r.start[3], r.start[4], r.calls, r.hangs,
          tostring(r.mode), tostring(r.shown), tostring(r.ready), tostring(r.built)))
        if r.trace then for line in string.gmatch(r.trace, "[^\n]+") do if string.find(line, "src/", 1, true) then say("      " .. line) end end end
      end
    end
  end
  end
end
-- Full screen reads init.lua as well. While a stopped one is still to be asked for again, it does not: one without an end would
-- meet no limit the second time in a call.
if part == 1 and not record then
  for open = 1, 6 do
    run({ init = "RUNS = RUNS + 1; ENDLESS()" }, { "menu", full = true }, false, function(_, inner, pass)
      local most, all = 0, 0
      for i = 1, 60 do
        _G.RUNS = 0
        pass(i >= open and 0 or nil)
        most, all = math.max(most, _G.RUNS), all + _G.RUNS
      end
      check(most == 1 and all == 4 and inner()._themeShown == "system/default",
        "full screen opened in pass " .. open .. " of the first load: a stopped init.lua is run once in a call, three times for the load and once for full screen",
        most .. " " .. all .. " " .. tostring(inner()._themeShown))
    end)
  end
  -- Nor for a key of the theme before, which opens a view that asks the init.lua of the one to come. Pressed in each call around the
  -- change in turn.
  local opened = 0
  _G.EVT_MODEL_BREAK = _G.EVT_MODEL_BREAK or 4711
  for press = 0, 12 do
    local before = "if not NEXT then return { name = 'Mine', preflight = 'ground.lua', inflight = 'air.lua', postflight = 'ground.lua',"
      .. " fullscreen = 'theme', keys = { mdl = 'openView:detail_battery' } } end RUNS = RUNS + 1; ENDLESS()"
    _G.NEXT = nil
    run({ init = before }, { "theme", full = true, mode = "theme" }, false, function(_, inner, pass)
      for _ = 1, 300 do pass(0) end
      if press == 0 then
        pass(_G.EVT_MODEL_BREAK)
        for _ = 1, 5 do pass(0) end
        opened = inner()._viewId == "detail_battery" and 1 or 0
        return
      end
      _G.NEXT = true
      -- Another theme by its path, whose files are the same ones here.
      inner()._themeFolder, inner()._themeFolderPath, inner().themePath = "other", nil, "user/other"
      local most, all = 0, 0
      for i = 1, 60 do
        _G.RUNS = 0
        pass(i == press and _G.EVT_MODEL_BREAK or 0)
        most, all = math.max(most, _G.RUNS), all + _G.RUNS
      end
      check(most == 1 and all >= 4 and inner()._themeShown == "system/default",
        "a view opened by a key in pass " .. press .. " of a change of theme: a stopped init.lua is run once in a call", most .. " " .. all .. " " .. tostring(inner()._themeShown))
    end)
    _G.NEXT = nil
  end
  check(opened == 1, "the key opens the view where no theme changes (control)", opened)
  -- A view that is open stays so where the screen file of the theme to come is stopped once: its init.lua can be read.
  run({ init = "return { name = 'Mine', preflight = 'ground.lua', inflight = 'air.lua', postflight = 'ground.lua', fullscreen = 'theme',"
    .. " keys = { mdl = 'openView:detail_battery' } }", ground = "if NEXT then NEXT = nil; ENDLESS() end " .. screen() },
    { "theme", full = true, mode = "theme" }, false, function(_, inner, pass)
      _G.NEXT = nil
      for _ = 1, 300 do pass(0) end
      pass(_G.EVT_MODEL_BREAK)
      for _ = 1, 5 do pass(0) end
      local before = inner()._viewId
      _G.NEXT = true
      inner()._themeFolder, inner()._themeFolderPath, inner().themePath = "other", nil, "user/other"
      for _ = 1, 60 do pass(0) end
      check(before == "detail_battery" and _G.NEXT == nil and inner()._viewId == before and inner()._themeShown == "user/mine",
        "an open view stays through a change of theme whose screen file is stopped once",
        tostring(before) .. " " .. tostring(_G.NEXT) .. " " .. tostring(inner()._viewId) .. " " .. tostring(inner()._themeShown))
    end)
end
Stubs.releaseCard()
if record then os.exit(0) end
say(string.format("stopped states, part %d: %d checks, %d failures", part, checks, failures))
os.exit(failures == 0 and checks > 100 and 0 or 1)
