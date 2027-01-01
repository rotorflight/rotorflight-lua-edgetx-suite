--[[
  What the settings page hands to a theme's settings module (configure.lua), on the context of its
  factory and of every call after it:

  | ctx.                        | what                                                             |
  | options.load(defaults)      | the theme's options for the page and model edited, read once     |
  | options.save(values)        | store these values, and report the outcome                       |
  | options.voltageEdited()     | the pilot has changed v_min or v_max                             |
  | controls                    | the rows the suite's own pages are made of (ui/controls.lua)     |
  | fuelLevels                  | when the battery turns yellow and red, `low` and `critical`      |
  | keyHeld(key)                | whether the radio's own Keys page holds "pageDown", "mdl", ...   |
  | phasePages(files, defaults, actions) | the pages for the tiles of each phase, the keys and the info bar;  |
  |                             | `actions`: what a key can do beside the suite's actions          |

  One of these belongs to one settings module: one theme, page, scope and model. It is made with
  the module and goes with it, so a Reload reads again. Which file a value is stored in, whose
  model it is and what a save that did not finish leaves to do stay in theme_settings_io.lua and
  edit_target.lua.

  Nothing is loaded before a theme asks for it: a module that brings its own loader pays for the
  functions here and no more.
]]

local M = {}

-- Raises on a stop at the instruction limit, as on any other failure: the settings page builds again.
local function loadModule(path)
  return assert(loadScript(_G.rfsuite.paths.core .. "/" .. path, "t"))()
end

local function log(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if type(Log) == "table" then pcall(Log.emitf, "rfsuite.settings.theme", level, fmt, ...) end
end

--- For the settings module of `theme`, an entry of the theme list; `dashboardLib` is the page's.
--- Answers the function that puts it on a context, which every call into the module needs: what it
--- reads and stores, it does through the context of the call under way.
function M.new(dashboardLib, theme)
  local ThemeApi = (_G.rfsuite.require or loadModule)("widgets/dashboard/theme_api.lua")
  local ctx, io, values, given = nil, nil, nil, nil
  -- The pilot has changed the voltage range, and no save has stored it yet.
  local voltageEdited = false
  -- What theme_settings_io.lua keeps between the read and the save, the form and the page among it.
  local state = {}

  local options = {}

  --- The same table until the page is left or reloaded, so an edit written into it stands on the
  --- next build. It is not stored by that.
  function options.load(defaults)
    if values == nil then
      io = io or loadModule("app/pages/settings/dashboard/theme_settings_io.lua")
      local read = io.load(dashboardLib, ctx.preferences, theme.path, defaults, state)
      voltageEdited = false
      values, given = read, defaults
      log("debug", "options of %s read, page %s, %s values", theme.path, tostring(state.page), tostring(dashboardLib.getEditScope()))
    end
    return values
  end

  function options.voltageEdited()
    voltageEdited = true
  end

  function options.save(changed)
    if values == nil then error("options.save before options.load", 2) end
    -- A save without the range says nothing about it. One with it takes the mark back once it is stored.
    local range = voltageEdited and (changed.v_min ~= nil or changed.v_max ~= nil)
    state.voltageEdited = range
    log("debug", "options of %s to be saved, %s values, voltage range %s", theme.path, tostring(dashboardLib.getEditScope()),
      range and "changed" or "left alone")
    local answer = io.save(dashboardLib, ctx, theme.path, state, changed, { voltageEdited = range })
    if range and state.voltageEdited == false then voltageEdited = false end
    return answer
  end

  local controls = setmetatable({}, { __index = function(self, key)
    local Controls = loadModule("ui/controls.lua")
    setmetatable(self, { __index = Controls })
    return Controls[key]
  end })

  local function phasePages(files, defaults, actions)
    local FieldsForm = loadModule("app/pages/settings/dashboard/fields_form.lua")
    local form = FieldsForm.new(ThemeApi.of(theme.configurePath).dir, files, actions)
    state.form, state.page = form, ctx.page and ctx.page.id
    -- Options loaded before this were read without the form, and its page would show its defaults for what is stored.
    -- Read again with it, into the table the theme holds already; what the theme has edited there stays.
    if values ~= nil and form.owns(state.page) then
      for name, value in pairs(io.load(dashboardLib, ctx.preferences, theme.path, given, state)) do
        if values[name] == nil then values[name] = value end
      end
    end
    local pages = {}

    --- Draw the page the context names, where it is one of these; false for one of the theme's own.
    function pages.build(at)
      if not form.owns(state.page) then return false end
      local config = options.load(defaults)
      local prefs = at.preferences
      form.build(state.page, at.children, at.x, at.y, at.w, config, type(prefs) == "table" and prefs.dashboard or nil)
      return true
    end

    --- Store that page; false for one of the theme's own.
    function pages.save()
      if not form.owns(state.page) then return false end
      options.load(defaults)
      return options.save(form.save())
    end

    return pages
  end

  -- For a theme with a Keys page of its own; phasePages marks such a key by itself.
  local Keys = nil
  local function keyHeld(key)
    Keys = Keys or loadModule("widgets/dashboard/keys.lua")
    local prefs = ctx.preferences or _G.rfsuite.preferences
    return Keys.global(type(prefs) == "table" and prefs.dashboard or nil, key) ~= "theme"
  end

  return function(at)
    ctx = at
    at.keyHeld = keyHeld
    at.options, at.controls, at.phasePages = options, controls, phasePages
    local _, _, levels = ThemeApi.choices(at.preferences or _G.rfsuite.preferences)
    at.fuelLevels = levels
  end
end

return M
