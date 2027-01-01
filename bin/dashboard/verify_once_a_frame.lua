-- What a screen of Deck, Grid or Urban works out once in a frame and shows in several places: the battery's level, which the
-- ten segments of a gauge, drawn as twelve parts, are coloured by, and the reasons that block arming, which take the place of the bar's other texts.
--   lua5.3 bin/dashboard/verify_once_a_frame.lua
-- The nodes are asked as EdgeTX asks them (radio/src/lua/lua_lvgl_widget.cpp, callRefs): in the order they were made, first
-- whether a node is visible, then its colour, then its text, and each one a first time while the page is built.
--   the same frame  every segment and every text follows the state of the frame it is drawn in, never the one before;
--   once            a battery's segments work the level out once in a frame, in the battery view as well.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  if failures <= 20 then io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n") end
end

-- One frame: node -> { visible, color, text } as it is drawn.
local function frame(nodes)
  local drawn = {}
  for i, node in ipairs(nodes) do
    local one = { visible = true }
    if type(node.visible) == "function" then one.visible = node.visible() end
    if one.visible then
      if type(node.color) == "function" then one.color = node.color() else one.color = node.color end
      if type(node.text) == "function" then one.text = node.text() else one.text = node.text end
    end
    drawn[i] = one
  end
  return drawn
end

local clock = 1000
_G.getTime = function() return clock end
local function newState(values)
  local reads, held = {}, {}
  for k, v in pairs(values) do held[k] = v end
  local state = setmetatable({}, { __index = function(_, k) reads[k] = (reads[k] or 0) + 1 return held[k] end, __newindex = held })
  return state, held, reads
end

-- Counts how often the segments of a theme's batteries work the level out, and keeps the threshold each colour was made for.
local function watchSegments(Common)
  local seen = { asked = 0, thresholds = {} }
  local level, segments, inside = Common.fuelLevel, Common.fuelSegments, false
  Common.fuelLevel = function(...)
    local read, mine = level(...), inside
    return function() if mine then seen.asked = seen.asked + 1 end return read() end
  end
  Common.fuelSegments = function(...)
    inside = true
    local segment = segments(...)
    inside = false
    return function(threshold)
      local color, over = segment(threshold)
      seen.thresholds[color], seen.thresholds[over or color] = threshold, threshold
      return color, over
    end
  end
  return seen
end

