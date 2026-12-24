-- The flight controller's own block against arming, held around the writes of a save. It takes a mode range as it is written,
-- and arms there and then where the switch stands in a range of ARM (rotorflight-firmware fc/rc_controls.c). While the block
-- stands and ARM is on, it notes the switch (ARMING_DISABLED_ARM_SWITCH, fc/core.c), and arms only after ARM was off once.
--
--   desc.steps = Block.around(steps)     -- a save of tasks/msp/save_pipeline.lua
--
-- MSP_SET_ARMING_DISABLED disarms a model that is armed, so the flight controller says right before it that it is not. Each
-- write goes out only while the block stands, and the pipeline takes it back however the save ends.
local M = {}

local SET_ARMING_DISABLED, STATUS = 99, 101
local BLOCKED = 1 << 16 -- ARMING_DISABLED_MSP, fc/runtime_config.h
-- "Disarmed" counts for so many seconds, and so many answered releases end a save before which a block stood already.
local FRESH, LOOKS = 2, 3

-- Not from the shared cache, where it would stay for good: it goes with this module. A save can outlive the tool, and the
-- dashboard's state has to name the load mode itself (lib/require.lua).
local Status
local function statusApi()
  if not Status then
    local root = _G.rfsuite
    local chunk = loadScript(root.paths.core .. "/tasks/msp/api/status.lua", root.loadMode or "t")
    Status = type(chunk) == "function" and chunk() or nil
  end
  return Status
end

-- nil: an answer that says nothing of it.
local function read(buf)
  local api = statusApi()
  if not api or type(buf) ~= "table" or #buf < 21 or buf[16] ~= 0 then return nil end
  return api.parse(buf)
end

local function blocked(buf)
  local status = read(buf)
  if not status then return nil end
  return status.arming_disable_flags & BLOCKED ~= 0
end

-- What EdgeTX's simulator hears, where no flight controller answers.
local function sample(flag)
  local bytes = {}
  for i = 1, 30 do bytes[i] = 0 end
  bytes[20] = flag
  return bytes
end

function M.around(steps)
  local free, held = sample(0), sample(1)
  -- A computer on a cable holds a block of its own, and the flag goes only with the last of them.
  local before, looks = false, 0
  local function disarmed(buf)
    local status = read(buf)
    if not status then return nil end
    before = status.arming_disable_flags & BLOCKED ~= 0
    return status.flight_mode_flags & 1 == 0
  end
  local function released(buf, answered)
    local stands = blocked(buf)
    if stands and answered then looks = looks + 1 end
    return stands == false or stands == true and before and looks >= LOOKS
  end
  local out = { { command = SET_ARMING_DISABLED, label = "MSP_SET_ARMING_DISABLED", payload = { 1 },
    check = { command = STATUS, holds = disarmed, within = FRESH, reason = "armed", simulatorResponse = free },
    release = { command = SET_ARMING_DISABLED, payload = { 0 },
      check = { command = STATUS, holds = released, simulatorResponse = free } } } }
  for i = 1, #steps do
    local step = steps[i]
    step.check = { command = STATUS, holds = blocked, repeats = true, reason = "arming_block", simulatorResponse = held }
    out[i + 1] = step
  end
  return out
end

return M
