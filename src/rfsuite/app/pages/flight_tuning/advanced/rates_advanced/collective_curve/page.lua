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
local MspRuntime = nil
local CurveApi = nil
local SavePipeline = nil
local LoadingOverlay = nil
local Profile = nil
local t = nil

local PAGE_ID = "flight_tuning_advanced_rates_advanced_collective_curve"
local POINT_COUNT = 9
local CENTER_POINT = 5
local LIMIT = 100
-- The stick position of each point.
local STICK_STEPS = { "-100", "-75", "-50", "-25", "0", "25", "50", "75", "100" }

local function newRuntime()
  return {
    readPending = false,
    requestRebuild = nil
  }
end

local ui = {
  loaded = false,
  dirty = false,
  loading = false,
  progress = 0,
  -- The nine points of the rate profile runtime.readProfile, in percent; nil until read.
  curve = nil,
  runtime = newRuntime()
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not CurveApi then CurveApi = loadModule("tasks/msp/api/collective_curve.lua") end
  if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
  if not Profile then Profile = loadModule("lib/profile.lua") end
  if not t then t = Common and Common.pageT("flight_tuning_rates_advanced_collective_curve") or nil end

  if Common then
    if not ui.runtimeBase then
      ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "rate" })
    end
    if type(ui.runtime) ~= "table" then ui.runtime = newRuntime() end
    if getmetatable(ui.runtime) == nil then
      setmetatable(ui.runtime, { __index = ui.runtimeBase })
    end
  end
end

local function pageText(i18n, key, fallback)
  if t then
    local translated = t(i18n, key)
    if translated ~= nil and translated ~= "" and translated ~= key then
      return translated
    end
  end
  return fallback or key
end

local function requestRebuild()
  if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
end

local function clampPercent(value)
  value = tonumber(value) or 0
  if value < -LIMIT then return -LIMIT end
  if value > LIMIT then return LIMIT end
  return math.floor(value + 0.5)
end

-- Straight lines from both ends to the centre point, which all three keep.
local function straighten(curve)
  local bins = CENTER_POINT - 1
  local low, center, high = curve[1], curve[CENTER_POINT], curve[POINT_COUNT]
  for i = 1, bins - 1 do
    curve[1 + i] = clampPercent(low + (center - low) * i / bins)
    curve[CENTER_POINT + i] = clampPercent(center + (high - center) * i / bins)
  end
end

local function getLiveProfile()
  return Profile and Profile.getActiveRateProfile(1) or 1
end

local function queueRead(quiet)
  if ui.runtime.readPending then return false, "read_pending" end
  ui.runtime.readComplete = false
  if not CurveApi or not MspRuntime or type(MspRuntime.getState) ~= "function" then
    return false, "msp_runtime_unavailable"
  end
  local mspState = MspRuntime.getState()
  local queue = mspState and mspState.queue
  if not queue or type(queue.add) ~= "function" then
    return false, "msp_queue_unavailable"
  end

  ui.runtime.readFailed = false
  ui.runtime.readPending = true
  if not quiet then
    ui.loading = true
    ui.progress = 0
    requestRebuild()
  end

  queue:add({
    command = CurveApi.command,
    simulatorResponse = CurveApi.simulatorResponse,
    processReply = function(_, buf)
      if not ui.runtime then return end
      local curve = CurveApi and CurveApi.parse(buf)
      if type(curve) ~= "table" then
        if Common then Common.failPageRead(ui) end
        return
      end
      -- A pending edit is not read over: M.canSave refuses until it is resolved.
      if not ui.dirty then
        ui.curve = curve
        ui.runtime.readProfile = ui.runtime.lastProfileRead
      end
      ui.runtime.readPending = false
      ui.loading = false
      ui.progress = 100
      ui.runtime.readComplete = true
      requestRebuild()
    end,
    -- Also what a firmware without the message answers.
    errorHandler = function()
      if ui.runtime and Common then Common.failPageRead(ui) end
    end
  })
  return true, nil
end

-- The profile is taken over only with a read sent under it.
local function readProfile(profile)
  if queueRead(false) then ui.runtime.lastProfileRead = profile end
end

local function queueWrite()
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or not CurveApi then return false, "msp_runtime_unavailable" end

  return SavePipeline.start({
    pageId = PAGE_ID,
    profileCheck = { expected = ui.runtime.readProfile, read = Profile and Profile.getActiveRateProfile },
    steps = {
      {
        label = "MSP2_SET_COLLECTIVE_CURVE",
        command = CurveApi.writeCommand,
        payload = CurveApi.buildWritePayload(ui.curve)
      }
    },
    reboot = false,
    onSaved = function()
      ui.dirty = false
    end,
    onDone = function(result)
      if not ui.runtime then return end
      if result.saved then queueRead(true) end
      requestRebuild()
    end
  })
end

local function ensureLoaded()
  if ui.loaded then return end
  ui.loaded = true
  ui.dirty = false
  readProfile(getLiveProfile())
end

function M.wakeup(ctx)
  ensureDeps()
  if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
    ui.runtime.requestRebuild = ctx.requestRebuild
  end
  ensureLoaded()

  -- A switch is not read over a pending edit; M.canSave refuses until Reload reads the new profile.
  local profile = getLiveProfile()
  if profile ~= ui.runtime.lastProfileRead and not ui.dirty then readProfile(profile) end
end

function M.getHeaderActions()
  return { save = true, reload = true, help = true, menu = true }
end

local function appendLine(children, x1, y1, x2, y2, color, thickness)
  children[#children + 1] = {
    type = "line",
    x = 0, y = 0, w = 0, h = 0,
    pts = { { x1, y1 }, { x2, y2 } },
    color = color,
    thickness = thickness
  }
