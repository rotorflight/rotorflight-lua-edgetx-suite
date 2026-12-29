-- The full screen views of the Deck, Grid and Urban themes exist once (widgets/dashboard/theme_views/); the file of the same
-- name in each theme's folder loads that one with the theme's name. Checked here, offline:
--
--   * every such file is the loader of its shared one and nothing else, with its own theme's name, and the shared file names
--     no theme;
--   * a view takes the common.lua, layout.lua and kit of its own theme and no file of another, also with the three themes
--     loaded side by side from one compiled chunk;
--   * every view draws its title and controls in full screen, and the link view in the widget zone, where it binds no press;
--   * what the views draw with stands once (helpers.lua, readings.lua): no theme writes one of those functions or readings a
--     second time, and yet each theme draws with its own colours, its own arm colours and its own battery steps;
--   * the old paths answer what a pilot's own copy of a theme asks them for;
--   * a switch through the three themes and back leaves nothing of the themes left behind loaded, the memory comes back,
--     and a theme a second widget still shows is not taken from it.
--
--   lua5.3 bin/dashboard/verify_shared_theme_views.lua [--verbose]
local verbose = arg and arg[1] == "--verbose"
local SRC = "src/rfsuite/"
local THEMES = { "deck", "grid", "urban" }
local FILES = { "viewkit", "battview", "linkview", "statusview", "telemview", "toolsview" }
-- What the kit answered at its old path before the views were shared: the views of a copy made then call it there. A function by
-- how many arguments it takes, a table by its type, and what two of the functions hand back. Written down here and not read off
-- the kit, so a change of the kit that such a copy would not survive is red.
local KIT = { begin = 2, geometry = 1, header = 6, stepFace = 2, rowFonts = 1, stretch = 4, button = 11, unavailable = 8,
  outline = 7, outcome = 1, UD = "table", C = "table", T = "table" }
-- And the texts it read one by one: ten governor states and 27 arming reasons, which stand in two lists now.
local COPY_TEXTS = { gov_state_ = { "gov_states", 9 }, arm_flag_ = { "arm_flags", 26 } }
local GEOMETRY = { "x", "y", "w", "h", "pad", "gap", "textPad", "closeSize", "closeMargin", "font", "fontH" }
local ROW_FONTS = { "name", "nameH", "sub", "subH", "rowH", "lineH" }

local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. ((not ok and detail) and (": " .. tostring(detail)) or "")) end
end

local function read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return (string.gsub(text, "\r\n", "\n"))
end
local function code(text)
  return (string.gsub(string.gsub(text or "", "%-%-[^\n]*", ""), "%s+", " "))
end
local function themeFile(theme, file) return SRC .. "widgets/dashboard/themes/" .. theme .. "/" .. file .. ".lua" end
local function capital(theme) return string.upper(string.sub(theme, 1, 1)) .. string.sub(theme, 2) end

-- The files themselves.
local function loader(theme, file)
  local load = 'assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/' .. file
    .. '.lua", _G.rfsuite.loadMode or "bt"))("' .. theme .. '")'
  if file ~= "viewkit" then return " return " .. load .. " " end
  local global = "_G.__rfsuiteTheme" .. capital(theme) .. "ViewkitModule"
  return ' if type(_G) == "table" and type(' .. global .. ') == "table" then return ' .. global .. " end local K = " .. load
    .. " if K.UD then " .. global .. " = K end return K "
