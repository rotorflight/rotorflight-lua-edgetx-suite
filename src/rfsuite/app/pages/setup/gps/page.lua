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
local ApiVersion = nil
local Log = nil
local Reader = nil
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

local ui = {
  dirty = false,
  config = {},
  featureEnabled = nil,
  runtime = {},
  loading = false,
  progress = 0
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if Log == nil then Log = (_G.rfsuite and _G.rfsuite.require or loadModule)("lib/log.lua") or false end
  if not t then t = Common and Common.pageT("setup_gps") or nil end

  if type(ui.runtime) ~= "table" then
    ui.runtime = {}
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

local RECORD = {
  key = "setup_gps",
  pageId = "setup_gps",
  record = "gps_config",
  -- A firmware built without GPS refuses the second read.
  reads = { { api = "feature_config" }, { api = "gps_config", refused = "unsupported" } },
  apply = function(ui, records)
    if records.gps_config == "unsupported" then return false, records.gps_config end
    ui.featureEnabled = ((records.feature_config.enabledFeatures >> FEATURE_BIT_GPS) & 1) == 1
    logf("debug", "read provider %s", tostring(records.gps_config.provider))
    return records.gps_config
  end,
}

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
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
  -- Once seen, the entry stays for the visit, also while another one is selected.
  if ui.config.provider == PROVIDER_CRSF then ui.crsfSeen = true end
  local session = getSession()
  if ui.crsfSeen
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

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading GPS configuration"), pageText(i18n, "title", "GPS"))
end

function M.build(ctx)
  if not Common or not Controls then return end
  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local displayTitle = pageText(nil, "title", "GPS")

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(displayTitle, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  cursorY = cursorY + 10

  if ui.runtime.nothingToSave then
    appendNotice(children, x + 10, cursorY, w - 20,
      pageText(i18n, "unsupported", "This flight controller firmware was built without GPS support."))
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
      if not canEdit() then return end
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
      if not canEdit() then return end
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
      if not canEdit() then return end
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
      if not canEdit() then return end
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
      if not canEdit() then return end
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
      if not canEdit() then return end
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
  if not Reader then return false end
  local ready, why = Reader.canSave(ui, RECORD)
  if why == "unsupported" then why = pageText(nil, "unsupported", "This flight controller firmware was built without GPS support.") end
  return ready, why
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  -- The receiver is opened and configured while the serial port is brought up, so a changed protocol or baud policy takes
  -- effect only with a restart.
  return Reader.saveRecord(ui, RECORD, nil, true)
end

function M.onReload()
  Reader.reload(ui, RECORD)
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
  ui.featureEnabled = nil
  ui.crsfSeen = nil
  Controls = nil
  Common = nil
  ApiVersion = nil
  Log = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
