local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Common = nil
local Controls = nil
local DashboardLib = nil
local ThemeLoad = nil
local BatteryLevels = nil
local Log = nil

local M = {}

local DEBUG_PREFIX = "[dashboard.theme.page] "

-- Whether a debug line would be written, asked once where the page builds or reloads, so that a
-- line is formatted only when the log level lets it out. The callers hand over the pieces.
local debugOn = false

local function refreshDebug()
  debugOn = Log ~= nil and type(Log.wanted) == "function" and Log.wanted("debug") == true
end

local function debugLog(fmt, ...)
  if debugOn and Log then
    Log.emit("dashboard.theme.page", DEBUG_PREFIX .. string.format(fmt, ...), "debug")
  end
end

local ui = {
  loaded = false,
  dirty = false,
  config = {
    theme_preflight = nil,
    theme_inflight = nil,
    theme_postflight = nil,
    model_overrides = false,
    theme_per_phase = false,
  },
  themes = nil,
}

ui.runtime = nil
local t = nil

local function ensureDeps()
  if not Common then
    Common = loadModule("app/pages/settings/common.lua")
  end
  if not Controls then
    Controls = loadModule("ui/controls.lua")
  end
  if not DashboardLib then
    DashboardLib = loadModule("app/pages/settings/dashboard/lib.lua")
  end
  if not ThemeLoad then
    ThemeLoad = loadModule("app/pages/settings/dashboard/theme_load.lua")
  end
  if not BatteryLevels then
    BatteryLevels = loadModule("app/pages/settings/dashboard/battery_levels.lua")
  end
  if not Log then
    Log = loadModule("lib/log.lua")
  end
  if not ui.runtime then
    ui.runtime = Common.createFormRuntime(ui)
  end
  if not t then
    t = Common.pageT("settings_dashboard_theme")
  end
end

-- Every selection except the theme itself may legitimately be unset: a phase override that is not
-- given falls through to the theme of its own context.
local OPTIONAL_THEME_KEYS = {
  "theme_inflight",
  "theme_postflight",
}

local THEME_KEYS = { "theme_preflight" }
for i = 1, #OPTIONAL_THEME_KEYS do THEME_KEYS[#THEME_KEYS + 1] = OPTIONAL_THEME_KEYS[i] end

-- The dashboard's own theme for nothing stored (runtime.lua resolveThemePathForState, and the
-- default in lib/preferences.lua).
local DEFAULT_THEME = "system/default"

-- Whether a stored value selects a theme at all: "nil", "" and nil select none.
local function isSelection(path)
  return type(path) == "string" and path ~= "" and path ~= "nil"
end

-- The folder a stored path names, which is all that is known of a theme that is not installed.
local function folderOf(path)
  return string.match(path, "([^/]+)/*$") or path
end

-- The select value of a stored theme that is not installed. Not a theme id (those count from 1)
-- and not "Use theme above" / "Disabled" (0).
local NOT_INSTALLED_ID = -1

-- What each select stands on, resolved once per build: its theme, false for a stored theme that is
-- not installed, nil for no selection.
local selected = {}
-- The option lists built for a not-installed entry in this build, per shared list and stored path,
-- so that selects naming the same missing theme share one copy.
local ownOptions = {}
-- Whether a trace line would be written, asked once per build and only where a select stands on a
-- missing theme.
local traceOn = false

-- A stored theme that is not installed stays what it is: the dashboard draws Default for it, and
-- the page names it rather than showing another theme in its place, which a Save for any other
-- reason would then have written as the pilot's choice. Noted per select, with the stored path, so
-- that its entry stays offered after the pilot picks another theme and can be picked back.
local function resolveSelections()
  ownOptions = {}
  local noted = ui.notInstalled
  if not noted then
    noted = {}
    ui.notInstalled = noted
  end
  -- One pass over the list instead of one per select: a missing theme is a full scan each.
  local byPath = {}
  local themes = ui.themes or {}
  for i = 1, #themes do byPath[themes[i].path] = themes[i] end
  local newly = nil
  for i = 1, #THEME_KEYS do
    local key = THEME_KEYS[i]
    local value = ui.config[key]
    local theme = nil
    if isSelection(value) then
      -- One stored by the name of an entry that the shipped theme's stands for now (lib.lua, canonicalPath).
      theme = byPath[value] or byPath[DashboardLib.canonicalPath(value)] or false
      if theme == false and noted[key] == nil then
        noted[key] = value
        newly = (newly and (newly .. ", ") or "") .. key .. "=" .. value
      end
    end
    selected[key] = theme
  end
  traceOn = false
  if next(noted) ~= nil and Log and type(Log.wanted) == "function" then
    traceOn = Log.wanted("trace") == true
  end
  -- One line for every select newly found standing on a missing theme in this visit.
  if newly and Log and type(Log.emit) == "function" then
    Log.emit("dashboard.theme.page", DEBUG_PREFIX .. "stored theme not installed, kept: " .. newly, "warn")
  end
