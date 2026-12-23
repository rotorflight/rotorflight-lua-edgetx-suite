-- Shared theme editor I/O, loaded only when a theme is configured.
local M = {}
local EditTarget = assert(loadScript(_G.rfsuite.paths.core .. "/app/pages/settings/dashboard/edit_target.lua", "t"))()

-- Keep the raw model scalars separately from the effective values displayed by
-- the editor. An absent override is different from a stored false or zero.
local function themeModelBaseline(dashboard, path, config, modelPrefs)
  local source = modelPrefs and modelPrefs.dashboard or {}
  local raw = { overrides = source.overrides }
  for k in pairs(config) do
    local key = dashboard.themeConfigKey(path, k)
    if key then raw[key] = source[key] end
  end
  return raw
end

local function themeModelChanges(dashboard, prefs, path, values, read, raw, options, defaults)
  local global = prefs and prefs.dashboard or {}
  local changes = {}
  for k, v in pairs(values) do
    local voltage = k == "v_min" or k == "v_max"
    local explicitVoltage = voltage and options and options.voltageEdited == true
    if (explicitVoltage or not dashboard.sameThemeValue(v, read[k])) and not (voltage and options and options.voltageEdited == false) then
      local key = dashboard.themeConfigKey(path, k)
      local standard = global[key]
      if standard == nil and not explicitVoltage then standard = defaults[k] end
      local desired = v
      if standard ~= nil and dashboard.sameThemeValue(v, standard) then desired = nil end
      if not dashboard.sameThemeValue(desired, raw[key]) then
        changes[#changes + 1] = { section = "dashboard", key = key,
          op = desired == nil and "delete" or "set", value = desired, expected = { value = raw[key] } }
      end
    end
  end
  if #changes > 0 and raw.overrides == nil then
    changes[#changes + 1] = { section = "dashboard", key = "overrides", op = "set", value = true, expected = {} }
  end
  return changes
end

--- Load the theme editor's configuration and bind its Save to the model that supplied it.
--- Form-owned pages contribute their defaults before loading their controls.
function M.load(dashboard, prefs, path, defaults, ui)
  local id, modelPrefs = EditTarget.current()
  ui.modelReadFor = id
  local cfg = dashboard.getThemeConfig(prefs, path, defaults, modelPrefs)
  local form = ui.form
  if form and form.owns(ui.page) then
    local pageDefaults = {}
    for k, v in pairs(defaults) do pageDefaults[k] = v end
    form.defaults(ui.page, cfg, pageDefaults)
    cfg = dashboard.getThemeConfig(prefs, path, pageDefaults, modelPrefs)
    form.load(ui.page, cfg)
    defaults = pageDefaults
  end
  -- The host library may be shared by multiple retained editors of the same theme.
  -- A Save uses the defaults from its own read, including the form's page defaults.
  ui.themeDefaults = defaults
  if dashboard.getEditScope() == "model" then
    ui.themeRead = {}
    for k, v in pairs(form and form.owns(ui.page) and form.save() or cfg) do ui.themeRead[k] = v end
    ui.themeRaw = themeModelBaseline(dashboard, path, ui.themeRead, modelPrefs)
    ui.themeAttempt = nil
  end
  return cfg
end

--- The host chooses the storage scope; the theme supplies only its page's values.
function M.save(dashboard, ctx, path, ui, values, options)
  local modelScope = type(dashboard.getEditScope) == "function" and dashboard.getEditScope() == "model"
  local modelOk, modelErr, modelSaved = true, nil, false
  local undo
  if modelScope then
    local recovered, reason, fresh = EditTarget.recoverChanges(ui.modelReadFor, ui.themeAttempt)
    if recovered then
      if fresh then
        local observed = dashboard.getThemeConfig(ctx.preferences, path, ui.themeDefaults, fresh)
        for _, change in ipairs(ui.themeAttempt.changes) do
          ui.themeRaw[change.key] = fresh.dashboard[change.key]
          for k in pairs(ui.themeRead) do
            if dashboard.themeConfigKey(path, k) == change.key then ui.themeRead[k] = observed[k] end
          end
        end
      end
      local changes = themeModelChanges(dashboard, ctx.preferences, path, values,
        ui.themeRead, ui.themeRaw, options, ui.themeDefaults)
      ui.themeAttempt = {}
      modelOk, modelErr, fresh = EditTarget.saveChanges(ui.modelReadFor, changes, ui.themeAttempt)
      if modelOk then
        for _, change in ipairs(changes) do ui.themeRaw[change.key] = fresh.dashboard[change.key] end
        for k, v in pairs(values) do ui.themeRead[k] = v end
        ui.themeAttempt = nil
        modelSaved = #changes > 0
      elseif not ui.themeAttempt.baseline or (ui.themeAttempt.baseline.modelStorePending ~= ui.themeAttempt
          and not (ui.themeAttempt.scope == "picked" and ui.themeAttempt.baseline.loadError)) then
        ui.themeAttempt = nil
      end
    else
      modelOk, modelErr = false, reason
    end
  else
    local prefs, before = ctx.preferences, {}
    for key, value in pairs(prefs.dashboard or {}) do before[key] = value end
    undo = function() prefs.dashboard = before end
    dashboard.setThemeConfig(prefs, path, values, nil, options, ui.themeDefaults)
  end
  local Common = (_G.rfsuite.require or function(path)
    return assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))()
  end)("app/pages/settings/common.lua")
  Common.saveRadio(ctx, ui, nil, nil, nil, { modelOk = modelOk, modelErr = modelErr, modelSaved = modelSaved, undo = undo,
    onSaved = function() if ui.voltageEdited ~= nil then ui.voltageEdited = false end end })
  return true
end

return M
