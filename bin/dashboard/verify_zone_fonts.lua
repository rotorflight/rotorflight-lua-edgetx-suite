-- A font given as a function that goes by the zone's size alone is asked once for a scene (widgets/dashboard/objects/common.lua,
-- staticFont); any other font function stays in the scene, a gauge's asked in every frame, a telemetry box's with its next text.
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
  local fonts, moving = {}, {}
  local function walk(list)
    for _, node in ipairs(list) do
      local font = node.font
      if type(font) == "function" then
        moving[#moving + 1] = node
        font = font()
      end
      if font then fonts[font] = (fonts[font] or 0) + 1 end
      if type(node.children) == "table" then walk(node.children) end
    end
  end
  walk(nodes)
  return fonts, moving, state
end

-- @AERC's pages: the font the function names for the width, and no function left in the scene, but where the text picks the font too.
local seen, still = 0, 0
for _, phase in ipairs({ "preflight", "inflight" }) do
  local module = _G.rfsuite.require("widgets/dashboard/themes/@aerc/" .. phase .. ".lua")
  for _, size in ipairs({ { 800, 458 }, { 760, 458 }, { 759, 458 }, { 480, 272 } }) do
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
            eq(#moving, 0, label .. ": no font is asked frame by frame")
            still = still + 1
          end
          eq((fonts[want] or 0) > 0, true, label .. ": the font of that width")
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
local function own() return size end
for label, box in pairs({
  ["a text box"] = { type = "text", subtype = "telemetry", source = "voltage", font = own },
  ["a gauge"] = { type = "gauge", source = "voltage", min = 0, max = 50, value_font = own } }) do
  box.col, box.row, box.colspan, box.rowspan = 1, 1, 3, 6
  size = MIDSIZE
  local _, moving, state = scene({ box }, 800, 458)
  eq(#moving, 1, label .. ": any other font function stays in the scene")
  if moving[1] then
    eq(moving[1].font(), MIDSIZE, label .. ": and answers")
    eq(moving[1].text() ~= nil, true, label .. ": its label is there (control)")
    size = DBLSIZE
    if box.type == "text" then state.voltage = 25 end
    eq(moving[1].font(), DBLSIZE, label .. ": another answer is another font in the same scene")
  end
end

Stubs.releaseCard()
say(string.format("zone fonts: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
