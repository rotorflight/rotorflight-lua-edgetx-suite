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
-- functions of the controls on screen are called, as EdgeTX does, and the first that raises is kept.
--
-- What is checked, on Alignment and on Model:
--   open     control: the page is up, its controls answer;
--   dropped  the tool fails, is given up at the instruction limit, or goes to the background: behind
--            that very call nothing on the screen raises, the page's controls are gone, and the
--            dashboard is drawn again;
--   stop     the drop itself is stopped, at one point after the other: still nothing on the screen
--            raises, and the dashboard is drawn again;
--   torn     the drop is stopped at every instruction up to the release of the pages: the pages are released all
--            the same, the tool's loader is gone, and its client is off the MSP queue;
--   left     the pass that leaves the page is stopped, at one point after the other: nothing raises,
--            and the next screen is drawn on a later pass;
--   closed   an orderly close keeps its closing screen until the dashboard is drawn;
--   closing  the pass that starts the close is stopped, at one point after the other: nothing raises,
--            and the close ends with the dashboard drawn.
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
-- One widget call and nothing behind it, for the calls that are stopped.
local refreshOnce
-- The first error of a control behind any pass since it was last set to nil.
local raisedBehind
-- Trees handed to the radio so far; the stub's own list is emptied by every clear.
local builds = 0

local function askBehind()
  local _, _, first = askScreen()
  raisedBehind = raisedBehind or first
end

local function onScreen(text)
  local found, seen = false, {}
  local function walk(node)
    if type(node) ~= "table" or seen[node] then return end
    seen[node] = true
    if node.text == text then found = true end
    for _, value in pairs(node) do walk(value) end
  end
  for i = 1, #Stubs.lvgl.trees do walk(Stubs.lvgl.trees[i]) end
  return found
end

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
  local build = _G.lvgl.build
  _G.lvgl.build = function(...)
    builds = builds + 1
    return build(...)
  end
  raisedBehind = nil
  Entry = assert(loadfile(ROOT .. "/src/widgets/rfsuite/main.lua"))()
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences.dashboard = widget.preferences.dashboard or {}
  widget.preferences.dashboard.standby_intro_seen = true
  refreshOnce = function()
    Stubs.tick()
    Entry.refresh(widget, 0, nil)
  end
  local function pass()
    refreshOnce()
    askBehind()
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
-- widget call at the instruction limit. Answers whether the stop came before `fn` was through, and any
-- other error `fn` ended with.
local function stoppedAt(count, fn)
  local came = false
  local ok, err = pcall(function()
    debug.sethook(function()
      debug.sethook()
      came = true
      error("CPU limit", 0)
    end, "", count)
    fn()
    debug.sethook()
  end)
  debug.sethook()
  return came, not ok and not (came and err == "CPU limit") and tostring(err) or nil
end

-- Every instruction at first, where the order of clear and release is decided, then in steps.
local function nextCount(count, fine, step)
  return count + (count < fine and 1 or step)
end

-- Passes until the dashboard has been built anew and nothing is pending. `keep`, where given, has to be
-- on the screen until then.
local function drawnAgain(widget, pass, keep)
  local before = builds
  for i = 1, 60 do
    if keep ~= nil and builds == before and not onScreen(keep) then return false, "the screen is gone before" end
    pass()
    if raisedBehind ~= nil then return false, raisedBehind end
    if widget._toolHost == nil and widget.built == true and widget._job == nil and builds > before
        and #Stubs.lvgl.trees > 0 then
      return true, i .. " passes"
    end
  end
  return false, "not within 60 passes"
end

local function reopened(widget, pass, page)
  if not ToolHost.request(widget, page) then return nil, nil, "the tool was refused" end
  for _ = 1, 30 do pass() end
  local host = widget._toolHost
  local state = host and host.home and find(host.home.run, "state") or nil
  if state == nil or state.activePageMenuId ~= page or #Stubs.lvgl.trees == 0 then
    return nil, nil, "the page did not open again"
  end
  return host, state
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
    askBehind()
  end },
}

