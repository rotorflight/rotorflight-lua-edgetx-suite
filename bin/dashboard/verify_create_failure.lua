-- A dashboard that cannot be created says so, and why. Offline:
--
--   lua5.3 bin/dashboard/verify_create_failure.lua
--   lua5.3 bin/dashboard/verify_create_failure.lua --verbose
--
-- EdgeTX calls a widget's create() once and keeps what it returned; it does not call it again until
-- the model is loaded or the widget is added again. A create() that failed returned nothing, so the
-- zone stayed empty and nothing told the pilot why. The real entry point (src/widgets/rfsuite/main.lua
-- and app.lua) runs here over the accounting stubs, with one thing at a time made to fail.
--
-- What is checked, for every failure:
--   said      the first refresh draws one screen: the message, the reason and what to do;
--   reason    the reason is the first thing that went wrong, without the folders of its file name;
--   once      it is not drawn again while nothing changes, and again for full screen and back;
--   sized     it fills the zone, and the whole screen in full screen;
--   quiet     background() and update() do nothing and raise nothing;
--   logged    the reason stands in the log once, where the logger had been loaded.
-- And that a dashboard that was created draws none of it.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_create_failure.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail and ("  (" .. detail .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

local TITLE = "RFSuite could not start the dashboard"
local HINT = "Restart the radio"
local REQUIRE = "/SCRIPTS/RFSUITE/core/lib/require.lua"
local APP = "/WIDGETS/rfsuite/app.lua"
local RUNTIME = "/SCRIPTS/RFSUITE/core/widgets/dashboard/runtime.lua"
local ZONE = { x = 0, y = 0, w = 392, h = 170 }

local builds, clears = 0, 0

-- The entry point in a world of its own. `broken` maps a file to what loading it does instead: false
-- for a file that does not load, or a function that stands for the file's chunk.
local function newWorld(broken)
  Stubs.clearCard()
  Stubs.install(ROOT)
  Stubs.reset()
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    local instead = broken[path]
    if instead == false then return nil, "cannot open " .. path end
    if instead ~= nil then return instead end
    -- The widget's own folder, which the stub does not map.
    if path == APP then return assert(loadfile(ROOT .. "/src/widgets/rfsuite/app.lua")) end
    return load(path, mode)
  end
  local build, clear = _G.lvgl.build, _G.lvgl.clear
  _G.lvgl.build = function(...) builds = builds + 1; return build(...) end
  _G.lvgl.clear = function(...) clears = clears + 1; return clear(...) end
  return assert(loadfile(ROOT .. "/src/widgets/rfsuite/main.lua"))()
end

-- Every text on screen, one line each, and the size of the first object, which is the ground.
local function screen()
  local texts, ground = {}, nil
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      ground = ground or node
      if node.type == "label" then texts[#texts + 1] = type(node.text) == "function" and node.text() or tostring(node.text) end
      if type(node.children) == "table" then walk(node.children) end
    end
  end
  for _, tree in ipairs(Stubs.lvgl.trees) do walk(tree) end
  return table.concat(texts, "\n"), ground
end

local function failing(label, broken, reason, loggerThere)
  local Entry = newWorld(broken)
  -- No other widget of the suite has loaded anything yet.
  if broken[REQUIRE] ~= nil then _G.rfsuite = nil end
  local logged = {}
  if loggerThere then
    _G.rfsuite = _G.rfsuite or {}
    _G.rfsuite.Log = { emit = function(_, line, level) logged[#logged + 1] = tostring(level) .. " " .. tostring(line) end }
  end
  local ok, widget = pcall(Entry.create, ZONE, {})
  check(ok, label .. ": create() itself raises nothing", tostring(widget))
  if not ok then return end

  builds, clears = 0, 0
  -- It is tried again first, one attempt in each call: three times after the instruction limit, once after anything else.
  local retries = string.find(reason, "CPU limit", 1, true) and 3 or 1
  for i = 1, retries do
    -- From the background as well, which is all a dashboard on another screen page gets.
    local okAgain, errAgain = pcall(i == 1 and Entry.background or Entry.refresh, widget, nil, nil)
    check(okAgain and builds == 0, label .. ": tried again before anything is said", tostring(errAgain) .. " | " .. builds .. " builds")
  end
  local okRefresh, err = pcall(Entry.refresh, widget, nil, nil)
  local text, ground = screen()
  check(okRefresh and builds == 1 and string.find(text, TITLE, 1, true) ~= nil and string.find(text, HINT, 1, true) ~= nil,
    label .. ": said -- the refresh behind the last try draws the message", tostring(err) .. " | " .. text)
  check(string.find(text, reason, 1, true) ~= nil, label .. ": reason", text)
  check(string.find(text, "/SCRIPTS/", 1, true) == nil and string.find(text, "/WIDGETS/", 1, true) == nil,
    label .. ": reason -- without folders", text)
  check(ground ~= nil and ground.w == ZONE.w and ground.h == ZONE.h, label .. ": sized -- the zone")

  for _ = 1, 5 do pcall(Entry.refresh, widget, nil, nil) end
  check(builds == 1, label .. ": once -- not drawn again", builds .. " builds")
  pcall(Entry.refresh, widget, 0, nil)
  pcall(Entry.refresh, widget, 0, nil)
  local _, full = screen()
  check(builds == 2 and clears == 2 and full ~= nil and full.w == LCD_W and full.h == LCD_H,
    label .. ": sized -- drawn once more for full screen", builds .. " builds")
  pcall(Entry.refresh, widget, nil, nil)
  check(builds == 3, label .. ": once -- and once for the zone again", builds .. " builds")

  local quiet = pcall(Entry.background, widget) and pcall(Entry.update, widget, {})
  check(quiet and builds == 3, label .. ": quiet")
  if loggerThere then
    local n = 0
    for _, line in ipairs(logged) do
      local short = string.gsub(line, "[%w_%-%.@/]*/", "")
      if string.find(short, "error dashboard not created: ", 1, true) == 1 and string.find(short, reason, 1, true) then n = n + 1 end
    end
    check(n == 1 + retries, label .. ": logged, each attempt once and none after the last", table.concat(logged, " | "))
  end
end

local function raising(message) return function() error(message, 0) end end
local CPU = "/SCRIPTS/RFSUITE/core/widgets/dashboard/standby.lua:205: CPU limit"

failing("the runtime stops while it loads", { [RUNTIME] = raising(CPU) }, "standby.lua:205: CPU limit", true)
failing("the runtime does not load", { [RUNTIME] = false }, "cannot open runtime.lua", true)
failing("the constructor runs out of memory", { [RUNTIME] = function() return { new = raising("not enough memory") } end },
  "not enough memory", true)
failing("no logger yet", { [RUNTIME] = raising(CPU) }, "standby.lua:205: CPU limit", false)
failing("the runtime answers without a constructor", { [RUNTIME] = function() return {} end }, "runtime.lua", true)
failing("the constructor answers nothing", { [RUNTIME] = function() return { new = function() end } end }, "no widget", true)
failing("the runtime alone, without a constructor", { [APP] = false, [RUNTIME] = function() return {} end }, "no widget", true)
failing("neither file of the dashboard loads", { [APP] = false, [RUNTIME] = false }, "cannot open", true)
failing("the module loader stops", { [REQUIRE] = raising("lib/paths.lua is damaged") }, "paths.lua is damaged", false)

-- Stopped twice and then through: the next try makes the dashboard, with the options it was given meanwhile.
do
  local tries = 0
  local real = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))
  local Entry = newWorld({ [RUNTIME] = function(...)
    tries = tries + 1
    if tries <= 2 then error(CPU, 0) end
    return real(...)
  end })
  builds = 0
  local widget = Entry.create({ x = 0, y = 0, w = 800, h = 458 }, { first = true })
  check(widget.createError ~= nil and tries == 1, "stopped, then through: the creation was stopped (control)", tries)
  local options = { second = true }
  Entry.update(widget, options)
  for _ = 1, 60 do Stubs.tick(); Entry.refresh(widget, nil, nil) end
  local later = widget.createdLater
  check(tries == 3 and type(later) == "table" and type(later.refresh) == "function", "stopped, then through: the third try is the dashboard", tries)
  check(later ~= nil and later.options == options, "stopped, then through: with the options given meanwhile")
  local text = screen()
  check(builds > 0 and string.find(text, TITLE, 1, true) == nil, "stopped, then through: its own screen, not the message", text)
end

do
  local Entry = newWorld({})
  builds = 0
  local ok, widget = pcall(Entry.create, { x = 0, y = 0, w = 800, h = 458 }, {})
  check(ok and type(widget) == "table" and type(widget.refresh) == "function", "created: the dashboard's own widget", tostring(widget))
  for _ = 1, 30 do
    Stubs.tick()
    Entry.refresh(widget, nil, nil)
  end
  local text = screen()
  check(builds > 0 and string.find(text, TITLE, 1, true) == nil, "created: its own screen, not the message", text)
end

print(string.format("%d checks, %d failed", checks, failures))
Stubs.releaseCard()
os.exit(failures == 0 and 0 or 1)
