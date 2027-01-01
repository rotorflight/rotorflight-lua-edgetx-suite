-- The battery pick's own save, seen from the dashboard that made it: the real widget runtime,
-- lib/battery_pick.lua and lib/model_preferences.lua on the scripted flight controller
-- (bin/accounting/stubs), with a file stat that answers what the card really holds.
--
-- A pick records the pack in the model's store through model_preferences.saveByMcuId, which bumps
-- the reload request so that every OTHER reader of the store sees the change. The dashboard that
-- made the pick already holds the new values in memory, so it must not read the store again and
-- rebuild its theme for its own write. What is checked:
--
--   * after a pick on the ground, the dashboard that made it runs no preferences reload and no
--     theme resolve, and builds nothing for it; the pick is on the card and in the session;
--   * a save made elsewhere (the tool, another widget) is still picked up with one reload and
--     applied: well after the pick, and inside the stat interval just BEFORE the pick or just
--     AFTER it, before the dashboard has looked at the files again -- the radio's settings and the
--     model's store alike -- also where that other writer could not stat the reload request and
--     wrote it to the very size the pick had left it at;
--   * where the dashboard cannot stat the radio's settings file just before its own pick, it does
--     not take the save as its own and reloads once;
--   * the board profile a pack belongs to is worked out once per pack when the list is loaded,
--     and once more for the pack picked, against the configuration in hand then.
--
--   lua5.3 bin/dashboard/verify_battery_pick_own_write.lua [runtime.lua] [--trace]
-- luacheck: globals io os
local runtimePath = "src/rfsuite/widgets/dashboard/runtime.lua"
local trace = false
for _, a in ipairs(arg or {}) do
  if a == "--trace" then trace = true else runtimePath = a end
end

local W = assert(loadfile("bin/dashboard/battery_pick_world.lua"))(runtimePath, trace)
local Stubs, expect, newWorld, passes, connectAndLoad = W.Stubs, W.expect, W.newWorld, W.passes, W.connectAndLoad
local UID_COMMAND, FC, window, storedPack, foreignSave, foreignRadioSave = W.UID_COMMAND, W.FC, W.window, W.storedPack, W.foreignSave, W.foreignRadioSave

-- 1. The issue's sequence: connect, the prompt, the pilot picks a pack. Nothing else happens.
do
  if trace then print("scenario: pick on connect") end
  local world = newWorld()
  connectAndLoad(world)
  expect(world.matched == 2, "the list's load works out each pack's profile once", world.matched .. " line(s) for 2 packs")
  expect(world.w.state.batteryPick.candidates[2].targetProfile == 1, "control: the 1300 pack matches profile 2",
    tostring(world.w.state.batteryPick.candidates[2].targetProfile))
  passes(world, 30)
  window(world)
  collectgarbage("collect")
  local kbBefore = collectgarbage("count")
  world.counting, world.instructions, world.worstPass, world.peakKb = true, 0, 0, kbBefore
  _G.rfsuite.batteryPick.select("p1300")
  passes(world, 60)
  world.counting = false
  collectgarbage("collect")
  print(string.format("COUNT pick instructions=%d worstPass=%d reloads=%d resolves=%d builds=%d matched=%d "
    .. "peakKbAboveStart=%.0f retainedKb=%.1f", world.instructions, world.worstPass, world.prefReloads,
    world.resolves, world.builds, world.matched, world.peakKb - kbBefore, collectgarbage("count") - kbBefore))
  expect(storedPack(world) == "p1300", "control: the pick is on the card", tostring(storedPack(world)))
  expect(_G.rfsuite.session.flightlog and _G.rfsuite.session.flightlog.batteryId == "p1300",
    "control: the pick is in the session")
  expect(world.w.state.batteryPick.pending == false, "control: the prompt is answered")
  expect(world.w.state.batteryPick.applied == "written" or world.w.state.batteryPick.applied == "skipped",
    "control: the pick reached the profile write", tostring(world.w.state.batteryPick.applied))
  expect(world.prefReloads == 0, "own pick: the dashboard does not reload its preferences",
    world.prefReloads .. " reload(s)")
  expect(world.resolves == 0, "own pick: the theme is not resolved again", world.resolves .. " resolve(s)")
  -- The one build left is the zone without the prompt, which the answer changes; the second pick
  -- below, with no prompt up, shows that nothing else is built.
  expect(world.builds == 1, "own pick: the zone without the prompt is built once", world.builds .. " build(s)")
  expect(world.matched == 1, "control: the picked pack's profile is worked out once at the pick",
    world.matched .. " line(s)")
  expect(world.w._reloadPending == nil, "own pick: no reload is left pending", tostring(world.w._reloadPending))

  -- 2. Then a save from elsewhere: it is still picked up, once.
  window(world)
  foreignSave(world)
  passes(world, 40)
  expect(world.prefReloads == 1, "a model store save from elsewhere after the pick is reloaded once",
    world.prefReloads .. " reload(s)")
  expect(world.w.state.themeConfig and world.w.state.themeConfig.scheme == "dark",
    "a model store save from elsewhere after the pick is applied",
    tostring(world.w.state.themeConfig and world.w.state.themeConfig.scheme))
  expect(storedPack(world) == "p1300", "control: the foreign save kept the pick", tostring(storedPack(world)))

  -- And a second pick, after that reload: still its own write.
  window(world)
  _G.rfsuite.batteryPick.select("p1000")
  passes(world, 40)
  expect(storedPack(world) == "p1000", "control: the second pick is on the card", tostring(storedPack(world)))
  expect(world.prefReloads == 0, "a second own pick: no reload", world.prefReloads .. " reload(s)")
  expect(world.resolves == 0 and world.builds == 0, "a second own pick: no theme resolve and no build",
    world.resolves .. " resolve(s), " .. world.builds .. " build(s)")
