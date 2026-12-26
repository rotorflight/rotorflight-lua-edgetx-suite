local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Controls = nil
local Common = nil
local MspRuntime = nil
local StatusApi = nil
local Calibration = nil
local ConfirmDialog = nil
local Log = nil
local Reader = nil
local t = nil
local RECORD = { key = "setup_accelerometer", pageId = "setup_accelerometer", reads = { { api = "acc_trim" } } }

local LOG_TAG = "accelerometer"

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0,
  calibrating = false,
  calibration = nil,
  notice = nil
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = (_G.rfsuite.require or loadModule)("tasks/msp/runtime.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not StatusApi then StatusApi = loadModule("tasks/msp/api/status.lua") end
  if not Calibration then Calibration = loadModule("app/pages/setup/accelerometer/calibration.lua") end
  if not ConfirmDialog then ConfirmDialog = (_G.rfsuite.require or loadModule)("ui/confirm_dialog.lua") end
  if not t then t = Common and Common.pageT("setup_accelerometer") or nil end

  if type(ui.runtime) ~= "table" then
    ui.runtime = {}
  end
end

-- Formats only when the level passes (Log.emitf), so the lines cost nothing at the default level.
-- The module is looked up on the first line, not in ensureDeps: only the save path logs, and the
-- page's build stays as it was.
local function logf(level, fmt, ...)
  if Log == nil then Log = (_G.rfsuite and _G.rfsuite.require or loadModule)("lib/log.lua") or false end
  if Log and type(Log.emitf) == "function" then Log.emitf(LOG_TAG, level, fmt, ...) end
end

local function pageText(i18n, key, fallback)
  if t then
    local translated = t(i18n, key, fallback)
    if translated ~= nil and translated ~= "" and translated ~= key then
      return translated
    end
  end
  return fallback
end

local function getBaseTitle()
  return pageText(nil, "title", "Accelerometer")
end

function M.wakeup(ctx)
  ensureDeps()
  if Reader then Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild) end
  if ui.calibration then ui.calibration.wakeup() end
end

function M.getHeaderActions()
  return {
    save = not ui.calibrating,
    reload = not ui.calibrating,
    star = not ui.calibrating,
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  local view, progress, text = Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading accelerometer trims"), getBaseTitle())
  if ui.notice then
    return "notice", ui.notice.title, ui.notice.message, function()
      ui.notice = nil
      if ui.runtime and ui.runtime.requestRebuild then ui.runtime.requestRebuild() end
    end
  end
  if view == "loading" then return view, progress, text end
  if ui.calibrating then
    local phase = ui.calibration and ui.calibration.phase or "check"
    local title, message
    if phase == "check" then
      title = pageText(i18n, "checking_title", "Checking")
      message = pageText(i18n, "checking_message", "Checking the flight controller before calibration. Keep the model level and still.")
    elseif phase == "start" then
      title = pageText(i18n, "starting_title", "Starting")
      message = pageText(i18n, "starting_message", "Requesting calibration. Keep the model level and still.")
    else
      title = pageText(i18n, "calibrating_title", "Calibrating")
      message = pageText(i18n, "calibrating_message", "Calibrating accelerometer. Please keep the model level and still.")
    end
    return "working", nil, message, title
  end
  return view, progress, text
end

function M.build(ctx)

  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n
  
  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return not ui.calibrating and Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end
  local displayTitle = getBaseTitle()

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(displayTitle, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  cursorY = cursorY + 10

  -- 1) Roll
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "roll", "Roll"),
    {
      min = -300,
      max = 300,
      get = function() return ui.config.roll or 0 end,
      set = function(val)
        if canEdit() and ui.config.roll ~= val then
          ui.config.roll = val
          ui.dirty = true
        end
      end,
      helpTitle = pageText(i18n, "roll", "Roll"),
      helpText = pageText(i18n, "help_roll",
        "Value in tenths of a degree, shown without a unit; raise it to correct a drift to the left, lower it for a drift to the right.")
    }
  )

  -- 2) Pitch
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "pitch", "Pitch"),
    {
      min = -300,
      max = 300,
      get = function() return ui.config.pitch or 0 end,
      set = function(val)
        if canEdit() and ui.config.pitch ~= val then
          ui.config.pitch = val
          ui.dirty = true
        end
      end,
      helpTitle = pageText(i18n, "pitch", "Pitch"),
      helpText = pageText(i18n, "help_pitch",
        "Value in tenths of a degree, shown without a unit; raise it to correct a drift to the rear, lower it for a drift to the front.")
    }
  )
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  if ui.calibrating then return false end
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local roll, pitch = ui.config.roll, ui.config.pitch
  local ok, err = Reader.save(ui, RECORD, { steps = { Reader.step(ui, RECORD, "acc_trim", ui.config) }, onDone = function(result)
    local saved = result.saved == true
    if saved then logf("debug", "trims stored roll=%s pitch=%s", tostring(roll), tostring(pitch)) end
    logf(saved and "info" or "warn", "save %s saved=%s step=%s", tostring(result.status), tostring(saved), tostring(result.step))
  end })
  if ok then logf("trace", "save started roll=%s pitch=%s", tostring(roll), tostring(pitch))
  else logf("warn", "save refused reason=%s", tostring(err)) end
  -- Saved is reported by the save notice once the flight controller has answered the EEPROM write.
  return ok, err
