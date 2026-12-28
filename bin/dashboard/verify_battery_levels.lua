-- When the battery on the dashboard turns yellow and red: one pair for the radio (Settings > Dashboard > Theme), handed to
-- every theme as `state.fuelLevels`, and the pairs a pilot has set in a theme that has its own. Offline, through the real
-- theme modules, the real object renderers and the real settings library. Run from the repository root:
--
--   lua5.3 bin/dashboard/verify_battery_levels.lua [--verbose | --census | --self-test]
--
-- 1. Every shipped theme that colours the battery percentage, drawn at each reading from 0 to 100: where it changes colour.
-- 2. The pair out of the radio's settings: the standard, whatever cannot be a level, red above yellow.
-- 3. The suite's own percentage arcs: the battery takes the pair, every other reading does not, and a box that says its own
--    levels or colours keeps them.
-- 4. What a value a theme stored for itself means, by the file it stands in.
-- 5. The rows a pilot sets the levels with, on Settings > Dashboard > Theme and on the themes' own pages, and what they store.
--
-- --census prints where each theme changes colour with nothing set, and checks nothing. --self-test breaks the code, one
-- change at a time in a run of its own (--broken <n>), and every change has to fail a check.
-- Exit status: 0 green, 1 failed expectations.

local verbose, census = arg[1] == "--verbose", arg[1] == "--census"

local API, LIB = "widgets/dashboard/theme_api.lua", "app/pages/settings/dashboard/lib.lua"
local ROWS, PAGE = "app/pages/settings/dashboard/battery_levels.lua", "app/pages/settings/dashboard/theme/page.lua"
local BROKEN = { -- { what, file, from, to }
  { "red above yellow handed on", API, "if critical > low then critical = low end", "" },
  { "another standard", API, "M.FUEL_LOW, M.FUEL_CRITICAL = 30, 15", "M.FUEL_LOW, M.FUEL_CRITICAL = 30, 10" },
  { "levels kept although the radio's setting has changed", API, "kept[4] == low and ", "" },
  { "the levels kept in two steps, with a stop between them", LIB, "        last = { low, critical, ownLow, ownCritical }\n        levels.last = last\n",
    "        last = last or {}\n        levels.last = last\n        last[1], last[2] = low, critical\n        last[3], last[4] = ownLow, ownCritical\n" },
  { "a theme's levels kept although its file has changed", LIB, "if not last or last[1] ~= low or last[2] ~= critical then", "if not last then" },
  { "every percentage arc on the battery's levels", "widgets/dashboard/objects/gauge.lua", '(source == "smartfuel" or source == "fuel") and state', "state" },
  { "the box's own level behind the radio's", "widgets/dashboard/objects/gauge.lua", "tonumber(box and box.alertpct) or levels and levels.critical or 15",
    "levels and levels.critical or tonumber(box and box.alertpct) or 15" },
  { "the earlier version's start taken for a choice", LIB, "if plainLow == levels[3] and plainCritical == levels[4] then return nil end", "" },
  { "each value of the radio's old pair judged alone", LIB, "plainLow == levels[3] and plainCritical == levels[4]", "key == levels[1] and plainLow == levels[3] or key == levels[2] and plainCritical == levels[4]" },
  { "a model's value compared with the radio's as it is stored", LIB, "local standard = M.radioThemeValue(global, path, k)", "local standard = global[key]" },
  { "a model's chosen level compared with the radio's as it is stored", "app/pages/settings/dashboard/theme_settings_io.lua",
    "local standard = dashboard.radioThemeValue(global, path, k)", "local standard = global[key]" },
  { "the numbers of a pilot's own theme read as the shipped ones'", LIB, "  local levels = THEME_LEVELS[path]\n  if not levels or",
    '  local levels = THEME_LEVELS[(string.gsub(path, "^user", "system"))]\n  if not levels or' },
  { "the radio's old numbers handed on as they are stored", LIB, "return plainLow .. \"%\", plainCritical .. \"%\"", "return low, critical" },
  { "a chosen level stored without its sign", ROWS, 'common and value .. "%" or value', "common and tostring(value) or value" },
  { "red set above yellow", ROWS, "value = math.min(value, limit())", "value = value" },
  { "an open red field with the figure it is turned to", ROWS, 'return math.min(value, limit()) .. " %"', 'return value .. " %"' },
  { "red shown as it is stored", ROWS, "math.min(own or ThemeApi.FUEL_CRITICAL, low())", "own or ThemeApi.FUEL_CRITICAL" },
  { "the page going on from more than it saved", PAGE, "  ui.config.battery_critical = critical\n", "" },
  { "the levels written by every save", PAGE, "local chosen = low ~= start.low or critical ~= start.critical", "local chosen = true" },
  { "a changed level that does not count as a change", PAGE, "{ changed = ui.runtime.markValueChanged,", "{" },
  { "@AERC with a level of its own", "widgets/dashboard/themes/@aerc/common.lua", "value = yellowLevel", "value = 45" },
  { "@Kevd with a level of its own", "widgets/dashboard/themes/@kevd/layout.lua", "state.fuelLevels.low", "50" },
}

