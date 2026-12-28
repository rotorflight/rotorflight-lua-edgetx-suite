-- EdgeTX stops create() once at its instruction limit, wherever that falls, and does not call it again. Stopped at any point, there
-- is the dashboard an undisturbed creation leaves, at once or from one of the widget's own tries behind it; not the message that it
-- could not start, and never a dashboard that lives on with a part missing: without its engine, its settings, its texts, its theme or a module it reads through.
--   lua5.3 bin/dashboard/verify_create_stopped.lua [<instructions between two stops> [<theme> ...]]
-- The limit is raised once in a call, the innermost pcall takes it, and the rest of the call runs on; the stops here do the same.
local STRIDE = tonumber(arg and arg[1]) or 211
local THEMES = { "deck", "@kse5" }
if arg and arg[2] then THEMES = {}; for i = 2, #arg do THEMES[#THEMES + 1] = arg[i] end end
-- Six seconds: a sensor whose search was stopped is searched again, and its reading comes up a few seconds late.
local PASSES = 60
-- The entry point's own first and last instructions, outside its pcall. A radio does not stop there: 20 000 in front of the
-- limit, or with the work done.
local EDGE = 40
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say = print

local atStart = {}
for name in pairs(_G) do atStart[name] = true end

local function settingsText(theme)
  local lines = { "return {", "  dashboard = {", '    theme_preflight = "system/' .. theme .. '",', "    standby_intro_seen = true," }
  for _, name in ipairs({ "deck", "grid", "urban" }) do
    for i = 1, 40 do lines[#lines + 1] = string.format("    cfg_system_%s_setting_number_%d = %d,", name, i, i * 10) end
  end
  lines[#lines + 1] = "  },\n}\n-- generation 1 \n"
  return table.concat(lines, "\n")
end

-- A radio just switched on: nothing of the suite in the Lua state, no link.
local function powerOn(theme)
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  Stubs.clearCard()
  Stubs.prefsStat = nil
  Stubs.modelInfo.bitmap = "helicopter.png"
  for _, name in ipairs({ "Vbat", "Curr", "Capa", "Bat%", "Hspd", "EscT", "TmcuT", "Thr%", "Vbec", "RQly", "1RSS", "2RSS",
    "Gov", "ARM", "ARMD", "Cel#", "TPWR", "RFMD" }) do Stubs.sensors[name] = 0 end
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, settingsText(theme))
  io.close(file)
  _G.rfsuite = nil
  local clock = { at = 450 }
  _G.getTime = function() return clock.at + 0 end
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    return load(path, mode)
  end
  return clock
end


-- The modules the runtime reads through, as its functions see them: true where one is there.
local READ_THROUGH = { DerivedSnapshot = true, Sensors = true, MspRuntime = true, EventsRuntime = true, ModelPreferences = true,
  PreferencesModule = true, DashboardAudio = true, DashboardSplash = true, I18nModule = true, LogSink = true }
local function modulesOf(fn)
  local there, seen = {}, {}
  local function walk(f, depth)
    if seen[f] or depth < 0 then return end
    seen[f] = true
    for i = 1, 255 do
      local name, value = debug.getupvalue(f, i)
      if name == nil then break end
      if READ_THROUGH[name] then there[name] = type(value) == "table" end
      if type(value) == "function" then walk(value, depth - 1) end
    end
  end
  walk(fn, 4)
  local list = {}
  for name, is in pairs(there) do list[#list + 1] = name .. "=" .. tostring(is) end
  table.sort(list)
  return list
end

-- A table's plain values, two levels deep, in order.
local function values(t, depth)
  if type(t) ~= "table" then return tostring(t) end
  local list = {}
  for k, v in pairs(t) do
    if type(v) == "table" then if depth > 0 then list[#list + 1] = tostring(k) .. "{" .. values(v, depth - 1) .. "}" end
    elseif type(v) ~= "function" then list[#list + 1] = tostring(k) .. "=" .. tostring(v) end
  end
  table.sort(list)
  return table.concat(list, " ")
end

local function picture(w)
  -- A creation that was stopped is tried again from the next calls (WIDGETS/rfsuite/main.lua).
  w = type(w) == "table" and w.createdLater or w
  if type(w) ~= "table" or w.createError then return "message" end
  local readings = {}
  for name in pairs(w.state.derived or {}) do readings[#readings + 1] = tostring(name) end
  table.sort(readings)
  return table.concat({ "theme " .. tostring(w._themeShown) .. " " .. tostring(w.theme ~= nil), "library " .. tostring(w.dashboardLib ~= nil),
    "engine " .. tostring(w.dashboardEngine ~= nil), "texts " .. tostring(w.i18n ~= nil),
    "settings " .. tostring(w.preferences and w.preferences.loadError == nil), "sources " .. table.concat(w.boxSources or {}, ","),
    "readings " .. table.concat(readings, ","), "choices " .. values(w.state.themeConfig, 1), "alerts " .. values(w.state.alerts, 2), table.concat(modulesOf(w.refresh), " ") }, "\n")
end

local pcall = pcall
--- Create the dashboard, stopped at `stopAt`, and refresh it a while. Answers its picture, what the creation cost, where it was
--- stopped, and how often and how long the suite ran something a second time. `again` raises the limit anew every so many
--- instructions.
local function start(theme, stopAt, again)
  local clock = powerOn(theme)
  _G.print = function() end
  local spent, at, stopped = 0, nil, nil
  local seconds, longest = 0, 0
  _G.pcall = function(fn, ...)
    local second, from = fn == stopped, spent
    stopped = nil
    local got = table.pack(pcall(fn, ...))
    if second then seconds, longest = seconds + 1, math.max(longest, spent - from) end
    stopped = not got[1] and string.find(tostring(got[2]), "CPU limit", 1, true) and not second and fn or nil
    return table.unpack(got, 1, got.n)
  end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  debug.sethook(function()
    local here = debug.getinfo(2, "S").source
    if not string.find(here, "src/", 1, true) or string.find(here, "/i18n/en.lua", 1, true) then return end
    spent = spent + 1
    if spent == stopAt or (again and spent > stopAt and (spent - stopAt) % again == 0) then
      at = at or string.gsub(here, "^@?%./", "") .. ":" .. debug.getinfo(2, "l").currentline
      error("CPU limit", 0)
    end
  end, "", 1)
  local ok, widget = pcall(main.create, { x = 0, y = 0, w = 800, h = 458 }, {})
  debug.sethook()
  _G.pcall = pcall
  if not ok then return "create() raised", spent, at, seconds, longest end
  for i = 1, PASSES do clock.at = 450 + i * 10; pcall(main.refresh, widget, nil, nil) end
  return picture(widget), spent, at, seconds, longest
end

local failures = 0
for _, theme in ipairs(THEMES) do
  local whole, cost = start(theme, nil)
  local tried, message, bad, first = 0, 0, 0, nil
  local most, longest, total = 0, 0, 0
  for stopAt = EDGE, cost - EDGE, STRIDE do
    local got, spent, at, seconds, long = start(theme, stopAt)
    tried = tried + 1
    most, longest, total = math.max(most, seconds), math.max(longest, long), math.max(total, spent)
    if got == "message" then message = message + 1
    elseif got ~= whole then
      bad = bad + 1
      if first == nil then
        first = "stopped at " .. tostring(at) .. ":"
        for line in string.gmatch(got, "[^\n]+") do if not string.find(whole, line, 1, true) then first = first .. "\n    " .. line end end
      end
    end
  end
  -- One stop is answered by one second try, and that is no longer than what the call had done, plus the file's own rest.
  local control = string.find(whole, "theme system/" .. theme .. " true", 1, true) and tried > math.min(40, cost // STRIDE - 2)
  local bounded = most <= 1 and total < 2 * cost
  if not control or bad > 0 or message > 0 or not bounded then failures = failures + 1 end
  say(string.format("%s %-6s %d stops in %d instructions: %d the whole dashboard, %d the message, %d with a part missing%s",
    (control and bad == 0 and message == 0 and bounded) and "ok  " or "FAIL", theme, tried, cost, tried - message - bad, message, bad, first and ("; first " .. first) or ""))
  say(string.format("     second tries for one stop: %d at most, the longest %d instructions; the longest creation %d", most, longest, total))
  -- A limit that comes back, or stays: the creation ends all the same. EdgeTX 2.11 and 2.12 raise it once in a call. Should a
  -- later one keep it up, create() itself does not come to its end, and EdgeTX's own text stands, never half a dashboard.
  local ends, half = 0, 0
  for _, stopAt in ipairs({ 500, 3000, 5500, 8000 }) do
    for _, again in ipairs({ 700, 1 }) do
      local got, spent = start(theme, stopAt, again)
      ends = math.max(ends, spent)
      if again == 1 and got ~= "message" and got ~= "create() raised" then half = half + 1 end
    end
  end
  local quiet = ends <= 4 * cost and half == 0
  if not quiet then failures = failures + 1 end
  say(string.format("%s %-6s stopped again and again, the creation ends after %d instructions at most; under a lasting limit %d of 4 live on",
    quiet and "ok  " or "FAIL", theme, ends, half))
end
Stubs.releaseCard()
os.exit(failures == 0 and 0 or 1)
