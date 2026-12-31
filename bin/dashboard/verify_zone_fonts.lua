-- A font given as a function that goes by the zone's size alone is asked once for a scene (widgets/dashboard/objects/common.lua,
-- staticFont); any other font function is asked in every frame.
--   lua5.3 bin/dashboard/verify_zone_fonts.lua
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()

local failures, checks = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual == expected then return end
  failures = failures + 1
  io.stderr:write("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual) .. "\n")
end

local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
local Common = _G.rfsuite.require("widgets/dashboard/themes/@aerc/common.lua")

local function scene(boxes, w, h)
  _G.LCD_W, _G.LCD_H = w >= 700 and 800 or 480, h > 320 and 480 or 320
  local state = { zoneW = w, zoneH = h, fuelLevels = { low = 30, critical = 15 }, themeConfig = {}, derived = {}, escTemp = 40, bec_voltage = 8, voltage = 24, rpm = 0,
    profile = 1, rateProfile = 1, flights = 3, rfConnected = true }
  local nodes = Engine.build({ x = 0, y = 0, w = w, h = h }, state, { layout = { cols = 6, rows = 12, padding = 2 }, boxes = boxes })
  local fonts, moving = {}, 0
  local function walk(list)
    for _, node in ipairs(list) do
      if type(node.font) == "function" then moving = moving + 1 end
      local font = type(node.font) == "function" and node.font() or node.font
      if font then fonts[font] = (fonts[font] or 0) + 1 end
      if type(node.children) == "table" then walk(node.children) end
    end
  end
  walk(nodes)
  return fonts, moving, nodes
end

-- @AERC's pages: the font the function names for the width, and no function left in the scene that names one.
local seen, still = 0, 0
for _, phase in ipairs({ "preflight", "inflight" }) do
  local module = _G.rfsuite.require("widgets/dashboard/themes/@aerc/" .. phase .. ".lua")
  for _, size in ipairs({ { 800, 458 }, { 760, 458 }, { 759, 458 }, { 480, 272 } }) do
    local wanted = {}
    for i, box in ipairs(module.boxes) do
      for _, key in ipairs({ "font", "value_font" }) do
        if type(box[key]) == "function" then
          local label = phase .. " box " .. i .. " at " .. size[1]
          eq(box[key] == Common.compactStatsFont or box[key] == Common.gaugeValueFont, true, label .. ": one of the theme's two")
          local alone = {}
          for k, v in pairs(box) do alone[k] = v end
          alone.col, alone.row, alone.colspan, alone.rowspan = 1, 1, 3, 6
          local fonts, moving = scene({ alone }, size[1], size[2])
          local want = box[key](box, { zoneW = size[1] })
          -- A box that shrinks its font for a long text goes by the text as well.
          if box.autosize_chars == nil then
            eq(moving, 0, label .. ": no font is asked frame by frame")
            still = still + 1
          end
          eq((fonts[want] or 0) > 0, true, label .. ": the font of that width")
          wanted[want] = true
          seen = seen + 1
        end
      end
    end
  end
end
eq(seen >= 24 and still >= 16, true, "boxes with a font function were drawn (control, " .. seen .. ", " .. still .. " without another way)")
eq(Common.gaugeValueFont(nil, { zoneW = 759 }) ~= Common.gaugeValueFont(nil, { zoneW = 760 }), true, "the width changes the font (control)")

-- A theme's own function, which may go by anything.
local size = MIDSIZE
local _, moving, nodes = scene({ { col = 1, row = 1, colspan = 2, rowspan = 2, type = "text", subtype = "telemetry", source = "voltage", font = function() return size end } }, 800, 458)
eq(moving, 1, "any other font function stays in the scene")
for _, node in ipairs(nodes) do
  if type(node.font) == "function" then
    eq(node.font(), MIDSIZE, "and answers")
    size = DBLSIZE
    nodes.other = node
  end
end
eq(nodes.other ~= nil and nodes.other.text() ~= nil, true, "its label is there (control)")

Stubs.releaseCard()
say(string.format("zone fonts: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
