-- Checks that a box's thresholds grade the state field the box prints, for the time objects
-- (flight clock, flight count, lifetime total) and for the stats text box, after the box's
-- transform, offline:
--
--   lua5.3 bin/dashboard/verify_threshold_value.lua
--
-- Every case goes through the exported wrappers (objects/time.lua, objects/text.lua) with a box
-- and a state, and reads the value label they push: its text getter and its colour getter are
-- called the way the reactive sweep calls them, then the state is changed and both are called
-- again. A box carries text thresholds the way a user theme writes them, with named colours, and
-- its own textcolor for a value above every threshold. The accounting stubs supply EdgeTX and the
-- module loader.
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

local Time = _G.rfsuite.require("widgets/dashboard/objects/time.lua")
local Text = _G.rfsuite.require("widgets/dashboard/objects/text.lua")
local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
assert(type(Time) == "table" and type(Time.render) == "function", "objects/time.lua did not load")
assert(type(Text) == "table" and type(Text.render) == "function", "objects/text.lua did not load")

local RED = Utils.normalizeColor("red", nil)
local ORANGE = Utils.normalizeColor("orange", nil)
local YELLOW = Utils.normalizeColor("yellow", nil)
assert(type(RED) == "number" and type(ORANGE) == "number" and type(YELLOW) == "number",
  "the named colours did not resolve")
assert(RED ~= ORANGE and ORANGE ~= YELLOW and RED ~= YELLOW, "the named colours are not distinct")
local NAMES = { [RED] = "red", [ORANGE] = "orange", [YELLOW] = "yellow" }
local function colourName(c) return NAMES[c] or tostring(c) end

local RECT = { x = 0, y = 0, w = 200, h = 100 }

-- The value label: the label whose text is a getter.
local function valueLabel(nodes)
  for _, n in ipairs(nodes) do
    if n.type == "label" and type(n.text) == "function" then return n end
  end
end

local function colourOf(label)
  if type(label.color) == "function" then return label.color() end
  return label.color
end

-- A box with two text thresholds, as a user theme writes them, and its own colour above both.
local function thresholdBox(fields, low, high)
  local box = {
    thresholds = {
      { value = low, textcolor = "red" },
      { value = high, textcolor = "orange" },
    },
    textcolor = "yellow",
  }
  for k, v in pairs(fields) do box[k] = v end
  return box
end

-- Renders the box once, then walks the state through `steps`: each sets the state, and names the
-- text and the colour the label must show for it.
local function walk(name, wrapper, box, state, steps)
  local nodes = {}
  wrapper.render(nodes, RECT, box, state)
  local label = valueLabel(nodes)
  check(label ~= nil, name .. ": pushes a value label")
  if not label then return end
  check(type(label.color) == "function", name .. ": with text thresholds the colour is a getter")
  for _, step in ipairs(steps) do
    step.set(state)
    local text = label.text()
    local colour = colourOf(label)
    if step.text ~= nil then
      check(text == step.text, string.format("%s, %s: prints %s (%s)", name, step.what, step.text, tostring(text)))
    end
    check(colour == step.colour, string.format("%s, %s: is %s (%s)", name, step.what,
      colourName(step.colour), colourName(colour)))
  end
end

local function setField(field, value)
  return function(state) state[field] = value end
end

-- 1. The flight clock is graded by the seconds it prints.
walk("time/flight", Time, thresholdBox({ type = "time", subtype = "flight" }, 60, 600),
  { flightSeconds = 0 }, {
  { what = "at 5 min", set = setField("flightSeconds", 300), text = "05:00", colour = ORANGE },
  { what = "at 15 min", set = setField("flightSeconds", 900), text = "15:00", colour = YELLOW },
  { what = "at 30 s", set = setField("flightSeconds", 30), text = "00:30", colour = RED },
})

-- 2. The flight count is graded by the count it prints.
walk("time/count", Time, thresholdBox({ type = "time", subtype = "count" }, 2, 10),
  { flights = 0 }, {
  { what = "at 5 flights", set = setField("flights", 5), text = "5", colour = ORANGE },
  { what = "at 50 flights", set = setField("flights", 50), text = "50", colour = YELLOW },
  { what = "at 1 flight", set = setField("flights", 1), text = "1", colour = RED },
})

-- 3. Control: the lifetime total, the same shape, already read the field it prints.
walk("time/total (control)", Time, thresholdBox({ type = "time", subtype = "total" }, 60, 600),
  { totalFlightSeconds = 0 }, {
  { what = "at 5 min", set = setField("totalFlightSeconds", 300), colour = ORANGE },
  { what = "at 15 min", set = setField("totalFlightSeconds", 900), colour = YELLOW },
  { what = "at 30 s", set = setField("totalFlightSeconds", 30), colour = RED },
})

