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
--   `o.fallback` stands in for the generic sentence where the reason has none of its own.
--   The caller's outcome is never modified.
local M = {}

local UNKNOWN = "@i18n(app.save_reason.unknown)@"
local pipeline = {
  busy = "@i18n(app.save_reason.busy)@",
  armed = "@i18n(app.model_armed_save_blocked)@",
  armed_unknown = "@i18n(widgets.dashboard.inflight_fc_arm_unknown)@",
  arming_block = "@i18n(app.save_reason.arming_block)@",
  payload = "@i18n(app.save_reason.payload)@",
  invalid_payload = "@i18n(app.save_reason.payload)@",
  -- Ended by the identity read before any write (tasks/msp/save_pipeline.lua queueIdentity).
  fc_unanswered = "@i18n(app.save_reason.fc_unanswered)@",
  other_board = "@i18n(app.save_reason.other_board)@",
  read_required = "@i18n(app.save.read_required)@",
  cancelled = "@i18n(app.save_reason.cancelled)@",
  page_changed = "@i18n(app.save.page_changed)@",
  loaded_data_missing = "@i18n(app.save.read_required)@",
  read_failed = "@i18n(app.read_failed)@",
  -- A write outside the pipeline (tasks/msp/page_identity.lua queueVerifiedPageWrite).
  write_unconfirmed = "@i18n(app.save_reason.write_unconfirmed)@",
  write_refused = "@i18n(app.save_reason.write_refused)@",
  write_not_sent = "@i18n(app.save_reason.write_not_sent)@",
  -- Ended before the first write because the active profile is no longer the one the page read.
  profile_changed = "@i18n(app.save.profile_changed)@"
}

function M.sentence(reason)
  return pipeline[reason] or UNKNOWN
end

function M.message(o)
  if o.ok == true then return nil end
  if o.preferences then
    if o.unconfirmed then return "@i18n(app.save.radio_unconfirmed)@" end
    -- Refused before the file was touched: nothing is wrong with the card.
    if o.reason == "busy" or o.reason == "armed" or o.reason == "armed_unknown" or o.reason == "page_changed" then return pipeline[o.reason] end
    if o.modelStore then
      if o.reason == "unavailable" then return "@i18n(app.pages.settings_dashboard_settings.model_store_unavailable)@" end
      if o.reason == "unread" then return "@i18n(app.pages.settings_dashboard_settings.model_store_unread)@" end
      if o.reason == "missing_mcu_id" then return "@i18n(app.pages.settings_dashboard_settings.model_store_missing)@" end
      if o.reason == "model_changed" then return "@i18n(app.pages.settings_dashboard_settings.model_store_changed)@" end
    elseif o.reason == "unread" then
      return "@i18n(app.pages.settings_dashboard_settings.radio_store_unread)@"
    end
    return "@i18n(app.pages.settings_dashboard_settings.store_write_failed)@"
  end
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
  return message == UNKNOWN and o.fallback or message
end

return M
