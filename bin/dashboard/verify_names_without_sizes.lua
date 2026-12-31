-- What a phase's boxes read is collected without sizing its tiles: a theme may give the same boxes unsized beside its `boxes`
-- (`unsizedBoxes` in widgets/dashboard/runtime.lua), as the call that starts a flight has little room.
--   lua5.3 bin/dashboard/verify_names_without_sizes.lua
--   same names   each box says the same of itself both ways: its cell, id, kind, caption and reading, with each of a pilot's choices;
--   the build    gets the same boxes as ever, also behind a call for the names that was stopped in the middle;
--   the widget   collects the readings its scene draws, in every phase of a flight and from the call on that loads it, with a
--                pilot's choice as well and where that call is stopped once; a theme that offers nothing is asked as ever,
--                wherever it lies, and so is one that puts its own `boxes` over those of a shipped theme;
--   the cost     of the names of the flight screen is at least 500 instructions below the whole, or the asking is for nothing.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then return end
  failures = failures + 1
  io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
end

local function world()
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96, ["1RSS"] = -42,
    ["2RSS"] = -45, ["Vbec"] = 8.1, ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 0, ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0 }) do Stubs.sensors[k] = v end
  _G.print = function() end
end

-- A value as text, tables by their sorted keys.
local function text(value)
  if type(value) ~= "table" then return tostring(value) end
  local keys, out = {}, {}
  for k in pairs(value) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for i, k in ipairs(keys) do out[i] = tostring(k) .. "=" .. text(value[k]) end
  return "{" .. table.concat(out, ",") .. "}"
end

local SAID = { "col", "row", "colspan", "rowspan", "id", "type", "subtype", "title", "source", "stattype" }
local function said(boxes)
  local out = {}
  for i, box in ipairs(boxes) do
    local own = {}
    for k, field in ipairs(SAID) do own[k] = tostring(box[field]) end
    out[i] = table.concat(own, " ")
  end
  return table.concat(out, "\n")
end

