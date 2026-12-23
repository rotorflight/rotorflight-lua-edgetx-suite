-- Values belong to the profile they were read from, and are saved into no other one: the flight controller itself is asked which
-- profile is active, whatever the radio believes. The pilot switches on the transmitter at every moment: before the page opens,
-- before Reload, while the values are being read, behind them, and while they are saved. With no telemetry of the profile, with
-- one that follows late, with one that stands still on its last reading, and with one that follows at once. The board holds a
-- second profile with one value different, so each write shows whose values it carries. Behind any of it, Reload and Save work
-- again. On the real dashboard with a scripted board. Offline, from the repository root:
--   lua5.3 bin/flight_tuning/verify_profile_of_the_values.lua [flight_tuning_pids_page | ...] [none | late | held | live] [--verbose]
local onlyPage = arg[1] and string.match(arg[1], "^flight_tuning[%a_]+$") and table.remove(arg, 1)
local onlyWorld = arg[1] and string.match(arg[1], "^%a+$") and table.remove(arg, 1)
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("whose profile the values are")

local STATUS = 101
-- The record's read, its write, the byte that differs between the two profiles.
local RECORDS = { pid = { 112, 202, 1 }, rate = { 111, 204, 3 }, governor = { 148, 149, 3 }, rescue = { 146, 147, 4 }, settings = { 94, 95, 3 } }
local PAGES = {
  { "flight_tuning_pids_page", "pid" },
  { "flight_tuning_rates_page", "rate" },
  { "flight_tuning_governor_page", "governor" },
  { "flight_tuning_advanced_rescue_page", "rescue" },
  { "flight_tuning_advanced_autolevel_page", "settings" },
  { "flight_tuning_advanced_main_rotor_page", "settings" },
  { "flight_tuning_advanced_tail_rotor_page", "settings" },
  { "flight_tuning_advanced_pid_controller_page", "settings" },
  { "flight_tuning_advanced_pid_bandwidth_page", "settings" },
  { "flight_tuning_advanced_rates_advanced_advanced_page", "rate" },
  { "flight_tuning_advanced_rates_advanced_cyclic_behaviour_page", "rate" },
  { "flight_tuning_advanced_rates_advanced_table_page", "rate" },
}
local LATE = 40 -- passes the late telemetry is behind

local board -- the two profiles of the record under test, the active one, and what happens on a command
local function copy(from) return { table.unpack(from) } end

