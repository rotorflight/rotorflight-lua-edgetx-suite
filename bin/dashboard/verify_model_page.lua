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
--     apart by the first eight characters of their id, or the whole id where those match too; a store that cannot be read listed and not
--     tappable; the note when the radio switch is off;
--   * a model's page for B while A is connected: the bar naming B; B's values read; its theme
--     select naming a theme that is not installed; a Save writes B's file and nothing of A's, and
--     no reload request; the page declares it handles a lost link while it edits B, and also while
--     it edits A; Reset all removes B's theme settings and its theme after the question; a theme
--     of the pilot's own without offlineEdit is "Only with this model connected" for B;
--   * values read for one model never saved for another: B picked, the pick changed in between,
--     the save refused and A untouched;
--   * Back from a model's page with unsaved changes asks before it leaves, and stays where the
--     question cannot be shown;
--   * a single Reset keeps a theme changed on the page and not saved; a theme's settings saved for
--     the model (which writes its switch) are not undone by the next header Save;
--   * a model with only an inflight or postflight theme is listed as having settings of its own,
--     and a missing theme of any phase is said;
--   * the list is sorted again when another model connects, and read again when that model's
--     store was made after the list was read;
--   * a Save that fails leaves the change unsaved: Back still asks;
--   * a theme that is not installed, for each of the three model theme keys: named in its select,
--     kept by a save that changes something else (the phase selects hidden included), and
--     restored by choosing its entry again after another theme;
--   * the Per-Model Settings tile is made when no theme has settings;
--   * a Save writes only what changed on the page; a missing entry stays offered after a replacement
--     was saved, and the one the file holds now is the one offered; the list is shown 25 at a time;
--   * left for the grid the page starts at the list with nothing picked, left for a theme it keeps
--     the model's page; a model page is drawn again when the connection changes; a list read through
--     without a build asks for one; a namesake keeps its id in the bar and on the pick;
--   * a user theme whose factory needs its page is not refused; a phase whose theme is missing opens
--     Default's settings;
--   * the overrides section is paged, follows its model, clamps after resets and keeps scroll;
--     captions settle without further rebuilds, including mixed phases while armed;
--   * model page builds and wakeups stay within the instruction budget at 22, 44, 100, 250 and
--     407 settings, with three phase themes and an offline model; late resets remove the pressed
--     row's key, and prefix lookup preserves longest matches, ties and key order.
--
-- --self-test changes the page one part at a time and expects each change to fail a check; `at` beside a change
-- names the case that catches it, which is run first.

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
local BUILDER = "src/rfsuite/app/lib/dashboard_builder.lua"
local SCAN_LIB = "src/rfsuite/app/pages/settings/dashboard/lib.lua"
local MODEL_LIST = "src/rfsuite/app/pages/settings/dashboard/model_list.lua"
local MCU_A = "0123456789abcdef01234567"
local MCU_B = "fedcba9876543210fedcba98"
local MCU_C = "00112233445566778899aabb"
local MCU_D = "aabbccddeeff001122334455"
local MCU_E = "55443322110099887766ffee"
local MCU_F = "f0f1f2f3f4f5f6f7f8f9fafb"