-- 4. A stats box whose stattype the text getter answers with the live value is graded by it.
local function setDerived(value)
  return function(state) state.derived.rpm = value end
end
for _, stattype in ipairs({ "count", "time" }) do
  walk("text/stats stattype " .. stattype, Text,
    thresholdBox({ type = "text", subtype = "stats", source = "rpm", stattype = stattype }, 1000, 2000),
    { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
    { what = "at 1500", set = setDerived(1500), text = "1500", colour = ORANGE },
    { what = "at 2500", set = setDerived(2500), text = "2500", colour = YELLOW },
    { what = "at 500", set = setDerived(500), text = "500", colour = RED },
  })
end

-- 5. Controls: a stats box without a stattype, and one reading a recorded maximum.
walk("text/stats no stattype (control)", Text,
  thresholdBox({ type = "text", subtype = "stats", source = "rpm" }, 1000, 2000),
  { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
  { what = "at 1500", set = setDerived(1500), text = "1500", colour = ORANGE },
  { what = "at 2500", set = setDerived(2500), text = "2500", colour = YELLOW },
})
do
  local key = Utils.statFields("rpm", "max")
  local function setMax(value)
    return function(state) state.flight.last[key] = value end
  end
  walk("text/stats stattype max (control)", Text,
    thresholdBox({ type = "text", subtype = "stats", source = "rpm", stattype = "max" }, 1000, 2000),
    { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
    { what = "max 1500", set = setMax(1500), text = "1500", colour = ORANGE },
    { what = "max 2500", set = setMax(2500), text = "2500", colour = YELLOW },
  })
end

-- 6. The box's transform: the text applies it before printing, so the colour grades the
-- transformed number, on every path the stats colour getter reads.
for _, stattype in ipairs({ "count", "none" }) do
  local fields = { type = "text", subtype = "stats", source = "rpm", transform = 2 }
  if stattype ~= "none" then fields.stattype = stattype end
  walk("text/stats " .. stattype .. " transform 2", Text, thresholdBox(fields, 1000, 2000),
    { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
    { what = "at 750", set = setDerived(750), text = "1500", colour = ORANGE },
    { what = "at 1500", set = setDerived(1500), text = "3000", colour = YELLOW },
    { what = "at 400", set = setDerived(400), text = "800", colour = RED },
  })
end
walk("text/stats none transform floor", Text,
  thresholdBox({ type = "text", subtype = "stats", source = "rpm", transform = "floor" }, 1000, 2000),
  { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
  { what = "at 1000.6", set = setDerived(1000.6), text = "1000", colour = RED },
  { what = "at 2000.6", set = setDerived(2000.6), text = "2000", colour = ORANGE },
})
do
  local key = Utils.statFields("rpm", "max")
  local function setMax(value)
    return function(state) state.flight.last[key] = value end
  end
  walk("text/stats max transform 2", Text,
    thresholdBox({ type = "text", subtype = "stats", source = "rpm", stattype = "max", transform = 2 }, 1000, 2000),
    { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
    { what = "max 750", set = setMax(750), text = "1500", colour = ORANGE },
    { what = "max 1500", set = setMax(1500), text = "3000", colour = YELLOW },
  })
end

-- 7. The colour is re-evaluated whenever the value before the transform changes, as the text is:
-- a box colour given as a function of the state still follows a change that the floor hides,
walk("text/stats floor, box colour a function", Text, {
  type = "text", subtype = "stats", source = "rpm", transform = "floor",
  thresholds = { { value = 0, textcolor = "red" } },
  textcolor = function(_, state) return (state.derived.rpm < 1500.5) and "yellow" or "orange" end,
}, { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
  { what = "at 1500.1", set = setDerived(1500.1), text = "1500", colour = YELLOW },
  { what = "at 1500.9", set = setDerived(1500.9), text = "1500", colour = ORANGE },
})
-- and a transform given as a function does not move the colour on a frame the text is not
-- re-evaluated on (the value unchanged).
walk("text/stats transform a function", Text,
  thresholdBox({ type = "text", subtype = "stats", source = "rpm",
    transform = function(_, state) return state.flight.armed and 2 or 1 end }, 1000, 2000),
  { derived = { rpm = 0 }, flight = { armed = false, current = {}, last = {} } }, {
  { what = "disarmed at 750", set = setDerived(750), text = "750", colour = RED },
  { what = "armed, value unchanged", set = function(state) state.flight.armed = true end, colour = RED },
})

Stubs.releaseCard()

print(string.format("%d threshold value checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
