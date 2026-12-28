-- Run from the repository root: lua5.3 bin/telemetry/verify_rfsbg_link_reset.lua
--
-- Drives the background function script (src/functions/rfsbg.lua) with the real drain, decoder table
-- and adjustment teller through a lost link. Frames go in through crossfireTelemetryPop(); what comes
-- out is what the teller hands to the audio module and the two frame counters on the radio.
-- Stand-ins: the EdgeTX calls, the audio module, the preferences module.
--
-- The rule is the widget's (tasks/events/runtime.lua): a link that stays down for 2 s has ended the
-- session, a shorter gap has not.
--
-- Checked:
--   * a pack changed: the first adjustment on the new pack is announced, also when it repeats the last
--     one of the old pack, and also when the link went while that one was still being reported;
--   * the frame counters start again with the new pack, with no gap counted for its first frame,
--     whatever its number;
--   * the same where the new pack's first report is that very adjustment, with no 0 before it;
--   * a gap of 1 s changes nothing: no second announcement, the count goes on;
--   * a gap of 3 s in one flight does not announce an adjustment that is still being reported again,
--     but one made during the gap is announced;
--   * a link that goes at the end of a pass that took 3 s is down since then, not since the pass began;
--   * a pack changed while the radio held the script (a tool was open): announced as well;
--   * a pass that takes 3 s itself is no such pause: a report still standing is not joined anew;
--   * the dashboard's own pass (tasks/events/telemetry_bg/tasks.lua), which resets the same teller: a
--     report that stood when the link went does not silence the next pack's first adjustment either;
--   * the link is back for a moment with that adjustment still reported and goes again, or the 0 after it is
--     never received: it is not announced a second time, also not while no pack is connected; the time it is
--     held for runs from the first loss;
--   * the in-flight tuning overlay speaks its selections through the same teller, which reads no report while
--     one waits: an old report is put away all the same, the one held over a lost link is the one that stood
--     then, read or not, and the selection is spoken on its own time;
--   * the first pack connected some time after the radio's start: no gap counted for its first frame;
--   * after a lost link the gaps are counted from 0 again;
--   * with the announcements off no line says that they start afresh;
--   * a radio that answers no link strength runs as before;
--   * the start without a link, and a long time without one, reset nothing over and over.
-- Exit status: 0 green, 1 a FAIL line was printed.
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

bit32 = {
  band = function(a, b) return a & b end,
  bor = function(a, b) return a | b end,
  bxor = function(a, b) return a ~ b end,
  lshift = function(a, n) return (a << n) & 0xFFFFFFFF end,
  rshift = function(a, n) return (a & 0xFFFFFFFF) >> n end,
  extract = function(a, f, w) return (a >> f) & ((1 << w) - 1) end,
  btest = function(a, b) return (a & b) ~= 0 end,
}

local CORE = "/SCRIPTS/RFSUITE/core/"
local PASS_TICKS = 5     -- 50 ms a cycle
local ROW_TICKS = 20     -- the flight controller's adjustment row, every 200 ms here
local SLOW_TICKS = 300   -- ... or as it really comes with opts.slow: at once when changed, else every 3 s

