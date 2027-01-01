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
local function pass(w, times, event)
  for _ = 1, times or 1 do
    Stubs.tick()
    -- The dashboard works out the phase where a reading has moved: this one always does.
    Stubs.sensors["Curr"] = 3 + _G.getTime() % 7 / 10
    w.refresh(w, event, nil)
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
  check(ring[1] and ring[1].msg == "the suite's own" and #ring == 21, "a theme cannot push the suite's lines out", #ring)
  check(ring[20].msg == "pass 19" and string.find(ring[21].msg, "no more lines", 1, true) ~= nil, "its last line says so", ring[21].msg)
  ring = run("debug", function() suite.log("debug", "still there") end)
  check(#ring == 1, "debug goes on behind that", #ring)
  local bad = setmetatable({}, { __tostring = function() error("raises", 0) end })
  ring = run("debug", function() suite.log("debug", bad) suite.log("debug", "%s", bad) end)
  check(#ring == 2 and ring[1].msg == "a table in place of a text", "what is no text, and raises when it is made one", ring[1] and ring[1].msg)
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
  -- Stopped at the instruction limit while it is asked: raised on, and asked again.
  _G.rfsuite.isCpuLimitError = function(err) return err == "CPU limit" end
  local open = _G.Bitmap.open
  _G.rfsuite.session.modelName = "Broken"
  size({ "model_image_size" })
  _G.rfsuite.session.modelName, _G.Bitmap.open = "Goblin", function() error("CPU limit", 0) end
  local ok, err = pcall(size, { "model_image_size" })
  _G.Bitmap.open = open
  check(not ok and err == "CPU limit" and size({ "model_image_size" }) == "300x180", "a stop is none of the picture's", err)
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
    { value = "tools", label = "Again" }, { label = "no value" }, { value = "nolabel" }, { value = "inflight_tuning", label = "One the suite does not offer here" }, "nonsense" }
  rows = keysPage(own, { [_G.rfsuite.require("app/pages/settings/dashboard/lib.lua").themeConfigKey(THEME.path, "theme_key_mdl")] = "tools",
    key_page_up = "theme" })
  local mdl = rows[3].node
  check(#mdl.values == standard + 2 and mdl.values[standard + 1] == "Link page" and mdl.values[standard + 2] == "Own menu",
    "the theme's own stand behind them, each once, and none in the place of the suite's", table.concat(mdl.values, ", "))
  check(mdl.get() == standard + 2, "a stored one is the one shown", mdl.get())
  -- What is picked is what a Save stores, whatever the theme does to its table behind that.
  local children, held = {}, { { value = "link", label = "Link page" } }
  local form = assert(loadScript(CORE .. "app/pages/settings/dashboard/fields_form.lua"))().new(USER .. "mine/", {}, held)
  form.load("keys", {})
  form.build("keys", children, 0, 0, 800, {}, {})
  held[1].value = "menu"
  for _, node in ipairs(children) do if node.type == "choice" then node.set(standard + 1) end end
  check(form.save().theme_key_mdl == "link" and form.save().theme_key_page_up == "link", "the picked one is stored", form.save().theme_key_mdl)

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

  local _, ctx = keysPage(nil, { key_mdl = "menu", key_sys = "theme" })
  check(ctx.keyHeld("mdl") == true and ctx.keyHeld("sys") == false and ctx.keyHeld("tele") == true and ctx.keyHeld("nonsense") == false,
    "a theme can ask which keys the radio holds")
  _, ctx = keysPage(nil)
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
local function pageTheme(contract, head)
  _G.mkdir(USER .. "mine")
  put(USER .. "mine/init.lua", 'return { name = "Mine", contract = ' .. contract .. ', preflight = "widget.lua", inflight = "widget.lua", '
    .. 'views = { { id = "v", module = "view.lua", where = "zone", openWhen = function() return _G.viewOpen == true end } } }')
  put(USER .. "mine/widget.lua", 'return { build = function() return { { type = "label", x = 0, y = 0, text = "the scene" } } end }')
  put(USER .. "mine/view.lua", "return { build = function(children, zone, state, ctx) _G.built, _G.given = _G.built + 1, ctx\n" .. head .. [[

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
  check(w._zoneViews.details == nil and w._zoneViews[1].pages == nil and w._viewSourcesMemo == nil, "and nothing of the page is kept")
  _G.viewOpen = true
  pass(w, 60)
  check(shows("snr=9"), "opened again, it is there again", texts())

  -- Whatever a view does with the ctx, the widget stands.
  for head, right in pairs({
    ['local page ctx = ctx or {} pcall(function() page = ctx.page("link") end)'] = "snr=9",   -- one that catches what ends its build
    ['local page = ctx.page("nonsense")'] = "the view",
    ['local page = ctx.page("link") error("stopped here", 0)'] = "the scene",
    ['local page = ctx.page("link") error(setmetatable({}, { __tostring = function() error("again", 0) end }), 0)'] = "the scene",
  }) do
    newWorld()
    pageTheme(2, head)
    w = newWidget("user/mine")
    settle(w, "preflight")
    _G.viewOpen = true
    pass(w, 80)
    check(shows(right), "a view with: " .. head, texts())
  end

  -- A stop at the instruction limit anywhere while the page is made, in a build that catches what is raised: what stands in
  -- the end is the page, its readings are read, and the build does not begin again without an end.
  local bad, stops = nil, 0
  newWorld()
  _G.rfsuite.isCpuLimitError = function(err) return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil end
  pageTheme(2, [[local page
    local n, first = 0, _G.stopAt
    if first then
      debug.sethook(function()
        n = n + 1
        if n == first then
          _G.stopAt, _G.stops = nil, (_G.stops or 0) + 1
          debug.sethook()
          error("CPU limit", 0)
        end
      end, "", 1)
    end
    pcall(function() page = ctx.page("link") end)
    debug.sethook()]])
  w = newWidget("user/mine")
  settle(w, "preflight")
  -- Each time the view is opened the page is made anew. A stop that comes out of the call is the entry point's, which goes on
  -- with the next one.
  local function passes(n) for _ = 1, n do pcall(pass, w) debug.sethook() end end
  -- From the first instruction of the suite's own on; a stop ahead of it is one in the theme's build, which caught it.
  for at = 24, 4000, selfTest and 400 or 23 do
    _G.stopAt, _G.viewOpen = at, true
    passes(30)
    if not shows("snr=9") or w._snapshotSources == nil or w._job ~= nil then bad = bad or at end
    _G.stopAt, _G.viewOpen = nil, false
    passes(12)
    if not shows("the scene") then bad = bad or -at end
  end
  stops, _G.stops, _G.stopAt = _G.stops or 0, nil, nil
  check(stops > (selfTest and 1 or 20), "control: the stops fell into the page", stops)
  check(bad == nil, "stopped anywhere, the page stands two seconds later", bad)
  newWorld()
  _G.rfsuite.isCpuLimitError = function(err) return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil end
  pageTheme(2, 'local page pcall(function() page = ctx.page("link") end)')
  w = newWidget("user/mine")
  settle(w, "preflight")
  local plainLoad = _G.loadScript
  _G.loadScript = function(path, ...)
    if string.find(path, "theme_views/pages.lua", 1, true) then return function() error("CPU limit", 0) end end
    return plainLoad(path, ...)
  end
  _G.viewOpen = true
  for _ = 1, 60 do pcall(pass, w) end
  check(_G.built <= 16 and w._job == nil, "a page that is stopped each time ends the tries", _G.built)
  -- Closed in the middle of its tries and opened again without the stop, it has all of them.
  _G.viewOpen = false
  pass(w, 20)
  _G.viewOpen = true
  for _ = 1, 40 do
    pcall(pass, w)
    if w._job and (w._job.pageTries or 0) >= 6 then break end
  end
  local tried = w._job and w._job.pageTries
  _G.viewOpen, _G.loadScript = false, plainLoad
  pass(w, 20)
  _G.viewOpen = true
  pass(w, 40)
  check(tried == 6 and shows("snr=9"), "opened another time it has all its tries", tostring(tried) .. " " .. texts())

  -- The look of the theme is asked anew with the theme's module, and the view's own sources are not read in the widget.
  newWorld()
  pageTheme(2, 'local page = ctx.page("telemetry")')
  put(USER .. "mine/init.lua", (string.gsub(bytes(USER .. "mine/init.lua"), "contract = 2", 'contract = 2, look = "look.lua"')))
  put(USER .. "mine/look.lua", "return function() return { telemetry = { _G.tile } } end")
  put(USER .. "mine/view.lua", (string.gsub(bytes(USER .. "mine/view.lua"), "return { build", 'return { sources = function() _G.asked = true return { "RFMD" } end, build', 1)))
  _G.tile, _G.asked = "voltage", nil
  w = newWidget("user/mine")
  settle(w, "preflight")
  _G.viewOpen = true
  pass(w, 60)
  local first = shows("voltage=")
  _G.tile, w.theme, w.themePath = "rpm", nil, nil
  pass(w, 60)
  check(first and shows("rpm=") and not shows("voltage="), "a look that is saved anew is the one drawn", texts())
  check(_G.asked == nil and w.state.derived.RFMD == nil, "the view's own sources are for full screen")
  -- Full screen stands in its place: the page goes, and is there again behind it.
  local held = w._zoneViews.details ~= nil
  for _ = 1, 20 do Stubs.tick() w.refresh(w, 0, nil) end
  check(held and w._zoneViews.details == nil and w._zoneViews[1].pages == nil, "full screen lets the page go")
  pass(w, 60)
  check(shows("rpm="), "and it stands again behind it", texts())
  -- The link goes on the ground: the waiting screen stands, and the page goes.
  held = w._zoneViews.details ~= nil
  _G.rfsuite.require("tasks/msp/runtime.lua").isFblConnected = function() return false end
  local rssi = _G.getRSSI
  _G.getRSSI = function() return 0, 45, 42 end
  pass(w, 60)
  check(held and w._zoneViews.details == nil and w._zoneViews[1].pages == nil and w._viewSourcesMemo == nil and not shows("the view"),
    "the waiting screen lets the page go", texts())
  check(w._snapshotSources == nil, "and its readings are not read under it")
  _G.getRSSI = rssi
  -- A view that stays open and asks for another page: the one before goes.
  newWorld()
  pageTheme(2, "local page = ctx.page(_G.wanted)")
  put(USER .. "mine/view.lua", (string.gsub(bytes(USER .. "mine/view.lua"), "return { build", "return { renderKey = function() return _G.wanted end, build", 1)))
  _G.wanted = "link"
  w = newWidget("user/mine")
  settle(w, "preflight")
  _G.viewOpen = true
  pass(w, 60)
  local link = w._zoneViews.details.pages.link ~= nil and shows("snr=9")
  _G.wanted = "battery"
  pass(w, 60)
  local pages = w._zoneViews.details.pages
  check(link and pages.link == nil and pages.battery ~= nil and shows("cell_voltage="), "a page that is not asked for any more goes", texts())
  -- A phase that does not load under the open view: Default's boxes stand there, without the view and without its page.
  newWorld()
  pageTheme(2, 'local page = ctx.page("link")')
  put(USER .. "mine/init.lua", (string.gsub(bytes(USER .. "mine/init.lua"), 'inflight = "widget.lua"', 'inflight = "gone.lua"')))
  w = newWidget("user/mine")
  settle(w, "preflight")
  _G.viewOpen = true
  pass(w, 60)
  held = w._zoneViews.details ~= nil
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 1, 4, 40, 1800
  settle(w, "inflight")
  pass(w, 40)
  check(held and w._themeShown == "system/default" and w._zoneViews.details == nil and w._zoneViews[1].pages == nil and w._snapshotSources == nil,
    "Default in a phase's place lets the page go", w._themeShown)
  -- Another theme loaded while the widget is off the screen: neither the page nor its readings wait for the way back.
  newWorld()
  pageTheme(2, 'local page = ctx.page("link")')
  w = newWidget("user/mine")
  settle(w, "preflight")
  _G.viewOpen = true
  pass(w, 60)
  held = w._zoneViews.details ~= nil and w._snapshotSources ~= nil
  local views = w._zoneViews
  w.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  w.theme, w.themePath = nil, nil
  for _ = 1, 60 do Stubs.tick() w.background(w) end
  check(held and w._themeShown == "system/default" and views.details == nil and views[1].pages == nil and w._snapshotSources == nil
    and w._viewSourcesMemo == nil, "a theme loaded in the background lets them go", w._themeShown)
  -- A build that fails with the page in hand.
  _G.tile, _G.asked = nil, nil
  newWorld()
  pageTheme(2, 'local page = ctx.page("link") error("stopped here", 0)')
  w = newWidget("user/mine")
  settle(w, "preflight")
  _G.viewOpen = true
  pass(w, 60)
  check(w._zoneViews[1].failed == true and w._zoneViews.details == nil and w._zoneViews[1].pages == nil, "a view that is given up keeps no page")

  -- A link lost in flight closes the view, and the page's code goes.
  newWorld()
  pageTheme(2, 'local page = ctx.page("link")')
  put(USER .. "mine/init.lua", (string.gsub(bytes(USER .. "mine/init.lua"), "contract = 2", "contract = 2, linkLost = true")))
  w = newWidget("user/mine")
  settle(w, "preflight")
  _G.viewOpen = true
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 1, 4, 40, 1800
  settle(w, "inflight")
  pass(w, 40)
  local before = w._zoneViews.details ~= nil and w._zoneViews[1].pages ~= nil
  _G.rfsuite.require("tasks/msp/runtime.lua").isFblConnected = function() return false end
  _G.getRSSI = function() return 0, 45, 42 end
  pass(w, 30)
  check(before and w._zoneView == nil and w._zoneViews.details == nil and w._zoneViews[1].pages == nil, "a lost link lets the page go",
    tostring(before) .. " " .. tostring(w._zoneView) .. " " .. tostring(w.state.linkLostSeconds))

  -- A theme written for version 1 takes a ctx for full screen, and gets none.
  for _, contract in ipairs({ "1", "nil", "'2'" }) do
    newWorld()
    pageTheme(contract, "local page if ctx then ctx.keys.mdl = 'openView:menu' end")
    put(USER .. "mine/view.lua", "return { build = function(children, ...) _G.given = select('#', ...) > 2 or nil children[1] = { type = 'label', x = 0, y = 0, text = 'the view' } end }")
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
  check((judge({ ["init.lua"] = 'return { name = "T", contract = 1, preflight = "widget.lua", views = { { id = "v", module = "view.lua", where = "zone", openWhen = function() return true end } } }',
    ["widget.lua"] = "return { build = function() return {} end }", ["view.lua"] = 'return { build = function(...) assert(select("#", ...) == 3) end }' })),
    "checker: three arguments for a theme of version 1")
  check(not checker(1, 'assert(ctx.page("link").by.snr)'), "checker: not in a theme for version 1")
  check(not checker(2, 'ctx.keys.mdl = "openView:menu"'), "checker: nothing but the page")
end

-- ---------------------------------------------------------------------------
-- `state.writesHeld` and `state.inflight`: named in the guide, and a theme is built with them
-- ---------------------------------------------------------------------------

local function heldChecks()
  local guide = bytes("docs/developer/dashboard-themes.md")
  for _, name in ipairs({ "writesHeld", "inflight", "derived.model_image_size", "rss1`, `state.rss2" }) do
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

-- ---------------------------------------------------------------------------
-- A theme written for a newer suite: loaded, and the pilot told
-- ---------------------------------------------------------------------------

local LONG, SHORT = "This theme is written for a newer RFSuite.", "Theme for a newer RFSuite"

local function newerTheme(contract, body)
  _G.mkdir(USER .. "mine")
  put(USER .. "mine/init.lua", 'return { name = "Mine", contract = ' .. contract .. ', preflight = "widget.lua", inflight = "flight.lua", postflight = "widget.lua" }')
  local text = "return { build = function() " .. (body or "") .. ' return { { type = "label", x = 0, y = 0, text = "the scene" } } end }'
  put(USER .. "mine/widget.lua", text)
  put(USER .. "mine/flight.lua", text)
end
local function told()
  local n = 0
  for _, entry in ipairs(_G.rfsuite.log_history) do if string.find(entry.msg, "newer than this suite's", 1, true) then n = n + 1 end end
  return n
end
-- For how many hundredths of a second the word stands, over at most `ticks` passes.
local function stands(w, ticks)
  local first, last = nil, nil
  for _ = 1, ticks do
    pass(w)
    if shows(LONG) then
      first = first or _G.getTime()
      last = _G.getTime()
    end
  end
  return first and last - first or 0
end

local function newerChecks()
  newWorld()
  newerTheme(9)
  local w = newWidget("user/mine")
  check(settle(w, "preflight") and shows("the scene") and w._themeShown == "user/mine", "a theme that asks for more is loaded", w._themeShown)
  local shown = stands(w, 300)
  check(shown > 800 and shown <= 1000, "the pilot is told for ten seconds, some of them gone by now", shown)
  check(told() == 1, "and one line stands in the log", told())
  local NOTICE_FILE = "widgets/dashboard/cells_notice.lua"
  check(w._newerTheme == nil and w._cellsTile == nil, "nothing is kept of it behind that")
  local function kept() for path in pairs(_G.rfsuite.modules) do if string.find(path, NOTICE_FILE, 1, true) then return true end end return false end
  w.theme, w.themePath = nil, nil   -- as a saved setting does it
  check(stands(w, 300) == 0 and told() == 1 and w.theme ~= nil, "not again when the theme is loaded again", told())
  check(not kept(), "and its file is not read for that")
  local other = newWidget("user/mine")
  settle(other, "preflight")
  check(stands(other, 300) == 0, "nor in another dashboard while the radio is on")

  -- A setting saved while it stands: it goes on. Another theme chosen: it goes.
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  settle(w, "preflight")
  for _ = 1, 100 do pass(w) if shows(LONG) then break end end
  w.theme, w.themePath = nil, nil
  shown = stands(w, 300)
  check(shown > 700 and shown <= 1000, "a setting that is saved meanwhile does not take it away", shown)
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  settle(w, "preflight")
  for _ = 1, 100 do pass(w) if shows(LONG) then break end end
  w.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  w.theme, w.themePath = nil, nil
  settle(w, "preflight")
  check(w._themeShown == "system/default" and stands(w, 60) == 0, "another theme takes it away", w._themeShown)

  -- Armed while it stands, and armed before it could be shown.
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  settle(w, "preflight")
  for _ = 1, 100 do pass(w) if shows(LONG) then break end end
  check(shows(LONG), "control: it stands")
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 1, 4, 40
  for _ = 1, 40 do pass(w) if w.state.armed then break end end
  check(w.state.armed == true and not shows(LONG), "gone as the model is armed")
  check(stands(w, 300) == 0 and w.flightMode == "inflight", "and not in flight", w.flightMode)
  for _, name in ipairs({ "ARM", "Gov", "Thr%" }) do Stubs.sensors[name] = 0 end
  settle(w, "postflight")
  check(stands(w, 100) == 0 and w._newerTheme == nil and not kept(), "over by the landing, and nothing of it is kept", tostring(kept()))
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  Stubs.sensors["ARM"] = 1
  settle(w, "armed")
  check(stands(w, 200) == 0, "not while the model is armed from the start")

  -- Full screen opened between the pass that asks for it and the one that makes it: it waits for the zone, with all its time.
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  for _ = 1, 1200 do pass(w) if w._job and w._job.kind == "cells_notice" then break end end
  check(w._job ~= nil and w._job.kind == "cells_notice", "control: it is asked for")
  pass(w, 200, 0)
  check(_G.rfsuite.newerThemes["user/mine"] == false and w._newerTheme ~= nil, "full screen opened as it is asked for: it is not taken for told")
  shown = stands(w, 300)
  check(shown > 900 and shown <= 1000, "and stands for its ten seconds behind that", shown)
  -- A theme's own view for full screen that is called as the zone's scene is: the word does not wait for it, nor is the view built anew.
  newWorld()
  newerTheme(9)
  put(USER .. "mine/init.lua", 'return { name = "Mine", contract = 9, fullscreen = "theme", preflight = "widget.lua", inflight = "flight.lua", postflight = "widget.lua", '
    .. 'views = { { id = "scene", module = "view.lua", where = "fullscreen", openWhen = function() return true end } } }')
  put(USER .. "mine/view.lua", 'return { build = function(children) _G.viewBuilt = (_G.viewBuilt or 0) + 1 children[#children + 1] = { type = "label", x = 0, y = 0, text = "the view" } end }')
  w = newWidget("user/mine")
  _G.viewBuilt = 0
  pass(w, 300, 0)
  check(shows("the view") and not shows(LONG) and _G.viewBuilt > 0 and _G.viewBuilt < 5 and w._newerTheme ~= nil, "under a view called \"scene\" the word waits, and the view stands",
    _G.viewBuilt .. " " .. tostring(w._newerTheme))
  _G.viewBuilt = nil
  shown = stands(w, 300)
  check(shown > 900 and shown <= 1000, "and is told in the zone behind it", shown)
  -- Its making stopped once at the instruction limit, in the real dashboard: it comes behind that.
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  local plainLoad, stops = _G.loadScript, 0
  _G.loadScript = function(path, ...)
    if stops == 0 and string.find(path, "widgets/dashboard/notice.lua", 1, true) then
      stops = 1
      return function() error("CPU limit", 0) end
    end
    return plainLoad(path, ...)
  end
  local from, last = nil, nil
  for _ = 1, 1500 do
    pcall(pass, w)
    if shows(LONG) then from, last = from or _G.getTime(), _G.getTime() end
  end
  _G.loadScript = plainLoad
  check(stops == 1 and from ~= nil and last - from > 900 and last - from <= 1000 and w._cellsTile == nil, "stopped once as it is made, it is told all the same",
    stops .. " " .. tostring(from and last - from))

  for _, contract in ipairs({ "2", "1", "nil", "'9'", "{}" }) do
    newWorld()
    newerTheme(contract)
    w = newWidget("user/mine")
    settle(w, "preflight")
    check(stands(w, 60) == 0 and told() == 0 and _G.rfsuite.newerThemes == nil, "contract = " .. contract .. ": nothing is said, nothing kept")
  end

  -- A model without an arm sensor: the word waits, and its file is not read again and again for that.
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = nil, nil
  settle(w, "preflight")
  local reads, plainLoad = 0, _G.loadScript
  _G.loadScript = function(path, ...)
    if string.find(path, NOTICE_FILE, 1, true) then reads = reads + 1 end
    return plainLoad(path, ...)
  end
  check(stands(w, 200) == 0 and w._newerTheme ~= nil and w.state.armedTaken ~= true and reads <= 1, "waiting for the arm state reads nothing", reads)
  _G.loadScript = plainLoad
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 0, 0
  check(stands(w, 300) > 800 and not kept(), "and the word comes with it")
  -- Another theme is chosen while the word waits.
  newWorld()
  newerTheme(9)
  w = newWidget("user/mine")
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = nil, nil
  settle(w, "preflight")
  stands(w, 60)
  local waited = kept() and w._newerTheme ~= nil and w._cellsTile == nil
  w.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  w.theme, w.themePath = nil, nil
  settle(w, "preflight")
  check(waited and w._themeShown == "system/default" and not kept(), "a word that waited goes with its theme, and its file with it", tostring(waited) .. " " .. tostring(kept()))

  -- One that raises gives its place to Default, as before.
  newWorld()
  newerTheme(9)
  put(USER .. "mine/widget.lua", "error('no such thing here', 0)")
  w = newWidget("user/mine")
  settle(w, "preflight")
  check(w._themeShown == "system/default", "one that raises: Default in its place", w._themeShown)
end

-- The words in the widget at the sizes a radio has, by the widths of EdgeTX's fonts: whole, inside, and the short ones only
-- where the long ones find no room.
local function fitChecks()
  newWorld()
  _G.STDSIZE, _G.TINSIZE, _G.SMLSIZE = 0, 0x100, 0x200
  local Widths, NAMES = dofile("bin/dashboard/edgetx_font_widths.lua"), { [0] = "STD", [0x100] = "XXS", [0x200] = "XS" }
  local Notice = assert(loadScript(CORE .. "widgets/dashboard/cells_notice.lua"))()
  local set
  local plain = lcd.sizeText
  lcd.sizeText = function(text, font)
    local widths, w = set[NAMES[font or 0]], 0
    for _, code in utf8.codes(text) do w = w + widths[code] end
    return w, widths.line
  end
  for _, language in ipairs({ "en", "de" }) do
    local strings = assert(loadfile(SRC .. "i18n/" .. language .. ".lua"))().widgets.dashboard
    local function t(key) return strings[string.match(key, "[^.]+$")] end
    for _, zone in ipairs({ { "std", 480, 272 }, { "std", 390, 222 }, { "std", 225, 98 }, { "std", 180, 70 }, { "std", 480, 320 }, { "std", 225, 122 },
        { "lrg", 800, 480 }, { "lrg", 380, 180 }, { "lrg", 260, 120 } }) do
      set = Widths[zone[1]]
      _G.rfsuite.newerThemes = {}
      local w = { zone = { w = zone[2], h = zone[3] }, i18n = { t = t }, preferences = {}, state = { armedTaken = true }, _newerTheme = { path = "user/mine" } }
      Notice.make(w)
      local nodes, words, inside = w._cellsTile.nodes or {}, {}, true
      for _, node in ipairs(nodes) do
        inside = inside and node.x >= 0 and node.y >= 0 and node.x + node.w <= zone[2] and node.y + node.h <= zone[3]
        if node.type == "label" then
          words[#words + 1] = node.text
          inside = inside and lcd.sizeText(node.text, node.font) <= node.w
        end
      end
      local text = table.concat(words, " ")
      local where = string.format("%s %dx%d", language, zone[2], zone[3])
      check(#words > 0 and inside, where .. ": the words stand inside", text)
      check(text == strings.theme_newer or text == strings.theme_newer_short, where .. ": and whole", text)
      if verbose then print("     " .. where .. ": " .. (text == strings.theme_newer and "long" or "short") .. ", " .. #words .. " rows") end
    end
  end
  -- The two lines about the cell count come first, and an arm state that has not been read is none.
  for label, state in pairs({ ["the doubt about the cell count"] = { armedTaken = true, cellsUnclear = true }, ["the cell count"] = { armedTaken = true, cellsCounted = { cells = 6 } },
      ["an arm state not read"] = { armedTaken = false }, ["the model armed"] = { armedTaken = true, armed = true } }) do
    set, _G.rfsuite.newerThemes = Widths.lrg, {}
    local w = { zone = { w = 800, h = 458 }, preferences = {}, state = state, _newerTheme = { path = "user/mine" } }
    Notice.make(w)
    local text = w._cellsTile and w._cellsTile.nodes[2].text or ""
    check(string.find(text, "newer", 1, true) == nil and _G.rfsuite.newerThemes["user/mine"] == nil, "it waits behind " .. label, text)
  end
  -- A widget with room for neither says nothing, and is not asked again while its zone and the language stay.
  set, _G.rfsuite.newerThemes = Widths.std, {}
  local small = { zone = { w = 90, h = 30 }, preferences = {}, state = { armedTaken = true }, _newerTheme = { path = "user/mine" } }
  Notice.make(small)
  check(small._cellsTile.nodes == nil and _G.rfsuite.newerThemes["user/mine"] == nil, "no room at all, and a larger one is still told")
  local function other() return { zone = { w = 480, h = 272 }, preferences = {}, state = { armedTaken = true }, _newerTheme = { path = "user/mine" } } end
  -- Its zone, or the language, is another one while its time without room runs: the ten seconds are those from the first time it is
  -- drawn, once, and not where another dashboard has said it meanwhile.
  local function time(ticks) for _ = 1, ticks // 10 do Stubs.tick() end end
  local function step(w)
    Notice.step(w)
    if w._job then w._job.step(w) w._job = nil end
    return w._cellsTile ~= nil and w._cellsTile.nodes ~= nil
  end
  local function larger(wait)
    time(wait)
    small.zone = { w = 480, h = 272 }
    step(small)
    return step(small)
  end
  local up, since = larger(900), _G.getTime()
  check(up, "drawn as the zone grows")
  while _G.getTime() - since < 2000 and step(small) do
    -- Made anew in between, as for another language: its time goes on.
    if _G.getTime() - since == 500 then small.i18n = { t = function() end } step(small) end
    time(10)
  end
  check(_G.getTime() - since == 1000 and small._newerTheme == nil, "and it stands for ten seconds from there", _G.getTime() - since)
  _G.rfsuite.newerThemes = {}
  small = { zone = { w = 90, h = 30 }, preferences = {}, state = { armedTaken = true }, _newerTheme = { path = "user/mine" } }
  step(small)
  step(other())
  check(_G.rfsuite.newerThemes["user/mine"] == true and not larger(300) and small._newerTheme == nil, "not once more where another dashboard has said it")
  _G.rfsuite.newerThemes = {}
  small = { zone = { w = 90, h = 30 }, preferences = {}, state = { armedTaken = true }, _newerTheme = { path = "user/mine" } }
  step(small)
  time(1000)
  step(small)
  check(small._newerTheme == nil, "one that never finds room is given up after ten seconds")
  _G.rfsuite.newerThemes = {}
  local first, second = other(), other()
  Notice.make(first)
  Notice.make(second)
  check(first._cellsTile.nodes ~= nil and second._cellsTile == nil and second._newerTheme == nil, "two that wait for the same theme: the first says it")
  local card = first._cellsTile.nodes[1]
  check(card.visible() == true, "control: it is seen")
  first.state.armedTaken = false
  check(card.visible() == false, "not while the arm state is not known")
  -- A save that arming has cut comes before all of them, and the word waits for it.
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local armed, current = false, true
  Msp.armedReading = function() return armed, current end
  _G.rfsuite.tasks = _G.rfsuite.tasks or {}
  local saves = { cutByArm = { result = { sentAny = true, pageId = "pids" } } }
  _G.rfsuite.tasks.savePipeline = saves
  local function text(w) local tile = w._cellsTile return tile and tile.nodes and tile.nodes[2].text or "" end
  _G.rfsuite.newerThemes = {}
  local both = other()
  both.state.fblConnected = true
  Notice.make(both)
  check(string.find(text(both), "Save cut short", 1, true) ~= nil and both._newerTheme ~= nil and both._newerTheme.till == nil
    and _G.rfsuite.newerThemes["user/mine"] == nil, "a cut save first, and the word waits", text(both))
  saves.cutByArm = nil
  Notice.step(both)
  Notice.step(both)
  if both._job then both._job.step(both) end
  check(string.find(text(both), "newer", 1, true) ~= nil and _G.rfsuite.newerThemes["user/mine"] == true, "and stands behind it", text(both))
  -- One that waits for the arm state to be read: the file is not let go in each pass, only to be read again in the next.
  saves.cutByArm, current = { result = {} }, false
  local waits, cleared, plainClear = other(), 0, _G.rfsuite.clearModule
  waits._newerTheme, waits.state.fblConnected = nil, true
  _G.rfsuite.clearModule = function(...) cleared = cleared + 1 return plainClear(...) end
  for _ = 1, 5 do Notice.step(waits) end
  check(waits._cellsTile == nil and waits._job == nil and cleared == 0, "a cut save that waits keeps the file", cleared)
  -- Room for neither the save nor the doubt about the count: each is tried once.
  current = true
  local tiny, made = { zone = { w = 90, h = 30 }, preferences = {}, state = { fblConnected = true, armedTaken = true, cellsUnclear = true } }, 0
  for _ = 1, 20 do
    Notice.step(tiny)
    if tiny._job then tiny._job.step(tiny) tiny._job, made = nil, made + 1 end
  end
  check(made == 2 and tiny._cellsTile.nodes == nil, "two lines without room do not take turns", made)
  _G.rfsuite.clearModule, _G.rfsuite.tasks.savePipeline = plainClear, nil
  -- Stopped at the instruction limit while it is made: made again in a later call, three times in all, whichever line it is.
  local plainLoad, left, loads = _G.loadScript, 0, 0
  _G.loadScript = function(path, ...)
    if string.find(path, "widgets/dashboard/notice.lua", 1, true) then
      loads = loads + 1
      if left > 0 then left = left - 1 return function() error("CPU limit", 0) end end
    end
    return plainLoad(path, ...)
  end
  for label, kind in pairs({ ["the word on the theme"] = {}, ["the doubt about the count"] = { cellsUnclear = true }, ["the count"] = { cellsCounted = { cells = 6 } },
      ["the cut save"] = { fblConnected = true } }) do
    for stops = 1, 4 do
      _G.rfsuite.newerThemes, left, loads = {}, stops, 0
      _G.rfsuite.tasks.savePipeline = kind.fblConnected and { cutByArm = { result = { sentAny = true } } } or nil
      local w, most = other(), 0
      if next(kind) then w._newerTheme = nil end
      for k, v in pairs(kind) do w.state[k] = v end
      for _ = 1, 20 do
        local at = loads
        Notice.step(w)
        -- As the dashboard does it: a job that raises is gone, and the scene is built anew.
        if w._job then
          local ok = pcall(w._job.step, w)
          w._job = nil
          if not ok and w._cellsTile then Notice.lay(w) end
        end
        most = math.max(most, loads - at)
      end
      local up = w._cellsTile ~= nil and w._cellsTile.nodes ~= nil
      check(up == (stops < 3) and loads == math.min(stops + 1, 3) and most == 1, label .. ", stopped " .. stops .. " times", tostring(up) .. " " .. loads .. " " .. most)
    end
  end
  -- A cut save stopped twice, and the arm state is read no more as its third try comes: the word on the theme has tries of its own.
  _G.rfsuite.newerThemes, _G.rfsuite.tasks.savePipeline, left = {}, { cutByArm = { result = { sentAny = true } } }, 3
  local turned = other()
  turned.state.fblConnected = true
  for i = 1, 6 do
    current = i <= 3
    Notice.step(turned)
    current = i < 3
    if turned._job then pcall(turned._job.step, turned) turned._job = nil end
  end
  current = true
  check(left == 0 and _G.rfsuite.newerThemes["user/mine"] == true, "another line in the place of one stopped twice has its own tries", left)
  _G.loadScript = plainLoad
  -- Runs `fn` with a stop at its instruction `at`. False where it came to its end before; an error of its own is none of the stop's.
  local function stoppedAt(at, fn)
    local n, hit = 0, false
    local ok, err = pcall(function()
      debug.sethook(function() n = n + 1 if n == at then debug.sethook() hit = true error("CPU limit", 0) end end, "", 1)
      fn()
      debug.sethook()
    end)
    debug.sethook()
    if not ok and not hit then error(err, 0) end
    return hit
  end
  -- A cut save without room, stopped at each instruction of its making: the doubt about the count behind it still has its turn.
  local stops, wrong, ended = 0, nil, false
  for at = 1, 20000 do
    _G.rfsuite.tasks.savePipeline = { cutByArm = { result = { sentAny = true } } }
    local w = { zone = { w = 90, h = 30 }, preferences = {}, state = { fblConnected = true, armedTaken = true, cellsUnclear = true } }
    ended = not stoppedAt(at, function() Notice.make(w) end)
    if ended then break end
    stops = stops + 1
    local again = 0
    for _ = 1, 20 do
      Notice.step(w)
      if w._job then w._job.step(w) w._job, again = nil, again + 1 end
    end
    if not w._cellsTile or w._cellsTile.what ~= "unclear" or again > 2 then wrong = wrong or at .. ", begun again " .. again end
  end
  check(ended and stops > 100 and wrong == nil, "a cut save without room, stopped anywhere: the next line has its turn", tostring(wrong) .. " of " .. stops)
  -- A line taken off, stopped at each instruction: the next one comes, and nothing raises.
  _G.rfsuite.tasks.savePipeline = nil
  stops, wrong, ended = 0, nil, false
  for at = 1, 20000 do
    local w = other()
    w._newerTheme, w.state.cellsCounted = nil, { cells = 6 }
    step(w)
    w.state.cellsCounted = nil
    ended = not stoppedAt(at, function() Notice.step(w) end)
    if ended then break end
    stops = stops + 1
    w.state.cellsUnclear = true
    local ok, err = pcall(function()
      if w._cellsTile then Notice.lay(w) end
      for _ = 1, 3 do step(w) end
    end)
    if not ok or not w._cellsTile or w._cellsTile.what ~= "unclear" or not w._cellsTile.nodes then wrong = wrong or at .. ": " .. tostring(err) end
  end
  check(ended and stops > 20 and wrong == nil, "a line whose taking off is stopped anywhere: the next one stands", tostring(wrong) .. " of " .. stops)
  lcd.sizeText = plain
end

-- The words where the theme is chosen.
local function chooserChecks()
  newWorld()
  _G.rfsuite.preferences = { general = {}, dashboard = {} }
  local Lib = assert(loadScript(CORE .. "app/pages/settings/dashboard/lib.lua"))()
  newerTheme(9)
  _G.mkdir(USER .. "plain")
  put(USER .. "plain/init.lua", 'return { name = "Plain", contract = 2, preflight = "widget.lua" }')
  local themes = { Lib.readTheme("user/mine"), Lib.readTheme("user/plain"), Lib.readTheme("system/default") }
  check(#themes == 3, "control: the themes are read", #themes)
  local function asked(path, second)
    return Lib.newerThemeChosen(themes, { theme_preflight = path, theme_inflight = second }, { "theme_preflight", "theme_inflight" })
  end
  check(asked("user/mine") == true, "the chosen theme asks for more")
  check(asked("user/plain") == false and asked("system/default") == false and asked("user/gone") == false and asked(nil) == false, "the others do not")
  check(asked("system/default", "user/mine") == true, "one for a phase does")
  -- The page of one model asks the same of its own choices; that page is built in bin/dashboard/verify_model_page.lua, with
  -- themes of this suite. Read here, not built.
  local model = bytes(SRC .. "app/pages/settings/dashboard/overrides/page.lua")
  check(string.find(model, 'newerThemeChosen(ui.themes, ui.config, radio.theme_per_phase == true and THEME_KEYS or { "model_theme_preflight" }) then\n'
    .. '      cursorY = cursorY + appendNote(children, x, cursorY, w, "@i18n(widgets.dashboard.theme_newer)@")', 1, true) ~= nil, "the model's page asks it too")
  -- On the page itself.
  for path, right in pairs({ ["user/mine"] = true, ["user/plain"] = false }) do
    local page = assert(loadScript(CORE .. "app/pages/settings/dashboard/theme/page.lua"))()
    local prefs = { general = {}, dashboard = { theme_preflight = path } }
    local view
    for _ = 1, 60 do
      view = page.getViewState(function() end, nil, nil, prefs, false)
      if not view then break end
      page.wakeup()
    end
    local children = {}
    page.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = prefs })
    local found = false
    for _, node in ipairs(children) do found = found or type(node.text) == "string" and string.find(node.text, "theme_newer", 1, true) ~= nil end
    check(not view and #children > 5 and found == right, "the Theme page with " .. path .. (right and ": says so" or ": says nothing"), #children)
  end
end

local GROUPS = { newer = newerChecks, fit = fitChecks, chooser = chooserChecks, held = heldChecks, zone = zoneChecks, tile = tileChecks, settings = settingsChecks, log = logChecks, look = lookChecks, picture = pictureChecks }

if selfTest then
  local API = "widgets/dashboard/theme_api.lua"
  local MUTATIONS = {
    { "log", "the text made before the level is asked", API, "    Log.emitf(tag, kept == nil and \"debug\" or level, text, ...)",
      "    text = pcall(string.format, text, ...) and string.format(text, ...) or tostring(text) Log.emitf(tag, kept == nil and \"debug\" or level, \"%s\", text)" },
    { "log", "no bound", API, "      left = left - 1\n", "" },
    { "log", "the last line not told", API, "      if left == 0 then\n        Log.emitf(tag, \"warn\"", "      if left == 0 then\n        Log.emitf(tag, \"debug\"" },
    { "log", "one bound for all themes", API, "      left = left - 1\n", "      left = left - 1 LOG_LINES = left\n" },
    { "log", "any level taken as it is", API, "kept == nil and \"debug\" or level", "level" },
    { "log", "the theme not named", API, "\"theme.\" .. suite.path", "\"theme\"" },
    { "log", "no question whether there is a log", API, "    if not Log then return end\n", "" },
  }
  local FORM, OPTIONS = "app/pages/settings/dashboard/fields_form.lua", "app/pages/settings/dashboard/theme_options.lua"
  local NOTICE = "widgets/dashboard/cells_notice.lua"
  local PALETTE, RUNTIME = "ui/palette.lua", "widgets/dashboard/runtime.lua"
  local DERIVED = "widgets/dashboard/derived.lua"
  local DETAIL = "widgets/dashboard/theme_views/detail.lua"
  for _, m in ipairs({
    { "look", "the units always on", DETAIL, 'rawget(own, "units") ~= false and "on" or "off"', '"on"' },
    { "look", "nonsense for the units taken as off", DETAIL, 'rawget(own, "units") ~= false', '(rawget(own, "units") == nil or rawget(own, "units") == true)' },
    { "look", "the temperatures' steps not handed on", DETAIL, 'rawget(own, "tempColors")', "nil" },
    { "settings", "own actions not handed on", OPTIONS, ".dir, files, actions)", ".dir, files)" },
    { "settings", "own actions put into the suite's list", FORM, "    keyOptions = {}\n", "" },
    { "settings", "one of the suite's words taken over", FORM, " and not taken[value] then", " then" },
    { "settings", "an entry without a label taken", FORM, ' and type(label) == "string"', "" },
    { "settings", "the theme's own table kept", FORM, "{ value = value, label = label }, true", "action, true" },
    { "settings", "nothing stored", FORM, 'function(value) if type(value) == "string" then form.values[pref] = value end end,\n          opts)', "function() end,\n          opts)" },
    { "settings", "every key held", OPTIONS, '~= "theme"', '~= "nothing"' },
    { "picture", "a stop taken for a picture without a size", DERIVED, "if not ok and isStop and isStop(w) then error(w, 0) end", "" },
    { "fit", "told twice", NOTICE, " or not newer.shown and _G.rfsuite.newerThemes[newer.path] == true", "" },
    { "fit", "seen with the arm state unknown", NOTICE, "and (not newer or state.armedTaken == true)", "" },
    { "log", "a text that raises", API, 'if type(text) ~= "string" then text', 'if false then text' },
    { "settings", "the levels of no settings", OPTIONS, "ThemeApi.choices(at.preferences or _G.rfsuite.preferences)", "ThemeApi.choices(nil)" },
    { "tile", "looked for in both schemes", PALETTE, 'palette.scheme == "dark" and root', "root" },
    { "tile", "drawn without looking", PALETTE, "png == 1 and fstat(dark) ~= nil", "png == 1" },
    { "tile", "any folder", PALETTE, "string.sub(file, 1, #own) == own", "true" },
    { "tile", "looked for each time", PALETTE, "  iconCache[file] = result\n", "" },
    { "zone", "a ctx for every theme", RUNTIME, 'type(initTable.contract) == "number" and initTable.contract >= 2', "true" },
    { "zone", "the ctx of the full screen", RUNTIME, "list.ctx, list.key = { page = function(name) return detailPage(self, name, list) end }", "list.ctx, list.key = viewsModule().bind(self)" },
    { "zone", "the build that ends taken for a fault", RUNTIME, "      if ok == nil then return false end\n      if ok then", "      if ok then" },
    { "zone", "the page's readings not read", RUNTIME, "if zoneView ~= nil and zoneView.pages ~= nil then viewSources", "if false then viewSources" },
    { "zone", "the page's key not asked", RUNTIME, "if entry.pages ~= nil then return viewsModule().viewKey(self, entry, entry.id) end", 'if entry.pages ~= nil then return "" end' },
    { "zone", "the page kept behind the view", RUNTIME, "if self._zoneViews ~= nil then self._zoneViews.details = nil end", "" },
    { "zone", "a caught stop taken for the end", RUNTIME, "    held = entry.again\n    entry.again = true\n", "    held = entry.again\n" },
    { "zone", "tries without an end", RUNTIME, "if job.pageTries < utils.PAGE_TRIES then return nil end", "if true then return nil end" },
    { "zone", "a fourth argument for every theme", RUNTIME, "  if ctx ~= nil then\n    ok, err", "  if true then\n    ok, err" },
    { "zone", "the page kept over a lost link", RUNTIME, "      utils.closeZoneView(self)\n      self._treeKind", "      self._zoneView = nil\n      self._treeKind" },
    { "zone", "the page kept over a load of a theme", RUNTIME, "if self._zoneViews ~= nil then utils.dropZonePages(self) end", "" },
    { "zone", "the page kept in full screen", RUNTIME, "if self._zoneViews ~= nil and self._zoneViews.details ~= nil then utils.dropZonePages(self) end", "" },
    { "zone", "the page kept behind a build that fails", RUNTIME, "      entry.failed = true\n      utils.closeZoneView(self)", "      entry.failed = true\n      self._zoneView = nil" },
    { "zone", "the view's own sources read in the widget", RUNTIME, "if not inWidget then add(view) end", "add(view)" },
    { "newer", "taken away by a saved setting", RUNTIME, "if newer ~= nil and newer.path == selectedTheme then", "if false then" },
    { "newer", "kept over another theme", RUNTIME, "    local newer = self._newerTheme\n    self._newerTheme = nil\n", "    local newer = self._newerTheme\n" },
    { "newer", "its file kept behind a flight", NOTICE, "elseif tile == nil and widget._newerTheme == nil and _G.rfsuite.clearModule then", "elseif false then" },
    { "newer", "its file kept behind a change of theme", RUNTIME, "if newer ~= nil and self._newerTheme == nil and self._cellsTile == nil and _G.rfsuite.clearModule then", "if false then" },
    { "newer", "its file read in each pass while it waits", NOTICE, "tile == nil and widget._newerTheme == nil and", "tile == nil and" },
    { "zone", "the page kept under the waiting screen", RUNTIME, "          utils.dropZonePages(self)\n", "" },
    { "zone", "its readings read on", RUNTIME, "if memo ~= nil and memo.inWidget then", "if false then" },
    { "newer", "its file read at each load", RUNTIME, "elseif told == nil or told[selectedTheme] ~= true then", "else" },
    { "settings", "a word of the suite's that it does not offer here", FORM, "for i = 1, #GlobalKeys.OPTIONS do taken[GlobalKeys.OPTIONS[i].value] = true end", "for i = 1, #GlobalKeys.THEME_OPTIONS do taken[GlobalKeys.THEME_OPTIONS[i].value] = true end" },
    { "zone", "every page kept that was asked for once", RUNTIME, "if entry.pages == nil or entry.pages[name] == nil then details.pages[name] = nil end", "" },
    { "zone", "built once more for its key", RUNTIME, "if entry.pages ~= nil then self._zoneViewKey = self._zoneViews.key(self, entry) end", "" },
    { "held", "the menu's key without the held writes", "widgets/dashboard/fullscreen_menu.lua", '(state.writesHeld == true and "h" or "")', '""' },
    { "newer", "every theme taken for a newer one", API, "contract > CONTRACT", "contract > 0" },
    { "newer", "told at each load", NOTICE, "    _G.rfsuite.newerThemes[newer.path] = true\n", "" },
    { "fit", "its time gone before it is drawn", NOTICE, "    if not newer.shown then newer.shown, newer.till = true, getTime() + COUNT_SHOWN_TICKS end\n", "    newer.shown = true\n" },
    { "fit", "its time anew with each build", NOTICE, "    if not newer.shown then newer.shown, newer.till", "    if true then newer.shown, newer.till" },
    { "fit", "whatever the arm state is", NOTICE, "state.armedTaken == true and state.armed ~= true and newer or nil", "newer" },
    { "newer", "without an end", NOTICE, "if newer.till and getTime() >= newer.till or", "if false or" },
    { "newer", "no line in the log", NOTICE, 'log("info", "%s is written', 'log("debug", "%s is written' },
    { "newer", "the zone's scene known by its name", RUNTIME, "self.built and jobStep == sceneJobStep then", 'self.built and jobKind == "scene" then' },
    { "newer", "made under full screen", RUNTIME, 'kind == "standby" or self._job.kind == "cells_notice")', 'kind == "standby")' },
    { "newer", "nobody asks", RUNTIME, "(saves and saves.cutByArm or self._newerTheme ~= nil) and", "(saves and saves.cutByArm) and" },
    { "fit", "the short words not tried", NOTICE, "short and Notice.append(nodes, x, 0, w, room, short, {}, colors)", "false" },
    { "fit", "ahead of a cut save", NOTICE, "  if cut then return cut end\n", "" },
    { "fit", "the file let go while a cut save waits", NOTICE, "if not (saves and saves.cutByArm) then _G", "if true then _G" },
    { "fit", "two lines without room in turns", NOTICE, "if cut then widget._cutTooBig = { cut = cut, w = zone.w, h = zone.h } end", "widget._cutTooBig = { cut = cut, w = zone.w, h = zone.h }" },
    { "fit", "one that was stopped not made again", NOTICE, "current and not tile.nodes and tile.tries > 0", "false" },
    { "fit", "made again without end", NOTICE, "(last and last.what == what and last.tries or TRIES) - 1", "TRIES" },
    { "fit", "the tries of another line taken over", NOTICE, "last and last.what == what and last.tries", "last and last.tries" },
    { "fit", "without room made again", NOTICE, "    tile.tries = 0\n", "" },
    { "fit", "without room noted behind the tries", NOTICE, "    if cut then widget._cutTooBig = { cut = cut, w = zone.w, h = zone.h } end\n    tile.tries = 0\n", "    tile.tries = 0\n    if cut then widget._cutTooBig = { cut = cut, w = zone.w, h = zone.h } end\n" },
    { "fit", "one half taken off raises", NOTICE, "if tile.what ~= nil then log(", "if true then log(" },
    { "newer", "lost to one stop", NOTICE, "current and not tile.nodes and tile.tries > 0", "false" },
    { "fit", "ahead of the cell count", NOTICE, "if state.cellsCounted or newer == nil then", "if newer == nil then" },
    { "fit", "ahead of the warning", NOTICE, "  if state.cellsUnclear then return UNCLEAR end\n  if state.cellsCounted or newer == nil then return state.cellsCounted end", "  if newer == nil then return state.cellsUnclear and UNCLEAR or state.cellsCounted end" },
    { "chooser", "the version not kept in the list", "app/pages/settings/dashboard/lib.lua", "    contract = initTable.contract\n", "" },
    { "chooser", "the page says nothing", "app/pages/settings/dashboard/theme/page.lua", "if DashboardLib.newerThemeChosen(", "if false and DashboardLib.newerThemeChosen(" },
    { "picture", "read for every theme", DERIVED, "if sized then snap", "if true then snap" },
    { "picture", "read with every reading", DERIVED, "  if file == sizedFile then return size end\n", "" },
    { "picture", "one picture's size for all", DERIVED, "if file == sizedFile", "if sizedFile" },
    { "picture", "a size of nothing", DERIVED, " and w > 0 and h > 0", "" },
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
    debug.sethook()
    -- A check has to fail: an error alone could come from a text that is not in the file any more.
    local caught = failures > 0 and mutation.applied == true
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. m[2] .. (mutation.applied and "" or " (not applied)") .. (ok and "" or " (raised)"))
  end
  dropFolder()
  Stubs.releaseCard()
  print(string.format("theme additions self-test: %d changes, %d missed", #MUTATIONS, missed))
  os.exit(missed == 0 and 0 or 1)
end

for _, name in ipairs({ "log", "look", "picture", "settings", "tile", "zone", "held", "newer", "fit", "chooser" }) do GROUPS[name]() end
dropFolder()
Stubs.releaseCard()
print(string.format("theme additions: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
