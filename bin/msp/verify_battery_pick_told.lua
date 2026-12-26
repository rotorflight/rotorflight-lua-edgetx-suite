-- What became of a battery pick's write is told, whatever stops on the way.
-- Offline, from the repository root:  lua5.3 bin/msp/verify_battery_pick_told.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_link_world.lua"))("battery pick told")

-- The code under test knows a stop by "CPU limit"; the rest of the text is this test's own, so any other error is one of
-- the code under test.
local STOP = "CPU limit, put in by this test"
local function onlyTheStop(ok, err)
  if not ok and err ~= STOP then error(err, 0) end
end

-- What became of a pick's write is told, and telling it is stopped at each instruction in turn. The press has to say it
-- all the same, the pick holds nothing back, and what comes again afterwards changes nothing any more: as soon as a pick
-- is recorded here, another profile is pressed in the menu, after which the board's is not known.
for _, way in ipairs({ "answered", "given up", "cleared", "dropped" }) do
  local count, wrong, again, first = 0, 0, 0, nil
  newWorld()
  w.full = true
  run(20)
  w.mute[250] = way == "given up"
  for at = 1, 400 do
    local widget = w.widget
    local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
    local report = Views.reporter(widget, "battery_pick")
    report("busy")
    local session = Views.session(widget)
    widget._batteryPickPress = { report = report, visit = session, top = Views.top(widget) }
    local applied = pickPack()
    local pick, queue = widget.state.batteryPick, Msp().getState().queue
    local write
    for i = queue.queue.first, queue.queue.last do
      local msg = queue.queue.data[i]
      if msg and msg.client == "battery-profile-write" then write = msg end
    end
    assert(applied == "queued" and write and write.processReply and write.errorHandler, "the pick queued no write")
    local pipeline = _G.rfsuite.require("tasks/msp/save_pipeline.lua")
    local run = _G.rfsuite.tasks.savePipeline.run
    local settle = assert(find(pipeline.wakeup, "settle"), "pipeline settlement not found")
    assert(run and run.background and run.ticket == pick.writing, "pick did not own the guarded background run")
    local stops = { [settle] = true, [run.desc.onDone] = true, [run.ticket.answer] = true, [report] = way ~= "answered" }
    local n, hit = 0, false
    local function stop()
      debug.sethook(function()
        local fn = debug.getinfo(2, "f").func
        local msg = queue.currentMessage
        local handler = msg and msg.client == "battery-profile-write"
          and (msg.processReply == fn or msg.errorHandler == fn)
        if hit or not (stops[fn] or handler) then return end
        n = n + 1
        if n == at then hit = true debug.sethook() error(STOP, 0) end
      end, "", 1)
    end
    local pressed, rest = false, 5
    for c = 1, 250 do
      if not hit then stop() end
      local ok, err = pcall(function()
        if c == 1 and way == "cleared" then queue:clear() end
        if c == 1 and way == "dropped" then queue:dropUnless(function(msg) return msg.client ~= "battery-profile-write" end, "link") end
        pass()
      end)
      debug.sethook()
      onlyTheStop(ok, err)
      if pick.boardProfile ~= nil then
        if pressed then again = again + 1 end
        pressed, pick.boardProfile = true, nil
      end
      if pick.writing == nil and queue:isProcessed() then rest = rest - 1 end
      if rest == 0 then break end
    end
    if not hit then break end
    count = count + 1
    local good, says = way == "answered" and "written" or "failed", (session.status or {}).battery_pick
    if pick.applied ~= good or pick.writing ~= nil or says ~= (way == "answered" and "ok" or "failed") then
      wrong, first = wrong + 1, first or string.format("stop %d: %s, press %s", at, tostring(pick.applied), tostring(says))
    end
    pick.writing = nil
  end
  check(count > 20, "battery: telling a pick that its write was " .. way .. " was stopped", count)
  check(wrong == 0, "battery: " .. way .. ": the pick and its press say so all the same", tostring(wrong) .. ", " .. tostring(first))
  check(again == 0, "battery: " .. way .. ": an answer that comes again changes nothing", again)
end

finish()