local function world(how)
  newWorld()
  board = { active = 0, seen = 0, values = {}, on = {}, writes = {} }
  local sensors = _G.rfsuite.require("lib/sensors.lua")
  local value = sensors.getValue
  sensors.getValue = function(name, ...)
    if name ~= "pid_profile" and name ~= "rate_profile" then return value(name, ...) end
    if how == "none" then return nil end
    if how == "live" then return board.active + 1 end
    if how == "held" then return 1 end
    if board.switchedAt and w.cycle - board.switchedAt >= LATE then board.seen = board.active end
    return board.seen + 1
  end
  local inner = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = inner(cmd, data)
    local record = board.record
    if not record then
      if cmd == STATUS then reply = copy(reply) reply[24], reply[26] = 0, 0 end
      return reply
    end
    local before, after = board.on[cmd], board.on[-cmd]
    if before then before() end
    if cmd == STATUS then
      reply = copy(reply)
      reply[24], reply[26] = board.active, board.active
    elseif cmd == record[1] then
      reply = copy(board.values[board.active])
    elseif cmd == record[2] then
      board.writes[#board.writes + 1] = { profile = board.active, marker = data[record[3]], stray = board.stray }
      board.stray = nil
      for i = 1, #data do board.values[board.active][i] = data[i] end
    end
    if after then after() end
    return reply
  end
end

local function switch(to)
  board.active, board.switchedAt = to, w.cycle
end
local function once(cmd, act)
  board.on[cmd] = function() board.on[cmd] = nil act() end
end

local function leave()
  w.full = false
  run(80, function() return not pageOpen() end)
  run(5)
end
local function quiet() run(LATE + 5) run(300, function() return w.queue:isProcessed() end) end
local function dismiss()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  Pipeline().dismiss()
  run(3)
end
local function press()
  dismiss()
  if w.page.canSave() ~= true then return nil end
  find(w.page.onSave, "ui").dirty = true
  save()
  local result = outcome()
  quiet()
  return result or {}
end
local function reload()
  dismiss()
  hidden("onReload")(true)
  run(3)
  if w.confirm then w.confirm.confirm() w.confirm = nil end
  quiet()
end
local function ready(label)
  check(run(400, function() return w.page.canSave() == true end), label .. ": the page can be saved")
end

local function case(page, how, moment, act)
  local label = page[1] .. ", telemetry " .. how .. ", " .. moment
  local record = RECORDS[page[2]]
  board.record, board.on, board.writes, board.switchedAt = record, {}, {}, nil
  board.active, board.seen = 0, 0
  _G.rfsuite.session.activeProfile, _G.rfsuite.session.activeRateProfile = 0, 0
  for profile = 0, 1 do
    board.values[profile] = copy(FC.replies[record[1]])
    board.values[profile][record[3]] = board.values[profile][record[3]] + profile
  end
  local own = { [0] = board.values[0][record[3]], [1] = board.values[1][record[3]] }
  act(function(leavePending) reopenPage(page[1], true, leavePending) end, label)
  -- Whatever has become of it: Reload ends it, and Save works again.
  board.on = {}
  quiet()
  reload()
  ready(label .. ", behind Reload")
  local count = #board.writes
  local result = press()
  check(result and result.saved and #board.writes == count + 1 and board.writes[#board.writes].profile == board.active,
    label .. ": behind Reload, Save stores into the active profile", result and (result.reason or result.status) or "Save refused")
  for _, write in ipairs(board.writes) do
    if not write.stray then check(write.marker == own[write.profile], label .. ": each profile is given its own values",
      "profile " .. write.profile + 1 .. " got " .. tostring(write.marker) .. ", its own is " .. own[write.profile]) end
  end
  check(#board.writes > 0, label .. ": something was written (control)")
  dismiss()
  leave()
end

for _, how in ipairs({ "none", "late", "held", "live" }) do
  if not onlyWorld or onlyWorld == how then
    world(how)
    for _, page in ipairs(PAGES) do
      if not onlyPage or onlyPage == page[1] then
        local read, write = RECORDS[page[2]][1], RECORDS[page[2]][2]
        case(page, how, "no switch (control)", function(open)
          open()
          press()
        end)
        case(page, how, "switched before opening, saved, switched back", function(open)
          switch(1)
          open()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched before opening, changed at once", function(open)
          switch(1)
          open()
          find(w.page.onSave, "ui").dirty = true
          quiet()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched, then Reload", function(open)
          open()
          switch(1)
          reload()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched right before the values are answered", function(open)
          once(read, function() switch(1) end)
          open(true)
          quiet()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched right behind the values", function(open)
          once(-read, function() switch(1) end)
          open(true)
          quiet()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched right before Save", function(open, label)
          open()
          switch(1)
          press()
          if how == "none" then check(#board.writes == 0, label .. ": nothing is written") end
          switch(0)
          press()
        end)
        -- Behind the last question before the write nobody can stop it: it lands in the other profile, and is not stored there.
        case(page, how, "switched right before the write arrives", function(open, label)
          open()
          once(write, function() board.stray = true switch(1) end)
          local from = w.cycle
          local result = press()
          check(got("A", from, { [EEPROM] = true }) == "" and result and not result.saved, label .. ": not stored, and not said to be",
            got("A", from, { [EEPROM] = true }) .. " " .. tostring(result and result.saved))
          board.values[1] = copy(board.values[0]) -- the restart the notice offers brings back what is stored
          board.values[1][RECORDS[page[2]][3]] = board.values[0][RECORDS[page[2]][3]] + 1
        end)
        case(page, how, "switched behind the write", function(open)
          open()
          once(-write, function() switch(1) end)
          press()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched as it is stored", function(open)
          open()
          once(-EEPROM, function() switch(1) end)
          press()
          press()
          switch(0)
          press()
        end)
        case(page, how, "switched again and again", function(open, label)
          board.on[-STATUS] = function() switch(1 - board.active) end
          open(true)
          run(1200)
          local asked = #w.log
          run(200)
          check(#w.log - asked < 5, label .. ": the read comes to an end", #w.log - asked .. " questions more")
          check(w.page.canSave() ~= true, label .. ": nothing to save")
        end)
      end
    end
  end
end
finish()
