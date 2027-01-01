local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local Controls = nil
local Common = nil

-- ─── Config schema ───────────────────────────────────────────────────────────
-- Single source of truth for all persisted settings.
-- To add a setting: one entry here — loading and saving are automatic.
--   type "bool"   → stored/restored as boolean, default must be true/false
--   type "number" → stored/restored via tonumber(), default must be a number

-- The schema is what is loaded, defaulted and SAVED. A control the page draws whose key is not
-- in here is read from nothing, written to nothing and lost when the page closes -- which is
-- what happened to `save_confirm`: it is in SAFETY_ITEMS below, so it is drawn and it can be
-- toggled, and neither `copyFromPrefs` nor `onSave` ever touched it, because both walk this
-- table. The comment those two carry -- "no manual field list" -- is true of them and was not
-- true of the page, because the page had a second list.
local CONFIG_SCHEMA = {
  { key = "user_level",                   type = "string", lower = true, default = "beginner" },
  { key = "save_confirm",                 type = "bool",   default = true   },
  { key = "save_armed_warning",           type = "bool",   default = true   },
  { key = "reload_confirm",               type = "bool",   default = true   },
  { key = "color_scheme",                 type = "string", lower = true, default = "light" },
  { key = "menu_style",                   type = "string", lower = true, default = "card" },
  { key = "preview_setup_wizard",         type = "bool",   default = false  },
  { key = "preview_inflight_tuning",      type = "bool",   default = false  },
  { key = "developer_tools",              type = "bool",   default = false  },
}

-- Build ui.config defaults from schema so there is no second place to update.
local function buildDefaultConfig()
  local cfg = {}
  for _, field in ipairs(CONFIG_SCHEMA) do
    cfg[field.key] = field.default
  end
  return cfg
end

-- ─── State ────────────────────────────────────────────────────────────────────

local ui = {
  loaded = false,
  dirty = false,
  sections = {
    safety      = true,
    appearance  = false,
    preview     = false,
    development = false,
  },
  config = buildDefaultConfig()
}

ui.runtime = nil

-- ─── Helpers ─────────────────────────────────────────────────────────────────

local t = nil
local pageI18n = nil

local function ensureDeps()
  if not Common then
    Common = loadModule("app/pages/settings/common.lua")
  end
  if not Controls then
    Controls = loadModule("ui/controls.lua")
  end
  if not ui.runtime then
    ui.runtime = Common.createFormRuntime(ui)
    ui.runtime.valueGetters = {}
    ui.runtime.valueSetters = {}
  end
  if not t then
    t = Common.pageT("settings_general")
  end
end

-- Loads all settings from preferences using the schema — no manual field list.
local function copyFromPrefs(prefs)
  Common.readSettings(prefs, "general", CONFIG_SCHEMA, ui.config)
  -- Settings that were not read, or a broken file: shown as the menu takes it (lib/preferences.lua).
  if type(prefs) == "table" and prefs.levelUnknown and (type(prefs.general) ~= "table" or prefs.general.user_level == nil) then
    ui.config.user_level = "advanced"
  end
end

local function ensureLoaded(prefs)
  if ui.loaded then return end
  copyFromPrefs(prefs)
  ui.loaded = true
end

local function getValueGetter(key)
  local getter = ui.runtime.valueGetters[key]
  if getter then return getter end

  getter = function()
    return ui.config[key]
  end
  ui.runtime.valueGetters[key] = getter
  return getter
end

local function getValueSetter(key)
  local setter = ui.runtime.valueSetters[key]
  if setter then return setter end

  setter = function(value)
    if ui.config[key] == value then return end
    ui.config[key] = value
  end
  ui.runtime.valueSetters[key] = setter
  return setter
end

-- ─── The user level ──────────────────────────────────────────────────────────
-- The page's first row, above the sections, so that a pilot who misses a page finds it. A value the
-- list does not hold counts as the default everywhere (lib/preferences.lua), and so it does here.
local LEVELS = { beginner = true, intermediate = true, advanced = true }

local function buildUserLevel(cursorY, children, x, w, i18n)
  return cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    t(i18n, "user_level", "User level"),
    {
      { value = "beginner", label = t(i18n, "user_level_beginner", "Beginner") },
      { value = "intermediate", label = t(i18n, "user_level_intermediate", "Intermediate") },
      { value = "advanced", label = t(i18n, "user_level_advanced", "Advanced") },
    },
    LEVELS[ui.config.user_level] and ui.config.user_level or "beginner",
    ui.runtime.getValueSetter("user_level"),
    { helpText = t(i18n, "help_user_level", "How much of the menu shows. Beginner: what a first setup needs. Intermediate adds the pages for tuning and checking, Advanced all others. Nothing hidden loses its setting.") }
  )
end

-- ─── Section content builders ────────────────────────────────────────────────
-- Signature: (cursorY, children, x, w, i18n, requestRebuild) -> newCursorY

