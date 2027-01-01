-- A theme is loaded on the dashboard's logic ticks: its module on one, its tile choices and readings on a later one. EdgeTX
-- stops a call at its instruction limit wherever that falls. Stopped at any point of the calls that load a theme, the radio
-- just switched on or the theme changed in the settings, the dashboard has the same theme with the same tiles and readings a
-- while later as one that was not stopped. A load that is stopped every time is tried three times, one with a fault once, and a
-- screen stands with the theme all the same.
--   lua5.3 bin/dashboard/verify_theme_load_stopped.lua [<instructions between two stops> [--verbose]]
-- The limit is raised once in a call, the innermost pcall takes it, and the rest of the call runs on; the stops here do the same.
local STRIDE = tonumber(arg and arg[1]) or 611
local VERBOSE = arg and arg[2] == "--verbose"
-- The theme the radio starts with, and the one it is changed to. Both have a tile whose reading the pilot has chosen.
-- user/srb-rc is a pilot's own, read from the folder of the tests.
local CASES = { { "system/deck", "system/grid" }, { "system/@kse5", "user/srb-rc" }, { "user/srb-rc", "system/default" } }
local USER = "/SCRIPTS/RFSUITE/user/dashboard/"
-- Refreshes looked at for a stop, from the start and from the change on; and those behind them: six seconds, since a sensor
-- whose search was stopped is searched again a few seconds later.
local WATCHED, CHANGE_AT, PASSES = 8, 30, 60
local EDGE = 40 -- the entry point's own first and last instructions, outside its pcall
-- A theme's init.lua is some forty instructions, which the stops above can step over: those of a pilot's are stopped by themselves.
local MANIFEST, IN_MANIFEST = "srb-rc/init.lua", 5
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print

local atStart = {}
for name in pairs(_G) do atStart[name] = true end

