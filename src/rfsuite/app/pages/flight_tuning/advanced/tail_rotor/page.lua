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
local PidProfileApi = nil
local GovernorProfileApi = nil
local GovernorConfigApi = nil
local SavePipeline = nil
local Governor = nil
local LoadingOverlay = nil
local Sensors = nil
local Profile = nil
local ApiVersion = nil
local t = nil

local function newRuntime()
  return {
    readPending = false,
    requestRebuild = nil,
    lastSessionSignature = nil,
    governorReadComplete = false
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
  if not PidProfileApi then PidProfileApi = loadModule("tasks/msp/api/pid_profile.lua") end
  if not GovernorProfileApi then GovernorProfileApi = loadModule("tasks/msp/api/governor_profile.lua") end
  if not GovernorConfigApi then GovernorConfigApi = loadModule("tasks/msp/api/governor_config.lua") end
  if not Governor then Governor = loadModule("lib/governor.lua") end
  if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
  if not Sensors then Sensors = loadModule("lib/sensors.lua") end
  if not Profile then Profile = loadModule("lib/profile.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_advanced_tail_rotor") or nil end
  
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

local function loadFromSession()
  local session = getSession()
  if not session then return end
  local pidConfig = session.pid_profile or {}
  local govConfig = session.governor_profile or {}
  for k, v in pairs(pidConfig) do
    ui.config[k] = v
  end
  for k, v in pairs(govConfig) do
    ui.config[k] = v
  end
end

local function isAtLeastVersion(req)
  local session = getSession()
  local rawApiVersion = session and session.apiVersion
  if not rawApiVersion or rawApiVersion == "" or tostring(rawApiVersion) == "0" then
    return true -- default true for offline/simulator
  end
  return ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(rawApiVersion, req)
end

local function queueRcRead(isAutoReload)
  if ui.runtime.readPending then return false, "read_pending" end
  ui.runtime.readComplete = false
  if not PidProfileApi or not GovernorConfigApi or not MspRuntime or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end

  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then
    return false, "msp_queue_unavailable"
  end

  local readValid = type(getSession()) == "table"
  ui.runtime.readPending = true
  ui.runtime.governorReadComplete = false
  if not isAutoReload then
    ui.loading = true
    ui.progress = 0
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end

  local session = getSession()

  -- Step 1: Read Governor Config
  queue:add({
    command = GovernorConfigApi.command,
    simulatorResponse = GovernorConfigApi.simulatorResponse,
    processReply = function(self, buf)
      local parsedGovConfig = GovernorConfigApi.parse(buf)
      if type(parsedGovConfig) ~= "table" then return Common.failPageRead(ui) end
      if parsedGovConfig and session then
        session.governor_config = parsedGovConfig
        session.governorMode = parsedGovConfig.gov_mode
      end
      
      -- Step 2: Read Pid Profile
      queue:add({
        command = PidProfileApi.command,
        simulatorResponse = PidProfileApi.simulatorResponse,
        processReply = function(self, buf)
          local parsedPid = PidProfileApi.parse(buf)
          if type(parsedPid) ~= "table" then return Common.failPageRead(ui) end
          if parsedPid and session then
            session.pid_profile = parsedPid
          end
          
          -- Step 3: Read Governor Profile if api version >= 12.0.9
          if isAtLeastVersion({12, 0, 9}) and GovernorProfileApi then
            queue:add({
              command = GovernorProfileApi.command,
              simulatorResponse = GovernorProfileApi.simulatorResponse,
              processReply = function(self, buf)
                local parsedGov = GovernorProfileApi.parse(buf)
                if type(parsedGov) == "table" and session then
                  session.governor_profile = parsedGov
                  ui.runtime.governorReadComplete = true
                else
                  ui.runtime.governorReadComplete = false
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
              end,
              errorHandler = function()
                ui.runtime.governorReadComplete = false
                -- A pending edit is not read over: M.canSave refuses until it is resolved.
                if not ui.dirty then
                  loadFromSession()
                  ui.runtime.readProfile = tonumber(ui.runtime.lastSessionSignature)
                end
                ui.runtime.readPending = false
                ui.loading = false
                ui.progress = 100
                -- Deliberately allow partial save: PID fields are valid even if governor profile read failed
                ui.runtime.readComplete = readValid
                if type(ui.runtime.requestRebuild) == "function" then
                  ui.runtime.requestRebuild()
                end
              end
            })
          else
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

-- Reached through the global lib/log.lua publishes, so the save pays for no second copy of the
-- logger. Absent logger, absent lines.
local function logf(level, fmt, ...)
  local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then
    pcall(Log.emitf, "rfsuite.tail_rotor", level, fmt, ...)
  end
end

-- The board stores each write in whichever PID profile is active when that write arrives, and the
-- writes of one Save reach it one after another. So the flight controller is asked for its active
-- PID profile right before each write (the shared save's step check), and the save stops at the
-- first write the answer does not fit. With a PID profile sensor the write must land on the
-- profile the values were read from (Save is refused while the sensor names another). Without one
-- the radio cannot tell which profile was read, so the board's answer before the first write is
-- taken as that profile and every later write must find it unchanged. The save outlives the page,
-- whose close drops the module upvalues, so the modules come in as arguments.
local function buildProfileCheck(Status, P, readProfile)
  local live = P and type(P.getLive) == "function" and P.getLive("pid") or nil
  local expected = live and readProfile or nil
  logf("trace", "save checks the PID profile before each write, expected %s",
    tostring(expected or "the board's first answer"))
  -- In the simulator the status read is answered as a board on the profile the page was read from;
  -- the codec's own reply names another profile, which a simulated PID profile sensor would refuse.
  local simulated = {}
  for i, byte in ipairs(Status.simulatorResponse or {}) do simulated[i] = byte end
  if #simulated >= 24 then simulated[24] = math.max(0, (tonumber(readProfile) or 1) - 1) end
  return {
    command = Status.command,
    simulatorResponse = simulated,
    holds = function(buf)
      -- current_pid_profile_index is byte 24 of the status reply; a shorter one cannot tell
      local status = type(buf) == "table" and #buf >= 24 and Status.parse(buf) or nil
      local index = status and tonumber(status.current_pid_profile_index)
      if not index then
        logf("warn", "status reply before a write unreadable; save stopped")
        return nil
      end
      local board = index + 1
      if expected == nil then expected = board end
      local radio = P and type(P.getLive) == "function" and P.getLive("pid") or nil
      if board == expected and (radio == nil or radio == expected) then
        logf("trace", "PID profile still %s before a write", tostring(board))
        return true
      end
      logf("warn", "PID profile moved before a write: board %s, radio %s, expected %s; save stopped",
        tostring(board), tostring(radio), tostring(expected))
      return false
    end
  }
end

local function queueRcWrite()
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  -- Loaded for the save only, so an open page holds it no longer than its save runs.
  local StatusApi = loadModule("tasks/msp/api/status.lua")
  if not SavePipeline or not PidProfileApi or not StatusApi then
    return false, "msp_runtime_unavailable"
  end

  local session = getSession()
  if not session then return false, "no_session" end
  
  session.pid_profile = session.pid_profile or {}
  session.governor_profile = session.governor_profile or {}

  local pidKeys = {
    "yaw_cw_stop_gain", "yaw_ccw_stop_gain", "yaw_precomp_cutoff",
    "yaw_cyclic_ff_gain", "yaw_collective_ff_gain",
    "yaw_inertia_precomp_gain", "yaw_inertia_precomp_cutoff",
    "yaw_collective_dynamic_gain", "yaw_collective_dynamic_decay"
  }
  for _, k in ipairs(pidKeys) do
    if ui.config[k] ~= nil then
      session.pid_profile[k] = ui.config[k]
    end
  end

  local govKeys = {
    "governor_tta_gain", "governor_tta_limit"
  }
  for _, k in ipairs(govKeys) do
    if ui.config[k] ~= nil then
      session.governor_profile[k] = ui.config[k]
    end
  end

  local steps = {
    {
      label = "MSP_SET_PID_PROFILE",
      command = PidProfileApi.writeCommand,
      payload = PidProfileApi.buildWritePayload(session.pid_profile)
    }
  }
  if isAtLeastVersion({12, 0, 9}) and GovernorProfileApi and ui.runtime.governorReadComplete then
    local govPayload = GovernorProfileApi.buildWritePayload(session.governor_profile)
    if govPayload then
      steps[#steps + 1] = {
        label = "MSP_SET_GOVERNOR_PROFILE",
        command = GovernorProfileApi.writeCommand,
        payload = govPayload
      }
    end
  end
  local check = buildProfileCheck(StatusApi, Profile, ui.runtime.readProfile)
  -- The check is answered before a write is queued; this one is asked again at every send of it.
  local expected, getLive = ui.runtime.readProfile, Profile and Profile.getLive
  local profile = type(getLive) == "function" and { expected = expected, read = function() return getLive("pid") or expected end } or nil
  for _, step in ipairs(steps) do
    step.check = check
    step.profileCheck = profile
  end

  return SavePipeline.start({
    pageId = "flight_tuning_advanced_tail_rotor",
    steps = steps,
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
  return pageText(nil, "title", "Tail Rotor")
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
  local activeA = spec.active == nil or spec.active
  if type(activeA) == "function" then activeA = activeA() end
  
  children[#children + 1] = {
    type = "numberEdit",
    x = xEdit1,
    y = cellTop,
    w = editW1,
    min = math.floor(rawMin / stepSize),
    max = math.ceil(rawMax / stepSize),
    active = function() return activeA end,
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
    
    local activeB = spec2.active == nil or spec2.active
    if type(activeB) == "function" then activeB = activeB() end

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
      active = function() return activeB end,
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

  -- The GOVERNOR feature bit is read after the governor configuration and may land after this
  -- page was built; a change of it shows or hides Tail Torque Assist, so it is a rebuild, not a re-read.
  local session = getSession()
  local feature = session and session.governorFeature
  if feature ~= ui.runtime.builtFeature and type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.builtFeature = feature
    ui.runtime.requestRebuild()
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
      message = pageText(i18n, "loading_message", "Reading Tail Rotor Settings"),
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

  -- Specs
  local specGain    = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0 }
  local specCutoff  = { scale=1, mult=1, min=0, max=250, suffix="Hz", decimals=0 }
  local specCutoff1 = { scale=10, mult=1, min=0, max=250, suffix="Hz", decimals=1 }
  local specLimit   = { scale=1, mult=1, min=0, max=100, suffix="%", decimals=0 }

  local session = getSession()
  ui.runtime.builtFeature = session and session.governorFeature
  local govMode = tonumber(Governor.getEffectiveMode(session)) or 0
  local isTtaActive = (govMode >= 1) and (ui.runtime and ui.runtime.governorReadComplete == true)

  -- 1) Yaw stop gain (CW & CCW)
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "yaw_stop_gain", "Yaw stop gain"),
    pageText(i18n, "cw", "CW"), "yaw_cw_stop_gain", specGain,
    pageText(i18n, "ccw", "CCW"), "yaw_ccw_stop_gain", specGain
  )

  -- 2) Precomp Cutoff
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "precomp_cutoff", "Precomp Cutoff"),
    pageText(i18n, "cutoff", "Cutoff"), "yaw_precomp_cutoff", specCutoff,
    nil, nil, nil
  )

  -- 3) Cyclic FF gain
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "cyclic_ff_gain", "Cyclic FF gain"),
    pageText(i18n, "gain", "Gain"), "yaw_cyclic_ff_gain", specGain,
    nil, nil, nil
  )

  -- 4) Collective FF gain
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "collective_ff_gain", "Collective FF gain"),
    pageText(i18n, "gain", "Gain"), "yaw_collective_ff_gain", specGain,
    nil, nil, nil
  )

  -- 5) Inertia Precomp (12.0.8+) OR Collective Impulse FF (<=12.0.7)
  if isAtLeastVersion({12, 0, 8}) then
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
      pageText(i18n, "inertia_precomp", "Inertia Precomp"),
      pageText(i18n, "gain", "Gain"), "yaw_inertia_precomp_gain", specGain,
      pageText(i18n, "cutoff", "Cutoff"), "yaw_inertia_precomp_cutoff", specCutoff1
    )
  else
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
      pageText(i18n, "collective_impulse_ff", "Collective Impulse FF"),
      pageText(i18n, "gain", "Gain"), "yaw_collective_dynamic_gain", specGain,
      pageText(i18n, "decay", "Decay"), "yaw_collective_dynamic_decay", specGain
    )
  end

  -- 6) Tail Torque Assist (12.0.9+)
  if isAtLeastVersion({12, 0, 9}) and govMode >= 1 then
    local specTtaGain = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0, active = isTtaActive }
    local specTtaLimit = { scale=1, mult=1, min=0, max=100, suffix="%", decimals=0, active = isTtaActive }

    -- Hint when TTA is inactive due to failed governor read
    if govMode >= 1 and not isTtaActive then
      children[#children + 1] = {
        type = "label",
        x = x,
        y = cursorY,
        w = w,
        text = pageText(i18n, "tta_unavailable", "Tail Torque Assist unavailable — governor profile could not be read. PID settings can still be saved."),
        color = Palette.warning,
        font = SMLSIZE
      }
      cursorY = cursorY + 20
    end

    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
      pageText(i18n, "tail_torque_assist", "Tail Torque Assist"),
      pageText(i18n, "tta_gain", "Gain"), "governor_tta_gain", specTtaGain,
      pageText(i18n, "tta_limit", "Limit"), "governor_tta_limit", specTtaLimit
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
    if ui.runtime then
      ui.runtime.governorReadComplete = false
    end
    local signature = buildSessionSignature()
    if queueRcRead(false) then ui.runtime.lastSessionSignature = signature end
  end
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/flight_tuning/advanced/tail_rotor/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end


function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  if ui.runtime then
    ui.runtime.governorReadComplete = false
  end
  Controls = nil
  Common = nil
  MspRuntime = nil
  PidProfileApi = nil
  GovernorProfileApi = nil
  Governor = nil
  GovernorConfigApi = nil
  SavePipeline = nil
  LoadingOverlay = nil
  Sensors = nil
  ApiVersion = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
