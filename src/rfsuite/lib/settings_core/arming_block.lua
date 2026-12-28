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
local FRESH = 2 -- so many seconds "disarmed" counts
local STANDS = 3 -- and "blocked", as the last part of a range goes out a pass behind the first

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

local function logf(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then Log.emitf("rfsuite.arming_block", level, fmt, ...) end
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
  local release, block
  local function disarmed(buf)
    local status = read(buf)
    if not status then return nil end
    -- One that stood before the save is not ours to take back: the setup assistant leaves its own where it was cut off, until
    -- the flight controller has been switched off (helicopter_setup/page.lua, onClose), and that is the same one. A computer on
    -- a cable holds one beside it. Which of the two it is cannot be told. The last look before ours has gone out counts: one
    -- before it can have been refused as too old.
    if not block.tries then
      release.kept = status.arming_disable_flags & BLOCKED ~= 0
      if release.kept then logf("info", "a block against arming stood before the save, it is not taken back") end
    end
    local armed = status.flight_mode_flags & 1 ~= 0
    logf("debug", "asked before the block: armed %s", armed)
    return not armed
  end
  local function released(buf) return blocked(buf) == false end
  release = { command = SET_ARMING_DISABLED, payload = { 0 },
    check = { command = STATUS, holds = released, simulatorResponse = free } }
  block = { command = SET_ARMING_DISABLED, label = "MSP_SET_ARMING_DISABLED", payload = { 1 }, release = release,
    check = { command = STATUS, holds = disarmed, within = FRESH, again = true, reason = "armed", simulatorResponse = free } }
  local out = { block }
  for i = 1, #steps do
    local step = steps[i]
    -- A restart of the flight controller ends the block, so an answer from before it must not let a range out.
    step.check = { command = STATUS, holds = blocked, within = STANDS, again = true, reason = "arming_block", simulatorResponse = held }
    out[i + 1] = step
  end
  return out
end

return M
