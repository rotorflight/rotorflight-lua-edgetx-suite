-- What the dashboard's creation costs, per theme, a pilot's own among them, with a long settings file. EdgeTX stops a widget's create() at the instruction
-- limit of a refresh and does not call it again: the widget then has to try again itself, and the pilot waits. So every theme has to
-- keep a margin there, on the card that makes it dearest: 120 stored theme settings, a model with sensors that have sent nothing
-- yet and a picture the card does not hold, and a clock that moves on inside the call, as the radio's does (the caps on the
-- sensor searches count per clock reading until a refresh has marked its pass).
-- And that what create() leaves out is done: the theme's readings are taken up within the first refreshes, on a pass that keeps
-- its margin as well. The dearest one is the first, which loads modules and reads the telemetry.
--   lua5.3 bin/dashboard/verify_create_budget.lua [--verbose]
local LIMIT, CREATE_BUDGET, REFRESH_BUDGET, REFRESHES = 20000, 12000, 17000, 12
-- With every log line written: the first refresh, which loads the modules, and the ones behind it, which bring the theme.
local FIRST_AT_TRACE, BEHIND_AT_TRACE = 19000, 17000
-- In hundredths of a second. Behind a second the calls also meet the work that falls due once a second and every few seconds.
local GAPS = { 2, 10, 20, 35, 60, 100, 110, 120 }
-- A theme of the pilot's own, read from the folder of the tests.
local USER, OWN = "/SCRIPTS/RFSUITE/user/dashboard/", "user/srb-rc"
-- Two processes at a time: every instruction of some thousand calls is counted.
local PARTS, part = 2, arg and arg[1] == "--part" and tonumber(arg[2]) or nil
if part == nil then
  local running, failed = {}, 0
  local more = arg and arg[1] == "--verbose" and " --verbose" or ""
  for i = 1, PARTS do running[i] = assert(io.popen("lua5.3 bin/dashboard/verify_create_budget.lua --part " .. i .. more .. " 2>&1")) end
  for i = 1, PARTS do
    io.write(running[i]:read("a"))
    if not running[i]:close() then failed = failed + 1 end
  end
  os.exit(failed == 0 and 0 or 1)
