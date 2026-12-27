-- What the Modes and Adjustments pages take for a channel's value: the one the flight controller gets, asked with
-- MSP_RC, and never an old one. Run from the repository root under lua5.3.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end
local World = dofile("bin/setup/channel_pages_world.lua")
local openModes, openAdjustments, RC = World.openModes, World.openAdjustments, World.RC

local function button(h, text) return h.find(function(c) return c.type == "button" and c.text == text end)[1] end
local function mayPress(node) return node.active == nil or node.active() == true end
-- The live values on the page as it stands, without building it anew: what is still drawn is what the pilot reads.
local function live(h)
  for _, node in ipairs(h.scene or {}) do
    local text = node.type == "label" and tostring(node.text)
    if text and (text == "--" or string.find(text, "^%d+us")) then return text end
  end
  return "no live value on the page"
end
local function window(payload, at)
  local function us(byte) return 1500 + 5 * (byte < 128 and byte or byte - 256) end
  return us(payload[at]), us(payload[at + 1])
end
local PAGES = {
  Modes = function(received)
    local h = openModes({ { 0, 0, 40, 80 } })
    if received then h.received = received end
    return h
  end,
  Adjustments = function(received)
    local h = openAdjustments({ { 14, 0, 1, 0 } })
    if received then h.received = received end
    return h
  end
}

-- The mixer's value at ON, then what the flight controller gets at ON and at OFF. "plain" is the control: there the
-- mixer's value does as well. The others are outputs and links that change it.
local CASES = {
  { "plain", 1024, 2012, 988 },
  { "turned round in the outputs", 1024, 988, 2012 },
  { "turned round, over ExpressLRS", 1024, 1000, 2000 },
  { "end points at 60 %, CH5 over ExpressLRS", 614, 2000, 1000 },
  { "end points at 60 %, turned round, CH5 over ExpressLRS", 614, 1000, 2000 },
  { "end points at 60 % behind the mixer", 1024, 1807, 1193 },
  { "a mix of 120 %", 1229, 2012, 988 },
  { "a module that sends 1850 at full travel", 1024, 1850, 1150 }
}
for page, openPage in pairs(PAGES) do
  for _, case in ipairs(CASES) do
    local name, mixed, on, off = page .. ", " .. case[1], case[2], case[3], case[4]
    local h = openPage()
    h.stands(6, mixed, on); h.run()
    equal(string.match(tostring(live(h)), "^%d+"), tostring(on), name .. ": shown at ON")
    button(h, "Set").press()
    h.save()
    local payload = h.writes[1] and h.writes[1].payload
    equal(payload ~= nil, true, name .. ": Set is written")
    if payload then
      local low, high = window(payload, 4)
      equal(on >= low and on < high, true, name .. ": the window holds ON")
      equal(off >= low and off < high, false, name .. ": and not OFF")
    end
    h.stands(6, -mixed, off); h.run()
    equal(live(h), off .. "us", name .. ": shown at OFF, without the mark")
  end
end

-- The start of a range belongs to it, its end does not (rotorflight-firmware fc/rc_modes.h). ExpressLRS sends 2000.
for _, edge in ipairs({ { 1700, "1700us *" }, { 1999, "1999us *" }, { 2000, "2000us" }, { 1699, "1699us" } }) do
  local h = openModes({ { 0, 0, 40, 100 } })
  h.stands(6, 0, edge[1]); h.run()
  h.build()
  equal(live(h), edge[2], "Modes, a range from 1700 to 2000 at " .. edge[1])
end

for _, edge in ipairs({ { 1700, true }, { 1995, true }, { 2000, false }, { 1699, false } }) do
  -- The enable range of the slot from 1700 to 2000; a slot that is switched on names its output, else "-".
  local h = openAdjustments({ { 14, 0, 1, 0 } })
  local fields = h.find(function(c) return c.type == "numberEdit" end)
  fields[2].set(400); fields[1].set(340)
  h.stands(6, 0, edge[1]); h.run()
  local on = #h.find(function(c) return c.type == "label" and string.find(tostring(c.text), "%d%*$") end) > 0
  equal(on, edge[2], "Adjustments, an enable range from 1700 to 2000 at " .. edge[1])
end

