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
local Reader = nil
local t = nil

local RECORD = {
  key = "setup_esc_motors_rpm",
  pageId = "setup_esc_motors_rpm",
  -- Both pages hold the motor record: a save of the one makes the other's old.
  shared = { "setup_esc_motors_throttle", "setup_esc_motors_rpm" },
  reads = { { api = "motor_config" }, { api = "feature_config" } },
  apply = function(_, records)
    records.motor_config.enabledFeatures = records.feature_config.enabledFeatures
    return records.motor_config
  end,
}

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not ApiVersion then ApiVersion = (_G.rfsuite.require or loadModule)("lib/api_version.lua") end
  if not t then t = Common and Common.pageT("setup_esc_motors") or nil end
  if type(ui.runtime) ~= "table" then ui.runtime = {} end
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

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_rpm", "Loading RPM configuration..."), pageText(i18n, "title_rpm", "RPM"))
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

  local title = pageText(i18n, "title_rpm", "RPM")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  -- 1. RPM Sensor Source
  cursorY = cursorY + Controls.appendRadioSwitch(
    children, x, cursorY, w,
    pageText(i18n, "rpm_sensor_source", "RPM Sensor"),
    function() return bitIsSet(ui.config.enabledFeatures or 0, 28) end,
    function(nextBool)
      if not canEdit() then return end
      local oldVal = ui.config.enabledFeatures or 0
      local newVal = setBit(oldVal, 28, nextBool == true)
      if oldVal ~= newVal then
        ui.config.enabledFeatures = newVal
        ui.dirty = true
      end
    end
  )

  -- 2. DShot RPM Telemetry
  local isDshotProto = ui.config.motor_pwm_protocol >= 5 and ui.config.motor_pwm_protocol <= 8
  cursorY = cursorY + Controls.appendRadioSwitch(
    children, x, cursorY, w,
    pageText(i18n, "use_dshot_telemetry", "DShot RPM Telemetry"),
    function() return ui.config.use_dshot_telemetry ~= 0 end,
    function(nextBool)
      if not canEdit() then return end
      ui.config.use_dshot_telemetry = nextBool and 1 or 0
      ui.dirty = true
    end,
    function() return isDshotProto end
  )

  -- 3. Main Motor Ratio: Pinion
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "main_motor_ratio", "Main Motor Ratio") .. ": " .. pageText(i18n, "pinion", "Pinion"),
    {
      min = 1,
      max = 50000,
      step = 1,
      get = function() return ui.config.main_rotor_gear_ratio_0 end,
      set = function(v)
        if not canEdit() then return end
        ui.config.main_rotor_gear_ratio_0 = tonumber(v) or 1
        ui.dirty = true
      end
    }
  )

  -- 4. Main Motor Ratio: Main Gear
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "main_motor_ratio", "Main Motor Ratio") .. ": " .. pageText(i18n, "main", "Main"),
    {
      min = 1,
      max = 50000,
      step = 1,
      get = function() return ui.config.main_rotor_gear_ratio_1 end,
      set = function(v)
        if not canEdit() then return end
        ui.config.main_rotor_gear_ratio_1 = tonumber(v) or 1
        ui.dirty = true
      end
    }
  )

  -- 5. Tail Motor Ratio: Rear
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "tail_motor_ratio", "Tail Motor Ratio") .. ": " .. pageText(i18n, "rear", "Rear"),
    {
      min = 1,
      max = 50000,
      step = 1,
      get = function() return ui.config.tail_rotor_gear_ratio_0 end,
      set = function(v)
        if not canEdit() then return end
        ui.config.tail_rotor_gear_ratio_0 = tonumber(v) or 1
        ui.dirty = true
      end
    }
  )

  -- 6. Tail Motor Ratio: Front
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "tail_motor_ratio", "Tail Motor Ratio") .. ": " .. pageText(i18n, "front", "Front"),
    {
      min = 1,
      max = 50000,
      step = 1,
      get = function() return ui.config.tail_rotor_gear_ratio_1 end,
      set = function(v)
        if not canEdit() then return end
        ui.config.tail_rotor_gear_ratio_1 = tonumber(v) or 1
        ui.dirty = true
      end
    }
  )

  -- 7. Motor Pole Count
  cursorY = cursorY + Controls.appendNumberField(
    children, x, cursorY, w,
    pageText(i18n, "motor_pole_count", "Motor Pole Count"),
    {
      -- MSP_SET_MOTOR_CONFIG carries the pole count as one byte, so 254 is the largest even
      -- count it holds; 256 would reach the flight controller as 0, which leaves the motor
      -- without an RPM source.
      min = 2,
      max = 254,
      step = 2,
      get = function() return ui.config.motor_pole_count_0 end,
      set = function(v)
        if not canEdit() then return end
        ui.config.motor_pole_count_0 = tonumber(v) or 10
        ui.dirty = true
      end
    }
  )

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
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.save(ui, RECORD, { reboot = true, steps = {
    Reader.step(ui, RECORD, "motor_config", ui.config),
    Reader.step(ui, RECORD, "feature_config", ui.config)
  } })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/esc_motors/rpm/help.lua")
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
  else
    ui.dirty = false
    ui.runtime = nil
  end
  Controls = nil
  Common = nil
  ApiVersion = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
