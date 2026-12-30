-- The battery detail view of the Deck, Grid and Urban themes (their init.lua registers it as
-- `<theme>_battery`, in full screen only): the main pack in detail, opened by a tap on the flight
-- view's battery.
--
-- Beside the title: the battery profile in force, its cells and its capacity, and in front of them the name of the pack the
-- pilot picked, where that pack belongs to the profile. Then three parts, top to bottom:
--
--   * The cell voltage as a bar on a scale around the flight controller's own cell limits --
--     its minimum, warning and full cell voltage, each marked on the bar -- with the figure
--     beside it and the three limits written out under it. The fill turns at the same limits.
--   * The pack as a battery laid on its side, filling towards the terminal: the fuel figure in
--     the middle, the cell count in a pill at one end and the used capacity, of the profile's, at the other. Its steps and
--     colours are the flight view's battery's (common.lua, M.fuelLevel), so the two cannot
--     disagree about how full the pack is.
--   * One line: the pack voltage, the least cell voltage of the flight, and the reserve the
--     fuel figure keeps back.
--
-- The cell limits and the reserve are the flight controller's, read on connect into the session
-- (tasks/events/common/battery_config.lua). They are read when the view is BUILT and are terms
-- of its render key, so the view rebuilds once when they arrive or change and no per-frame
-- closure reads the session. Before they are on file the scale has no marks, the limits read
-- `-` and the bar takes no colour of verdict.
--
-- The cell voltage is the pack voltage over the cell count, as the flight view's cell row
-- reads it: no telemetry carries the voltage of each cell. So the least cell voltage is the
-- least the pack reached over the cell count, from the flight record the statistics view reads.
--
-- `theme` is what it draws with: the shipped theme whose files it takes, handed in by name by the file of the
-- same name there (themes/<theme>/battview.lua), or for any other theme a table with the kit (detail.lua).

local theme = ...

local function requireModule(path)
  if _G.rfsuite and type(_G.rfsuite.require) == "function" then
    local mod = _G.rfsuite.require(path)
    if type(mod) == "table" then return mod end
  end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, mode)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then return mod end
  end
  return nil
end

local K = type(theme) == "table" and theme.kit or requireModule("widgets/dashboard/themes/" .. theme .. "/viewkit.lua") or {}
local Reserve = requireModule("lib/smartfuel_reserve.lua")

local M = {}

-- What a memo holds before its first reading: no reading equals it.
local UNSET = {}

-- How far the scale reaches past the limits it marks, in volts per cell: a little below the
-- minimum, so a pack at its minimum still shows a fill, and a little above full.
local SCALE_BELOW = 0.15
local SCALE_ABOVE = 0.10
-- The scale where no limits are on file.
local SCALE_MIN = 3.0
local SCALE_MAX = 4.3

-- The pills behind the two small figures in the battery: black, partly see-through, so the
-- figure on them reads on every segment colour, the empty one included.
local PILL_OPACITY = 140

local function session()
  return type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
end

local function batteryConfig(s)
  return s and (s.batteryConfig or s.battery_config) or nil
end

-- A cell voltage from the battery configuration, in volts, or nil where none is on file. MSP
-- BATTERY_CONFIG carries centivolts; the runtime's own reader (runtime.lua, normalizeCellVoltage)
-- takes the other encodings a stored value may be in as well, and so does this one.
local function cellVolts(cfg, key)
  local v = tonumber(cfg and cfg[key])
  if v == nil or v <= 0 then return nil end
  if v >= 1000 then v = v / 1000
  elseif v >= 100 then v = v / 100
  elseif v > 10 then v = v / 10 end
  return v
end

-- The three limits, the reserve and the cell count, as this view draws them: a voltage to the
-- hundredth, the reserve as the fuel sensor resolves it (lib/smartfuel_reserve.lua). The reserve
-- only where a battery configuration is on file -- without one there is no flight controller
-- the figure would be the reserve of.
local function readLimits(state)
  local s = session()
  local cfg = batteryConfig(s)
  local crit = cellVolts(cfg, "vbatmincellvoltage")
  local low = cellVolts(cfg, "vbatwarningcellvoltage")
  local full = cellVolts(cfg, "vbatfullcellvoltage")
  -- One limit alone places nothing on a scale: all three, or none.
  if crit == nil or low == nil or full == nil or full <= crit then crit, low, full = nil, nil, nil end
  local reserve = nil
  if cfg ~= nil and Reserve ~= nil and type(Reserve.resolve) == "function" then
    reserve = Reserve.resolve(s, cfg)
  end
  return crit, low, full, reserve, K.UD.cells(state)
