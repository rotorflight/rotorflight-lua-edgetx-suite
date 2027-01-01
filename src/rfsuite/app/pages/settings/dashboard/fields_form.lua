--[[
  The settings pages every theme that declares boxes shares: one page per flight phase, listing
  the tiles whose value the pilot can choose (widgets/dashboard/fields.lua), a Keys page
  binding the full-screen keys to the host's actions (widgets/dashboard/keys.lua), and an Info
  bar page choosing what the bar across the top of the full screen shows
  (widgets/dashboard/fullscreen_controls.lua `appendBar`).

  A theme's configure.lua makes one form, hands it the page the settings page opened, and lets
  it build and save that page; the theme's own settings stay its own. The form reads a phase
  module only for the page that lists it, so the theme's other pages load nothing of it.
]]

local function loadModule(path)
  local chunk = assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))
  return chunk()
end

local Controls = loadModule("ui/controls.lua")
local Fields = loadModule("widgets/dashboard/fields.lua")
local GlobalKeys = loadModule("widgets/dashboard/keys.lua")

local M = {}

local KEY_NAMES = { pageDown = "PAGE >", pageUp = "PAGE <", mdl = "MDL", sys = "SYS", tele = "TELE" }

-- The Info bar page: the side the buttons sit on, then what each position of the bar shows. The
-- keys, the choices and their defaults are the ones the runtime reads
-- (widgets/dashboard/fullscreen_controls.lua `M.layout`).
local BAR_SIDES = {
  { value = "left", label = "@i18n(app.pages.settings_dashboard_settings.bar_buttons_left)@" },
  { value = "right", label = "@i18n(app.pages.settings_dashboard_settings.bar_buttons_right)@" },
}
local BAR_CHOICES = {
  { value = "none", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_none)@" },
  { value = "clock", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_clock)@" },
  { value = "battery_icon", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_battery_icon)@" },
  { value = "battery_percent", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_battery_percent)@" },
  { value = "battery_volts", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_battery_volts)@" },
  { value = "link_bars", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_link_bars)@" },
  { value = "link_value", label = "@i18n(app.pages.settings_dashboard_settings.bar_item_link_value)@" },
}
local BAR_SIDE_PREF = "bar_buttons"
local BAR_SLOT_DEFAULTS = { "battery_icon", "clock", "link_bars", "none", "none", "none" }

local function barValue(value, choices, default)
  for i = 1, #choices do
    if choices[i].value == value then return value end
  end
  return default
end

-- One option list per catalogue, made once: the page builds a combo per tile from the same list.
local OPTIONS = {}
local function optionsOf(list)
  local options = OPTIONS[list]
  if options == nil then
    options = {}
    for i = 1, #list do options[i] = { value = list[i].id, label = list[i].label } end
    OPTIONS[list] = options
  end
  return options
end

