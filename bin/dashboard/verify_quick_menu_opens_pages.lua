-- The pages of the suite in the dashboard's quick menu, opened for real. Offline, from the repository root:
--
--   lua5.3 bin/dashboard/verify_quick_menu_opens_pages.lua [--verbose]
--   lua5.3 bin/dashboard/verify_quick_menu_opens_pages.lua --self-test   proves the checks can go red
--
-- verify_quick_menu_targets.lua asks the menu alone, with a tool that only notes what it was asked for. Here
-- the tool is the real one, and it judges a page by its own menu once more: a page the quick menu offers and
-- the tool refuses would close again under the pilot's finger. The real dashboard, quick menu and tool, on the
-- stub radio and the scripted flight controller of bin/accounting/stubs. Checked:
--
--   * every page of menu_targets.lua opens on itself, and the back key there leads to the dashboard;
--   * the Tune Advisor, which needs MSP API 12.0.10, in both styles of the menu: connected, not connected,
--     firmware too old, armed before the press, armed while the page is open;
--   * a link lost while a page is open closes it, and the tool with it.
--
-- No pixels, hardware or timing are measured. Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local verbose, selfTest = false, false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then
    verbose = true
  elseif arg[i] == "--self-test" then
    selfTest = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_quick_menu_opens_pages.lua [--verbose | --self-test]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR = "src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

local CORE = "/SCRIPTS/RFSUITE/core/"
local ADVISOR = "flight_tuning_tune_advisor_page"
local MSP_API_VERSION = 1

local checks, failures, quiet = 0, 0, false
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not quiet then print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "")) end
  elseif verbose then
    print("ok   " .. label)
  end
end

-- ---------------------------------------------------------------------------
-- The world
-- ---------------------------------------------------------------------------

local widget, Views, Menu, frameId, armed, linked

local function pass(event)
  Stubs.tick()
  if linked then
    Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 100, -60
    frameId = (frameId + 1) & 0xFF
    Stubs.pushFrame(0x88, { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, armed })
  end
  widget.refresh(widget, event, nil)
end

local function run(n, event, stop)
  for i = 1, n do
    pass(event)
    if stop and stop() then return i end
  end
  return nil
end

