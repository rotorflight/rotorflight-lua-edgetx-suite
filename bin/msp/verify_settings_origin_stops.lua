-- A pass stopped by the radio's instruction limit at any line of the connect's battery, SmartFuel and governor tasks
-- or of lib/read_origin.lua leaves nothing of the flight controller that was connected before. Offline, from the
-- repository root:
--
--   lua5.3 bin/msp/verify_settings_origin_stops.lua [--verbose]
--
-- Exit status: 0 green, 1 failed checks, 2 invalid arguments.

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("settings origin, stopped passes")

local BATTERY, FUEL, GOVERNOR, FEATURES, ID = 32, 0x4000, 142, 36, 160
local FIELDS = { "battery_config", "smartfuel_config", "governor_config", "governorMode", "governorFeature" }

local function copy(t) local o = {} for i, b in ipairs(t) do o[i] = b end return o end
local function session() return _G.rfsuite.session end

-- A connected; from then on B answers other values.
local function connect()
  newWorld()
  local before = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = before(cmd, data)
    if w.board ~= "B" or not reply then return reply end
    reply = copy(reply)
    if cmd == BATTERY then reply[16], reply[17] = 0x88, 0x13
    elseif cmd == GOVERNOR then reply[1] = 2
    elseif cmd == FUEL then reply[2] = 33
    elseif cmd == FEATURES then reply = { 0, 0, 0, 4 } end
    return reply
  end
end

local function flat(value)
  if type(value) ~= "table" then return tostring(value) end
  local out = {}
  for k, v in pairs(value) do out[#out + 1] = tostring(k) .. "=" .. tostring(v) end
  table.sort(out)
  return table.concat(out, ",")
end
local function snapshot()
  local out = {}
  for _, f in ipairs(FIELDS) do out[f] = flat(session()[f]) end
  return out
end
-- The three records that still hold what `old` held (the mode and the bit can be the same on both boards).
local function standing(old)
  local out = {}
  for i = 1, 3 do
    local f = FIELDS[i]
    if session()[f] ~= nil and flat(session()[f]) == old[f] then out[#out + 1] = f end
  end
  return table.concat(out, " ")
end
local function missing()
  local out = {}
  for _, f in ipairs(FIELDS) do if session()[f] == nil then out[#out + 1] = f end end
  return table.concat(out, " ")
end
local function through() return connected() == false end

-- Every line of the three tasks and of the proof, B without an id and without answers; every further line of the
-- stopped pass raises, as after the radio's instruction limit.
local SPECS = {
  { "tasks/events/common/battery_config.lua", BATTERY, "battery_config" },
  { "tasks/events/common/smartfuel_config.lua", FUEL, "smartfuel_config" },
  { "tasks/events/common/governor_config.lua", GOVERNOR, "governor_config" },
  { "lib/read_origin.lua", BATTERY, "battery_config" },
}

-- B without an id behind a loss of the link, until the request `cmd` is out; `hook` runs on every line. Behind a
-- stop the passes are free, and the request has to come after it.
local function swap(cmd, hook, stopped)
  connect()
  local old = snapshot()
  lose(23)
  back("B")
  w.mute[ID], w.mute[cmd] = true, true
  for _ = 1, 400 do
    local asked, was = #w.requests, stopped()
    if was then pass() else debug.sethook(hook, "l") pcall(pass) debug.sethook() end
    for i = asked + 1, #w.requests do
      if w.requests[i].cmd == cmd and (was or not stopped()) then return old end
    end
  end
  return old
end

local bad, reached = {}, 0
for _, spec in ipairs(SPECS) do
  local file, cmd, field = spec[1], spec[2], spec[3]
  -- The lines this case runs at all, and then a stop at each of them.
  local lines, seen = {}, {}
  swap(cmd, function(_, at)
    if not seen[at] and string.find(debug.getinfo(2, "S").source, file, 1, true) then
      seen[at] = true
      lines[#lines + 1] = at
    end
  end, function() return false end)
  for _, line in ipairs(lines) do
    local stopped = false
    local old = swap(cmd, function(_, at)
      if stopped then error("CPU limit", 0) end
      if at == line and string.find(debug.getinfo(2, "S").source, file, 1, true) then
        stopped = true
        error("CPU limit", 0)
      end
    end, function() return stopped end)
    if stopped then reached = reached + 1 end
    if session()[field] ~= nil and flat(session()[field]) == old[field] then bad[#bad + 1] = file .. ":" .. line end
  end
end
check(reached > 60, "stop: the lines were reached (control)", reached)
check(#bad == 0, "stop: nothing of the first one is left", table.concat(bad, "; "))

finish()
