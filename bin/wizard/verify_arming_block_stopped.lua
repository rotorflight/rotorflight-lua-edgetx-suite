-- The Helicopter Setup wizard blocks arming only after the flight controller has answered that it is disarmed:
-- the command disarms an armed model. An instruction-limit stop may lose the handling of that answer, never the
-- decision that rests on it. Offline, from the repository root:
--   lua5.3 bin/wizard/verify_arming_block_stopped.lua
-- The real controller and transport; the pass that takes the answer is stopped at every instruction in turn.
local ROOT = "src/rfsuite/"
local PATHS = dofile(ROOT .. "lib/paths.lua")
function getTime() return 100 end
_G.rfsuite = { paths = PATHS, Log = { wanted = function() return true end, emitf = function() end },
  session = { fblConnected = true, mcu_id = "test-board", apiVersion = "12.10" } }
function loadScript(path) return loadfile(ROOT .. string.sub(path, #PATHS.core + 2)) end
local function load(path) return assert(loadfile(ROOT .. path))() end
local controllerChunk = assert(loadfile(ROOT .. "app/pages/helicopter_setup/controller.lua"))
local Transport = load("app/pages/helicopter_setup/transport.lua")
local H, L = load("app/pages/helicopter_setup/math.lua"), load("app/pages/helicopter_setup/labels.lua")

local function block(armed, at)
  local waiting, blocked = nil, 0
  local link = { up = true, cleaned = true, id = "test-board" }
  local queue = { clear = function() waiting = nil end }
  local runtime = { armedReading = function() return nil, false end, linkNow = function() return link end }
  runtime.getState = function() return { queue = queue, link = link, values = { mcuId = link.id }, lastConnected = true } end
  runtime.pageIdentity = function() return load("tasks/msp/page_identity.lua").new(runtime, runtime.getState()) end
  local w = controllerChunk().new(runtime, Transport, H, L)
  w.identity = "test-board"
  for _, name in ipairs({ "boxids", "status", "arming_disable" }) do w.bus:load(name) end
  local apis = w.bus.apis
  apis.boxids.parse = function() return { box_ids = { 0 } } end
  apis.status.parse = function() return { flight_mode_flags = armed and 1 or 0, arming_disable_flags = 0 } end
  function queue:add(message)
    if message.command == apis.arming_disable.writeCommand and message.isWrite then blocked = blocked + 1 end
    waiting = message
  end
  local reply = {}
  for i = 1, 40 do reply[i] = 0 end
  w:blockArming()
  local hit = false
  for _ = 1, 30 do
    local message = waiting
    waiting = nil
    if message then message.processReply(message, reply) end
    if at and message and message.command == apis.status.command then
      local n = 0
      pcall(function()
        debug.sethook(function()
          n = n + 1
          if n == at then hit = true debug.sethook() error("CPU limit", 0) end
        end, "", 1)
        w.bus:tick()
        debug.sethook()
      end)
      debug.sethook()
      if not hit then return nil end
    else
      pcall(w.bus.tick, w.bus)
    end
  end
  return blocked
end

assert(block(false) == 1, "a disarmed model gets the arming block")
assert(block(true) == 0, "an armed model gets none")
local stops, wrong, first = 0, 0, nil
for at = 1, 5000 do
  local blocked = block(true, at)
  if blocked == nil then break end
  stops = stops + 1
  if blocked > 0 then wrong, first = wrong + 1, first or at end
end
assert(stops > 20, "the stops were reached")
if wrong > 0 then
  print(string.format("FAIL an armed model got the arming block after %d of %d stops (first at %d)", wrong, stops, first))
  os.exit(1)
end
print(string.format("arming block: %d stops, none sent to an armed model", stops))
