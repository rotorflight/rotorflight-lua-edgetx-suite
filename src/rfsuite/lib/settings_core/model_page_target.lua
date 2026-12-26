-- A card-only page's edit belongs to the accepted model file that supplied its rows.
-- Keep the raw scalar baseline, including absence, independently of the displayed defaults.
local M = {}

local function loadShared(path)
  if _G.rfsuite.require then return _G.rfsuite.require(path) end
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if ok then return mod end
end

local function getRuntime()
  return _G.__rfsuite_msp_runtime_module or loadShared("tasks/msp/runtime.lua")
end

function M.link()
  local runtime = getRuntime()
  local state = runtime and runtime.getState and runtime.getState()
  local link = state and state.link
  if link and link.up and link.cleaned and state.lastConnected == true then return link end
end

local function connected(session, attempt)
  if type(session) ~= "table" or session ~= _G.rfsuite.session then return nil, nil, "missing_mcu_id" end
  local runtime = getRuntime()
  local target = loadShared("lib/settings_core/model_target.lua")
  if type(target) ~= "table" or type(target.resolve) ~= "function" or type(runtime) ~= "table" or type(runtime.getState) ~= "function" then
    return nil, nil, "unavailable"
  end
  local id, prefs, reason = target.resolve(session, "connected", runtime)
  if reason and not (attempt and reason == "unread" and prefs == attempt.baseline
      and id == attempt.id and session.modelPreferencesFile == attempt.path
      and prefs.modelStorePending == attempt) then return nil, nil, reason end
  local state = runtime.getState()
  local link = state and state.link
  -- The runtime's proven identity still counts during flight. These pages write only the card.
  if not link or not link.up or not link.cleaned or state.lastConnected ~= true
    or link.id ~= id or not state.values or state.values.mcuId ~= id
    or type(runtime.setModelPreferences) ~= "function" then return nil, nil, "unread" end
  return id, prefs, nil, runtime
end

function M.capture(session, keys, section)
  local id, prefs, reason = connected(session)
  local data = prefs and prefs[section or "battery"]
  if reason or type(data) ~= "table" then return nil end
  local edit = { id = id, path = session.modelPreferencesFile, section = section }
  -- The audio page has an existing policy for an unchanged owned level that
  -- disappeared from a genuinely new accepted connection view. Keep identity
  -- evidence without retaining the previous whole settings table.
  if section == "audio_events" then edit.source = setmetatable({prefs}, {__mode = "v"}) end
  if prefs.modelStoreMissing == true then
    edit.missing = true
  elseif prefs.modelStoreBroken == true then
    edit.broken = true
  elseif prefs.modelStoreRead ~= true then
    return nil
  end
  if not edit.missing and type(edit.path) ~= "string" then return nil end
  if not edit.missing then
    edit.expected = {}
    for _, key in ipairs(keys) do edit.expected[key] = { value = data[key] } end
  end
  return edit
end

M.connected = connected

return M