end
local TICK = 500 -- instructions per 10 ms: a slow radio, which grants the most searches
local verbose = arg and arg[3] == "--verbose"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    io.stderr:write("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "") .. "\n")
  end
end

-- The suite's own instructions. The stubs are C on a radio, and the English bundle is in no package: the texts are resolved there.
local spent, counting = 0, false
local function bill()
  local file = debug.getinfo(2, "S").source
  if (string.find(file, "src/", 1, true) or string.find(file, "bin/themes/fixtures/", 1, true)) and not string.find(file, "/i18n/en.lua", 1, true) then spent = spent + 1 end
end
local function count(fn, ...)
  spent, counting = 0, true
  collectgarbage("collect"); collectgarbage("stop")
  debug.sethook(bill, "", 1)
  local ok, result = pcall(fn, ...)
  debug.sethook()
  collectgarbage("restart")
  counting = false
  if not ok then error(result, 0) end
  return spent, result
end

local atStart = {}
for name in pairs(_G) do atStart[name] = true end

local LEVEL = nil
local function settingsText(theme)
  local lines = { "return {", "  dashboard = {", '    theme_preflight = "' .. theme .. '",', "    standby_intro_seen = true," }
  for _, name in ipairs({ "deck", "grid", "urban" }) do
    for i = 1, 40 do lines[#lines + 1] = string.format("    cfg_system_%s_setting_number_%d = %d,", name, i, i * 10) end
  end
  if LEVEL then table.insert(lines, 2, '  general = { debug_level = "' .. LEVEL .. '" },') end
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
  _G.getTime = function() return clock.at + (counting and math.floor(spent / TICK) or 0) end
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    if string.sub(path, 1, #USER) == USER then path = "bin/themes/fixtures/" .. string.sub(path, #USER + 1) end
    return load(path, mode)
  end
  return clock
end

local themes = {}
do
  local pipe = assert(io.popen("ls -1 src/rfsuite/widgets/dashboard/themes 2>/dev/null"))
  for name in pipe:lines() do
    local init = io.open("src/rfsuite/widgets/dashboard/themes/" .. name .. "/init.lua", "r")
    if init then init:close(); themes[#themes + 1] = "system/" .. name end
  end
  pipe:close()
end
check(#themes >= 10, "the shipped themes are found (control)", #themes)
themes[#themes + 1] = OWN
for i = #themes, 1, -1 do if i % PARTS + 1 ~= part then table.remove(themes, i) end end

for _, theme in ipairs(themes) do
  local clock = powerOn(theme)
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  local created, w = count(main.create, { x = 0, y = 0, w = 800, h = 458 }, {})
  check(type(w) == "table" and w.createError == nil and w.theme == nil, theme .. ": the dashboard is created, without a theme",
    type(w) == "table" and (w.createError or w.themePath) or w)
  check(created <= CREATE_BUDGET, theme .. ": create() keeps its margin to the limit of " .. LIMIT, created .. " of " .. CREATE_BUDGET)
  local dearest = 0
  for i = 1, REFRESHES do
    clock.at = 450 + i * 10
    dearest = math.max(dearest, (count(main.refresh, w, nil, nil)))
  end
  check(dearest <= REFRESH_BUDGET, theme .. ": the first refreshes keep their margin too", dearest .. " of " .. REFRESH_BUDGET)
  check(w.themePath == theme and w._themeShown == theme and w.theme ~= nil, theme .. ": the theme stands after the first refreshes", w.themePath)
  -- The same readings a load in one piece leaves (widget.reload runs both halves in one call, uncounted here).
  local taken, waiting = #w.boxSources, w._themeSourcesPending ~= nil
  local built = w.built == true
  w.reload(w, false)
  check(not waiting and taken == #w.boxSources and taken > 0, theme .. ": the second half of the load has run",
    taken .. " of " .. #w.boxSources .. " readings")
  check(built, theme .. ": a screen stands after the first refreshes")
  if verbose then print(string.format("%-16s create %5d  dearest refresh %5d  sources %d", theme, created, dearest, taken)) end
end

-- The theme's file, the modules of the first tick and the telemetry read each have a call of their own, however far apart the
-- calls are: a radio that is connecting makes them about 0.2 s apart, a slow one half a second and more.
LEVEL = "trace"
for _, theme in ipairs(themes) do
  local worst, where, first = 0, "", 0
  for _, gap in ipairs(GAPS) do
    local clock = powerOn(theme)
    local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
    local w = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
    check(_G.rfsuite.preferences.general.debug_level == LEVEL, theme .. ": the log level is set (control)")
    local loadedAt = nil
    for i = 1, math.max(12, 120 // gap) do
      clock.at = 450 + i * gap
      local read, had = w._lastTelemetryReadAt, w.theme ~= nil
      local spent_ = count(main.refresh, w, nil, nil)
      if i == 1 then first = math.max(first, spent_)
      elseif spent_ > worst then worst, where = spent_, string.format("call %d, %.2f s apart", i, gap / 100) end
      if not had and w.theme ~= nil then
        loadedAt = i
        check(i > 1 and w._lastTelemetryReadAt == read, string.format("%s: its file shares no call with the first tick or a read, %.2f s apart", theme, gap / 100), i)
      end
    end
    check(loadedAt ~= nil and w._themeSourcesPending == nil and #w.boxSources > 0, string.format("%s: the theme stands, %.2f s apart", theme, gap / 100), loadedAt)
  end
  check(first <= FIRST_AT_TRACE, theme .. ": the first refresh keeps off the limit at trace", first .. " of " .. FIRST_AT_TRACE)
  check(worst <= BEHIND_AT_TRACE, theme .. ": the ones behind it keep their margin at trace", worst .. " of " .. BEHIND_AT_TRACE .. ", " .. where)
  if verbose then print(string.format("%-16s at trace: first %5d, behind it %5d (%s)", theme, first, worst, where)) end
end

Stubs.releaseCard()
print(string.format("create budget, part %d: %d checks, %d failures", part, checks, failures))
os.exit(failures == 0 and 0 or 1)
