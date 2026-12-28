-- Setup > ESC & Motors > Motor Override: once the pilot has set 0 %, switched the override off or left the page, no older value
-- reaches the flight controller any more, and the zero does, within the second after which the flight controller lets go by
-- itself. With the answers lost, late or doubled while the link counts as up, with two motors, behind another request, with a radio
-- that does not take the frame, stopped by the instruction limit, on a link just lost, and on a good one. Behind another request the zero waits for it;
-- the motor stands within the second all the same. And without an answer for two seconds the throttle goes back to 0 %. The real page in the real tool, on the real queue and transport. Offline,
-- from the repository root:
--   lua5.3 bin/msp/verify_motor_override_zero.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("motor override, the zero is next")

local WRITE, STATUS, OTHER = 195, 101, 3
local PAGE = "setup_esc_motors_motor_override_page"
local SECOND = PASSES_PER_SECOND
local MSP_REPLY = 0x7B

local ui

-- STATUS with this many motors, whatever place the count has in it.
local function motors(count)
  local api = assert(loadfile(API_DIR .. "/status.lua"))()
  return function(replies)
    local reply = {}
    for i, b in ipairs(replies[STATUS]) do reply[i] = b end
    local was = api.parse(reply).motor_count
    for i = 1, #reply do
      local byte = reply[i]
      reply[i] = (byte + 1) % 256
      if api.parse(reply).motor_count == (was + 1) % 256 then
        reply[i] = count
        replies[STATUS] = reply
        return
      end
      reply[i] = byte
    end
    error("no motor count in STATUS")
  end
end

