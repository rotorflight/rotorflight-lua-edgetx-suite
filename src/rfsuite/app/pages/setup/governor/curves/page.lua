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
local Reader = nil
local t = nil

local FIELD_COUNT = 9
local THROTTLE_STEPS = { "0%", "12%", "25%", "37%", "50%", "62%", "75%", "87%", "100%" }

local function clampPercent(v)
  v = tonumber(v or 0) or 0
  if v < 0 then return 0 end
  if v > 100 then return 100 end
  return math.floor(v + 0.5)
end

local RECORD = {
  key = "governor_config",
  pageId = "setup_governor_curves",
  reads = { { api = "governor_config", timeout = 5.0 } },
  apply = function(_, records, session)
    session.governorMode = records.governor_config.gov_mode
    return records.governor_config
  end,
  show = function(ui, config)
    for i = 1, FIELD_COUNT do ui.config.curve[i] = clampPercent((config["gov_bypass_throttle_curve_" .. i] or 0) / 2) end
    ui.edited = {}
  end,
}

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  config = { curve = {} },
  -- Points the pilot edited since the record was read; only these are written from the screen.
  edited = {},
  runtime = {}
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_governor") or nil end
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

-- The page shows whole percent and the flight controller stores half percent, so a point the pilot did not edit keeps the byte
-- it was read with; rounding it would change what is stored.
local function mergeCurve(data)
  for i in pairs(ui.edited) do data["gov_bypass_throttle_curve_" .. i] = clampPercent(ui.config.curve[i]) * 2 end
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading governor configuration..."), pageText(i18n, "curves", "Bypass Curve"))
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

  local title = pageText(i18n, "curves", "Bypass Curve")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  -- ── 1. Curve Graph Visualization ──────────────────────────────────────────
  local graphMargin = 20
  local gx = x + graphMargin
  local gw = w - (graphMargin * 2)
  local gy = cursorY + 6
  local gh = 130

  -- Background box
  children[#children + 1] = {
    type = "rectangle",
    x = gx, y = gy,
    w = gw, h = gh,
    color = Palette.border,
    filled = false
  }

  -- Horizontal grid lines (0%, 25%, 50%, 75%, 100%)
  for i = 0, 4 do
    local gridY = gy + math.floor((gh * i) / 4 + 0.5)
    children[#children + 1] = {
      type = "line",
      x = 0, y = 0, w = 0, h = 0,
      pts = { { gx, gridY }, { gx + gw, gridY } },
      color = Palette.border,
      thickness = 1
    }
  end

  -- Vertical grid lines for each of the 9 points
  for i = 1, FIELD_COUNT do
    local gridX = gx + math.floor((gw * (i - 1)) / (FIELD_COUNT - 1) + 0.5)
    children[#children + 1] = {
      type = "line",
      x = 0, y = 0, w = 0, h = 0,
      pts = { { gridX, gy }, { gridX, gy + gh } },
      color = Palette.border,
      thickness = 1
    }
  end

  -- Curve Line and Points
  local prevX, prevY
  for i = 1, FIELD_COUNT do
    local pct = clampPercent(ui.config.curve[i])
    local ptX = gx + math.floor((gw * (i - 1)) / (FIELD_COUNT - 1) + 0.5)
    local ptY = gy + gh - math.floor((gh * pct) / 100 + 0.5)

    if prevX and prevY then
      children[#children + 1] = {
        type = "line",
        x = 0, y = 0, w = 0, h = 0,
        pts = { { prevX, prevY }, { ptX, ptY } },
        color = Palette.text,
        thickness = 2
      }
    end

    -- Marker dot
    children[#children + 1] = {
      type = "rectangle",
      x = ptX - 3, y = ptY - 3,
      w = 7, h = 7,
      color = Palette.text,
      filled = true
    }

    prevX, prevY = ptX, ptY
  end

  cursorY = gy + gh + 10

  -- ── 2. Refresh Button ─────────────────────────────────────────────────────
  local btnW = math.min(260, w - 40)
  local btnH = (lvgl and lvgl.UI_ELEMENT_HEIGHT) or (Controls and Controls.CTRL_H) or 32
  local btnX = x + math.floor((w - btnW) / 2)
  children[#children + 1] = {
    type = "button",
    x = btnX,
    y = cursorY,
    w = btnW,
    text = pageText(i18n, "refresh_graph", "Refresh Graph"),
    press = function()
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  }

  cursorY = cursorY + btnH + 10

  -- ── 3. 9 Throttle Points Inputs ───────────────────────────────────────────
  local gap = 4
  local fieldW = math.floor((gw - (gap * (FIELD_COUNT - 1))) / FIELD_COUNT)
  local labelH = (Controls and Controls.LABEL_H) or (lvgl and lvgl.LCD_SCALE and math.floor(21 * lvgl.LCD_SCALE + 0.5)) or 21
  local editH = (lvgl and lvgl.UI_ELEMENT_HEIGHT) or (Controls and Controls.CTRL_H) or 32

  for i = 1, FIELD_COUNT do
    local cellX = gx + (i - 1) * (fieldW + gap)

    -- Step Label (e.g. 0%, 12%, 25%...)
    children[#children + 1] = {
      type = "label",
      x = cellX,
      y = cursorY,
      w = fieldW,
      text = THROTTLE_STEPS[i] or ("P" .. tostring(i)),
      color = Palette.text,
      font = SMLSIZE,
      align = CENTER
    }

    -- Number Edit
    local pointIndex = i
    children[#children + 1] = {
      type = "numberEdit",
      x = cellX,
      y = cursorY + labelH + 6,
      w = fieldW,
      min = 0,
      max = 100,
      active = function() return true end,
      get = function()
        return ui.config.curve[pointIndex] or 0
      end,
      set = function(val)
        if not canEdit() then return end
        ui.edited[pointIndex] = true
        ui.config.curve[pointIndex] = clampPercent(val)
        ui.dirty = true
      end,
      display = function(val)
        return tostring(clampPercent(val)) .. "%"
      end
    }
  end

  cursorY = cursorY + labelH + 6 + editH + 14

  if ui.dirty then
    children[#children + 1] = {
      type = "label",
      x = x + 16, y = cursorY,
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
  -- The firmware takes the governor configuration over only as it starts (governorInit()).
  return Reader.saveRecord(ui, RECORD, mergeCurve, "changed")
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/governor/curves/help.lua")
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
  end
  Controls = nil
  Common = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
