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
local Governor = nil
local ApiVersion = nil
local t = nil
local Reader = nil
local ui = {
  dirty = false,
  config = {},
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
  if not Governor then Governor = loadModule("lib/governor.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_advanced_tail_rotor") or nil end
  
  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "pid" })
    end
    if type(ui.runtime) ~= "table" then
      ui.runtime = {}
      setmetatable(ui.runtime, { __index = ui.runtimeBase })
    end
  end
  if not ui.runtime then ui.runtime = {} end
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

local function isAtLeastVersion(req)
  local session = getSession()
  local rawApiVersion = session and session.apiVersion
  if not rawApiVersion or rawApiVersion == "" or tostring(rawApiVersion) == "0" then
    return true -- default true for offline/simulator
  end
  return ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(rawApiVersion, req)
end

local PID_FIELDS = {
  "yaw_cw_stop_gain", "yaw_ccw_stop_gain", "yaw_precomp_cutoff",
  "yaw_cyclic_ff_gain", "yaw_collective_ff_gain",
  "yaw_inertia_precomp_gain", "yaw_inertia_precomp_cutoff",
  "yaw_collective_dynamic_gain", "yaw_collective_dynamic_decay"
}
local GOVERNOR_FIELDS = { "governor_tta_gain", "governor_tta_limit" }

-- Two records of the PID profile. Each write lands on whichever profile is active when it arrives, so the save asks the
-- flight controller for it before each of the two. The one of the governor may be missing: the rest can still be saved.
local RECORD = {
  key = "pid_profile",
  pageId = "flight_tuning_advanced_tail_rotor",
  profile = "pid",
  shared = { "pid_profile", "governor_profile" },
  reads = {
    { api = "governor_config" },
    { api = "pid_profile" },
    { api = "governor_profile", optional = true, when = function() return isAtLeastVersion({12, 0, 9}) end }
  },
  apply = function(ui, records, session)
    session.governor_config = records.governor_config
    session.governorMode = records.governor_config.gov_mode
    if records.governor_profile then session.governor_profile = records.governor_profile end
    ui.governorRecord = records.governor_profile
    return records.pid_profile
  end,
  show = function(ui, record)
    for key, value in pairs(record) do ui.config[key] = value end
    for key, value in pairs(ui.governorRecord or {}) do ui.config[key] = value end
  end
}

local function stepOf(name, record, fields)
  local data = {}
  for key, value in pairs(record) do data[key] = value end
  for _, key in ipairs(fields) do
    if ui.config[key] ~= nil then data[key] = ui.config[key] end
  end
  return Reader.step(ui, RECORD, name, data)
end

local function getBaseTitle()
  return pageText(nil, "title", "Tail Rotor")
end

local function canEdit(visit, token)
  return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
end

local function formatValue(val, spec)
  val = tonumber(val) or 0
  local scale = spec.scale or 1
  local mult = spec.mult or 1
  local decimals = spec.decimals or 0
  
  local displayVal = (val * mult) / scale
  local fmt = "%." .. tostring(decimals) .. "f"
  return string.format(fmt, displayVal)
end

