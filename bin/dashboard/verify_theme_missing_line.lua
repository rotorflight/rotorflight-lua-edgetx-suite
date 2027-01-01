-- The waiting screen's line about a chosen theme that is not on the card. Offline:
--
--   lua5.3 bin/dashboard/verify_theme_missing_line.lua
--   lua5.3 bin/dashboard/verify_theme_missing_line.lua --source-root <other-checkout>
--
-- The dashboard's real runtime in the accounting world (bin/accounting/stubs), passes 0.1 s apart.
-- What is checked:
--   shown    a theme that is neither installed nor shipped is named in the information strip, in the warning
--            color, in the zone and in full screen, and the connection reason stays below it;
--   follows  it goes when a theme is chosen that is there, and names the next one that is not;
--   silent   a theme that is there and does not load, a card that does not answer, and a shipped theme's name
--            that is installed in the user folder put nothing there, nor does a zone with one line of text;
--   stopped  a load or the question cut off at the instruction limit, each time it is tried, leaves no name of
--            the theme before;
--   phases   a theme that is missing for the flight or for after it alone is not named, and the model's own
--            theme is once the model was there;
--   beside   rf2bg keeps the strip, and a flight controller brings the dashboard as ever;
--   kept     nothing is saved, and whether a theme is missing is asked once behind a load that failed and never
--            where the theme draws;
--   fits     the line is whole in both languages on the zones of the supported screens, and a long name is cut
--            behind its beginning.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end
local root = ROOT
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 bin/dashboard/verify_theme_missing_line.lua [--source-root <checkout>]\n")
  os.exit(2)
end

local Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()
local CORE, USER = "/SCRIPTS/RFSUITE/core/", "/SCRIPTS/RFSUITE/user/dashboard/"
local THEMES = CORE .. "widgets/dashboard/themes/"

local function line(name) return "Theme " .. name .. " is missing: Default until it is back" end
local REASON = "Flight controller not detected"
local WAITING = "Waiting for MSP link"
local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

local plainOpen = io.open
local linkUp, asked, saves = false, 0, 0

