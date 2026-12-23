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
local RescueProfileApi = nil
local SavePipeline = nil
local LoadingOverlay = nil
local Sensors = nil
local Profile = nil
local t = nil

-- Reuse option tables; translated help is refreshed on every build.
local modeOptions = {}
local altHoldOptions = {}
local flipUpOptions = {}

local specCollective = { scale=10, mult=1, min=0, max=1000, step=10, suffix="%", decimals=0 }
local specTime       = { scale=10, mult=1, min=0, max=250, suffix="s", decimals=1 }
local specGain       = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0 }
local specRate       = { scale=1, mult=1, min=5, max=1000, suffix="°/s", decimals=0 }
local specAccel      = { scale=1, mult=1, min=0, max=10000, suffix="°/s^2", decimals=0 }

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
  config = {},
  runtime = newRuntime(),
  loading = false,
  progress = 0,
  baseTitle = nil
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not RescueProfileApi then RescueProfileApi = loadModule("tasks/msp/api/rescue_profile.lua") end
  if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
  if not Sensors then Sensors = loadModule("lib/sensors.lua") end
  if not Profile then Profile = loadModule("lib/profile.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_advanced_rescue") or nil end
  
  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "pid" })
    end
    if type(ui.runtime) ~= "table" then
      ui.runtime = newRuntime()
      setmetatable(ui.runtime, { __index = ui.runtimeBase })
    end
  end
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

local function getRcConfig(session)
  if type(session) ~= "table" then return nil end
  if type(session.rescue_profile) ~= "table" then
    session.rescue_profile = session.rescueProfile or {}
  end
  session.rescueProfile = session.rescue_profile
  return session.rescue_profile
end

local function loadFromSession()
  local session = getSession()
  local rcConfig = getRcConfig(session)
  if not rcConfig then return end
  for k, v in pairs(rcConfig) do
    ui.config[k] = v
  end
  -- The mode as read, kept apart from the session record, which a save overwrites before the
  -- board has taken it; and the altitude-hold choice, kept while rescue is switched off and on.
  -- boardMode is deliberately NOT refreshed when a save fails: only onSaved clears
  -- ui.dirty, so no read reply loads over it and the Altitude hold row stays. Open and Reload
  -- run this from the session record and then read the board, whose reply sets its own mode.
  ui.boardMode = tonumber(ui.config.rescue_mode) or 0
  ui.altHold = ui.boardMode > 1
end

