-- Drives the real Modes and Adjustments pages with scripted MSP replies: what is shown and what is
-- written for a channel left on AUTO, and for a channel the flight controller holds outside
-- AUX 1 to AUX 13. Run from the repository root under lua5.3.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local SET_MODE, SET_ADJUSTMENT, EEPROM = 35, 53, 250
local channels, ticks

-- The controls the two pages draw through the shared helpers, kept as plain nodes.
local Controls = { ROW_H = 40, STATIC_SECTION_H = 30 }
function Controls.appendStaticSectionHeader() end
function Controls.textSize(text) return 8 * #tostring(text), 16 end
function Controls.appendComboSelect(children, _, _, _, label, options, value, set)
  children[#children + 1] = { type = "combo", label = label, options = options, value = value, set = set }
  return 40
end
function Controls.appendNumberField(children, _, _, _, label, field)
  children[#children + 1] = { type = "field", label = label, get = field.get, set = field.set }
  return 40
end

local function open(pagePath, apiVersion, replies)
  ticks, channels = 0, {}
  for i = 1, 18 do channels["ch" .. i] = 0 end
  function getTime() return ticks end
  function getValue(name) return channels[name] end
  for _, name in ipairs({ "SMLSIZE", "MIDSIZE", "CENTER", "RIGHT" }) do _G[name] = 0 end
  local session = { isConnected = true, apiVersion = apiVersion, hasMasterGain = false }
  _G.rfsuite = { palette = {}, session = session }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  local queue = { entries = {}, at = 1 }
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  function queue:clear() end
  local mspState = { queue = queue, lastArmed = false, lastConnected = true, values = { mcuId = "A" } }
  local stubs = {
    ["ui/controls.lua"] = Controls,
    ["ui/confirm_dialog.lua"] = {},
    ["ui/loading_overlay.lua"] = {
      append = function(children) children[#children + 1] = { type = "overlay" } end,
      appendNotice = function(children, o)
        children[#children + 1] = { type = "notice", message = o.message, press = o.press }
      end
    },
    ["tasks/msp/runtime.lua"] = { getState = function() return mspState end },
    ["tasks/events/runtime.lua"] = {}
  }
  function loadScript(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    if stubs[relative] then return function() return stubs[relative] end end
    return loadfile("src/rfsuite/" .. relative)
  end

  -- The records the page works on: the tables its replies were parsed into.
  local records = {}
  local function capturing(name, keep)
    local api = assert(loadfile("src/rfsuite/tasks/msp/api/" .. name .. ".lua"))()
    local parse = api.parse
    api.parse = function(buf) local out = parse(buf); if out then keep(out) end; return out end
    stubs["tasks/msp/api/" .. name .. ".lua"] = api
  end
  capturing("mode_ranges", function(out) records = out.mode_ranges end)
  local slotAsked = nil
  capturing("adjustment_ranges", function(out) records = out.adjustment_ranges end)
  capturing("get_adjustment_range", function(out) records[slotAsked] = out.adjustment_range end)

  local page = assert(loadfile("src/rfsuite/app/pages/" .. pagePath))()
  -- A module that keeps its state in the global table, so the page's own copy shares this one's.
  local pipeline = assert(loadfile("src/rfsuite/tasks/msp/save_pipeline.lua"))()
  pipeline.reset()
  local h = { page = page, reports = {}, writes = {}, eeprom = 0, replies = replies }

  local function ctx()
    return { children = {}, x = 0, y = 0, w = 780, h = 400, requestRebuild = function() h.wanted = true end,
      reportSave = function(report) h.reports[#h.reports + 1] = report end }
  end
  function h.run()
    for _ = 1, 6 do
      while queue.entries[queue.at] and not (h.held and queue.entries[queue.at].isWrite) do
        local entry = queue.entries[queue.at]
        queue.at = queue.at + 1
        if entry.command == EEPROM then
          h.eeprom = h.eeprom + 1
          entry.processReply(entry, {})
        elseif entry.isWrite then
          h.writes[#h.writes + 1] = entry
          h.store(entry.payload)
          entry.processReply(entry, {})
        else
          local bytes = h.replies[entry.command] or entry.simulatorResponse
          if type(bytes) == "function" then
            slotAsked = entry.payload[1] + 1
            bytes = bytes(entry.payload)
          end
          entry.processReply(entry, bytes)
        end
      end
      ticks = ticks + 20
      pipeline.wakeup()
      page.wakeup(ctx())
      -- The host builds the page again when asked, but not under a notice of its own.
      if h.wanted and not h.covered then h.build() end
    end
  end
  function h.build() h.wanted, h.covered = false, false; local c = ctx(); page.build(c); return c.children end
  function h.find(match)
    local found = {}
    for _, node in ipairs(h.build()) do if match(node) then found[#found + 1] = node end end
    return found
  end
  -- The channel choices, in the order the page draws them.
  function h.channel(n)
    return h.find(function(node) return node.type == "choice" and node.values[1] == "AUTO" end)[n or 1]
  end
  function h.shown(n)
    local choice = h.channel(n)
    return choice and choice.values[choice.get()]
  end
  function h.pick(name, n)
    local choice = assert(h.channel(n), "no channel choice")
    for i, value in ipairs(choice.values) do
      if value == name then choice.set(i); return end
    end
    error("no entry " .. name)
  end
  function h.combo(label, value)
    local node = assert(h.find(function(c) return c.type == "combo" and c.label == label end)[1], "no " .. label)
    node.set(value)
    h.run()
  end
  function h.press(text) assert(h.find(function(c) return c.type == "button" and c.text == text end)[1], text).press() end
  function h.hasText(text)
    return #h.find(function(c) return c.type == "label" and c.text == text end) > 0
  end
  function h.save()
    h.writes, h.eeprom, h.reports = {}, 0, {}
    pipeline.reset()
    local result = page.onSave(ctx())
    h.covered = h.reports[1] ~= nil and h.reports[1].ok == false
    h.run()
    return result
  end
  function h.reload() page.onReload(ctx()); h.run() end
  function h.close() page.onClose() end
  function h.records() return records end
  function h.startSave() h.held, h.writes, h.eeprom, h.reports = true, {}, 0, {}; page.onSave(ctx()); h.run() end
  function h.finishSave() h.held = false; h.run() end
  -- Radio channel ch is moved; the page sees its resting place first.
  function h.toggle(ch) h.run(); channels["ch" .. ch] = channels["ch" .. ch] == 0 and 1024 or 0; h.run() end
  function h.move(ch) h.run(); channels["ch" .. ch] = 1024; h.run() end
  return h
end

local WHY = ": no channel yet. Pick a channel, or AUTO and then move the switch."
-- `whole` is the complete text before the reason.
local function refused(h, label, name, whole)
  equal(h.save(), false, label .. ": Save is refused")
  equal(#h.writes, 0, label .. ": no range is written")
  equal(h.eeprom, 0, label .. ": no EEPROM write")
  equal(#h.reports, 1, label .. ": one notice")
  local report = h.reports[1] or {}
  equal(report.ok, false, label .. ": the notice is a refusal")
  equal(string.find(tostring(report.message), name, 1, true) ~= nil, true,
    label .. ": the notice names " .. name .. " in '" .. tostring(report.message) .. "'")
  if whole then equal(report.message, whole .. WHY, label .. ": the whole notice") end
  equal(h.page.hasUnsavedChanges(), true, label .. ": the change is kept")
end

local function written(h, label, count)
  equal(h.save(), true, label .. ": Save runs")
  equal(#h.writes, count, label .. ": ranges written")
  equal(h.eeprom, 1, label .. ": one EEPROM write")
  equal(h.page.hasUnsavedChanges(), false, label .. ": nothing left unsaved")
end

-- Modes ------------------------------------------------------------------------------------------

local MODES = "setup/controls/modes/page.lua"
-- ranges: { box id, aux index, start step, end step } for slots 1.., the rest empty.
local function openModes(ranges)
  local table34, table238 = {}, { 20 }
  for slot = 1, 20 do
    local r = ranges[slot] or { 0, 0, 136, 136 }
    for i = 1, 4 do table34[#table34 + 1] = r[i] end
    for _, v in ipairs({ r[1], 0, 0 }) do table238[#table238 + 1] = v end
  end
  local names = {}
  for i = 1, #"ARM;ANGLE;" do names[i] = string.byte("ARM;ANGLE;", i) end
  local h = open(MODES, "12.10", { [119] = { 0, 1 }, [116] = names, [34] = table34, [238] = table238 })
  function h.store(w)
    for i = 1, 4 do table34[w[1] * 4 + i] = w[i + 1] end
    for i, v in ipairs({ w[2], w[6], w[7] }) do table238[1 + w[1] * 3 + i] = v end
  end
  h.run()
  return h
end
local function aux(h, n) local w = h.writes[n or 1]; return w and w.payload[3] end

do
  local h = openModes({})
  h.press("+ Add"); h.pick("AUTO")
  equal(h.shown(), "AUTO", "new range: shown")
  refused(h, "new range on AUTO", "ARM", "ARM Range 1")
  h.pick("AUX 3")
  written(h, "then AUX 3 picked", 1)
  equal(h.writes[1] and h.writes[1].command, SET_MODE, "then AUX 3 picked: command")
  equal(aux(h), 2, "then AUX 3 picked: index")
end
do
  local h = openModes({})
  h.press("+ Add"); h.pick("AUTO")
  h.move(10)
  equal(h.shown(), "AUX 5", "AUTO takes the channel that moved")
  written(h, "after the switch was moved", 1)
  equal(aux(h), 4, "after the switch was moved: index")
end
do
  local h = openModes({})
  h.press("+ Add"); h.pick("AUTO")
  h.combo("Mode", 2)
  refused(h, "AUTO left on another mode", "ARM")
  h.reload()
  equal(h.save(), true, "after Reload: Save runs")
  equal(#h.writes + h.eeprom, 0, "after Reload: nothing to write")
end
for _, stored in ipairs({ 255, 13 }) do
  local at = "stored channel " .. stored
  local h = openModes({ { 0, stored, 40, 80 }, { 1, 3, 40, 80 } })
  equal(h.shown(), "AUTO", at .. ": shown")
  equal(h.hasText("--"), true, at .. ": no live value")
  h.move(10)
  equal(h.shown(), "AUTO", at .. ": a moved switch does not change an untouched range")
  equal(h.page.hasUnsavedChanges(), false, at .. ": opening it changes nothing")
  h.combo("Mode", 2)
  h.pick("AUX 6")
  written(h, at .. " untouched beside a changed range", 1)
  equal(h.writes[1] and h.writes[1].payload[1], 1, at .. " untouched: only the other slot is written")
  h.combo("Mode", 1)
  h.find(function(c) return c.type == "choice" and c.values[1] == "OR" end)[1].set(2)
  refused(h, at .. " changed", "ARM")
  h.pick("AUTO"); h.move(11)
  equal(h.shown(), "AUX 6", at .. " changed: AUTO picked, a moved switch is taken")
  written(h, at .. " changed, switch moved", 1)
  equal(aux(h), 5, at .. " changed, switch moved: index")
end
do
  local h = openModes({ { 0, 255, 40, 80 } })
  h.press("X")
  written(h, "a range without a channel deleted", 1)
  local p = h.writes[1] and h.writes[1].payload or {}
  equal(p[3], 0, "deleted: index")
  equal(p[4], p[5], "deleted: empty window")
end
do
  local h = openModes({ { 0, 255, 40, 80 } })
  h.close(); h.run()
  equal(h.shown(), "AUTO", "opened again: shown")
end
do
  -- A window without width is a range the flight controller does not use and the page drops.
  local h = openModes({ { 0, 255, 40, 80 } })
  h.find(function(c) return c.type == "numberEdit" end)[1].set(425)
  written(h, "an emptied window", 1)
  equal(aux(h), 0, "an emptied window: index")
end

-- Adjustments ------------------------------------------------------------------------------------

local ADJUSTMENTS = "setup/controls/adjustments/page.lua"
-- slots: { function, enable channel, value channel, step }, the rest empty.
local function openAdjustments(slots, apiVersion)
  local function record(slot)
    local s = slots[slot] or { 0, 0, 0, 0 }
    return { s[1], s[2], 136, 120, s[3], 136, 120, 136, 120, 0, 0, 200, 0, s[4] }
  end
  local ids, all = {}, {}
  for slot = 1, 42 do
    ids[slot] = slots[slot] and slots[slot][1] or 0
    for _, v in ipairs(record(slot)) do all[#all + 1] = v end
  end
  local h = open(ADJUSTMENTS, apiVersion or "12.10", {
    [167] = ids, [52] = all, [156] = function(payload)
      local out = {}
      for i = 1, 14 do out[i] = all[payload[1] * 14 + i] end
      return out
    end })
  function h.store(w)
    ids[w[1] + 1] = w[2]
    for i = 1, 14 do all[w[1] * 14 + i] = w[i + 1] end
  end
  h.run()
  return h
end
local ENABLE, VALUE = 1, 2
local function ena(h, n) local w = h.writes[n or 1]; return w and w.payload[3] end
local function val(h, n) local w = h.writes[n or 1]; return w and w.payload[6] end

do
  local h = openAdjustments({ { 14, 0, 0, 0 } })
  h.pick("AUTO", ENABLE)
  refused(h, "enable channel on AUTO", "Range 1")
  h.pick("AUX 3", ENABLE); h.pick("AUTO", VALUE)
  refused(h, "value channel on AUTO", "Pitch P", "Range 1 - Pitch P")
  h.pick("AUX 4", VALUE)
  written(h, "both picked", 1)
  equal(h.writes[1] and h.writes[1].command, SET_ADJUSTMENT, "both picked: command")
  equal(ena(h), 2, "both picked: enable index"); equal(val(h), 3, "both picked: value index")
end
do
  local h = openAdjustments({ { 14, 0, 0, 0 } })
  h.pick("AUTO", VALUE); h.move(12)
  equal(h.shown(VALUE), "AUX 7", "AUTO takes the value channel that moved")
  written(h, "value channel moved", 1)
  equal(val(h), 6, "value channel moved: index")
end
do
  local h = openAdjustments({ { 14, 0, 0, 0 }, { 15, 1, 1, 0 } })
  h.pick("AUTO", VALUE); h.combo("Range", 2); h.pick("AUX 9", VALUE)
  refused(h, "AUTO left on another slot", "Range 1")
end
for _, api in ipairs({ "12.10", "12.08" }) do
  for _, stored in ipairs({ 255, 13 }) do
    local at = "API " .. api .. ", stored value channel " .. stored
    local h = openAdjustments({ { 14, 2, stored, 0 }, { 15, 1, 1, 0 } }, api)
    equal(h.shown(ENABLE), "AUX 3", at .. ": enable shown")
    equal(h.shown(VALUE), "AUTO", at .. ": shown")
    h.move(12)
    equal(h.page.hasUnsavedChanges(), false, at .. ": a moved switch does not change an untouched slot")
    h.combo("Range", 2); h.pick("AUX 9", VALUE)
    written(h, at .. " untouched beside a changed slot", 1)
    equal(h.writes[1] and h.writes[1].payload[1], 1, at .. " untouched: only the other slot is written")
    h.combo("Range", 1); h.combo("Function", 15)
    equal(h.shown(VALUE), "AUTO", at .. ", function changed: still shown")
    refused(h, at .. " changed", "Range 1")
    h.pick("AUX 1", VALUE)
    written(h, at .. " changed, AUX 1 picked", 1)
    equal(val(h), 0, at .. " changed, AUX 1 picked: index")
  end
  local h = openAdjustments({ { 14, 255, 4, 0 } }, api)
  equal(h.shown(ENABLE), "Always", api .. ": enable 255 is Always")
  h.pick("AUX 6", VALUE)
  written(h, api .. ": Always saved", 1)
  equal(ena(h), 255, api .. ": Always is sent as 255")
  h = openAdjustments({ { 14, 13, 4, 0 } }, api)
  equal(h.shown(ENABLE), "AUTO", api .. ": enable 13 is AUTO")
  h.pick("AUX 6", VALUE)
  refused(h, api .. ": enable 13 changed", "Range 1")
  h.pick("Always", ENABLE)
  written(h, api .. ": enable 13, Always picked", 1)
  equal(ena(h), 255, api .. ": enable 13, Always picked: index")
end
do
  local h = openAdjustments({ { 14, 13, 255, 0 } })
  h.combo("Type", 0)
  written(h, "a slot without channels set to OFF", 1)
  local p = h.writes[1] and h.writes[1].payload or {}
  equal(p[2], 0, "OFF: function"); equal(p[3], 0, "OFF: enable index"); equal(p[6], 0, "OFF: value index")
end

-- Around the check --------------------------------------------------------------------------------

do
  local h = openModes({ { 1, 3, 40, 80 } })
  h.press("+ Add"); h.pick("AUTO"); h.run()
  h.combo("Mode", 2)
  refused(h, "AUTO left on another mode", "ARM", "ARM Range 1")
  h.combo("Mode", 1); h.move(12)
  equal(h.shown(), "AUX 7", "back on the mode, AUTO takes its switch")
  written(h, "and the save runs", 1)
end
do
  local h = openModes({ { 0, 255, 40, 80 } })
  h.pick("AUTO"); h.run()
  h.find(function(c) return c.type == "numberEdit" end)[1].set(425)
  h.run(); h.combo("Mode", 2); h.combo("Mode", 1)
  h.press("+ Add"); h.move(10)
  equal(h.shown(), "AUX 1", "a new range in a reused slot does not wait")
end
do
  -- AUTO picked on a range that shows AUTO already: from then on the row says that it listens.
  local h = openModes({ { 0, 255, 40, 80 } })
  equal(h.hasText("AUTO..."), false, "a range held without a channel does not listen")
  h.wanted = false; h.pick("AUTO")
  equal(h.wanted, true, "AUTO picked: the page is drawn again")
  equal(h.hasText("AUTO..."), true, "AUTO picked: the row says so")
  h.run(); h.wanted = false; h.pick("AUX 4")
  equal(h.wanted, true, "a channel picked instead: the page is drawn again")
  equal(h.hasText("AUTO..."), false, "a channel picked instead: the row no longer says so")
end
do
  local h = openModes({ { 0, 255, 40, 80 } })
  h.pick("AUX 3"); h.run()
  equal(pcall(h.reload), true, "a live value that goes away with Reload is no error")
  equal(h.shown(), "AUTO", "Reload brings the stored range back")
end
do
  local h = openModes({ { 0, 255, 40, 80 }, { 0, 255, 90, 110 } })
  local function logic(n) h.find(function(c) return c.type == "choice" and c.values[1] == "OR" end)[n].set(2) end
  logic(2); refused(h, "second range changed", "Range 2", "ARM Range 2")
  logic(1); refused(h, "first range changed too", "Range 1", "ARM Range 1, ARM Range 2")
  h.pick("AUTO", 1); h.move(10)
  equal(h.shown(1), "AUX 5", "the range AUTO was picked on takes the switch")
  equal(h.shown(2), "AUTO", "the other one does not")
end
do
  -- The notice counts the rows the pilot sees after it.
  local h = openModes({ { 0, 2, 40, 80 }, { 0, 255, 90, 110 } })
  h.find(function(c) return c.type == "numberEdit" end)[1].set(425)
  h.find(function(c) return c.type == "choice" and c.values[1] == "OR" end)[2].set(2)
  refused(h, "first window emptied", "Range 2", "ARM Range 2")
  equal(#h.find(function(c) return c.type == "choice" and c.values[1] == "AUTO" end), 2, "and the emptied row is still there")
end
do
  -- Modes is left and opened again while its save still writes, and the table the page holds then has
  -- no channel for the second range: it is not sent with a made-up one, and the save says so.
  local h = openModes({ { 0, 2, 40, 80 }, { 1, 255, 40, 80 } })
  local function logic() h.find(function(c) return c.type == "choice" and c.values[1] == "OR" end)[1].set(2) end
  logic(); written(h, "before the page is left", 1)
  h.reload(); logic(); h.combo("Mode", 2); h.pick("AUX 13")
  h.startSave()
  h.close(); h.run(); h.finishSave()
  equal(#h.writes, 1, "page opened again during a save: the range without a channel is not sent")
  equal(h.eeprom, 0, "page opened again during a save: no EEPROM write")
  equal(h.reports[1] and h.reports[1].ok, false, "page opened again during a save: the pilot is told")
end
do
  -- A slot saved as OFF is sent with some byte for a missing channel. The page keeps "missing".
  for _, n in ipairs({ VALUE, ENABLE }) do
    local h = openAdjustments({ { 14, 5, 5, 0 } })
    h.pick("AUTO", n); h.combo("Type", 0)
    written(h, "OFF with channel " .. n .. " on AUTO", 1)
    h.combo("Type", 1)
    equal(h.shown(n), "AUTO", "switched on again: channel " .. n .. " is still missing")
    refused(h, "switched on again, channel " .. n, "Range 1")
  end
end

do
  -- The flight controller changes, and the instruction limit stops the pass that fills the slots again.
  -- EdgeTX still asks the controls on screen for their values then, outside the page's error handling.
  local stopped, errors = 0, 0
  for at = 100, 3000, 50 do
    local h = openAdjustments({ [40] = { 14, 2, 3, 5 } })
    h.combo("Range", 40)
    local nodes = h.build()
    _G.rfsuite.session.signature = "other board"
    ticks = ticks + 20
    debug.sethook(function() debug.sethook(); error("CPU limit", 0) end, "", at)
    local done = pcall(h.page.wakeup, { requestRebuild = function() end })
    debug.sethook()
    if not done then
      stopped = stopped + 1
      for _, node in ipairs(nodes) do
        if type(node.get) == "function" and not pcall(node.get) then errors = errors + 1 end
        if type(node.active) == "function" and not pcall(node.active) then errors = errors + 1 end
      end
    end
  end
  equal(stopped > 10, true, "passes were stopped: " .. stopped)
  equal(errors, 0, "controls on screen after a stopped pass: errors")
end

-- A long random walk over the page, held against two rules: a range in use is written with the
-- channel its row showed when Save was pressed, and a range without a channel is never written while
-- it is in use. A save changes no channel in the page.
local seed = 1
local function rnd(n) seed = (seed * 1103515245 + 12345) % 2147483648; return math.floor(seed / 65536) % n + 1 end
-- A channel as the pilot reads it: an AUX index, 255 for Always, or false for none.
local function channelOf(field, value)
  if value == nil then return nil end
  if value >= 0 and value <= 12 or (field == "enaChannel" and value == 255) then return value end
  return false
end

local function walk(name, openPage, act, fields, first)
  seed = first
  local h = openPage()
  local trail = {}
  local function values()
    local out = {}
    for slot = 1, 42 do
      local record = h.records()[slot]
      if record then for _, field in ipairs(fields) do out[slot .. field] = channelOf(field, record[field]) end end
    end
    return out
  end
  local function fail(what)
    failures = failures + 1
    print("FAIL walk " .. name .. " seed " .. first .. ": " .. what .. " after " .. table.concat(trail, ", ", math.max(1, #trail - 7)))
  end
  for _ = 1, 80 do
    checks = checks + 1
    local what = rnd(8)
    if what <= 2 then
      local ch = 5 + rnd(13)
      trail[#trail + 1] = "move " .. ch
      h.toggle(ch)
    elseif h.covered then
      trail[#trail + 1] = "dismiss"; h.build()
    elseif what == 3 then
      trail[#trail + 1] = "save"
      local before = values()
      -- The rows stand in the order of their records, so each one has its own record, behind the last.
      local place = 0
      for n, choice in ipairs(h.find(function(node) return node.type == "choice" and node.values[1] == "AUTO" end)) do
        local index, shown, owner, owners, at = choice.get(), nil, nil, 0, 0
        shown = choice.values[index]
        for slot = 1, 42 do
          local record = h.records()[slot]
          for f, field in ipairs(record and fields or {}) do
            local value = record[field]
            record[field] = value == 7 and 8 or 7
            if choice.get() ~= index then owner, owners, at = slot .. field, owners + 1, slot * 10 + f end
            record[field] = value
          end
        end
        local value = owner and before[owner]
        local right = value == false and "AUTO" or value == 255 and "Always" or "AUX " .. ((value or 99) + 1)
        if owners ~= 1 or shown ~= right or at <= place then
          fail("row " .. n .. " shows " .. tostring(shown) .. ", its record " .. tostring(owner) .. " holds " .. tostring(value)); return
        end
        place = at
      end
      h.save()
      for _, w in ipairs(h.writes) do
        local p = w.payload
        local inUse = w.command == SET_MODE and (p[4] < 128 and p[4] or p[4] - 256) < (p[5] < 128 and p[5] or p[5] - 256)
          or w.command == SET_ADJUSTMENT and p[2] ~= 0
        for i, field in ipairs(fields) do
          local shown = before[(p[1] + 1) .. field]
          if inUse and (not shown or p[i * 3] ~= shown) then
            fail(field .. " of slot " .. (p[1] + 1) .. " showed " .. tostring(shown) .. ", sent " .. tostring(p[i * 3])); return
          end
        end
      end
      local after = values()
      for key, value in pairs(before) do
        if after[key] ~= value then fail("the save changed " .. key .. " from " .. tostring(value) .. " to " .. tostring(after[key])); return end
      end
    elseif what == 4 then
      trail[#trail + 1] = "reload"; h.reload()
    else
      trail[#trail + 1] = act(h)
    end
  end
end

local function channelAction(h)
  local rows = #h.find(function(node) return node.type == "choice" and node.values[1] == "AUTO" end)
  if rows == 0 then return "nothing" end
  local n = rnd(rows)
  if rnd(2) == 1 then h.pick("AUTO", n); h.run(); return "AUTO on row " .. n end
  h.pick("AUX 7", n); h.run()
  return "AUX 7 on row " .. n
end
local function closeNotice(h)
  local notice = h.find(function(c) return c.type == "notice" end)[1]
  if notice then notice.press(); h.run() end
end
for first = 1, 60 do
  walk("Modes", function()
      local ranges = { { 0, 255, 40, 80 }, { 0, 2, 90, 110 }, { 1, 13, 40, 80 }, { 1, 4, 40, 80 } }
      -- Every third walk starts with one free slot left.
      if first % 3 == 0 then for slot = 5, 19 do ranges[slot] = { 1, 3, 40, 80 } end end
      return openModes(ranges)
    end,
    function(h)
      local what = rnd(7)
      if what == 1 then local m = rnd(2); h.combo("Mode", m); return "mode " .. m end
      if what == 2 then h.press("+ Add"); h.run(); closeNotice(h); return "add" end
      if what == 3 and h.channel(1) then h.press("X"); h.run(); return "delete" end
      if what == 4 and h.channel(1) then
        -- Start of the first row: past its End, which empties the window, or back below it.
        local value = rnd(2) == 1 and 425 or 200
        h.find(function(c) return c.type == "numberEdit" end)[1].set(value); h.run()
        return "start " .. value
      end
      return channelAction(h)
    end, { "auxChannelIndex" }, first)
  walk("Adjustments", function() return openAdjustments({ { 14, 2, 255, 0 }, { 15, 13, 3, 0 }, { 16, 255, 4, 5 } }, first % 2 == 0 and "12.08" or nil) end,
    function(h)
      local what = rnd(7)
      if what == 1 then local slot = rnd(3); h.combo("Range", slot); return "slot " .. slot end
      if what == 2 then local kind = rnd(3) - 1; h.combo("Type", kind); return "type " .. kind end
      if what == 3 and h.channel(2) then
        local fn = rnd(2) == 1 and 0 or 15
        h.combo("Function", fn)
        return "function " .. fn
      end
      local step = h.find(function(c) return c.type == "field" end)[1]
      if what == 4 and step then step.set(0); h.run(); return "step 0" end
      return channelAction(h)
    end, { "enaChannel", "adjChannel" }, first)
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
