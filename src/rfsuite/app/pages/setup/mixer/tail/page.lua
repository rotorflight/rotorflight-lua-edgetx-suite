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
local Reader = nil
local Common = nil
local LiveOverride = nil
local t = nil

local MSP_SET_MIXER_OVERRIDE = 191
local MIXER_OVERRIDE_OFF = 2501
local MIXER_OVERRIDE_ON = 0
-- MIXER_IN_STABILIZED_YAW: only the tail is held at centre while its trim is set.
local OVERRIDE_INPUTS = { 3 }
-- The trim goes out once it has been left unchanged this long, so the tail moves to the value the
-- pilot stopped at rather than through every step on the way.
local LIVE_SETTLE = 0.5


local function u16_to_s16(u)
  if u >= 0x8000 then
    return u - 0x10000
  else
    return u
  end
end

local function s16_to_u16(s)
  if s < 0 then return s + 0x10000 end
  return s
end

local function round(x)
  if x >= 0 then return math.floor(x + 0.5) end
  return math.ceil(x - 0.5)
end

local function rateToDir(u16rate)
  return (u16_to_s16(u16rate) < 0) and 0 or 1
end

local function dirSign(d)
  return (d == 0) and -1 or 1
end

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  config = {
    tail_rotor_mode = 0,
    tail_motor_idle = 0,
    tail_center_trim = 0,
    yaw_direction = 1,
    yaw_calibration = 400,
    -- Centre trim and yaw limits are the flight controller's raw numbers (see rawToField below);
    -- 1250 is the firmware's default yaw limit.
    yaw_cw_limit = 1250,
    yaw_ccw_limit = 1250
  },
  -- The override, from app/pages/lib/live_override.lua, created the first time * is pressed in a
  -- visit: it holds what the board has as far as this page knows (the read, or the last save that
  -- reached EEPROM) and what went out live. A visit that never presses * never loads it.
  override = nil,
  runtime = {}
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_mixer") or nil end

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

local function isTailMotorizedMode()
  return (tonumber(ui.config.tail_rotor_mode) or 0) >= 1
end

-- The centre trim and the two yaw limits are held as the flight controller stores them, and only
-- the fields convert, by the tail mode selected now: a motorised tail shows them in 0.1 % (the raw
-- number), variable pitch in 0.1 degree (raw * 24 / 100). The firmware applies the same stored
-- numbers in every tail mode -- the input limits as min/1000 and max/1000, the trim as
-- tail_center_trim/1000 -- so changing Tail Mode changes how they read, not what Save writes.
-- Converting them on the way in under the mode read and on the way out under the mode selected
-- rescaled all three on every mode change: from variable pitch to a motorised tail the default
-- limits of 1250 went out as 300, the other way as 5208.
local function rawToField(raw)
  raw = tonumber(raw) or 0
  if isTailMotorizedMode() then return raw end
  return round(raw * 24 / 100)
end

local function fieldToRaw(value)
  value = tonumber(value) or 0
  if isTailMotorizedMode() then return value end
  return round(value * 100 / 24)
end

local function copyRecord(record)
  local copy = {}
  for k, v in pairs(record) do copy[k] = v end
  return copy
end

local function getBaseTitle()
  return pageText(nil, "tail", "Tail Setup")
end

-- The one value the live loop sends.
local function trimValues(from)
  return { tail_center_trim = from.tail_center_trim }
end

