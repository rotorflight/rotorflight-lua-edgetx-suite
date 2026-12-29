-- The two rows that say when the battery on the dashboard turns yellow and red: Settings > Dashboard > Theme sets the pair
-- for the radio, and the themes with levels of their own (Urban, Deck, Grid, @KSE4) set theirs on their Look page, where the
-- first choice of a row follows the radio.
--
-- What a theme stores is widgets/dashboard/theme_api.lua's: the word SUITE_LEVEL, or the chosen level with its sign, "30%".
-- A value the page was handed and the pilot has not touched is saved as it came.

local function requireModule(path)
  if _G.rfsuite.require then return _G.rfsuite.require(path) end
  return assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))()
end

local ThemeApi = requireModule("widgets/dashboard/theme_api.lua")

-- A field has to show "As in the suite (30 %)", which the shared control's 172 px do not hold at the font of a large screen.
local FIELD_SHARE, FIELD_W = 0.42, 172

local M = {}

-- The step below 0 %, a theme's first choice: the radio's level.
local FOLLOW = -1

--- Appends both rows and answers the height they take. `config` holds the values under `lowKey` and `criticalKey`. With
--- `opts.common`, the radio's pair, the rows are a theme's and can follow it. Without it they are the radio's own and hold
--- plain numbers, with the texts behind their ? in `opts.low` and `opts.critical`. `opts.changed` is called after each change.
function M.append(Controls, children, x, y, w, config, lowKey, criticalKey, opts)
  local common = opts.common
  local follow = common and FOLLOW or nil

  local function row(label, help, get, key, limit, shared)
    local first = #children + 1
    local height = Controls.appendNumberField(children, x, y, w, label, {
      min = follow or 0, max = 100, helpText = help,
      get = get,
      set = function(value)
        if value == follow then
          config[key] = ThemeApi.SUITE_LEVEL
        else
          value = math.min(value, limit())
          config[key] = common and value .. "%" or value
        end
        local Log = _G.rfsuite.Log
        if Log and Log.emitf then Log.emitf("dashboard.levels", "trace", "%s set to %s", key, tostring(config[key])) end
        if opts.changed then opts.changed() end
      end,
      display = function(value)
        if value == follow then return "@i18n(app.pages.settings_dashboard_theme.battery_suite)@ (" .. shared .. " %)" end
        -- An open field turned past its limit keeps that figure and asks for the text alone.
        return math.min(value, limit()) .. " %"
      end,
    })
    -- The shared control appends the label, then the field.
    local text, field = children[first], children[first + 1]
    local grow = common and math.floor(w * FIELD_SHARE) - FIELD_W or 0
    if grow > 0 and field and field.type == "numberEdit" then
      field.x, field.w, text.w = field.x - grow, field.w + grow, text.w - grow
    end
    y = y + height
    return height
  end

  -- The yellow level the battery is drawn with.
  local function low() return (ThemeApi.fuelLevels(config[lowKey], nil, common)) end
  local lowHelp = opts.low and opts.low.helpText or "@i18n(app.pages.settings_dashboard_theme.help_battery_low_own)@"
  local criticalHelp = opts.critical and opts.critical.helpText or "@i18n(app.pages.settings_dashboard_theme.help_battery_critical_own)@"

  local used = row("@i18n(app.pages.settings_dashboard_settings.urban_fuel_low)@", lowHelp,
    function() return ThemeApi.level(config[lowKey]) or follow or low() end,
    lowKey, function() return 100 end, common and common.low)
  return used + row("@i18n(app.pages.settings_dashboard_settings.urban_fuel_crit)@", criticalHelp,
    -- Shown as it is drawn, at the yellow level where it stands above it; what is stored stays until the pilot moves it, so
    -- a yellow level that passes below it on its way does not take it along.
    function()
      local own = ThemeApi.level(config[criticalKey])
      if own == nil and follow then return follow end
      return math.min(own or ThemeApi.FUEL_CRITICAL, low())
    end,
    criticalKey, low, common and common.critical)
end

--- The radio's pair out of its settings, for `opts.common`.
function M.common(preferences)
  local _, _, levels = ThemeApi.choices(preferences)
  return levels
end

return M
