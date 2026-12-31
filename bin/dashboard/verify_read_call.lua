-- The dashboard's telemetry read leaves a widget call that already carries another large piece of work to the next
-- one. Offline:
--
--   lua5.3 bin/dashboard/verify_read_call.lua
--   lua5.3 bin/dashboard/verify_read_call.lua --verbose
--
-- EdgeTX runs refresh() and then asks the functions of the standing scene, both on one instruction limit. A stop inside
-- refresh() is caught by the widget's own entry point; one behind it disables the widget until it is set up again. So
-- the call that is dangerous is the one that ends just below the limit, and while connecting that was the call which
-- took in an MSP answer and read the telemetry beside it.
--
-- The dashboard's real runtime, the real MSP runtime and the real queue run in the accounting world
-- (bin/accounting/stubs). The scripted flight controller's answer reaches the radio one call after the request, as over
-- a link. The clock moves 0.1, 0.2, 0.35, 0.5 and 0.6 s per call, and the link comes up at five places of the read's clock.
-- A read is told by its clock moving, an answer by the handler of its request being called.
--
-- What is checked:
--   reached   the connects bring answers into calls in which the read is due, and theme loads that were carried off a
--             read (without them nothing below says anything);
--   found     the call that finds the flight controller takes in an answer and does not read;
--   answer    no call takes in an answer and reads, but the one right behind a call the read was put off in;
--   id        the call that takes in the flight controller's id never reads and never loads a theme, also where the
--             first answer to that question carried no id and a later one does;
--   once      a read that is due comes in that call or the next, one later only where the next one takes in the id;
--   cadence   a read made up for within half a second counts for the call it was due in, so the next one is due half a
--             second behind that and not behind the call it ran in;
--   theme     no call reads and loads a theme that was carried off a read before;
--   apart     on the ground the read and the announcements both go on, never in one call, also where the calls are
--             half a second and more apart;
--   arm       an arm and a disarm reach the announcements as early as a read every half second and the announcements in
--             the call behind it allow, and where every call finds the read due in that call; so does an arm that this
--             widget's own decoder publishes in the middle of the call, behind the MSP runtime's look at it, also
--             where that call has taken in an MSP answer. Both with Default and with Deck, whose screen stays as the flight begins;
--   flight    armed, a read that is due is never put off;
--   landing   behind a flight that went on over a lost link the disarm has the board asked anew who it is: that call takes the
--             disarm with the landing voltage and does not read. The read comes behind the call of the disarm's flight log, which is the next one;
--   record    the flight record takes a sample every half second, or one per call where calls are further apart;
--   smart     SmartFuel goes on being woken.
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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_read_call.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()
local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"

local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 28, ["Tmcu"] = 31, ["Thr%"] = 0, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0,
}
local READ_SECONDS = 0.5
local GAPS = { 10, 20, 35, 50, 60 }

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

