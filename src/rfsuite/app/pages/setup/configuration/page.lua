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
local Reader = nil
local t = nil
local RECORD = {
  key = "setup_configuration",
  pageId = "setup_configuration",
  reads = { { api = "status" }, { api = "name" }, { api = "advanced_config" }, { api = "feature_config" } },
  apply = function(_, records)
    local delta = tonumber(records.status.task_delta_time_gyro) or 0
    return {
      name = records.name.name or "",
      pid_process_denom = records.advanced_config.pid_process_denom,
      gyro_sync_denom_compat = records.advanced_config.gyro_sync_denom_compat,
      enabledFeatures = records.feature_config.enabledFeatures,
      task_delta_time_gyro = delta > 0 and delta or 250
    }
  end,
  show = function(ui, record)
    ui.config = {}
    for key, value in pairs(record) do ui.config[key] = value end
    ui.runtime.choicesBuilt, ui.runtime.gyroSampleRateHz = false, nil
  end,
}

local FEATURE_BIT_GPS = 7
local FEATURE_BIT_LED_STRIP = 16
local FEATURE_BIT_CMS = 19

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_configuration") or nil end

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

local function getBaseTitle()
  return pageText(nil, "title", "Configuration")
end

local function bitIsSet(value, bit)
  local mask = 1 << bit
  return (value & mask) ~= 0
end

local function setBit(value, bit, enabled)
  local mask = 1 << bit
  if enabled then
    return value | mask
  end
  return value & (~mask)
end

local function getBoolGetter(bit)
  return function()
    return bitIsSet(ui.config.enabledFeatures or 0, bit)
  end
end

local function getBoolSetter(bit, canEdit)
  return function(nextBool)
    if not canEdit() then return end
    local oldVal = ui.config.enabledFeatures or 0
    local newVal = setBit(oldVal, bit, nextBool == true)
    if oldVal ~= newVal then
      ui.config.enabledFeatures = newVal
      ui.dirty = true
    end
  end
end

