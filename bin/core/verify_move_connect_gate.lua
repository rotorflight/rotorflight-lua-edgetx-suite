-- Whether the two widgets hold the connection back for lib/precompile.lua's pass: the real runtimes
-- against a stand-in pass, each widget alone on the model. Offline, from the repository root:
--
--   lua5.3 bin/core/verify_move_connect_gate.lua
--
-- A pass that holds keeps the event runtime from running, and so does the restart request after it.
-- A retry of the move of the pilot's data after a failed attempt runs behind the connection: the
-- widget goes on stepping it while the event runtime runs.
-- The service widget's tile says why it waits -- the dashboard's line for the pass and its short
-- request to restart -- whether it drives the pass itself or stands down beside a dashboard that does.
-- Exit status: 0 green, 1 failed expectations.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]core$") or (dir .. "/../..") end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install(ROOT)
FC.install(Stubs)
Stubs.reset()
FC.reset()

local failures = 0
local function check(ok, label)
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

local requireModule = _G.rfsuite.require
local Events = requireModule("tasks/events/runtime.lua")
local wakes = 0
local realWakeup = Events.wakeup
Events.wakeup = function(...)
  wakes = wakes + 1
  return realWakeup(...)
end

local PRECOMPILE = _G.rfsuite.paths.core .. "/lib/precompile.lua"

local function standIn(behind)
  local pass = { running = true, behind = behind, restart = false, steps = 0 }
  pass.module = {
    startIfStale = function() return true end,
    stepShared = function() pass.steps = pass.steps + 1 end,
    isRunning = function() return pass.running end,
    runsBehindConnection = function() return pass.running and pass.behind end,
    needsRestart = function() return pass.restart end,
    getProgress = function() return 0, 0, not pass.running end,
  }
  return pass
end

local WIDGETS = {
  { name = "dashboard", file = "/src/rfsuite/widgets/dashboard/runtime.lua", zone = { x = 0, y = 0, w = 800, h = 458 } },
  { name = "service", file = "/src/rfsuite/widgets/service/runtime.lua", zone = { x = 0, y = 0, w = 200, h = 100 } },
}

local function newWidget(info)
  -- A fresh chunk each time: the gate keeps what it asked the pass in an upvalue of the file.
  local runtime = assert(loadfile(ROOT .. info.file))()
  return runtime.new(info.zone, {})
end

local function cycles(widget, n)
  for _ = 1, n do
    Stubs.tick()
    widget.background(widget)
  end
end

-- The tile's status line: the second label of the tree the service widget builds. update() first,
-- so the refresh builds a fresh tree rather than keeping the last one.
local function tileText(widget)
  widget.update(widget, {})
  widget.refresh(widget)
  local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees]
  local labels = 0
  for _, node in ipairs(tree or {}) do
    if node.type == "label" then
      labels = labels + 1
      if labels == 2 then return tostring(node.text) end
    end
  end
  return nil
end

local PREPARING = "Preparing suite"
local RESTART = "Restart the radio"
-- The same lines from the German table: the English ones above are also the fallbacks in the code,
-- so only a second locale shows that the keys are found.
local I18n = requireModule("i18n/init.lua")
local DE = {
  PREPARING = "Bereite Suite vor",
  RESTART = "Sender neu starten",
}
local function germanText(widget)
  local own = widget.i18n
  widget.i18n = I18n.new("de")
  local text = tileText(widget)
  widget.i18n = own
  return text
end