end

local function ensureLoaded(prefs)
  local src = (prefs and prefs.dashboard) or {}
  if ui.loaded then return end

  ui.notInstalled = {}
  -- Nothing stored ("nil" and "" included) is the dashboard's own default, system/default, whether
  -- or not it is listed: the widget draws it then (runtime.lua resolveThemePathForState), so the
  -- page shows that and a Save for another reason stores that, never whichever folder the scan
  -- listed first.
  ui.config.theme_preflight = isSelection(src.theme_preflight) and src.theme_preflight or DEFAULT_THEME
  ui.config.theme_inflight = src.theme_inflight or "nil"
  ui.config.theme_postflight = src.theme_postflight or "nil"
  ui.config.theme_per_phase = src.theme_per_phase == true
  -- What the radio's switch shows is what the dashboard does with it (lib.lua overridesAllowed):
  -- an absent switch allows per-model settings. It is written only once the pilot changes it, so a
  -- card written before the switch existed keeps every model as it was.
  ui.modelOverridesInferred = src.model_overrides == nil
  ui.config.model_overrides = DashboardLib.overridesAllowed(src)
  ui.modelOverridesShown = ui.config.model_overrides
  local levels = BatteryLevels.common(prefs)
  ui.config.battery_low, ui.config.battery_critical = levels.low, levels.critical

  ui.loaded = true
end

-- The select's value for a key, from what resolveSelections found in this build: its theme's id,
-- the not-installed entry for a stored theme that is missing, and 0 ("Use theme above" /
-- "Disabled") for no selection. The main select always holds one: ensureLoaded stores
-- system/default for nothing stored.
local function getThemeId(key)
  local theme = selected[key]
  if theme == false then return NOT_INSTALLED_ID end
  if theme then return theme.id end
  return 0
end

-- The theme selects are wider than a select's default: a theme's folder name and "(not
-- installed)" have to fit, and the radio's standard font, which the closed select draws in, is
-- larger on a larger screen. The text room is the select less its arrow and padding.
local COMBO_SHARE = 0.45
local COMBO_PAD = 36
local lastW, lastComboW
local function comboWidth(w)
  if w ~= lastW then
    lastW, lastComboW = w, math.max(172, math.floor((tonumber(w) or 0) * COMBO_SHARE))
  end
  return lastComboW
end

-- A theme select at comboWidth: Controls.appendComboSelect draws its select 172 wide, so the select
-- is widened to the left afterwards and the label shortened by as much; the help button and the row
-- stay where they are. Only these selects pay for it.
local function appendThemeSelect(children, x, y, w, label, options, value, onSelect, opts)
  local first = #children + 1
  local used = Controls.appendComboSelect(children, x, y, w, label, options, value, onSelect, opts)
  -- The shared control appends the label, then the select.
  local grow = comboWidth(w) - 172
  local text, select = children[first], children[first + 1]
  if grow > 0 and w > grow + 172 and select and select.type == "choice" then
    select.x, select.w = select.x - grow, select.w + grow
    text.w = text.w - grow
  end
  return used
end

-- A text's width in the standard font. A stop at the instruction limit is raised on, so the build
-- is retried; only a radio that cannot measure falls back to the estimate.
local function textWidth(text)
  local fn = lcd and lcd.sizeText
  if type(fn) == "function" then
    local ok, w = pcall(fn, text)
    if not ok then
      local isStop = _G.rfsuite and _G.rfsuite.isCpuLimitError
      if (type(isStop) == "function" and isStop(w)) or string.find(tostring(w), "CPU limit", 1, true) then error(w, 0) end
    end
    w = tonumber(w)
    if ok and w then return w end
  end
  return #text * 8
end

