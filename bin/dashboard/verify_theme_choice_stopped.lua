-- The dashboard works out which theme a model draws once and keeps the answer: resolveThemePathForState for the next passes,
-- noteModelTheme, with the model's settings, for the screen that stays when the battery is unplugged after a flight, and
-- modelDashboardMoved, which tells the pass that a model's settings have changed. EdgeTX stops a call at its instruction limit
-- wherever that falls. Stopped at any point from there to where the reload has begun, in that call or in the one the reload is
-- put off to, while another model's settings come in, the dashboard has the same theme, the same theme settings and the same
-- kept answer two seconds later as one that was not stopped, and right behind the stop it never has one model's theme beside the
-- other's settings. Run from the repository root:
--
--   lua5.3 bin/dashboard/verify_theme_choice_stopped.lua [--verbose | --self-test | --where]
--
-- The limit is raised once in a call and what takes it goes on, as on the radio; the stops here do the same. --self-test puts the
-- old orders back, the question noted before the answer, and each has to fail. --where checks nothing and prints how far into the
-- call the watched part stands.
local verbose, where = arg[1] == "--verbose", arg[1] == "--where"
local RUNTIME = "src/rfsuite/widgets/dashboard/runtime.lua"
-- What is changed, from, to, and the case below it shows in.
local BROKEN = {
  { "the resolver's question kept before its answer", "  themePathMemo = { dashboard = dashboard, modelPrefs = modelPrefs, slotMode = slotMode, chosen = chosen, reason = reason }\n",
    "  themePathMemo.dashboard = dashboard\n  themePathMemo.modelPrefs = modelPrefs\n  themePathMemo.slotMode = slotMode\n"
      .. "  themePathMemo.chosen = chosen\n  themePathMemo.reason = reason\n", 1 },
  { "the model noted before its theme", "  self.modelTheme = { theme = kept, prefs = modelPrefs, dashboard = dashboard }\n",
    "  self.modelTheme = self.modelTheme or {}\n  self.modelTheme.prefs, self.modelTheme.dashboard = modelPrefs, dashboard\n  self.modelTheme.theme = kept\n", 1 },
  { "a model's settings noted as seen and not as changed", "    local modelPrefsChanged = self._modelMoved\n",
    "    local modelPrefsChanged = self._modelMoved\n    self._modelMoved = nil\n", 3 },
  { "a reload that was put off crossed out before it is counted", "    local tries = self._themeLoadTries or 0\n",
    "    self._themeReloadPending = nil\n    self._modelMoved = nil\n    local tries = self._themeLoadTries or 0\n", 3 },
  { "the table compared last left standing", "  self.lastModelPreferences = false\n", "", 4 },
}
if arg[1] == "--self-test" then
  local missed = 0
  for i, change in ipairs(BROKEN) do
    local _, how, code = os.execute((arg[-1] or "lua5.3") .. " bin/dashboard/verify_theme_choice_stopped.lua --broken " .. i .. " > /dev/null")
    local caught = how == "exit" and code == 4 -- a failed check; a crash is 1, a failed control 3, and neither is a verdict
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. change[1])
  end
  print(string.format("theme choice stopped self-test: %d changes, %d missed", #BROKEN, missed))
  os.exit(missed == 0 and 0 or 1)
end
local broken = arg[1] == "--broken" and assert(BROKEN[tonumber(arg[2])], "no such change") or nil

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local say, pcall = print, pcall

local f = assert(io.open(RUNTIME, "rb"))
local source = string.gsub(f:read("a"), "\r\n", "\n")
f:close()
if broken then
  local first, last = string.find(source, broken[2], 1, true)
  if not first or string.find(source, broken[2], last + 1, true) then say("not found exactly once: " .. broken[2]) os.exit(3) end
  source = string.sub(source, 1, first - 1) .. broken[3] .. string.sub(source, last + 1)
end
-- The lines of a function of the file, from its head to the `end` at the margin.
local function lines(head)
  local first = assert(string.find(source, "\n" .. head, 1, true), head)
  local last = assert(string.find(source, "\nend\n", first, true))
  local function line(at) return select(2, string.gsub(string.sub(source, 1, at), "\n", "")) + 1 end
  return { line(first), line(last) }
end
local WATCHED = { lines("local function resolveThemePathForState("), lines("local function noteModelTheme("), lines("local function modelDashboardMoved(") }
-- And the pass itself from the question about the model's settings to the one about the phase.
do
  local first = assert(string.find(source, "    local modelPrefsChanged = ", 1, true))
  local last = assert(string.find(source, "\n      self.flightMode = nextMode\n", first, true))
  local function line(at) return select(2, string.gsub(string.sub(source, 1, at), "\n", "")) + 1 end
  WATCHED[4] = { line(first), line(last) }
  -- The beginning of the reload, which alone is stopped in the calls behind the change as well.
  first = assert(string.find(source, "  local function reloadActiveTheme(", 1, true))
  WATCHED[5] = { line(first), line(assert(string.find(source, "local starting = self._startLoad ~= nil", first, true))), true }
end

local atStart = {}
for name in pairs(_G) do atStart[name] = true end
local clock
local function powerOn()
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  Stubs.clearCard()
  Stubs.prefsStat = nil
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, 'return {\n  dashboard = { theme_preflight = "system/default", standby_intro_seen = true },\n}\n-- generation 1 \n')
  io.close(file)
  clock = 450
  _G.getTime = function() return clock end
  local plain = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    if string.match(path, "/widgets/dashboard/runtime%.lua$") then return assert(load(source, "@" .. RUNTIME)) end
    return plain(path, mode)
  end
end

local function model(ground, after, scheme)
  return { dashboard = { overrides = true, model_theme_preflight = ground, model_theme_postflight = after, cfg_system_urban_scheme = scheme } }
end
local CASES = {
  { "another model's settings behind the first one's", model("system/rfstatus"), model("system/@srb-rc") },
  { "with a theme of its own after the flight", model("system/rfstatus"), model("system/@srb-rc", "system/@rt-rc"), true },
  { "the same theme with other settings", model("system/urban", nil, "light"), model("system/urban", nil, "dark") },
  { "the other settings, the first ones once more, and the other again", model("system/urban", nil, "light"), model("system/urban", nil, "dark"), back = true },
}
-- The first model's settings come in refresh FIRST_AT, the other's in CHANGE_AT; refreshes a tenth of a second apart. The widget rests for 1.2 s behind a stop
-- (src/widgets/rfsuite/main.lua) and has a second to load the theme in after that.
local FIRST_AT, CHANGE_AT, LAST = 5, 14, 36
-- In the last case the first model's table is given again in the refresh behind the change, and the other's in this one. Only the
-- comparison of the settings is stopped there.
local AGAIN_AT = 32

--- One radio, the refresh of the change stopped at its `stopAt`-th instruction inside the two functions. Answers the theme on
--- screen, the one kept for after the unplug, how many such instructions there are, where it was stopped, and for --where the
--- first and last of them among all of the call's, with their number; last the theme that stood before the change.
local function run(case, stopAt)
  powerOn()
  _G.print = function() end
  local main = assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
  local widget = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  local places, at, inner, all, first, last, before, torn, looked, later = 0, nil, nil, 0, nil, nil, nil, nil, false, 0
  for i = 1, case.back and LAST + AGAIN_AT - CHANGE_AT or LAST do
    clock = 450 + i * 10
    inner = widget.createdLater or widget
    if i == FIRST_AT then
      inner.preferences.dashboard.theme_per_phase = case[4] == true
      _G.rfsuite.session.modelPreferences = case[2]
    end
    if i == CHANGE_AT then
      before = inner._themeShown
      _G.rfsuite.session.modelPreferences = case[3]
    end
    if case.back and i == CHANGE_AT + 1 then _G.rfsuite.session.modelPreferences = case[2] end
    if case.back and i == AGAIN_AT then _G.rfsuite.session.modelPreferences = case[3] end
    if i >= CHANGE_AT and i <= CHANGE_AT + 3 and not at then
      debug.sethook(function()
        local info = debug.getinfo(2, "Sl")
        if i == CHANGE_AT and string.find(info.source, "src/", 1, true) then all = all + 1 end
        if info.source ~= "@" .. RUNTIME then return end
        for number, part in ipairs(WATCHED) do
          if info.currentline >= part[1] and info.currentline <= part[2] and (i == CHANGE_AT or part[3]) and (number == 3 or not case.back) then
            places = places + 1
            if i == CHANGE_AT then first, last = first or all, all else later = later + 1 end
            if places == stopAt then at = info.currentline error("CPU limit", 0) end
            return
          end
        end
      end, "", 1)
    end
    pcall(main.refresh, widget, nil, nil)
    debug.sethook()
    if at and not looked then
      looked = true
      -- What answers for the screens without a link right now: a theme, and the settings it is drawn with.
      local kept = inner.modelTheme
      local theme = type(kept) == "table" and kept.theme or type(kept) == "string" and kept or nil
      local prefs = type(kept) == "table" and kept.prefs or inner._modelThemePrefs
      if theme and prefs and theme ~= (case[4] and prefs.dashboard.model_theme_postflight or prefs.dashboard.model_theme_preflight) then
        torn = theme
      end
    end
  end
  local kept, keptFor = inner.modelTheme, inner._modelThemePrefs
  if type(kept) == "table" then kept, keptFor = kept.theme, kept.prefs end
  kept = tostring(kept) .. ", scheme " .. tostring(keptFor and keptFor.dashboard.cfg_system_urban_scheme)
  local config = inner.state.themeConfig or {}
  return tostring(inner._themeShown) .. " by " .. tostring(inner.themePath) .. ", scheme " .. tostring(config.scheme), kept, places, at,
    first, last, all, before, torn, later
end

local checks, failures, controls = 0, 0, 0
local function check(ok, text)
  checks = checks + 1
  if not ok and string.find(text, "(control)", 1, true) then controls = controls + 1 end
  if not ok then failures = failures + 1 end
  if not ok or verbose then say((ok and "ok   " or "FAIL ") .. text) end
end
if broken then CASES = { CASES[broken[4]] } end
for _, case in ipairs(CASES) do
  local shown, kept, places, _, first, last, all, before, _, later = run(case, nil)
  if where then
    say(string.format("%s: instructions %d to %d of the call's %d", case[1], first, last, all))
  else
    local want = case[3].dashboard
    check(before == case[2].dashboard.model_theme_preflight, case[1] .. ": the first model's theme stands before (control), " .. tostring(before))
    check(shown == want.model_theme_preflight .. " by " .. want.model_theme_preflight .. ", scheme " .. tostring(want.cfg_system_urban_scheme), case[1] .. ": the model's theme stands (control), " .. shown)
    check(kept == (want.model_theme_postflight or want.model_theme_preflight) .. ", scheme " .. tostring(want.cfg_system_urban_scheme), case[1] .. ": and its theme is kept (control), " .. kept)
    check(places > (case.back and 20 or 60), case[1] .. ": enough places to stop at (control), " .. places)
    if not case.back then check(later > 10, case[1] .. ": the reload is put off to a later call and stopped there too (control), " .. later) end
    local wrongShown, wrongKept, tornKept, missed, example = 0, 0, 0, 0, ""
    for stopAt = 1, places do
      local s, k, _, at, _, _, _, _, torn = run(case, stopAt)
      if at == nil then missed = missed + 1 end
      if torn then tornKept = tornKept + 1 if tornKept == 1 then example = example .. "; line " .. tostring(at) .. " has " .. torn .. " beside the other's settings" end end
      if s ~= shown then wrongShown = wrongShown + 1 if wrongShown == 1 then example = example .. "; line " .. tostring(at) .. " shows " .. s end end
      if k ~= kept then wrongKept = wrongKept + 1 if wrongKept == 1 then example = example .. "; line " .. tostring(at) .. " keeps " .. k end end
    end
    check(missed == 0, case[1] .. ": each stop was made (control), " .. missed .. " missed")
    check(tornKept == 0, string.format("%s: %d of %d stops leave a theme beside the other model's settings%s", case[1], tornKept, places, example))
    check(wrongShown == 0, string.format("%s: %d of %d stops leave another theme on screen%s", case[1], wrongShown, places, example))
    check(wrongKept == 0, string.format("%s: %d of %d stops leave another theme for after the unplug%s", case[1], wrongKept, places, example))
  end
end
Stubs.releaseCard()
say(string.format("theme choice stopped: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or broken and (controls > 0 and 3 or 4) or 1)
