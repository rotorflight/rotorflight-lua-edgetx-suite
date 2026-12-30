-- A button of the dashboard's full screen that is held does what a tap on it does, offline, with desktop Lua 5.3 from the
-- repository root, through the real dashboard on a stubbed radio:
--
--   lua5.3 bin/dashboard/verify_button_held.lua [--verbose]
--
-- EdgeTX counts a press of more than 400 ms as a long one. It drops the click behind it, and runs the button's `longpress`
-- in its place where it has one (radio/src/gui/colorlcd/libui/window.cpp and button.cpp, v2.12.6). `finger` below does the
-- same with a button of the tree. Checked: every button of five shipped themes' screens and of the waiting screen asks for
-- the same held as tapped, the menu glyph held opens the menu, and every button of the quick menu has a `longpress`; one a
-- theme has set itself stays.
--
-- And a tap beside a button named `wide` (button_touch.lua). `under` finds the object at a place as LVGL does: the last one
-- drawn there that takes a press, its children before it, and only inside it. Every third pixel of the screen is tapped, on
-- three screens, and told to the widget as EdgeTX does: the places of the first events relative to the object, the tap's on
-- the screen, and the tap twice. A tap near enough presses the nearest such button once, every other one nothing. And held:
-- then no tap follows, so it presses the same or, where the place could be one in another object, nothing.
-- And every key of a tree's buttons is one EdgeTX takes: v2.11.8 and later raise on another.
local verbose = arg and arg[1] == "--verbose"
local API_DIR = "src/rfsuite/tasks/msp/api"
local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. ((not ok and detail ~= nil) and (": " .. tostring(detail)) or "")) end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local apiFiles = {}
do
  local pipe = assert(io.popen("ls -1 " .. API_DIR))
  for name in pipe:lines() do if string.find(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  pipe:close()
  table.sort(apiFiles)
end

local function run(w, n)
  for _ = 1, n do
    Stubs.tick()
    w.refresh(w, 0, nil)
  end
end

local linkUp = true
local W, H = 800, 480
_G.EVT_TOUCH_FIRST, _G.EVT_TOUCH_BREAK, _G.EVT_TOUCH_TAP, _G.EVT_TOUCH_SLIDE = 0x1001, 0x1002, 0x1003, 0x1004
local function dashboard(themePath)
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
    ["1RSS"] = -42, ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end
  _G.LCD_W, _G.LCD_H = W, H
  _G.getRSSI = function() return linkUp and 100 or 0 end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = W, h = H }, {})
  w.preferences = { general = {}, dashboard = { theme_preflight = themePath, standby_intro_seen = true } }
  return w, _G.rfsuite.require("widgets/dashboard/views.lua")
end
local function connected(themePath)
  linkUp = true
  local w, Views = dashboard(themePath)
  for _ = 1, 600 do run(w, 1); if w.connectionReady and w.themePath == themePath and w._treeKind == "fs_theme" then break end end
  expect(w._treeKind == "fs_theme", "control: " .. themePath .. " stands at full screen", w._treeKind)
  return w, Views
end

