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
local Channels = nil
local Common = nil
local ConfirmDialog = nil
local ApiVersion = nil
local t = nil

-- Rotorflight firmware limit: MAX_SUPPORTED_RC_CHANNEL_COUNT (18) - CONTROL_CHANNEL_COUNT (5) = 13 (AUX 1..13, indices 0..12)
local AUX_CHANNEL_COUNT = 13
-- The channel of a range whose AUTO was picked and no switch moved yet. It is no byte, so it can
-- never be sent, and it is not 255, which an enable channel uses for "Always".
local NO_CHANNEL = -1
local RANGE_MIN = 875
local RANGE_MAX = 2125
local RANGE_STEP = 5
local RANGE_SNAP_DELTA_US = 50
local AUTODETECT_DELTA_US = 120

-- Every adjustment function, listed by id from 0 without gaps: the id is the index minus one,
-- and the list is already in the order the Function choice shows it. The names are a
-- labelKey/labelFallback pair, which the packager resolves into the locale being built, so
-- the page reads them without a translation lookup at run time.
local ADJUST_FUNCTIONS = {
  {id = 0, labelKey = "fn_none", labelFallback = "None", min = 0, max = 100},
  {id = 1, labelKey = "fn_rate_profile", labelFallback = "Rate Profile", min = 1, max = 6},
  {id = 2, labelKey = "fn_pid_profile", labelFallback = "PID Profile", min = 1, max = 6},
  {id = 3, labelKey = "fn_led_profile", labelFallback = "LED Profile", min = 1, max = 4},
  {id = 4, labelKey = "fn_osd_profile", labelFallback = "OSD Profile", min = 1, max = 3},
  {id = 5, labelKey = "fn_pitch_rate", labelFallback = "Pitch Rate", min = 0, max = 255},
  {id = 6, labelKey = "fn_roll_rate", labelFallback = "Roll Rate", min = 0, max = 255},
  {id = 7, labelKey = "fn_yaw_rate", labelFallback = "Yaw Rate", min = 0, max = 255},
  {id = 8, labelKey = "fn_pitch_rc_rate", labelFallback = "Pitch RC Rate", min = 0, max = 255},
  {id = 9, labelKey = "fn_roll_rc_rate", labelFallback = "Roll RC Rate", min = 0, max = 255},
  {id = 10, labelKey = "fn_yaw_rc_rate", labelFallback = "Yaw RC Rate", min = 0, max = 255},
  {id = 11, labelKey = "fn_pitch_rc_expo", labelFallback = "Pitch RC Expo", min = 0, max = 100},
  {id = 12, labelKey = "fn_roll_rc_expo", labelFallback = "Roll RC Expo", min = 0, max = 100},
  {id = 13, labelKey = "fn_yaw_rc_expo", labelFallback = "Yaw RC Expo", min = 0, max = 100},
  {id = 14, labelKey = "fn_pitch_p", labelFallback = "Pitch P", min = 0, max = 250},
  {id = 15, labelKey = "fn_pitch_i", labelFallback = "Pitch I", min = 0, max = 250},
  {id = 16, labelKey = "fn_pitch_d", labelFallback = "Pitch D", min = 0, max = 250},
  {id = 17, labelKey = "fn_pitch_f", labelFallback = "Pitch F", min = 0, max = 250},
  {id = 18, labelKey = "fn_roll_p", labelFallback = "Roll P", min = 0, max = 250},
  {id = 19, labelKey = "fn_roll_i", labelFallback = "Roll I", min = 0, max = 250},
  {id = 20, labelKey = "fn_roll_d", labelFallback = "Roll D", min = 0, max = 250},
  {id = 21, labelKey = "fn_roll_f", labelFallback = "Roll F", min = 0, max = 250},
  {id = 22, labelKey = "fn_yaw_p", labelFallback = "Yaw P", min = 0, max = 250},
  {id = 23, labelKey = "fn_yaw_i", labelFallback = "Yaw I", min = 0, max = 250},
  {id = 24, labelKey = "fn_yaw_d", labelFallback = "Yaw D", min = 0, max = 250},
  {id = 25, labelKey = "fn_yaw_f", labelFallback = "Yaw F", min = 0, max = 250},
  {id = 26, labelKey = "fn_yaw_cw_stop_gain", labelFallback = "Yaw CW Stop Gain", min = 25, max = 250},
  {id = 27, labelKey = "fn_yaw_ccw_stop_gain", labelFallback = "Yaw CCW Stop Gain", min = 25, max = 250},
  {id = 28, labelKey = "fn_yaw_cyclic_ff", labelFallback = "Yaw Cyclic FF", min = 0, max = 250},
  {id = 29, labelKey = "fn_yaw_collective_ff", labelFallback = "Yaw Collective FF", min = 0, max = 250},
  {id = 30, labelKey = "fn_yaw_collective_dyn", labelFallback = "Yaw Collective Dyn", min = -125, max = 125, maxApi = {12, 0, 7}},
  {id = 31, labelKey = "fn_yaw_collective_decay", labelFallback = "Yaw Collective Decay", min = 1, max = 250, maxApi = {12, 0, 7}},
  {id = 32, labelKey = "fn_pitch_collective_ff", labelFallback = "Pitch Collective FF", min = 0, max = 250},
  {id = 33, labelKey = "fn_pitch_gyro_cutoff", labelFallback = "Pitch Gyro Cutoff", min = 0, max = 250},
  {id = 34, labelKey = "fn_roll_gyro_cutoff", labelFallback = "Roll Gyro Cutoff", min = 0, max = 250},
  {id = 35, labelKey = "fn_yaw_gyro_cutoff", labelFallback = "Yaw Gyro Cutoff", min = 0, max = 250},
  {id = 36, labelKey = "fn_pitch_dterm_cutoff", labelFallback = "Pitch Dterm Cutoff", min = 0, max = 250},
  {id = 37, labelKey = "fn_roll_dterm_cutoff", labelFallback = "Roll Dterm Cutoff", min = 0, max = 250},
  {id = 38, labelKey = "fn_yaw_dterm_cutoff", labelFallback = "Yaw Dterm Cutoff", min = 0, max = 250},
  {id = 39, labelKey = "fn_rescue_climb_collective", labelFallback = "Rescue Climb Coll", min = 0, max = 1000},
  {id = 40, labelKey = "fn_rescue_hover_collective", labelFallback = "Rescue Hover Coll", min = 0, max = 1000},
  {id = 41, labelKey = "fn_rescue_hover_altitude", labelFallback = "Rescue Hover Alt", min = 0, max = 2500},
  {id = 42, labelKey = "fn_rescue_alt_p", labelFallback = "Rescue Alt P", min = 0, max = 250},
  {id = 43, labelKey = "fn_rescue_alt_i", labelFallback = "Rescue Alt I", min = 0, max = 250},
  {id = 44, labelKey = "fn_rescue_alt_d", labelFallback = "Rescue Alt D", min = 0, max = 250},
  {id = 45, labelKey = "fn_angle_level_gain", labelFallback = "Angle Level Gain", min = 0, max = 200},
  {id = 46, labelKey = "fn_horizon_level_gain", labelFallback = "Horizon Level Gain", min = 0, max = 200},
  {id = 47, labelKey = "fn_acro_trainer_gain", labelFallback = "Acro Trainer Gain", min = 25, max = 255},
  {id = 48, labelKey = "fn_governor_gain", labelFallback = "Governor Gain", min = 0, max = 250},
  {id = 49, labelKey = "fn_governor_p", labelFallback = "Governor P", min = 0, max = 250},
  {id = 50, labelKey = "fn_governor_i", labelFallback = "Governor I", min = 0, max = 250},
  {id = 51, labelKey = "fn_governor_d", labelFallback = "Governor D", min = 0, max = 250},
  {id = 52, labelKey = "fn_governor_f", labelFallback = "Governor F", min = 0, max = 250},
  {id = 53, labelKey = "fn_governor_tta", labelFallback = "Governor TTA", min = 0, max = 250},
  {id = 54, labelKey = "fn_governor_cyclic_ff", labelFallback = "Gov Cyclic FF", min = 0, max = 250},
  {id = 55, labelKey = "fn_governor_collective_ff", labelFallback = "Gov Collective FF", min = 0, max = 250},
  {id = 56, labelKey = "fn_pitch_b", labelFallback = "Pitch B", min = 0, max = 250},
  {id = 57, labelKey = "fn_roll_b", labelFallback = "Roll B", min = 0, max = 250},
  {id = 58, labelKey = "fn_yaw_b", labelFallback = "Yaw B", min = 0, max = 250},
  {id = 59, labelKey = "fn_pitch_o", labelFallback = "Pitch O", min = 0, max = 250},
  {id = 60, labelKey = "fn_roll_o", labelFallback = "Roll O", min = 0, max = 250},
  {id = 61, labelKey = "fn_cross_coupling_gain", labelFallback = "Cross Coupling Gain", min = 0, max = 250},
  {id = 62, labelKey = "fn_cross_coupling_ratio", labelFallback = "Cross Coupling Ratio", min = 0, max = 200},
  {id = 63, labelKey = "fn_cross_coupling_cutoff", labelFallback = "Cross Coupling Cutoff", min = 0, max = 250},
  {id = 64, labelKey = "fn_acc_trim_pitch", labelFallback = "Acc Trim Pitch", min = -300, max = 300},
  {id = 65, labelKey = "fn_acc_trim_roll", labelFallback = "Acc Trim Roll", min = -300, max = 300},
  {id = 66, labelKey = "fn_yaw_inertia_precomp_gain", labelFallback = "Yaw Inertia Precomp Gain", min = 0, max = 250, minApi = {12, 0, 8}},
  {id = 67, labelKey = "fn_yaw_inertia_precomp_cutoff", labelFallback = "Yaw Inertia Precomp Cutoff",
    min = 0, max = 250, minApi = {12, 0, 8}},
  {id = 68, labelKey = "fn_pitch_setpoint_boost_gain", labelFallback = "Pitch Setpoint Boost Gain",
    min = 0, max = 255, minApi = {12, 0, 8}},
  {id = 69, labelKey = "fn_roll_setpoint_boost_gain", labelFallback = "Roll Setpoint Boost Gain", min = 0, max = 255, minApi = {12, 0, 8}},
  {id = 70, labelKey = "fn_yaw_setpoint_boost_gain", labelFallback = "Yaw Setpoint Boost Gain", min = 0, max = 255, minApi = {12, 0, 8}},
  {id = 71, labelKey = "fn_col_setpoint_boost_gain", labelFallback = "Col Setpoint Boost Gain", min = 0, max = 255, minApi = {12, 0, 8}},
  {id = 72, labelKey = "fn_yaw_dyn_ceiling_gain", labelFallback = "Yaw Dyn Ceiling Gain", min = 0, max = 250, minApi = {12, 0, 8}},
  {id = 73, labelKey = "fn_yaw_dyn_deadband_gain", labelFallback = "Yaw Dyn Deadband Gain", min = 0, max = 250, minApi = {12, 0, 8}},
  {id = 74, labelKey = "fn_yaw_dyn_deadband_filter", labelFallback = "Yaw Dyn Deadband Filter", min = 0, max = 250, minApi = {12, 0, 8}},
  {id = 75, labelKey = "fn_yaw_precomp_cutoff", labelFallback = "Yaw Precomp Cutoff", min = 0, max = 250, minApi = {12, 0, 8}},
  {id = 76, labelKey = "fn_gov_idle_throttle", labelFallback = "Gov Idle Throttle", min = 0, max = 250, minApi = {12, 0, 9}},
  {id = 77, labelKey = "fn_gov_auto_throttle", labelFallback = "Gov Auto Throttle", min = 0, max = 250, minApi = {12, 0, 9}},
  {id = 78, labelKey = "fn_gov_max_throttle", labelFallback = "Gov Max Throttle", min = 0, max = 100, minApi = {12, 0, 9}},
  {id = 79, labelKey = "fn_gov_min_throttle", labelFallback = "Gov Min Throttle", min = 0, max = 100, minApi = {12, 0, 9}},
  {id = 80, labelKey = "fn_gov_headspeed", labelFallback = "Gov Headspeed", min = 0, max = 10000, minApi = {12, 0, 9}},
  {id = 81, labelKey = "fn_gov_yaw_ff", labelFallback = "Gov Yaw FF", min = 0, max = 250, minApi = {12, 0, 9}},
  {id = 82, labelKey = "fn_battery_profile", labelFallback = "Battery Profile", min = 1, max = 6},
  -- 83 and 84 came without an API version change, and a 12.10 firmware without them skips a
  -- range naming either one without a word (fc/rc_adjustments.c). `masterGain` lists them only
  -- once a PID profile reply has carried the master gains (session.hasMasterGain).
  {id = 83, labelKey = "fn_cyclic_master_gain", labelFallback = "Cyclic Master Gain", min = 25, max = 200,
    minApi = {12, 0, 10}, masterGain = true},
  {id = 84, labelKey = "fn_yaw_master_gain", labelFallback = "Yaw Master Gain", min = 25, max = 200,
    minApi = {12, 0, 10}, masterGain = true}
}

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  adjustmentRanges = {},
  selectedRangeIndex = 1,
  showFunctionNames = false,
  slotLoaded = {},
  -- slot -> the channels that were missing in a slot saved as OFF. The flight controller has no value for "missing" and gets
  -- some byte; read back, that byte is not a channel the pilot has picked.
  missing = {},
  dirtySlots = {},
  -- slot -> the switch positions a channel waiting for its switch compares with. They say only what
  -- listens; that a channel is missing stands in the record.
  autoDetectEnaSlots = {},
  autoDetectAdjSlots = {},
  runtime = {}
}

