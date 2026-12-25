-- Whether a radio model was deleted since something was kept for its file.
--
-- EdgeTX hands a deleted model's file name to a later one. It does not erase the file it deletes: it copies it to
-- /MODELS/DELETED under the same name, over what stood there, and removes the original (storage/modelslist.cpp,
-- removeModel, 2.11 and 2.12). So whoever keeps something for a model file takes a note of what stands there at that
-- moment, and a file there later that was not says that the model was deleted since. Where one stood there already,
-- another length says the same. Its time alone says it only to those who lose nothing by a mistake (`exact`): it changes
-- too when a card's files are copied to another card.
--
-- No sign, and everything stays as it was: a model removed on a computer, and a card or a radio that does not answer.
--
-- A model COPIED back out of that folder, and one whose deletion failed halfway, look like a deleted one. So whoever goes
-- by the sign destroys nothing.
local M = {}

local MODELS, DELETED = "/MODELS/", "/MODELS/DELETED/"
local NOTE = "%010d %04d%02d%02d%02d%02d%02d"
local NOTHING = "-"
local LENGTH = 10 -- the part of a note that is the file's length

local function log(level, fmt, ...)
  local L = _G.rfsuite and _G.rfsuite.Log
  if type(L) == "table" and type(L.emitf) == "function" then pcall(L.emitf, "rfsuite.inflight", level, fmt, ...) end
end

local function stat(path)
  if type(fstat) ~= "function" then return nil end
  local ok, info = pcall(fstat, path)
  return ok and type(info) == "table" and info or nil
end

--- What stands in the deleted folder under a model's file name, or nil where the card does not say.
function M.note(file)
  if type(file) ~= "string" or file == "" then return nil end
  local info = stat(DELETED .. file)
  if info then
    local t = type(info.time) == "table" and info.time or {}
    local function n(value) return math.floor(tonumber(value) or 0) end
    return string.format(NOTE, n(info.size), n(t.year), n(t.mon), n(t.day), n(t.hour), n(t.min), n(t.sec))
  end
  -- "Nothing there" is believed only from a card that answers for the model itself.
  return stat(MODELS .. file) and NOTHING or nil
end

--- Whether the model of that file was deleted since the note was taken. No note, or no answer now: no.
function M.since(file, noted, exact)
  if type(noted) ~= "string" or noted == "" then return false end
  local now = M.note(file)
  if now == nil or now == NOTHING or now == noted then return false end
  local gone = exact == true or string.sub(now, 1, LENGTH) ~= string.sub(noted, 1, LENGTH)
  if gone then log("debug", "%s was deleted since: noted %s, now %s", file, noted, now) end
  return gone
end

return M
