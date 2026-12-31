-- Checks the gauge and tile fields themes declare, through the exported object entrypoints,
-- offline:
--
--   lua5.3 bin/dashboard/verify_gauge_render.lua
--
-- objects/gauge.lua's renderers are local, so every case goes through Wrapper.render with a box
-- and a state, and reads the node list it returns: the getters a scene hands to lvgl are called
-- the way the reactive sweep calls them. The accounting stubs supply EdgeTX and the module loader.
-- Exit status: 0 green, 1 failed expectations.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.install(ROOT)
Stubs.reset()

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  end
end

local Gauge = _G.rfsuite.require("widgets/dashboard/objects/gauge.lua")
local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
assert(type(Gauge) == "table" and type(Gauge.render) == "function", "objects/gauge.lua did not load")

local RECT = { x = 0, y = 0, w = 200, h = 100 }

local function render(box, state)
  local nodes = {}
  Gauge.render(nodes, RECT, box, state)
  return nodes
end

-- The fill of a bar: the one rectangle whose size is a getter.
local function fillSize(nodes)
  for _, n in ipairs(nodes) do
    if n.type == "rectangle" and type(n.size) == "function" then return n.size() end
  end
end

-- The value label: the first label whose text is a getter.
local function valueText(nodes)
  for _, n in ipairs(nodes) do
    if n.type == "label" and type(n.text) == "function" then return n.text() end
  end
end

local function arcEnd(nodes)
  for _, n in ipairs(nodes) do
    if n.type == "arc" and type(n.endAngle) == "function" then return n.endAngle() end
  end
end

local function flightState(live, max)
  return {
    derived = { rpm = live, esc_temp = live },
    flight = { armed = false, current = {}, last = {
      [Utils.statFields("rpm", "max")] = max,
      [Utils.statFields("esc_temp", "max")] = max,
    } },
  }
end

-- 1. A bar with stattype "max" fills to the flight's maximum, not to the live reading.
do
  local box = { type = "gauge", subtype = "bar", source = "rpm", stattype = "max", min = 0, max = 2000,
    gaugepaddingleft = 0, gaugepaddingright = 0 }
  local w = fillSize(render(box, flightState(500, 1500)))
  check(w == 150, "a max bar fills to the recorded 1500 of 2000 (" .. tostring(w) .. " of 200 px)")
  local live = { type = "gauge", subtype = "bar", source = "rpm", min = 0, max = 2000,
    gaugepaddingleft = 0, gaugepaddingright = 0 }
  w = fillSize(render(live, flightState(500, 1500)))
  check(w == 50, "a bar without stattype fills to the live 500 (" .. tostring(w) .. " px)")
end

-- 2. An arc with stattype "max" sweeps to the flight's maximum.
do
  local box = { type = "gauge", subtype = "arc", source = "rpm", stattype = "max", min = 0, max = 2000,
    arcstart = 0, arcend = 200 }
  local angle = arcEnd(render(box, flightState(500, 1500)))
  check(angle == 150, "a max arc sweeps to the recorded value (" .. tostring(angle) .. ")")
end

