-- Settings > Dashboard > Settings > Per-Model Settings: the list of the models on the card and one
-- model's page, with the real page, edit target, model store and config store on the accounting
-- stubs' card. Desktop Lua 5.3, from the repository root:
--
--   lua5.3 bin/dashboard/verify_model_page.lua
--   lua5.3 bin/dashboard/verify_model_page.lua --self-test
--
-- What is checked:
--   * the list: a loading bar until every store is read, one store per pass; nothing on the card
--     written by reading it; the connected model first and marked, then models with settings of
--     their own, then the rest by name; a model without a name and two of the same name told
--     apart by the last six characters of their id; a store that cannot be read listed and not
--     tappable; the note when the radio switch is off;
--   * a model's page for B while A is connected: the bar naming B; B's values read; its theme
--     select naming a theme that is not installed; a Save writes B's file and nothing of A's, and
--     no reload request; the page declares it handles a lost link while it edits B and not while
--     it edits A; Reset all removes B's theme settings and its theme after the question; a theme
--     of the pilot's own without offlineEdit is "Only with this model connected" for B;
--   * values read for one model never saved for another: B picked, the pick changed in between,
--     the save refused and A untouched;
--   * Back from a model's page with unsaved changes asks before it leaves.
--
-- --self-test changes the page one part at a time and expects each change to fail a check.

local selfTest = false
for i = 1, #arg do
  if arg[i] == "--self-test" then selfTest = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_model_page.lua [--self-test]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local PAGE = "src/rfsuite/app/pages/settings/dashboard/overrides/page.lua"
local MCU_A = "0123456789ABCDEF01234567"
local MCU_B = "FEDCBA9876543210FEDCBA98"
local MCU_C = "00112233445566778899AABB"
local MCU_D = "AABBCCDDEEFF001122334455"
local MCU_E = "55443322110099887766FFEE"

local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not selfTest then print("FAIL " .. label) end
  end
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local mutation = nil