-- The read of one slot runs beside the page's own, so that the changes in the other slots stay. It has a visit of its own.
local slotUi = { config = {}, runtime = {} }

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not Channels then Channels = (_G.rfsuite.require or loadModule)("lib/fc_channels.lua") end
  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if not t then t = Common and Common.pageT("setup_adjustments") or nil end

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

-- Reached through the global lib/log.lua publishes, so the page pays for no second copy of the
-- logger. Absent logger, absent lines.
local function logf(level, fmt, ...)
  local Log = _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then
    pcall(Log.emitf, "rfsuite.adjustments", level, fmt, ...)
  end
end

local function clamp(value, minValue, maxValue)
  if value < minValue then return minValue end
  if value > maxValue then return maxValue end
  return value
end

local function toS8Byte(value)
  local v = clamp(math.floor(value + 0.5), -128, 127)
  if v < 0 then return v + 256 end
  return v
end

local function toS16Bytes(value)
  local v = clamp(math.floor(value + 0.5), -32768, 32767)
  if v < 0 then v = v + 65536 end
  return v % 256, math.floor(v / 256)
end

local function quantizeUs(value)
  return clamp(math.floor((value + (RANGE_STEP / 2)) / RANGE_STEP) * RANGE_STEP, RANGE_MIN, RANGE_MAX)
end

local function setUsRangeStart(rangeTable, value)
  local adjusted = quantizeUs(value)
  local currentEnd = quantizeUs((rangeTable and rangeTable["end"]) or RANGE_MAX)

  if adjusted <= currentEnd then
    rangeTable.start = adjusted
    rangeTable["end"] = currentEnd
  else
    rangeTable.start = currentEnd
    rangeTable["end"] = adjusted
  end
end

local function setUsRangeEnd(rangeTable, value)
  local adjusted = quantizeUs(value)
  local currentStart = quantizeUs((rangeTable and rangeTable.start) or RANGE_MIN)

  if adjusted >= currentStart then
    rangeTable.start = currentStart
    rangeTable["end"] = adjusted
  else
    rangeTable.start = adjusted
    rangeTable["end"] = currentStart
  end
end

local function getFunctionById(id)
  local item = ADJUST_FUNCTIONS[(id or 0) + 1]
  if item and item.id == id then
    -- A master gain the connected firmware does not have is as unknown here as in the list.
    if item.masterGain then
      local session = getSession()
      if not (session and session.hasMasterGain == true) then return nil end
    end
    return item
  end
  return nil
