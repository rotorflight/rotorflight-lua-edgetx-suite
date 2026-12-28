-- The radio preference write is loaded on Save so reading settings does not retain its callbacks.
return function(M, ctx, ui, section, values, fields, options)
  local previous
  if ui then ui.dirty = true end
  if section then
    local prefs = ctx.preferences
    if type(prefs[section]) ~= "table" then prefs[section] = {} end
    local target = prefs[section]
    previous = {}
    local function set(key, value)
      if value == M.UNSET then value = nil end
      if previous[key] == nil then previous[key] = { value = target[key] } end
      target[key] = value
    end
    if fields then
      for _, field in ipairs(fields) do
        local value = values[field.key]
        if field.optional and value == "" then value = nil end
        set(field.key, value)
      end
    else
      for key, value in pairs(values) do set(key, value) end
    end
  end

  local ok, err, disposition, acknowledge
  -- Written also where nothing differs: an earlier write that failed leaves its values in the
  -- table, and equal values there say nothing about the file.
  local write = options and options.writer or ctx.savePreferences
  if type(write) == "function" then
    ok, err, disposition, acknowledge = write(options and options.radioChanges, options and options.fcPending)
  else
    ok, err, disposition = false, "unavailable", "refused"
  end
  -- Not on the card: the values leave the table as well, or the next save of any page would write what the pilot has discarded.
  -- They stay on the page. Where the card's answer is open they may be on it, and stay in the table too. So does what the suite
  -- switches off by itself (`keep`): that is no edit to discard.
  if not ok and not (options and options.keep) and (disposition == "refused" or options and options.rollback) then
    for key, entry in pairs(previous or {}) do ctx.preferences[section][key] = entry.value end
    if options and options.undo then options.undo() end
  end
  local modelFailure = ok and options and options.modelOk == false
  if modelFailure then ok, err = false, options.modelErr end
  if ok and ui then ui.dirty = false end
  if ok and options and options.onSaved then options.onSaved() end
  if not options or options.report ~= false then M.reportRadioSave(ctx, ok, err, modelFailure,
    not ok and not modelFailure and disposition == "unconfirmed",
    -- The model's part was stored before the radio's file failed: both are said.
    not ok and not modelFailure and options and options.modelSaved and "model" or nil) end
  return ok, err, disposition, acknowledge
end
