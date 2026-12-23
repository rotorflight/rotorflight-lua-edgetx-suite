-- What the pilot reads for one reportSave outcome, for the checks under bin/: the page's own message,
-- or the English sentence the host gives for an outcome that names its store and reason
-- (reportSaveOutcome in ui/home.lua, lib/settings_core/save_reasons.lua).
-- Loaded from the repository root with dofile before a check replaces any global.
local Reasons = dofile("src/rfsuite/lib/settings_core/save_reasons.lua")
local English = dofile("src/rfsuite/i18n/en.lua")

return function(outcome)
  if type(outcome) ~= "table" then return nil end
  if not outcome.preferences then return outcome.message end
  local text = Reasons.message(outcome)
  local key = type(text) == "string" and string.match(text, "^@i18n%((.-)%)@$")
  if not key then return text end
  local node = English
  for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
  return node
end