end

local function getFunctionDisplayName(i18n, fnId)
  local fn = getFunctionById(math.floor(fnId or 0))
  if fn then
    return fn.labelFallback
  end
  return pageText(i18n, "function_label", "Function") .. " " .. tostring(math.floor(fnId or 0))
end

local function buildRangeSlotOptions(i18n)
  local options = {}
  for i = 1, 42 do
    local label = pageText(i18n, "range", "Range") .. " " .. tostring(i)
    if ui.showFunctionNames then
      local slotRange = ui.adjustmentRanges[i]
      local fnId = slotRange and slotRange.adjFunction or 0
      if fnId > 0 then
        label = label .. " - " .. getFunctionDisplayName(i18n, fnId)
      end
    end
    options[i] = { value = i, label = label }
  end
  return options
end

--- The session's API version, or nil while it is not known yet.
---
--- A version string is parsed here, once, so that a caller comparing it against many entries
--- does not parse it again for each of them. A string that does not parse is handed on as it
--- is and compares exactly as it did before.
local function currentApiVersion()
  local session = getSession()
  local current = session and session.apiVersion
  if not current or current == "" or tostring(current) == "0" then
    return nil
  end
  if type(current) ~= "table" and ApiVersion and ApiVersion.parse then
    return ApiVersion.parse(current) or current
  end
  return current
end

local function apiVersionIsAtLeast(required, current)
  if not current then return false end
  return ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(current, required)
end

local function apiVersionIsAtMost(required, current)
  if not current then return false end
  local reqPlusOne = {required[1], required[2], required[3] + 1}
  return not ApiVersion.isAtLeast(current, reqPlusOne)
end

local function functionVisible(def, current, hasMasterGain)
  if def.minApi and not apiVersionIsAtLeast(def.minApi, current) then return false end
  if def.maxApi and not apiVersionIsAtMost(def.maxApi, current) then return false end
  if def.masterGain and not hasMasterGain then return false end
  return true
end

local function buildFunctionOptions()
  local current = currentApiVersion()
  local session = getSession()
  local hasMasterGain = session ~= nil and session.hasMasterGain == true
  local entries = {}
  for i = 1, #ADJUST_FUNCTIONS do
    local def = ADJUST_FUNCTIONS[i]
    if functionVisible(def, current, hasMasterGain) then
      entries[#entries + 1] = {
        value = def.id,
        label = def.labelFallback
      }
    end
  end
  return entries
end

-- Whether a channel index is one the flight controller has. It stores any byte (an older
-- Configurator saved a channel left on AUTO as 255) but has no channel behind one outside, so
-- such an index is shown as AUTO and never turned into a channel the pilot did not pick.
local function isAuxIndex(index)
  return type(index) == "number" and index >= 0 and index < AUX_CHANNEL_COUNT
end

-- The AUX channels as the flight controller gets them, AUX 1 first; nil while there is no value to go by, which is so before
-- the first answer, without a link and while the page is read or saved.
local function liveAux()
  local live = ui.runtime.channels
  return live and M.canSave() and Channels.aux(live) or nil
end

local function lastAnswer() return ui.runtime.channels and ui.runtime.channels.at end

local function auxUs(aux, index)
  return aux and isAuxIndex(index) and aux[index + 1] or nil
end

-- Whether a slot's enable or value channel is missing: AUTO was picked and no switch moved yet, or
-- the flight controller holds an index it has no channel for. 255 on the enable channel is "Always".
-- They take the record and not the slot: the controls on screen ask with the record they were built
-- for, which is there even while the table behind the slots is being filled again.
local function enaChannelNotSet(record)
  return record.enaChannel ~= 255 and not isAuxIndex(record.enaChannel)
end

local function adjChannelNotSet(record)
  return not isAuxIndex(record.adjChannel)
end

local function getAdjustmentType(adjRange)
  if (adjRange.adjFunction or 0) == 0 then return 0 end
  if (adjRange.adjStep or 0) > 0 then return 2 end
  return 1
end

local function calcPreview(adjRange, adjType, enaUs, adjUs)
  local result = {active = false, text = "-"}
  if adjType == 0 then return result end

  local enabled = false
  if adjRange.enaChannel == 255 then
    enabled = true
  else
    enabled = Channels.inRange(enaUs, adjRange.enaRange)
  end
  if not enabled then return result end

  if adjType == 1 then
    if adjUs == nil then return result end

    local rangeWidth = (adjRange.adjRange1["end"] or RANGE_MAX) - (adjRange.adjRange1.start or RANGE_MIN)
    local valueWidth = (adjRange.adjMax or 0) - (adjRange.adjMin or 0)

    local value
    if rangeWidth > 0 and valueWidth > 0 then
      local offset = rangeWidth / 2
      value = (adjRange.adjMin or 0) + math.floor((((adjUs - (adjRange.adjRange1.start or RANGE_MIN)) * valueWidth) + offset) / rangeWidth)
      value = clamp(value, adjRange.adjMin or -32768, adjRange.adjMax or 32767)
    else
      value = adjRange.adjMin or 0
    end

    result.active = true
    result.text = tostring(value)
    return result
  end

  if adjType == 2 and adjUs ~= nil then
    if Channels.inRange(adjUs, adjRange.adjRange1) then
      result.active = true
      result.text = "-" .. tostring(adjRange.adjStep or 0)
      return result
    end

    if Channels.inRange(adjUs, adjRange.adjRange2) then
      result.active = true
      result.text = "+" .. tostring(adjRange.adjStep or 0)
      return result
    end
  end

  return result
end

local function getChannelUsForRangeSet(channelIndex, autoTable, slot, i18n)
  if autoTable and autoTable[slot] then
    ui.notice = {
      title = pageText(i18n, "title", "Adjustments"),
      message = pageText(i18n, "msg_auto_detect_lock_first", "Auto-detect is active for this row. Toggle to lock AUX first.")
    }
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
    return nil
  end

  local us = auxUs(liveAux(), channelIndex)
  if not us then
    ui.notice = {
      title = pageText(i18n, "title", "Adjustments"),
      message = pageText(i18n, "msg_live_channel_unavailable", "No value from the flight controller yet. Set needs one.")
    }
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
    return nil
  end
  return us
end

local function applyRangeSetFromChannel(title, rangeTable, us, slotIndex, i18n, canEdit)
  local targetStart = quantizeUs(us - RANGE_SNAP_DELTA_US)
  local targetEnd = quantizeUs(us + RANGE_SNAP_DELTA_US)
  if targetStart > targetEnd then
    local mid = quantizeUs(us)
    targetStart = mid
    targetEnd = mid
  end

  if ConfirmDialog and type(ConfirmDialog.show) == "function" then
    ConfirmDialog.show({
      title = title,
      message = pageText(i18n, "confirm_use_current", "Use current value") .. " " .. tostring(us) .. "us?\n\n" ..
                pageText(i18n, "min_label", "Min") .. ": " .. tostring(targetStart) .. "us\n" ..
                pageText(i18n, "max_label", "Max") .. ": " .. tostring(targetEnd) .. "us",
      onConfirm = function()
        if not canEdit() then return end
        ui.dirtySlots[slotIndex] = true
        ui.dirty = true
        rangeTable.start = targetStart
        rangeTable["end"] = targetEnd
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    })
  end
end