local function apiFiles()
  local pipe = assert(io.popen('ls -1 "' .. API_DIR .. '"'))
  local names = {}
  for name in pipe:lines() do
    if string.match(name, "%.lua$") then names[#names + 1] = name end
  end
  assert(pipe:close(), "the folder of the MSP readers could not be listed: " .. API_DIR)
  table.sort(names)
  return names
end

-- A fresh world with a dashboard in it, the link still down.
local function newWorld(gap, theme)
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles())
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  local world = { up = false, at = 1000, held = {}, answers = 0, audio = 0, smart = 0 }
  _G.getTime = function() return world.at end
  _G.getRSSI = function() return world.up and 96 or 0 end

  -- An answer reaches the radio one call after its request.
  local push = Stubs.pushFrame
  Stubs.pushFrame = function(command, data) world.held[#world.held + 1] = { command, data } end
  function world.deliver()
    local held = world.held
    world.held = {}
    for i = 1, #held do push(held[i][1], held[i][2]) end
  end
  world.restore = function() Stubs.pushFrame = push end

  -- SmartFuel and the flight record are loaded through loadScript; their work is counted on the way.
  local stubLoadScript = _G.loadScript
  _G.loadScript = function(path, ...)
    local chunk, err = stubLoadScript(path, ...)
    if type(path) ~= "string" or type(chunk) ~= "function" then return chunk, err end
    local smart = string.find(path, "telemetry_bg/smart.lua", 1, true)
    if not smart then return chunk, err end
    return function(...)
      local mod = chunk(...)
      if type(mod) == "table" and type(mod.wakeup) == "function" then
        local wake = mod.wakeup
        mod.wakeup = function(...) world.smart = world.smart + 1; return wake(...) end
      end
      return mod
    end
  end

  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = theme or "system/default", standby_intro_seen = true }
  world.widget = widget

  local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  world.Msp = Msp
  -- Every request's handler is counted, whoever asked: the queue exists once the runtime has ticked.
  function world.countAnswers()
    local queue = Msp.getState().queue
    if queue == nil or world.queue == queue then return end
    world.queue = queue
    local add = queue.add
    queue.add = function(self, message, ...)
      if type(message) == "table" and type(message.processReply) == "function" and not message.countedHere then
        message.countedHere = true
        local process = message.processReply
        message.processReply = function(...) world.answers = world.answers + 1; return process(...) end
      end
      return add(self, message, ...)
    end
  end
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local process = Audio.process
  Audio.process = function(owner, ...)
    world.audio = world.audio + 1
    local r = process(owner, ...)
    -- Taken by the engine, not only handed to it: behind its own throttle and cooldown it notes the flags it has dealt with.
    local values = widget.audioState and widget.audioState.lastValues
    local flags = type(values) == "table" and values.arming_flags or nil
    if flags == 1 and world.armHeard == nil then world.armHeard = world.call end
    if flags == 0 and world.armHeard ~= nil and world.disarmHeard == nil then world.disarmHeard = world.call end
    return r
  end
  world.gap, world.call = gap, 0
  return world
end

-- One widget call, and what it did.
local function step(world)
  local w = world.widget
  world.at = world.at + world.gap
  world.call = world.call + 1
  world.deliver()
  world.countAnswers()
  local st = world.Msp.getState()
  local job = w._job ~= nil
  local read0, tick0, answers0, audio0, smart0 = w._lastTelemetryReadAt, w._lastLogicTick, world.answers, world.audio, world.smart
  local id0, fbl0, theme0, pending0 = st.link.id, w.lastFblConnected == true, w.theme, w._themeReloadPending
  local now = world.at / 100
  w.refresh(w, nil, nil)
  local offline = w.state.hadInflightFlight == true and w.state.rfConnected ~= true
  return {
    call = world.call, job = job,
    tick = w._lastLogicTick ~= tick0,
    due = not job and not offline and now - (read0 or 0) >= READ_SECONDS,
    read = w._lastTelemetryReadAt ~= read0,
    answer = world.answers ~= answers0,
    audio = world.audio ~= audio0, smart = world.smart ~= smart0,
    id = id0 == nil and world.Msp.getState().link.id ~= nil,
    found = not fbl0 and w.lastFblConnected == true,
    theme = w.theme ~= theme0 and w.theme ~= nil,
    loaded = w.theme ~= theme0 and w.theme ~= nil and pending0 == true,
  }
end

local function stands(world)
  local w = world.widget
  return w.connectionReady == true and w.built == true and w._job == nil and w.startupComplete == true
end

local total = { idLoad = 0, made = 0, moved = 0, loads = 0, due = 0, found = 0, foundRead = 0, foundAnswer = 0, shared = 0, id = 0, idRead = 0, late = 0, theme = 0 }
local examples = {}
local function note(kind, text) examples[kind] = examples[kind] or text end

