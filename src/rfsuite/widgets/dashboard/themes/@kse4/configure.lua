local function loadModule(path)
  local chunk = assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))
  return chunk()
end

local Controls = loadModule("ui/controls.lua")
local DashboardLib
local ThemeSettings = loadModule("app/pages/settings/dashboard/theme_settings_io.lua")
local FieldsForm = loadModule("app/pages/settings/dashboard/fields_form.lua")
local BatteryLevels = loadModule("app/pages/settings/dashboard/battery_levels.lua")

-- The settings page loads this file for the theme it is configuring and hands that theme
-- to the factory below, so a copy of this theme under RFSUITE/user/dashboard stores its
-- values under its own key prefix instead of this one's. The literal is the fallback for
-- a caller that passes no theme.
local THEME_PATH = "system/@kse4"

-- The Look page: the levels the battery turns amber and red at, the fuel bar and the fuel left after the flight alike. Until
-- the pilot sets one it is the radio's.
local THEME_DEFAULTS = { fuel_warn = "suite", fuel_crit = "suite" }

-- The pages init.lua declares beside Look: what the tiles of each phase show, and the keys.
local PHASES = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }

local ui = {
  loaded = false,
  -- The page the settings page opened, nil for the whole form of a host without pages.
  page = nil,
  form = nil,
  -- The two levels as they are stored, by key.
  values = {},
}

local function loadConfig(prefs)
  if ui.loaded then return end

  local cfg = ThemeSettings.load(DashboardLib, prefs, THEME_PATH, THEME_DEFAULTS, ui)
  ui.cfg = cfg

  ui.values.fuel_warn, ui.values.fuel_crit = cfg.fuel_warn, cfg.fuel_crit
  ui.levels = BatteryLevels.common(prefs)

  ui.loaded = true
end

local function saveConfig(ctx)
  -- A page saves what it shows and nothing else: the shared form's page its own values, Look
  -- (or the whole form, on a host without pages) the theme's.
  if ui.form and ui.form.owns(ui.page) then
    return ThemeSettings.save(DashboardLib, ctx, THEME_PATH, ui, ui.form.save())
  end
  return ThemeSettings.save(DashboardLib, ctx, THEME_PATH, ui, { fuel_warn = ui.values.fuel_warn, fuel_crit = ui.values.fuel_crit })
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

local function settingText(i18n, key, fallback)
  if i18n and i18n.t then
    local text = i18n.t(key)
    if text and text ~= key and text ~= "" then return text end
  end
  return fallback
end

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
  Controls.appendSectionHeader(children, x, y, w, settingText(ctx.i18n, "widgets.dashboard.battery", "Battery"), true, function() end)
  BatteryLevels.append(Controls, children, x, y + Controls.SECTION_H, w, ui.values, "fuel_warn", "fuel_crit",
    { common = ui.levels })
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
