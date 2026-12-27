local M = {}

local function loadModule(path)
  if _G.rfsuite.require then return _G.rfsuite.require(path) end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local function emit(level, msg)
  local Log = _G.rfsuite.Log or loadModule("lib/log.lua")
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.esc.currentlimit", tostring(msg), level)
  end
end

local function logD(msg) emit("debug", msg) end

-- A scalar observation belongs to the identity and file actually read before the ESC
-- request. A later UID or a republished session cannot acquire an old observation.
local function connected(session, msp)
  local state = type(msp) == "table" and type(msp.getState) == "function" and msp.getState()
  local link = state and state.link
  if type(session) ~= "table" or session ~= _G.rfsuite.session then return nil, "no_session" end
  local id = session.mcu_id
  if id == nil or id == "" then
    return nil, state and state.values and state.values.mcuId and "unread" or "missing_mcu_id"
  end
  if type(msp) ~= "table" or type(msp.setModelPreferences) ~= "function" then return nil, "unavailable" end
  if not link or not link.up or not link.cleaned or state.lastConnected ~= true or state.armedKnown ~= true
    or state.lastArmed == true or not state.values or state.values.mcuId ~= id or link.id ~= id then
    return nil, "unread"
  end
  return state
end

local function capture(session, msp, ofPage, keys)
  if type(session) ~= "table" then return nil, "no_session" end
  local prefs = session.modelPreferences
  if type(prefs) ~= "table" then return nil, "no_model_preferences" end
  if prefs.loadError ~= nil then return nil, "unread" end
  local state, reason = connected(session, msp)
  if not state then return nil, reason end
  local visit = ofPage and state.pageVisit or nil
  if ofPage and (not visit or not visit.link or visit.link.id ~= session.mcu_id
    or type(msp.pageGivenUp) ~= "function" or msp.pageGivenUp()) then return nil, "unread" end
  local path = session.modelPreferencesFile
  local missing = path == nil and prefs.modelStoreMissing == true
  if not missing and (type(path) ~= "string" or prefs.modelStoreRead ~= true) then return nil, "unread" end
  local battery = prefs.battery
  if type(battery) ~= "table" then return nil, "unread" end
  return { session = session, msp = msp, visit = visit, link = state.link, id = session.mcu_id, path = path, missing = missing,
    limit = { value = battery[keys.KEY] }, origin = { value = battery[keys.ORIGIN_KEY] }, keys = keys, writer = M }
end

function M.captureRead(session, msp, keys)
  -- The explicit false is retained by a deferred caller. It must not be interpreted
  -- as permission to capture a replacement baseline when its reply is delivered.
  return capture(session, msp, true, keys) or false
end

local function current(session, observation, message)
  if type(observation) ~= "table" or observation.session ~= session or session.mcu_id ~= observation.id
    or session.modelPreferencesFile ~= observation.path then return false end
  local msp = observation.msp
  if _G.__rfsuite_msp_runtime_module and _G.__rfsuite_msp_runtime_module ~= msp then return false end
  local state = connected(session, msp)
  if not state or state.link ~= observation.link then return false end
  local visit = observation.visit
  if visit then
    return message and state.pageVisit == visit and message.__pageVisit == visit and message.__for == visit.link
      and message.__queuedOn == observation.link and message.__pageReadId == observation.id and visit.link.id == observation.id
      and type(msp.pageGivenUp) == "function" and not msp.pageGivenUp()
  end
  return message == nil
end

local function accepted(session, observation, message, keys)
  if type(session) ~= "table" then return nil, "no_session" end
  local prefs = session.modelPreferences
  if type(prefs) ~= "table" then return nil, "no_model_preferences" end
  if prefs.loadError ~= nil then return nil, "unread" end
  if observation == nil and message == nil then
    -- Synchronous callers have no deferred read. Capture the connected pair now.
    local msp = _G.__rfsuite_msp_runtime_module or loadModule("tasks/msp/runtime.lua")
    return capture(session, msp, false, keys)
  end
  if not current(session, observation, message) then return nil, "unread" end
  if observation.missing then
    if prefs.modelStoreMissing ~= true then return nil, "conflict" end
  elseif prefs.modelStoreRead ~= true then return nil, "unread" end
  return observation
