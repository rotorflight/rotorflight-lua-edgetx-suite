-- Whether a pack that is not full gets the right cell count, and the low-voltage alert the right line.
-- Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_board_cell_count.lua [--verbose]
--
-- The real dashboard runtime (and once the real tool) is driven against the flight controller stub, which
-- here is set to detect the cells itself and does so by the firmware's rule (rotorflight-firmware
-- src/main/sensors/battery.c, batteryUpdatePresence): the first count whose range between lowest and
-- highest cell voltage holds the pack voltage, 1 where none does, 0 without a pack, and never while armed.
-- It reports that count in MSP_BATTERY_STATE (command 130). The model has no cell count sensor unless a
-- case says so. The alert is the one of lib/audio.lua, on the count the dashboard found.
--
-- Exit status: 0 green, 1 failed expectations.

local verbose = arg[1] == "--verbose"
local ROOT = "."
local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()
local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local CMD_CONFIG, CMD_STATE = 32, 130

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. "  (" .. tostring(detail) .. ")") end
end

local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

-- The flight controller: `cv` the pack in hundredths of a volt, `count` what it has latched.
local w = nil
local AUTO = { 1, 2, 3, 4, 5, 6, 7, 8, 10, 12 }
local function boardCount(cv, min, max)
  for _, n in ipairs(AUTO) do
    if cv >= n * min and cv <= n * max then return n end
  end
  return 1
end
local function boardPass(armed)
  if armed then return end
  if w.cv < 300 or (w.cv > w.max and w.cv <= 600) then
    w.count = 0
  elseif w.count == 0 and w.cycle >= w.detectFrom then
    w.count = w.configured > 0 and w.configured or boardCount(w.cv, 330, w.max)
  end
end

local frameId = 0
local function pushFrame(armed)
  frameId = (frameId + 1) & 0xFF
  Stubs.pushFrame(0x88, { 0xEA, 0xC8, frameId, 0x10, 0x11, (w.cv >> 8) & 0xFF, w.cv & 0xFF, 0x12, 0x02, armed and 1 or 0 })
end

local function requestCommand(payload)
  local status = payload[3]
  if status == nil or (status & 0x10) == 0 then return nil end
  if ((status >> 5) & 0x03) == 3 then return (payload[4] or 0) | ((payload[5] or 0) << 8) end
  return (payload[5] or 0) | ((payload[6] or 0) << 8)
end

