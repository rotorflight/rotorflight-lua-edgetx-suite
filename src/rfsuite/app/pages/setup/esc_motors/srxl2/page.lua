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
local Log = nil
local Reader = nil
local t = nil

local LOG_TAG = "rfsuite.srxl2_esc"

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  -- What the board answered. `throttle_rate_hz` is never edited: it goes back unchanged.
  config = {},
  runtime = {}
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_esc_motors") or nil end
  if Log == nil then Log = (_G.rfsuite and _G.rfsuite.require or loadModule)("lib/log.lua") or false end
  if type(ui.runtime) ~= "table" then ui.runtime = {} end
end

-- Formats only when the level passes (Log.emitf), so the lines cost nothing at the default level.
local function logf(level, fmt, ...)
  if Log and type(Log.emitf) == "function" then Log.emitf(LOG_TAG, level, fmt, ...) end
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

local function requestRebuild()
  if ui.runtime and type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
end

-- The firmware numbers SRXL2 channels from 1: motor 1 is always channel 1, and motor 2 takes
-- 0 (off) or 2..32; it repairs any other value to 0. The row therefore runs over 1..32 with its
-- lowest step standing for Off, so stepping from Off lands on 2 and back without a value the
-- firmware would read as off showing a number.
local MOTOR2_FIRST, MOTOR2_LAST = 2, 32
local MOTOR2_OFF_STEP = MOTOR2_FIRST - 1

local function motor2Step(channel)
  local n = tonumber(channel) or 0
  if n >= MOTOR2_FIRST and n <= MOTOR2_LAST then return n end
  return MOTOR2_OFF_STEP
end

-- A firmware without the message, or built without the SRXL2 ESC driver, answers it with an error: then the page says so.
-- A timeout, or a reply that cannot be decoded, says nothing about the firmware and is shown as a failed read.
local RECORD = {
  key = "setup_esc_motors_srxl2",
  pageId = "setup_esc_motors_srxl2",
  reads = { { api = "srxl2_esc_config", refused = "unsupported" } },
  apply = function(_, records)
    local config = records.srxl2_esc_config
    if config == "unsupported" then return false, config end
    if config.motor2_channel ~= 0 and motor2Step(config.motor2_channel) == MOTOR2_OFF_STEP then
      logf("warn", "read: motor2_channel=%s is outside 2..32, so off; shown as Off", tostring(config.motor2_channel))
    end
    return config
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

-- Off below `first` (default 1), the number from there on.
local function offOrNumber(offText, first)
  first = first or 1
  return function(value)
    local n = tonumber(value) or 0
    if n < first then return offText end
    return tostring(math.floor(n))
  end
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_srxl2", "Loading SRXL2 ESC settings..."), pageText(i18n, "title_srxl2", "SRXL2 ESC"))
end

function M.build(ctx)
  if not Common or not Controls then return end
  local children = ctx.children
  local x, y, w, h = ctx.x, ctx.y, ctx.w, ctx.h
  local i18n = ctx.i18n

  local title = pageText(i18n, "title_srxl2", "SRXL2 ESC")

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  if ui.runtime.nothingToSave then
    cursorY = cursorY + 10
    children[#children + 1] = {
      type = "label",
      x = x + 10, y = cursorY, w = w - 20,
      text = pageText(i18n, "srxl2_unsupported",
        "This flight controller firmware does not offer the SRXL2 ESC settings."),
      color = Palette.text,
      font = SMLSIZE
    }
    return
  end

  local config, visit, token = ui.config, ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end

  -- A row's ? opens its line in the tool's help view, titled with the row's label.
  local openHelp = ctx.openHelp
  local function onRowHelp(text, label)
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, label) end
  end
  local offText = pageText(i18n, "srxl2_off", "Off")
  -- `set` runs on every click while the editor is open and a rebuild would close it, so the
  -- unsaved notice is drawn once the editor has closed, and only when it is not on screen yet.
  local noticeShown = ui.dirty
  local function afterEdit()
    if canEdit() and ui.dirty and not noticeShown then
      logf("trace", "edit closed: rebuild for the unsaved notice")
      requestRebuild()
    end
  end

  local label = pageText(i18n, "srxl2_telem_interval", "Telemetry Interval")
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, label, {
    helpText = pageText(i18n, "help_srxl2_telem_interval",
      "How many throttle frames pass between two telemetry requests to the ESC, 0 to 255; Off (0) stops the telemetry polling. Default 7."),
    helpTitle = label,
    onHelp = onRowHelp,
    min = 0,
    max = 255,
    display = offOrNumber(offText),
    edited = afterEdit,
    get = function() return config.telem_interval_frames end,
    set = function(v)
      if not canEdit() then return end
      config.telem_interval_frames = tonumber(v) or 0
      ui.dirty = true
    end
  })

  label = pageText(i18n, "srxl2_motor2_channel", "Motor 2 Channel")
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, label, {
    helpText = pageText(i18n, "help_srxl2_motor2_channel",
      "For dual-motor Smart ESCs: the SRXL2 channel that carries motor 2, 2 to 32 (motor 1 is always channel 1); the mixer's second motor output drives it. Off for one motor."),
    helpTitle = label,
    onHelp = onRowHelp,
    min = MOTOR2_OFF_STEP,
    max = MOTOR2_LAST,
    display = offOrNumber(offText, MOTOR2_FIRST),
    edited = afterEdit,
    get = function() return motor2Step(config.motor2_channel) end,
    set = function(v)
      if not canEdit() then return end
      local step = motor2Step(v)
      local channel = (step == MOTOR2_OFF_STEP) and 0 or step
      logf("trace", "edit: motor2_channel %s -> %s", tostring(config.motor2_channel), tostring(channel))
      config.motor2_channel = channel
      ui.dirty = true
    end
  })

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

-- Save waits for the visit's read: until it has answered there is nothing of the board's to
-- write back. A failed or refused read is refused in onSave, with the reason.
function M.canSave()
  if not Reader then return false end
  local ready, why = Reader.canSave(ui, RECORD)
  if why == "unsupported" then
    why = pageText(nil, "srxl2_unsupported", "This flight controller firmware does not offer the SRXL2 ESC settings.")
  end
  return ready, why
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  -- The ESC driver reads these settings at boot only, and latches the motor 2 channel there.
  return Reader.saveRecord(ui, RECORD, nil, true)
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/esc_motors/srxl2/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  local i18n = ctx and ctx.i18n
  return {
    title = pageText(i18n, "help_title_srxl2", "SRXL2 ESC Help"),
    message = pageText(i18n, "help_p1_srxl2",
      "Settings of a Spektrum Smart ESC on the SRXL2 ESC port; saving reboots the flight controller, and each row's ? explains its setting.")
  }
end

function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  else
    ui.runtime = nil
    ui.dirty = false
  end
  ui.config = {}
  ui.loading = false
  Controls = nil
  Common = nil
  Log = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