-- `files`: what stands in the user's theme folder; `opts.gone`: a shipped theme that is not there; `opts.deaf`: how many of the
-- first questions for an init.lua the card does not answer; `opts.broken`: a file of the user's that does not compile.
local function world(files, opts)
  opts = opts or {}
  io.open = plainOpen
  Stubs.clearCard()
  Stubs.install(root)
  Stubs.installTool()
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  linkUp, asked, saves = false, 0, 0
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local gone, deaf = opts.gone and THEMES .. opts.gone .. "/", opts.deaf or 0
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if gone and string.sub(path, 1, #gone) == gone then return nil, "no such file" end
    -- As on the radio, where a file that does not compile is an answer; the stub raises for it.
    if opts.broken and path == USER .. opts.broken then return nil, "unexpected symbol near <eof>" end
    return load(path, mode)
  end
  io.open = function(path, mode)
    if mode == "r" and (string.match(path, "/init%.lua$") or string.match(path, "/installed%.json$") or string.match(path, "/widget%.lua$")) then
      asked = asked + 1
      if asked <= deaf or gone and string.sub(path, 1, #gone) == gone then return nil end
    end
    -- The shipped files stand in the checkout.
    if string.sub(path, 1, #CORE) == CORE then path = root .. "/src/rfsuite/" .. string.sub(path, #CORE + 1) end
    return plainOpen(path, mode)
  end
  for name, text in pairs(files or {}) do
    _G.mkdir(USER .. string.match(name, "^[^/]+"))
    local f = assert(io.open(USER .. name, "wb"))
    f:write(text)
    f:close()
  end
end

local function dashboard(choice)
  local out = { standby_intro_seen = true }
  if type(choice) == "table" then for k, v in pairs(choice) do out[k] = v end else out.theme_preflight = choice end
  return out
end

local function start(choice, zone)
  local Runtime = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new(zone or { x = 0, y = 0, w = 480, h = 272 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = dashboard(choice)
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  local save = Preferences.save
  Preferences.save = function(...) saves = saves + 1; return save(...) end
  return widget
end

local function pass(widget, count, event)
  for _ = 1, count do
    Stubs.tick()
    widget.refresh(widget, event, nil)
  end
end

local function labelled(text)
  local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees] or {}
  for i = 1, #tree do
    local node = tree[i]
    if node.type == "label" and (type(node.text) == "function" and node.text() or node.text) == text then
      return node, i, tree
    end
  end
  return nil
end

-- Long enough for the theme's load, a look at the special functions and the builds after them.
local SETTLE = 90
local SCENE = 'return { build = function() return { { type = "label", x = 0, y = 0, text = "OWN" } } end }'

-- Another choice saved on the radio: the settings are a new table, and the theme is loaded again.
local function choose(widget, choice)
  widget.preferences = { general = widget.preferences.general, dashboard = dashboard(choice) }
  widget.theme, widget.themePath, widget.renderKey, widget._standbyTexts = nil, nil, nil, nil
end

-- Shown.
for _, case in ipairs({ { "an own theme", "user/none", "none" }, { "one that is shipped no longer", "system/urban", "urban", "urban" } }) do
  for _, event in ipairs({ false, 0 }) do
    world(nil, { gone = case[4] })
    local widget = start(case[2])
    pass(widget, SETTLE, event or nil)
    local tag = case[1] .. (event and ", full screen" or ", zone")
    local node, at, tree = labelled(line(case[3]))
    check(node ~= nil, tag .. ": the line is shown", widget.state.standbyInfoKind)
    check(labelled(REASON) == nil, tag .. ": it stands in the strip, in the place of the general reason")
    check(labelled(WAITING) ~= nil, tag .. ": the connection reason stays below it")
    local warning = _G.rfsuite.require("lib/color_schemes.lua").colors(nil).warning
    check(at ~= nil and tree[at - 1].type == "rectangle" and tree[at - 1].color == warning, tag .. ": its marker has the warning color")
    check(widget._themeShown == "system/default", tag .. ": Default stands in, the control", widget._themeShown)
    check(saves == 0 and widget.preferences.dashboard.theme_preflight == case[2], tag .. ": nothing is saved", saves)
  end
end

-- Follows the choice, on the standing screen.
do
  world()
  local widget = start("user/none")
  pass(widget, SETTLE)
  check(labelled(line("none")) ~= nil, "another choice: the line stands first")
  choose(widget, "user/other")
  pass(widget, SETTLE)
  check(labelled(line("other")) ~= nil and labelled(line("none")) == nil, "another choice: it names the next one that is missing")
  choose(widget, "system/default")
  pass(widget, SETTLE)
  check(labelled(REASON) ~= nil and labelled(line("other")) == nil, "another choice: with a theme that is there it goes")
  check(widget._treeKind == "standby", "another choice: the waiting screen stands, the control", widget._treeKind)
end

-- The same by a Save on the radio: the settings are in their file, and the dashboard reads it again by itself.
do
  world()
  local function save(theme, size)
    _G.mkdir("/SCRIPTS/RFSUITE/user")
    local f = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "wb"))
    f:write('return { dashboard = { theme_preflight = "' .. theme .. '", standby_intro_seen = true } }')
    f:close()
    Stubs.prefsStat = { size = size, time = { year = 2027, mon = 1, day = 1, hour = 12, min = 0, sec = size } }
  end
  save("user/none", 10)
  local widget = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 480, h = 272 }, {})
  pass(widget, SETTLE)
  check(labelled(line("none")) ~= nil, "a saved choice: the line stands first", widget.state.standbyInfoKind)
  save("system/default", 11)
  pass(widget, SETTLE)
  check(widget.themePath == "system/default" and labelled(REASON) ~= nil, "a saved choice: with a theme that is there it goes",
    tostring(widget.themePath) .. ", " .. tostring(widget.state.standbyInfoKind))
  save("user/other", 12)
  pass(widget, SETTLE)
  check(labelled(line("other")) ~= nil, "a saved choice: one that is missing is named", widget.state.standbyInfoKind)
