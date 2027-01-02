-- Drive the four Setup > Governor pages and the real save pipeline with a recorded MSP queue: a save
-- that changes a governor value restarts the flight controller after the EEPROM write, a save that
-- changes nothing does not, and Bypass Curve leaves a half-percent point it did not change as read.
-- Run from the repository root under lua5.3.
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

local function scenario(label, run)
  local function eq(actual, expected, detail)
    equal(actual, expected, label .. " " .. detail)
  end
  local ok, err = pcall(function() run(eq) end)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end

local CMD = {
  govRead = 142, govWrite = 143, featureRead = 36, featureWrite = 37,
  eeprom = 250, reboot = 68, txinfo = 187,
}

local clock = 0
function getTime() return clock end

local sourceRoot = "src/rfsuite/"
local queue = { entries = {} }
local mspState = { queue = queue, lastArmed = false, lastConnected = true, values = { mcuId = "board-a" } }
function queue:add(entry)
  self.entries[#self.entries + 1] = entry
end
function queue:clear() end

-- The controls a page builds, by label; Bypass Curve builds its point editors by hand.
local controls = {}
local Controls = {
  STATIC_SECTION_H = 50,
  CTRL_H = 32,
  LABEL_H = 21,
  appendStaticSectionHeader = function() end,
  appendNumberField = function(_, _, _, _, label, opts)
    controls[label] = opts
    return 32
  end,
  appendComboSelect = function(_, _, _, _, label, _, _, onChange)
    controls[label] = { set = onChange }
    return 32
  end,
}

local reported = {}
local stubs = {
  ["tasks/events/runtime.lua"] = { rerunOnconnect = function() end, isOnconnectActive = function() return false end },
  ["lib/log.lua"] = false,
  ["lib/armed.lua"] = { isArmed = function() return false end, isUncertain = function() return false end },
  ["ui/controls.lua"] = Controls,
  ["ui/loading_overlay.lua"] = { append = function() end },
  ["app/pages/settings/common.lua"] = {
    pageT = function() return function(_, _, fallback) return fallback end end,
    failPageRead = function(ui) ui.loading = false; ui.runtime.readPending = false; ui.runtime.readFailed = true end,
    -- As the real one (settings/common.lua): the visit ends, so a callback of the old visit sees a new one.
    resetPageState = function(ui) ui.loaded = false; ui.dirty = false; ui.runtime = nil end,
  },
}
local Pipeline
local refusedModule = nil
function loadScript(path)
  local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
  if relative == refusedModule then return nil end
  if relative == "tasks/msp/save_pipeline.lua" and Pipeline then return function() return Pipeline end end
  local stub = stubs[relative]
  if stub == false then return nil end
  if stub then return function() return stub end end
  return loadfile(sourceRoot .. relative)
end
_G.rfsuite = { session = {}, palette = {}, paths = { core = "/SCRIPTS/RFSUITE/core" } }
assert(loadfile(sourceRoot .. "lib/require.lua"))() -- the real module loader, over the stand-in above
stubs["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return mspState end })
Pipeline = assert(loadfile(sourceRoot .. "tasks/msp/save_pipeline.lua"))()
local GovernorApi = assert(loadfile(sourceRoot .. "tasks/msp/api/governor_config.lua"))()
local FeatureApi = assert(loadfile(sourceRoot .. "tasks/msp/api/feature_config.lua"))()

local function commands()
  local out = {}
  for _, e in ipairs(queue.entries) do out[#out + 1] = tostring(e.command) end
  return table.concat(out, ",")
end
local function find(command, from)
  for i = from or 1, #queue.entries do
    if queue.entries[i].command == command and not queue.entries[i].done then return queue.entries[i], i end
  end
end
local function ack(entry, bytes) entry.done = true; entry.processReply(entry, bytes or {}) end
-- Was this command queued at any point since the queue was last emptied, answered or not?
local function queued(command)
  for _, e in ipairs(queue.entries) do
    if e.command == command then return true end
  end
  return false
end

-- A governor configuration as the flight controller sends it; `overrides` by byte position.
local function governorReply(overrides)
  local buf = {}
  for i, v in ipairs(GovernorApi.simulatorResponse) do buf[i] = v end
  for i, v in pairs(overrides or {}) do buf[i] = v end
  return buf
end
-- Byte positions in MSP_SET_GOVERNOR_CONFIG / MSP_GOVERNOR_CONFIG.
local BYTE = { mode = 1, spoolup = 4, rpmFilter = 22, throttleType = 29, curve1 = 34 }

local function newPage(name)
  queue.entries = {}
  controls = {}
  reported = {}
  Pipeline.reset()
  mspState.lastArmed = false
  mspState.lastConnected = true
  mspState.values.mcuId = "board-a"
  mspState.link = { id = "board-a", up = true, cleaned = true }
  mspState.pageVisit = { link = mspState.link }
  _G.rfsuite.session = { signature = "board-a", mcu_id = "board-a" }
  _G.rfsuite.clearAllModules() -- what the loader shares ends with the scenario
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(sourceRoot .. "app/pages/setup/governor/" .. name .. "/page.lua"))())
  local ctx = {
    children = {}, x = 0, y = 0, w = 480, h = 320,
    requestRebuild = function() end,
    reportSave = function(r) reported[#reported + 1] = r end,
  }
  page.wakeup(ctx)
  return page, ctx
end

local function openPage(name, reply, featureBits)
  local page, ctx = newPage(name)
  ack(assert(find(CMD.govRead), "governor read queued"), reply or governorReply())
  local feature = find(CMD.featureRead)
  if feature then ack(feature, FeatureApi.buildWritePayload({ enabledFeatures = featureBits or (1 << 26) })) end
  page.build(ctx)
  queue.entries = {}
  return page, ctx
end

-- Save and run the pipeline up to its restart: the writes and the EEPROM write answered, then the
-- clock probe that opens a restart. Returns whether MSP_REBOOT was queued, the governor payload, and
-- whether anything of a restart was queued before the EEPROM write was acknowledged.
local function save(page, ctx)
  local started = page.onSave(ctx)
  if not started then return nil end
  local write = find(CMD.govWrite)
  if not write then return false, nil end
  local payload = write.payload
  ack(write)
  local feature = find(CMD.featureWrite)
  if feature then
    ack(feature)
    ack(assert(find(CMD.featureRead), "feature verification queued"), feature.payload)
  end
  local early = queued(CMD.reboot) or queued(CMD.txinfo)
  local eeprom = find(CMD.eeprom)
  if eeprom then ack(eeprom) end
  -- MSP_TX_INFO: RSSI source, then the clock flag the restart's pre-flight reads (1 = set).
  local probe = find(CMD.txinfo)
  if probe then ack(probe, { 0, 1 }) end
  return find(CMD.reboot) ~= nil, payload, early
end

-- From a queued MSP_REBOOT to the end of the run, through the pipeline's own phases: the reboot's
-- completion is called directly, the probe after it answers with the clock cleared (it restarted),
-- the connect steps are stubbed as finished, and the final probe reads the clock set again. No link
-- loss, MCU id change or governor read again is simulated.
local function completeRestart()
  ack(assert(find(CMD.reboot), "reboot queued"))
  clock = clock + 100
  Pipeline.wakeup()
  ack(assert(find(CMD.txinfo), "probe after the reboot queued"), { 0, 0 })
  Pipeline.wakeup()
  ack(assert(find(CMD.txinfo), "final probe queued"), { 0, 1 })
end

-- 1. The comparison itself.
scenario("payloadDiffers", function(eq)
  local read = GovernorApi.parse(governorReply())
  local same = {}
  for k, v in pairs(read) do same[k] = v end
  eq(type(GovernorApi.payloadDiffers), "function", "exists")
  eq(GovernorApi.payloadDiffers(read, same), false, "an identical record does not differ")
  same.gov_d_filter = read.gov_d_filter + 1
  eq(GovernorApi.payloadDiffers(read, same), true, "one changed field differs")
end)

-- 2. Every page: a changed value restarts, an unedited save does not.
local PAGES = {
  { name = "general", label = "Throttle type", value = 2, byte = BYTE.throttleType },
  { name = "time", label = "Spoolup time", value = 150, byte = BYTE.spoolup },
  { name = "filters", label = "Headspeed Filter Cutoff", value = 33, byte = BYTE.rpmFilter },
}
for _, spec in ipairs(PAGES) do
  scenario(spec.name .. " changed value", function(eq)
    local page, ctx = openPage(spec.name)
    eq(controls[spec.label] ~= nil, true, "control '" .. spec.label .. "' built")
    controls[spec.label].set(spec.value)
    local rebooted, payload, early = save(page, ctx)
    eq(payload and payload[spec.byte], spec.value, "the new value is written")
    eq(early, false, "nothing of the restart is queued before the EEPROM write is acknowledged")
    eq(rebooted, true, "the save restarts the flight controller (" .. commands() .. ")")
    eq(queued(CMD.txinfo), true, "the restart's clock probe is seen in the queue's history")
  end)
  scenario(spec.name .. " unedited save", function(eq)
    local page, ctx = openPage(spec.name)
    local rebooted, payload = save(page, ctx)
    eq(payload ~= nil, true, "the configuration is written")
    eq(rebooted, false, "no restart (" .. commands() .. ")")
    eq(queued(CMD.txinfo) or queued(CMD.reboot), false, "nothing of a restart queued (" .. commands() .. ")")
  end)
end

-- 3. General: a mode change still writes the feature and restarts.
scenario("general mode change", function(eq)
  local page, ctx = openPage("general", governorReply({ [BYTE.mode] = 3 }))
  controls["Mode"].set(0)
  local rebooted, payload = save(page, ctx)
  eq(payload and payload[BYTE.mode], 0, "the new mode is written")
  eq(string.find(commands(), tostring(CMD.featureWrite), 1, true) ~= nil, true, "the feature is written too")
  eq(rebooted, true, "the save restarts the flight controller (" .. commands() .. ")")
end)

-- 4. Bypass Curve: the points are edited by hand-built editors in order.
local function curveEditors(ctx)
  local out = {}
  for _, child in ipairs(ctx.children) do
    if child.type == "numberEdit" then out[#out + 1] = child end
  end
  return out
end
scenario("curves half-percent point left alone", function(eq)
  -- 25 = 12.5 %, shown as 13 %; the Configurator writes such points.
  local page, ctx = openPage("curves", governorReply({ [BYTE.curve1 + 1] = 25 }))
  eq(#curveEditors(ctx), 9, "nine point editors")
  local rebooted, payload = save(page, ctx)
  eq(payload and payload[BYTE.curve1 + 1], 25, "the half-percent point is written as read")
  eq(rebooted, false, "an unedited save does not restart (" .. commands() .. ")")
end)
scenario("curves changed point", function(eq)
  local page, ctx = openPage("curves", governorReply({ [BYTE.curve1 + 1] = 25 }))
  curveEditors(ctx)[5].set(60)
  local rebooted, payload = save(page, ctx)
  eq(payload and payload[BYTE.curve1 + 4], 120, "the changed point is written in half percent")
  eq(payload and payload[BYTE.curve1 + 1], 25, "the point left alone keeps its byte")
  eq(rebooted, true, "the save restarts the flight controller (" .. commands() .. ")")
end)

scenario("curves point edited and set back to its shown value", function(eq)
  -- 25 is shown as 13 %; the pilot sets it to 14 and back to 13: that is the value written.
  local page, ctx = openPage("curves", governorReply({ [BYTE.curve1 + 1] = 25 }))
  curveEditors(ctx)[2].set(14)
  curveEditors(ctx)[2].set(13)
  local rebooted, payload = save(page, ctx)
  eq(payload and payload[BYTE.curve1 + 1], 26, "the edited point is written as shown")
  eq(rebooted, true, "the stored point changed, so the save restarts (" .. commands() .. ")")
end)

-- 5. A failed save leaves the comparison with what was read, so the next Save restarts too.
scenario("time failed save then save again", function(eq)
  local page, ctx = openPage("time")
  controls["Spoolup time"].set(150)
  eq(page.onSave(ctx), true, "the first save starts")
  local write = assert(find(CMD.govWrite), "write queued")
  write.done = true
  write.errorHandler(write, "refused")
  eq(Pipeline.hasOutcome(), true, "the failed save ended with an outcome")
  eq(page.hasUnsavedChanges(), true, "the edit stays unsaved")
  queue.entries = {}
  local rebooted = save(page, ctx)
  eq(rebooted, true, "the second save restarts (" .. commands() .. ")")
end)

-- 6. A restart save whose notice was dismissed while its page stays open: the page claims the result
-- on its next wakeup instead of staying on its Saving overlay.
local DISMISS = { PAGES[1], PAGES[2], PAGES[3], { name = "curves" } }

-- A changed save, watched to the end of its restart, on every page.
for _, spec in ipairs(DISMISS) do
  scenario(spec.name .. " changed value, restart completes", function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    local rebooted, written = save(page, ctx)
    eq(rebooted, true, "the save restarts the flight controller (control)")
    eq(written[spec.byte or (BYTE.curve1 + 2)], spec.value or 84, "with the value edited")
    completeRestart()
    local progress = Pipeline.getProgress()
    eq(progress and progress.status, "done", "the run ended done")
    eq(page.hasUnsavedChanges(), false, "the edit is saved")
    eq(_G.rfsuite.session.governor_config, nil, "the configuration from before the save is kept nowhere")
    eq(page.canSave(), false, "verified restart requires a fresh complete record")
    eq(find(CMD.govRead), nil, "restart completion does not submit a page read during settlement")
    page.wakeup(ctx)
    -- A raw field may be changed by the firmware on reboot independently of the parameter this page edited.
    local raw = spec.name == "curves" and BYTE.spoolup or BYTE.curve1 + 1
    written[raw] = 27
    ack(assert(find(CMD.govRead), "read after verified restart"), written)
    if spec.name == "general" then
      eq(page.canSave(), false, "governor record alone cannot enable second save")
      ack(assert(find(CMD.featureRead), "feature after verified restart"), FeatureApi.buildWritePayload({ enabledFeatures = 1 << 26 }))
    end
    eq(page.canSave(), true, "the actual post-restart record is ready")
    Pipeline.dismiss()
    queue.entries = {}
    local again, payload = save(page, ctx)
    eq(payload ~= nil, true, "Save works again on the same visit")
    eq(again, false, "an unchanged save after the restart compares with what was written: no restart (" .. commands() .. ")")
    eq(payload and payload[raw], 27, "second save keeps the new raw byte")
  end)
end
for _, spec in ipairs(DISMISS) do
  scenario(spec.name .. " dismissed notice, page stays open", function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    eq(page.onSave(ctx), true, "the save starts")
    local write = assert(find(CMD.govWrite), "write queued")
    ack(write)
    eq(queued(CMD.reboot) or queued(CMD.txinfo), false, "nothing of the restart queued before the EEPROM write is acknowledged")
    ack(assert(find(CMD.eeprom), "EEPROM write queued"))
    eq(Pipeline.isDismissible(), true, "stored and holding the page: the notice can be dismissed")
    Pipeline.dismiss()
    -- The restart then fails (the clock probe answers, the reboot is refused): the run ends held. An unanswered probe
    -- would end it stored, the restart not confirmed, without a reboot.
    local probe = assert(find(CMD.txinfo), "clock probe queued")
    ack(probe, { 0, 1 })
    local reboot = assert(find(CMD.reboot), "reboot queued")
    reboot.done = true
    reboot.errorHandler(reboot, "refused")
    eq(Pipeline.hasOutcome(), false, "the dismissed run reports nothing on screen")
    page.wakeup(ctx)
    eq(page.hasUnsavedChanges(), false, "the result reached the page: stored, only the restart was not seen")
    eq(page.canSave(), false, "stored result with unconfirmed restart requires readback")
    ack(assert(find(CMD.govRead)), write.payload)
    if spec.name == "general" then ack(assert(find(CMD.featureRead)), FeatureApi.buildWritePayload({ enabledFeatures = 1 << 26 })) end
    eq(page.canSave(), true, "complete stored record available")
    queue.entries = {}
    Pipeline.dismiss()
    local restarted, fresh = save(page, ctx)
    eq(fresh ~= nil, true, "Save works again after fresh read")
    eq(restarted, false, "unchanged stored record does not request another restart")
  end)
end

scenario("general stopped verified restart completion", function(eq)
  local page, ctx = openPage("general")
  controls["Throttle type"].set(2)
  local rebooted, payload = save(page, ctx)
  eq(rebooted, true, "changed record stored and restart starts")
  local paint = 0
  ctx.requestRebuild = function() paint = paint + 1; if paint == 1 then error("CPU limit", 0) end end
  page.wakeup(ctx)
  local ok, err = pcall(completeRestart)
  eq(not ok and err == "CPU limit", true, "completion callback stopped")
  Pipeline.wakeup()
  eq(Pipeline.getProgress().status, "done", "original stored result survives stop")
  eq(page.canSave(), false, "stopped completion cannot reuse pre-restart record")
  eq(find(CMD.govRead), nil, "no read sent while settling original save")
  page.wakeup(ctx)
  payload[BYTE.curve1 + 1] = 27
  ack(assert(find(CMD.govRead)), payload)
  ack(assert(find(CMD.featureRead)), FeatureApi.buildWritePayload({ enabledFeatures = 1 << 26 }))
  eq(page.canSave(), true, "owed read recovers once original save settles")
  eq(_G.rfsuite.session.governor_config.gov_bypass_throttle_curve_2, 27, "fresh hidden byte accepted")
end)

-- 7. A restart save dismissed, the page left and entered again while the run still goes on: the run's
-- failure is shown while the page is open, not held until a later Save discards it.
for _, spec in ipairs(DISMISS) do
  scenario(spec.name .. " dismissed notice, page entered again before the end", function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    eq(page.onSave(ctx), true, "the save starts")
    ack(assert(find(CMD.govWrite), "write queued"))
    ack(assert(find(CMD.eeprom), "EEPROM write queued"))
    Pipeline.dismiss()
    page.onClose()
    page.wakeup(ctx)
    local read = find(CMD.govRead)
    if read then ack(read, governorReply()) end
    local feature = find(CMD.featureRead)
    if feature then ack(feature, FeatureApi.buildWritePayload({ enabledFeatures = 1 << 26 })) end
    page.build(ctx)
    eq(Pipeline.hasOutcome(), false, "the run still goes on: nothing to show yet (control)")
    local probe = assert(find(CMD.txinfo), "clock probe queued")
    ack(probe, { 0, 1 })
    local reboot = assert(find(CMD.reboot), "reboot queued")
    reboot.done = true
    reboot.errorHandler(reboot, "refused")
    page.wakeup(ctx)
    local progress = Pipeline.getProgress()
    -- Stored, and the restart not seen: that is what is said, and not "Not saved".
    eq(progress and progress.status, "timeout", "the failed restart is shown on the page entered again")
    eq(progress and progress.saved, true, "and with it that the settings are stored")
  end)
end

-- 8. A restart save dismissed and finished done while another board was connected: claiming it does
-- not put the first board's configuration into the session of the board now on the link.
for _, spec in ipairs(DISMISS) do
for _, other in ipairs({ false, true }) do
  local label = other and "another board" or "the same board"
  scenario(spec.name .. " dismissed restart done, claimed on " .. label, function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    eq(page.onSave(ctx), true, "the save starts")
    ack(assert(find(CMD.govWrite), "write queued"))
    ack(assert(find(CMD.eeprom), "EEPROM write queued"))
    Pipeline.dismiss()
    page.onClose()
    ack(assert(find(CMD.txinfo), "clock probe queued"), { 0, 1 })
    local before = { marker = true }
    if other then
      mspState.values.mcuId = "board-b"
      _G.rfsuite.session = { signature = "board-b", mcu_id = "board-b", governor_config = before,
        governorMode = "board-b mode", governorFeature = "board-b feature" }
    end
    completeRestart()
    eq(Pipeline.hasOutcome(), false, "the dismissed run is held (control)")
    page.wakeup(ctx)
    local progress = Pipeline.getProgress()
    eq(progress and progress.status, "done", "the held result is claimed on entry")
    local stored = _G.rfsuite.session.governor_config
    if other then
      eq(stored, before, "the other board's session keeps its own configuration")
      eq(_G.rfsuite.session.governorMode, "board-b mode", "the other board's session keeps its own mode")
      eq(_G.rfsuite.session.governorFeature, "board-b feature", "the other board's session keeps its own feature state")
    else
      eq(stored, nil, "the same board's session does not keep the configuration from before the save")
      Pipeline.dismiss()
      page.wakeup(ctx)
      eq(find(CMD.govRead) ~= nil, true, "the page entered again reads what the board holds")
    end
  end)
end
end

-- A held completion from an old visit must not publish over a different complete
-- record already accepted on the same board, including mode and untouched fields.
scenario("general held result with newer same-board record", function(eq)
  local page, ctx = openPage("general")
  controls["Throttle type"].set(2)
  local rebooted, payload = save(page, ctx)
  eq(rebooted, true, "changed save restarts")
  Pipeline.dismiss(); page.onClose()
  completeRestart()
  local newerReply = { table.unpack(payload) }
  newerReply[BYTE.mode], newerReply[BYTE.curve1 + 1] = 4, 25
  local newer = GovernorApi.parse(newerReply)
  local session = _G.rfsuite.session
  session.governor_config, session.governorMode, session.governorFeature = newer, 4, false
  page.wakeup(ctx)
  eq(Pipeline.getProgress().status, "done", "old held success reported")
  eq(session.governor_config, newer, "newer complete governor record retained")
  eq(session.governorMode, 4, "newer mode retained")
  eq(session.governorFeature, false, "newer feature retained")
end)

scenario("general held result during identity publication", function(eq)
  local page, ctx = openPage("general")
  controls["Throttle type"].set(2)
  local rebooted = save(page, ctx)
  eq(rebooted, true, "changed save restarts")
  Pipeline.dismiss(); page.onClose(); completeRestart()
  local session = _G.rfsuite.session
  local previous = session.governor_config
  mspState.values.mcuId = "board-b"
  eq(session.mcu_id, "board-a", "old session publication control")
  page.wakeup(ctx)
  eq(Pipeline.getProgress().status, "done", "held success still reported")
  eq(session.governor_config, previous, "new runtime UID forbids publishing the held write")
end)

scenario("general held result while link is disconnected", function(eq)
  local page, ctx = openPage("general")
  controls["Throttle type"].set(2)
  local rebooted = save(page, ctx)
  eq(rebooted, true, "changed save restarts")
  Pipeline.dismiss(); page.onClose(); completeRestart()
  local session = _G.rfsuite.session
  local previous = session.governor_config
  mspState.lastConnected, mspState.link.up = false, false
  page.wakeup(ctx)
  eq(Pipeline.getProgress().status, "done", "held success still reported")
  eq(session.governor_config, previous, "disconnected link cannot publish held write")
  mspState.lastConnected = true
end)

scenario("general saved twice on a board without an id", function(eq)
  local page, ctx = openPage("general")
  mspState.values.mcuId, mspState.link.id, _G.rfsuite.session.mcu_id = nil, nil, nil
  eq(page.canSave(), true, "save offered before")
  eq(save(page, ctx), false, "unchanged save does not restart")
  queue.entries = {}
  page.wakeup(ctx)
  local read = find(CMD.govRead)
  if read then
    ack(read, governorReply())
    local feature = find(CMD.featureRead)
    if feature then ack(feature, FeatureApi.buildWritePayload({ enabledFeatures = 1 << 26 })) end
  end
  page.wakeup(ctx)
  eq(page.canSave(), true, "save offered again after a save")
end)

scenario("general raw mode and feature mask", function(eq)
  local raw = governorReply({ [BYTE.mode] = 3, [12] = 0xA7, [13] = 0xB6, [BYTE.curve1 + 1] = 25 })
  local mask = 0x90A53719
  local page, ctx = openPage("general", raw, mask)
  local rebooted, payload = save(page, ctx)
  eq(rebooted, false, "disabled feature without a mode edit does not restart")
  eq(table.concat(payload, ","), table.concat(raw, ","), "all unchanged raw bytes retained")
  eq(queued(CMD.featureWrite), false, "disabled feature mask not written implicitly")
  page, ctx = openPage("general", raw, mask)
  controls["Mode"].set(4)
  rebooted, payload = save(page, ctx)
  local expected = { table.unpack(raw) }; expected[BYTE.mode] = 4
  eq(table.concat(payload, ","), table.concat(expected, ","), "mode edit keeps opaque and curve bytes")
  local feature
  for _, message in ipairs(queue.entries) do if message.command == CMD.featureWrite then feature = message.payload end end
  eq(feature and FeatureApi.parse(feature).enabledFeatures, mask | (1 << 26), "only governor feature bit changes")
  eq(rebooted, true, "feature and mode edit restart")
end)

scenario("general newer accepted record requires reread", function(eq)
  local page, ctx = openPage("general")
  local newer = governorReply({ [BYTE.curve1 + 1] = 27 })
  _G.rfsuite.session.governor_config = GovernorApi.parse(newer)
  eq(page.canSave(), false, "newer complete same-board cache cannot be overwritten by old visit")
  eq(page.onSave(ctx), false, "old record refuses Save")
  eq(#queue.entries, 0, "old record queues nothing")
  page.onReload(ctx)
  ack(assert(find(CMD.govRead)), newer)
  ack(assert(find(CMD.featureRead)), FeatureApi.buildWritePayload({ enabledFeatures = 1 << 26 }))
  eq(page.canSave(), true, "actual fresh read can Save")
  queue.entries = {}
  local rebooted, payload = save(page, ctx)
  eq(rebooted, false, "unchanged reread does not reboot")
  eq(payload and payload[BYTE.curve1 + 1], 27, "fresh hidden byte retained")
end)

for _, spec in ipairs({ PAGES[2], PAGES[3], { name = "curves" } }) do
  scenario(spec.name .. " page entered again behind a restart", function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    local rebooted, payload = save(page, ctx)
    eq(rebooted, true, "changed save restarts")
    Pipeline.dismiss()
    page.onClose()
    page.wakeup(ctx)
    eq(find(CMD.govRead), nil, "a new visit reads only when the ended one's save is over")
    completeRestart()
    page.wakeup(ctx)
    eq(Pipeline.getProgress().status, "done", "old held success reported")
    local newerReply = { table.unpack(payload) }
    newerReply[BYTE.mode] = 4
    newerReply[BYTE.curve1 + 1] = 25
    ack(assert(find(CMD.govRead), "control: then it reads"), newerReply)
    eq(page.canSave(), true, "new visit accepted the new record")
    eq(_G.rfsuite.session.governor_config.gov_mode, 4, "the session holds what was read")
    eq(_G.rfsuite.session.governorMode, 4, "and its mode")
  end)

  -- A runtime publication window can still carry the previous session ID. The
  -- completion must not publish to that session after another UID was confirmed.
  scenario(spec.name .. " held result during identity publication", function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    local rebooted = save(page, ctx)
    eq(rebooted, true, "changed save restarts")
    Pipeline.dismiss()
    page.onClose()
    completeRestart()
    local previous = _G.rfsuite.session.governor_config
    mspState.values.mcuId = "board-b"
    mspState.link = { id = "board-a" }
    eq(_G.rfsuite.session.mcu_id, "board-a", "control: old session still published")
    page.wakeup(ctx)
    eq(Pipeline.getProgress().status, "done", "held success still reported")
    eq(_G.rfsuite.session.governor_config, previous, "new runtime UID forbids publishing the held write")
  end)
end

-- 9. Armed: the three pages that had their own chain refuse like General does.
for _, name in ipairs({ "time", "filters", "curves" }) do
  scenario(name .. " armed", function(eq)
    local page, ctx = openPage(name)
    mspState.lastArmed = true
    eq(page.onSave(ctx), false, "save refused")
    eq(#queue.entries, 0, "nothing queued")
    mspState.lastArmed = false
  end)
end

-- 10. Visit reopening can be interrupted by a temporarily refused module load.
-- The page remains unsaveable and can retry the same entry when the loader recovers.
for _, name in ipairs({ "time", "filters", "curves" }) do
for _, module in ipairs({ "lib/settings_core/record_reader.lua" }) do
  scenario(name .. " loader refusal " .. module, function(eq)
    local page, ctx = openPage(name)
    page.onClose()
    refusedModule = module
    _G.rfsuite.clearModule(module) -- shared: the visit before has loaded it
    local ok = pcall(function() page.wakeup(ctx); page.build(ctx) end)
    refusedModule = nil
    eq(ok, true, "refused loader does not break wakeup/build on re-entry")
    eq(page.canSave(), false, "no record read can be saved")
    eq(find(CMD.govRead), nil, "no read queued while module is refused")
    page.wakeup(ctx)
    ack(assert(find(CMD.govRead), "recovered loader queues governor read"), governorReply())
    eq(page.canSave(), true, "recovered loader accepts a complete record")
  end)
end
end

local function pageUI(page)
  for i = 1, 20 do
    local key, value = debug.getupvalue(page.hasUnsavedChanges, i)
    if key == "ui" then return value end
  end
  error("governor page UI missing")
end

local function readWithStop(entry, reply, stopAt)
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

-- 11. The real page callback must never mark a partially applied record ready.
-- Count an instruction-stop/replay at every position for each migrated page.
for _, name in ipairs({ "time", "filters", "curves" }) do
  local reply = governorReply({ [BYTE.curve1 + 1] = 25, [BYTE.spoolup] = 177, [BYTE.rpmFilter] = 33 })
  local expected = assert(GovernorApi.parse(reply))
  local expectedBytes = table.concat(reply, ",")
  local function complete(page)
    local session = _G.rfsuite.session
    local ui = pageUI(page)
    if type(session.governor_config) ~= "table" or session.governorMode ~= expected.gov_mode
      or table.concat(GovernorApi.buildWritePayload(session.governor_config), ",") ~= expectedBytes
      or table.concat(GovernorApi.buildWritePayload(ui.runtime.record), ",") ~= expectedBytes then return false end
    if name == "curves" then
      for i = 1, 9 do
        if ui.config.curve[i] ~= math.floor(expected["gov_bypass_throttle_curve_" .. i] / 2 + 0.5) then return false end
      end
    else
      for k, v in pairs(ui.config) do if v ~= expected[k] then return false end end
    end
    return true
  end
  local control = newPage(name)
  local ok, _, count = readWithStop(assert(find(CMD.govRead)), reply)
  equal(ok and control.canSave() and complete(control), true, name .. " read-stop positive control")
  local stopped, unsafe, replayFailed = 0, 0, 0
  for stopAt = 1, count do
    local page = newPage(name)
    local entry = assert(find(CMD.govRead))
    local replied, err = readWithStop(entry, reply, stopAt)
    if not replied then
      if err == "CPU limit" then
        stopped = stopped + 1
        if page.canSave() and not complete(page) then unsafe = unsafe + 1 end
        local replayed = pcall(entry.processReply, entry, reply)
        if not replayed or not page.canSave() or not complete(page) then replayFailed = replayFailed + 1 end
      else
        replayFailed = replayFailed + 1
      end
    end
  end
  equal(stopped, count, name .. " every read instruction interrupted")
  equal(unsafe, 0, name .. " no partial record permitted Save")
  equal(replayFailed, 0, name .. " all interrupted reads complete on replay")
  print(name .. " read stop sweep: " .. stopped .. " stops")
end

-- 12. A held successful restart can lose the page callback to the CPU limit.
-- The shared result still reports completion; the page must leave Saving,
-- and a fresh complete read of what was written restores the comparison baseline.
for _, spec in ipairs({ PAGES[2], PAGES[3], { name = "curves" } }) do
  scenario(spec.name .. " interrupted held completion", function(eq)
    local page, ctx = openPage(spec.name)
    if spec.label then controls[spec.label].set(spec.value) else curveEditors(ctx)[3].set(42) end
    local rebooted, payload = save(page, ctx)
    eq(rebooted, true, "control: changed record restarts")
    Pipeline.dismiss()
    completeRestart()
    local shared = _G.rfsuite.tasks.savePipeline
    local entry = assert(shared.pending["setup_governor_" .. spec.name], "control: restart result held")
    local callback = assert(entry.onDone)
    local stopped = false
    entry.onDone = function(result)
      debug.sethook(function()
        if debug.getinfo(2, "f").func == callback then
          debug.sethook()
          stopped = true
          error("CPU limit", 0)
        end
      end, "", 1)
      callback(result)
      debug.sethook()
    end
    queue.entries = {}
    page.wakeup(ctx)
    debug.sethook()
    eq(stopped, true, "held completion callback interrupted")
    eq(Pipeline.getProgress().status, "done", "the completed result is still reported")
    Pipeline.dismiss()
    page.wakeup(ctx)
    local read = assert(find(CMD.govRead), "interrupted callback must not strand Saving")
    ack(read, payload)
    eq(page.canSave(), true, "fresh complete read permits Save")
    queue.entries = {}
    local restartAgain, nextPayload = save(page, ctx)
    eq(restartAgain, false, "unchanged save after fresh read does not restart")
    eq(table.concat(nextPayload, ","), table.concat(payload, ","), "fresh read preserves the exact stored payload")
  end)
end

-- 13. A hosted page uses the existing pipeline instance; the standalone
-- fixture above asks the suite's own loader, whose loadScript hands out the same instance.
for _, name in ipairs({ "time", "filters", "curves" }) do
  scenario(name .. " shared pipeline loader", function(eq)
    local loads, suiteRequire = 0, _G.rfsuite.require
    _G.rfsuite.require = function(path)
      if path == "tasks/msp/save_pipeline.lua" then loads = loads + 1; return Pipeline end
      if stubs[path] then return stubs[path] end
      return assert(loadfile(sourceRoot .. path))()
    end
    local ok, err = pcall(function()
      local page, ctx = openPage(name)
      eq(page.onSave(ctx), true, "page starts save on shared pipeline")
      eq(loads > 0, true, "page requests the host pipeline instance")
      eq(Pipeline.getProgress().phase, "write", "host sees the page's actual run")
      ack(assert(find(CMD.govWrite)))
      ack(assert(find(CMD.eeprom)))
      eq(Pipeline.getProgress().status, "done", "host sees the unchanged save complete")
      eq(queued(CMD.reboot), false, "unchanged save does not reboot")
    end)
    _G.rfsuite.require = suiteRequire
    if not ok then error(err, 0) end
  end)
end

-- 14. Only the complete wire record can become a new save baseline; shorter
-- replies omit some of the governor's nine bypass curve bytes.
scenario("complete governor record", function(eq)
  local full = governorReply()
  eq(#full, 42, "fixture has all governor fields")
  for n = 0, #full - 1 do
    eq(GovernorApi.parse({ table.unpack(full, 1, n) }), nil, "truncated record length " .. n)
  end
  eq(type(GovernorApi.parse(full)), "table", "complete record parses")
end)

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
