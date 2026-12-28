-- The dashboard's theme across a reconnect, with the real widget runtime and the real MSP runtime
-- on a scripted flight controller (bin/accounting/stubs). The link is dropped and brought back
-- through getRSSI, the board's UID answer is held back to model a slow read, and a setting saved
-- while the link is down leaves a preferences reload pending, as the pilot's sequence does.
--
-- What is checked: while the link is up and its UID read has not settled, the model's theme is not
-- released from the module cache and no other theme is resolved in its place; once the UID arrives
-- the model's theme comes back without its cached modules being read from the card again, and the
-- pending reload runs once; a UID read that settles without a UID (an empty answer, or given up
-- after its retries) lets the radio's theme in without waiting for a retry to succeed.
--
-- And the link lost on the ground: the per-model half of the preferences stamp goes with the
-- board's id, which is not a preferences change, so no reload runs in the disconnected stretch and
-- the model's theme is neither released at the disconnect nor read from the card again at the
-- reconnect; a radio setting saved while the link is down is still picked up. A change found while
-- its reload is deferred is found once, not again on every stat interval of the deferral, and when
-- the reload runs it reads only the file that moved -- both where both moved while it waited, or
-- where a change was signalled by the reload request alone, before the reload waited or while.
--
-- And the two ends of that wait: armed before the UID read has an answer, the read is not sent
-- before the disarm, so no theme is resolved and the splash stays until then, past its soft
-- timeout and in full screen too; a board whose API version is refused never connects, so the model's theme stays in hand
-- behind its refusal screen as while the link is down. And a dashboard built again while the read
-- has no answer waits as well.
--
-- And the voltage bounds at the reconnect: a connection whose cell count is not known when
-- everything else is ready builds its scene once, on the pack's bounds, when the count arrives,
-- and still builds it within a few seconds when no count comes. A count guessed from the pack
-- voltage counts as not known when it differs from the last count the cell count sensor gave, and
-- as known when it matches or the model has no such sensor.
--
--   lua5.3 bin/dashboard/verify_theme_reconnect.lua [runtime.lua] [--trace]
local runtimePath = "src/rfsuite/widgets/dashboard/runtime.lua"
local trace = false
for _, a in ipairs(arg or {}) do
  if a == "--trace" then trace = true else runtimePath = a end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()

local API_DIR = "src/rfsuite/tasks/msp/api"
local MODEL_THEME = "/themes/urban/"
local UID_COMMAND = 160
local BATTERY_STATE_COMMAND = 130

local function listLuaFiles(path)
  local pipe = assert(io.popen("ls -1 " .. path .. " 2>/dev/null"))
  local names = {}
  for name in pipe:lines() do
    if string.match(name, "%.lua$") then names[#names + 1] = name end
  end
  pipe:close()
  table.sort(names)
  return names
end

local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. detail) or ""))
  end
end

local function upvalue(fn, name)
  for i = 1, 200 do
    local key, value = debug.getupvalue(fn, i)
    if not key then break end
    if key == name then return value, i end
  end
  error("missing production upvalue: " .. name)
end

local function modelThemeModules()
  local n = 0
  for path in pairs(_G.rfsuite.modules or {}) do
    if string.find(path, MODEL_THEME, 1, true) then n = n + 1 end
  end
  return n
end