local function getPidLoopChoices(currentValue)
  local gyroDelta = ui.config.task_delta_time_gyro
  local nominalGyroHz = ui.runtime.gyroSampleRateHz
  local rawGyroHz = 1000000 / gyroDelta
  local gyroHz = nominalGyroHz or math.floor((rawGyroHz / 1000) + 0.5) * 1000

  local function formatPidLoopKhz(valueKhz)
    if nominalGyroHz then return string.format("%.2f kHz", valueKhz) end
    local rounded = math.floor((valueKhz * 100) + 0.5) / 100
    local text = string.format("%.2f", rounded)
    text = string.gsub(text, "0+$", "")
    text = string.gsub(text, "%.$", "")
    if not string.find(text, "%.") and rounded >= 2 then
      text = text .. ".0"
    end
    return text .. " kHz"
  end

  local options = {}
  local present = {}
  local PID_LOOP_DENOMS = {1, 2, 3, 4}

  for i = 1, #PID_LOOP_DENOMS do
    local denom = PID_LOOP_DENOMS[i]
    local pidKhz = (gyroHz / denom) / 1000
    local label = formatPidLoopKhz(pidKhz)
    options[#options + 1] = { value = denom, label = label }
    present[denom] = true
  end

  if currentValue and not present[currentValue] then
    local pidKhz = (gyroHz / currentValue) / 1000
    local label = formatPidLoopKhz(pidKhz)
    options[#options + 1] = { value = currentValue, label = label }
  end

  return options
end


-- The board's own gyro rate labels the choices of the PID loop. The page does not wait for it: until it comes, and without it,
-- they are worked out from the running loop.
local function askGyroRate()
  local visit, token = ui.runtime, ui.runtime.readToken
  if not visit.choicesBuilt or visit.rateAsked == token or not Reader.canSave(ui, RECORD) then return end
  local BoardInfo = Reader.api(ui, "board_info")
  local queue = (_G.rfsuite.require or loadModule)("tasks/msp/runtime.lua").getState().queue
  if not BoardInfo or not queue then return end
  local record = visit.record
  local function current()
    return ui.runtime == visit and not visit.readPending and visit.readToken == token and _G.rfsuite.session[RECORD.key] == record
  end
  queue:add({ command = BoardInfo.command, simulatorResponse = BoardInfo.simulatorResponse, sendIf = current,
    processReply = function(_, buf)
      local parsed = current() and BoardInfo.parse(buf)
      local rate = parsed and tonumber(parsed.gyro_sample_rate_hz) or 0
      if rate > 0 then
        visit.gyroSampleRateHz = rate
        if visit.requestRebuild then visit.requestRebuild() end
      end
    end })
  visit.rateAsked = token
end

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  askGyroRate()
end

function M.getHeaderActions()
  return {
    save = true,
    reload = true,
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading configuration"), getBaseTitle())
end

function M.build(ctx)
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
  -- 1) Craft Name
  cursorY = cursorY + Controls.appendTextField(children, x, cursorY, w,
    pageText(i18n, "craft_name", "Craft name"),
    {
      get = function()
        return ui.config.name or ""
      end,
      set = function(newVal)
        if not canEdit() then return end
        if ui.config.name ~= newVal then
          ui.config.name = newVal
          ui.dirty = true
        end
      end,
      length = 16
    }
  )

  -- 2) PID loop speed (ComboSelect)
  local pidOptions = getPidLoopChoices(ui.config.pid_process_denom)
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "pid_loop_speed", "PID loop speed"),
    pidOptions,
    ui.config.pid_process_denom,
    function(newVal)
      if not canEdit() then return end
      if ui.config.pid_process_denom ~= newVal then
        ui.config.pid_process_denom = newVal
        ui.dirty = true
      end
    end,
    {
      helpText = pageText(i18n, "help_pid_loop_speed", "Sets how often the PID loop runs; 1 to 2 kHz is recommended, and Realtime Load should stay at or below 70%."),
      helpTitle = pageText(i18n, "pid_loop_speed", "PID loop speed")
    }
  )

  -- 3) GPS switch
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    pageText(i18n, "feature_gps", "GPS"),
    getBoolGetter(FEATURE_BIT_GPS),
    getBoolSetter(FEATURE_BIT_GPS, canEdit),
    {
      helpText = pageText(i18n, "help_feature_gps", "Enables GPS telemetry; assign the port the GPS uses under Ports first."),
      helpTitle = pageText(i18n, "feature_gps", "GPS")
    }
  )

  -- 4) LED_STRIP switch
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    pageText(i18n, "feature_led_strip", "LED_STRIP"),
    getBoolGetter(FEATURE_BIT_LED_STRIP),
    getBoolSetter(FEATURE_BIT_LED_STRIP, canEdit),
    {
      helpText = pageText(i18n, "help_feature_led_strip", "Enables support for WS2811/2812 RGB LED strips."),
      helpTitle = pageText(i18n, "feature_led_strip", "LED_STRIP")
    }
  )

  -- 5) CMS switch
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    pageText(i18n, "feature_cms", "CMS"),
    getBoolGetter(FEATURE_BIT_CMS),
    getBoolSetter(FEATURE_BIT_CMS, canEdit),
    {
      helpText = pageText(i18n, "help_feature_cms", "Enables the firmware's Configuration Menu System (CMS)."),
      helpTitle = pageText(i18n, "feature_cms", "CMS")
    }
  )
  ui.runtime.choicesBuilt = true
end

-- The write replaces the whole feature word and the craft name and restarts the board, so it is
-- sent only from what this visit read: the page's starting values are not the board's.
function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.save(ui, RECORD, { reboot = true, steps = {
    Reader.step(ui, RECORD, "name", ui.config),
    Reader.step(ui, RECORD, "advanced_config", ui.config),
    Reader.step(ui, RECORD, "feature_config", ui.config)
  } })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/configuration/help.lua")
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
  Controls = nil
  Common = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
