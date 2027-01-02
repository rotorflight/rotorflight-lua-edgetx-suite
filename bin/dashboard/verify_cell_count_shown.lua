-- The cell count the dashboard tells for a moment, through the real dashboard runtime. Offline, from the
-- repository root:
--
--   lua5.3 bin/dashboard/verify_cell_count_shown.lua [--source-root <checkout>] [--verbose]
--
-- Which count is told, in which words, how long, and when nothing may be told. The accounting stubs supply
-- EdgeTX, the flight controller and the card; the flight controller counts by the firmware's rule and tells the
-- count by its sensor or in MSP_BATTERY_STATE, as in verify_cell_count_notice.lua, which has the notice that
-- the count is unclear. A hidden line stays in the tree, so every look asks the nodes' own `visible`, as EdgeTX
-- does. No pixels, no hardware. Exit status: 0 green, 1 failed expectations.

local root, verbose = ".", false
do
  local i = 1
  while i <= #arg do
    if arg[i] == "--source-root" and arg[i + 1] then root = arg[i + 1]; i = i + 1
    elseif arg[i] == "--verbose" then verbose = true
    else io.stderr:write("usage: see the head of this file\n"); os.exit(2) end
    i = i + 1
  end
end

local Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()
local API_DIR = root .. "/src/rfsuite/tasks/msp/api"
local CMD_CONFIG, CMD_STATE = 32, 130

