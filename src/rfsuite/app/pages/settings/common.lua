local M = {}

local function loadModule(path, optional)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if optional and type(chunk) ~= "function" then return nil end
  return assert(chunk)()
end

local ModelTarget = nil

-- Read settings from the host's radio preferences or an accepted model-file
-- snapshot. The caller retains the model target and its read/identity evidence.
-- A schema supplies the editor's defaults and any field-specific coercion.
function M.readSettings(prefs, section, fields, config)
  local source = type(prefs) == "table" and prefs[section]
  if type(source) ~= "table" then source = {} end
  if not fields then return source end
  for _, field in ipairs(fields) do
    local raw = source[field.key]
    local value = field.default
    if field.type == "number" then
      value = tonumber(raw) or field.default
    elseif field.type == "string" then
      local text = tostring(raw or "")
      value = text ~= "" and text or field.default
      if field.lower then value = string.lower(value) end
    elseif raw ~= nil then
      if field.type == "raw" then value = raw
      else value = raw == true or raw == "true" or raw == 1 or raw == "1" end
    end
    config[field.key] = value
  end
  return source
end

-- A nil preference is an intentional deletion, not an omitted field.
M.UNSET = {}

function M.reportRadioSave(ctx, ok, reason, modelStore, unconfirmed, other)
  if ctx and type(ctx.reportSave) == "function" then
    ctx.reportSave({ ok = ok, preferences = true, reason = reason, modelStore = modelStore,
      unconfirmed = unconfirmed, other = other })
  end
end

-- For a page that puts its values into the radio's settings itself, before a save the card may refuse: the answer puts back
-- what they hold now. `only`: the one section it changes.
function M.radioUndo(prefs, only)
  local before = {}
  for name, section in pairs(prefs) do
    if type(section) == "table" and (only == nil or only == name) then
      local values = {}
      for key, value in pairs(section) do values[key] = value end
      before[name] = values
    end
  end
  return function()
    for name, values in pairs(before) do
      local section = prefs[name]
      -- What was there first: stopped at the instruction limit in here, no stored setting is missing.
      for key, value in pairs(values) do section[key] = value end
      for key in pairs(section) do if values[key] == nil then section[key] = nil end end
    end
  end
end

-- The editor supplies its own keys and values. Every Save writes the file; a
-- failed write leaves the editor dirty for another Save.
-- A caller that already mapped a compound edit can omit the section.
function M.saveRadio(ctx, ui, section, values, fields, options)
  -- Compound saves own interrupted-write recovery and the combined outcome.
  -- Return the writer's answer directly so the owner's recovery can record it.
  if not section and not ui and options and options.report == false then
    return ctx.savePreferences(options.radioChanges, options.fcPending)
  end
  local path = "lib/settings_core/radio_write.lua"
  local writer = loadModule(path, true)
  local root = _G.rfsuite
  if root.clearModule then root.clearModule(path) end
  if type(writer) ~= "function" then
    if not options or options.report ~= false then M.reportRadioSave(ctx, false, "unavailable") end
    return false, "unavailable", "refused"
  end
  return writer(M, ctx, ui, section, values, fields, options)
end

local Palette = _G.rfsuite and _G.rfsuite.palette or loadModule("ui/palette.lua")

local function wipeTable(t)
  if type(t) ~= "table" then return end
  for k in pairs(t) do
    t[k] = nil
  end
end

function M.t(i18n, pageKey, key, fallback)
  if i18n and i18n.t then
    -- The keys in de.lua/en.lua are structured under app.pages...
    local fullKey = "app.pages." .. pageKey .. "." .. key
    local val = i18n.t(fullKey)
    if val ~= fullKey then
      return val
    end
  end
  return fallback
end

function M.pageT(pageKey)
  return function(i18n, key, fallback)
    return M.t(i18n, pageKey, key, fallback)
  end
end

