-- A pass stopped by the radio's instruction limit at any line of the connect's battery, SmartFuel and governor tasks
-- or of lib/read_origin.lua leaves nothing of the flight controller that was connected before. And one stopped there while
-- the same flight controller is connected again leaves nothing for another one that is armed on the next link. Offline, from
-- the repository root:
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

-- The same one again behind a loss, until `task` has its request out or the pass is stopped: `hook` runs on every line
-- from the task's first call on. (Its file is loaded before that, and up to there the task has not begun.)
local function again(cmd, task, hook, stopped)
  connect()
  local value = session()[string.match(task, "^[%w_]+")]
  lose(30)
  back("A")
  w.mute[cmd] = true
  local begun = false
  local function lines(_, line) hook(debug.getinfo(2, "S").source, line) end
  local function calls()
    local at = debug.getinfo(2, "S")
    if at.what == "Lua" and string.find(at.source, "tasks/events/.*/" .. task) then begun = true debug.sethook(lines, "l") end
  end
  for _ = 1, 400 do
    local asked = #w.requests
    debug.sethook(begun and lines or calls, begun and "l" or "c") pcall(pass) debug.sethook()
    if stopped() then return value end
    for i = asked + 1, #w.requests do if w.requests[i].cmd == cmd then return value end end
  end
end

-- Stopped at each line of the task and of the proof before the request is out, and the link lost before the next pass.
-- Another one armed on the next link finds nothing. In a flight that goes on over the loss the two that the alerts go by
-- stay.
local PROOF = SPECS[4][1]
for i = 1, 3 do
  local cmd, field = SPECS[i][2], SPECS[i][3]
  local task = field .. "%.lua"
  local lines, seen = {}, {}
  again(cmd, task, function(source, line)
    -- The governor's task has a file in front of it (onconnect/tasks/).
    local file = string.match(source, "tasks/events/.*/" .. task) or string.match(source, "lib/read_origin%.lua")
    local key = file and file .. ":" .. line
    if key and not seen[key] then seen[key] = true lines[#lines + 1] = { file, line, key } end
  end, function() return false end)
  local left, gone, hits, flown, inProof = {}, {}, 0, 0, 0
  for n, at in ipairs(lines) do
    local stopped = false
    local function stop()
      stopped = false
      local value = again(cmd, task, function(source, line)
        if stopped then error("CPU limit", 0) end
        if line == at[2] and string.find(source, at[1], 1, true) then stopped = true error("CPU limit", 0) end
      end, function() return stopped end)
      return stopped and value
    end
    if stop() then
      lose(30)
      w.armed = true
      back("B")
      run(30)
      if Msp().getState().lastArmed == true then hits = hits + 1 end
      if at[1] == PROOF then inProof = inProof + 1 end
      local mode = field == "governor_config" and (session().governorMode ~= nil or session().governorFeature ~= nil)
      if session()[field] ~= nil or mode then left[#left + 1] = at[3] end
    end
    local value = i < 3 and n % 12 == 1 and stop()
    if value then
      w.armed = true
      run(20)
      local flying = Msp().getState().lastArmed == true and session().armedOnLink == true
      lose(30)
      back("A")
      run(30)
      if flying and Msp().getState().lastArmed == true then flown = flown + 1 end
      if session()[field] ~= value then gone[#gone + 1] = at[3] end
    end
  end
  check(hits == #lines and inProof > 8 and hits > inProof + 8 and (i == 3 or flown > 3), "stop, the same one again: " .. field .. ", each line was reached (control)",
    hits .. " of " .. #lines .. ", " .. inProof .. " in the proof, " .. flown .. " flown on")
  check(#left == 0, "stop, the same one again: " .. field .. ", nothing for another one armed on the next link", table.concat(left, "; "))
  if i < 3 then check(#gone == 0, "stop, the same one again: " .. field .. ", there in a flight that goes on over the loss", table.concat(gone, "; ")) end
end

-- Stopped on the line behind the answered value, before the task says that it is done: the value is no kept one, and the
-- same model armed before its next reads flies with it.
for i = 1, 3 do
  local field = SPECS[i][3]
  connect()
  local first, stopped = session()[field], false
  -- Changed elsewhere meanwhile: the mode of before is another one.
  if i == 3 then session().governorMode = 99 end
  lose(30)
  back("A")
  for _ = 1, 400 do
    debug.sethook(function()
      if stopped then error("CPU limit", 0) end
      local value, from = session()[field], (session().readFrom or {})[field]
      -- Read on this link: the governor's task puts a copy of the old one there before.
      if value ~= first and from and from.table == value and from.link == Msp().getState().link and string.find(debug.getinfo(2, "S").source, SPECS[i][1], 1, true) then
        stopped = true
        error("CPU limit", 0)
      end
    end, "l") pcall(pass) debug.sethook()
    if stopped then break end
  end
  local answered = session()[field]
  lose(30)
  w.armed = true
  back("A")
  run(30)
  check(stopped and answered ~= first and Msp().getState().lastArmed == true and session()[field] == answered and not answered.kept
    and session().governorMode ~= 99,
    "stop behind the answer: " .. field .. " is there on the next link")
end

finish()
