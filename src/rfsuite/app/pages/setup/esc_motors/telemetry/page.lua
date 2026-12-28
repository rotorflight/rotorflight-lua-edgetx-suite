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
local Reader = nil
local Common = nil
local MspRuntime = nil
local ConfirmDialog = nil
local ApiVersion = nil
local EscSensorTrialApi = nil
local Armed = nil
local t = nil
local buildSessionSignature
local FIELDS = { "protocol", "half_duplex", "pin_swap", "voltage_correction", "current_correction", "consumption_correction" }
local RECORD = {
  key = "setup_esc_motors_telemetry",
  pageId = "setup_esc_motors_telemetry",
  reads = { { api = "esc_sensor_config" } },
  show = function(ui, record)
    for _, key in ipairs(FIELDS) do ui.config[key] = record[key] or 0 end
    local trial = ui.runtime.trial
    trial.mustRead, trial.status, trial.state, trial.armedEpoch = false, nil, 0, nil
  end,
}

local function newRuntime()
  return { trial = { supported = nil, active = false, pending = false, cancelRequested = false, armedEpoch = nil, state = 0,
    status = nil, nextPollAt = 0, generation = 0, mustRead = false } }
end

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  config = {},
  runtime = newRuntime()
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if not EscSensorTrialApi then EscSensorTrialApi = loadModule("tasks/msp/api/esc_sensor_trial.lua") end
  -- The shared copy: lib/armed.lua counts arm/disarm changes per Lua state, and only the copy
  -- the tool asks on every pass sees them. A private copy would not, so where the tool's
  -- loader exists there is no fallback; a failed load is remembered as false (no retry per pass).
  if Armed == nil then
    if _G.rfsuite and _G.rfsuite.require then
      Armed = _G.rfsuite.require("lib/armed.lua") or false
    else
      Armed = loadModule("lib/armed.lua") or false
    end
  end
  if not t then t = Common and Common.pageT("setup_esc_motors") or nil end
  if type(ui.runtime) ~= "table" then ui.runtime = newRuntime() end
end

local function trialBusy()
  local trial = ui.runtime and ui.runtime.trial
  return trial and (trial.active or trial.pending) or false
end

-- What the page draws from a trial reply: a reply that changes none of it needs no rebuild.
local function drawnState()
  local trial = ui.runtime.trial
  return table.concat({ tostring(trial.status), tostring(trial.active), tostring(trialBusy()),
    tostring(trial.supported), tostring(trial.mustRead), tostring(ui.dirty),
    tostring(ui.config.half_duplex), tostring(ui.config.pin_swap) }, "|")
end

local function trialAvailable()
  local session = getSession()
  local api = session and session.apiVersion
  return session and session.isConnected == true and session.fblConnected == true
    and ApiVersion and ApiVersion.isAtLeast(api, { 12, 0, 10 })
end

