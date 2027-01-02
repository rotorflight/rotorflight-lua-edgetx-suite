-- Checks the rolling menu's way through the suite's menu, offline, with desktop Lua 5.3, from the
-- repository root:
--
--   lua5.3 bin/dashboard/verify_menu_tree.lua               the checks; exit 1 on any failure
--   lua5.3 bin/dashboard/verify_menu_tree.lua --self-test   proves the checks can go red
--
-- What is REAL: widgets/dashboard/menu_roll.lua, menu_roll_sources.lua, menu_tree.lua, fullscreen_menu.lua, views.lua,
-- menu_look.lua and menu_list.lua, loaded from the tree. What is STUBBED: the firmware and the tool,
-- which is judged by the page it was asked to open.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end
local SRC = ROOT .. "/src/rfsuite/"
local MUTABLE = {
  ["widgets/dashboard/menu_roll.lua"] = true,
  ["widgets/dashboard/menu_roll_sources.lua"] = true,
  ["widgets/dashboard/menu_tree.lua"] = true,
  ["widgets/dashboard/views.lua"] = true,
}

local selfTest = false
for i = 1, #arg do
  if arg[i] == "--self-test" then
    selfTest = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_menu_tree.lua [--self-test]\n")
    os.exit(2)
  end
end

for name, value in pairs({
  MIDSIZE = 1, SMLSIZE = 2, CENTER = 1, LEFT = 0, RIGHT = 2, DARKGREY = 3, RED = 4, WHITE = 5, BLACK = 0, BLUE = 6,
  COLOR_THEME_PRIMARY1 = 11, COLOR_THEME_PRIMARY3 = 13, COLOR_THEME_SECONDARY1 = 14, COLOR_THEME_DISABLED = 17,
  EVT_VIRTUAL_ENTER = 101, EVT_VIRTUAL_EXIT = 102,
  EVT_TOUCH_FIRST = 111, EVT_TOUCH_SLIDE = 112, EVT_TOUCH_BREAK = 113, EVT_TOUCH_TAP = 114,
}) do
  _G[name] = value
end

local now, opened = 0, {}
_G.getTime = function() return now end
_G.lcd = {
  RGB = function(r, g, b) if g == nil then return r end return (r * 65536) + (g * 256) + b end,
  sizeText = function(text) return #tostring(text) * 8, 16 end,
  exitFullScreen = function() end,
}
_G.lvgl = { SCROLL_VER = 12 }

