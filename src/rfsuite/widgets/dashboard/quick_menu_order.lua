-- Which entries the dashboard's quick menu shows, and in which order: the one list both of its
-- readers take it from. The widget draws the menu from it (widgets/dashboard/fullscreen_menu.lua)
-- and Settings > Dashboard > Quick Settings offers it to the pilot
-- (app/pages/settings/dashboard/quick_menu/page.lua). The two run in separate Lua states, so this
-- file loads nothing and holds no state but a one-value memo.
--
-- The pilot's choice is one string in the radio's preferences, `dashboard.quick_menu`: the ids in
-- the pilot's order, separated by commas. The settings store writes booleans, numbers and strings only,
-- so a list has to travel as text.
--
--   absent, or not a string   the default list below, in its order
--   ""                        nothing: the pilot has taken every entry out
--   "tool,erase_blackbox"     those entries, in that order
--
-- A string is read leniently: an id this build does not offer is dropped, and an id that occurs
-- twice counts at its first position only. An id is one of the menu's own entries (OFFERED) or a page
-- of the suite the pilot may put there (menu_targets.lua, made from app/manifest.lua); this file knows
-- the first kind only, so a caller hands in `known` for the second. Whether an entry can be used now
-- -- a flight controller there, the model disarmed -- is no question of this file: a menu that holds
-- only pages must not read as the default because nothing is connected. A string that names something but nothing this build
-- offers -- a hand edit, or a card written by a build with entries this one lacks -- is not a
-- choice this build can honour, and reads as the default rather than as an empty menu.
--
-- BATTERY PROFILE is not one of the entries: the menu draws it as a row of its own under the
-- pilot's entries, whatever they are (fullscreen_menu.lua). A list saved when it was one still
-- reads -- the id is dropped like any other this build does not offer.

local M = {}

-- The preference key, in the `dashboard` section of lib/preferences.lua.
M.KEY = "quick_menu"

-- How many places the menu has, and so how many the settings page asks for.
M.PLACES = 6

-- The menu's own entries the pilot may put in it, in the order the settings page lists them. Each one
-- is an entry fullscreen_menu.lua builds under the same id.
M.OFFERED = { "erase_blackbox", "inflight_tuning", "battery_pick", "tool", "flight_log" }

-- What the menu shows until the pilot chooses: what it has always shown, in that order.
M.DEFAULT = { "erase_blackbox", "inflight_tuning", "battery_pick", "tool" }

-- The title of each offered entry, for the settings page: the keys the menu draws its rows with,
-- so the page names an entry exactly as the menu does.
M.TITLES = {
  erase_blackbox = "@i18n(widgets.dashboard.erase_blackbox)@",
  inflight_tuning = "@i18n(widgets.dashboard.inflight_open)@",
  battery_pick = "@i18n(widgets.dashboard.battery_pick_open)@",
  tool = "@i18n(widgets.dashboard.tool_open)@",
  flight_log = "@i18n(widgets.dashboard.flight_log_open)@",
}

local OFFERED_SET = {}
for i = 1, #M.OFFERED do OFFERED_SET[M.OFFERED[i]] = true end

-- Whether `id` may stand in the menu: one of its own entries, or a page `known(id)` answers for. Every
-- page is stored under a menu id, which ends in `_page` (bin/dashboard/make_menu_list.lua sees to it), so an
-- entry of an earlier build, such as `battery_profile`, is dropped without the list of pages being read.
local function offered(id, known)
  if OFFERED_SET[id] == true then return true end
  return known ~= nil and string.sub(id, -5) == "_page" and known(id)
end

-- The last value read and the list it gave. The widget asks on every build of the menu, and the
-- value changes only when the pilot saves the page.
local lastValue, lastIds = nil, nil

--- The ids a stored value stands for, in order (see the head of this file). `known(id)` says whether
--- an id that is not one of OFFERED is a page that may stand here; it is asked for ids of a page's form
--- only, so a menu without pages costs its caller nothing. Where it answers nil, not known now, the id stays in
--- the list and the list is not kept: the next call judges the value again. The list answered may be shared
--- between calls and must not be changed by the caller.
function M.ids(value, known)
  if type(value) ~= "string" then return M.DEFAULT end
  if value == lastValue and lastIds ~= nil then return lastIds end
  local ids, seen, named, sure = {}, {}, false, true
  for token in string.gmatch(value, "[^,%s]+") do
    named = true
    if not seen[token] then
      local may = offered(token, known)
      if may == nil then sure = false end
      if may ~= false then
        seen[token] = true
        ids[#ids + 1] = token
      end
    end
  end
  if not sure then return ids end
  if named and #ids == 0 then ids = M.DEFAULT end
  -- The value last: stopped at the instruction limit in between, no value stands with another one's list.
  lastValue = nil
  lastIds = ids
  lastValue = value
  return ids
end

--- The value to store for `ids`, a list in the pilot's order: nil where it is the default list,
--- so a radio whose pilot has not changed the menu carries no key and follows the default. `known` as
--- for `ids`, but it has to know: an id it cannot tell about is not stored.
function M.encode(ids, known)
  local out, seen = {}, {}
  for i = 1, #ids do
    local id = ids[i]
    if offered(id, known) and not seen[id] then
      seen[id] = true
      out[#out + 1] = id
    end
  end
  if #out == #M.DEFAULT then
    local same = true
    for i = 1, #out do
      if out[i] ~= M.DEFAULT[i] then
        same = false
        break
      end
    end
    if same then return nil end
  end
  return table.concat(out, ",")
end

return M
