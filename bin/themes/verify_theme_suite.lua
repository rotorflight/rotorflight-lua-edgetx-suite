-- What the suite hands to a dashboard theme (widgets/dashboard/theme_api.lua), through the real dashboard and the real
-- settings page, on a card in memory. A theme that takes it (bin/themes/fixtures/srb-rc, the port of the shipped @SRB-RC)
-- runs as a pilot's own theme beside the shipped files with their texts filled in, and both have to draw the same nodes in
-- each flight phase and list the same settings. Run from the repository root:
--
--   lua5.3 bin/themes/verify_theme_suite.lua [--verbose | --self-test]
--
-- --self-test takes the argument away at each place that runs a theme's file, and breaks the module itself, one change at
-- a time; every change has to fail a check. The one place not covered here is the model page's question whether a theme's
-- settings can be edited offline: bin/dashboard/verify_model_page.lua, case 2b.

local verbose, selfTest = arg[1] == "--verbose", arg[1] == "--self-test"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()

local SHIPPED = "src/rfsuite/widgets/dashboard/themes/@srb-rc/"
local FIXTURE = "bin/themes/fixtures/srb-rc/"
local FILES = { "init.lua", "common.lua", "preflight.lua", "inflight.lua", "postflight.lua", "configure.lua" }
local SRC = "src/rfsuite/"

local checks, failures, quiet = 0, 0, false
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not quiet then print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "")) end
  elseif verbose then print("ok   " .. label) end
end

