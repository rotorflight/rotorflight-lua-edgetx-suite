-- A servo or mixer override of a setup page ends by itself three seconds after the radio falls silent, where the firmware can do
-- that, and stays as it was where it cannot. On the real dashboard with the real tool, all five pages that use
-- app/pages/lib/live_override.lua, on a scripted flight controller that keeps the overrides as the firmware does:
--   master (msp.c, since rotorflight-firmware#541): 191 takes 3 or 5 bytes, 196 takes 2 or 4, any other length is refused; the
--     two bytes more are a time in ms, 500 to 30000, after which the override is off.
--   4.6.0, and the builds with API 12.10 before that: 191 takes what is there and ignores the rest, 196 takes 2 bytes only.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_override_lapses.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("override lapses")

local SERVOS = 196
local function trim(key) return function(ui) ui.config[key] = ui.config[key] + 1 end end
local function servo(ui) ui.config.mid = ui.config.mid + 1 end
-- The page, its command, the inputs it holds, what holds them, how a value is changed, and the write that carries it.
local PAGES = {
  { id = "setup_mixer_trims_page", inputs = { 1, 2, 3, 4 }, on = 0, change = trim("swash_trim_0"), live = MIXER },
  { id = "setup_mixer_tail_page", inputs = { 3 }, on = 0, change = trim("tail_center_trim"), live = MIXER },
  { id = "setup_mixer_swashgeometry_page", inputs = { 1, 2, 3, 4 }, on = 2502, change = trim("swash_phase"), live = MIXER },
  { id = "setup_servos_pwm_page", on = 0, change = servo, live = 213 },
  { id = "setup_servos_bus_page", on = 0, change = servo, live = 213 },
}

-- The clock is the test's own: a pass takes `spacing` ticks of 10 ms, and time can go on without a pass.
local clock, spacing = 0, 10
-- The flight controller: what it holds, how long an answer is on its way, and which one is lost.
local board

local function world(page, firmware, rtt)
  newWorld()
  local ticks, last = _G.getTime, nil
  clock = ticks()
  last = clock
  spacing = 10
  _G.getTime = function()
    local now = ticks()
    if now ~= last then clock, last = clock + spacing, now end
    return clock
  end
  board = { held = {}, on = 0, off = 0, live = 0, refused = 0, timed = 0, rtt = 0, waiting = {}, gap = 0 }
  local answer, push, refused = FC.dynamicReply, Stubs.pushFrame, false
  local function hold(index, value, ms)
    if value == 2001 or value == 2501 then board.held[index] = nil
    else board.held[index] = { value = value, till = ms and clock + math.max(500, math.min(30000, ms)) / 10 } end
  end
  FC.dynamicReply = function(cmd, data)
    local reply = answer(cmd, data)
    refused = false
    if cmd == page.live then
      board.live = board.live + 1
      board.lastLive = clock
    end
    if cmd ~= OVERRIDE and cmd ~= SERVOS then return reply end
    local at = cmd == OVERRIDE and 2 or 1
    local long, value = #data == at + 3, data[at] + data[at + 1] * 256
    if firmware == "master" and #data ~= at + 1 and not long or firmware ~= "master" and cmd == SERVOS and #data ~= 2 then
      refused, board.refused = true, board.refused + 1
      return {}
    end
    local ms = firmware == "master" and long and data[at + 2] + data[at + 3] * 256 or nil
    if value == 2001 or value == 2501 then board.off = board.off + 1
    else
      board.on = board.on + 1
      if ms then board.timed = board.timed + 1 end
    end
    if cmd == OVERRIDE then hold(data[1], value, ms) else for i = 0, 7 do hold(i, value, ms) end end
    return {}
  end
  Stubs.pushFrame = function(command, frame)
    if command ~= 0x7B then return push(command, frame) end
    if refused then frame[3] = frame[3] | 0x80 end
    if board.loseNext then board.loseNext = nil return end
    if board.rtt == 0 then return push(command, frame) end
    board.waiting[#board.waiting + 1] = { at = clock + board.rtt, frame = frame }
  end
  board.arrive = function()
    while board.waiting[1] and board.waiting[1].at <= clock do push(0x7B, table.remove(board.waiting, 1).frame) end
  end
  reopenPage(page.id, true)
  run(60)
  board.push, board.rtt = push, rtt or 0
end

local function done() Stubs.pushFrame = board.push end

-- Are all the page's outputs held, by the flight controller's own clock?
local function held(page)
  for _, index in ipairs(page.inputs or { 0, 1, 2, 3, 4, 5, 6, 7 }) do
    local hold = board.held[index]
    if not hold or hold.value ~= page.on or hold.till and clock >= hold.till then return false end
  end
  return true
end
local function anyHeld()
  for _, hold in pairs(board.held) do
    if not hold.till or clock < hold.till then return true end
  end
  return false
end

local function step(n, each)
  for i = 1, n do
    board.arrive()
    pass()
    if each and each(i) then return i end
  end
end

local function isOn() return find(w.page.getHeaderActions, "overrideActive")() end
local function press()
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  step(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  if yes then yes() end
end
local function switchOn(page)
  press()
  return step(math.ceil(600 / spacing), function() return isOn() and held(page) end) ~= nil
end
-- With the page's own way to ask for a new layout, which it keeps from here.
local function view() return (w.page.getViewState(find(w.page.onSave, "ui").runtime.requestRebuild, nil)) end
local function secondsOf(n) return math.ceil(n * 100 / spacing) end

for _, page in ipairs(PAGES) do
  -- Held for as long as the page is there, and let go when the radio is not: switched off, out of range, or its script ended.
  world(page, "master")
  check(switchOn(page), page.id .. ": the override goes on (control)")
  local lost = step(secondsOf(12), function() return not held(page) or not isOn() end)
  check(lost == nil, page.id .. ": it is held for as long as the page is open", lost and lost * spacing / 100)
  clock = clock + 170
  check(anyHeld() or board.timed == 0, page.id .. ": and not let go before its time (control)")
  clock = clock + 131
  check(not anyHeld(), page.id .. ": three seconds after the radio has fallen silent nothing is held")
  done()

  -- Firmware that has no such time: as before, one write each, which stays. The flight controller then holds it for good.
  world(page, "4.6.0")
  check(switchOn(page), page.id .. ", 4.6.0: the override goes on")
  local on = board.on
  lost = step(secondsOf(12), function() return not held(page) or not isOn() end)
  check(lost == nil, page.id .. ", 4.6.0: it is held for as long as the page is open", lost)
  check(on == #(page.inputs or { 1 }) and board.on == on, page.id .. ", 4.6.0: by one write for each input", board.on)
  clock = clock + 60000
  check(held(page), page.id .. ", 4.6.0: and stays without the radio, as this firmware cannot do otherwise (control)")
  press()
  step(40)
  check(not anyHeld() and not isOn(), page.id .. ", 4.6.0: * switches it off")
  done()

  -- Switched off: a renewal on its way does not switch it on again.
  world(page, "master", 20)
  local bad
  for at = 0, 11 do
    switchOn(page)
    step(at)
    press()
    step(30)
    local after = board.on
    step(20)
    if anyHeld() or isOn() or board.on ~= after then bad = at break end
  end
  check(bad == nil, page.id .. ": switched off at any time, it is off and stays off", bad)
  done()

  -- The link is up and the flight controller does not answer any more.
  world(page, "master")
  switchOn(page)
  step(5)
  w.mute[OVERRIDE], w.mute[SERVOS] = true, true
  local ended = step(secondsOf(6), function() return not isOn() end)
  check(ended and ended * spacing <= 350, page.id .. ": not answered for three seconds, the page says that it is off", ended)
  check(view() == "notice", page.id .. ": and it is said")
  step(secondsOf(1))
  check(not anyHeld(), page.id .. ": and it is, by itself")
  w.mute = {}
  local after = board.on
  step(secondsOf(8))
  check(board.on == after and not anyHeld(), page.id .. ": and it does not come back by itself", board.on - after)
  done()

  -- The page stands still, as it does under a dialog of the radio: the flight controller has let go meanwhile, and the outputs
  -- must not be moved unasked behind it.
  world(page, "master")
  switchOn(page)
  step(5)
  clock = clock + 500
  after = board.on
  step(secondsOf(3))
  check(board.on == after and not isOn() and not anyHeld(), page.id .. ": behind five seconds without a pass it is off and stays off")
  check(view() == "notice", page.id .. ": and that is said as well")
  done()

  -- A value is turned all the time: it goes out, and the outputs stay held.
  for _, rtt in ipairs({ 0, 25 }) do
    world(page, "master", rtt)
    switchOn(page)
    local ui, longest = find(w.page.onSave, "ui"), 0
    local lastLive, sent = clock, board.live
    lost = step(secondsOf(12), function(i)
      -- Swash Geometry sends four records for a value, and Tail sends a value only once it has been left alone for half a second.
      if page.id ~= "setup_mixer_tail_page" or i % 12 == 1 then page.change(ui) end
      ui.dirty = true
      if board.live > sent then
        longest, lastLive, sent = math.max(longest, clock - lastLive), clock, board.live
      end
      return not held(page) or not isOn()
    end)
    check(lost == nil, page.id .. ": held while a value is turned, answers after " .. rtt * 10 .. " ms", lost)
    check(sent > 0 and longest <= (page.id == "setup_mixer_swashgeometry_page" and 450 or 250), page.id .. ": and what is turned is seen, answers after " .. rtt * 10 .. " ms",
      longest / 100 .. " s at most, " .. sent .. " writes")
    done()
  end

  -- One answer is lost, at any moment of a second and a half.
  local fell
  world(page, "master", 10)
  switchOn(page)
  local ui = find(w.page.onSave, "ui")
  for at = 0, 14 do
    page.change(ui)
    ui.dirty = true
    board.loseNext = true
    if step(37 + at, function() return not held(page) or not isOn() end) then fell = at break end
  end
  done()
  check(fell == nil, page.id .. ": one lost answer does not end it", fell)

  -- Save.
  world(page, "master", 10)
  switchOn(page)
  ui = find(w.page.onSave, "ui")
  page.change(ui)
  ui.dirty = true
  save()
  lost = step(secondsOf(8), function() return not held(page) or not isOn() end)
  check(lost == nil and not ui.dirty, page.id .. ": held through a Save, which is stored", lost)
  -- Back without anything left to save.
  w.page.onClose()
  step(30)
  check(not anyHeld(), page.id .. ": let go when the page is left")
  after = board.on
  step(30)
  check(board.on == after, page.id .. ": and not renewed behind that")
  done()
end

-- The radio takes no frame of a request from the one numbered `board.refuse` on.
local function refusing()
  local take, frame = Stubs.onPush, 0
  Stubs.onPush = function(kind, p)
    frame = (p[3] & 0x10) ~= 0 and 1 or frame + 1
    if board.refuse and frame >= board.refuse then return false end
    return take(kind, p)
  end
end
-- A renewal is answered so late that it has been sent a second time, and the radio has not taken all of that yet. Behind a pause
-- longer than the override lasts, the rest must not go out with the next message: it would hold the outputs again, unasked.
for _, page in ipairs(PAGES) do
  for frame = 1, 2 do
    local name = page.id .. ": a second send refused from frame " .. frame .. " on"
    world(page, "master")
    refusing()
    switchOn(page)
    step(5)
    local override = find(w.page.onSave, "ui").override
    board.rtt = 65
    local function renewal() return w.queue.currentMessage == override.out and w.queue.retryCount or 0 end
    local again = step(60, function()
      if renewal() == 1 then board.refuse = frame end
      return renewal() == 2
    end)
    local waits = w.queue.common.txPending()
    check(again and waits and step(3, function() return renewal() == 0 end), name .. ", the late answer ends the renewal (control)", again)
    clock = clock + 500
    board.refuse, board.rtt = nil, 0
    local on, moved = board.on, nil
    step(secondsOf(3), function() moved = moved or anyHeld() end)
    check(board.on == on and not moved and not isOn(), name .. ", nothing is held again behind a pause", board.on - on)
    done()
  end
end
-- A release ended by a late answer to an older request, while the radio has not taken it: it stays in the transmit buffer and goes
-- out with the next message. The outputs would stay held without it where the firmware knows no time.
for _, page in ipairs({ PAGES[2], PAGES[4] }) do
  world(page, "4.6.0")
  refusing()
  local older
  local deliver = Stubs.pushFrame
  Stubs.pushFrame = function(command, frame)
    local current = w.queue.currentMessage
    if command == 0x7B and current and (current.command == OVERRIDE or current.command == SERVOS) then older = { table.unpack(frame) } end
    return deliver(command, frame)
  end
  switchOn(page)
  step(5)
  board.refuse = 1
  press()
  step(20, w.queue.common.txPending)
  local release = w.queue.currentMessage
  board.push(0x7B, older)
  step(2)
  check(release and w.queue.currentMessage ~= release and held(page) and not isOn(), page.id .. ", 4.6.0: a release ended before the radio has taken it (control)")
  board.refuse = nil
  w.queue:add({ command = 101 })
  step(5)
  check(not anyHeld(), page.id .. ", 4.6.0: it goes out with the next message")
  done()
end

-- The same with the first ON where the firmware knows a time: it is not taken for confirmed, and goes out once more.
-- `stopped`: the pass ends at the instruction limit as its bytes are handed over, before the queue has noted when it was sent.
for at = 1, 4 do
  local page, stopped = PAGES[at < 3 and 2 or 4], at % 2 == 0
  local name = page.id .. (stopped and ", stopped as it is handed over" or "")
  world(page, "master")
  refusing()
  local older
  local deliver = Stubs.pushFrame
  Stubs.pushFrame = function(command, frame)
    local current = w.queue.currentMessage
    if command == 0x7B and current and (current.command == OVERRIDE or current.command == SERVOS) then older = { table.unpack(frame) } end
    return deliver(command, frame)
  end
  switchOn(page)
  press()
  step(20)
  local long, send, on = page.live == MIXER and 5 or 4, w.queue.common.sendRequest, nil
  w.queue.common.sendRequest = function(command, payload, opts)
    local at = #payload - 3
    if on or #payload ~= long or payload[at] + payload[at + 1] * 256 ~= page.on then return send(command, payload, opts) end
    board.refuse, on = 1, w.queue.currentMessage
    local taken = send(command, payload, opts)
    if stopped then error("CPU limit", 0) end
    return taken
  end
  press()
  step(20, function() return on ~= nil end)
  local waits = w.queue.common.txPending()
  older[3] = older[3] & 0x7F -- not the refusal of the question
  board.push(0x7B, older)
  step(2)
  local override = find(w.page.onSave, "ui").override
  check(on and waits and (on.__sentAt == nil) == stopped and w.queue.currentMessage ~= on and not anyHeld(), name .. ": the first ON ended before the radio has taken it (control)")
  check(not override:confirmed(), name .. ": it is not taken for confirmed")
  board.refuse = nil
  local early
  local held = step(secondsOf(3), function()
    if override:confirmed() and not held(page) then early = true end
    return override:confirmed() and held(page)
  end)
  check(held and not early, name .. ": it goes out once more, and is confirmed then", held)
  done()
end

-- A pass can be stopped anywhere by the radio's instruction limit. Stopped at each line of a renewal in turn, the outputs stay
-- held; stopped at each line of the end, the next pass ends it, says so and leaves nothing held.
local function stoppedAt(line, fn)
  local n = 0
  pcall(function()
    debug.sethook(function() n = n + 1 if n == line then error("CPU limit", 0) end end, "l")
    fn()
    debug.sethook()
  end)
  debug.sethook()
  return n >= line
end
for _, page in ipairs({ PAGES[1], PAGES[4] }) do
  world(page, "master")
  switchOn(page)
  local override = find(w.page.onSave, "ui").override
  local lines, bad = 0, nil
  for line = 1, 400 do
    -- One is due: older than a third of its time, and nothing on its way.
    assert(step(200, function()
      local at = 0
      for i = 1, #override.inputs do if clock / 100 - (override.held[i] or 0) >= 0.9 then at = i end end
      return at > 0 and w.queue:isProcessed()
    end), "never due")
    clock = clock + 15
    if not stoppedAt(line, function() override:live() end) then break end
    lines = line
    if step(12, function() return not held(page) or not isOn() end) then bad = line break end
  end
  check(lines > 20 and bad == nil, page.id .. ": held where a renewal is stopped at any of its lines", bad or lines)

  lines, bad = 0, nil
  for line = 1, 400 do
    if not isOn() then
      if not switchOn(page) then bad = "not on again behind line " .. line break end
      step(3)
      if view() == "notice" then bad = "on, and the page still says that it has ended" break end
      override = find(w.page.onSave, "ui").override
    end
    clock = clock + 500
    local reached = stoppedAt(line, function() override:isOn() end)
    local drawn = Stubs.lvgl.trees
    step(12)
    if isOn() or anyHeld() or not override.ended or Stubs.lvgl.trees == drawn then bad = line break end
    if not reached then break end
    lines = line
  end
  check(lines > 20 and bad == nil, page.id .. ": ended where that is stopped at any of its lines", bad or lines)
  done()
end

-- Switched off, and the pass is stopped at each line of that in turn: it is off for good, and no input is held again behind it.
for _, page in ipairs({ PAGES[1], PAGES[4] }) do
  world(page, "master")
  local lines, bad = 0, nil
  for line = 1, 400 do
    if not switchOn(page) then bad = "not on again behind line " .. line break end
    step(7)
    local offBefore = board.off
    local override = find(w.page.onSave, "ui").override
    -- Yes to "switch it off?", as the pilot gives it.
    w.confirm = nil
    w.page.onStar({ requestRebuild = function() end })
    step(2)
    local reached = stoppedAt(line, assert(w.confirm and (w.confirm.confirm or w.confirm.onConfirm), "not asked"))
    local drawn = Stubs.lvgl.trees
    step(3)
    local on = board.on
    step(25)
    if reached and isOn() and board.off == offBefore then -- stopped before it had begun: nothing has gone out
      override:disable(w.queue)
      step(12)
    elseif isOn() or anyHeld() or board.on ~= on or override.ended or Stubs.lvgl.trees == drawn then bad = line break end
    if not reached then break end
    lines = line
  end
  check(lines > 20 and bad == nil, page.id .. ": switched off where that is stopped at any of its lines", bad or lines)
  done()

  -- "Switch it off?" is answered with Yes only after it has ended by itself: that must not switch it on.
  world(page, "master")
  switchOn(page)
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  step(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  w.mute[OVERRIDE], w.mute[SERVOS] = true, true
  step(secondsOf(5))
  w.mute = {}
  check(yes and not isOn(), page.id .. ": ended while it is asked whether to switch it off (control)")
  local on = board.on
  yes()
  step(60)
  check(board.on == on and not isOn() and not anyHeld(), page.id .. ": and Yes does not switch it on again", board.on - on)
  done()

  -- The first answer, which says what the firmware can do, is lost.
  world(page, "master", 20)
  local answer, once = FC.dynamicReply, true
  FC.dynamicReply = function(cmd, data)
    local reply = answer(cmd, data)
    if once and (cmd == OVERRIDE or cmd == SERVOS) then once, board.loseNext = false, true end
    return reply
  end
  check(switchOn(page), page.id .. ": it goes on behind a lost first answer")
  check(step(secondsOf(12), function() return not held(page) or not isOn() end) == nil, page.id .. ": and stays on")
  done()
end

-- The page shows the override as on once the flight controller has acknowledged it for every input, and not before.
local function shown()
  local found = false
  local function look(node)
    if type(node) ~= "table" or found then return end
    if type(node.text) == "string" and string.sub(node.text, -2) == " *" then found = true return end
    for _, child in pairs(node) do look(child) end
  end
  look(Stubs.lvgl.trees[#Stubs.lvgl.trees])
  return found
end
for _, page in ipairs(PAGES) do
  for _, firmware in ipairs({ "master", "4.6.0" }) do
    local name = page.id .. ", " .. firmware
    world(page, firmware, 40)
    local ui = find(w.page.onSave, "ui")
    press()
    local early, live
    local seen = step(100, function()
      if shown() and not held(page) then early = true end
      -- Changed while it is being switched on: that value waits, too.
      if isOn() and not live then page.change(ui) ui.dirty = true live = board.live end
      if live and board.live > live and not shown() then early = true end
      return shown()
    end)
    check(seen and not early, name .. ": shown as on once it is, and nothing goes live before", seen)
    check(live and step(60, function() return board.live > live end), name .. ": then the change goes out")
    done()

    -- The question whether the firmware lets it end is answered, the override itself is not.
    world(page, firmware)
    local answer = FC.dynamicReply
    FC.dynamicReply = function(cmd, data)
      local reply = answer(cmd, data)
      if board.on > 0 and (cmd == OVERRIDE or cmd == SERVOS) then board.loseNext = true end
      return reply
    end
    press()
    early = nil
    local told = step(150, function()
      if shown() then early = true end
      return view() == "notice"
    end)
    check(told and not early and not isOn(), name .. ": not acknowledged, it is never shown as on, and that is said", told)
    step(100)
    check(not anyHeld(), name .. ": and it is released, as it may have been taken")
    done()

    -- Nor is the question.
    world(page, firmware)
    w.mute[OVERRIDE], w.mute[SERVOS] = true, true
    press()
    told = step(150, function() return view() == "notice" end)
    check(told and not isOn() and board.on == 0, name .. ": the question not answered, it is not switched on, and that is said", told)
    w.mute = {}
    step(40)
    check(switchOn(page) and step(30, shown) and view() ~= "notice", name .. ": and it can be switched on again, which the page shows")
    done()
  end
end

-- The answer that confirms it is handled, and the pass is stopped at each line of that in turn: the queue hands it in again, and
-- the page shows the override as on.
do
  local page, lines, bad = PAGES[4], 0, nil
  world(page, "master")
  for line = 1, 200 do
    if isOn() then press() step(20) end
    press()
    local function current()
      local message = w.queue.currentMessage
      return message and message.command == SERVOS and #message.payload == 4 and message.payload[1] == 0 and message.__sentAt and message
    end
    board.rtt = 60
    if not step(80, function() return current() end) then bad = "no answer to stop at line " .. line break end
    step(3) -- the layout the start asked for is drawn, so nothing but the answer asks for the next one
    local message = current()
    if not message then bad = "answered before it could be stopped at line " .. line break end
    local reached = stoppedAt(line, function() message.processReply(message, {}) end)
    step(2)
    board.rtt = 0
    if not step(30, shown) then bad = line break end
    if not reached then break end
    lines = line
  end
  check(lines > 5 and bad == nil, page.id .. ": shown as on where the answer is stopped at any of its lines", bad or lines)
  done()
end

-- Something comes between the write and its answer: the queue is emptied, twice in one pass as the runtime does it for an armed
-- model, or the link is away for a moment. On firmware that holds for good, nothing may stay held behind a page that says "off".
for _, page in ipairs({ PAGES[1], PAGES[4] }) do
  for _, between in ipairs({ "queue", "link" }) do
    for _, passes in ipairs(between == "queue" and { 1 } or { 1, 4, 12 }) do
      world(page, "4.6.0")
      board.rtt = 80
      press()
      local taken = step(120, function() return board.on > 0 end)
      if between == "queue" then
        w.queue:clear()
        w.queue:clear()
      else
        w.linkDown = true
        w.forget()
        step(passes)
        w.linkDown = false
      end
      board.rtt = 0
      step(250)
      local open = pageOpen() and samePage()
      local on = open and isOn()
      check(taken and (on and shown() and held(page) or not on and not anyHeld()),
        page.id .. ": " .. between .. " for " .. passes .. " passes before the answer: held and shown, or neither",
        "taken " .. tostring(taken) .. ", page " .. tostring(open) .. ", on " .. tostring(on) .. ", held " .. tostring(anyHeld()))
      done()
    end
  end
end

-- While the model is armed nothing that is queued goes out. An override is not given up then: its release would be lost.
do
  local page = PAGES[4]
  world(page, "4.6.0")
  switchOn(page)
  local state, off = Msp().getState(), board.off
  state.lastArmed = true
  check(isOn() and w.queue:isProcessed(), page.id .. ": armed, it is not taken for ended, and no release is put in")
  state.lastArmed = false
  step(10)
  check(isOn() and board.off == off, page.id .. ": and it goes on behind that")
  press()
  step(20)
  check(not isOn() and not anyHeld(), page.id .. ": where * lets go")
  done()
end

-- The time between two passes is not the same on every radio. With one a second the four inputs of a mixer page cannot be
-- renewed in time any more; that page then ends its override and says so.
for _, page in ipairs({ PAGES[1], PAGES[4] }) do
  for _, ticks in ipairs({ 2, 20, 35, 60, not page.inputs and 100 or nil }) do
    world(page, "master")
    spacing = ticks
    local on = switchOn(page)
    local lost = step(secondsOf(12), function() return not held(page) or not isOn() end)
    check(on and lost == nil, page.id .. ": held with a pass every " .. ticks * 10 .. " ms", on and lost)
    done()
  end
end
finish()