local failures, checks = 0, 0
local cases, running, caughtBy, stopAtFailure = {}, nil, nil, false
local run, onFailure
local function case(name, fn) cases[#cases + 1] = { name = name, run = fn } end
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not selfTest then print("FAIL " .. label) end
    onFailure()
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
local function sourceChunk(path, name)
  local text = string.gsub(assert(readFile(path)), "\r\n", "\n")
  if mutation and (mutation.file or PAGE) == path then
    local first, last = string.find(text, mutation[1], 1, true)
    if first == nil or string.find(text, mutation[1], last + 1, true) ~= nil then
      error("mutation anchor not found exactly once: " .. mutation[1])
    end
    text = string.sub(text, 1, first - 1) .. mutation[2] .. string.sub(text, last + 1)
    mutation.handedOut = true
  end
  return assert(load(text, name))
end

local function pageChunk() return sourceChunk(PAGE, "@overrides/page.lua") end

-- One world: a card with the stores of A (connected), B, C, D (unreadable) and E.
local function newWorld(opts)
  opts = opts or {}
  _G.__rfsuite_config_store = nil
  Stubs.install(".")
  -- A self-test change reaches a module whoever loads it, from the first load on.
  local plainLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    local changed = mutation and mutation.file and string.match(mutation.file, "^src/rfsuite(/.+)$")
    if changed and string.sub(path, -#changed) == changed then return sourceChunk(mutation.file, "@" .. changed) end
    return plainLoad(path, mode)
  end
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  _G.fstat = function(path)
    -- The suite's own folder, which answers as long as the card does.
    if path == _G.rfsuite.paths.core then return { size = 0 } end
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
  assert(MP.saveByMcuId(MCU_E, { dashboard = opts.eDash or {}, craft = { name = opts.eName or "Echo" } }))
  assert(MP.saveByMcuId(MCU_D, { dashboard = {} }))
  local f = assert(io.open(MP.buildPath(MCU_D), "w"))
  f:write("this is not a store {")
  f:close()
  world.paths = { A = MP.buildPath(MCU_A), B = MP.buildPath(MCU_B), C = MP.buildPath(MCU_C) }
  world.reqPath = MP.reloadRequestPath(MCU_A)
  local session = _G.rfsuite.session
  session.mcu_id = MCU_A
  session.modelPreferences, session.modelPreferencesFile = MP.loadByMcuId(MCU_A, true)
  world.session = session
  _G.__rfsuite_msp_runtime_module = {
    getState = function()
      local id = session.mcu_id
      return { values = { mcuId = id }, link = { up = id ~= nil, cleaned = true, id = id }, lastConnected = id ~= nil }
    end,
    setModelPreferences = function(prefs, path) session.modelPreferences, session.modelPreferencesFile = prefs, path end,
  }
  world.radio = { dashboard = { model_overrides = not opts.radioOff, theme_preflight = "system/default",
    theme_per_phase = opts.perPhase == true } }
  _G.rfsuite.preferences = world.radio
  local realLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if string.find(path, "ui/confirm_dialog.lua", 1, true) then
      return function()
        return { show = function(o)
          if world.noDialog then return false end
          world.dialogs[#world.dialogs + 1] = o; if world.answer then o[world.answer]() end; return true
        end }
      end
    end
    return realLoad(path, mode)
  end
  world.Target = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  world.page = assert(loadfile("bin/settings_core/page_host.lua"))()(pageChunk()())
  return world
end

local function buildRaw(world, width)
  local children = {}
  world.page.build({ children = children, x = 0, y = 0, w = width or 800, h = 400, preferences = world.radio, i18n = nil, armed = world.armed == true,
    requestRebuild = function() world.rebuilds = world.rebuilds + 1 end, menu = world.menu, askUnsavedChanges = world.askHost,
    requestRebuildAtTop = function() world.tops = (world.tops or 0) + 1 end })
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

-- Ordinary feature cases use the settled model layout. The budget cases below drive each
-- build and wakeup separately, including the empty section while it is being prepared.
local function build(world, width)
  local children = buildRaw(world, width)
  if string.find(texts(children), "Different from standard", 1, true) then
    for _ = 1, 12 do
      if not string.find(texts(children), "Loading", 1, true) then break end
      local before = world.rebuilds
      world.page.wakeup()
      if world.rebuilds ~= before then children = buildRaw(world, width) end
    end
  end
  return children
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

local function readAll(world, maxPasses)
  local passes = 0
  build(world)
  while passes < (maxPasses or 50) do
    passes = passes + 1
    world.page.wakeup()
    local children = build(world)
    if not string.find(texts(children), "Reading the models on the card", 1, true) then return passes, children end
  end
  return passes, world.children
end

-- The passes until the installed themes are read and the build after them has started the list.
local function themesRead(world)
  build(world)
  local ui
  for i = 1, 200 do
    local name, value = debug.getupvalue(world.page.wakeup, i)
    if not name then break end
    if name == "ui" then ui = value end
  end
  for _ = 1, 60 do
    if not ui.themeScan then break end
    world.page.wakeup()
    build(world)
  end
  assert(ui.themes, "the theme scan never finished (instrument)")
end

-- The page built until the installed themes are read, as the host's passes do it.
local function buildReady(world)
  local children = build(world)
  for _ = 1, 60 do
    local shown = texts(children)
    -- The host's loading view, or the page's own line for a section it is still preparing.
    if not string.find(shown, "Loading", 1, true) and not string.find(shown, "app.loading", 1, true) then break end
    world.page.wakeup()
    children = build(world)
  end
  return children
end

local function req(world)
  local text = readFile(world.reqPath)
  return text and #text or 0
end

local function choice(children, title)
  for _, c in ipairs(children) do
    if c.type == "choice" and c.title == title then return c end
  end
  return nil
end

local function shownValue(c) return c and c.values[c.get()] or nil end

local function indexOf(c, label)
  for i, v in ipairs(c and c.values or {}) do if v == label then return i end end
  return nil
end

local function openModel(world, label, width)
  local _, children = readAll(world)
  local row = buttonFor(children, label)
  if not row then return nil end
  row.press()
  return build(world, width)
end

local function save(world)
  local report
  world.page.onSave({ preferences = world.radio, savePreferences = function() return true end,
    reportSave = function(r) report = r end })
  return report
end

local function stagedSettings(theme)
  local values = {}
  if theme == "grid" then
    -- Grid uses a bespoke catalogue and tile1..tile12 rather than shared phase fields.
    for i = 1, 12 do values["tile" .. i] = "voltage" end
    values.tap_frames = "off"
    values.fuel_low = "30"
    values.fuel_crit = "15"
    values.left = "gauge"
    values.left_width = "wide"
    values.status_bar = "off"
    values.tpwr = "off"
    values.size = "4x2"
    values.extra = "profiles"
    values.clock = "date_time"
  elseif theme == "rfstatus" then
    local core = _G.rfsuite.paths.core
    local FieldsForm = assert(loadScript(core .. "/app/pages/settings/dashboard/fields_form.lua", "t"))()
    local folder = core .. "/widgets/dashboard/themes/rfstatus/"
    local phases = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }
    local form = FieldsForm.new(folder, phases)
    -- Choose actual configurable text boxes across all three phases.
    local amounts = { preflight = 5, inflight = 2, postflight = 5 }
    for _, phase in ipairs({ "preflight", "inflight", "postflight" }) do
      local rows = form.rowsFor(phase, {})
      assert(#rows >= amounts[phase], phase .. " has too few selectable fields")
      for i = 1, amounts[phase] do
        local row = rows[i]
        for _, entry in ipairs(row.list) do
          if entry.id ~= row.default then values[row.key] = entry.id; break end
        end
        assert(values[row.key] ~= nil, "no alternative for " .. row.key)
      end
    end
    -- The RF Status configure module provides voltage, the shared Keys and Info Bar pages.
    values.v_min, values.v_max = 19, 26
    values.bar_buttons = "right"
    values.bar_slot1, values.bar_slot2, values.bar_slot3 = "clock", "link_bars", "battery_volts"
    values.bar_slot4, values.bar_slot5, values.bar_slot6 = "link_value", "battery_percent", "battery_icon"
    values.theme_key_page_down = "menu"
  end
  local out = {}
  for k, v in pairs(values) do out["cfg_system_" .. theme .. "_" .. k] = v end
  local n = 0
  for _ in pairs(out) do n = n + 1 end
  assert(n == 22, theme .. " staged key count " .. n)
  return out
end

local rfStatusRows = {
  "RF Status / bar_buttons = right  (theme default)",
  "RF Status / bar_slot1 = clock  (theme default)",
  "RF Status / bar_slot2 = link_bars  (theme default)",
  "RF Status / bar_slot3 = battery_volts  (theme default)",
  "RF Status / bar_slot4 = link_value  (theme default)",
  "RF Status / bar_slot5 = battery_percent  (theme default)",
  "RF Status / bar_slot6 = battery_icon  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_inflight)@: @i18n(widgets.dashboard.rpm):upper()@"
    .. " = @i18n(widgets.dashboard.fields.voltage)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_inflight)@: @i18n(widgets.dashboard.lq):upper()@"
    .. " = @i18n(widgets.dashboard.fields.voltage)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_postflight)@: @i18n(widgets.dashboard.min_voltage):upper()@"
    .. " = @i18n(widgets.dashboard.fields.max_throttle)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_postflight)@: @i18n(widgets.dashboard.min_current):upper()@"
    .. " = @i18n(widgets.dashboard.fields.max_throttle)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_postflight)@: @i18n(widgets.dashboard.max_tmcu):upper()@"
    .. " = @i18n(widgets.dashboard.fields.max_throttle)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_postflight)@: @i18n(widgets.dashboard.max_voltage):upper()@"
    .. " = @i18n(widgets.dashboard.fields.max_throttle)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_postflight)@: @i18n(widgets.dashboard.max_current):upper()@"
    .. " = @i18n(widgets.dashboard.fields.max_throttle)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_preflight)@: @i18n(widgets.dashboard.battery):upper()@"
    .. " = @i18n(widgets.dashboard.fields.voltage)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_preflight)@: @i18n(widgets.dashboard.rpm):upper()@"
    .. " = @i18n(widgets.dashboard.fields.voltage)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_preflight)@: @i18n(widgets.dashboard.lq):upper()@"
    .. " = @i18n(widgets.dashboard.fields.voltage)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_preflight)@: @i18n(widgets.dashboard.voltage):upper()@"
    .. " = @i18n(widgets.dashboard.fields.current)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.page_preflight)@: @i18n(widgets.dashboard.current):upper()@"
    .. " = @i18n(widgets.dashboard.fields.voltage)@  (theme default)",
  "RF Status / @i18n(app.pages.settings_dashboard_settings.theme_key)@ PAGE >"
    .. " = @i18n(app.pages.settings_dashboard_keys.menu)@  (theme default)",
  "RF Status / v_max = 26  (theme default)",
  "RF Status / v_min = 19  (theme default)",
}

local function sectionWorld(theme, live, width, size)
  local world = newWorld({ perPhase = true })
  LCD_W = width
  local dash = stagedSettings(theme)
  if size >= 44 then
    for k, v in pairs(stagedSettings(theme == "grid" and "rfstatus" or "grid")) do dash[k] = v end
  end
  -- Fill larger stores with the settings the bundled themes' actual forms save. Capture the
  -- values at the library boundary so this does not change either the radio or model store.
  -- What they are short of comes from a theme of the pilot's own, so that the size does not hang on
  -- how many settings the bundled ones have.
  if size > 44 then
    local core, plain = _G.rfsuite.paths.core, _G.loadScript
    local extra = {}
    local prefix
    _G.loadScript = function(path, mode)
      local chunk = plain(path, mode)
      if string.find(path, "/app/pages/settings/dashboard/lib.lua", 1, true) then
        return function()
          local lib = chunk()
          lib.setThemeConfig = function(_, _, values)
            for k, v in pairs(values) do extra[prefix .. k] = v end
          end
          return lib
        end
      end
      if string.find(path, "/app/pages/settings/dashboard/edit_target.lua", 1, true) then
        return function()
          return { current = function() return MCU_A, world.session.modelPreferences end,
            tableFor = function() return world.session.modelPreferences end, save = function() return true end }
        end
      end
      return chunk
    end
    local themes = { "@aerc", "@aerc-n", "@kevd", "@kse4", "@kse5", "@rt-rc", "@rt-rc-n", "@srb-rc",
      "deck", "default", "grid", "rfstatus", "urban" }
    for _, name in ipairs(themes) do
      local folder = core .. "/widgets/dashboard/themes/" .. name .. "/"
      local init = assert(plain(folder .. "init.lua", "t"))()
      prefix = "cfg_system_" .. string.gsub(name, "[^%w]", "_") .. "_"
      for _, page in ipairs(init.pages or { { id = "look" } }) do
        local ctx = { theme = { path = "system/" .. name, configurePath = folder .. "configure.lua" }, page = page,
          children = {}, x = 0, y = 0, w = width, h = 400, preferences = world.radio, savePreferences = function() return true end }
        local form = assert(loadScript(folder .. "configure.lua", "t"))()(ctx)
        form.build(ctx)
        form.onSave(ctx)
      end
    end
    _G.loadScript = plain
    local keys = {}
    for key in pairs(extra) do if dash[key] == nil then keys[#keys + 1] = key end end
    table.sort(keys)
    assert(#keys > 0, "no bundled settings")
    for i = #keys + 1, size - 44 do
      keys[i] = string.format("cfg_user_pilot_option_%03d", i)
      extra[keys[i]] = i
    end
    for i = 1, size - 44 do dash[keys[i]] = extra[keys[i]] end
  end
  dash.overrides, dash.model_theme_preflight = true, "system/" .. theme
  dash.model_theme_inflight, dash.model_theme_postflight = "system/grid", "system/urban"
  for _, id in ipairs({ MCU_A, MCU_B }) do
    local prefs = world.MP.loadByMcuId(id, true)
    prefs.dashboard = copy(dash)
    assert(world.MP.saveByMcuId(id, prefs))
  end
  world.session.modelPreferences = world.MP.loadByMcuId(MCU_A, true)
  local builder = sourceChunk(BUILDER, "@dashboard_builder.lua")()
  local job = builder.newThemeMenuBuild()
  for _ = 1, 100 do if job.step() then break end end
  local menuId = "settings_dashboard_overrides_page"
  world.menu = { getCurrentMenuId = function() return menuId end, menus = job.menus,
    openEntry = function(id) world.openedTheme = id; return true end }
  local _, children = readAll(world)
  local row = assert(buttonFor(children, live and "Alpha (connected)" or "Bravo"))
  row.press()
  return world, dash
end

local function modelUI(world)
  for i = 1, 200 do
    local name, value = debug.getupvalue(world.page.wakeup, i)
    if name == "ui" then return value end
    if not name then break end
  end
end

local function sectionButton(children, text)
  for _, child in ipairs(children) do
    if child.type == "button" and child.text == text then return child end
  end
end

local function sectionRows(children)
  local rows = {}
  for i, child in ipairs(children) do
    if child.type == "button" and child.text == "Reset" then rows[#rows + 1] = children[i - 1].text end
  end
  return rows
end

local function countInstructions(fn)
  local count = 0
  debug.sethook(function() count = count + 1 end, "", 1)
  local result = fn()
  debug.sethook()
  return count, result
end

-- The cases. The name is the number of the comment above, where there is one.
do
  -- 53. The same worst-case layout throughout: three different phase themes, an offline
  -- model and real bundled settings. Drive the host's rebuild requests, not a build per step.
  local growthPeak
  for _, size in ipairs({ 22, 44, 100, 250, 407 }) do
    case("53-" .. size, function()
      local width = 480
      local world, dashboard = sectionWorld("rfstatus", false, width, size)
      local allRows, peaks = {}, {}
      local children
      local tag = "offline per-phase " .. size
      local function captionCount()
        local count = 0
        for _ in pairs(modelUI(world).captions or {}) do count = count + 1 end
        return count
      end
      local function measure(path, startsWithBuild)
        local peak = peaks[path] or { build = 0, wake = 0, pass = 0, builds = 0 }
        peaks[path] = peak
        local pending = startsWithBuild
        local settled, built = false, 0
        for _ = 1, 100 do
          local buildCost = 0
          if pending then
            built = built + 1
            local before = captionCount()
            local section = modelUI(world).section
            local keys = section and section.keys
            buildCost, children = countInstructions(function() return buildRaw(world, width) end)
            peak.build, peak.builds = math.max(peak.build, buildCost), peak.builds + 1
            if not peak.fixed and (path == "open" or string.find(path, "theme return", 1, true))
              and choice(children, "Theme") then
              peak.fixed = true
              check(#sectionRows(children) == 0 and string.find(texts(children), "Loading", 1, true) ~= nil,
                tag .. " " .. path .. " loading before section ready")
            end
            local current = modelUI(world).section
            check(not current or not current.keys or current.keys == keys, tag .. " " .. path .. " key collection in build")
            check(captionCount() == before, tag .. " " .. path .. " caption loads in build")
            check(buildCost < 15000, tag .. " " .. path .. " build " .. buildCost)
          end
          local before, captions = world.rebuilds, captionCount()
          local wake = countInstructions(function() world.page.wakeup() end)
          peak.wake, peak.pass = math.max(peak.wake, wake), math.max(peak.pass, buildCost + wake)
          check(wake < 15000, tag .. " " .. path .. " wakeup " .. wake)
          check(buildCost + wake < 15000, tag .. " " .. path .. " combined pass " .. (buildCost + wake))
          check(captionCount() - captions <= 1, tag .. " " .. path .. " at most one caption set per wakeup")
          pending = world.rebuilds ~= before
          if pending then
            local requested = world.rebuilds
            local waiting = countInstructions(function() world.page.wakeup() end)
            peak.wake, peak.pass = math.max(peak.wake, waiting), math.max(peak.pass, waiting)
            check(waiting < 15000, tag .. " " .. path .. " waiting wakeup " .. waiting)
            check(world.rebuilds == requested, tag .. " " .. path .. " rebuild asked once")
          end
          local loading = children and string.find(texts(children), "Loading", 1, true)
          -- A page turn keeps the previous layout until the wakeup asks for the new one.
          if not pending and not loading and built > 0 then
            settled = true
            break
          end
        end
        check(settled, tag .. " " .. path .. " settled")
        if path == "turn" then check(built == 1, tag .. " one build per turn") end
        local before = world.rebuilds
        for _ = 1, 3 do world.page.wakeup() end
        check(world.rebuilds == before, tag .. " " .. path .. " no rebuild once settled")
      end
      local function checkPage(page, count, path)
        local first, last = (page - 1) * 5 + 1, math.min(count, page * 5)
        check(#sectionRows(children) == last - first + 1, tag .. " " .. path .. " row count page " .. page)
        check(string.find(texts(children), string.format("%d-%d / %d", first, last, count), 1, true) ~= nil,
          tag .. " " .. path .. " range page " .. page)
        check(sectionButton(children, "Reset all") ~= nil, tag .. " Reset all page " .. page)
        check((sectionButton(children, "< Back") ~= nil) == (page > 1), tag .. " Back page " .. page)
        check((sectionButton(children, "Next >") ~= nil) == (last < count), tag .. " Next page " .. page)
      end
      local function returnFromTheme(page)
        local path = "theme return " .. page
        local before = sectionRows(children)
        local theme = sectionButton(children, "RF Status")
        world.openedTheme = nil
        check(theme ~= nil, tag .. " " .. path .. " theme button")
        if theme then theme.press() end
        check(world.openedTheme ~= nil, tag .. " " .. path .. " theme opened")
        world.page.onClose({ menu = { getCurrentMenuId = function() return "settings_dashboard_model_rfstatus" end } })
        measure(path, true)
        checkPage(page, size, path)
        check(same(sectionRows(children), before), tag .. " " .. path .. " captions unchanged")
      end
      measure("open", true)
      check(shownValue(choice(children, "Theme")) == "RF Status"
        and shownValue(choice(children, "Inflight Override")) == "Grid"
        and shownValue(choice(children, "Postflight Override")) == "Urban", tag .. " three phase themes")
      for page = 1, math.ceil(size / 5) do
        checkPage(page, size, "navigation")
        for _, row in ipairs(sectionRows(children)) do allRows[#allRows + 1] = row end
        if page == 16 or page == math.ceil(size / 5) then returnFromTheme(page) end
        local nextButton = sectionButton(children, "Next >")
        if not nextButton then break end
        local section = modelUI(world).section
        local keys = section and section.keys
        local before, tops = world.rebuilds, world.tops
        nextButton.press()
        check(world.rebuilds == before and world.tops == tops, tag .. " Next waits for wakeup and keeps scroll")
        measure("turn", world.rebuilds ~= before)
        check(keys ~= nil and modelUI(world).section and modelUI(world).section.keys == keys, tag .. " Next reused keys")
      end
      check(#allRows == size, tag .. " every row drawn")
      if size == 22 then growthPeak = peaks.turn and peaks.turn.build end
      if size == 44 and growthPeak then
        check(peaks.turn and peaks.turn.build - growthPeak < 500, tag .. " 22->44 build growth")
      end
      if size == 22 then
        check(same(allRows, rfStatusRows), tag .. " RF Status row texts match the unpaged output")
      end
      local lastPage = math.ceil(size / 5)
      local reset = sectionButton(children, "Reset")
      if reset then
        local keys = {}
        for key in pairs(dashboard) do if string.sub(key, 1, 4) == "cfg_" then keys[#keys + 1] = key end end
        table.sort(keys)
        local removed = keys[(lastPage - 1) * 5 + 1]
        reset.press()
        local stored = world.MP.loadByMcuId(MCU_B, true).dashboard
        check(stored[removed] == nil, tag .. " Reset removed pressed key " .. removed)
        for _, key in ipairs(keys) do
          if key ~= removed then check(stored[key] == dashboard[key], tag .. " Reset kept " .. key) end
        end
        measure("reset", true)
        checkPage(math.ceil((size - 1) / 5), size - 1, "reset")
      else
        check(false, tag .. " Reset missing")
      end
      world.session.mcu_id, world.session.modelPreferences = nil, nil
      measure("link", false)
      checkPage(math.ceil((size - 1) / 5), size - 1, "link")
      if size == 22 then
        local _, prefs = world.Target.current()
        local changed = copy(prefs.dashboard)
        changed.cfg_system_rfstatus_v_min = nil
        prefs.dashboard = changed
        measure("reread", false)
        checkPage(4, 20, "reread")
      end
      for _, path in ipairs({ "open", "turn", "theme return 16", "theme return " .. lastPage, "reset", "link", "reread" }) do
        local peak = peaks[path]
        if peak and not selfTest then
          print(string.format("%s %s: build %d, wakeup %d, combined %d, builds %d",
            tag, path, peak.build, peak.wake, peak.pass, peak.builds))
        end
      end
    end)
  end

  case("53-armed", function()
    local world = sectionWorld("rfstatus", false, 480, 22)
    world.armed = true
    local children = build(world, 480)
    local nextButton = sectionButton(children, "Next >")
    if not nextButton then check(false, "armed: Next missing"); return end
    nextButton.press()
    children = build(world, 480)
    local rows = sectionRows(children)
    check(same(rows, { table.unpack(rfStatusRows, 6, 10) }), "armed: mixed phase captions in one build")
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds == before, "armed: no caption rebuild owed")
  end)

  -- Drive a bounded number of host passes, including a wakeup that may be stopped by EdgeTX.
  local function measureSection(world, tag, pending, allowStop)
    local children, firstBuild = world.children, nil
    local buildPeak, wakePeak, passPeak, builds = 0, 0, 0, 0
    local settled = false
    for _ = 1, 8 do
      local buildCost = 0
      if pending then
        buildCost, children = countInstructions(function() return buildRaw(world, 480) end)
        firstBuild = firstBuild or children
        buildPeak, builds = math.max(buildPeak, buildCost), builds + 1
      end
      local before = world.rebuilds
      local ok, err
      local wake = countInstructions(function() ok, err = pcall(world.page.wakeup) end)
      if not ok and (not allowStop or err ~= "CPU limit") then error(err, 0) end
      wakePeak, passPeak = math.max(wakePeak, wake), math.max(passPeak, buildCost + wake)
      pending = world.rebuilds ~= before
      if not pending and builds > 0 and not string.find(texts(children), "Loading", 1, true) then
        settled = true
        break
      end
    end
    check(settled, tag .. ": section settled within eight wakeups")
    if settled then
      local before = world.rebuilds
      for _ = 1, 3 do
        local wake = countInstructions(world.page.wakeup)
        wakePeak, passPeak = math.max(wakePeak, wake), math.max(passPeak, wake)
      end
      check(world.rebuilds == before, tag .. ": no further rebuild")
    end
    check(passPeak < 15000, tag .. ": combined pass " .. passPeak)
    if not selfTest then
      print(string.format("%s: build %d, wakeup %d, combined %d, builds %d", tag, buildPeak, wakePeak, passPeak, builds))
    end
    return children, firstBuild
  end

  case("53-caption-stop", function()
    local world = sectionWorld("rfstatus", false, 480, 22)
    local children = build(world, 480)
    local plain, stops = loadScript, 0
    _G.loadScript = function(path, mode)
      if string.find(path, "/themes/rfstatus/inflight.lua", 1, true) then
        return function() stops = stops + 1; error("CPU limit", 0) end
      end
      return plain(path, mode)
    end
    assert(sectionButton(children, "Next >")).press()
    children = measureSection(world, "caption stop", false, true)
    _G.loadScript = plain
    check(stops == 1, "caption stop: failed phase loaded once")
    local expected = { table.unpack(rfStatusRows, 6, 10) }
    expected[3] = string.gsub(expected[3], "@i18n%(widgets.dashboard.rpm%):upper%(%)@", "field_inflight_11_7")
    expected[4] = string.gsub(expected[4], "@i18n%(widgets.dashboard.lq%):upper%(%)@", "field_inflight_6_7")
    check(same(sectionRows(children), expected), "caption stop: setting keys for stopped phase, captions for other rows")
  end)

  case("53-connected-reset", function()
    local world, dashboard = sectionWorld("rfstatus", true, 480, 22)
    local children = build(world, 480)
    for _ = 1, 4 do
      assert(sectionButton(children, "Next >")).press()
      children = build(world, 480)
    end
    check(same(sectionRows(children), { rfStatusRows[21], rfStatusRows[22] }), "connected reset: last page before Reset")
    local prefs = world.session.modelPreferences
    local settings = prefs.dashboard
    assert(sectionButton(children, "Reset")).press()
    check(modelUI(world).section == nil, "connected reset: cached rows retired before the next build")
    local fresh = world.session.modelPreferences
    check(fresh ~= prefs and fresh.dashboard ~= settings, "connected reset: freshly merged store adopted")
    local stored = world.MP.loadByMcuId(MCU_A, true).dashboard
    local removed = "cfg_system_rfstatus_v_max"
    check(settings[removed] ~= nil, "connected reset: old accepted store remains intact")
    settings = fresh.dashboard
    check(settings[removed] == nil and stored[removed] == nil, "connected reset: pressed key removed in session and on card")
    for key, value in pairs(dashboard) do
      if key ~= removed and string.sub(key, 1, 4) == "cfg_" then
        check(settings[key] == value and stored[key] == value, "connected reset: kept " .. key)
      end
    end
    local loading
    children, loading = measureSection(world, "connected reset", true)
    check(same(sectionRows(children), { rfStatusRows[22] }), "connected reset: removed key absent from drawn rows")
    check(string.find(texts(loading), "Loading", 1, true) ~= nil, "connected reset: loading after Reset")
    check(sectionButton(loading, "Reset all") == nil and #sectionRows(loading) == 0, "connected reset: no Reset buttons while loading")
    check(string.find(texts(loading), "Saved", 1, true) ~= nil, "connected reset: Saved notice while loading")
  end)

  -- 51. The section page follows its model, and a reset clamps it to the remaining rows.
  case("51", function()
    local world = sectionWorld("grid", false, 480, 22)
    local children = build(world, 480)
    for _ = 1, 4 do
      local nextButton = sectionButton(children, "Next >")
      if not nextButton then check(false, "section: Next missing"); return end
      nextButton.press()
      children = build(world, 480)
    end
    sectionButton(children, "Reset").press()
    children = build(world, 480)
    -- 21 remains on the last page; remove that row too.
    sectionButton(children, "Reset").press()
    children = build(world, 480)
    check(string.find(texts(children), "16-20 / 20", 1, true) ~= nil, "section: last page clamped")
    sectionButton(children, "< Back").press()
    children = build(world, 480)
    check(string.find(texts(children), "11-15 / 20", 1, true) ~= nil, "section: Back")
    world.page.onClose({ menu = { getCurrentMenuId = function() return "settings_dashboard_model_grid" end } })
    children = buildReady(world)
    check(string.find(texts(children), "11-15 / 20", 1, true) ~= nil, "section: theme return keeps page")
    world.page.onBack({})
    check(modelUI(world).sectionPage == nil, "section: Back to list clears page")
    local _, listed = readAll(world)
    -- A stale section page must also be cleared by the next row's press.
    modelUI(world).sectionPage = 3
    buttonFor(listed, "Alpha (connected)").press()
    children = build(world, 480)
    check(string.find(texts(children), "1-5 / 22", 1, true) ~= nil, "section: another model starts on first page")
    sectionButton(children, "Next >").press()
    build(world, 480)
    world.page.onClose({})
    check(modelUI(world).sectionPage == nil, "section: closing clears page")
    children = openModel(world, "Alpha (connected)", 480)
    sectionButton(children, "Next >").press()
    children = build(world, 480)
    sectionButton(children, "Reset all").press()
    world.dialogs[#world.dialogs].onConfirm()
    local stored = world.MP.loadByMcuId(MCU_A, true).dashboard
    for key in pairs(stored) do
      check(string.sub(key, 1, 4) ~= "cfg_", "section: Reset all clears " .. key)
    end
    check(stored.model_theme_preflight == "nil", "section: Reset all clears theme")
  end)

  -- 52. Prefix lookup preserves longest matches, the first match on ties, and key order.
  case("52", function()
    newWorld()
    local lib = sourceChunk(SCAN_LIB, "@dashboard/lib.lua")()
    local themes = { { path = "system/grid" }, { path = "system/grid/sub" }, { path = "system/grid_sub" } }
    for i = 4, 80 do themes[i] = { path = "user/theme" .. i } end
    local dashboard = stagedSettings("grid")
    local n, list = countInstructions(function() return lib.listModelOverrides({}, { dashboard = dashboard }, themes) end)
    check(n < 3000, "80 themes lookup (" .. n .. " instructions)")
    check(#list == 22, "80 themes lookup returns all keys")
    dashboard.cfg_system_grid_sub_value = 1
    dashboard.cfg_system_grid_sub_ = 2
    dashboard.cfg_unknown_value = 3
    local global = { dashboard = { cfg_system_grid_sub_value = 9 } }
    local expected = {}
    for key, value in pairs(dashboard) do
      local theme, setting, best = nil, string.sub(key, 5), 0
      for _, entry in ipairs(themes) do
        local prefix = "cfg_" .. string.gsub(entry.path, "[^%w]", "_") .. "_"
        if #prefix > best and string.sub(key, 1, #prefix) == prefix then
          theme, setting, best = entry, string.sub(key, #prefix + 1), #prefix
        end
      end
      expected[#expected + 1] = { key = key, theme = theme, setting = setting, value = value, standard = global.dashboard[key] }
    end
    table.sort(expected, function(a, b) return a.key < b.key end)
    check(same(lib.listModelOverrides(global, { dashboard = dashboard }, themes), expected),
      "80 themes lookup matches longest-prefix reference")
    local page, total, keys = lib.listModelOverrides(global, { dashboard = dashboard }, themes, 6, 10)
    check(total == #expected and same(page, { table.unpack(expected, 6, 10) }), "override range and total")
    page, total = lib.listModelOverrides(global, { dashboard = dashboard }, themes, 26, 30, keys)
    check(total == #expected and same(page, { expected[21], expected[22], expected[23], expected[24], expected[25] }),
      "override range clamps to the last page")
    if not selfTest then print("80 themes lookup: " .. n) end
  end)

  -- 1. The list.
  case("1", function()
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
    check(string.find(joined, "Bravo (fedcba98)", 1, true) ~= nil and string.find(joined, "Bravo (55443322)", 1, true) ~= nil,
      "list: two models of one name told apart by their id (" .. joined .. ")")
    check(string.find(joined, "Unnamed (00112233)", 1, true) ~= nil, "list: a model without a name (" .. joined .. ")")
    check(string.find(joined, "Unreadable (aabbccdd)", 1, true) ~= nil, "list: a store that cannot be read is listed")
    check(buttonFor(children, "Unreadable (aabbccdd)") == nil, "list: and cannot be opened")
    local posB = string.find(joined, "Bravo (fedcba98)", 1, true) or 0
    local posC = string.find(joined, "Unnamed (00112233)", 1, true) or 0
    check(posB > 0 and posC > 0 and posB < posC, "list: a model with settings of its own before the rest")
    local statusB = buttonFor(children, "Bravo (fedcba98)")
    check(statusB ~= nil and statusB.text == "own theme: Grid", "list: B's status (" .. tostring(statusB and statusB.text) .. ")")
  end)
  case("1-2", function()
    local world = newWorld({ radioOff = true })
    local _, children = readAll(world)
    check(string.find(texts(children), "Switched off on the radio", 1, true) ~= nil, "list: the radio switch off is said")
  end)

  -- 2. B's page with A connected.
  case("2", function()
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
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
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
  end)

  -- 2b. A theme of the pilot's own whose settings module does not declare offlineEdit: for B (not
  -- connected) its row says it needs the model connected and opens nothing; the shipped theme's
  -- row opens its settings. The second one takes what the suite hands a theme's files
  -- (widgets/dashboard/theme_api.lua): run without it, it raises and is not judged.
  for name, source in pairs({
    ["2b"] = "local M = {}\nfunction M.build() end\nreturn M\n",
    ["2b-suite"] = "local suite = ...\nlocal M = { offlineEdit = suite.load('own.lua').offline }\nfunction M.build() end\nreturn M\n",
  }) do case(name, function()
    local world = newWorld({ bTheme = "user/older" })
    local userDir = _G.rfsuite.paths.user .. "/dashboard/older"
    _G.mkdir(_G.rfsuite.paths.user .. "/dashboard")
    _G.mkdir(userDir)
    local f = assert(io.open(userDir .. "/configure.lua", "w"))
    f:write(source)
    f:close()
    f = assert(io.open(userDir .. "/own.lua", "w"))
    f:write("return { offline = false }\n")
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
    world.page = assert(loadfile("bin/settings_core/page_host.lua"))()(pageChunk()())
    local realList = Lib.listThemes
    local _, children = readAll(world)
    buttonFor(children, "Bravo").press()
    -- The page's own copy of the library lists the themes given here.
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.getViewState, i)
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
  end) end

  -- 3. The connected model's page stays open when its link drops, through both steps the session
  -- takes: the board's id and table go at once, isConnected only after the link has been down for a
  -- while, and the host looks at the page's answer on that second step.
  case("3", function()
    local world = newWorld()
    local _, children = readAll(world)
    local row = buttonFor(children, "Alpha (connected)")
    if row then row.press() end
    children = build(world)
    check(string.find(texts(children), "Per-model settings: Alpha (connected)", 1, true) ~= nil, "A's page: the bar names A as connected")
    check(world.page.handlesDisconnect == true, "A's page: held before the link drops")
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Grid"))
    local bBefore, reqBefore = readFile(world.paths.B), req(world)
    world.session.isConnected = true
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    local asked = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > asked, "A's link drops: the page is drawn again")
    children = build(world)
    check(world.page.handlesDisconnect == true, "A's link drops, its id gone: still held")
    world.session.isConnected = false
    world.page.wakeup()
    children = build(world)
    check(world.page.handlesDisconnect == true, "A's link down for good: still held")
    local shown = texts(children)
    check(string.find(shown, "Per-model settings: Alpha", 1, true) ~= nil and string.find(shown, "(connected)", 1, true) == nil,
      "A's link down: the bar still names A, not as connected")
    check(shownValue(choice(children, "Theme")) == "Grid" and world.page.hasUnsavedChanges() == true,
      "A's link down: the unsaved theme is kept (" .. tostring(shownValue(choice(children, "Theme"))) .. ")")
    -- Saved in the gap: A's file has it, nothing else is written and no reload is asked for.
    local report = save(world)
    check(report ~= nil and report.ok == true, "A's link down: the Save reports ok (" .. tostring(report and report.message) .. ")")
    check(world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight == "system/grid", "A's link down: A's file holds the theme")
    check(readFile(world.paths.B) == bBefore and req(world) == reqBefore, "A's link down: B's file and the reload request untouched")
    -- A change made in the gap and saved after the link is back.
    children = build(world)
    themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
    world.session.isConnected = true
    world.page.wakeup()
    children = build(world)
    check(string.find(texts(children), "Per-model settings: Alpha (connected)", 1, true) ~= nil, "A's link back: the bar says connected again")
    check(shownValue(choice(children, "Theme")) == "Urban", "A's link back: the change from the gap is kept")
    report = save(world)
    check(report ~= nil and report.ok == true
      and world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight == "system/urban"
      and world.session.modelPreferences.dashboard.model_theme_preflight == "system/urban",
      "A's link back: saved into A's file and the session's table")
    check(req(world) > reqBefore, "A's link back: the Save asks the dashboard to reload")
  end)

  -- 3b. A's page with an unsaved change, A unplugged and B's board connected: the page still names
  -- and edits A, its Save goes into A's file, and neither B's file nor B's table is touched.
  case("3b", function()
    local world = newWorld()
    local children = openModel(world, "Alpha (connected)")
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Grid"))
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    world.page.wakeup()
    build(world)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    local bBefore, reqBefore = readFile(world.paths.B), req(world)
    local bTable = copy(world.session.modelPreferences)
    world.page.wakeup()
    children = build(world)
    local shown = texts(children)
    check(string.find(shown, "Per-model settings: Alpha", 1, true) ~= nil and string.find(shown, "(connected)", 1, true) == nil,
      "another board connects: the bar still names A, not as connected")
    check(world.page.handlesDisconnect == true, "another board connects: the page is still held")
    check(shownValue(choice(children, "Theme")) == "Grid", "another board connects: the unsaved theme is kept")
    local report = save(world)
    check(report ~= nil and report.ok == true, "another board connects: the Save reports ok")
    check(world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight == "system/grid", "another board connects: saved into A's file")
    check(readFile(world.paths.B) == bBefore and same(world.session.modelPreferences, bTable) and req(world) == reqBefore,
      "another board connects: B's file, B's table and the reload request untouched")
  end)

  -- 3c. The installed themes are read a few folders per pass, never all in one call, and until then
  -- the page offers no Save and one pressed writes nothing.
  case("3c", function()
    local world = newWorld()
    build(world)
    local Lib
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.getViewState, i)
      if not name then break end
      if name == "DashboardLib" then Lib = value end
    end
    local steps, most, whole, inCall = 0, 0, 0, 0
    local realList = Lib.listThemes
    Lib.listThemes = function(...) whole = whole + 1 return realList(...) end
    local scan
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.getViewState, i)
      if not name then break end
      if name == "ui" then scan = value.themeScan end
    end
    check(type(scan) == "table" and scan.themes == nil, "theme scan: the first build only starts it")
    if type(scan) == "table" then
      -- A card whose scan takes six steps: the page has to come back for every one of them.
      local step = scan.step
      scan.step = function()
        steps, inCall = steps + 1, inCall + 1
        if steps < 6 then return false end
        return step()
      end
      for _ = 1, 60 do
        inCall = 0
        local asked = world.rebuilds
        world.page.wakeup()
        if inCall > most then most = inCall end
        check((world.rebuilds > asked) == (scan.themes ~= nil), "theme scan: the build is asked for when the scan is through, and only then")
        if world.rebuilds > asked then build(world) break end
      end
      check(scan.themes ~= nil and steps == 6 and most == 1, "theme scan: one step per pass, " .. steps .. " passes, at most "
        .. most .. " in one")
    end
    check(whole == 0, "theme scan: never the whole scan in one call")
    -- The loading bar follows the scan: from nothing to full, never back, over both theme folders.
    do
      local realDir = _G.dir
      local lists = { 9, 6 }
      local asked = 0
      _G.dir = function()
        asked = asked + 1
        local n, i = lists[asked] or 0, 0
        return function() i = i + 1 return i <= n and ("none" .. i) or nil end
      end
      local ScanLib = sourceChunk(SCAN_LIB, "@dashboard/lib.lua")()
      local job = ScanLib.newThemeScan(true)
      local last, seen, back = job.progress(), {}, false
      check(last == 0, "theme scan: the bar starts empty (" .. tostring(last) .. ")")
      for _ = 1, 40 do
        local done = job.step()
        local now = job.progress()
        if now < last then back = true end
        if now > last and now < 1 then seen[#seen + 1] = now end
        last = now
        if done then break end
      end
      _G.dir = realDir
      -- Three entries: their last third must not end above the folder's own end.
      asked, lists = 0, { 3, 0 }
      _G.dir = function()
        asked = asked + 1
        local n, i = lists[asked] or 0, 0
        return function() i = i + 1 return i <= n and ("none" .. i) or nil end
      end
      local short, at, firstEnd = ScanLib.newThemeScan(true), 0, nil
      for _ = 1, 10 do
        local done = short.step()
        firstEnd = firstEnd or short.progress()
        if short.progress() < at then back = true end
        at = short.progress()
        if done then break end
      end
      _G.dir = realDir
      check(firstEnd == 0.8 and at == 1, "theme scan: a folder of three ends exactly at its own end (" .. tostring(firstEnd) .. ", "
        .. tostring(at) .. ")")
      check(not back and last == 1 and #seen >= 3, "theme scan: the bar fills step by step and ends full (" .. #seen .. " stages, "
        .. tostring(last) .. ")")
    end
    readAll(world)
    -- Into a theme's settings and back: the model's page waits for the themes again, its pick kept.
    openModel(world, "Bravo")
    world.page.onClose({ menu = { getCurrentMenuId = function() return "settings_dashboard_model_73797374656d2f67726964_page" end } })
    build(world)
    check(world.page.getHeaderActions().save == true and world.Target.picked() == MCU_B and world.page.handlesDisconnect == true,
      "theme scan: Save stands in the header before the page is built, the pick and the hold kept")
    local bBefore = readFile(world.paths.B)
    check(save(world) == nil and readFile(world.paths.B) == bBefore, "theme scan: a Save in between writes nothing")
    local children = buildReady(world)
    check(string.find(texts(children), "Per-model settings: Bravo", 1, true) ~= nil,
      "theme scan: the model's page drawn once the themes are read")
  end)

  -- 4. Values read for B, the pick changed under the page: the save is refused, A untouched.
  case("4", function()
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
  end)

  -- 4b. B's file written elsewhere after the page read it (a connect saving its battery section):
  -- the page's Save writes into the file as it is now and keeps that section.
  case("4b", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local fresh = world.MP.loadByMcuId(MCU_B, true)
    fresh.battery = fresh.battery or {}
    fresh.battery.pack1_capacity = 6000
    assert(world.MP.saveByMcuId(MCU_B, fresh))
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    save(world)
    local after = world.MP.loadByMcuId(MCU_B, true)
    check(after.dashboard.model_theme_preflight == "system/urban", "fresh file: the pick saved")
    check(after.battery and after.battery.pack1_capacity == 6000,
      "fresh file: the section written since kept (" .. tostring(after.battery and after.battery.pack1_capacity) .. ")")
  end)

  -- 5. Back with unsaved changes asks; back without goes to the list.
  case("5", function()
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
  end)
  -- 6. A single Reset keeps a theme changed on the page and not saved yet.
  case("6", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    local reset
    for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset" then reset = c break end end
    check(reset ~= nil, "single reset: offered")
    if reset then
      reset.press()
      local after = world.MP.loadByMcuId(MCU_B, true)
      local cfg = 0
      for k in pairs(after.dashboard) do if string.sub(k, 1, 4) == "cfg_" then cfg = cfg + 1 end end
      check(cfg == 1, "single reset: one setting removed from B's file (" .. cfg .. " left)")
      check(after.dashboard.model_theme_preflight == "system/grid", "single reset: B's stored theme not changed by it")
      children = build(world)
      check(shownValue(choice(children, "Theme")) == "Urban", "single reset: the theme picked on the page kept ("
        .. tostring(shownValue(choice(children, "Theme"))) .. ")")
      check(world.page.hasUnsavedChanges() == true, "single reset: the pick still unsaved")
      local report = save(world)
      check(report and report.ok == true and world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight == "system/urban",
        "single reset: the kept pick saved afterwards")
    end
  end)
  case("6-1", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local reset
    for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset" then reset = c; break end end
    assert(reset)
    local CS = _G.rfsuite.require("lib/config_store.lua")
    local store = CS.new({name = "independent", schema = world.MP.MODEL_SCHEMA})
    local fresh = store:load(world.paths.B, {recover = false})
    fresh.dashboard.cfg_system_default_link_colors = false
    assert(store:save(world.paths.B, fresh))
    local before = readFile(world.paths.B)
    reset.press()
    check(readFile(world.paths.B) == before, "single reset: newer value of the displayed key is preserved")
    check(string.find(texts(build(world)), "Save failed", 1, true) ~= nil, "single reset: conflict reported")
  end)

  -- 7. A theme's settings saved for C, which has no switch of its own and nothing stored, write its
  -- switch on; back on C's page, the header Save does not write it off again.
  case("7", function()
    local world = newWorld()
    local children = openModel(world, "Unnamed (00112233)")
    check(children ~= nil and choice(children, "Theme") == nil, "child save: C's own settings start off")
    -- What a theme's settings module does for C (dashboard/lib.lua setThemeConfig in model scope).
    local tbl = world.Target.tableFor(MCU_C)
    check(type(tbl) == "table", "child save: C's table for the theme module")
    if type(tbl) == "table" then
      tbl.dashboard = tbl.dashboard or {}
      tbl.dashboard.overrides = true
      tbl.dashboard.cfg_system_default_v_min = 20
      check(world.Target.save(MCU_C) == true, "child save: the theme module's save")
    end
    children = build(world)
    check(choice(children, "Theme") ~= nil, "child save: C's page shows its own settings on")
    check(world.page.hasUnsavedChanges() ~= true, "child save: nothing unsaved on C's page")
    save(world)
    local after = world.MP.loadByMcuId(MCU_C, true)
    check(after.dashboard.overrides == true and after.dashboard.cfg_system_default_v_min == 20,
      "child save: C's switch and setting survive the header Save (" .. tostring(after.dashboard.overrides) .. ")")
  end)

  -- 8. Only an inflight or postflight theme of its own.
  case("8", function()
    local world = newWorld({ eDash = { overrides = true, model_theme_inflight = "system/grid" } })
    local _, children = readAll(world)
    local row = buttonFor(children, "Echo")
    check(row ~= nil and row.text == "own phase themes", "phase only: E's status (" .. tostring(row and row.text) .. ")")
    local joined = texts(children)
    local posE = string.find(joined, "Echo", 1, true) or 0
    local posC = string.find(joined, "Unnamed (00112233)", 1, true) or 0
    check(posE > 0 and posC > 0 and posE < posC, "phase only: E among the models with settings of their own")
  end)
  case("8-2", function()
    local world = newWorld({ eDash = { overrides = true, model_theme_postflight = "user/gone" } })
    local _, children = readAll(world)
    local row = buttonFor(children, "Echo")
    check(row ~= nil and row.text == "theme missing", "phase only: E's missing postflight theme said (" .. tostring(row and row.text) .. ")")
  end)
  case("8-3", function()
    local world = newWorld({ eDash = { overrides = false, model_theme_inflight = "system/grid" } })
    local _, children = readAll(world)
    local row = buttonFor(children, "Echo")
    check(row ~= nil and row.text == "own settings off", "phase only: E switched off said (" .. tostring(row and row.text) .. ")")
  end)

  -- 9. Back with unsaved changes where the question cannot be shown: the page stays and says why.
  case("9", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    world.noDialog = true
    local handled = world.page.onBack({ requestRebuild = function() end })
    children = build(world)
    check(handled == true and world.Target.picked() == MCU_B, "no dialog: B's page kept")
    check(string.find(texts(children), "cannot show the confirmation", 1, true) ~= nil, "no dialog: said on the page")
    check(world.page.hasUnsavedChanges() == true, "no dialog: the change kept")
  end)

  -- 10. Another model connects while the list is shown: sorted again, connected first.
  case("10", function()
    local world = newWorld()
    local _, children = readAll(world)
    world.session.mcu_id = MCU_B
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_B, true)
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > before, "connect: the list asks to be built again")
    _, children = readAll(world)
    local first
    for _, c in ipairs(children) do if c.type == "label" then first = c.text break end end
    check(first == "Bravo (connected)", "connect: the newly connected model first (" .. tostring(first) .. ")")
  end)

  -- 10b. A model connected for the first time after the list was read: its store is read too.
  case("10b", function()
    local world = newWorld()
    readAll(world)
    assert(world.MP.saveByMcuId(MCU_F, { dashboard = {}, craft = { name = "Foxtrot" } }))
    world.session.mcu_id = MCU_F
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_F, true)
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > before, "first connect: the list asks to be built again")
    local _, children = readAll(world)
    local first
    for _, c in ipairs(children) do if c.type == "label" then first = c.text break end end
    check(first == "Foxtrot (connected)", "first connect: the new model listed first (" .. tostring(first) .. ")")
  end)

  -- 10d. The same model connected while the stores are being read, before the reading ends.
  case("10d", function()
    local world = newWorld()
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    build(world)
    world.page.wakeup()
    build(world)
    assert(world.MP.saveByMcuId(MCU_F, { dashboard = {}, craft = { name = "Foxtrot" } }))
    world.session.mcu_id = MCU_F
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_F, true)
    local _, children = readAll(world)
    local first
    for _, c in ipairs(children) do if c.type == "label" then first = c.text break end end
    check(first == "Foxtrot (connected)", "connect while reading: the new model listed first (" .. tostring(first) .. ")")
  end)

  -- 10c. A Save that fails: the change stays unsaved, and Back asks.
  case("10c", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    local realSave = world.Target.save
    world.Target.save = function() return false, "io" end
    local report = save(world)
    world.Target.save = realSave
    check(report ~= nil and report.ok ~= true, "failed save: reported")
    local _, cached = world.Target.current()
    check(cached and cached.dashboard.model_theme_preflight == "system/grid", "failed save: the offline edit target contains the stored value")
    children = build(world)
    check(world.page.hasUnsavedChanges() == true, "failed save: the change still unsaved after the rebuild")
    check(shownValue(choice(children, "Theme")) == "Urban", "failed save: the pick still shown")
    world.answer = nil
    world.page.onBack({ requestRebuild = function() end })
    check(#world.dialogs == 1, "failed save: Back asks")
    check(world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight == "system/grid", "failed save: B's file unchanged")
  end)

  -- 11. A theme that is not installed, for each model theme key.
  local TITLES = { model_theme_preflight = "Theme", model_theme_inflight = "Inflight Override",
    model_theme_postflight = "Postflight Override" }
  case("11", function()
    for _, key in ipairs({ "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }) do
      local world = newWorld({ perPhase = true })
      local bTable = world.MP.loadByMcuId(MCU_B, true)
      bTable.dashboard[key] = "user/gone"
      assert(world.MP.saveByMcuId(MCU_B, bTable))
      local children = openModel(world, "Bravo")
      local own = choice(children, TITLES[key])
      check(shownValue(own) == "gone (not installed)", key .. ": named in its select (" .. tostring(shownValue(own)) .. ")")
      -- Something else changed and saved: the missing theme stays stored.
      local other = key == "model_theme_postflight" and "Inflight Override" or "Postflight Override"
      local otherSelect = choice(children, other)
      otherSelect.set(indexOf(otherSelect, "Urban"))
      save(world)
      check(world.MP.loadByMcuId(MCU_B, true).dashboard[key] == "user/gone", key .. ": kept by a save of another select")
      -- Another theme, then its entry again: the stored path comes back and is saved.
      children = build(world)
      own = choice(children, TITLES[key])
      own.set(indexOf(own, "Urban"))
      children = build(world)
      own = choice(children, TITLES[key])
      own.set(indexOf(own, "gone (not installed)") or 1)
      save(world)
      check(world.MP.loadByMcuId(MCU_B, true).dashboard[key] == "user/gone", key .. ": restored by choosing its entry again")
      -- Another theme SAVED in its place: the entry stays for the visit and can still be picked back.
      children = build(world)
      own = choice(children, TITLES[key])
      own.set(indexOf(own, "Urban"))
      local replaced = save(world)
      check(replaced ~= nil and replaced.ok == true and world.MP.loadByMcuId(MCU_B, true).dashboard[key] == "system/urban",
        key .. ": the replacement reached the file")
      children = build(world)
      own = choice(children, TITLES[key])
      check(indexOf(own, "gone (not installed)") ~= nil, key .. ": entry still offered after a replacement was saved")
      own.set(indexOf(own, "gone (not installed)") or 1)
      save(world)
      check(world.MP.loadByMcuId(MCU_B, true).dashboard[key] == "user/gone", key .. ": picked back after a saved replacement")
      -- With the phase selects hidden, a save keeps what they hold.
      world.radio.dashboard.theme_per_phase = false
      children = build(world)
      local switchOff = choice(children, "Theme")
      if key ~= "model_theme_preflight" then
        switchOff.set(indexOf(switchOff, "Urban"))
        save(world)
        check(world.MP.loadByMcuId(MCU_B, true).dashboard[key] == "user/gone", key .. ": kept by a save with its select hidden")
      end
    end
  end)

  -- 12. The Per-Model Settings tile when no installed theme has settings.
  case("12", function()
    Stubs.install(".")
    Stubs.installTool()
    Stubs.reset()
    local realLoad = _G.loadScript
    _G.loadScript = function(path, mode)
      if string.find(path, "app/pages/settings/dashboard/lib.lua", 1, true) then
        return function()
          return {
            newThemeScan = function() return { step = function() return true end, themes = {} } end,
            getConfigurableThemes = function() return {} end,
          }
        end
      end
      return realLoad(path, mode)
    end
    local Builder = sourceChunk(BUILDER, "@dashboard_builder.lua")()
    _G.loadScript = realLoad
    local job = Builder.newThemeMenuBuild()
    local n = 0
    while not job.step() and n < 20 do n = n + 1 end
    local tile = job.entries and job.entries[1]
    check(tile ~= nil and tile.id == "dashboard_overrides", "builder: the tile is made with no theme to configure")
    check(job.menus ~= nil and tile ~= nil and job.menus[tile.menuId] ~= nil, "builder: and its menu")
  end)
  -- 14. Left for the grid, the page starts at the list next time with nothing picked; left for a
  -- theme's settings it keeps the model's page and its pick.
  case("14", function()
    local world = newWorld()
    openModel(world, "Bravo")
    world.page.onClose({ menu = { getCurrentMenuId = function() return "settings_dashboard_model_73797374656d2f67726964_page" end } })
    local children = buildReady(world)
    check(string.find(texts(children), "Per-model settings: Bravo", 1, true) ~= nil and world.Target.picked() == MCU_B,
      "left for a theme: B's page and pick kept")
    world.page.onClose({ menu = { getCurrentMenuId = function() return "settings_dashboard_settings_page" end } })
    check(world.Target.picked() == nil, "left for the grid: the pick cleared")
    local _, listed = readAll(world)
    check(string.find(texts(listed), "Per-model settings:", 1, true) == nil, "left for the grid: the next visit is the list")
  end)

  -- 15. B's page drawn while A is connected; B's own board connects: the page asks to be drawn again.
  case("15", function()
    local world = newWorld()
    openModel(world, "Bravo")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > before, "model page: drawn again when the connection changes")
  end)

  -- 16. The stores read through without a build in between: a wakeup asks for the list's build.
  case("16", function()
    local world = newWorld()
    themesRead(world)
    -- Read by wakeups alone, then put in order: the wakeup that completes the order asks for the build.
    local ui
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui = value end
    end
    local n = 0
    while ui and ui.job and not ui.job.done and n < 50 do world.page.wakeup() n = n + 1 end
    local before = world.rebuilds
    for _ = 1, 5 do world.page.wakeup() end
    check(world.rebuilds > before, "list read and ordered without a build: a wakeup asks for the build")
    local ModelList = sourceChunk(MODEL_LIST, "@model_list.lua")()
    local job = ModelList.newJob()
    job.step()
    job.read = job.total
    local ok = pcall(job.step)
    check(ok and job.done == true, "a step stopped after the last store finishes the job")
  end)

  -- 17. B's inflight theme changed in its file after the page read it; a Save of the preflight theme
  -- keeps that change.
  case("17", function()
    local world = newWorld({ perPhase = true })
    local children = openModel(world, "Bravo")
    local fresh = world.MP.loadByMcuId(MCU_B, true)
    fresh.dashboard.model_theme_inflight = "system/grid"
    assert(world.MP.saveByMcuId(MCU_B, fresh))
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    save(world)
    local after = world.MP.loadByMcuId(MCU_B, true)
    check(after.dashboard.model_theme_preflight == "system/urban" and after.dashboard.model_theme_inflight == "system/grid",
      "changed-only save: the file's newer inflight theme kept (" .. tostring(after.dashboard.model_theme_inflight) .. ")")

    world = newWorld()
    children = openModel(world, "Alpha (connected)")
    themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Grid"))
    fresh = world.MP.loadByMcuId(MCU_A, true)
    fresh.dashboard.model_theme_preflight = "system/deck"
    assert(world.MP.saveByMcuId(MCU_A, fresh))
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_A, true)
    children = build(world)
    check(shownValue(choice(children, "Theme")) == "Grid", "connected save keeps the pending choice visible")
    local report = save(world)
    after = world.MP.loadByMcuId(MCU_A, true)
    check(report and report.ok ~= true and after.dashboard.model_theme_preflight == "system/deck",
      "connected save refuses a newer value of an edited key")
  end)

  -- 18. Two models of one name: the bar and the theme's settings page name B as the list did.
  case("18", function()
    local world = newWorld({ eName = "Bravo" })
    local children = openModel(world, "Bravo (fedcba98)")
    check(string.find(texts(children), "Per-model settings: Bravo (fedcba98)", 1, true) ~= nil, "namesake: the bar keeps the id")
    local target = world.session.dashboardEditTarget
    check(type(target) == "table" and target.label == "Bravo (fedcba98)", "namesake: the pick carries the list's name")
  end)
  -- 19. A user theme whose factory needs the page it is opened for, declaring offlineEdit: its row
  -- opens it for B. A phase whose chosen theme is not installed is drawn as Default, so that phase
  -- opens Default's settings.
  case("19", function()
    local world = newWorld({ bTheme = "user/needspage", perPhase = true })
    local userDir = _G.rfsuite.paths.user .. "/dashboard/needspage"
    _G.mkdir(_G.rfsuite.paths.user .. "/dashboard")
    _G.mkdir(userDir)
    -- And one that answers by the page: offlineEdit only where it was given one.
    local askDir = _G.rfsuite.paths.user .. "/dashboard/askspage"
    _G.mkdir(askDir)
    local a = assert(io.open(askDir .. "/configure.lua", "w"))
    a:write("return function(ctx)\n  local M = { offlineEdit = ctx.page ~= nil and ctx.page.id == 'two' }\n  function M.build() end\n  return M\nend\n")
    a:close()
    local f = assert(io.open(userDir .. "/configure.lua", "w"))
    f:write("return function(ctx)\n  local id = ctx.page.id\n  local M = { offlineEdit = true }\n  function M.build() end\n  return M\nend\n")
    f:close()
    local bTable = world.MP.loadByMcuId(MCU_B, true)
    bTable.dashboard.model_theme_inflight = "user/gone"
    bTable.dashboard.model_theme_postflight = "user/askspage"
    assert(world.MP.saveByMcuId(MCU_B, bTable))
    world.page.onClose()
    local themes = {
      { id = 1, path = "system/default", name = "Default", source = "system", folder = "default",
        configurePath = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/default/configure.lua" },
      { id = 2, path = "user/needspage", name = "Needs Page", source = "user", folder = "needspage", configurePath = userDir .. "/configure.lua" },
      { id = 3, path = "user/askspage", name = "Asks Page", source = "user", folder = "askspage", configurePath = askDir .. "/configure.lua",
        pages = { { id = "one", title = "One" }, { id = "two", title = "Two" } } },
    }
    local opened = {}
    world.menu = {
      getCurrentMenuId = function() return "settings_dashboard_overrides_page" end,
      menus = { settings_dashboard_overrides_page = { pages = {
        { id = "m_default", title = "Default", themePath = "system/default" },
        { id = "m_needs", title = "Needs Page", themePath = "user/needspage" },
        { id = "m_asks", title = "Asks Page", themePath = "user/askspage" } } } },
      openEntry = function(id) opened[#opened + 1] = id return true end,
    }
    world.page = assert(loadfile("bin/settings_core/page_host.lua"))()(pageChunk()())
    local _, children = readAll(world)
    buttonFor(children, "Bravo").press()
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.getViewState, i)
      if not name then break end
      if name == "ui" then value.themes = themes end
    end
    world.Target.clear()
    children = build(world)
    local shown = texts(children)
    check(string.find(shown, "Only with this model connected", 1, true) == nil, "needs-page theme: not refused for B (" .. shown .. ")")
    for label, want in pairs({ Preflight = "m_needs", Postflight = "m_asks" }) do
      local row = buttonFor(children, label)
      if row then row.press() end
      check(row ~= nil and opened[#opened] == want, "user theme that needs its page: its settings opened for B (" .. label .. ", "
        .. tostring(opened[#opened]) .. ")")
    end
    local inflightRow = buttonFor(children, "Inflight")
    check(inflightRow ~= nil and inflightRow.text == "Default", "missing phase theme: its phase opens Default ("
      .. tostring(inflightRow and inflightRow.text) .. ")")
    if inflightRow then inflightRow.press() end
    check(opened[#opened] == "m_default", "missing phase theme: Default's settings opened (" .. tostring(opened[#opened]) .. ")")
    world.radio.dashboard.theme_per_phase = false
  end)
  -- 20. The file's missing theme changed under the page: the entry offered is the one the file holds.
  case("20", function()
    local world = newWorld({ bTheme = "user/alpha" })
    local children = openModel(world, "Bravo")
    local fresh = world.MP.loadByMcuId(MCU_B, true)
    fresh.dashboard.model_theme_preflight = "user/beta"
    assert(world.MP.saveByMcuId(MCU_B, fresh))
    -- Something else saved: the page reads the file's choice as its own.
    children = build(world)
    save(world)
    children = build(world)
    local own = choice(children, "Theme")
    check(shownValue(own) == "beta (not installed)", "missing changed in the file: the file's entry shown (" .. tostring(shownValue(own)) .. ")")
    save(world)
    check(world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight == "user/beta", "missing changed in the file: kept by a save")
  end)

  -- The other way round: the missing theme is chosen on the page, and the file's changes to another missing one.
  -- The select names the one a Save writes.
  case("20-2", function()
    local world = newWorld({ bTheme = "user/alpha" })
    local own = choice(openModel(world, "Bravo"), "Theme")
    own.set(indexOf(own, "Urban"))
    save(world)
    own = choice(build(world), "Theme")
    own.set(indexOf(own, "alpha (not installed)"))
    local fresh = world.MP.loadByMcuId(MCU_B, true)
    fresh.dashboard.model_theme_preflight = "user/beta"
    assert(world.MP.saveByMcuId(MCU_B, fresh))
    world.Target.forget()
    own = choice(build(world), "Theme")
    local shown = shownValue(own)
    save(world)
    local stored = world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight
    check(shown == "alpha (not installed)" and stored == "user/alpha",
      "missing chosen, another missing in the file: shown and stored are one (" .. tostring(shown) .. ", " .. tostring(stored) .. ")")
  end)

  -- 21. 31 stores (the five of every world and 26 more): 25 drawn, Next shows the other six, Back
  -- returns; the connected one first.
  case("21", function()
    local world = newWorld()
    for i = 1, 26 do
      assert(world.MP.saveByMcuId(string.format("%024x", 900000 + i), { dashboard = {}, craft = { name = string.format("Zulu %02d", i) } }))
    end
    local _, children = readAll(world)
    local rows = 0
    for _, c in ipairs(children) do
      if c.type == "button" and c.text ~= "Next >" and c.text ~= "< Back" then rows = rows + 1 end
      if c.type == "label" and string.sub(c.text or "", 1, 10) == "Unreadable" then rows = rows + 1 end
    end
    local labels = {}
    for _, c in ipairs(children) do if c.type == "label" then labels[#labels + 1] = c.text end end
    check(labels[1] == "Alpha (connected)", "pages: the connected model first on page 1")
    check(rows == 25 and string.find(texts(children), "1-25 / 31", 1, true) ~= nil, "pages: 25 models on page 1 (" .. rows .. ")")
    local nextBtn, backBtn
    for _, c in ipairs(children) do
      if c.type == "button" and c.text == "Next >" then nextBtn = c end
      if c.type == "button" and c.text == "< Back" then backBtn = c end
    end
    check(nextBtn ~= nil and backBtn == nil, "pages: Next on page 1, no Back")
    if nextBtn then
      nextBtn.press()
      children = build(world)
      local shown = texts(children)
      check(string.find(shown, "26-31 / 31", 1, true) ~= nil, "pages: page 2 shows 26-31 of 31 (" .. string.sub(shown, -80) .. ")")
      check(string.find(shown, "Zulu 26", 1, true) ~= nil and string.find(shown, "Zulu 01", 1, true) == nil,
        "pages: page 2 holds the last models, not the first again")
      local row26 = buttonFor(children, "Zulu 26")
      check(row26 ~= nil, "pages: Zulu 26 can be opened from page 2")
      if row26 then
        row26.press()
        build(world)
        check(world.Target.picked() == string.format("%024x", 900026), "pages: a row on page 2 opens its own model")
        world.page.onBack({ requestRebuild = function() end })
      end
      -- Back from that model: the list is read again and stays on its page.
      local _, again = readAll(world)
      children = again
      shown = texts(children)
      check(string.find(shown, "26-31 / 31", 1, true) ~= nil, "pages: back from a model on page 2 returns to page 2")
      backBtn = nil
      for _, c in ipairs(children) do if c.type == "button" and c.text == "< Back" then backBtn = c end end
      check(backBtn ~= nil, "pages: Back on page 2")
      if backBtn then backBtn.press() end
      children = build(world)
      check(string.find(texts(children), "1-25 / 31", 1, true) ~= nil, "pages: Back returns to page 1")
    end
  end)
  -- 22. B's file unreadable at a Save with an edit pending: the page still holds against A's lost link.
  case("22", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local themeSelect = choice(children, "Theme")
    themeSelect.set(indexOf(themeSelect, "Urban"))
    local good = readFile(world.paths.B)
    local f = assert(io.open(world.paths.B, "w")); f:write("not a store {"); f:close()
    save(world)
    build(world)
    check(world.page.handlesDisconnect == true, "B unreadable at a Save: the page still stays on A's lost link")
    f = assert(io.open(world.paths.B, "w")); f:write(good); f:close()
  end)

  -- 23. Two namesakes with long names on a narrow row: each keeps its id after the cut.
  case("23", function()
    local long = "Bravo with a very long craft name for a narrow screen"
    local world = newWorld({ eName = long })
    local b = world.MP.loadByMcuId(MCU_B, true)
    b.craft.name = long
    assert(world.MP.saveByMcuId(MCU_B, b))
    themesRead(world)
    for _ = 1, 30 do world.page.wakeup() end
    local children = {}
    world.page.build({ children = children, x = 0, y = 0, w = 470, h = 300, preferences = world.radio, i18n = nil,
      requestRebuild = function() world.rebuilds = world.rebuilds + 1 end, menu = world.menu })
    local shown = texts(children)
    check(string.find(shown, "(fedcba98)", 1, true) ~= nil and string.find(shown, "(55443322)", 1, true) ~= nil,
      "namesakes cut to a narrow row keep their ids (" .. string.sub(shown, 1, 160) .. ")")
  end)

  -- 24. A model listed unnamed, its name written by the connect afterwards: the list shows the name.
  case("24", function()
    local world = newWorld()
    world.session.mcu_id = MCU_C
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_C, true)
    local _, children = readAll(world)
    check(string.find(texts(children), "Unnamed (00112233) (connected)", 1, true) ~= nil, "late name: listed unnamed first")
    world.session.modelPreferences.craft = world.session.modelPreferences.craft or {}
    world.session.modelPreferences.craft.name = "Charlie"
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > before, "late name: the list asks to be drawn again")
    _, children = readAll(world)
    check(string.find(texts(children), "Charlie (connected)", 1, true) ~= nil, "late name: the name the connect wrote is shown")
  end)

  -- 25. Reset all with the switch turned off on the page and not saved: the switch stays off.
  case("25", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local toggle
    for _, c in ipairs(children) do if c.type == "toggle" then toggle = c end end
    toggle.set(false)
    world.answer = "onConfirm"
    children = build(world)
    local resetAll
    for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset all" then resetAll = c end end
    check(resetAll ~= nil, "reset all: the button is there")
    if resetAll then resetAll.press() end
    local stored = world.MP.loadByMcuId(MCU_B, true).dashboard
    check(stored.model_theme_preflight == "nil" and stored.overrides == true, "reset all: the stored theme cleared, the stored switch kept ("
      .. tostring(stored.model_theme_preflight) .. ", " .. tostring(stored.overrides) .. ")")
    check(world.page.hasUnsavedChanges() == true, "reset all: the switch turned off on the page is still unsaved")
  end)
  -- 26. Another board of the same craft name connects: the list is sorted again by the id, and the
  -- connected row is the newly connected one's.
  case("26", function()
    local world = newWorld({ eName = "Alpha" })
    readAll(world)
    world.session.mcu_id = MCU_E
    world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_E, true)
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > before, "same name, other board: the list asks to be drawn again")
    local _, children = readAll(world)
    local first
    for _, c in ipairs(children) do if c.type == "label" then first = c.text break end end
    check(first == "Alpha (55443322) (connected)", "same name, other board: its row first and marked (" .. tostring(first) .. ")")
    local shownAll = texts(children)
    local marks = select(2, string.gsub(shownAll, "%(connected%)", ""))
    check(marks == 1 and string.find(shownAll, "Alpha (01234567)", 1, true) ~= nil, "same name, other board: A listed by its id, one row marked")
  end)

  -- 27. Measuring text stopped at the instruction limit: the stop is raised on; a measurement that
  -- fails otherwise falls back and the list is drawn.
  case("27", function()
    local world = newWorld()
    readAll(world)
    local real = lcd.sizeText
    local normal = build(world)
    -- The radio raises the stop once in a call; a measurement after it would answer again.
    local raised = false
    lcd.sizeText = function(...) if not raised then raised = true error("CPU limit", 0) end return real(...) end
    local ok, err = pcall(build, world)
    check(not ok and string.find(tostring(err), "CPU limit", 1, true) ~= nil, "text measured at a stop: raised on (" .. tostring(err) .. ")")
    lcd.sizeText = function() error("no such font", 0) end
    local drawn
    ok, drawn = pcall(build, world)
    local function rowTexts(children)
      local out = {}
      for _, c in ipairs(children or {}) do
        if c.type == "button" then out[#out + 1] = c.text end
      end
      return table.concat(out, "|")
    end
    check(ok and rowTexts(drawn) == rowTexts(normal), "text measurement failing otherwise: the same rows and buttons are drawn")
    lcd.sizeText = real
  end)
  -- 28. The build that draws the list costs the same with 80 models as with 30 (a page of 25 is
  -- drawn; the order is made by the wakeups), counted with a count hook of 1.
  case("28", function()
    local function drawCost(extra)
      local world = newWorld()
      for i = 1, extra do
        assert(world.MP.saveByMcuId(string.format("%024x", 700000 + i), { dashboard = {}, craft = { name = string.format("Yank %02d", i) } }))
      end
      local _, drawn = readAll(world, 300)
      local total = 5 + extra
      check(string.find(texts(drawn), "1-25 / " .. total, 1, true) ~= nil, "list build: " .. total .. " models listed, page 1 drawn")
      local n = 0
      debug.sethook(function() n = n + 1 end, "", 1)
      build(world)
      debug.sethook()
      return n
    end
    local c30, c80 = drawCost(25), drawCost(75)
    check(c80 < c30 * 1.15, "list build: 80 models cost about what 30 do (" .. c30 .. " -> " .. c80 .. ")")
  end)
  -- 28b. A page full of rows without a button, models to be connected first and unreadable ones, costs no
  -- more than a page of buttons: each row is one measured line, not a note measured for where it wraps.
  case("28b", function()
    local world = newWorld()
    for i = 1, 40 do
      local path = world.MP.buildPath(string.format("%024x", 700000 + i))
      local f = assert(io.open(i % 2 == 0 and (string.gsub(path, "%.lua$", ".ini")) or path, "w"))
      f:write(i % 2 == 0 and string.format("[craft]\nname = Aaron with a long name %02d\n", i) or "not a store {")
      f:close()
    end
    local _, drawn = readAll(world, 300)
    local rows = 0
    for _, c in ipairs(drawn) do
      if c.type == "label" and (string.find(c.text, " - Connect once to edit", 1, true) or string.find(c.text, "Unreadable (", 1, true)) then rows = rows + 1 end
    end
    local n = 0
    debug.sethook(function() n = n + 1 end, "", 1)
    build(world)
    debug.sethook()
    check(rows >= 20 and n < 8000, "list build: " .. rows .. " rows without a button stay cheap (" .. n .. " instructions, bound 8000)")
  end)

  -- 28c. The same for a page full of rows whose label goes on a line above the button.
  case("28c", function()
    local world = newWorld()
    for i = 1, 30 do
      assert(world.MP.saveByMcuId(string.format("abababab%016X", i), { dashboard = {}, craft = { name = "A B C D E F G H" } }))
    end
    local realSize = lcd.sizeText
    lcd.sizeText = function(text) return #text * 7, 14 end
    readAll(world, 300)
    local n = 0
    debug.sethook(function() n = n + 1 end, "", 1)
    local drawn = build(world, 460)
    debug.sethook()
    lcd.sizeText = realSize
    local rows = 0
    for _, c in ipairs(drawn) do if c.type == "label" and c.w == 460 and string.find(c.text, "(abababab0", 1, true) then rows = rows + 1 end end
    check(rows >= 20 and n < 12000, "list build: " .. rows .. " rows with a line of their own stay cheap (" .. n .. " instructions, bound 12000)")
  end)

  -- 28d. Another view of the page starts at its top: the list's next part, a model, the list again, also on
  -- the answer to the leave question. The same view drawn again for a link that dropped keeps its scroll.
  case("28d", function()
    local world = newWorld()
    for i = 1, 30 do
      assert(world.MP.saveByMcuId(string.format("%024x", 650000 + i), { dashboard = {}, craft = { name = string.format("Quebec %02d", i) } }))
    end
    local _, children = readAll(world, 300)
    local function tops(act)
      local t, r = world.tops or 0, world.rebuilds
      act()
      return (world.tops or 0) - t, world.rebuilds - r
    end
    local nextPage
    for _, c in ipairs(children) do if c.type == "button" and c.text == "Next >" then nextPage = c end end
    local up, plain = tops(nextPage.press)
    check(up == 1 and plain == 0, "next part of the list: starts at its top")
    children = build(world)
    for _, c in ipairs(children) do if c.type == "button" and c.text == "< Back" then c.press() end end
    children = build(world)
    up, plain = tops(buttonFor(children, "Bravo").press)
    check(up == 1 and plain == 0, "a model from the list: starts at its top")
    local select = choice(build(world), "Theme")
    select.set(indexOf(select, "Urban"))
    up = tops(function() world.page.onBack({ requestRebuild = function() end }) end)
    check(up == 0 and #world.dialogs == 1, "Back with a change: nothing before the answer")
    up = tops(world.dialogs[1].onConfirm)
    check(up == 1, "the answer: the list starts at its top")
    readAll(world, 300)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    up, plain = tops(world.page.wakeup)
    check(up == 0 and plain == 1, "link dropped on the list: the same view, its scroll kept")
  end)

  -- 29. One wakeup puts at most ten stores in order.
  case("29", function()
    local world = newWorld()
    for i = 1, 30 do
      assert(world.MP.saveByMcuId(string.format("%024x", 600000 + i), { dashboard = {}, craft = { name = string.format("Xray %02d", i) } }))
    end
    themesRead(world)
    local ui
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui = value end
    end
    local passes = 0
    while ui and ui.job and not ui.job.done and passes < 100 do world.page.wakeup() passes = passes + 1 end
    -- Every wakeup takes at most ten more, the last one the rest; 35 stores make four passes.
    local steps, inOrder, ok = 0, 0, true
    while ui and not ui.rows and steps < 20 do
      world.page.wakeup()
      steps = steps + 1
      local now = ui.rows and #ui.rows or (ui.sort and (ui.sort.next - 1) or 0)
      if now - inOrder > 10 then ok = false end
      inOrder = now
    end
    check(ok and steps == 4 and inOrder == 35, "ordering: ten stores per wakeup (" .. steps .. " wakeups, " .. inOrder .. " in order)")
    -- A wakeup stopped after an insertion, before it moved on: the store is not listed twice.
    world.page.onClose()
    local world2 = newWorld()
    for i = 1, 20 do
      assert(world2.MP.saveByMcuId(string.format("%024x", 500000 + i), { dashboard = {}, craft = { name = string.format("Whiskey %02d", i) } }))
    end
    local ui2
    for i = 1, 200 do
      local name, value = debug.getupvalue(world2.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui2 = value end
    end
    themesRead(world2)
    assert(ui2.job and not ui2.job.done, "the reading has not started (instrument)")
    while ui2 and ui2.job and not ui2.job.done do world2.page.wakeup() end
    world2.page.wakeup()
    assert(ui2.sort and ui2.sort.next > 1, "no order under way to interrupt (instrument)")
    ui2.sort.next = ui2.sort.next - 1
    local _, again = readAll(world2)
    local seen, twice = {}, 0
    for _, row in ipairs(ui2 and ui2.rows or {}) do
      if seen[row.record.mcuId] then twice = twice + 1 end
      seen[row.record.mcuId] = true
    end
    check(ui2 ~= nil and ui2.rows ~= nil and twice == 0 and #ui2.rows == 25, "ordering resumed after a stop: every store once (" .. twice .. " twice, "
      .. tostring(ui2 and ui2.rows and #ui2.rows) .. " rows)")
    -- Two namesakes, and a pass stopped after a store's name was counted and before its row went in:
    -- the store goes in once and the namesakes still carry their ids.
    local world4 = newWorld({ eName = "Bravo" })
    for i = 1, 20 do
      assert(world4.MP.saveByMcuId(string.format("%024x", 400000 + i), { dashboard = {}, craft = { name = string.format("Victor %02d", i) } }))
    end
    local ui4
    for i = 1, 200 do
      local name, value = debug.getupvalue(world4.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui4 = value end
    end
    themesRead(world4)
    assert(ui4.job and not ui4.job.done, "the reading has not started (instrument)")
    while ui4 and ui4.job and not ui4.job.done do world4.page.wakeup() end
    world4.page.wakeup()
    assert(ui4.sort and ui4.sort.next > 1, "no order under way to interrupt (instrument)")
    if ui4 and ui4.sort then
      -- Undo the last insertion of the pass, keep its count: as if the stop came between the two.
      local lastRecord = ui4.job.records[ui4.sort.next - 1]
      for k = #ui4.sort.rows, 1, -1 do
        if ui4.sort.rows[k].record == lastRecord then table.remove(ui4.sort.rows, k) break end
      end
      ui4.sort.next = ui4.sort.next - 1
    end
    local _, listed4 = readAll(world4)
    local once = {}
    for _, row in ipairs(ui4 and ui4.rows or {}) do once[row.record.mcuId] = (once[row.record.mcuId] or 0) + 1 end
    local extra = 0
    for _, n in pairs(once) do if n > 1 then extra = extra + 1 end end
    local shown4 = texts(listed4)
    check(ui4 ~= nil and ui4.rows ~= nil and #ui4.rows == 25 and extra == 0
      and string.find(shown4, "Bravo (fedcba98)", 1, true) ~= nil and string.find(shown4, "Bravo (55443322)", 1, true) ~= nil,
      "ordering resumed between count and insert: each store once, namesakes told apart")
    check(not string.find(shown4, "Victor %d+ %("), "ordering resumed between count and insert: a store counted once, no id on a unique name")
    -- A whole pass taken again from the first store (every store of it seen twice): unique names stay
    -- without an id, the namesakes keep theirs.
    local world5 = newWorld({ eName = "Bravo" })
    for i = 1, 8 do
      assert(world5.MP.saveByMcuId(string.format("%024x", 300000 + i), { dashboard = {}, craft = { name = string.format("Uniform %02d", i) } }))
    end
    local ui5
    for i = 1, 200 do
      local name, value = debug.getupvalue(world5.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui5 = value end
    end
    themesRead(world5)
    assert(ui5.job and not ui5.job.done, "the reading has not started (instrument)")
    while ui5 and ui5.job and not ui5.job.done do world5.page.wakeup() end
    world5.page.wakeup()
    assert(ui5.sort and ui5.sort.next > 1, "no order under way to interrupt (instrument)")
    ui5.sort.next, ui5.sort.rows = 1, {}
    local _, listed5 = readAll(world5)
    local shown5 = texts(listed5)
    check(not string.find(shown5, "Uniform %d+ %(") and string.find(shown5, "Bravo (fedcba98)", 1, true) ~= nil
      and string.find(shown5, "Bravo (55443322)", 1, true) ~= nil, "a pass taken again: unique names without id, namesakes with")

    -- The order complete and its build request lost: the next wakeups still ask until it is drawn.
    local world3 = newWorld()
    local ui3
    for i = 1, 200 do
      local name, value = debug.getupvalue(world3.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui3 = value end
    end
    themesRead(world3)
    local guard = 0
    while ui3 and not ui3.rows and guard < 50 do world3.page.wakeup() guard = guard + 1 end
    check(ui3.rows ~= nil and ui3.listDrawn == false, "ordered, not drawn yet")
    local before = world3.rebuilds
    world3.page.wakeup()
    check(world3.rebuilds == before, "ordered, not drawn: the build is not asked for on every pass")
    ui3.askedFor = nil
    world3.page.wakeup()
    check(world3.rebuilds > before, "ordered, the pass stopped before it asked: the next one asks for the build")

    -- The list of themes taken over, and the build stopped before the scan was let go: the models are read.
    local world6 = newWorld()
    themesRead(world6)
    local ui6
    for i = 1, 200 do
      local name, value = debug.getupvalue(world6.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui6 = value end
    end
    ui6.job = nil
    ui6.themeScan = { themes = ui6.themes, step = function() return true end, progress = function() return 1 end }
    local _, after = readAll(world6)
    check(string.find(texts(after), "Bravo", 1, true) ~= nil, "themes taken over, stopped before the scan was let go: the list is finished")

    -- One bar on the way to the list: themes, stores and their order, never back.
    local world8 = newWorld()
    local Overlay = _G.rfsuite.require("ui/loading_overlay.lua")
    local realAppend, bar = Overlay.append, nil
    Overlay.append = function(children, opts) bar = opts return realAppend(children, opts) end
    -- A world whose overlay tells `bar` too: every world has modules of its own.
    local function barWorld()
      local world = newWorld()
      local own = _G.rfsuite.require("ui/loading_overlay.lua")
      local append = own.append
      own.append = function(children, opts) bar = opts return append(children, opts) end
      return world
    end
    build(world8)
    local ui8
    for i = 1, 200 do
      local name, value = debug.getupvalue(world8.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui8 = value end
    end
    -- A card whose theme scan takes four steps, so the themes fill a part of the bar before the stores.
    assert(ui8.themeScan and not ui8.themeScan.themes, "no theme scan under way (instrument)")
    local scan, real, left = ui8.themeScan, ui8.themeScan.step, 4
    scan.progress = function() return (4 - left) / 4 end
    scan.step = function()
      if left > 0 then left = left - 1 end
      return left == 0 and real() or false
    end
    local at, back, stages = -1, false, 0
    for _ = 1, 60 do
      if not bar then break end
      local now = bar.progress()
      if now < at then back = true end
      if now > at then stages = stages + 1 end
      at = now
      bar = nil
      world8.page.wakeup()
      build(world8)
    end
    Overlay.append = realAppend
    check(not back and stages >= 5 and at > 0.8 and at <= 1, "loading: one bar to the end, never back (" .. stages .. " stages, last " .. tostring(at) .. ")")

    -- The bar never goes back, read from the overlay that stands as well as from the next one: with
    -- an order of several passes, a model that connects unlisted on the way, and Back from a model's
    -- page while its themes are still read.
    local function stateOf(world)
      for i = 1, 200 do
        local name, value = debug.getupvalue(world.page.wakeup, i)
        if not name then return nil end
        if name == "ui" then return value end
      end
    end
    local function follow(world, seen, passes, onPass)
      for pass = 1, passes do
        bar = nil
        build(world)
        if not bar then return pass > 1 end
        local standing = bar
        local function look()
          local now = standing.progress()
          if now < seen.at then seen.back = string.format("%.3f after %.3f", now, seen.at) end
          seen.at = now
        end
        look()
        if onPass then onPass(pass) end
        world.page.wakeup()
        look()
      end
      return false
    end
    local world9 = barWorld()
    for i = 1, 20 do
      assert(world9.MP.saveByMcuId(string.format("%024x", 4096 + i), { dashboard = {}, craft = { name = "Bar " .. i } }))
    end
    local seen = { at = 0 }
    check(follow(world9, seen, 120) and not seen.back, "loading: the order of 25 models does not set the bar back (" .. tostring(seen.back) .. ")")
    check(seen.at == 1, "loading: the bar that stands when the order ends is full (" .. tostring(seen.at) .. ")")

    -- The new model connects while the stores are read, or before the last pass that orders them.
    for _, during in ipairs({ "read", "order" }) do
      local world10 = barWorld()
      for i = 1, 20 do
        assert(world10.MP.saveByMcuId(string.format("%024x", 4096 + i), { dashboard = {}, craft = { name = "Bar " .. i } }))
      end
      local ui10 = stateOf(world10)
      local connected, reread, firstJob, again = false, false, nil, 0
      seen = { at = 0 }
      local drawn = follow(world10, seen, 120, function()
        local now = ui10.job and ui10.job.records and (during == "read" or (ui10.sort and ui10.sort.next > 20))
        if now and not connected then
          firstJob, connected = ui10.job, true
          assert(world10.MP.saveByMcuId(MCU_F, { dashboard = {}, craft = { name = "Foxtrot" } }))
          world10.session.mcu_id = MCU_F
          world10.session.modelPreferences, world10.session.modelPreferencesFile = world10.MP.loadByMcuId(MCU_F, true)
        elseif firstJob and ui10.job and ui10.job ~= firstJob then
          reread = true
          if not ui10.job.done then again = math.max(again, seen.at) end
        end
      end)
      check(drawn and reread and not seen.back, "loading: stores read again for a new model do not set the bar back ("
        .. during .. ", " .. tostring(reread) .. ", " .. tostring(seen.back) .. ")")
      check(again > 0 and again < 1, "loading: nor does the bar stand full while they are (" .. during .. ", " .. tostring(again) .. ")")
    end

    local world11 = barWorld()
    openModel(world11, "Bravo")
    world11.page.onClose({ menu = { getCurrentMenuId = function() return "settings_dashboard_model_73797374656d2f67726964_page" end } })
    bar = nil
    build(world11)
    local ui11 = stateOf(world11)
    assert(bar and ui11.view == "model" and ui11.themeScan, "no model page waiting for its themes (instrument)")
    ui11.themeScan.progress = function() return 0.8 end
    seen = { at = bar.progress() }
    check(seen.at == 0.8, "loading: a model's page waits for the themes alone (" .. tostring(seen.at) .. ")")
    world11.page.onBack({ requestRebuild = function() end })
    check(follow(world11, seen, 120) and not seen.back, "loading: Back while the themes are read does not set the bar back ("
      .. tostring(seen.back) .. ")")
    -- Left while the bar is part full, the next visit starts with an empty one.
    world11.page.onClose({})
    build(world11)
    ui11.themeScan.progress = function() return 0.8 end
    local left = bar.progress()
    world11.page.onClose({})
    bar = nil
    build(world11)
    check(left > 0, "loading: the visit before was left part way (" .. tostring(left) .. ")")
    check(bar ~= nil and bar.progress() == 0, "loading: the next visit's bar starts empty (" .. tostring(bar and bar.progress()) .. ")")
    -- Armed, the host calls no wakeup: the list and a model's page are drawn by their builds alone.
    local world7 = newWorld()
    world7.armed = true
    local armedList = build(world7)
    local row = buttonFor(armedList, "Bravo")
    check(row ~= nil, "armed: the list is drawn without a wakeup")
    if row then row.press() end
    check(string.find(texts(build(world7)), "Per-model settings: Bravo", 1, true) ~= nil, "armed: the model's page is drawn without a wakeup")
  end)
  -- 30. A missing theme with a long folder name, in each of the three model theme selects, measured
  -- with the standard font's glyph widths (bin/dashboard/edgetx_font_widths.lua: the lrg set at
  -- 800x480, the std set at 480x320): the select is wider than the default, and the name is cut on
  -- a whole character with "..." before "(not installed)", keeping as much of it as fits.
  case("30", function()
    local Widths = assert(loadfile("bin/dashboard/edgetx_font_widths.lua"))()
    -- Byte by byte, as the font draws it: half a UTF-8 character draws nothing, so a cut that
    -- ends inside one always looks as if it fits and only the character check can see it.
    local function widthIn(font, text)
      text = tostring(text)
      local w, i = 0, 1
      while i <= #text do
        local b = string.byte(text, i)
        local c = string.byte(text, i + 1)
        if b < 0x80 then
          w, i = w + (font[b] or 10), i + 1
        elseif b >= 0xC2 and b < 0xE0 and c and c >= 0x80 and c < 0xC0 then
          w, i = w + (font[(b - 0xC0) * 64 + (c - 0x80)] or 10), i + 2
        else
          i = i + 1
        end
      end
      return w
    end
    local SUFFIX = "... (not installed)"
    local TITLES = { model_theme_preflight = "Theme", model_theme_inflight = "Inflight Override",
      model_theme_postflight = "Postflight Override" }
    _G.lcd = _G.lcd or {}
    for _, screen in ipairs({ { w = 780, font = Widths.lrg.STD }, { w = 470, font = Widths.std.STD } }) do
      for _, folder in ipairs({ "competition-night-contrast-v2", "aaaaa\195\188berlang-very-long-theme-name", string.rep("\195\188", 40) }) do
        for _, key in ipairs({ "model_theme_preflight", "model_theme_inflight", "model_theme_postflight" }) do
          local world = newWorld({ perPhase = true })
          local bTable = world.MP.loadByMcuId(MCU_B, true)
          bTable.dashboard[key] = "user/" .. folder
          assert(world.MP.saveByMcuId(MCU_B, bTable))
          local realSize = lcd.sizeText
          lcd.sizeText = function(text) return widthIn(screen.font, text), screen.font.line end
          local children = openModel(world, "Bravo", screen.w)
          local select = choice(children, TITLES[key])
          local label = shownValue(select)
          lcd.sizeText = realSize
          local room = (select and select.w or 0) - 36
          local tag = "long missing name at " .. screen.w .. ", " .. key .. ", " .. folder .. ": "
          check(select ~= nil and select.w > 172, tag .. "the select is wider than the default (" .. tostring(select and select.w) .. ")")
          check(type(label) == "string" and utf8.len(label) ~= nil, tag .. "whole UTF-8 characters (" .. tostring(label) .. ")")
          check(type(label) == "string" and string.sub(label, -#SUFFIX) == SUFFIX and widthIn(screen.font, label) <= room,
            tag .. "cut before (not installed) and fits (" .. tostring(label) .. ")")
          if type(label) == "string" then
            local prefix = string.sub(label, 1, #label - #SUFFIX)
            check(#prefix > 0 and string.sub(folder, 1, #prefix) == prefix, tag .. "keeps the start of the name (" .. label .. ")")
            local nextChar = string.match(string.sub(folder, #prefix + 1), "^[\0-\127\194-\244][\128-\191]*")
            check(nextChar ~= nil and widthIn(screen.font, prefix .. nextChar .. SUFFIX) > room,
              tag .. "the next character would not fit (" .. label .. ")")
          end
        end
      end
    end
  end)
  -- 31. A stop at the instruction limit while a missing theme's label is measured is raised on.
  case("31", function()
    local world = newWorld({ bTheme = "user/missing-theme" })
    local _, list = readAll(world)
    local row = buttonFor(list, "Bravo")
    check(row ~= nil, "stop at a label: Bravo listed")
    if row then
      row.press()
      local real = lcd.sizeText
      local raised = false
      lcd.sizeText = function(text, ...)
        if not raised and string.find(tostring(text), "(not installed)", 1, true) then raised = true error("CPU limit", 0) end
        return real(text, ...)
      end
      local ok, err = pcall(build, world)
      lcd.sizeText = real
      check(raised and not ok and string.find(tostring(err), "CPU limit", 1, true) ~= nil,
        "stop at a label: raised on (" .. tostring(ok) .. ", " .. tostring(err) .. ")")
    end
  end)
  -- 32. A model with only its former file, and one whose last save stopped before its rename: both
  -- listed with their names, read without a write, and opened only once their board has connected. Other
  -- callers of the store list do not get them.
  case("32", function()
    local world = newWorld()
    local OLD, CUT = "c0c1c2c3c4c5c6c7c8c9cacb", "d0d1d2d3d4d5d6d7d8d9dadb"
    local oldLua, cutLua = world.MP.buildPath(OLD), world.MP.buildPath(CUT)
    local oldIni = string.gsub(oldLua, "%.lua$", ".ini")
    local f = assert(io.open(oldIni, "w"))
    f:write("[craft]\nname = Oldie\n[dashboard]\noverrides = true\nmodel_theme_preflight = system/grid\n")
    f:close()
    assert(world.MP.saveByMcuId(CUT, { dashboard = { overrides = true, model_theme_preflight = "system/grid" }, craft = { name = "Cutoff" },
      battery = { pack1_capacity = 4200 } }))
    assert(os.rename(cutLua, cutLua .. ".tmp"))
    local ini, tmp = readFile(oldIni), readFile(cutLua .. ".tmp")
    for _, record in ipairs(world.MP.listKnownModelIds()) do
      check(record.mcuId ~= OLD and record.mcuId ~= CUT and record.unsettled == nil, "unsettled stores: not in the plain list (" .. record.mcuId .. ")")
    end
    local writes = 0
    local rawOpen, rawRename, rawDel = io.open, _G.rename, _G.del
    io.open = function(path, mode, ...)
      if type(mode) == "string" and string.find(mode, "[wa+]") then writes = writes + 1 end
      return rawOpen(path, mode, ...)
    end
    _G.rename = function(...) writes = writes + 1 return rawRename(...) end
    _G.del = function(...) writes = writes + 1 return rawDel(...) end
    local _, children = readAll(world)
    io.open, _G.rename, _G.del = rawOpen, rawRename, rawDel
    check(writes == 0 and readFile(oldIni) == ini and readFile(cutLua .. ".tmp") == tmp and not readFile(oldLua) and not readFile(cutLua),
      "unsettled stores: the list writes nothing (" .. writes .. " writes)")
    local CSmod = _G.rfsuite.require("lib/config_store.lua")
    local allowed = CSmod.migrationAllowed()
    -- Connected where the former file may not be brought across, as in the dashboard: edited while connected,
    -- to be connected first again without its board.
    CSmod.allowMigration(false)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = OLD, world.MP.loadByMcuId(OLD, true)
    _, children = readAll(world)
    check(readFile(oldLua) == nil and buttonFor(children, "Oldie (connected)") ~= nil, "Oldie: can be opened while connected from its former file")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    _, children = readAll(world)
    CSmod.allowMigration(allowed)
    for _, case in ipairs({ { "Oldie", OLD }, { "Cutoff", CUT } }) do
      local name, id = case[1], case[2]
      check(buttonFor(children, name) == nil and string.find(texts(children), name .. " - Connect once to edit", 1, true) ~= nil,
        name .. ": listed, to be connected first (" .. texts(children) .. ")")
      CSmod.allowMigration(true)
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = id, world.MP.loadByMcuId(id, true)
      CSmod.allowMigration(allowed)
      _, children = readAll(world)
      local row = buttonFor(children, name .. " (connected)")
      check(row ~= nil and row.text == "own theme: Grid", name .. ": can be opened once connected (" .. texts(children) .. ")")
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
      _, children = readAll(world)
      row = buttonFor(children, name)
      check(row ~= nil, name .. ": and stays so without its board")
      if row then
        row.press()
        local select = choice(build(world), "Theme")
        select.set(indexOf(select, "Urban"))
        local report = save(world)
        local after = world.MP.loadByMcuId(id, true)
        check(report ~= nil and report.ok == true and after.dashboard.model_theme_preflight == "system/urban"
          and after.craft.name == name and (name == "Oldie" or after.battery.pack1_capacity == 4200), name .. ": saved with the rest of its store")
        world.page.onBack({ requestRebuild = function() end })
        _, children = readAll(world)
      end
    end
  end)

  -- A radio without the dialog, and a change that is still open when a card step fails: a Save or a Reset
  -- refused at the rename, or a read refused at the Save. Back asks through the host, drops nothing before the
  -- answer, and leaves on it. Where the host cannot ask either the page stays.
  case("32-2", function()
    for _, way in ipairs({ "Save", "Reset", "read" }) do
      local tag = "no dialog, " .. way .. " refused: "
      local world = newWorld()
      local select = choice(openModel(world, "Bravo"), "Theme")
      select.set(indexOf(select, "Urban"))
      local good = readFile(world.paths.B)
      local rawRename = _G.rename
      if way == "read" then
        local f = assert(io.open(world.paths.B, "w")) f:write("not a store {") f:close()
        save(world)
      else
        _G.rename = function(from, to) if to == world.paths.B then return 1 end return rawRename(from, to) end
        if way == "Save" then save(world) else
          for _, c in ipairs(build(world)) do if c.type == "button" and c.text == "Reset" then c.press() break end end
        end
        _G.rename = rawRename
      end
      world.noDialog = true
      build(world)
      check(world.page.onBack({ requestRebuild = function() end }) == true and world.page.hasUnsavedChanges() == true, tag .. "the host cannot ask, the page stays")
      local asked = nil
      world.askHost = function(answers) asked = answers return true end
      build(world)
      check(world.page.onBack({ requestRebuild = function() end }) == true and asked ~= nil and type(asked.message) == "string"
        and world.page.hasUnsavedChanges() == true, tag .. "the host asks, nothing dropped before the answer")
      if way == "read" then
        -- The Save of that question: refused it stays here, stored it goes on to the list.
        local function saveAsked()
          world.page.onSave({ preferences = world.radio, savePreferences = function() return true end, reportSave = function() end, onSaved = asked.saved })
          local _, listed = readAll(world, 60)
          return buttonFor(listed, "Bravo")
        end
        check(saveAsked() == nil and world.page.hasUnsavedChanges() == true, tag .. "Save in the question, refused: the page stays with the change")
        local f = assert(io.open(world.paths.B, "w")) f:write(good) f:close()
        check(saveAsked() ~= nil and world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight == "system/urban", tag .. "the change can still be saved")
      elseif asked then
        asked.discard()
        local _, children = readAll(world)
        check(string.find(texts(children), "Bravo - Connect once to edit", 1, true) ~= nil, tag .. "the answer leads to the list (" .. texts(children) .. ")")
      end
    end
  end)
  -- A first save that was cut off while it was written, and no other file: to be connected first, and opened
  -- from the session's table where the connect may write nothing, as in the dashboard.
  case("32-3", function()
    local world = newWorld()
    local TORN = "e0e1e2e3e4e5e6e7e8e9eaeb"
    local f = assert(io.open(world.MP.buildPath(TORN) .. ".tmp", "w")) f:write("return { dashboard = {") f:close()
    local _, children = readAll(world)
    check(string.find(texts(children), "Unnamed (e0e1e2e3) - Connect once to edit", 1, true) ~= nil, "torn first save: to be connected first (" .. texts(children) .. ")")
    local CSmod = _G.rfsuite.require("lib/config_store.lua")
    local allowed = CSmod.migrationAllowed()
    CSmod.allowMigration(false)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = TORN, world.MP.loadByMcuId(TORN, true)
    _, children = readAll(world)
    CSmod.allowMigration(allowed)
    check(buttonFor(children, "Unnamed (e0e1e2e3) (connected)") ~= nil, "torn first save: can be opened while connected (" .. texts(children) .. ")")
  end)

  -- 33. A Reset all and a Save of B that stop at the rename: said, the only copy not touched again, the
  -- model to be connected first; the connect brings that save, and the page goes on from it.
  case("33", function()
    for _, way in ipairs({ "Reset all", "Save" }) do
      local tag = "cut off " .. way .. ": "
      local world = newWorld()
      local children = openModel(world, "Bravo")
      world.answer = "onConfirm"
      local rawRename = _G.rename
      _G.rename = function(from, to) if to == world.paths.B then return 1 end return rawRename(from, to) end
      if way == "Save" then
        local select = choice(children, "Theme")
        select.set(indexOf(select, "Urban"))
        local report = save(world)
        check(report ~= nil and report.ok ~= true, tag .. "the failure is said")
      else
        for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset all" then c.press() break end end
        check(string.find(texts(build(world)), "Save failed", 1, true) ~= nil, tag .. "the failure is said (" .. texts(world.children) .. ")")
      end
      _G.rename = rawRename
      local kept = readFile(world.paths.B .. ".tmp")
      local report = save(world)
      check(kept ~= nil and report ~= nil and report.ok ~= true and readFile(world.paths.B .. ".tmp") == kept and readFile(world.paths.B) == nil,
        tag .. "the next Save is refused and the only copy untouched")
      world.page.onBack({ requestRebuild = function() end })
      _, children = readAll(world)
      check(buttonFor(children, "Bravo") == nil and string.find(texts(children), "Bravo - Connect once to edit", 1, true) ~= nil,
        tag .. "listed, to be connected first (" .. texts(children) .. ")")
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
      _, children = readAll(world)
      buttonFor(children, "Bravo (connected)").press()
      local select = choice(build(world), "Theme")
      check(shownValue(select) == (way == "Save" and "Urban" or "Disabled"), tag .. "the connect brought it (" .. tostring(shownValue(select)) .. ")")
      select.set(indexOf(select, "Grid"))
      check(save(world).ok == true, tag .. "saved again")
      local after = world.MP.loadByMcuId(MCU_B, true)
      check(after.dashboard.model_theme_preflight == "system/grid" and after.battery.pack1_capacity == 5000
        and after.dashboard.cfg_system_default_v_min == (way == "Save" and 19 or nil), tag .. "stored as shown")
    end
  end)
  -- A save that fails before anything was replaced: the file and the table are as before, keys that were
  -- not there included, and the change is still unsaved.
  case("33-2", function()
    local world = newWorld()
    -- Without its switch written down: a Reset adds the key.
    local noSwitch = world.MP.loadByMcuId(MCU_B, true)
    noSwitch.dashboard.overrides, noSwitch.dashboard.model_override = nil, nil
    assert(world.MP.saveByMcuId(MCU_B, noSwitch))
    local children = openModel(world, "Bravo")
    check(select(2, world.Target.current()).dashboard.overrides == nil, "save refused by the card: the switch is not written down (instrument)")
    local before, fileBefore = copy(select(2, world.Target.current()).dashboard), readFile(world.paths.B)
    local realOpen = io.open
    io.open = function(path, mode) if mode == "w" and path == world.paths.B .. ".tmp" then return nil, "full" end return realOpen(path, mode) end
    local pick = choice(children, "Theme")
    pick.set(indexOf(pick, "Urban"))
    save(world)
    local row
    for _, c in ipairs(build(world)) do if c.type == "button" and c.text == "Reset" then row = row or c end end
    row.press()
    io.open = realOpen
    check(readFile(world.paths.B) == fileBefore and same(select(2, world.Target.current()).dashboard, before), "save refused by the card: file and table as before")
    build(world)
    check(world.page.hasUnsavedChanges() == true, "save refused by the card: the change is still unsaved")
  end)
  -- The same for the connected model, whose table is the session's: as it was after a Save and after a
  -- Reset that failed, at the first step or at the rename, and the next Save stores what the page shows.
  case("33-3", function()
    for _, step in ipairs({ "open", "rename" }) do
      local tag = "connected, " .. step .. " refused: "
      local world = newWorld()
      local a = world.session.modelPreferences
      a.dashboard.cfg_system_default_v_min, a.dashboard.overrides, a.dashboard.model_override = 19, nil, nil
      assert(world.MP.saveByMcuId(MCU_A, a))
      local before = copy(a.dashboard)
      local children = openModel(world, "Alpha (connected)")
      local realOpen, rawRename = io.open, _G.rename
      local name = string.match(world.paths.A, "[^/]+$")
      local function refuse()
        if step == "open" then
          io.open = function(path, mode) if mode == "w" and string.find(path, name, 1, true) then return nil, "full" end return realOpen(path, mode) end
        else
          _G.rename = function(from, to) if string.sub(to, -#name) == name then return 1 end return rawRename(from, to) end
        end
      end
      local function allow() io.open, _G.rename = realOpen, rawRename end
      local pick = choice(children, "Theme")
      pick.set(indexOf(pick, "Grid"))
      refuse()
      local report = save(world)
      allow()
      check(report ~= nil and report.ok ~= true and same(a.dashboard, before), tag .. "Save: the session's table is as before")
      children = build(world)
      check(world.page.hasUnsavedChanges() == true and shownValue(choice(children, "Theme")) == "Grid", tag .. "Save: the change stays on the page, unsaved")
      local row
      for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset" then row = row or c end end
      refuse()
      if row then row.press() end
      allow()
      check(row ~= nil and same(a.dashboard, before), tag .. "Reset: the session's table is as before")
      check(string.find(texts(build(world)), "Save failed", 1, true) ~= nil, tag .. "Reset: the failure is said")
      check(save(world).ok == true, tag .. "the next Save goes through")
      check(string.find(texts(build(world)), "Save failed", 1, true) == nil, tag .. "the next Save: the failed Reset's line is gone")
      local after = world.MP.loadByMcuId(MCU_A, true).dashboard
      check(after.model_theme_preflight == "system/grid" and after.cfg_system_default_v_min == 19, tag .. "what the page shows is stored")
    end
  end)
  case("33-3 rollback new keys", function()
    local world = newWorld()
    local prefs = world.session.modelPreferences
    prefs.dashboard.cfg_system_default_v_min = 19
    prefs.dashboard.overrides, prefs.dashboard.model_override = nil, nil
    assert(world.MP.saveByMcuId(MCU_A, prefs))
    local before = copy(prefs.dashboard)
    local children = openModel(world, "Alpha (connected)")
    local toggle
    for _, child in ipairs(children) do if child.type == "toggle" then toggle = child end end
    assert(toggle, "model override switch missing")
    toggle.set(false)
    local realSave = world.Target.saveChanges
    world.Target.saveChanges = function() return false, "io" end
    local report = save(world)
    world.Target.saveChanges = realSave
    check(report and report.ok ~= true, "new override keys: save refused")
    check(same(prefs.dashboard, before), "new override keys: refused save restores absence in session")
    check(world.MP.loadByMcuId(MCU_A, true).dashboard.overrides == nil,
      "new override keys: refused save preserves absence on card")
  end)
  -- The reading of the stores: a cut off save that a connect finished since the listing, a model listed
  -- as unreadable that connects, and a store whose read is stopped every time.
  case("33-4", function()
    local world = newWorld()
    assert(os.rename(world.paths.B, world.paths.B .. ".tmp"))
    local uiR
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.wakeup, i)
      if not name then break end
      if name == "ui" then uiR = value end
    end
    themesRead(world)
    while not uiR.job.records do world.page.wakeup() end
    assert(os.rename(world.paths.B .. ".tmp", world.paths.B))
    local _, children = readAll(world)
    check(buttonFor(children, "Bravo") ~= nil, "finished since the listing: B is read under its own name")

    local good = readFile(world.paths.C)
    local f = assert(io.open(world.MP.buildPath(MCU_D), "w")) f:write(good) f:close()
    check(string.find(texts(children), "Unreadable (aabbccdd)", 1, true) ~= nil, "unreadable, then connected: listed as unreadable first")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_D, world.MP.loadByMcuId(MCU_D, true)
    _, children = readAll(world)
    check(buttonFor(children, "Unnamed (aabbccdd) (connected)") ~= nil, "unreadable, then connected: read again (" .. texts(children) .. ")")
    -- The same model: connected and unreadable, unplugged, its file repaired, connected again.
    local d = world.session.modelPreferences
    f = assert(io.open(world.MP.buildPath(MCU_D), "w")) f:write("not a store {") f:close()
    world.page.onClose()
    _, children = readAll(world)
    check(buttonFor(children, "Unnamed (aabbccdd) (connected)") ~= nil, "unreadable while connected: opened on what its session has")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    readAll(world)
    f = assert(io.open(world.MP.buildPath(MCU_D), "w")) f:write(good) f:close()
    world.session.mcu_id, world.session.modelPreferences = MCU_D, d
    _, children = readAll(world)
    check(buttonFor(children, "Unnamed (aabbccdd) (connected)") ~= nil, "unreadable, unplugged and connected again: read again (" .. texts(children) .. ")")
  end)
  -- Connected and gone again after it was read and before the others were.
  case("33-5", function()
    local w2 = newWorld()
    assert(os.rename(w2.paths.B, w2.paths.B .. ".tmp"))
    themesRead(w2)
    local ui2
    for i = 1, 200 do
      local name, value = debug.getupvalue(w2.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui2 = value end
    end
    local function marked()
      for _, r in ipairs(ui2.job.records or {}) do if r.mcuId == MCU_B and r.connectFirst then return true end end
      return false
    end
    for _ = 1, 20 do if marked() then break end w2.page.wakeup() end
    local early = marked() and not ui2.job.done
    assert(os.rename(w2.paths.B .. ".tmp", w2.paths.B))
    local _, list = readAll(w2)
    check(early and buttonFor(list, "Bravo") ~= nil, "connected and gone while the others are read: can be opened (" .. texts(list) .. ")")
  end)
  case("33-6", function()
    local world = newWorld()
    local f = assert(io.open(world.paths.B, "w")) f:write("local t = {} t['CPU limit']() return t") f:close()
    themesRead(world)
    local stops = 0
    for _ = 1, 60 do
      if not pcall(world.page.wakeup) then stops = stops + 1 end
      build(world)
    end
    local shown = texts(world.children)
    check(stops == 5 and string.find(shown, "Unreadable (fedcba98)", 1, true) ~= nil and string.find(shown, "Echo", 1, true) ~= nil,
      "a store that stops every read: listed as unreadable after " .. stops .. " stops, the rest listed (" .. shown .. ")")
  end)
  -- The same with a former file: it is listed without its name, to be connected first.
  case("33-7", function()
    local world = newWorld()
    local OLD = "c0c1c2c3c4c5c6c7c8c9cacb"
    local f = assert(io.open((string.gsub(world.MP.buildPath(OLD), "%.lua$", ".ini")), "w"))
    f:write("[craft]\nname = Oldie\n[dashboard]\noverrides = true\n") f:close()
    themesRead(world)
    local realMatch, stops = string.gmatch, 0
    string.gmatch = function(text, ...)
      if string.find(text, "name = Oldie", 1, true) then error("CPU limit", 0) end
      return realMatch(text, ...)
    end
    for _ = 1, 60 do
      if not pcall(world.page.wakeup) then stops = stops + 1 end
      build(world)
    end
    string.gmatch = realMatch
    check(stops == 5 and string.find(texts(world.children), "Unnamed (c0c1c2c3) - Connect once to edit", 1, true) ~= nil,
      "a former file that stops every read: to be connected first, after " .. stops .. " stops (" .. texts(world.children) .. ")")
  end)
  -- The card refuses the first opening of a former file: it is listed with its name all the same.
  case("33-9", function()
    local world = newWorld()
    local OLD = "c0c1c2c3c4c5c6c7c8c9cacb"
    local f = assert(io.open((string.gsub(world.MP.buildPath(OLD), "%.lua$", ".ini")), "w"))
    f:write("[craft]\nname = Oldie\n[dashboard]\noverrides = true\n") f:close()
    themesRead(world)
    local plainOpen, plainWhich, refused = io.open, nil, 0
    local Store = _G.rfsuite.require("lib/config_store.lua")
    plainWhich = Store.whichFile
    Store.whichFile = function(path)
      if not string.find(path, OLD, 1, true) or refused > 0 then return plainWhich(path) end
      io.open = function(p, mode)
        if string.find(p, OLD .. ".ini", 1, true) and refused == 0 then refused = 1 return nil end
        return plainOpen(p, mode)
      end
      local form, text = plainWhich(path)
      io.open = plainOpen
      return form, text
    end
    local _, children = readAll(world)
    Store.whichFile = plainWhich
    check(refused == 1 and string.find(texts(children), "Oldie", 1, true) ~= nil,
      "a former file refused once: listed with its name (" .. texts(children) .. ")")
  end)
  -- B's store under its temporary name at the first read, then under its own, and the read of that is stopped:
  -- the row stays one to be connected first until a read has answered. A read that never ends ends the list.
  for _, stopsAt in ipairs({ 2, 1000 }) do
    case("33-10 " .. stopsAt, function()
      local world = newWorld()
      themesRead(world)
      local text = readFile(world.paths.B)
      assert(os.rename(world.paths.B, world.paths.B .. ".tmp"))
      local ui
      for i = 1, 200 do
        local name, value = debug.getupvalue(world.page.wakeup, i)
        if not name then break end
        if name == "ui" then ui = value end
      end
      for _ = 1, 30 do
        if ui.job and ui.job.records and ui.job.read >= ui.job.total then break end
        world.page.wakeup()
        build(world)
      end
      local record
      for _, r in ipairs(ui.job and ui.job.records or {}) do if r.mcuId == MCU_B then record = r end end
      check(record ~= nil and record.connectFirst == true and ui.job.done ~= true, "promoted during the list: to be connected first (instrument)")
      if not record then return end
      assert(os.rename(world.paths.B .. ".tmp", world.paths.B))
      local plainLoad, stops, open = _G.load, 0, false
      _G.load = function(src, ...)
        if src == text and stops < stopsAt then return function() stops = stops + 1 error("CPU limit", 0) end end
        return plainLoad(src, ...)
      end
      local passes = 0
      while not ui.job.done and passes < 60 do
        passes = passes + 1
        local ok = pcall(world.page.wakeup)
        if not ok and not record.connectFirst and not record.error then open = true end
      end
      _G.load = plainLoad
      check(not open, "promoted during the list, its read stopped: never offered before it was read")
      local _, children = readAll(world)
      if stopsAt == 2 then
        check(stops == 2 and buttonFor(children, "Bravo") ~= nil, "promoted during the list, its read stopped twice: then it can be opened (" .. stops .. ")")
      else
        check(passes < 60 and buttonFor(children, "Bravo") == nil and stops <= 6, "promoted during the list, its read always stopped: the list ends, the row not offered (" .. stops .. ")")
      end
    end)
  end
  -- The second read of a row finds its file broken, and the stop comes as the row is told so: it is not offered.
  case("33-11", function()
    local world = newWorld()
    themesRead(world)
    assert(os.rename(world.paths.B, world.paths.B .. ".tmp"))
    local ui
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui = value end
    end
    for _ = 1, 30 do
      if ui.job and ui.job.records and ui.job.read >= ui.job.total then break end
      world.page.wakeup()
      build(world)
    end
    local record
    for _, r in ipairs(ui.job and ui.job.records or {}) do if r.mcuId == MCU_B then record = r end end
    check(record ~= nil and record.connectFirst == true and record.error == nil, "broken at its second read: to be connected first (instrument)")
    if not record then return end
    assert(os.remove(world.paths.B .. ".tmp"))
    local f = assert(io.open(world.paths.B, "w")) f:write("not a store {") f:close()
    local stops = 0
    setmetatable(record, { __newindex = function(t, k, v)
      if k == "error" and stops == 0 then stops = 1 error("CPU limit", 0) end
      rawset(t, k, v)
    end })
    for _ = 1, 10 do
      if stops > 0 then break end
      pcall(world.page.wakeup)
    end
    check(stops == 1 and (record.connectFirst == true or record.error ~= nil), "broken at its second read, stopped as it is told: the row is not offered")
    setmetatable(record, nil)
  end)
  -- A press and a build stopped part way: the list stays, and the pick gets its name on the next build.
  case("33-8", function()
    local world = newWorld({ eName = "Bravo" })
    local _, children = readAll(world)
    local uiP
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.wakeup, i)
      if not name then break end
      if name == "ui" then uiP = value end
    end
    local press = buttonFor(children, "Bravo (fedcba98)").press
    setmetatable(uiP, { __newindex = function(_, k) if k == "recordName" then error("CPU limit", 0) end end })
    check(not pcall(press) and uiP.view == "list", "a press stopped part way: the list stays open")
    setmetatable(uiP, nil)
    press()
    build(world)
    world.session.dashboardEditTarget.label = nil
    build(world)
    check(world.session.dashboardEditTarget.label == "Bravo (fedcba98)", "a build stopped before the pick had its name: the next one gives it")
  end)

  -- 34. B's file cannot be read at the Save and can again: the first says so, the second saves the change.
  case("34", function()
    local world = newWorld()
    local select = choice(openModel(world, "Bravo"), "Theme")
    select.set(indexOf(select, "Urban"))
    local good = readFile(world.paths.B)
    local function put(text) local f = assert(io.open(world.paths.B, "w")) f:write(text) f:close() end
    put("not a store {")
    local report = save(world)
    check(report ~= nil and report.ok ~= true and report.message == "This model's settings cannot be read now.",
      "read failed at the Save: said (" .. tostring(report and report.message) .. ")")
    build(world)
    put(good)
    report = save(world)
    local after = world.MP.loadByMcuId(MCU_B, true)
    check(report ~= nil and report.ok == true and after.dashboard.model_theme_preflight == "system/urban", "read works again: the change is saved ("
      .. tostring(after.dashboard.model_theme_preflight) .. ")")
  end)

  -- 35. Namesakes whose ids start with the same eight characters, and two files that cannot be read
  -- with one start: the whole id tells them apart, also for the unnamed model that shares the start. A
  -- namesake with another start keeps the short form, a name of its own shows no id.
  case("35", function()
    local START = "fedcba98"
    local B2, C2, D2, E2 = START .. "0000000000000001", START .. "0000000000000002", "aabbccdd0000000000000003", START .. "0000000000000004"
    local world = newWorld({ eName = "Bravo" })
    assert(world.MP.saveByMcuId(B2, { dashboard = {}, craft = { name = "Bravo" } }))
    assert(world.MP.saveByMcuId(C2, { dashboard = {} }))
    assert(world.MP.saveByMcuId(E2, { dashboard = {}, craft = { name = "Zulu" } }))
    local f = assert(io.open(world.MP.buildPath(D2), "w")); f:write("not a store {"); f:close()
    local _, children = readAll(world)
    local shown = " | " .. texts(children) .. " | "
    for _, label in ipairs({ "Bravo (" .. MCU_B .. ")", "Bravo (" .. B2 .. ")", "Bravo (55443322)", "Unnamed (" .. C2 .. ")",
      "Unnamed (00112233)", "Zulu", "Unreadable (" .. MCU_D .. ")", "Unreadable (" .. D2 .. ")" }) do
      check(string.find(shown, " | " .. label .. " | ", 1, true) ~= nil, "one start of the id: " .. label .. " listed (" .. shown .. ")")
    end
    local row = buttonFor(children, "Bravo (" .. B2 .. ")")
    if row then row.press() end
    children = build(world)
    check(world.Target.picked() == B2, "one start of the id: the row opens its own model")
    check(string.find(texts(children), "Per-model settings: Bravo (" .. B2 .. ")", 1, true) ~= nil, "one start of the id: the bar shows the whole id")
    world.page.onBack({ requestRebuild = function() end })
    -- On a narrow screen the whole id does not fit beside the button: the label has a line of its own.
    local realSize = lcd.sizeText
    lcd.sizeText = function(text) return #text * 8, 14 end
    for _ = 1, 60 do world.page.wakeup(); build(world, 460) end
    children = build(world, 460)
    local at
    for i, c in ipairs(children) do
      if c.type == "label" and c.text == "Bravo (" .. B2 .. ")" then at = i end
      if c.type == "label" and string.find(c.text, "Bravo", 1, true) then
        check(lcd.sizeText(c.text, SMLSIZE) <= c.w, "narrow row: no label wider than its place (" .. c.text .. ")")
      end
    end
    check(at ~= nil and children[at].w == 460, "narrow row: the label with the whole id has the whole width")
    local button = at and children[at + 2]
    check(button ~= nil and button.type == "button" and button.y > children[at].y, "narrow row: its button is below it")
    if button and button.press then button.press() end
    build(world, 460)
    check(world.Target.picked() == B2, "narrow row: the button opens that model")
    lcd.sizeText = realSize
  end)

  -- 36. A long name in the bar of a narrow page: the name is cut, the id and the mark stay.
  case("36", function()
    local long = "Bravo with a very long craft name for a narrow screen"
    local world = newWorld({ eName = long })
    local b = world.MP.loadByMcuId(MCU_B, true)
    b.craft.name = long
    assert(world.MP.saveByMcuId(MCU_B, b))
    world.session.mcu_id, world.session.modelPreferences = MCU_B, b
    local _, children = readAll(world)
    local row = buttonFor(children, long .. " (fedcba98) (connected)")
    check(row ~= nil, "long name: B's row found")
    if row then row.press() end
    children = build(world, 460)
    local bar
    for _, c in ipairs(children) do
      if c.type == "label" and string.find(c.text, "Per-model settings: ", 1, true) then bar = c end
    end
    check(bar ~= nil and string.find(bar.text, "... (fedcba98) (connected)", 1, true) ~= nil and lcd.sizeText(bar.text, SMLSIZE) <= bar.w,
      "long name: the bar keeps the id and the mark (" .. tostring(bar and bar.text) .. ")")
    local target = world.session.dashboardEditTarget
    check(type(target) == "table" and string.find(target.label, "... (fedcba98)", 1, true) ~= nil, "long name: the pick's name keeps the id")
  end)

  -- 38. The rows in the small font's glyph widths at 780 and 460 wide, with a name of the sixteen
  -- characters a flight controller holds, a namesake, an unnamed and the connected model: no label is
  -- wider than its place, every id and mark is whole, and only a row that has no room takes two lines.
  case("38", function()
    local Widths = dofile("bin/dashboard/edgetx_font_widths.lua")
    local name = "Goblin 700 Sport"
    local function rowWidth(font, text)
      local w = 0
      for i = 1, #text do w = w + font[string.byte(text, i)] end
      return w
    end
    for _, screen in ipairs({ { w = 780, font = Widths.lrg.XS, own = 0 }, { w = 460, font = Widths.std.XS, own = 0 } }) do
      local world = newWorld({ eName = name })
      local a = world.session.modelPreferences
      a.craft.name = name
      assert(world.MP.saveByMcuId(MCU_A, a))
      local realSize = lcd.sizeText
      lcd.sizeText = function(text) return rowWidth(screen.font, text), screen.font.line end
      readAll(world)
      local children = build(world, screen.w)
      lcd.sizeText = realSize
      local tag, own, shown = "rows at " .. screen.w .. ": ", 0, texts(children)
      for i, c in ipairs(children) do
        if c.type == "label" then
          check(rowWidth(screen.font, c.text) <= c.w, tag .. "fits (" .. c.text .. ")")
          local after = children[i + 1]
          if c.w == screen.w and after and after.type == "label" and after.text == "" then own = own + 1 end
        end
      end
      for _, part in ipairs({ " (01234567) (connected)", " (55443322)", "Unnamed (00112233)", "Bravo" }) do
        check(string.find(shown, part, 1, true) ~= nil, tag .. part .. " whole (" .. shown .. ")")
      end
      check(own == screen.own, tag .. own .. " row(s) with a line of their own, expected " .. screen.own)
    end
  end)

  -- 37. The list through a lost link and back: held before its first build, while the stores are read
  -- and once drawn, A listed without its mark in the gap, on top again after it; held again after Back.
  case("37", function()
    local world = newWorld()
    check(world.page.handlesDisconnect == true, "list: held before its first build")
    build(world)
    check(world.page.handlesDisconnect == true, "list: held while it reads")
    local _, children = readAll(world)
    check(world.page.handlesDisconnect == true, "list: held once drawn")
    local a = world.session.modelPreferences
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    local before = world.rebuilds
    world.page.wakeup()
    check(world.rebuilds > before, "list: drawn again when the link drops")
    _, children = readAll(world)
    check(world.page.handlesDisconnect == true, "list: held in the gap")
    check(string.find(texts(children), "(connected)", 1, true) == nil and buttonFor(children, "Alpha") ~= nil, "list: A listed without the mark in the gap")
    world.session.mcu_id, world.session.modelPreferences = MCU_A, a
    _, children = readAll(world)
    check(children[1].text == "Alpha (connected)", "list: A on top again after the gap (" .. tostring(children[1].text) .. ")")
    buttonFor(children, "Bravo").press()
    build(world)
    world.page.onBack({ requestRebuild = function() end })
    check(world.page.handlesDisconnect == true, "list: held after Back from a model's page")
  end)

  -- 39. Files beside the stores whose names are no board id: a copy of the radio's settings, the radio's
  -- settings in another spelling, a short name. None is listed, so none can be opened and written over.
  case("39", function()
    local world = newWorld()
    local root = string.match(world.paths.A, "^(.*)/[^/]+$")
    local others = { "preferences_backup.lua", "Preferences.lua", "model-7.lua", "0123456789abcdef.lua",
      "0123456789abcdef01234567_old.lua", "preferences_backup_12345.lua", "preferences_backup.lua.tmp", "BEEF.ini" }
    local text = 'return { general = { language = "de" } }\n-- generation 1\n'
    for _, name in ipairs(others) do
      local f = assert(io.open(root .. "/" .. name, "w"))
      f:write(text)
      f:close()
    end
    local _, children = readAll(world)
    local rows = 0
    for _, c in ipairs(children) do if c.type == "button" then rows = rows + 1 end end
    check(rows == 4 and #world.MP.listKnownModelIds(true) == 5, "no board id: the four readable models are the only rows to open ("
      .. rows .. ", " .. #world.MP.listKnownModelIds(true) .. " listed: " .. texts(children) .. ")")
    -- Control: the files are there and the plain listing, which nothing is edited through, names one.
    local named = false
    for _, record in ipairs(world.MP.listKnownModelIds()) do named = named or record.mcuId == "preferences_backup" end
    check(named, "no board id: the plain listing names the copy (control)")
    for _, name in ipairs(others) do check(readFile(root .. "/" .. name) == text, "no board id: " .. name .. " is as it was") end
  end)

  -- 40. B edited without its board, then its board connects and the session's read of its file fails: the
  -- session holds the declared defaults. The page goes on with B's own file, and its Save keeps everything
  -- else that file holds.
  for _, how in ipairs({ "stopped", "refused" }) do
    case("40-" .. how, function()
      local world = newWorld()
      local CS = _G.rfsuite.require("lib/config_store.lua")
      CS.allowMigration(false)
      local children = openModel(world, "Bravo")
      local select = choice(children, "Theme")
      select.set(indexOf(select, "Urban"))
      local before, reqBefore = readFile(world.paths.B), req(world)
      local prefs
      if how == "stopped" then
        -- The instruction limit inside the file's own chunk, which the store runs under a pcall.
        local load = _G.load
        _G.load = function(text, name, ...)
          if name == "=model preferences" then return function() error("CPU limit", 0) end end
          return load(text, name, ...)
        end
        prefs = world.MP.loadByMcuId(MCU_B, true)
        _G.load = load
      else
        -- The card refuses to open the file; its directory entry is there.
        local open, stat = io.open, _G.fstat
        io.open = function(path, mode)
          if string.find(path, MCU_B, 1, true) then return nil end
          return open(path, mode)
        end
        _G.fstat = function(path)
          if path == world.paths.B then return { size = #before } end
          return stat(path)
        end
        prefs = world.MP.loadByMcuId(MCU_B, true)
        io.open, _G.fstat = open, stat
      end
      check(type(prefs) == "table" and (prefs.battery or {}).pack1_capacity == nil and readFile(world.paths.B) == before,
        how .. ": the session gets the defaults, the file is as it was (instrument)")
      world.session.mcu_id, world.session.modelPreferences = MCU_B, prefs
      world.page.wakeup()
      children = build(world)
      local shown = texts(children)
      check(string.find(shown, "Per-model settings: Bravo", 1, true) ~= nil and string.find(shown, "(connected)", 1, true) == nil,
        how .. ": the bar names B without the connected mark (" .. string.sub(shown, 1, 80) .. ")")
      check(shownValue(choice(children, "Theme")) == "Urban", how .. ": the unsaved theme is kept")
      local asked = world.rebuilds
      for _ = 1, 3 do world.page.wakeup() end
      check(world.rebuilds == asked, how .. ": the page does not go on asking for a build")
      local report = save(world)
      local stored = world.MP.loadByMcuId(MCU_B, true)
      check(report ~= nil and report.ok == true and stored.dashboard.model_theme_preflight == "system/urban",
        how .. ": the Save stores the theme (" .. tostring(report and report.message) .. ")")
      check((stored.battery or {}).pack1_capacity == 5000 and stored.dashboard.cfg_system_default_v_min == 19
        and stored.craft.name == "Bravo", how .. ": and keeps the battery, the theme's settings and the name")
      check(req(world) ~= reqBefore, how .. ": the dashboard is asked to read B's file")
      -- Read by the dashboard for that request, the session has B's store, and the page follows.
      world.session.modelPreferences, world.session.modelPreferencesFile = world.MP.loadByMcuId(MCU_B, true)
      world.page.wakeup()
      children = build(world)
      check(string.find(texts(children), "Per-model settings: Bravo (connected)", 1, true) ~= nil, how .. ": read again, B is shown connected")
      CS.allowMigration(true)
    end)
  end

  -- 41. A board without a file on the card, connected where the connect may not write one: it is listed,
  -- can be opened, and its Save makes the file. Gone without a Save, it is named and cannot be opened.
  for _, card in ipairs({ "empty", "five" }) do
    case("41-" .. card, function()
      local world = newWorld()
      local CS = _G.rfsuite.require("lib/config_store.lua")
      CS.allowMigration(false)
      if card == "empty" then
        for _, id in ipairs({ MCU_A, MCU_B, MCU_C, MCU_D, MCU_E }) do os.remove(world.MP.buildPath(id)) end
      end
      local path = world.MP.buildPath(MCU_F)
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
      local _, children = readAll(world)
      check((string.find(texts(children), "No model has been connected yet", 1, true) ~= nil) == (card == "empty"),
        card .. ": the sentence for an empty list, with nothing connected (control)")
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_F, world.MP.loadByMcuId(MCU_F, true)
      check(readFile(path) == nil, card .. ": the connect wrote no file (instrument)")
      world.page.wakeup()
      _, children = readAll(world)
      local shown = texts(children)
      check(string.find(shown, "No model has been connected yet", 1, true) == nil, card .. ": the empty list's sentence is gone (" .. shown .. ")")
      check(buttonFor(children, "Unnamed (f0f1f2f3) (connected)") ~= nil, card .. ": the new board is listed by its id (" .. shown .. ")")
      -- The name arrives a little later, in the session alone.
      world.session.modelName = "Foxtrot"
      world.page.wakeup()
      _, children = readAll(world)
      local row = buttonFor(children, "Foxtrot (connected)")
      check(row ~= nil and children[1].text == "Foxtrot (connected)", card .. ": then by its name, on top (" .. texts(children) .. ")")
      check(row ~= nil and row.text == "Standard", card .. ": with the standard values (" .. tostring(row and row.text) .. ")")
      -- Gone without a Save: no file, so nothing to open.
      local held = world.session.modelPreferences
      world.session.mcu_id, world.session.modelPreferences, world.session.modelName = nil, nil, nil
      world.page.wakeup()
      _, children = readAll(world)
      check(string.find(texts(children), "Connect once to edit", 1, true) ~= nil and readFile(path) == nil,
        card .. ": gone without a Save, it is to be connected first (" .. texts(children) .. ")")
      world.session.mcu_id, world.session.modelPreferences, world.session.modelName = MCU_F, held, "Foxtrot"
      world.page.wakeup()
      _, children = readAll(world)
      row = buttonFor(children, "Foxtrot (connected)")
      check(row ~= nil, card .. ": back, it can be opened again")
      if row then
        row.press()
        children = build(world)
        check(string.find(texts(children), "Per-model settings: Foxtrot (connected)", 1, true) ~= nil, card .. ": its page is drawn")
        for _, c in ipairs(children) do
          if type(c) == "table" and c.type == "toggle" and type(c.set) == "function" then c.set(1) break end
        end
        check(world.page.hasUnsavedChanges() == true, card .. ": its switch is turned on (instrument)")
        local report = save(world)
        check(report ~= nil and report.ok == true and readFile(path) ~= nil
          and world.MP.loadByMcuId(MCU_F, true).dashboard.overrides == true, card .. ": the Save makes its file ("
          .. tostring(report and report.message) .. ")")
      end
      CS.allowMigration(true)
    end)
  end

  -- 43. A store whose name is in capitals is the same file on the card and the same board: one row, the
  -- connected one.
  case("43", function()
    local world = newWorld()
    local dir = _G.dir
    _G.dir = function(path)
      local names = dir(path)
      return function()
        local name = names()
        return name and string.gsub(name, "^" .. MCU_A, string.upper(MCU_A)) or nil
      end
    end
    local _, children = readAll(world)
    _G.dir = dir
    local rows = 0
    for _, c in ipairs(children) do
      if c.type == "label" and string.find(tostring(c.text), "Alpha", 1, true) then rows = rows + 1 end
    end
    local row = buttonFor(children, "Alpha (connected)")
    check(rows == 1 and row ~= nil and row.text == "own theme: Urban" and string.find(texts(children), "(01234567", 1, true) == nil,
      "a name in capitals: one row, connected and read (" .. texts(children) .. ")")
  end)

  -- A listing that answers whole paths instead of bare names finds the same models.
  case("43-2", function()
    local world = newWorld()
    local dir, bare = _G.dir, #world.MP.listKnownModelIds(true)
    _G.dir = function(path)
      local names = dir(path)
      return function()
        local name = names()
        return name and path .. "/" .. name or nil
      end
    end
    local whole = #world.MP.listKnownModelIds(true)
    _G.dir = dir
    check(bare == 5 and whole == 5, "paths instead of names: the same models (" .. bare .. ", " .. whole .. ")")
    _G.dir = function(path)
      local names = dir(path)
      return function()
        local name = names()
        return name and string.gsub(path .. "/" .. name, "/", "\\") or nil
      end
    end
    whole = #world.MP.listKnownModelIds(true)
    _G.dir = dir
    check(whole == 5, "paths with the other separator: the same models (" .. whole .. ")")
  end)

  -- 44. The connected model's file is broken: it can be opened, and its Save makes a whole file of it.
  case("44", function()
    local world = newWorld()
    local CS = _G.rfsuite.require("lib/config_store.lua")
    CS.allowMigration(false)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_D, world.MP.loadByMcuId(MCU_D, true)
    local _, children = readAll(world)
    local row = buttonFor(children, "Unnamed (aabbccdd) (connected)")
    check(row ~= nil, "broken file, connected: can be opened (" .. texts(children) .. ")")
    if row then
      row.press()
      children = build(world)
      local switch
      for _, c in ipairs(children) do if c.type == "toggle" then switch = c end end
      if switch then switch.set(1) end
      local report = save(world)
      check(report ~= nil and report.ok == true and world.MP.loadByMcuId(MCU_D, true).dashboard.overrides == true,
        "broken file, connected: the Save writes it anew (" .. tostring(report and report.message) .. ")")
    end
    CS.allowMigration(true)
  end)

  -- Listed as unreadable, then its file is whole again and it connects: read again, so its row says what the
  -- file holds.
  case("44-2", function()
    local world = newWorld()
    local _, children = readAll(world)
    check(string.find(texts(children), "Unreadable (aabbccdd)", 1, true) ~= nil, "whole again: listed as unreadable first")
    assert(world.MP.saveByMcuId(MCU_D, { dashboard = { overrides = true, model_theme_preflight = "system/grid" }, craft = { name = "Delta" } }))
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_D, world.MP.loadByMcuId(MCU_D, true)
    world.page.wakeup()
    _, children = readAll(world)
    local row = buttonFor(children, "Delta (connected)")
    check(row ~= nil and row.text == "own theme: Grid", "whole again and connected: read again (" .. texts(children) .. ")")
  end)

  -- 45. 80 installed themes and 25 models that each chose the last of them for every phase: the build that
  -- draws the list stays well inside a widget call.
  case("45", function()
    local world = newWorld()
    for _, id in ipairs({ MCU_A, MCU_B, MCU_C, MCU_D, MCU_E }) do os.remove(world.MP.buildPath(id)) end
    for i = 1, 25 do
      assert(world.MP.saveByMcuId(string.format("%024x", i), { craft = { name = "Model " .. i }, dashboard = { overrides = true,
        model_theme_preflight = "user/t80", model_theme_inflight = "user/t80", model_theme_postflight = "user/t80" } }))
    end
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    local ui
    for i = 1, 200 do
      local name, value = debug.getupvalue(world.page.wakeup, i)
      if not name then break end
      if name == "ui" then ui = value end
    end
    build(world)
    ui.themes, ui.themeScan = {}, nil
    for i = 1, 80 do
      ui.themes[i] = { id = i, path = string.format("user/t%02d", i), name = string.format("Theme %02d", i), folder = string.format("t%02d", i), source = "user" }
    end
    -- Every build until the list is there, the first one that draws it included, and one after it.
    local n, children, row = 0, nil, nil
    for _ = 1, 80 do
      world.page.wakeup()
      local this = 0
      debug.sethook(function() this = this + 1 end, "", 1)
      children = build(world)
      debug.sethook()
      n = math.max(n, this)
      if row then break end
      row = buttonFor(children, "Model 1")
    end
    check(row ~= nil and row.text == "own theme: Theme 80", "80 themes: the rows name the theme (" .. tostring(row and row.text) .. ")")
    check(n < 15000, "80 themes: the list's build is bounded (" .. n .. " instructions)")
  end)

  -- 46. The standalone tool connects a board that has only its former file, and the card refuses one opening
  -- of it, so the file is read and the store written from it: what the session holds is what the file says,
  -- and the model is edited as the connected one. A page that saves the session's table keeps the change.
  case("46", function()
    local world = newWorld()
    _G.rfsuite.require("lib/config_store.lua").allowMigration(true)
    local path = world.MP.buildPath(MCU_F)
    local ini = string.gsub(path, "%.lua$", ".ini")
    local f = assert(io.open(ini, "w"))
    f:write("[craft]\nname = Foxtrot\n[dashboard]\noverrides = true\nmodel_theme_preflight = system/grid\n")
    f:close()
    local open, refused = io.open, 0
    io.open = function(p, mode)
      if p == ini and refused == 0 then
        refused = 1
        return nil
      end
      return open(p, mode)
    end
    local prefs, loadedPath = world.MP.loadByMcuId(MCU_F, true)
    io.open = open
    check(refused == 1 and readFile(path) ~= nil and prefs.craft.name == "Foxtrot", "settled by the read: the store is written (instrument: " .. refused .. ", " .. tostring(readFile(path) ~= nil)
      .. ", " .. tostring(prefs.craft.name) .. ")")
    check(prefs.loadError == nil, "settled by the read: not marked as unread (" .. tostring(prefs.loadError) .. ")")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_F, prefs, loadedPath
    local children = openModel(world, "Foxtrot (connected)")
    check(children ~= nil, "settled by the read: opened as the connected model")
    if children then
      local select = choice(children, "Theme")
      select.set(indexOf(select, "Urban"))
      save(world)
      world.session.modelPreferences.battery = { pack1_capacity = 3300 }
      assert(world.MP.saveByMcuId(MCU_F, world.session.modelPreferences))
      local stored = world.MP.loadByMcuId(MCU_F, true)
      check(stored.dashboard.model_theme_preflight == "system/urban" and stored.battery.pack1_capacity == 3300,
        "settled by the read: another page's save keeps the theme (" .. tostring(stored.dashboard.model_theme_preflight) .. ")")
    end
  end)

  -- 47. A Save and a Reset of B stopped at the instruction limit before the write: the change is still open
  -- afterwards, and the next Save stores it.
  case("47", function()
    local world = newWorld()
    local children = openModel(world, "Bravo")
    local select = choice(children, "Theme")
    select.set(indexOf(select, "Urban"))
    local before = readFile(world.paths.B)
    local realSave = world.Target.save
    local function stop() error("CPU limit", 0) end
    world.Target.save = stop
    local ok, err = pcall(save, world)
    world.Target.save = realSave
    check(not ok and string.find(tostring(err), "CPU limit", 1, true) ~= nil and readFile(world.paths.B) == before,
      "Save stopped: nothing written (instrument)")
    children = build(world)
    check(shownValue(choice(children, "Theme")) == "Urban" and world.page.hasUnsavedChanges() == true, "Save stopped: the theme is still unsaved")
    local report = save(world)
    check(report ~= nil and report.ok == true and world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight == "system/urban",
      "Save stopped: the next Save stores it (" .. tostring(world.MP.loadByMcuId(MCU_B, true).dashboard.model_theme_preflight) .. ")")
    children = build(world)
    local rows = 0
    local function resets(list)
      local n, first = 0, nil
      for _, c in ipairs(list) do if c.type == "button" and c.text == "Reset" then n, first = n + 1, first or c end end
      return n, first
    end
    local button
    rows, button = resets(children)
    local realChanges = world.Target.saveChanges
    local beforeReset = readFile(world.paths.B)
    world.Target.saveChanges = stop
    local resetOk = pcall(button.press)
    world.Target.saveChanges = realChanges
    check(not resetOk and readFile(world.paths.B) == beforeReset and rows > 0 and resets(build(world)) == rows,
      "Reset stopped: nothing written and its row is still there (" .. rows .. ")")
    -- Stopped right after the write: the file has the change, and the page shows it as stored.
    select = choice(build(world), "Theme")
    select.set(indexOf(select, "Deck"))
    world.Target.save = function(...) realSave(...) stop() end
    pcall(save, world)
    world.Target.save = realSave
    children = build(world)
    check(shownValue(choice(children, "Theme")) == "Deck" and world.page.hasUnsavedChanges() == false,
      "Save stopped after the write: shown as stored (" .. tostring(world.page.hasUnsavedChanges()) .. ")")
  end)

  -- The same for the connected model, whose table the session keeps: A's Save of two changes stopped after the
  -- first was put into the table, the page drawn again, then A unplugged and the Save pressed once more (as
  -- the host's question does it, without a build in between): both changes are stored.
  case("47-2", function()
    local world = newWorld({ perPhase = true })
    local children = openModel(world, "Alpha (connected)")
    local theme, inflight = choice(children, "Theme"), choice(children, "Inflight Override")
    theme.set(indexOf(theme, "Grid"))
    inflight.set(indexOf(inflight, "Deck"))
    local before = readFile(world.paths.A)
    local realSave = world.Target.saveChanges
    world.Target.saveChanges = function() error("CPU limit", 0) end
    local ok = pcall(save, world)
    world.Target.saveChanges = realSave
    check(not ok and readFile(world.paths.A) == before, "A's Save stopped: nothing written (instrument)")
    build(world)
    check(world.session.modelPreferences.dashboard.model_theme_preflight == "system/urban", "A's Save stopped: the session's table holds what is stored")
    check(world.page.hasUnsavedChanges() == true, "A's Save stopped: the changes are still open")
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    local report = save(world)
    local stored = world.MP.loadByMcuId(MCU_A, true).dashboard
    check(report ~= nil and report.ok == true and stored.model_theme_preflight == "system/grid" and stored.model_theme_inflight == "system/deck",
      "A's Save stopped: the next Save stores both (" .. tostring(stored.model_theme_preflight) .. ", " .. tostring(stored.model_theme_inflight) .. ")")
  end)

  -- Stopped right after the write: the file has the change, so the page and the session's table take it for
  -- stored, and going back to the former theme is a change again, also where the link is gone by the Save.
  case("47-3", function()
    local world = newWorld({ perPhase = true })
    local children = openModel(world, "Alpha (connected)")
    local theme = choice(children, "Theme")
    theme.set(indexOf(theme, "Grid"))
    local realSave = world.Target.saveChanges
    world.Target.saveChanges = function(...) realSave(...) error("CPU limit", 0) end
    local ok = pcall(save, world)
    world.Target.saveChanges = realSave
    check(not ok and world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight == "system/grid", "stopped after the write: A's file has the theme (instrument)")
    children = build(world)
    check(world.session.modelPreferences.dashboard.model_theme_preflight == "system/grid" and world.page.hasUnsavedChanges() == false,
      "stopped after the write: the session and the page have it as stored")
    local inflight
    theme, inflight = choice(children, "Theme"), choice(children, "Inflight Override")
    theme.set(indexOf(theme, "Urban"))
    inflight.set(indexOf(inflight, "Deck"))
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = nil, nil, nil
    local report = save(world)
    local stored = world.MP.loadByMcuId(MCU_A, true).dashboard
    check(report ~= nil and report.ok == true and stored.model_theme_preflight == "system/urban" and stored.model_theme_inflight == "system/deck",
      "stopped after the write: the former theme chosen again is stored (" .. tostring(stored.model_theme_preflight) .. ", " .. tostring(stored.model_theme_inflight) .. ")")
  end)

  -- The same, and the card refuses one opening right after the file has been asked which it is: what was read
  -- then is enough.
  case("47-5", function()
    local world = newWorld()
    local theme = choice(openModel(world, "Alpha (connected)"), "Theme")
    theme.set(indexOf(theme, "Grid"))
    local runtime = _G.__rfsuite_msp_runtime_module
    local publish = runtime.setModelPreferences
    runtime.setModelPreferences = function() error("CPU limit", 0) end
    local ok = pcall(save, world)
    runtime.setModelPreferences = publish
    local Store, plainOpen, refused = _G.rfsuite.require("lib/config_store.lua"), io.open, 0
    local plainWhich = Store.whichFile
    Store.whichFile = function(...)
      local form, text = plainWhich(...)
      io.open = function(p, mode)
        if refused == 0 and string.find(p, MCU_A .. ".lua", 1, true) then refused = 1 return nil end
        return plainOpen(p, mode)
      end
      return form, text
    end
    build(world)
    Store.whichFile, io.open = plainWhich, plainOpen
    check(not ok and world.session.modelPreferences.dashboard.model_theme_preflight == "system/grid" and world.page.hasUnsavedChanges() == false,
      "stopped after the write, one opening refused: the session has what is stored ("
        .. tostring(world.session.modelPreferences.dashboard.model_theme_preflight) .. ")")
  end)

  -- Stopped between the deletion of the old file and the rename: the whole new file stands under its temporary
  -- name. That is what is stored, for the page as for the next connect. The pilot goes back to the former
  -- theme, alone or with another change; the board connects, with the page drawn again for it or the Save
  -- pressed before that; the Save stores what the page shows, and Back asks about the change.
  for _, way in ipairs({ "drawn again", "not drawn again", "Back" }) do
    case("47-4 " .. way, function()
      local tag = "stopped before the rename, " .. way .. ": "
      local world = newWorld({ perPhase = true, bTheme = "system/urban" })
      local children = openModel(world, "Bravo")
      local theme = choice(children, "Theme")
      theme.set(indexOf(theme, "Grid"))
      -- What a stop between the two card calls leaves: the new file whole and not renamed, and the error on
      -- its way to the host. (The rename itself runs under a pcall, so a stop inside it is a failed rename.)
      local realSave = world.Target.save
      world.Target.save = function(...)
        realSave(...)
        assert(os.rename(world.paths.B, world.paths.B .. ".tmp"))
        error("CPU limit", 0)
      end
      local ok = pcall(save, world)
      world.Target.save = realSave
      local tmp = readFile(world.paths.B .. ".tmp")
      check(not ok and readFile(world.paths.B) == nil and tmp ~= nil, tag .. "the new file under its temporary name (instrument)")
      children = build(world)
      theme = choice(children, "Theme")
      check(theme ~= nil and shownValue(theme) == "Grid" and world.page.hasUnsavedChanges() == false, tag .. "the page takes it for stored")
      check(readFile(world.paths.B .. ".tmp") == tmp and readFile(world.paths.B) == nil, tag .. "and leaves the file where it is")
      if not theme then return end
      theme.set(indexOf(theme, "Urban"))
      check(world.page.hasUnsavedChanges() == true, tag .. "the former theme is a change again")
      if way == "Back" then
        local asked = #world.dialogs
        world.page.onBack({ requestRebuild = function() end })
        check(#world.dialogs == asked + 1, tag .. "the change is asked about")
        return
      end
      local inflight = choice(children, "Inflight Override")
      inflight.set(indexOf(inflight, "Deck"))
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, world.MP.loadByMcuId(MCU_B, true)
      check(world.session.modelPreferences.dashboard.model_theme_preflight == "system/grid", tag .. "the connect finds the new file (instrument)")
      if way == "drawn again" then
        world.page.wakeup()
        check(shownValue(choice(build(world), "Theme")) == "Urban", tag .. "the choice stays on the page")
      end
      local report = save(world)
      local stored = world.MP.loadByMcuId(MCU_B, true).dashboard
      check(report ~= nil and report.ok == true and stored.model_theme_preflight == "system/urban" and stored.model_theme_inflight == "system/deck",
        tag .. "what the page shows is stored (" .. tostring(stored.model_theme_preflight) .. ", " .. tostring(stored.model_theme_inflight) .. ")")
    end)
  end

  -- A's Save whose rename the card refuses: the whole new file is left under its temporary name, and that is
  -- what the next read of A takes. Going back to the former theme is then a change, which the Save stores,
  -- whether the page was drawn again after A's short absence or not.
  for _, way in ipairs({ "drawn again", "not drawn again", "Back" }) do
    case("47-6 " .. way, function()
      local tag = "rename refused, " .. way .. ": "
      local world = newWorld({ perPhase = true })
      local children = openModel(world, "Alpha (connected)")
      local theme = choice(children, "Theme")
      theme.set(indexOf(theme, "Grid"))
      local rename = _G.rename
      _G.rename = function() return 1 end
      local report = save(world)
      _G.rename = rename
      check(report ~= nil and report.ok ~= true and readFile(world.paths.A) == nil and readFile(world.paths.A .. ".tmp") ~= nil,
        tag .. "said, the new file under its temporary name (instrument)")
      children = build(world)
      local inflight
      theme, inflight = choice(children, "Theme"), choice(children, "Inflight Override")
      theme.set(indexOf(theme, "Urban"))
      if way == "Back" then
        local asked = #world.dialogs
        world.page.onBack({ requestRebuild = function() end })
        check(#world.dialogs == asked + 1, tag .. "the former theme is asked about")
        return
      end
      inflight.set(indexOf(inflight, "Deck"))
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
      check(world.session.modelPreferences.dashboard.model_theme_preflight == "system/grid", tag .. "A's next read takes the new file (instrument)")
      if way == "drawn again" then build(world) end
      report = save(world)
      local stored = world.MP.loadByMcuId(MCU_A, true).dashboard
      check(report ~= nil and report.ok == true and stored.model_theme_preflight == "system/urban" and stored.model_theme_inflight == "system/deck",
        tag .. "what the page shows is stored (" .. tostring(stored.model_theme_preflight) .. ", " .. tostring(stored.model_theme_inflight) .. ")")
    end)
  end

  -- The same for a Reset all whose rename the card refuses, with another theme chosen before it.
  for _, way in ipairs({ "drawn again", "not drawn again" }) do
    case("47-8 " .. way, function()
      local tag = "Reset all refused, " .. way .. ": "
      local world = newWorld({ perPhase = true })
      local children = openModel(world, "Alpha (connected)")
      local theme, all = choice(children, "Theme"), nil
      theme.set(indexOf(theme, "Grid"))
      for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset all" then all = c end end
      local rename = _G.rename
      _G.rename = function() return 1 end
      world.answer = "onConfirm"
      all.press()
      _G.rename, world.answer = rename, nil
      check(readFile(world.paths.A) == nil and readFile(world.paths.A .. ".tmp") ~= nil, tag .. "the new file under its temporary name (instrument)")
      children = build(world)
      local inflight
      theme, inflight = choice(children, "Theme"), choice(children, "Inflight Override")
      check(shownValue(theme) == "Grid", tag .. "the theme chosen before it is still on the page")
      theme.set(indexOf(theme, "Urban"))
      inflight.set(indexOf(inflight, "Deck"))
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_A, world.MP.loadByMcuId(MCU_A, true)
      check(world.session.modelPreferences.dashboard.model_theme_preflight == "nil", tag .. "A's next read takes the new file (instrument)")
      if way == "drawn again" then build(world) end
      local report = save(world)
      local stored = world.MP.loadByMcuId(MCU_A, true).dashboard
      check(report ~= nil and report.ok == true and stored.model_theme_preflight == "system/urban" and stored.model_theme_inflight == "system/deck",
        tag .. "what the page shows is stored (" .. tostring(stored.model_theme_preflight) .. ", " .. tostring(stored.model_theme_inflight) .. ")")
    end)
  end

  -- A Reset all the card refuses, and the next one it takes: the themes are cleared on the page too, and a Save
  -- after it does not bring them back. A theme chosen on the page before or between stays a change, and so does
  -- one a refused Save was to write.
  for _, how in ipairs({ "rename", "write" }) do
    for _, chosen in ipairs({ "none", "before", "between", "none, a Save between" }) do
      case("47-10 " .. how .. " " .. chosen, function()
        local tag = "Reset all refused at the " .. how .. ", then taken, chosen: " .. chosen .. ": "
        local world = newWorld()
        local children = openModel(world, "Alpha (connected)")
        local function pick() local c = choice(children, "Theme") c.set(indexOf(c, "Grid")) end
        local function resetAll()
          for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset all" then c.press() return true end end
          check(false, tag .. "Reset all remains offered until the failed attempt is settled")
          return false
        end
        local function refusing(fn)
          local rename, open = _G.rename, io.open
          if how == "rename" then _G.rename = function() return 1 end
          else io.open = function(p, mode) if type(mode) == "string" and string.find(mode, "w", 1, true) then return nil, "io" end return open(p, mode) end end
          fn()
          _G.rename, io.open = rename, open
        end
        if chosen == "before" then pick() end
        world.answer = "onConfirm"
        refusing(resetAll)
        children = build(world)
        check(world.page.hasUnsavedChanges() == true, tag .. "the refused one is still open (instrument)")
        if chosen == "between" then pick() end
        if chosen == "none, a Save between" then refusing(function() save(world) end) children = build(world) end
        if not resetAll() then return end
        world.answer = nil
        check(world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight == "nil", tag .. "the card has it cleared (instrument)")
        children = build(world)
        local keep = chosen == "before" or chosen == "between"
        check(world.page.hasUnsavedChanges() == keep, tag .. "open changes after it (" .. tostring(world.page.hasUnsavedChanges()) .. ")")
        local report = save(world)
        local stored = world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight
        check(report ~= nil and report.ok == true and stored == (keep and "system/grid" or "nil"), tag .. "the Save after it (" .. tostring(stored) .. ")")
      end)
    end
  end

  -- A Save with nothing changed that the card refuses leaves nothing to ask about.
  case("47-9", function()
    local world = newWorld()
    openModel(world, "Alpha (connected)")
    local open = io.open
    io.open = function(p, mode)
      if type(mode) == "string" and string.find(mode, "w", 1, true) then return nil, "io" end
      return open(p, mode)
    end
    local report = save(world)
    io.open = open
    check(report ~= nil and report.ok == true and world.page.hasUnsavedChanges() == false, "an unchanged Save needs no card write")
    local write = world.Target.saveChanges
    world.Target.saveChanges = function() return false, "io" end
    report = save(world)
    world.Target.saveChanges = write
    check(report ~= nil and report.ok ~= true and world.page.hasUnsavedChanges() == false, "a refused Save of no change: nothing is unsaved")
  end)

  -- A's Reset all stopped before its write, and the page left at once, by Back or closed: the session's table
  -- is whole again, so the next page that saves it stores no half Reset. Left open, the page asks to be drawn.
  for _, way in ipairs({ "Back", "closed", "open" }) do
    case("47-7 " .. way, function()
      local world = newWorld()
      local children = openModel(world, "Alpha (connected)")
      local before = copy(world.session.modelPreferences.dashboard)
      local all
      for _, c in ipairs(children) do if c.type == "button" and c.text == "Reset all" then all = c end end
      world.answer = "onConfirm"
      local realSave = world.Target.saveChanges
      world.Target.saveChanges = function() error("CPU limit", 0) end
      local ok = pcall(all.press)
      world.Target.saveChanges, world.answer = realSave, nil
      check(not ok and same(world.session.modelPreferences.dashboard, before), "Reset all stopped before dispatch, " .. way .. ": no speculative change")
      local asked = world.rebuilds
      if way == "Back" then
        world.page.onBack({ requestRebuild = function() end })
      elseif way == "closed" then
        world.page.onClose()
      else
        world.page.wakeup()
        check(world.rebuilds > asked, "Reset all stopped, open: the page asks to be drawn")
        build(world)
      end
      check(same(world.session.modelPreferences.dashboard, before), "Reset all stopped, " .. way .. ": the table holds what is stored")

      world = newWorld()
      children = openModel(world, "Alpha (connected)")
      all = sectionButton(children, "Reset all")
      world.answer = "onConfirm"
      local runtime = _G.__rfsuite_msp_runtime_module
      local publish = runtime.setModelPreferences
      runtime.setModelPreferences = function() error("CPU limit", 0) end
      ok = pcall(all.press)
      runtime.setModelPreferences, world.answer = publish, nil
      check(not ok and world.MP.loadByMcuId(MCU_A, true).dashboard.model_theme_preflight == "nil", "Reset all stored before publication " .. way)
      if way == "Back" then
        world.page.onBack({ requestRebuild = function() end })
      elseif way == "closed" then
        world.page.onClose()
      else
        world.page.wakeup()
        build(world)
      end
      check(world.session.modelPreferences.dashboard.model_theme_preflight == "nil" and world.session.modelPreferences.loadError == nil,
        "Reset all recovered after publication stop " .. way)
    end)
  end

  -- 48. The card refuses a model's former file at one connect; at the next one, in the same Lua state, it is
  -- read, and the model can be opened.
  case("48", function()
    local world = newWorld()
    local CS = _G.rfsuite.require("lib/config_store.lua")
    CS.allowMigration(false)
    local ini = string.gsub(world.MP.buildPath(MCU_F), "%.lua$", ".ini")
    local text = "[craft]\nname = Foxtrot\n[dashboard]\noverrides = true\nmodel_theme_preflight = system/grid\n"
    local f = assert(io.open(ini, "w"))
    f:write(text)
    f:close()
    local open, stat = io.open, _G.fstat
    -- The folder answers to two spellings, and the card refuses the file under both.
    io.open = function(p, mode)
      if string.find(p, MCU_F .. ".ini", 1, true) then return nil end
      return open(p, mode)
    end
    _G.fstat = function(p)
      if p == ini then return { size = #text } end
      return stat(p)
    end
    local first = world.MP.loadByMcuId(MCU_F, true)
    io.open, _G.fstat = open, stat
    check(first.loadError ~= nil, "former file refused: marked (instrument)")
    local second = world.MP.loadByMcuId(MCU_F, true)
    check(second.loadError == nil and second.craft.name == "Foxtrot", "former file refused: read at the next connect (" .. tostring(second.loadError) .. ")")
    world.session.mcu_id, world.session.modelPreferences = MCU_F, second
    local _, children = readAll(world)
    check(buttonFor(children, "Foxtrot (connected)") ~= nil, "former file refused: then it can be opened")
    CS.allowMigration(true)
  end)

  -- 50. The card does not give the model's file at the connect, and the flight controller then tells another name:
  -- the name is not worth writing the defaults over the file for. Read again, the name is stored beside the rest.
  case("50", function()
    local world = newWorld()
    local open, before, stat = io.open, readFile(world.paths.B), _G.fstat
    local Store = _G.rfsuite.require("lib/config_store.lua")
    Store.allowMigration(true)
    _G.fstat = function(p)
      if string.find(p, MCU_B .. ".lua", 1, true) and string.sub(p, -4) == ".lua" then return { size = #before } end
      return stat(p)
    end
    io.open = function(p, mode)
      if string.find(p, MCU_B, 1, true) and not string.find(mode or "r", "w", 1, true) then return nil, "io" end
      return open(p, mode)
    end
    local prefs, path = world.MP.loadByMcuId(MCU_B, true)
    io.open, _G.fstat = open, stat
    check(prefs.loadError ~= nil, "name after a refused read: marked (instrument)")
    local wholeSave, refusal = world.MP.saveByMcuId(MCU_B, prefs)
    check(wholeSave == false and refusal == "unread" and readFile(world.paths.B) == before,
      "whole-file writer refuses unread settings independently of the name change API")
    local Changes = _G.rfsuite.require("lib/settings_core/model_changes.lua")
    local wrote = Changes.recordModelName(MCU_B, prefs, "Renamed", path)
    check(not wrote and readFile(world.paths.B) == before and prefs.craft.name == nil,
      "name after a refused read: the file is left alone, and the name is not put into the settings that were not read")
    prefs, path = world.MP.loadByMcuId(MCU_B, true)
    world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_B, prefs, path
    wrote = Changes.recordModelName(MCU_B, prefs, "Renamed", path)
    local after = world.MP.loadByMcuId(MCU_B, true)
    check(wrote == true and after.craft.name == "Renamed" and after.dashboard.cfg_system_default_v_min == 19 and after.battery.pack1_capacity == 5000,
      "name after a read that worked: stored beside the rest")
  end)

  -- 49. A opened and left, then B, whose file the card refuses: nothing was changed on B, so Back asks nothing.
  case("49", function()
    local world = newWorld()
    openModel(world, "Alpha (connected)")
    world.page.onBack({ requestRebuild = function() end })
    local _, children = readAll(world)
    local row = buttonFor(children, "Bravo")
    local open = io.open
    io.open = function(p, mode)
      if p == world.paths.B then return nil end
      return open(p, mode)
    end
    row.press()
    children = build(world)
    check(string.find(texts(children), "This model's settings cannot be read.", 1, true) ~= nil, "B refused: its page says so (instrument)")
    check(world.page.hasUnsavedChanges() == false, "B refused: no change is open on it")
    local asked = #world.dialogs
    world.page.onBack({ requestRebuild = function() end })
    io.open = open
    _, children = readAll(world)
    check(#world.dialogs == asked and buttonFor(children, "Bravo") ~= nil, "B refused: Back goes to the list without a question")
  end)

  -- 42. A save cut off while it was written leaves a torn temporary file, which counts for nothing: what it
  -- was to replace is still there. A board that has no more than that, and one whose store is the former
  -- file beside it, are read rightly, so both can be edited and saved while they are connected.
  for _, beside in ipairs({ "nothing", "former" }) do
    case("42-" .. beside, function()
      local world = newWorld()
      local CS = _G.rfsuite.require("lib/config_store.lua")
      CS.allowMigration(false)
      local path = world.MP.buildPath(MCU_F)
      local f = assert(io.open(path .. ".tmp", "w"))
      f:write('-- RFSuite model preferences.\nreturn {\n  craft = {\n    name = "Tor')
      f:close()
      if beside == "former" then
        f = assert(io.open((string.gsub(path, "%.lua$", ".ini")), "w"))
        f:write("[craft]\nname = Foxtrot\n[battery]\npack1_capacity = 4200\n")
        f:close()
      end
      world.session.mcu_id, world.session.modelPreferences, world.session.modelPreferencesFile = MCU_F, world.MP.loadByMcuId(MCU_F, true)
      world.session.modelName = "Foxtrot"
      local _, children = readAll(world)
      local row = buttonFor(children, "Foxtrot (connected)")
      check(row ~= nil, "torn file beside " .. beside .. ": the connected board can be opened (" .. texts(children) .. ")")
      if row then
        row.press()
        children = build(world)
        local switch
        for _, c in ipairs(children) do if c.type == "toggle" then switch = c end end
        if switch then switch.set(1) end
        local report = save(world)
        local stored = world.MP.loadByMcuId(MCU_F, true)
        check(report ~= nil and report.ok == true and stored.dashboard.overrides == true and stored.loadError == nil,
          "torn file beside " .. beside .. ": saved (" .. tostring(report and report.message) .. ")")
        if beside == "former" then
          check(tostring((stored.battery or {}).pack1_capacity) == "4200", "torn file beside former: the rest of the former file is kept")
        end
      end
      CS.allowMigration(true)
    end)
  end
end

-- Every case is a world of its own, so one can run without the others. The self-test runs the case named
-- beside a change first and stops at the first check that fails: that is the proof it wants, and the whole set
-- for each change would take many minutes. A change its own case does not catch goes through all of them.
run = function(only)
  for _, c in ipairs(cases) do
    if only == nil or c.name == only then
      running = c.name
      c.run()
    end
  end
end

local STOP = {}
-- What the cases put their own functions in place of. A case stopped at a check has not put it back.
local function keepGlobals()
  local open, gmatch = io.open, string.gmatch
  local names, values = { "rename", "del", "dir", "fstat", "loadScript", "lcd", "load" }, {}
  for i, name in ipairs(names) do values[i] = _G[name] end
  local sizeText = _G.lcd and _G.lcd.sizeText
  return function()
    debug.sethook()
    io.open, string.gmatch = open, gmatch
    for i, name in ipairs(names) do _G[name] = values[i] end
    local CS = _G.rfsuite and _G.rfsuite.require and _G.rfsuite.require("lib/config_store.lua")
    if type(CS) == "table" then CS.allowMigration(true) end
    if _G.lcd then _G.lcd.sizeText = sizeText end
  end
end

local function runFor(at)
  stopAtFailure = true
  local ok, err = true, nil
  if at then ok, err = pcall(run, at) end
  if failures == 0 then ok, err = pcall(run) end
  stopAtFailure = false
  if err == STOP then ok = true end
  return ok, err
end
onFailure = function()
  if stopAtFailure then
    caughtBy = running
    error(STOP, 0)
  end
end

if selfTest then
  local MUTATIONS = {
    { name = "a theme asked without what the suite hands it", at = "2b-suite", 'pcall(chunk, suite)', 'pcall(chunk)' },
    { name = "the override section drawn whole", at = "53-22",
      'local SECTION_ROWS = 5', 'local SECTION_ROWS = 100000' },
    { name = "every caption loaded in one build", at = "53-22",
      'if ctx.armed == true or ctx.requestRebuild == nil then\n    while not stepSection(ctx, section) do end',
      'if true then\n    while not stepSection(ctx, section) do end' },
    { name = "caption rebuilds never settle", at = "53-22",
      'elseif stepSection(ctx, section) and section.drawnPage ~= ui.sectionPage then', 'elseif stepSection(ctx, section) then' },
    { name = "Reset removes the first sorted key", at = "53-22",
      'function() resetOverrides(i18n, key, false, value, readFor) end',
      'function() resetOverrides(i18n, section.keys[1], false, value, readFor) end' },
    { name = "a stopped caption load is retried", at = "53-caption-stop",
      '        ui.captions[cacheKey] = pendingCaptions\n', '' },
    { name = "Reset keeps the connected model section", at = "53-connected-reset",
      'local function resetOverrides(i18n, key, whole, expected, readFor)\n  if readFor and readFor ~= ui.readFor then return end\n  ui.section = nil\n',
      'local function resetOverrides(i18n, key, whole, expected, readFor)\n  if readFor and readFor ~= ui.readFor then return end\n' },
    { name = "another model keeps the section page", at = "51", '          ui.sectionPage = nil\n', '' },
    { name = "the themes walked for each override", at = "52", file = SCAN_LIB,
      '    local prefix = string.match(setting, "^(.+)_")\n    while prefix do\n'
        .. '      theme = prefixes[prefix]\n      if theme then\n        setting = string.sub(setting, #prefix + 2)\n'
        .. '        break\n      end\n      prefix = string.match(prefix, "^(.+)_")\n    end',
      '    local best = 0\n    for prefix, candidate in pairs(prefixes) do\n'
        .. '      if #prefix > best and string.sub(setting, 1, #prefix + 1) == prefix .. "_" then\n'
        .. '        best, theme = #prefix, candidate\n      end\n    end\n'
        .. '    if theme then setting = string.sub(setting, best + 2) end' },

    { name = "a file that is no board's store listed", at = "39", file = "src/rfsuite/lib/model_preferences.lua",
      'if id and #id == 24 then', 'if id then' },
    { name = "a name with other letters than hex listed", at = "39", file = "src/rfsuite/lib/model_preferences.lua",
      'string.match(string.lower(entry), "^(%x+)(', 'string.match(string.lower(entry), "^([%w_-]+)(' },
    { name = "a stopped Save taken for done", at = "47", '  if not owed then return true end\n', '  do return true end\n' },
    { name = "the connected model's stopped Save taken for done", at = "47-2",
      '      if read then\n        local attempt, fresh = {}, nil\n', '      if read then\n        for _, edit in ipairs(changes) do d[edit.key] = edit.value end\n        local attempt, fresh = {}, nil\n' },
    { name = "a stopped Save taken back although it is stored", at = "47", '  local stored = EditTarget.readStored()\n', '  local stored = nil\n' },
    { name = "a file left under its temporary name not taken for stored", at = "47-4 drawn again", file = "src/rfsuite/app/pages/settings/dashboard/edit_target.lua",
      'if form ~= "store" and form ~= "unfinished" then return nil end', 'if form ~= "store" then return nil end' },
    { name = "a stopped Save's file opened once more", at = "47-5", file = "src/rfsuite/lib/settings_core/model_change_recovery.lua",
      '{text = text, recover = false, legacy = false}', '{recover = false, legacy = false}' },
    { name = "a Reset all taken after a refused one leaves the theme open", at = "47-10 rename none",
      'if whole and ui.unsaved then', 'if false then' },
    { name = "a Reset all taken after a refused one drops a chosen theme", at = "47-10 write before",
      'if not mark.chosen and ui.config[k] == mark.shown then', 'if true then' },
    { name = "a refused Save after a refused Reset all taken for a choice", at = "47-10 write none, a Save between",
      'wrote[key] = unsaved[key] or true', 'wrote[key] = true' },
    { name = "the file's missing theme named over the chosen one", at = "20-2",
      'if value == "nil" or DashboardLib.getThemeByPath(ui.themes, value) then value = stored[key] end', 'value = stored[key]' },
    { name = "a whole file written with the defaults of a file not read", at = "50", file = "src/rfsuite/lib/model_preferences.lua",
      'if type(prefs) ~= "table" or prefs.loadError ~= nil then', 'if type(prefs) ~= "table" then' },
    { name = "a row's marks changed in the wrong order", at = "33-11", file = "src/rfsuite/app/pages/settings/dashboard/model_list.lua",
      '      record.error = not read and tostring(err or "not found") or nil\n      record.connectFirst = nil\n', '      record.connectFirst = nil\n      record.error = not read and tostring(err or "not found") or nil\n' },
    { name = "a former file refused once not listed as one", at = "33-9", file = "src/rfsuite/lib/config_store.lua",
      '(fileExists(former) or hasContent(former))', 'fileExists(former)' },
    { name = "a row opened before its second read has answered", at = "33-10 2", file = "src/rfsuite/app/pages/settings/dashboard/model_list.lua",
      '    local prefs, info\n    -- Which file', '    record.error, record.connectFirst = nil, nil\n    local prefs, info\n    -- Which file' },
    { name = "the connected save overwrites a newer value of an edited key", at = "17",
      'expected = raw[key] }', 'expected = {value = d[key]} }' },
    { name = "a refused Save's values replaced by the next build", at = "47-6 drawn again",
      ' or (ui.unsaved ~= nil and ui.unsaved[key] ~= nil))', ')' },
    { name = "a refused Save's values not asked about by Back", at = "47-6 Back", '  if ui.unsaved then return true end\n', '' },
    { name = "a refused Reset all not kept in mind", at = "47-8 drawn again",
      'ui.unsaved[k] = ui.unsaved[k] or {', 'local _ = {' },
    { name = "a refused Save of no change asked about", at = "47-9", 'next(wrote) and wrote or ui.unsaved', 'wrote' },
    { name = "a stopped Reset forgotten by Back", at = "47-7 Back", '  local function toList()\n    settleOwedWrite()\n', '  local function toList()\n' },
    { name = "a stopped Reset forgotten at the close", at = "47-7 closed", '  if EditTarget then settleOwedWrite() end\n', '' },
    { name = "no build asked for after a stopped Reset", at = "47-7 open", '  if ui.writeOwed or ui.scalarOwed then askOnce("owed") end\n', '' },
    { name = "a former file refused once taken for gone", at = "48", file = "src/rfsuite/lib/config_store.lua",
      '    if not hasContent(iniPath) then\n', '    if true then\n' },
    { name = "the last model's values taken for the next one's changes", at = "49", '    -- The next model has no values here until its own are read.\n    ui.config, ui.raw, ui.writeOwed, ui.scalarOwed, ui.unsaved = {}, nil, nil, nil, nil\n', '' },
    { name = "defaults taken over a copy read before", at = "40-stopped", file = "src/rfsuite/lib/settings_core/model_target.lua",
      'elseif type(prefs) ~= "table" or prefs.loadError ~= nil then', 'elseif type(prefs) ~= "table" then' },
    { name = "a stopped read not marked", at = "40-stopped", file = "src/rfsuite/lib/model_preferences.lua",
      '      if stopped then prefs.loadError = info.error end\n', '' },
    { name = "a refused read not marked", at = "40-refused", file = "src/rfsuite/lib/model_preferences.lua",
      '    unread = unread or info.unread\n', '' },
    { name = "a board whose file was not read shown connected", at = "40-stopped",
      'type(prefs) == "table" and prefs.loadError == nil then return session.mcu_id end', 'type(prefs) == "table" then return session.mcu_id end' },
    { name = "a connected board without a file not listed", at = "41-empty", file = "src/rfsuite/app/pages/settings/dashboard/model_list.lua",
      '      addConnected(records, MP)\n', '' },
    { name = "a name in capitals taken for another board", at = "43", file = "src/rfsuite/lib/model_preferences.lua",
      'string.match(string.lower(entry), "^', 'string.match(entry, "^' },
    { name = "a listing of whole paths not understood", at = "43-2", file = "src/rfsuite/lib/model_preferences.lua",
      'if not id and string.find(entry, "[/\\\\]") then', 'if false then' },
    { name = "a connected model with a broken file not opened", at = "44",
      'if record.error and record.mcuId ~= live then', 'if record.error then' },
    { name = "the themes walked for every question", at = "45",
      'if ui.themesByPath == nil or ui.themesIndexed ~= ui.themes then', 'if true then' },
    { name = "a board without a file not named by the session", at = "41-empty",
      '  name = session and session.modelName\n', '  name = nil\n' },
    { name = "stores not under their own name left out", at = "32-3", 'MP.listKnownModelIds(true)', 'MP.listKnownModelIds()', file = MODEL_LIST },
    { name = "the former file not read for the list", at = "33-7", 'legacy = form == "former"', 'legacy = false', file = MODEL_LIST },
    { name = "a cut off save not read for the list", at = "32", 'form == "unfinished" and record.path .. ".tmp" or record.path', 'record.path', file = MODEL_LIST },
    { name = "a large former file listed as unreadable", at = "33-7", '    if form ~= "store" then\n', '    if form ~= "store" and read then\n', file = MODEL_LIST },
    { name = "a store that stops every read loads for ever", at = "33-7", 'if record.reads <= STOPS_AT_ONE_STORE then', 'if true then', file = MODEL_LIST },
    { name = "an unreadable model that connects not read again", at = "44-2", 'and not records[i].error and not records[i].connectFirst then', 'and not records[i].connectFirst then' },
    { name = "a model to be connected first opened", at = "33-7", 'elseif record.connectFirst and record.mcuId ~= live then', 'elseif false then' },
    { name = "a model to be connected first not opened for its board", at = "32-3", 'elseif record.connectFirst and record.mcuId ~= live then', 'elseif record.connectFirst then' },
    { name = "a model that connected not read again", at = "32", 'and not records[i].error and not records[i].connectFirst then', 'and not records[i].error then' },
    { name = "the connected model's table keeps a failed save", at = "10c", '  for k, v in pairs(base) do dashboard[k] = v end\n', '' },
    { name = "a key a failed save added stays", at = "33-3 rollback new keys", '      if read then\n        local attempt, fresh = {}, nil\n', '      if read then\n        for _, edit in ipairs(changes) do d[edit.key] = edit.value end\n        local attempt, fresh = {}, nil\n' },
    { name = "the same model connected again not read again", at = "33-4", '  if live == nil then ui.jobLive = nil end\n', '' },
    { name = "a press stopped part way opens the model", at = "33-8", '          ui.record = record\n', '          ui.view = "model"\n          ui.record = record\n' },
    { name = "the pick named once only", at = "33-8", 'if type(target) == "table" and target.mcuId == record.mcuId then target.label', 'if type(target) == "table" and not ui.readFor then target.label' },
    { name = "the failed Reset's line kept after a Save", at = "33-3", '    -- A line left by a Reset that failed is answered by this save.\n    ui.notice = nil\n', '' },
    { name = "an unreadable file reported as a missing link", at = "34", 'if unreadable then return false, t(', 'if false then return false, t(' },
    { name = "a theme in pages judged without its page", at = "19", 'if type(theme.pages) ~= "table" or #theme.pages == 0 then', 'if true then' },
    { name = "a model connected while the others are read not asked again", at = "33-5", 'if CS.whichFile(record.path) == "store" then readRecord(record) end', '', file = MODEL_LIST },
    { name = "the list read in one pass", at = "33-5", '  if armed then\n    while not ui.job.step() do end\n  end\n', '  while not ui.job.step() do end\n' },
    { name = "the page not held against a lost link", at = "2", 'local M = { handlesDisconnect = true }', 'local M = {}' },
    { name = "the list not held against a lost link", at = "22", '    -- The list edits no model: a model picked before is not edited any more.\n', '    M.handlesDisconnect = nil\n' },
    { name = "the hold lost on Back from a model's page", at = "37", '    ui.dirty = false\n    if EditTarget then EditTarget.clear() end\n', '    ui.dirty = false\n    M.handlesDisconnect = nil\n    if EditTarget then EditTarget.clear() end\n' },
    { name = "the last characters of the id shown", at = "26", 'return string.sub(tostring(id or ""), 1, 8)', 'return string.sub(tostring(id or ""), -8)' },
    { name = "the same short id twice not told apart", at = "35", 'local whole = duplicates and duplicates[idKey(record)]', 'local whole = false' },
    { name = "the whole id on every namesake", at = "26", 'local whole = duplicates and duplicates[idKey(record)]', 'local whole = duplicates ~= nil' },
    { name = "a label wider than its row", at = "35", 'if nameW < MIN_NAME_W and textWidth(rowName, SMLSIZE) > nameW then', 'if false then' },
    { name = "the bar cuts the id of a long name", at = "36", 'local name = fitToWidth(ownName, SMLSIZE,\n    w - 16 - textWidth(bannerText .. ownId .. connectedText, SMLSIZE)) .. ownId', 'local name = ownName .. ownId' },
    { name = "the bar going back when a reading starts over", at = "29", '  if at < bar.at then bar.base = bar.shown end\n', '' },
    { name = "the bar short of its end once the order is made", at = "29", '  if ui.job and ui.job.done and ui.rows then return ui.rowsLive == connectedId() and 1 or ORDER_FROM end\n', '' },
    { name = "the bar full before the stores are read again", at = "29", 'return ui.rowsLive == connectedId() and 1 or ORDER_FROM end', 'return 1 end' },
    { name = "the next visit's bar going on from the last one", at = "29", 'ui.themes, ui.themeScan, ui.bar, ui.themesByPath, ui.themesIndexed = nil, nil, nil, nil, nil', 'ui.themes, ui.themeScan, ui.themesByPath, ui.themesIndexed = nil, nil, nil, nil' },
    { name = "a folder of the scan ending beside its own end", at = "3c", '    if at.entry > #at.entries then return src.to end\n', '', file = SCAN_LIB },
    { name = "the themes read in one call", at = "3c", 'if not ThemeLoad.ready(', 'ui.themes = ui.themes or DashboardLib.listThemes()\n  if not ThemeLoad.ready(' },
    { name = "the scan not let go after a stop", at = "29", 'if not ThemeLoad.ready(', 'if not ui.themes and not ThemeLoad.ready(' },
    { name = "a change of the connection asked for on every pass", at = "29", '    ui.askedFor = reason\n', '' },
    { name = "armed, the stores wait for a wakeup", at = "29", '    while not ui.job.step() do end\n', '' },
    { name = "armed, the order waits for a wakeup", at = "29", '    while ui.sort and not stepSort() do end\n', '' },
    { name = "a wakeup that takes no theme step", at = "1", 'if ThemeLoad and ThemeLoad.step(ui, ui.runtime and ui.runtime.requestRebuild) then return end', 'if ui.themeScan then return end' },
    { name = "a Save taken before the themes are read", at = "3c", 'if ui.view ~= "model" or not ui.themes then return true end', 'if ui.view ~= "model" then return true end' },
    { name = "a duplicate name not told apart", at = "1", 'if duplicates and duplicates[name] then', 'if false then' },
    { name = "Reset all keeps the model's theme", at = "2", 'if whole then\n      for _, k in ipairs(THEME_KEYS) do', 'if false then\n      for _, k in ipairs(THEME_KEYS) do' },
    { name = "a save without the model read for", at = "17", 'local function modelTable()\n  return EditTarget.tableFor(ui.readFor)', 'local function modelTable()\n  return select(2, EditTarget.current())' },
    { name = "back leaves without asking", at = "10c", 'if modelEdited() then', 'if false then' },
    { name = "a user theme row opened for a model not connected", at = "2b", 'if theme and not connected and not themeEditsOffline(theme) then', 'if false then' },
    { name = "the page not read again on return", at = "7", '    refreshModelHalf(id, prefs)\n  end\n', '  end\n' },
    { name = "phase-only themes not counted", at = "8-3", 'return record.modelTheme ~= nil or phaseThemeCount(record) > 0 or', 'return record.modelTheme ~= nil or' },
    { name = "phase-only themes not said", at = "8", 'if phaseThemeCount(record) > 0 then return', 'if false then return' },
    { name = "a missing phase theme not said", at = "8-2", 'for i = 1, phaseThemeCount(record) do chosen[#chosen + 1] = record.phaseThemes[i] end', '' },
    { name = "a torn first save listed as unreadable", at = "32-3", 'if record.unsettled then form = CS.whichFile(record.path) end', 'if record.unsettled then form = CS.whichFile(record.path) or "store" end', file = MODEL_LIST },
    { name = "the host's Save does not lead to the list", at = "32-2", '  if ctx and type(ctx.onSaved) == "function" then ctx.onSaved() end\n', '' },
    { name = "another view keeps the old one's scroll", at = "28d", 'local fn = ui.rebuildAtTop or (ctx and ctx.requestRebuild)', 'local fn = ctx and ctx.requestRebuild' },
    { name = "the host not asked where the page cannot", at = "32-2", '    if ui.askHost and ui.askHost({', '    if false and ui.askHost({' },
    { name = "the changes dropped before the host's answer", at = "32-2", 'saved = toList, discard = toList }) then', 'saved = toList, discard = toList }) then toList()' },
    { name = "no question, changes dropped", at = "9", '    -- Neither can ask -- armed, or a save under way: the page stays and says why.\n', '    do toList() return true end\n' },
    { name = "the list not sorted again", at = "26", 'if ui.job.done and ui.rows and (ui.rowsLive ~= live or ui.rowsLiveName ~= liveCraftName()) then', 'if ui.job.done and ui.rows and ui.rowsLiveName ~= liveCraftName() then' },
    { name = "the list not rebuilt on a connect", at = "26", '  elseif ui.rows and (ui.rowsLive ~= connectedId() or ui.rowsLiveName ~= liveCraftName()) then', '  elseif ui.rows and ui.rowsLiveName ~= liveCraftName() then' },
    { name = "the missing entry not restored", at = "11", 'nextPath = ui.notInstalled and ui.notInstalled[key] or nil', 'nextPath = nil' },
    { name = "a save drops a missing theme", at = "2", '        change(key, ui.config[key])', '        change(key, ui.notInstalled[key] and "nil" or ui.config[key])' },
    { name = "a new store not read on its first connect", at = "10b", '    if not known then\n', '    if false then\n' },
    { name = "a connect while reading not read again", at = "10b", 'if ui.job.done and live ~= nil and live ~= ui.jobLive then', 'if false then' },
    { name = "a failed save keeps the written values", at = "10c", '      if not ok then putBack(d, base) end\n', '' },
    { name = "the model page kept after leaving for the grid", at = "14", 'if not intoTheme then', 'if false then' },
    { name = "the model page not drawn again on a connection change", at = "3", 'if ui.view == "model" and ui.record and connectedId() ~= ui.builtLive', 'if false' },
    { name = "a row without a button measured for where it wraps", at = "28b", '    text = fitToWidth(name, SMLSIZE, w - textWidth(tail, SMLSIZE)) .. tail\n  }\n  return NOTE_LINE_H\n', '    text = fitToWidth(name, SMLSIZE, w - textWidth(tail, SMLSIZE)) .. tail\n  }\n  Controls.estimateWrappedTextHeight(name .. tail, w, SMLSIZE)\n  Controls.estimateWrappedTextHeight("Ag", w, SMLSIZE)\n  return NOTE_LINE_H\n' },
    { name = "the order made in the build at once", at = "29", 'local SORT_PER_PASS = 10', 'local SORT_PER_PASS = 100000' },
    { name = "a step past the last store", at = "16", 'if job.records ~= nil and job.read >= job.total then', 'if false then', file = MODEL_LIST },
    { name = "Save writes every key from the page", at = "17", 'if unsaved[key] or ui.config[key] ~= held[key] then', 'if true then' },
    { name = "a module the probe cannot ask refused", at = "19", 'local answer = true\n', 'local answer = false\n' },
    { name = "a missing phase theme has no settings row", at = "19", 'if not DashboardLib.getThemeByPath(ui.themes, path) then path = "system/default" end', '' },
    { name = "the bar loses the list's id", at = "18", 'ui.recordName, ui.recordId = rowName, rowSuffix', 'ui.recordName, ui.recordId = rowName, ""' },
    { name = "a missing entry dropped once replaced", at = "11", 'if fresh or not ui.notInstalled then ui.notInstalled = {} end', 'ui.notInstalled = {}' },
    { name = "the list drawn whole", at = "28b", 'local last = math.min(#ui.rows, page * ROWS_PER_PAGE)', 'local last = #ui.rows' },
    { name = "an older missing entry kept over the file's", at = "20", 'if value ~= "nil" and not DashboardLib.getThemeByPath(ui.themes, value) then', 'if value ~= "nil" and not DashboardLib.getThemeByPath(ui.themes, value) and not ui.notInstalled[key] then' },
    { name = "a cut row loses its id", at = "23", 'label = fitToWidth(rowName, SMLSIZE, nameW) .. suffix', 'label = fitToWidth(rowName .. suffix, SMLSIZE, labelW)' },
    { name = "the connected model's late name not shown", at = "24", 'if live ~= nil and record.mcuId == live and liveName ~= nil then record.name = liveName end', '' },
    { name = "Reset all drops the pending switch", at = "25", '    refreshModelHalf(ui.readFor, fresh, false, changes)', '    readModelHalf(ui.readFor, fresh)' },
    { name = "a stop while measuring text swallowed", at = "27", '      if (type(isStop) == "function" and isStop(w)) or string.find(tostring(w), "CPU limit", 1, true) then error(w, 0) end\n', '' },
    { name = "a store inserted twice after a stop", at = "29", 'if not (prev and prev.record == records[i]) then table.insert', 'if true then table.insert' },
    { name = "a name taken for a namesake when its own store comes again", at = "29", '  elseif first ~= record then', '  else' },
    { name = "an ordered list not asked for again", at = "29", '  elseif ui.job and ui.job.done and ui.rows and ui.listDrawn == false then', '  elseif false then' },
    { name = "the model's missing theme label cut at its remark", at = "31", 'label = notInstalledLabel(folderOf(stored), " (" .. t(i18n, "theme_not_installed", "not installed") .. ")",', 'label = (folderOf(stored) .. " (" .. t(i18n, "theme_not_installed", "not installed") .. ")") or notInstalledLabel("", "",' },
    { name = "the model's missing theme cut on half a UTF-8 character", at = "30", 'if not b or b < 0x80 or b >= 0xC0 then break end\n      n = n - 1\n    end\n    if textWidth(string.sub(folder', 'if true then break end\n      n = n - 1\n    end\n    if textWidth(string.sub(folder' },
    { name = "the model's missing theme dropped for the remark", at = "30", 'return string.sub(folder, 1, best) .. ELLIPSIS .. suffix', 'return ELLIPSIS .. suffix' },
    { name = "the model's theme selects at the default width", at = "2", 'lastW, lastComboW = w, math.max(172, math.floor((tonumber(w) or 0) * COMBO_SHARE))', 'lastW, lastComboW = w, 172' },
    { name = "the tile only with themes", at = "12", '      entries, modelEntries, menus = first, firstModel, firstMenus', '      if #found == 0 then first, firstMenus = {}, {} end\n      entries, modelEntries, menus = first, firstModel, firstMenus', file = BUILDER },
  }
  -- The code as it is first: a check that fails without any change would count every change as caught.
  local clean, cleanErr = pcall(run)
  if not clean or failures > 0 then
    print(string.format("FAIL self-test: %d of %d checks fail without a change%s", failures, checks, clean and "" or (" (raised: " .. tostring(cleanErr) .. ")")))
    Stubs.releaseCard()
    os.exit(1)
  end
  local keep = keepGlobals()
  local bad = 0
  for _, m in ipairs(MUTATIONS) do
    mutation = { m[1], m[2], file = m.file }
    failures, checks = 0, 0
    -- Loaded once by itself first: a change that does not apply or compile is no catch, whatever check
    -- fails after it, since the code under test may swallow that error.
    local applies, setupErr = pcall(sourceChunk, mutation.file or PAGE, "@self-test")
    local ok, err = true, nil
    mutation.handedOut = nil
    if applies then ok, err = runFor(m.at) end
    keep()
    if applies and not mutation.handedOut then applies, setupErr = false, "the changed source was never loaded" end
    print(string.format("self-test %s: %s", m.name, failures > 0 and "caught by case " .. tostring(caughtBy) .. ((m.at ~= nil and m.at ~= caughtBy) and ", not by " .. m.at or "")
      or "NOT caught" .. (ok and "" or " (raised: " .. tostring(err) .. ")")))
    -- Caught is a check that failed. A raise alone is not: the change may not compile or apply.
    if not applies then print("  not set up: " .. tostring(setupErr)) end
    if not applies or failures == 0 then bad = bad + 1 end
  end
  -- The code as it is once more: a case stopped part way must have left nothing behind that fails another.
  mutation, failures, checks = nil, 0, 0
  local still, stillErr = pcall(run)
  if not still or failures > 0 then
    print("FAIL self-test: " .. failures .. " checks fail without a change after the changes were run (" .. tostring(stillErr) .. ")")
    bad = bad + 1
  end
  Stubs.releaseCard()
  if bad > 0 then
    print("FAIL self-test: " .. bad .. " mutation(s) passed every check")
    os.exit(1)
  end
  os.exit(0)
end

local ran, raised = xpcall(run, debug.traceback)
Stubs.releaseCard()
if not ran then error(raised, 0) end
if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