local function appendDualFieldRow(children, x, y, w, rowLabel, label1, key1, spec1, label2, key2, spec2)
  local visit, token = ui.runtime, ui.runtime.readToken
  local rowH = (Controls and Controls.ROW_H) or 40
  local labelY = (Controls and Controls.labelY and Controls.labelY(y, rowH)) or (y + math.floor((rowH - 21) / 2))
  local cellTop = (Controls and Controls.controlY and Controls.controlY(y, rowH)) or (y + math.floor((rowH - 32) / 2))
  
  local mainW    = math.floor(w * 0.18)
  local labelW1  = math.floor(w * 0.14)
  local editW1   = math.floor(w * 0.24)
  local gap      = 8
  local labelGap = 4
  
  -- Left main label
  children[#children + 1] = {
    type  = "label",
    x = x, y = labelY,
    w = mainW,
    text  = rowLabel,
    color = Palette.text,
    font  = SMLSIZE
  }
  
  -- Column 1
  local xLabel1 = x + mainW
  local xEdit1  = xLabel1 + labelW1
  
  children[#children + 1] = {
    type  = "label",
    x = xLabel1, y = labelY,
    w = labelW1 - labelGap,
    text  = label1,
    color = Palette.text,
    font  = SMLSIZE,
    align = RIGHT
  }
  
  local spec = spec1
  local rawMin = spec.min or 0
  local rawMax = spec.max or 1000
  local stepSize = spec.step or 1
  local activeA = spec.active == nil or spec.active
  if type(activeA) == "function" then activeA = activeA() end
  
  children[#children + 1] = {
    type = "numberEdit",
    x = xEdit1,
    y = cellTop,
    w = editW1,
    min = math.floor(rawMin / stepSize),
    max = math.ceil(rawMax / stepSize),
    active = function() return activeA end,
    get = function()
      local rVal = ui.config[key1] or rawMin
      if rVal < rawMin then rVal = rawMin end
      if rVal > rawMax then rVal = rawMax end
      return math.floor(rVal / stepSize)
    end,
    set = function(val)
      if not activeA or not canEdit(visit, token) then return end
      local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
      if rVal < rawMin then rVal = rawMin end
      if rVal > rawMax then rVal = rawMax end
      ui.config[key1] = rVal
      ui.dirty = true
    end,
    display = function(val)
      local rVal = math.floor((tonumber(val) or math.floor(rawMin / stepSize)) * stepSize)
      return formatValue(rVal, spec) .. spec.suffix
    end
  }

  -- Column 2
  if label2 and key2 and spec2 then
    local labelW2 = math.floor(w * 0.14)
    local editW2  = math.floor(w * 0.24)
    local xLabel2 = xEdit1 + editW1 + gap
    local xEdit2  = xLabel2 + labelW2
    
    local activeB = spec2.active == nil or spec2.active
    if type(activeB) == "function" then activeB = activeB() end

    children[#children + 1] = {
      type  = "label",
      x = xLabel2, y = labelY,
      w = labelW2 - labelGap,
      text  = label2,
      color = Palette.text,
      font  = SMLSIZE,
      align = RIGHT
    }
    
    local specB = spec2
    local rawMinB = specB.min or 0
    local rawMaxB = specB.max or 1000
    local stepSizeB = specB.step or 1
    children[#children + 1] = {
      type = "numberEdit",
      x = xEdit2,
      y = cellTop,
      w = editW2,
      min = math.floor(rawMinB / stepSizeB),
      max = math.ceil(rawMaxB / stepSizeB),
      active = function() return activeB end,
      get = function()
        local rVal = ui.config[key2] or rawMinB
        if rVal < rawMinB then rVal = rawMinB end
        if rVal > rawMaxB then rVal = rawMaxB end
        return math.floor(rVal / stepSizeB)
      end,
      set = function(val)
        if not activeB or not canEdit(visit, token) then return end
        local rVal = math.floor((tonumber(val) or math.floor(rawMinB / stepSizeB)) * stepSizeB)
        if rVal < rawMinB then rVal = rawMinB end
        if rVal > rawMaxB then rVal = rawMaxB end
        ui.config[key2] = rVal
        ui.dirty = true
      end,
      display = function(val)
        local rVal = math.floor((tonumber(val) or math.floor(rawMinB / stepSizeB)) * stepSizeB)
        return formatValue(rVal, specB) .. specB.suffix
      end
    }
  end

  children[#children + 1] = {
    type   = "rectangle",
    x = x, y = y + rowH,
    w = w, h = 1,
    color  = Palette.border, filled = true
  }

  return rowH + 1
end

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  -- The GOVERNOR feature bit is read after the governor configuration and may land after this
  -- page was built; a change of it shows or hides Tail Torque Assist, so it is a rebuild, not a re-read.
  local session = getSession()
  local feature = session and session.governorFeature
  if ui.runtime.readComplete and feature ~= ui.runtime.builtFeature and type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.builtFeature = feature
    ui.runtime.requestRebuild()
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
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading Tail Rotor Settings"), getBaseTitle())
end

