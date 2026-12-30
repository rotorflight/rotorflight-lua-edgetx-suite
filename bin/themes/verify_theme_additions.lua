-- What version 2 of the theme contract adds (docs/developer/dashboard-themes.md, "The version of the contract"), one group
-- of checks for each addition. Run from the repository root:
--
--   lua5.3 bin/themes/verify_theme_additions.lua [--verbose | --self-test]
--
-- The suite's own files run on a card in memory. Beside each addition stands what it costs a theme that does not use it.
--
-- --self-test changes the suite's files, one change at a time; every change has to fail a check.
-- Exit status: 0 green, 1 a FAIL line was printed.

local verbose, selfTest = arg[1] == "--verbose", arg[1] == "--self-test"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local SRC, CORE, USER = "src/rfsuite/", "/SCRIPTS/RFSUITE/core/", "/SCRIPTS/RFSUITE/user/dashboard/"

local checks, failures, quiet = 0, 0, false
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not quiet then print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "")) end
  elseif verbose then print("ok   " .. label) end
end

local function bytes(path)
  local f = assert(io.open(path, "rb"))
  local text = f:read("a")
  f:close()
  return (string.gsub(text, "\r\n", "\n"))
end

local function put(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

-- What the theme checker (bin/themes/validate.lua) says about a theme of these files: whether it is green, and its words.
local themeFolder = nil
local function judge(files)
  if themeFolder == nil then
    themeFolder = os.tmpname()
    os.remove(themeFolder)
    assert(os.execute("mkdir " .. themeFolder))
  end
  for name, text in pairs(files) do put(themeFolder .. "/" .. name, text) end
  local green = os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. themeFolder .. " > " .. themeFolder .. "/out 2>&1") == true
  return green, bytes(themeFolder .. "/out")
end
local function dropFolder()
  if themeFolder then os.execute("rm -r " .. themeFolder) end
end

