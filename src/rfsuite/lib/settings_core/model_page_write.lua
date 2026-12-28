-- Loaded only for a model-card Save, never while displaying its rows.
local M = {}

function M.apply(session, edit, changes, attempt, connected, changesWriter)
  local id, prefs, reason, runtime = connected(session)
  if reason then return false, reason end
  if not edit then return false, "unread" end
  if edit.id ~= id then return false, "model_changed" end
  if #changes == 0 then return true, "unchanged" end
  for _, change in ipairs(changes) do change.section = edit.section or "battery" end
  local writer = changesWriter()
  if type(writer) ~= "table" or type(writer.saveEdit) ~= "function" then return false, "unavailable" end
  return writer.saveEdit(session, runtime, id, prefs, edit, changes, attempt)
end

return M