-- "<folder> (not installed)", the folder name cut with "..." where the whole does not fit, so the
-- remark is kept before any of the name. The cut never ends on half a UTF-8 character.
local function notInstalledLabel(folder, suffix, room)
  if textWidth(folder .. suffix) <= room then return folder .. suffix end
  local best, lo, hi = 0, 1, #folder - 1
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local n = mid
    while n > 0 do
      local b = string.byte(folder, n + 1)
      if not b or b < 0x80 or b >= 0xC0 then break end
      n = n - 1
    end
    if textWidth(string.sub(folder, 1, n) .. "..." .. suffix) <= room then
      if n > best then best = n end
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return string.sub(folder, 1, best) .. "..." .. suffix
end

-- The options of one select: the shared list, plus the not-installed entry while that select has
-- a stored theme that is missing.
local function optionsFor(key, options, i18n, comboW)
  local stored = ui.notInstalled and ui.notInstalled[key] or nil
  if not stored then return options end
  if traceOn then
    Log.emit("dashboard.theme.page", DEBUG_PREFIX .. key .. " offers its stored theme as not installed: " .. stored, "trace")
  end
  local byPath = ownOptions[options]
  if not byPath then
    byPath = {}
    ownOptions[options] = byPath
  end
  local cacheKey = stored .. "|" .. tostring(comboW)
  local own = byPath[cacheKey]
  if own then return own end
  own = {}
  for i = 1, #options do own[i] = options[i] end
  own[#own + 1] = {
    value = NOT_INSTALLED_ID,
    label = notInstalledLabel(folderOf(stored), " (" .. t(i18n, "theme_not_installed", "not installed") .. ")",
      (comboW or 172) - COMBO_PAD)
  }
  byPath[cacheKey] = own
  return own
end

local function setPath(key, nextPath)
  if ui.config[key] ~= nextPath then
    ui.config[key] = nextPath
    ui.runtime.markDirty()
  end
end

local function setThemeFromId(key, id)
  if tonumber(id) == NOT_INSTALLED_ID then
    local stored = ui.notInstalled and ui.notInstalled[key] or nil
    if stored then
      debugLog("%s set back to the stored theme that is not installed: %s", key, stored)
      setPath(key, stored)
    end
    return
  end
  local theme = DashboardLib.getThemeById(ui.themes, id)
  if not theme then return end
  setPath(key, theme.path)
end

local function setOptionalThemeFromId(key, id)
  local numeric = tonumber(id) or 0
  if numeric == 0 then
    setPath(key, "nil")
  else
    setThemeFromId(key, numeric)
  end
end

-- The two phase rows are identical in both sections and differ only in the key prefix they
-- write to: "theme_" here, "model_theme_" on a model's own page (overrides/page.lua).
local function appendPhaseOverrides(children, x, y, w, i18n, prefix, options, active)
  local used = 0

  used = used + appendThemeSelect(
    children, x, y + used, w,
    t(i18n, "theme_inflight_override", "Inflight Override"),
    optionsFor(prefix .. "inflight", options, i18n, comboWidth(w)),
    getThemeId(prefix .. "inflight"),
    function(id) setOptionalThemeFromId(prefix .. "inflight", id) end,
    { active = active, helpText = t(i18n, "help_inflight_override",
      "Another theme while flying; Use theme above keeps the theme of this section.") }
  )

  used = used + appendThemeSelect(
    children, x, y + used, w,
    t(i18n, "theme_postflight_override", "Postflight Override"),
    optionsFor(prefix .. "postflight", options, i18n, comboWidth(w)),
    getThemeId(prefix .. "postflight"),
    function(id) setOptionalThemeFromId(prefix .. "postflight", id) end,
    { active = active, helpText = t(i18n, "help_postflight_override",
      "Another theme after the flight; Use theme above keeps the theme of this section.") }
  )

  return used
end

