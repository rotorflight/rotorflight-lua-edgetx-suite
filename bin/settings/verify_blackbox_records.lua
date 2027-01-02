-- Drive the actual Blackbox Configuration and Logging pages and pipeline with
-- recorded MSP replies. The hosted wire fixture separately proves real identity.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local source = "src/rfsuite/"
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then failures = failures + 1; print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual)) end
end
local specs = {
  { name = "configuration", reads = {101, 36, 80, 59}, writes = {81, 60, 250} },
  { name = "logging", reads = {36, 80}, writes = {81, 250} }
}
local apiNames = { [101] = "status", [36] = "feature_config", [80] = "blackbox_config", [59] = "debug_config" }
local apis, initial, changed = {}, {}, {}
for cmd, name in pairs(apiNames) do
  apis[cmd] = assert(loadfile(source .. "tasks/msp/api/" .. name .. ".lua"))()
  initial[cmd] = { table.unpack(apis[cmd].simulatorResponse) }
  changed[cmd] = { table.unpack(initial[cmd]) }
end
-- Unowned high bits, a non-preset denominator, opaque erase/grace bytes, and
-- the complete debug counts must survive a round trip unchanged unless edited.
initial[80] = {1, 1, 1, 7, 0, 0xA5, 0xB6, 0xC7, 0xD8, 0x34, 0x12, 1, 37}
changed[80] = {1, 2, 1, 17, 0, 0xA4, 0xB6, 0xC7, 0xD8, 0x35, 0x12, 0, 38}
initial[59], changed[59] = {18, 12, 3, 63}, {19, 13, 4, 64}
changed[101][1], changed[36][1] = 241, 128
local function text(bytes) return table.concat(bytes, ",") end

local function newPage(spec, start, unidentified)
  local id
  if not unidentified then id = "board-a" end
  _G.rfsuite = { palette = {}, session = { signature = "same", mcu_id = id, apiVersion = "12.0.9" },
    paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local ticks = 0
  function getTime() return ticks end
  local state = { lastArmed = false, lastConnected = true, values = { mcuId = id }, link = { id = id, up = true, cleaned = true } }
  state.pageVisit = { link = state.link }
  local queue = { entries = {} }
  function queue:add(entry)
    if entry.command == self.stopCommand and self.stop == "before" then self.stop = nil; error("CPU limit", 0) end
    entry.__for = state.link; entry.__pageVisit = state.pageVisit
    self.entries[#self.entries + 1] = entry
    if entry.command == self.stopCommand and self.stop == "after" then self.stop = nil; error("CPU limit", 0) end
  end
  function queue:clear() end
  state.queue = queue
  local accepted, setter, debugMode
  accepted = {}
  local controls = {
    STATIC_SECTION_H = 50,
    appendStaticSectionHeader = function() end,
    appendComboSelect = function(_, _, _, _, label, options, current, set)
      if label == "Debug Mode" then debugMode = { options = options, current = current, set = set } end
      -- The logging mode: a value the flight controller uses at once, so its save sends no restart.
      if not setter and label == "Logging mode" then setter = { set = set, value = current == 1 and 2 or 1 } end
      return 40
    end,
    appendRadioSwitch = function(_, _, _, _, _, get, set)
      if not setter then setter = { set = set, value = not get() } end
      return 40
    end,
    appendNumberField = function() return 40 end
  }
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = { isArmed = function() return state.lastArmed end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["ui/controls.lua"] = controls, ["ui/loading_overlay.lua"] = { append = function() end }
  }
  local pipeline, refused
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == refused then return nil end
    if relative == "tasks/msp/save_pipeline.lua" and pipeline then return function() return pipeline end end
    if stubs[relative] == false then return nil end
    if stubs[relative] then return function() return stubs[relative] end end
    return assert(loadfile(source .. relative))
  end
  pipeline = assert(loadfile(source .. "tasks/msp/save_pipeline.lua"))()
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/setup/controls/blackbox/" .. spec.name .. "/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui, "Blackbox UI state missing")
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end, reportSave = function() end }
  local h = { page = page, ui = ui, queue = queue, state = state, pipeline = pipeline, accepted = accepted, ctx = ctx, spec = spec,
    refuse = function(module)
      refused = module
      -- Held already, it would not be asked for.
      if module then _G.rfsuite.clearModule(module) end
    end,
    wakePipeline = function() ticks = ticks + 1; pipeline.wakeup() end }
  function h.wakeup() h.wakePipeline(); page.wakeup(ctx) end
  function h.editor()
    setter, debugMode = nil, nil; ctx.children = {}; page.build(ctx)
    return assert(setter, "editable control was not built")
  end
  function h.debugMode() h.editor(); return assert(debugMode, "no Debug Mode row") end
  if start ~= false then page.wakeup(ctx) end
  return h