local function sanitizeAdjustmentRange(adjRange)
  if type(adjRange) ~= "table" then adjRange = {} end
  adjRange.adjFunction = clamp(math.floor(adjRange.adjFunction or 0), 0, 255)
  -- An index the flight controller has no channel for is kept: the page shows it as AUTO.
  adjRange.enaChannel = math.floor(adjRange.enaChannel or 0)
  adjRange.adjChannel = math.floor(adjRange.adjChannel or 0)
  adjRange.adjStep = clamp(math.floor(adjRange.adjStep or 0), 0, 255)

  if type(adjRange.enaRange) ~= "table" then adjRange.enaRange = { start = 1300, ["end"] = 1700 } end
  if type(adjRange.adjRange1) ~= "table" then adjRange.adjRange1 = { start = 1300, ["end"] = 1700 } end
  if type(adjRange.adjRange2) ~= "table" then adjRange.adjRange2 = { start = 1300, ["end"] = 1700 } end

  adjRange.enaRange.start = quantizeUs(adjRange.enaRange.start or 1300)
  adjRange.enaRange["end"] = quantizeUs(adjRange.enaRange["end"] or 1700)
  adjRange.adjRange1.start = quantizeUs(adjRange.adjRange1.start or 1300)
  adjRange.adjRange1["end"] = quantizeUs(adjRange.adjRange1["end"] or 1700)
  adjRange.adjRange2.start = quantizeUs(adjRange.adjRange2.start or 1300)
  adjRange.adjRange2["end"] = quantizeUs(adjRange.adjRange2["end"] or 1700)

  local cfg = getFunctionById(adjRange.adjFunction)
  if adjRange.adjFunction == 0 then
    adjRange.adjMin = 0
    adjRange.adjMax = 100
    adjRange.adjStep = 0
  else
    local minLimit = cfg and cfg.min or -32768
    local maxLimit = cfg and cfg.max or 32767
    adjRange.adjMin = clamp(math.floor(adjRange.adjMin or minLimit), minLimit, maxLimit)
    adjRange.adjMax = clamp(math.floor(adjRange.adjMax or maxLimit), minLimit, maxLimit)
    if adjRange.adjMin > adjRange.adjMax then adjRange.adjMax = adjRange.adjMin end
  end

  if adjRange.enaChannel == 255 then
    adjRange.enaRange.start = 1500
    adjRange.enaRange["end"] = 1500
  end

  return adjRange
end

local function newDefaultAdjustmentRange()
  return {
    adjFunction = 0,
    enaChannel = 0,
    enaRange = { start = 1300, ["end"] = 1700 },
    adjChannel = 0,
    adjRange1 = { start = 1300, ["end"] = 1700 },
    adjRange2 = { start = 1300, ["end"] = 1700 },
    adjMin = 0,
    adjMax = 100,
    adjStep = 0
  }
end

--- Which route this firmware offers for the adjustment table.
---
--- MSP_GET_ADJUSTMENT_RANGE (156) and MSP_GET_ADJUSTMENT_FUNCTION_IDS (167) arrived together in
--- API 12.09. Below it neither exists, and MSP_ADJUSTMENT_RANGES (52) is the only read there is.
--- Every place that has to know which commands exist asks here, so the two routes are separated
--- once rather than at each call.
local PAGED_READ_API = {12, 0, 9}

local function hasPagedReads()
  return apiVersionIsAtLeast(PAGED_READ_API, currentApiVersion())
end

local function getBaseTitle()
  return "Adjustments"
end

local function wholeTable() return not hasPagedReads() end

local function slotRead(slot)
  local record, missing = ui.adjustmentRanges[slot], ui.missing[slot]
  if missing and record.adjFunction == 0 then
    if missing.ena then record.enaChannel = NO_CHANNEL end
    if missing.adj then record.adjChannel = NO_CHANNEL end
  end
  ui.slotLoaded[slot] = true
end

-- From API 12.09 the function of every slot comes in one 42-byte reply, and a slot's own record when it is selected, so the
-- whole table never has to cross this transport at all. Below it neither paged command exists, and the whole-table read is the
-- only one there is.
local RECORD = {
  key = "setup_controls_adjustments",
  pageId = "setup_controls_adjustments",
  reads = {
    { api = "get_adjustment_function_ids", when = hasPagedReads },
    { api = "adjustment_ranges", when = wholeTable },
    -- On API 12.10, and only while no PID profile reply has answered for this link: its parse records whether the firmware has
    -- the master gains and with them functions 83 and 84. Without an answer they stay unlisted.
    { api = "pid_profile", anyProfile = true, optional = true, refused = "none", when = function()
      return getSession().hasMasterGain == nil and apiVersionIsAtLeast({12, 0, 10}, currentApiVersion())
    end }
  },
  apply = function(_, records)
    local ids, whole = records.get_adjustment_function_ids, records.adjustment_ranges
    local record = { paged = ids ~= nil, ranges = {} }
    for i = 1, 42 do
      if ids then
        record.ranges[i] = newDefaultAdjustmentRange()
        record.ranges[i].adjFunction = ids.adjustment_function_ids[i]
      else
        record.ranges[i] = sanitizeAdjustmentRange(whole.adjustment_ranges[i])
      end
    end
    return record
  end,
  show = function(ui, record)
    ui.adjustmentRanges, ui.showFunctionNames = record.ranges, record.paged
    ui.slotLoaded, ui.dirtySlots, ui.autoDetectEnaSlots, ui.autoDetectAdjSlots = {}, {}, {}, {}
    if not record.paged then for i = 1, 42 do slotRead(i) end end
    slotUi.slot, slotUi.runtime = nil, {} -- with it a read of a slot that is still out: its answer counts for nobody
  end
}

--- One slot, with MSP_GET_ADJUSTMENT_RANGE (156).
---
--- 156 and MSP_GET_ADJUSTMENT_FUNCTION_IDS (167) are the paged accessors for the adjustment
--- table, and they cost 14 and 42 bytes. The whole-table MSP_ADJUSTMENT_RANGES (52) costs
--- MAX_ADJUSTMENT_RANGE_COUNT * 14 = 588, while the shared telemetry response buffer the CRSF
--- path serialises into is MSP_TLM_OUTBUF_SIZE = 320 bytes and the serialiser has no bound
--- check -- so asking for it makes the flight controller write past the end of a static buffer.
--- Over USB that command is safe, because there the buffer is much larger, which is why the
--- Configurator uses it.
local SLOT = {
  pageId = "setup_controls_adjustments",
  part = true,
  reads = { { api = "get_adjustment_range", payload = function() return { slotUi.slot - 1 } end } },
  apply = function(_, records) return sanitizeAdjustmentRange(records.get_adjustment_range.adjustment_range) end,
  show = function(slotUi, record)
    ui.adjustmentRanges[slotUi.slot] = record
    slotRead(slotUi.slot)
  end
}

-- The selected slot is read when the page's own read is done and it is not there yet.
local function readSlot()
  local visit = ui.runtime
  if visit.readPending or not visit.readComplete or ui.slotLoaded[ui.selectedRangeIndex] then return end
  if slotUi.slot ~= ui.selectedRangeIndex then
    slotUi.slot, slotUi.runtime = ui.selectedRangeIndex, {}
  end
  Reader.wakeup(slotUi, SLOT, visit.requestRebuild)
end

local function slotFailed()
  return slotUi.slot == ui.selectedRangeIndex and slotUi.runtime.readFailed == true
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

-- One slot's MSP_SET_ADJUSTMENT_RANGE payload, from its record, which it sanitises in place. It runs
-- when the slot's write is queued, after the page may have been left, so it reads nothing of the
-- page's state but that record, which nothing changes while a save runs.
local function buildSlotPayload(slotIndex, record)
  local adjRange = sanitizeAdjustmentRange(record)

  local enaStartStep = clamp((adjRange.enaRange.start - 1500) / 5, -125, 125)
  local enaEndStep = clamp((adjRange.enaRange["end"] - 1500) / 5, -125, 125)
  local adjRange1StartStep = clamp((adjRange.adjRange1.start - 1500) / 5, -125, 125)
  local adjRange1EndStep = clamp((adjRange.adjRange1["end"] - 1500) / 5, -125, 125)
  local adjRange2StartStep = clamp((adjRange.adjRange2.start - 1500) / 5, -125, 125)
  local adjRange2EndStep = clamp((adjRange.adjRange2["end"] - 1500) / 5, -125, 125)

  local minLo, minHi = toS16Bytes(adjRange.adjMin)
  local maxLo, maxHi = toS16Bytes(adjRange.adjMax)

  -- Save has checked every changed slot before the first write. The error is the backstop: the
  -- shared save ends on it as on a refused write. A slot without a function may lack a channel. The
  -- flight controller has no value for that, so 0 is sent; the record keeps the channel missing.
  local enaMissing = enaChannelNotSet(adjRange)
  local adjMissing = adjChannelNotSet(adjRange)
  if (enaMissing or adjMissing) and adjRange.adjFunction ~= 0 then
    error("slot " .. tostring(slotIndex) .. " has no channel")
  end

  return {
    slotIndex - 1,
    clamp(adjRange.adjFunction, 0, 255),
    enaMissing and 0 or adjRange.enaChannel,
    toS8Byte(enaStartStep),
    toS8Byte(enaEndStep),
    adjMissing and 0 or adjRange.adjChannel,
    toS8Byte(adjRange1StartStep),
    toS8Byte(adjRange1EndStep),
    toS8Byte(adjRange2StartStep),
    toS8Byte(adjRange2EndStep),
    minLo,
    minHi,
    maxLo,
    maxHi,
    clamp(adjRange.adjStep, 0, 255)
  }
