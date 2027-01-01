-- Drive the actual Failsafe page and save pipeline through recorded MSP
-- replies and interrupted page admission. The hosted wire suite separately
-- checks the same page's real controller identity and indexed writes.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local source = "src/rfsuite/"
local initial = { 0, 220, 5, 1, 200, 5, 2, 164, 6 }
local updated = { 2, 108, 7, 1, 201, 5, 0, 222, 5 }
local function newPage(start)
  _G.rfsuite = { palette = {}, session = { signature = "board-a", mcu_id = "board-a" },
    paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local ticks = 0
  function getTime() return ticks end
  local state = { lastArmed = false, lastConnected = true, values = { mcuId = "board-a" },
    link = { id = "board-a", up = true, cleaned = true } }
  state.pageVisit = { link = state.link }
  local queue = { entries = {} }
  function queue:add(entry)
    if self.stop == "before" then self.stop = nil; error("CPU limit", 0) end
    entry.__for = state.link
    entry.__pageVisit = state.pageVisit
    entry.__pageReadId = state.values.mcuId
    self.entries[#self.entries + 1] = entry
    if self.stop == "after" then self.stop = nil; error("CPU limit", 0) end
  end
  function queue:clear() end
  state.queue = queue
  local accepted = {}
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = { isArmed = function() return state.lastArmed end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["ui/controls.lua"] = {},
    ["ui/loading_overlay.lua"] = { append = function() end }, ["ui/confirm_dialog.lua"] = {}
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
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/setup/controls/failsafe/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui, "Failsafe UI missing")
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end, reportSave = function() end }
  local h = { page = page, ui = ui, queue = queue, state = state, pipeline = pipeline, accepted = accepted, ctx = ctx,
    refuse = function(module)
      refused = module
      -- Held already, it would not be asked for.
      if module then _G.rfsuite.clearModule(module) end
    end,
    wakePipeline = function() ticks = ticks + 1; pipeline.wakeup() end }
  function h.wakeup() h.wakePipeline(); page.wakeup(ctx) end
  function h.editors()
    ctx.children = {}; page.build(ctx)
    local choice, number
    for _, node in ipairs(ctx.children) do
      if node.type == "choice" and not choice then choice = node end
      if node.type == "numberEdit" and not number then number = node end
    end
    return assert(choice, "mode control missing"), assert(number, "value control missing")
  end
  if start ~= false then page.wakeup(ctx) end
  return h
end

-- The real queue checks sendIf before sending and gives a withheld request's
-- error handler a turn. Record that distinction even for a request left there
-- by an instruction stop immediately after enqueue.
local function deliver(h, first, reply)
  local sent = 0
  for i = first, #h.queue.entries do
    local msg = h.queue.entries[i]
    if msg.command == 77 then
      if not msg.sendIf or msg.sendIf(msg) then
        sent = sent + 1
        msg.processReply(msg, reply)
      else
        msg.errorHandler(msg, "withheld")
      end
    end
  end
  return sent
end
local function readBytes(record)
  local bytes = {}
  for _, ch in ipairs(record or {}) do
    bytes[#bytes + 1] = ch.mode
    bytes[#bytes + 1] = ch.value % 256
    bytes[#bytes + 1] = math.floor(ch.value / 256)
  end
  return table.concat(bytes, ",")
end
local function complete(h, bytes)
  local session = _G.rfsuite.session
  local expected = table.concat(bytes, ",")
  return #h.ui.channels == #bytes / 3
    and readBytes(h.ui.channels) == expected and readBytes(session.setup_controls_failsafe) == expected
end
local function prepare()
  local h = newPage()
  assert(deliver(h, 1, initial) == 1 and h.page.canSave(), "control: initial complete record")
  return h
end
local function scenario(name, test)
  local function eq(a, b, label) equal(a, b, name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end
local function stop(fn)
  local ok, err = pcall(fn)
  return not ok and err == "CPU limit"
end

for _, boundary in ipairs({ "before", "after" }) do
  scenario("initial admission " .. boundary, function(eq)
    local h = newPage(false); h.queue.stop = boundary
    eq(stop(function() h.page.wakeup(h.ctx) end), true, "admission was interrupted")
    eq(h.page.canSave(), false, "stopped initial read cannot save")
    h.page.wakeup(h.ctx)
    eq(deliver(h, 1, updated), 1, "exactly one admitted read")
    eq(h.page.canSave() and complete(h, updated), true, "next wakeup recovers the initial read")
  end)
  scenario("reload admission " .. boundary, function(eq)
    local h = prepare(); local old = h.editors(); h.queue.stop = boundary
    eq(stop(function() h.page.onReload(h.ctx) end), true, "admission was interrupted")
    old.set(3)
    eq(h.ui.dirty, false, "retired editor cannot change stopped read")
    eq(h.page.canSave(), false, "stopped reload cannot save")
    h.page.wakeup(h.ctx)
    eq(deliver(h, 2, updated), 1, "exactly one admitted reload")
    eq(h.page.canSave() and complete(h, updated), true, "next wakeup recovers complete reload")
  end)
  scenario("committed read-back admission " .. boundary, function(eq)
    local h = prepare(); local mode, number = h.editors(); mode.set(3); number.set(340)
    eq(h.page.onSave(h.ctx), true, "one edited slot save starts")
    h.wakePipeline()
    local write = assert(h.queue.entries[2]); eq(write.command, 78, "indexed MSP write")
    eq(table.concat(write.payload, ","), "0,2,164,6", "captured mode and value")
    write.processReply(write, {}); h.wakePipeline()
    local commit = assert(h.queue.entries[3]); eq(commit.command, 250, "EEPROM follows write")
    commit.processReply(commit, {})
    h.wakePipeline()
    h.queue.stop = boundary
    eq(stop(function() h.page.wakeup(h.ctx) end), true, "read-back interrupted at admission")
    h.wakeup(); h.wakeup()
    eq(h.pipeline.getProgress().status, "done", "stored outcome survives interruption")
    eq(deliver(h, 4, updated), 1, "exactly one admitted read-back")
    eq(h.page.canSave() and complete(h, updated), true, "current visit recovers stored read-back")
  end)
end

scenario("held read and retained editors", function(eq)
  local h = prepare(); local mode, number = h.editors()
  h.page.onReload(h.ctx)
  for _ = 1, 10 do h.page.wakeup(h.ctx) end
  eq(#h.queue.entries, 2, "held read does not enqueue another")
  mode.set(3); number.set(400)
  eq(h.ui.dirty, false, "retained controls cannot edit during held read")
  eq(h.page.canSave(), false, "held read cannot save")
  eq(deliver(h, 2, updated), 1, "real completion releases the held read")
  eq(h.page.canSave() and complete(h, updated), true, "complete updated record is editable")
  mode.set(1); number.set(400)
  eq(h.ui.dirty, false, "old retained controls cannot edit the current record")
  local current = h.editors(); current.set(1)
  eq(h.ui.dirty, true, "current control changes record as a positive control")
end)

scenario("mixed UID during current reply", function(eq)
  local h = prepare(); local before = _G.rfsuite.session.setup_controls_failsafe
  h.page.onReload(h.ctx); local msg = h.queue.entries[2]
  h.state.values.mcuId = "board-b"
  msg.processReply(msg, updated)
  eq(_G.rfsuite.session.setup_controls_failsafe, before, "mixed runtime/link UID cannot publish")
  eq(h.page.canSave(), false, "mixed UID cannot enable Save")
  eq(#h.accepted, 1, "mixed UID cannot renew provenance")
  h.state.values.mcuId = "board-a"
  h.page.wakeup(h.ctx); eq(deliver(h, 3, updated), 1, "the read begins again by itself and completes")
  eq(h.page.canSave(), true, "fresh matching read enables Save")
end)

for _, reply in ipairs({ updated, { 2, 108 } }) do
  scenario("terminal rebuild interruption " .. #reply, function(eq)
    local h = prepare(); h.page.onReload(h.ctx)
    local msg = h.queue.entries[2]
    local repaintRequests = 0
    h.ui.runtime.requestRebuild = function()
      repaintRequests = repaintRequests + 1
      if repaintRequests == 1 then error("CPU limit", 0) end
    end
    eq(stop(function() msg.processReply(msg, reply) end), true, "terminal callback rebuild interrupted")
    eq(h.page.canSave(), false, "terminal state remains unsaveable while repaint is owed")
    msg.processReply(msg, reply)
    eq(repaintRequests, 2, "replayed terminal callback requests the repaint again")
    eq(h.page.canSave(), #reply == #updated, "replayed terminal callback settles readiness")
    eq(h.ui.runtime.readPending == false, true, "replayed terminal callback leaves no held read")
    eq(h.ui.runtime.readFailed, #reply ~= #updated, "failed read presentation survives replay")
  end)
end

scenario("read-back behind a stopped onDone", function(eq)
  local h = prepare(); local mode = h.editors(); mode.set(3)
  eq(h.page.onSave(h.ctx), true, "save starts")
  h.wakePipeline(); local write = h.queue.entries[2]; write.processReply(write, {}); h.wakePipeline()
  local interrupted = false
  h.ui.runtime.requestRebuild = function() if not interrupted then interrupted = true; error("CPU limit", 0) end end
  local commit = h.queue.entries[3]
  eq(stop(function() commit.processReply(commit, {}) end), true, "onDone interrupted")
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 3, "nothing is read before the stopped callback has come through")
  h.wakePipeline()
  eq(h.pipeline.getProgress().status, "done", "pipeline settles")
  h.page.wakeup(h.ctx)
  eq(deliver(h, 4, updated), 1, "read-back")
  h.wakeup()
  eq(#h.queue.entries, 4, "and only one")
  eq(h.page.canSave() and complete(h, updated), true, "accepted post-save record remains ready")
end)

for _, module in ipairs({ "lib/settings_core/record_reader.lua" }) do
  scenario("loader refusal " .. module, function(eq)
    local h = prepare(); h.page.onClose(); h.refuse(module)
    eq(pcall(h.page.wakeup, h.ctx), true, "close/re-entry tolerates refused dependency")
    eq(pcall(h.page.build, h.ctx), true, "build tolerates refused dependency")
    eq(h.page.canSave(), false, "unavailable read cannot save")
    eq(#h.queue.entries, 1, "dependency must be available before reading")
    h.refuse(nil); h.page.wakeup(h.ctx)
    eq(deliver(h, 2, updated), 1, "read after dependency recovered")
    eq(h.page.canSave() and complete(h, updated), true, "complete fresh record recovered")
  end)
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
-- Exercise the actual Queue.add and its sendIf path. The in-memory transport
-- accepts a request and answers on the next poll; it never touches a radio.
local function realQueue(h)
  local sends, due, reply = 0, nil, initial
  local common = {
    sendRequest = function(command)
      assert(command == 77, "unexpected wire command")
      sends = sends + 1; due = command; return true
    end,
    pollReply = function()
      if due then local command = due; due = nil; return command, reply, false end
    end,
    txPending = function() return false end,
    processTxQ = function() end
  }
  local Queue = assert(loadfile(source .. "tasks/msp/queue.lua"))()
  local queue = Queue.new(common, {
    isSimulator = false, commandInterval = 0, interMessageDelay = 0,
    linkNow = function() return h.state.link end,
    linkFor = function(message) message.__pageVisit = h.state.pageVisit; return h.state.link end,
    notePageRead = function(message, id) message.__pageReadId = id end,
    meantFor = function(link) return link == h.state.link end
  })
  h.state.queue = queue
  local now = 0
  local function drain()
    for _ = 1, 20 do
      now = now + 0.1; queue:processQueue(now)
      if queue:isProcessed() then return true end
    end
    return false
  end
  -- A positive, warm read loads the queue's cache and other dependencies before
  -- the admission sweep, so a stopped module load is a separate concern.
  h.page.onReload(h.ctx)
  assert(drain() and sends == 1 and h.page.canSave() and complete(h, initial), "control: actual queue read")
  reply = updated
  return { drain = drain, sent = function() return sends - 1 end, queued = function()
    local count = 0
    for i = queue.queue.first, queue.queue.last do
      if queue.queue.data[i] then count = count + 1 end
    end
    return count
  end }
end
local function requestRead(h)
  return function() h.page.onReload(h.ctx) end
end
local admissionControl = prepare()
local queueControl = realQueue(admissionControl)
local request = requestRead(admissionControl)
local admitted, _, admissionSteps = execute(function() request(false) end)
equal(admitted and queueControl.drain() and queueControl.sent() == 1 and admissionControl.page.canSave()
  and complete(admissionControl, updated), true, "actual queue admission positive control")
local admissionStops, admissionFailures, disallowedSends, orphanCases = 0, 0, 0, 0
for at = 1, admissionSteps do
  local h = prepare()
  local q = realQueue(h)
  local read = requestRead(h)
  local admitted, err = execute(function() read(false) end, at)
  if not admitted then
    if err == "CPU limit" then
      admissionStops = admissionStops + 1
      -- Before the request was published, the previous complete record is
      -- still ready. A retry of that press is legitimate. Once requested,
      -- wakeup alone must recover admission; a held message is never re-added.
      if not h.ui.runtime.readPending and h.page.canSave() then read(false) end
      h.page.wakeup(h.ctx)
      local pending = h.ui.runtime.readPending
      local expected = type(pending) == "table" and pending.step.message
      if q.queued() > 1 then orphanCases = orphanCases + 1 end
      if not q.drain() or q.sent() ~= 1 then disallowedSends = disallowedSends + 1 end
      if not expected or h.accepted[#h.accepted] ~= expected or not h.page.canSave() or not complete(h, updated) then
        admissionFailures = admissionFailures + 1
      end
    else
      admissionFailures = admissionFailures + 1
    end
  end
end
equal(admissionStops, admissionSteps, "every actual queue admission instruction interrupted")
equal(orphanCases > 0, true, "control: stops after add leave abandoned queued attempts to withhold")
equal(disallowedSends, 0, "stopped admission sends only the one current request")
equal(admissionFailures, 0, "stopped admission recovers accepted record without a stranded read")
print("Failsafe actual queue admission stop sweep: " .. admissionStops .. " stops, " .. orphanCases .. " abandoned attempts withheld")

-- Every instruction of a complete read callback may be stopped; Saveability
-- implies the full channels, display, session and accepted read evidence.
local control = newPage()
local msg = control.queue.entries[1]
local ok, _, count = execute(function() msg.processReply(msg, updated) end)
equal(ok and control.page.canSave() and complete(control, updated), true, "read-stop positive control")
local stopped, unsafe, replayFailed = 0, 0, 0
for at = 1, count do
  local h = newPage(); local read = h.queue.entries[1]
  local delivered, err = execute(function() read.processReply(read, updated) end, at)
  if not delivered then
    if err == "CPU limit" then
      stopped = stopped + 1
      if h.page.canSave() and not (complete(h, updated) and h.accepted[#h.accepted] == read) then unsafe = unsafe + 1 end
      local replayed = pcall(read.processReply, read, updated)
      if not replayed or not h.page.canSave() or not complete(h, updated) then replayFailed = replayFailed + 1 end
    else
      replayFailed = replayFailed + 1
    end
  end
end
equal(stopped, count, "every read instruction interrupted")
equal(unsafe, 0, "no partial record permitted Save")
equal(replayFailed, 0, "all interrupted records complete on replay")
print("Failsafe read stop sweep: " .. stopped .. " stops")
print("Failsafe read ownership: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
