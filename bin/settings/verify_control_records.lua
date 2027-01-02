-- Drive the real single-record Controls pages and save pipeline with a recorded queue.
-- The hosted board-identity and UI fixtures separately exercise their real wire and controls.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local specs = {
  { name = "beeper configuration", path = "beepers/configuration", api = "beeper_config", key = "setup_beepers",
    reply = { 0xA5, 0xCC, 0x80, 0xE0, 5, 0xFE, 0xA3, 0x5C, 0x80 },
    edit = function(c) c.beeper_off_flags = c.beeper_off_flags ~ 1 end },
  { name = "ESC beacon", path = "beepers/dshot", api = "beeper_config", key = "setup_beepers",
    reply = { 0xA5, 0xCC, 0x80, 0xE0, 5, 0xFE, 0xA3, 0x5C, 0x80 },
    edit = function(c) c.dshotBeaconTone = 3; c.dshotBeaconOffFlags = c.dshotBeaconOffFlags ~ (1 << 9) end },
  { name = "flight statistics", path = "stats", api = "flight_stats", key = "setup_controls_stats",
    reply = { 0x7B, 1, 0, 0, 0x45, 0x23, 0, 0, 0xCC, 0xBC, 0xAB, 0x91, 15 },
    edit = function(c) c.flightcount = c.flightcount + 7 end }
}
local source = "src/rfsuite/"
local function newPage(spec)
  _G.rfsuite = { session = { signature = "board-a", mcu_id = "board-a", apiVersion = "12.09" }, palette = {},
    paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local ticks = 0
  function getTime() return ticks end
  local queue = { entries = {} }
  function queue:clear() end
  local state = { queue = queue, lastArmed = false, lastConnected = true, values = { mcuId = "board-a" },
    link = { id = "board-a", up = true, cleaned = true } }
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  local accepted, setters = {}, {}
  local controls = {
    STATIC_SECTION_H = 50,
    appendStaticSectionHeader = function() end,
    appendRadioSwitch = function(_, _, _, _, _, get, set)
      setters[#setters + 1] = { set = set, next = function() return not get() end }
      return 40
    end,
    appendComboSelect = function(_, _, _, _, _, _, current, set)
      setters[#setters + 1] = { set = set, next = function() return current == 1 and 2 or 1 end }
      return 40
    end,
    appendNumberField = function(_, _, _, _, _, opts)
      setters[#setters + 1] = { set = opts.set, next = function() return opts.get() + 1 end }
      return 40
    end
  }
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      pageLink = function() return state.pageLink end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = { isArmed = function() return false end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["ui/controls.lua"] = controls, ["ui/loading_overlay.lua"] = { append = function() end },
    ["ui/confirm_dialog.lua"] = {}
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
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/setup/controls/" .. spec.path .. "/page.lua"))())
  local ui
  for i = 1, 20 do
    local name, value = debug.getupvalue(page.hasUnsavedChanges, i)
    if name == "ui" then ui = value; break end
  end
  assert(ui, "Controls page state missing")
  local reports = {}
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end,
    reportSave = function(report) reports[#reports + 1] = report end }
  local api = assert(loadfile(source .. "tasks/msp/api/" .. spec.api .. ".lua"))()
  -- The host wakes a page up only while it is open.
  local open, close, wake = true, page.onClose, page.wakeup
  page.onClose = function() open = false; return close() end
  page.wakeup = function(...) open = true; return wake(...) end
  page.wakeup(ctx)
  return { page = page, ui = ui, api = api, queue = queue, state = state, pipeline = pipeline, ctx = ctx,
    accepted = accepted, reports = reports, spec = spec, wakeup = function() ticks = ticks + 1; pipeline.wakeup(); if open then wake(ctx) end end,
    refuse = function(module)
      refused = module
      -- Held already, it would not be asked for.
      if module then _G.rfsuite.clearModule(module) end
    end,
    captureSetter = function()
      setters = {}
      ctx.children = {}
      page.build(ctx)
      return assert(setters[1], "page did not build an editor")
    end }
end

local function answer(h, entry, bytes)
  assert(entry, "queued message missing").processReply(entry, bytes or {})
  h.wakeup()
end
local function verify(h, write, eq)
  local before = #h.queue.entries
  answer(h, write)
  eq(#h.queue.entries, before + 1, "write queues only verification")
  local read = assert(h.queue.entries[before + 1])
  eq(read.command, h.api.command, "verification reads the same record")
  answer(h, read, write.payload)
  eq(#h.queue.entries, before + 2, "matching verification queues only EEPROM")
  local commit = assert(h.queue.entries[before + 2])
  eq(commit.command, 250, "EEPROM follows matching verification")
  return commit
end
local function edit(h) h.spec.edit(h.ui.config); h.ui.dirty = true end
local function bytes(t) return table.concat(t, ",") end
local function payload(h, record) return bytes(h.api.buildWritePayload(record)) end
local function prepare(spec)
  local h = newPage(spec)
  answer(h, h.queue.entries[1], spec.reply)
  return h
end
local function scenario(spec, name, test)
  local function eq(actual, expected, label) equal(actual, expected, spec.name .. " " .. name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

for _, spec in ipairs(specs) do
  scenario(spec, "complete record", function(eq)
    local h = newPage(spec)
    for n = 0, #spec.reply - 1 do
      eq(h.api.parse({ table.unpack(spec.reply, 1, n) }), nil, "truncated record length " .. n)
    end
    answer(h, h.queue.entries[1], { table.unpack(spec.reply, 1, #spec.reply - 1) })
    eq(h.page.canSave(), false, "short record cannot save")
    eq(#h.accepted, 0, "short record cannot renew read provenance")
    answer(h, h.queue.entries[1], spec.reply)
    eq(h.page.canSave(), false, "a failed request remains retired")
    h.page.onReload(h.ctx)
    local read = assert(h.queue.entries[2])
    answer(h, read, spec.reply)
    eq(h.page.canSave(), true, "complete reply can save")
    eq(h.accepted[1], read, "accepted reply renews exactly its own read")
    eq(payload(h, h.ui.config), bytes(spec.reply), "all bytes loaded")
    eq(payload(h, _G.rfsuite.session[spec.key]), bytes(spec.reply), "session holds complete record")
    if spec.key == "setup_controls_stats" then eq(_G.rfsuite.session.flightcount, h.ui.config.flightcount, "read publishes flight count") end
  end)

  scenario(spec, "save", function(eq)
    local h = prepare(spec)
    local expected = assert(h.api.parse(spec.reply))
    spec.edit(expected)
    edit(h)
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakeup()
    local write = assert(h.queue.entries[2])
    eq(write.command, h.api.writeCommand, "record write")
    eq(bytes(write.payload), payload(h, expected), "complete payload preserves unedited and opaque fields")
    eq(h.page.onSave(h.ctx), false, "second save blocked")
    eq(#h.queue.entries, 2, "no duplicate write")
    local commit = verify(h, write, eq)
    eq(commit.command, 250, "EEPROM follows write")
    eq(h.ui.dirty, true, "not saved before EEPROM")
    answer(h, commit)
    eq(h.pipeline.getProgress().status, "done", "stored without reboot")
    eq(h.ui.dirty, false, "cleared after EEPROM")
    local refresh = assert(h.queue.entries[5])
    eq(refresh.command, h.api.command, "one read-back on current visit")
    answer(h, refresh, write.payload)
    eq(#h.queue.entries, 5, "no reboot or duplicate read-back")
    eq(payload(h, _G.rfsuite.session[spec.key]), bytes(write.payload), "read-back refreshes stored record")
  end)

  scenario(spec, "refused", function(eq)
    local h = prepare(spec)
    edit(h)
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakeup()
    local write = assert(h.queue.entries[2])
    write.errorHandler(write, "refused")
    h.wakeup()
    eq(h.pipeline.getProgress().status, "failed", "write refusal reported")
    eq(h.ui.dirty, true, "edit retained")
    eq(#h.queue.entries, 2, "no EEPROM or read-back")
    eq(h.page.onSave(h.ctx), true, "retry starts")
  end)

  scenario(spec, "armed", function(eq)
    local h = prepare(spec)
    edit(h)
    h.state.lastArmed = true
    eq(h.page.onSave(h.ctx), false, "armed save refused")
    eq(#h.queue.entries, 1, "nothing written while armed")
  end)

  scenario(spec, "newer read", function(eq)
    local h = prepare(spec)
    local old = h.queue.entries[1]
    h.page.onReload(h.ctx)
    local new = assert(h.queue.entries[2])
    local updated = { table.unpack(spec.reply) }
    updated[1] = (updated[1] + 1) % 256
    answer(h, new, updated)
    local record = _G.rfsuite.session[spec.key]
    eq(payload(h, record), bytes(updated), "control: newer read accepted")
    answer(h, old, spec.reply)
    eq(_G.rfsuite.session[spec.key], record, "old same-visit reply cannot replace newer read")
    eq(payload(h, h.ui.config), bytes(updated), "old same-visit reply cannot replace displayed values")
    eq(#h.accepted, 2, "old callback cannot renew read provenance")
    old.errorHandler(old, "cleared")
    eq(h.page.canSave(), true, "old error cannot invalidate the newer read")
  end)

  scenario(spec, "retained setter", function(eq)
    local h = prepare(spec)
    local setter = h.captureSetter()
    edit(h)
    local before = payload(h, h.ui.config)
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakeup()
    setter.set(setter.next())
    eq(payload(h, h.ui.config), before, "retained editor cannot change the captured payload during Save")
  end)

  scenario(spec, "retained editor after read", function(eq)
    local h = prepare(spec)
    local setter = h.captureSetter()
    h.page.onReload(h.ctx)
    answer(h, h.queue.entries[2], spec.reply)
    local before = payload(h, h.ui.config)
    setter.set(setter.next())
    eq(payload(h, h.ui.config), before, "old editor cannot change newly read values")
    eq(h.ui.dirty, false, "old editor cannot mark the new read dirty")
  end)

  scenario(spec, "retained editor after close", function(eq)
    local h = prepare(spec)
    local setter = h.captureSetter()
    h.page.onClose()
    h.page.wakeup(h.ctx)
    answer(h, h.queue.entries[2], spec.reply)
    local before = payload(h, h.ui.config)
    setter.set(setter.next())
    eq(payload(h, h.ui.config), before, "closed visit editor cannot change current values")
    eq(h.ui.dirty, false, "closed visit editor cannot mark current read dirty")
  end)

  scenario(spec, "retained editor armed", function(eq)
    local h = prepare(spec)
    local setter = h.captureSetter()
    local before = payload(h, h.ui.config)
    h.state.lastArmed = true
    setter.set(setter.next())
    eq(payload(h, h.ui.config), before, "retained editor cannot edit while armed")
    eq(h.ui.dirty, false, "retained editor cannot mark armed page dirty")
  end)

  scenario(spec, "mixed read ownership", function(eq)
    local h = newPage(spec)
    local read = assert(h.queue.entries[1])
    h.state.pageVisit = { link = h.state.link }
    read.__pageVisit, read.__for, read.__pageReadId = h.state.pageVisit, h.state.link, "board-a"
    answer(h, read, spec.reply)
    local record = _G.rfsuite.session[spec.key]
    local changed = { table.unpack(spec.reply) }
    changed[1] = (changed[1] + 1) % 256
    h.state.values.mcuId = "board-b"
    answer(h, read, changed)
    eq(_G.rfsuite.session[spec.key], record, "mixed runtime UID cannot publish a replayed read")
    eq(payload(h, h.ui.config), bytes(spec.reply), "mixed runtime UID cannot change displayed values")
    eq(payload(h, h.ui.runtime.record), bytes(spec.reply), "nor what the page would save")
  end)

  scenario(spec, "old save", function(eq)
    local h = prepare(spec)
    edit(h)
    eq(h.page.onSave(h.ctx), true, "old visit save starts")
    h.wakeup()
    local commit = verify(h, h.queue.entries[2], eq)
    h.page.onClose()
    h.page.wakeup(h.ctx)
    eq(#h.queue.entries, 4, "a new visit reads only when the ended one's save is over")
    answer(h, commit)
    eq(h.pipeline.getProgress().status, "done", "old visit save stored")
    local new = assert(h.queue.entries[5])
    local updated = { table.unpack(spec.reply) }
    updated[1] = (updated[1] + 19) % 256
    answer(h, new, updated)
    local record = _G.rfsuite.session[spec.key]
    edit(h)
    h.wakeup()
    eq(h.ui.dirty, true, "old completion cannot clear new edit")
    eq(#h.queue.entries, 5, "old completion cannot queue read-back for new visit")
    eq(_G.rfsuite.session[spec.key], record, "old completion preserves newer read")
    if spec.key == "setup_controls_stats" then eq(_G.rfsuite.session.flightcount, record.flightcount, "old save preserves newer flight count") end
  end)
end

local stats = specs[3]
scenario(stats, "closed same-board publication", function(eq)
  local h = prepare(stats)
  edit(h)
  local count = h.ui.config.flightcount
  eq(h.page.onSave(h.ctx), true, "save begins")
  h.wakeup()
  local commit = verify(h, h.queue.entries[2], eq)
  h.page.onClose()
  answer(h, commit)
  eq(_G.rfsuite.session.flightcount, count, "EEPROM still updates flight count while page closed")
  eq(#h.queue.entries, 4, "closed page queues no refresh")
end)
scenario(stats, "runtime publication window", function(eq)
  local h = prepare(stats)
  local before = _G.rfsuite.session.flightcount
  edit(h)
  eq(h.page.onSave(h.ctx), true, "save begins")
  h.wakeup()
  local commit = verify(h, h.queue.entries[2], eq)
  h.page.onClose()
  h.state.values.mcuId = "board-b"
  h.state.link = { id = "board-a" }
  answer(h, commit)
  eq(_G.rfsuite.session.mcu_id, "board-a", "control: old session still published")
  eq(_G.rfsuite.session.flightcount, before, "new runtime UID forbids publishing the saved count")
end)

scenario(stats, "newer scalar count", function(eq)
  local h = prepare(stats)
  edit(h)
  eq(h.page.onSave(h.ctx), true, "save starts")
  h.wakeup()
  local commit = verify(h, h.queue.entries[2], eq)
  h.page.onClose()
  local count = _G.rfsuite.session.flightcount + 1
  _G.rfsuite.session.flightcount = count
  answer(h, commit)
  eq(_G.rfsuite.session.flightcount, count, "newer flight count from another reader remains")
end)
scenario(stats, "interrupted EEPROM callback", function(eq)
  local h = prepare(stats)
  edit(h)
  local count = h.ui.config.flightcount
  eq(h.page.onSave(h.ctx), true, "save starts")
  h.wakeup()
  local commit = verify(h, h.queue.entries[2], eq)
  h.page.onClose()
  local run = assert(_G.rfsuite.tasks.savePipeline.run)
  local original = assert(run.desc.onSaved)
  local stopped = false
  run.desc.onSaved = function()
    debug.sethook(function()
      if debug.getinfo(2, "f").func == original then
        debug.sethook()
        stopped = true
        error("CPU limit", 0)
      end
    end, "", 1)
    original()
    debug.sethook()
  end
  answer(h, commit)
  debug.sethook()
  eq(stopped, true, "control: EEPROM callback interrupted")
  eq(h.pipeline.getProgress().status, "done", "stored result visible")
  eq(_G.rfsuite.session.flightcount, count, "completed result recovers the committed count without an open page")
end)

scenario(stats, "known UID with missing live link", function(eq)
  local h = prepare(stats)
  local before = _G.rfsuite.session.flightcount
  edit(h)
  eq(h.page.onSave(h.ctx), true, "save begins")
  h.wakeup()
  local commit = verify(h, h.queue.entries[2], eq)
  h.page.onClose()
  h.state.link = nil
  answer(h, commit)
  eq(_G.rfsuite.session.flightcount, before, "an absent live link cannot publish the count")
end)

-- An unidentified board is still writable on its own link. The flight count
-- may be published only while that same unidentified link is still current.
for _, swapped in ipairs({ false, true }) do
  scenario(stats, "unidentified link " .. tostring(swapped), function(eq)
    local h = prepare(stats)
    local before = _G.rfsuite.session.flightcount
    _G.rfsuite.session.mcu_id = nil
    h.state.values.mcuId = nil
    h.state.link = { up = true, cleaned = true }
    h.state.pageLink = h.state.link
    edit(h)
    local count = h.ui.config.flightcount
    eq(h.page.onSave(h.ctx), true, "save starts on unidentified link")
    h.wakeup()
    local commit = verify(h, h.queue.entries[2], eq)
    h.page.onClose()
    if swapped then h.state.link = { up = true, cleaned = true } end
    answer(h, commit)
    eq(_G.rfsuite.session.flightcount, swapped and before or count,
      "only the same unidentified link can publish the stored count")
  end)
end

-- A temporary module refusal on re-entry leaves the page unsaveable and can
-- retry when the required module becomes available.
for _, spec in ipairs(specs) do
  for _, module in ipairs({ "lib/settings_core/record_reader.lua", "app/pages/settings/common.lua" }) do
    scenario(spec, "loader refusal " .. module, function(eq)
      local h = prepare(spec)
      h.page.onClose()
      h.refuse(module)
      eq(pcall(h.page.wakeup, h.ctx), true, "closed visit tolerates refused dependency")
      eq(h.page.canSave(), false, "read unavailable cannot save")
      eq(#h.queue.entries, module == "app/pages/settings/common.lua" and 2 or 1, "no read queued before the reader is available")
      h.refuse(nil)
      h.page.wakeup(h.ctx)
      answer(h, h.queue.entries[2], spec.reply)
      eq(h.page.canSave(), true, "recovered dependency accepts complete record")
    end)
  end

  scenario(spec, "cold writer loader refusal", function(eq)
    local h = prepare(spec)
    edit(h)
    h.refuse("tasks/msp/save_pipeline.lua")
    eq(h.page.onSave(h.ctx), false, "refused cold module blocks save")
    eq(h.page.hasUnsavedChanges(), true, "cold refusal preserves edit")
    h.wakeup()
    eq(#h.queue.entries, 1, "cold refusal queues no write")
    h.refuse(nil)
    eq(h.page.onSave(h.ctx), true, "restored cold module retries save")
    h.wakeup()
    eq(h.queue.entries[2].command, h.api.writeCommand, "retry starts the correct write")
  end)

  scenario(spec, "interrupted read-back scheduling", function(eq)
    local h = prepare(spec)
    edit(h)
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakeup()
    local commit = verify(h, h.queue.entries[2], eq)
    local stopped = false
    h.ui.runtime.requestRebuild = function()
      if not stopped then stopped = true; error("CPU limit", 0) end
    end
    local completed, err = pcall(commit.processReply, commit, {})
    eq(not completed and err == "CPU limit" and stopped, true, "CPU stop after read-back queued")
    h.wakeup()
    eq(h.pipeline.getProgress().status, "done", "resumed pipeline completes")
    eq(#h.queue.entries, 5, "interrupted onDone cannot duplicate read-back")
    answer(h, h.queue.entries[5], h.queue.entries[2].payload)
    h.pipeline.dismiss()
    h.page.onReload(h.ctx)
    eq(#h.queue.entries, 6, "page can reload after interrupted completion")
  end)
end

-- Stop each real record callback at every instruction and replay. Saveability
-- implies the full UI/session record and its mirrored flight count were applied.
local function executeRead(entry, reply, stopAt)
  local steps = 0
  local ok, err = pcall(function()
    debug.sethook(function()
      steps = steps + 1
      if steps == stopAt then
        debug.sethook()
        error("CPU limit", 0)
      end
    end, "", 1)
    entry.processReply(entry, reply)
    debug.sethook()
  end)
  debug.sethook()
  return ok, err, steps
end
for _, spec in ipairs(specs) do
  local function complete(h)
    local session = _G.rfsuite.session
    local stored = session[spec.key]
    return type(stored) == "table" and payload(h, stored) == bytes(spec.reply)
      and payload(h, h.ui.config) == bytes(spec.reply)
      and (spec.key ~= "setup_controls_stats" or session.flightcount == h.ui.config.flightcount)
  end
  local control = newPage(spec)
  local ok, _, count = executeRead(assert(control.queue.entries[1]), spec.reply)
  equal(ok and control.page.canSave() and complete(control), true, spec.name .. " read-stop positive control")
  local stopped, unsafe, replayFailed = 0, 0, 0
  for stopAt = 1, count do
    local h = newPage(spec)
    local entry = assert(h.queue.entries[1])
    local delivered, err = executeRead(entry, spec.reply, stopAt)
    if not delivered then
      if err == "CPU limit" then
        stopped = stopped + 1
        if h.page.canSave() and not complete(h) then unsafe = unsafe + 1 end
        local replayed = pcall(entry.processReply, entry, spec.reply)
        if not replayed or not h.page.canSave() or not complete(h) then replayFailed = replayFailed + 1 end
      else
        replayFailed = replayFailed + 1
      end
    end
  end
  equal(stopped, count, spec.name .. " every read instruction interrupted")
  equal(unsafe, 0, spec.name .. " no partial record permitted Save")
  equal(replayFailed, 0, spec.name .. " all interrupted reads complete on replay")
  print(spec.name .. " read stop sweep: " .. stopped .. " stops")
end

print("Controls record saves: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