if arg[1] == "--self-test" then
  local missed = 0
  for i, change in ipairs(BROKEN) do
    -- 1 is a failed check; anything else is no verdict.
    local _, how, code = os.execute((arg[-1] or "lua5.3") .. " bin/dashboard/verify_battery_levels.lua --broken " .. i .. " > /dev/null")
    local caught = how == "exit" and code == 1
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. change[1])
  end
  print(string.format("battery levels self-test: %d changes, %d missed", #BROKEN, missed))
  os.exit(missed == 0 and 0 or 1)
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
Stubs.install(".")
Stubs.reset()

local broken = arg[1] == "--broken" and assert(BROKEN[tonumber(arg[2])], "no such change") or nil
if broken then
  local plain = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, -#broken[2] - 1) ~= "/" .. broken[2] then return plain(path, mode) end
    local f = assert(io.open("src/rfsuite/" .. broken[2], "rb"))
    local text = string.gsub(f:read("a"), "\r\n", "\n")
    f:close()
    local first, last = string.find(text, broken[3], 1, true)
    if not first or string.find(text, broken[3], last + 1, true) then print("not found exactly once: " .. broken[3]) os.exit(3) end
    broken.applied = true
    return assert(load(string.sub(text, 1, first - 1) .. broken[4] .. string.sub(text, last + 1), "@" .. path))
  end
end

local failures, checks = 0, 0
local function check(ok, what, got)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what .. (got ~= nil and (": " .. tostring(got)) or ""))
  elseif verbose then
    print("ok   " .. what)
  end
end

local require = _G.rfsuite.require
local THEMES = "widgets/dashboard/themes/"
local Engine = require("widgets/dashboard/engine.lua")
local Utils = require("widgets/dashboard/objects/common.lua")
local Gauge = require("widgets/dashboard/objects/gauge.lua")
assert(type(Engine) == "table" and type(Gauge) == "table" and type(Utils) == "table", "the renderers did not load")

local function value(v)
  if type(v) == "function" then return v() end
  return v
end

-- ---------------------------------------------------------------------------
-- 1. Where each theme changes colour
-- ---------------------------------------------------------------------------

local PHASES = { "preflight", "inflight", "postflight" }
local ZONES = { { w = 800, h = 480 }, { w = 480, h = 320 }, { w = 480, h = 272 } }
local MIN_FUEL = Utils.statFields("smartfuel", "min")

-- The state of a dashboard whose battery stands at `state.derived.smartfuel`; `pair` as the suite hands it over.
local function newState(zone, pair, config)
  return { zoneW = zone.w, zoneH = zone.h, zoneX = 0, zoneY = 0, themeConfig = config or {}, fuelTelemetrySeen = true,
    fuelLevels = pair and { low = pair[1], critical = pair[2] } or nil, scheme = "light", units = { temperature = "C", altitude = "m" },
    voltage = 24, batteryCellCount = 6, derived = {}, flight = { armed = false, current = {}, last = {} } }
end
local function setReading(state, percent)
  state.fuel, state.derived.smartfuel, state.derived.fuel = percent, percent, percent
  state.flight.last[MIN_FUEL] = percent
end

-- What a box shows the battery with: the value arc, the filled bar, or the number of a text box.
local function colourOf(box, nodes)
  for _, n in ipairs(nodes) do
    if box.type == "gauge" and ((n.type == "arc" and type(n.endAngle) == "function")
      or (n.type == "rectangle" and type(n.size) == "function")) then return value(n.color) end
    if box.type ~= "gauge" and n.type == "label" and type(n.text) == "function" then return value(n.color) end
  end
end

-- The highest readings of the first and of the second colour, counted from an empty battery: red and yellow.
local function steps(colourAt)
  local found, last = {}, nil
  for percent = 0, 100 do
    local colour = colourAt(percent)
    if percent > 0 and colour ~= last then found[#found + 1] = percent - 1 end
    last = colour
  end
  return table.concat(found, " ")
end

-- Every place `name` shows the battery in colour, as { where, steps }.
local FREE = { urban = true, deck = true, grid = true }
local function places(name, pair, config)
  local out = {}
  for _, zone in ipairs(ZONES) do
    if FREE[name] then
      -- One closure is asked by every gauge, card and view of these themes (Common.fuelLevel).
      local Common = require(THEMES .. name .. "/common.lua")
      local state = newState(zone, pair, config)
      local level = Common.fuelLevel(state)
      out[#out + 1] = { "every page", steps(function(percent)
        setReading(state, percent)
        local _, colour = level()
        return colour
      end) }
    else
      for _, phase in ipairs(PHASES) do
        local theme = require(THEMES .. name .. "/" .. phase .. ".lua")
        local state = newState(zone, pair, config)
        for _, box in ipairs(Utils.resolveValue(theme.boxes, nil, state) or {}) do
          if type(box) == "table" and (box.source == "smartfuel" or box.source == "fuel")
            and (box.type == "gauge" or box.thresholds) then
            setReading(state, 100)
            local build = Engine.beginBuild({ x = 0, y = 0, w = zone.w, h = zone.h }, state, { layout = theme.layout, boxes = { box } })
            local one = { rects = build.rects, nodes = {}, cursor = 1 }
            Engine.stepBuild(one, state, 1)
            out[#out + 1] = { phase .. " " .. zone.w .. "x" .. zone.h, steps(function(percent)
              setReading(state, percent)
              return colourOf(box, one.nodes)
            end) }
          end
        end
      end
    end
  end
  return out
