-- What this theme draws with: the helpers it shares with the other two themes and the full screen views
-- (theme_views/helpers.lua), and the texts, palettes and drawing of its own.
--
-- The theme is free-form: flight.lua and postflight.lua export a build(zone, state) that
-- returns the LVGL node list itself instead of a layout/boxes grid, which is the branch
-- widgets/dashboard/runtime.lua takes where it tests type(self.theme.build) == "function".
-- Everything below therefore appends nodes with absolute coordinates to one flat list -- no
-- nesting, so no node's position depends on a parent's.
--
-- Three cost classes, and every helper here belongs to exactly one of them:
--
--   build  runs once per rebuild, in a JOB pass of its own together with the host's MSP pump
--          quantum and the FIRST reactive sweep of the new tree. Geometry, font selection and
--          every firmware probe (lcd.sizeText, getValue, io.open) happen here, never in a
--          closure; the render key repeats only the one read it needs. A rebuild is triggered
--          by the render key alone, so the build's cost is paid exactly as often as the key
--          moves.
--   sweep  the function fields handed to lvgl.build (text, color, size) run in the firmware's
--          reactive sweep, per frame and outside the widget's own pcall. They read `state` and
--          nothing else, they probe nothing, and they format one string per value change --
--          M.getter is the shape, and a closure that is not a getter still keeps to the rule.
--   key    the render key runs every 0.5 s inside the host's STATE pass, the pass that is
--          already the most expensive one the widget has. It reads what the build read, and
--          nothing that a closure could read instead.

if type(_G) == "table" and type(_G.__rfsuiteThemeDeckCommonModule) == "table" then
  return _G.__rfsuiteThemeDeckCommonModule
end

-- What this theme shares with the other two and with the full screen views: a table of its own, which this file completes
-- with the texts, the palettes and the drawing of this theme alone.
local M = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/helpers.lua",
  _G.rfsuite.loadMode or "bt"))()
local rgb, num = M.rgb, M.num

-- The shipped default theme's helper is deliberately NOT loaded here. It would supply the
-- cell-count estimate and the duration format, and it costs a whole module -- its own i18n
-- machinery included -- executed in the STATE pass that reloads the theme, which is the pass
-- the connect chain runs in. The two functions are restated, to the letter of the shipped ones: the
-- cell count in theme_views/helpers.lua, the duration below.

-- ---------------------------------------------------------------------------
-- labels
-- ---------------------------------------------------------------------------

-- Every fixed string the panels draw, in one table, so a panel names a string and never spells
-- it. The words are translation markers in the suite's own translation files, which the
-- packager resolves into each locale's build; the firmware's identifiers, the units and the
-- sensor names beside them are not words and stand as they are. The source catalogue in
-- layout.lua keeps its own labels because the configure page lists them as options, and those
-- two must stay one list.
--
-- Where the suite already names the same thing in the same case, its key is used rather than a
-- second one: the flight-log viewer's column names, the flight statistics' total, the audio
-- events' governor states, the status page's arming-disable reasons.
local T = M.T
T.flights = "@i18n(widgets.dashboard.urban_flights)@"
T.total_time = "@i18n(widgets.dashboard.urban_total_time)@"
T.battery_profile = "@i18n(widgets.dashboard.urban_battery_profile)@"
-- The shorter word where the full one does not fit the narrow third column.
T.battery_profile_short = "@i18n(widgets.dashboard.urban_battery_profile_short)@"
T.skp = "Skp"
T.arming_disabled = "@i18n(widgets.dashboard.urban_arming_disabled)@: "
-- The statistics view's status bar: the flight's extremes of the link, each marked with the
-- direction of the extreme, `-` the least and `+` the most.
T.tpwr_stat = "TPWR"
T.rqly_min = "RQly-"
T.mcu_max = "Tmcu+"
-- The statistics view: its table rows, the three column heads, the link's state over the
-- label column, and the totals and the line beneath the table.
T.flight_time = "@i18n(app.pages.logs.flight_duration)@"
T.total_flight_time = "@i18n(app.pages.setup_stats.totalflighttime)@"
T.mah_used = "@i18n(widgets.dashboard.urban_mah_used)@"
T.current = "@i18n(app.pages.logs.current_title)@"
T.esc_temp = "@i18n(app.pages.logs.temp_title)@"
T.bec_voltage = "@i18n(widgets.dashboard.urban_bec_voltage)@"
T.latest = "@i18n(widgets.dashboard.urban_latest)@"
T.min = "@i18n(app.pages.logs.min)@"
T.max = "@i18n(app.pages.logs.max)@"
T.state_armed = "@i18n(widgets.dashboard.urban_armed)@"
T.state_disarmed = "@i18n(widgets.dashboard.urban_disarmed)@"
-- The main pack gone while the board still answers on its BEC.
T.main_power_lost = "@i18n(app.pages.settings_audio_events.main_power_lost):upper()@"
-- The voltage sag episodes of the last flight, and the headspeed band per PID profile.
T.sags = "@i18n(widgets.dashboard.urban_sags)@"
T.headspeed_profile = "@i18n(widgets.dashboard.urban_headspeed_profile)@"
-- The theme's own menu (toolsview.lua): its title, and the word on the choice in force.
T.view_tools = "@i18n(widgets.dashboard.urban_profile_tuning)@"
T.active = "@i18n(widgets.dashboard.urban_active)@"

