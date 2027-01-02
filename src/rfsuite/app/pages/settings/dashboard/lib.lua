local M = {}

local DEBUG_PREFIX = "[dashboard.lib] "
local INDEX_PATH = _G.rfsuite.paths.core .. "/app/pages/settings/dashboard/theme_index.lua"

local Log = nil
local themesCache = nil
do
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local okLoad, chunk = pcall(loadScript, _G.rfsuite.paths.core .. "/lib/log.lua", mode)
  if okLoad and type(chunk) == "function" then
    local okMod, mod = pcall(chunk)
    if okMod and type(mod) == "table" and type(mod.emit) == "function" then
      Log = mod
    end
  end
end

-- Whether a debug line would be written, asked once where a public function starts, so that a
-- line is formatted only when the log level lets it out. The callers hand over the pieces.
local debugOn = false

local function refreshDebug()
  debugOn = Log ~= nil and Log.wanted("debug") == true
end

local function debugLog(fmt, ...)
  if debugOn then
    Log.emit("dashboard.lib", DEBUG_PREFIX .. string.format(fmt, ...), "debug")
  end
end

-- The theme scan reports in ONE debug line, written where the scan ends, not in a line per
-- folder and per theme: every line is a Log.emit, and opened from the dashboard the scan runs
-- inside the widget's per-call instruction limit. The line keeps what a missing theme is
-- diagnosed with -- how many entries each folder listed and how many became themes, every
-- folder or page entry that was skipped and why, and the themes found. A scan's `log` is a table
-- only while that line is wanted, so nothing is collected below the debug level. It belongs to
-- the scan rather than to this module, because a scan may be taken over several calls and
-- another scan may run to its end in between.
local function scanSkipped(log, fmt, ...)
  if log then
    log.skipped[#log.skipped + 1] = string.format(fmt, ...)
  end
end

local SYSTEM_THEMES_LIST_PATH = _G.rfsuite.paths.core .. "/widgets/dashboard/themes"
local USER_THEMES_LIST_PATH = _G.rfsuite.paths.user .. "/dashboard"
local SYSTEM_THEMES_LOAD_PATH = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/"
local USER_THEMES_LOAD_PATH = _G.rfsuite.paths.user .. "/dashboard/"

local function normalizePath(path)
  if type(path) ~= "string" then return nil end
  if path == "" then return nil end
  return path
end

local function sanitizeThemeKey(path)
  if type(path) ~= "string" then return nil end
  if path == "" then return nil end
  return string.gsub(path, "[^%w]", "_")
end

local function themeConfigKey(path, key)
  local prefix = sanitizeThemeKey(path)
  if not prefix or type(key) ~= "string" or key == "" then return nil end
  return "cfg_" .. prefix .. "_" .. key
end

local function asThemePath(source, folder)
  if type(source) ~= "string" or type(folder) ~= "string" then
    return nil
  end
  if source == "" or folder == "" then
    return nil
  end
  return source .. "/" .. folder
end

local ICON_FILE = "icon.png"

-- A settings page split into pages needs at least two of them: with one, a pilot would press a
-- tile to reach a grid holding the single tile that opens the page.
local MIN_THEME_PAGES = 2

-- An icon is looked up rather than assumed, so a theme that ships none falls back to the tool's
-- own icon instead of drawing an empty tile. Only the theme scan calls this, and that fills a
-- cache, so the card is read once per menu build rather than once per frame.
local function iconExists(path)
  if type(path) ~= "string" or path == "" then return false end
  local file = io.open(path, "r")
  if not file then return false end
  io.close(file)
  return true
end

local function themeIconPath(loadBasePath, folder)
  local path = loadBasePath .. folder .. "/" .. ICON_FILE
  if iconExists(path) then return path end
  return nil
end

-- The optional `pages` list a theme declares in its init.lua, validated. An entry needs an `id`
-- of lowercase letters, digits and underscores -- it becomes part of a menu id -- and a
-- non-empty `title`; ids are unique within the theme and an `icon` is relative to the theme
-- folder. An entry that fails any of it is dropped rather than costing the theme its page, and
-- a list that ends up shorter than two entries is dropped altogether, so everywhere else the
-- presence of the list is what says the theme is split.
-- `checked` is the packager's word that every icon the entry names exists (bin/package,
-- generate_theme_index): an index row of a shipped theme carries it, and its icons are then taken
-- as named instead of opened one by one -- a lookup on the card costs a file open each, and a
-- theme scan otherwise opens every page icon of every theme.
local function themePages(declared, loadBasePath, folder, log, checked)
  if type(declared) ~= "table" then return nil end

  local pages = {}
  local seen = {}
  for i = 1, #declared do
    local entry = declared[i]
    local id = (type(entry) == "table") and entry.id or nil
    local title = (type(entry) == "table") and entry.title or nil
    if type(id) == "string" and string.match(id, "^[a-z0-9_]+$")
      and type(title) == "string" and title ~= "" and not seen[id] then
      seen[id] = true
      local iconPath = nil
      if type(entry.icon) == "string" and entry.icon ~= "" then
        local candidate = loadBasePath .. folder .. "/" .. entry.icon
        if checked or iconExists(candidate) then iconPath = candidate end
      end
      pages[#pages + 1] = { id = id, title = title, iconPath = iconPath }
    else
      scanSkipped(log, "%s page %s (id=%s: invalid or repeated)", folder, i, id)
    end
  end

  if #pages < MIN_THEME_PAGES then
    scanSkipped(log, "%s pages (%s valid, %s needed)", folder, #pages, MIN_THEME_PAGES)
    return nil
  end

  return pages
end

local function appendTheme(themes, nextId, entry, loadBasePath, log)
  if type(entry) ~= "table" then return nextId end
  if type(entry.name) ~= "string" or entry.name == "" then return nextId end
  if type(entry.folder) ~= "string" or entry.folder == "" then return nextId end

  -- Only a shipped theme's row is trusted: a theme on the pilot's own folder can change after
  -- the build, and is looked up as before.
  local checked = entry.checked == true and entry.source == "system"
  local iconPath
  if checked then
    iconPath = type(entry.icon) == "string" and (loadBasePath .. entry.folder .. "/" .. entry.icon) or nil
  else
    iconPath = themeIconPath(loadBasePath, entry.folder)
  end

  local configurePath = nil
  if type(entry.configure) == "string" and entry.configure ~= "" then
    configurePath = loadBasePath .. entry.folder .. "/" .. entry.configure
  end

  themes[#themes + 1] = {
    id = nextId,
    name = entry.name,
    source = entry.source,
    folder = entry.folder,
    path = asThemePath(entry.source, entry.folder),
    configure = entry.configure,
    configurePath = configurePath,
    iconPath = iconPath,
    pages = themePages(entry.pages, loadBasePath, entry.folder, log, checked),
    standalone = entry.standalone == true
  }
  return nextId + 1
end

-- A stop at the instruction limit that lands inside one of the scan's pcalls says nothing about
-- the theme: it is raised on, so the scan's step is stopped and the item taken again on the next
-- one, rather than recorded as a theme that failed to load.
local function raiseLimitStop(err)
  if type(err) == "string" and string.find(err, "CPU limit", 1, true) then
    error(err, 0)
  end
end

local function loadThemeIndex()
  local ok, chunk = pcall(loadScript, INDEX_PATH, "t")
  if not ok then raiseLimitStop(chunk) end
  if not ok or type(chunk) ~= "function" then
    debugLog("theme index missing path=%s", INDEX_PATH)
    return nil
  end

  local loadedOk, index = pcall(chunk)
  if not loadedOk then raiseLimitStop(index) end
  if not loadedOk or type(index) ~= "table" then
    debugLog("theme index invalid path=%s", INDEX_PATH)
    return nil
  end

  return index
end

local function loadIndexedThemes(themes, nextId, log)
  local index = loadThemeIndex()
  if type(index) ~= "table" then
    return nextId
  end
  local firstId = nextId

  for i = 1, #index do
    local entry = index[i]
    local source = entry and entry.source or nil
    local loadBasePath = nil
    if source == "system" then
      loadBasePath = SYSTEM_THEMES_LOAD_PATH
    elseif source == "user" then
      loadBasePath = USER_THEMES_LOAD_PATH
    end

    if loadBasePath then
      nextId = appendTheme(themes, nextId, entry, loadBasePath, log)
    end
  end

  if log then
    log.index = string.format("%s/%s", nextId - firstId, #index)
  end
  return nextId
end

local function collectDirectoryEntries(listBasePath)
  if type(dir) == "function" then
    local iterator = dir(listBasePath)
    -- A folder that is not on the card, the user folder on most radios: the scan's line says
    -- `unlisted(nil)` for it.
    if type(iterator) ~= "function" then
      return nil
    end

    local entries = {}
    for name in iterator do
      entries[#entries + 1] = name
    end
    return entries
  end

  if system and system.listFiles then
    local entries = system.listFiles(listBasePath)
    debugLog("listFiles fallback type=%s path=%s", type(entries), listBasePath)
    return entries
  end

  debugLog("no directory enumeration API available for path=%s", listBasePath)
  return nil
end

-- One entry of a theme folder's listing: the theme it holds, under the id it is given, or nil
-- when the entry holds none. It stores nothing; the scan does (see newThemeScan).
local function scanEntry(rawEntry, loadBasePath, source, id, log)
  if type(rawEntry) ~= "string" or rawEntry == "" then return nil end
  local trimmed = string.gsub(rawEntry, "[/\\]+$", "")
  local folder = string.match(trimmed, "([^/\\]+)$") or trimmed
  if folder == "." or folder == ".." or folder == "" or string.match(folder, "%.%a+$") then
    return nil
  end

  local initPath = loadBasePath .. folder .. "/init.lua"
  local ok, chunk = pcall(loadScript, initPath, "t")
  if not ok then raiseLimitStop(chunk) end
  if not (ok and chunk) then
    scanSkipped(log, "%s/%s (no init.lua)", source, folder)
    return nil
  end
  local initOk, initTable = pcall(chunk)
  if not initOk then raiseLimitStop(initTable) end
  if not (initOk and type(initTable) == "table" and type(initTable.name) == "string") then
    scanSkipped(log, "%s/%s (init.lua %s)", source, folder, initOk and "returned no theme" or "failed")
    return nil
  end

  local configurePath = nil
  if type(initTable.configure) == "string" and initTable.configure ~= "" then
    configurePath = loadBasePath .. folder .. "/" .. initTable.configure
  end

  return {
    id = id,
    name = initTable.name,
    source = source,
    folder = folder,
    path = asThemePath(source, folder),
    configure = initTable.configure,
    configurePath = configurePath,
    iconPath = themeIconPath(loadBasePath, folder),
    pages = themePages(initTable.pages, loadBasePath, folder, log),
    standalone = initTable.standalone == true,
    contract = initTable.contract
  }
end

local function themeApi()
  local path = "widgets/dashboard/theme_api.lua"
  return _G.rfsuite.require and _G.rfsuite.require(path) or assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))()
end

-- Whether an installed theme of the themes repository stands in the place of the shipped one `path` (theme_api.lua, `files`):
-- it is read out of the user folder and listed as the shipped one, whose path its settings go by. Its `source` stays "user",
-- since that says whose code its settings page is.
local function installedInPlace(path) return themeApi().files(path) ~= path end

--- The list `themes` as it stands now. It is kept, and an installed theme can have given its place back since it was read: a new
--- list has the shipped one's entry there.
function M.currentThemes(themes)
  local now = themes
  for i = 1, #themes do
    local theme = themes[i]
    if theme.installed and not installedInPlace(theme.path) then
      if now == themes then now = table.move(themes, 1, #themes, 1, {}) end
      now[i] = theme.installed
    end
  end
  return now
end

--- A stored theme's path as it goes by now: that of an installed theme which was an entry of its own is the shipped one's.
function M.canonicalPath(path)
  return type(path) == "string" and string.sub(path, 1, 5) == "user/" and themeApi().canonical(path) or path
end

--- Whether one of the themes that `config` names under `keys` is written for a newer suite than this one.
function M.newerThemeChosen(themes, config, keys)
  for i = 1, #keys do
    local theme = M.getThemeByPath(themes, config[keys[i]])
    if theme and theme.contract ~= nil then
      if themeApi().newer(theme.contract) then
        refreshDebug()
        debugLog("%s asks for version %s of the theme contract, newer than this suite's", theme.path, theme.contract)
        return true
      end
    end
  end
  return false
end

local SCAN_SOURCES = {
  -- `from` and `to`: the part of a loading bar a folder fills (job.progress). Most cards have no theme
  -- of the pilot's own, so the shipped ones take most of it.
  { list = SYSTEM_THEMES_LIST_PATH, load = SYSTEM_THEMES_LOAD_PATH, source = "system", from = 0, to = 0.8 },
  { list = USER_THEMES_LIST_PATH, load = USER_THEMES_LOAD_PATH, source = "user", from = 0.8, to = 1 },
}

-- How many items one step of a scan takes on: listing a folder is one, and so is each entry of
-- the listing, which loads that theme's init.lua and looks for its icons. A budget rather than a
-- measured optimum, like the caps in lib/precompile.lua: it bounds what one call may do, so a
-- card with many themes takes more steps rather than a dearer one.
local SCAN_ITEMS_PER_STEP = 4

-- Fallback when nothing was found: ensure at least the default theme is available.
local function appendDefaultTheme(themes, log)
  debugLog("no themes found, entering default fallback")
  local defaultPath = "system/default"
  local initPath = SYSTEM_THEMES_LOAD_PATH .. "default/init.lua"
  local ok, chunk = pcall(loadScript, initPath, "t")
  if not ok then raiseLimitStop(chunk) end
  if ok and chunk then
    local initOk, initTable = pcall(chunk)
    if not initOk then raiseLimitStop(initTable) end
    if initOk and type(initTable) == "table" and type(initTable.name) == "string" then
      local configurePath = nil
      if type(initTable.configure) == "string" and initTable.configure ~= "" then
        configurePath = SYSTEM_THEMES_LOAD_PATH .. "default/" .. initTable.configure
      end
      themes[#themes + 1] = {
        id = 1,
        name = initTable.name,
        source = "system",
        folder = "default",
        path = defaultPath,
        configure = initTable.configure,
        configurePath = configurePath,
        iconPath = themeIconPath(SYSTEM_THEMES_LOAD_PATH, "default"),
        pages = themePages(initTable.pages, SYSTEM_THEMES_LOAD_PATH, "default", log),
        standalone = initTable.standalone == true
      }
      debugLog("fallback default accepted")
    end
  else
    debugLog("fallback default init failed path=%s", initPath)
  end
end

--- The theme scan as a job that can be taken over several calls: `job.step()` does a bounded
--- part of it and answers true once it is complete, and `job.themes` is the list from then on --
--- the same list listThemes answers, and the one it caches. A call stopped part way through a
--- step repeats at most the item it was on.
---
--- Opened from the dashboard, the tool runs inside the widget's per-call instruction limit, and
--- the scan loads every installed theme's init.lua; a caller there that cannot afford the whole
--- scan in one call takes it a step at a time (app/lib/dashboard_builder.lua).
function M.newThemeScan(forceRefresh)
  refreshDebug()
  local job = { themes = nil }
  local useCache = forceRefresh ~= true
  local log = debugOn and { skipped = {} } or nil
  local themes = {}
  -- Where the scan stands, as ONE value that a step replaces rather than changes: the source
  -- being read, its listing once taken, the entry next in it, the id the next theme gets, and the
  -- id that source started at. A call stopped part way through an item therefore leaves the
  -- position that item started from, and the item is taken again into the same slot under the
  -- same id -- nothing finished is lost and nothing is stored twice. (A skipped entry's note in
  -- the debug line can then appear twice; that is all.)
  local pos = { source = 1, entries = nil, entry = 1, id = 1, first = 1 }

  local function finish()
    -- Both fallbacks run only when nothing was found, and the index is the packager's list of
    -- the shipped themes: bounded, and on a card that has its theme folders, never reached. They
    -- fill a list of their own that replaces the empty one in one assignment, so a call stopped
    -- part way through them leaves nothing behind and the next step runs them again.
    if #themes == 0 then
      local fallback = {}
      loadIndexedThemes(fallback, 1, log)
      if #fallback == 0 then
        appendDefaultTheme(fallback, log)
      end
      themes = fallback
    end

    -- Themes found per folder as found/listed; `index` appears only when the checked-in list
    -- was read because the scan found nothing.
    if log then
      local paths = {}
      for i = 1, #themes do
        paths[i] = themes[i].path
      end
      debugLog("listThemes count=%s system=%s user=%s%s skipped=%s themes=%s", #themes,
        log.system or "-", log.user or "-", log.index and (" index=" .. log.index) or "",
        #log.skipped > 0 and table.concat(log.skipped, ", ") or "none", table.concat(paths, ","))
    end

    themesCache = M.currentThemes(themes)
    job.themes = themesCache
    return true
  end

  --- How far the scan is, 0 to 1, for a loading bar; it never goes back.
  function job.progress()
    local at = pos
    local src = SCAN_SOURCES[at.source]
    if job.themes or src == nil then return 1 end
    if at.entries == nil then return src.from end
    if at.entry > #at.entries then return src.to end
    return src.from + (src.to - src.from) * (at.entry - 1) / #at.entries
  end

  function job.step()
    if job.themes then return true end
    if useCache and type(themesCache) == "table" then
      debugLog("listThemes cache hit count=%s", #themesCache)
      themesCache = M.currentThemes(themesCache)
      job.themes = themesCache
      return true
    end

    local budget = SCAN_ITEMS_PER_STEP
    while budget > 0 do
      local at = pos
      local src = SCAN_SOURCES[at.source]
      if src == nil then return finish() end
      if at.entries == nil then
        local listed = collectDirectoryEntries(src.list)
        if type(listed) == "table" then
          pos = { source = at.source, entries = listed, entry = 1, id = at.id, first = at.id }
        else
          -- A folder that is not on the card, the user folder on most radios.
          if log then log[src.source] = "unlisted(" .. type(listed) .. ")" end
          pos = { source = at.source + 1, entries = nil, entry = 1, id = at.id, first = at.id }
        end
        budget = budget - 1
      elseif at.entry > #at.entries then
        if log then log[src.source] = string.format("%s/%s", at.id - at.first, #at.entries) end
        pos = { source = at.source + 1, entries = nil, entry = 1, id = at.id, first = at.id }
      else
        local theme = scanEntry(at.entries[at.entry], src.load, src.source, at.id, log)
        local shipped = theme and src.source == "user" and M.getThemeByPath(themes, "system/" .. theme.folder)
        if shipped and M.canonicalPath(theme.path) == shipped.path then
          -- One that has given its place back gives it back at the end of the scan as well (currentThemes). Where a stopped step
          -- is taken again, the installed one stands there already.
          theme.id, theme.path, theme.installed = shipped.id, shipped.path, shipped.installed or shipped
          themes[shipped.id] = theme
          theme = nil
        end
        if theme then themes[at.id] = theme end
        pos = { source = at.source, entries = at.entries, entry = at.entry + 1,
          id = theme and at.id + 1 or at.id, first = at.first }
        budget = budget - 1
      end
    end
    return false
  end

  return job
end

function M.listThemes(forceRefresh)
  local job = M.newThemeScan(forceRefresh)
  while not job.step() do end
  return job.themes
end

--- The one installed theme `path` names, as the scan would list it, read without the others: a
--- page about a single theme needs no list, whose cost grows with every installed theme. Its `id` is
--- its place in a list, so here it is always 1: a theme is known by its path. Nil where its folder
--- holds no theme.
function M.readTheme(path)
  local wanted = normalizePath(path)
  if not wanted then return nil end
  local source, folder = string.match(wanted, "^(%a+)/(.+)$")
  for i = 1, #SCAN_SOURCES do
    local src = SCAN_SOURCES[i]
    if src.source == source then
      local place = source == "system" and installedInPlace(wanted) and USER_THEMES_LOAD_PATH or src.load
      local theme = scanEntry(folder, place, source, 1, nil)
      if theme == nil and place ~= src.load then theme = scanEntry(folder, src.load, source, 1, nil)
      elseif theme and place ~= src.load then theme.source, theme.installed = "user", true end
      if theme and theme.path == wanted then return theme end
    end
  end
  return nil
end

function M.invalidateThemeCache()
  refreshDebug()
  themesCache = nil
  debugLog("theme cache invalidated")
end

function M.getDefaultThemePath(themes)
  if type(themes) == "table" and #themes > 0 then
    return themes[1].path
  end
  return nil
end

function M.getThemeById(themes, id)
  if type(themes) ~= "table" then return nil end
  local wanted = tonumber(id)
  if not wanted then return nil end
  for i = 1, #themes do
    if themes[i].id == wanted then
      return themes[i]
    end
  end
  return nil
end

function M.getThemeByPath(themes, path)
  if type(themes) ~= "table" then return nil end
  local wanted = normalizePath(path)
  if not wanted then return nil end
  for i = 1, #themes do
    if themes[i].path == wanted then
      return themes[i]
    end
  end
  -- Chosen while the installed theme was an entry of its own.
  local other = M.canonicalPath(wanted)
  if other ~= wanted then return M.getThemeByPath(themes, other) end
  return nil
end

function M.getThemeIdByPath(themes, path, fallbackId)
  local theme = M.getThemeByPath(themes, path)
  if theme then return theme.id end
  return fallbackId
end

-- An installed theme in the place of a shipped one says so, for as long as it stands there (currentThemes).
local function listedName(theme)
  if not theme.installed then return theme.name end
  return theme.name .. " (" .. "@i18n(app.pages.settings_dashboard_theme.theme_installed)@" .. ")"
end

function M.buildThemeOptions(themes)
  local options = {}
  if type(themes) ~= "table" then return options end
  for i = 1, #themes do
    local t = themes[i]
    options[#options + 1] = { value = t.id, label = listedName(t) }
  end
  return options
end

function M.buildModelThemeOptions(themes, disabledLabel)
  local options = {
    { value = 0, label = disabledLabel or "Disabled" }
  }
  if type(themes) ~= "table" then return options end
  for i = 1, #themes do
    local t = themes[i]
    options[#options + 1] = { value = t.id, label = listedName(t) }
  end
  return options
end

function M.getConfigurableThemes(themes)
  refreshDebug()
  local configurable = {}
  if type(themes) ~= "table" then return configurable end
  -- One line for the whole list, naming only the themes left out and why.
  local skipped = debugOn and {} or nil
  for i = 1, #themes do
    local t = themes[i]
    if t.standalone ~= true and type(t.configurePath) == "string" and t.configurePath ~= "" then
      configurable[#configurable + 1] = t
    elseif skipped then
      skipped[#skipped + 1] = string.format("%s (%s)", t.path, t.standalone == true and "standalone" or "no configure")
    end
  end
  if skipped then
    debugLog("getConfigurableThemes count=%s of %s skipped=%s", #configurable, #themes,
      #skipped > 0 and table.concat(skipped, ", ") or "none")
  end
  return configurable
end

-- Model overrides: whether a model's own theme and theme settings are used at all.
--
-- Two switches decide it. `model_overrides` in the radio's [dashboard] section allows or
-- forbids per-model overrides on this radio; `overrides` in a model's own [dashboard] section
-- turns them on for that model. Both are optional keys, and an absent one is not a "no": a card
-- written before the switches existed stored per-model values without asking, so an absent
-- radio switch allows, and an absent model switch is answered by what that model's file
-- already holds -- a theme chosen with the old Model Override, or any theme setting. Once a
-- switch has been saved it is the answer, and nothing is inferred any more.
--
-- Switching off never deletes: the model's values stay in its file and are ignored until the
-- switch is turned on again.
local function hasThemeSettings(modelDashboard)
  for k in pairs(modelDashboard) do
    if type(k) == "string" and string.sub(k, 1, 4) == "cfg_" then return true end
  end
  return false
end

function M.overridesAllowed(dashboard)
  if type(dashboard) ~= "table" then return true end
  return dashboard.model_overrides ~= false
end

function M.modelOverridesOn(modelDashboard)
  if type(modelDashboard) ~= "table" then return false end
  if modelDashboard.overrides ~= nil then return modelDashboard.overrides == true end
  return modelDashboard.model_override == true or hasThemeSettings(modelDashboard)
end

function M.modelOverridesActive(dashboard, modelDashboard)
  return M.overridesAllowed(dashboard) and M.modelOverridesOn(modelDashboard)
end

-- The themes a model draws, for the overview: one entry per theme, with the flight phases it is
-- drawn in. The rule is the widget's (resolveThemePathForState in widgets/dashboard/runtime.lua,
-- which keeps its own copy because it runs without this file when it cannot load it): with
-- Per-Phase Themes on, a phase's own select wins over the theme above it; the model's selects
-- count while its overrides are active, and fall back to the radio's.
local PHASES = { "preflight", "inflight", "postflight" }

local function selectedThemePath(value)
  if type(value) == "string" and value ~= "" and value ~= "nil" then return value end
  return nil
end

function M.resolveThemePath(dashboard, modelDashboard, phase)
  if type(dashboard) ~= "table" then dashboard = {} end
  if type(modelDashboard) ~= "table" then modelDashboard = {} end
  local perPhase = dashboard.theme_per_phase == true and phase ~= "preflight"
  if M.modelOverridesActive(dashboard, modelDashboard) then
    local chosen = (perPhase and selectedThemePath(modelDashboard["model_theme_" .. phase]))
      or selectedThemePath(modelDashboard.model_theme_preflight)
    if chosen then return chosen end
  end
  return (perPhase and selectedThemePath(dashboard["theme_" .. phase]))
    or selectedThemePath(dashboard.theme_preflight)
    or "system/default"
end

function M.themesInUse(dashboard, modelDashboard)
  local out, byPath = {}, {}
  for i = 1, #PHASES do
    local path = M.canonicalPath(M.resolveThemePath(dashboard, modelDashboard, PHASES[i]))
    local entry = byPath[path]
    if not entry then
      entry = { path = path, phases = {} }
      byPath[path] = entry
      out[#out + 1] = entry
    end
    entry.phases[#entry.phases + 1] = PHASES[i]
  end
  return out
end

-- Which half of the configuration a theme's settings page is editing. The settings page sets
-- it before it opens a theme's module and clears it when it closes, because the modules read
-- and save through getThemeConfig/setThemeConfig and are not told the scope themselves -- a
-- theme written before scopes existed therefore edits the right half unchanged.
--
--   "standard"  the radio's values, which every model without overrides uses
--   "model"     the connected model's overrides on top of the standard values
--   nil         not editing: the dashboard reading what applies (the two switches decide)
--
-- The scope lives on the session because a theme's module loads its own copy of this file.
function M.setEditScope(scope)
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session
  if type(session) == "table" then
    session.dashboardConfigScope = scope
  end
end

function M.getEditScope()
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session
  if type(session) == "table" then
    return session.dashboardConfigScope
  end
  return nil
end

-- The reason a pilot reads after "Save failed" on a theme's settings page and on the Theme page.
-- The sentences are settings/common.lua's (Common.saveFailureReason), which every other page that
-- writes a settings file reports through as well. That module is read only once a save has
-- failed, so the dashboard widget, which loads this file too, never pays for it. A save that has
-- already failed must not raise on top of it: where common.lua does not load, the store's own
-- answer stands in.
local SettingsCommon = nil

function M.saveFailureReason(i18n, err, modelStore)
  if not SettingsCommon then
    local okLoad, chunk = pcall(loadScript, _G.rfsuite.paths.core .. "/app/pages/settings/common.lua", "t")
    local okRun, mod = false, nil
    if okLoad and type(chunk) == "function" then okRun, mod = pcall(chunk) end
    if not (okRun and type(mod) == "table" and type(mod.saveFailureReason) == "function") then
      return tostring(err or "io")
    end
    SettingsCommon = mod
  end
  return SettingsCommon.saveFailureReason(i18n, err, modelStore)
end

-- The battery levels Urban, Deck, Grid and @KSE4 store for themselves. Since the radio has a pair of its own (Settings >
-- Dashboard > Theme) theirs starts as the word that follows it, and a chosen level carries its sign, "30%". A plain number
-- is from an earlier version, and what it means depends on the file it stands in:
--   In the radio's file a save wrote every value of the page, untouched ones too. So the pair counts: the one those versions
--   started with is no choice, any other is the pilot's, both values of it.
--   A model's file holds what differs from the radio's and nothing else, so each number there is a choice, the old start
--   values too.
-- For the shipped themes only: what a number under such a name means to a theme of the pilot's own is not known here.
-- { yellow, red, the pair those versions started with }; getThemeConfig keeps its last answer beside them, in `last`.
local THEME_LEVELS = {
  ["system/urban"] = { "fuel_low", "fuel_crit", 20, 0 },
  ["system/deck"] = { "fuel_low", "fuel_crit", 20, 0 },
  ["system/grid"] = { "fuel_low", "fuel_crit", 20, 0 },
  ["system/@kse4"] = { "fuel_warn", "fuel_crit", 45, 25 },
}

local function plainLevel(value)
  value = tonumber(value)
  if value == nil or value ~= value then return nil end
  return math.floor(math.max(0, math.min(100, value)))
end

local function signed(value)
  local plain = plainLevel(value)
  return plain and plain .. "%" or value
end

-- The two values of the radio's file, nil where it holds none, in the form they have today; nil for what is no choice.
local function radioLevels(levels, low, critical)
  local plainLow, plainCritical = plainLevel(low), plainLevel(critical)
  if (low ~= nil and not plainLow) or (critical ~= nil and not plainCritical) then return signed(low), signed(critical) end
  if low == nil and critical == nil then return nil end
  plainLow, plainCritical = plainLow or levels[3], plainCritical or levels[4]
  if plainLow == levels[3] and plainCritical == levels[4] then return nil end
  return plainLow .. "%", plainCritical .. "%"
end

--- What the radio's file says for one setting of a theme: the value as it is stored, a battery level of an earlier version
--- in the form it has today, nil where the file says nothing. A model's value is compared with this one.
function M.radioThemeValue(dashboard, path, key)
  local levels = THEME_LEVELS[path]
  if not levels or (key ~= levels[1] and key ~= levels[2]) then return dashboard[themeConfigKey(path, key)] end
  local low, critical = radioLevels(levels, dashboard[themeConfigKey(path, levels[1])], dashboard[themeConfigKey(path, levels[2])])
  if key == levels[1] then return low end
  return critical
end

-- The defaults each theme reads its configuration with, remembered so a save in the model
-- scope can tell a value that deviates from one that merely repeats the standard.
local themeDefaults = {}
-- What finds a theme's settings in a section, by the theme's path; false for a path that is none.
local themePatterns = {}

function M.getThemeConfig(prefs, path, defaults, modelPrefs)
  local out = {}
  local source = defaults or {}
  for k, v in pairs(source) do
    out[k] = v
  end
  if type(path) == "string" and defaults ~= nil then
    themeDefaults[path] = defaults
  end

  local dashboard = prefs and prefs.dashboard
  if type(dashboard) ~= "table" then
    dashboard = {}
  end

  local prefixPattern = themePatterns[path or ""]
  if prefixPattern == nil then
    local prefix = sanitizeThemeKey(path)
    prefixPattern = prefix and ("^cfg_" .. prefix .. "_(.+)$") or false
    themePatterns[path or ""] = prefixPattern
  end

  -- 1. First, apply global preferences
  local stored = false
  if prefixPattern then
    for k, v in pairs(dashboard) do
      local subKey = string.match(k, prefixPattern)
      if subKey then
        out[subKey] = v
        stored = true
      end
    end
  end
  for k in pairs(source) do
    local key = themeConfigKey(path, k)
    if key and dashboard[key] ~= nil then
      out[k] = dashboard[key]
    end
  end

  -- What stands in `out` by now is the radio's, and beside it the defaults a settings page hands over.
  local levels = stored and THEME_LEVELS[path]
  if levels then
    local lowKey, criticalKey = levels[1], levels[2]
    local low, critical, defaultLow, defaultCritical = out[lowKey], out[criticalKey], source[lowKey], source[criticalKey]
    if defaultLow ~= nil or defaultCritical ~= nil then
      low, critical = dashboard[themeConfigKey(path, lowKey)], dashboard[themeConfigKey(path, criticalKey)]
    end
    if low ~= nil or critical ~= nil then
      -- Worked out once for the values in the file: a theme is loaded in the pass that starts the flight, too, and that one
      -- has nothing to spare. Kept in one assignment, so that a stop at the instruction limit leaves no half of it.
      local last = levels.last
      if not last or last[1] ~= low or last[2] ~= critical then
        local ownLow, ownCritical = radioLevels(levels, low, critical)
        last = { low, critical, ownLow, ownCritical }
        levels.last = last
        if ownLow == nil and ownCritical == nil then
          refreshDebug()
          debugLog("%s: battery levels %s and %s are what an earlier version started with, the radio's count", path, low, critical)
        end
      end
      low, critical = last[3], last[4]
      if low == nil then low = defaultLow end
      if critical == nil then critical = defaultCritical end
      out[lowKey], out[criticalKey] = low, critical
    end
  end

  -- 2. Then, apply model-specific preferences (higher priority), when they apply at all
  local scope = M.getEditScope()
  local useModel = false
  if type(modelPrefs) == "table" then
    if scope == "model" then
      useModel = true
    elseif scope == nil then
      useModel = M.modelOverridesActive(dashboard, modelPrefs.dashboard)
    end
  end
  if useModel then
    local modelDashboard = modelPrefs.dashboard
    if type(modelDashboard) == "table" then
      if prefixPattern then
        for k, v in pairs(modelDashboard) do
          local subKey = string.match(k, prefixPattern)
          if subKey then
            out[subKey] = v
          end
        end
      end
      for k in pairs(source) do
        local key = themeConfigKey(path, k)
        if key and modelDashboard[key] ~= nil then
          out[k] = modelDashboard[key]
        end
      end
    end
  end

  return out
end

local function sameValue(a, b)
  if type(a) == "number" and type(b) == "number" then
    return math.abs(a - b) < 1e-6
  end
  return a == b
end

M.themeConfigKey = themeConfigKey
M.sameThemeValue = sameValue

-- Where a save lands is the scope the page is editing, never whether a flight controller
-- happens to be connected. The standard scope writes the radio's file and leaves every model
-- file alone. The model scope writes only what deviates: a value equal to the standard one --
-- the radio's value where it has one, the theme's default otherwise -- is removed from the model
-- rather than stored, so the model's file lists exactly its overrides and a later change of the
-- standard still reaches every value the model never changed. Without the model's store the
-- model scope saves nothing: writing its values into the radio's file instead would change the
-- standard for every model.
function M.setThemeConfig(prefs, path, values, modelPrefs, options, readDefaults)
  if type(values) ~= "table" then return end
  -- A voltage form distinguishes an untouched automatic range from an explicitly edited one.
  -- Other callers retain the existing write contract when they pass no options.
  local preserveVoltage = options and options.voltageEdited == false

  if M.getEditScope() == "model" then
    if type(modelPrefs) ~= "table" then return end
    local global = (type(prefs) == "table" and type(prefs.dashboard) == "table") and prefs.dashboard or {}
    local defaults = readDefaults or themeDefaults[path] or {}
    modelPrefs.dashboard = modelPrefs.dashboard or {}
    -- Editing the model's overrides is the decision to have them; a model that only inferred
    -- the switch from its file would lose it with its last deviating value.
    if modelPrefs.dashboard.overrides == nil then modelPrefs.dashboard.overrides = true end
    for k, v in pairs(values) do
      local key = themeConfigKey(path, k)
      if key and not (preserveVoltage and (k == "v_min" or k == "v_max")) then
        local standard = M.radioThemeValue(global, path, k)
        local explicitVoltage = options and options.voltageEdited == true and (k == "v_min" or k == "v_max")
        if standard == nil and not explicitVoltage then standard = defaults[k] end
        if standard ~= nil and sameValue(v, standard) then
          modelPrefs.dashboard[key] = nil
        else
          modelPrefs.dashboard[key] = v
        end
      end
    end
    return
  end

  if type(prefs) ~= "table" then return end
  prefs.dashboard = prefs.dashboard or {}
  for k, v in pairs(values) do
    local key = themeConfigKey(path, k)
    if key and not (preserveVoltage and (k == "v_min" or k == "v_max")) then
      prefs.dashboard[key] = v
    end
  end
end

-- Sort the keys directly, so the sort needs no Lua comparator.
function M.collectModelOverrideKeys(modelPrefs)
  local dashboard = type(modelPrefs) == "table" and modelPrefs.dashboard or nil
  local keys = {}
  if type(dashboard) == "table" then
    local match, n = string.match, 0
    for key in pairs(dashboard) do
      if type(key) == "string" and match(key, "^cfg_") then
        n = n + 1
        keys[n] = key
      end
    end
    table.sort(keys)
  end
  return keys
end

-- The overrides a model's file holds, for the overview: one entry per theme setting, with the
-- theme it belongs to (by path, where one of `themes` matches its key), the model's value and
-- the radio's standard value (nil where the radio has none and the theme's default applies).
-- An optional inclusive page range resolves only those entries. The returned sorted keys can be
-- reused while the model's dashboard keys are unchanged.
function M.listModelOverrides(prefs, modelPrefs, themes, first, last, keys)
  local out = {}
  local modelDashboard = type(modelPrefs) == "table" and modelPrefs.dashboard or nil
  if type(modelDashboard) ~= "table" then return out, 0 end
  local global = (type(prefs) == "table" and type(prefs.dashboard) == "table") and prefs.dashboard or {}

  local prefixes = {}
  if type(themes) == "table" then
    for i = 1, #themes do
      local theme = themes[i]
      local prefix = sanitizeThemeKey(theme.path)
      if prefix then prefixes[prefix] = prefixes[prefix] or theme end
    end
  end

  keys = keys or M.collectModelOverrideKeys(modelPrefs)
  local count = #keys
  -- Clamp to the last page when its final row has been removed.
  if first and last and first > count then
    local rows = last - first + 1
    first = math.max(1, math.floor((count - 1) / rows) * rows + 1)
    last = first + rows - 1
  end
  for i = first or 1, math.min(last or count, count) do
    local key = keys[i]
    local theme, setting = nil, string.sub(key, 5)
    -- Try the longest possible theme prefix first, keeping the first theme on a tie.
    local prefix = string.match(setting, "^(.+)_")
    while prefix do
      theme = prefixes[prefix]
      if theme then
        setting = string.sub(setting, #prefix + 2)
        break
      end
      prefix = string.match(prefix, "^(.+)_")
    end
    local standard = global[key]
    if standard ~= nil and theme then standard = M.radioThemeValue(global, theme.path, setting) end
    out[#out + 1] = { key = key, theme = theme, setting = setting, value = modelDashboard[key], standard = standard }
  end

  return out, count, keys
end

return M
