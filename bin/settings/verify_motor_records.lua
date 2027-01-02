-- Drive the actual Motor pages, accepted-read sequence and queue admission.
-- The hosted board identity suite separately tests the physical-wire boundary.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local source = "src/rfsuite/"
local specs = {
  { name = "throttle", reads = {131}, field = "motor_pwm_protocol", value = 3 },
  { name = "rpm", reads = {131, 36}, field = "enabledFeatures", value = 0x99345678 }
}
local apis = {}
apis[131] = assert(loadfile(source .. "tasks/msp/api/motor_config.lua"))()
apis[36] = assert(loadfile(source .. "tasks/msp/api/feature_config.lua"))()
local initial = {
  [131] = {45, 4, 208, 7, 232, 3, 1, 14, 1, 6, 244, 1, 0, 12, 14, 16, 18, 19, 20, 21, 22, 21, 0, 120, 0, 9, 0, 92, 0},
  [36] = {0x78, 0x56, 0x34, 0x89}
}
local changed = { [131] = {table.unpack(initial[131])}, [36] = {table.unpack(initial[36])} }
changed[131][5], changed[131][15], changed[36][1] = 207, 32, 113
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then failures = failures + 1; print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual)) end
end
local function bytes(t) return table.concat(t, ",") end

local function newPage(spec, noRead, noId)
  local id = not noId and "A" or nil
  _G.rfsuite = { palette = {}, session = { signature = "same", mcu_id = id, apiVersion = "12.0.10" }, paths = {core = "/SCRIPTS/RFSUITE/core"} }
  local state = { lastArmed = false, lastConnected = true, link = {id = id, up = true, cleaned = true}, values = {mcuId = id} }
  state.pageVisit = {link = state.link}
  local queue = {entries = {}}
  function queue:add(entry)
    entry.__queuedOn, entry.__for, entry.__pageVisit = state.link, state.pageVisit.link, state.pageVisit
    self.entries[#self.entries + 1] = entry
  end
  function queue:clear() end
  state.queue = queue
  function getTime() return 0 end
  local editor, accepted = nil, {}
  local controls = { STATIC_SECTION_H = 50, appendStaticSectionHeader = function() end,
    appendComboSelect = function(_, _, _, _, _, _, current, setter) editor = editor or {set = setter, value = current == 3 and 6 or 3}; return 40 end,
    appendRadioSwitch = function(_, _, _, _, _, get, setter) editor = editor or {set = setter, value = not get()}; return 40 end,
    appendNumberField = function() return 40 end }
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = {isArmed = function() return state.lastArmed end, isUncertain = function() return false end},
    ["lib/log.lua"] = false, ["ui/controls.lua"] = controls, ["ui/loading_overlay.lua"] = { append = function() end }
  }
  local pipeline, refused
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == refused or stubs[relative] == false then return nil end
    if relative == "tasks/msp/save_pipeline.lua" and pipeline then return function() return pipeline end end
    if stubs[relative] then return function() return stubs[relative] end end
    return assert(loadfile(source .. relative))
  end
  pipeline = assert(loadfile(source .. "tasks/msp/save_pipeline.lua"))()
  assert(loadfile(source .. "lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/setup/esc_motors/" .. spec.name .. "/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui)
  local ctx = {children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end}
  local h = {page = page, ui = ui, state = state, queue = queue, accepted = accepted, ctx = ctx, spec = spec, pipeline = pipeline,
    refuse = function(module) refused = module end, key = "setup_esc_motors_" .. spec.name}
  function h.editor() editor = nil; page.build(ctx); return assert(editor) end
  function h.wakeup() page.wakeup(ctx) end
  if not noRead then h.wakeup() end
  return h
end

local function reply(h, message, records)
  message.__pageReadId = h.state.values.mcuId
  message.processReply(message, assert(records[message.command]))
end
local function drain(h, first, records)
  local sent = {}
  for i = first, first + 20 do
    local msg = h.queue.entries[i]
    if not msg then return bytes(sent) end
    if records[msg.command] then
      if not msg.sendIf or msg.sendIf(msg) then sent[#sent + 1] = msg.command; reply(h, msg, records)
      else msg.errorHandler(msg, "withheld") end
    end
  end
  error("unbounded read chain")
end
local function complete(h, records)
  local cached = _G.rfsuite.session[h.key]
  if not cached then return false end
  local expected = apis[131].parse(records[131])
  for key, value in pairs(expected) do if cached[key] ~= value then return false end end
  return h.ui.config.mincommand == expected.mincommand
    and (h.spec.name ~= "rpm" or h.ui.config.enabledFeatures == apis[36].parse(records[36]).enabledFeatures)
end
local function prepare(spec)
  local h = newPage(spec)
  assert(drain(h, 1, initial) == bytes(spec.reads) and h.page.canSave() and complete(h, initial), "complete read positive control")
  return h
end
local function scenario(spec, name, test)
  local function eq(a, b, label) equal(a, b, spec.name .. " " .. name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

for _, spec in ipairs(specs) do
  scenario(spec, "retired editor", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.page.onReload(h.ctx)
    editor.set(editor.value)
    eq(h.ui.dirty, false, "held read rejects old editor")
    eq(drain(h, #spec.reads + 1, changed), bytes(spec.reads), "full retry")
    editor.set(editor.value)
    eq(h.ui.dirty, false, "new record rejects previous editor")
    local current = h.editor(); current.set(current.value)
    eq(h.ui.dirty, true, "current editor changes record")
    h.page.onClose(); h.wakeup(); local first = #spec.reads * 2 + 1
    eq(drain(h, first, initial), bytes(spec.reads), "reopen full read")
    editor.set(editor.value)
    eq(h.ui.dirty, false, "closed visit editor rejects replacement record")
    local fresh = h.editor(); h.state.lastArmed = true; fresh.set(fresh.value)
    eq(h.ui.dirty, false, "armed editor refuses edit")
  end)
  scenario(spec, "retained callback", function(eq)
    local h = prepare(spec); local old = h.queue.entries[1]; h.page.onReload(h.ctx)
    local before = #h.queue.entries; local cache = _G.rfsuite.session[h.key]
    reply(h, old, changed); old.errorHandler(old, "cleared")
    eq(#h.queue.entries, before, "retired callback adds nothing")
    eq(_G.rfsuite.session[h.key], cache, "retired callback publishes nothing")
    eq(h.page.canSave(), false, "held current read still refuses save")
    eq(drain(h, before, changed), bytes(spec.reads), "current read survives")
    eq(complete(h, changed), true, "updated full record")
  end)
  scenario(spec, "save visit ownership", function(eq)
    local h = prepare(spec); local editor = h.editor(); editor.set(editor.value)
    eq(h.page.onSave(h.ctx), true, "actual pipeline accepts Save")
    local shared = _G.rfsuite.tasks.savePipeline
    local desc = assert(shared.run).desc
    local before = h.ui.config[spec.field]
    local rawMotor = apis[131].parse(initial[131])
    if spec.name == "throttle" then rawMotor.motor_pwm_protocol = spec.value end
    eq(bytes(desc.steps[1].payload), bytes(apis[131].buildWritePayload(rawMotor)), "exact full motor payload")
    if spec.name == "rpm" then
      eq(bytes(desc.steps[2].payload), bytes(apis[36].buildWritePayload({enabledFeatures = spec.value})), "exact feature payload")
    end
    local alternate = spec.name == "throttle" and 6 or false
    editor.set(alternate)
    eq(h.ui.config[spec.field], before, "retained editor cannot modify the captured save")
    h.page.onClose(); local queued = #h.queue.entries; h.wakeup(); h.page.build(h.ctx)
    eq(#h.queue.entries, queued, "reopened page cannot read under its own active save")
    -- Retire the synthetic pending run to deliver saved/failed callbacks to a
    -- replacement visit. The hosted fixture exercises real EEPROM/reboot.
    h.pipeline.reset()
    h.wakeup()
    eq(drain(h, queued+1, changed), bytes(spec.reads), "replacement read starts when save slot free")
    local fresh = h.editor(); fresh.set(fresh.value)
    eq(h.ui.dirty, true, "new visit dirty")
    desc.onSaved()
    eq(h.ui.dirty, true, "old saved callback cannot clear new edits")
    local first = #h.queue.entries+1; h.page.onReload(h.ctx); drain(h, first, initial)
    desc.onDone({status = "failed", saved = false})
    eq(h.ui.dirty, false, "old failed callback cannot dirty new visit")
  end)
  scenario(spec, "cache retired independently", function(eq)
    local h = prepare(spec); local editor = h.editor()
    _G.rfsuite.session[h.key] = nil
    eq(h.page.canSave(), false, "retired accepted cache immediately refuses Save")
    editor.set(editor.value)
    eq(h.ui.dirty, false, "retired cache refuses old editor")
    h.wakeup()
    eq(drain(h, #spec.reads+1, changed), bytes(spec.reads), "wake reads full replacement record")
    eq(h.page.canSave() and complete(h, changed), true, "new record ready")
  end)
  for _, cmd in ipairs(spec.reads) do
    scenario(spec, "short " .. cmd, function(eq)
      local h = prepare(spec); local cached = _G.rfsuite.session[h.key]; h.page.onReload(h.ctx)
      local partial = {}; for k, v in pairs(changed) do partial[k] = v end
      partial[cmd] = {table.unpack(changed[cmd], 1, #changed[cmd]-1)}
      drain(h, #spec.reads + 1, partial)
      eq(h.page.canSave(), false, "short reply cannot save")
      eq(_G.rfsuite.session[h.key], cached, "short reply preserves complete cache")
      eq(#h.accepted, 1, "short reply cannot renew provenance")
    end)
  end
  if #spec.reads == 2 then
    scenario(spec, "mixed identity", function(eq)
      local h = newPage(spec, false, true); reply(h, h.queue.entries[1], initial)
      h.state.link.id = "A"; h.state.values.mcuId = "A"; _G.rfsuite.session.mcu_id = "A"
      reply(h, h.queue.entries[2], changed)
      eq(h.page.canSave(), false, "UID cannot retroactively identify motor record")
      eq(_G.rfsuite.session[h.key], nil, "mixed sequence has no cache")
      eq(#h.accepted, 0, "mixed sequence has no accepted record")
      local from = #h.queue.entries+1; h.wakeup(); drain(h, from, changed)
      eq(h.page.canSave() and complete(h, changed), true, "the read that begins again by itself restores readiness")
    end)
  end
  scenario(spec, "same board new physical link", function(eq)
    local h = newPage(spec)
    local first = h.queue.entries[1]
    h.state.link = {id = "A", up = true, cleaned = true}
    reply(h, first, initial)
    eq(h.page.canSave(), false, "older reply cannot be accepted on new link")
    eq(#h.accepted, 0, "retired physical link cannot renew provenance")
    eq(_G.rfsuite.session[h.key], nil, "retired physical link cannot publish cache")
  end)
end

local function stopAt(fn, at)
  local steps = 0
  local ok, err = pcall(function()
    debug.sethook(function() steps = steps + 1; if steps == at then debug.sethook(); error("CPU limit", 0) end end, "", 1)
    fn(); debug.sethook()
  end)
  debug.sethook()
  return ok, err, steps
end

-- Exercise real Queue.add as well as replayed callbacks. After a stop inside
-- admission, any orphan already queued must lack send permission.
local function realQueue(h)
  local sent, due, records, lastSent, queue = {}, nil, initial, nil, nil
  local common = {
    sendRequest = function(command)
      assert(records[command], "unexpected wire command " .. tostring(command))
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
    linkFor = function(message) message.__pageVisit = h.state.pageVisit; return h.state.pageVisit.link end,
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
  assert(drainQueue() and bytes(sent) == bytes(h.spec.reads) and h.page.canSave() and complete(h, initial), "actual queue read control")
  Cache.clear(); sent = {}; records = changed
  return { drain = drainQueue, sent = function() return bytes(sent) end, last = function() return lastSent end,
    queued = function()
      local count = 0
      for i = queue.queue.first, queue.queue.last do if queue.queue.data[i] then count = count + 1 end end
      return count
    end }
end

for _, spec in ipairs(specs) do
  local control = prepare(spec); local queue = realQueue(control)
  local ok, _, count = stopAt(function() control.page.onReload(control.ctx) end)
  equal(ok and queue.drain() and queue.sent() == bytes(spec.reads) and control.page.canSave() and complete(control, changed), true,
    spec.name .. " actual queue admission positive control")
  local stops, orphanCases, badSends, replayFailed = 0, 0, 0, 0
  for at = 1, count do
    local h = prepare(spec); local q = realQueue(h)
    local admitted, err = stopAt(function() h.page.onReload(h.ctx) end, at)
    if not admitted and err == "CPU limit" then
      stops = stops + 1
      if not h.ui.runtime.readPending and h.page.canSave() then h.page.onReload(h.ctx) end
      h.wakeup()
      if q.queued() > 1 then orphanCases = orphanCases + 1 end
      if not q.drain() or q.sent() ~= bytes(spec.reads) then badSends = badSends + 1 end
      if not h.page.canSave() or not complete(h, changed) or h.accepted[#h.accepted] ~= q.last() then replayFailed = replayFailed + 1 end
    elseif not admitted then replayFailed = replayFailed + 1 end
  end
  equal(stops, count, spec.name .. " every real queue admission instruction stopped")
  equal(orphanCases > 0, true, spec.name .. " control: submitted but unpublished attempts held")
  equal(badSends, 0, spec.name .. " stopped admission sends only the one current sequence")
  equal(replayFailed, 0, spec.name .. " stopped admission fully recovers")
  print(spec.name .. " real queue admission: " .. stops .. " stops, " .. orphanCases .. " orphan attempts withheld")
end

-- Every instruction in the page callback is stopped and then replayed by the
-- queue (or the next owed message is taken by wakeup). A partial sequence must
-- never become writable. The real queue admission guard is also tested below.
for _, spec in ipairs(specs) do
  for index, command in ipairs(spec.reads) do
    local function beforeStep()
      local h = newPage(spec)
      for i = 1, index - 1 do reply(h, h.queue.entries[i], changed) end
      return h, assert(h.queue.entries[index])
    end
    local control, msg = beforeStep()
    local ok, _, count = stopAt(function() reply(control, msg, changed) end)
    drain(control, index+1, changed)
    equal(ok and control.page.canSave() and complete(control, changed), true, spec.name .. " callback positive " .. command)
    local unsafe, broken, stops = 0, 0, 0
    for at = 1, count do
      local h, message = beforeStep()
      local done, err = stopAt(function() reply(h, message, changed) end, at)
      if not done and err == "CPU limit" then
        stops = stops + 1
        if h.page.canSave() and not complete(h, changed) then unsafe = unsafe+1 end
        reply(h, message, changed); h.wakeup(); drain(h, index+1, changed)
        if not h.page.canSave() or not complete(h, changed) or #h.accepted == 0 then broken = broken+1 end
      elseif not done then broken = broken+1 end
    end
    equal(stops, count, spec.name .. " every callback instruction stopped " .. command)
    equal(unsafe, 0, spec.name .. " no partial writable records " .. command)
    equal(broken, 0, spec.name .. " callback replay recovers " .. command)
    print(spec.name .. " " .. command .. " callback stops " .. stops)
  end
end

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
