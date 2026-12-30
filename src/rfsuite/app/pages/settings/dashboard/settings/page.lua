
local loadedModules = {}
local loadedThemeConfigs = {}
-- The cache entries made while the model edited was a picked one that was not connected. A theme
-- file that returns its module as a table ran then, and may have read the connected board.
local madeOffline = {}
local function loadModule(path)
  if loadedModules[path] then return loadedModules[path] end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  local mod = chunk()
  loadedModules[path] = mod
  return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

-- Cached per scope as well as per file. A theme's module keeps the values it has read in its own
-- upvalues, and running the file again is the only way to get a module that has read nothing, so
-- the standard values and a model's overrides are never shown by the same copy.
--
-- Written only when a theme's module fails to load, its load is stopped or a Reload is stopped, so
-- the log module is read only then.
local function emitLog(message, level)
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local okLoad, chunk = pcall(loadScript, _G.rfsuite.paths.core .. "/lib/log.lua", mode)
  if not okLoad or type(chunk) ~= "function" then return end
  local okMod, Log = pcall(chunk)
  if okMod and type(Log) == "table" and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite", message, level)
  end
end

local function logLoadFailure(path, reason)
  emitLog("theme settings not loaded: " .. tostring(path) .. ": " .. tostring(reason), "error")
end

local function isCpuLimitStop(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) == true end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

-- Opened from the dashboard, the page is built inside one widget call, and loading a theme's
-- module is the larger part of that build (the module reads the theme's layout and the shared
-- form helpers). EdgeTX raises the instruction limit once per call and then lets the call run on,
-- so a stop that lands inside one of the pcalls below would come back as an ordinary failure, and
-- the page would show "could not be loaded" for a module that is fine. It is raised on instead:
-- the build is stopped, ui/home.lua builds it again on the next pass, and the load starts again
-- with whatever it had finished kept (the module file once it has run).
local function raiseLimitStop(err, path)
  if isCpuLimitStop(err) then
    emitLog("theme settings load of " .. tostring(path) .. " stopped at the instruction limit, loaded again on the next build", "debug")
    error(err, 0)
  end
end

-- A failure is answered with its reason and is not cached here. It is not tried again on every
-- build: loadThemeModule keeps what a finished load gave -- the module, or an empty one with
-- `ui.loadError` beside it -- in `ui.activeModule` and returns that while the theme, page and
-- scope are unchanged, so a failing module is loaded and logged once per open of the page and
-- once per Reload, which both clear it. A stop at the instruction limit is no failure (see
-- raiseLimitStop).
-- Keyed by the model edited as well: a module keeps the values it read, and those are one model's.
local function loadThemeConfig(configurePath, scope, edited)
  local cacheKey = configurePath .. "|" .. tostring(scope) .. "|" .. tostring(edited)
  local cached = loadedThemeConfigs[cacheKey]
  if cached ~= nil then
    return cached
  end
  local ok, chunk, loadErr = pcall(loadScript, configurePath, "t")
  if not ok then
    raiseLimitStop(chunk, configurePath)
    return nil, chunk
  end
  if type(chunk) ~= "function" then
    return nil, loadErr
  end
  local suite = loadModule("widgets/dashboard/theme_api.lua").of(configurePath)
  local loadedOk, loaded = pcall(chunk, suite)
  if not loadedOk then
    raiseLimitStop(loaded, configurePath)
    return nil, loaded
  end
  loadedThemeConfigs[cacheKey] = loaded
  return loaded
end

-- EdgeTX does not wrap a label, and a load error carries the file's path and line ahead of the
-- message, so the line naming it is cut to the row with "..." (as fitToWidth in
-- app/pages/logs/page.lua cuts a file name). The log keeps the whole reason. The cut is kept for
-- the text and width it was made for, so a build that draws the same line measures nothing.
local ELLIPSIS = "..."
local fitted = {}

local function textWidth(text, font)
  local fn = lcd and lcd.sizeText
  if type(fn) == "function" then
    local ok, w = pcall(fn, text, font)
    w = tonumber(w)
    if ok and w then return w end
  end
  return #text * 7
end

