-- Adjustment slots that touch the tuning pair only in part, and always-on continuous slots on the
-- value channel. Drives the real derivation (inflight/prime.lua) and the real ground screen
-- (inflight/screen.lua) against what the flight controller does with such slots
-- (fc/rc_adjustments.c, processRcAdjustments):
--   * a slot whose enable is active fires whatever the overlay names, so a slot with one channel
--     on the pair and the other elsewhere refuses the whole set, and the ground screen names it;
--   * a slot whose one channel does both jobs refuses it only when its enable window overlaps a
--     step window, since it cannot step otherwise;
--   * a continuous slot fires within a margin around its first range and never reads its second.
-- Usage: lua5.3 bin/dashboard/verify_inflight_foreign_slots.lua
local Stubs = dofile("bin/accounting/stubs/edgetx.lua")
local FC = dofile("bin/accounting/stubs/fc.lua")
Stubs.install(arg[1] or ".")
FC.install(Stubs)
Stubs.reset()
FC.reset()

local failures, checks = 0, 0
local function check(value, label)
  checks = checks + 1
  if not value then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

-- The overlay's modules are loaded through the real opening path, as a pilot's first visit does.
local Runtime = rfsuite.require("widgets/dashboard/runtime.lua")
local widget = Runtime.new({x = 0, y = 0, w = 480, h = 320}, {})
widget.preferences.general = {preview_inflight_tuning = true}
widget.preferences.inflight = {enabled = true}
widget.inflightFullscreen = true
for _ = 1, 20 do
  widget._job = {kind = "control", oneShot = true, step = function() return true end}
  widget:refresh(0, nil)
  if widget._inflight then break end
end
widget._job = nil
local Prime = rfsuite.require("widgets/dashboard/inflight/prime.lua")
local Functions = rfsuite.require("widgets/dashboard/inflight/functions.lua")
local Drive = rfsuite.require("widgets/dashboard/inflight/drive.lua")
local Screen = rfsuite.require("widgets/dashboard/inflight/screen.lua")

local BANK, VALUE = 11, 12
local BANK_FIELD, VALUE_FIELD = Functions.wireToAuxField(BANK), Functions.wireToAuxField(VALUE)
local FOREIGN_FIELD, OTHER_FIELD = 3, 4 -- channels 9 and 10 (identity fields past the receiver map)
local SLOT = 40 -- outside the suggested set's slots 3 to 38

-- The suggested set on channels 11 and 12, as the board carries it after setup.
local function board(extra)
  local records = {}
  for _, slot in ipairs(Functions.standardSlots(BANK_FIELD, VALUE_FIELD, {step = 5, step_headspeed = 50})) do
    records[slot.slot0 + 1] = slot.record
  end
  records[SLOT] = extra
  return records
end
local function slot(fields)
  local record = {adjFunction = 5, enaChannel = FOREIGN_FIELD, enaRange = {start = 1300, ["end"] = 1700},
    adjChannel = VALUE_FIELD, adjRange1 = {start = 1000, ["end"] = 1100}, adjRange2 = {start = 1900, ["end"] = 2000},
    adjMin = 0, adjMax = 200, adjStep = 1}
  for key, value in pairs(fields or {}) do record[key] = value end
  return record
end

local control, controlSkipped, controlConflict = Prime.deriveSet(board(nil), nil, BANK, VALUE)
check(control ~= nil and control.placed > 0 and #controlSkipped == 0 and controlConflict == nil,
  "control: the suggested set derives with no slot skipped and none refusing it")
local upGv = control and control.rowValues[1][1].up
local upUs = upGv and Functions.gvarToUs(upGv)
check(upUs ~= nil, "control: bank 1 row 1 has an increment value")
upUs = upUs or 1900

-- 1. A slot on the value channel enabled by a third channel: the set is refused and the slot named.
do
  local derived, skipped, conflict = Prime.deriveSet(board(slot({})), nil, BANK, VALUE)
  check(derived == nil and conflict == SLOT and #skipped == 0,
    "value-channel slot with a foreign enable refuses the set and names slot " .. SLOT
      .. " (derived=" .. tostring(derived ~= nil) .. ", conflict=" .. tostring(conflict) .. ")")
  local inert = Prime.deriveSet(board(slot({adjFunction = 0})), nil, BANK, VALUE)
  check(inert ~= nil, "a slot with function 0 refuses nothing (the firmware's NONE entry sets nothing)")
  local never = Prime.deriveSet(board(slot({enaRange = {start = 1500, ["end"] = 1500}})), nil, BANK, VALUE)
  check(never ~= nil, "a foreign enable window the firmware never reads refuses nothing")
end

