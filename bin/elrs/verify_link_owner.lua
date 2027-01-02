-- The ELRS task uses the actual shared save pipeline. A scripted queue exercises
-- exact caller cancellation, the send boundary and late reply callbacks.
-- No real receiver or flight controller is used here.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local queued, cleared, clockAsked = {}, {}, 0
local link = {up = true, cleaned = true}
local queue = {}
function queue:add(item) queued[#queued + 1] = item end
function queue:clear(client) cleared[#cleared + 1] = client end
local armCount = 0
local runtime = {getState = function() return {queue = queue, values = {}, link = link, lastConnected = true} end,
  linkNow = function() return link end}
local modules = { ["tasks/msp/runtime.lua"] = runtime, ["tasks/events/runtime.lua"] = {},
  ["lib/armed.lua"] = {isArmed = function() return false end, changeCount = function() return armCount end},
  ["lib/log.lua"] = {}, ["lib/elrs_config.lua"] = {invalidate = function() end, release = function() end} }
local function requireModule(path)
  if not modules[path] then modules[path] = assert(loadfile("src/rfsuite/" .. path))() end
  return modules[path]
end
_G.rfsuite = {session = {}, require = requireModule, Log = {emit = function() end, wanted = function() return false end}}
_G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
_G.getTime = function() return 0 end
_G.loadScript = function(path)
  local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"))
  return function() return requireModule(relative) end
end
assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
local task = requireModule("app/pages/tools/diagnostics/elrs_link/elrslink_task.lua")
local pipeline = requireModule("tasks/msp/save_pipeline.lua")
local api = requireModule("tasks/msp/api/telemetry_config.lua")
local function upvalue(fn, name, set)
  for i = 1, 100 do
    local key, value = debug.getupvalue(fn, i)
    if not key then break end
    if key == name then
      if set ~= nil then debug.setupvalue(fn, i, set) end
      return value
    end
  end
  error("missing production upvalue: " .. name)
end
local finalize = upvalue(task.wakeup, "finalize")

local function start(matching, force)
  task.reset()
  queued, cleared = {}, {}
  local raw = {table.unpack(api.simulatorResponse)}
  if matching then raw[8], raw[9], raw[10], raw[11], raw[12] = 1, 244, 1, 4, 0 end
  api.publishRecord(rfsuite.session, api.parse(raw), {link = link}, runtime)
  task.start(task.MODE_ELRS_TO_ROTORFLIGHT, nil, force)
  upvalue(finalize, "moduleRateLabel", "500Hz")
  upvalue(finalize, "moduleRatioLabel", "1:4")
  finalize()
  -- A save with a write first asks for the flight controller's clock (MSP_TX_INFO). It has none here, so that is all of it.
  local first = queued[1]
  if first and first.command == 187 and first.sendIf(first) then
    table.remove(queued, 1)
    clockAsked = clockAsked + 1
    first.processReply(first, {0, 0})
  end
end

local function dispatch(message)
  if not message.sendIf(message) then
    message.errorHandler(message, "withheld")
    return false
  end
  message.processReply(message, {})
  return true
end

task.setOwner("wizard", function() return true end)
start(false)
equal(clockAsked, 1, "owned: the clock is asked for in front of the write (control)")
equal(#queued, 1, "owned: the FC write is queued")
equal(queued[1].client, "wizard", "owned: the write carries the owner's client")
equal(queued[1].payload[9], 244, "owned: the rate's low byte is on the wire")
equal(queued[1].payload[11], 4, "owned: the ratio is on the wire")
local write = queued[1]
task.reset()
equal(pipeline.isActive(), false, "leaving releases the exact shared run")
equal(write.sendIf(write), false, "leaving withholds the owner's queued write")
write.processReply(write, {})
equal(#queued, 1, "a late reply after leaving commits nothing")
equal(#cleared, 0, "leaving does not clear unrelated queue clients")

local allowed = true
task.setOwner("wizard", function() return allowed end)
start(false)
write = queued[1]
allowed = false
write.processReply(write, {})
local commit = queued[2]
equal(commit and dispatch(commit), false, "an owner that no longer allows it withholds the commit")
task.wakeup()
equal(pipeline.isActive(), false, "a stopped owner releases the slot")

allowed = true
start(false)
write = queued[1]
armCount = armCount + 2 -- an intervening arm and disarm
write.processReply(write, {})
commit = queued[2]
equal(commit and dispatch(commit), false, "a changed arming count withholds EEPROM even after disarm")
task.wakeup()
equal(pipeline.isActive(), false, "a changed arming count releases the shared run")

-- No external owner is still a valid caller. Its task owns the exact ticket.
task.setOwner(nil, nil)
start(false)
write = queued[1]
equal(dispatch(write), true, "no owner: the first write goes out")
equal(#queued, 2, "no owner: the EEPROM commit follows the reply")
equal(queued[2].command, 250, "no owner: the second message is the commit")
equal(dispatch(queued[2]), true, "no owner: EEPROM answered")
equal(task.getStatus(), "status_rotorflight_updated", "no owner: acknowledged save completes")
task.reset()
equal(#cleared, 0, "no owner: reset clears no unrelated clients")

-- Writes above went out and were cut in front of their store, and nothing restarts in here: a restart is still owed.
start(true)
equal(#queued, 1, "standalone matching parameters are stored where a cut write still owes a restart")
task.reset()
local shared = rfsuite.tasks.savePipeline
shared.restartOwed = nil
start(true)
equal(#queued, 0, "standalone matching parameters send no write or EEPROM")
start(true, true)
equal(#queued, 1, "Set on both explicitly commits matching running values")
equal(queued[1].command, 250, "matching commit has no telemetry rewrite")
equal(dispatch(queued[1]), true, "matching commit is acknowledged")
equal(task.getStatus(), "status_rotorflight_updated", "matching commit completes")
start(true, true)
commit = queued[1]
task.reset()
equal(commit.sendIf(commit), false, "cancelled matching commit is withheld")
commit.processReply(commit, {})
equal(#queued, 1, "cancelled matching commit's late reply sends nothing else")

-- What is stored and used only from the next start on stays owed until somebody sees to the restart.
task.setOwner("wizard", function() return true end, true)
start(true, true)
dispatch(queued[1])
equal(task.restartOwed(), nil, "restart: values the flight controller runs already owe none")
start(false)
dispatch(queued[1])
equal(task.restartOwed(), nil, "restart: nothing owed before the store")
dispatch(queued[2])
local owed = task.restartOwed()
equal(owed ~= nil and owed.saved, true, "restart: owed once the changed values are stored")
task.reset()
equal(task.restartOwed(), owed, "restart: a reset does not forget it")
task.restartTaken()
equal(task.restartOwed(), nil, "restart: taken over")
-- Written, and its store lost: the values run by then are the new ones, so the next sync finds no difference.
start(false)
dispatch(queued[1])
queued[2].errorHandler(queued[2], "max_retries")
task.wakeup()
equal(task.restartOwed(), nil, "restart: none for a write that was not stored")
start(true)
equal(#queued == 1 and queued[1].command, 250, "restart: the next sync stores what a lost one left, without being told to")
for _, commands in pairs(shared.restartOwed or {}) do commands[212] = true end -- a servo rate, lost the same way
if queued[1] then dispatch(queued[1]) end
equal(pipeline.unstored(212, true), true, "restart: the owner takes over its own alone")
equal((task.restartOwed() or {}).saved, true, "restart: owed by the commit that stores what a lost one left")
task.restartTaken()
start(true)
equal(#queued, 0, "restart: the owner sees to it, so the sync behind that one has nothing to store")
-- A pass stopped between the end of the run and the caller's result: the reset finds what was stored.
start(false)
dispatch(queued[1])
shared.run.result = { status = "done", saved = true, background = true }
task.reset()
equal((task.restartOwed() or {}).saved, true, "restart: a result not handed over yet is not lost")
task.restartTaken()
shared.run = nil
-- An owner that does not restart leaves it to the save pipeline.
task.setOwner("page", function() return true end)
start(false)
dispatch(queued[1])
dispatch(queued[2])
equal(task.restartOwed(), nil, "restart: not the task's where the pipeline restarts")
equal(shared.owedRestart ~= nil, true, "restart: the pipeline has it")
shared.owedRestart = nil
task.setOwner(nil, nil)
task.reset()

-- The shared save refuses to begin: nothing was written, so the record read before stays.
local begin, asked, held, readBefore = pipeline.startBackground, 0, nil, nil
pipeline.startBackground = function() asked, held = asked + 1, rfsuite.session.telemetryConfigRecord return false end
local go = task.start
task.start = function(...) readBefore = rfsuite.session.telemetryConfigRecord return go(...) end
start(false)
task.start = go
pipeline.startBackground = begin
equal(#queued, 0, "refused: nothing goes out")
equal(asked, 1, "refused: the shared save was asked (control)")
equal(readBefore ~= nil and held == nil, true, "refused: the record is held back while it is asked (control)")
equal(rfsuite.session.telemetryConfigRecord == readBefore, true, "refused: the record read before stays")
task.reset()

print(string.format("ELRS link owner: %d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
