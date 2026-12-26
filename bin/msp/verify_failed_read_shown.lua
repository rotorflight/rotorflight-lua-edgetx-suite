-- A page whose read from the flight controller failed has only its starting values to show. The pilot is told so instead:
-- the tool draws "Could not read the settings from the flight controller", for every page, without a word of the page's own
-- (docs/reference/page-states.md). The real dashboard with the real tool, its pages and the MSP queue, two scripted boards.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_failed_read_shown.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("failed read shown")

local SENTENCE = "@i18n(app.read_failed)@"
-- What is on the screen: is `text` drawn, and how many controls the pilot could move.
local function screen(text)
  local found, controls, seen = false, 0, {}
  local function walk(node)
    if type(node) ~= "table" or seen[node] then return end
    seen[node] = true
    if node.text == text then found = true end
    if type(node.set) == "function" then controls = controls + 1 end
    for _, child in pairs(node) do walk(child) end
  end
  walk(Stubs.lvgl.trees)
  return found, controls
end
local function redraw()
  Stubs.lvgl.trees = {}
  w.state.pendingBuildUI = true
  run(3)
end
-- From here on the flight controller answers nothing but who it is, its status and the clock.
local function silent() w.mute = setmetatable({}, { __index = function(_, cmd) return cmd ~= UID and cmd ~= 101 and cmd ~= 246 end }) end
local function settled(n) run(n or 420) redraw() end

-- One page of every shared way to read: a control record, a profile record, a basic profile, a governor record, a sequence,
-- a read of the page's own, and Battery, which shows the model's file beside the flight controller's record.
for _, id in ipairs({ "setup_controls_beepers_configuration_page", "flight_tuning_advanced_rescue_page", "flight_tuning_rates_page",
  "setup_governor_time_page", "setup_alignment_page", "setup_mixer_trims_page", "setup_power_battery_page" }) do
  newWorld()
  silent()
  reopenPage(id, true, true)
  settled()
  local said, controls = screen(SENTENCE)
  check(said, id .. ": a failed read is said")
  check(controls == 0, id .. ": and none of the starting values stands there to be changed", controls)

  -- Reload, answered this time: the page with its values, and the sentence is gone.
  w.mute = {}
  hidden("onReload")(true)
  if w.confirm then w.confirm.confirm() end
  settled(200)
  said, controls = screen(SENTENCE)
  check(not said and controls > 0, id .. ": after a Reload that was answered the values are there", controls)
  check(w.page.canSave() == true, id .. ": and can be saved (control)")

  -- A read that fails later, while the values stand: Save goes on, so nothing is said.
  silent()
  Msp().getState().queue:add({ command = 101 + 4096, processReply = function() end, errorHandler = function() end })
  settled()
  said, controls = screen(SENTENCE)
  check(not said and controls > 0, id .. ": a later read that fails leaves the values that were read", controls)
end

-- Info shows lines that need no flight controller, the suite's version first of all, and MSP Experiments its rows: they stay on
-- the screen, and "Loading failed" stands among them.
for _, case in ipairs({ { "diagnostics_info_page", { "EdgeTX Version", "MSP Transport" } }, { "developer_msp_experiments_page", { "UINT8 (0-255)" } } }) do
  newWorld()
  reopenPage("diagnostics_info_page", true, true)
  -- The developer pages are not in this menu; the host draws whatever page the menu names.
  w.state.menu.getCurrentMenuId = function() return case[1] end
  settled(60)
  w.page = hidden("getActivePageModule")()
  silent()
  hidden("onReload")(true)
  if w.confirm then w.confirm.confirm() end
  settled(700)
  local failure
  local function look(node, seen)
    if type(node) ~= "table" or seen[node] then return end
    seen[node] = true
    if type(node.text) == "string" and string.find(node.text, "Loading failed", 1, true) then failure = node.text end
    for _, child in pairs(node) do look(child, seen) end
  end
  look(Stubs.lvgl.trees, {})
  check(failure ~= nil, case[1] .. ": without an answer the failed read is said")
  for _, text in ipairs(case[2]) do check(screen(text), case[1] .. ": and '" .. text .. "' is still on the screen") end
end

-- The mark belongs to one visit. A read of an earlier visit that fails late says nothing about the page opened since, and
-- the page opened again starts without it.
do
  local id = "setup_controls_beepers_configuration_page"
  newWorld()
  silent()
  reopenPage(id, true, true)
  run(3)
  local earlier = Msp().getState().pageVisit
  local late = { command = 184, __pageVisit = earlier }
  run(420)
  check(earlier and earlier.readFailed == true, "one visit: the failed read is noted on it (control)")
  -- Left for its menu, and opened again from there.
  local menu = w.state.menu
  assert(menu.openRootEntry("configuration", "setup"), "the menu refused Setup")
  w.state.pendingBuildUI = true
  run(10)
  w.mute = {}
  for _, target in ipairs({ "controls_menu", "beepers_menu", id }) do
    for _, entry in ipairs((menu.menus[menu.getCurrentMenuId()] or {}).pages or {}) do
      if entry.menuId == target then w.state.pendingMenuOpen = entry.id end
    end
    run(10)
  end
  assert(menu.getCurrentMenuId() == id, "the page did not open again, but " .. tostring(menu.getCurrentMenuId()))
  run(200)
  local now = Msp().getState().pageVisit
  check(now ~= nil and now ~= earlier, "one visit: the page opened again is another visit (control)")
  check(now and now.readFailed == nil, "one visit: which starts without the mark")
  Msp().notePageFailure(late)
  check(now and now.readFailed == nil, "one visit: a late failure of the earlier one does not set it")
  late.__pageVisit = now
  Msp().notePageFailure(late)
  check(now and now.readFailed == true, "one visit: one of its own does (control)")
end

-- A reply the page's parser rejects is a failed read as well.
do
  newWorld()
  local dynamic = FC.dynamicReply
  FC.dynamicReply = function(cmd, data) if cmd == 184 then return { 1 } end return dynamic(cmd, data) end
  reopenPage("setup_controls_beepers_configuration_page", true, true)
  settled(200)
  check(screen(SENTENCE), "a short reply: a failed read is said")
end

finish()
