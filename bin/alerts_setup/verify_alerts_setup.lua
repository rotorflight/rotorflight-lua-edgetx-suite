-- The alerts setup assistant under the main menu's Wizards tile: the tile is always there, the
-- helicopter setup inside keeps its preview switch and its flight controller, and the alerts setup
-- runs without one. Each topic first asks which alarms to hear, then shows the levels of the alarms
-- that are on, then how they repeat, and its last card goes on to the next topic, saving what changed.
-- Every row is the Settings > Audio > Events page's own and goes through that page's save, which the
-- assistant hands only the rows that were changed or shown. Builds the real pages through ui/home.lua on the accounting stubs and calls each
-- control's `set` and each button's `press` the way EdgeTX does.
--   lua5.3 bin/alerts_setup/verify_alerts_setup.lua
local checks, failures = 0, 0
local pilotReads = dofile("bin/settings_core/pilot_reads.lua")
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  else
    print("  ok    " .. label)
  end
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

-- The menu, read from the manifest itself (it reads only the suite's paths at load).
local savedSuite = _G.rfsuite
_G.rfsuite = { paths = dofile("src/rfsuite/lib/paths.lua") }
local manifest = assert(loadfile("src/rfsuite/app/manifest.lua"))()
_G.rfsuite = savedSuite
local tile
for _, section in ipairs(manifest.sections) do
  for _, entry in ipairs(section.pages) do
    if entry.id == "wizards" then tile = entry end
  end
end
equal(type(tile), "table", "the Wizards tile exists")
equal(tile and tile.visibleWhen, nil, "the Wizards tile is always visible")
equal(tile and tile.enabledWhen, nil, "the Wizards tile needs no flight controller")
local entries = {}
for _, entry in ipairs(manifest.menus.wizards_menu.pages) do entries[entry.id] = entry end
equal(entries.helicopter_setup and entries.helicopter_setup.visibleWhen, "previewSetupWizard",
  "Helicopter setup stays behind its preview switch")
equal(entries.helicopter_setup and entries.helicopter_setup.enabledWhen, "fblConnected",
  "Helicopter setup still needs the flight controller")
equal(type(entries.alerts_setup), "table", "the Wizards menu lists the alerts setup")
equal(entries.alerts_setup and entries.alerts_setup.enabledWhen, nil, "the alerts setup needs no flight controller")
equal(entries.alerts_setup and entries.alerts_setup.lockedWhileArmed, true, "the alerts setup is locked while armed")

if failures > 0 then
  print(string.format("%d checks, %d failures", checks, failures))
  os.exit(1)
end
local tiles = manifest.menus.alerts_setup_menu.pages
equal(tiles[1].menuId, "alerts_setup_page", "the suite's menu opens with the complete setup")
equal(tiles[2].menuId == "alerts_setup_step_01_page" and tiles[3].menuId == "alerts_setup_step_02_page" and #tiles == 6, true,
  "the suite's menu lists each topic as a tile of its own")

-- Every tile opens the topic it names, in the menu and in the page.
for i, name in ipairs({ "battery", "link", "esc", "states", "connect" }) do
  local tile = tiles[i + 1]
  equal(tile.menuId, string.format("alerts_setup_step_%02d_page", i), "tile " .. i .. " opens topic " .. i)
  equal(string.find(tile.title, "app.modules.alerts_setup." .. name, 1, true) ~= nil, true, "tile " .. i .. " is named " .. name)
end

local WIDTHS = dofile("bin/dashboard/edgetx_font_widths.lua")
-- The assistant's buttons and the name of its switches cards, as each language has them.
local TEXT = {}
for _, lang in ipairs({ "en", "de" }) do
  local pages = assert(loadfile("src/rfsuite/i18n/" .. lang .. ".lua"))().app.pages
  local w = pages.wizards
  TEXT[lang] = { next = w.continue, topic = w.next_topic, finish = w.finish, back = w.back, exit = w.exit,
    choose = pages.alerts_setup.card_switches }
  TEXT[lang].complete = string.match(assert(loadfile("src/rfsuite/i18n/" .. lang .. ".lua"))().app.modules.alerts_setup.complete, "^%S+")
end
local ALL = { "voltage_alert", "main_power_lost", "fuel_alerts", "battery_profile", "initial_fuel", "pack_not_full",
  "lq_alert", "telemetry_lost", "dropouts_alert", "tpwr_alert", "rssi_alert", "trss_alert", "rsnr_alert", "tsnr_alert",
  "tpwr_limit", "esc_temperature", "mcu_temperature", "esc_load", "arming_flags", "governor_state", "rescue_active",
  "rescue_off", "model_announcement", "pid_profile", "rate_profile", "adjustment_events",
  "governor_state_off", "governor_state_idle", "governor_state_spoolup", "governor_state_recovery",
  "governor_state_active", "governor_state_thr_off", "governor_state_lost_hs", "governor_state_autorot",
  "governor_state_bailout", "governor_state_bypass" }
local BATTERY, LINK = "alerts_setup_step_01_page", "alerts_setup_step_02_page"
local ESC, STATES, CONNECT = "alerts_setup_step_03_page", "alerts_setup_step_04_page", "alerts_setup_step_05_page"

-- The three screens the suite targets: 800x480 (TX16S MK3), 480x320 (TX15, GX15), 480x272 (TX16S MK2).
-- Each walk runs on a fresh host, with the radio's own glyph widths; an argument WxH runs that screen alone.
local function runAt(W, H, lang)
  local T = TEXT[lang]
  local tag = W .. "x" .. H .. " " .. lang .. " "
  local function check(actual, expected, label) equal(actual, expected, tag .. label) end
  local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
  local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
  Stubs.clearCard()
  Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
  _G.LCD_W, _G.LCD_H = W, H
  Stubs.installTool()
  if lang == "de" then
    local general = _G.getGeneralSettings
    _G.getGeneralSettings = function() local g = general(); g.language = "DE"; return g end
  end
  local fonts = WIDTHS[W >= 700 and "lrg" or "std"]
  local function textSize(text, font)
    local f = font == MIDSIZE and fonts.L or font == SMLSIZE and fonts.XS or fonts.STD
    local n = 0
    for _, c in utf8.codes(tostring(text or "")) do n = n + (f[c] or f[110]) end
    return n, f.line
  end
  lcd.sizeText = textSize

  local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
  Home.init({})
  for _ = 1, 40 do Stubs.tick(); Home.run(0) end
  local state = assert(find(Home.run, "state"), "home state missing")
  local M = assert(find(Home.run, "M"), "home module table missing")
  local getPage = assert(find(Home.run, "getActivePageModule"), "active page lookup missing")
  local hostBack = assert(find(Home.run, "onBack"), "the host's back missing")
  assert(find(Home.run, "ensurePageRegistry"), "page registry loader missing")()
  state.initialLoad = false
  state.hosted = false
  if _G.rfsuite.session then _G.rfsuite.session.fblConnected = false end
  local current
  local real = {}
  for name, fn in pairs(state.menu) do real[name] = fn end
  state.menu.getCurrentMenuId = function() return current end
  state.menu.isRoot = function() return false end
  -- The host's own menu, from its root into Wizards.
  local function toWizards()
    for _ = 1, 10 do if state.menu.isRoot() or not state.menu.goBack() then break end end
    for _, section in ipairs(manifest.sections or {}) do
      if state.menu.isRoot() then state.menu.openRootEntry(section.id, "wizards") end
    end
  end
  local prefs = state.preferences
  prefs.audio_events = prefs.audio_events or {}
  local events = prefs.audio_events
  local function set(on) for _, k in ipairs(ALL) do events[k] = on end end

  -- Every node of the screen the last build made, in the order the wheel reaches them.
  local function screen()
    local list = {}
    local function add(nodes)
      for _, n in ipairs(nodes) do
        if type(n) == "table" and n.type then list[#list + 1] = n end
        if type(n) == "table" and type(n.children) == "table" then add(n.children) end
      end
    end
    local trees = Stubs.lvgl.trees
    if trees[#trees] then add(trees[#trees]) end
    return list
  end
  local function value(v) if type(v) == "function" then return v() end return v end
  -- After each pass the radio asks every label on the screen for its text.
  local function passes(n)
    for _ = 1, n or 60 do
      Stubs.tick(); Home.run(0)
      for _, node in ipairs(screen()) do if node.type == "label" then value(node.text) end end
    end
  end
  local function all(kind)
    local found = {}
    for _, n in ipairs(screen()) do if n.type == kind then found[#found + 1] = n end end
    return found
  end
  local function button(text)
    for _, n in ipairs(all("button")) do if n.text == text then return n end end
  end
  -- A text's line breaks are the width's, not the text's.
  local function plain(v) return (string.gsub(tostring(v), "\n", " ")) end
  local function shows(text)
    for _, n in ipairs(all("label")) do if plain(value(n.text)) == text then return true end end
    return false
  end
  -- The header box is the one button at the top of the screen.
  local function header()
    for _, n in ipairs(all("button")) do if n.y == 2 then return n end end
  end
  -- The walks below press until a card is reached. A button that is missing, or more presses than any
  -- topic has cards, would keep one going for ever: the run ends there and says where it stood.
  local MAX_PRESSES = 100
  local pressed = 0
  local function stop(why)
    local where = "outside the assistant"
    local page = getPage()
    local w = type(page) == "table" and type(page.build) == "function" and find(page.build, "w")
    if type(w) == "table" and w.index then
      where = "topic " .. w.index .. ", card " .. tostring(w.card) .. " of " .. tostring(w.cardCount)
    end
    failures = failures + 1
    print("FAIL " .. tag .. why .. " (" .. where .. "); the run ends here")
    print(string.format("%d checks, %d failures", checks, failures))
    os.exit(1)
  end
  local function open(menuId, n)
    pressed = 0
    local before = getPage()
    if type(before) == "table" and type(before.onClose) == "function" then before.onClose() end
    current = menuId
    Stubs.lvgl.trees = {}
    M.buildUI()
    passes(n)
  end
  local function press(text)
    local b = type(text) == "table" and text or button(text)
    local name = "'" .. tostring(type(text) == "string" and text or "node") .. "'"
    check(type(b), "table", "a " .. name .. " button is drawn")
    if not b then stop("no " .. name .. " button to press") end
    pressed = pressed + 1
    if pressed > MAX_PRESSES then stop(name .. " pressed, and still not there after " .. MAX_PRESSES .. " presses") end
    b.press(); passes()
  end
  local function rtn() hostBack("event"); passes() end
  -- How often the host was asked to go back to the menu since the last call.
  local left = 0
  state.menu.goBack = function() left = left + 1; return true end
  local function watchLeaving() left = 0 end
  local function flow() return find(getPage().build, "w") end
  local function place() local w = flow(); return w.index, w.card, w.cardCount end

  -- The whole card: below the header, above the status line, nothing on top of something else in a
  -- column, every label inside its width.
  local bottom = H - (W >= 700 and 44 or 32) - (W >= 700 and 40 or 27)
  local function problems()
    local rows, list = {}, {}
    for _, n in ipairs(screen()) do
      -- Between the card and the footer stands the status line alone.
      if n.y and n.y >= bottom and n.y < H - (W >= 700 and 50 or 38) and not (n.type == "label" and n.y == bottom) then
        list[#list + 1] = n.type .. " stands below the card"
      end
      if n.type ~= "rectangle" and n.type ~= "line" and n.y > 10 and n.y < bottom then
        local h = n.h or select(2, textSize("A", n.font))
        if n.y + h > bottom + 1 then list[#list + 1] = n.type .. " ends at " .. (n.y + h) .. " below " .. bottom end
        if n.x + n.w > W then list[#list + 1] = n.type .. " runs over the right edge" end
        for _, o in ipairs(rows) do
          if n.x < o.x + o.w and o.x < n.x + n.w and n.y < o.y + o.h and o.y < n.y + h then
            list[#list + 1] = tostring(value(n.text) or n.type) .. " lies on " .. tostring(o.name)
          end
        end
        rows[#rows + 1] = { x = n.x, y = n.y, w = n.w, h = h, name = value(n.text) or n.type }
      end
      if n.type == "label" and not (n.h and n.w > W / 2) and textSize(value(n.text), n.font) > n.w then
        list[#list + 1] = "'" .. value(n.text) .. "' is wider than its " .. n.w .. " px"
      end
      if n.type == "label" and n.h and n.w > W / 2 then
        for line in string.gmatch(value(n.text) .. "\n", "(.-)\n") do
          if textSize(line, n.font) > n.w - 4 then list[#list + 1] = "a line is wider than its card: " .. line end
          if string.find(line, "^[%s%%]") then list[#list + 1] = "a line starts with a space or a lone %: " .. line end
        end
      end
      if n.type == "button" and textSize(n.text, n.font) > n.w - 8 then
        list[#list + 1] = "button '" .. n.text .. "' is wider than its " .. n.w .. " px"
      end
      if n.type == "button" and n.text == "?" then list[#list + 1] = "a ? button" end
    end
    return table.concat(list, "; ")
  end

  -- What a card explains: the labels in its body that are not a row's own. Every card opens with one,
  -- every switch has one under it, and no two switches of a topic carry the same label.
  local seenNames
  local function unexplained()
    local list, body = {}, {}
    for _, n in ipairs(all("label")) do if n.y > 10 and n.y < bottom and n.text ~= "" and n.y > (W >= 700 and 50 or 35) then body[#body + 1] = n end end
    if not body[1] or body[1].w < W / 2 then list[#list + 1] = "the card opens without a line saying what it is for" end
    for i, n in ipairs(body) do
      local switch
      for _, c in ipairs(all("toggle")) do if n.w < W / 2 and math.abs(c.y - n.y) < 20 then switch = c end end
      if switch and shows(T.choose) then
        if seenNames[n.text] then list[#list + 1] = "two switches are called " .. n.text end
        seenNames[n.text] = true
        if not body[i + 1] or body[i + 1].w < W / 2 then list[#list + 1] = n.text .. " has no line saying what it does" end
      end
    end
    return table.concat(list, "; ")
  end

  local pairsSeen = 0

  -- Every alarm on, every card from the first to the last.
  local function walk(menuId, name, lastText)
    local tooTall = 0
    local Log = _G.rfsuite.Log
    local emit = Log.emit
    Log.emit = function(t, msg, ...)
      if type(msg) == "string" and string.find(msg, "does not fit a card", 1, true) then tooTall = tooTall + 1 end
      return emit(t, msg, ...)
    end
    open(menuId)
    seenNames = {}
    local cards, bad = 1, ""
    local cardOf, apart = {}, ""
    while true do
      -- A switch and the field it frees stand on one card. The alarm's own switch, on a switches card,
      -- is not meant: its levels have cards of their own.
      local shown = flow()
      local card = shown.cards[shown.card]
      for _, it in ipairs(string.find(card.id, "^levels:") and card.items or {}) do
        if it.key then
          cardOf[it.key] = cards
          local on = find(shown.step.save, "pages")[it.section].freedBy(it.key)
          if on and cardOf[on] then
            pairsSeen = pairsSeen + 1
            if cardOf[on] ~= cards then apart = apart .. " " .. on .. "/" .. it.key end
          end
        end
      end
      local p = problems()
      local u = unexplained()
      if u ~= "" then p = p .. (p ~= "" and "; " or "") .. u end
      if p ~= "" then bad = bad .. " [card " .. cards .. ": " .. p .. "]" end
      local buttons = all("button")
      if buttons[1].text ~= T.back or buttons[2].text ~= T.exit then bad = bad .. " [footer]" end
      if not button(T.next) or cards > 60 then break end
      button(T.next).press(); passes(8)
      cards = cards + 1
    end
    Log.emit = emit
    check(apart, "", name .. ": a switch and the field it frees stand on one card")
    check(bad, "", name .. ": every card holds its rows, its texts and its buttons, and no ?")
    check(tooTall, 0, name .. ": no row had to go on a card its explanation already fills")
    local buttons = all("button")
    check(buttons[#buttons].text, lastText, name .. ": the last card's forward button, last in the wheel's order")
    check(shows("(" .. cards .. "/" .. cards .. ")"), true, name .. ": the header names the last card's place")
    print("        " .. tag .. name .. ": " .. cards .. " cards with every alarm on")
  end
  set(true)
  walk(BATTERY, "Battery", T.topic)
  walk(LINK, "Link", T.topic)
  walk(ESC, "ESC", T.topic)
  walk(STATES, "Flight States", T.topic)
  walk(CONNECT, "Connect", T.finish)
  press(header())
  check(problems(), "", "the overview fits")
  -- The assistant has no `?`, its tile menu included; the menu above it keeps its own.
  -- `inHeader`: a page's own rows may carry one too, and only the header's is asked for.
  local function helpButtons(menuId, inHeader)
    current = menuId
    Stubs.lvgl.trees = {}; M.buildUI()
    local n = 0
    -- The header's buttons stand beside the page, everything else is inside it.
    for _, b in ipairs(inHeader and Stubs.lvgl.trees[#Stubs.lvgl.trees] or all("button")) do
      if b.type == "button" and b.text == "?" and b.y < 20 then n = n + 1 end
    end
    return n
  end
  check(helpButtons("alerts_setup_menu"), 0, "the assistant's tile menu draws no ?")
  check(helpButtons("wizards_menu"), 1, "the Wizards menu keeps its ?")
  check(helpButtons("settings_general_page", true), 1, "a page with header actions of its own keeps its ?")
  check(pairsSeen, 2, "Finer below with Finer step, Own Maximum with Maximum (mW) were looked at (instrument)")

  -- A menu path in one of the assistant's texts names the tiles as the menus do in that language.
  local strings = assert(loadfile("src/rfsuite/i18n/" .. lang .. ".lua"))()
  local function title(text)
    return (string.gsub(text or "", "@i18n%(([%w_.]+)%)@", function(key)
      local at = strings
      for part in string.gmatch(key, "[^.]+") do at = type(at) == "table" and at[part] or nil end
      return type(at) == "string" and at or key
    end))
  end
  local paths = {}
  local function collect(pages, prefix, depth)
    for _, entry in ipairs(pages or {}) do
      local path = prefix .. title(entry.title)
      paths[path] = true
      local menu = depth < 6 and manifest.menus[entry.menuId]
      if menu then collect(menu.pages, path .. " > ", depth + 1) end
    end
  end
  for _, section in ipairs(manifest.sections) do collect(section.pages, "", 1) end
  local named, wrong = 0, ""
  for key, text in pairs(strings.app.pages.alerts_setup) do
    local _, steps = string.gsub(text, " > ", "")
    if steps > 0 then
      named = named + 1
      local ok = false
      for path in pairs(paths) do
        local _, n = string.gsub(path, " > ", "")
        local from, to = string.find(text, path, 1, true)
        -- The whole path and nothing cut off: no letter follows its last tile.
        if n == steps and from and not string.find(string.sub(text, to + 1, to + 1), "[%w\128-\255]") then ok = true end
      end
      if not ok then wrong = wrong .. " " .. key end
    end
  end
  check(named >= 1, true, "texts naming a menu path were found (instrument)")
  check(wrong, "", "every menu path in a text is one the menus have")

  -- A tile's name stands on two lines, and no word of it is wider than the tile: the radio would
  -- break the word and run over the tile's edge. The tiles are the host's own, so its menu draws them.
  local stood = {}
  for name in pairs(real) do stood[name] = state.menu[name]; state.menu[name] = real[name] end
  toWizards(); state.menu.openEntry("alerts_setup")
  Stubs.lvgl.trees = {}; M.buildUI(); passes()
  check(state.menu.getCurrentMenuId(), "alerts_setup_menu", "the tile menu is open (instrument)")
  local names, wide = 0, ""
  for _, n in ipairs(all("label")) do
    local text = tostring(value(n.text))
    if string.find(text, T.complete, 1, true) or string.find(text, "^%d%.") then
      names = names + 1
      for line in string.gmatch(text .. "\n", "(.-)\n") do
        if textSize(line, n.font) > n.w then wide = wide .. " [" .. line .. "]" end
      end
    end
  end
  check(names, #tiles, "every tile shows its name (instrument)")
  check(wide, "", "every tile holds its name")
  for _ = 1, 10 do if state.menu.isRoot() or not state.menu.goBack() then break end end
  for name, fn in pairs(stood) do state.menu[name] = fn end
  -- The host has released the page that was open before.
  current = nil
  set(false)
  if lang ~= "en" then return end

  set(true); open(LINK)
  press("Continue"); press("Continue"); press("Continue"); rtn()
  check(select(2, place()), 3, "RTN goes from the fourth card to the third")
  press("Back")
  check(select(2, place()), 2, "and Back from there to the second")
  set(false)

  -- A number keeps what it counts, wherever the line ends.
  local wrap = assert(find(getPage().build, "wrapped"), "the line breaking is missing")
  local torn, broke = "", 0
  for width = 60, 400, 3 do
    local _, _, text = wrap("the level stays at 0 % and is spoken every 10 s until it is cleared", width, { size = textSize, spaceW = 5, lineH = 17 })
    if string.find(text, "\n", 1, true) then broke = broke + 1 end
    if string.find(text, "%d\n") then torn = torn .. " " .. width end
  end
  check(torn == "" and broke > 20, true, "no line ends between a number and its unit" .. torn)

  -- ── The header and the overview ──
  open("alerts_setup_page")
  check(shows("Battery") and shows("Choose") and shows("(1/" .. select(3, place()) .. ")"), true,
    "the header names the topic, the card and its place")
  check(shows("Topic 1/5"), true, "the header counts the topics")
  check(#all("toggle") >= 1 and shows("Switch on what you want to hear. Some alarms get a card with their levels."),
    true, "a switches card opens with what it is for")
  press(header())
  check(button("1. Battery") ~= nil and button("2. Link") ~= nil, true, "the header opens the overview of the topics")
  check(button("1. Battery").color ~= button("2. Link").color, true, "the overview marks the current topic")
  press("Back")
  check(#all("toggle") >= 1, true, "Back closes the overview")
  press(header()); rtn()
  check(#all("toggle") >= 1 and left == 0, true, "RTN closes the overview as well")
  press(header()); press("2. Link")
  check(place(), 2, "the overview opens another topic")
  check(shows("Link") and shows("Speaks the link quality in percent when it falls to your levels."), true,
    "an alarm that is off from the factory says why to switch it on")

  -- ── Moving about ──
  local function edit() all("toggle")[1].set(1) end
  -- From Link's first card in the complete run, Back goes to Battery's last card.
  rtn()
  local index, card, count = place()
  check(index == 1 and card == count, true, "RTN goes from a topic's first card to the last card of the one before")
  for _ = 1, MAX_PRESSES do
    local at = select(2, place())
    if at <= 1 then break end
    rtn()
    if select(2, place()) ~= at - 1 then check(select(2, place()), at - 1, "RTN goes one card back"); break end
  end
  check(select(2, place()), 1, "RTN goes one card back at a time")
  watchLeaving(); rtn()
  check(left, 1, "RTN leaves from the first card of the first topic")
  open(BATTERY); watchLeaving(); press("Exit")
  check(left, 1, "Exit leaves at once while nothing is unsaved")
  open(LINK); watchLeaving(); press("Back")
  check(left, 1, "Back leaves a topic opened from its tile at its first card")

  open(LINK); watchLeaving(); edit(); passes()
  check(shows("Unsaved changes"), true, "the status line says so when something is unsaved")
  press("Exit")
  check(state.leavePromptVisible == true and left == 0, true, "Exit asks first while something is unsaved")
  state.leavePromptAnswers.discard(); state.leavePromptVisible = false
  check(left == 1 and events.lq_alert == false, true, "Discard leaves and keeps nothing")
  state.leavePromptAnswers = nil
  open("alerts_setup_page"); edit(); press(header()); press("2. Link")
  check(state.leavePromptVisible == true and place() == 1, true, "the overview asks before it leaves a changed topic")
  state.leavePromptVisible = false; state.leavePromptAnswers = nil
  open(LINK); edit(); rtn()
  check(state.leavePromptVisible, true, "RTN asks too")
  state.leavePromptVisible = false; state.leavePromptAnswers = nil

  -- ── The forward button, and what it saves ──
  open(LINK)
  while select(2, place()) < select(3, place()) do press("Continue") end
  local last = all("toggle")
  check(type(button("Next topic")), "table", "with every alarm off the last switches card ends the topic")
  state.pendingBuildUI = false
  last[#last].set(1)
  check(state.pendingBuildUI == true, true, "the first alarm switched on there gives the topic more cards: the card is built again")
  passes()
  check(type(button("Continue")), "table", "and its button goes on to them")
  if #all("toggle") >= 2 then
    state.pendingBuildUI = false
    all("toggle")[1].set(1)
    check(state.pendingBuildUI == true, false, "a second alarm does not build the card again, so the wheel stays on its row")
    all("toggle")[1].set(0)
  end
  check(events.tsnr_alert, false, "nothing is written before the topic's end")
  press("Continue")
  local controls = 0
  while not shows("Repeat") do
    controls = controls + #all("numberEdit") + #all("choice") + #all("toggle")
    check(shows("Downlink SNR"), true, "a card of levels is named after its alarm")
    press("Continue")
  end
  check(controls, 3, "Downlink SNR's three levels are all shown")
  check(#all("choice") == 1 and #all("toggle") == 1, true, "the last card holds Repeat and Haptic")
  press("Next topic")
  check(events.tsnr_alert == true and place() == 3, true, "the topic's end writes the change")
  events.tsnr_alert = false
  open(CONNECT); all("toggle")[1].set(1)
  while not button("Finish") do press("Continue") end
  watchLeaving(); press("Finish")
  check(events.model_announcement == true and left == 1, true, "Finish writes the change and leaves, with no card after it")
  events.model_announcement = false

  open(BATTERY)
  events.voltage_alert = false
  while not button("Next topic") do press("Continue") end
  local saves = 0
  local w = flow()
  local realRequest = w.requestSave
  w.requestSave = function(...) saves = saves + 1; return realRequest(...) end
  press("Next topic")
  check(saves == 0 and place() == 2, true, "Next topic writes nothing when nothing changed, and opens the next topic")
  check(flow().complete, false, "a topic opened from its tile goes on as a single topic")
  open("alerts_setup_page"); edit()
  while not button("Next topic") do press("Continue") end
  press("Next topic")
  check(events.voltage_alert == true and place() == 2, true, "Next topic saves what changed and opens the next topic")
  events.voltage_alert = false

  -- ── The counter follows a switch without a build ──
  set(true); open(LINK)
  local before = select(3, place())
  all("toggle")[1].set(0); passes(3)
  check(shows("(1/" .. (select(3, place())) .. ")") and select(3, place()) < before, true,
    "switching an alarm off lowers the count in the header")
  set(false)

  -- Each switch that decides about cards does so in the press itself, whatever its Events page asks for:
  -- Pack Not Full has no row under it there, so that page has no reason to draw itself again.
  for menuId, bring in pairs({ [BATTERY] = 4, [LINK] = 8, [ESC] = 3, [STATES] = 1 }) do
    set(false); open(menuId)
    local unmoved, pressedAny = "", 0
    while true do
      local w = flow()
      local items, n = w.cards[w.card].items, 0
      for _, it in ipairs(items) do
        if it.key then
          n = n + 1
          local decides = false
          local spec = find(w.step.cards, "spec")
          for _, lv in ipairs(spec.levels) do if lv.section == it.section and lv.alarm == it.key then decides = true end end
          for _, b in ipairs(spec.behaviour) do
            for _, on in ipairs(b.when) do if on[1] == it.section and on[2] == it.key then decides = true end end
          end
          if decides then
            local was = w.cardCount
            pressedAny = pressedAny + 1
            all("toggle")[n].set(1)
            if w.cardCount <= was then unmoved = unmoved .. " " .. it.key end
            all("toggle")[n].set(0)
            if w.cardCount ~= was then unmoved = unmoved .. " " .. it.key .. " (off)" end
          end
        end
      end
      if not button("Continue") then break end
      press("Continue")
    end
    check(unmoved, "", "every switch that brings cards moves the count at once")
    check(pressedAny, bring, "such switches were pressed (instrument)")
  end
  set(false)

  -- ── The rows are the Events pages' own ──
  events.tpwr_alert = true
  for _, own in ipairs({ false, true }) do
    events.tpwr_limit = own
    open(LINK)
    local rows, choice = 0, nil
    while button("Continue") do
      press("Continue")
      if shows("TX Power") and not shows("Choose") then
        rows = rows + #all("numberEdit") + #all("choice") + #all("toggle")
        for _, n in ipairs(all("choice")) do if n.title == "Maximum (mW)" then choice = n end end
        check(shows("Warning (%) and Critical (%): shares of the maximum power the transmitter must reach and hold for Hold (s). Own Maximum: Maximum (mW) counts as 100 % instead of the module's own maximum."),
          true, "each card of TX Power opens with what its values mean")
      end
    end
    check(rows, 5, "TX Power's five rows are all shown")
    check(choice ~= nil and choice.active() == own, true, "Maximum (mW) is editable only while Own Maximum is on (" .. tostring(own) .. ")")
  end
  set(false)
  -- Own Maximum frees the row beside it at once, with no build.
  events.tpwr_alert = true
  open(LINK)
  local ownRow, maxRow
  while button("Continue") and not maxRow do
    press("Continue")
    for _, n in ipairs(all("choice")) do if n.title == "Maximum (mW)" then maxRow, ownRow = n, all("toggle")[1] end end
  end
  state.pendingBuildUI = false
  if ownRow then ownRow.set(1) end
  check(ownRow ~= nil and maxRow.active() == true and state.pendingBuildUI ~= true, true, "Own Maximum frees Maximum (mW) without a build")
  set(false)
  for _, case in ipairs({ { "settings_audio_events_fuel_page", "fuel_alerts", "Repeat" }, { "settings_audio_events_link_page", "tpwr_limit", "Maximum (mW)" } }) do
    for _, on in ipairs({ false, true }) do
      events[case[2]] = on
      open(case[1])
      local found
      for _, n in ipairs(all("choice")) do if n.title == case[3] and type(n.active) == "function" then found = n end end
      check(found ~= nil and found.active() == on, true, case[1] .. ": " .. case[3] .. " follows " .. case[2] .. " (" .. tostring(on) .. ")")
    end
    events[case[2]] = false
  end

  -- ── Battery: rows of three Events pages ──
  events.pack_not_full = true
  open(BATTERY)
  local switches, why = 0, false
  while shows("Choose") do
    switches = switches + #all("toggle")
    why = why or shows("With a backup or receiver pack: if the main pack goes while the flight controller still runs on its BEC, you hear it, with the BEC voltage.")
    press("Continue")
  end
  check(switches, 6, "Battery asks for its six alarms and announcements")
  check(why, true, "Main Power Lost says why to switch it on")
  check(#all("numberEdit") == 1 and shows("Pack Not Full"), true, "Pack Not Full's margin follows")
  press("Continue")
  check(#all("choice") == 1 and #all("toggle") == 0, true, "with only Pack Not Full on, Announce as is offered, not Repeat and Haptic")
  set(false)

  local page
  -- ── A save that fails ──
  local writes = 0
  -- The page answers with the reason and the settings file it is about; the host (runPageSave in ui/home.lua) makes
  -- one notice of it.
  local function hostSave(page, ctx)
    local answer, reason, store = page.onSave(ctx)
    if reason ~= nil then
      ctx.reportSave({ ok = answer, preferences = answer or store ~= nil, modelStore = store == "model", reason = store and reason })
    end
    return answer
  end
  local function save(ok, reports)
    return hostSave(getPage(), { preferences = prefs, i18n = state.i18n,
      savePreferences = function() writes = writes + 1; if ok then return true end return false, "io" end,
      reportSave = function(o) if reports then reports[#reports + 1] = o end end })
  end
  -- ── ESC & Temps, Flight States, Connect & Switching ──
  -- What a topic's cards draw, the switches cards and the others apart.
  local function tally(menuId)
    local t = { switches = 0, toggle = 0, numberEdit = 0, choice = 0, texts = {}, titles = {} }
    open(menuId)
    while true do
      local choose = shows("Choose")
      for _, n in ipairs(screen()) do
        if n.type == "toggle" and choose then t.switches = t.switches + 1
        elseif t[n.type] then t[n.type] = t[n.type] + 1
        elseif n.type == "label" then t.texts[plain(value(n.text))] = true end
      end
      local w = flow()
      t.titles[w.cards[w.card].title] = true
      if not button("Continue") then return t end
      press("Continue")
    end
  end
  events.esc_temperature = true
  local seen = tally(ESC)
  check(seen.switches, 3, "ESC asks for its three alarms")
  check(seen.numberEdit == 0 and seen.choice == 1 and seen.toggle == 1, true, "ESC Temperature alone brings Repeat and Haptic but no levels: they are the model's")
  check(seen.texts["Speaks the ESC temperature at its warning and critical levels. Set under Settings > Audio > Events > ESC (from user level Intermediate), radio-wide or for the connected model."],
    true, "its line says where the levels are set")
  events.esc_temperature, events.mcu_temperature = false, true
  seen = tally(ESC)
  check(seen.numberEdit == 2 and seen.titles["MCU Temperature"], true, "MCU Temperature brings a card with its two levels")
  set(false)
  events.governor_state = true
  seen = tally(STATES)
  check(seen.switches == 4 and seen.toggle == 10 and seen.choice == 0, true,
    "Flight States: four switches, the governor's ten states, no Repeat")
  open(STATES)
  while shows("Choose") do press("Continue") end
  state.pendingBuildUI = false
  all("toggle")[1].set(1)
  check(shows("Governor") and state.pendingBuildUI ~= true, true, "a governor state changes without a build")
  local governor = find(find(flow().step.save, "pages").governor.build, "ui").config
  check(governor.governor_state_off == true and getPage().hasUnsavedChanges(), true, "its switch changes the state it names")
  -- The radio's settings marked as not read (lib/preferences.lua): Save writes nothing and says why, and
  -- the edit waits for another Save.
  local writesBefore = writes
  prefs.loadError = "the file could not be read"
  local marked = {}
  check(save(true, marked), false, "with the radio's settings not read, Save is refused")
  check(writes == writesBefore and events.governor_state_off ~= true, true, "and nothing is written")
  check(marked[1] ~= nil and type(pilotReads(marked[1])) == "string"
    and string.find(pilotReads(marked[1]), "could not be read from the SD card", 1, true) ~= nil, true,
    "and the pilot is told the radio's settings were not read")
  prefs.loadError = nil
  save(true)
  check(events.governor_state_off, true, "and Save writes it")
  set(false)
  seen = tally(STATES)
  check(seen.switches == 4 and seen.toggle == 0, true, "with the governor off there is no card of its states")
  seen = tally(CONNECT)
  check(seen.switches == 4 and seen.toggle + seen.numberEdit + seen.choice == 0, true, "Connect & Switching holds four switches and nothing else")

  open(LINK); edit()
  local reports = {}
  check(save(false, reports), false, "a failed write is reported as failed")
  check(#reports, 1, "with one message")
  check(getPage().hasUnsavedChanges(), true, "the topic is still unsaved")
  check(events.lq_alert, false, "the preferences are put back at once, so no other save takes the edit")
  writes = 0
  check(save(true) == true and writes == 1 and events.lq_alert == true, true, "a second save writes the change")
  check(getPage().hasUnsavedChanges(), false, "and leaves nothing unsaved")
  events.lq_alert = false
  prefs.audio_events = nil
  open(LINK); edit(); save(false)
  check(prefs.audio_events, nil, "preferences without audio events are left without them by a failed write")
  getPage().onClose()
  prefs.audio_events = events

  -- A topic writes only the rows it draws: Raise Volume is not among them.
  events.lq_raise, events.lq_alert = true, false
  open(LINK)
  local pages = find(flow().step.save, "pages")
  local ui = pages and pages.link and find(pages.link.build, "ui")
  check(type(ui), "table", "the topic holds the Link page (instrument)")
  ui.config.lq_raise, ui.config.lq_alert, ui.dirty = false, true, true
  save(true)
  check(events.lq_alert == true and events.lq_raise == true, true, "a row the topic does not draw stays as it is stored")
  events.lq_alert = false

  -- The ESC temperature's own levels are not drawn either.
  events.esc_threshold, events.esc_critical = 77, 97
  open(ESC)
  pages = find(flow().step.save, "pages")
  ui = find(pages.esc.build, "ui")
  ui.config.esc_threshold, ui.config.esc_critical, ui.config.mcu_temperature, ui.dirty = 60, 61, true, true
  save(true)
  check(events.mcu_temperature == true and events.esc_threshold == 77 and events.esc_critical == 97, true,
    "the ESC topic leaves the ESC temperature's levels as they are stored")
  events.mcu_temperature = false
  -- Nor with a model connected that has levels of its own: neither store is touched.
  local session = _G.rfsuite.session
  local oldId, oldModel = session.mcu_id, session.modelPreferences
  -- A real store on the card, of a board that is connected and has said which one it is.
  local PROBE = "0123456789abcdef01234567"
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  assert(MP.saveByMcuId(PROBE, { audio_events = { esc_threshold = 66, esc_critical = 88 } }))
  local store = MP.loadByMcuId(PROBE, true)
  local msp = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
  local oldFile, oldConnected, oldValue, link = session.modelPreferencesFile, msp.lastConnected, msp.values.mcuId, msp.link
  local oldLink = { id = link.id, up = link.up, cleaned = link.cleaned }
  local function connectProbe()
    session.mcu_id, session.modelPreferences, session.modelPreferencesFile = PROBE, store, MP.buildPath(PROBE)
    msp.lastConnected, msp.values.mcuId, msp.link = true, PROBE, link
    link.id, link.up, link.cleaned = PROBE, true, true
  end
  connectProbe()
  open(ESC)
  ui = find(find(flow().step.save, "pages").esc.build, "ui")
  check(ui.config.esc_threshold, 66, "the page reads the model's level (instrument)")
  ui.config.esc_threshold, ui.config.esc_critical, ui.config.mcu_temperature, ui.dirty = 60, 61, true, true
  -- The host clears the session's model while no flight controller answers; it is connected again for the save.
  connectProbe()
  local realKeys = find(flow().step.save, "pages").esc.onSave
  save(true)
  local model = MP.loadByMcuId(PROBE, true).audio_events
  check(events.mcu_temperature == true and model.esc_threshold == 66 and model.esc_critical == 88, true, "the model's levels stay")
  check(events.esc_threshold == 77 and events.esc_critical == 97, true, "and the radio's")
  -- The page's own save does write the model's level, so the instrument sees it.
  connectProbe()
  realKeys({ preferences = prefs, i18n = state.i18n, savePreferences = function() return true end })
  check(MP.loadByMcuId(PROBE, true).audio_events.esc_threshold, 60, "while the Events page's own save writes it (instrument)")
  session.mcu_id, session.modelPreferences, session.modelPreferencesFile = oldId, oldModel, oldFile
  msp.lastConnected, msp.values.mcuId = oldConnected, oldValue
  link.id, link.up, link.cleaned = oldLink.id, oldLink.up, oldLink.cleaned
  events.mcu_temperature = false

  -- One page of a topic cannot write: its message is the only one, and what it handed over goes back.
  events.fuel_alerts = false
  open(BATTERY)
  pages = find(flow().step.save, "pages")
  local fuel = pages.fuel
  local fuelUi = find(fuel.build, "ui")
  fuelUi.config.fuel_alerts, fuelUi.dirty = true, true
  local realOnSave = fuel.onSave
  fuel.onSave = function(c) realOnSave(c); return false, "unread", "model" end
  reports = {}
  check(save(true, reports), false, "a page of the topic that cannot write fails the save")
  check(#reports == 1 and reports[1].reason == "unread" and reports[1].modelStore == true, true, "its own reason is the only one")
  check(events.fuel_alerts == false and getPage().hasUnsavedChanges(), true, "its values go back and the topic stays unsaved")
  fuel.onSave = function() error("page") end
  local called, answer = pcall(save, true, {})
  check(called and answer == false and getPage().hasUnsavedChanges(), true, "a page that raises while saving fails the save")
  fuel.onSave = realOnSave

  -- A change taken back is none: nothing is asked, nothing is written.
  set(false)
  open(LINK)
  all("toggle")[1].set(1); all("toggle")[1].set(0)
  check(getPage().hasUnsavedChanges(), false, "a change taken back leaves nothing unsaved")
  -- What a save leaves stored, over everything that decides it: what was stored before, the alarm
  -- before and after, whether Own Maximum frees the maximum, what was changed, and whether the pilot
  -- went over the cards or saved from the first one. The changed rows are written, and the rows he was
  -- shown and can operate; the rest stays as it was.
  local function walkCards()
    for _ = 1, MAX_PRESSES do
      local b = button("Continue")
      if not b then return end
      b.press(); passes(8)
    end
    stop("the last card was not reached")
  end
  local function configOf(section) return find(find(flow().step.save, "pages")[section].build, "ui") end
  local function edited(section, key, v)
    local ui = configOf(section)
    ui.config[key], ui.dirty = v, true
  end
  local rows = 0
  events.link_repeat, events.link_haptic = nil, nil
  for _, was in ipairs({ 250, 333, "missing" }) do
    for _, before in ipairs({ false, true }) do
      for _, after in ipairs({ false, true }) do
        for _, own in ipairs({ false, true }) do
          for _, edit in ipairs({ "nothing", "own level", "another row" }) do
            for _, walked in ipairs({ false, true }) do
              rows = rows + 1
              set(false)
              events.tpwr_alert, events.tpwr_max, events.tpwr_warn = before, was ~= "missing" and was or nil, 60
              events.tpwr_limit, events.rssi_alert = own, nil
              open(LINK)
              local shown = configOf("link").config.tpwr_max
              local rssiStood = walked
              for _, it in ipairs(flow().cards[1].items) do if it.key == "rssi_alert" then rssiStood = true end end
              if after ~= before then edited("link", "tpwr_alert", after) end
              if edit == "own level" then edited("link", "tpwr_warn", 55) end
              if edit == "another row" then edited("link", "telemetry_lost", true) end
              if walked then walkCards() end
              local any = after ~= before or edit ~= "nothing"
              writes = 0
              local row = "stored " .. was .. ", alarm " .. tostring(before) .. " to " .. tostring(after) .. ", Own Maximum "
                .. tostring(own) .. ", " .. edit .. " changed, " .. (walked and "every card seen: " or "first card only: ")
              check(getPage().hasUnsavedChanges(), any, row .. "unsaved")
              check(save(true) == true and writes == (any and 1 or 0), true, row .. "the file is written only for a change")
              local want = was ~= "missing" and was or nil
              if any and after and own and walked then want = shown end
              check(events.tpwr_max, want, row .. "the maximum stored")
              check(events.tpwr_warn, edit == "own level" and 55 or 60, row .. "the warning level stored")
              check(events.tpwr_alert == after and events.tpwr_limit == own and (events.telemetry_lost == true) == (edit == "another row"),
                true, row .. "the switches stored")
              -- TX Power brings Repeat and Haptic, Telemetry Lost Haptic alone.
              check(events.link_repeat, any and walked and after and 0 or nil, row .. "Repeat stored only where it was shown")
              check(events.link_haptic, any and walked and (after or edit == "another row") or nil, row .. "Haptic stored only where it was shown")
              check(events.lq_raise, true, row .. "a row the topic does not draw")
              check(events.rssi_alert == false, any and rssiStood, row .. "a switch that was not stored yet")
              check(getPage().hasUnsavedChanges(), false, row .. "nothing unsaved after it")
              events.link_repeat, events.link_haptic = nil, nil
            end
          end
        end
      end
    end
  end
  check(rows, 144, "every combination was tried")
  set(false); events.tpwr_max, events.tpwr_warn = nil, nil

  -- A value set by hand that the suite does not offer: kept while its card did not stand on the
  -- screen, and stored as the card showed it once it did.
  local function kept(menuId, section, alarm, key, byHand, shown, other)
    for _, walked in ipairs({ false, true }) do
      set(false)
      events[alarm], events[key], events[other] = true, byHand, false
      open(menuId)
      check(configOf(section).config[key], shown, key .. " " .. byHand .. " is shown as " .. shown .. " (instrument)")
      if walked then walkCards() end
      edited(section, other, true)
      check(save(true) == true and events[other] == true, true, key .. ": the changed row is written")
      check(events[key], walked and shown or byHand, key .. " set to " .. byHand .. " by hand, its card "
        .. (walked and "seen" or "never opened"))
      events[alarm], events[key], events[other] = nil, nil, nil
    end
    set(false)
  end
  kept(BATTERY, "fuel", "fuel_alerts", "fuel_callout_percent", 15, 10, "fuel_haptic_below_zero")
  events.tpwr_limit = true
  local setAll = set
  set = function(on) setAll(on); events.tpwr_limit = true end
  kept(LINK, "link", "tpwr_alert", "tpwr_max", 333, 100, "telemetry_lost")
  kept(ESC, "esc", "esc_load", "esc_load_hold", 45, 30, "esc_temperature")
  kept(ESC, "esc", "mcu_temperature", "mcu_threshold", 35, 40, "esc_temperature")
  set = setAll
  set(false)

  -- A row that was shown and is greyed, or whose alarm is off, when the save comes keeps what is
  -- stored; one that was shown greyed and is freed afterwards is stored as shown. What counts is what
  -- the alarm goes by after the save.
  for _, case in ipairs({
    { "greyed after it was shown", true, "tpwr_limit", false, 333 },
    { "its alarm switched off after it was shown", true, "tpwr_alert", false, 333 },
    { "freed after it was shown", false, "tpwr_limit", true, 100 },
  }) do
    set(false)
    events.tpwr_alert, events.tpwr_limit, events.tpwr_max = true, case[2], 333
    open(LINK); walkCards()
    edited("link", case[3], case[4])
    check(save(true) == true and events[case[3]] == case[4], true, "Maximum (mW), " .. case[1] .. ": the change is written")
    check(events.tpwr_max, case[5], "Maximum (mW), " .. case[1])
  end
  set(false); events.tpwr_max = nil

  -- A build that is stopped before the card stands has shown nothing.
  local function toLevels()
    events.tpwr_alert, events.tpwr_limit, events.tpwr_max = true, true, 333
    open(LINK)
    for _ = 1, MAX_PRESSES do
      local w = flow()
      local follows = w.cards[w.card + 1]
      local isNext = false
      for _, it in ipairs(follows and follows.items or {}) do if it.key == "tpwr_max" then isNext = true end end
      if isNext then return end
      press("Continue")
    end
  end
  for _, where in ipairs({ "page", "radio" }) do
    toLevels()
    local link = find(flow().step.save, "pages").link
    local pageBuild, radioBuild, asked = link.build, lvgl.build, false
    if where == "page" then
      link.build = function() asked = true; error("CPU limit", 0) end
    else
      -- The radio makes the nodes one after the other, and is stopped before the last.
      lvgl.build = function(children)
        asked = true
        for i = 1, #children - 1 do
          if children[i].type == "label" then value(children[i].text) end
        end
        error("CPU limit", 0)
      end
    end
    button("Continue").press()
    pcall(M.buildUI)
    link.build, lvgl.build = pageBuild, radioBuild
    check(asked, true, "the build of the card was stopped in the " .. where .. " (instrument)")
    edited("link", "telemetry_lost", true)
    save(true)
    check(events.tpwr_max, 333, "a card whose build the " .. where .. " did not finish was not shown")
    Stubs.lvgl.trees = {}; M.buildUI(); passes()
    edited("link", "telemetry_lost", false)
    save(true)
    check(events.tpwr_max, 100, "and is once it stands (instrument)")
  end
  set(false); events.tpwr_max, events.tpwr_warn, events.link_repeat, events.link_haptic = nil, nil, nil, nil

  -- ── A save the radio stops halfway ──
  -- The radio raises its stop once and lets the rest of the call run. `file` is what the card holds: the writer replaces it
  -- halfway through its own work, so a stop inside the writer finds the old file or the new one.
  local file
  -- How many instructions the save took to the file's replacement, where they are counted.
  local counted, replacedAt = nil, nil
  -- Whether the writer got as far as its answer.
  local answered = false
  local function copy(from) local to = {}; for k, v in pairs(from) do to[k] = v end; return to end
  local function same(a, b)
    for k, v in pairs(a) do if b[k] ~= v then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
  end
  local function write()
    answered = false
    local text, work = copy(prefs.audio_events), 0
    for i = 1, 5 do work = work + i end
    file, replacedAt = text, counted
    for i = 1, 5 do work = work + i end
    answered = true
    return true
  end
  -- An error other than the stop itself is a fault in the code under test, not a way a sweep may end.
  local function onlyTheStop(ok, why)
    if not ok and why ~= "CPU limit" then stop("an error of its own: " .. tostring(why)) end
  end
  -- Saves, stopped after `at` instructions; without `at` to the end. Answers whether it was stopped
  -- and what the page answered.
  local function stoppedSave(at)
    local stopped, page, answer = false, getPage(), nil
    local saveCtx = { preferences = prefs, i18n = state.i18n, reportSave = function() end, savePreferences = write }
    local ok, why = pcall(function()
      if at then
        debug.sethook(function() debug.sethook(); stopped = true; error("CPU limit", 0) end, "", at)
      end
      answer = page.onSave(saveCtx)
      debug.sethook()
    end)
    debug.sethook()
    onlyTheStop(ok, why)
    return stopped, answer
  end
  -- The length of a whole save in instructions; `replacedAt` is where the file was replaced in it.
  local function countedSave()
    local page, length = getPage(), nil
    local saveCtx = { preferences = prefs, i18n = state.i18n, reportSave = function() end, savePreferences = write }
    counted = 0
    debug.sethook(function() counted = counted + 1 end, "", 1)
    page.onSave(saveCtx)
    debug.sethook()
    length, counted = counted, nil
    return length
  end
  local SAVES = {
    { LINK, { { "link", "lq_alert" }, { "link", "telemetry_lost" } } },
    { BATTERY, { { "voltage", "voltage_alert" }, { "fuel", "fuel_alerts" }, { "connect", "pack_not_full" } } },
    { CONNECT, { { "connect", "model_announcement" }, { "profiles", "pid_profile" }, { "adjustment", "adjustment_events" } } },
  }
  local function change(list)
    for _, r in ipairs(list) do edited(r[1], r[2], not configOf(r[1]).config[r[2]]) end
  end
  -- The file and the preferences are one, and both hold what the rows show.
  local function settledAs(list)
    for _, r in ipairs(list) do if file[r[2]] ~= configOf(r[1]).config[r[2]] then return false end end
    return same(events, file)
  end
  -- What has to hold as soon as the stopped call is over, before any other pass; nil where it does.
  local function afterStop(before, list, answer)
    local new = settledAs(list)
    if not same(events, before) and not new then return "the preferences hold what no file does" end
    local unsaved = getPage().hasUnsavedChanges()
    if not unsaved and not new then return "it looks saved and is not" end
    if not unsaved and answer == false then return "it is saved and reported as failed" end
    if unsaved and answer == true then return "it is unsaved and reported as saved" end
  end
  -- Saves what is unsaved, with no stop; the page has to say that it did.
  local function savedAnew()
    if not getPage().hasUnsavedChanges() then return true end
    local _, answer = stoppedSave()
    return answer == true
  end
  -- How the pilot goes on from there.
  local GOES_ON = {
    ["saves again"] = function(list)
      return savedAnew() and settledAs(list)
    end,
    ["takes the change back"] = function(list)
      change(list)
      return savedAnew() and settledAs(list)
    end,
    -- What was not saved is gone from the preferences. The file can hold it where the stop came
    -- between its replacement and the writer's answer; the Events pages have the same gap.
    ["discards"] = function(_, before)
      local unsaved = getPage().hasUnsavedChanges()
      getPage().onClose()
      return same(events, unsaved and before or file)
    end,
    ["loses the link and saves again"] = function(list)
      local step = flow().step
      _G.rfsuite.session.isConnected, _G.rfsuite.session.fblConnected = false, false
      passes(4)
      if state.rfConnected ~= false or flow().step ~= step then return false end
      return savedAnew() and settledAs(list)
    end,
  }
  -- The save does not depend on the screen, so one size is enough.
  if W >= 700 then
    for _, s in ipairs(SAVES) do
      local list, length, first, last = s[2], 0, math.huge, 0
      -- Switched on and off again: the two are not of the same length.
      set(false); open(s[1])
      for _ = 1, 2 do
        change(list)
        length = math.max(length, countedSave())
        first, last = math.min(first, replacedAt), math.max(last, replacedAt)
      end
      for _, how in ipairs({ "saves again", "takes the change back", "discards", "loses the link and saves again" }) do
        local wrong, stops, unsaved, late, at = "", 0, 0, 0, 1
        local reopens = how ~= "saves again" and how ~= "takes the change back"
        local linked = how == "loses the link and saves again"
        set(false); open(s[1]); file = copy(events)
        while wrong == "" do
          if reopens then
            set(false); file = copy(events)
            _G.rfsuite.session.isConnected = linked
            open(s[1], 10)
            if linked and state.rfConnected ~= true then wrong = "the link was never there"; break end
          end
          if getPage().hasUnsavedChanges() or not same(events, file) then wrong = at .. ": it did not start saved"; break end
          local before = copy(events)
          change(list)
          answered = false
          local stopped, answer = stoppedSave(at)
          if not stopped then break end
          stops = stops + 1
          local bad = afterStop(before, list, answer)
          if getPage().hasUnsavedChanges() then
            unsaved = unsaved + 1
            if answered then late = late + 1 end
          end
          if not bad and not GOES_ON[how](list, before) then bad = "the pilot " .. how .. ", and the file, the preferences and the rows differ" end
          if bad then wrong = at .. ": " .. bad end
          -- Every instruction around the write, where the file and the preferences part. Over the rest every
          -- third, or forty points where the topic is opened anew for each.
          local near = at > first - 40 and at < last + 80
          local stride = near and 1 or reopens and length // 40 or 3
          -- Not over the stretch around the write.
          if at < first - 39 then stride = math.min(stride, first - 39 - at) end
          at = at + stride
        end
        _G.rfsuite.session.isConnected = false
        check(wrong, "", "a save stopped halfway; the pilot " .. how)
        -- The answer and what the step makes of it are not one instruction. The stretch in between stays short.
        check(late <= 10, true, "the answer of the writer is taken at once (" .. late .. " stops in between)")
        check(unsaved > 50 and unsaved < stops and at >= first, true, "stops before and after the write were tried (instrument)")
        print("        " .. tag .. "the pilot " .. how .. ": " .. stops .. " stops in " .. length .. " instructions, the file replaced at "
          .. first .. " to " .. last)
      end
    end
  end
  set(false)

  -- ── A close or a first build the radio stops halfway ──
  -- The host catches either, and keeps the page's module. `stoppedAt` runs fn and stops it after `at`
  -- instructions; it answers whether it came to that.
  local function stoppedAt(at, fn)
    local stopped = false
    local ok, why = pcall(function()
      debug.sethook(function() debug.sethook(); stopped = true; error("CPU limit", 0) end, "", at)
      fn()
      debug.sethook()
    end)
    debug.sethook()
    onlyTheStop(ok, why)
    return stopped
  end
  -- The page is built again as it was left, with no close before it.
  local function comeBack() Stubs.lvgl.trees = {}; M.buildUI(); passes(10) end
  -- The pilot goes to the topic's menu and back. `at` stops the page's close after so many instructions,
  -- 0 before its first. Only that one reaches the host, which loads the page anew for the next visit
  -- (registry.open in app/pages/init.lua); the others are caught here, so the host keeps the page. Answers
  -- whether the close was stopped, and whether the page is still the same.
  local function awayAndBack(at)
    local page, stopped = getPage(), false
    local realClose = page.onClose
    page.onClose = function()
      if at == 0 then stopped = true; error("CPU limit", 0) end
      stopped = stoppedAt(at, realClose)
    end
    current = "alerts_setup_menu"; comeBack()
    page.onClose = realClose
    current = LINK; comeBack()
    return stopped, getPage() == page
  end
  if W >= 700 then
    local wrong, tried, at, kept2 = "", 0, 0, true
    while wrong == "" do
      set(false); events.tpwr_alert, events.tpwr_limit, events.tpwr_max, events.lq_alert = true, true, 333, false
      open(LINK, 10); walkCards()
      local stopped, same2 = awayAndBack(at)
      if not stopped then break end
      tried, kept2 = tried + 1, kept2 and same2 == (at > 0)
      -- This visit has seen the first card alone.
      local w = flow()
      if w.card ~= 1 or not w.step then wrong = at .. ": the old visit came back, on card " .. tostring(w.card); break end
      edited("link", "telemetry_lost", true)
      save(true)
      if events.tpwr_max ~= 333 or events.telemetry_lost ~= true then
        wrong = at .. ": telemetry_lost " .. tostring(events.telemetry_lost) .. ", the maximum " .. tostring(events.tpwr_max)
      end
      at = at + 1
    end
    check(wrong, "", "a close stopped at any instruction: the next visit is a new one")
    check(tried > 20 and kept2, true, "a close was stopped and the host kept the page, or loaded it anew where it saw the stop (instrument)")
    set(false); events.tpwr_max, events.link_haptic, events.link_repeat = nil, nil, nil

    -- A number the radio stops taking halfway: what its row then holds is either the old value or unsaved.
    wrong, tried, at = "", 0, 1
    local took = 0
    while wrong == "" do
      set(false); events.lq_alert, events.lq_warn, events.lq_critical = true, 70, 50
      open(LINK, 10)
      for _ = 1, MAX_PRESSES do
        if all("numberEdit")[1] or not button("Continue") then break end
        button("Continue").press(); passes(8)
      end
      local warning = all("numberEdit")[1]
      local stopped = stoppedAt(at, function() warning.set(80) end)
      local holds = configOf("link").config.lq_warn
      if holds ~= 70 then
        took = took + 1
        if not getPage().hasUnsavedChanges() then wrong = at .. ": the row holds " .. tostring(holds) .. " and nothing is unsaved" end
      end
      if not stopped then break end
      tried, at = tried + 1, at + 1
    end
    check(wrong, "", "a number stopped at any instruction is not lost unseen")
    check(tried > 5 and took > 1, true, "it was stopped before and after it took the value (instrument)")
    set(false); events.lq_warn, events.lq_critical = nil, nil

    -- Continue pressed once more before its card is gone from the screen: the next card is the topic's
    -- last, and the second press must not save there.
    events.telemetry_lost = true
    open(LINK)
    for _ = 1, MAX_PRESSES do
      local _, card, count = place()
      if card >= count - 1 then break end
      press("Continue")
    end
    local topic, stoodAt, inAll = place()
    edited("link", "lq_alert", true); edited("link", "lq_alert", false); edited("link", "link_haptic", false)
    events.link_haptic = nil
    local twice = button("Continue")
    check(twice ~= nil and stoodAt == inAll - 1, true, "the card before the last was reached (instrument)")
    if twice then twice.press(); twice.press() end
    passes()
    local topic2, standsAt = place()
    check(topic2 == topic and standsAt == stoodAt + 1, true, "Continue pressed twice goes on by one card")
    check(events.link_haptic == nil and getPage().hasUnsavedChanges(), true, "and saves nothing")
    set(false)

    -- A Continue whose card has become the last one while it stands: it must not save either.
    events.pack_not_full = true
    open(BATTERY)
    for _ = 1, MAX_PRESSES do
      local w = flow()
      local here = false
      for _, it in ipairs(w.cards[w.card].items) do if it.key == "pack_not_full" then here = true end end
      if here then break end
      press("Continue")
    end
    local toggles, goOn = all("toggle"), button("Continue")
    local from, fromCard = place()
    check(goOn ~= nil and value(toggles[#toggles].get) == true, true, "Pack Not Full's card says Continue (instrument)")
    toggles[#toggles].set(0)
    if goOn then goOn.press() end
    check(events.pack_not_full == true and state.pendingSaveAction == nil, true, "that Continue saves nothing")
    passes()
    local now, nowCard = place()
    check(now == from and nowCard == fromCard and events.pack_not_full == true and button("Next topic") ~= nil, true,
      "the card stays and its button says Next topic")
    press("Next topic")
    check(events.pack_not_full == false and place() == 2, true, "which saves and goes on")

    -- A change on a topic that was left and still stands on the screen: refused, so nothing is lost unseen.
    set(false); events.fuel_alerts, events.fuel_haptic_below_zero = true, false
    open(BATTERY)
    while button("Continue") do press("Continue") end
    local haptic = all("toggle")[1]
    check(haptic ~= nil and button("Next topic") ~= nil, true, "the last card of Battery has a switch (instrument)")
    button("Next topic").press()
    local left3 = flow().step
    if haptic then haptic.set(1) end
    check(left3 ~= nil and left3.dirty(), false, "a topic that was left takes no change from its old screen")
    passes()
    check(place(), 2, "and the next topic opens")
    set(false); events.fuel_haptic_below_zero = nil

    -- The host stopped between taking a build off and making it: the build is still owed.
    open(LINK)
    local realBuild, asked2 = M.buildUI, 0
    local owedThen
    M.buildUI = function() asked2 = asked2 + 1; owedThen = state.sceneBuildOwed; error("CPU limit", 0) end
    state.pendingBuildUI = true
    pcall(Home.run, 0)
    M.buildUI = realBuild
    check(asked2 == 1 and owedThen == true and state.pendingBuildUI == false, true, "a build is owed from before it is taken off")
    passes(3)
    check(state.sceneBuildOwed, false, "and is made on the next pass")

    -- The same for a queued save: a build is owed from before the save is taken off.
    local owedAtSave, ranSave = nil, 0
    state.pendingSaveAction = function() ranSave = ranSave + 1; owedAtSave = state.sceneBuildOwed end
    state.saveOverlayVisible = true
    passes(1)
    check(ranSave == 1 and owedAtSave == true, true, "a queued save runs with a build owed")
    passes(3)
    check(ranSave == 1 and state.sceneBuildOwed == false and state.saveOverlayVisible == false, true, "once, and the page is drawn again")

    -- A way on that is stopped after the write is no failed save.
    open(LINK); edited("link", "telemetry_lost", true)
    local went, told = 0, 0
    local answer2 = hostSave(getPage(), { preferences = prefs, i18n = state.i18n, savePreferences = function() return true end,
      reportSave = function(o) if o.ok == true and o.preferences then told = told + 1 end end,
      onSaved = function() went = went + 1; error("CPU limit", 0) end })
    check(answer2 == true and went == 1 and told == 1, true, "a way on that is stopped after the write reports the shared success once")
    check(events.telemetry_lost == true and not getPage().hasUnsavedChanges(), true, "and the change is saved")
    set(false)

    wrong, tried, at = "", 0, 1
    open(LINK)
    while wrong == "" do
      getPage().onClose()
      local page = getPage()
      local stopped = stoppedAt(at, function()
        page.build({ children = {}, x = 0, y = 0, w = W, h = H, visit = state.pageVisit, i18n = state.i18n,
          preferences = prefs, menu = state.menu,
          requestRebuild = function() end })
      end)
      if not stopped then break end
      tried = tried + 1
      comeBack()
      edited("link", "telemetry_lost", true)
      if not shows("Unsaved changes") then wrong = tostring(at) end
      -- Every instruction up to the status text, with room after it; from there to the end of the build every 37th.
      at = at + (at < 1500 and 1 or 37)
    end
    check(wrong, "", "a first build stopped up to its end: a change is still called unsaved")
    print("        " .. tag .. "a first build: " .. tried .. " stops in about " .. at .. " instructions")
    check(tried > 20, true, "a first build was stopped (instrument)")
    open(LINK); set(false)
  end

  -- A save that leaves the topic open is what the next change is compared with.
  open(LINK)
  all("toggle")[1].set(1); save(true)
  check(getPage().hasUnsavedChanges(), false, "a saved topic has nothing unsaved")
  all("toggle")[1].set(0)
  check(getPage().hasUnsavedChanges(), true, "switching back after a save is a change")
  save(true)
  check(events.lq_alert, false, "and it is written")

  -- A writer that raises counts as one that failed.
  open(LINK); all("toggle")[1].set(1)
  local raised = getPage().onSave({ preferences = prefs, i18n = state.i18n, savePreferences = function() error("card") end,
    reportSave = function() end })
  check(raised == false and events.lq_alert == false and getPage().hasUnsavedChanges(), true, "a write that raises puts the preferences back")

  -- A press from the old screen after the page is left does nothing.
  local left2 = getPage()
  local linkPage = find(flow().step.save, "pages").link
  local rebuildAsked
  local realBuild = linkPage.build
  linkPage.build = function(c) rebuildAsked = c.requestRebuild; return realBuild(c) end
  Stubs.lvgl.trees = {}; M.buildUI(); passes()
  local late = button("Continue")
  local lateSwitch = all("toggle")[1]
  local closedPage, realClose = 0, linkPage.onClose
  linkPage.onClose = function(...) closedPage = closedPage + 1; return realClose(...) end
  local title = find(left2.build, "def").title
  check(find(title, "Common") ~= nil, true, "the open assistant holds the settings module (instrument)")
  left2.onClose()
  check(closedPage, 1, "leaving closes the Events pages the topic used")
  check(find(title, "Common"), nil, "and lets go of the settings module")
  check(pcall(late.press), true, "Continue pressed after the page is left raises nothing")
  check(pcall(lateSwitch.set, 1), true, "nor does a switch")
  check(pcall(rebuildAsked), true, "nor a row that asks for a build")
  -- Nor any control of any card.
  set(true)
  for _, menuId in ipairs({ BATTERY, LINK }) do
    open(menuId)
    local controls, kinds, raised = {}, {}, ""
    while true do
      for _, n in ipairs(screen()) do
        if type(n.set) == "function" then
          controls[#controls + 1] = n; kinds[n.type] = true
          n.was = value(n.get)
        end
      end
      if not button("Continue") then break end
      press("Continue")
    end
    getPage().onClose()
    for _, n in ipairs(controls) do
      local v = 1
      if n.was == true or n.was == 1 then v = n.type == "toggle" and 0 or 2 end
      local ok, why = pcall(n.set, v)
      if not ok then raised = raised .. " " .. n.type .. ": " .. tostring(why) end
    end
    check(raised, "", "no control raises after the page is left")
    check(kinds.toggle and kinds.numberEdit and kinds.choice, true, "switches, numbers and choices were tried (instrument)")
  end
  set(false)

  -- Repeat and Haptic are offered where they act.
  local function repeatCard()
    local keys = {}
    while not shows("Repeat") do press("Continue") end
    for _, n in ipairs(all("label")) do keys[plain(value(n.text))] = true end
    return (#all("choice") == 1), (#all("toggle") == 1), keys
  end
  events.telemetry_lost = true; open(LINK)
  while button("Continue") do press("Continue") end
  check(select(2, place()) == select(3, place()) and shows("Haptic") and #all("choice") == 0 and #all("toggle") == 1, true,
    "Telemetry Lost speaks once, so it brings Haptic without Repeat")
  set(false); events.dropouts_alert = true; open(LINK)
  local rep, hap = repeatCard()
  check(rep and not hap, true, "Telemetry Dropouts never vibrates, so it brings Repeat without Haptic")
  set(false)

  -- The old screen stands until the next one is drawn. It must not keep the topic it was drawn for: the
  -- next topic would have to find room beside all of it.
  open(LINK)
  local kept = setmetatable({ flow().step }, { __mode = "v" })
  check(kept[1] ~= nil, true, "a topic is open (instrument)")
  getPage().onClose()
  collectgarbage(); collectgarbage()
  check(button("Continue") ~= nil or button("Finish") ~= nil, true, "its screen still stands (instrument)")
  check(kept[1], nil, "and the topic is let go")

  -- ── The host's own way in and out: its menu, its question, its release ──
  getPage().onClose()
  local stand = {}
  for name in pairs(real) do stand[name] = state.menu[name]; state.menu[name] = real[name] end
  local function rebuilt() Stubs.lvgl.trees = {}; M.buildUI(); passes() end
  local function visit(entry)
    toWizards()
    state.menu.openEntry("alerts_setup"); state.menu.openEntry(entry)
    rebuilt()
  end
  local function answer(which)
    for _, n in ipairs(all("button")) do
      if string.find(tostring(value(n.text)), "leave_" .. which, 1, true) then n.press(); return true end
    end
    return false
  end
  local function at() return state.menu.getCurrentMenuId() end
  visit("step_02")
  check(at(), LINK, "the tile opens the topic through the host's menu (instrument)")
  page = getPage()
  check(page.visitMenu, "alerts_setup_menu", "the page says which menu its visit belongs to")
  local function released() return find(page.build, "w").step == nil end
  rtn()
  check(at() == "alerts_setup_menu" and released(), true, "RTN on the first card goes back to the menu and releases the topic")

  visit("step_02"); all("toggle")[1].set(1); passes(); rtn()
  check(at() == LINK and answer("discard"), true, "RTN with a change asks")
  check(pcall(page.onBack), true, "RTN in the same moment raises nothing")
  passes()
  check(at() == "alerts_setup_menu" and released() and events.lq_alert == false, true, "Discard leaves and keeps nothing")
  visit("step_02")
  check(value(all("toggle")[1].get), false, "the topic opened again shows what is stored")

  for _, way in ipairs({ "RTN", "Back", "Exit" }) do
    visit("step_02"); all("toggle")[1].set(1); passes()
    if way == "RTN" then rtn() else press(way) end
    check(answer("save"), true, way .. " with a change asks")
    passes()
    check(at() == "alerts_setup_menu" and released() and events.lq_alert == true, true, "Save after " .. way .. " writes the change and leaves")
    events.lq_alert = false
  end
  -- The RTN key between Discard in the overview's question and the topic it opens, also where an
  -- RTN was taken while the first topic opened.
  visit("all"); flow().backTaken = true
  all("toggle")[1].set(1); passes(); press(header()); press("2. Link"); answer("discard")
  state.lastBackTick = 0
  hostBack("event")
  passes()
  check(at() == "alerts_setup_page" and place() == 2, true, "RTN while the next topic opens does not leave")
  -- The RTN key between the answer and the write it queued.
  visit("step_02"); all("toggle")[1].set(1); passes(); rtn(); answer("save")
  state.lastBackTick = 0
  hostBack("event")
  passes()
  check(at() == "alerts_setup_menu" and events.lq_alert == true, true, "RTN while the save is on its way loses nothing")
  events.lq_alert = false

  -- A model armed with a change on the card: Back leaves, as the RTN key does.
  visit("step_02"); press("Continue"); all("toggle")[1].set(1); passes()
  page = getPage()
  local closed = 0
  local armedNodes = {}
  page.build({ children = armedNodes, x = 0, y = 24, w = W, h = H - 24, armed = true, i18n = state.i18n, preferences = prefs,
    requestClose = function() closed = closed + 1 end, requestRebuild = function() end, askUnsavedChanges = function() return false end })
  for _, n in ipairs(armedNodes[1].children) do if n.text == "Back" then n.press() end end
  check(closed, 1, "Back leaves the locked assistant on any card")
  page.onClose()
  closed, armedNodes = 0, {}
  page.build({ children = armedNodes, x = 0, y = 24, w = W, h = H - 24, armed = true, i18n = state.i18n, preferences = prefs,
    requestClose = function() closed = closed + 1 end })
  for _, n in ipairs(armedNodes[1].children) do if n.text == "Back" then n.press() end end
  check(closed, 1, "and where it was opened locked")
  for name, fn in pairs(stand) do state.menu[name] = fn end
  set(false)
  open(LINK)

  -- ── Opening, and the armed model ──
  local old = getPage(); old.onClose()
  current = LINK
  Stubs.lvgl.trees = {}; M.buildUI()
  check(#all("toggle") == 0 and shows("Link") and button("Back") ~= nil, true, "the pass that opens a topic shows its frame, no card yet")
  passes()
  check(#all("toggle") >= 1, true, "the card follows")
  page = getPage()
  local list = {}
  page.build({ children = list, x = 0, y = 24, w = W, h = H - 24, armed = true, i18n = state.i18n, preferences = prefs })
  check(#list == 1 and list[1].type == "box" and list[1].y == 24, true, "under the ARMED strip the frame moves down as a whole")
  local locked, controlsThere = false, 0
  for _, n in ipairs(list[1].children) do
    if n.text == "Disarm the model to change these settings." then locked = true end
    if n.type == "toggle" or n.type == "choice" or n.type == "numberEdit" then controlsThere = controlsThere + 1 end
  end
  check(locked and controlsThere == 0, true, "an armed model locks the assistant")
  page.onClose()
end

-- The card titles and the opening line stay calls the packager resolves to the radio's language: a
-- literal key and fallback in t(ctx.i18n, ...). Behind a wrapper, packaged German shows them in English.
do
  local src = io.lines("src/rfsuite/app/pages/alerts_setup/page.lua", "a")()
  for _, key in ipairs({ "card_switches", "card_behaviour", "lead_switches" }) do
    equal(string.find(src, 't(ctx.i18n, "' .. key .. '", "', 1, true) ~= nil, true, key .. " is a literal call the packager translates")
  end
end

local screens = { { 800, 480 }, { 480, 320 }, { 480, 272 } }
if arg and arg[1] then
  local w, h = string.match(arg[1], "^(%d+)x(%d+)$")
  screens = { { tonumber(w), tonumber(h) } }
end
for _, lang in ipairs({ "en", "de" }) do
  for _, sc in ipairs(screens) do runAt(sc[1], sc[2], lang) end
end
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
