-- The battery, link, status and telemetry view for every theme (widgets/dashboard/theme_views/detail.lua), through the real
-- dashboard on a stubbed radio. Checked here:
--
--   * a shipped theme made of boxes opens each of the four, in the suite's colours of both schemes, with figures in every row,
--     and closes it again; nothing of them is read before, and nothing of them stays with the next theme;
--   * a theme with a look of its own (bin/themes/fixtures/own-look) opens them by a key and draws its colours, sizes and tiles;
--   * a look that is missing, raises or answers nonsense takes the suite's, item by item, and says so once;
--   * a theme's own view named `link`, `detail_link` or like the others stays that theme's, in full screen and in the zone;
--   * a theme that draws the pages itself (bin/themes/fixtures/own-pages, `ctx.page`) gets every reading, word and verdict of them;
--   * Deck, Grid and Urban answer the four names with their own views;
--   * the pass that begins a flight in full screen does nothing for them, and stays within the figure written down here;
--   * a landing with a view open, behind a link lost in flight: its files are read in one pass and it is built in another, no
--     answer of the board is taken in there, and the old picture stands meanwhile;
--   * the same landing with no view open: a theme that draws itself has the pass of its build to itself, full screen and zone,
--     the board's answer comes in with the next logic tick, and a theme made of boxes keeps the queue's turns; a view named
--     like the job of a scene is a view all the same;
--   * the battery view names the profile in force, its cells and its capacity, and the picked pack where it belongs to it;
--   * every text fits its place in English and German, at the three screen sizes and in each step of the look.
--
--   lua5.3 bin/dashboard/verify_detail_views.lua [--verbose]
local verbose = arg and arg[1] == "--verbose"
local SRC, USER = "src/rfsuite/", "/SCRIPTS/RFSUITE/user/dashboard/"
local VIEWS = { "battery", "link", "status", "telemetry" }

local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if ok and not verbose then return end
  print((ok and "ok   " or "FAIL ") .. label .. ((not ok and detail ~= nil) and (": " .. tostring(detail)) or ""))
