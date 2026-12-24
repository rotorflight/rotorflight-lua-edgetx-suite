-- Setup > Telemetry: one more sensor is changed behind a Save that is stored, while the flight controller restarts or the page
-- reads back. The next Save has to build on what the flight controller holds by then: every sensor stays in the place it has,
-- since the flight controller keeps an interval for each place, and the question in front of the Save names what it replaces.
-- The real tool on a scripted flight controller. Offline, from the repository root:
--   lua5.3 bin/telemetry/verify_telemetry_change_behind_save.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("telemetry, a change behind a save")
local GET, SET, RX = 73, 74, 44
local CRSF, CUSTOM = 9, 1

local function open(sensors)
  newWorld(false, function(replies)
    for i = 13, 52 do replies[GET][i] = sensors[i - 12] or 0 end
    replies[GET][8], replies[RX][1] = CUSTOM, CRSF
  end)
  local reply, stored = FC.dynamicReply, nil
  FC.dynamicReply = function(cmd, data)
    local answer = reply(cmd, data)
    if cmd == SET then stored = { table.unpack(data) } end
    return cmd == GET and stored or answer
  end
  reopenPage("setup_telemetry_page", true)
  run(60)
  return find(w.page.onSave, "ui")
end
local function set(ui, id, on)
  find(w.page.build, "getBoolSetter")(id)(on)
  return ui.config[id] == on
end
local function places(from)
  local last
  for _, e in ipairs(w.log) do if e.at > from and e.cmd == SET then last = e.bytes end end
  if not last then return "nothing" end
  local out = {}
  for i = 13, 52 do if last[i] ~= 0 then out[#out + 1] = last[i] end end
  return table.concat(out, " ")
end
local function press()
  save()
  assert(run(600, function() return Pipeline().isDismissible() or Pipeline().hasOutcome() end), "the save was not stored")
  Pipeline().dismiss()
  w.state.saveOutcome = nil
end
local function over()
  assert(run(1500, function() return not _G.rfsuite.tasks.savePipeline.run and w.page.canSave() == true and w.queue:isProcessed() end), "never read back")
  run(30)
  Pipeline().dismiss()
  w.state.saveOutcome = nil
end

for _, behind in ipairs({ 1, 12, 400 }) do
  local label = behind .. " passes behind Continue"
  local ui = open({ 3, 4, 108, 5, 6, 43 })
  check(set(ui, 4, false) and set(ui, 99, true), label .. ": one sensor off, another on (control)")
  local from = w.cycle
  press()
  check(places(from) == "3 99 108 5 6 43", label .. ": the first Save (control)", places(from))
  run(behind)
  check(set(ui, 7, true), label .. ": one more on")
  over()
  check(ui.config[7] == true and ui.dirty == true, label .. ": it stays on the page, not saved")
  from = w.cycle
  press()
  check(places(from) == "3 99 108 5 6 43 7", label .. ": the second Save leaves every sensor in its place", places(from))
end

for _, behind in ipairs({ 1, 400 }) do
  local label = "a single added and then replaced, " .. behind .. " passes behind Continue"
  local ui = open({ 3, 5, 6 })
  check(set(ui, 90, true), label .. ": the arming flags on (control)")
  press()
  run(behind)
  check(set(ui, 120, true) and set(ui, 121, true) and set(ui, 90, false), label .. ": the status channels in their place")
  over()
  local question = w.page.getSaveConfirm({ i18n = w.state.i18n })
  check(question ~= nil, label .. ": the Save asks about it")
end
finish()
