-- The board identity check before a save, on the model settings and audio events.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_board_identity_model.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save board identity, model settings and audio events")

-- Setup > Model writes an independent radio file and FC parameter group. Drive its actual
-- form setters and the host Save handler, with the radio card refusing its temporary write.
local modelSetterStops, modelSetterCompleted = 0, 0
local function modelRadioSave(mode, stopCut)
  newWorld(false)
  local Prefs = _G.rfsuite.require("lib/preferences.lua")
  local radio = Prefs.load()
  radio.general.syncparams = mode == "radio-false"
  radio.general.syncname = false
  assert(Prefs.save(radio))
  local function cardBytes()
    local f = assert(io.open(Prefs.getPath(), "rb"))
    local contents = f:read("a")
    f:close()
    return contents
  end
  local original = cardBytes()
  reopenPage("setup_model_page")
  local children = {}
  w.page.build({ children = children, x = 0, y = 0, w = 700, h = 400, i18n = w.state.i18n })
  local radioSwitch, field
  for i, node in ipairs(children) do
    if node.type == "label" and node.text == "Synchronize Model Parameters" then radioSwitch = children[i+1] end
    if node.type == "label" and node.text == "Parameter 1 Value" then field = children[i+1] end
  end
  assert(radioSwitch and radioSwitch.type == "toggle" and field and type(field.set) == "function", "Model controls not found")
  if mode == "save-stop-prepared" or mode == "save-stop-refused" or mode == "save-stop-saved" then
    radioSwitch.set(true)
    local perform = assert(find(w.home.run, "performSave"))
    local settle = assert(find(perform, "settleRadioSaveEdit"))
    local recover = assert(find(perform, "recoverRadioSaveEdit"))
    local open, attempted, stopped = io.open, false, false
    io.open = function(path, access)
      if string.find(path, "preferences.lua", 1, true) and access == "w" then
        attempted = true
        if mode ~= "save-stop-saved" then return nil, "card refused write" end
      end
      return open(path, access)
    end
    debug.sethook(function()
      local edit = w.state.radioSaveEdit
      local target = debug.getinfo(2, "f").func
      local prepared = mode == "save-stop-prepared" and target == perform and edit and edit.phase == "prepared"
        and w.state.preferences.general.syncparams == true
      local refused = mode == "save-stop-refused" and target == settle and edit and edit.phase == "refused"
      local saved = mode == "save-stop-saved" and target == settle and edit and edit.phase == "saved"
      if prepared or refused or saved then stopped = true; error("CPU limit", 0) end
    end, "l")
    local ok = pcall(perform, { syncparams = true }, true)
    debug.sethook()
    io.open = open
    check(not ok and stopped and (cardBytes() ~= original) == (mode == "save-stop-saved") and w.state.radioSaveEdit ~= nil,
      mode .. ": actual host save stopped with its recovery record and expected card bytes")
    check(attempted == (mode ~= "save-stop-prepared"), mode .. ": the selected host transaction boundary was reached")
    if mode == "save-stop-saved" then
      local recoveryStopped = false
      debug.sethook(function()
        if debug.getinfo(2, "f").func == recover and w.state.saveOutcome and w.state.radioSaveEdit then
          recoveryStopped = true; error("CPU limit", 0)
        end
      end, "l")
      local recovered = pcall(recover, true)
      debug.sethook()
      check(not recovered and recoveryStopped and w.state.radioSaveEdit ~= nil,
        mode .. ": actual recovery stopped after publishing its notice, before releasing the record")
      pass()
      check(w.state.radioSaveEdit == nil and w.state.saveOutcome and w.state.saveOutcome.ok ~= true
        and string.find(w.state.saveOutcome.message, "app.save.radio_saved_message", 1, true)
        and string.find(w.state.saveOutcome.message, "app.save.radio_fc_not_started", 1, true),
        mode .. ": resumed host reports verified radio save and FC write not started")
      w.state.preferences.general.syncname = true
      check(perform() == true and Prefs.load().general.syncparams == true and Prefs.load().general.syncname == true,
        mode .. ": unrelated radio save preserves actually committed value")
      return
    end
    if mode == "save-stop-prepared" then
      -- A later independent write may arrive before the next host pass; the host restores the
      -- captured keys before saving it, without applying the pending Model page draft.
      w.state.preferences.general.syncname = true
      check(perform() == true and Prefs.load().general.syncparams == false and Prefs.load().general.syncname == true,
        mode .. ": unrelated radio save cannot persist an unattempted edit")
    else
      pass()
      check(w.state.saveOutcome and w.state.saveOutcome.ok ~= true
        and string.find(w.state.saveOutcome.message, "app.save.radio_not_saved", 1, true),
        mode .. ": next actual host pass reports the recorded refusal")
      w.state.preferences.general.syncname = true
      check(perform() == true and Prefs.load().general.syncparams == false and Prefs.load().general.syncname == true,
        mode .. ": unrelated radio save cannot persist a refused edit")
    end
    check(w.state.radioSaveEdit == nil and w.state.preferences.general.syncparams == false and w.page.hasUnsavedChanges(),
      mode .. ": live settings restored and pending draft still retryable")
    w.full = false
    assert(run(80, function() return not pageOpen() end), "stopped Model view did not close")
    check(Prefs.load().general.syncparams == false, mode .. ": close cannot persist the abandoned draft")
    return
  end
  if mode == "edit-stop" then
    local setter = assert(find(radioSwitch.set, "onToggle"))
    local count = 0
    debug.sethook(function()
      if debug.getinfo(2, "f").func == setter then
        count = count + 1
        if count == stopCut then error("CPU limit", 0) end
      end
    end, "l")
    local ok = pcall(radioSwitch.set, true)
    debug.sethook()
    if ok then modelSetterCompleted = modelSetterCompleted + 1 else modelSetterStops = modelSetterStops + 1 end
    check(w.page.hasUnsavedChanges() == radioSwitch.get(), "radio edit stop: visible draft and dirty state agree at cut " .. stopCut)
    return
  end
  if mode ~= "fc-only" then radioSwitch.set(mode ~= "radio-false") end
  if mode ~= "radio-refused" and mode ~= "radio-only" and mode ~= "radio-false" and mode ~= "missing-callback" then field.set(field.get() + 1) end
  if mode == "missing-callback" then
    local answer, reason, store = w.page.onSave({ preferences = w.state.preferences, i18n = w.state.i18n })
    check(answer == false and reason == "refused" and store == "radio", mode .. ": absent radio save callback is a refusal")
    check(cardBytes() == original and w.state.preferences.general.syncparams == false and w.page.hasUnsavedChanges(),
      mode .. ": no callback leaves live settings and card unchanged")
    return
  end
  if mode == "radio-only" then w.state.preferences.general.syncname = true end
  local open, attempted = io.open, 0
  io.open = function(path, access)
    if string.find(path, "preferences.lua", 1, true) and access == "w" then
      attempted = attempted + 1
      if mode == "radio-refused" or mode == "mixed-refused" or mode == "both-refused" or mode == "held-refused" then
        return nil, "card refused write"
      end
    end
    return open(path, access)
  end
  if mode == "fc-refused" or mode == "both-refused" or mode == "held-refused" then w.mute[13] = true end
  if mode == "commit-unconfirmed" then w.mute[250] = true end
  local rename, stopped = _G.rename, false
  if mode == "rename-unconfirmed" then
    _G.rename = function(from, to)
      if to == Prefs.getPath() and from == to .. ".tmp" then stopped = true; return 8 end
      return rename(from, to)
    end
  end
  local CS = _G.rfsuite.require("lib/config_store.lua")
  local methods = getmetatable(CS.new({}))
  local storeSave = methods.save
  if mode == "throw-unconfirmed" then
    methods.save = function(self, path, ...)
      local ok, err, disposition = storeSave(self, path, ...)
      if ok and path == Prefs.getPath() then stopped = true; error("CPU limit after radio file write", 0) end
      return ok, err, disposition
    end
  end
  local from = w.cycle
  save()
  if mode == "held-refused" then
    assert(run(150, function() return Pipeline().isActive() end), "held mixed Model save did not start")
    w.full = false
    assert(run(60, function() return not pageOpen() end), "Model view did not close")
    w.mute[13] = nil
    assert(run(600, function() return Pipeline().hasOutcome() end), "closed mixed Model save did not settle")
    check(Pipeline().hasOutcome(), mode .. ": the non-reboot mixed outcome is retained while the view is closed")
    io.open = open
    reopenPage("setup_model_page", false, true)
    assert(run(100, function() return Pipeline().hasOutcome() end), "Model view did not claim its held mixed outcome")
  else
    run(600, function() return Pipeline().hasOutcome() or w.state.saveOutcome ~= nil end)
  end
  io.open, _G.rename, methods.save = open, rename, storeSave
  local progress = Pipeline().getProgress()
  local result = progress and progress.result
  Stubs.lvgl.trees = {}
  assert(find(w.home.run, "M")).buildUI()
  local texts, seen = {}, {}
  local function collect(node)
    if seen[node] then return end
    seen[node] = true
    for _, value in pairs(node) do
      if type(value) == "string" then texts[#texts+1] = value
      elseif type(value) == "table" then collect(value) end
    end
  end
  collect(Stubs.lvgl.trees)
  local notice = table.concat(texts, "\n")
  local writes = got("A", from, { [13] = true, [250] = true })
  if mode == "radio-refused" or mode == "mixed-refused" or mode == "both-refused" then
    check(attempted > 0 and cardBytes() == original, mode .. ": radio card refusal reached without changing its bytes")
    check(w.state.preferences.general.syncparams == false and _G.rfsuite.preferences.general.syncparams == false,
      mode .. ": refused switch does not change the live radio preference")
    check(w.page.hasUnsavedChanges() and radioSwitch.get() == true, mode .. ": pending radio edit remains retryable")
    if mode == "radio-refused" then
      check(writes == "" and w.state.saveOutcome ~= nil and w.state.saveOutcome.ok ~= true,
        mode .. ": radio-only refusal reports an error without FC writes")
    elseif mode == "mixed-refused" then
      check(writes == "13 250" and result and result.saved == true, mode .. ": changed FC half still succeeds")
      check(string.find(notice, "app.save.partial_title", 1, true) and string.find(notice, "app.save.radio_not_saved", 1, true),
        mode .. ": terminal notice reports FC saved but radio refusal")
      run(250)
      check(Pipeline().hasOutcome(), mode .. ": partial success remains until acknowledged")
    else
      check(writes == "" and result and not result.saved and result.radioSettingsResult == "refused",
        mode .. ": each refusal is retained, no commit")
      check(string.find(notice, "app.save.radio_not_saved", 1, true) and string.find(notice, "app.save.failed_title", 1, true),
        mode .. ": both refusals are reported")
    end
    if mode ~= "both-refused" then
      if Pipeline().hasOutcome() then Pipeline().dismiss() end
      run(5)
      local retryAt = w.cycle
      save()
      check(run(100, function() return w.state.saveOutcome ~= nil and not w.page.hasUnsavedChanges() end)
        and got("A", retryAt, { [13] = true, [250] = true }) == "" and Prefs.load().general.syncparams == true,
        mode .. ": retry stores only the outstanding radio edit")
    end
  elseif mode == "fc-refused" then
    check(attempted > 0 and cardBytes() ~= original and w.state.preferences.general.syncparams == true,
      mode .. ": radio change is stored even though the FC write was refused")
    check(result and not result.saved and w.page.hasUnsavedChanges() and writes == "", mode .. ": FC failure remains dirty")
    check(string.find(notice, "app.save.radio_saved_fc_not", 1, true) and string.find(notice, "app.save.partial_title", 1, true),
      mode .. ": terminal notice reports radio saved but FC failure")
  elseif mode == "commit-unconfirmed" then
    check(attempted > 0 and cardBytes() ~= original and writes == "13" and result and result.commitSent and not result.saved,
      mode .. ": radio saved while real EEPROM reply was lost")
    check(string.find(notice, "app.save.radio_saved_fc_unconfirmed", 1, true) and string.find(notice, "app.save.not_confirmed_title", 1, true),
      mode .. ": radio saved and FC commit uncertainty both appear")
  elseif mode == "held-refused" then
    check(attempted > 0 and cardBytes() == original and writes == "13 250" and result and result.saved
      and result.radioSettingsResult == "refused", mode .. ": reentry claims its original mixed outcome")
    check(string.find(notice, "app.save.partial_title", 1, true) and string.find(notice, "app.save.radio_not_saved", 1, true),
      mode .. ": held notice survives the closed view")
    Pipeline().dismiss()
    check(run(400, function() return w.page.canSave() end) and not w.page.hasUnsavedChanges(),
      mode .. ": reentry reads a fresh record without reviving the closed visit's dirty values")
  elseif mode == "fc-only" then
    check(attempted == 0 and cardBytes() == original and writes == "13 250" and result and result.saved,
      mode .. ": FC-only edit never writes the radio file")
  elseif mode == "radio-only" or mode == "radio-false" then
    check(attempted > 0 and cardBytes() ~= original and writes == "" and not w.page.hasUnsavedChanges(),
      mode .. ": successful radio-only edit never sends an FC write")
    local stored = Prefs.load().general
    if mode == "radio-only" then
      check(stored.syncname == true, mode .. ": untouched radio switch retains its newer live value")
    else
      check(stored.syncparams == false, mode .. ": explicit false remains an edited value")
    end
  elseif mode == "rename-unconfirmed" or mode == "throw-unconfirmed" then
    check(stopped and attempted > 0 and writes == "13 250" and result and result.saved and result.radioSettingsResult == "unconfirmed",
      mode .. ": actual radio uncertainty does not suppress the successful FC commit")
    check(w.state.preferences.general.syncparams == true and w.page.hasUnsavedChanges(),
      mode .. ": possible radio commit is not overwritten by an older live value and draft remains dirty")
    check(string.find(notice, "app.save.radio_unconfirmed", 1, true) and string.find(notice, "app.save.partial_title", 1, true),
      mode .. ": radio is explicitly unconfirmed")
    check(Prefs.load().general.syncparams == true, mode .. ": real radio store recovers the written change")
  end
end
for _, mode in ipairs({ "radio-refused", "mixed-refused", "both-refused", "fc-refused", "fc-only", "radio-only", "radio-false", "rename-unconfirmed", "throw-unconfirmed", "commit-unconfirmed", "held-refused", "missing-callback", "save-stop-prepared", "save-stop-refused", "save-stop-saved" }) do modelRadioSave(mode) end
for cut = 1, 5 do modelRadioSave("edit-stop", cut) end
check(modelSetterStops > 0 and modelSetterCompleted > 0, "radio edit stop sweep reaches actual stops and completed setters")

-- Exercise the hosted tool's two-store continuation, including the boundary
-- at which the model is stored while the radio file is still untouched.
for _, mixed in ipairs({ false, true }) do
  newWorld(false)
  local session = _G.rfsuite.session
  local MP, CS = _G.rfsuite.require("lib/model_preferences.lua"), _G.rfsuite.require("lib/config_store.lua")
  local Prefs = _G.rfsuite.require("lib/preferences.lua")
  local prefs = MP.loadByMcuId(session.mcu_id, true)
  prefs.audio_events.esc_threshold, prefs.audio_events.esc_critical = 70, 80
  assert(MP.saveByMcuId(session.mcu_id, prefs))
  local accepted, path = MP.loadByMcuId(session.mcu_id, true)
  Msp().setModelPreferences(accepted, path)
  reopenPage("settings_audio_events_esc_page", false)
  assert(run(400, function() return w.queue:isProcessed() and not w.state.pendingBuildUI end))
  local ui = assert(find(w.page.onSave, "ui"))
  local function radioBytes()
    local file = io.open(Prefs.getPath(), "rb")
    if not file then return nil end
    local content = file:read("a"); file:close(); return content
  end
  local original = radioBytes()
  local desiredRadio = not ui.config.mcu_temperature
  ui.config.esc_threshold, ui.dirty = 99, true
  if mixed then ui.config.mcu_temperature = desiredRadio end
  save()
  assert(run(400, function() return session.modelPreferences.audio_events.esc_threshold == 99 end))
  if mixed then
    check(w.state.pendingSaveAction ~= nil and ui.dirty and radioBytes() == original,
      "mixed audio save: model stored before the outstanding radio pass")
  end
  assert(run(400, function() return not ui.dirty and w.state.pendingSaveAction == nil end))
  check(w.state.saveOutcome and w.state.saveOutcome.message == "@i18n(app.save.done_message)@",
    "hosted audio reports the shared success after either save path")
  local fresh = CS.new({name = "model preferences", schema = MP.MODEL_SCHEMA}):load(path,{recover=false, legacy=false})
  check(fresh.audio_events.esc_threshold == 99 and fresh.audio_events.esc_critical == 80, "hosted audio saves only the edited model threshold")
  if mixed then
    check(Prefs.load().audio_events.mcu_temperature == desiredRadio, "mixed audio radio continuation persists the intended row")
  else
    check(radioBytes() == original, "model-only hosted audio save leaves radio file byte-identical")
  end
end

finish()