-- Reusable runtime helpers for settings pages with toggle fields.
-- Keeps per-build allocations low by caching handlers/getters/setters.
function M.createFormRuntime(ui)
  local runtime = {
    requestRebuild = nil,
    sectionToggleHandlers = {},
    boolGetters = {},
    boolSetters = {},
    valueSetters = {}
  }

  -- A page may draw different controls depending on the value that has just
  -- changed, so every change has to be able to ask for a repaint. ui.dirty
  -- records that the page has been edited; it must not also act as a one-shot
  -- guard in front of the rebuild request. That is what left the three
  -- per-model combos of settings/dashboard/theme/page.lua on screen after the
  -- Model Override switch that gates them had been turned back off: the first
  -- change of a visit rebuilt, no later one did, and the page has no wakeup
  -- hook to catch it afterwards. Asking is cheap - ui/home.lua only raises a
  -- pending flag and coalesces it into at most one build per frame.
  local function markDirty()
    ui.dirty = true
    local rebuild = runtime.requestRebuild
    if rebuild then rebuild() end
  end

  function runtime.setRequestRebuild(fn)
    runtime.requestRebuild = fn
  end

  function runtime.markDirty()
    markDirty()
  end

  -- The same flag WITHOUT the rebuild, and it exists because of the difference between a
  -- numberEdit and everything else. A numberEdit calls its `set` on every click while its
  -- editor is open, and a rebuild destroys that editor: the remaining clicks then move the
  -- focus instead of the value. So a control that is edited in place marks the page dirty
  -- through this, and a control that can change WHICH controls are drawn -- a switch that
  -- gates a section, a combo that commits and closes -- goes through markDirty above.
  function runtime.markValueChanged()
    ui.dirty = true
  end

  function runtime.getSectionToggleHandler(name)
    local handler = runtime.sectionToggleHandlers[name]
    if handler then return handler end

    handler = function()
      ui.sections[name] = not ui.sections[name]
      local rebuild = runtime.requestRebuild
      if rebuild then rebuild() end
    end
    runtime.sectionToggleHandlers[name] = handler
    return handler
  end

  function runtime.getBoolGetter(key)
    local getter = runtime.boolGetters[key]
    if getter then return getter end

    getter = function(nextVal)
      if nextVal ~= nil then return end
      return ui.config[key] == true
    end
    runtime.boolGetters[key] = getter
    return getter
  end

  -- The value analogue of getBoolSetter, for a plain `ui.config[key] = value` control.
  function runtime.getValueSetter(key)
    local setter = runtime.valueSetters[key]
    if setter then return setter end

    setter = function(nextVal)
      if ui.config[key] == nextVal then return end
      ui.config[key] = nextVal
      ui.dirty = true
    end
    runtime.valueSetters[key] = setter
    return setter
  end

  function runtime.getBoolSetter(key)
    local setter = runtime.boolSetters[key]
    if setter then return setter end

    setter = function(nextVal)
      ui.config[key] = (nextVal == true)
      markDirty()
    end
    runtime.boolSetters[key] = setter
    return setter
  end

  return runtime
end

local Profile = nil

local function loadProfile()
  if Profile == nil then
    if _G.rfsuite and _G.rfsuite.require then
      Profile = _G.rfsuite.require("lib/profile.lua") or false
    else
      local chunk = loadScript(_G.rfsuite.paths.core .. "/lib/profile.lua", "t")
      if type(chunk) == "function" then
        local ok, mod = pcall(chunk)
        Profile = (ok and mod) or false
      else
        Profile = false
      end
    end
  end
  return (Profile ~= false and Profile) or nil
end

function M.createProfileAwareRuntime(options)
  options = options or {}

  local profileGetter = options.profileGetter
  if not profileGetter then
    local profileType = options.profileType or "pid"
    local profileHelper = loadProfile()
    if profileHelper then
      if profileType == "rate" or profileType == "rate_profile" then
        profileGetter = function() return profileHelper.getActiveRateProfile() end
      else
        profileGetter = function() return profileHelper.getActivePidProfile() end
      end
    end
  end

  local runtime = {
    requestRebuild = nil,
    profileGetter = profileGetter,
    lastProfile = nil
  }

  function runtime.getCurrentProfile()
    if type(runtime.profileGetter) == "function" then
      return runtime.profileGetter()
    end
    return nil
  end

  function runtime.syncHeaderTitle(baseTitle, navButtons)
    local profile = runtime.getCurrentProfile()
    if profile == nil then return false end

    local root = _G and _G.rfsuite
    local ui = root and root.app and root.app.ui
    if not ui or type(ui.setHeaderTitle) ~= "function" then
      return false
    end

    local title = tostring(baseTitle or "")
    title = string.gsub(title, " #%d+$", "")
    ui.setHeaderTitle(title .. " #" .. tostring(profile), nil, navButtons)
    runtime.lastProfile = profile
    return true
  end

  return runtime
end

-- A received reply can still be rejected by its parser. Leave the page reloadable, but
-- never let the defaults left on screen become a write to the flight controller.
-- `readFailed` stays set until the page starts its next read; the host says so in place of values
-- the flight controller never sent (docs/reference/page-states.md).
function M.failPageRead(ui)
  if type(ui.runtime) ~= "table" then return end
  ui.runtime.readComplete = false
  ui.runtime.readFailed = true
  local runtime = _G.__rfsuite_msp_runtime_module
  if runtime and runtime.notePageFailure then runtime.notePageFailure() end
  ui.loading = false
  if type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.requestRebuild()
  end
  -- Last: a reply stopped before this is handled again only while its read is pending.
  ui.runtime.readPending = false
