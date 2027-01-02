-- EdgeTX's App mode draws the radio's own menu button over the top left corner of the dashboard. Offline:
--
--   lua5.3 bin/dashboard/verify_app_mode_corner.lua
--
-- The dashboard's real runtime runs in the accounting world (bin/accounting/stubs) at the three screen sizes. What is drawn
-- in the zone is read off the tree: under the button there may be no text of the standby screen's first line, of its
-- first-start tile and of the header of Urban, Grid and Deck, nor the standby screen's logo. Without App mode, and in full
-- screen, where the button is gone, everything stands where it stood.
-- Exit status: 0 green, 1 failed expectations.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API = {}
do
  local pipe = io.popen("ls -1 src/rfsuite/tasks/msp/api")
  for name in pipe:lines() do if string.find(name, "%.lua$") then API[#API + 1] = name end end
  pipe:close()
end
local SENSORS = { ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
  ["2RSS"] = -45, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1, ["EscT"] = 41, ["Tmcu"] = 39, ["Vbec"] = 8.1, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }
-- The button: the size of EdgeTX's picture for each screen, see src/rfsuite/lib/app_mode.lua.
local SCREENS = { { 480, 320, 45 }, { 800, 480, 62 }, { 480, 272, 45 } }

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  print("FAIL " .. label .. (detail and ": " .. tostring(detail) or ""))
end

local function asked(value)
  if type(value) == "function" then value = value() end
  return value
end

-- What stands in the zone, or in full screen: the nodes with a text or a picture, each with its place on the screen.
-- `thereAndBack`: the same widget goes to full screen and back before it is looked at, and what stood there in full screen
-- is the third result.
local function drawn(theme, screen, appMode, connected, seen, full, thereAndBack)
  Stubs.install(".") Stubs.installTool() FC.install(Stubs)
  Stubs.reset() FC.reset()
  FC.loadReplies("src/rfsuite/tasks/msp/api", API)
  Stubs.clearCard()
  LCD_W, LCD_H = screen[1], screen[2]
  _G.lvgl.isAppMode = function() return appMode end
  for name, value in pairs(SENSORS) do Stubs.sensors[name] = value end
  _G.getRSSI = function() return connected and 90 or 0, 45, 42 end
  local widget = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = screen[1], h = screen[2] }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = "system/" .. theme, standby_intro_seen = seen }
  local event = full and 0 or nil
  for _ = 1, 700 do
    Stubs.tick()
    widget.refresh(widget, event, nil)
    if connected and widget.connectionReady and widget.built and widget._job == nil and widget._themeShown then break end
  end
  for _ = 1, 20 do Stubs.tick() widget.refresh(widget, event, nil) end
  local out, between = {}, nil
  local function walk(nodes, ox, oy)
    for _, node in pairs(nodes) do
      if type(node) == "table" and node.type then
        local x, y = ox + (tonumber(asked(node.x)) or 0), oy + (tonumber(asked(node.y)) or 0)
        local what = node.type == "label" and tostring(asked(node.text)) or node.type == "image" and tostring(asked(node.file)) or ""
        if what ~= "" then out[#out + 1] = { type = node.type, x = x, y = y, h = tonumber(asked(node.h)) or 16, what = what } end
        if type(node.children) == "table" then walk(node.children, x, y) end
      elseif type(node) == "table" then
        walk(node, ox, oy)
      end
    end
  end
  if thereAndBack then
    for _ = 1, 40 do Stubs.tick() widget.refresh(widget, 0, nil) end
    walk(Stubs.lvgl.trees, 0, 0)
    between, out = out, {}
    for _ = 1, 40 do Stubs.tick() widget.refresh(widget, nil, nil) end
  end
  walk(Stubs.lvgl.trees, 0, 0)
  return out, widget._treeKind, between
end

local function places(nodes)
  local list = {}
  for i, node in ipairs(nodes) do list[i] = node.type .. " " .. node.x .. "," .. node.y end
  return table.concat(list, "; ")
end

for _, screen in ipairs(SCREENS) do
  local size, button = screen[1] .. "x" .. screen[2], screen[3]
  for _, case in ipairs({ { "urban", true, true }, { "grid", true, true }, { "deck", true, true }, { "default", false, true }, { "default", false, false } }) do
    local label = size .. ", " .. (case[2] and case[1] or case[3] and "standby screen" or "first-start tile")
    local plain, kind = drawn(case[1], screen, false, case[2], case[3])
    local app = drawn(case[1], screen, true, case[2], case[3])
    check(#plain > 3 and kind == (case[2] and "scene" or "standby"), label .. ": it is drawn", kind)
    -- The header is what starts in the upper half of the button; the themes' pictures and tiles below it are cut at most
    -- at their very edge.
    local under, before = {}, 0
    for _, node in ipairs(app) do if node.x < button and node.y < button / 2 then under[#under + 1] = node.what end end
    for _, node in ipairs(plain) do if node.x < button and node.y < button / 2 then before = before + 1 end end
    check(before > 0, label .. ": control, without App mode there is something in the corner")
    check(#under == 0, label .. ": in App mode nothing of the first line is under the button", table.concat(under, ", "))
    -- The tile beside the button is narrower, so its text may take more lines.
    check(#app >= #plain, label .. ": and nothing is left out", #app .. " of " .. #plain)
    local full, fullApp = drawn(case[1], screen, false, case[2], true, true), drawn(case[1], screen, true, case[2], true, true)
    check(#full > 3 and #fullApp > 3, label .. ": the full screen is drawn, with App mode and without", #full .. " and " .. #fullApp)
    check(places(full) == places(fullApp), label .. ": in full screen nothing moves")
    -- The first change to full screen closes the first-start tile for good.
    if case[3] then
      local back, _, between = drawn(case[1], screen, true, case[2], true, false, true)
      check(#between > 3, label .. ": in between something is drawn", #between)
      check(places(between) == places(fullApp) and places(between) ~= places(app), label .. ": in between it was the full screen")
      check(places(back) == places(app), label .. ": back from full screen it is as before")
    end
  end
end

Stubs.releaseCard()
print(string.format("App mode corner: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
