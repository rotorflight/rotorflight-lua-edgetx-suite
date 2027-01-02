-- The user levels: which menu entries a pilot sees on Beginner, Intermediate and Advanced.
--   lua5.3 bin/ui/verify_user_level.lua     run from the repository root; exit 0 green, 1 failed checks
-- What is REAL: the manifest, the menu registry, the settings store with its card on disk, the tool
-- (ui/home.lua) with Settings > General, and the rolling quick menu's tree. What is STUBBED: the firmware.
-- What is checked: the level of every entry (the lists below are the assignment); no menu that shows
-- nothing, on any level; a page opened from outside the menu -- a dashboard key, a row of the quick menu, a
-- button of the setup wizard -- opens on every level; the armed lock of a submenu follows the entries it
-- shows; the stored level survives a file that cannot be read; the choice is written by Save alone.
-- No pixels are measured; that the notice ends above its button is counted from the radio's font widths.

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

-- The assignment: the first level that shows an entry, by its path of entry ids. An entry that is not
-- here shows on every level the menu above it shows on.
local INTERMEDIATE = {
  "flight_tuning/pids",
  "setup/telemetry", "setup/accelerometer", "setup/alignment", "setup/ports", "setup/servos", "setup/esc_motors",
  "setup/gps", "setup/mixer/tail", "setup/mixer/trims", "setup/power/smartfuel", "setup/power/preferences",
  "setup/controls/adjustments", "setup/controls/stats",
  "setup/governor/time", "setup/governor/filters", "setup/governor/curves",
  "tools/copy_profiles", "tools/diagnostics", "settings/audio",
}
local ADVANCED = {
  "flight_tuning/advanced", "setup/servos/bus", "setup/controls/beepers",
  "setup/esc_motors/esc_tools", "setup/esc_motors/motor_override", "setup/esc_motors/srxl2",
}
local EXPECTED = {}
for _, path in ipairs(INTERMEDIATE) do EXPECTED[path] = 2 end
for _, path in ipairs(ADVANCED) do EXPECTED[path] = 3 end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local PREF = "/SCRIPTS/RFSUITE/user/preferences.lua"
local LEGACY = "/SCRIPTS/RFSUITE/user/preferences.ini"

-- The card, byte for byte on every host, and its directory with the size of each file on it.
local stubOpen = io.open
local function cardOpen(path, mode)
  return stubOpen(path, string.gsub(mode or "r", "b", "") .. "b")
end
local function world(files)
  io.open = cardOpen
  Stubs.clearCard()
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
  Stubs.installTool()
  io.open = cardOpen
  _G.fstat = function(path)
    local f = cardOpen(path, "r")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return { size = size, time = 0 }
  end
  for path, body in pairs(files or {}) do
    local f = assert(io.open(path, "w"))
    io.write(f, body)
    io.close(f)
  end
