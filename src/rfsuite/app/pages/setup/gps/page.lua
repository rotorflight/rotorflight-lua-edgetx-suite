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
local GpsConfigApi = nil
local FeatureConfigApi = nil
local ApiVersion = nil
local LoadingOverlay = nil
local SavePipeline = nil
local Log = nil
local t = nil

local LOG_TAG = "rfsuite.gps"
local FEATURE_BIT_GPS = 7

-- Wire values of gpsConfig()->provider. They are the indices of the firmware's own CLI lookup
-- table for gps_provider, so a value read back from the board indexes straight into the list
-- built in getProviderOptions.
local PROVIDER_NMEA = 0
local PROVIDER_UBLOX = 1
local PROVIDER_FBUS = 3
local PROVIDER_CRSF = 4

-- CRSF is offered from this MSP API version, and whatever the version to an FC that stores it.
local CRSF_MIN_API = { 12, 0, 10 }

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
    provider = PROVIDER_NMEA,
    sbas_mode = 0,
    auto_config = 1,
    auto_baud = 1,
    set_home_point_once = 0,
    ublox_use_galileo = 0
  },
  featureEnabled = nil,
  readFailed = false,
  unsupported = false,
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
  if not GpsConfigApi then GpsConfigApi = loadModule("tasks/msp/api/gps_config.lua") end
  if not FeatureConfigApi then FeatureConfigApi = loadModule("tasks/msp/api/feature_config.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
  if Log == nil then Log = (_G.rfsuite and _G.rfsuite.require or loadModule)("lib/log.lua") or false end
  if not t then t = Common and Common.pageT("setup_gps") or nil end

  if type(ui.runtime) ~= "table" then
    ui.runtime = newRuntime()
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

local function logf(level, fmt, ...)
  if Log and type(Log.emitf) == "function" then Log.emitf(LOG_TAG, level, fmt, ...) end
end

-- FBUS and CRSF take the position from a sensor on a bus the FC already reads, so there is no
-- GPS serial port: neither the baud search nor the receiver configuration has anything to act on.
local function opensNoSerialPort(provider)
  return provider == PROVIDER_FBUS or provider == PROVIDER_CRSF
end

local function getGpsConfig(session)
  if type(session) ~= "table" then return nil end
  if type(session.setup_gps) ~= "table" then
    session.setup_gps = {}
  end
  return session.setup_gps
end

local function loadFromSession()
  local session = getSession()
  local gpsConfig = getGpsConfig(session)
  if not gpsConfig then return end
  ui.config.provider = tonumber(gpsConfig.provider) or PROVIDER_NMEA
  ui.config.sbas_mode = tonumber(gpsConfig.sbas_mode) or 0
  ui.config.auto_config = tonumber(gpsConfig.auto_config) or 1
  ui.config.auto_baud = tonumber(gpsConfig.auto_baud) or 1
  ui.config.set_home_point_once = tonumber(gpsConfig.set_home_point_once) or 0
  ui.config.ublox_use_galileo = tonumber(gpsConfig.ublox_use_galileo) or 0
end

local function syncToSession()
  local session = getSession()
  local gpsConfig = getGpsConfig(session)
  if not gpsConfig then return end
  gpsConfig.provider = ui.config.provider
  gpsConfig.sbas_mode = ui.config.sbas_mode
  gpsConfig.auto_config = ui.config.auto_config
  gpsConfig.auto_baud = ui.config.auto_baud
  gpsConfig.set_home_point_once = ui.config.set_home_point_once
  gpsConfig.ublox_use_galileo = ui.config.ublox_use_galileo
end

-- `unsupported` only for an error reply to GPS_CONFIG: that is how a firmware built without GPS
-- answers it. A read that timed out, was cleared or could not be parsed says nothing about the
-- firmware, and is shown as a failed read the pilot can retry with Reload.
local function finishRead(failed, unsupported)
  ui.runtime.readPending = false
  ui.loading = false
  ui.readFailed = failed == true
  ui.unsupported = failed == true and unsupported == true
  if not failed then
    ui.dirty = false
    ui.progress = 100
  end
  if type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.requestRebuild()
  end
end

local function queueGpsRead(isAutoReload)
  if ui.runtime.readPending then return false, "read_pending" end
  if not MspRuntime or not GpsConfigApi or not FeatureConfigApi or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end

  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then
    return false, "msp_queue_unavailable"
  end

  ui.runtime.readPending = true
  if not isAutoReload then
    ui.loading = true
    ui.progress = 0
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end

  -- Step 1: FEATURE_CONFIG. These settings are writable whatever the feature bit says, but the
  -- receiver is only driven when the feature is on, so a page that stays silent about it lets
  -- a pilot pick a protocol and then watch nothing happen. This read decides one notice line.
  queue:add({
    command = FeatureConfigApi.command,
    simulatorResponse = FeatureConfigApi.simulatorResponse,
    processReply = function(_, buf)
      local parsedFeat = FeatureConfigApi.parse(buf)
      if parsedFeat then
        local features = tonumber(parsedFeat.enabledFeatures) or 0
        ui.featureEnabled = ((features >> FEATURE_BIT_GPS) & 1) == 1
      else
        ui.featureEnabled = nil
      end

      -- Step 2: GPS_CONFIG. A firmware built without GPS support answers this with an error
      -- reply, which the queue gives up as "refused": the page has nothing to show and nothing
      -- to write, so it says so instead of drawing defaults that would be saved as real values.
      queue:add({
        command = GpsConfigApi.command,
        simulatorResponse = GpsConfigApi.simulatorResponse,
        processReply = function(_, gpsBuf)
          local parsed = GpsConfigApi.parse(gpsBuf)
          if not parsed then
            finishRead(true)
            return
          end

          ui.config.provider = tonumber(parsed.provider) or PROVIDER_NMEA
          ui.config.sbas_mode = tonumber(parsed.sbas_mode) or 0
          ui.config.auto_config = tonumber(parsed.auto_config) or 0
          ui.config.auto_baud = tonumber(parsed.auto_baud) or 0
          ui.config.set_home_point_once = tonumber(parsed.set_home_point_once) or 0
          ui.config.ublox_use_galileo = tonumber(parsed.ublox_use_galileo) or 0

          logf("debug", "read provider %s", tostring(ui.config.provider))
          syncToSession()
          finishRead(false)
        end,
        errorHandler = function(_, reason)
          finishRead(true, reason == "refused")
        end
      })
    end,
    errorHandler = function()
      finishRead(true)
    end
  })

  return true, nil
end

local function queueGpsWrite()
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or not GpsConfigApi then
    return false, "msp_runtime_unavailable"
  end

  return SavePipeline.start({
    pageId = "setup_gps",
    steps = {
      {
        label = "MSP_SET_GPS_CONFIG",
        command = GpsConfigApi.writeCommand,
        payload = GpsConfigApi.buildWritePayload({
          provider = ui.config.provider,
          sbas_mode = ui.config.sbas_mode,
          auto_config = ui.config.auto_config,
          auto_baud = ui.config.auto_baud,
          set_home_point_once = ui.config.set_home_point_once,
          ublox_use_galileo = ui.config.ublox_use_galileo
        })
      }
    },
    -- The receiver is opened and configured while the serial port is brought up, so a changed
    -- protocol or baud policy does not take effect until the board restarts.
    reboot = true,
    invalidateSessionKeys = { "setup_gps" },
    onSaved = function()
      ui.dirty = false
    end,
    onDone = function(result)
      if result.status ~= "done" then
        ui.dirty = true
      end
      if ui.runtime and type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  })
end

local function buildSessionSignature()
  return "1" -- static, global page
end

local function getBaseTitle()
  return pageText(nil, "title", "GPS")
end

local function ensureLoaded()
  if ui.loaded then return end
  -- A save whose overlay was dismissed finished without a screen. Its outcome was held back
  -- rather than raised over whatever page the user went to; claim it now that this one is open.
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if SavePipeline and type(SavePipeline.takeResult) == "function" then
    SavePipeline.takeResult("setup_gps")
  end
  loadFromSession()
  ui.loaded = true
  ui.dirty = false
  ui.readFailed = false
  ui.unsupported = false
  ui.featureEnabled = nil
  ui.runtime.lastSessionSignature = buildSessionSignature()
  ui.baseTitle = getBaseTitle()
  queueGpsRead(false)
end

function M.wakeup(ctx)
  ensureDeps()
  ensureLoaded()
  if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
    ui.runtime.requestRebuild = ctx.requestRebuild
  end

  local signature = buildSessionSignature()
  if signature ~= ui.runtime.lastSessionSignature then
    ui.runtime.lastSessionSignature = signature
    queueGpsRead(false)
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

local function getProviderOptions()
  local options = {
    { value = 0, label = "NMEA" },
    { value = 1, label = "UBLOX" },
    { value = 2, label = "MSP" },
    { value = 3, label = "FBUS" }
  }
  -- What was read counts too, so the entry stays while another one is selected.
  local session = getSession()
  local stored = getGpsConfig(session)
  if ui.config.provider == PROVIDER_CRSF or (stored and stored.provider == PROVIDER_CRSF)
    or (ApiVersion and ApiVersion.isAtLeast(session and session.apiVersion, CRSF_MIN_API)) then
    options[#options + 1] = { value = PROVIDER_CRSF, label = "CRSF" }
  end
  return options
end

local function getSbasOptions(i18n)
  return {
    { value = 0, label = pageText(i18n, "sbas_auto", "Auto-detect") },
    { value = 1, label = pageText(i18n, "sbas_egnos", "European EGNOS") },
    { value = 2, label = pageText(i18n, "sbas_waas", "North American WAAS") },
    { value = 3, label = pageText(i18n, "sbas_msas", "Japanese MSAS") },
    { value = 4, label = pageText(i18n, "sbas_gagan", "Indian GAGAN") },
    { value = 5, label = pageText(i18n, "sbas_none", "None") }
  }
end

local function markDirty()
  ui.dirty = true
end

local function requestRebuild()
  if type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.requestRebuild()
  end
end

local function appendNotice(children, x, y, w, text)
  children[#children + 1] = {
    type = "label",
    x = x,
    y = y,
    w = w,
    text = text,
    color = Palette.text,
    font = SMLSIZE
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
      message = pageText(i18n, "loading_message", "Reading GPS configuration"),
      progress = ui.progress / 100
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

  if ui.unsupported then
    appendNotice(children, x + 10, cursorY, w - 20,
      pageText(i18n, "unsupported", "This flight controller firmware was built without GPS support."))
    return
  end

  if ui.readFailed then
    Common.appendReadFailedNotice(children, x, cursorY, w)
    return
  end

  if ui.featureEnabled == false then
    appendNotice(children, x + 10, cursorY, w - 20,
      pageText(i18n, "feature_off", "The GPS feature is off. Turn it on under Configuration."))
    cursorY = cursorY + (Controls.LABEL_H or 20) + 10
  end

  local openHelp = ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end

  -- 1) Protocol
  local label = pageText(i18n, "protocol", "Protocol")
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    label,
    getProviderOptions(),
    ui.config.provider,
    function(newVal)
      if ui.config.provider ~= newVal then
        ui.config.provider = newVal
        logf("trace", "provider set to %s", tostring(newVal))
        if opensNoSerialPort(newVal) then
          ui.config.auto_baud = 0
          ui.config.auto_config = 0
        end
        markDirty()
        requestRebuild()
      end
    end,
    {
      helpText = pageText(i18n, "help_protocol",
        "NMEA and UBLOX read a receiver on a GPS port, MSP takes data sent over MSP, FBUS uses a sensor on an FBus Out or S.PORT Master port, CRSF one on a CRSF Sensors port."),
      helpTitle = label,
      onHelp = onRowHelp
    }
  )

  if not opensNoSerialPort(ui.config.provider) then
    -- 2) Auto-baud
    label = pageText(i18n, "auto_baud", "Auto-baud")
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
      label,
      function() return (ui.config.auto_baud or 0) ~= 0 end,
      function(newVal)
        local nextVal = newVal and 1 or 0
        if ui.config.auto_baud ~= nextVal then
          ui.config.auto_baud = nextVal
          markDirty()
        end
      end,
      nil,
      {
        helpText = pageText(i18n, "help_auto_baud",
          "Tries the other baud rates while the receiver does not answer, so a wrong baud rate under Ports still connects."),
        helpTitle = label,
        onHelp = onRowHelp
      }
    )

    -- 3) Auto-config
    label = pageText(i18n, "auto_config", "Auto-config")
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
      label,
      function() return (ui.config.auto_config or 0) ~= 0 end,
      function(newVal)
        local nextVal = newVal and 1 or 0
        if ui.config.auto_config ~= nextVal then
          ui.config.auto_config = nextVal
          markDirty()
          requestRebuild()
        end
      end,
      nil,
      {
        helpText = pageText(i18n, "help_auto_config",
          "Lets the flight controller set up a u-blox receiver at power-up. Leave it on."),
        helpTitle = label,
        onHelp = onRowHelp
      }
    )
  end

  -- The two fields below are only ever sent to the receiver by the auto-configuration
  -- sequence, and only the u-blox driver runs one.
  if ui.config.provider == PROVIDER_UBLOX and (ui.config.auto_config or 0) ~= 0 then
    -- 4) SBAS mode
    label = pageText(i18n, "sbas_mode", "SBAS mode")
    cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
      label,
      getSbasOptions(i18n),
      ui.config.sbas_mode,
      function(newVal)
        if ui.config.sbas_mode ~= newVal then
          ui.config.sbas_mode = newVal
          markDirty()
        end
      end,
      {
        helpText = pageText(i18n, "help_sbas_mode",
          "The correction satellites the u-blox receiver uses: Auto-detect, or the system of your region."),
        helpTitle = label,
        onHelp = onRowHelp
      }
    )

    -- 5) Galileo
    label = pageText(i18n, "use_galileo", "Use Galileo")
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
      label,
      function() return (ui.config.ublox_use_galileo or 0) ~= 0 end,
      function(newVal)
        local nextVal = newVal and 1 or 0
        if ui.config.ublox_use_galileo ~= nextVal then
          ui.config.ublox_use_galileo = nextVal
          markDirty()
        end
      end,
      nil,
      {
        helpText = pageText(i18n, "help_use_galileo",
          "Uses the European Galileo satellites in place of the Japanese QZSS."),
        helpTitle = label,
        onHelp = onRowHelp
      }
    )
  end

  -- 6) Set home point once
  label = pageText(i18n, "set_home_point_once", "Set home point once")
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    label,
    function() return (ui.config.set_home_point_once or 0) ~= 0 end,
    function(newVal)
      local nextVal = newVal and 1 or 0
      if ui.config.set_home_point_once ~= nextVal then
        ui.config.set_home_point_once = nextVal
        markDirty()
      end
    end,
    nil,
    {
      helpText = pageText(i18n, "help_set_home_point_once",
        "On, only the first arming after power-up sets the home point; off, every arming sets it."),
      helpTitle = label,
      onHelp = onRowHelp
    }
  )