local function watch(world, r, prev, tag)
  if r.tick and r.due and r.answer then total.due = total.due + 1 end
  if r.found then
    total.found = total.found + 1
    if r.answer then total.foundAnswer = total.foundAnswer + 1 end
    if r.read then total.foundRead = total.foundRead + 1; note("found", tag .. " call " .. r.call) end
  end
  if r.read and r.answer and not prev.putOff then total.shared = total.shared + 1; note("shared", tag .. " call " .. r.call) end
  if r.id then
    total.id = total.id + 1
    if r.theme then total.idLoad = total.idLoad + 1; note("idLoad", tag .. " call " .. r.call) end
    if r.read then total.idRead = total.idRead + 1; note("id", tag .. " call " .. r.call) end
  end
  if r.loaded then total.loads = total.loads + 1 end
  if r.loaded and r.read then total.theme = total.theme + 1; note("theme", tag .. " call " .. r.call) end
  -- How many logic ticks in a row found the read due and did not read.
  local putOff = r.tick and r.due and not r.read
  r.putOff = putOff or (not r.tick and prev.putOff)
  r.waited = putOff and (prev.waited or 0) + 1 or (r.read and 0 or (not r.tick and prev.waited or 0))
  r.dueAt = r.waited == 1 and putOff and world.at or (r.waited > 0 and prev.dueAt or nil)
  if r.read and prev.dueAt and world.at - prev.dueAt < 50 then
    total.made = total.made + 1
    if math.abs(world.widget._lastTelemetryReadAt * 100 - prev.dueAt) > 0.5 then
      total.moved = total.moved + 1
      note("moved", tag .. " call " .. r.call)
    end
  end
  if putOff and r.waited > (r.id and 2 or 1) then total.late = total.late + 1; note("late", tag .. " call " .. r.call) end
  return r
end

-- The connect at every distance of the calls and five places of the read's clock, then a link lost and back.
for _, gap in ipairs(GAPS) do
  for place = 0, 4 do
    local world = newWorld(gap)
    local tag = string.format("%.2f s apart, place %d", gap / 100, place)
    local prev = {}
    for _ = 1, 12 + place do prev = watch(world, step(world), prev, tag) end
    world.up = true
    local stood = false
    for _ = 1, 6000 // gap do
      prev = watch(world, step(world), prev, tag)
      if stands(world) then stood = true; break end
    end
    check(stood, "stands -- the dashboard comes up: " .. tag)
    world.up = false
    for _ = 1, 400 // gap + 1 do prev = watch(world, step(world), prev, tag .. " away") end
    world.up = true
    for _ = 1, 1500 // gap do prev = watch(world, step(world), prev, tag .. " back") end
    world.restore()
  end
end
-- The first answer to the question for the id carries none: the suite asks again some seconds later. The call that takes
-- the second one in finds a theme load that has been carried off a read already.
local retried = 0
for _, gap in ipairs({ 10, 20, 35 }) do
  for place = 0, 4 do
    local world = newWorld(gap)
    local tag = string.format("%.2f s apart, place %d, id at the second try", gap / 100, place)
    local full = FC.replies[160]
    FC.replies[160] = {}
    local prev = {}
    for _ = 1, 12 do prev = watch(world, step(world), prev, tag) end
    world.up = true
    local asked = nil
    FC.dynamicReply = function(cmd) asked = cmd end
    for i = 1, 3000 // gap + place do
      if i == 250 // gap + place then FC.replies[160] = full end
      if asked == 160 and FC.replies[160] == full and world.Msp.getState().link.id == nil then
        world.widget.theme, world.widget._themeReloadPending = nil, true
      end
      asked = nil
      prev = watch(world, step(world), prev, tag)
      if prev.id then retried = retried + 1 end
    end
    FC.replies[160], FC.dynamicReply = full, nil
    world.restore()
  end
end
check(retried == 15, "reached -- the id comes at the second try as well", retried .. " of 15")
check(total.due >= 40, "reached -- answers come in calls that find the read due", total.due .. " calls")
check(total.loads >= 10, "reached -- theme loads carried off a read", total.loads .. " calls")
check(total.found >= 20 and total.foundAnswer == total.found and total.foundRead == 0,
  "found -- the call that finds the flight controller takes in an answer and does not read",
  string.format("%d found, %d with an answer, %d read, %s", total.found, total.foundAnswer, total.foundRead, tostring(examples.found)))
check(total.shared == 0, "answer -- no call takes in an answer and reads, unless the read was put off right before",
  string.format("%d calls, first %s", total.shared, tostring(examples.shared)))
check(total.id >= 20 and total.idRead == 0, "id -- the call that takes in the flight controller's id does not read",
  string.format("%d of %d, first %s", total.idRead, total.id, tostring(examples.id)))
