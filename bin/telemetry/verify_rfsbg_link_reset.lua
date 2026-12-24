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
--     never received: it is not announced a second time, also not while no pack is connected;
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
    rows = {}, spoken = {}, debugLines = {} }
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
      playEventFile = function() end, playRawFile = function() end,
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

-- The same with the old report not read before the link goes again: a selection holds the teller until the
-- old report's time is over.
do
  local w = newWorld()
  firstPack(w)
  w:lost(3)
  _G.rfsuite.adjustmentAnnouncer.select("test", "function", 6, nil, w.ticks + 600)
  w:fly(0.5, 5, 42)
  check(type(_G.rfsuite.adjustmentReport) == "table", "control: the old report stands unread as the link goes again")
  w:lost(9)
  check(w:said(42) == 1, "the link goes twice, the old report unread: it is not announced", w:said(42))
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
end

for _, widget in ipairs({ false, true }) do
  local w = newWorld({ widget = widget })
  firstPack(w)
  w:lost(3)
  if widget then w.linkLost() end
  w:fly(3, 5, 43)
  check(w:said(43) == 1, (widget and "dashboard, " or "") .. "an adjustment made during a gap of 3 s is announced", w:said(43))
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
