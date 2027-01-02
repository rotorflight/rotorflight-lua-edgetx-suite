-- Setup > Mixer > Tail, Trims and Geometry: the live override (app/pages/lib/live_override.lua) driven through
-- the real pages and the real MSP API modules, with the queue, the controls and the dialogs stubbed.
-- Run from the repository root: lua5.3 bin/mixer/verify_live_override.lua

local failures = 0
local checks = 0
local function check(cond, label)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print("FAIL " .. label)
  end
end
local function equal(actual, expected, label)
  check(actual == expected, string.format("%s: expected %s, got %s", label, tostring(expected), tostring(actual)))
end

local ticks = 1000
function getTime() return ticks end
local function advance(seconds) ticks = ticks + math.floor(seconds * 100 + 0.5) end

local queue = { messages = {}, busy = false }
function queue:isProcessed() return not self.busy end
-- Writes stay unanswered here, but for those that switch the override on, and the question whether the firmware lets an
-- override end by itself: no, as 4.6.0 says. Firmware that does is driven by bin/msp/verify_override_lapses.lua.
function queue:add(message)
  if message.completeOnErrorReplyAttempt then
    message.__errorReply = message.command == 196
    message.processReply(message, {})
    return true
  end
  self.messages[#self.messages + 1] = message
  if message.command == 191 and message.sendIf then message.processReply(message, {}) end
  return true
end
local function clearQueue() queue.messages = {}; queue.busy = false end
local function commands()
  local out = {}
  for i, m in ipairs(queue.messages) do out[i] = m.command end
  return table.concat(out, ",")
end
local function reply(bytes)
  local message = table.remove(queue.messages, 1)
  if not message then return nil end
  message.processReply(message, bytes)
  return message
end

local uncertain = false
local Armed = {
  isArmed = function() return false end,
  isUncertain = function() return uncertain end,
  changeCount = function() return 0 end
}

local fields = {}
local function capture(label, opts, onSelect)
  fields[label] = { opts = opts or {}, onSelect = onSelect }
  return 40
end
local Controls = {
  STATIC_SECTION_H = 50,
  appendStaticSectionHeader = function() return 50 end,
  appendNumberField = function(_, _, _, _, label, opts) return capture(label, opts) end,
  appendComboSelect = function(_, _, _, _, label, _, _, onSelect, opts) return capture(label, opts, onSelect) end
}

local lastDialog = nil
local ConfirmDialog = {
  show = function(definition)
    lastDialog = definition
    if definition.onConfirm then definition.onConfirm() end
    return true
  end
}

-- The save pipeline is stubbed with its phase: "write" from start until finishSave() ends it, as
-- the real one reports through getProgress() while a step or the EEPROM commit is ahead.
local saveRequest = nil
local savePhase = nil
local SavePipeline = { unstored = function() return false end,
  PHASE = { WRITE = "write", COMMIT = "commit" },
  takeResult = function() end,
  start = function(request) saveRequest = request; savePhase = "write"; return true end,
  getProgress = function() return savePhase and { phase = savePhase } or nil end
}
-- The pipeline's own order: onSaved after the EEPROM commit, then onDone. `held` is a run whose
-- overlay was dismissed: its onDone waits until the page claims the outcome, possibly much later.
local function finishSave(status, held)
  savePhase = nil
  if not saveRequest then return end
  if status == "done" and saveRequest.onSaved then saveRequest.onSaved() end
  if not held then saveRequest.onDone({ status = status, saved = status == "done" }) end
end

local Common = {
  pageT = function() return function(_, _, fallback) return fallback end end,
  failPageRead = function() error("page read failed") end,
  resetPageState = function(ui)
    ui.loaded = false
    ui.dirty = false
    ui.runtime = nil
  end
}

-- The helper logs through the logger lib/log.lua publishes as rfsuite.Log; every line is kept,
-- so a check can ask for one.
local logged = {}
local Log = {
  emitf = function(tag, level, fmt, ...) logged[#logged + 1] = level .. " " .. tag .. ": " .. string.format(fmt, ...) end
}
local function loggedLine(pattern)
  for _, line in ipairs(logged) do
    if string.find(line, pattern) then return line end
  end
  return nil
end

-- The card roots, as lib/require.lua publishes them before any page is loaded.
_G.rfsuite = {
  session = { apiVersion = "12.10", fblConnected = true },
  paths = dofile("src/rfsuite/lib/paths.lua"),
  Log = Log
}

local state = { queue = queue }
local stubs = {
  ["app/pages/settings/common.lua"] = Common,
  ["ui/controls.lua"] = Controls,
  ["tasks/msp/runtime.lua"] = dofile("bin/settings_core/reader_world.lua")(
    assert(loadfile("bin/accounting/stubs/page_identity.lua"))()({ getState = function() return state end })),
  ["ui/loading_overlay.lua"] = { append = function() end },
  ["ui/confirm_dialog.lua"] = ConfirmDialog,
  ["tasks/msp/save_pipeline.lua"] = SavePipeline,
  ["lib/armed.lua"] = Armed,
  ["ui/palette.lua"] = { muted = 1, border = 2, text = 3 }
}
local real = {
  ["tasks/msp/api/mixer_config.lua"] = true,
  ["tasks/msp/api/get_mixer_input_yaw.lua"] = true,
  ["tasks/msp/api/get_mixer_input_pitch.lua"] = true,
  ["tasks/msp/api/get_mixer_input_roll.lua"] = true,
  ["tasks/msp/api/get_mixer_input_collective.lua"] = true,
  ["app/pages/lib/live_override.lua"] = true,
  ["lib/override_timeout.lua"] = true,
  ["tasks/msp/api/mixer_override.lua"] = true,
  ["lib/settings_core/record_reader.lua"] = true
}
-- How often each module was asked for, so a check can tell whether a page loaded one at all.
local loads = {}
function loadScript(path)
  local relative = string.match(path, "/SCRIPTS/RFSUITE/core/(.+)$")
  if relative then loads[relative] = (loads[relative] or 0) + 1 end
  if stubs[relative] then return function() return stubs[relative] end end
  if real[relative] then return assert(loadfile("src/rfsuite/" .. relative)) end
  error("unexpected loadScript path: " .. tostring(path))
end
-- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
assert(loadfile("src/rfsuite/lib/require.lua"))()

-- MIXER_CONFIG: main_rotor_dir, tail_rotor_mode, tail_motor_idle, tail_center_trim (S16), ...
local function mixerConfig(tailMode, trimRaw)
  local lo = trimRaw % 256
  local hi = math.floor(trimRaw / 256) % 256
  return { 0, tailMode, 0, lo, hi, 1, 0, 17, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
end
local YAW_INPUT = { 250, 0, 30, 251, 226, 4 }

local function payloadTrim(message)
  if message.command ~= 43 then return nil end
  local lo, hi = message.payload[4], message.payload[5]
  local v = hi * 256 + lo
  if v >= 0x8000 then v = v - 0x10000 end
  return v
end

local function freshPage(name)
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/setup/mixer/" .. name .. "/page.lua"))())
  return page
end

local ctx = { requestRebuild = function() end, children = {}, x = 0, y = 0, w = 800, h = 416 }
local function build(page)
  fields = {}
  ctx.children = {}
  page.build(ctx)
end

------------------------------------------------------------------------------------------------
-- Tail
------------------------------------------------------------------------------------------------
local function openTail(tailMode, trimRaw)
  clearQueue()
  saveRequest = nil
  savePhase = nil
  local page = freshPage("tail")
  page.wakeup(ctx)
  reply(mixerConfig(tailMode, trimRaw))
  reply(YAW_INPUT)
  clearQueue()
  build(page)
  return page
end

do
  local page = openTail(1, 0)
  check(type(page.onStar) == "function", "tail: the page has a * action")
  equal(page.getHeaderActions().star, false, "tail: * not offered for a motorised tail")
  page.onClose()
end

do
  local page = openTail(0, 0)
  equal(page.getHeaderActions().star, true, "tail: * offered for variable pitch, nothing edited")
  fields["Yaw Calibration"].opts.set(260)
  equal(page.getHeaderActions().star, false, "tail: * not offered once another field is edited")
  equal(page.onStar and page.onStar({}) or false, false, "tail: * refuses with an unsaved edit")
  equal(#queue.messages, 0, "tail: nothing sent by a refused *")
  page.onClose()
end

do
  local page = openTail(0, 120)
  lastDialog = nil
  uncertain = true
  page.onStar({})
  uncertain = false
  check(lastDialog ~= nil and string.find(lastDialog.message, "The flight controller does not report whether it is armed", 1, true) == 1,
    "tail: the confirm says so first when the armed state is unknown")
  equal(commands(), "191", "tail: override on is one MSP_SET_MIXER_OVERRIDE")
  local m = queue.messages[1]
  equal(m and m.payload[1], 3, "tail: override index is the stabilized yaw input")
  equal(m and m.payload[2], 0, "tail: override value lo is 0 (hold at centre)")
  equal(m and m.payload[3], 0, "tail: override value hi is 0")
  clearQueue()

  build(page)
  -- The other settings are shown as text, not as controls: a disabled control that holds the
  -- focus keeps EXIT from the tool. The trim is the one control.
  equal(fields["Tail Mode"], nil, "tail: Tail Mode is no control while the override is on")
  equal(fields["Yaw Direction"], nil, "tail: Yaw Direction is no control")
  equal(fields["Yaw Calibration"], nil, "tail: Yaw Calibration is no control")
  equal(fields["Yaw CW Limit"], nil, "tail: Yaw CW Limit is no control")
  equal(fields["Yaw CCW Limit"], nil, "tail: Yaw CCW Limit is no control")
  check(fields["Yaw Center Trim"] ~= nil and fields["Yaw Center Trim"].opts.enabled ~= false,
    "tail: Yaw Center Trim drawn and editable")
  local shown = {}
  for _, child in ipairs(ctx.children) do
    if child.type == "label" and type(child.text) == "string" then shown[child.text] = true end
    check(child.type ~= "choice" and child.type ~= "numberEdit" and child.type ~= "button",
      "tail: nothing focusable besides the trim is built while the override is on")
  end
  check(shown["Tail Mode"] and shown["Variable Pitch"], "tail: Tail Mode still shown, as text")
  check(shown["Yaw Direction"] and shown["Yaw Calibration"] and shown["Yaw CW Limit"]
    and shown["Yaw CCW Limit"], "tail: the other settings still shown, as text")

  -- 12 = 1.2 degrees -> raw round(12 * 100 / 24) = 50
  fields["Yaw Center Trim"].opts.set(12)
  page.wakeup(ctx)
  equal(#queue.messages, 0, "tail: no write right after the change")
  advance(0.3)
  page.wakeup(ctx)
  equal(#queue.messages, 0, "tail: no write before 0.5 s without change")
  advance(0.25)
  page.wakeup(ctx)
  equal(commands(), "43", "tail: one MSP_SET_MIXER_CONFIG once the trim settled")
  equal(queue.messages[1] and payloadTrim(queue.messages[1]), 50, "tail: the live write carries the trim")
  equal(queue.messages[1] and queue.messages[1].payload[2], 0, "tail: the live write keeps the tail mode read")
  clearQueue()
  advance(1)
  page.wakeup(ctx)
  equal(#queue.messages, 0, "tail: an unchanged trim is not sent again")

  -- a busy queue holds the write back until it is free
  fields["Yaw Center Trim"].opts.set(24)
  page.wakeup(ctx)
  advance(0.6)
  queue.busy = true
  page.wakeup(ctx)
  equal(#queue.messages, 0, "tail: no live write while the queue is busy")
  queue.busy = false
  page.wakeup(ctx)
  equal(commands(), "43", "tail: the held write goes out once the queue is free")
  clearQueue()

  page.onClose()
  equal(commands(), "43,191", "tail: leaving without Save puts the trim back, then releases the override")
  equal(queue.messages[1] and payloadTrim(queue.messages[1]), 120, "tail: the rollback carries the trim read")
  local off = queue.messages[2]
  equal(off and off.payload[1], 3, "tail: release is for the yaw input")
  equal(off and (off.payload[3] * 256 + off.payload[2]), 2501, "tail: release value is 2501")
end

do
  local page = openTail(0, 0)
  page.onStar({})
  clearQueue()
  build(page)
  fields["Yaw Center Trim"].opts.set(-10)
  page.onSave({})
  check(saveRequest ~= nil, "tail: Save goes through the save pipeline")
  equal(saveRequest and #saveRequest.steps, 2, "tail: Save writes MIXER_CONFIG and the yaw input")
  equal(saveRequest and saveRequest.reboot, false, "tail: Save with the override on does not restart")
  finishSave("done")
  clearQueue()
  page.onClose()
  equal(commands(), "191", "tail: after Save, leaving only releases the override")
end

-- Leaving while a save is still on its way: no rollback between the save's steps.
do
  local page = openTail(0, 120)
  page.onStar({})
  clearQueue()
  build(page)
  fields["Yaw Center Trim"].opts.set(12)
  page.wakeup(ctx)
  advance(0.6)
  page.wakeup(ctx)
  clearQueue()
  page.onSave({})
  page.onClose()
  equal(commands(), "191", "tail: leaving during a save queues no rollback, only the release")
  finishSave("done")
end

-- The page module is kept between visits: once that save has ended, the next visit rolls back again.
do
  local page = openTail(0, 120)
  page.onStar({})
  clearQueue()
  build(page)
  fields["Yaw Center Trim"].opts.set(12)
  page.onSave({})
  page.onClose()
  finishSave("done", true)
  clearQueue()
  page.wakeup(ctx)
  reply(mixerConfig(0, 50))
  reply(YAW_INPUT)
  clearQueue()
  build(page)
  page.onStar({})
  clearQueue()
  build(page)
  fields["Yaw Center Trim"].opts.set(24)
  page.wakeup(ctx)
  advance(0.6)
  page.wakeup(ctx)
  clearQueue()
  page.onClose()
  equal(commands(), "43,191", "tail: a later visit of the same page rolls back after an earlier save ended")
  equal(queue.messages[1] and payloadTrim(queue.messages[1]), 50, "tail: that rollback carries this visit's read")
end

-- A save that fails after its configuration write: leaving still puts the record read back.
do
  local page = openTail(0, 120)
  page.onStar({})
  clearQueue()
  build(page)
  fields["Yaw Center Trim"].opts.set(12)
  page.onSave({}) -- before the live write was due
  finishSave("failed")
  clearQueue()
  page.onClose()
  equal(commands(), "43,191", "tail: after a failed save, leaving puts the trim back, then releases")
  equal(queue.messages[1] and payloadTrim(queue.messages[1]), 120, "tail: the rollback after a failed save carries the trim read")
end

------------------------------------------------------------------------------------------------
-- Trims
------------------------------------------------------------------------------------------------
local function openTrims(trimRaw)
  clearQueue()
  saveRequest = nil
  savePhase = nil
  local page = freshPage("trims")
  page.wakeup(ctx)
  reply(mixerConfig(0, trimRaw))
  clearQueue()
  build(page)
  return page
end

do
  local page = openTrims(165)
  local yaw = fields["Yaw. trim"]
  check(yaw ~= nil, "trims: yaw trim shown for a variable-pitch tail")
  equal(yaw and yaw.opts.get(), 40, "trims: yaw trim reads in 0.1 degree (165 raw -> 4.0)")
  equal(yaw and yaw.opts.display(40), "4.0°", "trims: yaw trim displayed in degrees")
  equal(yaw and yaw.opts.max, 250, "trims: yaw trim range is +-25.0 degrees")

  page.onStar({})
  equal(commands(), "191,191,191,191", "trims: override on holds all four inputs")
  for i = 1, 4 do
    equal(queue.messages[i] and queue.messages[i].payload[1], i, "trims: override input " .. i)
  end
  clearQueue()

  yaw.opts.set(25) -- 2.5 degrees -> raw round(2500 / 24) = 104
  page.wakeup(ctx)
  equal(commands(), "43", "trims: the first change goes out at once (periodic)")
  equal(queue.messages[1] and payloadTrim(queue.messages[1]), 104, "trims: degrees are written back as raw")
  clearQueue()
  fields["Roll trim"].opts.set(10)
  advance(0.1)
  page.wakeup(ctx)
  equal(#queue.messages, 0, "trims: at most one write per 200 ms")
  advance(0.15)
  page.wakeup(ctx)
  equal(commands(), "43", "trims: the next change goes out after 200 ms")
  clearQueue()

  page.onClose()
  equal(commands(), "43,191,191,191,191", "trims: leaving puts the trims back, then releases the four inputs")
  for i = 1, 4 do
    local release = queue.messages[i + 1]
    equal(release and release.payload[1], i, "trims: release " .. i .. " is for input " .. i)
    equal(release and (release.payload[3] * 256 + release.payload[2]), 2501, "trims: release " .. i .. " value is 2501")
  end
  equal(queue.messages[1] and payloadTrim(queue.messages[1]), 165, "trims: the rollback carries the yaw trim read")
end

do
  local page = openTrims(0)
  fields["Pitch trim"].opts.set(-20)
  page.onSave({})
  check(saveRequest ~= nil, "trims: Save goes through the save pipeline")
  equal(saveRequest and #saveRequest.steps, 1, "trims: Save writes MIXER_CONFIG once")
  equal(saveRequest and saveRequest.steps[1].command, 43, "trims: the save step is MSP_SET_MIXER_CONFIG")
  equal(saveRequest and saveRequest.reboot, false, "trims: Save does not restart")
  equal(#queue.messages, 0, "trims: Save queues nothing of its own beside the pipeline")
  page.onClose()
end

do
  local page = openTrims(165)
  page.onStar({})
  clearQueue()
  fields["Pitch trim"].opts.set(30)
  page.onSave({})
  page.onClose()
  equal(commands(), "191,191,191,191", "trims: leaving during a save queues no rollback, only the release")
  finishSave("done")
end

do
  local page = openTrims(165)
  page.onStar({})
  clearQueue()
  fields["Pitch trim"].opts.set(30)
  page.onSave({})
  finishSave("failed")
  clearQueue()
  page.onClose()
  equal(commands(), "43,191,191,191,191", "trims: after a failed save, leaving puts the trims back, then releases")
end

------------------------------------------------------------------------------------------------
-- Swash Geometry
------------------------------------------------------------------------------------------------
-- `pitch` and `roll`, when given, answer those input reads instead of their simulator responses.
local function openGeometry(pitch, roll)
  clearQueue()
  saveRequest = nil
  savePhase = nil
  local page = freshPage("swashgeometry")
  page.wakeup(ctx)
  -- The read is a chain of four, each queued from the reply before it.
  for i = 1, 4 do
    local m = queue.messages[1]
    if not m then break end
    reply((i == 2 and pitch) or (i == 3 and roll) or m.simulatorResponse)
  end
  clearQueue()
  build(page)
  return page
end

local function payloads(messages, from, to)
  local out = {}
  for i = from, to do
    local m = messages[i]
    out[#out + 1] = m and (tostring(m.command) .. ":" .. table.concat(m.payload or {}, ",")) or "-"
  end
  return table.concat(out, " | ")
end

local function overrideValue(m)
  return m and m.payload and (m.payload[3] * 256 + m.payload[2]) or nil
end

-- What the board's own records write as: a save of a visit that changed nothing.
local boardWrite
do
  local page = openGeometry()
  page.onSave({})
  local steps = saveRequest and saveRequest.steps or {}
  local fake = {}
  for i, s in ipairs(steps) do fake[i] = { command = s.command, payload = s.payload } end
  boardWrite = payloads(fake, 1, 4)
  finishSave("done")
  page.onClose()
  check(#steps == 4, "geometry: Save writes the mixer configuration and the three inputs")
  -- The oracle itself, against the read fixture rather than through Save: each input record goes
  -- back with its index and exactly the bytes it was read with.
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/get_mixer_input_pitch.lua"))()
  check(string.find(boardWrite, "171:2," .. table.concat(api.simulatorResponse, ","), 1, true) ~= nil,
    "geometry: an unchanged save writes the pitch input exactly as read")
end

do
  loads["app/pages/lib/live_override.lua"] = nil
  _G.rfsuite.clearAllModules() -- nothing of the pages before is held, as in a tool just opened
  local page = openGeometry()
  equal(page.getHeaderActions().help, true, "geometry: the header offers ?")
  equal(loads["app/pages/lib/live_override.lua"], nil, "geometry: the override helper is not loaded before *")
  check(fields["Cyclic Calibration"] and fields["Cyclic Calibration"].opts.helpText ~= nil,
    "geometry: rows carry an inline help text")

  lastDialog = nil
  uncertain = true
  page.onStar({})
  uncertain = false
  check(loads["app/pages/lib/live_override.lua"] ~= nil, "geometry: * loads the override helper")
  check(lastDialog ~= nil and string.find(lastDialog.message, "The flight controller does not report whether it is armed", 1, true) == 1,
    "geometry: the confirm says so first when the armed state is unknown")
  equal(commands(), "191,191,191,191", "geometry: setup mode holds all four inputs")
  for i = 1, 4 do
    local m = queue.messages[i]
    equal(m and m.payload[1], i, "geometry: override input " .. i)
    equal(overrideValue(m), 2502, "geometry: override " .. i .. " is the passthrough value")
  end
  clearQueue()
  build(page)
  check(fields["Cyclic Calibration"] ~= nil, "geometry: the rows stay editable in setup mode")

  local before = fields["Cyclic Calibration"].opts.get()
  fields["Cyclic Calibration"].opts.set(before + 50)
  page.wakeup(ctx)
  equal(commands(), "43,171,171,171", "geometry: a change goes out as the four records at once")
  local live = payloads(queue.messages, 1, 4)
  check(live ~= boardWrite, "geometry: the live write carries the change")
  clearQueue()
  advance(1)
  page.wakeup(ctx)
  equal(#queue.messages, 0, "geometry: an unchanged value is not sent again")

  -- A write the board did not answer goes out again on the next due pass.
  fields["Geo Correction"].opts.set(10)
  advance(0.25)
  page.wakeup(ctx)
  local lost = queue.messages[1]
  clearQueue()
  if lost and lost.errorHandler then lost.errorHandler(lost, "timeout") end
  advance(0.25)
  page.wakeup(ctx)
  equal(commands(), "43,171,171,171", "geometry: an unanswered live write is sent again")
  clearQueue()

  logged = {}
  page.onClose()
  equal(commands(), "43,171,171,171,191,191,191,191",
    "geometry: leaving without Save puts the records back, then releases the four inputs")
  equal(payloads(queue.messages, 1, 4), boardWrite, "geometry: the rollback carries the records read")
  for i = 5, 8 do
    equal(overrideValue(queue.messages[i]), 2501, "geometry: release " .. (i - 4) .. " value is 2501")
  end
  check(loggedLine("rollback: the board's record queued") ~= nil, "geometry: the rollback is logged")
end

-- Reload without Save puts the records back before it reads again.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.wakeup(ctx)
  clearQueue()
  page.onReload({})
  equal(commands(), "43,171,171,171,42", "geometry: Reload puts the records back, then reads")
  equal(payloads(queue.messages, 1, 4), boardWrite, "geometry: the Reload rollback carries the records read")
  page.onClose()
end

-- After a Save that reached EEPROM, leaving only releases.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.wakeup(ctx)
  clearQueue()
  page.onSave({})
  equal(saveRequest and saveRequest.reboot, false, "geometry: Save does not restart")
  finishSave("done")
  clearQueue()
  page.onClose()
  equal(commands(), "191,191,191,191", "geometry: after Save, leaving only releases the override")
end

-- Leaving while a save is still writing: no rollback between the save's steps.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.onSave({})
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.onClose()
  equal(commands(), "191,191,191,191", "geometry: leaving during a save queues no rollback, only the release")
  finishSave("done")
end

-- A save that fails after its writes may have reached RAM: the page stays unsaved, and leaving puts
-- the records read back.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.onSave({}) -- before the live write was due
  logged = {}
  finishSave("failed")
  clearQueue()
  page.onClose()
  equal(commands(), "43,171,171,171,191,191,191,191",
    "geometry: after a failed save, leaving puts the records back, then releases")
  equal(payloads(queue.messages, 1, 4), boardWrite, "geometry: that rollback carries the records read")
  check(loggedLine("save not stored") ~= nil, "geometry: the failed save is logged")
end

-- Switching setup mode off keeps what went out live a trial: leaving still puts it back.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.wakeup(ctx)
  clearQueue()
  page.onStar({})
  equal(commands(), "191,191,191,191", "geometry: * again releases the four inputs")
  clearQueue()
  page.onClose()
  equal(commands(), "43,171,171,171", "geometry: leaving after * off still puts the records back, with nothing left to release")
end

-- The page module is kept between visits: a second visit of the same module starts clean.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Phase Angle"].opts.set(fields["Phase Angle"].opts.get() + 10)
  page.wakeup(ctx)
  clearQueue()
  page.onClose()
  clearQueue()
  -- the same module, a new visit
  page.wakeup(ctx)
  for _ = 1, 4 do
    local m = queue.messages[1]
    if not m then break end
    reply(m.simulatorResponse)
  end
  clearQueue()
  build(page)
  equal(page.getHeaderActions().star, true, "geometry: a second visit offers * once its read is done")
  page.onStar({})
  equal(commands(), "191,191,191,191", "geometry: a second visit switches setup mode on again")
  clearQueue()
  page.onClose()
  equal(commands(), "191,191,191,191", "geometry: a second visit with nothing edited only releases")
end

-- A raw value the screen cannot show exactly: a pitch limit of 1001 reads as 12.0 degrees, which
-- writes back as 1000. A change that is set back again must leave the board's raw values as read,
-- and a live write must not move a field nobody changed.
do
  -- rate 250, min -1001 (u16 64535), max 1001: the order the parser reads them
  local pitch = { 250, 0, 23, 252, 233, 3 }
  local page = openGeometry(pitch)
  page.onSave({})
  local steps = saveRequest and saveRequest.steps or {}
  local fake = {}
  for i, st in ipairs(steps) do fake[i] = { command = st.command, payload = st.payload } end
  local offGridWrite = payloads(fake, 1, 4)
  finishSave("done")
  page.onClose()
  check(string.find(offGridWrite, "171:2,250,0,23,252,233,3", 1, true) ~= nil,
    "geometry: a save that changed nothing writes the pitch record as read")

  page = openGeometry(pitch)
  page.onStar({})
  clearQueue()
  build(page)
  local cal = fields["Cyclic Calibration"].opts.get()
  fields["Collective Calibration"].opts.set(fields["Collective Calibration"].opts.get() + 30)
  advance(0.25)
  page.wakeup(ctx)
  local changedWrite = payloads(queue.messages, 1, 4)
  check(string.find(changedWrite, "171:2,250,0,23,252,233,3", 1, true) ~= nil,
    "geometry: a live write of another field leaves the pitch record as read")
  clearQueue()
  fields["Collective Calibration"].opts.set(fields["Collective Calibration"].opts.get() - 30)
  advance(0.25)
  page.wakeup(ctx)
  equal(payloads(queue.messages, 1, 4), offGridWrite, "geometry: a value set back sends the records read")
  clearQueue()
  page.onClose()
  -- The write of the value set back is held back as the override ends, so whether it was sent is not known.
  equal(commands(), "43,171,171,171,191,191,191,191", "geometry: after setting it back, leaving puts the records read back, then releases")

  -- Changed behind a stored save, while the page reads the four records back: the change stays, and Save sends it.
  page = openGeometry(pitch)
  build(page)
  local first = fields["Collective Calibration"].opts.get()
  fields["Collective Calibration"].opts.set(first + 30)
  page.onSave({})
  finishSave("done")
  clearQueue()
  page.wakeup(ctx)
  check(#queue.messages == 1 and not page.canSave(), "geometry: behind a stored save the records are read back (control)")
  fields["Collective Calibration"].opts.set(first + 60)
  equal(fields["Collective Calibration"].opts.get(), first + 60, "geometry: a value can be changed meanwhile")
  while queue.messages[1] do reply(queue.messages[1].simulatorResponse) page.wakeup(ctx) end
  build(page)
  check(page.canSave(), "geometry: read back (control)")
  equal(fields["Collective Calibration"].opts.get(), first + 60, "geometry: and it stays behind that read")
  page.onClose()

  -- Stopped between two of the four writes that put the records back: the close, called once more, sends all of them.
  page = openGeometry(pitch)
  page.onStar({})
  clearQueue()
  build(page)
  fields["Collective Calibration"].opts.set(fields["Collective Calibration"].opts.get() + 30)
  advance(0.25)
  page.wakeup(ctx)
  clearQueue()
  local add, left = queue.add, 2
  queue.add = function(self, message)
    if left == 0 then left = nil error("CPU limit", 0) end
    if left then left = left - 1 end
    return add(self, message)
  end
  check(not pcall(page.onClose) and commands() == "43,171", "geometry: the close is stopped behind the second write (control)")
  clearQueue()
  page.onClose()
  queue.add = add
  equal(commands(), "43,171,171,171,191,191,191,191", "geometry: the close called again puts all four records back")
  equal(cal, 250, "geometry: the pitch rate reads as its calibration")
end

-- Exact writes per changed field: the cyclic limit moves pitch AND roll limits; the cyclic gain keeps
-- each axis's own direction (a reversed roll stays reversed); nothing else moves.
do
  -- roll reversed: rate -250 (u16 65286), min -1250, max 1250
  local roll = { 6, 255, 30, 251, 226, 4 }
  local page = openGeometry(nil, roll)
  page.onStar({})
  clearQueue()
  build(page)
  local lim = fields["Cyclic Pitch Limit"].opts.get()
  fields["Cyclic Pitch Limit"].opts.set(lim + 10)
  advance(0.25)
  page.wakeup(ctx)
  local raw = math.floor((lim + 10) * 100 / 12 + 0.5)
  local lo, hi = raw % 256, math.floor(raw / 256) % 256
  local nraw = 65536 - raw
  local nlo, nhi = nraw % 256, math.floor(nraw / 256) % 256
  local want = string.format("171:2,250,0,%d,%d,%d,%d | 171:1,6,255,%d,%d,%d,%d", nlo, nhi, lo, hi, nlo, nhi, lo, hi)
  check(string.find(payloads(queue.messages, 1, 4), want, 1, true) ~= nil,
    "geometry: a cyclic limit change writes both pitch and roll limits, rates as read")
  clearQueue()
  fields["Cyclic Pitch Limit"].opts.set(lim)
  fields["Cyclic Calibration"].opts.set(300)
  advance(0.25)
  page.wakeup(ctx)
  -- 300 = 0x012C; reversed roll -300 = 65236 = 0xFED4
  check(string.find(payloads(queue.messages, 1, 4), "171:2,44,1,30,251,226,4 | 171:1,212,254,30,251,226,4", 1, true) ~= nil,
    "geometry: a cyclic gain change keeps the reversed roll reversed and the limits as read")
  clearQueue()
  page.onClose()
end

-- After * off with a trial value still in the board's RAM, the value set back and a Save that fails
-- before its writes take: leaving must still put the records read back.
do
  local page = openGeometry()
  page.onStar({})
  clearQueue()
  build(page)
  local orig = fields["Cyclic Calibration"].opts.get()
  fields["Cyclic Calibration"].opts.set(orig + 50)
  advance(0.25)
  page.wakeup(ctx)
  clearQueue()
  page.onStar({})
  clearQueue()
  build(page)
  fields["Cyclic Calibration"].opts.set(orig)
  page.onSave({})
  finishSave("failed")
  clearQueue()
  page.onClose()
  equal(commands(), "43,171,171,171", "geometry: after a failed save of the value set back, leaving puts the records read back")
  equal(payloads(queue.messages, 1, 4), boardWrite, "geometry: with the records read")
end

-- The instruction limit can stop the pass that sends the first live value, at any place in it. Once that write is queued, leaving
-- has to put the record back, or the value only tried stays in the flight controller.
do
  local missed, queuedAndStopped = nil, 0
  for limit = 1, 2000 do
    local live = loadScript("/SCRIPTS/RFSUITE/core/app/pages/lib/live_override.lua")().new({ api = "mixer_override", on = 0, off = 2501 })
    live.active, live.liveGuard, live.interval = true, function() return true end, 0
    live:snapshot({ trim = 1 }, { trim = 1 })
    local out = 0
    local fired = false
    local through = pcall(function()
      debug.sethook(function() debug.sethook() fired = true error("CPU limit", 0) end, "", limit)
      live:tick({ trim = 2 }, function() out = out + 1 return true end)
      debug.sethook()
    end)
    debug.sethook()
    local back = live:rollback(function() return true end)
    if out == 1 and back == nil then missed = missed or limit end
    if not fired then break end -- a stop inside a guarded call is taken there, and the pass goes on
    if out == 1 and not through then queuedAndStopped = queuedAndStopped + 1 end
  end
  check(queuedAndStopped > 5, "a live write is queued and the pass stopped behind it (control)")
  equal(missed, nil, "stopped behind the first live write: leaving still puts the record back, stopped after instruction")
  local live = loadScript("/SCRIPTS/RFSUITE/core/app/pages/lib/live_override.lua")().new({ api = "mixer_override", on = 0, off = 2501 })
  live.active, live.liveGuard, live.interval = true, function() return true end, 0
  live:snapshot({ trim = 1 }, { trim = 1 })
  live:tick({ trim = 2 }, function() return false end)
  equal(live:rollback(function() return true end), nil, "a write the queue did not take leaves nothing to put back")
end

print(string.format("%d checks, %d failed", checks, failures))
if failures > 0 then os.exit(1) end