-- What a phase module's boxes evaluate to on the settings page. A theme that builds its boxes in
-- a function reads its configuration from the state it is handed; the page hands it the theme's
-- configuration, the colour scheme and the units as the widget would and nothing else, which is all a box's source
-- depends on.
--
-- Opened from the dashboard the page is built inside one widget call, and EdgeTX raises the
-- instruction limit once per call and then lets the call run on. A stop that lands inside one of
-- the pcalls here says nothing about the module, so it is raised on rather than read as a phase
-- with no boxes: the build is stopped and built again on the next pass, where a page with no rows
-- would otherwise stand for the whole visit.
local function raiseLimitStop(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  local stop
  if type(fn) == "function" then
    stop = fn(err) == true
  else
    stop = type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
  end
  if stop then error(err, 0) end
end

local function phaseBoxes(folder, file, config)
  local chunk = loadScript(folder .. file, "t")
  if type(chunk) ~= "function" then return nil end
  local ThemeApi = loadModule("widgets/dashboard/theme_api.lua")
  local ok, module = pcall(chunk, ThemeApi.of(folder))
  if not ok then raiseLimitStop(module) end
  if not ok or type(module) ~= "table" then return nil end
  local boxes = module.boxes
  if type(boxes) == "function" then
    local built
    local scheme, units, fuelLevels = ThemeApi.choices(_G.rfsuite.preferences)
    ok, built = pcall(boxes, nil, { themeConfig = config or {}, scheme = scheme, units = units, fuelLevels = fuelLevels })
    if not ok then raiseLimitStop(built) end
    boxes = ok and built or nil
  end
  return type(boxes) == "table" and boxes or nil
end

--- A form for one theme. `folder` is the theme's own folder as the settings page loads it
--- (ending in "/"), `phases` the phase pages it shows: `{ preflight = "preflight.lua", ... }`, `actions` what a key may do
--- there beside the host's actions: a list of `{ value, label }`. The widget does not know those, the theme binds them.
function M.new(folder, phases, actions)
  local keyOptions = GlobalKeys.THEME_OPTIONS
  if type(actions) == "table" then
    local taken = {}
    keyOptions = {}
    for i = 1, #GlobalKeys.THEME_OPTIONS do
      keyOptions[i] = GlobalKeys.THEME_OPTIONS[i]
    end
    -- Every word the host has an action for, also those it does not offer here.
    for i = 1, #GlobalKeys.OPTIONS do taken[GlobalKeys.OPTIONS[i].value] = true end
    for i = 1, #actions do
      local action = actions[i]
      local value, label = type(action) == "table" and action.value, type(action) == "table" and action.label
      if type(value) == "string" and type(label) == "string" and not taken[value] then
        keyOptions[#keyOptions + 1], taken[value] = { value = value, label = label }, true
      end
    end
    local Log = _G.rfsuite.Log
    if Log then
      Log.emitf("rfsuite.settings.theme", "debug", "%s: %d key actions of its own, %d taken", folder, #actions,
        #keyOptions - #GlobalKeys.THEME_OPTIONS)
    end
  end
  local form = { folder = folder, phases = phases or {}, rows = nil, phase = nil, values = {} }

  --- The rows of `phase`, read from its module once per page visit; `config` is the theme's
  --- configuration as last loaded, for a theme that builds its boxes from it.
  function form.rowsFor(phase, config)
    if form.phase == phase and form.rows ~= nil then return form.rows end
    local file = form.phases[phase]
    local boxes = file and phaseBoxes(form.folder, file, config) or nil
    -- Both together, once the rows are made: a read stopped part way leaves the previous phase's
    -- rows standing under their own phase, not under this one.
    form.rows = Fields.rows(boxes, phase)
    form.phase = phase
    return form.rows
  end

  --- The defaults of `page`'s settings, for the theme's defaults table: a tile's own value for a
  --- phase page, unbound for the Keys page. Registered with the library so a model's save drops
  --- a choice equal to the standard instead of storing it.
  function form.defaults(page, config, into)
    into = into or {}
    if page == "keys" then
      for i = 1, #GlobalKeys.THEME_KEYS do into[GlobalKeys.THEME_KEYS[i].pref] = "none" end
    elseif page == "bar" then
      into[BAR_SIDE_PREF] = "left"
      for i = 1, #BAR_SLOT_DEFAULTS do into["bar_slot" .. i] = BAR_SLOT_DEFAULTS[i] end
    elseif form.phases[page] then
      local rows = form.rowsFor(page, config)
      for i = 1, #rows do
        if rows[i].default ~= nil then into[rows[i].key] = rows[i].default end
      end
    end
    return into
  end

  --- Take `page`'s values out of `config`, the theme's configuration as the library read it.
  function form.load(page, config)
    form.values = {}
    if type(config) ~= "table" then return end
    if page == "keys" then
      for i = 1, #GlobalKeys.THEME_KEYS do
        local pref = GlobalKeys.THEME_KEYS[i].pref
        form.values[pref] = config[pref] or "none"
      end
    elseif page == "bar" then
      form.values[BAR_SIDE_PREF] = barValue(config[BAR_SIDE_PREF], BAR_SIDES, "left")
      for i = 1, #BAR_SLOT_DEFAULTS do
        local pref = "bar_slot" .. i
        form.values[pref] = barValue(config[pref], BAR_CHOICES, BAR_SLOT_DEFAULTS[i])
      end
    elseif form.phases[page] then
      local rows = form.rowsFor(page, config)
      for i = 1, #rows do form.values[rows[i].key] = config[rows[i].key] or rows[i].default end
    end
  end

  --- The values to save for the page last loaded, for DashboardLib.setThemeConfig.
  function form.save()
    return form.values
  end

  --- Whether `page` is one of the form's.
  function form.owns(page)
    return page == "keys" or page == "bar" or form.phases[page] ~= nil
  end

  --- Build `page` into `children` from `cursorY`; answers the cursor after it.
  function form.build(page, children, x, cursorY, w, config, dashboard)
    if page == "keys" then
      for i = 1, #GlobalKeys.THEME_KEYS do
        local entry = GlobalKeys.THEME_KEYS[i]
        local pref = entry.pref
        local label = "@i18n(app.pages.settings_dashboard_settings.theme_key)@ " .. (KEY_NAMES[entry.id] or entry.id)
        -- A key the radio-wide Keys page holds for every theme is marked and cannot be changed:
        -- what this page stored for it would have no effect.
        local held = GlobalKeys.global(dashboard, entry.id) ~= "theme"
        if held then label = label .. " " .. "@i18n(app.pages.settings_dashboard_settings.theme_key_global)@" end
        local opts = { helpText = "@i18n(app.pages.settings_dashboard_settings.theme_key_help)@" }
        if held then opts.active = false end
        cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w, label,
          keyOptions, form.values[pref] or "none",
          function(value) if type(value) == "string" then form.values[pref] = value end end,
          opts)
      end
      return cursorY
    end

    if page == "bar" then
      cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
        "@i18n(app.pages.settings_dashboard_settings.bar_buttons)@",
        BAR_SIDES, form.values[BAR_SIDE_PREF] or "left",
        function(value) if type(value) == "string" then form.values[BAR_SIDE_PREF] = value end end,
        { helpText = "@i18n(app.pages.settings_dashboard_settings.bar_buttons_help)@" })
      for i = 1, #BAR_SLOT_DEFAULTS do
        local pref = "bar_slot" .. i
        local label = "@i18n(app.pages.settings_dashboard_settings.bar_slot)@ " .. i
        cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w, label,
          BAR_CHOICES, form.values[pref] or BAR_SLOT_DEFAULTS[i],
          function(value) if type(value) == "string" then form.values[pref] = value end end,
          { helpText = "@i18n(app.pages.settings_dashboard_settings.bar_slot_help)@" })
      end
      return cursorY
    end

    local rows = form.rowsFor(page, config)
    for i = 1, #rows do
      local row = rows[i]
      local key = row.key
      local label = row.title or row.defaultLabel or "@i18n(app.pages.settings_dashboard_settings.field_tile)@"
      local help = (row.list == Fields.STATS)
        and "@i18n(app.pages.settings_dashboard_settings.field_help_stats)@"
        or "@i18n(app.pages.settings_dashboard_settings.field_help_live)@"
      cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w, label,
        optionsOf(row.list), form.values[key],
        function(value) if type(value) == "string" then form.values[key] = value end end,
        { helpText = help })
    end
    return cursorY
  end

  return form
end

return M