end

-- 3. A save from elsewhere inside the stat interval around the pick, before the dashboard has
-- looked at the files again: the pick's own write must not hide it. Just before the pick and just
-- after it, for the radio's settings and for the model's store; and once more where the writer
-- after the pick could not stat the reload request and wrote it at 1 -- the size the pick had just
-- left it at, from the top of its rotation. A model save just before the pick keeps its content: the
-- pick puts its own value into the file as it stands on the card, not into the one in memory.
local CASES = {
  { which = "radio", order = "before" },
  { which = "model", order = "before" },
  { which = "radio", order = "after" },
  { which = "model", order = "after" },
  { which = "model", order = "after", blind = true, requestSize = 32 },
  -- No save from elsewhere: the dashboard's look at the radio's settings file just before its save
  -- fails, so it cannot tell the files from how it last saw them, takes nothing, and reloads.
  { unstatable = true },
}
for _, case in ipairs(CASES) do
  local name = case.unstatable and "pick with the radio's settings not stat-able"
    or (case.which .. " save " .. case.order .. " the pick" .. (case.blind and ", request not stat-able" or ""))
  if trace then print("scenario: " .. name) end
  local world = newWorld(case.requestSize)
  connectAndLoad(world)
  passes(world, 30)
  -- Right after the dashboard's look at the files, so that the save and the pick both land before
  -- the next one (one look per second, ten passes at the stub clock).
  local statAt = world.w._lastPrefsStatAt
  for _ = 1, 20 do
    passes(world, 1)
    if world.w._lastPrefsStatAt ~= statAt then break end
  end
  statAt = world.w._lastPrefsStatAt
  window(world)
  local function foreign()
    if case.which == "radio" then foreignRadioSave(world, 45) elseif case.which == "model" then foreignSave(world, case.blind) end
  end
  if case.order == "before" then foreign() end
  local stat = _G.fstat
  if case.unstatable then
    -- Until the pick takes its request: the look before the save, and not the one after it.
    _G.fstat = function(path)
      if world.w._batteryPickRequest ~= nil and type(path) == "string"
          and string.find(path, "RFSUITE/user/preferences.", 1, true) then return nil end
      return stat(path)
    end
  end
  -- The board is already on the pack's profile, so nothing is sent and the pick lands on the card in
  -- the pass that takes the request, which is the moment this case is about.
  do
    local pick = world.w.state.batteryPick
    for _, pack in ipairs(pick.candidates) do
      if pack.id == "p1000" then
        pick.boardProfile = pack.targetProfile
        pick.boardProfileIdentity = world.w.state.battery_config.readIdentity
      end
    end
  end
  _G.rfsuite.batteryPick.select("p1000")
  for _ = 1, 5 do
    passes(world, 1)
    if world.w._batteryPickRequest == nil then break end
  end
  _G.fstat = stat
  if case.order == "after" then foreign() end
  expect(world.w._batteryPickRequest == nil and world.w._lastPrefsStatAt == statAt,
    "control: the pick and the save landed before the next look at the files (" .. name .. ")",
    tostring(statAt) .. " -> " .. tostring(world.w._lastPrefsStatAt))
  expect(storedPack(world) == "p1000", "control: the pick is on the card (" .. name .. ")", tostring(storedPack(world)))
  passes(world, 40)
  expect(world.prefReloads == 1, "a " .. name .. " is reloaded once", world.prefReloads .. " reload(s)")
  if case.which == "radio" then
    expect(world.w.preferences and world.w.preferences.flightlog.min_seconds == 45,
      "a " .. name .. " is applied",
      tostring(world.w.preferences and world.w.preferences.flightlog.min_seconds))
  elseif case.which == "model" then
    expect(world.w.state.themeConfig and world.w.state.themeConfig.scheme == "dark",
      "a " .. name .. " is applied",
      tostring(world.w.state.themeConfig and world.w.state.themeConfig.scheme))
  end