for _, info in ipairs(WIDGETS) do
  -- Holding: nothing runs until the pass is through, and not while the restart is asked for.
  do
    local pass = standIn(false)
    _G.rfsuite.modules[PRECOMPILE] = pass.module
    local widget = newWidget(info)
    wakes = 0
    cycles(widget, 40)
    check(pass.steps > 0, info.name .. ": a holding pass is stepped")
    check(wakes == 0, info.name .. ": a holding pass keeps the event runtime from running")
    if info.name == "service" then
      local text = tileText(widget)
      check(text == PREPARING, "service: the tile names the pass, not a missing link (" .. tostring(text) .. ")")
      text = germanText(widget)
      check(text == DE.PREPARING, "service: the line comes from the translation (" .. tostring(text) .. ")")
    end
    pass.running = false
    pass.restart = true
    cycles(widget, 40)
    check(wakes == 0, info.name .. ": the restart request keeps it from running")
    if info.name == "service" then
      local text = tileText(widget)
      check(text == RESTART, "service: the tile asks for the restart (" .. tostring(text) .. ")")
      text = germanText(widget)
      check(text == DE.RESTART, "service: the restart line comes from the translation (" .. tostring(text) .. ")")
      _G.rfsuite.paths.moveFailed = true
      text = tileText(widget)
      local german = germanText(widget)
      _G.rfsuite.paths.moveFailed = nil
      check(text == RESTART, "service: after a failed data move the tile asks for the restart the same way (" .. tostring(text) .. ")")
      check(german == DE.RESTART, "service: so does the German one (" .. tostring(german) .. ")")
    end
  end

  -- Behind the connection: the event runtime runs and the pass is stepped alongside.
  do
    local pass = standIn(true)
    _G.rfsuite.modules[PRECOMPILE] = pass.module
    local widget = newWidget(info)
    wakes = 0
    cycles(widget, 60)
    check(wakes > 0, info.name .. ": a retry behind the connection lets the event runtime run")
    check(pass.steps > 0, info.name .. ": the retry is stepped")
    if info.name == "service" then
      local text = tileText(widget)
      check(text ~= PREPARING and text ~= RESTART and text ~= nil,
        "service: a retry behind the connection keeps the link status on the tile (" .. tostring(text) .. ")")
    end
    local steps = pass.steps
    pass.running = false
    cycles(widget, 40)
    check(pass.steps == steps + 1 or pass.steps == steps, info.name .. ": a finished retry is not stepped on")
  end
end

-- Both widgets on one model, the dashboard driving the pass: the service widget stands down before
-- its own gate is ever asked, and its tile still has to name the wait.
do
  local pass = standIn(false)
  _G.rfsuite.modules[PRECOMPILE] = pass.module
  local dashboard = newWidget(WIDGETS[1])
  local service = newWidget(WIDGETS[2])
  local function both(n)
    for _ = 1, n do
      Stubs.tick()
      dashboard.background(dashboard)
      service.background(service)
    end
  end
  both(40)
  check(service._standingDown == true, "control: the service widget stands down beside the dashboard")
  local text = tileText(service)
  check(text == PREPARING, "service beside the dashboard: the tile names the pass (" .. tostring(text) .. ")")
  pass.running = false
  pass.restart = true
  both(40)
  text = tileText(service)
  check(text == RESTART, "service beside the dashboard: the tile asks for the restart (" .. tostring(text) .. ")")
end

-- No pass: a tree that is already compiled. The tile reads the link, and painting it loads nothing.
do
  _G.rfsuite.modules[PRECOMPILE] = nil
  local widget = newWidget(WIDGETS[2])
  cycles(widget, 10)
  local text = tileText(widget)
  check(text ~= nil and text ~= PREPARING and text ~= RESTART,
    "control: without a pass the tile reads the link (" .. tostring(text) .. ")")
  check(_G.rfsuite.modules[PRECOMPILE] == nil, "service: painting the tile does not load lib/precompile.lua")
  -- A pass this widget's gate did not hold for (one the tool started from the dashboard on a tree the
  -- widgets do not compile) does not put the wait on the tile.
  local pass = standIn(false)
  _G.rfsuite.modules[PRECOMPILE] = pass.module
  text = tileText(widget)
  _G.rfsuite.modules[PRECOMPILE] = nil
  check(text ~= nil and text ~= PREPARING, "service: a pass its gate did not hold for stays off the tile (" .. tostring(text) .. ")")

  -- Standing down beside a dashboard that found no pass: the tile looks in the cache, finds nothing
  -- and loads nothing.
  local dashboard = newWidget(WIDGETS[1])
  local service = newWidget(WIDGETS[2])
  for _ = 1, 20 do
    Stubs.tick()
    dashboard.background(dashboard)
    service.background(service)
  end
  check(service._standingDown == true, "control: the service widget stands down beside the dashboard, no pass")
  text = tileText(service)
  check(text ~= nil and text ~= PREPARING and text ~= RESTART,
    "control: standing down without a pass the tile reads the link (" .. tostring(text) .. ")")
  check(_G.rfsuite.modules[PRECOMPILE] == nil, "service standing down: painting the tile does not load lib/precompile.lua")
end