end

function M.onReload()
  if ui.calibrating then return false end
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/accelerometer/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end

-- lib/audio.lua through the suite's module cache where there is one, so the beep plays at the level
-- the tool's own announcements are at; looked up on the first beep and again after a failed lookup,
-- so one load that fails does not leave every later beep at the radio's own volume.
local Audio = nil

local function beep()
  if not Audio then
    local mod = nil
    if _G.rfsuite and type(_G.rfsuite.require) == "function" then
      local ok, m = pcall(_G.rfsuite.require, "lib/audio.lua")
      if ok then mod = m end
    end
    if type(mod) ~= "table" then mod = loadModule("lib/audio.lua") end
    if type(mod) == "table" and type(mod.playRawFile) == "function" then Audio = mod end
  end
  if Audio then
    Audio.playRawFile("/SOUNDS/rf/beep.wav")
  elseif type(playFile) == "function" then
    pcall(playFile, "/SOUNDS/rf/beep.wav")
  end
end

local function calibrationResult(i18n, result, phase)
  ui.calibrating = false
  ui.calibration = nil
  local message
  if result == "complete" then
    message = pageText(i18n, "calibrated_message", "Accelerometer calibrated successfully and saved to EEPROM.")
    beep()
    Reader.read(ui, RECORD, true)
  elseif result == "armed" then
    message = pageText(i18n, "calibration_armed", "Disarm the model before calibrating.")
  elseif result == "no_acc" then
    message = pageText(i18n, "calibration_no_acc", "The flight controller reports no accelerometer.")
  elseif result == "busy" then
    message = pageText(i18n, "calibration_busy",
      "The flight controller is already calibrating. Keep the model still and wait before trying again.")
  elseif result == "disconnected" then
    message = pageText(i18n, "calibration_disconnected", "Connection lost. Keep the model still; reconnect to check the result.")
  elseif result == "check_failed" then
    message = pageText(i18n, "calibration_check_failed", "No valid status received. Calibration was not requested. Check the connection.")
  elseif result == "start_failed" then
    message = pageText(i18n, "calibration_start_failed",
      "No start acknowledgement received. Keep the model still and check the controller.")
  elseif result == "timeout_active" then
    message = pageText(i18n, "calibration_timeout_active",
      "Calibration started; completion is unconfirmed. Keep the model still, then reload trims and verify the result.")
  elseif result == "timeout_unseen" then
    message = pageText(i18n, "calibration_timeout_unseen",
      "No active calibration observed. Keep the model still and check the controller before another attempt.")
  elseif result == "unavailable" then
    message = pageText(i18n, "calibration_unavailable", "Calibration support is unavailable. Check the RFSuite installation.")
  else
    message = pageText(i18n, "calibration_interrupted",
      "Calibration monitoring was interrupted. Keep the model still and check the controller.")
  end
  local title
  if result == "complete" then
    title = pageText(i18n, "calibrated_title", "Calibrated")
  elseif phase == "check" then
    title = pageText(i18n, "calibration_not_started_title", "Calibration not started")
  else
    title = pageText(i18n, "calibration_unconfirmed_title", "Calibration not confirmed")
  end
  ui.notice = {
    title = title,
    message = message
  }
  if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
end

function M.onStar(ctx)
  if ui.calibrating or Reader.isSaving(RECORD) or ui.loading or ui.runtime.readPending or not ConfirmDialog then return false end
  local i18n = ctx and ctx.i18n
  local runtime = ui.runtime
  local session = getSession()
  ConfirmDialog.show({
    title = pageText(i18n, "msg_calibrate", "Calibrate the accelerometer?"),
    message = pageText(i18n, "calibration_confirm",
      "Disarm and hold the model level and still before confirming. Keep it still until completion; saving is automatic."),
    onConfirm = function()
      if ui.runtime ~= runtime or ui.calibrating or Reader.isSaving(RECORD) then return end
      if getSession() ~= session or not session or session.isConnected ~= true then
        calibrationResult(i18n, "disconnected", "check")
        return
      end
      local mspState = MspRuntime and MspRuntime.getState()
      local queue = mspState and mspState.queue
      if not queue or not Calibration or not StatusApi then
        calibrationResult(i18n, "unavailable", "check")
        return
      end
      ui.notice = nil
      ui.calibrating = true
      ui.calibration = Calibration.start(queue, StatusApi, session, getSession, function(result, phase)
        if ui.runtime == runtime then calibrationResult(i18n, result, phase) end
      end, function()
        if ui.runtime == runtime and type(runtime.requestRebuild) == "function" then runtime.requestRebuild() end
      end)
      if type(runtime.requestRebuild) == "function" then runtime.requestRebuild() end
    end
  })
  return true
end


function M.onClose()
  if ui.calibration then ui.calibration.cancel() end
  ui.calibration = nil
  ui.calibrating = false
  ui.notice = nil
  ui.loading = false
  -- A save still running carries on without the page.
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Common = nil
  MspRuntime = nil
  StatusApi = nil
  Calibration = nil
  ConfirmDialog = nil
  Log = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