end

-- The model whose own settings a page can read and write now: the flight controller's id while the
-- session holds both the id and that model's settings, nil otherwise. A page that shows such
-- settings notes this key when it reads them, and saves them for that key only.
function M.modelTarget(session)
  if not ModelTarget then ModelTarget = loadModule("lib/settings_core/model_target.lua", true) end
  if type(ModelTarget) ~= "table" or type(ModelTarget.resolve) ~= "function" then
    ModelTarget = nil
    return nil, nil, "unavailable"
  end
  return ModelTarget.resolve(session, "connected")
end

function M.modelStoreKey()
  local session = _G.rfsuite and _G.rfsuite.session
  local id, prefs = M.modelTarget(session)
  if type(prefs) == "table" then return id end
  return nil
end

-- Why values read for the key `readFor` must not be saved now, as a token saveFailureReason has a
-- sentence for; nil when they were read for the model that is there now. "unread" where the flight
-- controller is identified and its settings are not there, or were not read from the card.
function M.modelStoreMismatch(readFor)
  local session = _G.rfsuite and _G.rfsuite.session
  local id, prefs, reason = M.modelTarget(session)
  if reason == "unavailable" then return reason end
  local key = type(prefs) == "table" and id or nil
  local unread = reason == "unread"
  if key == readFor and not unread then return nil end
  local Log = _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.settings", "save refused: values read for model " .. tostring(readFor)
      .. ", now " .. tostring(key), "warn")
  end
  return unread and "unread" or key and "model_changed" or "missing_mcu_id"
end

-- Whether the radio's settings `prefs` may be written now: true, or false and "unread" where they were
-- not read from the card (lib/preferences.lua marks them with `loadError`, and its save refuses them).
-- Where no file was there then, the card is asked again: the save would be refused once it lists one.
-- For a page that writes the radio's file and another store, before the first of the two writes.
function M.radioSaveReady(prefs)
  if type(prefs) ~= "table" or prefs.loadError ~= nil then return false, "unread" end
  if prefs.absentAtLoad then
    local Preferences = _G.rfsuite.require and _G.rfsuite.require("lib/preferences.lua")
    if Preferences and Preferences.unread(prefs) then return false, "unread" end
  end
  return true
end

