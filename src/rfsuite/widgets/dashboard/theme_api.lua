--[[
  What the suite hands to a dashboard theme: `suite`, the argument every file of a theme but its
  init.lua is run with (`local suite = ...`). A theme that does not take it is run as before.

  | suite.      | what                                                                        |
  | contract    | the version of this contract, a whole number                                |
  | path        | the theme as the settings name it, "user/mine"                              |
  | dir         | the theme's folder on the card, ending in "/"                               |
  | load(file)  | a file of the theme's own, run once with the same `suite` and kept           |
  | logo(scheme) | the path of the suite's logo for a "light" or a "dark" ground               |
  | log(level, text, ...) | a line in the suite's log, `...` put into it as string.format does   |

  There is one `suite` per theme and Lua state, whoever runs the theme's files: the dashboard, a
  second one, the settings page. It is kept in the module cache under the theme's folder, and what
  `load` keeps under the file's path, so the dashboard drops all of it with the theme once no
  widget uses it (releaseUnusedThemes in widgets/dashboard/runtime.lua). Nothing in it may belong
  to one page or one widget.
]]

-- The version of what docs/developer/dashboard-themes.md promises a theme. It rises when a theme can
-- rely on something more or on something else, not with a release; one lower goes on being served.
-- On a line of its own, as tools read it out of this file.
local CONTRACT = 2

local M = {}

local paths = _G.rfsuite.paths
local USER_THEMES, SYSTEM_THEMES = paths.user .. "/dashboard/", paths.core .. "/widgets/dashboard/themes/"

local function there(path)
  local file = io.open(path, "r")
  if not file then return false end
  io.close(file)
  return true
end

--- The path that says where the files of the theme `path` stand. It is "user/urban" for "system/urban" where the updater has
--- installed a theme of the themes repository under a shipped one's name: that one takes the shipped one's place. Any other
--- theme's is its own.
---
--- The updater leaves `installed.json` in such a folder. It writes it first and init.lua last, and takes init.lua away first,
--- so with both there the theme is whole. A folder without it is a pilot's own copy, a theme of its own beside the shipped one.
---
--- A choice can still say "user/urban" when nothing of that name is left in the user folder: it stands for the shipped one then.
---
--- The card is asked once for each name; what it said is kept for every copy of this module in the Lua state.
function M.files(path)
  local known = _G.rfsuite.themeFiles
  if known == nil then
    known = {}
    _G.rfsuite.themeFiles = known
  end
  local name = known[path] == nil and string.match(path, "^%a+/(.+)$")
  if name then
    local user, system = "user/" .. name, "system/" .. name
    local folder = USER_THEMES .. name .. "/"
    -- The shipped one first: a card that cannot be read yet is not taken for an empty user folder.
    local shipped, own = there(SYSTEM_THEMES .. name .. "/init.lua"), there(folder .. "init.lua")
    local stands = shipped and own and there(folder .. "installed.json")
    known[user], known[system] = shipped and not own and system or user, stands and user or system
  end
  return known[path] or path
end

--- Whether the theme `path` is nowhere on the card, neither installed nor shipped. The card is asked each time, for Default's file
--- first: one that does not answer misses nothing. For a theme that did not load, not for each pass. One of a single file,
--- widget.lua, is a theme as well.
function M.missing(path)
  local name = string.match(path or "", "^%a+/(.+)$")
  return name ~= nil and there(SYSTEM_THEMES .. "default/init.lua") and not there(SYSTEM_THEMES .. name .. "/init.lua")
    and not there(USER_THEMES .. name .. "/init.lua") and not there(USER_THEMES .. name .. "/widget.lua")
end

--- The path the settings of the theme `path` are kept under: "system/urban" for "user/urban" where the installed one stands in
--- the shipped one's place, has given it back or is gone. So what the pilot has chosen and set for the theme goes with it, and stands
--- where it was when the installed one is taken away.
function M.canonical(path)
  local name = string.match(path, "^user/(.+)$")
  local system = name and "system/" .. name
  return system and (M.files(system) == path or M.files(path) == system) and system or path
end

--- The installed theme `path` cannot be run: the shipped one has its place back for as long as the radio is on, on every
--- dashboard.
function M.giveUp(path)
  local system = M.canonical(path)
  -- One after the other, the installed one's own name first: stopped in between, `canonical` still knows it by its place, and it is
  -- given up as it fails again.
  _G.rfsuite.themeFiles[path] = system
  _G.rfsuite.themeFiles[system] = system
end

-- The levels a theme may log at, true for those the log keeps at every setting. The log's list holds 60 lines, so a theme
-- that writes one of these in each pass would push out all others: it has LOG_LINES of them while its `suite` is kept.
-- Debug and trace are written only where somebody has asked for them.
local LOG_LEVELS, LOG_LINES = { error = true, warn = true, info = true, debug = false, trace = false }, 20