end

-- How many places each theme has at the three sizes: a theme whose battery is not found any more fails here.
local SHOWN = { urban = 3, deck = 3, grid = 3, ["@kse4"] = 9, ["@kse5"] = 9, ["@kevd"] = 9, ["@aerc"] = 6, ["@srb-rc"] = 6,
  rfstatus = 3, ["@rt-rc"] = 6 }
local NAMES = {}
for name in pairs(SHOWN) do NAMES[#NAMES + 1] = name end
table.sort(NAMES)

if census then
  local _, _, levels = require(API).choices(nil)
  for _, name in ipairs(NAMES) do
    local seen, list = {}, {}
    local found = places(name, levels and { levels.low, levels.critical })
    for _, place in ipairs(found) do
      if not seen[place[2]] then seen[place[2]] = true list[#list + 1] = place[2] end
    end
    print(string.format("%-9s %d places, red up to and yellow up to: %s", name, #found, table.concat(list, " | ")))
  end
  os.exit(0)
end

for _, name in ipairs(NAMES) do
  for _, pair in ipairs({ { 30, 15 }, { 60, 40 } }) do
    local found = places(name, pair)
    check(#found == SHOWN[name], name .. ": the places that show the battery", #found)
    for _, place in ipairs(found) do
      check(place[2] == pair[2] .. " " .. pair[1],
        string.format("%s, %s: red up to %d, yellow up to %d", name, place[1], pair[2], pair[1]), place[2])
    end
  end
end

-- A theme's own pair goes over the radio's, whole or one of the two, and red is drawn at yellow where it stands above it.
for _, name in ipairs({ "urban", "deck", "grid", "@kse4" }) do
  local low = name == "@kse4" and "fuel_warn" or "fuel_low"
  for _, case in ipairs({ { "45%", "35%", "35 45" }, { "suite", "35%", "30" }, { "suite", "10%", "10 30" }, { "50%", "suite", "15 50" },
    { "10%", "suite", "10" }, { "suite", "suite", "15 30" }, { "20%", "0%", "0 20" }, { "30%", "40%", "30" }, { "nonsense", "%", "15 30" } }) do
    for _, place in ipairs(places(name, { 30, 15 }, { [low] = case[1], fuel_crit = case[2] })) do
      check(place[2] == case[3], string.format("%s, %s, own %s and %s: %s", name, place[1], case[1], case[2], case[3]), place[2])
    end
  end
end

-- ---------------------------------------------------------------------------
-- 2. The pair out of the radio's settings
-- ---------------------------------------------------------------------------

local ThemeApi = require("widgets/dashboard/theme_api.lua")
local function handed(low, critical)
  local _, _, levels = ThemeApi.choices({ dashboard = { battery_low = low, battery_critical = critical } })
  return math.type(levels.low) == "integer" and math.type(levels.critical) == "integer" and levels.critical .. " " .. levels.low or "no whole numbers"
end
for name, preferences in pairs({ ["no settings"] = false, ["no section"] = {}, ["a section that is none"] = { dashboard = 5 }, ["an empty section"] = { dashboard = {} } }) do
  local _, _, levels = ThemeApi.choices(preferences)
  check(levels.low == 30 and levels.critical == 15, name .. ": 30 and 15")
end
for _, case in ipairs({ { 60, 40, "40 60" }, { "60", "40", "40 60" }, { 60, nil, "15 60" }, { nil, 5, "5 30" }, { 10, nil, "10 10" }, { 20, 50, "20 20" },
  { 0, 0, "0 0" }, { 70, 10, "10 70" }, { 20, 10, "10 20" }, { 20, 5, "5 20" }, { 100, 100, "100 100" }, { 140, -3, "0 100" }, { 33.7, 12.2, "12 33" }, { "x", true, "15 30" }, { 0 / 0, 0 / 0, "15 30" } }) do
  local got = handed(case[1], case[2])
  check(got == case[3], "battery_low " .. tostring(case[1]) .. ", battery_critical " .. tostring(case[2]) .. ": " .. case[3], got)
end

-- ---------------------------------------------------------------------------
-- 3. The suite's percentage arcs
-- ---------------------------------------------------------------------------

local function arcSteps(source, pair, extra, stat)
  local box = { type = "gauge", subtype = "arc", source = source, unit = "%", min = 0, max = 100 }
  for k, v in pairs(extra or {}) do box[k] = v end
  local state, nodes = newState(ZONES[1], pair), {}
  Gauge.render(nodes, { x = 0, y = 0, w = 200, h = 100 }, box, state)
  return steps(function(percent)
    setReading(state, stat and 100 - percent or percent)
    state.derived.link = percent
    state.flight.last[MIN_FUEL] = percent
    return colourOf(box, nodes)
  end)
end
for _, case in ipairs({
  { "the battery, nothing handed over", "smartfuel", nil, nil, "15 30" }, { "the battery at the standard", "smartfuel", { 30, 15 }, nil, "15 30" },
  { "the battery", "smartfuel", { 60, 40 }, nil, "40 60" }, { "the battery by the plain sensor", "fuel", { 60, 40 }, nil, "40 60" },
  { "the least battery of the flight", "smartfuel", { 60, 40 }, { stattype = "min" }, "40 60" },
  { "another percentage", "link", { 60, 40 }, nil, "15 30" },
  { "a box with levels of its own", "smartfuel", { 60, 40 }, { alertpct = 5, warnpct = 12 }, "5 12" },
  { "a box with thresholds of its own", "smartfuel", { 60, 40 }, { thresholds = { { value = 7, fillcolor = RED }, { value = 100, fillcolor = BLUE } } }, "7" },
  { "a box with a colour of its own", "smartfuel", { 60, 40 }, { fillcolor = BLUE }, "" },
}) do
  local got = arcSteps(case[2], case[3], case[4])
  check(got == case[5], "arc, " .. case[1] .. ": " .. case[5], got)
end

-- ---------------------------------------------------------------------------
-- 4. What a stored value means
-- ---------------------------------------------------------------------------

local Lib = assert(loadScript(_G.rfsuite.paths.core .. "/app/pages/settings/dashboard/lib.lua", "t"))()

-- The section of a settings file with these two values of a theme.
local function section(path, lowKey, pair, extra)
  local out = {}
  for k, v in pairs(extra or {}) do out[k] = v end
  if pair then out[Lib.themeConfigKey(path, lowKey)], out[Lib.themeConfigKey(path, "fuel_crit")] = pair[1], pair[2] end
  return out
end
-- Red and yellow as the theme draws them with 30 and 15 (or `common`) set for the radio.
local function drawn(name, radio, model, common, path)
  local lowKey = name == "@kse4" and "fuel_warn" or "fuel_low"
  path = path or "system/" .. name
  local config = Lib.getThemeConfig({ dashboard = section(path, lowKey, radio) }, path, {},
    model and { dashboard = section(path, lowKey, model, { overrides = model.off ~= true }) } or nil)
  local pair = common or { 30, 15 }
  local low, critical
  local state = newState(ZONES[1], pair, config)
  local Common = require(THEMES .. name .. "/common.lua")
  if name == "@kse4" then low, critical = Common.fuelLevels(Common.grid(state, 16, 12, 4)) else low, critical = Common.fuelSteps(state) end
  return critical .. " " .. low
end

local OWN = { -- { what, radio's file, model's file, red and yellow }
  { "nothing stored", nil, nil, "15 30" },
  { "radio: the pair the earlier version started with", { "20", "0" }, nil, "15 30" },
  { "radio: the same as numbers", { 20, 0 }, nil, "15 30" },
  { "radio: yellow alone, as started with", { "20" }, nil, "15 30" },
  { "radio: yellow changed", { "35", "0" }, nil, "0 35" },
  { "radio: red changed", { "20", "10" }, nil, "10 20" },
  { "radio: both changed", { "45", "35" }, nil, "35 45" },
  { "radio: red above yellow by hand", { "20", "50" }, nil, "20 20" },
  { "radio: yellow alone, changed", { "35" }, nil, "0 35" },
  { "radio: today's form, the old pair chosen", { "20%", "0%" }, nil, "0 20" },
  { "radio: today's form, one follows", { "suite", "10%" }, nil, "10 30" },
  { "radio: today's form, both follow", { "suite", "suite" }, nil, "15 30" },
  { "model: nothing of its own", { "45", "35" }, {}, "35 45" },
  { "model: one value over the radio's", { "45", "35" }, { "60" }, "35 60" },
  { "model: the old start value over another of the radio's", { "45", "10" }, { "20" }, "10 20" },
  { "model: red 0 over another of the radio's", { "45", "10" }, { nil, "0" }, "0 45" },
  { "model: one value, the radio's pair as started with", { "20", "0" }, { "40" }, "15 40" },
  { "model: follows the radio's pair again", { "45", "10" }, { "suite", "suite" }, "15 30" },
  { "model: its settings switched off", { "45", "10" }, { "60", "50", off = true }, "10 45" },
  { "model: today's form over the old one", { "45", "10" }, { "20%" }, "10 20" },
}
for _, name in ipairs({ "urban", "deck", "grid" }) do
  for _, case in ipairs(OWN) do
    local got = drawn(name, case[2], case[3])
    check(got == case[4], name .. ", " .. case[1] .. ": " .. case[4], got)
  end
end
for _, case in ipairs({
  { "nothing stored", nil, nil, "15 30" }, { "radio: the pair the earlier version started with", { 45, 25 }, nil, "15 30" },
  { "radio: yellow changed", { 60, 25 }, nil, "25 60" }, { "radio: 45 and 35", { 45, 35 }, nil, "35 45" },
  { "radio: 20 and 0 is a choice here", { 20, 0 }, nil, "0 20" },
  { "radio: out of order by hand", { 20, 30 }, nil, "20 20" }, { "radio: both alike by hand", { 40, 40 }, nil, "40 40" },
  { "model: the old start value", { 60, 40 }, { 45 }, "40 45" }, { "the suite's pair at 30 and 30", nil, nil, "30 30", { 30, 30 } },
}) do
  local got = drawn("@kse4", case[2], case[3], case[5])
  check(got == case[4], "@kse4, " .. case[1] .. ": " .. case[4], got)
end
-- One value of each form, as only a file edited by hand has them: the dashboard, which reads without defaults, and the settings
-- page, which reads with its own, say the same.
for _, case in ipairs({ { "suite", "10", "suite 10%" }, { "20", "suite", "20% suite" }, { "suite", "0", "suite 0%" }, { nil, "0", "suite suite" }, { "20", nil, "suite suite" } }) do
  local prefs, path = { dashboard = section("system/urban", "fuel_low", { case[1], case[2] }) }, "system/urban"
  for name, defaults in pairs({ dashboard = {}, page = { fuel_low = "suite", fuel_crit = "suite" } }) do
    local config = Lib.getThemeConfig(prefs, path, defaults, nil)
    local got = tostring(config.fuel_low or "suite") .. " " .. tostring(config.fuel_crit or "suite")
    check(got == case[3], "the " .. name .. " reads " .. tostring(case[1]) .. " and " .. tostring(case[2]) .. " as " .. case[3], got)
  end
end

-- A stop at the instruction limit anywhere in the read, on a radio with nothing to spare: the next read is right all the same.
do
  local path, wrong, stops = "system/urban", 0, 0
  local own = { dashboard = section(path, "fuel_low", { "35", "10" }) }
  for at = 1, 400 do
    local lib = assert(loadScript(_G.rfsuite.paths.core .. "/app/pages/settings/dashboard/lib.lua", "t"))()
    lib.getThemeConfig({ dashboard = section(path, "fuel_low", { "20", "0" }) }, path, {}, nil)
    local n = 0
    local whole = pcall(function()
      debug.sethook(function() n = n + 1 if n == at then debug.sethook() error("CPU limit", 0) end end, "", 1)
      lib.getThemeConfig(own, path, {}, nil)
      debug.sethook()
    end)
    debug.sethook()
    if whole then break end
    stops = stops + 1
    local config = lib.getThemeConfig(own, path, {}, nil)
    if config.fuel_low ~= "35%" or config.fuel_crit ~= "10%" then wrong = wrong + 1 end
  end
  check(stops > 40, "control: the read was stopped at each of its steps", stops)
  check(wrong == 0, "a read that was stopped leaves the next one right", wrong .. " of " .. stops)
end

-- A theme of the pilot's own under the same names: its numbers are its own, whatever they are.
check(drawn("urban", { "20", "0" }, nil, nil, "user/urban") == "0 20", "a copy among the pilot's own themes keeps the pair it stored")
do
  local own = section("user/urban", "fuel_low", { "20", "0" })
  local standard = Lib.radioThemeValue(own, "user/urban", "fuel_low")
  check(standard == "20", "and a model's value is compared with it as it is stored", standard)
  local config = Lib.getThemeConfig({ dashboard = section("user/mine", "fuel_low", { "20", 0 }) }, "user/mine", {}, nil)
  check(config.fuel_low == "20" and config.fuel_crit == 0, "a theme of the pilot's own is handed what it stored, as it stored it")
end

-- A model's page saves what differs from the radio's, compared as the values are read, and nothing it was not told.
do
  local path = "system/urban"
  local low, critical = Lib.themeConfigKey(path, "fuel_low"), Lib.themeConfigKey(path, "fuel_crit")
  local defaults = { fuel_low = "suite", fuel_crit = "suite" }
  local function saved(radio, model, values)
    local prefs, modelPrefs = { dashboard = section(path, "fuel_low", radio) }, { dashboard = section(path, "fuel_low", model, { overrides = true }) }
    Lib.setEditScope("model")
    local config = Lib.getThemeConfig(prefs, path, defaults, modelPrefs)
    for k, v in pairs(values or {}) do config[k] = v end
    Lib.setThemeConfig(prefs, path, config, modelPrefs, nil, defaults)
    Lib.setEditScope(nil)
    return tostring(modelPrefs.dashboard[low]) .. " " .. tostring(modelPrefs.dashboard[critical])
  end
  for _, case in ipairs({
    { "untouched over the old start pair", { "20", "0" }, nil, nil, "nil nil" }, { "untouched over the radio's own old numbers", { "45", "10" }, nil, nil, "nil nil" },
    { "20 chosen over the old start pair", { "20", "0" }, nil, { fuel_low = "20%" }, "20% nil" },
    { "0 chosen for red over the old start pair", { "20", "0" }, nil, { fuel_crit = "0%" }, "nil 0%" },
    { "the radio's own old number chosen", { "45", "10" }, { "60" }, { fuel_low = "45%" }, "nil nil" },
    { "back to the suite's over the radio's own", { "45", "10" }, { "60" }, { fuel_low = "suite" }, "suite nil" },
    { "back to the suite's over the old start pair", { "20", "0" }, { "60" }, { fuel_low = "suite" }, "nil nil" },
  }) do
    local got = saved(case[2], case[3], case[4])
    check(got == case[5], "a model's save, " .. case[1] .. ": " .. case[5], got)
  end
  -- The list of a model's own values names the radio's value the same way.
  local themes = { { path = path, name = "Urban" } }
  local rows = Lib.listModelOverrides({ dashboard = section(path, "fuel_low", { "20", "0" }) }, { dashboard = section(path, "fuel_low", { "40" }) }, themes)
  check(#rows == 1 and rows[1].standard == nil, "the list of a model's values: the old start pair is no value of the radio's", rows[1] and rows[1].standard)
  rows = Lib.listModelOverrides({ dashboard = section(path, "fuel_low", { "45", "0" }) }, { dashboard = section(path, "fuel_low", { "40" }) }, themes)
  check(#rows == 1 and rows[1].standard == "45%", "the list of a model's values: the radio's own", rows[1] and rows[1].standard)
end

-- ---------------------------------------------------------------------------
-- 5. The rows
-- ---------------------------------------------------------------------------

Stubs.installTool()
local core = _G.rfsuite.paths.core
local function fields(children)
  local out = {}
  for i, c in ipairs(children) do
    if c.type == "numberEdit" then
      local label = children[i - 1]
      out[#out + 1] = { node = c, label = label, shown = function() return c.display(c.get()) end, step = function(n) c.set(c.get() + n) end,
        type = function(text)
          -- By the figure, not by the text: red's text stops at the yellow level. A theme's field has one step before 0 %.
          local percent = tonumber(string.match(text, "^(%d+) %%$"))
          local i = percent and percent + c.max - 100 or 0
          check(percent ~= nil or c.display(i) == text, "the field offers " .. text, c.display(i))
          c.set(i)
        end }
    end
  end
  return out
end

-- The radio's rows, on the real page, with a real settings file behind it.
do
  local Prefs = require("lib/preferences.lua")
  local radio = Prefs.load()
  _G.rfsuite.preferences = radio
  local page = assert(loadScript(core .. "/app/pages/settings/dashboard/theme/page.lua", "t"))()
  local rebuilds = 0
  local function open()
    for _ = 1, 400 do
      if page.getViewState(function() rebuilds = rebuilds + 1 end, nil, nil, radio, false) == nil then break end
      page.wakeup()
    end
    local children = {}
    page.build({ children = children, x = 0, y = 0, w = 780, h = 400, preferences = radio })
    return fields(children)
  end
  local function save()
    local ok = false
    page.onSave({ preferences = radio, savePreferences = function() ok = Prefs.save(radio) return ok end, reportSave = function() end })
    radio = Prefs.load()
    _G.rfsuite.preferences = radio
    return ok, tostring(radio.dashboard.battery_low) .. " " .. tostring(radio.dashboard.battery_critical)
  end
  local rows = open()
  check(#rows == 2 and rows[1].shown() == "30 %" and rows[2].shown() == "15 %", "the Theme page: 30 % and 15 % with nothing set",
    #rows .. " rows, " .. (rows[1] and rows[1].shown() or "") .. " " .. (rows[2] and rows[2].shown() or ""))
  check(page.hasUnsavedChanges() == false, "control: nothing to save on a page just opened")
  local ok, stored = save()
  check(ok and stored == "nil nil", "saved for another reason: no level is written", stored)
  local before = rebuilds
  rows[1].type("60 %")
  check(page.hasUnsavedChanges() == true and rebuilds == before, "a level changed: to be saved, and the field stays open", rebuilds - before)
  rows[2].type("40 %")
  ok, stored = save()
  check(ok and stored == "60 40", "both are written as chosen", stored)
  local _, _, levels = ThemeApi.choices(radio)
  check(levels.low == 60 and levels.critical == 40, "and handed to the themes", levels.low .. " " .. levels.critical)
  -- Red cannot be set above yellow, and shows the level it is drawn at while yellow passes below it.
  rows[2].type("90 %")
  check(rows[2].shown() == "60 %", "red set above yellow: at yellow", rows[2].shown())
  -- The open field keeps the figure the pilot turned it to and asks only for its text.
  check(rows[2].node.display(61) == "60 %", "turned past yellow while it is open: the field says yellow's level", rows[2].node.display(61))
  check(rows[1].node.display(61) == "61 %", "control: yellow's own field says what it is turned to", rows[1].node.display(61))
  rows[1].type("80 %")
  check(rows[2].shown() == "60 %", "and it stays there when yellow goes up", rows[2].shown())
  rows[2].type("40 %")
  rows[1].type("10 %")
  check(rows[2].shown() == "10 %" and rows[2].node.get() == 10, "yellow set below red: red with it, the field's place and its text",
    rows[2].shown() .. ", at " .. rows[2].node.get())
  rows[1].type("50 %")
  check(rows[2].shown() == "40 %", "yellow above it again: red where it was", rows[2].shown())
  rows[1].type("20 %")
  ok, stored = save()
  check(ok and stored == "20 20", "saved as it is shown", stored)
  rows[1].type("50 %")
  check(rows[2].shown() == "20 %", "and what was saved is what the page goes on from", rows[2].shown())
  rows[1].type("30 %") rows[2].type("15 %")
  ok, stored = save()
  check(ok and stored == "nil nil", "the standard chosen again: nothing is stored", stored)
  page.onClose()
end

-- A theme's rows, on its own Look page: the first choice follows the radio and says what that is.
local SUITE = "@i18n(app.pages.settings_dashboard_theme.battery_suite)@"
for _, name in ipairs({ "urban", "deck", "grid", "@kse4" }) do
  local path, lowKey = "system/" .. name, name == "@kse4" and "fuel_warn" or "fuel_low"
  local low, critical = Lib.themeConfigKey(path, lowKey), Lib.themeConfigKey(path, "fuel_crit")
  -- `dashboard`: the radio's section; answers the two rows and a save that names what the section holds then.
  local function open(dashboard)
    local prefs = { dashboard = dashboard }
    local dir = core .. "/" .. THEMES .. name .. "/"
    local module = assert(loadScript(dir .. "configure.lua", "t"))()({ dashboardLib = Lib, page = { id = "look" },
      theme = { path = path, configurePath = dir .. "configure.lua" } })
    local children = {}
    module.build({ children = children, x = 0, y = 0, w = 460, h = 280, preferences = prefs, page = { id = "look" } })
    return fields(children), function()
      module.onSave({ preferences = prefs, savePreferences = function() return true end, reportSave = function() end })
      return tostring(prefs.dashboard[low]) .. " " .. tostring(prefs.dashboard[critical])
    end
  end
  local rows, save = open({ battery_low = 45, battery_critical = 20 })
  check(#rows == 2 and rows[1].shown() == SUITE .. " (45 %)" and rows[2].shown() == SUITE .. " (20 %)", name .. ": both rows follow the radio",
    #rows .. " rows, " .. (rows[1] and rows[1].shown() or ""))
  check(rows[1].node.get() == 0, name .. ": it is the first choice")
  for i = 1, 2 do
    local text, field = rows[i].label, rows[i].node
    check(text.type == "label" and text.w > 0 and text.x + text.w <= field.x and field.x + field.w <= 460, name .. ": label and field of row " .. i .. " do not meet",
      text.x + text.w .. " " .. field.x)
  end
  check(save() == "suite suite", name .. ": saved untouched, both follow")
  rows, save = open(section(path, lowKey, name == "@kse4" and { 45, 25 } or { "20", "0" }))
  check(rows[1].shown() == SUITE .. " (30 %)" and rows[2].shown() == SUITE .. " (15 %)", name .. ": the pair of the earlier version's start follows the radio",
    rows[1].shown() .. " " .. rows[2].shown())
  rows[1].type("20 %") rows[2].type("0 %")
  local stored = save()
  check(stored == "20% 0%", name .. ": the same levels chosen are told apart from it", stored)
  rows, save = open(section(path, lowKey, { "40", "35" }))
  check(rows[1].shown() == "40 %" and rows[2].shown() == "35 %", name .. ": a pair the pilot had set stands", rows[1].shown() .. " " .. rows[2].shown())
  stored = save()
  check(stored == "40% 35%", name .. ": and is kept by a save", stored)
  -- On the way from the radio's level to another one the field passes 0 %.
  rows, save = open({ [low] = "suite", [critical] = "10%" })
  rows[1].step(1)
  check(rows[1].shown() == "0 %" and rows[2].shown() == "0 %", name .. ": one step from the radio's level is 0 %, and red is drawn there", rows[2].shown())
  rows[1].type("35 %")
  stored = save()
  check(rows[2].shown() == "10 %" and stored == "35% 10%", name .. ": red is where it was", stored)
  rows[1].type("10 %") rows[2].type(SUITE .. " (15 %)")
  check(rows[2].shown() == SUITE .. " (15 %)", name .. ": the brackets hold the radio's level, whatever yellow is", rows[2].shown())
  rows[1].type(SUITE .. " (30 %)") rows[2].type("10 %")
  stored = save()
  check(stored == "suite 10%", name .. ": back to the radio's level", stored)
end

-- The same rows for one model (Per-Model Settings), saved into its file: only what differs from the radio's, compared as the
-- values are read.
do
  local MP, MCU = require("lib/model_preferences.lua"), "0123456789ABCDEF01234567"
  _G.fstat = function(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return { size = size }
  end
  local function saved(name, radio, model, change)
    local path, lowKey = "system/" .. name, name == "@kse4" and "fuel_warn" or "fuel_low"
    assert(MP.saveByMcuId(MCU, { dashboard = section(path, lowKey, model, { overrides = true }), craft = { name = "One" } }))
    local session = _G.rfsuite.session
    session.mcu_id = MCU
    session.modelPreferences, session.modelPreferencesFile = MP.loadByMcuId(MCU, true)
    local prefs, dir, said = { dashboard = section(path, lowKey, radio) }, core .. "/" .. THEMES .. name .. "/", nil
    Lib.setEditScope("model")
    local module = assert(loadScript(dir .. "configure.lua", "t"))()({ dashboardLib = Lib, page = { id = "look" },
      theme = { path = path, configurePath = dir .. "configure.lua" } })
    local children = {}
    module.build({ children = children, x = 0, y = 0, w = 780, h = 400, preferences = prefs, page = { id = "look" } })
    change(fields(children))
    module.onSave({ preferences = prefs, savePreferences = function() return true end, reportSave = function(report) said = report end })
    Lib.setEditScope(nil)
    local stored = MP.loadByMcuId(MCU, true).dashboard
    return tostring(stored[Lib.themeConfigKey(path, lowKey)]) .. " " .. tostring(stored[Lib.themeConfigKey(path, "fuel_crit")])
      .. (said and said.ok == true and "" or ", not saved")
  end
  local function none() end
  for _, name in ipairs({ "urban", "@kse4" }) do
    local start = name == "@kse4" and { 45, 25 } or { "20", "0" }
    for _, case in ipairs({
      { "nothing touched, the radio at the old start", start, nil, none, "nil nil" },
      { "nothing touched, the radio at levels of its own", { "60", "50" }, nil, none, "nil nil" },
      { "the old start level chosen", start, nil, function(rows) rows[1].type(start[1] .. " %") end, start[1] .. "% nil" },
      { "back to the radio's own level", { "60", "50" }, { "70" }, function(rows) rows[1].type("60 %") end, "nil nil" },
      { "following the suite while the radio's theme does not", { "60", "50" }, nil, function(rows) rows[1].type(SUITE .. " (30 %)") end, "suite nil" },
      { "following the suite as the radio's theme does", start, { "70" }, function(rows) rows[1].type(SUITE .. " (30 %)") end, "nil nil" },
      { "a level of an earlier version, untouched", start, { "70", "35" }, none, "70 35" },
    }) do
      local got = saved(name, case[2], case[3], case[4])
      check(got == case[5], name .. " for one model, " .. case[1] .. ": " .. case[5], got)
    end
  end
end

if broken and not broken.applied then print("the changed file was not loaded") os.exit(3) end
print(string.format("%d battery level checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
