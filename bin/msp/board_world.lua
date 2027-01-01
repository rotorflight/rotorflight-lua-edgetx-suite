-- The world of the board identity tests: the real dashboard, hosted tool, save pipeline, runtime and MSP transport on a scripted
-- receiver that stays connected while its flight controller can be swapped. A test file takes its names from here:
--   local _ENV = assert(loadfile("bin/msp/board_world.lua"))("name of the test")
-- `w` is the world as it stands (newWorld), `finish()` prints the count and ends the run.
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
  local list = string.sub(package.config, 1, 1) == "\\" and 'dir /b "src\\rfsuite\\tasks\\msp\\api\\*.lua"'
    or 'ls -1 "' .. API_DIR .. '"'
  local p = assert(io.popen(list))
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  assert(p:close())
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

local UID, MIXER, MIXER_INPUT, OVERRIDE, EEPROM, REBOOT = 160, 43, 171, 191, 250, 68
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
  if up then
    if not w.silent and not w.noFrames then pushFrame() end
  else
    w.forget()
  end
  if w.resetPass and w.resetPass() then
    -- This pass is owned by a consumer of the public MSP service, without Events.wakeup.
  elseif w.left then
    w.widget.refresh(w.widget, nil) -- fullscreen left, the widget still on the screen: no event
  elseif w.full then
    w.widget.refresh(w.widget, 0)
  else
    w.widget.background(w.widget)
  end
  if not up then w.forget() end
  if w.watchLink then w.watchLink() end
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