-- The board's answers: the dashboard waits with a phase until the board has said which one it is.
local API_DIR = SRC .. "tasks/msp/api"
local apiFiles = {}
do
  local pipe = assert(io.popen("ls -1 " .. API_DIR))
  for name in pipe:lines() do if string.match(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
  table.sort(apiFiles)
end

-- The one change of a self-test run: { file, from, to, applied }, taken wherever that file is loaded.
local mutation = nil

local function newWorld()
  Stubs.install(".")
  Stubs.installTool()
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  local plainLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if mutation and path == CORE .. mutation[1] then
      local text = bytes(SRC .. mutation[1])
      local first, last = string.find(text, mutation[2], 1, true)
      assert(first and not string.find(text, mutation[2], last + 1, true), "anchor not found exactly once: " .. mutation[2])
      mutation.applied = true
      return assert(load(string.sub(text, 1, first - 1) .. mutation[3] .. string.sub(text, last + 1), "@" .. path))
    end
    return plainLoad(path, mode)
  end
end

-- ---------------------------------------------------------------------------
-- A dashboard with a board, and what stands on its screen
-- ---------------------------------------------------------------------------

local GROUND = { ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
  ["1RSS"] = -42, ["PID#"] = 1, ["RTE#"] = 1, ["Tesc"] = 41, ["Vbec"] = 8.1, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0,
  ["RFMD"] = 7, ["RSNR"] = 9, ["TSNR"] = 7, ["TQly"] = 100, ["TRSS"] = -50, ["TPWR"] = 100 }

-- Every text on the screen, its function asked as EdgeTX does, in drawing order.
local function texts()
  local out = {}
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      local visible = node.visible
      if type(visible) == "function" then visible = visible() end
      if visible ~= false then
        if node.text ~= nil then out[#out + 1] = tostring(type(node.text) == "function" and node.text() or node.text) end
        if type(node.children) == "table" then walk(node.children) end
      end
    end
  end
  for _, tree in ipairs(Stubs.lvgl.trees) do walk(tree) end
  return table.concat(out, "\n")
end
local function shows(text) return string.find(texts(), text, 1, true) ~= nil end

local function newWidget(theme, zone)
  for k, v in pairs(GROUND) do Stubs.sensors[k] = v end
  _G.rfsuite.require("tasks/msp/runtime.lua").isFblConnected = function() return true end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new(zone or { x = 0, y = 0, w = 800, h = 458 }, {})
  w.preferences = w.preferences or {}
  w.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  return w
end
local function pass(w, times)
  for _ = 1, times or 1 do
    Stubs.tick()
    -- The dashboard works out the phase where a reading has moved: this one always does.
    Stubs.sensors["Curr"] = 3 + _G.getTime() % 7 / 10
    w.refresh(w, nil, nil)
  end
end
-- Passes until the scene of `phase` stands.
local function settle(w, phase)
  for i = 1, 1200 do
    pass(w)
    if i > 50 and w.connectionReady == true and w._job == nil and w.built and w.flightMode == phase and w.theme then return true end
  end
  return false
end

-- ---------------------------------------------------------------------------
-- suite.log
-- ---------------------------------------------------------------------------

local function logChecks()
  newWorld()
  _G.rfsuite.preferences = { general = { debug_level = "off" } }
  local Log = _G.rfsuite.require("lib/log.lua")
  _G.rfsuite.Log = Log
  local suite = _G.rfsuite.require("widgets/dashboard/theme_api.lua").of(USER .. "mine/")
  local printed, plainPrint = {}, print
  local function run(level, body)
    _G.rfsuite.preferences.general.debug_level = level
    _G.rfsuite.log_history, printed = {}, {}
    _G.print = function(line) printed[#printed + 1] = line end
    local ok, err = pcall(body)
    _G.print = plainPrint
    check(ok, "nothing raises at " .. level, err)
    return _G.rfsuite.log_history
  end
  -- A value that says when it is made a text.
  local made = 0
  local dear = setmetatable({}, { __tostring = function() made = made + 1 return "dear" end })

  local ring = run("off", function() suite.log("debug", "%s", dear) suite.log("trace", "%s", dear) end)
  check(#ring == 0 and #printed == 0 and made == 0, "with the log off debug and trace write and make nothing", made)
  ring = run("trace", function() suite.log("trace", "%s of %d", dear, 3) end)
  check(#ring == 1 and ring[1].msg == "dear of 3" and ring[1].level == "trace" and ring[1].tag == "theme.user/mine",
    "a line that is asked for: text, level and the theme's name", ring[1] and ring[1].tag .. " " .. ring[1].msg)
  check(#printed == 1, "and it reaches the console", #printed)
  ring = run("debug", function() suite.log("nonsense", "a") suite.log(nil, "b") suite.log("off", "c") end)
  check(#ring == 3 and ring[1].level == "debug" and ring[3].level == "debug", "a level there is none of is debug", #ring)
  ring = run("off", function() suite.log("off", "c") suite.log("WARN", "d") end)
  check(#ring == 0, "and gets past no bound", #ring)
  run("trace", function() suite.log("debug", "%d", "no number") suite.log("debug", nil) suite.log("debug", {}) end)

  -- A theme that writes in each pass: the suite's own lines stay in the list.
  ring = run("off", function()
    Log.emit("rfsuite", "the suite's own", "warn")
    for i = 1, 500 do suite.log(i % 2 == 0 and "error" or "info", "pass %d", i) end
  end)
  check(ring[1] and ring[1].msg == "the suite's own" and #ring == 22, "a theme cannot push the suite's lines out", #ring)
  check(ring[21].msg == "pass 20" and string.find(ring[22].msg, "no more lines", 1, true) ~= nil, "its last line says so", ring[22].msg)
  ring = run("debug", function() suite.log("debug", "still there") end)
  check(#ring == 1, "debug goes on behind that", #ring)
  -- Another theme has lines of its own, and one that is loaded anew has them again.
  local Api = _G.rfsuite.require("widgets/dashboard/theme_api.lua")
  ring = run("off", function() Api.of(USER .. "other/").log("warn", "a") end)
  check(#ring == 1, "the bound is each theme's own", #ring)
  _G.rfsuite.modules[USER .. "mine/"] = nil
  ring = run("off", function() Api.of(USER .. "mine/").log("warn", "a") end)
  check(#ring == 1, "a theme loaded anew may write again", #ring)

  _G.rfsuite.Log = nil
  check(pcall(suite.log, "debug", "a"), "without the log nothing raises")
end

-- ---------------------------------------------------------------------------
-- `units` and `tempColors` in a look
-- ---------------------------------------------------------------------------

-- The suite's telemetry view for a look, with an ESC at 85 °C and a flight controller at 95: the units among its texts, the
-- colours of the two temperatures, the view's colours and its nodes. Beside the three units it has ten texts.
local function telemetry(look)
  local make = assert(loadScript(CORE .. "widgets/dashboard/theme_views/detail.lua"))
  local levels = { low = 30, critical = 15 }
  local state = { escTemp = 85, mcuTemp = 95, voltage = 22.2, scheme = "light", fuelLevels = levels, derived = {},
    units = { temperature = "C", altitude = "m" }, flight = {}, themeConfig = {}, batteryCellCount = 6 }
  local shared, nodes = {}, {}
  make(shared, "telemetry", look, state).build(nodes, { x = 0, y = 0, w = 800, h = 480 }, state, nil)
  local units, colors = 0, {}
  for _, node in ipairs(nodes) do
    if node.type == "label" then units = units + 1 end
    if type(node.text) == "function" and (node.text() == "85" or node.text() == "95") then
      colors[node.text()] = type(node.color) == "function" and node.color() or node.color
    end
  end
  return units - 10, colors, shared.UD.C, nodes
end

local function lookChecks()
  newWorld()
  local tiles = { "voltage", "esc_temp", "mcu_temp" }
  local function asked(own)
    return function() return { telemetry = tiles, units = own.units, tempColors = own.tempColors } end
  end
  local units, colors, C = telemetry(asked({}))
  check(units == 3 and colors["85"] == C.text and colors["95"] == C.text, "without the two fields: units, and no colour", units)
  units, colors, C = telemetry(asked({ units = false }))
  check(units == 0 and colors["85"] == C.text, "units = false leaves them off", units)
  units, colors, C = telemetry(asked({ tempColors = "standard" }))
  check(units == 3 and colors["85"] == C.text and colors["95"] == C.crit, "the standard steps", tostring(colors["85"]) .. " " .. tostring(colors["95"]))
  units, colors, C = telemetry(asked({ tempColors = "early" }))
  check(colors["85"] == C.warn and colors["95"] == C.crit, "the early steps")
  units, colors, C = telemetry(asked({ units = "no", tempColors = 7 }))
  check(units == 3 and colors["85"] == C.text, "nonsense is the suite's own", units)
  -- What a theme that names neither pays in functions asked on every frame: none more than one without a look.
  local function getters(look)
    local n = 0
    for _, node in ipairs((select(4, telemetry(look)))) do if type(node.color) == "function" then n = n + 1 end end
    return n
  end
  check(getters(asked({})) == getters(asked({ units = false })) and getters(asked({ tempColors = "early" })) == getters(asked({})) + 2,
    "a colour is asked on a frame only where one was named", getters(asked({})))

  if selfTest then return end
  local function checker(fields)
    return judge({ ["init.lua"] = 'return { name = "T", contract = 2, preflight = "widget.lua", look = "look.lua" }',
      ["widget.lua"] = "return { build = function() return {} end }", ["look.lua"] = "return function() return { " .. fields .. " } end" })
  end
  check(checker('units = false, tempColors = "early"'), "checker: both fields are taken")
  local green, words = checker('units = "off"')
  check(not green and string.find(words, "units = off", 1, true) ~= nil, "checker: units that are no boolean", words)
  green, words = checker('tempColors = true')
  check(not green and string.find(words, "tempColors = true", 1, true) ~= nil, "checker: steps there are none of", words)
end

-- ---------------------------------------------------------------------------
-- The size of the model's picture
-- ---------------------------------------------------------------------------

local function pictureChecks()
  newWorld()
  local pictures, opened, asked = { ["/IMAGES/Goblin.png"] = { 300, 180 }, ["/IMAGES/Broken.png"] = { 0, 0 } }, {}, 0
  _G.Bitmap = {
    open = function(path) opened[#opened + 1] = path return pictures[path] end,
    getSize = function(picture) return picture[1], picture[2] end,
  }
  _G.fstat = function(path) if pictures[path] or path == "/IMAGES/Raises.png" then return { attrib = 0 } end end
  local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
  local plain = Utils.mapTelemetrySource
  Utils.mapTelemetrySource = function(name, state) if name == "model_image_size" then asked = asked + 1 end return plain(name, state) end
  _G.rfsuite.session = { modelName = "Goblin" }
  local Derived = _G.rfsuite.require("widgets/dashboard/derived.lua")
  local state = {}
  local function size(sources)
    Derived.build(state, sources)
    local s = state.derived.model_image_size
    return s and s.w .. "x" .. s.h or "none"
  end
  check(size({ "rpm" }) == "none" and #opened == 0, "a theme that does not name it: no picture is read", #opened)
  check(size({ "model_image_size" }) == "300x180", "the picture's width and height", state.derived.model_image)
  local first = state.derived.model_image_size
  size({ "model_image_size" })
  check(#opened == 1 and state.derived.model_image_size == first, "read once, and no new table with each reading", #opened)
  check(asked == 0, "it is not looked for among the sensors", asked)
  for name, label in pairs({ Broken = "a picture without a size", Raises = "a file that is no picture" }) do
    _G.rfsuite.session.modelName = name
    check(size({ "model_image_size" }) == "none", label, state.derived.model_image)
  end
  _G.rfsuite.session.modelName = "Goblin"
  check(size({ "model_image_size" }) == "300x180", "another model has its own")
  _G.rfsuite.session.modelName, _G.Bitmap = "Broken", nil
  check(size({ "model_image_size" }) == "none", "a radio that cannot tell")

  if selfTest then return end
  local function checker(sources, text)
    return (judge({ ["init.lua"] = 'return { name = "T", contract = 2, preflight = "widget.lua" }',
      ["widget.lua"] = "return { sources = { " .. sources .. " }, build = function(_, state) return { { type = \"label\", x = 0, y = 0, text = tostring("
        .. text .. ") } } end }" }))
  end
  check(checker('"model_image_size"', "state.derived.model_image_size and state.derived.model_image_size.w + 1"), "checker: a theme that asks first is green")
  check(not checker('"model_image_size"', "state.derived.model_image_size.w"), "checker: one that takes it for granted is red")
  check(not checker("", 'state.derived.model_image_size and "" or error("none")'), "checker: one that does not name it gets none")
end

-- ---------------------------------------------------------------------------
-- The settings module: the suite's battery levels, and actions of the theme's own on the shared Keys page
-- ---------------------------------------------------------------------------

local THEME = { path = "user/mine", configurePath = USER .. "mine/configure.lua" }

-- The Keys page of a theme that hands over `actions`, with `dashboard` as the radio's dashboard settings: its rows, and what
-- a Save would store.
local function keysPage(actions, dashboard)
  local prefs = { general = {}, dashboard = dashboard or {} }
  _G.rfsuite.preferences = prefs
  local Lib = assert(loadScript(CORE .. "app/pages/settings/dashboard/lib.lua"))()
  local ctx = { preferences = prefs, page = { id = "keys" }, children = {}, x = 0, y = 0, w = 800 }
  assert(loadScript(CORE .. "app/pages/settings/dashboard/theme_options.lua"))().new(Lib, THEME)(ctx)
  local pages = ctx.phasePages({}, {}, actions)
  pages.build(ctx)
  local rows, label = {}, nil
  for _, node in ipairs(ctx.children) do
    if node.type == "label" then label = node.text end
    if node.type == "choice" then rows[#rows + 1] = { label = label, node = node } end
  end
  return rows, ctx
end

local function settingsChecks()
  newWorld()
  local Keys = assert(loadScript(CORE .. "widgets/dashboard/keys.lua"))()
  local standard = #Keys.THEME_OPTIONS
  local rows = keysPage(nil)
  check(#rows == 5 and #rows[1].node.values == standard, "without own actions: the suite's alone", #rows)
  local own = { { value = "link", label = "Link page" }, { value = "menu", label = "Not the suite's" }, { value = "tools", label = "Own menu" },
    { value = "tools", label = "Again" }, { label = "no value" }, "nonsense" }
  rows = keysPage(own, { [_G.rfsuite.require("app/pages/settings/dashboard/lib.lua").themeConfigKey(THEME.path, "theme_key_mdl")] = "tools",
    key_page_up = "theme" })
  local mdl = rows[3].node
  check(#mdl.values == standard + 2 and mdl.values[standard + 1] == "Link page" and mdl.values[standard + 2] == "Own menu",
    "the theme's own stand behind them, each once, and none in the place of the suite's", table.concat(mdl.values, ", "))
  check(mdl.get() == standard + 2, "a stored one is the one shown", mdl.get())
  -- Two forms of one copy of the file, the first with an own action.
  local Form, counts = assert(loadScript(CORE .. "app/pages/settings/dashboard/fields_form.lua"))(), {}
  for i, actions in ipairs({ own, false }) do
    local children = {}
    local form = Form.new(USER .. "mine/", {}, actions or nil)
    form.build("keys", children, 0, 0, 800, {}, {})
    for _, node in ipairs(children) do if node.type == "choice" then counts[i] = #node.values end end
  end
  check(counts[1] == standard + 2 and counts[2] == standard, "the next theme has the suite's alone again", counts[2])
  check(string.find(rows[4].label, "theme_key_global", 1, true) ~= nil and rows[4].node.active ~= nil
    and string.find(rows[2].label, "theme_key_global", 1, true) == nil, "a key the radio's Keys page holds is marked", rows[4].label)

  local _, ctx = keysPage(nil)
  check(ctx.fuelLevels.low == 30 and ctx.fuelLevels.critical == 15, "the battery levels with nothing chosen", ctx.fuelLevels.low)
  _, ctx = keysPage(nil, { battery_low = 45, battery_critical = 20 })
  check(ctx.fuelLevels.low == 45 and ctx.fuelLevels.critical == 20, "and as the pilot has chosen them", ctx.fuelLevels.low)
end

-- ---------------------------------------------------------------------------
-- A tile's picture for the dark scheme
-- ---------------------------------------------------------------------------

local function tileChecks()
  newWorld()
  local present, looked = { [USER .. "mine/icons/look_dark.png"] = true, ["/WIDGETS/mine/look_dark.png"] = true,
    [CORE .. "app/pages/setup/newpage/icon_dark.png"] = true }, 0
  _G.fstat = function(path) looked = looked + 1 if present[path] then return { size = 1 } end end
  local Palette = _G.rfsuite.require("ui/palette.lua")
  Palette.apply("light")
  looked = 0
  check(Palette.iconPath(USER .. "mine/icons/look.png") == USER .. "mine/icons/look.png" and looked == 0,
    "the light scheme draws the first picture and looks for no other", looked)
  Palette.apply("dark")
  looked = 0
  check(Palette.iconPath(USER .. "mine/icons/look.png") == USER .. "mine/icons/look_dark.png", "the dark one the second")
  check(Palette.iconPath(USER .. "mine/icons/rows.png") == USER .. "mine/icons/rows.png", "and the first where there is no second")
  Palette.iconPath(USER .. "mine/icons/look.png")
  Palette.iconPath(USER .. "mine/icons/rows.png")
  check(looked == 2, "looked for once for each picture", looked)
  check(Palette.iconPath("/WIDGETS/mine/look.png") == "/WIDGETS/mine/look.png", "a picture from elsewhere is drawn as it is")
  check(Palette.iconPath(CORE .. "app/pages/setup/newpage/icon.png") == CORE .. "app/pages/setup/newpage/icon.png", "and one of the suite's")
  Palette.apply("light")
  check(Palette.iconPath(USER .. "mine/icons/look.png") == USER .. "mine/icons/look.png", "back in the light scheme the first again")
end

-- ---------------------------------------------------------------------------
-- `ctx.page` for a view in the widget
-- ---------------------------------------------------------------------------

-- A theme that shows a page of the suite's in the widget while `_G.viewOpen`. `head` stands ahead of the view's build.
local function pageTheme(contract, head, rest)
  _G.mkdir(USER .. "mine")
  put(USER .. "mine/init.lua", 'return { name = "Mine", contract = ' .. contract .. ', preflight = "widget.lua", inflight = "widget.lua", '
    .. 'views = { { id = "v", module = "view.lua", where = "zone", openWhen = function() return _G.viewOpen == true end } } }')
  put(USER .. "mine/widget.lua", 'return { build = function() return { { type = "label", x = 0, y = 0, text = "the scene" } } end }')
  put(USER .. "mine/view.lua", [[return { ]] .. (rest or "") .. [[ build = function(children, zone, state, ctx)
    _G.built = (_G.built or 0) + 1
    _G.given = ctx
    ]] .. head .. [[
    children[1] = { type = "label", x = 0, y = 0, text = "the view" }
    for _, row in ipairs(page and page.rows or {}) do
      children[#children + 1] = { type = "label", x = 0, y = 0, text = function() return row.id .. "=" .. row.value() .. row.unit end }
    end
    return children
  end }]])
  _G.viewOpen, _G.built, _G.given = false, 0, nil
end

local function zoneChecks()
  newWorld()
  pageTheme(2, 'local page = ctx.page("link")')
  local w = newWidget("user/mine")
  check(settle(w, "preflight") and shows("the scene"), "the theme's scene stands", w._themeShown)
  check(w._snapshotSources == nil and w.state.derived.RSNR == nil, "before the view is shown nothing is read for it")
  _G.viewOpen, w.state.linkGeneration = true, 4
  pass(w, 60)
  local fields = {}
  for name in pairs(_G.given or {}) do fields[#fields + 1] = name end
  check(#fields == 1 and fields[1] == "page", "the ctx has `page` and nothing else", table.concat(fields, ", "))
  check(shows("the view") and shows("snr=9 / 7dB") and shows("tq=100%"), "the page's readings, those the scene does not name too", texts())
  check(shows("(LORA)"), "the modulation", texts())
  local built = _G.built
  check(built == 2, "one build ends as the page's code is read, the next stands", built)
  pass(w, 60)
  check(_G.built == built and w.state.derived.RSNR == 9, "and it stands, its readings with it", _G.built)
  Stubs.sensors["2RSS"] = -47
  pass(w, 120)
  check(_G.built == built + 1 and shows("rss2=-47"), "built again where the page has another row", texts())
  -- A flight that begins under it.
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 1, 4, 40, 1800
  check(settle(w, "inflight") and shows("snr=9"), "it goes on in flight", texts())
  _G.viewOpen = false
  pass(w, 60)
  check(shows("the scene") and w._snapshotSources == nil and w.state.derived.RSNR == nil, "closed, nothing is read for it any more")

  -- Whatever a view does with the ctx, the widget stands.
  for head, right in pairs({
    ['local page ctx = ctx or {} pcall(function() page = ctx.page("link") end)'] = "snr=9",   -- one that catches what ends its build
    ['local page = ctx.page("nonsense")'] = "the view",
    ['local page = ctx.page("link") error("stopped here", 0)'] = "the scene",
  }) do
    newWorld()
    pageTheme(2, head)
    w = newWidget("user/mine")
    settle(w, "preflight")
    _G.viewOpen = true
    pass(w, 80)
    check(shows(right), "a view with: " .. head, texts())
  end

  -- A theme written for version 1 takes a ctx for full screen, and gets none.
  for _, contract in ipairs({ "1", "nil", "'2'" }) do
    newWorld()
    pageTheme(contract, "local page if ctx then ctx.keys.mdl = 'openView:menu' end")
    w = newWidget("user/mine")
    settle(w, "preflight")
    _G.viewOpen = true
    pass(w, 60)
    check(shows("the view") and _G.given == nil, "contract = " .. contract .. ": no ctx", tostring(_G.given))
  end
  _G.viewOpen, _G.built, _G.given = nil, nil, nil

  if selfTest then return end
  local function checker(contract, body)
    return (judge({ ["init.lua"] = 'return { name = "T", contract = ' .. contract .. ', preflight = "widget.lua", views = { { id = "v", module = "view.lua", '
        .. 'where = "zone", openWhen = function() return true end } } }',
      ["widget.lua"] = "return { build = function() return {} end }",
      ["view.lua"] = 'return { build = function(children, _, _, ctx) ' .. body .. ' children[1] = { type = "label", x = 0, y = 0, text = "a" } end }' }))
  end
  check(checker(2, 'assert(ctx.page("link").by.snr)'), "checker: a view in the widget gets the page")
  check(not checker(1, 'assert(ctx.page("link").by.snr)'), "checker: not in a theme for version 1")
  check(not checker(2, 'ctx.keys.mdl = "openView:menu"'), "checker: nothing but the page")
end

-- ---------------------------------------------------------------------------
-- `state.writesHeld` and `state.inflight`: named in the guide, and a theme is built with them
-- ---------------------------------------------------------------------------

local function heldChecks()
  local guide = bytes("docs/developer/dashboard-themes.md")
  for _, name in ipairs({ "writesHeld", "inflight", "derived.model_image_size" }) do
    check(string.find(guide, "\n| `state." .. name .. "` | Since version 2.", 1, true) ~= nil, "the guide has a row for state." .. name)
  end
  -- What the menu's own key goes by is what the guide tells a theme to go by.
  newWorld()
  local Menu = _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua")
  local plain = Menu.stateKey({ batteryProfile = 1 })
  for label, state in pairs({ ["the held writes"] = { batteryProfile = 1, writesHeld = true }, ["the profile"] = { batteryProfile = 2 },
      ["the battery's settings"] = { batteryProfile = 1, battery_config = {} } }) do
    check(Menu.stateKey(state) ~= plain, "the menu is drawn again with " .. label)
  end
  if selfTest then return end
  local function checker(text)
    return (judge({ ["init.lua"] = 'return { name = "T", contract = 2, preflight = "widget.lua" }',
      ["widget.lua"] = 'return { build = function(_, state) return { { type = "label", x = 0, y = 0, text = tostring(' .. text .. ') } } end }' }))
  end
  check(checker('state.writesHeld == true and type(state.inflight) == "table"'), "checker: a theme that asks for them is green")
  check(not checker("state.writesHeld and state.nothing.there"), "checker: what it does while writes are held is run")
  check(not checker("state.inflight and state.nothing.there"), "checker: and while the tuning is open")
end

local GROUPS = { held = heldChecks, zone = zoneChecks, tile = tileChecks, settings = settingsChecks, log = logChecks, look = lookChecks, picture = pictureChecks }

if selfTest then
  local API = "widgets/dashboard/theme_api.lua"
  local MUTATIONS = {
    { "log", "the text made before the level is asked", API, "    Log.emitf(tag, kept == nil and \"debug\" or level, text, ...)",
      "    text = pcall(string.format, text, ...) and string.format(text, ...) or tostring(text) Log.emitf(tag, kept == nil and \"debug\" or level, \"%s\", text)" },
    { "log", "no bound", API, "      left = left - 1\n", "" },
    { "log", "the last line not told", API, "if kept and left == 0 then", "if false then" },
    { "log", "one bound for all themes", API, "      left = left - 1\n", "      left = left - 1 LOG_LINES = left\n" },
    { "log", "any level taken as it is", API, "kept == nil and \"debug\" or level", "level" },
    { "log", "the theme not named", API, "\"theme.\" .. suite.path", "\"theme\"" },
    { "log", "no question whether there is a log", API, "    if not Log then return end\n", "" },
  }
  local FORM, OPTIONS = "app/pages/settings/dashboard/fields_form.lua", "app/pages/settings/dashboard/theme_options.lua"
  local PALETTE, RUNTIME = "ui/palette.lua", "widgets/dashboard/runtime.lua"
  local DERIVED = "widgets/dashboard/derived.lua"
  local DETAIL = "widgets/dashboard/theme_views/detail.lua"
  for _, m in ipairs({
    { "look", "the units always on", DETAIL, 'rawget(own, "units") ~= false and "on" or "off"', '"on"' },
    { "look", "nonsense for the units taken as off", DETAIL, 'rawget(own, "units") ~= false', '(rawget(own, "units") == nil or rawget(own, "units") == true)' },
    { "look", "the temperatures' steps not handed on", DETAIL, 'rawget(own, "tempColors")', "nil" },
    { "settings", "own actions not handed on", OPTIONS, ".dir, files, actions)", ".dir, files)" },
    { "settings", "own actions put into the suite's list", FORM, "    keyOptions = {}\n", "" },
    { "settings", "one of the suite's words taken over", FORM, " and not taken[action.value] then", " then" },
    { "settings", "an entry without a value taken", FORM, 'type(action.value) == "string" and ', "" },
    { "settings", "the levels of no settings", OPTIONS, "ThemeApi.choices(at.preferences or _G.rfsuite.preferences)", "ThemeApi.choices(nil)" },
    { "tile", "looked for in both schemes", PALETTE, 'palette.scheme == "dark" and root', "root" },
    { "tile", "drawn without looking", PALETTE, "png == 1 and fstat(dark) ~= nil", "png == 1" },
    { "tile", "any folder", PALETTE, "string.sub(file, 1, #own) == own", "true" },
    { "tile", "looked for each time", PALETTE, "  iconCache[file] = result\n", "" },
    { "zone", "a ctx for every theme", RUNTIME, 'type(initTable.contract) == "number" and initTable.contract >= 2', "true" },
    { "zone", "the ctx of the full screen", RUNTIME, "list.ctx, list.key = { page = function(name) return detailPage(self, name, list) end }", "list.ctx, list.key = viewsModule().bind(self)" },
    { "zone", "the build that ends taken for a fault", RUNTIME, "if entry.again and (ok or not isCpuLimitError(err)) then return false end\n      if ok then", "if ok then" },
    { "zone", "the page's readings not read", RUNTIME, "if zoneView ~= nil and zoneView.pages ~= nil then viewSources", "if false then viewSources" },
    { "zone", "the page's key not asked", RUNTIME, "if entry.pages ~= nil then return viewsModule().viewKey(self, entry, entry.id) end", 'if entry.pages ~= nil then return "" end' },
    { "zone", "built once more for its key", RUNTIME, "if entry.pages ~= nil then self._zoneViewKey = self._zoneViews.key(self, entry) end", "" },
    { "held", "the menu's key without the held writes", "widgets/dashboard/fullscreen_menu.lua", '(state.writesHeld == true and "h" or "")', '""' },
    { "picture", "read for every theme", DERIVED, "if sized then snap", "if true then snap" },
    { "picture", "read with every reading", DERIVED, "  if file == sizedFile then return size end\n", "" },
    { "picture", "one picture's size for all", DERIVED, "if file == sizedFile", "if sizedFile" },
    { "picture", "a size of nothing", DERIVED, " and w > 0 and h > 0 then size", " then size" },
    { "picture", "looked for as a sensor", DERIVED, 'if source == "model_image_size" then\n        sized = true\n      elseif',
      'if source == "model_image_size" then\n        sized = true Utils.mapTelemetrySource(source, state)\n      elseif' },
  }) do MUTATIONS[#MUTATIONS + 1] = m end
  quiet = true
  for _, group in pairs(GROUPS) do group() end
  assert(failures == 0, "the unchanged code fails already")
  local missed = 0
  for _, m in ipairs(MUTATIONS) do
    failures, mutation = 0, { m[3], m[4], m[5] }
    local ok = pcall(GROUPS[m[1]])
    -- A change whose text is not in the file any more is none: the error it raises could pass for a caught one.
    local caught = (failures > 0 or not ok) and mutation.applied == true
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. m[2] .. (mutation.applied and "" or " (not applied)") .. (ok and "" or " (raised)"))
  end
  dropFolder()
  Stubs.releaseCard()
  print(string.format("theme additions self-test: %d changes, %d missed", #MUTATIONS, missed))
  os.exit(missed == 0 and 0 or 1)
end

for _, name in ipairs({ "log", "look", "picture", "settings", "tile", "zone", "held" }) do GROUPS[name]() end
dropFolder()
Stubs.releaseCard()
print(string.format("theme additions: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
