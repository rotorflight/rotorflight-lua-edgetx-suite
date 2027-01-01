-- A change on a long settings page rebuilds it only where rows appear or disappear. A rebuild puts
-- the rotary focus back on the page's first control, so the next turn of the wheel goes there and not
-- to the row after the one just changed. On Setup > Controls > Beepers > Configuration and DShot,
-- Blackbox > Logging and Failsafe no change rebuilds: the "Unsaved changes" line reads its text on
-- every pass, and Failsafe's value field greys or frees itself from the channel's mode as it is now.
-- On Settings > Audio > Events only a switch that other rows are drawn under rebuilds; every other
-- switch and every choice keeps the page as it is. Every row's `?` on the first three pages opens the
-- suite's own help view; the radio's message box would stop the tool's run() while it is up. Builds
-- the real pages through ui/home.lua on the accounting stubs and calls each control's `set` the way
-- EdgeTX does.
--   lua5.3 bin/ui/verify_no_rebuild_on_change.lua
local NAME = "no rebuild on change"
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
-- The Beepers editors belong to an accepted record, so exercise actual editable
-- rows, rather than the defaults left behind by an unanswered wire request.
FC.replies[184] = assert(loadfile("src/rfsuite/tasks/msp/api/beeper_config.lua"))().simulatorResponse
FC.replies[77] = assert(loadfile("src/rfsuite/tasks/msp/api/rxfail_config.lua"))().simulatorResponse
FC.replies[36] = assert(loadfile("src/rfsuite/tasks/msp/api/feature_config.lua"))().simulatorResponse
FC.replies[80] = assert(loadfile("src/rfsuite/tasks/msp/api/blackbox_config.lua"))().simulatorResponse
-- A page reads once the flight controller has told its API version.
FC.replies[1] = { 0, 12, 9 }
Stubs.installTool()

local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
Home.init({})
for _ = 1, 40 do Stubs.tick(); Home.run(0) end

local state = assert(find(Home.run, "state"), "home state missing")
local M = assert(find(Home.run, "M"), "home module table missing")
local ensure = assert(find(Home.run, "ensurePageRegistry"), "page registry loader missing")
state.initialLoad = false
state.hosted = false
ensure()

local current
local menu = state.menu
local realId, realRoot = menu.getCurrentMenuId, menu.isRoot
menu.getCurrentMenuId = function() return current end
menu.isRoot = function() return false end

-- The page's body as built: the children of its page node, in creation order. A page that reads
-- the flight controller first builds its rows when the read is in, so passes run until it is.
local function open(menuId)
  current = menuId
  Stubs.lvgl.trees = {}
  M.buildUI()
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  state.pendingBuildUI = false
  local trees = Stubs.lvgl.trees
  for t = #trees, 1, -1 do
    for _, node in ipairs(trees[t]) do
      if type(node) == "table" and node.type == "page" then return node.children end
    end
  end
  return {}
end

