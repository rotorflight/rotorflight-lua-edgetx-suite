-- The dashboard and the service widget read the radio's settings again by themselves after a read that failed. Offline:
--
--   lua5.3 bin/core/verify_widgets_read_settings_again.lua
--   lua5.3 bin/core/verify_widgets_read_settings_again.lua --verbose
--
-- Both widgets' real runtimes run over the accounting stubs. lib/preferences.lua is the real one but for its load, which
-- answers, while the card "fails", what the real one answers then: the declared defaults, marked with `loadError`
-- (bin/core/verify_radio_settings_unread.lua runs the real one against a card that fails).
-- The file's size and time never change, so nothing but the mark can make a widget read it again. What is checked:
--   failed at the start      read again within 31 s of the card's recovery, without a save in the tool, and read once for it;
--   while the card fails     one read in 30 s, and the dashboard neither drops its theme nor builds its screen;
--   failed behind a change   the settings in hand stay; also where the card did not even list the file in that look,
--                            so that its old stamp is there again at the next one. They are marked until then, and
--                            lib/preferences.lua writes no marked settings over the file;
--   armed                    nothing is read;
--   read, or an empty file   not read again.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/core/verify_widgets_read_settings_again.lua [--verbose]\n")
    os.exit(2)
  end
end

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then
    print((ok and "ok   " or "FAIL ") .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local DARK, LIGHT = "dark", "light"

-- One widget on a card of its own. `card`: fails, the card does not give the file; lists, whether a look finds it; size.
local function world(host, card)
  Stubs.clearCard()
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  local w = { card = card, loads = 0, drops = 0, builds = 0 }
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  local path = Preferences.getPath()
  Preferences.load = function()
    w.loads = w.loads + 1
    if card.fails then return Preferences.unreadDefaults("the file could not be read"), false end
    local prefs = Preferences.defaults()
    if card.size == 0 or card.gone then
      prefs.absentAtLoad = true
      return prefs, false
    end
    prefs.general.color_scheme = DARK
    prefs.general.log_runs = card.runs or 10
    return prefs, true
  end
  w.save = Preferences.save
  local stat = fstat
  fstat = function(name)
    if name ~= path then return stat(name) end
    if card.lists == false then return nil end
    return { size = card.size or 500, time = { year = 2027, mon = 1, day = 1, hour = 1, min = 1, sec = card.sec or 1 } }
  end
  local build = lvgl.build
  lvgl.build = function(...)
    w.builds = w.builds + 1
    return build(...)
  end
  if host == "dashboard" then
    w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 480, h = 270 }, {})
  else
    w.widget = _G.rfsuite.require("widgets/service/runtime.lua").new({ x = 0, y = 0, w = 200, h = 100 }, {})
  end
  function w.scheme() return w.widget.preferences.general.color_scheme end
  -- Runs `seconds`; answers after how many of them the widget held the pilot's settings.
  function w.run(seconds)
    local held
    for i = 1, math.floor(seconds * 10 + 0.5) do
      Stubs.tick()
      local had = w.widget.theme ~= nil
      w.widget.refresh(w.widget, nil, nil)
      if had and w.widget.theme == nil then w.drops = w.drops + 1 end
      if not held and w.scheme() == DARK then held = i / 10 end
    end
    return held
  end
  return w
end

