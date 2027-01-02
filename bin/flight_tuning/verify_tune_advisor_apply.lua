-- The Tune Advisor page: its advice and its Save.
--
-- Run from the repository root:
--     lua5.3 bin/flight_tuning/verify_tune_advisor_apply.lua
--
-- Drives the real src/rfsuite/app/pages/flight_tuning/tune_advisor/page.lua through its own
-- build, wakeup, getSaveConfirm and onSave, with the real lib/tune_history.lua (the flights are
-- saved to the card through it), lib/change_journal.lua, lib/atomic_file.lua,
-- tasks/msp/save_pipeline.lua and the MSP codecs of tasks/msp/api/. A scripted flight controller
-- answers MSP_STATUS, MSP_PID_TUNING, MSP_PID_PROFILE and MSP_RC_TUNING from those codecs'
-- simulator replies and takes their writes; the card is in memory. Stubbed: the MSP runtime's
-- state and queue, the controls (they record what the page draws), the profile source, the
-- confirm dialog and the logger.
--
-- The cases under "Ethos suite" are the Ethos suite's bin/tune_advisor_apply/
-- verify_tune_advisor_apply.lua at commit 098da94426, with the same names, inputs and expected
-- results. The saved flight is one flight of the simulator's Tune Advisor reply, flown on the
-- profile and settings the other simulator replies describe. Where this suite's page differs in
-- form, the check reads the same thing in this suite's terms:
-- - the confirm dialog is getSaveConfirm()'s message; "each stage is shown" is the page's status
--   line (reading, checking) and the save pipeline's write and commit phases; "the progress
--   dialog closes" is the status line gone and the pipeline idle with no notice left;
-- - the Apply record is the change journal; Ethos's changes.csv rows are journal entries of the
--   Tune Advisor on the flights' PID profile;
-- - a read-back that differs is reported with the field that differs (save_differs);
-- - "the last flight is being read" is the flight capture's state in the session table, which a
--   tool opened from the dashboard shares with the capture.
-- Ethos's four pilotValue cases are in bin/flight_tuning/verify_tune_history.lua, against the
-- library function itself.
--
-- "The shake rule" carries the rule cases of an earlier check of this page (payload version 2,
-- read by polling). Its payload cases are bin/flight_tuning/verify_tune_advisor_payload.lua's;
-- its case of a shake crossing 15 deg/s between two polls has no counterpart, since the page
-- now combines saved flights instead of polling.
--
-- "Differences from the Ethos suite" pins where this page's advice is not the Ethos suite's on
-- purpose; "From the review" and "The shake rule" pin cases found in review of earlier versions.
--
-- Against a tree without lib/tune_history.lua this script stops at the first load: red.

local failures, checks = 0, 0
local function check(label, ok, detail)
  checks = checks + 1
  if ok then
    print("  ok    " .. label)
  else
    failures = failures + 1
    print("FAIL " .. label)
    if detail ~= nil then print("        " .. tostring(detail)) end
  end
end

local ROOT = "src/rfsuite/"
local MCU = "abc123"
local PAGE_PATH = "app/pages/flight_tuning/tune_advisor/page.lua"
local PIPELINE_PATH = "tasks/msp/save_pipeline.lua"

-- ---------------------------------------------------------------------------
-- The card: an in-memory filesystem answering the radio's io/fstat/mkdir/rename/del.
-- ---------------------------------------------------------------------------
-- luacheck: globals io
local files = {}
local openFails = {}           -- path -> true: opening it for reading answers nil
local renameFails = {}         -- source path -> true: renaming it answers an error
io.open = function(path, mode)
  mode = mode or "r"
  local m = string.sub(mode, 1, 1)
  if m == "r" then
    if files[path] == nil or openFails[path] then return nil end
    return { path = path, pos = 1 }
  end
  if m == "w" then files[path] = "" end
  if m == "a" and files[path] == nil then files[path] = "" end
  return { path = path }
end
io.read = function(f, n)
  local data = files[f.path] or ""
  if f.pos > #data then return "" end
  local chunk = string.sub(data, f.pos, f.pos + n - 1)
  f.pos = f.pos + #chunk
  return chunk
end
io.write = function(f, ...)
  for i = 1, select("#", ...) do files[f.path] = files[f.path] .. tostring((select(i, ...))) end
  return f
