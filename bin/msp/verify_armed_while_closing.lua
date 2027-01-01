-- A model armed while the tool closes. The closing tool still sends what its pages and a running save have queued, and has to stop
-- where the model arms, as the open tool does: firmware up to 4.6.0 restarts on MSP_REBOOT even while it is armed. The real tool,
-- queue and save pipeline on the accounting stubs, on a scripted flight controller that arms as the firmware does: on the switch,
-- unless an override or the block against arming stands. Offline, from the repository root:
--   lua5.3 bin/msp/verify_armed_while_closing.lua [--verbose]
local verbose = arg and arg[1] == "--verbose"
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. (detail ~= nil and ": " .. tostring(detail) or "")) end
end
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local FILES = {}
do
  local p = assert(io.popen('ls -1 "src/rfsuite/tasks/msp/api"'))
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

local OVERRIDE, RELEASE = 191, 2501
local READ_BACK = { [43] = 42, [11] = 10, [37] = 36, [91] = 90 }
local home, state, page, push = nil, nil, nil, Stubs.pushFrame
local delay, waiting, now, silent, frame, ended, refused
local switch, fcArmed, blocked, held, got, armedAt, ending
-- got: every command that reached the armed flight controller, with the passes since it armed.
local function overridden() return next(held) ~= nil end
local function fcTick()
  if switch and not fcArmed and not blocked and not overridden() and not silent and not ending then fcArmed, armedAt = true, now end
end
local function pass()
  Stubs.tick()
  now, frame = now + 1, (frame + 1) % 256
  fcTick()
  if not silent then push(0x88, { 0xEA, 0xC8, frame, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, fcArmed and 1 or 0, 0x10, 0x11, 0x09, 0x60 }) end
  while waiting[1] and waiting[1].at <= now do push(0x7B, table.remove(waiting, 1).frame) end
  if home.run(0) == 2 then ended = true end
end
local function run(n, stop)
  for i = 1, n do
    if ended then return i - 1 end
    pass()
    if stop and stop() then return i end
  end
end
-- Opened from the dashboard, the tool closes without waiting, and the dashboard carries on what is still to be sent.
local function dashboard(n)
  local Runtime, Pipeline = _G.rfsuite.require("tasks/msp/runtime.lua"), _G.rfsuite.require("tasks/msp/save_pipeline.lua")
  for _ = 1, n do
    Stubs.tick()
    now = now + 1
    while waiting[1] and waiting[1].at <= now do push(0x7B, table.remove(waiting, 1).frame) end
    Runtime.tick()
    Pipeline.wakeup()
  end
