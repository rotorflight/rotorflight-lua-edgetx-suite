-- The flight's summary comes up behind a flight in which the link was lost and came back. Offline:
--
--   lua5.3 bin/dashboard/verify_summary_after_link_loss.lua [--verbose]
--
-- Nothing is asked of an armed craft, so after a loss in flight the flight controller's version and id
-- are read again only behind the disarm. The dashboard then finds a flight controller where it had none,
-- which is how a new connection looks too, and used to forget the flight that had just landed.
--
-- The dashboard's real runtime and the MSP runtime run in the accounting world (bin/accounting/stubs)
-- against its scripted flight controller. What counts is the page that is drawn, not the phase alone.
--
-- What is checked:
--   landing    link away 0.5, 1, 3 and 6 s in flight, at full screen and in the zone: the summary is drawn
--              where the link stays and where it goes 0.5 or 1.2 s behind the disarm, as without a loss, with
--              the length and the highest value of the whole flight, one disarm in the history, its time and
--              its voltage;
--   inside     the link goes in the middle of a call, behind each of the looks the suite takes at it there, from
--              the third to the sixth call behind the disarm: the summary comes. Another flight controller at the
--              same places: no summary while its link is up, and a fresh start when it is back;
--   no answer  the same flight controller comes back once more and gives no id: a fresh start within seconds;
--   pace       the same with calls 0.2, 0.3 and 0.6 s apart;
--   long       a minute and a half flown on behind the loss;
--   twice      two losses in one flight, also with the second one before the first is settled;
--   late       the version, or the id, is answered late: the summary comes, and no page of the time before
--              the flight is drawn on the way;
--   again      armed again before the id is answered: the first summary goes, the next flight has the waiting
--              screen, as every model armed before its id is read, and ends on its own summary;
--   behind     the dashboard reads the disarm only after the flight controller is found again;
--   off screen the landing falls into the time another screen of the radio is up;
--   own theme  a model with a theme of its own gets the summary in that one;
--   other      another flight controller that comes back armed is told by its id: its landing does not draw the
--              summary, and neither does one that gives no id. The reset it makes up for is made again where a
--              pass was stopped inside it;
--   log        "the session is kept" is logged once, and only once the id says so. The history has an entry for the
--              loss and one for the return, as for any other;
--   ground     behind such a flight the link is lost on the ground: the summary stands while it is away, and
--              what comes back, the same flight controller or another, starts afresh.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_summary_after_link_loss.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    line = string.gsub(line, "\r", "")
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

