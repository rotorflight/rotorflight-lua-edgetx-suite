-- lib/settings_core/save_reasons.lua
-- The sentence a pilot reads when a save does not go through. Saves are refused with short
-- tokens -- the save pipeline's (tasks/msp/save_pipeline.lua M.start) and a page's own -- and most
-- pages pass the token on as their notice's message. Known reasons have translated sentences
-- here; unrecognized reason tokens use a generic sentence, and their raw values go to the log.
--
-- Shared settings code: loaded through _G.rfsuite.require, and only once a save has not gone
-- through. It keeps no state.
--
-- sentence(reason): the standalone sentence for the reason.
-- message(o): the replacement sentence for a refused reportSave outcome with a bare token,
--   "MSP write failed", or a named `o.reason`. Returns nil to keep the page's message.
--   The caller's outcome is never modified.
local M = {}

local UNKNOWN = "@i18n(app.save_reason.unknown)@"
local pipeline = {
  busy = "@i18n(app.save_reason.busy)@",
  armed = "@i18n(app.model_armed_save_blocked)@",
  payload = "@i18n(app.save_reason.payload)@",
  invalid_payload = "@i18n(app.save_reason.payload)@",
  -- Ended by the identity read before any write (tasks/msp/save_pipeline.lua queueIdentity).
  fc_unanswered = "@i18n(app.save_reason.fc_unanswered)@",
  other_board = "@i18n(app.save_reason.other_board)@",
  -- Ended before the first write because the active profile is no longer the one the page read.
  profile_changed = "@i18n(app.save.profile_changed)@"
}

function M.sentence(reason)
  return pipeline[reason] or UNKNOWN
end

function M.message(o)
  if o.ok == true then return nil end
  local reason = o.reason
  if type(reason) ~= "string" then
    local message = o.message
    if type(message) ~= "string" or not (string.match(message, "^[%l][%l%d_]*$")
      or message == "MSP write failed") then
      return nil
    end
    reason = message
  end
  local message = M.sentence(reason)
  local Log = _G.rfsuite and _G.rfsuite.Log
  if message == UNKNOWN and type(Log) == "table" and type(Log.emit) == "function" then
    Log.emit("rfsuite.save", "save notice: no sentence for " .. reason, "warn")
  end
  return message
end

return M
