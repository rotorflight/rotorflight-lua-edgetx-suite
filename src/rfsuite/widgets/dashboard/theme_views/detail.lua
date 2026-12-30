-- The battery, link, status and telemetry views for a theme that brings none of its own: `detail_battery`, `detail_link`,
-- `detail_status` and `detail_telemetry`. The views are the ones Deck, Grid and Urban show; what they draw with is made here,
-- out of the suite's colours or the theme's look. What a theme can do with them: docs/developer/dashboard-themes.md.
--
-- Called by the widget when one of the four is first opened (runtime.lua, detailView), with
--   set    a table the four share while the theme stands: the helpers and the kit, made for the first one opened
--   name   which of them: "battery", "link", "status" or "telemetry"
--   look   the theme's `function(state)` out of the file its init.lua names as `look`, or nil
--   state  the widget's
-- It answers the view's module. Nothing of it is kept in the module cache: it goes with the theme's views.
--
-- Each module also has `page(state)`, the same page as data for a theme that draws it itself (`ctx.page`, runtime.lua
-- detailPage), made in pages.lua.
--
-- What the look leaves out or gets wrong is the suite's, one by one, so no answer of a theme's can take a view away. The
-- answer is read with rawget: nothing the theme wrote runs outside the one protected call.

local set, name, look, state = ...

local FILES = { battery = "battview.lua", link = "linkview.lua", status = "statusview.lua", telemetry = "telemview.lua" }

-- The tiles of the telemetry view without a list from the theme: the pack, the drive, the electronics, the output.
local TILES = {
  "voltage", "cell_voltage", "current", "consumed", "fuel", "rpm",
  "esc_temp", "mcu_temp", "bec_voltage", "throttle", "watts", "link",
}
local TILES_MAX = 12

-- The battery's fills. The percentage stands on them in one ink, across the filled part and the empty one, so they are
-- lighter than the suite's colours for words, and the ink is dark in both schemes.
local FILLS = {
  light = { ink = 0x131516, empty = 0xBCC2C7, full = 0x22C55E, notFull = 0xF08000, low = 0xF0C000, critical = 0xF0655A },
  dark = { ink = 0x101518, empty = 0x828997, full = 0x66CC90, notFull = 0xF0A050, low = 0xF5CA47, critical = 0xF37168 },
}

local EMPTY = {}

local function run(file, ...)
  return assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/" .. file,
    _G.rfsuite.loadMode or "bt"))(...)
end

local function log(level, fmt, ...)
  local Log = _G.rfsuite.require("lib/log.lua")
  if Log and type(Log.emitf) == "function" then Log.emitf("rfsuite.widget.view", level, fmt, ...) end
end

-- What the theme's look answers for the widget's state `now`. A look that raises, or answers no table, is said once. The radio's
-- instruction limit may have met the look by chance: the first time it goes on to whoever builds the view, which builds it
-- again, and a second time in a row counts as the look's own.
local function ask(now)
  if look == nil then return EMPTY end
  local ok, answer = pcall(look, now)
  if ok and type(answer) == "table" then
    set.lookStopped = nil
    return answer
  end
  -- What was raised need not be a text, and a table may raise again when it is made one.
  local reason = ok and "it answers no table" or type(answer) == "string" and answer or "it raises"
  if not ok and not set.lookStopped and string.find(reason, "CPU limit", 1, true) then
    set.lookStopped = true
    error(answer, 0)
  end
  if _G.rfsuite.notePartFailed then _G.rfsuite.notePartFailed() end
  if not set.lookFailed then
    set.lookFailed = true
    log("warn", "the theme's look is not used: %s", reason)
  end
  return EMPTY
end