-- 1b. One channel doing both jobs: the firmware looks at the step windows only while the enable
-- window holds that same channel, so the slot steps only where the two overlap. Windows are half
-- open (fc/rc_modes.h, isRangeActive).
do
  local function refuses(fields)
    return select(3, Prime.deriveSet(board(slot(fields)), nil, BANK, VALUE)) == SLOT
  end
  local function ignored(fields)
    local derived, skipped, conflict = Prime.deriveSet(board(slot(fields)), nil, BANK, VALUE)
    return derived ~= nil and conflict == nil and #skipped == 0
  end
  -- The default windows: enable 1300..1700, steps 1000..1100 and 1900..2000.
  check(ignored({enaChannel = VALUE_FIELD}),
    "a slot on the value channel alone whose enable window holds none of its step windows never steps and refuses nothing")
  check(refuses({enaChannel = VALUE_FIELD, adjRange1 = {start = 1600, ["end"] = 1700}}),
    "a slot on the value channel alone whose enable window overlaps a step window refuses the set")
  check(ignored({enaChannel = VALUE_FIELD, adjRange2 = {start = 1700, ["end"] = 1800}}),
    "a step window that starts where the enable window ends never shares a value with it and refuses nothing")
  check(refuses({enaChannel = VALUE_FIELD, adjRange2 = {start = 1695, ["end"] = 1800}}),
    "control: a step window that starts 5 us inside the enable window refuses the set")
  check(ignored({enaChannel = BANK_FIELD, adjChannel = BANK_FIELD}),
    "a slot on the bank channel alone whose enable window holds none of its step windows refuses nothing")
  check(refuses({enaChannel = BANK_FIELD, adjChannel = BANK_FIELD, adjRange2 = {start = 1500, ["end"] = 2000}}),
    "a slot on the bank channel alone whose enable window overlaps a step window refuses the set")
  check(ignored({enaChannel = VALUE_FIELD, adjRange1 = {start = 1500, ["end"] = 1500},
    adjRange2 = {start = 1500, ["end"] = 1500}}),
    "a stepped slot on one channel whose step windows the firmware never reads refuses nothing")
  -- A continuous slot steps within its first range widened by MAX(5, rangeWidth / (valueWidth * 2)).
  local function continuous(adjMin, adjMax, start)
    return {enaChannel = VALUE_FIELD, adjStep = 0, adjRange1 = {start = start, ["end"] = start + 200},
      adjMin = adjMin, adjMax = adjMax}
  end
  check(refuses(continuous(0, 5, 1715)),
    "a continuous slot on one channel whose margin (20 us) reaches into its enable window refuses the set")
  check(ignored(continuous(0, 6, 1715)),
    "a continuous slot on one channel whose margin (16 us) ends exactly at its enable window refuses nothing"
      .. " (the firmware's lower bound is exclusive, so 1699 is not inside it)")
  check(ignored(continuous(0, 1000, 1715)),
    "control: the same continuous slot with a margin of 5 us stays clear of its enable window and refuses nothing")
  check(refuses(continuous(7, 7, 1400)),
    "a continuous slot on one channel whose minimum is its maximum sets that value once it is enabled and refuses the set")
  local flatNever = continuous(7, 7, 1400)
  flatNever.enaRange = {start = 1500, ["end"] = 1500}
  check(ignored(flatNever), "control: the same slot with an enable window the firmware never reads refuses nothing")
end

-- 2. The mirror: enabled in a bank, value on another channel.
do
  local derived, skipped, conflict = Prime.deriveSet(board(slot({enaChannel = BANK_FIELD, adjChannel = FOREIGN_FIELD})),
    nil, BANK, VALUE)
  check(derived == nil and conflict == SLOT and #skipped == 0,
    "bank-channel slot with a foreign value channel refuses the set and names slot " .. SLOT
      .. " (derived=" .. tostring(derived ~= nil) .. ", conflict=" .. tostring(conflict) .. ")")
  local swapped = select(3, Prime.deriveSet(board(slot({enaChannel = VALUE_FIELD, adjChannel = BANK_FIELD})),
    nil, BANK, VALUE))
  check(swapped == SLOT, "a slot with the two roles swapped refuses the set")
  local always = select(3, Prime.deriveSet(board(slot({enaChannel = 255, adjChannel = BANK_FIELD})), nil, BANK, VALUE))
  check(always == SLOT, "an always-on slot reading the bank channel refuses the set")
  local valueEnabled = select(3, Prime.deriveSet(board(slot({enaChannel = VALUE_FIELD, adjChannel = OTHER_FIELD})),
    nil, BANK, VALUE))
  check(valueEnabled == SLOT, "a slot enabled by the value channel that reads another channel refuses the set")
  local bankRead = select(3, Prime.deriveSet(board(slot({adjChannel = BANK_FIELD})), nil, BANK, VALUE))
  check(bankRead == SLOT, "a slot enabled by another channel that reads the bank channel refuses the set")
  local both, _, none = Prime.deriveSet(board(slot({adjChannel = OTHER_FIELD})), nil, BANK, VALUE)
  check(both ~= nil and none == nil, "a slot with both channels elsewhere refuses nothing")
end

-- 3. A continuous always-on slot on the value channel fires within the firmware's margin around
-- its first range: MAX(5, rangeWidth / (valueWidth * 2)).
do
  local start = 5 * math.ceil(upUs / 5) + 10 -- the increment value lies 10 to 15 us below it
  local function continuous(adjMin, adjMax, range2)
    return slot({enaChannel = 255, adjStep = 0, adjRange1 = {start = start, ["end"] = start + 200},
      adjRange2 = range2 or {start = 1500, ["end"] = 1500}, adjMin = adjMin, adjMax = adjMax})
  end
  local wide = Prime.deriveSet(board(continuous(0, 5)), nil, BANK, VALUE) -- margin 200 / 10 = 20
  check(wide ~= nil and wide.rowValues[1][1].up == nil,
    "an increment value inside a continuous slot's margin but outside its range is refused")
  local narrow = Prime.deriveSet(board(continuous(0, 1000)), nil, BANK, VALUE) -- margin 5
  check(narrow ~= nil and narrow.rowValues[1][1].up ~= nil,
    "control: the same value outside a continuous slot's margin stays available")
  local second = 5 * math.floor(upUs / 5)
  local far = slot({enaChannel = 255, adjStep = 0, adjRange1 = {start = 900, ["end"] = 950},
    adjRange2 = {start = second, ["end"] = second + 5}, adjMin = 0, adjMax = 1000})
  local unread = Prime.deriveSet(board(far), nil, BANK, VALUE)
  check(unread ~= nil and unread.rowValues[1][1].up ~= nil,
    "a continuous slot's second range is never read, so it refuses nothing")
  local flat = Prime.deriveSet(board(continuous(7, 7)), nil, BANK, VALUE)
  check(flat ~= nil and flat.rowValues[1][1].up ~= nil, "an always-on continuous slot whose minimum is its maximum sets that value once, without a press, and takes no step direction")
  -- The stated case: a STEPPED always-on slot keeps refusing the rows its windows hold.
  local stepped = slot({enaChannel = 255, adjStep = 1, adjRange1 = {start = 1500, ["end"] = 1500},
    adjRange2 = {start = second, ["end"] = second + 5}})
  local held, skipped = Prime.deriveSet(board(stepped), nil, BANK, VALUE)
  check(held ~= nil and held.rowValues[1][1].up == nil and skipped[1] == SLOT,
    "a stepped always-on slot on the value channel still refuses its row and is counted as skipped")
