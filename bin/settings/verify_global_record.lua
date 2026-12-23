-- Drive the actual Advanced Filters page and save pipeline with recorded replies.
-- The hosted board-identity suite separately exercises its complete real wire path.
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
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end
local api = assert(loadfile(source .. "tasks/msp/api/filter_config.lua"))()
local initial = {2, 1, 123, 0, 2, 45, 1, 29, 1, 16, 1, 63, 1, 51, 1, 89, 0, 231, 0, 3, 83, 55, 0, 173, 1, 3, 41}
local changed = { table.unpack(initial) }
changed[3], changed[21], changed[27] = 155, 91, 52
local function bytes(record) return table.concat(api.buildWritePayload(record), ",") end
local function raw(buf) return table.concat(buf, ",") end

local function newPage(start)
  local id = "board-a"
  _G.rfsuite = { palette = {}, session = { mcu_id = id, apiVersion = "12.0.9" },
    paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local ticks = 0
  function getTime() return ticks end
  local state = { lastArmed = false, lastConnected = true, values = { mcuId = id }, link = { id = id, up = true, cleaned = true } }
  state.pageVisit = { link = state.link }
  local queue = { entries = {} }
  function queue:add(entry)
    entry.__queuedOn = state.link
    entry.__for = state.pageVisit.link
    entry.__pageVisit = state.pageVisit
    self.entries[#self.entries + 1] = entry
  end
  function queue:clear() end
  state.queue = queue
  local accepted = {}
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = { isArmed = function() return state.lastArmed end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["ui/controls.lua"] = {}, ["ui/loading_overlay.lua"] = { append = function() end }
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
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/flight_tuning/advanced/filters/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui)
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end, reportSave = function() end }
  local h = { page = page, ui = ui, queue = queue, state = state, pipeline = pipeline, accepted = accepted, ctx = ctx,
    refuse = function(module) refused = module end,
    wakePipeline = function() ticks = ticks + 1; pipeline.wakeup() end }
  function h.editors()
    ctx.children = {}; page.build(ctx)
    local nodes = {}
    for _, node in ipairs(ctx.children) do if node.type == "numberEdit" or node.type == "choice" then nodes[#nodes+1] = node end end
    return nodes
  end
  if start ~= false then page.wakeup(ctx) end
  return h
end

local function reply(h, message, buf)
  message.__pageReadId = h.state.values.mcuId
  message.processReply(message, buf)
end
local function complete(h, buf)
  local session = _G.rfsuite.session
  return type(session.filter_config) == "table" and session.filter_config == h.ui.runtime.record
    and bytes(session.filter_config) == raw(buf) and bytes(h.ui.config) == raw(buf)
end
local function prepare()
  local h = newPage()
  reply(h, assert(h.queue.entries[1]), initial)
  assert(h.page.canSave() and complete(h, initial), "control: initial record")
  return h
end
local function scenario(name, test)
  local function eq(a, b, label) equal(a, b, name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

scenario("edit ownership", function(eq)
  local h = prepare()
  local nodes = h.editors()
  eq(#nodes >= 16, true, "all editable fields drawn")
  h.page.onReload(h.ctx)
  for _, node in ipairs(nodes) do node.set(node.get() + 1) end
  eq(h.ui.dirty, false, "held read rejects old editors")
  eq(h.page.canSave(), false, "pending read cannot save")
  reply(h, h.queue.entries[2], changed)
  local good = bytes(h.ui.config)
  for _, node in ipairs(nodes) do node.set(node.get() + 1) end
  eq(bytes(h.ui.config), good, "superseded read rejects every old editor")
  eq(h.ui.dirty, false, "superseded editors remain clean")
  h.state.lastArmed = true
  for _, node in ipairs(h.editors()) do node.set(node.get() + 1) end
  eq(bytes(h.ui.config), good, "armed editors cannot alter raw record")
  h.state.lastArmed = false
  local current = h.editors()[2]
  current.set(current.get() + 1)
  eq(h.ui.dirty, true, "current editor can edit")
  h.page.onClose(); h.page.wakeup(h.ctx)
  reply(h, h.queue.entries[3], initial)
  current.set(current.get() + 1)
  eq(h.ui.dirty, false, "closed visit editor cannot edit replacement")
  eq(complete(h, initial), true, "replacement visit retained exact record")
end)

scenario("short and stale", function(eq)
  local h = prepare()
  local old = h.queue.entries[1]
  local session = _G.rfsuite.session
  local before = session.filter_config
  h.page.onReload(h.ctx)
  local current = h.queue.entries[2]
  reply(h, old, changed)
  old.errorHandler(old, "cleared")
  eq(h.page.canSave(), false, "retired callback cannot finish current read")
  eq(session.filter_config, before, "retired callback cannot publish")
  reply(h, current, { table.unpack(changed, 1, 26) })
  eq(h.page.canSave(), false, "short record cannot save")
  eq(session.filter_config, before, "short record cannot replace cache")
  eq(#h.accepted, 1, "short record cannot renew accepted read")
  h.page.onReload(h.ctx)
  local pending = h.queue.entries[3]
  pending.__pageReadId = "board-a"
  h.state.values.mcuId = "board-b"
  pending.processReply(pending, changed)
  h.state.values.mcuId = "board-a"
  eq(h.page.canSave(), false, "mixed runtime/link ID cannot authorize read")
  eq(session.filter_config, before, "mixed identity cannot replace cache")
  h.page.wakeup(h.ctx) -- the read begins again by itself
  reply(h, h.queue.entries[4], changed)
  eq(h.page.canSave() and complete(h, changed), true, "complete replacement read recovers")
end)

scenario("same board reconnect", function(eq)
  local h = prepare()
  local before = _G.rfsuite.session.filter_config
  h.page.onReload(h.ctx)
  local oldLink = h.state.link
  local old = h.queue.entries[2]
  h.state.link = { id = oldLink.id, up = true, cleaned = true }
  eq(old.__queuedOn == oldLink and old.__for == h.state.pageVisit.link and oldLink ~= h.state.link, true,
    "physical link changed while visit retained same board ID")
  reply(h, old, changed)
  eq(h.page.canSave(), false, "old physical link cannot complete read")
  eq(_G.rfsuite.session.filter_config, before, "old physical link cannot publish")
  h.page.wakeup(h.ctx) -- the read begins again by itself
  local fresh = h.queue.entries[3]
  eq(fresh.__queuedOn == h.state.link and fresh.__for == oldLink, true, "fresh request physically queued on new same-ID link")
  reply(h, fresh, changed)
  eq(h.page.canSave() and complete(h, changed), true, "fresh same-board link read accepted")
end)

scenario("save and old completion", function(eq)
  local h = prepare()
  local editor = h.editors()[2]
  editor.set(editor.get() + 1)
  local expected = { table.unpack(initial) }; expected[3] = expected[3] + 1
  eq(bytes(h.ui.config), raw(expected), "one edit preserves all other raw bytes")
  eq(h.page.onSave(h.ctx), true, "current complete record saves")
  h.wakePipeline()
  local write = h.queue.entries[2]
  eq(write.command, 93, "configuration command")
  eq(raw(write.payload), raw(expected), "exact payload")
  eq(bytes(_G.rfsuite.session.filter_config), raw(initial), "pending write cannot mutate accepted cache")
  local good = bytes(h.ui.config)
  editor.set(editor.get() + 1)
  eq(bytes(h.ui.config), good, "retained editor cannot alter submitted payload")
  write.processReply(write, {}); h.wakePipeline()
  local commit = h.queue.entries[3]; eq(commit.command, 250, "EEPROM follows write")
  local repaint = 0
  h.ui.runtime.requestRebuild = function() repaint = repaint + 1; if repaint == 1 then error("CPU limit", 0) end end
  local ok, err = pcall(commit.processReply, commit, {})
  eq(not ok and err == "CPU limit", true, "completion callback stopped")
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 3, "nothing is read before the stopped callback has come through")
  h.wakePipeline()
  h.page.wakeup(h.ctx)
  local readback = assert(h.queue.entries[4])
  reply(h, readback, changed)
  h.wakePipeline()
  h.page.wakeup(h.ctx)
  eq(h.pipeline.getProgress().status, "done", "original saved outcome survives")
  eq(#h.queue.entries, 4, "resumed old callback cannot duplicate read-back")
  eq(h.page.canSave() and complete(h, changed), true, "new record ready")
end)

scenario("reopen during save", function(eq)
  local h = prepare()
  local editor = h.editors()[2]
  editor.set(editor.get() + 1)
  eq(h.page.onSave(h.ctx), true, "save starts before leaving")
  h.wakePipeline()
  local write = h.queue.entries[2]
  h.page.onClose()
  h.page.wakeup(h.ctx)
  h.page.build(h.ctx)
  local function readCount()
    local count = 0
    for _, message in ipairs(h.queue.entries) do if message.command == 92 then count = count + 1 end end
    return count
  end
  eq(readCount(), 1, "reopened visit waits for active write")
  eq(h.page.canSave(), false, "unfinished original save cannot enable reopened editor")
  write.processReply(write, {}); h.wakePipeline()
  local commit
  for _, message in ipairs(h.queue.entries) do if message.command == 250 then commit = message end end
  assert(commit, "commit was not queued")
  h.page.wakeup(h.ctx)
  eq(readCount(), 1, "reopened visit waits for EEPROM acknowledgement")
  commit.processReply(commit, {}); h.wakePipeline()
  h.page.wakeup(h.ctx)
  eq(readCount(), 2, "settled original save permits exactly one fresh read")
  reply(h, h.queue.entries[#h.queue.entries], changed)
  eq(h.page.canSave() and complete(h, changed), true, "replacement visit uses post-save record")
end)

scenario("failure repaint and module refusal", function(eq)
  local h = prepare()
  h.page.onReload(h.ctx)
  local msg = h.queue.entries[2]
  local requests = 0
  h.ui.runtime.requestRebuild = function() requests = requests + 1; if requests == 1 then error("CPU limit", 0) end end
  local ok, err = pcall(msg.processReply, msg, {})
  eq(not ok and err == "CPU limit", true, "failure repaint interrupted")
  msg.processReply(msg, {})
  eq(requests, 2, "failure callback retries repaint")
  eq(h.ui.runtime.readFailed and not h.ui.runtime.readPending, true, "terminal failure settled")
  h.page.onClose()
  h.refuse("lib/settings_core/record_reader.lua")
  eq(pcall(h.page.wakeup, h.ctx), true, "unavailable module handled")
  eq(pcall(h.page.build, h.ctx), true, "build is controlled while unavailable")
  eq(h.page.canSave(), false, "unavailable record cannot save")
  h.refuse(nil); h.page.wakeup(h.ctx)
  reply(h, h.queue.entries[3], changed)
  eq(h.page.canSave() and complete(h, changed), true, "recovered module reads full record")
  h.page.onClose()
  h.refuse("app/pages/settings/common.lua")
  h.page.wakeup(h.ctx)
  local abandoned = h.queue.entries[4]
  h.page.onClose()
  h.refuse(nil)
  h.page.wakeup(h.ctx)
  local replacement = h.queue.entries[5]
  reply(h, abandoned, changed)
  eq(h.page.canSave(), false, "close during dependency refusal retires old visit")
  reply(h, replacement, initial)
  eq(h.page.canSave() and complete(h, initial), true, "replacement visit reads fresh record")
end)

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

-- Exercise real Queue.add and its sendIf path. Count only actual wire sends.
local function realQueue(h)
  local sent, due, records, lastSent, queue = {}, nil, initial, nil, nil
  local common = {
    sendRequest = function(command)
      assert(command == 92)
      sent[#sent + 1] = command; due = command; lastSent = queue.currentMessage; return true
    end,
    pollReply = function()
      if due then local cmd = due; due = nil; return cmd, records, false end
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
  assert(drainQueue() and #sent == 1 and h.page.canSave() and complete(h, initial), "control: actual queue read")
  Cache.clear(); sent = {}; records = changed
  return { drain = drainQueue, count = function() return #sent end, last = function() return lastSent end,
    queued = function()
      local count = 0
      for i = queue.queue.first, queue.queue.last do if queue.queue.data[i] then count = count + 1 end end
      return count
    end }
end
local function requestRead(h)
  return function() h.page.onReload(h.ctx) end
end

do
  local control = prepare(); local q = realQueue(control); local request = requestRead(control)
  local ok, _, count = execute(function() request(false) end)
  equal(ok and q.drain() and q.count() == 1 and control.page.canSave() and complete(control, changed), true, "actual queue admission positive control")
  local stops, orphanCases, badSends, replayFailed = 0, 0, 0, 0
  for at = 1, count do
    local h = prepare(); local queue = realQueue(h); local read = requestRead(h)
    local admitted, err = execute(function() read(false) end, at)
    if not admitted then
      if err == "CPU limit" then
        stops = stops + 1
        if not h.ui.runtime.readPending and h.page.canSave() then read(false) end
        h.page.wakeup(h.ctx)
        if queue.queued() > 1 then orphanCases = orphanCases + 1 end
        if not queue.drain() or queue.count() ~= 1 then badSends = badSends + 1 end
        if not h.page.canSave() or not complete(h, changed) or h.accepted[#h.accepted] ~= queue.last() then replayFailed = replayFailed + 1 end
      else replayFailed = replayFailed + 1 end
    end
  end
  equal(stops, count, "every actual queue admission instruction stopped")
  equal(orphanCases > 0, true, "submitted but unpublished attempts held")
  equal(badSends, 0, "stopped admission sends only the one current request")
  equal(replayFailed, 0, "stopped admission fully recovers")
  print("actual queue admission: " .. stops .. " stops, " .. orphanCases .. " orphan attempts withheld")
end

do
  local control = newPage(); local msg = control.queue.entries[1]
  local ok, _, count = execute(function() reply(control, msg, changed) end)
  equal(ok and control.page.canSave() and complete(control, changed), true, "reply positive control")
  local stops, unsafe, replayFailed, failureCleanup = 0, 0, 0, 0
  for at = 1, count do
    local h = newPage(); local entry = h.queue.entries[1]
    local delivered, err = execute(function() reply(h, entry, changed) end, at)
    if not delivered then
      if err == "CPU limit" then
        stops = stops + 1
        if h.page.canSave() and not (complete(h, changed) and #h.accepted > 0) then unsafe = unsafe + 1 end
        local replayed = pcall(reply, h, entry, changed)
        h.page.wakeup(h.ctx)
        if not replayed or not h.page.canSave() or not complete(h, changed) then replayFailed = replayFailed + 1 end
      else replayFailed = replayFailed + 1 end
    end
    -- If the final retry is given up instead of replaying the reply, the two
    -- cache aliases must remain coherent and the terminal read must settle.
    local failed = newPage(); local pending = failed.queue.entries[1]
    local interrupted = execute(function() reply(failed, pending, changed) end, at)
    local wasReady = failed.page.canSave()
    local settled = pcall(pending.errorHandler, pending, "max_retries")
    local session = _G.rfsuite.session
    failed.page.wakeup(failed.ctx)
    if interrupted or not settled or (wasReady and not failed.page.canSave()) or failed.ui.runtime.readPending
      or (failed.page.canSave() and not (complete(failed, changed) and session.filter_config == failed.ui.runtime.record)) then failureCleanup = failureCleanup + 1 end
  end
  equal(stops, count, "every reply instruction stopped")
  equal(unsafe, 0, "no partial record can save")
  equal(replayFailed, 0, "stopped reply completed on replay")
  equal(failureCleanup, 0, "terminal give-up after any stopped reply preserves record and readiness")
  print("reply stop sweep: " .. stops .. " stops")
end
print("Global record ownership: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
