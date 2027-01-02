-- The world of the tests that a write reaches only its own flight controller: the real dashboard with the real tool
-- hosted in it, and two scripted boards, A and B. A test file takes its names from here:
--   local _ENV = assert(loadfile("bin/msp/board_link_world.lua"))("name of the test")
local TITLE = ...

local verbose = false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then verbose = true else
    io.stderr:write("usage: lua5.3 " .. tostring(arg[0]) .. " [--verbose]\n")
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

local UID, MIXER, MIXER_INPUT, OVERRIDE, EEPROM, REBOOT, CLOCK = 160, 43, 171, 191, 250, 68, 246
-- The write and the read of the records these cases save.
local READ_BACK = { [MIXER] = 42, [39] = 38, [37] = 36, [176] = 175 }
local PAGE_WRITES = { [MIXER] = true, [MIXER_INPUT] = true, [OVERRIDE] = true, [EEPROM] = true, [REBOOT] = true }
local PASSES_PER_SECOND = 10

-- ---------------------------------------------------------------------------------------------
-- The world
-- ---------------------------------------------------------------------------------------------

-- One table for the whole run, filled anew for each world, so that a test file may hold it.
local w = {}
local frameId = 0

local function pushFrame()
  frameId = (frameId + 1) & 0xFF
  local f = { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6 }
  local function add(...) for _, b in ipairs({ ... }) do f[#f + 1] = b end end
  add(0x12, 0x02, w.armed and 1 or 0)   -- arming flags
  add(0x10, 0x11, 0x09, 0x60)           -- voltage
  add(0x10, 0x14, 60)                   -- fuel
  Stubs.pushFrame(0x88, f)
end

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

local function pass()
  w.cycle = w.cycle + 1
  Stubs.tick()
  local up = not w.linkDown
  Stubs.sensors["RQly"] = up and 100 or 0
  Stubs.sensors["1RSS"] = up and -60 or 0
  if up then pushFrame() else w.forget() end
  if w.full then w.widget.refresh(w.widget, 0) else w.widget.background(w.widget) end
  if not up then w.forget() end
end

local function run(n, stop)
  for _ = 1, n do
    pass()
    if stop and stop() then return true end
  end
  return false
end

local function Msp() return _G.rfsuite.require("tasks/msp/runtime.lua") end
local function Pipeline() return _G.rfsuite.require("tasks/msp/save_pipeline.lua") end

local function connected()
  local events = _G.rfsuite.tasks and _G.rfsuite.tasks.events
  local runner = events and events.onconnect
  if type(runner) ~= "table" then return nil end
  local session = _G.rfsuite.session
  local saved = session.event_context
  session.event_context = "widget"
  local active = runner.active() == true
  session.event_context = saved
  return active
end

-- Board A on the link and the connect chain through. `w.mute[cmd]`: the board does not get that command.
local function newWorld()
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  Stubs.installTool()
  frameId = 0
  for k in pairs(w) do w[k] = nil end
  w.cycle, w.log, w.armed, w.board, w.mute, w.kept = 0, {}, false, "A", {}, {}
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  _G.lvgl.confirm = function(t) w.confirm = t end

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

  local uid = FC.replies[UID]
  local uidB = {}
  for i, b in ipairs(uid) do uidB[i] = b end
  uidB[1] = (uidB[1] + 1) % 256
  FC.dynamicReply = function(cmd, data)
    local bytes = {}
    for i, b in ipairs(data) do bytes[i] = b end
    w.log[#w.log + 1] = { at = w.cycle, board = w.board, cmd = cmd, bytes = bytes }
    if cmd == UID then return w.board == "B" and uidB or uid end
    -- Each board keeps the records a save reads back after writing them.
    local kept = w.kept[w.board] or {}
    w.kept[w.board] = kept
    if READ_BACK[cmd] then kept[READ_BACK[cmd]] = bytes end
    return kept[cmd] or FC.replies[cmd]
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
  local started = false
  run(1500, function()
    local active = connected()
    if active then started = true end
    return started and active == false
  end)
  assert(started and _G.rfsuite.session.mcu_id, "the first connect did not finish")
end

local function hidden(name)
  local home = w.home
  local M = find(home.run, "M")
  return assert(find(home.run, name) or find(home.init, name) or find(M.buildUI, name), name .. " missing")
end

-- The page opened from the dashboard's menu, read and ready to be saved.
-- `standing`: from the tool's own menu, which stays when the page is left; otherwise on a visit, which closes it.
local function openPage(menuId, standing)
  newWorld()
  local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  w.full = true
  run(5)
  assert(Host.request(w.widget, menuId, not standing), "the tool was refused")
  assert(run(60, function() return w.widget._toolHost and w.widget._toolHost.phase == "run" end), "the tool did not open")
  w.home = w.widget._toolHost.home
  w.state = find(w.home.run, "state")
  -- The pages under test are not all in the menu of a new pilot.
  w.state.menu.setUserLevel(3)
  w.page = hidden("getActivePageModule")()
  assert(w.state.menu.getCurrentMenuId() == menuId, menuId .. " is not up")
  assert(run(400, function() return w.page.canSave == nil or w.page.canSave() == true end), menuId .. " was never ready to save")
end

local function save() hidden("onSave")(true) end
-- Reload asks first (Confirm on Reload); answered here, and that it read again is the caller's to check.
local function reload()
  w.confirm = nil
  hidden("onReload")()
  if w.confirm then w.confirm.confirm() end
end
local function pageOpen() return w.widget._toolHost ~= nil end
-- The page the case was opened with is still the one that is up, so a Save pressed now is its own.
local function samePage() return pageOpen() and hidden("getActivePageModule")() == w.page end

local function lose(passes)
  w.linkDown = true
  w.forget()
  run(passes)
end

local function back(board)
  w.board = board
  w.mute = {}
  w.linkDown = false
end

-- What a board got after `from`, as "cmd cmd ..."; `only` a set of commands.
local function got(board, from, only)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and (not only or only[e.cmd]) then out[#out + 1] = tostring(e.cmd) end
  end
  return table.concat(out, " ")
end

-- The bytes of the first `cmd` a board got after `from`, as "n,n,..."; nil for none.
local function bytes(board, from, cmd)
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and e.cmd == cmd then return table.concat(e.bytes, ",") end
  end
end

-- Every payload of `cmd` a board got after `from`.
local function payloads(board, from, cmd)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and e.cmd == cmd then out[#out + 1] = e.bytes end
  end
  return out
end

-- Is `rollback` the record of `trial` with the one trim, raised by `step`, put back?
local function isOriginal(rollback, trial, step)
  if not rollback or not trial or #rollback ~= #trial then return false end
  local off = 0
  for i = 1, #trial do if rollback[i] ~= trial[i] then
    if trial[i] - rollback[i] ~= step then return false end
    off = off + 1
  end end
  return off == 1
end

-- Four releases, one for each input, all with the same value, which is not the one that switched it on.
local function releasesAll(list, on)
  local inputs, n = {}, 0
  for _, p in ipairs(list) do
    if not inputs[p[1]] then inputs[p[1]] = true n = n + 1 end
    if p[2] ~= list[1][2] or p[3] ~= list[1][3] then return false end
  end
  return #list == 4 and n == 4 and (on[2] ~= list[1][2] or on[3] ~= list[1][3])
end

local function enterPhase(phase)
  save()
  assert(run(300, function()
    local progress = Pipeline().getProgress()
    return progress ~= nil and progress.phase == phase
  end), "the save never reached " .. phase)
end

local PROFILE = 176
local CHOICE = { [PROFILE] = true, [EEPROM] = true }

-- The dashboard's BATTERY PROFILE menu, its first row pressed.
local function pressProfile()
  local Menu = _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua")
  w.widget.connectionReady = true
  local options = Menu.entry(w.widget, "battery_profile").options(w.widget)
  if options[1] then options[1].press(function() end) end
  return #options
end

-- A pack picked in the dashboard, whose profile is written with the pick: by its own `profile` entry, or with `byCapacity`
-- by the capacity the board has for one of its profiles.
local function pickPack(byCapacity)
  local widget = w.widget
  -- In any of its methods: on screen the dashboard puts another one in place of its own refresh.
  local apply
  for _, method in pairs(widget) do apply = apply or find(method, "batteryPickApplyStep") end
  assert(type(apply) == "function", "the battery pick's step was not found")
  widget.preferences = widget.preferences or {}
  widget.preferences.flightlog = { enabled = true, set_fc_profile = true }
  local pick, config = widget.state.batteryPick, widget.state.battery_config
  local pack = { id = "A1", profile = 2 }
  if byCapacity then pack = { id = "A1", cap = config.batteryCapacity_1, cells = config.batteryCellCount_1 } end
  pick.loaded, pick.byId, pick.boardProfile = true, { A1 = pack }, nil
  widget._batteryPickRequest = "A1"
  apply(widget)
  return pick.applied
end

local function finish()
  Stubs.releaseCard()
  print(string.format("%s: %d checks, %d failures", TITLE, checks, failures))
  os.exit(failures == 0 and 0 or 1)
end

return setmetatable({
  check = check,
  pushFrame = pushFrame,
  find = find,
  pass = pass,
  run = run,
  Msp = Msp,
  Pipeline = Pipeline,
  connected = connected,
  newWorld = newWorld,
  hidden = hidden,
  openPage = openPage,
  save = save,
  reload = reload,
  pageOpen = pageOpen,
  samePage = samePage,
  lose = lose,
  back = back,
  got = got,
  bytes = bytes,
  payloads = payloads,
  isOriginal = isOriginal,
  releasesAll = releasesAll,
  enterPhase = enterPhase,
  pressProfile = pressProfile,
  pickPack = pickPack,
  Stubs = Stubs,
  FC = FC,
  API_DIR = API_DIR,
  API_FILES = API_FILES,
  UID = UID,
  MIXER = MIXER,
  MIXER_INPUT = MIXER_INPUT,
  OVERRIDE = OVERRIDE,
  EEPROM = EEPROM,
  REBOOT = REBOOT,
  CLOCK = CLOCK,
  READ_BACK = READ_BACK,
  PAGE_WRITES = PAGE_WRITES,
  PASSES_PER_SECOND = PASSES_PER_SECOND,
  w = w,
  PROFILE = PROFILE,
  CHOICE = CHOICE,
  finish = finish,
}, { __index = _G, __newindex = _G })