local function queueRcRead(isAutoReload)
  if ui.runtime.readPending then return false, "read_pending" end
  ui.runtime.readComplete = false
  if not RescueProfileApi or not MspRuntime or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end

  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then
    return false, "msp_queue_unavailable"
  end

  local readValid = type(getSession()) == "table"
  ui.runtime.readPending = true
  if not isAutoReload then
    ui.loading = true
    ui.progress = 0
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end

  queue:add({
    command = RescueProfileApi.command,
    simulatorResponse = RescueProfileApi.simulatorResponse,
    processReply = function(self, buf)
      local parsed = RescueProfileApi.parse(buf)
      if type(parsed) ~= "table" then return Common.failPageRead(ui) end
      if parsed then
        local session = getSession()
        if session then
          local rcConfig = getRcConfig(session)
          for k, v in pairs(parsed) do
            rcConfig[k] = v
          end
          -- A pending edit is not read over: M.canSave refuses until it is resolved.
          if not ui.dirty then
            loadFromSession()
            ui.runtime.readProfile = tonumber(ui.runtime.lastSessionSignature)
          end
          ui.runtime.readPending = false
          ui.loading = false
          ui.progress = 100
          ui.runtime.readComplete = readValid
          if type(ui.runtime.requestRebuild) == "function" then
            ui.runtime.requestRebuild()
          end
        end
      end
    end,
    errorHandler = function()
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

local function queueRcWrite()
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or not RescueProfileApi then
    return false, "msp_runtime_unavailable"
  end

  local session = getSession()
  local rcConfig = getRcConfig(session)
  
  -- Update config values in session
  for k, v in pairs(ui.config) do
    rcConfig[k] = v
  end

  return SavePipeline.start({
    pageId = "flight_tuning_advanced_rescue",
    profileCheck = { expected = ui.runtime.readProfile, read = Profile and Profile.getActivePidProfile },
    steps = {
      {
        label = "MSP_SET_RESCUE_PROFILE",
        command = RescueProfileApi.writeCommand,
        payload = RescueProfileApi.buildWritePayload(rcConfig)
      }
    },
    reboot = false,
    onSaved = function()
      ui.dirty = false
    end,
    onDone = function(result)
      if not ui.runtime then return end
      if result.saved then queueRcRead(true) end
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  })
end

local function getLiveProfile()
  return Profile and Profile.getActivePidProfile(1) or 1
end

local function getBaseTitle()
  return pageText(nil, "title", "Rescue")
end

local function buildSessionSignature()
  return tostring(getLiveProfile() or "1")
end

local function ensureLoaded()
  if ui.loaded then return end
  loadFromSession()
  ui.loaded = true
  ui.dirty = false
  ui.runtime.lastSessionSignature = buildSessionSignature()
  ui.baseTitle = getBaseTitle()
  queueRcRead(false)
end

local function formatValue(val, spec)
  val = tonumber(val) or 0
  local scale = spec.scale or 1
  local mult = spec.mult or 1
  local decimals = spec.decimals or 0
  
  local displayVal = (val * mult) / scale
  local fmt = "%." .. tostring(decimals) .. "f"
  return string.format(fmt, displayVal)
end

local function appendDualFieldRow(children, x, y, w, rowLabel, label1, key1, spec1, label2, key2, spec2)
  local rowH = (Controls and Controls.ROW_H) or 40
  local labelY = (Controls and Controls.labelY and Controls.labelY(y, rowH)) or (y + math.floor((rowH - 21) / 2))
  local cellTop = (Controls and Controls.controlY and Controls.controlY(y, rowH)) or (y + math.floor((rowH - 32) / 2))
  local mainW    = math.floor(w * 0.18)
  local labelW1  = math.floor(w * 0.14)
  local editW1   = math.floor(w * 0.24)
  local gap      = 8
  local labelGap = 4
  
  -- Left main label
  children[#children + 1] = {
    type  = "label",
    x = x, y = labelY,
    w = mainW,
    text  = rowLabel,
    color = Palette.text,
    font  = SMLSIZE
  }
  
  -- Column 1
  local xLabel1 = x + mainW
  local xEdit1  = xLabel1 + labelW1
  
  children[#children + 1] = {
    type  = "label",
    x = xLabel1, y = labelY,
    w = labelW1 - labelGap,
    text  = label1,
    color = Palette.text,
    font  = SMLSIZE,
    align = RIGHT
  }
  
  local spec = spec1
  local rawMin = spec.min or 0
  local rawMax = spec.max or 1000
  local stepSize = spec.step or 1
  children[#children + 1] = {
    type = "numberEdit",
    x = xEdit1,
    y = cellTop,
    w = editW1,
    min = math.floor(rawMin / stepSize),
    max = math.ceil(rawMax / stepSize),
    active = function() return true end,
    get = function()
      local rVal = ui.config[key1] or rawMin
      if rVal < rawMin then rVal = rawMin end
      if rVal > rawMax then rVal = rawMax end
      return math.floor(rVal / stepSize)
    end,
    set = function(val)
      local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
      if rVal < rawMin then rVal = rawMin end
      if rVal > rawMax then rVal = rawMax end
      ui.config[key1] = rVal
      ui.dirty = true
    end,
    display = function(val)
      local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
      return formatValue(rVal, spec) .. spec.suffix
    end
  }

  -- Column 2
  if label2 and key2 and spec2 then
    local labelW2 = math.floor(w * 0.14)
    local editW2  = math.floor(w * 0.24)
    local xLabel2 = xEdit1 + editW1 + gap
    local xEdit2  = xLabel2 + labelW2

    children[#children + 1] = {
      type  = "label",
      x = xLabel2, y = labelY,
      w = labelW2 - labelGap,
      text  = label2,
      color = Palette.text,
      font  = SMLSIZE,
      align = RIGHT
    }
    
    local specB = spec2
    local rawMinB = specB.min or 0
    local rawMaxB = specB.max or 1000
    local stepSizeB = specB.step or 1
    children[#children + 1] = {
      type = "numberEdit",
      x = xEdit2,
      y = cellTop,
      w = editW2,
      min = math.floor(rawMinB / stepSizeB),
      max = math.ceil(rawMaxB / stepSizeB),
      active = function() return true end,
      get = function()
        local rVal = ui.config[key2] or rawMinB
        if rVal < rawMinB then rVal = rawMinB end
        if rVal > rawMaxB then rVal = rawMaxB end
        return math.floor(rVal / stepSizeB)
      end,
      set = function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMinB / stepSizeB)) * stepSizeB)
        if rVal < rawMinB then rVal = rawMinB end
        if rVal > rawMaxB then rVal = rawMaxB end
        ui.config[key2] = rVal
        ui.dirty = true
      end,
      display = function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMinB / stepSizeB)) * stepSizeB)
        return formatValue(rVal, specB) .. specB.suffix
      end
    }
  end

  -- Draw separator line below the row
  children[#children + 1] = {
    type   = "rectangle",
    x = x, y = y + rowH,
    w = w, h = 1,
    color  = Palette.border, filled = true
  }

  return rowH + 1
