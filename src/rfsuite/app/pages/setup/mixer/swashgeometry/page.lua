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
-- Passthrough: the sticks still move the swashplate through the mixer, so the geometry can be
-- watched while it is set. The firmware has it from API 12.0.8; the suite connects from 12.09.
local MIXER_OVERRIDE_PASSTHROUGH = 2502
-- Roll, pitch, yaw and collective.
local OVERRIDE_INPUTS = { 1, 2, 3, 4 }
-- A changed value is sent at most every 200 ms while setup mode is on.
local LIVE_INTERVAL = 0.20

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
    cyclic_calibration = 400,
    collective_calibration = 400,
    geo_correction = 0,
    cyclic_pitch_limit = 20,
    collective_pitch_limit = 20,
    swash_pitch_limit = 200,
    swash_phase = 0,
    collective_tilt_correction_pos = 0,
    collective_tilt_correction_neg = 0,
    ail_direction = 1,
    ele_direction = 1,
    col_direction = 1
  },
  -- The override, from app/pages/lib/live_override.lua, created the first time * is pressed in a
  -- visit: it holds what the board has as far as this page knows and what went out live. A visit
  -- that never presses * never loads it.
  override = nil,
  runtime = {}
}

-- Every record here is a flat table of numbers, so a flat copy is a full copy.
local function copyFlat(src)
  if type(src) ~= "table" then return nil end
  local out = {}
  for k, v in pairs(src) do out[k] = v end
  return out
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

-- The values on screen that the board's records stand for, derived the way the page shows them.
local function valuesFrom(records)
  local cfg = records.mixer_config
  local pitch = records.get_mixer_input_pitch
  local roll = records.get_mixer_input_roll
  local coll = records.get_mixer_input_collective
  return {
    geo_correction = cfg.swash_geo_correction * 2,
    swash_pitch_limit = math.floor(cfg.swash_pitch_limit * 12 / 100 + 0.5),
    swash_phase = cfg.swash_phase,
    collective_tilt_correction_pos = cfg.collective_tilt_correction_pos,
    collective_tilt_correction_neg = cfg.collective_tilt_correction_neg,
    ele_direction = rateToDir(pitch.rate_stabilized_pitch),
    cyclic_calibration = math.abs(u16_to_s16(pitch.rate_stabilized_pitch)),
    cyclic_pitch_limit = math.floor(math.abs(u16_to_s16(pitch.max_stabilized_pitch)) * 12 / 100 + 0.5),
    ail_direction = rateToDir(roll.rate_stabilized_roll),
    col_direction = rateToDir(coll.rate_stabilized_collective),
    collective_calibration = math.abs(u16_to_s16(coll.rate_stabilized_collective)),
    collective_pitch_limit = math.floor(math.abs(u16_to_s16(coll.max_stabilized_collective)) * 12 / 100 + 0.5)
  }
end

-- The records a write carries: the board's records, as fresh tables, with the fields of the values
-- that differ from what those records stand for. A field whose value is unchanged keeps its raw
-- record value: the screen holds the limits in 0.1 degree and the geo correction in steps of two,
-- so writing every field back from the screen would move raw values nobody changed -- and putting
-- the original screen values back would not put those raw values back.
local function recordsFor(values)
  local read = ui.runtime.record
  local board = valuesFrom(read)
  local function changed(...)
    for i = 1, select("#", ...) do
      local k = select(i, ...)
      if values[k] ~= board[k] then return true end
    end
    return false
  end
  local pConfig = copyFlat(read.mixer_config)
  local pPitch = copyFlat(read.get_mixer_input_pitch)
  local pRoll = copyFlat(read.get_mixer_input_roll)
  local pColl = copyFlat(read.get_mixer_input_collective)

  local cyclicRate = math.floor(values.cyclic_calibration + 0.5)
  local collRate = math.floor(values.collective_calibration + 0.5)

  local cyclicMax_raw = math.floor((values.cyclic_pitch_limit or 0) * 100 / 12 + 0.5)
  local collMax_raw   = math.floor((values.collective_pitch_limit or 0) * 100 / 12 + 0.5)

  -- MIXER_CONFIG
  if changed("geo_correction") then
    pConfig.swash_geo_correction = math.floor((values.geo_correction or 0) / 2 + 0.5)
  end
  if changed("swash_pitch_limit") then
    pConfig.swash_pitch_limit = math.floor((values.swash_pitch_limit or 0) * 100 / 12 + 0.5)
  end
  if changed("swash_phase") then pConfig.swash_phase = math.floor(values.swash_phase or 0) end
  if changed("collective_tilt_correction_pos") then
    pConfig.collective_tilt_correction_pos = math.floor(values.collective_tilt_correction_pos or 0)
  end
  if changed("collective_tilt_correction_neg") then
    pConfig.collective_tilt_correction_neg = math.floor(values.collective_tilt_correction_neg or 0)
  end

  -- PITCH and ROLL share the cyclic gain and limit; each has its own direction.
  if changed("cyclic_calibration", "ele_direction") then
    pPitch.rate_stabilized_pitch = s16_to_u16(cyclicRate * dirSign(values.ele_direction))
  end
  if changed("cyclic_calibration", "ail_direction") then
    pRoll.rate_stabilized_roll = s16_to_u16(cyclicRate * dirSign(values.ail_direction))
  end
  if changed("cyclic_pitch_limit") then
    pPitch.max_stabilized_pitch = s16_to_u16(math.abs(cyclicMax_raw))
    pPitch.min_stabilized_pitch = s16_to_u16(-math.abs(cyclicMax_raw))
    pRoll.max_stabilized_roll = s16_to_u16(math.abs(cyclicMax_raw))
    pRoll.min_stabilized_roll = s16_to_u16(-math.abs(cyclicMax_raw))
  end

  -- COLLECTIVE
  if changed("collective_calibration", "col_direction") then
    pColl.rate_stabilized_collective = s16_to_u16(collRate * dirSign(values.col_direction))
  end
  if changed("collective_pitch_limit") then
    pColl.max_stabilized_collective = s16_to_u16(math.abs(collMax_raw))
    pColl.min_stabilized_collective = s16_to_u16(-math.abs(collMax_raw))
  end

  return {
    mixer_config = pConfig,
    get_mixer_input_pitch = pPitch,
    get_mixer_input_roll = pRoll,
    get_mixer_input_collective = pColl
  }
