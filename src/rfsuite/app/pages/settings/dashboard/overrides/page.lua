-- Settings > Dashboard > Settings > Per-Model Settings: the models the card holds a store for, and
-- the page of one of them.
--
-- The list: every model with a store on the card -- the connected one first, then those with
-- settings of their own, then the rest, by name -- read one store per pass under a loading bar
-- (model_list.lua). A model is named by the craft name its flight controller reported; without
-- one, and where two share a name, the first eight characters of its id say which it is, or the
-- whole id where those are the same too. A store that cannot be read is listed and cannot be opened, and
-- one that is not under its own name yet only once its board has connected.
--
-- A model's page, under a bar naming the model: its own-settings switch and its theme (per flight
-- phase where Per-Phase Themes is on), one row per theme it draws that opens that theme's settings
-- for this model alone, and every theme setting the model's file holds beside the standard value
-- it replaces, each with Reset, and Reset all. The tapped model is the one edited, whether it is
-- connected or not, and connecting or unplugging a flight controller does not change it
-- (edit_target.lua): its values are read for it and saved only into its file.
--
-- The theme rows open entries of this page's own menu list, which the dashboard settings builder
-- fills with the model-scope theme entries. The menu registry opens an entry of the list that
-- belongs to the current menu id, and this page's id is that menu id, so opening one of them is
-- the same step a tile press takes, and going back returns here.

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local function requireModule(path)
  if _G.rfsuite and _G.rfsuite.require then return _G.rfsuite.require(path) end
  return loadModule(path)
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Common = nil
local Controls = nil
local DashboardLib = nil
local ThemeLoad = nil
local ConfirmDialog = nil
local EditTarget = nil
local ModelList = nil
local Log = nil

-- The list and a model's page both work from the card, so the page stays open when the link drops: a
-- model's page may hold edits that are not saved yet, and its Save does not need the link.
local M = { handlesDisconnect = true }

local ui = {
  loaded = false,
  dirty = false,
  config = {},
  themes = nil,
  notice = nil,
  view = "list",
}

ui.runtime = nil
local t = nil

