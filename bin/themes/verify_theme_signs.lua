-- The small facts the suite hands a dashboard theme beside the readings (docs/developer/dashboard-themes.md): how long the
-- link has been up, the transmitter's battery, whether the model has a picture of its own, the suite's logo for a light and
-- a dark ground, and whether the speed controller's text is a verdict of the controller. Run
-- from the repository root:
--
--   lua5.3 bin/themes/verify_theme_signs.lua [--verbose | --self-test]
--
-- The real dashboard runs a pilot's own themes from a card in memory; the speed controller's part asks the real source
-- resolver over every protocol, and the theme checker (bin/themes/validate.lua) judges a few small themes. What is checked,
-- beside each value: its missing case, and that a theme which names none of them has nothing more read for it.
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

local function put(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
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

-- The one change of a self-test run: { file, from, to }, taken wherever that file is loaded.
local mutation = nil

local GROUND = { ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
  ["1RSS"] = -42, ["2RSS"] = -45, ["PID#"] = 1, ["RTE#"] = 1, ["Tesc"] = 41, ["Vbec"] = 8.1, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0,
  ["Gov"] = 0 }

-- What the radio answers in this run, and what it was asked.
local linkUp, volts, settings, asked
local function newWorld()
  Stubs.install(".")
  Stubs.installTool()
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  linkUp, volts, asked = true, 7.4, { volts = 0, settings = 0, name = 0, esc = 0 }
  settings = { battMin = 6.6, battMax = 8.4, battWarn = 7.0 }
  local value, info = _G.getValue, _G.getFieldInfo
  _G.getValue = function(name)
    if name == "tx-voltage" then asked.volts = asked.volts + 1 return volts end
    if name == "EscF" or name == "Esc#" then asked.esc = asked.esc + 1 end
    if not linkUp and Stubs.sensors[name] ~= nil then return 0 end
    return value(name)
  end
  _G.getFieldInfo = function(name)
    if name == "tx_battery" then asked.name = asked.name + 1 end
    return info(name)
  end
  _G.getSourceValue = function(name)
    local reading = Stubs.sensors[name]
    if reading == nil then return nil end
    return reading, linkUp, linkUp
  end
  _G.getGeneralSettings = function() asked.settings = asked.settings + 1 return settings end
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local plain = _G.loadScript
  _G.loadScript = function(path, mode)
    if mutation and string.sub(path, -#mutation[1] - 1) == "/" .. mutation[1] then
      local f = assert(io.open(SRC .. mutation[1], "rb"))
      local text = string.gsub(f:read("a"), "\r\n", "\n")
      f:close()
      local first, last = string.find(text, mutation[2], 1, true)
      assert(first and not string.find(text, mutation[2], last + 1, true), "anchor not found exactly once: " .. mutation[2])
      mutation.applied = true
      return assert(load(string.sub(text, 1, first - 1) .. mutation[3] .. string.sub(text, last + 1), "@" .. path))
    end
    return plain(path, mode)
  end
  for name, sources in pairs({ named = 'sources = { "tx_battery" }, ', none = "", viewed = "", menued = "" }) do
    _G.mkdir(USER .. name)
    put(USER .. name .. "/init.lua", 'return { name = "T", preflight = "widget.lua", inflight = "widget.lua", postflight = "widget.lua"'
      .. (name == "viewed" and ', views = { { id = "tx", module = "view.lua", openWhen = function() return _G.signsViewOpen == true end } }' or "")
      .. (name == "menued" and ', views = { { id = "menu", module = "menu.lua" } }' or "") .. " }")
    put(USER .. name .. "/widget.lua", "return { " .. sources .. 'renderKey = function() return "k" end, build = function() '
      .. 'return { { type = "label", x = 0, y = 0, text = "' .. name .. '" } } end }')
  end
  put(USER .. "menued/menu.lua", 'return { sources = function() return { "tx_battery" } end, build = function(children) '
    .. 'children[#children + 1] = { type = "label", x = 0, y = 0, text = "menu" } end }')
  put(USER .. "viewed/view.lua", 'return { sources = function() return { "tx_battery" } end, build = function(children) '
    .. 'children[#children + 1] = { type = "label", x = 0, y = 0, text = "view" } end }')
  _G.signsViewOpen = false
end

local function newWidget(theme)
  for k, v in pairs(GROUND) do Stubs.sensors[k] = v end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 458 }, {})
  w.preferences = w.preferences or {}
  w.preferences.dashboard = { theme_preflight = theme, standby_intro_seen = true }
  return w
