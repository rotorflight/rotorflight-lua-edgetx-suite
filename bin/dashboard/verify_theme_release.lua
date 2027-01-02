-- What the load of a theme lets go of, and what the first load leaves to the next call (widgets/dashboard/runtime.lua,
-- releaseUnusedThemes and reloadPreferencesIfNeeded), with the real widget.
--   lua5.3 bin/dashboard/verify_theme_release.lua
--   release     a change of theme drops the modules of the one before, unless another phase of this widget or another widget
--               uses it; the shared Default and the new theme stay;
--   first load  a call that the first theme's load was carried to does not look at the settings files as well, and the look
--               follows. Where the load falls into a call by itself, the two may share it.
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

local atStart = {}
for name in pairs(_G) do atStart[name] = true end

local clock, looks = 450, 0
local function powerOn(settings)
  for name in pairs(_G) do if not atStart[name] then _G[name] = nil end end
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.clearCard()
  Stubs.prefsStat = nil
  local file = assert(io.open("/SCRIPTS/RFSUITE/user/preferences.lua", "w"))
  io.write(file, "return { dashboard = { " .. settings .. ", standby_intro_seen = true } }\n-- generation 1 \n")
  io.close(file)
  _G.rfsuite = nil
  clock, looks = 450, 0
  _G.getTime = function() return clock end
  local load, stat = _G.loadScript, _G.fstat
  _G.loadScript = function(path, mode)
    if string.sub(path, 1, 9) == "/WIDGETS/" then return loadfile("src/widgets/" .. string.sub(path, 10)) end
    return load(path, mode)
  end
  _G.fstat = function(path, ...)
    if string.find(path, "preferences.lua", 1, true) then looks = looks + 1 end
    return stat(path, ...)
  end
  return assert(loadScript("/WIDGETS/rfsuite/main.lua"))()
end

local function create(main)
  local w = main.create({ x = 0, y = 0, w = 800, h = 458 }, {})
  assert(w.createError == nil, w.createError)
  return w
end

local function settle(main, w, gap)
  for i = 1, 40 do
    clock = clock + (gap or 10)
    main.refresh(w, nil, nil)
    if w.theme ~= nil and w._themeSourcesPending == nil then return i end
  end
  error("no theme stands")
end

local BASE = "widgets/dashboard/themes/"
local function held(folder)
  for path in pairs(_G.rfsuite.modules) do
    if string.find(path, BASE .. folder .. "/", 1, true) then return true end
  end
  return false
end

local function change(w, theme)
  w.preferences.dashboard = { theme_preflight = theme, theme_per_phase = w.preferences.dashboard.theme_per_phase,
    theme_inflight = w.preferences.dashboard.theme_inflight }
  w.reload(w, false)
end

do
  local main = powerOn('theme_preflight = "system/grid"')
  local w = create(main)
  settle(main, w)
  check(held("grid"), "Grid stands and its modules are held (control)")
  local layout = _G.__rfsuiteThemeGridLayoutModule
  change(w, "system/urban")
  check(w.themePath == "system/urban" and held("urban"), "Urban is loaded", w.themePath)
  check(not held("grid"), "Grid's modules go with the change")
  check(layout ~= nil and _G.__rfsuiteThemeGridLayoutModule == nil, "and the global that held one of them")
  change(w, "system/grid")
  check(held("grid") and not held("urban"), "and the other way round")
end

do
  local main = powerOn('theme_preflight = "system/grid", theme_per_phase = true, theme_inflight = "system/grid"')
  local w = create(main)
  settle(main, w)
  change(w, "system/urban")
  check(held("urban") and held("grid"), "a theme chosen for the flight stays while another stands on the ground")
  check(w.flightMode == "preflight" and w.themePath == "system/urban", "the ground's theme stands", w.themePath)
end

do
  local main = powerOn('theme_preflight = "system/grid"')
  local w = create(main)
  settle(main, w)
  local other = create(main)
  settle(main, other)
  change(w, "system/urban")
  check(held("urban") and held("grid"), "a theme another dashboard shows stays")
  change(other, "system/urban")
  check(not held("grid"), "and goes with the last one that showed it")
end

local carriedLoads = 0
for _, gap in ipairs({ 10, 60, 100, 110, 120, 150 }) do
  local main = powerOn('theme_preflight = "system/grid"')
  local w = create(main)
  local label = string.format("calls %.2f s apart: ", gap / 100)
  local at, before, last = nil, 0, 0
  for i = 1, 40 do
    clock = clock + gap
    local had, carried = looks, w._startLoad == true and w._themeReloadPending == true
    main.refresh(w, nil, nil)
    if at == nil and w.theme ~= nil then
      at = i
      if carried then
        carriedLoads = carriedLoads + 1
        check(looks == had, label .. "the settings are not looked at in the call the first load was carried to", looks - had)
      end
      before, last = looks, clock
    elseif at ~= nil and looks > before then
      -- Within the interval of a second and the call it falls into.
      check(clock - last <= 100 + gap and (gap < 100 or i == at + 1), label .. "the look follows", i - at)
      last = nil
      break
    end
  end
  check(at ~= nil and last == nil, label .. "the theme came and the settings were looked at behind it", at)
end
check(carriedLoads >= 4, "the first load was carried at most of these distances (control)", carriedLoads)

Stubs.releaseCard()
say(string.format("theme release: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