function M.build(ctx)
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

  -- Specs
  local specGain    = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0 }
  local specCutoff  = { scale=1, mult=1, min=0, max=250, suffix="Hz", decimals=0 }
  local specCutoff1 = { scale=10, mult=1, min=0, max=250, suffix="Hz", decimals=1 }
  local specLimit   = { scale=1, mult=1, min=0, max=100, suffix="%", decimals=0 }

  local session = getSession()
  ui.runtime.builtFeature = session and session.governorFeature
  local govMode = tonumber(Governor.getEffectiveMode(session)) or 0
  local isTtaActive = (govMode >= 1) and ui.governorRecord ~= nil

  -- 1) Yaw stop gain (CW & CCW)
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "yaw_stop_gain", "Yaw stop gain"),
    pageText(i18n, "cw", "CW"), "yaw_cw_stop_gain", specGain,
    pageText(i18n, "ccw", "CCW"), "yaw_ccw_stop_gain", specGain
  )

  -- 2) Precomp Cutoff
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "precomp_cutoff", "Precomp Cutoff"),
    pageText(i18n, "cutoff", "Cutoff"), "yaw_precomp_cutoff", specCutoff,
    nil, nil, nil
  )

  -- 3) Cyclic FF gain
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "cyclic_ff_gain", "Cyclic FF gain"),
    pageText(i18n, "gain", "Gain"), "yaw_cyclic_ff_gain", specGain,
    nil, nil, nil
  )

  -- 4) Collective FF gain
  cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
    pageText(i18n, "collective_ff_gain", "Collective FF gain"),
    pageText(i18n, "gain", "Gain"), "yaw_collective_ff_gain", specGain,
    nil, nil, nil
  )

  -- 5) Inertia Precomp (12.0.8+) OR Collective Impulse FF (<=12.0.7)
  if isAtLeastVersion({12, 0, 8}) then
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
      pageText(i18n, "inertia_precomp", "Inertia Precomp"),
      pageText(i18n, "gain", "Gain"), "yaw_inertia_precomp_gain", specGain,
      pageText(i18n, "cutoff", "Cutoff"), "yaw_inertia_precomp_cutoff", specCutoff1
    )
  else
    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
      pageText(i18n, "collective_impulse_ff", "Collective Impulse FF"),
      pageText(i18n, "gain", "Gain"), "yaw_collective_dynamic_gain", specGain,
      pageText(i18n, "decay", "Decay"), "yaw_collective_dynamic_decay", specGain
    )
  end

  -- 6) Tail Torque Assist (12.0.9+)
  if isAtLeastVersion({12, 0, 9}) and govMode >= 1 then
    local specTtaGain = { scale=1, mult=1, min=0, max=250, suffix="", decimals=0, active = isTtaActive }
    local specTtaLimit = { scale=1, mult=1, min=0, max=100, suffix="%", decimals=0, active = isTtaActive }

    -- Hint when TTA is inactive due to failed governor read
    if govMode >= 1 and not isTtaActive then
      children[#children + 1] = {
        type = "label",
        x = x,
        y = cursorY,
        w = w,
        text = pageText(i18n, "tta_unavailable", "Tail Torque Assist unavailable — governor profile could not be read. PID settings can still be saved."),
        color = Palette.warning,
        font = SMLSIZE
      }
      cursorY = cursorY + 20
    end

    cursorY = cursorY + appendDualFieldRow(children, x, cursorY, w,
      pageText(i18n, "tail_torque_assist", "Tail Torque Assist"),
      pageText(i18n, "tta_gain", "Gain"), "governor_tta_gain", specTtaGain,
      pageText(i18n, "tta_limit", "Limit"), "governor_tta_limit", specTtaLimit
    )
  end
end

-- The write carries no profile index: the board stores the record in whichever profile is active
-- when it arrives. A profile switch after the read therefore refuses Save until the page has read
-- the active profile; the second value is the reason the host shows.
function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local steps = { stepOf("pid_profile", ui.runtime.record, PID_FIELDS) }
  if ui.governorRecord then steps[2] = stepOf("governor_profile", ui.governorRecord, GOVERNOR_FIELDS) end
  return Reader.save(ui, RECORD, { steps = steps })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/flight_tuning/advanced/tail_rotor/help.lua")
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
    ui.runtime, ui.dirty = nil, false
  end
  ui.loading = false
  Controls = nil
  Common = nil
  Reader = nil
  ui.governorRecord = nil
  Governor = nil
  ApiVersion = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