end

function M.wakeup(ctx)
  ensureDeps()
  ensureLoaded()
  if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
    ui.runtime.requestRebuild = ctx.requestRebuild
  end

  -- A switch is not read over a pending edit; M.canSave refuses until Reload reads the new profile.
  -- The signature is taken over only with a read sent under it.
  local signature = buildSessionSignature()
  if signature ~= ui.runtime.lastSessionSignature and not ui.dirty and queueRcRead(false) then
    ui.runtime.lastSessionSignature = signature
  end
end

function M.getHeaderActions()
  return {
    save = true,
    reload = true,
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
  
  if ui.loading then
    LoadingOverlay.append(children, {
      x = x, y = y, w = w, h = h,
      title = pageText(i18n, "loading_title", "Loading"),
      message = pageText(i18n, "loading_message", "Reading Rescue Settings"),
      progress = ui.progress / 100
    })
    return
  end

  local title = ui.baseTitle or getBaseTitle()
  -- The profile the values on screen were read from; a pending edit keeps it after a switch.
  local profile = ui.runtime.readProfile or getLiveProfile()
  local displayTitle = string.format("%s #%d", title, profile)

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 38)
  end

  -- 1) Rescue Mode Enable (Switch)
  -- rescue_mode is OFF = 0, CLIMB = 1, ALT_HOLD = 2 (firmware flight/rescue.h). Rescue is on for
  -- any mode above 0, and the mode written is composed from both switches as the Configurator
  -- does, so an altitude-hold profile is never turned into a climbing one by the enable switch.
  local modeVal = (tonumber(ui.config.rescue_mode) or 0) > 0
  local modeLabel = pageText(i18n, "mode_enable", "Rescue mode enable")
  modeOptions.helpText = pageText(i18n, "help_p1", "Enables or disables rescue in this profile.")
  modeOptions.helpTitle = modeLabel
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, modeLabel, modeVal, function(nextBool)
    ui.config.rescue_mode = nextBool and (ui.altHold and 2 or 1) or 0
    ui.dirty = true
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end, modeOptions)

  -- Altitude hold is offered only to a profile that already uses it, as in the Configurator;
  -- its own settings are not on this page.
  if modeVal and (ui.boardMode or 0) > 1 then
    local altHoldLabel = pageText(i18n, "alt_hold", "Altitude hold")
    altHoldOptions.helpText = pageText(i18n, "help_alt_hold", "Keeps altitude hold enabled; switching it off makes rescue climb instead.")
    altHoldOptions.helpTitle = altHoldLabel
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, altHoldLabel, ui.altHold == true, function(nextBool)
      ui.altHold = nextBool == true
      ui.config.rescue_mode = ui.altHold and 2 or 1
      ui.dirty = true
    end, altHoldOptions)
  end

  if modeVal then
    -- 2) Flip to upright (Switch)
    local flipUpVal = (tonumber(ui.config.rescue_flip_mode) or 0) == 1
    local flipUpLabel = pageText(i18n, "flip_upright", "Flip to upright")
    flipUpOptions.helpText = pageText(i18n, "help_p2", "Flips upright if rescue is activated while inverted.")
    flipUpOptions.helpTitle = flipUpLabel
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, flipUpLabel, flipUpVal, function(nextBool)
      ui.config.rescue_flip_mode = nextBool and 1 or 0
      ui.dirty = true
    end, flipUpOptions)

    local collectiveLabel = pageText(i18n, "collective", "Collective")
    local timeLabel = pageText(i18n, "time", "Time")
    local flipLabel = pageText(i18n, "flip", "Flip")

    -- 3) Pull-up (Collective & Time)
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
      pageText(i18n, "pull_up", "Pull-up"), 
      collectiveLabel, "rescue_pull_up_collective", specCollective,
      timeLabel, "rescue_pull_up_time", specTime
    )

    -- 4) Climb (Collective & Time)
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
      pageText(i18n, "climb", "Climb"), 
      collectiveLabel, "rescue_climb_collective", specCollective,
      timeLabel, "rescue_climb_time", specTime
    )

    -- 5) Hover (Collective)
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
      pageText(i18n, "hover", "Hover"), 
      collectiveLabel, "rescue_hover_collective", specCollective,
      nil, nil, nil
    )

    -- 6) Flip (Fail time & Exit time)
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
      flipLabel,
      pageText(i18n, "fail_time", "Fail time"), "rescue_flip_time", specTime, 
      pageText(i18n, "exit_time", "Exit time"), "rescue_exit_time", specTime
    )

    -- 7) Gains (Level & Flip)
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
      pageText(i18n, "gains", "Gains"), 
      pageText(i18n, "level_gain", "Level"), "rescue_level_gain", specGain, 
      flipLabel, "rescue_flip_gain", specGain
    )

    -- 8) Dynamics (Rate & Accel)
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w, 
      pageText(i18n, "dynamics", "Dynamics"), 
      pageText(i18n, "rate", "Rate"), "rescue_max_setpoint_rate", specRate, 
      pageText(i18n, "accel", "Accel"), "rescue_max_setpoint_accel", specAccel
    )
  end
