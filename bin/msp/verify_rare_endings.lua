-- Endings that come rarely: an answer that finds its page elsewhere, a pass stopped at the wrong place, a flight controller that
-- does not say who it is. Each has to end all the same, once, and nothing may stay behind. On the real dashboard with the real tool.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_rare_endings.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("rare endings")

local function commands(from, cmd)
  local n, last = 0, nil
  for _, e in ipairs(w.log) do if e.at > from and e.cmd == cmd then n, last = n + 1, table.concat(e.bytes, ",") end end
  return n, last
end
local function switch(passes)
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  run(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  if yes then yes() end
  run(passes or 40)
end
-- A flight controller that does not say who it is, an override on it, and the link lost for a moment. An OFF does no harm to
-- any flight controller, so the one that is there gets it.
for _, page in ipairs({ { "setup_mixer_trims_page", OVERRIDE }, { "setup_servos_pwm_page", 196 } }) do
  newWorld(true)
  reopenPage(page[1], true)
  run(60)
  local isOn = find(w.page.getHeaderActions, "overrideActive")
  switch(160)
  check(Msp().getState().link.id == nil and isOn(), page[1] .. ": on, without an id (control)")
  local from = w.cycle
  w.linkDown = true
  w.forget()
  run(10)
  w.linkDown = false
  run(150)
  check(not isOn(), page[1] .. ": the page says that it is off")
  check(commands(from, page[2]) > 0, page[1] .. ": and the flight controller got its release")
  check(w.page.getViewState(function() end, nil) == "notice", page[1] .. ": and it is said")
end

-- The same, and the pass that ends the override is stopped at each of its lines in turn: the next one ends it.
do
  newWorld(true)
  reopenPage("setup_mixer_trims_page", true)
  run(60)
  switch(160)
  local override, before, reached = find(w.page.onSave, "ui").override, {}, nil
  for key, value in pairs(override) do before[key] = value end
  for at = 1, 3000 do
    for key, value in pairs(before) do override[key] = value end
    override.live, override.ended = function() end, nil
    override.overrideIdentity, override.retired = { link = {} }, true -- as behind a link that is gone
    local from, n = w.cycle, 0
    pcall(function()
      debug.sethook(function() n = n + 1 if n == at then error("CPU limit", 0) end end, "l")
      override:isOn()
      debug.sethook()
    end)
    debug.sethook()
    local on = override:isOn()
    run(120, function() return commands(from, OVERRIDE) > 0 end) -- a question for the id may be out
    if on or commands(from, OVERRIDE) == 0 then
      check(false, "stopped at line " .. at .. " of the end: the override is off and its release is out", commands(from, OVERRIDE))
      break
    end
    if n < at then reached = at break end
  end
  check(reached ~= nil and reached > 10, "an override is ended wherever the pass is stopped", reached)
end

finish()
