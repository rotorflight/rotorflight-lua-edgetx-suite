-- A stand-in for lib/settings_core/model_changes.lua in checks that stub the model's file: a save
-- answers a new table with the changes in it, as the real writer does, and touches no card.
--   local writer = dofile("bin/settings_core/model_writer_stub.lua")(answer, saved)
-- `answer`, where given, is asked before each save and may answer false and a reason; `saved` is
-- handed each new table. The changes' expected values are compared, so a page that names a value the
-- model does not hold is refused here as well.
return function(answer, saved)
  local function clone(value)
    local out = {}
    for k, v in pairs(value) do out[k] = type(v) == "table" and clone(v) or v end
    return out
  end
  local Writer = {}
  function Writer.applyChanges(_, prefs, changes, _, path)
    if answer then
      local ok, why = answer()
      if not ok then return false, why end
    end
    local fresh = clone(prefs)
    fresh.modelStoreRead = true
    for _, change in ipairs(changes) do
      fresh[change.section] = fresh[change.section] or {}
      if change.expected and fresh[change.section][change.key] ~= change.expected.value then return false, "conflict" end
      if change.op == "delete" then change = { section = change.section, key = change.key } end
      fresh[change.section][change.key] = change.value
    end
    if saved then saved(fresh) end
    return true, nil, fresh, path, function() end
  end
  Writer.initializeChanges = function(id, prefs, changes) return Writer.applyChanges(id, prefs, changes, "connected") end
  return Writer
end
