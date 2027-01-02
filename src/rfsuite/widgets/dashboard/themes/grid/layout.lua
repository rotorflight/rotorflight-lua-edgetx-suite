-- The panels the flight view and the statistics view are assembled from.
--
-- Split off common.lua only for size: the drawing primitives and the value getters are
-- there, the arrangement is here. Both are cached on _G, the same way the shipped themes cache
-- theirs, until the dashboard releases a theme no widget uses any more (releaseUnusedThemes in
-- widgets/dashboard/runtime.lua): module state here starts afresh when the theme is shown again.
-- This module is the theme's whole surface to the phase modules: buildFlight, buildStats,
-- sources and renderKey, so that a phase module is one require and a few forwards.
--
-- The look: the top bar, a battery panel down the left (a card, the segmented gauge, or
-- nothing, at one of three widths), a grid of bordered value tiles beside it -- two to nine
-- cells, filled from six slots in order, with an extra tile in the first cell the slots leave
-- free -- and the status bar at the foot, which the pilot can switch off.
--
-- Extending the theme -- where a change goes, and what it costs:
--
--   a new value a tile can show            one entry in theme_views/readings.lua: the configure page
--                                          and the drawing of all three themes read that list.
--   a new panel or a new box in a panel    a build-time function here appending nodes; every
--                                          moving field a Common.getter over `state`; every
--                                          firmware probe at build time, never in a closure.
--   a new build-time reading               a term in L.renderKey -- with a dead band where the
--                                          reading is continuous, or the panel rebuilds on noise.
--   a derived quantity (a latch, a peak,   NOT here. A theme has no per-pass entry point but the
--   a decoder, a sag detector)             render key, and that runs inside the host's most
--                                          expensive pass. Derivation belongs on the host's
--                                          `state` or flight record; the theme draws it.

if type(_G) == "table" and type(_G.__rfsuiteThemeGridLayoutModule) == "table" then
  return _G.__rfsuiteThemeGridLayoutModule
end

local function requireModule(path)
  if _G.rfsuite and type(_G.rfsuite.require) == "function" then
    local mod = _G.rfsuite.require(path)
    if type(mod) == "table" then return mod end
  end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, mode)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then return mod end
  end
  return nil
end

local Common = requireModule("widgets/dashboard/themes/grid/common.lua")
local Log = requireModule("lib/log.lua")
local AppMode = requireModule("lib/app_mode.lua")
if not Common then return {} end

local L = {}
local C = Common.C
local T = Common.T
local num = Common.num

-- The colour scheme's option list and its default, forwarded from common.lua where the
-- palettes are. The configure page loads this module and not common.lua, and a page that
-- carried its own copy of the list would be free to offer a scheme the theme cannot draw.
L.SCHEMES = Common.SCHEMES
L.DEFAULT_SCHEME = Common.DEFAULT_SCHEME

-- The settings this theme carries beyond the six tile slots, the colour scheme and the arm
-- colours. They are declared HERE for the reason the value catalogue is here: the settings page
-- loads this module, so the list a pilot chooses from and the list the panels draw from are one
-- list and cannot drift apart.
--
-- This half is what the DRAWING needs and nothing else: the key, the page of init.lua the row is
-- set on, the values that are valid, and the default. The defaults draw a complete screen with
-- nothing touched: the battery card beside a 3 x 2 grid, the clock showing the time alone.
--
-- Values are STRINGS, the numbers included. common.lua says why; the two numeric rows are read
-- back through tonumber() at build time.
--
-- A row with `min` and `max` in place of `values` is a battery step. This theme's own settings page
-- leaves them out of the list and shows the suite's rows for them (settings/dashboard/battery_levels.lua),
-- and Common.fuelSteps reads them. They stand here for the settings page of an earlier version, which a
-- pilot's copy of this theme may still carry: it shows and saves a plain number.
--
-- `lead` puts a row ahead of the slot choices on its page rather than after them: the grid size
-- decides how many of the slots below it are drawn at all, so it is read first.
--
-- None of these belongs in the render key. A themeConfig read is a BUILD-TIME read: the host
-- reloads the theme when its preferences change, and what the key bills is a reading that moves
-- in flight, which no setting does.
local ON_OFF = { "on", "off" }

L.SETTINGS = {
  -- The firmware's own frame around every place on the full screen that takes a press -- the
  -- menu and tool buttons, the link bars, the battery panel, the tiles, the status bar, the buttons of the views. Off covers
  -- it (Common.button); the outlines this theme draws itself stay.
  { page = "look",   key = "tap_frames", values = ON_OFF,                      default = "on" },
  -- The battery panel down the left: the card (the percentage large, the cell voltage and the
  -- capacity used, a fill bar at the foot), the segmented gauge, or nothing -- the tiles then take
  -- the whole width. Its width is a share of the content width.
  { page = "layout", key = "left",       values = { "card", "gauge", "off" },  default = "card" },
  { page = "layout", key = "left_width", values = { "narrow", "normal", "wide" }, default = "normal" },
  -- The status bar at the foot, on the flight view and the statistics view alike: a control that
  -- hid it on one and not on the other would be worse than none. Off, the tiles take its height.
  { page = "layout", key = "status_bar", values = ON_OFF,                      default = "on" },
  -- The status bar's transmitter power.
  { page = "layout", key = "tpwr",       values = ON_OFF,                      default = "on" },
  -- How many cells the tile grid has, columns by rows. The six slots fill the cells in order; a
  -- slot past the last cell is not drawn.
  { page = "tiles",  key = "size",       values = { "2x2", "3x2", "4x2", "2x3", "3x3" }, default = "3x2",
    lead = true },
  -- What the first cell the slots leave free shows: the model's picture, or the PID, rate and
  -- battery profile numbers. Off leaves the cell empty.
  { page = "tiles",  key = "extra",      values = { "model", "profiles", "off" }, default = "model" },
  { page = "look",   key = "fuel_low",   min = 0, max = 100, default = "30" },
  { page = "look",   key = "fuel_crit",  min = 0, max = 100, default = "15", notAbove = "fuel_low" },
  { page = "topbar", key = "clock",      values = { "date_time", "time" },     default = Common.CLOCK_MODE_DEFAULT },
  -- The link bars, one row each: the receiver's link quality, the transmitter's, and the signal
  -- strength as headroom above the air rate's sensitivity floor.
  { page = "topbar", key = "lq_bar",     values = ON_OFF,                      default = "on" },
  { page = "topbar", key = "tq_bar",     values = ON_OFF,                      default = "on" },
  { page = "topbar", key = "rssi_bars",  values = ON_OFF,                      default = "on" },
  { page = "topbar", key = "tx_battery", values = ON_OFF,                      default = "on" },
  { page = "topbar", key = "bar_colors", values = { "always", "warn" },        default = "always" },
  -- The link bars' warning and critical steps are not settings of this theme: they are the levels
  -- of the announcements (Settings > Audio > Events > Link), read off `state.alerts` (L.alertSteps),
  -- so a bar turns amber where the voice speaks. A value an older version of this theme stored
  -- for its own steps stays in the settings file and is no longer read.
  -- The unit in each tile's caption row. On by default here: a tile has the room for it beside
  -- its caption, so switching it off gives the value nothing back.
  { page = "tiles",  key = "units",      values = ON_OFF,                      default = "on" },
  { page = "tiles",  key = "temp_colors", values = { "off", "standard", "early" }, default = Common.TEMP_COLORS_DEFAULT },
}

-- And this half is what the SETTINGS PAGE needs: the row's label and a label per value. It is a
-- FUNCTION rather than a table, and that is the whole of the trick -- a function body costs the
-- widget's Lua state one closure at load, where the same strings as a literal cost a table
-- constructor per row and per option, paid in the pass that RELOADS THE THEME -- which runs on
-- every phase change -- for text the widget never draws. The settings page calls this once, in a
-- Lua state of its own.
--
-- A value with no label here would reach the page as its raw stored string.
--
-- Every word is a translation marker in the settings page's block of the suite's translation
-- files, resolved by the packager into each locale's build. On, Off, Always and Standard are the
-- suite's own words for them, read from the pages that already carry them.
function L.settingsLabels()
  local function onOff()
    return { on = "@i18n(app.pages.flight_tuning_advanced_pid_controller.tbl_on)@",
             off = "@i18n(app.pages.flight_tuning_advanced_pid_controller.tbl_off)@" }
  end
  return {
    tap_frames = { label = "@i18n(app.pages.settings_dashboard_settings.urban_tap_frames)@", values = onOff() },
    left = { label = "@i18n(app.pages.settings_dashboard_settings.grid_left)@",
             values = { card = "@i18n(app.pages.settings_dashboard_settings.grid_left_card)@",
                        gauge = "@i18n(app.pages.settings_dashboard_settings.grid_left_gauge)@",
                        off = "@i18n(app.pages.flight_tuning_advanced_pid_controller.tbl_off)@" } },
    left_width = { label = "@i18n(app.pages.settings_dashboard_settings.grid_left_width)@",
                   values = { narrow = "@i18n(app.pages.settings_dashboard_settings.grid_width_narrow)@",
                              normal = "@i18n(app.pages.settings_dashboard_settings.grid_width_normal)@",
                              wide = "@i18n(app.pages.settings_dashboard_settings.grid_width_wide)@" } },
    status_bar = { label = "@i18n(app.pages.settings_dashboard_settings.urban_status_bar)@", values = onOff() },
    size = { label = "@i18n(app.pages.settings_dashboard_settings.grid_size)@",
             values = { ["2x2"] = "2 x 2", ["3x2"] = "3 x 2", ["4x2"] = "4 x 2",
                        ["2x3"] = "2 x 3", ["3x3"] = "3 x 3" } },
    extra = { label = "@i18n(app.pages.settings_dashboard_settings.grid_extra)@",
              values = { model = "@i18n(app.pages.settings_dashboard_settings.grid_extra_model)@",
                         profiles = "@i18n(app.pages.settings_dashboard_settings.grid_extra_profiles)@",
                         off = "@i18n(app.pages.flight_tuning_advanced_pid_controller.tbl_off)@" } },
    fuel_low = { label = "@i18n(app.pages.settings_dashboard_settings.urban_fuel_low)@", suffix = " %" },
    fuel_crit = { label = "@i18n(app.pages.settings_dashboard_settings.urban_fuel_crit)@", suffix = " %" },
    clock = { label = "@i18n(app.pages.settings_dashboard_settings.urban_clock)@",
              values = { date_time = "@i18n(app.pages.settings_dashboard_settings.urban_clock_date_time)@",
                         time = "@i18n(app.pages.settings_dashboard_settings.urban_clock_time)@" } },
    lq_bar = { label = "@i18n(app.pages.settings_dashboard_settings.urban_lq_bar)@", values = onOff() },
    tq_bar = { label = "@i18n(app.pages.settings_dashboard_settings.urban_tq_bar)@", values = onOff() },
    rssi_bars = { label = "@i18n(app.pages.settings_dashboard_settings.urban_rssi_bars)@", values = onOff() },
    tx_battery = { label = "@i18n(app.pages.settings_dashboard_settings.urban_tx_battery)@", values = onOff() },
    tpwr = { label = "@i18n(app.pages.settings_dashboard_settings.urban_status_bar)@: TPWR", values = onOff() },
    bar_colors = { label = "@i18n(app.pages.settings_dashboard_settings.urban_bar_colors)@",
                   values = { always = "@i18n(app.pages.setup_adjustments.channel_always)@",
                              warn = "@i18n(app.pages.settings_dashboard_settings.urban_bar_colors_warn)@" } },
    units = { label = "@i18n(app.pages.settings_dashboard_settings.urban_units)@", values = onOff() },
    temp_colors = { label = "@i18n(app.pages.settings_dashboard_settings.urban_temp_colors)@",
                    values = { off = "@i18n(app.pages.flight_tuning_advanced_pid_controller.tbl_off)@",
                               standard = "@i18n(app.pages.settings_dashboard_inflight.standard)@",
                               early = "@i18n(app.pages.settings_dashboard_settings.urban_temp_colors_early)@" } },
  }