end
io.close = function() return true end
io.seek = function(f, at) f.pos = at + 1 end
function fstat(path)
  if files[path] == nil then return nil end
  return { size = #files[path] }
end
function mkdir() return 0 end
function del(path) files[path] = nil; return 0 end
function rename(from, to)
  if renameFails[from] then return 1 end
  if files[from] == nil or files[to] ~= nil then return 8 end
  files[to], files[from] = files[from], nil
  return 0
end

SMLSIZE, RIGHT = 1, 2
local ticks = 1000
function getTime() return ticks end
_G.getRtcTime = function() return 1761900000 end

-- ---------------------------------------------------------------------------
-- The radio side: session, MSP state and queue, profile source, controls.
-- ---------------------------------------------------------------------------
local mspState = { lastConnected = true, lastArmed = false }
local queue = { entries = {} }
function queue:add(entry) self.entries[#self.entries + 1] = entry; return true end
function queue.isProcessed() return #queue.entries == 0 end
mspState.queue = queue

_G.rfsuite = { palette = { text = 0, border = 0 }, session = { mcu_id = MCU } }
_G.rfsuite.paths = dofile(ROOT .. "lib/paths.lua")

local clearLink = { up = true, cleaned = true }
local identityStops = false -- the file it is loaded from is stopped
local clearRuntime = { getState = function()
  clearLink.id = _G.rfsuite.session.mcu_id
  return { queue = queue, link = clearLink, values = {mcuId = clearLink.id},
    lastConnected = mspState.lastConnected, lastArmed = mspState.lastArmed }
end }
local clearIdentity = assert(loadfile(ROOT .. "tasks/msp/page_identity.lua"))().new(clearRuntime, clearRuntime.getState())

local profiles = { pid = 1, rate = 1 }
local boardPid = nil              -- the board's PID profile when it differs from the radio's sensor
local boardRate = nil             -- the same for its rate profile
local statusBytes = nil
local boardArmed = false          -- the board's own armed state, which the radio's sensor learns of later
local dialogs = {}
local axisSetter = nil

local stubs = {
  ["app/pages/settings/common.lua"] = {
    pageT = function() return function(_, _, fallback) return fallback end end,
    resetPageState = assert(loadfile(ROOT .. "app/pages/settings/common.lua"))().resetPageState
  },
  ["ui/controls.lua"] = {
    ROW_H = 40, LABEL_H = 21, STATIC_SECTION_H = 38,
    labelY = function(y) return y + 10 end,
    appendStaticSectionHeader = function(children, _, _, _, title)
      children[#children + 1] = { type = "label", text = title }
    end,
    appendComboSelect = function(children, _, _, _, label, _, _, setter)
      children[#children + 1] = { type = "label", text = label }
      axisSetter = setter
      return 40
    end
  },
  ["ui/confirm_dialog.lua"] = { show = function(d) dialogs[#dialogs + 1] = d; return true end },
  ["lib/profile.lua"] = {
    getActivePidProfile = function(default) return profiles.pid or default end,
    getActiveRateProfile = function(default) return profiles.rate or default end
  },
  ["tasks/msp/runtime.lua"] = { getState = function() return mspState end,
    pageIdentity = function()
      if identityStops then error("CPU limit", 0) end
      return clearIdentity
    end, linkNow = function() return clearLink end },
  ["tasks/msp/cache.lua"] = { clear = function() end },
  ["lib/armed.lua"] = { isArmed = function() return mspState.lastArmed == true end },
  ["lib/log.lua"] = { emit = function() end, emitf = function() end },
  ["tasks/events/runtime.lua"] = {},
  ["tasks/msp/api/reboot.lua"] = {},
  ["tasks/msp/api/tx_info.lua"] = {},
}
local real = {
  [PAGE_PATH] = true, [PIPELINE_PATH] = true,
  ["lib/tune_history.lua"] = true, ["lib/change_journal.lua"] = true, ["lib/atomic_file.lua"] = true,
  ["lib/journal_compact.lua"] = true,
  ["lib/api_version.lua"] = true,
  ["tasks/msp/api/tune_advisor.lua"] = true, ["tasks/msp/api/status.lua"] = true,
  ["tasks/msp/api/pid_tuning.lua"] = true, ["tasks/msp/api/pid_profile.lua"] = true,
  ["tasks/msp/api/rc_tuning.lua"] = true, ["tasks/msp/api/eeprom_write.lua"] = true,
}
-- Each step of the change journal's start afresh, as the page takes it: whether a save was in
-- progress then, and `compactRaises` makes the step raise
local compactSteps = { applying = 0, total = 0 }
local compactRaises = false
local ui
function loadScript(path)
  local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
  if stubs[relative] == false then return nil end   -- a module that does not load
  if stubs[relative] then local mod = stubs[relative]; return function() return mod end end
  assert(real[relative], "unexpected module: " .. tostring(path))
  local chunk = assert(loadfile(ROOT .. relative))
  if relative ~= "lib/journal_compact.lua" then return chunk end
  return function()
    local mod = chunk()
    local step = mod.step
    mod.step = function(job)
      compactSteps.total = compactSteps.total + 1
      if ui and ui.applying then compactSteps.applying = compactSteps.applying + 1 end
      if compactRaises then error("step raised") end
      return step(job)
    end
    return mod
  end
end
-- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
assert(loadfile(ROOT .. "lib/require.lua"))()

local Api = assert(loadfile(ROOT .. "tasks/msp/api/tune_advisor.lua"))()
local TuneHistory = assert(loadfile(ROOT .. "lib/tune_history.lua"))()
local Journal = assert(loadfile(ROOT .. "lib/change_journal.lua"))()
local codecs = {
  status = assert(loadfile(ROOT .. "tasks/msp/api/status.lua"))(),
  tuning = assert(loadfile(ROOT .. "tasks/msp/api/pid_tuning.lua"))(),
  profile = assert(loadfile(ROOT .. "tasks/msp/api/pid_profile.lua"))(),
  rates = assert(loadfile(ROOT .. "tasks/msp/api/rc_tuning.lua"))(),
}
local EEPROM = 250
local BY_READ = { [codecs.tuning.command] = "tuning", [codecs.profile.command] = "profile", [codecs.rates.command] = "rates" }
local BY_WRITE = { [codecs.tuning.writeCommand] = "tuning", [codecs.profile.writeCommand] = "profile",
  [codecs.rates.writeCommand] = "rates" }

-- ---------------------------------------------------------------------------
-- The flight controller: each codec's simulator reply, decoded.
-- ---------------------------------------------------------------------------
local fc
local function resetFc()
  fc = {}
  for key, codec in pairs(codecs) do
    if key ~= "status" then fc[key] = assert(codec.parse(codec.simulatorResponse)) end
  end
end
local function statusReply()
  local buf = {}
  for i, b in ipairs(codecs.status.simulatorResponse) do buf[i] = b end
  buf[24], buf[26] = (boardPid or profiles.pid) - 1, (boardRate or profiles.rate) - 1
  buf[7] = boardArmed and 1 or 0
  -- statusBytes: a reply cut short after that many bytes
  if statusBytes then for i = #buf, statusBytes + 1, -1 do buf[i] = nil end end
  return buf
end

-- ---------------------------------------------------------------------------
-- The saved flights. One flight of the simulator's Tune Advisor reply, flown on profile 1 / 1
-- with the simulator's cyclic polarity, cyclic ring and I-term relax type. Overrides per axis.
-- ---------------------------------------------------------------------------
local flightRatesType = nil       -- overrides the fixture's rates_type on every axis when set
local flightRollShake = nil       -- overrides roll's shake (deg/s) when set
local flightRoll = nil            -- fields overriding the fixture's roll axis when set
local flightAxes = {}             -- axis -> fields overriding it (Differences)
local flightContext = nil         -- overrides the context the flight was saved with

local function baseContext()
  return { pidProfile = 1, rateProfile = 1, cyclicPolarity = fc.rates.cyclic_polarity,
    cyclicRing = fc.rates.cyclic_ring, relaxType = fc.profile.iterm_relax_type }
end

local function saveFlight()
  local replies = {}
  for axis = 1, 3 do
    local d = assert(Api.parse(Api.simulatorResponseFor(axis)))
    if flightRatesType then d.a.ratesType = flightRatesType end
    if flightRoll and axis == 1 then for k, v in pairs(flightRoll) do d.a[k] = v end end
    if flightAxes[axis] then for k, v in pairs(flightAxes[axis]) do d.a[k] = v end end
    if flightRollShake and axis == 1 then d.a.shakeRms = flightRollShake end
    replies[axis] = d
  end
  local ctx = baseContext()
  for k, v in pairs(flightContext or {}) do ctx[k] = v end
  if flightContext and flightContext.unknownProfile then ctx.pidProfile, ctx.rateProfile = nil, nil end
  assert(TuneHistory.save(MCU, replies, ctx, 1761800000), "the flight could not be saved")
end

local function clearCard()
  for k in pairs(files) do files[k] = nil end
end

-- Journal entries of this suite's change journal: {source, profile, field, old, new}
local function journal(entries)
  local path = Journal.path(MCU)
  -- The earlier generation too: a journal standing only as `.bak` is put back by the next append
  files[path], files[path .. ".bak"], files[path .. ".new"] = nil, nil, nil
  if #entries > 0 then assert(Journal.append(MCU, entries), "journal append failed") end
end

-- ---------------------------------------------------------------------------
-- The page, the pipeline and the passes.
-- ---------------------------------------------------------------------------
local Page = assert(loadfile(ROOT .. PAGE_PATH))()
local Pipeline = assert(loadfile(ROOT .. PIPELINE_PATH))()
for i = 1, 40 do
  local name, value = debug.getupvalue(Page.canSave, i)
  if name == "ui" then ui = value; break end
  if not name then break end
end
assert(ui, "page state not found")

local wantBuild = false
local children = {}
local reports = {}
local seen = { statuses = {}, phases = {} }
local ctx = {
  x = 0, y = 0, w = 800, h = 480, children = children,
  requestRebuild = function() wantBuild = true end,
  reportSave = function(r) reports[#reports + 1] = r end,
}
local opened = false

local function build()
  for i = #children, 1, -1 do children[i] = nil end
  wantBuild = false
  Page.build(ctx)
end

local function note()
  if ui.status then seen.statuses[ui.status] = true end
  local progress = Pipeline.getProgress()
  if progress and progress.phase then seen.phases[progress.phase] = true end
end

-- One pass as the tool makes it: a build when one was asked for, the page's wakeup, the
-- pipeline's wakeup, then the flight controller answers the oldest request.
local function pass(reply, sent)
  ticks = ticks + 5
  if wantBuild then build() end
  Page.wakeup(ctx)
  Pipeline.wakeup()
  note()
  local m = table.remove(queue.entries, 1)
  if not m then return false end
  sent[#sent + 1] = m.command
  m.__sentAt = ticks / 100 -- as the queue marks what has gone out
  local custom = reply and reply(m)
  if custom == "error" then
    if m.errorHandler then m.errorHandler(m, "timeout") end
  elseif type(custom) == "table" then
    m.processReply(m, custom)
  elseif custom == "handled" then
    return true                   -- the reply function answered it itself
  elseif m.command == Api.command then
    m.processReply(m, Api.simulatorResponseFor(1))
  elseif m.command == Api.writeCommand or m.command == EEPROM then
    m.processReply(m, {})
  elseif m.command == codecs.status.command then
    m.processReply(m, statusReply())
  elseif BY_READ[m.command] then
    local key = BY_READ[m.command]
    m.processReply(m, codecs[key].buildWritePayload(fc[key]))
  elseif BY_WRITE[m.command] then
    local key = BY_WRITE[m.command]
    fc[key] = assert(codecs[key].parse(m.payload))
    m.processReply(m, {})
  else
    error("unscripted command " .. tostring(m.command))
  end
  note()
  return true
end

local function pump(reply)
  local sent = {}
  local quiet = 0
  for _ = 1, 400 do
    local busy = pass(reply, sent)
    local idle = not busy and ui.loadStep == nil and not ui.probeOwed and not ui.applying and not wantBuild
      and not ui.compactOwed and not ui.compactJob
    quiet = idle and quiet + 1 or 0
    if quiet >= 3 then break end
  end
  return sent
end

-- A new visit of the page, on the flights saved by saveFlight()
local function openPage(noSave)
  if opened then Page.onClose() end
  if not noSave then
    files[TuneHistory.path(MCU)] = nil
    saveFlight()
  end
  queue.entries = {}
  build()
  opened = true
  pump()
end

local function canSave() return Page.canSave() == true end

local function lineCount(s)
  local n = 0
  for _ in string.gmatch(s, "[^\n]+") do n = n + 1 end
  return n
end

local function has(list, value)
  for _, v in ipairs(list) do if v == value then return true end end
  return false
end

local function contains(list, needle)
  for _, s in ipairs(list or {}) do
    if type(s) == "string" and string.find(s, needle, 1, true) then return true end
  end
  return false
end

local function shown(needle)
  for _, c in ipairs(children) do
    if c.type == "label" and type(c.text) == "string" and string.find(c.text, needle, 1, true) then return true end
  end
  return false
end

local function lastReport()
  return reports[#reports] or {}
end

local function snapshot()
  local out = {}
  for key, record in pairs(fc) do
    out[key] = {}
    for k, v in pairs(record) do out[key][k] = v end
  end
  return out
end

local function changedFields(before)
  local out = {}
  for key, record in pairs(before) do
    for k, v in pairs(record) do
      if fc[key][k] ~= v then out[#out + 1] = k end
    end
  end
  table.sort(out)
  return table.concat(out, ",")
end

-- Save, confirmed: the confirm text, then the save driven to its end
local function applyNow(reply)
  local confirm = Page.getSaveConfirm(ctx)
  if not confirm then return {}, nil end
  Page.onSave(ctx)
  return pump(reply), confirm
end

local function T() return ui.text end

local function resetFlights()
  flightRatesType, flightRollShake, flightRoll, flightContext = nil, nil, nil, nil
  flightAxes = {}
end

clearCard()
resetFc()

print("Differences from the Ethos suite: lib/profile.lua does not load")
do
  -- First, before the page has loaded it once: the status read's reply must not index the missing
  -- module, and the flights are still read (on the profiles read, PID 1 / rates 1 here)
  local saved = stubs["lib/profile.lua"]
  stubs["lib/profile.lua"] = false
  local ok, err = pcall(openPage)
  check("the status reply without lib/profile.lua: no error, the flights are read and shown",
    ok and ui.loadStep == nil and ui.activePid == 1 and string.find(ui.view.data or "", "1/5", 1, true) ~= nil,
    ok and tostring(ui.view.data) or tostring(err))
  stubs["lib/profile.lua"] = saved
  resetFlights()
end

print("Ethos suite: Apply writes only the advised fields")
do
  resetFc()
  openPage()
  check("Save is enabled with changes to make", canSave())
  local before = snapshot()
  local sent, confirm = applyNow()
  check("the confirm dialog lists F and both rates and asks", confirm ~= nil and lineCount(confirm.message) == 4
    and string.find(confirm.message, T().saveQuestion, 1, true) ~= nil, confirm and confirm.message)
  check("roll F and both rates reach the FC", fc.tuning.pid_0_F == 96 and fc.rates.rcRates_1 == 23
    and fc.rates.rates_1 == 30, "F " .. tostring(fc.tuning.pid_0_F) .. ", rates " .. tostring(fc.rates.rcRates_1)
    .. "/" .. tostring(fc.rates.rates_1))
  check("no other field changes", changedFields(before) == "pid_0_F,rates_1,rcRates_1", changedFields(before))
  check("only the messages holding a change are written", has(sent, codecs.tuning.writeCommand)
    and has(sent, codecs.rates.writeCommand) and not has(sent, codecs.profile.writeCommand), table.concat(sent, ","))
  check("the write is committed, then read back", has(sent, EEPROM) and sent[#sent - 1] == codecs.rates.command
    and sent[#sent] == codecs.status.command,
    table.concat(sent, ","))
  check("each stage is shown", seen.statuses[T().reading] and seen.phases.write and seen.phases.commit
    and seen.statuses[T().checking])
  check("the progress dialog closes", ui.status == nil and not Pipeline.isActive() and not Pipeline.hasOutcome())
  check("success is reported", lastReport().ok == true and lastReport().message == string.format(T().saved, 3),
    lastReport().message)
  local entries = Journal.read(MCU) or {}
  check("the change is logged with its old value", #entries == 3 and entries[1].source == "tune_advisor"
    and entries[1].field == "pid_0_F" and entries[1].old == 120 and entries[1].new == 96 and entries[1].profile == 1)
  check("Save is disabled once applied", not canSave() and ui.view.actions[1] == T().applied)
end

print("Ethos suite: A tune changed since the flights is never overwritten")
do
  openPage(true)                  -- the same flights, but the FC holds F 96 now
  local before = snapshot()
  local sent = applyNow()
  check("nothing is written", changedFields(before) == "" and not has(sent, codecs.tuning.writeCommand)
    and not has(sent, EEPROM), table.concat(sent, ","))
  check("the pilot is told why", lastReport().message == T().changed, lastReport().message)
  journal({})
end

print("Ethos suite: A profile switch during the reads stops it")
do
  resetFc()
  openPage()
  local before = snapshot()
  local sent = applyNow(function(m)
    if m.command == codecs.rates.command then profiles.pid = 2 end
  end)
  profiles.pid = 1
  check("nothing is written", changedFields(before) == "" and not has(sent, EEPROM), table.concat(sent, ","))
  check("reported as changed settings", lastReport().message == T().changed, lastReport().message)
end

print("A profile switch between two writes stops the save before the next write")
do
  resetFc()
  openPage()
  local before = snapshot()
  local logged = #(Journal.read(MCU) or {})
  local sent = applyNow(function(m)
    if m.command == codecs.tuning.writeCommand then profiles.pid = 2 end
  end)
  profiles.pid = 1
  check("the write before the switch went out, the one after it did not", has(sent, codecs.tuning.writeCommand)
    and not has(sent, codecs.rates.writeCommand), table.concat(sent, ","))
  check("nothing is committed after the switch", not has(sent, EEPROM), table.concat(sent, ","))
  check("only the first write's field reached the board", changedFields(before) == "pid_0_F", changedFields(before))
  local result = Pipeline.getProgress().result
  check("the shared notice offers a restart to undo the part sent",
    result.verification and not result.saved and Pipeline.offersRestart(result))
  Pipeline.dismiss()
  check("nothing is journalled", #(Journal.read(MCU) or {}) == logged)
  check("the save ends: Save is offered again for the same flights", not ui.applying and not Pipeline.isActive())
end

print("A switch the radio's sensors have not reported yet still stops the next write")
do
  resetFc()
  openPage()
  local before = snapshot()
  -- The board moves after the status read and before the first write; the sensor still reads PID 1
  local sent = applyNow(function(m)
    if m.command == codecs.rates.command then boardPid = 2 end
  end)
  boardPid = nil
  check("no write is sent", not has(sent, codecs.tuning.writeCommand) and not has(sent, codecs.rates.writeCommand)
    and not has(sent, EEPROM), table.concat(sent, ","))
  check("nothing changed on the board", changedFields(before) == "", changedFields(before))
  check("reported as nothing changed", lastReport().ok == false and lastReport().message == T().changed,
    lastReport().message)
end

print("The profile is switched while the records are read, and back before the first write")
do
  resetFc()
  openPage()
  local before = snapshot()
  local sent = applyNow(function(m)
    if m.command == codecs.tuning.command then boardPid = 2 end
    if Pipeline.isActive() then boardPid = nil end
  end)
  boardPid = nil
  check("records read behind the first question are not taken for the profile it named", not has(sent, codecs.tuning.writeCommand)
    and not has(sent, codecs.rates.writeCommand) and not has(sent, EEPROM), table.concat(sent, ","))
  check("nothing changed on the board", changedFields(before) == "", changedFields(before))
  check("reported as nothing changed", lastReport().ok == false and lastReport().message == T().changed, lastReport().message)
end

print("A check before a write that gets no answer stops the save")
do
  resetFc()
  openPage()
  local statusReads = 0
  local sent = applyNow(function(m)
    if m.command == codecs.status.command then
      statusReads = statusReads + 1
      -- Two around the records, one before the first write, and the one that verifies the profile after it.
      if statusReads == 4 then return "error" end
    end
  end)
  check("the second write is not sent and nothing is committed", has(sent, codecs.tuning.writeCommand)
    and not has(sent, codecs.rates.writeCommand) and not has(sent, EEPROM), table.concat(sent, ","))
  local result = Pipeline.getProgress().result
  check("unanswered verification offers the restart", result.verification and Pipeline.offersRestart(result))
  Pipeline.dismiss()

  -- One question later: the first write is verified and active, and the check before the second one gets no answer.
  resetFc()
  openPage()
  statusReads = 0
  local before = #reports
  sent = applyNow(function(m)
    if m.command == codecs.status.command then
      statusReads = statusReads + 1
      if statusReads == 5 then return "error" end
    end
  end)
  result = (Pipeline.getProgress() or {}).result or {}
  check("an unanswered check before the second write offers the restart as well", has(sent, codecs.tuning.writeCommand)
    and not has(sent, codecs.rates.writeCommand) and not result.verification and result.check == "unanswered"
    and Pipeline.hasOutcome() and Pipeline.offersRestart(result) and #reports == before, #reports > before and lastReport().message)
  Pipeline.dismiss()
end

print("A profile switched before the second write, with the first one verified: the page says that the profile changed")
do
  resetFc()
  openPage()
  local statusReads, before = 0, #reports
  local sent = applyNow(function(m)
    if m.command == codecs.status.command then
      statusReads = statusReads + 1
      if statusReads == 5 then profiles.pid = 2 end
    end
  end)
  profiles.pid = 1
  check("the first write went out and the second did not", has(sent, codecs.tuning.writeCommand) and not has(sent, codecs.rates.writeCommand),
    table.concat(sent, ","))
  check("the page's own words stay, and one report", lastReport().message == T().profileStopped and #reports == before + 1
    and not Pipeline.hasOutcome(), lastReport().message)
end

print("Armed on the flight controller before the radio's sensor says so: no write goes out")
do
  resetFc()
  openPage()
  local before, logged, told = snapshot(), #(Journal.read(MCU) or {}), #reports
  local asked = 0
  local sent = applyNow(function(m)
    if m.command == codecs.status.command and boardArmed then asked = asked + 1 end
    if m.command == codecs.rates.command then boardArmed = true end
  end)
  boardArmed = false
  check("the flight controller was asked while armed, and the radio still reads disarmed", asked > 0 and mspState.lastArmed == false)
  check("no write is sent", not has(sent, codecs.tuning.writeCommand) and not has(sent, codecs.rates.writeCommand)
    and not has(sent, EEPROM), table.concat(sent, ","))
  check("nothing changed on the board, nothing is journalled", changedFields(before) == ""
    and #(Journal.read(MCU) or {}) == logged, changedFields(before))
  check("the page says so as it does while the radio reads armed", #reports == told + 1 and lastReport().ok == false
    and lastReport().message == T().armed and not Pipeline.hasOutcome(), lastReport().message)
  check("Save is offered again", not ui.applying and not Pipeline.isActive() and canSave())
end

print("Armed on the flight controller before the second write, with the first one verified")
do
  resetFc()
  openPage()
  local statusReads, told = 0, #reports
  local sent = applyNow(function(m)
    if m.command == codecs.status.command then
      statusReads = statusReads + 1
      if statusReads == 5 then boardArmed = true end
    end
  end)
  boardArmed = false
  check("the first write went out, the second and the EEPROM write did not", has(sent, codecs.tuning.writeCommand)
    and not has(sent, codecs.rates.writeCommand) and not has(sent, EEPROM), table.concat(sent, ","))
  local result = (Pipeline.getProgress() or {}).result or {}
  check("the shared notice offers the restart that takes the first one back", result.reason == "armed" and Pipeline.hasOutcome()
    and Pipeline.offersRestart(result) and #reports == told, #reports > told and lastReport().message)
  Pipeline.dismiss()
end

print("A checked write is sent once: the queue does not send it again after a lost reply")
do
  resetFc()
  openPage()
  local retries = {}
  local sent = applyNow(function(m)
    if m.command == codecs.tuning.writeCommand or m.command == codecs.rates.writeCommand then
      retries[#retries + 1] = tostring(m.maxRetries)
    elseif m.command == EEPROM then
      retries[#retries + 1] = "eeprom " .. tostring(m.maxRetries)
    end
  end)
  check("both writes carry maxRetries 0, the EEPROM write the queue's default",
    table.concat(retries, ",") == "0,0,eeprom nil" and lastReport().ok == true, table.concat(retries, ",")
    .. " / " .. table.concat(sent, ","))
end

print("A check reply too short to tell the profiles is a failed write, not a profile change")
do
  resetFc()
  openPage()
  local statusReads = 0
  local sent = applyNow(function(m)
    if m.command == codecs.status.command then
      statusReads = statusReads + 1
      if statusReads == 3 then return { 1, 2, 3 } end
    end
  end)
  check("no write is sent", not has(sent, codecs.tuning.writeCommand) and not has(sent, EEPROM),
    table.concat(sent, ","))
  check("reported as a failed write", lastReport().message == T().writeFailed, lastReport().message)
end

print("A save goes on to its end when the page is closed after its first write")
do
  resetFc()
  openPage()
  local logged = #(Journal.read(MCU) or {})
  local sent = applyNow(function(m)
    if m.command == codecs.tuning.writeCommand and opened then Page.onClose(); opened = false end
  end)
  check("the remaining write and the EEPROM write go out after the close", has(sent, codecs.rates.writeCommand)
    and has(sent, EEPROM), table.concat(sent, ","))
  check("both writes reached the board", fc.tuning.pid_0_F == 96 and fc.rates.rcRates_1 == 23,
    "F " .. tostring(fc.tuning.pid_0_F) .. " rates " .. tostring(fc.rates.rcRates_1))
  check("the stored save is journalled after the close", #(Journal.read(MCU) or {}) == logged + 3,
    tostring(#(Journal.read(MCU) or {}) - logged) .. " entries")
end

print("Ethos suite: A failed or short read writes nothing")
do
  resetFc()
  openPage()
  local before = snapshot()
  local sent = applyNow(function(m) if m.command == codecs.rates.command then return "error" end end)
  check("a read error writes nothing", changedFields(before) == "" and not has(sent, codecs.tuning.writeCommand),
    table.concat(sent, ","))
  check("a read error is reported", lastReport().message == T().readFailed, lastReport().message)

  -- a short reply must not pass as a tune of zeros
  sent = applyNow(function(m) if m.command == codecs.tuning.command then return { 105, 0, 45 } end end)
  check("a short read writes nothing", changedFields(before) == "" and not has(sent, codecs.tuning.writeCommand),
    table.concat(sent, ","))
  check("a short read is reported as a failed read", lastReport().message == T().readFailed, lastReport().message)
end

print("A Save that is stopped while it loads leaves the page ready for the next one")
do
  resetFc()
  openPage()
  local before = snapshot()
  local realLoadScript = loadScript
  -- The stop falls into the function that reads the file, so no loader catches it.
  loadScript = function(path, ...)
    if string.find(path, "tasks/msp/api/pid_profile.lua", 1, true) then error("CPU limit", 0) end
    return realLoadScript(path, ...)
  end
  Page.getSaveConfirm(ctx)
  local ok, err = pcall(Page.onSave, ctx)
  loadScript = realLoadScript
  pump()
  check("(control) the stop goes on to whoever pressed Save, and nothing is written",
    not ok and string.find(tostring(err), "CPU limit", 1, true) ~= nil and changedFields(before) == "", err)
  check("the next Save is offered", canSave(), select(2, Page.canSave()))
  applyNow()
  check("and writes the changes", changedFields(before) ~= "", lastReport().message)
end

print("Ethos suite: A failed write is never committed")
do
  resetFc()
  openPage()
  local before = #reports
  local sent = applyNow(function(m)
    if m.command == codecs.rates.writeCommand then m.errorHandler(m, "refused"); return "handled" end
  end)
  check("no EEPROM commit after a failed write", not has(sent, EEPROM), table.concat(sent, ","))
  -- The first write is active and not stored: the save's own notice stays, with the restart that ends it.
  local result = (Pipeline.getProgress() or {}).result or {}
  check("the second write went out and was refused (control)", has(sent, codecs.rates.writeCommand) and result.check == nil, result.check)
  check("the failed write keeps the notice that offers the restart", Pipeline.hasOutcome() and Pipeline.offersRestart(result)
    and not result.verification and #reports == before, #reports > before and lastReport().message)
  Pipeline.dismiss()
  check("after a failed write the advice is still shown, not marked as saved", ui.view.actions[1] ~= T().applied
    and #ui.view.changes == 3 and canSave(), ui.view.actions[1])
  -- Refused at the first write: nothing is active, so there is nothing to restart for, and the page says it.
  resetFc()
  openPage()
  sent = applyNow(function(m)
    if m.command == codecs.tuning.writeCommand then m.errorHandler(m, "refused"); return "handled" end
  end)
  check("a refused first write is reported by the page", has(sent, codecs.tuning.writeCommand) and not has(sent, EEPROM) and not Pipeline.hasOutcome()
    and lastReport().message == T().writeFailed, lastReport().message)
  journal({})
end

print("An EEPROM write that never went out is a failed write: nothing can be stored, and the restart is offered")
do
  resetFc()
  openPage()
  local before = #reports
  local sent = applyNow(function(m)
    if m.command == EEPROM then m.__sentAt = nil; m.errorHandler(m, "cleared"); return "handled" end
  end)
  local result = (Pipeline.getProgress() or {}).result or {}
  check("it came to the EEPROM write, which was taken away (control)", has(sent, EEPROM) and result.step == "commit" and result.commitSent == false,
    tostring(result.commitSent))
  check("the notice with the restart stays", Pipeline.hasOutcome() and Pipeline.offersRestart(result) and #reports == before,
    #reports > before and lastReport().message)
  Pipeline.dismiss()
  journal({})
end

-- After every write went through, an EEPROM write that ends without its answer, refused or
-- stalled may still have been stored: the answer can be what was lost, and the firmware refuses it
-- only while armed and then stores on the disarm. The page must not promise that a restart undoes it.
print("An EEPROM write that is not confirmed is reported as maybe stored, not as undone at a restart")
do
  local cases = {
    { "unanswered", function(m) if m.command == EEPROM then return "error" end end },
    { "refused", function(m)
      if m.command == EEPROM then m.errorHandler(m, "refused"); return "handled" end
    end },
    { "stalled", function(m)
      -- No answer and no errorHandler: only the save's own 30 s backstop ends it
      if m.command == EEPROM then ticks = ticks + 3200; return "handled" end
    end },
  }
  for _, case in ipairs(cases) do
    resetFc()
    journal({})
    openPage()
    local sent = applyNow(case[2])
    check(case[1] .. ": the writes and the EEPROM write went out", has(sent, codecs.tuning.writeCommand)
      and has(sent, codecs.rates.writeCommand) and has(sent, EEPROM), table.concat(sent, ","))
    check(case[1] .. ": reported as not confirmed", lastReport().ok == false
      and lastReport().message == T().commitUnconfirmed, tostring(lastReport().message))
    check(case[1] .. ": the report says the changes may be stored", type(T().commitUnconfirmed) == "string"
      and string.find(T().commitUnconfirmed, "may already be stored", 1, true) ~= nil
      and string.find(T().commitUnconfirmed, "undone", 1, true) == nil, tostring(T().commitUnconfirmed))
    check(case[1] .. ": nothing is journalled", #(Journal.read(MCU) or {}) == 0)
    check(case[1] .. ": the advice is not marked as saved", ui.view.actions[1] ~= T().applied
      and #ui.view.changes == 3, ui.view.actions[1])
    check(case[1] .. ": the save has ended", not ui.applying and not Pipeline.isActive())
  end
  journal({})
end

print("Ethos suite: A read-back that differs is reported")
do
  resetFc()
  openPage()
  local sent = applyNow(function(m)
    if m.command == codecs.tuning.writeCommand then
      m.processReply(m, {})       -- the FC acks but keeps its value
      return "handled"
    end
  end)
  local result = Pipeline.getProgress().result
  check("different read-back fails before EEPROM", not has(sent, EEPROM) and result.verification
    and not result.saved and Pipeline.offersRestart(result))
  Pipeline.dismiss()
  journal({})
end

print("Ethos suite: Armed or offline, Save is unavailable")
do
  resetFc()
  openPage()
  mspState.lastArmed = true
  pump()
  check("disabled while armed", not canSave())
  mspState.lastArmed, mspState.lastConnected = false, false
  pump()
  check("disabled while the link is down", not canSave())
  -- The next connection reads the flight controller's id again; until then the session has none
  _G.rfsuite.session.mcu_id = nil
  pump()
  check("a link loss keeps the saved flights' advice on screen", shown("2m 27s, 1/5 flights")
    and #ui.view.changes == 3, ui.view.data)
  _G.rfsuite.session.mcu_id = MCU
  mspState.lastConnected = true
end

print("Ethos suite: While the last flight is being read, Save and erase wait")
do
  resetFc()
  openPage()
  _G.rfsuite.session.tuneCapture = { state = "reading", saved = 0 }
  pump()
  check("Save is disabled while reading", not canSave())
  check("erase is disabled while reading", Page.getHeaderActions().star == false)
  _G.rfsuite.session.tuneCapture.state = "idle"
  pump()
  check("Save comes back once the flight is in", canSave())
  check("erase comes back once the flight is in", Page.getHeaderActions().star == true)
  _G.rfsuite.session.tuneCapture.state = "failed"
  pump()
  check("a failed read leaves Save available on the saved flights", canSave())
  _G.rfsuite.session.tuneCapture = nil
end

print("Ethos suite: F is never applied without its rates")
do
  -- Betaflight rates: the rate change can only be given as a percentage
  local BETAFLIGHT = 1
  resetFc()
  fc.rates.rates_type = BETAFLIGHT
  flightRatesType = BETAFLIGHT
  openPage()
  check("nothing to apply when the rates can only be a percentage", not canSave())
  resetFlights()
end

print("Ethos suite: A shaking axis gets less P and nothing else")
do
  resetFc()
  flightRollShake = 49            -- the issue log's roll
  openPage()
  local before = snapshot()
  local _, confirm = applyNow()
  check("the confirm dialog lists P alone", confirm ~= nil and lineCount(confirm.message) == 2, confirm and confirm.message)
  check("roll P goes down one step", fc.tuning.pid_0_P == 58, "P " .. tostring(fc.tuning.pid_0_P))
  check("F and the rates are left for after the shake", changedFields(before) == "pid_0_P", changedFields(before))
  journal({})
  resetFc()
  flightRollShake = 14            -- below the shake limit: F and its rates as before
  openPage()
  _, confirm = applyNow()
  check("a calm axis gets its usual advice", confirm ~= nil and lineCount(confirm.message) == 4, confirm and confirm.message)
  resetFlights()
  journal({})
end

print("Ethos suite: Advice past a setting's limit is not given")
do
  -- Max rate 220: F 120 -> 96 would need it at 275, past the byte's 255
  resetFc()
  fc.rates.rates_1 = 220
  flightRoll = { sRate = 220 }
  openPage()
  check("neither F nor the rates are offered", not canSave())
  resetFlights()
end

-- The flight controller keeps less than the byte for some rates_types: ratesSettingLimits in
-- firmware fc/rc_rates.c, applied on every EEPROM write. A larger value is trimmed by the save, so
-- the advice must not offer it (#1142). Every case scales by F 120 -> 96, so by 1.25.
print("Differences from the Ethos suite: a rate stays within what its rates_type keeps (#1142)")
do
  local QUICK, ROTORFLIGHT = 5, 6
  -- What the page proposes for one starting rate: Save, the limit reason, and every change as
  -- field=value
  local function advise(ratesType, field, key, raw)
    resetFc()
    if ratesType then
      fc.rates.rates_type = ratesType
      flightRatesType = ratesType
    end
    fc.rates[field] = raw
    flightRoll = { [key] = raw }
    openPage()
    local writes = {}
    for _, c in ipairs(ui.view.changes) do writes[#writes + 1] = c.field .. "=" .. tostring(c.to) end
    table.sort(writes)
    local r = { offered = canSave(), limit = contains(ui.view.whys, T().whyLimit),
      writes = "," .. table.concat(writes, ",") .. "," }
    resetFlights()
    return r
  end
  local function refused(label, ratesType, field, key, raw)
    local r = advise(ratesType, field, key, raw)
    check(label, not r.offered and r.writes == ",," and r.limit, r.writes)
  end
  local function offered(label, ratesType, field, key, raw, to)
    local r = advise(ratesType, field, key, raw)
    check(label, r.offered and not r.limit and string.find(r.writes, ",pid_0_F=96,", 1, true) ~= nil
      and string.find(r.writes, "," .. field .. "=" .. to .. ",", 1, true) ~= nil, r.writes)
  end

  -- Actual keeps rc rate and max rate at 200 (2000 deg/s)
  refused("Actual: max rate 190 -> 238 is not offered, past the 200 it keeps", nil, "rates_1", "sRate", 190)
  offered("Actual: max rate 150 -> 188 is offered with F 96, within 200", nil, "rates_1", "sRate", 150, 188)
  refused("Actual: center sensitivity 170 -> 213 is not offered, past the 200 it keeps", nil, "rcRates_1", "rcRate", 170)
  offered("Actual: center sensitivity 150 -> 188 is offered with F 96, within 200", nil, "rcRates_1", "rcRate", 150, 188)

  -- Quick keeps max rate at 200 and rc rate at the byte's 255
  refused("Quick: max rate 190 -> 238 is not offered, past the 200 it keeps", QUICK, "rates_1", "sRate", 190)
  offered("Quick: max rate 150 -> 188 is offered with F 96, within 200", QUICK, "rates_1", "sRate", 150, 188)
  offered("Quick: rc rate 190 -> 238 is offered with F 96, within the 255 it keeps", QUICK, "rcRates_1", "rcRate",
    190, 238)

  -- Rotorflight keeps its rate at 200 (1000 deg/s)
  refused("Rotorflight: rate 170 -> 213 is not offered, past the 200 it keeps", ROTORFLIGHT, "rcRates_1", "rcRate", 170)
  offered("Rotorflight: rate 150 -> 188 is offered with F 96, within 200", ROTORFLIGHT, "rcRates_1", "rcRate", 150, 188)

  -- The check before the write holds the same ceiling: a confirmed change raised past it after
  -- the confirm writes nothing (201 still fits the byte, so only the ceiling refuses it)
  resetFc()
  fc.rates.rates_1 = 150
  flightRoll = { sRate = 150 }
  openPage()
  local before = snapshot()
  check("the write check: a valid proposal to start from", Page.getSaveConfirm(ctx) ~= nil and ui.snapshot ~= nil)
  local raised = false
  for _, c in ipairs(ui.snapshot and ui.snapshot.changes or {}) do
    if c.field == "rates_1" then c.to = 201; raised = true end
  end
  Page.onSave(ctx)
  local sent = pump()
  check("the write check: Actual max rate 201 after the confirm is refused, nothing written", raised
    and lastReport().message == T().range and changedFields(before) == ""
    and not has(sent, codecs.rates.writeCommand) and not has(sent, EEPROM),
    tostring(lastReport().message) .. " / " .. changedFields(before) .. " / " .. table.concat(sent, ","))
  resetFlights()

  -- At the ceiling, Apply writes what the flight controller keeps and the read-back matches
  resetFc()
  fc.rates.rates_1 = 160
  flightRoll = { sRate = 160 }
  openPage()
  applyNow()
  check("Actual: max rate 160 -> 200 is written and read back as saved", fc.rates.rates_1 == 200
    and lastReport().ok == true and lastReport().message == string.format(T().saved, 3),
    tostring(fc.rates.rates_1) .. " " .. tostring(lastReport().message))
  resetFlights()
  journal({})
end

print("Ethos suite: A full-stick rate cut is limited to one step")
do
  -- The response matches, but full stick reaches 100 of the 240 deg/s asked:
  -- the rates come down 20%, not to 100
  resetFc()
  flightRoll = { ffGain = 1.0, fullCount = 200, fullSatCount = 200, fullMaxRate = 100 }
  openPage()
  applyNow()
  check("the rates drop by 20%", fc.rates.rcRates_1 == 14 and fc.rates.rates_1 == 19,
    tostring(fc.rates.rcRates_1) .. "/" .. tostring(fc.rates.rates_1))
  check("F is left alone", fc.tuning.pid_0_F == 120, tostring(fc.tuning.pid_0_F))
  resetFlights()
  journal({})
end

print("Ethos suite: F is not offered when its rates round back to the same values")
do
  -- Centre sensitivity 1 and max rate 0: x1.25 rounds to 1 and 0 again
  resetFc()
  flightRoll = { rcRate = 1, sRate = 0 }
  openPage()
  check("no F change without a rate change", not canSave())
  resetFlights()
end

print("Ethos suite: P is raised at most 50% above the pilot's own P")
do
  -- The response matches and stops bounce back 20% with no I-term push: more P
  local bouncy = { ffGain = 1.0, fullCount = 0, releases = 20, meanRebound = 0.2, meanIterm = 0 }

  resetFc()
  flightRoll = bouncy
  journal({})
  openPage()
  local before = snapshot()
  applyNow()
  check("with no Apply record, P 70 -> 84", fc.tuning.pid_0_P == 84 and changedFields(before) == "pid_0_P",
    tostring(fc.tuning.pid_0_P) .. " " .. changedFields(before))

  -- The page raised the pilot's 50 twice already: 84 would be past 75
  resetFc()
  journal({
    { source = "tune_advisor", profile = 1, field = "pid_0_P", old = 50, new = 60 },
    { source = "tune_advisor", profile = 1, field = "pid_1_P", old = 50, new = 60 },
    { source = "tune_advisor", profile = 1, field = "pid_0_P", old = 60, new = 70 },
  })
  openPage()
  check("no more P past 1.5x the pilot's own", not canSave())

  -- The pilot set 70 by hand after the page's 50 -> 60: 70 is the pilot's own
  resetFc()
  journal({ { source = "tune_advisor", profile = 1, field = "pid_0_P", old = 50, new = 60 } })
  openPage()
  check("a P set by hand starts again from that P", canSave())
  journal({})
  resetFlights()
end

-- ---------------------------------------------------------------------------
print("Differences from the Ethos suite: the cyclic ring (#878)")
-- ---------------------------------------------------------------------------
do
  -- Full stick asks 240 deg/s; a ring of 60 % holds one axis at 144 (firmware flight/setpoint.c,
  -- ringLimit = curve(1) * ring / 100). The heli reaches 160, more than 80 % of 144.
  -- Stops settle (5% bounce-back), so nothing but the full-stick rule can change a setting.
  local full = { ffGain = 1.0, fullCount = 200, fullSatCount = 200, fullMaxRate = 160, meanRebound = 0.05 }
  resetFc()
  fc.rates.cyclic_ring = 60
  flightRoll = full
  openPage()
  check("a heli that reaches 80% of what the ring gives full stick gets no rate cut", not canSave()
    and #ui.view.changes == 0, table.concat(ui.view.actions, " | "))

  resetFc()
  flightRoll = full               -- control: ring 150 does not hold one axis
  openPage()
  check("the same flight at a ring of 150% gets the rate cut", canSave()
    and contains(ui.view.whys, string.format(T().whyFullFmt, 240, 160)), table.concat(ui.view.whys, " | "))

  resetFc()
  fc.rates.cyclic_ring = 60
  flightRoll = { ffGain = 1.0, fullCount = 200, fullSatCount = 200, fullMaxRate = 100, meanRebound = 0.05 }
  openPage()
  check("short of what the ring gives: one step, and the reason names the rate full stick is given",
    canSave() and contains(ui.view.whys, string.format(T().whyFullFmt, 144, 100)), table.concat(ui.view.whys, " | "))
  local sent = applyNow(function(m)
    if m.command == codecs.rates.command then fc.rates.cyclic_ring = 150 end
  end)
  check("a ring changed before the save is refused", not has(sent, EEPROM)
    and lastReport().message == T().changed, lastReport().message)

  -- Polar cyclic: the ring holds the Pitch curve (setpoint.c, rate = min(curve_pitch(dist), ringLimit))
  resetFc()
  fc.rates.cyclic_ring, fc.rates.cyclic_polarity = 60, 1
  flightRoll = full
  openPage()
  check("under polar cyclic the ring is applied to the Pitch curve", not canSave() and #ui.view.changes == 0,
    table.concat(ui.view.actions, " | "))
  resetFc()
  fc.rates.cyclic_polarity = 1    -- control: polar cyclic at a ring of 150
  openPage()
  check("under polar cyclic at a ring of 150% the Cyclic rates are cut", canSave()
    and contains(ui.view.actions, T().ratesCyclic), table.concat(ui.view.actions, " | "))
  resetFlights()
  journal({})
end

print("Differences from the Ethos suite: the pilot's own P (#980)")
do
  local bouncy = { ffGain = 1.0, fullCount = 0, releases = 20, meanRebound = 0.2, meanIterm = 0 }
  resetFc()
  flightRoll = bouncy
  -- The same two raises, on PID profile 2: not this profile's history
  journal({
    { source = "tune_advisor", profile = 2, field = "pid_0_P", old = 50, new = 60 },
    { source = "tune_advisor", profile = 2, field = "pid_0_P", old = 60, new = 70 },
  })
  openPage()
  check("advice on another PID profile is not followed: P 70 is the pilot's", canSave())

  -- A hand edit on the PIDs page after the advisor's raise: the edit is the pilot's P
  journal({
    { source = "tune_advisor", profile = 1, field = "pid_0_P", old = 50, new = 60 },
    { source = "pids", profile = 1, field = "pid_0_P", old = 60, new = 70 },
  })
  openPage()
  check("an entry from another page ends the walk: P 70 is the pilot's", canSave())

  journal({
    { source = "tune_advisor", profile = 1, field = "pid_0_P", old = 50, new = 60 },
    { source = "tune_advisor", profile = 1, field = "pid_0_P", old = 60, new = 70 },
  })
  openPage()
  check("control: the advisor's own raises on this profile cap it", not canSave()
    and contains(ui.view.whys, string.format(T().whyPMaxFmt, 40)), table.concat(ui.view.whys, " | "))

  -- The same journal, but it cannot be read: the pilot's own P cannot be told, so P is not
  -- raised at all, and the page says why. (No journal at all is no record: the Ethos case
  -- "with no Apply record, P 70 -> 84".)
  openFails[Journal.path(MCU)] = true
  openPage()
  check("a change journal that cannot be opened raises no P, and says so", not canSave()
    and contains(ui.view.whys, T().whyJournalUnread) and not contains(ui.view.actions, "->"),
    table.concat(ui.view.whys, " | "))
  openFails[Journal.path(MCU)] = nil
  -- A journal above the size it starts afresh at (over 64 KiB here, past what was read before)
  -- starts afresh when the page opens, before it is read: the advisor's own raises are carried
  -- into the new journal as one line, and cap P from the pilot's own P wherever they stood.
  local JPATH = Journal.path(MCU)
  local padding = string.rep('e(1761900003,"pids",1,"pid_2_P",1,2)\n', 2000)
  local function whys() return table.concat(ui.view.whys, " | ") end
  local function capped() return not canSave() and contains(ui.view.whys, string.format(T().whyPMaxFmt, 40))
    and not contains(ui.view.whys, T().whyJournalUnread) end
  local CARRIED = 'e(1761900004,"tune_advisor",1,"pid_0_P",50,70)\n'
  files[JPATH .. ".bak"] = nil
  files[JPATH] = string.rep('e(1761900000,"pids",1,"pid_2_P",1,2)\n', 2000)
    .. 'e(1761900001,"tune_advisor",1,"pid_0_P",50,60)\ne(1761900004,"tune_advisor",1,"pid_0_P",60,70)\n'
  local before = files[JPATH]
  openPage()
  check("own raises at the end of a large journal cap P; the journal starts afresh holding only them",
    #before > 65536 and capped() and files[JPATH] == CARRIED and files[JPATH .. ".bak"] == before, whys())
  files[JPATH .. ".bak"] = nil
  files[JPATH] = 'e(1761900001,"tune_advisor",1,"pid_0_P",50,60)\n'
    .. 'e(1761900004,"tune_advisor",1,"pid_0_P",60,70)\n' .. padding
  before = files[JPATH]
  openPage()
  check("own raises older than 64 KiB of other entries still cap P from the pilot's own P 50",
    #before > 65536 and capped() and files[JPATH] == CARRIED and files[JPATH .. ".bak"] == before, whys())
  files[JPATH .. ".bak"] = nil
  files[JPATH] = 'e(1761900001,"tune_advisor",1,"pid_0_P",50,60)\n' .. padding
    .. 'e(1761900004,"tune_advisor",1,"pid_0_P",60,70)\n'
  openPage()
  check("a chain of own raises with 64 KiB of other fields between them still counts from P 50",
    capped() and files[JPATH] == CARRIED, whys())
  files[JPATH .. ".bak"] = nil
  files[JPATH] = padding
  openPage()
  check("(control) one with no raise of roll's P raises it, and starts afresh empty",
    canSave() and not contains(ui.view.whys, T().whyJournalUnread) and files[JPATH] == "", whys())
  -- The other profile's chain and the other fields' chains are carried too, each as one line
  files[JPATH .. ".bak"] = nil
  files[JPATH] = 'e(1761900001,"tune_advisor",2,"pid_0_P",40,44)\ne(1761900002,"tune_advisor",1,"pid_0_P",50,60)\n'
    .. 'e(1761900005,"tune_advisor",2,"pid_0_P",44,48)\n' .. padding
    .. 'e(1761900006,"tune_advisor",1,"rcRates_1",40,50)\ne(1761900007,"tune_advisor",1,"pid_0_P",60,70)\n'
  openPage()
  check("every open chain is carried, each with the time of its last change: profile 2's P, profile 1's P, the rate",
    capped() and files[JPATH] == 'e(1761900005,"tune_advisor",2,"pid_0_P",40,48)\n'
      .. 'e(1761900007,"tune_advisor",1,"pid_0_P",50,70)\n'
      .. 'e(1761900006,"tune_advisor",1,"rcRates_1",40,50)\n', tostring(files[JPATH]))

  -- A start afresh that cannot be put in place leaves the journal as it was, and the page reads
  -- its newest part instead: the raises at its end still cap P. The next open tries again.
  files[JPATH .. ".bak"] = nil
  files[JPATH] = padding .. 'e(1761900001,"tune_advisor",1,"pid_0_P",50,60)\ne(1761900004,"tune_advisor",1,"pid_0_P",60,70)\n'
  before = files[JPATH]
  renameFails[JPATH] = true
  openPage()
  check("a start afresh that fails leaves the journal whole, read from its newest part: P still capped",
    capped() and files[JPATH] == before and files[JPATH .. ".bak"] == nil, whys())
  renameFails[JPATH] = nil
  files[JPATH .. ".new"] = nil
  openPage()
  check("the next open starts it afresh", capped() and files[JPATH] == CARRIED, whys())
  -- Cut short between its two renames: only the `.bak` stands, and it is a large journal (a start
  -- afresh only runs above the size). The open puts it back under its name and starts it afresh
  -- first, so own raises at its start still cap P.
  local parked = 'e(1761900001,"tune_advisor",1,"pid_0_P",50,60)\ne(1761900004,"tune_advisor",1,"pid_0_P",60,70)\n'
    .. padding
  files[JPATH .. ".bak"] = parked
  files[JPATH] = nil
  openPage()
  check("only a large .bak standing, own raises at its start: put back and started afresh, P still capped from 50",
    capped() and files[JPATH] == CARRIED and files[JPATH .. ".bak"] == parked, whys())
  -- (control) the same lone .bak read as it stands: from its newest part, the raises are not seen
  files[JPATH .. ".bak"], files[JPATH] = parked, nil
  local realLoadScript = loadScript
  loadScript = function(path, ...)
    local chunk = realLoadScript(path, ...)
    if not string.find(path, "lib/change_journal.lua", 1, true) then return chunk end
    return function() local m = chunk(); m.restore = nil; return m end
  end
  openPage()
  loadScript = realLoadScript
  check("(control) without putting it back first, the lone .bak is read from its newest part: P raised",
    canSave() and files[JPATH] == nil, whys())
  files[JPATH .. ".bak"] = nil

  -- A long journal (a thousand entries, about 40 kB) is read over many passes, and the walk
  -- still finds the advisor's own raises at its end
  local long = {}
  for i = 1, 998 do
    long[i] = string.format('e(%d,"pids",1,"pid_%d_F",%d,%d)', 1761800000 + i, i % 3, 100 + i % 7, 90 + i % 5)
  end
  long[#long + 1] = 'e(1761801000,"tune_advisor",1,"pid_0_P",50,60)'
  long[#long + 1] = 'e(1761801001,"tune_advisor",1,"pid_0_P",60,70)'
  files[Journal.path(MCU)] = table.concat(long, "\n") .. "\n"
  Page.onClose()
  opened = false
  files[TuneHistory.path(MCU)] = nil
  saveFlight()
  queue.entries = {}
  build()
  opened = true
  local journalPasses = 0
  for _ = 1, 200 do
    if ui.loadStep == "journal" then journalPasses = journalPasses + 1 end
    pass(nil, {})
  end
  check("a long journal is read over many passes and still caps P", journalPasses >= 30
    and not canSave() and contains(ui.view.whys, string.format(T().whyPMaxFmt, 40)),
    journalPasses .. " passes; " .. table.concat(ui.view.whys, " | "))
  journal({})
  resetFlights()
end

print("Differences from the Ethos suite: polar cyclic rate limits (#981)")
do
  -- Roll's own max rate 200 would need 250, past the 200 Actual keeps; under polar cyclic the flight controller uses the
  -- Pitch rates (24), which have room
  resetFc()
  fc.rates.rates_1, fc.rates.cyclic_polarity = 200, 1
  flightRoll = { sRate = 200 }
  openPage()
  check("F and the Cyclic rates are offered", canSave()
    and contains(ui.view.actions, T().ratesCyclic), table.concat(ui.view.actions, " | "))
  local before = snapshot()
  applyNow()
  check("the Pitch rate bytes are written, the Roll bytes left", changedFields(before) == "pid_0_F,rates_2,rcRates_2"
    and fc.rates.rcRates_2 == 23 and fc.rates.rates_2 == 30 and fc.rates.rates_1 == 200, changedFields(before))
  journal({})

  resetFc()
  -- Pitch max rate 190 would need 238, past the 200 Actual keeps
  fc.rates.rates_2, fc.rates.cyclic_polarity = 190, 1
  flightAxes[2] = { sRate = 190 }
  openPage()
  check("roll under polar cyclic is refused when the Pitch rates have no room", not canSave()
    and contains(ui.view.whys, T().whyLimit), table.concat(ui.view.whys, " | "))
  resetFlights()

  resetFc()
  openPage()
  fc.rates.cyclic_polarity = 1
  local sent = applyNow()
  check("polar cyclic switched on after the flights is refused", not has(sent, EEPROM)
    and lastReport().message == T().changed, lastReport().message)
end

print("Differences from the Ethos suite: I-term relax type (#983)")
do
  -- Stops bounce back 20% with the I-term pushing: Ethos lowers the cut-off 10 -> 8
  local pushing = { ffCount = 1500, ffCorr = 0.97, ffGain = 1.0, fullCount = 0, releases = 20,
    meanRebound = 0.2, meanIterm = 0.05, relaxCutoff = 10, shakeRms = 1 }
  resetFc()
  fc.profile.iterm_relax_type = 0
  flightRoll = pushing
  openPage()
  check("relax OFF: no cut-off advice on roll", not canSave() and not contains(ui.view.actions, "->"),
    table.concat(ui.view.actions, " | "))
  check("relax OFF: the reason says relax is off for this axis", contains(ui.view.whys, T().whyRelaxOff),
    table.concat(ui.view.whys, " | "))
  resetFlights()

  resetFc()
  fc.profile.iterm_relax_type = 1
  flightAxes[3] = pushing
  openPage()
  axisSetter(3)
  check("relax RP: no cut-off advice on yaw", not canSave() and contains(ui.view.whys, T().whyRelaxOff),
    table.concat(ui.view.whys, " | "))

  resetFc()                       -- control: RPY covers yaw
  openPage()
  axisSetter(3)
  check("relax RPY: yaw gets the cut-off advice", canSave(), table.concat(ui.view.actions, " | "))
  check("and it names the column of the PID Controller page", contains(ui.view.actions, " > Y:  10 -> 8"),
    table.concat(ui.view.actions, " | "))
  local before = snapshot()
  applyNow()
  check("relax RPY: yaw's cut-off is written", changedFields(before) == "iterm_relax_cutoff_2"
    and fc.profile.iterm_relax_cutoff_2 == 8, changedFields(before))
  journal({})

  resetFc()
  openPage()
  axisSetter(3)
  local sent = applyNow(function(m)
    if m.command == codecs.profile.command then fc.profile.iterm_relax_type = 1 end
  end)
  check("relax type changed to RP before the save: the cut-off is not written", not has(sent, EEPROM)
    and lastReport().message == T().changed, lastReport().message)
  resetFlights()
end

print("Differences from the Ethos suite: a shake with no P step (#985)")
do
  resetFc()
  flightRoll = { P = 1, shakeRms = 49, ffGain = 1.0 }
  openPage()
  check("the shake is the reason", contains(ui.view.whys, string.format(T().whyShakeOnlyFmt, 49)),
    table.concat(ui.view.whys, " | "))
  check("never beside 'answers the stick as asked'", not contains(ui.view.whys, T().whyOk),
    table.concat(ui.view.whys, " | "))
  check("nothing to save", not canSave())
  resetFlights()
end

print("Differences from the Ethos suite: the profiles the flights were flown on")
do
  -- Since #1166 the page shows the flights of the ACTIVE profiles; a flight on others is kept for them
  local function noteFor(pid, rate) return string.format(ui.text.noFlightProfileFmt or "?", pid, rate) end
  resetFc()
  flightContext = { pidProfile = 2, rateProfile = 1 }
  openPage()
  check("flown on another PID profile: no flight on the active ones, the page says so and Save is off",
    not canSave() and ui.view.data == noteFor(1, 1), ui.view.data)
  check("the active profiles are named", shown(string.format(T().profileFmt, 1, 1)))
  check("the profiles the last flight is kept under are named", contains(ui.view.whys,
    "The last flight is saved on PID 2, rates 1."), table.concat(ui.view.whys, " | "))
  profiles.pid = 2
  openPage(true)
  check("(control) with that PID profile active its flight is shown", ui.view.data ~= noteFor(2, 1)
    and shown(string.format(T().profileFmt, 2, 1)) and string.find(ui.view.data, "1/5", 1, true) ~= nil, ui.view.data)
  -- A status reply cut short before the profile bytes: their parser reads a missing byte as 0, so
  -- it would name PID 1, rates 1; the session's profiles are kept instead
  statusBytes = 20
  openPage(true)
  check("a status reply too short for the profiles keeps the session's (PID 2), not PID 1", ui.view.data ~= noteFor(1, 1)
    and shown(string.format(T().profileFmt, 2, 1)), ui.view.data)
  statusBytes = nil
  profiles.pid = 1

  -- The same values on both profiles: still another profile
  resetFc()
  flightContext = { pidProfile = 1, rateProfile = 2 }
  openPage()
  check("flown on another rate profile with the same values: Save is off", not canSave())

  -- Polar cyclic recorded on profile 2 is not used on profile 1
  resetFc()
  flightContext = { pidProfile = 2, rateProfile = 2, cyclicPolarity = 1 }
  openPage()
  check("polar cyclic of another profile is not used", not contains(ui.view.actions, T().ratesCyclic)
    and ui.view.data == noteFor(1, 1), table.concat(ui.view.actions, " | "))

  resetFc()
  flightContext = { unknownProfile = true }
  openPage()
  check("flights of unknown profiles are not shown: Save is off and the page says no flight is on the active ones",
    not canSave() and ui.view.data == noteFor(1, 1), ui.view.data)
  check("flights of unknown profiles: no profile to switch to is named", #ui.view.whys == 0,
    table.concat(ui.view.whys, " | "))
  resetFlights()
end

print("A profile the radio does not know")
do
  -- Neither the sensors nor the session name it, and the page's own status read is lost. The flight
  -- was flown on PID 1, rates 1. Save must never take over whatever the flight controller flies.
  local function lostStatus(m) if m.command == codecs.status.command then return "error" end end
  local function openUnknown()
    if opened then Page.onClose() end
    files[TuneHistory.path(MCU)] = nil
    saveFlight()
    queue.entries = {}
    build()
    opened = true
    pump(lostStatus)
  end
  for _, kind in ipairs({ "rate", "pid" }) do
    resetFc()
    resetFlights()
    journal({})
    profiles[kind] = nil
    boardPid, boardRate = kind == "pid" and 2 or 1, kind == "rate" and 2 or 1
    openUnknown()
    local before, offered = snapshot(), canSave()
    local sent = applyNow()
    check("the " .. kind .. " profile unknown and the flight controller on another one: nothing is written",
      offered and changedFields(before) == "" and not has(sent, codecs.tuning.writeCommand) and not has(sent, EEPROM)
      and lastReport().message == T().changed, tostring(offered) .. " / " .. table.concat(sent, ","))
    boardPid, boardRate = 1, 1
    openUnknown()
    before = snapshot()
    sent = applyNow()
    check("(control) the same with the flight controller on the profile flown: written and committed",
      changedFields(before) ~= "" and has(sent, EEPROM), table.concat(sent, ","))
    profiles[kind], boardPid, boardRate = 1, nil, nil
  end

  -- A saved flight that knows only one of its two profiles names none to switch to
  local path = TuneHistory.path(MCU)
  for _, missing in ipairs({ "nil,2", "2,nil" }) do
    resetFc()
    resetFlights()
    flightContext = { pidProfile = 2, rateProfile = 2 }
    files[path] = nil
    saveFlight()
    local n
    files[path], n = string.gsub(files[path], '(",)2,2,', "%1" .. missing .. ",")
    local ok, err = pcall(openPage, true)
    check("a flight saved with the profiles " .. missing .. ": the page opens and names no profile to switch to",
      n == 3 and ok and ui.flightCount == 1 and #ui.view.whys == 0 and not canSave(),
      ok and n .. " / " .. table.concat(ui.view.whys, " | ") or err)
  end
  resetFlights()
  resetFc()
  journal({})
end

print("Differences from the Ethos suite: flights per PID and rate profile (#1166)")
do
  local OTHER = "Flights on other profiles are kept for those profiles."
  -- An older flight with `older` as its context overrides, then the newest on profile 1 / 1
  local function twoFlights(older)
    resetFc()
    resetFlights()
    files[TuneHistory.path(MCU)] = nil
    files[TuneHistory.path(MCU) .. ".bak"] = nil
    flightContext = older
    saveFlight()
    flightContext = nil
    saveFlight()
    openPage(true)
  end
  local function seen() return ui.view.data .. " | " .. table.concat(ui.view.whys, " | ") end
  twoFlights(nil)
  check("(control) two flights on the same profiles: combined, no line about other profiles",
    shown("2/5") and not contains(ui.view.whys, OTHER), seen())
  twoFlights({ pidProfile = 2 })
  check("an older flight on another PID profile is not combined, and the first reason says it is kept",
    shown("1/5") and ui.view.whys[1] == OTHER, seen())
  -- Flown on PID 2 and landed on PID 1, which has an earlier flight: its advice is shown, not the last flight's
  resetFc()
  resetFlights()
  files[TuneHistory.path(MCU)] = nil
  files[TuneHistory.path(MCU) .. ".bak"] = nil
  saveFlight()
  flightContext = { pidProfile = 2 }
  saveFlight()
  flightContext = nil
  openPage(true)
  check("the last flight on other profiles: the first reason names them, and Save stays with the active ones",
    shown("1/5") and ui.view.whys[1] == "The last flight is saved on PID 2, rates 1. Switch to them to see its advice."
    and not contains(ui.view.whys, OTHER) and ui.view.tune.pidProfile == 1, seen())
  twoFlights({ rateProfile = 2 })
  check("an older flight on another rate profile is not combined, and the first reason says it is kept",
    shown("1/5") and ui.view.whys[1] == OTHER, seen())
  twoFlights({ unknownProfile = true })
  check("an older flight of unknown profiles is not combined, without the line", shown("1/5")
    and not contains(ui.view.whys, OTHER), seen())
  twoFlights({ cyclicRing = 80 })
  check("an older flight ended by another setting on the same profiles: no line about profiles", shown("1/5")
    and not contains(ui.view.whys, OTHER), seen())
  resetFlights()

  -- Reload while the status read is still out: only the newest read settles the profiles. A flight
  -- on PID 2 and one on PID 1; the stale read answers PID 2, the new one PID 1
  resetFc()
  files[TuneHistory.path(MCU)] = nil
  files[TuneHistory.path(MCU) .. ".bak"] = nil
  flightContext = { pidProfile = 2, rateProfile = 1 }
  saveFlight()
  flightContext = nil
  saveFlight()
  local function statusFor(pid)
    local buf = {}
    for i, b in ipairs(codecs.status.simulatorResponse) do buf[i] = b end
    buf[24], buf[26] = pid - 1, 0
    return buf
  end
  local function nextStatus()
    for _ = 1, 40 do
      ticks = ticks + 5
      Page.wakeup(ctx)
      for i, m in ipairs(queue.entries) do
        if m.command == codecs.status.command then return table.remove(queue.entries, i) end
      end
    end
  end
  if opened then Page.onClose() end
  queue.entries = {}
  build()
  opened = true
  local first = nextStatus()
  Page.onReload()
  local second = nextStatus()
  if first then first.processReply(first, statusFor(2)) end
  for _ = 1, 3 do ticks = ticks + 5; Page.wakeup(ctx) end
  if second then second.processReply(second, statusFor(1)) end
  queue.entries = {}
  pump()
  check("Reload while a status read is out: the stale reply does not settle the profiles, PID 1's flight is shown",
    first ~= nil and second ~= nil and ui.activePid == 1
      and ui.view.data ~= string.format(ui.text.noFlightProfileFmt or "?", 1, 1)
      and string.find(ui.view.data or "", "1/5", 1, true) ~= nil,
    tostring(first ~= nil) .. "/" .. tostring(second ~= nil) .. " / PID " .. tostring(ui.activePid) .. " / "
      .. tostring(ui.view.data))
  resetFlights()

  -- A profile switch while the page is open (the sensors, here the session): the flights of the
  -- new profiles are read without Reload, and the way back reads the first ones again
  resetFc()
  files[TuneHistory.path(MCU)] = nil
  files[TuneHistory.path(MCU) .. ".bak"] = nil
  flightContext = { pidProfile = 2, rateProfile = 1 }
  saveFlight()
  flightContext = nil
  profiles.pid = 1
  openPage(true)
  local noP1 = string.format(ui.text.noFlightProfileFmt or "?", 1, 1)
  check("(setup) opened on PID 1 with flights only on PID 2: no flight on the active profiles", ui.view.data == noP1,
    ui.view.data)
  profiles.pid = 2
  pump()
  check("switched to PID 2 while the page is open: its flight is read and shown without Reload",
    ui.activePid == 2 and string.find(ui.view.data or "", "1/5", 1, true) ~= nil
      and shown(string.format(T().profileFmt, 2, 1)),
    "PID " .. tostring(ui.activePid) .. " / " .. tostring(ui.view.data))
  profiles.pid = 1
  pump()
  check("switched back to PID 1: the page reads PID 1 again", ui.activePid == 1 and ui.view.data == noP1,
    "PID " .. tostring(ui.activePid) .. " / " .. tostring(ui.view.data))

  -- The switch while the flights are still being read (the profiles settled, the axes not built
  -- yet): the first look at the profiles after the read finds the switch too
  if opened then Page.onClose() end
  queue.entries = {}
  build()
  opened = true
  for _ = 1, 40 do
    ticks = ticks + 5
    Page.wakeup(ctx)
    local m = table.remove(queue.entries, 1)
    if m and m.command == codecs.status.command then m.processReply(m, statusReply())
    elseif m and m.command == Api.command then m.processReply(m, Api.simulatorResponseFor(1)) end
    if ui.activePid ~= nil and not ui.axes then break end
  end
  local midRead = ui.activePid == 1 and not ui.axes
  profiles.pid = 2
  pump()
  check("switched to PID 2 while the flights are read: PID 2's flight is shown once the read ends",
    midRead and ui.activePid == 2 and string.find(ui.view.data or "", "1/5", 1, true) ~= nil,
    tostring(midRead) .. " / PID " .. tostring(ui.activePid) .. " / " .. tostring(ui.view.data))
  profiles.pid = 1

  -- Read for PID 2, and back on PID 1, the profiles shown before, before that read ends (#1235)
  resetFlights()
  files[TuneHistory.path(MCU)] = nil
  files[TuneHistory.path(MCU) .. ".bak"] = nil
  saveFlight()
  for _, how in ipairs({ "Reload", "a newly saved flight" }) do
    openPage(true)
    local before = ui.activePid
    profiles.pid = 2
    if how == "Reload" then
      Page.onReload()
    else
      _G.rfsuite.session.tuneCapture = { saved = (ui.seenSaved or 0) + 1, savedMcu = MCU, state = "idle" }
    end
    for _ = 1, 40 do
      ticks = ticks + 5
      if wantBuild then build() end
      Page.wakeup(ctx)
      local m = table.remove(queue.entries, 1)
      if m and m.command == codecs.status.command then m.processReply(m, statusReply())
      elseif m and m.command == Api.command then m.processReply(m, Api.simulatorResponseFor(1)) end
      if ui.activePid == 2 and not ui.axes then break end
    end
    midRead = before == 1 and ui.activePid == 2 and not ui.axes
    profiles.pid = 1
    pump()
    check(how .. " on PID 2, back on PID 1 while the flights are read: PID 1's flight is shown",
      midRead and ui.activePid == 1 and string.find(ui.view.data or "", "1/5", 1, true) ~= nil,
      tostring(midRead) .. " / PID " .. tostring(ui.activePid) .. " / " .. tostring(ui.view.data))
    _G.rfsuite.session.tuneCapture = nil
  end

  -- Switched between the flight controller's answer (`answered`) and the pass that takes it, on
  -- which the radio reports `radio`; `start` begins the read
  local function answerOnItsWay(start, answered, radio)
    profiles.pid = answered
    start()
    for _ = 1, 40 do
      ticks = ticks + 5
      Page.wakeup(ctx)
      if queue.entries[1] and queue.entries[1].command == codecs.status.command then break end
    end
    local asked = table.remove(queue.entries, 1)
    local answer = statusReply()
    profiles.pid = radio
    asked.processReply(asked, answer)
  end
  local function savedFlight()
    _G.rfsuite.session.tuneCapture = { saved = (ui.seenSaved or 0) + 1, savedMcu = MCU, state = "idle" }
  end
  local function shows(pid)
    return ui.activePid == pid and (string.find(ui.view.data or "", "1/5", 1, true) ~= nil) == (pid == 1),
      "PID " .. tostring(ui.activePid) .. " / " .. tostring(ui.view.data)
  end
  profiles.pid = 2
  openPage(true)
  answerOnItsWay(Page.onReload, 2, 1)
  pump()
  check("switched to PID 1 while the answer for PID 2 was on its way: PID 1's flight is shown", shows(1))
  -- The radio lags behind the flight controller and then agrees with it; the next switch is seen too
  profiles.pid = 1
  openPage(true)
  answerOnItsWay(Page.onReload, 2, 1)
  profiles.pid = 2
  pump()
  local agreed = ui.activePid == 2
  answerOnItsWay(savedFlight, 2, 1)
  pump()
  local ok, detail = shows(1)
  check("the same once more, after a difference that settled by itself: PID 1's flight is shown", agreed and ok,
    tostring(agreed) .. " / " .. detail)
  _G.rfsuite.session.tuneCapture = nil

  -- Switched during the read, and once more during the reread it caused, back or on to a third one:
  -- each answer is out of date when it is taken
  for _, kind in ipairs({ "pid", "rate" }) do
    for start, last in ipairs({ 3, 2 }) do     -- opened on 1 and on to 3; opened on 2 and back to 2
      profiles.pid, profiles.rate = 1, 1
      profiles[kind] = start
      openPage(true)
      local offered = canSave()
      profiles[kind] = 2
      Page.onReload()
      local answers, unsafe = 0, false
      for _ = 1, 400 do
        ticks = ticks + 5
        if wantBuild then build() end
        Page.wakeup(ctx)
        local m = table.remove(queue.entries, 1)
        if m and m.command == codecs.status.command then
          local answer = statusReply()
          answers = answers + 1
          if answers == 1 then profiles[kind] = 1 elseif answers == 2 then profiles[kind] = last end
          m.processReply(m, answer)
        elseif m and m.command == Api.command then m.processReply(m, Api.simulatorResponseFor(1)) end
        if ui.axes and ui["active" .. (kind == "pid" and "Pid" or "Rate")] ~= profiles[kind] and canSave() then unsafe = true end
      end
      check("opened on " .. kind .. " profile " .. start .. ", read on 2, on 1 at the answer, on " .. last .. " at the next: the page is on it, in three reads",
        string.find(ui.view.data or "", "PID " .. profiles.pid .. ", rates " .. profiles.rate, 1, true) ~= nil
          and answers == 3 and ui.loadStep == nil, tostring(ui.view.data) .. ", " .. answers .. " status reads")
      check("the same: Save is never offered for another profile's flights (control: offered on profile 1 before it)",
        offered == (start == 1) and not unsafe and not canSave(), tostring(offered) .. " / " .. tostring(unsafe))
    end
  end
  profiles.pid, profiles.rate = 1, 1

  -- Where the radio and the flight controller name different profiles for good, the page settles
  local function statusReads(sent)
    local n = 0
    for _, command in ipairs(sent) do if command == codecs.status.command then n = n + 1 end end
    return n
  end
  openPage(true)
  boardPid = 2
  Page.onReload()
  local reads = statusReads(pump())
  check("the radio on PID 1 and the flight controller on PID 2: the flights are not read again and again",
    reads >= 1 and reads <= 2 and ui.loadStep == nil, reads .. " status reads")
  boardPid = nil
  resetFlights()
end

-- ---------------------------------------------------------------------------
print("F and its rates stay within 0.6-1/0.6 of the pilot's own (#1174)")
do
  local A = "tune_advisor"
  local function reasons() return table.concat(ui.view.whys, " | ") end
  local function belowF(pct) return string.format(T().whyFBelowFmt, pct, T().pidsPage) end
  local function ratesChanged()
    for _, c in ipairs(ui.view.changes or {}) do
      if c.key == "rcRate" or c.key == "sRate" then return true end
    end
    return false
  end

  -- A series through the real Save: roll F 120 hot, Actual 18/24. Each Save is recorded in the
  -- change journal, and the next flight is flown on what it wrote.
  resetFc()
  journal({})
  openPage()
  applyNow()
  check("step 1 through Save: F 120 -> 96, rates 18/24 -> 23/30", fc.tuning.pid_0_F == 96
    and fc.rates.rcRates_1 == 23 and fc.rates.rates_1 == 30,
    fc.tuning.pid_0_F .. " " .. fc.rates.rcRates_1 .. "/" .. fc.rates.rates_1)
  flightRoll = { F = 96, rcRate = 23, sRate = 30 }
  openPage()
  applyNow()
  check("step 2 through Save: F 96 -> 77 (64% of 120), rates 23/30 -> 29/37", fc.tuning.pid_0_F == 77
    and fc.rates.rcRates_1 == 29 and fc.rates.rates_1 == 37,
    fc.tuning.pid_0_F .. " " .. fc.rates.rcRates_1 .. "/" .. fc.rates.rates_1)
  flightRoll = { F = 77, rcRate = 29, sRate = 37, releases = 20, meanRebound = 0.2, meanIterm = 0 }
  openPage()
  check("a third step (77 -> 62, under 0.6 x 120) is not given, and the reasons say how far F is",
    not canSave() and contains(ui.view.whys, T().whyFast) and contains(ui.view.whys, belowF(36))
    and not contains(ui.view.actions, "->"), reasons())
  check("nor are the stops told to fix FF first, nor P raised", not contains(ui.view.whys, "Fix FF first")
    and not contains(ui.view.whys, "More P"), reasons())
  local entries = Journal.read(MCU) or {}
  check("the journal holds what the two Saves wrote, on the profiles Save names", #entries == 6
    and entries[4].field == "pid_0_F" and entries[4].old == 96 and entries[4].new == 77 and entries[4].profile == 1
    and entries[5].field == "rcRates_1" and entries[6].field == "rates_1" and entries[6].profile == 1, #entries)

  -- A hand edit of F on the PIDs page ends the chain: the edited F is the pilot's own
  journal({
    { source = A, profile = 1, field = "pid_0_F", old = 120, new = 96 },
    { source = A, profile = 1, field = "pid_0_F", old = 96, new = 77 },
    { source = "pids", profile = 1, field = "pid_0_F", old = 77, new = 77 },
  })
  fc.tuning.pid_0_F, fc.rates.rcRates_1, fc.rates.rates_1 = 77, 29, 37
  flightRoll = { F = 77, rcRate = 29, sRate = 37 }
  openPage()
  check("(control) after an entry from another page F 77 is the pilot's own: a step is given", canSave(), reasons())
  resetFlights()

  -- Rounding: two steps from F 97 land at 62, just under 0.64 x 97 -- still inside 0.6 x 97
  resetFc()
  journal({
    { source = A, profile = 1, field = "pid_0_F", old = 97, new = 78 },
    { source = A, profile = 1, field = "rcRates_1", old = 40, new = 50 },
    { source = A, profile = 1, field = "rates_1", old = 64, new = 80 },
  })
  fc.tuning.pid_0_F, fc.rates.rcRates_1, fc.rates.rates_1 = 78, 50, 80
  flightRoll = { F = 78, rcRate = 50, sRate = 80 }
  openPage()
  applyNow()
  check("the second step from F 97 is given: 78 -> 62, rates 50/80 -> 63/101", fc.tuning.pid_0_F == 62
    and fc.rates.rcRates_1 == 63 and fc.rates.rates_1 == 101,
    fc.tuning.pid_0_F .. " " .. fc.rates.rcRates_1 .. "/" .. fc.rates.rates_1)
  resetFlights()

  -- The other way: the heli is slower than the stick, F goes up. F 100 raised twice to 144; a
  -- third raise (173) is past 100 / 0.6.
  resetFc()
  journal({
    { source = A, profile = 1, field = "pid_0_F", old = 100, new = 120 },
    { source = A, profile = 1, field = "pid_0_F", old = 120, new = 144 },
  })
  fc.tuning.pid_0_F = 144
  flightRoll = { F = 144, ffGain = 0.7 }
  openPage()
  check("slow: a third raise of F is not given, and the reasons say how far above it is", not canSave()
    and contains(ui.view.whys, T().whySlow)
    and contains(ui.view.whys, string.format(T().whyFAboveFmt, 44, T().pidsPage)), reasons())
  journal({ { source = A, profile = 1, field = "pid_0_F", old = 100, new = 120 } })
  fc.tuning.pid_0_F = 120
  flightRoll = { F = 120, ffGain = 0.7 }
  openPage()
  check("(control) slow: the second raise (120 -> 144) is given", canSave(), reasons())

  -- A step back toward the pilot's own is never refused, even from outside the bound (a journal
  -- written before the bound): F 100 lowered four times to 41, then the heli is slow
  journal({
    { source = A, profile = 1, field = "pid_0_F", old = 100, new = 80 },
    { source = A, profile = 1, field = "pid_0_F", old = 80, new = 64 },
    { source = A, profile = 1, field = "pid_0_F", old = 64, new = 51 },
    { source = A, profile = 1, field = "pid_0_F", old = 51, new = 41 },
  })
  fc.tuning.pid_0_F = 41
  flightRoll = { F = 41, ffGain = 0.7 }
  openPage()
  check("a raise back toward the pilot's own F is given from outside the bound", canSave(), reasons())
  resetFlights()

  -- A step landing exactly on 3/5 of the pilot's own is given (compared in integers: on a radio
  -- with 32-bit floats 100 x 0.6 is a hair above 60)
  resetFc()
  journal({
    { source = A, profile = 1, field = "pid_0_F", old = 100, new = 80 },
    { source = A, profile = 1, field = "pid_0_F", old = 80, new = 75 },
  })
  fc.tuning.pid_0_F = 75
  flightRoll = { F = 75 }
  openPage()
  applyNow()
  check("a step landing exactly on 60% of the pilot's own F is given: 75 -> 60", fc.tuning.pid_0_F == 60,
    tostring(fc.tuning.pid_0_F))
  resetFlights()

  -- Slow: F goes up and its rates down; the rates were cut twice by full stick already (own 30)
  resetFc()
  journal({
    { source = A, profile = 1, field = "rcRates_1", old = 30, new = 24 },
    { source = A, profile = 1, field = "rcRates_1", old = 24, new = 19 },
  })
  fc.rates.rcRates_1 = 19
  flightRoll = { rcRate = 19, ffGain = 0.7 }
  openPage()
  check("slow: an F raise whose rates would fall under 60% of their own is not given", not canSave()
    and contains(ui.view.whys, string.format(T().whyRatesBelowFmt, 37, T().ratesPage)), reasons())
  resetFlights()

  -- Yaw has its own F and its own rate row: own F 156 lowered twice to 100, a third step is not given
  resetFc()
  journal({
    { source = A, profile = 1, field = "pid_2_F", old = 156, new = 125 },
    { source = A, profile = 1, field = "pid_2_F", old = 125, new = 100 },
  })
  fc.tuning.pid_2_F = 100
  flightAxes[3] = { F = 100, ffGain = 1.3, ffCount = 1500, ffCorr = 0.97 }
  openPage()
  axisSetter(3)
  check("yaw: a third F step is not given, and the reasons say how far F is", not canSave()
    and contains(ui.view.whys, belowF(36)), reasons())
  journal({ { source = A, profile = 1, field = "pid_2_F", old = 125, new = 100 } })
  openPage()
  axisSetter(3)
  check("(control) yaw: one step after the pilot's 125 is given", canSave(), reasons())
  axisSetter(1)
  resetFlights()

  -- Polar cyclic: roll's and pitch's F steps both scale the Cyclic (Pitch) rate row. Its own
  -- 18/24 were raised to 29/38 already; one more roll step (x1.25) would take it past 18 / 0.6.
  resetFc()
  fc.rates.cyclic_polarity = 1
  fc.tuning.pid_0_F, fc.rates.rcRates_2, fc.rates.rates_2 = 96, 29, 38
  journal({
    { source = A, profile = 1, field = "pid_0_F", old = 120, new = 96 },
    { source = A, profile = 1, field = "rcRates_2", old = 18, new = 23 },
    { source = A, profile = 1, field = "rates_2", old = 24, new = 30 },
    { source = A, profile = 1, field = "pid_1_F", old = 120, new = 96 },
    { source = A, profile = 1, field = "rcRates_2", old = 23, new = 29 },
    { source = A, profile = 1, field = "rates_2", old = 30, new = 38 },
  })
  flightRoll = { F = 96 }
  flightAxes[2] = { rcRate = 29, sRate = 38 }
  openPage()
  check("polar cyclic: roll's F step is not given when the Cyclic rates would pass their bound", not canSave()
    and contains(ui.view.whys, string.format(T().whyRatesAboveFmt, 61, T().ratesPage)), reasons())
  journal({ { source = A, profile = 1, field = "pid_0_F", old = 120, new = 96 } })
  openPage()
  check("(control) polar cyclic: with the Cyclic rates the pilot's own, the step is given", canSave(), reasons())
  resetFlights()

  -- A full-stick cut counts toward the rates' bound too: own 30/40, cut twice to 18/24 already
  resetFc()
  journal({
    { source = A, profile = 1, field = "rcRates_1", old = 30, new = 24 },
    { source = A, profile = 1, field = "rates_1", old = 40, new = 32 },
    { source = A, profile = 1, field = "rcRates_1", old = 24, new = 18 },
    { source = A, profile = 1, field = "rates_1", old = 32, new = 24 },
  })
  flightRoll = { ffGain = 1.0, fullCount = 200, fullSatCount = 200, fullMaxRate = 100 }
  openPage()
  check("a third full-stick cut is not given, and the reasons say how far below the rates are", not ratesChanged()
    and contains(ui.view.whys, string.format(T().whyRatesBelowFmt, 40, T().ratesPage)), reasons())

  -- The journal cannot be read: no F step (how far F already is cannot be told), but a
  -- full-stick cut is still given
  openFails[Journal.path(MCU)] = true
  openPage()
  check("with the journal unread a full-stick cut is still given", ratesChanged(), reasons())
  resetFlights()
  resetFc()
  openPage()
  check("with the journal unread no F step is given, and the reasons say why", not canSave()
    and contains(ui.view.whys, T().whyJournalUnread) and not contains(ui.view.actions, "->"), reasons())
  openFails[Journal.path(MCU)] = nil
  journal({})
  resetFlights()
end

print("The change journal starts afresh after a Save that leaves it above its size")
do
  local JPATH = Journal.path(MCU)
  local function reasons() return table.concat(ui.view.whys, " | ") end
  resetFc()
  journal({})
  files[JPATH .. ".bak"] = nil
  openPage()
  applyNow()
  -- Other pages' entries up to just under the size it starts afresh at
  local line = 'e(1761900003,"pids",1,"pid_2_P",1,2)\n'
  local pad = (Journal.ROTATE_AT - #files[JPATH]) // #line
  files[JPATH] = files[JPATH] .. string.rep(line, pad)
  local beforeSave = #files[JPATH]
  flightRoll = { F = 96, rcRate = 23, sRate = 30 }
  openPage()
  local unchangedOnOpen = #files[JPATH] == beforeSave and files[JPATH .. ".bak"] == nil
  applyNow()
  local text = files[JPATH] or ""
  check("the Save's append passes the size; on the next passes the journal starts afresh with F and both rates",
    unchangedOnOpen and beforeSave <= Journal.ROTATE_AT and fc.tuning.pid_0_F == 77
    and #(files[JPATH .. ".bak"] or "") > Journal.ROTATE_AT and lineCount(text) == 3
    and string.find(text, '"pid_0_F",120,77)', 1, true) and string.find(text, '"rcRates_1",18,29)', 1, true)
    and string.find(text, '"rates_1",24,37)', 1, true), text)
  check("no step of it ran while the save was in progress", compactSteps.total > 10 and compactSteps.applying == 0,
    compactSteps.applying .. " of " .. compactSteps.total .. " steps while applying")
  flightRoll = { F = 77, rcRate = 29, sRate = 37, releases = 20, meanRebound = 0.2, meanIterm = 0 }
  openPage()
  check("the next open bounds F from the pilot's own 120 as before: no third step",
    not canSave() and contains(ui.view.whys, string.format(T().whyFBelowFmt, 36, T().pidsPage)), reasons())

  -- A step that raises ends the start afresh as failed: the open still finishes, reading the
  -- journal's newest part, and the journal is left as it was
  journal({})
  resetFc()
  flightRoll = { ffGain = 1.0, fullCount = 0, releases = 20, meanRebound = 0.2, meanIterm = 0 }
  files[JPATH] = string.rep(line, 600) .. 'e(1761900001,"tune_advisor",1,"pid_0_P",50,60)\n'
    .. 'e(1761900002,"tune_advisor",1,"pid_0_P",60,70)\n'
  local big = files[JPATH]
  compactRaises = true
  openPage()
  compactRaises = false
  check("a start afresh that raises does not hold the open: the read finishes from the newest part",
    ui.runtime.historyRead == true and ui.compactJob == nil and files[JPATH] == big
    and not canSave() and contains(ui.view.whys, string.format(T().whyPMaxFmt, 40)), reasons())
  journal({})
  files[JPATH .. ".bak"] = nil
  resetFlights()
end

print("From the review")
-- ---------------------------------------------------------------------------
do
  -- F 100 hot at 1.53 on Actual 36/100: F 100 -> 80 with 36 -> 45 and 100 -> 125. Every line the
  -- screen shows is one Save writes. (Within the 200 Actual keeps the rates fit.)
  resetFc()
  fc.tuning.pid_0_F, fc.rates.rcRates_1, fc.rates.rates_1 = 100, 36, 100
  flightRoll = { F = 100, ffGain = 1.53, rcRate = 36, sRate = 100 }
  openPage()
  local lines = 0
  for _, s in ipairs(ui.view.actions) do if string.find(s, "->", 1, true) then lines = lines + 1 end end
  check("hot F at its limit, F100, gain 1.53, Actual 36/100: the screen shows exactly what Save writes",
    lines == #ui.view.changes and #ui.view.changes == 3, lines .. " lines, " .. #ui.view.changes .. " changes")
  resetFc()
  fc.tuning.pid_0_F, fc.rates.rcRates_1, fc.rates.rates_1 = 100, 36, 170
  flightRoll = { F = 100, ffGain = 1.53, rcRate = 36, sRate = 170 }
  openPage()
  check("hot F with no room in the rates, F100, gain 1.53, Actual 36/170: no proposal", not canSave()
    and not contains(ui.view.actions, "->") and contains(ui.view.whys, T().whyLimit))

  resetFc()
  flightRoll = { F = 100, ffGain = 1.2, rcRate = 1, sRate = 1 }
  openPage()
  check("F whose rates round back to the same values, F100, gain 1.2, Actual 1/1: no F", not canSave()
    and not contains(ui.view.actions, "->"),
    table.concat(ui.view.actions, " | "))

  resetFc()
  fc.rates.rcRates_1, fc.rates.rates_1 = 120, 140
  flightRoll = { rcRate = 120, sRate = 140 }
  openPage()
  applyNow()
  check("rate range: Actual 120/140 hot FF: raised to 150/175, not clamped",
    fc.rates.rcRates_1 == 150 and fc.rates.rates_1 == 175 and fc.tuning.pid_0_F == 96,
    tostring(fc.rates.rcRates_1) .. "/" .. tostring(fc.rates.rates_1))
  resetFlights()
  journal({})
end

-- ---------------------------------------------------------------------------
print("The shake rule (from the payload version 2 cases)")
-- ---------------------------------------------------------------------------
do
  -- F matches the stick and stops bounce back 15%: on its own, the stop rule raises P 50 -> 60
  local function roll(o)
    local base = { P = 50, F = 100, ffGain = 1.0, meanRebound = 0.15, meanIterm = 0.003, releases = 35,
      shakeCount = 2000, shakeRms = 49 }
    for k, v in pairs(o or {}) do base[k] = v end
    return base
  end
  resetFc()
  flightRoll = roll()
  openPage()
  check("shaking 49 deg/s: Stops shows the shake", shown("Shaking 49 deg/s"))
  check("shaking 49 deg/s: P is lowered one step", shown(":  50 -> 42"))
  check("shaking 49 deg/s: P is not raised", not shown(":  50 -> 60"))
  check("shaking 49 deg/s: the reason names the shake", shown("Shakes 49 deg/s at centre stick"))
  check("shaking 49 deg/s: P is the only change", #ui.view.changes == 1)

  flightRoll = roll({ ffGain = 1.53 })
  openPage()
  check("F off and shaking: Response still shows the mismatch", shown("53% faster than asked"))
  check("F off and shaking: F is left alone", not shown(":  100 ->"))
  check("F off and shaking: P down is the only change", shown(":  50 -> 42") and #ui.view.changes == 1)

  -- Full stick asks 720 deg/s (Actual 36/72) and the heli reaches 400 with the cyclic at its limit
  local full = { rcRate = 36, sRate = 72, fullCount = 200, fullSatCount = 150, fullMaxRate = 400 }
  flightRoll = roll({ shakeRms = 3.0, rcRate = full.rcRate, sRate = full.sRate, fullCount = full.fullCount,
    fullSatCount = full.fullSatCount, fullMaxRate = full.fullMaxRate })
  openPage()
  check("full stick short, calm: the rates come down one step (control)", shown(":  720 -> 580"))
  flightRoll = roll({ rcRate = full.rcRate, sRate = full.sRate, fullCount = full.fullCount,
    fullSatCount = full.fullSatCount, fullMaxRate = full.fullMaxRate })
  openPage()
  check("full stick short, shaking: the rates are left alone", not shown(":  720 ->"))
  check("full stick short, shaking: P down is the only change", shown(":  50 -> 42") and #ui.view.changes == 1)

  flightRoll = roll({ shakeRms = 14.9 })
  openPage()
  check("calm (14.9 deg/s): Stops shows the bounce-back", shown("15% bounce-back"))
  check("calm (14.9 deg/s): P is raised one step", shown(":  50 -> 60"))

  flightRoll = roll({ shakeCount = 499 })
  openPage()
  check("too little centred stick (499 samples): P is raised one step", shown(":  50 -> 60"))

  flightRoll = roll({ P = 1 })
  openPage()
  check("shaking with P at 1: Stops shows the shake", shown("Shaking 49 deg/s"))
  check("shaking with P at 1: no P change", not shown(":  1 ->"))
  resetFlights()
end

-- ---------------------------------------------------------------------------
print("This suite's page: opening, the saved flights and Clear")
-- ---------------------------------------------------------------------------
do
  resetFc()
  openPage()
  check("Flight data names the time and the flights combined", shown("2m 27s, 1/5 flights"))
  check("only the combined figures stay: no flights table", ui.flights == nil and ui.axes ~= nil)
  Page.onClose()
  opened = false
  queue.entries = {}
  build()
  opened = true
  pump()
  check("the page opens again after a close", canSave() and ui.runtime ~= nil and ui.runtime.historyRead == true)

  -- A second flight saved while the page is open, by the capture in this Lua state
  _G.rfsuite.session.tuneCapture = { state = "idle", saved = 0, savedMcu = MCU }
  pump()
  saveFlight()
  _G.rfsuite.session.tuneCapture.saved = 1
  pump()
  check("a flight saved while open is read in", shown("4m 54s, 2/5 flights"))
  _G.rfsuite.session.tuneCapture = nil

  -- Stopped while it loads what it asks the flight controller with, Clear has erased nothing yet.
  Page.onStar(ctx)
  identityStops = true
  local cleared = pcall(assert(dialogs[#dialogs], "clear confirmation missing").onConfirm)
  identityStops = false
  check("a Clear that is stopped as it loads leaves the saved flights", not cleared and files[TuneHistory.path(MCU)] ~= nil)

  Page.onStar(ctx)
  assert(dialogs[#dialogs], "clear confirmation missing").onConfirm()
  local reset
  for _, message in ipairs(queue.entries) do if message.command == Api.writeCommand then reset = message end end
  check("Clear queues a session-bound reset", reset and reset.sendIf and reset.sendIf(reset))
  _G.rfsuite.session.mcu_id = MCU .. "-other"
  check("Clear cannot reset another board", reset and reset.sendIf and not reset.sendIf(reset))
  _G.rfsuite.session.mcu_id = MCU
  local sent = pump()
  check("Clear erases the saved flights", files[TuneHistory.path(MCU)] == nil)
  check("Clear resets the flight controller's statistics", has(sent, Api.writeCommand), table.concat(sent, ","))
  check("after Clear: no flight saved, and the page says so", shown(T().noFlight) and not canSave())
  check("with no saved flight the page names no profiles the flights were flown on",
    not shown(T().profileUnknown))

  _G.rfsuite.session.mcu_id = nil
  openPage(true)
  check("no aircraft: the page says to connect", shown(T().noAircraft))
  _G.rfsuite.session.mcu_id = MCU

  openPage()
  local sentProbe = {}
  Page.onReload()
  for _ = 1, 20 do pass(function(m) if m.command == Api.command then return { 1 } end end, sentProbe) end
  check("firmware without the command: Needs newer firmware", shown(T().unsupported) and not canSave())

  -- Another flight controller is connected while the page stays open: its firmware is asked
  -- afresh, and the answer of the one before does not stand for it
  _G.rfsuite.session.mcu_id = "def456"
  local sentOther = {}
  for _ = 1, 30 do pass(nil, sentOther) end
  check("another flight controller is asked again and not shown as needing newer firmware",
    has(sentOther, Api.command) and not ui.unsupported and not shown(T().unsupported), table.concat(sentOther, ","))
  _G.rfsuite.session.mcu_id = "ghi789"
  local sentThird = {}
  for _ = 1, 30 do pass(function(m) if m.command == Api.command then return { 1 } end end, sentThird) end
  check("(control) one that refuses the command is shown as needing newer firmware", ui.unsupported
    and shown(T().unsupported))
  _G.rfsuite.session.mcu_id = MCU
end

print("A reply layout newer than this suite reads")
do
  -- The probe's reply as the simulator sends it, with the payload version byte replaced
  local function probeVersion(version)
    local buf = {}
    for i, v in ipairs(Api.simulatorResponseFor(1)) do buf[i] = v end
    buf[1] = version
    return function(m) if m.command == Api.command then return buf end end
  end
  -- The firmware's error reply, as the queue hands it on: the bytes are the board's and say
  -- nothing, the flag the queue sets on the message does
  local function errorReply(bytes)
    return function(m)
      if m.command ~= Api.command then return nil end
      m.__errorReply = true
      m.processReply(m, bytes)
      return "handled"
    end
  end
  local NEWER = "Needs newer RFSuite"

  openPage()
  Page.onReload()
  pump(probeVersion(Api.PAYLOAD_VERSION + 1))
  check("a newer payload version says the suite needs updating, not the firmware",
    shown(NEWER) and not shown("Needs newer firmware") and not canSave(), ui.view.data)

  Page.onReload()
  pump(probeVersion(Api.PAYLOAD_VERSION - 1))
  check("an older payload version still says the firmware needs updating",
    shown("Needs newer firmware") and not shown(NEWER) and not canSave(), ui.view.data)

  Page.onReload()
  pump(errorReply({ Api.PAYLOAD_VERSION + 2 }))
  check("the error reply needs newer firmware whatever its bytes",
    shown("Needs newer firmware") and not shown(NEWER) and not canSave(), ui.view.data)

  local wrongLength = {}
  for i, v in ipairs(Api.simulatorResponseFor(1)) do wrongLength[i] = v end
  wrongLength[#wrongLength + 1] = 0
  Page.onReload()
  pump(function(m) if m.command == Api.command then return wrongLength end end)
  check("a version-3 reply of another length still needs newer firmware",
    shown("Needs newer firmware") and not shown(NEWER), ui.view.data)

  Page.onReload()
  pump(probeVersion(Api.PAYLOAD_VERSION + 1))
  Page.onReload()
  pump()
  check("(control) after a newer reply, Reload answered in this suite's layout shows the flights again",
    not ui.unsupported and not shown(NEWER) and not shown("Needs newer firmware") and canSave(), ui.view.data)
end

print("No flight saved")
do
  -- The probe's reply with the board's seconds set: what the flight controller measured since it
  -- was last cleared
  local function probeWith(seconds)
    local buf = {}
    for i, v in ipairs(Api.simulatorResponseFor(1)) do buf[i] = v end
    buf[3], buf[4] = seconds % 256, math.floor(seconds / 256)
    return function(m) if m.command == Api.command then return buf end end
  end
  local function reopen(seconds)
    openPage(true)
    Page.onReload()
    pump(probeWith(seconds))
  end

  clearCard()
  resetFc()
  reopen(0)
  check("no flight saved: Flight data says so instead of a zero time", ui.view.data == T().noFlight
    and shown(T().noFlight) and not shown("0m 00s"), ui.view.data)
  check("no flight saved: no 'needs more flying' and no stops figure", ui.view.response == "-"
    and ui.view.stops == "-", tostring(ui.view.response) .. " / " .. tostring(ui.view.stops))
  check("no flight saved: the suggestion says what saves a flight", ui.view.actions[1] == T().actNoFlight
    and #ui.view.actions == 1, table.concat(ui.view.actions, " | "))
  check("no flight saved: the reasons name the widgets and the ARM sensor", contains(ui.view.whys, T().whyNoFlight)
    and contains(ui.view.whys, T().whyNoFlightArm), table.concat(ui.view.whys, " | "))
  check("no flight saved and the board holds none: no unsaved time is named", #ui.view.whys == 2,
    table.concat(ui.view.whys, " | "))
  check("no flight saved: nothing to Save", not canSave())

  reopen(119)
  check("the board holds a flight nobody saved: its time is named first",
    ui.view.whys[1] == string.format(T().whyUnsavedFmt, 1, 59) and ui.view.data == T().noFlight,
    table.concat(ui.view.whys, " | "))

  _G.rfsuite.session.tuneCapture = { state = "failed", saved = 0 }
  reopen(119)
  check("the capture gave up: 'last flight not read' stands above the suggestion",
    ui.view.actions[1] == T().notRead and ui.view.actions[2] == T().actNoFlight, table.concat(ui.view.actions, " | "))
  _G.rfsuite.session.tuneCapture = nil

  -- Control: one saved flight brings back the flight time and the advice
  openPage()
  check("(control) with a saved flight the page shows its time, not 'no flight saved'",
    not shown(T().noFlight) and string.find(ui.view.data, "1/5", 1, true) ~= nil, ui.view.data)

  -- A saved flight whose roll line does not read: the other axes still count, so the page must
  -- not say that no flight was saved
  local path = TuneHistory.path(MCU)
  local torn, n = string.gsub(files[path], '"roll"', '"rolx"', 1)
  assert(n == 1, "the saved flight has no roll line")
  files[path] = torn
  ui.selected = 1
  Page.onReload()
  pump()
  check("a saved flight with an unreadable roll line: roll does not say 'no flight saved'",
    not shown(T().noFlight), ui.view.data)
  ui.selected = 2
  Page.onReload()
  pump()
  check("(control) the same flight's pitch line still counts", not shown(T().noFlight)
    and string.find(ui.view.data, "1/5", 1, true) ~= nil, ui.view.data)
  ui.selected = 1
end

print()
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
