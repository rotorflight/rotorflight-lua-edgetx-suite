-- Which flight controller the session's battery, SmartFuel and governor settings were read from.
--
-- The connect tasks clear what the session holds as their read starts, because it can be another flight
-- controller's. A model armed before the answer then flies without it. So a read that is about to start
-- keeps the value where it is proven to be this flight controller's own, and replaces it with the answer.
--
-- `session.readFrom[key]` is the proof: the table the reply set and the link it came on (the MSP runtime's
-- link object, which carries the board's id once it has answered). It is written just before the value, so a
-- call stopped in between leaves a proof that fits nothing, and a value that was only kept still counts as such
-- (`kept`). A value a page has put there has none.

local M = {}

-- Written behind what it reports, so that a call stopped here has done its work. Only where a read starts on a
-- kept value and where a session ends with one: nothing on an ordinary pass.
local function say(log, fmt, ...)
  if type(log) == "table" and type(log.emitf) == "function" then pcall(log.emitf, "rfsuite.tasks.origin", "debug", fmt, ...) end
end

function M.note(session, key, value, link)
  local from = session.readFrom
  if type(from) ~= "table" then
    from = {}
    session.readFrom = from
  end
  from[key] = { table = value, link = link, kept = M.isUnconfirmed(session, key) and session[key] or nil }
end

local function stamp(session, key)
  local from = type(session.readFrom) == "table" and session.readFrom[key] or nil
  if from and from.link and from.table ~= nil and from.table == session[key] then return from end
end

--- Whether the value under `key` was read from the flight controller on `link`: on this very link, or on
--- another one whose board gave the same id. A board that has not said who it is proves nothing.
function M.own(session, key, link)
  local from = stamp(session, key)
  if not from or not link or not link.up or not link.cleaned then return false end
  return from.link == link or (link.id ~= nil and from.link.id == link.id)
end

--- A read has started and `own` kept the value: until the answer replaces it, nothing on this link has
--- confirmed it. It goes on being shown and warned by, but nothing is written on the strength of it: the battery
--- profiles can have been given other capacities since, and a choice by capacity would reach another profile. Nor
--- is anything decided by it for the whole connection, as the check for a full pack is (`kept`, lib/audio.lua).
function M.unconfirm(session, key, link, log)
  local from = stamp(session, key)
  if not from then return end
  from.table.readIdentity, from.table.kept = nil, true
  from.unconfirmed = true
  say(log, "%s kept while it is read again: %s", key, from.link == link and "read on this link" or "read on an earlier link, same id")
end

--- Whether the value is one that was kept and whose read has brought no answer.
function M.isUnconfirmed(session, key)
  local from = type(session.readFrom) == "table" and session.readFrom[key] or nil
  local value = session[key]
  if from == nil or value == nil then return false end
  if from.table ~= value then return from.kept == value end
  from.kept = nil -- the note's own value has come: the one before it is let go
  return from.unconfirmed == true
end

--- The session ends: what was kept without an answer goes with it. The next flight controller can be another one,
--- and may be armed before its own read starts.
function M.endSession(session, log)
  -- Each goes right behind its own check: a call stopped on the way is not made again.
  local battery = M.isUnconfirmed(session, "battery_config")
  if battery then session.battery_config = nil end
  local fuel = M.isUnconfirmed(session, "smartfuel_config")
  if fuel then session.smartfuel_config = nil end
  local governor = M.isUnconfirmed(session, "governor_config")
  if governor then
    session.governorMode, session.governorFeature = nil, nil
    session.governor_config = nil
  end
  if battery or fuel or governor then
    say(log, "session ends, kept without an answer and dropped:%s%s%s", battery and " battery_config" or "",
      fuel and " smartfuel_config" or "", governor and " governor_config" or "")
  end
end

return M
