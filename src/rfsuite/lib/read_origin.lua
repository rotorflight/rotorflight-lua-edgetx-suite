-- Which flight controller the session's battery, SmartFuel and governor settings were read from.
--
-- The connect tasks clear what the session holds as their read starts, because it can be another flight
-- controller's. A model armed before the answer then flies without it. So a read that is about to start
-- keeps the value where it is proven to be this flight controller's own, and replaces it with the answer.
--
-- `session.readFrom[key]` is the proof: the table the reply set and the link it came on (the MSP runtime's
-- link object, which carries the board's id once it has answered). It is written just before the value, so a
-- call stopped in between leaves a proof that fits nothing. A value a page has put there has none.

local M = {}

function M.note(session, key, value, link)
  local from = session.readFrom
  if type(from) ~= "table" then
    from = {}
    session.readFrom = from
  end
  from[key] = { table = value, link = link }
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
--- confirmed it.
function M.unconfirm(session, key)
  local from = stamp(session, key)
  if from then from.unconfirmed = true end
end

--- Whether the value is one that was kept and whose read has brought no answer.
function M.isUnconfirmed(session, key)
  local from = stamp(session, key)
  return from ~= nil and from.unconfirmed == true
end

--- The session ends: what was kept without an answer goes with it. The next flight controller can be another one,
--- and may be armed before its own read starts.
function M.endSession(session)
  if M.isUnconfirmed(session, "battery_config") then session.battery_config = nil end
  if M.isUnconfirmed(session, "smartfuel_config") then session.smartfuel_config = nil end
  if M.isUnconfirmed(session, "governor_config") then
    session.governorMode, session.governorFeature = nil, nil
    session.governor_config = nil
  end
end

return M
