-- Shared task: read governor_config
local M = {}

local done = false
-- True when the request ended without an answer it could use; see hasFailed().
local failed = false
local requestSent = false
-- True once what stood in the session as this task began is marked as kept or gone; see reset().
local settled = false
local governorConfigApi = nil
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
  -- As a table of its own: the governor pages read the board again once the session's is no longer theirs.
  local kept = nil
  if Origin and Origin.own(session, "governor_config", link) then
    kept = {}
    for k, v in pairs(session.governor_config) do kept[k] = v end
    Origin.note(session, "governor_config", kept, session.readFrom.governor_config.link)
  else
    session.governorMode = nil
    session.governorFeature = nil
  end
  session.governor_config = kept
  if kept then Origin.unconfirm(session, "governor_config", link, Log) end
  settled = true
  local function dropStood()
    if session.governor_config ~= kept then return end
    session.governor_config, session.governorMode, session.governorFeature = nil, nil, nil
  end

  -- Load the MSP governor_config API
  if not governorConfigApi then
    governorConfigApi = loadModule("tasks/msp/api/governor_config.lua")
  end
  if not msp or not governorConfigApi then
    done = true
    return
  end

  if not mspState or not mspState.queue then
    done = true
    return
  end

  requestSent = true

  if type(Log) == "table" and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.tasks.governor", "MSP request for governor_config (cmd=" .. tostring(governorConfigApi.command) .. ") via queue", "debug")
  end

  local queue = mspState.queue
  queue:add({
    client = "events",
    command = governorConfigApi.command,
    simulatorResponse = governorConfigApi.simulatorResponse,
    timeout = 5.0,
    -- Bounded below the task timeout in tasks/events/common/runner.lua, so this read
    -- is given up by the queue before the runner re-queues the task that owns it.
    maxRetries = 2,
    processReply = function(self, buf)
      local data = governorConfigApi.parse(buf)
      if data then
        if Origin then Origin.note(session, "governor_config", data, self and self.__for or link) end
        session.governorMode = data.gov_mode -- first: no answered table stands beside the mode of before
        session.governor_config = data
      else
        -- A reply the parser rejects carries none of the data, so it counts as failed, like no reply.
        failed = true
        dropStood()
      end
      done = true
      if type(Log) == "table" and type(Log.emit) == "function" then
        pcall(Log.emit, "rfsuite.tasks.governor", "governor_config received (mode=" .. tostring(data and data.gov_mode or "?") .. ")", "debug")
      end
      -- The GOVERNOR feature bit trails the configuration instead of lengthening the connect chain:
      -- the task is complete with the stored mode, and the readers show OFF once this reply says the
      -- feature is off. Until then, or if it fails, they keep the stored mode.
      local featureConfigApi = loadModule("tasks/msp/api/feature_config.lua")
      if featureConfigApi then
        queue:add({
          client = "events",
          command = featureConfigApi.command,
          simulatorResponse = featureConfigApi.simulatorResponse,
          timeout = 5.0,
          maxRetries = 0,
          processReply = function(_, featureBuf)
            local features = featureConfigApi.parse(featureBuf)
            if features and session == (_G.rfsuite and _G.rfsuite.session) then
              session.governorFeature = (features.enabledFeatures & (1 << 26)) ~= 0
            end
          end,
          errorHandler = function(_, reason)
            -- Unknown again without its answer, and the stored mode shows. An arm that drops the request leaves it.
            if reason ~= "cleared" and session == (_G.rfsuite and _G.rfsuite.session) then session.governorFeature = nil end
            if type(Log) == "table" and type(Log.emit) == "function" then pcall(Log.emit, "rfsuite.tasks.governor", "feature_config read failed", "warn") end
          end
        })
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
      if reason == "refused" then dropStood() end
      failed = true
      done = true
      if type(Log) == "table" and type(Log.emit) == "function" then pcall(Log.emit, "rfsuite.tasks.governor", "governor_config read failed", "warn") end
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
    if Origin and not Origin.letGo(session, "governor_config", Log) then
      session.governorMode, session.governorFeature = nil, nil
    end
  end
  done = false
  failed = false
  requestSent = false
  settled = false
end

return M
