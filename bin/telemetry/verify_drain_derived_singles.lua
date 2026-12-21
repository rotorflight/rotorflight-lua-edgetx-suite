-- Run from the repository root: lua5.3 bin/telemetry/verify_drain_derived_singles.lua
-- Drive the real custom-telemetry drain with hand-made frames and read which single sensors it
-- publishes from the packed System Status / System Config words:
--   words only     with the words arriving and no single, the arming flags, rescue and governor state
--                  and the three profile numbers are published under the singles' own ids, with the
--                  values the words carry;
--   single arrives once a single arrives, it is published as sent and never derived again, until a
--                  lost link resets the decoder;
--   stale disarm   a disarmed derived arming state is not taken from the frames waiting after a pause
--                  of the background script, as the word itself is not;
--   armed pass     the armed-state pass derives the arming flags from the newest word only when no
--                  frame of the pass carries the real flags.
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. detail) or ""))
  end
end

local bit32 = {
  band = function(a, b) return a & b end,
  bor = function(a, b) return a | b end,
  lshift = function(a, n) return (a << n) & 0xFFFFFFFF end,
  rshift = function(a, n) return (a & 0xFFFFFFFF) >> n end,
  extract = function(a, f, w) return (a >> f) & ((1 << w) - 1) end,
  btest = function(a, b) return (a & b) ~= 0 end,
}

local ARM, RESC, GOV, PID, RTE, BAT = 0x1202, 0x1204, 0x1205, 0x1211, 0x1212, 0x1214
local STAT, SCFG = 0x1230, 0x1231
local WIDTH = { [STAT] = 4, [SCFG] = 4 }

-- System Status: armed, rescue 3 (climb), governor 4 (active). System Config: profiles 2 / 3 / 1.
local STAT_ARMED = 1 | (3 << 21) | (4 << 25)
local STAT_DISARMED = (0 << 21) | (0 << 25)
local SCFG_WORD = 2 | (3 << 3) | (1 << 6)

