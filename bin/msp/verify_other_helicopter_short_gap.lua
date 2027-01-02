-- Another helicopter answers behind a loss of the link that is too short for the event runtime to end the connection (two
-- seconds). Offline, the real dashboard, connect tasks and MSP transport, from the repository root:
--   lua5.3 bin/msp/verify_other_helicopter_short_gap.lua [--verbose]
--
--   other    battery settings and name are read from the second one once, five more records anew, and the flight behind it
--            is warned of and logged by the second one's cells;
--   same     the same flight controller is asked for its versions and its id alone, in flight for nothing until it has
--            landed, and keeps its battery settings, its flight and its line in the flight log;
--   unread   an id that does not come, or comes cut short, is no other flight controller;
--   flight   the first one's flight is closed and logged once where the link goes in flight or up to two seconds behind the
--            landing, and the second one answers disarmed;
--   long     behind a loss of three seconds who it is is asked once;
--   page     the Battery page opened 1.6 to 3 s behind the change sends the second one's capacity and cell count;
--   older    a page open since before the change sends the second one nothing, whether it is still up or closed by then;
--   again    the link lost once more while the first one's settings are being cleared;
--   stopped  eight of the passes from the one with the answer to the end of the clearing, each ended by the instruction limit
--            a quarter, half and three quarters through, and the first as soon as the link is replaced: the second one's
--            settings are there in the end.
--
-- Exit status: 0 green, 1 failed expectations.

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("another helicopter behind a short gap")

local API_VERSION, FC_VERSION, NAME, BATTERY = 1, 3, 10, 32
local SHORT, LONG = 10, 30 -- passes without a link
local NAME_A, NAME_B = nil, "Board B"
local LIMIT = "CPU limit"