-- Every control of a type, with the text of the label drawn before it (its row's label).
local function controls(body, kind)
  local found, label = {}, nil
  for _, node in ipairs(body) do
    if node.type == "label" and type(node.text) == "string" then label = node.text end
    if node.type == kind then found[#found + 1] = { node = node, label = label } end
  end
  return found
end

-- Whether a `set` asked for a rebuild.
local function rebuilds(node, value)
  state.pendingBuildUI = false
  node.set(value)
  local asked = state.pendingBuildUI == true
  state.pendingBuildUI = false
  return asked
end

local function flip(entry)
  return rebuilds(entry.node, entry.node.get() and 0 or 1)
end

-- The "Unsaved changes" line: one label whose text is read on every pass.
local function unsavedLine(body)
  for _, node in ipairs(body) do
    if node.type == "label" and type(node.text) == "function" then return node end
  end
end

-- Pages that rebuilt only for that line.
local LINE_PAGES = {
  { id = "setup_controls_beepers_configuration_page", name = "Beepers Configuration", toggles = 17, choices = 0 },
  { id = "setup_controls_beepers_dshot_page", name = "Beepers DShot", toggles = 2, choices = 1 },
  { id = "setup_controls_blackbox_logging_page", name = "Blackbox Logging", toggles = 18, choices = 0 },
}
for _, spec in ipairs(LINE_PAGES) do
  local body = open(spec.id)
  local page = assert(find(Home.run, "getActivePageModule"))()
  equal(page.canSave(), true, spec.name .. ": complete record accepted before editing (control)")
  local line = unsavedLine(body)
  equal(type(line), "table", spec.name .. ": the unsaved line is always drawn")
  if line then equal(line.text(), "", spec.name .. ": the unsaved line is empty before a change") end
  local toggles, choices = controls(body, "toggle"), controls(body, "choice")
  equal(#toggles, spec.toggles, spec.name .. ": the switches are built (control)")
  equal(#choices, spec.choices, spec.name .. ": the choices are built (control)")
  local asked = 0
  for _, entry in ipairs(toggles) do if flip(entry) then asked = asked + 1 end end
  for _, entry in ipairs(choices) do if rebuilds(entry.node, entry.node.get() == 1 and 2 or 1) then asked = asked + 1 end end
  equal(asked, 0, spec.name .. ": no switch or choice rebuilds the page")
  if line then equal(line.text() ~= "", true, spec.name .. ": the unsaved line shows after a change") end
end

-- Each row's `?` there opens the suite's help view with that row's text, while run() goes on and the
-- link is looked at on every pass: lost behind the help, the page is left like any other.
do
  local messages = 0
  local realMessage = _G.lvgl.message
  _G.lvgl.message = function() messages = messages + 1 end
  for _, spec in ipairs(LINE_PAGES) do
    local body = open(spec.id)
    local pressed, opened, titles = 0, 0, {}
    local label
    for _, node in ipairs(body) do
      if node.type == "label" and type(node.text) == "string" then label = node.text end
      if node.type == "button" and node.text == "?" then
        pressed = pressed + 1
        state.helpContent, state.helpPageTitle = nil, nil
        node.press()
        if type(state.helpContent) == "string" and state.helpContent ~= "" and state.helpPageTitle == label then
          opened = opened + 1
        else
          titles[#titles + 1] = tostring(label)
        end
      end
    end
    equal(pressed, spec.toggles + spec.choices, spec.name .. ": every row has its ? (control)")
    equal(opened, pressed, spec.name .. ": every row's ? opens the suite's help view, not " .. table.concat(titles, ", "))
    -- The last one stays open while the link goes: the passes see it and the help is closed with the page.
    local realRSSI = _G.getRSSI
    for _ = 1, 40 do Stubs.tick(); Home.run(0) end
    equal(type(state.helpContent), "string", spec.name .. ": the help stays while the link is up (control)")
    local realBack, backs = menu.goBack, 0
    menu.goBack = function() backs = backs + 1 return false end
    _G.getRSSI = function() return 0, 45, 42 end
    for _ = 1, 60 do Stubs.tick(); Home.run(0) end
    equal(state.helpContent, nil, spec.name .. ": a link lost behind the help closes it")
    equal(backs >= 1, true, spec.name .. ": and the tool goes back from the page")
    menu.goBack = realBack
    _G.getRSSI = realRSSI
    for _ = 1, 200 do Stubs.tick(); Home.run(0) end
    state.helpContent, state.helpPageTitle = nil, nil
    state.pendingBuildUI = false
  end
  equal(messages, 0, "no row's ? opens the radio's own message box")
  _G.lvgl.message = realMessage
end

-- Beepers Configuration shows no row for bits 10 and 11 (the accelerometer calibration conditions the
-- firmware never sounds). Both pages that write the beeper configuration send back what the flight
-- controller holds there, set or clear, while the change made on the page is written.
local function savedMask(menuId, heldLow, heldHigh, change)
  local getPage = find(Home.run, "getActivePageModule")
  -- Each case starts from a closed page, so its open reads the flight controller again.
  for _ = 1, 60 do Stubs.tick(); Home.run(0) end
  local before = getPage and getPage()
  if type(before) == "table" and type(before.onClose) == "function" then before.onClose() end
  -- The session holds the opposite of what the flight controller will report, so a mask taken from
  -- the session instead of the read fails the checks below.
  local session = _G.rfsuite and _G.rfsuite.session
  if type(session) == "table" then
    session.setup_beepers = session.setup_beepers or {}
    session.setup_beepers.beeper_off_flags = (heldHigh == 0x0C) and 0 or 0x0C00
  end
  local written, reads = nil, 0
  local prevReply = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    -- A save reads back what it wrote.
    if cmd == 184 and written then return written end
    if cmd == 184 then reads = reads + 1; return { heldLow, heldHigh, 0x00, 0x00, 1, 0x00, 0x00, 0x00, 0x00 } end
    if cmd == 185 then written = data; return {} end
    if prevReply then return prevReply(cmd, data) end
  end
  local body = open(menuId)
  equal(reads >= 1, true, menuId .. ": the open read the flight controller's beeper configuration (control)")
  local page = getPage and getPage()
  local changed = change(body)
  if changed and type(page) == "table" and type(page.onSave) == "function" then
    page.onSave({})
    for _ = 1, 120 do Stubs.tick(); Home.run(0); if written then break end end
    -- The save goes on after its write, and its notice closes by itself.
    for _ = 1, 600 do Stubs.tick(); Home.run(0); if not state.saveOverlayVisible then break end end
    equal(state.saveOverlayVisible, false, menuId .. ": the save ended and its notice closed (control)")
  end
  FC.dynamicReply = prevReply
  if not written then return nil, body end
  return (written[1] or 0) | ((written[2] or 0) << 8) | ((written[3] or 0) << 16) | ((written[4] or 0) << 24), body, written
end

local function labelled(body, kind, label)
  for _, entry in ipairs(controls(body, kind)) do
    if entry.label == label then return entry end
  end
end

for _, held in ipairs({ { name = "set", high = 0x0C }, { name = "clear", high = 0x00 } }) do
  local mask = savedMask("setup_controls_beepers_configuration_page", 0x00, held.high, function(body)
    if held.name == "set" then
      equal(labelled(body, "toggle", "ACC calibration") == nil and labelled(body, "toggle", "ACC calibration fail") == nil, true,
        "Beepers Configuration: no row for the two accelerometer calibration conditions")
      equal(#controls(body, "toggle"), 17, "Beepers Configuration: the other 17 conditions keep their rows (control)")
    end
    local gyro = labelled(body, "toggle", "Gyro calibrated")
    if gyro then gyro.node.set(0); return true end
  end)
  equal(type(mask), "number", "Beepers Configuration, bits 10/11 " .. held.name .. ": Save sends the beeper configuration (control)")
  if mask then
    equal(mask & 0x0C00, held.high << 8, "Beepers Configuration: bits 10 and 11 " .. held.name .. " on the flight controller stay " .. held.name .. " after a save")
    equal(mask & 0x0001, 0x0001, "Beepers Configuration, bits 10/11 " .. held.name .. ": the switch changed on the page is written (control)")
  end
  local dmask, _, dwritten = savedMask("setup_controls_beepers_dshot_page", 0x00, held.high, function(body)
    local tone = controls(body, "choice")[1]
    if tone then tone.node.set(3); return true end
  end)
  equal(type(dmask), "number", "ESC Beacon, bits 10/11 " .. held.name .. ": Save sends the beeper configuration (control)")
  if dmask then
    equal(dmask & 0x0C00, held.high << 8, "ESC Beacon: bits 10 and 11 " .. held.name .. " on the flight controller stay " .. held.name .. " after a save")
    equal(dwritten[5], 3, "ESC Beacon, bits 10/11 " .. held.name .. ": the tone changed on the page is written (control)")
  end
end

-- Failsafe: a channel's mode greys or frees its value field as it is now, without a rebuild.
do
  local body = open("setup_controls_failsafe_page")
  local page = assert(find(Home.run, "getActivePageModule"))()
  equal(page.canSave(), true, "Failsafe: complete record accepted before editing (control)")
  local line = unsavedLine(body)
  equal(type(line), "table", "Failsafe: the unsaved line is always drawn")
  local modes, values = controls(body, "choice"), controls(body, "numberEdit")
  equal(#modes, 18, "Failsafe: one mode choice per channel (control)")
  equal(#values, #modes, "Failsafe: one value field per channel (control)")
  local asked, live = 0, 0
  for i, entry in ipairs(modes) do
    local field = values[i] and values[i].node
    local free = {}
    for idx = 1, #entry.node.values do
      if rebuilds(entry.node, idx) then asked = asked + 1 end
      if field and field.active and field.active() then free[#free + 1] = entry.node.values[idx] end
    end
    if #free == 1 and free[1] == "Set" then live = live + 1 end
  end
  equal(asked, 0, "Failsafe: no mode change rebuilds the page")
  equal(live, #modes, "Failsafe: each value field is editable in the mode Set alone, read as the mode is now")
  if line then equal(line.text() ~= "", true, "Failsafe: the unsaved line shows after a change") end
end

-- Audio events, Link: the switches other rows are drawn under rebuild; the rest do not.
local GATING = { ["Link Quality"] = true, ["Telemetry Lost"] = true, ["Telemetry Dropouts"] = true,
  ["TX Power"] = true, ["RSSI"] = true, ["Downlink"] = true, ["SNR"] = true, ["Downlink SNR"] = true }
do
  local body = open("settings_audio_events_link_page")
  local gating, plain, wrong, shipped = 0, 0, {}, {}
  for _, entry in ipairs(controls(body, "toggle")) do
    local on = entry.node.get()
    local asked = flip(entry)
    if GATING[entry.label] then
      gating = gating + 1
      -- One that is on as shipped goes off and on again, so that all of them are on behind this.
      if on == true or on == 1 then
        shipped[#shipped + 1] = entry.label
        asked = flip(entry) and asked
      end
      if not asked then wrong[#wrong + 1] = tostring(entry.label) .. " did not rebuild" end
    else
      plain = plain + 1
      if asked then wrong[#wrong + 1] = tostring(entry.label) .. " rebuilt" end
    end
  end
  equal(gating, 8, "Link: the eight alert switches are built (control)")
  equal(plain >= 2, true, "Link: switches no row is drawn under are built (control)")
  equal(table.concat(shipped, ", "), "Telemetry Lost", "Link: the alert that is on as shipped")
  equal(table.concat(wrong, "; "), "", "Link: only the switches rows are drawn under rebuild")
  -- With the alerts on, their Raise Volume switches are drawn; none of them rebuilds.
  body = open("settings_audio_events_link_page")
  local raises, raisesAsked = 0, 0
  for _, entry in ipairs(controls(body, "toggle")) do
    if entry.label == "Raise Volume" then
      raises = raises + 1
      if flip(entry) then raisesAsked = raisesAsked + 1 end
    end
  end
  equal(raises, 8, "Link: each alert's Raise Volume is drawn once the alert is on (control)")
  equal(raisesAsked, 0, "Link: Raise Volume does not rebuild")
  local choiceAsked = 0
  for _, entry in ipairs(controls(body, "choice")) do
    if rebuilds(entry.node, entry.node.get() == 1 and 2 or 1) then choiceAsked = choiceAsked + 1 end
  end
  equal(choiceAsked, 0, "Link: no choice rebuilds")
end

-- A switch that enables a row below it, without drawing it, frees or greys that row as it is now.
local function enabledRow(menuId, page, switchLabel, rowLabel, kind)
  local body = open(menuId)
  local switch, row
  for _, entry in ipairs(controls(body, "toggle")) do
    if entry.label == switchLabel then switch = entry end
  end
  for _, entry in ipairs(controls(body, kind)) do
    if entry.label == rowLabel then row = entry.node end
  end
  equal(type(switch) == "table" and type(row) == "table", true, page .. ": " .. switchLabel .. " and " .. rowLabel .. " are built (control)")
  if not (switch and row and row.active) then
    equal(row and type(row.active), "function", page .. ": " .. rowLabel .. " has an active getter")
    return
  end
  if switch.node.get() then flip(switch) end
  equal(row.active(), false, page .. ": " .. rowLabel .. " is greyed while " .. switchLabel .. " is off")
  equal(flip(switch), false, page .. ": turning " .. switchLabel .. " on does not rebuild")
  equal(row.active(), true, page .. ": " .. rowLabel .. " is editable once " .. switchLabel .. " is on")
  equal(flip(switch), false, page .. ": turning " .. switchLabel .. " off does not rebuild")
  equal(row.active(), false, page .. ": " .. rowLabel .. " is greyed again")
end
enabledRow("settings_audio_events_link_page", "Link", "Own Maximum", "Maximum (mW)", "choice")
enabledRow("settings_audio_events_connect_page", "Connect", "Pack Not Full", "Margin (mV/cell)", "numberEdit")

-- Audio events, Fuel: Finer below frees Finer step through its live getter, without a rebuild.
do
  local body = open("settings_audio_events_fuel_page")
  local smartFuel
  for _, entry in ipairs(controls(body, "toggle")) do
    if entry.label == "SmartFuel" then smartFuel = entry end
  end
  equal(type(smartFuel), "table", "Fuel: the SmartFuel switch is built (control)")
  if smartFuel and not smartFuel.node.get() then
    equal(flip(smartFuel), true, "Fuel: SmartFuel, which rows are drawn under, rebuilds (control)")
    body = open("settings_audio_events_fuel_page")
  end
  local below, step
  for _, entry in ipairs(controls(body, "choice")) do
    if entry.label == "Finer below" then below = entry.node end
    if entry.label == "Finer step" then step = entry.node end
  end
  equal(type(below) == "table" and type(step) == "table", true, "Fuel: Finer below and Finer step are built (control)")
  if below and step then
    equal(rebuilds(below, 1), false, "Fuel: Finer below set to Off does not rebuild")
    equal(step.active(), false, "Fuel: Finer step is greyed with Finer below Off")
    equal(rebuilds(below, 2), false, "Fuel: Finer below set to a level does not rebuild")
    equal(step.active(), true, "Fuel: Finer step is editable with Finer below at a level")
  end
end

menu.getCurrentMenuId, menu.isRoot = realId, realRoot

print(string.format("%s: %d checks, %d failures", NAME, checks, failures))
if failures > 0 then os.exit(1) end
