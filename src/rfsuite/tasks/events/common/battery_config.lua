-- Shared task: read battery_config
local M = {}

local done = false
-- True when the request ended without an answer it could use; see hasFailed().
local failed = false
local requestSent = false
-- True once what stood in the session as this task began is marked as kept or gone; see reset().
local settled = false
local batteryConfigApi = nil
local Log = nil
local MspRuntime = nil
local Origin = nil

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(fullPath, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

-- The logger and the MSP runtime are one instance per Lua state. The runner drops this module when
-- its task completes and loads it again the next time the event fires, so a bare loadScript here
-- would read and compile those files again every time; lib/require.lua hands back the loaded one.
local function loadShared(path)
  local req = _G.rfsuite and _G.rfsuite.require
  if type(req) == "function" then return req(path) end
  return loadModule(path)
end

function M.wakeup(args)
  if Log == nil then
    Log = loadShared("lib/log.lua") or false
  end

  if done then return end

  local root = _G and _G.rfsuite
  if type(root) ~= "table" then return end
  local session = root.session
  if type(session) ~= "table" then return end

  if requestSent then return end

  if MspRuntime == nil then
    MspRuntime = loadShared("tasks/msp/runtime.lua") or false
  end
  if Origin == nil then
    Origin = loadShared("lib/read_origin.lua") or false
  end
  local msp = MspRuntime or nil
  local mspState = msp and type(msp.getState) == "function" and msp.getState() or nil
  local link = mspState and mspState.link or nil
  -- What the session holds can be another flight controller's. It goes as this read starts, unless it is
  -- proven to be this one's own (lib/read_origin.lua): then it stays until the answer, so that a model armed
  -- before that flies on it.
  if Origin and Origin.own(session, "battery_config", link) then
    Origin.unconfirm(session, "battery_config", link, Log)
  else
    session.battery_config = nil
  end
  -- The pages keep the same table under this second name, and readers take it first.
  session.batteryConfig = nil
  local stood = session.battery_config
  settled = true

  -- Load the MSP battery_config API
  if not batteryConfigApi then
    batteryConfigApi = loadModule("tasks/msp/api/battery_config.lua")
  end
  if not msp or not batteryConfigApi then
    done = true
    return
  end

  if not mspState or not mspState.queue then
    done = true
    return
  end

  requestSent = true

  if type(Log) == "table" and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.tasks.battery", "MSP request for battery_config (cmd=" .. tostring(batteryConfigApi.command) .. ") via queue", "debug")
  end

  mspState.queue:add({
    client = "events",
    command = batteryConfigApi.command,
    simulatorResponse = batteryConfigApi.simulatorResponse,
    timeout = 5.0,
    -- Bounded below the task timeout in tasks/events/common/runner.lua, so this read
    -- is given up by the queue before the runner re-queues the task that owns it.
    maxRetries = 2,
    processReply = function(self, buf)
      local data = batteryConfigApi.parse(buf)
      if data then
        if Origin then Origin.note(session, "battery_config", data, self and self.__for or link) end
        session.batteryConfig = nil
        session.battery_config = data
      else
        -- A reply the parser rejects carries none of the data, so it counts as failed, like no reply.
        failed = true
        if session.battery_config == stood then session.battery_config = nil end
      end
      done = true
      if type(Log) == "table" and type(Log.emit) == "function" then
        pcall(Log.emit, "rfsuite.tasks.battery", "battery_config received", "debug")
      end
    end,
    errorHandler = function(msg, reason)
      -- "cleared" is the queue dropping this request, not the flight controller refusing it:
      -- nothing was sent, so the request is still owed. Leaving the task incomplete with its latch
      -- open is what lets the runner ask for it again on a later pass.
      if reason == "cleared" then
        requestSent = false
        return
      end
      -- Answered, but not with this: nothing of the old one counts. No answer says nothing about it, and it is
      -- asked for again (driveBatteryReask, tasks/events/runtime.lua).
      if reason == "refused" and session.battery_config == stood then session.battery_config = nil end
      failed = true
      done = true
      if type(Log) == "table" and type(Log.emit) == "function" then pcall(Log.emit, "rfsuite.tasks.battery", "battery_config read failed", "warn") end
    end
  })
end

function M.isComplete()
  return done
end

--- True when the task finished without what its request was for: the flight controller refused
--- it or never answered. The runner counts such a task as failed, not complete.
function M.hasFailed()
  return failed
end

function M.reset()
  local session = _G.rfsuite and _G.rfsuite.session
  if not settled and type(session) == "table" then
    Origin = Origin or loadShared("lib/read_origin.lua")
    if Origin then Origin.letGo(session, "battery_config", Log) end
    session.batteryConfig = nil
  end
  done = false
  failed = false
  requestSent = false
  settled = false
end

return M
