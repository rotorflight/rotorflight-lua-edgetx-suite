-- Checks that every setting on the Look page of @AERC, @AERC Nitro and @SRB-RC does something, and
-- that no pair of limits set there can empty a gauge:
--
--   lua5.3 bin/dashboard/verify_theme_look_settings.lua
--   lua5.3 bin/dashboard/verify_theme_look_settings.lua --verbose
--
-- The themes' own configure.lua, the settings library, ui/controls.lua, the phase modules, the grid
-- of widgets/dashboard/engine.lua and the gauges are the real ones; the accounting stubs supply
-- EdgeTX. A limit is set through the number field's own `set`, saved, and the saved configuration is
-- handed to the phase modules as the widget hands it.
--
-- 1. Every key the page saves is read by a tile of that theme.
-- 2. Limits: in whatever order a pair is driven against each other the lower one stays below the
--    upper one and every arc that spans them is drawn, also at the smallest distance the page allows.
--    @AERC's BEC arc has the 0.1 that objects/gauge.lua needs on every such pair, in single precision as
--    well, the numbers a radio calculates in, and on a pair stored crossed.
-- 3. A pair stored crossed is put in order when the page opens, before anything is saved.
-- 4. @AERC Nitro's BEC bars take the BEC warning that is set as their red level; between it and 8 V
--    they are yellow, and a warning of 8 V or more leaves no yellow.
-- 5. @AERC's headspeed arc starts at the minimum that is set, and at 0 where a stored minimum is not
--    at least 1 rpm below the maximum.
--
-- Exit status: 0 green, 1 failed expectations.

local verbose = arg and arg[1] == "--verbose"
local ROOT = "."
local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.install(ROOT)
Stubs.reset()

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  elseif verbose then
    print("ok   " .. what)
  end
end

local CORE = _G.rfsuite.paths.core .. "/"
local Lib = assert(loadScript(CORE .. "app/pages/settings/dashboard/lib.lua", "t"))()
local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
local PHASES = { "preflight", "inflight", "postflight" }

-- ─── The page ────────────────────────────────────────────────────────────────

