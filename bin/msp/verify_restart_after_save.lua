-- A save whose value the flight controller takes over only as it starts is followed by a restart, and one that changed nothing of
-- the kind is not: the rate of a PWM servo, the Blackbox device, rate and debug values, and what the ELRS sync writes. On the real
-- dashboard with the real pages, the pipeline and the queue, with a scripted board. Offline, from the repository root:
--   lua5.3 bin/msp/verify_restart_after_save.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("restart after a save")

local SENT = { [212] = true, [81] = true, [60] = true, [74] = true, [EEPROM] = true, [REBOOT] = true }
local SERVO, BUS = "setup_servos_pwm_page", "setup_servos_bus_page"
local BLACKBOX, ELRS = "setup_controls_blackbox_configuration_page", "diagnostics_elrs_link_page"

-- The page, read; `replies` changes what the board holds.
local function open(id, replies)
  newWorld(nil, replies)
  reopenPage(id, true)
  run(60)
  return find(w.page.onSave, "ui")
end

local function saved(ui, change)
  local from = w.cycle
  if change then change(ui) end
  ui.dirty = true
  w.confirm = nil
  save()
  local asked = w.confirm
  if asked then asked.confirm() end
  local result = outcome()
  return got("A", from, SENT), result, asked
end

local function case(label, id, change, want, replies)
  local sent, result = saved(open(id, replies), change)
  check(sent == want and result ~= nil and result.saved == true, label .. ": " .. want, sent)
end

-- Servos. The rate goes into the timers in servoInit(); everything else of a servo is live.
case("PWM servo, rate", SERVO, function(ui) ui.config.rate = ui.config.rate + 100 end, "212 250 68")
case("PWM servo, speed alone", SERVO, function(ui) ui.config.speed = ui.config.speed + 5 end, "212 250")
case("PWM servo, centre alone", SERVO, function(ui) ui.config.mid = ui.config.mid + 5 end, "212 250")
case("PWM servo, nothing changed", SERVO, nil, "212 250")
case("bus servo, centre", BUS, function(ui) ui.config.mid = ui.config.mid + 5 end, "212 250")

-- The question before it names the servos and is asked whatever the preference says; a save without a restart keeps the generic one.
do
  local ui = open(SERVO)
  check(type(w.page.getSaveConfirm) == "function" and w.page.getSaveConfirm({}) == nil, "servo question: none while the rate stands")
  ui.config.rate = ui.config.rate + 100
  local asked = w.page.getSaveConfirm and w.page.getSaveConfirm({})
  check(asked and asked.always == true and string.find(tostring(asked.message), "ervo", 1, true) ~= nil,
    "servo question: asked for a changed rate, naming the servos", asked and asked.message)
  local _, _, put = saved(ui)
  check(put ~= nil, "servo question: the host asks it with the preference off")
  open(BUS)
  check(w.page.getSaveConfirm == nil or w.page.getSaveConfirm({}) == nil, "servo question: none on the bus page")
end

-- Blackbox. blackboxInit() takes the device and the rate, the start of the firmware the debug values.
local function box(key, value) return function(ui) ui.cfg[key] = value end end
local function off(replies)
  local r = { table.unpack(replies[80]) }
  r[2] = 0
  replies[80] = r
end
case("Blackbox, switched on", BLACKBOX, box("device", 1), "81 60 250 68", off)
case("Blackbox, another device", BLACKBOX, box("device", 2), "81 60 250 68")
case("Blackbox, rate", BLACKBOX, box("denom", 4), "81 60 250 68")
case("Blackbox, debug mode", BLACKBOX, function(ui) ui.debug.debug_mode = ui.debug.debug_mode + 1 end, "81 60 250 68")
case("Blackbox, debug selection", BLACKBOX, function(ui) ui.debug.debug_axis = ui.debug.debug_axis + 1 end, "81 60 250 68")
case("Blackbox, mode alone", BLACKBOX, function(ui) ui.cfg.mode = ui.cfg.mode == 1 and 2 or 1 end, "81 60 250")
case("Blackbox, grace period alone", BLACKBOX, function(ui) ui.cfg.gracePeriod = ui.cfg.gracePeriod + 1 end, "81 60 250")

