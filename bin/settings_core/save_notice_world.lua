-- The real host with its save notice on the accounting stubs, for the tests of what a pilot reads after a Save:
--   local _ENV = assert(loadfile("bin/settings_core/save_notice_world.lua"))()
--   boot()
local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]settings_core$") or (dir .. "/../..") end
end
local root = ROOT
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 " .. tostring(arg[0]) .. " [--source-root <checkout>]\n")
  os.exit(2)
end

local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local function group(name, run)
  local beforeChecks, beforeFailures = checks, failures
  local ok, err = pcall(run)
  if not ok then check(false, name, err) end
  print(string.format("%s: %d checks, %d failures", name, checks - beforeChecks, failures - beforeFailures))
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

local function strings(node, out, seen)
  seen = seen or {}
  if seen[node] then return out end
  seen[node] = true
  for _, value in pairs(node) do
    if type(value) == "string" then
      out[#out + 1] = value
    elseif type(value) == "table" then
      strings(value, out, seen)
    end
  end
  return out
end

local unknown = "@i18n(app.save_reason.unknown)@"
local expected = {
  descriptor = unknown,
  busy = "@i18n(app.save_reason.busy)@",
  armed = "@i18n(app.model_armed_save_blocked)@",
  payload = "@i18n(app.save_reason.payload)@",
  invalid_payload = "@i18n(app.save_reason.payload)@",
  msp_runtime_unavailable = unknown,
  msp_queue_unavailable = unknown,
  noqueue = unknown,
  no_session = unknown,
  config_unavailable = unknown,
  pid_config_unavailable = unknown,
  rc_config_unavailable = unknown,
  other_board = "@i18n(app.save_reason.other_board)@",
  arming_block = "@i18n(app.save_reason.arming_block)@",
  fc_unanswered = "@i18n(app.save_reason.fc_unanswered)@",
  read_pending = unknown,
  loaded_data_missing = "@i18n(app.save.read_required)@",
  read_failed = "@i18n(app.read_failed)@",
  write_unconfirmed = "@i18n(app.save_reason.write_unconfirmed)@",
  write_refused = "@i18n(app.save_reason.write_refused)@",
  write_not_sent = "@i18n(app.save_reason.write_not_sent)@",
  read_required = "@i18n(app.save.read_required)@",
  cancelled = "@i18n(app.save_reason.cancelled)@",
  page_changed = "@i18n(app.save.page_changed)@",
  armed_unknown = "@i18n(widgets.dashboard.inflight_fc_arm_unknown)@",
  profile_changed = "@i18n(app.save.profile_changed)@",
  made_up_token = unknown,
  ["MSP write failed"] = unknown
}

local Stubs, Home, state, reportSave, pipeline, buildUI
local function draw()
  Stubs.lvgl.trees = {}
  buildUI()
  return strings(Stubs.lvgl.trees, {})
end

local function shows(all, text)
  for _, value in ipairs(all) do
    if string.find(value, text, 1, true) then return true end
  end
  return false
end

local function checkNotice(all, raw, marker, label)
  check(shows(all, marker), label .. " sentence on screen", marker)
  -- The unpackaged sources show markers themselves. Their keys may contain the raw token
  -- (e.g. save_reason.busy); strip markers before checking for visible raw text.
  local literal = {}
  for _, value in ipairs(all) do
    literal[#literal + 1] = string.gsub(value, "@i18n%([^%)]+%)@", "")
  end
  check(not shows(literal, raw), label .. " raw reason off screen", raw)
end

local function readSource(path)
  local file = assert(io.open(root .. "/" .. path, "rb"))
  local source = file:read("*a")
  file:close()
  return (string.gsub(source, "\r\n", "\n"))
end

local reasonPath = "lib/settings_core/save_reasons.lua"
local function reasonsCached()
  return _G.rfsuite.modules[_G.rfsuite.paths.core .. "/" .. reasonPath] ~= nil
end

local function unchanged(outcome, original)
  for k, v in pairs(original) do
    if outcome[k] ~= v then return false end
  end
  for k, v in pairs(outcome) do
    if original[k] ~= v then return false end
  end
  return true
end

local env

-- Starts the host. `before` runs once the suite's loader is there and nothing of the host is loaded yet.
local function boot(before)
  Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
  local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()
  Stubs.clearCard()
  Stubs.install(root); FC.install(Stubs); Stubs.reset(); FC.reset()
  Stubs.installTool()
  if before then before() end
  Home = assert(loadfile(root .. "/src/rfsuite/ui/home.lua"))()
  Home.init({})
  for _ = 1, 40 do Stubs.tick(); Home.run(0) end
  state = assert(find(Home.run, "state"), "home state missing")
  -- The pages under test are not all in the menu of a new pilot.
  state.menu.setUserLevel(3)
  buildUI = assert(find(Home.run, "M")).buildUI
  reportSave = assert(find(buildUI, "reportSaveOutcome"), "home reportSaveOutcome missing")
  pipeline = assert(find(Home.run, "SavePipeline"), "home save pipeline missing")
  state.initialLoad = false
  env.Stubs, env.Home, env.state, env.reportSave, env.pipeline, env.buildUI = Stubs, Home, state, reportSave, pipeline, buildUI
end

-- Pages that write the radio's file: one write for each Save, and the host's own words for how it ended.
local function written(prefs)
  local lines = {}
  for name, section in pairs(prefs) do
    if type(section) == "table" then for key, value in pairs(section) do lines[#lines + 1] = name .. "." .. tostring(key) .. "=" .. tostring(value) end end
  end
  table.sort(lines)
  return table.concat(lines, "\n")
end

local function radioPages(pages)
  local changedPages = 0
  for _, path in ipairs(pages) do
    local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(root .. "/src/rfsuite/app/pages/" .. path .. "/page.lua"))())
    local ctx = { preferences = state.preferences, i18n = state.i18n, reportSave = reportSave }
    page.onReload(ctx)
    if path == "settings/dashboard/theme" then
      -- A Save is available only after the installed themes have been read.
      local ui = assert(find(page.onSave, "ui"))
      ui.themes = {}
    end
    for _, ok in ipairs({ true, false }) do
      -- Every Save writes the file, also of an unedited page: an earlier write that failed leaves
      -- its values in the preferences table, where they look stored.
      local writes = 0
      ctx.savePreferences = function()
        writes = writes + 1
        if ok then return true end
        return false, "card/path"
      end
      state.saveOutcome = nil
      page.onSave(ctx)
      local expectedMessage = ok and "@i18n(app.save.done_message)@"
        or "@i18n(app.pages.settings_dashboard_settings.store_write_failed)@"
      check(writes == 1, path .. " writes once")
      check(state.saveOutcome and state.saveOutcome.message == expectedMessage, path .. " common message", tostring(ok))
      check(state.saveOutcome and (state.saveOutcome.clearAt ~= nil) == ok, path .. " common dismissal", tostring(ok))
    end
    -- A save that was stopped may be in the file: not told as "not saved".
    if path ~= "settings/audio/events/connect" then
      ctx.savePreferences = function() return false, "CPU limit", "unconfirmed" end
      state.saveOutcome = nil
      page.onSave(ctx)
      check(state.saveOutcome and state.saveOutcome.message == "@i18n(app.save.radio_unconfirmed)@",
        path .. " unconfirmed message", state.saveOutcome and state.saveOutcome.message)
    end
    -- What the card has refused is on the page only: discarded there, it must not go out with the next save of another page.
    local ui = find(page.onSave, "ui")
    if ui and type(ui.config) == "table" then
      for key, value in pairs(ui.config) do if type(value) == "boolean" then ui.config[key] = not value end end
      ui.dirty = true
      local before, tried = written(state.preferences), nil
      ctx.savePreferences = function() tried = written(state.preferences) return false, "io", "refused" end
      page.onSave(ctx)
      check(tried ~= nil and written(state.preferences) == before, path .. " leaves nothing of a refused save in the settings")
      if tried ~= before then changedPages = changedPages + 1 end
    end
    if page.onClose then page.onClose() end
  end
  check(changedPages > 0, "a changed value was among them (control)", changedPages)
end

local function finish()
  if Stubs then Stubs.releaseCard() end
  print(string.format("%d checks, %d failures", checks, failures))
  os.exit(failures == 0 and 0 or 1)
end

env = setmetatable({
  check = check,
  group = group,
  find = find,
  strings = strings,
  draw = draw,
  shows = shows,
  checkNotice = checkNotice,
  readSource = readSource,
  reasonsCached = reasonsCached,
  unchanged = unchanged,
  root = root,
  unknown = unknown,
  expected = expected,
  reasonPath = reasonPath,
  boot = boot,
  radioPages = radioPages,
  finish = finish,
}, { __index = _G, __newindex = _G })
-- Filled by boot().
for _, name in ipairs({ "Stubs", "Home", "state", "reportSave", "pipeline", "buildUI" }) do rawset(env, name, false) end
return env