local MSP_API_VERSION, MSP_UID = 1, 160
local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0,
}
local PEAK = 41 -- the current drawn once, before the link is lost
local LANDED = 22.9 -- the pack's voltage at the landing

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail and ("  (" .. detail .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

-- One radio with its dashboard. `board` picks the id the flight controller gives, `silent` the commands it
-- does not answer.
local w

local function session() return _G.rfsuite.session end

local function pass()
  for _ = 1, w.pace do Stubs.tick() end
  w.count = w.count + 1
  if w.offScreen then
    w.widget.background(w.widget)
    return
  end
  w.widget.refresh(w.widget, w.event, nil)
  local page = w.widget._treeKind and string.match(tostring(w.widget._treeKey), "|?(%a+flight)|") or nil
  -- A theme with one screen for the ground and the flight (`inflightStays`) keeps the ground's name in the key. It is the flight's
  -- page from the start of a flight until another one is built, and the ground's again wherever the phase is `preflight`.
  local stays = type(w.widget.themeStateKeys) == "table" and w.widget.themeStateKeys.inflight == "preflight"
  if page == "preflight" and stays then
    if w.widget.flightMode == "inflight" then w.flightKey = w.widget._treeKey end
    if w.widget.flightMode == "preflight" then w.flightKey = nil end
    if w.flightKey == w.widget._treeKey then page = "inflight" end
  end
  if w.widget.built then w.page = page or w.widget._treeKind end
  w.drawn[w.page or "nothing"] = true
end

-- `seconds` of passes at the world's pace.
local function run(seconds)
  for _ = 1, math.ceil(seconds * 10 / w.pace) do pass() end
end

local function world(opts)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  w = { linkUp = true, count = 0, backAt = -100, board = 0, silent = {}, pace = 1, drawn = {}, looks = 0,
    event = opts.surface ~= "zone" and 0 or nil }
  FC.dynamicReply = function(cmd)
    local reply = FC.replies[cmd]
    if cmd ~= MSP_UID or w.board == 0 or reply == nil then return reply end
    local other = {}
    for i = 1, #reply do other[i] = reply[i] end
    other[1] = (other[1] + w.board) & 0xFF
    return other
  end
  local push, swallow = Stubs.onPush, false
  Stubs.onPush = function(frameType, payload)
    if not w.linkUp then return true end
    local status = payload[3] or 0
    if (status & 0x10) ~= 0 then
      local at = ((status >> 5) & 0x03) == 3 and 4 or 5
      swallow = w.silent[(payload[at] or 0) | ((payload[at + 1] or 0) << 8)] == true
    end
    if swallow then return true end
    return push(frameType, payload)
  end
  -- `goneBehind`: the link goes behind that look of the running call.
  _G.getRSSI = function()
    w.looks = w.looks + 1
    if w.goneBehind and w.looks > w.goneBehind then w.linkUp = false end
    return w.linkUp and 90 or 0, 45, 42
  end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    if Stubs.sensors[name] ~= nil and not w.linkUp then return 0 end
    return stubValue(name)
  end
  -- Every row is an old one until it is received again, two passes behind the link.
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil then return nil end
    local current = w.linkUp and w.count - w.backAt >= 2
    return value, current, current
  end
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  if opts.modelTheme then
    -- In the model's own file, for the id the scripted flight controller gives.
    local id = _G.rfsuite.require("tasks/msp/api/uid.lua").parse(FC.replies[MSP_UID]).mcuId
    assert(_G.rfsuite.require("lib/model_preferences.lua").saveByMcuId(id,
      { dashboard = { overrides = true, model_theme_preflight = opts.modelTheme } }))
  end
  w.widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  w.widget.preferences = w.widget.preferences or {}
  w.widget.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  for _ = 1, 900 do
    if w.widget.connectionReady and w.widget.built and w.widget.state.fblConnected then break end
    pass()
  end
  run(6)
  w.pace = opts.pace or 1
end

-- `peak`: the current drawn once, before anything happens to the link.
local function takeOff(peak)
  w.peak, w.armedAt = peak or PEAK, w.count
  Stubs.sensors["Gov"], Stubs.sensors["ARM"] = 2, 1
  run(2)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Curr"] = 4, 50, w.peak
  run(4)
  Stubs.sensors["Curr"] = 20
  run(4)
end

local function down() w.linkUp = false end
local function up() w.linkUp, w.backAt = true, w.count + 1 end
local function lose(seconds)
  down()
  run(seconds)
  up()
end

-- `last`: run right before the disarm.
local function land(last)
  -- The pack is down to the landing voltage only now, so the summary cannot have it from before.
  Stubs.sensors["Vbat"] = LANDED
  run(1.8)
  if last then last() end
  w.flown = (w.count - w.armedAt) * w.pace / 10
  w.drawn, w.landedAt = {}, _G.getTime() / 100
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Curr"] = 0, 0, 0, 0
end

local function disarms()
  local n = 0
  for _, entry in pairs(w.widget.state.eventLog or {}) do
    if type(entry) == "table" and entry.kind == "disarmed" then n = n + 1 end
  end
  return n
end

-- What the widget logs from here on.
local function logged()
  local lines, log = {}, _G.rfsuite.require("lib/log.lua")
  local emit, emitf = log.emit, log.emitf
  log.emit = function(tag, msg, ...) lines[#lines + 1] = tostring(msg) return emit(tag, msg, ...) end
  log.emitf = function(tag, level, fmt, ...) lines[#lines + 1] = string.format(fmt, ...) return emitf(tag, level, fmt, ...) end
  return function(text)
    local n = 0
    for _, line in ipairs(lines) do if string.find(line, text, 1, true) then n = n + 1 end end
    return n
  end
end

local function pages()
  local names = {}
  for name in pairs(w.drawn) do names[#names + 1] = name end
  table.sort(names)
  return tostring(w.widget.flightMode) .. ", drawn: " .. table.concat(names, " ")
end

local function summary(tag, count)
  local state = w.widget.state
  check(w.widget.built == true and w.page == "postflight", tag .. ": the summary is drawn", pages())
  check(not w.drawn.preflight and not w.drawn.standby, tag .. ": no page of a new connection on the way", pages())
  local last = state.flight and state.flight.last or {}
  -- With calls half a second and more apart the flight clock falls behind, without a loss as well: 8.5 of 10 s at
  -- 0.5 s, 8.8 of 10.8 s at 0.6 s.
  local slack = w.pace < 5 and 1.5 or w.flown * 0.2
  check(last.maxCurrent == w.peak and math.abs((tonumber(state.lastFlightSeconds) or 0) - w.flown) < slack,
    tag .. ": with the whole flight's values", string.format("%s A of %s, %s s of %.1f", tostring(last.maxCurrent),
    tostring(w.peak), tostring(state.lastFlightSeconds), w.flown))
  check((tonumber(state.lastDisarmAt) or 0) > w.landedAt and state.lastFlightEndingVoltage == LANDED and disarms() == (count or 1),
    tag .. ": landed once", string.format("at %s, %s V, %d disarms", tostring(state.lastDisarmAt),
    tostring(state.lastFlightEndingVoltage), disarms()))
end

local function afresh(tag)
  local state = w.widget.state
  check(w.widget.built == true and w.page == "preflight" and w.widget.flightMode == "preflight"
    and state.hadInflightFlight ~= true, tag .. ": starts afresh", pages())
end

local function landing(surface, pace, loss, goes, flown)
  local tag = string.format("%s, calls %.1f s apart, link away %.1f s, flown on %d s, %s", surface, pace / 10, loss,
    flown or 8, goes and string.format("gone %.1f s behind the disarm", goes) or "stays")
  world({ surface = surface, pace = pace })
  takeOff()
  if loss > 0 then
    lose(loss)
    run(flown or 8)
  end
  check(w.widget.flightMode == "inflight" and w.page == "inflight", tag .. ": in flight", pages())
  land()
  if goes then
    run(goes)
    down()
  end
  run(15)
  summary(tag)
end

-- One call in which the link goes behind look `n`; answers whether the dashboard asked in that same call if the
-- flight went on, with the loss seen, not worked off yet and the id still owed, and whether the call took fewer
-- looks than that.
local function goneInside(n)
  local runtime = _G.rfsuite.require("tasks/msp/runtime.lua")
  local ask, asked = runtime.flightWentOn, false
  runtime.flightWentOn = function()
    local link = runtime.getState().link
    if link.cleaned ~= true and runtime.isFblConnected() and link.before and link.before.flight and link.before.id == nil then
      asked = true
    end
    return ask()
  end
  w.looks, w.goneBehind = 0, n
  pass()
  local looks = w.looks
  w.goneBehind = nil
  runtime.flightWentOn = ask
  down()
  return asked, n >= looks
end

for _, loss in ipairs({ 1, 3 }) do
  local places, askedInside = 0, 0
  for call = 3, 6 do
    local n, last = 0, false
    while not last do
      local asked
      world({})
      takeOff()
      lose(loss)
      run(8)
      land()
      for _ = 1, call - 1 do pass() end
      asked, last = goneInside(n)
      run(5)
      places, askedInside = places + 1, askedInside + (asked and 1 or 0)
      summary(string.format("away %d s, the link goes in call %d behind look %d", loss, call, n))
      n = n + 1
    end
  end
  check(askedInside >= 3, string.format("away %d s: asked with the link lost in the middle of the call and the id owed", loss),
    string.format("%d of %d places", askedInside, places))
end

for call = 2, 6 do
  local n, last = 0, false
  while not last do
    local tag = string.format("another flight controller, its link goes in call %d behind look %d", call, n)
    world({})
    takeOff()
    local id = session().mcu_id
    down()
    run(3)
    w.board = 7
    up()
    run(8)
    land()
    for _ = 1, call - 1 do pass() end
    local _
    _, last = goneInside(n)
    check(not w.drawn.postflight, tag .. ": no summary with its link up", pages())
    run(5)
    up()
    run(12)
    check(session().mcu_id ~= nil and session().mcu_id ~= id, tag .. ": it is another one", tostring(session().mcu_id))
    afresh(tag)
    n = n + 1
  end
end

do
  world({})
  takeOff()
  lose(3)
  run(8)
  land()
  w.silent[MSP_UID] = true
  run(0.3)
  check(w.widget._flightIdOwed == true, "no answer: the id is owed when the link goes")
  down()
  run(5)
  summary("no answer, the link gone")
  up()
  run(5)
  check(w.widget.state.hadInflightFlight ~= true and w.widget.flightMode == "preflight" and w.page ~= "postflight",
    "no answer: a fresh start within seconds of the return", pages())
end

for _, surface in ipairs({ "full screen", "zone" }) do
  for _, loss in ipairs({ 0, 0.5, 1, 3, 6 }) do
    landing(surface, 1, loss, nil)
    landing(surface, 1, loss, 0.5)
    landing(surface, 1, loss, 1.2)
  end
end
for _, pace in ipairs({ 2, 3, 6 }) do
  landing("full screen", pace, 1.4, nil)
  landing("full screen", pace, 4.2, nil)
end

landing("full screen", 1, 1, nil, 90)
landing("full screen", 1, 3, 1.2, 90)

for _, between in ipairs({ 8, 0.1 }) do
  local tag = string.format("two losses, %.1f s between them", between)
  world({})
  takeOff()
  lose(1)
  run(between)
  lose(3)
  run(8)
  land()
  run(15)
  summary(tag)
end

for name, command in pairs({ version = MSP_API_VERSION, id = MSP_UID }) do
  world({})
  takeOff()
  lose(1)
  run(8)
  w.silent[command] = true
  land()
  run(1)
  check(w.widget.state.fblConnected == (name == "id") and session().mcu_id == nil and (w.widget._flightIdOwed == true) == (name == "id"),
    "the " .. name .. " answered late: it is still owed")
  w.silent[command] = nil
  run(20)
  summary("the " .. name .. " answered late")
end

do
  world({})
  takeOff()
  lose(1)
  run(8)
  -- The version late enough for the summary to stand before the edge, then the id not at all.
  w.silent[MSP_API_VERSION], w.silent[MSP_UID] = true, true
  land()
  run(6)
  check(w.page == "postflight", "armed again: the first summary is there", pages())
  w.silent[MSP_API_VERSION] = nil
  for _ = 1, 400 do
    if w.widget.state.fblConnected then break end
    pass()
  end
  check(w.widget._flightIdOwed == true, "armed again: the id is still owed")
  Stubs.sensors["Vbat"] = SENSORS["Vbat"]
  takeOff(33)
  check(w.widget.flightMode == "inflight" and w.page == "splash", "armed again: the first summary is gone in the next flight", pages())
  w.silent[MSP_UID] = nil
  land()
  run(20)
  summary("armed again", 2)
end

do
  world({})
  takeOff()
  lose(1)
  run(8)
  -- The dashboard takes a disarm ahead of its own read where the runtime's reading says so; without that it waits
  -- for the read, up to half a second.
  local runtime = _G.rfsuite.require("tasks/msp/runtime.lua")
  local reading = runtime.armedReading
  runtime.armedReading = function() return true, true end
  land(function()
    local readAt = w.widget._lastTelemetryReadAt
    for _ = 1, 20 do
      if w.widget._lastTelemetryReadAt ~= readAt then break end
      pass()
    end
  end)
  for _ = 1, 30 do
    if w.widget.state.fblConnected then break end
    pass()
  end
  check(w.widget.state.fblConnected == true and w.widget.state.armed == true,
    "the disarm read behind the return: the flight controller is there, the dashboard still holds the model as armed")
  runtime.armedReading = reading
  run(15)
  summary("the disarm read behind the return")
end

do
  world({})
  takeOff()
  lose(3)
  run(8)
  land()
  w.offScreen = true
  run(5)
  w.offScreen = nil
  run(5)
  summary("the landing off screen")
end

do
  world({ modelTheme = "system/urban" })
  takeOff()
  local before = tostring(w.widget.themePath)
  lose(3)
  run(8)
  land()
  local others = 0
  for _ = 1, 150 do
    pass()
    if not string.find(tostring(w.widget.themePath), "urban", 1, true) then others = others + 1 end
  end
  check(string.find(before, "urban", 1, true) ~= nil, "own theme: the model flies with it", before)
  check(others == 0, "own theme: no other theme on the way to the summary", tostring(others) .. " passes")
  summary("own theme")
end

for _, case in ipairs({ "another flight controller", "another one, a pass stopped inside the reset", "one that gives no id" }) do
  world({})
  takeOff()
  local id = session().mcu_id
  down()
  run(3)
  local another = case ~= "one that gives no id"
  if another then w.board = 7 else w.silent[MSP_UID] = true end
  up()
  run(8)
  local sensors, stopped, again = _G.rfsuite.require("lib/sensors.lua"), nil, 0
  local reset = sensors.reset
  if string.find(case, "stopped", 1, true) then
    w.silent[MSP_UID] = true
    sensors.reset = function()
      stopped = w.widget._flightIdOwed == true
      sensors.reset = function(reason)
        if reason == nil then again = again + 1 end
        return reset(reason)
      end
      error("stopped", 0)
    end
  end
  land()
  local lines = logged()
  for i = 1, 310 do
    if i == 11 and another then w.silent[MSP_UID] = nil end
    -- The stop leaves the widget as it stood; the next pass goes on from there.
    local ok, err = pcall(pass)
    if not ok and err ~= "stopped" then error(err, 0) end
  end
  check(string.find(case, "stopped", 1, true) == nil or (stopped == true and again == 1),
    case .. " comes back armed: the reset for the id was stopped, and made again once", tostring(again))
  local now = session().mcu_id
  check(type(id) == "string" and now ~= id and (now ~= nil) == another,
    case .. " comes back armed: it is not the one from before", tostring(id) .. ", " .. tostring(now))
  check(not w.drawn.postflight, case .. " comes back armed: no summary is drawn", pages())
  check(w.widget.state.hadInflightFlight ~= true and w.widget._flightIdOwed == nil,
    case .. " comes back armed: the flight before is forgotten", pages())
  check(w.widget.modelPreferences == session().modelPreferences and w.widget.state.lastDisarmAt == nil,
    case .. " comes back armed: the reset is whole")
  check(lines("nothing is reset before its id is read") == 1 and lines("the session is kept") == 0,
    case .. " comes back armed: not logged as a kept session", lines("the session is kept"))
end

do
  world({})
  takeOff()
  local before = #w.widget.state.eventLog
  lose(3)
  run(8)
  land()
  w.silent[MSP_UID] = true
  local lines = logged()
  run(1)
  check(w.widget._flightIdOwed == true and lines("the session is kept") == 0, "log: nothing is said to be kept before the id", lines("the session is kept"))
  w.silent[MSP_UID] = nil
  run(10)
  check(w.widget._flightIdOwed == nil and lines("the session is kept") == 1, "log: the session is kept, once", lines("the session is kept"))
  local kinds = {}
  for i = before + 1, #w.widget.state.eventLog do kinds[#kinds + 1] = w.widget.state.eventLog[i].kind end
  local history = table.concat(kinds, " ")
  local _, lost = string.gsub(history, "disconnected", "")
  local _, both = string.gsub(history, "connected", "")
  check(lost == 1 and both == 2, "log: the history has the loss and the return, once each", history)
end

for _, board in ipairs({ 0, 7 }) do
  local tag = "on the ground behind the flight, " .. (board == 0 and "the same flight controller" or "another flight controller")
  world({})
  takeOff()
  lose(1)
  run(8)
  land()
  run(10)
  local id = session().mcu_id
  down()
  run(10)
  check(w.page == "postflight", tag .. ": the summary stands while the link is away", pages())
  w.board = board
  up()
  run(30)
  check((session().mcu_id == id) == (board == 0) and session().mcu_id ~= nil, tag .. ": it is that one", tostring(session().mcu_id))
  afresh(tag)
end

Stubs.releaseCard()
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
