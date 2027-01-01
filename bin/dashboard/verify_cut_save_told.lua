-- A save that the model's arming cuts while the tool closes is told on the dashboard, once the model is read as disarmed again.
-- The real dashboard, tool host, tool, queue and save pipeline on the accounting stubs. Offline, from the repository root:
--   lua5.3 bin/dashboard/verify_cut_save_told.lua [--verbose]
-- The model is armed at different moments of the save. No pixels, no hardware. Exit status: 0 green, 1 failed expectations.
local verbose = arg and arg[1] == "--verbose"
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. (detail ~= nil and ": " .. tostring(detail) or "")) end
end
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API = "src/rfsuite/tasks/msp/api"
local FILES = {}
do
  local p = assert(io.popen('ls -1 "' .. API .. '"'))
  for line in p:lines() do if string.sub(line, -4) == ".lua" then FILES[#FILES + 1] = line end end
  p:close()
end
local function find(fn, wanted, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted and value ~= nil then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local CUT, RUNNING, RESTART = "Save cut short by arming", "may already be in use", "restart could not be confirmed"
local UNSURE = "Armed before the save was confirmed"
local READ_BACK = { [43] = 42, [11] = 10, [37] = 36, [91] = 90 }
local widget, linkUp, armedSeen
local silent -- the arm sensors have stopped: their last value stands and is not current
local reached -- how often each command came to the flight controller since the page was read
-- How often it stands in the scene and is not hidden. A sentence can go over several rows.
local function shown(text)
  local rows, seen = {}, {}
  local function walk(node)
    if type(node) ~= "table" or seen[node] then return end
    seen[node] = true
    if type(node.text) == "string" and (type(node.visible) ~= "function" or node.visible()) then rows[#rows + 1] = node.text end
    for i = 1, #node do walk(node[i]) end
    for k, v in pairs(node) do if type(k) ~= "number" then walk(v) end end
  end
  walk(Stubs.lvgl.trees)
  local _, n = string.gsub(table.concat(rows, " "), text, "")
  return n
end
local function told() return math.max(shown(CUT) + shown(UNSURE), shown(RESTART)) end
local function pass(n, event, stop)
  for i = 1, n do
    Stubs.tick()
    widget.refresh(widget, event, nil)
    if Stubs.sensors["ARM"] == 1 and widget._toolHost == nil and told() > 0 then armedSeen = armedSeen + 1 end
    if stop and stop() then return i end
  end
end
local function shared() return _G.rfsuite.tasks.savePipeline end

local function connect()
  Stubs.clearCard() Stubs.install(".") FC.install(Stubs) Stubs.reset() FC.reset()
  FC.loadReplies(API, FILES)
  Stubs.installTool()
  -- It takes every write, and answers a read with what was written.
  reached, silent = {}, false
  FC.dynamicReply = function(cmd, data)
    reached[cmd] = (reached[cmd] or 0) + 1
    if READ_BACK[cmd] then FC.replies[READ_BACK[cmd]] = { table.unpack(data) } end
    return FC.replies[cmd] or {}
  end
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 0, ["Capa"] = 0, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
    ["1RSS"] = -42, ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0, ["TPWR"] = 25, ["RFMD"] = 29 }) do
    Stubs.sensors[k] = v
  end
  linkUp, armedSeen = true, 0
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local value = _G.getValue
  _G.getValue = function(name) if Stubs.sensors[name] ~= nil and not linkUp then return 0 end return value(name) end
  _G.getSourceValue = function(name)
    if Stubs.sensors[name] == nil then return nil end
    local current = linkUp and not (silent and (name == "ARM" or name == "ARMD"))
    return Stubs.sensors[name], current, current
  end
  widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  assert(pass(900, 0, function() return widget.connectionReady == true and widget.built == true and widget.state.fblConnected == true end),
    "the dashboard did not connect")
  pass(60, 0)
end

local page, state
local function openPage(id)
  assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua").request(widget, id), "the tool is refused")
  assert(pass(600, 0, function()
    local home = widget._toolHost and widget._toolHost.home
    if not home or widget._toolHost.phase ~= "run" then return false end
    state = state or find(home.run, "state")
    page = (find(home.run, "getActivePageModule") or function() end)()
    return page and page.canSave and page.canSave() == true
  end), "the page was never read")
end
local function onSave() return page.onSave({ requestRebuild = function() end, reportSave = function() end }) end
local CASES = {
  -- restarts the flight controller; nothing but its press; restarts nothing
  { "Configuration", "setup_configuration_page", function() find(page.onSave, "ui").dirty = true end, onSave },
  { "Configuration, only pressed", "setup_configuration_page", function() find(page.onSave, "ui").dirty = true end,
    function() state.pendingSaveAction = onSave end },
  { "Swash Geometry", "setup_mixer_swashgeometry_page", function()
    local ui = find(page.onSave, "ui")
    ui.config.swash_phase = ui.config.swash_phase + 7
    ui.dirty = true
  end, onSave },
}
-- The save, full screen left right behind it, and `flip` passes later the model armed (nil: never). `instead`: what happens
-- then in its place. `open`: full screen is not left, the arming closes the tool.
local function leg(case, flip, instead, open)
  connect()
  state = nil
  openPage(case[2])
  case[3]()
  reached = {}
  case[4]()
  if flip then
    pass(flip, open and 0 or nil)
    if instead then instead() else Stubs.sensors["ARM"] = 1 end
  end
  pass(150, open and 0 or nil, function() return widget._toolHost == nil end)
  pass(60, nil)
  local cut = shared() and shared().cutByArm
  return cut and cut.result
end
local function disarm()
  Stubs.sensors["ARM"] = 0
  return pass(60, nil, function() return told() > 0 end)
end

local kinds = {}
for _, case in ipairs(CASES) do
  local cuts = 0
  for flip = 0, 14, 2 do
    local label = case[1] .. ", armed " .. flip .. " passes behind the close"
    local cut = leg(case, flip)
    check(armedSeen == 0, label .. ": nothing is said while it is armed", armedSeen)
    local held = false
    for _, entry in pairs(shared().pending) do held = held or entry.result.saved ~= true or entry.result.reboot and entry.result.rebootProven == nil end
    local outcome = shared().outcome and shared().outcome.result
    held = held or outcome ~= nil and (outcome.saved ~= true or outcome.reboot and outcome.rebootProven == nil)
    check((cut ~= nil) == held, label .. ": the mark goes with a save that is not through", tostring(cut ~= nil) .. ", " .. tostring(held))
    local at = disarm()
    if cut then
      cuts = cuts + 1
      kinds[cut.saved and "stored" or cut.commitSent and "unsure" or cut.sentAny and "sent" or "unsent"] = true
      check(at ~= nil, label .. ": told behind the disarm", at)
      -- By what came to the flight controller, whatever the suite holds of it.
      local wrote = reached[11] or reached[91] or reached[37] or reached[43] or reached[171] or reached[250]
      check(wrote == nil or shown(RUNNING) + shown(UNSURE) + shown(RESTART) > 0, label .. ": where something arrived it says that it may be in use")
      check(shown(RESTART) == 0 or reached[250] ~= nil and case[1] ~= "Swash Geometry", label .. ": the restart is spoken of behind the EEPROM write only")
      check(reached[250] == nil or shown(CUT) == 0, label .. ": behind the EEPROM write it does not say that the save was cut")
      local unsure = not cut.saved and cut.commitSent == true
      local restart = cut.saved or unsure and cut.reboot
      check(shown(CUT) == ((cut.saved or unsure) and 0 or 1) and shown(UNSURE) == (unsure and 1 or 0) and shown(RESTART) == (restart and 1 or 0)
        and shown(RUNNING) == (not cut.saved and not unsure and cut.sentAny and 1 or 0), label .. ": the sentence is the one for it",
        shown(CUT) .. " " .. shown(UNSURE) .. " " .. shown(RUNNING) .. " " .. shown(RESTART))
    else
      check(at == nil, label .. ": a save that came through is not told", at)
      check(reached[250] ~= nil and (case[1] == "Swash Geometry" or reached[68] ~= nil), label .. ": and it did come through")
    end
    Stubs.releaseCard()
  end
  check(leg(case, 5, nil, true) ~= nil and armedSeen == 0 and disarm() ~= nil, case[1] .. ", armed with the tool open: told behind the disarm")
  check(cuts > 0, case[1] .. ": saves are cut (control)", cuts)
  check(leg(case, nil) == nil and told() == 0, case[1] .. ", never armed: nothing is said")
  check(leg(case, 1, function() linkUp = false end) == nil, case[1] .. ", link lost instead: no mark")
  linkUp = true
  check(pass(400, nil, function() return told() > 0 end) == nil, case[1] .. ", link lost instead: nothing is said")
  Stubs.releaseCard()
end
check(kinds.stored and kinds.unsure and kinds.sent and kinds.unsent, "a save cut before, among and behind its writes (control)")

-- How long it stands.
local SWASH = CASES[3]
local function standing() assert(leg(SWASH, 1) and disarm(), "no cut save") end
standing()
pass(300, nil)
check(told() == 1, "it stands until something ends it", told())
widget.built = false
pass(30, nil)
check(told() == 1, "also over a scene built anew", told())
Stubs.sensors["ARM"] = 1
check(pass(10, nil, function() return widget.state.armed == true end) ~= nil and told() == 0, "armed again it is gone as soon as the dashboard has read it", told())
armedSeen = 0
pass(100, nil)
check(armedSeen == 0, "and stays away", armedSeen)
check(disarm() ~= nil, "it is back behind that flight")
pass(30, 0)
check(told() == 0, "not in full screen", told())
check(pass(60, nil, function() return told() > 0 end) ~= nil, "it is there again behind it")
-- Armed between two passes, whatever the next one does: nothing of the suite has read it yet, and the radio asks the line itself.
Stubs.sensors["ARM"] = 1
check(widget.state.armed ~= true and _G.rfsuite.require("tasks/msp/runtime.lua").getState().lastArmed ~= true and told() == 0,
  "gone before any pass has read the arm", told())
Stubs.sensors["ARM"] = 0
check(told() == 1, "and there again (control)", told())
_G.rfsuite.require("tasks/msp/runtime.lua").getState().lastArmed = true
check(widget.state.armed ~= true and told() == 0, "gone with the runtime's reading, ahead of the dashboard's", told())
_G.rfsuite.require("tasks/msp/runtime.lua").getState().lastArmed = false
silent = true
pass(5, nil)
check(told() == 0, "a disarm that is not current any more is none", told())
silent = false
check(pass(60, nil, function() return told() > 0 end) ~= nil, "read anew, it is")
linkUp = false
pass(100, nil)
linkUp = true
pass(500, nil)
check(widget.state.fblConnected == true and told() == 0 and shared().cutByArm == nil, "the link gone ends it", told())

check(leg(SWASH, 1) ~= nil, "cut once more (control)")
linkUp = false
pass(40, nil)
linkUp = true
pass(400, nil)
check(told() == 0 and shared().cutByArm ~= nil, "a link lost in the flight does not lose it")
check(disarm() ~= nil, "and it is told behind it")

assert(leg(SWASH, 1), "no cut save")
silent = true
Stubs.sensors["ARM"] = 0
check(pass(100, nil, function() return told() > 0 end) == nil, "the sensor gone silent in the flight: its old zero is no disarm")
silent = false
check(pass(100, nil, function() return told() > 0 end) ~= nil, "it is told once it is read again")

assert(leg(SWASH, 1), "no cut save")
shared().cutByArm.result.mcuId = "another"
check(disarm() == nil and shared().cutByArm == nil, "another flight controller is told nothing")

standing()
assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua").request(widget), "the tool is refused")
pass(60, 0)
-- Its texts are filled in by the packager.
check(shown("app.save.failed_title") == 1 and shared().cutByArm ~= nil, "the tool opened shows the notice of the save (control)",
  shown("app.save.failed_title"))
_G.rfsuite.require("tasks/msp/save_pipeline.lua").dismiss()
pass(100, nil)
check(widget._toolHost == nil and told() == 0 and shared().cutByArm == nil, "read there, it is not told again")

-- A page that puts its own words in the place of the notice does so while the tool closes, and nobody reads them.
assert(leg(SWASH, 5, function()
  shared().run.desc.onDone = function() _G.rfsuite.require("tasks/msp/save_pipeline.lua").dismiss() end
  Stubs.sensors["ARM"] = 1
end), "a page that takes the notice down as its save ends takes the line down too")
check(shared().outcome == nil and disarm() ~= nil, "the notice taken down by its page: the dashboard tells it all the same")
state = nil
openPage(SWASH[2])
SWASH[3]()
SWASH[4]()
pass(60, 0)
pass(100, nil)
check(shared().run == nil and told() == 0 and shared().cutByArm == nil, "that page saved again ends it", told())

-- Only pressed: it knows its flight controller too.
local unsent = assert(leg(CASES[2], 0), "no cut save")
check(unsent.mcuId ~= nil and unsent.mcuId == _G.rfsuite.session.mcu_id, "a save that had not begun is told to its own flight controller only", unsent.mcuId)

-- A save that restarts the flight controller is held for its page: another page's save leaves it.
assert(leg(CASES[1], 6) and disarm(), "no cut save")
state = nil
openPage(SWASH[2])
SWASH[3]()
SWASH[4]()
pass(60, 0)
pass(100, nil)
check(shared().run == nil and told() == 1, "another page saved, it still stands", told())
assert(_G.rfsuite.require("widgets/dashboard/tool_host.lua").request(widget, CASES[1][2]), "the tool is refused")
check(pass(300, 0, function() return shared().outcome ~= nil end) ~= nil, "its own page shows its notice (control)")
_G.rfsuite.require("tasks/msp/save_pipeline.lua").dismiss()
pass(100, nil)
check(told() == 0 and shared().cutByArm == nil, "its own page opened and the notice read there, it is gone", told())

-- The flight controller is armed before the radio knows: the save fails on it, and the arm is read only then. It takes
-- a Blackbox configuration without a word and leaves it as it was, and it answers the EEPROM write with an error.
local refuses -- the command from which on it is armed
do
  local push = Stubs.pushFrame
  Stubs.pushFrame = function(command, data)
    -- The reply's first frame: its command, and the error bit of its status.
    if refuses == 250 and command == 0x7B and (data[3] & 0x10) ~= 0 then
      if (data[3] >> 5) & 0x03 == 3 and data[4] == 250 or data[5] == 250 then data[3] = data[3] | 0x80 end
    end
    return push(command, data)
  end
end
local BLACKBOX = { "Blackbox", "setup_controls_blackbox_configuration_page", function()
  local ui = find(page.onSave, "ui")
  ui.cfg.denom = ui.cfg.denom + 1
  ui.dirty = true
end, onSave }
-- The save fails on the armed flight controller, and the radio reads the arm `later` passes behind it. `closes`: full screen
-- is left as the save has failed.
local function refusedLeg(case, command, later, between, closes, byPump)
  connect()
  state = nil
  openPage(case[2])
  local answer = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    if cmd == 81 and refuses == 81 then
      reached[cmd] = (reached[cmd] or 0) + 1
      return {}
    end
    return answer(cmd, data)
  end
  refuses = command
  case[3]()
  reached = {}
  case[4]()
  local failed = pass(300, 0, function() return shared().run == nil and shared().outcome ~= nil end)
  check(failed ~= nil and shared().outcome.status == "failed" and shared().cutByArm == nil and reached[command] ~= nil,
    case[1] .. ", refused at " .. command .. ": the save has failed ahead of the arm (control)", failed)
  if between then between() end
  pass(later, not closes and 0 or nil)
  check(not closes or (widget._toolHost == nil) == (later >= 25), case[1] .. ", refused at " .. command .. ": the tool closes (control)", later)
  local sentBefore = FC.served
  if byPump then
    -- The queue's own look takes the arm in, ahead of the next tick.
    local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
    Msp.getState().link.armedInPass = true
    Msp.getState().queue:add({ command = 1, payload = {} })
    sentBefore = FC.served
    Msp.pump(true)
    check(Msp.getState().lastArmed == true and shared().cutByArm ~= nil, "the arm taken in by the queue's own look: the save is marked")
  end
  Stubs.sensors["ARM"] = 1
  pass(150, not closes and 0 or nil, function() return widget._toolHost == nil end)
  pass(60, nil)
  check(FC.served == sentBefore, case[1] .. ", refused at " .. command .. ": nothing goes out behind the arm", FC.served - sentBefore)
  check(armedSeen == 0, case[1] .. ", refused at " .. command .. ": nothing is said while it is armed", armedSeen)
  refuses = nil
  return disarm()
end
for _, later in ipairs({ 0, 2, 10 }) do
  check(refusedLeg(BLACKBOX, 81, later) ~= nil and shown(RUNNING) == 1, "Blackbox left as it was, armed " .. later .. " passes behind it: told behind the disarm", told())
  Stubs.releaseCard()
  check(refusedLeg(SWASH, 250, later) ~= nil and shown(UNSURE) == 1, "the EEPROM write refused, armed " .. later .. " passes behind it: told behind the disarm", told())
  Stubs.releaseCard()
end
for _, later in ipairs({ 1, 5, 25 }) do
  check(refusedLeg(BLACKBOX, 81, later, nil, true) ~= nil and shown(RUNNING) == 1,
    "Blackbox left as it was, the tool closed, armed " .. later .. " passes behind it: told behind the disarm", told())
  Stubs.releaseCard()
end
check(refusedLeg(BLACKBOX, 81, 2, nil, nil, true) ~= nil, "the arm taken in by the queue's own look: told behind the disarm", told())
Stubs.releaseCard()
-- An earlier save is still to be told, one that waits for its own page.
local earlier = { result = { pageId = "another", sentAny = true } }
check(refusedLeg(SWASH, 250, 2, function() shared().cutByArm = earlier end) ~= nil and shared().cutByArm == earlier,
  "an earlier save still to be told: that one stays")
Stubs.releaseCard()
check(refusedLeg(BLACKBOX, 81, 50) == nil, "armed five seconds behind a save that failed: that is not the arming's doing", told())
Stubs.releaseCard()
check(refusedLeg(BLACKBOX, 81, 2, function() _G.rfsuite.require("tasks/msp/save_pipeline.lua").dismiss() end) == nil,
  "its notice read before the arm: it is not told again", told())
Stubs.releaseCard()

-- Its room, by the font widths of the radio.
local Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
local Widths = assert(loadfile("bin/dashboard/edgetx_font_widths.lua"))()
STDSIZE, TINSIZE, SMLSIZE = 0, 0x100, 0x200
local NAMES, set = { [0] = "STD", [0x100] = "XXS", [0x200] = "XS" }, nil
local function width(text, font)
  local widths, w = set[NAMES[font or 0]], 0
  for _, code in utf8.codes(text) do w = w + assert(widths[code], "no width for " .. utf8.char(code)) end
  return w, widths.line
end
lcd.sizeText = width
lvgl.build = function() end
linkUp, silent = true, false
Stubs.sensors["ARM"] = 0
do
  -- A zone too small for it, and a cell count that has room there.
  set = Widths.std
  _G.rfsuite.tasks.savePipeline.cutByArm = { result = { sentAny = true } }
  local w = { zone = { w = 100, h = 58 }, i18n = {}, preferences = {}, state = { fblConnected = true, armed = false, cellsCounted = { cells = 6 } } }
  for _ = 1, 4 do
    Notice.step(w)
    if w._job then w._job.step(w) end
    w._job = nil
    Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
  end
  local nodes = w._cellsTile and w._cellsTile.nodes
  check(nodes ~= nil and nodes[2].text == "6S detected", "no room for it: the cell count keeps its place", nodes and nodes[2].text)
  w.zone.w, w.zone.h = 480, 272
  for _ = 1, 4 do
    Notice.step(w)
    if w._job then w._job.step(w) end
    w._job = nil
    Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
  end
  nodes = w._cellsTile and w._cellsTile.nodes
  check(nodes ~= nil and string.find(nodes[2].text, CUT, 1, true) ~= nil, "the zone has grown: the cut save takes its place", nodes and nodes[2].text)
  -- No room for either: each is tried once, and not in turns for as long as they are due.
  local real, made = _G.loadScript, 0
  _G.loadScript = function(path, ...) if string.find(path, "dashboard/notice.lua", 1, true) then made = made + 1 end return real(path, ...) end
  w = { zone = { w = 90, h = 30 }, i18n = {}, preferences = {}, state = { fblConnected = true, armed = false, cellsUnclear = true } }
  for _ = 1, 50 do
    Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
    Notice.step(w)
    if w._job then w._job.step(w) end
    w._job = nil
  end
  _G.loadScript = real
  check(made == 2, "no room for it nor for the doubt about the count: each is tried once", made)
  Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
end
for _, language in ipairs({ "en", "de" }) do
  local strings = assert(loadfile("src/rfsuite/i18n/" .. language .. ".lua"))()
  local function t(key)
    local node = strings
    for part in string.gmatch(key, "[^.]+") do node = node[part] end
    return assert(node, key)
  end
  for _, zone in ipairs({ { "std", 480, 272 }, { "std", 390, 222 }, { "std", 225, 98 }, { "std", 480, 320 }, { "std", 390, 270 },
    { "std", 225, 122 }, { "lrg", 800, 480 }, { "lrg", 650, 400 }, { "lrg", 380, 180 } }) do
    for _, cut in ipairs({ { sentAny = true }, { saved = true }, { commitSent = true }, { commitSent = true, reboot = true } }) do
      set = Widths[zone[1]]
      _G.rfsuite.tasks.savePipeline.cutByArm = { result = cut }
      local w = { zone = { w = zone[2], h = zone[3] }, i18n = { t = t }, preferences = {}, state = { fblConnected = true, armedTaken = true, armed = false } }
      Notice.make(w)
      local nodes, label = w._cellsTile and w._cellsTile.nodes, string.format("%s %dx%d, %s", language, zone[2], zone[3], cut.saved and "stored" or cut.reboot and "unsure, restart" or cut.commitSent and "unsure" or "sent")
      check(nodes ~= nil, label .. ": it has room")
      local card, inside, rows = nodes and nodes[1], true, 0
      for _, node in ipairs(nodes or {}) do
        if node.type == "label" then
          rows = rows + 1
          inside = inside and width(node.text, node.font) <= node.w and node.y >= card.y and node.y + node.h <= card.y + card.h
        end
        inside = inside and node.x >= 0 and node.y >= 0 and node.x + node.w <= zone[2] and node.y + node.h <= zone[3]
      end
      -- The first sentence in the title's colour on all its rows, and nothing else in it.
      local accent, title = nodes and nodes[2].color, {}
      for _, node in ipairs(nodes or {}) do if node.type == "label" and node.color == accent then title[#title + 1] = node.text end end
      title = table.concat(title, " ")
      check(string.sub(title, -1) == "." and not string.find(title, "%. "), label .. ": the title is the first sentence", title)
      check(zone[2] ~= 800 or NAMES[nodes[2].font] == "STD", label .. ": in the large type at 800x480", nodes and NAMES[nodes[2].font])
      check(inside, label .. ": it stays inside", rows .. " rows, " .. (card and card.h or 0) .. " high, font " .. tostring(nodes and NAMES[nodes[2].font]))
    end
  end
end
print(string.format("a save cut by arming is told: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
