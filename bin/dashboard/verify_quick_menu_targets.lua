-- Checks the pages of the suite in the dashboard's quick menu, offline, with desktop Lua 5.3, from the
-- repository root:
--
--   lua5.3 bin/dashboard/verify_quick_menu_targets.lua
--   lua5.3 bin/dashboard/verify_quick_menu_targets.lua --self-test
--
-- What is REAL, loaded from the tree: widgets/dashboard/quick_menu_order.lua, menu_targets.lua,
-- menu_tree.lua, fullscreen_menu.lua, views.lua, menu_roll_sources.lua, menu_look.lua, and the
-- settings page with app/pages/settings/common.lua. What is STUBBED: the firmware's drawing, the hosted
-- tool (it records which page it was asked for), the rolling menu's drawing, and the choice control
-- (recorded instead of drawn).
--
-- --self-test plants one fault at a time in the sources and wants the checks to see each.

local SRC = "src/rfsuite/"
local selfTest = arg[1] == "--self-test"
if arg[1] ~= nil and not selfTest then
  io.stderr:write("usage: lua5.3 bin/dashboard/verify_quick_menu_targets.lua [--self-test]\n")
  os.exit(2)
end

local mutant = nil          -- { file, from, to }
local quiet = false
local failures, checks = 0, 0
local function check(ok, label, got)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  if not quiet then print("FAIL " .. label .. (got ~= nil and (": got " .. tostring(got)) or "")) end
end
local function same(got, want, label)
  check(got == want, label, tostring(got) .. ", wanted " .. tostring(want))
end

local texts = {}
local function source(path)
  local text = texts[path]
  if text == nil then
    local handle = assert(io.open(path, "rb"))
    text = string.gsub(handle:read("a"), "\r\n", "\n")
    handle:close()
    texts[path] = text
  end
  if mutant ~= nil and path == SRC .. mutant.file then
    local at, last = string.find(text, mutant.from, 1, true)
    assert(at ~= nil, "the fault's place is gone from " .. mutant.file .. ": " .. mutant.from)
    text = string.sub(text, 1, at - 1) .. mutant.to .. string.sub(text, last + 1)
  end
  return text
end

local loaded, asked = {}, {}
local failing = nil
_G.loadScript = function(path)
  if failing ~= nil and string.find(path, failing, 1, true) then return nil end
  loaded[string.gsub(path, "^" .. SRC, "")] = true
  return load(source(path), "@" .. path)