end

local function change(key, expected, value)
  return { section = "battery", key = key, expected = expected, value = value,
    op = value == nil and "delete" or "set" }
end

local function save(session, observation, message, limit, origin)
  local Changes = loadModule("lib/settings_core/model_changes.lua")
  if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_changes.lua") end
  if type(Changes) ~= "table" or type(Changes.applyChanges) ~= "function" then return false, "unavailable" end
  local verified, reason = accepted(session, observation, message, observation.keys)
  if not verified then return false, reason end
  local baseline = session.modelPreferences
  local changes = { change(observation.keys.KEY, observation.limit, limit), change(observation.keys.ORIGIN_KEY, observation.origin, origin) }
  local ok, err, fresh, path, adopt
  if observation.missing then
    if type(Changes.initializeChanges) ~= "function" then return false, "unavailable" end
    ok, err, fresh, path, adopt = Changes.initializeChanges(observation.id, baseline, changes)
  else
    ok, err, fresh, path, adopt = Changes.applyChanges(observation.id, baseline, changes, "connected", observation.path)
  end
  if not fresh or type(adopt) ~= "function" then return false, err or "unavailable" end
  if not current(session, observation, message) or session.modelPreferences ~= baseline then return false, "unread" end
  adopt()
  observation.msp.setModelPreferences(fresh, path)
  return ok or err == "unchanged", err
end

--- Stores the limit for the flight controller that is connected, with the family that reported
--- it, and writes the file only where either is new. A page reads its block on every visit, so
--- writing unconditionally would be a card write per page open for a value that changes when the
--- ESC is reconfigured and never otherwise. The origin counts as new too: a figure typed in by
--- hand that a controller then reports unchanged is the controller's from then on.
---
--- Merge the pair into the selected file. A refused write leaves the held values alone.
function M.remember(session, limit, origin, observation, message, keys)
  local verified, reason = accepted(session, observation, message, keys)
  if not verified then return false, reason end
  if tonumber(verified.limit.value) == limit and verified.origin.value == origin then return true, "unchanged" end
  local ok, err = save(session, verified, message, limit, origin)
  logD("remember " .. tostring(limit) .. " A from " .. tostring(origin) .. ": "
    .. (ok and "saved" or ("failed: " .. tostring(err or "io"))))
  return ok, err
end

--- Removes the figure a family's page stored, for a page that has just read from that family's
--- ESC that it has no limit. Only that family's figure goes: one typed in by hand, one from another
--- family and one with no origin on file may each be right whatever this ESC says, so they stay.
--- A real limit read from the ESC still replaces any of them, in M.remember.
---
--- A caller hands this only what the ESC actually reported. A failed or partial read is not "no
--- limit" and must not get here. Nothing is written unless a figure goes, so a page visit with
--- nothing to clear costs no card write. A refused merge leaves the held figure alone.
function M.forget(session, origin, observation, message, keys)
  local verified, reason = accepted(session, observation, message, keys)
  if not verified then return false, reason end
  local previous = verified.limit.value
  if previous == nil then
    emit("trace", "forget from " .. origin .. ": nothing on file")
    return true, "unchanged"
  end
  local previousOrigin = verified.origin.value
  if previousOrigin ~= origin then
    emit("trace", "forget from " .. origin .. ": kept " .. tostring(previous) .. " A from "
      .. tostring(previousOrigin))
    return true, "kept"
  end

  local ok, err = save(session, verified, message, nil, nil)
  if not ok then
    emit("warn", "forget " .. tostring(previous) .. " A from " .. origin .. " failed: " .. tostring(err or "io"))
    return false, err
  end
  logD("forget " .. tostring(previous) .. " A from " .. origin .. ": the ESC reports no limit")
  return true, "cleared"
end

return M
