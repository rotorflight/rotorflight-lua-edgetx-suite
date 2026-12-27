--[[
  What the suite hands to a dashboard theme: `suite`, the argument every file of a theme but its
  init.lua is run with (`local suite = ...`). A theme that does not take it is run as before.

  | suite.      | what                                                                        |
  | contract    | the version of this contract, a whole number                                |
  | path        | the theme as the settings name it, "user/mine"                              |
  | dir         | the theme's folder on the card, ending in "/"                               |
  | load(file)  | a file of the theme's own, run once with the same `suite` and kept           |

  There is one `suite` per theme and Lua state, whoever runs the theme's files: the dashboard, a
  second one, the settings page. It is kept in the module cache under the theme's folder, and what
  `load` keeps under the file's path, so the dashboard drops all of it with the theme once no
  widget uses it (releaseUnusedThemes in widgets/dashboard/runtime.lua). Nothing in it may belong
  to one page or one widget.
]]

-- The version of what docs/developer/dashboard-themes.md promises a theme. It rises when a theme can
-- rely on something more or on something else, not with a release; one lower goes on being served.
-- On a line of its own, as tools read it out of this file.
local CONTRACT = 1

local M = {}

local paths = _G.rfsuite.paths
local USER_THEMES, SYSTEM_THEMES = paths.user .. "/dashboard/", paths.core .. "/widgets/dashboard/themes/"

local function newSuite(folder, modules)
  local user = string.sub(folder, 1, #USER_THEMES) == USER_THEMES
  -- A pilot's own theme is read from its source, as the dashboard reads its phase modules
  -- (themeLoadMode in widgets/dashboard/runtime.lua).
  local mode = user and "t" or _G.rfsuite.loadMode or "bt"
  local suite = {
    contract = CONTRACT,
    path = (user and "user/" or "system/") .. string.match(folder, "([^/]+)/$"),
    dir = folder,
  }

  -- Raises where the file cannot be read or stops while it runs, and keeps nothing then: whoever
  -- runs the theme's module reports the reason, and a stop at the instruction limit stays one.
  function suite.load(file)
    local path = folder .. file
    local module = modules[path]
    if module ~= nil then return module end
    local chunk, err = loadScript(path, mode)
    if not chunk then error(err or (path .. " cannot be read"), 0) end
    module = chunk(suite)
    modules[path] = module
    -- Under the flag lib/require.lua logs its loads under, for its reason: not in the first calls.
    local Log = _G.rfsuite.logModuleLoads and _G.rfsuite.Log
    if Log then
      pcall(Log.emitf, "rfsuite.widget.theme", "debug", "%s: %s loaded for the theme", suite.path, tostring(file))
    end
    return module
  end

  return suite
end

--- What the pilot has chosen for the whole radio and a theme follows, for `state.scheme` and `state.units`: the colour
--- scheme and the units readings are shown in. Anything unset or unknown is the default the suite takes for it as well.
function M.choices(preferences)
  local prefs = type(preferences) == "table" and preferences or {}
  local general = type(prefs.general) == "table" and prefs.general or {}
  local places = type(prefs.localizations) == "table" and prefs.localizations or {}
  return general.color_scheme == "dark" and "dark" or "light", {
    temperature = tonumber(places.temperature_unit) == 1 and "F" or "C",
    altitude = tonumber(places.altitude_unit) == 1 and "ft" or "m",
  }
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
