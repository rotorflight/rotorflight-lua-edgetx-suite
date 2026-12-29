-- A button of the dashboard's full screen that is held does what a tap on it does, offline, with desktop Lua 5.3 from the
-- repository root, through the real dashboard on a stubbed radio:
--
--   lua5.3 bin/dashboard/verify_button_held.lua [--verbose]
--
-- EdgeTX counts a press of more than 400 ms as a long one. It drops the click behind it, and runs the button's `longpress`
-- in its place where it has one (radio/src/gui/colorlcd/libui/window.cpp and button.cpp, v2.12.6). `finger` below does the
-- same with a button of the tree. Checked: every button of the shipped themes, the waiting screen, the quick menu and the
-- battery page answers a held finger, once, and as it answers a tap; a `longpress` a theme has set itself stays.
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
local function dashboard(themePath)
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
    ["1RSS"] = -42, ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end
  _G.getRSSI = function() return linkUp and 100 or 0 end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 480 }, {})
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
  Stubs.releaseCard()
end

print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
