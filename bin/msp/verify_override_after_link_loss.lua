-- A live override is on and the link is lost for a moment. Nothing goes live after that, so the override has to end on the
-- screen too: the page says that it is off and why, the same flight controller gets its release and another one gets nothing, and it
-- can be switched on again. All five pages that use app/pages/lib/live_override.lua. Offline, from the repository root:
--   lua5.3 bin/msp/verify_override_after_link_loss.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("override after a link loss")

-- The page, the command that switches its override, and how a value is changed.
local function trim(key) return function(ui) ui.config[key] = ui.config[key] + 7 end end
local function servo(ui) ui.config.mid = ui.config.mid + 7 end
local PAGES = {
  { "setup_mixer_trims_page", OVERRIDE, trim("swash_trim_0") },
  { "setup_mixer_tail_page", OVERRIDE, trim("tail_center_trim") },
  { "setup_mixer_swashgeometry_page", OVERRIDE, trim("ail_direction") },
  { "setup_servos_pwm_page", 196, servo },
  { "setup_servos_bus_page", 196, servo },
}

local function switch()
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  run(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  if yes then yes() end
  run(40)
  return yes ~= nil
end

local function count(board, from, cmd)
  local n = 0
  for _, e in ipairs(w.log) do if e.board == board and e.at > from and e.cmd == cmd then n = n + 1 end end
  return n
end

-- Reload pressed while the link is away: the read is begun without one and answered when it is back. Every value on the page comes
-- from the flight controller that is there, so the override can be switched on.
for _, page in ipairs(PAGES) do
  newWorld()
  reopenPage(page[1], true)
  run(60)
  w.state.preferences.general.reload_confirm = false
  local ui = find(w.page.onSave, "ui")
  w.linkDown = true
  w.forget()
  run(3)
  w.page.onReload({})
  run(2)
  back("A")
  check(run(400, function() return w.page.canSave() == true and w.queue:isProcessed() end), page[1] .. ": read when the link is back (control)")
  run(60)
  check(switch() and find(w.page.getHeaderActions, "overrideActive")(), page[1] .. ": the override goes on behind a read begun without a link")
end

for _, page in ipairs(PAGES) do
  local id, override, change = table.unpack(page)
  for _, board in ipairs({ "A", "B" }) do
    newWorld()
    reopenPage(id, true)
    run(60)
    local ui = find(w.page.onSave, "ui")
    local isOn = find(w.page.getHeaderActions, "overrideActive")
    local from = w.cycle
    if switch() and isOn() then
      check(count("A", from, override) > 0, id .. ": switched on (control)")
      change(ui)
      ui.dirty = true
      run(30)
      from = w.cycle
      lose(10)
      back(board)
      run(150)
      if board == "A" then
        check(not isOn(), id .. ": the page says that it is off")
        check(count("A", from, override) > 0, id .. ": and the flight controller got its release")
        local function view() return w.page.getViewState(function() end, nil) end
        local kind, title, text, press = view()
        check(kind == "notice" and title == "@i18n(app.live_override.ended_title)@"
          and text == "@i18n(app.live_override.ended_message)@", id .. ": and says once why", kind)
        if press then press() end
        check(view() ~= "notice" and ui.dirty, id .. ": read away, what was changed is still on the page", view())
        -- The tail page offers its override only while nothing else is changed, link or not.
        if id == "setup_mixer_tail_page" then ui.dirty = false run(60) end
        check(switch() and isOn(), id .. ": it can be switched on again")
      else
        check(count("B", from, override) == 0, id .. ": another flight controller gets nothing", count("B", from, override))
      end
    else
      check(false, id .. ": the override could not be switched on (control)")
    end
  end
end
finish()
