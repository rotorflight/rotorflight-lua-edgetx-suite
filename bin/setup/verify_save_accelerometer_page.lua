-- Run the real Accelerometer page and save pipeline against scripted MSP replies.
--
-- Save may report the trims as saved only once the flight controller has answered the trim
-- write and the EEPROM write. A refused or unanswered write, or a refused EEPROM write, keeps
-- the edit on the page and reports a failure through the pipeline's notice.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local ACC_TRIM_READ = 240
local ACC_TRIM_WRITE = 239
local EEPROM_WRITE = 250

local pipelinePath = "tasks/msp/save_pipeline.lua"

local function newPage()
  -- Module handles, the queue and the pipeline's shared state belong to one scenario.
  _G.rfsuite = { palette = {}, session = { isConnected = true } }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  local ticks = 0
  function getTime() return ticks end
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/acc_trim.lua"))()
  local eeprom = assert(loadfile("src/rfsuite/tasks/msp/api/eeprom_write.lua"))()
  local reboot = assert(loadfile("src/rfsuite/tasks/msp/api/reboot.lua"))()
  local txInfo = assert(loadfile("src/rfsuite/tasks/msp/api/tx_info.lua"))()
  local status = assert(loadfile("src/rfsuite/tasks/msp/api/status.lua"))()
  local queue = { entries = {} }
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  function queue:clear() end
  local mspState = { queue = queue, lastArmed = false }
  local modules = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function(_, _, fallback) return fallback end end,
      failPageRead = function(ui)
        ui.loading = false
        ui.runtime.readPending = false
        ui.runtime.readComplete = false
      end,
      -- Match Common.resetPageState's teardown of the fields used by this page.
      resetPageState = function(ui)
        ui.loaded = false
        ui.dirty = false
        ui.runtime = nil
      end
    },
    ["ui/controls.lua"] = {
      STATIC_SECTION_H = 50,
      appendStaticSectionHeader = function() end,
      appendNumberField = function(_, _, _, _, _, options)
        return 30, options
      end
    },
    ["ui/loading_overlay.lua"] = { append = function() end, appendNotice = function() end },
    ["ui/confirm_dialog.lua"] = { show = function() end },
    ["app/pages/setup/accelerometer/calibration.lua"] = {},
    ["lib/log.lua"] = {},
    ["tasks/msp/runtime.lua"] = { getState = function() return mspState end },
    ["tasks/events/runtime.lua"] = {},
    ["tasks/msp/api/acc_trim.lua"] = api,
    ["tasks/msp/api/status.lua"] = status,
    ["tasks/msp/api/eeprom_write.lua"] = eeprom,
    ["tasks/msp/api/reboot.lua"] = reboot,
    ["tasks/msp/api/tx_info.lua"] = txInfo
  }
  function loadScript(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    if relative == pipelinePath then
      return assert(loadfile("src/rfsuite/" .. relative))
    end
    assert(modules[relative], "unexpected module: " .. tostring(path))
    return function() return modules[relative] end
  end
  -- The host and page load separate instances; their public views must share the run.
  local pipeline = assert(loadfile("src/rfsuite/" .. pipelinePath))()
  local page = assert(loadfile("src/rfsuite/app/pages/setup/accelerometer/page.lua"))()
  local ui
  for i = 1, 40 do
    local key, value = debug.getupvalue(page.hasUnsavedChanges, i)
    if key == "ui" then ui = value; break end
    if not key then break end
  end
  assert(ui, "page state not found")
  local reports = {}
  local ctx = {
    children = {}, x = 0, y = 0, w = 480, h = 272,
    requestRebuild = function() end,
    reportSave = function(report) reports[#reports + 1] = report end
  }
  local h = { page = page, ui = ui, api = api, eeprom = eeprom, queue = queue,
    mspState = mspState, pipeline = pipeline, ctx = ctx, reports = reports,
    session = _G.rfsuite.session }
  function h.wakeup(step)
    -- EdgeTX getTime() counts 10 ms ticks. Keep successful notices visible for inspection.
    ticks = ticks + (step or 1)
    pipeline.wakeup()
  end
  return h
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

local function lastEntry(h, command)
  for i = #h.queue.entries, 1, -1 do
    if h.queue.entries[i].command == command then return h.queue.entries[i] end
  end
  return nil
end

local function okReports(h)
  local count = 0
  for _, report in ipairs(h.reports) do
    if report.ok == true then count = count + 1 end
  end
  return count
end

-- Open the page, answer its read with roll 5 / pitch -3, edit roll to 12 and press Save.
local function prepare(h, eq)
  eq(h.pipeline.isActive(), false, "fresh pipeline is idle")
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 1, "page open queues one read")
  local read = assert(h.queue.entries[1], "initial read missing")
  eq(read.command, ACC_TRIM_READ, "initial read is MSP_ACC_TRIM")
  eq(h.page.canSave(), false, "pending read prevents save")
  answer(h, read, h.api.buildWritePayload({ roll = 5, pitch = -3 }))
  eq(h.page.canSave(), true, "answered read permits save")
  eq(h.ui.config.roll, 5, "read roll")
  eq(h.ui.config.pitch, -3, "read pitch")
  eq(h.page.hasUnsavedChanges(), false, "read is clean")

  h.ui.config.roll = 12
  h.ui.dirty = true
  eq(h.page.hasUnsavedChanges(), true, "edit marks dirty")

  eq(h.page.onSave(h.ctx), true, "save accepted")
  h.wakeup()
  eq(countCommand(h, ACC_TRIM_WRITE), 1, "save queues the trim write")
  eq(countCommand(h, EEPROM_WRITE), 0, "no EEPROM write before the trim write is answered")
  local write = assert(lastEntry(h, ACC_TRIM_WRITE), "trim write missing")
  eq(write.isWrite, true, "trim write classified as write")
  local parsed = h.api.parse(write.payload) or {}
  eq(parsed.roll, 12, "trim write carries the edited roll")
  eq(parsed.pitch, -3, "trim write carries the unchanged pitch")
  eq(h.pipeline.isActive(), true, "host sees an active save")
  eq(okReports(h), 0, "a queued write is not reported as saved")
  eq(h.page.hasUnsavedChanges(), true, "a queued write keeps the page dirty")
  return write
end

local function expectOutcome(h, status, saved, eq)
  eq(h.pipeline.hasOutcome(), true, "pipeline exposes an outcome")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "outcome", "pipeline run ended")
  eq(progress.status, status, "outcome status")
  eq(progress.saved, saved, "outcome saved flag")
  local result = progress.result or {}
  eq(result.reboot, false, "an accelerometer save does not restart the flight controller")
  return result
