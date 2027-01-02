-- The dashboard shows only what the connection that stands has sent. Offline, the real dashboard and the real MSP runtime on a
-- stubbed radio (bin/accounting/stubs):
--
--   lua5.3 bin/dashboard/verify_values_of_this_connection.lua [--verbose]
--
-- One radio model for two helicopters. The first sends everything and flies; the second, another flight controller, sends only
-- its voltage, the link and the arm state. The rows of the first stay in the radio, with their last value and not current.
--
--   other    behind the change nothing of the first one is left, in the state and on the pages of every shipped theme, in the
--            zone, in full screen and on the telemetry page;
--   first    a value never sent is a dash on a first connection, also where the radio has the row; one sent as 0 is a 0;
--   level    a battery level that was never worked out is a dash on every shipped theme, and one of 0 is a 0; the last one's is
--            neither shown nor spoken for the next one, and a flight keeps its own over a lost link;
--   phase    the last one's governor state, headspeed or throttle brings up no in-flight screen as the next one is armed;
--   kept     a link lost in flight and back moves no figure of the same flight;
--   back     a figure this connection has sent never goes back to none, wherever in a pass the link is lost. SmartFuel's own count
--            may, as the new session begins, and comes back with the next hand-over;
--   outside  a theme that is not the suite's reads 0 for a value not read, as version 1 of the theme contract says, and one
--            written for version 2 reads nil. A switch between them raises in no function of either page.
--   calls    a call that owes the second half of a theme's load makes the readings once, and what is told in it is told all the same.
--
-- Exit status: 0 green, 1 failed expectations.
local verbose = arg and arg[1] == "--verbose"
local SRC, USER = "src/rfsuite/", "/SCRIPTS/RFSUITE/user/dashboard/"
local API_DIR = SRC .. "tasks/msp/api"

