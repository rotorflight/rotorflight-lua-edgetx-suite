-- Settings > Dashboard > Quick Settings: which entries the dashboard widget's quick menu shows, and
-- in which order.
--
-- Two rows per place in the menu, from the top: the area an entry comes from, or a dash for nothing,
-- and then the entry. The areas are the menu's own actions and the main areas of the suite's menu;
-- an empty place has no second row. Neither the entries nor their order nor the stored form is
-- written down here: the actions are in widgets/dashboard/quick_menu_order.lua and the pages of the
-- suite in widgets/dashboard/menu_targets.lua, which the widget draws the menu from, so the page
-- cannot offer an entry the menu does not have or forget one it has.
--
-- The choice belongs to the radio and is saved in its preferences like every other Settings
-- page; no flight controller has to be connected. The widget picks it up with its reload of the
-- preferences file. An entry the pilot has chosen still hides where it does not apply -- the
-- battery prompt without a pack, the tool while armed -- because the menu asks each entry's own
-- condition on top of this list.

local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local Controls = nil
local Common = nil
local Order = nil
local Targets = nil
-- The pages by id, and the ids of each area, laid out once when the page opens.
local targetById = nil
local idsByArea = nil

-- The value of a place left empty.
local NONE = ""

-- The area of the menu's own actions; every other area is an id of menu_targets.lua.
local ACTIONS = "actions"

-- ─── State ────────────────────────────────────────────────────────────────────