-- opts: max (highest cell voltage, hundredths), configured, sensor (a cell count sensor), silent (130 is
-- never answered), noCapacity (no battery capacity is set, so there is no fuel reading), detectFrom (the cycle from which the board counts), byte (answer this count instead).
local function newWorld(opts)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  if opts.tool then Stubs.installTool() end
  FC.loadReplies(API_DIR, API_FILES)
  frameId = 0
  w = { cycle = 0, cv = 0, count = 0, asked = {}, max = opts.max or 430, configured = opts.configured or 0,
    detectFrom = opts.detectFrom or 0, sensor = opts.sensor, silent = opts.silent, byte = opts.byte }

  local config = { table.unpack(FC.replies[CMD_CONFIG]) }
  config[3] = w.configured
  for i = 28, 33 do config[i] = w.configured end
  for i = 1, #config - 1 do
    -- 420 stands for the highest cell voltage only.
    if config[i] == 164 and config[i + 1] == 1 then config[i], config[i + 1] = w.max & 0xFF, w.max >> 8 end
  end
  if opts.noCapacity then
    -- 5000 mAh stands for a capacity only.
    for i = 1, #config - 1 do
      if config[i] == 5000 & 0xFF and config[i + 1] == 5000 >> 8 then config[i], config[i + 1] = 0, 0 end
    end
  end
  FC.dynamicReply = function(cmd)
    if cmd == CMD_CONFIG then return config end
    if cmd == CMD_STATE then
      local n = w.byte or w.count
      return { n == 0 and 3 or 0, n, 136, 19, 0, 0, w.cv & 0xFF, w.cv >> 8, 0, 0, 100, 0 }
    end
  end

  local publish = _G.setTelemetryValue
  local written = {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then
      Stubs.sensors[name] = value
      written[name] = true
    end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  _G.getSourceValue = function(name)
    local v = Stubs.sensors[name]
    if v == nil then return nil end
    return v, written[name] == true
  end
  w.forget = function() for k in pairs(written) do written[k] = nil end end
  w.current = function(name) written[name] = true end

  local fcPush = Stubs.onPush
  Stubs.onPush = function(frameType, payload)
    if (frameType == 0x7A or frameType == 0x7C) and requestCommand(payload) == CMD_STATE then
      w.asked[#w.asked + 1] = { cycle = w.cycle, armed = w.armed }
      if w.silent then return true end
    end
    return fcPush(frameType, payload)
  end
end

local function newWidget()
  local runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  return runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
end

-- One host pass, 0.1 s. `armed` nil is the link down.
local function pass(widget, armed)
  w.cycle = w.cycle + 1
  w.armed = armed == true
  Stubs.tick()
  boardPass(armed)
  if w.sensor then
    Stubs.sensors["Cel#"] = w.count
    w.current("Cel#")
  end
  local rssi = _G.getRSSI
  if armed ~= nil then pushFrame(armed) else _G.getRSSI = function() return 0, 45, 42 end end
  widget.background(widget)
  _G.getRSSI = rssi
end
local function passes(n, widget, armed)
  for _ = 1, n do pass(widget, armed) end
end

-- lib/audio.lua on the dashboard's voltage, count and source, with everything off but the alert; the
-- *Pack Not Full* verdict is taken either way.
local function newEars()
  return {
    preferences = { audio_events = {
      voltage_alert = true, governor_state = false, arming_flags = false, model_announcement = false,
      pid_profile = false, rate_profile = false, battery_profile = false, pack_not_full = false,
      main_power = false, smartfuel = false, initial_fuel = false,
    } },
    state = { armedSeen = true }, audioState = {},
  }
end
local OPTS = { log = function() end }
local function hear(ears, widget, armed)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  ears.state.voltage, ears.state.armed = w.cv / 100, armed
  ears.state.batteryCellCount, ears.state.batteryCellSource = widget.state.batteryCellCount, widget.state.batteryCellSource
  Audio.process(ears, OPTS)
  return Audio.packVerdict(ears.audioState)
end

-- Arms and lets the pack fall by 0.1 V a second until the alert is made: the pack voltage then, in volts.
local function alertAt(widget, ears)
  _G.__rfsuiteLastLowVoltageAt = nil
  for _ = 1, 40 do pass(widget, true) hear(ears, widget, true) end
  while w.cv > 300 do
    w.cv = w.cv - 1
    pass(widget, true)
    hear(ears, widget, true)
    if (tonumber(_G.__rfsuiteLastLowVoltageAt) or 0) > 0 then return w.cv / 100 end
  end
  return 0
end

local function guessOf(cv, max) return math.floor(cv / max + 0.5) end

-- A pack plugged in, connected for 40 s, flown until the alert.
local function flight(label, cells, perCell, opts, expect)
  opts = opts or {}
  newWorld(opts)
  local widget, ears = newWidget(), newEars()
  local plug = math.floor(cells * perCell * 100 + 0.5)
  w.cv = plug
  passes(380, widget, false)
  local verdict
  for _ = 1, 20 do
    pass(widget, false)
    verdict = hear(ears, widget, false)
  end
  local count, asked = widget.state.batteryCellCount, #w.asked
  local at = alertAt(widget, ears)
  label = string.format("%s: %dS at %.2f V", label, cells, perCell)
  local said = string.format("count %s from %s, verdict %s, alert at %.2f V = %.2f V per cell, %d asked",
    tostring(count), tostring(widget.state.batteryCellSource), tostring(verdict), at, at / cells, asked)
  check(count == expect.count, label .. ": count " .. expect.count, said)
  check(verdict == expect.notFull, label .. ": not-full verdict " .. tostring(expect.notFull), said)
  -- The line of that count, less the two seconds the alert waits under it.
  local line = expect.count * 3.5
  check(at <= line and at >= line - 0.25, label .. ": alert at the line of that count", said)
  -- Never later than the guess would have made it.
  check(at >= guessOf(plug, w.max) * 3.5 - 0.25, label .. ": alert not later than by the guess", said)
  if expect.asked then check(asked == expect.asked, label .. ": requests " .. expect.asked, said) end
  for _, a in ipairs(w.asked) do
    if a.armed then check(false, label .. ": asked while armed", said) break end
  end
  return widget, ears
end

-- What the issue is about, and full packs beside it.
flight("detected", 6, 3.90, {}, { count = 6, notFull = true, asked = 1 })
flight("detected", 12, 4.10, {}, { count = 12, notFull = false, asked = 1 })
flight("detected", 12, 3.80, {}, { count = 12, notFull = true, asked = 1 })
flight("detected", 6, 4.18, {}, { count = 6, notFull = false, asked = 1 })
flight("detected, 4.20 V highest", 6, 3.80, { max = 420 }, { count = 6, notFull = true, asked = 1 })
-- Known counts ask nothing.
flight("sensor", 6, 3.90, { sensor = true }, { count = 6, notFull = true, asked = 0 })
flight("configured", 6, 3.90, { configured = 6 }, { count = 6, notFull = true, asked = 0 })
-- The board counts a pack late: asked again until it has.
do
  local widget = flight("counted late", 6, 3.90, { detectFrom = 250 }, { count = 6, notFull = true })
  check(#w.asked >= 2 and #w.asked <= 8, "counted late: asked again, with growing pauses", #w.asked)
  check(widget.state.batteryCellSource == "board", "counted late: the source is the board", widget.state.batteryCellSource)
end
-- No answer, or 1 because the pack is above every range: as before, by the guess, and no verdict on it.
flight("not answered", 6, 3.90, { silent = true }, { count = 5 })
flight("above every range", 12, 4.35, {}, { count = 12 })
flight("a count of 1", 6, 3.90, { byte = 1 }, { count = 5 })

-- The same with the sensor, which reports that one cell: no cell has the voltage, so it is not taken. No request
-- for the count goes out either, since it is known what the flight controller would say.
flight("above every range, sensor", 12, 4.35, { sensor = true }, { count = 12, asked = 0 })
flight("above every range, sensor", 12, 4.31, { sensor = true }, { count = 12, asked = 0 })
flight("above every range, sensor", 2, 4.35, { sensor = true }, { count = 2, asked = 0 })
flight("above every range, sensor", 3, 4.35, { sensor = true }, { count = 3, asked = 0 })
-- Above 12S there is no count at all: an ordinary charged 13S and 14S.
flight("no such count, sensor", 14, 4.20, { sensor = true }, { count = 14, asked = 0 })
flight("no such count, sensor", 13, 4.20, { sensor = true }, { count = 13, asked = 0 })
flight("no such count, read", 14, 4.20, {}, { count = 14 })
-- One real cell is taken, and so is every count a pack can have.
flight("one cell, sensor", 1, 4.18, { sensor = true }, { count = 1, notFull = false, asked = 0 })
flight("one cell, sensor", 1, 4.35, { sensor = true, max = 440 }, { count = 1, notFull = false, asked = 0 })

-- Above its own range a pack lands in the next count's for the flight controller, and with a sensor just
-- the same: too many cells, so an early alert and no late one. 9 and 11 cells it does not know at all.
flight("too high", 6, 4.35, {}, { count = 7, notFull = true, asked = 1 })
flight("too high, sensor", 6, 4.35, { sensor = true }, { count = 7, notFull = true })
flight("too high", 9, 4.10, {}, { count = 10, notFull = true, asked = 1 })
-- A pack nearly empty lands in the count below, as by the guess.
flight("nearly empty", 6, 3.55, {}, { count = 5, notFull = false, asked = 1 })
do
  newWorld({})
  local widget, ears = newWidget(), newEars()
  w.cv = 630
  local verdict
  for _ = 1, 400 do pass(widget, false) verdict = hear(ears, widget, false) end
  check(widget.state.batteryCellSource == "voltage" and verdict == nil, "empty 2S, reported as one cell: not taken for a count, no verdict",
    tostring(widget.state.batteryCellCount) .. " " .. tostring(widget.state.batteryCellSource) .. " " .. tostring(verdict))
end
flight("too low", 9, 3.80, {}, { count = 8, notFull = false, asked = 1 })

-- The requests that are never answered grow apart, one at a time.
do
  newWorld({ silent = true })
  local widget = newWidget()
  w.cv = 2340
  passes(3000, widget, false)
  local grows, last = #w.asked >= 4, 0
  for i = 2, #w.asked do
    local gap = w.asked[i].cycle - w.asked[i - 1].cycle
    if gap + 2 < last then grows = false end
    last = gap
  end
  check(grows and #w.asked <= 12, "not answered: five minutes of growing pauses", #w.asked)
end

-- Armed with the request out: it goes with the arming, and is made again after the landing.
do
  newWorld({ silent = true })
  local widget = newWidget()
  w.cv = 2340
  while #w.asked == 0 and w.cycle < 600 do pass(widget, false) end
  w.silent = false
  passes(600, widget, true)
  check(#w.asked == 1 and widget.state.batteryCellCount == 5, "armed with the request out: none in the air", #w.asked)
  passes(100, widget, false)
  check(widget.state.batteryCellCount == 6, "armed with the request out: made again after the landing", widget.state.batteryCellCount)
end

-- Armed before the answer: the guess stands, no verdict in the air, and the landing brings the count.
do
  newWorld({ silent = true })
  local widget, ears = newWidget(), newEars()
  w.cv = 2340
  for _ = 1, 400 do pass(widget, false) hear(ears, widget, false) end
  w.silent = false
  local before, verdict = #w.asked, nil
  for _ = 1, 700 do pass(widget, true) verdict = hear(ears, widget, true) end
  check(#w.asked == before and verdict == nil, "armed first: nothing asked in the air, no verdict", #w.asked - before)
  for _ = 1, 700 do pass(widget, false) verdict = hear(ears, widget, false) end
  check(widget.state.batteryCellCount == 6, "armed first: the landing brings the count", widget.state.batteryCellCount)
  check(verdict == nil, "armed first: no verdict on the flown pack", verdict)
end

-- The flight controller stays on through a pack change (a backup supply): each pack gets its own count.
do
  newWorld({})
  local widget = newWidget()
  for _, pack in ipairs({ { 6, 390 }, { 12, 395 }, { 8, 410 }, { 6, 410 }, { 5, 395 }, { 6, 380 } }) do
    w.cv = 0
    passes(50, widget, false)
    w.cv = pack[1] * pack[2]
    passes(w.cycle < 100 and 400 or 100, widget, false)
    check(widget.state.batteryCellCount == pack[1] and widget.state.batteryCellSource == "board",
      "pack change: " .. pack[1] .. "S", tostring(widget.state.batteryCellCount) .. " " .. tostring(widget.state.batteryCellSource))
  end
end

-- The link goes with the pack: the next pack is counted anew. Lost and back in flight, the count stays,
-- also under a sag that would make the guess another one.
do
  newWorld({})
  local widget = newWidget()
  w.cv = 12 * 395
  passes(400, widget, false)
  check(widget.state.batteryCellCount == 12, "next link: first pack 12S", widget.state.batteryCellCount)
  passes(60, widget, nil)
  w.forget()
  w.cv, w.count = 6 * 390, 0
  passes(400, widget, false)
  check(widget.state.batteryCellCount == 6, "next link: second pack 6S", widget.state.batteryCellCount)
  passes(100, widget, true)
  passes(40, widget, nil)
  w.forget()
  w.cv = 6 * 340
  local held = true
  for _ = 1, 200 do
    pass(widget, true)
    if _G.rfsuite.session.boardCells ~= 6 then held = false end
  end
  check(held and widget.state.batteryCellCount == 6, "link back in flight: the count stays", widget.state.batteryCellCount)
  -- Back armed on a link that is a new session: no count in the air, the guess, and no request.
  local before = #w.asked
  passes(60, widget, false)
  passes(60, widget, nil)
  w.forget()
  w.cv = 6 * 370
  passes(200, widget, true)
  check(widget.state.batteryCellCount == guessOf(w.cv, w.max) and #w.asked == before,
    "new link while armed: the guess, nothing asked", widget.state.batteryCellCount)
end

-- What is left on the meter once the pack is off -- 5 V, which the flight controller takes for no pack --
-- and a pack changed while no pass ran at all: the old count does not stand for the new pack.
do
  newWorld({})
  local widget = newWidget()
  w.cv = 12 * 395
  passes(400, widget, false)
  w.cv = 500
  passes(50, widget, false)
  w.cv = 6 * 390
  passes(100, widget, false)
  check(widget.state.batteryCellCount == 6 and widget.state.batteryCellSource == "board", "5 V left on the meter: 12S to 6S",
    widget.state.batteryCellCount)
  w.cv, w.count = 12 * 395, 12
  passes(100, widget, false)
  w.cv, w.count = 6 * 390, 6
  passes(100, widget, false)
  check(widget.state.batteryCellCount == 6 and widget.state.batteryCellSource == "board", "changed unseen: 12S to 6S",
    widget.state.batteryCellCount)
end

-- The flight controller restarts without the link going down for long, and counts again: the connect
-- tasks run again then, and so does this read. 6S at 4.35 V is 7 cells for it at 4.30 V highest, 6 at 4.40 V.
do
  newWorld({})
  local widget = newWidget()
  w.cv = 6 * 435
  passes(400, widget, false)
  check(widget.state.batteryCellCount == 7, "restart: 7 before (control, the flight controller's own count)", widget.state.batteryCellCount)
  w.max, w.count = 440, 0
  _G.rfsuite.require("tasks/events/runtime.lua").rerunOnconnect()
  passes(400, widget, false)
  check(widget.state.batteryCellCount == 6, "restart: counted again", widget.state.batteryCellCount)
end

-- Another battery profile: the flight controller counts again by that profile's cell voltages.
do
  newWorld({})
  local widget = newWidget()
  w.cv = 6 * 435
  Stubs.sensors["BAT#"] = 1
  w.current("BAT#")
  passes(400, widget, false)
  check(widget.state.batteryCellCount == 7 and #w.asked == 1, "profile: 7 before (control)", widget.state.batteryCellCount)
  w.max, w.count = 440, 0
  Stubs.sensors["BAT#"] = 2
  passes(200, widget, false)
  check(widget.state.batteryCellCount == 6 and #w.asked == 2, "profile: counted again",
    widget.state.batteryCellCount .. ", " .. #w.asked .. " asked")
end

-- The verdict belongs to the pack as it was plugged in: a link lost and back in flight takes none.
for _, case in ipairs({ {}, { sensor = true }, { configured = 6 } }) do
  newWorld(case)
  local widget, ears = newWidget(), newEars()
  w.cv = 2500
  local verdict
  for _ = 1, 400 do pass(widget, false) verdict = hear(ears, widget, false) end
  check(verdict == false, "verdict: full before the flight (control)", verdict)
  for _ = 1, 50 do pass(widget, true) hear(ears, widget, true) end
  w.cv = 2100
  _G.rfsuite.require("lib/audio.lua").resetConnectionState(ears.audioState)
  for _ = 1, 100 do pass(widget, true) verdict = hear(ears, widget, true) end
  check(verdict == nil, "verdict: none in the air, " .. (case.sensor and "sensor" or case.configured and "configured" or "read"), verdict)
end

-- And none of the flown pack after the landing, as the dashboard itself says it: armed before the battery
-- configuration was read, before the connect tasks were through, on a later link, and a link lost and back
-- in flight just ahead of the landing.
for _, sensor in ipairs({ true, false }) do
  for _, case in ipairs({ { "armed at once", 0 }, { "armed at 1.5 s", 15 }, { "armed while the tasks run", 30 }, { "second link", 20, true },
      { "link back in flight", 400, false, true } }) do
    newWorld({ sensor = sensor })
    local widget = newWidget()
    local name = case[1] .. (sensor and ", sensor" or ", read")
    w.cv = 6 * 418
    if case[3] then
      passes(400, widget, false)
      check(widget.state.packNotFull == false, "after the landing, " .. name .. ": the first pack is full (control)", widget.state.packNotFull)
      passes(60, widget, nil)
      w.forget()
    end
    passes(case[2], widget, false)
    if case[4] then
      passes(100, widget, true)
      passes(40, widget, nil)
      w.forget()
    end
    for _ = 1, case[4] and 10 or 200 do
      w.cv = math.max(6 * 370, w.cv - 5)
      pass(widget, true)
    end
    w.cv = 6 * 370
    passes(600, widget, false)
    check(widget.state.packNotFull == nil or (case[4] and widget.state.packNotFull == false),
      "after the landing, " .. name .. ": no verdict on the flown pack", widget.state.packNotFull)
  end
end

-- A flight that ended with the link, and the next pack on the next link: that one is judged, although the
-- radio still holds the arm state of the flight when the link comes back.
do
  newWorld({ sensor = true })
  local widget = newWidget()
  w.cv = 6 * 418
  passes(400, widget, false)
  passes(100, widget, true)
  passes(60, widget, nil)
  w.forget()
  w.cv, w.count = 6 * 380, 0
  passes(600, widget, false)
  check(widget.state.packNotFull == true, "next pack after a flight that ended with the link: judged", widget.state.packNotFull)
end

-- The helper by itself: over every pack, voltage and range, a count it takes from the flight controller is
-- never under the guess, so the alert never comes later for it.
do
  local chunk = loadfile(ROOT .. "/src/rfsuite/lib/pack_cells.lua")
  local ok, seen, refused, lower = chunk ~= nil, 0, 0, 0
  if chunk then
    local PackCells = chunk()
    for _, max in ipairs({ 410, 420, 430, 435, 440 }) do
      for cells = 1, 14 do
        for cell = 330, 440, 5 do
          local cv = cells * cell
          _G.rfsuite = { session = { battery_config = { batteryCellCount = 0, vbatmaxcellvoltage = max } } }
          local master = PackCells.guess(cv / 100, _G.rfsuite.session.battery_config)
          _G.rfsuite.session.boardCells = boardCount(cv, 330, max)
          local count, source = PackCells.resolve(nil, cv / 100, 0, nil, false)
          seen = seen + 1
          if source ~= "board" then refused = refused + 1 end
          if count < master then lower = lower + 1 end
        end
      end
    end
    ok = lower == 0 and refused > 0 and refused < seen
  end
  check(ok, "sweep: never under the guess", string.format("%d cases, %d refused, %d lower", seen, refused, lower))
end

-- The one cell of a sensor that means "no count fits" stays aside while the voltage reads nothing, or what a
-- backup supply leaves, for a moment in flight: the count held stands, and the alert comes at its line.
for _, volts in ipairs({ 0, 250, 400, 520 }) do
  newWorld({ sensor = true })
  local widget, ears = newWidget(), newEars()
  w.cv = 12 * 435
  for _ = 1, 400 do pass(widget, false) hear(ears, widget, false) end
  for _ = 1, 40 do pass(widget, true) hear(ears, widget, true) end
  local moved
  for _, level in ipairs({ 370, 390 }) do
    w.cv = volts
    for _ = 1, 10 do pass(widget, true) if widget.state.batteryCellCount ~= 12 then moved = widget.state.batteryCellCount end end
    w.cv = 12 * level
    for _ = 1, 20 do pass(widget, true) if widget.state.batteryCellCount ~= 12 then moved = widget.state.batteryCellCount end end
  end
  check(moved == nil, string.format("a moment at %.2f V in flight: the count stands", volts / 100), moved)
  local at = alertAt(widget, ears)
  check(at <= 42 and at >= 41.7, string.format("a moment at %.2f V in flight: the alert at its line", volts / 100), at)
end
-- One real cell keeps its count through the same.
do
  newWorld({ sensor = true })
  local widget = newWidget()
  w.cv = 410
  passes(400, widget, false)
  passes(40, widget, true)
  w.cv = 0
  passes(10, widget, true)
  w.cv = 380
  passes(20, widget, true)
  check(widget.state.batteryCellCount == 1 and widget.state.batteryCellSource == "sensor", "one cell, a moment without a voltage",
    tostring(widget.state.batteryCellCount) .. " " .. tostring(widget.state.batteryCellSource))
end
-- A pack changed with the link up, the next one reported as one cell: the last one's count does not stand for it.
for _, case in ipairs({ { 3, 410, 2, 435, 2 }, { 5, 410, 3, 435, 3 }, { 6, 410, 12, 435, 12 }, { 12, 410, 1, 410, 1 }, { 1, 410, 12, 435, 12 },
    { 12, 435, 6, 410, 6 }, { 12, 435, 14, 420, 14 } }) do
  newWorld({ sensor = true })
  local widget = newWidget()
  w.cv = case[1] * case[2]
  passes(400, widget, false)
  w.cv = 0
  passes(50, widget, false)
  w.cv = case[3] * case[4]
  passes(60, widget, false)
  check(widget.state.batteryCellCount == case[5], string.format("sensor, link up: %dS to %dS at %.2f V", case[1], case[3], case[4] / 100),
    widget.state.batteryCellCount)
end
-- The dashboard does not wait after the connect for a sensor that has answered: not where the one cell was read
-- before a voltage was, and not after another pack.
do
  local function ready(before, late)
    newWorld({ sensor = true })
    local widget = newWidget()
    if before then
      w.cv = before
      passes(400, widget, false)
      passes(60, widget, nil)
      w.forget()
      w.count = 0
    end
    w.cv = 12 * 435
    local first = w.cycle
    if late then w.count, w.cv = 1, 0 passes(late, widget, false) w.count, w.cv = 1, 12 * 435 end
    while not widget.connectionReady and w.cycle - first < 600 do pass(widget, false) end
    local readyAt = w.cycle
    while (widget._voltageBoundsPending or widget.state.batteryCellCount ~= 12) and w.cycle - readyAt < 200 do pass(widget, false) end
    return w.cycle - readyAt, widget
  end
  for _, case in ipairs({ { "at first" }, { "after a 6S", 6 * 410 }, { "after a 12S told as one cell", 12 * 435 }, { "voltage late", nil, 30 } }) do
    local waited, widget = ready(case[2], case[3])
    check(waited <= 5 and widget.state.cellSensorCount == nil, "one cell from the sensor, " .. case[1] .. ": no wait for the sensor",
      waited .. " passes, last from the sensor " .. tostring(widget.state.cellSensorCount))
  end
end

-- The sensor's count is thrown away only where no cell can have the voltage it leaves.
do
  local chunk = loadfile(ROOT .. "/src/rfsuite/lib/pack_cells.lua")
  local kept, thrown, wrong = 0, 0, {}
  if chunk then
    local PackCells = chunk()
    for _, max in ipairs({ 365, 420, 430, 440, 500 }) do
      _G.rfsuite = { session = { battery_config = { batteryCellCount = 0, vbatmaxcellvoltage = max } } }
      for cells = 1, 14 do
        for cell = 200, 520, 5 do
          local volts = cells * cell / 100
          for sensed = 1, 14 do
            local count, source = PackCells.resolve(sensed, volts, 0, nil, false)
            local possible = volts <= sensed * math.max(4.5, max / 100) + 1e-9
            -- One cell also needs the voltage of a pack: without one it is no count yet.
            if sensed == 1 then possible = volts >= 3 and volts <= max / 100 + 1e-9 end
            if source == "sensor" then kept = kept + 1 else thrown = thrown + 1 end
            if (source == "sensor") ~= possible or source == "sensor" and count ~= sensed then
              wrong[#wrong + 1] = sensed .. " at " .. volts .. " V, highest " .. max
            end
          end
        end
      end
    end
    -- Without a voltage there is nothing to hold a count against, and one cell is not known yet.
    if select(2, PackCells.resolve(6, nil, 0, nil, false)) ~= "sensor" then wrong[#wrong + 1] = "no voltage" end
    if PackCells.resolve(1, nil, 0, nil, false) ~= 0 then wrong[#wrong + 1] = "no voltage, one cell" end
  end
  check(kept > 0 and thrown > 0 and #wrong == 0, "sensor sweep: only an impossible count is thrown away",
    string.format("%d kept, %d thrown away, %d wrong, first: %s", kept, thrown, #wrong, tostring(wrong[1])))
end

-- The tool: the same count and source from the same file.
do
  newWorld({ tool = true, noCapacity = true })
  local function find(fn, wanted, seen)
    seen = seen or {}
    if seen[fn] then return nil end
    seen[fn] = true
    for i = 1, 200 do
      local name, value = debug.getupvalue(fn, i)
      if not name then break end
      if name == wanted then return value end
      if type(value) == "function" then
        local found = find(value, wanted, seen)
        if found ~= nil then return found end
      end
    end
  end
  w.cv = 2340
  -- The tool reads its telemetry once a link quality and a pack voltage are there.
  Stubs.sensors.RQly, Stubs.sensors.Vbat = 100, w.cv / 100
  w.current("RQly")
  w.current("Vbat")
  local Home = assert(loadfile(ROOT .. "/src/rfsuite/ui/home.lua"))()
  Home.init({})
  local toolState
  local armed, linkUp = false, true
  local rssi = _G.getRSSI
  _G.getRSSI = function()
    if linkUp then return rssi() end
    return 0, 45, 42
  end
  local function run(cycles)
    for n = 1, cycles do
      w.cycle = w.cycle + 1
      -- The tool holds its background work back until its first screens are up, which nobody presses here.
      if n == 40 and not toolState then
        toolState = assert(find(Home.run, "state"), "the tool's state is missing")
        toolState.initialLoad = false
      end
      Stubs.tick()
      boardPass(armed)
      Stubs.sensors.Vbat = w.cv / 100
      if linkUp then pushFrame(armed) end
      Home.run(0)
    end
  end
  local function said()
    local ts = toolState.telemetryState
    return tostring(ts.batteryCellCount) .. " from " .. tostring(ts.batteryCellSource) .. ", " .. #w.asked .. " asked"
  end
  local function counted(n)
    local ts = toolState.telemetryState
    return ts.batteryCellCount == n and ts.batteryCellSource == "board"
  end
  run(700)
  check(counted(6), "tool: 6S at 3.90 V", said())
  -- Without a fuel reading the tool is not ready while the pack is off, and takes no reading then.
  w.cv = 0
  run(100)
  w.cv = 8 * 410
  run(300)
  check(counted(8), "tool: 6S to 8S with the link up", said())
  w.cv = 0
  run(100)
  w.cv = 6 * 410
  run(300)
  check(counted(6), "tool: 8S to 6S with the link up", said())
  -- A link quality of 0 for 0.6 s in flight: the count is not asked for in the air, so it must stay.
  w.cv = 6 * 390
  armed = true
  Stubs.sensors["ARM"] = 1
  run(50)
  check(toolState.telemetryState.armed == true, "tool: armed (control)", toolState.telemetryState.armed)
  Stubs.sensors.RQly = 0
  run(6)
  Stubs.sensors.RQly = 100
  run(100)
  check(counted(6), "tool: a short dropout in flight keeps the count", said())
  -- The next link after that flight, with the arm state from a sensor the radio decodes by itself: the tool
  -- is ready before the event runtime takes the link for up, and its pack is judged all the same.
  armed = false
  Stubs.sensors["ARM"] = 0
  run(50)
  linkUp, w.cv, w.count = false, 6 * 380, 0
  Stubs.sensors.RQly = 0
  w.forget()
  run(60)
  linkUp = true
  Stubs.sensors.RQly = 100
  w.current("ARM") w.current("RQly") w.current("Vbat")
  run(600)
  local Audio = _G.rfsuite.require("lib/audio.lua")
  check(Audio.packVerdict(toolState.audioState) == true, "tool: the pack after a flight is judged",
    tostring(Audio.packVerdict(toolState.audioState)) .. ", " .. said())
  _G.getRSSI = rssi
  -- A tool opened on a connected model keeps quiet about the pack it finds. Armed before a verdict, that is
  -- done with, and the next connection's pack is announced.
  local memo = { seedPackCheck = true }
  Audio.packNotFull({ armed = true, voltage = 23, batteryCellCount = 6 }, memo, {})
  check(memo.packJudged == true and memo.seedPackCheck == nil, "tool: armed first ends the quiet of a fresh tool", memo.seedPackCheck)
end

FC.dynamicReply = nil
Stubs.releaseCard()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