-- ---------------------------------------------------------------------------
-- colours
-- ---------------------------------------------------------------------------

-- The theme's two colour schemes, stored under `scheme`: `light`, the default, and `dark`,
-- role for role:
--
--   bg        the panel behind the cards
--   card      the surface of every card
--   text      every value
--   label     every caption and label -- black on the light scheme, as every theme's labels are
--   line      the outlines: the cards, the pill, the buttons of the views, separators
--   frame     the battery page's gauge, the link bars' outline
--   empty     the battery page's empty segments
--   track     the link bars' and the battery strip's empty track
--   tick      the threshold notches on the link bars and the strip, the units
--   disabled  "No FC connected"
--   warning   the arming reasons
--   accent    the battery profile's number under the model picture
--   ok / warn / crit / neut   the traffic light of the link bars, the arm state and the governor
--   bar_*     the battery fills: green, yellow at the low step, red at the critical one, and
--             orange for a pack that was not full when it was plugged in
--   vtx_*     the radio battery pill's two fills
--   ink       the figures over a filled bar or segment
--   pill_ink  the percentage on the radio battery pill
--
-- A scheme is a FUNCTION and not a table of hex numbers: a body only runs for the scheme that is
-- actually asked for. A Lua state draws one of the two, so the other's lcd.RGB calls -- C calls
-- behind a pcall -- are never paid. Load costs two closures and the two-row list below.
--
-- `M.C` is ONE table for the theme's whole life and applyScheme rewrites its FIELDS. Every
-- helper, every node and every per-frame closure holds that one table, so a scheme change
-- cannot leave half the tree on the previous palette.
local SCHEMES = {
  dark = function()
    return {
      bg = rgb(0x0C0E10, BLACK),
      card = rgb(0x1E242A, COLOR_THEME_SECONDARY2),
      text = rgb(0xF2F4F6, WHITE),
      label = rgb(0x9AA4AE, COLOR_THEME_DISABLED),
      line = rgb(0x4A545E, COLOR_THEME_SECONDARY1),
      frame = rgb(0x4A545E, COLOR_THEME_SECONDARY1),
      -- Light enough for the dark overlay ink: the battery page draws its figure in `ink` over
      -- these segments, and a segment is empty below its own step.
      empty = rgb(0x6A747E, COLOR_THEME_SECONDARY2),
      track = rgb(0x2A323A, COLOR_THEME_SECONDARY2),
      tick = rgb(0xC8CED4, COLOR_THEME_DISABLED),
      disabled = rgb(0xFFC400, 0xFFC000),
      warning = rgb(0xFF4550, 0xFF0000),
      accent = rgb(0x2ED16E, GREEN or 0x00FF00),
      ok = rgb(0x2ED16E, GREEN or 0x00FF00),
      warn = rgb(0xFFD24A, 0xFF8000),
      crit = rgb(0xFF4550, 0xFF0000),
      neut = rgb(0x8A9096, COLOR_THEME_DISABLED),
      bar_ok = rgb(0x2ED16E, GREEN or 0x00FF00),
      bar_low = rgb(0xFFD24A, 0xFFFF00),
      bar_warn = rgb(0xFF9030, 0xFF8000),
      bar_crit = rgb(0xFF4550, 0xFF0000),
      vtx_ok = rgb(0x2ED16E, GREEN or 0x00FF00),
      vtx_low = rgb(0xFF4550, 0xFF0000),
      ink = rgb(0x0C0E10, BLACK),
      pill_ink = rgb(0xF2F4F6, WHITE),
    }
  end,
  light = function()
    return {
      bg = rgb(0xF4F6F8, WHITE),
      card = rgb(0xE2E6EA, COLOR_THEME_SECONDARY2),
      text = rgb(0x14181C, BLACK),
      label = rgb(0x000000, BLACK),
      line = rgb(0xB0B8C0, COLOR_THEME_SECONDARY1),
      frame = rgb(0xB0B8C0, COLOR_THEME_SECONDARY1),
      empty = rgb(0xB0B8C0, COLOR_THEME_SECONDARY2),
      -- A shade darker than the card, so the battery strip's empty part reads on the panel.
      track = rgb(0xD0D6DC, COLOR_THEME_SECONDARY2),
      tick = rgb(0x2A3038, COLOR_THEME_DISABLED),
      disabled = rgb(0xF83C00, 0xFF8000),
      warning = rgb(0xE03030, 0xFF0000),
      accent = rgb(0x2E8BE0, COLOR_THEME_PRIMARY1),
      -- `ok` and `warn` are words as well as fills -- the arm state, the governor, a figure at its
      -- yellow step -- so on this light card they are a shade darker than the battery fills
      -- below: the bright amber of `bar_low` reads at about 1.4 : 1 against the card.
      ok = rgb(0x168A40, GREEN or 0x00FF00),
      warn = rgb(0xA06800, 0xFF8000),
      crit = rgb(0xE03030, 0xFF0000),
      neut = rgb(0x9AA2AA, COLOR_THEME_SECONDARY1),
      bar_ok = rgb(0x22C55E, GREEN or 0x00FF00),
      bar_low = rgb(0xF0C000, 0xFFFF00),
      bar_warn = rgb(0xF08000, 0xFF8000),
      bar_crit = rgb(0xE03030, 0xFF0000),
      vtx_ok = rgb(0x22C55E, GREEN or 0x00FF00),
      vtx_low = rgb(0xE03030, 0xFF0000),
      ink = rgb(0x14181C, BLACK),
      pill_ink = rgb(0x14181C, BLACK),
    }
  end,
}