end

local function getBaseTitle()
  return pageText(nil, "geometry", "Swashplate Geometry")
end

local RECORD = {
  key = "setup_mixer_swashgeometry",
  pageId = "setup_mixer_swashgeometry",
  live = true,
  reads = {
    { api = "mixer_config" },
    { api = "get_mixer_input_pitch", payload = { 2 } },
    { api = "get_mixer_input_roll", payload = { 1 } },
    { api = "get_mixer_input_collective", payload = { 4 } }
  },
  apply = function(ui, records)
    if ui.override then ui.override:snapshot(records, valuesFrom(records)) end
    return records
  end,
  show = function(ui, records)
    ui.config = valuesFrom(records)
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

local LIVE = {
  api = "mixer_override",
  inputs = OVERRIDE_INPUTS,
  on = MIXER_OVERRIDE_PASSTHROUGH,
  off = MIXER_OVERRIDE_OFF,
  cadence = "periodic",
  interval = LIVE_INTERVAL,
  canStart = M.canSave,
  canSend = M.canSave,
  record = function() return ui.runtime.record end,
  values = valuesFrom,
  shown = function() return ui.config end,
  with = recordsFor,
  -- All four queued at once rather than each from the reply before it: a rollback or a read queued
  -- meanwhile would otherwise land between them, and the rest would reach the board after it.
  send = function(queue, records, guard, failed)
    for _, read in ipairs(RECORD.reads) do
      local api = Reader.api(ui, read.api)
      queue:add({ command = api.writeCommand, payload = api.buildWritePayload(records[read.api]), isWrite = true, sendIf = guard,
        processReply = function() end, errorHandler = failed })
    end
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
    -- Switching setup mode on waits for this visit's read, as Save does (M.canSave above):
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_geometry", "Reading swashplate geometry configuration..."), getBaseTitle())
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

  -- 1) Cyclic Calibration
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "cyclic_calibration", "Cyclic Calibration"),
    {
      min = 200,
      max = 2000,
      step = 1,
      get = function() return ui.config.cyclic_calibration or 400 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.cyclic_calibration ~= val then
          ui.config.cyclic_calibration = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
      suffix = "%",
      helpText = pageText(i18n, "help_cyclic_calibration",
        "Cyclic gain matched to the mechanical gain of the rotor head.")
    }
  )

  -- 2) Collective Calibration
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "collective_calibration", "Collective Calibration"),
    {
      min = 200,
      max = 2000,
      step = 1,
      get = function() return ui.config.collective_calibration or 400 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.collective_calibration ~= val then
          ui.config.collective_calibration = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
      suffix = "%",
      helpText = pageText(i18n, "help_collective_calibration",
        "Collective gain matched to the mechanical gain of the rotor head.")
    }
  )

  -- 3) Geo Correction
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "geo_correction", "Geo Correction"),
    {
      min = -250,
      max = 250,
      step = 2,
      get = function() return ui.config.geo_correction or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.geo_correction ~= val then
          ui.config.geo_correction = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f%%", (tonumber(v) or 0) / 10) end,
      suffix = "%",
      helpText = pageText(i18n, "help_geo_correction",
        "Adjust until the positive and negative collective deflections are equal.")
    }
  )

  -- 4) Cyclic Pitch Limit
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "cyclic_pitch_limit", "Cyclic Pitch Limit"),
    {
      min = 0,
      max = 200,
      step = 1,
      get = function() return ui.config.cyclic_pitch_limit or 20 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.cyclic_pitch_limit ~= val then
          ui.config.cyclic_pitch_limit = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f°", (tonumber(v) or 0) / 10) end,
      suffix = "°",
      helpText = pageText(i18n, "help_cyclic_pitch_limit",
        "Most cyclic blade pitch the mixer commands, in degrees.")
    }
  )

  -- 5) Collective Pitch Limit
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "collective_pitch_limit", "Collective Pitch Limit"),
    {
      min = 0,
      max = 200,
      step = 1,
      get = function() return ui.config.collective_pitch_limit or 20 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.collective_pitch_limit ~= val then
          ui.config.collective_pitch_limit = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f°", (tonumber(v) or 0) / 10) end,
      suffix = "°",
      helpText = pageText(i18n, "help_collective_pitch_limit",
        "Most collective blade pitch the mixer commands, in degrees.")
    }
  )

  -- 6) Total Pitch Limit
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "swash_pitch_limit", "Total Pitch Limit"),
    {
      min = 0,
      max = 360,
      step = 1,
      get = function() return ui.config.swash_pitch_limit or 200 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.swash_pitch_limit ~= val then
          ui.config.swash_pitch_limit = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f°", (tonumber(v) or 0) / 10) end,
      suffix = "°",
      helpText = pageText(i18n, "help_swash_pitch_limit",
        "Most total blade pitch, cyclic and collective together, in degrees.")
    }
  )

  -- 7) Phase Angle
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "swash_phase", "Phase Angle"),
    {
      min = -1800,
      max = 1800,
      step = 1,
      get = function() return ui.config.swash_phase or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.swash_phase ~= val then
          ui.config.swash_phase = val
          ui.dirty = true
        end
      end,
      display = function(v) return string.format("%.1f°", (tonumber(v) or 0) / 10) end,
      suffix = "°",
      helpText = pageText(i18n, "help_swash_phase",
        "Phase offset of the swashplate controls, in degrees.")
    }
  )

  -- 8) Collective Tilt Correction +
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "collective_tilt_correction_pos", "Collective Tilt Correction +"),
    {
      min = -100,
      max = 100,
      step = 1,
      get = function() return ui.config.collective_tilt_correction_pos or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.collective_tilt_correction_pos ~= val then
          ui.config.collective_tilt_correction_pos = val
          ui.dirty = true
        end
      end,
      display = function(v) return tostring(v or 0) .. "%" end,
      suffix = "%",
      helpText = pageText(i18n, "help_collective_tilt_correction_pos",
        "At full positive collective, adjust until the swashplate pivot ball stays still while cyclic is added.")
    }
  )

  -- 9) Collective Tilt Correction -
  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "collective_tilt_correction_neg", "Collective Tilt Correction -"),
    {
      min = -100,
      max = 100,
      step = 1,
      get = function() return ui.config.collective_tilt_correction_neg or 0 end,
      set = function(val)
        if not canEdit(visit, token) then return end
        if ui.config.collective_tilt_correction_neg ~= val then
          ui.config.collective_tilt_correction_neg = val
          ui.dirty = true
        end
      end,
      display = function(v) return tostring(v or 0) .. "%" end,
      suffix = "%",
      helpText = pageText(i18n, "help_collective_tilt_correction_neg",
        "At full negative collective, adjust until the swashplate pivot ball stays still while cyclic is added.")
    }
  )
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local values = copyFlat(ui.config)
  local records, desc = recordsFor(values), { reboot = false, steps = {} }
  for i, read in ipairs(RECORD.reads) do desc.steps[i] = Reader.step(ui, RECORD, read.api, records[read.api]) end
  if ui.override then
    return ui.override:save(function(desc) return Reader.save(ui, RECORD, desc) end, desc, records, values)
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
      return pageText(i18n, "enable_swash_override", "Enable swash setup mode"),
        pageText(i18n, "enable_swash_override_message", "Enable passthrough mixer override so you can move the sticks while adjusting swash geometry. \n\nLive changes from this page are sent to the flight controller.")
    end
    return pageText(i18n, "disable_swash_override", "Disable swash setup mode"),
      pageText(i18n, "disable_swash_override_message", "Disable swash setup mode and return mixer control to the flight controller.")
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