check(total.idLoad == 0, "id -- nor does it load a theme", string.format("%d of %d, first %s", total.idLoad, total.id,
  tostring(examples.idLoad)))
check(total.late == 0, "once -- a due read comes in that call or the next, one later around the id answer",
  string.format("%d calls too late, first %s", total.late, tostring(examples.late)))
-- Nothing to say on a tree that never puts a read off.
check(total.moved == 0, "cadence -- a read made up for leaves the next one's time where it was",
  string.format("%d of %d, first %s", total.moved, total.made, tostring(examples.moved)))
check(total.theme == 0, "theme -- no call reads and loads a theme that was carried off a read before",
  string.format("%d calls, first %s", total.theme, tostring(examples.theme)))

-- The standing dashboard, an arm, a flight and a disarm, at the same distances: with Default, and with Deck for the themes whose screen
-- stays as the flight begins. Each is counted by itself.
local flights = {}
for _, theme in ipairs({ "system/default", "system/deck" }) do
  for _, gap in ipairs(GAPS) do flights[#flights + 1] = { gap, theme } end
end
for _, flight in ipairs(flights) do
  local gap, theme = flight[1], flight[2]
  local worstArm, worstOwn, worstDisarm, shared, reads, audios, smarts, calls = 0, 0, 0, 0, 0, 0, 0, 0
  local missed, samples, putOff = 0, 0, 0
  -- A sample is due half a second behind the last one, in the first call that finds that time over.
  local most = math.ceil(50 / gap)
  for run = 0, 17 do
    local place, own, beside = run // 3, run % 3 > 0, run % 3 == 2
    local world = newWorld(gap, theme)
    world.up = true
    for _ = 1, 9000 // gap do step(world); if stands(world) then break end end
    for _ = 1, 2000 // gap + place do
      local r = step(world)
      calls = calls + 1
      if r.read then reads = reads + 1 end
      if r.audio then audios = audios + 1 end
      if r.smart then smarts = smarts + 1 end
      if r.read and r.audio then shared = shared + 1 end
    end
    local at = world.call
    local Events = _G.rfsuite.require("tasks/events/runtime.lua")
    local wake = Events.wakeup
    if own then
      -- As telemetry_bg/drain.lua does it: the sensor and the pass's note, both behind the MSP runtime's tick.
      -- `beside`: in a call that has taken in an answer to a question of our own.
      if beside then
        world.Msp.enqueue({ client = "verify", command = 101, processReply = function() world.answers = world.answers + 1 end })
        world.answers0 = world.answers
      end
      Events.wakeup = function(...)
        if Stubs.sensors["ARM"] ~= 1 and not (beside and world.answers == world.answers0) then
          at = world.call - 1
          Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
          world.Msp.getState().link.armedInPass = true
        end
        return wake(...)
      end
    else
      Stubs.sensors["ARM"], Stubs.sensors["Gov"] = 1, 2
    end
    for _ = 1, 600 // gap + 6 do step(world); if world.armHeard then break end end
    Events.wakeup = wake
    local took = world.armHeard and world.armHeard - at or 999
    if beside and world.answers == world.answers0 then took = 999 end
    if own then worstOwn = math.max(worstOwn, took) else worstArm = math.max(worstArm, took) end
    Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 4, 40
    for _ = 1, 300 // gap + 1 do step(world) end
    assert(world.widget.themePath == theme and world.widget.flightMode == "inflight", "no flight with " .. theme)
    local record = _G.rfsuite.session.telemetryRead
    local last, since = record and record.at, 0
    for _ = 1, 1200 // gap do
      local r = step(world)
      if r.tick and r.due and not r.read then putOff = putOff + 1 end
      since = since + 1
      if record and record.at ~= last then last, since, samples = record.at, 0, samples + 1 end
      if since >= most then missed = missed + 1 end
    end
    Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 0, 0, 0
    at = world.call
    for _ = 1, 600 // gap + 6 do step(world); if world.disarmHeard then break end end
    worstDisarm = math.max(worstDisarm, world.disarmHeard and world.disarmHeard - at or 999)
    world.restore()
  end
  local tag = string.format("%s, %.2f s apart", theme, gap / 100)
  check(reads >= calls // (2 * most + 1) and audios >= calls // 4 and shared == 0,
    "apart -- the read and the announcements go on and never share a call: " .. tag,
    string.format("%d calls, %d reads, %d announcements, %d shared", calls, reads, audios, shared))
  local limit = gap >= 50 and 1 or most + 1
  check(worstArm <= limit, "arm -- the announcements see an arm in time: " .. tag,
    string.format("%d calls, at most %d", worstArm, limit))
  check(worstOwn <= limit, "arm -- and one of this widget's own decoder: " .. tag, string.format("%d calls, at most %d", worstOwn, limit))
  -- At some places of the disarm in the read's cadence it takes a call more, with either theme. The places above are among them with Deck
  -- and not with Default.
  local disarmLimit = theme == "system/deck" and limit + 1 or limit
  check(worstDisarm <= disarmLimit, "arm -- and a disarm: " .. tag, string.format("%d calls, at most %d", worstDisarm, disarmLimit))
  check(putOff == 0, "flight -- armed, a due read is not put off: " .. tag, putOff .. " calls")
  check(samples > 0 and missed == 0, "record -- the flight record misses no sample: " .. tag,
    string.format("%d samples, %d calls too late", samples, missed))
  check(smarts >= reads // 4, "smart -- SmartFuel goes on being woken: " .. tag, string.format("%d wakes, %d reads", smarts, reads))
end

-- The disarm behind a flight that went on over a lost link, at each place of the read's clock.
for _, gap in ipairs(GAPS) do
  local ends, reads, late, taken, behind, volts, told = 0, 0, 0, 0, 0, 0, 0
  for place = 0, 5 do
    local world = newWorld(gap)
    local value = _G.getValue
    _G.getValue = function(name) if Stubs.sensors[name] ~= nil and not world.up then return 0 end return value(name) end
    _G.getSourceValue = function(name) if Stubs.sensors[name] ~= nil then return Stubs.sensors[name], world.up, world.up end end
    world.up = true
    for _ = 1, 9000 // gap do step(world); if stands(world) then break end end
    for _ = 1, 300 // gap do step(world) end
    Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 1, 4, 40
    for _ = 1, 300 // gap + 2 do step(world) end
    world.up = false
    for _ = 1, 100 // gap + 2 do step(world) end
    world.up = true
    for _ = 1, 2000 // gap + place do step(world) end
    local state = world.Msp.getState()
    if state.identityRestored == true then
      Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 0, 0, 0
      Stubs.sensors["Vbat"] = 21.3
      local at = world.call
      for _ = 1, 600 // gap + 2 do
        local r = step(world)
        if state.identityRestored ~= true then
          ends = ends + 1
          if r.read then reads = reads + 1 end
          if world.widget.state.armed == false then taken = taken + 1 end
          if r.due then
            behind = behind + 1
            if world.widget.state.lastFlightEndingVoltage == 21.3 then volts = volts + 1 end
            local flightLog, read = step(world), step(world).read
            if flightLog.read or not read then late = late + 1 end
          end
          break
        end
      end
      for _ = 1, 600 // gap + 6 do if world.disarmHeard then break end step(world) end
      told = math.max(told, world.disarmHeard and world.disarmHeard - at or 999)
    end
    world.restore()
  end
  local tag = string.format("%.2f s apart", gap / 100)
  check(ends == 6 and behind >= 1, "landing -- the identity kept through the flight ends, also where the read is due (control): " .. tag, ends .. ", " .. behind)
  check(reads == 0, "landing -- the call that ends it does not read: " .. tag, reads .. " calls")
  check(taken == ends, "landing -- and takes the disarm: " .. tag, taken .. " of " .. ends)
  check(volts == behind, "landing -- with the voltage of that moment: " .. tag, volts .. " of " .. behind)
  check(told <= (gap >= 50 and 1 or math.ceil(50 / gap) + 1), "landing -- the announcements see it in time: " .. tag, told .. " calls")
  check(late == 0, "landing -- the read comes behind the call of the flight log: " .. tag, late .. " later")
end

Stubs.releaseCard()
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
