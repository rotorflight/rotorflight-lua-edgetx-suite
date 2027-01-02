-- What the full screen views draw with (theme_views/): their words, the text metrics, the nodes, and the readers and
-- formats of the values they show. Deck, Grid and Urban draw their flight and statistics screens with the same, so each
-- theme's common.lua starts from this file and adds what is its own.
--
-- Every load answers a NEW table `M`, and the functions here work on that one: its colours, its measurements, its buttons'
-- frames. So two themes loaded side by side never draw with each other's, and the file has no entry in the module cache.
--
-- What whoever loads it has to set before a view is built:
--   M.C                    the colours, one table for its whole life: the FIELDS are rewritten for another scheme
--   M.applyScheme(id)      fills M.C
--   M.fuelSteps(state)     the battery's yellow and red step, in percent
--   M.ARM_COLORS_DEFAULT   "amber" or "signal"
--
-- `state` is the widget's. The closures handed to lvgl.build run per frame: they read it, `M.C` and `M.T`, and ask the
-- firmware for nothing.

local M = {}

-- A shared module, off the card where the module loader does not stand.
local function shared(path)
  local root = _G.rfsuite
  if root.require then return root.require(path) end
  return assert(loadScript(root.paths.core .. "/" .. path, root.loadMode or "bt"))()
end
local Armed, Governor = shared("lib/armed.lua"), shared("lib/governor.lua")

M.C = {}

-- Every fixed string the helpers and the views draw, as translation markers the packager resolves into each locale's build;
-- the firmware's identifiers, the units and the sensor names beside them are not words and stand as they are.
M.T = {
  -- The status view: the arm state, what stands in its way, the columns and the event history.
  governor = "@i18n(app.pages.logs.tpl_governor)@",
  throttle = "@i18n(app.pages.logs.throttle_title)@",
  armed = "@i18n(widgets.dashboard.urban_armed)@",
  disarmed = "@i18n(widgets.dashboard.urban_disarmed)@",
  no_fc = "@i18n(widgets.dashboard.urban_no_fc)@",
  throttle_safe = "@i18n(widgets.dashboard.urban_throttle_safe)@",
  throttle_unknown = "**",
  model_fallback = "Rotorflight",
  state_offline = "@i18n(widgets.dashboard.urban_disconnected)@",
  view_status = "@i18n(widgets.dashboard.urban_status)@",
  armed_caps = "@i18n(widgets.dashboard.urban_armed):upper()@",
  disarmed_caps = "@i18n(widgets.dashboard.urban_disarmed):upper()@",
  ready_to_arm = "@i18n(widgets.dashboard.urban_ready_to_arm)@",
  event_log = "@i18n(widgets.dashboard.urban_event_log)@",
  connected = "@i18n(widgets.dashboard.urban_connected)@",
  no_events = "@i18n(widgets.dashboard.urban_no_events)@",
  esc = "ESC",
  -- Two lists by the flight controller's own number. They count from 0; the entries behind [0] stand in order, which keeps
  -- them in the cheaper half of a Lua table.
  -- The governor states by the flight controller's own index, the two MODES the board runs no state machine in, and the
  -- name for a state this list does not know. Read by M.governorText.
  gov_states = {
    [0] = "@i18n(app.pages.settings_audio_events.governor_state_thr_off)@",
    "@i18n(app.pages.settings_audio_events.governor_state_idle)@",
    "@i18n(app.pages.settings_audio_events.governor_state_spoolup)@",
    "@i18n(app.pages.settings_audio_events.governor_state_recovery)@",
    "@i18n(app.pages.settings_audio_events.governor_state_active)@",
    "@i18n(widgets.dashboard.urban_gov_throttle_hold)@",
    "@i18n(widgets.dashboard.urban_gov_fallback)@",
    "@i18n(app.pages.settings_audio_events.governor_state_autorot)@",
    "@i18n(app.pages.settings_audio_events.governor_state_bailout)@",
    "@i18n(app.pages.settings_audio_events.governor_state_bypass)@",
  },
  gov_off = "@i18n(widgets.governor.MODE_OFF)@",
  gov_limit = "@i18n(widgets.governor.MODE_LIMIT)@",
  gov_unknown = "@i18n(widgets.dashboard.urban_gov_unknown)@",
  -- The readable names of the arming-disable bits.
  arm_flags = {
    [0] = "@i18n(app.modules.fblstatus.arming_disable_flag_0)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_1)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_2)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_3)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_4)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_5)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_6)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_7)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_8)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_9)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_10)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_11)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_12)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_13)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_14)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_15)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_16)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_17)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_18)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_19)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_20)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_21)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_22)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_23)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_24)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_25)@",
    "@i18n(app.modules.fblstatus.arming_disable_flag_26)@",
  },
  -- The link view. Its title is the link protocol's name, and its rows carry short sensor names, the same in every language.
  tpwr = "TPWR",
  view_link = "ELRS",
  link_rq = "RQ",
  link_tq = "TQ",
  link_rss1 = "1RSS",
  link_rss2 = "2RSS",
  link_trss = "TRSS",
  link_snr = "SNR",
  link_rq_min = "@i18n(widgets.dashboard.urban_rq_min)@",
  -- The battery view: the words of the cell limits under the bar and the figures of its foot line.
  mah = "mAh",
  cell_voltage = "@i18n(widgets.dashboard.urban_cell_voltage)@",
  view_battery = "@i18n(widgets.dashboard.urban_battery)@",
  batt_crit = "@i18n(widgets.dashboard.urban_batt_crit)@",
  batt_low = "@i18n(widgets.dashboard.urban_batt_low)@",
  batt_full = "@i18n(widgets.dashboard.urban_batt_full)@",
  batt_pack = "@i18n(widgets.dashboard.urban_batt_pack)@",
  batt_cell_min = "@i18n(widgets.dashboard.urban_cell_min)@",
  batt_reserve = "@i18n(widgets.dashboard.urban_reserve)@",
  batt_profile = "@i18n(widgets.dashboard.battery_pick_profile)@",
  batt_no_capacity = "@i18n(widgets.dashboard.urban_no_capacity)@",
  -- The telemetry view.
  view_telemetry = "@i18n(widgets.dashboard.urban_telemetry)@",
  no_tiles = "@i18n(widgets.dashboard.urban_no_tiles)@",
  -- What became of the host's work on an entry (viewkit.lua, K.outcome).
  unavailable = "@i18n(widgets.dashboard.urban_not_available)@",
  run_busy = "@i18n(widgets.dashboard.urban_sending)@",
  run_ok = "@i18n(widgets.dashboard.urban_done)@",
  run_failed = "@i18n(widgets.dashboard.urban_failed)@",
}

