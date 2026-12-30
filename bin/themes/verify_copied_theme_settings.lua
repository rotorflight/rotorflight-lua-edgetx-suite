-- A pilot's own theme under RFSUITE/user/dashboard is usually a copy of a shipped one, taken from an earlier version: its
-- configure.lua loads and saves by itself, through the settings library, the edit target and the field form of the suite.
-- It has to go on working. Two editors as they were shipped before the shared settings core (bin/themes/fixtures/) run here
-- unchanged as user themes, through the real settings page, on real settings files: Default, whose pages come from the field
-- form, and Deck, one long page of its own. Beside them run two themes that load and save through what the settings page
-- hands them (settings/dashboard/theme_options.lua): the ports of @SRB-RC and, for the voltage range, of RF Status.
-- Run from the repository root:
--
--   lua5.3 bin/themes/verify_copied_theme_settings.lua [--verbose]

local verbose = arg[1] == "--verbose"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  elseif verbose then print("ok   " .. label) end
end
local function bytes(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local MCU, OTHER = "0123456789ABCDEF01234567", "FEDCBA9876543210FEDCBA98"
local THEMES = { default = { pages = { "look", "preflight" } }, deck = { pages = { "look" } },
  ["srb-rc"] = { pages = { "look", "preflight", "keys" }, port = true }, rfstatus = { pages = { "look", "preflight" }, port = true } }
local w

local function newWorld(theme)
  Stubs.install(".")
  Stubs.installTool()
  Stubs.reset()
  Stubs.clearCard()
  _G.fstat = function(path)
    local text = bytes(path)
    return text and { size = #text } or nil
  end
  local user, core = _G.rfsuite.paths.user, _G.rfsuite.paths.core
  local folder = user .. "/dashboard/mine"
  _G.mkdir(user)
  _G.mkdir(user .. "/dashboard")
  _G.mkdir(folder)
  -- The copy: every file of the shipped theme, and the editor of the earlier version.
  local port = THEMES[theme].port
  local shipped = port and "bin/themes/fixtures/" .. theme .. "/" or "src/rfsuite/widgets/dashboard/themes/" .. theme .. "/"
  local list = io.popen("ls -1 " .. shipped)
  for name in list:lines() do
    if string.sub(name, -4) == ".lua" then
      local out = assert(io.open(folder .. "/" .. name, "wb"))
      out:write(assert(bytes(name == "configure.lua" and not port and "bin/themes/fixtures/copied_" .. theme .. "_configure.lua" or shipped .. name)))
      out:close()
    end
  end
  list:close()
  w = { folder = folder }
  w.Prefs = _G.rfsuite.require("lib/preferences.lua")
  w.MP = _G.rfsuite.require("lib/model_preferences.lua")
  for _, id in ipairs({ MCU, OTHER }) do
    assert(w.MP.saveByMcuId(id, { dashboard = { overrides = true, model_theme_preflight = "user/mine" }, craft = { name = id },
      battery = { pack1_capacity = 5000 }, setup_wizard = { done = true } }))
  end
  local session = _G.rfsuite.session
  session.mcu_id = MCU
  session.modelPreferences, session.modelPreferencesFile = w.MP.loadByMcuId(MCU, true)
  w.radio = w.Prefs.load()
  w.radio.dashboard = w.radio.dashboard or {}
  w.radio.general.save_confirm = true
  assert(w.Prefs.save(w.radio))
  _G.rfsuite.preferences = w.radio
  w.modelPath, w.otherPath, w.radioPath = w.MP.buildPath(MCU), w.MP.buildPath(OTHER), w.Prefs.getPath()
  local init = assert(loadScript(folder .. "/init.lua"))()
  w.theme = { id = 1, path = "user/mine", name = "Mine", source = "user", folder = "mine", configurePath = folder .. "/configure.lua",
    pages = init.pages }
  -- The stub card lists no folder; the list of themes is this one.
  local realLoad = _G.loadScript
  _G.loadScript = function(path, ...)
    local chunk = realLoad(path, ...)
    if chunk and path == core .. "/app/pages/settings/dashboard/lib.lua" then
      return function(...)
        local lib = chunk(...)
        lib.listThemes = function() return { w.theme } end
        return lib
      end
    end
    return chunk
  end
  w.i18n = { t = function(key)
    local node = w.english
    for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
    return type(node) == "string" and node or key
  end }
  w.english = dofile("src/rfsuite/i18n/en.lua")
end

local function hex(s) return (string.gsub(s, ".", function(c) return string.format("%02x", string.byte(c)) end)) end
local function open(scope, page)
  w.menuId = "settings_dashboard_" .. (scope == "model" and "model_" or "settings_") .. hex("user/mine") .. "_" .. page .. "_page"
  w.page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/settings/dashboard/settings/page.lua"))())
  w.reports = {}
end
local function context(more)
  local ctx = { x = 0, y = 0, w = 800, h = 400, children = {}, preferences = w.radio, i18n = w.i18n, requestRebuild = function() end,
    menu = { getCurrentMenuId = function() return w.menuId end },
    savePreferences = function()
      w.radioWrites = (w.radioWrites or 0) + 1
      if w.refuse then return false, "write" end
      return w.Prefs.save(w.radio)
    end,
    reportSave = function(outcome) w.reports[#w.reports + 1] = outcome end }
  for k, v in pairs(more or {}) do ctx[k] = v end
  return ctx
end
local function build()
  local ctx = context()
  w.page.build(ctx)
  return ctx.children
end
-- The last control of the page that can take another value, moved one step as the pilot does.
local function edit(children)
  for i = #children, 1, -1 do
    local c = children[i]
    if type(c.set) == "function" and type(c.get) == "function" then
      local at = c.get()
      if c.type == "numberEdit" then
        local to = at < c.max and at + 1 or at - 1
        c.set(to)
        return i, to
      elseif c.type == "choice" and type(c.values) == "table" and #c.values > 1 then
        local to = at % #c.values + 1
        c.set(to)
        return i, to
      end
    end
  end
  error("the page has no control to edit")
end
local function save()
  w.reports = {}
  w.radioWrites = 0
  w.page.onSave(context())
end
local function own(dashboard)
  local n, out = 0, {}
  for k, v in pairs(dashboard or {}) do if string.sub(k, 1, 14) == "cfg_user_mine_" then n = n + 1; out[k] = v end end
  return n, out
end
local function stored(id) return (w.MP.loadByMcuId(id, true)) end

for theme, spec in pairs(THEMES) do
  for _, page in ipairs(spec.pages) do
    for _, scope in ipairs({ "standard", "model" }) do
      local label = "copied " .. theme .. ", page " .. page .. ", " .. scope .. " values: "
      newWorld(theme)
      open(scope, page)
      local ok, children = pcall(build)
      check(ok, label .. "the page opens", children)
      if ok then
        local other, model = bytes(w.otherPath), bytes(w.modelPath)
        check(w.page.savesModelFile() == (scope == "model"), label .. "the host knows whether the model's file is written")
        local at, to = edit(children)
        children = build()
        check(children[at] and children[at].get and children[at].get() == to, label .. "the edit stands on the page")
        save()
        check(#w.reports == 1 and w.reports[1].ok == true, label .. "one notice, saved", #w.reports .. " notice(s), " .. tostring(w.reports[1] and w.reports[1].message))
        check(w.reports[1] and not string.find(tostring(w.reports[1].title) .. tostring(w.reports[1].message), "app.pages", 1, true),
          label .. "the notice is a text, not its key", w.reports[1] and w.reports[1].title)
        local radio, kept = w.Prefs.load(), stored(MCU)
        check(own(scope == "model" and kept.dashboard or radio.dashboard) > 0, label .. "the values are in their file")
        check(own(scope == "model" and radio.dashboard or kept.dashboard) == 0, label .. "and not in the other one")
        check(radio.general.save_confirm == true, label .. "the radio's other settings stay")
        check(kept.battery.pack1_capacity == 5000 and kept.setup_wizard.done == true and kept.craft.name == MCU, label .. "the model's other settings stay")
        check(bytes(w.otherPath) == other, label .. "another model's file is not touched")
        if scope == "standard" then check(bytes(w.modelPath) == model, label .. "nor is the connected one's") end

        -- Reload, and the page opened again after a restart of the radio: the saved value is there.
        w.page.onReload(context())
        children = build()
        check(children[at] and children[at].get and children[at].get() == to, label .. "the value after a reload")
        _G.rfsuite.session.modelPreferences, _G.rfsuite.session.modelPreferencesFile = w.MP.loadByMcuId(MCU, true)
        w.radio = w.Prefs.load()
        _G.rfsuite.preferences = w.radio
        open(scope, page)
        children = build()
        check(children[at] and children[at].get and children[at].get() == to, label .. "the value after a restart")

        -- A card that refuses the radio's file: one notice that says so, and the next Save stores the edit.
        at, to = edit(children)
        w.refuse = true
        save()
        check(#w.reports == 1 and w.reports[1].ok ~= true, label .. "a refused write: one notice, not saved", #w.reports)
        w.refuse = nil
        save()
        check(#w.reports == 1 and w.reports[1].ok == true, label .. "the next Save goes through", #w.reports)
        open(scope, page)
        children = build()
        check(children[at] and children[at].get and children[at].get() == to, label .. "and has stored the edit")

        -- Another board connects between the reading and the Save: its file gets nothing of this one.
        if scope == "model" then
          edit(children)
          _G.rfsuite.session.mcu_id = OTHER
          _G.rfsuite.session.modelPreferences, _G.rfsuite.session.modelPreferencesFile = w.MP.loadByMcuId(OTHER, true)
          local first = bytes(w.modelPath)
          save()
          check(own(stored(OTHER).dashboard) == 0 and bytes(w.modelPath) == first, label .. "another board connected: no file gets the values")
          check(#w.reports == 1 and w.reports[1].ok ~= true, label .. "another board connected: one notice, not saved", #w.reports)
        end
      end
    end
  end
end

-- Another model picked from the list while MCU's board is connected: its file alone gets the values. The radio's settings are
-- not written either, since that would make the dashboard, which draws the connected model, load everything again.
for theme in pairs(THEMES) do
  local label = "copied " .. theme .. ", a model picked that is not connected: "
  newWorld(theme)
  assert(_G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua").set(OTHER, w.otherPath))
  open("model", "look")
  local children = build()
  local at, to = edit(children)
  local radio, connected = bytes(w.radioPath), bytes(w.modelPath)
  save()
  check(#w.reports == 1 and w.reports[1].ok == true, label .. "one notice, saved", #w.reports .. " " .. tostring(w.reports[1] and w.reports[1].message))
  check(own(stored(OTHER).dashboard) > 0, label .. "its file has the values")
  check(bytes(w.modelPath) == connected, label .. "the connected model's file is not touched")
  check(w.radioWrites == 0 and bytes(w.radioPath) == radio, label .. "the radio's settings are not written", w.radioWrites)
  open("model", "look")
  children = build()
  check(children[at] and children[at].get and children[at].get() == to, label .. "the value is read back from its file")
end

-- A page built, its module thrown away by a Reload that was stopped before the next build, and then Save: what stands on the page
-- is not what the new module holds, so nothing is stored.
for theme in pairs(THEMES) do
  local label = "copied " .. theme .. ", a Save between a Reload and the build behind it: "
  newWorld(theme)
  open("standard", "look")
  edit(build())
  w.page.onReload(context())
  local before = bytes(w.radioPath)
  w.reports = {}
  local ok, why = w.page.onSave(context())
  check(type(why) == "string" and not (w.reports[1] and w.reports[1].ok), label .. "refused, with a reason", why or ok)
  check(bytes(w.radioPath) == before, label .. "nothing written")
end

-- A copy of Deck keeps the battery's two rows: they come out of the shipped theme's list, and its settings page saves plain
-- numbers, which the theme draws as they are -- the pair every copy was saved with before the radio had one, too.
do
  newWorld("deck")
  local lib = _G.rfsuite.require("app/pages/settings/dashboard/lib.lua")
  local Common = _G.rfsuite.require("widgets/dashboard/themes/deck/common.lua")
  local function rows()
    local out = {}
    for _, c in ipairs(build()) do if c.type == "numberEdit" then out[#out + 1] = c end end
    return out
  end
  local function drawn()
    local radio = w.Prefs.load()
    local low, critical = Common.fuelSteps({ themeConfig = lib.getThemeConfig(radio, "user/mine", {}, nil), fuelLevels = { low = 60, critical = 50 } })
    return low .. " " .. critical
  end
  check(drawn() == "60 50", "copied deck: with nothing stored it is drawn at the radio's battery levels", drawn())
  open("standard", "look")
  local fields = rows()
  check(#fields == 2, "copied deck: the page has the battery's two rows", #fields)
  if #fields == 2 then
    fields[1].set(40) fields[2].set(25)
    save()
    check(#w.reports == 1 and w.reports[1].ok == true and drawn() == "40 25", "copied deck: the levels set there are drawn", drawn())
    open("standard", "look")
    fields = rows()
    check(fields[1].get() == 40 and fields[2].get() == 25, "copied deck: and read back", fields[1].get() .. " " .. fields[2].get())
    fields[1].set(20) fields[2].set(0)
    save()
    check(drawn() == "20 0", "copied deck: 20 % and 0 % are its own like any other pair", drawn())
  end
end

-- The voltage range changed, another option stored first: the range is stored by the save that brings it.
do
  newWorld("rfstatus")
  local lib = _G.rfsuite.require("app/pages/settings/dashboard/lib.lua")
  lib.setEditScope("standard")
  local ctx = context()
  _G.rfsuite.require("app/pages/settings/dashboard/theme_options.lua").new(lib, w.theme)(ctx)
  w.reports, w.radioWrites = {}, 0
  local range = "cfg_user_mine_v_min"
  ctx.options.load({ v_min = 18, v_max = 25.2, warn = 90 })
  ctx.options.save({ v_min = 18, v_max = 25.2, warn = 90 })
  check(w.radio.dashboard[range] == nil and w.radio.dashboard.cfg_user_mine_warn == 90, "options: a range nobody changed is not stored")
  ctx.options.voltageEdited()
  ctx.options.save({ warn = 91 })
  check(w.radio.dashboard[range] == nil, "options: a save without the range does not store it")
  w.refuse = true
  ctx.options.save({ v_min = 19, v_max = 25.2 })
  w.refuse = nil
  w.radio.dashboard[range] = nil
  ctx.options.save({ v_min = 19, v_max = 25.2 })
  check(w.Prefs.load().dashboard[range] == 19, "options: the changed range is stored behind another save and a refused one")
  w.radio.dashboard[range] = 20
  ctx.options.save({ v_min = 19, v_max = 25.2 })
  check(w.radio.dashboard[range] == 20, "options: stored once, the range is not taken for changed again")
  check(#w.reports == 5, "options: each save has told its outcome", #w.reports)
  lib.setEditScope(nil)
end

-- Every text the two editors name is still there, in both languages.
for _, lang in ipairs({ "en", "de" }) do
  local texts = dofile("src/rfsuite/i18n/" .. lang .. ".lua")
  local named = 0
  for _, theme in ipairs({ "default", "deck" }) do
    for key in string.gmatch(bytes("bin/themes/fixtures/copied_" .. theme .. "_configure.lua"), 'i18n%.t%("([%w_%.]+)"%)') do
      named = named + 1
      local node = texts
      for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
      check(type(node) == "string", lang .. ": the text " .. key .. " of a copied theme is there")
    end
  end
  check(named > 8, lang .. ": the texts the editors name were read", named)
end

Stubs.releaseCard()
print(string.format("copied theme settings: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