for _, host in ipairs({ "service", "dashboard" }) do
  local function label(text) return host .. ", " .. text end

  local w = world(host, { fails = true })
  w.run(5)
  check(w.widget.preferences.loadError ~= nil and w.scheme() == LIGHT, label("failed at the start: it holds the marked defaults (control)"))
  local loads, drops, builds = w.loads, w.drops, w.builds
  w.run(120)
  check(w.loads - loads >= 3 and w.loads - loads <= 4, label("while the card fails: one read in 30 s"), (w.loads - loads) .. " in 120 s")
  check(w.drops == drops, label("while the card fails: no theme is dropped"), w.drops - drops)
  if host == "dashboard" then
    local clean = world(host, {})
    clean.run(5)
    local before = clean.builds
    clean.run(120)
    check(w.builds - builds <= clean.builds - before, label("while the card fails: no more screens are built than without the fault"),
      (w.builds - builds) .. ", " .. (clean.builds - before))
  end

  w = world(host, { fails = true })
  w.run(5)
  w.card.fails = false
  loads = w.loads
  local held = w.run(60)
  check(w.loads - loads == 1, label("failed at the start: one read takes them over"), w.loads - loads)
  check(held ~= nil and held <= 31, label("failed at the start: read again by itself"), held)
  check(w.widget.preferences.loadError == nil and _G.rfsuite.preferences == w.widget.preferences,
    label("failed at the start: the whole suite has them then"))
  loads = w.loads
  w.run(120)
  check(w.loads == loads, label("read: not read again"), w.loads - loads)

  w = world(host, {})
  w.run(5)
  check(w.scheme() == DARK, label("read at the start (control)"))
  local inHand = w.widget.preferences
  w.card.fails, w.card.sec, w.card.runs = true, 2, 7
  loads = w.loads
  w.run(40)
  check(w.loads > loads, label("failed behind a change: it was read (control)"), w.loads - loads)
  check(w.widget.preferences == inHand and _G.rfsuite.preferences == inHand, label("failed behind a change: the settings in hand stay"))
  local saved, why = w.save(w.widget.preferences)
  check(saved == false and why == "unread", label("failed behind a change: they are not saved over it"), why)
  w.card.fails = false
  w.run(40)
  check(w.widget.preferences.general.log_runs == 7, label("failed behind a change: the change is taken once the card gives it"),
    w.widget.preferences.general.log_runs)

  w = world(host, { fails = true })
  w.run(5)
  Stubs.sensors["ARM"] = 1
  w.run(5)
  check(_G.rfsuite.require("tasks/msp/runtime.lua").getState().lastArmed == true, label("armed (control)"))
  w.card.fails, loads = false, w.loads
  w.run(60)
  check(w.loads == loads, label("armed: nothing is read"), w.loads - loads)
  Stubs.sensors["ARM"] = 0
  held = w.run(40)
  check(held ~= nil, label("armed: read behind the disarm"), held)

  if host == "dashboard" then
    -- The card then lists no file for a while, which reads as a new card: no answer either behind a read that failed.
    w = world(host, {})
    w.run(5)
    w.card.fails, w.card.sec = true, 2
    w.run(10)
    inHand, loads = w.widget.preferences, w.loads
    w.card.fails, w.card.lists, w.card.gone = false, false, true
    w.run(40)
    check(w.loads > loads and w.widget.preferences == inHand, label("the file not listed behind it: the settings in hand stay"), w.loads - loads)
    w.card.lists, w.card.gone = nil, nil
    w.run(40)
    check(w.widget.preferences ~= inHand and w.scheme() == DARK, label("the file not listed behind it: read once it is there"))

    -- The call that takes in an arm: the MSP runtime's word on it is there ahead of the dashboard's own.
    w = world(host, { fails = true })
    w.run(5)
    local Msp = _G.rfsuite.require("tasks/msp/runtime.lua")
    local news = Msp.passNews
    Msp.passNews = function()
      local answers, id, _, armings = news()
      return answers, id, true, armings
    end
    loads = w.loads
    w.run(40)
    check(w.loads == loads, label("an arm taken in by the MSP runtime alone: nothing is read"), w.loads - loads)
    Msp.passNews = news
    w.run(2)
    check(w.loads > loads, label("an arm taken in by the MSP runtime alone: read behind it (control)"), w.loads - loads)
  end

  -- The dashboard reads nothing while the card does not list the file.
  if host == "service" then
    w = world(host, {})
    w.run(5)
    w.card.lists, w.card.fails = false, true
    loads = w.loads
    w.run(40)
    check(w.loads > loads, label("failed and not listed: it was read (control)"), w.loads - loads)
    loads = w.loads
    w.card.lists, w.card.fails = nil, false
    w.run(60)
    check(w.loads > loads and w.scheme() == DARK and w.widget.preferences.loadError == nil,
      label("failed and not listed: read again though the old stamp is back"), w.loads - loads)
  end

  w = world(host, { size = 0 })
  w.run(5)
  loads = w.loads
  w.run(120)
  check(w.loads == loads, label("an empty file: not read again"), w.loads - loads)
end

print(string.format("widgets read the settings again: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
