-- ui/home.lua keeps a page's scroll across the page's own rebuild: a switch or a choice that asks for
-- a rebuild no longer puts a long page back at its top. The page node's `scrolled` records where the
-- pilot has the body, and `scrollTo`, asked on every pass, answers that place, so after the rebuild
-- the new body is put back once. What the old body reports while it is torn down is not taken; a page
-- too short to scroll after the rebuild is kept at its top; another page, or the same page opened
-- again, starts at its top; the help view over the page leaves the place alone; menus and a page
-- whose build failed get no scroll handling. Runs on the accounting stubs, which record the layout
-- instead of drawing it, so the firmware's side (callRefs asking `scrollTo`, a scroll reporting
-- through `scrolled`) is played here by calling the two functions the way EdgeTX does.
--   lua5.3 bin/ui/verify_page_scroll_keep.lua
local NAME = "page scroll keep"
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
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

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
-- A page reads once the flight controller has told its API version.
FC.replies[1] = { 0, 12, 9 }
Stubs.installTool()
-- The Telemetry page draws its groups from an accepted record.
for _, name in ipairs({ "telemetry_config", "rx_config" }) do
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/" .. name .. ".lua"))()
  FC.replies[api.command] = api.simulatorResponse
end

local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
Home.init({})
for _ = 1, 40 do Stubs.tick(); Home.run(0) end

local state = assert(find(Home.run, "state"), "home state missing")
local M = assert(find(Home.run, "M"), "home module table missing")
local ensure = assert(find(Home.run, "ensurePageRegistry"), "page registry loader missing")
state.initialLoad = false
state.hosted = false

ensure()
local registry = assert(find(Home.run, "PageRegistry"), "page registry missing")

local lastCtx
local function page(fail)
  return {
    build = function(ctx)
      lastCtx = ctx
      if fail then error("build failed on purpose") end
      for i = 1, 30 do
        ctx.children[#ctx.children + 1] = { type = "label", x = 0, y = i * 40, text = "row " .. i }
      end
    end,
    getHeaderActions = function() return {} end
  }
end
registry.byMenuId.test_long = page()
registry.byMenuId.test_other = page()
registry.byMenuId.test_broken = page(true)
-- The back handler looks a page up through get, which loads by menu id; these pages are not files.
local realGet = registry.get
registry.get = function(id) return rawget(registry.byMenuId, id) or realGet(id) end

local current = "test_long"
local root = false
local menu = state.menu
local realId, realRoot = menu.getCurrentMenuId, menu.isRoot
menu.getCurrentMenuId = function() return current end
menu.isRoot = function() return root end

-- The page node of the layout last built.
local function pageNode()
  local trees = Stubs.lvgl.trees
  for t = #trees, 1, -1 do
    local tree = trees[t]
    for i = 1, #tree do
      if type(tree[i]) == "table" and tree[i].type == "page" then return tree[i] end
    end
  end
end

-- The old body, torn down by lvgl.clear, may report a scroll back to the top on its way out: played
-- here on every clear, so a store of it would show.
local teardown = nil
local realClear = lvgl.clear
lvgl.clear = function()
  if teardown and teardown.scrolled then teardown.scrolled(nil, 0) end
  realClear()
end

-- EdgeTX creates the page object before its rows and asks its scrollTo right then
-- (LvglWidgetObjectBase::create calls callRefs): an ask that cannot scroll and reports nothing.
-- Played here on every build, so a restore that counted that ask would show.
local createAsks = 0
local realBuild = lvgl.build
lvgl.build = function(children)
  for _, node in ipairs(children) do
    if type(node) == "table" and node.type == "page" and node.scrollTo then
      node.scrollTo()
      createAsks = createAsks + 1
    end
  end
  return realBuild(children)
end

local function draw()
  teardown = pageNode()
  Stubs.lvgl.trees = {}
  M.buildUI()
  return pageNode()
end

-- What callRefs asks after the pass; nil when the node has no scrollTo.
local function asked(node)
  if not (node and node.scrollTo) then return nil end
  local x, y = node.scrollTo()
  equal(x, 0, "scrollTo answers x = 0")
  return y
end

-- A scroll of the body, as EdgeTX reports it; nothing where the node has no scrolled.
local function report(node, y)
  if node and node.scrolled then node.scrolled(nil, y) end
end

-- First open: the page starts at its top, and a scroll of the pilot's is followed, not pulled back.
local node = draw()
equal(type(node), "table", "the page is built with a page node")
equal(type(node and node.scrolled), "function", "the page node follows the body's scroll")
equal(asked(node), 0, "a page opened for the first time starts at its top")
report(node, 240)
equal(asked(node), 240, "a scroll the pilot made is where scrollTo answers: nothing pulls against it")
report(node, 360)
equal(asked(node), 360, "a further scroll is followed too")

-- The page's own rebuild (a switch's setter calling requestRebuild): the new body is put back.
lastCtx.requestRebuild()
node = draw()
equal(asked(node), 360, "after the page's own rebuild the body is asked back to where it was")
report(node, 360)
equal(asked(node), 360, "once there, the answer stays: the restore happens once")
equal(asked(node), 360, "and on the passes after it")

-- A rebuild that leaves less content: the bounded scroll ends short of the old place and reports it.
lastCtx.requestRebuild()
node = draw()
equal(asked(node), 360, "a shorter page is asked for the old place first")
report(node, 120)
equal(asked(node), 120, "and keeps where the bounded scroll ended")