end

-- The names of slots without a channel in one line: the first three, then "...".
local function channelNotSetMessage(i18n, names)
  local shown = table.concat(names, ", ", 1, math.min(#names, 3))
  if #names > 3 then shown = shown .. ", ..." end
  return shown .. ": " .. pageText(i18n, "msg_channel_not_set", "no channel yet. Pick a channel, or AUTO and then move the switch.")
end

-- The changed slots that may not be written because a channel is not set, named for the notice; nil
-- when there is none. A slot without a function does nothing and is left out.
local function refuseChannelNotSet(i18n)
  local names = nil
  for slot = 1, #ui.adjustmentRanges do
    local record = ui.adjustmentRanges[slot]
    local fnId = record.adjFunction or 0
    if ui.dirtySlots[slot] and fnId ~= 0 and (enaChannelNotSet(record) or adjChannelNotSet(record)) then
      names = names or {}
      names[#names + 1] = pageText(i18n, "range", "Range") .. " " .. tostring(slot) .. " - " .. getFunctionDisplayName(i18n, fnId)
      logf("info", "save refused: slot %s has no channel", slot)
    end
  end
  logf("trace", "channel check before the save: %s slot(s) without a channel", names and #names or 0)
  return names
end

local function saveAdjustments(i18n)
  local names = refuseChannelNotSet(i18n)
  if names then
    return false, channelNotSetMessage(i18n, names)
  end

  -- Each payload is built when the slot's write is queued -- one slot per call rather than every slot
  -- in this one, which on a full table would run into EdgeTX's instruction limit for a widget call.
  local steps = {}
  for i = 1, #ui.adjustmentRanges do
    if ui.dirtySlots[i] then
      local record = ui.adjustmentRanges[i]
      ui.missing[i] = { ena = enaChannelNotSet(record), adj = adjChannelNotSet(record) }
      steps[#steps + 1] = {
        label = "MSP_SET_ADJUSTMENT_RANGE",
        command = 53,
        buildPayload = function() return buildSlotPayload(i, record) end
      }
    end
  end
  if #steps == 0 then return true end
  return Reader.save(ui, RECORD, { steps = steps, reboot = false })
end

local lastEnaUs = nil
local lastValUs = nil
local lastPreviewText = nil

local function checkLiveUpdates()
  if not ui.slotLoaded[ui.selectedRangeIndex] then return end

  local adjRange = ui.adjustmentRanges[ui.selectedRangeIndex]
  if not adjRange then return end

  local slot = ui.selectedRangeIndex
  local needsRebuild = false
  local aux = liveAux()

  -- 1) Auto-detect Enable Channel
  local enaAutoState = ui.autoDetectEnaSlots[slot]
  if enaAutoState then
    -- Compared only within one run of answers: behind a gap the channels can stand elsewhere without a switch moved.
    if not aux then enaAutoState.baseline = nil end
    -- The answer that was there as AUTO was picked can be from before the switch stood still.
    for auxIdx = 0, aux and lastAnswer() ~= enaAutoState.picked and #aux - 1 or -1 do
      local us = aux[auxIdx + 1]
      if us then
        if not enaAutoState.baseline then enaAutoState.baseline = {} end
        if enaAutoState.baseline[auxIdx] == nil then
          enaAutoState.baseline[auxIdx] = us
        else
          local delta = math.abs(us - enaAutoState.baseline[auxIdx])
          if delta >= AUTODETECT_DELTA_US then
            adjRange.enaChannel = auxIdx
            ui.autoDetectEnaSlots[slot] = nil
            logf("debug", "slot %s enable channel takes aux index %s", slot, auxIdx)
            ui.dirtySlots[slot] = true
            ui.dirty = true
            needsRebuild = true
            break
          end
        end
      end
    end
  end

  -- 2) Auto-detect Value Channel
  local adjAutoState = ui.autoDetectAdjSlots[slot]
  if adjAutoState then
    -- Compared only within one run of answers: behind a gap the channels can stand elsewhere without a switch moved.
    if not aux then adjAutoState.baseline = nil end
    -- The answer that was there as AUTO was picked can be from before the switch stood still.
    for auxIdx = 0, aux and lastAnswer() ~= adjAutoState.picked and #aux - 1 or -1 do
      local us = aux[auxIdx + 1]
      if us then
        if not adjAutoState.baseline then adjAutoState.baseline = {} end
        if adjAutoState.baseline[auxIdx] == nil then
          adjAutoState.baseline[auxIdx] = us
        else
          local delta = math.abs(us - adjAutoState.baseline[auxIdx])
          if delta >= AUTODETECT_DELTA_US then
            adjRange.adjChannel = auxIdx
            ui.autoDetectAdjSlots[slot] = nil
            logf("debug", "slot %s value channel takes aux index %s", slot, auxIdx)
            ui.dirtySlots[slot] = true
            ui.dirty = true
            needsRebuild = true
            break
          end
        end
      end
    end
  end

  -- 3) Monitor live values
  local enaUs = nil
  if adjRange.enaChannel == 255 then
    enaUs = 1500
  else
    enaUs = auxUs(aux, adjRange.enaChannel)
  end

  local valUs = auxUs(aux, adjRange.adjChannel)

  local preview = calcPreview(adjRange, getAdjustmentType(adjRange), enaUs, valUs)
  local previewText = preview.text
  if preview.active then
    previewText = previewText .. "*"
  end

  if enaUs ~= lastEnaUs or valUs ~= lastValUs or previewText ~= lastPreviewText then
    -- What went away is taken off the page at once, and a small change is not drawn.
    local diffEna = (enaUs and lastEnaUs) and math.abs(enaUs - lastEnaUs) or 100
    local diffVal = (valUs and lastValUs) and math.abs(valUs - lastValUs) or 100
    if diffEna >= 15 or diffVal >= 15 or previewText ~= lastPreviewText then
      -- Asked for before it is noted: a pass stopped in between compares again, and nothing old stays drawn.
      if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
      lastEnaUs = enaUs
      lastValUs = valUs
      lastPreviewText = previewText
    end
  end

  if needsRebuild then
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end
end

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then
      return value / 100
    end
  end
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock()
  end
  return 0
end

local lastCheckTime = 0
function M.wakeup(ctx)
  ensureDeps()
  -- The API version decides which commands can answer the table, so nothing is asked for before it is
  -- known. An unanswered connect sequence is not an old flight controller.
  if not Reader or not Channels or not currentApiVersion() then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  readSlot()
  ui.runtime.channels = ui.runtime.channels or Channels.new()
  Channels.poll(ui.runtime.channels, M.canSave() and ui.slotLoaded[ui.selectedRangeIndex] == true)

  local now = nowSeconds()
  if now - lastCheckTime >= 0.15 then
    lastCheckTime = now
    checkLiveUpdates()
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

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  local loading, title = pageText(i18n, "loading", "Loading adjustment ranges..."), pageText(i18n, "title", "Adjustments")
  if not Reader or not Channels or not currentApiVersion() then
    ui.runtime.requestRebuild = requestRebuild
    return "loading", 0, loading
  end
  if ui.notice then
    return "notice", ui.notice.title, ui.notice.message, function()
      ui.notice = nil
      if ui.runtime and ui.runtime.requestRebuild then ui.runtime.requestRebuild() end
    end
  end
  local view, progress, text = Reader.view(ui, RECORD, requestRebuild, loading, title)
  if view then return view, progress, text end
  -- A slot that could not be read leaves the page up: another one can be picked, and the changes in the others saved.
  if not ui.slotLoaded[ui.selectedRangeIndex] and not slotFailed() then return "loading", 0, loading end
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit() return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token) end
  local displayTitle = getBaseTitle()
  local title = pageText(i18n, "title", displayTitle)
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  local activeCount = 0
  for i = 1, 42 do
    if (ui.adjustmentRanges[i] and ui.adjustmentRanges[i].adjFunction or 0) > 0 then
      activeCount = activeCount + 1
    end
  end
  local activeStr = pageText(i18n, "active_ranges", "Active ranges") .. ": " .. tostring(activeCount) .. " / 42"
  local activeColor = Palette.text
  if slotFailed() then
    activeStr = pageText(i18n, "read_failed", "Could not read the adjustments from the flight controller")
    activeColor = Palette.accent
  end

  local enaUs = nil
  -- With the model armed the page is drawn once and not asked again: nothing would take the value off it.
  local aux = not ctx.armed and liveAux() or nil
  local adjRange = ui.adjustmentRanges[ui.selectedRangeIndex]
  if adjRange then
    if adjRange.enaChannel == 255 then
      enaUs = 1500
    else
      enaUs = auxUs(aux, adjRange.enaChannel)
    end
  end
  local valUs = adjRange and auxUs(aux, adjRange.adjChannel) or nil
  local preview = adjRange and calcPreview(adjRange, getAdjustmentType(adjRange), enaUs, valUs) or {active = false, text = "-"}
  local previewText = preview.text
  if preview.active then
    previewText = previewText .. "*"
  end
  lastEnaUs, lastValUs, lastPreviewText = enaUs, valUs, previewText -- what stands on the page now
  local outputStr = pageText(i18n, "current_output", "Output") .. ": " .. previewText

  -- Status line row
  local statusRowH = 40
  children[#children + 1] = {
    type = "label",
    x = x + 10, y = cursorY + 10,
    text = activeStr,
    color = activeColor,
    font = SMLSIZE
  }

  if ui.dirty then
    local statusGap = 12
    local activeW, activeH = Controls.textSize(activeStr, SMLSIZE)
    local unsavedStr = pageText(i18n, "unsaved_changes", "Unsaved changes")
    local unsavedW, unsavedH = Controls.textSize(unsavedStr, SMLSIZE)
    local unsavedX = x + 10 + activeW + statusGap
    local unsavedY = cursorY + 10
    -- The Output label is right-aligned in the 170 px box at x + w - 180, so its text starts where
    -- its measured width says, not at the box's left edge.
    local outputW = Controls.textSize(outputStr, SMLSIZE)
    local unsavedRightX = x + w - 10 - math.min(outputW, 170) - statusGap
    if unsavedX + unsavedW > unsavedRightX then
      unsavedX = x + 10
      unsavedY = cursorY + 10 + activeH + 2
      statusRowH = math.max(statusRowH, 10 + activeH + 2 + unsavedH + 6)
    end
    children[#children + 1] = {
      type = "label",
      x = unsavedX, y = unsavedY,
      text = unsavedStr,
      color = Palette.accent,
      font = SMLSIZE
    }
  end

  children[#children + 1] = {
    type = "label",
    x = x + w - 180, y = cursorY + 10,
    w = 170,
    text = outputStr,
    color = Palette.accent,
    align = RIGHT,
    font = SMLSIZE
  }
  cursorY = cursorY + statusRowH
  children[#children + 1] = {
    type = "rectangle",
    x = x, y = cursorY,
    w = w, h = 1,
    color = Palette.border, filled = true
  }
  cursorY = cursorY + 8

  if not adjRange then return end

  -- 1) Active Range Dropdown
  local slotOptions = buildRangeSlotOptions(i18n)
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "range", "Range"),
    slotOptions,
    ui.selectedRangeIndex,
    function(val)
      if not canEdit() then return end
      ui.selectedRangeIndex = val
      -- Picked again, a slot that could not be read is asked for again.
      if slotFailed() then slotUi.slot = nil end
      readSlot()
      if visit.requestRebuild then visit.requestRebuild() end
    end,
    { helpText = pageText(i18n, "help_range",
      "The slot shown below, 1 to 42. Changes in the other slots are kept until Save.") }
  )

  -- Everything below is the selected slot's own record, so it is drawn only once that
  -- record has been read. Editing what a failed read left behind would write defaults to the
  -- flight controller on the next save.
  if not ui.slotLoaded[ui.selectedRangeIndex] then return end

  -- 2) Type Dropdown
  local typeOptions = {
    { label = pageText(i18n, "type_off", "OFF"), value = 0 },
    { label = pageText(i18n, "type_mapped", "MAPPED"), value = 1 },
    { label = pageText(i18n, "type_stepped", "STEPPED"), value = 2 }
  }
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "type", "Type"),
    typeOptions,
    getAdjustmentType(adjRange),
    function(val)
      if not canEdit() then return end
      ui.dirtySlots[ui.selectedRangeIndex] = true
      ui.dirty = true
      local prevType = getAdjustmentType(adjRange)
      if val == 0 then
        adjRange.adjFunction = 0
        adjRange.adjStep = 0
      elseif val == 1 then
        if adjRange.adjFunction == 0 then adjRange.adjFunction = 1 end
        adjRange.adjStep = 0
      else
        if adjRange.adjFunction == 0 then adjRange.adjFunction = 1 end
        if adjRange.adjStep == 0 then adjRange.adjStep = 1 end
      end
      adjRange = sanitizeAdjustmentRange(adjRange)
      ui.adjustmentRanges[ui.selectedRangeIndex] = adjRange
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    { helpText = pageText(i18n, "help_type",
      "OFF: the slot does nothing. MAPPED: the channel's position sets the value. STEPPED: two windows of the channel step the value down and up.") }
  )

  -- 3) Enable Channel Row (choice + live + set)
  local rowH = (Controls and Controls.ROW_H) or 64
  local controlY_offset = (Controls and Controls.controlY and Controls.controlY(0, rowH)) or math.floor((rowH - 32) / 2)
  local labelY_offset = (Controls and Controls.labelY and Controls.labelY(0, rowH)) or math.floor((rowH - 21) / 2)

  local enaRowY = cursorY
  local rightPadding = 10
  local gap = 6
  local labelW = math.floor(w * 0.32)
  local btnW = 60
  local liveW = 90
  local choiceW = w - labelW - btnW - liveW - rightPadding - 3 * gap

  local btnX = x + w - btnW - rightPadding
  local liveX = btnX - gap - liveW
  local choiceX = liveX - gap - choiceW

  children[#children + 1] = {
    type = "label",
    x = x + 10, y = enaRowY + labelY_offset,
    w = labelW - 10,
    text = pageText(i18n, "enable_channel", "Enable Channel"),
    color = Palette.text,
    font = SMLSIZE
  }

  local auxOptions = { "AUTO", "Always" }
  for i = 1, AUX_CHANNEL_COUNT do
    auxOptions[#auxOptions + 1] = "AUX " .. tostring(i)
  end

  local function getSelectedEnaIndex()
    if enaChannelNotSet(adjRange) then return 1 end
    if adjRange.enaChannel == 255 then return 2 end
    return adjRange.enaChannel + 3
  end

  children[#children + 1] = {
    type = "choice",
    x = choiceX, y = enaRowY + controlY_offset,
    w = choiceW,
    title = pageText(i18n, "enable_channel", "Enable Channel"),
    values = auxOptions,
    get = getSelectedEnaIndex,
    set = function(value)
      if not canEdit() then return end
      ui.dirtySlots[ui.selectedRangeIndex] = true
      ui.dirty = true
      local val = tonumber(value) or 2
      if val == 1 then
        adjRange.enaChannel = NO_CHANNEL
        ui.autoDetectEnaSlots[ui.selectedRangeIndex] = { baseline = nil, picked = lastAnswer() }
        Channels.hurry(ui.runtime.channels)
      elseif val == 2 then
        ui.autoDetectEnaSlots[ui.selectedRangeIndex] = nil
        adjRange.enaChannel = 255
        adjRange.enaRange.start = 1500
        adjRange.enaRange["end"] = 1500
      else
        ui.autoDetectEnaSlots[ui.selectedRangeIndex] = nil
        adjRange.enaChannel = clamp(val - 3, 0, AUX_CHANNEL_COUNT - 1)
      end
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  }

  local liveText_ena = "--"
  if ui.autoDetectEnaSlots[ui.selectedRangeIndex] then
    liveText_ena = "AUTO..."
  elseif adjRange.enaChannel == 255 then
    liveText_ena = pageText(i18n, "channel_always", "Always")
  else
    if enaUs then
      liveText_ena = tostring(enaUs) .. "us"
    end
  end

  children[#children + 1] = {
    type = "label",
    x = liveX, y = enaRowY + labelY_offset,
    w = liveW,
    text = liveText_ena,
    color = Palette.accent,
    align = CENTER,
    font = SMLSIZE
  }

  children[#children + 1] = {
    type = "button",
    x = btnX, y = enaRowY + controlY_offset,
    w = btnW,
    text = pageText(i18n, "set", "Set"),
    press = function()
      if not canEdit() then return end
      if adjRange.enaChannel == 255 then
        return
      end
      local us = getChannelUsForRangeSet(adjRange.enaChannel, ui.autoDetectEnaSlots, ui.selectedRangeIndex, i18n)
      if us then
        applyRangeSetFromChannel(pageText(i18n, "set_enable_range", "Set Enable Range"), adjRange.enaRange, us, ui.selectedRangeIndex, i18n, canEdit)
      end
    end,
    active = function()
      return adjRange.enaChannel ~= 255 and enaUs ~= nil
    end
  }

  children[#children + 1] = {
    type = "rectangle",
    x = x, y = enaRowY + rowH,
    w = w, h = 1,
    color = Palette.border, filled = true
  }
  cursorY = cursorY + rowH + 1

  -- 4) Enable Range Row
  local rangeRowY = cursorY
  local inputW = 100
  local inputGap = 10
  local inputEndX = x + w - inputW - rightPadding
  local inputStartX = inputEndX - inputW - inputGap

  children[#children + 1] = {
    type = "label",
    x = x + 10, y = rangeRowY + labelY_offset,
    w = inputStartX - x - 20,
    text = pageText(i18n, "enable_range", "Enable Range"),
    color = Palette.text,
    font = SMLSIZE
  }

  children[#children + 1] = {
    type = "numberEdit",
    x = inputStartX, y = rangeRowY + controlY_offset,
    w = inputW,
    min = math.floor(RANGE_MIN / RANGE_STEP),
    max = math.floor(RANGE_MAX / RANGE_STEP),
    get = function()
      return math.floor(adjRange.enaRange.start / RANGE_STEP)
    end,
    set = function(val)
      if not canEdit() then return end
      ui.dirtySlots[ui.selectedRangeIndex] = true
      ui.dirty = true
      setUsRangeStart(adjRange.enaRange, val * RANGE_STEP)
    end,
    display = function(val)
      return tostring(val * RANGE_STEP) .. "us"
    end,
    active = function()
      return adjRange.enaChannel ~= 255
    end
  }

  children[#children + 1] = {
    type = "numberEdit",
    x = inputEndX, y = rangeRowY + controlY_offset,
    w = inputW,
    min = math.floor(RANGE_MIN / RANGE_STEP),
    max = math.floor(RANGE_MAX / RANGE_STEP),
    get = function()
      return math.floor(adjRange.enaRange["end"] / RANGE_STEP)
    end,
    set = function(val)
      if not canEdit() then return end
      ui.dirtySlots[ui.selectedRangeIndex] = true
      ui.dirty = true
      setUsRangeEnd(adjRange.enaRange, val * RANGE_STEP)
    end,
    display = function(val)
      return tostring(val * RANGE_STEP) .. "us"
    end,
    active = function()
      return adjRange.enaChannel ~= 255
    end
  }

  children[#children + 1] = {
    type = "rectangle",
    x = x, y = rangeRowY + rowH,
    w = w, h = 1,
    color = Palette.border, filled = true
  }
  cursorY = cursorY + rowH + 1

  -- 5) Mapped/Stepped Fields
  local adjType = getAdjustmentType(adjRange)
  if adjType > 0 then
    -- Value Channel Row
    local valChRowY = cursorY
    local choiceW_val = w - labelW - liveW - rightPadding - 2 * gap
    local liveX_val = x + w - liveW - rightPadding
    local choiceX_val = liveX_val - gap - choiceW_val

    children[#children + 1] = {
      type = "label",
      x = x + 10, y = valChRowY + labelY_offset,
      w = labelW - 10,
      text = pageText(i18n, "value_channel", "Value Channel"),
      color = Palette.text,
      font = SMLSIZE
    }

    local adjAuxOptions = { "AUTO" }
    for i = 1, AUX_CHANNEL_COUNT do
      adjAuxOptions[#adjAuxOptions + 1] = "AUX " .. tostring(i)
    end

    children[#children + 1] = {
      type = "choice",
      x = choiceX_val, y = valChRowY + controlY_offset,
      w = choiceW_val,
      title = pageText(i18n, "value_channel", "Value Channel"),
      values = adjAuxOptions,
      get = function()
        if adjChannelNotSet(adjRange) then return 1 end
        return adjRange.adjChannel + 2
      end,
      set = function(value)
        if not canEdit() then return end
        ui.dirtySlots[ui.selectedRangeIndex] = true
        ui.dirty = true
        local val = tonumber(value) or 2
        if val == 1 then
          adjRange.adjChannel = NO_CHANNEL
          ui.autoDetectAdjSlots[ui.selectedRangeIndex] = { baseline = nil, picked = lastAnswer() }
          Channels.hurry(ui.runtime.channels)
        else
          ui.autoDetectAdjSlots[ui.selectedRangeIndex] = nil
          adjRange.adjChannel = clamp(val - 2, 0, AUX_CHANNEL_COUNT - 1)
        end
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    }

    local adjLiveText = "--"
    if ui.autoDetectAdjSlots[ui.selectedRangeIndex] then
      adjLiveText = "AUTO..."
    else
      if valUs then
        adjLiveText = tostring(valUs) .. "us"
      end
    end

    children[#children + 1] = {
      type = "label",
      x = liveX_val, y = valChRowY + labelY_offset,
      w = liveW,
      text = adjLiveText,
      color = Palette.accent,
      align = CENTER,
      font = SMLSIZE
    }

    children[#children + 1] = {
      type = "rectangle",
      x = x, y = valChRowY + rowH,
      w = w, h = 1,
      color = Palette.border, filled = true
    }
    cursorY = cursorY + rowH + 1

    -- If stepped type, show Step Size
    if adjType == 2 then
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "step_size", "Step Size"),
        {
          min = 0,
          max = 255,
          step = 1,
          get = function() return adjRange.adjStep or 0 end,
          set = function(val)
            if not canEdit() then return end
            ui.dirtySlots[ui.selectedRangeIndex] = true
            ui.dirty = true
            adjRange.adjStep = val
          end,
          display = function(v) return tostring(v) end,
          helpText = pageText(i18n, "help_step_size",
            "How far one step moves the value, 0 to 255. At 0 the slot becomes MAPPED.")
        }
      )
    end

    -- Adjust Range or Decrease Range Row
    local r1Label = (adjType == 2) and pageText(i18n, "decrease_range", "Decrease Range") or pageText(i18n, "adjust_range", "Adjust Range")
    local r1RowY = cursorY
    local btnX_r1 = x + w - btnW - rightPadding
    local r1EndX = btnX_r1 - gap - inputW
    local r1StartX = r1EndX - inputGap - inputW

    children[#children + 1] = {
      type = "label",
      x = x + 10, y = r1RowY + labelY_offset,
      w = r1StartX - x - 20,
      text = r1Label,
      color = Palette.text,
      font = SMLSIZE
    }

    children[#children + 1] = {
      type = "numberEdit",
      x = r1StartX, y = r1RowY + controlY_offset,
      w = inputW,
      min = math.floor(RANGE_MIN / RANGE_STEP),
      max = math.floor(RANGE_MAX / RANGE_STEP),
      get = function()
        return math.floor(adjRange.adjRange1.start / RANGE_STEP)
      end,
      set = function(val)
        if not canEdit() then return end
        ui.dirtySlots[ui.selectedRangeIndex] = true
        ui.dirty = true
        setUsRangeStart(adjRange.adjRange1, val * RANGE_STEP)
      end,
      display = function(val)
        return tostring(val * RANGE_STEP) .. "us"
      end
    }

    children[#children + 1] = {
      type = "numberEdit",
      x = r1EndX, y = r1RowY + controlY_offset,
      w = inputW,
      min = math.floor(RANGE_MIN / RANGE_STEP),
      max = math.floor(RANGE_MAX / RANGE_STEP),
      get = function()
        return math.floor(adjRange.adjRange1["end"] / RANGE_STEP)
      end,
      set = function(val)
        if not canEdit() then return end
        ui.dirtySlots[ui.selectedRangeIndex] = true
        ui.dirty = true
        setUsRangeEnd(adjRange.adjRange1, val * RANGE_STEP)
      end,
      display = function(val)
        return tostring(val * RANGE_STEP) .. "us"
      end
    }

    children[#children + 1] = {
      type = "button",
      x = btnX_r1, y = r1RowY + controlY_offset,
      w = btnW,
      text = pageText(i18n, "set", "Set"),
      press = function()
        if not canEdit() then return end
        local us = getChannelUsForRangeSet(adjRange.adjChannel, ui.autoDetectAdjSlots, ui.selectedRangeIndex, i18n)
        if us then
          applyRangeSetFromChannel(r1Label, adjRange.adjRange1, us, ui.selectedRangeIndex, i18n, canEdit)
        end
      end,
      active = function()
        return valUs ~= nil
      end
    }

    children[#children + 1] = {
      type = "rectangle",
      x = x, y = r1RowY + rowH,
      w = w, h = 1,
      color = Palette.border, filled = true
    }
    cursorY = cursorY + rowH + 1

    -- If stepped type, show Increase Range Row
    if adjType == 2 then
      local r2Label = pageText(i18n, "increase_range", "Increase Range")
      local r2RowY = cursorY

      children[#children + 1] = {
        type = "label",
        x = x + 10, y = r2RowY + labelY_offset,
        w = r1StartX - x - 20,
        text = r2Label,
        color = Palette.text,
        font = SMLSIZE
      }

      children[#children + 1] = {
        type = "numberEdit",
        x = r1StartX, y = r2RowY + controlY_offset,
        w = inputW,
        min = math.floor(RANGE_MIN / RANGE_STEP),
        max = math.floor(RANGE_MAX / RANGE_STEP),
        get = function()
          return math.floor(adjRange.adjRange2.start / RANGE_STEP)
        end,
        set = function(val)
          if not canEdit() then return end
          ui.dirtySlots[ui.selectedRangeIndex] = true
          ui.dirty = true
          setUsRangeStart(adjRange.adjRange2, val * RANGE_STEP)
        end,
        display = function(val)
          return tostring(val * RANGE_STEP) .. "us"
        end
      }

      children[#children + 1] = {
        type = "numberEdit",
        x = r1EndX, y = r2RowY + controlY_offset,
        w = inputW,
        min = math.floor(RANGE_MIN / RANGE_STEP),
        max = math.floor(RANGE_MAX / RANGE_STEP),
        get = function()
          return math.floor(adjRange.adjRange2["end"] / RANGE_STEP)
        end,
        set = function(val)
          if not canEdit() then return end
          ui.dirtySlots[ui.selectedRangeIndex] = true
          ui.dirty = true
          setUsRangeEnd(adjRange.adjRange2, val * RANGE_STEP)
        end,
        display = function(val)
          return tostring(val * RANGE_STEP) .. "us"
        end
      }

      children[#children + 1] = {
        type = "button",
        x = btnX_r1, y = r2RowY + controlY_offset,
        w = btnW,
        text = pageText(i18n, "set", "Set"),
        press = function()
          if not canEdit() then return end
          local us = getChannelUsForRangeSet(adjRange.adjChannel, ui.autoDetectAdjSlots, ui.selectedRangeIndex, i18n)
          if us then
            applyRangeSetFromChannel(r2Label, adjRange.adjRange2, us, ui.selectedRangeIndex, i18n, canEdit)
          end
        end,
        active = function()
          return valUs ~= nil
        end
      }

      children[#children + 1] = {
        type = "rectangle",
        x = x, y = r2RowY + rowH,
        w = w, h = 1,
        color = Palette.border, filled = true
      }
      cursorY = cursorY + rowH + 1
    end

    -- Function Dropdown
    local funcOptions = buildFunctionOptions()
    cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
      pageText(i18n, "function", "Function"),
      funcOptions,
      adjRange.adjFunction or 0,
      function(val)
        if not canEdit() then return end
        ui.dirtySlots[ui.selectedRangeIndex] = true
        ui.dirty = true
        adjRange.adjFunction = val
        adjRange = sanitizeAdjustmentRange(adjRange)
        ui.adjustmentRanges[ui.selectedRangeIndex] = adjRange
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end,
      { helpText = pageText(i18n, "help_function",
        "The parameter this slot changes. Only functions the connected flight controller knows are listed.") }
    )

    -- Value Range Row
    local valueCfg = getFunctionById(adjRange.adjFunction)
    local valMin = valueCfg and valueCfg.min or -32768
    local valMax = valueCfg and valueCfg.max or 32767

    local vRangeRowY = cursorY

    children[#children + 1] = {
      type = "label",
      x = x + 10, y = vRangeRowY + labelY_offset,
      w = inputStartX - x - 20,
      text = pageText(i18n, "value_range", "Value Range"),
      color = Palette.text,
      font = SMLSIZE
    }

    children[#children + 1] = {
      type = "numberEdit",
      x = inputStartX, y = vRangeRowY + controlY_offset,
      w = inputW,
      min = valMin,
      max = valMax,
      get = function()
        return adjRange.adjMin or 0
      end,
      set = function(val)
        if not canEdit() then return end
        ui.dirtySlots[ui.selectedRangeIndex] = true
        ui.dirty = true
        adjRange.adjMin = val
        if adjRange.adjMax < val then adjRange.adjMax = val end
      end,
      display = function(val)
        return tostring(val)
      end
    }

    children[#children + 1] = {
      type = "numberEdit",
      x = inputEndX, y = vRangeRowY + controlY_offset,
      w = inputW,
      min = valMin,
      max = valMax,
      get = function()
        return adjRange.adjMax or 100
      end,
      set = function(val)
        if not canEdit() then return end
        ui.dirtySlots[ui.selectedRangeIndex] = true
        ui.dirty = true
        adjRange.adjMax = val
        if adjRange.adjMin > val then adjRange.adjMin = val end
      end,
      display = function(val)
        return tostring(val)
      end
    }

    children[#children + 1] = {
      type = "rectangle",
      x = x, y = vRangeRowY + rowH,
      w = w, h = 1,
      color = Palette.border, filled = true
    }
    cursorY = cursorY + rowH + 1
  end
end

function M.onSave(ctx)
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return saveAdjustments(ctx and ctx.i18n)
end

function M.onReload()
  -- Reload discards every change, not only the one on screen: from API 12.09 it reads again only
  -- the selected slot, and a slot left marked would be written by the next Save.
  if Reader.reload(ui, RECORD) then ui.missing = {} end
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/controls/adjustments/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end


function M.onClose()
  if ui.runtime and ui.runtime.channels then Channels.stop(ui.runtime.channels) end
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Common = nil
  ConfirmDialog = nil
  Reader = nil
  Channels = nil
  slotUi.slot, slotUi.runtime, ui.missing = nil, {}, {}
  ApiVersion = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