end

local SETTINGS_BY_KEY = {}
for i = 1, #L.SETTINGS do
  SETTINGS_BY_KEY[L.SETTINGS[i].key] = L.SETTINGS[i]
end

-- What the pilot chose for one key, or the theme's own default where he has chosen nothing.
local function setting(state, key)
  local entry = SETTINGS_BY_KEY[key]
  return Common.option(state, key, entry.values, entry.default)
end
L.setting = setting

-- The readings a position or a tile can show, and the telemetry view's tiles: the list all three themes and that view share.
local Readings = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/readings.lua",
  _G.rfsuite.loadMode or "bt"))(Common, setting)
L.SOURCES, L.TILE_COUNT, L.DEFAULT_TILES = Readings.SOURCES, Readings.TILE_COUNT, Readings.DEFAULT_TILES
L.tileRows, L.tileSources = Readings.tileRows, Readings.tileSources
local rssiPercent, alertSteps = Common.link.rssiPercent, Common.link.alertSteps
L.rssiPercent, L.alertSteps, L.diversity = rssiPercent, alertSteps, Common.link.diversity
local SOURCES_BY_ID, CELSIUS, conversion, unitOf = Readings.BY_ID, Readings.CELSIUS, Readings.conversion, Readings.unitOf

-- What Grid can show beside that list, before the entry that switches a tile off: the board's state and the
-- flight's own figures, that is the governor, the three profiles, the flight time and the flight controller's
-- totals. None of them is in the flight record, so a tile of the telemetry view showing one has no range line.
do
  local function whole(field)
    return function(state) return Common.getter(Common.field(state, field), Common.integer) end
  end
  local own = {
    { id = "governor", label = "@i18n(app.pages.logs.tpl_governor)@", unit = "", sample = Common.governorSample(),
      make = function(state) return Common.governorText(state) end },
    { id = "profile", label = "@i18n(widgets.dashboard.urban_profile)@", unit = "", sample = "8",
      make = whole("profile") },
    { id = "rate_profile", label = "@i18n(widgets.dashboard.urban_rate)@", unit = "", sample = "8",
      make = whole("rateProfile") },
    { id = "battery_profile", label = "@i18n(widgets.dashboard.urban_battery_profile)@", unit = "", sample = "8",
      make = whole("batteryProfile") },
    { id = "flight_time", label = "@i18n(app.pages.logs.flight_duration)@", unit = "", sample = "88:88",
      make = function(state) return Common.getter(Common.field(state, "flightSeconds"), Common.duration) end },
    { id = "total_time", label = "@i18n(widgets.dashboard.urban_total_time)@", unit = "", sample = "999:59:59",
      make = function(state) return Common.getter(Common.field(state, "totalFlightSeconds"), Common.longDuration) end },
    { id = "flights", label = "@i18n(widgets.dashboard.urban_flights)@", unit = "", sample = "8888",
      make = whole("flights") },
  }
  for i = 1, #own do
    table.insert(L.SOURCES, #L.SOURCES, own[i])
    SOURCES_BY_ID[own[i].id] = own[i]
  end
end

local OUTER_PAD = 2
local CARD_GAP = 4
local CARD_PAD = 3

-- What the stored ids of the two geometry settings stand for: the battery panel's share of the
-- content width in percent, and the grid's columns and rows.
local LEFT_WIDTH_PCT = { narrow = 22, normal = 30, wide = 40 }
local GRID_SIZES = {
  ["2x2"] = { 2, 2 }, ["3x2"] = { 3, 2 }, ["4x2"] = { 4, 2 }, ["2x3"] = { 2, 3 }, ["3x3"] = { 3, 3 },
}

-- The six slots the tile grid is filled from.
L.SLOT_COUNT = 6

-- How many cells the pilot's grid size has.
local function gridCells(state)
  local size = GRID_SIZES[setting(state, "size")]
  return size[1] * size[2], size[1], size[2]
end

-- ---------------------------------------------------------------------------
-- the full screen surface: the menu control
-- ---------------------------------------------------------------------------

-- On the full screen surface the host hands the build a `ctx` (and only there), and a theme that
-- binds a press of its own gets no host controls over it. This theme binds two small boxed glyphs
-- at the left end of the top bar, before the clock: this one opens the quick menu, the one beside
-- it the suite's tool (L.toolControl). There is no close control -- a long press on RTN leaves full screen in the firmware, and
-- init.lua declares that (`fullscreenExit`), which is what the host's theme check reads.
-- With PAGE on Theme radio-wide, the page keys open the menu only when bound.
--
-- The press is a `button`, and everything drawn over it is a LINE: on the full screen surface a
-- rectangle takes a press and hands it to its PARENT, so a rectangle over the button would
-- swallow every press landing on it. A line is created not clickable. The button's own fill is
-- the panel's, so what shows is the outline and the three bars, drawn as lines over it. EdgeTX
-- gives every button a theme-coloured border of its own; the outline lines lie over it.
--
-- Returns the width it took, so the clock can start after it. Without a ctx -- the widget zone,
-- a host that does not know the key -- nothing is drawn: the glyph is a full screen control only. In the zone of EdgeTX's
-- App mode its own menu button stands in that place, and its width is what is taken.
function L.menuControl(nodes, ctx, x, y, h)
  if type(ctx) ~= "table" or type(ctx.action) ~= "function" then return AppMode and AppMode.buttonWidth() or 0 end
  local action = ctx.action
  local boxH = math.max(8, h - 2)
  local boxW = boxH
  local bx, by = x, y + 1
  Common.button(nodes, bx, by, boxW, boxH, C.bg, function() action("openView:menu") end).name = "wide"
  local x1, y1 = bx + boxW - 1, by + boxH - 1
  local edges = {
    { { bx, by }, { x1, by } }, { { bx, y1 }, { x1, y1 } },
    { { bx, by }, { bx, y1 } }, { { x1, by }, { x1, y1 } },
  }
  for i = 1, 4 do
    nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0, pts = edges[i],
      color = C.line, thickness = 2 }
  end
  -- The bars scaled from the box, so the glyph keeps its shape on both screen heights.
  local barTh = math.max(2, math.floor(boxH * 0.11))
  local padX = math.max(3, math.floor(boxW * 0.24))
  local barX = bx + padX
  local barW = boxW - 2 * padX
  local gap = math.max(barTh + 1, math.floor(boxH * 0.20))
  local midY = by + math.floor(boxH / 2) - math.floor(barTh / 2)
  for i = -1, 1 do
    local lineY = midY + i * gap + math.floor(barTh / 2)
    nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0,
      pts = { { barX, lineY }, { barX + barW, lineY } }, color = C.text, thickness = barTh }
  end
  return boxW + 4
end

-- Whether the full screen build's ctx comes from a host with theme views -- the one that runs
-- this theme's own views (init.lua `views`) and hands out `ctx.entry`. Only then does the flight
-- view bind the two taps that open them; a host without them gets exactly the tree it always got.
local function hasViews(ctx)
  return type(ctx) == "table" and type(ctx.action) == "function" and type(ctx.entry) == "function"
end
L.hasViews = hasViews

-- The second control of the top bar, beside the menu glyph and of its size and outline: it opens
-- the suite's tool (`openTool`), on a host with theme views -- the host this theme's views run on,
-- whose quick menu offers the tool as well. Returns the width it took, as L.menuControl does.
--
-- The host opens the tool only while the model is disarmed, and refuses the action while it is
-- armed (widgets/dashboard/tool_host.lua, `request`), as its quick menu offers the tool only while
-- disarmed. So the control says so: while armed, its outline and its glyph are drawn in the
-- track colour, the colour of a row that is not available in this theme's views. The arm state
-- is read per frame by the two colour functions the lines of the control share, rather than at
-- build time: the render key does not carry it, so the flight view is not rebuilt on the arm
-- edge (L.renderKey).
--
-- The glyph is four squares in a square, the picture of a set of tools; each square is a short
-- line as thick as it is long.
function L.toolControl(nodes, state, ctx, x, y, h)
  if not hasViews(ctx) then return 0 end
  local action = ctx.action
  -- The outline in the line colour and the squares in the text colour, as the menu glyph draws
  -- its outline and its bars.
  local edge = function()
    if state.armed == true then return C.track end
    return C.line
  end
  local ink = function()
    if state.armed == true then return C.track end
    return C.text
  end
  local boxH = math.max(8, h - 2)
  local boxW = boxH
  local bx, by = x, y + 1
  Common.button(nodes, bx, by, boxW, boxH, C.bg, function() action("openTool") end).name = "wide"
  local x1, y1 = bx + boxW - 1, by + boxH - 1
  local edges = {
    { { bx, by }, { x1, by } }, { { bx, y1 }, { x1, y1 } },
    { { bx, by }, { bx, y1 } }, { { x1, by }, { x1, y1 } },
  }
  for i = 1, 4 do
    nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0, pts = edges[i],
      color = edge, thickness = 2 }
  end
  local s = math.max(2, math.floor(boxH * 0.22))
  local gap = math.max(2, math.floor(boxH * 0.12))
  local ox = bx + math.floor((boxW - 2 * s - gap) / 2)
  local oy = by + math.floor((boxH - 2 * s - gap) / 2)
  for i = 0, 1 do
    for j = 0, 1 do
      local cx = ox + i * (s + gap)
      local cy = oy + j * (s + gap) + math.floor(s / 2)
      nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0,
        pts = { { cx, cy }, { cx + s, cy } }, color = ink, thickness = s }
    end
  end
  return boxW + 4
end

-- A press over an area that is drawn anyway: a button in the panel's own colour, appended BEFORE
-- what is drawn over it, which then has to be labels and lines -- a rectangle over a press takes
-- the press away from it. EdgeTX draws every button with a frame of its own, which the pilot can
-- have covered (Common.button).
local function tapArea(nodes, x, y, w, h, press)
  Common.button(nodes, x, y, w, h, C.bg, press)
end

-- A press over a bar, whose track and fill are rectangles built into the button: a rectangle hands a
-- press it takes on to the object it was built into (radio/src/gui/colorlcd/libui/window.cpp,
-- Window::onClicked), where over the button it would take the press away. Returns the list to build
-- them into and the screen position of its origin.
local function barTapArea(nodes, x, y, w, h, press)
  local insetX, insetY = L.buttonInset()
  if Log then
    Log.emitf("rfsuite.grid", "trace", "bar press at %d,%d %dx%d, frames %s", x, y, w, h, Common.tapFrames and "on" or "covered")
  end
  return Common.buttonInto(nodes, x, y, w, h, C.bg, press, insetX, insetY)
end

-- ---------------------------------------------------------------------------
-- the full screen surface: the keys
-- ---------------------------------------------------------------------------

-- What a key may do in full screen, as the pilot chooses it on the Keys settings page: a stored
-- id and the host action it stands for. The settings page offers exactly these, so the two cannot
-- drift apart. The battery picker is not among them: the host opens it while a pick is pending
-- and at no other time. `suite_tool` is the suite's tool, which the host opens only while the
-- model is disarmed: armed, the key does nothing. `flight_log` is the same tool opened on its
-- Flight Log page, which the host opens under the same condition.
L.KEY_ACTIONS = {
  { id = "none",       action = "none" },
  { id = "menu",       action = "openView:menu" },
  { id = "tools",      action = "openView:grid_menu" },
  { id = "link",       action = "openView:grid_link" },
  { id = "telemetry",  action = "openView:grid_telemetry" },
  { id = "battery",    action = "openView:grid_battery" },
  { id = "status",     action = "openView:grid_status" },
  { id = "suite_tool", action = "openTool" },
  { id = "flight_log", action = "openTool:tools_flight_log_page" },
  { id = "exit",       action = "exitFullscreen" },
}