-- The widget the passes drive, with its theme resolves and preferences reloads counted where they
-- happen (instrumentation only; the calls go through). A widget built later is instrumented the
-- same way when it takes over.
local function instrument(world, w)
  world.w = w
  local work = upvalue(w.background, "performBackgroundWork")
  local reloadActiveTheme, index = upvalue(work, "reloadActiveTheme")
  debug.setupvalue(work, index, function(self, ...)
    local r = reloadActiveTheme(self, ...)
    world.reloads[#world.reloads + 1] = { pass = world.pass, theme = self.themePath }
    if trace then print("    resolve " .. tostring(self.themePath) .. " at pass " .. world.pass) end
    return r
  end)
  -- Every preferences reload that runs (it answers true), counted the same way.
  local reloadPreferencesIfNeeded, pIndex = upvalue(work, "reloadPreferencesIfNeeded")
  world.prefsFn = reloadPreferencesIfNeeded
  debug.setupvalue(work, pIndex, function(self, ...)
    world.inPrefs = true
    local r = reloadPreferencesIfNeeded(self, ...)
    world.inPrefs = false
    if r == true then
      world.prefReloads = world.prefReloads + 1
      if trace then print("    preferences reload at pass " .. world.pass) end
    end
    return r
  end)
end

-- One world per scenario: a fresh card, session, module cache and widget.
local function newWorld()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, listLuaFiles(API_DIR))
  Stubs.clearCard()
  Stubs.prefsStat = { size = 1 }
  -- The card lists the settings file, so it holds one that reads. A card that lists the file and
  -- never gives it is one whose settings are not read (lib/preferences.lua), which this run is not about.
  local prefsFile = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(prefsFile, "return {}\n-- generation 1 \n")
  io.close(prefsFile)
  -- A helicopter idling on the bench, as bin/accounting/measure.lua scripts it.
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
    ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0,
    ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end

  local world = { linkUp = true, holdUid = false, emptyUid = false, heldUid = {},
    cardLoads = 0, reloads = {}, released = 0, pass = 0, builds = 0, peakKb = 0, baseKb = 0,
    cached = {}, cachedReloads = 0, counting = false, instructions = 0, worstPass = 0,
    stats = {}, statCalls = {}, prefReloads = 0 }
  _G.getRSSI = function() return world.linkUp and 100 or 0 end

  -- The stub answers one stat for every file; a path given its own here answers that instead, so
  -- the radio's preferences file can change without the model's file changing with it. Every
  -- stat is counted per path.
  local fstat = _G.fstat
  _G.fstat = function(path, ...)
    world.statCalls[path] = (world.statCalls[path] or 0) + 1
    if world.stats[path] ~= nil then return world.stats[path] end
    return fstat(path, ...)
  end

  -- The board's UID answer, held back while `holdUid` is set: the request is kept and answered
  -- when the hold is lifted, as a board that answers late does. `emptyUid` answers with nothing.
  local onPush = Stubs.onPush
  Stubs.onPush = function(frameType, payload)
    local cmd = (payload[3] and (payload[3] & 0x10) ~= 0) and ((payload[5] or 0) | ((payload[6] or 0) << 8)) or nil
    if cmd == UID_COMMAND and world.holdUid then
      world.heldUid[#world.heldUid + 1] = { frameType, payload }
      return true
    end
    if cmd == UID_COMMAND and world.emptyUid then
      local saved = FC.replies[UID_COMMAND]
      FC.replies[UID_COMMAND] = {}
      local r = onPush(frameType, payload)
      FC.replies[UID_COMMAND] = saved
      return r
    end
    return onPush(frameType, payload)
  end
  function world.releaseUid()
    world.holdUid = false
    local held = world.heldUid
    world.heldUid = {}
    for i = 1, #held do onPush(held[i][1], held[i][2]) end
  end

  -- Module reads from the card for the model's theme, wherever they come from.
  local loadScript = _G.loadScript
  _G.loadScript = function(path, ...)
    if type(path) == "string" and string.find(path, MODEL_THEME, 1, true) then
      world.cardLoads = world.cardLoads + 1
      if world.cached[path] then world.cachedReloads = world.cachedReloads + 1 end
      if trace then print("    card read " .. path .. " at pass " .. world.pass) end
    end
    return loadScript(path, ...)
  end

  -- The per-model store of the board the scripted flight controller identifies as, written
  -- through the suite's own writer. The radio's settings are the shipped defaults.
  local Uid = _G.rfsuite.require("tasks/msp/api/uid.lua")
  world.mcuId = Uid.parse(FC.replies[UID_COMMAND]).mcuId
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  world.MP = MP
  world.globalPath = MP.preferencesPath()
  world.modelPrefs = { dashboard = { overrides = true, model_theme_preflight = "system/urban" } }
  assert(MP.saveByMcuId(world.mcuId, world.modelPrefs), "model store write")

  local Runtime = assert(loadfile(runtimePath))()
  local w = Runtime.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  instrument(world, w)

  -- Every scene the widget hands to LVGL, with the job that built it and the theme it was built for.
  world.trees = {}
  local build = _G.lvgl.build
  _G.lvgl.build = function(children, ...)
    local job = world.w and world.w._job
    world.trees[#world.trees + 1] = { pass = world.pass, kind = job and job.kind, children = children,
      fullscreen = job and (job.fullscreenSplash or job.fullscreen) or false,
      theme = world.w and world.w.themePath, count = type(children) == "table" and #children or 0,
      vMin = world.w and world.w.state.themeConfig and world.w.state.themeConfig.v_min,
      vMax = world.w and world.w.state.themeConfig and world.w.state.themeConfig.v_max }
    return build(children, ...)
  end
  return world
end


local function passes(world, n, label)
  for _ = 1, n do
    world.pass = world.pass + 1
    local before = modelThemeModules()
    local reloadsBefore = #world.reloads
    local builtBefore = world.w.built == true
    local fblBefore = world.w.state.fblConnected == true
    Stubs.tick()
    if world.counting then
      -- Lua VM instructions of the pass, the unit bin/accounting/measure.lua prices passes in.
      local spent = 0
      debug.sethook(function() spent = spent + 1 end, "", 1)
      world.w.refresh(world.w, world.event, nil)
      debug.sethook()
      world.instructions = world.instructions + spent
      if spent > world.worstPass then world.worstPass = spent end
    else
      world.w.refresh(world.w, world.event, nil)
    end
    local after = modelThemeModules()
    if after < before then world.released = world.released + (before - after) end
    if not builtBefore and world.w.built == true and world.w.connectionReady == true and world.w.theme then
      world.builds = world.builds + 1
    end
    if not fblBefore and world.w.state.fblConnected == true then
      world.resolvedAtEdge = _G.rfsuite.session.modelPreferencesResolved
    end
    local kb = collectgarbage("count")
    if kb > world.peakKb then world.peakKb = kb end
    if trace and (after ~= before or #world.reloads ~= reloadsBefore) then
      local st = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
      print(string.format("  [%s %4d] fbl=%s settled=%s mcu=%s modules %d->%d theme=%s mode=%s",
        label or "", world.pass, tostring(world.w.state.fblConnected), tostring(st.uidReadSettled),
        tostring(_G.rfsuite.session.mcu_id), before, after, tostring(world.w.themePath),
        tostring(world.w.flightMode)))
    end
  end
end

local function connectAndSettle(world)
  passes(world, 400, "settle")
  expect(_G.rfsuite.session.mcu_id == world.mcuId, "control: the board identified itself",
    tostring(_G.rfsuite.session.mcu_id))
  expect(world.w.themePath == "system/urban", "control: the model's theme is on screen",
    tostring(world.w.themePath))
  expect(modelThemeModules() > 0, "control: the model's theme modules are loaded")
  world.loadedBeforeDrop = {}
  for path in pairs(_G.rfsuite.modules or {}) do
    if string.find(path, MODEL_THEME, 1, true) then world.loadedBeforeDrop[path] = true end
  end
end

-- A flight: arm, spool up under the governor, land and disarm.
local function fly(world)
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
  passes(world, 20, "armed")
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 4, 40, 1800
  passes(world, 40, "flight")
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"] = 0, 0, 0, 0
  passes(world, 40, "landed")
  expect(world.w.state.hadInflightFlight == true, "control: the flight was seen",
    tostring(world.w.state.hadInflightFlight))
end

-- A setting saved while the link is down: the store is written and its file stat moves.
local function saveWhileDown(world)
  world.modelPrefs.dashboard.cfg_system_urban_scheme = "dark"
  assert(world.MP.saveByMcuId(world.mcuId, world.modelPrefs), "model store write while down")
  Stubs.prefsStat = { size = (Stubs.prefsStat.size or 1) + 1 }
end

local function reconnectWindow(world, uidPasses)
  world.released, world.cardLoads, world.reloads, world.builds = 0, 0, {}, 0
  -- The model's theme modules the module cache held before the link went down: a read of one of
  -- these from the card after the reconnect is the cost the release causes.
  world.cached, world.cachedReloads = {}, 0
  for path in pairs(world.loadedBeforeDrop or {}) do world.cached[path] = true end
  collectgarbage("collect")
  world.peakKb = collectgarbage("count")
  world.baseKb = world.peakKb
  world.counting, world.instructions, world.worstPass = true, 0, 0
  world.holdUid = true
  world.linkUp = true
  passes(world, uidPasses, "held")
  local window = { released = world.released, reloads = #world.reloads, cardLoads = world.cardLoads }
  if trace then print(string.format("  window: %d released, %d resolves", world.released, #world.reloads)) end
  for _, r in ipairs(world.reloads) do
    if r.theme ~= "system/urban" then window.foreign = (window.foreign or 0) + 1 end
  end
  return window
end

local function cost(world, tag)
  print(string.format("COUNT %s released=%d cachedReReads=%d cardReads=%d resolves=%d builds=%d "
    .. "instructions=%d worstPass=%d peakKbAboveStart=%.0f", tag, world.released, world.cachedReloads,
    world.cardLoads, #world.reloads, world.builds, world.instructions, world.worstPass, world.peakKb - world.baseKb))
  world.counting = false
end

-- 0. The issue's sequence: a flight, the pack unplugged, a setting saved while down, and the pack
-- plugged back in with the board's UID answer slow to come.
do
  if trace then print("scenario: after a flight, slow reconnect, reload pending") end
  local world = newWorld()
  connectAndSettle(world)
  fly(world)
  world.linkUp = false
  passes(world, 30, "offline")
  expect(world.w.themePath == "system/urban", "control: the model's theme stands while offline after the flight",
    tostring(world.w.themePath))
  expect(modelThemeModules() > 0, "control: the model's theme modules stay loaded while offline")
  saveWhileDown(world)
  passes(world, 30, "offline")
  local held = reconnectWindow(world, 30)
  expect(world.w.state.fblConnected == true, "control: the link is back while the UID is held")
  expect(#world.heldUid > 0, "control: the UID request was held", #world.heldUid .. " held")
  -- The session's resolved flag is the previous link's on the edge pass (the connect chain's uid
  -- task clears it only when it runs on this link), so it must not be what opens the gate.
  expect(world.resolvedAtEdge == true, "control: the previous link's resolved flag stands on the edge pass",
    tostring(world.resolvedAtEdge))
  expect(held.released == 0, "after a flight: the model's theme is not released before the UID",
    held.released .. " module(s) released")
  expect((held.foreign or 0) == 0, "after a flight: no other theme is resolved before the UID",
    tostring(held.foreign or 0) .. " foreign resolve(s)")
  expect(held.reloads == 0, "after a flight: no theme is resolved before the UID", held.reloads .. " resolve(s)")
  world.releaseUid()
  passes(world, 60, "uid")
  expect(world.w.themePath == "system/urban", "after a flight: the model's theme is back after the UID",
    tostring(world.w.themePath))
  expect(world.cachedReloads == 0, "after a flight: the model's cached theme modules are not read from the card again",
    world.cachedReloads .. " re-read(s)")
  expect(world.w.state.themeConfig and world.w.state.themeConfig.scheme == "dark",
    "after a flight: the setting saved while down is applied",
    tostring(world.w.state.themeConfig and world.w.state.themeConfig.scheme))
  expect(world.w._themeReloadPending == nil and world.w._reloadPending == nil,
    "after a flight: no reload is left stranded after the UID")
  expect(world.builds > 0, "control: the dashboard was built after the UID", world.builds .. " build(s)")
  -- The preferences reload left pending by the save runs once, after the UID, with both halves:
  -- run in the window it would adopt the stamp without the model's half, and the model's file
  -- appearing would signal it again.
  expect(#world.reloads == 1, "after a flight: the theme is resolved once after the UID",
    #world.reloads .. " resolve(s)")
  cost(world, "after-flight")
end

-- 1 and 2. A reconnect on the ground, with and without a setting saved while the link was down.
-- This check covers the window between the link coming back and the UID; the disconnect itself is
-- scenario 5's. The stub answers one stat for every file, so the save here moves the radio's file,
-- the model's file and the reload request together.
for _, pending in ipairs({ true, false }) do
  local tag = pending and "ground+pending" or "ground"
  if trace then print("scenario: " .. tag) end
  local world = newWorld()
  connectAndSettle(world)
  world.linkUp = false
  passes(world, 30, "down")
  if pending then saveWhileDown(world) end
  passes(world, 30, "down")
  local held = reconnectWindow(world, 30)
  expect(#world.heldUid > 0, "control: the UID request was held (" .. tag .. ")")
  expect(held.reloads == 0, tag .. ": no theme is resolved before the UID", held.reloads .. " resolve(s)")
  world.releaseUid()
  passes(world, 60, "uid")
  expect(#world.reloads > held.reloads, "control: the theme is resolved after the UID (" .. tag .. ")",
    (#world.reloads - held.reloads) .. " resolve(s)")
  expect(world.w.themePath == "system/urban", tag .. ": the model's theme is back after the UID",
    tostring(world.w.themePath))
  cost(world, tag)
end

-- A rolling menu that is up keeps its place across the reconnect, and everything else on the session
-- goes with the old connection, as it does with no rolling menu.
do
  if trace then print("scenario: a rolling menu across the reconnect") end
  local world = newWorld()
  connectAndSettle(world)
  local roll = { view = "menu", levels = { { rows = {}, index = 1 } }, base = 1, focus = 1, position = 0, epoch = 0 }
  world.event = 0
  world.w.preferences.general.menu_style = "rotary"
  world.w._viewStack = { rolls = { menu = roll }, { id = "menu" }, { id = "battery_pick", auto = true }, status = { battery_pick = "busy" } }
  world.linkUp = false
  passes(world, 30, "down")
  expect(world.w._viewStack.rolls.menu == roll, "the place stays while the link is down")
  reconnectWindow(world, 30)
  world.releaseUid()
  passes(world, 60, "uid")
  local session = world.w._viewStack
  expect(session ~= nil and session.rolls ~= nil and session.rolls.menu == roll, "the rolling menu keeps its place across the reconnect")
  expect(session ~= nil and session[1] ~= nil and session[1].id == "menu" and session[2] == nil, "the prompt over it goes with the old connection")
  expect(session ~= nil and session.status == nil, "and so does how a write went")

  local plain = newWorld()
  connectAndSettle(plain)
  plain.event = 0
  plain.w._viewStack = { { id = "confirm" } }
  plain.linkUp = false
  passes(plain, 30, "down")
  reconnectWindow(plain, 30)
  plain.releaseUid()
  passes(plain, 60, "uid")
  expect(plain.w._viewStack == nil or plain.w._viewStack[1] == nil, "control: with no rolling menu the session is emptied")
end

-- 3. An empty UID answer settles the read without a UID: the radio's theme is let in.
do
  if trace then print("scenario: UID settles without a UID") end
  local world = newWorld()
  connectAndSettle(world)
  fly(world)
  world.linkUp = false
  passes(world, 60, "offline")
  world.emptyUid = true
  world.linkUp = true
  passes(world, 60, "empty")
  local st = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  expect(st.uidReadSettled == true and _G.rfsuite.session.mcu_id == nil,
    "control: the UID read settled without a UID", "settled=" .. tostring(st.uidReadSettled)
    .. " mcu=" .. tostring(_G.rfsuite.session.mcu_id))
  expect(world.w.themePath == "system/default", "settled without a UID: the radio's theme is resolved",
    tostring(world.w.themePath))
  -- A real change of theme still releases the one it replaces (the release itself is unchanged).
  expect(modelThemeModules() == 0, "settled without a UID: the model's theme modules are released",
    modelThemeModules() .. " still loaded")
end

-- 4. A UID read that times out: given up after its retries, the read is settled without a UID and
-- re-armed with a backoff. The radio's theme is let in then, without waiting for a retry to
-- succeed; a later answer still brings the model's theme back.
do
  if trace then print("scenario: UID read times out") end
  local world = newWorld()
  connectAndSettle(world)
  fly(world)
  world.linkUp = false
  passes(world, 60, "offline")
  world.holdUid = true
  world.linkUp = true
  local st = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  local settledAt = nil
  for _ = 1, 300 do
    passes(world, 1, "timeout")
    if st.uidReadSettled == true then settledAt = world.pass; break end
  end
  expect(settledAt ~= nil and _G.rfsuite.session.mcu_id == nil, "control: the UID read gave up without a UID",
    "settledAt=" .. tostring(settledAt))
  expect(st.pendingUidRead == true, "control: the UID read is re-armed after giving up")
  passes(world, 10, "timeout")
  expect(world.w.themePath == "system/default", "timed out: the radio's theme is resolved without a retry",
    tostring(world.w.themePath))
  expect(modelThemeModules() == 0, "timed out: the model's theme modules are released",
    modelThemeModules() .. " still loaded")
  world.heldUid = {}
  world.holdUid = false
  passes(world, 400, "retry")
  expect(_G.rfsuite.session.mcu_id == world.mcuId, "control: a later retry identified the board",
    tostring(_G.rfsuite.session.mcu_id))
  expect(world.w.themePath == "system/urban", "timed out: a later answer brings the model's theme back",
    tostring(world.w.themePath))
end

-- A radio setting saved: only the radio's preferences file moves, with its time.
-- Without a running clock (`second` nil) the time stays and only the size moves, so the stamp
-- cannot say which file changed and the reload reads both.
local function saveRadioSetting(world, second, size)
  world.stats[world.globalPath] = { size = size or 2, time = { year = 2026, mon = 11, day = 1, hour = 12,
    min = 0, sec = second or 0 } }
end

-- 5. The link lost on the ground, and back. Losing the link is not a preferences change: no reload
-- runs while it is down, the model's theme is not released at the disconnect, and at the
-- reconnect it comes back from the module cache. A radio setting saved while the link is down is
-- still picked up, and still leaves the model's theme alone -- also on a radio whose clock does not
-- run, where the reload cannot tell which file moved and reads both.
for _, case in ipairs({ "none", "clock", "noclock" }) do
  local radioSave = case ~= "none"
  local tag = ({ none = "ground link loss", clock = "ground link loss, radio setting saved",
    noclock = "ground link loss, radio setting saved without a clock" })[case]
  if trace then print("scenario: " .. tag) end
  local world = newWorld()
  saveRadioSetting(world, 0)
  connectAndSettle(world)
  expect((world.statCalls[world.globalPath] or 0) > 0, "control: the radio's preferences file is watched ("
    .. tag .. ")", world.globalPath)
  world.released, world.prefReloads = 0, 0
  world.linkUp = false
  passes(world, 30, "down")
  if case == "clock" then saveRadioSetting(world, 30) end
  if case == "noclock" then saveRadioSetting(world, nil, 3) end
  passes(world, 30, "down")
  expect(world.w.state.fblConnected ~= true and _G.rfsuite.session.mcu_id == nil,
    "control: the link is down and the board's id gone (" .. tag .. ")")
  local downReloads, downReleased = world.prefReloads, world.released
  expect(downReleased == 0, tag .. ": the model's theme is not released at the disconnect",
    downReleased .. " module(s) released")
  expect(world.w.themePath == "system/urban", tag .. ": the model's theme stands while the link is down",
    tostring(world.w.themePath))
  if radioSave then
    expect(downReloads == 1, tag .. ": the radio setting saved while down is reloaded, once",
      downReloads .. " reload(s)")
  else
    expect(downReloads == 0, tag .. ": losing the link runs no preferences reload", downReloads .. " reload(s)")
  end
  world.prefReloads = 0
  reconnectWindow(world, 30)
  world.releaseUid()
  passes(world, 60, "uid")
  expect(world.w.themePath == "system/urban", tag .. ": the model's theme is back after the UID",
    tostring(world.w.themePath))
  expect(world.cachedReloads == 0, tag .. ": the model's cached theme modules are not read from the card again",
    world.cachedReloads .. " re-read(s)")
  expect(world.prefReloads == 0, tag .. ": the reconnect runs no preferences reload", world.prefReloads .. " reload(s)")
  cost(world, ({ none = "ground-loss", clock = "ground-loss+radio-save", noclock = "ground-loss+radio-save-noclock" })[case])
end

-- 6. A change found while its reload is deferred is found once. After a flight the reload waits
-- for the link (the post-flight screen stays); the radio's preferences file is statted once for the
-- change and not again until the reload has run, which it does once, on the reconnect.
do
  if trace then print("scenario: deferred reload, detected once") end
  local world = newWorld()
  saveRadioSetting(world, 0)
  connectAndSettle(world)
  fly(world)
  world.linkUp = false
  passes(world, 30, "offline")
  world.prefReloads = 0
  saveRadioSetting(world, 30)
  passes(world, 15, "offline")
  expect(world.w._reloadPending == true, "control: the change was found and its reload deferred",
    tostring(world.w._reloadPending))
  local statsBefore = world.statCalls[world.globalPath] or 0
  passes(world, 60, "offline")
  local again = (world.statCalls[world.globalPath] or 0) - statsBefore
  expect(again == 0, "deferred: the pending change is not looked for again while it waits",
    again .. " stat(s) of the preferences file in 6 s")
  expect(world.prefReloads == 0, "control: the reload waited while the link was down", world.prefReloads .. " reload(s)")
  world.linkUp = true
  passes(world, 60, "back")
  expect(world.prefReloads == 1, "deferred: the reload runs once after the link is back",
    world.prefReloads .. " reload(s)")
  expect(world.w._reloadPending == nil, "deferred: nothing is left pending after the reload",
    tostring(world.w._reloadPending))
  expect(world.w.themePath == "system/urban", "deferred: the model's theme is on screen after the reload",
    tostring(world.w.themePath))
end

-- 7. Armed before the UID read has an answer. Arming pauses MSP and takes the read off the queue;
-- it is owed again, but not sent while the board is armed, so it cannot settle before the disarm.
-- No theme is resolved for as long as that lasts -- well past the splash's 25 s soft timeout -- and
-- no dashboard scene is built: the splash stays. After the disarm the read is sent again and
-- settles: with the board's UID the model's theme is built, with an empty answer the radio's.
for _, answer in ipairs({ "uid", "empty" }) do
  local tag = answer == "uid" and "armed before the UID" or "armed before the UID, settled without a UID"
  if trace then print("scenario: " .. tag) end
  local world = newWorld()
  connectAndSettle(world)
  world.linkUp = false
  passes(world, 30, "down")
  world.holdUid = true
  world.linkUp = true
  for _ = 1, 60 do
    passes(world, 1, "held")
    if #world.heldUid > 0 and world.w.state.fblConnected == true then break end
  end
  expect(#world.heldUid > 0 and world.w.state.fblConnected == true,
    "control: the link is back and the UID request is out (" .. tag .. ")")
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
  local resolvesBefore, treesBefore = #world.reloads, #world.trees
  local armedAt = _G.getTime() / 100
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  -- Armed for 40 s: the read stays owed and unsent the whole time.
  local unsettledThroughout = true
  for _ = 1, 4000 do
    passes(world, 1, "armed")
    local st = Msp.getState()
    if not (st.lastArmed == true and st.uidReadSettled == false and st.pendingUidRead == true) then
      unsettledThroughout = false
    end
    if _G.getTime() / 100 - armedAt >= 40 then break end
  end
  local armedFor = _G.getTime() / 100 - armedAt
  expect(armedFor >= 40 and unsettledThroughout and _G.rfsuite.session.mcu_id == nil,
    "control: armed for 40 s with MSP paused, the UID read owed and unsettled, and no board id (" .. tag .. ")",
    string.format("%.1f s, unsettled throughout %s", armedFor, tostring(unsettledThroughout)))
  expect(#world.reloads == resolvesBefore and world.w.theme == nil,
    tag .. ": no theme is resolved while the read is unsettled, past the splash's soft timeout",
    (#world.reloads - resolvesBefore) .. " resolve(s), theme " .. tostring(world.w.themePath))
  local scenes = 0
  for i = treesBefore + 1, #world.trees do
    if world.trees[i].kind == "scene" then scenes = scenes + 1 end
  end
  local onScreen = world.trees[#world.trees]
  expect(scenes == 0 and onScreen ~= nil and onScreen.kind == "splash",
    tag .. ": no dashboard scene is built and the splash is what LVGL holds",
    scenes .. " scene build(s), on screen " .. tostring(onScreen and onScreen.kind))
  -- The splash is still the splash when the dashboard is opened full screen past the timeout: it
  -- is built again for the full screen, with its control, not left standing at the zone's size.
  local treesBeforeFs = #world.trees
  world.event = 0
  passes(world, 10, "armed fullscreen")
  world.event = nil
  local fsSplash, fsScenes = false, 0
  for i = treesBeforeFs + 1, #world.trees do
    if world.trees[i].kind == "splash" and world.trees[i].fullscreen then fsSplash = true end
    if world.trees[i].kind == "scene" then fsScenes = fsScenes + 1 end
  end
  expect(fsSplash and fsScenes == 0 and world.w.theme == nil,
    tag .. ": opened full screen past the timeout, the full-screen splash is built",
    "full-screen splash " .. tostring(fsSplash) .. ", " .. fsScenes .. " scene build(s)")
  local treesAfterFs = #world.trees
  passes(world, 10, "armed")
  local back = #world.trees > treesAfterFs and world.trees[#world.trees] or nil
  expect(back ~= nil and back.kind == "splash" and not back.fullscreen,
    tag .. ": back from full screen, the zone's splash is built again",
    back and (tostring(back.kind) .. ", full screen " .. tostring(back.fullscreen)) or "nothing built")
  -- The request the queue dropped is never answered; the read goes out again after the disarm.
  world.heldUid = {}
  world.holdUid = false
  if answer == "empty" then world.emptyUid = true end
  local treesAtDisarm = #world.trees
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 0, 0
  passes(world, 200, "disarmed")
  local st = Msp.getState()
  local expected = answer == "uid" and "system/urban" or "system/default"
  if answer == "uid" then
    expect(st.uidReadSettled == true and _G.rfsuite.session.mcu_id == world.mcuId,
      "control: the read settled after the disarm and the board identified itself",
      tostring(_G.rfsuite.session.mcu_id))
  else
    expect(st.uidReadSettled == true and _G.rfsuite.session.mcu_id == nil,
      "control: the read settled after the disarm without a UID", tostring(_G.rfsuite.session.mcu_id))
  end
  local scene = nil
  for i = treesAtDisarm + 1, #world.trees do
    if world.trees[i].kind == "scene" then scene = world.trees[i] end
  end
  expect(world.w.theme ~= nil and world.w.themePath == expected and scene ~= nil and scene.theme == expected,
    tag .. ": after the disarm the read settles and the " .. (answer == "uid" and "model's" or "radio's")
    .. " theme is built", tostring(world.w.themePath) .. ", scene " .. tostring(scene and scene.theme))
end

-- 8. A board whose API version is refused, plugged in after a link loss on the ground. It never
-- connects, so its connect edge never comes and the model's preferences stay in hand behind the
-- refusal screen -- nothing released, as while the link is down. A board that is accepted afterwards
-- is a connect edge like any other: it resolves its own theme, here the same model's, from the cache.
do
  if trace then print("scenario: refused board after a ground link loss") end
  local world = newWorld()
  connectAndSettle(world)
  world.released = 0
  world.linkUp = false
  passes(world, 30, "down")
  local accepted = FC.replies[1]
  FC.replies[1] = { 0, 1, 0 }
  world.linkUp = true
  passes(world, 60, "refused")
  local st = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  expect(st.unsupportedApi == true and world.w.state.fblConnected ~= true,
    "control: the board's API version is refused and it does not connect",
    "unsupported=" .. tostring(st.unsupportedApi) .. " fbl=" .. tostring(world.w.state.fblConnected))
  expect(world.released == 0, "refused board: the model's theme is held behind the refusal screen, not released",
    world.released .. " module(s) released")
  FC.replies[1] = accepted
  world.linkUp = false
  passes(world, 30, "down")
  world.cached, world.cachedReloads = {}, 0
  for path in pairs(world.loadedBeforeDrop or {}) do world.cached[path] = true end
  world.linkUp = true
  passes(world, 200, "accepted")
  expect(world.w.state.fblConnected == true and _G.rfsuite.session.mcu_id == world.mcuId,
    "control: the accepted board connected and identified itself")
  expect(world.w.themePath == "system/urban", "refused board: the accepted board's model theme is on screen",
    tostring(world.w.themePath))
  expect(world.cachedReloads == 0, "refused board: the model's theme is not read from the card again",
    world.cachedReloads .. " re-read(s)")
end

-- 9. A dashboard built while the link is up and its UID read has no answer. EdgeTX builds every
-- widget again when it loads the screens' layout again (a model selected, the screens edited); the
-- widgets share one Lua state, so the new instance -- a fresh copy of the runtime, as the widget's
-- create loads it -- meets the same MSP runtime mid-read. It resolves nothing before the UID
-- arrives, draws the splash meanwhile, and then the model's theme from the module cache. Where the
-- board turns out to carry another theme, the one the replaced widget held is released once no
-- widget uses it, as the constructor's own load would have led to.
for _, returned in ipairs({ "system/urban", "system/grid" }) do
  local tag = returned == "system/urban" and "built during an unsettled connection"
    or "built during an unsettled connection, another theme"
  if trace then print("scenario: " .. tag) end
  local world = newWorld()
  connectAndSettle(world)
  world.linkUp = false
  passes(world, 30, "down")
  world.holdUid = true
  world.linkUp = true
  for _ = 1, 60 do
    passes(world, 1, "held")
    if #world.heldUid > 0 and world.w.state.fblConnected == true then break end
  end
  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local st = Msp.getState()
  expect(#world.heldUid > 0 and Msp.isFblConnected() == true and st.uidReadSettled == false,
    "control: the link is up and its UID read has no answer when the dashboard is built again (" .. tag .. ")")
  -- The old instance goes, as the firmware deletes it, and a new one is built from a fresh copy.
  _G.rfsuite.dashboardWidgets[world.w] = nil
  world.reloads, world.cachedReloads = {}, 0
  world.cached = {}
  for path in pairs(world.loadedBeforeDrop or {}) do world.cached[path] = true end
  local RuntimeB = assert(loadfile(runtimePath))()
  local loads = 0
  local loadTheme, li = upvalue(RuntimeB.new, "loadThemeModuleForState")
  debug.setupvalue(RuntimeB.new, li, function(...)
    loads = loads + 1
    return loadTheme(...)
  end)
  local b = RuntimeB.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  expect(loads == 0 and b.theme == nil, tag .. ": the constructor resolves no theme",
    loads .. " theme load(s), theme " .. tostring(b.theme ~= nil) .. ", " .. tostring(b.themePath))
  instrument(world, b)
  local treesBefore = #world.trees
  passes(world, 30, "held")
  expect(#world.reloads == 0 and b.theme == nil, tag .. ": no theme is resolved before the UID",
    #world.reloads .. " resolve(s)")
  -- The waiting screen: the standby, or the splash where the standby is left out.
  local splash = false
  for i = treesBefore + 1, #world.trees do
    if world.trees[i].kind == "splash" or world.trees[i].kind == "standby" then splash = true end
  end
  expect(splash and b.connectionReady ~= true, tag .. ": the waiting screen is drawn while it waits")
  if returned ~= "system/urban" then
    world.modelPrefs.dashboard.model_theme_preflight = returned
    assert(world.MP.saveByMcuId(world.mcuId, world.modelPrefs), "model store write while held")
  end
  world.releaseUid()
  passes(world, 60, "uid")
  expect(_G.rfsuite.session.mcu_id == world.mcuId, "control: the board identified itself (" .. tag .. ")",
    tostring(_G.rfsuite.session.mcu_id))
  expect(b.themePath == returned and b.theme ~= nil, tag .. ": the model's theme after the UID",
    tostring(b.themePath))
  local foreign = 0
  for _, r in ipairs(world.reloads) do
    if r.theme ~= returned then foreign = foreign + 1 end
  end
  expect(foreign == 0, tag .. ": no other theme is resolved on the way",
    foreign .. " foreign resolve(s)")
  if returned == "system/urban" then
    expect(world.cachedReloads == 0,
      tag .. ": the model's cached theme modules are not read from the card again",
      world.cachedReloads .. " re-read(s)")
  else
    expect(modelThemeModules() == 0, tag .. ": the theme the replaced widget held is released",
      modelThemeModules() .. " module(s) of it still loaded")
  end
end

-- 10. A change found while its reload waits reads only the file that moved. A setting saved from
-- the settings screen while the helicopter is armed touches the model's file alone; its reload
-- waits for the disarm and then reads that file, not the radio's as well. A change in the radio's
-- file while it waits is read too: both files then differ from the stamp last adopted. And a radio
-- setting whose file keeps its size and time (the same length within one time slot of the card)
-- is signalled by the reload request alone, which names no file: a model setting saved while that
-- reload waits does not narrow it to the model's file -- both are read; nor, the other way round,
-- does a model setting found first hide such a radio setting saved while its reload waits. Every
-- save moves the reload request, as every preferences writer bumps it.
for _, case in ipairs({ "model", "both", "seq", "seqafter" }) do
  local tag = ({ model = "deferred model-only change", both = "deferred change in both files",
    seq = "deferred change signalled by the reload request alone",
    seqafter = "deferred model change, then one signalled by the reload request alone" })[case]
  if trace then print("scenario: " .. tag) end
  local world = newWorld()
  saveRadioSetting(world, 0)
  connectAndSettle(world)
  local modelPath = _G.rfsuite.session.modelPreferencesFile
  expect(type(modelPath) == "string", "control: the model's preferences file is known (" .. tag .. ")",
    tostring(modelPath))
  local function bumpReloadRequest()
    Stubs.prefsStat = { size = (Stubs.prefsStat.size or 1) + 1 }
  end
  local function saveModelSetting(second)
    world.stats[modelPath] = { size = 2, time = { year = 2026, mon = 11, day = 1, hour = 12, min = 0,
      sec = second } }
    bumpReloadRequest()
  end
  saveModelSetting(0)
  passes(world, 30, "settle")
  -- Every read of either file made by the preferences reload, counted where the reload makes it.
  local loads = { global = 0, model = 0 }
  local loadPreferences, gi = upvalue(world.prefsFn, "loadPreferences")
  debug.setupvalue(world.prefsFn, gi, function(...)
    if world.inPrefs then loads.global = loads.global + 1 end
    return loadPreferences(...)
  end)
  local MP, mi = upvalue(world.prefsFn, "ModelPreferences")
  debug.setupvalue(world.prefsFn, mi, setmetatable({ loadByMcuId = function(...)
    if world.inPrefs then loads.model = loads.model + 1 end
    return MP.loadByMcuId(...)
  end }, { __index = MP }))
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
  passes(world, 20, "armed")
  world.prefReloads = 0
  if case == "seq" then
    -- The radio's file is written with its stamp unchanged; only the reload request moves.
    bumpReloadRequest()
  else
    saveModelSetting(30)
  end
  passes(world, 15, "armed")
  expect(world.w._reloadPending and world.prefReloads == 0,
    "control: the change was found and its reload waits for the disarm (" .. tag .. ")",
    "pending=" .. tostring(world.w._reloadPending) .. ", " .. world.prefReloads .. " reload(s)")
  if case == "both" then saveRadioSetting(world, 45); bumpReloadRequest() end
  if case == "seq" then saveModelSetting(30) end
  if case == "seqafter" then bumpReloadRequest() end
  passes(world, 15, "armed")
  loads.global, loads.model = 0, 0
  Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 0, 0
  passes(world, 60, "disarmed")
  expect(world.prefReloads == 1, tag .. ": the reload runs once after the disarm", world.prefReloads .. " reload(s)")
  if case == "seq" or case == "seqafter" then
    -- And the request's new size is adopted with it: no second reload for the same signal.
    passes(world, 30, "disarmed")
    expect(world.prefReloads == 1, tag .. ": the reload request's change is taken once",
      world.prefReloads .. " reload(s)")
  end
  if case == "model" then
    expect(loads.model == 1 and loads.global == 0, tag .. ": only the model's file is read",
      "model " .. loads.model .. ", radio " .. loads.global)
  else
    expect(loads.model == 1 and loads.global == 1, tag .. ": both files are read",
      "model " .. loads.model .. ", radio " .. loads.global)
  end
  local session = _G.rfsuite.session
  expect(world.w._lastPrefsStamp ~= nil
    and world.w._lastPrefsStamp == upvalue(world.prefsFn, "preferencesStamp")(session.modelPreferencesFile, nil),
    tag .. ": the stamp adopted is the files' stamp as they stand", tostring(world.w._lastPrefsStamp))
end

-- 10. A reconnect whose battery reading is a fuel figure alone at first. The board detects the
-- cell count itself (none configured), and on the way back neither the pack voltage nor the cell
-- count sensor has answered yet, so the theme's voltage bounds are its defaults when everything
-- else is ready. "late": the count arrives two seconds later, and the scene is built once, on the
-- pack's bounds, rather than on the defaults and again on the pack's. "never": no count arrives,
-- and the dashboard is still built, on the defaults, within a few seconds.
for _, case in ipairs({ "late", "never" }) do
  if trace then print("scenario: cell count " .. case) end
  local world = newWorld()
  FC.replies[32][3] = 0
  connectAndSettle(world)
  world.linkUp = false
  passes(world, 30, "down")
  Stubs.sensors["Vbat"], Stubs.sensors["Cel#"] = 0, 0
  world.linkUp = true
  local start = #world.trees
  local readyPass
  for _ = 1, 400 do
    passes(world, 1, "back")
    if world.w.readySince ~= nil and not readyPass then readyPass = world.pass end
    if readyPass and world.pass - readyPass >= 20 then break end
  end
  expect(readyPass ~= nil, "control: everything but the cell count is ready (" .. case .. ")")
  expect(world.w.state.batteryCellCount == 0 and world.w.state.themeConfig.v_min == 18.0,
    "control: no cell count and the theme's default bounds at the gate (" .. case .. ")",
    tostring(world.w.state.batteryCellCount) .. ", " .. tostring(world.w.state.themeConfig.v_min))
  -- Two seconds into the wait: the scene is held, the model's announcement is not.
  expect(world.w.connectionReady ~= true and world.w.startupComplete == true,
    case .. ": the scene waits for the count and the announcement does not",
    "connectionReady=" .. tostring(world.w.connectionReady) .. ", startupComplete=" .. tostring(world.w.startupComplete))
  if case == "late" then Stubs.sensors["Vbat"], Stubs.sensors["Cel#"] = 24.6, 6 end
  passes(world, 80, "count " .. case)
  local scenes = {}
  for i = start + 1, #world.trees do
    local tree = world.trees[i]
    if tree.kind ~= "standby" and tree.count > 20 then scenes[#scenes + 1] = tree end
  end
  expect(world.w.connectionReady == true and #scenes >= 1, case .. ": the dashboard is built",
    tostring(world.w.connectionReady) .. ", " .. #scenes .. " scene(s)")
  expect(#scenes == 1, case .. ": the scene is built once", #scenes .. " scene(s)")
  if case == "late" then
    local first = scenes[1] or {}
    -- 6 cells at the board's 3.30 / 4.20 V cell limits (tasks/msp/api/battery_config.lua).
    expect(type(first.vMin) == "number" and math.abs(first.vMin - 19.8) < 0.001
      and type(first.vMax) == "number" and math.abs(first.vMax - 25.2) < 0.001,
      "late: the scene is built on the pack's bounds",
      tostring(first.vMin) .. "/" .. tostring(first.vMax))
  else
    local first = scenes[1] or {}
    expect(first.pass ~= nil and readyPass ~= nil and first.pass - readyPass <= 60,
      "never: the scene does not wait more than a few seconds for a count",
      tostring(first.pass and readyPass and (first.pass - readyPass)) .. " pass(es) after ready")
  end
end

-- 11. A reconnect on a part-charged pack whose cell count is a guess at first. The board detects
-- the count itself and the model carries a cell count sensor, which answered on the first
-- connection; on the way back it has not answered yet, while the pack voltage has: 22.0 V over the
-- 4.20 V cell limit reads as 5 cells for a 6-cell pack. The sensor's 6 then arrives `k` passes
-- after everything else was ready -- before the reconnect hold ends, on the pass it ends, after
-- it -- and the scene is built once, on the pack's bounds, rather than on 5 cells and again on 6.
-- "late": the count comes after the wait's limit, and the dashboard is not held past it.
-- "nosensor": a model with no cell count sensor at all gets its dashboard as soon as before, on
-- the count the voltage gives, because there is nothing to wait for. Its flight controller does not
-- answer the read of its own count (tasks/events/pack_cells_read.lua) either.
-- "board": the same model with that read answered: as soon, and on the pack's bounds. In every other case
-- that read stays unanswered.
-- "full": a full pack (24.6 V reads 6) whose guess matches the sensor's last count is not held,
-- though the sensor answers late.
-- "stale": the pack voltage has not answered either; the guess comes from the voltage the last
-- connection left behind, and the scene still waits for the sensor and is built once.
local function sceneTrees(world, start)
  local scenes = {}
  for i = start + 1, #world.trees do
    local tree = world.trees[i]
    if tree.kind ~= "standby" and tree.count > 20 then scenes[#scenes + 1] = tree end
  end
  return scenes
end

local function guessReconnect(case, k)
  local label = case .. (k and (" k=" .. k) or "")
  if trace then print("scenario: guessed cell count " .. label) end
  local world = newWorld()
  FC.replies[32][3] = 0
  if case ~= "board" then FC.replies[BATTERY_STATE_COMMAND] = {} end
  local noSensor = case == "nosensor" or case == "board"
  local volts = (case == "full") and 24.6 or 22.0
  Stubs.sensors["Vbat"] = volts
  if noSensor then Stubs.sensors["Cel#"] = nil end
  connectAndSettle(world)
  world.linkUp = false
  passes(world, 30, "down")
  if not noSensor then Stubs.sensors["Cel#"] = 0 end
  if case == "stale" then Stubs.sensors["Vbat"] = nil end
  world.linkUp = true
  local start = #world.trees
  local readyPass, sensorSet
  for _ = 1, 400 do
    if readyPass and k and not sensorSet and world.pass - readyPass >= k then
      Stubs.sensors["Cel#"], sensorSet = 6, true
      Stubs.sensors["Vbat"] = volts
    end
    passes(world, 1, "back")
    if world.w.readySince ~= nil and not readyPass then
      readyPass = world.pass
      local cfg = world.w.state.themeConfig or {}
      if case == "stale" then
        expect(world.w.state.batteryCellCount == 0 and cfg.v_min == 16.5,
          "control: no count read and the bounds on the left-behind voltage's guess (" .. label .. ")",
          tostring(world.w.state.batteryCellCount) .. ", " .. tostring(cfg.v_min))
      else
        local guess = (case == "full") and 6 or 5
        expect(world.w.state.batteryCellCount == guess,
          "control: the count in use when everything else is ready is the voltage's guess (" .. label .. ")",
          tostring(world.w.state.batteryCellCount))
      end
    end
    if readyPass and world.pass - readyPass >= (k or 0) + 80 then break end
  end
  expect(readyPass ~= nil, "control: the reconnect got ready (" .. label .. ")")
  local scenes = sceneTrees(world, start)
  local first = scenes[1] or {}
  expect(world.w.connectionReady == true and #scenes >= 1, label .. ": the dashboard is built",
    tostring(world.w.connectionReady) .. ", " .. #scenes .. " scene(s)")
  if case == "guess" or case == "stale" then
    expect(#scenes == 1, label .. ": the scene is built once", #scenes .. " scene(s)")
    expect(type(first.vMin) == "number" and math.abs(first.vMin - 19.8) < 0.001
      and type(first.vMax) == "number" and math.abs(first.vMax - 25.2) < 0.001,
      label .. ": the scene is built on the pack's bounds",
      tostring(first.vMin) .. "/" .. tostring(first.vMax))
  elseif case == "late" then
    expect(first.pass ~= nil and first.pass - readyPass <= 60,
      label .. ": the scene does not wait past the limit for the sensor",
      tostring(first.pass and (first.pass - readyPass)) .. " pass(es) after ready")
  else
    expect(#scenes == 1, label .. ": the scene is built once", #scenes .. " scene(s)")
    -- The reconnect hold is one second, ten passes; nothing is added to it.
    expect(first.pass ~= nil and first.pass - readyPass <= 14,
      label .. ": the scene does not wait for a count it already has",
      tostring(first.pass and (first.pass - readyPass)) .. " pass(es) after ready")
    local wantMin = (case == "full" or case == "board") and 19.8 or 16.5
    expect(type(first.vMin) == "number" and math.abs(first.vMin - wantMin) < 0.001,
      label .. ": the scene is built on the guessed count's bounds", tostring(first.vMin))
  end
  return world
end

-- "gone": the sensor answered on the first connection and never again (another flight controller
-- on the model, or the sensor taken off its telemetry list). The first reconnect on a guess that
-- differs waits out the limit once and forgets the sensor's count; the next reconnect is not held.
-- "gone stale": the same, while the pack voltage has not answered either, so the guess comes from
-- the voltage the last connection left behind and no count is in use; the count is forgotten all
-- the same.
-- The flight controller does not answer the read of its own count here; where it does (`answered`),
-- the first reconnect does not wait the limit out.
local function sensorGone(stale, answered)
  local label = stale and "gone stale" or "gone"
  if trace then print("scenario: guessed cell count " .. label) end
  local world = newWorld()
  FC.replies[32][3] = 0
  if not answered then FC.replies[BATTERY_STATE_COMMAND] = {} end
  Stubs.sensors["Vbat"] = 22.0
  connectAndSettle(world)
  expect(world.w.state.cellSensorCount == 6, label .. ": control: the sensor's count is kept from the first connection",
    tostring(world.w.state.cellSensorCount))
  Stubs.sensors["Cel#"] = 0
  if stale then Stubs.sensors["Vbat"] = nil end
  local function reconnect()
    world.linkUp = false
    passes(world, 30, "down")
    world.linkUp = true
    local start, readyPass = #world.trees, nil
    for _ = 1, 400 do
      passes(world, 1, "back")
      if world.w.readySince ~= nil and not readyPass then readyPass = world.pass end
      if readyPass and world.pass - readyPass >= 80 then break end
    end
    local first = sceneTrees(world, start)[1] or {}
    return first.pass and readyPass and (first.pass - readyPass) or nil
  end
  local wait1 = reconnect()
  if answered then
    expect(wait1 ~= nil and wait1 <= 14 and world.w.state.batteryCellCount == 6,
      "gone, count read: the reconnect does not wait for the sensor", tostring(wait1) .. " pass(es) after ready")
    return
  end
  if stale then
    expect(world.w.state.batteryCellCount == 0 and world.w.state.batteryCellSource == nil,
      label .. ": control: no count is in use, the guess is the left-behind voltage's",
      tostring(world.w.state.batteryCellCount) .. ", " .. tostring(world.w.state.batteryCellSource))
  end
  expect(wait1 ~= nil and wait1 > 14 and wait1 <= 60,
    label .. ": the first reconnect waits for the sensor, not past the limit", tostring(wait1) .. " pass(es) after ready")
  expect(world.w.state.cellSensorCount == nil, label .. ": the silent sensor's count is forgotten after the wait",
    tostring(world.w.state.cellSensorCount))
  local wait2 = reconnect()
  expect(wait2 ~= nil and wait2 <= 14, label .. ": the next reconnect is not held for a sensor that stays silent",
    tostring(wait2) .. " pass(es) after ready")
end
sensorGone(false)
sensorGone(true)
sensorGone(false, true)

for _, k in ipairs({ 0, 5, 9, 10, 11, 20, 40 }) do guessReconnect("guess", k) end
guessReconnect("late", 70)
guessReconnect("nosensor", nil)
guessReconnect("board", nil)
guessReconnect("full", 40)
guessReconnect("stale", 20)

-- 11. The first connect after the radio is switched on. The widget takes its first look at the
-- preferences with no board identified, so its stamp has no per-model half; the board's file
-- joins the stamp once the UID is read. The radio's file has not moved and the session already
-- holds what the model's file says (the UID read loaded it), so the new half is taken as the
-- baseline and nothing is read again -- unless the reload request moved in the same look, which
-- names no file: then both are read. Either way the model's theme is the one on screen.
for _, bump in ipairs({ false, true }) do
  local tag = bump and "first connect, reload request moved with the model's file"
    or "first connect after power-on"
  if trace then print("scenario: " .. tag) end
  local world = newWorld()
  local loads = { global = 0, model = 0 }
  local loadPreferences, gi = upvalue(world.prefsFn, "loadPreferences")
  debug.setupvalue(world.prefsFn, gi, function(...)
    if world.inPrefs then loads.global = loads.global + 1 end
    return loadPreferences(...)
  end)
  local MP, mi = upvalue(world.prefsFn, "ModelPreferences")
  debug.setupvalue(world.prefsFn, mi, setmetatable({ loadByMcuId = function(...)
    if world.inPrefs then loads.model = loads.model + 1 end
    return MP.loadByMcuId(...)
  end }, { __index = MP }))
  world.linkUp = false
  passes(world, 30, "down")
  local first = world.w._lastPrefsStamp
  expect(type(first) == "string" and not string.find(first, "|", 1, true),
    "control: the first stamp carries no model half (" .. tag .. ")", tostring(first))
  world.holdUid = true
  world.linkUp = true
  passes(world, 30, "held")
  expect(_G.rfsuite.session.mcu_id == nil, "control: no board is identified while the UID is held (" .. tag .. ")",
    tostring(_G.rfsuite.session.mcu_id))
  loads.global, loads.model, world.prefReloads = 0, 0, 0
  if bump then
    local paths = upvalue(world.prefsFn, "reloadRequestPaths")()
    for i = 1, #paths do world.stats[paths[i]] = { size = 7 } end
  end
  world.releaseUid()
  passes(world, 60, "uid")
  local stamp = world.w._lastPrefsStamp
  expect(type(stamp) == "string" and string.find(stamp, "|", 1, true) ~= nil,
    "control: the model's file joined the stamp (" .. tag .. ")", tostring(stamp))
  if bump then
    expect(world.prefReloads == 1, tag .. ": the preferences are reloaded once", world.prefReloads .. " reload(s)")
    expect(loads.model == 1 and loads.global == 1, tag .. ": both files are read",
      "model " .. loads.model .. ", radio " .. loads.global)
  else
    expect(world.prefReloads == 0 and loads.model == 0 and loads.global == 0,
      tag .. ": nothing is read again", world.prefReloads .. " reload(s), model " .. loads.model
        .. ", radio " .. loads.global)
  end
  expect(world.w.themePath == "system/urban", tag .. ": the model's theme is on screen",
    tostring(world.w.themePath))
end

-- Another model's settings saved from the tool while this board is connected: through the edit
-- target (app/pages/settings/dashboard/edit_target.lua) the dashboard does not reload; a save of
-- the same store through saveByMcuId does, which is the control that the reload is seen at all.
-- And after a flight with the link down: the flown model edited through the edit target leaves
-- the retained post-flight theme as it is, and the next connect shows the edit.
do
  -- A real size and a write clock per file, so a save moves the stamps as on a radio with a
  -- running clock (the stub answers one stat for every file).
  local clock, mtime = 0, {}
  local function realStat(world)
    local rawOpen = io.open
    world.restoreOpen = rawOpen
    io.open = function(path, mode, ...)
      local f, e = rawOpen(path, mode, ...)
      if f and type(mode) == "string" and (string.find(mode, "w", 1, true) or string.find(mode, "a", 1, true)) then
        clock = clock + 1
        mtime[path] = clock
      end
      return f, e
    end
    -- A store is written under a temporary name and renamed: its time goes with it.
    local rawRename = _G.rename
    world.restoreRename = rawRename
    _G.rename = function(from, to)
      local answer = rawRename(from, to)
      if answer == 0 then mtime[to], mtime[from] = mtime[from], nil end
      return answer
    end
    _G.fstat = function(path)
      local f = rawOpen(path, "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      local t = mtime[path] or 0
      return { size = size, time = { year = 2026, mon = 1, day = 1, hour = 0, min = t // 60, sec = t % 60 } }
    end
  end

  local OTHER = "00112233445566778899AABB"
  local tag = "edit target, connected"
  local world = newWorld()
  realStat(world)
  assert(world.MP.saveByMcuId(OTHER, { dashboard = { overrides = true, model_theme_preflight = "system/grid" } }))
  connectAndSettle(world)
  passes(world, 30, "idle")
  local Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  expect(Target.set(OTHER) == true, tag .. ": the other model picked")
  -- As a theme module does it: the table handed out for the model read for, edited, saved.
  local id = Target.current()
  local prefs = Target.tableFor(id)
  prefs.dashboard.cfg_system_grid_scheme = "dark"
  local reloads, resolves = world.prefReloads, #world.reloads
  local saved = Target.save(id)
  passes(world, 60, "after")
  expect(saved == true, tag .. ": the other model saved", tostring(saved))
  local storedOther = world.MP.loadByMcuId(OTHER, true)
  expect(storedOther.dashboard.cfg_system_grid_scheme == "dark", tag .. ": the edit is in the other model's file",
    tostring(storedOther.dashboard.cfg_system_grid_scheme))
  expect(world.prefReloads == reloads and #world.reloads == resolves, tag .. ": the dashboard reloads nothing",
    (world.prefReloads - reloads) .. " reload(s), " .. (#world.reloads - resolves) .. " resolve(s)")
  Target.clear()
  reloads = world.prefReloads
  assert(world.MP.saveByMcuId(OTHER, prefs))
  passes(world, 60, "control")
  expect(world.prefReloads == reloads + 1, tag .. ": control: the same save through saveByMcuId reloads once",
    (world.prefReloads - reloads) .. " reload(s)")
  io.open, _G.rename = world.restoreOpen, world.restoreRename

  tag = "edit target, after a flight"
  world = newWorld()
  realStat(world)
  connectAndSettle(world)
  fly(world)
  world.linkUp = false
  passes(world, 40, "offline")
  -- What the runtime leaves once the link is gone: no board, no store in the session.
  expect(_G.rfsuite.session.mcu_id == nil and _G.rfsuite.session.modelPreferences == nil,
    tag .. ": control: the session holds no board after the drop", tostring(_G.rfsuite.session.mcu_id))
  Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  expect(Target.set(world.mcuId) == true, tag .. ": the flown model picked")
  id = Target.current()
  prefs = Target.tableFor(id)
  prefs.dashboard.model_theme_postflight = "system/grid"
  prefs.dashboard.model_theme_preflight = "system/grid"
  reloads = world.prefReloads
  expect(Target.save(id) == true, tag .. ": the flown model saved")
  local flown = world.MP.loadByMcuId(world.mcuId, true)
  expect(flown.dashboard.model_theme_postflight == "system/grid", tag .. ": the post-flight theme is in its file",
    tostring(flown.dashboard.model_theme_postflight))
  Target.clear()
  passes(world, 60, "offline")
  expect(world.prefReloads == reloads and world.w.themePath == "system/urban",
    tag .. ": the retained post-flight theme stays", (world.prefReloads - reloads) .. " reload(s), "
      .. tostring(world.w.themePath))
  world.linkUp = true
  passes(world, 300, "reconnect")
  expect(world.w.themePath == "system/grid", tag .. ": the next connect shows the edit", tostring(world.w.themePath))
  io.open, _G.rename = world.restoreOpen, world.restoreRename
end

-- The radio switched on beside a helicopter that has power: the dashboard asks for its first theme on its first ticks, and the
-- board can answer in between. While the UID is awaited the telemetry is still read, and the call that reads the model's
-- settings, which the UID brings, does not load a theme as well. The link comes in each of the first calls, at five distances
-- between them, since what the first ticks have noted by then differs. Three ends of the wait: the id, an answer without one,
-- and a model armed before the answer, whose read is not sent before the disarm.
-- And the answer with the id stopped at the instruction limit while it reads the model's settings: it is taken in again.
for _, case in ipairs({ "the id", "no id", "armed", "stopped" }) do
  local starts, reads, together, waited, unloaded, noRead, shared = 0, 0, 0, 0, 0, nil, nil
  for _, ticks in ipairs(case == "the id" and { 1, 2, 3, 5, 6 } or { 1, 6 }) do
    for up = 0, 12 do
      local world = newWorld()
      world.holdUid, world.linkUp = true, up == 0
      world.emptyUid = case == "no id"
      local settingsIn = {}
      local load = world.MP.loadByMcuId
      local stop = case == "stopped"
      world.MP.loadByMcuId = function(...)
        settingsIn[world.pass] = true
        if stop then stop = false; error("CPU limit", 0) end
        return load(...)
      end
      local step = function(n)
        for _ = 1, n do
          for _ = 2, ticks do Stubs.tick() end
          -- A stopped call ends there, as in WIDGETS/rfsuite/main.lua; its rest of 1.2 s is left out.
          local ok, err = pcall(passes, world, 1, "start")
          if not ok and not (case == "stopped" and string.find(tostring(err), "CPU limit", 1, true)) then error(err, 0) end
        end
      end
      step(up)
      world.linkUp = true
      for _ = 1, 60 do step(1); if #world.heldUid > 0 and world.w.state.fblConnected == true then break end end
      if world.w._startLoad ~= nil then unloaded = unloaded + 1 end
      if case == "armed" then Stubs.sensors["ARM"] = 1 end
      -- The UID read is given up after its tries, so what is looked at is the time before that.
      local at, seen, calls = world.w._lastTelemetryReadAt, 0, 0
      while calls < 40 and calls * ticks < 14 do
        step(1); calls = calls + 1
        if world.w._lastTelemetryReadAt ~= at then at, seen = world.w._lastTelemetryReadAt, seen + 1 end
      end
      local st = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
      if st.uidReadSettled == false then
        waited = waited + 1
        if seen == 0 then reads = reads + 1; noRead = noRead or string.format("link in call %d, %d ticks apart: no read in %d calls", up, ticks, calls) end
      end
      if case == "armed" then step(20); Stubs.sensors["ARM"] = 0 end
      -- What was held is answered with the id; without one it is lost, and the next try gets the empty answer.
      if case == "no id" then world.holdUid, world.heldUid = false, {} else world.releaseUid() end
      step(case == "the id" and 60 or 120)
      starts = starts + 1
      for _, r in ipairs(world.reloads) do
        if settingsIn[r.pass] then
          together = together + 1
          shared = shared or string.format("link in call %d, %d ticks apart: theme %s loaded in the call of the settings", up, ticks, tostring(r.theme))
        end
      end
      local ends = case == "no id" and "system/default" or "system/urban"
      expect(world.w.themePath == ends and world.w.theme ~= nil, case .. ": the start ends with its theme", tostring(world.w.themePath))
      expect((next(settingsIn) ~= nil) == (case ~= "no id"), case .. ": control: the model's settings were read, or not")
    end
  end
  expect(waited * 2 > starts, case .. ": control: starts that waited for the UID", waited .. " of " .. starts)
  expect(unloaded > 5, case .. ": control: starts that waited with no theme loaded yet", unloaded .. " of " .. starts)
  expect(reads == 0, case .. ": the telemetry is read while the first theme waits", reads .. " of " .. starts .. " starts without; " .. tostring(noRead))
  expect(together == 0, case .. ": the model's settings and the first theme do not share a call", together .. " of " .. starts .. " starts; " .. tostring(shared))
end

-- Switched on with the model armed, the calls half a second apart and more: the first theme does not share a call with the read.
do
  local shared, loaded = 0, 0
  for _, ticks in ipairs({ 5, 6, 10 }) do
    local world = newWorld()
    Stubs.sensors["ARM"] = 1
    -- Armed, nothing is asked, the version included: so the flight controller is not known and the radio's theme is due.
    FC.replies[1] = nil
    for _ = 1, 40 do
      local reads, loads = world.w._lastTelemetryReadAt, #world.reloads
      for _ = 2, ticks do Stubs.tick() end
      passes(world, 1, "armed start")
      if #world.reloads > loads then
        loaded = loaded + 1
        if loads == 0 and world.w._lastTelemetryReadAt ~= reads then shared = shared + 1 end
      end
    end
    expect(world.w.theme ~= nil and world.w.state.armed == true, "armed start: a theme is there, and the model armed (control)", ticks .. " ticks apart")
    Stubs.sensors["ARM"] = 0
  end
  expect(loaded >= 3, "armed start: control: themes were loaded", tostring(loaded))
  expect(shared == 0, "armed start: the first theme load does not share a call with the telemetry read", shared .. " of 3")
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
if failures > 0 then
  print(string.format("%d of %d theme reconnect checks failed", failures, checks))
  os.exit(1)
end
print(string.format("%d theme reconnect checks, 0 failures", checks))