local SAFETY_ITEMS = {
  { key = "save_confirm",                 labelKey = "save_confirm",                 fallback = "Confirm on Save" },
  { key = "save_armed_warning",           labelKey = "save_armed_warning",           fallback = "Show Disarm Warning on Save/Reload" },
  { key = "reload_confirm",               labelKey = "reload_confirm",               fallback = "Confirm on Reload" },
}

local function buildSafety(cursorY, children, x, w, i18n)
  -- One complete literal key each, the form the packager translates in place.
  local help = {
    save_confirm = t(i18n, "help_save_confirm", "Asks before a Save writes to the flight controller."),
    save_armed_warning = t(i18n, "help_save_armed_warning", "Warns before a Save or Reload while the model is armed."),
    reload_confirm = t(i18n, "help_reload_confirm", "Asks before a Reload replaces edits that are not saved."),
  }
  for _, item in ipairs(SAFETY_ITEMS) do
    local k = item.key
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
      t(i18n, item.labelKey, item.fallback),
      ui.runtime.getBoolGetter(k),
      ui.runtime.getBoolSetter(k),
      { helpText = help[k] }
    )
  end
  return cursorY
end

-- The colours of the dashboard's quick menu and the pages it opens (widgets/dashboard/menu_look.lua),
-- of its loading and standby screens, and of the tool's start screen.
-- The widget reads the value with its reload of the preferences file.
local function buildAppearance(cursorY, children, x, w, i18n)
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    t(i18n, "color_scheme", "Color scheme"),
    {
      { value = "light", label = t(i18n, "color_scheme_light", "Light") },
      { value = "dark", label = t(i18n, "color_scheme_dark", "Dark") },
    },
    ui.config.color_scheme,
    ui.runtime.getValueSetter("color_scheme"),
    { helpText = t(i18n, "help_color_scheme", "Light or dark colors for the whole tool and the radio's own controls while it is open, the dashboard's quick menu and its pages, the loading and standby screens and the helicopter setup wizard.") }
  )
  cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
    t(i18n, "menu_style", "Menu style"),
    {
      { value = "card", label = t(i18n, "menu_style_card", "Card") },
      { value = "rotary", label = t(i18n, "menu_style_rotary", "Rotary") },
    },
    ui.config.menu_style,
    ui.runtime.getValueSetter("menu_style"),
    { helpText = t(i18n, "help_menu_style", "Card: a button for each entry. Rotary: two rolling lists for the wheel or a finger. Sets the quick menu and the battery picker, on every theme.") }
  )
  return cursorY
end

-- ─── Preview features ────────────────────────────────────────────────────────
-- A preview feature is in the tree but not finished. It stays hidden until it is switched on
-- here, one switch per feature and no master switch, so that what is unfinished is only seen by
-- somebody who has said they want to see it. Turning one on asks once; turning it off does not.
--
-- To put a feature behind this: one entry below, one key in CONFIG_SCHEMA and in the preference
-- defaults, the matching condition published in onSave, and `visibleWhen` on its menu entry.
--
-- The label and the confirmation are each a key and fallback pair in the form the packager
-- translates in place, and each fallback is one literal on one line: a string joined with `..`
-- is not one the packager reads, and an installed suite would show it in English.

local PREVIEW_ITEMS = {
  {
    key             = "preview_setup_wizard",
    labelKey        = "preview_setup_wizard",
    labelFallback   = "Setup Assistant",
    confirm         = {
      labelKey = "preview_confirm_setup_wizard",
      labelFallback = "The setup assistant is not finished. Its screens and their order can still change, and it can write to the flight controller. Check what it has written before you fly. Show it anyway?"
    }
  },
  {
    key             = "preview_inflight_tuning",
    labelKey        = "preview_inflight_tuning",
    labelFallback   = "In-flight tuning",
    confirm         = {
      labelKey = "preview_confirm_inflight_tuning",
      labelFallback = "Not finished, and it changes the flight controller's parameters in flight. Show it anyway?"
    }
  },
}

local ConfirmDialog = nil
local confirmDialogTried = false

local function getConfirmDialog()
  if confirmDialogTried then return ConfirmDialog end
  confirmDialogTried = true
  local ok, mod = pcall(loadModule, "ui/confirm_dialog.lua")
  if ok and type(mod) == "table" and type(mod.show) == "function" then
    ConfirmDialog = mod
  end
  return ConfirmDialog
end

local previewSetters = {}

