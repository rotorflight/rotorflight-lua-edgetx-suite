-- Back on Trims, Swash Geometry and the two Servos pages asks about a change that is not saved, as on the other pages, with the
-- override of the page on or off. On the real dashboard with the real tool. Offline, from the repository root:
--   lua5.3 bin/msp/verify_back_asks_live_pages.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("Back asks on the pages with an override")

local function trim(key) return function(ui) ui.config[key] = ui.config[key] + 7 end end
local function servo(ui) ui.config.mid = ui.config.mid + 7 end
-- The page, the command of its override, the value of its release, and the write that carries a change.
local PAGES = {
  { id = "setup_mixer_trims_page", override = OVERRIDE, off = "197,9", change = trim("swash_trim_0"), write = MIXER },
  { id = "setup_mixer_swashgeometry_page", override = OVERRIDE, off = "197,9", change = trim("swash_phase"), write = MIXER },
  { id = "setup_servos_pwm_page", override = 196, off = "209,7", change = servo, write = 213 },
  { id = "setup_servos_bus_page", override = 196, off = "209,7", change = servo, write = 213 },
}

local ui, isOn
local function open(page, star)
  newWorld()
  reopenPage(page.id, true)
  run(60)
  ui, isOn = find(w.page.onSave, "ui"), find(w.page.getHeaderActions, "overrideActive")
  if not star then return end
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  run(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  if yes then yes() end
  run(40)
  check(isOn(), page.id .. ": the override is on (control)")
end
local function change(page)
  page.change(ui)
  ui.dirty = true
  run(20)
end
local function backPressed()
  hidden("onBack")(false)
  run(10)
end
local function asked() return w.state.leavePromptVisible == true end
local function up() return hidden("getActivePageModule")() == w.page end
local function sent(from, cmd, ending)
  local n, last = 0, nil
  for _, e in ipairs(w.log) do
    local text = table.concat(e.bytes, ",")
    if e.at > from and e.cmd == cmd and (not ending or string.sub(text, -#ending) == ending) then n, last = n + 1, text end
  end
  return n, last
end

for _, page in ipairs(PAGES) do
  for _, star in ipairs({ false, true }) do
    local name = page.id .. (star and ", * on" or "")
    open(page, star)
    backPressed()
    check(not asked() and not up(), name .. ": left without a question where nothing is changed")

    open(page, star)
    change(page)
    local before = star and sent(0, page.write) or 0
    check(not star or before > 0, name .. ": the change went out live (control)")
    backPressed()
    check(asked() and up(), name .. ": Back asks")
    -- The box stands for a while. The page behind it goes on, and so does its override.
    run(60)
    check(asked() and up() and isOn() == star, name .. ": while it asks the override stays as it is")
    backPressed()
    check(not asked() and up() and ui.dirty, name .. ": Back on the question keeps the page and the change")
    backPressed()
    hidden("leavePromptStay")()
    run(10)
    check(not asked() and up() and ui.dirty and isOn() == star, name .. ": so does Stay")

    -- Discard: what went out live is taken back, and the outputs are let go.
    backPressed()
    local from = w.cycle
    hidden("leavePromptDiscard")()
    run(40)
    check(not up(), name .. ": Discard leaves")
    check((sent(from, page.write) > 0) == star, name .. ": what went out live is taken back, and only that", sent(from, page.write))
    check((sent(from, page.override, page.off) > 0) == star, name .. ": and the outputs are let go where they were held")
    check(sent(from, EEPROM) == 0, name .. ": nothing is stored")

    -- Save: stored, and the page stays with its override; the next Back leaves without asking.
    open(page, star)
    change(page)
    backPressed()
    from = w.cycle
    hidden("leavePromptSave")()
    local result = outcome()
    run(20)
    Pipeline().dismiss()
    w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
    run(60)
    check(result and result.saved and sent(from, EEPROM) == 1, name .. ": Save stores it", result and result.reason)
    check(up() and not ui.dirty and isOn() == star, name .. ": and the page stays, its override as it was")
    from = w.cycle
    backPressed()
    run(30)
    check(not asked() and not up(), name .. ": the next Back leaves")
    check(sent(from, page.write) == 0, name .. ": and takes nothing back", sent(from, page.write))
    check((sent(from, page.override, page.off) > 0) == star, name .. ": but lets the outputs go")
  end
end
finish()
