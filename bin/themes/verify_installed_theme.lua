-- A theme of the themes repository that is installed under a shipped theme's name stands in that one's place
-- (widgets/dashboard/theme_api.lua, `installed`), through the real dashboard and the real settings library on a card in
-- memory. Run from the repository root:
--
--   lua5.3 bin/themes/verify_installed_theme.lua [--verbose | --self-test]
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

local API_DIR = SRC .. "tasks/msp/api"
local apiFiles = {}
do
  local pipe = assert(io.popen("ls -1 " .. API_DIR))
  for name in pipe:lines() do if string.match(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
  table.sort(apiFiles)
end

-- The one change of a self-test run: { file, from, to, applied }, taken wherever that file is loaded.
local mutation, asked, plainOpen = nil, {}, nil

-- `mark`: the updater's record beside the theme; `files`: the theme's own, by their names.
local function newWorld(mark, files)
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
      local f = assert(io.open(SRC .. mutation[1], "rb"))
      local text = string.gsub(f:read("a"), "\r\n", "\n")
      f:close()
      local first, last = string.find(text, mutation[2], 1, true)
      assert(first and not string.find(text, mutation[2], last + 1, true), "anchor not found exactly once: " .. mutation[2])
      mutation.applied = true
      return assert(load(string.sub(text, 1, first - 1) .. mutation[3] .. string.sub(text, last + 1), "@" .. path))
    end
    return plainLoad(path, mode)
  end
  -- The questions to the card whether a file of the user folder is there are written down.
  asked = {}
  plainOpen = plainOpen or io.open
  io.open = function(path, mode)
    if mode == "r" and string.sub(path, 1, #USER) == USER and string.find(path, "/in[a-z]+%.[a-z]+$") then asked[#asked + 1] = path end
    -- The shipped files stand in this repository.
    if string.sub(path, 1, #CORE) == CORE then path = SRC .. string.sub(path, #CORE + 1) end
    return plainOpen(path, mode)
  end
  for name, text in pairs(files or {}) do
    _G.mkdir(USER .. string.match(name, "^[^/]+"))
    put(USER .. name, text)
  end
  if mark then put(USER .. "urban/installed.json", "{}") end
end

local SCENE = 'return { build = function(_, state) return { { type = "label", x = 0, y = 0, text = "INSTALLED %s " .. tostring(state.themeConfig.scheme) } } end }'
local INSTALLED = {
  ["urban/init.lua"] = 'return { name = "Urban", contract = 1, preflight = "ground.lua", inflight = "flight.lua", postflight = "ground.lua", configure = "configure.lua" }',
  ["urban/ground.lua"] = "local suite = ...\n_G.handed = suite and suite.path\n" .. string.format(SCENE, "ground"),
  ["urban/flight.lua"] = string.format(SCENE, "flight"),
  ["urban/configure.lua"] = "return function() return { build = function() end } end",
  -- A theme of the pilot's own beside it.
  ["urban2/init.lua"] = 'return { name = "Mine", preflight = "a.lua" }',
  ["urban2/a.lua"] = 'return { build = function() return { { type = "label", x = 0, y = 0, text = "MINE" } } end }',
}
local function with(changes)
  local files = {}
  for name, text in pairs(INSTALLED) do files[name] = text end
  for name, text in pairs(changes) do files[name] = text or nil end
  return files
end

local GROUND = { ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
  ["1RSS"] = -42, ["PID#"] = 1, ["RTE#"] = 1, ["Tesc"] = 41, ["Vbec"] = 8.1, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }
local function texts()
  local out = {}
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      if node.text ~= nil then out[#out + 1] = tostring(type(node.text) == "function" and node.text() or node.text) end
      if type(node.children) == "table" then walk(node.children) end
    end
  end
  for _, tree in ipairs(Stubs.lvgl.trees) do walk(tree) end
  return table.concat(out, "\n")
end
local function shows(text) return string.find(texts(), text, 1, true) ~= nil end
local function newWidget(dashboard)
  for k, v in pairs(GROUND) do Stubs.sensors[k] = v end
  _G.rfsuite.require("tasks/msp/runtime.lua").isFblConnected = function() return true end
  -- A copy of the dashboard's file for each widget, as src/widgets/rfsuite/app.lua runs it.
  local w = assert(loadScript(CORE .. "widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  w.preferences = w.preferences or {}
  dashboard.standby_intro_seen = true
  w.preferences.dashboard = dashboard
  return w
end
local function pass(w, times, event)
  for _ = 1, times or 1 do
    Stubs.tick()
    Stubs.sensors["Curr"] = 3 + _G.getTime() % 7 / 10
    w.refresh(w, event, nil)
  end
end
local function settle(w, phase)
  for i = 1, selfTest and 300 or 1200 do
    pass(w)
    if i > 50 and w.connectionReady == true and w._job == nil and w.built and w.flightMode == phase and w.theme then return true end
  end
  return false
end
local function fly() Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 1, 4, 40, 1800 end

local URBAN = { theme_preflight = "system/urban", cfg_system_urban_scheme = "mine" }
local function chosen(more)
  local out = {}
  for k, v in pairs(URBAN) do out[k] = v end
  for k, v in pairs(more or {}) do out[k] = v end
  return out
end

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

local function dashboardChecks()
  newWorld(true, INSTALLED)
  local w = newWidget(chosen())
  check(settle(w, "preflight") and shows("INSTALLED ground"), "the shipped theme's choice draws the installed one", texts())
  check(shows("INSTALLED ground mine"), "with the settings made for the shipped one", texts())
  check(_G.handed == "system/urban", "and it is told the path the settings know", _G.handed)
  local before = #asked
  fly()
  check(settle(w, "inflight") and shows("INSTALLED flight"), "in flight as well", texts())
  check(#asked == before, "the card is not asked in flight", #asked - before)

  -- Chosen while the installed one was an entry of its own: it is the one entry now, with the settings of that.
  newWorld(true, INSTALLED)
  w = newWidget({ theme_preflight = "user/urban", cfg_user_urban_scheme = "old", cfg_system_urban_scheme = "mine" })
  check(settle(w, "preflight") and w.themePath == "user/urban" and shows("INSTALLED ground mine"), "chosen as its own entry before: the one entry", w.themePath)
  before = #asked
  fly()
  check(settle(w, "inflight") and shows("INSTALLED flight") and #asked == before, "and the card is not asked in flight for it", #asked - before)

  -- The theme for the flight alone is asked for on the ground.
  newWorld(true, INSTALLED)
  w = newWidget(chosen({ theme_preflight = "system/default", theme_per_phase = true, theme_inflight = "system/urban" }))
  settle(w, "preflight")
  before = #asked
  fly()
  local ground = 0
  for i = 1, before do if string.find(asked[i], "/urban/", 1, true) then ground = ground + 1 end end
  check(settle(w, "inflight") and shows("INSTALLED flight") and ground == 2 and #asked == before, "one for the flight alone, asked for on the ground",
    ground .. " " .. before .. " " .. #asked)
  -- The same for one that is chosen by a saved setting, with the theme on the ground as it was, and for a model's own.
  for label, own in pairs({ ["the radio's"] = false, ["a model's"] = true }) do
    newWorld(true, INSTALLED)
    w = newWidget({ theme_preflight = "user/urban2", theme_per_phase = true })
    settle(w, "preflight")
    if own then
      w.modelPreferences = { dashboard = { overrides = true, model_theme_inflight = "system/urban" } }
      _G.rfsuite.session.modelPreferences = w.modelPreferences
    end
    w.preferences.dashboard = { theme_preflight = "user/urban2", theme_per_phase = true, theme_inflight = not own and "system/urban" or nil, standby_intro_seen = true }
    w.theme, w.themePath = nil, nil
    settle(w, "preflight")
    before = #asked
    fly()
    check(settle(w, "inflight") and shows("INSTALLED flight") and #asked == before, label .. " theme for the flight, chosen later: the card is not asked in flight",
      #asked - before .. " " .. tostring(w._themeShown))
  end

  -- Two dashboards: the one whose theme fails gives the place back for both.
  newWorld(true, with({ ["urban/flight.lua"] = "local suite = ... suite.load('helper.lua') " .. 'if _G.broken then error("no such thing", 0) end ' .. string.format(SCENE, "flight"),
    ["urban/helper.lua"] = "return { a = 1 }" }))
  local first = newWidget(chosen())
  settle(first, "preflight")
  local second = newWidget(chosen())
  settle(second, "preflight")
  check(first.themePath == "user/urban" and second.themePath == "user/urban", "control: both show the installed one")
  _G.broken = true
  fly()
  settle(first, "inflight")
  _G.broken = nil
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 0, 0, 0, 0
  settle(second, "preflight")
  pass(second, 60)
  local kept = 0
  for path in pairs(_G.rfsuite.modules) do if string.sub(path, 1, #USER) == USER then kept = kept + 1 end end
  check(first.themePath == "system/urban" and second.themePath == "system/urban" and second._themeShown == "system/urban" and kept == 0,
    "one dashboard's theme that fails is given up on the other as well", tostring(second.themePath) .. " " .. kept)

  -- A view of the installed theme in the small widget goes with it, on the dashboard whose theme failed and on the other.
  newWorld(true, with({
    ["urban/init.lua"] = 'return { name = "Urban", preflight = "ground.lua", inflight = "flight.lua", views = { { id = "v", module = "view.lua", where = "zone", openWhen = function() return true end } } }',
    ["urban/view.lua"] = 'return { build = function(children) children[#children + 1] = { type = "label", x = 0, y = 0, text = "INSTALLED view" } end }',
    ["urban/flight.lua"] = 'if _G.broken then error("no such thing", 0) end ' .. string.format(SCENE, "flight") }))
  first = newWidget(chosen())
  settle(first, "preflight")
  local viewed = shows("INSTALLED view")
  second = newWidget(chosen())
  settle(second, "preflight")
  check(viewed and first._zoneViews ~= nil and second._zoneViews ~= nil, "control: the view shows", texts())
  _G.broken = true
  fly()
  settle(first, "inflight")
  _G.broken = nil
  local firstText = texts()
  settle(second, "inflight")
  pass(second, 60)
  -- The shipped one has a view of its own there.
  local function id(widget) return widget._zoneViews and widget._zoneViews[1].id end
  check(first.themePath == "system/urban" and not string.find(firstText, "INSTALLED", 1, true) and id(first) == "urban_link", "its view in the widget goes with it", firstText)
  check(second.themePath == "system/urban" and not shows("INSTALLED") and id(second) == "urban_link", "and on the other dashboard", texts())

  -- The same where the shipped theme has no views in the widget and is one of boxes.
  local views = with({
    ["default/init.lua"] = 'return { name = "Default", preflight = "ground.lua", inflight = "flight.lua", views = { { id = "v", module = "view.lua", where = "zone", openWhen = function() return true end } } }',
    ["default/view.lua"] = 'return { build = function(children) children[#children + 1] = { type = "label", x = 0, y = 0, text = "INSTALLED view" } end }',
    ["default/ground.lua"] = string.format(SCENE, "ground"), ["default/flight.lua"] = 'error("no such thing", 0)', ["default/installed.json"] = "{}" })
  newWorld(true, views)
  w = newWidget({ theme_preflight = "system/default" })
  viewed = settle(w, "preflight") and shows("INSTALLED view") and w._zoneViews ~= nil
  fly()
  settle(w, "inflight")
  pass(w, 60)
  check(viewed and w.themePath == "system/default" and w._zoneViews == nil and w._zoneView == nil and not shows("INSTALLED"), "a view in the widget goes also where the shipped theme has none",
    tostring(viewed) .. " " .. tostring(w._zoneViews))

  -- What the installed theme has made goes with the place given back as it goes with any change of theme: each of its files notes
  -- its tables and a function in a weak list, and no more of them are left than where the same theme, a pilot's own, is changed
  -- for the shipped one by a setting. In the widget, in full screen and off the screen, with full screen opened once before.
  local function left(name, surface, own)
    local NOTE = 'local suite = ... local H = suite.load("helper.lua") _G.alive[H] = "helper" '
    local BUILD = 'build = function(%s) if ctx and ctx.keys then local key = function() return H end _G.alive[key] = "key" ctx.keys.sys = key end '
    newWorld(not own, { [name .. "/installed.json"] = not own and "{}" or nil,
      [name .. "/init.lua"] = 'local open = function() return _G.opened == true end _G.alive[open] = "openWhen" return { name = "X", fullscreen = "theme", preflight = "ground.lua", inflight = "flight.lua", ' ..
        'views = { { id = "f", module = "view.lua", where = "fullscreen", openWhen = open }, { id = "z", module = "view.lua", where = "zone", openWhen = function() return true end } } }',
      [name .. "/helper.lua"] = "return { a = 1 }",
      [name .. "/ground.lua"] = NOTE .. "local M = { " .. string.format(BUILD, "zone, state, ctx") .. 'return { { type = "label", x = 0, y = 0, text = "INSTALLED ground" } } end } _G.alive[M] = "screen" return M',
      [name .. "/view.lua"] = NOTE .. 'local M = { sources = { "Vbat" }, ' .. string.format(BUILD, "children, zone, state, ctx") .. 'children[#children + 1] = { type = "label", x = 0, y = 0, text = "INSTALLED view" } end } _G.alive[M] = "view" return M',
      [name .. "/flight.lua"] = NOTE .. 'error("no such thing", 0)' })
    _G.alive = setmetatable({}, { __mode = "k" })
    w = newWidget({ theme_preflight = (own and "user/" or "system/") .. name })
    settle(w, "preflight")
    _G.opened = true
    pass(w, 60, 0)
    _G.opened = nil
    pass(w, 60, 0)
    local function on(times)
      for _ = 1, times do
        if surface == "off the screen" then
          Stubs.tick()
          Stubs.sensors["Curr"] = 3 + _G.getTime() % 7 / 10
          w.background(w)
        else pass(w, 1, surface == "in full screen" and 0 or nil) end
      end
    end
    local function living()
      collectgarbage() collectgarbage()
      local out = {}
      for _, what in pairs(_G.alive) do out[#out + 1] = what end
      table.sort(out)
      return out
    end
    on(200)
    local before = living()
    if own then
      w.preferences.dashboard = { theme_preflight = "system/" .. name, standby_intro_seen = true }
      w.theme, w.themePath = nil, nil
      on(200)
    end
    fly()
    on(600)
    local modules = 0
    for path in pairs(_G.rfsuite.modules) do if string.sub(path, 1, #USER) == USER then modules = modules + 1 end end
    return living(), before, w._themeShown, modules
  end
  for _, name in ipairs({ "urban", "default" }) do
    for _, surface in ipairs({ "in the widget", "in full screen", "off the screen" }) do
      local changed = left(name, surface, true)
      local given, before, shown, modules = left(name, surface, false)
      check(#before == 6 and shown == "system/" .. name and #given <= #changed and modules == 0, "no more of the installed " .. name .. " is left than of any theme, " .. surface,
        #before .. " before, " .. table.concat(given, " ") .. " / " .. table.concat(changed, " ") .. " / modules " .. modules)
    end
  end
  _G.alive = nil

  -- An init.lua that fails or is stopped: no other file of the theme is run.
  for label, raised in pairs({ ["fails"] = "no such thing", ["is stopped"] = "CPU limit" }) do
    newWorld(true, with({ ["urban/init.lua"] = 'error("' .. raised .. '", 0)', ["urban/widget.lua"] = "_G.ranWidget = true\n" .. string.format(SCENE, "widget") }))
    _G.rfsuite.isCpuLimitError = function(err) return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil end
    _G.ranWidget = nil
    w = newWidget(chosen())
    check(settle(w, "preflight") and _G.ranWidget == nil and w._themeShown == "system/urban" and not shows("INSTALLED"),
      "an init.lua that " .. label .. ": the shipped one, and no other file is run", tostring(_G.ranWidget) .. " " .. tostring(w._themeShown))
  end

  -- A file that is stopped is asked for again, three times in all and each time in a call of its own, before the place goes back.
  -- Its init.lua is not, as full screen reads that as well.
  for file, tries in pairs({ ["ground.lua"] = { [2] = true, [3] = false }, ["init.lua"] = { [1] = false } }) do
    for stops, stays in pairs(tries) do
      newWorld(true, with({ ["urban/" .. file] = "_G.ran = _G.ran + 1 if _G.ran <= " .. stops .. ' then error("CPU limit", 0) end ' .. INSTALLED["urban/" .. file] }))
      _G.rfsuite.isCpuLimitError = function(err) return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil end
      _G.ran = 0
      w = newWidget(chosen())
      local most = 0
      for _ = 1, 400 do
        local before = _G.ran
        pass(w)
        most = math.max(most, _G.ran - before)
      end
      settle(w, "preflight")
      check(shows("INSTALLED ground") == stays and w._themeShown == (stays and "user/urban" or "system/urban") and most == 1 and (stays or _G.ran == stops),
        file .. " stopped " .. stops .. " times: " .. (stays and "the installed one stands" or "the shipped one"), most .. " " .. _G.ran .. " " .. tostring(w._themeShown))
    end
  end

  -- A stop while the card is asked for the flight's theme, chosen by a saved setting: the next call asks.
  newWorld(true, INSTALLED)
  _G.rfsuite.isCpuLimitError = function(err) return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil end
  w = newWidget({ theme_preflight = "user/urban2", theme_per_phase = true })
  settle(w, "preflight")
  w.preferences.dashboard = { theme_preflight = "user/urban2", theme_per_phase = true, theme_inflight = "system/urban", standby_intro_seen = true }
  w.theme, w.themePath = nil, nil
  local Api = _G.rfsuite.require("widgets/dashboard/theme_api.lua")
  local files, cut, again = Api.files, 0, 0
  Api.files = function(path)
    if path == "system/urban" and cut == 0 then cut = 1 error("CPU limit", 0) end
    if path == "system/urban" then again = again + 1 end
    return files(path)
  end
  for _ = 1, 400 do pcall(pass, w) end
  before = #asked
  fly()
  check(again > 0, "a stop while the card is asked: the next call asks again", again)
  check(cut == 1 and settle(w, "inflight") and shows("INSTALLED flight") and #asked == before, "a stop while the card is asked leaves nothing for the flight", #asked - before)

  -- The place given back, stopped at each instruction: chosen by the installed one's own name the theme still goes by the shipped
  -- one's, so it can be given up again, and doing so completes it for both names.
  do
    local wrong, stops = nil, 0
    for at = 1, 200 do
      newWorld(true, INSTALLED)
      local Api, through = _G.rfsuite.require("widgets/dashboard/theme_api.lua"), false
      Api.files("system/urban")
      pcall(function()
        local n = 0
        debug.sethook(function() n = n + 1 if n == at then debug.sethook() error("CPU limit", 0) end end, "", 1)
        Api.giveUp("user/urban")
        through = true
        debug.sethook()
      end)
      debug.sethook()
      if through then break end
      stops = stops + 1
      if Api.canonical("user/urban") ~= "system/urban" then wrong = wrong or at end
      Api.giveUp("user/urban")
      if Api.files("user/urban") ~= "system/urban" or Api.files("system/urban") ~= "system/urban" then wrong = wrong or at .. ", again" end
    end
    check(stops > 10 and stops < 199, "control: the giving back is stopped at its instructions", stops)
    check(wrong == nil, "stopped anywhere, the place can still be given back", wrong)
  end

  -- What came out of the user folder is run as such: a stop is not answered with a second run in the same call. Where the other
  -- dashboard has given the place back between the two halves of the load, it is not run at all.
  for _, given in ipairs({ false, true }) do
  newWorld(true, with({ ["urban/ground.lua"] = 'return { boxes = function() _G.ran = (_G.ran or 0) + 1 if _G.stopping then error("CPU limit", 0) end return {} end }' }))
  _G.rfsuite.isCpuLimitError = function(err) return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil end
  w = newWidget(chosen())
  for _ = 1, 1200 do pass(w) if w._themeSourcesPending then break end end
  check(w._themeSourcesPending ~= nil, "control: the second half of the load waits")
  if given then _G.rfsuite.require("widgets/dashboard/theme_api.lua").giveUp("user/urban") end
  local most = 0
  _G.stopping = true
  for _ = 1, 10 do _G.ran = 0 pcall(pass, w) most = math.max(most, _G.ran) end
  _G.stopping = nil
  check(most == (given and 0 or 1), "a stopped file of the user folder is not run again in the same call" .. (given and ", nor behind the place given back" or ""), most)
  end

  -- What stands on the screen while the place goes back: the scene of before, until the shipped one is drawn. Never Default, and
  -- never nothing. In the widget and in full screen.
  for label, event in pairs({ ["in the widget"] = false, ["in full screen"] = 0 }) do
    newWorld(true, with({ ["urban/init.lua"] = '_G.manifest = (_G.manifest or 0) + 1 ' .. string.gsub(INSTALLED["urban/init.lua"], "preflight", 'fullscreen = "theme", preflight'),
      ["urban/flight.lua"] = 'error("no such thing", 0)' }))
    w = newWidget(chosen())
    settle(w, "preflight")
    pass(w, 200, event or nil)
    local before = texts()
    fly()
    local others, failed, most, frames, again = 0, false, 0, 0, 0
    for _ = 1, 600 do
      _G.manifest = 0
      local gone = failed
      pass(w, 1, event or nil)
      most = math.max(most, _G.manifest)
      if gone and _G.manifest > 0 then again = again + 1 end
      failed = failed or w._themeShown ~= "user/urban"
      local now = texts()
      if now == before and failed then frames = frames + 1 end
      if string.find(now, "INSTALLED ground", 1, true) == nil and w._themeShown ~= "system/urban" or now == "" then others = others + 1 end
    end
    check(string.find(before, "INSTALLED ground", 1, true) ~= nil and w._themeShown == "system/urban" and not shows("INSTALLED") and others == 0 and frames > 0,
      "the scene of before stands until the shipped one is drawn, " .. label, others .. " of 600, " .. frames .. " with the one of before, " .. tostring(w._themeShown))
    check(most == 1 and again == 0, "its init.lua is read once in a call, and not again behind the place given back, " .. label, most .. " " .. again)
  end

  -- A pilot's own copy keeps its own entry, and the shipped theme its place.
  newWorld(false, INSTALLED)
  w = newWidget(chosen())
  check(settle(w, "preflight") and not shows("INSTALLED"), "a copy without the updater's record leaves the shipped one alone")
  w = newWidget({ theme_preflight = "user/urban" })
  check(settle(w, "preflight") and shows("INSTALLED ground") and _G.handed == "user/urban", "and is a theme of its own", _G.handed)
  newWorld(true, with({ ["urban/init.lua"] = false }))
  w = newWidget(chosen())
  check(settle(w, "preflight") and not shows("INSTALLED") and w._themeShown == "system/urban", "one that is half installed does not count", w._themeShown)
  local said = 0
  for _, entry in ipairs(_G.rfsuite.log_history) do if string.find(entry.msg, "did not load", 1, true) then said = said + 1 end end
  check(said == 0, "and is not taken for one that does not load", said)
  newWorld(false, nil)
  w = newWidget(chosen())
  check(settle(w, "preflight") and w._themeShown == "system/urban", "taken away, the shipped one is back", w._themeShown)
  check(#asked <= 2, "a radio without one is asked once for each theme", #asked)
  -- The same for a choice that is still stored by the name of the entry it was before: it stands for the shipped one, and what is
  -- stored is not written anew. With only the updater's record left as well.
  for label, mark in pairs({ ["taken away"] = false, ["half taken away"] = true }) do
    newWorld(mark, nil)
    if mark then _G.mkdir(USER .. "urban") put(USER .. "urban/installed.json", "{}") end
    local stored = { theme_preflight = "user/urban", cfg_user_urban_scheme = "old", cfg_system_urban_scheme = "mine" }
    w = newWidget(stored)
    check(settle(w, "preflight") and w._themeShown == "system/urban" and w.state.themeConfig.scheme == "mine" and stored.theme_preflight == "user/urban",
      label .. ", chosen as its own entry before: the shipped one, with its settings", tostring(w._themeShown) .. " " .. stored.theme_preflight)
  end
  w = newWidget({ theme_preflight = "user/gone" })
  check(settle(w, "preflight") and w._themeShown == "system/default", "a name that is nobody's still ends on Default", w._themeShown)
  -- A pilot's own copy is not taken for one that is gone: with the asking stopped at each instruction, and on a card whose first
  -- files cannot be opened yet.
  do
    newWorld(false, INSTALLED)
    local Api, wrong, stops, ended = _G.rfsuite.require("widgets/dashboard/theme_api.lua"), nil, 0, false
    for at = 1, 20000 do
      _G.rfsuite.themeFiles = nil
      ended = not stoppedAt(at, function() Api.files("user/urban") end)
      if ended then break end
      stops = stops + 1
      if Api.files("user/urban") ~= "user/urban" or Api.files("system/urban") ~= "system/urban" then wrong = wrong or at end
    end
    check(ended and stops > 10 and wrong == nil, "its own copy stays its own, stopped anywhere while the card is asked", tostring(wrong) .. " of " .. stops)
    for late = 1, 3 do
      _G.rfsuite.themeFiles = nil
      local open, n = io.open, 0
      io.open = function(...) n = n + 1 if n > late then return open(...) end end
      local path = Api.files("user/urban")
      io.open = open
      check(path == "user/urban", "and where the first " .. late .. " cannot be opened", path)
    end
  end

  -- One that does not load: the shipped one of the same name, not Default, and the same in each phase from then on.
  for label, files in pairs({
    ["a phase that raises"] = with({ ["urban/ground.lua"] = 'error("no such thing", 0)' }),
    ["a manifest that raises"] = with({ ["urban/init.lua"] = 'error("no such thing", 0)' }),
    ["a phase that is no theme"] = with({ ["urban/ground.lua"] = "return {}" }),
  }) do
    newWorld(true, files)
    w = newWidget(chosen())
    check(settle(w, "preflight") and w._themeShown == "system/urban" and not shows("INSTALLED") and w.state.themeConfig.scheme == "mine",
      label .. ": the shipped one stands", w._themeShown)
    fly()
    check(settle(w, "inflight") and not shows("INSTALLED") and w._themeShown == "system/urban", label .. ": in flight too", texts())
    local left = 0
    for path in pairs(_G.rfsuite.modules) do if string.sub(path, 1, #USER) == USER then left = left + 1 end end
    check(left == 0, label .. ": nothing of it is kept", left)
    -- Loaded well on the ground and failing with the flight.
    if label == "a phase that raises" then
      newWorld(true, with({ ["urban/flight.lua"] = 'error("no such thing", 0)' }))
      w = newWidget(chosen())
      check(settle(w, "preflight") and shows("INSTALLED ground"), "control: it stands on the ground")
      fly()
      check(settle(w, "inflight") and w._themeShown == "system/urban" and not shows("INSTALLED"), "one that fails in flight: the shipped one", w._themeShown)
      left = 0
      for path in pairs(_G.rfsuite.modules) do if string.sub(path, 1, #USER) == USER then left = left + 1 end end
      check(left == 0, "and nothing of it is kept", left)
    end
    w = newWidget({ theme_preflight = "user/urban", cfg_system_urban_scheme = "mine" })
    settle(w, "inflight")
    check(w._themeShown == "system/urban", label .. ": the same for a choice of the entry it was before", w._themeShown)
  end
end

local function listChecks()
  newWorld(true, with({ ["mine/init.lua"] = 'return { name = "Mine", preflight = "a.lua" }' }))
  _G.rfsuite.preferences = { general = {}, dashboard = {} }
  local Lib = assert(loadScript(CORE .. "app/pages/settings/dashboard/lib.lua"))()
  _G.dir = function(path)
    local names = string.find(path, "/user/", 1, true) and { "mine", "urban" } or { "default", "urban", "deck" }
    local i = 0
    return function() i = i + 1 return names[i] end
  end
  local themes = Lib.listThemes(true)
  local paths = {}
  for i, theme in ipairs(themes) do paths[i] = theme.path .. (theme.installed and "*" or "") check(theme.id == i, "each has its place in the list", theme.id) end
  check(table.concat(paths, " ") == "system/default system/urban* system/deck user/mine", "one entry, in the shipped one's place", table.concat(paths, " "))
  local urban = Lib.getThemeByPath(themes, "system/urban")
  local options, model = Lib.buildThemeOptions(themes), Lib.buildModelThemeOptions(themes)
  check(string.find(options[2].label, "^Urban %(.*theme_installed.*%)$") and string.find(model[3].label, "^Urban %(.*theme_installed") and options[1].label == "Default"
    and not string.find(options[4].label, "installed", 1, true), "the entry says so, the others do not", options[2].label)
  check(urban.configurePath == USER .. "urban/configure.lua", "its settings page is the installed one's", urban.configurePath)
  check(Lib.getThemeByPath(themes, "user/urban") == urban, "a choice of the entry it was before finds it")
  local use = Lib.themesInUse({ theme_preflight = "user/urban" }, {})
  check(#use == 1 and use[1].path == "system/urban", "the page of a model lists it by that path", use[1].path)
  -- Its settings are written where they are read from, for the radio and for a model.
  local radio, model = { dashboard = {} }, {}
  Lib.setThemeConfig(radio, urban.path, { scheme = "mine" })
  Lib.setEditScope("model")
  Lib.setThemeConfig(radio, urban.path, { scheme = "own" }, model)
  Lib.setEditScope(nil)
  check(radio.dashboard.cfg_system_urban_scheme == "mine" and model.dashboard.cfg_system_urban_scheme == "own", "its settings are saved under the shipped one's name")
  -- The list of the models, which has an index of its own.
  local seen, status, state, editsOffline = {}, nil, nil, nil
  local function look(fn)
    if seen[fn] then return end
    seen[fn] = true
    for i = 1, 250 do
      local name, value = debug.getupvalue(fn, i)
      if not name then break end
      if name == "statusText" then status = value elseif name == "themeEditsOffline" then editsOffline = value elseif name == "ui" then state = value
      -- Both are the page's own from its first pass on.
      elseif name == "DashboardLib" and value == nil then debug.setupvalue(fn, i, Lib)
      elseif name == "t" and value == nil then debug.setupvalue(fn, i, function(_, _, fallback) return fallback end) end
      if type(value) == "function" then look(value) end
    end
  end
  for _, fn in pairs(assert(loadScript(CORE .. "app/pages/settings/dashboard/overrides/page.lua"))()) do if type(fn) == "function" then look(fn) end end
  state.themes = themes
  local function says(path) return status(nil, { ownOn = true, modelTheme = path }) end
  check(string.find(says("user/urban"), "Urban", 1, true) ~= nil and string.find(says("user/gone"), "missing", 1, true) ~= nil,
    "the list of the models does not call it missing", says("user/urban") .. " / " .. says("user/gone"))
  check(editsOffline(Lib.getThemeByPath(themes, "system/deck")) == true and editsOffline(urban) == false and urban.source == "user"
    and Lib.readTheme("system/urban").source == "user", "its settings page is asked whether it can edit a model that is not connected", urban.source)
  -- The Theme page with the choice of before.
  local prefs = { general = {}, dashboard = { theme_preflight = "user/urban" } }
  local page = assert(loadScript(CORE .. "app/pages/settings/dashboard/theme/page.lua"))()
  for _ = 1, 60 do
    if not page.getViewState(function() end, nil, nil, prefs, false) then break end
    page.wakeup()
  end
  local children, missing = {}, false
  page.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = prefs })
  for _, node in ipairs(children) do
    if node.type == "choice" then for _, value in ipairs(node.values) do missing = missing or string.find(value, "not_installed", 1, true) ~= nil or string.find(value, "not installed", 1, true) ~= nil end end
  end
  check(#children > 5 and not missing, "the Theme page does not call it missing", #children)
  local held = nil
  for i = 1, 60 do
    local name, value = debug.getupvalue(page.onSave, i)
    if name == "ui" then held = value.config.theme_preflight end
  end
  check(held == "user/urban", "and a Save for another reason leaves it stored as it is", held)
  local read = Lib.readTheme("system/urban")
  check(read and read.path == "system/urban" and read.configurePath == USER .. "urban/configure.lua" and read.installed == true, "and read by itself the same",
    read and read.configurePath)
  -- One that has given its place back: the shipped one alone, and no second entry for it.
  _G.rfsuite.require("widgets/dashboard/theme_api.lua").giveUp("user/urban")
  check(Lib.buildThemeOptions(Lib.currentThemes(themes))[2].label == "Urban", "one that has given its place back is not called installed in a list read before",
    Lib.buildThemeOptions(Lib.currentThemes(themes))[2].label)
  themes = Lib.listThemes(true)
  local at = Lib.getThemeByPath(themes, "user/urban")
  check(#themes == 4 and at == themes[2] and at.path == "system/urban" and not at.installed and Lib.readTheme("system/urban").installed == nil,
    "one that has given its place back is not listed", #themes)
  -- The place given back behind a list that is kept, for the next visit or by a page that is open: all of the entry is the shipped
  -- one's then, and no page speaks of a newer suite for it.
  newWorld(true, with({ ["urban/init.lua"] = 'return { name = "Repository Urban", contract = 9, preflight = "ground.lua", configure = "configure.lua" }' }))
  _G.rfsuite.preferences = { general = {}, dashboard = {} }
  Lib = assert(loadScript(CORE .. "app/pages/settings/dashboard/lib.lua"))()
  _G.dir = function(path)
    local names, i = string.find(path, "/user/", 1, true) and { "urban" } or { "default", "urban" }, 0
    return function() i = i + 1 return names[i] end
  end
  local Load = assert(loadScript(CORE .. "app/pages/settings/dashboard/theme_load.lua"))()
  local open = { themes = Lib.listThemes() }
  local before = open.themes
  local function newer(list) return Lib.newerThemeChosen(list, { theme_preflight = "system/urban" }, { "theme_preflight" }) end
  local function entry(list)
    local theme = Lib.getThemeByPath(list, "system/urban")
    return theme.name .. " " .. theme.id .. " " .. tostring(theme.installed ~= nil) .. " " .. tostring(theme.configurePath)
  end
  check(Load.ready(open, Lib) and open.themes == before and Lib.listThemes() == before and newer(before)
    and entry(before) == "Repository Urban 2 true " .. USER .. "urban/configure.lua", "control: a list is kept while the installed one stands", entry(before))
  prefs = { general = {}, dashboard = { theme_preflight = "system/urban" } }
  page = assert(loadScript(CORE .. "app/pages/settings/dashboard/theme/page.lua"))()
  local function drawn()
    for _ = 1, 60 do
      if not page.getViewState(function() end, nil, nil, prefs, false) then break end
      page.wakeup()
    end
    local nodes, said, label = {}, false, ""
    page.build({ children = nodes, x = 0, y = 0, w = 800, h = 400, preferences = prefs })
    for _, node in ipairs(nodes) do
      said = said or type(node.text) == "string" and string.find(node.text, "theme_newer", 1, true) ~= nil
      if node.type == "choice" and label == "" then label = table.concat(node.values, ",") end
    end
    return said, label
  end
  local said, label = drawn()
  check(said and string.find(label, "Repository Urban", 1, true) ~= nil, "control: the open page speaks of the newer suite", label)
  state.themes, state.themesByPath = before, nil
  check(string.find(says("system/urban"), "Repository Urban", 1, true) ~= nil, "control: the list of the models has its name", says("system/urban"))
  _G.rfsuite.require("widgets/dashboard/theme_api.lua").giveUp("user/urban")
  local SHIPPED = "Urban 2 false " .. CORE .. "widgets/dashboard/themes/urban/configure.lua"
  check(entry(Lib.listThemes()) == SHIPPED and not newer(Lib.listThemes()), "given back, the kept list has the shipped one's entry", entry(Lib.listThemes()))
  check(Load.ready(open, Lib) and entry(open.themes) == SHIPPED and not newer(open.themes), "and the list of a page that is open", entry(open.themes))
  said, label = drawn()
  check(not said and string.find(label, "Repository", 1, true) == nil, "the open page draws it so", label)
  state.themes = open.themes
  check(string.find(says("system/urban"), "Repository", 1, true) == nil, "the list of the models too", says("system/urban"))
  -- Its index stopped at each instruction as it is made anew: the next build has the new one.
  do
    local wrong, stops, ended = nil, 0, false
    for at = 1, 20000 do
      state.themes, state.themesByPath, state.themesIndexed = before, nil, nil
      says("system/urban")
      state.themes = open.themes
      ended = not stoppedAt(at, function() says("system/urban") end)
      if ended then break end
      stops = stops + 1
      if string.find(says("system/urban"), "Repository", 1, true) then wrong = wrong or at end
    end
    check(ended and stops > 20 and wrong == nil, "its index, stopped anywhere, is not taken for the new one", tostring(wrong) .. " of " .. stops)
  end
  -- The list read with a stop at each instruction of the scan, and the place given back right behind the stop or behind the scan.
  for label, atOnce in pairs({ ["behind the stop"] = true, ["behind the scan"] = false }) do
    local wrong, stops, ended = nil, 0, false
    for at = 1, 50000 do
      _G.rfsuite.themeFiles = nil
      local Api, job = _G.rfsuite.require("widgets/dashboard/theme_api.lua"), Lib.newThemeScan(true)
      ended = not stoppedAt(at, function() while not job.step() do end end)
      if ended then break end
      stops = stops + 1
      -- Stopped with the list handed out, that is behind the scan.
      local through = job.themes ~= nil
      if atOnce then Api.files("system/urban") Api.giveUp("user/urban") end
      while not job.step() do end
      if not atOnce then Api.giveUp("user/urban") end
      local found = entry(atOnce and not through and job.themes or Lib.currentThemes(job.themes))
      if found ~= SHIPPED or #job.themes ~= 2 then wrong = wrong or at .. ": " .. found end
    end
    check(ended and stops > 200 and wrong == nil, "a scan stopped anywhere, the place given back " .. label .. ": the shipped one's entry", tostring(wrong) .. " of " .. stops)
  end
  newWorld(false, INSTALLED)
  Lib = assert(loadScript(CORE .. "app/pages/settings/dashboard/lib.lua"))()
  _G.dir = function(path) local names, i = { "urban" }, 0 return function() i = i + 1 return names[i] end end
  themes = Lib.listThemes(true)
  check(#themes == 2 and themes[1].path == "system/urban" and themes[2].path == "user/urban", "a pilot's own copy is listed beside it", #themes)
  check(Lib.readTheme("system/urban").configurePath == CORE .. "widgets/dashboard/themes/urban/configure.lua", "and does not touch it")
end

local GROUPS = { dashboard = dashboardChecks, list = listChecks }

if selfTest then
  local API, RUNTIME, LIB = "widgets/dashboard/theme_api.lua", "widgets/dashboard/runtime.lua", "app/pages/settings/dashboard/lib.lua"
  local MUTATIONS = {
    { "dashboard", "a copy without the record taken", API, ' and there(folder .. "installed.json")', "" },
    { "dashboard", "a half installed one taken", API, "shipped and own and there(", "shipped and there(" },
    { "dashboard", "one taken away leaves Default to a choice of before", API, "shipped and not own and system or user", "user" },
    { "dashboard", "a card not read yet taken for an empty folder", API, 'there(SYSTEM_THEMES .. name .. "/init.lua"), there(folder .. "init.lua")', 'true, there(folder .. "init.lua")' },
    { "dashboard", "asked at each load", API, "local name = known[path] == nil and ", "local name = " },
    { "dashboard", "the theme told the user path", API, 'path = M.canonical((user and "user/" or "system/") .. string.match(folder, "([^/]+)/$"))', 'path = (user and "user/" or "system/") .. string.match(folder, "([^/]+)/$")' },
    { "dashboard", "the settings of the path the files have", RUNTIME, 'utils.themePath("canonical", selectedTheme)', "selectedTheme" },
    { "dashboard", "a theme that does not load leaves Default", RUNTIME, "if inPlace and not (again and utils.themeStopped) then", "if false then" },
    { "dashboard", "the place given back at the first stop", RUNTIME, "if inPlace and not (again and utils.themeStopped) then", "if inPlace then" },
    { "dashboard", "an init.lua asked for again", RUNTIME, "if inPlace and not (again and utils.themeStopped) then", "if inPlace and not (again and (utils.themeStopped or not initTable)) then" },
    { "dashboard", "the place given back for the choice and not for the files", API, "  _G.rfsuite.themeFiles[system] = system\n", "" },
    { "dashboard", "the place given back for the files first", API, "  _G.rfsuite.themeFiles[path] = system\n  _G.rfsuite.themeFiles[system] = system\n", "  _G.rfsuite.themeFiles[system] = system\n  _G.rfsuite.themeFiles[path] = system\n" },
    { "dashboard", "a scene built while the place goes back", RUNTIME, "if staged and (switching or utils.themeGivenUp) then", "if staged and switching then" },
    { "dashboard", "its init.lua read again in full screen", RUNTIME, "if utils.themeGivenUp then self.themePath = nil end", "" },
    { "dashboard", "the installed Default taken for the shipped one", RUNTIME, "if utils.themeGivenUp then self.themePath = nil end", 'if utils.themeGivenUp then self.themePath = "system/default" end' },
    { "dashboard", "another file run behind a manifest that failed", RUNTIME, "if initTable or not inPlace then", "if true then" },
    { "dashboard", "noted as asked ahead of the asking", RUNTIME, "    for _, from in ipairs({ dashboard, modelDashboard }) do", "    utils.askedFor, utils.askedForModel = dashboard, modelDashboard\n    for _, from in ipairs({ dashboard, modelDashboard }) do" },
    { "dashboard", "the flight's theme not asked for on the ground", RUNTIME, 'if path then utils.themePath("files", path) end', "" },
    { "dashboard", "asked for once and not for new settings", RUNTIME, "(utils.askedFor ~= dashboard or utils.askedForModel ~= modelDashboard)", "utils.askedFor == nil" },
    { "dashboard", "the files' path kept with the choice", RUNTIME, 'return utils.themePath("files", themePathMemo.chosen), ', "return themePathMemo.chosen, " },
    { "dashboard", "a file that loads run twice in the same call", RUNTIME, "local ok, theme = (base == SYSTEM_THEME_BASE and runWhole or pcall)(utils.runThemeFile,", "local ok, theme = (base == SYSTEM_THEME_BASE and runWhole or pcall)(function(...) utils.runThemeFile(...) return utils.runThemeFile(...) end," },
    { "list", "the model's page by the old path", LIB, "local path = M.canonicalPath(M.resolveThemePath(dashboard, modelDashboard, PHASES[i]))", "local path = M.resolveThemePath(dashboard, modelDashboard, PHASES[i])" },
    { "list", "the Theme page by the old path", "app/pages/settings/dashboard/theme/page.lua", " or byPath[DashboardLib.canonicalPath(value)]", "" },
    { "list", "the Theme page writes the choice anew", "app/pages/settings/dashboard/theme/page.lua", "isSelection(src.theme_preflight) and src.theme_preflight", "isSelection(src.theme_preflight) and DashboardLib.canonicalPath(src.theme_preflight)" },
    { "list", "a step taken again takes the installed one for the shipped", LIB, "shipped.installed or shipped", "shipped" },
    { "list", "the index noted as made before it is", "app/pages/settings/dashboard/overrides/page.lua", "    ui.themesByPath = byPath\n    ui.themesIndexed = ui.themes\n", "    ui.themesIndexed = ui.themes\n    ui.themesByPath = byPath\n" },
    { "list", "a place given back during the scan", LIB, "themesCache = M.currentThemes(themes)", "themesCache = themes" },
    { "list", "one given back listed under its old name", API, " or M.files(path) == system)", ")" },
    { "list", "the model called without a theme", "app/pages/settings/dashboard/overrides/page.lua", " or ui.themesByPath[DashboardLib.canonicalPath(path)]", "" },
    { "list", "the entry of before not found", LIB, "  if other ~= wanted then return M.getThemeByPath(themes, other) end\n", "" },
    { "list", "listed beside the shipped one", LIB, "if shipped and M.canonicalPath(theme.path) == shipped.path then", "if false then" },
    { "list", "the entry does not say so", LIB, "if not theme.installed then return theme.name end", "if true then return theme.name end" },
    { "list", "the kept list stays as it was read", LIB, "      themesCache = M.currentThemes(themesCache)\n", "" },
    { "list", "the list of an open page stays as it was read", "app/pages/settings/dashboard/theme_load.lua", "  ui.themes = lib.currentThemes(ui.themes)\n", "" },
    { "list", "the kept list changed under the index of the models", LIB, "if now == themes then now = table.move(themes, 1, #themes, 1, {}) end", "" },
    { "list", "a copy put in the shipped one's place", LIB, "if shipped and M.canonicalPath(theme.path) == shipped.path then", "if shipped then" },
    { "list", "the shipped one's settings page", LIB, 'source == "system" and installedInPlace(wanted) and USER_THEMES_LOAD_PATH or src.load', "src.load" },
    { "list", "listed by the path its files have", LIB, 'theme.id, theme.path, theme.installed = shipped.id, shipped.path, shipped.installed or shipped', 'theme.id, theme.installed = shipped.id, shipped' },
    { "list", "taken for the suite's own code", LIB, 'theme.id, theme.path, theme.installed = shipped.id, shipped.path, shipped.installed or shipped', 'theme.id, theme.path, theme.installed, theme.source = shipped.id, shipped.path, shipped, "system"' },
  }
  quiet = true
  for _, group in pairs(GROUPS) do group() end
  assert(failures == 0, "the unchanged code fails already")
  local missed = 0
  for _, m in ipairs(MUTATIONS) do
    failures, mutation = 0, { m[3], m[4], m[5] }
    local ok = pcall(GROUPS[m[1]])
    local caught = failures > 0 and mutation.applied == true
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. m[2] .. (mutation.applied and "" or " (not applied)") .. (ok and "" or " (raised)"))
  end
  Stubs.releaseCard()
  print(string.format("installed theme self-test: %d changes, %d missed", #MUTATIONS, missed))
  os.exit(missed == 0 and 0 or 1)
end

dashboardChecks()
listChecks()
Stubs.releaseCard()
print(string.format("installed theme: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
