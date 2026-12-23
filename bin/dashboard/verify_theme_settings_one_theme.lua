-- A theme's settings page (app/pages/settings/dashboard/settings/page.lua) reads the one theme it is
-- for (dashboard/lib.lua readTheme) and asks for the list of every installed theme only where that
-- theme's folder gives none. This check opens the real page twice per case, once as it is and once
-- with readTheme answering nothing, which is the list alone, and both must draw the same page and
-- save the same bytes. It also counts which themes' init.lua were read.
--
-- Run from the repository root:
--   lua5.3 bin/dashboard/verify_theme_settings_one_theme.lua
--   lua5.3 bin/dashboard/verify_theme_settings_one_theme.lua --self-test
local selfTest = (arg or {})[1] == "--self-test"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()

local PAGE = "src/rfsuite/app/pages/settings/dashboard/settings/page.lua"
local LIB = "src/rfsuite/app/pages/settings/dashboard/lib.lua"
local MCU = "0123456789ABCDEF01234567"
local USER = "/SCRIPTS/RFSUITE/user/dashboard/"
local SYSTEM_FOLDERS = { "deck", "default", "grid", "urban" }

local failures, checks, failed = 0, 0, {}
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    failed[#failed + 1] = label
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

local function writeFile(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

-- A source change applied to a file as it is loaded, for the self-test.
-- The page that uses the list alone is what the other is compared with, so it stays unchanged.
local mutation = nil
local function mutated(file, asItIs)
  local text = string.gsub(assert(readFile(file)), "\r\n", "\n")
  if mutation and mutation.file == file and not asItIs then
    local first, last = string.find(text, mutation[1], 1, true)
    if first == nil or string.find(text, mutation[1], last + 1, true) ~= nil then
      error("mutation anchor not found exactly once: " .. mutation[1])
    end
    text = string.sub(text, 1, first - 1) .. mutation[2] .. string.sub(text, last + 1)
    mutation.handedOut = true
  end
  return assert(load(text, "@" .. file))
end

local function hex(s)
  return (string.gsub(s, ".", function(c) return string.format("%02x", string.byte(c)) end))
end

-- A theme of the pilot's own, whose page draws one line saying which file made it.
local function userTheme(folder, marker, extra)
  if type(_G.mkdir) == "function" then _G.mkdir("/SCRIPTS/RFSUITE/user/dashboard/" .. folder) end
  writeFile(USER .. folder .. "/init.lua", 'return { name = "' .. marker .. '", configure = "configure.lua"' .. (extra or "") .. " }\n")
  writeFile(USER .. folder .. "/configure.lua", 'return { build = function(ctx) ctx.children[#ctx.children + 1] = { type = "label", text = "'
    .. marker .. '" } end }\n')
end

-- One world: a fresh card, the shipped themes listed as a radio's dir() lists them. `listOnly`
-- switches readTheme off; `hide` names an init.lua path the card does not give.
local function newWorld(opts)
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  local world = { inits = {}, raiseAt = opts.raiseAt }
  local realDir, realLoad = _G.dir, _G.loadScript
  _G.dir = function(path)
    if not string.find(path, "core/widgets/dashboard/themes", 1, true) then return realDir(path) end
    local i = 0
    return function()
      i = i + 1
      return not opts.noFolders and SYSTEM_FOLDERS[i] or nil
    end
  end
  _G.loadScript = function(path, mode)
    local theme = string.match(path, "([^/]+/[^/]+)/init%.lua$")
    if theme and (string.find(path, "/dashboard/themes/", 1, true) or string.find(path, USER, 1, true)) then
      world.inits[#world.inits + 1] = theme
      if world.raiseAt == #world.inits then
        world.raiseAt = nil
        error("CPU limit")
      end
      if opts.hide and string.find(path, opts.hide, 1, true) then return nil end
    end
    if string.find(path, "app/pages/settings/dashboard/lib.lua", 1, true) then
      local chunk = mutated(LIB, opts.listOnly)
      return function(...)
        local lib = chunk(...)
        if opts.listOnly then lib.readTheme = function() return nil end end
        return lib
      end
    end
    return realLoad(path, mode)
  end
  if opts.setup then opts.setup() end
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  assert(MP.saveByMcuId(MCU, { dashboard = { overrides = true }, craft = { name = "Alpha" } }))
  local session = _G.rfsuite.session
  session.mcu_id, session.modelPreferences = MCU, MP.loadByMcuId(MCU, true)
  world.modelFile = MP.buildPath(MCU)
  session.modelPreferencesFile = world.modelFile
  world.Preferences = _G.rfsuite.require("lib/preferences.lua")
  world.prefs = world.Preferences.load()
  world.Page = assert(loadfile("bin/settings_core/page_host.lua"))()(mutated(PAGE, opts.listOnly)())
  return world
end

local function newCtx(world, menuId)
  return {
    children = {}, x = 0, y = 40, w = 480, h = 240, armed = false, i18n = nil, preferences = world.prefs,
    menu = { getCurrentMenuId = function() return menuId end },
    requestRebuild = function() end, refresh = function() end, requestClose = function() end,
    openPage = function() end, openHelp = function() end, askUnsavedChanges = function() return true end,
    savePreferences = function() return world.Preferences.save(world.prefs) end,
    reportSave = function(report) world.report = report end,
  }
end

local function walk(node, visit)
  if type(node) ~= "table" then return end
  visit(node)
  for _, child in ipairs(node) do walk(child, visit) end
  if type(node.children) == "table" then walk(node.children, visit) end
end

local function shape(children)
  local out = {}
  walk(children, function(node)
    if node.type == nil then return end
    local item = tostring(node.type) .. ":" .. tostring(node.text or node.label or "")
    if type(node.get) == "function" then
      local ok, value = pcall(node.get)
      item = item .. "=" .. (ok and tostring(value) or "error")
    end
    out[#out + 1] = item
  end)
  return table.concat(out, "|")
end

local function build(world, menuId)
  local ctx = newCtx(world, menuId)
  local ok, err = pcall(world.Page.build, ctx)
  return ok, ok and shape(ctx.children) or tostring(err), ctx
end

-- One page with both ways of finding its theme. Answers what the page as it is drew, and its world.
local function bothWays(label, menuId, opts)
  opts = opts or {}
  local list = newWorld({ listOnly = true, setup = opts.setup, hide = opts.hide, noFolders = opts.noFolders })
  local okList, drawnList = build(list, menuId)
  local one = newWorld({ setup = opts.setup, hide = opts.hide, noFolders = opts.noFolders })
  local ok, drawn = build(one, menuId)
  check(okList and ok, label .. ": the page builds both ways (" .. (okList and drawn or drawnList) .. ")")
  check(drawn == drawnList, label .. ": the same page as from the whole list: " .. drawn .. " / " .. drawnList)
  return drawn, one, list
end

local NO_SETTINGS = "No settings available for this dashboard theme"
local function has(text, part) return string.find(text, part, 1, true) ~= nil end

local pilotReads = dofile("bin/settings_core/pilot_reads.lua")
local function run()
  local default = "settings_dashboard_settings_" .. hex("system/default") .. "_look_page"
  local function standard(path) return "settings_dashboard_settings_" .. hex(path) .. "_page" end

  -- A shipped theme: its own rows, and no other theme read.
  local drawn, one, list = bothWays("shipped theme", default)
  check(has(drawn, "Standard values for all models") and has(drawn, "="), "shipped theme: its rows are drawn (" .. drawn .. ")")
  check(#one.inits == 1 and one.inits[1] == "themes/default", "shipped theme: only its own init.lua is read ("
    .. table.concat(one.inits, " ") .. ")")
  check(#list.inits >= #SYSTEM_FOLDERS, "control: the whole list reads every theme (" .. #list.inits .. ")")

  -- For a model as well.
  drawn, one = bothWays("shipped theme, model", "settings_dashboard_model_" .. hex("system/default") .. "_look_page")
  check(has(drawn, "Alpha") and #one.inits == 1, "shipped theme, model: named, and one theme read (" .. #one.inits .. ")")

  -- A theme of the pilot's own, and one sharing its folder name with a shipped theme.
  local function own()
    userTheme("mine", "MARK-MINE")
    userTheme("default", "MARK-OWN-DEFAULT")
    userTheme("alone", "MARK-ALONE", ", standalone = true")
  end
  drawn, one = bothWays("own theme", standard("user/mine"), { setup = own })
  check(has(drawn, "MARK-MINE") and #one.inits == 1, "own theme: its page, one theme read (" .. drawn .. ")")
  drawn, one = bothWays("own theme named as a shipped one", standard("user/default"), { setup = own })
  check(has(drawn, "MARK-OWN-DEFAULT") and one.inits[1] == "dashboard/default", "own theme named as a shipped one: the own one (" .. drawn .. ")")
  drawn, one = bothWays("shipped theme named as an own one", default, { setup = own })
  check(not has(drawn, "MARK-") and one.inits[1] == "themes/default", "shipped theme named as an own one: the shipped one (" .. drawn .. ")")

  -- A theme that brings its settings to no page.
  drawn, one = bothWays("standalone theme", standard("user/alone"), { setup = own })
  check(has(drawn, NO_SETTINGS) and not has(drawn, "MARK-") and #one.inits == 1, "standalone theme: no settings, one theme read (" .. drawn .. ")")

  -- No theme to find: not installed, an init.lua that raises, one that answers no theme, none at all.
  local function broken()
    own()
    userTheme("raises", "MARK-RAISES")
    writeFile(USER .. "raises/init.lua", 'error("broken")\n')
    userTheme("nameless", "MARK-NAMELESS")
    writeFile(USER .. "nameless/init.lua", 'return { configure = "configure.lua" }\n')
    userTheme("unread", "MARK-UNREAD")
  end
  for _, case in ipairs({ { "not installed", "user/gone" }, { "shipped, not installed", "system/gone" },
    { "init.lua raises", "user/raises" }, { "init.lua without a name", "user/nameless" },
    { "init.lua unreadable", "user/unread", "user/dashboard/unread/init.lua" } }) do
    drawn = bothWays(case[1], standard(case[2]), { setup = broken, hide = case[3] })
    check(has(drawn, NO_SETTINGS) and not has(drawn, "MARK-"), case[1] .. ": the page says there are no settings (" .. drawn .. ")")
  end

  -- Nothing can be read from the theme folders: the list then comes from the shipped index, and so
  -- does this page's theme.
  drawn = bothWays("from the index", default, { hide = "themes/default/init.lua", noFolders = true })
  check(has(drawn, "=") and not has(drawn, NO_SETTINGS), "from the index: the theme's rows are drawn (" .. drawn .. ")")

  -- Saved: the radio's file and the model's, byte for byte, whichever way the theme was found.
  for _, scope in ipairs({ "settings", "model" }) do
    local menuId = "settings_dashboard_" .. scope .. "_" .. hex("system/default") .. "_look_page"
    local files = {}
    local key = "cfg_system_default_v_min"
    for i, listOnly in ipairs({ true, false }) do
      local world = newWorld({ listOnly = listOnly })
      local before = scope == "model" and readFile(world.modelFile) or readFile(world.Preferences.getPath())
      local ok, text, ctx = build(world, menuId)
      local moved = false
      walk(ctx.children, function(node)
        if moved or type(node.get) ~= "function" or type(node.set) ~= "function" then return end
        local value = node.get()
        if type(value) == "number" then
          node.set(value + 1)
          moved = node.get() ~= value
        end
      end)
      local saved, err = pcall(world.Page.onSave, newCtx(world, menuId))
      files[i] = { radio = readFile(world.Preferences.getPath()), model = readFile(world.modelFile) }
      local after = scope == "model" and files[i].model or files[i].radio
      check(ok and moved and saved and world.report and world.report.ok == true,
        scope .. " save: a value changed and saved (" .. tostring(moved) .. " " .. tostring(err or text) .. ")")
      check(after ~= nil and after ~= before, scope .. " save: the file changed")
      -- The minimum voltage, moved by a tenth from its default 18.0: in the file edited and not in the other.
      local other = scope == "model" and files[i].radio or files[i].model
      local stored = load(after or "")
      stored = stored and stored() or {}
      local value = type(stored.dashboard) == "table" and stored.dashboard[key] or nil
      check(tonumber(value) == 18.1, scope .. " save: the changed value is in the file (" .. tostring(value) .. ")")
      check(not has(other or "", key), scope .. " save: the other file does not carry it")
    end
    check(files[1].radio == files[2].radio and files[1].model == files[2].model, scope .. " save: the same bytes both ways")
  end

  -- The radio's settings marked as not read (lib/preferences.lua): the host refuses the save before the
  -- theme writes either file, and says why.
  do
    local menuId = "settings_dashboard_model_" .. hex("system/default") .. "_look_page"
    local world = newWorld({})
    world.prefs.loadError = "the file could not be read"
    local radioBefore, modelBefore = readFile(world.Preferences.getPath()), readFile(world.modelFile)
    local ok, text, ctx = build(world, menuId)
    local moved = false
    walk(ctx.children, function(node)
      if moved or type(node.get) ~= "function" or type(node.set) ~= "function" then return end
      local value = node.get()
      if type(value) == "number" then
        node.set(value + 1)
        moved = node.get() ~= value
      end
    end)
    world.report = nil
    local saved, err = pcall(world.Page.onSave, newCtx(world, menuId))
    local message = pilotReads(world.report) or ""
    check(ok and moved and saved and world.report and world.report.ok ~= true
      and has(message, "could not be read from the SD card"),
      "radio settings not read: the save is refused with the reason (" .. tostring(err or text) .. ": " .. message .. ")")
    check(readFile(world.Preferences.getPath()) == radioBefore and readFile(world.modelFile) == modelBefore,
      "radio settings not read: neither file is written")
  end

  -- Stopped at the instruction limit while the theme is read: raised to the host, and the next
  -- build draws the page.
  local world = newWorld({ raiseAt = 1 })
  local ok, text = build(world, default)
  check(not ok and has(text, "CPU limit"), "stopped while reading the theme: raised on (" .. text .. ")")
  ok, text = build(world, default)
  local _, whole = build(newWorld({}), default)
  check(ok and text == whole, "stopped while reading the theme: drawn by the next build (" .. text .. ")")

  -- The picked model connects while the card refuses the theme's init.lua: the module is made anew for
  -- it, from the theme the page already read.
  local OTHER = "FEDCBA9876543210FEDCBA98"
  world = newWorld({ setup = own })
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  assert(MP.saveByMcuId(OTHER, { dashboard = { overrides = true }, craft = { name = "Bravo" } }))
  local Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  assert(Target.set(OTHER))
  local ownModel = "settings_dashboard_model_" .. hex("user/mine") .. "_page"
  ok, text = build(world, ownModel)
  check(ok and has(text, "Only with this model connected"), "picked model not connected: the page says so (" .. text .. ")")
  local session = _G.rfsuite.session
  session.mcu_id, session.modelPreferences = OTHER, MP.loadByMcuId(OTHER, true)
  local load = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.find(path, "user/dashboard/mine/init.lua", 1, true) then return nil end
    return load(path, mode)
  end
  ok, text = build(world, ownModel)
  check(ok and has(text, "MARK-MINE"), "picked model connects: its page is drawn without reading the theme again (" .. text .. ")")
  Target.clear()

  -- Read once while the page is open, and again by a Reload, which shows a theme changed meanwhile.
  world = newWorld({ setup = own })
  build(world, standard("user/mine"))
  build(world, standard("user/mine"))
  check(#world.inits == 1, "built again: the theme is not read again (" .. #world.inits .. ")")
  writeFile(USER .. "mine/other.lua", 'return { build = function(ctx) ctx.children[#ctx.children + 1] = { type = "label", text = "MARK-OTHER" } end }\n')
  writeFile(USER .. "mine/init.lua", 'return { name = "Mine", configure = "other.lua" }\n')
  world.Page.onReload(newCtx(world, standard("user/mine")))
  ok, text = build(world, standard("user/mine"))
  check(ok and has(text, "MARK-OTHER"), "Reload: the theme is read again (" .. text .. ")")
end

if selfTest then
  -- `by`: the check that has to fail, so that a change is not counted for another check's failure.
  local MUTATIONS = {
    { name = "every theme read again", file = PAGE, by = "only its own init.lua is read",
      '  local theme = DashboardLib.readTheme(path)\n', '  local theme = nil\n' },
    { name = "no list where the folder gives no theme", file = PAGE, by = "from the index: the theme's rows are drawn",
      '  return DashboardLib.getThemeByPath(DashboardLib.getConfigurableThemes(DashboardLib.listThemes()), path)\n', '  return nil\n' },
    { name = "a standalone theme taken", file = PAGE, by = "standalone theme: no settings",
      'return DashboardLib.getConfigurableThemes({ theme })[1] end', 'return theme end' },
    { name = "the shipped theme of the same name taken", file = LIB, by = "own theme named as a shipped one: the own one",
      '    if src.source == source then\n', '    if true then\n      source = src.source\n      wanted = asThemePath(source, folder)\n' },
    { name = "the theme kept over a Reload", file = PAGE, by = "Reload: the theme is read again",
      '  ui.activeTheme = nil\n  ui.activeModule = nil\n  ui.loadError = nil\n  ui.reloadOwed = "callback"\n',
      '  ui.activeModule = nil\n  ui.loadError = nil\n  ui.reloadOwed = "callback"\n' },
    { name = "the theme read again for a new module", file = PAGE, by = "drawn without reading the theme again",
      '  if theme == nil or theme.path ~= path then theme = findTheme(path) end\n', '  theme = findTheme(path)\n' },
    { name = "a stop while a theme is read taken for a missing theme", file = LIB, by = "stopped while reading the theme: raised on",
      '  local ok, chunk = pcall(loadScript, initPath, "t")\n  if not ok then raiseLimitStop(chunk) end\n  if not (ok and chunk) then\n',
      '  local ok, chunk = pcall(loadScript, initPath, "t")\n  if not (ok and chunk) then\n' },
  }
  -- The code as it is first: a check that fails without any change would count every change as caught.
  local clean, cleanErr = pcall(run)
  if not clean or failures > 0 then
    print(string.format("FAIL self-test: %d of %d checks fail without a change%s", failures, checks, clean and "" or (" (raised: " .. tostring(cleanErr) .. ")")))
    os.exit(1)
  end
  local bad = 0
  for _, m in ipairs(MUTATIONS) do
    mutation = m
    failures, checks, failed = 0, 0, {}
    local applies, setupErr = pcall(mutated, m.file)
    local ok, err = true, nil
    m.handedOut = nil
    if applies then ok, err = pcall(run) end
    if applies and not m.handedOut then applies, setupErr = false, "the changed source was never loaded" end
    print(string.format("self-test %s: %d of %d checks fail%s", m.name, failures, checks, ok and "" or (" (raised: " .. tostring(err) .. ")")))
    if not applies then print("  not set up: " .. tostring(setupErr)) end
    local caught = false
    for _, label in ipairs(failed) do caught = caught or string.find(label, m.by, 1, true) ~= nil end
    if applies and not caught then print("  not caught by: " .. m.by) end
    if not applies or not caught then bad = bad + 1 end
  end
  Stubs.releaseCard()
  if bad > 0 then
    print("FAIL self-test: " .. bad .. " change(s) not caught by the check named for them")
    os.exit(1)
  end
  os.exit(0)
end

run()
Stubs.releaseCard()
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