local function openLook(theme, prefs)
  local path = "system/" .. theme
  local factory = assert(loadScript(CORE .. "widgets/dashboard/themes/" .. theme .. "/configure.lua", "t"))()
  local module = factory({ dashboardLib = Lib, theme = { path = path,
    configurePath = CORE .. "widgets/dashboard/themes/" .. theme .. "/configure.lua" }, page = { id = "look" } })
  module.onReload({ preferences = prefs })
  local children = {}
  module.build({ children = children, x = 0, y = 0, w = 800, preferences = prefs, page = { id = "look" } })
  local rows = {}
  for i = 1, #children do
    if children[i].type == "numberEdit" then rows[#rows + 1] = children[i] end
  end
  return module, rows
end

-- What the page stores, by the theme's own key.
local function saved(theme, module, prefs)
  module.onSave({ preferences = prefs, savePreferences = function() return true end, reportSave = function() end })
  return Lib.getThemeConfig(prefs, "system/" .. theme, {}, nil)
end

-- The row behind a key, found by what it changes in the saved configuration, so that the test hangs
-- on neither the order nor the wording of the page.
local function rowsByKey(theme)
  local byKey = {}
  local _, probe = openLook(theme, { dashboard = {} })
  for i = 1, #probe do
    local prefs = { dashboard = {} }
    local module, rows = openLook(theme, prefs)
    local before = {}
    for k, v in pairs(saved(theme, module, prefs)) do before[k] = v end
    local was = rows[i].get()
    rows[i].set(was > 0 and was - 1 or was + 1)
    for k, v in pairs(saved(theme, module, prefs)) do
      if before[k] ~= v then byKey[k] = i end
    end
  end
  return byKey, #probe
end

-- ─── The screens ─────────────────────────────────────────────────────────────

-- By the name a box reads them under; the gauges take them from `state.derived`.
local READINGS = {
  rpm = 2000, bec_voltage = 7.4, esc_temp = 60, throttle_percent = 40, voltage = 46.2, fuel = 70, smartfuel = 70, current = 20,
}

local function stateFor(config, readings)
  local derived = {}
  for k, v in pairs(READINGS) do derived[k] = v end
  for k, v in pairs(readings or {}) do derived[k] = v end
  return { zoneW = 800, zoneH = 480, themeConfig = config, derived = derived }
end

-- The boxes of one phase with the nodes each draws alone.
local function draw(theme, phase, config, readings)
  local module = assert(loadScript(CORE .. "widgets/dashboard/themes/" .. theme .. "/" .. phase .. ".lua", "t"))()
  local state = stateFor(config, readings)
  local build = Engine.beginBuild({ x = 0, y = 0, w = 800, h = 480 }, state, { layout = module.layout, boxes = module.boxes })
  local out = {}
  for i = 1, #build.rects do
    local rect = build.rects[i]
    local one = { rects = { rect }, nodes = {}, cursor = 1 }
    Engine.stepBuild(one, state, 1)
    out[#out + 1] = { box = rect.box or rect, nodes = one.nodes }
  end
  return out
end

local function value(node, field)
  local v = node[field]
  if type(v) == "function" then return v() end
  return v
end

-- Runs every getter of a tile, as the radio does in each frame.
local function sweep(tiles)
  for _, tile in ipairs(tiles) do
    for _, node in ipairs(tile.nodes) do
      for k, v in pairs(node) do
        if type(v) == "function" and k ~= "press" and k ~= "set" then pcall(v) end
      end
    end
  end
end

local function gauges(theme, source, config, readings)
  local out = {}
  for _, phase in ipairs(PHASES) do
    for _, tile in ipairs(draw(theme, phase, config, readings)) do
      if tile.box.type == "gauge" and tile.box.source == source then
        out[#out + 1] = { phase = phase, subtype = tile.box.subtype, nodes = tile.nodes }
      end
    end
  end
  return out
end

-- An arc gauge is its background arc and its value arc; without them the tile shows a title alone.
local function arcs(tile)
  local out = {}
  for _, node in ipairs(tile.nodes) do
    if node.type == "arc" then out[#out + 1] = node end
  end
  return out
end

local function drawn(theme, source, config)
  local list = gauges(theme, source, config)
  for _, tile in ipairs(list) do
    if tile.subtype == "arc" and #arcs(tile) < 2 then return false, #list end
  end
  return #list > 0, #list
end

-- ─── 1. Every setting is read ────────────────────────────────────────────────

local OFFERED = { ["@aerc"] = 7, ["@aerc-n"] = 5, ["@srb-rc"] = 1 }
local THEMES = { "@aerc", "@aerc-n", "@srb-rc" }

for _, theme in ipairs(THEMES) do
  local prefs = { dashboard = {} }
  local module, rows = openLook(theme, prefs)
  local config = saved(theme, module, prefs)
  local read = {}
  local watched = setmetatable({}, { __index = function(_, k)
    read[k] = true
    return config[k]
  end })
  for _, phase in ipairs(PHASES) do sweep(draw(theme, phase, watched)) end
  local count = 0
  for key in pairs(config) do
    count = count + 1
    check(read[key] == true, theme .. ": a tile reads " .. key)
  end
  check(count == #rows, theme .. ": one stored value per row (" .. count .. " and " .. #rows .. ")")
  check(#rows == OFFERED[theme], theme .. ": " .. OFFERED[theme] .. " rows on Look (" .. #rows .. ")")
end

-- ─── 2. and 3. Limits ────────────────────────────────────────────────────────

local function single(v) return (string.unpack("f", string.pack("f", v))) end
-- The span @AERC's BEC arc has for a configuration: as calculated here, and in single precision.
local function becSpan(config)
  for _, box in ipairs(assert(loadScript(CORE .. "widgets/dashboard/themes/@aerc/preflight.lua", "t"))().boxes) do
    if box.source == "bec_voltage" then
      local rounded = { themeConfig = { bec_min = single(config.bec_min), bec_max = single(config.bec_max) } }
      local low, high = box.min(box, rounded), box.max(box, rounded)
      return box.max(box, { themeConfig = config }) - box.min(box, { themeConfig = config }), single(single(high) - single(low))
    end
  end
end

local PAIRS = {
  { theme = "@aerc", low = "rpm_min", high = "rpm_max", source = "rpm", from = 20, to = 19980, step = 499,
    crossed = { 5000, 2000 } },
  { theme = "@aerc", low = "bec_min", high = "bec_max", source = "bec_voltage", from = 0, to = 130, step = 1,
    crossed = { 13.0, 3.0 } },
  { theme = "@aerc", low = "esctemp_warn", high = "esctemp_max", source = "esc_temp", from = 0, to = 199, step = 7,
    crossed = { 120, 80 }, floor = 20 },
  { theme = "@aerc-n", low = "rpm_min", high = "rpm_max", source = "rpm", from = 20, to = 19980, step = 499,
    crossed = { 5000, 2000 } },
  { theme = "@aerc-n", low = "bec_min", high = "bec_max", source = "bec_voltage", from = 0, to = 130, step = 1,
    crossed = { 13.0, 3.0 } },
}

for _, pair in ipairs(PAIRS) do
  local name = pair.theme .. " " .. pair.low .. "/" .. pair.high
  local byKey = rowsByKey(pair.theme)
  local low, high = byKey[pair.low], byKey[pair.high]
  check(low ~= nil and high ~= nil, name .. ": both rows are on the page")
  if low and high then
    local function look(config, what)
      local a, b = config[pair.low], config[pair.high]
      check(a < b, string.format("%s, %s: %s is below %s", name, what, tostring(a), tostring(b)))
      if pair.floor then
        check(b > pair.floor, string.format("%s, %s: the maximum %s is above the arc's own %d", name, what, tostring(b), pair.floor))
      end
      local ok, count = drawn(pair.theme, pair.source, config)
      check(ok, string.format("%s, %s: %d gauges drawn at %s and %s", name, what, count, tostring(a), tostring(b)))
    end

    for _, order in ipairs({ { low, high }, { high, low } }) do
      local prefs = { dashboard = {} }
      local module, rows = openLook(pair.theme, prefs)
      for _, i in ipairs(order) do rows[i].set(i == low and rows[i].max or 0) end
      look(saved(pair.theme, module, prefs), order[1] == low and "minimum up, maximum down" or "maximum down, minimum up")
    end

    -- The smallest distance, from one end of the range to the other.
    local tight, blank = 0, nil
    for at = pair.from, pair.to, pair.step do
      local prefs = { dashboard = {} }
      local module, rows = openLook(pair.theme, prefs)
      rows[high].set(rows[high].max)
      rows[low].set(at)
      rows[high].set(0)
      local config = saved(pair.theme, module, prefs)
      tight = tight + 1
      local double, float = 1, 1
      if pair.theme == "@aerc" and pair.low == "bec_min" then double, float = becSpan(config) end
      if not drawn(pair.theme, pair.source, config) or double < 0.1 or float < single(0.1)
        or config[pair.low] >= config[pair.high] then
        blank = blank or (tostring(config[pair.low]) .. " and " .. tostring(config[pair.high]))
      end
    end
    check(tight > 10 and blank == nil, name .. ": drawn at the smallest distance, " .. tight .. " places ("
      .. tostring(blank or "all") .. ")")

    local prefs = { dashboard = {} }
    prefs.dashboard[Lib.themeConfigKey("system/" .. pair.theme, pair.low)] = pair.crossed[1]
    prefs.dashboard[Lib.themeConfigKey("system/" .. pair.theme, pair.high)] = pair.crossed[2]
    local module, rows = openLook(pair.theme, prefs)
    local function shown(i) return tonumber(string.match(rows[i].display(rows[i].get()), "^[%d.]+")) end
    check(shown(low) < shown(high), string.format("%s, stored crossed: the page opens with %s below %s", name,
      tostring(shown(low)), tostring(shown(high))))
    look(saved(pair.theme, module, prefs), "stored crossed")
  end
end

-- The ESC maximum alone, against the 20 degrees the arc starts at.
do
  local prefs = { dashboard = {} }
  prefs.dashboard[Lib.themeConfigKey("system/@aerc", "esctemp_max")] = 10
  prefs.dashboard[Lib.themeConfigKey("system/@aerc", "esctemp_warn")] = 5
  local module = openLook("@aerc", prefs)
  local config = saved("@aerc", module, prefs)
  check(config.esctemp_max == 21 and config.esctemp_warn == 5 and drawn("@aerc", "esc_temp", config),
    "@aerc: a stored ESC maximum of 10 opens as 21 (" .. tostring(config.esctemp_max) .. ")")
  -- Control: the gauge does go empty on such a pair, so that the checks above can fail.
  check(not drawn("@aerc", "esc_temp", { esctemp_max = 10 }), "control: a maximum of 10 draws no arc")
  check(drawn("@aerc", "bec_voltage", { bec_min = 5.0, bec_max = 5.1 }), "@aerc: 5.0 to 5.1 V draws its arc")
  check(drawn("@aerc", "bec_voltage", { bec_min = 13.0, bec_max = 3.0 }), "@aerc: a BEC pair stored crossed draws its arc")
end

-- Limits that are in order are left as they are.
do
  local prefs = { dashboard = {} }
  local set = { rpm_min = 900, rpm_max = 2600, bec_min = 4.5, bec_warn = 7.1, bec_max = 9.0, esctemp_warn = 85, esctemp_max = 120 }
  for k, v in pairs(set) do prefs.dashboard[Lib.themeConfigKey("system/@aerc", k)] = v end
  local module = openLook("@aerc", prefs)
  local config = saved("@aerc", module, prefs)
  for _, theme in ipairs({ "@aerc", "@aerc-n" }) do
    local close = { dashboard = {} }
    for k, v in pairs({ bec_min = 8.2, bec_max = 8.3 }) do close.dashboard[Lib.themeConfigKey("system/" .. theme, k)] = v end
    local narrow = saved(theme, (openLook(theme, close)), close)
    check(narrow.bec_min == 8.2 and narrow.bec_max == 8.3, theme .. ": an untouched BEC range of 8.2 to 8.3 V stays ("
      .. tostring(narrow.bec_min) .. ", " .. tostring(narrow.bec_max) .. ")")
  end
  for k, v in pairs(set) do check(config[k] == v, "@aerc: an untouched " .. k .. " stays " .. tostring(v) .. " (" .. tostring(config[k]) .. ")") end
end

-- ─── 4. The BEC warning of @AERC Nitro ───────────────────────────────────────

local function barColour(tile, colours)
  for _, node in ipairs(tile.nodes) do
    if node.type == "rectangle" then
      local c = value(node, "color")
      for name, v in pairs(colours) do
        if c == v then return name end
      end
    end
  end
  return nil
end

do
  local COLOURS = { red = RED, yellow = YELLOW, green = GREEN }
  for _, case in ipairs({
    { nil, 5.5, "red" }, { nil, 6.0, "red" }, { nil, 6.5, "yellow" }, { nil, 8.0, "yellow" }, { nil, 8.05, "green" },
    { 7.0, 6.5, "red" }, { 7.0, 7.5, "yellow" }, { 7.0, 8.5, "green" },
    { 5.0, 5.5, "yellow" }, { 9.0, 7.5, "red" }, { 9.0, 8.5, "red" }, { 9.0, 9.5, "green" },
  }) do
    local bars = gauges("@aerc-n", "bec_voltage", { bec_warn = case[1] }, { bec_voltage = case[2] })
    check(#bars == 2, "@aerc-n: two BEC bars (" .. #bars .. ")")
    for _, bar in ipairs(bars) do
      local got = barColour(bar, COLOURS)
      check(got == case[3], string.format("@aerc-n %s: %.1f V is %s at a warning of %s (%s)", bar.phase, case[2], case[3],
        tostring(case[1] or "6.0, the default"), tostring(got)))
    end
  end
end

-- ─── 5. The headspeed minimum of @AERC ───────────────────────────────────────

do
  local function share(config)
    local tile = gauges("@aerc", "rpm", config, { rpm = 2000 })[1]
    local list = tile and arcs(tile) or {}
    if #list < 2 then return nil end
    return (value(list[2], "endAngle") - list[1].startAngle) / (list[1].endAngle - list[1].startAngle)
  end
  local function near(a, b) return a ~= nil and math.abs(a - b) < 0.01 end
  check(near(share({ rpm_max = 3000 }), 2 / 3), "@aerc: 2000 of 0 to 3000 rpm fills two thirds")
  check(near(share({ rpm_min = 1000, rpm_max = 3000 }), 1 / 2), "@aerc: 2000 of 1000 to 3000 rpm fills half")
  check(near(share({ rpm_min = 3000, rpm_max = 3000 }), 2 / 3), "@aerc: a stored minimum at the maximum starts at 0")
  check(near(share({ rpm_min = 5000, rpm_max = 3000 }), 2 / 3), "@aerc: a stored minimum above the maximum starts at 0")
  for _, span in ipairs({ 0.05, 0.5 }) do
    check(near(share({ rpm_min = 3000, rpm_max = 3000 + span }), 2 / 3), "@aerc: a stored span of " .. span .. " rpm starts at 0")
  end
  check(share({ rpm_min = 3000, rpm_max = 3001 }) == 0, "@aerc: a stored span of 1 rpm is drawn from the minimum")
end

print(string.format("%d theme Look checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
