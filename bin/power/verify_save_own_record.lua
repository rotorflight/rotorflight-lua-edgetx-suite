-- Setup > Power > Battery, Sources and SmartFuel save only a record the flight controller sent. The
-- connect tasks clear the record in the session while they read it again, and a page opened right after
-- connecting may already be ready to save by then. Offline, from the repository root:
--
--   lua5.3 bin/power/verify_save_own_record.lua [--all] [--verbose]
--
-- Without --all it is the short run for CI: the moments of "moments" around those where the fault showed
-- and every fifth other one, and every fifth line of "stops". --all runs each of them.
--
-- The real dashboard widget with the real tool hosted in it, the connect chain, the pages, the save
-- pipeline and the MSP queue run against the scripted flight controller in bin/accounting/stubs/fc.lua.
-- It keeps what it is sent, so a read after a save answers with the saved values.
--
-- What is checked, on each page:
--   moments      Save pressed at moments 0 to 60 passes after the page is ready, without and with an edit: the write
--                carries the flight controller's own record, the edit laid over it, byte for byte;
--   cleared      the same with the connect read held back, so the session holds no record at the press;
--   newer        the connect read brings other values than the page's: the page saves the newer ones;
--   never read   no reply to the page's read: Save is refused, nothing is sent, no record is made up;
--   early edit   a value changed before the first reply: the flight controller's values win;
--   zeros        capacities, cell count and sources stored as zero stay so, and a first one can be entered;
--   short reply  firmware without cells per battery profile gets its 27 bytes back;
--   again        the page's read after a save, a second save, an unanswered save repeated, Reload;
--   link         a loss that is noticed closes the page; after a shorter one Save still works;
--   stops        a pass stopped at each line of the page it runs: the flight controller's record or
--                nothing, never another one, and the page can be saved after a Reload.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local verbose, all = false, false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then verbose = true elseif arg[i] == "--all" then all = true else
    io.stderr:write("usage: lua5.3 bin/power/verify_save_own_record.lua [--all] [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API_DIR = "src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  elseif verbose then
    print("ok   " .. label)
  end
end

local BATTERY, SMARTFUEL, SENSOR_CONFIG, EEPROM = 32, 0x4000, 73, 250
local SET_PROFILE, SET_SMARTFUEL = 176, 0x4001

-- `edit` changes one value on the page as its control does; `at` and `bytes` are where that value sits
-- in the record and what it then holds.
local PAGES = {
  { name = "sources", menuId = "setup_power_sources_page", read = BATTERY, write = 33, key = "battery_config",
    edit = function(ui) ui.config.voltageMeterSource = 3 end, at = 4, bytes = { 3 } },
  { name = "battery", menuId = "setup_power_battery_page", read = BATTERY, write = 33, key = "battery_config",
    edit = function(ui) ui.config.capacities[3] = 3210 end, at = 20, bytes = { 3210 & 0xFF, 3210 >> 8 } },
  { name = "smartfuel", menuId = "setup_power_smartfuel_page", read = SMARTFUEL, write = 0x4001, key = "smartfuel_config",
    edit = function(ui) ui.config.sag_gain = 77 end, at = 4, bytes = { 77 } }
}
-- Unlike the page's own starting values in every field, and in a mode whose sag gain can be edited.
local SMARTFUEL_RECORD = { 1, 20, 60, 30 }

-- ---------------------------------------------------------------------------------------------
-- The world
-- ---------------------------------------------------------------------------------------------

local w = nil
local frameId = 0

local function copy(list)
  local out = {}
  for i = 1, #list do out[i] = list[i] end
  return out
end
local function text(list) return list and table.concat(list, ",") or "nothing" end

-- A value held by a closure of the tool, found by its name.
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

local function pushFrame()
  frameId = (frameId + 1) & 0xFF
  local f = { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6 }
  for _, b in ipairs({ 0x12, 0x02, 0, 0x10, 0x11, 0x09, 0x60, 0x10, 0x14, 60 }) do f[#f + 1] = b end
  Stubs.pushFrame(0x88, f)
end

local function pass()
  w.cycle = w.cycle + 1
  Stubs.tick()
  Stubs.sensors["RQly"] = w.linkDown and 0 or 100
  Stubs.sensors["1RSS"] = w.linkDown and 0 or -60
  if w.linkDown then w.forget() else pushFrame() end
  w.widget.refresh(w.widget, 0)
  if w.linkDown then w.forget() end
end

local function run(n, stop)
  for _ = 1, n do
    pass()
    if stop and stop() then return true end
  end
  return false
end

local function session() return _G.rfsuite.session end

-- One flight controller on the link, and the connect chain as far as its id. `w.board[cmd]` is what it
-- answers, `w.mute[cmd]` true for a request it never gets.
local function newWorld(record)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  w = { cycle = 0, log = {}, mute = {}, board = {
    [BATTERY] = copy(record or FC.replies[BATTERY]), [SMARTFUEL] = copy(SMARTFUEL_RECORD) } }
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end

  local publish, written = _G.setTelemetryValue, {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value written[name] = true end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  w.forget = function() for k in pairs(written) do written[k] = nil end end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    if name == "RQly" or name == "1RSS" then return v, not w.linkDown end
    return v, written[name] == true
  end
  _G.getRSSI = function() return w.linkDown and 0 or 90, 45, 42 end

  FC.dynamicReply = function(cmd, data)
    local sent = copy(data)
    w.log[#w.log + 1] = { at = w.cycle, cmd = cmd, bytes = sent }
    local read = cmd == 33 and BATTERY or cmd == 0x4001 and SMARTFUEL or nil
    if read then
      -- `w.adjust`: the flight controller stores one value other than it was sent, as it may.
      w.board[read] = copy(sent)
      if w.adjust and read == w.adjustRead then w.board[read][w.adjust] = sent[w.adjust] + 1 end
    end
    return w.board[cmd] or FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if w.linkDown then return true end
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      muted = w.mute[cmd] == true
    end
    if muted then return true end
    return toBoard(frameType, p)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
end

local function identified()
  assert(run(400, function() return session().mcu_id ~= nil and session().fblConnected == true end), "no flight controller")
end

local function ready() return w.page.canSave() == true end

-- The page opened while the connect chain still reads.
local function open(page)
  local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  run(5)
  assert(Host.request(w.widget, page.menuId, true), "the tool was refused")
  assert(run(60, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "the tool did not open")
  w.home = w.widget._toolHost.home
  w.page = assert(find(w.home.run, "getActivePageModule") or find(w.home.init, "getActivePageModule"))()
  w.ui = find(w.page.hasUnsavedChanges, "ui")
end

local function opened(page, record)
  newWorld(record)
  identified()
  open(page)
  assert(run(200, ready), page.name .. " was never ready to save")
end

local function edit(page)
  page.edit(w.ui)
  w.ui.dirty = true
end

local function edited(page, record)
  local out = copy(record)
  for i = 1, #page.bytes do out[page.at + i - 1] = page.bytes[i] end
  return out
end

local function press()
  local onSave = find(w.home.run, "onSave") or find(w.home.init, "onSave")
    or find(find(w.home.run, "M").buildUI, "onSave")
  w.pressed = w.cycle
  onSave(true)
end

-- What the flight controller got since Save was pressed: the payload of the page's write, how many of
-- them, and how many EEPROM writes.
local function got(page, from)
  local bytes, writes, commits = nil, 0, 0
  for _, e in ipairs(w.log) do
    if e.at > (from or w.pressed) then
      if e.cmd == page.write then writes = writes + 1 bytes = bytes or e.bytes end
      if e.cmd == EEPROM then commits = commits + 1 end
    end
  end
  return bytes, writes, commits
end

-- Until the save has ended. A read that is held back goes first in the queue and is sent again after 5 s.
-- Battery also sends the SmartFuel record back as it was read, and the profile only where one was picked.
local function besides(page)
  for _, e in ipairs(w.log) do
    if e.cmd == SET_PROFILE then return "a battery profile was sent" end
    if e.cmd == SET_SMARTFUEL and page.read == BATTERY and text(e.bytes) ~= text(SMARTFUEL_RECORD) then
      return "SmartFuel was sent as " .. text(e.bytes)
    end
  end
end

local function settle(page)
  run(4)
  w.mute = {}
  run(300, function() return select(3, got(page)) > 0 and not w.ui.dirty end)
end

-- Save, and the write has to be exactly `want`, once, followed by one EEPROM write.
local function saves(page, want, label)
  press()
  settle(page)
  local bytes, writes, commits = got(page)
  check(text(bytes) == text(want) and writes == 1 and commits == 1, page.name .. ": " .. label,
    "sent " .. text(bytes) .. " x" .. writes .. ", EEPROM x" .. commits .. ", wanted " .. text(want))
  check(besides(page) == nil, page.name .. ": " .. label .. ", nothing else is changed", besides(page))
end

-- Save, and nothing may be sent.
local function refused(page, label)
  check(not ready(), page.name .. ": " .. label .. ", Save is not offered")
  press()
  run(5)
  w.mute = {}
  run(200)
  local _, writes, commits = got(page)
  check(writes == 0 and commits == 0, page.name .. ": " .. label .. ", nothing is sent", writes .. " " .. commits)
end

local function inSession(page) return rawget(session(), page.key) end

-- A record as the bytes a save of it would send.
local function bytesOf(page, record)
  local name = page.read == BATTERY and "battery_config" or "smartfuel_config"
  return record and text(_G.rfsuite.require("tasks/msp/api/" .. name .. ".lua").buildWritePayload(record)) or "nothing"
end

-- No record in the session, or one without anything in it.
local function emptied(page)
  local record = inSession(page)
  return record == nil or next(record) == nil
end

-- ---------------------------------------------------------------------------------------------
-- The moments of the press
-- ---------------------------------------------------------------------------------------------

-- The fault showed 5 to 10 passes after the page was ready: those, two on either side, every fifth other one.
local MOMENTS = {}
for n = 0, 60 do
  if all or (n >= 3 and n <= 12) or n % 5 == 0 then MOMENTS[#MOMENTS + 1] = n end
end

for _, page in ipairs(PAGES) do
  for _, withEdit in ipairs({ false, true }) do
    local wrong, gone = {}, 0
    for _, n in ipairs(MOMENTS) do
      opened(page)
      local want = w.board[page.read]
      if withEdit then edit(page) want = edited(page, want) end
      run(n)
      press()
      if emptied(page) then gone = gone + 1 end
      settle(page)
      local bytes, writes, commits = got(page)
      if text(bytes) ~= text(want) or writes ~= 1 or commits ~= 1 then wrong[#wrong + 1] = n end
    end
    local label = page.name .. (withEdit and ": with an edit" or ": without an edit")
    check(gone > 0, label .. ", Save was pressed with the session's record cleared (control)")
    check(#wrong == 0, label .. ", Save at " .. #MOMENTS .. " moments sends the flight controller's record", "wrong after " .. text(wrong) .. " passes")
  end
end

-- ---------------------------------------------------------------------------------------------
-- One page at a time
-- ---------------------------------------------------------------------------------------------

-- The page is ready and the session's record is cleared: the connect chain waits at a request of its own
-- until the page has read, then its read of this record stays unanswered.
local function cleared(page, record)
  newWorld(record)
  w.mute[SENSOR_CONFIG] = true
  identified()
  open(page)
  assert(run(200, ready), page.name .. " was never ready to save")
  w.mute = { [page.read] = true }
  assert(run(400, function() return emptied(page) end), page.name .. ": the connect task did not clear the record")
  run(2)
end

for _, page in ipairs(PAGES) do
  for _, withEdit in ipairs({ false, true }) do
    cleared(page)
    local want = w.board[page.read]
    if withEdit then edit(page) want = edited(page, want) end
    run(5)
    check(emptied(page), page.name .. ": the session's record is cleared at the press (control)")
    saves(page, want, "with the session's record cleared" .. (withEdit and ", with an edit" or ""))
  end

  -- The connect read brings other values than the page's own read did.
  cleared(page)
  local newer = copy(w.board[page.read])
  newer[1] = newer[1] + (page.name == "smartfuel" and 2 or 1)
  -- The cell count, which the active battery profile (the first) holds as well.
  if page.read == BATTERY then newer[3], newer[28] = newer[3] - 1, newer[28] - 1 end
  w.board[page.read] = newer
  w.mute = {}
  assert(run(300, function() return not emptied(page) end), page.name .. ": the connect read did not end")
  run(2)
  check(page.read ~= BATTERY or session().batteryConfig == session().battery_config,
    page.name .. ": both names in the session hold the newer record")
  edit(page)
  saves(page, edited(page, newer), "with a newer record from the connect read")

  -- The same with the cell count of a battery profile that is not active, and with nothing changed at all: then the page is
  -- not drawn again.
  if page.read == BATTERY then
    cleared(page)
    local build, builds = w.page.build, 0
    w.page.build = function(...) builds = builds + 1 return build(...) end
    w.mute = {}
    assert(run(300, function() return not emptied(page) end), page.name .. ": the connect read did not end")
    run(5)
    w.page.build = build
    check(builds == 0, page.name .. ": the same record read by the connect task does not draw the page again", builds)
    cleared(page)
    newer = copy(w.board[page.read])
    newer[29] = newer[29] - 1
    w.board[page.read] = newer
    w.mute = {}
    assert(run(300, function() return not emptied(page) end), page.name .. ": the connect read did not end")
    run(5)
    edit(page)
    saves(page, edited(page, newer), "with a newer record that differs in another battery profile")
  end

  -- A save without an answer while the session holds no record leaves none behind that was never stored.
  if page.read == BATTERY then
    cleared(page)
    edit(page)
    w.mute[page.write] = true
    press()
    check(run(700, function() return _G.rfsuite.require("tasks/msp/save_pipeline.lua").hasOutcome() end),
      page.name .. ": the save with the record cleared fails (control)")
    check(emptied(page), page.name .. ": a failed save leaves no record in the session that was not read")
    check(w.page.hasUnsavedChanges() == true, page.name .. ": the failed save keeps the edit")
  end

  -- SmartFuel: the session gets the new values once they are stored, not before.
  if page.read == SMARTFUEL then
    opened(page)
    run(80)
    local held = text(w.board[page.read])
    edit(page)
    w.mute = { [page.write] = true }
    press()
    check(run(700, function() return _G.rfsuite.require("tasks/msp/save_pipeline.lua").hasOutcome() end),
      page.name .. ": the save without an answer fails (control)")
    check(bytesOf(page, inSession(page)) == held and bytesOf(page, w.ui.runtime.record) == held,
      page.name .. ": a save that failed changes neither the session nor the kept record", bytesOf(page, inSession(page)))
    opened(page)
    run(80)
    local want = edited(page, w.board[page.read])
    edit(page)
    w.mute = { [page.read] = true }
    press()
    check(run(60, function() return select(3, got(page)) > 0 and not w.ui.dirty end),
      page.name .. ": the save is confirmed (control)")
    run(3)
    check(bytesOf(page, inSession(page)) == text(want) and w.ui.config.sag_gain == 77,
      page.name .. ": the stored values are in the session and on the page before they are read again", bytesOf(page, inSession(page)))
  end

  -- Never read: the page's own request and the connect task's both stay unanswered.
  newWorld()
  w.mute[page.read] = true
  identified()
  open(page)
  run(20)
  check(inSession(page) == nil, page.name .. ": no record is made up in the session")
  edit(page)
  refused(page, "without an answer")

  -- Edited before the first reply, which then comes. No control of the page allows it (it is not built yet); were it to
  -- happen, the flight controller's values win.
  newWorld()
  w.mute[page.read] = true
  identified()
  open(page)
  assert(run(20, function() return w.ui.runtime.readPending end), page.name .. " did not ask")
  if page.name == "smartfuel" then w.ui.config.firmware_mode = 3 w.ui.dirty = true else edit(page) end
  w.mute = {}
  local held = w.board[page.read]
  assert(run(300, function() return not w.ui.runtime.readPending end), page.name .. " got no reply")
  check(bytesOf(page, w.ui.runtime.record) == text(held), page.name .. ": the page's own read was answered (control)")
  assert(run(20, ready), page.name .. " is not ready behind the first reply")
  check(w.page.hasUnsavedChanges() == false, page.name .. ": edited before the first reply, the edit is gone")
  w.page.onReload()
  assert(run(300, ready), page.name .. " did not read again")
  saves(page, held, "after Reload the flight controller's values")

  -- The read after the save, a second save, a save the flight controller refuses, Reload.
  opened(page)
  run(80)
  local want = edited(page, w.board[page.read])
  edit(page)
  w.adjust, w.adjustRead = page.read == BATTERY and 15 or 2, page.read
  saves(page, want, "an ordinary save")
  assert(run(200, ready), page.name .. " was not ready again")
  check(type(inSession(page)) == "table" and (page.read ~= BATTERY or session().batteryConfig == session().battery_config),
    page.name .. ": the session has the record the page read")
  run(40)
  want = copy(want)
  want[w.adjust] = want[w.adjust] + 1
  w.adjust = nil
  saves(page, want, "a second save starts from what the flight controller stored")

  opened(page)
  run(80)
  want = edited(page, w.board[page.read])
  edit(page)
  w.mute = { [page.write] = true }
  press()
  check(run(400, function() return _G.rfsuite.require("tasks/msp/save_pipeline.lua").hasOutcome() end)
    and _G.rfsuite.require("tasks/msp/save_pipeline.lua").getProgress().saved == false,
    page.name .. ": a save that is not answered fails (control)")
  check(w.page.hasUnsavedChanges() == true, page.name .. ": a save that is not answered keeps the edit")
  w.mute = {}
  _G.rfsuite.require("tasks/msp/save_pipeline.lua").dismiss()
  run(5)
  saves(page, want, "the same save again")

  opened(page)
  run(80)
  local before = w.board[page.read]
  edit(page)
  w.page.onReload()
  check(not ready(), page.name .. ": Reload waits for its read")
  assert(run(200, ready), page.name .. " did not read again")
  saves(page, before, "after Reload the edit is gone")

  -- A loss the tool notices closes the page; a shorter one leaves it open.
  opened(page)
  run(80)
  edit(page)
  local from = w.cycle
  w.linkDown = true
  run(60)
  w.linkDown = false
  run(200)
  check(w.widget._toolHost == nil and select(2, got(page, from)) == 0, page.name .. ": a lost link closes the page, nothing is sent")
  opened(page)
  run(80)
  want = edited(page, w.board[page.read])
  edit(page)
  w.linkDown = true
  run(8)
  w.linkDown = false
  run(60)
  saves(page, want, "after a short gap in the link")
end

-- Zeros that were read are the flight controller's own, and the first setup starts from them.
local zeros = {}
for i = 1, #FC.replies[BATTERY] do zeros[i] = 0 end
for _, field in ipairs({ { 6, 330 }, { 8, 430 }, { 10, 410 }, { 12, 350 } }) do
  zeros[field[1]], zeros[field[1] + 1] = field[2] & 0xFF, field[2] >> 8
end
for profile = 0, 5 do
  for f, value in ipairs({ 330, 430, 410, 350 }) do
    local at = 34 + (f - 1) * 12 + profile * 2
    zeros[at], zeros[at + 1] = value & 0xFF, value >> 8
  end
end
for i = 1, 2 do
  local page = PAGES[i]
  opened(page, zeros)
  saves(page, zeros, "stored zero capacities, cells and sources are sent back")
  cleared(page, zeros)
  edit(page)
  saves(page, edited(page, zeros), "the first value on a new flight controller")

  local short = {}
  for b = 1, 27 do short[b] = FC.replies[BATTERY][b] end
  cleared(page, short)
  edit(page)
  saves(page, edited(page, short), "27 bytes without cells per battery profile")
end

-- ---------------------------------------------------------------------------------------------
-- Stops: one pass stopped at a line of the page
-- ---------------------------------------------------------------------------------------------

-- Where a page's read takes its reply: the line the reader's last `processReply` starts at.
local READER = "lib/settings_core/record_reader.lua"
local function replyLine()
  local n, found = 0, nil
  for line in io.lines("src/rfsuite/" .. READER) do
    n = n + 1
    if string.find(line, "processReply = function", 1, true) then found = n end
  end
  return assert(found, "processReply not found"), READER
end

local function inside(level, file, start)
  local info = debug.getinfo(level, "S")
  while info do
    if info.linedefined == start and string.find(info.source, file, 1, true) then return true end
    level = level + 1
    info = debug.getinfo(level, "S")
  end
  return false
end

-- Runs `fn` and ends it, as EdgeTX's instruction limit does, where the page's own file first reaches a
-- line that is not in `tried`. The line, or nil where there was none. `start`: only within the function
-- that begins at that line, and what it calls. The short run passes over four of five new lines.
local STRIDE = all and 1 or 5
local function stopped(page, tried, fn, start, readFile)
  local file, hit = "pages/setup/power/" .. page.name .. "/page", nil
  debug.sethook(function(_, line)
    local source = debug.getinfo(2, "S").source
    local core = string.find(source, READER, 1, true)
    if not core and not string.find(source, file, 1, true) then return end
    local key = core and ("core:" .. tostring(line)) or tostring(line)
    if hit or tried[key] then return end
    if start and not inside(3, readFile, start) and not (source == readFile and line == start) then return end
    tried[key] = true
    tried.count = (tried.count or 0) + 1
    if tried.count % STRIDE ~= 0 then return end
    hit = key
    debug.sethook()
    error("CPU limit", 0)
  end, "l")
  local ok, err = pcall(fn)
  debug.sethook()
  if not ok and not string.find(tostring(err), "CPU limit", 1, true) then error(err, 0) end
  return hit
end

-- read:    the pass that hands the page its reply;
-- cleared: the passes after the session's record was cleared;
-- save:    the pass that runs the page's save, with the session's record cleared.
local stops = 0
for _, page in ipairs(PAGES) do
  local record = page.read == BATTERY and FC.replies[BATTERY] or SMARTFUEL_RECORD
  for _, moment in ipairs({ "read", "cleared", "save" }) do
    local tried, count, wrong, unstored, dead = {}, 0, {}, {}, {}
    local want = text(moment == "save" and edited(page, record) or record)
    while true do
      local hit
      if moment == "read" then
        newWorld()
        identified()
        open(page)
        assert(run(20, function() return w.ui.runtime.readPending end), page.name .. " did not ask")
        local runtime = w.ui.runtime
        local start, readFile = replyLine()
        for _ = 1, 100 do
          hit = stopped(page, tried, pass, start, readFile)
          if hit or not runtime.readPending then break end
        end
      else
        cleared(page)
        if moment == "save" then edit(page) press() end
        for _ = 1, 3 do
          hit = stopped(page, tried, pass)
          if hit then break end
        end
      end
      if not hit then break end
      count = count + 1
      stops = stops + 1
      w.mute = {}
      local pipeline = _G.rfsuite.require("tasks/msp/save_pipeline.lua")
      local function finish()
        run(10)
        if pipeline.isActive() then run(250, function() return select(3, got(page, 0)) > 0 end) end
      end
      -- The save that was stopped is watched first; only where it sent nothing is Save pressed again.
      if moment == "save" then finish() end
      if not got(page, 0) then press() finish() end
      local sent = 0
      for _, e in ipairs(w.log) do
        if e.cmd == page.write then
          sent = sent + 1
          if text(e.bytes) ~= want then wrong[#wrong + 1] = hit end
        end
      end
      if sent > 1 or besides(page) then wrong[#wrong + 1] = hit end
      if sent > 0 and select(3, got(page, 0)) ~= sent then unstored[#unstored + 1] = hit end
      if sent == 0 then
        -- The stop left the page without its read, and Save was refused.
        w.page.onReload()
        run(300, ready)
        press()
        finish()
        run(20)
        local bytes, writes, commits = got(page, 0)
        if text(bytes) ~= text(record) or writes ~= 1 or commits ~= 1 or besides(page) then dead[#dead + 1] = hit end
      end
    end
    local label = page.name .. ": stopped at the " .. moment
    check(count > 5, label .. ", at several lines (control)", count)
    check(#wrong == 0, label .. ", no other record is sent", "lines " .. text(wrong))
    check(#unstored == 0, label .. ", what was sent is stored", "lines " .. text(unstored))
    check(#dead == 0, label .. ", the page can be saved after a Reload", "lines " .. text(dead))
    if verbose then print("     " .. label .. " at " .. count .. " lines") end
  end
end

Stubs.releaseCard()
print(string.format("%s: %d of 61 moments, %d stops; %d checks, %d failures",
  all and "all" or "short run (--all for the rest)", #MOMENTS, stops, checks, failures))
os.exit(failures == 0 and 0 or 1)