local function helpers()
  local UD = run("helpers.lua")
  UD.ARM_COLORS_DEFAULT = "signal"

  function UD.fuelSteps(now)
    local levels = now.fuelLevels
    return levels.low, levels.critical
  end

  -- At the start of every build (viewkit.lua, K.begin): the look is asked, and its colours and sizes stand until the next.
  function UD.applyScheme(_, now)
    local Schemes = _G.rfsuite.require("lib/color_schemes.lua")
    local scheme = Schemes.name(now.scheme)
    local suite, fills, own = Schemes.colors(scheme), FILLS[scheme], ask(now)
    local colors = rawget(own, "colors")
    if type(colors) ~= "table" then colors = EMPTY end
    -- lcd.RGB gives a whole number, and for a light colour a negative one: the integers of the radio's Lua have 32 bits, and
    -- the colour stands in the upper half.
    local function color(role, value)
      local given = rawget(colors, role)
      if math.type(given) == "integer" then return given end
      return value
    end
    local function fill(role) return color(role, nil) or lcd.RGB(fills[role]) end
    -- The lines draw the X of the close box, so they take the colour that reads at 3 : 1 on the page and not the quiet rule.
    local C = UD.C
    C.bg, C.text, C.label = color("page", suite.page), color("text", suite.text), color("label", suite.muted)
    C.line, C.track, C.tick = color("line", suite.disabled), color("track", suite.raised), color("mark", suite.muted)
    C.ok, C.warn, C.crit = color("ok", suite.ok), color("warning", suite.warning), color("error", suite.error)
    C.frame, C.warning, C.disabled, C.neut = C.line, C.crit, C.warn, C.label
    C.ink, C.empty = fill("ink"), fill("empty")
    -- The ink stands on the fills and on the empty part and need not on the page, so the gaps between the battery's segments take
    -- the empty part's colour on every page but the suite's light one, where the ink reads as well.
    C.seam = (scheme == "dark" or C.bg ~= suite.page) and C.empty or nil
    C.bar_ok, C.bar_warn, C.bar_low, C.bar_crit = fill("full"), fill("notFull"), fill("low"), fill("critical")

    local step, spacing = rawget(own, "textStep"), rawget(own, "spacing")
    -- Not compared with `==`: EdgeTX before 2.12.4 cuts a fraction off when it compares it with a whole number.
    if type(step) ~= "number" then step = 0 end
    UD.textStep = step > 0.99 and step < 1.01 and 1 or step > -1.01 and step < -0.99 and -1 or 0
    UD.spacing = type(spacing) == "number" and spacing >= 0.5 and spacing <= 1.5 and spacing or nil
    -- Larger text and wider distances together leave the telemetry tiles no room for a figure and its unit.
    if UD.textStep == 1 and UD.spacing and UD.spacing > 1 then UD.spacing = nil end
    -- The telemetry view's: the units beside the figures, and from when on the temperatures are coloured (`tempColor`).
    UD.units, UD.tempColors = rawget(own, "units") ~= false and "on" or "off", rawget(own, "tempColors")
  end
  return UD
end

-- The tiles are the first twelve names of the look's list that the suite has a reading for, else the standard ones. Asked
-- once and here, as the view is loaded: the build draws them and the widget reads what they need, each at a time of its own.
local function tiles(byId)
  local own, list = rawget(ask(state), "telemetry"), {}
  if type(own) == "table" then
    for i = 1, TILES_MAX do
      local id = rawget(own, i)
      if type(id) == "string" and id ~= "none" and byId[id] then list[#list + 1] = id end
    end
  end
  return #list > 0 and list or TILES
end

if set.kit == nil then
  set.UD = helpers()
  set.kit = run("viewkit.lua", set.UD)
end
local UD = set.UD

-- What a shipped theme has as a setting is the look's here, as of the build under way.
local function setting(_, key)
  if key == "units" then return UD.units end
  return UD.tempColors
end

local layout = nil
if name == "link" then
  layout = { setting = setting, rssiPercent = UD.link.rssiPercent, alertSteps = UD.link.alertSteps, diversity = UD.link.diversity }
elseif name == "telemetry" then
  local R = run("readings.lua", UD, setting)
  local shown = tiles(R.BY_ID)
  function R.tile(_, i) return R.BY_ID[shown[i]] end
  layout = { setting = setting, tileRows = R.tileRows, tileSources = R.tileSources, readings = R }
end

log("debug", "detail_%s made for this theme%s", name, look and " in its own look" or "")
local view = run(FILES[name], { kit = set.kit, layout = layout })
-- The code `page` needs beyond the view's, read ahead of the build that asks for it.
function view.prepare()
  if set.pages == nil then set.pages = run("pages.lua", UD, set.kit.T) end
end
function view.page(now)
  view.prepare()
  return set.pages(name, view, layout, now)
end
return view