local function radioValues()
  local values = {
    theme_preflight = ui.config.theme_preflight or Common.UNSET,
    theme_inflight = ui.config.theme_inflight or Common.UNSET,
    theme_postflight = ui.config.theme_postflight or Common.UNSET,
    theme_per_phase = ui.config.theme_per_phase == true
  }
  -- Once written, the switch is the answer and nothing is inferred. An absent one is written only
  -- when the pilot changed it.
  if not (ui.modelOverridesInferred and (ui.config.model_overrides == true) == (ui.modelOverridesShown == true)) then
    values.model_overrides = ui.config.model_overrides == true
    ui.modelOverridesInferred = false
  end
  -- A model's theme is stored in the model's own file (Per-Model Settings), never in the radio's.
  values.model_override = Common.UNSET
  values.model_theme_preflight = Common.UNSET
  values.model_theme_inflight = Common.UNSET
  values.model_theme_postflight = Common.UNSET
  -- Red as the page shows it, never above yellow. The pair the suite starts with is not written: a value in the file is a
  -- choice.
  local low = ui.config.battery_low
  local critical = math.min(ui.config.battery_critical, low)
  ui.config.battery_critical = critical
  local start = BatteryLevels.common(nil)
  local chosen = low ~= start.low or critical ~= start.critical
  values.battery_low = chosen and low or Common.UNSET
  values.battery_critical = chosen and critical or Common.UNSET
  debugLog("battery levels %s/%s, %s", low, critical, chosen and "stored" or "the standard, not stored")
  return values
end

-- The installed themes are read a few per pass; the last step asks for the build that draws the page.
function M.wakeup()
  if ui.loaded and ui.runtime and ThemeLoad then ThemeLoad.step(ui, ui.runtime.requestRebuild) end
end

function M.getHeaderActions()
  ensureDeps()
  return { save = true, help = true }
end


function M.onReload(ctx)
  ensureDeps()
  refreshDebug()
  ui.loaded = false
  ui.dirty = false
  ui.themes, ui.themeScan = nil, nil
  if DashboardLib and type(DashboardLib.invalidateThemeCache) == "function" then
    DashboardLib.invalidateThemeCache()
  end
  ensureLoaded(ctx.preferences)
  return true
end

function M.onSave(ctx)
  ensureDeps()
  -- Nothing to save before the page is drawn: the loading bar is up.
  if not ui.themes then return true end
  Common.saveRadio(ctx, ui, "dashboard", radioValues())
  return true
end

-- A line of explanation, and the height it takes. A label narrower than its text wraps rather
-- than clipping, so the advance is measured instead of assumed.
local function appendNote(children, x, y, w, text)
  children[#children + 1] = {
    type = "label", x = x, y = y, w = w, text = text, color = Palette.text, font = SMLSIZE
  }
  local lines = 1
  if type(Controls.estimateWrappedTextHeight) == "function" then
    local total = Controls.estimateWrappedTextHeight(text, w, SMLSIZE)
    local one = Controls.estimateWrappedTextHeight("Ag", w, SMLSIZE)
    if type(total) == "number" and type(one) == "number" and one > 0 then
      lines = math.floor((total / one) + 0.5)
      if lines < 1 then lines = 1 end
    end
  end
  return lines * 24
end

function M.getViewState(requestRebuild, i18n, _, preferences, armed)
  ensureDeps()
  refreshDebug()
  ensureLoaded(preferences)
  ui.runtime.setRequestRebuild(requestRebuild)
  if not ThemeLoad.ready(ui, DashboardLib, armed) then
    return "loading", function() return ThemeLoad.progress(ui) end, t(i18n, "loading_message", "Reading the installed themes")
  end
end