local function newWorld(opts)
  opts = opts or {}
  local w = { ticks = 1000, frames = {}, frameId = 0, nextRow = 0, adj = { 0, 0 }, rssi = 80,
    rows = {}, spoken = {}, files = {}, debugLines = {} }
  _G.rfsuite = nil
  getTime = function() return w.ticks end
  getRSSI = not opts.noRssi and function() return w.rssi end or nil
  local shm = {}
  getShmVar = function(id) return shm[id] or 0 end
  setShmVar = function(id, v) shm[id] = v end
  crossfireTelemetryPop = function()
    if w.slowPass then w.ticks, w.slowPass = w.ticks + w.slowPass, nil end
    if w.backInPass and w:resets() > 0 then
      w.backInPass = nil
      return 0x88, { 0xC8, 12, 50, 0x12, 0x20, 0, 5, 0, 0, 0, 43 }
    end
    local f = table.remove(w.frames, 1)
    if f then return 0x88, f end
    return nil
  end
  setTelemetryValue = function(_, _, _, value, _, _, name) if name and name ~= "" then w.rows[name] = value end end
  getValue = function(name) return w.rows[name] end
  local standIns = {
    ["lib/audio_playback.lua"] = { adjustmentAllowed = function() return true end,
      playEventFile = function(file) w.files[#w.files + 1] = file end, playRawFile = function() end,
      playNumber = function(n) w.spoken[#w.spoken + 1] = n end },
    ["lib/preferences.lua"] = { load = function()
      if w.slowPreferences then w.ticks, w.slowPreferences, w.rssi = w.ticks + w.slowPreferences, nil, 0 end
      return { audio_events = { adjustment_events = not opts.off }, general = { debug_level = "debug" } }, true
    end },
    ["tasks/events/telemetry_bg/smart.lua"] = { wakeup = function() end, reset = function() end },
    ["lib/log.lua"] = { emit = function() end, recording = function() return false end,
      wanted = function(level) return level == "debug" end,
      emitf = function(_, _, fmt, ...) w.debugLines[#w.debugLines + 1] = string.format(fmt, ...) end },
  }
  loadScript = function(path)
    local relative = assert(string.match(path, "^" .. CORE .. "(.+)$"), "unexpected path: " .. tostring(path))
    if standIns[relative] then
      return function()
        if relative == "lib/log.lua" then _G.rfsuite.Log = standIns[relative] end
        return standIns[relative]
      end
    end
    return loadfile("src/rfsuite/" .. relative)
  end
  local script
  if opts.widget then
    _G.rfsuite = { session = {}, preferences = { audio_events = { adjustment_events = true }, general = {} } }
    loadScript(CORE .. "lib/require.lua")()
    local tasks = loadScript(CORE .. "tasks/events/telemetry_bg/tasks.lua")()
    script = { run = tasks.wakeup }
    -- From here on tasks/events/runtime.lua does not wake the pass until the link is back.
    w.linkLost = function() tasks.reset(); w.asleep = true end
  else
    script = assert(loadfile("src/functions/rfsbg.lua"))()
  end

  -- `s` seconds with the link up and the flight controller sending its adjustment row.
  function w:fly(s, fun, val)
    self.rssi = 80
    self.asleep = nil
    if opts.slow and ((fun or 0) ~= self.adj[1] or (val or 0) ~= self.adj[2]) then self.nextRow = 0 end
    self.adj = { fun or 0, val or 0 }
    for _ = 1, math.floor(s * 100 / PASS_TICKS + 0.5) do
      self.ticks = self.ticks + PASS_TICKS
      if self.ticks >= self.nextRow then
        self.nextRow = self.ticks + (opts.slow and SLOW_TICKS or ROW_TICKS)
        self.frameId = (self.frameId + 1) % 256
        local f, v = self.adj[1], self.adj[2]
        self.frames[#self.frames + 1] = { 0xC8, 12, self.frameId, 0x12, 0x20, f >> 8, f & 0xFF,
          (v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF }
      end
      script.run()
    end
  end
  -- `s` seconds without a link, the script still running.
  function w:lost(s)
    self.rssi = 0
    for _ = 1, math.floor(s * 100 / PASS_TICKS + 0.5) do
      self.ticks = self.ticks + PASS_TICKS
      if not self.asleep then script.run() end
    end
  end
  -- `s` seconds in which the radio does not call the script.
  function w:paused(s) self.ticks = self.ticks + math.floor(s * 100 + 0.5) end
  -- A fresh flight controller counts its frames from the start again, and the first few are missed.
  function w:newPack(first) self.frameId = first or 20 end
  function w:said(n)
    local count = 0
    for i = 1, #self.spoken do if self.spoken[i] == n then count = count + 1 end end
    return count
  end
  function w:played(file)
    local count = 0
    for i = 1, #self.files do if self.files[i] == file then count = count + 1 end end
    return count
  end
  function w:resets()
    local count = 0
    for i = 1, #self.debugLines do
      if string.find(self.debugLines[i], "decoder state reset", 1, true) then count = count + 1 end
    end
    return count
  end
  return w
end

-- An adjustment made on the first pack: 0, then the function and its value for 3 s.
local function firstPack(w)
  w:fly(4)
  w:fly(3, 5, 42)
end

for _, first in ipairs({ 0, 1, 2, 20, 128, 255 }) do
  local w = newWorld()
  firstPack(w)
  w:lost(5)
  w:newPack(first)
  w:fly(3)
  check(w.rows["*Skp"] == 0, "the new pack's frames start after number " .. first .. ": no gap counted", w.rows["*Skp"])
end

do
  local w = newWorld()
  firstPack(w)
  check(w:said(42) == 1, "control: the adjustment is announced on the first pack", w:said(42))
  w:fly(3)
  local count = w.rows["*Cnt"]
  w:lost(5)
  w:newPack()
  w:fly(3)
  check(w.rows["*Cnt"] < count, "pack changed: the frame count starts again", tostring(count) .. " -> " .. tostring(w.rows["*Cnt"]))
  check(w.rows["*Skp"] == 0, "pack changed: no gap counted for the new pack's first frame", w.rows["*Skp"])
  w:fly(3, 5, 42)
  check(w:said(42) == 2, "pack changed: the same adjustment is announced again", w:said(42))
end

do
  local w = newWorld()
  firstPack(w)
  w:lost(5)
  w:newPack()
  w:fly(3)
  w:fly(3, 5, 42)
  check(w:said(42) == 2, "pack changed while the report stood: announced again", w:said(42))
end

for _, case in ipairs({ { false, false }, { true, false }, { false, true }, { true, true } }) do
  local widget, slow = case[1], case[2]
  local label = (widget and "dashboard, " or "") .. (slow and "a row every 3 s, " or "")
  local w = newWorld({ widget = widget, slow = slow })
  firstPack(w)
  w:lost(2.1)
  if widget then w.linkLost() end
  w:lost(6)
  w:newPack()
  w.nextRow = 0
  w:fly(3, 5, 42)
  check(w:said(42) == 2, label .. "pack changed, the same adjustment is the first report: announced", w:said(42))

  -- A different one in the gap, then a third: each is said once.
  w = newWorld({ widget = widget, slow = slow })
  firstPack(w)
  w:lost(2.1)
  if widget then w.linkLost() end
  w:lost(0.9)
  w:fly(2.6, 5, 43)
  w:fly(3, 5, 44)
  w:fly(3)
  check(w:said(43) == 1 and w:said(44) == 1, label .. "two adjustments after a dropout are said once each",
    w:said(43) .. "/" .. w:said(44))
end

-- The link goes a second time before anything was reported.
do
  local w = newWorld()
  firstPack(w)
  w:lost(3)
  w:fly(0.05, 5, 42)
  w:lost(3)
  w:fly(1.5, 5, 43)
  check(w:said(42) == 1 and w:said(43) == 1, "the link goes twice: a new adjustment is announced", w:said(42) .. "/" .. w:said(43))
end

-- ... and with the old report back in between, which must not stand until its time is over.
for _, widget in ipairs({ false, true }) do
  local label = widget and "dashboard, " or ""
  local w = newWorld({ widget = widget })
  firstPack(w)
  w:lost(3)
  if widget then w.linkLost() end
  w:fly(0.5, 5, 42)
  w:lost(2.1)
  if widget then w.linkLost() end
  w:lost(5)
  check(w:said(42) == 1, label .. "the link goes twice, no pack connected: the old report is not announced", w:said(42))
  w:newPack()
  w:fly(3)
  check(w:said(42) == 1, label .. "... nor with the next pack, which reports nothing", w:said(42))
  w:fly(3, 5, 42)
  check(w:said(42) == 2, label .. "... whose first adjustment is announced", w:said(42))

  w = newWorld({ widget = widget })
  firstPack(w)
  w:lost(3)
  if widget then w.linkLost() end
  w:fly(0.5, 5, 42)
  w.nextRow = w.ticks + 1000 -- the 0 that ends the report is lost, and so are the rows after it
  w:fly(8)
  check(w:said(42) == 1, label .. "the 0 after a dropout is never received: the old report is not announced", w:said(42))
end

-- The same with the old report decoded and the pass stopped before the teller read it, as the link goes again.
do
  local w = newWorld({ widget = true })
  firstPack(w)
  w:lost(3)
  w.linkLost()
  _G.rfsuite.adjustmentReport = { 5, 42 }
  w.linkLost()
  w:lost(9)
  w.nextRow = w.ticks + 1000
  w:fly(8)
  check(w:said(42) == 1, "the link goes twice, the old report unread: it is not announced", w:said(42))
end

-- The announcements are switched off as the link comes back, so the old report stands unread as it goes again.
-- `wait` s after the first loss the link is up again for half a second; then they are on.
for _, widget in ipairs({ false, true }) do
  local label = (widget and "dashboard, " or "") .. "the link goes twice, the announcements off in between: "
  local function twice(wait)
    local w = newWorld({ widget = widget })
    firstPack(w)
    w:lost(2.1)
    if widget then w.linkLost() end
    local first = w.ticks
    local events = _G.rfsuite.preferences.audio_events
    events.adjustment_events = false
    w:lost(wait)
    w.nextRow = 0
    w:fly(0.5, 5, 42)
    w:lost(2.1)
    local report = _G.rfsuite.adjustmentReport
    if widget then
      check(report ~= nil and report[1] == 5 and report[2] == 42, label .. "control, the old report stands unread")
      w.linkLost()
    end
    events.adjustment_events = true
    return w, first
  end

  local w, first = twice(0)
  w:lost((first + 510 - w.ticks) / 100)
  w:newPack()
  w.nextRow = 0
  w:fly(2.5, 5, 42)
  check(w:said(42) == 2, label .. "the time runs from the first loss, the same adjustment after it is announced", w:said(42))

  w = twice(0)
  w.nextRow = 0
  w:fly(1.5, 5, 42)
  check(w:said(42) == 1, label .. "within that time the old report is not announced", w:said(42))

  w = twice(6)
  w.nextRow = 0
  w:fly(1.5, 5, 42)
  check(w:said(42) == 1, label .. "one that came after that time is held anew", w:said(42))
end

-- The in-flight tuning overlay, which only the dashboard has: while one of its selections waits to be spoken,
-- the teller reads no report.
local function select(w, waitTicks)
  _G.rfsuite.adjustmentAnnouncer.select("overlay", "function", 9, nil, w.ticks + (waitTicks or 0))
end
local function lose(w)
  w:lost(3)
  w.linkLost()
end
-- A report that stands unread as the link goes: function `fun`, value `val`.
local function unread(w, fun, val)
  select(w, 1000)
  w:fly(0.5, fun, val)
  local report = _G.rfsuite.adjustmentReport
  check(report ~= nil and report[1] == fun and report[2] == val and w:said(val) == 0,
    "overlay, control: " .. fun .. "/" .. val .. " stands unread")
  lose(w)
end

do
  local w = newWorld({ widget = true })
  firstPack(w)
  lose(w)
  -- One selection after the other for 6.5 s, each before the one before it is spoken; the 0 is never received.
  for i = 1, 13 do
    select(w)
    if i == 2 then w.nextRow = w.ticks + 100000 end
    w:fly(0.5, 5, 42)
  end
  check(w:played("inflight/fn/9.wav") == 0, "overlay, control: every selection was replaced in time")
  w:fly(3, 5, 42)
  check(w:said(42) == 1, "overlay, selections until the old report's time is over: it is not announced", w:said(42))
  check(w:played("inflight/fn/9.wav") == 1, "overlay, ... and the last selection is spoken", w:played("inflight/fn/9.wav"))
end

do
  local w = newWorld({ widget = true })
  firstPack(w)
  lose(w)
  select(w)
  for _ = 1, 16 do
    w.nextRow = 0 -- a row on every pass
    w:fly(0.05, 5, 42)
  end
  check(w:played("inflight/fn/9.wav") == 1, "overlay, the old report is put away on the passes of a selection: spoken on time",
    w:played("inflight/fn/9.wav"))
end

for _, read in ipairs({ true, false }) do
  local label = "overlay, 6/77 unread as the link goes, " .. (read and "5/42 read before it" or "none read before it")
  local function start()
    local w = newWorld({ widget = true })
    if read then firstPack(w) end
    w:fly(4)
    unread(w, 6, 77)
    return w
  end

  local w = start()
  w:fly(2.5, 6, 77)
  w:fly(2)
  check(w:said(77) == 0, label .. ": still reported after a dropout, dropped like any that waited", w:said(77))

  w = start()
  w:newPack()
  w:fly(3, 5, 42)
  check(w:said(42) == (read and 2 or 1), label .. ": 5/42 is the next pack's first report, announced", w:said(42))

  w = start()
  w:newPack()
  w:fly(3)
  w:fly(3, 6, 77)
  check(w:said(77) == 1, label .. ": the next pack's first adjustment repeats it, announced", w:said(77))

  w = start()
  w:lost(6)
  w:newPack()
  w.nextRow = 0
  w:fly(3, 6, 77)
  check(w:said(77) == 1, label .. ": ... also as its very first report", w:said(77))

  w = start()
  w:fly(2.5, 6, 78)
  check(w:said(78) == 1 and w:played("inflight/fn/6.wav") == 1, label .. ": its next value is announced, with the name never said",
    w:said(78) .. "/" .. w:played("inflight/fn/6.wav"))

  if read then
    w = start()
    w:fly(2.5, 5, 43)
    check(w:said(43) == 1 and w:played("inflight/fn/5.wav") == 2, label .. ": 5/43 after the loss is announced with its name",
      w:said(43) .. "/" .. w:played("inflight/fn/5.wav"))
  end
end

-- Not even a 0 was read before it: the teller has only just been loaded.
do
  local w = newWorld({ widget = true })
  w.nextRow = w.ticks + 1000
  w:fly(2)
  check(_G.rfsuite.adjustmentReport == nil and _G.rfsuite.adjustmentAnnouncer ~= nil, "overlay, control: loaded, nothing reported yet")
  w.nextRow = 0
  unread(w, 6, 77)
  w:newPack()
  w:fly(3, 5, 42)
  check(w:said(42) == 1, "overlay, 6/77 unread, nothing read before it: 5/42 is the next pack's first report, announced", w:said(42))
end

do
  local w = newWorld({ widget = true })
  firstPack(w)
  unread(w, 5, 50)
  w:newPack()
  w:fly(3, 5, 42)
  check(w:said(42) == 2, "overlay, 5/50 unread after 5/42: 5/42 on the next pack is announced", w:said(42))

  -- The report that ends the wait stands unread itself as the link goes a second time.
  w = newWorld({ widget = true })
  firstPack(w)
  lose(w)
  unread(w, 6, 77)
  w:fly(2.5, 6, 77)
  w:fly(2)
  w:fly(3, 5, 42)
  check(w:said(77) == 0 and w:said(42) == 2, "overlay, the link goes twice, another report unread: that one is held",
    w:said(77) .. "/" .. w:said(42))
end

-- A different report under the selections, never read, then a 0: the name is due again.
do
  local w = newWorld({ widget = true })
  firstPack(w)
  lose(w)
  for _ = 1, 6 do
    select(w)
    w:fly(0.5, 5, 43)
  end
  check(w:said(43) == 0, "overlay, control: 5/43 is not read under the selections", w:said(43))
  select(w, -1000) -- due at once, so the 0 that follows is read
  w:fly(2)
  w:fly(3, 5, 44)
  check(w:said(44) == 1 and w:played("inflight/fn/5.wav") == 2, "overlay, after an unread report and a 0 the name is said again",
    w:said(44) .. "/" .. w:played("inflight/fn/5.wav"))
end

-- The 0 passes unread under a selection: the wait for the old report is over all the same.
do
  local w = newWorld({ widget = true })
  firstPack(w)
  lose(w)
  select(w, 20)
  w:fly(0.5)
  check(w:played("inflight/fn/9.wav") == 0, "overlay, control: the 0 passes under the selection")
  w.nextRow = 0
  w:fly(3, 5, 42)
  check(w:said(42) == 2 and w:played("inflight/fn/5.wav") == 2, "overlay, after an unread 0 the same adjustment is announced with its name",
    w:said(42) .. "/" .. w:played("inflight/fn/5.wav"))
end

-- The link goes again before a selection was spoken: it is dropped, also where no report stands.
do
  local w = newWorld({ widget = true })
  firstPack(w)
  lose(w)
  w:fly(0.5, 5, 42)
  select(w)
  check(_G.rfsuite.adjustmentReport == nil, "overlay, control: no report stands as the link goes again")
  w.linkLost()
  w:lost(20)
  w:fly(3)
  check(w:played("inflight/fn/9.wav") == 0, "overlay, the link goes twice: a selection still waiting is dropped", w:played("inflight/fn/9.wav"))
end

-- The radio's instruction limit stops the call that ends the session, after any count: the report that was
-- announced before is not announced again.
if type(_G.rfsuite.adjustmentAnnouncer.linkLost) ~= "function" then
  check(false, "the teller has no call that ends the session")
else
  local stops, wrong = 0, 0
  for count = 1, 400 do
    local w = newWorld({ widget = true })
    firstPack(w)
    w:lost(3)
    local stopped = false
    -- A thread of its own: the error is raised again on every instruction from there on, so that no pcall
    -- inside goes on, and that ends with the thread.
    local call = coroutine.create(_G.rfsuite.adjustmentAnnouncer.linkLost)
    debug.sethook(call, function()
      stopped = true
      debug.sethook(call, function() error("CPU limit", 0) end, "", 1)
      error("CPU limit", 0)
    end, "", count)
    local ok, err = coroutine.resume(call)
    if not ok and err ~= "CPU limit" then check(false, "a stopped call raises nothing else", err) break end
    if not stopped then break end
    stops = stops + 1
    w.nextRow = 0
    w:fly(1.5, 5, 42)
    if w:said(42) ~= 1 then wrong = wrong + 1 end
  end
  check(stops > 40, "control: the call that ends the session was stopped", stops)
  check(wrong == 0, "stopped at any point it does not make the old report a new one", wrong .. " of " .. stops)
end

-- After the time is over the same report is a new one, and says its name.
do
  local w = newWorld()
  firstPack(w)
  w:lost(9)
  w.nextRow = 0
  w:fly(3, 5, 42)
  check(w:said(42) == 2 and w:played("inflight/fn/5.wav") == 2, "the same report after the time is over: announced with its name",
    w:said(42) .. "/" .. w:played("inflight/fn/5.wav"))
end

for _, wait in ipairs({ 0, 3, 60 }) do
  local w = newWorld()
  w:lost(wait)
  w:newPack(20)
  w:fly(3)
  check(w.rows["*Skp"] == 0, "the first pack, " .. wait .. " s after the start: no gap counted", w.rows["*Skp"])
end

do
  local w = newWorld()
  w:fly(4)
  w:newPack(100) -- frames missing on the same link
  w:fly(3)
  check(w.rows["*Skp"] == 1, "control: a gap on the link is counted", w.rows["*Skp"])
  w:lost(5)
  w:fly(3)
  check(w.rows["*Skp"] == 0, "after a lost link the gaps are counted from 0", w.rows["*Skp"])
end

for _, off in ipairs({ false, true }) do
  local w = newWorld({ off = off })
  firstPack(w)
  w:lost(5)
  local lines = 0
  for i = 1, #w.debugLines do
    if string.find(w.debugLines[i], "announcements start afresh", 1, true) then lines = lines + 1 end
  end
  check(lines == (off and 0 or 1), "announcements " .. (off and "off" or "on") .. ": lines that say they start afresh", lines)
end

do
  local w = newWorld()
  firstPack(w)
  w:fly(3)
  local count = w.rows["*Cnt"]
  w:lost(1)
  w:fly(3)
  check(w.rows["*Cnt"] > count, "a gap of 1 s: the frame count goes on", tostring(count) .. " -> " .. tostring(w.rows["*Cnt"]))
  check(w:resets() == 0, "a gap of 1 s: nothing is reset", w:resets())
end

do
  local w = newWorld()
  firstPack(w)
  w:lost(1)
  w:fly(2, 5, 42)
  check(w:said(42) == 1, "a gap of 1 s: a report still standing is not announced again", w:said(42))
end

do
  local w = newWorld()
  firstPack(w)
  w:lost(3)
  w:fly(1.5, 5, 42) -- longer than the flight controller goes on reporting it (3 s after the step)
  check(w:said(42) == 1, "a gap of 3 s in one flight: a report still standing is not announced again", w:said(42))
  w:fly(3)
  w:fly(3, 5, 43)
  check(w:said(43) == 1, "a gap of 3 s in one flight: the next adjustment is announced", w:said(43))
  check(w:played("inflight/fn/5.wav") == 2, "... with the name again, a 0 was reported in between", w:played("inflight/fn/5.wav"))
end

for _, widget in ipairs({ false, true }) do
  local w = newWorld({ widget = widget })
  firstPack(w)
  w:lost(3)
  if widget then w.linkLost() end
  w:fly(3, 5, 43)
  check(w:said(43) == 1, (widget and "dashboard, " or "") .. "an adjustment made during a gap of 3 s is announced", w:said(43))
  check(w:played("inflight/fn/5.wav") == 1, (widget and "dashboard, " or "") .. "... without the name, which was said before the gap",
    w:played("inflight/fn/5.wav"))
  w:fly(3)
  w:fly(3, 5, 43)
  -- The rule inside one connection, which this leaves alone: a repeat with only a 0 in between is no change.
  check(w:said(43) == 1, (widget and "dashboard, " or "") .. "... and repeated on the same link it is not said again", w:said(43))
end

-- The link is back within the pass that ends the old session, and brings a new adjustment with it.
do
  local w = newWorld()
  firstPack(w)
  w:fly(3)
  w:lost(1.95)
  w.adj, w.nextRow, w.backInPass = { 5, 43 }, 0, true
  w:lost(0.1)
  check(w.backInPass == nil, "control: the adjustment came with the resetting pass")
  w:fly(2, 5, 43)
  check(w:said(43) == 1, "an adjustment that comes with the resetting pass is announced", w:said(43))
end

do
  local w = newWorld()
  firstPack(w)
  w:fly(3)
  -- One pass at a time, up to the one whose settings read takes 3 s and ends with the link gone.
  w.slowPreferences = 300
  for _ = 1, 700 do
    if not w.slowPreferences then break end
    w:fly(PASS_TICKS / 100)
  end
  check(w.slowPreferences == nil, "control: a settings read took 3 s")
  w:lost(1)
  check(w:resets() == 0, "a link lost during a pass of 3 s: not yet down for 2 s", w:resets())
end

for _, standing in ipairs({ false, true }) do
  local w = newWorld()
  firstPack(w)
  if not standing then w:fly(3) end
  w:paused(20)
  w:newPack()
  w:fly(3)
  w:fly(3, 5, 42)
  check(w:said(42) == 2, "pack changed while a tool was open" .. (standing and ", the report standing" or "")
    .. ": announced again", w:said(42))
end

do
  local w = newWorld()
  firstPack(w)
  w:fly(3)
  w.slowPass = 300
  w:fly(0.5, 5, 43)
  w:fly(2.5, 5, 43)
  check(w:said(43) == 1, "a pass that takes 3 s: the adjustment made then is announced", w:said(43))
end

for _, standing in ipairs({ false, true }) do
  local w = newWorld({ widget = true })
  firstPack(w)
  check(w:said(42) == 1, "dashboard, control: announced on the first pack", w:said(42))
  if not standing then w:fly(3) end
  w:lost(3)
  w.linkLost() -- tasks/events/runtime.lua resets its runners once the link has been down for 2 s
  w:lost(2)
  w:newPack()
  w:fly(3)
  w:fly(3, 5, 42)
  check(w:said(42) == 2, "dashboard, pack changed" .. (standing and " while the report stood" or "")
    .. ": announced again", w:said(42))
end

do
  local w = newWorld({ noRssi = true })
  firstPack(w)
  w:lost(5)
  w:fly(3)
  w:fly(3, 5, 43)
  check(w:said(42) == 1 and w:said(43) == 1, "no link strength to ask for: runs as before",
    w:said(42) .. "/" .. w:said(43))
end

do
  local w = newWorld()
  w:lost(30)
  check(w:resets() == 0, "a start without a link: nothing to reset", w:resets())
  firstPack(w)
  check(w:said(42) == 1, "a start without a link: the first adjustment is announced", w:said(42))
  w:fly(3)
  w:lost(60)
  check(w:resets() == 1, "a minute without a link: reset once", w:resets())
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
