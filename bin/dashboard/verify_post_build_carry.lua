-- The first state pass after a scene build keeps the announcements off the telemetry read, as a
-- pass between close logic ticks does; SmartFuel's wake keeps its own rule. Offline:
--
--   lua5.3 bin/dashboard/verify_post_build_carry.lua
--   lua5.3 bin/dashboard/verify_post_build_carry.lua --verbose
--
-- No logic tick runs while a build's passes are drawn (a job pass returns before the background
-- half), so the state pass after a build finds a gap of seconds since the last tick, finds the read
-- due, and -- if only ticks closer together than the read interval counted as close -- would run the
-- read and the announcements in one widget call. After a connect the dashboard
-- takes only once a tool hosted in it is closed, the first sensor searches land on that call too.
--
-- The dashboard's real runtime runs in the accounting world (bin/accounting/stubs), settled on the
-- reference theme. The stub clock moves one host cycle (0.1 s) per call and eight more on every
-- pass of a build, which stands in for a build's wall time. In this test only, SmartFuel's
-- `wakeup` (wrapped where the telemetry task loads it) and `lib/audio.lua`'s `process` are counted
-- per widget call, and the read by the read clock moving.
--
-- What is checked:
--   steady     settled, ticks close together: no read pass also wakes SmartFuel or processes the
--              announcements, and both run on other passes (the counters see them at all);
--   built      a forced rebuild runs as a job over passes that move the clock past the read interval,
--              and the scene stands at its end;
--   apart      the first state pass after that build reads and does not process the announcements;
--              SmartFuel's wake runs there, as before (its flag is unchanged);
--   ran        the announcements are processed on the next state pass, which does not read;
--   late       a tick that comes more than the read interval late with no build before it processes
--              the announcements and leaves the read to the next tick;
--   twice      a second build queued by the carried pass itself: the first state pass after it
--              processes the announcements (what was put off is owed) rather than putting them off a
--              second time, and the read runs on the next tick.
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
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_post_build_carry.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 28, ["Tmcu"] = 31, ["Thr%"] = 0, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0,
}

