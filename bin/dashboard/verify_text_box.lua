-- The text a box of a dashboard shows for a reading, and its colour, frame by frame (widgets/dashboard/objects/text/telemetry.lua).
--   lua5.3 bin/dashboard/verify_text_box.lua
-- Every kind of box is drawn through a run of readings that move, stand still, go and come back, and each frame is compared with
-- the text worked out here from that frame's reading: the unit of the settings, the transform (a word, a factor or a function),
-- the decimals, the unit, and the source given as a function, and those functions answering something else from frame to frame.
--   standing still  a reading that has not moved is not worked on again, unless a part of the box is a function.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()

local failures, checks = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual == expected then return end
  failures = failures + 1
  if failures <= 15 then io.stderr:write("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual) .. "\n") end
end

local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
local Text = _G.rfsuite.require("widgets/dashboard/objects/text/telemetry.lua")
local RECT = { x = 0, y = 0, w = 200, h = 100 }

local function moved(value, transform)
  if type(value) ~= "number" then return value end
  if transform == "floor" then return math.floor(value)
  elseif transform == "ceil" then return math.ceil(value)
  elseif transform == "round" then return math.floor(value + 0.5)
  elseif type(transform) == "number" then return value * transform end
  return value
end

-- What stands in the box, worked out from nothing but the reading and what the box says in this frame.
local function wanted(reading, source, transform, decimals, unit, fahrenheit, feet)
  local value = reading
  if source == "esc_temp" or source == "mcu_temp" then
    unit = "°C"
    if fahrenheit and type(value) == "number" then value, unit = value * 9 / 5 + 32, "°F" end
  elseif source == "altitude" and feet then
    if type(value) == "number" then value = value * 3.28084 end
    unit, decimals = "ft", nil
  end
  value = moved(value, transform)
  local text
  if value == nil then text = "--"
  elseif type(value) ~= "number" then text = tostring(value)
  elseif decimals then text = string.format("%." .. decimals .. "f", value)
  else text = tostring(math.floor(value + 0.5)) end
  return text .. (unit or "")
end

-- Moving, standing, gone, back at the same figure, back at another, changes too small to show, and one that rounding takes to a limit.
local RUN = { 48.2, 48.2, 48.2, 48.4, 48.4, 51.7, nil, nil, 51.7, 51.7, 12, 12, 0, 0, nil, 0, -3.5, -3.5, 48.2, 95.5, 95.5, 120.25, 120.25, 48.2, 50.2 }
local LAST = 25
local LIMITS = { { value = 50, textcolor = 11 }, { value = 100, textcolor = 22 }, { value = 1000, textcolor = 33 } }

-- The first limit the reading does not pass, behind the transform. A temperature and its limits are in the unit of the settings,
-- a height is in metres also where its text is in feet.
local function wantedColour(reading, source, transform, fahrenheit)
  if reading == nil then return WHITE end
  local inF = fahrenheit and (source == "esc_temp" or source == "mcu_temp")
  local value = moved(inF and reading * 9 / 5 + 32 or reading, transform)
  for _, limit in ipairs(LIMITS) do
    if value <= (inF and limit.value * 9 / 5 + 32 or limit.value) then return limit.textcolor end
  end
  return WHITE
end
eq(wantedColour(120.25, "rpm", 0.1, false), 11, "a tenth of 120.25 is under the first limit (control)")
eq(wantedColour(120.25, "rpm", nil, false), 33, "and 120.25 itself is not (control)")

local boxes, dynamic = 0, 0
for _, fahrenheit in ipairs({ false, true }) do
  for _, feet in ipairs({ false, true }) do
    _G.rfsuite.preferences = { localizations = { temperature_unit = fahrenheit and 1 or 0, altitude_unit = feet and 1 or 0 } }
    for _, source in ipairs({ "voltage", "rpm", "esc_temp", "mcu_temp", "altitude", "TPWR" }) do
      for _, transform in ipairs({ false, "floor", "ceil", "round", 0.1, "moving" }) do
        for _, decimals in ipairs({ false, 0, 2, "moving" }) do
          for _, unit in ipairs({ false, "V", "moving" }) do
            for _, way in ipairs({ "plain", "function" }) do
              local frame = 0
              -- A part given as a function: another answer from frame to frame, also while the reading stands.
              local function part(kind)
                if kind == "transform" then return frame % 3 == 0 and "floor" or frame % 3 == 1 and 2 or nil end
                if kind == "decimals" then return frame % 2 + 1 end
                return frame % 4 < 2 and "a" or "b"
              end
              local function given(value, kind)
                if value == "moving" then return function() return part(kind) end end
                return value or nil
              end
              -- The other source has the same figure and another unit, so only its name tells the two apart.
              local other = way == "function" and source == "voltage" and "esc_temp" or source
              local box = { type = "text", subtype = "telemetry", transform = given(transform, "transform"), decimals = given(decimals, "decimals"),
                unit = given(unit, "unit"), source = source, thresholds = LIMITS }
              if way == "function" then box.source = function() return frame % 5 < 3 and source or other end end
              local state = { zoneW = 800, zoneH = 458, derived = {} }
              local nodes = {}
              Text.render(nodes, RECT, box, state, nil, Utils)
              local node = nodes[1]
              boxes = boxes + 1
              if transform == "moving" or decimals == "moving" or unit == "moving" or way == "function" then dynamic = dynamic + 1 end
              for i = 1, LAST do
                frame = i
                local reading = RUN[i]
                state.voltage, state.rpm, state.escTemp, state.mcuTemp = reading, reading, reading, reading
                state.derived = { altitude = reading, TPWR = reading }
                local from = way == "function" and box.source() or source
                -- Written out: the part may answer nil.
                local change = transform
                if transform == "moving" then change = part("transform") end
                local text = wanted(reading, from, change, decimals == "moving" and part("decimals") or decimals or nil,
                  unit == "moving" and part("unit") or unit or nil, fahrenheit, feet)
                local label = string.format("%s%s%s, transform %s, decimals %s, unit %s, source %s, frame %d", source, fahrenheit and ", F" or "", feet and ", ft" or "",
                  tostring(transform), tostring(decimals), tostring(unit), way, i)
                -- EdgeTX asks for the colour first, the text behind it, and either again in the next frame.
                local colour = type(node.color) == "function" and node.color() or node.color
                eq(type(node.text) == "function" and node.text() or node.text, text, label)
                eq(colour, wantedColour(reading, from, change, fahrenheit), label .. ", colour")
              end
            end
          end
        end
      end
    end
  end
end
eq(boxes, 4 * 6 * 6 * 4 * 3 * 2, "every kind of box was drawn (control)")
eq(dynamic > 1000, true, "with parts given as functions among them (control)")

-- Standing still: not worked on, but where a part is a function.
do
  _G.rfsuite.preferences = { localizations = { temperature_unit = 1, altitude_unit = 0 } }
  local worked, plain = 0, Utils.applyTransform
  local watch = setmetatable({ applyTransform = function(...) worked = worked + 1 return plain(...) end }, { __index = Utils })
  local function draw(box, frames)
    local nodes, state = {}, { zoneW = 800, zoneH = 458, escTemp = 60, derived = {} }
    Text.render(nodes, RECT, box, state, nil, watch)
    worked = 0
    for _ = 1, frames do nodes[1].text() if type(nodes[1].color) == "function" then nodes[1].color() end end
    return worked, state, nodes[1]
  end
  local n, state, node = draw({ source = "esc_temp", transform = "floor", thresholds = LIMITS }, 50)
  eq(n, 2, "a reading that stands is worked on once for its text and once for its colour")
  state.escTemp = 61
  node.text() node.color()
  eq(worked, 4, "one that moves is worked on again")
  eq((draw({ source = "esc_temp", transform = function() return "floor" end, thresholds = LIMITS }, 50)), 100, "a transform given as a function is asked in every frame")
end

Stubs.releaseCard()
say(string.format("text box: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
