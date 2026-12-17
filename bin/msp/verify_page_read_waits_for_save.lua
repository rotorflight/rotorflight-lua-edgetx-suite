-- A page opened again while its save is still writing reads the flight controller only once everything is
-- written: a read between two writes brings back values from before the save, and the next Save would put
-- them back. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_page_read_waits_for_save.lua [--verbose]
--
-- The real dashboard widget with the real tool hosted in it, the Failsafe and Adjustments pages, the save
-- pipeline and the MSP queue run against a scripted flight controller that keeps what it is sent. Where the
-- save fails, the link goes or the flight controller restarts, the page reads once the notice is gone; a page with
-- a save of its own is not held.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local verbose = false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then verbose = true else
    io.stderr:write("usage: lua5.3 bin/msp/verify_page_read_waits_for_save.lua [--verbose]\n")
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
    print("ok   " .. label .. (detail and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

local READ_FAILSAFE, SET_FAILSAFE, READ_SLOT, SET_SLOT, EEPROM = 77, 78, 156, 53, 250

-- ---------------------------------------------------------------------------------------------
-- The world
-- ---------------------------------------------------------------------------------------------

local w = nil
local frameId = 0

-- What `fn` and the functions it reaches hold under the name `wanted`.
local function find(fn, wanted, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted and value ~= nil then return value end
  end
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    local hit = type(value) == "function" and find(value, wanted, seen)
    if hit then return hit end
  end
end

local function pass()
  w.cycle = w.cycle + 1
  Stubs.tick()
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = w.down and 0 or 100, w.down and 0 or -60
  frameId = (frameId + 1) & 0xFF
  -- Disarmed.
  if not w.down then Stubs.pushFrame(0x88, { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, 0 }) end
  if w.full then w.widget.refresh(w.widget, 0) else w.widget.background(w.widget) end
end

local function run(n, stop)
  for _ = 1, n do
    pass()
    if stop and stop() then return true end
  end
  return false
end

local function newWorld()
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  w = { cycle = 0, log = {}, held = nil, failsafe = {}, slots = {} }
  for i = 1, 18 do w.failsafe[i] = { 1, 220, 5 } end
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  local publish, written = _G.setTelemetryValue, {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value written[name] = true end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    return v, not w.down and (name == "RQly" or name == "1RSS" or written[name] == true)
  end
  _G.getRSSI = function() return w.down and 0 or 90, 45, 42 end

  FC.dynamicReply = function(cmd, data)
    w.log[#w.log + 1] = cmd
    if cmd == SET_FAILSAFE then
      w.failsafe[data[1] + 1] = { data[2], data[3], data[4] }
    elseif cmd == READ_FAILSAFE then
      local bytes = {}
      for i = 1, 18 do for k = 1, 3 do bytes[#bytes + 1] = w.failsafe[i][k] end end
      return bytes
    elseif cmd == SET_SLOT then
      local record = {}
      for i = 2, #data do record[i - 1] = data[i] end
      w.slots[data[1]] = record
    elseif cmd == READ_SLOT and w.slots[data[1]] then
      return w.slots[data[1]]
    end
    return FC.replies[cmd]
  end
  -- `w.held`: that command does not reach the flight controller, so the save stands still between two writes.
  local toBoard, swallow = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if w.down then return true end
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      swallow = cmd == w.held
    end
    if swallow then return true end
    return toBoard(frameType, p)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  run(400)
  assert(_G.rfsuite.session.mcu_id, "the connect did not finish")
  w.full = true
  run(5)
end

-- The page straight from the dashboard's menu.
local function openPage(menuId)
  local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  assert(Host.request(w.widget, menuId, true), "the tool was refused")
  assert(run(60, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "the tool did not open")
  w.home = w.widget._toolHost.home
  w.state = find(w.home.run, "state")
  run(1)
  assert(w.state.menu.getCurrentMenuId() == menuId, menuId .. " is not up")
  w.page = assert(find(w.home.run, "getActivePageModule"))()
end
local function closeTool()
  w.state.isClosing = true
  assert(run(40, function() return w.widget._toolHost == nil end), "the tool did not close")
end
local function save()
  local M = find(w.home.run, "M")
  local onSave = find(w.home.run, "onSave") or find(w.home.init, "onSave") or find(M.buildUI, "onSave")
  assert(onSave, "no Save")(true)
end
local function ui() return assert(find(w.page.onSave, "ui"), "no page state") end
local function count(cmd, from)
  local n = 0
  for i = from + 1, #w.log do if w.log[i] == cmd then n = n + 1 end end
  return n
end
local function position(cmd, from)
  for i = from + 1, #w.log do if w.log[i] == cmd then return i end end
end

-- ---------------------------------------------------------------------------------------------
-- The checks
-- ---------------------------------------------------------------------------------------------

local PAGES = {
  {
    name = "Failsafe", menuId = "setup_controls_failsafe_page", read = READ_FAILSAFE, write = SET_FAILSAFE,
    ready = function() return count(READ_FAILSAFE, 0) > 0 and ui().loading ~= true end,
    change = function()
      for i = 1, 18 do ui().channels[i].value, ui().dirtyChannels[i] = 1900, true end
      ui().dirty = true
    end,
    shown = function() return ui().channels[18].value end, old = 1500, new = 1900,
  },
  {
    name = "Adjustments", menuId = "setup_controls_adjustments_page", read = READ_SLOT, write = SET_SLOT,
    ready = function() return count(READ_SLOT, 0) > 0 and ui().loading ~= true end,
    change = function()
      for i = 1, 12 do
        local range = ui().adjustmentRanges[i]
        range.adjFunction, range.enaChannel, range.adjChannel, range.adjMax = 1, 255, 0, 120
        ui().dirtySlots[i] = true
      end
      ui().dirty = true
    end,
  },
}

for _, p in ipairs(PAGES) do
  for _, reopen in ipairs({ true, false }) do
    local label = p.name .. (reopen and ", opened again during the save: " or ", left open (control): ")
    newWorld()
    openPage(p.menuId)
    check(run(300, p.ready), label .. "the page has read")
    run(10)
    if p.shown then check(p.shown() == p.old, label .. "it shows the stored value", p.shown()) end
    p.change()
    local from = #w.log
    save()
    check(run(60, function() return count(p.write, from) >= 2 end), label .. "two writes are through")
    w.held = p.write
    if reopen then
      closeTool()
      openPage(p.menuId)
      run(8)
    else
      run(12)
    end
    check(count(EEPROM, from) == 0, label .. "the save is still writing (control)")
    w.held = nil
    run(400)
    local stored, read = position(EEPROM, from), position(p.read, from)
    check(stored ~= nil, label .. "the save is through", count(p.write, from))
    if reopen then
      check(read ~= nil and stored ~= nil and read > stored, label .. "it reads after the last write",
        tostring(read) .. " against " .. tostring(stored))
    end
    if p.shown then check(p.shown() == p.new, label .. "it shows the saved value", p.shown()) end
  end
end

local function Pipeline() return _G.rfsuite.require("tasks/msp/save_pipeline.lua") end

-- Failsafe saved, the save held after two writes, the tool closed and opened again on `menuId`.
local function openedDuring(menuId)
  local p = PAGES[1]
  newWorld()
  openPage(p.menuId)
  run(300, p.ready)
  run(10)
  p.change()
  local from = #w.log
  save()
  run(60, function() return count(p.write, from) >= 2 end)
  w.held = p.write
  closeTool()
  openPage(menuId)
  run(8)
  return p, from
end

-- The save does not come through: its notice stands, and the page under it reads once that is closed, in the
-- same tool. The link is away for a second and a half, too short for the tool to close.
for _, how in ipairs({ "no answer", "the link goes" }) do
  local p, from = openedDuring(PAGES[1].menuId)
  local label, host = "Failsafe, " .. how .. ": ", w.widget._toolHost
  check(count(p.read, from) == 0, label .. "nothing is read while the save writes")
  if how == "the link goes" then
    w.down = true
    run(15)
    w.down = false
  end
  check(run(500, function() return Pipeline().hasOutcome() end), label .. "the save ends with a notice")
  run(30)
  check(Pipeline().hasOutcome() and count(p.read, from) == 0, label .. "nothing is read under it")
  Pipeline().dismiss()
  check(run(300, function() return count(p.read, from) > 0 end), label .. "the page reads once it is closed")
  check(w.widget._toolHost == host and host ~= nil, label .. "in the tool that held it")
  check(count(EEPROM, from) == 0, label .. "nothing was stored (control)")
end

-- Another page than the one that saves.
do
  local _, from = openedDuring(PAGES[2].menuId)
  w.held = nil
  run(400)
  local stored, read = position(EEPROM, from), position(READ_SLOT, from)
  check(stored ~= nil and read ~= nil and read > stored, "Adjustments, opened during the save of Failsafe: it reads after it",
    tostring(read) .. " against " .. tostring(stored))
end

-- The page that is opened has an outcome of its own waiting: the failure of the save that is running is shown
-- first, and the older one after it.
do
  openedDuring("setup_configuration_page")
  local shared = _G.rfsuite.tasks.savePipeline
  local older = { status = "timeout", saved = true, reboot = true, pageId = "setup_configuration" }
  shared.pending.setup_configuration = { result = older }
  run(500, function() return Pipeline().hasOutcome() end)
  run(30)
  check(shared.outcome ~= nil and shared.outcome.status == "failed", "Configuration, an older outcome waiting: the failure stays on screen",
    shared.outcome and shared.outcome.status)
  Pipeline().dismiss()
  run(60)
  check(shared.outcome ~= nil and shared.outcome.result == older, "Configuration: the older one is shown after it",
    shared.outcome and shared.outcome.status)
end

-- A save that restarts the flight controller: the page reads once the restart is over, not into it.
do
  local READ_PAGE, SET_PAGE, REBOOT = 90, 91, 68
  newWorld()
  openPage("setup_configuration_page")
  run(300, function() return w.page.canSave == nil or w.page.canSave() == true end)
  run(10)
  local from = #w.log
  w.held = SET_PAGE
  save()
  run(5)
  closeTool()
  openPage("setup_configuration_page")
  run(5)
  w.held = nil
  check(run(300, function() return count(REBOOT, from) > 0 end), "Configuration: the save restarts the flight controller")
  check(count(READ_PAGE, from) == 0, "Configuration: nothing is read before the restart")
  local early = run(900, function() return count(READ_PAGE, from) > 0 and Pipeline().isActive() and not Pipeline().hasOutcome() end)
  check(not early, "Configuration: nor while it is waited for")
  if Pipeline().hasOutcome() then Pipeline().dismiss() end
  check(run(300, function() return count(READ_PAGE, from) > 0 end), "Configuration: the page reads after it")
end

-- Modes keeps a save of its own, which its page waits for itself: the tool holds nothing for it.
do
  newWorld()
  openPage("setup_controls_modes_page")
  run(60)
  _G.rfsuite.session.modes_save = { alive = function() return true end, tell = function() end }
  local woken, wakeup = 0, w.page.wakeup
  w.page.wakeup = function(...) woken = woken + 1 return wakeup(...) end
  closeTool()
  openPage("setup_controls_modes_page")
  wakeup = w.page.wakeup
  w.page.wakeup = function(...) woken = woken + 1 return wakeup(...) end
  woken = 0
  run(10)
  check(woken > 0, "Modes, its own save running: its page is woken", woken)
  _G.rfsuite.session.modes_save = nil
end

Stubs.releaseCard()
print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