-- One custom telemetry frame: destination, origin, frame id, then (sensor id, value) entries; the
-- words take four bytes, big-endian, every other entry one.
local function frame(id, entries)
  local data = { 0, 0, id }
  for _, e in ipairs(entries) do
    data[#data + 1] = (e[1] >> 8) & 0xFF
    data[#data + 1] = e[1] & 0xFF
    local width = WIDTH[e[1]] or 1
    for b = width - 1, 0, -1 do data[#data + 1] = (e[2] >> (8 * b)) & 0xFF end
  end
  return data
end

local function newDrain()
  local h = { published = {}, queued = {}, frames = 0 }
  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.bit32 = bit32
  env.rfsuite = { loadMode = "t", paths = dofile("src/rfsuite/lib/paths.lua") }
  env.getValue = function() return nil end
  env.setTelemetryValue = function(id, _, _, value, _, _, name)
    h.published[#h.published + 1] = { id = id, value = value, name = name }
  end
  local crsf = { popFrame = function() return table.remove(h.queued, 1) end }
  local function oneByte(data, pos) return data[pos], pos + 1 end
  local function fourBytes(data, pos)
    return (data[pos] << 24) | (data[pos + 1] << 16) | (data[pos + 2] << 8) | data[pos + 3], pos + 4
  end
  local decoder = {
    [ARM] = { name = "ARM", dec = oneByte }, [RESC] = { name = "Resc", dec = oneByte },
    [GOV] = { name = "Gov", dec = oneByte }, [PID] = { name = "PID#", dec = oneByte },
    [RTE] = { name = "RTE#", dec = oneByte }, [BAT] = { name = "BAT#", dec = oneByte },
    [STAT] = { name = "STAT", dec = fourBytes }, [SCFG] = { name = "SCFG", dec = fourBytes },
  }
  env.loadScript = function(path)
    if string.find(path, "rf2tlm_sensors.lua", 1, true) then return function() return decoder end end
    if string.find(path, "crsf.lua", 1, true) then return function() return crsf end end
    error("unexpected module: " .. path)
  end
  h.env = env
  h.drain = assert(loadfile("src/rfsuite/tasks/events/telemetry_bg/drain.lua", "t", env))()
  function h:push(entries)
    self.frames = self.frames + 1
    self.queued[#self.queued + 1] = frame(self.frames % 256, entries)
  end
  function h:values(id)
    local values = {}
    for _, e in ipairs(self.published) do
      if e.id == id then values[#values + 1] = e.value end
    end
    return values
  end
  function h:last(id)
    local v = self:values(id)
    return v[#v]
  end
  function h:name(id)
    for i = #self.published, 1, -1 do
      if self.published[i].id == id then return self.published[i].name end
    end
  end
  function h:clear() self.published = {} end
  -- Load both modules and end with a pass that empties the queue, so later frames are fresh.
  function h:prime(t, decodeAll)
    self.drain.wakeup(t, decodeAll); self.drain.wakeup(t + 0.1, decodeAll); self.drain.wakeup(t + 0.2, decodeAll)
    return t + 0.2
  end
  return h
end

local function scenario(name, run)
  local ok, err = pcall(run)
  check(ok, name .. " runs without error", ok and nil or tostring(err))
end

scenario("words_only", function()
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { STAT, STAT_ARMED }, { SCFG, SCFG_WORD } })
  h.drain.wakeup(t + 0.1)
  check(h:last(ARM) == 1, "words_only: arming flags derived as armed", tostring(h:last(ARM)))
  check(h:last(RESC) == 3, "words_only: rescue state derived", tostring(h:last(RESC)))
  check(h:last(GOV) == 4, "words_only: governor state derived", tostring(h:last(GOV)))
  check(h:last(PID) == 2 and h:last(RTE) == 3 and h:last(BAT) == 1, "words_only: profiles derived",
    tostring(h:last(PID)) .. "/" .. tostring(h:last(RTE)) .. "/" .. tostring(h:last(BAT)))
  check(h:name(ARM) == "ARM" and h:name(GOV) == "Gov" and h:name(BAT) == "BAT#",
    "words_only: published under the singles' own names", tostring(h:name(ARM)))
  -- Disarm: a fresh frame with the disarmed word.
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 0.2)
  check(h:last(ARM) == 0 and h:last(GOV) == 0 and h:last(RESC) == 0, "words_only: the disarm follows the word")
end)

scenario("single_arrives", function()
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { STAT, STAT_ARMED } })
  h.drain.wakeup(t + 0.1)
  check(h:last(ARM) == 1, "single_arrives: derived before the single", tostring(h:last(ARM)))
  -- The real arming flags (ARMED | WAS_EVER_ARMED = 3) arrive in a later frame.
  h:push({ { ARM, 3 }, { GOV, 4 } })
  h.drain.wakeup(t + 0.2)
  check(h:last(ARM) == 3, "single_arrives: the real single is published as sent", tostring(h:last(ARM)))
  h:clear()
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 3.0)
  check(#h:values(ARM) == 0 and #h:values(GOV) == 0, "single_arrives: never derived again once it arrived",
    "ARM " .. #h:values(ARM) .. ", Gov " .. #h:values(GOV))
  check(h:last(RESC) == 0, "single_arrives: a single that never arrived is still derived", tostring(h:last(RESC)))
  -- A lost link resets the decoder: derived again until the single shows up again.
  h.drain.reset()
  t = h:prime(4.0)
  h:clear()
  h:push({ { STAT, STAT_ARMED } })
  h.drain.wakeup(t + 0.1)
  check(h:last(ARM) == 1, "single_arrives: derived again after a lost link", tostring(h:last(ARM)))
end)

scenario("single_in_same_frame", function()
  -- The single first in the frame: the derived value never goes out.
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { ARM, 3 }, { STAT, STAT_ARMED } })
  h.drain.wakeup(t + 0.1)
  local arm = h:values(ARM)
  check(#arm == 1 and arm[1] == 3, "single_in_same_frame: only the real single is published",
    table.concat(arm, ","))
end)

scenario("stale_disarm", function()
  local h = newDrain()
  local t = h:prime(0.1, true)
  h:push({ { STAT, STAT_ARMED } })
  h.drain.wakeup(t + 0.1, true)
  check(h:last(ARM) == 1, "stale_disarm: armed derived")
  -- The background script pauses; a disarmed word waits in the queue.
  h:push({ { STAT, STAT_DISARMED } })
  h:clear()
  h.drain.wakeup(t + 5.0, true)
  check(#h:values(ARM) == 0 and #h:values(STAT) == 0,
    "stale_disarm: no derived disarm from the frames waiting after the pause",
    "ARM " .. #h:values(ARM) .. ", STAT " .. #h:values(STAT))
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 5.1, true)
  check(h:last(ARM) == 0, "stale_disarm: the next pass takes the derived disarm", tostring(h:last(ARM)))
end)

