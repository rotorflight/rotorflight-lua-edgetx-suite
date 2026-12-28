-- What the tool leaves on the screen when the dashboard drops it, and when a page is left. Offline:
--
--   lua5.3 bin/dashboard/verify_tool_drop_screen.lua
--   lua5.3 bin/dashboard/verify_tool_drop_screen.lua --verbose
--
-- EdgeTX asks the controls on the screen for their state right behind the widget's refresh(), in the
-- same call (LuaWidget::foreground), and a function that raises there disables the widget. So no
-- control of a page may stand once the page has been released.
--
-- The real entry point (src/widgets/rfsuite/main.lua), dashboard, tool host, tool and pages run on the
-- accounting stubs, at full screen, one host cycle of the stub clock per pass. After every pass the
-- functions of the controls on screen are called, as EdgeTX does.
--
-- What is checked, on Alignment and on Model:
--   open     control: the page is up, its controls answer;
--   dropped  the tool fails, is given up at the instruction limit, or goes to the background: behind
--            that very call nothing on the screen raises, the page's controls are gone, and the
--            dashboard is drawn again;
--   stop     the drop itself is stopped at any one point: still nothing on the screen raises;
--   left     the page is left and the next build is stopped before it draws: nothing raises, and the
--            next screen is drawn on a later pass;
--   closed   an orderly close keeps its closing screen until the dashboard is drawn.
-- No pixels and no timing are measured. Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_tool_drop_screen.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

-- The handlers EdgeTX calls on an event of the control only. Every other function of a node is a
-- question about its state, asked while it stands.
local HANDLERS = { press = true, longpress = true, set = true, back = true, menu = true, scrolled = true,
  edited = true, dismissed = true, confirm = true, cancel = true, close = true }

