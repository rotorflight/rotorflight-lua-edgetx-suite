-- The suite's menu as lists for the rolling menu (menu_roll.lua). app/manifest.lua stays the only
-- source of what is in it; menu_list.lua is made from it (bin/dashboard/make_menu_list.lua). This file
-- reads that list for a visit to the quick menu and says, per entry, what the menu needs to know beyond
-- its title:
--
--   what it is   `level` (a menu of entries), `page`, or `tiles` (a menu that opens in the tool with
--                its tiles: its entries depend on what only the tool reads, or are made at runtime)
--   whether it is there at all, here: a feature switched off, an entry above the pilot's user level, or
--                firmware too old while connected, is simply absent
--   whether it works now: no flight controller and armed are passing states, so such a row stays and
--                says why
--
-- The list is read outside the module cache and held on the visit's session, so it goes when the quick
-- menu closes or the tool opens.

local M = {}

local requireModule = (_G.rfsuite and _G.rfsuite.require) or function(path)
  local fullPath = string.sub(path, 1, 1) == "/" and path or (_G.rfsuite.paths.core .. "/" .. path)
  local chunk = loadScript(fullPath, "t")
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then return mod end
  end
  return nil
end

local Log = requireModule("lib/log.lua")
local Preferences = requireModule("lib/preferences.lua")

local TAG = "rfsuite.widget.roll"

local function trace(msg)
  if Log and type(Log.wanted) == "function" and Log.wanted("trace") then
    Log.emit(TAG, msg, "trace")
  end
end

-- What the manifest's preference conditions read. Not views.lua's conditions: one of the same name
-- means something else there, it also asks for the overlay's own switch and for the model disarmed.
local PREFERENCES = {
  developerTools = "developer_tools",
  previewSetupWizard = "preview_setup_wizard",
  previewInflightTuning = "preview_inflight_tuning",
}

local function preference(widget, name)
  local key = PREFERENCES[name]
  local general = widget.preferences and widget.preferences.general or nil
  return key ~= nil and type(general) == "table" and general[key] == true
end

local function parseVersion(value)
  if type(value) == "table" then
    local major, minor = tonumber(value[1]), tonumber(value[2])
    if major == nil or minor == nil then return nil end
    return major, minor, tonumber(value[3]) or 0
  end
  if type(value) ~= "string" then return nil end
  local major, minor, patch = string.match(value, "^(%d+)%.(%d+)%.(%d+)$")
  if major ~= nil then return tonumber(major), tonumber(minor), tonumber(patch) end
  major, minor = string.match(value, "^(%d+)%.(%d+)$")
  if major ~= nil then return tonumber(major), 0, tonumber(minor) end
  return nil
end

--- Whether the flight controller's API version reaches `required`: true or false, or nil while the
--- version is not known.
local function reaches(required)
  local session = _G.rfsuite and _G.rfsuite.session or nil
  local major, minor, patch = parseVersion(session and session.apiVersion or nil)
  if major == nil then return nil end
  local have = { major, minor, patch }
  for i = 1, 3 do
    local a, b = have[i], tonumber(required[i]) or 0
    if a > b then return true end
    if a < b then return false end
  end
  return true
end

--- Whether a flight controller has answered: the MSP runtime's word, not the dashboard's readiness,
--- which also waits for the telemetry and has a timeout of its own.
function M.connected()
  local session = _G.rfsuite and _G.rfsuite.session or nil
  return type(session) == "table" and session.fblConnected == true
end

--- Whether a row's version gate is passed now: true for a row without one; false while the version is too
--- old or not known, connected or not, so a row the board may not offer is never pressed on a guess.
function M.versionPassed(row)
  if row.minApiVersion == nil then return true end
  return reaches(row.minApiVersion) == true
end

-- The pilot's level by its number, as the tool's menu reads it (ui/home.lua).
local function userLevel(widget)
  if type(Preferences) ~= "table" or type(Preferences.userLevel) ~= "function" then return 3 end
  return Preferences.userLevel(widget.preferences)
end

-- Whether an entry is there at all, as far as the widget can tell now. The pilot's level is not asked here: it
-- hides rows of the suite's menu (rowsOf), and not a page the pilot has put in the quick menu (M.target).
local function exists(widget, entry)
  local visibleWhen = entry.visibleWhen
  if visibleWhen ~= nil and not preference(widget, visibleWhen) then return false end
  -- An entry that disappears where its own condition does not hold.
  if entry.hideWhenDisabled == true and type(entry.enabledWhen) == "string"
    and PREFERENCES[entry.enabledWhen] ~= nil and not preference(widget, entry.enabledWhen) then
    return false
  end
  if entry.minApiVersion ~= nil and M.connected() and reaches(entry.minApiVersion) == false then return false end
  return true
end

local function loadGenerated(name)
  local path = _G.rfsuite.paths.core .. "/widgets/dashboard/" .. name
  local chunk = loadScript(path, (_G.rfsuite and _G.rfsuite.loadMode) or "t")
  if chunk == nil then
    if Log and type(Log.emit) == "function" then Log.emit(TAG, name .. " did not load", "warn") end
    return nil
  end
  local ok, list = pcall(chunk)
  if not ok or type(list) ~= "table" then
    if Log and type(Log.emit) == "function" then Log.emit(TAG, name .. " did not run", "warn") end
    return nil
  end
  return list
