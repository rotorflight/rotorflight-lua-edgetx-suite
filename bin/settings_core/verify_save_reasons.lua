-- Exercise refused saves through the real host, page and pipeline on the accounting stubs.
--   lua5.3 bin/settings_core/verify_save_reasons.lua [--source-root <checkout>]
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
  io.stderr:write("usage: lua5.3 bin/settings_core/verify_save_reasons.lua [--source-root <checkout>]\n")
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
  fc_unanswered = "@i18n(app.save_reason.fc_unanswered)@",
  read_pending = unknown,
  loaded_data_missing = unknown,
  read_required = unknown,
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

group("a", function()
  Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
  local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()
  Stubs.clearCard()
  Stubs.install(root); FC.install(Stubs); Stubs.reset(); FC.reset()
  Stubs.installTool()
  local requireModule = _G.rfsuite.require
  local reasonLoads = 0
  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/save_reasons.lua" then reasonLoads = reasonLoads + 1 end
    return requireModule(path, ...)
  end
  Home = assert(loadfile(root .. "/src/rfsuite/ui/home.lua"))()
  Home.init({})
  for _ = 1, 40 do Stubs.tick(); Home.run(0) end
  state = assert(find(Home.run, "state"), "home state missing")
  buildUI = assert(find(Home.run, "M")).buildUI
  reportSave = assert(find(buildUI, "reportSaveOutcome"), "home reportSaveOutcome missing")
  pipeline = assert(find(Home.run, "SavePipeline"), "home save pipeline missing")
  state.initialLoad = false
  check(reasonLoads == 0, "a startup does not load save reasons")
  reportSave({ ok = true, title = "Saved", message = "busy" })
  check(state.saveOutcome and state.saveOutcome.message == "busy", "a success passes unchanged",
    state.saveOutcome and state.saveOutcome.message)
  check(reasonLoads == 0, "a success does not load save reasons")

  local logs = {}
  local log = _G.rfsuite.Log or {}
  local emit = log.emit
  _G.rfsuite.Log = log
  log.emit = function(tag, msg, level)
    if level == "warn" then logs[#logs + 1] = { tag = tag, message = msg } end
  end
  for raw, marker in pairs(expected) do
    logs = {}
    local outcome = { ok = false, title = "Not saved", message = raw }
    reportSave(outcome)
    check(unchanged(outcome, { ok = false, title = "Not saved", message = raw }), "a outcome unchanged: " .. raw)
    check(not reasonsCached(), "a module released: " .. raw)
    checkNotice(draw(), raw, marker, "a " .. raw)
    if marker == unknown then
      check(#logs == 1 and logs[1].tag == "rfsuite.save"
        and logs[1].message == "save notice: no sentence for " .. raw, "a generic reason logged once: " .. raw)
    else
      check(#logs == 0, "a known reason does not log again: " .. raw)
    end
  end
  check(reasonLoads > 0, "a refusal loads save reasons (control)")
  local before = reasonLoads
  reportSave({ ok = false, message = "busy" })
  check(reasonLoads == before + 1 and not reasonsCached(), "a next refusal loads and releases the module")
  logs = {}
  reportSave({ ok = false, title = "Not saved", reason = "busy" })
  check(shows(draw(), expected.busy), "a reason named by the caller gets its sentence")
  check(#logs == 0, "a known named reason does not log again")
  local pageError = "x/page.lua:3: boom"
  reportSave({ ok = false, title = "Not saved", message = pageError, pageError = true })
  checkNotice(draw(), pageError, unknown, "a raised page error")
  logs = {}
  local own = "Read the ESC before saving."
  reportSave({ ok = false, title = "Not saved", message = own })
  check(shows(draw(), own), "a page sentence on screen (control)")
  check(#logs == 0, "a page sentence does not log a replacement")
  own = "Time 12:34:56"
  reportSave({ ok = false, title = "Not saved", message = own })
  check(shows(draw(), own), "a page sentence containing a time passes unchanged")
  check(#logs == 0, "a page sentence containing a time does not log a replacement")

  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/save_reasons.lua" then return nil, "load failed" end
    return requireModule(path, ...)
  end
  for _, outcome in ipairs({
    { ok = false, title = "Not saved", message = "busy" },
    { ok = false, title = "Not saved", message = pageError, pageError = true }
  }) do
    state.saveOutcome = nil
    local raw = outcome.message
    local ok, err = pcall(reportSave, outcome)
    check(ok, "a failed module load leaves reportSave callable", err)
    check(state.saveOutcome and state.saveOutcome.message == raw, "a failed module load preserves the notice", raw)
    check(shows(draw(), raw), "a failed module load preserves the text on screen", raw)
  end
  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/save_reasons.lua" then error("load failed", 0) end
    return requireModule(path, ...)
  end
  state.saveOutcome = nil
  local ok, err = pcall(reportSave, { ok = false, title = "Not saved", message = "busy" })
  check(ok and state.saveOutcome and state.saveOutcome.message == "busy", "a raised load error preserves the notice", err)
  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/save_reasons.lua" then return {} end
    return requireModule(path, ...)
  end
  state.saveOutcome = nil
  ok, err = pcall(reportSave, { ok = false, title = "Not saved", message = "busy" })
  check(ok and state.saveOutcome and state.saveOutcome.message == "busy", "an incomplete module preserves the notice", err)
  _G.rfsuite.require = function(path, ...)
    if path == "lib/settings_core/save_reasons.lua" then error("CPU limit", 0) end
    return requireModule(path, ...)
  end
  ok, err = pcall(reportSave, { ok = false, title = "Not saved", message = "busy" })
  check(ok and state.saveOutcome and state.saveOutcome.message == "busy", "a CPU limit stop preserves the notice", err)
  log.emit = emit
  _G.rfsuite.require = requireModule
  reportSave({ ok = false, message = "busy" })
  check(state.saveOutcome and state.saveOutcome.message == expected.busy, "a refusal after load failures tries again")
  check(not reasonsCached(), "a module released after recovery")
end)

group("b", function()
  assert(reportSave and pipeline, "home setup failed")
  local page = assert(loadfile(root .. "/src/rfsuite/app/pages/setup/controls/beepers/configuration/page.lua"))()
  -- Load the real dependencies and give the page the state of a completed configuration read.
  -- The test is about the write refusal, so there is no need to emulate a beeper read reply.
  assert(find(page.wakeup, "ensureDeps"))()
  local ui = assert(find(page.onSave, "ui"))
  ui.runtime.readComplete = true
  check(page.canSave(), "b beeper page ready to save")
  local runtime = assert(find(page.wakeup, "MspRuntime"))
  local mspState = runtime.getState()
  local queue = mspState.queue
  mspState.queue = nil
  pipeline.reset()
  local ok, reason = pipeline.start({ steps = {} })
  check(ok == false and reason == "msp_queue_unavailable", "b real pipeline refuses the missing queue", reason)
  state.saveOutcome = nil
  local result = page.onSave({ i18n = state.i18n, reportSave = reportSave })
  check(result == false and state.saveOutcome ~= nil, "b real page reports refusal")
  check(not pipeline.isActive(), "b no pipeline run was started")
  checkNotice(draw(), "msp_queue_unavailable", expected.msp_queue_unavailable, "b beeper page")
  mspState.queue = queue
end)

-- The pipeline's own notice: a run the identity read ended shows that reason's sentence, any other
-- failure keeps the notice's own message.
group("f", function()
  assert(pipeline and buildUI, "home setup failed")
  local getProgress = pipeline.getProgress
  local failedMessage = "@i18n(app.save.failed_message)@"
  local function terminal(reason)
    pipeline.getProgress = function()
      return { phase = "outcome", status = "failed", result = { reason = reason, saved = false }, done = 1, total = 1,
        fraction = 1, indeterminate = false, saved = false, dismissible = true, terminal = true }
    end
    local all = draw()
    pipeline.getProgress = getProgress
    return all
  end
  for _, reason in ipairs({ "fc_unanswered", "other_board", "profile_changed" }) do
    local all = terminal(reason)
    checkNotice(all, reason, expected[reason], "f pipeline notice " .. reason)
    check(not shows(all, failedMessage), "f pipeline notice " .. reason .. " replaces the generic line")
    check(not reasonsCached(), "f module released: " .. reason)
  end
  local all = terminal(nil)
  check(shows(all, failedMessage), "f a failure without a reason keeps the notice's line (control)")
  all = terminal("made_up_token")
  check(shows(all, failedMessage), "f an unknown reason keeps the notice's line")
end)

-- Stops in reportSaveOutcome outside the conversion are the same as on master. Count every
-- instruction from the call to the conversion's protected body through its return, including
-- instructions in the real loader, mapping, logger and cache release. The wrapper's instructions
-- before entering pcall and after it returns necessarily lie outside that protected call.
local function stopConversionAt(convert, outcome, at)
  local fired, entered, used = false, false, 0
  local body
  local function hook(event)
    if event == "call" then
      local parent = debug.getinfo(3, "f")
      local caller = debug.getinfo(4, "f")
      if parent and parent.func == pcall and caller and caller.func == convert then
        body = debug.getinfo(2, "f").func
        entered = true
        debug.sethook(hook, "r", 1)
      end
    elseif event == "count" then
      used = used + 1
      if used == at then
        fired = true
        debug.sethook()
        error("CPU limit", 0)
      end
    elseif event == "return" and debug.getinfo(2, "f").func == body then
      debug.sethook()
    end
  end
  debug.sethook(hook, "c")
  local ok, replacement = pcall(convert, outcome)
  debug.sethook()
  return ok, replacement, fired, entered
end

group("c", function()
  local convert = assert(find(reportSave, "saveReasonMessage"), "home saveReasonMessage missing")
  local cases = {
    { raw = "busy", replacement = expected.busy },
    { raw = "made_up_token", replacement = unknown },
    { raw = "MSP write failed", replacement = unknown },
    { raw = "x/page.lua:3: boom", pageError = true, replacement = unknown },
    { raw = "Read the ESC before saving." }
  }
  for _, case in ipairs(cases) do
    for _, clearEachTime in ipairs({ false, true }) do
      local label = case.raw .. (clearEachTime and " (explicitly cleared)" or " (cold)")
      local original = { ok = false, title = "Not saved", message = case.raw, pageError = case.pageError }
      local outcome = { ok = false, title = "Not saved", message = case.raw, pageError = case.pageError }
      local at = 1
      while true do
        if clearEachTime then _G.rfsuite.clearModule(reasonPath) end
        check(not reasonsCached(), "c cold cache: " .. label .. " at " .. at)
        local ok, replacement, fired, entered = stopConversionAt(convert, outcome, at)
        local position = label .. " at " .. at
        check(entered, "c protected body entered: " .. position)
        check(ok, "c conversion survived: " .. position, replacement)
        check(replacement == nil or replacement == case.replacement, "c allowed replacement: " .. position, replacement)
        check(unchanged(outcome, original), "c conversion preserved outcome: " .. position)
        check(not reasonsCached(), "c module released after conversion: " .. position)
        if not fired then
          check(ok and replacement == case.replacement, "c unstopped conversion: " .. label, replacement)
        end
        reportSave(outcome)
        check(state.saveOutcome and state.saveOutcome.message == (case.replacement or case.raw),
          "c normal report shows expected message: " .. position)
        check(unchanged(outcome, original), "c report preserved outcome: " .. position)
        check(not reasonsCached(), "c normal report released module: " .. position)
        if not fired then break end
        at = at + 1
      end
      check(at > 1, "c positive stop control: " .. label)
      print(string.format("c %s: %d stop positions", label, at - 1))
    end
  end
end)

local genericReasons = { descriptor = true, msp_runtime_unavailable = true, msp_queue_unavailable = true, identity_unavailable = true }

local function missingReasons(source, mappings)
  local body = assert(string.match(source, "function M%.start%b()(.-)\nend"), "M.start missing")
  local missing, count = {}, 0
  for token in string.gmatch(body, 'return%s+false,%s*"([^"]*)"') do
    count = count + 1
    if not mappings[token] and not genericReasons[token] then
      missing[#missing + 1] = token
    end
  end
  return missing, count
end

group("d", function()
  local source = readSource("src/rfsuite/tasks/msp/save_pipeline.lua")
  local chunk, err = loadfile(root .. "/src/rfsuite/lib/settings_core/save_reasons.lua")
  check(chunk ~= nil, "d save reasons module loads", err)
  local reasons = chunk and chunk()
  local mappings = reasons and find(reasons.sentence, "pipeline")
  check(type(mappings) == "table", "d pipeline mapping table found")
  mappings = mappings or {}
  local missing, count = missingReasons(source, mappings)
  check(count > 0, "d M.start refusal scan finds tokens", count)
  check(#missing == 0, "d every refusal is accounted for", table.concat(missing, ", "))
  -- A run that ends before writing names its reason in finish(); each such reason has a sentence.
  local ended, endedCount = {}, 0
  for fields in string.gmatch(source, 'finish%("failed",%s*(%b{})') do
    local token = string.match(fields, 'reason%s*=%s*"([^"]*)"')
    if token then
      endedCount = endedCount + 1
      if not mappings[token] and not genericReasons[token] then ended[#ended + 1] = token end
    end
  end
  check(endedCount > 0, "d run-end reason scan finds tokens", endedCount)
  check(#ended == 0, "d every run-end reason has a sentence", table.concat(ended, ", "))
  if reasons then
    local explicit = { busy = true, armed = true, payload = true, invalid_payload = true, fc_unanswered = true,
      other_board = true, profile_changed = true }
    for token, marker in pairs(mappings) do
      check(expected[token] == marker, "d explicit sentence for " .. token, marker)
      check(explicit[token] and marker ~= unknown, "d distinct reason for " .. token)
      check(reasons.sentence(token) == marker, "d sentence for " .. token)
    end
    for token in pairs(explicit) do
      check(mappings[token] == expected[token], "d required mapping for " .. token)
    end
    for token in pairs(genericReasons) do
      check(mappings[token] == nil and reasons.sentence(token) == unknown, "d generic reason for " .. token)
    end
    check(reasons.outcome == nil and type(reasons.message) == "function", "d pure message API")
    for raw, marker in pairs(expected) do
      local outcome = { ok = false, message = raw }
      check(reasons.message(outcome) == marker, "d message for " .. raw)
      check(unchanged(outcome, { ok = false, message = raw }), "d unchanged outcome for " .. raw)
    end
    check(reasons.message({ ok = true, message = "busy" }) == nil, "d success needs no replacement")
    check(reasons.message({ ok = false, message = "Time 12:34:56" }) == nil, "d page sentence needs no replacement")
    check(reasons.sentence(nil) == unknown, "d nil gets generic sentence")
    check(reasons.sentence("msp_runtime_unavailable") == unknown, "d missing runtime gets generic sentence")
    check(reasons.sentence("msp_queue_unavailable") == unknown, "d missing queue gets generic sentence")
  end
  local mutated, changes = string.gsub(source, "(function M%.start%b())", '%1\n  if desc == nil then return false, "made_up_token" end', 1)
  check(changes == 1, "d mutation added a refusal")
  local red, redCount = missingReasons(mutated, mappings)
  local found = false
  for _, token in ipairs(red) do if token == "made_up_token" then found = true end end
  check(found and redCount == count + 1, "d unknown token detected (red control)")
end)

group("e", function()
  for _, lang in ipairs({ "en", "de" }) do
    local locale = assert(load(readSource("src/rfsuite/i18n/" .. lang .. ".lua")))()
    for _, key in ipairs({ "busy", "payload", "unknown", "fc_unanswered", "other_board" }) do
      local value = locale.app.save_reason and locale.app.save_reason[key]
      check(type(value) == "string" and value ~= "", "e " .. lang .. " save_reason." .. key)
    end
  end
end)

if Stubs then Stubs.releaseCard() end
print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
