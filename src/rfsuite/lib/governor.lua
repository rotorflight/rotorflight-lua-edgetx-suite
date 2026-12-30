local M = {}

-- Keep the stored mode while the feature is unknown, including a failed feature read.
function M.getEffectiveMode(session)
  if not session then return nil end
  if session.governorFeature == false then return 0 end
  return session.governorMode
end

-- The governor's state on a dashboard's `state`, nil until it was read. The field alone does not say so: it starts at 0, which
-- is one of the states, and behind a change of the model it can hold the last one's. `governorSeen` is false until the first
-- reading; a state without that mark is taken at its word. Whoever shows, notes or speaks the state asks here.
function M.reading(state)
  if state and state.governorSeen ~= false then return tonumber(state.governor) end
  return nil
end

return M