-- What the configure page offers, in the order it offers it. The list is here rather than on
-- the page because the palettes are here: the page cannot offer a scheme this table has no
-- colours for, and applyScheme is never handed one the page never showed.
M.SCHEMES = {
  { id = "light", label = "@i18n(app.pages.settings_dashboard_settings.urban_scheme_light)@" },
  { id = "dark", label = "@i18n(app.pages.settings_dashboard_settings.urban_scheme_dark)@" },
}
M.DEFAULT_SCHEME = "light"

local resolved = {}
local appliedScheme = nil

-- Called at the TOP of a build, before a single node is appended, so every colour a node
-- carries and every colour a closure reads per frame come from the same set. An unknown id
-- and an absent one both land on the theme's own default: a theme that trusts a preferences
-- file it did not write is a theme that draws in a colour nobody chose.
function M.applyScheme(id)
  if SCHEMES[id] == nil then id = M.DEFAULT_SCHEME end
  if id == appliedScheme then return id end
  appliedScheme = id
  local colors = resolved[id]
  if colors == nil then
    colors = SCHEMES[id]()
    resolved[id] = colors
  end
  local dst = M.C
  for k, v in pairs(colors) do dst[k] = v end
  return id
end

M.applyScheme(M.DEFAULT_SCHEME)

-- ---------------------------------------------------------------------------
-- nodes
-- ---------------------------------------------------------------------------

-- A card as the widget zone draws it: the card surface with a hairline outline over it. In full
-- screen a card that takes a press is drawn by layout.lua instead -- a button in the card colour
-- with its outline as lines -- because a rectangle over a press takes the press away from it.
M.CARD_R = 6

function M.card(nodes, x, y, w, h, outline)
  M.rect(nodes, x, y, w, h, M.C.card, true, M.CARD_R)
  M.rect(nodes, x, y, w, h, outline or M.C.line, false, M.CARD_R, 1)