-- The keys the pilot can bind: the host's name in `ctx.keys`, the stored key, and the
-- unbound default. `host` is the choice that leaves `ctx.keys` empty; all rows start on Nothing.
-- Quick menu is an explicit binding, including on PAGE keys. The radio-wide defaults of
-- Settings > Dashboard > Keys (widgets/dashboard/keys.lua) are where PAGE, SYS and TELE get theirs.
-- A binding here acts only while that page leaves the key on Theme.
--
-- The stored keys are `theme_key_*`. The `key_*` ones an earlier build of this page wrote stay in
-- the pilot's files and bind nothing any more, so a key starts unbound here.
--
-- Not rows of L.SETTINGS: those are what the drawing reads, and the page probe holds each of them
-- to a change in the picture. A key binding draws nothing.
L.KEYS = {
  { key = "pageDown", pref = "theme_key_page_down", default = "none", host = "none" },
  { key = "pageUp",   pref = "theme_key_page_up",   default = "none", host = "none" },
  { key = "mdl",      pref = "theme_key_mdl",       default = "none", host = "none" },
  { key = "sys",      pref = "theme_key_sys",       default = "none", host = "none" },
  { key = "tele",     pref = "theme_key_tele",      default = "none", host = "none" },
}

local KEY_ACTION_IDS = {}
local KEY_ACTION_BY_ID = {}
for i = 1, #L.KEY_ACTIONS do
  KEY_ACTION_IDS[i] = L.KEY_ACTIONS[i].id
  KEY_ACTION_BY_ID[L.KEY_ACTIONS[i].id] = L.KEY_ACTIONS[i].action
end
L.KEY_ACTION_IDS = KEY_ACTION_IDS

-- Fill `ctx.keys` from the pilot's choices, on a host with theme views. A key set to `host`
-- (Nothing) is left unbound, and the host then does nothing with it either. Every key is
-- written on every build, an unbound one as nil: the host keeps one `ctx` for the whole visit to
-- full screen, so a binding cleared on the page has to be cleared here as well. A build-time read
-- like every other setting -- the host reloads the theme when its preferences change.
function L.bindKeys(state, ctx)
  if not hasViews(ctx) or type(ctx.keys) ~= "table" then return end
  local keys = ctx.keys
  for i = 1, #L.KEYS do
    local entry = L.KEYS[i]
    local id = Common.option(state, entry.pref, KEY_ACTION_IDS, entry.default)
    if id == entry.host then
      keys[entry.key] = nil
    else
      keys[entry.key] = KEY_ACTION_BY_ID[id]
    end
  end
end

-- ---------------------------------------------------------------------------
-- top bar: menu and tool glyphs, clock, link bars, TX battery pill
-- ---------------------------------------------------------------------------

-- The radio battery is read at BUILD time, never in a closure: getValue is a sensor probe
-- and those are barred from the reactive sweep. The render key carries it in steps, so the
-- pill follows the pack at the cost of a rebuild only when it actually moves -- a cadence of
-- minutes on a radio battery.
function L.txVoltage()
  local ok, v = pcall(getValue, "tx-voltage")
  if ok and type(v) == "number" and v > 0 then return v end
  return nil
end

-- The percentage needs the radio's own battery range, which getGeneralSettings answers with
-- a freshly allocated table. That is a build-time read: the range changes when the pilot edits
-- the radio settings, and a pill painted from the previous range until the next rebuild is
-- the whole cost of not asking every half second from the render key.
--
-- The third answer is "low": below the radio's own battery warning, as a share of the same
-- range.
function L.txBattery()
  local volts = L.txVoltage()
  local vMin, vMax, vWarn = 6.6, 8.4, nil
  local okG, g = pcall(getGeneralSettings)
  if okG and type(g) == "table" then
    if type(g.battMin) == "number" and g.battMin > 0 then vMin = g.battMin end
    if type(g.battMax) == "number" and g.battMax > vMin then vMax = g.battMax end
    if type(g.battWarn) == "number" and g.battWarn > 0 then vWarn = g.battWarn end
  end
  local pct, low = nil, false
  if volts then
    pct = math.floor((volts - vMin) / (vMax - vMin) * 100 + 0.5)
    if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
    if vWarn then
      local warnPct = math.ceil(100 - (100 * (vMax - vWarn) / (vMax - vMin)))
      low = pct < warnPct
    end
  end
  return volts, pct, low
end

L.rssiPercent = rssiPercent

L.alertSteps = alertSteps

-- A link bar's fill as a reactive `size`: `full` pixels at 100, clamped to 0..100, worked out
-- once per change of the reading rather than on every frame.
local function barLength(read, full, fh)
  local lastV, lastW = Common.UNSET, 0
  return function()
    local v = read()
    if v ~= lastV then
      lastV = v
      local p = v or 0
      if p < 0 then p = 0 elseif p > 100 then p = 100 end
      lastW = math.floor(full * p / 100)
    end
    return lastW, fh
  end
end