-- The page open and the override on, with `motor` of `count` selected. From here on:
--   w.lost     the flight controller gets every request, and its answers do not arrive
--   w.late     the answers arrive this many passes later
--   w.twice    and once more so many passes behind that
--   w.refused  the radio does not take a frame of the override
--   w.oneFrame the radio takes one frame in a pass: a request, two frames, stands half sent between two of them
--   w.dropZero that many frames of a zero do not arrive; without its first frame a request is lost
local function start(count, motor)
  newWorld(false, motors(count))
  local take, push = Stubs.pushFrame, Stubs.onPush
  w.restore = function() Stubs.pushFrame = take end
  local held = {}
  Stubs.pushFrame = function(command, data)
    for i = 1, #held do
      if held[i] and held[i].at <= w.cycle then
        local due = held[i].data
        held[i] = false
        take(MSP_REPLY, due)
      end
    end
    for i = #held, 1, -1 do if not held[i] then table.remove(held, i) end end
    if command == MSP_REPLY then
      if w.lost then return end
      if w.late then
        held[#held + 1] = { at = w.cycle + w.late, data = data }
        if w.twice then held[#held + 1] = { at = w.cycle + w.late + w.twice, data = data } end
        return
      end
    end
    return take(command, data)
  end
  Stubs.onPush = function(frameType, p)
    local current = w.queue and w.queue.currentMessage
    if w.refused and current and current.command == WRITE then return false end
    if w.oneFrame and (frameType == 0x7A or frameType == 0x7C) then
      if w.took == w.cycle then return false end
      w.took = w.cycle
    end
    if (w.dropZero or 0) > 0 and current and current.command == WRITE and current.payload[2] + current.payload[3] == 0 then
      w.dropZero = w.dropZero - 1
      return true
    end
    return push(frameType, p)
  end
  reopenPage(PAGE, true)
  ui = find(w.page.wakeup, "ui")
  assert(run(200, function() return ui.runtime.readComplete and w.queue:isProcessed() end), "the page was not read")
  assert(ui.motorCount == count, "the page shows another number of motors")
  run(20)
  ui.selected = motor
  w.confirm = nil
  find(w.page.build, "requestOverride")(nil, true, ui.runtime.readToken)
  run(2)
  assert(w.confirm, "the page did not ask")
  w.confirm.confirm()
  assert(run(50, function() return ui.inOverride end), "the override is not on")
  run(5)
end

local function throttle(percent) ui.percent[ui.selected] = percent end

-- Without a question. A page that asks gets its answer a pass later, and is told so at the end.
local questions = 0
local function switchOff()
  w.confirm = nil
  find(w.page.build, "requestOverride")(nil, false, ui.runtime.readToken)
  if not w.confirm then return end
  questions = questions + 1
  run(1)
  w.confirm.confirm()
end

-- The question on Reload comes up and stands for so many passes. EdgeTX does not run the tool meanwhile.
local function reloadQuestion(stands)
  w.confirm = nil
  w.state.preferences.general.reload_confirm = true
  hidden("onReload")()
  assert(w.confirm, "Reload did not ask")
  for _ = 1, stands do
    w.cycle = w.cycle + 1
    Stubs.tick()
  end
end

-- The override writes the board got after `from`: { at, motor, value }.
local function writes(from)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.cmd == WRITE and e.at > from then
      out[#out + 1] = { at = e.at, motor = e.bytes[1], value = e.bytes[2] + 256 * e.bytes[3] }
    end
  end
  return out
end

local function told(list, from)
  local out = {}
  for _, e in ipairs(list) do out[#out + 1] = string.format("%.1f s motor %d: %d", (e.at - from) / SECOND, e.motor + 1, e.value) end
  return #out > 0 and table.concat(out, ", ") or "nothing"
end

-- How long after `from` the motor went on turning, in passes: as the flight controller keeps an override (flight/motors.c),
-- with one deadline for all motors that every write moves on, whichever motor it names.
local function turnedOn(from, motor)
  local value, deadline = 0, 0
  local events = writes(0)
  events[#events + 1] = { at = math.huge }
  for _, e in ipairs(events) do
    if value ~= 0 and e.at > deadline then
      if deadline >= from then return deadline - from end
      value = 0
    end
    if e.motor == motor then
      if value ~= 0 and e.value == 0 and e.at > from then return e.at - from end
      value = e.value
    end
    deadline = e.at + SECOND
  end
  return 0
end

-- What has to hold after the pilot's stop at `from`, for the motor that turned.
local function stopped(label, from, motor, latest)
  local list, zero, older = writes(from), nil, false
  for _, e in ipairs(list) do
    if e.value ~= 0 then older = true end
    if e.motor == motor and e.value == 0 and not zero then zero = e.at - from end
  end
  check(not older, label .. ": no older value any more", told(list, from))
  check(zero ~= nil and zero <= (latest or SECOND - 1), label .. ": the zero arrives in time", told(list, from))
  local turned = turnedOn(from, motor)
  check(turned <= SECOND, label .. ": the motor stands within the second", turned / SECOND)
end

local function above(list)
  for _, e in ipairs(list) do if e.value ~= 0 then return true end end
  return false
end

local function widestGap(from)
  local last, widest = from, 0
  for _, e in ipairs(writes(from)) do
    widest = math.max(widest, e.at - last)
    last = e.at
  end
  return math.max(widest, w.cycle - last)
end

local STOPS = {
  { "0 %", function() throttle(0) end },
  { "switched off", switchOff },
  { "page left", function() hidden("onBack")("key") end },
  { "reload", function() w.page.onReload({}) end },
}

for _, stop in ipairs(STOPS) do
  -- The good link.
  start(1, 0)
  throttle(20)
  local from = w.cycle
  run(3 * SECOND)
  local held = writes(from)
  check(#held > 0 and held[#held].value == 200, stop[1] .. ", good link: the motor turns (control)", told(held, from))
  check(widestGap(from) < SECOND, stop[1] .. ", good link: and is refreshed within the second", widestGap(from))
  stop[2]()
  from = w.cycle
  run(3 * SECOND)
  stopped(stop[1] .. ", good link", from, 0, 5)
  w.restore()

  -- The answers are lost at each of the passes a write and its wait can stand at.
  for lead = 1, 8 do
    start(1, 0)
    throttle(20)
    run(2 * SECOND)
    w.lost = true
    from = w.cycle
    run(lead)
    if lead == 8 then
      check(#writes(from) > 0, stop[1] .. ", answers lost: the requests arrive (control)", told(writes(from), from))
    end
    stop[2]()
    from = w.cycle
    run(3 * SECOND)
    local label = string.format("%s, answers lost %.1f s before", stop[1], lead / SECOND)
    stopped(label, from, 0)
    check(#writes(from) > 1, label .. ": and is sent again", told(writes(from), from))
    w.restore()
  end

  -- Two motors, the second one turns: its zero does not wait for the answers of the first.
  start(2, 1)
  throttle(20)
  run(2 * SECOND)
  w.lost = true
  run(2)
  stop[2]()
  from = w.cycle
  run(6 * SECOND)
  stopped(stop[1] .. ", second of two motors, answers lost", from, 1)
  local first = false
  for _, e in ipairs(writes(from)) do first = first or e.motor == 0 end
  check(not first, stop[1] .. ", two motors: nothing for the first one, which would move the deadline on", told(writes(from), from))
  w.restore()

  -- A value waits in the queue behind a request that gets no answer for a while.
  start(1, 0)
  throttle(20)
  run(2 * SECOND)
  w.mute[OTHER] = true
  w.queue:add({ command = OTHER, client = "other", timeout = 1, maxRetries = 1, fresh = true })
  run(15)
  local waiting = 0
  for i = w.queue.queue.first, w.queue.queue.last do
    if w.queue.queue.data[i].command == WRITE then waiting = waiting + 1 end
  end
  check(waiting > 0, stop[1] .. ", behind another request: a value waits (control)", waiting)
  stop[2]()
  from = w.cycle
  run(5 * SECOND)
  stopped(stop[1] .. ", behind another request", from, 0, 2 * SECOND)
  w.restore()

  -- The value is on its way, and the radio has not taken its frame yet.
  start(1, 0)
  throttle(20)
  run(2 * SECOND)
  w.refused = true
  assert(run(20, function() return w.queue.currentMessage and w.queue.currentMessage.__sendStarted end), "nothing was sent")
  stop[2]()
  from = w.cycle
  run(1)
  w.refused = false
  run(3 * SECOND)
  stopped(stop[1] .. ", frame not taken yet", from, 0)
  w.restore()

  -- The request of the zero itself is lost.
  start(1, 0)
  throttle(20)
  run(2 * SECOND)
  w.mute[WRITE] = true
  stop[2]()
  from = w.cycle
  local asked = #w.requests
  assert(run(20, function()
    for i = asked + 1, #w.requests do if w.requests[i].cmd == WRITE then return true end end
  end), "no zero was sent")
  w.mute[WRITE] = nil
  run(3 * SECOND)
  stopped(stop[1] .. ", its first request lost", from, 0)
  w.restore()
end

-- The answers are late, and the first request of the zero is lost: the answer to the value before it, or to the zero of the other
-- motor, is not taken for it for good.
for _, stop in ipairs(STOPS) do
  for late = 1, 12 do
    start(2, 0)
    w.late = late
    throttle(20)
    run(2 * SECOND + late)
    local last = writes(0)
    w.dropZero = 1
    stop[2]()
    from = w.cycle
    run(5 * SECOND)
    local label = string.format("%s, answers %.1f s late, first zero lost", stop[1], late / SECOND)
    check(#last > 0 and last[#last].value == 200 and w.dropZero == 0, label .. ": (control)", #last)
    stopped(label, from, 0, 2 * SECOND)
    w.restore()
  end
end

-- The answers are late and arrive twice, and the first two requests of the zero are lost: enough answers to take both for arrived.
-- Whatever is sent behind them must not keep the motor turning.
for i, stop in ipairs(STOPS) do
  for late = 4, 9 do
    if i == 1 then break end
    for _, motor in ipairs({ 0, 1 }) do
      start(2, motor)
      w.late, w.twice = late, 1
      throttle(20)
      run(2 * SECOND + late)
      w.dropZero = 4 -- a request is two frames
      stop[2]()
      from = w.cycle
      run(5 * SECOND)
      local label = string.format("%s, motor %d, answers %.1f s late and twice, two zeros lost", stop[1], motor + 1, late / SECOND)
      check(w.dropZero == 0, label .. ": (control)", w.dropZero)
      check(turnedOn(from, motor) <= SECOND, label .. ": it stands within the second", turnedOn(from, motor) / SECOND
        .. " s; " .. told(writes(from), from))
      w.restore()
    end
  end
end

-- The link is found lost, and the override is switched off, or the page reloaded or left, before its own next pass: its zeros wait
-- for the flight controller that got the value, and another one does not get them.
for _, stop in ipairs({ STOPS[2], STOPS[3], STOPS[4] }) do
  for _, board in ipairs({ "A", "B" }) do
    start(1, 0)
    throttle(20)
    run(2 * SECOND)
    w.linkDown = true
    w.forget()
    Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 0, 0
    Msp().tick()
    check(ui.inOverride and not Msp().getState().link.up, stop[1] .. ", link lost: the page has not seen it yet (control)")
    stop[2]()
    from = w.cycle
    if stop ~= STOPS[3] then check(not ui.inOverride, stop[1] .. ", link just lost: the override is off") end
    run(3)
    back(board)
    run(20 * SECOND)
    local list = writes(from)
    local label = stop[1] .. ", link just lost, " .. (board == "A" and "the same" or "another") .. " flight controller comes back"
    if board == "A" then
      check(#list > 0 and list[1].value == 0, label .. ": it gets the zero", told(list, from))
    else
      check(#list == 0, label .. ": it gets nothing", told(list, from))
    end
    check(turnedOn(from, 0) <= SECOND, label .. ": the motor stands within the second", turnedOn(from, 0) / SECOND)
    w.restore()
  end
end

-- A late answer to the value before is taken for that of a value whose frame the radio has not taken yet. The frame must not go
-- out behind the pilot's stop.
for _, stop in ipairs(STOPS) do
  for late = 5, 9 do
    start(1, 0)
    throttle(20)
    w.late = late
    run(2 * SECOND)
    local before = #writes(0)
    assert(run(20, function() return #writes(0) > before end), "no refresh")
    w.refused = true
    run(late + 1)
    stop[2]()
    from = w.cycle
    w.refused = false
    run(3 * SECOND)
    stopped(string.format("%s, answer %.1f s late, frame not taken", stop[1], late / SECOND), from, 0, 2 * SECOND)
    w.restore()
  end
end

-- EdgeTX does not run the tool while a dialog stands over it. Past the second the flight controller has let go and the motor stands:
-- it does not start again by itself once the question on Reload is answered No. Answered Yes, only zeros follow.
for _, stands in ipairs({ 5, 10, 12, 50 }) do
  start(1, 0)
  throttle(20)
  run(2 * SECOND)
  reloadQuestion(stands)
  w.confirm.cancel()
  from = w.cycle
  run(2 * SECOND)
  local label = string.format("the question stands %.1f s, No", stands / SECOND)
  local list, value = writes(from), false
  for _, e in ipairs(list) do value = value or e.value ~= 0 end
  check(ui.inOverride and #list > 0, label .. ": the override goes on", told(list, from))
  if stands < SECOND then
    check(value and ui.percent[0] == 20, label .. ": with the throttle as it was", told(list, from))
  else
    check(not value and ui.percent[0] == 0, label .. ": at 0 %, and the page shows it", ui.percent[0] .. " %; " .. told(list, from))
    throttle(30)
    from = w.cycle
    run(SECOND)
    list = writes(from)
    check(#list > 0 and list[#list].value == 300, label .. ": the pilot starts it again", told(list, from))
  end
  w.restore()

  start(1, 0)
  throttle(20)
  run(2 * SECOND)
  reloadQuestion(stands)
  w.confirm.confirm()
  from = w.cycle
  run(3 * SECOND)
  stopped(string.format("the question stands %.1f s, Yes", stands / SECOND), from, 0)
  check(not ui.inOverride, string.format("the question stands %.1f s, Yes: the override is off", stands / SECOND))
  w.restore()
end

-- The same with a radio that takes one frame in a pass, the question coming up in each pass of a refresh: the rest of a value that
-- stands half sent must not go out behind the answer either.
for _, answer in ipairs({ "No", "Yes" }) do
  local halves = 0
  for lead = 0, 7 do
    start(1, 0)
    throttle(20)
    w.oneFrame = true
    run(2 * SECOND + lead)
    if w.queue.common.txPending() then halves = halves + 1 end
    reloadQuestion(3 * SECOND)
    w.confirm[answer == "No" and "cancel" or "confirm"]()
    from = w.cycle
    run(2 * SECOND)
    local list, value = writes(from), false
    for _, e in ipairs(list) do value = value or e.value ~= 0 end
    check(#list > 0 and not value and ui.percent[0] == 0 and ui.inOverride == (answer == "No"),
      string.format("one frame a pass, the question %d passes later, %s: at 0 %%", lead, answer),
      tostring(ui.percent[0]) .. " %; " .. told(list, from))
    w.restore()
  end
  check(halves > 0, answer .. ": a write stood half sent as the question came up", halves)
end

-- The throttle is turned while a write stands half sent: the motor goes on being refreshed, and the last value is the one that stays.
for _, every in ipairs({ 1, 2, 3, 5 }) do
  start(1, 0)
  throttle(20)
  run(SECOND)
  w.oneFrame = true
  local from = w.cycle
  for i = 1, 10 * SECOND do
    if i % every == 0 then throttle(20 + (i // every) % 20) end
    run(1)
  end
  local label = string.format("one frame a pass, throttle changed every %.1f s", every / SECOND)
  check(widestGap(from) < SECOND, label .. ": refreshed within the second", widestGap(from) / SECOND)
  throttle(35)
  run(SECOND)
  local list = writes(from)
  check(#list > 0 and list[#list].value == 350, label .. ": the last value is the one that stays", #list > 0 and list[#list].value)
  throttle(0)
  from = w.cycle
  run(3 * SECOND)
  stopped(label .. ", then 0 %", from, 0)
  w.restore()
end

-- The same without answers and between a value and zero, where a half sent value is dropped: that is no answer, and the flight
-- controller is asked who it is all the same.
-- In step with the page, which writes about every eighth pass there, each value above zero can be the one that is dropped: then there
-- is none to ask for.
for _, turn in ipairs({ { 1, 1 }, { 2, 1 }, { 3, 3 }, { 3, 1 }, { 3, 2 }, { 5, 1 } }) do
  start(1, 0)
  throttle(20)
  run(SECOND)
  w.oneFrame, w.lost = true, true
  local from, asked = w.cycle, false
  for i = 1, 10 * SECOND do
    throttle(i % (turn[1] + turn[2]) < turn[1] and 20 or 0)
    run(1)
    local last = w.requests[#w.requests]
    asked = asked or last ~= nil and last.at > from and last.cmd == UID
  end
  check(asked or (8 % (turn[1] + turn[2]) == 0 and not above(writes(from + SECOND))),
    string.format("one frame a pass, no answers, %.1f s at 20 %% and %.1f s at 0 %%: the flight controller is asked who it is",
    turn[1] / SECOND, turn[2] / SECOND))
  w.restore()
end

-- Answers so late that the page is told of none, until a write is repeated, which is before the flight controller is asked who it
-- is: the repeat carries the throttle as it is by then. Turned down in each pass in turn.
do
  local latest, repeated, older = 0, 0, 0
  for lead = 1, 40 do
    start(1, 0)
    w.late = 5
    throttle(60)
    run(SECOND + lead)
    throttle(10)
    local from, at = w.cycle, nil
    run(2 * SECOND, function()
      local current = w.queue.currentMessage
      if current and current.command == WRITE and w.queue.retryCount > 1 then repeated = repeated + 1 end
      for _, e in ipairs(writes(from)) do if e.value == 100 then at = e.at - from return true end end
    end)
    latest = math.max(latest, at or math.huge)
    for _, e in ipairs(writes(from)) do if e.value == 600 then older = older + 1 end end
    w.restore()
  end
  check(older == 0, "late answers, turned down: the old value does not go out any more", older)
  check(repeated > 0, "late answers, turned down: a write was repeated (control)", repeated)
  check(latest <= 7, "late answers, turned down: the new value arrives without a repeat of the old one before it", latest / SECOND)
end

-- Switched off and at once on again for the other motor, faster than a hand is: should the zeros of the first one be lost, the
-- writes for the second one must not keep it turning.
for late = 0, 9 do
  for _, twice in ipairs({ 1, 2, 3 }) do
    start(2, 0)
    if late > 0 then w.late, w.twice = late, twice end
    throttle(20)
    run(2 * SECOND + late)
    w.dropZero = 4
    switchOff()
    from = w.cycle
    ui.selected = 1
    w.confirm = nil
    find(w.page.build, "requestOverride")(nil, true, ui.runtime.readToken)
    w.confirm.confirm()
    assert(run(10 * SECOND, function() return ui.inOverride end), "the second override is not on")
    throttle(30)
    run(5 * SECOND)
    local label = string.format("on again for the other motor, answers %.1f s late, twice after %.1f s, two zeros lost", late / SECOND, twice / SECOND)
    local list = writes(from)
    check(#list > 0 and list[#list].motor == 1 and list[#list].value == 300, label .. ": the other motor turns (control)", told(list, from))
    check(turnedOn(from, 0) <= SECOND, label .. ": the first one stands within the second", turnedOn(from, 0) / SECOND)
    w.restore()
  end
end

-- And off again before a value went out for it: the zeros for a motor that was never set would keep the first one turning too.
for _, stop in ipairs({ STOPS[2], STOPS[3], STOPS[4] }) do
  for wait = 0, 2 do
    start(2, 0)
    w.late, w.twice = 3, 2
    throttle(20)
    run(2 * SECOND + 4)
    w.dropZero = 4
    switchOff()
    from = w.cycle
    ui.selected = 1
    w.confirm = nil
    find(w.page.build, "requestOverride")(nil, true, ui.runtime.readToken)
    w.confirm.confirm()
    assert(run(10 * SECOND, function() return ui.inOverride end), "the second override is not on")
    check(w.cycle - from < SECOND, stop[1] .. " again: the second override is on within the second (control)", (w.cycle - from) / SECOND)
    run(wait)
    local before = #writes(from)
    stop[2]()
    run(3 * SECOND)
    local label = string.format("the other motor on and %s again %.1f s later", stop[1], wait / SECOND)
    check(#writes(from) == before, label .. ": nothing is sent for it", told(writes(from), from))
    check(turnedOn(from, 0) <= SECOND, label .. ": the first one stands within the second", turnedOn(from, 0) / SECOND)
    w.restore()
  end
end

-- Stopped by the instruction limit at every instruction in turn.
local function stopAt(fn, at, ...)
  local n, hit = 0, false
  pcall(function(...)
    debug.sethook(function()
      n = n + 1
      if n == at then hit = true debug.sethook() error("CPU limit", 0) end
    end, "", 1)
    fn(...)
    debug.sethook()
  end, ...)
  debug.sethook()
  return hit
end

start(2, 1)
do
  local queued, add = {}, w.queue.add
  w.queue.add = function(q, message, front)
    if message.command == WRITE then queued[#queued + 1] = message return q end
    return add(q, message, front)
  end
  -- The question before a value goes out, asked again by the next pass.
  for _, change in ipairs({ { 20, 0, 0 }, { 0, 20, 0 }, { 20, 30, 20 } }) do
    local wrong, stops = 0, 0
    for at = 1, 2000 do
      queued = {}
      throttle(change[1])
      ui.writeInFlight, ui.lastWriteAt = false, 0
      w.page.wakeup({ requestRebuild = function() end })
      local message = assert(queued[1], "no value queued")
      throttle(change[2])
      if not stopAt(message.sendIf, at, message) then break end
      stops = stops + 1
      throttle(change[3])
      if message.sendIf(message) and message.payload[2] + 256 * message.payload[3] ~= change[3] * 10 then wrong = wrong + 1 end
    end
    local label = string.format("%d, %d, %d %%: the question is stopped", change[1], change[2], change[3])
    check(stops > 20, label .. " (control)", stops)
    check(wrong == 0, label .. ": no value from before goes out", wrong .. " of " .. stops)
  end
  -- The same with no answer for longer than two seconds: whatever goes out behind the stop is a zero.
  local above0, stops0 = 0, 0
  for at = 1, 2000 do
    queued = {}
    throttle(20)
    ui.writeInFlight, ui.lastWriteAt = false, 0
    w.page.wakeup({ requestRebuild = function() end })
    ui.runtime.runsAt, ui.runtime.askedAt = getTime() / 100, getTime() / 100 - 3
    local message = assert(queued[1], "no value queued")
    if not stopAt(message.sendIf, at, message) then break end
    stops0 = stops0 + 1
    if message.sendIf(message) and message.payload[2] + message.payload[3] ~= 0 then above0 = above0 + 1 end
  end
  check(stops0 > 20, "no answer for three seconds: the question is stopped (control)", stops0)
  check(above0 == 0, "no answer for three seconds: the question is stopped, and only zeros go out", above0 .. " of " .. stops0)
  local stopOverride, identity = find(w.page.onClose, "stopOverride"), ui.runtime.overrideIdentity
  -- The first value of a run: once it is queued, switching off sends the zeros.
  local unknown, first = 0, 0
  for at = 1, 5000 do
    queued = {}
    ui.inOverride, ui.runtime.overrideIdentity = true, identity
    throttle(20)
    ui.writeInFlight, ui.lastWriteAt = false, 0
    if not stopAt(w.page.wakeup, at, { requestRebuild = function() end }) then break end
    if #queued > 0 then
      first = first + 1
      queued = {}
      stopOverride()
      ui.releasedAt = nil
      if #queued < 2 then unknown = unknown + 1 end
    end
  end
  check(first > 0, "the first value is stopped behind its queueing (control)", first)
  check(unknown == 0, "the first value is stopped behind its queueing: switching off sends the zeros", unknown .. " of " .. first)
  -- Switching off: the override counts as off only with the zeros queued. Until then the page goes on refreshing, with 0 %.
  local lost, turning, stops = 0, 0, 0
  for at = 1, 5000 do
    queued = {}
    ui.inOverride, ui.runtime.overrideIdentity = true, identity
    throttle(20)
    if not stopAt(stopOverride, at) then break end
    stops = stops + 1
    local zero = false
    for _, message in ipairs(queued) do zero = zero or message.payload[1] == 1 end
    if not zero and not ui.inOverride then lost = lost + 1 end
    if #queued > 0 and ui.inOverride and ui.percent[1] ~= 0 then turning = turning + 1 end
  end
  check(stops > 100, "switching off is stopped (control)", stops)
  check(lost == 0, "switching off is stopped: off is not shown without a zero on its way", lost .. " of " .. stops)
  check(turning == 0, "switching off is stopped: what the page goes on with is the zero", turning .. " of " .. stops)
  -- The switch itself: stopped before its first step the tap is lost, and the switch goes on saying on. From the first step on the
  -- page refreshes the zero, or has queued it.
  local requestOverride, token = find(w.page.build, "requestOverride"), ui.runtime.readToken
  local untouched, begun, old, silent, zeros, taps = 0, false, 0, 0, 0, 0
  for at = 1, 5000 do
    queued = {}
    ui.inOverride, ui.runtime.overrideIdentity = true, identity
    throttle(20)
    ui.writeInFlight, ui.lastWriteAt, ui.releasedAt = false, 1, nil
    if not stopAt(requestOverride, at, nil, false, token) then break end
    taps = taps + 1
    if ui.percent[1] ~= 0 then
      if begun or #queued > 0 or not ui.inOverride then old = old + 1 else untouched = untouched + 1 end
    else
      begun = true
      if #queued == 0 then
        -- The next refresh, a quarter of a second behind the stopped one.
        for _ = 1, 3 do Stubs.tick() end
        w.page.wakeup({ requestRebuild = function() end })
        if #queued == 0 then silent = silent + 1 else zeros = zeros + 1 end
      end
      for _, message in ipairs(queued) do
        if message.payload[1] ~= 1 or message.payload[2] + message.payload[3] ~= 0 then old = old + 1 end
      end
    end
  end
  check(taps > 100 and zeros > 0, "the switch is stopped (control)", taps .. ", " .. zeros .. " refreshed")
  check(old == 0, "the switch is stopped: no older value from its first step on", old .. " of " .. taps)
  check(silent == 0, "the switch is stopped: the zero goes out", silent .. " of " .. taps)
  check(untouched < 30, "the switch is stopped: its first step is the zero", untouched .. " instructions before it")
end
w.restore()

-- The flight controller is silent and its receiver stays on: after a while it is asked who it is, as behind any request that is
-- repeated in vain, and another one that answers ends the override. Also while the pilot turns the throttle all the time.
for _, every in ipairs({ 0, 1, 3, 5, 10 }) do
  local function turn(passes)
    for i = 1, passes do
      if every > 0 and i % every == 0 then throttle(20 + (i // every) % 20) end
      run(1)
    end
  end
  start(1, 0)
  throttle(20)
  run(SECOND)
  w.silent = true
  turn(5 * SECOND)
  w.board, w.silent = "B", false
  local swapped = w.cycle
  turn(10 * SECOND)
  local label = "another flight controller behind the same receiver, throttle "
    .. (every == 0 and "held" or string.format("changed every %.1f s", every / SECOND))
  check(not ui.inOverride, label .. ": the override ends")
  local toB = {}
  for _, e in ipairs(writes(swapped)) do if e.at > swapped + 5 * SECOND then toB[#toB + 1] = e end end
  check(#toB == 0, label .. ": no value goes on reaching it", told(toB, swapped))
  w.restore()
end

-- No answer for two seconds while the link counts as up. The page cannot tell lost requests from lost answers, so the throttle goes
-- back to 0 %: where the requests were lost the motor has stopped, and must not start again with the next one that arrives. An answer
-- that comes late, when the page waits for it no more, is one all the same.
local function loseRequests(passes)
  local push = Stubs.onPush
  Stubs.onPush = function(frameType, p)
    local current = w.queue and w.queue.currentMessage
    if current and current.command == WRITE then return true end
    return push(frameType, p)
  end
  run(passes)
  Stubs.onPush = push
end

for _, count in ipairs({ 1, 2 }) do
  for lead = 0, 6 do
    for _, gone in ipairs({ 10, 30, 60 }) do
      start(count, count - 1)
      throttle(20)
      run(2 * SECOND + lead)
      loseRequests(gone)
      local from = w.cycle
      run(3 * SECOND)
      local list, label = writes(from), string.format("motor %d of %d, requests lost for %.1f s, %d passes later", count, count, gone / SECOND, lead)
      if gone < 2 * SECOND then
        check(ui.percent[ui.selected] == 20, label .. ": that is not enough, the throttle stays", ui.percent[ui.selected])
      else
        check(ui.inOverride and #list > 0 and not above(list), label .. ": only zeros, the override on", told(list, from))
        check(ui.percent[ui.selected] == 0, label .. ": the page shows 0 %", ui.percent[ui.selected])
        local other = false
        for _, e in ipairs(list) do other = other or e.motor ~= ui.selected end
        check(not other, label .. ": and none for another motor", told(list, from))
        throttle(30)
        from = w.cycle
        run(5 * SECOND)
        list = writes(from)
        check(#list > 0 and list[#list].value == 300 and ui.percent[ui.selected] == 30, label .. ": the pilot starts it again, and it goes on",
          told(list, from))
      end
      w.restore()
    end
  end
end

-- Only the answers are lost, also of a value that stands half sent. Held at 0 % before, nothing is counted: turned up from there the
-- motor has the two seconds whole. With the answers back it goes on when it is turned up again.
for _, oneFrame in ipairs({ false, true }) do
  for _, before in ipairs({ 20, 0 }) do
    for lead = 0, 6 do
      start(1, 0)
      w.oneFrame = oneFrame
      throttle(before)
      run(2 * SECOND + lead)
      w.lost = true
      if before == 0 then run(SECOND + SECOND // 2) end
      throttle(20)
      local from = w.cycle
      local fell = run(4 * SECOND, function() return ui.percent[0] == 0 end) and w.cycle - from
      local label = string.format("answers lost%s, %d %% before, %d passes later", oneFrame and ", one frame a pass" or "", before, lead)
      check(above(writes(from)), label .. ": 20 % goes out", told(writes(from), from))
      -- Three passes less where the last answer came before the first value that is counted.
      check(fell and fell >= 2 * SECOND - 3 and fell <= 3 * SECOND, label .. ": it stands for two seconds and no longer", fell and fell / SECOND)
      run(2)
      from = w.cycle
      run(3 * SECOND)
      check(ui.inOverride and not above(writes(from)), label .. ": then only zeros", told(writes(from), from))
      w.lost = false
      run(5 * SECOND)
      check(ui.percent[0] == 0, label .. ": the answers are back, and it stays at 0 %", ui.percent[0])
      throttle(30)
      from = w.cycle
      run(5 * SECOND)
      local list = writes(from)
      check(ui.percent[0] == 30 and #list > 0 and list[#list].value == 300, label .. ": turned up again it goes on", told(list, from))
      w.restore()
    end
  end
end

-- A slow link that lives: every answer so late, also doubled. The page is told of few of them or of none.
for _, late in ipairs({ 1, 3, 4, 5, 6, 8, 10, 11, 12, 15, 18 }) do
  for _, twice in ipairs({ 0, 2 }) do
    start(1, 0)
    w.late, w.twice = late, twice > 0 and twice or nil
    throttle(20)
    local fell = run(20 * SECOND, function() return ui.percent[0] ~= 20 end)
    check(not fell and ui.inOverride, string.format("held for 20 s, answers %.1f s late%s: the motor is not stopped", late / SECOND,
      twice > 0 and " and twice" or ""), ui.percent[0])
    w.restore()
  end
end

-- What counts as an answer: one to a value of the override, and no other. The same frame arrives in every pass, while the real
-- answers are lost.
for _, case in ipairs({ { WRITE, 0, true }, { WRITE, 0x80, false }, { OTHER, 0, false } }) do
  start(1, 0)
  local seen, take = nil, Stubs.pushFrame
  Stubs.pushFrame = function(command, data)
    if command == MSP_REPLY and not seen and data[3] & 0x10 ~= 0 then
      local current = w.queue.currentMessage
      if current and current.command == case[1] then seen = { table.unpack(data) } end
    end
    return take(command, data)
  end
  throttle(20)
  if case[1] == OTHER then w.queue:add({ command = OTHER, client = "other", fresh = true }) end
  assert(run(3 * SECOND, function() return seen end), "no answer to copy")
  run(SECOND)
  seen[3] = seen[3] | case[2]
  local push = Stubs.pushFrame
  Stubs.pushFrame = function(command, data) if command ~= MSP_REPLY then return push(command, data) end end
  local held = true
  for _ = 1, 5 * SECOND do
    push(MSP_REPLY, { table.unpack(seen) })
    run(1)
    held = held and ui.percent[0] == 20
  end
  check(held == case[3], string.format("an answer of command %d%s in every pass %s", case[1], case[2] > 0 and ", refused," or "",
    case[3] and "keeps the motor on (control)" or "does not keep the motor on"), ui.percent[0])
  w.restore()
end

-- Switched off without answers and on again: the new override counts from its own first value, also where the throttle is turned up
-- before that goes out.
start(1, 0)
throttle(20)
run(2 * SECOND)
w.lost = true
run(SECOND)
switchOff()
w.lost = false
run(SECOND)
w.confirm = nil
find(w.page.build, "requestOverride")(nil, true, ui.runtime.readToken)
w.confirm.confirm()
assert(run(10 * SECOND, function() return ui.inOverride end), "the second override is not on")
throttle(30)
run(3 * SECOND)
check(ui.percent[0] == 30, "on again behind lost answers and turned up at once: it goes on", ui.percent[0])
w.restore()

-- And none from the link before.
start(1, 0)
w.late = 5
throttle(20)
run(5 * SECOND)
check(w.queue.common.lateReplyAt(WRITE) ~= nil and w.queue.common.lateReplyAt(OTHER) == nil, "a late answer is noted for its command (control)")
w.linkDown = true
w.forget()
Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 0, 0
run(3)
check(w.queue.common.lateReplyAt(WRITE) == nil, "a lost link: nothing is left of it")
w.restore()

-- Nothing runs for a while, whatever the reason: a question or a window over the tool, the radio's power button held and let go,
-- its USB menu. Nothing is lost on the link. The flight controller lets go a second after the last value it got, so no value above
-- zero may arrive later than that behind the one before without a turn of the throttle. Also with a radio that takes one frame in a
-- pass, where the gap can stand between the two frames of a value, and with late answers.
local function standStill(passes)
  for _ = 1, passes do
    w.cycle = w.cycle + 1
    Stubs.tick()
  end
end

-- The first value above zero behind `from` that came more than a second behind the one before it, whichever that was.
local function startedAgain(from)
  local last
  for _, e in ipairs(writes(0)) do
    if e.at > from and e.value ~= 0 and last and e.at - last > SECOND then return e.at - last end
    last = e.at
  end
end

for _, oneFrame in ipairs({ false, true }) do
  for _, late in ipairs({ 0, 2, 5 }) do
    start(1, 0)
    w.oneFrame, w.late = oneFrame, late > 0 and late or nil
    for stands = 1, 12 do
      local again, kept, widest = 0, 0, 0
      for lead = 0, 6 do
        throttle(20)
        run(2 * SECOND + lead)
        local before = writes(0)
        assert(before[#before].value == 200, "the motor does not turn")
        standStill(stands)
        local from = w.cycle
        run(2 * SECOND)
        local gap = startedAgain(from)
        if gap then again, widest = again + 1, math.max(widest, gap) end
        if ui.percent[0] == 20 then kept = kept + 1 end
        check(ui.inOverride, "nothing runs: the override stays on")
      end
      local label = string.format("nothing runs for %.1f s, %s, answers %.1f s late", stands / SECOND,
        oneFrame and "one frame a pass" or "whole requests", late / SECOND)
      check(again == 0, label .. ": the motor does not start again", again .. " of 7, " .. widest / SECOND .. " s behind the value before")
      if stands <= 3 and late <= 2 then check(kept == 7, label .. ": the motor goes on", kept .. " of 7") end
      if stands >= SECOND then check(kept == 0, label .. ": the throttle is at 0 %", kept .. " of 7 kept") end
    end
    w.restore()
  end
end

-- The same before the first value has gone out: switched off and on again, turned up at once, and then nothing runs. The motor
-- does not start once it goes on.
local waited = 0
for lead = 1, 12 do
  start(1, 0)
  throttle(20)
  run(SECOND)
  switchOff()
  w.confirm = nil
  find(w.page.build, "requestOverride")(nil, true, ui.runtime.readToken)
  w.confirm.confirm()
  assert(run(10 * SECOND, function() return ui.inOverride end), "the second override is not on")
  run(lead)
  local sent = false
  for _, e in ipairs(writes(0)) do sent = e.value ~= 0 end
  throttle(30)
  if not sent then
    waited = waited + 1
    standStill(3 * SECOND)
    local from = w.cycle
    run(3 * SECOND)
    check(not above(writes(from)) and ui.percent[0] == 0,
      string.format("on again, turned up %.1f s later, then nothing runs: the motor does not start", lead / SECOND), told(writes(from), from))
  end
  w.restore()
end

check(waited > 5, "on again: the first value waits (control)", waited)

-- Stopped by the instruction limit while a value is being sent, at one instruction after the other, and going on with the next pass.
-- Where the value has not gone out whole it does not count as sent: with late answers the next one comes more than a second behind
-- the one before.
for _, oneFrame in ipairs({ false, true }) do
  start(1, 0)
  w.late, w.oneFrame = 3, oneFrame
  throttle(20)
  run(2 * SECOND)
  local process, at, hit = w.queue.processQueue, nil, nil
  w.queue.processQueue = function(queue, now)
    local message = queue.currentMessage or queue.queue.data[queue.queue.first]
    local quiet = queue.quietUntil and queue.quietUntil[WRITE]
    if not at or hit or not message or message.command ~= WRITE or message.__sendStarted or quiet and getTime() / 100 < quiet then
      return process(queue, now)
    end
    debug.sethook(function() hit = "stopped" debug.sethook() error("CPU limit", 0) end, "", at)
    process(queue, now)
    debug.sethook()
    hit = hit or "past"
  end
  local stops, again = 0, 0
  for instruction = 1, 6000, 11 do
    at, hit = instruction, nil
    local from = w.cycle
    run(3 * SECOND, function() return hit end)
    at = nil
    if hit ~= "stopped" then break end
    stops = stops + 1
    run(2 * SECOND)
    if startedAgain(from) then again = again + 1 end
    throttle(20)
    run(5)
  end
  local label = "a value is stopped while it is sent, " .. (oneFrame and "one frame a pass" or "whole requests")
  check(stops > 100 and ui.inOverride, label .. " (control)", stops)
  check(again == 0, label .. ": the motor does not start again", again .. " of " .. stops)
  w.restore()
end

-- The help of the page is a page of the suite: the tool goes on behind it, and so does the motor, without a gap.
start(1, 0)
throttle(20)
run(2 * SECOND)
hidden("onHelp")()
local from = w.cycle
run(5 * SECOND)
check(w.state.helpContent ~= nil, "the page's help is up (control)")
check(widestGap(from) < SECOND and ui.percent[0] == 20, "the page's help is up: the motor is refreshed within the second", widestGap(from) / SECOND)
w.restore()

-- Whatever takes the page away ends the override, and coming back does not bring it on again.
for _, way in ipairs({
  { "left with Back", function() hidden("onBack")("key") end },
  { "the tool's fullscreen left", function() w.left = true run(5) w.left = nil end },
  { "armed", function() w.armed = true run(2) w.armed = false end },
  { "armed for a while", function() w.armed = true run(4 * SECOND) w.armed = false end },
}) do
  start(1, 0)
  throttle(20)
  run(2 * SECOND)
  from = w.cycle + 1 -- the pass in which the tool sees it
  way[2]()
  run(3 * SECOND)
  check(not above(writes(from)), way[1] .. ": no value above zero behind it", told(writes(from), from))
  if w.widget._toolHost == nil then reopenPage(PAGE, true) end
  ui = find(w.page.wakeup, "ui")
  run(5 * SECOND)
  check(not ui.inOverride, way[1] .. ", the page open again: the override is off")
  check(not above(writes(from)), way[1] .. ", the page open again: no value above zero", told(writes(from), from))
  w.restore()
end

-- The tool started from the radio's Tools list is not closed by arming, it only wakes the page no more.
for _, armed in ipairs({ 1, 3, 9, 30 }) do
  start(1, 0)
  w.widget._toolHost.closing = true -- so the host does not close it either
  throttle(20)
  run(2 * SECOND)
  w.armed = true
  run(armed)
  w.armed = false
  from = w.cycle
  run(5 * SECOND)
  local label = string.format("armed for %.1f s, the tool stays", armed / SECOND)
  check(w.widget._toolHost ~= nil, label .. " (control)")
  check(not ui.inOverride and not above(writes(from)), label .. ": the override is off, and no value above zero", told(writes(from), from))
  w.restore()
end

-- The link is gone and back.
for _, gone in ipairs({ 1, 3, 8, 30 }) do
  for _, board in ipairs({ "A", "B" }) do
    start(1, 0)
    throttle(20)
    run(2 * SECOND)
    lose(gone)
    back(board)
    from = w.cycle
    run(20 * SECOND)
    local label = string.format("the link is gone for %.1f s, %s flight controller comes back", gone / SECOND, board == "A" and "the same" or "another")
    check(not ui.inOverride and not above(writes(from)), label .. ": the override is off, and no value above zero", told(writes(from), from))
    w.restore()
  end
end

-- A held throttle while the answers are lost: refreshed within the second, so the motor does not run in bursts, and a value
-- changed meanwhile is the one that goes out.
start(1, 0)
throttle(20)
w.lost = true
from = w.cycle
run(SECOND + SECOND // 2)
check(widestGap(from) < SECOND, "held, answers lost: refreshed within the second", told(writes(from), from))
throttle(30)
from = w.cycle
run(SECOND)
local first = writes(from)[1]
check(first and first.value == 300, "held, answers lost: a changed value is the next one", told(writes(from), from))
-- Lost for good: from here on the flight controller is asked who it is as well.
run(10 * SECOND)
throttle(0)
from = w.cycle
run(10 * SECOND)
stopped("0 % after a long time without answers", from, 0, 6 * SECOND)
w.restore()

check(questions == 0, "switching off asks nothing", questions .. " questions")
finish()