local function queueTrial(action, quiet)
  local trial = ui.runtime.trial
  if trial.pending or not MspRuntime or not EscSensorTrialApi then return false end
  local state = MspRuntime.getState and MspRuntime.getState()
  local queue = state and state.queue
  if not queue or type(queue.add) ~= "function" then return false end
  local session = getSession()
  local signature = buildSessionSignature()
  local generation = trial.generation
  local runtime = ui.runtime
  local armedEpoch = trial.armedEpoch
  local message = {
    command = EscSensorTrialApi.command,
    payload = EscSensorTrialApi.buildPayload(action),
    isWrite = action ~= EscSensorTrialApi.ACTION_POLL,
    client = "setup_esc_wiring_trial",
    ofPage = true, -- for the page's flight controller only, although it names its client (tasks/msp/runtime.lua)
    processReply = function(_, buf)
      if ui.runtime ~= runtime or ui.runtime.trial ~= trial then return end
      local current = ui.runtime.trial
      if current.generation ~= generation or getSession() ~= session
        or buildSessionSignature() ~= signature then return end
      if armedEpoch ~= nil and Armed and Armed.changeCount and Armed.changeCount() ~= armedEpoch then return end
      local wasActive = current.active == true
      -- What the page draws from this reply. A poll that only says "still running" changes none
      -- of it, and a rebuild for it would put the focus back on the first control every 0.5 s.
      local before = drawnState()
      current.pending = false
      local result = EscSensorTrialApi.parse(buf)
      if not result then
        if quiet then current.supported = false else current.status = "invalid" end
        current.active = false
        current.mustRead = current.mustRead or wasActive or action ~= EscSensorTrialApi.ACTION_POLL
      elseif quiet and result.state ~= 1 then
        -- The opening poll only learns that the command is supported. A finished state is
        -- kept by the flight controller until the next START or Cancel, so it belongs to an
        -- earlier run (another visit, another tool) and is not this page's result.
        current.supported = true
      else
        current.supported = true
        current.state = result.state
        current.active = result.state == 1
        if result.state == 1 then
          current.status = "running"
          current.nextPollAt = (type(getTime) == "function" and getTime() or 0) + 50
        elseif result.state == 2 then
          ui.config.half_duplex = result.half_duplex
          ui.config.pin_swap = result.pin_swap
          ui.dirty = true
          current.status = "success"
          current.mustRead = false
        elseif result.state == 3 then
          current.status = "failed"
          current.mustRead = true
        elseif result.state == 4 then
          current.status = "rejected"
        elseif result.state == 0 then
          if action == EscSensorTrialApi.ACTION_CANCEL then
            ui.dirty = false
            RECORD.show(ui, ui.runtime.record)
            current.status, current.mustRead = "cancelled", true
          elseif wasActive then
            current.status = "interrupted"
            current.mustRead = true
          end
        else
          current.status = "invalid"
          current.mustRead = current.mustRead or wasActive or action ~= EscSensorTrialApi.ACTION_POLL
        end
      end
      if current.cancelRequested then
        current.cancelRequested = false
        current.active = false
        current.status = "cancelling"
        current.mustRead = true
        queueTrial(EscSensorTrialApi.ACTION_CANCEL, false)
      end
      local after = drawnState()
      if after ~= before and type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
    end,
    errorHandler = function()
      if ui.runtime ~= runtime or ui.runtime.trial ~= trial or getSession() ~= session
        or buildSessionSignature() ~= signature then return end
      local current = ui.runtime.trial
      if current.generation ~= generation then return end
      if armedEpoch ~= nil and Armed and Armed.changeCount and Armed.changeCount() ~= armedEpoch then return end
      current.pending = false
      current.active = false
      if current.cancelRequested then
        current.cancelRequested = false
        current.status = "cancelling"
        current.mustRead = true
        if not queueTrial(EscSensorTrialApi.ACTION_CANCEL, false) then
          current.status = "interrupted"
        end
      elseif action == EscSensorTrialApi.ACTION_POLL and quiet then
        current.supported = false
      else
        current.status = "interrupted"
        current.mustRead = true
      end
      if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
    end
  }
  if action ~= EscSensorTrialApi.ACTION_POLL then message.maxRetries = 0 end
  trial.message, trial.pending = message, true
  queue:add(message)
  return true
end

local function requestPageRebuild()
  if ui.runtime and type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
end

local function startTrial()
  local trial = ui.runtime.trial
  local known = type(Armed) == "table" and type(Armed.isArmed) == "function"
    and type(Armed.changeCount) == "function"
  local armed = known and Armed.isArmed()
  local uncertain = known and type(Armed.isUncertain) == "function" and Armed.isUncertain()
  if not known or not trialAvailable() or armed or uncertain then trial.status = "unsafe"; requestPageRebuild(); return end
  if ui.dirty or ui.runtime.readComplete ~= true or ui.config.protocol == 0 then
    trial.status = "save_first"; requestPageRebuild(); return
  end
  trial.armedEpoch = Armed and Armed.changeCount and Armed.changeCount() or nil
  trial.status = "starting"
  if not queueTrial(EscSensorTrialApi.ACTION_START, false) then
    trial.status = "interrupted"
    trial.mustRead = true
  end
  requestPageRebuild()
end

local function cancelTrial()
  local trial = ui.runtime.trial
  if not trialBusy() then return end
  trial.status = "cancelling"
  if trial.pending then
    trial.cancelRequested = true
  else
    trial.active = false
    if not queueTrial(EscSensorTrialApi.ACTION_CANCEL, false) then
      trial.status = "interrupted"
      trial.mustRead = true
    end
  end
  requestPageRebuild()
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