-- Board A on the link and the connect chain through. `w.mute[cmd]`: the board does not get that command, or, with
-- a number, not its next so many requests. `prepare(w)` runs before the first pass.
local function newWorld(withoutId, configure, prepare)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  if configure then configure(FC.replies) end
  Stubs.installTool()
  frameId = 0
  for k in pairs(w) do w[k] = nil end
  w.cycle, w.log, w.requests, w.armed, w.board, w.mute = 0, {}, {}, false, "A", {}
  if withoutId then w.mute[UID] = true end
  if prepare then prepare(w) end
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
  w.uidB = uidB
  local readForWrite = { [202] = 112, [204] = 111, [147] = 146, [185] = 184, [15] = 14,
    [239] = 240, [39] = 38, [223] = 132, [37] = 36, [13] = 12, [43] = 42, [176] = 175 }
  local records = { A = {}, B = {} }
  FC.dynamicReply = function(cmd, data)
    local bytes = {}
    for i, b in ipairs(data) do bytes[i] = b end
    w.log[#w.log + 1] = { at = w.cycle, board = w.board, cmd = cmd, bytes = bytes }
    if cmd == UID then return w.board == "B" and uidB or uid end
    -- The block against arming (MSP_SET_ARMING_DISABLED) stands in MSP_STATUS.
    if cmd == 99 then w.blocked = data[1] == 1 end
    if cmd == 101 and w.blocked then
      local status = { table.unpack(FC.replies[101]) }
      status[20] = status[20] | 1
      return status
    end
    local record = records[w.board]
    if readForWrite[cmd] then record[readForWrite[cmd]] = bytes end
    -- The reply has one byte in front. `w.keeps[81]`: acknowledged, and not taken.
    if cmd == 81 and not (w.keeps and w.keeps[81]) then record[80] = { 1, table.unpack(bytes) } end
    if record[cmd] then return record[cmd] end
    return FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if w.linkDown or w.silent then return true end
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      local current = w.queue and w.queue.currentMessage
      w.requests[#w.requests + 1] = { at = w.cycle, board = w.board, cmd = cmd,
        client = current and current.client }
      local mute = w.mute[cmd]
      muted = mute == true or (type(mute) == "number" and mute > 0)
      if muted and mute ~= true then w.mute[cmd] = mute - 1 end
    end
    if muted then return true end
    return toBoard(frameType, p)
  end

  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  local started = false
  assert(run(1500, function()
    local active = connected()
    if active then started = true end
    return started and active == false
  end), "the first connect did not finish")
  if not withoutId then assert(_G.rfsuite.session.mcu_id, "board A did not identify itself") end
  w.queue = Msp().getState().queue
end

local function hidden(name)
  local home = w.home
  local M = find(home.run, "M")
  return assert(find(home.run, name) or find(home.init, name) or find(M.buildUI, name), name .. " missing")
end

-- The page opened from the dashboard's menu, read and ready to be saved.
-- `standing`: from the tool's own menu, which stays when the page is left; otherwise on a visit, which closes it.
local function reopenPage(menuId, standing, leaveReadPending)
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
  assert(w.state.menu.getCurrentMenuId() == menuId, menuId .. " is not up, but " .. tostring(w.state.menu.getCurrentMenuId()))
  if not leaveReadPending then
    assert(run(400, function() return w.page.canSave == nil or w.page.canSave() == true end), menuId .. " was never ready to save")
  end
end

local function openPage(menuId, standing, withoutId)
  newWorld(withoutId)
  reopenPage(menuId, standing)
end

local function save() hidden("onSave")(true) end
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

local function editTrims()
  local ui = find(w.page.onSave, "ui")
  ui.config.swash_trim_0 = ui.config.swash_trim_0 + 7
  ui.dirty = true
  assert(run(400, function() return w.queue:isProcessed() end), "page queue did not settle")
end

local function readyTrims(withoutId)
  openPage("setup_mixer_trims_page", false, withoutId)
  editTrims()
end

local function outcome()
  run(600, function() return Pipeline().hasOutcome() end)
  local progress = Pipeline().getProgress()
  return progress and progress.result
end

local function silentSwap(passes)
  w.silent = true
  run(passes)
  w.board = "B"
  w.silent = false
end

-- The runtime also retries an unanswered UID during connect. Count only the save's requests,
-- including those the board never answers, by observing the current message at the wire.
local function saveCommands(board, from)
  local commands = {}
  for _, e in ipairs(w.requests) do
    if e.board == board and e.at > from and e.client == "save:setup_mixer_trims" then
      commands[#commands + 1] = tostring(e.cmd)
    end
  end
  return table.concat(commands, " ")
end

-- The MIXER_CONFIG fixture with swash_trim_0 raised by seven, then the empty EEPROM payload.
local ORIGINAL_WRITES = "43:0,0,0,165,1,1,0,17,0,0,0,7,0,0,0,0,0,0,0,0,0 250:"
local function pageWriteBytes(board, from)
  local actual = {}
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and PAGE_WRITES[e.cmd] then
      actual[#actual + 1] = tostring(e.cmd) .. ":" .. table.concat(e.bytes, ",")
    end
  end
  return table.concat(actual, " ")
end

local PID_WRITES = { [202] = true, [EEPROM] = true } -- MSP_SET_PID_TUNING

local function editPids()
  local ui = find(w.page.onSave, "ui")
  ui.config.pid_0_P = ui.config.pid_0_P + 7
  ui.dirty = true
end

local function waitForIdentity(board)
  w.board = board
  w.mute[UID] = nil
  assert(run(500, function()
    return Msp().getState().link.id ~= nil and _G.rfsuite.session.mcu_id ~= nil and w.queue:isProcessed()
  end), "late UID was not published")
end

local function checkReadRequired(label, writes)
  writes = writes or PID_WRITES
  local from = w.cycle
  save()
  run(80)
  check(got(w.board, from, writes) == "", label .. ": no page write or commit", got(w.board, from, writes))
  local saveText = find(hidden("checkPageSaveReady"), "SAVE_TEXT")
  check(w.state.saveOutcome and w.state.saveOutcome.message == saveText.identity_read_required,
    label .. ": requests that the page be read", w.state.saveOutcome and w.state.saveOutcome.message)
end

local function finish()
  Stubs.releaseCard()
  print(string.format("%s: %d checks, %d failed", TITLE, checks, failures))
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
  reopenPage = reopenPage,
  openPage = openPage,
  save = save,
  pageOpen = pageOpen,
  samePage = samePage,
  lose = lose,
  back = back,
  got = got,
  bytes = bytes,
  editTrims = editTrims,
  readyTrims = readyTrims,
  outcome = outcome,
  silentSwap = silentSwap,
  saveCommands = saveCommands,
  pageWriteBytes = pageWriteBytes,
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
  PAGE_WRITES = PAGE_WRITES,
  PASSES_PER_SECOND = PASSES_PER_SECOND,
  w = w,
  ORIGINAL_WRITES = ORIGINAL_WRITES,
  PID_WRITES = PID_WRITES,
  editPids = editPids,
  waitForIdentity = waitForIdentity,
  checkReadRequired = checkReadRequired,
  finish = finish,
}, { __index = _G, __newindex = _G })