scenario("armed_pass", function()
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { STAT, STAT_ARMED } })
  local _, found = h.drain.wakeupArmingFlags(t + 0.1)
  check(found == "STAT", "armed_pass: the word is the source", tostring(found))
  check(h:last(ARM) == 1, "armed_pass: arming flags derived from the newest word", tostring(h:last(ARM)))
  check(#h:values(GOV) == 0, "armed_pass: nothing but the arming flags is derived in this pass")
  -- Control: real flags in an older frame of the pass -- nothing derived, the flags rule.
  local g = newDrain()
  local u = g:prime(0.1)
  g:push({ { ARM, 1 } })
  g:push({ { STAT, STAT_ARMED } })
  g.drain.wakeupArmingFlags(u + 0.1)
  local arm = g:values(ARM)
  check(#arm == 1 and arm[1] == 1, "armed_pass: real flags in an older frame are published, not derived",
    table.concat(arm, ","))
end)

scenario("derived_disarm_replaced_by_newer_armed_word", function()
  -- A derived disarm on the radio; then a pass with an older real disarm and a newer armed word.
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 0.1)
  check(h:last(ARM) == 0, "derived_disarm: derived disarm on the radio", tostring(h:last(ARM)))
  h:push({ { ARM, 0 } })
  h:push({ { STAT, STAT_ARMED } })
  h.drain.wakeupArmingFlags(t + 0.2)
  check(h:last(ARM) == 1, "derived_disarm: the newer armed word replaces the derived disarm", tostring(h:last(ARM)))
  -- Control: real flags on the radio before (not derived) -- the older stale disarm is still held back
  -- and nothing is derived over the real flags.
  local g = newDrain()
  local u = g:prime(0.1)
  g:push({ { ARM, 0 }, { STAT, STAT_DISARMED } })
  g.drain.wakeup(u + 0.1)
  g:clear()
  g:push({ { ARM, 0 } })
  g:push({ { STAT, STAT_ARMED } })
  g.drain.wakeupArmingFlags(u + 0.2)
  check(#g:values(ARM) == 0, "derived_disarm: real flags are not overwritten from the word", table.concat(g:values(ARM), ","))
end)

scenario("stale_single_held_back", function()
  -- A derived disarm on the radio; after a pause an old real disarm is held back as stale. It must not
  -- stop the next armed word from reaching the arming flags.
  local h = newDrain()
  local t = h:prime(0.1, true)
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 0.1, true)
  check(h:last(ARM) == 0, "stale_single: derived disarm on the radio", tostring(h:last(ARM)))
  h:push({ { ARM, 0 } })
  h.drain.wakeup(t + 5.0, true)
  h:push({ { STAT, STAT_ARMED } })
  h.drain.wakeup(t + 5.1, true)
  check(h:last(ARM) == 1, "stale_single: the armed word still reaches the arming flags", tostring(h:last(ARM)))
end)

scenario("armed_pass_between_full_passes", function()
  -- Word 0 in a full pass, word 1 in an armed-state pass, word 0 again in a full pass, inside two seconds.
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 0.1)
  h:push({ { STAT, 1 } })
  h.drain.wakeupArmingFlags(t + 0.2)
  check(h:last(ARM) == 1, "armed_between: armed in the armed-state pass", tostring(h:last(ARM)))
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 0.3)
  check(h:last(ARM) == 0, "armed_between: the disarm follows at once", tostring(h:last(ARM)))
end)

scenario("single_gone", function()
  -- The single stops arriving (a save dropped it) without a lost link: derived again after a while.
  local h = newDrain()
  local t = h:prime(0.1)
  h:push({ { ARM, 3 }, { STAT, STAT_ARMED } })
  h.drain.wakeup(t + 0.1)
  h:clear()
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 5.0)
  check(#h:values(ARM) == 0, "single_gone: not derived while the single is recent")
  h:push({ { STAT, STAT_DISARMED } })
  h.drain.wakeup(t + 12.0)
  check(h:last(ARM) == 0, "single_gone: derived again once the single has not arrived for a while", tostring(h:last(ARM)))
end)

if failures > 0 then
  print(string.format("FAILED %d of %d checks", failures, checks))
  os.exit(1)
end
print(string.format("PASS %d checks", checks))
