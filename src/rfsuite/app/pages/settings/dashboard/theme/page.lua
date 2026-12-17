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
    overrides = false,
    model_theme_preflight = "nil",
    model_theme_inflight = "nil",
    model_theme_postflight = "nil",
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

-- Every selection except the general theme may legitimately be unset: a per-model theme that
-- is not given falls through to the general one, and a phase override that is not given falls
-- through to the theme of its own context.
local OPTIONAL_THEME_KEYS = {
  "theme_inflight",
  "theme_postflight",
  "model_theme_preflight",
  "model_theme_inflight",
  "model_theme_postflight",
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
      theme = byPath[value] or false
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

-- The name the connected model goes by: the flight controller's craft name where it has one,
-- the name its store recorded for it, and the radio's model name otherwise.
local function connectedModelName()
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  if type(session) == "table" then
    if type(session.modelName) == "string" and session.modelName ~= "" then
      return session.modelName
    end
    local craft = type(session.modelPreferences) == "table" and session.modelPreferences.craft or nil
    if type(craft) == "table" and type(craft.name) == "string" and craft.name ~= "" then
      return craft.name
    end
  end
  if type(model) == "table" and type(model.getInfo) == "function" then
    local ok, info = pcall(model.getInfo)
    if ok and type(info) == "table" and type(info.name) == "string" and info.name ~= "" then
      return info.name
    end
  end
  return nil
end

-- The flight controller whose stored model settings can be read now: its id while the session
-- holds both the id and that model's preferences, nil otherwise. The id arrives first and the
-- preferences are loaded for it, so the id alone does not yet mean the model can be read.
local function modelStoreKey()
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  if type(session) == "table" and session.mcu_id ~= nil and type(session.modelPreferences) == "table" then
    return session.mcu_id
  end
  return nil
end

-- The model half as it was read or last written, so that Save can tell an edit of it from values
-- that merely stand there: an edit that could not be written is not reported as saved.
local MODEL_KEYS = { "overrides", "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }

local function snapshotModelHalf()
  local held = ui.modelHeld or {}
  for i = 1, #MODEL_KEYS do
    held[MODEL_KEYS[i]] = ui.config[MODEL_KEYS[i]]
  end
  ui.modelHeld = held
end

local function modelHalfEdited()
  local held = ui.modelHeld or {}
  for i = 1, #MODEL_KEYS do
    if ui.config[MODEL_KEYS[i]] ~= held[MODEL_KEYS[i]] then return true end
  end
  return false
end

-- The model half of the page, read for the flight controller identified now (modelStoreKey), and
-- recorded as read for it: only values read for a flight controller are drawn and saved for it.
-- Read with the page, and again whenever the flight controller identified changes while the page
-- is open -- typically when it answers after the page was opened, which used to leave the defaults
-- standing and let Save write them over the model's own settings.
local function readModelHalf(src)
  local key = modelStoreKey()
  local modelSrc = nil
  if key ~= nil and type(_G.rfsuite.session.modelPreferences.dashboard) == "table" then
    modelSrc = _G.rfsuite.session.modelPreferences.dashboard
  end

  -- What the two switches show is what the dashboard does with them (lib.lua). An absent radio
  -- switch allows overrides, and is shown as whatever the connected model already does, so a
  -- card written before the switch existed opens on a page that matches what it draws; with no
  -- model to ask, it is shown off.
  local modelOverridesOn = DashboardLib.modelOverridesOn(modelSrc)
  ui.modelOverridesInferred = src.model_overrides == nil
  if src.model_overrides ~= nil then
    if not ui.loaded then
      ui.config.model_overrides = src.model_overrides == true
      ui.modelOverridesShown = ui.config.model_overrides
    end
  elseif not ui.loaded or (ui.config.model_overrides == true) == (ui.modelOverridesShown == true) then
    -- An inferred switch is only a picture of it, drawn again for the new model unless the pilot
    -- has changed it on this visit; saving the page for another reason must not turn that picture
    -- into a decision (see saveToPreferences).
    local allowed = key ~= nil and modelOverridesOn or false
    ui.config.model_overrides = allowed
    ui.modelOverridesShown = allowed
  end

  ui.config.overrides = modelOverridesOn
  -- What was noted as not installed belongs to the model read before; noted again at the build.
  if ui.notInstalled then
    for i = 1, #MODEL_KEYS do ui.notInstalled[MODEL_KEYS[i]] = nil end
  end
  ui.config.model_theme_preflight = (modelSrc and modelSrc.model_theme_preflight) or "nil"
  ui.config.model_theme_inflight = (modelSrc and modelSrc.model_theme_inflight) or "nil"
  ui.config.model_theme_postflight = (modelSrc and modelSrc.model_theme_postflight) or "nil"
  ui.modelReadFor = key
  snapshotModelHalf()
end

-- Whether the model half has to be read again: a flight controller is identified now and it is not
-- the one the half was read for. A link that drops clears the id for a moment; the values stay as
-- read, so edits not yet saved survive a reconnect to the same flight controller.
local function modelHalfStale()
  local key = modelStoreKey()
  return key ~= nil and key ~= ui.modelReadFor
end

-- Whether the model's controls can be drawn: its half was read for the flight controller identified
-- now. False while a dropped link has cleared the id, true again when the same one is back.
local function modelControlsAvailable()
  return ui.modelReadFor ~= nil and modelStoreKey() == ui.modelReadFor
end

local function ensureLoaded(prefs)
  local src = (prefs and prefs.dashboard) or {}
  if ui.loaded then
    if modelHalfStale() then
      debugLog("model half read again: flight controller %s -> %s", tostring(ui.modelReadFor), tostring(modelStoreKey()))
      readModelHalf(src)
    end
    return
  end

  ui.notInstalled = {}
  -- Nothing stored ("nil" and "" included) is the dashboard's own default, system/default, whether
  -- or not it is listed: the widget draws it then (runtime.lua resolveThemePathForState), so the
  -- page shows that and a Save for another reason stores that, never whichever folder the scan
  -- listed first.
  ui.config.theme_preflight = isSelection(src.theme_preflight) and src.theme_preflight or DEFAULT_THEME
  ui.config.theme_inflight = src.theme_inflight or "nil"
  ui.config.theme_postflight = src.theme_postflight or "nil"
  ui.config.theme_per_phase = src.theme_per_phase == true
  readModelHalf(src)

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
-- write to: "theme_" for the general context, "model_theme_" for the connected model.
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

local function saveToPreferences(prefs)
  if not prefs.dashboard then prefs.dashboard = {} end
  prefs.dashboard.theme_preflight = ui.config.theme_preflight
  prefs.dashboard.theme_inflight = ui.config.theme_inflight
  prefs.dashboard.theme_postflight = ui.config.theme_postflight
  prefs.dashboard.theme_per_phase = ui.config.theme_per_phase == true
  -- Once written, the switch is the answer and nothing is inferred. An absent one is written only
  -- when the pilot changed it: with no flight controller connected it is shown off, and writing
  -- that picture back would switch off every model that already carries its own values.
  if not (ui.modelOverridesInferred and (ui.config.model_overrides == true) == (ui.modelOverridesShown == true)) then
    prefs.dashboard.model_overrides = ui.config.model_overrides == true
    ui.modelOverridesInferred = false
  end
  -- Ensure legacy model_override keys are not stored in global preferences
  prefs.dashboard.model_override = nil
  prefs.dashboard.model_theme_preflight = nil
  prefs.dashboard.model_theme_inflight = nil
  prefs.dashboard.model_theme_postflight = nil

  -- Nothing per-model to write is a success; anything attempted has to report.
  local modelOk, modelErr = true, nil

  if type(_G) == "table" and _G.rfsuite and type(_G.rfsuite.session) == "table" then
    local session = _G.rfsuite.session
    -- Only values read for the flight controller identified now are written to its store; the
    -- model half of a page opened before it answered was defaults, not the model's settings.
    if session.mcu_id ~= nil and session.mcu_id ~= ui.modelReadFor then
      debugLog("model half not saved: read for %s, flight controller now %s", tostring(ui.modelReadFor), tostring(session.mcu_id))
    end
    if session.mcu_id ~= nil and session.mcu_id == ui.modelReadFor and type(session.modelPreferences) == "table" then
      if type(session.modelPreferences.dashboard) ~= "table" then session.modelPreferences.dashboard = {} end
      local mDashboard = session.modelPreferences.dashboard

      -- `model_override` mirrors the switch because a build that predates `overrides` reads
      -- that key. Switching off keeps the model's theme choice: it is ignored until the switch
      -- is turned on again, exactly as its theme settings are.
      mDashboard.overrides = ui.config.overrides == true
      mDashboard.model_override = ui.config.overrides == true
      mDashboard.model_theme_preflight = ui.config.model_theme_preflight
      mDashboard.model_theme_inflight = ui.config.model_theme_inflight
      mDashboard.model_theme_postflight = ui.config.model_theme_postflight

      -- Save model preferences using ModelPreferences module
      modelOk, modelErr = false, "unavailable"
      local loadMod = loadScript(_G.rfsuite.paths.core .. "/lib/model_preferences.lua", "t")
      if type(loadMod) == "function" then
        local loaded, MP = pcall(loadMod)
        if loaded and type(MP) == "table" and type(MP.saveByMcuId) == "function" then
          modelOk, modelErr = MP.saveByMcuId(session.mcu_id, session.modelPreferences)
        end
      end
      if modelOk ~= false then snapshotModelHalf() end
    elseif modelHalfEdited() then
      -- An edit of the model half with no flight controller to write it for -- the link dropped
      -- after the edit -- is a failed model save: the page stays unsaved and the pilot is told.
      debugLog("model half edited but not saved: no flight controller it was read for")
      modelOk, modelErr = false, "missing_mcu_id"
    end
  end

  return modelOk ~= false, modelErr
end

-- The model's settings can arrive after the page is drawn: the flight controller identifies itself
-- and its stored settings are loaded for it a pass or more later, and nothing else redraws the page
-- then. A change of the flight controller identified asks for a build, which reads them (ensureLoaded),
-- and so does the same flight controller coming back after a dropped link: the build in between drew
-- the page without the model's controls, and nothing else draws them again.
-- Asked once per state: a build that a covering view (the help sheet, a notice) keeps from reaching
-- this page would otherwise be asked for on every pass until the view closes, and the host builds
-- this page again when it does.
function M.wakeup()
  if not (ui.loaded and ui.runtime) then return end
  if ThemeLoad and ThemeLoad.step(ui, ui.runtime.requestRebuild) then return end
  local wanted = modelHalfStale() or (modelControlsAvailable() ~= (ui.drawnWithModel == true))
  if not wanted then return end
  local asked = tostring(modelStoreKey()) .. "|" .. tostring(modelControlsAvailable())
  if ui.rebuildAskedFor ~= asked then
    ui.rebuildAskedFor = asked
    local rebuild = ui.runtime.requestRebuild
    if rebuild then rebuild() end
  end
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

local function reportSaveError(ctx, err)
  if ctx and type(ctx.reportSave) == "function" then
    ctx.reportSave({
      title = t(ctx.i18n, "save_error_title", "Error"),
      message = t(ctx.i18n, "save_error_message", "Save failed") .. ": " .. err
    })
  end
end

function M.onSave(ctx)
  ensureDeps()
  -- Nothing to save before the page is drawn: the loading bar is up.
  if not ui.themes then return true end
  -- The page saves into two stores. Both have to be believed before the save
  -- is reported as done, and a failure in either one has to be shown -- as the
  -- sentence the library maps the store's answer to, never the token or path itself.
  local modelOk, modelErr = saveToPreferences(ctx.preferences)
  local ok, err = ctx.savePreferences()
  if not ok then
    reportSaveError(ctx, DashboardLib.saveFailureReason(ctx.i18n, err))
  elseif not modelOk then
    reportSaveError(ctx, DashboardLib.saveFailureReason(ctx.i18n, modelErr, true))
  else
    -- Both stores, because this page reports a save as done only when both were believed.
    ui.dirty = false
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({
        ok = true,
        title = t(ctx.i18n, "saved_title", "Saved"),
        message = t(ctx.i18n, "saved_message", "Theme settings saved")
      })
    end
  end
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

function M.build(ctx)
  ensureDeps()
  refreshDebug()
  ensureLoaded(ctx.preferences)
  ui.runtime.setRequestRebuild(ctx.requestRebuild)
  if not ThemeLoad.ready(ui, DashboardLib, ctx.children, {
      x = ctx.x, y = ctx.y, w = ctx.w, h = ctx.h or 300,
      title = t(ctx.i18n, "loading_title", "Loading"),
      message = t(ctx.i18n, "loading_message", "Reading the installed themes"),
    }, ctx.armed == true) then
    return
  end
  resolveSelections()
  ui.drawnWithModel = modelControlsAvailable()
  ui.rebuildAskedFor = nil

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
  local modelOptions = DashboardLib.buildModelThemeOptions(ui.themes, t(i18n, "model_disabled", "Disabled"))
  local overrideOptions = DashboardLib.buildModelThemeOptions(ui.themes, t(i18n, "theme_use_context", "Use theme above"))
  local perPhase = ui.config.theme_per_phase == true

  Controls.appendSectionHeader(children, x, cursorY, w,
    t(i18n, "section_dashboard_theme", "Dashboard Theme"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  -- One theme for everything that is not the connected model. It carries all three flight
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

  cursorY = cursorY + 10
  Controls.appendSectionHeader(children, x, cursorY, w,
    t(i18n, "section_model_overrides", "Per-Model Settings"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H

  cursorY = cursorY + appendNote(children, x, cursorY, w,
    t(i18n, "model_overrides_note",
      "Lets each model use its own theme and theme settings. Stored on the SD card for the connected flight controller."))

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

  if ui.config.model_overrides == true then
    if not modelControlsAvailable() then
      cursorY = cursorY + appendNote(children, x, cursorY, w,
        t(i18n, "model_overrides_unavailable",
          "Connect a flight controller to set this model's own theme and theme settings"))
    else
      local name = connectedModelName()
      if name then
        cursorY = cursorY + appendNote(children, x, cursorY, w,
          t(i18n, "model_name", "Model") .. ": " .. name)
      end

      -- The connected model's switch, and below it the model's theme for all three phases.
      cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
        t(i18n, "model_overrides_this", "Own settings for this model"),
        ui.runtime.getBoolGetter("overrides"),
        ui.runtime.getBoolSetter("overrides"),
        nil,
        { helpText = t(i18n, "help_model_overrides_this",
          "Turns this model's own theme and theme settings on; off keeps them stored and shows the theme above.") }
      )

      if ui.config.overrides == true then
        cursorY = cursorY + appendThemeSelect(
          children, x, cursorY, w,
          t(i18n, "theme", "Theme"),
          optionsFor("model_theme_preflight", modelOptions, i18n, comboWidth(w)),
          getThemeId("model_theme_preflight"),
          function(id) setOptionalThemeFromId("model_theme_preflight", id) end,
          { helpText = t(i18n, "help_model_theme", "This model's theme for the whole flight; Disabled keeps the theme above.") }
        )

        if perPhase then
          cursorY = cursorY + appendPhaseOverrides(children, x, cursorY, w, i18n, "model_theme_", overrideOptions, nil)
        end
      end
    end
  end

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
  Log = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
