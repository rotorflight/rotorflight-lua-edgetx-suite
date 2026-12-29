-- Helicopter Setup, the three tests that turn a motor by holding a value (ESC calibration, spin test, tail idle test). The flight
-- controller lets a motor go a second after the last value, for all motors at once (flight/motors.c). A value that arrives later starts
-- the motor again, and it is the pilot who starts a motor. So behind a pause of the tool, whatever made it, no value above zero may
-- arrive, the hold has ended and the page says so; and without a pause a slow link may not use the second up.
-- The real page in the hosted tool, on the real queue and transport. Offline, from the repository root:
--   lua5.3 bin/wizard/verify_motor_hold_pause.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("motor tests behind a pause")

local WRITE, MOTOR, STATUS, BLOCK = 195, 104, 101, 99
local MSP_REPLY, SECOND = 0x7B, 100
local L = "@i18n(app.modules.helicopter_setup.%s)@"
local FULL_SAID, TEST_SAID = string.format(L, "fullThrottleInterrupted"), string.format(L, "motorTestInterrupted")

local function api(name) return assert(loadfile(API_DIR .. "/" .. name .. ".lua"))() end

-- The reply with `field` at this value (a field of one byte, whatever place it has).
local function with(name, reply, field, value)
  local module = api(name)
  local out, was = { table.unpack(reply) }, module.parse(reply)[field]
  for i = 1, #out do
    local byte = out[i]
    out[i] = (byte + 1) % 256
    if module.parse(out)[field] == (was + 1) % 256 then
      out[i] = value
      assert(module.parse(out)[field] == value)
      return out
    end
    out[i] = byte
  end
  error("no byte of " .. name .. " carries " .. field)
end

-- The clock step of one pass, in ticks of 10 ms.
local tick = Stubs.tick
local function clockStep(ticks)
  for i = 1, 10 do
    local name, value = debug.getupvalue(tick, i)
    if name == "CLOCK_STEP_TICKS" then
      if ticks then debug.setupvalue(tick, i, ticks) end
      return value
    end
  end
  error("the clock has no step")
end

local ctl, fc, held, take

-- An answer is there once its time is up, never before the one asked for earlier; what came during a long pass, as the next begins.
Stubs.tick = function()
  tick()
  while held[1] and held[1].at <= getTime() do take(MSP_REPLY, table.remove(held, 1).data) end
end

