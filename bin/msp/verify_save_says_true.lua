-- What a save is told as, where the flight controller has not done what was asked, or would get less than the pilot changed.
-- On the real dashboard with the real pages, the pipeline and the queue, with a scripted board. Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_says_true.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("a save says what is true")

-- While it logs, in the time of grace behind it, and while its flash is erased, the flight controller acknowledges a new
-- Blackbox configuration and keeps the one it has (msp.c, blackboxMayEditConfig).
for _, page in ipairs({ { "setup_controls_blackbox_configuration_page", "denom" }, { "setup_controls_blackbox_logging_page", "gracePeriod" } }) do
  for _, keeps in ipairs({ false, true }) do
    openPage(page[1], true)
    w.keeps = { [81] = keeps }
    run(60)
    local ui = find(w.page.onSave, "ui")
    ui.cfg[page[2]], ui.dirty = ui.cfg[page[2]] + 1, true
    local from = w.cycle
    save()
    local result = outcome()
    check(got("A", from, { [81] = true }) == "81", page[1] .. ": the configuration was sent (control)")
    if keeps then
      check(result and not result.saved and got("A", from, { [EEPROM] = true }) == "", page[1] .. ": acknowledged and not taken is not told as saved",
        result and result.status)
    else
      check(result and result.saved, page[1] .. ": taken is told as saved", result and result.status)
    end
  end
end

-- Another flight controller answers where the one that was saved to should restart: its clock is not set, but that says nothing
-- about the restart of the first. TX_INFO: the second byte says whether the clock was set since the start.
for _, swapped in ipairs({ false, true }) do
  local TX_INFO, clock = 187, 1
  TX_INFO = assert(loadfile(API_DIR .. "/tx_info.lua"))().command
  local restarting = false
  openPage("setup_ports_page", true)
  local inner = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = inner(cmd, data)
    if cmd == REBOOT then clock, restarting = 0, true end
    if cmd == 246 then clock = 1 end
    if cmd == TX_INFO then return { 0, clock } end
    return reply
  end
  run(60)
  find(w.page.onSave, "ui").dirty = true
  save()
  run(600, function() return restarting end)
  lose(12) -- the link goes with the restart
  back(swapped and "B" or "A")
  local result = outcome()
  check(result and result.saved, "restart: the settings are stored (control)", result and result.status)
  check((result and result.rebootProven == true) == not swapped,
    swapped and "restart: another flight controller does not prove it" or "restart: the same flight controller proves it (control)", result and result.rebootProven)
end

-- Battery writes the SmartFuel record as well, which it does not show. Where the connect tasks have read a newer one since, that one
-- goes back, not the one from when the page was opened: a restart may have ended values that were never stored.
do
  openPage("setup_power_battery_page", true)
  run(60)
  local ui = find(w.page.onSave, "ui")
  local old = ui.runtime.smartfuel
  check(type(old) == "table", "Battery: the SmartFuel record was read with the page (control)")
  local newer = {}
  for key, value in pairs(old) do newer[key] = value end
  newer.sag_gain = (old.sag_gain or 0) + 9
  _G.rfsuite.session.smartfuel_config = newer
  ui.dirty = true
  local from = w.cycle
  save(); outcome()
  local api = assert(loadfile(API_DIR .. "/smartfuel_config.lua"))()
  check(bytes("A", from, api.writeCommand) == table.concat(api.buildWritePayload(newer), ","), "Battery: Save sends the newer SmartFuel record",
    bytes("A", from, api.writeCommand))
end

-- An interrupted auto-align asks for one read of the settings. Where that fails the page says so, and does not begin again by itself.
do
  newWorld(false, function(replies) replies[1] = { 0, 12, 10 } end)
  reopenPage("setup_alignment_page", true)
  run(60)
  local ui = find(w.page.onSave, "ui")
  w.mute[38] = true
  ui.runtime.autoAlignNeedsReload = true
  run(300)
  local said, passes = 0, 200
  for _ = 1, passes do
    run(1)
    if w.page.getViewState(function() end, w.state.i18n) == "failed" then said = said + 1 end
  end
  check(said == passes, "Alignment: a failed read behind an auto-align is said, and stays so", said .. " of " .. passes)
end

-- A page that cannot read yet, because a save from elsewhere holds the slot, shows no values to change.
do
  openPage("tools_copy_profiles_page", true)
  local state = Msp().getState()
  w.mute[210] = true
  local started, why = Pipeline().startBackground({ client = "elsewhere", pageId = "elsewhere", waits = true, ticket = {},
    steps = { { command = 210, payload = { 1 } } }, onDone = function() end }, { link = state.link, id = state.link.id })
  assert(started, why)
  w.full = false
  run(1)
  w.full = true
  pcall(reopenPage, "setup_model_page", true, true)
  w.page = hidden("getActivePageModule")()
  local view = w.page.getViewState and w.page.getViewState(function() end, w.state.i18n, nil, w.state.preferences)
  check(_G.rfsuite.tasks.savePipeline.run ~= nil and w.page.canSave() ~= true, "Model: a save from elsewhere is under way, nothing is read (control)")
  check(view ~= nil, "Model: it says that it waits, and shows no values", view)
end

-- The PID profile of newer firmware ends with up to three more bytes. A change to them, made before a short loss of the link, is
-- saved behind it: as soon as the link is back the session knows neither the version nor whether the board has them.
local GAIN, SET_GAIN = 94, 95
local function newer(replies)
  replies[1] = { 0, 12, 10 }
  local reply = { table.unpack(replies[GAIN], 1, 43) }
  reply[44], reply[45], reply[46] = 30, 100, 100
  replies[GAIN] = reply
end
for _, case in ipairs({ { "error_decay_gain_cyclic", 44 }, { "cyclic_master_gain", 45 }, { "yaw_master_gain", 46 } }) do
  for _, wait in ipairs({ 1, 3, 6, 200 }) do
    newWorld(false, newer)
    reopenPage("flight_tuning_advanced_pid_controller_page", true)
    run(60)
    local ui = find(w.page.onSave, "ui")
    ui.config[case[1]], ui.dirty = 77, true
    run(5)
    lose(5)
    back("A")
    run(wait)
    local from = w.cycle
    save()
    local result = outcome()
    local sent = bytes("A", from, SET_GAIN)
    local list = {}
    for value in string.gmatch(sent or "", "%d+") do list[#list + 1] = tonumber(value) end
    local label = case[1] .. " changed, saved " .. wait .. " passes behind a lost link"
    check(sent == nil and not (result and result.saved) or #list == 46 and list[case[2]] == 77, label .. ": sent with all it has, or not at all", #list .. " bytes")
  end
end
finish()
