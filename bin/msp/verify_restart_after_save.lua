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
local function sync(task, force)
  task.start(task.MODE_ELRS_TO_ROTORFLIGHT, nil, force)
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
-- Armed between the store and the restart: it is not sent, not behind the disarm either.
do
  local task = readyElrs(false)
  local from = w.cycle
  sync(task)
  run(600, function() return got("A", from, { [EEPROM] = true }) == "250" end)
  w.armed = true
  run(40)
  w.armed = false
  run(200)
  check(got("A", from, { [REBOOT] = true }) == "", "ELRS -> RF, armed behind the store: no restart", got("A", from, SENT))
end
-- Refused where the page stays: its row says that the restart is owed.
do
  local task, state = readyElrs(false)
  local from = w.cycle
  local real = Pipeline().restartAfterStored
  Pipeline().restartAfterStored = function() return false, "armed" end
  sync(task)
  settled(task)
  run(60)
  Pipeline().restartAfterStored = real
  check(got("A", from, SENT) == "74 250", "ELRS -> RF, restart refused: stored alone", got("A", from, SENT))
  local text = ""
  for _, row in ipairs(state.rows or {}) do text = text .. tostring(row.value) .. "|" end
  check(string.find(text, "restart_owed", 1, true) ~= nil or string.find(text, "restart needed", 1, true) ~= nil,
    "ELRS -> RF, restart refused: the page says that it is owed", text)
end
-- Left as soon as the write is stored, before the page has been woken again.
do
  local task = readyElrs(false)
  local from = w.cycle
  w.page.wakeup = function() end
  sync(task)
  run(600, function() return got("A", from, { [EEPROM] = true }) == "250" and not (_G.rfsuite.tasks.savePipeline or {}).run end)
  w.page.closePage()
  run(200, function() return got("A", from, { [REBOOT] = true }) ~= "" end)
  check(got("A", from, SENT) == "74 250 68", "ELRS -> RF, left behind the store: the restart goes out", got("A", from, SENT))
end
-- A pass that the instruction limit stops anywhere between the store and the restart: one restart, never none and never two.
do
  local bad, first, stops = 0, nil, 0
  for stopAt = 20, 1200, 23 do
    local task = readyElrs(false)
    local from = w.cycle
    sync(task)
    local wakeup, armedStop = w.page.wakeup, true
    w.page.wakeup = function(...)
      if armedStop and got("A", from, { [EEPROM] = true }) == "250" then
        armedStop = false
        local n = 0
        debug.sethook(function() n = n + 1 if n == stopAt then debug.sethook() stops = stops + 1 error("CPU limit", 0) end end, "", 1)
        local ok, err = pcall(wakeup, ...)
        debug.sethook()
        if not ok then error(err, 0) end
        return
      end
      return wakeup(...)
    end
    settled(task, function() return got("A", from, { [REBOOT] = true }) ~= "" end)
    run(40)
    if got("A", from, { [REBOOT] = true }) ~= "68" then bad = bad + 1 first = first or (stopAt .. ": " .. got("A", from, SENT)) end
  end
  check(stops > 5 and bad == 0, "ELRS -> RF, a pass stopped behind the store: one restart at each of " .. stops .. " stops", first)
end
finish()