-- The top bar, left to right: the menu and tool glyphs (full screen only), the clock, the link bars
-- centred on the bar's midline, the radio battery pill at the right end.
--
-- `showLink` false draws the clock and the pill and nothing between them, whatever the pilot
-- set for the bars: the statistics view is the one caller that passes it, and after a flight
-- the link has nothing left to report that the table below does not say better.
function L.topBar(nodes, state, x, y, w, h, font, fontH, ctx, showLink)
  local textY = y + math.floor((h - fontH) / 2)

  -- Every setting this bar reads is a BUILD-TIME read of state.themeConfig, and none of them is
  -- in the render key: the host reloads the theme when its preferences change.
  local quietBars = setting(state, "bar_colors") == "warn"

  local clockX = x + 1 + L.menuControl(nodes, ctx, x + 1, y, h)
  clockX = clockX + L.toolControl(nodes, state, ctx, clockX, y, h)

  -- The clock, in the mode the pilot chose, and its width measured against THAT mode's own
  -- sample -- common.lua keeps the format and the sample in one entry.
  local clock = Common.clockMode(setting(state, "clock"))
  local clockW = Common.textWidth(font, clock.sample) + 8
  Common.label(nodes, clockX, textY, clockW, fontH, Common.clock(clock), font, C.text, LEFT)

  -- The TX battery as a pill: fill, terminal, outline, and the percentage over it. Switched
  -- off, the pill is not drawn AND its width is given back to the link bars.
  local rightLimit = x + w
  if setting(state, "tx_battery") == "on" then
    local pillH = math.max(8, math.floor((h - 2) * ((h >= 28) and 0.76 or 0.92)))
    local pillW = math.max(30, math.floor(pillH * 2.6))
    local termW = math.max(2, math.floor(pillW * 0.06))
    local pillX = x + w - pillW - termW - 1
    local pillY = y + math.floor((h - pillH) / 2)
    local pillR = math.max(2, math.floor(pillH * 0.26))
    local volts, pct, low = L.txBattery()
    Common.rect(nodes, pillX + pillW, pillY + math.floor(pillH * 0.28), termW,
      math.max(2, math.floor(pillH * 0.44)), C.line, true, 0)
    if pct ~= nil and pct > 0 then
      Common.rect(nodes, pillX + 1, pillY + 1, math.max(1, math.floor((pillW - 2) * pct / 100)), pillH - 2,
        low and C.vtx_low or C.vtx_ok, true, math.max(1, pillR - 2))
    end
    Common.rect(nodes, pillX, pillY, pillW, pillH, C.line, false, pillR, 1)
    local pillFont = Common.selectFont(pillH - 2, pillW - 4, "100%")
    local pillFontH = Common.measure(pillFont, "100%")
    Common.label(nodes, pillX, pillY + math.floor((pillH - pillFontH) / 2), pillW, pillFontH,
      (pct ~= nil) and string.format("%d%%", pct)
        or (volts and string.format("%.1fV", volts) or "--"),
      pillFont, C.pill_ink, CENTER)
    rightLimit = pillX
  end
  if showLink == false then return end

  -- The link bars, stacked: RQ, TQ, the receiver's first antenna and -- once the link has shown
  -- that a second one is there -- the second. Each bar is its reading across the width, with
  -- notches at its warning and critical steps, green / amber / red by those steps (or neutral
  -- while fine, where the pilot chose colour only on warning). The steps are the announcements'
  -- levels: link quality's for both link-quality bars, the RSSI alert's for the signal bars.
  local lqWarn, lqCrit = alertSteps(state, "lq")
  local rsWarn, rsCrit = alertSteps(state, "rssi")
  local bars = {}
  if setting(state, "lq_bar") == "on" then
    bars[#bars + 1] = { read = Common.field(state, "lq"), warn = lqWarn, crit = lqCrit }
  end
  if setting(state, "tq_bar") == "on" then
    bars[#bars + 1] = { read = function()
      local d = state.derived
      return d and num(d.TQly) or nil
    end, warn = lqWarn, crit = lqCrit }
  end
  if setting(state, "rssi_bars") == "on" then
    -- Kept per pair of readings: the bar's colour and its length both ask, every frame, and the
    -- percentage only moves when the reading or the floor does. rssiPercent tests both for a
    -- number itself.
    local function rss(field)
      local lastDbm, lastFloor, lastP = Common.UNSET, Common.UNSET, nil
      return function()
        local d = state.derived
        local dbm, floor = state[field], d and d.link_floor
        if dbm == lastDbm and floor == lastFloor then return lastP end
        lastDbm, lastFloor = dbm, floor
        lastP = rssiPercent(dbm, floor)
        return lastP
      end
    end
    bars[#bars + 1] = { read = rss("rss1"), warn = rsWarn, crit = rsCrit }
    -- The second antenna is a bar only where the host has seen diversity, which is a build-time
    -- reading carried in the render key.
    if L.diversity(state) then
      bars[#bars + 1] = { read = rss("rss2"), warn = rsWarn, crit = rsCrit }
    end
  end
  local n = #bars
  if n == 0 then return end

  -- Always centred on the bar's midline, so the cluster never moves when the clock or the pill
  -- change width; at most 40 % of the bar, and shrunk symmetrically if either side would touch.
  local leftLimit = clockX + clockW + 6
  local mid = x + math.floor(w / 2)
  local half = math.min(mid - leftLimit, (rightLimit - 6) - mid)
  local barW = math.max(8, math.min(2 * half, math.floor(w * 0.40)))
  local barX = mid - math.floor(barW / 2)
  local availH = math.max(n * 2, h - 2)
  local slotH = math.floor(availH / n)
  local barH = math.max(2, slotH - 1)
  local topY = y + math.floor((h - slotH * n) / 2)
  -- Two looks: an outlined track with a fill inset in it where a bar is at least six pixels
  -- tall, a plain filled track below that, which is what a 480x320 screen gets.
  local outlined = barH >= 6
  local good = quietBars and C.neut or C.ok

  -- In full screen, on a host with theme views, the cluster is the tap that opens the link view:
  -- the bars are what that page shows in detail. The track and the fill are then built into the
  -- press and the rest over it is lines, in the same places and colours (L.barLines); the widget
  -- zone draws the rectangles it always drew.
  local asLines = hasViews(ctx)
  local inner, ox, oy
  if asLines then
    local action = ctx.action
    inner, ox, oy = barTapArea(nodes, barX - 2, topY - 1, barW + 4, slotH * n + 1,
      function() action("openView:grid_link") end)
  end

  for i = 1, n do
    local read, warn, crit = bars[i].read, bars[i].warn, bars[i].crit
    local by = topY + (i - 1) * slotH
    -- Decided once per change of the reading, as the gauge's fill colour is (Common.fuelLevel).
    local lastV, lastColor = Common.UNSET, nil
    local color = function()
      local v = read()
      if v == lastV then return lastColor end
      lastV = v
      if v == nil then lastColor = C.track
      elseif crit and v <= crit then lastColor = C.crit
      elseif warn and v <= warn then lastColor = C.warn
      else lastColor = good end
      return lastColor
    end
    if asLines then
      L.barLines(nodes, inner, ox, oy, barX, by, barW, barH, outlined, warn, crit, read, color)
    elseif outlined then
      local fh, fwMax = barH - 2, barW - 2
      Common.rect(nodes, barX, by, barW, barH, C.frame, false, 2, 1)
      nodes[#nodes + 1] = {
        type = "rectangle", x = barX + 1, y = by + 1, w = 1, h = fh, filled = true, rounded = 1,
        color = color,
        size = barLength(read, fwMax, fh)
      }
      local nh = math.max(2, math.floor(barH * 0.45))
      if crit then
        Common.rect(nodes, barX + math.floor(barW * crit / 100), by + barH - nh, 2, nh, C.tick, true, 0)
        Common.rect(nodes, barX + math.floor(barW * warn / 100), by + barH - nh, 2, nh, C.tick, true, 0)
      end
    else
      Common.rect(nodes, barX, by, barW, barH, C.track, true, 0)
      nodes[#nodes + 1] = {
        type = "rectangle", x = barX, y = by, w = 1, h = barH, filled = true,
        color = color,
        size = function()
          local v = read() or 0
          if v < 0 then v = 0 elseif v > 100 then v = 100 end
          return math.floor(barW * v / 100), barH
        end
      }
      if crit then
        Common.rect(nodes, barX + math.floor(barW * crit / 100), by, 1, barH, C.tick, true, 0)
        Common.rect(nodes, barX + math.floor(barW * warn / 100), by, 1, barH, C.tick, true, 0)
      end
    end
  end
end

-- One link bar for the full screen tap cluster above: the same track, fill, notches and outline as
-- the zone's rectangles, at the same coordinates. The track and the fill are rectangles built into the
-- press (`inner`, whose origin is at `ox`, `oy`); the notches and the outline are lines over it, as a
-- line takes no press. The fill cannot be a line: a line's size setter redraws it however the value
-- moved (radio/src/lua/lua_lvgl_widget.cpp, LvglWidgetLineBase::setSize, which sets its points and its
-- width unconditionally), so a reactive `size` on one repaints a box from the parent's origin to the
-- line's far corner on every pass. A rectangle's ends in lv_obj_set_size, which compares first.
local function vline(nodes, x, y1, y2, color, thickness)
  nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0,
    pts = { { x, y1 }, { x, y2 } }, color = color, thickness = thickness }
end

function L.barLines(nodes, inner, ox, oy, barX, by, barW, barH, outlined, warn, crit, read, color)
  local x0, fw, fh = barX, barW, barH
  if outlined then x0, fw, fh = barX + 1, barW - 2, barH - 2 end
  if not outlined then
    Common.rect(inner, barX - ox, by - oy, barW, barH, C.track, true)
  end
  inner[#inner + 1] = {
    type = "rectangle", x = x0 - ox, y = (outlined and by + 1 or by) - oy, w = 1, h = fh, filled = true,
    color = color,
    size = barLength(read, fw, fh)
  }
  if outlined then
    local nh = math.max(2, math.floor(barH * 0.45))
    if crit then
      vline(nodes, barX + math.floor(barW * crit / 100) + 1, by + barH - nh, by + barH - 1, C.tick, 2)
      vline(nodes, barX + math.floor(barW * warn / 100) + 1, by + barH - nh, by + barH - 1, C.tick, 2)
    end
    local x1, y1 = barX + barW - 1, by + barH - 1
    local edges = {
      { { barX, by }, { x1, by } }, { { barX, y1 }, { x1, y1 } },
      { { barX, by }, { barX, y1 } }, { { x1, by }, { x1, y1 } },
    }
    for i = 1, 4 do
      nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0, pts = edges[i],
        color = C.frame, thickness = 1 }
    end
  else
    if crit then
      vline(nodes, barX + math.floor(barW * crit / 100), by, by + barH - 1, C.tick, 1)
      vline(nodes, barX + math.floor(barW * warn / 100), by, by + barH - 1, C.tick, 1)
    end
  end
end

-- ---------------------------------------------------------------------------
-- the value catalogue the six slots choose from
-- ---------------------------------------------------------------------------

-- The defaults: headspeed, current, ESC temperature, BEC and power in the first five cells of the
-- default 3 x 2 grid, the sixth slot off so the extra tile takes the last cell. The battery panel
-- beside the grid already carries the pack. ESC load is offered and not a default: it reads "-"
-- on every model whose controller limit is not on file.
L.DEFAULT_SLOTS = { "rpm", "current", "esc_temp", "bec_voltage", "watts", "none" }

-- What this theme asks the host to resolve for it.
--
-- A free-form theme declares no boxes, so the host has nothing to walk for the readings its
-- closures want: this list is the only way any of them reaches `state.derived`. It is read on
-- every theme load and with every phase that has a module of its own, for the module being drawn -- which is why
-- it belongs to the flight view and not to the statistics one. The statistics view reads the
-- flight record, so a reading a pilot put on the flight screen costs nothing once the flight is
-- over; the two link figures of its bottom bar are the exception, with a list of their own
-- (L.STATS_SOURCES).
--
-- Two halves. The readings the flight view draws whatever the slots say:
--
--   esc_status_live, esc_status_live_level   the speed controller's LIVE status, which the
--                                            status bar and the status view read. Declared
--                                            unconditionally: a declaration built from the slots
--                                            alone would leave it unresolved on every radio
--                                            whose pilot has not put it in a tile, and the bar would then say
--                                            nothing for a reason no pilot could ever see.
--   TQly, TPWR                               the transmitter's link quality and power, for the
--                                            TQ bar and the status bar.
--   link_floor                               the sensitivity floor of the air rate, which the
--                                            signal bars measure their headroom against.
--   link_diversity                           whether a second antenna has been seen.
--   *Skp                                     the skipped-frame count, which the suite publishes
--                                            itself (tasks/events/telemetry_bg/drain.lua,
--                                            setTelemetryValue 0xEE02). A bare `Skp` is not
--                                            declared: no current source creates it, and an
--                                            absent name is still a read on every pass.
--
-- And the `source` of each tile a pilot put in one of the slots that get a cell.
--
-- BOTH names of the live pair are declared, and the second one is not redundant even though the
-- host pairs them itself: that pairing runs as a pass over the collected list, so it only sees a
-- declaration collected BEFORE it. If the order of those two steps ever reversed, the level would
-- go undeclared, the severity would arrive as nil, and the status bar would fall back to the
-- arm state on a model with a faulty controller, with nothing going red. Naming it costs a table entry the
-- host would have added anyway, and it turns an ordering assumption into no assumption at all.
--
-- `esc_status` -- the worst reading since the flight controller connected -- is NOT in the first
-- half. It is the ESC Status tile's reading, so it arrives through the slot loop when a
-- pilot selects that tile, and a pilot who has not selected it does not pay for it.
--
-- That is a cost on the HOST, per snapshot, and it is stated rather than hidden: each name is
-- resolved on every snapshot, an absent one is searched again on the host's back-off of 2 s
-- rising to 30 s, and `link_floor` makes the host ask the transmitter module once per link which
-- ExpressLRS generation it runs. A host without `sources` support resolves none of it, and those
-- tiles read "-" while the status bar falls through to the arming reasons and the arm state.
--
-- Duplicates are dropped here rather than left to the host: two slots showing one reading is a
-- thing a pilot can do, and the list is a declaration, not a count.
local ALWAYS_DECLARED = {
  "esc_status_live", "esc_status_live_level",
  "TQly", "TPWR", "link_floor", "link_diversity", "*Skp",
}

function L.sources(state)
  state = state or {}
  local list, seen = {}, {}
  for i = 1, #ALWAYS_DECLARED do
    list[i] = ALWAYS_DECLARED[i]
    seen[ALWAYS_DECLARED[i]] = true
  end
  -- Only the slots the grid size leaves a cell (L.placedSlots): a slot past the last cell is not
  -- drawn, and a reading nothing draws is not worth a resolve on every snapshot.
  local slots = L.placedSlots(state, (gridCells(state)))
  for i = 1, #slots do
    local src = slots[i].source
    if src and not seen[src] then
      seen[src] = true
      list[#list + 1] = src
    end
  end
  return list
end

-- ---------------------------------------------------------------------------
-- the battery panel and the tile grid
-- ---------------------------------------------------------------------------

-- Which of the six slots get a cell: in slot order, skipping the ones set to `none`, and only as
-- many as the grid has cells -- so a slot set to `none` moves the next one up, and a slot past the
-- last cell is not drawn. The one rule the grid and L.sources both apply, so the declaration
-- cannot name a reading the screen does not show.
local function placedSlots(state, cells)
  local cfg = state.themeConfig or {}
  local slots = {}
  for i = 1, L.SLOT_COUNT do
    if #slots >= cells then break end
    local def = SOURCES_BY_ID[cfg["slot" .. i]] or SOURCES_BY_ID[L.DEFAULT_SLOTS[i]]
    if def and def.id ~= "none" then slots[#slots + 1] = def end
  end
  return slots
end
L.placedSlots = placedSlots

-- A button's children are placed against its content area, which starts inside its padding:
-- `pad_button`, PAD_MEDIUM left and right and PAD_TINY above and below, both scaled by the screen
-- class (radio/src/gui/colorlcd/libui/etx_lv_theme.cpp and etx_lv_theme.h, LAYOUT_SCALE), plus
-- the 2 px frame (PAD_BORDER). A Lua button takes no padding parameter, so a drawing built into
-- one is placed that far up and to the left, and lands where the widget zone draws it.
local function layoutScale(v)
  if LCD_W == 800 then return math.floor((v * 11 + 4) / 8) end
  if LCD_W == 320 then return math.floor((v * 8 + 5) / 10) end
  return v
end
local BUTTON_BORDER = 2
L.buttonInset = function() return layoutScale(6) + BUTTON_BORDER, layoutScale(2) + BUTTON_BORDER end

-- A panel drawn by `draw(into, x, y)`, and in full screen on a host with theme views the press
-- that opens `view`. The battery panel is built of rectangles -- the card, the fill bar, the
-- gauge's segments -- and a rectangle over a press takes it; but a rectangle hands a press it takes on to the object it
-- was built INTO (radio/src/gui/colorlcd/libui/window.cpp, Window::onClicked). So there the panel
-- is built as the children of the button, and a tap anywhere on it reaches the button. The widget
-- zone and a host without theme views draw the panel as it always was.
local function pressable(nodes, x, y, w, h, ctx, view, draw)
  if not hasViews(ctx) then
    draw(nodes, x, y)
    return
  end
  local action = ctx.action
  local at = #nodes + 1
  Common.button(nodes, x, y, w, h, C.bg, function() action(view) end)
  local insetX, insetY = L.buttonInset()
  local inner = {}
  draw(inner, -insetX, -insetY)
  nodes[at].children = inner
end

-- The battery card, laid out from the FOOT upwards so the percentage takes whatever height is
-- left: the fill bar at the foot, the cell voltage above it, and the heading at the top -- the
-- word and the cell count on the left, the capacity used on the right.
--
-- The percentage and the fill bar read the one fuel closure the gauge reads (Common.fuelLevel),
-- so the steps the pilot set, the orange of a pack that was not full when it was plugged in and
-- the empty reading of a main pack that is gone are the same here as on the gauge. The cell
-- voltage is the catalogue's own row, with its rules: "-" until the host knows the cell count,
-- the critical colour below the configured minimum or with the main pack gone.
local function batteryCard(nodes, state, x, y, w, h, g)
  Common.card(nodes, x, y, w, h)
  local ipad = math.max(4, math.min(12, math.floor(w * 0.09)))
  local iw = math.max(8, w - 2 * ipad)
  local lblFont, lblH = g.lblFont, g.lblH
  local headY = y + ipad
  local foot = y + h - ipad

  -- The cell count is a render key term, so the heading is a constant of this build.
  local headW = math.floor(iw * 0.55)
  Common.label(nodes, x + ipad, headY, headW, lblH,
    Common.fitLabel(lblFont, T.view_battery .. " " .. tostring(Common.cells(state)) .. "S", headW),
    lblFont, C.label, LEFT)
  Common.label(nodes, x + ipad + headW, headY, iw - headW, lblH,
    Common.getter(Common.field(state, "consumedMah"), function(v)
      if v == nil then return "- " .. T.mah end
      return string.format("%d ", math.floor(v + 0.5)) .. T.mah
    end), lblFont, C.label, RIGHT)

  local level = Common.fuelLevel(state)
  local barH = math.max(6, math.floor(h * 0.06))
  foot = foot - barH
  Common.hbar(nodes, x + ipad, foot, iw, barH,
    function()
      local p = level()
      return p
    end,
    function()
      local _, color = level()
      return color
    end)
  foot = foot - math.max(3, math.floor(h * 0.03))

  -- The cell row: the word on the left, the figure right-aligned, the unit beside it where the
  -- pilot has the units on. The figure's face is fitted to the room right of the word.
  local cellDef = SOURCES_BY_ID.cell_voltage
  local cellLabelW = Common.textWidth(lblFont, T.cell) + 6
  local unit = (setting(state, "units") == "on") and cellDef.unit or ""
  local unitW = (unit ~= "") and (Common.textWidth(lblFont, unit) + 3) or 0
  local cellFont = Common.selectFont(math.max(8, math.floor(h * 0.10)),
    math.max(8, iw - cellLabelW - unitW), cellDef.sample)
  local cellH = Common.measure(cellFont, cellDef.sample)
  foot = foot - cellH
  local cellLabelY = foot + math.floor((cellH - lblH) / 2)
  Common.label(nodes, x + ipad, cellLabelY, cellLabelW, lblH, T.cell, lblFont, C.label, LEFT)
  if unitW > 0 then
    Common.label(nodes, x + ipad + iw - unitW, cellLabelY, unitW, lblH, unit, lblFont, C.tick, RIGHT)
  end
  Common.label(nodes, x + ipad + cellLabelW, foot, iw - cellLabelW - unitW, cellH,
    cellDef.make(state), cellFont, cellDef.color(state), RIGHT)
  foot = foot - 4

  -- The percentage, centred in whatever is left between the heading and the cell row.
  local pctTop = headY + lblH + 4
  local avail = foot - pctTop
  if avail >= 10 then
    local pctFont = Common.selectFont(avail, iw, "100%")
    local pctH = Common.measure(pctFont, "100%")
    Common.label(nodes, x + ipad, pctTop + math.floor((avail - pctH) / 2), iw, pctH,
      Common.getter(function()
        local p = level()
        return p
      end, function(p)
        if p == nil then return "--%" end
        return string.format("%d%%", math.floor(p + 0.5))
      end), pctFont, Common.packColor(state, C.text), CENTER)
  end
end

-- The battery panel down the left, as the pilot chose it -- the card or the segmented gauge --
-- and in full screen on a host with theme views the press that opens the battery view.
function L.leftPanel(nodes, state, x, y, w, h, ctx, g)
  local mode = setting(state, "left")
  pressable(nodes, x, y, w, h, ctx, "openView:grid_battery", function(into, ox, oy)
    if mode == "gauge" then
      Common.fuelGauge(into, state, ox, oy, w, h)
    else
      batteryCard(into, state, ox, oy, w, h, g)
    end
  end)
end

-- A card's outline. In the widget zone, and on a host without theme views, the rounded rectangle;
-- over a press, four lines in the same colour, because a line takes no press where a rectangle
-- would take it. A tile is a press of its own and its neighbours are presses too, so its outline
-- cannot be built into its button the way the battery panel is: the children of a button are drawn
-- up and to the left of it by the button's padding, into the gap between two tiles.
local function cardOutline(nodes, x, y, w, h, asLines)
  if not asLines then
    Common.card(nodes, x, y, w, h)
    return
  end
  local x1, y1 = x + w - 1, y + h - 1
  local edges = {
    { { x, y }, { x1, y } }, { { x, y1 }, { x1, y1 } },
    { { x, y }, { x, y1 } }, { { x1, y }, { x1, y1 } },
  }
  for i = 1, 4 do
    nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0, pts = edges[i], color = C.card, thickness = 1 }
  end
end

-- One tile: the card, the caption at the top with the unit at its right end, and the figure along
-- the foot. A caption wider than its room in a longer language is cut with two dots rather than
-- drawn into the unit; the cut is kept with the zone's other measurements. In full screen, on a
-- host with theme views, the tile is the press that opens the telemetry view -- the tiles are what
-- that page shows more of -- and everything over the press is a label or a line.
local function valueTile(nodes, x, y, w, h, tile, g, ctx)
  local asLines = hasViews(ctx)
  if asLines then
    local action = ctx.action
    tapArea(nodes, x, y, w, h, function() action("openView:grid_telemetry") end)
  end
  cardOutline(nodes, x, y, w, h, asLines)
  local capW = w - 2 * g.hpad
  if tile.unit ~= "" then
    local unitW = Common.textWidth(g.lblFont, tile.unit) + 4
    Common.label(nodes, x + w - g.hpad - unitW, y + g.vpad, unitW, g.lblH, tile.unit, g.lblFont, C.tick, RIGHT)
    capW = math.max(8, capW - unitW - 4)
  end
  Common.label(nodes, x + g.hpad, y + g.vpad, capW, g.lblH, Common.fitLabel(g.lblFont, tile.label, capW),
    g.lblFont, C.label, LEFT)
  Common.label(nodes, x + g.hpad, y + h - g.vpad - g.valH, w - 2 * g.hpad, g.valH, tile.value, g.valFont,
    tile.color or C.text, LEFT)
end

-- The extra tile: the model's picture, top-anchored at its own aspect ratio, or the PID, rate and
-- battery profile numbers side by side. While the host is still waiting for a battery pick on this
-- connection the battery profile's word is drawn in the warn colour; L.renderKey carries `pending`,
-- so the colour follows the prompt.
--
-- In full screen, on a host with theme views, it is the press that opens this theme's own menu --
-- the battery profiles and the tuning surface, which change what the profile numbers show. The
-- picture is then built into that button, against its content area, so a press on it reaches the
-- button whatever the picture does with one.
local function extraTile(nodes, state, x, y, w, h, kind, g, ctx)
  local asLines = hasViews(ctx)
  local at = #nodes + 1
  if asLines then
    local action = ctx.action
    tapArea(nodes, x, y, w, h, function() action("openView:grid_menu") end)
  end
  cardOutline(nodes, x, y, w, h, asLines)
  if kind == "profiles" then
    local pad = 4
    local third = math.floor((w - 2 * pad) / 3)
    local lastW = w - 2 * pad - 2 * third
    local numFont = Common.selectFont(math.max(1, math.min(g.valH, h - g.lblH - 2 * g.vpad)), lastW, "8")
    local numH = Common.measure(numFont, "8")
    local fy = y + math.floor((h - g.lblH - numH) / 2)
    local bp = type(state.batteryPick) == "table" and state.batteryPick or nil
    -- The three words in one face, at most the captions', in which the widest of them fits a
    -- third: the shorter battery profile word where the full one does not fit even the smallest.
    local bpLabel = T.battery_profile
    local widest = T.profile
    if #T.rate > #widest then widest = T.rate end
    if #bpLabel > #widest then widest = bpLabel end
    local capFont = Common.selectFont(g.lblH, lastW, widest, g.lblFont)
    local capH = Common.measure(capFont, widest)
    if Common.textWidth(capFont, bpLabel) > lastW then bpLabel = T.battery_profile_short end
    Common.stacked(nodes, x + pad, fy, third, 0, Common.fitLabel(capFont, T.profile, third),
      Common.getter(Common.field(state, "profile"), Common.integer), capFont, capH, numFont, numH)
    Common.stacked(nodes, x + pad + third, fy, third, 0, Common.fitLabel(capFont, T.rate, third),
      Common.getter(Common.field(state, "rateProfile"), Common.integer), capFont, capH, numFont, numH)
    Common.stacked(nodes, x + pad + 2 * third, fy, lastW, 0, Common.fitLabel(capFont, bpLabel, lastW),
      Common.getter(Common.field(state, "batteryProfile"), Common.integer), capFont, capH, numFont, numH,
      (bp and bp.pending == true) and C.warn or nil)
    return
  end
  local inset = 6
  local iw, ih = math.max(1, w - 2 * inset), math.max(1, h - 2 * inset)
  local path = Common.modelImage(state)
  local imgW, imgH = iw, ih
  local bw, bh = Common.imageSize(path)
  if bw and bh then
    local scale = math.min(iw / bw, ih / bh)
    imgW = math.max(1, math.floor(bw * scale))
    imgH = math.max(1, math.floor(bh * scale))
  end
  local image = { type = "image", x = x + inset + math.floor((iw - imgW) / 2), y = y + inset, w = imgW, h = imgH,
    file = path, fill = false }
  if asLines then
    local insetX, insetY = L.buttonInset()
    image.x, image.y = image.x - x - insetX, image.y - y - insetY
    nodes[at].children = { image }
  else
    nodes[#nodes + 1] = image
  end
end

-- The tile grid: the slots in the cells they are counted into, then the extra tile in the first
-- cell they leave free.
--
-- Every figure shares ONE value face, picked once against the widest numeric sample among the
-- slots that are actually drawn: a row of figures whose faces differ by whichever value happens to
-- be wider reads worse than a row of uniformly smaller ones. A reading that is WORDS -- a governor
-- state, a speed controller's verdict, an air rate -- is not held to it: it takes the largest face
-- up to the shared one in which its own sample fits, so one word tile does not shrink every figure.
local function isFigure(sample)
  return string.find(sample, "^[%d%.%-:]+$") ~= nil
end

function L.tileGrid(nodes, state, x, y, w, h, ctx, lblFont, lblH)
  local cells, cols, rows = gridCells(state)
  local cellW = math.floor((w - (cols - 1) * CARD_GAP) / cols)
  local cellH = math.floor((h - (rows - 1) * CARD_GAP) / rows)
  if cellW < 16 or cellH < lblH + 8 then return end
  local slots = placedSlots(state, cells)
  -- Widest by pixels, not by characters: "-99.9" and "99999" are both five characters, and a
  -- face fitted to the narrower one does not hold the other (a label is not clipped).
  local sample = "8888"
  local sampleW = Common.textWidth(lblFont, sample)
  for i = 1, #slots do
    local s = slots[i].sample
    if isFigure(s) then
      local sw = Common.textWidth(lblFont, s)
      if sw > sampleW then sample, sampleW = s, sw end
    end
  end
  local vpad = math.max(2, math.min(8, math.floor(cellH * 0.07)))
  local hpad = math.max(3, math.min(10, math.floor(cellW * 0.08)))
  local valAvailH = math.max(1, math.min(math.floor(cellH * 0.5), cellH - lblH - 3 * vpad))
  local valFont = Common.selectFont(valAvailH, cellW - 2 * hpad, sample)
  local g = { lblFont = lblFont, lblH = lblH, valFont = valFont, valH = Common.measure(valFont, sample),
    vpad = vpad, hpad = hpad }
  local showUnits = setting(state, "units") == "on"

  for i = 1, #slots do
    local def = slots[i]
    local tile = {
      label = def.label,
      unit = showUnits and (unitOf(def) or "") or "",
      value = def.make(state),
      color = def.color and def.color(state) or nil,
    }
    local tg = g
    if not isFigure(def.sample) then
      local font = Common.selectFont(valAvailH, cellW - 2 * hpad, def.sample, valFont)
      tg = { lblFont = lblFont, lblH = lblH, valFont = font, valH = Common.measure(font, def.sample),
        vpad = vpad, hpad = hpad }
    end
    local cx = x + ((i - 1) % cols) * (cellW + CARD_GAP)
    local cy = y + math.floor((i - 1) / cols) * (cellH + CARD_GAP)
    valueTile(nodes, cx, cy, cellW, cellH, tile, tg, ctx)
  end

  local extra = setting(state, "extra")
  if extra ~= "off" and #slots < cells then
    local cx = x + (#slots % cols) * (cellW + CARD_GAP)
    local cy = y + math.floor(#slots / cols) * (cellH + CARD_GAP)
    extraTile(nodes, state, cx, cy, cellW, cellH, extra, g, ctx)
  end
end

-- ---------------------------------------------------------------------------
-- status bar
-- ---------------------------------------------------------------------------

-- A reading the host resolves only because this theme declared it (L.sources for the flight view,
-- L.STATS_SOURCES for the statistics view): the transmitter module's power and the receiver's
-- skipped-packet count. Nil where nothing answers.
local function derivedNumber(state, name, altName)
  local d = state.derived
  if d == nil then return nil end
  local v = num(d[name])
  if v == nil and altName then v = num(d[altName]) end
  return v
end

local function labelled(label, read, fmt)
  return Common.getter(read, function(v)
    if v == nil then return label .. ": -" end
    return label .. ": " .. string.format(fmt, v)
  end)
end

-- The arming override: while the flight controller names reasons that block arming, the whole
-- bar gives way to "Arming Disabled: <reason>", one reason at a time, two seconds each, in the
-- WARNING colour. The returned function is the visibility the bar's ordinary labels take in the
-- meantime. getTime is the radio's tick counter, not one of the probes a closure may not make.
--
-- Common.label cuts nothing, and "Arming Disabled: " with the longest reason is wider than the
-- bar in a longer language and on a small screen. The texts are a bounded set of constants -- the
-- prefix and the twenty-six reason names of the package's language -- so each one is fitted to
-- the bar HERE, at build time, through Common.fitLabel, whose answers are kept with the zone's
-- other measurements. The closure below only looks the fitted text up and makes no firmware call.
--
-- The fitted texts depend on nothing but the face and the width, so the set of the last build
-- is kept and handed to the next one that asks for the same pair. A rebuild in the same zone
-- then joins and looks up none of the twenty-six texts again.
local armingFit = { font = nil, w = nil, texts = nil }

local function armingTexts(font, textW)
  if armingFit.texts ~= nil and armingFit.font == font and armingFit.w == textW then
    return armingFit.texts
  end
  local fitted = {}
  local names = Common.armFlagNames()
  for i = 1, #names do
    local name = names[i]
    if name ~= nil and fitted[name] == nil then
      fitted[name] = Common.fitLabel(font, T.arming_disabled .. name, textW)
    end
  end
  armingFit.font, armingFit.w, armingFit.texts = font, textW, fitted
  return fitted
end

local function armingOverride(nodes, state, x, y, w, fontH, font)
  local list = Common.armDisableList(state)
  local textW = w - 2 * CARD_PAD
  local fitted = armingTexts(font, textW)
  local index, since, lastList, lastText, lastName = 1, nil, nil, "", nil
  -- Whether the bar's other texts stand: worked out by this label, which EdgeTX asks ahead of them in each frame.
  local clear = true
  Common.label(nodes, x + CARD_PAD, y, textW, fontH, function()
    local l = list()
    clear = l == nil
    if l == nil then
      since, lastList = nil, nil
      return ""
    end
    local now = getTime()
    if l ~= lastList then
      lastList, index, since = l, 1, now
    elseif now - since >= 200 then
      index, since = (index % #l) + 1, now
    end
    local name = l[index]
    if name ~= lastName then
      lastName = name
      lastText = fitted[name] or (T.arming_disabled .. tostring(name))
    end
    return lastText
  end, font, C.warning, LEFT)
  return function() return clear end
end

-- What the middle of the flight view's bar says, and in which colour, as ONE closure the text node
-- and the colour node both ask. The arm state, unless something outranks it:
--
--   main power lost      over everything: the board answers on its BEC and nothing else on the
--                        screen looks wrong.
--   speed controller     its LIVE verdict where it reports a warning or a fault, in that level's
--                        colour, while a flight controller answers. "OK" is not worth the arm
--                        state's place, and a fault the controller has cleared is not shown --
--                        the ESC Status tile keeps the record (L.SOURCES).
--   arm state            ARMED / DISARMED in the colours the pilot chose, "No FC connected"
--                        muted.
--
-- The arming reasons are not here: while any are named the whole bar gives way to them
-- (armingOverride). `capChars` is the number of characters the caller measured the middle to
-- hold; the cut is made once per change of the text, never per frame.
local function stateCell(state, capChars)
  local armedText, armedColor = Common.armedText(state), Common.armedColor(state)
  local lastRaw, lastCut = nil, ""
  local function fit(raw)
    if #raw <= capChars then return raw end
    if raw ~= lastRaw then
      lastRaw = raw
      lastCut = Common.cutUtf8(raw, capChars - 1) .. "."
    end
    return lastCut
  end
  return function()
    if state.mainPowerLost == true then return fit(T.main_power_lost), C.crit end
    if state.rfConnected == true then
      local derived = state.derived
      local level = derived and derived.esc_status_live_level or nil
      local esc = derived and derived.esc_status_live or nil
      if type(esc) == "string" and esc ~= "" and type(level) == "number" and level >= 2 then
        if level >= 3 then return fit(esc), C.crit end
        return fit(esc), C.warn
      end
    end
    return armedText(), armedColor()
  end
end

-- The flight view's bar: "Model: <name>" in the left 46 %, the state centred on the whole bar
-- (stateCell), the transmitter power right-aligned in the next 24 % and the skipped-packet count
-- in the last 16 %. In full screen, on a host with theme views, the bar is the tap that opens the
-- status view, which says more about all of it; drawn first, so everything on the bar lies over it.
function L.statusBar(nodes, state, x, y, w, h, font, fontH, ctx)
  local textY = y + math.floor((h - fontH) / 2)
  if hasViews(ctx) then
    local action = ctx.action
    tapArea(nodes, x, y, w, h, function() action("openView:grid_status") end)
  end
  local shown = armingOverride(nodes, state, x, textY, w, fontH, font)
  local modelW = math.floor(w * 0.46)
  local skpW = math.floor(w * 0.16)
  local tpwrW = math.floor(w * 0.24)
  local name = Common.modelName(state)
  local last, text = nil, nil
  local nodesBefore = #nodes
  Common.label(nodes, x + CARD_PAD, textY, math.max(1, modelW - 2 * CARD_PAD), fontH, function()
    local n = name()
    if n ~= last then last, text = n, T.model_prefix .. n end
    return text
  end, font, C.text, LEFT)
  -- The middle is held to the middle 40 % of the bar, the room a short model name leaves it,
  -- measured against a word of ordinary capitals: the speed controller's verdicts are capitals.
  local CAPS_SAMPLE = "BOOTGRACE"
  local capChars = math.max(6, math.floor(math.floor(w * 0.40) * #CAPS_SAMPLE
    / math.max(1, Common.textWidth(font, CAPS_SAMPLE))))
  local cell = stateCell(state, capChars)
  Common.label(nodes, x, textY, w, fontH,
    function()
      local said = cell()
      return said
    end, font,
    function()
      local _, color = cell()
      return color
    end, CENTER)
  if setting(state, "tpwr") == "on" then
    Common.label(nodes, x + w - skpW - tpwrW, textY, tpwrW, fontH,
      labelled(T.tpwr, function() return derivedNumber(state, "TPWR") end, "%dmW"),
      font, C.text, RIGHT)
  end
  Common.label(nodes, x + w - skpW, textY, skpW - CARD_PAD, fontH,
    labelled(T.skp, function() return derivedNumber(state, "*Skp") end, "%d"),
    font, C.text, RIGHT)
  for i = nodesBefore + 1, #nodes do nodes[i].visible = shown end
end

-- The readings the statistics view's bar takes from the host's snapshot, which holds only what
-- the phase module standing names: postflight.lua hands the host this list. While the flight
-- controller still answers, the two cells follow the link. Once it stops, the host rebuilds the
-- snapshot only on a theme load (widgets/dashboard/runtime.lua, `isPostflightOffline`,
-- reloadActiveTheme), so they keep the reading taken last: the last one the link delivered, or
-- what the radio still holds for the sensor where the statistics view loaded after the link had
-- gone.
L.STATS_SOURCES = { "TPWR", "*Skp" }

-- The statistics view's bar, four link and board figures in four equal cells: the transmitter
-- power, the least link quality, the hottest the flight controller got, and the skipped packets.
-- The host keeps no record of the power, so that cell is the reading the link delivered last,
-- under the flight view's label rather than one marked as a maximum. The power and the skipped
-- packets are the snapshot's (L.STATS_SOURCES above).
function L.statsStatusBar(nodes, state, x, y, w, h, font, fontH, lastStat)
  local textY = y + math.floor((h - fontH) / 2)
  local shown = armingOverride(nodes, state, x, textY, w, fontH, font)
  local item = math.floor(w / 4)
  local k, offset, unit = conversion(CELSIUS)
  local nodesBefore = #nodes
  Common.label(nodes, x, textY, item, fontH,
    labelled(T.tpwr_stat, function() return derivedNumber(state, "TPWR") end, "%dmW"),
    font, C.text, CENTER)
  Common.label(nodes, x + item, textY, item, fontH,
    labelled(T.rqly_min, function() return num(lastStat(state, "minLq", "lastMinLq")) end, "%d%%"),
    font, C.text, CENTER)
  Common.label(nodes, x + 2 * item, textY, item, fontH,
    labelled(T.mcu_max, function()
      local v = num(lastStat(state, "maxMcuTemp", "lastFlightMaxMcuTemp"))
      return v and v * (k or 1) + (offset or 0)
    end, "%.0f°" .. (unit or "C")),
    font, C.text, CENTER)
  Common.label(nodes, x + 3 * item, textY, w - 3 * item, fontH,
    labelled(T.skp, function() return derivedNumber(state, "*Skp") end, "%d"),
    font, C.text, CENTER)
  for i = nodesBefore + 1, #nodes do nodes[i].visible = shown end
end

-- ---------------------------------------------------------------------------
-- the flight view
-- ---------------------------------------------------------------------------

-- Four zones: the top bar, the battery panel down the left, the tile grid beside it, the status
-- bar at the foot. The battery panel takes the share of the content width the pilot chose, and
-- never so much that the grid is left less than 40 px -- in a narrow widget zone an uncapped share
-- would give the grid a negative width. With the panel off the grid takes the whole width, and
-- with the status bar off the whole height below the top bar.
--
-- Both bars are 7.5 % of the height (at least 18 px), their boxes two pixels shorter, and
-- nothing is reserved for controls: the two controls this theme draws sit inside the top bar.
-- The captions of the tiles and the battery card follow the SCREEN, not the cell, so every
-- caption on the panel is set in one face.
function L.buildFlight(zone, state, ctx)
  local nodes = {}
  local x0, y0, w, h = zone.x or 0, zone.y or 0, zone.w or 0, zone.h or 0
  if w <= 0 or h <= 0 then return nodes end
  -- The scheme FIRST, before a single node is appended: every colour below, in a node and in
  -- a closure alike, is then the one the pilot chose. It is a build-time reading and needs no
  -- term in the render key -- the host reloads the theme when its preferences change.
  Common.applyScheme((state.themeConfig or {}).scheme)
  Common.applyFrames(state.themeConfig)
  Common.beginBuild(zone)
  L.bindKeys(state, ctx)

  local barH = math.max(18, math.floor(h * 0.075))
  local boxH = math.max(1, barH - 2)
  local font = Common.selectFont(boxH, nil, "Total Time")
  local fontH = Common.measure(font, "Total Time")
  local lblFont = Common.selectFont(math.max(1, math.floor(h * 0.045)), nil, "Ag")
  local lblH = Common.measure(lblFont, "Ag")

  local showStatus = setting(state, "status_bar") == "on"
  local contentW = w - 2 * OUTER_PAD
  local yContent = y0 + OUTER_PAD + barH + CARD_GAP
  local statusH = showStatus and (barH + CARD_GAP) or 0
  local contentH = h - 2 * OUTER_PAD - barH - CARD_GAP - statusH

  local leftW = 0
  if setting(state, "left") ~= "off" then
    leftW = math.floor(contentW * LEFT_WIDTH_PCT[setting(state, "left_width")] / 100)
    if leftW > contentW - 40 then leftW = math.max(0, contentW - 40) end
  end
  local gx = x0 + OUTER_PAD
  local rx = (leftW > 0) and (gx + leftW + CARD_GAP) or gx
  local rw = contentW - (rx - gx)

  Common.rect(nodes, x0, y0, w, h, C.bg, true)
  L.topBar(nodes, state, x0, y0 + OUTER_PAD, w - 4, boxH, font, fontH, ctx)

  if leftW > 0 and contentH > 0 then
    L.leftPanel(nodes, state, gx, yContent, leftW, contentH, ctx, { lblFont = lblFont, lblH = lblH })
  end
  if rw > 0 and contentH > 0 then
    L.tileGrid(nodes, state, rx, yContent, rw, contentH, ctx, lblFont, lblH)
  end

  if showStatus then
    L.statusBar(nodes, state, x0, yContent + contentH + CARD_GAP, w - 4, boxH, font, fontH, ctx)
  end
  return nodes
end

-- ---------------------------------------------------------------------------
-- the statistics view
-- ---------------------------------------------------------------------------

-- The statistics view: the clock and the radio battery across the top, the model and its totals
-- over a table of what the flight reached -- the reading now, the least and the most of every
-- row -- then one line with the flight time and the capacity used, and the status bar at the
-- foot.
--
-- The flight record's `last` bucket is read directly. The host's flat aliases over `state`
-- (`lastFlightMaxRpm`, `lastMinVoltage`, ...) are a metatable it installs for USER themes only:
-- widgets/dashboard/runtime.lua skips them when the theme path is `system/`, and a shipped theme
-- is installed as one. The flat name stays as the fallback for a host that publishes the record
-- under it.
local function lastStat(state, key, flatName)
  local flight = state.flight
  local last = type(flight) == "table" and flight.last or nil
  local v = nil
  if type(last) == "table" then v = last[key] end
  if v == nil then v = state[flatName] end
  return v
end

-- One record key as a reader for the per-frame sweep: lastStat's lookup written out, with both
-- names joined once here rather than on every call, and the number test folded in.
local function statReader(state, key, flatName)
  return function()
    local flight = state.flight
    local last = type(flight) == "table" and flight.last or nil
    local v = nil
    if type(last) == "table" then v = last[key] end
    if v == nil then v = state[flatName] end
    if type(v) ~= "number" then return nil end
    return v
  end
end

-- A reading printed at `places` decimals, formatted once per change at that precision.
local scaled = Common.scaledGetter

-- One row of the table from one record key: the live reading and the record's two extremes of
-- it. The "Latest" column is the state field the flight view reads. Once the flight controller
-- has stopped answering, the host stops reading telemetry into `state` for the rest of the
-- session (runtime.lua, `isPostflightOffline`), so that column then holds the last reading the
-- link delivered.
-- `def` names the unit of a reading that may be drawn in another one (conversion).
local function recordRow(state, label, sample, field, key, places, def)
  local k, offset
  if def then k, offset = conversion(def) end
  local function shown(read)
    if not k then return scaled(read, places) end
    return scaled(function()
      local v = num(read())
      return v and v * k + offset
    end, places)
  end
  return {
    label = label, sample = sample,
    latest = shown(Common.field(state, field)),
    min = shown(statReader(state, "min" .. key, "lastFlightMin" .. key)),
    max = shown(statReader(state, "max" .. key, "lastFlightMax" .. key)),
  }
end

local function statsRows(state)
  local cfg = state.themeConfig or {}

  -- The voltage row is per CELL, with the cell count in the label. The label, the Min and the Max
  -- belong to the flight that ended, so they take the count of the pack it was flown on where the
  -- host took one at the disarm (Common.flownCells); the Latest column is the live reading and
  -- takes the live count, which follows a pack plugged in after the landing. This view is built
  -- after the disarm, and the flown count changes only on an arm or a disarm edge, both of which
  -- rebuild it; the live count is a render key term. So both can be constants of this build.
  local liveCells = Common.cells(state)
  local cells = Common.flownCells(state) or liveCells
  local function perCell(v, n)
    v = num(v)
    if v == nil or v <= 0 then return nil end
    return v / n
  end
  local vMin = num(tonumber(cfg.v_min))
  local cellMinColor = C.text
  if vMin ~= nil then
    -- The least the pack reached against the theme's own minimum, the bound the gauge and the
    -- flight view's cell row are drawn against. Without a minimum on file there is nothing to
    -- compare with and the figure carries no closure at all.
    -- The flown pack's least reached is compared per cell, against the minimum per cell of the
    -- count the host worked `v_min` out for (`_boundsCells`, widgets/dashboard/runtime.lua,
    -- updateVoltageThemeConfig): that count follows the live pack, so after a pack of another
    -- count is plugged in the two are still compared cell for cell. A `v_min` without such a
    -- count is a pack voltage of the pilot's own and is compared as it is. Either way the answer
    -- is the one before this change while both counts agree.
    local boundCells = tonumber(cfg._boundsCells)
    local cellMinBound = (boundCells and boundCells > 0) and (vMin / boundCells) or nil
    cellMinColor = function()
      local raw = lastStat(state, "minVoltage", "lastMinVoltage")
      if cellMinBound == nil then
        raw = num(raw)
        if raw ~= nil and raw > 0 and raw < vMin then return C.crit end
        return C.text
      end
      local v = perCell(raw, cells)
      if v ~= nil and v < cellMinBound then return C.crit end
      return C.text
    end
  end
  local voltage = {
    label = T.cell_voltage .. " (" .. tostring(cells) .. "S)", sample = "4.20",
    latest = scaled(function() return perCell(state.voltage, liveCells) end, 2),
    min = scaled(function() return perCell(lastStat(state, "minVoltage", "lastMinVoltage"), cells) end, 2),
    max = scaled(function() return perCell(lastStat(state, "maxVoltage", "lastFlightMaxVoltage"), cells) end, 2),
    -- The flight view's own cell-row colour, so the two screens cannot disagree about the pack.
    latestColor = SOURCES_BY_ID.cell_voltage.color(state),
    minColor = cellMinColor,
  }

  -- The headspeed band per PID profile, three FIXED rows: a pilot flies a profile per flying
  -- style, and a row that stays where it is reads at a glance where one that comes and goes with
  -- the flight does not. A profile that was not flown reads `-`. The live headspeed stands only
  -- on the row of the profile the board is on now.
  local function headspeed(p)
    local key = "RpmP" .. p
    return {
      label = T.headspeed_profile .. p, sample = "8888",
      latest = scaled(function()
        local cur = num(state.profile)
        if cur == nil or math.floor(cur) ~= p then return nil end
        return num(state.rpm)
      end, 0),
      min = scaled(statReader(state, "min" .. key, "lastFlightMin" .. key), 0),
      max = scaled(statReader(state, "max" .. key, "lastFlightMax" .. key), 0),
    }
  end

  -- How often the pack went at or below the flight controller's OWN minimum cell voltage and
  -- came back: the count where the reading stands, the deepest per-cell voltage in the Min
  -- column, and both in the alarm colour once a single episode is counted. `-` for none -- the
  -- count is the flight's and not a live reading, so there is no Max.
  local function sagCount() return num(lastStat(state, "sagCount", "lastFlightSagCount")) end
  local sags = {
    label = T.sags, sample = "4.20",
    latest = Common.getter(sagCount, function(n)
      if n == nil or n <= 0 then return "-" end
      return string.format("%dx", math.floor(n + 0.5))
    end),
    min = scaled(function()
      local n = sagCount()
      if n == nil or n <= 0 then return nil end
      return num(lastStat(state, "minSagCellVoltage", "lastMinSagCellVoltage"))
    end, 2),
    max = "-",
  }
  sags.latestColor = function()
    if (sagCount() or 0) > 0 then return C.crit end
    return C.text
  end
  sags.minColor = sags.latestColor

  return {
    voltage,
    headspeed(1), headspeed(2), headspeed(3),
    recordRow(state, T.current, "888.8", "current", "Current", 1),
    recordRow(state, T.esc_temp, "120.0", "escTemp", "EscTemp", 1, CELSIUS),
    recordRow(state, T.bec_voltage, "88.88", "bec_voltage", "BecVoltage", 2),
    sags,
  }
end

-- What the header row says about the link: armed, disarmed, or gone. Gone is the one case in the
-- warning colour, because it is the one in which nothing on this screen will change any more.
local function connectionText(state)
  return function()
    if state.flightMode == "offline" then return T.state_offline end
    if state.armed then return T.state_armed end
    return T.state_disarmed
  end
end

local function connectionColor(state)
  return function()
    if state.flightMode == "offline" then return C.warn end
    if state.armed then return (Common.armColors(state)) end
    return C.text
  end
end

-- The line under the table: the flight time and the capacity it used, with the least the fuel
-- reading reached beside it. The capacity is the record's maximum rather than the live reading,
-- because the live one reads 0 on a link that dropped just before the disarm edge.
local function infoLine(state)
  local lastSecs, lastMah, lastFuel, text = nil, nil, nil, nil
  return function()
    local secs = num(state.lastFlightSeconds)
    local mah = num(lastStat(state, "maxConsumedMah", "lastFlightMaxConsumedMah")) or num(state.consumedMah)
    local fuel = num(lastStat(state, "minFuel", "lastFlightMinFuel"))
    if text ~= nil and secs == lastSecs and mah == lastMah and fuel == lastFuel then return text end
    lastSecs, lastMah, lastFuel = secs, mah, fuel
    local used = "-"
    if mah ~= nil then
      used = string.format("%d", math.floor(mah + 0.5))
      if fuel ~= nil then used = used .. string.format(" (%d%%)", math.floor(fuel + 0.5)) end
    end
    text = T.flight_time .. "  " .. Common.duration(secs) .. "        " .. T.mah_used .. "  " .. used
    return text
  end
end

function L.buildStats(zone, state, ctx)
  local nodes = {}
  local x0, y0, w, h = zone.x or 0, zone.y or 0, zone.w or 0, zone.h or 0
  if w <= 0 or h <= 0 then return nodes end
  Common.applyScheme((state.themeConfig or {}).scheme)
  Common.applyFrames(state.themeConfig)
  Common.beginBuild(zone)
  L.bindKeys(state, ctx)

  -- The bars as the flight view has them, so the two screens share their top and their foot
  -- (see L.buildFlight); the status bar follows the same setting, and without it the table takes
  -- its height. The table and the line beneath it are set in the same face.
  local barH = math.max(18, math.floor(h * 0.075))
  local boxH = math.max(1, barH - 2)
  local font = Common.selectFont(boxH, nil, "Total Time")
  local fontH = Common.measure(font, "Total Time")
  local textFont, textH = font, fontH

  local contentW = w - 2 * OUTER_PAD
  local xContent = x0 + OUTER_PAD
  local yContent = y0 + OUTER_PAD + barH + CARD_GAP
  local showStatus = setting(state, "status_bar") == "on"
  local yStatus = showStatus and (y0 + h - OUTER_PAD - barH) or (y0 + h - OUTER_PAD + CARD_GAP)
  local infoH = textH + 6
  local yInfo = yStatus - CARD_GAP - infoH
  local tableH = math.max(1, yInfo - CARD_GAP - yContent)

  Common.rect(nodes, x0, y0, w, h, C.bg, true)
  L.topBar(nodes, state, x0, y0 + OUTER_PAD, w - 4, boxH, font, fontH, ctx, false)
  Common.hline(nodes, xContent, yContent - 1, contentW)

  -- The table: a label column of about a third, and three equal value columns in what is left.
  local innerW = contentW - 2 * CARD_PAD
  local labelW = math.floor(innerW * 0.31)
  local colW = math.floor((innerW - labelW) / 3)
  local lastColW = innerW - labelW - 2 * colW
  local colX = xContent + CARD_PAD + labelW

  local rows = statsRows(state)
  local topRowH = math.max(textH + 4, math.floor(tableH * 0.15))
  local headerRowH = math.max(textH + 2, math.floor(tableH * 0.12))
  local headerGap = math.max(3, math.floor(tableH * 0.02))
  local rowH = math.max(1, math.floor((tableH - topRowH - headerGap - headerRowH) / #rows))
  local usedH = topRowH + headerGap + headerRowH + rowH * #rows
  local yTop = yContent + math.max(0, math.floor((tableH - usedH) / 2))
  local yHeader = yTop + topRowH + headerGap
  local yRows = yHeader + headerRowH

  -- The top row: the model large on the left, the flight controller's totals on the right as
  -- label and figure pairs, with two caps -- the totals at most MIDSIZE, the model at most
  -- DBLSIZE.
  local totalLabel = T.total_flight_time .. ":"
  local flightsLabel = T.flights .. ":"
  local pairGap, itemGap = 8, 3
  local totalLabelW = Common.textWidth(textFont, totalLabel)
  local flightsLabelW = Common.textWidth(textFont, flightsLabel)
  local metaFixedW = totalLabelW + flightsLabelW + pairGap + 2 * itemGap
  local metaValueW = math.max(1, math.floor((innerW - metaFixedW) / 2))
  local metaFont = Common.selectFont(topRowH - 2, metaValueW, "999:59:59", MIDSIZE)
  local metaH = Common.measure(metaFont, "999:59:59")
  local totalValueW = Common.textWidth(metaFont, "999:59:59")
  local flightsValueW = Common.textWidth(metaFont, "9999")
  local clusterW = totalLabelW + itemGap + totalValueW + pairGap + flightsLabelW + itemGap + flightsValueW
  local metaX = math.max(xContent + CARD_PAD, xContent + contentW - CARD_PAD - clusterW)
  local modelW = math.max(1, metaX - (xContent + CARD_PAD) - 8)
  -- The name is sized against ITSELF: a sample long enough for any name would put a short name
  -- in the smallest face on a small screen, beside totals sized for their own room. The flight
  -- record is final by the time this view is built, and so is the model it belongs to.
  local derived = state.derived
  local name = derived and (derived.model_name or derived.edgetx_model_name)
  if type(name) ~= "string" or name == "" then name = T.model_fallback end
  local modelFont = Common.fitFont(topRowH - 2, modelW, name, DBLSIZE)
  local modelH = Common.measure(modelFont, T.model_fallback)
  local rowMid = yTop + math.floor(topRowH / 2)

  Common.label(nodes, xContent + CARD_PAD, rowMid - math.floor(modelH / 2), modelW, modelH,
    Common.modelName(state), modelFont, C.text, LEFT)
  local lx = metaX
  Common.label(nodes, lx, rowMid - math.floor(textH / 2), totalLabelW, textH, totalLabel, textFont, C.label, LEFT)
  lx = lx + totalLabelW + itemGap
  Common.label(nodes, lx, rowMid - math.floor(metaH / 2), totalValueW, metaH,
    Common.getter(Common.field(state, "totalFlightSeconds"), Common.longDuration), metaFont, C.text, LEFT)
  lx = lx + totalValueW + pairGap
  Common.label(nodes, lx, rowMid - math.floor(textH / 2), flightsLabelW, textH, flightsLabel, textFont, C.label, LEFT)
  lx = lx + flightsLabelW + itemGap
  Common.label(nodes, lx, rowMid - math.floor(metaH / 2), flightsValueW, metaH,
    Common.getter(Common.field(state, "flights"), Common.integer), metaFont, C.text, LEFT)

  -- The header row: the link's state over the label column, the three column names over theirs.
  local headerY = yHeader + math.floor((headerRowH - textH) / 2)
  Common.label(nodes, xContent + CARD_PAD, headerY, labelW - CARD_PAD, textH,
    connectionText(state), textFont, connectionColor(state), LEFT)
  Common.label(nodes, colX, headerY, colW, textH, T.latest, textFont, C.label, CENTER)
  Common.label(nodes, colX + colW, headerY, colW, textH, T.min, textFont, C.label, CENTER)
  Common.label(nodes, colX + 2 * colW, headerY, lastColW, textH, T.max, textFont, C.label, CENTER)
  Common.hline(nodes, xContent + CARD_PAD, yRows, innerW)

  -- The row labels share one face, which must also fit the row: eight rows on a 480x272 screen
  -- are shorter than the text above them. The sample is the widest label, at a two-digit count.
  local rowLabelSample = T.cell_voltage .. " (12S)"
  local rowLabelFont = Common.selectFont(math.min(textH, rowH - 2), labelW - CARD_PAD, rowLabelSample)
  local rowLabelH = Common.measure(rowLabelFont, rowLabelSample)

  -- Each row picks its own value font against its own widest sample.
  for i = 1, #rows do
    local row = rows[i]
    local rowY = yRows + (i - 1) * rowH
    local valueFont = Common.selectFont(rowH - 2, colW, row.sample)
    local valueH = Common.measure(valueFont, row.sample)
    local valueY = rowY + math.floor((rowH - valueH) / 2)
    Common.label(nodes, xContent + CARD_PAD, rowY + math.floor((rowH - rowLabelH) / 2), labelW - CARD_PAD, rowLabelH,
      row.label, rowLabelFont, C.label, LEFT)
    Common.label(nodes, colX, valueY, colW, valueH, row.latest, valueFont, row.latestColor or C.text, CENTER)
    Common.label(nodes, colX + colW, valueY, colW, valueH, row.min, valueFont, row.minColor or C.text, CENTER)
    Common.label(nodes, colX + 2 * colW, valueY, lastColW, valueH, row.max, valueFont, C.text, CENTER)
    if i < #rows then
      Common.hline(nodes, xContent + CARD_PAD, rowY + rowH, innerW)
    end
  end

  Common.hline(nodes, xContent, yInfo - 1, contentW)
  Common.label(nodes, xContent, yInfo + 3, contentW, textH, infoLine(state), textFont, C.text, CENTER)
  -- The statistics bar. That the flight controller has stopped answering is said by the table's
  -- header row ("Disconnected"), which reads the phase per frame.
  if showStatus then
    Common.hline(nodes, xContent, yStatus - 1, contentW)
    L.statsStatusBar(nodes, state, x0, yStatus, w - 4, boxH, font, fontH, lastStat)
  end
  return nodes
end

-- ---------------------------------------------------------------------------
-- rebuild key
-- ---------------------------------------------------------------------------

-- The radio battery's key term, in 0.2 V steps with a dead band. A plain rounding flips
-- between two steps for as long as the reading sits on their boundary -- a radio battery
-- reads with a few hundredths of jitter -- and every flip is a full rebuild of the tree,
-- in flight as much as on the ground. So the step only moves once the reading is more than
-- 0.15 V from the centre of the step it is on: 0.05 V past the boundary, never on it.
-- Module state, one number, shared by both views: the key is one key.
local txStep = nil

local function txBatteryStep()
  local v = L.txVoltage()
  if v == nil then
    txStep = nil
    return 0
  end
  if txStep == nil or math.abs(v - txStep / 5) > 0.15 then
    txStep = math.floor(v * 5 + 0.5)
  end
  return txStep
end

-- Everything that moves is a reactive closure, so the tree only has to be rebuilt when its
-- geometry or one of the build-time readings changes: the zone, the cell count the gauge
-- figures are sized from, the model picture, and the TX battery the pill was painted from.
-- Without a key of its own a free-form theme is built once and never again, and a model
-- change would leave the previous picture up. A slot change needs no term here: the
-- preference watcher reloads the theme and clears `built` itself. The phase in the key is the
-- one the file was loaded for: the start of a flight loads nothing (`inflightStays`), so the
-- screen of the ground and of the flight have one key.
--
-- The battery pick's `pending` is a build-time reading for the same reason: the B-Profile
-- label's colour is a constant of the build, so without the term the warn colour would never
-- clear. The picked pack is not a term: nothing drawn depends on it.
--
-- This runs every 0.5 s inside the host's STATE pass: one sensor read, no probe of the card or
-- the settings. The key is one `..` expression, so no list is built to be joined. What a call
-- still allocates is the key itself: Lua 5.3 makes a new string for every key over 40 bytes,
-- and the model picture's path (the suite logo's when there is no picture) puts it over. What a
-- build reads beyond this (the radio's battery range, the image on the card) is read at build
-- time and is not a term.
function L.renderKey(zone, state)
  local derived = state and state.derived or nil
  local bp = state and type(state.batteryPick) == "table" and state.batteryPick or nil
  return "grid"
    .. "|" .. tostring(zone and zone.w or 0)
    .. "|" .. tostring(zone and zone.h or 0)
    .. "|" .. tostring(Common.cells(state or {}))
    -- The picture the host resolved -- which follows the craft name and the cell count as well
    -- as the EdgeTX bitmap -- and whether a second antenna has been seen, which adds a bar.
    .. "|" .. tostring(derived and derived.model_image or "")
    .. "|" .. (L.diversity(state) and "div" or "")
    -- The phase, and it is `themePhase` rather than `flightMode` on purpose.
    --
    -- A host that knows the two refinement phases puts the widget into `armed` on the arm edge
    -- and into `offline` when the flight controller stops answering. Neither has a module of
    -- this theme's (see init.lua): `armed` draws the preflight module and `offline` the
    -- postflight one, and the host does not reload anything for that. `themePhase` is the phase
    -- whose MODULE is on screen AFTER that fallback, so it does not move for either of them --
    -- which is exactly right, because the screen the fallback lands on is the screen already
    -- standing. Keyed on `flightMode` instead, this theme would tear its whole flight view down
    -- and build the identical one again on every single arm edge.
    --
    -- Neither is drawn differently by a rebuild: the statistics view says "Disconnected" from a
    -- per-frame closure, so `offline` needs no flag of its own here.
    --
    -- `flightMode` is the fallback for a host that publishes no `themePhase`: there the two
    -- refinement phases do not exist either, so the term is what it always was.
    .. "|" .. tostring(state and (state.themePhase or state.flightMode) or "")
    .. "|" .. tostring(txBatteryStep())
    .. "|" .. tostring(bp and bp.pending or false)
end

if type(_G) == "table" then _G.__rfsuiteThemeGridLayoutModule = L end

return L
