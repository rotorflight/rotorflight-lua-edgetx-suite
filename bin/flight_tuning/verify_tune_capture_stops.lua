-- The Tune Advisor capture when the instruction limit stops one of its passes, and what its passes cost.
--
-- Run from the repository root:
--     lua5.3 bin/flight_tuning/verify_tune_capture_stops.lua [--all]
--
-- On the radio a widget call that runs too long is stopped in the middle and the next one goes on from whatever
-- state it left. The capture runs over many passes, so this stops it once, at one instruction of
-- src/rfsuite/tasks/events/tune_capture.lua or of tasks/events/ondisarm/tasks/tune_history.lua, lets it run on,
-- flies a second flight and looks at what was saved. The same once more with the model armed while the first flight
-- was being saved: then the stop is in the second flight, and a third follows. A handler that was stopped gets its
-- answer again, as the MSP queue sends the request again when its handler did not return. Every 53rd instruction by
-- default, and every one of the two functions that drop what an earlier flight left; every one of all with --all.
--
-- What must never happen, wherever it is stopped: a flight cleared off the flight controller unsaved, one saved
-- under other profiles or settings than flown, one axis saved as another, one flight saved twice, or a capture
-- that saves no later flight either. A flight that waits for the next disarm is allowed: the flight controller
-- still holds it.
--
-- Runs on the real event runtime (bin/flight_tuning/tune_capture_rig.lua) with a card in memory.
--
-- Exit status: 0 green, 1 failed expectations.

local STEP = 53
for i = 1, #(arg or {}) do if arg[i] == "--all" then STEP = 1 end end