end

-- 4. The board's battery configuration replaced after the list was loaded, with the 1300 mAh
-- capacity moved from profile 2 to profile 3: the pick works the profile out again, once, against
-- the configuration in hand, because a new configuration is what can turn a capacity into a profile.
do
  if trace then print("scenario: battery configuration replaced") end
  local world = newWorld()
  connectAndLoad(world)
  local cfg = {}
  for k, v in pairs(_G.rfsuite.session.battery_config) do cfg[k] = v end
  cfg.batteryCapacity_1, cfg.batteryCapacity_2 = cfg.batteryCapacity_2, cfg.batteryCapacity_1
  _G.rfsuite.session.battery_config = cfg
  passes(world, 2)
  window(world)
  _G.rfsuite.batteryPick.select("p1300")
  passes(world, 5)
  expect(world.matched == 1, "replaced configuration: worked out once for the pick", world.matched .. " line(s)")
  expect(world.w.state.batteryPick.candidates[2].targetProfile == 2,
    "replaced configuration: the picked pack takes the profile the new configuration gives",
    tostring(world.w.state.batteryPick.candidates[2].targetProfile))
end

-- 4. The board first, the card after its answer: a write that fails leaves the recorded pack as it
-- was. The answer is handed in by hand, so each state between the press and the reply can be read.
do
  if trace then print("scenario: the board first") end
  local world = newWorld()
  connectAndLoad(world)
  passes(world, 30)
  local BatteryPick = _G.rfsuite.require("lib/battery_pick.lua")
  local realApply = BatteryPick.applyProfile
  local answers, applied = {}, 0
  BatteryPick.applyProfile = function(target, opts)
    applied = applied + 1
    answers[#answers + 1] = opts.answer
    world.lastTarget = target
    return true, "queued"
  end
  local w = world.w
  local reports = {}
  local function press(id)
    w._batteryPickPress = { report = function(value) reports[#reports + 1] = value end }
    w._batteryPickRequest = id
    -- The scripted board is on profile 2 from the start; a known match would send nothing.
    w.state.batteryPick.boardProfile = nil
  end

  press("p1300")
  passes(world, 3)
  expect(applied == 1 and world.lastTarget == 1, "a pick sends the pack's profile", applied .. " write(s)")
  expect(storedPack(world) == nil, "nothing is on the card before the board has answered", tostring(storedPack(world)))
  expect(_G.rfsuite.session.flightlog == nil or _G.rfsuite.session.flightlog.batteryId == nil,
    "nothing is in the session before the board has answered")
  expect(w.state.batteryPick.pending == true, "the prompt stands while the write is out")

  answers[1](false)
  passes(world, 3)
  expect(reports[#reports] == "failed", "a write given up says so", tostring(reports[#reports]))
  expect(storedPack(world) == nil and w.state.batteryPick.selectedId == nil, "a write given up records no pack",
    tostring(storedPack(world)))
  expect(w.state.batteryPick.pending == true, "the prompt still stands, for another press")
  answers[1](true)
  passes(world, 3)
  expect(storedPack(world) == nil, "a late answer to the write given up records nothing", tostring(storedPack(world)))

  press("p1300")
  passes(world, 3)
  answers[2](true)
  expect(storedPack(world) == nil, "the reply itself writes no card: the job pass does", tostring(storedPack(world)))
  passes(world, 3)
  expect(storedPack(world) == "p1300", "an answered write records the pack", tostring(storedPack(world)))
  expect(w.state.batteryPick.selectedId == "p1300" and w.state.batteryPick.pending == false,
    "and answers the prompt")
  expect(w.state.batteryPick.boardProfile == 1, "and the board's profile is known", tostring(w.state.batteryPick.boardProfile))

  -- A failed pick of another pack leaves the one in force, with its profile.
  press("p1000")
  passes(world, 3)
  answers[3](false)
  passes(world, 3)
  expect(storedPack(world) == "p1300" and w.state.batteryPick.selectedId == "p1300",
    "a failed pick of another pack leaves the one before it", tostring(storedPack(world)))

  -- The pilot closes the picker while the write is out: the answer still records the pack.
  press("p1000")
  passes(world, 3)
  w.state.batteryPick.dismissed, w.state.batteryPick.pending = true, false
  answers[4](true)
  passes(world, 3)
  expect(storedPack(world) == "p1000", "an answer after the picker was closed still records the pack",
    tostring(storedPack(world)))

  -- A later pick overtakes an earlier one still out.
  press("p1300")
  passes(world, 3)
  press("p1000")
  passes(world, 3)
  local before = storedPack(world)
  answers[5](true)
  passes(world, 3)
  expect(storedPack(world) == before, "an answer to a pick overtaken by another records nothing", tostring(storedPack(world)))
  answers[6](true)
  passes(world, 3)
  expect(storedPack(world) == "p1000", "the later pick's answer does", tostring(storedPack(world)))

  -- A write out, the picker closed and opened again, and NO BATTERY chosen: the later answer stands.
  press("p1300")
  passes(world, 3)
  press(false)
  passes(world, 3)
  expect(storedPack(world) == nil or storedPack(world) == "", "NO BATTERY over a write still out clears the pack",
    tostring(storedPack(world)))
  answers[#answers](true)
  passes(world, 3)
  expect(storedPack(world) == nil or storedPack(world) == "", "and the earlier write's answer does not bring it back",
    tostring(storedPack(world)))
  press("p1000")
  passes(world, 3)
  answers[#answers](true)
  passes(world, 3)
  expect(storedPack(world) == "p1000", "control: a pick after that still records", tostring(storedPack(world)))

  -- A write out and a later answer from outside: the press is told, and is not left saying SENDING.
  reports = {}
  press("p1300")
  passes(world, 3)
  expect(#reports == 0, "a press out has no outcome yet", #reports .. " report(s)")
  w._batteryPickRequest = false
  passes(world, 3)
  expect(reports[#reports] == "failed", "a later answer from elsewhere settles the press", tostring(reports[#reports]))
  answers[#answers](true)
  passes(world, 3)
  expect(#reports == 1, "and the earlier reply says nothing more", #reports .. " report(s)")

  -- A press the job has not taken yet, replaced from outside: told, and not closed as done.
  reports = {}
  press("p1300")
  _G.rfsuite.batteryPick.select(nil)
  expect(reports[1] == "failed" and w._batteryPickPress == nil, "a press replaced before the job ran is told at once",
    tostring(reports[1]))
  passes(world, 3)
  expect(#reports == 1 and (storedPack(world) == nil or storedPack(world) == ""),
    "and the answer that replaced it is what stands", #reports .. " report(s), " .. tostring(storedPack(world)))

  -- The same pack picked twice: each write answers for itself.
  press("p1300")
  passes(world, 3)
  local first = answers[#answers]
  press("p1300")
  passes(world, 3)
  local second = answers[#answers]
  first(false)
  passes(world, 3)
  second(true)
  passes(world, 3)
  expect(storedPack(world) == "p1300", "an earlier failure does not throw away the later write's answer", tostring(storedPack(world)))
  press("p1000")
  passes(world, 3)
  first = answers[#answers]
  press("p1000")
  passes(world, 3)
  first(true)
  passes(world, 3)
  expect(storedPack(world) == "p1300", "nor does an earlier success record before the later write has answered", tostring(storedPack(world)))
  answers[#answers](true)
  passes(world, 3)
  expect(storedPack(world) == "p1000", "control: the later write's answer records", tostring(storedPack(world)))

  -- The board has answered and the card refuses: the press is told, as the pack did not reach the store.
  do
    local select = BatteryPick.select
    BatteryPick.select = function() return false end
    reports = {}
    local before = storedPack(world)
    press("p1300")
    passes(world, 3)
    answers[#answers](true)
    passes(world, 3)
    BatteryPick.select = select
    expect(reports[#reports] == "failed" and storedPack(world) == before, "a card that refuses the pack says so",
      tostring(reports[#reports]))
  end

  -- Armed on the link since the answer, whatever the telemetry says: nothing recorded.
  do
    local armedOnLink = BatteryPick.armedOnLink
    reports = {}
    local before = storedPack(world)
    press("p1300")
    passes(world, 3)
    answers[#answers](true)
    BatteryPick.armedOnLink = function() return true end
    passes(world, 3)
    BatteryPick.armedOnLink = armedOnLink
    expect(reports[#reports] == "failed" and storedPack(world) == before, "armed on the link: the answer records nothing",
      tostring(reports[#reports]) .. ", " .. tostring(storedPack(world)))
  end

  -- Refused at the write: the same as given up.
  BatteryPick.applyProfile = function() return false, "noqueue" end
  w.state.batteryPick.boardProfile = nil
  reports = {}
  press("p1300")
  passes(world, 3)
  expect(reports[#reports] == "failed" and storedPack(world) == "p1000", "a write refused at once records nothing",
    tostring(reports[#reports]) .. ", " .. tostring(storedPack(world)))

  BatteryPick.applyProfile = realApply

  -- The real write: an accepted UID permits the profile, the matching read-back
  -- permits EEPROM, and a late answer to the failed step changes nothing. In front of
  -- the first request and of EEPROM the flight controller is asked for its clock, and a
  -- clock that is not set any more permits none.
  local added, CLOCK_COMMAND = {}, 187
  local Runtime = _G.rfsuite.require("tasks/msp/runtime.lua")
  local getState = Runtime.getState
  local actualState = getState()
  Runtime.getState = function()
    return { link = actualState.link, values = actualState.values, queue = { add = function(_, m) added[#added + 1] = m end } }
  end
  local got = {}
  local evidence = w.state.battery_config.readIdentity
  local function start()
    local ok = BatteryPick.applyProfile(1, { evidence = evidence, answer = function(v) got[#got + 1] = v end })
    expect(ok == true and #added == 1 and added[1].command == CLOCK_COMMAND,
      "the battery write asks for the clock first", tostring(#added))
    added[1].processReply(added[1], { 0, 1 })
    expect(#added == 2 and added[2].command == UID_COMMAND, "then queues the identity request", tostring(#added))
    added[2].processReply(added[2], FC.replies[UID_COMMAND])
    expect(#added == 3 and added[3].command == 176, "matching UID queues only the profile", tostring(#added))
  end
  start()
  added[3].errorHandler(added[3], "timeout")
  expect(#added == 3, "a failed profile does not queue EEPROM", tostring(#added))
  added[3].processReply(added[3], "")
  expect(#got == 1 and got[1] == false, "a given-up chain answers false, once", #got .. " answer(s)")
  for _, restarted in ipairs({ true, false }) do
    added, got = {}, {}
    start()
    added[3].processReply(added[3], "")
    expect(#added == 4 and added[4].command == 175, "acknowledged profile queues verification", tostring(#added))
    added[4].processReply(added[4], {1})
    expect(#added == 5 and added[5].command == CLOCK_COMMAND, "matching profile asks for the clock again", tostring(#added))
    added[5].processReply(added[5], { 0, restarted and 0 or 1 })
    if restarted then
      expect(#added == 5 and #got == 1 and got[1] == false, "a flight controller that restarted in between gets no EEPROM, and the answer is false",
        #added .. " request(s), " .. tostring(got[1]))
    else
      expect(#added == 6 and added[6].command == 250, "a clock that stands queues EEPROM", tostring(#added))
      added[6].processReply(added[6], "")
      added[6].processReply(added[6], "")
      expect(#got == 1 and got[1] == true, "the last reply answers true", #got .. " answer(s)")
    end
  end
  Runtime.getState = getState
end

-- The instruction probe's own control: a loop it must count.
do
  local spent = 0
  debug.sethook(function() spent = spent + 1 end, "", 1)
  local x = 0
  for i = 1, 1000 do x = x + i end
  debug.sethook()
  expect(spent > 1000 and x > 0, "control: the instruction probe counts", spent .. " instructions")
end

-- The memory probe's own control: an allocation it must see.
do
  collectgarbage("collect")
  local before = collectgarbage("count")
  local hold = {}
  for i = 1, 4096 do hold[i] = string.rep("x", 64) .. i end
  local after = collectgarbage("count")
  expect(after - before > 200 and #hold == 4096, "control: the memory probe sees an allocation",
    string.format("%.0f kB", after - before))
end

Stubs.releaseCard()
local checks, failures = W.counts()
if failures > 0 then
  print(string.format("%d of %d battery pick own-write checks failed", failures, checks))
  os.exit(1)
end
print(string.format("%d battery pick own-write checks, 0 failures", checks))