end

-- The next choice is missing as well, and the radio stops its load, or the question behind that, each time: the name before is gone.
for _, where in ipairs({ "load", "question" }) do
  world()
  local function save(theme, size)
    _G.mkdir("/SCRIPTS/RFSUITE/user")
    local f = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "wb"))
    f:write('return { dashboard = { theme_preflight = "' .. theme .. '", standby_intro_seen = true } }')
    f:close()
    Stubs.prefsStat = { size = size, time = { year = 2027, mon = 1, day = 1, hour = 12, min = 0, sec = size } }
  end
  save("user/none", 10)
  local widget = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 480, h = 272 }, {})
  pass(widget, SETTLE)
  check(labelled(line("none")) ~= nil, "stopped in the " .. where .. ": the line stands first", widget.state.standbyInfoKind)
  local stops = 0
  local function stop() stops = stops + 1; error("CPU limit", 0) end
  if where == "load" then
    local load = _G.loadScript
    _G.loadScript = function(path, mode) if string.find(path, "/other/", 1, true) then stop() end return load(path, mode) end
  else
    _G.rfsuite.require("widgets/dashboard/theme_api.lua").missing = stop
  end
  save("user/other", 11)
  for _ = 1, SETTLE do Stubs.tick(); pcall(widget.refresh, widget, nil, nil) end
  check(stops > 0, "stopped in the " .. where .. ": it was, the control", stops)
  check(labelled(line("none")) == nil and labelled(REASON) ~= nil, "stopped in the " .. where .. ": the name before is gone",
    widget.state.standbyInfoKind)
end

-- Silent, each with what the dashboard draws as its control.
for _, case in ipairs({
  { "a shipped theme", "system/urban", "system/urban" },
  { "an own theme that is there", "user/mine", "user/mine", { ["mine/init.lua"] = 'return { name = "Mine", preflight = "a.lua" }', ["mine/a.lua"] = SCENE } },
  { "an init.lua that does not compile", "user/mine", "system/default", { ["mine/init.lua"] = "return {" }, { broken = "mine/init.lua" } },
  { "a theme file that raises", "user/mine", "system/default", { ["mine/init.lua"] = 'return { name = "Mine", preflight = "a.lua" }', ["mine/a.lua"] = 'error("no")' } },
  { "one without an init.lua whose file raises", "user/old", "system/default", { ["old/widget.lua"] = 'error("no")' } },
  { "one without an init.lua whose file does not compile", "user/old", "system/default", { ["old/widget.lua"] = "return {" }, { broken = "old/widget.lua" } },
  { "a shipped name, installed and shipped no longer", "system/urban", "system/default",
    { ["urban/init.lua"] = 'return { name = "Urban", preflight = "a.lua" }', ["urban/a.lua"] = SCENE, ["urban/installed.json"] = "{}" }, { gone = "urban" } },
}) do
  world(case[4], case[5])
  local widget = start(case[2])
  pass(widget, SETTLE)
  check(widget._treeKind == "standby" and labelled(REASON) ~= nil, case[1] .. ": no line", widget.state.standbyInfoKind)
  check(widget._themeShown == case[3], case[1] .. ": what is drawn, the control", widget._themeShown)
end

-- The same for a card that begins to answer at any of the first questions. Where it is silent for the load as well, Default is
-- drawn for a theme that is there, which is no reason to call it missing.
local drawn = {}
for deaf = 1, 24 do
  world({ ["mine/init.lua"] = 'return { name = "Mine", preflight = "a.lua" }', ["mine/a.lua"] = SCENE }, { deaf = deaf })
  local widget = start("user/mine")
  pass(widget, SETTLE)
  drawn[tostring(widget._themeShown)] = true
  check(labelled(line("mine")) == nil and labelled(REASON) ~= nil, "a card that does not answer the first " .. deaf .. ": no line",
    widget.state.standbyInfoKind)