end

local function reply(h, msg, records)
  msg.__pageReadId = h.state.values.mcuId
  msg.processReply(msg, assert(records[msg.command], "missing reply for " .. tostring(msg.command)))
end

-- The actual queue checks sendIf before sending, not after. A stopped add can
-- leave an abandoned message next to its retry; count only authorized sends.
local function drain(h, first, records)
  local sent, i = {}, first
  while i <= #h.queue.entries do
    local msg = h.queue.entries[i]
    if records[msg.command] then
      if not msg.sendIf or msg.sendIf(msg) then
        sent[#sent + 1] = msg.command
        reply(h, msg, records)
      else
        msg.errorHandler(msg, "withheld")
      end
    end
    i = i + 1
    assert(i < first + 30, "read chain did not stop")
  end
  return text(sent)
end
local function complete(h, records)
  local cache = _G.rfsuite.session.blackbox
  local cfg, feature = apis[80].parse(records[80]), apis[36].parse(records[36])
  if type(cache) ~= "table" or type(cache.blackbox_config) ~= "table" or type(cache.feature_config) ~= "table" then return false end
  if text(apis[80].buildWritePayload(h.ui.cfg)) ~= text(apis[80].buildWritePayload(cfg))
    or text(apis[80].buildWritePayload(cache.blackbox_config)) ~= text(apis[80].buildWritePayload(cfg))
    or cache.blackbox_config.blackbox_supported ~= cfg.blackbox_supported or h.ui.cfg.blackbox_supported ~= cfg.blackbox_supported
    or h.spec.name == "logging" and h.ui.featureBitmap ~= feature.enabledFeatures or cache.feature_config.enabledFeatures ~= feature.enabledFeatures then return false end
  if h.spec.name == "configuration" then
    local dbg, status = apis[59].parse(records[59]), apis[101].parse(records[101])
    if type(cache.debug_config) ~= "table" then return false end
    for k, v in pairs(dbg) do if h.ui.debug[k] ~= v or cache.debug_config[k] ~= v then return false end end
    return h.ui.pidDeltaUs == status.task_delta_time_pid and cache.status.task_delta_time_pid == status.task_delta_time_pid
  end
  return true
end
local function prepare(spec)
  local h = newPage(spec)
  assert(drain(h, 1, initial) == text(spec.reads) and h.page.canSave() and complete(h, initial), "control: initial complete record")
  return h
end
local function scenario(spec, name, test)
  local function eq(a, b, label) equal(a, b, spec.name .. " " .. name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end
local function stopped(fn)
  local ok, err = pcall(fn)
  return not ok and err == "CPU limit"
end
local function edit(h)
  local editor = h.editor(); editor.set(editor.value)
end

for _, spec in ipairs(specs) do
  scenario(spec, "held read and stale editor", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.page.onReload(h.ctx)
    for _ = 1, 5 do h.page.wakeup(h.ctx) end
    eq(#h.queue.entries, #spec.reads + 1, "held request not repeated")
    editor.set(editor.value)
    eq(h.ui.dirty, false, "old editor cannot edit held record")
    eq(h.page.canSave(), false, "held read cannot save")
    eq(drain(h, #spec.reads + 1, changed), text(spec.reads), "full chain answers")
    eq(h.page.canSave() and complete(h, changed), true, "updated full record ready")
    editor.set(editor.value)
    eq(h.ui.dirty, false, "old editor cannot edit current record")
    edit(h); eq(h.ui.dirty, true, "current editor changes record")
    h.page.onClose(); local first = #h.queue.entries + 1; h.page.wakeup(h.ctx)
    eq(drain(h, first, initial), text(spec.reads), "reopened visit accepts a new record")
    editor.set(editor.value)
    eq(h.ui.dirty, false, "closed visit retained editor cannot edit new visit")
  end)

  scenario(spec, "old callbacks", function(eq)
    local h = prepare(spec); local old = h.queue.entries[1]; h.page.onReload(h.ctx)
    local before = #h.queue.entries
    reply(h, old, changed)
    old.errorHandler(old, "cleared")
    eq(#h.queue.entries, before, "retired step cannot append or fail the current chain")
    eq(drain(h, before, changed), text(spec.reads), "current chain completes")
    eq(h.page.canSave() and complete(h, changed), true, "current record remains ready")
    local current = _G.rfsuite.session.blackbox
    h.page.onClose(); h.page.wakeup(h.ctx)
    reply(h, old, initial)
    eq(_G.rfsuite.session.blackbox, current, "closed visit cannot publish stale record")
  end)

  scenario(spec, "mixed read ownership", function(eq)
    local h = newPage(spec, true, true)
    local first = h.queue.entries[1]; reply(h, first, initial)
    h.state.link.id = "board-a"; h.state.values.mcuId = "board-a"; _G.rfsuite.session.mcu_id = "board-a"
    local second = h.queue.entries[2]; reply(h, second, changed)
    eq(h.page.canSave(), false, "late ID cannot renew earlier unidentified reply")
    eq(#h.accepted, 0, "mixed sequence has no accepted record")
    eq(_G.rfsuite.session.blackbox, nil, "mixed sequence publishes no partial record")
    local start = #h.queue.entries + 1
    h.page.wakeup(h.ctx) -- the read begins again by itself
    eq(drain(h, start, changed), text(spec.reads), "fresh identified chain")
    eq(h.page.canSave() and complete(h, changed), true, "fresh chain can save")
  end)

  for _, cmd in ipairs(spec.reads) do
    scenario(spec, "partial " .. cmd, function(eq)
      local h = prepare(spec); local before = _G.rfsuite.session.blackbox; h.page.onReload(h.ctx)
      local partial = {}; for k, v in pairs(changed) do partial[k] = v end
      partial[cmd] = { table.unpack(changed[cmd], 1, cmd == 101 and 1 or #changed[cmd]-1) }
      drain(h, #spec.reads + 1, partial)
      eq(h.page.canSave(), false, "incomplete chain cannot save")
      eq(_G.rfsuite.session.blackbox, before, "partial record does not replace accepted cache")
      eq(#h.accepted, 1, "partial record cannot renew read provenance")
      local first = #h.queue.entries + 1; h.page.onReload(h.ctx)
      eq(drain(h, first, changed), text(spec.reads), "retry completes every required step")
      eq(h.page.canSave() and complete(h, changed), true, "retry makes complete record ready")
    end)
  end

  scenario(spec, "terminal failure repaint", function(eq)
    local h = prepare(spec); local before = _G.rfsuite.session.blackbox; h.page.onReload(h.ctx)
    local msg = h.queue.entries[#spec.reads+1]
    local requests = 0
    h.ui.runtime.requestRebuild = function() requests = requests + 1; if requests == 1 then error("CPU limit", 0) end end
    eq(stopped(function() msg.processReply(msg, {}) end), true, "failure repaint interrupted")
    eq(h.page.canSave(), false, "failed read unsaveable while repaint owed")
    msg.processReply(msg, {})
    eq(requests, 2, "failure callback retries repaint")
    eq(h.ui.runtime.readFailed and not h.ui.runtime.readPending, true, "terminal failure settled")
    eq(_G.rfsuite.session.blackbox, before, "failed record leaves complete cache unchanged")
  end)

  for _, boundary in ipairs({ "before", "after" }) do
    scenario(spec, "initial admission " .. boundary, function(eq)
      local h = newPage(spec, false); h.queue.stop, h.queue.stopCommand = boundary, spec.reads[1]
      eq(stopped(function() h.page.wakeup(h.ctx) end), true, "initial add interrupted")
      eq(h.page.canSave(), false, "interrupted read cannot save")
      h.page.wakeup(h.ctx)
      eq(drain(h, 1, changed), text(spec.reads), "only admitted sequence sent")
      eq(h.page.canSave() and complete(h, changed), true, "initial read recovered")
    end)
    for index = 2, #spec.reads do
      scenario(spec, "next step admission " .. index .. " " .. boundary, function(eq)
        local h = newPage(spec)
        for i = 1, index - 2 do reply(h, h.queue.entries[i], changed) end
        h.queue.stop, h.queue.stopCommand = boundary, spec.reads[index]
        eq(stopped(function() reply(h, h.queue.entries[index-1], changed) end), true, "next add interrupted")
        eq(h.page.canSave(), false, "incomplete chain not ready")
        eq(_G.rfsuite.session.blackbox, nil, "intermediate sequence does not publish cache")
        h.page.wakeup(h.ctx)
        eq(drain(h, index, changed), text({ table.unpack(spec.reads, index) }), "one current request per remaining step")
        eq(h.page.canSave() and complete(h, changed), true, "owed next step recovered")
      end)
    end
  end

  scenario(spec, "save and old completion", function(eq)
    local h = prepare(spec); local editor = h.editor(); edit(h)
    local payload = text(apis[80].buildWritePayload(h.ui.cfg))
    local expected = assert(apis[80].parse(initial[80]))
    if spec.name == "configuration" then expected.mode = 2 else expected.fields = expected.fields ~ 1 end
    eq(payload, text(apis[80].buildWritePayload(expected)), "only the edited field changed; raw unrelated bytes preserved")
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakePipeline(); local first = #spec.reads + 1
    local write = h.queue.entries[first]; eq(text(write.payload), payload, "exact raw payload including unowned fields")
    local before = text(apis[80].buildWritePayload(h.ui.cfg))
    local alternate = spec.name == "configuration" and (editor.value == 1 and 2 or 1) or not editor.value
    editor.set(alternate)
    eq(text(apis[80].buildWritePayload(h.ui.cfg)), before, "retained editor cannot change captured payload")
    local at = first
    for i, cmd in ipairs(spec.writes) do
      local entry = assert(h.queue.entries[at]); eq(entry.command, cmd, "original Save step " .. i)
      if cmd ~= 250 then entry.processReply(entry, {}); h.wakePipeline(); at = at + 1 end
      if cmd == 81 then
        -- Read back: a flight controller that logs confirms the write and keeps what it has.
        local kept = assert(h.queue.entries[at]); eq(kept.command, 80, "the configuration is read back before the next step")
        kept.processReply(kept, { 1, table.unpack(entry.payload) }); h.wakePipeline(); at = at + 1
      end
    end
    local commit = h.queue.entries[at]
    local repaint = 0
    h.ui.runtime.requestRebuild = function() repaint = repaint + 1; if repaint == 1 then error("CPU limit", 0) end end
    eq(stopped(function() commit.processReply(commit, {}) end), true, "onDone interrupted")
    local back = at + 1
    h.page.wakeup(h.ctx)
    eq(#h.queue.entries, back - 1, "nothing is read before the stopped callback has come through")
    h.wakePipeline()
    eq(h.pipeline.getProgress().status, "done", "original stored result survives")
    h.page.wakeup(h.ctx)
    eq(drain(h, back, changed), text(spec.reads), "complete read-back")
    h.wakeup()
    eq(#h.queue.entries, back+#spec.reads-1, "resumed callback cannot duplicate read-back")
    eq(h.page.canSave() and complete(h, changed), true, "read-back record ready")
    eq(h.ui.dirty, false, "stored result cleared edits")
  end)

  scenario(spec, "armed and loader refusal", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.state.lastArmed = true; editor.set(editor.value)
    eq(h.ui.dirty, false, "retained armed editor cannot edit")
    h.state.lastArmed = false
    h.page.onClose(); h.refuse("lib/settings_core/record_reader.lua")
    eq(pcall(h.page.wakeup, h.ctx), true, "unavailable module on reopen is controlled")
    eq(pcall(h.page.build, h.ctx), true, "build is controlled while unavailable")
    eq(h.page.canSave(), false, "unavailable record cannot save")
    h.refuse(nil); h.page.wakeup(h.ctx)
    eq(drain(h, #spec.reads+1, changed), text(spec.reads), "recovered module reads full record")
    eq(h.page.canSave() and complete(h, changed), true, "recovered page ready")
  end)
end

-- Debug Mode: the flight controller is sent a number, so each name has to stand at the firmware's number for it. The firmware's list
-- (debugType_e in its src/main/build/debug.h), from 0 on. New ones come at its end, and it reports how many it has: 82 in Rotorflight 4.6.
do
  local MODES = {}
  for name in string.gmatch([[
    NONE CYCLETIME BATTERY GYRO_FILTERED ACCELEROMETER PIDLOOP GYRO_SCALED RC_COMMAND RC_SETPOINT ESC_SENSOR SCHEDULER STACK
    ESC_SENSOR_DATA ESC_SENSOR_FRAME ALTITUDE DYN_NOTCH DYN_NOTCH_TIME DYN_NOTCH_FREQ RX_FRSKY_SPI RX_SFHSS_SPI GYRO_RAW
    DUAL_GYRO_RAW DUAL_GYRO_DIFF MAX7456_SIGNAL MAX7456_SPICLOCK SBUS FPORT RANGEFINDER RANGEFINDER_QUALITY LIDAR_TF
    ADC_INTERNAL GOVERNOR SDIO CURRENT_SENSOR USB SMARTAUDIO RTH ITERM_RELAX ACRO_TRAINER SETPOINT RX_SIGNAL_LOSS RC_RAW
    RC_DATA DYN_LPF RX_SPEKTRUM_SPI DSHOT_RPM_TELEMETRY RPM_FILTER RPM_SOURCE TTA AIRBORNE DUAL_GYRO_SCALED DSHOT_RPM_ERRORS
    CRSF_LINK_STATISTICS_UPLINK CRSF_LINK_STATISTICS_PWR CRSF_LINK_STATISTICS_DOWN BARO GPS_RESCUE_THROTTLE_PID FREQ_SENSOR
    FEEDFORWARD_LIMIT FEEDFORWARD BLACKBOX_OUTPUT GYRO_SAMPLE RX_TIMING D_LPF VTX_TRAMP GHST SCHEDULER_DETERMINISM
    TIMING_ACCURACY RX_EXPRESSLRS_SPI RX_EXPRESSLRS_PHASELOCK RX_STATE_TIME PITCH_PRECOMP YAW_PRECOMP RESCUE RESCUE_ALTHOLD
    CROSS_COUPLING ERROR_DECAY HS_OFFSET HS_BLEED GOV_MOTOR POLAR_RATE GYRO_CALIBRATION FBUS
  ]], "%S+") do MODES[#MODES + 1] = name end
  local function open(count, mode)
    local h, records = newPage(specs[1]), {}
    for cmd, bytes in pairs(initial) do records[cmd] = bytes end
    records[59] = { count, 8, mode, 2 }
    drain(h, 1, records)
    return h
  end
  -- What the MSP_SET_DEBUG_CONFIG that a Save queues carries.
  local function saved(h)
    local at = #h.queue.entries + 1
    assert(h.page.onSave(h.ctx) == true, "save did not start")
    for _ = 1, 20 do
      h.wakePipeline()
      local msg = h.queue.entries[at]
      if msg then
        at = at + 1
        if msg.command == 60 then return text(msg.payload) end
        msg.processReply(msg, msg.command == 80 and { 1, table.unpack(h.queue.entries[at - 2].payload) } or {})
      end
    end
  end
  for _, count in ipairs({ 82, 83 }) do
    scenario(specs[1], "debug modes of " .. count, function(eq)
      local row = open(count, 0).debugMode()
      eq(#row.options, count, "one entry for each mode the flight controller has")
      for place, option in ipairs(row.options) do
        eq(option.label, MODES[place], "name of " .. place - 1)
        eq(option.value, place - 1, "number at " .. place - 1)
      end
    end)
  end
  scenario(specs[1], "a chosen debug mode", function(eq)
    local h = open(82, 0)
    local row = h.debugMode()
    for _, option in ipairs(row.options) do
      if option.label == "RPM_FILTER" then row.set(option.value); break end
    end
    eq(saved(h), "46,2", "RPM_FILTER is queued as the firmware's number")
  end)
  -- Newer firmware than this list: a mode without a name here, and one past the count itself.
  for _, case in ipairs({ { 90, 85 }, { 82, 200 } }) do
    scenario(specs[1], "unnamed debug mode " .. case[2], function(eq)
      local h = open(case[1], case[2])
      local row = h.debugMode()
      eq(row.current, case[2], "the row holds the number as read")
      eq(#row.options, case[1], "offers what the flight controller has")
      if case[1] > case[2] then eq(row.options[case[2] + 1].label, "Custom " .. case[2], "shown by its number") end
      edit(h)
      eq(saved(h), case[2] .. ",2", "a save of another setting queues it as read")
    end)
  end
end

local function execute(fn, at)
  local steps = 0
  local ok, err = pcall(function()
    debug.sethook(function()
      steps = steps + 1
      if steps == at then debug.sethook(); error("CPU limit", 0) end
    end, "", 1)
    fn(); debug.sethook()
  end)
  debug.sethook()
  return ok, err, steps
end
-- Exercise the real Queue.add and its sendIf path on an in-memory wire. A
-- warm control releases the cache before the next request, so every required
-- command is actually sent and an abandoned admission cannot hide as a cache hit.
local function realQueue(h)
  local sent, due, records, lastSent, queue = {}, nil, initial, nil, nil
  local common = {
    sendRequest = function(command)
      assert(records[command], "unexpected wire command")
      sent[#sent + 1] = command; due = command; lastSent = queue.currentMessage; return true
    end,
    pollReply = function()
      if due then local cmd = due; due = nil; return cmd, records[cmd], false end
    end,
    txPending = function() return false end, processTxQ = function() end
  }
  local Queue = assert(loadfile(source .. "tasks/msp/queue.lua"))()
  queue = Queue.new(common, {
    isSimulator = false, commandInterval = 0, interMessageDelay = 0,
    linkNow = function() return h.state.link end,
    linkFor = function(message) message.__pageVisit = h.state.pageVisit; return h.state.link end,
    notePageRead = function(message, id) message.__pageReadId = id end,
    meantFor = function(link) return link == h.state.link end
  })
  h.state.queue = queue
  local now = 0
  local function drainQueue()
    for _ = 1, 50 do
      now = now + 0.1; queue:processQueue(now)
      if queue:isProcessed() then return true end
    end
    return false
  end
  local Cache = assert(loadfile(source .. "tasks/msp/cache.lua"))()
  Cache.clear()
  h.page.onReload(h.ctx)
  assert(drainQueue() and text(sent) == text(h.spec.reads) and h.page.canSave() and complete(h, initial), "control: actual queue read")
  Cache.clear(); sent = {}; records = changed
  return { drain = drainQueue, sent = function() return text(sent) end, last = function() return lastSent end,
    queued = function()
      local count = 0
      for i = queue.queue.first, queue.queue.last do if queue.queue.data[i] then count = count + 1 end end
      return count
    end }
end
local function requestRead(h)
  return function() h.page.onReload(h.ctx) end
end
for _, spec in ipairs(specs) do
  local control = prepare(spec); local q = realQueue(control); local request = requestRead(control)
  local ok, _, count = execute(function() request(false) end)
  equal(ok and q.drain() and q.sent() == text(spec.reads) and control.page.canSave() and complete(control, changed), true,
    spec.name .. " actual queue admission positive control")
  local stops, orphanCases, badSends, replayFailed = 0, 0, 0, 0
  for at = 1, count do
    local h = prepare(spec); local queue = realQueue(h); local read = requestRead(h)
    local admitted, err = execute(function() read(false) end, at)
    if not admitted then
      if err == "CPU limit" then
        stops = stops + 1
        -- Before publishing the request the previous completed read remains
        -- valid. After publication only wakeup may resume the owed admission.
        if not h.ui.runtime.readPending and h.page.canSave() then read(false) end
        h.page.wakeup(h.ctx)
        if queue.queued() > 1 then orphanCases = orphanCases + 1 end
        if not queue.drain() or queue.sent() ~= text(spec.reads) then badSends = badSends + 1 end
        if not h.page.canSave() or not complete(h, changed) or h.accepted[#h.accepted] ~= queue.last() then replayFailed = replayFailed + 1 end
      else replayFailed = replayFailed + 1 end
    end
  end
  equal(stops, count, spec.name .. " every actual queue admission instruction stopped")
  equal(orphanCases > 0, true, spec.name .. " control: submitted but unpublished attempts held")
  equal(badSends, 0, spec.name .. " stopped admission sends only the one current sequence")
  equal(replayFailed, 0, spec.name .. " stopped admission fully recovers")
  print(spec.name .. " actual queue admission: " .. stops .. " stops, " .. orphanCases .. " orphan attempts withheld")
end

-- Stop each instruction of each actual page callback, including dispatch of the
-- next required message. Every interruption either replays the current callback
-- or leaves the next request owed; a partial record never enables Save.
for _, spec in ipairs(specs) do
  local function untilStep(index)
    local h = newPage(spec)
    for i = 1, index-1 do reply(h, h.queue.entries[i], changed) end
    return h, assert(h.queue.entries[index])
  end
  for index, command in ipairs(spec.reads) do
    local control, msg = untilStep(index)
    local ok, _, count = execute(function() reply(control, msg, changed) end)
    drain(control, index+1, changed)
    equal(ok and control.page.canSave() and complete(control, changed), true, spec.name .. " " .. command .. " callback positive control")
    local stops, unsafe, replayFailed = 0, 0, 0
    for at = 1, count do
      local h, entry = untilStep(index)
      local delivered, err = execute(function() reply(h, entry, changed) end, at)
      if not delivered then
        if err == "CPU limit" then
          stops = stops + 1
          if h.page.canSave() and not (complete(h, changed) and #h.accepted > 0) then unsafe = unsafe + 1 end
          local replayed = pcall(reply, h, entry, changed)
          h.page.wakeup(h.ctx)
          drain(h, index + 1, changed)
          if not replayed or not h.page.canSave() or not complete(h, changed) then replayFailed = replayFailed + 1 end
        else replayFailed = replayFailed + 1 end
      end
    end
    equal(stops, count, spec.name .. " " .. command .. " every callback instruction stopped")
    equal(unsafe, 0, spec.name .. " " .. command .. " no partial record permitted Save")
    equal(replayFailed, 0, spec.name .. " " .. command .. " stopped step completed on replay")
    print(spec.name .. " " .. command .. " callback stop sweep: " .. stops .. " stops")
  end
end
print("Blackbox record ownership: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