end

-- The write carries no profile index: the board stores the record in whichever profile is active
-- when it arrives. A profile switch after the read therefore refuses Save until the page has read
-- the active profile; the second value is the reason the host shows.
function M.canSave()
  if ui.runtime == nil or ui.runtime.readComplete ~= true or ui.runtime.readPending then return false end
  if ui.runtime.readProfile == nil then return false end
  if getLiveProfile() ~= ui.runtime.readProfile then return false, "profile_changed" end
  return true
end

function M.onSave(ctx)
  if not M.canSave() then return false, "loaded_data_missing" end
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if SavePipeline and SavePipeline.isActive() then return false end
  local ok, err = queueRcWrite()
  if not ok then
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({
        title = pageText(ctx and ctx.i18n, "save_error_title", "Error"),
        message = tostring(err or "MSP write failed")
      })
    end
    return false
  end
  return true
end

function M.onReload(ctx)
  local session = getSession()
  if session then
    loadFromSession()
    ui.dirty = false
    local signature = buildSessionSignature()
    if queueRcRead(false) then ui.runtime.lastSessionSignature = signature end
  end
  return true
end


function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Common = nil
  MspRuntime = nil
  RescueProfileApi = nil
  SavePipeline = nil
  LoadingOverlay = nil
  Sensors = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