end
local fullscreen = nil
local function pass(w)
  Stubs.tick()
  w.refresh(w, fullscreen, nil)
end
local function now() return _G.getTime() / 100 end
local function passFor(w, seconds)
  local until_ = now() + seconds
  while now() < until_ do pass(w) end
end
local function settle(w, theme)
  for i = 1, 1200 do
    pass(w)
    if i > 50 and w.connectionReady == true and w._job == nil and w.built and w._themeShown == theme then return true end
  end
  return false
end

-- Into flight and down again, then the link goes.
local function flyAndLose(w)
  for k, v in pairs({ ["ARM"] = 1, ["Gov"] = 4, ["Thr%"] = 40, ["Hspd"] = 1800 }) do Stubs.sensors[k] = v end
  for i = 1, 4 do
    Stubs.sensors["Curr"] = 20 + i   -- the phase follows readings that move, as they do in flight
    passFor(w, 1)
  end
  check(w.flightMode == "inflight" and w.state.rfConnected == true, "control: the model flies", w.flightMode)
  for _, k in ipairs({ "ARM", "Gov", "Thr%", "Hspd" }) do Stubs.sensors[k] = 0 end
  passFor(w, 2)
  linkUp = false
  passFor(w, 3)
  check(w.flightMode == "offline", "control: landed, and the link is gone", w.flightMode)
end

-- ---------------------------------------------------------------------------
-- How long the link has been up
-- ---------------------------------------------------------------------------

local function linkChecks()
  newWorld()
  linkUp = false
  local w = newWidget("user/none")
  passFor(w, 2)
  check(w.state.linkSeconds == nil, "link: nil before there is one", w.state.linkSeconds)
  linkUp = true
  passFor(w, 0.3)
  local began = now()
  check(w.state.linkSeconds == 0, "link: counts from 0", w.state.linkSeconds)
  passFor(w, 12)
  local s = w.state.linkSeconds
  check(math.type(s) == "integer" and math.abs(s - (now() - began)) <= 1.3, "link: whole seconds since it came up",
    tostring(s) .. " after " .. (now() - began))
  linkUp = false
  passFor(w, 0.3)
  check(w.state.linkSeconds == nil, "link: nil as soon as it is lost", w.state.linkSeconds)
  passFor(w, 0.7)
  linkUp = true
  passFor(w, 1.5)
  check(w.state.linkSeconds == 1, "link: a loss of one second starts it anew", w.state.linkSeconds)

  -- A loss another part of the suite saw between two passes of the dashboard, with the link back by the next one.
  settle(w, "user/none")
  passFor(w, 5)
  local before = w.state.linkSeconds or -1
  linkUp = false
  _G.rfsuite.require("tasks/msp/runtime.lua").tick()
  linkUp = true
  passFor(w, 1)
  check(before >= 5 and (w.state.linkSeconds or 9) <= 1, "link: a loss between two passes starts it anew",
    tostring(before) .. " then " .. tostring(w.state.linkSeconds))

  -- After a flight the telemetry read stops with the link; this goes on being right.
  settle(w, "user/none")
  flyAndLose(w)
  check(w.state.linkSeconds == nil, "link: nil on the page after the flight", w.state.linkSeconds)
end

-- ---------------------------------------------------------------------------
-- The transmitter's battery
-- ---------------------------------------------------------------------------