end

-- The battery profile in force as the pilot counts it, 1 to 6; its capacity in mAh, 0 where none is set; and the name of the
-- pack picked from the pilot's battery list, where that pack is one of this profile; and the cells the flight controller
-- counts, or is set to. Each nil while it is not known: a count guessed from the pack's voltage stands in the pill alone.
--
-- The number is the flight controller's own, from telemetry (`state.batteryProfile`), and where no sensor carries it the one it
-- answered on connecting (`batteryPick.boardProfile`, counted from 0). The capacity is looked up under the number.
-- `batteryCapacity`, that of the profile in force when the configuration was read, stands in where the number is not known, and
-- where the flight controller has one capacity for all. It has no name for a profile: a pack has one, in the pilot's list.
local function readPack(state)
  local cfg, pick, profile = batteryConfig(session()), state.batteryPick, tonumber(state.batteryProfile)
  if profile == nil and type(pick) == "table" and type(pick.boardProfile) == "number" then profile = pick.boardProfile + 1 end
  if profile ~= nil then
    profile = math.floor(profile)
    if profile < 1 or profile > 6 then profile = nil end
  end
  local capacity = nil
  if cfg ~= nil then
    if cfg.batteryCapacity_0 == nil or profile == nil then capacity = tonumber(cfg.batteryCapacity)
    else capacity = tonumber(cfg["batteryCapacity_" .. (profile - 1)]) end
    if capacity ~= nil then capacity = math.max(0, math.floor(capacity)) end
  end
  local name = nil
  if profile ~= nil and type(pick) == "table" and pick.selectedId ~= nil and type(pick.byId) == "table" then
    local entry = pick.byId[pick.selectedId]
    if type(entry) == "table" and entry.targetProfile == profile - 1 and entry.name ~= "" then name = entry.name end
  end
  local cells = tonumber(state.batteryCellCount)
  if cells == nil or cells <= 0 or state.batteryCellSource == "voltage" then
    cells = cfg and tonumber(cfg.hasProfileCells == true and profile ~= nil and cfg["batteryCellCount_" .. (profile - 1)] or cfg.batteryCellCount)
    if cells ~= nil and cells <= 0 then cells = nil end
  end
  return profile, capacity, name, cells and math.floor(cells + 0.5)
end