local NOTE_LINE_H = 24
-- Models drawn at once. Each row costs a fixed share of the build, so the list is shown a page at a
-- time and its build stays the same however many models the card holds.
local ROWS_PER_PAGE = 25
local SECTION_ROWS = 5
local RESET_BTN_W = 96
local THEME_BTN_W = 240
local BANNER_H = 30
local MODEL_KEYS = { "overrides", "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }
local THEME_KEYS = { "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }
local NOT_INSTALLED_ID = -1

local function log(level, fmt, ...)
  if Log and type(Log.emitf) == "function" then
    Log.emitf("dashboard.models", level, fmt, ...)
  end
end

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
  if not EditTarget then
    EditTarget = requireModule("app/pages/settings/dashboard/edit_target.lua")
  end
  if Log == nil then
    local ok, mod = pcall(requireModule, "lib/log.lua")
    Log = ok and mod or false
  end
  if not ui.runtime then
    ui.runtime = Common.createFormRuntime(ui)
  end
  if not t then
    t = Common.pageT("settings_dashboard_overrides")
  end
end

local function getSession()
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  if type(session) == "table" then return session end
  return nil
end

local function getPreferences(ctx)
  if ctx and type(ctx.preferences) == "table" then return ctx.preferences end
  local root = type(_G) == "table" and _G.rfsuite or nil
  if root and type(root.preferences) == "table" then return root.preferences end
  return nil
end

local function radioDashboard(ctx)
  local prefs = getPreferences(ctx)
  return prefs and type(prefs.dashboard) == "table" and prefs.dashboard or {}
end

-- The id of the board connected now with its store loaded, or nil; a store that could not be read
-- counts as not loaded (edit_target.lua connectedId).
local function connectedId()
  local session = getSession()
  local prefs = session and session.modelPreferences
  if session and session.mcu_id ~= nil and type(prefs) == "table" and prefs.loadError == nil then return session.mcu_id end
  return nil
end

-- The name a store goes by: its craft name, or "Unnamed"; its id where the name alone does not tell it
-- apart: its first eight characters, the first of the three words the flight controller reports.
local function shortId(id)
  return string.sub(tostring(id or ""), 1, 8)
end

-- Stores with the same key share the short id, so it does not tell them apart, whatever their names:
-- two names may be cut to the same text. Counted beside the names; the "\0" keeps the two apart.
local function idKey(record)
  return "\0" .. shortId(record.mcuId)
end

local function idText(record, duplicates)
  local whole = duplicates and duplicates[idKey(record)]
  return " (" .. (whole and tostring(record.mcuId) or shortId(record.mcuId)) .. ")"
end

-- The name and the part that tells it apart, separately, so a row cut to its width keeps the id.
local function labelParts(i18n, record, duplicates)
  local name = record.name
  if name == nil then
    return t(i18n, "unnamed", "Unnamed"), idText(record, duplicates)
  end
  if duplicates and duplicates[name] then return name, idText(record, duplicates) end
  return name, ""
end

-- The connected model's craft name as its session has it now: the connect writes it after the list
-- may have read the store.
local function liveCraftName()
  local session = getSession()
  local prefs = session and session.modelPreferences
  local craft = type(prefs) == "table" and prefs.craft or nil
  local name = type(craft) == "table" and craft.name or nil
  if type(name) == "string" and name ~= "" then return name end
  -- A board with no store yet has its name in the session alone.
  name = session and session.modelName
  if type(name) == "string" and name ~= "" then return name end
  return nil
end

-- A text cut to a width with "...", as the settings page cuts a row (fitToRow there).
local ELLIPSIS = "..."
local function textWidth(text, font)
  local fn = lcd and lcd.sizeText
  if type(fn) == "function" then
    local ok, w = pcall(fn, text, font)
    if not ok then
      -- A stop at the instruction limit is raised on; only a font the radio cannot measure falls back.
      local isStop = _G.rfsuite and _G.rfsuite.isCpuLimitError
      if (type(isStop) == "function" and isStop(w)) or string.find(tostring(w), "CPU limit", 1, true) then error(w, 0) end
    end
    w = tonumber(w)
    if ok and w then return w end
  end
  return #text * 7
end

local function fitToWidth(text, font, maxW)
  if type(maxW) ~= "number" or maxW <= 0 or textWidth(text, font) <= maxW then return text end
  local room = maxW - textWidth(ELLIPSIS, font)
  local best, lo, hi = 0, 0, #text - 1
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local n = mid
    while n > 0 do
      local byte = string.byte(text, n + 1)
      if not byte or byte < 0x80 or byte >= 0xC0 then break end
      n = n - 1
    end
    if textWidth(string.sub(text, 1, n), font) <= room then
      if n > best then best = n end
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return (string.gsub(string.sub(text, 1, best), "[%.%s:]+$", "")) .. ELLIPSIS
end

local function formatValue(i18n, value)
  if type(value) == "boolean" then
    if value then return t(i18n, "value_on", "On") end
    return t(i18n, "value_off", "Off")
  end
  if type(value) == "number" then
    -- Compare floats: the radio's Lua floors floats in mixed integer/float equality.
    if value == math.floor(value) + 0.0 then
      return string.format("%d", math.floor(value))
    end
    -- Two decimals without the trailing zeros: 18.5 rather than 18.50.
    local text = string.gsub(string.format("%.2f", value), "%.?0+$", "")
    return text
  end
  return tostring(value)
end

-- A line of text, and the height it takes. A label narrower than its text wraps rather than
-- clipping, so the advance is measured instead of assumed.
local function appendNote(children, x, y, w, text)
  children[#children + 1] = {
    type = "label", x = x, y = y, w = w, text = text, color = Palette.text, font = SMLSIZE
  }
  local lines = 1
  if type(Controls.estimateWrappedTextHeight) == "function" then
    local total = Controls.estimateWrappedTextHeight(text, w, SMLSIZE)
    -- A single word always occupies one line, independent of the label width.
    if ui.noteLineHeight == nil then
      ui.noteLineHeight = Controls.estimateWrappedTextHeight("Ag", w, SMLSIZE)
    end
    local one = ui.noteLineHeight
    if type(total) == "number" and type(one) == "number" and one > 0 then
      lines = math.floor((total / one) + 0.5)
      if lines < 1 then lines = 1 end
    end
  end
  return lines * NOTE_LINE_H
end

-- A row of the list without a button: one line, the name cut where it has to be. Not a note: measuring
-- where a text wraps costs an amount per character, and a card may hold a page full of these.
local function appendLine(children, x, y, w, name, tail)
  children[#children + 1] = {
    type = "label", x = x, y = y, w = w, color = Palette.text, font = SMLSIZE,
    text = fitToWidth(name, SMLSIZE, w - textWidth(tail, SMLSIZE)) .. tail
  }
  return NOTE_LINE_H
end

-- The settings a theme that declares boxes takes from the shared pages
-- (app/pages/settings/dashboard/fields_form.lua) are stored under names made for the store --
-- `field_postflight_5_7`, `theme_key_mdl` -- and hold catalogue ids. They are described as the
-- pages show them: the page, the tile's caption or the key, and the chosen value's label. The
-- modules that know those names are loaded only for a model that has such a setting, and the
-- tile captions read a theme's phase module once per page visit.
local PHASE_TITLES = {
  preflight = "@i18n(app.pages.settings_dashboard_settings.page_preflight)@",
  inflight = "@i18n(app.pages.settings_dashboard_settings.page_inflight)@",
  postflight = "@i18n(app.pages.settings_dashboard_settings.page_postflight)@",
}
local KEY_NAMES = { pageDown = "PAGE >", pageUp = "PAGE <", mdl = "MDL", sys = "SYS", tele = "TELE" }
local Fields, FieldsForm, Keys = nil, nil, nil

local function captionFolder(theme)
  return type(theme) == "table" and type(theme.configurePath) == "string"
    and string.match(theme.configurePath, "^(.*/)[^/]*$") or nil
end

local function tileCaption(theme, phase, setting)
  local folder = captionFolder(theme)
  local captions = folder and ui.captions and ui.captions[folder .. phase]
  return captions and captions[setting]
end

local function sectionRows(ctx, section)
  local page = math.min(math.max(ui.sectionPage or 1, 1), math.max(1, math.ceil(#section.keys / SECTION_ROWS)))
  ui.sectionPage = page
  return DashboardLib.listModelOverrides(getPreferences(ctx), section.prefs, ui.themes,
    (page - 1) * SECTION_ROWS + 1, page * SECTION_ROWS, section.keys)
end

-- Collect the keys first, then prepare at most one theme's phase captions per pass. The layout
-- only uses captions once all the rows it will draw have theirs, including an empty caption set.
local pendingCaptions = {}
local function stepSection(ctx, section)
  if section.keys == nil then
    section.keys = DashboardLib.collectModelOverrideKeys(section.prefs)
    log("debug", "model page: collected %d override keys", #section.keys)
    return false
  end
  if section.readyPage == ui.sectionPage then return true end
  local rows = sectionRows(ctx, section)
  ui.captions = ui.captions or {}
  for i = 1, #rows do
    local entry = rows[i]
    local phase = string.match(entry.setting, "^field_(%a+)_")
    local folder = phase and PHASE_TITLES[phase] and captionFolder(entry.theme)
    if folder then
      local cacheKey = folder .. phase
      if ui.captions[cacheKey] == nil then
        -- A stopped load leaves an empty caption set so later passes can use the setting keys.
        ui.captions[cacheKey] = pendingCaptions
        log("trace", "model page: loading captions for %s", cacheKey)
        if FieldsForm == nil then FieldsForm = loadModule("app/pages/settings/dashboard/fields_form.lua") end
        local captions = {}
        local tiles = FieldsForm.new(folder, { [phase] = phase .. ".lua" }).rowsFor(phase, {})
        for j = 1, #tiles do captions[tiles[j].key] = tiles[j].title or tiles[j].defaultLabel end
        ui.captions[cacheKey] = captions
        return false
      elseif ui.captions[cacheKey] == pendingCaptions then
        ui.captions[cacheKey] = {}
        log("warn", "model page: caption load did not complete for %s", cacheKey)
      end
    end
  end
  section.readyPage = ui.sectionPage
  return true
end

-- The setting's name and a formatter for its values, for a shared-page setting; nil otherwise.
local function sharedSetting(entry)
  local setting = tostring(entry.setting)
  local phase = string.match(setting, "^field_(%a+)_")
  if phase and PHASE_TITLES[phase] then
    if Fields == nil then Fields = loadModule("widgets/dashboard/fields.lua") end
    local name = PHASE_TITLES[phase] .. ": " .. (tileCaption(entry.theme, phase, setting) or setting)
    return name, function(value)
      local chosen = Fields.entry(value)
      return chosen and chosen.label or tostring(value)
    end
  end
  if string.sub(setting, 1, 10) == "theme_key_" then
    if Keys == nil then Keys = loadModule("widgets/dashboard/keys.lua") end
    for i = 1, #Keys.THEME_KEYS do
      local key = Keys.THEME_KEYS[i]
      if key.pref == setting then
        return "@i18n(app.pages.settings_dashboard_settings.theme_key)@ " .. KEY_NAMES[key.id], function(value)
          for j = 1, #Keys.THEME_OPTIONS do
            if Keys.THEME_OPTIONS[j].value == value then return Keys.THEME_OPTIONS[j].label end
          end
          return tostring(value)
        end
      end
    end
  end
  return nil
end

-- One row per override: which theme and setting, the model's value, and what it replaces.
local function describeOverride(i18n, entry)
  local themeName = entry.theme and entry.theme.name or t(i18n, "unknown_theme", "Theme not installed")
  local setting, format = sharedSetting(entry)
  if setting == nil then
    setting = tostring(entry.setting)
    format = function(value) return formatValue(i18n, value) end
  end
  local standard
  if entry.standard ~= nil then
    standard = t(i18n, "standard", "standard") .. " " .. format(entry.standard)
  else
    standard = t(i18n, "theme_default", "theme default")
  end
  return themeName .. " / " .. setting .. " = " .. format(entry.value) .. "  (" .. standard .. ")"
end

local function appendButton(children, x, y, w, h, text, press)
  children[#children + 1] = {
    type = "button",
    x = x, y = y, w = w, h = h,
    text = text,
    press = press
  }
end

-- Which flight phases a theme is drawn in, as the label of its row.
local function describePhases(i18n, phases)
  if #phases >= 3 then
    return t(i18n, "phase_all", "All flight phases")
  end
  local names = {
    preflight = t(i18n, "phase_preflight", "Preflight"),
    inflight = t(i18n, "phase_inflight", "Inflight"),
    postflight = t(i18n, "phase_postflight", "Postflight"),
  }
  local parts = {}
  for i = 1, #phases do
    parts[#parts + 1] = names[phases[i]] or tostring(phases[i])
  end
  return table.concat(parts, ", ")
end

-- A form row like the settings pages draw theirs: what it is about on the left, the button that
-- opens it on the right, and a divider below. Returns the height it takes.
local function appendThemeRow(children, x, y, w, btnH, labelText, buttonText, press)
  local rowH = math.max(Controls.ROW_H or 0, btnH + 8)
  local btnW = math.min(THEME_BTN_W, w)
  local btnX = x + w - btnW - 10
  children[#children + 1] = {
    type = "label", x = x, y = Controls.labelY(y, rowH), w = btnX - x - 8,
    text = labelText, color = Palette.text, font = SMLSIZE
  }
  appendButton(children, btnX, Controls.controlY(y, rowH, btnH), btnW, btnH, buttonText, press)
  children[#children + 1] = {
    type = "rectangle", x = x, y = y + rowH, w = w, h = 1,
    color = Palette.border, filled = true
  }
  return rowH + 1
end


-- â”€â”€ The list â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

-- Whether a model's store holds anything of its own: a theme for any flight phase, or a setting.
local function phaseThemeCount(record)
  return type(record.phaseThemes) == "table" and #record.phaseThemes or 0
end

local function hasOwnSettings(record)
  return record.modelTheme ~= nil or phaseThemeCount(record) > 0 or (record.deviations or 0) > 0
end

-- The installed theme at `path`. The list asks up to four times a row, so the themes are walked once for
-- all of them, not once for each question: with many themes that alone would fill a widget call.
local function installedTheme(path)
  if ui.themesByPath == nil or ui.themesIndexed ~= ui.themes then
    local byPath = {}
    for i = #ui.themes, 1, -1 do byPath[ui.themes[i].path] = ui.themes[i] end
    -- What it was made of last: stopped in between, it is made again.
    ui.themesByPath = byPath
    ui.themesIndexed = ui.themes
  end
  -- One chosen as "user/urban", before the installed one took the shipped one's place, is listed by that one's path.
  return ui.themesByPath[path] or ui.themesByPath[DashboardLib.canonicalPath(path)]
end

-- What the list says about a model, in one short phrase.
local function statusText(i18n, record)
  if not record.ownOn then
    if hasOwnSettings(record) then return t(i18n, "status_off", "own settings off") end
    return t(i18n, "status_standard", "Standard")
  end
  -- A theme the model chose for any phase that is not on the card any more is what matters most.
  local chosen = { record.modelTheme }
  for i = 1, phaseThemeCount(record) do chosen[#chosen + 1] = record.phaseThemes[i] end
  for i = 1, #chosen do
    if not installedTheme(chosen[i]) then
      return t(i18n, "status_theme_missing", "theme missing")
    end
  end
  if record.modelTheme ~= nil then
    local theme = installedTheme(record.modelTheme)
    return t(i18n, "status_theme", "own theme") .. ": " .. tostring(theme.name)
  end
  if phaseThemeCount(record) > 0 then return t(i18n, "status_phase_themes", "own phase themes") end
  if (record.deviations or 0) > 0 then
    return tostring(record.deviations) .. " " .. t(i18n, "status_different", "different")
  end
  return t(i18n, "status_standard", "Standard")
end

-- Connected first, then the models with settings of their own, then the rest; by name in each, and
-- by id between namesakes. The order is made a few stores per pass (wakeup), each inserted where it
-- belongs, so neither the build nor one pass pays for every model on the card; the build only labels
-- and draws the rows of its page.
local SORT_PER_PASS = 10
-- What a row leaves a name at least; less, and the label goes on a line of its own above the button.
local MIN_NAME_W = 60

local function rowFor(record, live, liveName, unnamed)
  if live ~= nil and record.mcuId == live and liveName ~= nil then record.name = liveName end
  local rank = 3
  if live ~= nil and record.mcuId == live then
    rank = 1
  elseif record.ownOn and hasOwnSettings(record) then
    rank = 2
  end
  return { record = record, rank = rank, sortKey = string.lower(record.name or unnamed) .. "\0" .. tostring(record.mcuId) }
end

local function before(a, b)
  if a.rank ~= b.rank then return a.rank < b.rank end
  return a.sortKey < b.sortKey
end

local function startSort(i18n)
  ui.sort = { rows = {}, next = 1, dupes = {}, firstOf = {}, live = connectedId(), liveName = liveCraftName(),
    unnamed = string.lower(t(i18n, "unnamed", "Unnamed")) }
end

-- Marks `key` once a second store carries it. The first store per key is kept, so a store taken again
-- after a stopped pass is not its own twin.
local function noteTwin(sort, key, record)
  local first = sort.firstOf[key]
  if first == nil then
    sort.firstOf[key] = record
  elseif first ~= record then
    sort.dupes[key] = true
  end
end

-- Up to SORT_PER_PASS stores into the order; true once every store is in, and then the order is the
-- list's (published last, so a pass stopped part way leaves the list still being sorted).
local function stepSort()
  local sort = ui.sort
  local records = ui.job and ui.job.records or {}
  local last = math.min(#records, sort.next + SORT_PER_PASS - 1)
  for i = sort.next, last do
    local row = rowFor(records[i], sort.live, sort.liveName, sort.unnamed)
    local lo, hi = 1, #sort.rows
    while lo <= hi do
      local mid = math.floor((lo + hi) / 2)
      if before(row, sort.rows[mid]) then hi = mid - 1 else lo = mid + 1 end
    end
    -- A pass stopped part way takes this store again on the next pass, so both halves hold however
    -- often they run: names and short ids are counted by noteTwin, and the row goes in once -- equal
    -- keys sort after one another, so a copy would stand right before `lo`.
    if records[i].name then noteTwin(sort, records[i].name, records[i]) end
    noteTwin(sort, idKey(records[i]), records[i])
    local prev = sort.rows[lo - 1]
    if not (prev and prev.record == records[i]) then table.insert(sort.rows, lo, row) end
    sort.next = i + 1
  end
  if sort.next <= #records then return false end
  ui.dupes, ui.rowsLive, ui.rowsLiveName = sort.dupes, sort.live, sort.liveName
  ui.listDrawn = false
  ui.rows = sort.rows
  ui.sort = nil
  log("info", "model list: %d store(s) in order", #ui.rows)
  return true
end

-- One bar for the whole way to the list: the themes where this visit reads them, then the stores, and
-- the last tenth their order.
local THEMES_SHARE, ORDER_FROM = 0.4, 0.9

local function listProgress()
  if ui.themeScan then return ThemeLoad.progress(ui) * (ui.view ~= "model" and THEMES_SHARE or 1) end
  -- Full once the order holds for the model connected now: for another one the stores may be read again.
  if ui.job and ui.job.done and ui.rows then return ui.rowsLive == connectedId() and 1 or ORDER_FROM end
  if ui.job and ui.job.done and ui.sort then
    local total = ui.job.records and #ui.job.records or 0
    return ORDER_FROM + (1 - ORDER_FROM) * (total > 0 and (ui.sort.next - 1) / total or 1)
  end
  return ORDER_FROM * (ui.job and ui.job.progress() or 0)
end

-- What the bar shows for `at`, how far the present part of the reading is. A part that starts lower
-- than the last one ended (the stores after the themes, a reading taken again for a model that just
-- connected, Back while the themes are read) fills what is left of the bar, so it never goes back.
-- `bar` lasts until the page or the list is drawn.
local function onward(bar, at)
  if at < bar.at then bar.base = bar.shown end
  bar.at = at
  bar.shown = bar.base + (1 - bar.base) * at
  return bar.shown
end

-- What the host shows while the page reads: the installed themes first, then the models. It names the
-- models only on the way to the list; a model's page waits for the themes alone.
local function reading(i18n)
  local bar = ui.bar or { base = 0, at = 0, shown = 0 }
  ui.bar = bar
  return "loading", function() return onward(bar, listProgress()) end,
    ui.view ~= "model" and t(i18n, "loading_message", "Reading the models on the card") or nil
end

-- For a rebuild that shows another view of the page -- a model from the list, the list's next part, the list
-- again -- which starts at its top. A rebuild of the same view, for a link that came or went, keeps the scroll.
local function showOtherView(ctx)
  local fn = ui.rebuildAtTop or (ctx and ctx.requestRebuild)
  if type(fn) == "function" then fn() end
end

-- Whether the models are read and in order, so that the list can be drawn.
local function listReady(i18n, armed)
  if not ui.job then
    if not ModelList then ModelList = requireModule("app/pages/settings/dashboard/model_list.lua") end
    ui.job = ModelList.newJob()
    ui.jobLive = connectedId()
    ui.rows, ui.sort = nil, nil
    log("debug", "model list: reading the stores")
  end
  -- Armed, the host calls no page's wakeup: the stores are read and put in order here in one go. That
  -- is the tool on its own, which has no per-call limit; the dashboard closes the tool on arming.
  if armed then
    while not ui.job.step() do end
  end
  local live = connectedId()
  -- A model that connects again is a new connection: one that was unreadable is then read again.
  if live == nil then ui.jobLive = nil end
  if ui.job.done and ui.rows and (ui.rowsLive ~= live or ui.rowsLiveName ~= liveCraftName()) then
    ui.rows, ui.sort = nil, nil
    log("debug", "model list: connected model now %s, sorted again", tostring(live))
  end
  -- A model that connected after the reading began -- before it ended included -- may have a store
  -- the list has not read, so the stores are read again, once per model that connects.
  if ui.job.done and live ~= nil and live ~= ui.jobLive then
    local known = false
    local records = ui.job.records or {}
    for i = 1, #records do
      if records[i].mcuId == live and not records[i].error and not records[i].connectFirst then known = true end
    end
    if not known then
      log("debug", "model list: %s connected and not listed, the stores are read again", tostring(live))
      ui.job = nil
      return listReady(i18n, armed)
    end
    ui.jobLive = live
  end
  if ui.job.done and not ui.rows and not ui.sort then startSort(i18n) end
  if armed then
    while ui.sort and not stepSort() do end
  end
  return ui.job.done and ui.rows ~= nil
end

local function buildList(ctx, children, x, y, w, h, i18n, btnH)
  local cursorY = y
  local live = connectedId()
  if not DashboardLib.overridesAllowed(radioDashboard(ctx)) then
    cursorY = cursorY + appendNote(children, x, cursorY, w,
      t(i18n, "radio_off", "Switched off on the radio: every model uses the standard values."))
  end
  if #ui.rows == 0 then
    appendNote(children, x, cursorY, w,
      t(i18n, "no_models", "No model has been connected yet. A model is listed once its flight controller has been connected."))
    ui.listDrawn, ui.bar = true, nil
    return
  end

  local connected = " " .. t(i18n, "connected", "(connected)")
  local labelW = w - math.min(THEME_BTN_W, w) - 20
  local pages = math.max(1, math.ceil(#ui.rows / ROWS_PER_PAGE))
  local page = math.min(math.max(ui.listPage or 1, 1), pages)
  ui.listPage = page
  local first = (page - 1) * ROWS_PER_PAGE + 1
  local last = math.min(#ui.rows, page * ROWS_PER_PAGE)
  for i = first, last do
    local row = ui.rows[i]
    local record = row.record
    local rowName, rowSuffix = labelParts(i18n, record, ui.dupes)
    local suffix = rowSuffix
    if live ~= nil and record.mcuId == live then suffix = suffix .. connected end
    -- A broken file: the connected model can be opened all the same, on the values its session has, and its
    -- Save writes the file anew.
    if record.error and record.mcuId ~= live then
      cursorY = cursorY + appendLine(children, x, cursorY, w,
        t(i18n, "unreadable", "Unreadable"), idText(record, ui.dupes))
    elseif record.connectFirst and record.mcuId ~= live then
      cursorY = cursorY + appendLine(children, x, cursorY, w,
        rowName, rowSuffix .. " - " .. t(i18n, "connect_first", "Connect once to edit"))
    else
      local nameW = labelW - textWidth(suffix, SMLSIZE)
      local label = ""
      if nameW < MIN_NAME_W and textWidth(rowName, SMLSIZE) > nameW then
        -- A whole id, or an id and "(connected)", does not fit beside the button of a narrow screen.
        cursorY = cursorY + appendLine(children, x, cursorY, w, rowName, suffix)
      else
        label = fitToWidth(rowName, SMLSIZE, nameW) .. suffix
      end
      cursorY = cursorY + appendThemeRow(children, x, cursorY, w, btnH,
        label, statusText(i18n, record),
        function()
          ui.record = record
          ui.sectionPage = nil
          ui.section = nil
          ui.recordName, ui.recordId = rowName, rowSuffix
          ui.readFor = nil
          ui.notice = nil
          ui.pickError = nil
          -- Last, so a press stopped part way leaves the list open.
          ui.view = "model"
          log("info", "model page opened for %s", tostring(record.mcuId))
          showOtherView(ctx)
        end)
    end
  end

  if pages > 1 then
    local navW = math.min(160, math.floor((w - 20) / 2))
    cursorY = cursorY + 4
    children[#children + 1] = {
      type = "label", x = x, y = Controls.labelY(cursorY, btnH + 8), w = w - 2 * navW - 20,
      text = string.format("%d-%d / %d", first, last, #ui.rows), color = Palette.text, font = SMLSIZE
    }
    local function turn(step)
      return function()
        ui.listPage = page + step
        log("debug", "model list: page %d of %d", ui.listPage, pages)
        showOtherView(ctx)
      end
    end
    if page > 1 then
      appendButton(children, x + w - 2 * navW - 10, cursorY, navW, btnH, t(i18n, "page_back", "< Back"), turn(-1))
    end
    if page < pages then
      appendButton(children, x + w - navW, cursorY, navW, btnH, t(i18n, "page_next", "Next >"), turn(1))
    end
  end
  -- Drawn: the wakeups stop asking for this list's build.
  ui.listDrawn, ui.bar = true, nil
end

-- â”€â”€ One model â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

-- The model's half as its table holds it now: the switch and the three theme selections.
local function storedModelHalf(dashboard)
  local stored = { overrides = DashboardLib.modelOverridesOn(dashboard) }
  for i = 1, #THEME_KEYS do
    local key = THEME_KEYS[i]
    local value = dashboard[key]
    stored[key] = (type(value) == "string" and value ~= "") and value or "nil"
  end
  return stored
end

-- The page's values for the model's half, taken again from its table. A value changed on the page
-- and not saved yet is kept: the table moves under the page when a theme's settings saved for this
-- model write its switch, or a Reset saves, and neither is a reason to drop what the pilot chose.
-- `fresh` takes every value from the table, for a model the page has not read before.
local function refreshModelHalf(id, prefs, fresh, changes)
  local dashboard = Common.readSettings(prefs, "dashboard")
  local stored = storedModelHalf(dashboard)
  local held = (not fresh) and ui.held or nil
  local oldRaw = held and ui.raw or {}
  local raw = {}
  local moved = held == nil
  for i = 1, #MODEL_KEYS do
    local key = MODEL_KEYS[i]
    local pending = held ~= nil and (ui.config[key] ~= held[key] or (ui.unsaved ~= nil and ui.unsaved[key] ~= nil))
    if held ~= nil and held[key] ~= stored[key] then moved = true end
    if not pending then ui.config[key] = stored[key] end
    if not pending or ui.config[key] == stored[key] then
      raw[key] = { value = dashboard[key] }
      if key == "overrides" then raw.model_override = { value = dashboard.model_override } end
    else
      raw[key] = oldRaw[key]
      if key == "overrides" then raw.model_override = oldRaw.model_override end
    end
  end
  -- A write made by this visit can move the baseline under another pending edit.
  for _, change in ipairs(changes or {}) do
    if raw[change.key] then raw[change.key] = { value = dashboard[change.key] } end
  end
  ui.held, ui.raw = stored, raw
  -- A missing theme stays offered for the whole visit to this model, also once another theme has
  -- been saved in its place, so it can be picked back; a model read afresh starts a new list.
  if fresh or not ui.notInstalled then ui.notInstalled = {} end
  for i = 1, #THEME_KEYS do
    local key = THEME_KEYS[i]
    local value = ui.config[key]
    if value == "nil" or DashboardLib.getThemeByPath(ui.themes, value) then value = stored[key] end
    -- The missing theme chosen on the page is the one offered, since a Save writes it, else the one the file
    -- holds now; an older one, replaced by an installed theme, stays offered for the visit.
    if value ~= "nil" and not DashboardLib.getThemeByPath(ui.themes, value) then
      ui.notInstalled[key] = value
    end
  end
  ui.readFor = id
  local edited = false
  for i = 1, #MODEL_KEYS do
    if ui.config[MODEL_KEYS[i]] ~= stored[MODEL_KEYS[i]] then edited = true end
  end
  ui.dirty = edited
  if moved then
    log("debug", "model page: values read for %s (%s)", tostring(id), fresh and "first read" or "store moved")
  end
end

-- The model's half, read for the model edited now and recorded as read for it: only values read
-- for a model are saved for it.
local function readModelHalf(id, prefs)
  refreshModelHalf(id, prefs, true)
end

local function folderOf(path)
  return string.match(path, "([^/]+)/*$") or path
end

local function themeId(key)
  local path = ui.config[key]
  if path == nil or path == "" or path == "nil" then return 0 end
  local theme = DashboardLib.getThemeByPath(ui.themes, path)
  if theme then return theme.id end
  return NOT_INSTALLED_ID
end

-- The theme selects are wider than a select's default, as on the Theme page: a theme's folder
-- name and "(not installed)" have to fit, in the radio's standard font, which is larger on a larger
-- screen. A folder name too long for the select is cut with "..." before the remark.
local COMBO_SHARE = 0.45
local COMBO_PAD = 36
local lastW, lastComboW
local function comboWidth(w)
  if w ~= lastW then
    lastW, lastComboW = w, math.max(172, math.floor((tonumber(w) or 0) * COMBO_SHARE))
  end
  return lastComboW
end

-- A theme select at comboWidth, as on the Theme page: Controls.appendComboSelect draws its select
-- 172 wide, so the select is widened to the left afterwards and the label shortened by as much.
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

-- The cut keeps the remark before any of the name and never ends on half a UTF-8 character;
-- textWidth raises a stop at the instruction limit on.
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
    if textWidth(string.sub(folder, 1, n) .. ELLIPSIS .. suffix) <= room then
      if n > best then best = n end
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return string.sub(folder, 1, best) .. ELLIPSIS .. suffix
end

local function optionsFor(key, options, i18n, comboW)
  local stored = ui.notInstalled and ui.notInstalled[key] or nil
  if not stored then return options end
  local own = {}
  for i = 1, #options do own[i] = options[i] end
  own[#own + 1] = { value = NOT_INSTALLED_ID,
    label = notInstalledLabel(folderOf(stored), " (" .. t(i18n, "theme_not_installed", "not installed") .. ")",
      (comboW or 172) - COMBO_PAD) }
  return own
end

local function setTheme(key, id)
  local numeric = tonumber(id) or 0
  local nextPath
  if numeric == 0 then
    nextPath = "nil"
  elseif numeric == NOT_INSTALLED_ID then
    nextPath = ui.notInstalled and ui.notInstalled[key] or nil
    if not nextPath then return end
  else
    local theme = DashboardLib.getThemeById(ui.themes, numeric)
    if not theme then return end
    nextPath = theme.path
  end
  if ui.config[key] ~= nextPath then
    ui.config[key] = nextPath
    ui.runtime.markDirty()
  end
end

local function modelEdited()
  -- What a Save the card refused was to write stays unsaved until a Save goes through, whatever is chosen
  -- for it meanwhile: the file may have taken it, under its own name or the temporary one.
  if ui.unsaved then return true end
  local held = ui.held or {}
  for i = 1, #MODEL_KEYS do
    if ui.config[MODEL_KEYS[i]] ~= held[MODEL_KEYS[i]] then return true end
  end
  return false
end

local function copyOf(dashboard)
  local out = {}
  for k, v in pairs(dashboard) do out[k] = v end
  return out
end

-- After a save that failed: the table is as it was before it. That is the connected model's, which the
-- session keeps; the copy of another model is dropped by then and read from the card again.
local function putBack(dashboard, base)
  for k in pairs(dashboard) do
    if base[k] == nil then dashboard[k] = nil end
  end
  for k, v in pairs(base) do dashboard[k] = v end
end

-- A Save or a Reset stopped at the instruction limit between its first change of the table and the answer of
-- the write: whether the file has the change is not known, so the file is asked. The table gets what it
-- says, or what it held before where there is no file to read. It is the very table that was changed: the
-- session's for the connected model, the edit target's copy for another.
local function settleOwedWrite()
  local scalar = ui.scalarOwed
  if scalar then
    local ok, err, prefs = EditTarget.recoverChanges(scalar.id, scalar.attempt)
    if not ok then return false, err end
    prefs = prefs or EditTarget.tableFor(scalar.id)
    if not prefs then return false, "unread" end
    ui.section = nil
    if ui.readFor == scalar.id then refreshModelHalf(scalar.id, prefs, false, scalar.attempt.changes) end
    ui.scalarOwed = nil
  end
  local owed = ui.writeOwed
  if not owed then return true end
  ui.section = nil
  local stored = EditTarget.readStored()
  putBack(owed.dashboard, stored and type(stored.dashboard) == "table" and stored.dashboard or owed.base)
  -- The page takes the same for stored; what is changed on it beside that stays open.
  if ui.held and ui.readFor then refreshModelHalf(ui.readFor, owed) end
  ui.writeOwed = nil
  return true
end

-- The model's table, but only while it is still the model the page read its values for.
local function modelTable()
  return EditTarget.tableFor(ui.readFor)
end

-- Removes one override, or all of them with `key` nil -- with `whole` also the model's theme --
-- and saves. A model whose switch was only inferred from the settings in its file would lose it
-- with the last one, so the switch is written down first: removing overrides is not turning them
-- off.
local function resetOverrides(i18n, key, whole, expected, readFor)
  if readFor and readFor ~= ui.readFor then return end
  ui.section = nil
  local settled, reason = settleOwedWrite()
  if not settled then
    ui.notice = t(i18n, "save_error_message", "Save failed") .. ": " .. Common.saveFailureReason(i18n, reason, true)
    ui.runtime.markDirty()
    return
  end
  local modelPrefs = modelTable()
  if type(modelPrefs) ~= "table" then
    ui.notice = t(i18n, "model_not_readable", "This model's settings cannot be read now.")
    ui.runtime.markDirty()
    return
  end
  local modelDashboard = modelPrefs.dashboard or {}
  local changes = {}
  if key ~= nil and not whole then
    -- The raw value represented by this row belongs to its build.
    changes[1] = { section = "dashboard", key = key, op = "delete", expected = {value = expected} }
  else
    for k, value in pairs(modelDashboard) do
      if type(k) == "string" and string.sub(k, 1, 4) == "cfg_" then
        changes[#changes + 1] = { section = "dashboard", key = k, op = "delete", expected = {value = value} }
      end
    end
    if whole then
      for _, k in ipairs(THEME_KEYS) do
        changes[#changes + 1] = { section = "dashboard", key = k, op = "set", value = "nil",
          expected = {value = modelDashboard[k]} }
      end
    end
  end
  if modelDashboard.overrides == nil then
    changes[#changes + 1] = { section = "dashboard", key = "overrides", op = "set",
      value = DashboardLib.modelOverridesOn(modelDashboard), expected = {} }
  end
  local attempt = {}
  ui.scalarOwed = { id = ui.readFor, attempt = attempt }
  local ok, err, fresh = EditTarget.saveChanges(ui.readFor, changes, attempt)
  if ok then
    ui.notice = t(i18n, "reset_saved", "Saved")
    log("info", "model page: %s reset (%s)", tostring(ui.readFor), key and tostring(key) or (whole and "all" or "settings"))
    -- A theme chosen on the page stays pending, even when its stored override is cleared.
    if whole and ui.unsaved then
      for _, k in ipairs(THEME_KEYS) do
        local mark = ui.unsaved[k]
        if type(mark) == "table" then
          if not mark.chosen and ui.config[k] == mark.shown then ui.config[k] = fresh.dashboard[k] end
          ui.unsaved[k] = nil
        end
      end
      if next(ui.unsaved) == nil then ui.unsaved = nil end
    end
    refreshModelHalf(ui.readFor, fresh, false, changes)
    ui.scalarOwed = nil
  else
    ui.notice = t(i18n, "save_error_message", "Save failed") .. ": " .. Common.saveFailureReason(i18n, err, true)
    if whole then
      ui.unsaved = ui.unsaved or {}
      for _, k in ipairs(THEME_KEYS) do
        ui.unsaved[k] = ui.unsaved[k] or { shown = ui.config[k], chosen = ui.config[k] ~= (ui.held or {})[k] }
      end
    end
    if err == "model_changed" or not attempt.baseline or (attempt.baseline.modelStorePending ~= attempt
        and not (attempt.scope == "picked" and attempt.baseline.loadError)) then ui.scalarOwed = nil end
  end
  ui.runtime.markDirty()
end

local function offerResetAll(i18n)
  local readFor = ui.readFor
  if ConfirmDialog == nil then
    ConfirmDialog = loadModule("ui/confirm_dialog.lua")
  end
  local shown = false
  if ConfirmDialog and type(ConfirmDialog.show) == "function" then
    shown = ConfirmDialog.show({
      title = t(i18n, "reset_all", "Reset all"),
      message = t(i18n, "reset_all_question_full", "Remove all of this model's own dashboard settings? It then uses the standard."),
      onConfirm = function() resetOverrides(i18n, nil, true, nil, readFor) end,
      onCancel = function()
        ui.notice = t(i18n, "reset_cancelled", "Nothing was changed")
        ui.runtime.markDirty()
      end
    })
  end
  if not shown then
    ui.notice = t(i18n, "no_dialog", "This radio cannot show the confirmation.")
    ui.runtime.markDirty()
  end
end

-- Whether a user theme's settings module can edit a model that is not connected; asked of the
-- module once per visit, and only for the themes the model draws.
local function themeEditsOffline(theme)
  if theme.source ~= "user" then return true end
  ui.offlineByPath = ui.offlineByPath or {}
  local known = ui.offlineByPath[theme.path]
  if known ~= nil then return known end
  -- Only a module that loads and answers is judged here. One that cannot be asked this way -- its
  -- factory wants the page it is opened for -- gets its row, and the theme's settings page, which
  -- refuses a module without offlineEdit itself, decides there. A stop at the instruction limit is
  -- raised on: it says nothing about the module.
  local isStop = _G.rfsuite and _G.rfsuite.isCpuLimitError
  local function stopped(err)
    return (type(isStop) == "function" and isStop(err)) or string.find(tostring(err), "CPU limit", 1, true) ~= nil
  end
  local answer = true
  local ok, chunk = pcall(loadScript, theme.configurePath, "t")
  if not ok and stopped(chunk) then error(chunk, 0) end
  if ok and type(chunk) == "function" then
    local suite = loadModule("widgets/dashboard/theme_api.lua").of(theme.configurePath)
    local ran, loaded = pcall(chunk, suite)
    if not ran and stopped(loaded) then error(loaded, 0) end
    if ran and type(loaded) == "function" then
      -- A theme split into pages may answer differently for each: its settings page asks for the one opened.
      local made, module = true, nil
      if type(theme.pages) ~= "table" or #theme.pages == 0 then
        local asked = { theme = theme, preferences = getPreferences(nil), dashboardLib = DashboardLib }
        loadModule("app/pages/settings/dashboard/theme_options.lua").new(DashboardLib, theme)(asked)
        made, module = pcall(loaded, asked)
      end
      if not made and stopped(module) then error(module, 0) end
      loaded = made and module or nil
    end
    if ran and type(loaded) == "table" then answer = loaded.offlineEdit == true end
  end
  log("debug", "model page: %s edits a model not connected: %s", tostring(theme.path), tostring(answer))
  ui.offlineByPath[theme.path] = answer
  return answer
end

-- The bar across the top that names the model the page edits.
local function appendBanner(children, x, y, w, text)
  children[#children + 1] = { type = "rectangle", x = x, y = y, w = w, h = BANNER_H, color = Palette.accent, filled = true }
  children[#children + 1] = {
    type = "label", x = x + 8, y = y + 3, w = w - 16,
    text = fitToWidth(text, SMLSIZE, w - 16), color = Palette.accentText, font = SMLSIZE
  }
  return BANNER_H + 6
end

local function buildModel(ctx, children, x, y, w, h, i18n, btnH)
  local record = ui.record
  local cursorY = y
  local live = connectedId()
  local isLive = live ~= nil and live == record.mcuId
  local bannerText = t(i18n, "banner", "Per-model settings") .. ": "
  local connectedText = " " .. t(i18n, "connected", "(connected)")
  -- The name the list gave it. A name too long for the bar is cut, so that its id stays in view.
  local ownName, ownId = ui.recordName, ui.recordId
  if not ownName or not ownId then ownName, ownId = labelParts(i18n, record, ui.dupes) end
  local name = fitToWidth(ownName, SMLSIZE,
    w - 16 - textWidth(bannerText .. ownId .. connectedText, SMLSIZE)) .. ownId

  if EditTarget.picked() ~= record.mcuId then
    local ok, err = EditTarget.set(record.mcuId, record.path)
    if not ok then
      ui.pickError = err
      log("warn", "model page: %s not picked (%s)", tostring(record.mcuId), tostring(err))
    end
  end
  -- So the theme's settings page names the model the same way. On every build: one may have stopped here.
  local target = getSession() and getSession().dashboardEditTarget or nil
  if type(target) == "table" and target.mcuId == record.mcuId then target.label = name end
  settleOwedWrite()
  local id, prefs, connected = EditTarget.current()
  if ui.builtLive ~= live then ui.section = nil end
  ui.builtLive = live

  bannerText = bannerText .. name
  if isLive then bannerText = bannerText .. connectedText end
  cursorY = cursorY + appendBanner(children, x, cursorY, w, bannerText)

  if id ~= record.mcuId or type(prefs) ~= "table" then
    ui.section = nil
    if ui.notice then cursorY = cursorY + appendNote(children, x, cursorY, w, ui.notice) end
    appendNote(children, x, cursorY, w, t(i18n, "unreadable_model", "This model's settings cannot be read."))
    return
  end
  if ui.readFor ~= id then
    readModelHalf(id, prefs)
  else
    -- Back from a theme's settings saved for this model, which may have written its switch.
    refreshModelHalf(id, prefs)
  end

  local radio = radioDashboard(ctx)
  if not DashboardLib.overridesAllowed(radio) then
    cursorY = cursorY + appendNote(children, x, cursorY, w,
      t(i18n, "radio_off", "Switched off on the radio: every model uses the standard values."))
  end

  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    t(i18n, "own_settings", "Own settings for this model"),
    ui.runtime.getBoolGetter("overrides"),
    ui.runtime.getBoolSetter("overrides"),
    nil,
    { helpText = t(i18n, "help_own_settings",
      "Turns this model's own theme and theme settings on; off keeps them stored and shows the standard.") })

  if ui.config.overrides == true then
    local modelOptions = DashboardLib.buildModelThemeOptions(ui.themes, t(i18n, "model_disabled", "Disabled"))
    cursorY = cursorY + appendThemeSelect(children, x, cursorY, w,
      t(i18n, "theme", "Theme"),
      optionsFor("model_theme_preflight", modelOptions, i18n, comboWidth(w)),
      themeId("model_theme_preflight"),
      function(v) setTheme("model_theme_preflight", v) end,
      { helpText = t(i18n, "help_model_theme", "This model's theme for the whole flight; Disabled keeps the standard theme.") })
    if radio.theme_per_phase == true then
      local overrideOptions = DashboardLib.buildModelThemeOptions(ui.themes, t(i18n, "theme_use_context", "Use theme above"))
      cursorY = cursorY + appendThemeSelect(children, x, cursorY, w,
        t(i18n, "theme_inflight_override", "Inflight Override"),
        optionsFor("model_theme_inflight", overrideOptions, i18n, comboWidth(w)),
        themeId("model_theme_inflight"),
        function(v) setTheme("model_theme_inflight", v) end,
        { helpText = t(i18n, "help_inflight_override", "Another theme while flying; Use theme above: this model's theme if it has one, else the radio's.") })
      cursorY = cursorY + appendThemeSelect(children, x, cursorY, w,
        t(i18n, "theme_postflight_override", "Postflight Override"),
        optionsFor("model_theme_postflight", overrideOptions, i18n, comboWidth(w)),
        themeId("model_theme_postflight"),
        function(v) setTheme("model_theme_postflight", v) end,
        { helpText = t(i18n, "help_postflight_override", "Another theme after the flight; Use theme above: this model's theme if it has one, else the radio's.") })
    end
    if DashboardLib.newerThemeChosen(ui.themes, ui.config, radio.theme_per_phase == true and THEME_KEYS or { "model_theme_preflight" }) then
      cursorY = cursorY + appendNote(children, x, cursorY, w, "@i18n(widgets.dashboard.theme_newer)@")
    end
  end
  cursorY = cursorY + 6

  -- The theme rows: the builder's model-scope entries for the themes this model draws.
  local menu = ctx.menu
  local menuId = menu and menu.getCurrentMenuId and menu.getCurrentMenuId() or nil
  local def = menu and type(menu.menus) == "table" and menuId and menu.menus[menuId] or nil
  local entries = type(def) == "table" and def.pages or nil
  if type(entries) == "table" and #entries > 0 then
    Controls.appendSectionHeader(children, x, cursorY, w,
      t(i18n, "section_edit", "Edit for this model"), true, function() end)
    cursorY = cursorY + Controls.SECTION_H
    -- A theme chosen and not installed is drawn as Default, so its phases are Default's row.
    local drawn, byPath = {}, {}
    local inUse = DashboardLib.themesInUse(radio, prefs.dashboard)
    for i = 1, #inUse do
      local path = inUse[i].path
      if not DashboardLib.getThemeByPath(ui.themes, path) then path = "system/default" end
      local row = byPath[path]
      if not row then
        row = { path = path, phases = {} }
        byPath[path] = row
        drawn[#drawn + 1] = row
      end
      for k = 1, #inUse[i].phases do row.phases[#row.phases + 1] = inUse[i].phases[k] end
    end
    local rows = 0
    for i = 1, #drawn do
      local entry = nil
      for j = 1, #entries do
        if entries[j].themePath == drawn[i].path then entry = entries[j] end
      end
      if entry then
        local theme = DashboardLib.getThemeByPath(ui.themes, drawn[i].path)
        local label = describePhases(i18n, drawn[i].phases)
        if theme and not connected and not themeEditsOffline(theme) then
          cursorY = cursorY + appendNote(children, x, cursorY, w,
            label .. ": " .. tostring(entry.title) .. " - " .. t(i18n, "needs_connection", "Only with this model connected"))
        else
          local entryId = entry.id
          cursorY = cursorY + appendThemeRow(children, x, cursorY, w, btnH, label, tostring(entry.title),
            function()
              if menu.openEntry(entryId) and type(ctx.requestRebuild) == "function" then
                ctx.requestRebuild()
              end
            end)
        end
        rows = rows + 1
      end
    end
    if rows == 0 then
      cursorY = cursorY + appendNote(children, x, cursorY, w,
        t(i18n, "no_theme_settings", "The themes this model uses have no settings."))
    end
    cursorY = cursorY + 6
  end

  if not ui.section or ui.section.prefs ~= prefs or ui.section.dashboard ~= prefs.dashboard then
    ui.section = { prefs = prefs, dashboard = prefs.dashboard }
  end
  local section = ui.section
  section.drawnPage = nil
  ui.sectionPage = ui.sectionPage or 1
  Controls.appendSectionHeader(children, x, cursorY, w,
    t(i18n, "section_different", "Different from standard"), true, function() end)
  cursorY = cursorY + Controls.SECTION_H
  -- Armed or built directly without a host callback, the section cannot request its final layout.
  if ctx.armed == true or ctx.requestRebuild == nil then
    while not stepSection(ctx, section) do end
  end
  if section.readyPage ~= ui.sectionPage then
    cursorY = cursorY + appendNote(children, x, cursorY, w, t(i18n, "loading_title", "Loading"))
    if ui.notice then appendNote(children, x, cursorY, w, ui.notice) end
    return
  end
  local list, count = sectionRows(ctx, section)
  local pages = math.max(1, math.ceil(count / SECTION_ROWS))
  local page = ui.sectionPage
  local first = (page - 1) * SECTION_ROWS + 1
  local last = math.min(count, page * SECTION_ROWS)
  local hasTheme = false
  for i = 1, #THEME_KEYS do
    local key = THEME_KEYS[i]
    if ui.held[key] ~= "nil" or type(ui.unsaved and ui.unsaved[key]) == "table" then hasTheme = true end
  end
  if count == 0 and not hasTheme then
    cursorY = cursorY + appendNote(children, x, cursorY, w,
      t(i18n, "no_overrides", "This model uses the standard values."))
  else
    local labelW = w - RESET_BTN_W - 10
    local resetText = t(i18n, "reset", "Reset")
    for i = 1, #list do
      local entry = list[i]
      local rowH = appendNote(children, x, cursorY, labelW, describeOverride(i18n, entry))
      if rowH < btnH + 4 then rowH = btnH + 4 end
      local key = entry.key
      local value, readFor = entry.value, ui.readFor
      appendButton(children, x + w - RESET_BTN_W, cursorY, RESET_BTN_W, btnH, resetText,
        function() resetOverrides(i18n, key, false, value, readFor) end)
      cursorY = cursorY + rowH
    end
    if pages > 1 then
      local navW = math.min(160, math.floor((w - 20) / 2))
      cursorY = cursorY + 4
      children[#children + 1] = {
        type = "label", x = x, y = Controls.labelY(cursorY, btnH + 8), w = w - 2 * navW - 20,
        text = string.format("%d-%d / %d", first, last, count), color = Palette.text, font = SMLSIZE
      }
      local function turn(step)
        return function()
          ui.sectionPage = page + step
          section.drawnPage = nil
          log("debug", "model page: override page %d of %d", ui.sectionPage, pages)
          if ctx.armed == true and type(ctx.requestRebuild) == "function" then ctx.requestRebuild() end
        end
      end
      if page > 1 then
        appendButton(children, x + w - 2 * navW - 10, cursorY, navW, btnH, t(i18n, "page_back", "< Back"), turn(-1))
      end
      if page < pages then
        appendButton(children, x + w - navW, cursorY, navW, btnH, t(i18n, "page_next", "Next >"), turn(1))
      end
      cursorY = cursorY + btnH + 8
    end
    local allW = math.min(240, w)
    appendButton(children, x + math.floor((w - allW) / 2), cursorY + 4, allW, btnH,
      t(i18n, "reset_all", "Reset all"),
      function() offerResetAll(i18n) end)
    cursorY = cursorY + btnH + 10
  end

  if ui.notice then
    cursorY = cursorY + appendNote(children, x, cursorY, w, ui.notice)
  end
  section.drawnPage = page
end

-- â”€â”€ Hooks â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

function M.getHeaderActions()
  -- The list has nothing to save; a model's switch and theme are saved with the header's Save,
  -- its resets at once.
  return { save = ui.view == "model", reload = false, help = true }
end

-- A build asked for once per reason: the host makes a stopped build again itself, and a view over the
-- page (the help sheet, a notice) would be drawn again on every pass if the page went on asking. A
-- build of the page clears it. Noted after the request, so a pass stopped before it asks again.
local function askOnce(reason)
  if ui.askedFor == reason then return end
  local rebuild = ui.runtime and ui.runtime.requestRebuild
  if type(rebuild) == "function" then
    rebuild()
    ui.askedFor = reason
  end
end

function M.wakeup(ctx)
  -- The installed themes first, a few per pass (theme_load.lua).
  if ThemeLoad and ThemeLoad.step(ui, ui.runtime and ui.runtime.requestRebuild) then return end
  if ui.writeOwed or ui.scalarOwed then askOnce("owed") end
  if ui.view ~= "list" then
    -- A model page drawn before its model's board identified, or before another one dropped: drawn
    -- again, so its bar and its rows follow the connection.
    if ui.view == "model" and ui.record and connectedId() ~= ui.builtLive then
      ui.section = nil
      askOnce("model|" .. tostring(connectedId()))
    elseif ui.sectionBuilt then
      -- The host also wakes a page on the pass that builds it. Leave the section's work
      -- to subsequent passes so a cold read or layout never shares its instruction budget.
      ui.sectionBuilt = nil
    elseif not ui.writeOwed and ui.section then
      local section = ui.section
      -- A replacement of the session's store or the edit target's copy needs a fresh build
      -- before any more work on the old keys. Checking the references does not read the card.
      local session = getSession()
      local target = session and session.dashboardEditTarget
      local prefs = session and ui.builtLive == ui.readFor and session.modelPreferences or (target and target.prefs)
      if prefs ~= section.prefs or section.dashboard ~= section.prefs.dashboard then
        ui.section = nil
        askOnce("store")
      elseif stepSection(ctx, section) and section.drawnPage ~= ui.sectionPage then
        askOnce("section")
      end
    end
    return
  end
  if ui.job and ui.job.done and not ui.rows and not ui.sort then startSort(ctx and ctx.i18n) end
  if ui.job and ui.job.done and ui.sort then
    -- A few stores into the order per pass; the list is drawn once all are in.
    if stepSort() then askOnce("list") end
  elseif ui.job and ui.job.done and ui.rows and ui.listDrawn == false then
    -- In order and not drawn yet, the pass that ordered it stopped before it asked.
    askOnce("list")
  elseif ui.job and not ui.job.done then
    -- One store per pass; the bar reads the progress itself, and the list is built once all are read.
    if ui.job.step() then askOnce("read") end
  elseif ui.rows and (ui.rowsLive ~= connectedId() or ui.rowsLiveName ~= liveCraftName()) then
    -- Another model connected or the link dropped: built again, connected model first.
    askOnce("live|" .. tostring(connectedId()) .. "|" .. tostring(liveCraftName()))
  end
end

-- Asked by the host before a Save: would it write the connected model's own file?
function M.savesModelFile()
  if ui.view ~= "model" or not EditTarget or not modelEdited() then return false end
  local _, _, connected = EditTarget.current()
  return connected == true
end

function M.onSave(ctx)
  ui.section = nil
  ensureDeps()
  local i18n = ctx and ctx.i18n
  -- Without the theme list there is no model page drawn yet, so nothing to save.
  if ui.view ~= "model" or not ui.themes then return true end
  local settled, reason = settleOwedWrite()
  if not settled then
    return false, reason, "model"
  end
  local modelPrefs = modelTable()
  local ok, err, appliedChanges = false, "missing_mcu_id", nil
  if type(modelPrefs) == "table" then
    local d = modelPrefs.dashboard or {}
    local held, unsaved, wrote = ui.held or {}, ui.unsaved or {}, {}
    local changes = {}
    local raw = ui.raw or {}
    local function change(key, value)
      changes[#changes + 1] = { section = "dashboard", key = key, op = "set", value = value,
        expected = raw[key] }
    end
    if unsaved.overrides or ui.config.overrides ~= held.overrides then
      wrote.overrides = true
      change("overrides", ui.config.overrides == true)
      -- The legacy switch mirrors the explicit override setting.
      change("model_override", ui.config.overrides == true)
    end
    for _, key in ipairs(THEME_KEYS) do
      if unsaved[key] or ui.config[key] ~= held[key] then
        wrote[key] = unsaved[key] or true
        change(key, ui.config[key])
      end
    end
    local _, _, connected = EditTarget.current()
    if connected then
      local read = true
      for _, edit in ipairs(changes) do if not edit.expected then read = false; break end end
      if read then
        local attempt, fresh = {}, nil
        ui.scalarOwed = { id = ui.readFor, attempt = attempt }
        ok, err, fresh = EditTarget.saveChanges(ui.readFor, changes, attempt)
        if ok then
          modelPrefs, appliedChanges = fresh, changes
        elseif err == "model_changed" or not attempt.baseline or (attempt.baseline.modelStorePending ~= attempt
            and not (attempt.scope == "picked" and attempt.baseline.loadError)) then ui.scalarOwed = nil end
      else
        err = "unread"
      end
    else
      modelPrefs.dashboard = d
      local base = copyOf(d)
      ui.writeOwed = { dashboard = d, base = base }
      for _, edit in ipairs(changes) do d[edit.key] = edit.value end
      ok, err = EditTarget.save(ui.readFor)
      if not ok then putBack(d, base) end
      ui.writeOwed = nil
    end
    if not ok then
      ui.unsaved = next(wrote) and wrote or ui.unsaved
      log("warn", "model page: %s not saved (%s), its values stay unsaved", tostring(ui.readFor), tostring(err))
    end
  end
  -- Still the model picked here, and its file could not be read: that is the card's, not the link's.
  local unreadable = type(modelPrefs) ~= "table" and ui.readFor ~= nil and EditTarget.picked() == ui.readFor
  if ok then
    ui.unsaved = nil
    -- What was saved is the baseline now; a missing theme replaced by this save stays offered.
    refreshModelHalf(ui.readFor, modelPrefs, false, appliedChanges)
    ui.scalarOwed = nil
    -- A line left by a Reset that failed is answered by this save.
    ui.notice = nil
    log("info", "model page: %s saved", tostring(ui.readFor))
  end
  if not ok then
    if unreadable then return false, t(i18n, "model_not_readable", "This model's settings cannot be read now.") end
    return false, err or "unavailable", "model"
  end
  -- The Save of the host's leave question (onBack): on to the list once it is stored, and not before.
  if ctx and type(ctx.onSaved) == "function" then ctx.onSaved() end
  return true, "saved"
end

-- Back from a model's page goes to the list; from the list it leaves the page.
function M.onBack(ctx)
  if ui.view ~= "model" then return false end
  local function toList()
    settleOwedWrite()
    ui.view = "list"
    ui.sectionPage = nil
    ui.section, ui.captions = nil, nil
    ui.record, ui.recordName, ui.recordId, ui.readFor, ui.notice, ui.held = nil, nil, nil, nil, nil, nil
    -- The next model has no values here until its own are read.
    ui.config, ui.raw, ui.writeOwed, ui.scalarOwed, ui.unsaved = {}, nil, nil, nil, nil
    ui.job, ui.rows, ui.rowsLive, ui.jobLive, ui.sort, ui.dupes = nil, nil, nil, nil, nil, nil
    ui.dirty = false
    if EditTarget then EditTarget.clear() end
    showOtherView(ctx)
  end
  if modelEdited() then
    if ConfirmDialog == nil then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
    local i18n = ctx and ctx.i18n
    if ConfirmDialog and type(ConfirmDialog.show) == "function" and ConfirmDialog.show({
      title = t(i18n, "leave_title", "Unsaved changes"),
      message = t(i18n, "leave_question", "Leave this model without saving its changes?"),
      onConfirm = toList,
      onCancel = function() end,
    }) then
      return true
    end
    -- The changes go only on the pilot's answer. Where this radio has no dialog for the question the host
    -- asks it in a view of its own, also for a model whose store cannot be read just now and whose page
    -- therefore shows nothing that could be taken back.
    if ui.askHost and ui.askHost({ message = t(i18n, "leave_question", "Leave this model without saving its changes?"),
      saved = toList, discard = toList }) then
      return true
    end
    -- Neither can ask -- armed, or a save under way: the page stays and says why.
    ui.notice = t(i18n, "no_dialog", "This radio cannot show the confirmation.")
    log("warn", "model page: leave question not shown, %s kept open", tostring(ui.readFor))
    if ui.runtime then ui.runtime.markDirty() end
    if ctx and type(ctx.requestRebuild) == "function" then ctx.requestRebuild() end
    return true
  end
  toList()
  return true
end

function M.getViewState(requestRebuild, i18n, _, _, armed)
  ensureDeps()
  ui.runtime.setRequestRebuild(requestRebuild)
  if ui.view ~= "model" or not ui.record then
    ui.view = "list"
    -- The list edits no model: a model picked before is not edited any more.
    EditTarget.clear()
  end
  if not ThemeLoad.ready(ui, DashboardLib, armed) or ui.view == "list" and not listReady(i18n, armed) then return reading(i18n) end
end

function M.build(ctx)
  ui.askedFor = nil
  ui.noteLineHeight = nil
  ui.askHost = ctx.askUnsavedChanges
  ui.rebuildAtTop = ctx.requestRebuildAtTop
  local children = ctx.children
  local x, y, w = ctx.x, ctx.y, ctx.w
  local h = ctx.h or 300
  local i18n = ctx.i18n
  local btnH = (lvgl and lvgl.UI_ELEMENT_HEIGHT) or Controls.CTRL_H or 32

  if ui.view == "model" then
    ui.sectionBuilt = true
    buildModel(ctx, children, x, y, w, h, i18n, btnH)
    ui.bar = nil
  else
    buildList(ctx, children, x, y, w, h, i18n, btnH)
  end
end

function M.hasUnsavedChanges()
  return ui.view == "model" and modelEdited()
end

function M.onClose(ctx)
  ui.section, ui.sectionBuilt = nil, nil
  -- The module is kept by the page registry after this, so everything a visit built is dropped
  -- here and made again by the next build. The registry closes this page also when a theme row
  -- opens that theme's settings for the picked model: then the model's page and its pick stay, so
  -- Back returns to it. Left any other way -- Back to the grid, the tool closed, a lost link
  -- unwinding the menu -- the next visit starts at the list, with nothing picked.
  local nextId = ctx and ctx.menu and type(ctx.menu.getCurrentMenuId) == "function" and ctx.menu.getCurrentMenuId() or nil
  local intoTheme = type(nextId) == "string" and string.find(nextId, "^settings_dashboard_model_") ~= nil
  if EditTarget then settleOwedWrite() end
  if not intoTheme then
    if ui.view == "model" then log("debug", "model page left for %s: the next visit starts at the list", tostring(nextId)) end
    ui.view = "list"
    ui.sectionPage = nil
    ui.record, ui.recordName, ui.recordId, ui.readFor, ui.held, ui.notInstalled, ui.builtLive = nil, nil, nil, nil, nil, nil, nil
    ui.rowsLiveName = nil
    ui.listPage = nil
    ui.config, ui.raw, ui.writeOwed, ui.scalarOwed, ui.unsaved = {}, nil, nil, nil, nil
    if EditTarget then EditTarget.clear() end
  end
  if Common then
    Common.resetPageState(ui)
  end
  ui.themes, ui.themeScan, ui.bar, ui.themesByPath, ui.themesIndexed = nil, nil, nil, nil, nil
  ui.notice = nil
  ui.captions = nil
  ui.job, ui.rows, ui.rowsLive, ui.jobLive, ui.sort, ui.dupes = nil, nil, nil, nil, nil, nil
  ui.offlineByPath, ui.askHost, ui.rebuildAtTop = nil, nil, nil
  Fields, FieldsForm, Keys = nil, nil, nil
  Common = nil
  Controls = nil
  DashboardLib = nil
  ThemeLoad = nil
  ConfirmDialog = nil
  t = nil
end

return M