-- A pilot's own copy of one of these themes, made while each theme carried its views itself, still asks for a governor
-- state by a name of its own, `gov_state_4`; the arming reasons had such names as well, `arm_flag_12`. Both are answered
-- here, so that nothing holds them twice.
setmetatable(M.T, { __index = function(texts, key)
  if type(key) ~= "string" then return nil end
  local list, number = string.match(key, "^(%a+_%a+)_(%d+)$")
  if list == "gov_state" then return texts.gov_states[tonumber(number)] end
  if list == "arm_flag" then return texts.arm_flags[tonumber(number)] end
  return nil
end })

-- The widest governor name of the package's language, which the governor cell is sized against
-- so no state of THAT language is clipped. Measured by byte length, which over-counts a
-- multi-byte character and errs towards the smaller face, never the clipped one.
function M.governorSample()
  local t, best = M.T, M.T.gov_unknown
  for i = 0, 9 do
    local s = t.gov_states[i]
    if s and #s > #best then best = s end
  end
  if #t.gov_off > #best then best = t.gov_off end
  if #t.gov_limit > #best then best = t.gov_limit end
  return best
end

-- The first `n` bytes of `text`, moved back to the start of a UTF-8 character if the cut would
-- split one -- an accented letter is two bytes, and half of one draws as garbage.
function M.cutUtf8(text, n)
  if n >= #text then return text end
  if n < 0 then n = 0 end
  while n > 0 do
    local b = string.byte(text, n + 1)
    if b == nil or b < 0x80 or b >= 0xC0 then break end
    n = n - 1
  end
  return string.sub(text, 1, n)
end

-- ---------------------------------------------------------------------------
-- colours
-- ---------------------------------------------------------------------------

-- One 0xRRGGBB as the firmware takes it, `fallback` where it has no lcd.RGB.
function M.rgb(hex, fallback)
  if lcd and type(lcd.RGB) == "function" then
    local ok, col = pcall(lcd.RGB, math.floor(hex / 65536) % 256, math.floor(hex / 256) % 256, hex % 256)
    if ok and col then return col end
  end
  return fallback
end

-- ---------------------------------------------------------------------------
-- fonts and text metrics
-- ---------------------------------------------------------------------------

