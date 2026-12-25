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
local t = nil

local MODE_LOGIC_OPTIONS = {"OR", "AND"}
-- Rotorflight firmware limit: MAX_SUPPORTED_RC_CHANNEL_COUNT (18) - CONTROL_CHANNEL_COUNT (5) = 13 (AUX 1..13, indices 0..12)
local AUX_CHANNEL_COUNT = 13
-- Both mode range replies enumerate MAX_MODE_ACTIVATION_CONDITION_COUNT (pg/modes.h).
local MODE_SLOT_COUNT = 20
-- The channel of a range whose AUTO was picked and no switch moved yet. It is no byte, so it can
-- never be sent, and it is not 255, which an enable channel uses for "Always".
local NO_CHANNEL = -1
local RANGE_MIN = 875
local RANGE_MAX = 2125
local RANGE_STEP = 5
local RANGE_SNAP_DELTA_US = 50

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  boxNames = {},
  boxIds = {},
  modeRanges = {},
  modeRangesExtra = {},
  modes = {},
  selectedModeIndex = 1,
  -- slot -> the switch positions a range waiting for its switch compares with. It says only who
  -- listens; that a channel is missing stands in the range.
  autoDetectSlots = {},
  -- slot -> true for every range edited since the last read or save; Save writes only these
  dirtySlots = {},
  runtime = {}
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not Channels then Channels = (_G.rfsuite.require or loadModule)("lib/fc_channels.lua") end
  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if not t then t = Common and Common.pageT("setup_modes") or nil end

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
    pcall(Log.emitf, "rfsuite.modes", level, fmt, ...)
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

local function quantizeUs(value)
  return clamp(math.floor((value + (RANGE_STEP / 2)) / RANGE_STEP) * RANGE_STEP, RANGE_MIN, RANGE_MAX)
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