-- The reason a pilot reads after "Save failed" when a settings file could not be written. A store
-- answers a refused write with a token -- config_store's "io", "write", "delete" or "rename" --
-- or with the error text io.open gave, which carries the file's path, and the module around it
-- can answer with a Lua error. None of that is for the screen: it all reads as one sentence.
-- `modelStore` says the answer is about the model's own file (model_preferences.saveByMcuId),
-- whose "unavailable" (the store module will not load), "unread" (its settings are not read) and "missing_mcu_id" (no board id to
-- name the model's file by) have sentences of their own, as has "model_changed"
-- (modelStoreMismatch above). Without it the answer is about the radio's file (lib/preferences.lua
-- save), whose "unread" (the radio's settings were not read from the card, so nothing was written)
-- has one too. The raw answer belongs in the log.
function M.saveFailureReason(i18n, err, modelStore)
  if modelStore and err == "unavailable" then
    return i18n and i18n.t and i18n.t("app.pages.settings_dashboard_settings.model_store_unavailable")
      or "This model's settings could not be opened for saving, so they were not saved. Close the tool and open it again."
  end
  if modelStore and err == "unread" then
    return i18n and i18n.t and i18n.t("app.pages.settings_dashboard_settings.model_store_unread")
      or "This model's settings have not been read from the SD card, so they were not saved. Reconnect the flight controller, then open this page again."
  end
  if modelStore and err == "missing_mcu_id" then
    return i18n and i18n.t and i18n.t("app.pages.settings_dashboard_settings.model_store_missing")
      or "Connect the flight controller to save this model's settings."
  end
  if modelStore and err == "model_changed" then
    return i18n and i18n.t and i18n.t("app.pages.settings_dashboard_settings.model_store_changed")
      or "These settings were not loaded for the connected model, so they were not saved. Open the page again; changes made here can be lost."
  end
  if not modelStore and err == "unread" then
    return i18n and i18n.t and i18n.t("app.pages.settings_dashboard_settings.radio_store_unread")
      or "The radio's settings could not be read from the SD card, so nothing was saved. Close the tool and open it again."
  end
  return i18n and i18n.t and i18n.t("app.pages.settings_dashboard_settings.store_write_failed")
    or "The settings file could not be written to the SD card."
end

-- Shared teardown helper for page modules.
-- Keeps close/reset behavior consistent across pages.
function M.resetPageState(ui, opts)
  opts = opts or {}
  if type(ui) ~= "table" then return end

  if opts.resetLoaded ~= false and ui.loaded ~= nil then
    ui.loaded = false
  end
  if opts.resetDirty ~= false and ui.dirty ~= nil then
    ui.dirty = false
  end
  if opts.clearRebuild == true and ui.rebuild ~= nil then
    ui.rebuild = nil
  end
  if opts.clearLastAutoRefresh == true and ui.lastAutoRefreshAt ~= nil then
    ui.lastAutoRefreshAt = 0
  end

  if type(ui.handlers) == "table" then
    wipeTable(ui.handlers)
  end

  if type(ui.runtime) == "table" then
    ui.runtime.requestRebuild = nil
    wipeTable(ui.runtime.sectionToggleHandlers)
    wipeTable(ui.runtime.boolGetters)
    wipeTable(ui.runtime.boolSetters)
    wipeTable(ui.runtime.valueGetters)
    wipeTable(ui.runtime.valueSetters)
  end
  ui.runtime = nil

  -- Only list tables that build() re-creates. registry.release() runs this hook
  -- and then keeps the module in its cache, so a table that is emptied here and
  -- filled in at load time stays empty for the rest of the session.
  local tablesToWipe = opts.tablesToWipe
  if type(tablesToWipe) == "table" then
    for i = 1, #tablesToWipe do
      local key = tablesToWipe[i]
      if type(key) == "string" and type(ui[key]) == "table" then
        wipeTable(ui[key])
      end
    end
  end
end

function M.appendSectionHeader(children, x, y, w, title)
  children[#children + 1] = {
    type = "label",
    x = x,
    y = y,
    text = title,
    color = Palette.settingsText,
    font = DBLSIZE
  }

  children[#children + 1] = {
    type = "label",
    x = x + w - 18,
    y = y + 2,
    w = 16,
    text = "v",
    color = Palette.settingsText,
    align = RIGHT,
    font = DBLSIZE
  }

  children[#children + 1] = {
    type = "rectangle",
    x = x,
    y = y + 34,
    w = w,
    h = 1,
    color = Palette.border,
    filled = true
  }
end

function M.appendSettingsRow(children, x, y, w, labelText, valueText, withArrow, rowH)
  local ctrlH = (lvgl and lvgl.UI_ELEMENT_HEIGHT) or 32
  rowH = rowH or math.max(44, ctrlH + 12)
  local fontH = (lvgl and lvgl.LCD_SCALE and math.floor(21 * lvgl.LCD_SCALE + 0.5)) or 21
  local labelY = y + math.floor((rowH - fontH) / 2)
  local ctrlY = y + math.floor((rowH - ctrlH) / 2)
  local valueW = math.floor(w * 0.50)
  local valueX = x + w - valueW

  children[#children + 1] = {
    type = "label",
    x = x,
    y = labelY,
    w = valueX - x - 8,
    text = labelText,
    color = Palette.settingsText,
    font = MIDSIZE
  }

  children[#children + 1] = {
    type = "rectangle",
    x = valueX,
    y = ctrlY,
    w = valueW,
    h = ctrlH,
    color = Palette.card,
    filled = true
  }

  local valueLabelW = withArrow and (valueW - 26) or (valueW - 10)
  children[#children + 1] = {
    type = "label",
    x = valueX + 6,
    y = labelY,
    w = valueLabelW,
    text = valueText,
    color = Palette.settingsText,
    align = RIGHT,
    font = MIDSIZE
  }

  if withArrow then
    children[#children + 1] = {
      type = "label",
      x = valueX + valueW - 20,
      y = labelY,
      w = 14,
      text = "v",
      color = Palette.settingsText,
      align = RIGHT,
      font = MIDSIZE
    }
  end

  children[#children + 1] = {
    type = "rectangle",
    x = x,
    y = y + rowH - 1,
    w = w,
    h = 1,
    color = Palette.border,
    filled = true
  }
end

function M.buildSimplePage(ctx, pageKey, sectionKey, sectionFallback, rows)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local i18n = ctx.i18n

  M.appendSectionHeader(children, x, y, w, M.t(i18n, pageKey, sectionKey, sectionFallback))

  local rowY = y + 46
  local ctrlH = (lvgl and lvgl.UI_ELEMENT_HEIGHT) or 32
  local rowH = math.max(44, ctrlH + 12)
  for i = 1, #rows do
    local row = rows[i]
    local yOffset = (i - 1) * rowH
    local label = M.t(i18n, pageKey, row.labelKey, row.labelFallback)
    local value = M.t(i18n, pageKey, row.valueKey, row.valueFallback)
    M.appendSettingsRow(children, x, rowY + yOffset, w, label, value, row.withArrow ~= false, rowH)
  end
end

return M