local function buttons()
  local found = {}
  local function walk(list)
    for _, node in ipairs(list) do
      if type(node) == "table" then
        if node.type == "button" and node.press ~= nil then found[#found + 1] = node end
        if type(node.children) == "table" then walk(node.children) end
      end
    end
  end
  walk(Stubs.lvgl.trees[#Stubs.lvgl.trees] or {})
  return found
end

-- What EdgeTX runs of a button for a finger on it.
local function finger(node, held)
  if not held then return node.press() end
  if node.longpress ~= nil then return node.longpress() end
end

-- Every action of the tree's buttons, by a tap and by a held finger, without doing it.
local function compare(w, Views, label)
  local list = buttons()
  expect(#list > 0, label .. ": the screen has buttons")
  local real, asked = Views.navigate, nil
  Views.navigate = function(_, after) asked[#asked + 1] = tostring(after) end
  for i, node in ipairs(list) do
    asked = {}
    finger(node, false)
    local tap = table.concat(asked, ", ")
    asked = {}
    finger(node, true)
    local hold = table.concat(asked, ", ")
    expect(tap == hold and (tap ~= "" or node.longpress ~= nil),
      string.format("%s: button %d at %s,%s held is a tap", label, i, tostring(node.x), tostring(node.y)), "tap [" .. tap .. "], held [" .. hold .. "]")
  end
  Views.navigate = real
end

for _, theme in ipairs({ "urban", "deck", "grid", "default", "rfstatus" }) do
  local w, Views = connected("system/" .. theme)
  compare(w, Views, theme)
  -- The glyph itself, held as a pilot does who presses firmly.
  local real, menu = Views.navigate, nil
  for _, node in ipairs(buttons()) do
    local asked
    Views.navigate = function(_, after) asked = after end
    node.press()
    Views.navigate = real
    if asked == "openView:menu" then menu = node end
  end
  expect(menu ~= nil, theme .. ": the menu glyph is there")
  if menu then
    finger(menu, true)
    run(w, 10)
    expect(Views.top(w) == "menu" and w._treeKind == "menu", theme .. ": the menu glyph held opens the menu", Views.top(w))
    local open = #buttons()
    for i, node in ipairs(buttons()) do
      if node.longpress == nil then expect(false, theme .. ", quick menu: button " .. i .. " of " .. open .. " answers a held finger") end
    end
  end
  Stubs.releaseCard()
end

local TAKES = { box = true, rectangle = true, button = true, circle = true }
local function under(list, x, y, ox, oy, without)
  for i = #list, 1, -1 do
    local node = list[i]
    if type(node) == "table" and TAKES[node.type] and not (without and node.type == "box" and node.children[1] and node.children[1].x < -1000) then
      local w, h = node.w or 0, node.h or 0
      if type(node.size) == "function" then w, h = node.size() end
      local nx, ny = ox + (node.x or 0), oy + (node.y or 0)
      if x >= nx and x < nx + w and y >= ny and y < ny + h then
        local inner, ix, iy
        -- What lies in a button hands its touches to the button, and that one keeps them.
        if node.type ~= "button" and type(node.children) == "table" then inner, ix, iy = under(node.children, x, y, nx, ny, without) end
        if inner then return inner, ix, iy end
        return node, x - nx, y - ny
      end
    end
  end
end
local KEYS = {}
for key in string.gmatch("type x y w h color press longpress name children text font textColor cornerRadius borderPad checked active visible size pos opacity floating", "%S+") do
  KEYS[key] = true
end
-- The tap as the widget hears of it, and what it asked for. Held: longer than 250 ms, which EdgeTX tells without a tap.
local function tap(w, tree, x, y, held)
  local hit, rx, ry = under(tree, x, y, 0, 0)
  if hit == nil or hit.type == "button" then return nil, hit end
  local Views, asked = _G.rfsuite.require("widgets/dashboard/views.lua"), {}
  local real = Views.navigate
  Views.navigate = function(_, after) asked[#asked + 1] = after end
  w.refresh(w, EVT_TOUCH_FIRST, { x = rx, y = ry })
  w.refresh(w, EVT_TOUCH_BREAK, { x = 0, y = 0 })
  if not held then
    w.refresh(w, EVT_TOUCH_TAP, { x = x, y = y, tapCount = 1 })
    w.refresh(w, EVT_TOUCH_TAP, { x = x, y = y, tapCount = 1 })
  end
  w.refresh(w, 0, nil)
  Views.navigate = real
  return asked, hit
end
for _, size in ipairs({ { 480, 272 }, { 480, 320 }, { 800, 480 } }) do
  W, H = size[1], size[2]
  for _, theme in ipairs({ "urban", "deck", "grid", "default", "rfstatus" }) do
    local tag = theme .. " " .. W .. "x" .. H
    local w = connected("system/" .. theme)
    run(w, 20)
    local tree, wide, unknown = Stubs.lvgl.trees[#Stubs.lvgl.trees], {}, nil
    for _, b in ipairs(buttons()) do
      if b.name == "wide" then wide[#wide + 1] = b end
      for key in pairs(b) do if not KEYS[key] then unknown = key end end
    end
    expect(unknown == nil, tag .. ": EdgeTX takes every key of the buttons", unknown)
    expect(#wide == ((theme == "default" or theme == "rfstatus") and 3 or 2), tag .. ": the controls at the top are named", #wide)
    local beside, wrong, first = 0, 0, nil
    local answered, wrongHeld, firstHeld = 0, 0, nil
    for y = 0, H - 1, 3 do
      for x = 0, W - 1, 3 do
        local asked = tap(w, tree, x, y)
        if asked then
          local best, near = H // 18 + 1, nil
          for _, b in ipairs(wide) do
            local d = math.max(b.x - x, x - (b.x + b.w - 1), b.y - y, y - (b.y + b.h - 1), 0)
            if d < best then best, near = d, b end
          end
          local want = ""
          if near then
            local Views, real = _G.rfsuite.require("widgets/dashboard/views.lua"), nil
            real, Views.navigate = Views.navigate, function(_, after) want = after end
            near.press()
            Views.navigate = real
            beside = beside + 1
          end
          if table.concat(asked, "+") ~= want then wrong = wrong + 1; first = first or (x .. "," .. y .. " asked [" .. table.concat(asked, "+") .. "], not [" .. want .. "]") end
          local held = table.concat(tap(w, tree, x, y, true), "+")
          if held ~= "" and held == want then answered = answered + 1 end
          if held ~= "" and held ~= want then wrongHeld = wrongHeld + 1; firstHeld = firstHeld or (x .. "," .. y .. " asked [" .. held .. "], not [" .. want .. "]") end
        end
      end
    end
    expect(wrong == 0, tag .. ": a tap beside presses the nearest once, one elsewhere nothing", wrong .. " wrong, the first at " .. tostring(first))
    expect(beside > 0, tag .. ": there are places beside", beside)
    expect(wrongHeld == 0, tag .. ": a finger held anywhere presses the nearest beside it or nothing", wrongHeld .. " wrong, the first at " .. tostring(firstHeld))
    if theme ~= "default" and theme ~= "rfstatus" then
      expect(answered * 3 >= beside * 2, tag .. ": held beside it answers in two of three places at least", answered .. " of " .. beside)
    end
    -- And on the control itself nothing lies over it.
    local covered = nil
    for _, b in ipairs(wide) do
      for _, at in ipairs({ { 0, 0 }, { b.w - 1, 0 }, { 0, b.h - 1 }, { b.w - 1, b.h - 1 }, { b.w // 2, b.h // 2 } }) do
        if under(tree, b.x + at[1], b.y + at[2], 0, 0) ~= b then covered = b.x .. "," .. b.y end
      end
    end
    expect(covered == nil, tag .. ": the controls themselves are reached, corners and middle", covered)
    if verbose then print(string.format("     %s: %d places beside, each 9 pixels", tag, beside)) end
    Stubs.releaseCard()
  end
end
W, H = 800, 480

-- The waiting screen, with the tool control.
do
  linkUp = false
  local w, Views = dashboard("system/urban")
  run(w, 60)
  compare(w, Views, "waiting screen (" .. tostring(w._treeKind) .. ")")
  Stubs.releaseCard()
end

-- A longpress of a theme's own stays, and a button inside another object is found.
do
  local w = connected("system/urban")
  local own = function() end
  local nodes = { { type = "rectangle", children = { { type = "button", press = function() return 1 end },
    { type = "button", press = function() end, longpress = own } } }, { type = "label", press = function() end } }
  w.theme = { build = function() return nodes end }
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 10)
  local inner = nodes[1].children
  expect(inner[1].longpress ~= nil and inner[1].longpress() == 1, "a button inside a rectangle gets it, and hands the answer on")
  expect(inner[2].longpress == own, "a theme's own longpress stays")
  expect(nodes[2].longpress == nil, "only buttons get one")
  -- The same table handed back with another press: a held finger runs the new one, and nothing is added to the table.
  local before = #nodes
  inner[1].press = function() return 2 end
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 10)
  expect(#nodes == before and inner[1].longpress() == 2, "a tree handed back is not grown, and its new press is run")
  -- A button copied from one that has been on the screen brings its longpress along, and takes its own press all the same.
  local copy = {}
  for key, value in pairs(inner[1]) do copy[key] = value end
  copy.press = function() return 3 end
  local Touch = _G.rfsuite.require("widgets/dashboard/button_touch.lua")
  Touch.ready({ copy })
  expect(copy.longpress() == 3 and inner[1].longpress() == 2, "a copied button held runs its own press")
  -- One whose press is taken away, at arming for one, does nothing when held; a copy of it and a theme's own stay right too.
  -- With no press left in the tree the widget adds its own controls, and to a copy of the list.
  copy.press, inner[1].press, inner[2].press, nodes[2].press = nil, nil, nil, nil
  Touch.ready({ copy })
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 10)
  expect(inner[1].longpress == nil and copy.longpress == nil, "a button without its press has no longpress of ours left")
  expect(inner[2].longpress == own, "and a theme's own is not taken away with it")
  expect(#nodes == before and #buttons() > 0, "the controls the widget adds are not put into the theme's list", #nodes .. ", " .. #buttons())
  expect(pcall(Touch.ready, { { type = "rectangle", children = function() end } }), "children that are no table are passed over")
  Stubs.releaseCard()
end

-- Places written down by hand, so that the reach is not only checked by its own formula: Urban at 800x480, whose tool glyph
-- takes x 37 to 68 and whose clock begins behind it. Its first digits are within a finger of the glyph and count as it.
do
  W, H = 800, 480
  local w = connected("system/urban")
  run(w, 10)
  local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees]
  for _, c in ipairs({ { 80, 19, "openTool" }, { 94, 19, "openTool" }, { 95, 19, "" }, { 110, 19, "" }, { 17, 45, "openView:menu" }, { 17, 80, "" } }) do
    local asked = tap(w, tree, c[1], c[2])
    expect(asked and table.concat(asked, "+") == c[3], string.format("Urban 800x480, a tap at %d,%d asks for [%s]", c[1], c[2], c[3]),
      asked and table.concat(asked, "+") or "a button is there")
  end
  -- Full screen left: the zone's tree has no such controls, and the next visit begins before its own is built.
  w.refresh(w, nil, nil)
  run(w, 0)
  for _ = 1, 8 do Stubs.tick(); w.refresh(w, nil, nil) end
  local Views, real, asked = _G.rfsuite.require("widgets/dashboard/views.lua"), nil, nil
  real, Views.navigate = Views.navigate, function(_, after) asked = after end
  w.refresh(w, EVT_TOUCH_FIRST, { x = 80, y = 19 })
  w.refresh(w, EVT_TOUCH_TAP, { x = 80, y = 19, tapCount = 1 })
  Views.navigate = real
  expect(asked == nil, "a tap before the new full screen is built presses nothing of the old one", asked)
  Stubs.releaseCard()
end

-- Five places where a pilot's finger was held beside the two glyphs, of a radio with 480x320: the menu's takes x 1 to 20, the
-- tool's 25 to 44, both y 3 to 22. The nearer one answers, once, as the finger is lifted.
do
  W, H = 480, 320
  local w, Views = connected("system/deck")
  run(w, 10)
  local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees]
  for _, c in ipairs({ { 13, 25, "openView:menu" }, { 27, 27, "openTool" }, { 21, 22, "openView:menu" }, { 24, 22, "openTool" }, { 22, 21, "openView:menu" },
    { 61, 12, "openTool" }, { 62, 12, "" } }) do
    local asked = tap(w, tree, c[1], c[2], true)
    expect(asked and table.concat(asked, "+") == c[3], string.format("Deck 480x320, a finger held at %d,%d asks for [%s]", c[1], c[2], c[3]),
      asked and table.concat(asked, "+") or "a button is there")
  end
  -- The radio's battery at the top right begins at 427,4: held at its middle, FIRST says 22,8, which would be a place between the glyphs.
  local hit, rx, ry = under(tree, 449, 12, 0, 0)
  expect(hit and hit.type == "rectangle" and rx < 46 and ry < 22, "control: the radio's battery is an object of its own", tostring(rx) .. "," .. tostring(ry))
  expect(table.concat(tap(w, tree, 449, 12, true), "+") == "", "a finger held on the radio's battery presses nothing")

  local real = Views.navigate
  -- The events of one finger from 13,25 on, and what they asked for. `between` runs before it is lifted; `tapAt`: a short one.
  local function finger2(events, between, tapAt)
    local asked = {}
    Views.navigate = function(_, after) asked[#asked + 1] = after end
    w.refresh(w, EVT_TOUCH_FIRST, { x = 13, y = 25 })
    for _, e in ipairs(events) do w.refresh(w, EVT_TOUCH_SLIDE, { x = e[1], y = e[2], startX = 13, startY = 25, slideX = e[1] - 13, slideY = e[2] - 25 }) end
    Views.navigate = real
    if between then between() end
    Views.navigate = function(_, after) asked[#asked + 1] = after end
    w.refresh(w, EVT_TOUCH_BREAK, { x = 0, y = 0 })
    if tapAt then for _ = 1, 2 do w.refresh(w, EVT_TOUCH_TAP, { x = tapAt[1], y = tapAt[2], tapCount = 1 }) end end
    for _ = 1, 2 do w.refresh(w, 0, nil) end
    Views.navigate = real
    return table.concat(asked, "+")
  end
  local once = finger2({})
  expect(once == "openView:menu", "control: held and lifted it asks for the menu once", once)
  expect(finger2({ { 25, 30 }, { 70, 60 } }) == "", "a slide presses nothing")
  expect(finger2({ { 13, 60 }, { 13, 25 } }) == "", "nor one that comes back to where it began")
  expect(finger2({ { 13, 25 }, { 15, 26 } }) == "openView:menu", "one that EdgeTX calls a slide and that stays in its place presses")
  expect(finger2({ { 27, 27 } }) == "openTool", "one that slides a little presses what it is lifted beside")
  -- EdgeTX tells no slide of less than 6 pixels between two readings. The place of a tap is where it was lifted all the same.
  expect(finger2({}, nil, { 27, 27 }) == "openTool" and finger2({}, nil, { 73, 25 }) == "", "a tap counts where it is lifted, told as a slide or not")
  expect(finger2({}, nil, { 13, 25 }) == "openView:menu", "and presses once")
  -- A key opens a view while the finger lies there.
  expect(finger2({}, function() Views.navigate(w, "openView:deck_battery") end) == "", "a finger over which a view was opened presses nothing")
  Views.navigate(w, "closeView")
  run(w, 10)
  -- A screen built under a finger: LVGL tells it as one that comes down there.
  local function rebuilt(passes, tapAt)
    w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
    local before = w._wideButtons
    for _ = 1, 20 do run(w, 1); if w._wideButtons ~= before then break end end
    expect(w._wideButtons ~= nil and w._wideButtons ~= before, "control: the screen was built again")
    run(w, passes)
    return finger2({}, nil, tapAt)
  end
  expect(rebuilt(0) == "" and rebuilt(3) == "", "a finger held from the first four passes of a screen on lay there before")
  expect(rebuilt(0, { 13, 25 }) == "openView:menu", "a short tap in them presses")
  expect(rebuilt(4) == "openView:menu", "one told behind them came down on it")
  Stubs.releaseCard()
  W, H = 800, 480
end

-- Of a tree of a theme's own: a finger held is answered only where its place is known.
do
  local Touch = _G.rfsuite.require("widgets/dashboard/button_touch.lua")
  local function answers(node, x, y)
    local pressed = 0
    local nodes = { { type = "rectangle", x = 0, y = 0, w = W, h = H }, { type = "button", name = "wide", x = 10, y = 10, w = 20, h = 20, press = function() pressed = pressed + 1 end }, node }
    local w = { zone = { h = H }, _wideButtons = Touch.ready(nodes, 1) }
    w._wideButtons.nodes = nodes
    Touch.touch(w, EVT_TOUCH_FIRST, { x = x or 35, y = y or 20 })
    local press = Touch.touch(w, EVT_TOUCH_BREAK, { x = 0, y = 0 }) or Touch.touch(w, 0, nil)
    if press then press() end
    return pressed
  end
  expect(answers() == 1, "control: held beside a button of a theme's own")
  expect(answers({ type = "box", x = 300, y = 200, w = 100, h = 100 }) == 0, "not where a box elsewhere has such a place")
  expect(answers({ type = "box", x = 300, y = 200, w = 30, h = 100 }) == 1, "but beside the places of a narrow one")
  expect(answers({ type = "box", x = 0, y = 0, w = W, h = H, children = { { type = "rectangle", x = 5, y = 5, w = 90, h = 90 } } }) == 0, "nor where one inside another has")
  expect(answers({ type = "button", x = 300, y = 200, w = 100, h = 100, press = function() end, children = { { type = "rectangle", x = 5, y = 5, w = 90, h = 90 } } }) == 1,
    "what lies in a button keeps its touches")
  expect(answers({ type = "image", x = 0, y = 40, w = 300, h = 300 }) == 1 and answers({ type = "arc", x = 200, y = 200, radius = 90 }) == 1, "and an image and an arc take none")
  expect(answers({ type = "circle", x = 200, y = 200, radius = 90 }) == 0 and answers({ type = "circle", x = 0, y = 0, w = 10, h = 10, radius = 90 }) == 0,
    "not with a circle, whose place is its middle and whose width its radius")
  expect(answers({ type = "box", x = 200, y = 200, w = 0, h = 20 }) == 0, "nor with a box whose content sets its width")
  expect(answers({ type = "box", x = 0, y = 0, w = 100, h = 100, pos = function() return 200, 200 end }) == 0, "nor where one moves")
end

-- The list of the named controls goes with its tree wherever a tree is taken off the full screen: the widget is driven through
-- the waiting screen, the connection, the theme, a view, the tool, a flight, a lost link and back, and after every call of
-- the radio the list has to be that of the tree that stands.
do
  linkUp = false
  local w, Views = dashboard("system/urban")
  local stale, seen = nil, {}
  local function same(label)
    local on = {}
    for _, b in ipairs(buttons()) do on[b.x .. "," .. b.y .. "," .. b.w .. "," .. b.h] = true end
    for _, b in ipairs(w._wideButtons or {}) do if not on[b.x .. "," .. b.y .. "," .. b.w .. "," .. b.h] then stale = stale or label .. ", tree " .. tostring(w._treeKind) end end
    seen[tostring(w._treeKind)] = true
  end
  local function go(label, n, event) for _ = 1, n do Stubs.tick(); w.refresh(w, event, nil); same(label) end end
  go("waiting", 60, 0)
  linkUp = true; go("connecting", 700, 0)
  expect(w._treeKind == "fs_theme" and w._wideButtons ~= nil, "control: the theme stands with its named controls", w._treeKind)
  Views.navigate(w, "openView:menu"); go("menu", 8, 0)
  Views.navigate(w, "closeView"); go("menu closed", 8, 0)
  Views.navigate(w, "openTool"); go("tool", 20, 0)
  if w._toolHost then _G.rfsuite.require("widgets/dashboard/tool_host.lua").abandon(w, "asked") end
  go("tool closed", 12, 0)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 1, 4, 60; go("flying", 120, 0)
  linkUp = false; go("link lost", 80, 0)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 0, 0, 0
  linkUp = true; go("back", 700, 0)
  linkUp = false; go("link lost on the ground", 200, 0)
  linkUp = true; go("back again", 700, 0)
  go("full screen left", 20, nil); go("and entered", 20, 0)
  local kinds = {}
  for kind in pairs(seen) do kinds[#kinds + 1] = kind end
  table.sort(kinds)
  expect(stale == nil, "the named controls are always those of the tree that stands", stale)
  expect(seen.standby and seen.fs_theme and seen.menu and seen.splash, "control: it went through the screens", table.concat(kinds, ", "))
  Stubs.releaseCard()
end

-- Only one function takes a tree off the screen and one puts one on it, with the list; the waiting screen's release is the one
-- other place. A new lvgl.clear() or lvgl.build() beside them would be a tree whose list nobody drops.
do
  local f = assert(io.open("src/rfsuite/widgets/dashboard/runtime.lua", "rb"))
  local clears, sets = 0, 0
  for line in f:lines() do
    if not string.find(line, "^%s*%-%-") then
      if string.find(line, "lvgl.clear()", 1, true) then clears = clears + 1 end
      if string.find(line, "lvgl.build(", 1, true) then sets = sets + 1 end
    end
  end
  f:close()
  expect(clears == 2 and sets == 1, "runtime.lua clears the screen in two places and builds in one", clears .. " and " .. sets)
end

-- A build that raises behind the clear leaves no control to press, and one without its controls none of the tree before.
do
  local w, Views = connected("system/urban")
  run(w, 10)
  local function asks(x, y)
    local real, asked = Views.navigate, nil
    Views.navigate = function(_, after) asked = after end
    w.refresh(w, EVT_TOUCH_FIRST, { x = x, y = y })
    w.refresh(w, EVT_TOUCH_TAP, { x = x, y = y, tapCount = 1 })
    Views.navigate = real
    return asked
  end
  expect(asks(80, 19) == "openTool", "control: the tool glyph answers a tap beside it")
  local build = lvgl.build
  lvgl.build = function() error("Invalid property 'nonsense'", 0) end
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 3)
  expect(w._wideButtons == nil, "a build that raised leaves no control")
  lvgl.build = build
  run(w, 40)
  expect(w.built and w._wideButtons ~= nil, "and the next one that stands has them again")
  -- As after a load of that file that failed.
  local key = _G.rfsuite.paths.core .. "/widgets/dashboard/fullscreen_controls.lua"
  local controls = _G.rfsuite.modules[key]
  _G.rfsuite.modules[key] = {}
  linkUp = false
  run(w, 200)
  expect(w._treeKind == "standby" and #buttons() == 0 and w._wideButtons == nil, "a waiting screen without its control has none of the theme's",
    tostring(w._treeKind) .. ", " .. #buttons() .. " buttons")
  _G.rfsuite.modules[key] = controls
  linkUp = true
  Stubs.releaseCard()
end

-- A theme changes the table it handed over and raises before the next tree stands: the place and the press stay the shown ones.
do
  local w = connected("system/urban")
  local got, broken = {}, false
  local button = { type = "button", name = "wide", x = 100, y = 100, w = 20, h = 20, press = function() got[#got + 1] = "first" end }
  local nodes = { { type = "rectangle", x = 0, y = 0, w = W, h = H }, button }
  w.theme = { build = function()
    if broken then
      button.x, button.press = 300, function() got[#got + 1] = "second" end
      error("half way", 0)
    end
    return nodes
  end }
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 10)
  broken = true
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 2)
  for _, x in ipairs({ 325, 125 }) do
    w.refresh(w, EVT_TOUCH_FIRST, { x = x, y = 110 })
    w.refresh(w, EVT_TOUCH_TAP, { x = x, y = 110, tapCount = 1 })
  end
  expect(table.concat(got, ",") == "first", "the button is the one that is shown", table.concat(got, ","))
  got = {}
  button.longpress()
  expect(table.concat(got, ",") == "first", "and held it runs the press that is shown", table.concat(got, ","))
  broken, got = false, {}
  w.theme = { build = function() return nodes end }
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 10)
  button.longpress()
  expect(table.concat(got, ",") == "second", "held after the next build that stands it runs the new one", table.concat(got, ","))
  Stubs.releaseCard()
end

-- A `wide` button without its place in numbers, with one that moves, or that a theme can switch off is only left out.
do
  local w = connected("system/urban")
  local pressed = 0
  local nodes = { { type = "rectangle", x = 0, y = 0, w = W, h = H },
    { type = "button", name = "wide", size = function() return 30, 30 end, press = function() end },
    { type = "button", name = "wide", x = 110, y = 100, w = 14, h = 20, pos = function() return 300, 100 end, press = function() pressed = pressed + 10 end },
    { type = "button", name = "wide", x = 112, y = 100, w = 12, h = 20, active = function() return false end, press = function() pressed = pressed + 100 end },
    { type = "button", name = "wide", x = 100, y = 100, w = 20, h = 20, press = function() pressed = pressed + 1 end } }
  w.theme = { build = function() return nodes end }
  w.built, w.renderKey, w._cachedFullscreenKey = false, nil, nil
  run(w, 10)
  w.refresh(w, EVT_TOUCH_FIRST, { x = 125, y = 110 })
  w.refresh(w, EVT_TOUCH_TAP, { x = 125, y = 110, tapCount = 1 })
  expect(pressed == 1, "one without its place, or switched off, neither answers nor stops the others", pressed)
  Stubs.releaseCard()
end

-- A finger that goes down on one screen and comes up on another presses nothing.
do
  local w, Views = connected("system/urban")
  run(w, 10)
  local menu
  for _, b in ipairs(buttons()) do if b.name == "wide" then menu = menu or b end end
  local x, y = menu.x + 2, menu.y + menu.h + 4
  w.refresh(w, EVT_TOUCH_FIRST, { x = x, y = y })
  Views.navigate(w, "openView:urban_battery")
  run(w, 6)
  local real, asked = Views.navigate, nil
  Views.navigate = function(_, after) asked = after end
  w.refresh(w, EVT_TOUCH_TAP, { x = x, y = y, tapCount = 1 })
  expect(asked == nil and w._treeKind == "urban_battery", "a tap that began on another screen presses nothing", asked)
  Views.navigate = real
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