end

-- Save waits for the visit's read: until it has answered, the fields hold the page's starting
-- values, not the board's. A read that failed is refused in onSave, with the reason.
function M.canSave()
  return not (ui.runtime and ui.runtime.readPending)
end

function M.onSave(ctx)
  if ui.readFailed then
    if ctx and type(ctx.reportSave) == "function" then
      local message = "@i18n(app.read_failed)@"
      if ui.unsupported then
        message = pageText(ctx and ctx.i18n, "unsupported",
          "This flight controller firmware was built without GPS support.")
      end
      ctx.reportSave({
        title = pageText(ctx and ctx.i18n, "save_error_title", "Error"),
        message = message
      })
    end
    return false
  end

  local ok, err = queueGpsWrite()
  if not ok then
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({
        title = pageText(ctx and ctx.i18n, "save_error_title", "Error"),
        message = tostring(err or "MSP write failed")
      })
    end
    return false
  end

  -- Nothing has reached EEPROM yet: the first step has only been queued. The outcome is
  -- reported once, from whichever step of the pipeline ends the chain.
  return true
end

function M.onReload()
  loadFromSession()
  ui.dirty = false
  queueGpsRead(false)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/gps/help.lua")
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
  ui.readFailed = false
  ui.unsupported = false
  ui.featureEnabled = nil
  Controls = nil
  Common = nil
  MspRuntime = nil
  GpsConfigApi = nil
  FeatureConfigApi = nil
  ApiVersion = nil
  LoadingOverlay = nil
  SavePipeline = nil
  Log = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