local function fitToRow(text, font, maxW)
  if fitted.text == text and fitted.w == maxW then return fitted.out end
  local out = text
  if type(maxW) == "number" and maxW > 0 and textWidth(text, font) > maxW then
    local room = maxW - textWidth(ELLIPSIS, font)
    local best, lo, hi = 0, 0, #text - 1
    while lo <= hi do
      local mid = math.floor((lo + hi) / 2)
      local n = mid
      -- Never end on half a UTF-8 sequence.
      while n > 0 do
        local b = string.byte(text, n + 1)
        if not b or b < 0x80 or b >= 0xC0 then break end
        n = n - 1
      end
      if textWidth(string.sub(text, 1, n), font) <= room then
        if n > best then best = n end
        lo = mid + 1
      else
        hi = mid - 1
      end
    end
    out = (string.gsub(string.sub(text, 1, best), "[%.%s:]+$", "")) .. ELLIPSIS
  end
  fitted.text, fitted.w, fitted.out = text, maxW, out
  return out
end

local Common = nil
local DashboardLib = nil

local M = {}

local ui = {
  activeThemeConfigPath = nil,
  activePageId = nil,
  activeScope = nil,
  activePage = nil,
  activeTheme = nil,
  activeModule = nil,
  loadError = nil,
  reloadOwed = nil,
}

ui.runtime = nil
local t = nil

-- The module that holds a picked model, loaded where a model's values are edited or a pick is to be
-- cleared: the standard values with nothing picked never load it.
local EditTarget = nil
local function editTarget()
  if not EditTarget then EditTarget = loadModule("app/pages/settings/dashboard/edit_target.lua") end
  return EditTarget
end

local function pickOnSession()
  local s = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  return type(s) == "table" and s.dashboardEditTarget ~= nil
end

local function ensureDeps()
  if not Common then
    Common = loadModule("app/pages/settings/common.lua")
  end
  if not DashboardLib then
    DashboardLib = loadModule("app/pages/settings/dashboard/lib.lua")
  end
  if not ui.runtime then
    ui.runtime = Common.createFormRuntime(ui)
  end
  if not t then
    t = Common.pageT("settings_dashboard_settings")
  end
end

