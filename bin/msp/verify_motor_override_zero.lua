-- Setup > ESC & Motors > Motor Override: once the pilot has set 0 %, switched the override off or left the page, no older value
-- reaches the flight controller any more, and the zero does, within the second after which the flight controller lets go by
-- itself. With the answers lost or late while the link counts as up, with two motors, behind another request, with a radio that
-- does not take the frame, stopped by the instruction limit, and on a good link. Behind another request the zero waits for it;
-- the motor stands within the second all the same. The real page in the real tool, on the real queue and transport. Offline,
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
--   w.refused  the radio does not take a frame of the override
--   w.dropZero that many frames of a zero do not arrive; without its first frame a request is lost
local function start(count, motor)
  newWorld(false, motors(count))
  local take, push = Stubs.pushFrame, Stubs.onPush
  w.restore = function() Stubs.pushFrame = take end
  local held = {}
  Stubs.pushFrame = function(command, data)
    while held[1] and held[1].at <= w.cycle do take(MSP_REPLY, table.remove(held, 1).data) end
    if command == MSP_REPLY then
      if w.lost then return end
      if w.late then held[#held + 1] = { at = w.cycle + w.late, data = data } return end
    end
    return take(command, data)
  end
  Stubs.onPush = function(frameType, p)
    local current = w.queue and w.queue.currentMessage
    if w.refused and current and current.command == WRITE then return false end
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

local function switchOff()
  w.confirm = nil
  find(w.page.build, "requestOverride")(nil, false, ui.runtime.readToken)
  run(1)
  w.confirm.confirm()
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
  if stop[1] ~= "0 %" then
    local first = false
    for _, e in ipairs(writes(from)) do first = first or e.motor == 0 end
    check(first, stop[1] .. ", two motors: the first one gets its zero too", told(writes(from), from))
  end
  w.restore()

  -- The same, and not one try of its zero arrives: the zero of the first motor must not keep it turning.
  start(2, 1)
  throttle(20)
  run(2 * SECOND)
  w.mute[WRITE] = true
  stop[2]()
  from = w.cycle
  if stop[1] ~= "0 %" then
    assert(run(5 * SECOND, function() return w.queue.currentMessage and w.queue.currentMessage.command == WRITE
      and w.queue.currentMessage.payload[1] == 0 end), "no zero for the first motor")
  end
  w.mute[WRITE] = nil
  run(3 * SECOND)
  check(turnedOn(from, 1) <= SECOND, stop[1] .. ", second of two motors, its zero lost: it stands within the second",
    turnedOn(from, 1) / SECOND)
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
  -- Switching off: the override counts as off only with the zeros queued. Until then the page goes on refreshing, with 0 %.
  local stopOverride, identity = find(w.page.onClose, "stopOverride"), ui.runtime.overrideIdentity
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
end
w.restore()

-- The flight controller is silent and its receiver stays on: after a while it is asked who it is, as behind any request that is
-- repeated in vain, and another one that answers ends the override.
start(1, 0)
throttle(20)
run(SECOND)
silentSwap(5 * SECOND)
local swapped = w.cycle
run(10 * SECOND)
check(not ui.inOverride, "another flight controller behind the same receiver: the override ends")
local toB = {}
for _, e in ipairs(writes(swapped)) do if e.at > swapped + 5 * SECOND then toB[#toB + 1] = e end end
check(#toB == 0, "another flight controller behind the same receiver: no value goes on reaching it", told(toB, swapped))
w.restore()

-- A held throttle while the answers are lost: refreshed within the second, so the motor does not run in bursts, and a value
-- changed meanwhile is the one that goes out.
start(1, 0)
throttle(20)
w.lost = true
local from = w.cycle
run(2 * SECOND)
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

finish()
