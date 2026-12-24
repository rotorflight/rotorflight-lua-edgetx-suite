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
    local override = find(w.page.onSave, "ui").override
    local reached = stoppedAt(line, function() override:disable(w.queue) end)
    local drawn = Stubs.lvgl.trees
    step(3)
    local on = board.on
    step(25)
    if reached and line < 4 and isOn() then -- stopped before it had begun: nothing has gone out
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