-- `config[i]` is the id at place i, or NONE, and `area[i]` the area it is chosen from.
local ui = {
  loaded = false,
  dirty  = false,
  config = {},
  area   = {},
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
  if not Order then
    Order = loadModule("widgets/dashboard/quick_menu_order.lua")
  end
  if not Targets then
    Targets = loadModule("widgets/dashboard/menu_targets.lua")
    targetById, idsByArea = {}, { [ACTIONS] = {} }
    for i = 1, #Targets.pages do
      local page = Targets.pages[i]
      targetById[page.id] = page
      local ids = idsByArea[page.area]
      if ids == nil then
        ids = {}
        idsByArea[page.area] = ids
      end
      ids[#ids + 1] = page.id
    end
    -- FLIGHT LOG is one of the menu's own and a page of the suite: it stands with the pages, in the
    -- area its page is in.
    for i = 1, #Order.OFFERED do
      local id = Order.OFFERED[i]
      if targetById[id] == nil then idsByArea[ACTIONS][#idsByArea[ACTIONS] + 1] = id end
    end
  end
  if not ui.runtime then
    ui.runtime = Common.createFormRuntime(ui)
  end
  if not t then
    t = Common.pageT("settings_dashboard_quick_menu")
  end
end

local function isTarget(id) return targetById[id] ~= nil end

local function areaOf(id)
  if id == nil or id == NONE then return NONE end
  local target = targetById[id]
  return target ~= nil and target.area or ACTIONS
end

-- The places as the stored value has them: the menu's entries in its order, then empty places.
-- Read through the same function the widget reads it with, so the page shows what the menu draws.
local function copyFromPrefs(prefs)
  local dashboard = (type(prefs) == "table" and type(prefs.dashboard) == "table") and prefs.dashboard or {}
  local ids = Order.ids(dashboard[Order.KEY], isTarget)
  for i = 1, Order.PLACES do
    ui.config[i] = ids[i] or NONE
    ui.area[i] = areaOf(ids[i])
  end
end

local function ensureLoaded(prefs)
  if ui.loaded then return end
  copyFromPrefs(prefs)
  ui.loaded = true
end

-- A title is a translation marker until the package step has resolved it; the translator
-- resolves one that is still there.
local function resolveTitle(i18n, text)
  if i18n and type(i18n.resolve) == "function" then return i18n.resolve(text) end
  return text
end

-- What the first row of every place offers: nothing, the menu's own actions, then the areas.
local function areaOptions(i18n)
  local options = {
    { value = NONE, label = t(i18n, "none", "-") },
    { value = ACTIONS, label = t(i18n, "area_actions", "Quick actions") },
  }
  for i = 1, #Targets.areas do
    options[#options + 1] = { value = Targets.areas[i].id, label = resolveTitle(i18n, Targets.areas[i].title) }
  end
  return options
end

-- What the second row offers: the area's entries, an action by the title the menu draws it with and a
-- page by its own name.
local function entryOptions(i18n, area)
  local options = {}
  local ids = idsByArea[area] or {}
  for i = 1, #ids do
    local target = targetById[ids[i]]
    options[i] = { value = ids[i], label = resolveTitle(i18n, target ~= nil and target.title or Order.TITLES[ids[i]]) }
  end
  return options
end

-- A place given another area holds an entry of that area at once, the first one no other place has, so
-- that no place is ever half chosen.
local function setArea(place, area)
  if area == ui.area[place] then return end
  ui.area[place] = area
  local pick = NONE
  if area ~= NONE then
    local used = {}
    for i = 1, Order.PLACES do
      if i ~= place then used[ui.config[i]] = true end
    end
    local ids = idsByArea[area] or {}
    pick = ids[1] or NONE
    for i = 1, #ids do
      if not used[ids[i]] then
        pick = ids[i]
        break
      end
    end
  end
  ui.config[place] = pick
  ui.runtime.markDirty()
end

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

-- The places in order, empty ones skipped; Order.encode keeps an entry chosen twice at its first
-- place only, stores nothing for the default list and the empty string for an emptied menu.
function M.onSave(ctx)
  ensureDeps()
  if not ctx.preferences.dashboard then ctx.preferences.dashboard = {} end

  local ids = {}
  for i = 1, Order.PLACES do
    local id = ui.config[i]
    if id ~= nil and id ~= NONE then ids[#ids + 1] = id end
  end
  ctx.preferences.dashboard[Order.KEY] = Order.encode(ids, isTarget)

  local ok, err = ctx.savePreferences()
  if ok then
    ui.dirty = false
    -- What was stored, read back: an entry chosen twice now shows at its first place only.
    copyFromPrefs(ctx.preferences)
    if ctx and type(ctx.reportSave) == "function" then
      ctx.reportSave({ ok = true, title = t(ctx.i18n, "saved_title", "Saved"),
        message = t(ctx.i18n, "saved_message", "Quick Settings saved") })
    end
  else
    if ctx and type(ctx.reportSave) == "function" then
      local failed = t(ctx.i18n, "save_error_message", "Save failed")
      ctx.reportSave({ title = t(ctx.i18n, "save_error_title", "Error"),
        message = failed .. ": " .. Common.saveFailureReason(ctx.i18n, err) })
    end
  end
end

function M.build(ctx)
  ensureDeps()
  ensureLoaded(ctx.preferences)

  local children = ctx.children
  local x, w = ctx.x, ctx.w
  local i18n = ctx.i18n
  local cursorY = ctx.y

  ui.runtime.setRequestRebuild(ctx.requestRebuild)

  local areas = areaOptions(i18n)
  -- Places that share an area share its list: the choice control reads it and keeps nothing of it.
  local entries = {}
  local areaFmt = t(i18n, "place_area", "Position %d: area")
  local entryLabel = t(i18n, "place_entry", "Entry")
  local areaHelp = t(i18n, "help_area", "Where the entry in this place comes from; the dash leaves the place empty.")
  local entryHelp = t(i18n, "help_entry", "What this place opens or does; an entry chosen twice counts at its first place.")
  -- An entry's name is longer than the control's own width holds in the font of a large screen.
  local comboW = math.max(172, math.floor(w * 0.45))
  for i = 1, Order.PLACES do
    local area = ui.area[i]
    cursorY = cursorY + Controls.appendComboSelect(
      children, x, cursorY, w,
      string.format(areaFmt, i),
      areas,
      area,
      function(value) setArea(i, value) end,
      { helpText = areaHelp, comboW = comboW }
    )
    if area ~= NONE then
      if entries[area] == nil then entries[area] = entryOptions(i18n, area) end
      cursorY = cursorY + Controls.appendComboSelect(
        children, x, cursorY, w,
        entryLabel,
        entries[area],
        ui.config[i],
        ui.runtime.getValueSetter(i),
        { helpText = entryHelp, comboW = comboW }
      )
    end
  end
end

function M.onClose()
  Common.resetPageState(ui)
  Controls = nil
  Common = nil
  Order = nil
  Targets = nil
  targetById, idsByArea = nil, nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