buildSessionSignature = function()
  local session = getSession()
  return session and session.signature or "1"
end

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  local signature = buildSessionSignature()
  if signature ~= ui.runtime.lastSessionSignature then
    -- Another board, or none: nothing the detection has said still holds.
    local trial, old = newRuntime().trial, ui.runtime.trial
    trial.generation, trial.mustRead = old.generation + 1, old.mustRead or trialBusy()
    ui.runtime.trial, ui.runtime.lastSessionSignature = trial, signature
  end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  if ui.runtime.readPending or Reader.isSaving(RECORD) then return end
  local trial = ui.runtime.trial
  local session = getSession()
  local armedChanged = trial.armedEpoch ~= nil and Armed and Armed.changeCount
    and Armed.changeCount() ~= trial.armedEpoch
  -- Stopped before the request was queued, or in its answer each time: nothing comes for it any more.
  local queue = trial.pending and MspRuntime.getState().queue
  local lost = queue and not queue:holds(trial.message)
  -- The question whether the flight controller can do it has started nothing: it is asked again below.
  if lost and trial.supported == nil then lost, trial.pending = nil, false end
  if trialBusy() and (lost or armedChanged or not session or session.isConnected ~= true or session.fblConnected ~= true) then
    trial.generation = trial.generation + 1
    trial.active = false
    trial.pending = false
    trial.status = "interrupted"
    trial.mustRead = true
    requestPageRebuild()
  elseif trial.active and not trial.pending then
    local now = type(getTime) == "function" and getTime() or 0
    if now >= (trial.nextPollAt or 0) then queueTrial(EscSensorTrialApi.ACTION_POLL, false) end
  elseif ui.runtime.readComplete == true and trial.supported == nil and not trial.pending
    and trialAvailable() then
    queueTrial(EscSensorTrialApi.ACTION_POLL, true)
  end
end

local function trialStatusText(i18n, status)
  if status == "starting" then return pageText(i18n, "detect_starting", "Starting wiring detection...") end
  if status == "running" then return pageText(i18n, "detect_running", "Testing ESC telemetry wiring...") end
  if status == "success" then return pageText(i18n, "detect_success", "Wiring detected. Save to store it.") end
  if status == "failed" then return pageText(i18n, "detect_failed", "No working wiring was detected.") end
  if status == "rejected" then return pageText(i18n, "detect_rejected", "Detection was rejected by the flight controller.") end
  if status == "cancelled" then return pageText(i18n, "detect_cancelled", "Detection cancelled. Reload before saving.") end
  if status == "cancelling" then return pageText(i18n, "detect_cancelling", "Cancelling wiring detection...") end
  if status == "interrupted" then return pageText(i18n, "detect_interrupted", "Detection interrupted. Reload before saving.") end
  if status == "invalid" then return pageText(i18n, "detect_invalid", "The flight controller returned an invalid result.") end
  if status == "unsafe" then return pageText(i18n, "detect_unsafe", "Detection needs a live connection and a disarmed model.") end
  if status == "save_first" then return pageText(i18n, "detect_save_first", "Save the selected telemetry protocol before detection.") end
  return nil
end