-- Asks every control on the screen; answers how many functions there were and the first error.
local function askScreen()
  local asked, raised, first, seen = 0, 0, nil, {}
  local function walk(node)
    if type(node) ~= "table" or seen[node] then return end
    seen[node] = true
    for key, value in pairs(node) do
      if type(value) == "function" and not HANDLERS[key] then
        asked = asked + 1
        local ok, err = pcall(value)
        if not ok then
          raised = raised + 1
          first = first or (tostring(node.type) .. "." .. tostring(key) .. ": " .. tostring(err))
        end
      elseif type(value) == "table" then
        walk(value)
      end
    end
  end
  for i = 1, #Stubs.lvgl.trees do walk(Stubs.lvgl.trees[i]) end
  return asked, raised, first
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local apiFiles = {}
do
  local pipe = assert(io.popen('ls -1 "' .. API_DIR .. '" 2>/dev/null'))
  for line in pipe:lines() do
    local name = string.match(line, "^[%w_]+%.lua")
    if name then apiFiles[#apiFiles + 1] = name end
  end
  pipe:close()
  table.sort(apiFiles)
  assert(#apiFiles > 0, "no MSP api modules found under " .. API_DIR)
end

local Entry, ToolHost

-- A dashboard at full screen with the tool open on `page`, in a world of its own.
local function toolOn(page)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.installTool()
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 0, 0
  Entry = assert(loadfile(ROOT .. "/src/widgets/rfsuite/main.lua"))()
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences.dashboard = widget.preferences.dashboard or {}
  widget.preferences.dashboard.standby_intro_seen = true
  local function pass()
    Stubs.tick()
    Entry.refresh(widget, 0, nil)
  end
  for _ = 1, 600 do
    pass()
    if widget.connectionReady == true and widget.built == true and widget.state.fblConnected then break end
  end
  for _ = 1, 30 do pass() end
  ToolHost = assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua"))
  assert(ToolHost.request(widget, page), "the tool was refused")
  for _ = 1, 80 do pass() end
  local host = widget._toolHost
  local state = host and host.home and find(host.home.run, "state") or nil
  return widget, pass, host, state
end

-- Runs `fn` with an error raised once, `count` instructions in, wherever that lands, as EdgeTX stops a
-- widget call at the instruction limit. Answers whether the stop came before `fn` was through.
local function stoppedAt(count, fn)
  local came = false
  pcall(function()
    debug.sethook(function()
      debug.sethook()
      came = true
      error("CPU limit", 0)
    end, "", count)
    fn()
    debug.sethook()
  end)
  debug.sethook()
  return came
end

local function drawnAgain(widget, pass)
  for i = 1, 60 do
    pass()
    local _, raised, first = askScreen()
    if raised > 0 then return false, first end
    if widget._toolHost == nil and widget.built == true and widget._job == nil then return true, i end
  end
  return false, "not within 60 passes"
end

-- The ways the dashboard drops the tool without its closing sequence. Each runs the passes it needs, the
-- last of them the one that drops it.
local DROPS = {
  { "failed", function(host, pass)
    host.home.run = function() error("a page raised", 0) end
    pass()
  end },
  { "given up at the instruction limit", function(host, pass, widget)
    host.home.run = function() error("CPU limit", 0) end
    for _ = 1, 40 do
      pass()
      if widget._toolHost == nil then return end
    end
  end },
  { "sent to the background", function(_, _, widget)
    Stubs.tick()
    Entry.background(widget)
  end },
}

local PAGES = { "setup_alignment_page", "setup_model_page" }

for _, page in ipairs(PAGES) do
  for _, drop in ipairs(DROPS) do
    local tag = page .. ", " .. drop[1]
    local widget, pass, host, state = toolOn(page)
    local asked, raised, first = askScreen()
    check(state ~= nil and state.activePageMenuId == page and asked > 20 and raised == 0,
      tag .. ": open -- the page is up and its controls answer", first or asked)
    local left = Stubs.lvgl.trees[1]
    drop[2](host, pass, widget)
    check(widget._toolHost == nil, tag .. ": dropped")
    asked, raised, first = askScreen()
    check(raised == 0, tag .. ": dropped -- nothing on the screen raises behind the call", first or asked)
    check(Stubs.lvgl.trees[1] ~= left, tag .. ": dropped -- the page's controls are gone")
    local ok, detail = drawnAgain(widget, pass)
    check(ok, tag .. ": dropped -- the dashboard is drawn again", detail)
    Stubs.releaseCard()
  end
end

-- The drop stopped at one point after the other. The page is opened anew for each.
for _, page in ipairs(PAGES) do
  local widget, pass = toolOn(page)
  local stops, bad, badAt, count = 0, nil, nil, 1
  while true do
    local came = stoppedAt(count, function() ToolHost.abandon(widget, "stopped drop") end)
    local _, raised, first = askScreen()
    if raised > 0 and bad == nil then bad, badAt = first, count end
    if not came then break end
    stops = stops + 1
    -- Stopped before it began, the drop is made on the next call.
    if widget._toolHost ~= nil then ToolHost.abandon(widget, "drop again") end
    local ok, detail = drawnAgain(widget, pass)
    if not ok and bad == nil then bad, badAt = "dashboard not drawn again: " .. tostring(detail), count end
    if not ToolHost.request(widget, page) then bad, badAt = bad or "the tool was refused", badAt or count break end
    for _ = 1, 30 do pass() end
    count = count + (count < 400 and 7 or 97)
  end
  check(stops > 30 and bad == nil, page .. ": stop -- a drop stopped at any point leaves nothing that raises",
    bad and (bad .. ", stopped after " .. badAt) or (stops .. " stops"))
  Stubs.releaseCard()
end

-- The page is left and the pass that builds the next screen is stopped at one point after the other.
for _, page in ipairs(PAGES) do
  local widget, pass, host, state = toolOn(page)
  local stops, behind, bad, badAt, count = 0, 0, nil, nil, 1
  while true do
    -- Not the page the tool was opened on, which Back would close the tool from.
    state.landingMenuId = nil
    find(host.home.run, "leaveCurrentPage")(false)
    widget._cpuBackoffUntil = nil
    local came = stoppedAt(count, pass)
    local _, raised, first = askScreen()
    if raised > 0 and bad == nil then bad, badAt = first, count end
    if came and state.activePageMenuId ~= page then behind = behind + 1 end
    local drawn = false
    for _ = 1, 40 do
      pass()
      _, raised, first = askScreen()
      if raised > 0 and bad == nil then bad, badAt = first, count end
      drawn = #Stubs.lvgl.trees > 0 and state.sceneBuildOwed ~= true and state.activePageMenuId ~= page
      if drawn then break end
    end
    if not drawn and bad == nil then bad, badAt = "the next screen was not drawn", count end
    if not came or bad ~= nil then break end
    stops = stops + 1
    ToolHost.abandon(widget, "next stop")
    if not ToolHost.request(widget, page) then bad, badAt = "the tool was refused", count break end
    for _ = 1, 30 do pass() end
    host = widget._toolHost
    state = find(host.home.run, "state")
    count = count + 71
  end
  check(stops > 30 and behind > 10 and bad == nil,
    page .. ": left -- a build stopped behind it leaves nothing that raises",
    bad and (bad .. ", stopped after " .. badAt) or (stops .. " stops, " .. behind .. " behind the release"))
  Stubs.releaseCard()
end

-- The tool's own closing sequence.
do
  local widget, pass, host = toolOn(PAGES[1])
  host.home.requestClose()
  local before
  for _ = 1, 60 do
    before = Stubs.lvgl.trees[1]
    pass()
    if widget._toolHost == nil then break end
  end
  check(widget._toolHost == nil, "closed: the closing sequence ends")
  check(before ~= nil and Stubs.lvgl.trees[1] == before, "closed: its closing screen stays until the dashboard is drawn")
  local ok, detail = drawnAgain(widget, pass)
  check(ok, "closed: the dashboard is drawn again", detail)
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