end

-- A horizontal fill bar with tick marks at `marks` percent: a track, one fill rectangle whose
-- width is reactive, the ticks and an outline. `fill` answers 0..100 or nil and `color` the fill
-- colour; both are the caller's and already memoised, so the per-frame cost is two closures and
-- a clamp. Nil draws the narrowest fill: the node list is fixed at build time.
function M.hbar(nodes, x, y, w, h, fill, color, marks)
  M.rect(nodes, x, y, w, h, M.C.track, true, 2)
  nodes[#nodes + 1] = {
    type = "rectangle", x = x, y = y, w = 1, h = h, filled = true, rounded = 2,
    color = color,
    size = function()
      local p = fill()
      if type(p) ~= "number" then return 1, h end
      if p < 0 then p = 0 elseif p > 100 then p = 100 end
      return math.max(1, math.floor(w * p / 100)), h
    end
  }
  if marks ~= nil and h >= 6 then
    for i = 1, #marks do
      M.rect(nodes, x + math.floor(w * marks[i] / 100), y + 1, 1, h - 2, M.C.tick, true)
    end
  end
  M.rect(nodes, x, y, w, h, M.C.line, false, 2, 1)
end

-- A button whose drawing is built into it: returns the list of its children and the screen position
-- of their origin, which lies inside the button by `insetX`, `insetY`. What is appended after a button
-- lies over everything in it, so the lines M.button covers the frame with would cut the edge off a
-- drawing that reaches the frame. Here the covering comes first among the children instead, as four
-- rectangles on the same pixels as those lines, and the drawing lies over it.
function M.buttonInto(nodes, x, y, w, h, fill, press, insetX, insetY)
  local inner = {}
  local node = { type = "button", x = x, y = y, w = w, h = h, color = fill, press = press, children = inner }
  nodes[#nodes + 1] = node
  if not M.tapFrames then
    node.cornerRadius = 0
    M.rect(inner, -insetX, -insetY, w, 2, fill, true)
    M.rect(inner, -insetX, h - 2 - insetY, w, 2, fill, true)
    M.rect(inner, -insetX, -insetY, 2, h, fill, true)
    M.rect(inner, w - 2 - insetX, -insetY, 2, h, fill, true)
  end
  return inner, x + insetX, y + insetY
end

-- A label above a value, both centred in their column -- the shape the model picture's footer is
-- built from. `labelColor` is optional and defaults to the muted label colour.
function M.stacked(nodes, x, y, w, pad, labelText, valueText, labelFont, labelH, valueFont, valueH, labelColor)
  M.label(nodes, x, y + pad, w, labelH, labelText, labelFont, labelColor or M.C.label, CENTER)
  M.label(nodes, x, y + pad + labelH, w, valueH, valueText, valueFont, M.C.text, CENTER)
end

-- ---------------------------------------------------------------------------
-- value getters
-- ---------------------------------------------------------------------------

-- mm:ss below an hour, h:mm from one hour on -- the shipped themes' formatDuration.
function M.duration(seconds)
  local v = math.max(0, math.floor((num(seconds) or 0) + 0.5))
  local hours = math.floor(v / 3600)
  if hours > 0 then
    return string.format("%d:%02d", hours, math.floor((v % 3600) / 60))
  end
  return string.format("%02d:%02d", math.floor(v / 60), v % 60)
end

-- The model's total as hours:minutes with an "h", the Flight Log page's shape, so it cannot be
-- read as a flight's minutes:seconds.
function M.longDuration(seconds)
  local v = math.max(0, math.floor(num(seconds) or 0))
  return string.format("%d:%02d h", math.floor(v / 3600), math.floor(v / 60) % 60)
end

-- The governor card's colours. FALLBACK and AUTOROTATION are alarms (the flight controller's
-- states 6 and 7): the figure turns critical and so does the card's outline, for those two and
-- for nothing else -- the governor OFF is a mode a pilot runs on purpose, and a card that stood
-- red for it would cry wolf. ACTIVE is ok, SPOOLUP, RECOVERY and BAILOUT are on the way to or
-- from it. In the OFF and LIMIT modes there is no state to colour (M.governorText shows the mode).
local GOV_MODE_OFF, GOV_MODE_LIMIT = 0, 1
local function govState(state)
  local mode = num(state.governorMode)
  if mode ~= nil then
    mode = math.floor(mode + 0.5)
    if mode == GOV_MODE_OFF or mode == GOV_MODE_LIMIT then return nil end
  end
  local v = num(state.governor)
  if v == nil then return nil end
  return math.floor(v + 0.5)