end
_G.getTime = function() return 0 end
_G.LCD_W, _G.LCD_H = 800, 480
_G.lcd = { sizeText = function(s, font) return #s * 10, font == _G.MIDSIZE and 36 or 20 end, RGB = function(r) return r end, exitFullScreen = function() end }
for i, name in ipairs({ "CENTER", "LEFT", "RIGHT", "SMLSIZE", "MIDSIZE", "DBLSIZE", "WHITE", "BLACK" }) do _G[name] = i end

local function world(style, quickMenu)
  loaded, asked = {}, {}
  local modules = {}
  _G.rfsuite = { paths = { core = string.sub(SRC, 1, -2), user = "/nowhere" }, session = {}, modules = modules }
  modules["widgets/dashboard/tool_host.lua"] = { request = function(_, page, visit)
    asked[#asked + 1] = tostring(page) .. (visit and " visit" or "")
    return true
  end }
  local requireReal = function(path)
    if modules[path] == nil then
      local chunk, err = _G.loadScript(SRC .. path)
      if chunk == nil and failing ~= nil then return nil end      -- as lib/require.lua answers, and keeps nothing
      modules[path] = assert(chunk, err)()
    end
    return modules[path]
  end
  modules["widgets/dashboard/menu_roll.lua"] = {
    place = function() return {} end, openNext = function(_, _, open) open() end, renderKey = function() return "" end,
    build = function() end,
  }
  _G.rfsuite.require = requireReal
  local widget = {
    zone = { x = 0, y = 0, w = 800, h = 480 }, connectionReady = true, state = { armed = false },
    preferences = { general = { menu_style = style }, dashboard = { quick_menu = quickMenu } },
  }
  return widget, requireReal("widgets/dashboard/fullscreen_menu.lua"), requireReal("widgets/dashboard/views.lua"), requireReal
end

local function connect(version)
  _G.rfsuite.session.fblConnected = version ~= nil
  _G.rfsuite.session.apiVersion = version
end

local function idsOf(entries)
  local ids = {}
  for i = 1, #entries do ids[i] = entries[i].id end
  return table.concat(ids, " ")
end

local function buttons(Menu, widget)
  local nodes, press, texts, at = {}, {}, {}, {}
  Menu.build(nodes, widget)
  for i = 1, #nodes do
    if nodes[i].type == "button" and nodes[i].y > 60 then
      press[#press + 1] = nodes[i].press
      at[#at + 1] = nodes[i].x .. "," .. nodes[i].y
    end
    if nodes[i].type == "label" then texts[nodes[i].text] = true end
  end
  return press, texts, table.concat(at, " ")
end

local PIDS, GOVERNOR, GENERAL, ADVISOR =
  "flight_tuning_pids_page", "flight_tuning_governor_page", "settings_general_page", "flight_tuning_tune_advisor_page"

local function menuCases()
  -- A menu without a page reads nothing of the suite's menu.
  local widget, Menu, Views = world("card", "tool,erase_blackbox")
  connect("12.0.10")
  same(idsOf(Menu.entries(widget)), "tool erase_blackbox", "a menu without a page")
  check(loaded["widgets/dashboard/menu_targets.lua"] == nil and loaded["widgets/dashboard/menu_tree.lua"] == nil,
    "a menu without a page loads neither the pages nor the suite's menu")

  -- An entry of an earlier build is no reason to read the list of pages either.
  widget, Menu, Views = world("card", "tool,battery_profile")
  connect("12.0.10")
  same(idsOf(Menu.entries(widget)), "tool", "a list saved by an earlier version")
  check(loaded["widgets/dashboard/menu_targets.lua"] == nil, "and it does not load the pages")

  -- The list of pages cannot be read: the pilot's menu without the page, never the default one; read again.
  widget, Menu, Views = world("card", PIDS)
  connect("12.0.10")
  failing = "menu_targets.lua"
  same(idsOf(Menu.entries(widget)), "", "the pages do not load")
  failing = nil
  same(idsOf(Menu.entries(widget)), PIDS, "and are there with the next build")

  -- Nor is what was judged meanwhile kept: a list that names no page of this build is the default menu again.
  local DEFAULT = "erase_blackbox inflight_tuning battery_pick tool"
  widget, Menu = world("card", "removed_page")
  connect("12.0.10")
  failing = "menu_targets.lua"
  same(idsOf(Menu.entries(widget)), "", "a list of unknown pages while the pages do not load")
  failing = nil
  same(idsOf(Menu.entries(widget)), DEFAULT, "a list of unknown pages, once the pages load")

  -- The same for the file that reads the pages: the pilot's menu without the page, and with it the next time.
  widget, Menu = world("card", "tool," .. PIDS)
  connect("12.0.10")
  failing = "menu_tree.lua"
  same(idsOf(Menu.entries(widget)), "tool", "the suite's menu does not load")
  failing = nil
  same(idsOf(Menu.entries(widget)), "tool " .. PIDS, "the suite's menu loads the next time")
  widget, Menu = world("card", PIDS)
  connect("12.0.10")
  failing = "menu_tree.lua"
  same(idsOf(Menu.entries(widget)), "", "only pages, and the suite's menu does not load: not the default menu")
  failing = nil
  same(idsOf(Menu.entries(widget)), PIDS, "only pages, and the suite's menu loads the next time")
  widget, Menu, Views = world("card", PIDS)
  connect("12.0.10")

  -- A theme that hands the menu's own entries back keeps the pages.
  same(idsOf(Menu.coreList(widget, Menu.entries(widget))), PIDS, "a theme's list keeps a page")

  -- The pilot's order, a page among the menu's own entries; an unknown id leaves no gap.
  widget, Menu, Views = world("card", "tool," .. PIDS .. ",no_such_page," .. GOVERNOR .. ",flight_log")
  connect("12.0.10")
  same(idsOf(Menu.entries(widget)), "tool " .. PIDS .. " " .. GOVERNOR .. " flight_log", "the pilot's order")
  same(Menu.entry(widget, GOVERNOR).detail, "@i18n(app.modules.flight_tuning.name)@", "GOVERNOR says where it stands")
  same(Menu.entry(widget, PIDS).detail, nil, "PIDs needs no more than its name")
  local press, texts, at = buttons(Menu, widget)
  same(#press, 4, "all four are drawn")
  same(at, "15,80 407,80 15,180 407,180", "row by row, without a gap")
  check(texts["@i18n(app.modules.flight_tuning.name)@"] == true, "the card shows the area under the name")
  local nodes, name, below = {}, nil, nil
  Menu.build(nodes, widget)
  for i = 1, #nodes do
    if nodes[i].text == "@i18n(app.modules.governor.name)@" then name = nodes[i] end
    if nodes[i].text == "@i18n(app.modules.flight_tuning.name)@" then below = nodes[i] end
  end
  local lineH = select(2, _G.lcd.sizeText("Ag", name.font))
  check(below.y >= name.y + lineH, "and clear of it", below.y .. " under " .. name.y .. " + " .. lineH)
  press[2]()
  same(asked[1], PIDS .. " visit", "the card opens the page itself, as a visit")
  Views.navigate(widget, "openTool:flight_log")
  same(#asked, 1, "an action names a page by its menu id, nothing else")

  -- Firmware too old while connected: the page is not there, and leaves no gap.
  widget, Menu = world("card", ADVISOR .. ",tool")
  connect("12.0.9")
  same(idsOf(Menu.entries(widget)), "tool", "a page the firmware is too old for")

  -- Only pages, and no flight controller: the pilot's menu still, never the default one.
  widget, Menu, Views = world("card", PIDS .. "," .. GENERAL)
  connect(nil)
  same(idsOf(Menu.entries(widget)), PIDS .. " " .. GENERAL, "only pages, not connected")
  press = buttons(Menu, widget)
  same(#press, 1, "not connected, the card shows the page that needs no flight controller")
  Views.navigate(widget, "openTool:" .. PIDS)
  same(#asked, 0, "not connected, a page that needs the flight controller does not open")
  Views.navigate(widget, "openTool:" .. GENERAL)
  same(asked[1], GENERAL .. " visit", "not connected, a page that needs none opens")

  -- Armed: nothing is drawn, a press on what still stands does nothing, no page opens.
  widget, Menu, Views = world("card", PIDS .. "," .. GENERAL)
  connect("12.0.10")
  press = buttons(Menu, widget)
  widget.state.armed = true
  for i = 1, #press do press[i]() end
  Views.navigate(widget, "openTool:" .. GENERAL)
  same(#asked, 0, "armed, no page opens")
  same(#(buttons(Menu, widget)), 0, "armed, no page is drawn")

  -- A page that carries no mark is refused, whoever asks.
  widget, Menu, Views = world("card", nil)
  connect("12.0.10")
  Views.navigate(widget, "openTool:setup_ports_page")
  same(#asked, 0, "a page without the mark does not open")
  Views.navigate(widget, "openTool:tools_flight_log_page")
  same(asked[1], "tools_flight_log_page", "the Flight Log opens as before")
end

local function rollCases()
  local widget, Menu, Views, requireReal = world("rotary", PIDS .. "," .. GOVERNOR .. "," .. GENERAL)
  local Sources = requireReal("widgets/dashboard/menu_roll_sources.lua")
  local t = function(_, fallback) return fallback end
  local function describe() return Sources.quick(widget, Menu.entries(widget), t) end
  connect("12.0.10")
  local quick = describe()
  local rows = quick.rows()
  same(rows[1].id .. " " .. rows[2].id .. " " .. rows[3].id, PIDS .. " " .. GOVERNOR .. " " .. GENERAL, "the roll's rows")
  same(quick.off(rows[1]), false, "connected, the page can be pressed")
  same(quick.sub(rows[2]), "@i18n(app.modules.flight_tuning.name)@", "the roll shows the area under the name")
  check(string.find(quick.icon(rows[1]), "flight_tuning_pids_icon.png", 1, true) ~= nil, "the page's own picture", quick.icon(rows[1]))
  quick.act({ rows[1] }, {})
  same(asked[1], PIDS .. " visit", "the roll opens the page as a visit that returns")
  connect(nil)
  rows = describe().rows()
  same(#rows, 3, "not connected, the rows stay")
  same(quick.off(rows[1]), true, "not connected, a page that needs the flight controller is grey")
  same(quick.reason(rows[1]), "Needs the flight controller", "and says why")
  same(quick.off(rows[3]), false, "a page that needs none is not")
  widget.state.armed = true
  same(quick.reason(rows[3]), "Not while armed", "armed, every row is grey")
end

-- Calls `run`, stopped at its instruction `at` as by the instruction limit; answers whether it came that far.
local function stoppedAt(at, run)
  local counted, stopped = 0, false
  pcall(function()
    debug.sethook(function()
      counted = counted + 1
      if counted == at then
        debug.sethook()
        stopped = true
        error("CPU limit", 0)
      end
    end, "", 1)
    run()
    debug.sethook()
  end)
  debug.sethook()
  return stopped
end

local function pageCases()
  local _, _, _, _ = world("card", nil)
  local combos = {}
  _G.rfsuite.modules = {}
  local realLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, -15) == "ui/controls.lua" then
      return function()
        return { appendComboSelect = function(_, _, _, _, label, options, value, onSelect, opts)
          combos[#combos + 1] = { label = label, options = options, value = value, set = onSelect, help = opts and opts.helpText,
            width = opts and opts.comboW }
          return 40
        end }
      end
    end
    return realLoad(path, mode)
  end
  local page = assert(_G.loadScript(SRC .. "app/pages/settings/dashboard/quick_menu/page.lua"))()
  local prefs = { dashboard = { quick_menu = "erase_blackbox,flight_log," .. GOVERNOR } }
  local saved = 0
  local ctx = { children = {}, x = 0, y = 0, w = 480, preferences = prefs, requestRebuild = function() end,
    savePreferences = function() saved = saved + 1 return true end, reportSave = function() end }
  local function build() combos = {} page.build(ctx) return combos end
  local function has(options, value)
    for i = 1, #options do if options[i].value == value then return true end end
    return false
  end

  local c = build()
  same(#c, 9, "three places in use have two rows, three empty ones have one")
  same(c[1].value .. " " .. c[2].value, "actions erase_blackbox", "place 1")
  same(c[3].value .. " " .. c[4].value, "tools flight_log", "FLIGHT LOG stands with the tools")
  same(c[5].value .. " " .. c[6].value, "flight_tuning " .. GOVERNOR, "place 3")
  same(c[7].value, "", "place 4 is empty")
  same(has(c[2].options, "flight_log"), false, "and not a second time among the actions")
  same(has(c[6].options, PIDS), true, "the area's other pages are offered")
  same(has(c[6].options, GENERAL), false, "another area's are not")
  for i = 1, #c do check(type(c[i].help) == "string" and c[i].help ~= "", "row " .. i .. " explains itself") end
  for i = 1, #c do same(c[i].width, 216, "row " .. i .. " has a field of 45 % of the row") end
  ctx.w = 300
  same(build()[1].width, 172, "never narrower than the control's own")
  ctx.w = 480
  c = build()

  c[7].set("flight_tuning")
  c = build()
  same(c[8].value, PIDS, "a new area starts on its first entry")
  same(page.hasUnsavedChanges(), true, "which is an edit")
  c[9].set("flight_tuning")
  c = build()
  same(c[10].value, "flight_tuning_rates_page", "the next place takes one that is still free")
  c[1].set("")
  build()
  page.onSave(ctx)
  same(saved, 1, "saved")
  same(prefs.dashboard.quick_menu, "flight_log," .. GOVERNOR .. "," .. PIDS .. ",flight_tuning_rates_page", "the stored value")
  same(page.hasUnsavedChanges(), false, "nothing left to save")
  same(build()[1].value, "tools", "and the places have moved up")

  -- Left and opened again: what was not saved is gone, what was saved is there.
  combos[1].set("setup")
  page.onClose()
  c = build()
  same(c[1].value .. " " .. c[2].value, "tools flight_log", "opened again, the saved places")
  same(page.hasUnsavedChanges(), false, "opened again, nothing to save")

  -- Opened from the dashboard, the instruction limit can stop the page's first call anywhere while it lays the pages
  -- out; the frame catches that and builds the page all the same. What is stored must show, not the default menu.
  local pageLoad, armedAt, counted, stopped = _G.loadScript, nil, 0, 0
  _G.loadScript = function(path, mode)
    if armedAt ~= nil and string.sub(path, -16) == "menu_targets.lua" then
      debug.sethook(function()
        counted = counted + 1
        if counted == armedAt then
          debug.sethook()
          stopped = stopped + 1
          error("CPU limit", 0)
        end
      end, "", 1)
    end
    return pageLoad(path, mode)
  end
  local wrong, first = 0, nil
  repeat
    local before = stopped
    page = assert(pageLoad(SRC .. "app/pages/settings/dashboard/quick_menu/page.lua"))()
    prefs.dashboard.quick_menu = GOVERNOR
    armedAt, counted = (armedAt or 0) + 1, 0
    pcall(function() page.getHeaderActions() debug.sethook() end)
    debug.sethook()
    local at = armedAt
    armedAt = nil
    local ok, rows = pcall(build)
    if not ok or #rows ~= 7 or rows[2].value ~= GOVERNOR or not has(rows[2].options, "flight_tuning_rates_page") then
      wrong, first = wrong + 1, first or at
    end
    armedAt = at
  until stopped == before
  check(stopped > 100, "the page's first call was stopped at each instruction", stopped)
  same(wrong, 0, "stopped while it lays the pages out, the page still shows what is stored (first at " .. tostring(first) .. ")")

  -- The stored places are taken over after a save and with Reload: stopped on the way, the page shows them whole.
  _G.loadScript = pageLoad
  page = assert(_G.loadScript(SRC .. "app/pages/settings/dashboard/quick_menu/page.lua"))()
  local function shown()
    local out = {}
    for _, row in ipairs(build()) do out[#out + 1] = tostring(row.value) end
    return table.concat(out, " ")
  end
  local FROM, TO = "erase_blackbox,flight_log", "flight_log"
  local at, mixed = 0, 0
  repeat
    at = at + 1
    prefs.dashboard.quick_menu = FROM
    page.onReload(ctx)
    local before = shown()
    prefs.dashboard.quick_menu = TO
    local stopped = stoppedAt(at, function() page.onReload(ctx) end)
    local after = shown()
    page.onReload(ctx)
    if after ~= before and after ~= shown() then mixed = mixed + 1 end
  until not stopped
  check(at > 100, "taking over the stored places was stopped at each instruction", at)
  same(mixed, 0, "and the page shows the places before or behind it, no mixture")

  -- Saved right behind a Reload that was stopped, with no build in between: one of the two lists, never parts of both.
  FROM, TO = "tool," .. PIDS .. ",flight_log", GOVERNOR .. ",erase_blackbox"
  local stopped, first
  at, mixed = 0, 0
  repeat
    at = at + 1
    prefs.dashboard.quick_menu = FROM
    page.onReload(ctx)
    prefs.dashboard.quick_menu = TO
    stopped = stoppedAt(at, function() page.onReload(ctx) end)
    page.onSave(ctx)
    local stored = prefs.dashboard.quick_menu
    if stored ~= FROM and stored ~= TO then mixed, first = mixed + 1, first or (at .. ": " .. tostring(stored)) end
  until not stopped
  check(at > 100, "a Reload before a save was stopped at each instruction", at)
  same(mixed, 0, "a save behind a stopped Reload stores one list (first at " .. tostring(first) .. ")")

  -- Saved behind a first build that was stopped: the stored list, not an empty one.
  local lost
  at, lost, first = 1, 0, nil
  repeat
    page = assert(_G.loadScript(SRC .. "app/pages/settings/dashboard/quick_menu/page.lua"))()
    prefs.dashboard.quick_menu = FROM
    stopped = stoppedAt(at, function() page.build(ctx) end)
    page.onSave(ctx)
    if prefs.dashboard.quick_menu ~= FROM then lost, first = lost + 1, first or at end
    at = at + 7
  until not stopped
  check(at > 500, "the first build was stopped all along", at)
  same(lost, 0, "a save behind a stopped first build keeps the stored list (first at " .. tostring(first) .. ")")

  -- A new area for a place, stopped on the way: the place as it was, or the new area with its entry, marked and drawn again.
  local asked = false
  ctx.requestRebuild = function() asked = true end
  local halves, unmarked = 0, 0
  at, first = 0, nil
  repeat
    at = at + 1
    prefs.dashboard.quick_menu = "tool," .. PIDS
    page.onReload(ctx)
    local before = shown()
    local press = combos[1].set
    asked = false
    stopped = stoppedAt(at, function() press("flight_tuning") end)
    local marked = page.hasUnsavedChanges() and asked
    local after = shown()
    if after ~= before then
      if combos[1].value ~= "flight_tuning" or not has(combos[2].options, combos[2].value) then
        halves, first = halves + 1, first or at
      elseif not marked then
        unmarked, first = unmarked + 1, first or at
      end
    end
  until not stopped
  check(at > 50, "a new area was stopped at each instruction", at)
  same(halves, 0, "no place has an area and another one's entry (first at " .. tostring(first) .. ")")
  same(unmarked, 0, "and no new entry stands without the mark of an edit")
  same(combos[1].value .. " " .. combos[2].value, "flight_tuning flight_tuning_rates_page", "not stopped, the area is there")
  ctx.requestRebuild = function() end
  _G.loadScript = realLoad
end

local function orderCases()
  local Order = assert(load(source(SRC .. "widgets/dashboard/quick_menu_order.lua")))()
  local known = function(id) return id == PIDS end
  same(table.concat(Order.ids(PIDS .. ",tool," .. PIDS, known), " "), PIDS .. " tool", "a page counts once")
  same(Order.ids("gone_page", known), Order.DEFAULT, "a value that names nothing of this build is the default")
  same(#Order.ids("", known), 0, "an emptied menu stays empty")
  same(Order.encode({ "tool", PIDS, "gone_page" }, known), "tool," .. PIDS, "stored without what is not known")
  same(Order.encode({ "erase_blackbox", "inflight_tuning", "battery_pick", "tool" }, known), nil, "the default stores nothing")
  local askedFor = 0
  local ids = Order.ids("tool,battery_profile," .. PIDS, function(id) askedFor = askedFor + 1 return known(id) end)
  same(#ids .. " " .. askedFor, "2 1", "only an id of a page's form is asked for")
  same(Order.ids("tool,battery_profile," .. PIDS, known), ids, "and a value is read once")
  -- Stopped anywhere, a reading leaves no value with the list of another one.
  local at, wrong = 0, 0
  repeat
    at = at + 1
    Order.ids("tool", known)
    local stopped = stoppedAt(at, function() Order.ids("flight_log", known) end)
    if table.concat(Order.ids("tool", known), " ") ~= "tool" then wrong = wrong + 1 end
  until not stopped
  check(at > 50, "the reading of a value was stopped at each instruction", at)
  same(wrong, 0, "and the value read before keeps its own list")
  -- While it is not known which pages there are, an id of a page's form stays and the reading is not kept.
  local unsure = function() return nil end
  same(table.concat(Order.ids("gone_page,no_entry,tool", unsure), " "), "gone_page tool", "not known now is not dropped")
  same(table.concat(Order.ids("gone_page,no_entry,tool", known), " "), "tool", "and is judged again")
  at, wrong = 0, 0
  repeat
    at = at + 1
    Order.ids("tool", known)
    local stopped = stoppedAt(at, function() Order.ids("gone_page", unsure) end)
    if Order.ids("gone_page", known) ~= Order.DEFAULT then wrong = wrong + 1 end
  until not stopped
  check(at > 30, "a reading that is not kept was stopped at each instruction", at)
  same(wrong, 0, "and leaves nothing behind")
end

local function targetCases()
  local Targets = assert(load(source(SRC .. "widgets/dashboard/menu_targets.lua")))()
  check(#Targets.pages >= 20, "the pages are there", #Targets.pages)
  local pages = source(SRC .. "app/pages/init.lua")
  for _, target in ipairs(Targets.pages) do
    check(string.find(pages, target.menuId, 1, true) ~= nil, target.menuId .. " is a page")
    local area = false
    for _, a in ipairs(Targets.areas) do area = area or a.id == target.area end
    check(area, target.id .. " has an area of the list")
    check(string.find(target.id, "[,%s]") == nil, target.id .. " can be stored")
  end
end

local function all()
  failures, checks = 0, 0
  for _, case in ipairs({ targetCases, orderCases, menuCases, rollCases, pageCases }) do
    local ok, err = pcall(case)
    if not ok then check(false, "a case broke off", err) end
  end
  return failures
end

if all() > 0 then
  print(checks .. " checks, " .. failures .. " failures")
  os.exit(1)
end
print(checks .. " checks, 0 failures")
if not selfTest then os.exit(0) end

local MUTANTS = {
  { file = "widgets/dashboard/menu_tree.lua", from = 'if widget.state and widget.state.armed == true then return "armed" end', to = "" },
  { file = "widgets/dashboard/menu_tree.lua", from = "if row.needsFc == true and not M.connected()", to = "if false" },
  { file = "widgets/dashboard/menu_tree.lua", from = "if not exists(widget, entry) then", to = "if false then" },
  { file = "widgets/dashboard/views.lua", from = "and Tree.why(widget, row) == nil", to = "" },
  { file = "widgets/dashboard/views.lua", from = "if id ~= nil and not landingOffered(widget, id) then", to = "if false then" },
  { file = "widgets/dashboard/fullscreen_menu.lua", from = "local sub = entry.detail", to = "local sub = nil" },
  { file = "widgets/dashboard/fullscreen_menu.lua", from = "if entry.page ~= nil then return Tree.why(widget, entry.page) == nil end", to = "" },
  { file = "widgets/dashboard/fullscreen_menu.lua", from = "subY = top + lineH", to = "" },
  { file = "widgets/dashboard/menu_roll_sources.lua", from = "if entry.page ~= nil then return Tree.why(widget, entry.page) end", to = "" },
  { file = "widgets/dashboard/quick_menu_order.lua", from = 'string.sub(id, -5) == "_page" and ', to = "" },
  { file = "widgets/dashboard/menu_tree.lua", from = "if targets == nil then return nil end\n  return targets[id]",
    to = "if targets == nil then return false end\n  return targets[id]" },
  { file = "widgets/dashboard/menu_tree.lua", from = "if targets == nil then return nil end\n  return targets[id]",
    to = "if targets == nil then return true end\n  return targets[id]" },
  { file = "widgets/dashboard/fullscreen_menu.lua", from = "if tree == nil then return nil end\n    return tree.isTarget",
    to = "if tree == nil then return false end\n    return tree.isTarget" },
  { file = "widgets/dashboard/quick_menu_order.lua", from = "  if not sure then return ids end\n", to = "" },
  { file = "widgets/dashboard/views.lua", from = "row.menuId == page and ", to = "" },
  { file = "widgets/dashboard/views.lua", from = "id ~= nil and TOOL_LANDINGS[id] == nil", to = "nil" },
  { file = "widgets/dashboard/fullscreen_menu.lua", from = "out[#out+1] = M.entry(widget, item.id)", to = "out[#out+1] = BUILD[item.id] and M.entry(widget, item.id) or nil" },
  { file = "widgets/dashboard/quick_menu_order.lua", from = "  lastValue = nil\n", to = "" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "  local config = {}\n", to = "  local config = ui.config\n" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "  ensureDeps()\n  ensureLoaded(ctx.preferences)\n  local ids",
    to = "  ensureDeps()\n  local ids" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "  ui.runtime.markDirty()\n  ui.config[place] = pick\n",
    to = "  ui.config[place] = pick\n  ui.runtime.markDirty()\n" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "if not used[ids[i]] then", to = "if true then" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "if byId[id] == nil then", to = "if true then" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "local byId, byArea = {}, { [ACTIONS] = {} }",
    to = "local byId, byArea = {}, { [ACTIONS] = {} } targetById, idsByArea, Targets = byId, byArea, targets" },
  { file = "app/pages/settings/dashboard/quick_menu/page.lua", from = "{ helpText = entryHelp, comboW = comboW }", to = "{ helpText = entryHelp }" },
}
local missed = 0
quiet = true
for i, m in ipairs(MUTANTS) do
  mutant = m
  if all() == 0 then
    missed = missed + 1
    print("MISSED fault " .. i .. " in " .. m.file .. ": " .. m.from)
  end
end
print(#MUTANTS .. " planted faults, " .. missed .. " missed")
os.exit(missed == 0 and 0 or 1)
