-- Settings > Audio > Events > ESC keeps newer values of the model's file.
-- Desktop Lua 5.3: lua5.3 bin/settings/verify_model_changes_esc_audio.lua
local _ENV = assert(loadfile("bin/settings/model_changes_world.lua"))("model changes, ESC audio")

-- The actual ESC audio category beside the real model and radio stores.
-- The controls only stand in for the LVGL editor: the page's own setters and
-- Save run, with an accepted, physically identified model published in the session.
local function audioWorld(mode)
  local MP, CS, path, _, _, independent = newWorld()
  local initial, writer = independent(path)
  initial.audio_events = mode == "unowned" and {} or {esc_threshold = 70, esc_critical = 80}
  assert(writer:save(path, initial))
  if mode == "missing" then
    assert(os.remove(path))
    CS.allowMigration(false)
  end
  local baseline, acceptedPath = MP.loadByMcuId(A, true)
  CS.allowMigration(true)
  local session = _G.rfsuite.session
  session.modelPreferences, session.modelPreferencesFile = baseline, acceptedPath
  local runtimeState = {link = {id = A, up = true, cleaned = true}, lastConnected = true, values = {mcuId = A}}
  _G.__rfsuite_msp_runtime_module = {getState = function() return runtimeState end,
    setModelPreferences = function(prefs, file) session.modelPreferences, session.modelPreferencesFile = prefs, file end}
  local Prefs = _G.rfsuite.require("lib/preferences.lua")
  local radio = Prefs.defaults()
  radio.audio_events.esc_temperature, radio.audio_events.mcu_temperature = true, false
  radio.audio_events.esc_threshold, radio.audio_events.esc_critical = 90, 110
  assert(Prefs.save(radio))
  _G.rfsuite.preferences = radio
  local rows, reports, radioWrites = {}, {}, 0
  local function row(label, get, set)
    rows[#rows + 1] = {label = label, get = get, set = set}
    return 40
  end
  local Controls = {STATIC_SECTION_H = 30, appendStaticSectionHeader = function() return 30 end,
    appendNumberField = function(_, _, _, _, label, opts) return row(label, opts.get, opts.set) end,
    appendRadioSwitch = function(_, _, _, _, label, get, set) return row(label, get, set) end,
    appendComboSelect = function(_, _, _, _, label, _, get, set) return row(label, get, set) end}
  local load = loadScript
  _G.loadScript = function(file, mode)
    if string.match(file, "/ui/controls.lua$") then return function() return Controls end end
    return load(file, mode)
  end
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/settings/audio/events/esc/page.lua"))())
  local ctx = {children = {}, x = 0, y = 0, w = 480, h = 320, preferences = radio,
    requestRebuild = function() end, reportSave = function(result) reports[#reports + 1] = result end,
    savePreferences = function() radioWrites = radioWrites + 1; return Prefs.save(radio) end}
  page.build(ctx)
  local function editor(name)
    for _, control in ipairs(rows) do
      local label = type(control.label) == "function" and control.label() or control.label
      if label == name then return control end
    end
    error("missing audio row " .. name)
  end
  local function restore() _G.loadScript = load; _G.__rfsuite_msp_runtime_module = nil end
  return {MP = MP, CS = CS, path = path, session = session, baseline = baseline,
    independent = independent, radio = radio, radioPath = Prefs.getPath(), page = page, ctx = ctx,
    warning = editor("Warning [Model]"), critical = editor("Critical [Model]"), mcu = editor("MCU Temperature"), reports = reports,
    radioWrites = function() return radioWrites end, restore = restore}
end

do
  local h = audioWorld()
  local newer, store = h.independent(h.path)
  newer.battery.pack, newer.audio_events.esc_critical = 5000, 83
  assert(store:save(h.path, newer))
  h.warning.set(99)
  check(h.page.onSave(h.ctx) == true, "ESC audio changed model warning saves")
  local after = h.independent(h.path)
  check(after.audio_events.esc_threshold == 99 and after.audio_events.esc_critical == 83 and after.battery.pack == 5000,
    "ESC audio preserves unrelated newer model fields and unedited level")
  check(h.session.modelPreferences ~= h.baseline and h.session.modelPreferences.battery.pack == 5000,
    "ESC audio publishes only the freshly merged file")
  check(h.radio.audio_events.esc_threshold == 90, "the radio's default remains independent")
  h.restore()
end

do
  local h = audioWorld()
  local newer, store = h.independent(h.path)
  newer.audio_events.esc_threshold = nil
  assert(store:save(h.path, newer))
  h.radio.audio_events.esc_threshold = 93
  h.critical.set(85)
  check(h.page.onSave(h.ctx) == true and h.independent(h.path).audio_events.esc_threshold == nil,
    "critical-only merge preserves independently deleted warning")
  check(h.radio.audio_events.esc_threshold == 93, "model-owned warning does not overwrite a newer radio default")
  local before = bytes(h.path)
  h.mcu.set(true)
  check(h.page.onSave(h.ctx) == true and bytes(h.path) == before
    and h.independent(h.path).audio_events.esc_threshold == nil,
    "own fresh merge does not qualify as a new accepted connection for warning restoration")
  h.restore()
end

do
  local h = audioWorld()
  local newer, store = h.independent(h.path)
  newer.audio_events.esc_threshold = 77
  assert(store:save(h.path, newer))
  local cardBefore, radioBefore = bytes(h.path), bytes(h.radioPath)
  h.warning.set(99); h.mcu.set(true)
  check(h.page.onSave(h.ctx) == false, "ESC audio changed-row conflict refuses")
  check(bytes(h.path) == cardBefore and bytes(h.radioPath) == radioBefore and h.radioWrites() == 0,
    "known scalar conflict refuses both stores before writing")
  check(h.session.modelPreferences == h.baseline and h.baseline.audio_events.esc_threshold == 70
    and h.radio.audio_events.mcu_temperature == false, "conflict does not apply either draft live")
  h.restore()
end

do
  local h = audioWorld()
  local newer, store = h.independent(h.path)
  newer.battery.pack = 5000
  assert(store:save(h.path, newer))
  h.warning.set(99)
  local before = bytes(h.path)
  local open = io.open
  io.open = function(path, mode)
    if mode == "w" and (path == h.path or path == h.path .. ".tmp") then return nil, "card refused write" end
    return open(path, mode)
  end
  local saved = h.page.onSave(h.ctx)
  io.open = open
  check(saved == false and bytes(h.path) == before and h.session.modelPreferences == h.baseline
    and h.baseline.audio_events.esc_threshold == 70, "refused fresh audio merge publishes no draft")
  check(h.MP.saveByMcuId(A, h.baseline) == false and bytes(h.path) == before,
    "refused merge cannot leave a stale table usable for legacy backwrite")
  h.restore()
end

for _, afterWrite in ipairs({false, true}) do
  local h = audioWorld()
  h.warning.set(99)
  local methods = getmetatable(h.CS.new({}))
  local save = methods.save
  methods.save = function(self, path, prefs, opts)
    if path == h.path and not afterWrite then error("CPU limit", 0) end
    local ok, err, why = save(self, path, prefs, opts)
    if ok and path == h.path and afterWrite then error("CPU limit", 0) end
    return ok, err, why
  end
  local called = pcall(h.page.onSave, h.ctx)
  methods.save = save
  local after = h.independent(h.path)
  check(not called and after.audio_events.esc_threshold == (afterWrite and 99 or 70), "actual audio stop at card write boundary " .. tostring(afterWrite))
  check(h.baseline.loadError ~= nil and h.baseline.audio_events.esc_threshold == 70,
    "stopped model audio write keeps old table marked and unedited")
  if afterWrite then h.warning.set(70) end
  check(h.page.onSave(h.ctx) == true, "owned stop is recovered by exact read before retry or reversal")
  after = h.independent(h.path)
  check(after.audio_events.esc_threshold == (afterWrite and 70 or 99) and h.session.modelPreferences.audio_events.esc_threshold == after.audio_events.esc_threshold,
    "retry or reversal is reflected in the file and published model")
  h.restore()
end

do
  local h = audioWorld()
  local newer, store = h.independent(h.path)
  newer.audio_events.esc_threshold = nil
  assert(store:save(h.path, newer))
  local before = bytes(h.path)
  h.mcu.set(true)
  check(h.page.onSave(h.ctx) == true and bytes(h.path) == before,
    "unchanged owned level removed on disk does not authorize stale restoration")
  local fresh, path = h.MP.loadByMcuId(A, true)
  _G.__rfsuite_msp_runtime_module.setModelPreferences(fresh, path)
  check(h.page.onSave(h.ctx) == true and h.independent(h.path).audio_events.esc_threshold == 70,
    "fresh accepted same-model absence preserves deliberate owned-level restoration")
  h.restore()
end

do
  local h = audioWorld()
  local newer, store = h.independent(h.path)
  newer.audio_events.esc_threshold = nil
  assert(store:save(h.path, newer))
  local fresh, path = h.MP.loadByMcuId(A, true)
  _G.__rfsuite_msp_runtime_module.setModelPreferences(fresh, path)
  h.warning.set(99)
  local before, radioBefore = bytes(h.path), bytes(h.radioPath)
  check(h.page.onSave(h.ctx) == false and bytes(h.path) == before and bytes(h.radioPath) == radioBefore,
    "explicit changed-row deletion conflict refuses even after fresh same-model publication")
  h.restore()
end

do
  local h = audioWorld("unowned")
  local before = bytes(h.path)
  h.mcu.set(true)
  check(h.page.onSave(h.ctx) == true and bytes(h.path) == before and next(h.independent(h.path).audio_events) == nil,
    "radio-only edit does not give a new model either ESC level")
  h.warning.set(95)
  check(h.page.onSave(h.ctx) == true and h.independent(h.path).audio_events.esc_threshold == 95
    and h.independent(h.path).audio_events.esc_critical == nil,
    "accepted model acquires only deliberately edited warning")
  h.restore()
end

do
  local h = audioWorld("missing")
  check(h.session.modelPreferences.modelStoreMissing == true and h.session.modelPreferencesFile == nil,
    "real connected load proves first model file is absent")
  h.warning.set(95)
  check(h.page.onSave(h.ctx) == true and h.session.modelPreferencesFile ~= nil
    and h.independent(h.session.modelPreferencesFile).audio_events.esc_threshold == 95
    and h.independent(h.session.modelPreferencesFile).audio_events.esc_critical == nil,
    "first model file is initialized with only the edited level")
  h.restore()
end

-- A stop after committing the first model file owes an exact read of the
-- selected path. The earlier baseline remains marked until that read succeeds.
do
  local h = audioWorld("missing")
  h.warning.set(95)
  local methods = getmetatable(h.CS.new({}))
  local save, writtenPath = methods.save
  methods.save = function(self, path, prefs, opts)
    local ok, err, why = save(self, path, prefs, opts)
    if ok then writtenPath = path; error("CPU limit", 0) end
    return ok, err, why
  end
  check(not pcall(h.page.onSave, h.ctx) and writtenPath ~= nil,
    "first model store can be committed before selected path publication")
  methods.save = save
  local before = bytes(writtenPath)
  check(h.independent(writtenPath).audio_events.esc_threshold == 95 and h.baseline.loadError ~= nil,
    "stopped first-store commit has durable warning and marked old view")
  check(h.page.onSave(h.ctx) == true and bytes(writtenPath) == before and h.radioWrites() == 1,
    "first-store retry adopts the exact committed file without rewriting it")
  check(h.session.modelPreferencesFile == writtenPath and h.session.modelPreferences.audio_events.esc_threshold == 95
    and h.session.modelPreferences ~= h.baseline and h.baseline.loadError ~= nil,
    "first-store recovery publishes only a freshly read and accepted file")
  h.restore()
end

do
  local h = audioWorld()
  h.warning.set(99)
  local rename = _G.rename
  _G.rename = function(from, to)
    if to == h.path then return 1 end
    return rename(from, to)
  end
  check(h.page.onSave(h.ctx) == false, "temporary-only model write reports failure")
  _G.rename = rename
  local temp, radioWrites = bytes(h.path .. ".tmp"), h.radioWrites()
  check(temp ~= nil and bytes(h.path) == nil, "refused rename has a real unfinished model store")
  -- The first Save's values are whole on the card under the temporary name: the second one accepts them as stored.
  check(h.page.onSave(h.ctx) == true and bytes(h.path .. ".tmp") == temp and h.radioWrites() >= radioWrites
    and h.session.modelPreferences.loadError == nil and h.session.modelPreferences.audio_events.esc_threshold == 99,
    "a second Save takes over what the first one left under the temporary name")
  local fresh, path = h.MP.loadByMcuId(A, true)
  _G.__rfsuite_msp_runtime_module.setModelPreferences(fresh, path)
  check(h.page.onSave(h.ctx) == true and h.independent(h.path).audio_events.esc_threshold == 99,
    "fresh accepted connection can recover its own committed temporary value")
  h.restore()
end

for _, conflict in ipairs({false, true}) do
  local h = audioWorld()
  h.warning.set(99)
  local methods = getmetatable(h.CS.new({}))
  local save = methods.save
  methods.save = function(self, path, prefs, opts)
    if path == h.path then error("CPU limit", 0) end
    return save(self, path, prefs, opts)
  end
  check(not pcall(h.page.onSave, h.ctx), "real model write stopped before file mutation")
  methods.save = save
  local radioWrites = h.radioWrites()
  if conflict then
    local newer, store = h.independent(h.path)
    newer.audio_events.esc_threshold = 77
    assert(store:save(h.path, newer))
    local before = bytes(h.path)
    check(h.page.onSave(h.ctx) == false and bytes(h.path) == before and h.radioWrites() == radioWrites,
      "owned retry refuses newly conflicting scalar without either write")
  else
    local before = bytes(h.path)
    local open, stat = io.open, fstat
    io.open = function(path, mode)
      if path == h.path and mode ~= "w" then return nil, "card refused read" end
      return open(path, mode)
    end
    _G.fstat = function(path)
      if path == _G.rfsuite.paths.core then return nil end
      return stat(path)
    end
    check(h.page.onSave(h.ctx) == false and h.radioWrites() == radioWrites, "owned retry cannot infer absence from an unread card")
    io.open, _G.fstat = open, stat
    check(bytes(h.path) == before and h.page.onSave(h.ctx) == true and h.independent(h.path).audio_events.esc_threshold == 99,
      "same owned attempt retries only once exact file is readable")
  end
  h.restore()
end

finish()
