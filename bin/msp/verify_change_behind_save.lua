-- A change made behind a Save that is stored, but not over yet: behind "Continue" while the flight controller restarts, and
-- while the page reads back what was stored. Either the control refuses it at once, or it is a change like any other: it is
-- still on the page when all of that is over, counts as not saved, so Back asks about it, and the next Save stores it.
-- Every page whose Save restarts the flight controller and three that only read back, on the real dashboard with the real tool,
-- its pages, the pipeline and the queue, with a scripted board. Offline, from the repository root:
--   lua5.3 bin/msp/verify_change_behind_save.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("change behind a stored save")

local PAGES = { "setup_ports_page", "setup_configuration_page", "setup_gps_page", "setup_radio_config_page",
  "setup_esc_motors_throttle_page", "setup_esc_motors_rpm_page", "setup_alignment_page",
  "setup_mixer_swashgeometry_page", "setup_controls_failsafe_page", "flight_tuning_governor_page" }
local ONLY_READ_BACK = { setup_mixer_swashgeometry_page = true, setup_controls_failsafe_page = true, flight_tuning_governor_page = true }

local function controls()
  local ctx = { children = {}, x = 0, y = 0, w = 760, h = 380, i18n = w.state.i18n, menu = w.state.menu, requestRebuild = function() end }
  w.page.build(ctx)
  local list = {}
  for _, node in ipairs(ctx.children) do
    if node.set and node.get and (type(node.get()) == "number" or type(node.get()) == "boolean") then list[#list + 1] = node end
  end
  return list
end
-- The control's next value; nil where it has none.
local function other(node)
  local now = node.get()
  if type(now) == "boolean" then return not now end
  local low, high = node.min or 1, node.max or (node.values and #node.values) or now
  if type(low) ~= "number" or type(high) ~= "number" then return nil end
  if now < high then return now + 1 elseif now > low then return now - 1 end
end
-- Moves the n-th control that takes another value; answers which one and the value it shows then.
local function move(n)
  for i = 1, #controls() do
    local node = controls()[i]
    local to = other(node)
    if to ~= nil then
      local was = node.get()
      node.set(to)
      local shown = controls()[i] and controls()[i].get()
      if shown == to then
        n = n - 1
        if n == 0 then return i, to end
        controls()[i].set(was)
      end
    end
  end
end
local function sent(from)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.at > from and #e.bytes > 0 and e.cmd ~= 10 and e.cmd ~= 99 and e.cmd ~= 246 and e.cmd ~= REBOOT then
      out[#out + 1] = e.cmd .. ":" .. table.concat(e.bytes, ",")
    end
  end
  return table.concat(out, " ")
end

for _, id in ipairs(PAGES) do
  local reboots = 0
  for _, gap in ipairs({ 1, 12 }) do
    newWorld(false, function(replies) replies[142][1], replies[36] = 3, { 0, 0, 0, 4 } end) -- ELECTRIC, for every row of the governor's own page
    reopenPage(id, true)
    run(60)
    local first, firstTo = move(1)
    assert(first, id .. ": no control to change")
    local from = w.cycle
    save()
    assert(run(600, function() return Pipeline().isDismissible() or Pipeline().hasOutcome() end), id .. ": the save was not stored")
    Pipeline().dismiss()
    w.state.saveOutcome = nil
    run(gap)
    local active = _G.rfsuite.tasks.savePipeline.run
    if active and active.reboot then reboots = reboots + 1 end
    local label = id .. ", " .. gap .. " passes behind Continue"
    local open = not w.page.canSave() -- not read back yet; behind that the scripted board, which stores nothing, shows its own
    -- Another control than the first where there is one, else the same one again.
    local i, to = move(2)
    if not i then i, to = move(1) end
    check(i ~= nil, label .. ": a value can be changed")
    if i then
      check(run(1500, function() return not _G.rfsuite.tasks.savePipeline.run and w.page.canSave() == true and w.queue:isProcessed() end),
        label .. ": the save is over, and read back")
      run(30)
      Pipeline().dismiss()
      w.state.saveOutcome = nil
      local node = controls()[i]
      check(node and node.get() == to, label .. ": the change is still there", node and node.get())
      check(w.page.hasUnsavedChanges == nil or w.page.hasUnsavedChanges() == true, label .. ": it counts as not saved")
      check(not open or first == i or controls()[first].get() == firstTo, label .. ": what was saved is there as well")
      check(move(1) ~= nil, label .. ": and the page takes the next one")
      from = w.cycle
      save()
      local result = outcome()
      check(result and result.saved and sent(from) ~= "", label .. ": the next Save stores it", result and result.status)
    end
  end
  check(ONLY_READ_BACK[id] or reboots > 0, id .. ": changed during the restart (control)")
end

-- While a save is under way nothing is taken: it would be on the page, count as not saved, and go with the read back. The same
-- while the helicopter is armed, and from a control that was drawn before the read back. Every page of Flight Tuning whose controls change a setting.
for _, id in ipairs({ "flight_tuning_pids_page", "flight_tuning_rates_page", "flight_tuning_governor_page",
  "flight_tuning_advanced_autolevel_page", "flight_tuning_advanced_filters_page", "flight_tuning_advanced_main_rotor_page",
  "flight_tuning_advanced_pid_bandwidth_page", "flight_tuning_advanced_pid_controller_page",
  "flight_tuning_advanced_rates_advanced_advanced_page", "flight_tuning_advanced_rates_advanced_cyclic_behaviour_page",
  "flight_tuning_advanced_rates_advanced_table_page", "flight_tuning_advanced_rescue_page", "flight_tuning_advanced_tail_rotor_page" }) do
  newWorld(false, function(replies) replies[142][1], replies[36] = 3, { 0, 0, 0, 4 } end)
  reopenPage(id, true)
  run(60)
  assert(move(1), id .. ": no control to change")
  -- How many of the controls, drawn before or drawn now, take a value; what they took is put back.
  local function taken(list)
    local n = 0
    for i = 1, #list do
      local node = list[i]
      local to, was = other(node), node.get()
      if to ~= nil then
        node.set(to)
        if node.get() ~= was then
          n = n + 1
          node.set(was)
        end
      end
    end
    return n
  end
  local before = controls()
  local all = taken(controls())
  check(all > 0, id .. ": the controls take a value (control)", all)
  Msp().getState().lastArmed = true
  local n = taken(before)
  Msp().getState().lastArmed = false
  check(n == 0, id .. ": none while armed", n)
  w.mute[EEPROM], w.confirm = true, nil
  save()
  run(2)
  if w.confirm then (w.confirm.confirm or w.confirm.onConfirm)() end -- the rate table asks before it sets the defaults
  assert(run(400, function() return w.requests[#w.requests] and w.requests[#w.requests].cmd == EEPROM end), id .. ": never came to the store")
  check(taken(before) == 0, id .. ": none while the save is under way", taken(before))
  check(taken(controls()) == 0, id .. ": nor one drawn meanwhile", taken(controls()))
  w.mute[EEPROM] = nil
  local result = outcome()
  check(result and result.saved == true, id .. ": the save is stored (control)", result and result.status)
  Pipeline().dismiss()
  w.state.saveOutcome = nil
  assert(run(1500, function() return not _G.rfsuite.tasks.savePipeline.run and w.page.canSave() == true and w.queue:isProcessed() end), id .. ": never read back")
  check(taken(controls()) > 0, id .. ": behind it they take a value again (control)")
  check(taken(before) == 0, id .. ": and those drawn before it take none", taken(before))
end

-- Alignment shows how the helicopter stands: a reading of the flight controller, with the angles taken out that were in it and those
-- on the page put in. The board sits 10 degrees askew in a helicopter that stands level. That is set right and stored, and another
-- angle is changed meanwhile. The picture is level from then on: with the reading from before the save, with one taken while the
-- flight controller had restarted and the page did not know yet, and with a new one.
for _, case in ipairs({ { 1 }, { 12 }, { 400 }, { 1, "a reading behind the restart" }, { 1, "none before the save", none = true } }) do
  local id, gap = "setup_alignment_page", case[1]
  local label = "Alignment, a second angle changed " .. gap .. " passes behind Continue" .. (case[2] and ", " .. case[2] or "")
  newWorld()
  local reply, restarted, readings = FC.dynamicReply, false, 0
  FC.dynamicReply = function(cmd, data)
    if cmd == REBOOT then restarted = true end
    if cmd == 108 then readings = readings + 1 return { restarted and 0 or 100, 0, 0, 0, 0, 0 } end
    return reply(cmd, data)
  end
  reopenPage(id, true)
  run(60)
  local ui, scene, read = find(w.page.onSave, "ui"), find(w.page.build, "scene"), find(w.page.build, "requestAttitude")
  local function stands() controls() return scene.noseCombined, scene.noseLevel end
  local _, level = stands()
  local function reading() read(w.queue, getTime() / 100) run(20) return (stands()) end
  if not case.none then check(reading() ~= level, label .. ": the board is askew (control)") end
  controls()[1].set(-10)
  -- Without a reading the page shows the change alone.
  check(ui.display.roll_degrees == -10 and (stands() == level) == not case.none, label .. ": set right on the page (control)", stands())
  local before = readings
  save()
  assert(run(600, function() return Pipeline().isDismissible() or Pipeline().hasOutcome() end), id .. ": the save was not stored")
  Pipeline().dismiss()
  w.state.saveOutcome = nil
  run(gap)
  if case[2] and not case.none then
    assert(run(400, function() return restarted end), "never restarted")
    read(w.queue, getTime() / 100)
  end
  controls()[3].set(ui.display.yaw_degrees + 5)
  if not case[2] then w.mute[108] = true end -- the new reading does not come yet: the one from before the save has to do
  assert(run(1500, function() return not _G.rfsuite.tasks.savePipeline.run and w.page.canSave() == true end), id .. ": never read back")
  run(5)
  local old = gap < 400 -- behind the read back the new one is there already
  check(case[2] ~= nil or (readings == before) == old and stands() == level, label .. ": level with the " .. (old and "reading from before the save" or "new reading"), stands())
  w.mute[108] = nil
  run(120)
  check(ui.display.roll_degrees == -10 and ui.display.yaw_degrees == 5, label .. ": both angles are on the page (control)", ui.display.yaw_degrees)
  check(stands() == level, label .. ": and behind that", stands())
  check(readings - before == (case.none and 0 or case[2] and 2 or 1), label .. ": another reading is asked for only where there was one", readings - before)
  check(reading() == level, label .. ": and with a new one", stands())
end

-- The pass that asks for the new reading is stopped before the question is on the queue: it is asked again.
do
  newWorld()
  reopenPage("setup_alignment_page", true)
  run(60)
  local ui, readings, reply = find(w.page.onSave, "ui"), 0, FC.dynamicReply
  FC.dynamicReply = function(cmd, data) if cmd == 108 then readings = readings + 1 end return reply(cmd, data) end
  local add, read = w.queue.add, find(w.page.build, "requestAttitude")
  w.queue.add = function() error("CPU limit", 0) end
  ui.live.due = true
  check(pcall(read, w.queue, getTime() / 100) == false and ui.live.due and readings == 0, "Alignment, a question stopped on its way (control)", readings)
  w.queue.add = add
  run(40)
  check(readings == 1 and not ui.live.due, "it is asked once more", readings)
  -- Nor do questions pile up where the flight controller does not answer and Refresh is pressed on and on.
  w.mute[108] = true
  local queued = 0
  w.queue.add = function(self, message, ...) if message.command == 108 then queued = queued + 1 end return add(self, message, ...) end
  for _ = 1, 30 do read(w.queue, getTime() / 100) run(1) end
  check(queued == 1, "Refresh pressed on and on without an answer asks once", queued)
  w.queue.add, w.mute[108] = add, nil
end
finish()