local function hexDecode(input)
  if type(input) ~= "string" or input == "" then return nil end
  if #input % 2 ~= 0 then return nil end
  local out = {}
  for i = 1, #input, 2 do
    local byte = tonumber(string.sub(input, i, i + 1), 16)
    if not byte then return nil end
    out[#out + 1] = string.char(byte)
  end
  return table.concat(out)
end

-- The menu id carries the theme, and for a theme that splits its settings it carries the page
-- as well. The theme token is hexadecimal and so holds no underscore, which is what keeps the
-- two apart however many underscores a page id has. Its prefix carries the scope: `settings_`
-- edits the radio's standard values, `model_` the connected model's overrides.
local MENU_SCOPES = {
  { prefix = "^settings_dashboard_settings_", scope = "standard" },
  { prefix = "^settings_dashboard_model_", scope = "model" },
}

-- The line naming the scope above the theme's own controls.
local SCOPE_LABEL_H = 24

local function themePathFromMenu(ctx)
  local menu = ctx and ctx.menu
  local menuId = menu and menu.getCurrentMenuId and menu.getCurrentMenuId() or nil
  if type(menuId) ~= "string" then return nil end

  for i = 1, #MENU_SCOPES do
    local entry = MENU_SCOPES[i]
    local token = string.match(menuId, entry.prefix .. "([0-9a-f]+)_page$")
    if token then return hexDecode(token), nil, entry.scope end

    local pageToken, pageId = string.match(menuId, entry.prefix .. "([0-9a-f]+)_([a-z0-9_]+)_page$")
    if pageToken then return hexDecode(pageToken), pageId, entry.scope end
  end

  return nil
end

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

-- The model the model scope edits (edit_target.lua): the connected one, or the one picked from the
-- list, with the table its values live in.
local function modelStoreReady()
  local id, prefs = editTarget().current()
  return id ~= nil and type(prefs) == "table"
end

-- A picked model that is not the connected one can be edited only by a theme whose module reads and
-- saves through edit_target.lua; any other module reads the session, which is the connected model.
local function editRefused(module)
  if ui.activeScope ~= "model" or type(module) ~= "table" or module.offlineEdit == true then return false end
  local picked = editTarget().picked()
  if picked == nil then return false end
  local id, _, connected = editTarget().current()
  return not (connected and id == picked)
end

-- The name the edited model goes by: the connected model's as before, a picked model's from its store.
local function editedModelName()
  local _, prefs, connected = editTarget().current()
  -- The name the model list gave the picked model, told apart from a namesake the same way.
  local session = _G.rfsuite and _G.rfsuite.session
  local target = type(session) == "table" and session.dashboardEditTarget or nil
  if type(target) == "table" and type(target.label) == "string" and target.label ~= "" then return target.label end
  if connected == false then
    local craft = type(prefs) == "table" and prefs.craft or nil
    if type(craft) == "table" and type(craft.name) == "string" and craft.name ~= "" then return craft.name end
    return nil
  end
  return connectedModelName()
end

-- What the theme declared for the page this menu id names, so the module is told the page by
-- the same title the tile was drawn with. A page id the theme no longer declares resolves to
-- nothing, and the module is then called exactly as a theme without pages is.
local function findThemePage(theme, pageId)
  if type(pageId) ~= "string" or type(theme) ~= "table" or type(theme.pages) ~= "table" then
    return nil
  end
  for i = 1, #theme.pages do
    local page = theme.pages[i]
    if page.id == pageId then
      return { id = page.id, title = page.title }
    end
  end
  return nil
end

-- Every context the theme's module is handed carries the page, not only the factory's: a module
-- returned as a plain table never sees the factory context, and reads the page inside `build`.
-- With it comes what the module loads, saves and draws its options with (theme_options.lua), which
-- works through the context it was put on last: the one of the call under way.
local function setContextPage(ctx)
  if type(ctx) == "table" then
    ctx.page = ui.activePage
    if ui.handOver then ui.handOver(ctx) end
  end
end

-- The theme this page is for, where it has settings to show. Its own folder is read and no other
-- theme's: opened from the dashboard the build runs under the widget's per-call instruction limit,
-- and reading every installed theme took about half of it with the shipped ones alone. The whole
-- list is asked only where that folder gives no theme, so what it finds another way is still found.
-- Read when the page opens and after a Reload, not on every call (loadThemeModule keeps it).
local function findTheme(path)
  local theme = DashboardLib.readTheme(path)
  if theme ~= nil then return DashboardLib.getConfigurableThemes({ theme })[1] end
  return DashboardLib.getThemeByPath(DashboardLib.getConfigurableThemes(DashboardLib.listThemes()), path)
end

-- What the page drew last: the theme, its page, the scope and the model edited. Recorded once the
-- theme's own build has returned, cleared when a build starts, so a build stopped part way records
-- nothing.
local function drawnKey()
  return tostring(ui.activeThemeConfigPath) .. "|" .. tostring(ui.activePageId) .. "|" .. tostring(ui.activeScope)
    .. "|" .. tostring(ui.activeEdited)
end

-- Every hook that reaches the theme's module comes through here, so this is where the scope is
-- set: before anything of the module runs, because the module reads and saves through the
-- library without being told which half of the configuration it is editing.
local function loadThemeModule(ctx)
  ensureDeps()

  local path, pageId, scope = themePathFromMenu(ctx)
  DashboardLib.setEditScope(scope)
  -- The standard values belong to no model: a model picked earlier is not what this page edits.
  if scope ~= "model" and pickOnSession() then editTarget().clear() end
  local edited, connectedNow = nil, nil
  if scope == "model" then
    local _
    edited, _, connectedNow = editTarget().current()
  end
  -- The picked model's file cannot be read just now: the module made for it stays as it is. Made anew for
  -- no model and again for this one, it would lose what was changed on it.
  if edited == nil and scope == "model" and pickOnSession() and ui.activeModule ~= nil
    and ui.activeThemeConfigPath == path and ui.activePageId == pageId and ui.activeScope == scope
    and ui.activeEdited ~= nil and ui.activeEdited == editTarget().picked() then
    setContextPage(ctx)
    return ui.activeModule
  end
  if type(path) ~= "string" or path == "" then
    ui.activeThemeConfigPath = nil
    ui.activePageId = nil
    ui.activeScope = nil
  ui.activeEdited = nil
  ui.activeRefused = nil
    ui.activePage = nil
    ui.activeTheme = nil
    ui.activeModule = nil
    ui.handOver = nil
    setContextPage(ctx)
    return nil
  end

  -- The bound on a failing load (see loadThemeConfig). `ui.activeModule` is set only once the
  -- load has finished, so a build stopped part-way through it -- at the instruction limit, which
  -- ui/home.lua answers by building again on the next pass -- loads again rather than finding
  -- a module that was never loaded.
  -- A module this page refused, now allowed (the picked model has connected), is loaded again: it
  -- may have read the connected model of the moment it was made, and that is not this model.
  local refusedBefore = ui.activeRefused == true
  if refusedBefore and type(ui.activeModule) == "table" and not editRefused(ui.activeModule) then
    -- Only that module: where the model's file could not be read meanwhile, the refused one was made
    -- for no model, and the one kept for this model still holds what was changed on it.
    local key = tostring(ui.activeTheme and ui.activeTheme.configurePath) .. "|" .. tostring(scope) .. "|" .. tostring(edited)
    local kept = loadedThemeConfigs[key]
    if type(kept) ~= "table" or kept == ui.activeModule or madeOffline[key] then loadedThemeConfigs[key] = nil end
    ui.activeModule = nil
    ui.activeRefused = nil
  end
  if ui.activeThemeConfigPath == path and ui.activePageId == pageId and ui.activeScope == scope
    and ui.activeEdited == edited and ui.activeModule ~= nil then
    setContextPage(ctx)
    return ui.activeModule
  end

  -- The module goes first: a build stopped at the instruction limit between here and the new
  -- module leaves no module paired with an identity it was not made for.
  ui.activeModule = nil
  ui.handOver = nil
  -- Kept where only the module is made anew (the picked model connected), so a card that refuses the
  -- read just then costs the page nothing; a Reload clears it and reads the theme again.
  local theme = ui.activeTheme
  if theme == nil or theme.path ~= path then theme = findTheme(path) end
  ui.activeThemeConfigPath = path
  ui.activePageId = pageId
  ui.activeScope = scope
  ui.activeEdited = edited
  -- The same page drawn by the module that went: a Save of the new one is not about what stands there.
  if ui.builtKey == drawnKey() then ui.builtKey = nil end
  ui.activePage = findThemePage(theme, pageId)
  ui.activeTheme = theme
  ui.activeModule = nil
  ui.loadError = nil
  setContextPage(ctx)

  if not theme or type(theme.configurePath) ~= "string" or theme.configurePath == "" then
    ui.activeModule = false
    return nil
  end

  -- A module the theme's file returned as a table while the picked model was not connected, and that
  -- does not edit through the edit target, is made again once that model is connected: it may hold
  -- the connected board's values of the moment it ran. A module that does keeps what is edited.
  local cacheKey = theme.configurePath .. "|" .. tostring(scope) .. "|" .. tostring(edited)
  local cachedNow = loadedThemeConfigs[cacheKey]
  if connectedNow == true and madeOffline[cacheKey] and type(cachedNow) == "table" and cachedNow.offlineEdit ~= true then
    loadedThemeConfigs[cacheKey], madeOffline[cacheKey] = nil, nil
  end
  ui.handOver = loadModule("app/pages/settings/dashboard/theme_options.lua").new(DashboardLib, theme)
  -- Marked before the load can put anything in the cache, so a cache entry made offline is never
  -- without its mark, also where the build stops in between.
  if loadedThemeConfigs[cacheKey] == nil then madeOffline[cacheKey] = (connectedNow == false) or nil end
  local loaded, loadErr = loadThemeConfig(theme.configurePath, scope, edited)
  if type(loaded) == "function" then
    local factoryCtx = {
      theme = theme,
      preferences = ctx and ctx.preferences or nil,
      i18n = ctx and ctx.i18n or nil,
      dashboardLib = DashboardLib,
    }
    setContextPage(factoryCtx)
    local createdOk, created = pcall(loaded, factoryCtx)
    if createdOk then
      loaded = created
    else
      raiseLimitStop(created, theme.configurePath)
      loaded, loadErr = nil, created
    end
  else
    -- A module the file returned as a table is kept over a Reload, with the values it holds: options
    -- read anew do not go with it.
    ui.handOver = nil
  end
  if type(loaded) ~= "table" then
    -- Without the reason the page draws only its scope line, which reads as a theme with
    -- nothing to set.
    if loaded == nil then
      ui.loadError = tostring(loadErr or "?")
      logLoadFailure(theme.configurePath, ui.loadError)
    end
    loaded = {}
  end
  setContextPage(ctx)
  -- Whether it is refused first, the module last: the module is what the next build takes as made.
  ui.activeRefused = editRefused(loaded) or nil
  ui.activeModule = loaded
  return loaded
end

-- A picked model's page drawn before its board identified, or while it was connected and has
-- since dropped, is drawn again: its bar follows the connection.
-- Read from the session directly, without the edit target, so the pass that does it stays cheap.
function M.wakeup()
  if ui.builtConnected == nil then return end
  local session = _G.rfsuite and _G.rfsuite.session
  local target = type(session) == "table" and session.dashboardEditTarget or nil
  if type(target) ~= "table" then return end
  local id, _, reason = Common.modelTarget(session)
  local now = id == target.mcuId and not reason
  -- The build records what it drew; this asks for one, once: the host makes a stopped build again
  -- itself, and a view over the page would be drawn again on every pass if this went on asking.
  if now ~= ui.builtConnected and ui.connectedAsked ~= now and ui.runtime and type(ui.runtime.requestRebuild) == "function" then
    ui.runtime.requestRebuild()
    ui.connectedAsked = now
  end
end

function M.getHeaderActions()
  -- Save and Reload always active for theme settings
  return { save = true, reload = true, help = true }
end


-- What a Reload throws away: the theme and the theme's module, so both are read afresh and
-- the module's factory runs again. Only then is the Reload owed nothing but the theme's own reload.
local function discardForReload()
  -- With a model picked, every module the theme files returned is dropped from the cache too: a
  -- file that returns its module as a table read its values when it ran, for whichever model was
  -- edited then, and a Reload reads them again; the picked model's copy is read from its file again,
  -- since a save that failed left its edit in the copy. With nothing picked a Reload is as before.
  if pickOnSession() then
    for key in pairs(loadedThemeConfigs) do loadedThemeConfigs[key] = nil end
    for key in pairs(madeOffline) do madeOffline[key] = nil end
    editTarget().forget()
  end
  ui.activeThemeConfigPath = nil
  ui.activePageId = nil
  ui.activeScope = nil
  ui.activeEdited = nil
  ui.activeRefused = nil
  ui.activePage = nil
  ui.activeTheme = nil
  ui.activeModule = nil
  ui.loadError = nil
  ui.reloadOwed = "callback"
end

function M.onReload(ctx)
  -- Owed in two stages until the Reload has finished (see M.build): "discard" until the module is
  -- thrown away, then "callback" until the theme's own reload has run.
  ui.reloadOwed = "discard"
  discardForReload()
  ensureDeps()

  local module = loadThemeModule(ctx)
  -- A refused module is not reloaded either: its reload reads the session, the connected model.
  if type(module) == "table" and type(module.onReload) == "function" and not editRefused(module)
    and (ui.activeScope ~= "model" or modelStoreReady()) then
    local result = module.onReload(ctx)
    ui.reloadOwed = nil
    return result
  end
  ui.reloadOwed = nil
  return true
end

-- A read of the picked model that failed before is tried again, by a Save and by the build the host makes
-- after a Save's message: without it that build would draw no page, and the next Save be refused for it.
local function retryFailedRead()
  if pickOnSession() and editTarget().current() == nil then editTarget().forget() end
end

-- Asked by the host before a Save: would it write the connected model's own file?
function M.savesModelFile()
  if ui.activeScope ~= "model" then return false end
  local _, _, connected = editTarget().current()
  return connected == true
end

function M.onSave(ctx)
  ensureDeps()
  retryFailedRead()
  local module = loadThemeModule(ctx)
  -- Without the model's store the library saves nothing in the model scope, so a model page
  -- that has lost its flight controller says so rather than reporting a save that did not happen.
  if editRefused(module) then
    return false, t(ctx.i18n, "model_needs_connection", "Only with this model connected")
  end
  if ui.activeScope == "model" and not modelStoreReady() then
    return false, t(ctx.i18n, "model_store_missing", "Connect the flight controller to save this model's settings.")
  end
  -- A theme whose settings could not be loaded has nothing on the page to save.
  if ui.loadError ~= nil then
    return false, t(ctx.i18n, "theme_settings_load_failed", "This theme's settings could not be loaded")
  end
  -- The module the Save reaches is the one the page drew for the model edited now: where the edited
  -- model changed since -- a board connected or the pick changed between the build and the Save --
  -- the values on the page were read for another model and are not saved.
  if type(module) == "table" and ui.builtKey ~= drawnKey() then
    local L = _G.rfsuite and _G.rfsuite.Log
    if type(L) == "table" and type(L.emit) == "function" then
      L.emit("dashboard.settings", "save refused: drawn for " .. tostring(ui.builtKey) .. ", now " .. drawnKey(), "warn")
    end
    if type(ctx.requestRebuild) == "function" then ctx.requestRebuild() end
    return false, ui.builtKey == nil
        and t(ctx.i18n, "not_drawn", "The settings were not on the page; nothing was saved. Check the values and save again.")
        or t(ctx.i18n, "model_changed", "The model edited here changed; nothing was saved. Check the values and save again.")
  end
  -- A picked model that is not connected is saved to its own file alone: its model-scope save
  -- changes nothing of the radio's, and writing the radio's preferences anyway would tell the
  -- dashboard drawing the connected model to reload (lib/preferences.lua save).
  local writesRadio = true
  if ui.activeScope == "model" and editTarget().picked() ~= nil then
    local _, _, connected = editTarget().current()
    if not connected then
      ctx = setmetatable({ savePreferences = function() return true end }, { __index = ctx })
      setContextPage(ctx)
      writesRadio = false
    end
  end
  -- The theme's save writes the model's file before the radio's. Where the radio's settings were not
  -- read from the card, the save is refused here, before the theme writes either.
  if writesRadio and type(module) == "table" then
    local ready, why = Common.radioSaveReady(ctx.preferences)
    if not ready then
      Common.reportRadioSave(ctx, false, why)
      return true
    end
  end
  if type(module) == "table" then
    if type(module.onSave) == "function" then
      return (module.onSave(ctx)) -- one value: a second one would be a reason for the host
    end
    if type(module.write) == "function" then
      local undo = Common.radioUndo(ctx.preferences)
      local okWrite = pcall(module.write, ctx)
      if not okWrite then
        return true
      end
      Common.saveRadio(ctx, nil, nil, nil, nil, { undo = undo })
      return true
    end
  end
  return true
end

function M.build(ctx)
  ensureDeps()
  retryFailedRead()
  ui.builtKey = nil
  -- A Reload stopped at the instruction limit before it had thrown the theme's module away: the
  -- module still holds what its factory read before, so it is thrown away here, before anything
  -- loads it again.
  if ui.reloadOwed == "discard" then
    emitLog("theme settings reload stopped before its module was discarded, discarded by the build", "debug")
    discardForReload()
  end
  ui.runtime.setRequestRebuild(ctx.requestRebuild)

  local module = loadThemeModule(ctx)

  -- A Reload stopped at the instruction limit before the theme's own reload ran leaves the
  -- theme's module as it was: the module is kept between loads, and it still holds the values it
  -- read before, beside whatever its factory has set up afresh since. The build after it runs the
  -- theme's reload first, so the page shows what is stored now.
  if ui.reloadOwed == "callback" and type(module) == "table" and type(module.onReload) == "function"
    and not editRefused(module) and (ui.activeScope ~= "model" or modelStoreReady()) then
    emitLog("theme settings reload stopped before the theme's own reload, run by the build", "debug")
    module.onReload(ctx)
  end
  ui.reloadOwed = nil

  -- A picked model's page stays open when the link drops, the connected model's too: its edits are
  -- saved to its file with or without the link.
  if ui.activeScope == "model" and editTarget().picked() ~= nil then
    local _, _, connected = editTarget().current()
    M.handlesDisconnect = true
    ui.builtConnected = connected == true
    ui.connectedAsked = nil
  else
    M.handlesDisconnect = nil
    ui.builtConnected = nil
  end

  -- Which values the page edits, above whatever the theme draws: the theme's module is the same
  -- in both scopes and cannot say it. A model's values under a coloured bar naming the model, the
  -- standard values under a plain line.
  if ui.activeTheme ~= nil then
    if ui.activeScope == "model" then
      local scopeText = t(ctx.i18n, "scope_model_banner", "Per-model settings")
      local name = editedModelName()
      if name then scopeText = scopeText .. ": " .. name end
      local _, _, connected = editTarget().current()
      if connected then scopeText = scopeText .. " " .. t(ctx.i18n, "scope_connected", "(connected)") end
      ctx.children[#ctx.children + 1] = {
        type = "rectangle", x = ctx.x, y = ctx.y, w = ctx.w, h = SCOPE_LABEL_H + 6,
        color = Palette.accent, filled = true
      }
      ctx.children[#ctx.children + 1] = {
        type = "label", x = ctx.x + 8, y = ctx.y + 3, w = ctx.w - 16,
        text = fitToRow(scopeText, SMLSIZE, ctx.w - 16), color = Palette.accentText, font = SMLSIZE
      }
      ctx.y = ctx.y + SCOPE_LABEL_H + 12
      if type(ctx.h) == "number" then ctx.h = ctx.h - SCOPE_LABEL_H - 12 end
    else
      ctx.children[#ctx.children + 1] = {
        type = "label",
        x = ctx.x,
        y = ctx.y,
        w = ctx.w,
        text = t(ctx.i18n, "scope_standard", "Standard values for all models"),
        color = Palette.text,
        font = SMLSIZE
      }
      ctx.y = ctx.y + SCOPE_LABEL_H
      if type(ctx.h) == "number" then ctx.h = ctx.h - SCOPE_LABEL_H end
    end

    if ui.activeScope == "model" and not modelStoreReady() then
      ctx.children[#ctx.children + 1] = {
        type = "label",
        x = ctx.x,
        y = ctx.y,
        w = ctx.w,
        text = t(ctx.i18n, "model_store_missing", "Connect the flight controller to save this model's settings."),
        color = Palette.text,
        font = SMLSIZE
      }
      return
    end

    if editRefused(module) then
      ctx.children[#ctx.children + 1] = {
        type = "label",
        x = ctx.x,
        y = ctx.y,
        w = ctx.w,
        text = t(ctx.i18n, "model_needs_connection", "Only with this model connected"),
        color = Palette.text,
        font = SMLSIZE
      }
      return
    end

    if ui.loadError ~= nil then
      local failed = t(ctx.i18n, "theme_settings_load_failed", "This theme's settings could not be loaded")
      ctx.children[#ctx.children + 1] = {
        type = "label",
        x = ctx.x,
        y = ctx.y,
        w = ctx.w,
        text = fitToRow(failed .. ": " .. ui.loadError, SMLSIZE, ctx.w),
        color = Palette.text,
        font = SMLSIZE
      }
      return
    end
  end

  if type(module) == "table" then
    if type(module.build) == "function" then
      module.build(ctx)
      ui.builtKey = drawnKey()
      return
    end
    if type(module.configure) == "function" then
      module.configure(ctx)
      ui.builtKey = drawnKey()
      return
    end
    if ui.activeTheme ~= nil then
      ui.builtKey = drawnKey()
      return
    end
  end

  local children = ctx.children
  local x, y, w = ctx.x, ctx.y, ctx.w
  local i18n = ctx.i18n
  local labelY = y + 10

  children[#children + 1] = {
    type = "label",
    x = x,
    y = labelY,
    w = w,
    text = t(i18n, "no_theme_settings", "No settings available for this dashboard theme"),
    color = Palette.text,
    font = SMLSIZE
  }
end

function M.onClose()
  -- Leaving the page ends the edit: the library reads what applies again, as the dashboard does.
  if DashboardLib then DashboardLib.setEditScope(nil) end
  EditTarget = nil
  Common.resetPageState(ui)
  ui.activeThemeConfigPath = nil
  ui.activePageId = nil
  ui.activeScope = nil
  ui.activeEdited = nil
  ui.activeRefused = nil
  ui.activePage = nil
  ui.activeTheme = nil
  ui.activeModule = nil
  ui.handOver = nil
  ui.builtConnected = nil
  ui.builtKey = nil
  ui.loadError = nil
  ui.reloadOwed = nil
  Common = nil
  DashboardLib = nil
  t = nil
end

return M