end

--- The tree for this visit, read on the first call.
function M.of(widget, session)
  local tree = session.tree
  if tree ~= nil then return tree end
  tree = { list = loadGenerated("menu_list.lua"), lists = {} }
  session.tree = tree
  trace("tree loaded " .. tostring(tree.list ~= nil))
  return tree
end

--- Forget the lists made so far: what is there may have changed since they were made.
function M.refresh(tree)
  tree.lists = {}
end

local function resolveTitle(widget, title)
  local i18n = widget.i18n
  if i18n and type(i18n.resolve) == "function" then return i18n.resolve(title) end
  return title
end

local function rowOf(widget, entry, inherited)
  local needsFc = inherited == true or entry.enabledWhen == "fblConnected"
    or (entry.minApiVersion ~= nil and reaches(entry.minApiVersion) ~= true)
  return {
    id = entry.id,
    title = resolveTitle(widget, entry.title or ""),
    menuId = entry.menuId,
    kind = entry.kind or "page",
    needsFc = needsFc,
    -- The gate itself, read again whenever the row is judged (M.why): the version may
    -- arrive, or change, while the list stands.
    minApiVersion = entry.minApiVersion,
    -- What is below inherits only the entry's own condition: a version gate is about this entry.
    below = inherited == true or entry.enabledWhen == "fblConnected",
    -- The name a row's picture goes by: the motif of the manifest's own, else the menu it opens.
    icon = entry.icon or entry.menuId,
    tree = true,
  }
end

local function rowsOf(widget, pages, inherited)
  local rows = {}
  local level = userLevel(widget)
  for i = 1, #pages do
    local entry = pages[i]
    if (entry.minLevel or 1) <= level and exists(widget, entry) then rows[#rows + 1] = rowOf(widget, entry, inherited) end
  end
  trace("level " .. level .. ": " .. #rows .. " of " .. #pages .. " entries")
  return rows
end

--- Why a row of the suite's menu cannot be opened now: "armed", "fc" -- no flight controller has
--- answered, or the version it reported is too old or not known yet -- or nil where it can.
function M.why(widget, row)
  if widget.state and widget.state.armed == true then return "armed" end
  if row.needsFc == true and not M.connected() then return "fc" end
  -- A version gate holds whether or not a board has answered: unknown is not passed.
  if not M.versionPassed(row) then return "fc" end
  return nil
end

--- The top of the suite's menu: the sections' entries in their order.
function M.top(widget, tree)
  local lists = tree.lists
  if lists.top ~= nil then return lists.top end
  lists.top = rowsOf(widget, tree.list and tree.list.top or {}, false)
  return lists.top
end

--- What a row of `kind` level holds; nil for any other row.
function M.children(widget, tree, row)
  if row.kind ~= "level" or tree.list == nil then return nil end
  local lists = tree.lists
  local rows = lists[row.menuId]
  if rows == nil then
    rows = rowsOf(widget, tree.list.menus[row.menuId] or {}, row.below)
    lists[row.menuId] = rows
  end
  return rows
end

-- The pages the pilot may put in the quick menu (menu_targets.lua), by id. Read on the first question of a
-- visit and held on its session, as the tree is; a visit whose menu holds no page never reads it.
-- nil where the file did not load: that is not kept, so the next question reads it again.
local function targetsOf(session)
  local byId = session.targets
  if byId ~= nil then return byId end
  local list = loadGenerated("menu_targets.lua")
  trace("quick menu pages loaded " .. tostring(list ~= nil))
  if list == nil then return nil end
  byId = {}
  for i = 1, #list.pages do byId[list.pages[i].id] = list.pages[i] end
  session.targets = byId
  return byId
end

--- Whether `id` is a page the pilot may put in the quick menu, whatever the state of things now; nil while the
--- list cannot be read. The pilot's menu then lacks the page, and does not turn into the default one, where
--- another entry would stand in its place (quick_menu_order.lua, `ids`).
function M.isTarget(session, id)
  local targets = targetsOf(session)
  if targets == nil then return nil end
  return targets[id] ~= nil
end

--- The row of the page `id`, or nil where it is not one of them or not there on this radio and board: a
--- feature switched off, or firmware too old while connected. It is there on every user level: the pilot
--- asked for it by name. `group` is the menu it stands in, where its
--- name alone could mean another page too. Whether it can be opened now is M.why.
function M.target(widget, session, id)
  local targets = targetsOf(session)
  local entry = targets ~= nil and targets[id] or nil
  if entry == nil then return nil end
  if not exists(widget, entry) then
    if Log and type(Log.emitf) == "function" then
      Log.emitf(TAG, "trace", "page %s left out: its feature is off, or the firmware is too old for it", tostring(id))
    end
    return nil
  end
  local row = rowOf(widget, entry, false)
  if entry.group ~= nil then row.group = resolveTitle(widget, entry.group) end
  return row
end

return M
