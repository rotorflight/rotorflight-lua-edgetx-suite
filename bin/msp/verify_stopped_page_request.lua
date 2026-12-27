-- A page that asks for something beside its settings notes that an answer is owed. Stopped by the instruction limit as the
-- request is queued, nothing is owed: the page must not wait for it for good, with Save and Reload closed.
-- On the real dashboard with the real pages and the queue, with a scripted board. Offline, from the repository root:
--   lua5.3 bin/msp/verify_stopped_page_request.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("stopped requests of a page")

local function command(api) return assert(loadfile(API_DIR .. "/" .. api .. ".lua"))().command end
local AUTO_ALIGN, WIRING, STATUS = command("board_auto_align"), command("esc_sensor_trial"), command("status")

-- The next request of `cmd` is stopped before it is on the queue, `times` times.
local function stopNext(cmd, times)
  local queue, add = w.queue, w.queue.add
  local hits = 0
  queue.add = function(self, message, ...)
    if message.command == cmd and hits < times then hits = hits + 1 error("CPU limit", 0) end
    return add(self, message, ...)
  end
  return function() return hits end
end

for _, case in ipairs({ { "setup_alignment_page", AUTO_ALIGN }, { "setup_esc_motors_telemetry_page", WIRING } }) do
  newWorld(false, function(replies) replies[1] = { 0, 12, 10 } end)
  local hits = stopNext(case[2], 1)
  pcall(reopenPage, case[1], true, true)
  w.page = hidden("getActivePageModule")()
  run(400)
  check(hits() == 1, case[1] .. ": its own request was stopped (control)", hits())
  check(samePage() and w.page.canSave() == true, case[1] .. ": it can be saved")
  check(w.page.getHeaderActions().reload ~= false, case[1] .. ": and read again")
end

-- Copy Profiles asks for the number of profiles where the connect has not brought it.
do
  openPage("tools_copy_profiles_page", true)
  _G.rfsuite.session.pid_profile_count, _G.rfsuite.session.control_rate_profile_count = nil, nil
  local hits = stopNext(STATUS, 1)
  pcall(w.page.onReload, {})
  check(hits() == 1, "Copy Profiles: its request was stopped (control)", hits())
  pcall(w.page.onReload, {})
  run(60)
  check((_G.rfsuite.session.pid_profile_count or 0) > 0, "Copy Profiles: Reload asks once more", _G.rfsuite.session.pid_profile_count)
end

-- Pages that write only the slots, channels or points the pilot has touched. A control stopped anywhere has not changed a value of
-- the page, or that value is noted: a change that is not noted would be left out of the save.
local function values(t, out)
  out = out or {}
  local keys = {}
  for key in pairs(t) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, key in ipairs(keys) do
    if type(t[key]) == "table" then values(t[key], out) else out[#out + 1] = tostring(key) .. "=" .. tostring(t[key]) end
  end
  return out
end
for _, id in ipairs({ "setup_controls_failsafe_page", "setup_controls_modes_page", "setup_controls_adjustments_page", "setup_governor_curves_page" }) do
  openPage(id, true)
  run(60)
  local ui = find(w.page.onSave, "ui")
  local field = ui.dirtySlots and "dirtySlots" or ui.dirtyChannels and "dirtyChannels" or "edited"
  local nodes = { children = {}, x = 0, y = 0, w = 760, h = 380, i18n = w.state.i18n, requestRebuild = function() end }
  w.page.build(nodes)
  local function page() return { ui.modeRanges or ui.adjustmentRanges or ui.channels or ui.config.curve, ui.modeRangesExtra } end
  local stops, unnoted, tried = 0, 0, 0
  for _, node in ipairs(nodes.children) do
    local was = node.set and node.get and node.get()
    local high = node.max or node.values and #node.values
    ui[field] = {}
    if type(was) == "number" and type(high) == "number" and tried < 8 then node.set(was < high and was + 1 or was - 1) end
    if next(ui[field]) ~= nil then -- not a list that only chooses what is shown
      local at, hit = 0, true
      tried = tried + 1
      while hit and at < 400 do
        at, hit = at + 1, false
        local before = table.concat(values(page()), " ")
        was = node.get() -- also what a stop before has left
        local to = was < high and was + 1 or was - 1
        ui[field], ui.dirty = {}, false
        pcall(function()
          debug.sethook(function() debug.sethook() hit = true error("CPU limit", 0) end, "", at)
          node.set(to)
          debug.sethook()
        end)
        if hit then stops = stops + 1 end
        if next(ui[field]) == nil and table.concat(values(page()), " ") ~= before then unnoted = unnoted + 1 end
        node.set(to) -- pressed again, and through
      end
    end
  end
  check(tried > 0 and stops > 40, id .. ": its controls were stopped (control)", tried .. " controls, " .. stops .. " places")
  check(unnoted == 0, id .. ": no value is changed without being noted", unnoted)
end

-- The calibration's end: stopped before the page was told, it is told by the next pass.
do
  local ticks, told = 0, {}
  local getTime = _G.getTime
  _G.getTime = function() return ticks end
  local stop = true
  local queue = { add = function() end, clear = function() if stop then stop = false error("CPU limit", 0) end end }
  local session = { isConnected = true }
  local run_ = assert(loadfile("src/rfsuite/app/pages/setup/accelerometer/calibration.lua"))().start(queue,
    { command = STATUS, simulatorResponse = {} }, session, function() return session end, function(result) told[#told + 1] = result end)
  session.isConnected = false
  check(not pcall(run_.wakeup) and #told == 0, "calibration: its end was stopped before the page was told (control)")
  run_.wakeup()
  check(told[1] == "disconnected", "calibration: the next pass tells the page", told[1])
  _G.getTime = getTime
end
finish()
