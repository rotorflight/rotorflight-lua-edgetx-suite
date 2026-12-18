-- A write reaches only the flight controller it was meant for: after a lost link, values read from one
-- helicopter, or a restart asked for it, may not go to another one that connects next, and on the same one
-- what is still wanted has to arrive. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_write_bound_to_board.lua [--verbose]
--
-- The real dashboard widget with the real tool hosted in it, the pages, the save pipeline, the MSP queue
-- and runtime run against the scripted flight controller in bin/accounting/stubs/fc.lua. Two boards are
-- scripted, A and B, with ids of their own; every request is noted with the board that got it.
--
-- What is checked:
--   held page    a save notice holds the page over the loss; after it Save, Back, Reload, a live change;
--   open page    the same without a notice, after a loss too short for the page to be closed;
--   restart      the link goes during the clock read before the restart;
--   save's link  each write, commit and restart of a save names the link its page was opened on; red if one
--                of the fields in tasks/msp/save_pipeline.lua is missing, for example after a merge;
--   page closed  the lost link closes a page, which takes a live change back and releases its override;
--   ends         what waits for the board's id ends with arming, the next loss, an id that is not answered;
--   link down    a request queued while the link is down is for the board that was there;
--   read on B    a page that could read while another board was on the link saves nothing on A;
--   battery      a profile pressed in the dashboard's menu goes only to the board its capacities were read on,
--                after a short and after a long gap;
--   one board    two losses in one flight, in every order, keep its log entry and its values; a short gap
--                starts nothing over;
--   others       a clock write for board B goes out although a page of board A is open;
--   left behind  Ports saves nothing an earlier board left in the session or in the page, the telemetry
--                configuration the ELRS sync starts from is gone, a page whose close was stopped half way
--                sends nothing when it is closed once more;
--   signature    a pass stopped while it changes leaves none that stands for another board;
--   armed        what a handler queues while the queue is cleared for an armed model does not go out;
--   stops        one pass stopped at an instruction of the runtime, the queue or the cache, where the loss
--                or the return is seen, and running on as it does on the radio: nothing of A reaches B, no
--                id of A stays, B is identified and can be written to.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local verbose = false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then verbose = true else
    io.stderr:write("usage: lua5.3 bin/msp/verify_write_bound_to_board.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR = "src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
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

local UID, MIXER, MIXER_INPUT, OVERRIDE, EEPROM, REBOOT, CLOCK = 160, 43, 171, 191, 250, 68, 246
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
  if up then pushFrame() else w.forget() end
  if w.full then w.widget.refresh(w.widget, 0) else w.widget.background(w.widget) end
  if not up then w.forget() end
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
local function newWorld()
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  w = { cycle = 0, log = {}, armed = false, board = "A", mute = {} }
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
  FC.dynamicReply = function(cmd, data)
    local bytes = {}
    for i, b in ipairs(data) do bytes[i] = b end
    w.log[#w.log + 1] = { at = w.cycle, board = w.board, cmd = cmd, bytes = bytes }
    if cmd == UID then return w.board == "B" and uidB or uid end
    return FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if w.linkDown then return true end
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      muted = w.mute[cmd] == true
    end
    if muted then return true end
    return toBoard(frameType, p)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local started = false
  run(1500, function()
    local active = connected()
    if active then started = true end
    return started and active == false
  end)
  assert(started and _G.rfsuite.session.mcu_id, "the first connect did not finish")
end

local function hidden(name)
  local home = w.home
  local M = find(home.run, "M")
  return assert(find(home.run, name) or find(home.init, name) or find(M.buildUI, name), name .. " missing")
end

-- The page opened from the dashboard's menu, read and ready to be saved.
-- `standing`: from the tool's own menu, which stays when the page is left; otherwise on a visit, which closes it.
local function openPage(menuId, standing)
  newWorld()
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

local function save() hidden("onSave")(true) end
-- Reload asks first (Confirm on Reload); answered here, and that it read again is the caller's to check.
local function reload()
  w.confirm = nil
  hidden("onReload")()
  if w.confirm then w.confirm.confirm() end
end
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

-- Every payload of `cmd` a board got after `from`.
local function payloads(board, from, cmd)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and e.cmd == cmd then out[#out + 1] = e.bytes end
  end
  return out
end

-- Is `rollback` the record of `trial` with the one trim, raised by `step`, put back?
local function isOriginal(rollback, trial, step)
  if not rollback or not trial or #rollback ~= #trial then return false end
  local off = 0
  for i = 1, #trial do if rollback[i] ~= trial[i] then
    if trial[i] - rollback[i] ~= step then return false end
    off = off + 1
  end end
  return off == 1
end

-- Four releases, one for each input, all with the same value, which is not the one that switched it on.
local function releasesAll(list, on)
  local inputs, n = {}, 0
  for _, p in ipairs(list) do
    if not inputs[p[1]] then inputs[p[1]] = true n = n + 1 end
    if p[2] ~= list[1][2] or p[3] ~= list[1][3] then return false end
  end
  return #list == 4 and n == 4 and (on[2] ~= list[1][2] or on[3] ~= list[1][3])
end

local function enterPhase(phase)
  save()
  assert(run(300, function()
    local progress = Pipeline().getProgress()
    return progress ~= nil and progress.phase == phase
  end), "the save never reached " .. phase)
end

-- ---------------------------------------------------------------------------------------------
-- Held page: the save fails with the link, its notice holds the page
-- ---------------------------------------------------------------------------------------------

for _, act in ipairs({ "save", "back", "reload", "change" }) do
  openPage("setup_mixer_trims_page")
  w.page.onStar({})
  w.confirm.confirm()
  run(20)
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 1
  ui.dirty = true
  run(20)
  local from = w.cycle
  w.mute[MIXER] = true
  save()
  run(5)
  lose(60)
  check(Pipeline().hasOutcome() and pageOpen(), "held page: the notice holds the page over the loss (" .. act .. ")")
  from = w.cycle
  back("B")
  run(300)
  check(string.sub(tostring(_G.rfsuite.session.mcu_id), 1, 2) == "2c", "held page: board B has answered its id (" .. act .. ")")
  Pipeline().dismiss()
  if act == "save" then save()
  elseif act == "reload" then reload()
  elseif act == "change" then ui.config.swash_trim_0 = ui.config.swash_trim_0 + 1
  else w.state.lastBackTick = 0 hidden("leaveCurrentPage")() end
  run(80)
  local sent = got("B", from, PAGE_WRITES)
  check(sent == "", "held page: " .. act .. " after the notice sends nothing to another board", sent)
end

do
  openPage("setup_mixer_trims_page")
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 7
  local edited = ui.config.swash_trim_0
  ui.dirty = true
  w.mute[MIXER] = true
  save()
  run(5)
  lose(60)
  back("A")
  run(300)
  Pipeline().dismiss()
  run(20)
  check(pageOpen() and ui.config.swash_trim_0 == edited, "held page: on the same board it stays open with its changes")
  local from = w.cycle
  save()
  run(100)
  check(got("A", from, PAGE_WRITES) == "43 250", "held page: and Save goes through there", got("A", from, PAGE_WRITES))
end

-- No notice at all: the loss is too short for the page to be closed, and the pilot goes on.
for _, when in ipairs({ "at once", "once the board has given its id" }) do
  openPage("setup_mixer_trims_page")
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 7
  ui.dirty = true
  run(5)
  lose(15)
  check(pageOpen(), "open page: a loss of a second and a half leaves it open (control, " .. when .. ")")
  local from = w.cycle
  back("B")
  run(when == "at once" and 1 or 60)
  check(samePage(), "open page: it is still the one that is up (control, " .. when .. ")")
  save()
  run(120)
  check(got("B", from, PAGE_WRITES) == "", "open page: Save " .. when .. " sends nothing to another board", got("B", from, PAGE_WRITES))
end

-- ---------------------------------------------------------------------------------------------
-- Restart: the link goes during the clock read that comes before it
-- ---------------------------------------------------------------------------------------------

-- Control: undisturbed, the same save restarts its board, and the record below sees that restart.
do
  openPage("setup_configuration_page")
  local from = w.cycle
  save()
  run(400, function() return not Pipeline().isActive() or Pipeline().hasOutcome() end)
  check(string.find(got("A", from, PAGE_WRITES), "68", 1, true) ~= nil, "restart: an undisturbed save restarts its board (control)",
    got("A", from, PAGE_WRITES))
  if Pipeline().hasOutcome() then Pipeline().dismiss() end
  run(20)
end

for _, board in ipairs({ "B", "A" }) do
  openPage("setup_configuration_page")
  w.mute[186], w.mute[187] = true, true
  enterPhase("preflight")
  lose(60)
  local from = w.cycle
  back(board)
  run(200)
  local progress = Pipeline().getProgress()
  -- The read before the restart is dropped with the link, so no restart is asked for: the settings are stored, and
  -- the notice says the restart could not be confirmed. A restart queued then would go out whenever a link is back.
  check(got("B", from, PAGE_WRITES) == "", "restart: another board is not restarted", got("B", from, PAGE_WRITES))
  check(got("A", from, PAGE_WRITES) == "", "restart: nor the same one once it is back", got("A", from, PAGE_WRITES))
  check(progress ~= nil and progress.status == "done" and progress.saved == true
    and progress.result and progress.result.reboot == true and progress.result.rebootProven == nil,
    "restart: the save reports stored settings and a restart not confirmed (" .. board .. ")",
    progress and (tostring(progress.status) .. ", saved " .. tostring(progress.saved)))
end

-- ---------------------------------------------------------------------------------------------
-- The read before the restart is not answered while the receiver's link stays up, and another flight controller answers
-- behind it: the board on the link is not read again then, so a restart sent now could reach that one. None is sent.
do
  openPage("setup_configuration_page")
  w.mute[186], w.mute[187] = true, true
  enterPhase("preflight")
  local from = w.cycle
  run(120)
  w.board, w.mute = "B", {}
  run(400)
  check(not string.find(got("B", from, PAGE_WRITES), "68", 1, true), "silent read: the flight controller answering now is not restarted",
    got("B", from, PAGE_WRITES))
  local progress = Pipeline().getProgress()
  check(progress ~= nil and progress.status == "done" and progress.saved == true and progress.result.rebootProven == nil,
    "silent read: stored, restart not confirmed", progress and tostring(progress.status))
end

-- ---------------------------------------------------------------------------------------------
-- The save's link: every write of a save names the link its page was opened on
-- ---------------------------------------------------------------------------------------------

-- Looked at on the messages themselves. Where one of them does not name it, other guards can still keep it
-- from the next board in the sequences above, and the gap would not show there.
do
  openPage("setup_configuration_page")
  local link = Msp().pageLink and Msp().pageLink()
  check(link ~= nil and link == Msp().getState().link, "save's link: the page has one (control)")
  local queue, seen = Msp().getState().queue, {}
  local add = queue.add
  queue.add = function(self, message)
    local client = tostring(message.client)
    if message.isWrite == true and string.sub(client, 1, 5) == "save:" then
      local kind = message.command == EEPROM and "commit" or message.command == REBOOT and "restart" or "write"
      if string.sub(client, -8) == ":restart" then kind = "offered " .. kind end
      seen[kind] = seen[kind] or { n = 0, wrong = 0 }
      seen[kind].n = seen[kind].n + 1
      if link == nil or message.forLink ~= link then seen[kind].wrong = seen[kind].wrong + 1 end
    end
    return add(self, message)
  end
  local function names(kind, where)
    local s = seen[kind] or { n = 0, wrong = 0 }
    check(s.n > 0 and s.wrong == 0, "save's link: the " .. kind .. " names it (" .. where .. ")", s.n .. " queued, " .. s.wrong .. " without it")
  end
  -- A save that fails at its commit, and the restart offered after it.
  w.mute[EEPROM] = true
  save()
  run(600, function() return Pipeline().hasOutcome() end)
  names("write", "queueWrite, run.link from M.start")
  names("commit", "queueCommit")
  w.mute = {}
  local ok, why = Pipeline().restartAfterFailure()
  check(ok == true, "save's link: the restart is offered after the failure (control)", why)
  run(100)
  names("offered restart", "queueReboot, link kept by finish and restartAfterFailure")

  -- A save that goes through, with the restart that belongs to it.
  openPage("setup_configuration_page")
  link, queue, seen = Msp().pageLink and Msp().pageLink(), Msp().getState().queue, {}
  add = queue.add
  queue.add = function(self, message)
    if message.command == REBOOT then
      seen.restart = seen.restart or { n = 0, wrong = 0 }
      seen.restart.n = seen.restart.n + 1
      if link == nil or message.forLink ~= link then seen.restart.wrong = seen.restart.wrong + 1 end
    end
    return add(self, message)
  end
  save()
  run(200)
  names("restart", "queueReboot")

  -- The read that has to hold before a write: asked of the flight controller the write is for.
  openPage("setup_configuration_page")
  link, queue, seen = Msp().pageLink(), Msp().getState().queue, {}
  add = queue.add
  queue.add = function(self, message)
    if message.client == "save:checked" and not message.isWrite then
      seen.check = { n = 1, wrong = message.forLink == link and 0 or 1 }
    end
    return add(self, message)
  end
  Pipeline().start({ pageId = "checked", reboot = false, steps = { { command = 33, payload = { 1 },
    check = { command = 101, holds = function() return true end } } } })
  run(60)
  names("check", "queueCheck")
end

-- ---------------------------------------------------------------------------------------------
-- Page closed: the lost link closes a page with a live change under its override
-- ---------------------------------------------------------------------------------------------

local function closedByLoss(passes, board)
  openPage("setup_mixer_trims_page")
  w.page.onStar({})
  w.confirm.confirm()
  run(20)
  local ui = find(w.page.onSave, "ui")
  local start = w.cycle
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 1
  ui.dirty = true
  run(20)
  local trial = payloads("A", start, MIXER)[1]
  lose(passes)
  check(not pageOpen(), "page closed: the lost link closed it")
  local from = w.cycle
  back(board)
  run(200)
  if board == "A" then
    local rollback, on = payloads("A", from, MIXER), payloads("A", 0, OVERRIDE)[1]
    check(#rollback == 1 and isOriginal(rollback[1], trial, 1), "page closed: the rollback is the record as it was read", #rollback)
    check(on ~= nil and releasesAll(payloads("A", from, OVERRIDE), on), "page closed: every input is released")
  end
  return got(board, from, PAGE_WRITES)
end
check(closedByLoss(60, "B") == "", "page closed: another board gets neither the rollback nor the release")
check(closedByLoss(60, "A") == "43 191 191 191 191", "page closed: the same board gets the rollback, then the release")
check(closedByLoss(600, "A") == "43 191 191 191 191", "page closed: after a minute without a link as well")

-- The writes of a save whose own time is over stay away from its board too.
for _, phase in ipairs({ "write", "commit", "preflight" }) do
  openPage("setup_configuration_page")
  w.mute = ({ write = { [11] = true }, commit = { [EEPROM] = true }, preflight = { [186] = true, [187] = true } })[phase]
  enterPhase(phase)
  lose(40 * PASSES_PER_SECOND)
  local from = w.cycle
  back("A")
  run(300)
  local sent = got("A", from, { [11] = true, [91] = true, [37] = true, [EEPROM] = true, [REBOOT] = true })
  check(sent == "", "page closed: 40 s after the loss nothing of a save in " .. phase .. " goes out", sent)
end

-- ---------------------------------------------------------------------------------------------
-- Ends of the wait
-- ---------------------------------------------------------------------------------------------

local function waitingWrite()
  newWorld()
  local queue = Msp().getState().queue
  lose(30)
  local told = {}
  queue:add({ client = "page", command = 33, isWrite = true, payload = { 1 },
    errorHandler = function(_, why) told[#told + 1] = tostring(why) end })
  back("A")
  w.mute[UID] = true
  local from = w.cycle
  run(20)
  check(#told == 0 and got("A", from, { [33] = true }) == "", "ends: the write waits while the board has not said who it is")
  return from, told
end
do
  local from, told = waitingWrite()
  w.armed = true
  run(20)
  w.mute, w.armed = {}, false
  run(400)
  check(told[1] == "cleared" and got("A", from, { [33] = true }) == "", "ends: arming drops it", table.concat(told, " "))

  from, told = waitingWrite()
  lose(30)
  back("A")
  run(300)
  check(told[1] == "cleared" and got("A", from, { [33] = true }) == "", "ends: the next loss drops it", table.concat(told, " "))

  from, told = waitingWrite()
  run(320)
  check(told[1] == "withheld", "ends: given up once the board has not answered its id", table.concat(told, " "))
  w.mute = {}
  run(400)
  check(got("A", from, { [33] = true }) == "" and #told == 1, "ends: and not sent when the id comes after all")

  from, told = waitingWrite()
  w.mute = {}
  run(200)
  check(got("A", from, { [33] = true }) == "33" and #told == 0, "ends: the id in time sends it (control)")
end

do
  newWorld()
  local queue = Msp().getState().queue
  lose(30)
  local from = w.cycle
  for _, client in ipairs({ "other", "page" }) do
    queue:add({ client = client, command = 33, isWrite = true, payload = { 1 } })
  end
  back("B")
  run(300)
  check(got("B", from, { [33] = true }) == "", "link down: a write queued then does not reach another board")
  queue:add({ client = "other", command = 33, isWrite = true, payload = { 2 } })
  run(30)
  check(got("B", from, { [33] = true }) == "33", "link down: one queued for that board does (control)")
end

for _, swap in ipairs({ true, false }) do
  openPage("setup_mixer_swash_page")
  -- Two losses too short for the page to close, the board in between does not give its id.
  w.linkDown = true
  run(5)
  w.linkDown = false
  if swap then w.board = "B" end
  w.mute[UID] = true
  run(6)
  local link = Msp().getState().link
  check(pageOpen() and (link == nil or link.id == nil), "read on B: the loss was seen and the page stayed open")
  reload()
  run(40)
  w.linkDown = true
  run(5)
  w.board, w.mute, w.linkDown = "A", {}, false
  run(60)
  local from = w.cycle
  check(samePage(), "read on B: the page is still the one that is up (control)")
  save()
  run(120)
  check(got("A", from, PAGE_WRITES) == "", "read on B: values of a link nobody identified are not saved on A", got("A", from, PAGE_WRITES))
end

-- ---------------------------------------------------------------------------------------------
-- Battery: a choice is worked out from capacities and is for the board they were read on
-- ---------------------------------------------------------------------------------------------

local PROFILE = 176
local CHOICE = { [PROFILE] = true, [EEPROM] = true }

-- The dashboard's BATTERY PROFILE menu, its first row pressed.
local function pressProfile()
  local Menu = _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua")
  w.widget.connectionReady = true
  local options = Menu.entry(w.widget, "battery_profile").options(w.widget)
  if options[1] then options[1].press(function() end) end
  return #options
end

do
  newWorld()
  w.full = true
  run(20)
  local from = w.cycle
  check(pressProfile() > 0, "battery: the menu offers the board's profiles (control)")
  run(60)
  check(got("A", from, CHOICE) == "176 250", "battery: a profile pressed is stored on its board (control)", got("A", from, CHOICE))
end

-- A pack picked in the dashboard, whose profile is written with the pick: by its own `profile` entry, or with `byCapacity`
-- by the capacity the board has for one of its profiles.
local function pickPack(byCapacity)
  local widget = w.widget
  -- In any of its methods: on screen the dashboard puts another one in place of its own refresh.
  local apply
  for _, method in pairs(widget) do apply = apply or find(method, "batteryPickApplyStep") end
  assert(type(apply) == "function", "the battery pick's step was not found")
  widget.preferences = widget.preferences or {}
  widget.preferences.flightlog = { enabled = true, set_fc_profile = true }
  local pick, config = widget.state.batteryPick, widget.state.battery_config
  local pack = { id = "A1", profile = 2 }
  if byCapacity then pack = { id = "A1", cap = config.batteryCapacity_1, cells = config.batteryCellCount_1 } end
  pick.loaded, pick.byId, pick.boardProfile = true, { A1 = pack }, nil
  widget._batteryPickRequest = "A1"
  apply(widget)
  return pick.applied
end

for _, byCapacity in ipairs({ false, true }) do
  local pack = byCapacity and "a pack matched by its capacity" or "a pack with a profile of its own"
  newWorld()
  w.full = true
  run(20)
  local from = w.cycle
  local applied = pickPack(byCapacity)
  run(60)
  check(applied == "queued" and got("A", from, CHOICE) == "176 250" and bytes("A", from, 176) == "1", "battery: " .. pack .. " writes its profile to its board (control)",
    tostring(applied) .. " " .. got("A", from, CHOICE) .. " " .. tostring(bytes("A", from, 176)))

  -- The same board back after a short gap, over which its capacities are not read again.
  lose(15)
  back("A")
  run(60)
  from = w.cycle
  applied = pickPack(byCapacity)
  run(200)
  check(applied == "queued" and got("A", from, CHOICE) == "176 250", "battery: " .. pack .. " still does after a gap of 1.5 s", tostring(applied) .. " " .. got("A", from, CHOICE))

  -- Two losses in one flight; after the second another board answers, without saying who it is.
  for _, gap in ipairs({ 15, 60 }) do
    newWorld()
    w.full = true
    run(20)
    w.armed = true
    run(20)
    lose(gap)
    back("A")
    run(60)
    lose(gap)
    w.armed = false
    from = w.cycle
    w.board, w.mute, w.linkDown = "B", { [UID] = true, [101] = true, [73] = true }, false
    run(20)
    applied = pickPack(byCapacity)
    run(400)
    check(applied == "queued", "battery: after two losses of " .. gap / 10 .. " s " .. pack .. " can be picked (control)", tostring(applied))
    check(got("B", from, CHOICE) == "", "battery: after two losses of " .. gap / 10 .. " s " .. pack .. " does not reach the second board", got("B", from, CHOICE))
  end
end

-- The second board does not answer the reads that come before its battery configuration, so what is offered is still
-- what the first one had; the long gap runs the connect sequence again, the short one does not.
for _, gap in ipairs({ 15, 60 }) do
  newWorld()
  w.full = true
  run(20)
  lose(gap)
  local from = w.cycle
  w.board, w.mute, w.linkDown = "B", { [101] = true, [73] = true }, false
  run(60)
  local offered = pressProfile()
  check(offered > 0, "battery: after " .. gap / 10 .. " s the menu still offers the first board's profiles (control)", offered)
  run(80)
  check(got("B", from, CHOICE) == "", "battery: one pressed after " .. gap / 10 .. " s does not reach the second board", got("B", from, CHOICE))
end

do
  -- The same board back after a short gap: its capacities are as good as before.
  newWorld()
  w.full = true
  run(20)
  lose(15)
  back("A")
  run(60)
  local from = w.cycle
  pressProfile()
  run(60)
  check(got("A", from, CHOICE) == "176 250", "battery: back on the same board a profile is stored", got("A", from, CHOICE))
end

-- ---------------------------------------------------------------------------------------------
-- One healthy helicopter: what a short or a long gap must not cost
-- ---------------------------------------------------------------------------------------------

-- A page over two short losses, the id not answered in between: nobody can say who was there, so its Save is refused.
-- Its trial value is put back all the same, by Reload, and its override released when it is left.
do
  openPage("setup_mixer_trims_page")
  local start = w.cycle
  w.page.onStar({})
  w.confirm.confirm()
  run(20)
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 1
  ui.dirty = true
  run(20)
  local trial, on = payloads("A", start, MIXER)[1], payloads("A", start, OVERRIDE)[1]
  check(trial ~= nil and on ~= nil, "one board: the trial value and the override are on it (control)")
  lose(15)
  w.mute, w.linkDown = { [UID] = true }, false
  run(4)
  lose(15)
  local from = w.cycle
  back("A")
  run(60)
  check(pageOpen(), "one board: the page is still open after two short losses (control)")
  save()
  run(40)
  check(got("A", from, { [EEPROM] = true }) == "", "one board: its Save is refused", got("A", from, PAGE_WRITES))
  reload()
  run(60)
  local rollback = payloads("A", from, MIXER)
  check(#rollback == 1 and isOriginal(rollback[1], trial, 1), "one board: Reload puts the trial value back", #rollback)
  w.state.lastBackTick = 0
  hidden("leaveCurrentPage")()
  run(120)
  check(releasesAll(payloads("A", from, OVERRIDE), on), "one board: leaving releases the override", #payloads("A", from, OVERRIDE))
end

-- Two losses in one flight, in every order: its log entry and its values from before the first one stay.
for _, first in ipairs({ 5, 40 }) do for _, second in ipairs({ 15, 40 }) do
  newWorld()
  local session = _G.rfsuite.session
  w.armed = true
  run(60)
  local entry, flight = session.flightlog, session.flight
  local label = " (" .. first / 10 .. " s, then " .. second / 10 .. " s)"
  check(type(entry) == "table" and entry.open == true and type(flight) == "table", "one board: a flight has its entry and its values (control)" .. label)
  local startTicks = entry and entry.startTicks
  for _, gap in ipairs({ first, second }) do
    lose(gap)
    w.linkDown = false
    run(60)
  end
  check(session.flightlog == entry and entry.startTicks == startTicks, "one board: two losses in flight keep the entry" .. label)
  w.armed = false
  local wentDown = false
  run(5)
  local last, seconds = flight.last, flight.lastSeconds
  check(type(seconds) == "number" and seconds > 0, "one board: the flight that ended has a time (control)" .. label, seconds)
  run(300, function() if session.isConnected ~= true then wentDown = true end return false end)
  check(session.mcu_id ~= nil, "one board: after the landing it has given its id (control)" .. label)
  check(not wentDown, "one board: the landing is no new connection" .. label)
  check(session.flight == flight and flight.last == last and flight.lastSeconds == seconds, "one board: the values of the flight stay" .. label,
    flight.lastSeconds)
end end

-- A dropout only a pump with nothing to do could have seen, between two ticks: nothing was sent in it, and the
-- model's settings are not given away for it.
do
  newWorld()
  local session, queue = _G.rfsuite.session, Msp().getState().queue
  run(30)
  check(queue:isProcessed() and session.modelPreferences ~= nil, "one board: nothing is queued (control)")
  local id, prefs, link = session.mcu_id, session.modelPreferences, Msp().getState().link
  w.linkDown = true
  local turn = Msp().pump()
  queue:processQueue()
  w.linkDown = false
  check(turn == true and Msp().getState().link == link, "one board: with nothing to send no dropout is taken for a loss")
  run(10)
  check(session.mcu_id == id and session.modelPreferences == prefs, "one board: and the model's settings stay")
end

-- The connect sequence runs once per connection, as without this: not again after a short gap.
for _, gap in ipairs({ 5, 15 }) do
  newWorld()
  local from, wentDown = w.cycle, false
  local config = _G.rfsuite.session.battery_config
  lose(gap)
  back("A")
  run(400, function() if _G.rfsuite.session.isConnected ~= true then wentDown = true end return false end)
  check(not wentDown and got("A", from, { [CLOCK] = true }) == "" and _G.rfsuite.session.battery_config == config,
    "one board: a gap of " .. gap / 10 .. " s starts nothing over")
end

-- ---------------------------------------------------------------------------------------------
-- Others-- ---------------------------------------------------------------------------------------------
-- Others: writes that are not the page's are for the board on the link
-- ---------------------------------------------------------------------------------------------

do
  openPage("setup_mixer_swash_page")
  w.mute[MIXER] = true
  save()
  run(5)
  lose(60)
  local from = w.cycle
  back("B")
  run(400)
  check(pageOpen() and got("B", from, { [CLOCK] = true }) ~= "", "others: board B gets its clock while a page of board A is held")
end

-- ---------------------------------------------------------------------------------------------
-- Left behind: what an earlier board left in the session, and in a page whose close was stopped
-- ---------------------------------------------------------------------------------------------

local function closeTool()
  w.state.lastBackTick = 0
  w.state.isClosing = true
  run(60)
  assert(w.widget._toolHost == nil, "the tool did not close")
end

-- The stop put in. The code under test knows it by "CPU limit", as the radio's; the rest of the text is this test's
-- own, so any other error, one from the limit itself included, is one of the code under test.
local STOP = "CPU limit, put in by this test"
local function onlyTheStop(ok, err)
  if not ok and err ~= STOP then error(err, 0) end
end

-- Runs `fn` and stops it once, at the `at`-th instruction that `counts(source)` says yes to. The innermost
-- pcall takes the stop and the rest runs on, as after the radio's instruction limit.
local function stopped(at, counts, fn)
  local n, hit = 0, false
  debug.sethook(function()
    if hit or not counts(debug.getinfo(2, "S").source) then return end
    n = n + 1
    if n == at then
      hit = true
      debug.sethook()
      error(STOP, 0)
    end
  end, "", 1)
  local ok, err = pcall(fn)
  debug.sethook()
  onlyTheStop(ok, err)
  return hit
end

-- What became of a pick's write is told, and telling it is stopped at each instruction in turn. The press has to say it
-- all the same, the pick holds nothing back, and what comes again afterwards changes nothing any more: as soon as a pick
-- is recorded here, another profile is pressed in the menu, after which the board's is not known.
for _, way in ipairs({ "answered", "given up", "cleared", "dropped" }) do
  local count, wrong, again, first = 0, 0, 0, nil
  newWorld()
  w.full = true
  run(20)
  w.mute[250] = way == "given up"
  for at = 1, 400 do
    local widget = w.widget
    local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
    local report = Views.reporter(widget, "battery_pick")
    report("busy")
    local session = Views.session(widget)
    widget._batteryPickPress = { report = report, visit = session, top = Views.top(widget) }
    local applied = pickPack()
    local pick, queue = widget.state.batteryPick, Msp().getState().queue
    local write
    for i = queue.queue.first, queue.queue.last do
      local msg = queue.queue.data[i]
      if msg and msg.client == "battery-pick" then write = msg end
    end
    assert(applied == "queued" and write and write.processReply and write.errorHandler, "the pick queued no write")
    local settle = find(write.errorHandler, "settle")
    local stops = { [write.processReply] = true, [write.errorHandler] = true, [settle] = true, [find(settle, "answer")] = true, [report] = way ~= "answered" }
    local n, hit = 0, false
    local function stop()
      debug.sethook(function()
        if hit or not stops[debug.getinfo(2, "f").func] then return end
        n = n + 1
        if n == at then hit = true debug.sethook() error(STOP, 0) end
      end, "", 1)
    end
    local pressed, rest = false, 5
    for c = 1, 250 do
      if not hit then stop() end
      local ok, err = pcall(function()
        if c == 1 and way == "cleared" then queue:clear() end
        if c == 1 and way == "dropped" then queue:dropUnless(function(msg) return msg.client ~= "battery-pick" end, "link") end
        pass()
      end)
      debug.sethook()
      onlyTheStop(ok, err)
      if pick.boardProfile ~= nil then
        if pressed then again = again + 1 end
        pressed, pick.boardProfile = true, nil
      end
      if pick.writing == nil and queue:isProcessed() then rest = rest - 1 end
      if rest == 0 then break end
    end
    if not hit then break end
    count = count + 1
    local good, says = way == "answered" and "written" or "failed", (session.status or {}).battery_pick
    if pick.applied ~= good or pick.writing ~= nil or says ~= (way == "answered" and "ok" or "failed") then
      wrong, first = wrong + 1, first or string.format("stop %d: %s, press %s", at, tostring(pick.applied), tostring(says))
    end
    pick.writing = nil
  end
  check(count > 20, "battery: telling a pick that its write was " .. way .. " was stopped", count)
  check(wrong == 0, "battery: " .. way .. ": the pick and its press say so all the same", tostring(wrong) .. ", " .. tostring(first))
  check(again == 0, "battery: " .. way .. ": an answer that comes again changes nothing", again)
end
local function inQueue(source) return string.find(source, "tasks/msp/queue.lua", 1, true) ~= nil end
local function inRuntime(source) return string.find(source, "tasks/msp/runtime.lua", 1, true) ~= nil end
local function inMsp(source)
  return inQueue(source) or inRuntime(source) or string.find(source, "tasks/msp/cache.lua", 1, true) ~= nil
end

for _, how in ipairs({ "the tool opened again", "the tool left open" }) do
  openPage("setup_ports_page", true)
  run(60)
  local rows = find(w.page.onSave, "ui").portsWorking
  check(#rows > 0, "left behind: Ports has rows on the first board (control)", #rows)
  if how == "the tool opened again" then closeTool() else
    while not w.state.menu.isRoot() do w.state.menu.goBack() end
    hidden("scheduleBuildUI")(false)
    run(10)
  end
  lose(60)
  back("B")
  run(600)
  w.mute = { [54] = true, [4] = true }
  if how == "the tool opened again" then
    local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
    assert(Host.request(w.widget, "setup_ports_page", false), "the tool was refused")
    run(60)
    w.home = w.widget._toolHost.home
    w.state = find(w.home.run, "state")
  else
    assert(w.state.menu.openRootEntry("configuration", "setup") and w.state.menu.openEntry("ports"), "the menu refused Ports")
    hidden("scheduleBuildUI")(false)
    run(10)
  end
  run(400)
  assert(w.state.menu.getCurrentMenuId() == "setup_ports_page", "Ports is not up: " .. tostring(w.state.menu.getCurrentMenuId()))
  local ui = find(hidden("getActivePageModule")().onSave, "ui")
  check(#ui.portsWorking == 0, "left behind: Ports has no rows of an earlier board to change, " .. how, #ui.portsWorking)
  w.mute = {}
  local row = ui.portsWorking[2] or ui.portsWorking[1]
  -- Without a row there is nothing to change, so nothing is marked as changed either.
  if row then
    row.telem_baud_index = (row.telem_baud_index or 0) + 1
    ui.dirty = true
  end
  local from = w.cycle
  save()
  run(120)
  -- The EEPROM write and the restart of a save asked for here are this board's own.
  check(got("B", from, { [55] = true }) == "", "left behind: and saves none of them, " .. how, bytes("B", from, 55))
end

do
  newWorld()
  check(_G.rfsuite.session.telemetryConfigBuffer ~= nil, "left behind: the connect keeps a telemetry configuration")
  w.mute = { [73] = true }
  lose(60)
  w.board, w.linkDown = "B", false
  run(1500)
  check(_G.rfsuite.session.telemetryConfigBuffer == nil and _G.rfsuite.session.crsfTelemetryConfig == nil,
    "left behind: not for the next board, if that one does not answer the read")
end

for _, at in ipairs({ 1, 40, 90, 140, 190, 240 }) do
  openPage("setup_mixer_trims_page", true)
  w.page.onStar({})
  w.confirm.confirm()
  run(20)
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 7
  ui.dirty = true
  run(20)
  local hit = stopped(at, inQueue, function()
    while not w.state.menu.isRoot() do w.state.menu.goBack() end
    hidden("syncActivePageModule")()
  end)
  check(hit and w.state.menu.isRoot(), "left behind: the close was stopped, the tool is back at its menu", at)
  lose(60)
  back("B")
  run(300)
  local from = w.cycle
  check(pageOpen(), "left behind: the tool is still open when the next board is there (control)", at)
  closeTool()
  run(100)
  check(got("B", 0, PAGE_WRITES) == "", "left behind: closing the page once more sends nothing to the next board", got("B", from, PAGE_WRITES))
end

-- Opening a third page lets go of one from the first board's visit, and its close hook runs for that board. A pass
-- stopped while that is set or taken back leaves the page that opens with the link it opens on.
do
  local count, wrong = 0, 0
  for at = 1, 30 do
    openPage("setup_mixer_swash_page", true)
    local menu = w.state.menu
    local function show() hidden("scheduleBuildUI")(false) run(10) end
    menu.goBack()
    show()
    assert(menu.openEntry("trims"), "the menu refused Trims")
    show()
    while not menu.isRoot() do menu.goBack() end
    show()
    lose(60)
    back("B")
    run(600)
    assert(menu.openRootEntry("configuration", "setup") and menu.openEntry("mixer") and menu.openEntry("tail"), "the menu refused Tail")
    hidden("scheduleBuildUI")(false)
    local runtime, n, hit = Msp(), 0, false
    for _ = 1, 10 do
      if hit then pass() else
        debug.sethook(function()
          local fn = debug.getinfo(2, "f").func
          if hit or not fn or (fn ~= runtime.closing and fn ~= runtime.setDefaultClient) then return end
          n = n + 1
          if n == at then hit = true debug.sethook() error(STOP, 0) end
        end, "", 1)
        local ok, err = pcall(pass)
        debug.sethook()
        onlyTheStop(ok, err)
      end
    end
    if not hit then break end
    count = count + 1
    run(20)
    local queue = runtime.getState().queue
    if not queue.linkFor or runtime.pageGivenUp() or queue.linkFor({ client = queue.defaultClient }) ~= runtime.getState().link then wrong = wrong + 1 end
  end
  check(count > 2, "left behind: the close hook's binding was stopped", count)
  check(wrong == 0, "left behind: the page that opens keeps its own link", wrong)
end

-- A page held over another board's visit: what the session holds by then can be that one's.
do
  openPage("setup_mixer_trims_page")
  w.mute[MIXER] = true
  save()
  run(5)
  lose(60)
  back("B")
  run(300)
  lose(60)
  back("A")
  run(300)
  Pipeline().dismiss()
  run(10)
  local from = w.cycle
  check(samePage(), "left behind: that page is still the one that is up (control)")
  save()
  run(120)
  check(got("A", from, PAGE_WRITES) == "", "left behind: a page held while another board was there saves nothing on its own either",
    got("A", from, PAGE_WRITES))
end

-- Its Save is refused before the page runs it: Battery would change what the session holds for the board that is
-- there now, and a battery choice is worked out from that.
do
  openPage("setup_power_battery_page")
  local onSave, calls = w.page.onSave, 0
  w.page.onSave = function(...) calls = calls + 1 return onSave(...) end
  w.mute = { [33] = true }
  save()
  run(5)
  check(calls == 1, "left behind: Battery's own Save runs on its board (control)", calls)
  lose(60)
  back("B")
  run(400)
  Pipeline().dismiss()
  run(10)
  check(pageOpen(), "left behind: Battery is held open over the change (control)")
  save()
  run(20)
  check(calls == 1, "left behind: with another board there its Save is not run", calls)
end

-- The same where the other flight controller does not say who it is: nothing the page queues would reach it.
do
  openPage("setup_power_battery_page")
  local onSave, calls = w.page.onSave, 0
  w.page.onSave = function(...) calls = calls + 1 return onSave(...) end
  lose(15)
  back("B")
  w.mute = { [UID] = true }
  run(150)
  check(samePage() and Msp().getState().link.id == nil, "left behind: Battery stands while a board without an id is there (control)")
  save()
  run(20)
  check(calls == 0, "left behind: its Save is not run for that one either", calls)
end

-- These hold the radio's own settings: another flight controller does not stop their Save.
for menuId, ready in pairs({ alerts_setup_step_01_page = true, tools_flight_log_page = true, setup_mixer_trims_page = false }) do
  openPage(menuId)
  local page = w.page
  check(hidden("checkPageSaveReady")(page) == true, "left behind: " .. menuId .. " can be saved on its board (control)")
  lose(15)
  back("B")
  run(200)
  check(pageOpen() and Msp().pageGivenUp() == true, "left behind: " .. menuId .. " stands while another board is there (control)")
  check(hidden("checkPageSaveReady")(page) == ready, "left behind: its Save is " .. (ready and "not " or "") .. "refused, " .. menuId)
end
-- Its menu is only there for a developer, so only its word is asked.
check(_G.rfsuite.require("app/pages/developer/developer_settings/page.lua").savesForRadio == true, "left behind: nor that of the developer settings")

-- ---------------------------------------------------------------------------------------------
-- Cache: between the loss and its cleanup nothing is answered from what the flight controller said before
-- ---------------------------------------------------------------------------------------------

for _, board in ipairs({ "A", "B" }) do
  local READ, LONG = 36, 33
  newWorld()
  local runtime, queue = Msp(), Msp().getState().queue
  local function ask(note)
    queue:add({ client = note.client, command = READ, processReply = function(_, buf) note.reply = table.concat(buf, ",") end,
      errorHandler = function(_, reason) note.reason = reason end })
  end
  local first, again, page = { client = "x" }, { client = "x" }, {}
  ask(first)
  run(20)
  local changed = {}
  for i, b in ipairs(FC.replies[READ]) do changed[i] = b end
  changed[1] = (changed[1] + 1) % 256
  FC.replies[READ] = changed
  ask(again)
  run(20)
  check(first.reply ~= nil and again.reply == first.reply, "cache: a second read is answered from it (control)", again.reply)
  -- The link goes between the tick and the pump of one pass, and a page is opened in that pass.
  w.mute = { [LONG] = true }
  queue:add({ client = "x", command = LONG })
  run(2)
  w.linkDown = true
  w.forget()
  runtime.pump()
  local state = runtime.getState()
  check(state.link.up == false and not state.link.cleaned and state.lastConnected == true, "cache: the loss is seen and not cleaned up (control)")
  runtime.setDefaultClient("opened_then", true)
  ask(page)
  run(15)
  back(board)
  run(300)
  if board == "A" then
    check(page.reply == table.concat(changed, ","), "cache: the page opened then shows what the flight controller has now", page.reply)
  else
    check(page.reply == nil and page.reason == "withheld" and runtime.pageGivenUp() == true,
      "cache: on another one it gets nothing, and its Save is refused", tostring(page.reply) .. " " .. tostring(page.reason))
  end
end

-- ---------------------------------------------------------------------------------------------
-- Signature and armed
-- ---------------------------------------------------------------------------------------------

do
  local count, wrong = 0, 0
  for at = 1, 400, 3 do
    newWorld()
    local state, session = Msp().getState(), _G.rfsuite.session
    local publish = find(Msp().tick, "publish")
    local idA, signatureA = state.values.mcuId, session.signature
    state.values.mcuId = "2c0022000951333434383531"
    if not stopped(at, inRuntime, publish) then break end
    count = count + 1
    if at % 2 == 0 then
      publish()
      if session.signature == signatureA then wrong = wrong + 1 end
    else
      state.values.mcuId = nil
      publish()
      state.values.mcuId = idA
      publish()
      if session.signature ~= signatureA then wrong = wrong + 1 end
    end
  end
  check(count > 20, "signature: publish was stopped at its instructions", count)
  check(wrong == 0, "signature: none stands for another board after a stop", wrong)

  newWorld()
  local queue = Msp().getState().queue
  local function again() queue:add({ client = "x", command = 33, isWrite = true, payload = { 1 }, errorHandler = again }) end
  w.mute = { [33] = true }
  again()
  run(2)
  w.mute, w.armed = {}, true
  -- From the pass that sees the model armed, that one included.
  check(run(30, function() return Msp().getState().lastArmed == true end), "armed: the model is seen armed (control)")
  local from = w.cycle - 1
  run(80)
  check(Msp().getState().lastArmed == true and got("A", from, { [33] = true }) == "", "armed: what a handler queues again stays here")
end

-- In flight, with the link up all the time: a pass stopped while it looks at the signal costs nothing.
do
  newWorld()
  w.armed = true
  run(30)
  local state, id = Msp().getState(), _G.rfsuite.session.mcu_id
  check(state.lastArmed == true and id ~= nil, "armed: in flight the board is known (control)")
  local count, lost = 0, 0
  local looks = { [find(Msp().tick, "isConnected")] = true }
  local look = find(Msp().tick, "lookAtLink")
  if look then looks[look] = true end
  for at = 1, 400 do
    -- Not every pass looks: a few are tried for each instruction.
    local hit = false
    for _ = 1, 12 do
      local n = 0
      debug.sethook(function()
        if hit or not looks[debug.getinfo(2, "f").func] then return end
        n = n + 1
        if n == at then hit = true debug.sethook() error(STOP, 0) end
      end, "", 1)
      local ok, err = pcall(pass)
      debug.sethook()
      onlyTheStop(ok, err)
      if hit then break end
    end
    if not hit then break end
    count = count + 1
    run(2)
    if _G.rfsuite.session.mcu_id ~= id or _G.rfsuite.session.modelPreferences == nil then lost = lost + 1 end
  end
  check(count > 8, "armed: the look at the signal was stopped", count)
  check(lost == 0, "armed: the board and the model's settings stay known", lost)
end

-- ---------------------------------------------------------------------------------------------
-- Published: what an answer changed reaches the session, also where the pass that took it was stopped
-- ---------------------------------------------------------------------------------------------

do
  newWorld()
  local runtime = Msp()
  local state, session = runtime.getState(), _G.rfsuite.session
  local queue, publish = state.queue, find(runtime.tick, "publish")
  -- The request tick() makes for `cmd`, taken instead of sent.
  local function asked(cmd)
    local message
    queue:clear()
    queue.add = function(self, m)
      if m.command == cmd then message = m end
      return self
    end
    Stubs.tick()
    runtime.tick()
    queue.add = nil
    return assert(message, "nothing asks for " .. cmd)
  end
  -- The answer's handler stopped at `at`, then one more turn of a queue that has work and gets no answer.
  local function answered(message, at)
    local hit = stopped(at, inRuntime, function() message.processReply(message, FC.replies[message.command]) end)
    w.mute = { [33] = true }
    queue:add({ client = "x", command = 33, isWrite = true, payload = { 1 } })
    Stubs.tick()
    runtime.tick()
    return hit
  end

  local count, wrong, taken = 0, 0, 0
  for at = 1, 2000 do
    state.values.mcuId, state.values.modelPreferences, state.values.modelPreferencesFile = nil, nil, nil
    publish()
    state.pendingUidRead = true
    local message = asked(UID)
    -- As a page under Power makes one for itself while the id is not known.
    local own = { battery = {} }
    session.modelPreferences = own
    local hit = answered(message, at)
    if session.mcu_id ~= state.values.mcuId then wrong = wrong + 1 end
    if session.mcu_id ~= nil and session.modelPreferences == own then taken = taken + 1 end
    if not hit then break end
    count = count + 1
  end
  check(count > 50 and session.mcu_id ~= nil, "published: the answer with the id was stopped at its instructions", count)
  check(wrong == 0, "published: the session has the id that was taken", wrong)
  check(taken == 0, "published: and no empty settings of a page beside it", taken)

  -- publish() itself stopped, where an id goes and where one comes: what stands beside an id is its own.
  local id, prefs = state.values.mcuId, state.values.modelPreferences
  assert(id and prefs, "no id or no settings to go on with")
  for _, way in ipairs({ "goes", "comes", "changes" }) do
    count, wrong = 0, 0
    for at = 1, 2000 do
      local old, oldPrefs = id, prefs
      if way == "comes" then old, oldPrefs = nil, nil end
      state.values.mcuId, state.values.modelPreferences = old, oldPrefs
      session.mcu_id = nil
      publish()
      if way == "comes" then session.modelPreferences = { battery = {} } end
      local new, newPrefs = id, prefs
      if way == "goes" then new, newPrefs = nil, nil elseif way == "changes" then new, newPrefs = "2c0022000951333434383531", {} end
      state.values.mcuId, state.values.modelPreferences = new, newPrefs
      local hit = stopped(at, inRuntime, publish)
      local function own()
        if session.mcu_id == nil then return true end
        return session.modelPreferences == (session.mcu_id == new and newPrefs or oldPrefs)
      end
      if not own() then wrong = wrong + 1 end
      publish()
      if not own() or session.mcu_id ~= new then wrong = wrong + 1 end
      if not hit then break end
      count = count + 1
    end
    check(count > 50 and wrong == 0, "published: an id that " .. way .. " never stands beside other settings", wrong .. " of " .. count)
  end
  state.values.mcuId, state.values.modelPreferences = id, prefs
  publish()

  count, wrong = 0, 0
  for at = 1, 2000 do
    state.versionReadCompleted, state.values.apiVersion = false, "0"
    publish()
    state.pendingVersionRead = true
    local hit = answered(asked(1), at)
    if session.fblConnected ~= runtime.isFblConnected() or session.apiVersion ~= state.values.apiVersion then wrong = wrong + 1 end
    if not hit then break end
    count = count + 1
  end
  check(count > 50 and session.fblConnected == true, "published: the answer with the version was stopped at its instructions", count)
  check(wrong == 0, "published: the session has the version that was taken", wrong)

  -- The link that comes up after a refused flight controller.
  count, wrong = 0, 0
  for at = 1, 2000 do
    queue:clear()
    state.lastConnected, state.unsupportedApi = false, true
    publish()
    Stubs.tick()
    local hit = stopped(at, inRuntime, runtime.tick)
    queue:add({ client = "x", command = 33, isWrite = true, payload = { 1 } })
    Stubs.tick()
    runtime.tick()
    if state.unsupportedApi or session.apiSupported ~= true then wrong = wrong + 1 end
    if not hit then break end
    count = count + 1
  end
  check(count > 50, "published: the tick the link came up in was stopped at its instructions", count)
  check(wrong == 0, "published: and the refusal of the one before is gone", wrong)
end

-- ---------------------------------------------------------------------------------------------
-- Stops: one pass stopped where the loss or the return is seen
-- ---------------------------------------------------------------------------------------------

-- A message that is dropped is either still queued after a stop, or its handler is told by the next turn. After the
-- stop the queue goes on, the dropping is made again, as after a lost link, the client is cleared, or each is cancelled.
do
  newWorld()
  local queue = Msp().getState().queue
  w.mute = { [33] = true }
  local count, lost, twice, sent = {}, 0, 0, 0
  local function drop() queue:dropUnless(function(m) return m.client ~= "old" end, "cleared") end
  for _, then_ in ipairs({ "goes on", "drops again", "clears", "cancels" }) do
    count[then_] = 0
    for at = 1, 2000 do
      queue:clear()
      local told, messages = { 0, 0 }, {}
      for i = 1, 2 do
        messages[i] = { client = "old", requestId = "r" .. i, command = 33, isWrite = true, payload = { 7 },
          errorHandler = function() told[i] = told[i] + 1 end }
        queue:add(messages[i])
      end
      -- The first is being sent.
      run(1)
      if queue.currentMessage == messages[1] then sent = sent + 1 end
      local hit = stopped(at, inQueue, drop)
      if not hit then break end
      count[then_] = count[then_] + 1
      local before = { told[1], told[2] }
      if then_ == "drops again" then drop() elseif then_ == "clears" then queue:clear("old")
      elseif then_ == "cancels" then queue:cancel("old", "r1") queue:cancel("old", "r2") end
      queue:processQueue()
      for i = 1, 2 do
        local left = queue.currentMessage == messages[i]
        for _, m in pairs(queue.queue.data) do left = left or m == messages[i] end
        if told[i] == 0 and not left then lost = lost + 1 end
        -- A stop right behind a handler calls it once more: better than a sender left waiting.
        if told[i] > (before[i] > 0 and 2 or 1) then twice = twice + 1 end
      end
    end
  end
  for then_, n in pairs(count) do check(n > 50, "stops: the dropping was stopped at its instructions, it " .. then_, n) end
  check(sent > 100, "stops: one of the messages was being sent (control)", sent)
  check(lost == 0, "stops: no one who queued a dropped message is left waiting", lost)
  check(twice == 0, "stops: and no one is told twice for a stop before the telling", twice)

  -- A stop inside a handler: it is raised on, and the next turn tells that one again and then the rest, in order.
  queue:clear()
  local order, once = {}, true
  for i = 1, 2 do
    queue:add({ client = "old", command = 33, isWrite = true, payload = { 7 }, errorHandler = function()
      order[#order + 1] = i
      if once then once = false error(STOP, 0) end
    end })
  end
  run(1)
  local ok = pcall(drop)
  check(not ok and table.concat(order, " ") == "1", "stops: one inside a handler is raised on", table.concat(order, " "))
  queue:processQueue()
  check(table.concat(order, " ") == "1 1 2", "stops: and the next turn goes on with that handler", table.concat(order, " "))

  -- The same in a clear, which is not given up for it: the others are told at once and that one by the next turn.
  order, once = {}, true
  for i = 1, 2 do
    queue:add({ client = "old", command = 33, isWrite = true, payload = { 7 }, errorHandler = function(_, reason)
      order[#order + 1] = i .. reason
      if once then once = false error(STOP, 0) end
    end })
  end
  queue:clear("old")
  check(table.concat(order, " ") == "1cleared 2cleared", "stops: one inside a handler of a clear keeps no other from being told", table.concat(order, " "))
  queue:processQueue()
  queue:processQueue()
  check(table.concat(order, " ") == "1cleared 2cleared 1cleared", "stops: and that handler is called once more", table.concat(order, " "))

  -- One that never comes through does not hold the queue up, cleared or dropped.
  for _, way in ipairs({ "cleared", "dropped" }) do
    local calls, through, raised = 0, false, 0
    w.mute = { [33] = true }
    queue:add({ client = "old", command = 33, isWrite = true, payload = { 7 },
      errorHandler = function() calls = calls + 1 error(STOP, 0) end })
    if way == "cleared" then queue:clear("old") elseif not pcall(drop) then raised = 1 end
    if not pcall(queue.processQueue, queue) then raised = raised + 1 end
    queue:add({ client = "new", command = 33, isWrite = true, payload = { 9 }, processReply = function() through = true end })
    w.mute = {}
    run(40)
    check(calls == 2 and through and raised == (way == "cleared" and 0 or 1),
      "stops: one that is stopped every time is called twice and the queue goes on, " .. way, calls .. " " .. raised)
  end
end

for moment, step in pairs({ loss = 37, ["return"] = 89 }) do
  local count, wrong, stale, unknown, dead = 0, 0, 0, 0, 0
  for at = 1, 20000, step do
    newWorld()
    local queue = Msp().getState().queue
    local idA = _G.rfsuite.session.mcu_id
    w.mute = { [33] = true }
    queue:add({ client = "old", command = 33, isWrite = true, payload = { 7 } })
    queue:add({ client = "old", command = 33, isWrite = true, payload = { 7 } })
    run(3)
    w.mute, w.linkDown = {}, true
    w.forget()
    local hit, seen = false, 0
    -- The instructions of three passes in a row are counted through; the one that is hit is the only one.
    local function three()
      for _ = 1, 3 do
        if hit then pass() else
          local before = seen
          hit = stopped(at - before, function(source)
            if inMsp(source) then seen = seen + 1 return true end
            return false
          end, pass)
        end
      end
    end
    if moment == "loss" then three() run(7) else run(10) end
    if _G.rfsuite.session.mcu_id ~= nil then stale = stale + 1 end
    w.board, w.linkDown = "B", false
    if moment == "return" then three() end
    if not hit then break end
    count = count + 1
    run(100)
    local id = _G.rfsuite.session.mcu_id
    if id == nil or id == idA then unknown = unknown + 1 end
    if got("B", 0, { [33] = true }) ~= "" then wrong = wrong + 1 end
    local from = w.cycle
    queue:add({ client = "new", command = 33, isWrite = true, payload = { 9 } })
    run(40)
    if got("B", from, { [33] = true }) ~= "33" or bytes("B", from, 33) ~= "9" then dead = dead + 1 end
  end
  check(count > 8, "stops: the " .. moment .. " was stopped at its instructions", count)
  check(wrong == 0, "stops: at the " .. moment .. " none lets a write of A reach B", wrong)
  check(stale == 0, "stops: at the " .. moment .. " none leaves the id of A in the session", stale)
  check(unknown == 0 and dead == 0, "stops: after one at the " .. moment .. " B is identified and written to", unknown .. " " .. dead)
end

Stubs.releaseCard()
print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