-- The write went out and the EEPROM commit got no answer: what the page has read by then is what the board runs, so the next Save
-- finds no difference and restarts all the same.
for _, page in ipairs({ { SERVO, function(ui) ui.config.rate = ui.config.rate + 100 end, "212 250 68" },
  { BLACKBOX, box("denom", 4), "81 60 250 68" } }) do
  local ui = open(page[1])
  w.mute[EEPROM] = true
  local _, result = saved(ui, page[2])
  check(result and result.saved ~= true, page[1] .. ": the commit was lost (control)", result and result.status)
  w.mute[EEPROM] = nil
  hidden("onReload")(true)
  run(400, function() return w.page.canSave() == true end)
  local sent = saved(find(w.page.onSave, "ui"))
  check(sent == page[3], page[1] .. ": saved behind a lost commit, with the restart", sent)
end

-- What is owed there is a restart, so it ends with the restart: BUS Output stores with the same command and asks for none. Behind the
-- restart nothing is owed any more, whether it was seen (the clock is not set then) or could not be confirmed.
local CLOCK = 187
local function another(id)
  Pipeline().dismiss()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  w.full = false
  assert(run(100, function() return w.widget._toolHost == nil end), "the tool did not close")
  reopenPage(id, true)
  run(60)
  return find(w.page.onSave, "ui")