end
local function readCard(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local body = io.read(f, 100000)
  io.close(f)
  return body
end
local function stored(level)
  return 'return {\n  general = { color_scheme = "dark"' .. (level and ', user_level = "' .. level .. '"' or "")
    .. " },\n}\n-- generation 1 \n"
end

world()
local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()

-- ── The manifest ──────────────────────────────────────────────────────────────
local manifest = assert(loadfile("src/rfsuite/app/manifest.lua"))()
local Registry = assert(loadfile("src/rfsuite/app/menu_registry.lua"))()

local entryCount = 0
do
  local seen = {}
  local function walk(prefix, pages)
    for _, entry in ipairs(pages or {}) do
      entryCount = entryCount + 1
      local path = prefix .. entry.id
      check(entry.minLevel == EXPECTED[path], "the level of " .. path, tostring(entry.minLevel) .. ", expected " .. tostring(EXPECTED[path]))
      seen[path] = true
      local menu = manifest.menus[entry.menuId]
      walk(path .. "/", menu and menu.pages)
    end
  end
  for _, section in ipairs(manifest.sections) do walk("", section.pages) end
  for path in pairs(EXPECTED) do check(seen[path], "the assignment names an entry of the menu", path) end
  check(entryCount > 100, "the whole menu was walked (control)", entryCount)
end

-- ── The registry ──────────────────────────────────────────────────────────────
local function registry(level, conditions)
  local all = { fblConnected = true, modelArmed = false, developerTools = true, previewSetupWizard = true,
    previewInflightTuning = true }
  for key, value in pairs(conditions or {}) do all[key] = value end
  return Registry.new(manifest, nil, { conditions = all, userLevel = level, apiVersionProvider = function() return "12.0.10" end })
end

-- The ids a menu shows, and what each card says.
local function shown(menu)
  local ids, cards = {}, {}
  if menu.isRoot() then
    for _, group in ipairs(menu.getRootGroups()) do
      for _, card in ipairs(group.cards) do ids[#ids + 1] = card.id; cards[card.id] = card.data end
    end
  else
    for _, card in ipairs(menu.getCards()) do ids[#ids + 1] = card.id; cards[card.id] = card.data end
  end
  return ids, cards
end

-- Every menu the pilot can stand in on `level`, by its own path; `visit(path, ids, cards, menuDef)`.
local function eachMenu(level, conditions, visit)
  local menu = registry(level, conditions)
  local function pagesOf(id) return manifest.menus[id] and manifest.menus[id].pages or {} end
  local function go(path, entries)
    local ids, cards = shown(menu)
    visit(path == "" and "(start)" or path, ids, cards)
    for _, entry in ipairs(entries) do
      if cards[entry.id] and cards[entry.id].enabled and #pagesOf(entry.menuId) > 0 and menu.openEntry(entry.id) then
        go(path .. "/" .. entry.id, pagesOf(entry.menuId))
        menu.goBack()
      end
    end
  end
  visit("(start)", shown(menu))
  for _, section in ipairs(manifest.sections) do
    for _, entry in ipairs(section.pages) do
      if #pagesOf(entry.menuId) > 0 and menu.openRootEntry(section.id, entry.id) then
        go(entry.id, pagesOf(entry.menuId))
        menu.goBack()
      end
    end
  end
end

for level = 1, 3 do
  for _, preview in ipairs({ true, false }) do
    local menus = 0
    eachMenu(level, { developerTools = preview, previewSetupWizard = preview, previewInflightTuning = preview },
      function(path, ids)
        menus = menus + 1
        check(#ids > 0, "level " .. level .. ": a menu shows at least one entry", path)
      end)
    check(menus >= 12, "level " .. level .. ": the menus were opened (control)", menus)
  end
end

-- A menu the level hides can still be opened from outside it, and must not be empty then either.
for id, menu in pairs(manifest.menus) do
  local any = #(menu.pages or {}) == 0
  for _, entry in ipairs(menu.pages or {}) do any = any or (entry.minLevel or 1) == 1 and entry.enabled ~= false end
  check(any, "a menu with entries has one for every level: the level belongs on the entry that opens it", id)
end

do
  local menu = registry(1)
  menu.openRootEntry("configuration", "flight_tuning")
  local ids, cards = shown(menu)
  check(table.concat(ids, ",") == "rates,tune_advisor,governor", "Beginner, Flight Tuning", table.concat(ids, ","))
  check(menu.openEntry("pids") == false and menu.getCurrentMenuId() == "flight_tuning_menu", "an entry the level hides is not opened from the menu")
  check(menu.openEntry("pids", true) == true and menu.getCurrentMenuId() == "flight_tuning_pids_page", "opened from outside the menu it is")
  menu.goBack()
  check(menu.getCurrentEntryId() == "rates", "back in the menu the cursor is on an entry that shows", menu.getCurrentEntryId())
  menu.setUserLevel(3)
  ids, cards = shown(menu)
  check(#ids == 5 and cards.pids ~= nil and cards.advanced ~= nil, "a raised level shows at once", table.concat(ids, ","))
  menu.setUserLevel(1)
  check(#(shown(menu)) == 3, "a lowered one too")
  -- Stopped at any of its lines (the widget's instruction limit), the change is made or it is not, and
  -- the cards say the same as the level; made again it is complete.
  local source, stops = debug.getinfo(menu.setUserLevel, "S").source, 0
  for stopAt = 1, 40 do
    menu.setUserLevel(1)
    shown(menu)
    local line, stopped = 0, false
    debug.sethook(function()
      if debug.getinfo(2, "S").source ~= source then return end
      line = line + 1
      if line == stopAt then debug.sethook(); stopped = true; error("CPU limit") end
    end, "l")
    pcall(menu.setUserLevel, 2)
    debug.sethook()
    if not stopped then break end
    stops = stops + 1
    local count = #(shown(menu))
    check(count == (menu.openEntry("pids") and 4 or 3), "stopped at line " .. stopAt .. " the cards say what the menu opens", count)
    if menu.getCurrentMenuId() ~= "flight_tuning_menu" then menu.goBack() end
    menu.setUserLevel(2)
    check(#(shown(menu)) == 4, "and made again it is complete, line " .. stopAt)
  end
  check(stops >= 4, "the change was stopped at its lines (control)", stops)
  local plain = registry(nil)
  plain.openRootEntry("configuration", "flight_tuning")
  check(#(shown(plain)) == 5, "a registry that was given no level hides nothing")
end

-- The other conditions of an entry hold for an opening from outside as they always have.
do
  local menu = registry(1, { previewSetupWizard = false })
  menu.openRootEntry("configuration", "wizards")
  check(menu.openEntry("helicopter_setup", true) == false, "a preview feature that is off stays closed from outside too")
  menu = registry(1, { modelArmed = true })
  check(menu.openRootEntry("configuration", "flight_tuning", true) == false, "an armed lock holds from outside too")
  menu = registry(1, { fblConnected = false })
  check(menu.openRootEntry("configuration", "setup", true) == false, "no flight controller holds from outside too")
  menu = Registry.new(manifest, nil, { conditions = { fblConnected = true }, userLevel = 1, apiVersionProvider = function() return "12.0.8" end })
  menu.openRootEntry("configuration", "setup")
  menu.openEntry("power")
  check(menu.openEntry("smartfuel", true) == false, "an older flight controller's version holds from outside too")
  -- The manifest has no entry that is switched off, so one is planted. Switched on, the same entry opens.
  local planted = { id = "planted", title = "Planted", menuId = "settings_audio_page" }
  local settings = manifest.menus.settings_admin.pages
  settings[#settings + 1] = planted
  for _, off in ipairs({ false, true }) do
    if off then planted.enabled = false end
    menu = registry(1)
    menu.openRootEntry("system", "settings")
    check(menu.openEntry("planted", true) == not off, off and "an entry that is switched off stays closed from outside too" or "switched on it opens (control)")
  end
  settings[#settings] = nil
  -- A menu that is locked only through its entries, stood beside while the model is armed.
  menu = registry(1)
  menu.openRootEntry("configuration", "setup")
  menu.setCondition("modelArmed", true)
  check(menu.openEntry("mixer") == false and menu.openEntry("mixer", true) == false, "a menu of locked entries is not opened while armed")
  -- Diagnostics keeps Session Logs open while armed, and the level that hides it is no reason to refuse it.
  menu = registry(1, { modelArmed = true })
  check(menu.openRootEntry("system", "tools") == false, "Beginner, armed: Tools is locked in the menu")
  check(menu.openRootEntry("system", "tools", true) and menu.openEntry("diagnostics", true) and menu.openEntry("session_logs", true),
    "and a page below it that stays open while armed opens from outside")
  local circle = { sections = { { id = "s", title = "S", pages = { { id = "a", title = "A", menuId = "m", hideWhenDisabled = true } } } },
    menus = { m = { title = "M", pages = { { id = "a", title = "A", menuId = "m", hideWhenDisabled = true } } } } }
  -- An entry that is switched off and gone from the menu is not one that menu shows.
  local gone = { sections = { { id = "s", title = "S", pages = { { id = "a", title = "A", menuId = "m" } } } }, menus = { m = { title = "M", pages = {
    { id = "locked", title = "L", menuId = "x", lockedWhileArmed = true }, { id = "off", title = "O", menuId = "y", enabledWhen = "never", hideWhenDisabled = true } } } } }
  check(Registry.new(gone, nil, { conditions = { modelArmed = true } }).getRootGroups()[1].cards[1].data.lockedByArm == true,
    "a switched-off entry that is not shown does not keep its menu open")
  check(pcall(function() Registry.new(circle, nil, { conditions = { modelArmed = true } }).getRootGroups() end), "menus that link in a circle end")
end

-- ── The armed lock ────────────────────────────────────────────────────────────
-- A tile that opens a menu is locked while armed exactly when every entry that menu shows is.
do
  local locks = {}
  for level = 1, 3 do
    local menu = registry(level, { modelArmed = true })
    local _, cards = shown(menu)
    for _, id in ipairs({ "flight_tuning", "setup", "wizards", "tools", "logs", "settings", "developer" }) do
      locks[#locks + 1] = (cards[id].lockedByArm == true) and id or nil
      check((cards[id].lockedByArm == true) == (cards[id].enabled == false), "locked and only then disabled: " .. id .. " on level " .. level)
    end
    local expected = level == 1 and "flight_tuning,setup,wizards,tools" or "flight_tuning,setup,wizards"
    check(table.concat(locks, ",") == expected, "the start menu's locks on level " .. level, table.concat(locks, ","))
    locks = {}
  end
  -- Stood in when the model is armed: Setup's submenus.
  local function setupLocks(level)
    local menu = registry(level)
    menu.openRootEntry("configuration", "setup")
    menu.setCondition("modelArmed", true)
    local ids, cards = shown(menu)
    local open = {}
    for _, id in ipairs(ids) do if not cards[id].lockedByArm then open[#open + 1] = id end end
    return table.concat(open, ",")
  end
  for level = 1, 3 do
    check(setupLocks(level) == "power", "in Setup only Power stays open while armed, level " .. level, setupLocks(level))
  end
  local menu = registry(1, { modelArmed = true })
  menu.setUserLevel(2)
  local _, cards = shown(menu)
  check(cards.tools.lockedByArm == false and cards.tools.enabled == true, "a level that shows Diagnostics opens Tools again")
  menu = registry(1)
  _, cards = shown(menu)
  check(cards.tools.lockedByArm == false and cards.wizards.lockedByArm == false, "disarmed nothing is locked (control)")
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

-- ── The stored level ──────────────────────────────────────────────────────────
do
  local function load(files)
    world(files)
    -- The store and the settings module are made new, as at a start of the radio.
    Home.init({ hosted = true })
    local Preferences = _G.rfsuite.require("lib/preferences.lua")
    local prefs = Preferences.load()
    local level = Preferences.userLevel(prefs)
    return level, prefs, Preferences
  end
  local function level(label, want, files)
    local got = load(files)
    check(got == want, "the level of " .. label, tostring(got) .. ", expected " .. want)
  end
  level("a radio with no settings file", 1, {})
  level("a file from before the levels", 1, { [PREF] = stored(nil) })
  level("a former settings file", 1, { [LEGACY] = "[general]\ncolor_scheme=dark\n" })
  level("a stored beginner", 1, { [PREF] = stored("beginner") })
  level("a stored intermediate", 2, { [PREF] = stored("intermediate") })
  level("a stored advanced", 3, { [PREF] = stored("advanced") })
  level("a word nobody knows", 1, { [PREF] = stored("expert") })
  level("a word written by hand", 3, { [PREF] = stored("Advanced") })
  level("a file that is broken", 3, { [PREF] = "return { general = " })

  -- The card lists the file and does not open it: nothing hidden, and the file stays what it was.
  local _, prefs, Preferences = nil, nil, nil
  local refuse = false
  world({ [PREF] = stored("intermediate") })
  Home.init({ hosted = true })
  Preferences = _G.rfsuite.require("lib/preferences.lua")
  io.open = function(path, mode)
    if refuse and string.gsub(path, "^SCRIPTS:", "/SCRIPTS") == PREF then return nil end
    return cardOpen(path, mode)
  end
  refuse = true
  prefs = Preferences.load()
  check(prefs.loadError ~= nil, "the load says that the file was not read (control)")
  check(Preferences.userLevel(prefs) == 3, "a file that cannot be read hides nothing")
  refuse = false
  local ok, why = Preferences.save(prefs)
  check(ok == false and why == "unread", "its settings are not saved", tostring(ok) .. " " .. tostring(why))
  check(readCard(PREF) == stored("intermediate"), "the stored level is still on the card")
  io.open = cardOpen
  local marked = Preferences.unreadDefaults("stopped")
  check(Preferences.userLevel(marked) == 3, "a load that was stopped hides nothing")
  check(Preferences.userLevel({}) == 3 and Preferences.userLevel(nil) == 3, "no settings at all hide nothing")

  -- Another page's save keeps a level and does not invent one.
  _, prefs, Preferences = load({ [PREF] = stored("intermediate") })
  prefs.general.color_scheme = "light"
  Preferences.save(prefs)
  check(string.find(readCard(PREF), 'user_level = "intermediate"', 1, true) ~= nil, "another setting's save keeps the level")
  _, prefs, Preferences = load({ [PREF] = stored(nil) })
  Preferences.save(prefs)
  check(string.find(readCard(PREF), "user_level", 1, true) == nil, "a save before a level was chosen writes none")
  -- A broken file is replaced by the next save, whoever saves. The level it held is lost with it, and none
  -- is made up: everything shows until the tool starts again, which then says where the level is.
  _, prefs, Preferences = load({ [PREF] = 'return { general = { user_level = "beginner"' })
  check(Preferences.save(prefs) == true and string.find(readCard(PREF), "user_level", 1, true) == nil, "a save over a broken file makes no level up", readCard(PREF))
  check(Preferences.userLevel(prefs) == 3, "and the menu stays as it is until then")
  -- A card that never had settings starts on Beginner and says so in its first file, whoever writes it.
  _, prefs, Preferences = load({})
  Preferences.save(prefs)
  check(string.find(readCard(PREF), 'user_level = "beginner"', 1, true) ~= nil, "the first file of a new card carries Beginner")
  _, prefs, Preferences = load({})
  prefs.general.user_level = "advanced"
  Preferences.save(prefs)
  check(string.find(readCard(PREF), 'user_level = "advanced"', 1, true) ~= nil, "or the level the pilot chose before")
  -- The card did not list its file at the load, and does now: nothing about the level is made up over it.
  world({})
  Home.init({ hosted = true })
  Preferences = _G.rfsuite.require("lib/preferences.lua")
  prefs = Preferences.load()
  check(prefs.absentAtLoad ~= nil, "the load found no file (control)")
  local late = assert(io.open(PREF, "w"))
  io.write(late, stored("advanced"))
  io.close(late)
  Preferences.save(prefs)
  check(string.find(readCard(PREF), 'user_level = "beginner"', 1, true) == nil, "a file that appears after the load is not taken for a new radio's")
  check(Preferences.userLevel(prefs) == 3, "and from then on these settings hide nothing", Preferences.userLevel(prefs))
  -- A save that broke off before its rename leaves the whole file under the temporary name. Where the card
  -- does not let it take its own name at the load, it is read all the same, and no new radio's: what an
  -- older release wrote there gets no level made up, and the pilot is told.
  local rename = _G.rename
  local function noRename() return 1 end
  world({ [PREF .. ".tmp"] = stored(nil) })
  _G.rename = noRename
  Home.init({ hosted = true })
  local unfinished = assert(find(Home.run, "state"))
  prefs = unfinished.preferences
  check(type(prefs.absentAtLoad) == "string", "an unfinished file was read (control)", type(prefs.absentAtLoad))
  check(unfinished.levelNoticeVisible == true, "over an unfinished file without a level the tool says where it is")
  _G.rename = rename
  check(_G.rfsuite.require("lib/preferences.lua").save(prefs) == true and readCard(PREF) ~= nil
    and string.find(readCard(PREF), "user_level", 1, true) == nil, "and its next save makes no level up", readCard(PREF))
  -- A new radio's first save that breaks off there: the level went into that file, and into the one behind it.
  world({})
  _G.rename = noRename
  Home.init({ hosted = true })
  Preferences = _G.rfsuite.require("lib/preferences.lua")
  prefs = Preferences.load()
  check(Preferences.save(prefs) ~= true and string.find(readCard(PREF .. ".tmp") or "", 'user_level = "beginner"', 1, true) ~= nil,
    "a first save that broke off holds Beginner already")
  _G.rename = rename
  check(Preferences.save(prefs) == true and string.find(readCard(PREF), 'user_level = "beginner"', 1, true) ~= nil, "and so does the next one")
  -- The store's own library missing from the card.
  local kept = _G.loadScript
  _G.loadScript = function(path, ...) if string.find(path, "config_store", 1, true) then return nil end return kept(path, ...) end
  local keptRequire = _G.rfsuite.require
  _G.rfsuite.require = function(path) if path == "lib/config_store.lua" then return nil end return keptRequire(path) end
  local bare = assert(loadfile("src/rfsuite/lib/preferences.lua"))()
  prefs = bare.load()
  check(prefs.loadError ~= nil and bare.userLevel(prefs) == 3, "a store that did not load hides nothing")
  _G.loadScript, _G.rfsuite.require = kept, keptRequire
end

-- ── The tool ──────────────────────────────────────────────────────────────────
do
  local readFbl = assert(find(Home.init, "readFblConnected"), "readFblConnected missing")
  for i = 1, 200 do
    local name, value = debug.getupvalue(readFbl, i)
    if not name then break end
    if name == "MspRuntime" then
      debug.upvaluejoin(readFbl, i, function() return value end, 1)
      debug.setupvalue(readFbl, i, { isFblConnected = function() return true end })
    end
  end
end
local function start(level, options)
  world({ [PREF] = stored(level) })
  options = options or {}
  options.hosted = true
  Home.init(options)
  return assert(find(Home.run, "state"), "home state missing")
end

for _, case in ipairs({ { nil, "rates,tune_advisor,governor" }, { "beginner", "rates,tune_advisor,governor" },
  { "intermediate", "pids,rates,tune_advisor,governor" }, { "advanced", "pids,rates,tune_advisor,governor,advanced" } }) do
  local state = start(case[1])
  state.menu.setCondition("fblConnected", true)
  state.menu.openRootEntry("configuration", "flight_tuning")
  local ids = table.concat((shown(state.menu)), ",")
  check(ids == case[2], "the tool's Flight Tuning with the file's " .. tostring(case[1]), ids)
end

-- What opens a page from outside the menu, read off the sources that do.
local targets, buttons = {}, 0
for _, path in ipairs({ "src/rfsuite/app/pages/helicopter_setup/steps/finish.lua", "src/rfsuite/widgets/dashboard/views.lua" }) do
  local f = assert(cardOpen(path, "r"))
  local text = f:read("a")
  f:close()
  for id in string.gmatch(text, 'openSuitePage%("([%w_]+)"%)') do targets[id] = path; buttons = buttons + 1 end
  local landings = string.match(text, "local TOOL_LANDINGS = (%b{})")
  if landings then for id in string.gmatch(landings, "([%w_]+)%s*=") do targets[id] = path; buttons = buttons + 1 end end
end
check(buttons == 3, "the buttons and keys that open a page were found (control)", buttons)
-- The pages the pilot may put in the quick menu: there on every level, and each opens its page.
do
  local Tree = _G.rfsuite.require("widgets/dashboard/menu_tree.lua")
  local hidden = {}
  local function below(pages, level)
    for _, entry in ipairs(pages or {}) do
      local own = math.max(level, entry.minLevel or 1)
      hidden[entry.menuId] = own > 1 or nil
      below(manifest.menus[entry.menuId] and manifest.menus[entry.menuId].pages, own)
    end
  end
  for _, section in ipairs(manifest.sections) do below(section.pages, 1) end
  _G.rfsuite.session = _G.rfsuite.session or {}
  local session = _G.rfsuite.session
  local was = { session.fblConnected, session.apiVersion }
  session.fblConnected, session.apiVersion = true, "12.10"
  local widget, above = { preferences = { general = { user_level = "beginner" } } }, 0
  for _, page in ipairs(_G.rfsuite.require("widgets/dashboard/menu_targets.lua").pages) do
    local row = Tree.target(widget, {}, page.id)
    check(row ~= nil and row.menuId == page.menuId, "on Beginner the quick menu keeps the page " .. page.id)
    if hidden[page.menuId] then above = above + 1 end
    targets[page.menuId] = "a page in the quick menu"
  end
  session.fblConnected, session.apiVersion = was[1], was[2]
  check(above >= 5, "some of them are above Beginner in the menu (control)", above)
end
targets.flight_tuning_advanced_menu, targets.diagnostics_menu = "a rolling menu's row", "a rolling menu's row"
local openLanding = assert(find(Home.init, "openLanding"), "openLanding missing")
for id, from in pairs(targets) do
  local state = start("beginner", { landing = id, visit = true })
  check(state.menu.getCurrentMenuId() == id and state.isClosing ~= true, "on Beginner the dashboard opens " .. id .. " (" .. from .. ")",
    state.menu.getCurrentMenuId())
  if #(manifest.menus[id].pages or {}) > 0 then
    check(#(shown(state.menu)) > 0, "and it is not an empty screen", id)
  end
  state = start("beginner")
  state.menu.setCondition("fblConnected", true)
  check(openLanding(id) == true and state.menu.getCurrentMenuId() == id, "on Beginner a page's button opens " .. id)
  -- Back goes up through the menus, none of them empty, to the start.
  local steps = 0
  while not state.menu.isRoot() and steps < 9 do
    steps = steps + 1
    check(#(manifest.menus[state.menu.getCurrentMenuId()].pages or {}) == 0 or #(shown(state.menu)) > 0,
      "back from " .. id .. " every menu shows something", state.menu.getCurrentMenuId())
    state.menu.goBack()
  end
  check(state.menu.isRoot(), "and back ends at the start", id)
end

-- ── Settings > General ────────────────────────────────────────────────────────
do
  local state = start("beginner")
  local pagePath = _G.rfsuite.paths.core .. "/app/pages/settings/general/page.lua"
  local page = assert(loadScript(pagePath, "t"))()
  local saved = nil
  local ctx = {
    preferences = state.preferences, menu = state.menu, x = 0, y = 0, w = 460, i18n = state.i18n,
    requestRebuild = function() end, savePreferences = _G.rfsuite.savePreferences,
    reportSave = function(outcome) saved = outcome end,
  }
  local function choice()
    ctx.children = {}
    page.build(ctx)
    local first
    for _, node in ipairs(ctx.children) do
      if node.type == "choice" then first = node; break end
    end
    return first
  end
  local field = choice()
  check(field ~= nil and #field.values == 3 and field.values[1] == "Beginner" and field.get() == 1,
    "the first choice on General is the level, and it shows the stored one", field and table.concat(field.values, ","))
  check(ctx.children[1] and ctx.children[1].text == "User level", "and it is the page's first row", ctx.children[1] and ctx.children[1].text)
  if field and #field.values == 3 then
    local before = readCard(PREF)
    field.set(3)
    check(page.hasUnsavedChanges() == true, "choosing a level is an unsaved change")
    check(readCard(PREF) == before, "and writes nothing")
    state.menu.setCondition("fblConnected", true)
    state.menu.openRootEntry("configuration", "flight_tuning")
    check(#(shown(state.menu)) == 3, "and leaves the menu as it is")
    page.onSave(ctx)
    check(saved ~= nil and saved.ok == true and page.hasUnsavedChanges() == false, "Save saves it")
    check(string.find(readCard(PREF), 'user_level = "advanced"', 1, true) ~= nil, "into the settings file")
    assert(find(Home.run, "M"), "home module table missing").buildUI()
    check(#(shown(state.menu)) == 5, "and the menu shows the entries of the new level", #(shown(state.menu)))
    -- A new start of the tool reads it back.
    Home.init({ hosted = true })
    state = assert(find(Home.run, "state"))
    state.menu.setCondition("fblConnected", true)
    state.menu.openRootEntry("configuration", "flight_tuning")
    check(#(shown(state.menu)) == 5, "the level is there after a new start")
  end
  -- The menu takes its level from the settings in front of every screen, however a save went.
  local function level()
    assert(find(Home.run, "M"), "home module table missing").buildUI()
    return state.menu.userLevel
  end
  -- Broken off before its rename: the level is in the settings, and the next save, of whatever page, writes it.
  state = start("advanced")
  local general, rename = state.preferences.general, _G.rename
  general.user_level = "beginner"
  _G.rename = function() return 1 end
  check(_G.rfsuite.savePreferences() ~= true and level() == 1, "after a save that broke off the menu says what the settings say", state.menu.userLevel)
  _G.rename = rename
  check(_G.rfsuite.savePreferences({ color_scheme = "light" }) == true and level() == 1
    and string.find(readCard(PREF), 'user_level = "beginner"', 1, true) ~= nil, "and the next one brings the file there", readCard(PREF))
  -- Chosen on General and refused by the card: the page takes the choice back, and the menu stays.
  state = start("beginner")
  page = assert(loadScript(pagePath, "t"))()
  ctx.preferences, ctx.menu, ctx.savePreferences = state.preferences, state.menu, _G.rfsuite.savePreferences
  field = choice()
  field.set(3)
  saved = nil
  io.open = function(path, mode)
    if string.find(mode or "r", "w", 1, true) then return nil, "refused" end
    return cardOpen(path, mode)
  end
  page.onSave(ctx)
  io.open = cardOpen
  check(saved ~= nil and saved.ok ~= true and readCard(PREF) == stored("beginner"), "a refused Save on General is told and writes nothing (control)", saved and saved.ok)
  check(level() == 1, "and the menu stays on the level that is stored", state.menu.userLevel)
  -- The card lists the file only now: the save is refused, and what the settings do not know hides nothing.
  world({})
  Home.init({ hosted = true })
  state = assert(find(Home.run, "state"))
  check(level() == 1, "no file listed: Beginner (control)", state.menu.userLevel)
  local late = assert(io.open(PREF, "w"))
  io.write(late, stored("advanced"))
  io.close(late)
  check(_G.rfsuite.savePreferences({ color_scheme = "light" }) ~= true and readCard(PREF) == stored("advanced") and level() == 3,
    "a file listed late is kept, and the menu hides nothing from then on", state.menu.userLevel)
  -- A level given from elsewhere stands as long as the settings keep theirs.
  state = start("beginner")
  level()
  state.menu.setUserLevel(3)
  check(level() == 3, "a screen gives the menu a level only where the settings changed theirs", state.menu.userLevel)
  -- A word nobody knows reads as Beginner in the menu and on the page, and the next Save writes what the page shows.
  state = start("expert")
  page = assert(loadScript(pagePath, "t"))()
  ctx.preferences, ctx.menu, ctx.savePreferences = state.preferences, state.menu, _G.rfsuite.savePreferences
  field = choice()
  check(field and field.get() == 1 and state.menu.userLevel == 1, "an unknown word shows as Beginner, as in the menu", field and field.get())
  page.onSave(ctx)
  check(string.find(readCard(PREF), 'user_level = "beginner"', 1, true) ~= nil and not string.find(readCard(PREF), "expert", 1, true),
    "and a Save writes the level that stands there", readCard(PREF))
  -- Over a broken file the page says what the menu does, and its Save stores what it says.
  world({ [PREF] = "return { general = " })
  Home.init({ hosted = true })
  state = assert(find(Home.run, "state"))
  page = assert(loadScript(pagePath, "t"))()
  ctx.preferences, ctx.menu, ctx.savePreferences = state.preferences, state.menu, _G.rfsuite.savePreferences
  field = choice()
  check(field and field.get() == 3, "over a broken file General shows Advanced, as the menu does", field and field.get())
  if field then
    field.set(2)
    page.onSave(ctx)
    assert(find(Home.run, "M"), "home module table missing").buildUI()
    check(string.find(readCard(PREF), 'user_level = "intermediate"', 1, true) ~= nil and state.menu.userLevel == 2, "and a level saved there counts at once", state.menu.userLevel)
  end
end

-- ── The notice ────────────────────────────────────────────────────────────────
-- Told once where the level is: on a card with settings in which no level was ever saved.
do
  local function screen()
    local text, button = {}, nil
    local function walk(nodes)
      for _, node in ipairs(nodes or {}) do
        if type(node) == "table" then
          if type(node.text) == "string" then text[#text + 1] = node.text end
          if node.type == "button" and node.text == "Close" then button = node end
          walk(node.children)
        end
      end
    end
    Stubs.lvgl.trees = {}
    assert(find(Home.run, "M"), "home module table missing").buildUI()
    walk(Stubs.lvgl.trees[#Stubs.lvgl.trees])
    return string.gsub(table.concat(text, " "), "%s+", " "), button
  end
  local function told(files, options)
    world(files)
    options = options or {}
    if options.hosted == nil then options.hosted = true end
    Home.init(options)
    local state = assert(find(Home.run, "state"))
    state.initialLoad = false
    state.restartNoticeVisible, state.moveFailedNoticeVisible = options.restart == true, options.moved == true
    local text, button = screen()
    return string.find(text, "Settings > General > User level", 1, true) ~= nil, button, state
  end
  local yes, button = told({ [PREF] = stored(nil) })
  check(yes and button ~= nil, "a card from before the levels: the tool says where the level is")
  if button then
    button.press()
    check(find(Home.run, "state").radioSaveEdit == nil, "read, nothing of the save is left to be reported")
    check(string.find(readCard(PREF), 'user_level = "beginner"', 1, true) ~= nil, "and the level is stored")
    check(string.find(readCard(PREF), 'color_scheme = "dark"', 1, true) ~= nil, "beside the settings that were there")
    check(not string.find(screen(), "User level", 1, true), "and the menu is on screen")
    check(string.gsub(readCard(PREF), "%s+", "") ~= "" and not string.find(readCard(PREF), "developer_tools = true", 1, true), "nothing else is switched")
    local body = readCard(PREF)
    yes = told({ [PREF] = body })
    check(not yes, "the next start says nothing")
  end
  for _, level in ipairs({ "beginner", "intermediate", "advanced" }) do
    check(told({ [PREF] = stored(nil) }), "said, and left standing as the tool closes (control)")
    check(not told({ [PREF] = stored(level) }), "nothing is said with a stored " .. level)
  end
  check(not told({}), "nor on a card with no settings, where nothing was missing")
  -- The dashboard writes the first file of a new radio by itself (its first-start tile).
  world({})
  Home.init({ hosted = true })
  local first = _G.rfsuite.require("lib/preferences.lua")
  first.save(first.load())
  check(not told({ [PREF] = readCard(PREF) }), "nor on a new radio, once something wrote its first file")
  check(told({ [PREF] = stored(nil) }, { hosted = false }), "the tool of the radio's own menu says it too")
  -- Behind the two notices that may stand before it, each closed on its own.
  local state
  yes, button, state = told({ [PREF] = stored(nil) }, { restart = true, moved = true })
  check(not yes and state.levelNoticeVisible == true and string.find((screen()), "Restart the radio once", 1, true) ~= nil, "the restart request comes first")
  button.press()
  local text
  text, button = screen()
  check(string.find(text, "card full", 1, true) ~= nil and state.levelNoticeVisible == true, "then the settings that were not moved", text)
  button.press()
  text, button = screen()
  check(string.find(text, "User level", 1, true) ~= nil, "then the level", text)
  -- The back key reads it away as Close does.
  state.lastBackTick, state.backGestureActive = 0, false
  screen()
  assert(find(Home.run, "onBack"), "onBack missing")("lvgl", nil)
  check(state.levelNoticeVisible == false and state.isClosing ~= true, "Back closes the notice and not the tool")
  check(string.find(readCard(PREF), 'user_level = "beginner"', 1, true) ~= nil, "and it is stored as with Close")
  -- Stopped in its save (the instruction limit), the notice does not stay on screen: the next build is asked for.
  yes, button, state = told({ [PREF] = stored(nil) })
  state.pendingBuildUI = false
  local open = io.open
  io.open = function(path, mode) if string.find(mode or "r", "w", 1, true) then error("CPU limit") end return open(path, mode) end
  local keptPcall = pcall
  _G.pcall = function(fn, ...) local r = table.pack(keptPcall(fn, ...)); if not r[1] and string.find(tostring(r[2]), "CPU limit", 1, true) then error(r[2], 0) end return table.unpack(r, 1, r.n) end
  local through = keptPcall(button.press)
  _G.pcall, io.open = keptPcall, open
  check(through == false, "the save was stopped (control)")
  check(state.pendingBuildUI == true and string.find((screen()), "User level", 1, true) == nil, "a stopped save leaves no notice behind")
  -- Under another notice Back is that notice's, or the tool's, and the level is not taken for read.
  local onBack = assert(find(Home.run, "onBack"))
  for _, over in ipairs({ "restartNoticeVisible", "moveFailedNoticeVisible", "initialLoad", "armedNoticeVisible", "connStatusNoticeVisible", "saveOutcome", "a running save" }) do
    yes, button, state = told({ [PREF] = stored(nil) })
    state.lastBackTick, state.backGestureActive = 0, false
    local pipeline = assert(find(Home.run, "SavePipeline"), "save pipeline missing")
    local progress = pipeline.getProgress
    if over == "a running save" then
      pipeline.getProgress = function() return { progress = 0.5, title = "Saving...", message = "M" } end
    else
      state[over] = over == "saveOutcome" and { ok = false, title = "T", message = "M" } or true
    end
    check(string.find((screen()), "User level", 1, true) == nil, over .. " is drawn before the level's notice (control)")
    onBack("lvgl", nil)
    pipeline.getProgress = progress
    check(state.levelNoticeVisible == true and readCard(PREF) == stored(nil), "Back under " .. over .. " leaves the level's notice standing")
    state.saveOutcome = nil
  end
  -- A write the card refuses: the notice goes, and the next start says it again.
  yes, button, state = told({ [PREF] = stored(nil) })
  io.open = function(path, mode)
    if string.find(mode or "r", "w", 1, true) then return nil, "refused" end
    return cardOpen(path, mode)
  end
  button.press()
  io.open = cardOpen
  check(readCard(PREF) == stored(nil) and state.preferences.general.user_level == nil, "a refused write leaves the settings as they were")
  check(told({ [PREF] = readCard(PREF) }), "and the next start says it again")
  for _, locale in ipairs({ "en", "de" }) do
    local texts = assert(loadfile("src/rfsuite/i18n/" .. locale .. ".lua"))().app
    local page = texts.pages.settings_general
    local place = texts.modules.settings.name .. " > " .. texts.modules.general.name .. " > " .. page.user_level
    check(string.find(texts.user_level_notice.message, place, 1, true) ~= nil, locale .. ": the notice names the place by the names on the screen", place)
    check(string.find(texts.user_level_notice.message, page.user_level_beginner, 1, true) ~= nil, locale .. ": and the level by its name")
    -- On the large screen three rows fill the box down to the button, so it has two at most.
    local widths, overlay, sizeText = assert(loadfile("bin/dashboard/edgetx_font_widths.lua"))(), _G.rfsuite.require("ui/loading_overlay.lua"), lcd.sizeText
    for _, size in ipairs({ { 800, 480, widths.lrg }, { 480, 320, widths.std }, { 480, 272, widths.std } }) do
      local function measure(text, font)
        local face, n = font == MIDSIZE and size[3].L or size[3].XS, 0
        for _, code in utf8.codes(tostring(text)) do n = n + assert(face[code], code) end
        return n, face.line
      end
      lcd.sizeText = measure
      local nodes, message, close = {}, nil, nil
      overlay.appendNotice(nodes, { x = 0, y = 0, w = size[1], h = size[2], title = texts.user_level_notice.title,
        message = texts.user_level_notice.message, buttonText = texts.actions.close })
      for _, node in ipairs(nodes) do
        if node.text == texts.user_level_notice.message then message = node elseif node.type == "button" then close = node end
      end
      -- The radio puts a blank that does not fit behind a full row at the head of the next one, which then stands
      -- further right: a row the box wraps by itself needs room for its blank.
      local rows, used, blank, pushed = 0, 0, measure(" ", SMLSIZE), false
      for line in string.gmatch((message and message.text or "") .. "\n", "([^\n]*)\n") do
        rows, used = rows + 1, 0
        for word in string.gmatch(line, "%S+") do
          local wide = measure(word, SMLSIZE)
          if used > 0 and used + blank + wide > message.w then
            pushed = pushed or used + blank > message.w
            rows, used = rows + 1, wide
          else
            used = used + (used > 0 and blank or 0) + wide
          end
        end
      end
      check(rows > 0 and not pushed, locale .. ": no row of the notice begins with a blank at " .. size[1] .. "x" .. size[2])
      local free = message and close and close.y - message.y - rows * select(2, measure(" ", SMLSIZE)) or -1
      check(free >= 8, locale .. ": the notice ends clear of its button at " .. size[1] .. "x" .. size[2], free .. " px, " .. rows .. " rows")
    end
    lcd.sizeText = sizeText
  end
  check(not told({ [PREF] = "return { general = " }), "nor over a broken file")
  check(not told({ [PREF] = stored(nil) }, { landing = "tools_flight_log_page", visit = true }), "nor in front of a page the dashboard opened")
  check(told({ [PREF] = stored(nil) }, { landing = "no_such_page" }), "but where that page is not offered and the menu opens instead")
  -- Armed, the card is left alone, and the next start says it again.
  yes, button, state = told({ [PREF] = stored(nil) })
  if button then
    local before = readCard(PREF)
    state.menu.setCondition("modelArmed", true)
    button.press()
    check(readCard(PREF) == before and not state.levelNoticeVisible, "armed, the notice goes and nothing is written")
    check(told({ [PREF] = readCard(PREF) }), "and the next start says it again then too")
    -- Armed since the last pass: the menu does not know yet, the arming flags do.
    yes, button, state = told({ [PREF] = stored(nil) })
    local closeNotice, at = assert(assert(find(Home.run, "M")).closeLevelNotice, "closeLevelNotice missing"), nil
    for i = 1, 60 do if debug.getupvalue(closeNotice, i) == "isModelArmed" then at = i end end
    check(at ~= nil, "the notice asks the arming itself (control)")
    if at then
      local _, kept = debug.getupvalue(closeNotice, at)
      debug.upvaluejoin(closeNotice, at, function() return kept end, 1)
      debug.setupvalue(closeNotice, at, function() return true end)
      button.press()
      check(readCard(PREF) == stored(nil) and not state.levelNoticeVisible, "armed a moment ago, nothing is written either")
      debug.setupvalue(closeNotice, at, kept)
    end
  end
end

-- ── The rolling quick menu ────────────────────────────────────────────────────
do
  world()
  Home.init({ hosted = true })
  _G.rfsuite.session = _G.rfsuite.session or {}
  _G.rfsuite.session.fblConnected = true
  _G.rfsuite.session.apiVersion = "12.10"
  local Tree = _G.rfsuite.require("widgets/dashboard/menu_tree.lua")
  local names = { "beginner", "intermediate", "advanced" }
  for level = 1, 3 do
    local widget = { preferences = { general = { user_level = names[level], developer_tools = true,
      preview_setup_wizard = true, preview_inflight_tuning = true } } }
    local tree = Tree.of(widget, {})
    local menu = registry(level)
    local compared = 0
    local function compare(path, rows, ids)
      local have = {}
      for i = 1, #rows do have[i] = rows[i].id end
      check(table.concat(have, ",") == table.concat(ids, ","), "the rolling menu shows what the tool shows, level " .. level .. ", " .. path,
        table.concat(have, ",") .. " / " .. table.concat(ids, ","))
      compared = compared + 1
    end
    local function go(path, rows)
      for _, row in ipairs(rows) do
        local children = Tree.children(widget, tree, row)
        if children and menu.openEntry(row.id) then
          compare(path .. row.id, children, (shown(menu)))
          go(path .. row.id .. "/", children)
          menu.goBack()
        end
      end
    end
    local top = Tree.top(widget, tree)
    compare("(start)", top, (shown(menu)))
    for _, section in ipairs(manifest.sections) do
      for _, row in ipairs(top) do
        if menu.openRootEntry(section.id, row.id) then
          local children = Tree.children(widget, tree, row)
          if children then
            compare(row.id, children, (shown(menu)))
            go(row.id .. "/", children)
          end
          menu.goBack()
        end
      end
    end
    check(compared >= 8, "the menus were compared (control)", compared)
  end
  local widget = { preferences = _G.rfsuite.require("lib/preferences.lua").unreadDefaults("not read") }
  local rows = Tree.children(widget, Tree.of(widget, {}), { kind = "level", menuId = "flight_tuning_menu" })
  check(rows ~= nil and #rows == 5, "settings that were not read hide nothing there either", rows and #rows)
end

io.open = cardOpen
Stubs.releaseCard()
print(checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
