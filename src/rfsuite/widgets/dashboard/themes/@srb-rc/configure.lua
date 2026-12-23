local function loadModule(path)
  local chunk = assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))
  return chunk()
end

local Controls = loadModule("ui/controls.lua")
local DashboardLib
local ThemeSettings = loadModule("app/pages/settings/dashboard/theme_settings_io.lua")
local FieldsForm = loadModule("app/pages/settings/dashboard/fields_form.lua")

-- The settings page loads this file for the theme it is configuring and hands that theme
-- to the factory below, so a copy of this theme under RFSUITE/user/dashboard stores its
-- values under its own key prefix instead of this one's. The literal is the fallback for
-- a caller that passes no theme.
local THEME_PATH = "system/@srb-rc"
local THEME_DEFAULTS = {
  bec_warn = 6.5,
  esctemp_warn = 90,
  esctemp_max = 200,
}

-- The pages init.lua declares beside Look: what the tiles of each phase show, and the keys.
local PHASES = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }

local ui = {
  loaded = false,
  -- The page the settings page opened, nil for the whole form of a host without pages.
  page = nil,
  form = nil,
  config = {
    bec_warn_tenths = 65,
    esctemp_warn = 90,
    esctemp_max = 200,
  }
}

local function clamp(value, minValue, maxValue)
  if value < minValue then return minValue end
  if value > maxValue then return maxValue end
  return value
end

local function loadConfig(prefs)
  if ui.loaded then return end

  local cfg = ThemeSettings.load(DashboardLib, prefs, THEME_PATH, THEME_DEFAULTS, ui)
  ui.cfg = cfg

  ui.config.bec_warn_tenths = math.floor(((tonumber(cfg.bec_warn) or THEME_DEFAULTS.bec_warn) * 10) + 0.5)
  ui.config.esctemp_warn = tonumber(cfg.esctemp_warn) or THEME_DEFAULTS.esctemp_warn
  ui.config.esctemp_max = tonumber(cfg.esctemp_max) or THEME_DEFAULTS.esctemp_max

  ui.config.bec_warn_tenths = clamp(ui.config.bec_warn_tenths, 50, 150)
  ui.config.esctemp_max = clamp(ui.config.esctemp_max, 1, 200)
  ui.config.esctemp_warn = clamp(ui.config.esctemp_warn, 0, ui.config.esctemp_max - 1)

  ui.loaded = true
end

local function saveConfig(ctx)
  -- A page saves what it shows and nothing else: the shared form's page its own values, Look
  -- (or the whole form, on a host without pages) the theme's.
  if ui.form and ui.form.owns(ui.page) then
    return ThemeSettings.save(DashboardLib, ctx, THEME_PATH, ui, ui.form.save())
  else
    return ThemeSettings.save(DashboardLib, ctx, THEME_PATH, ui, {
      bec_warn = (tonumber(ui.config.bec_warn_tenths) or 65) / 10,
      esctemp_warn = tonumber(ui.config.esctemp_warn) or THEME_DEFAULTS.esctemp_warn,
      esctemp_max = tonumber(ui.config.esctemp_max) or THEME_DEFAULTS.esctemp_max,
    })
  end
end

local function getBecWarn()
  return tonumber(ui.config.bec_warn_tenths) or 65
end

local function setBecWarn(value)
  ui.config.bec_warn_tenths = clamp(tonumber(value) or 65, 50, 150)
end

local function getEscWarn()
  local maxAllowed = (tonumber(ui.config.esctemp_max) or 200) - 1
  return clamp(tonumber(ui.config.esctemp_warn) or 90, 0, maxAllowed)
end

local function setEscWarn(value)
  local maxAllowed = (tonumber(ui.config.esctemp_max) or 200) - 1
  ui.config.esctemp_warn = clamp(tonumber(value) or 90, 0, maxAllowed)
end

local function getEscMax()
  local minAllowed = (tonumber(ui.config.esctemp_warn) or 90) + 1
  return clamp(tonumber(ui.config.esctemp_max) or 200, minAllowed, 200)
end

local function setEscMax(value)
  local minAllowed = (tonumber(ui.config.esctemp_warn) or 90) + 1
  ui.config.esctemp_max = clamp(tonumber(value) or 200, minAllowed, 200)
end

local M = {}

-- Reads and saves the model's values through edit_target.lua, so its settings can be edited for any
-- model the card holds a store for, connected or not.
M.offlineEdit = true

function M.getHeaderActions()
  return { save = true, help = false }
end


function M.onReload(ctx)
  ui.loaded = false
  loadConfig(ctx.preferences)
  return true
end

M.onSave = saveConfig

function M.build(ctx)
  ui.page = ctx and ctx.page and ctx.page.id or nil
  loadConfig(ctx.preferences)
  if ui.form and ui.form.owns(ui.page) then
    local dashboard = type(ctx.preferences) == "table" and ctx.preferences.dashboard or nil
    ui.form.build(ui.page, ctx.children, ctx.x, ctx.y, ctx.w, ui.cfg, dashboard)
    return
  end

  local children = ctx.children
  local x, y, w = ctx.x, ctx.y, ctx.w
  local cursorY = y

  local i18n = ctx.i18n
  local becWarnLabel = "BEC Warning"
  local escWarnLabel = "ESC Warning"
  local escMaxLabel = "ESC Max"
  if i18n and i18n.t then
    local becWarnTranslated = i18n.t("widgets.dashboard.bec_warning")
    if becWarnTranslated and becWarnTranslated ~= "widgets.dashboard.bec_warning" and becWarnTranslated ~= "" then
      becWarnLabel = becWarnTranslated
    end
    local escWarnTranslated = i18n.t("widgets.dashboard.esc_warning")
    if escWarnTranslated and escWarnTranslated ~= "widgets.dashboard.esc_warning" and escWarnTranslated ~= "" then
      escWarnLabel = escWarnTranslated
    end
    local escMaxTranslated = i18n.t("widgets.dashboard.esc_max")
    if escMaxTranslated and escMaxTranslated ~= "widgets.dashboard.esc_max" and escMaxTranslated ~= "" then
      escMaxLabel = escMaxTranslated
    end
  end

  Controls.appendSectionHeader(children, x, cursorY, w, "@SRB-RC", true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, becWarnLabel, {
    min = 50,
    max = 150,
    get = getBecWarn,
    set = setBecWarn,
    display = function(value)
      return string.format("%.1fV", (tonumber(value) or 65) / 10)
    end
  })

  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, escWarnLabel, {
    min = 0,
    max = 199,
    get = getEscWarn,
    set = setEscWarn,
    display = function(value)
      return string.format("%d°C", tonumber(value) or 90)
    end
  })

  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, escMaxLabel, {
    min = 1,
    max = 200,
    get = getEscMax,
    set = setEscMax,
    display = function(value)
      return string.format("%d°C", tonumber(value) or 200)
    end
  })
end

return function(ctx)
  DashboardLib = ctx and ctx.dashboardLib or DashboardLib or loadModule("app/pages/settings/dashboard/lib.lua")
  local theme = ctx and ctx.theme
  if type(theme) == "table" and type(theme.path) == "string" and theme.path ~= "" then
    THEME_PATH = theme.path
  end
  -- The phase modules are read from where this file was loaded, so a copy of the theme on the
  -- card lists its own tiles.
  local folder = type(theme) == "table" and type(theme.configurePath) == "string"
    and string.match(theme.configurePath, "^(.*/)[^/]*$") or nil
  if folder then ui.form = FieldsForm.new(folder, PHASES) end
  ui.page = ctx and ctx.page and ctx.page.id or nil
  return M
end