end

local function awaitCommit(h, write, eq)
  answer(h, write, {})
  eq(countCommand(h, EEPROM_WRITE), 1, "trim reply queues the EEPROM write")
  local commit = assert(lastEntry(h, EEPROM_WRITE), "EEPROM write missing")
  eq(commit.isWrite, true, "EEPROM write classified as write")
  eq(h.pipeline.hasOutcome(), false, "trim reply alone has no outcome")
  eq(okReports(h), 0, "trim reply alone is not reported as saved")
  if not h.closed then
    eq(h.page.hasUnsavedChanges(), true, "trim reply alone keeps the page dirty")
  end
  return commit
end

local function failed(h, eq, status)
  local result = expectOutcome(h, status, false, eq)
  eq(okReports(h), 0, "a failed save is never reported as saved")
  eq(h.page.hasUnsavedChanges(), true, "a failed save keeps the page dirty")
  eq(h.ui.config.roll, 12, "a failed save keeps the edit")
  eq(countCommand(h, ACC_TRIM_READ), 1, "a failed save reads nothing back over the edit")
  eq(h.page.onReload(h.ctx), true, "Reload works again after a failed save")
  eq(countCommand(h, ACC_TRIM_READ), 2, "Reload after a failed save reads again")
  return result
end

local function accept(h, write, eq)
  local commit = awaitCommit(h, write, eq)
  answer(h, commit, {})
  expectOutcome(h, "done", true, eq)
  eq(countCommand(h, ACC_TRIM_WRITE), 1, "exactly one trim write")
  eq(countCommand(h, EEPROM_WRITE), 1, "exactly one EEPROM write")
  eq(#h.reports, 0, "success uses the pipeline's notice rather than reportSave")
  if h.closed then
    eq(countCommand(h, ACC_TRIM_READ), 1, "a page left during the save reads nothing back")
  else
    eq(h.page.hasUnsavedChanges(), false, "the answered EEPROM write clears dirty")
    eq(countCommand(h, ACC_TRIM_READ), 2, "the saved trims are read back")
    local readBack = assert(lastEntry(h, ACC_TRIM_READ), "read-back missing")
    answer(h, readBack, h.api.buildWritePayload({ roll = 12, pitch = -3 }))
    eq(h.ui.config.roll, 12, "read-back shows the saved roll")
    eq(h.session.setup_accelerometer and h.session.setup_accelerometer.roll, 12,
      "read-back updates the session copy")
    eq(h.page.hasUnsavedChanges(), false, "read-back leaves the page clean")
  end
end

local scenarios = {
  { "ACCEPT", function(h, eq, write) accept(h, write, eq) end },
  { "REFUSE", function(h, eq, write)
    write.errorHandler(write, "refused")
    h.wakeup()
    local result = failed(h, eq, "failed")
    eq(result.step, "MSP_SET_ACC_TRIM", "failure names the refused trim write")
    eq(result.sentAny, false, "a refused trim write was not taken")
    eq(countCommand(h, EEPROM_WRITE), 0, "a refused trim write queues no EEPROM write")
  end },
  { "REFUSE_COMMIT", function(h, eq, write)
    local commit = awaitCommit(h, write, eq)
    commit.errorHandler(commit, "refused")
    h.wakeup()
    local result = failed(h, eq, "failed")
    eq(result.step, "commit", "failure names the EEPROM write")
    eq(result.sentAny, true, "the trim write was taken before the EEPROM write failed")
    eq(countCommand(h, ACC_TRIM_WRITE), 1, "a refused EEPROM write does not repeat the trim write")
  end },
  { "UNANSWERED", function(h, eq, write)
    -- The link drops after the write was sent: neither a reply nor the queue's give-up arrives.
    write.__sentAt = 1
    h.wakeup(3100)
    failed(h, eq, "timeout")
    eq(countCommand(h, EEPROM_WRITE), 0, "an unanswered trim write queues no EEPROM write")
  end },
  { "BUSY", function(h, eq, write)
    eq(h.page.onSave(h.ctx), false, "second save refused while one runs")
    eq(h.page.onReload(h.ctx), true, "Reload during a save is accepted as a no-op")
    eq(h.page.onStar(h.ctx), false, "calibration refused while a save runs")
    h.wakeup()
    eq(countCommand(h, ACC_TRIM_WRITE), 1, "second save queues no duplicate trim write")
    eq(countCommand(h, ACC_TRIM_READ), 1, "Reload during a save reads nothing")
    eq(okReports(h), 0, "busy save is not reported as saved")
    accept(h, write, eq)
  end },
  { "ACCEPT_CLOSED", function(h, eq, write)
    -- Leaving the page releases its runtime and module handles while the writes are on the wire.
    h.page.onClose()
    h.closed = true
    eq(h.ui.runtime, nil, "close releases the page runtime")
    eq(h.pipeline.isActive(), true, "close does not cancel the save")
    accept(h, write, eq)
    -- The page opens again and works: it reads the trims and can save.
    h.closed = false
    h.page.wakeup(h.ctx)
    eq(countCommand(h, ACC_TRIM_READ), 2, "the page reads again on the next visit")
    answer(h, lastEntry(h, ACC_TRIM_READ), h.api.buildWritePayload({ roll = 12, pitch = -3 }))
    eq(h.page.canSave(), true, "the next visit can save")
  end }
}

for _, scenario in ipairs(scenarios) do
  local label = "accelerometer " .. scenario[1]
  local function eq(actual, expected, detail)
    equal(actual, expected, label .. " " .. detail)
  end
  -- Missing entry points or callback errors count as failures without aborting other scenarios.
  local ok, err = pcall(function()
    local h = newPage()
    local write = prepare(h, eq)
    scenario[2](h, eq, write)
  end)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

print("Accelerometer page saves: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