local function batteryChecks()
  newWorld()
  local w = newWidget("user/named")
  check(settle(w, "user/named"), "control: the theme that names it is shown", w._themeShown)
  passFor(w, 1)
  local tx = w.state.txBattery
  check(type(tx) == "table" and tx.volts == 7.4 and tx.percent == 44 and tx.low == false, "battery: volts, percent, not low",
    tx and string.format("%s %s %s", tx.volts, tx.percent, tostring(tx.low)))
  check(asked.name == 0, "battery: its name is not looked for among the sensors", asked.name)
  check(w.state.derived and w.state.derived.tx_battery == nil, "battery: no reading of that name in the snapshot")

  local reads = asked.volts
  passFor(w, 20)
  check(asked.volts - reads >= 3 and asked.volts - reads <= 5, "battery: read every five seconds", (asked.volts - reads) .. " in 20 s")

  volts = 6.9
  passFor(w, 6)
  check(w.state.txBattery and w.state.txBattery.low == true, "battery: low under the radio's own warning")
  settings = { battMin = 6.6, battMax = 8.4 }
  passFor(w, 6)
  check(w.state.txBattery and w.state.txBattery.low == false, "battery: false where the radio has no warning")
  volts = 0
  passFor(w, 6)
  check(w.state.txBattery == nil, "battery: nil where the read gives nothing")
  volts = 8.0
  passFor(w, 6)

  -- The telemetry read stops behind a flight without a link; the transmitter goes on running.
  flyAndLose(w)
  volts = 7.2
  passFor(w, 6)
  check(w.state.txBattery and w.state.txBattery.volts == 7.2, "battery: goes on being read on the page after the flight",
    w.state.txBattery and w.state.txBattery.volts)

  -- A theme that does not name it: nothing is read for it, and nothing is there.
  newWorld()
  w = newWidget("user/none")
  settle(w, "user/none")
  asked.volts, asked.settings, asked.esc = 0, 0, 0
  passFor(w, 20)
  check(w.state.txBattery == nil and asked.volts == 0 and asked.settings == 0, "battery: a theme that does not name it has none read",
    asked.volts .. " " .. asked.settings)
  check(asked.esc == 0, "speed controller: nor its two sensors", asked.esc)

  -- A view of the theme's own names it: read while the view is open.
  newWorld()
  w = newWidget("user/viewed")
  settle(w, "user/viewed")
  fullscreen = 0
  passFor(w, 3)
  check(w.state.txBattery == nil, "battery: nil while the view that names it is closed")
  _G.signsViewOpen = true
  passFor(w, 3)
  check(w._viewId == "tx" and w.state.txBattery ~= nil, "battery: read while the view is open", w._viewId)
  -- The pass that takes over the view's list, stopped right behind that.
  _G.signsViewOpen = false
  passFor(w, 3)
  _G.signsViewOpen = true
  local stopped = false
  for _ = 1, 20 do
    Stubs.tick()
    if not stopped then
      debug.sethook(function()
        if w._snapshotSources ~= nil then stopped = true debug.sethook() error("CPU limit", 0) end
      end, "", 1)
    end
    pcall(w.refresh, w, fullscreen, nil)
    debug.sethook()
  end
  check(stopped, "control: a pass was stopped behind the view's list")
  passFor(w, 3)
  check(w._viewId == "tx" and w.state.txBattery ~= nil, "battery: read although that pass was stopped", w._viewId)
  _G.signsViewOpen = false
  passFor(w, 3)
  check(w._viewId ~= "tx" and w.state.txBattery == nil, "battery: gone again when it is closed", w._viewId)
  -- Closed by the waiting screen, which comes with the lost link and draws no view.
  _G.signsViewOpen = true
  passFor(w, 3)
  check(w._viewId == "tx" and w.state.txBattery ~= nil, "control: the view is open again", w._viewId)
  linkUp = false
  passFor(w, 10)
  check(w.state.txBattery == nil, "battery: gone with a view that the waiting screen has closed")
  linkUp = true
  settle(w, "user/viewed")
  passFor(w, 3)
  check(w._viewId == "tx" and w.state.txBattery ~= nil, "battery: read again with the view behind the return", w._viewId)
  fullscreen = nil

  -- The theme's own quick menu is a view as well, and shows without having been opened.
  newWorld()
  w = newWidget("user/menued")
  settle(w, "user/menued")
  fullscreen = 0
  passFor(w, 3)
  check(w._viewId == "menu" and w.state.txBattery and w.state.txBattery.volts == 7.4, "battery: read for the theme's own menu", w._viewId)
  volts = 7.2
  passFor(w, 7)
  check(w.state.txBattery and w.state.txBattery.volts == 7.2, "battery: and goes on being read there", w.state.txBattery and w.state.txBattery.volts)
  fullscreen = nil

  -- A phase whose module names it and one whose module does not: each has its own from its first build on.
  newWorld()
  _G.signsSeen = {}
  put(USER .. "named/init.lua", 'return { name = "T", preflight = "widget.lua", armed = "other.lua", inflight = "widget.lua", postflight = "widget.lua" }')
  for file, sources in pairs({ ["widget.lua"] = '"tx_battery"', ["other.lua"] = "" }) do
    put(USER .. "named/" .. file, "return { sources = { " .. sources .. ' }, renderKey = function() return "' .. file .. '" end, build = function(_, state) '
      .. '_G.signsSeen["' .. file .. '"] = _G.signsSeen["' .. file .. '"] or tostring(state.txBattery and state.txBattery.volts) '
      .. 'return { { type = "label", x = 0, y = 0, text = "x" } } end }')
  end
  w = newWidget("user/named")
  settle(w, "user/named")
  Stubs.sensors["ARM"] = 1
  passFor(w, 4)
  check(_G.signsSeen["widget.lua"] == "7.4", "battery: there at the first build of a module that names it", _G.signsSeen["widget.lua"])
  check(_G.signsSeen["other.lua"] == "nil", "battery: gone at the first build of a phase that does not", _G.signsSeen["other.lua"])
  Stubs.sensors["ARM"] = 0

  -- A read the radio stops is made again on the next tick, not five seconds later.
  newWorld()
  w = newWidget("user/named")
  settle(w, "user/named")
  local Status = _G.rfsuite.require("lib/radio_status.lua")
  local plain, stops, at = Status.txBattery, 0, {}
  passFor(w, 5)
  Status.txBattery = function() stops = stops + 1 at[stops] = now() if stops == 1 then error("CPU limit", 0) end return plain() end
  volts = 6.8
  for _ = 1, 160 do Stubs.tick() pcall(w.refresh, w, nil, nil) if stops > 1 then break end end
  passFor(w, 0.3)
  check(stops > 1 and at[2] - at[1] < 3 and w.state.txBattery and w.state.txBattery.volts == 6.8, "battery: a stopped read is made again",
    stops .. " reads, " .. tostring(at[2] and at[2] - at[1]) .. " s apart")
  Status.txBattery = plain

  -- Another theme that does not name it.
  newWorld()
  w = newWidget("user/named")
  settle(w, "user/named")
  passFor(w, 1)
  check(w.state.txBattery ~= nil, "control: there before the change of theme")
  w.preferences.dashboard = { theme_preflight = "user/none", standby_intro_seen = true }
  w._themeReloadPending = true
  settle(w, "user/none")
  passFor(w, 1)
  check(w._themeShown == "user/none" and w.state.txBattery == nil, "battery: gone with the theme that named it", w._themeShown)