local failures = 0
local checks = 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail and ("  (" .. detail .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

-- Calls per widget call, reset before each.
local smartWakes, audioRuns = 0, 0

local function freshWorld()
  Stubs.clearCard()
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  -- SmartFuel is loaded by the telemetry task through loadScript; its wake is counted on the way.
  local stubLoadScript = _G.loadScript
  _G.loadScript = function(path, ...)
    local chunk, err = stubLoadScript(path, ...)
    if type(path) ~= "string" or type(chunk) ~= "function"
        or not string.find(path, "telemetry_bg/smart.lua", 1, true) then
      return chunk, err
    end
    return function(...)
      local mod = chunk(...)
      if type(mod) == "table" and type(mod.wakeup) == "function" then
        local wake = mod.wakeup
        mod.wakeup = function(...)
          smartWakes = smartWakes + 1
          return wake(...)
        end
      end
      return mod
    end
  end
end

local function newWidget()
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { theme_preflight = "system/default", standby_intro_seen = true }
  return widget
end

-- One widget call; a job pass moves the clock eight more cycles. Returns what the call did.
local function pass(widget)
  smartWakes, audioRuns = 0, 0
  Stubs.tick()
  local job = widget._job ~= nil
  if job then for _ = 1, 8 do Stubs.tick() end end
  local read0 = widget._lastTelemetryReadAt
  local tick0 = widget._lastLogicTick
  widget.refresh(widget, nil, nil)
  return {
    job = job,
    tick = widget._lastLogicTick ~= tick0,
    read = widget._lastTelemetryReadAt ~= read0,
    smart = smartWakes,
    audio = audioRuns,
  }
end

local function countAudio()
  local Audio = _G.rfsuite and _G.rfsuite.require and _G.rfsuite.require("lib/audio.lua")
  if type(Audio) ~= "table" or type(Audio.process) ~= "function" then return false end
  local process = Audio.process
  Audio.process = function(...)
    audioRuns = audioRuns + 1
    return process(...)
  end
  return true
end

-- Forces the scene to be built again, as a changed render key does.
local function forceRebuild(widget)
  widget.built = false
  widget.renderKey = nil
end

-- Runs passes until a build job has run and the first state pass after it has had its logic tick.
-- Returns the job passes seen and the record of that state pass, or nil.
-- `onBuilt` runs once, right after the pass that finished the build, before the next pass.
local function untilFirstTickAfterBuild(widget, limit, onBuilt)
  local jobs, sawJob, standing = 0, false, false
  for _ = 1, limit do
    local r = pass(widget)
    if r.job then
      jobs, sawJob = jobs + 1, true
      if widget._job == nil and widget.built then
        standing = true
        if onBuilt then onBuilt(); onBuilt = nil end
      end
    elseif sawJob and r.tick then
      r.standing = standing
      return jobs, r
    end
  end
  return jobs, nil
end

freshWorld()
local widget = newWidget()
for _ = 1, 400 do pass(widget) end
local audioCounted = countAudio()
check(audioCounted, "setup -- lib/audio.lua's process can be counted")

-- steady: close ticks, settled.
do
  local readPasses, bad, smartTotal, audioTotal = 0, 0, 0, 0
  for _ = 1, 60 do
    local r = pass(widget)
    smartTotal, audioTotal = smartTotal + r.smart, audioTotal + r.audio
    if r.read then
      readPasses = readPasses + 1
      if r.smart > 0 or r.audio > 0 then bad = bad + 1 end
    end
  end
  check(readPasses > 0 and smartTotal > 0 and audioTotal > 0,
    "steady -- the counters see reads, SmartFuel's wake and the announcements",
    string.format("%d read passes, %d wakes, %d audio runs", readPasses, smartTotal, audioTotal))
  check(bad == 0, "steady -- no read pass between close ticks also wakes SmartFuel or processes the announcements",
    string.format("%d of %d read passes", bad, readPasses))
end

-- One build, then the passes after it.
forceRebuild(widget)
local jobs, first = untilFirstTickAfterBuild(widget, 200)
check(jobs > 0 and first ~= nil and first.standing,
  "built -- a forced rebuild runs as a job, the scene stands at its end, and a state pass follows it",
  string.format("%d job pass(es), standing %s", jobs, tostring(first and first.standing)))
if first then
  check(first.read, "apart -- the first state pass after the build reads (the read is due after the build)")
  check(first.audio == 0,
    "apart -- the first state pass after the build does not process the announcements",
    string.format("%d audio run(s), read %s", first.audio, tostring(first.read)))
  check(first.smart > 0,
    "apart -- SmartFuel's wake keeps its own rule: it runs on that pass, as before",
    string.format("%d wake(s)", first.smart))
  local nextTick = nil
  for _ = 1, 20 do
    local r = pass(widget)
    if r.tick then nextTick = r; break end
  end
  check(nextTick ~= nil and nextTick.audio > 0 and nextTick.read == false,
    "ran -- the next state pass processes the announcements, and does not read",
    nextTick and string.format("%d audio run(s), read %s", nextTick.audio, tostring(nextTick.read))
      or "no further tick")
end

-- late: a tick more than the read interval late with no build before it (a slow call) finds both due. The
-- announcements run there, the read in the next tick.
for _ = 1, 40 do pass(widget) end
do
  for _ = 1, 6 do Stubs.tick() end
  local late = pass(widget)
  check(late.tick and not late.read and late.smart > 0 and late.audio > 0,
    "late -- a late tick with no build before it processes the announcements and does not read",
    string.format("tick %s, read %s, %d wake(s), %d audio run(s)", tostring(late.tick), tostring(late.read),
      late.smart, late.audio))
  local after = pass(widget)
  check(after.tick and after.read and after.audio == 0, "late -- the next tick reads and does not process the announcements",
    string.format("tick %s, read %s, %d audio run(s)", tostring(after.tick), tostring(after.read), after.audio))
end

-- A second build queued by the carried pass itself: what was carried runs on the pass after it.
for _ = 1, 40 do pass(widget) end
forceRebuild(widget)
local carried = nil
jobs, carried = untilFirstTickAfterBuild(widget, 200, function() forceRebuild(widget) end)
check(carried ~= nil and carried.read and carried.audio == 0,
  "twice -- the first state pass after the first build reads and puts the announcements off",
  carried and string.format("read %s, %d audio run(s)", tostring(carried.read), carried.audio) or "no tick")
if carried then
  local jobs2, afterSecond = untilFirstTickAfterBuild(widget, 200)
  check(jobs2 > 0, "twice -- the carried pass queued a second build", string.format("%d job pass(es)", jobs2))
  check(afterSecond ~= nil and afterSecond.standing and afterSecond.audio > 0 and afterSecond.read == false,
    "twice -- the first state pass after the second build processes what was put off and does not read",
    afterSecond and string.format("standing %s, %d audio run(s), read %s", tostring(afterSecond.standing),
      afterSecond.audio, tostring(afterSecond.read)) or "no tick")
  local after = nil
  for _ = 1, 20 do
    local r = pass(widget)
    if r.tick then after = r; break end
  end
  check(after ~= nil and after.read and after.audio == 0, "twice -- the next state pass reads",
    after and string.format("read %s, %d audio run(s)", tostring(after.read), after.audio) or "no tick")
end

Stubs.releaseCard()
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