end

local function appendGraph(children, gx, gy, gw, gh)
  children[#children + 1] = {
    type = "rectangle",
    x = gx, y = gy, w = gw, h = gh,
    color = Palette.border,
    filled = false
  }
  for i = 0, 4 do
    local y = gy + math.floor(gh * i / 4 + 0.5)
    appendLine(children, gx, y, gx + gw, y, Palette.border, 1)
  end

  local lastX, lastY
  for i = 1, POINT_COUNT do
    local x = gx + math.floor(gw * (i - 1) / (POINT_COUNT - 1) + 0.5)
    local y = gy + math.floor(gh * (LIMIT - ui.curve[i]) / (2 * LIMIT) + 0.5)
    appendLine(children, x, gy, x, gy + gh, Palette.border, 1)
    if lastX then appendLine(children, lastX, lastY, x, y, Palette.text, 2) end
    children[#children + 1] = {
      type = "rectangle",
      x = x - 3, y = y - 3, w = 7, h = 7,
      color = Palette.text,
      filled = true
    }
    lastX, lastY = x, y
  end
end

function M.build(ctx)
  ensureDeps()
  ui.runtime.requestRebuild = ctx and ctx.requestRebuild or nil
  ensureLoaded()

  local children = ctx.children
  local x, y, w, h = ctx.x, ctx.y, ctx.w, ctx.h
  local i18n = ctx.i18n

  if ui.loading then
    LoadingOverlay.append(children, {
      x = x, y = y, w = w, h = h,
      title = pageText(i18n, "loading_title"),
      message = pageText(i18n, "loading_message"),
      progress = ui.progress / 100
    })
    return
  end

  local title = pageText(i18n, "title", "Collective Curve")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    -- The profile the values on screen were read from; a pending edit keeps it after a switch.
    local profile = ui.runtime.readProfile or getLiveProfile()
    Controls.appendStaticSectionHeader(children, x, cursorY, w, string.format("%s #%d", title, profile))
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  if ui.runtime.readFailed or not ui.curve then
    Common.appendReadFailedNotice(children, x, cursorY, w)
    return
  end

  local gx, gw, gh = x + 20, w - 40, 130
  appendGraph(children, gx, cursorY + 6, gw, gh)
  cursorY = cursorY + 6 + gh + 10

  local rowH = (lvgl and lvgl.UI_ELEMENT_HEIGHT) or (Controls and Controls.CTRL_H) or 32
  local btnGap = 10
  local btnW = math.floor((gw - btnGap) / 2)
  children[#children + 1] = {
    type = "button",
    x = gx, y = cursorY, w = btnW,
    text = pageText(i18n, "refresh_graph", "Refresh Graph"),
    press = requestRebuild
  }
  children[#children + 1] = {
    type = "button",
    x = gx + btnW + btnGap, y = cursorY, w = btnW,
    text = pageText(i18n, "straighten", "Straight Lines"),
    press = function()
      straighten(ui.curve)
      ui.dirty = true
      requestRebuild()
    end
  }
  cursorY = cursorY + rowH + 10

  -- Nearly the whole width: on a 480 px screen "-100" breaks behind the minus in a field of 44 px, and fits in 49.
  local gap = 2
  local fieldW = math.floor((w - 8 - gap * (POINT_COUNT - 1)) / POINT_COUNT)
  local labelH = (Controls and Controls.LABEL_H) or 21
  for i = 1, POINT_COUNT do
    local cellX = x + 4 + (i - 1) * (fieldW + gap)
    children[#children + 1] = {
      type = "label",
      x = cellX, y = cursorY, w = fieldW,
      text = STICK_STEPS[i],
      color = Palette.text,
      font = SMLSIZE,
      align = CENTER
    }
    -- No percent sign: "-100%" does not fit nine fields across a 480 px screen.
    children[#children + 1] = {
      type = "numberEdit",
      x = cellX, y = cursorY + labelH + 6, w = fieldW,
      min = -LIMIT,
      max = LIMIT,
      get = function() return ui.curve and ui.curve[i] or 0 end,
      set = function(value)
        if not ui.curve then return end
        ui.curve[i] = clampPercent(value)
        ui.dirty = true
      end
    }
  end
end

-- The write carries no profile index: the board stores the curve in whichever profile is active when
-- it arrives. A profile switch after the read therefore refuses Save until the page has read the
-- active profile; the second value is the reason the host shows.
function M.canSave()
  if ui.runtime == nil or ui.runtime.readComplete ~= true or ui.runtime.readPending then return false end
  if ui.curve == nil or ui.runtime.readProfile == nil then return false end
  if getLiveProfile() ~= ui.runtime.readProfile then return false, "profile_changed" end
  return true
end

function M.onSave(ctx)
  if not M.canSave() then return false, "loaded_data_missing" end
  if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
  if SavePipeline and SavePipeline.isActive() then return false end
  local ok, err = queueWrite()
  if not ok then
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({
        title = pageText(ctx.i18n, "save_error_title", "Error"),
        message = tostring(err or "MSP write failed")
      })
    end
    return false
  end
  return true
end

function M.onReload()
  if SavePipeline and SavePipeline.isActive() then return end
  ui.dirty = false
  readProfile(getLiveProfile())
  return true
end

function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, { resetLoaded = true, resetDirty = true })
  end
  ui.curve = nil
  Controls = nil
  Common = nil
  MspRuntime = nil
  CurveApi = nil
  SavePipeline = nil
  LoadingOverlay = nil
  t = nil
end

M.ui = ui

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
