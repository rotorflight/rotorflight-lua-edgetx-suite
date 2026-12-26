-- Cold persistence and interrupted-write recovery for a card-only model editor.
local function loadShared(path)
  if _G.rfsuite.require then return _G.rfsuite.require(path) end
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if ok then return mod end
end

local Target = ...
if type(Target) ~= "table" then Target = loadShared("lib/settings_core/model_page_target.lua") end
if not Target then return nil end
if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_page_target.lua") end
local M = { capture = Target.capture, link = Target.link }

local function changesWriter()
  local writer = loadShared("lib/settings_core/model_changes.lua")
  if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_changes.lua") end
  return writer
end

function M.save(session, edit, changes, attempt)
  local save = loadShared("lib/settings_core/model_page_write.lua")
  if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_page_write.lua") end
  if type(save) ~= "table" then return false, "unavailable" end
  return save.apply(session, edit, changes, attempt, Target.connected, changesWriter)
end

-- A normal page edit does not load the interrupted-write recovery.
function M.recover(session, attempt, keys, section)
  local recovery = loadShared("lib/settings_core/model_change_recovery.lua")
  if type(recovery) ~= "table" then return false, "unavailable" end
  return recovery.recoverPage(session, attempt, keys, section, Target.connected, changesWriter, M.capture)
end

return M