local PAGES = { "setup_alignment_page", "setup_model_page" }
local CLOSING = "Closing RFSuite..."

for _, page in ipairs(PAGES) do
  for _, drop in ipairs(DROPS) do
    local tag = page .. ", " .. drop[1]
    local widget, pass, host, state = toolOn(page)
    local asked = askScreen()
    check(state ~= nil and state.activePageMenuId == page and asked > 20 and raisedBehind == nil,
      tag .. ": open -- the page is up and its controls answer", raisedBehind or asked)
    local left = Stubs.lvgl.trees[1]
    drop[2](host, pass, widget)
    check(widget._toolHost == nil, tag .. ": dropped")
    check(raisedBehind == nil, tag .. ": dropped -- nothing on the screen raises behind the call", raisedBehind)
    check(Stubs.lvgl.trees[1] ~= left, tag .. ": dropped -- the page's controls are gone")
    raisedBehind = nil
    local ok, detail = drawnAgain(widget, pass)
    check(ok, tag .. ": dropped -- the dashboard is drawn again", detail)
    Stubs.releaseCard()
  end
end

-- One stop after the other: `act(host, state, widget, count)` runs the stopped call and answers
-- what stoppedAt did; `settle` runs on from there and answers whether all is well again.
local function sweep(page, what, fine, step, act, settle)
  local widget, pass, host, state = toolOn(page)
  local stops, bad, count = 0, raisedBehind, 1
  while bad == nil do
    local came, other = act(host, state, widget, count)
    askBehind()
    bad = other or raisedBehind
    if bad == nil then
      local ok, detail = settle(widget, pass, state)
      if not ok then bad = detail end
    end
    if bad ~= nil or not came then break end
    stops = stops + 1
    if widget._toolHost ~= nil then ToolHost.abandon(widget, "next stop") end
    host, state, bad = reopened(widget, pass, page)
    if bad == nil then count = nextCount(count, fine, step) end
  end
  check(stops > fine and bad == nil, page .. ": " .. what,
    bad and (bad .. ", stopped after " .. count) or (stops .. " stops"))
  Stubs.releaseCard()
end

-- The drop, stopped at every instruction before it has come to the pages. EdgeTX stops a call once and the rest of it
-- runs on, so what it owes has to be done behind that very call; stopped before it has touched anything, the next one does it.
local function tornDown(page)
  local widget, pass, host, state = toolOn(page)
  local clients = _G.rfsuite.require("tasks/msp/runtime.lua").getState().clients
  local stops, bad, count, reached = 0, nil, 0, false
  repeat
    count = count + 1
    local load, trees = host.loader, #Stubs.lvgl.trees
    local real, begun = host.home.releasePages, false
    host.home.releasePages = function() begun = true real() end
    local module, closed = find(host.home.run, "getActivePageModule")(), 0
    local onClose = module.onClose
    module.onClose = function(...) closed = closed + 1 return onClose(...) end
    if load == nil or _G.loadScript ~= load or clients.tool ~= true or state.activePageMenuId ~= page then
      bad = "the tool was not whole before the drop (control)"
      break
    end
    local came = false
    pcall(function()
      debug.sethook(function()
        debug.sethook()
        came, reached = true, begun
        error("CPU limit", 0)
      end, "", count)
      ToolHost.abandon(widget, "stopped drop")
      debug.sethook()
    end)
    debug.sethook()
    if not came then bad = "the drop never came to its pages (control)" break end
    if not reached then
      stops = stops + 1
      if widget._toolHost ~= nil then
        if begun or #Stubs.lvgl.trees ~= trees then bad = "half dropped, and the tool still there" break end
        ToolHost.abandon(widget, "drop again")
      end
      if closed ~= 1 or state.activePageMenuId ~= nil then bad = "the page was closed " .. closed .. " times"
      elseif host.loader ~= nil or _G.loadScript == load then bad = "the tool's loader is still in place"
      elseif clients.tool ~= nil then bad = "the tool is still on the MSP queue" end
      if bad ~= nil then break end
      local ok, detail = drawnAgain(widget, pass)
      if not ok then bad = detail break end
      host, state, bad = reopened(widget, pass, page)
    end
  until reached or bad ~= nil
  check(stops > 15 and bad == nil, page .. ": torn -- a drop stopped before the pages still lets everything go",
    bad and (bad .. ", stopped after " .. count) or (stops .. " stops"))
  Stubs.releaseCard()
