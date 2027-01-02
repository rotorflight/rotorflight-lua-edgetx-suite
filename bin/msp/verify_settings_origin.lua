-- The battery, SmartFuel and governor settings in the session belong to the flight controller on the link, while
-- they are read again as well. Offline, from the repository root:
--
--   lua5.3 bin/msp/verify_settings_origin.lua [--verbose]
--
-- The real dashboard, MSP runtime and connect tasks run against two scripted flight controllers, A and B, which
-- answer other values. One stub clock step (0.1 s) per pass.
--
--   same      landed after a loss of telemetry and armed again at EVERY pass of the connect: the settings are there;
--   other     another flight controller: with its id lost none of the first one's stand once its reads have ended;
--   never confirmed  a read that brought no answer: with the end of the link the kept settings go, so that
--             another flight controller armed before its own reads does not warn by them;
--   short gap telemetry away for less than two seconds, so that the connect tasks do not run again: the settings
--             stay as they are, none of them is asked for, and #1446's sequence behind it finds them. Another flight controller
--             that gives its id begins the connection anew, one that does not is taken for the same;
--   late id   its own settings stay when its id comes after them;
--   lost      no answer for the same one: the old settings stay, and the battery's are asked for again;
--   refused   answered, but not with the settings: the old ones go;
--   asked again  the same for the second request, and a reply stopped half way leaves the old ones missing still;
--   again     the connect tasks run again on the same link: the fresh battery table is the one that is read;
--   log       a debug line per value kept and one for what the session's end drops, none on the passes between;
--   page      what a page has read stays, and a governor page sees that the board was read again.
-- A pass stopped by the instruction limit: bin/msp/verify_settings_origin_stops.lua.
--
-- Exit status: 0 green, 1 failed checks, 2 invalid arguments.

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("settings origin")

local BATTERY, FUEL, GOVERNOR, FEATURES, ID = 32, 0x4000, 142, 36, 160
local FIELDS = { "battery_config", "smartfuel_config", "governor_config", "governorMode", "governorFeature" }

local function copy(t) local o = {} for i, b in ipairs(t) do o[i] = b end return o end
local function session() return _G.rfsuite.session end