local function buildAuxOptions(i18n)
  local options = { "AUTO" }
  for i = 1, AUX_CHANNEL_COUNT do
    options[#options + 1] = "AUX " .. tostring(i)
  end
  return options
end

local function buildModesFromRaw()
  ui.modes = {}
  local idToModeIndex = {}

  local count = math.max(#ui.boxIds, #ui.boxNames)
  if count == 0 and #ui.modeRanges > 0 then
    local seen = {}
    for i = 1, #ui.modeRanges do
      local id = ui.modeRanges[i] and ui.modeRanges[i].id
      if id and id > 0 and not seen[id] then
        seen[id] = true
        ui.boxIds[#ui.boxIds + 1] = id
      end
    end
    table.sort(ui.boxIds)
    count = #ui.boxIds
  end

  for i = 1, count do
    local id = ui.boxIds[i]
    if id == nil then id = i - 1 end
    local name = ui.boxNames[i]
    if not name or name == "" then name = "Mode " .. tostring(id) end

    ui.modes[i] = {
      id = id,
      name = name,
      ranges = {}
    }
    idToModeIndex[id] = i
  end

  for slot = 1, #ui.modeRanges do
    local range = ui.modeRanges[slot]
    local extra = ui.modeRangesExtra[slot] or {id = 0, modeLogic = 0, linkedTo = 0}
    local modeIndex = idToModeIndex[range.id]

    if modeIndex and (extra.linkedTo or 0) == 0 and range.range and (range.range.start or 0) < (range.range["end"] or 0) then
      ui.modes[modeIndex].ranges[#ui.modes[modeIndex].ranges + 1] = {
        slot = slot,
        auxChannelIndex = range.auxChannelIndex or 0,
        range = {
          start = clamp(range.range.start or RANGE_MIN, RANGE_MIN, RANGE_MAX),
          ["end"] = clamp(range.range["end"] or RANGE_MAX, RANGE_MIN, RANGE_MAX)
        },
        modeLogic = extra.modeLogic or 0
      }
    end
  end

  ui.selectedModeIndex = clamp(ui.selectedModeIndex, 1, math.max(#ui.modes, 1))
end

local RECORD = {
  key = "setup_modes",
  pageId = "setup_controls_modes",
  reads = { { api = "boxids" }, { api = "boxnames" }, { api = "mode_ranges" }, { api = "mode_ranges_extra" } },
  apply = function(_, records)
    local ranges, extra = records.mode_ranges.mode_ranges, records.mode_ranges_extra.mode_ranges_extra
    if #ranges ~= MODE_SLOT_COUNT or #extra ~= MODE_SLOT_COUNT then return false end
    return { boxIds = records.boxids.box_ids, boxNames = records.boxnames.box_names, modeRanges = ranges, modeRangesExtra = extra }
  end,
  show = function(ui, record)
    ui.boxIds, ui.boxNames, ui.modeRanges, ui.modeRangesExtra = record.boxIds, record.boxNames, record.modeRanges, record.modeRangesExtra
    ui.dirtySlots, ui.autoDetectSlots = {}, {}
    buildModesFromRaw()
  end
}

local function canEdit(visit, token)
  return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
end

-- What the pilot reads a range as, "ARM Range 2", counted as the page lists it.
local function rangeName(slot, i18n)
  for m = 1, #ui.modes do
    for i = 1, #ui.modes[m].ranges do
      if ui.modes[m].ranges[i].slot == slot then
        return ui.modes[m].name .. " " .. pageText(i18n, "range", "Range") .. " " .. tostring(i)
      end
    end
  end
  return pageText(i18n, "mode", "Mode") .. " " .. tostring(ui.modeRanges[slot] and ui.modeRanges[slot].id)
end

-- The names of ranges without a channel in one line: the first three, then "...".
local function channelNotSetMessage(i18n, names)
  local shown = table.concat(names, ", ", 1, math.min(#names, 3))
  if #names > 3 then shown = shown .. ", ..." end
  return shown .. ": " .. pageText(i18n, "msg_channel_not_set", "no channel yet. Pick a channel, or AUTO and then move the switch.")
end

local function removeRangeSlot(slot)
  if not slot then return end

  ui.modeRanges[slot] = {
    id = 0,
    auxChannelIndex = 0,
    range = { start = 900, ["end"] = 900 }
  }
  ui.modeRangesExtra[slot] = {
    id = 0,
    modeLogic = 0,
    linkedTo = 0
  }
  ui.autoDetectSlots[slot] = nil

  ui.dirtySlots[slot] = true
  ui.dirty = true
  buildModesFromRaw()
  if type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.requestRebuild()
  end
end

local function onPressSetRange(slot, rawRange, i18n, editable)
  if ui.autoDetectSlots[slot] then
    ui.notice = {
      title = pageText(i18n, "title", "Modes"),
      message = pageText(i18n, "msg_auto_detect_lock_first", "Auto-detect is active for this row. Toggle to lock AUX first.")
    }
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
    return
  end

  local us = auxUs(liveAux(), rawRange.auxChannelIndex)
  if not us then
    ui.notice = {
      title = pageText(i18n, "title", "Modes"),
      message = pageText(i18n, "msg_live_channel_unavailable", "No value from the flight controller yet. Set needs one.")
    }
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
    return
  end

  local targetStart = quantizeUs(us - RANGE_SNAP_DELTA_US)
  local targetEnd = quantizeUs(us + RANGE_SNAP_DELTA_US)
  if targetStart > targetEnd then
    local mid = quantizeUs(us)
    targetStart = mid
    targetEnd = mid
  end

  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if ConfirmDialog and type(ConfirmDialog.show) == "function" then
    ConfirmDialog.show({
      title = pageText(i18n, "set_range_title", "Set Range"),
      message = pageText(i18n, "msg_use_current", "Use current value") .. " " .. tostring(us) .. "us?\n\n" ..
                pageText(i18n, "min_label", "Min") .. ": " .. tostring(targetStart) .. "us\n" ..
                pageText(i18n, "max_label", "Max") .. ": " .. tostring(targetEnd) .. "us",
      onConfirm = function()
        if not editable() then return end
        ui.dirtySlots[slot] = true
        ui.dirty = true
        rawRange.range.start = targetStart
        rawRange.range["end"] = targetEnd
        if type(ui.runtime.requestRebuild) == "function" then
          ui.runtime.requestRebuild()
        end
      end
    })
  end
end

local function addRangeToSelectedMode(i18n)
  local mode = ui.modes[ui.selectedModeIndex]
  if not mode then return end

  local freeSlot = nil
  for i = 1, #ui.modeRanges do
    local range = ui.modeRanges[i]
    if (range.id or 0) == 0 and range.range and (range.range.start or 0) >= (range.range["end"] or 0) then
      freeSlot = i
      break
    end
  end

  if not freeSlot then
    ui.notice = {
      title = pageText(i18n, "title", "Modes"),
      message = pageText(i18n, "msg_no_free_slots", "No free mode slots remain. Delete an existing range first.")
    }
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
    return
  end

  ui.modeRanges[freeSlot] = {
    id = mode.id,
    auxChannelIndex = 0,
    range = { start = 1300, ["end"] = 1700 }
  }
  ui.modeRangesExtra[freeSlot] = {
    id = mode.id,
    modeLogic = 0,
    linkedTo = 0
  }

  -- The new range does not inherit the waiting of the one that had the slot before.
  ui.autoDetectSlots[freeSlot] = nil
  ui.dirtySlots[freeSlot] = true
  ui.dirty = true
  buildModesFromRaw()
  if type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.requestRebuild()
  end
end

-- What stands on the page for a slot.
local lastLiveValues = {}
local lastInRangeStates = {}

local function appendRangeRow(children, x, y, w, rangeIndex, modeRange, i18n, aux)
  local slot = modeRange.slot
  local rawRange = slot and ui.modeRanges[slot] or nil
  local rawExtra = slot and ui.modeRangesExtra[slot] or nil
  if not rawRange or not rawExtra or not rawRange.range then return 0 end
  local visit = ui.runtime
  local read = visit.readToken
  local function editable()
    return canEdit(visit, read) and ui.modeRanges[slot] == rawRange and ui.modeRangesExtra[slot] == rawExtra
  end

  local singleRowH = (Controls and Controls.ROW_H) or 64
  local labelY1 = (Controls and Controls.labelY and Controls.labelY(y, singleRowH)) or (y + math.floor((singleRowH - 21) / 2))
  local controlY1 = (Controls and Controls.controlY and Controls.controlY(y, singleRowH)) or (y + math.floor((singleRowH - 32) / 2))
  local rightPadding = 10
  local gap = 6

  -- Line 1: "Range X", Live Value, "Set" Button
  local wSet = 60
  local xSet = x + w - wSet - rightPadding
  local wLive = 120
  local xLive = xSet - gap - wLive

  -- Range Label
  children[#children + 1] = {
    type = "label",
    x = x + 10, y = labelY1,
    text = pageText(i18n, "range", "Range") .. " " .. tostring(rangeIndex),
    color = Palette.text,
    font = MIDSIZE
  }

  -- Live Value Label
  local liveText = "--"
  local us = nil
  if ui.autoDetectSlots[slot] then
    liveText = "AUTO..."
  else
    us = auxUs(aux, rawRange.auxChannelIndex)
    if us then
      liveText = tostring(us) .. "us"
      if Channels.inRange(us, rawRange.range) then liveText = liveText .. " *" end
    end
    lastLiveValues[slot], lastInRangeStates[slot] = us, Channels.inRange(us, rawRange.range)
  end

  children[#children + 1] = {
    type = "label",
    x = xLive, y = labelY1,
    w = wLive,
    text = liveText,
    color = Palette.accent,
    align = RIGHT,
    font = SMLSIZE
  }

  -- Set button
  children[#children + 1] = {
    type = "button",
    x = xSet, y = controlY1,
    w = wSet,
    text = pageText(i18n, "set", "Set"),
    press = function()
      if editable() then onPressSetRange(slot, rawRange, i18n, editable) end
    end,
    active = function() return us ~= nil end
  }

  -- Line 2: Dropdowns, numeric fields and delete
  local wDel = 36
  local wAvailable = w - 80
  local wAux = math.floor(wAvailable * 0.28)
  local wLogic = math.floor(wAvailable * 0.18)
  local wNum = math.floor(wAvailable * 0.27)

  local xDel = x + w - wDel - rightPadding
  local xEnd = xDel - gap - wNum
  local xStart = xEnd - gap - wNum
  local xLogic = xStart - gap - wLogic
  local xAux = xLogic - gap - wAux

  local line2Y = y + singleRowH
  local controlY2 = (Controls and Controls.controlY and Controls.controlY(line2Y, singleRowH)) or (line2Y + math.floor((singleRowH - 32) / 2))

  -- AUX Choice
  local auxOptions = buildAuxOptions(i18n)

  children[#children + 1] = {
    type = "choice",
    x = xAux, y = controlY2,
    w = wAux,
    title = pageText(i18n, "mode", "Mode"),
    values = auxOptions,
    get = function()
      if not isAuxIndex(rawRange.auxChannelIndex) then return 1 end
      return rawRange.auxChannelIndex + 2
    end,
    set = function(value)
      if not editable() then return end
      ui.dirtySlots[slot] = true
      ui.dirty = true
      local val = tonumber(value) or 2
      if val == 1 then
        rawRange.auxChannelIndex = NO_CHANNEL
        ui.autoDetectSlots[slot] = { baseline = nil, picked = lastAnswer() }
        Channels.hurry(ui.runtime.channels)
      else
        ui.autoDetectSlots[slot] = nil
        rawRange.auxChannelIndex = clamp(val - 2, 0, AUX_CHANNEL_COUNT - 1)
      end
      -- The live value is drawn with the page: it starts or stops to read "AUTO...".
      if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
    end
  }

  -- Logic Choice (OR/AND)
  local logicValues = { "OR", "AND" }
  children[#children + 1] = {
    type = "choice",
    x = xLogic, y = controlY2,
    w = wLogic,
    title = pageText(i18n, "mode", "Mode"),
    values = logicValues,
    get = function()
      return clamp((rawExtra.modeLogic or 0) + 1, 1, 2)
    end,
    set = function(value)
      if not editable() then return end
      ui.dirtySlots[slot] = true
      ui.dirty = true
      local val = tonumber(value) or 1
      rawExtra.modeLogic = clamp(val - 1, 0, 1)
    end
  }

  -- Start value field
  children[#children + 1] = {
    type = "numberEdit",
    x = xStart, y = controlY2,
    w = wNum,
    min = math.floor(RANGE_MIN / RANGE_STEP),
    max = math.floor(RANGE_MAX / RANGE_STEP),
    get = function()
      local current = tonumber(rawRange.range.start) or RANGE_MIN
      return math.floor(current / RANGE_STEP)
    end,
    set = function(val)
      if not editable() then return end
      ui.dirtySlots[slot] = true
      ui.dirty = true
      local nextVal = (tonumber(val) or math.floor(RANGE_MIN / RANGE_STEP)) * RANGE_STEP
      rawRange.range.start = clamp(nextVal, RANGE_MIN, RANGE_MAX)
      if rawRange.range["end"] < rawRange.range.start then
        rawRange.range["end"] = rawRange.range.start
      end
    end,
    display = function(val)
      local shown = (tonumber(val) or math.floor(RANGE_MIN / RANGE_STEP)) * RANGE_STEP
      return tostring(shown) .. "us"
    end
  }

  -- End value field
  children[#children + 1] = {
    type = "numberEdit",
    x = xEnd, y = controlY2,
    w = wNum,
    min = math.floor(RANGE_MIN / RANGE_STEP),
    max = math.floor(RANGE_MAX / RANGE_STEP),
    get = function()
      local current = tonumber(rawRange.range["end"]) or RANGE_MAX
      return math.floor(current / RANGE_STEP)
    end,
    set = function(val)
      if not editable() then return end
      ui.dirtySlots[slot] = true
      ui.dirty = true
      local nextVal = (tonumber(val) or math.floor(RANGE_MAX / RANGE_STEP)) * RANGE_STEP
      rawRange.range["end"] = clamp(nextVal, RANGE_MIN, RANGE_MAX)
      if rawRange.range.start > rawRange.range["end"] then
        rawRange.range.start = rawRange.range["end"]
      end
    end,
    display = function(val)
      local shown = (tonumber(val) or math.floor(RANGE_MAX / RANGE_STEP)) * RANGE_STEP
      return tostring(shown) .. "us"
    end
  }

  -- Delete button
  children[#children + 1] = {
    type = "button",
    x = xDel, y = controlY2,
    w = wDel,
    text = "X",
    press = function()
      if editable() then removeRangeSlot(slot) end
    end
  }

  -- Row divider
  children[#children + 1] = {
    type = "rectangle",
    x = x, y = line2Y + singleRowH,
    w = w, h = 1,
    color = Palette.border, filled = true
  }

  return (singleRowH * 2) + 1
end

local function getBaseTitle()
  return "Modes"
end

-- The changed ranges in use that have no channel, named for the notice; nil when there is none. It
-- reads the records the write is built from, all of them before the first one is sent. A range with
-- an empty window is left out: the flight controller does not use it.
local function refuseChannelNotSet(i18n)
  local names = nil
  for slot = 1, #ui.modeRanges do
    local range = ui.modeRanges[slot]
    if ui.dirtySlots[slot] and not isAuxIndex(range.auxChannelIndex) and range.range.start < range.range["end"] then
      names = names or {}
      names[#names + 1] = rangeName(slot, i18n)
      logf("info", "save refused: mode %s slot %s has no channel", range.id, slot)
    end
  end
  logf("trace", "channel check before the save: %s range(s) without a channel", names and #names or 0)
  return names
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

local function saveModes(i18n)
  local names = refuseChannelNotSet(i18n)
  if names then
    return false, channelNotSetMessage(i18n, names)
  end

  -- Only the ranges edited since the last read or save are written: each MSP_SET_MODE_RANGE makes
  -- the flight controller re-initialise its mode conditions, and a range written back unedited is
  -- still clamped on the way out. With nothing edited, nothing is sent and EEPROM is not written.
  --
  -- Everything that goes out is put together now, as Save was pressed. The page can be left while the
  -- writes are on their way, and one opened again holds other records.
  local steps = {}
  for slot = 1, #ui.modeRanges do
    if ui.dirtySlots[slot] then
      local range = ui.modeRanges[slot]
      local extra = ui.modeRangesExtra[slot] or {}
      steps[#steps + 1] = {command = 35, label = "MSP_SET_MODE_RANGE", payload = {
        slot - 1,
        clamp(range.id or 0, 0, 255),
        -- Only a range with an empty window gets here without a channel: the rest was refused above.
        isAuxIndex(range.auxChannelIndex) and range.auxChannelIndex or 0,
        toS8Byte(clamp((range.range.start - 1500) / 5, -125, 125)),
        toS8Byte(clamp((range.range["end"] - 1500) / 5, -125, 125)),
        clamp(extra.modeLogic or 0, 0, 1),
        clamp(extra.linkedTo or 0, 0, 255)
      }}
    end
  end
  if #steps == 0 then
    return true
  end

  local Block = (_G.rfsuite.require or loadModule)("lib/settings_core/arming_block.lua")
  if not Block then return false, "msp_runtime_unavailable" end
  return Reader.save(ui, RECORD, { steps = Block.around(steps), reboot = false, strictStepDeadline = true })
end

local function checkLiveUpdates()
  local selectedMode = ui.modes[ui.selectedModeIndex]
  local ranges = selectedMode and selectedMode.ranges or {}
  local needsRebuild = false
  local aux = liveAux()

  for i = 1, #ranges do
    local range = ranges[i]
    local slot = range.slot
    local rawRange = ui.modeRanges[slot]
    if rawRange then
      local autoState = ui.autoDetectSlots[slot]
      if autoState then
        -- Compared only within one run of answers: behind a gap the channels can stand elsewhere without a switch moved.
        if not aux then autoState.baseline = nil end
        -- The answer that was there as AUTO was picked can be from before the switch stood still.
        for auxIdx = 0, aux and lastAnswer() ~= autoState.picked and #aux - 1 or -1 do
          local us = aux[auxIdx + 1]
          if not autoState.baseline then autoState.baseline = {} end
          if autoState.baseline[auxIdx] == nil then
            autoState.baseline[auxIdx] = us
          elseif math.abs(us - autoState.baseline[auxIdx]) >= 120 then
            rawRange.auxChannelIndex = auxIdx
            ui.autoDetectSlots[slot] = nil
            logf("debug", "slot %s takes aux index %s", slot, auxIdx)
            ui.dirtySlots[slot] = true
            ui.dirty = true
            needsRebuild = true
            break
          end
        end
      else
        -- What went away is taken off the page at once, and a small change is not drawn.
        local us, lastUs = auxUs(aux, rawRange.auxChannelIndex), lastLiveValues[slot]
        local inRange = Channels.inRange(us, rawRange.range)
        if (us == nil) ~= (lastUs == nil) or us and math.abs(us - lastUs) >= 15 or inRange ~= lastInRangeStates[slot] then
          -- Asked for before it is noted: a pass stopped in between compares again, and nothing old stays drawn.
          if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
          lastLiveValues[slot], lastInRangeStates[slot] = us, inRange
        end
      end
    end
  end

  if needsRebuild then
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end
end

local lastCheckTime = 0
function M.wakeup(ctx)
  ensureDeps()
  if not Reader or not Channels then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  ui.runtime.channels = ui.runtime.channels or Channels.new()
  Channels.poll(ui.runtime.channels, M.canSave())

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
  if not Reader or not Channels then return "loading", 0 end
  if ui.notice then
    return "notice", ui.notice.title, ui.notice.message, function()
      ui.notice = nil
      if ui.runtime and ui.runtime.requestRebuild then ui.runtime.requestRebuild() end
    end
  end
  -- A table of another size is not one this page can show, and nothing of it is written back.
  if ui.runtime.nothingToSave then return "failed", nil, pageText(i18n, "title", "Modes") end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading mode data..."), pageText(i18n, "title", "Modes"))
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local displayTitle = getBaseTitle()
  local title = pageText(i18n, "title", displayTitle)
  if type(ctx.syncHeaderTitle) == "function" then
    ctx.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  cursorY = cursorY + 10

  -- Mode select
  local modeOptions = {}
  for i = 1, #ui.modes do
    modeOptions[i] = { value = i, label = ui.modes[i].name }
  end
  if #modeOptions == 0 then
    modeOptions[1] = { value = 1, label = pageText(i18n, "no_modes", "No modes") }
  end

  local visit = ui.runtime
  local read = visit.readToken
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    pageText(i18n, "mode", "Mode"),
    modeOptions,
    ui.selectedModeIndex,
    function(newVal)
      if not canEdit(visit, read) then return end
      ui.selectedModeIndex = newVal
      buildModesFromRaw()
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    { helpText = pageText(i18n, "help_mode",
      "The flight mode whose ranges are listed below. A range counts while its AUX channel is inside the window.") }
  )

  local selectedMode = ui.modes[ui.selectedModeIndex]
  local ranges = selectedMode and selectedMode.ranges or {}

  -- Action bar
  local rightPadding = 10
  local buttonW = math.floor(w * 0.24)
  local rowH = (Controls and Controls.ROW_H) or 64
  local labelY = (Controls and Controls.labelY and Controls.labelY(cursorY, rowH)) or (cursorY + math.floor((rowH - 21) / 2))
  local btnY = (Controls and Controls.controlY and Controls.controlY(cursorY, rowH)) or (cursorY + math.floor((rowH - 32) / 2))

  local activeStr = pageText(i18n, "active_ranges", "Active ranges") .. ": " .. tostring(#ranges) .. " / " .. tostring(#ui.modeRanges)
  children[#children + 1] = {
    type = "label",
    x = x + 10, y = labelY,
    text = activeStr,
    color = Palette.text,
    font = SMLSIZE
  }

  if ui.dirty then
    children[#children + 1] = {
      type = "label",
      -- Behind the measured text before it: from a fixed place the German one ran under "+ Add" at 480 px.
      x = x + 10 + Controls.textSize(activeStr, SMLSIZE) + 12, y = labelY,
      text = pageText(i18n, "unsaved_changes", "Unsaved changes"),
      color = Palette.accent,
      font = SMLSIZE
    }
  end

  children[#children + 1] = {
    type = "button",
    x = x + w - buttonW - rightPadding, y = btnY,
    w = buttonW,
    text = "+ Add",
    press = function()
      if canEdit(visit, read) then addRangeToSelectedMode(i18n) end
    end
  }

  children[#children + 1] = {
    type = "rectangle",
    x = x, y = cursorY + rowH,
    w = w, h = 1,
    color = Palette.border, filled = true
  }
  cursorY = cursorY + rowH + 1

  if #ranges == 0 then
    children[#children + 1] = {
      type = "label",
      x = x + 10, y = (Controls and Controls.labelY and Controls.labelY(cursorY, rowH)) or (cursorY + math.floor((rowH - 21) / 2)),
      text = pageText(i18n, "no_ranges", "No ranges configured for this mode."),
      color = Palette.text,
      font = SMLSIZE
    }
    return
  end

  -- With the model armed the page is drawn once and not asked again: nothing would take the value off it.
  local aux = not ctx.armed and liveAux() or nil
  for i = 1, #ranges do
    cursorY = cursorY + appendRangeRow(children, x, cursorY, w, i, ranges[i], i18n, aux)
  end
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave(ctx)
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return saveModes(ctx and ctx.i18n)
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/controls/modes/help.lua")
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
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
