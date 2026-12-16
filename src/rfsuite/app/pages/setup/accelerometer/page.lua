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
local AccTrimApi = nil
local StatusApi = nil
local Calibration = nil
local LoadingOverlay = nil
local ConfirmDialog = nil
local SavePipeline = nil
local Log = nil
local t = nil

local PAGE_ID = "setup_accelerometer"
local LOG_TAG = "accelerometer"

local function newRuntime()
  return {
    readPending = false,
    requestRebuild = nil,
    lastSessionSignature = nil
  }
end

local ui = {
  loaded = false,
  dirty = false,
  config = {
    roll = 0,
    pitch = 0
  },
  runtime = newRuntime(),
  loading = false,
  progress = 0,
  baseTitle = nil,
  calibrating = false,
  calibration = nil,
  saving = false,
  notice = nil
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not AccTrimApi then AccTrimApi = loadModule("tasks/msp/api/acc_trim.lua") end
  if not StatusApi then StatusApi = loadModule("tasks/msp/api/status.lua") end
  if not Calibration then Calibration = loadModule("app/pages/setup/accelerometer/calibration.lua") end
  if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if not t then t = Common and Common.pageT("setup_accelerometer") or nil end

  if type(ui.runtime) ~= "table" then
    ui.runtime = newRuntime()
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

local function getAccConfig(session)
  if type(session) ~= "table" then return nil end
  if type(session.setup_accelerometer) ~= "table" then
    session.setup_accelerometer = {}
  end
  return session.setup_accelerometer
end

local function loadFromSession()
  local session = getSession()
  local accConfig = getAccConfig(session)
  if not accConfig then return end
  ui.config.roll = tonumber(accConfig.roll) or 0
  ui.config.pitch = tonumber(accConfig.pitch) or 0
end

local function queueAccRead(isAutoReload)
  if ui.runtime.readPending then return false, "read_pending" end
  ui.runtime.readComplete = false
  if not MspRuntime or not AccTrimApi or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end

  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then
    return false, "msp_queue_unavailable"
  end

  local runtime = ui.runtime
  local readValid = true
  ui.runtime.readPending = true
  if not isAutoReload then
    ui.loading = true
    ui.progress = 0
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end

  queue:add({
    command = AccTrimApi.command,
    simulatorResponse = AccTrimApi.simulatorResponse,
    processReply = function(self, buf)
      if ui.runtime ~= runtime then return end
      local parsed = AccTrimApi.parse(buf)
      if type(parsed) ~= "table" then return Common.failPageRead(ui) end
      if parsed then
        ui.config.roll = parsed.roll
        ui.config.pitch = parsed.pitch
        
        -- Sync to session
        local session = getSession()
        if session then
          local accConfig = getAccConfig(session)
          if accConfig then
            accConfig.roll = ui.config.roll
            accConfig.pitch = ui.config.pitch
          end
        end
      end

      ui.runtime.readPending = false
      ui.loading = false
      ui.dirty = false
      ui.progress = 100
      ui.runtime.readComplete = readValid
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    errorHandler = function()
      if ui.runtime ~= runtime then return end
      readValid = false
      ui.runtime.readPending = false
      ui.loading = false
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  })

  return true, nil
end

-- The trim write and the EEPROM write belong to the save pipeline, not to this page: the trims
-- count as saved only once the flight controller has answered both, and a refused or unanswered
-- write ends the save as failed, with the edit still on the page. The page can be left while the
-- writes are on the wire, and its close releases ui.runtime and the module handles above, so the
-- callbacks below act only on the visit that pressed Save.
local function queueAccWrite(requestRebuild)
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or not AccTrimApi then
    return false, "msp_runtime_unavailable"
  end

  local runtime = ui.runtime
  local roll, pitch = ui.config.roll, ui.config.pitch
  local ok, err = SavePipeline.start({
    pageId = PAGE_ID,
    steps = {
      {
        label = "MSP_SET_ACC_TRIM",
        command = AccTrimApi.writeCommand,
        payload = AccTrimApi.buildWritePayload({ roll = roll, pitch = pitch })
      }
    },
    reboot = false,
    -- The board has answered the EEPROM write, so it stores what was sent: the session copy takes
    -- those values, and the page keeps showing them. Nothing is read back, so no reply can land
    -- on an edit made after the outcome notice was closed.
    onSaved = function()
      logf("debug", "trims stored roll=%s pitch=%s", tostring(roll), tostring(pitch))
      local accConfig = getAccConfig(getSession())
      if accConfig then
        accConfig.roll = roll
        accConfig.pitch = pitch
      end
      if ui.runtime == runtime then ui.dirty = false end
    end,
    onDone = function(result)
      ui.saving = false
      local saved = type(result) == "table" and result.saved == true
      logf(saved and "info" or "warn", "save %s saved=%s step=%s",
        tostring(type(result) == "table" and result.status), tostring(saved),
        tostring(type(result) == "table" and result.step))
      if ui.runtime ~= runtime then
        logf("trace", "save ended after the page was left")
        return
      end
      if type(runtime.requestRebuild) == "function" then runtime.requestRebuild() end
    end
  })
  if not ok then
    logf("warn", "save refused reason=%s", tostring(err))
    return false, err
  end

  logf("trace", "save started roll=%s pitch=%s", tostring(roll), tostring(pitch))
  ui.saving = true
  if type(requestRebuild) == "function" then requestRebuild() end
  return true, nil
end

local function buildSessionSignature()
  return "1" -- static page
end

local function getBaseTitle()
  return pageText(nil, "title", "Accelerometer")
end

local function ensureLoaded()
  if ui.loaded then return end
  loadFromSession()
  ui.loaded = true
  ui.dirty = false
  ui.runtime.lastSessionSignature = buildSessionSignature()
  ui.baseTitle = getBaseTitle()
  queueAccRead(false)
end

function M.wakeup(ctx)
  ensureDeps()
  ensureLoaded()
  if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
    ui.runtime.requestRebuild = ctx.requestRebuild
  end

  if ui.calibration then ui.calibration.wakeup() end

  local signature = buildSessionSignature()
  if signature ~= ui.runtime.lastSessionSignature then
    ui.runtime.lastSessionSignature = signature
    queueAccRead(false)
  end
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

function M.build(ctx)
  ensureDeps()
  ensureLoaded()

  ui.runtime.requestRebuild = ctx and ctx.requestRebuild or nil

  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n
  
  if ui.notice then
    LoadingOverlay.appendNotice(children, {
      x = x, y = y, w = w, h = h,
      title = ui.notice.title,
      message = ui.notice.message,
      press = function()
        ui.notice = nil
        if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
      end
    })
    return
  end

  if ui.loading then
    LoadingOverlay.append(children, {
      x = x, y = y, w = w, h = h,
      title = pageText(i18n, "loading_title", "Loading"),
      message = pageText(i18n, "loading_message", "Reading accelerometer trims"),
      progress = ui.progress / 100
    })
    return
  end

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
    LoadingOverlay.append(children, {
      x = x, y = y, w = w, h = h,
      title = title,
      message = message,
      bar = false
    })
    return
  end

  local displayTitle = ui.baseTitle or getBaseTitle()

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
        if ui.config.roll ~= val then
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
        if ui.config.pitch ~= val then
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
  return ui.runtime ~= nil and ui.runtime.readComplete == true and not ui.runtime.readPending
end

function M.onSave(ctx)
  if ui.calibrating then return false end
  if not M.canSave() then return false, "loaded_data_missing" end
  -- The header's Save stays reachable over the save notice. A second save beside the running one
  -- would send the same write again, with a second EEPROM write.
  if ui.saving then return false end
  local ok, err = queueAccWrite(ctx and ctx.requestRebuild)
  if not ok then
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({
        title = pageText(ctx and ctx.i18n, "save_error_title", "Error"),
        message = tostring(err or "MSP write failed")
      })
    end
    return false
  end
  -- Saved is reported by the save notice once the flight controller has answered the EEPROM
  -- write; until then the page stays dirty.
  return true
end

function M.onReload(ctx)
  if ui.calibrating then return false end
  -- Nothing is read under a running save: the read's reply would replace the edit being saved
  -- and clear the page's unsaved state before the save's outcome is known.
  if ui.saving then return true end
  local session = getSession()
  if session then
    loadFromSession()
    ui.dirty = false
    queueAccRead(false)
  end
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
    queueAccRead(true)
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
  if ui.calibrating or ui.saving or ui.loading or ui.runtime.readPending or not ConfirmDialog then return false end
  local i18n = ctx and ctx.i18n
  local runtime = ui.runtime
  local session = getSession()
  ConfirmDialog.show({
    title = pageText(i18n, "msg_calibrate", "Calibrate the accelerometer?"),
    message = pageText(i18n, "calibration_confirm",
      "Disarm and hold the model level and still before confirming. Keep it still until completion; saving is automatic."),
    onConfirm = function()
      if ui.runtime ~= runtime or ui.calibrating then return end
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
  -- A save still running carries on without the page (see queueAccWrite); the next visit starts
  -- unblocked, and the pipeline itself refuses a second save while the first one runs.
  ui.saving = false
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Common = nil
  MspRuntime = nil
  AccTrimApi = nil
  StatusApi = nil
  Calibration = nil
  LoadingOverlay = nil
  ConfirmDialog = nil
  SavePipeline = nil
  Log = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
