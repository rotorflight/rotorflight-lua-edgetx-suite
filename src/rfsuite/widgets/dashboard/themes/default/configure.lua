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
local THEME_PATH = "system/default"
local THEME_DEFAULTS = {
  v_min = 18.0,
  v_max = 25.2,
  -- Colour the link quality box amber and red at the Link Quality announcement's two levels
  -- (preflight.lua and inflight.lua read them off `state.alerts`). Off, so the box draws as it
  -- always did until the pilot asks for it.
  link_colors = false,
}

-- The pages init.lua declares beside Look: what the tiles of each phase show, and the keys.
local PHASES = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }

local ui = {
  loaded = false,
  -- The page the settings page opened, nil for the whole form of a host without pages.
  page = nil,
  form = nil,
  config = {
    v_min_tenths = 180,
    v_max_tenths = 252,
    link_colors = false,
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
  local vMin = tonumber(cfg.v_min) or THEME_DEFAULTS.v_min
  local vMax = tonumber(cfg.v_max) or THEME_DEFAULTS.v_max

  vMin = clamp(vMin, 5.0, 64.9)
  vMax = clamp(vMax, vMin + 0.1, 65.0)

  ui.config.v_min_tenths = math.floor((vMin * 10) + 0.5)
  ui.config.v_max_tenths = math.floor((vMax * 10) + 0.5)
  ui.config.link_colors = cfg.link_colors == true
  ui.voltageEdited = false
  ui.loaded = true
end

local function saveConfig(ctx)
  -- A page saves what it shows and nothing else: the shared form's page its own values, Look
  -- (or the whole form, on a host without pages) the theme's.
  if ui.form and ui.form.owns(ui.page) then
    return ThemeSettings.save(DashboardLib, ctx, THEME_PATH, ui, ui.form.save())
  else
    return ThemeSettings.save(DashboardLib, ctx, THEME_PATH, ui, {
      v_min = (tonumber(ui.config.v_min_tenths) or 180) / 10,
      v_max = (tonumber(ui.config.v_max_tenths) or 252) / 10,
      link_colors = ui.config.link_colors == true,
    }, { voltageEdited = ui.voltageEdited == true })
  end
end

local function getMin()
  local current = tonumber(ui.config.v_min_tenths) or 180
  local maxAllowed = (tonumber(ui.config.v_max_tenths) or 252) - 1
  return clamp(current, 50, maxAllowed)
end

local function setMin(value)
  local maxAllowed = (tonumber(ui.config.v_max_tenths) or 252) - 1
  local nextValue = clamp(tonumber(value) or 180, 50, maxAllowed)
  if ui.config.v_min_tenths ~= nextValue then
    ui.voltageEdited = true
    ui.config.v_min_tenths = nextValue
  end
end

local function getMax()
  local current = tonumber(ui.config.v_max_tenths) or 252
  local minAllowed = (tonumber(ui.config.v_min_tenths) or 180) + 1
  return clamp(current, minAllowed, 650)
end

local function setMax(value)
  local minAllowed = (tonumber(ui.config.v_min_tenths) or 180) + 1
  local nextValue = clamp(tonumber(value) or 252, minAllowed, 650)
  if ui.config.v_max_tenths ~= nextValue then
    ui.voltageEdited = true
    ui.config.v_max_tenths = nextValue
  end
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

  local children = ctx.children
  local x, y, w = ctx.x, ctx.y, ctx.w
  local i18n = ctx.i18n
  local cursorY = y

  if ui.form and ui.form.owns(ui.page) then
    local dashboard = type(ctx.preferences) == "table" and ctx.preferences.dashboard or nil
    ui.form.build(ui.page, children, x, cursorY, w, ui.cfg, dashboard)
    return
  end

  local sectionTitle = "Default Theme Voltage"
  if i18n and i18n.t then
    local translated = i18n.t("app.pages.settings_dashboard_settings.section_default_voltage")
    if translated and translated ~= "app.pages.settings_dashboard_settings.section_default_voltage" and translated ~= "" then
      sectionTitle = translated
    end
  end

  Controls.appendSectionHeader(children, x, cursorY, w, sectionTitle, true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  local minLabel = "Min"
  local maxLabel = "Max"
  if i18n and i18n.t then
    local minTranslated = i18n.t("app.pages.settings_dashboard_settings.min")
    local maxTranslated = i18n.t("app.pages.settings_dashboard_settings.max")
    if minTranslated and minTranslated ~= "app.pages.settings_dashboard_settings.min" and minTranslated ~= "" then
      minLabel = minTranslated
    end
    if maxTranslated and maxTranslated ~= "app.pages.settings_dashboard_settings.max" and maxTranslated ~= "" then
      maxLabel = maxTranslated
    end
  end

  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, minLabel, {
    min = 50,
    max = 649,
    get = getMin,
    set = setMin,
    display = function(value)
      return string.format("%.1fV", (tonumber(value) or 180) / 10)
    end
  })

  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w, maxLabel, {
    min = 51,
    max = 650,
    get = getMax,
    set = setMax,
    display = function(value)
      return string.format("%.1fV", (tonumber(value) or 252) / 10)
    end
  })

  local linkTitle = "Default Theme Link Quality"
  local colorsLabel = "Colour at alert levels"
  if i18n and i18n.t then
    local title = i18n.t("app.pages.settings_dashboard_settings.section_default_link")
    if title and title ~= "app.pages.settings_dashboard_settings.section_default_link" and title ~= "" then
      linkTitle = title
    end
    local label = i18n.t("app.pages.settings_dashboard_settings.default_link_colors")
    if label and label ~= "app.pages.settings_dashboard_settings.default_link_colors" and label ~= "" then
      colorsLabel = label
    end
  end

  Controls.appendSectionHeader(children, x, cursorY, w, linkTitle, true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  Controls.appendRadioSwitch(children, x, cursorY, w, colorsLabel,
    function() return ui.config.link_colors == true end,
    function(value) ui.config.link_colors = value == true end)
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