-- A top-bar zone (70x39 on a 480x272 radio) shows one line of status below the title, so a line that
-- would wrap there gives way to its one-line form. A wider top-bar widget fits the whole line and
-- keeps it, and so does a narrow zone tall enough for a second line. Line height and width come from
-- the stub's lcd.sizeText: this proves the choice, not how the radio's font lays the words out.
do
  local SHORT = { PREPARING = "Preparing", RESTART = "Restart" }
  local DE_SHORT = { PREPARING = "Bereite vor", RESTART = "Neustart" }
  local function serviceIn(zone)
    return newWidget({ name = "service", file = WIDGETS[2].file, zone = zone })
  end
  local pass = standIn(false)
  _G.rfsuite.modules[PRECOMPILE] = pass.module
  local topBar = serviceIn({ x = 0, y = 0, w = 70, h = 39 })
  local wideBar = serviceIn({ x = 0, y = 0, w = 400, h = 39 })
  local tall = serviceIn({ x = 0, y = 0, w = 70, h = 100 })
  cycles(topBar, 40)
  cycles(wideBar, 40)
  cycles(tall, 40)
  local text = tileText(topBar)
  check(text == SHORT.PREPARING, "service in the top bar: one line for the pass (" .. tostring(text) .. ")")
  text = germanText(topBar)
  check(text == DE_SHORT.PREPARING, "service in the top bar: the German one line for the pass (" .. tostring(text) .. ")")
  text = tileText(wideBar)
  check(text == PREPARING, "service in a wide top-bar zone: the whole line fits and stays (" .. tostring(text) .. ")")
  text = tileText(tall)
  check(text == PREPARING, "service in a narrow zone with room for two lines: the whole line stays (" .. tostring(text) .. ")")
  pass.running = false
  pass.restart = true
  cycles(topBar, 40)
  cycles(tall, 40)
  text = tileText(topBar)
  check(text == SHORT.RESTART, "service in the top bar: one line for the restart (" .. tostring(text) .. ")")
  text = germanText(topBar)
  check(text == DE_SHORT.RESTART, "service in the top bar: the German one line for the restart (" .. tostring(text) .. ")")
  text = tileText(tall)
  check(text == RESTART, "service in a narrow zone with room for two lines: the whole restart line stays (" .. tostring(text) .. ")")
  -- A resized zone arrives in the same table (EdgeTX's LuaWidget::updateZoneRect writes w and h into
  -- it), so widening the top-bar widget brings the whole line back.
  topBar.zone.w = 400
  text = germanText(topBar)
  check(text == DE.RESTART, "service in the top bar, widened: the whole German restart line comes back (" .. tostring(text) .. ")")
  text = tileText(topBar)
  check(text == RESTART, "service in the top bar, widened: the whole restart line comes back (" .. tostring(text) .. ")")
  -- At the edge of a second line (the stub's line is 10 px): 70x42 leaves 19 px below the title and
  -- keeps one line, 70x43 leaves 20 px and has room for two. Resized in place on the same tile.
  topBar.zone.w = 70
  topBar.zone.h = 42
  text = tileText(topBar)
  check(text == SHORT.RESTART, "service in a 70x42 zone, one line below the title: one line (" .. tostring(text) .. ")")
  topBar.zone.h = 43
  text = tileText(topBar)
  check(text == RESTART, "service in a 70x43 zone, room for two lines: the whole line (" .. tostring(text) .. ")")
  -- The choice is made per text: in a 90-px top-bar zone the English line fits (90 px in the stub's
  -- font) and the German one does not (102 px), whichever was shown before.
  pass.running = true
  pass.restart = false
  local mid = serviceIn({ x = 0, y = 0, w = 90, h = 39 })
  cycles(mid, 40)
  text = tileText(mid)
  check(text == PREPARING, "service in a 90x39 zone: the English line fits and stays (" .. tostring(text) .. ")")
  text = germanText(mid)
  check(text == DE_SHORT.PREPARING, "service in a 90x39 zone: the German line does not, one line instead (" .. tostring(text) .. ")")
  text = tileText(mid)
  check(text == PREPARING, "service in a 90x39 zone: back in English the whole line again (" .. tostring(text) .. ")")
  _G.rfsuite.modules[PRECOMPILE] = nil
  -- Without a pass the top-bar tile reads the link as before: the one-line forms belong to the wait only.
  local idle = serviceIn({ x = 0, y = 0, w = 70, h = 39 })
  cycles(idle, 10)
  text = tileText(idle)
  check(text ~= nil and text ~= SHORT.PREPARING and text ~= SHORT.RESTART,
    "control: in the top bar without a pass the tile reads the link (" .. tostring(text) .. ")")
end

if failures > 0 then
  print(failures .. " expectations failed")
  os.exit(1)
end
print("move connect gate: all expectations hold")