for page, openPage in pairs(PAGES) do
  -- Before the first answer, without answers, and with too few channels.
  do
    local h = openPage()
    h.received = { 1500, 1500, 1500, 1500, 1000 }; h.wait(3)
    equal(live(h), "--", page .. ", no AUX channel in the answer: nothing shown")
    equal(mayPress(button(h, "Set")), false, page .. ", no AUX channel in the answer: Set is off")
    h.received = { 1500, 1500, 1500, 1500, 1000, 1700 }; h.run()
    equal(string.match(tostring(live(h)), "^%d+us"), "1700us", page .. ", it comes with the channel")
    equal(mayPress(button(h, "Set")), true, page .. ", and so does Set")
    h.silent = true; h.wait(3)
    equal(live(h), "--", page .. ", answers stay out: nothing shown")
    equal(mayPress(button(h, "Set")), false, page .. ", answers stay out: Set is off")
    button(h, "Set").press()
    equal(h.page.hasUnsavedChanges(), false, page .. ", answers stay out: a press on Set changes nothing")
    local _, _, _, dismiss = h.page.getViewState(function() end)
    if dismiss then dismiss() end
    equal(h.page.getViewState(function() end), nil, page .. ", answers stay out: the page has not failed")
    h.silent = false; h.wait(3)
    equal(string.match(tostring(live(h)), "^%d+us"), "1700us", page .. ", and it comes back")
  end
  -- A link that was lost takes the value with it, at once.
  do
    local h = openPage()
    h.stands(6, 1024, 2012); h.run()
    h.state.lastConnected = false
    h.pass()
    h.build()
    equal(live(h), "--", page .. ", without a link: nothing shown")
    equal(h.commandsWaiting(RC), 0, page .. ", without a link: nothing asked")
  end
  -- Armed, as the host does it (ui/home.lua): the page is built once more, with the last value a moment old and the
  -- runtime not knowing yet, and is not woken again until the model is disarmed.
  do
    local h = openPage()
    h.stands(6, 1024, 2012); h.run()
    local children = {}
    h.page.build({ children = children, x = 0, y = 0, w = 780, h = 400, armed = true, requestRebuild = function() end })
    h.scene = children
    equal(live(h), "--", page .. ", armed: nothing shown")
    local set
    for _, node in ipairs(children) do if node.type == "button" and node.text == "Set" then set = set or node end end
    equal(mayPress(set), false, page .. ", armed: Set is off")
    h.state.lastArmed = true; h.drop()
    local asked = h.asked
    h.wait(3)
    equal(h.asked, asked, page .. ", armed: nothing asked")
    h.state.lastArmed = false; h.run()
    equal(string.match(tostring(live(h)), "^%d+us"), "2012us", page .. ", disarmed: shown again")
    -- Armed for a moment only: the page is built once armed and once more before the runtime knows of the disarm.
    h.state.lastArmed = true; h.build(); h.build(); h.state.lastArmed = false
    h.run()
    equal(string.match(tostring(live(h)), "^%d+us"), "2012us", page .. ", armed for a moment: shown again")
  end
  -- While a save runs: nothing is asked between its writes, and no old value stands there.
  do
    local h = openPage()
    h.stands(6, 1024, 2012); h.run()
    button(h, "Set").press()
    equal(h.startSave(), true, page .. ", the save starts")
    h.wait(3)
    equal(live(h), "--", page .. ", during a save: nothing shown")
    equal(mayPress(button(h, "Set")), false, page .. ", during a save: Set is off")
    h.finishSave()
    local between, first, last = 0, nil, nil
    for i, command in ipairs(h.order) do
      if command == World.SET_MODE or command == World.SET_ADJUSTMENT then first = first or i end
      if command == World.EEPROM then last = i end
    end
    for i = first or 1, last or 0 do if h.order[i] == RC then between = between + 1 end end
    equal(between, 0, page .. ", during a save: nothing asked between its writes")
    equal(h.eeprom, 1, page .. ", the save is stored")
    h.run()
    equal(string.match(tostring(live(h)), "^%d+us"), "2012us", page .. ", behind the save: shown again")
  end
  -- Save pressed while a question is out: it goes through behind the answer, and also where that never comes.
  for _, silent in ipairs({ false, true }) do
    local h = openPage()
    h.stands(6, 1024, 2012); h.run()
    button(h, "Set").press()
    local tries = 0
    while h.commandsWaiting(RC) == 0 and tries < 20 do
      tries = tries + 1
      World.setTicks(getTime() + 30); h.page.wakeup({ requestRebuild = function() end })
    end
    equal(h.commandsWaiting(RC), 1, page .. ", a question is out")
    h.silent = silent
    equal(h.save(), true, page .. ", Save starts behind it")
    h.silent = false; h.wait(3)
    equal(#h.writes, 1, page .. ", Save behind a question, answered " .. tostring(not silent) .. ": written")
    equal(h.eeprom, 1, page .. ", Save behind a question, answered " .. tostring(not silent) .. ": stored")
  end
  -- The page is left and opened again.
  do
    local h = openPage()
    h.close()
    equal(h.commandsWaiting(RC), 0, page .. ", left: no question stays")
    h.stands(6, -1024, 988); h.run()
    equal(string.match(tostring(live(h)), "^%d+us"), "988us", page .. ", opened again: the new value")
  end
  -- Left with a question on its way, and opened again: the queue keeps the command back, and nothing may wait behind it.
  do
    local h = openPage()
    local tries = 0
    while h.commandsWaiting(RC) == 0 and tries < 20 do
      tries = tries + 1
      World.setTicks(getTime() + 30); h.page.wakeup({ requestRebuild = function() end })
    end
    h.queue.entries[h.queue.at].sent = true
    h.close()
    equal(h.commandsWaiting(RC), 0, page .. ", left with a question on its way: it is taken back")
    local early = false
    for _ = 1, 100 do
      h.answer()
      World.setTicks(getTime() + 5)
      h.page.wakeup({ requestRebuild = function() end })
      if h.commandsWaiting(RC) > 0 and getTime() / 100 < h.queue.quietUntil[RC] then early = true end
    end
    equal(early, false, page .. ", opened again: nothing asked while the command is kept back")
    h.run()
    equal(string.match(tostring(live(h)), "^%d+us"), "1500us", page .. ", opened again: then it is")
  end
  -- A pass stopped by the instruction limit at any place of the shared piece: the page goes on, one question at a time, and
  -- what it shows afterwards is the value of the flight controller.
  do
    local stops, wrong, most = 0, 0, 0
    for at = 1, 900, 7 do
      local h = openPage()
      h.stands(6, 1024, 2012)
      local hit = false
      local function stop()
        if not string.find(debug.getinfo(2, "S").source, "lib/fc_channels.lua", 1, true) then return debug.sethook(stop, "", 1) end
        debug.sethook()
        hit = true
        error(World.STOP, 0)
      end
      debug.sethook(stop, "", at * 40)
      for n = 1, 12 do
        if n == 9 then h.close() end
        h.pass(); most = math.max(most, h.commandsWaiting(RC))
        if hit then break end
      end
      debug.sethook()
      if hit then
        stops = stops + 1
        h.wait(5); h.wait(1)
        if string.match(tostring(live(h)), "^%d+us") ~= "2012us" then wrong = wrong + 1 end
      end
    end
    equal(stops > 40, true, page .. ", stopped passes: " .. stops)
    equal(wrong, 0, page .. ", stopped passes: the value is there afterwards")
    equal(most <= 1, true, page .. ", stopped passes: one question at a time")
  end
  -- The answers stay out, and the pass that takes the value off the page is stopped anywhere in the page's own code.
  do
    local stops, old = 0, 0
    for at = 1, 1500, 3 do
      local h = openPage()
      h.stands(6, 1024, 2012); h.run(); h.build()
      World.setTicks(getTime() + 250) -- the last answer is too old from here on
      local hit = false
      local function stop()
        if not string.find(debug.getinfo(2, "S").source, "@src/rfsuite/app/pages/", 1, true) then return debug.sethook(stop, "", 1) end
        debug.sethook()
        hit = true
        error(World.STOP, 0)
      end
      h.silent = true
      debug.sethook(stop, "", at)
      pcall(h.page.wakeup, { requestRebuild = function() h.wanted = true end })
      debug.sethook()
      if hit then
        stops = stops + 1
        h.wait(3)
        if live(h) ~= "--" then old = old + 1 end
      end
    end
    equal(stops > 40, true, page .. ", stopped while the value goes: " .. stops)
    equal(old, 0, page .. ", stopped while the value goes: nothing old stays drawn")
  end
  -- Closed twice, as the host does with a page it has closed already.
  do
    local h = openPage()
    h.page.onClose()
    equal(pcall(h.page.onClose), true, page .. ", closed twice")
  end
  -- How often it is asked, whatever the time between two passes. Never two at once, and the pause runs from the answer.
  for _, step in ipairs({ 2, 10, 20, 35, 60, 100 }) do
    local h = openPage()
    local before, start, most = h.asked or 0, getTime(), 0
    while getTime() - start < 1000 do
      h.answer()
      World.setTicks(getTime() + step)
      h.page.wakeup({ requestRebuild = function() end })
      most = math.max(most, h.commandsWaiting(RC))
    end
    local n = (h.asked or 0) - before
    equal(most <= 1, true, page .. ", passes of " .. step .. ": one question at a time")
    equal(n >= 9 and n <= 40, true, page .. ", passes of " .. step .. ": asked " .. n .. " times in ten seconds")
  end
end

-- The opening: the first answer comes with the page, and the steady questions begin once the page has stood for a moment. A page
-- that is measured or waited for as it opens is over then, and the pilot reads a value from the start.
for page, openPage in pairs(PAGES) do
  local h = openPage()
  h.close()
  h.stands(6, 1024, 2012)
  local asked, first, second, third, shown = h.asked or 0, nil, nil, nil, nil
  local start = getTime()
  while not third and getTime() - start < 1000 do
    h.answer()
    World.setTicks(getTime() + 10)
    h.page.wakeup({ requestRebuild = function() h.wanted = true end })
    if h.wanted then h.build() end
    local n = (h.asked or 0) - asked
    if n >= 1 then first = first or getTime() end
    if n >= 2 then second = second or getTime() end
    if n >= 3 then third = third or getTime() end
    if string.match(tostring(live(h)), "^%d+us") == "2012us" then shown = shown or getTime() end
  end
  equal(first ~= nil and first - start <= 100, true, page .. ", opened: asked within a second")
  equal(shown ~= nil and shown - start <= 100, true, page .. ", opened: a value within a second")
  equal(second ~= nil and second - first >= 120 and second - first <= 180, true, page .. ", opened: then it stands for a moment")
  equal(third ~= nil and third - second <= 60, true, page .. ", opened: and is asked steadily behind it")
end
-- On a link that takes 0.4 s for an answer the value stays on the page through that moment.
for page, openPage in pairs(PAGES) do
  local h = openPage()
  h.close()
  h.stands(6, 1024, 2012)
  local due, seen, gone = nil, false, 0
  local start = getTime()
  while getTime() - start < 800 do
    local out = h.commandsWaiting(RC) > 0
    if out and not due then due = getTime() + 40 end
    if not out or getTime() >= due then h.answer(); due = nil end
    World.setTicks(getTime() + 5)
    h.page.wakeup({ requestRebuild = function() h.wanted = true end })
    if h.wanted then h.build() end
    if string.match(tostring(live(h)), "^%d+us") == "2012us" then seen = true elseif seen then gone = gone + 1 end
  end
  equal(seen, true, page .. ", opened on a slow link: the value comes")
  equal(gone, 0, page .. ", opened on a slow link: and stays")
end
-- AUTO picked in that moment does not wait for its end, and the switch moved next is taken: behind the first answer, and with
-- the first question still out. On both channels of Adjustments too.
for _, case in ipairs({ { "Modes", 1 }, { "Adjustments, enable channel", 1 }, { "Adjustments, value channel", 2 } }) do
  for _, out in ipairs({ false, true }) do
    local label = "AUTO as the page opens, " .. case[1] .. (out and ", first question out" or "")
    local h = case[1] == "Modes" and openModes({ { 0, 0, 40, 80 } }) or openAdjustments({ { 14, 0, 1, 0 } })
    h.close()
    local before, tries = h.asked or 0, 0
    while tries < 50 and (out and h.commandsWaiting(RC) == 0 or not out and h.asked == before) do
      tries = tries + 1
      if out then
        if h.commandsWaiting(RC) == 0 then h.answer() end
        World.setTicks(getTime() + 10); h.page.wakeup({ requestRebuild = function() h.wanted = true end })
      else h.pass() end
    end
    h.pick("AUTO", case[2])
    local asked, start = h.asked or 0, getTime()
    if out then h.answer(); asked = h.asked end
    while h.asked == asked and getTime() - start < 1000 do h.pass() end
    equal(getTime() - start <= 60, true, label .. ": asked at once")
    h.run(); h.stands(9, 1024, 2000); h.run()
    equal(h.shown(case[2]), "AUX 4", label .. ": the switch is taken")
  end
end

-- AUTO --------------------------------------------------------------------------------------------
do
  -- The arm switch over ExpressLRS 4 moves CH5 and the arm flag on CH14 together: CH5 is the switch.
  local h = openModes({})
  h.press("+ Add"); h.pick("AUTO"); h.run()
  h.stands(6, 1024, 2000); h.received[15] = 2000; h.run()
  equal(h.shown(), "AUX 1", "AUTO: the switch and not the flag behind it")
end
do
  -- The switch was moved just before AUTO was picked, and the page still has the answer from before.
  local h = openModes({})
  h.press("+ Add"); h.run()
  h.stands(9, 1024, 2000)
  h.pick("AUTO")
  World.setTicks(getTime() + 16); h.page.wakeup({ requestRebuild = function() end }) -- a pass before the next answer
  h.run()
  equal(h.shown(), "AUTO", "AUTO: a switch moved before it was picked is not taken")
  h.stands(9, -1024, 1000); h.run()
  equal(h.shown(), "AUX 4", "AUTO: moved after it, it is")
end
do
  -- The answers stay out, and behind the gap every channel stands elsewhere: no switch was moved.
  local h = openModes({})
  h.press("+ Add"); h.pick("AUTO"); h.run()
  h.silent = true; h.wait(3)
  for i = 6, 18 do h.received[i] = 1000 end
  h.silent = false; h.wait(3)
  equal(h.shown(), "AUTO", "AUTO: a gap in the answers is no switch")
  h.stands(9, 1024, 2000); h.run()
  equal(h.shown(), "AUX 4", "AUTO: behind the gap the moved switch is taken")
end
-- One rule for the three places AUTO can be picked at.
for _, case in ipairs({ { "Modes", 1 }, { "Adjustments, enable channel", 1 }, { "Adjustments, value channel", 2 } }) do
  local modes, n = case[1] == "Modes", case[2]
  local function opened() return modes and openModes({ { 0, 0, 40, 80 }, { 1, 0, 40, 80 } }) or openAdjustments({ { 14, 0, 1, 0 }, { 15, 0, 1, 0 } }) end
  local function look(h, at) h.combo(modes and "Mode" or "Range", at) end
  local function askedNow(h)
    local tries = 0
    while h.commandsWaiting(RC) == 0 and tries < 100 do
      tries = tries + 1
      World.setTicks(getTime() + 5); h.page.wakeup({ requestRebuild = function() h.wanted = true end })
    end
    return h.commandsWaiting(RC) == 1
  end
  for _, step in ipairs({ 2, 10, 20, 35, 60, 100 }) do
    local label = "AUTO, " .. case[1] .. ", passes of " .. step
    local function passes(h, ticks)
      local start = getTime()
      while getTime() - start < ticks do
        h.answer()
        World.setTicks(getTime() + step)
        h.page.wakeup({ requestRebuild = function() h.wanted = true end })
        if h.wanted then h.build() end
      end
    end
    for _, wait in ipairs({ 0, 10 }) do
      -- A question is out as AUTO is picked, and its answer is of the time before: the switch was moved in between.
      local label = label .. ", picked " .. wait .. " ticks behind the question"
      local h = opened()
      equal(askedNow(h), true, label .. ": a question is out (control)")
      World.setTicks(getTime() + wait)
      h.pick("AUTO", n)
      h.answer()
      h.stands(9, 1024, 2000)
      passes(h, 300)
      equal(h.shown(n), "AUTO", label .. ": a switch moved before the pick is not taken from an answer still out")
      h.stands(9, -1024, 1000); passes(h, 300)
      equal(h.shown(n), "AUX 4", label .. ": moved after it, it is")
    end
    do
      -- Another range is shown while the answers stay out, and every channel stands elsewhere behind the gap.
      local h = opened()
      h.pick("AUTO", n); passes(h, 300)
      look(h, 2)
      h.silent = true; h.wait(3)
      for i = 6, 18 do h.received[i] = 1000 end
      h.silent = false; h.wait(3)
      look(h, 1); passes(h, 300)
      equal(h.shown(n), "AUTO", label .. ": a gap while another range is shown is no switch")
      h.stands(9, 1024, 2000); passes(h, 300)
      equal(h.shown(n), "AUX 4", label .. ": behind it the moved switch is taken")
    end
    for _, stay in ipairs({ 0, 30, 100, 300 }) do
      -- No gap: a switch was moved for the other range, however short that was shown.
      local label = label .. ", the other one shown for " .. stay
      local h = opened()
      look(h, 2); look(h, 1) -- Adjustments reads a range as it is shown first
      h.pick("AUTO", n); passes(h, 300)
      h.combo(modes and "Mode" or "Range", 2, true); passes(h, stay)
      h.stands(10, 1024, 2000); passes(h, stay)
      h.combo(modes and "Mode" or "Range", 1, true); passes(h, 300)
      equal(h.shown(n), "AUTO", label .. ": a switch moved while another range is shown is not taken")
      h.stands(9, 1024, 2000); passes(h, 300)
      equal(h.shown(n), "AUX 4", label .. ": the one moved in front of it is")
    end
  end
end
do
  -- 16 channels: AUX 12 and 13 are there to be picked and have no value.
  local received = {}
  for i = 1, 16 do received[i] = 1500 end
  local h = PAGES.Modes(received)
  h.run(); h.pick("AUX 11"); h.run()
  equal(live(h), "1500us", "16 channels: AUX 11 has a value")
  h.pick("AUX 12"); h.run()
  equal(live(h), "--", "16 channels: AUX 12 has none")
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
