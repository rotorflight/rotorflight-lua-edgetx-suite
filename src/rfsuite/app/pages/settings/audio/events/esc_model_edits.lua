-- Plan and adopt scalar changes from the ESC editor only when it saves.
local M = {}

local function copy(t)
  local result = {}
  for key, value in pairs(t or {}) do result[key] = value end
  return result
end

local function observedLevel(ownFields, key, raw)
  for _, field in ipairs(ownFields) do
    if field.key == key then
      local value = tonumber(raw) or field.default
      return math.max(field.min, math.min(field.max, value))
    end
  end
end

-- Update the raw baseline only for the rows whose earlier attempt has been
-- settled. A different, still edited row keeps the value the pilot saw.
function M.adoptCardRows(ui, ownFields, edit, attempt)
  if not edit or not edit.expected then return false end
  local previous = ui.config.cardEdit or edit
  local rows = copy(ui.config)
  rows.loaded, rows.own, rows.cardEdit = copy(rows.loaded), copy(rows.own), copy(previous)
  rows.cardEdit.expected = copy(previous.expected or edit.expected)
  rows.cardEdit.path, rows.cardEdit.missing, rows.cardEdit.broken = edit.path, edit.missing, edit.broken
  rows.cardEdit.source = edit.source
  for _, change in ipairs(attempt.changes) do
    local key = change.key
    local observation = edit.expected[key]
    if not observation then return false end
    local raw = observation.value
    rows.cardEdit.expected[key] = observation
    rows.own[key] = raw ~= nil and true or nil
    rows.loaded[key] = observedLevel(ownFields, key, raw == nil and rows.radio[key] or raw)
  end
  ui.config = rows
  return true
end

function M.cardChanges(rows, modelKeys, captureModelEdit, id, prefs, blocked, saveKeys)
  local changes, routes = {}, {}
  local edit = rows.cardEdit
  if not id or blocked then return changes, routes, edit end
  local events = type(prefs.audio_events) == "table" and prefs.audio_events or {}
  local current
  for _, key in ipairs(modelKeys or {}) do
    if saveKeys == nil or saveKeys[key] then
      local changed = rows[key] ~= rows.loaded[key]
      routes[key] = changed or rows.own[key] or events[key] ~= nil
      local expected = edit and edit.expected and edit.expected[key]
      local normalize = rows.own[key] and expected and expected.value ~= rows.loaded[key]
        and events[key] == expected.value
      local restore = false
      if not changed and rows.own[key] and expected and expected.value ~= nil and events[key] == nil then
        current = current or captureModelEdit()
        -- Preserve the existing deliberate restoration of an owned level
        -- on a freshly accepted same-model view. A missing read or a stale
        -- previously accepted view is not proof of an absent scalar.
        local absent = current and current.expected and current.expected[key]
        restore = absent and absent.value == nil and current.id == edit.id and current.path == edit.path
          and current.source and edit.source and current.source[1] ~= edit.source[1]
        if restore then
          edit = copy(edit)
          edit.expected = copy(edit.expected)
          edit.expected[key] = absent
        end
      end
      if changed or normalize or restore then
        if not edit then return nil, "unread" end
        changes[#changes + 1] = {key = key, op = "set", value = rows[key]}
      end
    end
  end
  return changes, routes, edit
end

return M