end

function M.governorColor(state)
  return function()
    local v = govState(state)
    if v == nil then return M.C.text end
    if v == 6 or v == 7 then return M.C.crit end
    if v == 4 then return M.C.ok end
    if v == 2 or v == 3 or v == 8 then return M.C.warn end
    return M.C.text
  end
end

function M.governorFrameColor(state)
  return function()
    local v = govState(state)
    if v == 6 or v == 7 then return M.C.crit end
    return M.C.line
  end
end

-- The arm card's arm state: "No FC connected" while no flight controller answers, since the
-- craft's state is then not known and "Disarmed" would be a claim.
function M.armedText(state)
  return function()
    if state.rfConnected ~= true then return M.T.no_fc end
    if state.armed then return M.T.armed end
    return M.T.disarmed
  end
end

-- ---------------------------------------------------------------------------
-- the settings, as the theme reads them
-- ---------------------------------------------------------------------------

-- EVERY setting this theme stores is a STRING, the numeric ones included, and that is a
-- decision about the store rather than a style. A value goes through the host's preferences
-- file and comes back through DashboardLib.getThemeConfig; what survives that round trip
-- unambiguously is text. A boolean written as `false` and read back as the string "false" is
-- TRUE in Lua, so a switch would silently stop switching off -- and a number read back as text
-- would not equal the number the settings page put in its option list, which draws the combo as
-- an unknown value. One shape for all of them costs a tonumber() at build time, in the build
-- pass, once.
--
-- Every read goes through the two helpers below, and both answer the DEFAULT for anything they
-- do not recognise -- an absent key, a hand-edited file, a value from a newer build of the
-- theme.
local function configValue(state, key)
  local cfg = state and state.themeConfig or nil
  local v = cfg and cfg[key]
  if type(v) == "string" and v ~= "" then return v end
  -- A host or a hand-edited file that stored the value as a number is met halfway rather than
  -- ignored: the theme asked for text, and a number says the same thing.
  if type(v) == "number" then return tostring(v) end
  return nil
end

-- One of the values the caller offers, or the default. `values` is the flat list layout.lua
-- declares beside the key, so the check is against the list a pilot was actually given and a
-- value from an older build of the theme -- or from a hand-edited file -- lands on the default
-- rather than somewhere undefined. A linear scan over at most five short strings, at build time,
-- a handful of times per build: a lookup table for that is a table constructor per setting in
-- the pass that reloads the theme, which costs more than it saves.
function M.option(state, key, values, default)
  local v = configValue(state, key)
  if v ~= nil then
    for i = 1, #values do
      if values[i] == v then return v end
    end
  end
  return default
end

-- A whole percentage from 0 to 100, or the default where nothing usable is stored. A number
-- outside the range is pulled to its edge and a fraction is cut to the whole number below it,
-- so a hand-edited file still draws with a step the settings page could have set; anything that
-- is not a number at all is no choice made.
function M.percent(state, key, default)
  local v = tonumber(configValue(state, key))
  if v == nil or v ~= v then return default end
  if v < 0 then return 0 end
  if v > 100 then return 100 end
  return math.floor(v)
end

-- The battery fill's two steps, in percent of the fuel reading: yellow at or below the first,
-- red at or below the second. The defaults are 20 % and 0 % (no red step).
M.FUEL_LOW_DEFAULT = 20
M.FUEL_CRIT_DEFAULT = 0

-- Both steps as the fill uses them. Red is never above yellow: the settings page does not let a
-- pilot set it there, and a stored pair that has it there anyway -- a hand-edited file, say -- is
-- drawn with red pulled down to yellow, so a reading can never be red while a higher one is still
-- yellow.
function M.fuelSteps(state)
  local low = M.percent(state, "fuel_low", M.FUEL_LOW_DEFAULT)
  local crit = M.percent(state, "fuel_crit", M.FUEL_CRIT_DEFAULT)
  if crit > low then crit = low end
  return low, crit
end