end
-- The flight controller takes the EEPROM write, and its answer is lost.
local pushFrame = Stubs.pushFrame
local function answers(on)
  Stubs.pushFrame = on and pushFrame or function(kind, frame)
    if kind == 0x7B and w.log[#w.log].cmd == EEPROM then return end
    return pushFrame(kind, frame)
  end
end
local function loseRate()
  answers(false)
  local sent, result = saved(find(w.page.onSave, "ui"), function(ui) ui.config.rate = ui.config.rate + 100 end)
  answers(true)
  check(string.sub(sent, 1, 7) == "212 250" and result and result.saved ~= true, "servo rate: the answer to the commit was lost (control)", sent)
end
for _, seen in ipairs({ true, false }) do
  local name = "servo rate behind a lost commit, the restart " .. (seen and "seen" or "not confirmed")
  open(SERVO)
  local reply, set = FC.dynamicReply, true
  FC.dynamicReply = function(cmd, data)
    local answer = reply(cmd, data)
    if cmd == REBOOT then set = not seen elseif cmd == 246 then set = true elseif cmd == CLOCK then return { 0, set and 1 or 0 } end
    return answer
  end
  loseRate()
  local sent, result = saved(another(BUS), function(ui) ui.config.mid = ui.config.mid + 5 end)
  check(sent == "212 250" and result and result.saved, name .. ": a bus servo is stored in between, without one (control)", sent)
  sent, result = saved(another(SERVO))
  check(sent == "212 250 68", name .. ": the next save on PWM Output restarts all the same", sent)
  check(result and (result.rebootProven == true) == seen, name .. " (control)", result and result.rebootProven)
  sent = saved(another(SERVO))
  check(sent == "212 250", name .. ": and the one behind it does not", sent)
end
-- Stored, and the restart did not go out, as the question in front of it was not answered: still owed.
do
  open(SERVO)
  loseRate()
  another(SERVO)
  w.mute[CLOCK] = true
  local sent, result = saved(find(w.page.onSave, "ui"))
  w.mute[CLOCK] = nil
  check(sent == "212 250" and result and result.saved, "servo rate: stored behind a lost commit, and no restart sent (control)", sent)
  sent = saved(another(SERVO))
  check(sent == "212 250 68", "servo rate: the save behind that one restarts", sent)
end
-- The same where the pass is stopped between that question's answer and the restart's command, and the link goes: the question had
-- gone out, the restart had not.
do
  open(SERVO)
  loseRate()
  local ui = another(SERVO)
  local shared, from, stopped = _G.rfsuite.tasks.savePipeline, w.cycle, false
  ui.dirty, w.confirm = true, nil
  save()
  if w.confirm then w.confirm.confirm() end
  debug.sethook(function()
    local now = shared.run
    if now and now.phase == "reboot" and now.waitsFor and now.waitsFor.command == CLOCK then
      debug.sethook()
      stopped, w.linkDown = true, true
      error("CPU limit", 0)
    end
  end, "l")
  for _ = 1, 600 do
    pcall(run, 1)
    if stopped and shared.run == nil then break end
  end
  debug.sethook()
  local sent = got("A", from, SENT)
  check(stopped and sent == "212 250", "servo rate: stopped in front of the restart's command (control)", sent)
  back("A")
  assert(run(1500, function() return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil and w.queue:isProcessed() end), "the link did not come back")
  sent = saved(another(SERVO))
  check(sent == "212 250 68", "servo rate: stopped in front of the restart's command, the next save restarts", sent)
end
-- Owed for a flight controller, and the one on the link does not say who it is: restarted once, not at each save.
do
  newWorld(true)
  reopenPage(SERVO, true)
  run(60)
  _G.rfsuite.tasks.savePipeline.restartOwed = { another = { [212] = true } }
  local sent = saved(find(w.page.onSave, "ui"))
  check(sent == "212 250 68", "servo rate: owed, the flight controller without an id restarts", sent)
  sent = saved(another(SERVO))
  check(sent == "212 250", "servo rate: owed, the flight controller without an id restarts once", sent)
end

-- The ELRS sync. initCrsfTelemetry() takes the mode, the rate and the ratio.
local function readyElrs(matching)
  newWorld(nil, function(replies)
    if not matching then return end
    local raw = { table.unpack(replies[73]) }
    raw[8], raw[9], raw[10], raw[11], raw[12] = 1, 244, 1, 4, 0
    replies[73] = raw
  end)
  reopenPage(ELRS, false)
  local state = assert(find(w.page.build, "state"))
  assert(run(400, function() return state.answered and w.queue:isProcessed() end), "the telemetry record was not read")
  return assert(find(w.page.build, "ElrsTask")), state
end
local function sync(task, force, read)
  task.start(task.MODE_ELRS_TO_ROTORFLIGHT, read, force)
  local finalize = assert(find(task.wakeup, "finalize"))
  for i = 1, 100 do
    local name = debug.getupvalue(finalize, i)
    if not name then break end
    if name == "moduleRateLabel" then debug.setupvalue(finalize, i, "500Hz") end
    if name == "moduleRatioLabel" then debug.setupvalue(finalize, i, "1:4") end
  end
  finalize()
end
local function settled(task, cond)
  run(900, function() return not task.isRunning() and w.queue:isProcessed() and not (_G.rfsuite.tasks.savePipeline or {}).run
    and (cond == nil or cond()) end)
end
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  settled(task, function() return got("A", from, SENT) == "74 250 68" end)
  local result = (Pipeline().getProgress() or {}).result
  check(got("A", from, SENT) == "74 250 68", "ELRS -> RF, values changed: 74 250 68", got("A", from, SENT))
  check(result and result.restart == true, "ELRS -> RF: the notice is the one of a restart", result and result.status)
end
do
  local task = readyElrs(true)
  local from = w.cycle
  sync(task)
  settled(task)
  run(60)
  check(got("A", from, SENT) == "", "ELRS -> RF, values the same: nothing is sent", got("A", from, SENT))
end
do
  local task = readyElrs(false)
  w.mute[EEPROM] = true
  local from = w.cycle
  sync(task)
  settled(task)
  run(60)
  check(got("A", from, { [REBOOT] = true }) == "", "ELRS -> RF, not stored: no restart", got("A", from, SENT))
end
-- The answer to the commit is lost, or still on its way as the tool is closed out of the dashboard. The flight controller runs the
-- module's values by then, so the next sync finds both sides the same: it stores and restarts, and the one behind it does nothing.
for _, closed in ipairs({ false, true }) do
  local name = "ELRS -> RF behind " .. (closed and "a tool closed on the commit" or "a lost commit")
  local task = readyElrs(false)
  local reply, record = FC.dynamicReply, nil
  FC.dynamicReply = function(cmd, data)
    local answer = reply(cmd, data)
    if cmd == 74 then record = { table.unpack(data) } end
    return cmd == 73 and record or answer
  end
  local function again()
    Pipeline().dismiss()
    w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
    local ticket = {}
    assert(find(w.page.build, "requestTelemetryConfig"))(true, ticket)
    assert(run(400, function() return ticket.done end), "the telemetry record was not read again")
    local from = w.cycle
    sync(task, nil, ticket)
    settled(task)
    run(120)
    return got("A", from, SENT)
  end
  answers(false)
  local from = w.cycle
  local function committed() return string.sub(got("A", from, SENT), 1, 6) == "74 250" end
  sync(task)
  if closed then
    assert(run(600, committed), "no commit")
    w.full = false
    assert(run(200, function() return w.widget._toolHost == nil and not _G.rfsuite.tasks.savePipeline.run end), "the tool did not close")
    reopenPage(ELRS, false)
    local state = assert(find(w.page.build, "state"))
    assert(run(400, function() return state.answered and w.queue:isProcessed() end), "the telemetry record was not read")
    task = assert(find(w.page.build, "ElrsTask"))
  else
    settled(task)
    run(60)
  end
  answers(true)
  local sent = got("A", from, SENT)
  check(record ~= nil and committed() and not string.find(sent, "68", 1, true), name .. ": written, no restart (control)", sent)
  sent = again()
  check(sent == "250 68", name .. ": the next sync stores and restarts", sent)
  sent = again()
  check(sent == "", name .. ": the one behind it has nothing to do", sent)
end
-- What the pilot reads where the restart is not sent: the notice of a save whose restart was not seen.
local function toldUnseen()
  local result = (Pipeline().getProgress() or {}).result
  return result ~= nil and result.saved == true and result.reboot == true and result.rebootProven == nil
end
-- Stops the pipeline's own pass at the store, before it can start the restart.
local function holdOwed(fn)
  local shared = _G.rfsuite.tasks.savePipeline
  assert(run(600, function() return shared.owedRestart ~= nil end), "the restart was never owed")
  fn(shared.owedRestart)
end
-- Refused for good: told.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  holdOwed(function(owed) owed.result.mcuId = "another" end)
  run(60)
  check(got("A", from, SENT) == "74 250" and toldUnseen(), "ELRS -> RF, another flight controller: no restart, and told", got("A", from, SENT))
end
-- Armed and disarmed since the store: not sent behind the disarm.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  holdOwed(function(owed) owed.armed = (owed.armed or 0) - 2 end)
  run(200)
  check(got("A", from, SENT) == "74 250" and toldUnseen(), "ELRS -> RF, armed in between: no restart behind the disarm, and told", got("A", from, SENT))
end
-- The same where the pass is stopped as the stored write ends, and the model is armed and disarmed before the pipeline gets on with it:
-- the arming counts from the start of the save. Without one the restart goes out.
for _, armed in ipairs({ true, false }) do
  local name = "ELRS -> RF, stopped as the write ends, " .. (armed and "armed and disarmed" or "not armed") .. " before it goes on"
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  local shared, pipeline, Armed = _G.rfsuite.tasks.savePipeline, Pipeline(), _G.rfsuite.require("lib/armed.lua")
  assert(run(600, function() return shared.run ~= nil and shared.run.phase == "commit" and shared.run.waitsFor ~= nil end), "no commit")
  local desc, wakeup, stopped = shared.run.desc, pipeline.wakeup, false
  local onDone = desc.onDone
  desc.onDone = function(...)
    if stopped then return onDone(...) end
    stopped = true
    error("CPU limit", 0)
  end
  pipeline.wakeup = function() end
  assert(run(200, function() return stopped end), "the write did not end")
  local count, held = Armed.changeCount(), shared.run
  if armed then
    w.armed = true
    run(15, function() return Armed.changeCount() > count end)
    w.armed = false
    run(15, function() return Armed.changeCount() > count + 1 end)
  else run(10) end
  local since = held and _G.getTime() / 100 - held.savedAt
  check(held and shared.run == held and shared.owedRestart == nil and since < 4 and Armed.changeCount() == count + (armed and 2 or 0),
    name .. " (control)", tostring(since) .. " s, " .. Armed.changeCount() - count .. " changes")
  pipeline.wakeup = wakeup
  run(300, function() return got("A", from, { [REBOOT] = true }) ~= "" end)
  local sent = got("A", from, SENT)
  if armed then check(sent == "74 250" and toldUnseen(), name .. ": no restart behind the disarm, and told", sent)
  else check(sent == "74 250 68", name .. ": the restart goes out", sent) end
end
-- The same with the restart begun, and in front of its command: the runtime can be stopped between seeing the arm and emptying the queue.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  local shared, Armed, Sensors = _G.rfsuite.tasks.savePipeline, _G.rfsuite.require("lib/armed.lua"), _G.rfsuite.require("lib/sensors.lua")
  assert(run(600, function() return shared.run ~= nil and shared.run.restart == true end), "the restart did not begin")
  local count, getValue, phase = Armed.changeCount(), Sensors.getValue, shared.run.phase
  Sensors.getValue = function(name, ...) if name == "armflags" then return 1 end return getValue(name, ...) end
  Armed.isArmed()
  Sensors.getValue = getValue
  Armed.isArmed()
  check(phase == "preflight" and Armed.changeCount() == count + 2 and got("A", from, SENT) == "74 250",
    "ELRS -> RF, armed and disarmed with the restart begun (control)", phase .. ", " .. got("A", from, SENT))
  run(300)
  local result = (Pipeline().getProgress() or {}).result
  check(got("A", from, SENT) == "74 250" and result and result.restart == true and result.rebootProven ~= true,
    "ELRS -> RF, armed and disarmed with the restart begun: none goes out, and told", got("A", from, SENT))
end
-- Late, with the tool closed in between for example.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  holdOwed(function(owed) owed.at = owed.at - 60 end)
  run(200)
  check(got("A", from, SENT) == "74 250" and toldUnseen(), "ELRS -> RF, too late: no restart, and told", got("A", from, SENT))
end
-- The store is acknowledged, and the pass is stopped before the run settles: the time counts from the store.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  local shared = _G.rfsuite.tasks.savePipeline
  assert(run(600, function() return shared.run ~= nil and shared.run.phase == "commit" and shared.run.waitsFor ~= nil end), "no commit")
  local msg = shared.run.waitsFor
  local real = msg.processReply
  msg.processReply = function(...) msg.answeredAt = 0 return real(...) end
  holdOwed(function(owed) check(owed.at == 0, "ELRS -> RF: the time counts from the store, not from the settling", owed.at) end)
  run(60)
  check(got("A", from, SENT) == "74 250" and toldUnseen(), "ELRS -> RF, settled late: no restart, and told", got("A", from, SENT))
end
-- The commit's answer is in the queue and the pass is stopped before the pipeline takes it: the store is dated by the answer, both
-- where the queue gives the commit up much later and where the page is left right behind the stop.
for _, leave in ipairs({ false, true }) do
  local name = leave and "ELRS -> RF, answer in the queue, page left: " or "ELRS -> RF, answer in the queue, given up later: "
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  local shared = _G.rfsuite.tasks.savePipeline
  assert(run(600, function() return shared.run ~= nil and shared.run.phase == "commit" and shared.run.waitsFor ~= nil end), "no commit")
  local msg = shared.run.waitsFor
  shared.run.phaseStart.at = shared.run.phaseStart.at - (leave and 20 or 0)
  msg.processReply = function() w.mute[EEPROM] = true error("CPU limit", 0) end
  assert(run(200, function() return msg.buf ~= nil end), "no answer")
  if leave then w.page.closePage() end
  local owed, late = shared.owedRestart, nil
  if not leave then holdOwed(function(it) owed = it end) end
  late = owed and _G.getTime() / 100 - owed.at
  check(owed ~= nil and owed.at == msg.answeredAt, name .. "dated by the answer", late)
  run(300)
  if leave then
    check(string.find(got("A", from, SENT), "68", 1, true) ~= nil, name .. "the restart goes out", got("A", from, SENT))
  else
    check((late > 5) == (string.find(got("A", from, SENT), "68", 1, true) == nil), name .. "a restart only in time", late .. ": " .. got("A", from, SENT))
  end
end
-- Answered, stopped, and answered again on a later attempt: the first answer dates the store.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  local shared = _G.rfsuite.tasks.savePipeline
  assert(run(600, function() return shared.run ~= nil and shared.run.phase == "commit" and shared.run.waitsFor ~= nil end), "no commit")
  local msg = shared.run.waitsFor
  local real, first, again = msg.processReply, nil, nil
  msg.processReply = function(...)
    if first then again = true return real(...) end
    first = _G.getTime() / 100
    w.mute[EEPROM] = true
    error("CPU limit", 0)
  end
  assert(run(200, function() return first ~= nil end), "no answer")
  run(200, function() return _G.getTime() / 100 - first > 3 end)
  w.mute[EEPROM] = nil
  holdOwed(function(owed)
    check(again == true and math.abs(owed.at - first) < 0.2 and _G.getTime() / 100 - first > 3,
      "ELRS -> RF, answered twice: dated by the first answer", _G.getTime() / 100 - owed.at)
  end)
end
-- The page is left as soon as the write is stored.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  holdOwed(function() w.page.closePage() end)
  run(300, function() return got("A", from, { [REBOOT] = true }) ~= "" end)
  check(got("A", from, SENT) == "74 250 68", "ELRS -> RF, left behind the store: the restart goes out", got("A", from, SENT))
end
-- The pipeline's pass stopped at each of its instructions from the store on, once: one restart, never two; and where the stop
-- cut its beginning off, none, with the notice that it could not be confirmed.
do
  local bad, first, stops, none = 0, nil, 0, 0
  local stopAt, over = 1, false
  while not over do
    local task = readyElrs(false)
    local from = w.cycle
    sync(task)
    local shared, pipeline = _G.rfsuite.tasks.savePipeline, Pipeline()
    local real, done = pipeline.wakeup, false
    pipeline.wakeup = function(...)
      if done or shared.owedRestart == nil then return real(...) end
      done = true
      local n = 0
      debug.sethook(function() n = n + 1 if n == stopAt then debug.sethook() stops = stops + 1 error("CPU limit", 0) end end, "", 1)
      local ok, err = pcall(real, ...)
      debug.sethook()
      if ok then over = true elseif not string.find(tostring(err), "CPU limit", 1, true) then error(err, 0) end
    end
    settled(task, function() return got("A", from, { [REBOOT] = true }) ~= "" and shared.owedRestart == nil end)
    run(120)
    pipeline.wakeup = real
    local sent, result = got("A", from, { [REBOOT] = true }), (Pipeline().getProgress() or {}).result
    local told = result ~= nil and result.rebootProven ~= true and (result.restart == true or result.reboot == true)
    if sent == "" and told then none = none + 1
    elseif sent ~= "68" then bad = bad + 1 first = first or (stopAt .. ": " .. got("A", from, SENT)) end
    stopAt = stopAt + (stopAt < 60 and 1 or 7)
  end
  check(stops > 40 and bad == 0 and none < stops / 2,
    string.format("ELRS -> RF, the pass behind the store stopped at %d places: one restart, or told (%d)", stops, none), first)
end
-- The servo question that a stop keeps from coming up: nothing is written, and the next press asks.
do
  local ui = open(SERVO)
  ui.config.rate = ui.config.rate + 100
  ui.dirty = true
  local real, from = w.page.getSaveConfirm, w.cycle
  w.page.getSaveConfirm = function() error("CPU limit", 0) end
  w.confirm = nil
  save()
  run(60)
  local outcome = w.state.saveOutcome
  check(w.confirm == nil and got("A", from, SENT) == "" and outcome ~= nil and string.find(tostring(outcome.message), "confirm_required", 1, true) ~= nil,
    "servo question: stopped, nothing is saved without it, and told", got("A", from, SENT) .. " / " .. tostring(outcome and outcome.message))
  w.page.getSaveConfirm = real
  w.state.saveOutcome = nil
  local sent, result, asked = saved(ui)
  check(asked ~= nil and sent == "212 250 68" and result and result.saved, "servo question: the next press asks and saves", sent)
end
finish()
