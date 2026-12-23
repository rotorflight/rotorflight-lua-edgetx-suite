-- A change made behind a Save that is stored, but not over yet: behind "Continue" while the flight controller restarts, and
-- while the page reads back what was stored. Either the control refuses it at once, or it is a change like any other: it is
-- still on the page when all of that is over, counts as not saved, so Back asks about it, and the next Save stores it.
-- Every page whose Save restarts the flight controller and two that only read back, on the real dashboard with the real tool,
-- its pages, the pipeline and the queue, with a scripted board. Offline, from the repository root:
--   lua5.3 bin/msp/verify_change_behind_save.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("change behind a stored save")

local PAGES = { "setup_ports_page", "setup_configuration_page", "setup_gps_page", "setup_radio_config_page",
  "setup_esc_motors_throttle_page", "setup_esc_motors_rpm_page", "setup_alignment_page",
  "setup_mixer_swashgeometry_page", "setup_controls_failsafe_page" }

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
    openPage(id, true)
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
      from = w.cycle
      save()
      local result = outcome()
      check(result and result.saved and sent(from) ~= "", label .. ": the next Save stores it", result and result.status)
    end
  end
  check(id == "setup_mixer_swashgeometry_page" or id == "setup_controls_failsafe_page" or reboots > 0, id .. ": changed during the restart (control)")
end
finish()