-- A connected; from then on B answers other values.
local function connect(withoutId)
  newWorld(withoutId)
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
  -- Neither is a setting: a value that is kept loses the one and is marked with the other (below, "lost").
  for k, v in pairs(value) do if k ~= "readIdentity" and k ~= "kept" then out[#out + 1] = tostring(k) .. "=" .. tostring(v) end end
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

-- The board answers the read `cmd` with an error from here on; answers how often it has.
local function refuse(cmd)
  local push, refusals = Stubs.onPush, 0
  Stubs.onPush = function(frameType, p)
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local version = (p[3] >> 5) & 3
      local at = version == 3 and 4 or 5
      if ((p[at] or 0) | ((p[at + 1] or 0) << 8)) == cmd then
        refusals = refusals + 1
        local frame = { 0xEA, 0xC8, (version << 5) | 0x10 | 0x80 }
        for _, b in ipairs(version == 3 and { cmd & 0xFF, cmd >> 8, 0 } or { 0, cmd & 0xFF, cmd >> 8, 0, 0 }) do frame[#frame + 1] = b end
        Stubs.pushFrame(0x7B, frame)
        return true
      end
    end
    return push(frameType, p)
  end
  return function() return refusals end
end

local function armedState() return Msp().getState().lastArmed == true end

for _, how in ipairs({ "in flight", "on the ground" }) do
  local bad, seen = {}, 0
  for wait = 3, 45 do
    connect()
    if how == "in flight" then w.armed = true run(40) lose(30) else lose(40) w.armed = true end
    back("A")
    run(70)
    w.armed = false
    run(wait)
    local landed = not armedState()
    w.armed = true
    run(12)
    if landed and armedState() then seen = seen + 1 end
    if missing() ~= "" then bad[#bad + 1] = wait / 10 .. " s: " .. missing() end
  end
  check(seen == 43, "same: telemetry lost " .. how .. ", landed and armed again each time (control)", seen)
  check(#bad == 0, "same: telemetry lost " .. how .. ", the settings are there", table.concat(bad, "; "))
end

do
  for _, first in ipairs({ "with its id", "without an id" }) do
    connect(first == "without an id")
    local old = snapshot()
    -- As the Battery page leaves it: one table under both names.
    session().batteryConfig = session().battery_config
    check(old.battery_config ~= "nil" and old.governor_config ~= "nil", "other: the first one, " .. first .. ": its settings are there (control)")
    lose(60)
    back("B")
    for _, cmd in ipairs({ ID, BATTERY, FUEL, GOVERNOR }) do w.mute[cmd] = true end
    run(20)
    run(1400, through)
    check(through() and standing(old) == "" and session().governorMode == nil and session().batteryConfig == nil,
      "other: without an id and without answers, none of the first one's, " .. first, standing(old))
  end
end

-- The same after a loss while a page's table stands under both names and the board's own read is lost.
do
  connect()
  local page = { batteryCellCount = 9 }
  session().battery_config, session().batteryConfig = page, page
  lose(60)
  back("A")
  w.mute[BATTERY] = true
  run(20)
  run(900, through)
  check(session().battery_config == nil and session().batteryConfig == nil, "page: one written before the loss proves nothing and goes")
end

for lost = 0, 5 do
  connect()
  lose(60)
  back("B")
  w.mute[ID] = lost
  run(20)
  run(900, through)
  run(150)
  check(session().mcu_id ~= nil and missing() == "", "late id: " .. lost .. " tries lost, its own settings are there", missing())
end

do
  connect()
  local old = snapshot()
  -- What the quick menu's battery profile and a picked pack write by the capacities of this table (applyProfile).
  local function writesProfile()
    local config = session().battery_config
    return config ~= nil and (_G.rfsuite.require("lib/battery_pick.lua").applyProfile(1, { evidence = config.readIdentity }))
  end
  check(writesProfile() == true, "lost: a battery profile is written by a table that was read (control)")
  run(100)
  lose(60)
  back("A")
  for _, cmd in ipairs({ BATTERY, FUEL, GOVERNOR }) do w.mute[cmd] = true end
  run(20)
  run(1400, through)
  check(not writesProfile(), "lost: none is written by one that was only kept, its capacities may have moved to other profiles")
  -- The page of profiles drawn from the kept table is drawn again once the table is the read one, or its buttons go on being
  -- refused. The menu is not: in the rolling style a finger that is down would be released over the new rows. A press there is
  -- refused until the list is opened again.
  local function keys()
    local widget = { state = { battery_config = session().battery_config, connectionReady = true, batteryProfile = 1 } }
    return _G.rfsuite.require("widgets/dashboard/battery_profile_menu.lua").renderKey(widget),
      _G.rfsuite.require("widgets/dashboard/fullscreen_menu.lua").renderKey(widget)
  end
  local pageKept, menuKept = keys()
  -- The check for a full pack is made once per connection, and the notices of the cell count go by it: it waits for the
  -- settings that were read, the number of cells can be another one by now.
  local function packJudged()
    local memo = {}
    _G.rfsuite.require("lib/audio.lua").packNotFull({ voltage = 23.4, batteryCellCount = 6, batteryCellSource = "sensor" }, memo, {})
    return memo.packJudged == true
  end
  session().armedOnLink = nil
  check(not packJudged(), "lost: no verdict on the pack by settings that were only kept")
  check(standing(old) == "battery_config smartfuel_config governor_config", "lost: the same one's settings stay", standing(old))
  local table0 = session().battery_config
  -- A page that has saved puts a copy of its record there, and that is what the board has now.
  local saved = {}
  for k, v in pairs(table0 or {}) do saved[k] = v end
  session().battery_config, session().batteryConfig = saved, saved
  check(table0 ~= nil and packJudged(), "lost: a verdict by what a page has saved from them")
  session().battery_config, session().batteryConfig = table0, nil
  w.mute = {}
  run(300)
  check(session().battery_config ~= table0 and session().battery_config ~= nil, "lost: the battery's are asked for again and read")
  check(writesProfile() == true, "lost: and a battery profile is written by them again")
  check(packJudged(), "lost: it is given once they are read")
  local pageRead, menuRead = keys()
  check(pageRead ~= pageKept, "lost: and the page of profiles is drawn again", pageRead)
  check(menuRead == menuKept, "lost: the menu is not, under a finger", menuRead)
end

-- The connect read is lost and the second request (battery_config_reask.lua) is answered, but not with the settings; or a
-- reply is stopped behind its note, before its value.
for _, how in ipairs({ "refused", "damaged", "stopped" }) do
  connect()
  local first = session().battery_config
  lose(60)
  back("A")
  w.mute[BATTERY] = true
  run(20)
  run(1400, through)
  check(session().battery_config == first, "asked again, " .. how .. ": kept until then (control)")
  local refusals
  if how == "refused" then
    refusals = refuse(BATTERY)
  elseif how == "damaged" then
    local answer = FC.dynamicReply
    FC.dynamicReply = function(cmd, data) if cmd == BATTERY then return { 1, 2 } end return answer(cmd, data) end
  else
    local there, Origin = pcall(_G.rfsuite.require, "lib/read_origin.lua")
    if there and Origin then Origin.note(session(), "battery_config", {}, Msp().getState().link) end
  end
  w.mute = {}
  run(300)
  if refusals then check(refusals() > 0, "asked again, refused: by the board (control)", refusals()) end
  if how == "stopped" then
    check(session().battery_config ~= nil and session().battery_config ~= first, "asked again, stopped: the kept one still counts as missing")
  else
    check(session().battery_config == nil, "asked again, " .. how .. ": the old settings go", flat(session().battery_config))
  end
end

-- The board answers the fuel settings with an error: no SmartFuel in this build.
do
  connect()
  lose(60)
  back("A")
  local refusals = refuse(FUEL)
  run(20)
  run(900, through)
  check(refusals() > 0 and through(), "refused: the board refused them and the connect is through (control)", refusals())
  check(session().smartfuel_config == nil and session().battery_config ~= nil, "refused: the old fuel settings go", flat(session().smartfuel_config))
end

for _, answered in ipairs({ true, false }) do
  connect()
  local old = { batteryCellCount = 6 }
  session().batteryConfig = old
  local first = session().battery_config
  if not answered then w.mute[BATTERY] = true end
  _G.rfsuite.require("tasks/events/runtime.lua").rerunOnconnect()
  run(3)
  run(900, through)
  if answered then
    check((session().batteryConfig or session().battery_config) ~= old and session().battery_config ~= first, "again: the fresh battery table is read")
  else
    w.mute = {}
    run(300)
    check(session().battery_config ~= nil and session().battery_config ~= first, "again: a lost read is asked for again")
  end
end

do
  connect()
  local governor = session().governor_config
  lose(60)
  back("A")
  w.mute[GOVERNOR] = true
  run(20)
  run(900, through)
  check(session().governor_config ~= governor and flat(session().governor_config) == flat(governor),
    "page: the kept governor settings are a table of their own")
  connect()
  local mine = { batteryCellCount = 7 }
  lose(60)
  back("A")
  w.mute[BATTERY] = true
  run(900, function()
    for _, r in ipairs(w.requests) do if r.cmd == BATTERY and r.at > w.cycle - 2 then return true end end
  end)
  session().battery_config, session().batteryConfig = mine, mine
  run(900, through)
  check(session().battery_config == mine and session().batteryConfig == mine, "page: what a page has read meanwhile stays")
end

do
  connect()
  local old = snapshot()
  lose(60)
  back("A")
  for _, cmd in ipairs({ BATTERY, FUEL, GOVERNOR }) do w.mute[cmd] = true end
  run(20)
  run(1400, through)
  check(standing(old) == "battery_config smartfuel_config governor_config", "never confirmed: kept while the link stands (control)", standing(old))
  lose(60)
  w.armed = true
  back("B")
  run(60)
  check(armedState() and standing(old) == "" and session().governorMode == nil, "never confirmed: gone with the link", standing(old))
end

-- The connect tasks do not run again behind a short gap, so nothing may be dropped or taken for missing there.
for _, gap in ipairs({ 3, 10, 18 }) do
  for _, who in ipairs({ "A", "B", "B without its id" }) do
    local board = string.sub(who, 1, 1)
    connect()
    local old = snapshot()
    local battery, fuel, governor = session().battery_config, session().smartfuel_config, session().governor_config
    lose(gap)
    back(board)
    if who == "B without its id" then w.mute[ID] = true end
    local from = w.cycle
    run(300)
    local asked = 0
    for _, r in ipairs(w.requests) do
      if r.at > from and (r.cmd == BATTERY or r.cmd == FUEL or r.cmd == GOVERNOR) then asked = asked + 1 end
    end
    if who == "B" then
      check(missing() == "" and standing(old) == "" and asked == 3, "short gap: " .. gap / 10 .. " s, B behind it, its own are read",
        "missing " .. missing() .. ", A's " .. standing(old) .. ", asked " .. asked)
    else
      check(session().battery_config == battery and session().smartfuel_config == fuel and session().governor_config == governor
        and asked == 0, "short gap: " .. gap / 10 .. " s, " .. who .. " behind it, the settings stay", missing() .. " asked " .. asked)
    end
    if board == "A" then
      w.armed = true
      run(40)
      w.armed = false
      run(30)
      lose(60)
      w.armed = true
      back("A")
      run(60)
      check(missing() == "", "short gap: " .. gap / 10 .. " s, then a flight, a loss, armed again: the settings are there", missing())
    end
  end
end

-- Counted where the lines are handed to the logger, whatever its level lets through.
do
  connect()
  local Log = _G.rfsuite.require("lib/log.lua")
  local emitf, lines = Log.emitf, {}
  Log.emitf = function(tag, level, fmt, ...)
    if tag == "rfsuite.tasks.origin" then lines[#lines + 1] = level .. " " .. string.format(fmt, ...) end
    return emitf(tag, level, fmt, ...)
  end
  run(300)
  check(#lines == 0, "log: nothing while the link stands", table.concat(lines, "; "))
  lose(60)
  back("A")
  for _, cmd in ipairs({ BATTERY, FUEL, GOVERNOR }) do w.mute[cmd] = true end
  run(20)
  run(1400, through)
  run(300)
  local kept = {}
  for _, line in ipairs(lines) do kept[#kept + 1] = string.match(line, "^debug (%S+) kept while it is read again: read on an earlier link, same id$") end
  table.sort(kept)
  check(#lines == 3 and table.concat(kept, " ") == "battery_config governor_config smartfuel_config", "log: one line per value kept", table.concat(lines, "; "))
  lose(60)
  back("B")
  run(60)
  check(lines[4] == "debug session ends, kept without an answer and dropped: battery_config smartfuel_config governor_config" and lines[5] == nil,
    "log: one line for what the end of the session drops", table.concat(lines, "; ", 4))
  Log.emitf = emitf
end

finish()