end

-- A clear that raises on its own account, each time: the page is closed and the rest let go all the same.
do
  local widget, _, host = toolOn(PAGES[1])
  local load, clear, closed = host.loader, _G.lvgl.clear, 0
  local module = find(host.home.run, "getActivePageModule")()
  local onClose = module.onClose
  module.onClose = function(...) closed = closed + 1 return onClose(...) end
  _G.lvgl.clear = function() error("no screen", 0) end
  local ok, err = pcall(ToolHost.abandon, widget, "no screen")
  _G.lvgl.clear = clear
  check(ok and closed == 1 and _G.loadScript ~= load and _G.rfsuite.require("tasks/msp/runtime.lua").getState().clients.tool == nil,
    "torn -- a clear that fails keeps neither the page nor the loader nor the MSP client", err or closed)
  Stubs.releaseCard()
end

for _, page in ipairs(PAGES) do
  tornDown(page)

  sweep(page, "stop -- a stopped drop leaves nothing that raises", 150, 97, function(_, _, widget, count)
    return stoppedAt(count, function() ToolHost.abandon(widget, "stopped drop") end)
  end, function(widget, pass)
    -- Stopped before it began, the drop is made on the next call.
    if widget._toolHost ~= nil then ToolHost.abandon(widget, "drop again") end
    return drawnAgain(widget, pass)
  end)

  local released = 0
  sweep(page, "left -- a stopped change of page leaves nothing that raises", 20, 97, function(host, state, _, count)
    -- Not the page the tool was opened on, which Back would close the tool from.
    state.landingMenuId = nil
    find(host.home.run, "leaveCurrentPage")(false)
    local came, other = stoppedAt(count, refreshOnce)
    if came and #Stubs.lvgl.trees == 0 then released = released + 1 end
    return came, other
  end, function(widget, pass, state)
    widget._cpuBackoffUntil = nil
    for i = 1, 40 do
      pass()
      if raisedBehind ~= nil then return false, raisedBehind end
      if #Stubs.lvgl.trees > 0 and state.sceneBuildOwed ~= true and state.pendingBuildUI ~= true
          and state.pendingLayout == nil and state.activePageMenuId ~= page then
        return true, i
      end
    end
    return false, "the next screen was not drawn"
  end)
  check(released > 0, page .. ": left -- some stops came between the clear and the next screen", released)

  sweep(page, "closing -- a stopped start of the close leaves nothing that raises", 20, 5, function(host, _, _, count)
    host.home.requestClose()
    return stoppedAt(count, refreshOnce)
  end, function(widget, pass)
    widget._cpuBackoffUntil = nil
    return drawnAgain(widget, pass)
  end)

  -- The tool's own closing sequence, not stopped.
  local widget, pass, host = toolOn(page)
  host.home.requestClose()
  for _ = 1, 60 do
    pass()
    if widget._toolHost == nil then break end
  end
  check(widget._toolHost == nil and raisedBehind == nil, page .. ": closed -- the closing sequence ends", raisedBehind)
  local ok, detail = drawnAgain(widget, pass, CLOSING)
  check(ok, page .. ": closed -- its closing screen stays until the dashboard is drawn", detail)
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