local function loadWorld(mutate)
  local cache = {}
  local STUBS = {
    ["lib/log.lua"] = function() return nil end,
    ["tasks/msp/runtime.lua"] = function() return { getState = function() return { queue = { add = function() end } } end } end,
    ["widgets/dashboard/tool_host.lua"] = function()
      return {
        request = function(widget, page, visit)
          opened[#opened + 1] = { page = page, visit = visit }
          return true
        end,
      }
    end,
  }
  local function requireStub(path)
    if cache[path] ~= nil then return cache[path] end
    local mod
    if STUBS[path] then
      mod = STUBS[path]()
    else
      local f = assert(io.open(SRC .. path, "rb"))
      local text = string.gsub(f:read("a"), "\r\n", "\n")
      f:close()
      if mutate and MUTABLE[path] then text = mutate(text) end
      mod = assert(load(text, "@" .. path))()
    end
    cache[path] = mod
    return mod
  end
  _G.rfsuite = {
    require = requireStub,
    session = { fblConnected = true, apiVersion = "12.10" },
    paths = { core = string.sub(SRC, 1, -2), user = "/none" },
  }
  _G.loadScript = function(path) return loadfile(path) end
  return requireStub("widgets/dashboard/views.lua"), requireStub("widgets/dashboard/fullscreen_menu.lua"), requireStub
end

local failures, cases = 0, 0
local quiet = false
local function check(label, cond)
  cases = cases + 1
  if not cond then
    failures = failures + 1
    if not quiet then print("FAIL " .. label) end
  end
end

local function newWidget()
  return {
    zone = { w = 800, h = 480 }, connectionReady = true, built = true, renderKey = "test", theme = {},
    state = { armed = false, connectionReady = true, batteryProfile = 2,
      battery_config = { batteryCapacity_0 = 2000, batteryCapacity_1 = 3000 } },
    preferences = { general = { menu_style = "rotary", user_level = "advanced" }, dashboard = {} },
  }
end

local function run(mutate)
  local Views, Menu, req = loadWorld(mutate)
  local Roll = req("widgets/dashboard/menu_roll.lua")
  local Tree = req("widgets/dashboard/menu_tree.lua")

  local function build(w)
    local children = {}
    Menu.build(children, w)
    return children
  end
  local function open()
    opened = {}
    _G.rfsuite.session.fblConnected = true
    _G.rfsuite.session.apiVersion = "12.10"
    local w = newWidget()
    w._viewBase = "theme"
    Views.navigate(w, "openView:menu")
    build(w)
    return w, Views.topRoll(w)
  end
  local function rowId(level) return level.rows[level.index].id end
  local function moveTo(level, id)
    for i = 1, #level.rows do
      if level.rows[i].id == id then level.index = i; return true end
    end
    return false
  end
  -- A press that opens a page starts it two passes later, once the words are drawn; every case below but one
  -- is about what comes after that.
  local pressAtOnce = Roll.press
  local function passes(w) Roll.renderKey(w); Roll.renderKey(w) end
  Roll.press = function(w)
    pressAtOnce(w)
    if w._toolOpeningCheck ~= true then passes(w) end
  end
  local function find(rows, id)
    for i = 1, #rows do if rows[i].id == id then return rows[i], i end end
    return nil
  end
  -- MAIN MENU, Setup, and on into its Mixer's list where there is one: the wheel's way there.
  local function toSetup(w, r)
    moveTo(r.levels[1], "tool")
    Roll.press(w); build(w)
    moveTo(r.levels[2], "setup")
    Roll.press(w); build(w)
  end

  -- MAIN MENU previews the top level on the right, in the manifest's order.
  do
    local w, r = open()
    moveTo(r.levels[1], "tool")
    build(w)
    local right = r.levels[2]
    check("MAIN MENU previews the suite's top level", right ~= nil and right.rows[1].id == "flight_tuning" and right.rows[2].id == "setup")
    check("in the manifest's order, the system section after", find(right.rows, "tools") ~= nil and find(right.rows, "settings") ~= nil)
    check("the preview takes no focus", r.focus == 1)
    check("opening it opens nothing", #opened == 0)
  end

  -- a press on a right row that leads to a list shifts both columns.
  do
    local w, r = open()
    toSetup(w, r)
    check("the columns shifted", r.base == 2 and r.focus == 2)
    check("left: the level just left, that row in the middle", rowId(r.levels[2]) == "setup")
    check("right: the new level", r.levels[3] ~= nil and #r.levels[3].rows > 3)
    check("nothing opened on the way", #opened == 0)
  end

  -- A page: the tool opens on it, as a visit.
  do
    local w, r = open()
    toSetup(w, r)
    check("the model page is on this level", moveTo(r.levels[3], "model"))
    do
      local place = Roll.place(r)
      -- The row's slot already made, as it is on a radio: the words have to reach it.
      local before = build(w)
      for i = 1, #before do
        if type(before[i].text) == "function" then before[i].text() end
      end
      w._toolOpeningCheck = true
      Roll.press(w)
      local slot = r.slots and r.slots[Roll.place(r).focus == 2 and 10 or 0]
      check("a press says so under its row before anything starts", #opened == 0 and r.opening ~= nil and slot ~= nil and slot.sub == "Opening...")
      Roll.press(w)
      check("and a second press in that moment does nothing more", r.opening ~= nil and #opened == 0)
      Roll.renderKey(w)
      check("the first pass only lets it be drawn", #opened == 0 and r.opening ~= nil)
      w._toolOpeningCheck = nil
      -- Whatever moves the row now, the place is the one the press was made on.
      local rows = r.levels[3].rows
      r.levels[3].index = (rows[1].id == "model") and 2 or 1
      Roll.renderKey(w)
      check("the next one opens it, once, from the place", #opened == 1 and w._rollPlace ~= nil
        and w._rollPlace.base == place.base and w._rollPlace.ids[3] == "model")
      local slot2 = r.slots and r.slots[Roll.place(r).focus == 2 and 10 or 0]
      check("and the words stay until the tool takes the screen", slot2 ~= nil and slot2.sub == "Opening...")
    end
    -- The moment between the press and the start.
    do
      local w2, r2 = open()
      toSetup(w2, r2)
      moveTo(r2.levels[3], "model")
      w2._toolOpeningCheck = true
      Roll.press(w2)
      local before = Roll.place(r2)
      r2.slots = nil
      local made = build(w2)
      local says = false
      for i = 1, #made do
        if type(made[i].text) == "function" and made[i].text() == "Opening..." then says = true end
      end
      check("a scene built in that moment says it too", says)
      check("a finger in that moment is not taken", Roll.touch(w2, _G.EVT_TOUCH_FIRST or 1, { x = 1, y = 100 }) ~= false and r2.touchX == nil)
      Roll.back(w2)
      w2._toolOpeningCheck = nil
      passes(w2); passes(w2)
      check("RTN in that moment takes the press back", #opened == 0 and r2.opening == nil and Roll.place(r2).focus == before.focus)
      -- Covered by something else, the press does not wait for ever.
      w2._toolOpeningCheck = true
      Roll.press(w2)
      now = now + 400
      w2._toolOpeningCheck = nil
      Roll.renderKey(w2)
      check("a press left waiting is over", #opened == 0 and r2.opening == nil)
    end
    do
      -- The rest of this case goes on from a fresh open at the same page.
      local w3, r3 = open()
      toSetup(w3, r3)
      moveTo(r3.levels[3], "model")
      Roll.press(w3)
      w, r = w3, r3
    end
    check("a press opens that page", #opened == 1 and opened[1].page == "setup_model_page" and opened[1].visit == true)
    check("the place is kept on the widget", type(w._rollPlace) == "table" and w._rollPlace.ids[3] == "model")
    check("the session went with the visit", Views.topRoll(w) == nil)
    Views.toolClosed(w, "back")
    build(w)
    local back = Views.topRoll(w)
    check("RTN comes back as an explicit view", Views.top(w) == "menu")
    check("to the same place", back.base == 2 and back.focus == 2 and rowId(back.levels[3]) == "model"
      and rowId(back.levels[2]) == "setup" and rowId(back.levels[1]) == "tool")
    check("the bookmark is spent", w._rollPlace == nil)
  end

  -- the close decides.
  do
    local w, r = open()
    toSetup(w, r)
    moveTo(r.levels[3], "model")
    Roll.press(w)
    Views.toolClosed(w, "forget")
    check("armed or full screen left: the place is forgotten", w._rollPlace == nil and Views.top(w) == nil)
  end
  do
    local w, r = open()
    toSetup(w, r)
    moveTo(r.levels[3], "model")
    Roll.press(w)
    Views.toolClosed(w, "failed")
    build(w)
    local back = Views.topRoll(w)
    check("a page that did not open returns too", Views.top(w) == "menu" and rowId(back.levels[3]) == "model")
    check("and says so", back.couldNotOpen == true)
  end
  do
    -- The row gone meanwhile: the nearest level above, and no other row under the press.
    local w, r = open()
    moveTo(r.levels[1], "tool")
    Roll.press(w); build(w)
    moveTo(r.levels[2], "logs")
    Roll.press(w)
    check("the logs page opened", opened[1].page == "logs_page")
    w._rollPlace.ids[2] = "no_such_row"
    Views.toolClosed(w, "back")
    build(w)
    local back = Views.topRoll(w)
    check("a row gone puts the wheel on the level above", back.base == 1 and back.focus == 1 and rowId(back.levels[1]) == "tool")
  end

  -- one RTN takes back one ENTER.
  do
    local w, r = open()
    toSetup(w, r)
    Roll.back(w); build(w)
    check("from the right at depth the focus goes left, nothing shifts", r.base == 2 and r.focus == 1 and rowId(r.levels[2]) == "setup")
    Roll.back(w); build(w)
    check("from the left at depth both columns shift back, focus stays left", r.base == 1 and r.focus == 1 and rowId(r.levels[1]) == "tool")
    check("and the level left shows on the right in its place", r.levels[2] ~= nil and rowId(r.levels[2]) == "setup")
    Roll.press(w); build(w)
    check("a press goes back into it on that row", r.focus == 2 and rowId(r.levels[2]) == "setup")
    Roll.back(w); build(w)
    local closed = false
    local source = r.source
    local before = source.back
    source.back = function() closed = true end
    Roll.back(w)
    source.back = before
    check("from the left on the first level the menu closes", closed)
  end

  -- ESC & Motors and the theme settings open as tiles.
  do
    local w, r = open()
    toSetup(w, r)
    local esc = find(r.levels[3].rows, "esc_motors")
    check("ESC & Motors is a row that opens in the tool", esc ~= nil and esc.kind == "tiles")
    moveTo(r.levels[3], "esc_motors")
    Roll.press(w)
    check("a press opens it, not a list", opened[1] ~= nil and opened[1].page == "esc_motors_menu")
  end
  do
    local w, r = open()
    -- The header's Connected has the scheme's colour for it.
    do
      local Status = req("lib/connection_status.lua")
      local stateKey = Status.stateKey
      Status.stateKey = function() return "ready" end
      local ws, rs = open()
      local look = req("widgets/dashboard/menu_look.lua").colors(ws)
      local statusColor
      local scene = build(ws)
      for i = 1, #scene do
        if type(scene[i].color) == "function" and scene[i].align == _G.RIGHT and scene[i].font == _G.SMLSIZE and type(scene[i].text) == "function"
          and rs.source.status ~= nil and scene[i].text() == (rs.source.status(rs)) then
          statusColor = scene[i].color()
        end
      end
      Status.stateKey = stateKey
      check("Connected is in the scheme's ok colour", look.ok ~= nil and statusColor == look.ok)
    end
    -- A preview on the right takes the smaller face, or it shows the last list's until the wheel rests.
    do
      local wf, rf = open()
      moveTo(rf.levels[1], "tool")
      local largeOnRight = 0
      -- Every title fits the large face, so nothing but the rule keeps it off the preview.
      local sizeText = _G.lcd.sizeText
      _G.lcd.sizeText = function() return 1, 16 end
      local function largeRight()
        local scene = build(wf)
        local n = 0
        for i = 1, #scene do
          if scene[i].type == "label" and scene[i].font == _G.MIDSIZE and (scene[i].x or 0) > wf.zone.w / 2 then n = n + 1 end
        end
        return n
      end
      largeOnRight = largeRight()
      Roll.press(wf)
      local afterPress = largeRight()
      _G.lcd.sizeText = sizeText
      check("the right column is not in the large face, a preview or after a press", largeOnRight == 0 and afterPress == 0 and rf.focus == 2)
    end
    -- Both lists the suite's: their titles are measured once a visit, not at every build.
    toSetup(w, r)
    build(w)
    local measured, sizeText = 0, _G.lcd.sizeText
    _G.lcd.sizeText = function() measured = measured + 1; return 1, 16 end
    build(w)
    _G.lcd.sizeText = sizeText
    check("a build at depth does not measure the list again: " .. measured .. " of " .. #r.levels[r.base].rows, measured < #r.levels[r.base].rows)
    local list = Views.session(w).tree.list
    check("Helicopter Setup is called, not unfolded", list.menus.wizards_menu[1].menuId == "helicopter_setup_menu"
      and list.menus.wizards_menu[1].kind == "tiles" and list.menus.helicopter_setup_menu == nil)
  end
  do
    local w, r = open()
    moveTo(r.levels[1], "tool")
    Roll.press(w); build(w)
    moveTo(r.levels[2], "settings")
    Roll.press(w); build(w)
    moveTo(r.levels[3], "dashboard")
    Roll.press(w); build(w)
    local row = find(r.levels[4].rows, "dashboard_settings")
    check("the theme settings are a row that opens in the tool", row ~= nil and row.kind == "tiles")
  end

  -- what is absent, and what is grey, with its reason.
  do
    local w, r = open()
    moveTo(r.levels[1], "tool")
    build(w)
    local rows = r.levels[2].rows
    -- The Wizards row is always there (the alerts setup needs no preview and no flight controller);
    -- the preview switch decides only the Helicopter Setup inside it.
    check("the wizards are there with their preview off", find(rows, "wizards") ~= nil)
    check("the developer tools are absent with their switch off", find(rows, "developer") == nil)
    w.preferences.general.preview_setup_wizard = true
    w.preferences.general.developer_tools = true
    build(w)
    rows = r.levels[2].rows
    check("and the developer tools there with them on", find(rows, "wizards") ~= nil and find(rows, "developer") ~= nil)
  end
  do
    -- Literal `enabled = false` stays absent, whatever else holds.
    local w, r = open()
    toSetup(w, r)
    Roll.back(w); Roll.back(w); build(w)
    Roll.press(w); build(w)
    moveTo(r.levels[2], "settings")
    Roll.press(w); build(w)
    local rows = r.levels[3] and r.levels[3].rows or {}
    check("Shortcuts stays absent", find(rows, "shortcuts") == nil and #rows > 0)
  end
  do
    local w, r = open()
    moveTo(r.levels[1], "tool")
    Roll.press(w); build(w)
    moveTo(r.levels[2], "setup")
    local source = r.source
    local setup = r.levels[2].rows[r.levels[2].index]
    check("Setup works while connected", source.off(setup) ~= true and source.reason(setup) == nil)
    _G.rfsuite.session.fblConnected = false
    check("without a connection it is grey", source.off(setup) == true)
    check("with the reason", source.reason(setup) == "Needs the flight controller")
    check("Logs still works", source.off(find(r.levels[2].rows, "logs")) ~= true)
    local index = r.levels[2].index
    Roll.press(w)
    check("a press on the grey row does nothing", #opened == 0 and r.base == 1 and r.focus == 2 and r.levels[2].index == index)
    w.state.armed = true
    check("armed: every row is grey", source.off(find(r.levels[2].rows, "logs")) == true)
    check("armed outranks the connection in the words", source.reason(setup) == "Not while armed")
    -- What is drawn: the right list's rows give way to the reason where the left row is grey, and a grey
    -- right row says why under its title.
    local function labelText(children, want)
      for i = 1, #children do
        local node = children[i]
        if node.type == "label" and type(node.text) == "function" and node.text() == want then return true end
      end
      return false
    end
    local children = build(w)
    check("a grey right row says why under its title", labelText(children, "Not while armed"))
    Roll.back(w)
    children = build(w)
    r.levels[1].index = 1
    for i = 1, #r.levels[1].rows do if r.levels[1].rows[i].id == "tool" then r.levels[1].index = i end end
    check("a grey left row says why on the right", labelText(children, "Not while armed"))
    check("and its list is not drawn", not labelText(children, "Setup"))
    w.state.armed = false
    _G.rfsuite.session.fblConnected = true
  end
  do
    -- Ancestors reach their descendants: Flight Tuning's rows repeat no condition of their own.
    local w, r = open()
    moveTo(r.levels[1], "tool")
    Roll.press(w); build(w)
    moveTo(r.levels[2], "flight_tuning")
    Roll.press(w); build(w)
    local source = r.source
    local level = r.levels[3]
    check("a Flight Tuning row works while connected", source.off(level.rows[1]) ~= true)
    _G.rfsuite.session.fblConnected = false
    check("and inherits its root's condition", source.off(level.rows[1]) == true)
    _G.rfsuite.session.fblConnected = true
  end
  do
    -- A version gate: grey without a connection, absent when known too old, and unknown is passing.
    local w, r = open()
    toSetup(w, r)
    Roll.back(w); Roll.back(w); build(w)
    Roll.press(w); build(w)
    moveTo(r.levels[2], "tools")
    Roll.press(w); build(w)
    moveTo(r.levels[3], "diagnostics")
    Roll.press(w); build(w)
    local rows = r.levels[4].rows
    check("the gated page is there at this version", find(rows, "crsf_sensors") ~= nil)
    _G.rfsuite.session.apiVersion = "12.09"
    build(w)
    check("too old while connected: absent", find(r.levels[4].rows, "crsf_sensors") == nil)
    _G.rfsuite.session.apiVersion = nil
    build(w)
    local row = find(r.levels[4].rows, "crsf_sensors")
    check("unknown while connected is passing: there and grey", row ~= nil and row.needsFc == true and r.source.off(row) == true)
    _G.rfsuite.session.fblConnected = false
    _G.rfsuite.session.apiVersion = "12.09"
    build(w)
    row = find(r.levels[4].rows, "crsf_sensors")
    check("without a connection a gated row is grey", row ~= nil and r.source.off(row) == true)
    _G.rfsuite.session.fblConnected = true
    _G.rfsuite.session.apiVersion = nil
    -- An entry with a version gate and no other condition: unknown is a passing state for it too.
    local tree = Views.session(w).tree
    local pages = tree.list.menus.tools_menu
    pages[#pages + 1] = { id = "gated", title = "G", menuId = "gated_page", minApiVersion = { 12, 0, 10 } }
    Tree.refresh(tree)
    row = find(Tree.children(w, tree, { kind = "level", menuId = "tools_menu" }), "gated")
    check("a version gate alone: unknown is grey", row ~= nil and row.needsFc == true and r.source.off(row) == true)
    _G.rfsuite.session.apiVersion = "12.10"
    check("the same row, its version now known and reached, can be pressed", r.source.off(row) ~= true)
    _G.rfsuite.session.apiVersion = "12.09"
    check("and too old while the list still stands, it is grey", r.source.off(row) == true)
    -- What a row shows is drawn from slots kept between passes: a version that changes alone builds them again.
    local keyBefore = Menu.renderKey(w)
    _G.rfsuite.session.apiVersion = "12.10"
    check("a version that changes alone moves the menu's render key", Menu.renderKey(w) ~= keyBefore)
    _G.rfsuite.session.apiVersion = nil
    pages[#pages] = nil
    _G.rfsuite.session.apiVersion = "12.10"
  end

  -- a lost link keeps the place, on every level.
  do
    local w, r = open()
    toSetup(w, r)
    moveTo(r.levels[3], "model")
    _G.rfsuite.session.fblConnected = false
    build(w)
    check("the place stays through a lost link", r.base == 2 and r.focus == 2 and rowId(r.levels[3]) == "model")
    Roll.press(w)
    check("and the grey row opens nothing", #opened == 0)
    local session = Views.acrossReconnect(w)
    check("a reconnect keeps the roll", session ~= nil and session.rolls.menu == r and session[1].id == "menu")
    _G.rfsuite.session.fblConnected = true
  end
  do
    -- A question does not survive it.
    local w, r = open()
    moveTo(r.levels[1], "erase_blackbox")
    Roll.press(w); build(w)
    check("the question stands", r.levels[2] ~= nil and r.levels[2].question ~= nil)
    w.connectionReady = false
    build(w)
    check("and goes with the link", r.focus == 1 and (r.levels[2] == nil or r.levels[2].question == nil))
    w.connectionReady = true
  end

  -- The picker over the menu has its own roll, and the menu keeps its place under it.
  do
    local w, r = open()
    toSetup(w, r)
    w.state.batteryPick = { loaded = true, candidates = { { id = "a", name = "A", cap = 3000 } } }
    Views.navigate(w, "openView:battery_pick")
    req("widgets/dashboard/battery_pick_menu.lua").build({}, w)
    check("the picker's roll is on top", Views.topRoll(w) ~= r and Views.topRoll(w).view == "battery_pick")
    Views.navigate(w, "closeView")
    check("the menu's place is under it", Views.topRoll(w) == r and r.base == 2 and rowId(r.levels[2]) == "setup")
    -- The prompt rises by itself; the same view opened on purpose leaves as it always has.
    Views.navigate(w, "openView:battery_pick")
    w._viewStack[#w._viewStack].auto = true
    req("widgets/dashboard/battery_pick_menu.lua").build({}, w)
    Views.navigate(w, "done")
    check("and a prompt that is answered or closed hands back to it too", Views.topRoll(w) == r and Views.top(w) == "menu" and r.base == 2)
    Views.navigate(w, "openView:battery_pick")
    Views.navigate(w, "done")
    check("a picker opened on purpose ends the visit", Views.topRoll(w) == nil and Views.top(w) == nil)
    w, r = open()
    Views.navigate(w, "done")
    check("and so does the menu's own close", Views.topRoll(w) == nil)
  end

  -- on the first row selectable now, and with all grey on the first.
  do
    local w = newWidget()
    w._viewBase = "theme"
    w.connectionReady = false
    Views.navigate(w, "openView:menu")
    build(w)
    local r = Views.topRoll(w)
    check("the first row selectable now", r.levels[1].rows[r.levels[1].index].id == "tool")
    w.state.armed = true
    Views.navigate(w, "closeView")
    Views.navigate(w, "openView:menu")
    build(w)
    r = Views.topRoll(w)
    check("all grey: the first row", r.levels[1].index == 1)
    w.state.armed = false
  end

  -- What the roll costs: a build at depth, and a pass of the firmware's sweep over every getter of the
  -- scene. The sweep runs on what the pass that built the scene left, and a stop in it disables the widget.
  -- Walking the scene is the firmware's C, so only the getters are counted.
  do
    local KEYS = { "visible", "file", "text", "color", "scrollTo" }
    local function priced(nodes)
      local n = 0
      local function hook() n = n + 1 end
      local function walk(node)
        for k = 1, #KEYS do
          local getter = node[KEYS[k]]
          if type(getter) == "function" then
            debug.sethook(hook, "", 1)
            getter()
            debug.sethook()
          end
        end
        if node.children ~= nil then
          for i = 1, #node.children do walk(node.children[i]) end
        end
      end
      for i = 1, #nodes do walk(nodes[i]) end
      return n
    end
    local function counted(fn)
      local n = 0
      debug.sethook(function() n = n + 1 end, "", 1)
      fn()
      debug.sethook()
      return n
    end
    local w, r = open()
    toSetup(w, r)
    local children
    local built = counted(function() children = build(w) end)
    check("a build at depth stays inside a call: " .. built, built < 20000 * 0.8)
    local first = priced(children)
    check("the first sweep over a new scene is cheap: " .. first, first < 20000 * 0.25)
    local pass = priced(children)
    check("a sweep at rest reads prepared values: " .. pass, pass < 20000 * 0.1)
    Roll.back(w)
    children = build(w)
    priced(children)
    local box
    for i = 1, #children do if children[i].type == "box" and children[i].scrolled ~= nil then box = children[i]; break end end
    box.scrolled(0, 16)
    local detent = priced(children)
    check("and a sweep after a detent, its preview made: " .. detent, detent < 20000 * 0.25)
    w, r = open()
    toSetup(w, r)
    children = build(w)
    local images = 0
    for i = 1, #children do if children[i].type == "image" then images = images + 1 end end
    check("six picture slots", images == 6)
    -- The pictures: in the scheme's folder, off a grey row, none on an option.
    local source = r.source
    local row = find(r.levels[3].rows, "mixer")
    check("a row's picture is in the scheme's folder", string.find(source.icon(row), "/roll_icons/light/setup_mixer_icon.png", 1, true) ~= nil)
    check("a quick menu row has one", string.find(source.icon(r.levels[1].rows[r.levels[1].index]), "/roll_icons/light/tool.png", 1, true) ~= nil)
    check("an option has none", source.icon({ id = "a", label = "A" }) == nil)
  end

  -- From the review of the finished branch: each of these was read wrong once.
  do
    -- The connection's words with no count of failed steps: read as none failed, not an error raised.
    local Status = req("lib/connection_status.lua")
    local okKey, key = pcall(Status.stateKey, "ready", nil)
    check("a state with no failed count is ready", okKey and key == "ready")
    local okNotice, title = pcall(Status.notice, nil, {}, "ready", nil, nil, 3, 3)
    check("and its notice reads Connected", okNotice and title == "Connected")
  end
  do
    -- RTN from the right: the right list stays where it was.
    local w, r = open()
    toSetup(w, r)
    moveTo(r.levels[3], "mixer")
    r.slots = nil
    Roll.back(w); build(w)
    check("RTN leaves the right list on its row", r.focus == 1 and r.base == 2 and r.levels[3] ~= nil and rowId(r.levels[3]) == "mixer")
    Roll.press(w); build(w)
    check("and a press goes back to it", r.focus == 2 and rowId(r.levels[3]) == "mixer")
  end
  do
    -- A menu with no base layer: RTN on the first level leaves, rather than drawing the menu again.
    local w = newWidget()
    Views.navigate(w, "openView:menu")
    build(w)
    local r = Views.topRoll(w)
    Roll.back(w)
    check("with no base layer RTN on the first level leaves the menu", Views.topRoll(w) == nil and Views.top(w) == nil)
    -- A view under it is returned to.
    w = newWidget()
    w.state.batteryPick = { loaded = true, candidates = { { id = "a", name = "A", cap = 3000 } } }
    Views.navigate(w, "openView:battery_pick")
    Views.navigate(w, "openView:menu")
    build(w)
    Roll.back(w)
    check("with a view under it RTN returns to that view", Views.top(w) == "battery_pick")
  end
  do
    -- A battery profile's choices are grey without a connection, with the focus already on them.
    local w, r = open()
    moveTo(r.levels[1], "battery_profile")
    Roll.press(w); build(w)
    local choice = r.levels[2].rows[r.levels[2].index]
    check("a profile can be pressed while connected", r.source.off(choice) ~= true)
    w.connectionReady = false
    check("and not without a connection", r.source.off(choice) == true and r.source.reason(choice) == "Needs the flight controller")
    w.connectionReady = true
  end
  do
    -- One message by rank: a write under way before an older failure of another write.
    local w, r = open()
    local session = Views.session(w)
    session.status = { battery_profile = "failed", battery_pick = "busy" }
    check("SENDING outranks an older NOT SAVED", r.source.status(r) == "SENDING...")
    session.status = { battery_profile = "failed" }
    check("NOT SAVED stands alone", r.source.status(r) == "NOT SAVED")
    session.status = nil
    r.couldNotOpen = true
    check("Could not open comes next", r.source.status(r) == "Could not open")
    r.couldNotOpen = nil
    Roll.press(w)
  end
  do
    -- Nothing prepared stays where the rest of the radio's scripts can reach it.
    local w = open()
    build(w)
    local saw = rawget(_G, "slot")
    check("a prepared slot is no global", saw == nil)
    -- What the menu read for its way on goes with it, however it closes.
    Views.navigate(w, "closeView")
    check("RTN out of the menu lets the tree go", w._viewStack == nil or w._viewStack.tree == nil)
  end
  do
    -- A reconnect's scene is what held before: while no scene can be built, nothing is acted on by it.
    local w, r = open()
    moveTo(r.levels[1], "tool")
    Roll.press(w); build(w)
    moveTo(r.levels[2], "logs")
    r.slots = nil
    w.theme, w.built = nil, false
    opened = {}
    check("a press in that stretch is taken", Views.key(w, EVT_VIRTUAL_ENTER) == true)
    check("and opens nothing", #opened == 0 and Views.topRoll(w) == r)
    check("a finger too", Views.key(w, _G.EVT_TOUCH_FIRST, { x = 1, y = 100 }) == true and r.touchX == nil)
    local base = r.base
    Views.key(w, EVT_VIRTUAL_EXIT)
    check("RTN still answers: it is the way out", r.focus == 1 and r.base == base)
    w.theme, w.built = {}, true
    Roll.press(w)
    moveTo(r.levels[2], "logs")
    r.slots = nil
    Views.key(w, EVT_VIRTUAL_ENTER)
    check("with the scene back it acts", #opened == 1)
  end

  -- Every row the roll can show has its picture in both schemes: the firmware reports a missing one on
  -- every read of it, and shows nothing.
  do
    local w, r = open()
    local tree = Views.session(w).tree
    local source = r.source
    local missing, seen = {}, 0
    local function has(row, scheme)
      local path = string.gsub(source.icon(row), "/roll_icons/%a+/", "/roll_icons/" .. scheme .. "/")
      local f = io.open(path, "rb")
      if f then f:close() end
      seen = seen + 1
      if not f then missing[#missing + 1] = path end
    end
    local function walk(rows)
      for i = 1, #rows do
        has(rows[i], "light")
        has(rows[i], "dark")
        local below = Tree.children(w, tree, rows[i])
        if below ~= nil then walk(below) end
      end
    end
    w.preferences.general.preview_setup_wizard = true
    w.preferences.general.developer_tools = true
    w.preferences.general.preview_inflight_tuning = true
    Tree.refresh(tree)
    walk(Tree.top(w, tree))
    local entries = { "erase_blackbox", "inflight_tuning", "battery_pick", "tool", "flight_log", "battery_profile" }
    for i = 1, #entries do
      local entry = Menu.entry(w, entries[i])
      has(entry, "light")
      has(entry, "dark")
    end
    check("every row's picture is on disk, " .. seen .. " read: " .. table.concat(missing, ", "), #missing == 0 and seen > 150)
  end

  -- The tree goes with the visit, and is read outside the module cache.
  do
    local w, r = open()
    check("the tree is on the session", Views.session(w).tree ~= nil and Views.session(w).tree.list ~= nil)
    check("not in the module cache the tool empties", _G.rfsuite.modules == nil or _G.rfsuite.modules["widgets/dashboard/menu_list.lua"] == nil)
    Tree.refresh(Views.session(w).tree)
    check("refreshed lists are made afresh", next(Views.session(w).tree.lists) == nil)
    Views.navigate(w, "closeView")
    moveTo(r.levels[1], "tool")
  end
end

if selfTest then
  local MUTANTS = {
    { "a press on the right never shifts", function(t)
        return (string.gsub(t, "if right.question == nil and source.enter ~= nil then", "if false then", 1)) end },
    { "RTN at depth on the left closes instead of shifting", function(t)
        return (string.gsub(t, "if roll.base > 1 then", "if false then", 1)) end },
    { "the place is not kept for the visit", function(t)
        return (string.gsub(t, "widget._rollPlace = place", "widget._rollPlace = nil", 1)) end },
    { "every close returns to the roll", function(t)
        return (string.gsub(t, "if place == nil or %(outcome ~= \"back\" and outcome ~= \"failed\"%) then return end", "if place == nil then return end", 1)) end },
    { "a grey row is not grey", function(t)
        return (string.gsub(t, "if row.needsFc == true and not M.connected%(%) then return \"fc\" end", "", 1)) end },
    { "an ancestor's condition stays with the ancestor", function(t)
        return (string.gsub(t, "tree.list.menus%[row.menuId%] or {}, row.below%)", "tree.list.menus[row.menuId] or {}, false)", 1)) end },
    { "an unknown version counts as enough", function(t)
        return (string.gsub(t, "reaches%(entry.minApiVersion%) ~= true", "reaches(entry.minApiVersion) == false", 1)) end },
    { "a press that opens a page says nothing", function(t)
        return (string.gsub(t, "if slot ~= EMPTY then slot.sub = text end", "", 1)) end },
    { "RTN leaves the press to open its page", function(t)
        return (string.gsub(t, "roll.opening, roll.slots = nil, nil\n      trace%(\"opening called off by RTN\"%)", "trace(\"x\")", 1)) end },
    { "a slot made again forgets the words", function(t)
        return (string.gsub(t, "if roll.opening ~= nil and side == sideOf%(roll%) then slot.sub = roll.opening.text end", "", 1)) end },
    { "the place is taken when it opens", function(t)
        return (string.gsub(t, "return Views.visit%(widget, entry.menuId, place%)", "return Views.visit(widget, entry.menuId, Roll.place(roll))", 1)) end },
    { "a covered press waits for ever", function(t)
        return (string.gsub(t, "if getTime%(%) %- opening.at >= OPENING_TICKS then", "if false then", 1)) end },
    { "a preview takes its own face", function(t)
        return (string.gsub(t, "local rightFace = nearFont", "local rightFace = faceOf(roll, rightRows(roll), midFont, nearFont, colW - 2 * markW)", 1)) end },
    { "the right column grows at a press", function(t)
        return (string.gsub(t, "local rightFace = nearFont", "local rightFace = roll.focus == 2 and faceOf(roll, rightRows(roll), midFont, nearFont, colW - 2 * markW) or nearFont", 1)) end },
    { "Connected has no colour", function(t)
        return (string.gsub(t, 'ready = "ok"', 'ready = "muted"', 1)) end },
    { "every build measures the lists", function(t)
        return (string.gsub(t, "if key == nil then return middleFace", "if true then return middleFace", 1)) end },
    { "a page opens before the words are drawn", function(t)
        return (string.gsub(t, "if not opening.waited then", "if false then", 1)) end },
    { "a row's kind is lost", function(t)
        return (string.gsub(t, 'kind = entry.kind or "page"', 'kind = "page"', 1)) end },
    { "a reconnect loses the place", function(t)
        return (string.gsub(t, "local session = { rolls = { %[M.DEFAULT_VIEW%] = roll } }", "local session = {}", 1)) end },
    { "the picker takes the menu's roll", function(t)
        return (string.gsub(t, "session.rolls%[view%] = roll\n", "session.rolls = { [view] = roll }\n", 1)) end },
    { "a question survives its row", function(t)
        return (string.gsub(t, "if source.enter ~= nil and not isOff%(roll, row%) then rows, question = source.enter%(row%) end", "if source.enter ~= nil then rows, question = source.enter(row) end", 1)) end },
    { "the list starts where the pilot cannot press", function(t)
        return (string.gsub(t, "return none or open or 1", "return none or 1", 1)) end },
    { "an unknown version passes a gated row while connected", function(t)
        return (string.gsub(t, "  if not M.versionPassed%(row%) then return \"fc\" end\n", "", 1)) end },
  }
  quiet = true
  local red = 0
  for i = 1, #MUTANTS do
    local source = ""
    for path in pairs(MUTABLE) do
      local file = assert(io.open(SRC .. path, "rb"))
      source = source .. string.gsub(file:read("a"), "\r\n", "\n")
      file:close()
    end
    if MUTANTS[i][2](source) == source then
      print("SELF-TEST: mutant did not apply: " .. MUTANTS[i][1])
      os.exit(1)
    end
    failures, cases = 0, 0
    local ok = pcall(run, MUTANTS[i][2])
    if failures > 0 or not ok then
      red = red + 1
    else
      print("SELF-TEST: not caught: " .. MUTANTS[i][1])
    end
  end
  print(red .. " of " .. #MUTANTS .. " mutants caught")
  os.exit(red == #MUTANTS and 0 or 1)
end

run(nil)
print(cases .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
