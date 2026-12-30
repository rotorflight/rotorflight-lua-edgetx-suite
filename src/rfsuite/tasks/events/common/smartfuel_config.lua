-- Shared task: smartfuel_config read
local M = {}

local done = false
-- True when the request ended without an answer it could use; see hasFailed().
local failed = false
local requestSent = false
-- True once what stood in the session as this task began is marked as kept or gone; see reset().
local settled = false
local smartfuelConfigApi = nil
local Log = nil
local ApiVersion = nil
local waitingLogged = false

local function apiVersionReady(v)
  return v ~= nil and v ~= "" and tostring(v) ~= "0"
end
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

function M.wakeup()
  if Log == nil then
    Log = loadShared("lib/log.lua") or false
  end
  if ApiVersion == nil then
    ApiVersion = loadModule("lib/api_version.lua") or false
  end

  if done or requestSent then return end

  local root = _G and _G.rfsuite
  if type(root) ~= "table" then return end
  local session = root.session
  if type(session) ~= "table" then return end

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
  if Origin and Origin.own(session, "smartfuel_config", link) then
    Origin.unconfirm(session, "smartfuel_config", link, Log)
  else
    session.smartfuel_config = nil
  end
  local stood = session.smartfuel_config
  settled = true

  -- Do not block the onconnect pipeline when API version is still unknown.
  -- SmartFuel page itself can read/write once API becomes available.
  if not apiVersionReady(session.apiVersion) then
    session.smartfuel_config = nil
    done = true
    if (not waitingLogged) and type(Log) == "table" and type(Log.emit) == "function" then
      pcall(Log.emit, "rfsuite.tasks.smartfuel", "skip smartfuel_config (api unknown)", "debug")
      waitingLogged = true
    end
    return
  end

  -- Ethos parity: SMARTFUEL_CONFIG is available from API >= 12.0.9.
  local apiVersion = ApiVersion and ApiVersion.parse and ApiVersion.parse(session.apiVersion)
  if not (ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(apiVersion, { 12, 0, 9 })) then
    session.smartfuel_config = nil
    done = true
    if type(Log) == "table" and type(Log.emit) == "function" then
      pcall(Log.emit, "rfsuite.tasks.smartfuel", "skip smartfuel_config (api=" .. tostring(session.apiVersion) .. " < 12.0.9)", "debug")
    end
    return
  end

  requestSent = true

  if not smartfuelConfigApi then
    smartfuelConfigApi = loadModule("tasks/msp/api/smartfuel_config.lua")
  end
  if not msp or not smartfuelConfigApi then
    done = true
    return
  end

  if not mspState or not mspState.queue then
    done = true
    return
  end

  mspState.queue:add({
    client = "events",
    command = smartfuelConfigApi.command,
    simulatorResponse = smartfuelConfigApi.simulatorResponse,
    timeout = 5.0,
    -- Bounded below the task timeout in tasks/events/common/runner.lua, so this read
    -- is given up by the queue before the runner re-queues the task that owns it.
    maxRetries = 2,
    processReply = function(self, buf)
      local data = smartfuelConfigApi.parse(buf)
      if type(data) == "table" then
        if Origin then Origin.note(session, "smartfuel_config", data, self and self.__for or link) end
        session.smartfuel_config = data
      else
        -- A reply the parser rejects carries none of the data, so it counts as failed, like no reply.
        failed = true
        if session.smartfuel_config == stood then session.smartfuel_config = nil end
      end
      done = true
      if type(Log) == "table" and type(Log.emit) == "function" then
        if type(data) == "table" then
          pcall(Log.emit, "rfsuite.tasks.smartfuel", "smartfuel_config received", "debug")
        else
          pcall(Log.emit, "rfsuite.tasks.smartfuel", "smartfuel_config reply rejected by parser", "warn")
        end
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
      -- "refused" is the board answering that it does not offer this command: the firmware compiles
      -- MSP2_GET_SMARTFUEL_CONFIG only with USE_SMARTFUEL, and a build without it answers with an error. The request
      -- then counts as skipped, as on an MSP API version without it. Any other end (no answer,
      -- withheld, cancelled) leaves the task without what it asked for.
      failed = reason ~= "refused"
      -- Refused, the model's own battery preferences count, as without the command.
      if not failed and session.smartfuel_config == stood then session.smartfuel_config = nil end
      done = true
      if type(Log) == "table" and type(Log.emit) == "function" then
        pcall(Log.emit, "rfsuite.tasks.smartfuel", "smartfuel_config read failed", "warn")
      end
    end
  })
end

function M.isComplete()
  return done
end

--- True when the task finished without what its request was for: the flight controller never
--- answered it. The runner counts such a task as failed, not complete.
function M.hasFailed()
  return failed
end

function M.reset()
  local session = _G.rfsuite and _G.rfsuite.session
  if not settled and type(session) == "table" then
    Origin = Origin or loadShared("lib/read_origin.lua")
    if Origin then Origin.letGo(session, "smartfuel_config", Log) end
  end
  done = false
  failed = false
  requestSent = false
  settled = false
  waitingLogged = false
end

return M