local failures, checks = 0, 0
local function check(label, ok, detail)
  checks = checks + 1
  if ok then
    print("  ok    " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  else
    failures = failures + 1
    print("FAIL " .. label)
    if detail then print("        " .. tostring(detail)) end
  end
end

-- ---------------------------------------------------------------------------
-- The card
-- ---------------------------------------------------------------------------
-- luacheck: globals io loadfile
local files = {}
io.open = function(path, mode)
  if string.sub(mode or "r", 1, 1) == "r" then return files[path] and { path = path, pos = 1 } or nil end
  files[path] = ""
  return { path = path }
end
io.read = function(f, n)
  local data = files[f.path] or ""
  if f.pos > #data then return "" end
  local chunk = string.sub(data, f.pos, f.pos + n - 1)
  f.pos = f.pos + #chunk
  return chunk
end
io.write = function(f, ...)
  for i = 1, select("#", ...) do files[f.path] = files[f.path] .. tostring((select(i, ...))) end
  return f
end
io.close = function() return true end
function fstat(path) return files[path] and { size = #files[path] } or nil end
function mkdir() return 0 end
function del(path) files[path] = nil; return 0 end
function rename(from, to)
  if files[from] == nil or files[to] ~= nil then return 8 end
  files[to], files[from] = files[from], nil
  return 0
end

-- Each file is compiled once; every run of a chunk still makes locals of its own
do
  local compile, kept = loadfile, {}
  loadfile = function(path)
    if not kept[path] then kept[path] = string.dump(assert(compile(path))) end
    return load(kept[path], "@" .. path, "b")
  end
end

local Rig = assert(loadfile("bin/flight_tuning/tune_capture_rig.lua"))()
local History = nil
local MCU = "abc123"
local FLOWN = {
  { pid = 3, rate = 2, polar = 1, ring = 80, relax = 1 },
  { pid = 2, rate = 4, polar = 0, ring = 60, relax = 0 },
  { pid = 1, rate = 3, polar = 1, ring = 90, relax = 2 },
}
local SECONDS = { 147, 60, 95 }

local STOPPED = { "/tasks/events/tune_capture.lua", "/ondisarm/tasks/tune_history.lua" }
local DROPPING = { owe = true, clearReplies = true }
local function inCapture(source)
  for _, name in ipairs(STOPPED) do if string.find(source, name, 1, true) then return true end end
  return false
end

-- ---------------------------------------------------------------------------
-- Two flights, the first with one stop; or three, the second with the stop
-- ---------------------------------------------------------------------------
-- `at`: the capture's instruction the first flight is stopped at, nil for none. `names`: the firmware names the
-- profiles flown. `dropping`: a table that takes the numbers of the instructions in DROPPING. `cost`: count every
-- instruction of every call instead, the rest of the pass included. `seed`: called with the rig before the first
-- flight. `early`: the first flight is left for the second while its save is being prepared, and the stop is in the
-- second. Returns whether it was stopped, what went wrong, and the dearest call.
local function fly(at, names, cost, seed, early, dropping)
  for k in pairs(files) do files[k] = nil end
  local rig = Rig.new({})
  History = assert(loadfile("src/rfsuite/lib/tune_history.lua"))()
  if seed then seed(rig) end
  local board, wrong, reported = 0, {}, 0
  local flown = early and 3 or 2
  local counted = early and 2 or 1
  local running = 1
  local count, stopped, dearest = 0, at == nil, 0
  local function call(fn)
    if (stopped or running ~= counted) and not cost then return pcall(fn) end
    local before = count
    debug.sethook(function()
      if cost then count = count + 1; return end
      if not inCapture(debug.getinfo(2, "S").source) then return end
      count = count + 1
      if dropping and DROPPING[debug.getinfo(2, "n").name] then dropping[count] = true end
      if count == at then
        stopped = true
        debug.sethook()
        error("CPU limit", 0)
      end
    end, "", 1)
    local ok, err = pcall(fn)
    debug.sethook()
    dearest = math.max(dearest, count - before)
    if not ok and err ~= "CPU limit" then error(err, 0) end
    return ok
  end

  local function pass()
    rig.clock = rig.clock + 0.5
    local msg = rig.requests[1]
    if msg and rig.clock >= (msg.askedAgainAt or 0) then
      local name = rig.name(msg)
      local done
      rig.reply.seconds = board
      if msg.sendIf and msg.sendIf(msg) ~= true then
        done = call(function() msg.errorHandler(msg, "withheld") end)
      elseif name == "flown" and not names then
        done = call(function() rig.errorReply(msg) end)
      else
        if name == "clear" and board > 0 then
          local kept = false
          for _, flight in ipairs(History.read(MCU)) do kept = kept or flight.seconds == board end
          if not kept then wrong.lost = true end
          board = 0
        end
        local reply = name == "clear" and {} or rig.replyFor(msg)
        msg.__errorReply = false
        done = call(function() msg.processReply(msg, reply) end)
      end
      if done then
        for i, other in ipairs(rig.requests) do if other == msg then table.remove(rig.requests, i); break end end
      else
        msg.askedAgainAt = rig.clock + 2
      end
    end
    call(rig.pass)
  end

  for n = 1, flown do
    running = n
    for i = #rig.requests, 1, -1 do
      local msg = table.remove(rig.requests, i)
      msg.errorHandler(msg, "cleared")
    end
    rig.setArmed(true)
    -- Flown on another pair than the last flight, that pair's numbers are what the board reports
    board = names and SECONDS[n] or board + SECONDS[n]
    reported = board
    rig.flown = FLOWN[n]
    rig.passes(20, 1)
    call(function() rig.setArmed(false) end)
    local quiet = 0
    for _ = 1, 200 do
      pass()
      local tc = rig.capture()
      local busy = #rig.requests > 0 or not tc or tc.pending or tc.clearPending or tc.contextPending
      quiet = busy and 0 or quiet + 1
      if quiet > 6 or (early and n == 1 and tc and tc.job) then break end
    end
    if n == counted then
      if at and not stopped then return false, wrong, dearest end
      stopped = true
    end
  end

  local flights, times = History.read(MCU), {}
  for _, flight in ipairs(flights) do
    times[flight.seconds] = (times[flight.seconds] or 0) + 1
    if times[flight.seconds] > 1 then wrong.twice = true end
    local is = {}
    for n, seconds in ipairs(SECONDS) do if flight.seconds == seconds then is = FLOWN[n] end end
    for axis = 1, 3 do
      local a, sent = flight.axes[axis], rig.api.parse(rig.api.simulatorResponseFor(axis)).a
      if not a or a.P ~= sent.P or a.ffCount ~= sent.ffCount or a.releases ~= sent.releases then wrong.axes = true end
      if a and names and (a.pidProfile ~= is.pid or a.rateProfile ~= is.rate or a.cyclicPolarity ~= is.polar
          or a.cyclicRing ~= is.ring or a.relaxType ~= is.relax) then wrong.profiles = true end
    end
  end
  for _, line in ipairs(rig.logs) do
    if string.find(line, "tune capture error", 1, true) and not string.find(line, "CPU limit", 1, true) then
      wrong.raised = true
    end
  end
  local last = flights[#flights]
  if not seed and (not last or last.seconds ~= reported) then wrong.stuck = true end
  return true, wrong, dearest
end

local WHAT = {
  { "lost", "no flight is cleared off the flight controller unsaved" },
  { "profiles", "every flight is saved under the profiles and settings flown" },
  { "axes", "each axis is saved as itself" },
  { "twice", "no flight is saved twice" },
  { "stuck", "the next flight is saved" },
  { "raised", "no later pass of the capture raises" },
}
for case = 1, 4 do
  local names, early = case % 2 == 1, case > 2
  print((names and "Firmware that names the profiles flown" or "Firmware that does not name them")
    .. (early and ", armed during the save" or ""))
  local _, wrong = fly(nil, names, nil, nil, early)
  check("(control) without a stop the flights are saved as flown", next(wrong) == nil, next(wrong))
  -- Stopped after the last instruction there is: the flights, with the numbers noted
  local dropping = {}
  fly(math.huge, names, nil, nil, early, dropping)
  local points = {}
  for at in pairs(dropping) do if STEP > 1 and at % STEP ~= 1 then points[#points + 1] = at end end
  check("(control) the dropping functions were passed", STEP == 1 or #points > 20, #points .. " instructions")
  for at = 1, 100000, STEP do points[#points + 1] = at end
  table.sort(points)
  local stops, found = 0, {}
  for _, at in ipairs(points) do
    local hit, bad = fly(at, names, nil, nil, early)
    if not hit then break end
    stops = stops + 1
    for kind in pairs(bad) do
      found[kind] = found[kind] or {}
      found[kind][#found[kind] + 1] = at
    end
  end
  check("(control) the capture was stopped", stops > 50, stops .. " stops")
  for _, what in ipairs(WHAT) do
    local at = found[what[1]]
    check("stopped anywhere: " .. what[2], at == nil,
      at and (#at .. " of " .. stops .. " stops, e.g. at instruction " .. table.concat(at, " ", 1, math.min(#at, 8))))
  end
end

-- ---------------------------------------------------------------------------
print("What a pass of the capture costs")
-- ---------------------------------------------------------------------------
-- The radio stops a widget call at 20000 instructions, and the dashboard draws in the same call. Counted here: every
-- instruction of the event runtime's pass, or of one answer, with a history of 20 flights on four profile pairs, the
-- most the file holds, and a saved flight of the same length whose clear never got through.
local PASS_LIMIT = 6000
local function fullHistory(rig)
  local replies = {}
  for axis = 1, 3 do replies[axis] = rig.api.parse(rig.api.simulatorResponseFor(axis)); replies[axis].seconds = SECONDS[1] end
  for n = 1, 20 do
    assert(History.save(MCU, replies, { pidProfile = n % 4 + 1, rateProfile = 1, cyclicPolarity = 0, cyclicRing = 80,
      relaxType = 1 }, 1761800000 + n * 600))
  end
end
for _, names in ipairs({ true, false }) do
  local _, _, dearest = fly(nil, names, true, fullHistory)
  check((names and "profiles named" or "profiles not named") .. ": no pass over " .. PASS_LIMIT .. " instructions",
    dearest <= PASS_LIMIT and dearest > 500, dearest .. " instructions")
end

print(string.format("\n%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
