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

local MIXER_OVERRIDE_OFF = 2501
local MIXER_OVERRIDE_ON = 0
-- Roll, pitch, yaw and collective: the stabilized inputs the four trims act on.
local OVERRIDE_INPUTS = { 1, 2, 3, 4 }
-- A changed trim is sent at most every 200 ms while the override is on.
local LIVE_INTERVAL = 0.20

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  config = {
    tail_rotor_mode = 0,
    swash_trim_0 = 0,
    swash_trim_1 = 0,
    swash_trim_2 = 0,
    tail_center_trim = 0
  },
  -- The override, from app/pages/lib/live_override.lua, created the first time * is pressed in a
  -- visit: it holds what the board has as far as this page knows (the read, or the last save that
  -- reached EEPROM) and what went out live. A visit that never presses * never loads it.
  override = nil,
  runtime = {}
}

local function round(x)
  if x >= 0 then return math.floor(x + 0.5) end
  return math.ceil(x - 0.5)
end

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

local function getBaseTitle()
  return pageText(nil, "trims", "Servo Trims")
end

-- The values this page edits, from a record or from the screen; the live loop sends them when they
-- change.
local function trimValues(from)
  return {
    swash_trim_0 = from.swash_trim_0,
    swash_trim_1 = from.swash_trim_1,
    swash_trim_2 = from.swash_trim_2,
    tail_center_trim = from.tail_center_trim
  }
end

local RECORD = {
  key = "setup_mixer_trims",
  pageId = "setup_mixer_trims",
  shared = { "setup_mixer_trims", "setup_mixer_tail" }, -- the Tail page shows the same centre trim
  live = true,
  reads = { { api = "mixer_config" } },
  apply = function(ui, records)
    if ui.override then ui.override:snapshot(records.mixer_config, trimValues(records.mixer_config)) end
    return records.mixer_config
  end,
  show = function(ui, record)
    for key in pairs(ui.config) do ui.config[key] = record[key] end
  end
}

-- The record a write carries: what was read, with these trims.
local function recordWith(values)
  local record = {}
  for k, v in pairs(ui.runtime.record) do record[k] = v end
  for k, v in pairs(values) do record[k] = v end
  return record
end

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

local LIVE = {
  api = "mixer_override",
  inputs = OVERRIDE_INPUTS,
  on = MIXER_OVERRIDE_ON,
  off = MIXER_OVERRIDE_OFF,
  cadence = "periodic",
  interval = LIVE_INTERVAL,
  canStart = M.canSave,
  canSend = M.canSave,
  record = function() return ui.runtime.record end,
  values = trimValues,
  shown = function() return trimValues(ui.config) end,
  with = recordWith,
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
    -- Switching the override on waits for this visit's read, as Save does (M.canSave above):
    -- until then the live write sends nothing. Switching it off is always offered.
    star = overrideActive() or M.canSave(),
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  if ui.override and ui.override.ended then return ui.override:notice() end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_trims", "Reading trims configuration..."), getBaseTitle())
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
  if ui.override and ui.override:confirmed() then
    displayTitle = displayTitle .. " *"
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

  -- 1) Roll Trim
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "roll_trim", "Roll trim"),
    {
      min = -1000,
      max = 1000,
      step = 1,
      get = function() return ui.config.swash_trim_0 or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.swash_trim_0 ~= val then
          ui.config.swash_trim_0 = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
      suffix = "%",
      helpText = pageText(i18n, "help_roll_trim",
        "Swashplate roll trim; use it only when the linkages cannot be adjusted.")
    }
  )

  -- 2) Pitch Trim
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "pitch_trim", "Pitch trim"),
    {
      min = -1000,
      max = 1000,
      step = 1,
      get = function() return ui.config.swash_trim_1 or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.swash_trim_1 ~= val then
          ui.config.swash_trim_1 = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
      suffix = "%",
      helpText = pageText(i18n, "help_pitch_trim",
        "Swashplate pitch trim; use it only when the linkages cannot be adjusted.")
    }
  )

  -- 3) Collective Trim
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "collective_trim", "Col. trim"),
    {
      min = -1000,
      max = 1000,
      step = 1,
      get = function() return ui.config.swash_trim_2 or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.swash_trim_2 ~= val then
          ui.config.swash_trim_2 = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
      suffix = "%",
      helpText = pageText(i18n, "help_collective_trim",
        "Swashplate collective trim; use it only when the linkages cannot be adjusted.")
    }
  )

  -- 4) Yaw Trim (only shown if tail_rotor_mode == 0). The centre trim of a variable-pitch tail, in
  -- 0.1 degree as the Tail page and the Configurator show it: raw * 24 / 100.
  if ui.config.tail_rotor_mode == 0 then
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
      pageText(i18n, "yaw_trim", "Yaw. trim"),
      {
        min = -250,
        max = 250,
        step = 1,
        get = function() return round((tonumber(ui.config.tail_center_trim) or 0) * 24 / 100) end,
        set = function(val)
          if not canEdit(visit, token) then return end
          local raw = round((tonumber(val) or 0) * 100 / 24)
          if ui.config.tail_center_trim ~= raw then
            ui.config.tail_center_trim = raw
            ui.dirty = true
          end
        end,
        display = function(v) return string.format("%.1f", (tonumber(v) or 0) / 10) .. "°" end,
        suffix = "°",
        helpText = pageText(i18n, "help_yaw_trim",
          "Tail blade pitch at zero yaw command; the same value as Yaw Center Trim on the Tail page.")
      }
    )
  end
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local values = trimValues(ui.config)
  local record = recordWith(values)
  local desc = { reboot = false, steps = { Reader.step(ui, RECORD, "mixer_config", record) } }
  if ui.override then
    return ui.override:save(function(desc) return Reader.save(ui, RECORD, desc) end, desc, record, values)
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
      return pageText(i18n, "enable_mixer_override", "Enable swash override"),
        pageText(i18n, "enable_mixer_message", "Enable swash override so the flight controller centers the servos while adjusting trims. \n\nLive changes from this page are sent to the flight controller.")
    end
    return pageText(i18n, "disable_mixer_override", "Disable swash override"),
      pageText(i18n, "disable_mixer_message", "Disable swash override and return mixer control to the flight controller.")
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
