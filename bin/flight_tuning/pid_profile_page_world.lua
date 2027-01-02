-- Run the real PID-profile pages and save pipeline against scripted MSP replies.
--   assert(loadfile("bin/flight_tuning/pid_profile_page_world.lua"))(pages, sweep)   pages: folder and a field of each; sweep: also stop the read's callback at every instruction
local PAGES, SWEEP = ...
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local answersProfile = dofile("bin/settings_core/profile_question.lua")
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local base = "app/pages/flight_tuning/advanced/"
local pipelinePath = "tasks/msp/save_pipeline.lua"
local function newPage(name)
  -- Module handles, the queue and the pipeline's shared state belong to one scenario.
  _G.rfsuite = { palette = {}, session = {} }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  local ticks, activeProfile = 0, 1
  function getTime() return ticks end
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/pid_profile.lua"))()
  local eeprom = assert(loadfile("src/rfsuite/tasks/msp/api/eeprom_write.lua"))()
  local queue = { entries = {} }
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  local mspState = { queue = queue, lastArmed = false }
  local modules = {
    ["ui/controls.lua"] = {},
    ["ui/loading_overlay.lua"] = {},
    ["lib/sensors.lua"] = {},
    ["lib/profile.lua"] = { getActivePidProfile = function() return activeProfile end, getLive = function() return activeProfile end },
    ["lib/api_version.lua"] = {},
    ["lib/log.lua"] = {},
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return mspState end }),
    ["tasks/events/runtime.lua"] = {},
    ["tasks/msp/api/pid_profile.lua"] = api,
    ["tasks/msp/api/status.lua"] = assert(loadfile("src/rfsuite/tasks/msp/api/status.lua"))(),
    ["tasks/msp/api/eeprom_write.lua"] = eeprom,
    ["tasks/msp/api/reboot.lua"] = {},
    ["tasks/msp/api/tx_info.lua"] = {}
  }
  function loadScript(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    if relative == pipelinePath or relative == "app/pages/settings/common.lua"
      or relative == "lib/settings_core/record_reader.lua" then
      return answersProfile(relative, assert(loadfile("src/rfsuite/" .. relative)))
    end
    assert(modules[relative], "unexpected module: " .. tostring(path))
    return function() return modules[relative] end
  end
  -- The host and page load separate instances; their public views must share the run.
  local pipeline = assert(loadfile("src/rfsuite/" .. pipelinePath))()
  -- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
  assert(loadfile("src/rfsuite/lib/require.lua"))()
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/" .. base .. name .. "/page.lua"))())
  local ui
  for i = 1, 20 do
    local key, value = debug.getupvalue(page.hasUnsavedChanges, i)
    if key == "ui" then ui = value; break end
    if not key then break end
  end
  assert(ui, "page state not found")
  local reports = {}
  local ctx = {
    requestRebuild = function() end,
    reportSave = function(report) reports[#reports + 1] = report end
  }
  local function wakeup()
    -- EdgeTX getTime() counts 10 ms ticks. Keep successful notices visible for inspection.
    ticks = ticks + 1
    pipeline.wakeup()
  end
  return { page = page, ui = ui, api = api, eeprom = eeprom, queue = queue,
    pipeline = pipeline, ctx = ctx, reports = reports, wakeup = wakeup,
    setProfile = function(value) activeProfile = value end }
end

local function answer(h, entry, bytes)
  assert(entry, "reply entry missing").processReply(entry, bytes)
  h.wakeup()
end

local function countCommand(h, command)
  local count = 0
  for _, entry in ipairs(h.queue.entries) do
    if entry.command == command then count = count + 1 end
  end
  return count
end

-- To the question for the profile, which goes ahead of the write. Returns it and the edited value.
local function saveAsked(h, field, eq)
  eq(h.pipeline.isActive(), false, "fresh pipeline is idle")
  eq(h.pipeline.hasOutcome(), false, "fresh pipeline has no outcome")
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 1, "one initial read")
  local initial = assert(h.queue.entries[1], "initial read missing")
  eq(initial.command, h.api.command, "initial PID read command")
  answer(h, initial, h.api.simulatorResponse)
  eq(h.page.canSave(), true, "initial reply permits save")
  eq(h.page.hasUnsavedChanges(), false, "initial read is clean")

  -- Number-field setters store the raw value in ui.config and set ui.dirty.
  local value = assert(h.ui.config[field], "initial field missing") + 1
  h.ui.config[field] = value
  h.ui.dirty = true
  eq(h.page.hasUnsavedChanges(), true, "field edit marks dirty")
  eq(h.page.onSave(h.ctx), true, "save accepted")
  h.wakeup()
  eq(#h.queue.entries, 2, "only the profile question queued before reply")
  local status = assert(h.queue.entries[2])
  eq(status.command, 101, "profile is checked on the controller")
  return status, value
end

local function prepare(h, field, eq)
  local status, value = saveAsked(h, field, eq)
  answer(h, status, status.simulatorResponse)
  eq(#h.queue.entries, 3, "only PID write follows the profile check")
  local write = assert(h.queue.entries[3], "PID write missing")
  eq(write.command, h.api.writeCommand, "save queues PID write")
  eq(write.isWrite, true, "PID command classified as write")
  local parsedWrite = assert(h.api.parse(write.payload))
  eq(parsedWrite[field], value, "PID payload carries edited value")
  local original = assert(h.api.parse(h.api.simulatorResponse))
  original[field] = value
  eq(table.concat(write.payload, ","), table.concat(h.api.buildWritePayload(original), ","),
    "complete PID payload preserves every unedited field")
  eq(_G.rfsuite.session.pid_profile[field], original[field] - 1, "the record in the session stays as it was read until the save is stored")
  eq(h.pipeline.isActive(), true, "host sees active page save")
  eq(h.pipeline.hasOutcome(), false, "pending write has no outcome")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "write", "pipeline is writing")
  eq(progress.saved, false, "pending write is not saved")
  eq(h.page.hasUnsavedChanges(), true, "pending write stays dirty")
  eq(#h.reports, 0, "accepted save has no immediate reportSave dialog")
end

local function expectOutcome(h, status, saved, eq)
  eq(h.pipeline.hasOutcome(), true, "pipeline exposes outcome")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "outcome", "pipeline run ended")
  eq(progress.terminal, true, "outcome is terminal")
  eq(progress.status, status, "outcome status")
  eq(progress.saved, saved, "outcome saved flag")
  local result = progress.result or {}
  eq(result.status, status, "result status")
  eq(result.saved, saved, "result saved flag")
  eq(result.reboot, false, "save requires no reboot")
  return result
end

-- The write is not read back, so the profile is asked for once more: it may have been switched right before the write.
local function askedBehind(h, eq)
  eq(#h.queue.entries, 4, "PID reply queues only the profile question")
  local status = assert(h.queue.entries[4])
  eq(status.command, 101, "profile is checked behind the write")
  eq(countCommand(h, h.eeprom.command), 0, "no EEPROM before its answer")
  answer(h, status, status.simulatorResponse)
end

local function accept(h, eq)
  answer(h, h.queue.entries[3], {})
  askedBehind(h, eq)
  eq(#h.queue.entries, 5, "its answer queues only EEPROM next")
  local commit = assert(h.queue.entries[5], "EEPROM write missing")
  eq(commit.command, h.eeprom.command, "EEPROM follows PID write")
  eq(commit.isWrite, true, "EEPROM classified as write")
  eq(h.page.hasUnsavedChanges(), true, "PID reply alone does not clear dirty")
  eq(h.pipeline.hasOutcome(), false, "PID reply alone has no outcome")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "commit", "pipeline awaits EEPROM")
  eq(progress.saved, false, "pending EEPROM is not saved")
  eq(countCommand(h, h.api.command), 1, "no read-back before EEPROM reply")

  answer(h, commit, {})
  expectOutcome(h, "done", true, eq)
  eq(h.page.hasUnsavedChanges(), false, "EEPROM reply clears dirty")
  eq(countCommand(h, h.api.writeCommand), 1, "exactly one PID write")
  eq(countCommand(h, h.eeprom.command), 1, "exactly one EEPROM write")
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 6, "successful save queues one read-back")
  eq(countCommand(h, h.api.command), 2, "initial read plus read-back")
  local readback = assert(h.queue.entries[6], "read-back missing")
  eq(readback.command, h.api.command, "read-back reads PID profile")
  eq(h.ui.runtime.readPending ~= false, true, "read-back pending")
  answer(h, readback, h.api.simulatorResponse)
  eq(h.ui.runtime.readPending, false, "read-back completes")
  eq(h.page.hasUnsavedChanges(), false, "read-back stays clean")
  eq(#h.queue.entries, 6, "read-back queues no further work")
end

local scenarios = {
  { "ACCEPT", function(h, eq) accept(h, eq) end },
  { "REFUSE", function(h, eq)
    -- errorHandler is the queue's final refusal callback. Refuse any newly queued
    -- PID retries too, with a bound so a broken retry loop becomes an assertion failure.
    local index, refused = 3, 0
    while h.queue.entries[index] and refused < 16 do
      local entry = h.queue.entries[index]
      eq(entry.command, h.api.writeCommand, "refusal path queues only PID writes")
      if entry.command ~= h.api.writeCommand then break end
      entry.errorHandler(entry, "refused")
      refused = refused + 1
      index = index + 1
      h.wakeup()
    end
    eq(refused > 0, true, "PID refusal delivered")
    eq(h.queue.entries[index], nil, "refusal leaves no unanswered work")
    local result = expectOutcome(h, "failed", false, eq)
    eq(result.step, "MSP_SET_PID_PROFILE", "failure identifies PID write")
    eq(countCommand(h, h.eeprom.command), 0, "refusal queues no EEPROM")
    eq(countCommand(h, h.api.command), 1, "refusal queues no read-back")
    eq(h.page.hasUnsavedChanges(), true, "refusal retains dirty edit")
    eq(h.ui.runtime.readPending, false, "refusal starts no read")
  end },
  { "BUSY", function(h, eq)
    local before = #h.queue.entries
    local revision = h.pipeline.getRevision()
    eq(h.page.onSave(h.ctx), false, "second save refused while active")
    h.wakeup()
    eq(#h.queue.entries, before, "second save queues nothing")
    eq(countCommand(h, h.api.writeCommand), 1, "second save queues no duplicate PID write")
    eq(h.pipeline.getRevision(), revision, "second save does not replace pipeline run")
    eq(#h.reports, 0, "busy save opens no reportSave dialog")
    accept(h, eq)
  end }
}

-- Exercise shared read state through the existing page entry points, including a visit
-- ending while a callback is pending. No UI or MSP record from the ended visit may
-- be published into the next visit.
local function verifyReadState(name, field, eq)
  local h = newPage(name)
  h.page.wakeup(h.ctx)
  local first = assert(h.queue.entries[1], "initial read missing")
  first.errorHandler(first, "refused")
  eq(h.page.canSave(), false, "failed read cannot save")
  eq(h.ui.runtime.readPending, false, "failed read clears pending")
  eq(h.ui.loading, false, "failed read clears loading")
  eq(h.ui.runtime.readFailed, true, "the failed read is said")
  h.page.onReload(h.ctx)
  answer(h, assert(h.queue.entries[2]), h.api.simulatorResponse)
  eq(h.page.canSave(), true, "reload permits save after successful read")
  h.setProfile(2)
  eq(h.page.canSave(), false, "profile change invalidates read")
  local _, reason = h.page.canSave()
  eq(reason, "profile_changed", "profile-change reason preserved")
  eq(h.page.onSave(h.ctx), false, "profile change prevents save")
  eq(countCommand(h, h.api.writeCommand), 0, "profile change queues no write")
  h.page.wakeup(h.ctx)
  answer(h, assert(h.queue.entries[3]), h.api.simulatorResponse)
  eq(h.page.canSave(), true, "read of new profile permits save")

  h.page.onReload(h.ctx)
  local abandoned = assert(h.queue.entries[4], "read to abandon missing")
  h.page.onClose()
  h.page.wakeup(h.ctx)
  local current = h.ui.runtime
  local fresh = assert(h.queue.entries[5], "new visit read missing")
  local before, progress = _G.rfsuite.session.pid_profile[field], h.ui.progress
  local stale = assert(h.api.parse(h.api.simulatorResponse))
  stale[field] = before + 1
  answer(h, abandoned, h.api.buildWritePayload(stale))
  eq(h.ui.runtime, current, "old reply cannot replace current runtime")
  eq(h.ui.runtime.readPending ~= false, true, "old reply leaves current read pending")
  eq(h.ui.loading, true, "old reply leaves current loading overlay alone")
  eq(h.ui.progress, progress, "old reply does not move current progress")
  eq(_G.rfsuite.session.pid_profile[field], before, "old reply cannot publish its record")
  abandoned.errorHandler(abandoned, "refused")
  eq(h.ui.runtime.readPending ~= false, true, "old failure leaves current read pending")
  eq(h.ui.loading, true, "old failure leaves current loading overlay alone")
  answer(h, fresh, h.api.simulatorResponse)
  eq(h.page.canSave(), true, "current reply permits save")
end

local function verifySaveVisit(name, field, eq)
  local h = newPage(name)
  prepare(h, field, eq)
  local oldWrite = assert(h.queue.entries[3])
  h.page.onClose()
  h.page.wakeup(h.ctx)
  eq(countCommand(h, h.api.command), 1, "a new visit reads only when the ended one's save is over")
  eq((h.page.getViewState(function() end)), "loading", "and shows no values before that")
  eq(h.page.canSave(), false, "nor can it be saved")
  answer(h, oldWrite, {})
  askedBehind(h, eq)
  local commit = assert(h.queue.entries[5])
  eq(commit.command, h.eeprom.command, "ended visit's accepted write still commits")
  answer(h, commit, {})
  eq(h.pipeline.getProgress().saved, true, "ended visit's save completes")
  h.page.wakeup(h.ctx)
  eq(countCommand(h, h.api.command), 2, "then the new visit reads, once")
  answer(h, assert(h.queue.entries[6]), h.api.simulatorResponse)
  h.ui.config[field] = h.ui.config[field] + 1
  h.ui.dirty = true
  h.wakeup()
  h.page.wakeup(h.ctx)
  eq(h.page.hasUnsavedChanges(), true, "old save cannot discard new visit's edit")
  eq(countCommand(h, h.api.command), 2, "nor does anything read over it")
end

-- The flight controller knows of an arming before the radio's sensor does, and says so in the answer to the question for the
-- profile: byte 7, bit 0 of MSP_STATUS.
local function verifyArmedAnswer(name, field, eq)
  local h = newPage(name)
  local status = saveAsked(h, field, eq)
  local armed = { table.unpack(status.simulatorResponse) }
  armed[7] = 1
  answer(h, status, armed)
  eq(countCommand(h, h.api.writeCommand), 0, "armed on the flight controller: no write goes out")
  eq(countCommand(h, h.eeprom.command), 0, "armed on the flight controller: no EEPROM write")
  eq(#h.queue.entries, 2, "armed on the flight controller: nothing more is asked")
  local result = expectOutcome(h, "failed", false, eq)
  eq(result.reason, "armed", "the notice says that it is armed")
  eq(h.pipeline.offersRestart(result), false, "nothing was sent, so no restart is offered")
  eq(h.page.hasUnsavedChanges(), true, "the edit stays on the page")
end

for _, spec in ipairs(PAGES) do
  for _, checkVisit in ipairs({ verifyReadState, verifySaveVisit, verifyArmedAnswer }) do
    local function eq(actual, expected, detail)
      equal(actual, expected, spec[1] .. " visit " .. detail)
    end
    local ok, err = pcall(checkVisit, spec[1], spec[2], eq)
    eq(ok, true, "visit scenario completed" .. (ok and "" or ": " .. tostring(err)))
  end
  for _, scenario in ipairs(scenarios) do
    local label = spec[1] .. " " .. scenario[1]
    local function eq(actual, expected, detail)
      equal(actual, expected, label .. " " .. detail)
    end
    -- Missing entry points or callback errors count as failures without aborting other pages.
    local ok, err = pcall(function()
      local h = newPage(spec[1])
      prepare(h, spec[2], eq)
      scenario[2](h, eq)
    end)
    eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
  end
end

if SWEEP then
-- Replay a read callback after each possible instruction-limit stop. The queue's
-- separate stopped-pass test covers its retry/stop mechanism. Here, the shared
-- record callback itself must leave a completed read only after the record is present.
local function prepareStoppedRead()
  local h = newPage("autolevel")
  h.page.wakeup(h.ctx)
  return h, assert(h.queue.entries[1], "initial read missing")
end

local function runRead(h, entry, stopAt)
  local instructions = 0
  local ok, err = pcall(function()
    debug.sethook(function()
      instructions = instructions + 1
      if instructions == stopAt then
        debug.sethook()
        error("CPU limit", 0)
      end
    end, "", 1)
    entry.processReply(entry, h.api.simulatorResponse)
    debug.sethook()
  end)
  debug.sethook()
  return ok, err, instructions
end

local control, controlEntry = prepareStoppedRead()
local completed, _, readInstructions = runRead(control, controlEntry)
equal(completed and control.page.canSave(), true, "read stop sweep positive control completes")
local stopped, unsafe, replayFailed = 0, 0, 0
for stopAt = 1, readInstructions do
  local h, entry = prepareStoppedRead()
  local ok, err = runRead(h, entry, stopAt)
  if not ok then
    if err == "CPU limit" then
      stopped = stopped + 1
      if h.page.canSave() then
        local parsed = assert(h.api.parse(h.api.simulatorResponse))
        for k, v in pairs(parsed) do
          if h.ui.config[k] ~= v then unsafe = unsafe + 1; break end
        end
      end
      local replayed = pcall(entry.processReply, entry, h.api.simulatorResponse)
      h.page.wakeup(h.ctx)
      if not replayed or not h.page.canSave() then replayFailed = replayFailed + 1 end
    else
      replayFailed = replayFailed + 1
    end
  end
end
equal(stopped, readInstructions, "every read callback instruction was interrupted")
equal(unsafe, 0, "no partial read was saveable")
equal(replayFailed, 0, "all interrupted reads complete on replay")
print("PID profile read stop sweep: " .. stopped .. " stops")
end

print("PID profile page saves: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