-- The flight controller: it blocks arming when asked, keeps one deadline for all motors, and its output climbs by a quarter of the
-- range a second and falls at once (MOTOR_OVERRIDE_RATE, slewUpLimit). `arrived` takes every value: { at, motor, value, start }.
local board = {}
function board.new()
  fc = { value = {}, out = {}, deadline = 0, at = 0, arrived = {}, blocked = false }
  function board.settle()
    local now = getTime()
    local to = math.min(now, fc.deadline)
    for m, v in pairs(fc.value) do
      local top = (fc.out[m] or 0) + 2.5 * math.max(0, to - fc.at)
      fc.out[m] = v > top and top or v
    end
    if now > fc.deadline then fc.value, fc.out = {}, {} end
    fc.at = now
  end
  local answer = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = answer(cmd, data)
    if cmd == BLOCK then
      fc.blocked = data[1] == 1
    elseif cmd == STATUS then
      reply = { table.unpack(reply) }
      reply[20] = fc.blocked and (reply[20] | 1) or (reply[20] & 254)
      reply[22], reply[28] = 0, 2
      local seen = api("status").parse(reply)
      assert(((seen.arming_disable_flags & (1 << 16)) ~= 0) == fc.blocked and seen.reboot_required == 0 and seen.motor_count == 2)
    elseif cmd == WRITE then
      board.settle()
      local motor, value = data[1], data[2] + 256 * data[3]
      if value >= 0x8000 then value = value - 0x10000 end
      fc.arrived[#fc.arrived + 1] = { at = getTime(), motor = motor, value = value, start = value ~= 0 and (fc.value[motor] or 0) == 0 }
      fc.value[motor], fc.deadline = value, getTime() + SECOND
    elseif cmd == MOTOR then
      board.settle()
      reply = {}
      for i = 0, 7 do
        local o = math.floor(fc.out[i] or 0)
        o = o < 0 and 0x10000 + o - 1000 or 1000 + o
        reply[#reply + 1], reply[#reply + 2] = o % 256, o // 256
      end
    end
    return reply
  end
end

-- Passes of the tool.
local function go(n, stop)
  for _ = 1, n do
    run(1)
    if stop and stop() then return true end
  end
  return false
end

-- EdgeTX does not call the tool for so many ticks.
local function pause(ticks)
  local was = clockStep(ticks)
  Stubs.tick()
  clockStep(was)
end

local function stepUp()
  ctl.modelPreparationDone, ctl.modelPreparationCard, ctl.preparationDone, ctl.preparationCard = true, nil, true, nil
  ctl.cards, ctl.buildRequested = nil, true
  assert(go(300, function() return ctl.cards and #ctl.cards > 1 end), "the step is not up")
  go(60)
  assert(ctl:usable(), "the step cannot be used")
end

-- The setup on step `number`, with a PWM ESC and a tail motor. From here on:
--   w.late        the answers arrive this many ticks later, or as many as this function says
--   w.refused     the radio takes no frame
--   w.gone        it takes them and none arrives
--   w.onePerPass  it takes one in a pass
local function open(number)
  held = {}
  clockStep(10)
  newWorld(false, function(replies)
    replies[api("api_version").command] = { 0, 12, 10 }
    local motor, mixer = api("motor_config").command, api("mixer_config").command
    replies[motor] = with("motor_config", replies[motor], "motor_pwm_protocol", 0)
    replies[mixer] = with("mixer_config", with("mixer_config", replies[mixer], "tail_rotor_mode", 1), "tail_motor_idle", 100)
  end)
  local Prefs = _G.rfsuite.require("lib/preferences.lua")
  local load = Prefs.load
  Prefs.load = function(...)
    local prefs = load(...)
    prefs.general = prefs.general or {}
    prefs.general.preview_setup_wizard = true
    return prefs
  end
  board.new()
  take = Stubs.pushFrame
  Stubs.pushFrame = function(command, data)
    if command ~= MSP_REPLY or not w.late then return take(command, data) end
    local wait = type(w.late) == "function" and w.late() or w.late
    held[#held + 1] = { at = math.max(getTime() + wait, held[#held] and held[#held].at or 0), data = data }
  end
  local push = Stubs.onPush
  Stubs.onPush = function(frameType, p)
    if w.refused then return false end
    if w.gone then return true end
    if w.onePerPass and w.took == w.cycle then return false end
    w.took = w.cycle
    return push(frameType, p)
  end
  reopenPage(string.format("helicopter_setup_step_%02d_page", number), true, true)
  assert(go(3000, function()
    ctl = find(w.page.wakeup, "w")
    return ctl and (ctl.error or ctl.ready and ctl.cards)
  end), "the setup did not open")
  assert(not ctl.error, ctl.error)
  stepUp()
  assert(w.queue.common.getProtocolVersion() == 3, "a value goes out in one frame")
end
local function close() Stubs.pushFrame = take end

local MODES = {
  { name = "ESC calibration", step = 12, motor = 0, said = FULL_SAID, press = function()
    ctl.checks.escBlades = true
    ctl.cards[1].rows[2].press()
  end },
  { name = "spin test", step = 12, motor = 0, said = TEST_SAID, press = function()
    ctl.bladesOff, ctl.rangeSource, ctl.calibratedEsc, ctl.percent = true, "calibrated", true, 30
    ctl.cards[4].rows[3].press()
  end },
  { name = "tail idle test", step = 17, motor = 1, said = TEST_SAID, press = function()
    ctl.bladesOff = true
    ctl.cards[2].rows[3].press()
  end },
}

local pressedAt
local function press(mode)
  ctl.message, ctl.escStage = "none", nil
  pressedAt = #fc.arrived
  mode.press()
  assert(ctl.motorHold, mode.name .. " does not start: " .. tostring(ctl.message))
end
-- The motor off and everything as before the next press. An error is what a stop behind a long pause may show.
local function rest()
  w.late, w.refused, w.gone, w.onePerPass = nil, nil, nil, nil
  clockStep(10)
  if ctl.motorHold then ctl:stopMotor() end
  ctl.escStage = "idle"
  go(40)
  if ctl.error then
    ctl:retry()
    assert(go(3000, function() return ctl.ready and ctl.cards and not ctl.error end), "the setup is not read again")
    stepUp()
  end
  if ctl.card ~= 1 then ctl:navigate(ctl.step, 1) go(60) end
end
-- One press is one start. How often the motor was started since, and the widest distance of two values that kept it going.
local function since()
  local starts, widest, last = 0, 0, nil
  for i = pressedAt + 1, #fc.arrived do
    local e = fc.arrived[i]
    if e.value ~= 0 then
      if e.start then starts = starts + 1 elseif last then widest = math.max(widest, e.at - last) end
      last = e.at
    end
  end
  return starts, widest
end
-- An error may take the page behind a long pause; the ESC calibration says on that screen as well what to do about the ESC.
local function ended(mode)
  if ctl.motorHold then return false end
  if ctl.error then return mode.said ~= FULL_SAID or ctl.calibrationCut ~= nil and ctl:calibrationCut() == FULL_SAID end
  return ctl.message == mode.said
end

-- The answer times recorded on a radio with an ExpressLRS link: the means of 40 even parts of 1037 of them in order, in seconds.
local RADIO = { 0.04, 0.05, 0.06, 0.08, 0.09, 0.09, 0.09, 0.10, 0.10, 0.10, 0.10, 0.10, 0.10, 0.10, 0.10, 0.10, 0.11, 0.11, 0.11, 0.11,
  0.12, 0.13, 0.13, 0.14, 0.15, 0.15, 0.15, 0.15, 0.16, 0.17, 0.19, 0.20, 0.20, 0.23, 0.27, 0.30, 0.32, 0.35, 0.39, 0.73 }

-- 1. A pause of any length in any phase of the refresh, with quick and slow answers, and a radio that takes one frame in a pass.
for _, mode in ipairs(MODES) do
  open(mode.step)
  local calibration = mode == MODES[1]
  for _, lead in ipairs(calibration and { 100, 600 } or { 100 }) do
    for _, link in ipairs(calibration and { { 0 }, { 10 }, { 30 }, { 50, true } } or { { 10 }, { 30, true } }) do
      local late, one = link[1], link[2]
      local label = string.format("%s, %.0f s after the press, answers %.1f s late%s", mode.name, lead / 100, late / 100, one and ", one frame a pass" or "")
      local again, silent, kept, tries = 0, 0, 0, 0
      local first
      for _, length in ipairs({ 10, 20, 30, 50, 60, 70, 80, 90, 100, 120, 150, 200 }) do
        for phase = 0, 6 do
          press(mode)
          clockStep(5)
          w.late, w.onePerPass = late, one
          go(lead // 5 + phase)
          pause(length)
          go(40)
          local starts = since()
          tries = tries + 1
          if starts > 1 then again = again + 1 first = first or length / 100 end
          if length >= 120 and not ended(mode) then silent = silent + 1 end
          if length <= 20 and ctl.motorHold and starts == 1 then kept = kept + 1 end
          rest()
        end
      end
      check(again == 0, label .. ": the motor does not start by itself", again > 0 and string.format("%d of %d, from %.1f s on", again, tries, first) or nil)
      check(silent == 0, label .. ": behind more than a second the hold has ended and the page says so", silent)
      if late <= 10 then check(kept == 14, label .. ": a pause of up to 0.2 s changes nothing (control)", kept) end
    end
  end
  -- Before the first value: the press counts, not the value.
  local again = 0
  for phase = 0, 6 do
    clockStep(5)
    go(phase)
    press(mode)
    pause(150)
    go(40)
    if since() > 0 or not ended(mode) then again = again + 1 end
    rest()
  end
  check(again == 0, mode.name .. ": pressed, and then a pause: no start behind it, and the page says so", again)
  -- Ended, and pressed again: the motor runs, so the page no longer says that the test was interrupted.
  press(mode)
  clockStep(5)
  w.late = 10
  go(40)
  pause(150)
  go(40)
  local interrupted = ended(mode)
  pressedAt = #fc.arrived
  mode.press()
  go(20)
  check(interrupted and ctl.motorHold ~= nil and since() == 1 and ctl.message ~= mode.said, mode.name .. ": pressed again behind an interruption, the text is gone",
    ctl.message)
  rest()
  -- The radio takes no frame for a while.
  again = 0
  for length = 2, 40, 2 do
    press(mode)
    clockStep(5)
    w.late = 10
    go(40)
    w.refused = true
    go(length)
    w.refused = false
    go(60)
    if since() > 1 or length > 24 and not ended(mode) then again = again + 1 end
    rest()
  end
  check(again == 0, mode.name .. ": frames refused for up to 2 s: no start by itself", again)
  -- The pass is stopped by the instruction limit as the value is handed to the queue: the test goes on, or it ends with its message before
  -- a late STATUS puts an error in its place.
  again = 0
  for phase = 0, 6 do
    press(mode)
    clockStep(5)
    w.late = 10
    go(40 + phase)
    local add = w.queue.add
    w.queue.add = function(queue, message)
      if message.command ~= WRITE then return add(queue, message) end
      w.queue.add = nil
      error("CPU limit", 0)
    end
    go(35)
    local last = fc.arrived[#fc.arrived]
    if not (ended(mode) and not ctl.error) and (last.value == 0 or getTime() - last.at > SECOND) then again = again + 1 end
    rest()
  end
  check(again == 0, mode.name .. ": stopped as a value is handed over: the test goes on or says that it ended", again)
  -- They are taken and none arrives, for two seconds and more. (Shorter than that the page cannot tell it from late answers.)
  again = 0
  for length = 200, 320, 30 do
    press(mode)
    clockStep(5)
    w.late = 10
    go(60)
    w.gone = true
    go(length // 5)
    w.gone = false
    go(60)
    if since() > 1 or not ended(mode) then again = again + 1 end
    rest()
  end
  check(again == 0, mode.name .. ": requests lost for 2 s and more: no start by itself, and the page says so", again)
  close()
end

-- 2. Without a pause: every answer late, and those of a radio. A minute each.
for _, mode in ipairs(MODES) do
  open(mode.step)
  local long = mode == MODES[1] and 6000 or 1400 -- the other two end by themselves after 15 s
  for _, late in ipairs({ 0, 10, 20, 30, 40, 50, 70, 100 }) do
    press(mode)
    clockStep(5)
    w.late = late
    go(long // 5, function() return not ctl.motorHold end)
    local starts, widest = since()
    check(starts == 1 or starts == 0 and not ctl.motorHold, string.format("%s, answers %.1f s late: started once", mode.name, late / 100), starts)
    if late <= 30 then check(ctl.motorHold ~= nil, string.format("%s, answers %.1f s late: held to the end", mode.name, late / 100), widest / 100) end
    rest()
  end
  for place = 1, 12 do
    local nth, seed = 0, place * 7919
    press(mode)
    clockStep(5)
    w.late = function()
      seed = (seed * 1103515245 + 12345) % 2147483648
      nth = nth + 1
      return math.floor(RADIO[1 + (seed >> 16) % #RADIO] * 100)
    end
    go(long // 5, function() return not ctl.motorHold end)
    local starts, widest = since()
    check(starts == 1 and ctl.motorHold ~= nil, string.format("%s, answers of a radio, %d: started once and held", mode.name, place),
      string.format("%d starts, widest %.2f s, %s", starts, widest / 100, tostring(ctl.error or ctl.message)))
    rest()
  end
  close()
end

-- 3. On to the battery card, as a radio builds one: passes of 0.1 s and a longer one among them. Full throttle goes on.
open(12)
-- The page collects its memory behind a new card, which takes a radio long: not while the motor waits for its next value.
local collected, collect = 0, collectgarbage
collectgarbage = function(what, ...)
  if (what or "collect") == "collect" and string.find(debug.getinfo(2, "S").source, "helicopter_setup/page.lua", 1, true) then
    collected = collected + 1
    check(ctl.motorHold == nil, "the page collects its memory only when no motor test runs")
  end
  return collect(what, ...)
end
for _, long in ipairs({ 10, 35, 50 }) do
  local bad, tries = 0, 0
  for at = 1, 12 do
    for phase = 0, 6, 3 do
      press(MODES[1])
      clockStep(5)
      w.late = 10
      go(100 + phase)
      ctl:next()
      clockStep(10)
      go(at - 1)
      clockStep(long)
      go(1)
      clockStep(10)
      go(20)
      tries = tries + 1
      if since() ~= 1 or not ctl.motorHold or ctl.card ~= 2 then bad = bad + 1 end
      rest()
    end
  end
  check(bad == 0, string.format("On to the battery card, one pass of %.2f s: full throttle goes on", long / 100), bad .. " of " .. tries)
end

collectgarbage = collect
check(collected > 0, "the page collects its memory behind the test (control)", collected)

do
  local bad = 0
  for phase = 0, 13 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(100 + phase)
    ctl:next()
    clockStep(30)
    go(12)
    clockStep(5)
    go(20)
    if since() ~= 1 or not ctl.motorHold then bad = bad + 1 end
    rest()
  end
  check(bad == 0, "twelve passes of 0.30 s in the move to the battery card: full throttle goes on", bad)
end

-- Interrupted on the first or on the battery card, begun again and gone through to the end: the text stands until the new press, also
-- on the way back, and nowhere behind it.
for _, card in ipairs({ 1, 2 }) do
  press(MODES[1])
  clockStep(5)
  w.late = 10
  go(500)
  if card == 2 then ctl:next() go(40) end
  pause(150)
  go(40)
  local stands = ended(MODES[1]) and not ctl.error
  if card == 2 then ctl:back() go(40) stands = stands and ctl.message == FULL_SAID end
  MODES[1].press()
  local gone = ctl.message ~= FULL_SAID
  go(500)
  ctl:next()
  go(40)
  gone = gone and ctl.message ~= FULL_SAID and ctl.card == 2 and ctl.motorHold ~= nil and ctl.cards[2].rows[2].enabled()
  ctl.cards[2].rows[2].press()
  go(40)
  gone = gone and ctl.message ~= FULL_SAID and ctl.escStage == "low"
  ctl:next()
  go(40)
  gone = gone and ctl.message ~= FULL_SAID and ctl.card == 3
  local name = card == 1 and "first card" or "battery card"
  check(stands, "interrupted on the " .. name .. ": the text stands until the new press", ctl.message)
  check(gone, "interrupted on the " .. name .. " and begun again: no old text on the way to the last card", ctl.message)
  rest()
end

-- 4. The queue: at most one value waits, and the status of the flight controller goes on being read.
do
  local most, from, before = 0, nil, 0
  press(MODES[1])
  clockStep(5)
  w.late = 10
  go(40)
  from, before = getTime(), #w.requests
  go(400, function()
    local waiting = 0
    local q = w.queue.queue
    for i = q.first, q.last do if q.data[i] and q.data[i].command == WRITE then waiting = waiting + 1 end end
    most = math.max(most, waiting)
  end)
  local n = { [WRITE] = 0, [MOTOR] = 0, [STATUS] = 0 }
  for i = before + 1, #w.requests do local c = w.requests[i].cmd if n[c] then n[c] = n[c] + 1 end end
  local seconds = (getTime() - from) / SECOND
  check(most <= 1, "no more than one value waits in the queue", most)
  check(n[STATUS] >= seconds / 3 and n[MOTOR] >= seconds / 2, "status and output are still read")
  if arg and arg[1] == "--verbose" then
    print(string.format("     requests a second: %.1f values, %.1f outputs, %.1f status", n[WRITE] / seconds, n[MOTOR] / seconds,
      n[STATUS] / seconds))
  end
  rest()
end

-- 5. Behind a pass that took most of the second the value goes first, not a reading that waits.
do
  local bad = 0
  for phase = 0, 13 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(100 + phase)
    local before = #w.requests
    pause(55)
    go(6)
    local seen = w.requests[before + 1]
    if not seen or seen.cmd ~= WRITE then bad = bad + 1 end
    rest()
  end
  check(bad == 0, "behind a long pass the value goes out first", bad)
end

-- 6. The first value: not behind the page's readings, but behind the zeros of the stop before it.
do
  local latest, zeros, behind = 0, 0, 0
  for phase = 0, 13 do
    clockStep(5)
    w.late = 30
    go(20 + phase)
    press(MODES[1])
    local from = getTime()
    go(24)
    local first = fc.arrived[pressedAt + 1]
    latest = math.max(latest, first and first.at - from or math.huge)
    ctl:stopMotor()
    local before = #fc.arrived
    go(40)
    for i = before + 1, #fc.arrived do if fc.arrived[i].value ~= 0 then behind = behind + 1 end end
    press(MODES[1])
    go(30)
    ctl:stopMotor()
    go(phase % 5)
    press(MODES[1])
    go(40)
    local running = false
    for i = pressedAt + 1, #fc.arrived do
      local e = fc.arrived[i]
      if e.value ~= 0 then running = true elseif running then zeros = zeros + 1 end
    end
    rest()
  end
  check(latest <= 50, "the first value is out within half a second though answers are 0.3 s late", latest / 100)
  check(behind == 0, "no value comes behind a stop", behind)
  check(zeros == 0, "pressed again right behind a stop: no zero of the stop comes behind the new value", zeros)
end

-- Stopped at a high output and pressed again at once: a reading from before the press does not count as a fall.
do
  local bad = 0
  for phase = 0, 13 do
    press(MODES[1])
    clockStep(5)
    w.late = 20
    go(100 + phase)
    ctl:stopMotor()
    go(phase % 4)
    press(MODES[1])
    go(60)
    if not ctl.motorHold then bad = bad + 1 end
    rest()
  end
  check(bad == 0, "pressed again right behind a stop at full output: the test goes on", bad)
end

-- 7. A value lost on the way behind a pause cannot be told from a late answer, and the next one starts the motor. The output has
-- fallen then: the test ends at once, with its message, and the motor stands again.
do
  local unnoticed, highest, started = 0, 0, 0
  for phase = 0, 13 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(100 + phase)
    pause(60)
    w.gone = true
    go(1)
    w.gone = false
    local top, stands = 0, false
    go(50, function()
      if since() > 1 then
        board.settle()
        local out = fc.out[0] or 0
        top = math.max(top, out)
        stands = not ctl.motorHold and out == 0
        return stands
      end
    end)
    if since() > 1 then
      started = started + 1
      highest = math.max(highest, top)
      if not stands or not ended(MODES[1]) then unnoticed = unnoticed + 1 end
    end
    rest()
  end
  check(started > 0, "a value lost behind a pause starts the motor (control)", started)
  check(unnoticed == 0 and highest <= 400, "and the test ends at once, with its message", unnoticed .. " unnoticed, output " .. highest)
  -- The same in the first seconds, while the output climbs and has not been seen high yet: it has to climb for the time that passed.
  unnoticed, highest, started = 0, 0, 0
  for phase = 0, 13 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(8 + phase)
    w.gone = true
    go(22)
    w.gone = false
    local top, stands = 0, false
    go(60, function()
      if since() < 2 then return end
      board.settle()
      top = math.max(top, fc.out[0] or 0)
      stands = not ctl.motorHold and (fc.out[0] or 0) == 0
      return stands
    end)
    if since() > 1 then
      started = started + 1
      highest = math.max(highest, top)
      if not stands or not ended(MODES[1]) then unnoticed = unnoticed + 1 end
    end
    rest()
  end
  check(started > 0, "values lost during the climb start the motor (control)", started)
  check(unnoticed == 0 and highest <= 400, "and that is noticed too", unnoticed .. " unnoticed, output " .. highest)
  -- Turned down by the pilot the output falls as well.
  press(MODES[2])
  clockStep(5)
  w.late = 10
  go(60)
  ctl.percent = 10
  go(60)
  check(ctl.motorHold ~= nil and fc.value[0] == 100, "the spin test turned down goes on", ctl.message)
  ctl.percent = 40
  go(100)
  check(ctl.motorHold ~= nil and fc.value[0] == 400, "and turned up", ctl.message)
  rest()
  -- The other way round, as the tail motor test offers it.
  ctl.bladesOff, ctl.rangeSource, ctl.calibratedEsc, ctl.percent = true, "calibrated", true, 30
  clockStep(5)
  w.late = 10
  ctl:spin(0, -1)
  go(100)
  check(ctl.motorHold ~= nil and fc.value[0] == -300, "the reverse direction goes on", ctl.message)
  rest()
end

-- 8. The buffer an answer comes in is the transport's: the next answer may be in it before the page gets to this one.
do
  local add = w.queue.add
  w.queue.add = function(queue, message)
    local reply = message.processReply
    if message.client == "helicopter-setup" and reply then
      message.processReply = function(m, buf)
        reply(m, buf)
        for i = #buf, 1, -1 do buf[i] = nil end
      end
    end
    return add(queue, message)
  end
  press(MODES[1])
  clockStep(5)
  w.late = 10
  go(120)
  check(ctl.motorHold ~= nil and not ctl.error and ctl.data.motor and ctl.data.motor.motor_1 == 2000,
    "an answer is read whole though its buffer is used again", ctl.error or ctl.message)
  w.queue.add = nil
  rest()
end

-- 9. A STATUS of the running poll that is not answered. Without a motor test the page fails, as for any reading it relies on. Where a
-- test began while it was out, the test alone counts: the last STATUS stands, with its age, also when the test is over before the
-- question is given up.
for _, case in ipairs({ "no motor test", "a test that goes on", "a test cancelled at once" }) do
  local out, bad, said = 0, 0, nil
  for phase = 0, 7 do
    go(phase)
    ctl.pollIndex = 0
    assert(go(200, function()
      local p = ctl.bus.pending
      -- Its answer takes too long, also where it left in the pass in which it is seen.
      w.late = (ctl.pollIndex == 0 or ctl.pollIndex == 1) and ctl.bus:idle() and 100000 or w.late
      if p and p.job == ctl.pollJob and p.job.api == "status" and p.queued and not p.done then w.late = 100000 return true end
    end), "no STATUS is out")
    out = out + 1
    held = {}
    local before, at = ctl.data.status, ctl.statusAt
    if case ~= "no motor test" then
      press(MODES[1])
      go(1)
      w.late = nil
      if case == "a test cancelled at once" then ctl:stopMotor() ctl.escStage = "idle" end
      go(4)
      held = {}
      if ctl.error or ctl.data.status == nil or ctl.statusAt == nil or ctl.data.status == before and ctl.statusAt ~= at then bad = bad + 1 said = said or ctl.error or "status lost" end
      go(60)
      if ctl.error or (ctl.motorHold ~= nil) ~= (case == "a test that goes on") then bad = bad + 1 said = said or ctl.error or ctl.message end
    else
      go(260)
      if not ctl.error or not string.find(ctl.error, "^status:") then bad = bad + 1 said = said or "no failure" end
    end
    held = {}
    rest()
  end
  check(out == 8 and bad == 0, "a STATUS without an answer, " .. case, bad .. " of " .. out .. ", " .. tostring(said))
end

-- 10. The block against arming is what lets the page turn a motor, and STATUS shows it. No value above zero leaves once the last STATUS is
-- too old, whatever else is answered: neither a new one nor one that waits in the queue.
do
  local sent, runs, stands, before300 = 0, 0, 0, 0
  for phase = 0, 24 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(20 + phase)
    -- The answers go on, but for STATUS: its age is moved so that it runs out within the next passes.
    ctl.statusAt = getTime() - 290
    local accept = ctl.acceptStatus
    ctl.acceptStatus = function() end
    local before, old = #fc.arrived, ctl.statusAt
    go(60)
    ctl.acceptStatus = accept
    for i = before + 1, #fc.arrived do
      if fc.arrived[i].value ~= 0 and fc.arrived[i].at - old > 300 then sent = sent + 1 end
      if fc.arrived[i].value ~= 0 and fc.arrived[i].at - old <= 300 then before300 = before300 + 1 end
    end
    runs = runs + 1
    if not ctl.motorHold and ended(MODES[1]) and (fc.value[0] or 0) == 0 then stands = stands + 1 end
    rest()
  end
  check(before300 > 0, "values leave until the STATUS is too old (control)", before300)
  check(sent == 0, "no value above zero leaves behind a STATUS that is too old", sent .. " in " .. runs .. " runs")
  check(stands == runs, "and the test ends, with what to do about the ESC", stands .. " of " .. runs)
end

-- 11. Low throttle is offered on the full output of this very test, seen a moment ago.
do
  local function low() return ctl.cards[2].rows[2].enabled() end
  local early, offered, old, taken = 0, 0, 0, 0
  for phase = 0, 11 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(120 + phase)
    if low() then offered = offered + 1 end
    -- Cancelled and pressed again at once: the output climbs from nothing.
    ctl:stopMotor()
    ctl.escStage = "idle"
    go(phase)
    press(MODES[1])
    go(60, function()
      board.settle()
      if low() and (fc.out[0] or 0) < 995 then early = early + 1 return true end
    end)
    go(110)
    if low() then offered = offered + 1 end
    -- From here on the output is not answered, everything else is.
    local reply = ctl.pollReply
    ctl.pollReply = function(self, job, d, err) if job.api == "motor" then d, err = nil, "timeout" end return reply(self, job, d, err) end
    go(50)
    if ctl.motorHold and low() then old = old + 1 end
    if ctl.motorHold then
      ctl.cards[2].rows[2].press()
      if ctl.escStage == "low" then taken = taken + 1 end
    end
    ctl.pollReply = reply
    rest()
  end
  check(offered == 24, "Low throttle is offered at full output (control)", offered .. " of 24")
  check(early == 0, "not while the output of a second press still climbs", early .. " of 12")
  check(old == 0 and taken == 0, "nor on an output that was not read for two and a half seconds", old .. " offered, " .. taken .. " taken")
end

-- 12. The queue knows an answer by its command alone. One to a question of the test before, taken for that of the new test, says nothing
-- about it: Low throttle stays shut until the output has had the time to climb, and the new test goes on.
do
  local early, ends, opened, handed = 0, 0, 0, 0
  for phase = 0, 22 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(110)
    local old = ctl.data.motor
    assert(old.motor_1 == 2000)
    ctl:stopMotor()
    ctl.escStage = "idle"
    go(2)
    press(MODES[1])
    go(8 + 3 * phase)
    local reply, first = ctl.pollReply, true
    ctl.pollReply = function(self, job, d, err)
      if job.api == "motor" and d and first then d, first = old, false handed = handed + 1 end
      return reply(self, job, d, err)
    end
    go(20, function()
      board.settle()
      if ctl.cards[2].rows[2].enabled() and (fc.out[0] or 0) < 995 then early = early + 1 return true end
    end)
    ctl.pollReply = reply
    go(100)
    if not ctl.motorHold then ends = ends + 1 elseif ctl.cards[2].rows[2].enabled() then opened = opened + 1 end
    rest()
  end
  check(handed == 23, "an answer of the test before reaches the new one (control)", handed)
  check(early == 0, "it does not open Low throttle", early .. " of 23")
  check(ends == 0 and opened == 23, "and the new test goes on to full output", ends .. " ended, " .. opened .. " opened")
end

-- 13. The pass that fails the page is stopped by the instruction limit before the motor is released. The screen that comes up then says
-- what to do about the ESC all the same, and the reason.
do
  local without, motor = 0, 0
  for phase = 0, 7 do
    press(MODES[1])
    clockStep(5)
    w.late = 10
    go(60 + phase)
    local release = ctl.release
    ctl.release = function() ctl.release = release error("CPU limit", 0) end
    ctl.statusAt = getTime() - 301
    go(40)
    assert(ctl.release == release and ctl.error, "the pass was not stopped in its failure")
    local said, why = false, false
    for _, node in ipairs(find(w.page.build, "scene") or {}) do
      if node.text == FULL_SAID then said = true elseif node.text == ctl:errorText() then why = true end
    end
    if not said or not why then without = without + 1 end
    board.settle()
    if ctl.motorHold or (fc.out[0] or 0) ~= 0 then motor = motor + 1 end
    rest()
  end
  check(without == 0, "the failing pass stopped before the release: the screen says what to do about the ESC", without .. " of 8 without")
  check(motor == 0, "and the motor stands", motor)
end

-- 14. STATUS says that the block against arming is gone, and the pass that fails the page for it is stopped before the motor is released:
-- no value above zero leaves behind it, and one that waited would be held back.
do
  local after, failed, held_back, asked = 0, 0, 0, 0
  for phase = 0, 23 do
    press(MODES[1])
    clockStep(5)
    w.late = 5 + 5 * (phase % 4)
    local add, question = w.queue.add, nil
    w.queue.add = function(queue, message)
      if message.command == WRITE then question = message.sendIf end
      return add(queue, message)
    end
    go(40 + phase // 4)
    if question({}) then asked = asked + 1 end
    local release, count = ctl.release, nil
    ctl.release = function()
      ctl.release = release
      count = #fc.arrived
      if ctl.motorHold and not question({}) then held_back = held_back + 1 end
      error("CPU limit", 0)
    end
    -- Restarted, or another tool has taken it back.
    fc.blocked = false
    go(30)
    ctl.release, w.queue.add = release, nil
    if ctl.error and string.find(ctl.error, "lock lost", 1, true) and count then failed = failed + 1 end
    for i = (count or #fc.arrived) + 1, #fc.arrived do if fc.arrived[i].value ~= 0 then after = after + 1 break end end
    ctl.locked = true
    fc.blocked = true
    rest()
  end
  check(failed == 24 and asked == 24, "the block is gone and the pass is stopped; until then values may leave (control)", failed .. ", " .. asked .. " of 24")
  check(after == 0 and held_back == 24, "no value above zero leaves behind that", after .. " left, " .. held_back .. " of 24 held back")
end
close()
finish()