local THEMES = { "urban", "grid", "deck" }
for _, theme in ipairs(THEMES) do
  local Layout = _G.rfsuite.require("widgets/dashboard/themes/" .. theme .. "/layout.lua")
  local Common = _G.rfsuite.require("widgets/dashboard/themes/" .. theme .. "/common.lua")
  local watched = watchSegments(Common)

  -- The battery of the flight screen, where the theme has one of segments.
  if Common.fuelGauge then
    local state, held, reads = newState({ themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, fuel = 0, fuelTelemetrySeen = false, batteryCellCount = 6 })
    local nodes = {}
    Common.fuelGauge(nodes, state, 0, 0, 120, 300)
    local segments = {}
    for i, node in ipairs(nodes) do if node.type == "rectangle" and type(node.color) == "function" then segments[#segments + 1] = i end end
    check(#segments == 12, theme .. ": ten segments and the two flat ends (control)", #segments)
    local C, lit, dark, colours = Common.C, 0, 0, {}
    for n = 0, 400 do
      held.fuel, held.fuelTelemetrySeen, held.mainPowerLost, held.packNotFull = (n * 37) % 101, n % 11 ~= 0, n % 13 == 5, n % 5 < 2
      reads.fuelTelemetrySeen, watched.asked = 0, 0
      local drawn = frame(nodes)
      -- Worked out here by itself: the fill's colour, and how many of ten steps are filled.
      local fuel = held.fuelTelemetrySeen and not held.mainPowerLost and held.fuel or nil
      local fill = fuel and (fuel <= 15 and C.bar_crit or fuel <= 30 and C.bar_low or held.packNotFull and C.bar_warn or C.bar_ok)
      local steps = fuel and fuel // 10 or 0
      local filled = 0
      for k, i in ipairs(segments) do
        local colour = drawn[i].color
        check(colour == fill or colour == C.empty, theme .. ", frame " .. n .. ", segment " .. k .. ": the frame's own colour", tostring(colour) .. " " .. tostring(fill))
        if colour ~= C.empty then filled = filled + 1; colours[colour] = true end
      end
      -- The top segment and the foot one are two nodes each.
      local want = steps + (steps >= 10 and 1 or 0) + (steps >= 1 and 1 or 0)
      check(filled == want, theme .. ", frame " .. n .. ": as many segments as the level says", filled .. ", not " .. want .. " at " .. tostring(fuel))
      lit, dark = lit + (filled > 0 and 1 or 0), dark + (filled == 0 and 1 or 0)
      check(watched.asked == 1, theme .. ", frame " .. n .. ": the level is worked out once by the segments", watched.asked)
      -- The figure over the battery looks at the level by itself.
      check(reads.fuelTelemetrySeen <= 2, theme .. ", frame " .. n .. ": nothing else of the battery asks", reads.fuelTelemetrySeen)
    end
    local seen = 0
    for _ in pairs(colours) do seen = seen + 1 end
    check(lit > 100 and dark > 50 and seen == 4, theme .. ": filled, empty and in all four colours (control)", lit .. " " .. dark .. " " .. seen)
  end

  -- The battery view, whose cell bar above the battery has a colour of its own.
  do
    local View = _G.rfsuite.require("widgets/dashboard/themes/" .. theme .. "/battview.lua")
    local state, held = newState({ themeConfig = {}, fuelLevels = { low = 30, critical = 15 }, fuel = 0, fuelTelemetrySeen = false, batteryCellCount = 6,
      voltage = 22.2, derived = {}, flight = { current = {}, last = {} }, scheme = "light" })
    local nodes, C, parts, lit = {}, Common.C, 0, 0
    View.build(nodes, { x = 0, y = 0, w = 800, h = 480 }, state, { action = function() end })
    for n = 0, 200 do
      held.fuel, held.fuelTelemetrySeen, held.mainPowerLost, held.packNotFull = (n * 37) % 101, n % 11 ~= 0, n % 13 == 5, n % 5 < 2
      watched.asked = 0
      local drawn = frame(nodes)
      check(watched.asked == 1, theme .. "'s battery view, frame " .. n .. ": the level is worked out once by the segments", watched.asked)
      local fuel = held.fuelTelemetrySeen and not held.mainPowerLost and held.fuel or nil
      local fill = fuel and (fuel <= 15 and C.bar_crit or fuel <= 30 and C.bar_low or held.packNotFull and C.bar_warn or C.bar_ok)
      for i, node in ipairs(nodes) do
        local threshold = watched.thresholds[node.color]
        if threshold then
          parts = parts + 1
          local want = fuel and fuel >= threshold and fill or C.empty
          if want ~= C.empty then lit = lit + 1 end
          check(drawn[i].color == want, theme .. "'s battery view, frame " .. n .. ", node " .. i .. ": the frame's own colour", drawn[i].color)
        end
      end
    end
    check(parts == 201 * 12 and lit > 500, theme .. "'s battery view: ten segments and the two flat ends (control)", parts .. " " .. lit)
  end

  -- The bar whose texts give way to the reasons.
  local state, held = newState({ themeConfig = {}, armDisableFlags = 0, derived = {}, rfConnected = true })
  local nodes = {}
  Layout.statsStatusBar(nodes, state, 0, 0, 800, 30, 0, 20, function() return 50 end)
  local stand, away = 0, 0
  check(#nodes == 5, theme .. ": the reasons and four texts (control)", #nodes)
  for n = 0, 300 do
    clock = clock + 30
    held.armDisableFlags = ({ 0, 0, 5, 128, 128, 0, 3 })[n % 7 + 1]
    local drawn, blocked = frame(nodes), held.armDisableFlags ~= 0
    check((drawn[1].text ~= "") == blocked, theme .. ", frame " .. n .. ": the reasons are told while there are any", drawn[1].text)
    for i = 2, #nodes do
      check(drawn[i].visible == not blocked, theme .. ", frame " .. n .. ": text " .. i .. " gives way in the very same frame", tostring(drawn[i].visible))
    end
    if blocked then away = away + 1 else stand = stand + 1 end
  end
  check(stand > 50 and away > 50, theme .. ": with and without reasons (control)")
end

Stubs.releaseCard()
say(string.format("once a frame: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