-- A rebuild that leaves the page too short to scroll: nothing moves and nothing is reported.
lastCtx.requestRebuild()
node = draw()
equal(asked(node), 120, "a page too short to scroll is asked for the old place")
equal(asked(node), 120, "and on the next pass, in case the first ask came early")
equal(asked(node), 0, "and kept at its top from the third ask on, not asked every pass")
equal(asked(node), 0, "still at its top on the pass after")

-- The help view over the page is not the page: it gets no scroll handling and leaves the place alone.
report(node, 200)
lastCtx.openHelp("help text", "Help")
local help = draw()
equal(type(help), "table", "the help view is built with a page node (control)")
equal(help and help.scrollTo, nil, "the help view's node has no scrollTo")
equal(help and help.scrolled, nil, "the help view's node has no scrolled")
state.helpContent = nil
node = draw()
equal(asked(node), 200, "closing the help puts the page back where it was")
report(node, 200)

-- A rebuild the page asks to start at its top (another view of it: a list's next window, a row's
-- detail) does; the plain rebuild after it keeps the scroll again.
equal(type(lastCtx.requestRebuildAtTop), "function", "the page context offers requestRebuildAtTop")
if lastCtx.requestRebuildAtTop then lastCtx.requestRebuildAtTop() else lastCtx.requestRebuild() end
node = draw()
equal(asked(node), 0, "a rebuild asked for at the top starts at the top")
report(node, 160)
lastCtx.requestRebuild()
node = draw()
equal(asked(node), 160, "the next plain rebuild keeps the scroll again")
report(node, 160)

-- Back that the page takes for itself shows another view of it, which starts at its top.
local takeBack = true
registry.byMenuId.test_long.onBack = function() return takeBack end
state.backGestureActive, state.lastBackTick = false, 0
state.pendingBuildUI = false
if node and node.back then node.back() end
equal(state.pendingBuildUI, true, "Back taken by the page asks for a rebuild (control)")
node = draw()
equal(asked(node), 0, "Back taken by the page starts its new view at the top")
registry.byMenuId.test_long.onBack = nil
report(node, 200)

-- Reload reads the page afresh and starts at its top.
registry.byMenuId.test_long.onReload = function() return true end
local reload = find(M.buildUI, "onReload") or function() end
node = draw(); report(node, 220)
equal(asked(node), 220, "scrolled before the reload (control)")
reload()
node = draw()
equal(asked(node), 0, "a reload starts at the top")
registry.byMenuId.test_long.onReload = nil
report(node, 200)

-- Another page starts at its top, and so does the first page opened again.
current = "test_other"
node = draw()
equal(asked(node), 0, "another page starts at its top")
current = "test_long"
node = draw()
equal(asked(node), 0, "the same page opened again starts at its top")

-- A real page that shows another view of itself: Setup > Telemetry opens a sensor group from a row
-- of its group list, and that view starts at its top.
do
  current = "setup_telemetry_page"
  Stubs.lvgl.trees = {}
  M.buildUI()
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  local tel = pageNode()
  local opened = 0
  for _, child in ipairs(tel and tel.children or {}) do
    if opened == 0 and child.type == "button" and (child.text == nil or child.text == "") and child.press then
      state.pageScrollTop = false
      child.press()
      if state.pageScrollTop then opened = opened + 1 end
    end
  end
  equal(opened, 1, "Telemetry: opening a sensor group asks for a rebuild at the top")
end

-- The tool opened from the dashboard draws a page it has just opened on the pass after its build
-- (drawPendingPage); the scroll is followed there and kept across the page's own rebuild too.
do
  state.hosted = true
  current = "test_other"
  state.pendingBuildUI = false
  Stubs.lvgl.trees = {}
  M.buildUI()
  equal(pageNode(), nil, "hosted: the pass that builds the opened page shows the notice, no page yet (control)")
  Stubs.tick(); Home.run(0)
  local hostedNode = pageNode()
  equal(type(hostedNode), "table", "hosted: the next pass draws the page")
  equal(asked(hostedNode), 0, "hosted: the page drawn on the next pass starts at its top")
  report(hostedNode, 260)
  equal(asked(hostedNode), 260, "hosted: a scroll on the page drawn on the next pass is followed")
  lastCtx.requestRebuild()
  hostedNode = draw()
  equal(asked(hostedNode), 260, "hosted: the page's own rebuild keeps the scroll")
  state.hosted = false
end

-- A page whose build failed, and a menu, get no scroll handling.
current = "test_broken"
node = draw()
equal(type(node), "table", "a page whose build failed is still drawn with a page node (control)")
equal(node and node.scrollTo, nil, "a page whose build failed has no scrollTo")
current = "root"
root = true
node = draw()
equal(type(node), "table", "the root menu is built with a page node (control)")
equal(node and node.scrollTo, nil, "a menu has no scrollTo")

lvgl.clear = realClear
lvgl.build = realBuild
equal(createAsks > 0, true, "the create-time ask was played (control)")
registry.get = realGet
menu.getCurrentMenuId, menu.isRoot = realId, realRoot

print(string.format("%s: %d checks, %d failures", NAME, checks, failures))
if failures > 0 then os.exit(1) end