-- 2b. The maximum under an arc with arcmax: without a maxprefix (or with false) it is the
--     translated pattern widgets.dashboard.max_value, formatted around the value; a theme's own
--     maxprefix stays in front of the value.
do
  -- Every label whose text is a getter, in the order the arc pushes them.
  local function texts(nodes)
    local out = {}
    for _, n in ipairs(nodes) do
      if n.type == "label" and type(n.text) == "function" then out[#out + 1] = tostring(n.text()) end
    end
    return out
  end
  -- Exactly two getter labels: the live reading first, the maximum second.
  local function hasText(list, want)
    return #list == 2 and list[1] == "500" and list[2] == want
  end
  local function arcBox(prefix)
    return { type = "gauge", subtype = "arc", source = "rpm", min = 0, max = 2000, arcstart = 0, arcend = 200,
      arcmax = true, maxprefix = prefix, maxunit = "", maxdecimals = 0 }
  end
  local asked
  local function withPattern(pattern)
    local s = flightState(500, 1500)
    s.i18n = { t = function(key) asked = key return pattern end }
    return s
  end

  local list = texts(render(arcBox(nil), flightState(500, 1500)))
  check(hasText(list, "Max: 1500"), "without an i18n context the maximum reads Max: 1500 (" ..
    table.concat(list, " | ") .. ")")

  asked = nil
  list = texts(render(arcBox(nil), withPattern("%s max")))
  check(asked == "widgets.dashboard.max_value", "the label asks for widgets.dashboard.max_value (" ..
    tostring(asked) .. ")")
  check(hasText(list, "1500 max"), "a pattern with the word after the value puts it after (" ..
    table.concat(list, " | ") .. ")")

  list = texts(render(arcBox(false), withPattern("Peak value %s")))
  check(hasText(list, "Peak value 1500"), "maxprefix = false takes the pattern as an unset one does (" ..
    table.concat(list, " | ") .. ")")

  asked = nil
  list = texts(render(arcBox("Peak "), withPattern("%s max")))
  check(hasText(list, "Peak 1500"), "a theme's own maxprefix stays in front of the value (" ..
    table.concat(list, " | ") .. ")")
  check(asked == nil, "with its own maxprefix the arc does not ask for the pattern")
end

-- 3. With Fahrenheit chosen, a temperature bar labels the value in Fahrenheit, as it fills.
do
  _G.rfsuite.preferences = _G.rfsuite.preferences or {}
  _G.rfsuite.preferences.localizations = { temperature_unit = 1 }
  for _, orientation in ipairs({ "horizontal", "vertical" }) do
    local box = { type = "gauge", subtype = "bar", gaugeorientation = orientation, source = "esc_temp",
      stattype = "max", min = 0, max = 150 }
    local text = valueText(render(box, flightState(40, 100)))
    check(text == "212°F", orientation .. " bar labels 100 °C as 212°F (" .. tostring(text) .. ")")
  end
  _G.rfsuite.preferences.localizations = nil
end

-- 4. Paddings larger than the panel leave the bar inside the tile.
do
  local box = { type = "gauge", subtype = "bar", source = "rpm", min = 0, max = 2000,
    gaugepaddingtop = 300, gaugepaddingbottom = 300, gaugepaddingleft = 500, gaugepaddingright = 500 }
  local nodes = render(box, flightState(1000, 1000))
  local inside = true
  for _, n in ipairs(nodes) do
    if n.type == "rectangle" and n.filled then
      if n.x < RECT.x or n.y < RECT.y or n.x + n.w > RECT.x + RECT.w or n.y + n.h > RECT.y + RECT.h
        or n.w < 1 or n.h < 1 then
        inside = false
      end
    end
  end
  check(inside, "a bar with oversized paddings stays inside its tile")
  local labelsInside = true
  for _, n in ipairs(nodes) do
    if n.type == "label" and (n.x < RECT.x or n.w < 1 or n.x + n.w > RECT.x + RECT.w) then
      labelsInside = false
    end
  end
  check(labelsInside, "its value label stays inside the tile too")
end

-- 4a. An arc without a value is drawn in one grey, whatever it is graded by: a percentage not read is no empty pack.
do
  local function arcColor(source, unit, value, thresholds)
    local state = { derived = { [source] = value }, fuelLevels = { low = 30, critical = 15 } }
    local nodes = render({ type = "gauge", subtype = "arc", source = source, unit = unit, min = 0, max = 100, thresholds = thresholds }, state)
    local color = nil
    for _, node in ipairs(nodes) do if node.type == "arc" and type(node.color) == "function" then color = node.color() end end
    return color
  end
  local none = arcColor("rpm", "rpm", nil)
  local steps = { { value = 15, fillcolor = RED }, { value = 30, fillcolor = ORANGE } }
  check(none ~= nil and none ~= arcColor("rpm", "rpm", 50) and arcColor("smartfuel", "%", 0) ~= none and arcColor("smartfuel", "%", 0) ~= arcColor("smartfuel", "%", 80),
    "control: an empty pack has a colour of its own")
  for _, source in ipairs({ "smartfuel", "fuel", "link" }) do
    check(arcColor(source, "%", nil) == none, "the arc of " .. source .. " without a value is grey")
    check(arcColor(source, "%", nil, steps) == none, "the arc of " .. source .. " without a value is grey, with thresholds")
  end
end

-- 4b. A min or max the source keeps no record of draws no value, as a stats box does, and not
--     the live reading.
do
  local box = { type = "gauge", subtype = "bar", source = "esc_temp", stattype = "min", min = 0, max = 150,
    gaugepaddingleft = 0, gaugepaddingright = 0 }
  local nodes = render(box, flightState(40, 100))
  check(fillSize(nodes) == 0, "an unrecorded min leaves the bar empty (" .. tostring(fillSize(nodes)) .. ")")
  local text = valueText(nodes)
  check(type(text) == "string" and string.find(text, "--", 1, true) == 1,
    "an unrecorded min is labelled as no value (" .. tostring(text) .. ")")
end

-- 5. The tile frame: named colours, and fields given as functions of the box and the state.
do
  local nodes = {}
  Utils.drawContainer(nodes, RECT, { bordercolor = "cyan" }, {})
  check(#nodes == 2 and nodes[2].color ~= WHITE, "bordercolor = \"cyan\" is not drawn white")

  local seenBox, seenState
  local box = { bgcolor = false, rounded = function() return 6 end,
    bordercolor = function(b, s) seenBox, seenState = b, s return RED end,
    borderwidth = function() return 3 end }
  local state = { tag = true }
  nodes = {}
  Utils.drawContainer(nodes, RECT, box, state)
  check(#nodes == 1, "bgcolor = false draws the frame and no fill")
  local frame = nodes[1]
  check(frame and frame.color == RED and frame.thickness == 3 and frame.rounded == 6,
    "functional frame fields are resolved at build")
  check(seenBox == box and seenState == state, "a functional bordercolor is called with the box and the state")
end

-- 6. Percentage arcs: a fuel arc is graded red, orange and green at 15 % and 30 %, low being bad.
--    A throttle arc is not: low throttle is no warning, so its arc keeps the plain fill and its
--    number the box's text colour. A theme's own thresholds and the alertpct / warnpct knobs
--    still decide where a box states them.
do
  local ALERT, WARN, OK = lcd.RGB(255, 0, 0), lcd.RGB(255, 128, 0), lcd.RGB(0, 255, 0)
  local NAMES = { [ALERT] = "red", [WARN] = "orange", [OK] = "green", [WHITE] = "white", [YELLOW] = "yellow",
    [BLUE] = "blue", [CYAN] = "cyan" }
  local function name(c) return NAMES[c] or tostring(c) end

  -- The value arc: the arc whose end angle is a getter; its colour is a getter too.
  local function arcColor(nodes)
    for _, n in ipairs(nodes) do
      if n.type == "arc" and type(n.endAngle) == "function" then
        if type(n.color) == "function" then return n.color() end
        return n.color
      end
    end
  end
  -- The value label's colour, resolved once at build or as a getter.
  local function valueColor(nodes)
    for _, n in ipairs(nodes) do
      if n.type == "label" and type(n.text) == "function" then
        if type(n.color) == "function" then return n.color() end
        return n.color
      end
    end
  end
  local function liveState(source, value)
    return { derived = { [source] = value } }
  end
  local function arc(source, extra)
    local box = { type = "gauge", subtype = "arc", source = source, unit = "%", min = 0, max = 100,
      textcolor = YELLOW, bgcolor = BLACK }
    for k, v in pairs(extra or {}) do box[k] = v end
    return box
  end

  -- A throttle arc without thresholds, as @AERC and @RT-RC Nitro ship it.
  for _, v in ipairs({ 10, 25, 95 }) do
    local nodes = render(arc("throttle_percent"), liveState("throttle_percent", v))
    check(arcColor(nodes) == OK, "a throttle arc at " .. v .. " % keeps the plain fill (" .. name(arcColor(nodes)) .. ")")
    check(valueColor(nodes) == YELLOW,
      "a throttle arc's number at " .. v .. " % is in the box's text colour (" .. name(valueColor(nodes)) .. ")")
  end

  -- Disarmed at 0 %: the number, not the empty arc, is what a pilot sees.
  do
    local nodes = render(arc("throttle_percent"), liveState("throttle_percent", 0))
    check(valueColor(nodes) == YELLOW, "a throttle arc's number at 0 % is in the box's text colour ("
      .. name(valueColor(nodes)) .. ")")
  end

  -- The highest throttle of the flight is a throttle reading too.
  do
    local state = { flight = { armed = false, current = {},
      last = { [Utils.statFields("throttle_percent", "max")] = 10 } } }
    local nodes = render(arc("throttle_percent", { stattype = "max" }), state)
    check(arcColor(nodes) == OK, "a max-throttle arc at 10 % keeps the plain fill (" .. name(arcColor(nodes)) .. ")")
    check(valueColor(nodes) == YELLOW, "a max-throttle arc's number is in the box's text colour ("
      .. name(valueColor(nodes)) .. ")")
  end

  -- @AERC Nitro: thresholds that set the fill only. The arc follows them; the number keeps the
  -- box's text colour rather than turning red below 15 %.
  do
    local box = arc("throttle_percent", { thresholds = { { value = 89, fillcolor = BLUE }, { value = 100, fillcolor = GREEN } } })
    local nodes = render(box, liveState("throttle_percent", 10))
    check(arcColor(nodes) == BLUE, "fill-only thresholds still colour a throttle arc (" .. name(arcColor(nodes)) .. ")")
    check(valueColor(nodes) == YELLOW, "with fill-only thresholds a throttle number at 10 % keeps the text colour ("
      .. name(valueColor(nodes)) .. ")")
  end

  -- @Kevd: thresholds with both colours decide both, as before.
  do
    local box = arc("throttle_percent", { thresholds = { { value = 70, fillcolor = GREEN, textcolor = CYAN },
      { value = 100000, fillcolor = RED, textcolor = CYAN } } })
    local nodes = render(box, liveState("throttle_percent", 90))
    check(arcColor(nodes) == RED and valueColor(nodes) == CYAN,
      "full thresholds decide a throttle arc's fill and number (" .. name(arcColor(nodes)) .. ", " .. name(valueColor(nodes)) .. ")")
  end

  -- A theme that asks for percentage grading on a throttle arc still gets it.
  do
    local nodes = render(arc("throttle_percent", { alertpct = 20, warnpct = 40 }), liveState("throttle_percent", 30))
    check(arcColor(nodes) == WARN and valueColor(nodes) == WARN,
      "warnpct opts a throttle arc into grading (" .. name(arcColor(nodes)) .. ", " .. name(valueColor(nodes)) .. ")")
  end

  -- The fuel arc keeps the rule, arc and number alike.
  for _, case in ipairs({ { 10, ALERT }, { 25, WARN }, { 60, OK } }) do
    local nodes = render(arc("smartfuel"), liveState("smartfuel", case[1]))
    check(arcColor(nodes) == case[2] and valueColor(nodes) == case[2],
      "a fuel arc at " .. case[1] .. " % is " .. name(case[2]) .. " (" .. name(arcColor(nodes)) .. ", "
      .. name(valueColor(nodes)) .. ")")
  end
end

print(string.format("%d gauge and tile checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
