-- The world of the battery pick tests: the real widget runtime, lib/battery_pick.lua and lib/model_preferences.lua on the
-- scripted flight controller, with a file stat that answers what the card really holds. A test takes its names from here:
--   local W = assert(loadfile("bin/dashboard/battery_pick_world.lua"))(runtimePath, trace)
-- luacheck: globals io os
local runtimePath, trace = ...
runtimePath = runtimePath or "src/rfsuite/widgets/dashboard/runtime.lua"

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()

local API_DIR = "src/rfsuite/tasks/msp/api"
local UID_COMMAND = 160

local function listLuaFiles(path)
  local windows = string.sub(package.config, 1, 1) == "\\"
  local pipe = assert(io.popen(windows and 'dir /b "' .. string.gsub(path, "/", "\\") .. '"' or "ls -1 " .. path .. " 2>/dev/null"))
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
  elseif trace then
    print("  ok   " .. label .. (detail and (" (" .. detail .. ")") or ""))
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

-- The registry the pick offers: two packs for every model, as in the issue's field log, with the
-- capacities the scripted board publishes for its profiles 1 and 2 (bin/accounting/stubs/fc.lua
-- answers MSP_BATTERY_CONFIG with 1000, 1300, ... mAh at 6S).
local REGISTRY = table.concat({
  "# test registry",
  "id=p1000;name=Pack 1000;cap=1000;cells=6;models=*",
  "id=p1300;name=Pack 1300;cap=1300;cells=6;models=*",
  "",
}, "\n")