end
-- One of a single file, widget.lua without an init.lua, draws.
do
  world({ ["old/widget.lua"] = SCENE })
  local widget = start("user/old")
  pass(widget, SETTLE)
  check(widget._themeShown == "user/old" and labelled(REASON) ~= nil, "a theme without an init.lua that is drawn: no line",
    tostring(widget._themeShown) .. ", " .. tostring(widget.state.standbyInfoKind))
end
check(drawn["user/mine"] and drawn["system/default"], "a card that does not answer: the theme and Default were drawn, the control")

-- A zone with one line of text keeps the general reason in it, and one made high gets the line.
do
  world()
  local widget = start("user/none", { x = 0, y = 0, w = 480, h = 120 })
  pass(widget, SETTLE)
  check(labelled(REASON) ~= nil and labelled(line("none")) == nil, "a zone with one line of text keeps the general reason")
  widget.zone = { x = 0, y = 0, w = 480, h = 272 }
  pass(widget, SETTLE)
  check(labelled(line("none")) ~= nil, "a zone made high gets the line")
  widget.i18n = _G.rfsuite.require("i18n/init.lua").new("de")
  pass(widget, 30)
  check(labelled("Theme none fehlt: Default, bis es wieder da ist") ~= nil, "language: the line is in German")
end

-- Only the theme for the ground: a missing one for another phase is not named, and the card is not asked for it on each load.
for _, key in ipairs({ "theme_inflight", "theme_postflight" }) do
  world()
  local widget = start({ theme_preflight = "system/urban", theme_per_phase = true, [key] = "user/none" })
  pass(widget, SETTLE)
  check(labelled(REASON) ~= nil and widget._themeShown == "system/urban", key .. ": not named", widget.state.standbyInfoKind)
end

-- rf2bg keeps the strip.
do
  world()
  Stubs.customFunctions[5] = { switch = 1, func = FUNC_PLAY_SCRIPT, name = "rf2bg", active = 1, repetition = 0 }
  local widget = start("user/none")
  pass(widget, SETTLE)
  check(labelled("Remove rf2bg from Special Functions") ~= nil and labelled(line("none")) == nil, "rf2bg: its line comes first")
  Stubs.customFunctions[5] = { switch = 0, func = 0, active = 0, repetition = 0 }
  pass(widget, SETTLE)
  check(labelled(line("none")) ~= nil, "rf2bg: once it is gone the theme's line stands")
end

-- A flight controller brings the dashboard, and the model's own theme is named once the model was there.
do
  world()
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  local widget = start("user/none", { x = 0, y = 0, w = 800, h = 458 })
  pass(widget, SETTLE)
  check(labelled(line("none")) ~= nil, "connect: the line stands first")
  linkUp = true
  pass(widget, 400)
  check(widget.connectionReady == true and widget.built == true and widget._treeKind == "scene" and widget._themeShown == "system/default"
    and labelled(line("none")) == nil, "connect: the dashboard is up, drawn by Default", tostring(widget._treeKind) .. ", " .. tostring(widget.built))
  choose(widget, "system/default")
  widget.modelPreferences = { dashboard = { overrides = true, model_theme_preflight = "user/models" } }
  _G.rfsuite.session.modelPreferences = widget.modelPreferences
  pass(widget, 60)
  linkUp = false
  pass(widget, 150)
  check(widget._treeKind == "standby" and labelled(line("models")) ~= nil, "a model's own theme: named once it was there",
    tostring(widget._treeKind) .. ", " .. tostring(widget.state.standbyInfoKind))
  check(saves == 0, "connect: nothing is saved", saves)
end

