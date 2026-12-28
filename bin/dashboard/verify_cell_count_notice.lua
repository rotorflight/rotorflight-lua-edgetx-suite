-- The notice that the cell count is unclear, through the real dashboard runtime. Offline, from the
-- repository root:
--
--   lua5.3 bin/dashboard/verify_cell_count_notice.lua [--source-root <checkout>] [--verbose]
--
-- The accounting stubs supply EdgeTX, the flight controller and the card. The flight controller counts
-- the cells here by the firmware's rule (rotorflight-firmware src/main/sensors/battery.c,
-- batteryUpdatePresence) and tells the count by its sensor or, where a case has none, in
-- MSP_BATTERY_STATE. The last part holds the texts against EdgeTX's own font widths. No pixels, no
-- hardware. Exit status: 0 green, 1 failed expectations.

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

local apiFiles = {}
do
  local pipe = assert(io.popen('ls -1 "' .. API_DIR .. '"'))
  for name in pipe:lines() do if string.match(name, "%.lua$") then apiFiles[#apiFiles + 1] = name end end
  assert(pipe:close() and #apiFiles > 0, "no API modules under " .. API_DIR)
  table.sort(apiFiles)
end

local AUTO = { 1, 2, 3, 4, 5, 6, 7, 8, 10, 12 }
local function boardCount(cv, min, max)
  for _, n in ipairs(AUTO) do
    if cv >= n * min and cv <= n * max then return n end
  end
  return 1
end

-- The world -------------------------------------------------------------------

-- spec: cv the pack in hundredths of a volt, max the highest cell voltage, configured the cell count set,
-- sensor false for a model without Cel#, theme, w and h the zone.
local function newWorld(spec)
  Stubs.install(root); FC.install(Stubs); Stubs.reset(); FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  Stubs.prefsStat = { size = 1 }
  local world = { linkUp = true, cv = spec.cv, max = spec.max or 430, configured = spec.configured or 0,
    sensor = spec.sensor ~= false, count = 0 }
  for k, v in pairs({ ["Curr"] = 0, ["Capa"] = 0, ["Bat%"] = 74, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
    ["2RSS"] = -45, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0, ["TPWR"] = 25, ["RFMD"] = 29 }) do
    Stubs.sensors[k] = v
  end
  Stubs.sensors["Cel#"] = nil
  _G.getRSSI = function() return world.linkUp and 100 or 0 end
  local config = { table.unpack(FC.replies[CMD_CONFIG]) }
  local function setCount(n)
    config[3] = n
    for i = 28, 33 do config[i] = n end
  end
  setCount(world.configured)
  for i = 1, #config - 1 do
    -- 420 stands for the highest cell voltage only.
    if config[i] == 164 and config[i + 1] == 1 then config[i], config[i + 1] = world.max & 0xFF, world.max >> 8 end
  end
  FC.dynamicReply = function(cmd)
    if cmd == CMD_CONFIG then return config end
    if cmd == CMD_STATE then
      return { world.count == 0 and 3 or 0, world.count, 136, 19, 0, 0, world.cv & 0xFF, world.cv >> 8, 0, 0, 100, 0 }
    end
  end
  function world.board()
    if Stubs.sensors["ARM"] == 0 then
      if world.cv < 300 or (world.cv > world.max and world.cv <= 600) then
        world.count = 0
      elseif world.count == 0 then
        world.count = world.configured > 0 and world.configured or boardCount(world.cv, 330, world.max)
      end
    end
    Stubs.sensors["Vbat"] = world.cv / 100
    if world.sensor then Stubs.sensors["Cel#"] = world.count end
  end
  world.board()
  local Runtime = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local w = Runtime.new({ x = 0, y = 0, w = spec.w or 800, h = spec.h or 480 }, {})
  w.preferences = w.preferences or {}
  w.preferences.dashboard = { theme_preflight = spec.theme or "system/default", standby_intro_seen = true,
    standby_layout = "clock" }
  world.w = w
  return world
end

local function run(world, n, event, untilTrue)
  for i = 1, n do
    Stubs.tick()
    world.board()
    world.w.refresh(world.w, event, nil)
    if untilTrue and untilTrue() then return i end
  end
  return nil
end

local function texts(node, out, seen)
  if type(node) ~= "table" or seen[node] then return out end
  seen[node] = true
  if type(node.text) == "string" then out[#out + 1] = node.text end
  for _, v in pairs(node) do if type(v) == "table" then texts(v, out, seen) end end
  return out
end
local TEXT = "Cell count unclear"
local function shown()
  local n = 0
  for _, text in ipairs(texts(Stubs.lvgl.trees, {}, {})) do
    if string.find(text, TEXT, 1, true) then n = n + 1 end
  end
  return n
end
local function up() return shown() > 0 end
-- How often the screen is cleared, which every build of the scene does once.
local function clears(n, world)
  local real, count = _G.lvgl.clear, 0
  _G.lvgl.clear = function(...) count = count + 1 return real(...) end
  run(world, n)
  _G.lvgl.clear = real
  return count
end
local PASSES = 500

local function scenario(name, body)
  local ok, err = pcall(body, function(good, label, detail) expect(good, name .. ": " .. label, detail) end)
  if not ok then expect(false, name .. " raised", err) end
end

local LIHV = 6 * 435 -- counted as 7S at 4.30 V highest

-- Over every theme, and when it goes --------------------------------------------

for _, theme in ipairs({ "system/default", "system/urban", "system/grid", "system/deck", "system/@aerc" }) do
  for _, sensor in ipairs({ true, false }) do
    scenario(theme .. (sensor and ", sensor" or ", read"), function(is)
      local world = newWorld({ cv = LIHV, theme = theme, sensor = sensor })
      is(run(world, PASSES, nil, up) ~= nil, "the notice comes up")
      is(world.w.state.batteryCellCount == 7, "on the flight controller's count", world.w.state.batteryCellCount)
      -- Later readings move, and the scene is built again under it.
      for i = 1, 8 do
        world.cv = LIHV - i * 4
        Stubs.sensors["Bat%"] = 74 - i
        if i == 4 then world.w.built = false end
        run(world, 10)
        is(shown() == 1, "it stands once, reading " .. i, shown())
      end
      is(#Stubs.lvgl.trees >= 2, "the theme is still under it", #Stubs.lvgl.trees)
      local built = clears(100, world)
      is(built == 0, "the scene is not built again for it", built)
      Stubs.sensors["ARM"] = 1
      run(world, 40)
      is(not up(), "arming takes it away")
      is(world.w._cellsTile == nil, "and nothing of it is kept for the flight")
      Stubs.sensors["ARM"] = 0
      run(world, 120)
      is(not up(), "it does not come back after the landing")
    end)
  end
end

-- Which packs raise it ------------------------------------------------------------

for _, case in ipairs({
  -- cells, hundredths of a volt per cell, highest cell voltage, raised
  { 6, 420, 430, false }, { 6, 415, 430, false }, { 6, 390, 430, false }, { 6, 380, 430, false }, { 6, 368, 430, false },
  { 6, 435, 430, true }, { 7, 373, 430, true }, { 7, 420, 430, false }, { 8, 380, 430, true }, { 8, 420, 430, false },
  { 12, 420, 430, false }, { 12, 385, 430, false }, { 4, 420, 430, false },
  { 6, 421, 420, true }, { 6, 420, 420, false }, { 6, 435, 440, false }, { 6, 442, 445, false }, { 1, 420, 430, false },
  -- A pack counted too few reads as a full smaller one.
  { 6, 350, 430, false },
  -- 9 and 11 cells are not known to the flight controller.
  { 9, 415, 430, false }, { 11, 415, 430, false },
  -- Cells with a low highest voltage: no wider a band than for the others.
  { 6, 350, 365, false },
}) do
  scenario(string.format("%dS at %.2f V, highest %.2f V", case[1], case[2] / 100, case[3] / 100), function(is)
    local world = newWorld({ cv = case[1] * case[2], max = case[3] })
    local cameUp = run(world, PASSES, nil, up) ~= nil
    is(world.w.state.packNotFull ~= nil, "judged (control)", tostring(world.w.state.batteryCellCount))
    is(cameUp == case[4], case[4] and "raised" or "silent", tostring(world.w.state.batteryCellCount) .. " cells")
  end)
end

-- Reported as one cell, by the sensor or in the reply. That is not taken, and the estimate is right here.
for _, sensor in ipairs({ true, false }) do
  for _, case in ipairs({ { 12, 435 }, { 12, 441 }, { 3, 435 }, { 2, 445 } }) do
    scenario(string.format("%dS at %.2f V, one cell reported, %s", case[1], case[2] / 100, sensor and "sensor" or "read"), function(is)
      local world = newWorld({ cv = case[1] * case[2], sensor = sensor })
      run(world, PASSES)
      is(world.count == 1 and world.w.state.batteryCellCount == case[1] and not up(), "not used, and nothing is said",
        world.count .. " reported, " .. tostring(world.w.state.batteryCellCount) .. " used")
    end)
  end
end

scenario("count entered", function(is)
  for _, sensor in ipairs({ true, false }) do
    local world = newWorld({ cv = LIHV, configured = 7, sensor = sensor })
    run(world, PASSES)
    is(world.w.state.packNotFull ~= nil and not up(), "never shown", world.w.state.packNotFull)
  end
end)

-- When it goes while the model stays disarmed ----------------------------------------

scenario("count entered while it stands", function(is)
  local world = newWorld({ cv = 7 * 373, sensor = false })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  -- As the Battery page writes it, in the session both share.
  local session = _G.rfsuite.session
  local config = session.batteryConfig or session.battery_config
  config.batteryCellCount = 7
  run(world, 30)
  is(not up(), "it goes without a new connection")
end)

scenario("another pack without a new link", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  world.cv = 0
  run(world, 40)
  is(not up(), "it goes with the pack")
  world.cv = 6 * 418
  run(world, 60)
  is(not up(), "a full 6S does not get it")
  world.cv = 0
  run(world, 40)
  world.cv = 7 * 418
  run(world, 60)
  is(not up(), "nor a full 7S, whose count is the one that was in doubt")
end)

scenario("next link", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  world.linkUp = false
  run(world, 80)
  is(not up(), "it goes with the link")
  world.linkUp, world.cv, world.count = true, 6 * 418, 0
  run(world, PASSES)
  is(world.w.state.packNotFull == false and not up(), "the next pack is judged by itself", world.w.state.packNotFull)
  world.linkUp = false
  run(world, 80)
  world.linkUp, world.cv, world.count = true, LIHV, 0
  is(run(world, PASSES, nil, up) ~= nil, "and the one after it as well")
end)

scenario("armed at once", function(is)
  local world = newWorld({ cv = LIHV })
  run(world, 20)
  Stubs.sensors["ARM"] = 1
  local seen = run(world, PASSES, nil, up) ~= nil
  Stubs.sensors["ARM"] = 0
  seen = run(world, PASSES, nil, up) ~= nil or seen
  is(not seen, "neither in the air nor after the landing")
end)

-- The link gone for a while after the landing: the flown pack reads like a full one with fewer cells.
scenario("8S landed, link back", function(is)
  local world = newWorld({ cv = 8 * 418 })
  run(world, PASSES)
  is(world.w.state.packNotFull == false and not up(), "full at first (control)", world.w.state.packNotFull)
  Stubs.sensors["ARM"] = 1
  run(world, 60)
  world.cv = 8 * 380
  Stubs.sensors["ARM"] = 0
  run(world, 60)
  world.linkUp = false
  run(world, 80)
  world.linkUp = true
  is(run(world, PASSES, nil, up) == nil and world.w.state.batteryCellCount == 8, "a count read without doubt before is believed",
    world.w.state.batteryCellCount)
  world.linkUp = false
  run(world, 80)
  world.linkUp, world.cv, world.count = true, LIHV, 0
  is(run(world, PASSES, nil, up) ~= nil, "another count is not")
end)

-- The same without the sensor, the count read over MSP.
scenario("read: 9S after a full one", function(is)
  local world = newWorld({ cv = 9 * 415, sensor = false })
  run(world, PASSES)
  is(world.w.state.batteryCellSource == "board" and not up(), "a full 9S is 10 (control)", world.w.state.batteryCellCount)
  world.linkUp = false
  run(world, 80)
  world.linkUp, world.cv, world.count = true, 9 * 387, 0
  is(run(world, PASSES, nil, up) ~= nil and world.w.state.batteryCellCount == 10, "the next one is doubted", world.w.state.batteryCellCount)
end)

scenario("read: the voltage reads 0 for a moment", function(is)
  local world = newWorld({ cv = LIHV, sensor = false })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  local board = world.board
  world.board = function() board() Stubs.sensors["Vbat"] = 0 end
  run(world, 10)
  world.board = board
  run(world, 150)
  is(shown() == 1 and world.w.state.batteryCellCount == 7, "it stands again with the count", shown() .. ", " .. tostring(world.w.state.batteryCellCount))
end)

-- What is read without doubt can still be wrong, and the next pack must not suffer from it.
for _, case in ipairs({ { "9S", 9 * 415, 9 * 387, 10 }, { "11S", 11 * 418, 11 * 395, 12 } }) do
  scenario("believed: " .. case[1], function(is)
    local world = newWorld({ cv = case[2] })
    run(world, PASSES)
    world.linkUp = false
    run(world, 80)
    world.linkUp, world.cv, world.count = true, case[3], 0
    is(run(world, PASSES, nil, up) ~= nil and world.w.state.batteryCellCount == case[4], "the next pack is still doubted",
      world.w.state.batteryCellCount)
  end)
end
scenario("believed: another flight controller", function(is)
  local world = newWorld({ cv = 8 * 418 })
  run(world, PASSES)
  is(world.w.audioState.cellsClear ~= nil, "a count was believed (control)", world.w.audioState.cellsClear)
  world.w.audioState.cellsClear = string.gsub(world.w.audioState.cellsClear or "", "[^/]*$", "another")
  world.linkUp = false
  run(world, 80)
  world.linkUp, world.cv, world.count = true, 8 * 380, 0
  is(run(world, PASSES, nil, up) ~= nil, "not on this one")
end)

scenario("the voltage reads 0 for a moment", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  local board = world.board
  world.board = function() board() Stubs.sensors["Vbat"] = 0 end
  local built = clears(10, world)
  world.board = board
  built = built + clears(40, world)
  is(shown() == 1 and built == 0, "it stands through it, and the scene is not built again", shown() .. ", " .. built)
end)

scenario("settled after the count", function(is)
  local world = newWorld({ cv = 2586 })
  world.cv = 2577
  is(run(world, PASSES, nil, up) ~= nil and world.w.state.batteryCellCount == 7, "still raised", world.w.state.batteryCellCount)
end)

scenario("no arm state", function(is)
  local world = newWorld({ cv = LIHV })
  Stubs.sensors["ARM"] = nil
  local board = world.board
  world.board = function() Stubs.sensors["ARM"] = 0 board() Stubs.sensors["ARM"] = nil end
  run(world, PASSES)
  is(world.w.state.armedSeen ~= true, "none was read (control)", world.w.state.armedSeen)
  is(not up(), "nothing is said, since nothing would end it in the air")
end)

-- A pack changed with the link up: not a moment of it for the next one, also where that has the same count or
-- is counted late.
for _, sensor in ipairs({ true, false }) do
  for _, case in ipairs({ { "LiHV 6S to 6S", LIHV, 6 * 418, 0 }, { "LiHV 6S to 6S, counted late", LIHV, 6 * 418, 40 },
      { "8S to a fuller 8S", 8 * 380, 8 * 384, 0 } }) do
    scenario("swap " .. case[1] .. (sensor and ", sensor" or ", read"), function(is)
      local world = newWorld({ cv = case[2], sensor = sensor })
      is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
      world.cv = 0
      run(world, 40)
      local board, late = world.board, case[4]
      world.board = function()
        local before = world.count
        board()
        if late > 0 and before == 0 then
          late, world.count = late - 1, 0
          if sensor then Stubs.sensors["Cel#"] = 0 end
        end
      end
      world.cv = case[3]
      is(run(world, 200, nil, up) == nil, "never for the next pack")
    end)
  end
end

scenario("the voltage jumps about the limit", function(is)
  local world = newWorld({ cv = 7 * 373 })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  world.cv = 7 * 373 + 40
  run(world, 20)
  is(up(), "a rise of 0.4 V leaves it")
  local flips, before = 0, up()
  for i = 1, 10 do
    world.cv = 7 * 373 + (i % 2 == 0 and 40 or 60)
    run(world, 20)
    if up() ~= before then flips, before = flips + 1, up() end
  end
  is(flips == 1, "it goes once and stays away", flips)
end)

scenario("main pack lost", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local real = Audio.mainPowerLost
  Audio.mainPowerLost = function() return true end
  run(world, 30)
  is(world.w.state.mainPowerLost == true and not up(), "the warning that matters more has the screen", world.w.state.mainPowerLost)
  Audio.mainPowerLost = real
end)

-- The zone changes ---------------------------------------------------------------------

scenario("full screen", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands in the zone (control)")
  run(world, 20, 0)
  is(not up(), "it is not laid over a full-screen view")
  run(world, 30, nil)
  is(shown() == 1, "it stands again back in the zone", shown())
end)

scenario("due in full screen", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, 0, function() return world.w.state.cellsUnclear end) ~= nil, "it falls due there (control)")
  run(world, 40, 0)
  is(not up() and world.w._cellsTile == nil, "and is not made there")
  is(run(world, 60, nil, up) ~= nil, "but back in the zone")
end)

scenario("another language", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  world.w.i18n = { t = function(key) return key == "widgets.dashboard.cells_unclear" and "Zellenzahl unklar" or nil end }
  run(world, 40)
  local other = 0
  for _, text in ipairs(texts(Stubs.lvgl.trees, {}, {})) do if string.find(text, "Zellenzahl", 1, true) then other = other + 1 end end
  is(not up() and other == 1, "made anew in it", other)
end)

scenario("its file does not load", function(is)
  local world = newWorld({ cv = LIHV })
  local real = _G.loadScript
  local asked = 0
  local print = _G.print
  _G.print = function() end
  _G.loadScript = function(path, ...)
    if string.find(path, "cells_notice", 1, true) then asked = asked + 1 return nil, "no file" end
    return real(path, ...)
  end
  run(world, PASSES)
  local again = clears(60, world)
  _G.loadScript, _G.print = real, print
  is(world.w.state.packNotFull ~= nil and not up(), "nothing is said, and nothing raises", world.w.state.packNotFull)
  is(asked >= 1 and asked <= 8, "it is not looked for on every pass", asked)
  is(again == 0, "nor is the scene built again and again", again)
end)

scenario("another zone size", function(is)
  local world = newWorld({ cv = LIHV })
  is(run(world, PASSES, nil, up) ~= nil, "it stands (control)")
  world.w.zone.w, world.w.zone.h = 390, 222
  world.w.built = false
  run(world, 40)
  local tile = world.w._cellsTile
  is(shown() == 1 and tile ~= nil and tile.w == 390, "made anew for it", tile and tile.w)
end)

scenario("no room", function(is)
  local world = newWorld({ cv = LIHV, w = 60, h = 20 })
  run(world, PASSES)
  is(not up() and world.w.state.cellsUnclear == true, "a zone too small for the text has none, and nothing raises",
    world.w.state.cellsUnclear)
  is(world.w.built == true, "the scene is up", world.w.built)
end)

FC.dynamicReply = nil
Stubs.releaseCard()

-- The rule over every pack at the default 3.30 to 4.30 V, in hundredths of a volt per cell, against the
-- count the flight controller takes. This is the table of docs/dashboard/themes.md.
do
  local PackCells = assert(loadfile(root .. "/src/rfsuite/lib/pack_cells.lua"))()
  local config = { vbatmaxcellvoltage = 430 }
  local OVER = "431-440"
  for cells, want in ipairs({ "", "", "440-440", "330-330 " .. OVER, "345-352 " .. OVER, "359-366 " .. OVER, "369-377 " .. OVER,
      "330-330 377-385 " .. OVER, "335-342 383-391", "345-352 " .. OVER, "391-400", "359-366" }) do
    local spans, from, last = {}, nil, nil
    for cell = 330, 446 do
      local cv = cells * cell
      -- Without the settling the test above has: this is the reading the count was taken on.
      if type(PackCells.unclear) == "function" and cv > 600 and PackCells.unclear(boardCount(cv, 330, 430), cv / 100, config) then
        from, last = from or cell, cell
      elseif from then
        spans[#spans + 1], from = from .. "-" .. last, nil
      end
    end
    if from then spans[#spans + 1] = from .. "-" .. last end
    local got = table.concat(spans, " ")
    expect(got == want, "sweep " .. cells .. "S", got)
  end
  expect(type(PackCells.unclear) == "function" and not PackCells.unclear(4, 17.65, { vbatmaxcellvoltage = 440 }),
    "a full pack at a highest cell voltage of 4.40 V that reads a little more is not doubted")
  expect(type(PackCells.unclear) == "function" and not PackCells.unclear(6, 25.81, config),
    "a count is not doubted for its own range, where the reading has risen a little since")
end

-- Does the text fit, in English and in German? ------------------------------------------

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

local function translator(language)
  local strings = assert(loadfile(root .. "/src/rfsuite/i18n/" .. language .. ".lua"))()
  return function(key)
    local node = strings
    for part in string.gmatch(key, "[^.]+") do node = node[part] end
    return assert(node, key)
  end
end

-- The radio's instruction limit in the middle of the verdict, at each of its instructions once: the next
-- pass goes on with what stands, raises nothing and judges the pack. Armed by then, there is no verdict.
scenario("the verdict stopped", function(is)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local PackCells = _G.rfsuite.require("lib/pack_cells.lua")
  local config = { batteryCellCount = 0, vbatmaxcellvoltage = 4.3, vbatfullcellvoltage = 4.1 }
  _G.rfsuite.session = { batteryConfig = config, battery_config = config }
  local state = { voltage = 23.4, batteryCellCount = 6, batteryCellSource = "sensor", armed = false, armedSeen = true }
  local stops, raised, unjudged, half, left, doubted = 0, nil, 0, 0, 0, 0
  -- Judged at a voltage that is in doubt, 26.1 V for 7 cells, and stopped; the next reading, 25.5 V, is in none.
  local doubtful = { voltage = 26.1, batteryCellCount = 7, batteryCellSource = "sensor", armed = false, armedSeen = true }
  local settled = { voltage = 25.5, batteryCellCount = 7, batteryCellSource = "sensor", armed = false, armedSeen = true }
  for at = 1, 2000 do
    local memo, count, stopped = {}, 0, false
    local co = coroutine.create(function() return Audio.packNotFull(doubtful, memo, {}) end)
    debug.sethook(co, function()
      count = count + 1
      if count == at then stopped = true; error("CPU limit", 0) end
    end, "", 1)
    coroutine.resume(co)
    if not stopped then break end
    if memo.packJudged ~= true then
      -- Armed before it is judged again, and read disarmed once more behind the landing.
      local flown = {}
      for k, v in pairs(memo) do flown[k] = v end
      _G.rfsuite.session.armedOnLink = true
      Audio.packNotFull(settled, flown, {})
      _G.rfsuite.session.armedOnLink = nil
      if PackCells.unclearNow(settled, flown) then doubted = doubted + 1 end
      PackCells.unclearNow(settled, memo)
      Audio.packNotFull(settled, memo, {})
      if PackCells.unclearNow(settled, memo) then doubted = doubted + 1 end
    end
  end
  for at = 1, 2000 do
    local memo, count, stopped = {}, 0, false
    local co = coroutine.create(function() return Audio.packNotFull(state, memo, {}) end)
    debug.sethook(co, function()
      count = count + 1
      if count == at then stopped = true; error("CPU limit", 0) end
    end, "", 1)
    coroutine.resume(co)
    if not stopped then break end
    stops = stops + 1
    local ok, err = pcall(PackCells.unclearNow, state, memo)
    if not ok then raised = raised or (at .. ": " .. tostring(err)) end
    if memo.packNotFull ~= nil and memo.packJudged ~= true then
      half = half + 1
      local armed = {}
      for k, v in pairs(memo) do armed[k] = v end
      local flying = { voltage = 22.8, batteryCellCount = 6, batteryCellSource = "sensor", armed = true, armedSeen = true }
      -- The armed pass can be stopped as well, at each of its instructions; the last time it is not.
      for again = 1, 200 do
        local copy, n, cut = {}, 0, false
        for k, v in pairs(armed) do copy[k] = v end
        local flight = coroutine.create(function() return Audio.packNotFull(flying, copy, {}) end)
        debug.sethook(flight, function()
          n = n + 1
          if n == again then cut = true; error("CPU limit", 0) end
        end, "", 1)
        local ran = coroutine.resume(flight)
        if not ran and not cut then left = left + 1 end
        if Audio.packNotFull(flying, copy, {}) ~= nil or Audio.packVerdict(copy) ~= nil then left = left + 1 end
        if not cut then break end
      end
    end
    if Audio.packNotFull(state, memo, {}) ~= true or memo.packCells ~= 6 or memo.packVoltage ~= 23.4 then unjudged = unjudged + 1 end
  end
  is(stops > 50, "stopped at every instruction (control)", stops)
  is(raised == nil, "the next pass raises nothing", raised)
  is(unjudged == 0, "and it has the whole verdict", unjudged)
  is(half > 0, "stopped with half a verdict (control)", half)
  is(doubted == 0, "no notice from a verdict that was stopped", doubted)
  is(left == 0, "half a verdict is none once the craft is armed", left)
end)

scenario("fit", function(is)
  local Notice = _G.rfsuite.require("widgets/dashboard/cells_notice.lua")
  for _, language in ipairs({ "en", "de" }) do
    local t = translator(language)
    -- screen, zone, the most rows it may take
    for _, zone in ipairs({
      { "std", 480, 272, 1 }, { "std", 480, 227, 1 }, { "std", 390, 222, 2 }, { "std", 225, 98, 2 },
      { "std", 480, 320, 1 }, { "std", 390, 270, 2 }, { "std", 225, 122, 2 },
      { "lrg", 800, 480, 1 }, { "lrg", 650, 400, 1 }, { "lrg", 380, 180, 2 },
    }) do
      set = Widths[zone[1]]
      local label = string.format("%s %s %dx%d", language, zone[1], zone[2], zone[3])
      local w = { zone = { w = zone[2], h = zone[3] }, i18n = { t = t }, preferences = {}, state = { cellsUnclear = true } }
      Notice.make(w)
      local nodes = w._cellsTile and w._cellsTile.nodes
      if nodes == nil then
        is(false, label .. " has a tile")
      else
        local card, rows, inside = nodes[1], 0, true
        for _, node in ipairs(nodes) do
          if node.type == "label" then
            rows = rows + 1
            inside = inside and width(node.text, node.font) <= node.w and node.y >= card.y and node.y + node.h <= card.y + card.h
          end
          inside = inside and node.x >= 0 and node.y >= 0 and node.x + node.w <= zone[2] and node.y + node.h <= zone[3]
        end
        is(inside, label .. " stays inside", rows .. " rows")
        is(rows <= zone[4], label .. " rows", rows .. ", font " .. tostring(NAMES[nodes[2].font]))
        is(zone[3] - card.y - card.h <= 8, label .. " at the lower edge", card.y + card.h)
        is(card.h <= zone[3] * 0.45, label .. " covers no more than it has to", card.h .. " of " .. zone[3])
      end
    end
  end
end)

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
