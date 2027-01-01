-- Run the real Telemetry page and save pipeline against scripted MSP replies.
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

local function copyBuffer(bytes)
  local copy = {}
  for i = 1, #bytes do copy[i] = bytes[i] end
  return copy
end

local function equalTable(actual, expected, eq, label)
  eq(type(actual), "table", label .. " is a table")
  if type(actual) ~= "table" then return end
  for key, value in pairs(expected) do
    if type(value) == "table" then
      equalTable(actual[key], value, eq, label .. "." .. tostring(key))
    else
      eq(actual[key], value, label .. "." .. tostring(key))
    end
  end
  for key in pairs(actual) do
    eq(expected[key] ~= nil, true, label .. " has no extra key " .. tostring(key))
  end
end

local pipelinePath = "tasks/msp/save_pipeline.lua"
local function newPage()
  -- Module handles, the queue and the pipeline's shared state belong to one scenario.
  _G.rfsuite = { palette = {}, session = {} }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  local ticks = 0
  function getTime() return ticks end
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/telemetry_config.lua"))()
  local rx = assert(loadfile("src/rfsuite/tasks/msp/api/rx_config.lua"))()
  local eeprom = assert(loadfile("src/rfsuite/tasks/msp/api/eeprom_write.lua"))()
  local reboot = assert(loadfile("src/rfsuite/tasks/msp/api/reboot.lua"))()
  local txInfo = assert(loadfile("src/rfsuite/tasks/msp/api/tx_info.lua"))()
  local queue = { entries = {} }
  local link = {up = true, cleaned = true}
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  local mspState = { queue = queue, lastArmed = false, link = link, values = {}, lastConnected = true }
  local modules = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function(_, _, fallback) return fallback end end,
      createFormRuntime = function() return {} end,
      -- Match Common.resetPageState's teardown of the fields used by this page.
      resetPageState = function(ui)
        ui.loaded = false
        ui.dirty = false
        ui.runtime = nil
      end
    },
    ["ui/controls.lua"] = {
      appendStaticSectionHeader = function() end,
      appendRadioSwitch = function() return 30 end
    },
    ["ui/loading_overlay.lua"] = { append = function() end },
    ["ui/confirm_dialog.lua"] = {},
    ["lib/api_version.lua"] = assert(loadfile("src/rfsuite/lib/api_version.lua"))(),
    ["lib/log.lua"] = {},
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return mspState end, linkNow = function() return link end,
      completePageRead = function(message) mspState.acceptedMessage = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["tasks/msp/api/telemetry_config.lua"] = api,
    ["tasks/msp/api/rx_config.lua"] = rx,
    ["tasks/msp/api/eeprom_write.lua"] = eeprom,
    ["tasks/msp/api/reboot.lua"] = reboot,
    ["tasks/msp/api/tx_info.lua"] = txInfo
  }
  function loadScript(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    if relative == pipelinePath or relative == "lib/settings_core/record_reader.lua" then
      return assert(loadfile("src/rfsuite/" .. relative))
    end
    assert(modules[relative], "unexpected module: " .. tostring(path))
    return function() return modules[relative] end
  end
  -- The host and page load separate instances; their public views must share the run.
  local pipeline = assert(loadfile("src/rfsuite/" .. pipelinePath))()
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/setup/telemetry/page.lua"))())
  local ui
  for i = 1, 20 do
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
  local function wakeup()
    -- EdgeTX getTime() counts 10 ms ticks. Keep successful notices visible for inspection.
    ticks = ticks + 1
    pipeline.wakeup()
  end
  return { page = page, ui = ui, api = api, rx = rx, eeprom = eeprom, reboot = reboot,
    txInfo = txInfo, queue = queue,
    pipeline = pipeline, ctx = ctx, reports = reports, wakeup = wakeup,
    session = _G.rfsuite.session, state = mspState }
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

local function unchangedSession(h, eq)
  eq(h.session.telemetry_config, h.originalConfig, "session keeps initial config object")
  equalTable(h.session.telemetry_config, h.initialConfig, eq, "session retains initial values")
  equalTable(h.session.rx_config, h.initialRx, eq, "session retains receiver values")
end

local function prepare(h, eq)
  eq(h.pipeline.isActive(), false, "fresh pipeline is idle")
  eq(h.pipeline.hasOutcome(), false, "fresh pipeline has no outcome")
  -- The first visit starts the ordered read sequence. The accepted read creates the real setters.
  h.ui.group = "battery"
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 1, "one initial read before telemetry reply")
  local telemetryRead = assert(h.queue.entries[1], "initial telemetry read missing")
  eq(telemetryRead.command, h.api.command, "initial telemetry read command")
  eq(telemetryRead.simulatorResponse, h.api.simulatorResponse, "telemetry read uses API fixture")
  eq(h.page.canSave(), false, "pending initial reads prevent save")

  -- canSave requires all 40 slots (52 bytes), and the telemetry simulator fixture carries
  -- them; the page gets a private copy so the fixture itself stays untouched.
  h.initial = copyBuffer(h.api.simulatorResponse)
  eq(#h.initial, 52, "telemetry fixture carries every slot")
  h.initialConfig = assert(h.api.parse(h.initial))
  h.initialRx = assert(h.rx.parse(h.rx.simulatorResponse))
  answer(h, telemetryRead, h.initial)
  eq(h.page.canSave(), false, "telemetry reply alone does not permit save")
  eq(type(h.ui.runtime.readPending), "table", "receiver reply still pending")
  h.page.wakeup(h.ctx)
  eq(#h.queue.entries, 2, "accepted telemetry read admits exactly one receiver read")
  local rxRead = assert(h.queue.entries[2], "initial receiver read missing")
  eq(rxRead.command, h.rx.command, "initial receiver read command")
  eq(rxRead.simulatorResponse, h.rx.simulatorResponse, "receiver read uses API fixture")
  answer(h, rxRead, h.rx.simulatorResponse)
  eq(h.page.canSave(), true, "both initial replies permit save")
  eq(h.ui.runtime.readPending, false, "initial reads completed")
  eq(h.page.hasUnsavedChanges(), false, "initial read is clean")
  h.originalConfig = h.session.telemetry_config
  unchangedSession(h, eq)

  h.ctx.children = {}
  h.page.build(h.ctx)

  -- Replace Battery Voltage with Cell Voltage through the page's actual switch setters.
  -- The new sensor fills the freed first slot; every other byte must stay unchanged.
  eq(h.ui.config[3], true, "Battery Voltage initially enabled")
  eq(h.ui.config[8], false, "Cell Voltage initially disabled")
  assert(h.ui.runtime.boolSetters[3], "Battery Voltage setter missing")(false)
  assert(h.ui.runtime.boolSetters[8], "Cell Voltage setter missing")(true)
  eq(h.ui.config[3], false, "switch disables Battery Voltage")
  eq(h.ui.config[8], true, "switch enables Cell Voltage")
  eq(h.page.hasUnsavedChanges(), true, "field edit marks dirty")
  h.expected = copyBuffer(h.initial)
  h.expected[13] = 8
  h.expectedConfig = assert(h.api.parse(h.expected))

  eq(h.page.onSave(h.ctx), true, "save accepted")
  h.wakeup()
  eq(#h.queue.entries, 3, "only telemetry write queued before reply")
  local write = assert(h.queue.entries[3], "telemetry write missing")
  eq(write.command, h.api.writeCommand, "save queues telemetry write")
  eq(write.isWrite, true, "telemetry command classified as write")
  equalTable(write.payload, h.expected, eq, "telemetry payload carries edited slots")
  equalTable(h.api.parse(write.payload), h.expectedConfig, eq, "parsed write values")
  eq(h.pipeline.isActive(), true, "host sees active page save")
  eq(h.pipeline.hasOutcome(), false, "pending write has no outcome")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "write", "pipeline is writing")
  eq(progress.saved, false, "pending write is not saved")
  eq(h.page.hasUnsavedChanges(), true, "pending write stays dirty")
  eq(#h.reports, 0, "accepted save has no immediate reportSave dialog")
  unchangedSession(h, eq)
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
  eq(result.reboot, true, "a telemetry save restarts the flight controller")
  return result
end

local function expectNoReadback(h, eq)
  eq(countCommand(h, h.api.command), 1, "no telemetry read-back")
  eq(countCommand(h, h.rx.command), 1, "no receiver read-back")
  eq(countCommand(h, h.rx.writeCommand), 0, "save does not write receiver config")
end

local function awaitCommit(h, eq)
  answer(h, h.queue.entries[3], {})
  eq(#h.queue.entries, 4, "telemetry reply queues only EEPROM next")
  local commit = assert(h.queue.entries[4], "EEPROM write missing")
  eq(commit.command, h.eeprom.command, "EEPROM follows telemetry write")
  eq(commit.isWrite, true, "EEPROM classified as write")
  if not h.closed then
    eq(h.page.hasUnsavedChanges(), true, "telemetry reply alone does not clear dirty")
  end
  unchangedSession(h, eq)
  eq(h.pipeline.hasOutcome(), false, "telemetry reply alone has no outcome")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "commit", "pipeline awaits EEPROM")
  eq(progress.saved, false, "pending EEPROM is not saved")
  expectNoReadback(h, eq)
  return commit
end

local function acceptReboot(h, eq)
  -- After the EEPROM write the pipeline checks the RTC flag, restarts the board and waits
  -- for it to answer again; only then is the save done.
  eq(h.pipeline.hasOutcome(), false, "EEPROM reply waits for the restart")
  local progress = h.pipeline.getProgress() or {}
  eq(progress.phase, "preflight", "the restart starts with an RTC check")
  eq(progress.saved, true, "the restart starts only after the settings are stored")
  local preflight = assert(h.queue.entries[5], "preflight read missing")
  eq(preflight.command, h.txInfo.command, "preflight reads TX_INFO")
  answer(h, preflight, { 0, 1 })
  local reboot = assert(h.queue.entries[6], "reboot missing")
  eq(reboot.command, h.reboot.writeCommand, "MSP_REBOOT follows EEPROM and preflight")
  eq(countCommand(h, h.reboot.writeCommand), 1, "exactly one reboot queued")
  answer(h, reboot, {})
  eq((h.pipeline.getProgress() or {}).phase, "probe", "pipeline waits for reconnect")
  local probe = assert(h.queue.entries[7], "reconnect probe missing")
  eq(probe.command, h.txInfo.command, "reconnect reads TX_INFO")
  answer(h, probe, { 0, 0 })
  local verify = assert(h.queue.entries[8], "RTC verification missing")
  eq(verify.command, h.txInfo.command, "connect completion verifies TX_INFO")
  answer(h, verify, { 0, 1 })
end

local function accept(h, eq)
  local commit = awaitCommit(h, eq)
  answer(h, commit, {})
  eq(h.session.telemetryConfigRecord, nil, "from the press on the earlier buffer is no ELRS write source")
  if not h.closed then
    h.page.wakeup(h.ctx)
    eq(h.page.canSave(), false, "stored result retires the accepted record during restart")
    eq(h.page.hasUnsavedChanges(), false, "EEPROM reply clears dirty")
    eq(countCommand(h, h.api.command), 1, "no telemetry read while restart owns the queue")
    eq(countCommand(h, h.rx.command), 1, "no receiver read while restart owns the queue")
  end
  acceptReboot(h, eq)
  local result = expectOutcome(h, "done", true, eq)
  eq(result.rebootProven, true, "the RTC reset proves the restart")
  eq(h.session.telemetry_config, nil, "restart retires the prior session record")
  eq(h.session.telemetryConfigRecord, nil, "ELRS source stays invalid until fresh accepted read")
  equalTable(h.session.rx_config, h.initialRx, eq, "save preserves receiver configuration")
  eq(#h.queue.entries, 8, "active save queues no page read")
  if h.closed then
    eq(h.ui.runtime, nil, "late success does not recreate closed runtime")
    eq(h.ui.telemetryBuffer, nil, "late success does not restore closed page buffer")
    expectNoReadback(h, eq)
  else
    eq(h.page.canSave(), false, "restart requires fresh read before another save")
    h.page.wakeup(h.ctx)
    local first = assert(h.queue.entries[9], "post-restart telemetry read missing")
    eq(first.command, h.api.command, "post-restart telemetry read")
    local refreshed = copyBuffer(h.expected)
    refreshed[7], refreshed[52] = 1, 254
    answer(h, first, refreshed)
    h.page.wakeup(h.ctx)
    local nextRead = assert(h.queue.entries[10], "post-restart receiver read missing")
    eq(nextRead.command, h.rx.command, "post-restart receiver read")
    answer(h, nextRead, h.rx.simulatorResponse)
    eq(h.page.canSave(), true, "new accepted record permits save")
    equalTable(h.ui.telemetryBuffer, refreshed, eq, "page accepts actual new raw fields after restart")
    equalTable(h.session.telemetry_config, h.api.parse(refreshed), eq, "fresh session values")
    eq(h.ui.config[3], false, "page retains disabled sensor")
    eq(h.ui.config[8], true, "page retains enabled sensor")
    h.ctx.children = {}
    h.page.build(h.ctx)
    eq(h.ui.runtime.readPending, false, "successful redraw adds no more reads")
    eq(h.page.hasUnsavedChanges(), false, "fresh read stays clean")
    eq(#h.queue.entries, 10, "exactly one accepted read pair after restart")
  end
  eq(countCommand(h, h.api.writeCommand), 1, "exactly one telemetry write")
  eq(countCommand(h, h.eeprom.command), 1, "exactly one EEPROM write")
  eq(countCommand(h, h.rx.writeCommand), 0, "save does not write receiver config")
  eq(#h.reports, 0, "success uses pipeline outcome rather than reportSave")
end

local function refuse(h, index, command, step, eq)
  -- errorHandler is the queue's final refusal callback. Refuse newly queued retries
  -- too, with a bound so a broken retry loop becomes an assertion failure.
  local refused = 0
  while h.queue.entries[index] and refused < 16 do
    local entry = h.queue.entries[index]
    eq(entry.command, command, "refusal path queues only the refused command")
    if entry.command ~= command then break end
    entry.errorHandler(entry, "refused")
    refused = refused + 1
    index = index + 1
    h.wakeup()
  end
  eq(refused > 0, true, "refusal delivered")
  eq(h.queue.entries[index], nil, "refusal leaves no unanswered work")
  local result = expectOutcome(h, "failed", false, eq)
  eq(result.step, step, "failure identifies refused step")
  unchangedSession(h, eq)
  eq(h.page.hasUnsavedChanges(), true, "refusal retains dirty edit")
  eq(h.ui.config[3], false, "refusal retains disabled sensor")
  eq(h.ui.config[8], true, "refusal retains enabled sensor")
  equalTable(h.ui.telemetryBuffer, h.initial, eq, "refusal retains original page buffer")
  eq(h.ui.runtime.readPending, false, "refusal starts no read")
  eq(#h.reports, 0, "refusal uses pipeline outcome rather than reportSave")
  expectNoReadback(h, eq)
end

local scenarios = {
  { "ACCEPT", function(h, eq) accept(h, eq) end },
  { "REFUSE", function(h, eq)
    refuse(h, 3, h.api.writeCommand, "MSP_SET_TELEMETRY_CONFIG", eq)
    eq(countCommand(h, h.eeprom.command), 0, "refusal queues no EEPROM")
  end },
  { "BUSY", function(h, eq)
    local before = #h.queue.entries
    local revision = h.pipeline.getRevision()
    eq(h.page.onSave(h.ctx), false, "second save refused while active")
    h.wakeup()
    eq(#h.queue.entries, before, "second save queues nothing")
    eq(countCommand(h, h.api.writeCommand), 1, "second save queues no duplicate telemetry write")
    eq(h.pipeline.getRevision(), revision, "second save does not replace pipeline run")
    eq(#h.reports, 0, "busy save opens no reportSave dialog")
    unchangedSession(h, eq)
    accept(h, eq)
  end },
  { "ACCEPT_CLOSED", function(h, eq)
    -- Clear page module handles before either write replies, as leaving the page does.
    h.page.onClose()
    h.closed = true
    eq(h.ui.runtime, nil, "close releases page runtime")
    eq(h.ui.telemetryBuffer, nil, "close releases page buffer")
    eq(h.pipeline.isActive(), true, "close does not cancel save")
    unchangedSession(h, eq)
    accept(h, eq)
  end },
  { "REFUSE_COMMIT", function(h, eq)
    awaitCommit(h, eq)
    refuse(h, 4, h.eeprom.command, "commit", eq)
    eq(countCommand(h, h.api.writeCommand), 1, "commit refusal does not repeat telemetry write")
  end }
}

for _, scenario in ipairs(scenarios) do
  local label = "telemetry " .. scenario[1]
  local function eq(actual, expected, detail)
    equal(actual, expected, label .. " " .. detail)
  end
  -- Missing entry points or callback errors count as failures without aborting other scenarios.
  local ok, err = pcall(function()
    local h = newPage()
    prepare(h, eq)
    scenario[2](h, eq)
  end)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

-- Stop every instruction of the page's actual final record publication, including
-- construction of the accepted ELRS raw source. A dispatcher replay finishes it.
local function execute(fn, cut)
  local count = 0
  local ok, err = pcall(function()
    debug.sethook(function()
      count = count + 1
      if count == cut then debug.sethook(); error("CPU limit", 0) end
    end, "", 1)
    fn(); debug.sethook()
  end)
  debug.sethook()
  return ok, err, count
end
local function finalRead()
  local h = newPage()
  h.page.wakeup(h.ctx)
  local first = assert(h.queue.entries[1])
  first.processReply(first, h.api.simulatorResponse)
  h.page.wakeup(h.ctx)
  return h, assert(h.queue.entries[2])
end
local function complete(h, msg)
  local record = h.session.telemetryConfigRecord
  return h.page.canSave() and h.state.acceptedMessage == msg and record ~= nil
    and record.parsed == h.session.telemetry_config and record.buffer == h.session.telemetryConfigBuffer
    and record.config == h.session.crsfTelemetryConfig and record.readIdentity.link == h.state.link
    and h.session.rx_config.serialrx_provider == h.rx.simulatorResponse[1]
end
do local h, msg = finalRead() msg.processReply(msg, h.rx.simulatorResponse) end -- every file has been compiled once
local control, final = finalRead()
local ok, _, count = execute(function() final.processReply(final, control.rx.simulatorResponse) end)
equal(ok and complete(control, final), true, "telemetry complete publication positive control")
local stopped, unsafe, replayFailed = 0, 0, 0
for cut = 1, count do
  local h, msg = finalRead()
  local delivered, err = execute(function() msg.processReply(msg, h.rx.simulatorResponse) end, cut)
  if not delivered and err == "CPU limit" then
    stopped = stopped + 1
    if h.page.canSave() and not complete(h, msg) then unsafe = unsafe + 1 end
    local replayed = pcall(msg.processReply, msg, h.rx.simulatorResponse)
    if not replayed or not complete(h, msg) then replayFailed = replayFailed + 1 end
  end
end
equal(stopped, count, "telemetry every final-read instruction reached")
equal(unsafe, 0, "telemetry never exposes a partially accepted save")
equal(replayFailed, 0, "telemetry every stopped final read replays")
print("Telemetry final accepted-record sweep: " .. stopped .. " stops")

-- Between the two accepted reads the real queue admission may stop either
-- before or after enqueueing. Only the next fully admitted message can send.
for _, stage in ipairs({ 1, 2 }) do
  for _, afterAppend in ipairs({ false, true }) do
    local h = newPage()
    -- The second record is asked for as the first one's reply is handled.
    local admit = function() h.page.wakeup(h.ctx) end
    if stage == 2 then
      h.page.wakeup(h.ctx)
      local first = h.queue.entries[1]
      admit = function() first.processReply(first, h.api.simulatorResponse) end
    end
    local add = h.queue.add
    h.queue.add = function(self, message)
      if afterAppend then add(self, message) end
      error("CPU limit", 0)
    end
    local ok = pcall(admit)
    equal(ok, false, "telemetry actual stopped admission " .. stage .. " " .. tostring(afterAppend))
    h.queue.add = add
    h.page.wakeup(h.ctx)
    local permitted = {}
    for index = stage, #h.queue.entries do
      local msg = h.queue.entries[index]
      if msg.sendIf(msg) then permitted[#permitted + 1] = msg end
    end
    equal(#permitted, 1, "telemetry exactly one recoverable admission")
    if stage == 1 then
      permitted[1].processReply(permitted[1], h.api.simulatorResponse)
      h.page.wakeup(h.ctx)
      permitted[1] = h.queue.entries[#h.queue.entries]
    end
    permitted[1].processReply(permitted[1], h.rx.simulatorResponse)
    equal(complete(h, permitted[1]), true, "telemetry recovered admission publishes full record")
  end
end

print("Telemetry page saves: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