-- It is asked for a theme that did not load, and never again in the passes behind that.
for _, case in ipairs({ { "system/urban", 0 }, { "user/none", 1 } }) do
  world()
  local widget = start(case[1])
  local Api, calls = _G.rfsuite.require("widgets/dashboard/theme_api.lua"), 0
  local missing = Api.missing
  Api.missing = function(path) calls = calls + 1; return missing(path) end
  pass(widget, 200)
  check(missing ~= nil and calls == case[2], case[1] .. ": asked whether it is missing " .. case[2] .. " time(s) in 200 passes", calls)
end

-- The question to the card by itself: how often it is asked, and a card that does not answer yet.
local function themeApi()
  _G.rfsuite = { paths = { core = "/SCRIPTS/RFSUITE/core", user = "/SCRIPTS/RFSUITE/user" } }
  return assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/theme_api.lua"))()
end
local URBAN = { ["urban/init.lua"] = "return {}", ["urban/installed.json"] = "{}" }
for _, case in ipairs({
  { "a shipped theme", "system/urban", 2, false }, { "one installed, shipped no longer", "system/urban", 3, false, URBAN, { gone = "urban" } },
  { "a missing one", "user/none", 4, true }, { "no choice", "nil", 0, false }, { "none stored", nil, 0, false },
}) do
  world(case[5], case[6])
  local Api = themeApi()
  local missing = Api.missing or function() end
  check(missing(case[2]) == case[4] and asked == case[3], "the card: " .. case[1] .. ", in " .. case[3] .. " questions", asked)
  check(missing(case[2]) == case[4], "the card: " .. case[1] .. ", the same once more")
end
for deaf = 1, 3 do
  world(nil, { deaf = deaf })
  local missing = themeApi().missing or function() end
  local early = false
  for _ = 1, deaf do early = early or missing("user/none") ~= false end
  check(not early and missing("user/none") == true, "silent for " .. deaf .. " questions: a missing one is missed behind them and not before")
end

-- Fits, by EdgeTX's own font widths.
do
  world()
  local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
  local Standby = _G.rfsuite.require("widgets/dashboard/standby.lua")
  for _, locale in ipairs({ "en", "de" }) do
    local texts = assert(loadfile(root .. "/src/rfsuite/i18n/" .. locale .. ".lua"))().widgets.dashboard.standby
    local text = texts.info_theme_missing
    check(type(text) == "string", locale .. ": the line has a text")
    for _, zone in ipairs({ { "lrg", 800, 480 }, { "lrg", 800, 458 }, { "lrg", 800, 412 }, { "std", 480, 320 }, { "std", 480, 272 }, { "std", 480, 270 },
        { "std", 480, 222 }, { "std", 390, 270 }, { "std", 390, 222 }, { "lrg", 400, 412, true }, { "std", 240, 222, true } }) do
      local font = Widths[zone[1]].XS
      lcd.sizeText = function(value)
        local width = 0
        for _, code in utf8.codes(tostring(value)) do width = width + assert(font[code], "no width for " .. code) end
        return width, font.line
      end
      local tag = string.format("%s %dx%d", locale, zone[2], zone[3])
      local function strip(name)
        local whole = string.format(text or "", name)
        local children = Standby.build({ w = zone[2], h = zone[3] }, "Waiting", function(key, fallback) return texts[key] or fallback end,
          {}, {}, {}, { text = whole, level = "warning" })
        for i = 1, #children do if children[i].type == "label" then return children[i].text, whole end end
      end
      local drawn, whole = strip("cockpit")
      if zone[4] then
        -- Half the width, as in a layout of two columns: the name and what is the matter with it stand in front.
        check(text ~= nil and string.find(drawn, locale == "de" and "cockpit fehlt" or "cockpit is missing", 1, true), tag .. ": what is missing is said", drawn)
      else
        check(text ~= nil and drawn == whole, tag .. ": the line is whole", drawn)
      end
      drawn, whole = strip(string.rep("W", 200))
      check(drawn ~= whole and string.sub(drawn, 1, 10) == "Theme WWWW", tag .. ": a long name is cut behind its beginning", drawn)
    end
  end
end

io.open = plainOpen
print(string.format("verify_theme_missing_line: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