end
for _, file in ipairs(FILES) do
  local shared = read(SRC .. "widgets/dashboard/theme_views/" .. file .. ".lua")
  expect(shared ~= nil, file .. ": the shared file is there")
  for _, theme in ipairs(THEMES) do
    local own = code(read(themeFile(theme, file)))
    expect(own == loader(theme, file), theme .. "/" .. file .. " loads the shared file for its theme and does nothing else",
      #own .. " characters of code")
    -- The keys of the texts carry the name of the theme they were first written for.
    local text = shared and string.lower((string.gsub(code(shared), "@i18n%([%w_%.]+%)", "")))
    expect(text and not string.find(text, "%f[%a]" .. theme .. "%f[%A]") and not string.find(text, "__rfsuitetheme", 1, true),
      "the shared " .. file .. " names no theme", theme)
  end
end

-- What the views draw with, once: a function of the shared file that a theme writes again would be drawn with there alone.
for file, own in pairs({ helpers = "common", readings = "layout" }) do
  local shared = read(SRC .. "widgets/dashboard/theme_views/" .. file .. ".lua") or ""
  for _, theme in ipairs(THEMES) do
    local text, again, names = read(themeFile(theme, own)), {}, 0
    for name in string.gmatch(shared, "\nfunction [MR]%.([%w_]+)%(") do
      names = names + 1
      for _, form in ipairs({ "\nfunction %a+%.", "\nlocal function ", "\n[ML]%." }) do
        if string.find(text, form .. name .. " ?[=(]") then
          again[#again + 1] = name
          break
        end
      end
    end
    for _, form in ipairs(file == "readings" and { 'id = "%s", label', 'rawSource("%s", ' } or {}) do
      local pattern = string.gsub(string.gsub(form, "%(", "%%("), "%%s", "([%%w_]+)")
      for id in string.gmatch(shared, pattern) do
        for _, other in ipairs({ 'id = "%s", label', 'rawSource("%s", ' }) do
          if string.find(text, string.format(other, id), 1, true) then again[#again + 1] = "the reading " .. id end
        end
      end
    end
    expect(names > 5 and #again == 0, theme .. "/" .. own .. " writes nothing again that " .. file .. " has",
      names .. " functions; again: " .. table.concat(again, " "))
    expect(string.find(text, "theme_views/" .. file .. ".lua", 1, true) ~= nil, theme .. "/" .. own .. " starts from the shared " .. file)
  end
  local named = string.lower(code(shared))
  for _, theme in ipairs(THEMES) do
    expect(shared ~= "" and not string.find(named, "%f[%a]" .. theme .. "%f[^%a_]"), "the shared " .. file .. " names no theme", theme)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local loaded = {}
local ownCopy = {} -- card path -> source text, a pilot's theme
local function world()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  local real = _G.loadScript
  _G.loadScript = function(path, ...)
    loaded[#loaded + 1] = path
    if ownCopy[path] then return load(ownCopy[path], "@" .. path) end
    return real(path, ...)
  end
  loaded = {}
end

-- One theme's views, alone in a fresh state.
for _, theme in ipairs(THEMES) do
  world()
  local base = "widgets/dashboard/themes/" .. theme .. "/"
  local kit = _G.rfsuite.require(base .. "viewkit.lua")
  expect(type(kit) == "table" and kit.UD == _G.rfsuite.require(base .. "common.lua"),
    theme .. ": the kit draws with the theme's own common.lua")
  for name, kind in pairs(KIT) do
    local value = type(kit) == "table" and kit[name]
    expect(type(value) == "function" and debug.getinfo(value, "u").nparams == kind or type(value) == kind,
      theme .. ": the kit answers " .. name .. " at its old path as it did")
  end
  local answered, missing = 0, nil
  for prefix, list in pairs(COPY_TEXTS) do
    for i = 0, list[2] do
      local text = kit.T[prefix .. i]
      if type(text) == "string" and text == kit.T[list[1]][i] then answered = answered + 1 else missing = prefix .. i end
    end
  end
  expect(answered == 37 and kit.T.gov_state_10 == nil and kit.T.no_such_text == nil,
    theme .. ": the 37 texts an older copy asks for by their own names are answered, and no others", missing)
  local g = kit.geometry({ x = 0, y = 0, w = 800, h = 480 })
  local fonts = kit.rowFonts(g)
  for _, field in ipairs(GEOMETRY) do expect(g[field] ~= nil, theme .. ": geometry hands back " .. field) end
  for _, field in ipairs(ROW_FONTS) do expect(fonts[field] ~= nil, theme .. ": rowFonts hands back " .. field) end
  expect(_G["__rfsuiteTheme" .. capital(theme) .. "ViewkitModule"] == kit,
    theme .. ": the kit stands in the theme's own global, where the release finds it")
  for i = 2, #FILES do
    local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. base .. FILES[i] .. ".lua", "bt")
    local ok, view = pcall(chunk)
    expect(ok and type(view) == "table" and type(view.build) == "function", theme .. ": " .. FILES[i] .. " is a view", view)
  end
  local foreign, kits = nil, 0
  for _, path in ipairs(loaded) do
    for _, other in ipairs(THEMES) do
      if other ~= theme and string.find(path, "/themes/" .. other .. "/", 1, true) then foreign = path end
    end
    if string.find(path, "theme_views/viewkit.lua", 1, true) then kits = kits + 1 end
  end
  expect(foreign == nil, theme .. ": no file of another theme is loaded", foreign)
  expect(kits == 1, theme .. ": one kit for all its views", kits)
end

-- The three side by side in one state, each shared file compiled once and its chunk run per theme, as the tool's loader does it.
do
  world()
  local real, chunks = _G.loadScript, {}
  _G.loadScript = function(path, ...)
    chunks[path] = chunks[path] or real(path, ...)
    return chunks[path]
  end
  local kits, views = {}, {}
  -- The kit a view's build draws with, read off the function itself.
  local function kitOf(view)
    for i = 1, 60 do
      local name, value = debug.getupvalue(view.build, i)
      if name == nil or name == "K" then return value end
    end
  end
  for _, theme in ipairs(THEMES) do
    local base = "widgets/dashboard/themes/" .. theme .. "/"
    kits[theme] = _G.rfsuite.require(base .. "viewkit.lua")
    views[theme] = {}
    for i = 2, #FILES do views[theme][FILES[i]] = loadScript(_G.rfsuite.paths.core .. "/" .. base .. FILES[i] .. ".lua", "bt")() end
  end
  for i, theme in ipairs(THEMES) do
    local other = THEMES[i % #THEMES + 1]
    expect(kits[theme] ~= kits[other], theme .. " and " .. other .. " side by side: each its own kit")
    for f = 2, #FILES do
      expect(views[theme][FILES[f]] ~= views[other][FILES[f]] and kitOf(views[theme][FILES[f]]) == kits[theme],
        theme .. " side by side: its " .. FILES[f] .. " draws with its own kit")
    end
    expect(kits[theme].UD == _G.rfsuite.require("widgets/dashboard/themes/" .. theme .. "/common.lua") and kits[theme].C ~= kits[other].C,
      theme .. " side by side: its own common.lua and its own colours")
  end
  -- What the themes do not agree on stays theirs, although the function that reads it is shared.
  local ARMED = { deck = "warn", grid = "warn", urban = "ok" }
  local before = { bg = {}, armed = { rfConnected = true, armed = true } }
  for _, theme in ipairs(THEMES) do
    local UD = kits[theme].UD
    expect(UD.armedColor(before.armed)() == UD.C[ARMED[theme]] and UD.C.ok ~= UD.C.warn,
      theme .. ": armed in its own colour while the pilot has chosen none")
    before.bg[theme] = UD.C.bg
  end
  kits.grid.UD.applyScheme("dark")
  expect(kits.grid.C.bg ~= before.bg.grid and kits.deck.C.bg == before.bg.deck and kits.urban.C.bg == before.bg.urban,
    "Grid turned dark: Deck and Urban keep their colours")
  kits.deck.UD.beginBuild({ w = 480, h = 272 })
  kits.deck.UD.applyFrames({ tap_frames = "off" })
  expect(kits.deck.UD.tapFrames == false and kits.grid.UD.tapFrames == true and kits.urban.UD.tapFrames == true,
    "Deck's buttons without a frame: the others keep theirs")
  -- The steps the battery view draws with are the ones the theme's flight screen draws with, whatever they are.
  local function turns(theme, low, crit)
    local UD, C, seen = kits[theme].UD, kits[theme].C, {}
    local state = { fuelTelemetrySeen = true, fuelLevels = { low = low, critical = crit },
      themeConfig = { fuel_low = tostring(low), fuel_crit = tostring(crit) } }
    local level = UD.fuelLevel(state)
    for _, fuel in ipairs({ low + 1, low, crit + 1, crit }) do
      state.fuel = fuel
      local _, color = level()
      seen[#seen + 1] = color == C.bar_ok and "green" or color == C.bar_low and "yellow" or color == C.bar_crit and "red" or "?"
    end
    return table.concat(seen, " ")
  end
  for _, theme in ipairs(THEMES) do
    for _, pair in ipairs({ { 30, 15 }, { 60, 40 } }) do
      local seen = turns(theme, pair[1], pair[2])
      expect(seen == "green yellow yellow red",
        string.format("%s: the battery turns at the theme's own steps, %d and %d", theme, pair[1], pair[2]), seen)
    end
  end
  -- One list of readings; Grid adds seven of its own in front of the entry that switches a tile off.
  local lists = {}
  for _, theme in ipairs(THEMES) do
    local ids = {}
    for i, def in ipairs(_G.rfsuite.require("widgets/dashboard/themes/" .. theme .. "/layout.lua").SOURCES) do ids[i] = def.id end
    lists[theme] = ids
  end
  local deck, grid = table.concat(lists.deck, " "), table.concat(lists.grid, " ")
  expect(#lists.deck == 44 and deck == table.concat(lists.urban, " "), "Deck and Urban offer the same readings", #lists.deck)
  local own = " governor profile rate_profile battery_profile flight_time total_time flights none"
  expect(string.sub(deck, -5) == " none" and grid == string.sub(deck, 1, -6) .. own,
    "Grid offers them and seven of its own, which stand right before Off", grid)
end

-- The dashboard itself: a theme set, its views opened in full screen, the next theme.
local BY_VIEW = { "menu", "link", "telemetry", "battery", "status" }
local TITLE = { menu = "view_tools", link = "view_link", telemetry = "view_telemetry", battery = "view_battery", status = "view_status" }
-- What the tree on screen holds: its texts, how many nodes, how many presses, and the first press in drawing order, which in a
-- view is the header's close box.
local function onScreen()
  local texts, nodes, presses, first, seen = {}, 0, 0, nil, {}
  local function walk(node)
    if seen[node] then return end
    seen[node] = true
    if type(node.type) == "string" then nodes = nodes + 1 end
    if type(node.press) == "function" then presses, first = presses + 1, first or node.press end
    for _, v in ipairs(node) do if type(v) == "table" then walk(v) end end
    for k, v in pairs(node) do
      if type(v) == "table" then walk(v)
      elseif k == "text" then
        if type(v) == "function" then local ok, text = pcall(v); v = ok and text or nil end
        if v ~= nil then texts[tostring(v)] = true end
      end
    end
  end
  walk(Stubs.lvgl.trees)
  return texts, nodes, presses, first
end
local API_DIR = SRC .. "tasks/msp/api"
local function apiFiles()
  local pipe, names = assert(io.popen("ls -1 " .. API_DIR)), {}
  for name in pipe:lines() do if string.find(name, "%.lua$") then names[#names + 1] = name end end
  pipe:close()
  table.sort(names)
  return names
end
local function run(w, n, event) for _ = 1, n do Stubs.tick(); w.refresh(w, event, nil) end end
local function dashboard()
  world()
  FC.loadReplies(API_DIR, apiFiles())
  Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
    ["1RSS"] = -42, ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end
  _G.getRSSI = function() return 100 end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 480 }, {})
  w.preferences = w.preferences or {}
  w.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  for _ = 1, 400 do run(w, 1); if w.connectionReady then break end end
  expect(w.connectionReady == true, "control: the board has connected")
  return w
end
-- The theme chosen, and each of its views opened once in full screen.
local function show(w, themePath, prefix)
  w.preferences.dashboard = { theme_preflight = themePath, standby_intro_seen = true,
    ["cfg_" .. string.gsub(themePath, "/", "_") .. "_link_switch"] = 7 }
  run(w, 30)
  expect(w.themePath == themePath and w.theme ~= nil and w.built == true, "control: " .. themePath .. " is on the dashboard", w.themePath)
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  local titles = _G.rfsuite.require("widgets/dashboard/themes/" .. prefix .. "/common.lua").T
  local drawn, missing = 0, {}
  -- The link view in the zone, while its switch holds.
  local getSwitchValue, held = _G.getSwitchValue, true
  _G.getSwitchValue = function(index, ...) if index == 7 then return held end return getSwitchValue(index, ...) end
  run(w, 14)
  local texts, nodes, presses = onScreen()
  expect(texts[titles.view_link] and nodes > 20 and presses == 0, themePath .. ": the link view shows in the zone and binds no press",
    nodes .. " nodes, " .. presses .. " presses")
  held = false
  run(w, 14)
  local after, scene = onScreen()
  expect(not after[titles.view_link] and scene > 20, themePath .. ": and the theme's own scene is back with its switch", scene .. " nodes")
  run(w, 10, 0)
  for _, view in ipairs(BY_VIEW) do
    local id = prefix .. "_" .. view
    local under = w._viewStack and #w._viewStack or 0
    Views.navigate(w, "openView:" .. id)
    run(w, 8, 0)
    local entry = Views.find(w, id)
    local shown, count, controls, close = onScreen()
    local ok = entry and entry.loaded and not entry.failed and Views.top(w) == id and shown[titles[TITLE[view]]] and count > 12
    if ok and close then close() end
    -- Closed is one view less on the stack; leaving full screen drops the stack itself (views.lua, `exitFullscreen`).
    if ok and Views.top(w) ~= id and w._viewStack ~= nil and #w._viewStack == under then
      drawn = drawn + 1
    else
      missing[#missing + 1] = string.format("%s (%d nodes, %d presses, on top: %s)", id, count, controls, tostring(Views.top(w)))
      Views.navigate(w, "closeView")
    end
    run(w, 4, 0)
  end
  expect(drawn == #BY_VIEW, themePath .. ": its five views draw in full screen and close by their close box", table.concat(missing, " "))
  run(w, 10)
  _G.getSwitchValue = getSwitchValue
end
local function leftovers(keep)
  local found = {}
  for path in pairs(_G.rfsuite.modules) do
    local theme = string.match(path, "/dashboard/themes/([^/]+)/")
    if (theme and theme ~= keep and theme ~= "default") or string.find(path, "/theme_views/", 1, true) then found[#found + 1] = path end
  end
  for name in pairs(_G) do
    local theme = type(name) == "string" and string.match(name, "^__rfsuiteTheme(%u%l+)%u%l+Module$")
    if theme and theme ~= capital(keep) and theme ~= "Default" then found[#found + 1] = name end
  end
  table.sort(found)
  return found
end
-- How much more the dashboard may hold with Grid shown again, in kB of desktop Lua: 2.2 when this was written, the same after two
-- rounds and after seven, and about 65 with the kits of the other two themes kept behind. Red while no leftover is named: look
-- first for a library only Deck or Urban loads, which stays by design, or for a step in which Lua's own tables grow.
local MEMORY_KB = 20
local function kb() collectgarbage(); collectgarbage(); return collectgarbage("count") end

do
  local w = dashboard()
  -- The figure stands with Grid shown and its views opened, before Urban and Deck; the same state again after the others.
  local first, most = nil, 0
  for round = 1, 2 do
    for _, theme in ipairs({ "grid", "urban", "deck", "grid" }) do
      show(w, "system/" .. theme, theme)
      local left = leftovers(theme)
      expect(#left == 0, "round " .. round .. ", " .. theme .. ": nothing of another theme stays loaded", table.concat(left, " "))
      if theme == "grid" then
        -- What this test and its stubs write down grows with every pass and is not the dashboard's.
        loaded, Stubs.published, Stubs.telemetryFrames, _G.rfsuite.log_history = {}, {}, {}, {}
        local now = kb()
        first = first or now
        most = math.max(most, now - first)
        if verbose then print(string.format("     memory with Grid shown: %.1f kB, %+.1f", now, now - first)) end
      end
    end
  end
  expect(most < MEMORY_KB, "the memory comes back after a round through the three themes", string.format("%.1f kB more", most))
  local before, held = kb(), {}
  for i = 1, 400 do held[i] = { i, tostring(i) } end
  expect(kb() - before > 20 and #held == 400, "control: 400 tables kept on purpose show in that figure")
end

-- Two dashboards: the second keeps showing Grid while the first goes on to another theme.
do
  local w = dashboard()
  show(w, "system/grid", "grid")
  -- Every widget on the radio runs the runtime's file for itself (WIDGETS/rfsuite/app.lua), so the second gets a chunk of its own.
  local second = loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/runtime.lua", "bt")().new({ x = 0, y = 0, w = 800, h = 480 }, {})
  second.preferences = { dashboard = { theme_preflight = "system/grid", standby_intro_seen = true } }
  run(second, 30)
  local kitPath = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/grid/viewkit.lua"
  local kit = _G.rfsuite.require(kitPath)
  show(w, "system/urban", "urban")
  expect(second.themePath == "system/grid" and _G.rfsuite.modules[kitPath] == kit and _G.__rfsuiteThemeGridViewkitModule == kit,
    "a second dashboard on Grid keeps Grid's kit while the first shows Urban", second.themePath)
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  run(second, 10, 0)
  Views.navigate(second, "openView:grid_battery")
  run(second, 8, 0)
  expect(Views.top(second) == "grid_battery" and onScreen()[kit.T.view_battery] and _G.rfsuite.require(kitPath) == kit,
    "and opens Grid's battery view with that kit", Views.top(second))
  Views.navigate(second, "closeView")
  run(second, 4, 0)
  second.preferences = { dashboard = { theme_preflight = "system/urban", standby_intro_seen = true } }
  second.themePath = nil
  run(second, 30)
  expect(_G.rfsuite.modules[kitPath] == nil and _G.__rfsuiteThemeGridViewkitModule == nil,
    "and it goes once neither shows Grid", second.themePath)
end

-- A pilot's own copy of Grid, in the user folder.
local function copyCase(label, viewSource)
  ownCopy = {}
  local folder = "/SCRIPTS/RFSUITE/user/dashboard/mygrid/"
  for _, file in ipairs({ "init", "flight", "postflight", table.unpack(FILES) }) do
    ownCopy[folder .. file .. ".lua"] = viewSource(file) or read(themeFile("grid", file))
  end
  local w = dashboard()
  show(w, "user/mygrid", "grid")
  local own, seen = 0, {}
  for _, path in ipairs(loaded) do
    if string.sub(path, 1, #folder) == folder and string.find(path, "view.lua", 1, true) and not seen[path] then
      own, seen[path] = own + 1, true
    end
  end
  expect(own >= #BY_VIEW, label .. ": the copy's own view files were read", own)
  ownCopy = {}
end
copyCase("a copy of Grid made now", function() end)
-- Before: each view file carried the whole view and asked the shipped Grid for its kit, common.lua and layout.lua. Made here
-- from the shared file, so what this holds is the way through the old paths; what the old views ask of the kit is KIT above.
copyCase("a copy of Grid made before the views were shared", function(file)
  local text = read(SRC .. "widgets/dashboard/theme_views/" .. file .. ".lua")
  return text and (string.gsub(text, "local theme = %.%.%.", 'local theme = "grid"'))
end)

Stubs.releaseCard()
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
