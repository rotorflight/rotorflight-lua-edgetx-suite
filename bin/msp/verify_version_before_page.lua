-- No page reads from a flight controller, or writes to it, before that one has told its API version. A page decides by the version what it
-- asks for and which fields a record has, and some take an unknown one for an old firmware, others for a new one. Two things
-- keep that from mattering: the menu opens a page only on a connection that stands, and what a page that is held open over
-- a lost link asks for waits in the queue until the flight controller has said who it is, which it is asked after its version.
-- A menu that is up over a short loss opens its pages all the same: there the page's own read waits for the version.
-- The real dashboard with the real tool, menu, pages and queue on a scripted flight controller. Pages are opened through the menu here, never put up directly.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_version_before_page.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("version before page")

local function version() return tostring(_G.rfsuite.session.apiVersion) end
local function known() return string.match(version(), "^12%.") ~= nil end
-- The way to a page: the ids of the entries to press, from a section of the menu down.
local function wayTo(menu, id)
  local function down(entry, seen)
    if entry.menuId == id then return { entry.id } end
    if seen[entry.menuId or entry] then return nil end
    seen[entry.menuId or entry] = true
    for _, child in ipairs((menu.menus[entry.menuId] or {}).pages or {}) do
      local way = down(child, seen)
      if way then table.insert(way, 1, entry.id) return way end
    end
  end
  for _, entry in ipairs(menu.sectionPages or {}) do
    local way = down(entry, {})
    if way then return way end
  end
end
local function press(menu, section, way)
  if not menu.openRootEntry(section, way[1]) then return false end
  for i = 2, #way do if not menu.openEntry(way[i]) then return false end end
  return true
end

-- ─── From the menu, pressed on every pass from the moment the link comes up ─────────────────────
for _, silent in ipairs({ false, true }) do
  for _, id in ipairs({ "setup_servos_pwm_page", "setup_servos_bus_page", "setup_controls_adjustments_page", "setup_power_battery_page",
    "setup_radio_config_page", "flight_tuning_advanced_tail_rotor_page" }) do
    local label = id .. (silent and ", version never answered" or "")
    newWorld()
    lose(60)
    local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
    w.full = true
    assert(Host.request(w.widget, "settings_general_page", false), "the tool was refused")
    assert(run(80, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "the tool did not open")
    w.home = w.widget._toolHost.home
    w.state = find(w.home.run, "state")
    local menu = w.state.menu
    menu.setUserLevel(3)
    for _, section in ipairs(_G.rfsuite.require("app/manifest.lua").sections) do
      if section.id == "configuration" then menu.sectionPages = section.pages end
    end
    local way = assert(wayTo(menu, id), "no way to " .. id)
    check(not known(), label .. ": no version while the link is down (control)", version())
    back("A")
    if silent then w.mute = { [1] = true } end
    local opened
    for _ = 1, 260 do
      if menu.getCurrentMenuId() ~= id and press(menu, "configuration", way) then w.state.pendingBuildUI = true end
      if menu.getCurrentMenuId() == id and opened == nil then opened = version() end
      pass()
    end
    if silent then
      check(opened == nil, label .. ": the menu does not open it", opened)
    else
      check(opened ~= nil and string.match(opened, "^12%.") ~= nil, label .. ": the menu opens it once the version is there", opened)
    end
  end
end

-- ─── Held open over a lost link by the notice of a failed save, then Reload ─────────────────────
for _, case in ipairs({ { "setup_servos_pwm_page", 212, 42 }, { "setup_servos_bus_page", 212, 42 }, { "setup_mixer_trims_page", 43, 42 } }) do
  local id, write, first = case[1], case[2], case[3]
  openPage(id, false)
  w.mute = { [write] = true }
  find(w.page.onSave, "ui").dirty = true
  save()
  run(5)
  lose(60)
  check(pageOpen() and w.state.menu.getCurrentMenuId() == id, id .. ": held open over the loss (control)")
  local from = w.cycle
  back("A")
  run(2)
  if Pipeline().hasOutcome() then Pipeline().dismiss() end
  check(not known(), id .. ": Reload is pressed before the version is there (control)", version())
  hidden("onReload")(true)
  if w.confirm then w.confirm.confirm() end
  local early
  run(260, function()
    if not early and got("A", from, { [first] = true }) ~= "" then early = version() end
  end)
  check(early ~= nil and string.match(early, "^12%.") ~= nil, id .. ": its first read goes out once the version is there", early)
end

-- ─── From a menu that was up over a short loss, pressed on every pass behind it ─────────────────
-- Without its id the page belongs to the link of the moment, and the queue alone would let its read go first.
for _, case in ipairs({ { "setup_esc_motors_throttle_page", "throttle", 131 }, { "setup_esc_motors_telemetry_page", "telemetry", 123 } }) do
  local id, entry, read = case[1], case[2], case[3]
  for _, answer in ipairs({ "with its id", "without its id", "without a version" }) do
    local tooEarly, opened, wrong = nil, 0, nil
    for delay = 0, 4 do
      openPage(id, false)
      local menu = w.state.menu
      menu.goBack()
      w.state.pendingBuildUI = true
      run(20)
      lose(8)
      assert(pageOpen() and not known(), "the menu is not up over the loss")
      local from = w.cycle
      back("A")
      if answer == "without its id" then w.mute = { [UID] = true }
      elseif answer == "without a version" then FC.replies[1] = { 0, 12 } end
      local pressed, asked = nil, 0
      for pressedAt = 0, 200 do
        if pressedAt >= delay and not pressed and menu.openEntry(entry) then
          pressed, w.state.pendingBuildUI = true, true
          if not known() then opened = opened + 1 end
        end
        local before = #w.requests
        pass()
        -- The page's own: a connect task asks for one of the two records as well, under a name of its own.
        for i = before + 1, #w.requests do
          local request = w.requests[i]
          if request.cmd == read and request.at > from and request.client == w.queue.defaultClient then
            asked = asked + 1
            if not known() then tooEarly = delay end
          end
        end
      end
      if not pressed or menu.getCurrentMenuId() ~= id then wrong = "pressed " .. delay .. " passes behind the return: not opened" end
      -- Opened before the link was taken for up, the page is of the one before: without an id nothing is sent for it.
      local ofOldLink = delay == 0 and answer ~= "with its id"
      local due = (answer == "without a version" or ofOldLink) and 0 or 1
      -- What was read before the id was there is read once more behind it (M.wakeup in lib/settings_core/record_reader.lua).
      if asked ~= due and not (answer == "with its id" and asked == 2) then wrong = "pressed " .. delay .. " passes behind the return: " .. asked end
    end
    local label = id .. " from its open menu, answered " .. answer
    check(opened > 0, label .. ": it opens before the version is there (control)", opened)
    check(tooEarly == nil, label .. ": but reads nothing before that", "pressed " .. tostring(tooEarly) .. " passes behind the return")
    check(wrong == nil, label .. (answer == "without a version" and ": and not at all" or ": and then its record"), wrong)
  end
end

finish()
