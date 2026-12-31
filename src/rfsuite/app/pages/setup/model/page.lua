-- The model configuration the FLIGHT CONTROLLER carries, and the radio-side features it asks
-- for. Read and written over MSP_PILOT_CONFIG / MSP_SET_PILOT_CONFIG.
--
-- Three (type, value) slots let a craft carry its own settings and have the radio apply them on
-- connect: a slot can name one of the radio's three flight timers or one of GV1..GV9. A flag
-- bit, from API 12.09 onwards, lets the craft say whether it renames the radio's model.
--
-- These belong here rather than in the suite's own settings because they are stored on the
-- BOARD: they travel with the helicopter, not with the radio, and a second radio flying the
-- same craft gets them too.

local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Controls = nil
local Common = nil
local MspRuntime = nil
local SavePipeline = nil
local PilotConfigApi = nil
local t = nil

local PARAM_SLOTS = 3

local function pageText(i18n, key, fallback)
  if t then
    local translated = t(i18n, key, fallback)
    if translated ~= nil and translated ~= "" and translated ~= key then
      return translated
    end
  end
  return fallback
end

-- The parameter types, in the firmware's own order: nothing, the three timers, then GV1..GV9.
local function typeOptions(i18n)
  local out = { { value = 0, label = pageText(i18n, "param_none", "None") } }
  for i = 1, 3 do
    out[#out + 1] = { value = i, label = pageText(i18n, "param_timer", "Timer") .. " " .. i }
  end
  for i = 1, 9 do
    out[#out + 1] = { value = 3 + i, label = "GV" .. i }
  end
  return out
end

local function newRuntime()
  return { readPending = false, requestRebuild = nil }
end

-- The two radio-side preferences this page now also owns, and why they are here.
--
-- Both decide whether something the BOARD carries is applied to the radio, so they belong beside
-- what they act on rather than in a settings page of their own. The name is the sharper case:
-- from MSP API 12.09 the craft carries a MODEL_SET_NAME bit and the preference is not consulted
-- at all, so one control has to stand for both mechanisms and pick by what the board reported.
--
-- They are radio-WIDE, unlike everything else on this page. That is not something to hide behind
-- a per-model heading, so each says so where it is drawn.
local prefs = {
  loaded = false,
  changed = {},
  syncname = false,
  syncparams = false,
}

local ui = {
  loaded = false,
  dirty = false,
  loading = false,
  config = {
    model_id = 0,
    model_flags = nil,          -- nil until a flight controller that HAS the field answers
  },
  sections = { params = true, features = true },
  runtime = newRuntime(),
}

local RADIO_FIELDS = {
  { key = "syncname", type = "bool", default = false },
  { key = "syncparams", type = "bool", default = false }
}
local function loadPrefs(preferences)
  if prefs.loaded then return end
  Common.readSettings(preferences, "general", RADIO_FIELDS, prefs)
  prefs.loaded = true
end

-- The rows' `?` texts, built when the `?` is pressed rather than with the page: the page's build
-- counts against the instruction budget of the pass it is built in, and a text nobody asks for
-- would be built on every one. The controls take any non-empty marker as "this row has help" and
-- hand the press to `onHelp`, which shows the text the way they would.
local HELP = {
  param_type = function(i18n)
    return pageText(i18n, "help_param_type", "What this slot sets on the radio when the flight controller connects: None, one of the radio's three timers, or a global variable GV1 to GV9.")
  end,
  param_value = function(i18n)
    return pageText(i18n, "help_param_value", "For a timer, its start value; for a global variable, its value in flight mode 0. -32000 to 32000. Greyed out while the slot's type is None.")
  end,
  sync_params = function(i18n)
    return pageText(i18n, "help_sync_params", "Whether this radio applies the three parameters when a flight controller connects. Stored on this radio, for every model.")
  end,
  set_name = function(i18n)
    return pageText(i18n, "help_set_name", "Whether the radio's model is renamed after the craft name the flight controller reports.")
  end,
}

local function helpPress(key, i18n, title)
  return function()
    if not (lvgl and lvgl.message) then return end
    lvgl.message({ title = title or "Help", message = HELP[key](i18n) })
  end
end

-- A switch over one of them. Its one map assignment holds the requested value (including
-- false) and establishes dirtiness together, even if the pass stops just after the edit.
local function prefValue(key)
  local changed = prefs.changed[key]
  if changed ~= nil then return changed end
  return prefs[key]
end

local function prefSwitch(children, x, cursorY, w, label, key, onHelp, changed)
  return Controls.appendRadioSwitch(children, x, cursorY, w, label,
    function() return prefValue(key) == true end,
    function(on)
      if prefValue(key) == on then return end
      prefs.changed[key] = on
      if changed then changed() end
    end,
    nil,
    { helpText = "?", helpTitle = label, onHelp = onHelp })
end

-- A slot that names one of the two variables in-flight tuning drives has two writers: on every connect the radio puts the slot's
-- value in, and in flight the tuning writes its own. Neither place shows the other, as the slots are kept on
-- the flight controller and the two variables on the radio.
--
-- The two keys and what they are where the file does not hold them are those of widgets/dashboard/inflight/setup.lua, which is
-- too large to load here for two numbers; bin/settings/verify_model_inflight_variables.lua holds the two together.
local INFLIGHT_VARIABLES = { bank_gvar = 6, value_gvar = 5 }
-- The types 4 to 12 are GV1 to GV9.
local TYPE_BEFORE_GV1 = 3
local claimed = {}

local function readClaimed(preferences)
  claimed = {}
  -- On as the dashboard takes it (inflightEnabled in widgets/dashboard/runtime.lua): the preview, and this radio model.
  local general = type(preferences) == "table" and preferences.general
  local section = type(preferences) == "table" and preferences.inflight
  if type(general) ~= "table" or general.preview_inflight_tuning ~= true then return end
  if type(section) ~= "table" or section.enabled ~= true then return end
  for key, default in pairs(INFLIGHT_VARIABLES) do
    local variable = math.floor((tonumber(section[key]) or default) + 0.5)
    claimed[math.max(0, math.min(9, variable)) + TYPE_BEFORE_GV1] = true
  end
  claimed[TYPE_BEFORE_GV1] = nil -- variable 0 is none, and this type a timer
end

--- Has a slot of this type two writers? Only where this radio applies the slots at all.
local function twoWriters(paramType)
  return prefValue("syncparams") == true and claimed[paramType] == true
end

local function appendRadioWideNote(children, x, cursorY, w, i18n)
  children[#children + 1] = {
    type = "label", x = x + 10, y = cursorY, w = w - 10,
    text = pageText(i18n, "radio_wide", "Stored on this radio, for every model"),
    color = Palette.accent,
    font = SMLSIZE,
  }
  return cursorY + 20
end

for i = 1, PARAM_SLOTS do
  ui.config["model_param" .. i .. "_type"] = 0
  ui.config["model_param" .. i .. "_value"] = 0
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = (_G.rfsuite.require or loadModule)("tasks/msp/runtime.lua") end
  if not SavePipeline then SavePipeline = (_G.rfsuite.require or loadModule)("tasks/msp/save_pipeline.lua") end
  if not PilotConfigApi then PilotConfigApi = loadModule("tasks/msp/api/pilot_config.lua") end
  if not t then t = Common and Common.pageT("setup_model") or nil end
  if type(ui.runtime) ~= "table" then ui.runtime = newRuntime() end
  if not ui.form and Common and type(Common.createFormRuntime) == "function" then
    ui.form = Common.createFormRuntime(ui)
  end
end

local function rebuild()
  if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
end

-- ─── The read ────────────────────────────────────────────────────────────────

local function queueRead()
  if ui.runtime.readPending then return false, "read_pending" end
  if not MspRuntime or not PilotConfigApi or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end
  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then return false, "msp_queue_unavailable" end

  ui.runtime.readFailed = false
  ui.loading = true
  rebuild()

  -- A reply that does not parse, a timeout and a cleared request all end the read as failed:
  -- the page says so and waits for Reload, rather than queueing the same read again from the
  -- next wakeup and showing "Reading" for as long as the board does not answer. An answer that
  -- arrives after the page was closed belongs to no visit and is dropped.
  local runtime, common = ui.runtime, Common
  local function failRead()
    if ui.runtime == runtime then common.failPageRead(ui) end
  end
  queue:add({
    command = PilotConfigApi.command,
    simulatorResponse = PilotConfigApi.simulatorResponse,
    processReply = function(message, buf)
      if ui.runtime ~= runtime then return end
      local parsed = PilotConfigApi.parse(buf)
      if parsed then
        ui.config.model_id = parsed.model_id or 0
        -- Left nil when the board did not send the word. That is not the same as zero, and the
        -- write path depends on the difference: a zero written back to a board that HAS the
        -- field would clear both bits without anybody asking.
        ui.config.model_flags = parsed.model_flags
        for i = 1, PARAM_SLOTS do
          ui.config["model_param" .. i .. "_type"] = parsed["model_param" .. i .. "_type"] or 0
          ui.config["model_param" .. i .. "_value"] = parsed["model_param" .. i .. "_value"] or 0
        end
        ui.loaded = true
        ui.dirty = false
      else
        return failRead()
      end
      if type(MspRuntime.completePageRead) == "function" then MspRuntime.completePageRead(message) end
      ui.runtime.readPending = false
      ui.loading = false
      rebuild()
    end,
    errorHandler = function()
      failRead()
    end
  })
  -- Pending only once the request is queued: a stop before that has nothing to wait for.
  ui.runtime.readPending = true
  return true, nil
end

-- ─── The write ───────────────────────────────────────────────────────────────

local function queueWrite(radioStatus)
  if not SavePipeline then SavePipeline = (_G.rfsuite.require or loadModule)("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or not PilotConfigApi then return false, "msp_runtime_unavailable" end

  local payload = { model_id = ui.config.model_id, model_flags = ui.config.model_flags }
  for i = 1, PARAM_SLOTS do
    payload["model_param" .. i .. "_type"] = ui.config["model_param" .. i .. "_type"]
    payload["model_param" .. i .. "_value"] = ui.config["model_param" .. i .. "_value"]
  end

  local runtime = ui.runtime
  return SavePipeline.start({
    pageId = "setup_model",
    radioSettingsResult = radioStatus,
    steps = {
      {
        label = "MSP_SET_PILOT_CONFIG",
        command = PilotConfigApi.writeCommand,
        readCommand = PilotConfigApi.command,
        payload = PilotConfigApi.buildWritePayload(payload)
      }
    },
    -- No reboot. This writes a parameter group and the commit persists it; nothing here changes
    -- anything the flight controller has to restart to pick up.
    reboot = false,
    onSaved = function() if ui.runtime == runtime then ui.dirty = false end end,
    onDone = function(result)
      if ui.runtime ~= runtime then return end
      if result.status ~= "done" then ui.dirty = true end
      rebuild()
    end
  })
end

-- ─── Sections ────────────────────────────────────────────────────────────────

local function slotGetterSetter(key)
  return function() return ui.config[key] end,
         function(v)
           if ui.config[key] == v then return end
           ui.config[key] = v
           ui.dirty = true
         end
end

local function buildParams(cursorY, children, x, w, i18n)
  local options = typeOptions(i18n)
  for i = 1, PARAM_SLOTS do
    local typeKey = "model_param" .. i .. "_type"
    local valueKey = "model_param" .. i .. "_value"
    local getType, setType = slotGetterSetter(typeKey)
    local getValue, setValue = slotGetterSetter(valueKey)

    local typeLabel = string.format(pageText(i18n, "param_type", "Parameter %d Type"), i)
    cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w, typeLabel,
      options, getType(),
      -- The value, not the index: appendComboSelect resolves the index itself and hands the
      -- option's own value over. The first version of this page took it for an index and would
      -- have written Timer 1 wherever the pilot chose None.
      function(value)
        -- The line below the slot comes, goes and names its variable with a new layout, which is asked for only then.
        local before = getType()
        setType(value)
        if value ~= before and (twoWriters(before) or twoWriters(value)) then rebuild() end
      end,
      { helpText = "?", helpTitle = typeLabel, onHelp = helpPress("param_type", i18n, typeLabel) })

    local valueLabel = string.format(pageText(i18n, "param_value", "Parameter %d Value"), i)
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, valueLabel,
      { min = -32000, max = 32000, step = 1, get = getValue, set = setValue,
        enabled = function() return getType() ~= 0 end,
        helpText = "?", helpTitle = valueLabel, onHelp = helpPress("param_value", i18n, valueLabel) })

    if twoWriters(getType()) then
      children[#children + 1] = {
        type = "label", x = x + 10, y = cursorY, w = w - 10,
        text = string.format(pageText(i18n, "param_two_writers", "GV%d is changed by in-flight tuning as well"), getType() - TYPE_BEFORE_GV1),
        color = Palette.warning,
        font = SMLSIZE,
      }
      cursorY = cursorY + 20
    end
  end

  -- Whether the radio applies them at all. There is no MODEL_SET_PARAMS bit -- the flags word
  -- governs the name and the capacity announcement only -- so this one is the radio's decision on
  -- every firmware, and it has no version to branch on.
  local syncLabel = pageText(i18n, "sync_params", "Synchronize Model Parameters")
  cursorY = cursorY + prefSwitch(children, x, cursorY, w, syncLabel, "syncparams",
    helpPress("sync_params", i18n, syncLabel), function()
      for i = 1, PARAM_SLOTS do
        if claimed[ui.config["model_param" .. i .. "_type"]] then return rebuild() end
      end
    end)
  cursorY = appendRadioWideNote(children, x, cursorY, w, i18n)

  return cursorY
end

local function flagSwitch(children, x, cursorY, w, label, bit, onHelp)
  return Controls.appendRadioSwitch(children, x, cursorY, w, label,
    function() return PilotConfigApi.flagSet(ui.config.model_flags, bit) == true end,
    function(on)
      local next_ = PilotConfigApi.withFlag(ui.config.model_flags, bit, on)
      if next_ == ui.config.model_flags then return end
      ui.config.model_flags = next_
      ui.dirty = true
    end,
    nil,
    { helpText = "?", helpTitle = label, onHelp = onHelp })
end

-- ONE control for the model name, and which store it writes is decided by what the board sent.
--
-- From MSP API 12.09 the craft carries the decision, and `model_name_sync` reads that bit first;
-- below it the field is not in the message at all and the radio preference is the only thing that
-- can decide. A pilot should not have to know which of those he is looking at, and above all the
-- two must never both be offered -- one of them would then be answering a question the other had
-- already settled. `model_flags` is nil exactly when the board did not report the word, which is
-- the same test the task itself branches on.
--
-- Initial fuel announcement is governed by the radio preference under Audio Events settings.
local function buildFeatures(cursorY, children, x, w, i18n)
  local boardDecides = ui.config.model_flags ~= nil

  if boardDecides then
    local nameLabel = pageText(i18n, "flag_set_name", "Set Model Name on the Radio")
    cursorY = cursorY + flagSwitch(children, x, cursorY, w, nameLabel,
      PilotConfigApi.FLAG_SET_NAME, helpPress("set_name", i18n, nameLabel))
    return cursorY
  end

  local nameLabel = pageText(i18n, "flag_set_name", "Set Model Name on the Radio")
  cursorY = cursorY + prefSwitch(children, x, cursorY, w, nameLabel, "syncname",
    helpPress("set_name", i18n, nameLabel))
  cursorY = appendRadioWideNote(children, x, cursorY, w, i18n)

  return cursorY
end

local SECTIONS = {
  { key = "params",   titleKey = "section_params",   titleFallback = "Model Parameters", build = buildParams },
  { key = "features", titleKey = "section_features", titleFallback = "Radio Features",   build = buildFeatures },
}

-- ─── Module API ──────────────────────────────────────────────────────────────

function M.getHeaderActions()
  ensureDeps()
  return { save = true, reload = true, help = true }
end

local function advanceRead(preferences)
  ensureDeps()
  loadPrefs(preferences)
  if not ui.loaded and not ui.runtime.readPending and not ui.runtime.readFailed then
    -- A dismissed save keeps its mixed outcome for this page. Claim it after the active
    -- save has settled, and read the FC again for the new visit.
    local outcome = SavePipeline and type(SavePipeline.hasOutcome) == "function" and SavePipeline.hasOutcome()
    if not outcome and SavePipeline and type(SavePipeline.isActive) == "function" and SavePipeline.isActive() then return end
    if not outcome and SavePipeline and type(SavePipeline.takeResult) == "function" then SavePipeline.takeResult("setup_model") end
    queueRead()
  end
end

function M.wakeup(ctx)
  advanceRead(ctx and ctx.preferences)
end

-- The board half is written from what this visit read. After a failed read -- a Reload whose
-- read did not come back included, which leaves an earlier edit standing -- the host refuses
-- the save rather than sending values the flight controller never confirmed.
function M.canSave()
  return ui.loaded == true and ui.runtime ~= nil and not ui.runtime.readPending
end

function M.onReload(ctx)
  ensureDeps()
  -- Both stores go back to what is stored, because that is what a reload is for: a switch touched
  -- by mistake is put back here the same way a board-side field is, and an unsaved preference edit
  -- is dropped on close anyway, so keeping one across a reload only made the two disagree.
  prefs.loaded = false
  prefs.changed = {}
  loadPrefs(ctx and ctx.preferences)
  ui.loaded = false
  queueRead()
end

-- Two destinations, and each is written only when it changed.
--
-- The radio's file goes first. A refusal leaves the draft available for a retry; only the
-- keys this visit edited are passed to the host. The host owns applying and settling the live
-- values even if the page's Save pass is stopped.
local function saveRadio(ctx)
  if not ctx or type(ctx.preferences) ~= "table" or type(ctx.savePreferences) ~= "function" then return "refused" end
  if not Common.radioSaveReady(ctx.preferences) then return "unread" end
  local called, ok, err, disposition, acknowledge = pcall(Common.saveRadio, ctx, nil, nil, nil, nil,
    { radioChanges = prefs.changed, fcPending = ui.dirty, report = false })
  if called and ok == true then
    for key, value in pairs(prefs.changed) do prefs[key] = value end
    prefs.changed = {}
    return "saved", acknowledge
  end
  if called and ok == false and disposition == "refused" then
    return err == "unread" and "unread" or "refused", acknowledge
  end
  return "unconfirmed", acknowledge
end

-- The two destinations remain independent: a failed radio write must not stop a changed FC
-- parameter group, and an FC failure cannot undo a verified radio save.
function M.onSave(ctx)
  ensureDeps()
  local radioStatus, acknowledge
  if next(prefs.changed) ~= nil then radioStatus, acknowledge = saveRadio(ctx) end
  -- The radio's settings were not read from the card, so this save writes nothing, the board's part
  -- included: the pilot is told why, and both edits wait.
  if radioStatus == "unread" then return false, "unread", "radio" end

  -- The board is written only when something of the board's changed. A save that moved nothing
  -- but a radio preference has nothing to send; sending anyway costs an EEPROM commit, and on a
  -- craft that has gone away it fails over a setting that was stored fine.
  if ui.dirty then
    local ok, err = queueWrite(radioStatus)
    if not ok then
      return false, err or "write_failed", nil, radioStatus == "saved" and "radio" or radioStatus and "radio_" .. radioStatus
    end
    if type(acknowledge) == "function" then acknowledge() end
  elseif radioStatus == "saved" then
    return true, "saved"
  elseif radioStatus then
    return false, radioStatus, "radio"
  end
end

function M.getViewState(requestRebuild, i18n, _, preferences)
  -- No callback yet: this build draws the loading view of a read it starts, not slots nobody has read.
  advanceRead(preferences)
  ui.runtime.requestRebuild = requestRebuild
  -- Also while the read cannot begin yet, behind a save that is under way.
  if ui.loading or not (ui.loaded or ui.runtime.readFailed) then
    return "waiting", nil, pageText(i18n, "loading_message", "Reading from the flight controller")
  end
  -- Not the sections: their slots would show zeros the board never sent.
  if ui.runtime.readFailed then return "failed" end
end

function M.build(ctx)
  ensureDeps()
  loadPrefs(ctx and ctx.preferences)
  readClaimed(ctx and ctx.preferences)
  local children = ctx.children
  local x, w = ctx.x, ctx.w
  local i18n = ctx.i18n
  ui.runtime.requestRebuild = ctx.requestRebuild
  if ui.form and type(ui.form.setRequestRebuild) == "function" then
    ui.form.setRequestRebuild(ctx.requestRebuild)
  end
  local cursorY = ctx.y

  for i, section in ipairs(SECTIONS) do
    if i > 1 then cursorY = cursorY + 10 end
    local key = section.key
    Controls.appendSectionHeader(children, x, cursorY, w,
      pageText(i18n, section.titleKey, section.titleFallback),
      ui.sections[key],
      ui.form and ui.form.getSectionToggleHandler(key) or nil)
    cursorY = cursorY + Controls.SECTION_H
    if ui.sections[key] then
      cursorY = section.build(cursorY, children, x, w, i18n)
    end
  end
end

function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui)
  end
  ui.loaded = false
  ui.runtime = newRuntime()
  ui.form = nil
  -- Reload from the file next time. An unsaved edit is dropped on close here exactly as the
  -- board-side fields are, so the two halves of this page behave the same way.
  prefs.loaded = false
  prefs.changed = {}
  Controls = nil
  Common = nil
  MspRuntime = nil
  SavePipeline = nil
  PilotConfigApi = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true or next(prefs.changed) ~= nil
end

return M