local function newWorld(requestSize)
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, listLuaFiles(API_DIR))
  FC.dynamicReply = function(command, payload)
    if command == 176 then FC.replies[175] = { payload[1] } end
    return FC.replies[command]
  end
  Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
    ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0,
    ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end

  local world = { pass = 0, prefReloads = 0, resolves = 0, builds = 0, matched = 0,
    instructions = 0, worstPass = 0, peakKb = 0, counting = false, written = {} }
  _G.getRSSI = function() return 100 end

  -- The card's own file stat: the size the file has, and a modification time that moves with
  -- every write, one second per pass -- a radio whose clock runs. Every write goes through
  -- io.open with a write mode or through os.rename, and both are remapped onto the card by the
  -- stubs, so wrapping them here sees every write a module makes.
  local open, rename = io.open, os.rename
  io.open = function(path, mode)
    if type(path) == "string" and mode and string.find(mode, "[wa+]") then world.written[path] = world.pass end
    return open(path, mode)
  end
  os.rename = function(from, to)
    local ok, err = rename(from, to)
    if ok and type(to) == "string" then world.written[to] = world.pass end
    return ok, err
  end
  _G.fstat = function(path)
    if type(path) ~= "string" then return nil end
    local f = open(path, "rb")
    if not f then return nil end
    local ok, size = pcall(f.seek, f, "end")
    f:close()
    local t = world.written[path] or 0
    return { size = (ok and tonumber(size)) or 0,
      time = { year = 2026, mon = 11, day = 2, hour = 12, min = t // 60, sec = t % 60 } }
  end

  -- The radio's settings with the flight log on, and the registry, written before the widget
  -- starts, as the tool would have left them.
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  local prefs = Preferences.load()
  prefs.flightlog.enabled = true
  -- A pick also moves the board onto the pack's profile: the path that works the profile out.
  prefs.flightlog.set_fc_profile = true
  assert(Preferences.save(prefs), "radio settings write")
  local FlightLog = _G.rfsuite.require("lib/flight_log.lua")
  if type(FlightLog.ensureDir) == "function" then pcall(FlightLog.ensureDir, FlightLog.dataPath()) end
  local f = assert(io.open(FlightLog.registryPath(), "w"), "registry write")
  f:write(REGISTRY)
  f:close()

  local Uid = _G.rfsuite.require("tasks/msp/api/uid.lua")
  world.mcuId = Uid.parse(FC.replies[UID_COMMAND]).mcuId
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  world.MP = MP
  world.modelPrefs = { dashboard = { overrides = true, model_theme_preflight = "system/urban" } }
  assert(MP.saveByMcuId(world.mcuId, world.modelPrefs), "model store write")
  -- The reload request at a given size before the widget starts: 32 is the top of its rotation,
  -- so the next bump writes 1 -- the size a writer that cannot stat the request writes too.
  if requestSize then
    local req = assert(io.open(MP.reloadRequestPath(), "w"), "reload request write")
    req:write(string.rep("x", requestSize))
    req:close()
  end

  -- Every "target profile ... matched" line the pick logs.
  local Log = _G.rfsuite.require("lib/log.lua")
  local emit = Log.emit
  Log.emit = function(tag, msg, ...)
    if trace and tag == "rfsuite.battery_pick" then print("    bp " .. tostring(msg) .. " at pass " .. world.pass) end
    if tag == "rfsuite.battery_pick" and string.find(tostring(msg), "matched on", 1, true) then
      world.matched = world.matched + 1
      if trace then print("    log " .. tostring(msg) .. " at pass " .. world.pass) end
    end
    return emit(tag, msg, ...)
  end

  local Runtime = assert(loadfile(runtimePath))()
  local w = Runtime.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  world.w = w

  -- Preferences reloads that ran, and theme resolves, counted where they happen; the calls go
  -- through.
  local work = upvalue(w.background, "performBackgroundWork")
  local reloadActiveTheme, index = upvalue(work, "reloadActiveTheme")
  debug.setupvalue(work, index, function(self, ...)
    world.resolves = world.resolves + 1
    if trace then print("    resolve " .. tostring(self.themePath) .. " at pass " .. world.pass) end
    return reloadActiveTheme(self, ...)
  end)
  local reloadPreferencesIfNeeded, pIndex = upvalue(work, "reloadPreferencesIfNeeded")
  debug.setupvalue(work, pIndex, function(self, ...)
    local r = reloadPreferencesIfNeeded(self, ...)
    if r == true then
      world.prefReloads = world.prefReloads + 1
      if trace then print("    preferences reload at pass " .. world.pass) end
    end
    return r
  end)

  -- Every tree handed to LVGL.
  local build = _G.lvgl.build
  _G.lvgl.build = function(children, ...)
    world.builds = world.builds + 1
    if trace then
      local job = world.w and world.w._job
      print("    build " .. tostring(job and job.kind) .. " at pass " .. world.pass)
    end
    return build(children, ...)
  end
  return world
end

local function passes(world, n)
  for _ = 1, n do
    world.pass = world.pass + 1
    Stubs.tick()
    if world.counting then
      local spent = 0
      debug.sethook(function() spent = spent + 1 end, "", 1)
      world.w.refresh(world.w, nil, nil)
      debug.sethook()
      world.instructions = world.instructions + spent
      if spent > world.worstPass then world.worstPass = spent end
      local kb = collectgarbage("count")
      if kb > world.peakKb then world.peakKb = kb end
    else
      world.w.refresh(world.w, nil, nil)
    end
  end
end

-- Connect, read the board, and wait until the pick's list is loaded and the prompt is up.
local function connectAndLoad(world)
  passes(world, 400)
  local session = _G.rfsuite.session
  expect(session.mcu_id == world.mcuId, "control: the board identified itself", tostring(session.mcu_id))
  expect(world.w.themePath == "system/urban", "control: the model's theme is on screen", tostring(world.w.themePath))
  local pick = world.w.state.batteryPick
  expect(pick.loaded == true and #pick.candidates == 2, "control: the pick's list is loaded with both packs",
    tostring(pick.loaded) .. ", " .. #pick.candidates .. " pack(s)")
  expect(pick.pending == true, "control: the prompt is up", tostring(pick.pending))
end

local function window(world)
  world.prefReloads, world.resolves, world.builds, world.matched = 0, 0, 0, 0
end

local function storedPack(world)
  local prefs = world.MP.loadByMcuId(world.mcuId, true)
  return prefs and prefs.flightlog and prefs.flightlog.battery
end

-- A save of the model's store made outside this dashboard: the tool's settings page, say. With
-- `blindRequest` the writer's stat of the reload request fails, so it writes the request at 1.
local function foreignSave(world, blindRequest)
  local copy = world.MP.loadByMcuId(world.mcuId, true)
  copy.dashboard.cfg_system_urban_scheme = "dark"
  local stat = _G.fstat
  if blindRequest then
    _G.fstat = function(path)
      if type(path) == "string" and string.find(path, "reload.req", 1, true) then return nil end
      return stat(path)
    end
  end
  local ok = world.MP.saveByMcuId(world.mcuId, copy)
  _G.fstat = stat
  assert(ok, "foreign save")
end

-- A save of the radio's settings made outside this dashboard.
local function foreignRadioSave(world, minSeconds)
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  local prefs = Preferences.load()
  prefs.flightlog.min_seconds = minSeconds
  assert(Preferences.save(prefs), "foreign radio settings save")
end

return {
  UID_COMMAND = UID_COMMAND, Stubs = Stubs, FC = FC, expect = expect, newWorld = newWorld, passes = passes, connectAndLoad = connectAndLoad,
  window = window, storedPack = storedPack, foreignSave = foreignSave, foreignRadioSave = foreignRadioSave,
  counts = function() return checks, failures end,
}