-- The two clock modes, with the format string and the WIDTH SAMPLE of each in one place.
--
-- The header measures the clock's width against the sample, so the two have to agree: a format
-- one character longer than its sample clips the clock, one character shorter wastes bar width
-- the link bars could have used. Keeping them in one entry means the only way to change one is
-- to change the other.
--
-- Time only frees about eleven characters of the header, and the header follows the choice
-- rather than keeping the gap: the link bars have the room the clock does not take.
M.CLOCK_MODES = {
  date_time = {
    sample = "00.00.00  00:00",
    render = function(t)
      return string.format("%02d.%02d.%02d  %02d:%02d",
        t.day or 0, t.mon or 0, (t.year or 0) % 100, t.hour or 0, t.min or 0)
    end,
  },
  time = {
    sample = "00:00",
    render = function(t)
      return string.format("%02d:%02d", t.hour or 0, t.min or 0)
    end,
  },
}
M.CLOCK_MODE_DEFAULT = "time"

-- The id is resolved by the caller, which is the one place that reads the configuration; an id
-- this file has no format for falls back rather than leaving the bar with no clock at all.
function M.clockMode(id)
  return M.CLOCK_MODES[id] or M.CLOCK_MODES[M.CLOCK_MODE_DEFAULT]
end

M.TEMP_COLORS_DEFAULT = "off"

-- The two arm-state colour schemes the pilot chooses between, stored under `arm_colors`:
-- `amber`, this theme's default, is armed in the warn colour and disarmed in the label colour;
-- `signal` is armed green and disarmed in the WARNING red. Resolved per frame rather than captured
-- at build time -- it is two lookups on a state field, and every place that paints the arm state
-- asks here, so one setting rules all of them.
M.ARM_COLORS_DEFAULT = "amber"

-- One formatted clock string per minute. getDateTime is a firmware call, not one of the
-- three probe classes the reactive-closure rule bars (sensor, model.*, file) -- but it
-- allocates a table on every call, and a closure runs per frame. So it is asked at most once a
-- second, gated on getTime's tick count, and the string is rebuilt only when the minute moves.
--
-- `mode` is an entry of M.CLOCK_MODES, resolved by the caller at build time -- the same entry it
-- measured its width against, which is what keeps the two from disagreeing. The minute gate is
-- the same for both modes: the date only ever changes on a minute that also changes.
function M.clock(mode)
  mode = mode or M.CLOCK_MODES[M.CLOCK_MODE_DEFAULT]
  local render = mode.render
  local lastMin, cached, nextAt = nil, "--:--", 0
  return function()
    local now = getTime()
    if now < nextAt then return cached end
    nextAt = now + 100
    local ok, t = pcall(getDateTime)
    if not ok or type(t) ~= "table" then return cached end
    local stamp = (t.hour or 0) * 60 + (t.min or 0)
    if stamp == lastMin then return cached end
    lastMin = stamp
    cached = render(t)
    return cached
  end
end

-- The firmware's arming-disable bit names in two spellings: the short upper-case descriptors the
-- governor card's line strings together, and the readable names the statistics bar cycles through
-- one at a time and the status view lists.
local ARM_DISABLE_DESCS = {
  [0] = "NOGYRO", [1] = "FAILSAFE", [2] = "RXLOSS", [3] = "BADRX", [4] = "BOXFAILSAFE",
  [5] = "GOVERNOR", [6] = "RPM_SIGNAL", [7] = "THROTTLE", [8] = "ANGLE", [9] = "BOOTGRACE",
  [10] = "NOPREARM", [11] = "LOAD", [12] = "CALIB", [13] = "CLI", [14] = "CMS", [15] = "BST",
  [16] = "MSP", [17] = "PARALYZE", [18] = "GPS", [19] = "RESCUE_SW", [20] = "RPMFILTER",
  [21] = "REBOOT_REQD", [22] = "DSHOT_BBANG", [23] = "NO_ACC_CAL", [24] = "MOTOR_PROTO",
  [25] = "OVERRIDE",
  [26] = "ARMSWITCH"
}

