-- The ESC's own current limit, kept for the model so that the dashboard can show the current
-- as a share of it.
--
-- The value is not asked for anywhere it can be read. Three of the ten ESC families report a
-- limit in their parameter block, and a manufacturer page that has just read one hands it here;
-- the remaining seven have no such field and are the reason the same key can also be set by
-- hand, under Setup > Power > Preferences. The store is the per-model one, so the figure follows
-- the flight controller rather than the transmitter model.
--
-- Amps, always. The three families spell the limit in three different units -- AM32 in amps,
-- Scorpion and YGE in hundredths of an amp -- so each caller converts on the way in and only
-- one unit is ever written.
--
-- Nothing is read from the flight controller for this and nothing is added to the connect
-- chain: the value is a by-product of a page the pilot opened anyway.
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

--- The key one physical fact is stored under, named here so that no reader has to spell it.
M.KEY = "esc_current_limit"

--- Where the figure under M.KEY came from, kept beside it: the family whose page reported it
--- (one of M.ORIGINS' keys), or "hand" for a figure typed in under Setup > Power >
--- Preferences. A file written before the origin was kept has no such key, and that reads as
--- unknown -- never as by hand, because the figure in it may just as well have come from a
--- controller. The same store's `battery` section keeps whatever keys it is handed, so the key
--- needs no declaration there.
M.ORIGIN_KEY = "esc_current_limit_origin"
M.ORIGINS = { am32 = true, scorpion = true, yge = true }

--- Whole amps, or nil where the argument is not a limit at all. A limit of zero is not a figure
--- to remember: it would read back as a limit of nought and turn every reading into an overload.
--- What a family reports when it has no limit is its own: see the callers of M.forget.
function M.normalize(amps)
  local limit = tonumber(amps)
  if limit == nil or limit ~= limit or limit == math.huge or limit == -math.huge then return nil end
  limit = math.floor(limit + 0.5)
  if limit <= 0 then return nil end
  return limit
end

-- Power Preferences also uses the constants above. Load the card policy only for
-- an actual observation, and let the queued observation keep it through its reply.
local function loadWriter()
  local writer = loadModule("lib/settings_core/esc_current_limit_changes.lua")
  if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/esc_current_limit_changes.lua") end
  if type(writer) == "table" then return writer end
end

function M.captureRead(session, msp)
  if type(session) ~= "table" or not session.mcu_id or type(session.modelPreferences) ~= "table"
    or session.modelPreferences.loadError ~= nil then return false end
  local writer = loadWriter()
  return writer and type(writer.captureRead) == "function" and writer.captureRead(session, msp, M) or false
end

local function writerFor(observation)
  if observation == nil then return loadWriter() end
  if type(observation) == "table" then return observation.writer end
end

function M.remember(session, amps, origin, observation, message)
  local limit = M.normalize(amps)
  if limit == nil then return false, "no_limit" end
  if type(session) ~= "table" then return false, "no_session" end
  if type(session.modelPreferences) ~= "table" then return false, "no_model_preferences" end
  if session.modelPreferences.loadError ~= nil or observation == false then return false, "unread" end
  if not M.ORIGINS[origin] then origin = nil end
  local writer = writerFor(observation)
  if type(writer) ~= "table" or type(writer.remember) ~= "function" then return false, "unavailable" end
  return writer.remember(session, limit, origin, observation, message, M)
end

function M.forget(session, origin, observation, message)
  if not M.ORIGINS[origin] then return false, "unknown_origin" end
  if type(session) ~= "table" then return false, "no_session" end
  if type(session.modelPreferences) ~= "table" then return false, "no_model_preferences" end
  if observation == nil and message == nil and type(session.modelPreferences.battery) ~= "table" then return true, "unchanged" end
  if session.modelPreferences.loadError ~= nil or observation == false then return false, "unread" end
  local writer = writerFor(observation)
  if type(writer) ~= "table" or type(writer.forget) ~= "function" then return false, "unavailable" end
  return writer.forget(session, origin, observation, message, M)
end

return M