local function bytes(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return (string.gsub(text, "\r\n", "\n"))
end
local function put(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

-- The shipped theme as the packager leaves it: its texts filled in.
local english = dofile(SRC .. "i18n/en.lua")
local function packaged(text)
  return (string.gsub(text, "@i18n%(([%w_%.]+)%)(:?[%w%(%)]*)@", function(key, upper)
    local node = english
    for part in string.gmatch(key, "[^.]+") do node = assert(node[part], key) end
    return upper == ":upper()" and string.upper(node) or node
  end))
end

-- The board's answers: a phase that needs another module waits until the board has said which it is.
local API_DIR = SRC .. "tasks/msp/api"
local apiFiles = {}
do
  local pipe = assert(io.popen("ls -1 " .. API_DIR))
  for name in pipe:lines() do if string.match(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
  table.sort(apiFiles)
end

-- The one change of a self-test run: { file, from, to }, taken wherever that file is loaded.
local mutation = nil

local USER = "/SCRIPTS/RFSUITE/user/dashboard/"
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
    if mutation and string.sub(path, -#mutation[1] - 1) == "/" .. mutation[1] then
      local text = assert(bytes(SRC .. mutation[1]))
      local first, last = string.find(text, mutation[2], 1, true)
      assert(first and not string.find(text, mutation[2], last + 1, true), "anchor not found exactly once: " .. mutation[2])
      mutation.applied = true
      return assert(load(string.sub(text, 1, first - 1) .. mutation[3] .. string.sub(text, last + 1), "@" .. path))
    end
    return plainLoad(path, mode)
  end
  for _, name in ipairs({ "srb-rc", "plain", "free", "early" }) do _G.mkdir(USER .. name) end
  for _, file in ipairs(FILES) do
    put(USER .. "srb-rc/" .. file, assert(bytes(FIXTURE .. file)))
    put(USER .. "plain/" .. file, packaged(assert(bytes(SHIPPED .. file))))
    local early = string.gsub(assert(bytes(FIXTURE .. file)), "\n  local pages = ctx%.phasePages", "\n  ctx.options.load(DEFAULTS)%0")
    put(USER .. "early/" .. file, early)
  end
  -- A theme that draws itself, with a view of its own in the widget zone. Both files take a shared one.
  put(USER .. "free/init.lua", [[return { name = "Free", preflight = "widget.lua", configure = "pages/configure.lua",
    pages = { { id = "look", title = "Look" }, { id = "preflight", title = "Before flight" } }, views = { { id = "zv", module = "view.lua", where = "zone", openWhen = function() return _G.freeViewOpen == true end } } }]])
  -- Its settings stand in a folder of their own, and its tiles beside its other files.
  _G.mkdir(USER .. "free/pages")
  put(USER .. "free/pages/configure.lua", 'local where = (...).path\nreturn function(ctx) local pages = ctx.phasePages({ preflight = "tiles.lua" }, {})\n'
    .. 'return { build = function(at) if pages.build(at) then return end '
    .. 'at.children[#at.children + 1] = { type = "label", x = 0, y = 0, text = "settings of " .. where } end } end')
  put(USER .. "free/tiles.lua", 'local suite = ...\nreturn { boxes = function(_, state) return { { col = 1, row = 1, type = "text", '
    .. 'subtype = "telemetry", source = "rpm", title = "TILE OF " .. suite.path .. " " .. state.scheme .. state.units.temperature .. state.units.altitude .. state.fuelLevels.low } } end }')
  put(USER .. "free/shared.lua", 'local suite = ...\n_G.freeRuns = (_G.freeRuns or 0) + 1\nreturn { mark = "from " .. suite.path }')
  put(USER .. "free/widget.lua", 'local suite = ...\nlocal shared = suite.load("shared.lua")\n'
    .. 'return { renderKey = function() return "free" end, build = function(_, state) return { { type = "label", x = 0, y = 0, text = "theme " .. shared.mark },\n'
    .. '{ type = "label", x = 0, y = 20, text = "look " .. state.scheme .. " " .. state.units.temperature .. " " .. state.units.altitude },\n'
    .. '{ type = "label", x = 0, y = 40, text = "battery " .. state.fuelLevels.low .. " " .. state.fuelLevels.critical } } end }')
  put(USER .. "free/view.lua", 'local suite = ...\nlocal shared = suite.load("shared.lua")\n'
    .. 'return { build = function(children) children[#children + 1] = { type = "label", x = 0, y = 0, text = "view " .. shared.mark } end }')
  _G.freeRuns, _G.freeViewOpen = 0, false
end

-- ---------------------------------------------------------------------------
-- The module by itself
-- ---------------------------------------------------------------------------

local function moduleChecks()
  newWorld()
  local Api = _G.rfsuite.require("widgets/dashboard/theme_api.lua")
  local suite = Api.of(USER .. "srb-rc/")
  check(suite.path == "user/srb-rc" and suite.dir == USER .. "srb-rc/", "a pilot's theme: path and folder", suite.path .. " " .. suite.dir)
  local shipped = Api.of(_G.rfsuite.paths.core .. "/widgets/dashboard/themes/@srb-rc/")
  check(shipped.path == "system/@srb-rc", "a shipped theme: path", shipped.path)

  -- The version of the contract: the same in the source, where tools read it, in the argument, the document and the ports.
  local line = "\n" .. assert(bytes(SRC .. "widgets/dashboard/theme_api.lua"))
  local version = tonumber(string.match(line, "\nlocal CONTRACT = (%d+)\n"))
  check(math.type(version) == "integer" and suite.contract == version, "the version of the contract stands on a line of its own", version)
  local page = assert(bytes("docs/developer/dashboard-themes.md"))
  check(string.find(page, "`suite.contract`, today `" .. tostring(version) .. "`", 1, true) ~= nil, "the document names the same version")
  for _, port in ipairs({ "srb-rc", "rfstatus" }) do
    check(dofile("bin/themes/fixtures/" .. port .. "/init.lua").contract == version, "the port " .. port .. " names it")
  end
  check(Api.of(USER .. "srb-rc/") == suite and shipped ~= suite, "one per theme")
  check(assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_api.lua"))().of(USER .. "srb-rc/") == suite,
    "one per theme, also for a second copy of the module")

  put(USER .. "srb-rc/probe.lua", "local suite = ...\n_G.probeRuns = (_G.probeRuns or 0) + 1\nreturn { suite = suite }")
  _G.probeRuns = 0
  local probe = suite.load("probe.lua")
  check(probe.suite == suite, "a loaded file gets the same suite")
  check(suite.load("probe.lua") == probe and _G.probeRuns == 1, "a file is run once", _G.probeRuns)

  -- The mode a file is read in: the pilot's from the source, a shipped one from its bytecode where there is one.
  local modes, plain = {}, _G.loadScript
  _G.loadScript = function(path, mode) modes[path] = mode return plain(path, mode) end
  suite.load("common.lua")
  shipped.load("common.lua")
  _G.loadScript = plain
  check(modes[suite.dir .. "common.lua"] == "t" and modes[shipped.dir .. "common.lua"] == _G.rfsuite.loadMode, "the load modes",
    tostring(modes[suite.dir .. "common.lua"]) .. " " .. tostring(modes[shipped.dir .. "common.lua"]))

  local ok, err = pcall(suite.load, "gone.lua")
  check(not ok and string.find(tostring(err), "gone.lua", 1, true) ~= nil, "a missing file is named", err)
  put(USER .. "srb-rc/broken.lua", 'error("stopped here", 0)')
  ok, err = pcall(suite.load, "broken.lua")
  check(not ok and err == "stopped here", "a file that raises: its own reason", err)
  put(USER .. "srb-rc/broken.lua", "return { whole = true }")
  ok, err = pcall(suite.load, "broken.lua")
  check(ok and err.whole == true, "a file that raised is run again", err)

  -- The theme checker (bin/themes/validate.lua) runs a theme's files itself.
  check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. FIXTURE .. " > /dev/null") == true, "the theme checker takes the port")
end

-- ---------------------------------------------------------------------------
-- The dashboard
-- ---------------------------------------------------------------------------

local GROUND = { ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
  ["1RSS"] = -42, ["2RSS"] = -45, ["PID#"] = 1, ["RTE#"] = 1, ["Tesc"] = 41, ["Vbec"] = 8.1, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }
local FLIGHT = { ["ARM"] = 1, ["Gov"] = 4, ["Thr%"] = 40, ["Hspd"] = 1800 }

-- A node as text: every getter asked, every press only named.
local function dump(node, out, depth)
  local keys = {}
  for k in pairs(node) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do
    local v = node[k]
    if type(v) == "function" and k ~= "press" and k ~= "longpress" then
      local ok, a, b = pcall(v)
      v = ok and tostring(a) .. "," .. tostring(b) or "raised"
    elseif type(v) == "function" then v = "function" end
    out[#out + 1] = string.rep(" ", depth) .. tostring(k) .. "=" .. (type(v) == "table" and "" or tostring(v))
    if type(v) == "table" then dump(v, out, depth + 1) end
  end
end
local function scene()
  local out = {}
  for _, tree in ipairs(Stubs.lvgl.trees) do dump(tree, out, 0) end
  return table.concat(out, "\n")
end

local function newWidget(theme)
  for k, v in pairs(GROUND) do Stubs.sensors[k] = v end
  _G.rfsuite.require("tasks/msp/runtime.lua").isFblConnected = function() return true end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 458 }, {})
  w.preferences = w.preferences or {}
  w.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  return w
end
local function pass(w)
  Stubs.tick()
  w.refresh(w, nil, nil)
end
-- Passes until the scene of `phase` stands.
local function settle(w, phase, theme)
  for i = 1, 1200 do
    pass(w)
    if i > 50 and w.connectionReady == true and w._job == nil and w.built and w.flightMode == phase
      and w.themePath == theme then return true end
  end
  return false
end

local function fly(theme)
  newWorld()
  local w, scenes = newWidget(theme), {}
  local function take(phase)
    local ok = settle(w, phase, theme)
    scenes[phase] = scene()
    scenes[phase .. " shown"] = ok and w._themeShown or ("never settled in " .. phase .. ", at " .. tostring(w.flightMode))
  end
  take("preflight")
  for k, v in pairs(FLIGHT) do Stubs.sensors[k] = v end
  take("inflight")
  for k in pairs(FLIGHT) do Stubs.sensors[k] = 0 end
  take("postflight")
  return scenes, w
end

local plainScenes
local function dashboardChecks()
  plainScenes = plainScenes or fly("user/plain")
  local scenes, w = fly("user/srb-rc")
  for _, phase in ipairs({ "preflight", "inflight", "postflight" }) do
    check(plainScenes[phase .. " shown"] == "user/plain" and #plainScenes[phase] > 2000, "control, " .. phase .. ": the shipped files draw",
      plainScenes[phase .. " shown"] .. ", " .. #plainScenes[phase])
    check(scenes[phase .. " shown"] == "user/srb-rc", phase .. ": the theme itself is shown", scenes[phase .. " shown"])
    check(scenes[phase] == plainScenes[phase], phase .. ": the same nodes as the shipped theme")
    check(not string.find(scenes[phase], "=raised", 1, true), phase .. ": every getter answers")
  end
  check(plainScenes.preflight ~= plainScenes.inflight and plainScenes.inflight ~= plainScenes.postflight, "control: the phases differ")

  -- Another theme chosen: everything of the one left is let go of, and nothing of the new one.
  local modules, dir = _G.rfsuite.modules, USER .. "srb-rc/"
  local suite, common = modules[dir], modules[dir .. "common.lua"]
  check(suite ~= nil and common ~= nil, "control: the theme's files are kept while it is shown")
  w.preferences.dashboard = { theme_preflight = "user/free", standby_intro_seen = true }
  if type(w.reloadActiveTheme) == "function" then w:reloadActiveTheme() end
  w._themeReloadPending = true
  settle(w, "postflight", "user/free")
  local kept = {}
  for path, module in pairs(modules) do
    if string.sub(path, 1, #dir) == dir or module == suite or module == common then kept[#kept + 1] = path end
  end
  check(w.themePath == "user/free", "control: the theme has changed", w.themePath)
  check(#kept == 0, "a theme no dashboard shows is let go of", table.concat(kept, ", "))
  local new = modules[USER .. "free/"]
  check(new ~= nil and new.path == "user/free" and modules[USER .. "free/shared.lua"] ~= nil, "the files of the one shown are kept")
end

local function viewChecks()
  newWorld()
  local w = newWidget("user/free")
  settle(w, "preflight", "user/free")
  check(string.find(scene(), "text=theme from user/free", 1, true) ~= nil, "a theme that draws itself is shown", w._themeShown)
  _G.freeViewOpen = true
  for _ = 1, 40 do pass(w) end
  check(string.find(scene(), "text=view from user/free", 1, true) ~= nil, "its view is shown")
  check(_G.freeRuns == 1, "the file both take is run once", _G.freeRuns)

  -- The card does not give the module the argument comes from: a theme that takes nothing is shown all the same.
  newWorld()
  local plain, asked = _G.loadScript, 0
  _G.loadScript = function(path, mode)
    if string.sub(path, -14) == "/theme_api.lua" then asked = asked + 1 return nil, path .. ": no answer" end
    return plain(path, mode)
  end
  w = newWidget("user/plain")
  check(settle(w, "preflight", "user/plain") and asked > 0, "control: the module was asked for", asked)
  local drawn = scene()
  plainScenes = plainScenes or fly("user/plain")
  check(w._themeShown == "user/plain" and drawn == plainScenes.preflight, "a theme without the argument is shown when its module cannot be read", w._themeShown)
end

-- ---------------------------------------------------------------------------
-- The settings page
-- ---------------------------------------------------------------------------

local function hex(s) return (string.gsub(s, ".", function(c) return string.format("%02x", string.byte(c)) end)) end

-- `stored`: the theme's options as they stand on the card; `chosen`: the pilot's scheme and units.
local function settingsPage(name, page, stored, chosen)
  newWorld()
  local Prefs = _G.rfsuite.require("lib/preferences.lua")
  local radio = Prefs.load()
  radio.dashboard = radio.dashboard or {}
  _G.rfsuite.preferences = radio
  if chosen then
    radio.general.color_scheme, radio.localizations.temperature_unit, radio.localizations.altitude_unit = chosen[1], chosen[2], chosen[3]
    radio.dashboard.battery_low = chosen[4]
  end
  for key, value in pairs(stored or {}) do
    radio.dashboard[_G.rfsuite.require("app/pages/settings/dashboard/lib.lua").themeConfigKey("user/" .. name, key)] = value
  end
  local folder = USER .. name .. "/"
  local init = assert(loadScript(folder .. "init.lua"))()
  local theme = { id = 1, path = "user/" .. name, name = "Mine", source = "user", folder = name, configurePath = folder .. init.configure,
    pages = init.pages }
  local Lib = _G.rfsuite.paths.core .. "/app/pages/settings/dashboard/lib.lua"
  local plain = _G.loadScript
  _G.loadScript = function(path, mode)
    local chunk = plain(path, mode)
    if chunk and path == Lib then
      return function(...)
        local lib = chunk(...)
        lib.listThemes = function() return { theme } end
        return lib
      end
    end
    return chunk
  end
  local host = assert(loadfile("bin/settings_core/page_host.lua"))()(
    assert(loadScript(_G.rfsuite.paths.core .. "/app/pages/settings/dashboard/settings/page.lua"))())
  local children = {}
  host.build({ x = 0, y = 0, w = 800, h = 400, children = children, preferences = radio, requestRebuild = function() end,
    menu = { getCurrentMenuId = function() return "settings_dashboard_settings_" .. hex("user/" .. name) .. "_" .. page .. "_page" end } })
  local out = {}
  dump(children, out, 0)
  return table.concat(out, "\n"), #children
end

local plainPages = {}
local function settingsChecks()
  check(string.find(settingsPage("free", "look"), "text=settings of user/free", 1, true) ~= nil, "a settings module is told its theme")
  check(string.find(settingsPage("free", "preflight"), "TILE OF user/free lightCm30", 1, true) ~= nil, "the page of a phase finds the theme's tiles, and they know scheme, units and levels")
  check(string.find(settingsPage("free", "preflight", nil, { "dark", 1, 1, 55 }), "TILE OF user/free darkFft55", 1, true) ~= nil, "they know the ones the pilot has chosen")
  -- A settings module that loads its options before it asks for the phase pages: the pages show what is stored all the same.
  for page, stored in pairs({ keys = { theme_key_mdl = "menu" }, bar = { bar_slot4 = "clock" }, preflight = { field_preflight_1_1 = "rpm" } }) do
    local text, plain = settingsPage("srb-rc", page, stored), settingsPage("srb-rc", page)
    check(text ~= plain, "control, settings page " .. page .. ": a stored choice shows")
    check(settingsPage("early", page, stored) == text, "settings page " .. page .. ": the same where the options were loaded first")
  end
  for _, page in ipairs({ "look", "preflight", "inflight", "postflight", "bar", "keys" }) do
    if plainPages[page] == nil then
      local text, count = settingsPage("plain", page)
      plainPages[page] = { text = text, count = count }
    end
    check(plainPages[page].count > 3, "control, settings page " .. page .. ": the shipped files list settings", plainPages[page].count)
    for other, drawn in pairs(plainPages) do
      check(other == page or drawn.text ~= plainPages[page].text, "control, settings page " .. page .. ": another page than " .. other)
    end
    local text = settingsPage("srb-rc", page)
    check(text == plainPages[page].text, "settings page " .. page .. ": the same controls as the shipped theme")
  end
end

-- The pilot's colour scheme, units and battery levels: a defined value whatever stands in the settings, and the one just saved, without a
-- restart: lib/preferences.lua writes the file, the dashboard finds it changed and reads it. Saved while the model is armed,
-- it comes with the disarm, as every setting does.
local function choiceChecks()
  newWorld()
  local Api = _G.rfsuite.require("widgets/dashboard/theme_api.lua")
  local function said(preferences)
    local scheme, units = Api.choices(preferences)
    return tostring(scheme) .. " " .. tostring(units.temperature) .. " " .. tostring(units.altitude)
  end
  for name, preferences in pairs({ ["no settings"] = false, ["no sections"] = {}, ["empty sections"] = { general = {}, localizations = {} },
    ["sections that are none"] = { general = 5, localizations = "x" },
    ["values nobody offers"] = { general = { color_scheme = "blue" }, localizations = { temperature_unit = 7, altitude_unit = true } } }) do
    local ok, got = pcall(said, preferences)
    check(ok and got == "light C m", "scheme and units, " .. name .. ": the defaults", got)
  end
  check(said({ general = { color_scheme = "dark" }, localizations = { temperature_unit = 1, altitude_unit = "1" } }) == "dark F ft", "scheme and units as chosen")

  local Prefs = _G.rfsuite.require("lib/preferences.lua")
  local w, size, prefs = nil, 100, Prefs.load()
  local function look() return string.match(scene(), "text=look ([^\n]+)") or "no scene" end
  -- Saves the settings as the tool does and lets the dashboard go on.
  local function saved(scheme, temperature, altitude)
    prefs.general.color_scheme, prefs.localizations.temperature_unit, prefs.localizations.altitude_unit = scheme, temperature, altitude
    prefs.dashboard.theme_preflight, prefs.dashboard.standby_intro_seen = "user/free", true
    assert(Prefs.save(prefs))
    size = size + 1
    Stubs.prefsStat = { size = size, time = size }
    if w == nil then w = newWidget("user/free") end
    for _ = 1, 400 do pass(w) end
    return look()
  end
  check(saved("light", 0, 0) == "light C m", "control: the theme draws the defaults")
  for _, step in ipairs({ { "dark", 0, 0 }, { "dark", 1, 0 }, { "dark", 1, 1 }, { "light", 1, 1 }, { "light", 0, 1 }, { "light", 0, 0 } }) do
    local want = step[1] .. " " .. (step[2] == 1 and "F" or "C") .. " " .. (step[3] == 1 and "ft" or "m")
    local got = saved(step[1], step[2], step[3])
    check(got == want and w.themePath == "user/free", "saved while the dashboard stands: " .. want, got)
  end
  local function battery() return string.match(scene(), "text=battery ([^\n]+)") or "no scene" end
  local function savedLevels(low, critical)
    prefs.dashboard.battery_low, prefs.dashboard.battery_critical = low, critical
    saved("light", 0, 0)
    return battery()
  end
  check(battery() == "30 15", "control: the theme draws the standard levels", battery())
  for _, step in ipairs({ { 60, 40, "60 40" }, { 20, nil, "20 15" }, { 10, nil, "10 10" }, { nil, nil, "30 15" } }) do
    local got = savedLevels(step[1], step[2])
    check(got == step[3], "battery levels saved while the dashboard stands: " .. step[3], got)
  end
  for k, v in pairs(FLIGHT) do Stubs.sensors[k] = v end
  for _ = 1, 100 do pass(w) end
  prefs.dashboard.battery_low, prefs.dashboard.battery_critical = 70, 50
  local armed = saved("dark", 1, 1)
  check(battery() == "30 15", "battery levels saved while the model is armed: not read yet", battery())
  local held = w.preferences.general.color_scheme
  check(w.state.armed == true and armed == "light C m" and held == "light", "saved while the model is armed: not read yet",
    tostring(w.state.armed) .. " " .. armed .. " " .. tostring(held))
  for k in pairs(FLIGHT) do Stubs.sensors[k] = 0 end
  for _ = 1, 400 do pass(w) end
  check(w.state.armed == false and look() == "dark F ft", "and it is there after the disarm", tostring(w.state.armed) .. " " .. look())
  check(battery() == "70 50", "and so are the levels", battery())
end

-- A stop at the instruction limit while a theme's file is run: whatever stands behind it, the theme is there again after the
-- next load, and no file is kept half made.
local function stopChecks()
  newWorld()
  local Api = _G.rfsuite.require("widgets/dashboard/theme_api.lua")
  local dir = USER .. "srb-rc/"
  local chunk = assert(loadScript(dir .. "preflight.lua"))
  local function run() return chunk(Api.of(dir)) end
  local function reset() for path in pairs(_G.rfsuite.modules) do if string.sub(path, 1, #dir) == dir then _G.rfsuite.modules[path] = nil end end end
  local total = 0
  debug.sethook(function() total = total + 1 end, "", 1)
  run()
  debug.sethook()
  local bad, stops = nil, 0
  for at = 1, total do
    reset()
    local used = 0
    local ok, err = pcall(function()
      debug.sethook(function() used = used + 1 if used == at then debug.sethook() error("CPU limit", 0) end end, "", 1)
      run()
      debug.sethook()
    end)
    debug.sethook()
    if not ok then
      stops = stops + 1
      if err ~= "CPU limit" then bad = bad or at .. ": " .. tostring(err) end
    end
    local again, module = pcall(run)
    local common = _G.rfsuite.modules[dir .. "common.lua"]
    if not again or type(module) ~= "table" or type(common) ~= "table" or type(common.batteryBar) ~= "function" then bad = bad or at end
  end
  check(stops > 50, "control: the stops fell into the run", stops .. " of " .. total)
  check(bad == nil, "stopped at any instruction, the theme's file runs whole the next time", bad)
end

local GROUPS = { module = moduleChecks, dashboard = dashboardChecks, view = viewChecks, settings = settingsChecks, choice = choiceChecks, stop = stopChecks }

if selfTest then
  local RUNTIME, API = "widgets/dashboard/runtime.lua", "widgets/dashboard/theme_api.lua"
  local MUTATIONS = {
    { "dashboard", "a phase module without the argument", RUNTIME,
      'local ok, theme = (base == SYSTEM_THEME_BASE and runWhole or pcall)(utils.runThemeFile, chunk, base .. folder .. "/")', "local ok, theme = pcall(chunk)" },
    { "view", "a view without the argument", RUNTIME,
      'local ok, module = (base == SYSTEM_THEME_BASE and runWhole or pcall)(utils.runThemeFile, chunk, base .. folder .. "/")', "local ok, module = pcall(chunk)" },
    { "settings", "the settings module without the argument", "app/pages/settings/dashboard/settings/page.lua",
      "local loadedOk, loaded = pcall(chunk, suite)", "local loadedOk, loaded = pcall(chunk)" },
    { "settings", "a phase page without the argument", "app/pages/settings/dashboard/fields_form.lua",
      'pcall(chunk, ThemeApi.of(folder))', "pcall(chunk)" },
    { "module", "a suite made for every holder", API, "    modules[folder] = suite\n", "" },
    { "dashboard", "the suite itself kept", RUNTIME, "      modules[path] = nil\n      -- Only the global", "      if slash < #path then modules[path] = nil end\n      -- Only the global" },
    { "settings", "the folder of the settings file taken for the theme's", API, 'string.sub(path, 1, (string.find(path, "/", #base + 1, true)))', 'string.match(path, "^(.*/)")' },
    { "dashboard", "a loaded file kept where no release finds it", API, "    modules[path] = module\n", '    modules[path] = module\n    modules["/kept" .. path] = module\n' },
    { "choice", "scheme and units kept although a unit has changed", API, "kept[2] == temperature and ", "" },
    { "choice", "the battery levels not handed on", RUNTIME, "self.state.units, self.state.fuelLevels = ThemeApi.choices", "self.state.units = ThemeApi.choices" },
    { "settings", "the settings page's tiles without the battery levels", "app/pages/settings/dashboard/fields_form.lua", ", fuelLevels = fuelLevels }", " }" },
    { "choice", "scheme and units taken once for good", RUNTIME, "    if ThemeApi then self.state.scheme", "    if ThemeApi and self.state.scheme == nil then self.state.scheme" },
    { "choice", "saved settings read while armed", RUNTIME, "if not force and (self.state.armed or", "if not force and (false or" },
    { "choice", "a unit nobody offers taken for the other one", API, 'tonumber(temperature) == 1 and "F" or "C"', 'tonumber(temperature or 0) == 0 and "C" or "F"' },
    { "choice", "the scheme handed on as it is stored", API, 'scheme = scheme == "dark" and "dark" or "light"', "scheme = scheme" },
    { "choice", "the altitude's unit read from the temperature's", API, "tonumber(altitude)", "tonumber(temperature)" },
    { "settings", "options loaded first, and the phase pages not read", "app/pages/settings/dashboard/theme_options.lua", "if values ~= nil and form.owns(state.page) then", "if false then" },
    { "settings", "the settings page's tiles told the defaults", "app/pages/settings/dashboard/fields_form.lua", "ThemeApi.choices(_G.rfsuite.preferences)", "ThemeApi.choices(nil)" },
    { "settings", "the settings page's tiles without scheme and units", "app/pages/settings/dashboard/fields_form.lua", ", scheme = scheme, units = units, ", ", " },
    { "module", "a loaded file run at each call", API, "    modules[path] = module\n", "" },
    { "stop", "a file kept before it has run", API, "    module = chunk(suite)\n    modules[path] = module\n",
      "    modules[path] = {}\n    module = chunk(suite)\n    modules[path] = module\n" },
    { "module", "a loaded file without the argument", API, "module = chunk(suite)", "module = chunk()" },
    { "module", "a pilot's theme read from bytecode", API, 'local mode = user and "t" or', "local mode =" },
    { "module", "every theme taken for a shipped one", API, '(user and "user/" or "system/")', '"system/"' },
  }
  quiet = true
  GROUPS.dashboard() GROUPS.settings() GROUPS.choice()   -- the shipped side is made once, unchanged
  assert(failures == 0, "the unchanged code fails already")
  local missed = 0
  for _, m in ipairs(MUTATIONS) do
    failures, mutation = 0, { m[3], m[4], m[5] }
    local ok = pcall(GROUPS[m[1]])
    -- A change whose text is not in the file any more is none: the error it raises could pass for a caught one.
    local caught = failures > 0 and mutation.applied == true
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. m[2] .. (mutation.applied and "" or " (not applied)") .. (ok and "" or " (raised)"))
  end
  Stubs.releaseCard()
  print(string.format("theme suite self-test: %d changes, %d missed", #MUTATIONS, missed))
  os.exit(missed == 0 and 0 or 1)
end

moduleChecks()
dashboardChecks()
viewChecks()
settingsChecks()
choiceChecks()
stopChecks()
Stubs.releaseCard()
print(string.format("theme suite: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