--- A dashboard at full screen with `page` in its quick menu. `minor`: the flight controller reports MSP API
--- 12.0.<minor>, nil: there is none. `fault`: { file, from, to }, for the self-test.
local function newWorld(style, page, minor, fault)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId, armed, linked = 0, 0, minor ~= nil
  if linked then FC.replies[MSP_API_VERSION] = { 0, 12, minor } else _G.getRSSI = function() return 0, 45, 42 end end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  local publish = _G.setTelemetryValue
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  if fault then
    local load_ = _G.loadScript
    _G.loadScript = function(path, mode)
      if path ~= CORE .. fault[2] then return load_(path, mode) end
      local f = assert(io.open("src/rfsuite/" .. fault[2], "rb"))
      local text = string.gsub(f:read("a"), "\r\n", "\n")
      f:close()
      local at, last = string.find(text, fault[3], 1, true)
      assert(at and not string.find(text, fault[3], last + 1, true), "the planted fault has no single place: " .. fault[3])
      return assert(load(string.sub(text, 1, at - 1) .. fault[4] .. string.sub(text, last + 1), "@" .. path))
    end
  end
  widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 480 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.general = widget.preferences.general or {}
  widget.preferences.general.menu_style = style
  widget.preferences.dashboard = widget.preferences.dashboard or {}
  widget.preferences.dashboard.standby_intro_seen = true
  widget.preferences.dashboard.quick_menu = "tool," .. page
  run(400, nil)
  assert((_G.rfsuite.session.mcu_id ~= nil) == linked, "the connection is not the one asked for")
  Views = assert(_G.rfsuite.require("widgets/dashboard/views.lua"))
  Menu = assert(_G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua"))
  run(5, 0)
end

local function menuUp()
  Views.navigate(widget, "openView:menu")
  assert(run(60, 0, function()
    local roll = Views.topRoll(widget)
    return widget.built == true and widget._job == nil and (widget.preferences.general.menu_style ~= "rotary" or (roll and roll.levels))
  end), "the quick menu did not come up")
end

--- What the menu makes of `page`, and its press where it has one: "offered", "grey", "hidden" (in the list and
--- left out of the drawing) or "absent". The rotary press is the wheel's own, on the row turned to the middle.
local function offer(page)
  local entry = nil
  for _, one in ipairs(Menu.entries(widget)) do if one.id == page then entry = one end end
  if entry == nil then return "absent" end
  if widget.preferences.general.menu_style == "rotary" then
    local list = _G.rfsuite.require("widgets/dashboard/menu_roll_sources.lua").quick(widget, Menu.entries(widget),
      function(_, fallback) return fallback end)
    local roll = Views.topRoll(widget)
    local level = roll.levels[roll.base]
    for i, row in ipairs(level.rows) do
      if row.id == page then
        local press = function()
          level.index = i
          _G.rfsuite.require("widgets/dashboard/menu_roll.lua").press(widget)
        end
        if list.off(row) then return "grey", press, list.reason(row) end
        return "offered", press
      end
    end
    return "absent"
  end
  -- The card: a button, and behind it the label with the entry's name.
  local press = nil
  for _, tree in ipairs(Stubs.lvgl.trees) do
    for _, node in ipairs(tree) do
      if node.type == "button" then press = node.press end
      if node.type == "label" and node.text == entry.title and press ~= nil then return "offered", press end
    end
  end
  return "hidden"
end

local function toolState()
  local host = widget._toolHost
  if host == nil or host.phase ~= "run" then return nil end
  for i = 1, 250 do
    local name, value = debug.getupvalue(host.home.run, i)
    if name == nil then return nil end
    if name == "state" then return value end
  end
end

--- The page the tool stands on, its scene built; nil while it is not up or not open, and where the page
--- could not be built and the tool shows an error in its place.
local function standsOn()
  local state = toolState()
  if state == nil or state.menu == nil or state.isClosing or state.pendingBuildUI or state.sceneBuildOwed
    or state.pageBuildFailed ~= nil then return nil end
  return state.menu.getCurrentMenuId()
end

local function dashboardBack()
  return widget._toolHost == nil and widget.built == true and widget._job == nil
end

local function opensAndCloses(page, press, label)
  press()
  check(run(40, 0, function() return standsOn() == page end) ~= nil, label .. " opens", standsOn() or (widget._toolHost and widget._toolHost.phase) or "closed")
  run(30, 0)
  check(standsOn() == page, label .. " stays open", standsOn())
  pass(_G.EVT_VIRTUAL_EXIT)
  check(run(60, 0, dashboardBack) ~= nil, label .. ": the back key leads to the dashboard")
end

-- ---------------------------------------------------------------------------
-- The cases
-- ---------------------------------------------------------------------------

-- The link goes while a page is open: the visit ends with it, whether the page needs the flight controller or not.
local function lostLink()
  for _, page in ipairs({ ADVISOR, "settings_general_page" }) do
    newWorld("card", page, 10)
    menuUp()
    local how, press = offer(page)
    check(how == "offered", "lost link, control: " .. page .. " is offered", how)
    if press then press() end
    check(run(40, 0, function() return standsOn() == page end) ~= nil, "lost link, control: " .. page .. " is open")
    linked = false
    _G.getRSSI = function() return 0, 45, 42 end
    check(run(150, 0, dashboardBack) ~= nil, "lost link: " .. page .. " closes, and the tool with it", standsOn())
  end
end

local function everyPage(fault)
  newWorld("card", ADVISOR, 10, fault)
  local pages = _G.rfsuite.require("widgets/dashboard/menu_targets.lua").pages
  check(#pages > 15, "control: the pages of the quick menu are there", #pages)
  for _, page in ipairs(pages) do
    widget.preferences.dashboard.quick_menu = "tool," .. page.id
    menuUp()
    local how, press = offer(page.id)
    check(how == "offered", page.menuId .. " is offered", how)
    if press then opensAndCloses(page.menuId, press, page.menuId) end
    -- Whatever a failed check left open does not stand in the way of the next page.
    if widget._toolHost ~= nil then
      run(200, nil, dashboardBack)
      run(5, 0)
    end
  end
end

local function advisor(style, fault)
  local name = "Tune Advisor, " .. style .. ": "
  local function refused(label)
    Views.navigate(widget, "openTool:" .. ADVISOR)
    check(widget._toolHost == nil, name .. label .. ", nothing opens it")
  end

  newWorld(style, ADVISOR, 10, fault)
  menuUp()
  local how, press = offer(ADVISOR)
  check(how == "offered", name .. "connected, it is offered", how)
  if press then opensAndCloses(ADVISOR, press, name .. "connected, it") end

  menuUp()
  how, press = offer(ADVISOR)
  check(how == "offered", name .. "back from the page, it is offered", how)
  armed = 1
  run(30, 0)
  check(widget.state.armed == true, name .. "control: armed")
  if press then press() end
  check(run(10, 0, function() return widget._toolHost ~= nil end) == nil, name .. "armed before the press, it does not open")
  refused("armed")
  armed = 0
  run(60, 0)

  menuUp()
  how, press = offer(ADVISOR)
  check(how == "offered", name .. "disarmed again, it is offered again", how)
  if press then
    press()
    check(run(40, 0, function() return standsOn() == ADVISOR end) ~= nil, name .. "disarmed again, it opens")
    armed = 1
    check(run(100, 0, dashboardBack) ~= nil and widget.state.armed == true, name .. "armed on the page, the dashboard is back")
  end

  newWorld(style, ADVISOR, nil, fault)
  menuUp()
  local reason
  how, press, reason = offer(ADVISOR)
  check(how == (style == "rotary" and "grey" or "hidden"), name .. "not connected, it cannot be pressed", how)
  if style == "rotary" then check(reason == "Needs the flight controller", name .. "and the row says why", reason) end
  if press then press() end
  check(run(10, 0, function() return widget._toolHost ~= nil end) == nil, name .. "not connected, a press does not open it")
  refused("not connected")

  newWorld(style, ADVISOR, 9, fault)
  menuUp()
  check(offer(ADVISOR) == "absent", name .. "firmware too old, it is not in the menu", (offer(ADVISOR)))
  refused("firmware too old")
end

if not selfTest then
  everyPage(nil)
  lostLink()
  advisor("card", nil)
  advisor("rotary", nil)
  Stubs.releaseCard()
  print(string.format("verify_quick_menu_opens_pages: %d checks, %d failures", checks, failures))
  os.exit(failures == 0 and 0 or 1)
end

local FAULTS = {
  { everyPage, "ui/home.lua", "if pages and pages[1] and not seen[opens] then", "if pages and pages[14] and not seen[opens] then" },
  { everyPage, "ui/home.lua", "      path[#path] = nil\n    end\n  end\n  return false", "    end\n  end\n  return false" },
  { advisor, "widgets/dashboard/menu_tree.lua", "if row.needsFc == true and not M.connected() then return \"fc\" end\n"
    .. "  -- A version gate holds whether or not a board has answered: unknown is not passed.\n"
    .. "  if not M.versionPassed(row) then return \"fc\" end\n", "" },
  { advisor, "widgets/dashboard/menu_tree.lua", "if not exists(widget, entry) then", "if false then" },
  { advisor, "widgets/dashboard/menu_roll_sources.lua", "if entry.page ~= nil then return Tree.why(widget, entry.page) end", "", "rotary" },
  { advisor, "widgets/dashboard/tool_host.lua", "if not host.closing and (event == nil or modelArmed()) then", "if not host.closing and event == nil then" },
}
quiet = true
local missed = 0
for i, fault in ipairs(FAULTS) do
  checks, failures = 0, 0
  local ok, err
  if fault[1] == advisor then ok, err = pcall(advisor, fault[5] or "card", fault) else ok, err = pcall(everyPage, fault) end
  if failures == 0 then
    missed = missed + 1
    print("NOT SEEN fault " .. i .. " in " .. fault[2] .. (ok and "" or (": " .. tostring(err))))
  elseif verbose then
    print("seen fault " .. i .. " (" .. failures .. " of " .. checks .. ")")
  end
end
Stubs.releaseCard()
print(string.format("verify_quick_menu_opens_pages self-test: %d planted faults, %d not seen", #FAULTS, missed))
os.exit(missed == 0 and 0 or 1)
