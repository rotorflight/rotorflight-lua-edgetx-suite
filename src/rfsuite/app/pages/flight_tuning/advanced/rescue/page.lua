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
local Rows = nil
local Common = nil
local t = nil
local Reader = nil
local RECORD = {
  key = "rescue_profile",
  pageId = "flight_tuning_advanced_rescue",
  profile = "pid",
  reads = { { api = "rescue_profile" } },
  show = function(ui, record)
    for key, value in pairs(record) do ui.config[key] = value end
    -- Keep the mode as read, separately from pending edits. A failed save does not replace the board's mode or the
    -- altitude-hold choice.
    ui.boardMode = tonumber(record.rescue_mode) or 0
    ui.altHold = ui.boardMode > 1
  end,
}

-- Reuse option tables; translated help is refreshed on every build.
local modeOptions = {}
local altHoldOptions = {}
local flipUpOptions = {}

local specCollective = { scale=10, min=0, max=1000, step=10, suffix="%", decimals=0 }
local specTime       = { scale=10, min=0, max=250, suffix="s", decimals=1 }
local specGain       = { scale=1, min=0, max=250, suffix="", decimals=0 }
local specRate       = { scale=1, min=5, max=1000, suffix="°/s", decimals=0 }
local specAccel      = { scale=1, min=0, max=10000, suffix="°/s^2", decimals=0 }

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
  if not t then t = Common and Common.pageT("flight_tuning_advanced_rescue") or nil end
  
  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "pid" })
    end
    if type(ui.runtime) ~= "table" then
      ui.runtime = {}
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

local function getBaseTitle()
  return pageText(nil, "title", "Rescue")
end

local function field(label, key, spec)
  local made = Rows.field(ui, label, key, spec)
  made.set = Reader.setter(ui, RECORD, made.set)
  return made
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading Rescue Settings"), getBaseTitle())
end

function M.build(ctx)
  if not Rows then Rows = loadModule("ui/field_rows.lua")(Controls) end
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n
  
  local title = getBaseTitle()
  -- The profile the values on screen were read from; a pending edit keeps it after a switch.
  local profile = Reader.profile(ui, RECORD)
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
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, modeLabel, modeVal, Reader.setter(ui, RECORD, function(nextBool)
    ui.config.rescue_mode = nextBool and (ui.altHold and 2 or 1) or 0
    ui.dirty = true
    if type(ui.runtime.requestRebuild) == "function" then
      ui.runtime.requestRebuild()
    end
  end), modeOptions)

  -- Altitude hold is offered only to a profile that already uses it, as in the Configurator;
  -- its own settings are not on this page.
  if modeVal and (ui.boardMode or 0) > 1 then
    local altHoldLabel = pageText(i18n, "alt_hold", "Altitude hold")
    altHoldOptions.helpText = pageText(i18n, "help_alt_hold", "Keeps altitude hold enabled; switching it off makes rescue climb instead.")
    altHoldOptions.helpTitle = altHoldLabel
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, altHoldLabel, ui.altHold == true, Reader.setter(ui, RECORD, function(nextBool)
      ui.altHold = nextBool == true
      ui.config.rescue_mode = ui.altHold and 2 or 1
      ui.dirty = true
    end), altHoldOptions)
  end

  if modeVal then
    -- 2) Flip to upright (Switch)
    local flipUpVal = (tonumber(ui.config.rescue_flip_mode) or 0) == 1
    local flipUpLabel = pageText(i18n, "flip_upright", "Flip to upright")
    flipUpOptions.helpText = pageText(i18n, "help_p2", "Flips upright if rescue is activated while inverted.")
    flipUpOptions.helpTitle = flipUpLabel
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, flipUpLabel, flipUpVal, Reader.setter(ui, RECORD, function(nextBool)
      ui.config.rescue_flip_mode = nextBool and 1 or 0
      ui.dirty = true
    end), flipUpOptions)

    local collectiveLabel = pageText(i18n, "collective", "Collective")
    local timeLabel = pageText(i18n, "time", "Time")
    local flipLabel = pageText(i18n, "flip", "Flip")

    Rows.appendAll(children, x, cursorY, w, {
      -- 3) Pull-up (Collective & Time)
      { name = pageText(i18n, "pull_up", "Pull-up"),
        left = field(collectiveLabel, "rescue_pull_up_collective", specCollective),
        right = field(timeLabel, "rescue_pull_up_time", specTime) },
      -- 4) Climb (Collective & Time)
      { name = pageText(i18n, "climb", "Climb"),
        left = field(collectiveLabel, "rescue_climb_collective", specCollective),
        right = field(timeLabel, "rescue_climb_time", specTime) },
      -- 5) Hover (Collective)
      { name = pageText(i18n, "hover", "Hover"),
        left = field(collectiveLabel, "rescue_hover_collective", specCollective) },
      -- 6) Flip (Fail time & Exit time)
      { name = flipLabel,
        left = field(pageText(i18n, "fail_time", "Fail time"), "rescue_flip_time", specTime),
        right = field(pageText(i18n, "exit_time", "Exit time"), "rescue_exit_time", specTime) },
      -- 7) Gains (Level & Flip)
      { name = pageText(i18n, "gains", "Gains"),
        left = field(pageText(i18n, "level_gain", "Level"), "rescue_level_gain", specGain),
        right = field(flipLabel, "rescue_flip_gain", specGain) },
      -- 8) Dynamics (Rate & Accel)
      { name = pageText(i18n, "dynamics", "Dynamics"),
        left = field(pageText(i18n, "rate", "Rate"), "rescue_max_setpoint_rate", specRate),
        right = field(pageText(i18n, "accel", "Accel"), "rescue_max_setpoint_accel", specAccel) }
    })
  end
end

-- The write carries no profile index: the board stores the record in whichever profile is active
-- when it arrives. A profile switch after the read therefore refuses Save until the page has read
-- the active profile; the second value is the reason the host shows.
function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave(ctx)
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  return Reader.saveRecord(ui, RECORD)
end

function M.onReload()
  if not Reader then return false end
  Reader.reload(ui, RECORD)
  return true
end


function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  else ui.runtime = nil end
  Controls = nil
  Rows = nil
  Common = nil
  Reader = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