-- That as one line for the room beside the title: whole in the title's own small face, or in the next smaller one; there the
-- pack's name is what gives way, shortened and at last left out. Nil where nothing is known.
local function packLine(g, f, profile, capacity, name, cells)
  if profile == nil and capacity == nil then return nil end
  local T, UD = K.T, K.UD
  local parts = {}
  if profile ~= nil then parts[1] = string.format(T.batt_profile, profile) end
  if cells ~= nil then parts[#parts + 1] = string.format("%dS", cells) end
  if capacity ~= nil then
    parts[#parts + 1] = capacity > 0 and string.format("%d %s", capacity, T.mah) or T.batt_no_capacity
  end
  local facts = table.concat(parts, " / ")
  local whole = name and (name .. " / " .. facts) or facts
  return { fit = function(width)
    if UD.fit(g.font, whole, width) == whole then return whole, g.font end
    if name ~= nil then
      if UD.fit(f.sub, whole, width) == whole then return whole, f.sub end
      local room = width - UD.textWidth(f.sub, " / " .. facts)
      if room >= UD.textWidth(f.sub, "MMMMM") then return UD.fit(f.sub, name, room) .. " / " .. facts, f.sub end
      if UD.fit(g.font, facts, width) == facts then return facts, g.font end
    end
    return UD.fit(f.sub, facts, width), f.sub
  end }
end

-- The two ends of the cell voltage's scale.
local function scaleOf(crit, full)
  return crit and (crit - SCALE_BELOW) or SCALE_MIN, full and (full + SCALE_ABOVE) or SCALE_MAX
end

-- For the page as data (pages.lua), so that both say the same.
M.readLimits, M.readPack, M.scaleOf = readLimits, readPack, scaleOf

-- One number of a state table, nil for anything else.
local function stateNumber(state, name)
  return function()
    local v = state[name]
    if type(v) ~= "number" then return nil end
    return v
  end
end

function M.build(children, zone, state, ctx)
  if type(K.begin) ~= "function" then return children end
  state = state or {}
  local g = K.begin(zone, state)
  if g == nil then return children end
  local UD, C, T = K.UD, K.C, K.T

  local closePress = nil
  if type(ctx) == "table" and type(ctx.action) == "function" then
    closePress = function() ctx.action("closeView") end
  end
  local crit, low, full, reserve, cells = readLimits(state)
  local profile, capacity, packName, known = readPack(state)
  local f = K.rowFonts(g)
  local top = K.header(children, g, T.view_battery, closePress, packLine(g, f, profile, capacity, packName, known))
  local x, w = g.x + g.pad, g.w - 2 * g.pad

  -- The cell voltage, read the way the flight view's cell row reads it, and nil while the main
  -- pack is gone: the figure is then no measurement of the pack at all.
  local function cellVoltage()
    if state.mainPowerLost == true then return nil end
    local v = state.voltage
    if type(v) ~= "number" or v <= 0 then return nil end
    return v / cells
  end

  -- -------------------------------------------------------------------------
  -- the cell voltage scale
  -- -------------------------------------------------------------------------
  local y = top
  UD.label(children, x, y, w, f.subH, T.cell_voltage, f.sub, C.label, LEFT)
  y = y + f.subH + g.textPad

  -- The figure as large as the title may be, the bar as tall as the row's own name.
  local valueFont = UD.selectFont(math.floor(g.fontH * 1.6), math.floor(w / 3), "4.20")
  local valueH = UD.measure(valueFont, "4.20")
  local valueW = UD.textWidth(valueFont, "88.88") + g.pad
  local barW = math.max(20, w - valueW - g.pad)
  local barH = math.max(12, g.fontH)
  local rowH = math.max(barH, valueH)
  local barX, barY = x, y + math.floor((rowH - barH) / 2)

  local sMin, sMax = scaleOf(crit, full)
  local function scaleX(v)
    local p = (v - sMin) / (sMax - sMin)
    if p < 0 then p = 0 elseif p > 1 then p = 1 end
    return math.floor(barW * p)
  end

  UD.rect(children, barX, barY, barW, barH, C.track, true, 3)
  local lastSV, lastW = UNSET, 0
  local lastCV, lastColor = UNSET, nil
  children[#children + 1] = {
    type = "rectangle", x = barX, y = barY, w = 1, h = barH, filled = true, rounded = 3,
    color = function()
      local v = cellVoltage()
      if v == lastCV then return lastColor end
      lastCV = v
      if v == nil then lastColor = C.track
      elseif crit == nil then lastColor = C.neut
      elseif v <= crit then lastColor = C.crit
      elseif v <= low then lastColor = C.warn
      else lastColor = C.ok end
      return lastColor
    end,
    size = function()
      local v = cellVoltage()
      if v ~= lastSV then
        lastSV = v
        lastW = (v == nil) and 0 or math.max(1, scaleX(v))
      end
      return lastW, barH
    end
  }
  if crit ~= nil then
    UD.rect(children, barX + scaleX(crit), barY, 2, barH, C.tick, true, 0)
    UD.rect(children, barX + scaleX(low), barY, 2, barH, C.tick, true, 0)
    UD.rect(children, barX + scaleX(full), barY, 2, barH, C.tick, true, 0)
  end
  UD.rect(children, barX, barY, barW, barH, C.frame, false, 3, 1)
  UD.label(children, x + w - valueW, y + math.floor((rowH - valueH) / 2), valueW, valueH,
    UD.scaledGetter(cellVoltage, 2), valueFont, UD.packColor(state, C.text), RIGHT)
  y = y + rowH + g.textPad

  -- The limits written out, a build-time string: they change only through a rebuild.
  local function limit(v) return v and string.format("%.2f", v) or "-" end
  local legend = string.format("%s %s   %s %s   %s %s V", T.batt_crit, limit(crit),
    T.batt_low, limit(low), T.batt_full, limit(full))
  UD.label(children, x, y, w, f.subH, UD.fit(f.sub, legend, w), f.sub, C.label, LEFT)
  y = y + f.subH + g.gap

  -- -------------------------------------------------------------------------
  -- the foot line
  -- -------------------------------------------------------------------------
  local footY = g.y + g.h - g.pad - g.fontH
  local thirdW = math.floor(w / 3)
  local footFont = g.font
  if (UD.textStep or 0) > 0 then
    -- A look with larger text: the middle figure is the widest, and the three share one face.
    footFont = UD.selectFont(g.fontH, w - 2 * thirdW, T.batt_cell_min .. " 88.88 V", g.font)
  end
  UD.label(children, x, footY, thirdW, g.fontH,
    UD.getter(stateNumber(state, "voltage"), function(v)
      if v == nil or v <= 0 then return T.batt_pack .. " -" end
      return string.format("%s %.2f V", T.batt_pack, v)
    end), footFont, UD.packColor(state, C.text), LEFT)
  UD.label(children, x + thirdW, footY, w - 2 * thirdW, g.fontH,
    UD.getter(function()
      -- The flight in progress first, the flight that ended after it: the record's own rule. The
      -- ended flight's minimum is divided by the count of the pack it was flown on where the host
      -- took one, not by the live count, which follows a pack plugged in after the landing.
      local flight = state.flight
      if type(flight) ~= "table" then return nil end
      local v = type(flight.current) == "table" and flight.current.minVoltage or nil
      local div = cells
      if v == nil and type(flight.last) == "table" then
        v = flight.last.minVoltage
        div = UD.flownCells(state) or cells
      end
      if type(v) ~= "number" or v <= 0 then return nil end
      return v / div
    end, function(v)
      if v == nil then return T.batt_cell_min .. " -" end
      return string.format("%s %.2f V", T.batt_cell_min, v)
    end), footFont, C.text, CENTER)
  local reserveText = T.batt_reserve .. " " .. (reserve and string.format("%d %%", reserve) or "-")
  UD.label(children, x + w - thirdW, footY, thirdW, g.fontH, reserveText, footFont, C.text, RIGHT)

  -- -------------------------------------------------------------------------
  -- the battery, laid on its side
  -- -------------------------------------------------------------------------
  local bodyY = y
  local bodyH = footY - g.gap - bodyY
  if bodyH < 20 then return children end
  local capW = math.max(7, math.floor(g.w * 0.018))
  local capH = math.floor(bodyH * 0.36)
  local bodyX = x
  local bodyW = w - capW
  local bodyRounding = math.max(3, math.floor(bodyH * 0.10))
  local innerPad = math.max(3, math.floor(bodyH * 0.10))
  local innerX, innerY = bodyX + innerPad, bodyY + innerPad
  local innerW, innerH = bodyW - 2 * innerPad, bodyH - 2 * innerPad
  local segRounding = math.max(1, math.floor(innerH * 0.10))
  local segGap = math.max(1, math.floor(innerW * 0.01))
  -- At most ten steps, so one segment reads as ten percent.
  local segCount = math.max(6, math.min(10, math.floor(innerW / 16)))
  local segW = math.floor((innerW - (segCount - 1) * segGap) / segCount)
  local segLastW = innerW - segW * (segCount - 1) - segGap * (segCount - 1)

  UD.rect(children, bodyX + bodyW, bodyY + math.floor((bodyH - capH) / 2), capW, capH, C.frame, true, 2)
  UD.rect(children, bodyX, bodyY, bodyW, bodyH, C.frame, false, bodyRounding, 1)

  -- What stands between the segments, where the page would swallow the percentage that runs across them.
  if C.seam ~= nil then UD.rect(children, innerX, innerY, innerW, innerH, C.seam, true, segRounding) end

  local level = UD.fuelLevel(state)
  local empty = C.empty
  for i = 1, segCount do
    local segX = innerX + (i - 1) * (segW + segGap)
    local thisW = (i == segCount) and segLastW or segW
    local threshold = (i / segCount) * 100
    local color = function()
      local p, fill = level()
      if p ~= nil and p >= threshold then return fill end
      return empty
    end
    local corner = (i == 1 or i == segCount) and segRounding or 0
    UD.rect(children, segX, innerY, thisW, innerH, color, true, corner)
    if corner > 0 then
      -- The end segments keep their outer corners and lose the inner pair, so the segments
      -- still tile into one bar.
      local flatW = math.max(1, math.min(segRounding, thisW))
      local flatX = (i == 1) and (segX + thisW - flatW) or segX
      UD.rect(children, flatX, innerY, flatW, innerH, color, true, 0)
    end
  end

  -- The two pills: the cell count at the left end, the used capacity at the right with the
  -- profile's behind it where one is set, each as wide as its text. The capacity's pill follows
  -- the figure's number of digits, every width measured here, so a frame picks one out of a table
  -- instead of measuring text. The percentage takes at most the middle 40 % of the battery, so
  -- the face is the one in which the longer pill stays beside it.
  local unit = " " .. T.mah
  if capacity ~= nil and capacity > 0 then unit = string.format(" / %d %s", capacity, T.mah) end
  local usedSample = string.rep("8", math.max(4, #unit - #T.mah - 4)) .. unit
  local pillFont = UD.selectFont(f.nameH, math.floor(innerW * 0.27) - 2 * math.max(4, math.floor(f.nameH * 0.35)), usedSample, f.name)
  local pillTextH = UD.measure(pillFont, "Ag")
  local pillPadX = math.max(4, math.floor(pillTextH * 0.35))
  local pillPadY = math.max(2, math.floor(pillTextH * 0.16))
  local pillH = pillTextH + 2 * pillPadY
  local pillY = bodyY + math.floor((bodyH - pillH) / 2)
  local pillRound = math.floor(pillH / 2)
  local pillInk = WHITE
  local edge = innerX + math.max(4, math.floor(innerW * 0.02))
  local rightEdge = innerX + innerW - math.max(4, math.floor(innerW * 0.02))

  local cellsText = string.format("%dS", cells)
  local cellsW = UD.textWidth(pillFont, cellsText)
  children[#children + 1] = { type = "rectangle", x = edge, y = pillY, w = cellsW + 2 * pillPadX, h = pillH,
    filled = true, color = BLACK, opacity = PILL_OPACITY, rounded = pillRound }
  UD.label(children, edge + pillPadX, pillY + pillPadY, cellsW, pillTextH, cellsText, pillFont, pillInk, LEFT)

  local mahWidths = {}
  for digits = 1, 6 do
    mahWidths[digits] = UD.textWidth(pillFont, string.rep("8", digits) .. unit) + 2 * pillPadX
  end
  local mahLabelW = mahWidths[6]
  local function mahValue()
    local v = rawget(state, "consumedMah")
    if type(v) ~= "number" then return nil end
    return math.floor(v + 0.5)
  end
  local lastDigits, lastPillW = UNSET, 0
  local function pillWidth()
    local v = mahValue()
    local digits = (v == nil) and 1 or #tostring(math.abs(v))
    if digits ~= lastDigits then
      lastDigits = digits
      lastPillW = mahWidths[math.min(6, digits)]
    end
    return lastPillW
  end
  children[#children + 1] = { type = "rectangle", x = rightEdge - mahWidths[1], y = pillY, w = mahWidths[1], h = pillH,
    filled = true, color = BLACK, opacity = PILL_OPACITY, rounded = pillRound,
    pos = function() return rightEdge - pillWidth(), pillY end,
    size = function() return pillWidth(), pillH end }
  UD.label(children, rightEdge - pillPadX - mahLabelW, pillY + pillPadY, mahLabelW, pillTextH,
    UD.getter(mahValue, function(v)
      if v == nil then return "-" .. unit end
      return v .. unit
    end), pillFont, pillInk, RIGHT)

  -- The fuel figure across the middle, the flight view's rule: with the main pack gone
  -- there is no reading, and the figure turns rather than holding the last one.
  local pctFont = UD.selectFont(math.floor(bodyH * 0.50), math.floor(innerW * 0.40), "100%")
  local pctH = UD.measure(pctFont, "100%")
  UD.label(children, bodyX, bodyY + math.floor((bodyH - pctH) / 2), bodyW, pctH,
    UD.getter(function()
      if state.mainPowerLost == true then return false end
      return UD.fuel(state)
    end, function(p)
      if p == nil or p == false then return "--%" end
      return string.format("%d%%", math.floor(p + 0.5))
    end), pctFont, UD.packColor(state, C.ink), CENTER)
  return children
end

-- The limits, the reserve, the cell count, the profile, its capacity and the pack's name are drawn as built: a change of any of
-- them builds the view again. Kept as one string while none of them moves, so a pass that asks costs nine
-- comparisons and no allocation.
local lastCrit, lastLow, lastFull, lastReserve, lastCells, lastKey = UNSET, UNSET, UNSET, UNSET, UNSET, ""
local lastProfile, lastCapacity, lastName, lastKnown = UNSET, UNSET, UNSET, UNSET
function M.renderKey(_, state)
  if K.UD == nil then return "" end
  local crit, low, full, reserve, cells = readLimits(state or {})
  local profile, capacity, name, known = readPack(state or {})
  if crit == lastCrit and low == lastLow and full == lastFull and reserve == lastReserve and cells == lastCells
    and profile == lastProfile and capacity == lastCapacity and name == lastName and known == lastKnown then
    return lastKey
  end
  lastProfile, lastCapacity, lastName, lastKnown = profile, capacity, name, known
  lastCrit, lastLow, lastFull, lastReserve, lastCells = crit, low, full, reserve, cells
  lastKey = string.format("%s|%s|%s|%s|%d|%s|%s|%s|%s", tostring(crit), tostring(low), tostring(full), tostring(reserve), cells,
    tostring(profile), tostring(capacity), tostring(name), tostring(known))
  return lastKey
end

return M