end

-- 4. Through the real read: the refusal reaches the drive and the ground screen names the slot.
local function texts(nodes)
  local out = {}
  for _, node in ipairs(nodes) do
    local text = node.text
    if type(text) == "function" then text = text() end
    if type(text) == "string" then out[#out + 1] = text end
  end
  return out
end
local function holds(list, wanted)
  for _, text in ipairs(list) do
    if string.find(text, wanted, 1, true) then return true end
  end
  return false
end
do
  local radio = {
    now = getTime, flightMode = function() return 0 end,
    sensor = function(name) if name == "AdjF" then return 0 elseif name == "PID#" or name == "RTE#" then return 1 end end,
    switchValue = function() return false end, channelUs = function() return nil end,
    globalVariableDetails = function() end, mixesCount = function() end, flightModeData = function() end,
    setGlobalVariable = function() return true end
  }
  local function read(extra)
    local d = Drive.newDrive(radio, Drive.settings(widget.preferences, {}))
    d._checkedAt, d._checkResult = getTime(), "ok"
    d.open, d.live, d.phase = true, false, "ground"
    widget._inflight = d
    widget.state.armed, widget.state.armedSeen, widget.state.fblConnected = false, true, true
    d.prime = {phase = Prime.PHASE_DERIVE, skipped = {},
      derivation = Prime.newDerivation(board(extra), nil, d.settings.bank_ch, d.settings.value_ch)}
    for _ = 1, 40 do
      widget._job = nil
      Prime.tick(widget, d)
      if d.prime.setApplied then break end
    end
    Drive.sample(widget)
    local nodes = {}
    Screen.buildFullscreen(nodes, widget)
    return d, texts(nodes)
  end
  local d, shown = read(slot({}))
  check(d.settings.bank_ch == BANK and d.settings.value_ch == VALUE, "fixture: the default tuning pair is channels 11 and 12")
  check(d.setSource == "conflict" and widget.state.inflight and widget.state.inflight.conflictSlot == SLOT,
    "the read publishes the refused set with slot " .. SLOT .. " (setSource=" .. tostring(d.setSource) .. ")")
  d:rebuildGroups(true)
  check(#d.groups == 0, "a refused set offers nothing to step")
  check(holds(shown, "Slot " .. SLOT .. " blocks tuning"), "the ground screen names slot " .. SLOT)
  local cd, controlShown = read(nil)
  cd:rebuildGroups(true)
  check(#cd.groups > 0, "control: the suggested set offers groups to step")
  check(cd.setSource == "board" and not holds(controlShown, "blocks tuning"),
    "control: the suggested set reads as a board set and names no slot")
  check(holds(controlShown, "parameters on the board"), "control: the ground screen shows the board's parameter count")
end

-- 5. Once the read is done, the empty-board sentence names the slot too, in full, in English and
-- German, at every supported size.
do
  local de = dofile("src/rfsuite/i18n/de.lua")
  local function german(key, fallback)
    local node = de
    for part in string.gmatch(key, "[^%.]+") do node = type(node) == "table" and node[part] or nil end
    return type(node) == "string" and node or fallback
  end
  -- The read above has ended: nothing is running on the drive the screen is built for.
  widget._inflight.prime = nil
  for _, lang in ipairs({"en", "de"}) do
    local wanted = string.format(lang == "de" and german("widgets.dashboard.inflight_fc_slot_conflict", "?")
      or "Slot %d conflicts with the tuning channels. Change it in the Configurator.", SLOT)
    for _, size in ipairs({{480, 272}, {480, 320}, {800, 480}}) do
      widget.zone = {w = size[1], h = size[2]}
      widget.i18n = {t = function(key, fallback) if lang == "de" then return german(key, fallback) end return fallback end}
      widget.state.inflight = {phase = "ground", setupVerdict = "ok", setSource = "conflict", conflictSlot = SLOT,
        prime = {phase = "done", skipped = 0}}
      local nodes = {}
      Screen.buildFullscreen(nodes, widget)
      local shown, joined = texts(nodes), nil
      for i = 1, #shown - 1 do
        if string.find(wanted, shown[i], 1, true) == 1 and shown[i] ~= "" then
          joined = shown[i] .. (shown[i + 1] ~= "" and (" " .. shown[i + 1]) or "")
          break
        end
      end
      check(joined == wanted, lang .. " " .. size[1] .. "x" .. size[2] .. ": the refused set's sentence is shown whole ("
        .. tostring(joined) .. ")")
      local emptyText = lang == "de" and german("widgets.dashboard.inflight_fc_no_functions", "?")
        or "The FC has no adjustment functions for in-flight tuning."
      local calledEmpty = false
      for _, text in ipairs(shown) do
        if text ~= "" and string.find(emptyText, text, 1, true) == 1 then calledEmpty = true end
      end
      check(not calledEmpty, lang .. " " .. size[1] .. "x" .. size[2] .. ": a refused set is not called an empty board")
    end
  end
  widget.i18n = nil
end

-- 6. A stepped slot whose step window holds 1500 us, where the value channel rests between two
-- presses: the firmware tests the level and repeats a held step, so the parameter runs for as long
-- as the slot is enabled. What counts is the bank variable, which is what enables it.
do
  local REST_ROW = {adjChannel = VALUE_FIELD, enaChannel = BANK_FIELD, adjRange1 = {start = 1450, ["end"] = 1550},
    adjRange2 = {start = 1925, ["end"] = 1975}}
  local function own(fields)
    local out = {}
    for key, value in pairs(REST_ROW) do out[key] = value end
    for key, value in pairs(fields or {}) do out[key] = value end
    return slot(out)
  end
  local band = Functions.REFERENCE_BANDS[1]
  local inBank1 = {enaRange = {start = band.min, ["end"] = band.max}}
  local function with(base, more)
    local out = {}
    for key, value in pairs(base) do out[key] = value end
    for key, value in pairs(more or {}) do out[key] = value end
    return out
  end

  -- The derivation: the whole bank goes and the slot is named; the other banks stay.
  local function refusal(fields)
    local derived, _, conflict = Prime.deriveSet(board(own(with(inBank1, fields))), nil, BANK, VALUE)
    return derived ~= nil and derived.bankValues[1] == nil and derived.set[1] == nil and derived.restSlot == SLOT
      and conflict == nil and derived.bankValues[2] ~= nil
  end
  check(refusal({}), "a decrease window over 1500 refuses the slot's bank and names the slot")
  check(refusal({adjRange1 = {start = 1025, ["end"] = 1075}, adjRange2 = {start = 1450, ["end"] = 1550}}),
    "an increase window over 1500 refuses the slot's bank and names the slot")
  check(refusal({adjRange1 = {start = 1025, ["end"] = 1075}, adjRange2 = {start = 1500, ["end"] = 2000}}),
    "a window that starts at 1500 holds it")
  local clear = Prime.deriveSet(board(own(with(inBank1, {adjRange1 = {start = 1000, ["end"] = 1500}}))), nil, BANK, VALUE)
  check(clear ~= nil and clear.bankValues[1] ~= nil and clear.restSlot == nil,
    "control: a window that ends at 1500 does not hold it, and the bank stays")
  local unread = Prime.deriveSet(board(own(with(inBank1, {adjRange1 = {start = 1500, ["end"] = 1500}}))), nil, BANK, VALUE)
  check(unread ~= nil and unread.bankValues[1] ~= nil and unread.restSlot == nil,
    "control: an untouched window of 1500 to 1500 is never read, and the bank stays")

  -- Running with the tuning screen closed as well: enabled at 1500 on the bank channel, or always.
  local centred = Prime.deriveSet(board(own({enaRange = {start = 1450, ["end"] = 1550}})), nil, BANK, VALUE)
  check(centred ~= nil and centred.restSlot == SLOT, "a slot that is also enabled at 1500 is named")
  local _, _, always, alwaysRest = Prime.deriveSet(board(own({enaChannel = 255})), nil, BANK, VALUE)
  check(always == SLOT and alwaysRest == SLOT, "an always-on slot with a step window over 1500 refuses the set and is named")

  -- The slot alone on the board: no bank is left, and the read names the slot instead of calling
  -- the board empty.
  local alone, _, named, namedRest = Prime.deriveSet({[SLOT] = own(inBank1)}, nil, BANK, VALUE)
  check(alone == nil and named == SLOT and namedRest == SLOT, "the slot alone on the board is named, not an empty board")

  -- The wire. The slot answers bank 1, the bank a fresh screen starts on.
  local settings = Drive.settings(widget.preferences, {})
  local function wire(records, seen, stopAt, lost)
    local held = 0
    local radio = {
      now = getTime, flightMode = function() return 0 end,
      sensor = function(name) if name == "AdjF" then return 0 elseif name == "PID#" or name == "RTE#" then return 1 end end,
      switchValue = function() return false end, channelUs = function() return nil end,
      globalVariableDetails = function() end, mixesCount = function() end, flightModeData = function() end,
      setGlobalVariable = function(index, _, value)
        if index == settings.bank_gvar - 1 then held = value end
        return true
      end
    }
    local d = Drive.newDrive(radio, Drive.settings(widget.preferences, {}))
    d._checkedAt, d._checkResult, d._checkFault = getTime(), "ok", nil
    d.trims, d.trimsResolved = {}, true
    d.open, d.live, d.phase = true, false, "ground"
    widget._inflight = d
    widget.state.armed, widget.state.armedSeen, widget.state.fblConnected = false, true, true
    local function enabled()
      local us = Functions.gvarToUs(held)
      return us >= band.min and us < band.max
    end
    local result = {drive = d, now = function() return held end}
    for _ = 1, 3 do d:tick(false) end
    result.live, result.before = d.live, enabled()
    -- `stopAt`: the pass that applies the finished table is stopped after that many instructions, as
    -- EdgeTX stops a widget call at its limit; the rest of that pass does not run.
    local function readTable(table_, stopAt)
      d.prime = {phase = Prime.PHASE_DERIVE, skipped = {}, derivation = Prime.newDerivation(table_, nil, BANK, VALUE)}
      local during = false
      for _ = 1, 40 do
        widget._job = nil
        local whole = true
        if stopAt ~= nil and d.prime.derived ~= nil then
          local at = stopAt
          whole = pcall(function()
            debug.sethook(function() debug.sethook(); error("stopped at the instruction limit", 0) end, "", at)
            Prime.tick(widget, d)
            debug.sethook()
          end)
          result.stopped = not whole
          stopAt = nil
        else
          Prime.tick(widget, d)
        end
        if whole then d:tick(false) end
        if d.prime.setApplied then break end
        during = during or enabled()
      end
      -- The values are not read here: only what the finished slot table leaves on the wire counts.
      d.prime = nil
      d:rebuildGroups(true)
      for _ = 1, 3 do d:tick(false) end
      return during
    end
    if seen ~= nil then readTable(seen); result.seen = enabled() end
    if lost then
      -- The link goes in the middle of the read and comes back, perhaps with another helicopter.
      d.prime = {phase = Prime.PHASE_DERIVE, skipped = {}, derivation = Prime.newDerivation(records, nil, BANK, VALUE)}
      widget._job = nil
      Prime.tick(widget, d)
      d:tick(false)
      widget.state.fblConnected = false
      Drive.pause(widget)
      result.gone = held
      widget.state.fblConnected = true
      d.linkLost = nil
      d._checkedAt, d._checkResult, d._checkFault = getTime(), "ok", nil
      d:evaluateInterlock(getTime(), true)
      for _ = 1, 3 do d:tick(false) end
      result.live, result.back = d.live, held
      return result
    end
    result.during = readTable(records, stopAt)
    result.after, result.held = enabled(), held
    return result
  end
  local good = wire(board(nil))
  check(good.live == true, "fixture: the drive is live on the ground")
  check(good.after, "control: with the suggested set the screen holds bank 1 once the slots are read")
  check(not good.before and not good.during, "no bank is held before the board's slots are read")
  local one = wire(board(own(inBank1)))
  check(not one.before and not one.during, "a self-stepping slot is not enabled before and during the read")
  check(not one.after, "a self-stepping slot is not enabled after the read")
  check(one.held ~= 0 and one.drive.bank ~= 1, "and another bank is held instead (bank " .. tostring(one.drive.bank) .. ")")
  local only = wire({[SLOT] = own(inBank1)})
  check(not only.before and not only.during and not only.after and only.held == 0,
    "with the slot alone on the board no bank is held (variable " .. tostring(only.held) .. ")")
  local again = wire({[SLOT] = own(inBank1)}, board(nil))
  check(again.seen == true, "control: the first read of the same drive held bank 1")
  check(not again.after and again.held == 0, "a second read that finds the slot lets the held bank go (variable "
    .. tostring(again.held) .. ")")
  -- The link lost during a read, and a read stopped at the instruction limit.
  local lost = wire(board(own(inBank1)), board(nil), nil, true)
  check(lost.seen == true and lost.live == true, "control: a bank was held before the link went, and the drive is live again after it")
  check(lost.gone == 0, "the lost link lets the bank go (variable " .. tostring(lost.gone) .. ")")
  check(lost.back == 0, "after the link is back no bank is held until the board has been read again (variable "
    .. tostring(lost.back) .. ")")
  local stops, bad, whole = 0, {}, 0
  for _, records in ipairs({{[SLOT] = own(inBank1)}, board(own(inBank1))}) do
    for stopAt = 1, 4000, 7 do
      local run = wire(records, board(nil), stopAt)
      if not run.stopped then whole = whole + 1; break end
      stops = stops + 1
      if run.after then bad[#bad + 1] = stopAt end
    end
  end
  check(stops > 50 and whole == 2, "control: the pass that applies the table was stopped along its whole length (" .. stops
    .. " places)")
  check(#bad == 0, "a stop at the instruction limit there never leaves the slot's bank held (" .. #bad .. " places do, first "
    .. tostring(bad[1]) .. ")")
  -- Another helicopter behind a link that was never seen to go: the banks of the first one are not its.
  local swapped = wire(board(nil))
  local onLink = Prime.boardOnLink
  swapped.drive.board = "A"
  Prime.boardOnLink = function() return "A" end
  swapped.drive:tick(false)
  check(swapped.now() ~= 0, "control: the bank stays with the helicopter that was read")
  for _, other in ipairs({"B", false}) do
    Prime.boardOnLink = function() return other or nil end
    swapped.drive:tick(false)
    check(swapped.now() == 0, "no bank of another or an unidentified helicopter is held (" .. tostring(other) .. ")")
  end
  Prime.boardOnLink = onLink
  -- A variable of its own in every flight mode: the bank left behind in the first mode is taken back.
  local modes, mode = wire(board(nil)), 0
  local perMode = {[0] = modes.now()}
  modes.drive.radio.flightMode = function() return mode end
  modes.drive.radio.setGlobalVariable = function(index, fm, value)
    if index == settings.bank_gvar - 1 then perMode[fm] = value end
    return true
  end
  check(perMode[0] ~= 0, "control: a bank is held in the first flight mode")
  mode = 1
  modes.drive.bank = 2
  modes.drive:ensureBankArmed()
  check(perMode[0] == 0 and (perMode[1] or 0) ~= 0, "a bank held in another flight mode leaves none behind (" .. tostring(perMode[0])
    .. ", " .. tostring(perMode[1]) .. ")")
  local foreign = wire(board(slot({})), board(nil))
  check(foreign.held == 0, "a second read that finds a foreign slot lets the held bank go as well (variable "
    .. tostring(foreign.held) .. ")")
end

-- 7. The ground screen says which slot and why, whole, in both languages at every supported size: in
-- a line of its own while the other banks are offered, and in the sentence for the empty board otherwise.
do
  local de = dofile("src/rfsuite/i18n/de.lua")
  local en = dofile("src/rfsuite/i18n/en.lua")
  widget._inflight.prime = nil
  for _, lang in ipairs({"en", "de"}) do
    local source = lang == "de" and de or en
    local function lookup(key, fallback)
      local node = source
      for part in string.gmatch(key, "[^%.]+") do node = type(node) == "table" and node[part] or nil end
      return type(node) == "string" and node or fallback
    end
    widget.i18n = {t = lookup}
    for _, size in ipairs({{480, 272}, {480, 320}, {800, 480}}) do
      local at = lang .. " " .. size[1] .. "x" .. size[2] .. ": "
      widget.zone = {w = size[1], h = size[2]}
      local function shown(inflight)
        inflight.phase, inflight.setupVerdict = "ground", "ok"
        inflight.prime = {phase = "done", skipped = 6}
        widget.state.inflight = inflight
        local nodes = {}
        Screen.buildFullscreen(nodes, widget)
        return texts(nodes)
      end
      local row = string.format(lookup("widgets.dashboard.inflight_rest_warning", "?"), SLOT)
      check(holds(shown({setSource = "board", cellCount = 30, restSlot = SLOT}), row), at .. "the line for the slot is shown whole")
      check(not holds(shown({setSource = "board", cellCount = 36}), tostring(SLOT)), at .. "control: no slot, no line")
      local wanted = string.format(lookup("widgets.dashboard.inflight_fc_slot_rests", "?"), SLOT)
      local list, whole = shown({setSource = "conflict", conflictSlot = SLOT, restSlot = SLOT}), false
      for i = 1, #list - 1 do
        if list[i] ~= "" and list[i] .. " " .. list[i + 1] == wanted or list[i] == wanted then whole = true end
      end
      check(whole, at .. "the sentence for a set refused by the slot is shown whole")
      list, whole = shown({setSource = "board", cellCount = 0, restSlot = SLOT}), false
      for i = 1, #list - 1 do
        if list[i] ~= "" and list[i] .. " " .. list[i + 1] == wanted or list[i] == wanted then whole = true end
      end
      check(whole, at .. "the slot is named as well where the other banks offer nothing")
      -- An output of the radio that turns or moves a channel: which one and what to set, whole.
      for _, kind in ipairs({"direction", "travel", "centre", "curve"}) do
        -- With more to come behind it, which must not cut it off.
        local fault = {"value_output", "bank_output", outputs = {{channel = 12, kinds = {kind, "direction"}},
          {channel = 11, kinds = {"centre", "curve"}}}}
        local line = Screen.describeCheck(fault, lookup)
        check(line == string.format(lookup("widgets.dashboard.inflight_output", "?"), 12)
          .. lookup("widgets.dashboard.inflight_output_" .. kind, "?"), at .. "the " .. kind .. " of an output has its words (" .. line .. ")")
        widget.state.inflight = {phase = "ground", setupVerdict = fault, setSource = "board", cellCount = 36,
          prime = {phase = "done", skipped = 0}}
        local nodes, seen = {}, false
        Screen.buildFullscreen(nodes, widget)
        local rows = texts(nodes)
        for i = 1, #rows - 1 do
          if rows[i] == line or rows[i] ~= "" and rows[i] .. " " .. rows[i + 1] == line then seen = true end
        end
        check(seen, at .. "the " .. kind .. " of an output is shown whole")
      end
      -- Every warning at once: the actions keep a height a line of text fits in, above the footer.
      widget._inflight.saveResult = "failed"
      widget.state.inflight = {phase = "ground", setupVerdict = "ok", setSource = "board", cellCount = 30, boundsCount = 2,
        restSlot = SLOT, prime = {phase = "done", skipped = 6}}
      local crowded, buttons, fits = {}, 0, true
      Screen.buildFullscreen(crowded, widget)
      widget._inflight.saveResult = nil
      for _, node in ipairs(crowded) do
        if node.type == "button" and node.y > 40 then -- below the header's close button
          buttons = buttons + 1
          if node.h < 22 or node.y + node.h > size[2] - 20 then fits = false end
        end
      end
      check(holds(texts(crowded), row), at .. "the slot's line stands with every warning shown")
      check(buttons >= 4 and fits, at .. "with every warning shown the " .. buttons .. " actions still fit above the footer")
    end
  end
  widget.i18n = nil
end

-- 8. Opened in the air before any read, the screen holds no bank and says why nothing answers.
do
  local writes = 0
  local radio = {
    now = getTime, flightMode = function() return 0 end,
    sensor = function(name) if name == "AdjF" then return 0 elseif name == "PID#" or name == "RTE#" then return 1 end end,
    switchValue = function() return false end, channelUs = function() return nil end,
    globalVariableDetails = function() end, mixesCount = function() end, flightModeData = function() end,
    setGlobalVariable = function(_, _, value) if value ~= 0 then writes = writes + 1 end return true end
  }
  local d = Drive.newDrive(radio, Drive.settings(widget.preferences, {}))
  d._checkedAt, d._checkResult, d.trims, d.trimsResolved = getTime(), "ok", {}, true
  d.open, d.live, d.phase = true, false, nil
  widget._inflight, widget.zone = d, {w = 480, h = 320}
  widget.state.armed, widget.state.armedSeen, widget.state.fblConnected = true, true, true
  for _ = 1, 3 do d:tick(true) end
  Drive.sample(widget)
  local nodes = {}
  Screen.buildFullscreen(nodes, widget)
  local joined = table.concat(texts(nodes), " ")
  check(d.live and d.phase == "live" and writes == 0, "opened in the air before a read, nothing is put on the channels (" .. writes .. " writes)")
  check(string.find(joined, "PAUSED", 1, true) ~= nil
    and string.find(joined, "Read values on the ground before tuning", 1, true) ~= nil, "and the screen says what is missing")
  widget.state.armed = false
end

-- 9. A slot is never lost on the way: neither by a stop at the instruction limit anywhere in the slot
-- check, nor by a reply that does not hold a whole record. Each slot here changes the answer.
do
  local band = Functions.REFERENCE_BANDS[1]
  local inBank1 = {start = band.min, ["end"] = band.max}
  local rest = {start = 1450, ["end"] = 1550}
  local cases = {
    {"a slot that steps by itself", slot({enaChannel = BANK_FIELD, enaRange = inBank1, adjRange1 = rest})},
    {"an always-on slot that steps by itself", slot({enaChannel = 255, adjRange1 = rest})},
    {"a slot whose minimum is its maximum", slot({enaChannel = VALUE_FIELD, adjStep = 0, adjMin = 7, adjMax = 7})},
  }
  local d = widget._inflight
  local function derive(records, stopAt)
    d:seedSet()
    d.prime = {phase = Prime.PHASE_DERIVE, skipped = {}, derivation = Prime.newDerivation(records, nil, BANK, VALUE)}
    widget.state.armed, widget.state.armedSeen, widget.state.fblConnected = false, true, true
    local left, stopped = stopAt, false
    for _ = 1, 60 do
      widget._job = nil
      if left ~= nil and not stopped then
        -- Counted over the passes, one instruction at a time, up to the place of the stop.
        stopped = not pcall(function()
          debug.sethook(function()
            left = left - 1
            if left <= 0 then debug.sethook(); error("stopped at the instruction limit", 0) end
          end, "", 1)
          Prime.tick(widget, d)
          debug.sethook()
        end)
      else
        Prime.tick(widget, d)
      end
      if d.prime.setApplied then break end
    end
    return stopped, d.setSource, d.bankValues and d.bankValues[1], d.conflictSlot, d.restSlot, d.prime.phase
  end
  for _, case in ipairs(cases) do
    local _, source, bank1, conflict, resting = derive(board(case[2]))
    local places, lost, first = 0, 0, nil
    for stopAt = 1, 60000, 41 do
      local stopped, nowSource, nowBank1, nowConflict, _, phase = derive(board(case[2]), stopAt)
      if not stopped then break end
      places = places + 1
      -- Either the answer of the whole check, or a read that failed and offers nothing.
      local same = nowSource == source and nowBank1 == bank1 and nowConflict == conflict
      local failed = nowSource == "unread" and phase == Prime.PHASE_ERROR
      if not same and not failed then lost, first = lost + 1, first or stopAt end
    end
    check((resting or conflict) == SLOT and places > 200 and lost == 0, case[1] .. " is still found after a stop in the check ("
      .. lost .. " of " .. places .. " places lose it, first " .. tostring(first) .. ")")
  end

  local api = rfsuite.require("tasks/msp/api/get_adjustment_range.lua")
  local function reply(bytes)
    local buf = {}
    for i = 1, bytes do buf[i] = i == 1 and 14 or 0 end
    d:seedSet()
    d.prime = {phase = Prime.PHASE_SLOTS, skipped = {}, records = board(nil), slotList = {3, SLOT}, slotAt = 3, done = 0,
      pending = {{kind = "slot", slot = SLOT, api = api, buf = buf}}, pendingHead = 1, pendingTail = 1}
    widget._job = nil
    Prime.tick(widget, d)
    return d.prime.phase
  end
  check(reply(14) == Prime.PHASE_DERIVE, "control: a whole record completes the slot table")
  local short = reply(13)
  check(short == Prime.PHASE_ERROR and d.setSource == "unread", "a short record of a slot in use fails the read ("
    .. tostring(short) .. ")")
  local mapApi = rfsuite.require("tasks/msp/api/rx_map.lua")
  for _, bytes in ipairs({8, 5}) do
    d.prime = {phase = Prime.PHASE_FUNCTION_IDS, skipped = {}, records = {}, done = 0,
      pending = {{kind = "rxmap", api = mapApi, buf = {table.unpack({0, 1, 2, 3, 4, 10, 11, 7}, 1, bytes)}}},
      pendingHead = 1, pendingTail = 1}
    widget._job = nil
    Prime.tick(widget, d)
    check((d.prime.phase == Prime.PHASE_ERROR) == (bytes < 8), "a receiver map of " .. bytes .. " bytes "
      .. (bytes < 8 and "fails the read" or "is taken (control)"))
  end
  -- A second full read over a set that is offered: nothing of it stands while the new one runs.
  d.prime, d.setSource = nil, "board"
  d.bankValues = {-98}
  local state = rfsuite.require("tasks/msp/runtime.lua").getState()
  local queue, sent = state.queue, 0
  state.queue = {add = function() sent = sent + 1 return true end}
  d.sessionExpired = nil
  -- Stopped anywhere in its start: the old set is not held with other bank values, and the run does not
  -- wait for ever for an answer to a request that never went out.
  local held, stuck, places = 0, 0, 0
  for stopAt = 1, 20000 do
    d.prime, d.setSource, d.bankValues, d.readRequired, d.board, sent = nil, "board", {-59}, nil, nil, 0
    d.bank, d._primeFails, d.sessionExpired = 1, 0, nil
    local whole = pcall(function()
      debug.sethook(function() debug.sethook(); error("stopped at the instruction limit", 0) end, "", stopAt)
      Prime.start(widget, d, true)
      debug.sethook()
    end)
    if whole then break end
    places = places + 1
    if d:banksKnown() and d.bankValues[1] ~= -59 then held = held + 1 end
    widget._job, d._primeAutoDone = nil, true
    Prime.tick(widget, d)
    if Prime.isRunning(d) and sent == 0 then stuck = stuck + 1 end
  end
  check(places > 50 and held == 0, "a start stopped anywhere never pairs the old set with other bank values (" .. held .. " of "
    .. places .. ")")
  check(stuck == 0, "a start stopped before its first request does not wait for an answer (" .. stuck .. " of " .. places .. ")")
  -- The automatic start stopped at the instruction limit: it is made again by itself within the two retries of a failed read, and
  -- given up after them. The run before it has failed, was given up for an arm, or there is none.
  local start, at, starts = Prime.start, nil, 0
  local function stopAfter(n)
    debug.sethook(function() debug.sethook(); error("stopped at the instruction limit", 0) end, "", n)
  end
  Prime.start = function(...)
    starts = starts + 1
    if at then stopAfter(at) end
    local ok, reason = start(...)
    debug.sethook()
    return ok, reason
  end
  local function automatic(phase)
    d.prime, d.setSource, d.bankValues, d.readRequired, d.board, sent = phase and {phase = phase}, "board", {-59}, nil, nil, 0
    d._primeFails, d._primeAutoDone, d._primeLinkSince = phase == Prime.PHASE_ERROR and 1 or nil, false, -100000
    d.sessionExpired, d.readAgain, d.primeInterrupted = nil, nil, phase == Prime.PHASE_IDLE or nil
    starts = 0
  end
  local function ticks(n)
    local stops = 0
    for _ = 1, n do
      widget._job, widget._primeSkips = nil, nil
      if not pcall(Prime.tick, widget, d) then stops = stops + 1 end
      debug.sethook()
    end
    return stops
  end
  for _, case in ipairs({ {"with no read before", nil, 3}, {"behind a failed read", Prime.PHASE_ERROR, 2},
      {"behind a read given up for an arm", Prime.PHASE_IDLE, 3} }) do
    local places, lost, wrong, first = 0, 0, 0, nil
    for stopAt = 1, 20000 do
      automatic(case[2])
      at = stopAt
      if ticks(1) == 0 then break end
      places = places + 1
      at = nil
      ticks(6)
      if not (Prime.isRunning(d) and sent > 0) then lost, first = lost + 1, first or stopAt end
      automatic(case[2])
      at = stopAt
      ticks(30)
      -- Stopped behind its last work the run stands, and goes on.
      if starts ~= case[3] and not (starts == 1 and Prime.isRunning(d) and sent > 0) then wrong, first = wrong + 1, first or stopAt end
    end
    check(places > 50 and lost == 0, "an automatic start " .. case[1] .. " stopped anywhere is made again (" .. lost .. " of " .. places
      .. " places lose it, first " .. tostring(first) .. ")")
    check(wrong == 0, "one stopped every time is tried " .. case[3] .. " times (" .. wrong .. " of " .. places .. " places differ, first "
      .. tostring(first) .. ")")
    -- The passes behind such a stop, stopped as well: at each instruction once, the count stays the same.
    local spots, off = 0, 0
    for stopAt = 1, 20000 do
      automatic(case[2])
      at = 100
      ticks(1)
      widget._job, widget._primeSkips = nil, nil
      local before, announced = starts, d._primeAutoDone
      local whole = pcall(function() stopAfter(stopAt) Prime.tick(widget, d) end)
      debug.sethook()
      if whole or starts > before then break end
      spots = spots + 1
      -- Stopped with the next try announced and not called yet, it has been one.
      local tries = case[3]
      if type(d._primeAutoDone) == "number" and d._primeAutoDone > announced then tries = tries - 1 end
      ticks(30)
      if starts ~= tries then off, first = off + 1, first or stopAt end
    end
    check(spots > 30 and off == 0, "also where the pass that counts it is stopped (" .. off .. " of " .. spots .. " places differ, first "
      .. tostring(first) .. ")")
  end
  -- Another link has its own budget.
  automatic(nil)
  at = 100
  ticks(1)
  d:invalidateRead()
  d.readRequired, d._primeLinkSince = nil, -100000
  starts = 0
  ticks(30)
  check(starts == 3, "a start stopped on the link before does not count on the next one (" .. starts .. " starts)")
  at = nil
  -- One that answers no is not a stopped one.
  automatic(nil)
  state.queue = nil
  ticks(1)
  state.queue = {add = function() sent = sent + 1 return true end}
  ticks(6)
  check(d.prime == nil and sent == 0 and d._primeAutoDone == true, "an automatic start that is refused stays refused, as before")
  Prime.start = start
  d.prime, d.setSource, d.bankValues, sent = nil, "board", {-98}, 0
  d.bankWritten, d.bankFm = -98, 0
  local started, why = Prime.start(widget, d, true)
  check(d.bankWritten == 0, "and takes the bank back in the same call")
  state.queue = queue
  check(started == true and sent == 1, "control: a full read starts (" .. tostring(why) .. ")")
  check(d.setSource == "unread" and not d:banksKnown(), "a full read takes the last set down as it starts")
  d.prime = nil
end

Stubs.releaseCard()
print(checks .. " foreign-slot checks, " .. failures .. " failed")
if failures > 0 then os.exit(1) end
