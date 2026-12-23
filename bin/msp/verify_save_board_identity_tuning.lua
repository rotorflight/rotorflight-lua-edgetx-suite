-- A save checks the identity of the flight controller before writing a page's values.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity_tuning.lua [--verbose]
-- The dashboard, hosted tool, save pipeline, runtime and MSP transport are real.
-- The scripted receiver stays connected while its flight controller can be swapped.

local verbose = false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then verbose = true else
    io.stderr:write("usage: lua5.3 bin/msp/verify_save_board_identity_tuning.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR = "src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local list = string.sub(package.config, 1, 1) == "\\" and 'dir /b "src\\rfsuite\\tasks\\msp\\api\\*.lua"'
    or 'ls -1 "' .. API_DIR .. '"'
  local p = assert(io.popen(list))
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  assert(p:close())
  table.sort(API_FILES)
end

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  elseif verbose then
    print("ok   " .. label .. (detail and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

local UID, MIXER, MIXER_INPUT, OVERRIDE, EEPROM, REBOOT = 160, 43, 171, 191, 250, 68
local PAGE_WRITES = { [MIXER] = true, [MIXER_INPUT] = true, [OVERRIDE] = true, [EEPROM] = true, [REBOOT] = true }
local PASSES_PER_SECOND = 10

-- ---------------------------------------------------------------------------------------------
-- The world
-- ---------------------------------------------------------------------------------------------

local w = nil
local frameId = 0

local function pushFrame()
  frameId = (frameId + 1) & 0xFF
  local f = { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6 }
  local function add(...) for _, b in ipairs({ ... }) do f[#f + 1] = b end end
  add(0x12, 0x02, w.armed and 1 or 0)   -- arming flags
  add(0x10, 0x11, 0x09, 0x60)           -- voltage
  add(0x10, 0x14, 60)                   -- fuel
  Stubs.pushFrame(0x88, f)
end

-- A value held by a closure of the tool, found by its name.
local function find(fn, wanted, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted and value ~= nil then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local function pass()
  w.cycle = w.cycle + 1
  Stubs.tick()
  local up = not w.linkDown
  Stubs.sensors["RQly"] = up and 100 or 0
  Stubs.sensors["1RSS"] = up and -60 or 0
  if up then
    if not w.silent and not w.noFrames then pushFrame() end
  else
    w.forget()
  end
  if w.full then w.widget.refresh(w.widget, 0) else w.widget.background(w.widget) end
  if not up then w.forget() end
  if w.watchLink then w.watchLink() end
end

local function run(n, stop)
  for _ = 1, n do
    pass()
    if stop and stop() then return true end
  end
  return false
end

local function Msp() return _G.rfsuite.require("tasks/msp/runtime.lua") end
local function Pipeline() return _G.rfsuite.require("tasks/msp/save_pipeline.lua") end

local function connected()
  local events = _G.rfsuite.tasks and _G.rfsuite.tasks.events
  local runner = events and events.onconnect
  if type(runner) ~= "table" then return nil end
  local session = _G.rfsuite.session
  local saved = session.event_context
  session.event_context = "widget"
  local active = runner.active() == true
  session.event_context = saved
  return active
end

-- Board A on the link and the connect chain through. `w.mute[cmd]`: the board does not get that command.
local function newWorld(withoutId)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  w = { cycle = 0, log = {}, requests = {}, armed = false, board = "A", mute = {} }
  if withoutId then w.mute[UID] = true end
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  _G.lvgl.confirm = function(t) w.confirm = t end

  local publish, written = _G.setTelemetryValue, {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value written[name] = true end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  w.forget = function() for k in pairs(written) do written[k] = nil end end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    if name == "RQly" or name == "1RSS" then return v, not w.linkDown end
    return v, written[name] == true
  end
  _G.getRSSI = function() return w.linkDown and 0 or 90, 45, 42 end

  local uid = FC.replies[UID]
  local uidB = {}
  for i, b in ipairs(uid) do uidB[i] = b end
  uidB[1] = (uidB[1] + 1) % 256
  w.uidB = uidB
  FC.dynamicReply = function(cmd, data)
    local bytes = {}
    for i, b in ipairs(data) do bytes[i] = b end
    w.log[#w.log + 1] = { at = w.cycle, board = w.board, cmd = cmd, bytes = bytes }
    if cmd == UID then return w.board == "B" and uidB or uid end
    return FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if w.linkDown or w.silent then return true end
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      local current = w.queue and w.queue.currentMessage
      w.requests[#w.requests + 1] = { at = w.cycle, board = w.board, cmd = cmd,
        client = current and current.client }
      muted = w.mute[cmd] == true
    end
    if muted then return true end
    return toBoard(frameType, p)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local started = false
  assert(run(1500, function()
    local active = connected()
    if active then started = true end
    return started and active == false
  end), "the first connect did not finish")
  if not withoutId then assert(_G.rfsuite.session.mcu_id, "board A did not identify itself") end
  w.queue = Msp().getState().queue
end

local function hidden(name)
  local home = w.home
  local M = find(home.run, "M")
  return assert(find(home.run, name) or find(home.init, name) or find(M.buildUI, name), name .. " missing")
end

-- The page opened from the dashboard's menu, read and ready to be saved.
-- `standing`: from the tool's own menu, which stays when the page is left; otherwise on a visit, which closes it.
local function reopenPage(menuId, standing)
  local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  w.full = true
  run(5)
  assert(Host.request(w.widget, menuId, not standing), "the tool was refused")
  assert(run(60, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "the tool did not open")
  w.home = w.widget._toolHost.home
  w.state = find(w.home.run, "state")
  w.page = hidden("getActivePageModule")()
  assert(w.state.menu.getCurrentMenuId() == menuId, menuId .. " is not up")
  assert(run(400, function() return w.page.canSave == nil or w.page.canSave() == true end), menuId .. " was never ready to save")
end

local function openPage(menuId, standing, withoutId)
  newWorld(withoutId)
  reopenPage(menuId, standing)
end

local function save() hidden("onSave")(true) end
local function pageOpen() return w.widget._toolHost ~= nil end
-- The page the case was opened with is still the one that is up, so a Save pressed now is its own.
local function samePage() return pageOpen() and hidden("getActivePageModule")() == w.page end

local function lose(passes)
  w.linkDown = true
  w.forget()
  run(passes)
end

local function back(board)
  w.board = board
  w.mute = {}
  w.linkDown = false
end

-- What a board got after `from`, as "cmd cmd ..."; `only` a set of commands.
local function got(board, from, only)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and (not only or only[e.cmd]) then out[#out + 1] = tostring(e.cmd) end
  end
  return table.concat(out, " ")
end

-- The bytes of the first `cmd` a board got after `from`, as "n,n,..."; nil for none.
local function bytes(board, from, cmd)
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and e.cmd == cmd then return table.concat(e.bytes, ",") end
  end
end

local function editTrims()
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 7
  ui.dirty = true
  assert(run(400, function() return w.queue:isProcessed() end), "page queue did not settle")
end

local function readyTrims(withoutId)
  openPage("setup_mixer_trims_page", false, withoutId)
  editTrims()
end

local function outcome()
  run(600, function() return Pipeline().hasOutcome() end)
  local progress = Pipeline().getProgress()
  return progress and progress.result
end

local function silentSwap(passes)
  w.silent = true
  run(passes)
  w.board = "B"
  w.silent = false
end

-- The runtime also retries an unanswered UID during connect. Count only the save's requests,
-- including those the board never answers, by observing the current message at the wire.
local function saveCommands(board, from)
  local commands = {}
  for _, e in ipairs(w.requests) do
    if e.board == board and e.at > from and e.client == "save:setup_mixer_trims" then
      commands[#commands + 1] = tostring(e.cmd)
    end
  end
  return table.concat(commands, " ")
end

-- The MIXER_CONFIG fixture with swash_trim_0 raised by seven, then the empty EEPROM payload.
local ORIGINAL_WRITES = "43:0,0,0,165,1,1,0,17,0,0,0,7,0,0,0,0,0,0,0,0,0 250:"
local function pageWriteBytes(board, from)
  local actual = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and PAGE_WRITES[e.cmd] then
      actual[#actual + 1] = tostring(e.cmd) .. ":" .. table.concat(e.bytes, ",")
    end
  end
  return table.concat(actual, " ")
end

-- Control, shared session identity, and the bytes of a complete save.
do
  readyTrims()
  local session = _G.rfsuite.session
  local prefs, signature = session.modelPreferences, session.signature
  local link = Msp().getState().link
  local from = w.cycle
  save()
  local result = outcome()
  local writes = got("A", from, PAGE_WRITES)
  check(writes == "43 250" and result and result.saved, "control: A receives the writes and stores the page", writes)
  local ordered = saveCommands("A", from)
  local received = got("A", from, { [UID] = true, [MIXER] = true, [EEPROM] = true })
  check(received == "160 43 250", "control: UID reaches A before the first write", received)
  check(type(prefs) == "table" and session.modelPreferences == prefs and session.signature == signature,
    "same id: model preferences and signature stay the same")

  local actual = pageWriteBytes("A", from)
  check(actual == ORIGINAL_WRITES, "wire bytes: all page-write payloads equal the original save", actual)
  check(ordered == "160 43 250" and bytes("A", from, UID) == "", "wire bytes: the only added save command is an empty UID request", ordered)
  check(Msp().getState().link == link, "same id: the runtime keeps its link")
end

for _, olderLink in ipairs({ false, true }) do
  for _, silence in ipairs({ 0, 25 }) do
    readyTrims()
    local label = (olderLink and "older link" or "silent swap") .. ", " .. silence / PASSES_PER_SECOND .. " s"
    local link = Msp().pageLink()
    if olderLink then
      lose(15)
      back("A")
      check(run(300, function()
        local current = Msp().getState().link
        return current ~= link and current.id == link.id and w.queue:isProcessed()
      end), label .. ": A identifies again on a new link")
    end
    silentSwap(silence)
    check(samePage() and Msp().pageLink() == link and link.id ~= nil
      and Msp().getState().link.id == link.id and (not olderLink or link ~= Msp().getState().link),
      label .. ": the page retains its original identified link")
    -- The link is replaced before the other_board result is reported.
    local lastLink, replacements = Msp().getState().link, 0
    w.watchLink = function()
      local current = Msp().getState().link
      if current ~= lastLink then
        replacements = replacements + 1
        lastLink = current
      end
    end
    local from = w.cycle
    save()
    local result = outcome()
    check(got("B", from, PAGE_WRITES) == "", label .. ": B receives no page write", got("B", from, PAGE_WRITES))
    check(result and result.status == "failed" and result.reason == "other_board", label .. ": reports another board",
      result and result.reason)

    Pipeline().dismiss()
    w.full = false
    assert(run(60, function() return not pageOpen() end), "the page did not close")
    local boardBId = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(w.uidB).mcuId
    check(run(300, function()
      return _G.rfsuite.session.mcu_id == boardBId and Msp().getState().link.id == boardBId and w.queue:isProcessed()
    end), label .. ": the runtime identifies B again", _G.rfsuite.session.mcu_id)
    reopenPage("setup_mixer_trims_page")
    editTrims()
    from = w.cycle
    save()
    result = outcome()
    local writes = got("B", from, PAGE_WRITES)
    check(writes == "43 250" and result and result.saved, label .. ": after reopening, B receives the writes and stores the page", writes)
    check(replacements == 1, label .. ": the runtime replaced its link exactly once", replacements)
    local atCompletion = replacements
    run(5 * PASSES_PER_SECOND)
    check(replacements == atCompletion, label .. ": the link stays the same for another 5 s", replacements)
  end
end

do
  readyTrims()
  w.mute[UID] = true
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PAGE_WRITES) == "", "lost UID answer: no page write reaches A", got("A", from, PAGE_WRITES))
  check(result and result.status == "failed" and result.reason == "fc_unanswered" and not result.saved and not result.sentAny,
    "lost UID answer: reports unanswered and nothing written", result and result.reason)
  w.mute[UID] = nil
  Pipeline().dismiss()
  hidden("scheduleBuildUI")(false)
  run(1)
  from = w.cycle
  save()
  result = outcome()
  local firstUid
  for _, e in ipairs(w.log) do
    if e.board == "A" and e.at > from and e.cmd == UID then firstUid = e.at break end
  end
  -- No backoff of the runtime's own id read applies (it waits 4 s and more after a failure). What remains is the
  -- queue's reply window for command 160 (queue.lua keepCommandQuiet: the request's timeout, 1.5 s, capped at 2 s),
  -- which keeps a late answer to the first read from being taken for the second.
  check(firstUid and firstUid - from <= 2 * PASSES_PER_SECOND, "retry: UID reaches A within the queue's reply window (2 s)",
    firstUid and (firstUid - from) / PASSES_PER_SECOND)
  check(got("A", from, PAGE_WRITES) == "43 250" and result and result.saved, "retry: A receives the writes and stores the page")
end

do
  readyTrims(true)
  check(_G.rfsuite.session.mcu_id == nil and Msp().pageLink().id == nil, "no id: the first connect finished without an id")
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PAGE_WRITES) == "43 250" and result and result.saved, "no id: A receives the writes and stores the page")
  check(saveCommands("A", from) == "43 250", "no id: Save sends no UID request", saveCommands("A", from))
  check(pageWriteBytes("A", from) == ORIGINAL_WRITES, "no id: the original page-write bytes are preserved", pageWriteBytes("A", from))
end

do
  readyTrims()
  w.noFrames = true
  run(3 * PASSES_PER_SECOND)
  local from = w.cycle
  save()
  local result = outcome()
  check(got("A", from, PAGE_WRITES) == "43 250" and result and result.saved,
    "no telemetry frames: A still answers MSP and stores the page", got("A", from, PAGE_WRITES))
end

-- A profile can change while the UID request is pending, even on the same board.
-- Hold the first UID reply so the press and the first write cannot happen in one pass.
local profileCases = {
  { page = "flight_tuning_pids", field = "pid_0_P", sensor = "pid_profile", getter = "getActivePidProfile", command = 202 },
  { page = "flight_tuning_rates", field = "rcRates_1", sensor = "rate_profile", getter = "getActiveRateProfile", command = 204 },
}
for _, spec in ipairs(profileCases) do
  for _, switched in ipairs({ "none", "during_uid", "after_uid", "refused_first_chunk", "refused_no_switch", "after_first_chunk",
    "lost_answer_switch", "lost_answer_no_switch", "slow_uplink" }) do
    openPage(spec.page .. "_page", false)
    local ui = find(w.page.onSave, "ui")
    ui.config[spec.field] = ui.config[spec.field] + 1
    ui.dirty = true
    local profile = _G.rfsuite.require("lib/profile.lua")
    local expected = ui.runtime.readProfile
    assert(expected and profile[spec.getter](1) == expected, "page not read for the active profile")
    -- The fixture's custom frame carries arming but no profile number. Supply the
    -- live profile at the sensor boundary while keeping the real profile helper.
    local sensors = _G.rfsuite.require("lib/sensors.lua")
    local originalValue = sensors.getValue
    local liveProfile = expected
    sensors.getValue = function(source)
      if source == spec.sensor then return liveProfile end
      return originalValue(source)
    end
    assert(run(400, function() return w.queue:isProcessed() end), "PID page queue did not settle")
    w.mute[UID] = true
    local from = w.cycle
    save()
    assert(run(100, function()
      for _, request in ipairs(w.requests) do
        if request.at > from and request.cmd == UID and request.client == "save:" .. spec.page then return true end
      end
    end), "save did not request the UID")
    local originalAdd = w.queue.add
    local originalPush, refused, chunks = Stubs.onPush, 0, 0
    local originalReply, originalFrame, lost = FC.dynamicReply, Stubs.pushFrame, 0
    local lostAnswer = switched == "lost_answer_switch" or switched == "lost_answer_no_switch"
    if switched == "during_uid" then
      liveProfile = expected % 6 + 1
      assert(profile[spec.getter](1) == liveProfile, "test did not present a different active profile")
    elseif switched == "after_uid" then
      -- The pipeline has received the matching UID when it queues the first write.
      -- Change the live profile at that boundary, before the queue can send it.
      w.queue.add = function(self, message)
        if message.command == spec.command and message.isWrite then liveProfile = expected % 6 + 1 end
        return originalAdd(self, message)
      end
    elseif switched == "refused_first_chunk" or switched == "refused_no_switch" or switched == "after_first_chunk" then
      -- refused_*: the one-slot uplink is busy when the first write's first chunk is handed over,
      -- so the frame stays in the transmit buffer and nothing of it has left the radio; the profile
      -- changes before the next flush (or, for the control, does not).
      -- after_first_chunk: the first chunk is taken and the profile changes before the rest is;
      -- the board acts on the request only when its last chunk arrives.
      local inWrite = false
      Stubs.onPush = function(frameType, p)
        if (frameType == 0x7A or frameType == 0x7C) and p[3] then
          if (p[3] & 0x10) ~= 0 then
            local compact = ((p[3] >> 5) & 3) == 3
            local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
            inWrite = cmd == spec.command
            if inWrite and refused == 0 and switched ~= "after_first_chunk" then
              refused = refused + 1
              if switched == "refused_first_chunk" then liveProfile = expected % 6 + 1 end
              return false
            end
          end
          if inWrite then
            chunks = chunks + 1
            if switched == "after_first_chunk" and chunks == 1 then
              local ok = originalPush(frameType, p)
              liveProfile = expected % 6 + 1
              return ok
            end
          end
        end
        return originalPush(frameType, p)
      end
    end
    local firstAt, lastAt
    if switched == "slow_uplink" then
      -- The uplink takes one push in eight while the first write goes out: every part is handed over
      -- in the end and the answer comes at once, but later than the queue's usual two seconds.
      local offered, inWrite = 0, false
      Stubs.onPush = function(frameType, p)
        if (frameType == 0x7A or frameType == 0x7C) and p[3] then
          if (p[3] & 0x10) ~= 0 then
            local compact = ((p[3] >> 5) & 3) == 3
            local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
            inWrite = cmd == spec.command
          end
          if inWrite then
            firstAt = firstAt or w.cycle
            offered = offered + 1
            if offered % 8 ~= 0 then return false end
            lastAt = w.cycle
          end
        end
        return originalPush(frameType, p)
      end
    end
    if lostAnswer then
      -- The board takes the first write and answers it; the answer never reaches the radio.
      local dropAnswer = false
      FC.dynamicReply = function(cmd, data)
        local reply = originalReply(cmd, data)
        if cmd == spec.command and lost == 0 then
          dropAnswer = true
          if switched == "lost_answer_switch" then liveProfile = expected % 6 + 1 end
        end
        return reply
      end
      Stubs.pushFrame = function(command, data)
        if dropAnswer and (command == 0x7B or command == 0x7D) then
          dropAnswer = false
          lost = lost + 1
          return
        end
        return originalFrame(command, data)
      end
    end
    w.mute[UID] = nil
    local result = outcome()
    local writes = got("A", from, { [spec.command] = true, [EEPROM] = true })
    local label = spec.page .. ": "
    if switched == "refused_first_chunk" or switched == "refused_no_switch" then
      check(refused == 1, label .. "control: the transport refused the first chunk once (" .. switched .. ")", refused)
    end
    if switched == "refused_no_switch" then
      check(chunks >= 2, label .. "control: the write takes more than one chunk", chunks)
    elseif switched == "after_first_chunk" then
      check(chunks == 1, label .. "after the first chunk: the rest of the write is not handed over", chunks)
    end
    if lostAnswer then
      -- Sent once: a second copy could reach a profile switched meanwhile, and the lost answer does
      -- not say whether the first was taken. The edit stays, and Save again asks and writes afresh.
      check(lost == 1, label .. "control: the answer to the first write was lost (" .. switched .. ")", lost)
      check((liveProfile ~= expected) == (switched == "lost_answer_switch"),
        label .. "control: the profile changed only where it should (" .. switched .. ")")
      check(result and result.reason == nil and Pipeline().offersRestart(result),
        label .. "lost answer (" .. switched .. "): the notice offers the restart", result and result.reason)
      check(writes == tostring(spec.command), label .. "lost answer (" .. switched .. "): one write, no EEPROM", writes)
      check(result and result.status == "failed" and result.sentAny == true and not result.saved,
        label .. "lost answer (" .. switched .. "): not saved, the write may have been taken",
        result and tostring(result.status) .. "/" .. tostring(result.sentAny))
      check(ui.dirty, label .. "lost answer (" .. switched .. "): keeps the edit")
      if switched == "lost_answer_no_switch" then
        FC.dynamicReply, Stubs.pushFrame = originalReply, originalFrame
        Pipeline().dismiss()
        hidden("scheduleBuildUI")(false)
        run(1)
        from = w.cycle
        save()
        result = outcome()
        writes = got("A", from, { [spec.command] = true, [EEPROM] = true })
        check(writes == tostring(spec.command) .. " 250" and result and result.saved,
          label .. "Save again after a lost answer: write and EEPROM succeed", writes)
      end
    elseif switched == "slow_uplink" then
      check(firstAt and lastAt and lastAt - firstAt > 2 * PASSES_PER_SECOND,
        label .. "control: the write took longer than two seconds to hand over",
        firstAt and lastAt and (lastAt - firstAt) / PASSES_PER_SECOND)
      check(writes == tostring(spec.command) .. " 250" and result and result.saved,
        label .. "slow uplink: one write, and EEPROM succeeds", writes)
    elseif switched ~= "none" and switched ~= "refused_no_switch" then
      check(liveProfile ~= expected, label .. "control: active profile changed " .. switched)
      check(writes == "", label .. "profile switch while checking identity: no write or EEPROM", writes)
      check(result and result.status == "failed" and result.reason == "profile_changed" and not result.sentAny,
        label .. "profile switch while checking identity: reports the profile change", result and result.reason)
      check(ui.dirty, label .. "profile switch while checking identity: keeps the edit")
    else
      check(writes == tostring(spec.command) .. " 250" and result and result.saved, label .. "same profile (" .. switched .. "): write and EEPROM succeed", writes)
    end
    sensors.getValue = originalValue
    w.queue.add = originalAdd
    Stubs.onPush = originalPush
    FC.dynamicReply, Stubs.pushFrame = originalReply, originalFrame
  end
end

Stubs.releaseCard()
print(string.format("save board identity: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)

