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

local readerWorld = dofile("bin/settings_core/reader_world.lua")
local SET_MODE, SET_ADJUSTMENT, EEPROM, BOXIDS = 35, 53, 250, 119
local channels, ticks
local STOP = "CPU limit"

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
  local link = {}
  local mspState = { queue = queue, lastArmed = false, lastConnected = true, values = {}, link = link }
  local stubs = {
    ["ui/controls.lua"] = Controls,
    ["ui/confirm_dialog.lua"] = {},
    ["ui/loading_overlay.lua"] = {
      append = function(children, o) children[#children + 1] = { type = "overlay", title = o.title } end,
      appendNotice = function(children, o)
        children[#children + 1] = { type = "notice", message = o.message, press = o.press }
      end
    },
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return mspState end, pageLink = function() return link end }),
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

  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/" .. pagePath))())
  -- A module that keeps its state in the global table, so the page's own copy shares this one's.
  local pipeline = assert(loadfile("src/rfsuite/tasks/msp/save_pipeline.lua"))()
  pipeline.reset()
  local h = { page = page, reports = {}, writes = {}, order = {}, eeprom = 0, replies = replies }
  local lastResult

  local function ctx()
    return { children = {}, x = 0, y = 0, w = 780, h = 400, requestRebuild = function() h.wanted = true end,
      reportSave = function(report) h.reports[#h.reports + 1] = report end }
  end
  -- The instruction limit stops a pass anywhere; the host goes on with the next one.
  local function stoppable(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and err ~= STOP then error(err, 0) end
    return ok, err
  end
  -- The tool and the dashboard drive shared deadlines before the queue pump.
  -- Observe the real terminal pipeline result once, as the host's notice does.
  local function dispatch()
    stoppable(pipeline.wakeup)
    local progress = pipeline.getProgress()
    local result = progress and progress.terminal and progress.result
    if result and result ~= lastResult then
      lastResult = result
      h.reports[#h.reports + 1] = {ok = result.status == "done" and result.saved == true, result = result}
    end
  end
  -- Handles the next message as tasks/msp/queue.lua does off the wire: one that may not be sent is given
  -- up; one whose handler the instruction limit stopped stays, is sent again and answered again.
  function h.answer(firstTurn)
    if not firstTurn then dispatch() end
    local entry = queue.entries[queue.at]
    if not entry then return false end
    if entry.sendIf then
      local asked, allowed = stoppable(entry.sendIf, entry)
      if not asked then return false end
      if not allowed then
        if not stoppable(entry.errorHandler, entry, "withheld") then return false end
        queue.at = queue.at + 1
        dispatch()
        return true
      end
    end
    local bytes = {}
    h.order[#h.order + 1] = entry.command
    if entry.command == EEPROM then
      h.eeprom, h.stored = h.eeprom + 1, true
    elseif entry.isWrite then
      h.writes[#h.writes + 1] = entry
      h.store(entry.payload)
    else
      bytes = h.replies[entry.command] or entry.simulatorResponse
      if type(bytes) == "function" then
        slotAsked = entry.payload[1] + 1
        bytes = bytes(entry.payload)
      end
    end
    if not stoppable(entry.processReply, entry, bytes) then return false end
    queue.at = queue.at + 1
    dispatch()
    return true
  end
  -- An answer that was under way when the save was given up: the message itself is out already.
  function h.lateAnswer()
    local entry = queue.entries[queue.at]
    queue.at = queue.at + 1
    stoppable(entry.processReply, entry, {})
    dispatch()
  end
  -- The link is lost, or the model arms: everything queued is dropped and its owners are told.
  function h.drop()
    local last = #queue.entries
    for i = queue.at, last do
      local entry = queue.entries[i]
      queue.at = i + 1
      if entry.errorHandler then stoppable(entry.errorHandler, entry, "cleared") end
    end
    dispatch()
  end
  function h.wait(seconds) ticks = ticks + seconds * 100; h.run() end
  -- The page's file was let go while other pages were open and is loaded again; the session stays.
  function h.loadAgain()
    page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/" .. pagePath))())
    h.page = page
  end
  function h.run()
    for _ = 1, 6 do
      while queue.entries[queue.at] and not (h.held and queue.entries[queue.at].isWrite) do
        if not h.answer() then break end
      end
      ticks = ticks + 20
      dispatch()
      stoppable(page.wakeup, ctx())
      -- The host builds the page again when asked, but not under a notice of its own.
      if h.wanted and not h.covered then h.build() end
    end
  end
  -- What stands on screen is the last build that came through; one that was stopped is tried again.
  function h.build()
    h.wanted, h.covered = false, false
    local c = ctx()
    if stoppable(page.build, c) then h.scene = c.children else h.wanted = true end
    return c.children
  end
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
  function h.combo(label, value, alone)
    local node = assert(h.find(function(c) return c.type == "combo" and c.label == label end)[1], "no " .. label)
    node.set(value)
    if not alone then h.run() end
  end
  function h.press(text) assert(h.find(function(c) return c.type == "button" and c.text == text end)[1], text).press() end
  function h.hasText(text)
    return #h.find(function(c) return c.type == "label" and c.text == text end) > 0
  end
  function h.save()
    h.writes, h.eeprom, h.reports = {}, 0, {}
    pipeline.dismiss()
    local result = page.onSave(ctx())
    h.covered = h.reports[1] ~= nil and h.reports[1].ok == false
    h.run()
    return result
  end
  function h.reload() pipeline.dismiss() page.onReload(ctx()); h.run() end -- the host asks for it only once its notice is read
  function h.close() stoppable(page.onClose); h.wanted = true end
  -- One pass with at most one answer before it, as a slow link has it.
  function h.pass()
    h.answer()
    ticks = ticks + 20
    dispatch()
    stoppable(page.wakeup, ctx())
    if h.wanted and not h.covered then h.build() end
  end
  -- Reads waiting in the queue, behind a write that is held for instance.
  function h.readsWaiting()
    local n = 0
    for i = queue.at, #queue.entries do if not queue.entries[i].isWrite then n = n + 1 end end
    return n
  end
  function h.idle() return queue.entries[queue.at] == nil end
  function h.records() return records end
  function h.startSave()
    h.held, h.writes, h.order, h.eeprom, h.reports = true, {}, {}, 0, {}
    local _, started = stoppable(page.onSave, ctx())
    h.run()
    return started == true
  end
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

-- A Modes save that is still on its way when the page is left ------------------------------------
--
-- Two ranges are changed: the first gets another logic, the second, whose stored channel is `stored`,
-- gets AUX 13. The writes are held, so what follows happens while the save runs.
local function saveUnderWay(stored)
  local h = openModes({ { 0, 2, 40, 80 }, { 1, stored, 40, 80 } })
  local function logic(n) h.find(function(c) return c.type == "choice" and c.values[1] == "OR" end)[1].set(n) end
  logic(2); h.save()
  h.reload(); logic(1); h.combo("Mode", 2); h.pick("AUX 13")
  equal(h.startSave(), true, "the save starts")
  return h
end
local function busy(h, title)
  return #h.find(function(c) return c.type == "overlay" and (title == nil or c.title == title) end) > 0
end
local function overlays(scene)
  local titles = {}
  for _, c in ipairs(scene) do if c.type == "overlay" then titles[#titles + 1] = c.title end end
  return titles
end
local function position(h, command)
  for i, c in ipairs(h.order) do if c == command then return i end end
  return nil
end
-- Both ranges went out as they stood when Save was pressed, once, and were stored.
local function whole(h, at)
  equal(#h.writes, 2, at .. ": ranges written")
  equal(aux(h, 1), 2, at .. ": first channel"); equal(aux(h, 2), 12, at .. ": second channel")
  equal(h.eeprom, 1, at .. ": one EEPROM write")
  equal(#h.reports, 1, at .. ": one notice")
  equal(h.reports[1] and h.reports[1].ok, true, at .. ": the notice says saved")
end
do
  local h = openModes({{0, 2, 40, 80}})
  local retained = assert(h.channel())
  h.pick("AUX 13")
  equal(h.startSave(), true, "retained scene: save started")
  retained.set(9 + 1)
  equal(h.records()[1].auxChannelIndex, 12, "retained scene cannot change the range during save")
  h.finishSave()
  equal(aux(h), 12, "retained scene: original save bytes")
  equal(h.shown(), "AUX 13", "retained scene: displayed value is the one saved")
  h.pick("AUX 7")
  equal(h.page.hasUnsavedChanges(), true, "new edit keeps its dirty mark")
  h.close(); h.run()
  equal(h.shown(), "AUX 13", "opened again: the stored channel, not the edit that was left")
  local current = h.records()
  local ok = pcall(retained.set, 8 + 1)
  equal(ok and h.records() == current and not h.page.hasUnsavedChanges(), true, "closed scene cannot mark the replacement visit edited")
end
-- The page can be used: it is not covered, shows the stored channel of the second range, and saves.
local function usable(h, at, channel)
  local ready = #h.find(function(c) return c.type == "combo" and c.label == "Mode" end) == 1
  equal(ready, true, at .. ": the page can be used")
  if not ready then return end
  h.combo("Mode", 2)
  equal(h.shown(), channel, at .. ": the stored channel is shown")
  equal(h.page.hasUnsavedChanges(), false, at .. ": no change is marked")
  h.pick("AUX 9")
  written(h, at .. ", then AUX 9 picked", 1)
  equal(aux(h), 8, at .. ", then AUX 9 picked: index")
end

for _, stored in ipairs({ 255, 4 }) do
  for _, again in ipairs({ false, true }) do
    local at = "opened again during a save, stored channel " .. stored .. (again and ", page file loaded again" or "")
    local h = saveUnderWay(stored)
    h.close()
    if again then h.loadAgain() end
    h.run()
    equal(busy(h, "@i18n(app.loading)@"), true, at .. ": the page has nothing to show before it can read")
    equal(h.page.onSave({}), false, at .. ": a second Save does not start")
    h.page.onReload({}); h.run()
    equal(#h.order, 0, at .. ": nothing is read or written meanwhile")
    equal(h.readsWaiting(), 0, at .. ": and no read waits behind the writes")
    h.finishSave()
    whole(h, at)
    local first = 0
    for _, command in ipairs(h.order) do if command == BOXIDS then first = first + 1 end end
    equal(first, 1, at .. ": the page reads once")
    equal((position(h, 34) or 0) > (position(h, EEPROM) or 0), true, at .. ": it reads after the EEPROM write")
    usable(h, at, "AUX 13")
  end
end
do
  local at = "left during a save and not opened again"
  local h = saveUnderWay(255)
  h.close()
  h.held = false
  for _ = 1, 10 do h.answer() end
  whole(h, at)
  equal(h.reports[1] and h.reports[1].result and h.reports[1].result.status, "done", at .. ": the host's saved notice")
end
for _, left in ipairs({ false, true }) do
  -- The same for a lost link and for a model that arms: the queue is cleared.
  local at = "queue cleared after the first range, page " .. (left and "opened again" or "open")
  local h = saveUnderWay(4)
  h.answer()
  if left then h.close(); h.run() end
  h.drop(); h.held = false; h.run()
  equal(#h.writes, 1, at .. ": the second range is not sent any more")
  equal(h.eeprom, 0, at .. ": no EEPROM write")
  equal(h.reports[1] and h.reports[1].ok, false, at .. ": the notice says not saved")
  equal(h.page.hasUnsavedChanges(), not left, at .. ": changes kept")
  if left then usable(h, at, "AUX 5") else written(h, at .. ", Save again", 2) end
end
do
  local at = "a slow save"
  local h = saveUnderWay(4)
  h.close(); h.run()
  h.wait(25); h.answer(); h.wait(25)
  equal(busy(h), true, at .. ": 50 s after Save, 25 s after an answer, it still runs")
  h.finishSave()
  whole(h, at)
end
for _, left in ipairs({ false, true }) do
  local at = "no answer for 30 s, page " .. (left and "opened again" or "open")
  local h = saveUnderWay(4)
  h.answer()
  if left then h.close(); h.run() end
  h.wait(31)
  equal(h.reports[1] and h.reports[1].ok, false, at .. ": the notice says not saved")
  h.finishSave()
  equal(#h.writes, 1, at .. ": a late answer sends nothing more")
  equal(h.eeprom, 0, at .. ": no EEPROM write")
  equal(#h.reports, 1, at .. ": one notice")
  if left then usable(h, at, "AUX 5") else written(h, at .. ", Save again", 2) end
end

for _, stopped in ipairs({ "late", "withheld" }) do
  for _, delay in ipairs({30, 31}) do
    -- The page is closed for longer than the limit. The dashboard's first MSP
    -- turn can handle a queued message before its shared deadline driver runs.
    local at = "no answer for " .. delay .. " s with the page closed, then " .. stopped
    local h = saveUnderWay(4)
    h.answer()
    h.close()
    local active = _G.rfsuite.tasks.savePipeline.run
    ticks = math.floor(active.phaseStart.at * 100 + 0.5) + delay * 100
    if stopped == "late" then h.lateAnswer() else h.answer(true) end
    equal(#h.writes, 1, at .. ": nothing more is sent")
    equal(h.reports[1] and h.reports[1].ok, false, at .. ": the notice says not saved")
    h.held = false; h.run()
    usable(h, at, "AUX 5")
  end
end

-- One pass is stopped at one instruction of the page, anywhere between Save and the page in use again.
-- Whatever the place: a range goes out with the bytes of Save and no others, "saved" is said only when
-- everything was answered, the page does not stay covered, and once it can be used, no write of the first
-- save follows one of the next.
local COURSES = {
  ["left and opened again"] = function(h) h.startSave(); h.close(); h.run(); h.finishSave() end,
  ["page stays open"] = function(h) h.startSave(); h.finishSave() end,
  ["queue cleared"] = function(h) h.startSave(); h.answer(); h.drop(); h.held = false; h.run() end,
  ["queue cleared, opened again"] = function(h) h.startSave(); h.close(); h.run(); h.drop(); h.held = false; h.run() end,
  ["no answer"] = function(h) h.startSave(); h.wait(31); h.held = false; h.run() end,
  ["no answer, opened again"] = function(h) h.startSave(); h.close(); h.run(); h.wait(31); h.held = false; h.run() end,
}
local PAGE_SOURCE = "@src/rfsuite/app/pages/" .. MODES
for course, run in pairs(COURSES) do
  local step = tonumber(os.getenv("STOP_EVERY")) or 23
  local at, stops = 1, 0
  while true do
    local h = openModes({ { 0, 2, 40, 80 }, { 1, 4, 40, 80 } })
    h.find(function(c) return c.type == "choice" and c.values[1] == "OR" end)[1].set(2)
    h.combo("Mode", 2); h.pick("AUX 13")
    local stopped = false
    -- After `at` instructions, at the next one that is the page's own.
    local function stop()
      if debug.getinfo(2, "S").source ~= PAGE_SOURCE then return debug.sethook(stop, "", 1) end
      stopped = true
      debug.sethook()
      error(STOP, 0)
    end
    debug.sethook(stop, "", at)
    run(h)
    debug.sethook()
    if not stopped then break end
    stops = stops + 1
    local label = course .. ", stopped at instruction " .. at
    -- The pilot changes a range as soon as the page is uncovered, whatever is still on its way.
    local edited = false
    for n = 1, 200 do
      h.pass()
      if not edited and not next(h.scene and overlays(h.scene) or {}) and h.page.canSave() then
        edited = true
        h.combo("Mode", 2, true); h.pick("AUX 7")
      end
      if h.idle() and (edited or n > 170) then break end
    end
    for _, title in ipairs(overlays(h.scene)) do
      equal(title ~= "@i18n(app.saving)@" and title ~= "@i18n(app.loading)@", true, label .. ": no box stays on screen")
    end
    if edited then
      equal(h.page.hasUnsavedChanges(), true, label .. ": a change made at once keeps its mark")
    end
    -- A read stopped before its first message leaves the loading box up until the page is opened again.
    if busy(h) then h.close(); h.run() end
    for _, w in ipairs(h.writes) do
      equal(table.concat(w.payload, " "), w.payload[1] == 0 and "0 0 2 40 80 1 0" or "1 1 12 40 80 0 0", label .. ": bytes")
    end
    for _, report in ipairs(h.reports) do
      if report.ok then
        local seen = {}
        for _, w in ipairs(h.writes) do seen[w.payload[1]] = true end
        equal(seen[0] and seen[1] and h.stored, true, label .. ": saved is said with everything stored")
      end
    end
    -- Reload reads. Only a read stopped before its first message holds it up until the page is opened again.
    h.reload()
    if busy(h) or not h.page.canSave() then h.close(); h.run() end
    h.combo("Mode", 2); h.pick("AUX 9")
    equal(h.save(), true, label .. ": Save runs again")
    equal(#h.writes, 1, label .. ": with the one changed range")
    equal(aux(h), 8, label .. ": and the new channel")
    at = at + step
  end
  equal(stops > 20, true, course .. ": stopped at " .. stops .. " places")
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
  -- The table is read again, and the instruction limit stops a pass on the way to the slots being filled anew.
  -- EdgeTX still asks the controls on screen for their values then, outside the page's error handling.
  local stopped, errors = 0, 0
  for at = 100, 12000, 200 do
    local h = openAdjustments({ [40] = { 14, 2, 3, 5 } })
    h.combo("Range", 40)
    local nodes = h.build()
    _G.rfsuite.session.setup_controls_adjustments = nil
    local hit = false
    local function stop()
      if not string.find(debug.getinfo(2, "S").source, "@src/rfsuite/app/pages/", 1, true) then return debug.sethook(stop, "", 1) end
      debug.sethook()
      hit = true
      error(STOP, 0)
    end
    debug.sethook(stop, "", at)
    for _ = 1, 8 do
      h.pass()
      if hit then break end
    end
    debug.sethook()
    if hit then
      stopped = stopped + 1
      for _, node in ipairs(nodes) do
        if type(node.get) == "function" and not pcall(node.get) then errors = errors + 1 end
        if type(node.active) == "function" and not pcall(node.active) then errors = errors + 1 end
      end
      h.run()
      equal(h.shown(ENABLE), "AUX 3", "stopped at " .. at .. ": the slot is there again")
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
      local before, unused = values(), {}
      -- A range the flight controller does not use has some byte there once it is stored, and the page does not show it.
      for slot = 1, 42 do
        local range = h.records()[slot] and h.records()[slot].range
        if range and range.start >= range["end"] then for _, field in ipairs(fields) do unused[slot .. field] = true end end
      end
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
        if after[key] ~= value and not unused[key] then fail("the save changed " .. key .. " from " .. tostring(value) .. " to " .. tostring(after[key])); return end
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
