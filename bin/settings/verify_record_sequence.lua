-- Drive the General Governor page, whose record is made of two, through its read and the save pipeline. How a read of several
-- records is asked for, stopped and taken is held by bin/settings_core/verify_record_reader.lua on the real queue.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local source = "src/rfsuite/"
local checks, failures = 0, 0
local function equal(a, b, label)
  checks = checks + 1
  if a ~= b then failures = failures + 1; print("FAIL " .. label .. ": expected " .. tostring(b) .. ", got " .. tostring(a)) end
end
local gov = assert(loadfile(source .. "tasks/msp/api/governor_config.lua"))()
local feature = assert(loadfile(source .. "tasks/msp/api/feature_config.lua"))()
local initial = { [142] = { table.unpack(gov.simulatorResponse) }, [36] = { 0xA5, 0x37, 0x19, 0x94 } }
initial[142][12], initial[142][13], initial[142][35] = 0xA7, 0xB6, 25
local changed = { [142] = { table.unpack(initial[142]) }, [36] = { 0xA6, 0x37, 0x19, 0x90 } }
changed[142][1], changed[142][29] = 4, 2
local function bytes(t) return table.concat(t, ",") end

local function newPage(start)
  local id = "board-a"
  _G.rfsuite = { palette = {}, session = { mcu_id = id, signature = "same" }, paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local ticks = 0
  function getTime() return ticks end
  local state = { lastArmed = false, lastConnected = true, values = { mcuId = id }, link = { id = id, up = true, cleaned = true } }
  state.pageVisit = { link = state.link }
  local queue = { entries = {} }
  function queue:add(entry)
    entry.__queuedOn, entry.__for, entry.__pageVisit = state.link, state.pageVisit.link, state.pageVisit
    self.entries[#self.entries + 1] = entry
  end
  function queue:clear() end
  state.queue = queue
  local accepted, editors = {}, {}
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = { isArmed = function() return state.lastArmed end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["ui/loading_overlay.lua"] = { append = function() end },
    ["ui/controls.lua"] = { STATIC_SECTION_H = 50, appendStaticSectionHeader = function() end,
      appendComboSelect = function(_, _, _, _, _, _, current, set)
        editors[#editors+1] = { set = set, value = current == 1 and 2 or 1 }; return 40
      end,
      appendNumberField = function(_, _, _, _, _, opts)
        editors[#editors+1] = { set = opts.set, value = opts.get() + 1 }; return 40
      end },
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
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/setup/governor/general/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui)
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end, reportSave = function() end }
  local h = { page = page, ui = ui, queue = queue, state = state, pipeline = pipeline, accepted = accepted, ctx = ctx,
    refuse = function(module) refused = module end, wakePipeline = function() ticks = ticks + 1; pipeline.wakeup() end }
  function h.editors() editors = {}; ctx.children = {}; page.build(ctx); return editors end
  if start ~= false then page.wakeup(ctx) end
  return h
end
local function reply(h, msg, buf)
  msg.__pageReadId = h.state.values.mcuId
  msg.processReply(msg, buf)
end
local function complete(h, records)
  local session = _G.rfsuite.session
  local parsed = gov.parse(records[142])
  local enabled = (feature.parse(records[36]).enabledFeatures & (1 << 26)) ~= 0
  return type(session.governor_config) == "table" and bytes(gov.buildWritePayload(session.governor_config)) == bytes(records[142])
    and bytes(gov.buildWritePayload(h.ui.runtime.record)) == bytes(records[142])
    and bytes(feature.buildWritePayload(h.ui.runtime.features)) == bytes(records[36])
    and session.governorMode == parsed.gov_mode and session.governorFeature == enabled
    and h.ui.config.gov_mode == (enabled and parsed.gov_mode or 0)
end
local function drain(h, first, records)
  local sent, i = {}, first
  while i <= #h.queue.entries do
    local msg = h.queue.entries[i]
    if records[msg.command] then
      if not msg.sendIf or msg.sendIf(msg) then sent[#sent+1] = msg.command; reply(h, msg, records[msg.command])
      else msg.errorHandler(msg, "withheld") end
    end
    i = i + 1
    assert(i < first + 20)
  end
  return bytes(sent)
end
local function prepare()
  local h = newPage()
  assert(drain(h, 1, initial) == "142,36" and h.page.canSave() and complete(h, initial), "control: initial chain")
  return h
end
local function scenario(name, test)
  local function eq(a, b, label) equal(a, b, name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

scenario("partial and stale", function(eq)
  local h = prepare(); local session = _G.rfsuite.session; local before = session.governor_config
  h.page.onReload(h.ctx)
  local old = h.queue.entries[3]
  reply(h, old, changed[142])
  eq(h.page.canSave(), false, "governor alone cannot save")
  eq(session.governor_config, before, "governor alone cannot replace cache")
  local second = h.queue.entries[4]
  reply(h, old, changed[142]); old.errorHandler(old, "cleared")
  eq(#h.queue.entries, 4, "retired first callback cannot append")
  reply(h, second, {0, 0, 0})
  eq(h.page.canSave(), false, "short feature cannot save")
  eq(session.governor_config, before, "short feature leaves accepted cache")
  eq(#h.accepted, 1, "short feature cannot renew provenance")
  h.page.onReload(h.ctx)
  reply(h, h.queue.entries[5], {1})
  eq(#h.queue.entries, 5, "short governor queues no dependent read")
  eq(h.page.canSave(), false, "short governor cannot save")
  h.page.onReload(h.ctx)
  eq(drain(h, 6, changed), "142,36", "complete retry")
  eq(h.page.canSave() and complete(h, changed), true, "fresh chain ready")
  old = h.queue.entries[6]
  h.page.onClose(); h.page.wakeup(h.ctx)
  reply(h, old, initial[142]); old.errorHandler(old, "cleared")
  eq(h.page.canSave(), false, "closed visit cannot finish new read")
  eq(drain(h, 8, initial), "142,36", "replacement chain")
  eq(h.page.canSave() and complete(h, initial), true, "replacement record ready")
end)

scenario("identity and physical link", function(eq)
  local h = prepare(); local session = _G.rfsuite.session; local before = session.governor_config
  h.page.onReload(h.ctx)
  local first = h.queue.entries[3]
  reply(h, first, changed[142])
  local second = h.queue.entries[4]
  h.state.link.id, h.state.values.mcuId, session.mcu_id = "board-b", "board-b", "board-b"
  reply(h, second, changed[36])
  eq(h.page.canSave(), false, "mixed identified records cannot save")
  eq(session.governor_config, before, "mixed chain does not publish")
  h.page.wakeup(h.ctx)
  first = h.queue.entries[5]
  eq(first.command, 142, "the read begins again with the first record")
  local oldLink = h.state.link
  h.state.link = { id = oldLink.id, up = true, cleaned = true }
  reply(h, first, changed[142])
  eq(#h.queue.entries, 5, "retired physical link cannot start next step")
  eq(h.page.canSave(), false, "retired physical link cannot complete read")
  h.page.wakeup(h.ctx)
  eq(drain(h, 6, changed), "142,36", "new physical link with same ID accepted")
  eq(h.page.canSave() and complete(h, changed), true, "fresh physical chain ready")
  h.page.onReload(h.ctx)
  h.state.lastConnected = false
  reply(h, h.queue.entries[8], initial[142])
  h.page.wakeup(h.ctx)
  eq(h.page.canSave(), false, "disconnected runtime cannot accept reply")
  eq(#h.queue.entries, 8, "disconnected runtime asks nothing")
  h.state.lastConnected = true
  h.page.wakeup(h.ctx)
  h.state.link.cleaned = nil
  reply(h, h.queue.entries[9], initial[142])
  eq(h.page.canSave(), false, "unclean link cannot accept reply")
  h.state.link.cleaned = true
  h.page.wakeup(h.ctx)
  eq(drain(h, 10, initial), "142,36", "clean connected link can read again")
  eq(h.page.canSave() and complete(h, initial), true, "fresh complete reply after refusal")
end)

scenario("retained editors and reentry", function(eq)
  local h = prepare(); local editors = h.editors(); eq(#editors, 7, "seven editors built")
  h.page.onReload(h.ctx)
  for _, e in ipairs(editors) do e.set(e.value) end
  eq(h.ui.dirty, false, "held read rejects old editors")
  eq(drain(h, 3, changed), "142,36", "fresh record")
  for _, e in ipairs(editors) do e.set(e.value) end
  eq(h.ui.dirty, false, "superseded editors cannot edit current record")
  h.state.lastArmed = true
  for _, e in ipairs(h.editors()) do e.set(e.value) end
  eq(h.ui.dirty, false, "armed editors cannot edit")
  h.state.lastArmed = false; editors = h.editors()
  eq(h.page.onSave(h.ctx), true, "unchanged save accepted")
  h.wakePipeline(); local write = h.queue.entries[5]
  eq(write.command, 143, "original configuration write")
  for _, e in ipairs(editors) do e.set(e.value) end
  eq(h.ui.dirty, false, "active save rejects old editors")
  h.page.onClose(); h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 5, "replacement visit waits for active write")
  write.processReply(write, {}); h.wakePipeline()
  local commit = h.queue.entries[6]; eq(commit.command, 250, "EEPROM follows write")
  h.page.wakeup(h.ctx); eq(#h.queue.entries, 6, "replacement visit waits for commit")
  commit.processReply(commit, {}); h.wakePipeline()
  h.page.wakeup(h.ctx)
  eq(drain(h, 7, initial), "142,36", "replacement visit reads after save")
  for _, e in ipairs(editors) do e.set(e.value) end
  eq(h.ui.dirty, false, "old visit editors cannot affect replacement")
  eq(h.page.canSave() and complete(h, initial), true, "replacement read ready")
end)

scenario("module refusal", function(eq)
  local h = prepare(); h.page.onClose()
  h.refuse("lib/settings_core/record_reader.lua")
  eq(pcall(h.page.wakeup, h.ctx), true, "loader refusal handled")
  eq(pcall(h.page.build, h.ctx), true, "build is controlled")
  eq(h.page.canSave(), false, "unavailable read cannot save")
  h.refuse(nil); h.page.wakeup(h.ctx)
  eq(drain(h, 3, changed), "142,36", "loader recovers")
  eq(h.page.canSave() and complete(h, changed), true, "recovered full record")
end)

scenario("save module refusal", function(eq)
  local h = prepare()
  local editor = h.editors()[2]; editor.set(editor.value)
  eq(h.ui.dirty, true, "edit retained before Save")
  h.refuse("tasks/msp/save_pipeline.lua")
  eq(h.page.onSave(h.ctx), false, "unavailable writer refuses Save")
  eq(#h.queue.entries, 2, "unavailable writer queues nothing")
  eq(h.ui.dirty, true, "unavailable writer retains edit")
  h.refuse(nil)
  eq(h.page.onSave(h.ctx), true, "restored writer can Save")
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

local function displayed(ui)
  local c = ui.config
  return table.concat({c.gov_mode, c.gov_throttle_type, c.governor_idle_throttle,
    c.governor_auto_throttle, c.gov_handover_throttle, c.gov_throttle_hold_timeout,
    c.gov_autorotation_timeout}, ",")
end
-- A stop before the new request exists must leave the previous complete edit
-- intact; once a read owns the visit no partial reset may authorize Save.
for _, trigger in ipairs({ "reload" }) do
  local function operation()
    local h = prepare()
    local editors = h.editors(); editors[1].set(editors[1].value); editors[2].set(editors[2].value); editors[3].set(editors[3].value)
    return h, function() h.page.onReload(h.ctx) end
  end
  local control, fn = operation()
  local ok, _, count = execute(fn)
  equal(ok and drain(control, 3, changed) == "142,36" and control.page.canSave() and complete(control, changed), true,
    trigger .. " successful trigger control")
  local stops, unsafe, bad = 0, 0, 0
  for at = 1, count do
    local h, perform = operation(); local before = displayed(h.ui)
    local delivered, err = execute(perform, at)
    if not delivered and err == "CPU limit" then
      stops = stops + 1
      if h.page.canSave() and displayed(h.ui) ~= before then unsafe = unsafe + 1 end
      if trigger == "reload" and not h.ui.runtime.readPending and h.page.canSave() then h.page.onReload(h.ctx) end
      h.page.wakeup(h.ctx)
      drain(h, 3, changed)
      if not h.page.canSave() or not complete(h, changed) then bad = bad + 1 end
    else bad = bad + 1 end
  end
  equal(stops, count, trigger .. " every trigger instruction stopped")
  equal(unsafe, 0, trigger .. " partially reset fields never authorize Save")
  equal(bad, 0, trigger .. " interrupted trigger recovers")
  print(trigger .. " public trigger sweep: " .. stops .. " stops")
end

do
  local function lastStep()
    local h = newPage(); reply(h, h.queue.entries[1], changed[142]); return h, h.queue.entries[2]
  end
  local control, msg = lastStep()
  local ok, _, count = execute(function() reply(control, msg, changed[36]) end)
  equal(ok and control.page.canSave() and complete(control, changed), true, "final reply control")
  local stops, unsafe, replayFailed, cleanup = 0, 0, 0, 0
  for at = 1, count do
    local h, entry = lastStep()
    local delivered, err = execute(function() reply(h, entry, changed[36]) end, at)
    if not delivered and err == "CPU limit" then
      stops = stops + 1
      if h.page.canSave() and not (complete(h, changed) and #h.accepted > 0) then unsafe = unsafe + 1 end
      local replayed = pcall(reply, h, entry, changed[36])
      h.page.wakeup(h.ctx)
      if not replayed or not h.page.canSave() or not complete(h, changed) then replayFailed = replayFailed + 1 end
    else replayFailed = replayFailed + 1 end
    local failed, pending = lastStep()
    execute(function() reply(failed, pending, changed[36]) end, at)
    local wasReady = failed.page.canSave()
    local settled = pcall(pending.errorHandler, pending, "max_retries")
    failed.page.wakeup(failed.ctx)
    local session = _G.rfsuite.session
    if not settled or wasReady and not failed.page.canSave() or failed.ui.runtime.readPending
      or (session.governor_config and (session.governor_config.gov_mode ~= session.governorMode or session.governorFeature ~= false)) then cleanup = cleanup + 1 end
  end
  equal(stops, count, "every terminal reply instruction stopped")
  equal(unsafe, 0, "no partial record can save")
  equal(replayFailed, 0, "stopped terminal reply recovers")
  equal(cleanup, 0, "terminal give-up keeps coherent session and read readiness")
  print("terminal reply sweep: " .. stops .. " stops")
end
print("Record sequence ownership: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