local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if ok and not verbose then return end
  print((ok and "ok   " or "FAIL ") .. label .. ((not ok and detail ~= nil) and (": " .. tostring(detail)) or ""))
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local function list(folder, pattern)
  local names = {}
  for _, name in ipairs(Stubs.listDir(folder)) do if string.find(name, pattern) then names[#names + 1] = name end end
  return names
end
local apiFiles = list(API_DIR, "%.lua$")

-- Two themes of a pilot that differ in the version of the contract alone, one for version 1 that draws full screen too, one
-- whose build raises, and one whose page behind the flight does not load.
local OWN = {}
for id, contract in pairs({ one = "", two = "contract = 2, " }) do
  OWN[USER .. id .. "/init.lua"] = "return { name = 'Own', version = 1, " .. contract
    .. "preflight = 'p.lua', inflight = 'p.lua', postflight = 'p.lua' }"
end
OWN[USER .. "full/init.lua"] = "return { name = 'Own', version = 1, fullscreen = 'theme', preflight = 'p.lua', inflight = 'p.lua', postflight = 'p.lua' }"
OWN[USER .. "stuck/init.lua"] = "return { name = 'Own', version = 1, contract = 2, preflight = 'p.lua', inflight = 'p.lua', postflight = 'p.lua' }"
OWN[USER .. "stuck/p.lua"] = "return { sources = { 'voltage' }, build = function(zone, state) if state.rpm == nil then error('stuck') end return {} end }"
-- One for version 1 that draws a reading out of its sources, which the next theme does not name.
OWN[USER .. "reads/init.lua"] = OWN[USER .. "one/init.lua"]
OWN[USER .. "reads/p.lua"] = [[return { sources = { "rpm" }, build = function(zone, state)
  return { { type = "label", text = function() return string.format("reads %d rpm", state.derived.rpm) end } } end }]]
-- And one for version 2 whose every function outside a build says what it has read.
OWN[USER .. "asks/init.lua"] = [[return { name = 'Own', version = 1, contract = 2, fullscreen = 'theme', preflight = 'p.lua', inflight = 'p.lua',
  postflight = 'p.lua', views = { { id = 'own_view', module = 'v.lua', openWhen = function(state) _G.asked = 1 + (_G.asked or 0)
    _G.keyRead = _G.keyRead or state.rpm or state.derived and state.derived.rpm return state.rpm ~= nil end },
  { id = 'own_open', module = 'o.lua', openWhen = function() return _G.openOwn end },
  { id = 'own_zone', module = 'v.lua', where = 'zone', openWhen = function(state) _G.zoneAsked = 1 + (_G.zoneAsked or 0)
    _G.keyRead = _G.keyRead or state.rpm or state.derived and state.derived.rpm return false end } } }]]
OWN[USER .. "asks/v.lua"] = "return { build = function() end }"
OWN[USER .. "asks/o.lua"] = [[return { sources = function(zone, state) _G.sourced = 1 + (_G.sourced or 0)
  _G.keyRead = _G.keyRead or state.rpm or state.derived and state.derived.rpm return { "rpm" } end,
  build = function(children) children[#children + 1] = { type = "label", text = "own view" } return children end }]]
OWN[USER .. "asks/p.lua"] = [[local function ask(_, state) _G.keyRead = _G.keyRead or state.rpm or state.derived and state.derived.rpm end
return { sources = function(zone, state) ask(zone, state) return { "rpm" } end, renderKey = function(zone, state) ask(zone, state) return "asks" end,
  build = function(zone, state) if _G.raiseOnce then _G.raiseOnce = nil error("once") end ask(zone, state) return { { type = "label", text = function() return "asks " .. tostring(state.rpm) end } } end }]]
-- The battery level as the source of a box, named and by a function.
for id, contract in pairs({ boxone = "", boxtwo = "contract = 2, " }) do
  OWN[USER .. id .. "/init.lua"] = "return { name = 'Own', version = 1, " .. contract .. "preflight = 'p.lua', inflight = 'p.lua', postflight = 'p.lua' }"
  OWN[USER .. id .. "/p.lua"] = [[return { layout = { cols = 3, rows = 1 }, boxes = {
    { col = 1, row = 1, type = "text", subtype = "telemetry", source = "fuel", unit = "%", transform = "floor" },
    { col = 2, row = 1, type = "text", subtype = "telemetry", source = "smartfuel", unit = "%", transform = "floor" },
    { col = 3, row = 1, type = "text", subtype = "telemetry", source = function() return "fuel" end, unit = "%", transform = "floor" } } }]]
end
OWN[USER .. "broken/init.lua"] = "return { name = 'Own', version = 1, preflight = 'p.lua', inflight = 'p.lua', postflight = 'q.lua' }"
OWN[USER .. "broken/q.lua"] = "error('broken')"
OWN[USER .. "one/p.lua"] = [[return { sources = { "rpm" }, build = function(zone, state)
  local first = state.voltage > 0 and "volts" or "none"
  return { { type = "label", text = first }, { type = "label", text = function()
    return string.format("%d rpm %d A", state.rpm, state.current) .. " " .. state.escTemp .. " C " .. tostring(state.consumedMah) end } } end }]]
OWN[USER .. "broken/p.lua"], OWN[USER .. "full/p.lua"] = OWN[USER .. "one/p.lua"], OWN[USER .. "one/p.lua"]
OWN[USER .. "two/p.lua"] = [[return { sources = { "rpm" }, renderKey = function(zone, state)
  _G.keyRead = _G.keyRead or state.rpm or state.derived and state.derived.rpm
  return "two " .. tostring(state.rpm)
end, build = function(zone, state)
  return { { type = "label", text = "built " .. tostring(state.rpm) }, { type = "label", text = function() return "two " .. tostring(state.rpm) .. " " .. tostring(state.escTemp) end } } end }]]

-- The dashboard's files as the packager leaves them, their texts filled in.
local English = assert(loadfile(SRC .. "i18n/en.lua"))()
local function packaged(path)
  local file = io.open(SRC .. string.match(path, "core/(.+)$"), "rb")
  if file == nil then return nil end
  local text = string.gsub(file:read("a"), "@i18n%(([%w_%.]+)%)(:?[%w%(%)]*)@", function(key, upper)
    local node = English
    for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
    if type(node) ~= "string" then return nil end
    return upper == ":upper()" and string.upper(node) or node
  end)
  file:close()
  return load(text, "@" .. path)
end

local ALL = { ["Vbat"] = 24.6, ["Curr"] = 0, ["Capa"] = 0, ["Bat%"] = 100, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
  ["2RSS"] = -45, ["Vbec"] = 8.1, ["EscT"] = 30, ["Tmcu"] = 39, ["Thr%"] = 0, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1, ["Alt"] = 0.5,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }
local FLIGHT = { ["Vbat"] = 23.1, ["Curr"] = 41, ["Capa"] = 850, ["Hspd"] = 1910, ["EscT"] = 71, ["Tmcu"] = 52, ["Thr%"] = 63,
  ["Alt"] = 12.5, ["Gov"] = 4, ["Vbec"] = 7.9 }
-- What the second helicopter sends.
local FEW = { ["Vbat"] = true, ["RQly"] = true, ["1RSS"] = true, ["2RSS"] = true, ["ARM"] = true, ["ARMD"] = true, ["Cel#"] = true }
local READINGS = { rpm = "Hspd", current = "Curr", bec_voltage = "Vbec", escTemp = "EscT", mcuTemp = "Tmcu", throttlePercent = "Thr%",
  altitude = "Alt", consumedMah = "Capa", voltage = "Vbat", lq = "RQly", rss1 = "1RSS", rss2 = "2RSS" }

-- Runs `fn` with `hook` asked at each instruction, which may raise. The hook stands inside the pcall alone, or a stop just behind the
-- end of `fn` would end this test.
local function stoppable(hook, fn, ...)
  pcall(function(...)
    debug.sethook(hook, "", 1)
    fn(...)
    debug.sethook()
  end, ...)
  debug.sethook()
end

local w
local function set(values) for name, value in pairs(values) do Stubs.sensors[name] = value end end
local function pass()
  Stubs.tick()
  w.count = w.count + 1
  w.widget.refresh(w.widget, w.event, nil)
end
local function run(seconds) for _ = 1, math.ceil(seconds * 10) do pass() end end
local function settle()
  for _ = 1, 900 do
    if w.widget.connectionReady and w.widget.built and w.widget.state.fblConnected then return true end
    pass()
  end
  return false
end

-- `sends`: the only rows there are, nil for all of them. `never`: rows the radio has and never received.
local function world(theme, sends, never, noLevel)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  w = { linkUp = true, count = 0, backAt = -100, board = 0, stopped = {}, never = never or {}, noLevel = noLevel }
  for name, value in pairs(ALL) do if sends == nil or sends[name] or w.never[name] then Stubs.sensors[name] = value end end
  FC.dynamicReply = function(cmd)
    local reply = FC.replies[cmd]
    -- Two ways to have no level beside a voltage: a board that works it out itself and whose sensor for it is not there, and one
    -- without a pack capacity, where the suite has nothing to go by. "cells": one that is to count the cells itself.
    if cmd == 0x4000 and w.noLevel == "board" then return { 3, 10, 50, 40 } end
    if cmd == 32 and (w.noLevel == "capacity" or w.noLevel == "cells") and reply then
      local bare, cells = {}, w.noLevel == "cells"
      for i = 1, #reply do
        local none = cells and (i == 3 or i >= 28 and i <= 33) or not cells and (i <= 2 or i >= 14 and i <= 25)
        bare[i] = none and 0 or reply[i]
      end
      return bare
    end
    if cmd ~= 160 or w.board == 0 or reply == nil then return reply end
    local other = {}
    for i = 1, #reply do other[i] = reply[i] end
    other[1] = (other[1] + w.board) & 0xFF
    return other
  end
  local push = Stubs.onPush
  Stubs.onPush = function(frameType, payload)
    if not w.linkUp then return true end
    return push(frameType, payload)
  end
  _G.getRSSI = function() return w.linkUp and 90 or 0, 45, 42 end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    if Stubs.sensors[name] ~= nil and (not w.linkUp or w.never[name]) then return 0 end
    return stubValue(name)
  end
  -- Every row is an old one until it is received again, two passes behind the link.
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil or w.never[name] then return nil end
    local current = w.linkUp and w.count - w.backAt >= 2 and not w.stopped[name]
    return value, current, current
  end
  local real = _G.loadScript
  _G.loadScript = function(path, ...)
    if OWN[path] then return load(OWN[path], "@" .. path) end
    if string.find(path, "core/widgets/dashboard/", 1, true) then
      local chunk = packaged(path)
      if chunk then return chunk end
    end
    return real(path, ...)
  end
  w.widget = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 458 }, {})
  w.widget.preferences = w.widget.preferences or {}
  w.widget.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  local up = settle()
  run(6)
  expect(up and w.widget.themePath == theme, "control: " .. theme .. " is on the dashboard", w.widget.themePath)
end

local function away(seconds) w.linkUp = false; run(seconds) end
local function back() w.linkUp, w.backAt = true, w.count + 1 end
local function fly()
  set({ ["ARM"] = 1, ["Gov"] = 2 })
  run(2)
  set(FLIGHT)
  run(6)
end
local function land(last)
  set({ ["ARM"] = 0, ["Gov"] = 0 })
  if last then set(last) end
  run(4)
end
-- The second helicopter in the place of the first; `more`: what it sends besides.
local function change(more)
  away(30)
  w.board = 1
  for name in pairs(ALL) do w.stopped[name] = not FEW[name] and not (more and more[name] ~= nil) or nil end
  set({ ["Vbat"] = 22.6, ["RQly"] = 88, ["1RSS"] = -61, ["2RSS"] = -62, ["ARM"] = 0 })
  if more then set(more) end
  back()
  expect(settle(), "control: the second helicopter is on the dashboard")
  run(20)
end
-- A flight phase is worked out where a telemetry value has moved.
local function moving(seconds)
  local seen = {}
  for i = 1, seconds * 10 do
    set({ ["Vbat"] = 22.6 - (i // 10 % 3) * 0.1 })
    pass()
    seen[tostring(w.widget.flightMode)] = true
  end
  return seen
end

-- Every function of the tree on screen asked once, as the radio asks them, and the texts.
local function screen()
  local texts, raised, seen = {}, {}, {}
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      if type(node) == "table" and not seen[node] then
        seen[node] = true
        if type(node.type) == "string" then
          for key, value in pairs(node) do
            if type(value) == "function" and key ~= "press" and key ~= "longpress" and key ~= "set" and key ~= "get" then
              local ok, answer = pcall(value)
              if ok then value = answer else raised[#raised + 1] = tostring(answer) end
            end
            if key == "text" and type(value) == "string" and value ~= "" then texts[#texts + 1] = value end
          end
          if type(node.children) == "table" then walk(node.children) end
        else
          walk(node)
        end
      end
    end
  end
  walk(Stubs.lvgl.trees)
  return texts, raised
end
-- The first one's figures on screen. Nothing else of this radio reads like them.
local OLD = { ["1910"] = "headspeed", ["41"] = "current", ["41.0"] = "current", ["947"] = "power", ["7.9"] = "BEC", ["7.90"] = "BEC",
  ["71"] = "ESC temperature", ["52"] = "MCU temperature", ["63"] = "throttle", ["12.5"] = "altitude", ["850"] = "used" }
local function old(texts)
  local found, names = {}, {}
  for _, text in ipairs(texts) do
    for word in string.gmatch(text, "[%d%.]+") do if OLD[word] then found[OLD[word]] = true end end
  end
  for name in pairs(found) do names[#names + 1] = name end
  table.sort(names)
  return table.concat(names, ", ")
end
local function telemetryPage()
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  w.event = 0
  run(2)
  Views.navigate(w.widget, "openView:detail_telemetry")
  run(2)
  expect(Views.top(w.widget) == "detail_telemetry", "control: the telemetry page is open", Views.top(w.widget))
  return screen()
end

-- other: the state.
do
  world("system/default")
  fly()
  land()
  local state = w.widget.state
  for field, name in pairs(READINGS) do
    expect(state[field] == Stubs.sensors[name], "control: the first one's " .. field, state[field])
  end
  expect(state.lastFlightEndingVoltage == 23.1 and state.lastFlightEndingCells == 6, "control: its landing voltage and cells")
  change()
  for field, name in pairs(READINGS) do
    local want = FEW[name] and Stubs.sensors[name] or nil
    expect(rawget(state, field) == want, "other: " .. field, tostring(rawget(state, field)) .. ", not " .. tostring(want))
  end
  for _, field in ipairs({ "watts", "escLoad", "lastFlightEndingVoltage", "lastFlightEndingCells", "profile", "rateProfile", "batteryProfile" }) do
    expect(state[field] == nil, "other: " .. field, state[field])
  end
  expect(state.governorSeen == false and state.governor == 0, "other: the governor", state.governor)
end

-- other: every page of every shipped theme.
for _, name in ipairs(list(SRC .. "widgets/dashboard/themes", ".")) do
  for _, full in ipairs({ false, true }) do
    local where = "other: " .. name .. (full and " in full screen" or " in the zone")
    world("system/" .. name)
    w.event = full and 0 or nil
    run(1)
    fly()
    land()
    change()
    local texts, raised = screen()
    expect(old(texts) == "", where .. ", on the ground", old(texts))
    expect(#raised == 0, where .. ", on the ground: no function raises", raised[1])
    set({ ["ARM"] = 1 })
    moving(4)
    texts, raised = screen()
    expect(old(texts) == "", where .. ", armed", old(texts))
    expect(#raised == 0, where .. ", armed: no function raises", raised[1])
    if full then
      set({ ["ARM"] = 0 })
      run(3)
      texts, raised = telemetryPage()
      expect(old(texts) == "", where .. ", the telemetry page", old(texts))
      expect(#raised == 0, where .. ", the telemetry page: no function raises", raised[1])
    end
  end
end
do
  world("system/rfstatus")
  fly()
  land()
  local texts = telemetryPage()
  expect(string.find(old(texts), "headspeed", 1, true) and string.find(old(texts), "used", 1, true) and true,
    "control: the telemetry page shows the first one's own figures", old(texts))
end

-- first
local function used(texts)
  for i, text in ipairs(texts) do if text == English.widgets.dashboard.urban_used then return texts[i + 1] end end
end
local function usedOn(theme, sends, never)
  world(theme, sends, never)
  local texts = telemetryPage()
  return used(texts), used(texts) or table.concat(texts, " | ")
end
do
  local never, sent = {}, {}
  for name in pairs(ALL) do if not FEW[name] then never[name] = true end end
  for name in pairs(FEW) do sent[name] = true end
  sent["Capa"] = true
  for _, case in ipairs({ { "no row of it", FEW, nil, "-" }, { "a row never received", FEW, never, "-" }, { "sent as 0", sent, nil, "0" } }) do
    local shown, detail = usedOn("system/rfstatus", case[2], case[3])
    expect(shown ~= nil and string.match(shown, "^%S+") == case[4], "first: the used capacity, " .. case[1], detail)
  end
end

local function level(texts)
  for i, text in ipairs(texts) do if text == "BATTERY" then return texts[i + 1] end end
end
-- level: where a theme draws a 0 without a level, it draws one more of them than with a full pack.
do
  local function zeros(texts)
    local n = 0
    for _, text in ipairs(texts) do if string.find(text, "^%s*0%s*%%?%s*$") then n = n + 1 end end
    return n
  end
  local LEVEL = { rfstatus = true, ["@kse5"] = true, ["@rt-rc"] = true }
  for _, name in ipairs(list(SRC .. "widgets/dashboard/themes", ".")) do
    for _, full in ipairs({ false, true }) do
      local shown = {}
      for i, bare in ipairs({ false, "board" }) do
        world("system/" .. name, FEW, nil, bare or nil)
        w.event = full and 0 or nil
        -- The voltage has to stand for a while before SmartFuel goes by it.
        run(8)
        expect(w.widget.state.fuelTelemetrySeen == (bare == false), "control: " .. name .. (bare and " without" or " with") .. " a level", w.widget.state.fuel)
        shown[i] = { (screen()) }
        set({ ["ARM"] = 1 })
        moving(3)
        Stubs.sensors["Gov"] = 4
        _G.rfsuite.require("lib/sensors.lua").reset()
        moving(5)
        expect(w.widget.flightMode == "inflight", "control: " .. name .. " in flight", w.widget.flightMode)
        shown[i][2] = screen()
      end
      for phase, at in ipairs({ "on the ground", "in flight" }) do
        local where = name .. (full and " in full screen, " or " in the zone, ") .. at
        local with, without = shown[1][phase], shown[2][phase]
        expect(zeros(without) <= zeros(with), "level: " .. where .. ": no 0 where there is none", zeros(without) .. ", not " .. zeros(with))
        if LEVEL[name] then
          expect(string.find(level(with) or "", "^[1-9]"), "control: " .. where .. ": the level", level(with))
          expect(string.find(level(without) or "", "^%-%-"), "level: " .. where .. ": a dash where there is none", level(without))
        end
      end
    end
  end
  world("system/rfstatus")
  run(8)
  expect(string.find(level((screen())) or "", "^%d"), "control: the first one has a level", level((screen())))
  fly()
  land()
  w.noLevel = "capacity"
  change()
  expect(string.find(level((screen())) or "", "^%-%-"), "level: not the first one's, and no 0", level((screen())))
  for _ = 1, 20 do
    _G.rfsuite.session.smartfuel = { fuel = 0 }
    pass()
  end
  expect(string.find(level((screen())) or "", "^0"), "level: an empty pack is a 0", level((screen())))
  for _, case in ipairs({ { "user/boxone", "0", "version 1 goes on reading 0" }, { "user/boxtwo", "--", "version 2 reads none" } }) do
    world(case[1], FEW, nil, "capacity")
    run(8)
    local texts, right = screen(), 0
    for _, text in ipairs(texts) do if string.sub(text, 1, #case[2]) == case[2] then right = right + 1 end end
    expect(right == 3, "level: a box of a theme for " .. case[3], table.concat(texts, " | "))
    world(case[1], FEW)
    run(8)
    texts, right = screen(), 0
    for _, text in ipairs(texts) do if string.find(text, "^[1-9]%d*") then right = right + 1 end end
    expect(right == 3, "control: its three boxes show a level", table.concat(texts, " | "))
  end
end

-- level: the last one's. Without a flight the telemetry goes on being read behind the lost link, and SmartFuel's hand-over still
-- holds the level then. `seconds` without a link; `mode`: SmartFuel in the suite (0) or on the board (3). The suite's starts its
-- estimate again behind a lost link, so a flight can be without a level for some seconds there.
do
  local open = io.open
  io.open = function(path, ...)
    if type(path) == "string" and string.sub(path, 1, 8) == "/SOUNDS/" then return open("src/rfsuite/lib/audio.lua", "rb") end
    return open(path, ...)
  end
  local IN_SUITE = {}
  for name in pairs(ALL) do if name ~= "Bat%" and name ~= "Capa" and name ~= "Curr" and name ~= "BatP" then IN_SUITE[name] = true end end
  local LOW = { ["Bat%"] = 62 }
  local function lose(mode, seconds, shift, flying, other)
    world("system/rfstatus", mode == 0 and IN_SUITE or nil, nil, mode == 3 and "board" or nil)
    if mode == 3 then set(LOW) end
    run(8)
    if flying then
      set({ ["ARM"] = 1, ["Gov"] = 4, ["Hspd"] = 1910, ["Thr%"] = 63 })
      _G.rfsuite.require("lib/sensors.lua").reset()
      run(6)
    end
    for _ = 1, shift do pass() end
    local state, spoken = w.widget.state, {}
    local before, seen = state.fuel, state.fuelTelemetrySeen
    _G.playNumber = function(value) spoken[#spoken + 1] = tostring(value) end
    away(seconds)
    if other then
      w.board = 1
      for name in pairs(ALL) do w.stopped[name] = not FEW[name] or nil end
      set({ ["Vbat"] = 22.6 })
    end
    back()
    local none, longest = 0, 0
    for _ = 1, 200 do
      pass()
      none = state.fuelTelemetrySeen ~= true and w.widget.connectionReady and none + 1 or 0
      if none > longest then longest = none end
    end
    _G.playNumber = function() end
    local at = string.format("%s, %.0f s without a link, %d passes in", mode == 0 and "SmartFuel in the suite" or "SmartFuel on the board", seconds, shift)
    expect(seen == true and before > 0, "control: the first one has a level, " .. at, before)
    return at, before, table.concat(spoken, " "), longest
  end
  for _, seconds in ipairs({ 1, 2, 3, 32 }) do
    for shift = 0, 8, 2 do
      local at, before, spoken = lose(3, seconds, shift, false, true)
      local shown = level((screen()))
      expect(w.widget.state.fuelTelemetrySeen == false and string.find(shown or "", "^%-%-"), "level: the last one's is not shown, " .. at, shown)
      expect(spoken == "", "level: nor spoken, " .. at, spoken)
    end
  end
  for _, mode in ipairs({ 0, 3 }) do
    for _, seconds in ipairs({ 1, 3, 8 }) do
      local at, before, spoken, longest = lose(mode, seconds, 3, true)
      local state = w.widget.state
      expect(w.widget.flightMode == "inflight" and state.fuelTelemetrySeen == true and longest <= (mode == 3 and 0 or 40) and math.abs(state.fuel - before) < 1,
        "level: a flight keeps its own, " .. at, tostring(state.fuel) .. ", not " .. before .. ", none for " .. longest)
      at, before, spoken, longest = lose(mode, seconds, 3, false)
      state = w.widget.state
      expect(state.fuelTelemetrySeen == true and math.abs(state.fuel - before) < 1, "level: the same one has its own again, " .. at, tostring(state.fuel) .. ", not " .. before)
      local _, times = string.gsub(" " .. string.gsub(spoken, " ", "  ") .. " ", " " .. math.floor(before + 0.5) .. " ", "")
      expect(times == 1, "level: and it is spoken once, " .. at, spoken)
    end
  end
  io.open = open
  -- Where SmartFuel says that it has none, a new session leaves that standing until it wakes again.
  world("system/rfstatus")
  run(8)
  local session = _G.rfsuite.session
  local kept, met = true, false
  away(3)
  back()
  for _ = 1, 100 do
    local before = w.widget.lastFblConnected
    session.smartfuel = { fuel = 45, consumption = 9, unavailable = true }
    pass()
    if before == false and w.widget.lastFblConnected then
      met = true
      local smart = session.smartfuel
      kept = type(smart) == "table" and smart.unavailable == true and smart.fuel == nil and smart.consumption == nil
      break
    end
  end
  expect(met, "control: the new session begins")
  expect(kept, "level: a new session takes the figures out of SmartFuel's hand-over, and not its word that it has none")
end

-- other: the used capacity that SmartFuel works out by the voltage, on a radio without its sensor. Behind a gap too short for that task to
-- start again its hand-over is still the last one's. The same helicopter has its own again as soon as the task hands it over.
do
  local sends, met, noted = {}, 0, nil
  for name in pairs(ALL) do if name ~= "Bat%" and name ~= "Capa" and name ~= "Curr" and name ~= "BatP" then sends[name] = true end end
  for _, seconds in ipairs({ 0.3, 1, 1.8, 3 }) do
    for shift = 0, 8, 2 do
      for board = 0, 1 do
        world("system/rfstatus", sends)
        local prefs = _G.rfsuite.session.modelPreferences
        prefs.battery = prefs.battery or {}
        prefs.battery.smartfuel_source = 1
        set({ ["Vbat"] = 22.6 })
        run(12 + shift / 10)
        local state = w.widget.state
        local at = string.format("%.1f s without a link, %d passes in", seconds, shift)
        local before = rawget(state, "consumedMah")
        expect(type(before) == "number" and before > 0, "control: the first one's used capacity, " .. at, before)
        away(seconds)
        w.board = board
        if board == 1 then for name in pairs(ALL) do w.stopped[name] = not FEW[name] or nil end end
        back()
        local began, stale = false, nil
        for i = 1, 150 do
          local connected = w.widget.lastFblConnected
          local smart = _G.rfsuite.session.smartfuel
          local held = smart and smart.consumption
          if began or board == 0 then
            pass()
          else
            -- Nor may it be noted as this one's for a moment: a call can be stopped at any instruction.
            stoppable(function() noted = noted or state.heard.consumedMah end, pass)
          end
          if connected == false and w.widget.lastFblConnected then
            began = true
            if board == 1 and held == before then met = met + 1 end
          end
          -- The settings are read anew with each connection: the same one works by the voltage again, another one does not.
          local read = began and _G.rfsuite.session.modelPreferences
          if read then
            read.battery = read.battery or {}
            read.battery.smartfuel_source = 1 - board
          end
          if began and board == 1 and rawget(state, "consumedMah") ~= nil then stale = stale or i .. " passes in: " .. state.consumedMah end
        end
        expect(began, "control: a new session, " .. at)
        if board == 1 then
          expect(stale == nil, "other: the used capacity out of SmartFuel's hand-over, " .. at, stale)
        else
          expect(rawget(state, "consumedMah") == before, "back: the same one has its used capacity again, " .. at, rawget(state, "consumedMah"))
        end
      end
    end
  end
  expect(met > 5, "control: the hand-over of before stands as the session of another one begins", met)
  expect(noted == nil, "other: at no instruction is it noted as sent by this one", noted)
end

-- phase
for _, case in ipairs({
  { "the governor active", { ["Gov"] = 4, ["Thr%"] = 0, ["Curr"] = 0, ["Hspd"] = 0 } },
  { "the governor off and the rotor at 640 rpm", { ["Thr%"] = 0, ["Curr"] = 0, ["Hspd"] = 640 } },
  { "the governor off and the throttle at 63 %", { ["Curr"] = 0, ["Hspd"] = 0 } },
}) do
  world("system/default")
  fly()
  land(case[2])
  change()
  set({ ["ARM"] = 1 })
  local seen = moving(6)
  expect(seen.armed and not seen.inflight, "phase: the last one ended with " .. case[1])
end
do
  world("system/default")
  fly()
  land()
  change({ ["Gov"] = 4 })
  set({ ["ARM"] = 1 })
  expect(moving(6).inflight, "control: a governor state that is sent brings up the in-flight screen")
end

-- other: a third helicopter behind one that was never identified, since its flight controller did not answer; the third sends no
-- headspeed. And the link gone and back within that time. And the second one armed as its link went.
for _, case in ipairs({ { 1 }, { 30 }, { 1, true }, { 30, true } }) do
  local gap, armed = case[1], case[2] == true
  world("system/default")
  local push, mute = Stubs.onPush, true
  away(30)
  w.board = 1
  set({ ["Hspd"] = 1910 })
  Stubs.onPush = function(frameType, payload)
    if mute then return true end
    return push(frameType, payload)
  end
  back()
  run(4)
  expect(w.widget.state.rpm == 1910 and not w.widget.state.fblConnected, "control: the second one's headspeed, and it is not identified",
    tostring(w.widget.state.rpm) .. ", " .. tostring(w.widget.state.fblConnected))
  if armed then
    set({ ["ARM"] = 1 })
    run(2)
    expect(w.widget.state.armed == true, "control: the second one is armed")
  end
  w.stopped["Hspd"] = true
  away(gap)
  set({ ["ARM"] = 0 })
  w.board, mute = 2, false
  back()
  settle()
  run(10)
  expect(rawget(w.widget.state, "rpm") == nil, "other: the headspeed of one that was never identified" .. (armed and " and armed, " or ", ") .. gap .. " s without a link", w.widget.state.rpm)
end
-- other: a pass cut off at the radio's instruction limit while it takes the new one's only headspeed, ahead of its identification.
do
  local cuts, stale, stored = 0, nil, 0
  for at = 15, 80 do
    world("system/default")
    fly()
    land()
    away(30)
    w.board = 1
    for name in pairs(ALL) do w.stopped[name] = not FEW[name] or nil end
    w.stopped["Hspd"] = nil
    set({ ["Vbat"] = 22.6, ["ARM"] = 0, ["Hspd"] = 333 })
    local push, mute = Stubs.onPush, true
    Stubs.onPush = function(frameType, payload)
      if mute then return true end
      return push(frameType, payload)
    end
    back()
    -- From where the read finds the row to be current; the row falls silent behind the cut.
    local source, asked, cut = _G.getSourceValue, false, false
    _G.getSourceValue = function(name)
      local value, current, fresh = source(name)
      if name == "Hspd" and current then asked = true end
      return value, current, fresh
    end
    for _ = 1, 60 do
      local left = nil
      Stubs.tick()
      w.count = w.count + 1
      stoppable(function()
        if left == nil then
          if asked and not cut then left = at end
        else
          left = left - 1
          if left == 0 then cut = true debug.sethook() error("CPU limit", 0) end
        end
      end, w.widget.refresh, w.widget, w.event, nil)
      if cut or asked then break end
    end
    _G.getSourceValue, mute = source, false
    w.stopped["Hspd"] = true
    _G.rfsuite.require("lib/sensors.lua").reset()
    if cut then cuts = cuts + 1 end
    -- What stands behind the cut: 333 has come on this connection and stays, 1910 is the last one's and goes.
    local behind = rawget(w.widget.state, "rpm")
    if behind == 333 then stored = stored + 1 end
    settle()
    run(5)
    local now = rawget(w.widget.state, "rpm")
    if now ~= (behind == 333 and 333 or nil) then stale = stale or at .. " in: " .. tostring(behind) .. ", then " .. tostring(now) end
  end
  expect(cuts > 60 and stored > 5 and stored < cuts, "control: the read is cut off at every place, on both sides of the store", cuts .. ", " .. stored)
  expect(stale == nil, "other: the read cut off at the instruction limit", stale)
end

-- kept
for _, seconds in ipairs({ 1, 3, 8 }) do
  world("system/default")
  fly()
  local before, moved = {}, {}
  for field in pairs(READINGS) do before[field] = w.widget.state[field] end
  local function look()
    for field in pairs(READINGS) do
      if w.widget.state[field] ~= before[field] then moved[#moved + 1] = field .. " " .. tostring(w.widget.state[field]) end
    end
  end
  w.linkUp = false
  for _ = 1, seconds * 10 do pass() look() end
  back()
  for _ = 1, 100 do pass() look() end
  expect(w.widget.flightMode == "inflight" and #moved == 0, "kept: a link away for " .. seconds .. " s in flight", moved[1])
  -- The flight controller is identified anew only behind the landing: that edge belongs to the same flight.
  set({ ["Vbat"] = 22.9 })
  run(2)
  land()
  run(6)
  local state = w.widget.state
  expect(state.fblConnected and state.lastFlightEndingVoltage == 22.9 and state.lastFlightEndingCells == 6 and w.widget.flightMode == "postflight",
    "kept: the landing behind a link away for " .. seconds .. " s", tostring(state.lastFlightEndingVoltage) .. ", " .. tostring(w.widget.flightMode))
end

-- back
do
  local NEW = { ["Hspd"] = 333, ["Curr"] = 7, ["Vbec"] = 8.4, ["EscT"] = 33, ["Tmcu"] = 34, ["Thr%"] = 9, ["Alt"] = 3.3, ["Capa"] = 77,
    ["Vbat"] = 24.1, ["RQly"] = 77, ["1RSS"] = -71, ["2RSS"] = -72 }
  for _, seconds in ipairs({ 0.3, 1, 3 }) do
    for board = 0, 1 do
      for shift = 0, 4 do
        world("system/default")
        for _ = 1, shift do pass() end
        away(seconds)
        w.board = board
        set(NEW)
        back()
        -- SmartFuel hands its count over; it has no sensor of its own.
        if shift % 2 == 1 then
          Stubs.sensors["Capa"] = nil
          _G.rfsuite.session.smartfuel = { consumption = 77 }
        end
        local had, count, fell, counted, last = {}, 0, nil, 0, 0
        for _ = 1, 150 do
          local connected = w.widget.lastFblConnected
          pass()
          -- Another flight controller behind a short gap begins the connection anew once it has given its id: counted from there.
          local link = _G.rfsuite.require("tasks/msp/runtime.lua").getState().link
          local between = board == 1 and seconds < 2 and (link.id == nil or _G.rfsuite.session.isConnected ~= true)
          counted = counted + 1
          if between then had, count, fell, counted = {}, 0, nil, 0 end
          -- Whose count a hand-over from before the new session is cannot be told.
          if shift % 2 == 1 and connected == false and w.widget.lastFblConnected and had.consumedMah then had.consumedMah, count = nil, count - 1 end
          if shift % 2 == 1 then _G.rfsuite.session.smartfuel = { consumption = 77 } end
          -- No sensor gives the power: it is voltage times current.
          for field, want in pairs({ rpm = 333, current = 7, bec_voltage = 8.4, escTemp = 33, mcuTemp = 34, throttlePercent = 9, altitude = 3.3,
            consumedMah = 77, voltage = 24.1, lq = 77, rss1 = -71, rss2 = -72, watts = 24.1 * 7 }) do
            if between then
              -- not counted
            elseif rawget(w.widget.state, field) == want then
              if not had[field] then had[field], count, last = true, count + 1, counted end
            elseif had[field] then
              fell = field .. " " .. tostring(rawget(w.widget.state, field))
            end
          end
        end
        local where = string.format("back: %.1f s without a link, %s helicopter, %d passes in", seconds, board == 0 and "the same" or "another", shift)
        expect(count == 13, "control: " .. where .. ": all are read", count)
        expect(counted - last >= 50, "control: " .. where .. ": and looked at for five more seconds", counted - last)
        expect(fell == nil, where, fell)
      end
    end
  end
end

-- outside
local function choose(theme, inflight, postflight)
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  local prefs = Preferences.load()
  prefs.dashboard = prefs.dashboard or {}
  prefs.dashboard.theme_preflight, prefs.dashboard.standby_intro_seen = theme, true
  prefs.dashboard.theme_per_phase = inflight ~= nil
  prefs.dashboard.theme_inflight, prefs.dashboard.theme_postflight = inflight, postflight
  assert(Preferences.save(prefs))
  w.widget.reload(w.widget, true)
end
do
  local ONE, TWO = "volts | 0 rpm 0 A 0 C 0.0", "built nil | two nil nil"
  for _, order in ipairs({ { "user/one", "system/deck", "user/one" }, { "user/one", "user/two", "user/one" }, { "user/two", "system/deck", "user/two" } }) do
    world(order[1], FEW)
    local raises = nil
    for i, theme in ipairs(order) do
      if i > 1 then
        choose(theme)
        local _, raised = screen()
        raises = raises or raised[1]
      end
      for _ = 1, 30 do
        pass()
        local _, raised = screen()
        raises = raises or raised[1]
      end
      local texts = table.concat((screen()), " | ")
      local want = theme == "user/one" and ONE or theme == "user/two" and TWO or nil
      expect(w.widget.themePath == theme and (want == nil or texts == want), "outside: " .. theme .. " as number " .. i .. " of " .. table.concat(order, ", "), texts)
    end
    expect(raises == nil, "outside: " .. table.concat(order, ", ") .. ": no function raises", raises)
  end
end

-- outside: where the page of a theme for version 1 gives way, it stands until the next one is drawn: at a change in the settings, at
-- the start of a flight and at the landing, in the zone and in full screen. No screen in between is empty, no function raises, a
-- value not read is a 0 on the old page to the end and none on the new one from its first screen, and the buttons a finger meets
-- beside them go with the page.
do
  local ONE, TWO = "volts | 0 rpm 0 A 0 C 0.0", "built nil | two nil nil"
  local function said() return table.concat((screen()), " | ") end
  local function watch(where, passes, new)
    local old, stood = said(), w.widget._wideButtons
    local empty, raises, back, first, kept = 0, nil, false, nil, false
    for _ = 1, passes do
      pass()
      local texts, raised = screen()
      local now = table.concat(texts, " | ")
      raises = raises or raised[1]
      if now == "" then empty = empty + 1 end
      if now ~= old then first = first or now elseif first ~= nil then back = true end
      if first ~= nil and stood ~= nil and w.widget._wideButtons == stood then kept = true end
    end
    expect(empty == 0, "outside: " .. where .. ": no empty screen in between", empty)
    expect(raises == nil and not back, "outside: " .. where .. ": no function raises, and the old page does not come back", raises)
    expect(first ~= nil and (new == nil or first == new), "outside: " .. where .. ": the first screen of the new page", first)
    expect(not kept, "outside: " .. where .. ": the buttons of the old page go with it")
  end
  for _, event in ipairs({ false, 0 }) do
    local at, one = event and ", full screen" or ", zone", event and "user/full" or "user/one"
    local function stands(phase, theme)
      expect(w.widget.flightMode == phase and w.widget.themePath == theme, "control: " .. phase .. " with " .. theme .. at,
        tostring(w.widget.flightMode) .. ", " .. tostring(w.widget.themePath))
      if theme == one then expect(string.find(said(), "volts | 0 rpm", 1, true) ~= nil, "control: its page reads 0" .. at, said()) end
    end
    local function start(inflight, postflight)
      world(one, FEW)
      choose(one, inflight, postflight)
      w.event = event or nil
      run(4)
      stands("preflight", one)
    end
    local function takeOff()
      set({ ["ARM"] = 1 })
      Stubs.sensors["Gov"], w.stopped["Gov"] = 4, nil
      _G.rfsuite.require("lib/sensors.lua").reset()
    end
    for _, to in ipairs({ "system/deck", "system/default", "system/@aerc", "system/urban", "user/two", "user/asks" }) do
      world(to, FEW)
      w.event = event or nil
      run(4)
      local fresh = said()
      expect(fresh ~= "" and (to ~= "user/two" or event == 0 or fresh == TWO), "control: " .. to .. " behind a fresh start" .. at, fresh)
      start()
      _G.keyRead = nil
      choose(to)
      watch("from version 1 to " .. to .. at, 60, fresh)
      expect(_G.keyRead == nil, "outside: from version 1 to " .. to .. at .. ": nor do its key, its sources and its conditions read a 0", _G.keyRead)
      expect(to ~= "user/asks" or not event or (_G.asked or 0) > 0, "control: the condition of its view is asked" .. at, _G.asked)
      stands("preflight", to)
      expect(w.widget.state.rpm == nil, "control: a value not read is nil behind " .. to .. at, w.widget.state.rpm)
    end
    if not event then
      world("user/reads", FEW)
      choose("user/reads", "user/reads", "user/reads")
      run(4)
      expect(said() == "reads 0 rpm", "control: a page of version 1 draws its own source", said())
      choose("user/stuck")
      local raises, kept = nil, 0
      for _ = 1, 60 do
        pass()
        local texts, raised = screen()
        raises = raises or raised[1]
        if table.concat(texts, " | ") == "reads 0 rpm" then kept = kept + 1 end
      end
      expect(kept > 5 and raises == nil, "outside: the page that gives way keeps the readings of its own sources", kept .. " passes, " .. tostring(raises))
    end
    -- What the next theme is asked besides: the conditions of its zone views, while the old page stands on because its first build
    -- raised, and the sources of a view that opens at once, which are asked when that view stands.
    start()
    _G.keyRead, _G.sourced, _G.zoneAsked, _G.openOwn, _G.raiseOnce = nil, 0, 0, event == 0, event ~= 0
    choose("user/asks")
    local standing = false
    for _ = 1, 40 do
      pass()
      standing = standing or w.widget._zeroPage ~= nil and _G.zoneAsked > 0
    end
    expect(event and _G.sourced > 0 or standing, "control: they are asked" .. at, _G.sourced .. ", " .. _G.zoneAsked)
    expect(_G.keyRead == nil, "outside: the sources and the zone conditions of the next theme read no 0" .. at, _G.keyRead)
    _G.openOwn, _G.raiseOnce = nil, nil
    -- A build that raises leaves the page before it on the screen until the suite says so, and that page goes on reading 0.
    if not event then
      start()
      choose("user/stuck")
      local kept, empty, raises, last, fresh = 0, 0, nil, nil, true
      for i = 1, 60 do
        set({ ["Vbat"] = 22 + i // 10 * 0.1 })
        pass()
        local page = w.widget._zeroPage
        if page and page.next and math.abs((page.next.voltage or 0) - w.widget.state.voltage) > 0.15 then fresh = false end
        local texts, raised = screen()
        raises, last = raises or raised[1], table.concat(texts, " | ")
        if last == ONE then kept = kept + 1 end
        if last == "" then empty = empty + 1 end
      end
      expect(w.widget.themePath == "user/stuck" and last ~= ONE, "control: the suite says that the theme could not be drawn", last)
      expect(fresh, "outside: the readings for the next theme are kept fresh while that page stands")
      expect(kept > 5 and empty == 0 and raises == nil, "outside: behind a build that raises the page of version 1 stands and reads 0",
        kept .. " passes, " .. empty .. " empty, " .. tostring(raises))
    end
    -- The theme is changed while the waiting screen stands: nothing of the 0 is left behind it.
    start()
    away(30)
    local waiting = w.widget._treeKind
    choose("system/deck")
    back()
    settle()
    run(4)
    stands("preflight", "system/deck")
    expect(waiting ~= "scene" and waiting ~= "fs_theme" and w.widget.state.unreadIsZero == nil and w.widget._zeroPage == nil,
      "outside: a change of theme behind the waiting screen leaves no 0" .. at, tostring(waiting) .. ", " .. tostring(w.widget.state.unreadIsZero))
    start("system/deck", one)
    takeOff()
    watch("a flight from a page of version 1" .. at, 150)
    stands("inflight", "system/deck")
    start(one, "system/deck")
    takeOff()
    run(15)
    stands("inflight", one)
    set({ ["ARM"] = 0 })
    watch("the landing behind a page of version 1" .. at, 150)
    stands("postflight", "system/deck")
  end
end
-- calls: as a flight begins with another theme, a call half a second behind the last one takes the telemetry in beside the second half
-- of that theme's load, which makes the first readings that theme names. No others are made in that call: the page that stands has what
-- it draws from its named sources one read older for it, while the values of the state are fresh. What the speed controller says in that
-- call alone is in the event history all the same, and so is every governor state that was read.
do
  local most, where, met = 0, nil, 0
  local word, unheard, heard, twice, worlds, unnoted = nil, nil, 0, nil, 0, nil
  local late, stale, behind = 0, nil, 0
  for _, from in ipairs({ "user/one", "user/reads", "system/urban" }) do
    -- 0: 0.4, 0.4 and 0.6 s by turns, so a read can put the second half off and the next one run beside it.
    for _, gap in ipairs({ 0, 1, 2, 3, 5, 10 }) do
      for shift = 0, 5 do
        worlds = worlds + 1
        world(from, { ["Gov"] = true, ["Vbat"] = true, ["RQly"] = true, ["1RSS"] = true, ["2RSS"] = true, ["ARM"] = true, ["ARMD"] = true, ["Cel#"] = true, ["Hspd"] = true })
        choose(from, "system/deck", from)
        run(4 + shift / 10)
        set({ ["ARM"] = 1, ["Gov"] = 4 })
        _G.rfsuite.require("lib/sensors.lua").reset()
        local Derived = _G.rfsuite.require("widgets/dashboard/derived.lua")
        local build, n = Derived.build, 0
        Derived.build = function(state, ...)
          n = n + 1
          build(state, ...)
          state.derived.esc_status_live = word
        end
        local reads, number = {}, 0
        for i = 1, 40 // math.max(gap, 4) + (gap == 1 and 42 or 12) do
          set({ ["Vbat"] = 22.6 - (i % 3) * 0.1, ["Hspd"] = 1000 + i, ["Gov"] = 4 + i % 3 })
          for _ = 2, gap == 0 and ((i + shift) % 3 == 0 and 6 or 4) or gap do Stubs.tick() end
          n = 0
          local pending = w.widget._themeSourcesPending ~= nil
          word = pending and "word " .. i or nil
          pass()
          if pending and w.widget._themeSourcesPending == nil then
            local log, found = w.widget.state.eventLog or {}, false
            for at, entry in ipairs(log) do
              found = found or entry.kind == "esc" and entry.text == word
              local before = log[at - 1]
              if before and before.kind == entry.kind and before.text == entry.text and before.value == entry.value then twice = entry.kind end
            end
            heard = heard + 1
            if not found then unheard = unheard or from .. ", " .. gap / 10 .. " s apart, " .. shift .. " passes in, call " .. i end
          end
          if w.widget.state.eventGovernor ~= w.widget.state.governor then
            unnoted = unnoted or w.widget.state.governor .. " at " .. from .. ", " .. gap / 10 .. " s apart, " .. shift .. " passes in, call " .. i
          end
          if w.widget.state.rpm ~= reads[number] then number = number + 1 reads[number] = w.widget.state.rpm end
          if pending then
            met = met + 1
            if n > most then most, where = n, from .. ", " .. gap / 10 .. " s apart, " .. shift .. " passes in, call " .. i end
          end
          if from == "user/reads" and w.widget.themePath ~= from then
            local shown = tonumber(string.match(table.concat((screen()), " | "), "^reads (%d+) rpm$"))
            if shown then
              behind = behind + 1
              if shown ~= reads[number] then late = late + 1 end
              if shown ~= reads[number] and shown ~= reads[number - 1] then stale = stale or shown .. ", not " .. tostring(reads[number]) end
            end
          elseif from == "user/one" and w.widget.themePath ~= from then
            local shown = tonumber(string.match(table.concat((screen()), " | "), " (%d+) rpm "))
            if shown and shown ~= reads[number] then stale = stale or "the state's " .. shown .. ", not " .. tostring(reads[number]) end
          end
        end
        Derived.build = build
        expect(w.widget.flightMode == "inflight" and w.widget.themePath == "system/deck", "control: the flight has its own theme", w.widget.themePath)
      end
    end
  end
  expect(met > 0 and behind > 0, "control: the second half stands out, and the old page still draws", met .. ", " .. behind)
  expect(most == 1, "calls: the readings are made once in a call that owes the second half", most .. ", " .. tostring(where))
  expect(twice == nil, "calls: and nothing is there twice", twice)
  expect(unnoted == nil, "calls: every governor state that was read is in the history", unnoted)
  expect(heard == worlds and unheard == nil, "calls: a word of the speed controller in that call is in the history", heard .. ", " .. tostring(unheard))
  expect(late > 0, "control: the old page is a read behind in such a call", late)
  expect(stale == nil, "calls: a named source of the old page is one read old at most, and a value of the state is fresh", stale)
end
-- calls: a second half that is stopped at the instruction limit at its very end runs again, and the history has each word once.
do
  world("user/one", FEW)
  choose("user/one", "system/deck", "user/one")
  run(4)
  set({ ["ARM"] = 1 })
  Stubs.sensors["Gov"], w.stopped["Gov"] = 4, nil
  _G.rfsuite.require("lib/sensors.lua").reset()
  local Derived = _G.rfsuite.require("widgets/dashboard/derived.lua")
  local build, word, stops = Derived.build, "old", 0
  Derived.build = function(state, ...)
    build(state, ...)
    -- The speed controller says something new from the first try of the second half on.
    if w.widget._themeSourcesPending and state.unreadIsZero == nil then word = "new" end
    state.derived.esc_status_live = word
  end
  -- readTxBattery is the last thing the second half does.
  local utils = nil
  for i = 1, 250 do
    local name, value = debug.getupvalue(w.widget.refresh, i)
    if name == nil then break end
    if name == "utils" then utils = value end
  end
  local battery = utils.readTxBattery
  utils.readTxBattery = function(...)
    if w.widget._themeSourcesPending and stops < 2 then stops = stops + 1 error("CPU limit", 0) end
    return battery(...)
  end
  for _ = 1, 20 do
    for _ = 2, 5 do Stubs.tick() end
    pcall(pass)
  end
  utils.readTxBattery, Derived.build = battery, build
  local words = {}
  for _, entry in ipairs(w.widget.state.eventLog or {}) do if entry.kind == "esc" then words[#words + 1] = entry.text end end
  expect(stops == 2, "control: the second half is stopped twice", stops)
  expect(table.concat(words, " ") == "old new", "calls: stopped and run again, the history has each word once", table.concat(words, " "))
end
-- calls: a voltage that falls and an arming, each in every call around a change of theme, are told. The page of the new theme takes
-- calls of its own to build, so they come a little later than where one theme stays: by a second and a half, or two calls, at most.
do
  local open = io.open
  -- Every sound file is there, or none would be told.
  io.open = function(path, ...)
    if type(path) == "string" and string.sub(path, 1, 8) == "/SOUNDS/" then return open("src/rfsuite/lib/audio.lua", "rb") end
    return open(path, ...)
  end
  local function told(postflight, inflight, gap, at, armAgain)
    local said, call = {}, 0
    world("user/one", { ["Vbat"] = true, ["RQly"] = true, ["1RSS"] = true, ["2RSS"] = true, ["ARM"] = true, ["ARMD"] = true, ["Cel#"] = true })
    choose("user/one", inflight, postflight)
    w.event = 0
    run(8)
    _G.playFile = function(file) said[#said + 1] = call .. " " .. string.match(tostring(file), "[^/]*$") end
    local met = false
    local function calls(number, act)
      for i = 1, number do
        call = call + 1
        if i == at then act() end
        for _ = 2, gap do Stubs.tick() end
        met = met or i >= at and w.widget._themeSourcesPending ~= nil
        pass()
      end
    end
    local function low() set({ ["Vbat"] = 18.6 }) end
    set({ ["ARM"] = 1, ["Gov"] = 4 })
    _G.rfsuite.require("lib/sensors.lua").reset()
    calls(60 // gap + 14, armAgain and function() end or low)
    if armAgain then
      set({ ["ARM"] = 0 })
      calls(60 // gap + 14, function() set({ ["ARM"] = 1 }) end)
    end
    _G.playFile = function() end
    return said, met
  end
  local late, seen, lowTold, armTold = nil, 0, 0, 0
  for _, gap in ipairs({ 2, 5, 10 }) do
    for at = 2, 9 do
      for _, again in ipairs({ false, true }) do
        local plain = told("user/one", "user/one", gap, at, again)
        local changed, met = told(again and "system/deck" or "user/one", again and "user/one" or "system/deck", gap, at, again)
        local where = gap / 10 .. " s, call " .. at .. (again and ", armed again" or ", low")
        if met then seen = seen + 1 end
        if verbose then print("told " .. where .. ": " .. table.concat(changed, ", ") .. "  STAYS  " .. table.concat(plain, ", ")) end
        for i = 1, 3 do
          local call, file = string.match(plain[i] or "", "^(%d+) (.*)")
          local other, same = string.match(changed[i] or "", "^(%d+) (.*)")
          if file == "lowvbat.wav" then lowTold = lowTold + 1 end
          if file == "armed.wav" and i == 3 then armTold = armTold + 1 end
          if call == nil or same ~= file or (other - call) > math.max(2, 15 // gap) then
            late = late or where .. ": " .. tostring(changed[i]) .. ", not " .. tostring(plain[i])
          end
        end
      end
    end
  end
  io.open = open
  expect(seen > 5 and lowTold == 24 and armTold == 24, "control: the voltage and the arming are told, and meet the load", seen .. ", " .. lowTold .. ", " .. armTold)
  expect(late == nil, "calls: an alert and an arming come through a change of theme", late)
end
-- outside: the two places that take such a page off the screen, stopped at each of their instructions and then run again: the 0 has
-- ended, and the readings are the next theme's.
do
  world("user/one", FEW)
  local function upvalue(fn, wanted, seen)
    seen = seen or {}
    if seen[fn] then return nil end
    seen[fn] = true
    for i = 1, 250 do
      local name, value = debug.getupvalue(fn, i)
      if name == nil then return nil end
      if name == wanted then return value end
      if type(value) == "function" then
        local found = upvalue(value, wanted, seen)
        if found ~= nil then return found end
      end
    end
  end
  local widget = w.widget
  -- The hand-over itself, stopped at each instruction: the page that stands has its 0 and its readings again, behind work that raises
  -- as well.
  local asNext = upvalue(widget.refresh, "utils").asNext
  local function handOver(at, work)
    local own, n, through = {}, 0, false
    widget.state.unreadIsZero, widget.state.derived, widget._zeroPage = true, own, { next = {} }
    stoppable(function() n = n + 1 if n == at then debug.sethook() error("CPU limit", 0) end end, function()
      pcall(asNext, widget, work)
      through = true
    end)
    return widget.state.unreadIsZero == true and widget.state.derived == own, through and n < at
  end
  for name, work in pairs({ ["work that ends"] = function() return true end, ["work that raises"] = function() error("raised") end }) do
    local lost, stops = nil, 0
    for at = 1, 400 do
      local kept, ended = handOver(at, work)
      if not kept then lost = lost or at end
      if ended then break end
      stops = stops + 1
    end
    expect(stops > 20 and stops < 400, "control: the hand-over is stopped at its instructions, " .. name, stops)
    expect(lost == nil, "outside: stopped anywhere, the page that stands has its 0 again, " .. name, lost and "lost at " .. lost)
  end
  local _, told = pcall(asNext, widget, function() error("raised", 0) end)
  expect(told == "raised", "outside: and what was raised is told", told)
  widget.state.unreadIsZero, widget._zeroPage = nil, nil
  local places = { clear = upvalue(widget.refresh, "utils").clear, releaseStandby = upvalue(widget.refresh, "releaseStandby") }
  for name, fn in pairs(places) do
    local left, stops = nil, 0
    for at = 1, 400 do
      local nextOnes = {}
      widget._treeKind, widget.state.unreadIsZero, widget._zeroPage = "standby", true, { next = nextOnes }
      local n, through = 0, false
      pcall(function()
        debug.sethook(function() n = n + 1 if n == at then debug.sethook() error("CPU limit", 0) end end, "", 1)
        fn(widget, "test")
        through = true
        debug.sethook()
      end)
      debug.sethook()
      if not through then stops = stops + 1 end
      fn(widget, "test")
      if widget.state.unreadIsZero ~= nil or widget._zeroPage ~= nil or widget.state.derived ~= nextOnes then left = left or at end
      if through then break end
    end
    expect(stops > 10, "control: " .. name .. " is stopped at its instructions", stops)
    expect(left == nil, "outside: " .. name .. " stopped and run again ends the 0", left and "stopped at " .. left)
  end
  -- What a read notes as sent goes to the state while the link is up. Without one nothing is noted, there or anywhere else.
  world("system/default")
  run(2)
  local noted = upvalue(w.widget.refresh, "telemetryHeard")
  expect(noted ~= nil and noted == w.widget.state.heard and noted.voltage ~= nil, "control: with the link up a read notes what has come")
  away(20)
  -- Looked at within the read, as each sensor is asked: behind it the place could have been emptied again.
  local Sensors, asked, taken = _G.rfsuite.require("lib/sensors.lua"), 0, 0
  local getValue = Sensors.getValue
  Sensors.getValue = function(name, ...)
    if string.find(debug.traceback("", 2), "readTelemetry", 1, true) then
      asked = asked + 1
      if upvalue(w.widget.refresh, "telemetryHeard") ~= nil then taken = taken + 1 end
    end
    return getValue(name, ...)
  end
  run(5)
  expect(asked > 20, "control: the readings are asked for without a link as well", asked)
  expect(taken == 0 and next(w.widget.state.heard) == nil, "outside: without a link a read notes nothing", taken .. " of " .. asked)
  Sensors.getValue = getValue
  back()
end
-- outside: the suite's own pages say the same over a theme for version 1 as over one for version 2, on the ground and armed.
do
  -- Without a link quality the signal strength answers for it, so once more without either.
  local said = {}
  for i, theme in ipairs({ "user/two", "user/one", "user/two", "user/one" }) do
    world(theme, { ["Vbat"] = true, ["ARM"] = true, ["ARMD"] = true, ["1RSS"] = i < 3 or nil, ["Cel#"] = true })
    w.event = 0
    run(2)
    local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
    for _, armed in ipairs({ 0, 1 }) do
      set({ ["ARM"] = armed })
      run(3)
      for _, page in ipairs({ "menu", "detail_telemetry", "detail_battery", "detail_link", "detail_status" }) do
        w.event = nil
        run(1)
        w.event = 0
        run(1)
        if page ~= "menu" then Views.navigate(w.widget, "openView:" .. page) end
        run(2)
        local texts, raised = screen()
        local text, at = table.concat(texts, " | "), page .. (armed == 1 and ", armed" or "") .. (i < 3 and "" or ", no signal strength")
        expect((page == "menu" or Views.top(w.widget) == page) and #texts > (page == "menu" and 0 or 3) and #raised == 0, "control: " .. theme .. ", " .. at .. " is open",
          tostring(Views.top(w.widget)) .. " " .. tostring(raised[1]))
        if theme == "user/two" then said[at] = text else expect(said[at] == text, "outside: " .. at .. " over a theme for version 1", text .. "  NOT  " .. said[at]) end
      end
    end
  end
end
-- outside: the used capacity is nil for such a theme too while SmartFuel says that it has none, and the suite's own telemetry page
-- draws a dash over it.
do
  world("user/one", FEW)
  expect(w.widget.state.consumedMah == 0, "control: the used capacity not read is 0", w.widget.state.consumedMah)
  local shown = used((telemetryPage()))
  expect(shown ~= nil and string.sub(shown, 1, 1) == "-", "outside: the telemetry page over such a theme draws a dash", shown)
  _G.rfsuite.session.smartfuel = { unavailable = true }
  expect(w.widget.state.consumedMah == nil, "outside: the used capacity while SmartFuel has none", w.widget.state.consumedMah)
end
-- outside: a 0 that is sent is kept as one, also for the suite's own page behind it, where the link is gone and nothing is read again.
do
  world("user/one", { ["Vbat"] = true, ["RQly"] = true, ["1RSS"] = true, ["2RSS"] = true, ["ARM"] = true, ["ARMD"] = true, ["Cel#"] = true, ["Hspd"] = true })
  expect(rawget(w.widget.state, "rpm") == 0, "outside: a headspeed of 0 that is sent is a reading", rawget(w.widget.state, "rpm"))
end
-- outside: the page behind the flight does not load and Default stands in for it. The theme's own views still ask the state.
do
  world("user/broken", FEW)
  local prefs = w.widget.preferences.dashboard
  prefs.theme_inflight, prefs.theme_postflight = "user/broken", "user/broken"
  set({ ["ARM"] = 1 })
  moving(2)
  Stubs.sensors["Gov"] = 4
  _G.rfsuite.require("lib/sensors.lua").reset()
  moving(6)
  set({ ["ARM"] = 0 })
  run(4)
  expect(w.widget.flightMode == "postflight" and w.widget._themeShown == "system/default", "control: Default stands in behind the flight",
    tostring(w.widget.flightMode) .. ", " .. tostring(w.widget._themeShown))
  expect(w.widget.state.rpm == 0, "outside: a value not read is 0 with Default standing in", w.widget.state.rpm)
end
-- outside: the last pack's voltage gives the count of cells for the bounds until this one's is read, whatever version the theme is
-- written for, so the dashboard does not wait for a count. The board counts the cells itself, and the radio has no sensor for it.
do
  local sends, there, count = {}, {}, {}
  for name in pairs(ALL) do if name ~= "Cel#" and name ~= "BatP" then sends[name] = true end end
  for _, theme in ipairs({ "user/two", "user/one" }) do
    world(theme, sends, nil, "cells")
    fly()
    land()
    away(30)
    w.board = 1
    w.stopped["Vbat"] = true
    back()
    for i = 1, 150 do
      pass()
      if w.widget.connectionReady and w.widget.state.fblConnected then there[theme] = there[theme] or i end
    end
    count[theme] = w.widget.state.themeConfig.v_min
    expect(rawget(w.widget.state, "voltage") == nil and w.widget.state.batteryCellCount == 0 and w.widget.state.voltageBefore == 23.1,
      "control: neither a voltage nor a count, " .. theme, w.widget.state.batteryCellCount)
  end
  expect(there["user/two"] ~= nil and there["user/one"] == there["user/two"], "outside: the dashboard waits no longer for a theme for version 1",
    tostring(there["user/one"]) .. " passes, not " .. tostring(there["user/two"]))
  expect(math.abs(count["user/two"] - 19.8) < 0.001 and count["user/one"] == count["user/two"], "outside: and has the bounds for the same count", count["user/one"])
end
-- outside: the load of such a theme cut off at the radio's instruction limit, wherever that is.
do
  local first, stops, loadedAll = nil, 0, false
  for at = 1, 200 do
    world("system/deck", FEW)
    local Preferences = _G.rfsuite.require("lib/preferences.lua")
    local prefs = Preferences.load()
    prefs.dashboard = prefs.dashboard or {}
    prefs.dashboard.theme_preflight, prefs.dashboard.standby_intro_seen = "user/one", true
    assert(Preferences.save(prefs))
    w.widget.preferences.dashboard.theme_preflight = "user/one"
    local left = at * 100
    stoppable(function()
      left = left - 1
      if left == 0 then debug.sethook() error("CPU limit", 0) end
    end, w.widget.reload, w.widget, true)
    if left > 0 then loadedAll = true break end
    stops = stops + 1
    for _ = 1, 40 do
      pcall(pass)
      local _, raised = screen()
      first = first or raised[1] and (at * 100 .. " instructions in: " .. raised[1])
    end
    if w.widget.themePath == "user/one" and w.widget.state.rpm ~= 0 then first = first or at * 100 .. " instructions in: nil" end
  end
  expect(loadedAll and stops > 20, "control: the load is cut off at every place", stops)
  expect(first == nil, "outside: a load cut off at the instruction limit", first)
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