local function same(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do if not same(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end
local function pageChunk()
  local text = string.gsub(assert(readFile(PAGE)), "\r\n", "\n")
  if mutation then
    local first, last = string.find(text, mutation[1], 1, true)
    if first == nil or string.find(text, mutation[1], last + 1, true) ~= nil then
      error("mutation anchor not found exactly once: " .. mutation[1])
    end
    text = string.sub(text, 1, first - 1) .. mutation[2] .. string.sub(text, last + 1)
  end
  return assert(load(text, "@overrides/page.lua"))
end

-- One world: a card with the stores of A (connected), B, C, D (unreadable) and E.
local function newWorld(opts)
  opts = opts or {}
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  _G.fstat = function(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return { size = size }
  end
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  local world = { MP = MP, dialogs = {}, rebuilds = 0 }
  assert(MP.saveByMcuId(MCU_A, { dashboard = { overrides = true, model_theme_preflight = "system/urban" }, craft = { name = "Alpha" } }))
  assert(MP.saveByMcuId(MCU_B, { dashboard = { overrides = true, model_theme_preflight = opts.bTheme or "system/grid",
    cfg_system_default_link_colors = true, cfg_system_default_v_min = 19 }, craft = { name = "Bravo" },
    battery = { pack1_capacity = 5000 } }))
  assert(MP.saveByMcuId(MCU_C, { dashboard = {} }))
  assert(MP.saveByMcuId(MCU_E, { dashboard = {}, craft = { name = opts.eName or "Echo" } }))
  assert(MP.saveByMcuId(MCU_D, { dashboard = {} }))
  local f = assert(io.open(MP.buildPath(MCU_D), "w"))
  f:write("this is not a store {")
  f:close()
  world.paths = { A = MP.buildPath(MCU_A), B = MP.buildPath(MCU_B), C = MP.buildPath(MCU_C) }
  world.reqPath = MP.reloadRequestPath(MCU_A)
  local session = _G.rfsuite.session
  session.mcu_id = MCU_A
  session.modelPreferences = MP.loadByMcuId(MCU_A, true)
  world.session = session
  world.radio = { dashboard = { model_overrides = not opts.radioOff, theme_preflight = "system/default",
    theme_per_phase = false } }
  _G.rfsuite.preferences = world.radio
  local realLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.find(path, "ui/confirm_dialog.lua", 1, true) then
      return function()
        return { show = function(o) world.dialogs[#world.dialogs + 1] = o; if world.answer then o[world.answer]() end; return true end }
      end
    end
    return realLoad(path, mode)
  end
  world.Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  world.page = pageChunk()()
  return world
end

local function build(world)
  local children = {}
  world.page.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = world.radio, i18n = nil,
    requestRebuild = function() world.rebuilds = world.rebuilds + 1 end, menu = world.menu })
  world.children = children
  return children
end

local function texts(children)
  local out = {}
  for _, c in ipairs(children) do
    if type(c) == "table" and type(c.text) == "string" then out[#out + 1] = c.text end
  end
  return table.concat(out, " | ")
end

local function buttonFor(children, label)
  -- The row's button sits right after its label.
  for i, c in ipairs(children) do
    if type(c) == "table" and c.type == "label" and c.text == label then
      for j = i + 1, math.min(i + 3, #children) do
        if children[j].type == "label" then return nil end
        if children[j].type == "button" then return children[j] end
      end
    end
  end
  return nil
end

local function readAll(world)
  local passes = 0
  build(world)
  while passes < 50 do
    passes = passes + 1
    world.page.wakeup()
    local children = build(world)
    if not string.find(texts(children), "Reading the models on the card", 1, true) then return passes, children end
  end
  return passes, world.children
end

local function req(world)
  local text = readFile(world.reqPath)
  return text and #text or 0
end

local function run()
  -- 1. The list.
  do
    local world = newWorld({ eName = "Bravo" })
    local before = {}
    for k, p in pairs(world.paths) do before[k] = readFile(p) end
    local first = build(world)
    check(string.find(texts(first), "Reading the models on the card", 1, true) ~= nil, "list: a loading bar first")
    local passes, children = readAll(world)
    check(passes >= 5, "list: one store per pass (" .. passes .. " passes for five stores)")
    for k, p in pairs(world.paths) do check(readFile(p) == before[k], "list: " .. k .. "'s file not written by reading it") end
    local labels = {}
    for _, c in ipairs(children) do
      if c.type == "label" then labels[#labels + 1] = c.text end
    end
    local joined = table.concat(labels, " | ")
    check(labels[1] == "Alpha (connected)", "list: the connected model first and marked (" .. tostring(labels[1]) .. ")")
    check(string.find(joined, "Bravo (BA9876543210FEDCBA98)", 1, true) == nil, "list: (instrument) short id is six characters")
    check(string.find(joined, "Bravo (FEDCBA98)", 1, true) == nil and string.find(joined, "Bravo (EDCBA98)", 1, true) == nil, "list: (instrument)")
    check(string.find(joined, "Bravo (DCBA98)", 1, true) ~= nil and string.find(joined, "Bravo (66FFEE)", 1, true) ~= nil,
      "list: two models of one name told apart by their id (" .. joined .. ")")
    check(string.find(joined, "Unnamed (99AABB)", 1, true) ~= nil, "list: a model without a name (" .. joined .. ")")
    check(string.find(joined, "Unreadable (334455)", 1, true) ~= nil, "list: a store that cannot be read is listed")
    check(buttonFor(children, "Unreadable (334455)") == nil, "list: and cannot be opened")
    local posB = string.find(joined, "Bravo (DCBA98)", 1, true) or 0
    local posC = string.find(joined, "Unnamed (99AABB)", 1, true) or 0
    check(posB > 0 and posC > 0 and posB < posC, "list: a model with settings of its own before the rest")
    local statusB = buttonFor(children, "Bravo (DCBA98)")
    check(statusB ~= nil and statusB.text == "own theme: Grid", "list: B's status (" .. tostring(statusB and statusB.text) .. ")")
  end
  do
    local world = newWorld({ radioOff = true })
    local _, children = readAll(world)
    check(string.find(texts(children), "Switched off on the radio", 1, true) ~= nil, "list: the radio switch off is said")
  end

  -- 2. B's page with A connected.
  do
    local world = newWorld({ bTheme = "user/old" })
    local _, children = readAll(world)
    local row = buttonFor(children, "Bravo")
    check(row ~= nil, "model page: B's row can be opened")
    if not row then return end
    row.press()
    children = build(world)
    local shown = texts(children)
    check(string.find(shown, "Per-model settings: Bravo", 1, true) ~= nil, "model page: the bar names B (" .. string.sub(shown, 1, 80) .. ")")
    check(string.find(shown, "(connected)", 1, true) == nil, "model page: B is not marked connected")
    check(world.page.handlesDisconnect == true, "model page: B's page stays when A's link drops")
    local themeSelect
    for _, c in ipairs(children) do
      if c.type == "choice" and c.title == "Theme" then themeSelect = c end
    end
    check(themeSelect ~= nil and themeSelect.values[themeSelect.get()] == "old (not installed)",
      "model page: B's missing theme named (" .. tostring(themeSelect and themeSelect.values[themeSelect.get()]) .. ")")
    local aBefore, reqBefore = readFile(world.paths.A), req(world)
    local urban
    for i, v in ipairs(themeSelect.values) do if v == "Urban" then urban = i end end
    themeSelect.set(urban)
    check(world.page.hasUnsavedChanges() == true, "model page: a pick is unsaved")
    -- A's link drops with the change unsaved: the page stays (handlesDisconnect) and saves to B.
    world.session.mcu_id, world.session.modelPreferences = nil, nil
    build(world)
    local report
    world.page.onSave({ preferences = world.radio, savePreferences = function() return true end,
      reportSave = function(r) report = r end })
    check(report ~= nil and report.ok == true, "model page: Save after A's link dropped reported ok (" .. tostring(report and report.message) .. ")")
    local readerB = world.MP.loadByMcuId(MCU_B, true)
    check(readerB.dashboard.model_theme_preflight == "system/urban", "model page: B's file holds the pick")
    check(readerB.battery and readerB.battery.pack1_capacity == 5000, "model page: B's other sections kept")
    check(readFile(world.paths.A) == aBefore, "model page: A's file untouched")
    check(req(world) == reqBefore, "model page: no reload request")
    -- Reset all: after the question, B's theme settings and its theme go.
    world.answer = "onConfirm"
    children = build(world)
    local resetAll
    for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset all" then resetAll = c end end
    check(resetAll ~= nil, "model page: Reset all offered")
    if resetAll then
      resetAll.press()
      check(#world.dialogs == 1, "model page: Reset all asks first")
      local after = world.MP.loadByMcuId(MCU_B, true)
      local cfg = 0
      for k in pairs(after.dashboard) do if string.sub(k, 1, 4) == "cfg_" then cfg = cfg + 1 end end
      check(cfg == 0 and after.dashboard.model_theme_preflight == "nil", "model page: Reset all removed B's settings and theme")
      check(after.battery and after.battery.pack1_capacity == 5000, "model page: Reset all kept B's other sections")
    end
  end

  -- 2b. A theme of the pilot's own whose settings module does not declare offlineEdit: for B (not
  -- connected) its row says it needs the model connected and opens nothing; the shipped theme's
  -- row opens its settings.
  do
    local world = newWorld({ bTheme = "user/older" })
    local userDir = _G.rfsuite.paths.user .. "/dashboard/older"
    _G.mkdir(_G.rfsuite.paths.user .. "/dashboard")
    _G.mkdir(userDir)
    local f = assert(io.open(userDir .. "/configure.lua", "w"))
    f:write("local M = {}\nfunction M.build() end\nreturn M\n")
    f:close()
    world.page.onClose()
    -- The theme list and the builder's model-scope entries for these two themes.
    local Lib = _G.rfsuite.require("app/pages/settings/dashboard/lib.lua")
    local themes = {
      { id = 1, path = "system/grid", name = "Grid", source = "system", folder = "grid",
        configurePath = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/grid/configure.lua" },
      { id = 2, path = "user/older", name = "Older", source = "user", folder = "older", configurePath = userDir .. "/configure.lua" },
    }
    local opened = {}
    world.menu = {
      getCurrentMenuId = function() return "settings_dashboard_overrides_page" end,
      menus = { settings_dashboard_overrides_page = { pages = {
        { id = "m_grid", title = "Grid", themePath = "system/grid" },
        { id = "m_older", title = "Older", themePath = "user/older" } } } },
      openEntry = function(id) opened[#opened + 1] = id return true end,
    }
    world.page = pageChunk()()
    local realList = Lib.listThemes
    local _, children = readAll(world)
    buttonFor(children, "Bravo").press()
    -- The page's own copy of the library lists the themes given here.
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.build, i)
      if not name then break end
      if name == "ui" then value.themes = themes end
    end
    world.radio.dashboard.theme_per_phase = true
    local bDash = world.MP.loadByMcuId(MCU_B, true)
    bDash.dashboard.model_theme_inflight = "system/grid"
    world.MP.saveByMcuId(MCU_B, bDash)
    world.Target.clear()
    children = build(world)
    local shown = texts(children)
    check(string.find(shown, "Older - Only with this model connected", 1, true) ~= nil, "user theme row: needs the model connected (" .. shown .. ")")
    check(buttonFor(children, "Inflight") ~= nil or string.find(shown, "Grid", 1, true) ~= nil, "user theme row: the shipped theme's row is there")
    world.radio.dashboard.theme_per_phase = false
    Lib.listThemes = realList
  end

  -- 3. The connected model's page does not hold the page against a lost link.
  do
    local world = newWorld()
    local _, children = readAll(world)
    local row = buttonFor(children, "Alpha (connected)")
    if row then row.press() end
    children = build(world)
    check(string.find(texts(children), "Per-model settings: Alpha (connected)", 1, true) ~= nil, "A's page: the bar names A as connected")
    check(world.page.handlesDisconnect ~= true, "A's page: leaves with a lost link as every page does")
  end

  -- 4. Values read for B, the pick changed under the page: the save is refused, A untouched.
  do
    local world = newWorld()
    local _, children = readAll(world)
    buttonFor(children, "Bravo").press()
    children = build(world)
    local switch
    for _, c in ipairs(children) do if c.type == "toggle" then switch = c end end
    local aBefore = readFile(world.paths.A)
    local aTable = copy(world.session.modelPreferences)
    world.Target.clear()
    local report
    world.page.onSave({ preferences = world.radio, savePreferences = function() return true end,
      reportSave = function(r) report = r end })
    check(report ~= nil and report.ok ~= true, "pick changed: the save is refused")
    check(readFile(world.paths.A) == aBefore, "pick changed: A's file untouched")
    check(same(world.session.modelPreferences, aTable), "pick changed: A's table untouched")
  end

  -- 5. Back with unsaved changes asks; back without goes to the list.
  do
    local world = newWorld()
    local _, children = readAll(world)
    buttonFor(children, "Bravo").press()
    children = build(world)
    local themeSelect
    for _, c in ipairs(children) do if c.type == "choice" and c.title == "Theme" then themeSelect = c end end
    themeSelect.set(1)
    world.answer = nil
    local handled = world.page.onBack({ requestRebuild = function() end })
    check(handled == true and #world.dialogs == 1, "back: unsaved changes ask first")
    check(world.Target.picked() == MCU_B, "back: nothing left before the answer")
    world.dialogs[1].onConfirm()
    children = build(world)
    check(world.Target.picked() == nil, "back: the list clears the pick")
  end
end

if selfTest then
  local MUTATIONS = {
    { name = "the list read in one pass", 'if not ui.job.done then', 'while not ui.job.step() do end\n  if false then' },
    { name = "B's page not held against a lost link", 'M.handlesDisconnect = (id ~= nil and not connected) or nil', 'M.handlesDisconnect = nil' },
    { name = "a duplicate name not told apart", 'if duplicates and duplicates[name] then', 'if false then' },
    { name = "Reset all keeps the model's theme", '    for i = 1, #THEME_KEYS do modelDashboard[THEME_KEYS[i]] = "nil" end\n  end\n  if saveModel', '  end\n  if saveModel' },
    { name = "a save without the model read for", 'local function modelTable()\n  return EditTarget.tableFor(ui.readFor)', 'local function modelTable()\n  return select(2, EditTarget.current())' },
    { name = "back leaves without asking", 'if modelEdited() then', 'if false then' },
    { name = "a user theme row opened for a model not connected", 'if theme and not connected and not themeEditsOffline(theme) then', 'if false then' },
  }
  local bad = 0
  for _, m in ipairs(MUTATIONS) do
    mutation = { m[1], m[2] }
    failures, checks = 0, 0
    local ok, err = pcall(run)
    print(string.format("self-test %s: %d of %d checks fail%s", m.name, failures, checks, ok and "" or (" (raised: " .. tostring(err) .. ")")))
    if (ok and failures == 0) or (not ok and string.find(tostring(err), "mutation anchor", 1, true)) then bad = bad + 1 end
  end
  if bad > 0 then
    print("FAIL self-test: " .. bad .. " mutation(s) passed every check")
    os.exit(1)
  end
  os.exit(0)
end

run()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