-- The readings of a list of boxes, by the widget's rule.
local function readings(boxes)
  local out, seen = {}, {}
  for _, box in ipairs(boxes) do
    local source = box.source
    if type(source) ~= "string" and box.type == "text" and box.subtype == "governor" then source = "governor" end
    if type(source) == "string" and not seen[source] then seen[source] = true; out[#out + 1] = source end
  end
  return table.concat(out, ",")
end

local function count(fn)
  local n = 0
  debug.sethook(function() n = n + 1 end, "", 1)
  fn()
  debug.sethook()
  return n
end

-- How many boxes carry a font or a place for their value: what the sizing gives them.
local function sized(boxes)
  local n = 0
  for _, box in ipairs(boxes or {}) do if box.font ~= nil or box.value_offset_y ~= nil then n = n + 1 end end
  return n
end

local THEMES = { "@kse4", "@kse5", "@kevd" }
local PHASES = { "preflight", "inflight", "postflight" }
-- What each phase reads, in the order of its boxes.
local READS = {
  ["@kse4"] = {
    "rpm,current,voltage,bec_voltage,esc_temp,governor,smartfuel",
    "rpm,current,voltage,esc_temp,throttle_percent,governor,smartfuel",
    "smartconsumption,smartfuel,rpm,current,watts,throttle_percent,esc_temp,min_voltage_cell,bec_voltage,link" },
  ["@kse5"] = {
    "smartfuel,rpm,current,esc_temp,governor,bec_voltage,voltage,smartconsumption",
    "smartfuel,rpm,esc_temp,governor,current,voltage,bec_voltage,throttle_percent",
    "smartfuel,rpm,current,esc_temp,smartconsumption,min_voltage_cell,bec_voltage,watts,link" },
  ["@kevd"] = {
    "smartfuel,bec_voltage,esc_temp,rate_profile,pid_profile,governor",
    "esc_temp,throttle_percent,rpm,smartfuel,voltage,smartconsumption,governor",
    "rpm,esc_temp,link,current,altitude,watts,smartfuel,voltage,smartconsumption,governor" },
}

world()
_G.rfsuite.require("widgets/dashboard/runtime.lua")
local Fields = _G.rfsuite.require("widgets/dashboard/fields.lua")
local chosen = 0
for _, name in ipairs(THEMES) do
  local Layout = _G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/layout.lua")
  for _, phase in ipairs(PHASES) do
    local module = Layout.phase(phase)
    local unsized = _G.rfsuite.unsizedBoxes[module.boxes]
    check(type(unsized) == "function", name .. " " .. phase .. ": offers its boxes unsized (control)")
    for _, size in ipairs({ { 800, 458 }, { 800, 480 }, { 480, 320 }, { 480, 272 }, { 390, 110 } }) do
      LCD_W, LCD_H = math.max(size[1], 480), size[2] > 320 and 480 or 320
      local label = name .. " " .. phase .. " " .. size[1] .. "x" .. size[2]
      local function state() return { zoneW = size[1], zoneH = size[2], themeConfig = {}, fuelLevels = { low = 30, critical = 15 } } end
      local whole = module.boxes(nil, state())
      local names = unsized(nil, state())
      check(#whole > 5 and said(names) == said(whole), label .. ": each box says the same of itself")
      check(text(names) ~= text(whole), label .. ": the names come without the sizes (control)")
      check(text(module.boxes(nil, state())) == text(whole), label .. ": the build behind them gets the whole boxes")

      -- Stopped in the middle, as at the instruction limit.
      local half, stopped = count(function() unsized(nil, state()) end) // 2, false
      debug.sethook(function() debug.sethook(); stopped = true; error("CPU limit", 0) end, "", half)
      local through = pcall(unsized, nil, state())
      debug.sethook()
      check(stopped and not through, label .. ": the call for the names was stopped (control)")
      check(text(module.boxes(nil, state())) == text(whole), label .. ": the whole boxes also behind that")

      -- Each choice of a pilot, one tile at a time.
      for _, row in ipairs(Fields.rows(whole, phase)) do
        for _, entry in ipairs(row.list) do
          local config = { [row.key] = entry.id }
          chosen = chosen + 1
          if said(Fields.apply(names, phase, config)) ~= said(Fields.apply(whole, phase, config)) then
            check(false, label .. ": the same boxes with " .. row.key .. " = " .. entry.id)
          end
        end
      end

      local all, few = count(function() module.boxes(nil, state()) end), count(function() unsized(nil, state()) end)
      check(few < all and (phase ~= "inflight" or all - few >= 500), label .. ": the names cost less", few .. " of " .. all)
    end
  end
end
check(chosen > 500, "choices of a pilot were compared (control)", chosen)

-- The real widget through a flight. `settings`: more lines of the dashboard's settings. `files`: a theme that lies in `folder`.
-- `stop`: the first call for the unsized boxes of the flight breaks off at the instruction limit.
local function fly(theme, settings, folder, files, stop)
  world()
  LCD_W, LCD_H = 800, 480
  local clock = 450
  _G.getTime = function() return clock end
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, 'return {\n  dashboard = { theme_preflight = "' .. theme .. '", standby_intro_seen = true, ' .. (settings or "") .. ' },\n}\n-- generation 1 \n')
  io.close(file)
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    local own = folder and string.sub(path, 1, #folder) == folder and string.sub(path, #folder + 1)
    if own then return files[own] and assert(_G.load(files[own], "@" .. path)) or nil end
    return load(path, mode)
  end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  local outer = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  -- What the engine built its scene from, not what the theme would say if it were asked once more.
  local scenes = {}
  local Derived, snapshot = _G.rfsuite.require("widgets/dashboard/derived.lua"), nil
  local makes = Derived.build
  Derived.build = function(state, sources) snapshot = table.concat(sources or {}, ",") return makes(state, sources) end
  local w
  local out, phaseNow = {}, nil
  local function without()
    local missing = {}
    for _, source in ipairs(w.boxSources or {}) do
      if w.state.derived == nil or w.state.derived[source] == nil then missing[#missing + 1] = source end
    end
    return table.concat(missing, ",")
  end
  local function look()
    if w.theme and w.boxSources and w.boxSources ~= phaseNow then
      phaseNow = w.boxSources
      -- The call that collected them: the list and what the first snapshot was made from.
      out[#out + 1] = { first = table.concat(w.boxSources, ","), snapshot = snapshot, missing = without() }
      -- From here on `boxes` is asked by the builds.
      local boxes = w.theme.boxes
      scenes = {}
      if type(boxes) == "function" then
        w.theme.boxes = function(zone, state)
          local list = boxes(zone, state)
          scenes[#scenes + 1] = { reads = readings(list), sized = sized(list) }
          return list
        end
      end
    end
  end
  local function pass(n) for _ = 1, n do clock = clock + 10; main.refresh(outer, nil, nil); w = outer.createdLater or outer; look() end end
  local function note()
    local r = out[#out]
    r.mode, r.shown, r.built, r.sources = w.flightMode, w._themeShown, w.built, table.concat(w.boxSources or {}, ",")
    r.stillMissing, r.scenes = without(), scenes
    return r
  end
  local flown, calls = {}, {}
  pass(300) flown[1] = note()
  -- Which of the two each phase behind the ground screen is asked for, in order.
  local Layout = _G["__rfsuiteTheme" .. string.gsub(string.match(theme, "[^/@]+$"), "^k", "K") .. "LayoutModule"]
  if Layout then
    local phaseOf = Layout.phase
    Layout.phase = function(phase)
      local module = phaseOf(phase)
      local boxes = module.boxes
      local names = _G.rfsuite.unsizedBoxes[boxes]
      module.boxes = function(...) calls[#calls + 1] = "all" return boxes(...) end
      _G.rfsuite.unsizedBoxes[module.boxes] = function(...)
        calls[#calls + 1] = "names"
        if stop then stop = nil; error("CPU limit", 0) end
        return names(...)
      end
      return module
    end
  end
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 1, 2, 900, 20
  pass(50)
  Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 4, 1700, 45
  pass(50) flown[2] = note()
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Hspd"], Stubs.sensors["Thr%"] = 0, 0, 0, 0
  pass(80) flown[3] = note()
  return flown, table.concat(calls, " ")
end

for _, name in ipairs(THEMES) do
  -- Stopped once: asked again in the same call, and nothing is missing from it.
  local broken, again = fly("system/" .. name, nil, nil, nil, true)
  check(string.find(again, "^names names all") ~= nil, name .. ": a call for the names that is stopped is made again (control)", again)
  check(broken[2].first == READS[name][2] and broken[2].snapshot == READS[name][2], name .. ": and the first snapshot of the flight has every reading",
    broken[2].first .. " | " .. tostring(broken[2].snapshot))

  local flown, calls = fly("system/" .. name)
  check(string.find(calls, "^names all") ~= nil and select(2, string.gsub(calls, "names", "")) == 2,
    name .. " in the widget: each phase behind the ground screen is asked once for the names, and by the build for the whole", calls)
  for i, r in ipairs(flown) do
    local label = name .. " in the widget, " .. PHASES[i]
    check(r.mode == PHASES[i] and r.shown == "system/" .. name and r.built == true, label .. ": its screen stands (control)", tostring(r.mode) .. " " .. tostring(r.shown))
    check(r.sources == READS[name][i], label .. ": the readings written down here are collected", r.sources)
    check(r.first == r.sources and r.snapshot == r.sources, label .. ": from the call on that collects them, with the first snapshot", r.first .. " | " .. tostring(r.snapshot))
    if i > 1 then check(r.missing == r.stillMissing, label .. ": which has every value the later ones have", r.missing .. " | " .. r.stillMissing) end
    -- As many sized boxes as the theme gives when it is asked outside the widget.
    local whole = sized(_G.rfsuite.require("widgets/dashboard/themes/" .. name .. "/layout.lua").phase(PHASES[i]).boxes(nil,
      { zoneW = 800, zoneH = 458, themeConfig = {}, fuelLevels = { low = 30, critical = 15 } }))
    check(#r.scenes > 0 and whole > 0, label .. ": a scene was built (control)", #r.scenes)
    for k, scene in ipairs(r.scenes) do
      check(scene.reads == r.sources and scene.sized == whole, label .. ": build " .. k .. " draws these and no other, sized", scene.reads .. " " .. scene.sized .. " of " .. whole)
    end
  end
end

-- A pilot's choice that brings a reading no other tile has, under the name the settings keep it by.
local KEY = "cfg_system__kse4_"
do
  local tile
  for _, row in ipairs(Fields.rows(_G.rfsuite.require("widgets/dashboard/themes/@kse4/layout.lua").phase("inflight").boxes(nil,
      { zoneW = 800, zoneH = 458, themeConfig = {}, fuelLevels = { low = 30, critical = 15 } }), "inflight")) do
    for _, entry in ipairs(row.list) do if entry.source == "altitude" and tile == nil then tile = { row.key, entry.id } end end
  end
  check(tile ~= nil, "a tile offers the altitude (control)")
  local flight = fly("system/@kse4", '["' .. KEY .. (tile and tile[1] or "") .. '"] = "' .. (tile and tile[2] or "") .. '"')[2]
  check(string.find("," .. flight.sources .. ",", ",altitude,", 1, true) ~= nil and flight.first == flight.sources and flight.snapshot == flight.sources
      and #flight.scenes > 0 and flight.scenes[1].reads == flight.sources,
    "@kse4 in flight with the altitude chosen: collected with the load, and drawn", flight.first .. " | " .. flight.sources .. " | " .. tostring(flight.snapshot))
end

MINE = {}
local THEIRS = {
  ["init.lua"] = 'return { name = "Mine", preflight = "one.lua", inflight = "two.lua", postflight = "one.lua" }',
  ["one.lua"] = 'return { layout = { cols = 1, rows = 1 }, boxes = function(zone) MINE[#MINE + 1] = tostring(zone) assert(zone == nil) return { { col = 1, row = 1, type = "text", source = "voltage" } } end }',
  ["two.lua"] = 'return { layout = { cols = 1, rows = 1 }, boxes = function(zone) MINE[#MINE + 1] = tostring(zone) assert(zone == nil) return { { col = 1, row = 1, type = "text", source = "rpm" } } end }',
}
for path, folder in pairs({ ["user/mine"] = "/SCRIPTS/RFSUITE/user/dashboard/mine/", ["system/mine"] = "/SCRIPTS/RFSUITE/core/widgets/dashboard/themes/mine/" }) do
  local r = fly(path, nil, folder, THEIRS)[2]
  check(r.mode == "inflight" and r.shown == path and r.sources == "rpm" and r.snapshot ~= nil and r.scenes[1] ~= nil and r.scenes[1].reads == "rpm",
    path .. ": a theme that offers nothing reads and draws as ever", tostring(r.shown) .. " " .. r.sources)
end
check(#MINE >= 12 and not string.find(table.concat(MINE, " "), "[^nil ]"), "and is asked with nil", table.concat(MINE, " "))

-- A theme of the pilot's on top of a shipped one, with its own `boxes` over those.
local over = fly("user/mine", nil, "/SCRIPTS/RFSUITE/user/dashboard/mine/", {
  ["init.lua"] = 'return { name = "Mine", preflight = "one.lua", inflight = "two.lua", postflight = "one.lua" }',
  ["one.lua"] = 'return _G.rfsuite.require("widgets/dashboard/themes/@kse4/layout.lua").phase("preflight")',
  ["two.lua"] = [[local phase = _G.rfsuite.require("widgets/dashboard/themes/@kse4/layout.lua").phase("inflight")
    local theirs = phase.boxes
    phase.boxes = function(zone, state) local boxes = theirs(zone, state) boxes[1].source = "altitude" return boxes end
    return phase]],
})[2]
local want = "altitude" .. string.sub(READS["@kse4"][2], 4)
check(over.shown == "user/mine" and over.sources == want and over.scenes[1] ~= nil and over.scenes[1].reads == want,
  "a theme with its own boxes over those of @kse4 is read by its own", over.sources)

Stubs.releaseCard()
say(string.format("names without sizes: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