local function newSuite(folder, modules)
  local user = string.sub(folder, 1, #USER_THEMES) == USER_THEMES
  -- A pilot's own theme is read from its source, as the dashboard reads its phase modules
  -- (themeLoadMode in widgets/dashboard/runtime.lua).
  local mode = user and "t" or _G.rfsuite.loadMode or "bt"
  local suite = {
    contract = CONTRACT,
    path = M.canonical((user and "user/" or "system/") .. string.match(folder, "([^/]+)/$")),
    dir = folder,
  }

  -- Raises where the file cannot be read or stops while it runs, and keeps nothing then: whoever
  -- runs the theme's module reports the reason, and a stop at the instruction limit stays one.
  function suite.load(file)
    local path = folder .. file
    local module = modules[path]
    if module ~= nil then return module end
    local chunk, err = loadScript(path, mode)
    local ok = chunk ~= nil
    if ok then ok, module = pcall(chunk, suite) else module = err or (path .. " cannot be read") end
    if not ok then
      -- A theme can catch it and go on without the file.
      if _G.rfsuite.notePartFailed then _G.rfsuite.notePartFailed() end
      error(module, 0)
    end
    modules[path] = module
    -- Under the flag lib/require.lua logs its loads under, for its reason: not in the first calls.
    local Log = _G.rfsuite.logModuleLoads and _G.rfsuite.Log
    if Log then
      pcall(Log.emitf, "rfsuite.widget.theme", "debug", "%s: %s loaded for the theme", suite.path, tostring(file))
    end
    return module
  end

  -- The standard's logo for anything that is no scheme, as everywhere in the suite.
  function suite.logo(scheme)
    return _G.rfsuite.require("lib/color_schemes.lua").logo(scheme)
  end

  -- The text is put together only where the line is written (lib/log.lua, emitf).
  local tag, left = "theme." .. suite.path, LOG_LINES
  function suite.log(level, text, ...)
    local Log, kept = _G.rfsuite.Log, LOG_LEVELS[level]
    if not Log then return end
    -- What is no text may raise when it is made one.
    if type(text) ~= "string" then text = "a " .. type(text) .. " in place of a text" end
    if kept then
      if left == 0 then return end
      left = left - 1
      if left == 0 then
        Log.emitf(tag, "warn", "no more lines at info and above from this theme")
        return
      end
    end
    Log.emitf(tag, kept == nil and "debug" or level, text, ...)
  end

  return suite
end

--- Whether a theme whose init.lua says `contract` is written for a newer suite than this one. It is loaded all the same, and
--- the pilot is told.
function M.newer(contract)
  return type(contract) == "number" and contract > CONTRACT
end

-- When the battery turns yellow and red where the pilot has set nothing, in percent of the battery reading. The runtime's
-- first state (Runtime.new) and the suite's percentage arcs (objects/gauge.lua) carry the same pair.
M.FUEL_LOW, M.FUEL_CRITICAL = 30, 15

-- What a theme with levels of its own stores for a value that follows the radio's pair. A level chosen there is stored with
-- its sign, "30%", so that it is told apart from the plain numbers of an earlier version (settings/dashboard/lib.lua).
M.SUITE_LEVEL = "suite"

--- A stored level as a whole number from 0 to 100, with or without the sign; nil for anything that is no level.
function M.level(value)
  if value == nil or value == M.SUITE_LEVEL then return nil end
  value = tonumber(value) or tonumber(string.match(tostring(value), "^%s*(.-)%s*%%%s*$"))
  if value == nil or value ~= value then return nil end
  if value < 0 then return 0 end
  if value > 100 then return 100 end
  return math.floor(value)
end

--- The two levels a theme draws the battery with: its own where the pilot has set them, `common` -- the pair of
--- `state.fuelLevels` -- for the rest. Red never stands above yellow; a stored value that has it there is drawn at yellow.
function M.fuelLevels(low, critical, common)
  if low == nil and critical == nil and common then return common.low, common.critical end
  low = M.level(low) or common and common.low or M.FUEL_LOW
  critical = M.level(critical) or common and common.critical or M.FUEL_CRITICAL
  if critical > low then critical = low end
  return low, critical
end

--- What the pilot has chosen for the whole radio and a theme follows, for `state.scheme`, `state.units` and
--- `state.fuelLevels`: the colour scheme, the units readings are shown in and when the battery turns yellow and red.
--- Anything unset or unknown is the default the suite takes for it as well.
--- Worked out anew only where one of the settings has changed: the dashboard asks at each load of a theme, the pass that
--- starts the flight among them, and that one has nothing to spare. So the tables are shared, and nobody writes to them.
local kept = nil
function M.choices(preferences)
  local prefs = type(preferences) == "table" and preferences or {}
  local general = type(prefs.general) == "table" and prefs.general or {}
  local places = type(prefs.localizations) == "table" and prefs.localizations or {}
  local dashboard = type(prefs.dashboard) == "table" and prefs.dashboard or {}
  local scheme, temperature, altitude = general.color_scheme, places.temperature_unit, places.altitude_unit
  local low, critical = dashboard.battery_low, dashboard.battery_critical
  if kept and kept[1] == scheme and kept[2] == temperature and kept[3] == altitude and kept[4] == low and kept[5] == critical then
    return kept.scheme, kept.units, kept.levels
  end
  local yellow, red = M.fuelLevels(low, critical)
  local units = {
    temperature = tonumber(temperature) == 1 and "F" or "C",
    altitude = tonumber(altitude) == 1 and "ft" or "m",
  }
  kept = { scheme, temperature, altitude, low, critical, scheme = scheme == "dark" and "dark" or "light", units = units,
    levels = { low = yellow, critical = red } }
  return kept.scheme, units, kept.levels
end

--- The `suite` of the theme whose folder `path` is or lies in, a full path on the card; a folder's ends in "/".
function M.of(path)
  local base = string.sub(path, 1, #USER_THEMES) == USER_THEMES and USER_THEMES or SYSTEM_THEMES
  local folder = string.sub(path, 1, (string.find(path, "/", #base + 1, true)))
  local modules = _G.rfsuite.modules
  if modules == nil then
    modules = {}
    _G.rfsuite.modules = modules
  end
  local suite = modules[folder]
  if suite == nil then
    suite = newSuite(folder, modules)
    modules[folder] = suite
  end
  return suite
end

return M
