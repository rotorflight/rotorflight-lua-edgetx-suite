-- The real Modes and Adjustments pages with scripted MSP replies and channels the test moves: `channels` is
-- the mixer's value in the radio, `h.received` what the flight controller gets, in microseconds. Used by the tests of both pages; run from the repository root.
local MARKERS = { [61] = true, [50] = true, [40] = true, [96] = true, [109] = true }
local SET_MODE, SET_ADJUSTMENT, EEPROM, BOXIDS, RC = 35, 53, 250, 119, 105
local readerWorld = dofile("bin/settings_core/reader_world.lua")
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
  function queue:isProcessed() return self.entries[self.at] == nil end
  -- By client only, and what is dropped is told. A command that was sent stays quiet: `sent` is how a test says so.
  function queue:clear(client)
    for i = #self.entries, self.at, -1 do
      local entry = self.entries[i]
      if client ~= nil and entry.client == client then
        table.remove(self.entries, i)
        if entry.sent then self.quietUntil = { [entry.command] = ticks / 100 + 2 } end
        if entry.errorHandler then entry.errorHandler(entry, "cleared") end
      end
    end
  end
  local link = {}
  local mspState = { queue = queue, lastArmed = false, lastConnected = true, values = {}, link = link }
  local stubs = {
    ["ui/controls.lua"] = Controls,
    ["ui/confirm_dialog.lua"] = { show = function(o) o.onConfirm() end },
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

  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/" .. pagePath))())
  -- A module that keeps its state in the global table, so the page's own copy shares this one's.
  local pipeline = assert(loadfile("src/rfsuite/tasks/msp/save_pipeline.lua"))()
  pipeline.reset()
  local h = { page = page, queue = queue, reports = {}, writes = {}, order = {}, eeprom = 0, replies = replies, state = mspState }
  -- In the order of the flight controller: AUX 1 is the sixth. Radio channel n is number n here.
  h.received = {}
  for i = 1, 18 do h.received[i] = 1500 end
  local lastResult

  local function ctx()
    return { children = {}, x = 0, y = 0, w = h.width or 780, h = 400, i18n = h.i18n, armed = mspState.lastArmed, requestRebuild = function() h.wanted = true end,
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
    -- An answer that never comes: the queue gives a message without repeats up after two seconds.
    if entry.command == RC and h.silent then
      ticks = ticks + 200
      queue.quietUntil = { [RC] = ticks / 100 + 2 }
      if not stoppable(entry.errorHandler, entry, "max_retries") then return false end
      queue.at = queue.at + 1
      return true
    end
    entry.__sentAt = ticks / 100 -- as the queue notes it
    local bytes = {}
    -- The block around a save and the looks at it are bin/msp/verify_arming_block.lua's; the order here is of the values.
    -- So is the save's own marker question in front of the first look (Runtime.nextMarker).
    local marker = MARKERS[entry.command] and string.find(tostring(entry.client), "^save:") ~= nil
    if entry.command ~= 99 and entry.command ~= 101 and not marker then h.order[#h.order + 1] = entry.command end
    if entry.command == 99 then h.blocked = entry.payload[1] == 1 end -- the block against arming, told by MSP_STATUS
    if entry.command == 101 then
      for i = 1, 30 do bytes[i] = 0 end
      bytes[20] = h.blocked and 1 or 0
    elseif entry.command == 99 then
      bytes = {}
    elseif entry.command == RC then
      h.asked = (h.asked or 0) + 1
      for i = 1, #h.received do bytes[i * 2 - 1], bytes[i * 2] = h.received[i] & 255, h.received[i] >> 8 end
    elseif entry.command == EEPROM then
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
    if not stoppable(entry.processReply, entry, bytes) then
      -- A question that is asked once has had its answer: it is given up when its time is over.
      if entry.command ~= RC then return false end
      ticks = ticks + 200
      queue.quietUntil = { [RC] = ticks / 100 + 2 }
      stoppable(entry.errorHandler, entry, "max_retries")
    end
    queue.at = queue.at + 1
    dispatch()
    return true
  end
  -- The next message goes out now, and is answered later.
  function h.send()
    local entry = queue.entries[queue.at]
    assert(entry.sendIf(entry), "the message in front may not go out")
    entry.sendIf = nil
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
    assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
    page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/" .. pagePath))())
    h.page = page
  end
  function h.run()
    for _ = 1, 6 do
      while queue.entries[queue.at] and not (h.held and queue.entries[queue.at].isWrite and queue.entries[queue.at].command ~= 99) do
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
  -- Radio channel ch stands there: the mixer's value, and what the flight controller gets of it.
  function h.stands(ch, mixed, us) channels["ch" .. ch], h.received[ch] = mixed, us end
  -- Radio channel ch is moved; the page sees its resting place first.
  function h.toggle(ch)
    h.run()
    if channels["ch" .. ch] == 0 then h.stands(ch, 1024, 2012) else h.stands(ch, 0, 1500) end
    h.run()
  end
  function h.move(ch) h.run(); h.stands(ch, 1024, 2012); h.run() end
  function h.commandsWaiting(command)
    local n = 0
    for i = queue.at, #queue.entries do if queue.entries[i].command == command then n = n + 1 end end
    return n
  end
  return h
end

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

return { MODES = MODES, Controls = Controls, openModes = openModes, openAdjustments = openAdjustments, STOP = STOP,
  SET_MODE = SET_MODE, SET_ADJUSTMENT = SET_ADJUSTMENT, EEPROM = EEPROM, BOXIDS = BOXIDS, RC = RC,
  setTicks = function(value) ticks = value end }