function M.getHeaderActions()
  local trial = ui.runtime and ui.runtime.trial
  return { save = not trialBusy() and not (trial and trial.mustRead), reload = not trialBusy(), help = true, menu = true }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  -- Asked before every build, and only looked up where it is shown.
  return Reader.view(ui, RECORD, requestRebuild, function() return pageText(i18n, "loading_telemetry", "Loading telemetry configuration...") end,
    function() return pageText(i18n, "title_telemetry", "Telemetry") end)
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local title = pageText(i18n, "title_telemetry", "Telemetry")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  -- Of the flight controller the values came from, not the one of this moment: the position in the list is what is written.
  local rawApiVersion = Reader.apiVersion(ui)

  local hasPinSwap = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 7})
  local hasCorrections = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 8})
  local hasXdfly = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 8})
  local hasFbus = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 9})
  local hasSrxl2 = ApiVersion.isAtLeast(rawApiVersion, {12, 0, 10})

  -- These numbers are the flight controller's own protocol enum and a board stores whatever
  -- it is sent, so an entry the board does not have is not an unused label: it is a different
  -- protocol's number. The head is fixed. XDFLY, FrSky F.BUS and SRXL2 were each added in
  -- front of RECORD, which has been the last entry since before any of them, so RECORD's own
  -- number moves with them and is taken from what was appended rather than written down.
  local protocolOptions = {
    { label = "NONE", value = 0 },
    { label = "BLHELI32", value = 1 },
    { label = "HOBBYWING V4", value = 2 },
    { label = "HOBBYWING V5", value = 3 },
    { label = "SCORPION", value = 4 },
    { label = "KONTRONIK", value = 5 },
    { label = "OMP", value = 6 },
    { label = "ZTW", value = 7 },
    { label = "APD", value = 8 },
    { label = "OPENYGE", value = 9 },
    { label = "FLYROTOR", value = 10 },
    { label = "GRAUPNER", value = 11 }
  }

  local function appendProtocol(label)
    local value = #protocolOptions
    protocolOptions[value + 1] = { label = label, value = value }
  end

  if hasXdfly then appendProtocol("XDFLY") end
  if hasFbus then appendProtocol("FrSky F.BUS") end
  if hasSrxl2 then appendProtocol("SRXL2") end
  appendProtocol("RECORD")
  -- API 12.10 as SRXL2. Behind RECORD rather than in front of it, so RECORD keeps its number; 16
  -- on the board, with the three entries above present, and an alias of BLHELI32 there.
  if hasSrxl2 then appendProtocol("GOOSKY") end

  local proto = ui.config.protocol
  local visit, token = ui.runtime, ui.runtime.readToken
  local function fieldsActive()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token) and not trialBusy() and not visit.trial.mustRead
  end
  local openHelp = ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end

  -- 1. Telemetry Protocol
  local label = pageText(i18n, "telemetry_protocol", "Telemetry Protocol")
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    label,
    protocolOptions,
    proto,
    function(newVal)
      if not fieldsActive() then return false end
      local val = tonumber(newVal) or 0
      if ui.config.protocol ~= val then
        ui.config.protocol = val
        ui.dirty = true
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    end,
    {
      active = fieldsActive,
      helpText = pageText(i18n, "help_p1_telemetry",
        "The protocol on the ESC's telemetry wire; NONE reads nothing. XDFLY needs API 12.08, FrSky F.BUS 12.09, SRXL2 and GOOSKY 12.10; a Goosky ESC reads the same on GOOSKY and BLHELI32."),
      helpTitle = label,
      onHelp = onRowHelp
    }
  )

  -- 2. Half Duplex
  label = pageText(i18n, "half_duplex", "Half Duplex")
  cursorY = cursorY + Controls.appendRadioSwitch(
    children, x, cursorY, w,
    label,
    function() return ui.config.half_duplex ~= 0 end,
    function(nextBool)
      if not fieldsActive() then return end
      ui.config.half_duplex = nextBool and 1 or 0
      ui.dirty = true
    end,
    function() return proto ~= 0 and fieldsActive() end,
    {
      helpText = pageText(i18n, "help_half_duplex",
        "Uses the Tx pin for both sending and receiving. Forward programming of a supported ESC needs it."),
      helpTitle = label,
      onHelp = onRowHelp
    }
  )

  -- 3. Pin Swap (if apiVersion >= 12.0.7)
  if hasPinSwap then
    label = pageText(i18n, "pin_swap", "Pin Swap")
    cursorY = cursorY + Controls.appendRadioSwitch(
      children, x, cursorY, w,
      label,
      function() return ui.config.pin_swap ~= 0 end,
      function(nextBool)
        if not fieldsActive() then return end
        ui.config.pin_swap = nextBool and 1 or 0
        ui.dirty = true
      end,
      function() return proto ~= 0 and fieldsActive() end,
      {
        helpText = pageText(i18n, "help_pin_swap",
          "Swaps the Rx and Tx pins of the port. Not supported on F4 flight controllers."),
        helpTitle = label,
        onHelp = onRowHelp
      }
    )
  end

  -- 4. Voltage Correction (if apiVersion >= 12.0.8)
  if hasCorrections then
    label = pageText(i18n, "voltage_correction", "Voltage Correction")
    cursorY = cursorY + Controls.appendNumberField(
      children, x, cursorY, w,
      label,
      {
        helpText = pageText(i18n, "help_voltage_correction",
          "Scales the voltage the ESC reports, -99 to 125 %. 0 leaves the reading as it is."),
        helpTitle = label,
        onHelp = onRowHelp,
        min = -99,
        max = 125,
        suffix = "%",
        active = function() return proto ~= 0 and fieldsActive() end,
        get = function() return ui.config.voltage_correction end,
        set = function(v)
          if not fieldsActive() then return end
          ui.config.voltage_correction = tonumber(v) or 0
          ui.dirty = true
        end
      }
    )

    -- 5. Current Correction
    label = pageText(i18n, "current_correction", "Current Correction")
    cursorY = cursorY + Controls.appendNumberField(
      children, x, cursorY, w,
      label,
      {
        helpText = pageText(i18n, "help_current_correction",
          "Scales the current the ESC reports, -99 to 125 %. 0 leaves the reading as it is."),
        helpTitle = label,
        onHelp = onRowHelp,
        min = -99,
        max = 125,
        suffix = "%",
        active = function() return proto ~= 0 and fieldsActive() end,
        get = function() return ui.config.current_correction end,
        set = function(v)
          if not fieldsActive() then return end
          ui.config.current_correction = tonumber(v) or 0
          ui.dirty = true
        end
      }
    )

    -- 6. Consumption Correction
    label = pageText(i18n, "consumption_correction", "Consumption Correction")
    cursorY = cursorY + Controls.appendNumberField(
      children, x, cursorY, w,
      label,
      {
        helpText = pageText(i18n, "help_consumption_correction",
          "Scales the consumed capacity the ESC reports, -99 to 125 %. 0 leaves the reading as it is."),
        helpTitle = label,
        onHelp = onRowHelp,
        min = -99,
        max = 125,
        suffix = "%",
        active = function() return proto ~= 0 and fieldsActive() end,
        get = function() return ui.config.consumption_correction end,
        set = function(v)
          if not fieldsActive() then return end
          ui.config.consumption_correction = tonumber(v) or 0
          ui.dirty = true
        end
      }
    )
  end


  if trialAvailable() and ui.runtime.trial.supported == true then
    local trial = ui.runtime.trial
    local statusText = trialStatusText(i18n, trial.status)
    if statusText then
      children[#children + 1] = { type = "label", x = x + 10, y = cursorY + 5,
        w = w - 20, text = statusText, color = Palette.accent, font = SMLSIZE }
      cursorY = cursorY + 30
    end
    children[#children + 1] = {
      type = "button", x = x + 10, y = cursorY + 2, w = math.floor((w - 30) / 2),
      text = pageText(i18n, "detect_wiring", "Detect wiring"),
      active = function() return not trialBusy() and not trial.mustRead end,
      press = startTrial
    }
    children[#children + 1] = {
      type = "button", x = x + 20 + math.floor((w - 30) / 2), y = cursorY + 2,
      w = math.floor((w - 30) / 2), text = pageText(i18n, "detect_cancel", "Cancel"),
      active = function() return trialBusy() end, press = cancelTrial
    }
    cursorY = cursorY + 38
  end

  if ui.dirty then
    children[#children + 1] = {
      type = "label",
      x = x + 16, y = cursorY + 10,
      text = pageText(i18n, "unsaved_changes", "Unsaved changes"),
      color = Palette.accent,
      font = SMLSIZE
    }
  end
end

function M.canSave()
  if not Reader or trialBusy() or ui.runtime.trial.mustRead then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local protocol = ui.config.protocol
  return Reader.saveRecord(ui, RECORD, nil, true, function(session) session.esc4WayDetectedProto = protocol end)
end

function M.onReload()
  if trialBusy() then return false end
  -- Ask again after the read: a capability poll that was lost does not hide the action for the rest of the visit.
  if Reader.reload(ui, RECORD) then ui.runtime.trial.supported = nil end
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/esc_motors/telemetry/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end


function M.onClose()
  if ui.runtime and ui.runtime.trial then
    ui.runtime.trial.generation = ui.runtime.trial.generation + 1
    ui.runtime.trial.active = false
    ui.runtime.trial.pending = false
  end
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Reader = nil
  Common = nil
  MspRuntime = nil
  ConfirmDialog = nil
  ApiVersion = nil
  EscSensorTrialApi = nil
  Armed = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true or trialBusy()
end

return M