-- The stand-in knows the size of the settings files alone, and the flight log checks its line by it.
local function fileSize(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local size = file:seek("end")
  file:close()
  return { size = size }
end

local function session() return _G.rfsuite.session end
local function state() return Msp().getState() end
local function cells()
  local config = session().batteryConfig or session().battery_config
  return config and config.batteryCellCount
end

-- B has seven cells in place of six and a name of its own. Both packs stand at 24.0 V: over A's warning line, under B's.
local resets
local function newPair()
  newWorld()
  _G.fstat = fileSize
  local battery = { table.unpack(FC.replies[BATTERY]) }
  battery[1], battery[2], battery[3] = 208, 7, 7
  local previous = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = previous(cmd, data)
    if w.board == "B" and cmd == NAME then return { string.byte(NAME_B, 1, #NAME_B) } end
    if w.board == "B" and cmd == BATTERY then return battery end
    if cmd == UID and w.cutShort then return { table.unpack(reply, 1, w.cutShort) } end
    return reply
  end
  _G.rfsuite.preferences = _G.rfsuite.preferences or {}
  _G.rfsuite.preferences.flightlog = { enabled = true, min_seconds = 0 }
  local events = _G.rfsuite.require("tasks/events/runtime.lua")
  local reset, seen = events.resetOtherBoard, nil
  resets = 0
  events.resetOtherBoard = function(marker)
    if marker ~= seen then seen, resets = marker, resets + 1 end
    return reset(marker)
  end
  NAME_A = session().modelName
  assert(cells() == 6 and type(NAME_A) == "string" and NAME_A ~= NAME_B, "control: the two helicopters do not differ")
end

local function settled() return state().link.id ~= nil and connected() == false and w.queue:isProcessed() end
local function swap(gap, board)
  lose(gap)
  local from = w.cycle
  back(board)
  return from
end

-- Armed for ten seconds and landed. Whether the low-voltage alert sounded: asked on an owner of its own, so that the other
-- announcements of the dashboard do not hold it back.
local function fly()
  local Audio = _G.rfsuite.require("lib/audio.lua")
  local off = {}
  for _, event in ipairs({ "governor_state", "arming_flags", "model_announcement", "pid_profile", "rate_profile", "battery_profile",
    "pack_not_full", "main_power", "smartfuel", "initial_fuel" }) do off[event] = false end
  off.voltage_alert = true
  local owner = { preferences = { audio_events = off }, state = { voltage = 24.0, armed = true, armedSeen = true }, audioState = {} }
  w.armed = true
  run(10)
  _G.__rfsuiteLastLowVoltageAt = nil
  run(100, function() Audio.process(owner, { log = function() end }) end)
  w.armed = false
  run(30)
  return (tonumber(_G.__rfsuiteLastLowVoltageAt) or 0) > 0
end

-- The flight log as "model cell-voltage", a flight each.
local function logged()
  local file = io.open(_G.rfsuite.require("lib/flight_log.lua").csvPath(), "r")
  if not file then return "" end
  local column, rows = nil, {}
  for line in file:lines() do
    local fields = {}
    for field in string.gmatch(line .. ",", "([^,]*),") do fields[#fields + 1] = field end
    if column == nil then
      for i, name in ipairs(fields) do if name == "vcel_min" then column = i end end
    else
      rows[#rows + 1] = fields[3] .. " " .. tostring(fields[column])
    end
  end
  file:close()
  return table.concat(rows, ", ")
end

local function ofB() return cells() == 7 and session().modelName == NAME_B and session().battery_config.batteryCapacity == 2000 end

-- other
for _, course in ipairs({ "one loss", "two losses, no id between them", "two losses, back and forth" }) do
  newPair()
  local label = "other, " .. course
  local first = {}
  for _, key in ipairs({ "battery_config", "governor_config", "smartfuel_config", "telemetry_config", "pilotConfig", "dataflash" }) do
    first[key] = session()[key]
    check(type(first[key]) == "table", label .. ": control, the first one's " .. key)
  end
  if course == "two losses, no id between them" then
    swap(SHORT, "B")
    w.mute[UID] = true
    run(6)
    check(state().link.id == nil, label .. ": control, no id between them", state().link.id)
  end
  local from = swap(SHORT, "B")
  check(run(300, function() return ofB() and settled() end), label .. ": the second one's settings are there",
    tostring(session().modelName) .. ", " .. tostring(cells()) .. " cells")
  for key, value in pairs(first) do
    check(type(session()[key]) == "table" and session()[key] ~= value, label .. ": read again, " .. key, session()[key])
  end
  check(got("B", from, { [BATTERY] = true, [NAME] = true }) == "32 10", label .. ": each is read once",
    got("B", from, { [BATTERY] = true, [NAME] = true }))
  check(resets == 1, label .. ": the connection begins anew once", resets)
  if course == "two losses, back and forth" then
    swap(SHORT, "A")
    check(run(300, function() return cells() == 6 and session().modelName == NAME_A and settled() end) and resets == 2,
      label .. ": and so it does on the way back", resets)
  else
    check(fly(), label .. ": its low voltage is announced")
    check(logged() == NAME_B .. " 3.43", label .. ": its flight is logged by its own cells", logged())
  end
end

-- same, on the ground; and a flight of the first one as the control for the alert and the log.
do
  newPair()
  local battery, signature = session().battery_config, session().signature
  local from = swap(SHORT, "A")
  check(run(300, settled), "same: it gives its id again")
  run(100)
  check(got("A", from) == "1 3 160", "same: asked for versions and id alone", got("A", from))
  check(session().battery_config == battery and session().signature == signature and session().modelName == NAME_A and resets == 0,
    "same: its settings stay")
  check(not fly() and logged() == NAME_A .. " 4.00", "same: control, no alert, and logged by its cells", logged())
end

-- same, in flight
for blips = 1, 2 do
  newPair()
  local label = "same, in flight, " .. blips .. " losses"
  local battery = session().battery_config
  w.armed = true
  run(50)
  local record = session().flight.current
  local from = w.cycle
  for _ = 1, blips do swap(SHORT, "A") run(15) end
  check(got("A", from) == "" and session().flight.armed and session().flight.current == record, label .. ": the flight goes on", got("A", from))
  check(session().battery_config == battery and session().mcu_id ~= nil, label .. ": with its settings")
  w.armed = false
  from = w.cycle
  check(run(300, settled), label .. ": it gives its id behind the landing")
  run(50)
  check(session().flight.last == record and logged() == NAME_A .. " 4.00", label .. ": and is logged once", logged())
  check(session().battery_config == battery and got("A", from, { [BATTERY] = true, [NAME] = true }) == "" and resets == 0,
    label .. ": nothing is read anew behind the landing", got("A", from))
end

-- unread: the id cut short or not coming, then the same one after all.
for _, how in ipairs({ "cut short", "not coming" }) do
  newPair()
  local battery = session().battery_config
  lose(SHORT)
  back("A")
  if how == "cut short" then w.cutShort = 7 else w.mute[UID] = true end
  run(150)
  check(state().link.id == nil and session().battery_config == battery and session().modelName == NAME_A and resets == 0,
    "unread, " .. how .. ": nothing is dropped", resets)
  w.cutShort, w.mute[UID] = nil, nil
  check(run(400, settled) and session().battery_config == battery and resets == 0, "unread, " .. how .. ": nor with the id behind it", resets)
end

-- flight: the change in flight, and so many passes behind the landing.
for _, landed in ipairs({ 0, 1, 2, 5, 20 }) do
  newPair()
  local label = "flight, the change " .. (landed == 0 and "in flight" or landed / PASSES_PER_SECOND .. " s behind the landing")
  w.armed = true
  run(60)
  if landed > 0 then w.armed = false run(landed) end
  lose(SHORT)
  w.armed = false
  back("B")
  check(run(300, function() return ofB() and settled() end), label .. ": the second one's settings are there")
  check(not session().flight.armed and state().lastArmed ~= true and logged() == NAME_A .. " 4.00", label .. ": closed and logged once", logged())
  check(fly() and logged() == NAME_A .. " 4.00, " .. NAME_B .. " 3.43", label .. ": and the second one's behind it", logged())
end

-- long
do
  newPair()
  local from = swap(LONG, "B")
  check(run(300, function() return ofB() and settled() end) and resets == 0
    and got("B", from, { [API_VERSION] = true, [FC_VERSION] = true, [UID] = true }) == "1 3 160", "long: who it is is asked once",
    got("B", from, { [API_VERSION] = true, [FC_VERSION] = true, [UID] = true }))
end

-- page: saved as soon as it lets itself be saved.
for _, wait in ipairs({ 16, 22, 30 }) do
  newPair()
  local label = "page, opened " .. wait / PASSES_PER_SECOND .. " s behind the change"
  swap(SHORT, "B")
  run(wait)
  reopenPage("setup_power_battery_page", false, true)
  local from = w.cycle
  run(400, function()
    if w.page.canSave == nil or w.page.canSave() == true then
      local ui = find(w.page.onSave, "ui")
      if ui and ui.config then ui.dirty = true save() return true end
    end
  end)
  outcome()
  local sent = bytes("B", from, 33)
  check(sent ~= nil and string.sub(sent, 1, 8) == "208,7,7,", label .. ": what it saves is the second one's", sent)
end

-- older: a page of the first one, changed and open over the gap, saved as soon as the second one's settings are there and at once.
for _, wait in ipairs({ 1, 8, 20, 120 }) do
  newPair()
  w.full = true
  reopenPage("setup_mixer_trims_page", false)
  editTrims()
  local from = swap(SHORT, "B")
  run(wait)
  check(wait > 1 or samePage(), "older: control, the page is still up at once behind the change")
  if samePage() then save() end
  run(150)
  check(got("B", from, PAGE_WRITES) == "", "older, saved " .. wait / PASSES_PER_SECOND .. " s behind the change: nothing is sent",
    got("B", from, PAGE_WRITES))
  check(run(300, ofB), "older, saved " .. wait / PASSES_PER_SECOND .. " s behind the change: the second one's settings are there")
end

-- again
for _, cleared in ipairs({ 1, 4, 8 }) do
  newPair()
  swap(SHORT, "B")
  check(run(60, function() return state().link.boardChanged ~= nil end), "again: control, the clearing has begun")
  run(cleared)
  check(state().link.boardChanged ~= nil, "again, " .. cleared .. " passes into it: control, it still goes on")
  swap(3, "B")
  check(run(300, function() return ofB() and settled() end), "again, " .. cleared .. " passes into it: the second one's settings are there")
end

-- stopped: `limit` is a number of instructions, a condition asked at each of them, or nil to count alone.
local function stopAt(limit)
  local count, over, stopAt = 0, false, nil
  local due = type(limit) == "function" and limit or function() return limit ~= nil and count >= limit end
  stopAt = function()
    local ok, err = pcall(function()
      debug.sethook(function()
        count = count + 1
        if debug.getinfo(2, "f").func == stopAt then return end
        over = over or due()
        if not over then return end
        error(LIMIT, 0)
      end, "", 1)
      pass()
      debug.sethook()
    end)
    debug.sethook()
    return ok or over or error(err, 0)
  end
  stopAt()
  return count
end
-- The id is asked for and answered in one pass, the first of them. `ahead`: how many passes behind the return it comes.
local ahead = 0
newPair()
swap(SHORT, "B")
assert(run(60, function()
  ahead = ahead + 1
  return (w.requests[#w.requests] or {}).cmd == UID
end), "control: the id was not asked for")
check(state().link.boardChanged ~= nil and resets == 0, "stopped: control, the clearing is asked for in that pass")
do
  newPair()
  swap(SHORT, "B")
  run(ahead - 1)
  stopAt(function() return state().link.boardChanged ~= nil end)
  check(state().link.boardChanged ~= nil and state().link.before.id == nil, "stopped: control, the link is replaced and its last one names nobody")
  check(run(300, function() return ofB() and settled() end) and resets == 1, "stopped there: the second one's settings are there", resets)
end
for _, offset in ipairs({ 0, 1, 2, 4, 5, 7, 9, 11 }) do
  local length
  for part = 0, 3 do
    newPair()
    swap(SHORT, "B")
    run(ahead - 1 + offset)
    local count = stopAt(part > 0 and math.max(1, length * part // 4) or nil)
    if part == 0 then length = count end
    check(run(300, function() return ofB() and settled() end) and resets == 1 and not session().flight.armed,
      "stopped, pass " .. offset .. ", " .. part .. " of 4: the second one's settings are there",
      tostring(session().modelName) .. ", " .. tostring(cells()) .. " cells, begun anew " .. resets)
  end
end

finish()
