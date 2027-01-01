-- Drive the actual basic profile pages and save pipeline through recorded MSP replies.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then failures = failures + 1; print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual)) end
end
local specs = {
  { name = "pids", api = "pid_tuning", key = "pid_tuning", field = "pid_0_P", sensor = "getActivePidProfile" },
  { name = "rates", api = "rc_tuning", key = "rc_tuning", field = "rcRates_1", sensor = "getActiveRateProfile" }
}
local source = "src/rfsuite/"
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local answersProfile = dofile("bin/settings_core/profile_question.lua")
local function newPage(spec)
  _G.rfsuite = { palette = {}, session = {}, paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local ticks, profile = 0, 1
  function getTime() return ticks end
  local queue = { entries = {} }
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  function queue:clear() end
  local state = { queue = queue, lastArmed = false, lastConnected = true, link = { up = true, cleaned = true }, values = {} }
  local accepted = {}
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/armed.lua"] = { isArmed = function() return false end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["lib/profile.lua"] = { [spec.sensor] = function() return profile end, getLive = function() return profile end },
    ["lib/sensors.lua"] = {}, ["ui/controls.lua"] = {}, ["ui/loading_overlay.lua"] = { append = function() end }
  }
  local pipeline, refused
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == refused then return nil end
    if relative == "tasks/msp/save_pipeline.lua" and pipeline then return function() return pipeline end end
    if stubs[relative] == false then return nil end
    if stubs[relative] then return function() return stubs[relative] end end
    return answersProfile(relative, assert(loadfile(source .. relative)))
  end
  pipeline = assert(loadfile(source .. "tasks/msp/save_pipeline.lua"))()
  -- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
  assert(loadfile("src/rfsuite/lib/require.lua"))()
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/flight_tuning/" .. spec.name .. "/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui, "basic profile page UI missing")
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() end, reportSave = function() end }
  local api = assert(loadfile(source .. "tasks/msp/api/" .. spec.api .. ".lua"))()
  page.wakeup(ctx)
  return { page = page, ui = ui, api = api, queue = queue, state = state, pipeline = pipeline, ctx = ctx,
    accepted = accepted, spec = spec, wakeup = function() ticks = ticks + 1; pipeline.wakeup() end,
    setProfile = function(n) profile = n end, refuse = function(module)
      refused = module
      -- Held already, it would not be asked for.
      if module then _G.rfsuite.clearModule(module) end
    end,
    editor = function()
      ctx.children = {}; page.build(ctx)
      for _, node in ipairs(ctx.children) do if node.type == "numberEdit" then return node end end
      error("basic profile page did not build an editor")
    end }
end
local function answer(h, entry, reply)
  assert(entry, "queued message missing").processReply(entry, reply or {})
  h.wakeup()
end
local function admit(h, eq)
  local status = assert(h.queue.entries[2])
  eq(status.command, 101, "save asks the controller for the active profile")
  answer(h, status, status.simulatorResponse)
  return assert(h.queue.entries[3], "profile write missing")
end
local function verify(h, eq)
  local write = admit(h, eq)
  answer(h, write)
  local status = assert(h.queue.entries[4])
  eq(status.command, 101, "save checks the profile again after the write")
  answer(h, status, status.simulatorResponse)
  local read = assert(h.queue.entries[5])
  eq(read.command, h.api.command, "save verifies the written record")
  answer(h, read, write.payload)
  local commit = assert(h.queue.entries[6])
  eq(commit.command, 250, "EEPROM follows verified record")
  return commit
end
local function bytes(t) return table.concat(t, ",") end
local function payload(h, record) return bytes(h.api.buildWritePayload(record)) end
local function prepare(spec)
  local h = newPage(spec)
  answer(h, h.queue.entries[1], h.api.simulatorResponse)
  return h