end
local hosted = false
local reached -- every command, armed or not
local function openPage(id)
  Stubs.clearCard() Stubs.install(".") FC.install(Stubs) Stubs.reset() FC.reset()
  FC.loadReplies("src/rfsuite/tasks/msp/api", FILES)
  Stubs.installTool()
  delay, waiting, now, silent, frame, ended, refused = 0, {}, 0, false, 0, false, nil
  switch, fcArmed, blocked, held, got, armedAt, ending = false, false, false, {}, {}, nil, nil
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  Stubs.sensors["RQly"], Stubs.sensors["1RSS"] = 100, -60
  _G.getSourceValue = function(name) return Stubs.sensors[name], Stubs.sensors[name] ~= nil end
  reached = {}
  FC.dynamicReply = function(cmd, data)
    refused = nil
    reached[cmd] = true
    if fcArmed then got[#got + 1] = { cmd = cmd, data = data[1], after = now - armedAt } end
    if cmd == OVERRIDE and #data >= 3 then held[data[1]] = data[2] + data[3] * 256 ~= RELEASE or nil end
    if cmd == 99 then
      blocked = data[1] == 1
      if blocked and fcArmed then ending, fcArmed = "DISARMED by the block", false end
    end
    if cmd == 250 and fcArmed then refused = true return {} end
    if cmd == 68 then
      if fcArmed then ending, fcArmed = "RESTARTED while armed", false end
      silent = true
    end
    if READ_BACK[cmd] then FC.replies[READ_BACK[cmd]] = { table.unpack(data) } end
    if cmd == 101 then
      local status = { table.unpack(FC.replies[cmd]) }
      status[7] = (status[7] & 0xFE) | (fcArmed and 1 or 0)
      status[20] = blocked and 1 or 0
      return status
    end
    return FC.replies[cmd]
  end
  Stubs.pushFrame = function(command, f)
    if refused and command == 0x7B then f[3], refused = f[3] | 0x80, nil end
    if command ~= 0x7B or delay == 0 then return push(command, f) end
    waiting[#waiting + 1] = { at = now + delay, frame = f }
  end
  local toBoard = Stubs.onPush
  Stubs.onPush = function(...) if silent then return true end return toBoard(...) end
  home = assert(loadfile("src/rfsuite/ui/home.lua"))()
  home.init({ hosted = hosted })
  state = assert(find(home.run, "state"))
  assert(run(600, function() return not state.initialLoad and _G.rfsuite.session.mcu_id ~= nil end), "never connected")
  run(60)
  assert(assert(find(home.init, "openLanding"))(id), "the page is not offered")
  state.pendingBuildUI = true
  assert(run(400, function()
    page = find(home.run, "getActivePageModule")()
    return page and page.canSave and page.canSave() == true
  end), "the page was never read")
end
local function pageSave() return page.onSave({ requestRebuild = function() end, reportSave = function() end }) end
-- Pressed, and nothing of it written yet: the closing tool brings it on its way first.
local function pressed() state.pendingSaveAction = pageSave end
local CASES = {
  { "Configuration", function() openPage("setup_configuration_page") find(page.onSave, "ui").dirty = true end, pageSave, { 11, 250, 68 } },
  { "Configuration, Save only pressed", function() openPage("setup_configuration_page") find(page.onSave, "ui").dirty = true end, pressed, { 11, 250, 68 } },
  { "Swash Geometry", function()
    openPage("setup_mixer_swashgeometry_page")
    local ui = find(page.onSave, "ui")
    ui.config.swash_phase = ui.config.swash_phase + 7
    ui.dirty = true
  end, pageSave, { 43, 171, 250 } },
  { "Modes", function()
    openPage("setup_controls_modes_page")
    local ui = find(find(page.onSave, "saveModes") or page.onSave, "ui")
    for slot = 1, 2 do
      ui.modeRanges[slot].auxChannelIndex, ui.modeRanges[slot].range = 1, { start = 1300, ["end"] = 1700 }
      ui.dirtySlots[slot] = true
    end
    ui.dirty = true
  end, pageSave, { 99, 35, 250 } },
}

-- Save, `close` passes later the close begins (nil: the tool stays open), and the switch goes on `flip` passes behind that (nil:
-- never). `from`: how many passes behind the arm what reaches the flight controller counts as late. The closing tool reads the
-- arming first in each pass, so for it nothing may come any more once the frame is there; the open one sends first, then reads.
local function leg(case, wait, close, flip, from)
  case[2]()
  delay = wait
  case[3]()
  if close and close > 0 then run(close) end
  if close then home.requestClose() end
  local Armed = _G.rfsuite.require("lib/armed.lua")
  local seen, passes = false, 0
  while not ended and passes < (close and 400 or (flip or 60) + 40) do
    if passes == flip then switch = true end
    pass()
    passes = passes + 1
    seen = seen or fcArmed and not ended and Armed.isArmed()
  end
  local late = {}
  for _, g in ipairs(got) do if g.after >= from then late[#late + 1] = g.cmd .. " after " .. g.after end end
  return armedAt ~= nil, seen, late, ending, passes
end

for _, case in ipairs(CASES) do
  for _, wait in ipairs({ 0, 1, 5 }) do
    for _, host in ipairs({ false, true }) do
      hosted = host
      local label = string.format("%s, %s, answers after %.1f s", case[1], host and "in the dashboard" or "Tools page", wait / 10)
      if wait == 0 then
        leg(case, wait, 0, nil, 0)
        if host then dashboard(60) end
        local missing = {}
        for _, cmd in ipairs(case[4]) do if not reached[cmd] then missing[#missing + 1] = cmd end end
        check(#missing == 0, label .. ", never armed: the save goes out behind the close (control)", table.concat(missing, ", "))
      end
      local armedOpen, openLate = 0, {}
      for flip = 0, 12, 6 do
        local armed, _, late = leg(case, wait, nil, flip, 2)
        if armed then armedOpen = armedOpen + 1 end
        for i = 1, #late do openLate[#openLate + 1] = late[i] end
      end
      check(armedOpen > 0 and #openLate == 0, label .. ", tool open: nothing goes out once armed (control)", armedOpen .. " armed; " .. table.concat(openLate, ", "))
      local armedLegs, unseen, longest, sentLate, ends = 0, 0, 0, {}, {}
      for _, close in ipairs({ 0, 3 }) do
        for flip = 0, 15, 3 do
          local armed, seen, late, ending, passes = leg(case, wait, close, flip, 0)
          longest = math.max(longest, passes)
          if armed then
            armedLegs = armedLegs + 1
            if not seen then unseen = unseen + 1 end
            for i = 1, #late do sentLate[#sentLate + 1] = late[i] end
            ends[#ends + 1] = ending
          end
        end
      end
      check(armedLegs > 0 and unseen == 0, label .. ", tool closing: the arm is seen", unseen .. " of " .. armedLegs .. " not")
      check(#sentLate == 0, label .. ", tool closing: nothing goes out once armed", table.concat(sentLate, ", ", 1, math.min(#sentLate, 8)) .. " (" .. #sentLate .. ")")
      check(#ends == 0, label .. ", tool closing: neither restarted nor disarmed", table.concat(ends, ", "))
      check(longest <= 160, label .. ": the tool closes", longest)
    end
  end
end
print(string.format("armed while the tool closes: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