local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then
    print((ok and "ok   " or "FAIL ") .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end
local function scenario(name, body)
  local ok, err = pcall(body, function(good, label, detail) expect(good, name .. ": " .. label, detail) end)
  if not ok then expect(false, name .. " raised", err) end
end

local apiFiles = {}
do
  local pipe = assert(io.popen('ls -1 "' .. API_DIR .. '"'))
  for name in pipe:lines() do if string.match(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  assert(pipe:close() and #apiFiles > 0, "no API modules under " .. API_DIR)
  table.sort(apiFiles)
end

local function boardCount(cv, min, max)
  for _, n in ipairs({ 1, 2, 3, 4, 5, 6, 7, 8, 10, 12 }) do
    if cv >= n * min and cv <= n * max then return n end
  end
  return 1
end

-- cv: the pack in hundredths of a volt; configured: the cell count set; sensor: false for a model without Cel#;
-- mute: the count over MSP comes back unreadable; noArm: no arm sensor; late: passes until a new pack is counted.
local function newWorld(spec)
  Stubs.install(root); FC.install(Stubs); Stubs.reset(); FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  Stubs.prefsStat = { size = 1 }
  local world = { linkUp = true, cv = spec.cv, count = 0, armed = 0, late = 0, mute = spec.mute }
  for k, v in pairs({ ["Curr"] = 0, ["Capa"] = 0, ["Bat%"] = 74, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
    ["2RSS"] = -45, ["Thr%"] = 0, ["ARMD"] = 0, ["Gov"] = 0, ["TPWR"] = 25, ["RFMD"] = 29 }) do
    Stubs.sensors[k] = v
  end
  Stubs.sensors["Cel#"] = nil
  _G.getRSSI = function() return world.linkUp and 100 or 0 end
  -- Its second result: whether the reading came over this link.
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    return v, world.linkUp
  end
  local config = { table.unpack(FC.replies[CMD_CONFIG]) }
  config[3] = spec.configured or 0
  for i = 28, 33 do config[i] = spec.configured or 0 end
  for i = 1, #config - 1 do
    -- 420 stands for the highest cell voltage only.
    if config[i] == 164 and config[i + 1] == 1 then config[i], config[i + 1] = 430 & 0xFF, 430 >> 8 end
  end
  -- As the Battery page or the Configurator sets it.
  function world.enter(n)
    spec.configured = n
    config[3] = n
    for i = 28, 33 do config[i] = n end
  end
  FC.dynamicReply = function(cmd)
    if cmd == CMD_CONFIG then return config end
    if cmd == CMD_STATE then
      if world.mute then return {} end
      return { world.count == 0 and 3 or 0, world.count, 136, 19, 0, 0, world.cv & 0xFF, world.cv >> 8, 0, 0, 100, 0 }
    end
  end
  function world.board()
    if world.armed == 0 then
      if world.cv < 300 or (world.cv > 430 and world.cv <= 600) then
        world.count = 0
      elseif world.count == 0 then
        if world.late > 0 then world.late = world.late - 1
        else world.count = (spec.configured or 0) > 0 and spec.configured or boardCount(world.cv, 330, 430) end
      end
    end
    Stubs.sensors["ARM"] = not spec.noArm and world.armed or nil
    Stubs.sensors["Vbat"] = world.cv / 100
    if spec.sensor ~= false then Stubs.sensors["Cel#"] = world.count end
  end
  world.board()
  local Runtime = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local w = Runtime.new({ x = 0, y = 0, w = 800, h = 480 }, {})
  w.preferences = w.preferences or {}
  w.preferences.dashboard = { theme_preflight = spec.theme or "system/default", standby_intro_seen = true,
    standby_layout = "clock" }
  world.w = w
  return world
end

-- Every text about the cell count that can be seen, in one string.
local function seen()
  local out, done = {}, {}
  local function walk(node)
    if type(node) ~= "table" or done[node] then return end
    done[node] = true
    if type(node.visible) == "function" and not node.visible() then return end
    local text = node.text
    if type(text) == "string" and (string.find(text, "^%d+S detected$") or string.find(text, "estimated", 1, true)
        or string.find(text, "Cell count unclear", 1, true)) then
      out[#out + 1] = text
    end
    for _, v in pairs(node) do if type(v) == "table" then walk(v) end end
  end
  walk(Stubs.lvgl.trees)
  table.sort(out)
  return table.concat(out, " + ")
end

-- Runs `n` passes of 0.1 s. Returns what was seen, each text once in order ("6S detected > 7S detected"), for how
-- many passes, and how often the scene was built meanwhile.
local function watch(world, n, event)
  local history, last, passes, builds = {}, "", 0, 0
  local clear = _G.lvgl.clear
  _G.lvgl.clear = function(...) builds = builds + 1 return clear(...) end
  for _ = 1, n do
    Stubs.tick()
    world.board()
    world.w.refresh(world.w, event, nil)
    local now = seen()
    if now ~= "" then passes = passes + 1 end
    if now ~= last then
      if now ~= "" then history[#history + 1] = now end
      last = now
    end
  end
  _G.lvgl.clear = clear
  return table.concat(history, " > "), passes, builds
end
local function untilSeen(world, n)
  for i = 1, n do
    watch(world, 1)
    if seen() ~= "" then return i end
  end
end
-- Whether the file that draws the line is held.
local function loaded()
  for path in pairs(_G.rfsuite.modules) do if string.find(path, "cells_notice", 1, true) then return true end end
  return false
end
local CONNECT = 500
local UNCLEAR = "Cell count unclear, please check the battery settings"

-- Told once, for ten seconds, over every theme ---------------------------------------

for _, theme in ipairs({ "system/default", "system/urban", "system/grid", "system/deck", "system/@aerc" }) do
  for _, sensor in ipairs({ true, false }) do
    scenario(theme .. (sensor and ", sensor" or ", read"), function(is)
      local world = newWorld({ cv = 6 * 420, theme = theme, sensor = sensor })
      is(untilSeen(world, CONNECT) ~= nil and seen() == "6S detected" and loaded(), "the count is told", seen())
      local history, passes, builds = watch(world, 200)
      is(history == "6S detected" and passes >= 90 and passes <= 110, "for about ten seconds", passes)
      is(builds == 0, "the scene is not built again for it", builds)
      is(seen() == "" and world.w._cellsTile == nil and not loaded(), "it is gone, and nothing of it is held", seen())
      is(#Stubs.lvgl.trees >= 2, "the theme is still there", #Stubs.lvgl.trees)
      is(watch(world, 300) == "", "and it does not come back")
      world.armed = 1
      watch(world, 60)
      world.armed = 0
      is(watch(world, 200) == "", "nor after the landing")
    end)
  end
end

-- Which count, in which words ---------------------------------------------------------

for _, case in ipairs({
  { "full 1S", 420, "1S detected" }, { "full 2S", 840, "2S detected" }, { "full 12S", 12 * 420, "12S detected" },
  { "6S at 3.80 V, first guessed as 5S", 6 * 380, "6S detected" },
  { "6S at 3.50 V, told as 5S", 6 * 350, "5S detected" },
  { "full 9S, told as 10S", 9 * 415, "10S detected" },
  { "14S", 14 * 420, "about 14S, estimated" }, { "13S", 13 * 420, "about 13S, estimated" },
  { "12S at 4.35 V", 12 * 435, "about 12S, estimated" },
  { "6S at 4.35 V", 6 * 435, UNCLEAR }, { "8S at 3.80 V", 8 * 380, UNCLEAR },
}) do
  for _, sensor in ipairs({ true, false }) do
    scenario(case[1] .. (sensor and ", sensor" or ", read"), function(is)
      local world = newWorld({ cv = case[2], sensor = sensor })
      local history = watch(world, CONNECT + 100)
      is(history == case[3], "only " .. case[3], history)
    end)
  end
end

for _, sensor in ipairs({ true, false }) do
  local with = sensor and ", sensor" or ", read"
  scenario("count entered" .. with, function(is)
    local world = newWorld({ cv = 6 * 420, configured = 6, sensor = sensor })
    local history = watch(world, CONNECT)
    is(world.w.state.packNotFull == false and history == "", "nothing", history)
  end)
  scenario("no arm state" .. with, function(is)
    local world = newWorld({ cv = 6 * 420, sensor = sensor, noArm = true })
    local history = watch(world, CONNECT)
    is(world.w.state.batteryCellCount == 6 and world.w.state.armedSeen ~= true and history == "", "nothing", history)
  end)
  scenario("counted late" .. with, function(is)
    local world = newWorld({ cv = 6 * 380, sensor = sensor })
    world.count, world.late = 0, 200
    is(watch(world, CONNECT) == "6S detected", "never the guess")
  end)
end

scenario("no usable answer", function(is)
  local world = newWorld({ cv = 6 * 380, sensor = false, mute = true })
  local history = watch(world, CONNECT)
  is(world.w.state.batteryCellCount == 5 and world.w.state.batteryCellSource == "voltage", "a guess is in use (control)",
    world.w.state.batteryCellCount)
  is(history == "", "a stopgap is not told", history)
  world.mute = false
  history = watch(world, 900)
  is(history == "6S detected", "the answer is, once it comes", history)
end)

-- Not in the air ------------------------------------------------------------------------

for _, sensor in ipairs({ true, false }) do
  local with = sensor and ", sensor" or ", read"
  scenario("armed while it stands, the scene in work" .. with, function(is)
    local world = newWorld({ cv = 6 * 420, sensor = sensor })
    is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
    world.w.state.armed = true
    is(seen() == "", "it does not wait for the dashboard to take it off", seen())
  end)
  scenario("armed while it stands" .. with, function(is)
    local world = newWorld({ cv = 6 * 420, sensor = sensor })
    is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
    world.armed = 1
    watch(world, 8)
    is(seen() == "" and watch(world, 200) == "", "it goes at once and stays away")
    world.armed = 0
    is(watch(world, 300) == "", "also after the landing")
  end)
  for _, passes in ipairs({ 5, 20, 40 }) do
    scenario("armed " .. passes / 10 .. " s after the start" .. with, function(is)
      local world = newWorld({ cv = 6 * 420, sensor = sensor })
      local early = watch(world, passes)
      world.armed = 1
      local history = watch(world, 400)
      world.cv, world.armed = 6 * 380, 0
      is(early == "" and history == "" and watch(world, CONNECT) == "", "nothing, neither in the air nor after the landing", history)
    end)
  end
  for _, gap in ipairs({ 20, 80 }) do
    scenario("link back in flight after " .. gap / 10 .. " s" .. with, function(is)
      local world = newWorld({ cv = 6 * 420, sensor = sensor })
      watch(world, CONNECT)
      world.armed = 1
      watch(world, 60)
      world.linkUp, world.cv = false, 6 * 385
      watch(world, gap)
      world.linkUp = true
      is(watch(world, 400) == "", "nothing in the air")
      world.armed = 0
      is(watch(world, CONNECT) == "", "nor after the landing", seen())
    end)
  end

  -- Per pack ------------------------------------------------------------------------------

  for _, flown in ipairs({ false, true }) do
    scenario("another pack with the link up" .. (flown and " after a flight" or "") .. with, function(is)
      local world = newWorld({ cv = 6 * 420, sensor = sensor })
      watch(world, CONNECT)
      if flown then
        world.armed = 1
        watch(world, 60)
        world.armed = 0
        watch(world, 30)
      end
      for _, pack in ipairs({ { 7 * 420, "7S detected" }, { 7 * 418, "7S detected" }, { 14 * 420, "about 14S, estimated" } }) do
        world.cv = 0
        watch(world, 40)
        world.cv, world.late = pack[1], 15
        local history = watch(world, 900)
        is(history == pack[2], "it is told, and not the last one's", history)
      end
    end)
  end
  scenario("next link" .. with, function(is)
    local world = newWorld({ cv = 6 * 420, sensor = sensor })
    watch(world, CONNECT)
    world.linkUp = false
    watch(world, 80)
    world.linkUp, world.cv, world.count = true, 5 * 420, 0
    local history = watch(world, CONNECT)
    is(history == "5S detected", "the next pack's count is told", history)
  end)
  scenario("the voltage reads 0 for a moment" .. with, function(is)
    local world = newWorld({ cv = 6 * 420, sensor = sensor })
    is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
    local board = world.board
    world.board = function() board() Stubs.sensors["Vbat"] = 0 end
    watch(world, 10)
    world.board = board
    local _, passes = watch(world, 300)
    is(passes <= 100 and seen() == "", "it is not told again", passes)
  end)
end

for _, sensor in ipairs({ true, false }) do
  scenario("next link, a count was entered on the last" .. (sensor and ", sensor" or ", read"), function(is)
    local world = newWorld({ cv = 6 * 420, configured = 6, sensor = sensor })
    is(watch(world, CONNECT) == "", "nothing while it is entered (control)")
    world.linkUp = false
    watch(world, 80)
    world.enter(0)
    world.linkUp, world.count = true, 0
    local history = watch(world, CONNECT)
    is(history == "6S detected", "the count is told", history)
  end)
end
-- What the flight controller answered for the last pack says nothing of this one, changed while the dashboard had no pass.
scenario("another pack unseen, after one that is estimated", function(is)
  local world = newWorld({ cv = 14 * 420, sensor = false })
  is(string.find(watch(world, 900), "about 14S, estimated", 1, true) ~= nil, "it was estimated (control)")
  for _ = 1, 50 do Stubs.tick() end
  world.cv, world.count = 6 * 380, 0
  local history = watch(world, 900)
  is(history == "6S detected", "the guess is not told", history)
end)
scenario("counted again for another battery profile", function(is)
  local world = newWorld({ cv = 12 * 435, sensor = false })
  is(watch(world, 400) == "about 12S, estimated", "it was estimated (control)")
  world.count = 12
  is(watch(world, 900) == "12S detected", "the flight controller counts 12 now (control)")
  world.mute = true
  _G.rfsuite.session.boardCells = nil
  local history = watch(world, 200)
  is(history == "", "an estimate that waits for its answer is not told", history)
end)

-- Readings that belong to the last pack.
scenario("next link, the last pack's readings first", function(is)
  local world = newWorld({ cv = 6 * 420 })
  watch(world, CONNECT)
  world.linkUp = false
  watch(world, 80)
  world.linkUp, world.cv, world.count = true, 5 * 420, 0
  local board, old = world.board, 40
  world.board = function()
    board()
    old = old - 1
    if old > 0 then Stubs.sensors["Vbat"], Stubs.sensors["Cel#"] = 25.2, 6 end
  end
  local due, history = {}, {}
  for _ = 1, CONNECT do
    history[#history + 1] = watch(world, 1)
    local count = world.w.state.cellsCounted
    if count then due[count.cells] = true end
  end
  is(due[5] and not due[6] and not string.find(table.concat(history), "6S", 1, true), "the last count is not told")
end)
scenario("another pack, the sensor is late", function(is)
  local world = newWorld({ cv = 7 * 420 })
  watch(world, CONNECT)
  world.cv = 0
  watch(world, 40)
  world.cv = 6 * 420
  local board, old = world.board, 20
  world.board = function()
    board()
    old = old - 1
    if old > 0 then Stubs.sensors["Cel#"] = 7 end
  end
  is(watch(world, 300) == "6S detected", "the last count is not told")
end)
scenario("another pack, the last count for a moment, then none", function(is)
  local world = newWorld({ cv = 7 * 420 })
  watch(world, CONNECT)
  world.cv = 0
  watch(world, 40)
  world.cv, world.late = 6 * 420, 60
  local board, old = world.board, 6
  world.board = function()
    board()
    old = old - 1
    if old > 0 then Stubs.sensors["Cel#"] = 7 end
  end
  is(watch(world, 300) == "6S detected", "the last count is not told")
end)
-- As with a ratio or an offset set on the radio's sensor.
scenario("the radio reads the voltage higher than the flight controller", function(is)
  local world = newWorld({ cv = 14 * 420, sensor = false })
  local board = world.board
  world.board = function() board() Stubs.sensors["Vbat"] = 60.0 end
  local history = watch(world, CONNECT)
  is(history == "about 14S, estimated", "the estimate is told", history)
end)
-- 58.05 V is the edge between an estimate of 13 and of 14.
for _, volts in ipairs({ { 58.0, 5810, "13" }, { 58.1, 5800, "14" } }) do
  scenario("14S about the edge of an estimate, the radio reads " .. volts[1] .. " V", function(is)
    local world = newWorld({ cv = volts[2], sensor = false })
    local board = world.board
    world.board = function() board() Stubs.sensors["Vbat"] = volts[1] end
    local history = watch(world, CONNECT)
    is(history == "about " .. volts[3] .. "S, estimated", "the count in use is told", history)
  end)
end
scenario("another pack, the sensor says nothing yet", function(is)
  local world = newWorld({ cv = 6 * 420 })
  watch(world, CONNECT)
  world.cv = 0
  watch(world, 40)
  world.cv, world.late = 7 * 380, 40
  is(watch(world, 300) == "7S detected", "the last count is not told")
end)

-- The sensor is silent for a moment ---------------------------------------------------------

-- It reads 0 for one reading, again and again, before the count has stood for its two seconds. `step` is the time
-- between two passes in hundredths of a second. The dashboard does not read its telemetry on every pass, so a
-- silence lasts until it has been read, and is counted then. The second result counts the readings with a count.
local function silentReading(world, begins)
  local board, silent, readAt, count, heard, lastAt = world.board, false, nil, 0, 0, nil
  world.board = function()
    local at = world.w and world.w._lastTelemetryReadAt
    if at ~= lastAt and not silent then heard = heard + 1 end
    lastAt = at
    if silent and at ~= readAt then silent, count = false, count + 1 end
    if not silent and begins() then silent, readAt = true, at end
    board()
    if silent then Stubs.sensors["Cel#"] = 0 end
  end
  return function() return count, heard end
end
local function spaced(world, step, passes, each)
  local tick, clock = Stubs.tick, _G.getTime
  local now = clock()
  _G.getTime = function() return now end
  Stubs.tick = function(...) now = now + step return tick(...) end
  local history, last = {}, ""
  for i = 1, passes do
    each(i, now)
    local text = watch(world, 1)
    -- A text that goes and comes back is told twice.
    if text ~= last and text ~= "" then history[#history + 1] = text end
    last = text
  end
  Stubs.tick, _G.getTime = tick, clock
  return table.concat(history, " > ")
end
-- "no usable answer": nor does the flight controller give the count over MSP, which would stand in for the sensor.
for _, pack in ipairs({ { 6 * 420, "6S detected" }, { 6 * 420, "6S detected", ", no usable answer" }, { 14 * 420, "about 14S, estimated" } }) do
  for _, step in ipairs({ 5, 10, 20, 35 }) do
    for _, every in ipairs({ 100, 140, 190 }) do
      scenario(string.format("%s%s, silent every %.1f s, a pass every %.2f s", pack[2], pack[3] or "", every / 100, step / 100), function(is)
        local world = newWorld({ cv = pack[1], mute = pack[3] ~= nil })
        local now, last = 0, 0
        local silences = silentReading(world, function()
          if now - last < every then return false end
          last = now
          return true
        end)
        local history = spaced(world, step, math.ceil(4500 / step), function(_, at) now = at end)
        is(silences() >= 10, "the sensor was silent (control)", silences())
        is(history == pack[2], "it is told, once", history)
      end)
    end
  end
end
scenario("silent on every other reading", function(is)
  local world = newWorld({ cv = 6 * 420 })
  local last, turn
  local silences = silentReading(world, function()
    local at = world.w and world.w._lastTelemetryReadAt
    if at == last then return false end
    last, turn = at, not turn
    return turn
  end)
  local history, passes = watch(world, CONNECT)
  local silent, heard = silences()
  is(silent >= 40 and heard >= 40, "the sensor was silent and gave its count in turn (control)", silent .. " silent, " .. heard .. " heard")
  is(history == "6S detected" and passes >= 90 and passes <= 110, "it is told for its ten seconds", history .. ", " .. passes)
end)
-- With no end to the silence the flight controller is asked, as on a model without the sensor.
for _, mute in ipairs({ false, true }) do
  scenario("the sensor ends before the count is told" .. (mute and ", no usable answer" or ""), function(is)
    local world = newWorld({ cv = 6 * 420, mute = mute })
    local board, gone = world.board, false
    world.board = function() board() if gone then Stubs.sensors["Cel#"] = nil end end
    for _ = 1, CONNECT do
      watch(world, 1)
      if world.w.audioState.countLine then break end
    end
    is(world.w.audioState.countLine and seen() == "", "a count waits to be told (control)")
    gone = true
    local history, passes = watch(world, 900)
    is(history == (mute and "" or "6S detected") and passes <= 110, mute and "nothing is told" or "the answer is told, once", history .. ", " .. passes)
    is(world.w.state.batteryCellCount == 6, "the count in use stays", world.w.state.batteryCellCount)
  end)
end
scenario("the reader of the count is not loaded for a silent moment", function(is)
  local world = newWorld({ cv = 6 * 420 })
  watch(world, CONNECT)
  local utils, asked, n, board = _G.rfsuite.utils, 0, 0, world.board
  local real = utils.loadScriptUncached
  utils.loadScriptUncached = function(path, ...)
    if string.find(path, "pack_cells_read", 1, true) then asked = asked + 1 end
    return real(path, ...)
  end
  local silences = silentReading(world, function() n = n + 1 return n % 12 == 0 end)
  watch(world, 300)
  is(asked == 0 and silences() >= 15, "not once in fifteen silences", asked .. " loads, " .. silences() .. " silences")
  world.board = function() board() Stubs.sensors["Cel#"] = 0 end
  watch(world, 60)
  is(asked == 1, "but once the sensor stays silent (control)", asked)
  utils.loadScriptUncached = real
end)
scenario("after the notice", function(is)
  local world = newWorld({ cv = 7 * 373 })
  is(untilSeen(world, CONNECT) ~= nil and seen() == UNCLEAR, "it is doubted (control)", seen())
  world.cv = 7 * 373 + 60
  local history = watch(world, 200)
  is(seen() == "" and history == UNCLEAR, "nothing more is told of this pack", history)
end)

scenario("link lost while it stands", function(is)
  local world = newWorld({ cv = 6 * 420 })
  is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
  world.linkUp = false
  watch(world, 80)
  is(seen() == "", "it goes with the link", seen())
end)

-- The screen ------------------------------------------------------------------------------

-- Opened between the pass that asks for the line and the one that makes it: the line waits for the zone, with all its time.
scenario("full screen opened as it is asked for", function(is)
  local world = newWorld({ cv = 6 * 420 })
  for _ = 1, CONNECT do
    watch(world, 1)
    if world.w._job and world.w._job.kind == "cells_notice" then break end
  end
  is(world.w._job ~= nil and world.w._job.kind == "cells_notice", "it is asked for (control)")
  local history = watch(world, 150, 0)
  is(history == "", "nothing of it in full screen", history)
  local after, passes = watch(world, 200)
  is(after == "6S detected" and passes >= 95 and passes <= 101, "told behind it for ten seconds", after .. " " .. passes)
end)

scenario("full screen", function(is)
  local world = newWorld({ cv = 6 * 420 })
  is(watch(world, CONNECT, 0) == "", "nothing in a full-screen view")
  local history, passes = watch(world, 250)
  is(history == "6S detected" and passes >= 90 and passes <= 110, "told for its ten seconds back in the zone", history .. ", " .. passes)
end)

scenario("the scene is built again under it", function(is)
  local world = newWorld({ cv = 6 * 420 })
  is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
  watch(world, 40)
  world.w.built = false
  local history, passes = watch(world, 200)
  is(string.find(history, "6S detected", 1, true) ~= nil and passes >= 40 and passes <= 65, "it is laid again, for the rest of its time", passes)
  world.w.built = false
  is(watch(world, 40) == "", "and not once that is over")
end)

scenario("the scene is built again as its time runs out", function(is)
  local world = newWorld({ cv = 6 * 420 })
  is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
  watch(world, 85)
  for _ = 1, 30 do
    world.w.built = false
    watch(world, 1)
  end
  is(seen() == "", "it is not laid over the new one", seen())
end)

scenario("another zone size while it stands", function(is)
  local world = newWorld({ cv = 6 * 420 })
  is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
  watch(world, 50)
  world.w.zone.w, world.w.zone.h = 390, 222
  world.w.built = false
  local history, passes = watch(world, 200)
  is(string.find(history, "6S detected", 1, true) ~= nil and passes <= 60, "made anew for it, for the rest of its time", passes)
end)

scenario("main pack lost", function(is)
  local world = newWorld({ cv = 6 * 420 })
  is(untilSeen(world, CONNECT) ~= nil, "it stands (control)")
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local real = Audio.mainPowerLost
  Audio.mainPowerLost = function() return true end
  watch(world, 10)
  is(seen() == "", "the warning that matters more has the screen", seen())
  Audio.mainPowerLost = real
end)

scenario("its file does not load", function(is)
  local world = newWorld({ cv = 6 * 420 })
  local real, print, asked = _G.loadScript, _G.print, 0
  _G.print = function() end
  _G.loadScript = function(path, ...)
    if string.find(path, "cells_notice", 1, true) then asked = asked + 1 return nil, "no file" end
    return real(path, ...)
  end
  local history = watch(world, CONNECT)
  _G.loadScript, _G.print = real, print
  is(history == "" and asked >= 1 and asked <= 8, "nothing is told, and it is not looked for on every pass", asked)
end)

FC.dynamicReply = nil
Stubs.releaseCard()

-- Does it fit, in English and in German? ----------------------------------------------------

local Widths = assert(loadfile(root .. "/bin/dashboard/edgetx_font_widths.lua"))()
STDSIZE, TINSIZE, SMLSIZE, MIDSIZE = 0, 0x100, 0x200, 0x300
local NAMES = { [STDSIZE] = "STD", [TINSIZE] = "XXS", [SMLSIZE] = "XS", [MIDSIZE] = "L" }
local set = nil
local function width(text, font)
  local widths, w = set[NAMES[font or 0]], 0
  for _, code in utf8.codes(text) do w = w + assert(widths[code], "no width for " .. utf8.char(code)) end
  return w, widths.line
end
lcd = { sizeText = width, RGB = function(rgb) return rgb end }
lvgl = { build = function() end }
_G.rfsuite = { modules = {}, loadMode = "t" }
_G.rfsuite.paths = assert(loadfile(root .. "/src/rfsuite/lib/paths.lua"))()
loadScript = function(path) return loadfile(root .. "/src/rfsuite" .. string.sub(path, #_G.rfsuite.paths.core + 1)) end
_G.rfsuite.require = function(path)
  local mod = _G.rfsuite.modules[path] or assert(loadScript(_G.rfsuite.paths.core .. "/" .. path))()
  _G.rfsuite.modules[path] = mod
  return mod
end

scenario("fit", function(is)
  local Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
  for _, language in ipairs({ "en", "de" }) do
    local strings = assert(loadfile(root .. "/src/rfsuite/i18n/" .. language .. ".lua"))()
    local function t(key)
      local node = strings
      for part in string.gmatch(key, "[^.]+") do node = node[part] end
      return assert(node, key)
    end
    for _, count in ipairs({ { cells = 12, estimated = false }, { cells = 14, estimated = true } }) do
      local texts = strings.widgets.dashboard
      local words = string.format((count.estimated and texts.cells_estimated or texts.cells_detected) or "missing %d", count.cells)
      for _, zone in ipairs({ { "std", 480, 272 }, { "std", 390, 222 }, { "std", 225, 98 }, { "std", 480, 320 },
          { "lrg", 800, 480 }, { "lrg", 380, 180 } }) do
        set = Widths[zone[1]]
        local label = string.format("%s %s %dx%d", words, zone[1], zone[2], zone[3])
        local w = { zone = { w = zone[2], h = zone[3] }, i18n = { t = t }, preferences = {},
          state = { cellsCounted = { cells = count.cells, estimated = count.estimated } } }
        Notice.make(w)
        local nodes = w._cellsTile and w._cellsTile.nodes or {}
        local card, row = nodes[1], nodes[2]
        is(#nodes == 3 and row.text == words, label .. " in one row", row and row.text)
        if #nodes == 3 then
          is(width(row.text, row.font) <= row.w and row.font == STDSIZE, label .. " is not cut", row.w)
          is(card.x >= 0 and card.x + card.w <= zone[2] and card.y >= zone[3] / 2 and card.y + card.h <= zone[3],
            label .. " stays at the lower edge", card.y)
        end
      end
    end
  end
end)

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