-- Built from what the firmware actually exports: XLSIZE is present on some builds and not
-- on others, and a nil font constant renders at the default size without complaining.
local FONTS = {}
do
  -- Largest first, TINSIZE at the foot.
  local order = { "XXLSIZE", "XLSIZE", "DBLSIZE", "MIDSIZE", "STDSIZE", "SMLSIZE", "TINSIZE" }
  for i = 1, #order do
    local value = _G[order[i]]
    if order[i] == "STDSIZE" and type(value) ~= "number" then value = 0 end
    if type(value) == "number" then FONTS[#FONTS + 1] = value end
  end
  if #FONTS == 0 then FONTS[1] = 0 end
end

-- lcd.sizeText is a firmware call that lays the text out to measure it, and a build makes
-- dozens of them -- every one against a sample string that is a constant of the code and a
-- zone that does not change between two rebuilds. So the answers are kept, keyed by the zone
-- they were measured in: the first build in a zone pays them, every rebuild after it pays
-- none. The cache is bounded by construction -- its keys are the (font, sample) pairs the code
-- contains, not anything a value or a pilot supplies -- and it is dropped whole when the zone
-- changes, so a resize measures afresh. Anything measured against a DYNAMIC string (a model
-- name in M.fitFont) bypasses it, or the cache would grow with the data.
-- Three tables keyed by the sample string, then by a number -- the font, or the height and
-- width packed into one integer -- so a lookup builds no string of its own.
local metricZoneW, metricZoneH = nil, nil
local heights, widths, fonts, fits = {}, {}, {}, {}

function M.beginBuild(zone)
  local w, h = zone and zone.w or 0, zone and zone.h or 0
  if w ~= metricZoneW or h ~= metricZoneH then
    metricZoneW, metricZoneH = w, h
    heights, widths, fonts, fits = {}, {}, {}, {}
  end
end

local function rawSize(text, font)
  local w, h = lcd.sizeText(text, font)
  return w or 0, h or 10
end

-- The lookups below are written out rather than shared through a helper: they run dozens of
-- times per build, and a function call per lookup would give back part of what the cache saves.
function M.measure(font, sample)
  local text = sample or "X"
  local entry = heights[text]
  if entry == nil then
    entry = {}
    heights[text] = entry
  end
  local h = entry[font]
  if h == nil then
    local _, mh = lcd.sizeText(text, font)
    h = mh or 10
    entry[font] = h
  end
  return h
end

-- The width half of the same call, for a sample string that is a constant of the code.
function M.textWidth(font, sample)
  local text = sample or ""
  local entry = widths[text]
  if entry == nil then
    entry = {}
    widths[text] = entry
  end
  local w = entry[font]
  if w == nil then
    w = lcd.sizeText(text, font) or 0
    entry[font] = w
  end
  return w
end

-- The longest prefix of `text` that still fits `maxW`, with two dots marking what was cut.
-- Measured raw: the text may be data, so it must not enter the cache.
--
-- Found by halving rather than by shortening a byte at a time from the end. A prefix with its
-- two dots never gets narrower as the prefix grows, so the longest one that fits takes about
-- log2 of the length in measurements instead of one per byte cut away -- which is what a long
-- text in a narrow box costs, the arming override's reasons in a longer language above all. Every
-- candidate goes through M.cutUtf8, so a cut still never splits a multibyte character, and the
-- answer is the one the walk from the end would have stopped at.
function M.fit(font, text, maxW)
  text = tostring(text or "")
  if type(maxW) ~= "number" or maxW <= 0 then return text end
  if rawSize(text, font) <= maxW then return text end
  -- The largest n in 1 .. #text - 1 whose cut fits; none leaves the two dots alone.
  local lo, hi, best = 1, #text - 1, nil
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local cut = M.cutUtf8(text, mid) .. ".."
    if rawSize(cut, font) <= maxW then
      best, lo = cut, mid + 1
    else
      hi = mid - 1
    end
  end
  return best or ".."
end

-- Largest font whose sample fits both the height and the width on offer. Two pixels of
-- overshoot are tolerated in height, which is what keeps a 20 px status bar off the
-- smallest face on a 480x272 screen.
--
-- `maxFont` is the largest face the caller will take at all, whatever room there is -- the
-- statistics view uses it to keep the totals beside the model name from outgrowing the name. A
-- font the firmware does not export caps nothing.
function M.selectFont(availH, availW, sample, maxFont)
  local text = sample or "X"
  local entry = fonts[text]
  if entry == nil then
    entry = {}
    fonts[text] = entry
  end
  local first = 1
  if maxFont ~= nil then
    for i = 1, #FONTS do
      if FONTS[i] == maxFont then first = i break end
    end
  end
  -- Height, width and the cap in one integer key; a screen is nowhere near 4096 px either way,
  -- a nil width takes the slot no real width can, and there are fewer than eight faces.
  local key = (availH * 4096 + (availW or 4095)) * 8 + first
  local cached = entry[key]
  if cached ~= nil then return cached end
  local chosen = FONTS[#FONTS]
  for i = first, #FONTS do
    local w, h = lcd.sizeText(text, FONTS[i])
    w, h = w or 0, h or 10
    if h <= (availH + 2) and (not availW or w <= availW) then
      chosen = FONTS[i]
      break
    end
  end
  entry[key] = chosen
  return chosen
end

-- M.fit for a string that is a constant of the code rather than data -- a row's name in the
-- package's language, a bounded set -- so its answer can be kept with the zone's other
-- measurements, and a rebuild in the same zone measures nothing. A name that fits costs one cached
-- width lookup.
function M.fitLabel(font, text, maxW)
  if M.textWidth(font, text) <= maxW then return text end
  -- Kept per text, per face and per width. The face is a key of its own: the size flags are
  -- multiples of 256, so folding them into one number with the width lost them, and a cut made
  -- for a small face was handed back for a larger one at the same width.
  local entry = fits[text]
  if entry == nil then
    entry = {}
    fits[text] = entry
  end
  local byFont = entry[font]
  if byFont == nil then
    byFont = {}
    entry[font] = byFont
  end
  local cut = byFont[maxW]
  if cut == nil then
    cut = M.fit(font, text, maxW)
    byFont[maxW] = cut
  end
  return cut
end

-- The largest face, at most `maxFont`, in which a DYNAMIC string fits -- the model's name, which
-- is sized against the name itself rather than against a sample. Measured raw, like M.fit, so the
-- string never enters the metrics cache and the cache cannot grow with the number of models on
-- the radio. At most one lcd.sizeText per face, once per build of the one view that asks.
function M.fitFont(availH, availW, text, maxFont)
  local first = 1
  if maxFont ~= nil then
    for i = 1, #FONTS do
      if FONTS[i] == maxFont then first = i break end
    end
  end
  for i = first, #FONTS do
    local w, h = rawSize(tostring(text or ""), FONTS[i])
    if h <= (availH + 2) and w <= availW then return FONTS[i] end
  end
  return FONTS[#FONTS]
end

-- ---------------------------------------------------------------------------
-- nodes
-- ---------------------------------------------------------------------------

function M.label(nodes, x, y, w, h, text, font, color, align)
  nodes[#nodes + 1] = {
    type = "label", x = x, y = y, w = w, h = h,
    text = text, font = font, color = color or M.C.text, align = align or CENTER
  }
end

function M.rect(nodes, x, y, w, h, color, filled, rounded, thickness)
  nodes[#nodes + 1] = {
    type = "rectangle", x = x, y = y, w = w, h = h,
    color = color, filled = filled and true or false,
    rounded = rounded or 0, thickness = thickness or (filled and 0 or 1)
  }
end

function M.hline(nodes, x, y, w, color)
  M.rect(nodes, x, y, w, 1, color or M.C.line, true)
end

-- Whether the firmware's own frame shows around the buttons, as the pilot chose it in the theme's
-- settings (`tap_frames`). Set at the start of every build, as the colour
-- scheme is, because one module serves the flight view, the statistics view and every view.
M.tapFrames = true

function M.applyFrames(themeConfig)
  M.tapFrames = not (type(themeConfig) == "table" and themeConfig.tap_frames == "off")
end

-- A press: a `button` the size of the area, filled in `fill`, and the answer. Everything the caller draws over it
-- has to be labels and lines -- on the full screen surface a rectangle takes a press and hands it
-- to its parent.
--
-- EdgeTX draws every button with a frame of its own: a 2 px border in the radio theme's secondary
-- colour, the light blue of the default theme, with rounded corners
-- (radio/src/gui/colorlcd/libui/button.cpp, etx_btn_style; etx_lv_theme.cpp, etx_std_settings,
-- PAD_BORDER). A Lua button takes no border parameter, its `color` is the fill alone, and no
-- other Lua object takes a press (radio/src/lua/lua_lvgl_widget.cpp, LvglWidgetTextButtonBase).
-- So the frame cannot be switched off from here, only covered: with `tapFrames` off the button
-- gets square corners (`cornerRadius`, in every firmware with LVGL for Lua) and four lines in its
-- fill colour lie exactly over the border. A 2 px line reaches one pixel above and left of its
-- coordinate and stops a pixel short of its end point, which is what the coordinates below allow
-- for. The focus outline the firmware draws OUTSIDE a focused button is not covered, so a button
-- reached with the rotary encoder still shows that it is.
function M.button(nodes, x, y, w, h, fill, press)
  local node = { type = "button", x = x, y = y, w = w, h = h, color = fill, press = press }
  nodes[#nodes + 1] = node
  if M.tapFrames then return node end
  node.cornerRadius = 0
  local x1, y1 = x + w - 1, y + h - 1
  local edges = {
    { { x, y + 1 }, { x + w, y + 1 } }, { { x, y1 }, { x + w, y1 } },
    { { x + 1, y }, { x + 1, y + h } }, { { x1, y }, { x1, y + h } },
  }
  for i = 1, 4 do
    nodes[#nodes + 1] = { type = "line", x = 0, y = 0, w = 0, h = 0, pts = edges[i], color = fill, thickness = 2 }
  end
  return node
end

-- ---------------------------------------------------------------------------
-- value getters
-- ---------------------------------------------------------------------------

local function num(value)
  return type(value) == "number" and value or nil
end

M.num = num

-- A reader of one numeric state field, nil for anything that is not a number: `num(state[key])`
-- with the test written out, because a getter calls its reader on every frame. What is stored is asked for: over a theme that
-- reads 0 for a value not read (widgets/dashboard/runtime.lua, stateCompatMeta) the suite's own pages draw a dash all the same.
function M.field(state, key)
  return function()
    local v = rawget(state, key)
    if type(v) ~= "number" then return nil end
    return v
  end
end

-- What a memo holds before its first reading: a table no reading can be equal to, so the first
-- call always formats and every later one costs a single comparison -- where a separate `primed`
-- flag would cost a second test on every frame.
local UNSET = {}
M.UNSET = UNSET

-- One formatted string per value change: the sweep calls these every frame, so the format
-- has to be gated on the reading actually having moved.
function M.getter(read, format)
  local last, cached = UNSET, nil
  return function()
    local v = read()
    if v == last then return cached end
    last = v
    cached = format(v)
    return cached
  end
end

-- A number printed at `places` decimals, "-" without one. Two memos: the reading itself, which a
-- value that has not moved passes in one comparison, and the reading rounded to the printed
-- precision, so a change too small to show hands back the string already standing instead of
-- formatting the same text again.
function M.scaledGetter(read, places)
  local scale = 10 ^ places
  local fmt = "%." .. tostring(places) .. "f"
  local lastRaw, lastScaled, cached = UNSET, UNSET, nil
  return function()
    local v = read()
    if v == lastRaw then return cached end
    lastRaw = v
    local s = nil
    if v ~= nil then s = math.floor(v * scale + 0.5) end
    if s == lastScaled then return cached end
    lastScaled = s
    if s == nil then
      cached = "-"
    else
      cached = string.format(fmt, s / scale)
    end
    return cached
  end
end

-- The cell count the battery figures are stated in: the flight controller's own where the
-- runtime has read it, otherwise derived from the theme's configured full-pack voltage. The
-- same rule the shipped themes' estimateCellCount applies, clamped to 1..14.
function M.cells(state)
  local c = tonumber(state and state.batteryCellCount)
  if c and c > 0 then
    c = math.floor(c + 0.5)
  else
    local cfg = state and state.themeConfig or nil
    local vMax = tonumber(cfg and cfg.v_max) or 25.2
    c = math.floor((vMax / 4.2) + 0.5)
  end
  if c < 1 then return 1 end
  if c > 14 then return 14 end
  return c
end

-- The cell count of the pack the flight that ended was flown on: the count the host takes at the
-- disarm together with the landing voltage (`state.lastFlightEndingCells`,
-- widgets/dashboard/runtime.lua, updateDerivedFlightState), or nil while it holds none -- in flight,
-- since the arm clears it, and after a landing on a pack that read 0 V. A figure of the ended
-- flight's record is divided by this count rather than by M.cells: the live count follows whatever
-- pack is plugged in after the landing. The host's own statistics box does the same
-- (widgets/dashboard/objects/text/stats.lua). Rounded and capped as M.cells is, so a label and a
-- gauge never disagree about the same count.
function M.flownCells(state)
  local c = tonumber(state and state.lastFlightEndingCells)
  if c == nil or c <= 0 then return nil end
  c = math.floor(c + 0.5)
  if c < 1 then return 1 end
  if c > 14 then return 14 end
  return c
end

function M.decimals(value, places)
  local v = num(value)
  if v == nil then return "-" end
  return string.format("%." .. tostring(places) .. "f", v)
end

function M.integer(value)
  local v = num(value)
  if v == nil then return "-" end
  return string.format("%d", math.floor(v + 0.5))
end

-- The flight controller runs a governor STATE machine in the DIRECT, ELECTRIC and NITRO modes
-- only. In OFF and LIMIT it never enters one, and the state sensor stands at its initial value
-- -- throttle off -- from power-up to the end of the flight. Read literally, this cell would
-- report a hovering helicopter as having its throttle off, with nothing on screen to say why.
--
-- So in those two the MODE is shown instead of the state. The rule is not invented here: it is
-- the one the host's own governor object applies, and `state.governorMode` is the field it
-- reads -- carried over from the mode the connect chain fetches once, and nil until that has
-- answered, in which case this cell shows the state.
--
-- The host's object has two further branches ahead of this one, an arming-disable reason and a
-- disarmed label. Neither is repeated here: a screen that draws with these helpers shows both in a
-- place of their own.
local GOV_MODE_OFF = 0
local GOV_MODE_LIMIT = 1

M.governorReading = Governor.reading

function M.governorText(state)
  -- The mode belongs in the memoised reading as much as the state does: a mode that arrives
  -- while the state has not moved would otherwise never reach the format path, and that is
  -- exactly the case this is for -- in OFF and LIMIT the state never moves again.
  --
  -- One number for the pair, so the getter still formats once per change and allocates
  -- nothing per frame. The state reaches 101 and the mode a handful, so 1000 keeps them
  -- apart; both are shifted by one so that "absent" is 0 rather than a valid reading.
  return M.getter(function()
    local mode = num(state.governorMode)
    local v = M.governorReading(state)
    return (mode and (math.floor(mode + 0.5) + 1) or 0) * 1000
      + (v and (math.floor(v + 0.5) + 1) or 0)
  end, function(packed)
    local mode = math.floor(packed / 1000) - 1
    local v = (packed % 1000) - 1
    -- The mode decides before the state does, because in these two there is no state to read.
    if mode == GOV_MODE_OFF then return M.T.gov_off end
    if mode == GOV_MODE_LIMIT then return M.T.gov_limit end
    if v < 0 then return "-" end
    return M.T.gov_states[v] or M.T.gov_unknown
  end)
end

-- Whether the arm state is known, by the rule of lib/armed.lua: nothing may call the model disarmed, ready or safe while it
-- is not. Ready needs the reasons against arming to have been read as well (`armDisableSeen`).
function M.armKnown(state)
  return state.rfConnected == true and Armed.isKnown(state)
end

function M.readyKnown(state)
  return M.armKnown(state) and state.armDisableSeen == true
end

-- The arm state in a word: "No FC connected" while no flight controller answers and a dash until the state was read, since
-- "Disarmed" would be a claim. An armed model stays "Armed" while a reading is refused.
function M.armedText(state)
  return function()
    if state.rfConnected ~= true then return M.T.no_fc end
    if state.armed then return M.T.armed end
    if not Armed.isKnown(state) then return "-" end
    return M.T.disarmed
  end
end

-- The throttle cell: "**" without a link, "Safe" while disarmed, a dash while that is not known, and the throttle only once
-- the model is armed. One number for the four cases, so the getter formats once per change: -3 not known, -2 no link,
-- -1 disarmed, else the rounded percentage.
function M.throttleText(state)
  return M.getter(function()
    if state.rfConnected ~= true then return -2 end
    if state.armed ~= true then return Armed.isKnown(state) and -1 or -3 end
    local v = num(rawget(state, "throttlePercent"))
    if v == nil then return nil end
    return math.floor(v + 0.5)
  end, function(v)
    if v == -2 then return M.T.throttle_unknown end
    if v == -1 then return M.T.throttle_safe end
    if v == -3 then return "-" end
    if v == nil then return "--" end
    return string.format("%d%%", v)
  end)
end

-- ---------------------------------------------------------------------------
-- colours of a reading
-- ---------------------------------------------------------------------------

-- The two temperature ladders, and the reason this is one row rather than four. An ESC warning,
-- an ESC critical, an MCU warning and an MCU critical are four numbers for one intention -- "tell
-- me when it is getting hot" -- and four rows of a settings page for a pilot who has no reason to
-- hold an opinion about any of them separately. What he is actually choosing is whether the
-- temperatures are coloured at all, and how early; the four numbers follow from that. `early` is
-- the `standard` ladder moved down by a class.
--
-- The limits are not derivable: nothing the flight controller or the host publishes to a theme
-- says what this controller's temperature limit is -- the derived readings the host resolves
-- carry a current limit and no thermal one -- so a control is unavoidable. Off is the default:
-- no colour.
local TEMP_LADDERS = {
  standard = { esc = { 90, 110 }, mcu = { 75, 90 } },
  early    = { esc = { 80, 100 }, mcu = { 65, 80 } },
}

-- The colour of a temperature row, or nil where the pilot has left the rows uncoloured -- and
-- nil is the point: the row then carries no colour closure at all, so the setting costs nothing
-- per frame instead of costing a comparison that can never fire.
function M.tempColor(id, state, which, field)
  local ladder = TEMP_LADDERS[id]
  if ladder == nil then return nil end
  local warn, crit = ladder[which][1], ladder[which][2]
  return function()
    local v = num(state[field])
    if v == nil then return M.C.text end
    if v >= crit then return M.C.crit end
    if v >= warn then return M.C.warn end
    return M.C.text
  end
end

-- The two arm-state colour schemes a pilot chooses between, stored under `arm_colors`: `amber` is armed in
-- the warn colour and disarmed in the label colour, `signal` armed green and disarmed in the warning red.
-- Which one stands without a choice is the theme's (`M.ARM_COLORS_DEFAULT`): they do not agree on it.
-- Resolved per frame rather than captured at build time, so one setting rules every place that asks here.
--
-- Answers the armed colour and the disarmed colour. M.C is indexed at call time, so nothing
-- here can hold a colour the theme has stopped painting with.
function M.armColors(state)
  local cfg = state.themeConfig
  local id = cfg and cfg.arm_colors
  if id ~= "amber" and id ~= "signal" then id = M.ARM_COLORS_DEFAULT end
  if id == "signal" then return M.C.ok, M.C.warning end
  return M.C.warn, M.C.label
end

-- "No FC connected" and the dash of a state that was not read are muted, in the placeholder colour: neither is an arm state.
function M.armedColor(state)
  return function()
    if state.rfConnected ~= true then return M.C.disabled end
    local armedCol, disarmedCol = M.armColors(state)
    if state.armed then return armedCol end
    if not Armed.isKnown(state) then return M.C.disabled end
    return disarmedCol
  end
end

-- The main pack gone while the flight controller still answers on its BEC. `mainPowerLost` is a
-- plain field of the host's state (widgets/dashboard/runtime.lua, from the same test the spoken
-- announcement uses) rather than a box source, so it costs nothing to read and needs no
-- declaration. It is read with `== true` everywhere, so a host without the field draws exactly
-- what it would draw with the pack present.
--
-- It is not the same fact as "the pack is low": a reading that is no longer being measured shows
-- no level at all, and without the colour that is indistinguishable from a model with no fuel sensor.
--
-- The colour a reading taken from the main pack is drawn in: critical while the pack is gone,
-- otherwise whatever the caller would have used. One test per frame, no allocation.
function M.packColor(state, base)
  return function()
    if state.mainPowerLost == true then return M.C.crit end
    if type(base) == "function" then return base() end
    return base or M.C.text
  end
end

-- The fuel reading, or nil before the host has seen one. The host seeds `state.fuel` with 0 and
-- sets `fuelTelemetrySeen` only once a fuel source has produced a number (runtime.lua,
-- readTelemetry), and clears both again on a disconnect. Read off the value alone, a model that
-- has not reported yet would draw an empty pack in the critical colour. The suite's fuel
-- announcements wait for the same flag (lib/audio.lua).
function M.fuel(state)
  if state.fuelTelemetrySeen ~= true then return nil end
  return num(state.fuel)
end

-- The fuel reading, decoded once per value change and shared by every node that follows it, so the colour is computed once per change rather than
-- once per node per frame, and no two of them can disagree about it. The two steps are the theme's
-- (`M.fuelSteps`).
function M.fuelLevel(state)
  local last, lastNotFull, lastColor = UNSET, nil, M.C.empty
  -- The steps are settings, read once here, when the view is built: the host rebuilds the
  -- theme when its settings change, so no frame reads the configuration.
  local low, crit = M.fuelSteps(state)
  return function()
    -- With the main pack gone the fuel figure is not low, it is no longer being measured:
    -- the fill empties rather than freezing on the last reading it took.
    --
    -- Written out rather than as `cond and nil or value`: that idiom cannot yield nil in Lua --
    -- `true and nil` is false, so the `or` arm runs and the reading comes back anyway.
    --
    -- M.fuel is written out here too: this closure is asked in every frame.
    local p = nil
    if state.fuelTelemetrySeen == true and state.mainPowerLost ~= true then
      p = state.fuel
      if type(p) ~= "number" then p = nil end
    end
    -- The host's verdict on the pack that was plugged in (`packNotFull`, judged once per
    -- connection). It is part of the key as well as the reading: it arrives after the first fuel
    -- reading, because it waits for the battery configuration over MSP, and a key on the reading
    -- alone would keep the colour decided before it for as long as the reading stands still.
    local notFull = state.packNotFull == true
    if p == last and notFull == lastNotFull then return p, lastColor end
    last, lastNotFull = p, notFull
    -- Critical at or below the red step, low at or below the yellow step. Above that, orange for
    -- a pack that was not full when it was plugged in and green for one that was: low and
    -- critical say more about the pack in hand than how it started, so they come first.
    if p == nil then lastColor = M.C.empty
    elseif p <= crit then lastColor = M.C.bar_crit
    elseif p <= low then lastColor = M.C.bar_low
    elseif notFull then lastColor = M.C.bar_warn
    else lastColor = M.C.bar_ok end
    return p, lastColor
  end
end

-- The colours of a gauge's segments: called once for each threshold, in drawing order. The first answer is the colour of the
-- segment, the second that of a part drawn over it. The first segment's colour asks for the level in every frame and all behind
-- it go by that answer, since EdgeTX asks the nodes of a page in the order they were made, on the build as well
-- (radio/src/lua/lua_lvgl_widget.cpp, callRefs). So the level is worked out once a frame.
function M.fuelSegments(state, empty)
  local level = M.fuelLevel(state)
  local reading, fill, first = nil, nil, true
  return function(threshold)
    local function color()
      if reading ~= nil and reading >= threshold then return fill end
      return empty
    end
    if not first then return color, color end
    first = false
    return function()
      reading, fill = level()
      return color()
    end, color
  end
end

-- ---------------------------------------------------------------------------
-- arming, and the model's name
-- ---------------------------------------------------------------------------

-- The readable names in bit order, for a caller that prepares something per name at build time.
function M.armFlagNames()
  local out = {}
  for b = 0, 26 do out[#out + 1] = M.T.arm_flags[b] end
  return out
end

-- The flags as a number that is not negative, whatever sign the sensor gave bit 31.
local function flagBits(v)
  v = math.floor(v)
  if v < 0 then v = v + 4294967296 end
  return v
end

-- The readable names of the reasons that block arming, as a list, or nil -- for the statistics
-- bar, which shows them one at a time, and the status view. Decoded once per value change.
function M.armDisableList(state)
  local last, list, primed = nil, nil, false
  return function()
    local v = num(state.armDisableFlags)
    if primed and v == last then return list end
    last, primed, list = v, true, nil
    if v == nil or v == 0 then return nil end
    v = flagBits(v)
    local out = {}
    for b = 0, 26 do
      if v % 2 == 1 then out[#out + 1] = M.T.arm_flags[b] or ("Flag " .. b) end
      v = math.floor(v / 2)
      if v == 0 then break end
    end
    if #out > 0 then list = out end
    return list
  end
end

function M.modelName(state)
  return M.getter(function()
    local derived = state.derived
    return (derived and (derived.model_name or derived.edgetx_model_name)) or nil
  end, function(v)
    if type(v) == "string" and v ~= "" then return v end
    return M.T.model_fallback
  end)
end

-- ---------------------------------------------------------------------------
-- the link
-- ---------------------------------------------------------------------------

-- A table of their own: Lua doubles a table that outgrows 64 fields, and a theme's M stands about there.
M.link = {}

-- The signal strength as the bar shows it: the headroom of a reading in dBm above the
-- sensitivity floor of the air rate the link runs, as a percentage of the window up to -40 dBm.
-- Nil without a reading or without a known floor, which the bar draws as an empty track.
local RSSI_TOP = -40
function M.link.rssiPercent(dbm, floor)
  if type(dbm) ~= "number" or dbm == 0 then return nil end
  if type(floor) ~= "number" or floor >= RSSI_TOP then return nil end
  local r = math.min(dbm, RSSI_TOP)
  local p = 100 * (r - floor) / (RSSI_TOP - floor)
  if p < 0 then p = 0 elseif p > 100 then p = 100 end
  return math.floor(p)
end

-- The link quality in per cent, nil without one. The search for the link's sensor ends in 1RSS and 2RSS, which carry a signal
-- strength in dBm: `state.lq` is that then, and no quality (`state.lqSource`, widgets/dashboard/runtime.lua).
function M.link.quality(state)
  local v = rawget(state, "lq")
  if type(v) ~= "number" or state.lqSource == "1RSS" or state.lqSource == "2RSS" then return nil end
  return v
end

-- The warning and critical steps of one announcement's levels (`state.alerts`, which the host
-- resolves when it builds the theme), or nil where it publishes none for that announcement -- a
-- bar then draws without steps rather than at a guessed one. The steps hold whether or not the
-- announcement itself is switched on: the bar colours the reading either way.
function M.link.alertSteps(state, key)
  local alerts = state and state.alerts
  local levels = type(alerts) == "table" and alerts[key] or nil
  if type(levels) ~= "table" then return nil end
  local warn, crit = tonumber(levels.warn), tonumber(levels.critical)
  if warn == nil or crit == nil then return nil end
  return warn, crit
end

-- Whether the host has seen a second receiver antenna: its `link_diversity` reading, which it
-- latches for the link. A build-time reading, and a term of the render key, so the fourth bar
-- appears with a rebuild once the host has seen the second antenna.
function M.link.diversity(state)
  local d = state and state.derived
  local v = d and d.link_diversity
  return v == true or (type(v) == "number" and v ~= 0)
end

return M