function M.build(ctx)
  resolveSelections()

  debugLog("build theme count=%s preflight=%s inflight=%s postflight=%s", ui.themes and #ui.themes or 0, ui.config.theme_preflight, ui.config.theme_inflight, ui.config.theme_postflight)
  if type(ui.themes) == "table" then
    for i = 1, #ui.themes do
      local theme = ui.themes[i]
      debugLog("option[%s] name=%s path=%s", i, theme.name, theme.path)
    end
  end

  local children = ctx.children
  local x, y, w = ctx.x, ctx.y, ctx.w
  local i18n = ctx.i18n
  local cursorY = y

  if not ui.themes or #ui.themes == 0 then
    children[#children + 1] = {
      type = "label",
      x = x,
      y = y + 10,
      w = w,
      text = t(i18n, "no_themes_found", "No dashboard themes found"),
      color = Palette.text,
      font = SMLSIZE
    }
    return
  end

  local themeOptions = DashboardLib.buildThemeOptions(ui.themes)
  local overrideOptions = DashboardLib.buildModelThemeOptions(ui.themes, t(i18n, "theme_use_context", "Use theme above"))
  local perPhase = ui.config.theme_per_phase == true

  Controls.appendSectionHeader(children, x, cursorY, w,
    t(i18n, "section_dashboard_theme", "Dashboard Theme"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  -- One theme for every model without a theme of its own. It carries all three flight
  -- phases, which it declares and switches between itself.
  cursorY = cursorY + appendThemeSelect(
    children, x, cursorY, w,
    t(i18n, "theme", "Theme"),
    optionsFor("theme_preflight", themeOptions, i18n, comboWidth(w)),
    getThemeId("theme_preflight"),
    function(id) setThemeFromId("theme_preflight", id) end,
    { helpText = t(i18n, "help_theme",
      "The theme every model shows unless it has settings of its own; it covers the whole flight. A name with (not installed) is stored but not on the card; Default is drawn.") }
  )

  if perPhase then
    cursorY = cursorY + appendPhaseOverrides(children, x, cursorY, w, i18n, "theme_", overrideOptions, nil)
  end
  if DashboardLib.newerThemeChosen(ui.themes, ui.config, perPhase and THEME_KEYS or { "theme_preflight" }) then
    cursorY = cursorY + appendNote(children, x, cursorY, w, "@i18n(widgets.dashboard.theme_newer)@")
  end

  -- For every theme that colours the battery, unless the pilot has set the theme's own.
  cursorY = cursorY + 10
  Controls.appendSectionHeader(children, x, cursorY, w, t(i18n, "section_battery", "Battery"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H
  cursorY = cursorY + BatteryLevels.append(Controls, children, x, cursorY, w, ui.config, "battery_low", "battery_critical",
    { changed = ui.runtime.markValueChanged,
      low = { helpText = t(i18n, "help_battery_low",
        "The battery percentage at and below which the dashboard shows the battery yellow. With SmartFuel, 0 % means that the Consumption reserve is reached. A theme can have levels of its own.") },
      critical = { helpText = t(i18n, "help_battery_critical",
        "The battery percentage at and below which the dashboard shows the battery red; never above the yellow level. The spoken fuel announcements have settings of their own.") } })

  cursorY = cursorY + 10
  Controls.appendSectionHeader(children, x, cursorY, w,
    t(i18n, "section_model_overrides", "Per-Model Settings"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  cursorY = cursorY + appendNote(children, x, cursorY, w,
    t(i18n, "model_overrides_note",
      "Lets each model use its own theme and theme settings, stored on the SD card in that model's file."))

  -- The radio's switch. Off, every model draws the theme and the settings above, whatever its
  -- own file holds.
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    t(i18n, "model_overrides", "Allow per-model settings"),
    ui.runtime.getBoolGetter("model_overrides"),
    ui.runtime.getBoolSetter("model_overrides"),
    nil,
    { helpText = t(i18n, "help_model_overrides",
      "Whether a model may use its own theme and theme settings; off, every model shows the theme above and keeps what it stored.") }
  )

  -- Each model's own theme and theme settings are set on its own page, for any model the card
  -- holds a store for, under Dashboard > Settings > Per-Model Settings.
  cursorY = cursorY + appendNote(children, x, cursorY, w,
    t(i18n, "model_overrides_where", "A model's own theme and settings: Settings > Per-Model Settings."))

  cursorY = cursorY + 10
  Controls.appendSectionHeader(children, x, cursorY, w,
    t(i18n, "section_advanced", "Advanced"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  -- Off, the page offers one theme per context and nothing else. On, each context gains the
  -- two overrides that let a phase be drawn by a different theme than the one above it.
  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    t(i18n, "theme_per_phase", "Per-Phase Themes"),
    ui.runtime.getBoolGetter("theme_per_phase"),
    ui.runtime.getBoolSetter("theme_per_phase"),
    nil,
    { helpText = t(i18n, "help_per_phase",
      "Adds an inflight and a postflight override to each section, so a flight phase can show another theme.") }
  )
end

function M.onClose()
  Common.resetPageState(ui)
  ui.notInstalled = nil
  ui.themeScan = nil
  -- The theme list is kept: listing it loads every theme's init.lua and looks for its icon, and
  -- the library's own cache goes with the library below, so dropping it here made every visit
  -- list the theme folders again. They are listed again once the registry drops this module,
  -- or by M.onReload.
  Controls = nil
  Common = nil
  DashboardLib = nil
  ThemeLoad = nil
  BatteryLevels = nil
  Log = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