end
local function read(path)
  local f = assert(io.open(path, "rb"))
  local text = f:read("a")
  f:close()
  return (string.gsub(text, "\r\n", "\n"))
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR, apiFiles = SRC .. "tasks/msp/api", {}
do
  local pipe = assert(io.popen("ls -1 " .. API_DIR))
  for name in pipe:lines() do if string.find(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
  table.sort(apiFiles)
end

-- ---------------------------------------------------------------------------
-- A dashboard with a board, and what stands on its screen
-- ---------------------------------------------------------------------------

-- A file of the views as the packager leaves it, its texts filled in: what is cut to its place is cut as on a radio.
local function packaged(path, bundle)
  local text = string.gsub(read(SRC .. string.match(path, "core/(.+)$")), "@i18n%(([%w_%.]+)%)(:?[%w%(%)]*)@", function(key, upper)
    local node = bundle
    for part in string.gmatch(key, "[^.]+") do node = assert(node[part], key) end
    return upper == ":upper()" and string.upper(node) or node
  end)
  return assert(load(text, "@" .. path))
end
local English = assert(loadfile(SRC .. "i18n/en.lua"))()
local loaded, files, logged, missingFile = {}, {}, {}, nil
local function run(w, n, event)
  for _ = 1, n do
    Stubs.tick()
    -- A stop at the radio's limit leaves the pass, as it does on the radio, where the widget's entry point takes it.
    local ok, err = pcall(w.refresh, w, event, nil)
    if not ok and not string.find(tostring(err), "CPU limit", 1, true) then error(err, 0) end
  end
end
local function dashboard(themePath, options)
  options = options or {}
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  _G.EVT_MODEL_BREAK = 104
  if not options.plainColors then
    -- As the radio answers it: RGB565 in the upper half of an integer of 32 bits, so a light colour is negative.
    local plain = lcd.RGB
    lcd.RGB = function(r, g, b)
      if g == nil then r, g, b = (r >> 16) & 255, (r >> 8) & 255, r & 255 end
      local flags = (plain(r, g, b) << 16) | 0x8000
      return flags >= 1 << 31 and flags - (1 << 32) or flags
    end
  end
  local real = _G.loadScript
  _G.loadScript = function(path, ...)
    loaded[#loaded + 1] = path
    if path == missingFile then return nil, "no such file" end
    if files[path] then return load(files[path], "@" .. path) end
    if string.find(path, "theme_views/", 1, true) then return packaged(path, English) end
    return real(path, ...)
  end
  loaded, logged = {}, {}
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 1200, ["RQly"] = 96,
    ["TQly"] = 91, ["TPWR"] = 100, ["1RSS"] = -42, ["2RSS"] = -45, ["TRSS"] = -50, ["RSNR"] = 9, ["TSNR"] = 8, ["RFMD"] = 6,
    ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0, ["Tspd"] = 5400, ["EscT"] = 40, ["Tmcu"] = 44, ["Vbec"] = 8.1 }) do
    Stubs.sensors[k] = v
  end
  for k, v in pairs(options.sensors or {}) do Stubs.sensors[k] = v end
  _G.getRSSI = function() return 100 end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new(options.zone or { x = 0, y = 0, w = 800, h = 480 }, {})
  local Log = _G.rfsuite.require("lib/log.lua")
  local emitf = Log.emitf
  Log.emitf = function(tag, level, fmt, ...)
    if tag == "rfsuite.widget.view" and level ~= "debug" then logged[#logged + 1] = level .. " " .. string.format(fmt, ...) end
    return emitf(tag, level, fmt, ...)
  end
  w.preferences = { general = { color_scheme = options.scheme }, dashboard = { theme_preflight = themePath, standby_intro_seen = true,
    battery_low = options.low, battery_critical = options.critical } }
  if options.before then options.before(w) end
  for _ = 1, 500 do run(w, 1); if w.connectionReady and w.theme and w.themePath == themePath and w.built then break end end
  expect(w.connectionReady == true and w.themePath == themePath and w.built == true,
    "control: " .. themePath .. " is on the dashboard", w.themePath)
  return w, _G.rfsuite.require("widgets/dashboard/views.lua")
end

-- Every node of the tree on screen, a reactive field with what it answers now.
local function screen()
  local nodes, seen = {}, {}
  local function walk(list)
    for _, node in ipairs(list) do
      if type(node) == "table" and not seen[node] then
        seen[node] = true
        if type(node.type) == "string" then
          local copy = {}
          for k, v in pairs(node) do
            if type(v) == "function" and k ~= "press" and k ~= "longpress" then v = v() end
            copy[k] = v
          end
          nodes[#nodes + 1] = copy
          if type(node.children) == "table" then walk(node.children) end
        else
          walk(node)
        end
      end
    end
  end
  walk(Stubs.lvgl.trees)
  return nodes
end
local function shows(nodes, text)
  for _, node in ipairs(nodes) do if node.text == text then return true end end
  return false
end
local function has(nodes, field, value)
  for _, node in ipairs(nodes) do if node[field] == value then return true end end
  return false
end
local function open(w, Views, view)
  Views.navigate(w, "openView:detail_" .. view)
  run(w, 20, 0)
  return Views.top(w) == "detail_" .. view and screen() or {}
end
local function close(w)
  for _, node in ipairs(Stubs.lvgl.trees[#Stubs.lvgl.trees] or {}) do if node.press then node.press() break end end
  run(w, 6, 0)
end
local function count(part)
  local n = 0
  for _, path in ipairs(loaded) do if string.find(path, part, 1, true) then n = n + 1 end end
  return n
end
local Words = English.widgets.dashboard
local GOVERNOR = English.app.pages.logs.tpl_governor
local TITLE = { battery = Words.urban_battery, link = "ELRS", status = Words.urban_status, telemetry = Words.urban_telemetry }

-- ---------------------------------------------------------------------------
-- A shipped theme made of boxes
-- ---------------------------------------------------------------------------

for _, scheme in ipairs({ "light", "dark" }) do
  local w, Views = dashboard("system/rfstatus", { scheme = scheme, low = 80, critical = 20 })
  run(w, 10, 0)
  expect(count("theme_views/") == 0, scheme .. ": nothing of the views is read before one is opened", count("theme_views/"))
  local colors = _G.rfsuite.require("lib/color_schemes.lua").colors(scheme)
  local fills = 0
  for _, view in ipairs(VIEWS) do
    local nodes = open(w, Views, view)
    expect(#nodes > 20 and shows(nodes, TITLE[view]), scheme .. ", RF Status: " .. view .. " opens", #nodes .. " nodes")
    expect(nodes[1] and nodes[1].type == "rectangle" and nodes[1].color == colors.page and nodes[1].w == 800 and nodes[1].h == 480,
      scheme .. ", " .. view .. ": on the suite's page", nodes[1] and nodes[1].color)
    if view == "link" then
      for _, text in ipairs({ "96%", "91%", "-42dBm", "-45dBm", "-50dBm", "9 / 8dB", "100mW" }) do
        expect(shows(nodes, text), scheme .. ": the link view reads for itself what RF Status does not: " .. text)
      end
    elseif view == "status" then
      local asked = " " .. table.concat(w._snapshotSources or {}, " ") .. " "
      expect(string.find(asked, " esc_status_live ", 1, true) and string.find(asked, " esc_status_live_level ", 1, true),
        scheme .. ": the status view asks for the speed controller's verdict", asked)
    elseif view == "battery" then
      -- One field in the colour of the empty part behind the segments, on the dark page alone: the percentage runs across the gaps.
      local empty, widest = lcd.RGB(scheme == "light" and 0xBCC2C7 or 0x828997), 0
      for _, node in ipairs(nodes) do if node.color == empty and node.type == "rectangle" then widest = math.max(widest, node.w) end end
      expect((widest > 400) == (scheme == "dark"), scheme .. ": the percentage does not run into the page between the segments", widest)
      -- 74 % with yellow at 80: the levels of the radio, not a theme's.
      for _, node in ipairs(nodes) do if node.color == lcd.RGB(scheme == "light" and 0xF0C000 or 0xF5CA47) then fills = fills + 1 end end
      expect(fills >= 4, scheme .. ": the battery is yellow at the radio's own level", fills)
    else
      for _, label in ipairs({ "urban_cell_voltage", "urban_bec_voltage", "urban_mcu_temp", "urban_used" }) do
        expect(shows(nodes, Words[label]), scheme .. ": a standard tile: " .. label)
      end
      local units = 0
      for _, node in ipairs(nodes) do if node.text == "V" or node.text == "rpm" or node.text == "A" then units = units + 1 end end
      expect(units == 5, scheme .. ": the tiles carry their units", units)
    end
    close(w)
    expect(Views.top(w) == nil and w._viewStack ~= nil, scheme .. ": " .. view .. " closes by its box", Views.top(w))
  end
  expect(count("theme_views/helpers.lua") == 1 and count("theme_views/viewkit.lua") == 1, scheme .. ": one set of helpers for the four",
    count("theme_views/helpers.lua") .. ", " .. count("theme_views/viewkit.lua"))
  expect(#logged == 0, scheme .. ": nothing to say in the log", logged[1])
  -- The next theme: whatever the views held is garbage.
  local held = setmetatable({}, { __mode = "v" })
  for _, view in ipairs(VIEWS) do
    local loadedView = Views.find(w, "detail_" .. view).loaded
    held[#held + 1] = loadedView
    -- The kit behind it, which the four share.
    for i = 1, 60 do
      local upvalue, value = debug.getupvalue(loadedView.build, i)
      if upvalue == "K" then held[#held + 1] = value end
    end
  end
  expect(#held == 8 and held[2] == held[8], "control: four views and their one kit are found", #held)
  w.preferences = { general = {}, dashboard = { theme_preflight = "system/default", standby_intro_seen = true } }
  run(w, 40, 0)
  for _, view in ipairs(VIEWS) do open(w, Views, view); close(w) end
  collectgarbage(); collectgarbage()
  expect(w.themePath == "system/default" and next(held) == nil,
    scheme .. ": nothing of them stays with the next theme", next(held))
  for path in pairs(_G.rfsuite.modules) do expect(not string.find(path, "theme_views/", 1, true), "no view in the module cache", path) end
end

-- The percentage reads on every part of the battery, and the words on the page, in the suite's own colours of both schemes.
do
  dashboard("system/rfstatus", { plainColors = true })
  local function light(c)
    local function part(v) return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
    return 0.2126 * part(((c >> 16) & 255) / 255) + 0.7152 * part(((c >> 8) & 255) / 255) + 0.0722 * part((c & 255) / 255)
  end
  for _, scheme in ipairs({ "light", "dark" }) do
    local shared = {}
    loadScript("/SCRIPTS/RFSUITE/core/widgets/dashboard/theme_views/detail.lua")(shared, "status", nil, { scheme = scheme })
    shared.UD.applyScheme(nil, { scheme = scheme })
    local C = shared.UD.C
    for _, pair in ipairs({ { "ink", "bar_ok" }, { "ink", "bar_warn" }, { "ink", "bar_low" }, { "ink", "bar_crit" }, { "ink", "empty" },
      { "text", "bg" }, { "label", "bg" }, { "tick", "bg" }, { "ok", "bg" }, { "warn", "bg" }, { "crit", "bg" }, { "line", "bg", 3 } }) do
      local a, b = light(C[pair[1]]), light(C[pair[2]])
      local ratio = (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05)
      expect(ratio >= (pair[3] or 4.5), string.format("%s: %s on %s reads", scheme, pair[1], pair[2]), string.format("%.2f : 1", ratio))
    end
  end
end

-- Asked for before the board has answered, there is no such view; the key works once it has.
do
  local early, asked = nil, 0
  local w, Views = dashboard("system/rfstatus", { before = function(w)
    local V = _G.rfsuite.require("widgets/dashboard/views.lua")
    for _ = 1, 60 do
      run(w, 1, 0)
      if w.connectionReady then break end
      -- With the theme there and the board not: the time the views would show nothing but dashes.
      if w.theme ~= nil and w._viewRegistry ~= nil then
        asked = asked + 1
        early = early or V.find(w, "detail_link")
      end
    end
  end })
  expect(asked > 0 and early == nil, "not before the connection is ready", asked .. " passes, " .. tostring(early))
  run(w, 4, 0)
  expect(#open(w, Views, "link") > 20, "and then it opens")
end

-- A view open while the model is armed, takes off and lands: each phase brings another module of the theme, and the view stays.
do
  local w, Views = dashboard("system/rfstatus")
  run(w, 8, 0)
  open(w, Views, "status")
  local phases, stood = {}, 0
  local function fly(arm, governor, throttle)
    Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = arm, governor, throttle, throttle * 25
    run(w, 60, 0)
    local nodes = screen()
    phases[#phases + 1] = w.flightMode
    if Views.top(w) == "detail_status" and w.built and shows(nodes, TITLE.status)
      and shows(nodes, string.upper(arm == 1 and Words.urban_armed or Words.urban_disarmed)) then stood = stood + 1 end
  end
  fly(1, 0, 0)
  fly(1, 4, 60)
  fly(0, 0, 0)
  expect(stood == 3 and phases[2] == "inflight" and phases[3] == "postflight", "an open view stands from the arming to the landing",
    stood .. " of 3, " .. table.concat(phases, " "))
  close(w)
  expect(Views.top(w) == nil and #logged == 0, "and closes after it", logged[1] or Views.top(w))
end

-- The pass that begins a flight in full screen makes the registry of views anew, and is among the dearest there are: nothing of
-- these views is made in it. FIGURE is the whole pass in instructions as it was counted when this was written, 7 833, with
-- some 250 to spare for what else changes in it; the four views made there were 398 more.
do
  local FIGURE = 8080
  local w, Views = dashboard("system/rfstatus")
  run(w, 10, 0)
  local register, names, cost = Views.register, nil, 0
  Views.register = function(widget, ...)
    local answer = table.pack(register(widget, ...))
    names = {}
    for _, entry in ipairs(widget._viewRegistry) do names[#names + 1] = entry.id end
    return table.unpack(answer, 1, answer.n)
  end
  Stubs.sensors["ARM"] = 1
  run(w, 60, 0)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 4, 60, 1500
  names = nil
  for _ = 1, 60 do
    local tally = 0
    debug.sethook(function() tally = tally + 1 end, "", 1)
    run(w, 1, 0)
    debug.sethook()
    if names ~= nil then cost = tally; break end
  end
  Views.register = register
  expect(w.flightMode == "inflight" and names ~= nil, "control: the flight's screen makes the registry anew", w.flightMode)
  expect(not string.find(table.concat(names or {}, " "), "detail_", 1, true), "and nothing of the four views is made there",
    table.concat(names or {}, " "))
  expect(cost > 0 and cost <= FIGURE, "and the pass stays within its figure", cost)
  expect(#open(w, Views, "link") > 20, "and a view opens while the model is armed")
end

-- The battery view beside its title: the profile in force, its cells, its capacity and the name of the pack picked for it; and
-- in the battery the capacity used, of the profile's.
do
  local w, Views = dashboard("system/rfstatus", { zone = { x = 0, y = 0, w = 800, h = 480 } })
  run(w, 10, 0)
  open(w, Views, "battery")
  local config, state = {}, w.state
  local function set(values, profile, pick)
    for k in pairs(config) do config[k] = nil end
    for k, v in pairs(values or {}) do config[k] = v end
    _G.rfsuite.session.batteryConfig = values and config or nil
    _G.rfsuite.session.battery_config = _G.rfsuite.session.batteryConfig
    state.battery_config = _G.rfsuite.session.batteryConfig
    Stubs.sensors["BatP"] = profile
    state.batteryProfile = profile
    if pick then
      state.batteryPick.byId = { a = { id = "a", name = "Blue 1", targetProfile = 1 }, b = { id = "b", name = "Red", targetProfile = 0 } }
      state.batteryPick.selectedId = pick
    else
      state.batteryPick.selectedId = nil
    end
    run(w, 14, 0)
    return screen()
  end
  local six = { batteryCapacity = 1800, batteryCapacity_0 = 1800, batteryCapacity_1 = 5000, batteryCapacity_2 = 0, batteryCapacity_3 = 0,
    batteryCapacity_4 = 0, batteryCapacity_5 = 2500 }
  for _, case in ipairs({
    { "the second of six", six, 2, nil, "Profile 2 / 6S / 5000 mAh", "850 / 5000 mAh" },
    { "a pack of that profile", six, 2, "a", "Blue 1 / Profile 2 / 6S / 5000 mAh", "850 / 5000 mAh" },
    { "a pack of another profile", six, 2, "b", "Profile 2 / 6S / 5000 mAh", "850 / 5000 mAh" },
    { "the last of six", six, 6, nil, "Profile 6 / 6S / 2500 mAh", "850 / 2500 mAh" },
    { "one without a capacity", six, 3, nil, "Profile 3 / 6S / no capacity set", "850 mAh" },
    { "one capacity for all", { batteryCapacity = 2200 }, 1, nil, "Profile 1 / 6S / 2200 mAh", "850 / 2200 mAh" },
    { "cells not counted yet", six, 2, nil, "Profile 2 / 5000 mAh", "850 / 5000 mAh", 0 },
    { "no sensor for the profile, the board's answer on connecting", six, nil, nil, "Profile 2 / 6S / 5000 mAh", "850 / 5000 mAh", nil, 1 },
    { "no word of the profile at all", six, nil, nil, "6S / 1800 mAh", "850 / 1800 mAh" },
    { "nothing read yet", nil, 2, nil, "Profile 2 / 6S", "- mAh" },
  }) do
    Stubs.sensors["Cel#"], state.batteryCellCount = case[7] or 6, case[7] or 6
    state.batteryPick.boardProfile = case[8]
    local nodes = set(case[2], case[3], case[4])
    local texts = {}
    for _, node in ipairs(nodes) do if type(node.text) == "string" then texts[#texts + 1] = node.text end end
    expect(shows(nodes, case[5]), "the battery view, " .. case[1] .. ": " .. case[5], table.concat(texts, " | "))
    expect(shows(nodes, case[6]), "the battery view, " .. case[1] .. ": " .. case[6], table.concat(texts, " | "))
  end
end

-- ---------------------------------------------------------------------------
-- A theme with a look of its own
-- ---------------------------------------------------------------------------

local function put(name, list) for file, text in pairs(list) do files[USER .. name .. "/" .. file] = text end end
local OWN = {}
for _, file in ipairs({ "init.lua", "flight.lua", "look.lua" }) do OWN[file] = read("bin/themes/fixtures/own-look/" .. file) end
put("ownlook", OWN)

expect(lcd.RGB(255, 255, 255) == -32768, "control: white is the number the radio gives", lcd.RGB(255, 255, 255))
local suiteFont = {}
do
  local w, Views = dashboard("system/rfstatus")
  run(w, 4, 0)
  for _, node in ipairs(open(w, Views, "status")) do
    if node.text == GOVERNOR then suiteFont.sub = node.font end
    if node.type == "button" then suiteFont.close = node.w end
  end
end
for _, scheme in ipairs({ "light", "dark" }) do
  local page = lcd.RGB(scheme == "dark" and 0x1A120A or 0xFFF8E7)
  -- A Scorpion controller that reports a fault.
  local w, Views = dashboard("user/ownlook", { scheme = scheme, sensors = { ["Esc#"] = 0x53, ["EscF"] = 4 } })
  run(w, 10, 0)
  run(w, 1, _G.EVT_MODEL_BREAK)
  run(w, 14, 0)
  local nodes = screen()
  expect(Views.top(w) == "detail_battery" and shows(nodes, TITLE.battery), scheme .. ", own look: MDL opens the battery view", Views.top(w))
  expect(nodes[1].color == page and has(nodes, "color", lcd.RGB(scheme == "dark" and 0x8FD67A or 0x7FC06A)),
    scheme .. ", own look: its page and its full battery")
  run(w, 1, _G.EVT_MODEL_BREAK)
  run(w, 6, 0)
  expect(Views.top(w) == nil, scheme .. ", own look: and closes it", Views.top(w))
  nodes = open(w, Views, "telemetry")
  local tiles = 0
  for _, node in ipairs(nodes) do if node.type == "rectangle" and node.thickness == 1 and node.filled == false then tiles = tiles + 1 end end
  expect(tiles == 8 and shows(nodes, "5400") and shows(nodes, Words.urban_tail_speed),
    scheme .. ", own look: its eight tiles, a reading straight off a sensor among them", tiles)
  expect(string.find(" " .. table.concat(w._snapshotSources or {}, " ") .. " ", " esc_status esc_status_level ", 1, true),
    scheme .. ", own look: the speed controller's verdict comes with the level that colours it")
  local verdict = w.state.derived.esc_status
  local level, tone = w.state.derived.esc_status_level, nil
  for _, node in ipairs(screen()) do
    -- The tile cuts the words at twelve characters.
    if node.type == "label" and type(verdict) == "string" and #tostring(node.text) > 3
      and string.sub(verdict, 1, #node.text - 1) == string.sub(node.text, 1, -2) then tone = node.color end
  end
  local wanted = level == 3 and (scheme == "dark" and 0xFF8A78 or 0xA82020) or (scheme == "dark" and 0xF0CC50 or 0x8A5200)
  expect((level == 2 or level == 3) and tone == lcd.RGB(wanted), scheme .. ", own look: and the tile takes that colour",
    tostring(verdict) .. ", level " .. tostring(level) .. ", colour " .. tostring(tone))
  close(w)
  nodes = open(w, Views, "status")
  local sub, box
  for _, node in ipairs(nodes) do
    if node.text == GOVERNOR then sub = node.font end
    if node.type == "button" then box = node.w end
  end
  expect(sub ~= nil and sub ~= suiteFont.sub and box == suiteFont.close, scheme .. ", own look: faces one step up, the close box as it was",
    tostring(sub) .. " " .. tostring(box))
  expect(#logged == 0, scheme .. ", own look: nothing to say in the log", logged[1])
end

-- A look whose page is dark in the light scheme too: the percentage stands on the battery's colours alone.
do
  put("night", { ["init.lua"] = string.gsub(read("bin/themes/fixtures/own-look/init.lua"), "Own look", "Night"),
    ["flight.lua"] = read("bin/themes/fixtures/own-look/flight.lua"),
    ["look.lua"] = "return function() return { colors = { page = lcd.RGB(0x131516) } } end" })
  local w, Views = dashboard("user/night")
  run(w, 10, 0)
  local widest = 0
  for _, node in ipairs(open(w, Views, "battery")) do
    if node.color == lcd.RGB(0xBCC2C7) and node.type == "rectangle" then widest = math.max(widest, node.w) end
  end
  expect(widest > 400, "a dark page in the light scheme: the percentage does not run into it", widest)
end

-- ---------------------------------------------------------------------------
-- Looks that are wrong
-- ---------------------------------------------------------------------------

local colors = _G.rfsuite.require("lib/color_schemes.lua").colors("light")
for _, case in ipairs({
  { "raises", "return function() error('no') end", 1 },
  { "raises in the radio's own words", "return function() error('CPU limit unavailable') end", 1 },
  { "raises what cannot be read", "return function() error(setmetatable({}, { __tostring = error })) end", 1 },
  { "answers a number", "return function() return 5 end", 1 },
  { "is no function", "return { colors = {} }", 1 },
  { "does not compile", "return function(", 1 },
  { "is not there", nil, 1 },
  { "asks for sizes there are not", "return function() return { textStep = 3, spacing = 9 } end", 0 },
  { "asks for a size and a half", "return function() return { textStep = 1.5, spacing = '1' } end", 0 },
  { "answers nonsense", "return function() return { colors = { page = 'red', text = 77 }, textStep = 3, spacing = 0/0, "
    .. "telemetry = { 'none', 'x', 4 } } end", 0, 77 },
  { "asks for colours there are not", "return function() return { colors = { page = 0/0, line = 2.5, label = 1e30, text = 77 } } end", 0, 77 },
  { "raises when it is read", "return function() return setmetatable({}, { __index = error }) end", 0 },
  { "answers differently each time", "local n = 0 return function() return { colors = setmetatable({}, { __index = function() n = n + 1 "
    .. "return n % 2 == 0 and 'red' or 1 end }) } end", 0 },
  { "names a hundred thousand tiles", "local t = {} for i = 1, 100000 do t[i] = 'rpm' end return function() return { telemetry = t } end", 0 },
  { "is empty", "return function() return {} end", 0 },
}) do
  files = {}
  put("ownlook", OWN)
  files[USER .. "ownlook/look.lua"] = case[2]
  missingFile = case[2] == nil and USER .. "ownlook/look.lua" or nil
  local w, Views = dashboard("user/ownlook")
  run(w, 10, 0)
  local drawn, text, plain, odd = 0, false, 0, nil
  for _ = 1, 2 do
    for _, view in ipairs(VIEWS) do
      local nodes = open(w, Views, view)
      if #nodes > 20 and nodes[1].color == colors.page then drawn = drawn + 1 end
      for _, node in ipairs(nodes) do
        for _, k in ipairs({ "x", "y", "w", "h", "color", "font" }) do
          if node[k] ~= nil and math.type(node[k]) ~= "integer" then odd = k .. " = " .. tostring(node[k]) end
        end
      end
      text = text or has(nodes, "color", 77)
      if view == "status" then
        for _, node in ipairs(nodes) do if node.text == GOVERNOR and node.font == suiteFont.sub then plain = plain + 1 end end
      end
      close(w)
    end
  end
  expect(drawn == 8, "a look that " .. case[1] .. ": the four views stand in the suite's", drawn)
  expect(#logged == case[3], "a look that " .. case[1] .. ": said " .. case[3] .. " time(s)", table.concat(logged, " | "))
  expect(text == (case[4] ~= nil), "a look that " .. case[1] .. ": the one good colour counts all the same")
  expect(odd == nil, "a look that " .. case[1] .. ": nothing but whole numbers for the screen", odd)
  expect(plain == 2, "a look that " .. case[1] .. ": the text in the suite's size", plain)
end
missingFile = nil

-- A stop at the radio's limit that was not the look's doing: the view is built again and has the look's colours.
do
  files = {}
  put("ownlook", OWN)
  files[USER .. "ownlook/look.lua"] = "local n, look = 0, (function() " .. OWN["look.lua"] .. "\nend)()\n"
    .. "return function(state) n = n + 1 if n == 1 then error('look.lua:9: CPU limit', 0) end return look(state) end"
  local w, Views = dashboard("user/ownlook")
  run(w, 10, 0)
  local nodes = open(w, Views, "battery")
  expect(#nodes > 20 and nodes[1].color == lcd.RGB(0xFFF8E7) and #logged == 0, "a look stopped once: built again in its own colours", table.concat(logged, " | "))
  -- The telemetry tiles of a look that is stopped at its first question, its second, and so on: always the look's.
  local function tilesOf(w)
    local asked, tiles = " " .. table.concat(w._snapshotSources or {}, " ") .. " ", 0
    for _, node in ipairs(screen()) do
      if node.type == "rectangle" and node.thickness == 1 and node.filled == false then tiles = tiles + 1 end
    end
    return tiles, string.find(asked, " Tspd ", 1, true) ~= nil
  end
  for stop = 1, 4 do
    files[USER .. "ownlook/look.lua"] = "local n = 0 return function() n = n + 1 if n == " .. stop
      .. " then error('look.lua:9: CPU limit', 0) end return { telemetry = { 'tail_speed', 'rpm' } } end"
    w, Views = dashboard("user/ownlook")
    run(w, 10, 0)
    open(w, Views, "telemetry")
    local tiles, asked = tilesOf(w)
    expect(tiles == 2 and asked, "stopped at question " .. stop .. ": the look's two tiles, and what they read is asked for", tiles)
  end
  -- A list that depends on the arming, after another view has been built disarmed; without a stop, and with one at the
  -- first question once the telemetry view opens.
  files[USER .. "ownlook/look.lua"] = "return function(state) if _G.stopLook then _G.stopLook = false error('look.lua:9: CPU limit', 0) end "
    .. "return { telemetry = state.armed and { 'tail_speed', 'rpm' } or { 'voltage' } } end"
  for _, stop in ipairs({ false, true }) do
    w, Views = dashboard("user/ownlook")
    run(w, 10, 0)
    open(w, Views, "battery")
    close(w)
    Stubs.sensors["ARM"] = 1
    run(w, 30, 0)
    expect(w.state.armed == true, "control: the model is armed", w.flightMode)
    _G.stopLook = stop
    open(w, Views, "telemetry")
    local tiles, asked = tilesOf(w)
    expect(tiles == 2 and asked and not _G.stopLook, "a list that depends on the arming is the one of the telemetry view's opening"
      .. (stop and ", also after a stop there" or ""), tiles)
  end
  files[USER .. "ownlook/look.lua"] = "return function() return { textStep = 1.0 } end"
  w, Views = dashboard("user/ownlook")
  run(w, 10, 0)
  local font
  for _, node in ipairs(open(w, Views, "status")) do if node.text == GOVERNOR then font = node.font end end
  expect(font ~= nil and font ~= suiteFont.sub and math.type(font) == "integer", "a size written as 1.0 is one step up", font)
end

-- The suite's own file missing: refused once, no build asked for again and again.
do
  files = {}
  missingFile = "/SCRIPTS/RFSUITE/core/widgets/dashboard/theme_views/viewkit.lua"
  local w, Views = dashboard("system/rfstatus")
  run(w, 6, 0)
  open(w, Views, "battery")
  run(w, 40, 0)
  expect(Views.top(w) == nil and count("theme_views/detail.lua") == 1 and #logged >= 1 and w.built == true,
    "a file of the suite missing: the view is refused once and the theme stands", table.concat(logged, " | "))
  missingFile = nil
end

-- ---------------------------------------------------------------------------
-- Themes with views of their own under these names
-- ---------------------------------------------------------------------------

put("older", {
  ["init.lua"] = [[return { name = "Older", preflight = "w.lua", inflight = "w.lua", postflight = "w.lua", fullscreen = "theme", views = {
    { id = "link", module = "v.lua" },
    { id = "detail_link", module = "v.lua", where = "both", openWhen = function() return _G.olderOpen == true end },
    { id = "detail_status", module = "v.lua", where = "zone", openWhen = function() return false end } } }]],
  ["w.lua"] = 'return { build = function() return { { type = "label", x = 0, y = 0, w = 9, h = 9, text = "older scene" } } end }',
  ["v.lua"] = 'return { build = function(children) children[1] = { type = "label", x = 0, y = 0, w = 9, h = 9, text = "older view" } end }',
})
do
  _G.olderOpen = false
  local w, Views = dashboard("user/older")
  _G.olderOpen = true
  run(w, 14)
  expect(shows(screen(), "older view"), "a theme's own detail_link: its zone view shows by its openWhen")
  _G.olderOpen = false
  run(w, 14)
  run(w, 8, 0)
  expect(shows(screen(), "older scene"), "a theme's own detail_link: closed, its scene stands")
  _G.olderOpen = true
  run(w, 14, 0)
  expect(Views.top(w) == "detail_link" and shows(screen(), "older view"), "and in full screen its view opens by its openWhen", Views.top(w))
  _G.olderOpen = false
  run(w, 14, 0)
  Views.navigate(w, "openView:link")
  run(w, 14, 0)
  expect(Views.top(w) == "link" and shows(screen(), "older view"), "a theme's view named link opens as before", Views.top(w))
  Views.navigate(w, "closeView")
  -- The radio's limit meets the init.lua that is read as a view is asked for: the next press asks again.
  Views.register(w, nil)
  local init = files[USER .. "older/init.lua"]
  files[USER .. "older/init.lua"] = 'error("CPU limit", 0)'
  Views.navigate(w, "openView:detail_status")
  files[USER .. "older/init.lua"] = init
  expect(Views.top(w) == nil, "a stop in the init.lua opens nothing", Views.top(w))
  expect(#open(w, Views, "status") == 0 and count("theme_views/") == 0, "a name the theme uses in the zone alone stays the theme's")
  expect(#open(w, Views, "battery") > 20, "and the names it does not use are the widget's")
end

-- A theme that draws the pages itself.
do
  local fixture = {}
  for _, file in ipairs({ "init", "flight", "rows", "battery", "link", "status", "telemetry" }) do
    fixture[file .. ".lua"] = read("bin/themes/fixtures/own-pages/" .. file .. ".lua")
  end
  put("own-pages", fixture)
  local w, Views = dashboard("user/own-pages", { low = 80, critical = 20 })
  run(w, 10, 0)
  expect(count("theme_views/") == 0, "own pages: nothing is read before a page is opened", count("theme_views/"))
  local bind, made = Views.bind, {}
  local function sources() return " " .. table.concat(w._snapshotSources or {}, " ") .. " " end
  -- What a page hands over, by its name.
  local ctx = nil
  Views.bind = function(...) ctx = bind(...); local page = ctx.page
    ctx.page = function(name) made[name] = page(name); return made[name] end
    return ctx
  end
  w._viewCtx = nil
  _G.rfsuite.session.batteryConfig = { batteryCapacity = 1800, batteryCapacity_0 = 1800, batteryCapacity_1 = 5000,
    vbatmincellvoltage = 330, vbatwarningcellvoltage = 350, vbatfullcellvoltage = 420, consumptionWarningPercentage = 35 }
  _G.rfsuite.session.battery_config = _G.rfsuite.session.batteryConfig
  Stubs.sensors["BatP"], w.state.batteryProfile = 2, 2
  w.state.batteryPick.byId, w.state.batteryPick.selectedId = { a = { name = "Blue 1", targetProfile = 1 } }, "a"
  expect(not string.find(sources(), " TQly ", 1, true), "own pages: nor asked of the radio", sources())
  local want = {
    battery = { level = "74 %", profile = "2", pack = "Blue 1", cells = "6 S", capacity = "5000 mAh", used = "850 mAh", cell_voltage = "4.10 V",
      voltage = "24.60 V", cell_critical = "3.30 V", cell_low = "3.50 V", cell_full = "4.20 V", reserve = "35 %" },
    link = { rq = "96 %", tq = "91 %", rss1 = "-42 dBm", rss2 = "-45 dBm", trss = "-50 dBm", snr = "9 / 8 dB", power = "100 mW" },
    status = { arm = Words.urban_disarmed, arming = Words.urban_ready_to_arm, throttle = Words.urban_throttle_safe },
    telemetry = { voltage = "24.6 V", cell_voltage = "4.10 V", current = "3.2 A", consumed = "850 mAh", rpm = "1200 rpm", esc_temp = "40 C" },
  }
  for _, view in ipairs(VIEWS) do
    local nodes = open(w, Views, view)
    local page = made[view]
    expect(page ~= nil and #page.rows >= 6 and page.title == TITLE[view] and shows(nodes, page.title), "own pages, " .. view .. ": the page and its title",
      page and #page.rows .. " " .. page.title)
    for id, text in pairs(want[view]) do
      local row = page.by[id]
      local got = row and row.value() .. (row.unit ~= "" and " " .. row.unit or "") or "no such row"
      expect(got == text and shows(nodes, row.value() .. " " .. row.unit), "own pages, " .. view .. ", " .. id .. ": " .. text, got)
    end
    for i, row in ipairs(page.rows) do
      expect(type(row.id) == "string" and page.by[row.id] == row and type(row.label) == "string" and row.label ~= ""
        and not string.find(row.label .. row.unit .. row.sample, "@i18n", 1, true) and type(row.value()) == "string",
        "own pages, " .. view .. ": row " .. i .. " is whole", row.id)
      if row.percent then
        local p = row.percent()
        expect(p == nil or (p >= 0 and p <= 100), "own pages, " .. view .. ", " .. row.id .. ": the bar's part", p)
      end
    end
    if view == "battery" then
      expect(page.by.level.level() == "warning" and page.by.level.number() == 74 and page.by.level.warning == 80,
        "own pages: the battery's verdict by the pilot's levels", page.by.level.level())
      expect(page.by.used.percent() == 17, "own pages: used of the capacity", page.by.used.percent())
      expect(math.floor(page.by.cell_voltage.percent()) == 82 and math.floor(page.by.cell_voltage.error) == 13, "own pages: the cell on the suite's scale",
        page.by.cell_voltage.percent())
      w.state.packNotFull, w.state.fuel = true, 90
      expect(page.by.level.level() == "warning", "own pages: a pack that was not full is not ok", page.by.level.level())
      w.state.packNotFull = nil
      expect(page.by.cell_voltage.level() == "ok" and page.by.cell_voltage.lowest() ~= nil, "own pages: the cell and its lowest",
        page.by.cell_voltage.level())
      -- What was taken once is taken again when it changes.
      _G.rfsuite.session.batteryConfig.batteryCapacity_1 = 0
      run(w, 14, 0)
      expect(shows(screen(), Words.urban_no_capacity .. " "), "own pages: a capacity that is taken away is said")
      _G.rfsuite.session.batteryConfig.batteryCapacity_1 = 5000
    elseif view == "link" then
      expect(string.find(sources(), " TQly ", 1, true) ~= nil, "own pages: what the page needs is asked for while it is open", sources())
      expect(page.by.rq.level() == "ok" and page.by.rq.percent() == 96, "own pages: the link's verdict", page.by.rq.level())
    elseif view == "status" then
      Stubs.sensors["ARMD"] = 0x81
      run(w, 14, 0)
      local list = page.by.arming.list()
      expect(page.by.arming.level() == "error" and type(list) == "table" and #list == 2
        and page.by.arming.value() == table.concat(list, ", "), "own pages: every reason that blocks arming", page.by.arming.value())
      Stubs.sensors["ARMD"] = 0
      w.state.armed, w.state.throttlePercent = true, 50
      expect(page.by.throttle.value() == "50%" and page.by.throttle.number() == 50, "own pages: the throttle as a number", page.by.throttle.number())
      w.state.armed = false
      expect(page.by.throttle.number() == nil, "own pages: and none while it is a word")
      local time, text, level = page.events(1)
      expect(type(time) == "string" and type(text) == "string" and level ~= nil and page.events(99) == nil, "own pages: the history", text)
    else
      expect(page.by.esc_temp.highest ~= nil and page.by.throttle.lowest == nil, "own pages: the lowest and the highest where they are kept")
    end
    Views.navigate(w, "closeView")
    run(w, 14, 0)
    expect(Views.top(w) == nil and not string.find(sources(), " TQly ", 1, true), "own pages, " .. view .. ": closed, nothing more is asked for",
      sources())
  end
  expect(count("theme_views/helpers.lua") == 1 and count("theme_views/battview.lua") == 1, "own pages: each file is read once",
    count("theme_views/helpers.lua") .. ", " .. count("theme_views/battview.lua"))
  expect(#logged == 0, "own pages: nothing to say in the log", logged[1])
  -- A view that draws from two pages, and from one on its next build.
  local both = true
  local asked = 0
  Views.find(w, "detail_battery").loaded = { build = function(children, _, _, c)
    asked = asked + 1
    c.page("battery")
    if both then c.page("link") end
    children[1] = { type = "label", x = 0, y = 0, w = 9, h = 9, text = both and "two" or "one" }
  end, renderKey = function() return both and "2" or "1" end }
  open(w, Views, "battery")
  expect(shows(screen(), "two") and string.find(sources(), " TQly ", 1, true) ~= nil, "own pages: a view that draws from two", sources())
  both = false
  run(w, 14, 0)
  expect(shows(screen(), "one") and not string.find(sources(), " TQly ", 1, true), "own pages: and from one alone after that", sources())
  -- The second antenna is seen once the link's readings come in: the suite's own link view is built again for it as well.
  expect(asked == 3, "own pages: built once for each, and once for the second antenna", asked)
  -- The radio's limit meets the theme's init.lua, read for the first page after the theme was loaded anew: the view is built again.
  Views.navigate(w, "closeView")
  run(w, 6, 0)
  w._viewRegistry.details = nil
  local init, stops = files[USER .. "own-pages/init.lua"], 0
  local plainLoad = _G.loadScript
  _G.loadScript = function(path, ...)
    if path == USER .. "own-pages/init.lua" and stops == 0 then stops = 1; return function() error("CPU limit", 0) end end
    return plainLoad(path, ...)
  end
  both, asked = true, 0
  open(w, Views, "battery")
  _G.loadScript = plainLoad
  -- The stop, a pass for the code of each page, and the two builds as above.
  expect(stops == 1 and asked == 5 and shows(screen(), "two") and Views.top(w) == "detail_battery", "own pages: a stop at the limit, and the view is built again",
    stops .. ", " .. asked)
  expect(ctx.page("battery") == nil and #logged == 1, "own pages: not outside a view's build, with a line in the log", logged[1])
  expect(ctx.page("weather") == nil and #logged == 2, "own pages: no page of another name", logged[2])
  Views.bind = bind
end

-- A theme that catches what `ctx.page` raises while the page's code is read: its view is built again all the same.
do
  put("catches", {
    ["init.lua"] = [[return { name = "Catches", preflight = "w.lua", inflight = "w.lua", postflight = "w.lua", fullscreen = "theme", views = {
      { id = "detail_battery", module = "v.lua" } } }]],
    ["w.lua"] = 'return { build = function() return { { type = "label", x = 0, y = 0, w = 9, h = 9, text = "scene" } } end }',
    ["v.lua"] = [[return { build = function(children, zone, state, ctx) local ok, page = pcall(ctx.page, "battery")
      children[1] = { type = "label", x = 0, y = 0, w = 9, h = 9, text = ok and page and page.title or "no page" } end }]],
  })
  local w, Views = dashboard("user/catches")
  run(w, 10, 0)
  expect(shows(open(w, Views, "battery"), TITLE.battery) and #logged == 0, "a view that catches the wait has its page", logged[1])
  -- One that asks for all four and catches each: one of them is read in a pass.
  files[USER .. "catches/v.lua"] = [[return { build = function(children, zone, state, ctx) local texts = {}
    for i, name in ipairs({ "battery", "link", "status", "telemetry" }) do local ok, page = pcall(ctx.page, name) texts[i] = ok and page and page.title or "none" end
    children[1] = { type = "label", x = 0, y = 0, w = 9, h = 9, text = table.concat(texts, " ") } end }]]
  w, Views = dashboard("user/catches")
  run(w, 10, 0)
  Views.navigate(w, "openView:detail_battery")
  local most, reads = 0, 0
  for _ = 1, 20 do
    loaded = {}
    run(w, 1, 0)
    local n = count("theme_views/detail.lua")
    most, reads = math.max(most, n), reads + n
  end
  expect(reads == 4 and most == 1, "a view that asks for all four pages reads one in a pass", reads .. ", at most " .. most)
  expect(shows(screen(), table.concat({ TITLE.battery, TITLE.link, TITLE.status, TITLE.telemetry }, " ")), "and is built with all of them")
end

-- A landing with a view open, behind a link lost in flight. The board is asked anew who it is from the disarm on, so its
-- answers come in while the phase changes and the theme's views are made again. FIGURE is the dearest pass that builds one, in
-- instructions with the stubs' own, as they were counted when this was written and some 300 to spare: 18 305, 7 074 and 8 665. Read and
-- built in one pass, with the board's answers, they were 24 808, 14 400 and 12 386.
for _, case in ipairs({ { "system/rfstatus", "detail_telemetry", 18600 }, { "user/own-pages", "detail_telemetry", 7400 },
  { "system/deck", "deck_battery", 9000 } }) do
  local theme, id, figure = table.unpack(case)
  local w, Views = dashboard(theme)
  local up, sent, pumps, builds = true, 0, 0, 0
  _G.getRSSI = function() return up and 100 or 0 end
  local value, push, build = _G.getValue, Stubs.onPush, _G.lvgl.build
  _G.getValue = function(name) if Stubs.sensors[name] ~= nil and not up then return 0 end return value(name) end
  _G.getSourceValue = function(name) if Stubs.sensors[name] ~= nil then return Stubs.sensors[name], up, up end end
  Stubs.onPush = function(...) if up then sent = sent + 1 return push(...) end return true end
  _G.lvgl.build = function(...) builds = builds + 1 return build(...) end
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local pump = Msp.pump
  Msp.pump = function(...) pumps = pumps + 1 return pump(...) end
  run(w, 10, 0)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
  run(w, 10, 0)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 4, 60, 1500
  run(w, 30, 0)
  up = false
  run(w, 30, 0)
  up = true
  run(w, 60, 0)
  Views.navigate(w, "openView:" .. id)
  run(w, 14, 0)
  expect(w.flightMode == "inflight" and Views.top(w) == id and w.built == true, "control: " .. id .. " stands in flight behind a loss", w.flightMode)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 0, 0, 0, 0
  local reads, made, together, pumped, dear, asked, stands = 0, 0, 0, 0, 0, sent, true
  for _ = 1, 160 do
    local job = w._job and w._job.kind
    loaded, pumps, builds = {}, 0, 0
    local tally = 0
    debug.sethook(function() tally = tally + 1 end, "", 1)
    run(w, 1, 0)
    debug.sethook()
    stands = stands and #Stubs.lvgl.trees > 0
    if job == id then
      local files = count("theme_views/") + count(theme == "user/own-pages" and "/own-pages/telemetry.lua" or "/deck/battview.lua")
      if files > 0 then reads = reads + 1 end
      if builds > 0 then
        made, dear = made + 1, math.max(dear, tally)
        if files > 0 then together = together + 1 end
        if pumps > 0 then pumped = pumped + 1 end
      end
    end
  end
  expect(w.flightMode == "postflight" and Views.top(w) == id and reads >= 1 and made >= 1 and sent > asked,
    "control: " .. id .. " is read and built again behind the landing, with the board asked anew", reads .. ", " .. made .. ", " .. sent - asked)
  expect(together == 0, id .. " of " .. theme .. ": never read and built in one pass", together)
  expect(pumped == 0, id .. " of " .. theme .. ": no answer of the board is taken in where it is built", pumped)
  expect(stands, id .. " of " .. theme .. ": a picture stands all the time")
  expect(dear > 0 and dear <= figure, id .. " of " .. theme .. ": the build stays within its figure", dear)
end

-- The same landing with no view open: a theme that draws itself builds its whole screen in one pass, in full screen and in the
-- zone, and the board's answers wait for the next logic tick. One that costs thousands of instructions, the telemetry configuration
-- (MSP 73), is held back here until a build of that screen is queued, where a radio may well have it; where none is queued by
-- the time the board is asked, one is asked for. A theme made of boxes is built over several passes and keeps its turns of the
-- queue, or all of them would wait for its last box. Passes come 100 ms apart, as everywhere here, and 20 ms: there the next
-- pass is not yet the next logic tick.
put("draws", {
  ["init.lua"] = [[return { name = "Draws", preflight = "w.lua", inflight = "w.lua", postflight = "p.lua", fullscreen = "theme", views = {
    { id = "scene", module = "v.lua" }, { id = "fs_theme", module = "v.lua" }, { id = "other", module = "v.lua" } } }]],
  ["w.lua"] = 'return { build = function() return { { type = "label", x = 0, y = 0, w = 9, h = 9, text = "flight", press = function() end } } end }',
  ["p.lua"] = 'return { build = function() return { { type = "label", x = 0, y = 0, w = 9, h = 9, text = "landed", press = function() end } } end }',
  ["v.lua"] = 'return { build = function(children) children[1] = { type = "label", x = 0, y = 0, w = 9, h = 9, text = "view" } end }',
})
-- The clock step of one pass, in ticks of 10 ms.
local function pace(ticks)
  for i = 1, 10 do
    if debug.getupvalue(Stubs.tick, i) == "CLOCK_STEP_TICKS" then debug.setupvalue(Stubs.tick, i, ticks) return end
  end
  error("the clock has no step")
end
-- The turns the queue gets beside a job, counted.
local function countTurns()
  local Msp, seen = _G.rfsuite.require("tasks/msp/runtime.lua"), { n = 0 }
  local pump = Msp.pump
  Msp.pump = function(...) seen.n = seen.n + 1 return pump(...) end
  return seen
end
for _, case in ipairs({ { "user/draws", 0, 10 }, { "user/draws", 0, 2 }, { "user/draws", nil, 10 }, { "user/draws", nil, 2 },
  { "system/default", nil, 10 }, { "system/default", nil, 2 } }) do
  local theme, event, step = case[1], case[2], case[3]
  local alone = theme == "user/draws"
  local what = theme .. (event and ", full screen, " or ", zone, ") .. step * 10 .. " ms"
  local w = dashboard(theme)
  local up, landing, answers, asked, waiting, builds = true, false, nil, 0, {}, 0
  _G.getRSSI = function() return up and 100 or 0 end
  local value, push, build, pushFrame = _G.getValue, Stubs.onPush, _G.lvgl.build, Stubs.pushFrame
  _G.getValue = function(name) if Stubs.sensors[name] ~= nil and not up then return 0 end return value(name) end
  _G.getSourceValue = function(name) if Stubs.sensors[name] ~= nil then return Stubs.sensors[name], up, up end end
  Stubs.onPush = function(...) return not up or push(...) end
  _G.lvgl.build = function(...) builds = builds + 1 return build(...) end
  -- What the board is asked, by the command it reads out of the request, and its answer to that one kept back.
  FC.dynamicReply = function(command)
    answers = command
    if landing and command == 73 then asked = asked + 1 end
  end
  Stubs.pushFrame = function(...)
    if waiting and landing and answers == 73 then waiting[#waiting + 1] = { ... } else pushFrame(...) end
  end
  local turns = countTurns()
  run(w, 10, event)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
  run(w, 10, event)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 4, 60, 1500
  run(w, 30, event)
  up = false
  run(w, 30, event)
  up = true
  run(w, 60, event)
  expect(w.flightMode == "inflight" and w.built == true, "control: " .. what .. " stands in flight behind a loss", w.flightMode)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 0, 0, 0, 0
  landing = true
  pace(step)
  local before = _G.rfsuite.session.telemetryConfigRecord
  -- In passes behind the disarm: where the answer was let go, the scene was built, the next logic tick ran, the answer was taken in.
  local freed, built, tick, taken
  local passes, busy, held = 0, 0, 0
  for i = 1, 2600 // step do
    if w._job == nil and w.flightMode == "postflight" and waiting and #waiting > 0 then w.built, w.renderKey = false, nil end
    local job = w._job and w._job.kind
    job = w.flightMode == "postflight" and (job == "scene" or job == "fs_theme") and job or nil
    if job and waiting and #waiting > 0 then
      freed, held = i, #waiting
      for _, frame in ipairs(waiting) do pushFrame(table.unpack(frame)) end
      waiting = nil
    end
    turns.n, builds = 0, 0
    local ticked = w._lastLogicTick
    run(w, 1, event)
    if job then
      passes = passes + 1
      if turns.n > 0 then busy = busy + 1 end
      if builds > 0 and freed then built = built or i end
    end
    if built and i > built and w._lastLogicTick ~= ticked then tick = tick or i end
    local record = _G.rfsuite.session.telemetryConfigRecord
    if record ~= nil and record ~= before then taken = taken or i end
  end
  pace(10)
  FC.dynamicReply, Stubs.pushFrame = nil, pushFrame
  local when = string.format("let go in %s, built in %s, next logic tick in %s, taken in %s", tostring(freed), tostring(built), tostring(tick), tostring(taken))
  expect(w.flightMode == "postflight" and asked == 1 and held > 0 and built ~= nil and tick ~= nil and (not alone or shows(screen(), "landed")),
    "control: " .. what .. " builds its screen behind the landing, with the board's answer waiting", asked .. " asked, " .. when)
  if alone then
    expect(busy == 0 and freed == built, what .. ": the build has its pass to itself", busy .. " of " .. passes .. " with a turn, " .. when)
    expect(taken ~= nil and taken == tick and (taken - built) * step <= 10 + step,
      what .. ": the answer is taken in with the next logic tick, 100 ms and a pass later at most", when)
  else
    expect(passes > 1 and busy == passes and taken ~= nil and taken == freed,
      what .. ": a build over several passes keeps the turns of the queue", busy .. " of " .. passes .. " with a turn, " .. when)
  end
  expect(w.connectionReady == true, what .. ": the board is known again behind it")
end

-- A view of a theme may carry the name of a scene's job. It is a view all the same: the pass that reads its file has the queue's
-- turn, and the one that builds it has none.
do
  local w, Views = dashboard("user/draws")
  local turns = countTurns()
  run(w, 10, 0)
  for _, id in ipairs({ "other", "scene", "fs_theme" }) do
    Views.navigate(w, "openView:" .. id)
    local seen = {}
    for _ = 1, 20 do
      local job = w._job
      turns.n = 0
      run(w, 1, 0)
      if job and Views.find(w, id) and job.kind == id and Views.top(w) == id then seen[#seen + 1] = turns.n end
    end
    expect(shows(screen(), "view") and table.concat(seen, " ") == "1 0", "a view named " .. id .. ": a turn beside its file, none beside its build",
      table.concat(seen, " "))
    Views.navigate(w, "closeView")
    run(w, 6, 0)
  end
end

-- What is not known is a dash, on the suite's page and in the data: an arm state that was never read is not "disarmed", "ready"
-- or "safe", and a signal strength is no link quality.
do
  local core = "/SCRIPTS/RFSUITE/core/widgets/dashboard/theme_views/detail.lua"
  local function both(name, state)
    dashboard("system/rfstatus")
    state.fuelLevels, state.scheme, state.themeConfig = { low = 30, critical = 15 }, "light", {}
    state.derived, state.rfConnected = state.derived or {}, true
    local view, texts, children = loadScript(core)({}, name, nil, state), {}, {}
    view.build(children, { x = 0, y = 0, w = 800, h = 480 }, state, { action = function() end })
    for _, node in ipairs(children) do
      if node.type == "label" then texts[#texts + 1] = type(node.text) == "function" and node.text() or node.text end
    end
    return view.page(state).by, " | " .. table.concat(texts, " | ") .. " | "
  end
  local function said(texts, word) return string.find(texts, " | " .. word .. " | ", 1, true) ~= nil end
  for _, case in ipairs({ { "never read", false, 0 }, { "never read, with a reason", false, 128 }, { "read", true, 0 } }) do
    local by, texts = both("status", { armed = false, armedSeen = true, armedTaken = case[2], armDisableSeen = case[2] or case[3] ~= 0,
      armDisableFlags = case[3], throttlePercent = 0 })
    local words = said(texts, string.upper(Words.urban_disarmed)) or said(texts, Words.urban_ready_to_arm) or said(texts, Words.urban_throttle_safe)
    expect(words == case[2], "the arm state " .. case[1] .. ": the page", texts)
    local reason = case[3] ~= 0
    if case[2] then
      expect(by.arm.value() == Words.urban_disarmed and by.arming.level() == "ok" and by.throttle.value() == Words.urban_throttle_safe,
        "the arm state " .. case[1] .. ": the data", by.arm.value())
    else
      expect(by.arm.value() == "-" and by.throttle.value() == "-" and by.arming.level() == (reason and "error" or nil)
        and (by.arming.value() == "-") == not reason, "the arm state " .. case[1] .. ": the data", by.arm.value() .. ", " .. by.arming.value())
    end
  end
  local by, texts = both("status", { armed = false, armedTaken = true, armDisableFlags = 0, throttlePercent = 0 })
  expect(by.arm.value() == Words.urban_disarmed and by.arming.value() == "-" and by.arming.level() == nil
    and not said(texts, Words.urban_ready_to_arm), "the reasons never read: disarmed, and not ready", texts)
  by = both("status", { armed = false, armedTaken = false, armDisableFlags = 128 })
  expect(by.arming.value() == "-" and by.arming.list() == nil, "reasons of the board before: not said", by.arming.value())
  -- Through the dashboard: a radio without the two sensors, and with them.
  for _, there in ipairs({ false, true }) do
    local w, Views = dashboard("system/rfstatus", { before = function()
      if not there then Stubs.sensors["ARM"], Stubs.sensors["ARMD"], Stubs.sensors["STAT"] = nil, nil, nil end
    end })
    run(w, 10, 0)
    local nodes = open(w, Views, "status")
    expect(#nodes > 20 and shows(nodes, Words.urban_ready_to_arm) == there
      and shows(nodes, string.upper(Words.urban_disarmed)) == there and shows(nodes, Words.urban_throttle_safe) == there,
      "the arm sensors " .. (there and "there" or "missing") .. ": the page says so")
  end
  for _, source in ipairs({ "RQly", "1RSS", "2RSS" }) do
    local quality = source == "RQly"
    local state = { lq = quality and 96 or -80, lqSource = source, rss1 = -80 }
    local by, texts = both("link", state)
    expect((by.rq.value() == "96") == quality and (by.rq.percent() == 96) == quality and (quality or by.rq.value() == "-")
      and not said(texts, "-80%"), source .. ": the link quality", by.rq.value() .. texts)
    expect(both("telemetry", state).link.value() == (quality and "96" or "-"), source .. ": its tile")
  end
end

-- Deck, Grid and Urban: the same picture under both names.
for _, theme in ipairs({ "deck", "grid", "urban" }) do
  local w, Views = dashboard("system/" .. theme)
  run(w, 10, 0)
  for _, view in ipairs(VIEWS) do
    local trees = {}
    for i, id in ipairs({ theme .. "_" .. view, "detail_" .. view }) do
      Views.navigate(w, "openView:" .. id)
      run(w, 14, 0)
      local out = {}
      for _, node in ipairs(Views.top(w) == id and screen() or {}) do
        for _, k in ipairs({ "type", "x", "y", "w", "h", "text", "font", "color" }) do out[#out + 1] = tostring(node[k]) end
      end
      trees[i] = table.concat(out, " ")
      Views.navigate(w, "closeView")
      run(w, 6, 0)
    end
    expect(#trees[1] > 500 and trees[1] == trees[2], theme .. ": detail_" .. view .. " is its own " .. view .. " view", #trees[1])
  end
  expect(count("theme_views/detail.lua") == 0, theme .. ": and the widget's is never read")
end

-- ---------------------------------------------------------------------------
-- Every text in its place
-- ---------------------------------------------------------------------------

do
  dashboard("system/rfstatus")
  -- The font sizes the stubs do not name, with the values the radio gives them.
  _G.STDSIZE, _G.TINSIZE, _G.XLSIZE = 0, 0x200, 0x700
  local Widths = assert(loadfile("bin/dashboard/edgetx_font_widths.lua"))()
  local FACES = { [TINSIZE] = "XXS", [SMLSIZE] = "XS", [_G.STDSIZE] = "STD", [MIDSIZE] = "L",
    [DBLSIZE] = "bold_XL", [_G.XLSIZE] = "bold_LXL", [XXLSIZE] = "bold_XXL" }
  local set
  local function size(text, font)
    local widths, width = Widths[set][FACES[font or 0]] or Widths[set].STD, 0
    for _, code in utf8.codes(tostring(text)) do width = width + (widths[code] or widths[48]) end
    return width, widths.line
  end
  lcd.sizeText = size
  local bundle
  local real = _G.loadScript
  _G.loadScript = function(path, ...)
    if not string.find(path, "theme_views/", 1, true) then return real(path, ...) end
    return packaged(path, bundle)
  end
  _G.rfsuite.session.batteryConfig = { vbatmincellvoltage = 330, vbatwarningcellvoltage = 350, vbatfullcellvoltage = 420,
    consumptionWarningPercentage = 35, batteryCapacity = 12000, batteryCapacity_0 = 12000, batteryCapacity_1 = 0 }
  -- Every reading there is, each at the widest it is sized for: twelve at a time, and three at a time, where a single row of
  -- tiles is tall and its text as large as it gets.
  local sets, wide = { false }, {}
  bundle = English
  local core = "/SCRIPTS/RFSUITE/core/widgets/dashboard/theme_views/"
  for _, many in ipairs({ 12, 3 }) do
    local first = true
    for _, def in ipairs(loadScript(core .. "readings.lua")(loadScript(core .. "helpers.lua")(), function() end).SOURCES) do
      if def.id ~= "none" then
        if first or #sets[#sets] == many then sets[#sets + 1], first = {}, false end
        table.insert(sets[#sets], def.id)
        for _, side in ipairs(def.source and { "", "-", "+" } or {}) do wide[def.source .. side] = tonumber(def.sample) end
      end
    end
  end
  expect(#sets == 1 + 4 + 15, "control: 43 readings in four pages of twelve and fifteen of three", #sets)
  local seen, whole, worst = 0, 0, {}
  for _, locale in ipairs({ "en", "de" }) do
    bundle = assert(loadfile(SRC .. "i18n/" .. locale .. ".lua"))()
    for _, zone in ipairs({ { 800, 480, "lrg" }, { 480, 320, "std" }, { 480, 272, "std" } }) do
      set = zone[3]
      for _, step in ipairs({ -1, 0, 1 }) do
        for _, spacing in ipairs({ 0.5, 1, 1.5 }) do
          local shared = {}
          for page = 1, #VIEWS + #sets - 1 do
            local view, tiles = VIEWS[page] or "telemetry", page > #VIEWS and sets[page - #VIEWS + 1] or nil
            local module = loadScript(core .. "detail.lua")(shared, view,
              function() return { textStep = step, spacing = spacing, telemetry = tiles } end, {})
            for _, armed in ipairs(tiles and { false } or { false, true }) do
              local children = {}
              local state = {
                scheme = "light", fuelLevels = { low = 30, critical = 15 }, rfConnected = true, armed = armed, armedTaken = true, armDisableSeen = true, governor = 7,
                throttlePercent = 100, armDisableFlags = armed and 0 or 0x2100, batteryCellCount = 12, voltage = 50.4, batteryProfile = armed and 1 or 2,
                batteryPick = { selectedId = "a", byId = { a = { name = "Goblin 700 pack number 12", targetProfile = 0 } } }, fuel = 100,
                fuelTelemetrySeen = true, consumedMah = view == "battery" and 12000 or 5000, rpm = 9999, current = 188.8, escTemp = 110, mcuTemp = 80,
                bec_voltage = 12.35, watts = 8500, lq = 100, rss1 = -110, rss2 = -110, themeConfig = {},
                eventLog = { { kind = "governor", value = 7, level = 1, time = "12:00:00" },
                  { kind = "disconnected", level = 2, time = "12:00:01" } },
                derived = { model_name = "Goblin 700 Competition", link_packet_rate = "333Hz Full", link_diversity = true,
                  link_floor = -105, TQly = 100, TPWR = 1000, TRSS = -110, RSNR = -10, TSNR = -10,
                  esc_status_live = "SCORP ESC OK", esc_status_live_level = 1 },
                flight = { last = { minLq = 100, maxLq = 100, minVoltage = 40.2, maxVoltage = 50.4, minCurrent = 0, maxCurrent = 188.8,
                  minRpm = 1000, maxRpm = 9999, minFuel = 20, maxConsumedMah = 5000, minEscTemp = 20, maxEscTemp = 110,
                  maxMcuTemp = 80, minBecVoltage = 12.1, maxBecVoltage = 12.4, maxWatts = 8500, maxThrottlePercent = 100 } },
              }
              if tiles then
                for source, value in pairs(wide) do state.derived[source] = value end
                state.derived.esc_status, state.derived.esc_status_level = "SCORPION OVERTEMP", 3
              end
              module.build(children, { x = 0, y = 0, w = zone[1], h = zone[2] }, state, { action = function() end })
              local where = string.format("%s %dx%d step %d spacing %.1f", locale, zone[1], zone[2], step, spacing)
              -- What each text covers, as wide as it is and where its alignment puts it: no two may meet.
              local covers = {}
              if view == "battery" then whole = whole + (#children > 40 and 1 or 0) end
              for _, node in ipairs(children) do
                if node.type == "label" and not (type(node.visible) == "function" and node.visible() == false) then
                  local text = type(node.text) == "function" and node.text() or node.text
                  local font = type(node.font) == "function" and node.font() or node.font
                  seen = seen + 1
                  local over = size(text or "", font) - node.w
                  local low = node.y + node.h - zone[2]
                  local width = math.min(size(text or "", font), node.w)
                  local x = node.x
                  if node.align == RIGHT then x = x + node.w - width elseif node.align == CENTER then x = x + (node.w - width) // 2 end
                  if text ~= nil and text ~= "" then
                    for _, other in ipairs(covers) do
                      if x < other.x + other.w and other.x < x + width
                        and node.y < other.y + other.h - 1 and other.y < node.y + node.h - 1 then
                        local key = string.format("%s: %s over %s", view, text, other.text)
                        local meet = math.min(node.y + node.h - other.y, other.y + other.h - node.y)
                        worst[key] = worst[key] or { 0, where .. " (" .. meet .. " px)" }
                      end
                    end
                    covers[#covers + 1] = { x = x, y = node.y, w = width, h = node.h, text = text }
                  end
                  if over > 0 or low > 0 or node.x < 0 or node.x + node.w > zone[1] then
                    local key = string.format("%s, %s", view, tostring(text))
                    if worst[key] == nil or over > worst[key][1] then
                      worst[key] = { over, string.format("%s: %d px too wide, %d px below", where, over, low) }
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  local n = 0
  for key, w in pairs(worst) do n = n + 1; expect(false, "fits: " .. key, w[2]) end
  expect(whole == 108, "the battery is drawn in every size", whole)
  expect(seen > 5000 and n == 0, "every text fits its place", seen .. " texts, " .. n .. " do not")
end

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