-- Decoded arming-disable reasons in compact form, or "" when nothing blocks: "* " and the
-- descriptors in bit order, cut with "+" once they pass eighteen characters. One decode per
-- value change.
function M.armDisableText(state)
  return M.getter(M.field(state, "armDisableFlags"), function(v)
    if v == nil or v == 0 then return "" end
    v = math.floor(v)
    if v < 0 then v = v + 4294967296 end
    local parts, len = {}, 0
    for b = 0, 26 do
      if v % 2 == 1 then
        local desc = ARM_DISABLE_DESCS[b] or ("FLAG" .. b)
        if len + #desc + 1 > 18 then
          parts[#parts + 1] = "+"
          break
        end
        parts[#parts + 1] = desc
        len = len + #desc + 1
      end
      v = math.floor(v / 2)
      if v == 0 then break end
    end
    if #parts == 0 then return "" end
    return "* " .. table.concat(parts, " ")
  end)
end

-- The model picture, resolved at build time rather than per frame: a probe of the card is
-- exactly what a reactive closure may not do.
--
-- THE HOST RESOLVES IT. `state.derived.model_image` is the suite's own answer
-- (widgets/dashboard/derived.lua, resolveModelImage), published on every snapshot whether or
-- not anything declared it, and it walks this order: `/IMAGES/<craft>-<cells>S`, then
-- `/IMAGES/<craft>`, then the EdgeTX model bitmap, each with the extensions EdgeTX accepts, and
-- the suite's logo last. The craft name is the flight controller's, so the picture follows the
-- helicopter rather than the radio slot.
--
-- The own lookup below is only for a host that publishes no `model_image`, and it is the same
-- order with the craft name from the session. Once per inputs, not once per rebuild.
local LOGO = _G.rfsuite.paths.core .. "/widgets/dashboard/gfx/logo.png"
local IMAGE_EXTS = { "", ".png", ".bmp", ".jpg", ".jpeg" }
local lookupKey, lookupPath = nil, nil

local function findImage(name)
  if type(name) ~= "string" or name == "" then return nil end
  for i = 1, #IMAGE_EXTS do
    local path = "/IMAGES/" .. name .. IMAGE_EXTS[i]
    local f = io.open(path, "r")
    if f then
      io.close(f)
      return path
    end
  end
  return nil
end

local function ownLookup(state, derived)
  local session = _G.rfsuite and _G.rfsuite.session
  local craft = type(session) == "table" and session.modelName or nil
  if type(craft) ~= "string" then craft = "" end
  local bitmap = derived and derived.edgetx_model_bitmap
  if type(bitmap) ~= "string" then bitmap = "" end
  local cells = math.floor(tonumber(state.batteryCellCount) or 0)
  local key = craft .. "\0" .. bitmap .. "\0" .. cells
  if key == lookupKey then return lookupPath end
  local path = nil
  if craft ~= "" then
    if cells > 0 then path = findImage(craft .. "-" .. cells .. "S") end
    path = path or findImage(craft)
  end
  path = path or findImage(bitmap) or LOGO
  lookupKey, lookupPath = key, path
  return path
end

-- The picture's own size, so the panel can top-anchor it at its true aspect ratio rather than
-- centring it in its slot. Bitmap.open loads the file, so it is asked once per path for as long
-- as this module is loaded; a firmware without Bitmap answers nil and the image fills its slot.
local sizes = {}

function M.imageSize(path)
  local s = sizes[path]
  if s == nil then
    s = false
    if type(Bitmap) == "table" and type(Bitmap.open) == "function" then
      local ok, bmp = pcall(Bitmap.open, path)
      if ok and bmp and type(Bitmap.getSize) == "function" then
        local okS, bw, bh = pcall(Bitmap.getSize, bmp)
        if okS and type(bw) == "number" and type(bh) == "number" and bw > 0 and bh > 0 then
          s = { bw, bh }
        end
      end
    end
    sizes[path] = s
  end
  if s then return s[1], s[2] end
  return nil, nil
end

function M.modelImage(state)
  local derived = state.derived
  local path = derived and derived.model_image
  if type(path) ~= "string" or path == "" then path = ownLookup(state, derived) end
  -- logo.png is the logo for a dark panel, so where the model has no picture, lib/color_schemes.lua
  -- names the one for the scheme the view is drawn in. It is loaded for that case only.
  local Schemes = path == LOGO and _G.rfsuite.require("lib/color_schemes.lua")
  return Schemes and Schemes.logo(appliedScheme) or path
end

if type(_G) == "table" then _G.__rfsuiteThemeDeckCommonModule = M end

return M
