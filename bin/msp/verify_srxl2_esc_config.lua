-- Host regression checks for Setup > ESC & Motors > SRXL2 ESC and its MSP module
-- (MSP2_GET_SRXL2_ESC_CONFIG 0x5F16 / MSP2_SET_SRXL2_ESC_CONFIG 0x5F17).
--
--     lua5.3 bin/msp/verify_srxl2_esc_config.lua [repository root]
--
-- The wire sizes follow the firmware handler: the read answers a payload version byte (1),
-- U16 throttle_rate_hz, U8 telem_interval_frames and U8 motor2_channel; the write takes the
-- same three fields without the version byte and is refused at any other length. The page
-- writes back what it read, so a reply it cannot decode, and an error reply from a firmware
-- without the message, must leave it with nothing to save.
local root = (arg and arg[1]) or "."
local function source(path) return root .. "/" .. path end

local failures, checks = 0, 0
local function check(label, ok, detail)
  checks = checks + 1
  if ok then
    print("  ok    " .. label)
  else
    failures = failures + 1
    print("  FAIL  " .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

local function readFile(path)
  local f = io.open(source(path), "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local function cardPaths()
  local chunk = loadfile(source("src/rfsuite/lib/paths.lua"))
  return chunk and chunk() or nil
end

local apiChunk = loadfile(source("src/rfsuite/tasks/msp/api/srxl2_esc_config.lua"))
local pageChunk = loadfile(source("src/rfsuite/app/pages/setup/esc_motors/srxl2/page.lua"))
check("the MSP module exists", apiChunk ~= nil)
check("the page exists", pageChunk ~= nil)
if not apiChunk or not pageChunk then
  print(string.format("\n%d of %d checks FAILED", failures, checks))
  os.exit(1)
end

local Api = apiChunk()

print("api: decode and encode")
do
  -- throttle 333 Hz (0x014D), telemetry every 9 frames, motor 2 on channel 4
  local parsed = Api.parse({ 1, 0x4D, 0x01, 9, 4 })
  check("a version-1 reply decodes", parsed ~= nil)
  if parsed then
    check("throttle_rate_hz", parsed.throttle_rate_hz == 333, parsed.throttle_rate_hz)
    check("telem_interval_frames", parsed.telem_interval_frames == 9, parsed.telem_interval_frames)
    check("motor2_channel", parsed.motor2_channel == 4, parsed.motor2_channel)
    local payload = Api.buildWritePayload(parsed)
    check("the write is exactly 4 bytes", #payload == 4, #payload)
    check("the write is the reply without its version byte",
      payload[1] == 0x4D and payload[2] == 0x01 and payload[3] == 9 and payload[4] == 4,
      table.concat(payload, ","))
  end
  check("a reply of another payload version is refused", Api.parse({ 2, 0x4D, 0x01, 9, 4 }) == nil)
  check("a short reply is refused", Api.parse({ 1, 0x4D, 0x01, 9 }) == nil)
  check("bytes after the version-1 fields are ignored", Api.parse({ 1, 250, 0, 7, 0, 99 }) ~= nil)
  check("read and write commands", Api.command == 0x5F16 and Api.writeCommand == 0x5F17)
  local sim = Api.parse(Api.simulatorResponse)
  check("the simulator reply decodes to the firmware defaults",
    sim ~= nil and sim.throttle_rate_hz == 250 and sim.telem_interval_frames == 7 and sim.motor2_channel == 0)
end

-- The page, driven through its own lifecycle with the queue, controls and save pipeline stubbed.
local Palette = assert(loadfile(source("src/rfsuite/ui/palette.lua")))()
_G.rfsuite = { palette = Palette, paths = cardPaths(), session = {mcu_id = "board-a"} }
local Common = assert(loadfile(source("src/rfsuite/app/pages/settings/common.lua")))()
_G.getTime = function() return 100 end
_G.SMLSIZE = 1

local queued, fields, saveRequest = {}, {}, nil
local runtimeState = {lastConnected = true, lastArmed = false, values = {mcuId = "board-a"},
  link = {id = "board-a", up = true, cleaned = true}}
runtimeState.pageVisit = {link = runtimeState.link}
runtimeState.queue = {add = function(_, message)
  message.__queuedOn, message.__for, message.__pageVisit = runtimeState.link, runtimeState.pageVisit.link, runtimeState.pageVisit
  message.__pageReadId = runtimeState.values.mcuId
  queued[#queued + 1] = message
end}
local accepted = 0
local logs = {}
local function logged(level, needle)
  for i = 1, #logs do
    if logs[i].level == level and string.find(logs[i].text, needle, 1, true) then return true end
  end
  return false
end
local modules = {
  ["lib/log.lua"] = {
    emitf = function(tag, level, fmt, ...)
      logs[#logs + 1] = { tag = tag, level = level, text = string.format(fmt, ...) }
    end
  },
  ["app/pages/settings/common.lua"] = Common,
  ["ui/palette.lua"] = Palette,
  ["ui/controls.lua"] = {
    STATIC_SECTION_H = 1,
    appendStaticSectionHeader = function() end,
    appendNumberField = function(_, _, _, _, label, opts)
      fields[#fields + 1] = { label = label, opts = opts }
      return 1
    end
  },
  ["tasks/msp/runtime.lua"] = dofile("bin/settings_core/page_record_rule.lua")({
    getState = function() return runtimeState end,
    completePageRead = function() accepted = accepted + 1 end
  }),
  ["lib/settings_core/record_reader.lua"] = assert(loadfile(source("src/rfsuite/lib/settings_core/record_reader.lua")))(),
  ["tasks/msp/api/srxl2_esc_config.lua"] = Api,
  ["ui/loading_overlay.lua"] = { append = function() end },
  ["tasks/msp/save_pipeline.lua"] = { unstored = function() return false end,
    takeResult = function() end,
    start = function(request) saveRequest = request; return true end
  }
}
_G.rfsuite.Log = modules["lib/log.lua"]
_G.loadScript = function(path)
  local relative = string.match(path, "RFSUITE/core/(.+)$")
  local value = modules[relative]
  if not value then return nil end
  return function() return value end
end

assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
local page = assert(loadfile("bin/settings_core/page_host.lua"))()(pageChunk())
local rebuilds = 0
local function onRebuild() rebuilds = rebuilds + 1 end
local ctx = { requestRebuild = onRebuild, i18n = {} }

local function build()
  fields = {}
  local children = {}
  page.build({ children = children, x = 0, y = 0, w = 480, h = 320, i18n = {},
    requestRebuild = onRebuild })
  return children
end

local function hasText(children, needle)
  for i = 1, #children do
    local text = children[i].text
    if type(text) == "string" and string.find(text, needle, 1, true) then return true end
  end
  return false
end

local function open()
  queued, saveRequest = {}, nil
  runtimeState.pageVisit = {link = runtimeState.link}
  page.wakeup(ctx)
  return queued[#queued]
end

local function trySave()
  local reported = nil
  local ok = page.onSave({ i18n = {}, reportSave = function(r) reported = r end })
  return ok, reported
end

print("page: a board that answers")
do
  local read = open()
  check("opening queues one read of 0x5F16", #queued == 1 and read and read.command == 0x5F16, #queued)
  check("Save waits for the read", page.canSave() == false)
  read.processReply(read, { 1, 0x4D, 0x01, 9, 0 })
  build()
  check("two rows are drawn", #fields == 2, #fields)
  local interval, motor2 = fields[1], fields[2]
  if interval and motor2 then
    check("Telemetry Interval is 0..255", interval.opts.min == 0 and interval.opts.max == 255)
    -- The firmware numbers SRXL2 channels from 1: motor 2 is off (0) or on 2..32, and the row
    -- runs over 1..32 with its lowest step standing for Off.
    check("Motor 2 Channel runs over 1..32", motor2.opts.min == 1 and motor2.opts.max == 32)
    check("0 reads as Off", motor2.opts.display(0) == "Off" and interval.opts.display(0) == "Off")
    check("a channel reads as its number", motor2.opts.display(5) == "5")
    check("both rows carry an inline help text",
      type(interval.opts.helpText) == "string" and type(motor2.opts.helpText) == "string")
    check("the values shown are the board's", interval.opts.get() == 9 and motor2.opts.get() == 1)
    rebuilds = 0
    interval.opts.set(0)
    check("an edit does not rebuild while the editor is open", rebuilds == 0, rebuilds)
    check("closing the editor rebuilds so the unsaved notice shows",
      type(interval.opts.edited) == "function" and (interval.opts.edited() or true) and rebuilds == 1, rebuilds)
    local children = build()
    check("the unsaved notice is drawn", hasText(children, "Unsaved changes"))
    motor2 = fields[2]
    rebuilds = 0
    motor2.opts.set(4)
    if type(motor2.opts.edited) == "function" then motor2.opts.edited() end
    check("a second edit with the notice already shown does not rebuild again", rebuilds == 0, rebuilds)
    check("an edit marks the page unsaved", page.hasUnsavedChanges() == true)
  end
  local ok = trySave()
  local step = saveRequest and saveRequest.steps and saveRequest.steps[1]
  check("Save starts the pipeline", ok == true and step ~= nil)
  if step then
    local p = step.payload
    check("Save writes 0x5F17", step.command == 0x5F17, step.command)
    check("Save writes 4 bytes: the rate as read, then the edits",
      #p == 4 and p[1] == 0x4D and p[2] == 0x01 and p[3] == 0 and p[4] == 4, table.concat(p, ","))
    check("Save reboots the flight controller", saveRequest.reboot == true)
    check("the read is logged at debug", logged("debug", "read done page=setup_esc_motors_srxl2"))
  end
end

print("page: Motor 2 Channel through the number field")
do
  -- The row's own get/set/display, driven through the real number field the way the radio's
  -- editor drives it: by step index, from 0 at the row's minimum.
  local RealControls = assert(loadfile(source("src/rfsuite/ui/controls.lua")))()
  local function openWith(channel)
    page.onClose()
    local read = open()
    read.processReply(read, { 1, 250, 0, 7, channel })
    build()
    local motor2 = fields[2]
    if not motor2 then return nil end
    local children = {}
    RealControls.appendNumberField(children, 0, 0, 480, motor2.label, motor2.opts)
    for i = 1, #children do
      if children[i].type == "numberEdit" then return children[i] end
    end
    return nil
  end
  local function shown(edit) return edit.display(edit.get()) end
  -- What a save would write as the motor 2 byte: the bytes are what the firmware acts on.
  local function ui_motor2()
    saveRequest = nil
    trySave()
    local step = saveRequest and saveRequest.steps and saveRequest.steps[1]
    saveRequest = nil
    return step and step.payload[4]
  end

  local edit = openWith(0)
  check("the editor offers 32 steps: Off and 2..32", edit ~= nil and edit.min == 0 and edit.max == 31,
    edit and (tostring(edit.min) .. ".." .. tostring(edit.max)))
  if edit then
    check("a board on 0 shows Off", edit.get() == 0 and shown(edit) == "Off", shown(edit))
    check("the step above Off is channel 2", edit.display(1) == "2", edit.display(1))
    check("the top step is channel 32", edit.display(31) == "32", edit.display(31))
    edit.set(1)
    check("stepping up from Off sets channel 2", ui_motor2() == 2 and shown(edit) == "2", ui_motor2())
    check("channel 2 marks the page unsaved", page.hasUnsavedChanges() == true)
    edit.set(0)
    check("stepping down from 2 sets Off (0), never 1", ui_motor2() == 0 and shown(edit) == "Off", ui_motor2())
    edit.set(31)
    check("the top step sets channel 32", ui_motor2() == 32, ui_motor2())
    local ok = trySave()
    local step = saveRequest and saveRequest.steps and saveRequest.steps[1]
    check("channel 32 is written as 32", ok == true and step ~= nil and step.payload[4] == 32,
      step and table.concat(step.payload, ","))
  end

  edit = openWith(2)
  check("a board on 2 shows 2", edit ~= nil and shown(edit) == "2", edit and shown(edit))
  edit = openWith(32)
  check("a board on 32 shows 32", edit ~= nil and shown(edit) == "32", edit and shown(edit))

  logs = {}
  edit = openWith(1)
  check("a board on 1, which the firmware reads as off, shows Off", edit ~= nil and shown(edit) == "Off",
    edit and shown(edit))
  check("a channel the firmware reads as off is logged at warn", logged("warn", "motor2_channel=1 is outside 2..32"))
  if edit then
    edit.set(1)
    check("stepping up from a board on 1 sets channel 2", ui_motor2() == 2, ui_motor2())
  end
  edit = openWith(33)
  check("a board above 32 shows Off", edit ~= nil and shown(edit) == "Off", edit and shown(edit))
  if edit then
    edit.set(0)
    check("Off on a board above 32 is not an edit", page.hasUnsavedChanges() == false)
  end
  -- An untouched value is written back exactly as read; the flight controller repairs it.
  for _, raw in ipairs({ 1, 33, 255 }) do
    openWith(raw)
    check("an untouched board value " .. raw .. " is written back as read", ui_motor2() == raw, ui_motor2())
  end
end

print("page: a firmware without the message")
do
  page.onClose()
  local read = open()
  check("reopening after close reads again", read ~= nil and read.command == 0x5F16)
  check("the first error reply completes the read", read.completeOnErrorReplyAttempt == 1)
  -- What the queue hands over for an error reply: the reply bytes with __errorReply set.
  read.__errorReply = true
  read.processReply(read, { 1 })
  local children = build()
  check("no rows are drawn", #fields == 0, #fields)
  check("the page says the firmware does not offer the settings",
    hasText(children, "does not offer the SRXL2 ESC settings"))
  local ok, reported = trySave()
  check("Save is refused", ok == false and saveRequest == nil)
  check("the refusal names the firmware",
    reported ~= nil and string.find(reported.message or "", "does not offer", 1, true) ~= nil)
  check("a firmware without the message is logged", logged("debug", "nothing to save=unsupported"))
end

print("page: a read that fails or cannot be decoded")
do
  page.onClose()
  local read = open()
  read.errorHandler(read, "max_retries")
  local children = build()
  check("a timeout shows the read-failed notice, not the firmware notice",
    #fields == 0 and hasText(children, "read_failed") and not hasText(children, "does not offer"))
  check("Save is refused after a timeout", trySave() == false and saveRequest == nil)

  page.onClose()
  read = open()
  read.processReply(read, { 2, 0x4D, 0x01, 9, 0 })
  build()
  check("a reply of another version draws no rows", #fields == 0, #fields)
  check("an undecoded reply is logged at warn", logged("warn", "record=srxl2_esc_config reason=malformed"))
  check("Save is refused after an undecodable reply", trySave() == false and saveRequest == nil)

  page.onReload()
  read = queued[#queued]
  check("Reload reads again", read ~= nil and read.command == 0x5F16)
  if read then read.processReply(read, { 1, 250, 0, 7, 0 }) end
  local children = build()
  check("a later good read draws the rows", #fields == 2, #fields)
  check("a fresh read shows no unsaved notice", not hasText(children, "Unsaved changes"))
  -- The Motor 2 row on its own, with no notice on screen yet.
  local motor2 = fields[2]
  rebuilds = 0
  if motor2 then motor2.opts.set(3) end
  check("closing the Motor 2 editor rebuilds so the unsaved notice shows",
    motor2 ~= nil and type(motor2.opts.edited) == "function" and (motor2.opts.edited() or true) and rebuilds == 1,
    rebuilds)
end

print("page: accepted record ownership")
do
  page.onClose()
  local old = open()
  old.processReply(old, {1, 0x4D, 1, 9, 4})
  build()
  local retained = assert(fields[1]).opts
  page.onReload()
  local pending = queued[#queued]
  saveRequest = nil
  check("direct Save during held reload is refused", trySave() == false and saveRequest == nil)
  retained.set(17)
  check("held read refuses its previous editor", not page.hasUnsavedChanges())
  old.processReply(old, {1, 0x23, 1, 18, 5})
  check("retired callback cannot enable Save while the current read is held", page.canSave() == false)
  pending.processReply(pending, {1, 0x6E, 1, 11, 6})
  build()
  retained.set(27)
  check("fresh record refuses its previous editor", not page.hasUnsavedChanges())
  local fresh = assert(fields[1]).opts
  runtimeState.lastArmed = true; fresh.set(21); runtimeState.lastArmed = false
  check("armed retained editor cannot edit", not page.hasUnsavedChanges())
  fresh.set(12)
  local ok = trySave()
  local stored = saveRequest
  check("fresh editor writes its read-only rate and own value", ok and stored and table.concat(stored.steps[1].payload, ",") == "110,1,12,6")
  page.onClose()
  local nextRead = open()
  pending.processReply(pending, {1, 0x01, 1, 1, 2})
  check("closed visit callback cannot enable Save during new read", page.canSave() == false)
  nextRead.processReply(nextRead, {1, 0x2C, 1, 15, 7})
  build()
  local newEditor = assert(fields[1]).opts
  newEditor.set(16)
  stored.onSaved()
  check("retired Saved callback cannot clear new edits", page.hasUnsavedChanges())
  page.onClose()
  local read = open()
  runtimeState.link = {id = "board-a", up = true, cleaned = true}
  read.processReply(read, {1, 0x23, 1, 9, 4})
  saveRequest = nil
  check("same-id replacement physical link refuses old reply", trySave() == false and saveRequest == nil)
  page.onClose()
  read = open()
  runtimeState.link = {id = "board-a", up = true, cleaned = true}
  read.__errorReply = true
  read.processReply(read, {1, 0x23, 1, 9, 4})
  check("retired physical link cannot claim unsupported firmware", not page.canSave() and not hasText(build(), "does not offer"))
  local asked = #queued
  page.wakeup(ctx)
  check("the read begins again on the link there is", #queued == asked + 1 and queued[#queued].command == 0x5F16)
  page.onClose()
  read = open()
  runtimeState.link = {id = "board-a", up = true, cleaned = true}
  read.errorHandler(read, "refused")
  check("retired physical link refusal after retries is read failed", hasText(build(), "read_failed") and not hasText(build(), "does not offer"))
  page.onClose()
  read = open()
  local previousAccepted = accepted
  read.processReply(read, {1, 250, 0, 7, 0})
  check("fresh physical link read renews provenance", accepted == previousAccepted + 1)
  check("fresh physical link permits Save", trySave() == true)
  local stored = saveRequest
  stored.onSaved()
  check("EEPROM acknowledgement retires old rate before restart finishes", not page.canSave())
  stored.onDone({status = "timeout", saved = true})
  page.wakeup(ctx)
  check("stored result with unconfirmed restart still owes a new read", not page.canSave())
  queued[#queued].processReply(queued[#queued], {1, 0xF4, 1, 22, 7})
  check("new record supplies updated rate after stored timeout", trySave() == true and table.concat(saveRequest.steps[1].payload, ",") == "244,1,22,7")
  _G.rfsuite.session.setup_esc_motors_srxl2 = nil
  saveRequest = nil
  check("independent cache retirement immediately refuses repeated Save", trySave() == false and saveRequest == nil)
end

local function stopAt(fn, at)
  local steps = 0
  local ok, err = pcall(function()
    debug.sethook(function() steps = steps + 1; if steps == at then debug.sethook(); error("CPU limit", 0) end end, "", 1)
    fn(); debug.sethook()
  end)
  debug.sethook()
  return ok, err, steps
end

print("page: actual queue ownership and error reply")
do
  local fakeQueue = runtimeState.queue
  local function realQueue()
    page.onClose()
    runtimeState.link = {id = "board-a", up = true, cleaned = true}
    runtimeState.pageVisit = {link = runtimeState.link}
    local sent, due, reply, isError, queue = 0, nil, {1, 0x4D, 1, 9, 4}, false, nil
    local common = {
      sendRequest = function(command) sent = sent + 1; due = command; return true end,
      pollReply = function()
        if due then local cmd = due; due = nil; return cmd, reply, isError end
      end,
      txPending = function() return false end, processTxQ = function() end
    }
    local Queue = assert(loadfile(source("src/rfsuite/tasks/msp/queue.lua")))()
    queue = Queue.new(common, {
      isSimulator = false, commandInterval = 0, interMessageDelay = 0,
      linkNow = function() return runtimeState.link end,
      linkFor = function(message) message.__pageVisit = runtimeState.pageVisit; return runtimeState.pageVisit.link end,
      meantFor = function(link) return link == runtimeState.link end,
      notePageRead = function(message, id) message.__pageReadId = id end
    })
    runtimeState.queue = queue
    local now = 0
    local function drain()
      for _ = 1, 80 do
        now = now + 0.1; queue:processQueue(now)
        if queue:isProcessed() then return true end
      end
      return false
    end
    local prior = accepted
    page.wakeup(ctx)
    assert(drain() and sent == 1 and page.canSave() and accepted == prior + 1 and trySave() == true, "real queue positive read")
    sent = 0
    return { drain = drain, sent = function() return sent end,
      answer = function(buf, err) reply, isError = buf, err end,
      queued = function()
        local n = 0
        for i = queue.queue.first, queue.queue.last do if queue.queue.data[i] then n = n + 1 end end
        return n
      end }
  end

  local q = realQueue()
  -- The bytes look like a valid version-1 response; the wire error bit alone
  -- distinguishes an unsupported firmware from a writable record.
  q.answer({1, 0x4D, 1, 9, 4}, true)
  page.onReload()
  check("actual flagged reply is not retried", q.drain() and q.sent() == 1)
  local children = build(); saveRequest = nil
  check("actual flagged reply shows unsupported and refuses Save", hasText(children, "does not offer") and trySave() == false and saveRequest == nil)
  q = realQueue(); q.answer({1, 250, 0}, false); page.onReload()
  check("actual short response is read failed, not unsupported", q.drain() and hasText(build(), "read_failed") and not hasText(build(), "does not offer"))

  q = realQueue(); q.answer({1, 0xF4, 1, 22, 7}, false)
  local ok, _, count = stopAt(function() page.onReload() end)
  check("actual admission positive control", ok and q.drain() and q.sent() == 1 and page.canSave())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui)
  local badSends, replayFailed, orphanCases, stops = 0, 0, 0, 0
  for at = 1, count do
    q = realQueue(); q.answer({1, 0xF4, 1, 22, 7}, false)
    local done, err = stopAt(function() page.onReload() end, at)
    if not done and err == "CPU limit" then
      stops = stops + 1
      if not ui.runtime.readPending and page.canSave() then page.onReload() end
      page.wakeup(ctx)
      if q.queued() > 1 then orphanCases = orphanCases + 1 end
      if not q.drain() or q.sent() ~= 1 then badSends = badSends + 1 end
      if not page.canSave() or not ui.config or ui.config.throttle_rate_hz ~= 500 then replayFailed = replayFailed + 1 end
    elseif not done then replayFailed = replayFailed + 1 end
  end
  check("every actual admission instruction stopped", stops == count, stops)
  check("control: submitted abandoned attempts observed", orphanCases > 0, orphanCases)
  check("stopped admission sends only current request", badSends == 0, badSends)
  check("stopped admission always recovers full record", replayFailed == 0, replayFailed)
  print(string.format("  actual admission: %d stops, %d orphan attempts withheld", stops, orphanCases))
  runtimeState.queue = fakeQueue
end

print("page: stopped current reply and error callback")
do
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui)
  for _, flagged in ipairs({false, true}) do
    local function message()
      page.onClose()
      local read = open()
      read.__errorReply = flagged
      return read
    end
    local read = message()
    local function reply(msg) msg.processReply(msg, {1, 0xF4, 1, 22, 7}) end
    local ok, _, count = stopAt(function() reply(read) end)
    -- Settled: a record to save, or the firmware's no.
    local function settled()
      if flagged then return not ui.runtime.readPending and not page.canSave() and ui.runtime.nothingToSave == "unsupported" end
      return page.canSave() and ui.config.throttle_rate_hz == 500
    end
    check("callback positive (error=" .. tostring(flagged) .. ")", ok and settled())
    local unsafe, broken, stops = 0, 0, 0
    for at = 1, count do
      read = message()
      local done, err = stopAt(function() reply(read) end, at)
      if not done and err == "CPU limit" then
        stops = stops + 1
        if page.canSave() and (ui.runtime.readPending or not settled()) then unsafe = unsafe + 1 end
        reply(read); page.wakeup(ctx)
        if not settled() then broken = broken + 1 end
      elseif not done then broken = broken + 1 end
    end
    check("every callback instruction stopped (error=" .. tostring(flagged) .. ")", stops == count, stops)
    check("no partial writable record (error=" .. tostring(flagged) .. ")", unsafe == 0, unsafe)
    check("callback replay fully recovers (error=" .. tostring(flagged) .. ")", broken == 0, broken)
    print(string.format("  reply error=%s: %d stopped instructions", tostring(flagged), stops))
  end
end

print("menu: the tile")
do
  local manifest = readFile("src/rfsuite/app/manifest.lua") or ""
  local row = string.match(manifest, "[^\n]*menuId = \"setup_esc_motors_srxl2_page\"[^\n]*")
  check("ESC & Motors carries the tile", row ~= nil)
  if row then
    -- 14 is SRXL2 in the firmware's ESC sensor protocol list from API 12.10 only; on 12.9
    -- the same number is RECORD, so the version floor has to stand beside the condition.
    check("the tile needs API 12.10", string.find(row, "minApiVersion = { 12, 0, 10 }", 1, true) ~= nil)
    check("the tile is lit by ESC telemetry protocol 14", string.find(row, "enabledWhen = \"escProto14\"", 1, true) ~= nil)
    check("the tile is locked while armed", string.find(row, "lockedWhileArmed = true", 1, true) ~= nil)
  end
  local home = readFile("src/rfsuite/ui/home.lua") or ""
  local list = string.match(home, "local ESC_PROTOCOLS = (%b{})") or ""
  check("the menu publishes escProto14", string.find(list, "%f[%d]14%f[%D]") ~= nil, list)
  check("ESC & Motors asks for the protocol where the tool is hosted",
    string.find(home, "currentMenuId == \"esc_motors_menu\"", 1, true) ~= nil)
  local registry = readFile("src/rfsuite/app/pages/init.lua") or ""
  check("the page is registered",
    string.find(registry, "setup_esc_motors_srxl2_page = definePage(\"setup/esc_motors/srxl2\")", 1, true) ~= nil)
end

print("")
if failures == 0 then
  print(string.format("all %d checks passed", checks))
  os.exit(0)
end
print(string.format("%d of %d checks FAILED", failures, checks))
os.exit(1)