-- A radio just switched on: nothing of the suite in the Lua state, no link.
local function powerOn(theme)
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  Stubs.clearCard()
  Stubs.prefsStat = nil
  for _, name in ipairs({ "Vbat", "Curr", "Capa", "Bat%", "Hspd", "EscT", "TmcuT", "Thr%", "Vbec", "RQly", "1RSS", "2RSS",
    "Gov", "ARM", "ARMD", "Cel#", "TPWR", "RFMD" }) do Stubs.sensors[name] = 0 end
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, 'return {\n  dashboard = { theme_preflight = "' .. theme .. '", standby_intro_seen = true },\n}\n-- generation 1 \n')
  io.close(file)
  _G.rfsuite = nil
  local clock = { at = 450 }
  _G.getTime = function() return clock.at end
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    if string.sub(path, 1, #USER) == USER then path = "bin/themes/fixtures/" .. string.sub(path, #USER + 1) end
    return load(path, mode)
  end
  return clock
end

local function keys(t)
  local list = {}
  for k in pairs(t or {}) do list[#list + 1] = tostring(k) end
  table.sort(list)
  return table.concat(list, ",")
end

-- Every tile with what it shows, as the scene is built from it.
local function tiles(w)
  local boxes = w.theme and w.theme.boxes
  if type(boxes) == "function" then boxes = boxes(nil, w.state) end
  local list = {}
  for _, box in ipairs(type(boxes) == "table" and boxes or {}) do
    list[#list + 1] = tostring(box.source) .. "/" .. tostring(box.stattype) .. "/" .. tostring(box.title)
  end
  return table.concat(list, " ")
end

local function picture(w)
  w = type(w) == "table" and w.createdLater or w
  if type(w) ~= "table" or w.createError then return "message" end
  return table.concat({ "theme " .. tostring(w._themeShown) .. " " .. tostring(w.theme ~= nil) .. " " .. tostring(w.themePath),
    "phases " .. tostring(w.themeStateKey) .. " " .. keys(w.themeStateKeys), "tiles " .. tiles(w),
    "sources " .. table.concat(w.boxSources or {}, ","), "readings " .. keys(w.state.derived),
    "a screen stands " .. tostring(w.built) }, "\n")
end

local pcall = pcall
--- Switch the radio on with `theme`, change to `other` in refresh CHANGE_AT, and stop refresh `inCall` at its instruction
--- `stopAt`. `fault.text` is raised in every second half. With `only`, the instructions of that file alone are counted and stopped.
--- Answers the picture, the cost of that refresh, and where it was stopped.
local function run(theme, other, inCall, stopAt, fault, only)
  local clock = powerOn(theme)
  _G.print = function() end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  local widget = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  if fault then
    local Derived = _G.rfsuite.require("widgets/dashboard/derived.lua")
    local build = Derived.build
    Derived.build = function(...)
      -- The snapshot of a second half, and not one of the reads between and behind them: the count of tries has moved.
      local tries = (widget.createdLater or widget)._themeSourcesTries
      local new = tries ~= nil and tries ~= fault.seen
      fault.seen = tries
      if new then fault.raised = fault.raised + 1; error(fault.text, 0) end
      return build(...)
    end
  end
  local cost, at = 0, nil
  local last = (other and CHANGE_AT or 0) + WATCHED + PASSES
  for i = 1, last do
    clock.at = 450 + i * 10
    local inner = widget.createdLater or widget
    if other and i == CHANGE_AT then
      -- A table of its own, as settings read again are: the theme's path is remembered for the table it came from.
      local dashboard = {}
      for k, v in pairs(inner.preferences.dashboard) do dashboard[k] = v end
      dashboard.theme_preflight = other
      inner.preferences.dashboard = dashboard
    end
    if i == inCall then
      debug.sethook(function()
        local here = debug.getinfo(2, "S").source
        if not (string.find(here, "src/", 1, true) or string.find(here, "bin/themes/fixtures/", 1, true)) or string.find(here, "/i18n/en.lua", 1, true) then return end
        if only and not string.find(here, only, 1, true) then return end
        cost = cost + 1
        if cost == stopAt then
          at = string.gsub(here, "^@?%./", "") .. ":" .. debug.getinfo(2, "l").currentline
          error("CPU limit", 0)
        end
      end, "", 1)
    end
    pcall(main.refresh, widget, nil, nil)
    debug.sethook()
  end
  return picture(widget), cost, at
end

local failures = 0
local function check(ok, text)
  if not ok then failures = failures + 1 end
  if not ok or VERBOSE then say((ok and "ok   " or "FAIL ") .. text) end
end

for _, case in ipairs(CASES) do
  for _, other in ipairs({ false, case[2] }) do
    local from = other and CHANGE_AT or 1
    local whole = run(case[1], other)
    local name = other and (case[1] .. " changed to " .. other) or (case[1] .. " as the radio starts")
    local shown = other or case[1]
    check(string.find(whole, "theme " .. shown .. " true " .. shown, 1, true) and not string.find(whole, "readings \n", 1, true)
      and string.find(whole, "a screen stands true", 1, true), name .. ": the undisturbed dashboard has its theme (control)")
    local stops, bad, first = 0, 0, nil
    local function stopEach(call, firstAt, lastAt, step, only)
      for stopAt = firstAt, lastAt, step do
        local got, _, at = run(case[1], other, call, stopAt, nil, only)
        stops = stops + 1
        if got ~= whole then
          bad = bad + 1
          if first == nil or VERBOSE then
            first = string.format("refresh %d stopped at %s:", call, tostring(at))
            for line in string.gmatch(got, "[^\n]+") do if not string.find(whole, line, 1, true) then first = first .. "\n    " .. string.sub(line, 1, 160) end end
            if VERBOSE then say("     " .. first) end
          end
        end
      end
    end
    for call = from, from + WATCHED - 1 do
      local _, cost = run(case[1], other, call)
      stopEach(call, EDGE, cost - EDGE, STRIDE)
    end
    check(stops * STRIDE > 40000, name .. ": enough stops (control), " .. stops)
    check(bad == 0, string.format("%s: %d stops, %d leave another dashboard%s", name, stops, bad, first and ("; first " .. first) or ""))
    say(string.format("%s: %d stops in %d refreshes, %d leave another dashboard", name, stops, WATCHED, bad))
    if shown == "user/srb-rc" then
      stops, bad, first = 0, 0, nil
      for call = from, from + WATCHED - 1 do
        local _, cost = run(case[1], other, call, nil, nil, MANIFEST)
        stopEach(call, 1, cost, IN_MANIFEST, MANIFEST)
      end
      check(stops >= 5, name .. ": enough stops in its init.lua (control), " .. stops)
      check(bad == 0, string.format("%s: %d stops in its init.lua, %d leave another dashboard%s", name, stops, bad, first and ("; first " .. first) or ""))
    end
  end
  for text, times in pairs({ ["CPU limit"] = 3, ["a fault"] = 1 }) do
    local fault = { raised = 0, text = text }
    local got = run(case[1], false, nil, nil, fault)
    check(fault.raised == times, string.format("%s: a second half that always ends in '%s' is run %d times, wanted %d", case[1], text, fault.raised, times))
    check(string.find(got, "theme " .. case[1] .. " true", 1, true) and string.find(got, "a screen stands true", 1, true),
      case[1] .. ": and leaves a dashboard with its theme")
  end
end

-- The tries belong to one theme: where the one the radio starts with has been stopped twice as another is chosen, that one is asked
-- for again as well after its first stop.
do
  local clock = powerOn("user/first")
  _G.print = function() end
  local asked, load = { first = 0, second = 0 }, _G.loadScript
  _G.loadScript = function(path, mode)
    local name, file = string.match(path, "^/SCRIPTS/RFSUITE/user/dashboard/(%a+)/(%a+)%.lua$")
    if asked[name] == nil then return load(path, mode) end
    if file == "init" then return function() return { name = name, preflight = "screen.lua" } end end
    return file == "screen" and function()
      asked[name] = asked[name] + 1
      if name == "first" or asked[name] == 1 then error("CPU limit", 0) end
      return { boxes = { { type = "text", subtype = "telemetry", source = "voltage" } }, layout = { cols = 1, rows = 1 } }
    end or nil
  end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  local widget = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  local changed = false
  for i = 1, 60 do
    clock.at = 450 + i * 10
    pcall(main.refresh, widget, nil, nil)
    if asked.first == 2 and not changed then
      changed = true
      widget.preferences.dashboard = { theme_preflight = "user/second", standby_intro_seen = true }
    end
  end
  check(changed and asked.first == 2, "another theme behind two stops: it is chosen then (control), " .. asked.first)
  check(asked.second == 2 and widget._themeShown == "user/second",
    "another theme behind two stops: it has tries of its own, run " .. asked.second .. " times, shown " .. tostring(widget._themeShown))
end

-- The choices are laid over the theme's tiles in the second half. Run twice they give the tiles they gave once.
do
  powerOn("system/default")
  _G.print = function() end
  assert(loadScript("/WIDGETS/rfsuite/main.lua"))().create({ x = 0, y = 0, w = 800, h = 458 }, {})
  local Fields = _G.rfsuite.require("widgets/dashboard/fields.lua")
  local pipe = assert(io.popen("ls -1 src/rfsuite/widgets/dashboard/themes 2>/dev/null"))
  local tried, changed = 0, 0
  for name in pipe:lines() do
    local base = "src/rfsuite/widgets/dashboard/themes/" .. name .. "/"
    local init = loadfile(base .. "init.lua")
    init = init and init()
    for _, phase in ipairs({ "preflight", "inflight", "postflight" }) do
      local file = type(init) == "table" and init[phase]
      local chunk = type(file) == "string" and loadScript("/SCRIPTS/RFSUITE/core/widgets/dashboard/themes/" .. name .. "/" .. file, "t")
      local module = chunk and chunk()
      local boxes = type(module) == "table" and module.boxes
      if type(boxes) == "function" then boxes = boxes({ w = 800, h = 458 }, { fuelLevels = { low = 30, critical = 15 } }) end
      for _, box in ipairs(type(boxes) == "table" and boxes or {}) do
        local id = Fields.boxId(box)
        for _, kind in ipairs(id and Fields.catalogue(box) or {}) do
          local config = { [Fields.settingKey(phase, id)] = kind.id }
          local once = Fields.apply({ box }, phase, config)
          local twice = Fields.apply(once, phase, config)
          tried = tried + 1
          if once[1] ~= box then changed = changed + 1 end
          for k, v in pairs(once[1]) do if twice[1][k] ~= v then check(false, name .. " " .. tostring(id) .. " " .. kind.id .. ": " .. tostring(k)) end end
          for k in pairs(twice[1]) do if once[1][k] == nil then check(false, name .. " " .. tostring(id) .. " " .. kind.id .. ": " .. tostring(k)) end end
        end
      end
    end
  end
  pipe:close()
  check(tried > 100 and changed > 50, "choices laid over twice: enough tried (control), " .. tried .. ", of them changed " .. changed)
  say(string.format("choices laid over twice: %d tried, %d change a tile", tried, changed))
end

Stubs.releaseCard()
say(string.format("theme load stopped: %d failed", failures))
os.exit(failures == 0 and 0 or 1)
