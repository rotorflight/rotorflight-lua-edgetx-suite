-- Two battery picks one after the other, the second while the first is still being written, on the real profile write: the
-- save pipeline, the MSP queue and the scripted flight controller. The flight controller, the card and the press have to
-- name the last one, and nothing is refused because something else is being written.
--   lua5.3 bin/dashboard/verify_battery_pick_last_press.lua [--trace]
local trace = arg and arg[1] == "--trace"
local W = assert(loadfile("bin/dashboard/battery_pick_world.lua"))(nil, trace)
local expect, passes, storedPack = W.expect, W.passes, W.storedPack

local WRITE, EEPROM = 176, 250

-- Connected, the picks loaded. `hold`: the EEPROM write goes unanswered, so what is written holds the slot.
local function start()
  local world = W.newWorld()
  W.connectAndLoad(world)
  passes(world, 30)
  local answer = W.FC.dynamicReply
  world.sent, world.reports = {}, {}
  W.FC.dynamicReply = function(command, payload)
    if command == WRITE then world.sent[#world.sent + 1] = "profile " .. payload[1] + 1 end
    if command == EEPROM then world.sent[#world.sent + 1] = "stored" end
    return answer(command, payload)
  end
  -- The first part of a request names its command (as in bin/msp/board_world.lua); held back, the flight controller never gets it.
  local toBoard, held = W.Stubs.onPush, false
  W.Stubs.onPush = function(frameType, p)
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local command = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      held = world.hold == true and command == EEPROM
    end
    if held then return true end
    return toBoard(frameType, p)
  end
  function world.pick(id, name)
    local w = world.w
    w._batteryPickPress = { report = function(value) world.reports[name] = value end }
    w._batteryPickRequest = id
    w.state.batteryPick.boardProfile = nil
  end
  function world.untilOut(pageId)
    for _ = 1, 60 do
      passes(world, 1)
      local shared = _G.rfsuite.tasks.savePipeline
      if shared and shared.run and shared.run.desc.pageId == (pageId or "battery_profile") and #world.sent > 0 then return true end
    end
    return false
  end
  function world.wire() return table.concat(world.sent, ", ") end
  return world
end

local function shared() return _G.rfsuite.tasks.savePipeline end
local function applied(world) return tostring(world.w.state.batteryPick.applied) end

do
  local world = start()
  world.pick("p1300", "first")
  passes(world, 60)
  expect(world.wire() == "profile 2, stored" and storedPack(world) == "p1300" and world.reports.first == "ok",
    "control: one pick is written, booked and said", world.wire() .. ", card " .. tostring(storedPack(world)))
end

do
  local world = start()
  world.hold = true
  world.pick("p1000", "first")
  expect(world.untilOut(), "control: the first pick holds the slot", world.wire())
  world.pick("p1300", "second")
  passes(world, 2)
  expect(world.reports.second ~= "failed", "a second pick is not refused", applied(world))
  world.hold = false
  passes(world, 120)
  expect(world.sent[#world.sent - 1] == "profile 2" and world.sent[#world.sent] == "stored", "the board ends on the second", world.wire())
  expect(storedPack(world) == "p1300" and _G.rfsuite.session.flightlog.batteryId == "p1300", "and the second is booked",
    tostring(storedPack(world)))
  expect(world.reports.second == "ok", "and said", tostring(world.reports.second))
end

do
  local world = start()
  world.hold = true
  world.pick("p1300", "first")
  world.untilOut()
  world.pick("p1000", "second")
  passes(world, 2)
  world.pick("p1300", "third")
  passes(world, 2)
  world.hold = false
  passes(world, 120)
  expect(world.wire() == "profile 2, stored, profile 2, stored", "of two that wait only the newest is written", world.wire())
  expect(storedPack(world) == "p1300" and world.reports.third == "ok" and world.reports.second == "failed", "booked and said",
    tostring(storedPack(world)) .. ", third " .. tostring(world.reports.third) .. ", second " .. tostring(world.reports.second))
end

do
  local world = start()
  world.hold = true
  local ticket = {}
  local link = _G.__rfsuite_msp_runtime_module.linkNow()
  local ok, why = _G.rfsuite.require("tasks/msp/save_pipeline.lua").startBackground({ pageId = "another", ticket = ticket,
    steps = { { command = WRITE, payload = { 4 } } } }, { link = link, id = link.id })
  expect(ok and world.untilOut("another"), "control: another write holds the slot", why)
  world.pick("p1000", "first")
  passes(world, 2)
  expect(shared().waiting ~= nil and world.reports.first ~= "failed", "a pick waits for another write", applied(world))
  world.hold = false
  passes(world, 120)
  expect(ticket.result and ticket.result.saved and storedPack(world) == "p1000" and world.reports.first == "ok",
    "both are carried out", world.wire() .. ", card " .. tostring(storedPack(world)))
end

do
  local world = start()
  world.hold = true
  world.pick("p1000", "first")
  world.untilOut()
  world.pick("p1300", "second")
  passes(world, 2)
  expect(shared().waiting ~= nil, "control: the second waits")
  local before = #world.sent
  W.Stubs.sensors["ARM"], W.Stubs.sensors["ARMD"] = 1, 0
  passes(world, 6)
  expect(_G.__rfsuite_msp_runtime_module.getState().lastArmed == true, "control: the model is armed")
  W.Stubs.sensors["ARM"], W.Stubs.sensors["ARMD"] = 0, 0
  world.hold = false
  passes(world, 200)
  local after = {}
  for i = before + 1, #world.sent do after[#after + 1] = world.sent[i] end
  expect(not string.find(table.concat(after, ", "), "profile 2", 1, true), "armed while it waits: it is never written, not after disarming either",
    table.concat(after, ", "))
  expect(shared().waiting == nil and world.reports.second == "failed", "and that is said", tostring(world.reports.second))
end

do
  local world = start()
  world.hold = true
  world.pick("p1000", "first")
  world.untilOut()
  world.pick("p1300", "second")
  passes(world, 2)
  if shared().waiting then shared().waiting[1].at = -1000 end
  passes(world, 2)
  expect(world.reports.second == "failed" and shared().waiting == nil, "too late: the second is given up and said", tostring(world.reports.second))
  world.hold = false
  passes(world, 120)
  expect(world.wire() == "profile 1, stored" and storedPack(world) == "p1000", "the first, which the board is on, is booked after all",
    world.wire() .. ", card " .. tostring(storedPack(world)))
end

W.Stubs.releaseCard()
-- The registry names the pack's profile itself, and the flight controller has never answered for its battery configuration: the
-- profile is written all the same, to the flight controller of the press. A pack that would need its capacity matched is
-- only recorded.
do
  local world = start()
  local w, session = world.w, _G.rfsuite.session
  W.FC.replies[32] = nil
  session.battery_config, session.batteryConfig, w.state.battery_config = nil, nil, nil
  for _, pack in ipairs(w.state.batteryPick.candidates) do if pack.id == "p1300" then pack.profile = 2 end end
  passes(world, 5)
  expect(w.state.battery_config == nil and session.battery_config == nil, "control: no battery configuration was read")
  world.pick("p1300", "own")
  passes(world, 80)
  expect(world.wire() == "profile 2, stored", "an entry's own profile is written without it", world.wire() .. ", " .. applied(world))
  expect(storedPack(world) == "p1300" and world.reports.own == "ok", "and the pack is booked and said", tostring(storedPack(world)))
  world.pick("p1000", "matched")
  passes(world, 80)
  expect(world.wire() == "profile 2, stored" and storedPack(world) == "p1000", "a pack without one is recorded and nothing is sent",
    world.wire() .. ", card " .. tostring(storedPack(world)))
end

local checks, failures = W.counts()
print(string.format("battery pick, last press: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
