-- The tool opened from the radio's Tools page ends together with its MSP queue. Closed during a save on Modes it stays until the
-- block against arming is taken back, a few seconds at most. The real tool on the accounting stubs, on a scripted flight
-- controller whose answers take a while. Offline, from the repository root:
--   lua5.3 bin/msp/verify_arming_block_close.lua [--verbose]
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

local BLOCK, STATUS, RANGE, EEPROM = 99, 101, 35, 250
local home, state, page, delay, waiting, now, silent, frame, ended, blocked, sent
local push = Stubs.pushFrame
local function run(n, stop)
  for i = 1, n do
    if ended then return i - 1 end
    Stubs.tick()
    now, frame = now + 1, (frame + 1) % 256
    push(0x88, { 0xEA, 0xC8, frame, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, 0, 0x10, 0x11, 0x09, 0x60 })
    while waiting[1] and waiting[1].at <= now do push(0x7B, table.remove(waiting, 1).frame) end
    if home.run(0) == 2 then ended = true end
    if stop and stop() then return i end
  end
end
-- The tool with Modes up and read, and two ranges changed, or as many as asked for.
local function open(count)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies("src/rfsuite/tasks/msp/api", FILES)
  Stubs.installTool()
  delay, waiting, now, silent, frame, ended, blocked, sent = 0, {}, 0, false, 0, false, false, {}
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 100, -60
  _G.getSourceValue = function(name) return Stubs.sensors[name], Stubs.sensors[name] ~= nil end
  FC.dynamicReply = function(cmd, data)
    if cmd == BLOCK then blocked = data[1] == 1 end
    if cmd == BLOCK or cmd == RANGE or cmd == EEPROM then sent[#sent + 1] = cmd end
    local reply = FC.replies[cmd]
    if cmd == STATUS then
      reply = { table.unpack(reply) }
      reply[20] = blocked and 1 or 0
    end
    return reply
  end
  Stubs.pushFrame = function(command, f)
    if command ~= 0x7B or delay == 0 then return push(command, f) end
    waiting[#waiting + 1] = { at = now + delay, frame = f }
  end
  local toBoard = Stubs.onPush
  Stubs.onPush = function(...) if silent then return true end return toBoard(...) end
  home = assert(loadfile("src/rfsuite/ui/home.lua"))()
  home.init({})
  state = assert(find(home.run, "state"))
  assert(run(600, function() return not state.initialLoad and _G.rfsuite.session.mcu_id ~= nil end), "never connected")
  run(60)
  assert(assert(find(home.init, "openLanding"))("setup_controls_modes_page"), "the page is not offered")
  state.pendingBuildUI = true
  assert(run(400, function()
    page = find(home.run, "getActivePageModule")()
    return page and page.canSave and page.canSave() == true
  end), "the page was never read")
  local ui = find(find(page.onSave, "saveModes") or page.onSave, "ui")
  for slot = 1, count or 2 do
    ui.modeRanges[slot].auxChannelIndex, ui.modeRanges[slot].range = 1, { start = 1300, ["end"] = 1700 }
    ui.dirtySlots[slot] = true
  end
  ui.dirty = true
end
local function save() return page.onSave({ requestRebuild = function() end, reportSave = function() end }) end

for _, wait in ipairs({ 0, 1, 2, 5 }) do
  -- Closed 0 to 6 s behind Save; the last is behind the end of the save, the control.
  for _, behind in ipairs({ 0, 1, 2, 4, 6, 9, 13, 60 }) do
    open()
    delay = wait
    local started = save()
    run(behind)
    home.requestClose()
    local took = run(400)
    local label = string.format("answers after %.1f s, closed %.1f s behind Save", wait / 10, behind / 10)
    check(started ~= false and ended and not blocked, label .. ": not blocked", table.concat(sent, " "))
    check(table.concat(sent, " ") == "99 35 35 250 99" or #sent == 0, label .. ": saved to its end or not begun", table.concat(sent, " "))
    -- Two of the answers are to the questions about the clock.
    check(took and took <= 90 + 2 * wait, label .. ": closed as soon as it is through", took)
  end
end
for _, count in ipairs({ 5, 12, 20 }) do
  -- More to write than the tool stays for: the save is ended, and the block taken back behind it.
  open(count)
  delay = 5
  save()
  run(10)
  home.requestClose()
  local took = run(600)
  check(ended and not blocked and sent[#sent] == BLOCK, count .. " ranges on a slow link: not blocked", table.concat(sent, " "))
  check(took and took <= 160, count .. " ranges on a slow link: closed", took)
end
for _, case in ipairs({ { "the first range", RANGE, 1, true }, { "the commit", EEPROM, 1 } }) do
  -- Cut short while one message is out and its answer does not come: what the save comes to says that it may have been taken.
  -- The range is given up by the queue before the closing tool would come to it, so there the cut is made at once.
  open()
  local reply, seen = FC.dynamicReply, 0
  local lost, verdict, sentAny = false, nil, nil
  FC.dynamicReply = function(cmd, data)
    local out = reply(cmd, data)
    if cmd == case[2] then seen = seen + 1; lost = lost or seen == case[3] end
    return out
  end
  local answer = Stubs.pushFrame
  Stubs.pushFrame = function(command, f) if command == 0x7B and lost then return end return answer(command, f) end
  local shared = _G.rfsuite.tasks.savePipeline
  save()
  run(200, function() return lost end)
  if case[4] then
    check(shared.run.sentAny ~= true and shared.run.waitsFor.command == RANGE, case[1] .. " is out and not noted yet (control)", shared.run.sentAny)
    _G.rfsuite.require("tasks/msp/save_pipeline.lua").cutShort()
  end
  home.requestClose()
  run(600, function()
    if not verdict and shared.run and shared.run.verdict then verdict, sentAny = shared.run.verdict, shared.run.sentAny end
    return false
  end)
  check(ended and verdict and verdict.status == "failed", case[1] .. " not answered: cut short and closed", verdict and verdict.status)
  check(sentAny == true, case[1] .. " not answered: it says that values may have arrived", sentAny)
  check((verdict and verdict.extra and verdict.extra.commitSent) == (case[2] == EEPROM and true or nil),
    case[1] .. " not answered: whether the commit was sent", verdict and verdict.extra and verdict.extra.commitSent)
end
do
  -- The flight controller falls silent: the tool does not stay for it.
  open()
  save()
  run(100, function() return sent[#sent] == RANGE end)
  silent = true
  home.requestClose()
  local took = run(400)
  check(ended and took <= 160, "no answer any more: closed after a few seconds", took)
end
do
  -- Nothing saved: closed as before.
  open()
  home.requestClose()
  local took = run(400)
  check(ended and took <= 20, "nothing saved: closed at once", took)
end
print(string.format("arming block of a closing tool: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
