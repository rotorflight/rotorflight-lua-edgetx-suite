-- The tool opened from the radio's Tools page ends together with its MSP queue. What a page puts in as it is let go -- a value tried
-- live taken back, an override released -- has to be out by then, however slowly the flight controller answers; where it does not
-- answer at all the tool closes after a few seconds and says so. The real tool on the accounting stubs, on a scripted flight
-- controller whose answers take a while. Offline, from the repository root:
--   lua5.3 bin/ui/verify_tool_close_waits.lua [--verbose]
local verbose = arg and arg[1] == "--verbose"
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. (detail ~= nil and ": " .. tostring(detail) or "")) end
end
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local FILES = {}
do
  local p = assert(io.popen('ls -1 "src/rfsuite/tasks/msp/api"'))
  for line in p:lines() do if string.sub(line, -4) == ".lua" then FILES[#FILES + 1] = line end end
  p:close()
end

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

local OVERRIDE, RELEASE = 191, 2501
local home, state, held, delay, waiting, now, silent, armed, frame, ended, confirm
local push = Stubs.pushFrame
local function pass(event)
  Stubs.tick()
  now = now + 1
  frame = (frame + 1) % 256
  push(0x88, { 0xEA, 0xC8, frame, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, armed and 1 or 0, 0x10, 0x11, 0x09, 0x60 })
  while waiting[1] and waiting[1].at <= now do push(0x7B, table.remove(waiting, 1).frame) end
  if home.run(event or 0) == 2 then ended = true end
end
local function run(n, stop)
  for i = 1, n do
    if ended then return i - 1 end
    pass()
    if stop and stop() then return i end
  end
end
local function heldNames()
  local out = {}
  for i = 1, 4 do if held[i] then out[#out + 1] = i end end
  return table.concat(out, ",")
end

-- The tool with a page open and read. What a save writes is what the flight controller answers from then on, and `sent` is the
-- save's writes in the order they came: MSP_REBOOT is 68, the EEPROM write 250. A flight controller that restarts is silent.
local READ_BACK = { [43] = 42, [11] = 10, [37] = 36, [91] = 90 }
local SAVE = { [43] = true, [171] = true, [11] = true, [37] = true, [91] = true, [35] = true, [210] = true, [250] = true, [68] = true, [99] = true }
-- 99 blocks the model from arming and lets it go again, and byte 20 of the status (101) says which.
local sent, page, blocked, stays
local nameless -- the flight controller gives no id
local timed -- its firmware lets an override end by itself: it refuses the question with a short time, and takes a time with an ON
local refused, renewed
local function openPage(id)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies("src/rfsuite/tasks/msp/api", FILES)
  Stubs.installTool()
  held, delay, waiting, now, silent, armed, frame, ended, confirm, sent = {}, 0, {}, 0, false, false, 0, false, nil, {}
  blocked, stays = false, false
  refused, renewed = nil, 0
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 100, -60
  _G.getSourceValue = function(name) return Stubs.sensors[name], Stubs.sensors[name] ~= nil end
  FC.dynamicReply = function(cmd, data)
    if cmd == 160 and nameless then return {} end
    refused = cmd == OVERRIDE and #data == 4 and timed or nil
    if refused then return {} end
    -- Firmware without the time takes a value that comes with one all the same, and holds it for good.
    if cmd == OVERRIDE and (#data == 3 or #data == 5) then
      local on = data[2] + data[3] * 256 ~= RELEASE
      if on and #data == 5 then renewed = renewed + 1 end
      held[data[1]] = on or nil
    end
    if SAVE[cmd] then sent[#sent + 1] = cmd end
    if READ_BACK[cmd] then FC.replies[READ_BACK[cmd]] = { table.unpack(data) } end
    if cmd == 68 then silent = true end
    if cmd == 99 then
      blocked = data[1] == 1 or stays and blocked
      sent[#sent] = data[1] == 1 and "block" or "free"
    end
    if cmd == 101 then
      local status = { table.unpack(FC.replies[cmd]) }
      status[20] = blocked and 1 or 0
      return status
    end
    return FC.replies[cmd]
  end
  Stubs.pushFrame = function(command, f)
    if refused and command == 0x7B then f[3], refused = f[3] | 0x80, nil end
    if command ~= 0x7B or delay == 0 then return push(command, f) end
    waiting[#waiting + 1] = { at = now + delay, frame = f }
  end
  local toBoard = Stubs.onPush
  Stubs.onPush = function(...) if silent then return true end return toBoard(...) end
  home = assert(loadfile("src/rfsuite/ui/home.lua"))()
  home.init({})
  state = assert(find(home.run, "state"))
  _G.lvgl.confirm = function(t) confirm = t end
  assert(run(600, function() return not state.initialLoad and (nameless or _G.rfsuite.session.mcu_id ~= nil) end), "never connected")
  run(60)
  assert(assert(find(home.init, "openLanding"))(id), "the page is not offered")
  state.pendingBuildUI = true
  assert(run(400, function()
    page = find(home.run, "getActivePageModule")()
    return page and page.canSave and page.canSave() == true
  end), "the page was never read")
end
-- Swash Geometry, which sends four records for a value and holds four inputs, with setup mode on and a value out live.
local function live()
  openPage("setup_mixer_swashgeometry_page")
  local ui = find(page.onSave, "ui")
  page.onStar({ requestRebuild = function() end })
  run(2);
  (confirm.confirm or confirm.onConfirm)()
  run(60)
  ui.config.swash_phase = ui.config.swash_phase + 7
  ui.dirty = true
  run(30)
  return heldNames() == "1,2,3,4" and not state.hosted
end
local function shown(text)
  local found = false
  local function look(node)
    if type(node) ~= "table" or found then return end
    if type(node.text) == "string" and string.find(node.text, text, 1, true) then found = true return end
    for _, child in pairs(node) do look(child) end
  end
  look(Stubs.lvgl.trees[#Stubs.lvgl.trees])
  return found
end

-- Presses the button of that text on the screen.
local function button(text)
  local found
  local function look(node)
    if type(node) ~= "table" or found then return end
    if node.text == text and type(node.press) == "function" then found = node return end
    for _, child in pairs(node) do look(child) end
  end
  look(Stubs.lvgl.trees[#Stubs.lvgl.trees])
  if found then found.press() end
  return found ~= nil
end

-- Out of the tool as the pilot goes: Back until it closes, a press every 0.4 s, and Discard where it asks.
local asked
local function leave()
  asked = 0
  local presses = 0
  while not state.isClosing and presses < 10 do
    presses = presses + 1
    state.lastBackTick = 0
    find(home.run, "onBack")(false)
    if state.leavePromptVisible then
      run(2)
      assert(button("Discard") or button("@i18n(app.save.leave_discard)@"), "no Discard on the screen")
      asked = asked + 1
    end
    if not state.isClosing then run(4) end
  end
  return presses
end

for _, ends in ipairs({ false, true }) do
  for _, wait in ipairs({ 0, 1, 2, 5 }) do
    timed = ends
    local on = live()
    delay = wait
    local label = "answers after " .. wait / 10 .. " s" .. (ends and ", an override that ends by itself" or "")
    check(leave() > 1 and asked == 1, label .. ": Back asks once and leads over the menus (control)", asked)
    local said
    local took = run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
    -- Four switch it on, one for each input; what comes on top renews it.
    check(on and ended and (ends and renewed > 4 or not ends and renewed == 0), label .. ": on, renewed only where it ends by itself, and the tool ends (control)", tostring(took) .. " " .. renewed)
    check(heldNames() == "", label .. ": every input is let go by then", heldNames())
    check(not said, label .. ": and nothing is said")
  end
end
timed = false
do
  local on = live()
  silent = true
  home.requestClose()
  local said
  local took = run(400, function() said = said or shown("Not everything reached the flight controller.") and now or nil return ended end)
  check(on and ended and said, "no answer: said, and the tool ends all the same", took)
  check(took and took <= 105, "no answer: after ten seconds at most", took)
  live()
  silent = true
  home.requestClose()
  run(400, function() return shown("Not everything reached the flight controller.") end)
  pass(1)
  check(not ended, "a key in the first second, a press or a release from before, does not end the notice")
  run(10)
  check(not ended, "it stands on")
  pass(1)
  check(ended, "a key ends it after that")
end
-- What the queue throws away has not arrived either: a link lost while the tool closes, for good or for a moment, and a
-- write the flight controller did not answer.
for _, case in ipairs({ { "lost for good", 1000 }, { "lost for 0.2 s", 2 } }) do
  local on = live()
  silent = true
  home.requestClose()
  local said, from, stood, rssi = nil, 0, 0, _G.getRSSI
  local took = run(400, function()
    from = from + 1
    if from == 30 then _G.getRSSI = function() return 0, 45, 42 end end
    if from == 30 + case[2] then _G.getRSSI, silent = rssi, false end
    if shown("Not everything reached the flight controller.") then said, stood = said or from, stood + 1 end
    return ended
  end)
  _G.getRSSI = rssi
  check(on and ended and heldNames() ~= "", "link " .. case[1] .. " while closing: the inputs are still held (control)", heldNames())
  check(said ~= nil, "link " .. case[1] .. " while closing: said", took)
  check(stood >= 29, "link " .. case[1] .. " while closing: it stands for three seconds", stood)
end
-- Let go while the link is away: the release is meant for the link before. Where that flight controller gave its id, it goes out
-- once the same one is back; where it gave none, before or behind the loss, the queue cannot know that it is the same, and
-- drops it.
for _, case in ipairs({ { "with an id", false, false }, { "without an id", true, true }, { "without an id once it is back", true, false } }) do
  nameless = case[3]
  local on = live()
  local said, from, rssi = nil, 0, _G.getRSSI
  local id, link = _G.rfsuite.session.mcu_id, nil
  _G.getRSSI, silent = function() return 0, 45, 42 end, true
  run(5)
  home.requestClose()
  run(400, function()
    from = from + 1
    if from == 3 then _G.getRSSI, silent, nameless = rssi, false, case[2] end
    if _G.rfsuite then link = _G.rfsuite.require("tasks/msp/runtime.lua").linkNow() end
    said = said or shown("Not everything reached the flight controller.")
    return ended
  end)
  _G.getRSSI, nameless = rssi, false
  local label = "closed while the link is away, a flight controller " .. case[1]
  check(on and ended and (id == nil) == case[3] and (link.id == nil) == case[2], label .. ": the tool ends (control)", id)
  check((heldNames() ~= "") == case[2], label .. ": the inputs" .. (case[2] and " are still held (control)" or " are let go"), heldNames())
  if case[2] then check(said == true, label .. ": said", said) end
end
do
  local on = live()
  silent = true
  home.requestClose()
  run(3)
  local queue = _G.rfsuite.require("tasks/msp/runtime.lua").getState().queue
  local add = queue.add
  -- The first of what is waiting is given up at its first silence, the others stay away.
  queue.queue.first, queue.queue.last = 1, 0
  if queue.currentMessage then queue.currentMessage.maxRetries = 0 end
  add(queue, { command = 191, payload = { 1, 0, 0 }, isWrite = true, maxRetries = 0, timeout = 0.3 })
  local stood = 0
  run(400, function() if shown("Not everything reached the flight controller.") then stood = stood + 1 end return ended end)
  check(on and ended and stood >= 29, "a write given up without an answer: said, for three seconds", stood)
end
do
  -- A save's write whose one answer is lost, and which the save proves by reading the value back: everything arrived.
  local on = live()
  delay = 1
  page.onSave({ requestRebuild = function() end, reportSave = function() end })
  local eaten, toBoard = 0, Stubs.pushFrame
  Stubs.pushFrame = function(command, f)
    if command == 0x7B and eaten == 0 and find(home.run, "MspRuntime").getState().queue.currentMessage.isWrite then
      eaten = 1
      return
    end
    return toBoard(command, f)
  end
  run(3)
  home.requestClose()
  local said = false
  run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  check(on and ended and eaten == 1 and heldNames() == "", "one answer of a save lost while closing: everything arrives (control)", heldNames())
  check(not said, "one answer of a save lost while closing: nothing is said")
end
do
  live()
  delay = 5
  leave()
  run(3)
  _G.rfsuite.require("lib/armed.lua").isArmed = function() return true end
  local took = run(400, function() return ended end)
  check(took and took <= 18, "armed meanwhile: nothing is waited for beyond the passes every close takes", took)
  check(not shown("Not everything reached"), "armed meanwhile: nothing is said")
end
do
  -- Nothing changed, nothing held: closed as before, also where the flight controller is silent and reads wait.
  live()
  page.onStar({ requestRebuild = function() end })
  run(2);
  (confirm.confirm or confirm.onConfirm)()
  find(page.onSave, "ui").dirty = false
  run(60)
  silent = true
  home.requestClose()
  local took = run(400, function() return ended end)
  check(took and took <= 20, "nothing to send: closed at once", took)
end
-- A save the tool is closed behind is sent to its end, also while it reads a value back and no write is waiting. The last of
-- each page is the control: the save is through before the pilot goes.
local function modes(count)
  openPage("setup_controls_modes_page")
  local ui = find(find(page.onSave, "saveModes") or page.onSave, "ui")
  for slot = 1, count do
    ui.modeRanges[slot].auxChannelIndex, ui.modeRanges[slot].range = 1, { start = 1300, ["end"] = 1700 }
    ui.dirtySlots[slot] = true
  end
  ui.dirty = true
end
local PAGES = {
  { "Swash Geometry", "43 171 171 171 250", function() live() end },
  -- Its block asks twice more, so it takes longer.
  { "Modes", "block 35 35 250 free", function() modes(2) end, within = 90 },
  -- What it writes is taken and never stored: two profile changes, no EEPROM write.
  { "Select Profile", "210 210", function() openPage("tools_select_profile_page") end },
  -- Its settings take a restart of the flight controller, which is asked for behind the EEPROM write. Back does not lead out
  -- of the page before they are stored, so the tool is closed from outside here; see below for the way out behind it.
  { "Configuration", "11 91 37 250 68", function()
    openPage("setup_configuration_page")
    local ui = find(page.onSave, "ui")
    ui.dirty = true
  end, true },
}
for _, case in ipairs(PAGES) do
  for _, times in ipairs({ { 0, 0 }, { 1, 1 }, { 2, 1 }, { 5, 0 }, { 5, 1 }, { 5, 2 }, { 5, 5 }, { 5, 60 } }) do
    case[3]()
    sent, delay = {}, times[1]
    local started = page.onSave({ requestRebuild = function() end, reportSave = function() end })
    run(times[2])
    if case[4] then home.requestClose() else leave() end
    local said
    local took = run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
    local order, last = {}, nil
    for _, cmd in ipairs(sent) do
      -- The restart is sent twice, as nothing answers it.
      if cmd ~= 68 or last ~= 68 then order[#order + 1] = cmd end
      last = cmd
    end
    local name = string.format("%s, answers after %.1f s, Back %.1f s behind Save", case[1], times[1] / 10, times[2] / 10)
    check(started ~= false and ended and table.concat(order, " ") == case[2], name .. ": sent to its end", table.concat(order, " ") .. ", " .. tostring(took))
    check(not said, name .. ": nothing is said")
    -- Two of the answers are to a save's questions about the clock.
    check(took and took <= (case.within or 75) + 2 * times[1], name .. ": closed as soon as it is through", took)
  end
end
-- A save under way may be waited for longer than a release. A model that is armed meanwhile does not wait for it.
for _, flying in ipairs({ true, false }) do
  live()
  sent, delay = {}, 15
  page.onSave({ requestRebuild = function() end, reportSave = function() end })
  run(1)
  leave()
  run(25)
  local label = "a save under way, " .. (flying and "armed" or "not armed") .. " behind the closing screen"
  check(not ended and state.closeSave, label .. ": the tool waits for it (control)")
  armed = flying
  local said
  local took = run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  check(took and (took <= 3) == flying, label .. (flying and ": closed at once" or ": waited for"), took)
  if flying then check(not said, label .. ": nothing is said") end
end
-- Stored, and the pilot goes while the restart is still to be asked for: it goes out, or its loss is told, as the settings
-- wait for it.
for _, lost in ipairs({ false, true }) do
  local rssi = _G.getRSSI
  openPage("setup_configuration_page")
  find(page.onSave, "ui").dirty = true
  delay = 5
  page.onSave({ requestRebuild = function() end, reportSave = function() end })
  local shared = _G.rfsuite.tasks.savePipeline
  run(100, function() return sent[#sent] == 250 end)
  delay = 20 -- the question in front of the restart takes longer than the way out
  local stored = run(100, function() return shared.run and shared.run.phase == "preflight" end)
  leave()
  local closing = state.isClosing and sent[#sent] == 250
  if lost then _G.getRSSI = function() return 0, 45, 42 end end
  local said
  run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  _G.getRSSI = rssi
  local label = "stored, Back before the restart is asked for, the link " .. (lost and "lost" or "there")
  check(stored and closing and ended, label .. ": the tool closes (control)", table.concat(sent, " "))
  check((sent[#sent] == 68) == not lost, label .. ": the restart", table.concat(sent, " "))
  check((said ~= nil and said) == lost, label .. ": said where it did not go out", said)
end
do
  -- A save that ends without having stored anything while the tool closes is told, as no page is left to say it.
  live()
  sent, delay = {}, 5
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local answer = reply(cmd, data)
    -- Taken, and another value read back.
    if cmd == 43 then FC.replies[42] = {}; for i = 1, #data do FC.replies[42][i] = (data[i] + 1) % 256 end end
    return answer
  end
  page.onSave({ requestRebuild = function() end, reportSave = function() end })
  leave()
  local said
  run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  check(ended and said and sent[#sent] ~= 250, "a save that fails while the tool closes: said", table.concat(sent, " "))
end
-- The block against arming that a save on Modes sets. Its release proves itself by the status, so a lost answer to it is no
-- loss; a block that stays, and a save that takes longer than the tool stays for, are told.
for _, case in ipairs({
  { "the answer to the release is lost", 2, false },
  { "the block stays", 2, true, stays = true },
  { "more to write than the tool stays for", 20, true },
}) do
  modes(case[2])
  sent, stays, delay = {}, case.stays == true, case[2] == 20 and 5 or 1
  local eaten, toRadio, saw = false, Stubs.pushFrame, nil
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local answer = reply(cmd, data)
    if sent[#sent] == "free" and cmd == 99 and not eaten then saw = true end
    return answer
  end
  Stubs.pushFrame = function(command, f)
    if command == 0x7B and saw and case[3] == false then eaten, saw = true, nil return end
    return toRadio(command, f)
  end
  page.onSave({ requestRebuild = function() end, reportSave = function() end })
  run(3)
  home.requestClose()
  local said
  local took = run(400, function()
    said = said or shown("Not everything reached the flight controller.")
    return ended
  end)
  check(ended and took <= 180, "Modes, " .. case[1] .. ": the tool closes", took)
  check((blocked == true) == (case.stays == true), "Modes, " .. case[1] .. ": the block", table.concat(sent, " "))
  check((said == true) == case[3], "Modes, " .. case[1] .. (case[3] and ": said" or ": nothing is said"), said)
  if case[3] == false then check(eaten, "Modes, " .. case[1] .. ": it was lost (control)") end
end
-- The request that blocks the model from arming is lost on its way, so the model can be armed while the save still owes the release.
-- The tool closed then puts nothing up over the armed model. On the ground the same is told.
for _, flying in ipairs({ false, true }) do
  modes(20)
  sent, delay = {}, 5
  local toBoard = Stubs.onPush
  Stubs.onPush = function(kind, p)
    -- The command stands behind the flags in MSPv2, in front in the compact framing.
    if (p[3] & 0x10) ~= 0 and p[(p[3] >> 5) & 3 == 3 and 4 or 5] == 99 then silent = true end
    return toBoard(kind, p)
  end
  page.onSave({ requestRebuild = function() end, reportSave = function() end })
  local lost = run(100, function() return silent end)
  armed = flying
  run(5)
  local Armed, Pipeline = _G.rfsuite.require("lib/armed.lua"), _G.rfsuite.require("tasks/msp/save_pipeline.lua")
  local before, owes = Armed.isArmed(), Pipeline.owesRelease()
  home.requestClose()
  local said, cut, reading
  local took = run(400, function()
    if state.closeReleaseCut and not cut then cut, reading = true, Armed.isArmed() end
    said = said or shown("Not everything reached the flight controller.")
    return ended
  end)
  local label = "Modes, the block never arrives, " .. (flying and "armed" or "not armed") .. " as the tool is closed"
  check(lost and before == flying and owes and cut and reading == flying and ended and not blocked, label .. ": the release is waited for in vain (control)",
    string.format("armed %s, owed %s, cut %s, armed at the cut %s, %s passes", tostring(before), tostring(owes), tostring(cut), tostring(reading), tostring(took)))
  check((said == true) == not flying, label .. (flying and ": nothing is said" or ": said"), said)
end

-- Behind *ELRS -> RF* the flight controller is restarted, and the tool is closed right behind the store. Where the restart may not be
-- sent any more -- another flight controller, one without an id, too late -- the closing tool says to switch it off and on; where it
-- goes out, or the model is armed, it says nothing.
for _, case in ipairs({ { "it goes out", {}, false }, { "another flight controller", { board = "another" }, true }, { "no id", { nameless = true }, true },
  { "too late", { age = 60 }, true }, { "armed", { armed = true }, false } }) do
  nameless = case[2].nameless
  openPage("setup_mixer_swashgeometry_page")
  sent = {}
  local Armed, shared = _G.rfsuite.require("lib/armed.lua"), _G.rfsuite.tasks.savePipeline
  local owed = { result = { status = "done", saved = true, pageId = "diagnostics_elrs_link_page", mcuId = case[2].board or _G.rfsuite.session.mcu_id },
    armed = Armed.changeCount(), at = _G.getTime() / 100 - (case[2].age or 0) }
  if case[2].armed then armed = true run(5) end
  shared.owedRestart = owed
  home.requestClose()
  local said
  local took = run(400, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  local label = "a restart owed behind a stored write, " .. case[1]
  check(ended and shared.owedRestart == nil, label .. ": the tool closes, and it is not owed any more", took)
  check((table.concat(sent, " ") == "68") == (case[1] == "it goes out"), label .. ": the restart", table.concat(sent, " "))
  check((said == true) == case[3], label .. (case[3] and ": said" or ": nothing is said"), said)
end
nameless = nil
-- The same while another save is still on its way as the tool is closed: the restart begins behind it, or is refused then. And refused
-- in a pass that was stopped before the closing tool took note of it: the notice that stands says it.
for _, case in ipairs({ { "goes out behind a save", nil, false }, { "refused behind a save", "another", true }, { "refused before the tool looked", "another", true, true } }) do
  openPage("setup_mixer_trims_page")
  local Pipeline, shared = _G.rfsuite.require("tasks/msp/save_pipeline.lua"), _G.rfsuite.tasks.savePipeline
  sent, delay = {}, case[4] and 0 or 3
  if not case[4] then
    page.onSave({ requestRebuild = function() end, reportSave = function() end })
    assert(run(60, function() return shared.run ~= nil and #sent > 0 end), "no save is on its way")
  end
  shared.owedRestart = { result = { status = "done", saved = true, pageId = "diagnostics_elrs_link_page", mcuId = case[2] or _G.rfsuite.session.mcu_id },
    armed = _G.rfsuite.require("lib/armed.lua").changeCount(), at = _G.getTime() / 100 }
  if case[4] then Pipeline.stillSending() end
  home.requestClose()
  local said
  local took = run(600, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  local label, wire = "a restart owed behind a stored write, " .. case[1], table.concat(sent, " ")
  check(ended and shared.owedRestart == nil, label .. ": the tool closes, and it is not owed any more", took)
  check((string.sub(wire, -6) == "250 68") == (case[1] == "goes out behind a save"), label .. ": the restart", wire)
  check((said == true) == case[3], label .. (case[3] and ": said" or ": nothing is said"), said)
end

-- The write itself on its way as the tool is closed, and passes from then on stopped at the instruction limit: `stopHere` is asked at
-- each line of the save pipeline and of the closing. Answers how many were stopped, and what is wrong where the restart neither goes out,
-- once, nor is said to be missing. `before`: the tool is closed only once the write is answered and its end was stopped.
local function closedAndStopped(wait, stopHere, before)
  openPage("setup_mixer_swashgeometry_page")
  local Pipeline, link = _G.rfsuite.require("tasks/msp/save_pipeline.lua"), _G.rfsuite.require("tasks/msp/runtime.lua").getState().link
  sent, delay = {}, wait
  assert(Pipeline.startBackground({ pageId = "elrs_fc_sync", restartBehind = true, ticket = {},
    steps = { { command = 37, label = "write", payload = { table.unpack(FC.replies[36]) } } } }, { link = link, id = link.id }), "the write was not taken")
  if not before then home.requestClose() end
  local tool, stops, said, restarts = home.run, 0, false, 0
  home.run = function(event)
    debug.sethook(function()
      local info = debug.getinfo(2, "Snf")
      if (info.func == tool or info.func ~= home.closeHeld and not string.find(info.source, "save_pipeline.lua", 1, true)) or not stopHere(info.name) then return end
      debug.sethook()
      stops = stops + 1
      error("CPU limit", 0)
    end, "l")
    local ok, answer = pcall(tool, event)
    debug.sethook()
    if not ok and not string.find(tostring(answer), "CPU limit", 1, true) then error(answer, 0) end
    return ok and answer or 0
  end
  if before then
    assert(run(60, function() local write = _G.rfsuite.tasks.savePipeline.run return write and write.result end), "the write is not answered")
    run(3)
    before()
    home.requestClose()
  end
  run(900, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  for i = 1, #sent do if sent[i] == 68 then restarts = restarts + 1 end end
  local right = ended and (restarts == 1 or restarts == 0 and said)
  return stops, not right and string.format("closed %s, sent %s, said %s", tostring(ended), table.concat(sent, " "), tostring(said)) or nil
end
do
  local places, bad, first = 0, 0, nil
  for at = 1, 2000, 29 do
    local lines = 0
    local stops, wrong = closedAndStopped(4, function() lines = lines + 1 return lines == at end)
    if wrong then bad, first = bad + 1, first or at .. ": " .. wrong end
    if stops == 0 then break end
    places = places + 1
  end
  check(places > 20 and bad == 0, string.format("a write that owes a restart, the tool closed on it and one pass stopped, at %d places: one restart, or said", places), first)
  -- Answered fast enough to settle within the passes every close takes. Behind them the closing tool goes on with the save in the
  -- pass that was stopped, which here is not stopped again.
  for times = 1, 4 do
    local left = times
    local stops, wrong = closedAndStopped(2, function(name) if name ~= "settle" or left == 0 then return false end left = left - 1 return true end)
    check(stops == times and not wrong, "the same, stopped as the write settles in " .. times .. " passes", wrong or stops .. " stops")
  end
  local closing = false
  local stops, wrong = closedAndStopped(0, function(name) return name == "settle" and not closing end, function() closing = true end)
  check(stops > 2 and not wrong, "the same, stopped there in each pass until the tool is closed", wrong or stops .. " stops")
end

-- A restart on its own that was seen, its end stopped as well: it stored nothing, and there is nothing to say. Not seen, there is.
for _, seen in ipairs({ true, false }) do
  openPage("setup_mixer_swashgeometry_page")
  local shared = _G.rfsuite.tasks.savePipeline
  shared.run = { desc = { pageId = "elrs_fc_sync", steps = {} }, restart = true, reboot = true, phase = "reload",
    result = { status = seen and "done" or "timeout", saved = false, restart = true, reboot = true, rebootProven = seen or nil } }
  home.requestClose()
  local said
  run(900, function() said = said or shown("Not everything reached the flight controller.") return ended end)
  check(ended and shared.run == nil and (said == true) == not seen, "a restart on its own, " .. (seen and "seen: nothing is said" or "not seen: said"), said)
end

print(string.format("tool close waits: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