end

-- ---------------------------------------------------------------------------
-- The model's picture and the logo
-- ---------------------------------------------------------------------------

local function pictureChecks()
  newWorld()
  local Derived = _G.rfsuite.require("widgets/dashboard/derived.lua")
  local stat = _G.fstat
  local there = {}
  _G.fstat = function(path) if there[path] then return { attrib = 0, size = 1 } end return stat(path) end
  local function own(name)
    _G.rfsuite.session.modelName = name
    local state = {}
    Derived.build(state, {})
    return state.derived.model_image_own, state.derived.model_image
  end
  there["/IMAGES/Goblin.png"] = true
  local sign, path = own("Goblin")
  check(sign == true and path == "/IMAGES/Goblin.png", "picture: true for the model's own", tostring(sign) .. " " .. tostring(path))
  sign, path = own("Goblin")
  check(sign == true, "picture: the same when nothing changed", sign)
  sign, path = own("Other")
  check(sign == false and string.sub(path, -8) == "logo.png", "picture: false where the logo stands in for it", tostring(sign) .. " " .. tostring(path))
  sign = own("Other")
  check(sign == false, "picture: the same again", sign)

  local suite = _G.rfsuite.require("widgets/dashboard/theme_api.lua").of(USER .. "none/")
  check(type(suite.logo) == "function", "logo: handed over")
  if type(suite.logo) ~= "function" then return end
  local light, dark = suite.logo("light"), suite.logo("dark")
  check(light ~= dark, "logo: another one for each ground")
  for scheme, file in pairs({ light = light, dark = dark }) do
    local f = string.sub(file, 1, #CORE) == CORE and io.open(SRC .. string.sub(file, #CORE + 1), "rb")
    check(f, "logo: the file for " .. scheme .. " is in the suite", file)
    if f then f:close() end
  end
  check(path == dark, "logo: the one for a dark ground is the one model_image falls back to", path)
  check(suite.logo(nil) == light and suite.logo("blue") == light, "logo: anything else is the light one, the suite's standard")
end

-- ---------------------------------------------------------------------------
-- The speed controller: is the text a verdict of its own?
-- ---------------------------------------------------------------------------

-- The signatures of the firmware's list (esc_sensor.c), and which of them fill a status word.
local PROTOCOLS = {
  { 0xC8, "BLHeli32", false }, { 0x9B, "Hobbywing V4", false }, { 0x4B, "Kontronik", true }, { 0xD0, "OMP Hobby", true },
  { 0xDD, "ZTW", true }, { 0xA0, "APD", true }, { 0xFD, "Hobbywing V5", true }, { 0x53, "Scorpion", true }, { 0xA5, "OpenYGE", true },
  { 0xA6, "XDFly", true }, { 0x73, "FlyRotor", true }, { 0xC0, "Graupner", true }, { 0xC1, "BLHeli_S", false }, { 0xC2, "AM32", false },
  { 0xCC, "Castle", false },
}

local function escChecks()
  newWorld()
  local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
  local Sensors = _G.rfsuite.require("lib/sensors.lua")
  local signature, word
  local plain = Sensors.getValue
  Sensors.getValue = function(name)
    if name == "Esc#" then return signature elseif name == "EscF" then return word end
    return plain(name)
  end
  local state
  local function read(sig, w)
    signature, word = sig, w
    Stubs.tick()
    local out = {}
    for _, name in ipairs({ "esc_status", "esc_status_level", "esc_status_known", "esc_status_live", "esc_status_live_level", "esc_status_live_known" }) do
      out[name] = Utils.mapTelemetrySource(name, state)
    end
    return out
  end
  for _, p in ipairs(PROTOCOLS) do
    for _, w in ipairs({ 0, 2 }) do
      state = {}
      local r = read(p[1], w)
      check(r.esc_status_known == p[3] and r.esc_status_live_known == p[3], p[2] .. ", word " .. w .. ": known " .. tostring(p[3]),
        tostring(r.esc_status_known) .. " " .. tostring(r.esc_status_live_known) .. " " .. tostring(r.esc_status))
      if not p[3] then check(r.esc_status_level == 1, p[2] .. ": the level stays 1 beside it", r.esc_status_level) end
    end
    state = {}
    local r = read(p[1], nil)
    check(r.esc_status_known == false and r.esc_status_live_known == false, p[2] .. ", no word yet: not known", r.esc_status)
  end
  state = {}
  local r = read(0x11, 0)
  check(r.esc_status_known == false and r.esc_status_live_known == false and r.esc_status_level == 1, "an unknown controller: not known", r.esc_status)
  state = {}
  r = read(0xFF, 0)
  check(r.esc_status_known == true and r.esc_status_live_known == true and r.esc_status_level == 2, "a restart asked for: known", r.esc_status)
  for _, none in ipairs({ { nil, nil }, { 0, 0 } }) do
    state = {}
    r = read(none[1], none[2])
    check(r.esc_status_known == nil and r.esc_status_live_known == nil and r.esc_status == nil, "nothing answers: nil", tostring(r.esc_status_known))
  end

  -- The record: what is no verdict takes no place in it, and gives none away.
  state = {}
  local silent = read(0xC8, 0)
  local fine = read(0x53, 0)
  check(silent.esc_status_known == false and fine.esc_status_known == true and fine.esc_status ~= silent.esc_status,
    "record: an OK behind a NO STATUS takes its place", fine.esc_status)
  local fault = read(0x53, 4)
  local gone = read(0x53, nil)
  check(fault.esc_status_level == 3 and gone.esc_status == fault.esc_status and gone.esc_status_known == true and gone.esc_status_live_known == false,
    "record: a fault stands when the word stops, the live reading says it is no verdict", tostring(gone.esc_status) .. " " .. tostring(gone.esc_status_live_known))
  local cleared = read(0x53, 0)
  check(cleared.esc_status == fault.esc_status and cleared.esc_status_known == true and cleared.esc_status_live_known == true, "record: and behind an OK")
  Sensors.getValue = plain
end

-- ---------------------------------------------------------------------------
-- The theme checker (bin/themes/validate.lua): a theme is built with these facts and without them
-- ---------------------------------------------------------------------------

local function checkerChecks()
  local folder = os.tmpname()
  os.remove(folder)
  assert(os.execute("mkdir " .. folder))
  local function judge(sources, text, fullscreenKey, ahead)
    put(folder .. "/init.lua", 'return { name = "T", preflight = "widget.lua", inflight = "widget.lua", postflight = "widget.lua", '
      .. (fullscreenKey or 'fullscreen = "theme", ') .. "}")
    put(folder .. "/widget.lua", "local suite = ...\nlocal kept, first\nreturn { " .. (ahead or "") .. " sources = { " .. sources .. " }, build = function(zone, state, ctx) return { { type = \"label\", x = 0, y = 0, "
      .. "text = function() return " .. text .. " end } } end }")
    return os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true
  end
  local careful = '(state.txBattery and state.txBattery.volts or "--") .. (state.linkSeconds or "--") .. tostring(state.derived.esc_status_known) .. suite.logo("light")'
  check(judge('"tx_battery", "esc_status_known"', careful), "checker: a theme that asks before it reads is green")
  check(not judge('"tx_battery"', "state.txBattery.volts"), "checker: one that takes the transmitter's battery for granted is red")
  check(not judge("", "state.linkSeconds + 1"), "checker: one that takes the link for granted is red")
  check(not judge("", 'state.txBattery and "" or error("nothing")'), "checker: one that does not name tx_battery gets none")
  check(judge('"esc_status"', 'state.derived.esc_status and tostring(state.derived.esc_status_level > 1) or ""'), "checker: a status brings its level")
  check(not judge('"tx_battery"', "state.txBattery.volts", ""), "checker: the same for a theme that does not take full screen")
  check(not judge("", 'state.flightMode == "inflight" and state.linkSeconds + 1 or ""'), "checker: and in a phase that shares its module")
  check(judge("", '(state.flightMode ~= "armed" or state.themePhase == "preflight") and "" or error("phase")'), "checker: a phase without a module is told whose is drawn")
  -- What a module keeps belongs to one dashboard, which asks for the key before it builds.
  local keeps = "renderKey = function(_, state) first = first or state kept = state == first and { a = 1 } or nil return 1 end,"
  check(judge("", "kept.a", nil, keeps), "checker: a theme that works its values out for the key is green")
  check(not judge("", '""', nil, "renderKey = function(_, state) return state.linkSeconds + 1 end,"), "checker: a key that takes the link for granted is red")
  check(judge("", '#state.eventLog .. tostring(state.alerts.lq.warn + 0)'), "checker: what is always there is there")
  put(folder .. "/widget.lua", "local ready\nreturn { sources = function() ready = true return {} end, build = function() assert(ready) return {} end }")
  check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true,
    "checker: a module is asked for its sources before it is built")
  check(not judge('"tx_battery"', 'state.linkSeconds and state.txBattery.volts or "--"'), "checker: one fact missing beside the others is red")
  put(folder .. "/widget.lua", "local unit\nreturn { renderKey = function(_, state) unit = state.units.temperature return unit end, "
    .. "build = function() return { { type = \"label\", x = 0, y = 0, text = unit .. \"x\" } } end }")
  check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true,
    "checker: the check of the presses asks for the key first, too")
  put(folder .. "/view.lua", "local unit\nreturn { renderKey = function(_, state) unit = state.units.temperature return unit end, "
    .. "build = function(children) children[1] = { type = \"label\", x = 0, y = 0, text = unit .. \"x\" } end }")
  put(folder .. "/init.lua", 'return { name = "T", preflight = "widget.lua", views = { { id = "v", module = "view.lua", where = "zone", openWhen = function() return true end } } }')
  check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true,
    "checker: and the check of a view in the zone")
  -- A page that only counts from another time while the link is away does not show the loss; one that says so does.
  for text, right in pairs({ ['state.rfConnected and state.linkLostSeconds and "LOST" or "LIVE " .. (state.linkSeconds or 0)'] = false,
      ['state.linkLostSeconds and "LOST" or "LIVE " .. (state.linkSeconds or 0)'] = true,
      ['(state.linkLostSeconds or not state.rfConnected) and "LOST" or "LIVE"'] = true }) do
    check(judge("", text, "linkLost = true, ") == right, "checker: linkLost, " .. text .. ": " .. (right and "green" or "red"))
  end
  -- The page that shows the loss does so on a radio that lacks one of the facts as well.
  check(not judge('"tx_battery"', 'state.txBattery and state.linkLostSeconds and "LOST" or "LIVE"', "linkLost = true, "),
    "checker: linkLost, shown only where the transmitter's battery is known, is red")
  -- With all of the facts missing it shows the loss, with the battery alone missing it does not.
  check(not judge('"tx_battery"', '(state.txBattery or not state.derived.model_image_own) and state.linkLostSeconds and "LOST" or "LIVE"', "linkLost = true, "),
    "checker: linkLost, not shown where the transmitter's battery alone is missing, is red")
  check(judge('"tx_battery"', '(state.linkLostSeconds and "LOST " or "LIVE ") .. (state.txBattery and "tx" or "--")', "linkLost = true, "),
    "checker: linkLost, shown beside the transmitter's battery, is green")
  -- `active` and `file` are asked by the radio, as `text` is.
  local function node(fields, keys)
    put(folder .. "/init.lua", 'return { name = "T", preflight = "widget.lua", inflight = "widget.lua", postflight = "widget.lua", ' .. (keys or "") .. "}")
    put(folder .. "/widget.lua", 'return { sources = { "tx_battery" }, build = function(zone, state) return { { x = 0, y = 0, w = 60, h = 60, ' .. fields .. " } } end }")
    return os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true
  end
  local button = 'type = "button", text = "x", press = function() end, active = function() return '
  check(not node(button .. "state.txBattery.volts > 7 end"), "checker: `active` is asked without the facts, too")
  check(node(button .. "state.txBattery ~= nil end"), "checker: an `active` that asks before it reads is green")
  check(node('type = "image", file = function() return state.linkLostSeconds and "/IMAGES/lost.png" or "/IMAGES/here.png" end', "linkLost = true, "),
    "checker: linkLost, shown by another picture, is green")
  check(not node('type = "image", file = function() return "/IMAGES/here.png" end', "linkLost = true, "), "checker: linkLost, the same picture, is red")
  -- What a phase names is there for a view in that phase, and not in another.
  put(folder .. "/widget.lua", "return { build = function() return {} end }")
  put(folder .. "/flight.lua", "return { sources = { \"tx_battery\" }, build = function() return {} end }")
  put(folder .. "/init.lua", 'return { name = "T", preflight = "widget.lua", inflight = "flight.lua", postflight = "widget.lua", views = { { id = "v", module = "view.lua" } } }')
  for text, right in pairs({ ['state.flightMode == "preflight" and state.txBattery and error("not here") or ""'] = true,
      ['state.flightMode == "inflight" and state.txBattery and error("here") or ""'] = false }) do
    put(folder .. "/view.lua", "return { build = function(children, _, state) children[1] = { type = \"label\", x = 0, y = 0, text = function() return " .. text .. " end } end }")
    check((os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true) == right,
      "checker: a view beside the phase on screen, " .. (right and "green" or "red"))
  end
  -- A view that alone names the battery stands on screen before it is asked what it names.
  put(folder .. "/flight.lua", "return { sources = { \"model_name\" }, build = function(_, state) return { { type = \"label\", x = 0, y = 0, "
    .. "text = function() return string.upper(state.derived.model_name) end } } end }")
  put(folder .. "/view.lua", "return { build = function() end }")
  check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") == true,
    "checker: a name the suite always has a value for is there where it is listed, too")
  put(folder .. "/view.lua", "local requested\nreturn { sources = function() requested = true return { \"tx_battery\" } end, build = function(children, _, state) "
    .. "children[1] = { type = \"label\", x = 0, y = 0, text = function() return requested and \"--\" or state.txBattery.volts end } end }")
  check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") ~= true,
    "checker: a view is asked as it is first opened")
  -- A branch behind what the phase names is asked as well.
  put(folder .. "/widget.lua", "return { sources = { \"tx_battery\" }, build = function() return {} end }")
  put(folder .. "/view.lua", "return { build = function(children, _, state) children[1] = { type = \"label\", x = 0, y = 0, "
    .. "text = function() return state.txBattery and state.nothing.there or \"\" end } end }")
  for _, where in ipairs({ "zone", "fullscreen" }) do
    put(folder .. "/init.lua", 'return { name = "T", preflight = "widget.lua", views = { { id = "v", module = "view.lua", where = "' .. where
      .. '", openWhen = function() return true end } } }')
    check(os.execute((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder .. " > " .. folder .. "/out") ~= true,
      "checker: a view, " .. where .. ", is asked beside what the phase names")
  end
  put(folder .. "/init.lua", 'return { name = "T", preflight = "widget.lua", views = { { id = "v", module = "view.lua", where = "zone", openWhen = "always" } } }')
  put(folder .. "/view.lua", "return { renderKey = function(_, state) return state.linkSeconds + 1 end, build = function() end }")
  local pipe = assert(io.popen((arg[-1] or "lua5.3") .. " bin/themes/validate.lua " .. folder))
  local told = pipe:read("a")
  pipe:close()
  check(string.find(told, "in the zone [inflight], without everything: the module raised", 1, true) ~= nil, "checker: a view's key is asked for", told)
  os.execute("rm -r " .. folder)
end

local GROUPS = { link = linkChecks, battery = batteryChecks, picture = pictureChecks, esc = escChecks }

if selfTest then
  local RUNTIME, COMMON = "widgets/dashboard/runtime.lua", "widgets/dashboard/objects/common.lua"
  local DERIVED, API, ESC = "widgets/dashboard/derived.lua", "widgets/dashboard/theme_api.lua", "lib/esc_status.lua"
  local MUTATIONS = {
    { "link", "the time kept through a loss", RUNTIME, "local state, upAt = self.state, connected and runtimeState.linkUpAt", "local state, upAt = self.state, runtimeState.linkUpAt or self.upBefore\n  self.upBefore = upAt" },
    { "link", "the time counted by the dashboard itself", RUNTIME, "local state, upAt = self.state, connected and runtimeState.linkUpAt",
      "if not connected then self.upBefore = nil elseif not self.upBefore then self.upBefore = now end\n  local state, upAt = self.state, self.upBefore" },
    { "link", "parts of a second handed on", RUNTIME, "(now - upAt) // 1 | 0", "(now - upAt)" },
    { "battery", "read on every tick", RUNTIME, "now - self._txBatteryAt < TX_BATTERY_SECONDS", "false" },
    { "battery", "read once for good", RUNTIME, "now - self._txBatteryAt < TX_BATTERY_SECONDS", "true" },
    { "battery", "read for every theme", RUNTIME, "if not (self._txBatteryNamed or", "if not (true or" },
    { "battery", "read with the telemetry", RUNTIME, "if self._txBatteryOn then utils.readTxBattery(self, now) end", "if self._txBatteryOn and not isPostflightOffline then utils.readTxBattery(self, now) end" },
    { "battery", "a view that names it not asked", RUNTIME, "txBattery = txBattery, inWidget", "txBattery = false, inWidget" },
    { "battery", "read on behind the view that named it", RUNTIME, "and view.list == self._snapshotSources", "" },
    { "battery", "read on behind a view that the waiting screen closed", RUNTIME, "      self._snapshotSources = nil\n", "" },
    { "battery", "a phase left with the battery of the one before", RUNTIME, "    utils.readTxBattery(self, nowSeconds())\n  end\n\n  local function reloadActiveTheme", "  end\n\n  local function reloadActiveTheme" },
    { "battery", "a stopped read taken for done", RUNTIME, "  local RadioStatus = requireModule(\"lib/radio_status.lua\")\n  local volts", "  self._txBatteryAt = now\n  local RadioStatus = requireModule(\"lib/radio_status.lua\")\n  local volts" },
    { "battery", "the view's list taken over first", RUNTIME, "      self._txBatteryOn = true\n      self._snapshotSources = viewSources\n", "      self._snapshotSources = viewSources\n" },
    { "battery", "the last figure left standing", RUNTIME, "self._txBatteryAt, state.txBattery = nil, nil", "self._txBatteryAt = nil" },
    { "battery", "its name taken for a sensor's", RUNTIME, "            self._txBatteryNamed, self._txBatteryOn = true, true\n          elseif", "            self._txBatteryNamed, self._txBatteryOn = true, true\n          end\n          if" },
    { "picture", "the sign always true", DERIVED, "caption, file ~= nil", "caption, true" },
    { "picture", "the sign lost when nothing changed", DERIVED, "return imageFile, imageCaption, imageOwn end", "return imageFile, imageCaption end" },
    { "picture", "one logo for both grounds", API, 'color_schemes.lua").logo(scheme)', 'color_schemes.lua").logo("dark")' },
    { "esc", "no status taken for a verdict", ESC, "text = TEXT.no_status, level = INF, known = false", "text = TEXT.no_status, level = INF, known = true" },
    { "esc", "an unknown controller taken for a verdict", ESC, "text = TEXT.unknown, level = INF, known = false", "text = TEXT.unknown, level = INF, known = true" },
    { "esc", "no status put on file", COMMON, "elseif not known then", "elseif decoded.word == nil then" },
    { "esc", "the record's sign taken from the live reading", COMMON, "cache.latchLevel, true\n", "cache.latchLevel, known\n" },
    { "esc", "the live sign taken from the record", COMMON, "liveKnown = decoded.known", "liveKnown = known" },
  }
  quiet = true
  for _, group in pairs(GROUPS) do group() end
  assert(failures == 0, "the unchanged code fails already")
  local missed = 0
  for _, m in ipairs(MUTATIONS) do
    failures, mutation, fullscreen = 0, { m[3], m[4], m[5] }, nil
    local ok = pcall(GROUPS[m[1]])
    local caught = failures > 0 and mutation.applied == true
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. m[2] .. (mutation.applied and "" or " (not applied)") .. (ok and "" or " (raised)"))
  end
  Stubs.releaseCard()
  print(string.format("theme signs self-test: %d changes, %d missed", #MUTATIONS, missed))
  os.exit(missed == 0 and 0 or 1)
end

linkChecks()
batteryChecks()
pictureChecks()
escChecks()
checkerChecks()
Stubs.releaseCard()
print(string.format("theme signs: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