-- The switch draws itself from the getter, so a refused acknowledgement needs nothing written
-- back: the value never moved, and a repaint puts the switch where the value still is.
--
-- The setter is cached for the module's lifetime while ui.runtime is rebuilt on every visit, so
-- it resolves the runtime when it runs rather than closing over the one that existed when it was
-- created -- otherwise a page that has been closed and reopened would mark an abandoned runtime
-- dirty and ask a dead rebuild hook for the repaint.
local function getPreviewSetter(item)
  local setter = previewSetters[item.key]
  if setter then return setter end

  setter = function(nextVal)
    local apply = ui.runtime.getBoolSetter(item.key)
    if nextVal ~= true then
      apply(false)
      return
    end
    if ui.config[item.key] == true then
      return
    end

    local dialog = getConfirmDialog()
    if dialog then
      local ok, shown = pcall(dialog.show, {
        title = t(pageI18n, item.labelKey, item.labelFallback),
        message = t(pageI18n, item.confirm.labelKey, item.confirm.labelFallback),
        onConfirm = function() apply(true) end,
        onCancel = function()
          local rebuild = ui.runtime and ui.runtime.requestRebuild
          if rebuild then rebuild() end
        end,
        onFallback = function() apply(true) end
      })
      if ok and shown == true then return end
    end

    -- No confirm UI could be put up. The switch then does what it was asked to do: refusing it
    -- because the acknowledgement cannot be shown would leave the feature unreachable.
    apply(true)
  end

  previewSetters[item.key] = setter
  return setter
end

local function buildPreview(cursorY, children, x, w, i18n)
  local help = {
    preview_setup_wizard = t(i18n, "help_preview_setup_wizard", "Shows the unfinished setup assistant in the menu; it can write to the flight controller."),
    preview_inflight_tuning = t(i18n, "help_preview_inflight_tuning", "Shows the unfinished in-flight tuning surface, which changes parameters in flight."),
  }
  for _, item in ipairs(PREVIEW_ITEMS) do
    cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
      t(i18n, item.labelKey, item.labelFallback),
      ui.runtime.getBoolGetter(item.key),
      getPreviewSetter(item),
      { helpText = help[item.key] }
    )
  end
  return cursorY
end

local function buildDevelopment(cursorY, children, x, w, i18n)
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    t(i18n, "developer_tools", "Developer Tools"),
    ui.runtime.getBoolGetter("developer_tools"),
    ui.runtime.getBoolSetter("developer_tools"),
    { helpText = t(i18n, "help_developer_tools", "Shows the developer pages and tools in the menu.") }
  )
  return cursorY
end

-- ─── Section manifest ────────────────────────────────────────────────────────
-- Add new sections here — one entry, one builder function above, done.

local SECTIONS = {
  { key = "safety",      titleKey = "section_safety",      titleFallback = "Safety & Prompts", build = buildSafety      },
  { key = "appearance",  titleKey = "section_appearance",  titleFallback = "Appearance",       build = buildAppearance  },
  { key = "preview",     titleKey = "section_preview",     titleFallback = "Preview",          build = buildPreview     },
  { key = "development", titleKey = "section_development", titleFallback = "Development",      build = buildDevelopment },
}

-- ─── Module API ──────────────────────────────────────────────────────────────

function M.getHeaderActions()
  ensureDeps()
  return { save = true, help = true }
end

function M.onReload(ctx)
  ensureDeps()
  copyFromPrefs(ctx.preferences)
  ui.dirty = false
end

function M.onSave(ctx)
  ensureDeps()
  Common.saveRadio(ctx, ui, "general", ui.config, CONFIG_SCHEMA, { onSaved = function()
    if ctx.menu and ctx.menu.setCondition then
      ctx.menu.setCondition("developerTools", ui.config.developer_tools == true)
      ctx.menu.setCondition("previewSetupWizard", ui.config.preview_setup_wizard == true)
      ctx.menu.setCondition("previewInflightTuning", ui.config.preview_inflight_tuning == true)
      _G.rfsuite.Log.emit("rfsuite.settings", "user level saved: " .. tostring(ui.config.user_level), "info")
    end
  end })
end

function M.build(ctx)
  ensureDeps()
  ensureLoaded(ctx.preferences)

  local children       = ctx.children
  local x, w          = ctx.x, ctx.w
  local i18n           = ctx.i18n
  pageI18n             = i18n
  ui.runtime.setRequestRebuild(ctx.requestRebuild)
  local cursorY        = buildUserLevel(ctx.y, children, x, w, i18n) + 10

  for i, section in ipairs(SECTIONS) do
    if i > 1 then cursorY = cursorY + 10 end

    local key = section.key
    Controls.appendSectionHeader(children, x, cursorY, w,
      t(i18n, section.titleKey, section.titleFallback),
      ui.sections[key],
      ui.runtime.getSectionToggleHandler(key)
    )

    cursorY = cursorY + Controls.SECTION_H
    if ui.sections[key] then
      cursorY = section.build(cursorY, children, x, w, i18n)
    end
  end
end

function M.onClose()
  Common.resetPageState(ui)
  Controls = nil
  Common = nil
  t = nil
  pageI18n = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