local RECORD = {
  key = "setup_mixer_tail",
  pageId = "setup_mixer_tail",
  shared = { "setup_mixer_tail", "setup_mixer_trims" }, -- the Trims page shows the same centre trim
  live = true,
  reads = { { api = "mixer_config" }, { api = "get_mixer_input_yaw", payload = { 3 } } },
  apply = function(ui, records)
    if ui.override then ui.override:snapshot(records.mixer_config, trimValues(records.mixer_config)) end
    return records
  end,
  show = function(ui, records)
    local mixer, yaw = records.mixer_config, records.get_mixer_input_yaw
    ui.config.tail_rotor_mode = mixer.tail_rotor_mode
    ui.config.tail_motor_idle = mixer.tail_motor_idle
    ui.config.tail_center_trim = mixer.tail_center_trim
    ui.config.yaw_direction = rateToDir(yaw.rate_stabilized_yaw)
    ui.config.yaw_calibration = math.abs(u16_to_s16(yaw.rate_stabilized_yaw))
    ui.config.yaw_cw_limit = math.abs(u16_to_s16(yaw.min_stabilized_yaw))
    ui.config.yaw_ccw_limit = math.abs(u16_to_s16(yaw.max_stabilized_yaw))
  end
}

local function canEdit(visit, token)
  return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
end

local function overrideActive()
  return ui.override ~= nil and ui.override:isOn()
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

-- The override is offered for a variable-pitch tail only, as the board has it and as the page shows
-- it, with nothing else edited. A disarmed flight controller drives motors from motor override
-- alone (motorUpdate()), so a motorised tail would not move; and the live write carries the whole
-- MIXER_CONFIG record, so an unsaved Tail Mode would reach the board's RAM without the restart a
-- mode change needs.
local function canStartOverride()
  return M.canSave() and ui.runtime.record.mixer_config.tail_rotor_mode == 0
    and ui.config.tail_rotor_mode == 0 and not ui.dirty
end

-- The board applies a live write at once (mixerInitConfig() ends the firmware's MSP_SET_MIXER_CONFIG
-- handler) and keeps it in RAM only until Save writes it to EEPROM.
local LIVE = {
  command = MSP_SET_MIXER_OVERRIDE,
  inputs = OVERRIDE_INPUTS,
  on = MIXER_OVERRIDE_ON,
  off = MIXER_OVERRIDE_OFF,
  cadence = "settle",
  interval = LIVE_SETTLE,
  canStart = canStartOverride,
  canSend = M.canSave,
  record = function() return ui.runtime.record.mixer_config end,
  values = trimValues,
  shown = function() return trimValues(ui.config) end,
  with = function(values)
    local record = copyRecord(ui.runtime.record.mixer_config)
    record.tail_center_trim = values.tail_center_trim
    return record
  end,
  send = function(queue, record, guard, failed)
    local api = Reader.api(ui, "mixer_config")
    queue:add({ command = api.writeCommand, payload = api.buildWritePayload(record), isWrite = true, sendIf = guard,
      processReply = function() end, errorHandler = failed })
  end
}

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  if ui.override then ui.override:live() end
end

