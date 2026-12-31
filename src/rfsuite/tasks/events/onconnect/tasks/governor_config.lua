-- OnConnect task wrapper: governor_config
local M = {}

local shared = nil

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(fullPath, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

function M.wakeup(args)
  if not shared then
    shared = loadModule("tasks/events/common/governor_config.lua")
  end
  if shared and type(shared.wakeup) == "function" then
    shared.wakeup(args)
  end
end

function M.isComplete()
  return shared and type(shared.isComplete) == "function" and shared.isComplete()
end

-- Forwarded, or a failed read of the shared module would count as a completed one here.
function M.hasFailed()
  return shared and type(shared.hasFailed) == "function" and shared.hasFailed() == true
end

function M.reset()
  -- A pass stopped before it was loaded: what stands in the session is let go all the same.
  if not shared then shared = loadModule("tasks/events/common/governor_config.lua") end
  if shared and type(shared.reset) == "function" then
    shared.reset()
  end
end

return M