end
local function edit(h) h.ui.config[h.spec.field] = h.ui.config[h.spec.field] + 1; h.ui.dirty = true end
local function scenario(spec, name, test)
  local function eq(a, b, label) equal(a, b, spec.name .. " " .. name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end
for _, spec in ipairs(specs) do
  scenario(spec, "accepted record", function(eq)
    local h = newPage(spec)
    local read = assert(h.queue.entries[1])
    eq(read.timeout, 5, "five second read timeout")
    local short = { table.unpack(h.api.simulatorResponse, 1, #h.api.simulatorResponse - 1) }
    answer(h, read, short)
    eq(h.page.canSave(), false, "short record cannot save")
    eq(#h.accepted, 0, "short record cannot renew read provenance")
    answer(h, read, h.api.simulatorResponse)
    eq(h.page.canSave(), false, "failed request remains retired")
    h.page.onReload(h.ctx)
    local fresh = assert(h.queue.entries[2]); answer(h, fresh, h.api.simulatorResponse)
    eq(h.page.canSave(), true, "complete reply can save")
    eq(h.accepted[1], fresh, "complete reply accepted for its own request")
    eq(_G.rfsuite.session[spec.key], h.ui.runtime.record, "the session keeps the record the page was read from")
  end)

  scenario(spec, "captured profile", function(eq)
    local h = newPage(spec)
    local first = assert(h.queue.entries[1])
    h.setProfile(2)
    answer(h, first, h.api.simulatorResponse)
    eq(h.page.canSave(), false, "a reply to the old profile's question is not taken")
    eq(_G.rfsuite.session[spec.key], nil, "nor kept as the new one's record")
    h.page.wakeup(h.ctx)
    answer(h, h.queue.entries[2], h.api.simulatorResponse)
    eq(h.ui.runtime.readProfile, 2, "new record bound to requested profile")
    eq(h.page.canSave(), true, "new profile read permits Save")
  end)

  scenario(spec, "newer same visit read", function(eq)
    local h = prepare(spec)
    local old = h.queue.entries[1]
    h.page.onReload(h.ctx)
    local fresh = assert(h.queue.entries[2])
    local updated = assert(h.api.parse(h.api.simulatorResponse))
    updated[spec.field] = updated[spec.field] + 9
    answer(h, fresh, h.api.buildWritePayload(updated))
    local sessionRecord = _G.rfsuite.session[spec.key]
    answer(h, old, h.api.simulatorResponse)
    eq(_G.rfsuite.session[spec.key], sessionRecord, "old reply cannot replace accepted record reference")
    eq(h.ui.config[spec.field], updated[spec.field], "old reply cannot overwrite newer screen")
    old.errorHandler(old, "refused")
    eq(h.page.canSave(), true, "old failure cannot invalidate newer read")
  end)

  scenario(spec, "old save", function(eq)
    local h = prepare(spec); edit(h)
    eq(h.page.onSave(h.ctx), true, "old visit save starts")
    h.wakeup(); local commit = verify(h, eq)
    h.page.onClose(); h.page.wakeup(h.ctx)
    eq(#h.queue.entries, 6, "a new visit reads only when the ended one's save is over")
    answer(h, commit)
    eq(h.pipeline.getProgress().status, "done", "old visit commits")
    h.page.wakeup(h.ctx)
    answer(h, assert(h.queue.entries[7]), h.api.simulatorResponse)
    edit(h)
    h.wakeup(); h.page.wakeup(h.ctx)
    eq(h.ui.dirty, true, "old visit cannot clear current edit")
    eq(#h.queue.entries, 7, "old visit queues no new-visit refresh")
  end)

  scenario(spec, "retained setter during save", function(eq)
    local h = prepare(spec); local editor = h.editor(); edit(h)
    local before = h.ui.config[spec.field]
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakeup(); editor.set(editor.get() + 5)
    eq(h.ui.config[spec.field], before, "retained editor cannot change captured payload")
  end)

  scenario(spec, "retained setter after newer read", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.page.onReload(h.ctx)
    answer(h, h.queue.entries[2], h.api.simulatorResponse)
    local before = h.ui.config[spec.field]
    editor.set(editor.get() + 5)
    eq(h.ui.config[spec.field], before, "older editor cannot change newer read")
    eq(h.ui.dirty, false, "older editor does not mark new read dirty")
  end)

  scenario(spec, "retained setter after close", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.page.onClose(); h.page.wakeup(h.ctx)
    answer(h, h.queue.entries[2], h.api.simulatorResponse)
    local before = h.ui.config[spec.field]; editor.set(editor.get() + 5)
    eq(h.ui.config[spec.field], before, "closed visit editor cannot change current read")
    eq(h.ui.dirty, false, "closed visit editor cannot mark read dirty")
  end)

  scenario(spec, "retained setter when profile changes", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.setProfile(2)
    local before = h.ui.config[spec.field]; editor.set(editor.get() + 5)
    eq(h.ui.config[spec.field], before, "old profile editor cannot change after live switch")
    eq(h.ui.dirty, false, "old profile editor cannot mark mismatched read dirty")
  end)

  scenario(spec, "retained setter armed", function(eq)
    local h = prepare(spec); local editor = h.editor(); h.state.lastArmed = true
    local before = h.ui.config[spec.field]; editor.set(editor.get() + 5)
    eq(h.ui.config[spec.field], before, "armed editor cannot change read")
    eq(h.ui.dirty, false, "armed editor cannot mark read dirty")
  end)

  scenario(spec, "mixed read ownership", function(eq)
    local h = newPage(spec); local read = assert(h.queue.entries[1])
    _G.rfsuite.session.mcu_id = "board-a"; h.state.values.mcuId = "board-a"; h.state.link.id = "board-a"
    h.state.pageVisit = { link = h.state.link }
    read.__pageVisit, read.__for, read.__pageReadId = h.state.pageVisit, h.state.link, "board-a"
    answer(h, read, h.api.simulatorResponse)
    local record = _G.rfsuite.session[spec.key]
    local expected = payload(h, record)
    local changed = assert(h.api.parse(h.api.simulatorResponse)); changed[spec.field] = changed[spec.field] + 9
    h.state.values.mcuId = "board-b"
    answer(h, read, h.api.buildWritePayload(changed))
    eq(_G.rfsuite.session[spec.key], record, "mixed UID cannot replace published record")
    eq(payload(h, record), expected, "mixed UID cannot overwrite published bytes")
    eq(payload(h, h.ui.runtime.record), expected, "nor what the page would save")
  end)
end

scenario(specs[1], "raw PID clamp and replacement", function(eq)
  local h = newPage(specs[1]); _G.rfsuite.session.pid_tuning = { extra = true }
  local raw = assert(h.api.parse(h.api.simulatorResponse)); raw.pid_0_P = 1300
  answer(h, h.queue.entries[1], h.api.buildWritePayload(raw))
  eq(h.ui.config.pid_0_P, 1000, "PID editor preserves the declared 0..1000 clamp")
  eq(_G.rfsuite.session.pid_tuning.extra, nil, "complete PID record replaces legacy extras")
  eq(_G.rfsuite.session.pid_tuning.pid_0_P, 1300, "record retains accepted raw PID bytes until Save")
  eq(h.page.onSave(h.ctx), true, "Save starts")
  h.wakeup()
  eq(h.api.parse(admit(h, eq).payload).pid_0_P, 1000, "PID wire payload preserves existing clamp")
end)
scenario(specs[2], "disconnected read", function(eq)
  local h = prepare(specs[2]); h.state.lastConnected = false
  h.page.onReload(h.ctx)
  eq(#h.queue.entries, 1, "disconnected Rates does not queue a read")
  eq(h.page.canSave(), false, "disconnected read invalidates readiness")
  h.state.lastConnected = true
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 2, "and it goes out once there is a link")
end)
scenario(specs[1], "live PID editor", function(eq)
  local h = prepare(specs[1]); local editor = h.editor()
  editor.set(1300)
  eq(h.ui.config.pid_0_P, 1000, "current editor clamps the raw gain")
  eq(h.ui.dirty, true, "current editor marks the record dirty")
end)
scenario(specs[2], "polar edits preserve hidden bytes", function(eq)
  local h = newPage(specs[2]); local raw = assert(h.api.parse(h.api.simulatorResponse))
  raw.cyclic_polarity = 1; raw.rcRates_1 = 123; raw.rcRates_2 = 30; raw.rcRates_4 = 55
  answer(h, h.queue.entries[1], h.api.buildWritePayload(raw))
  local editor = h.editor()
  eq(editor.get(), 30, "polar cyclic editor reads pitch curve")
  eq(editor.display(editor.get()), "300", "Actual rate displays ten times raw units")
  editor.set(300)
  eq(h.ui.config.rcRates_2, 200, "current editor clamps raw rate")
  eq(h.ui.config.rcRates_1, 123, "unowned roll curve remains unchanged")
  eq(h.page.onSave(h.ctx), true, "polar edit can save")
  h.wakeup()
  local sent = assert(h.api.parse(admit(h, eq).payload))
  eq(sent.rcRates_2, 200, "edited pitch rate on wire")
  eq(sent.rcRates_1, 123, "hidden roll rate on wire")
  eq(sent.rcRates_4, 55, "unedited odd collective byte retained")
end)

-- A stopped completion may already have queued the read-back. The retired
-- save callback must not queue a duplicate or clear a more recent edit.
for _, spec in ipairs(specs) do
  scenario(spec, "interrupted read-back scheduling", function(eq)
    local h = prepare(spec); edit(h)
    eq(h.page.onSave(h.ctx), true, "save starts")
    h.wakeup(); local commit = verify(h, eq)
    local stopped = false
    h.ui.runtime.requestRebuild = function()
      if not stopped then stopped = true; error("CPU limit", 0) end
    end
    local completed, err = pcall(commit.processReply, commit, {})
    eq(not completed and err == "CPU limit" and stopped, true, "CPU stop in the page's callback")
    h.page.wakeup(h.ctx)
    eq(#h.queue.entries, 6, "nothing is read before the stopped callback has come through")
    h.wakeup()
    h.page.wakeup(h.ctx)
    local readback = assert(h.queue.entries[7])
    readback.processReply(readback, h.queue.entries[3].payload)
    eq(h.page.canSave(), true, "read-back makes new record saveable")
    h.wakeup()
    eq(h.pipeline.getProgress().status, "done", "resumed pipeline completes")
    eq(#h.queue.entries, 7, "interrupted callback cannot duplicate completed read-back")
    h.page.onReload(h.ctx)
    eq(#h.queue.entries, 7, "visible save result holds Reload")
    eq(h.pipeline.dismiss(), true, "stored result can be dismissed")
    h.page.onReload(h.ctx)
    eq(#h.queue.entries, 8, "page can reload after interrupted completion and dismissal")
  end)
  for _, module in ipairs({ "lib/settings_core/record_reader.lua", "app/pages/settings/common.lua" }) do
    scenario(spec, "loader refusal " .. module, function(eq)
      local h = prepare(spec); h.page.onClose(); h.refuse(module)
      eq(pcall(h.page.wakeup, h.ctx), true, "closed visit tolerates refused dependency")
      eq(pcall(h.page.build, h.ctx), true, "build tolerates refused dependency")
      eq(h.page.canSave(), false, "read unavailable cannot save")
      eq(#h.queue.entries, module == "app/pages/settings/common.lua" and 2 or 1, "no read queued before the reader is available")
      h.refuse(nil); h.page.wakeup(h.ctx)
      answer(h, h.queue.entries[2], h.api.simulatorResponse)
      eq(h.page.canSave(), true, "recovered dependency accepts complete record")
    end)
  end
end

-- Stop each instruction of the actual record reply and replay it. Saveability
-- implies the whole record, UI bytes and the accepted request.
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
  local function complete(h, entry)
    local session = _G.rfsuite.session
    local stored = session[spec.key]
    local reply = bytes(h.api.simulatorResponse)
    return type(stored) == "table" and payload(h, stored) == reply
      and h.ui.runtime.record == stored and payload(h, h.ui.config) == reply
      and h.accepted[#h.accepted] == entry
  end
  local control = newPage(spec)
  local entry = assert(control.queue.entries[1])
  local ok, _, count = executeRead(entry, control.api.simulatorResponse)
  equal(ok and control.page.canSave() and complete(control, entry), true, spec.name .. " read-stop positive control")
  local stopped, unsafe, replayFailed = 0, 0, 0
  for stopAt = 1, count do
    local h = newPage(spec)
    local read = assert(h.queue.entries[1])
    local delivered, err = executeRead(read, h.api.simulatorResponse, stopAt)
    if not delivered then
      if err == "CPU limit" then
        stopped = stopped + 1
        if h.page.canSave() and not complete(h, read) then unsafe = unsafe + 1 end
        local replayed = pcall(read.processReply, read, h.api.simulatorResponse)
        h.page.wakeup(h.ctx)
        if not replayed or not h.page.canSave() or not complete(h, read) then replayFailed = replayFailed + 1 end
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

print("Basic profile record saves: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