function M.getHeaderActions()
  return {
    save = true,
    reload = true,
    -- Offered for a variable-pitch tail with nothing else edited (canStartOverride above);
    -- switching it off is always offered.
    star = overrideActive() or canStartOverride(),
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  if ui.override and ui.override.ended then return ui.override:notice() end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_tail", "Reading tail configuration..."), getBaseTitle())
end

function M.build(ctx)
  local visit, token = ui.runtime, ui.runtime.readToken
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local displayTitle = getBaseTitle()
  -- While the override holds the tail, only the trim can be edited: the rest stays as read, so the
  -- live write -- the whole record -- changes nothing but the trim. The other settings are drawn as
  -- text, not as disabled controls: a disabled control still takes the focus (the first control
  -- does after every rebuild, and the rotary reaches the others), and one holding the focus keeps
  -- EXIT from the tool, so the page could not be left until the rotary was turned.
  local locked = overrideActive()
  if locked then
    displayTitle = displayTitle .. " *"
  end
  -- The header reads its actions when the page is built. The first edit takes the * away, so the
  -- page is built once more when that happens rather than leaving a * that would do nothing.
  ui.runtime.starOffered = canStartOverride()
  local function afterEdit()
    if ui.runtime and ui.runtime.starOffered and not canStartOverride()
        and type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(displayTitle, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  cursorY = cursorY + 10

  local Palette = _G.rfsuite and _G.rfsuite.palette or loadModule("ui/palette.lua")
  local rowH = Controls.ROW_H or 40
  local valueX = x + math.floor(w * 0.6)
  -- A setting the override holds still: its label and value as text, nothing that takes the focus.
  local function lockedRow(labelText, valueText)
    local labelY = type(Controls.labelY) == "function" and Controls.labelY(cursorY, rowH) or cursorY
    local muted = Palette and Palette.muted or nil
    children[#children + 1] = {
      type = "label", x = x, y = labelY, w = valueX - x - 8,
      text = labelText, color = muted, font = SMLSIZE
    }
    children[#children + 1] = {
      type = "label", x = valueX, y = labelY, w = x + w - valueX - 10,
      text = valueText, color = muted, font = SMLSIZE, align = RIGHT
    }
    children[#children + 1] = {
      type = "rectangle", x = x, y = cursorY + rowH, w = w, h = 1,
      color = Palette and Palette.border or nil, filled = true
    }
    return rowH + 1
  end
  local function choiceText(choices, value)
    for _, choice in ipairs(choices) do
      if choice.value == value then return choice.label end
    end
    return tostring(value)
  end

  do
    -- 1) Tail Mode
    local tailModeChoices = {
      { value = 0, label = pageText(i18n, "tbl_tail_variable_pitch", "Variable Pitch") },
      { value = 1, label = pageText(i18n, "tbl_tail_motororized_tail", "Motorized Tail") },
      { value = 2, label = pageText(i18n, "tbl_tail_bidirectional", "Bidirectional Motor") }
    }
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "tail_rotor_mode", "Tail Mode"),
        choiceText(tailModeChoices, ui.config.tail_rotor_mode))
    else
      cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
        pageText(i18n, "tail_rotor_mode", "Tail Mode"),
        tailModeChoices,
        ui.config.tail_rotor_mode,
        function(newVal)
          if not canEdit(visit, token) then return end
          if ui.config.tail_rotor_mode ~= newVal then
            ui.config.tail_rotor_mode = newVal
            -- A tail mode change starts Yaw Calibration from the value that mode is set up with, as
            -- the Rotorflight Configurator does on the same change: 100 % for a motorised or
            -- bidirectional tail, 25 % for variable pitch. The direction is kept.
            ui.config.yaw_calibration = (newVal >= 1) and 1000 or 250
            ui.dirty = true
            if type(ui.runtime.requestRebuild) == "function" then
              ui.runtime.requestRebuild()
            end
          end
        end,
        { helpText = pageText(i18n, "help_tail_rotor_mode",
            "A tail servo (Servo 4), a tail motor (Motor 2) or a reversible tail motor; changing it restarts the flight controller on Save.") }
      )
    end

    -- 2) Yaw Direction
    local dirChoices = {
      { value = 0, label = pageText(i18n, "tbl_reversed", "Reversed") },
      { value = 1, label = pageText(i18n, "tbl_normal", "Normal") }
    }
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "yaw_direction", "Yaw Direction"),
        choiceText(dirChoices, ui.config.yaw_direction))
    else
      cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
        pageText(i18n, "yaw_direction", "Yaw Direction"),
        dirChoices,
        ui.config.yaw_direction,
        function(newVal)
          if not canEdit(visit, token) then return end
          if ui.config.yaw_direction ~= newVal then
            ui.config.yaw_direction = newVal
            ui.dirty = true
            afterEdit()
          end
        end,
        { helpText = pageText(i18n, "help_yaw_direction",
            "Reverse it when the tail moves the wrong way for a yaw input; it depends on the tail rotor direction and the servo or ESC setup.") }
      )
    end
  end

  local isMotor = isTailMotorizedMode()

  -- 3) Tail Center Offset (Motor) / Yaw Center Trim (Servo)
  local trimLabel = isMotor and pageText(i18n, "tail_center_offset", "Tail center offset")
                            or pageText(i18n, "yaw_center_trim", "Yaw Center Trim")
  local trimMin = isMotor and -500 or -250
  local trimMax = isMotor and 500 or 250
  local trimSuffix = isMotor and "%" or "°"
  local trimHelp = isMotor
    and pageText(i18n, "help_tail_center_offset", "Tail motor throttle at zero yaw command.")
    or pageText(i18n, "help_yaw_center_trim",
      "Tail blade pitch at zero yaw command. With * on, the tail moves to it about half a second after the last change; Save stores it.")
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    trimLabel,
    {
      min = trimMin,
      max = trimMax,
      step = 1,
      get = function() return rawToField(ui.config.tail_center_trim) end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if rawToField(ui.config.tail_center_trim) ~= val then
          ui.config.tail_center_trim = fieldToRaw(val)
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f", (tonumber(v) or 0) / 10) .. trimSuffix end,
      suffix = trimSuffix,
      edited = afterEdit,
      helpText = trimHelp
    }
  )

  -- 4) Yaw Calibration
  if locked then
    cursorY = cursorY + lockedRow(pageText(i18n, "yaw_calibration", "Yaw Calibration"),
      string.format("%.1f%%", (tonumber(ui.config.yaw_calibration) or 400) / 10))
  else
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
      pageText(i18n, "yaw_calibration", "Yaw Calibration"),
      {
        min = 200,
        max = 2000,
        step = 1,
        get = function() return ui.config.yaw_calibration or 400 end,
        set = function(val)
          if not canEdit(visit, token) then return end
          if ui.config.yaw_calibration ~= val then
            ui.config.yaw_calibration = val
            ui.dirty = true
          end
        end,
        display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
        suffix = "%",
        edited = afterEdit,
        helpText = pageText(i18n, "help_yaw_calibration",
          "Yaw gain matched to the tail mechanics; usually 50-150% for a servo tail, and quite different for a motorised tail.")
      }
    )
  end

  -- 5) Yaw CW Limit
  local limitSuffix = isMotor and "%" or "°"
  local limitMax = isMotor and 2000 or 600
  if locked then
    cursorY = cursorY + lockedRow(pageText(i18n, "yaw_cw_limit", "Yaw CW Limit"),
      string.format("%.1f", rawToField(ui.config.yaw_cw_limit) / 10) .. limitSuffix)
  else
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
      pageText(i18n, "yaw_cw_limit", "Yaw CW Limit"),
      {
        min = 0,
        max = limitMax,
        step = 1,
        get = function() return rawToField(ui.config.yaw_cw_limit) end,
        set = function(val)
          if not canEdit(visit, token) then return end
          if rawToField(ui.config.yaw_cw_limit) ~= val then
            ui.config.yaw_cw_limit = fieldToRaw(val)
            ui.dirty = true
          end
        end,
        display = function(v) return string.format("%.1f", (tonumber(v) or 0) / 10) .. limitSuffix end,
        suffix = limitSuffix,
        edited = afterEdit,
        helpText = pageText(i18n, "help_yaw_cw_limit",
          "Limit for clockwise yaw: a blade angle on a servo tail, a throttle on a motorised tail.")
      }
    )
  end

  -- 6) Yaw CCW Limit
  if locked then
    cursorY = cursorY + lockedRow(pageText(i18n, "yaw_ccw_limit", "Yaw CCW Limit"),
      string.format("%.1f", rawToField(ui.config.yaw_ccw_limit) / 10) .. limitSuffix)
  else
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
      pageText(i18n, "yaw_ccw_limit", "Yaw CCW Limit"),
      {
        min = 0,
        max = limitMax,
        step = 1,
        get = function() return rawToField(ui.config.yaw_ccw_limit) end,
        set = function(val)
          if not canEdit(visit, token) then return end
          if rawToField(ui.config.yaw_ccw_limit) ~= val then
            ui.config.yaw_ccw_limit = fieldToRaw(val)
            ui.dirty = true
          end
        end,
        display = function(v) return string.format("%.1f", (tonumber(v) or 0) / 10) .. limitSuffix end,
        suffix = limitSuffix,
        edited = afterEdit,
        helpText = pageText(i18n, "help_yaw_ccw_limit",
          "Limit for counter-clockwise yaw: a blade angle on a servo tail, a throttle on a motorised tail.")
      }
    )
  end

  -- 7) Tail Motor Idle (Motor mode only)
  if isMotor then
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "tail_motor_idle", "Tail Motor Idle"),
        string.format("%.1f%%", (tonumber(ui.config.tail_motor_idle) or 0) / 10))
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "tail_motor_idle", "Tail Motor Idle"),
        {
          min = 0,
          max = 250,
          step = 1,
          get = function() return ui.config.tail_motor_idle or 0 end,
          set = function(val)
            if not canEdit(visit, token) then return end
            if ui.config.tail_motor_idle ~= val then
              ui.config.tail_motor_idle = val
              ui.dirty = true
            end
          end,
          display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
          suffix = "%",
          edited = afterEdit,
          helpText = pageText(i18n, "help_tail_motor_idle",
            "Lowest throttle sent to the tail motor; set it just high enough that the motor does not stop.")
        }
      )
    end
  end
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local read = ui.runtime.record.mixer_config
  local mixer, yaw = copyRecord(read), copyRecord(ui.runtime.record.get_mixer_input_yaw)
  mixer.tail_rotor_mode = ui.config.tail_rotor_mode
  mixer.tail_center_trim = ui.config.tail_center_trim
  if ui.config.tail_rotor_mode >= 1 then mixer.tail_motor_idle = ui.config.tail_motor_idle end
  yaw.rate_stabilized_yaw = s16_to_u16(ui.config.yaw_calibration * dirSign(ui.config.yaw_direction))
  yaw.min_stabilized_yaw = s16_to_u16(-math.abs(ui.config.yaw_cw_limit))
  yaw.max_stabilized_yaw = s16_to_u16(math.abs(ui.config.yaw_ccw_limit))
  -- Only a restart applies another tail mode, so it is one where the mode differs from what was read.
  local desc = {
    reboot = read.tail_rotor_mode ~= mixer.tail_rotor_mode or Reader.unstored(ui, "mixer_config"),
    steps = { Reader.step(ui, RECORD, "mixer_config", mixer), Reader.step(ui, RECORD, "get_mixer_input_yaw", yaw) }
  }
  if ui.override then
    return ui.override:save(function(desc) return Reader.save(ui, RECORD, desc) end, desc, mixer, trimValues(mixer))
  end
  return Reader.save(ui, RECORD, desc)
end

function M.onReload()
  if not Reader or not Reader.canReload(ui, RECORD) then return false end
  -- First, so that the read is queued behind it and shows what the flight controller holds.
  if ui.override then ui.override:leave() end
  Reader.reload(ui, RECORD)
  return true
end

function M.onStar(ctx)
  if not LiveOverride then LiveOverride = loadModule("app/pages/lib/live_override.lua") end
  if not LiveOverride or not Reader then return false end
  local i18n = ctx and ctx.i18n
  return LiveOverride.press(ui, LIVE, function(on)
    if on then
      return pageText(i18n, "enable_tail_override", "Enable tail override"),
        pageText(i18n, "enable_tail_override_message",
          "The flight controller holds the yaw input at centre while the trim is set. Changes are sent live; Save stores them.\n\nThe other settings are locked while it is on.")
    end
    return pageText(i18n, "disable_tail_override", "Disable tail override"),
      pageText(i18n, "disable_tail_override_message", "Return the yaw input to the flight controller.")
  end, pageText(i18n, "override_armed_unknown",
    "The flight controller does not report whether it is armed. Make sure the rotors cannot spin."))
end

function M.onClose()
  if ui.override then ui.override:leave(true) end
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Common = nil
  LiveOverride = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
