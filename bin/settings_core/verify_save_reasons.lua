-- Exercise refused saves through the real host, page and pipeline on the accounting stubs.
--   lua5.3 bin/settings_core/verify_save_reasons.lua [--source-root <checkout>]
local _ENV = assert(loadfile("bin/settings_core/save_notice_world.lua"))()

group("a", function()
  local requireModule
  local reasonLoads = 0
  boot(function()
    requireModule = _G.rfsuite.require
    _G.rfsuite.require = function(path, ...)
      if path == "lib/settings_core/save_reasons.lua" then reasonLoads = reasonLoads + 1 end
      return requireModule(path, ...)
    end
  end)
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

group("radio preferences", function()
  radioPages({ "settings/general", "settings/localization" })
  for _, size in ipairs({ {800, 480}, {480, 320}, {480, 272} }) do
    LCD_W, LCD_H = size[1], size[2]
    reportSave({ ok = true, preferences = true })
    check(shows(draw(), "@i18n(app.save.done_message)@"), "radio success drawn on " .. LCD_H)
    reportSave({ ok = false, preferences = true, reason = "card/path" })
    checkNotice(draw(), "card/path", "@i18n(app.pages.settings_dashboard_settings.store_write_failed)@", "radio refusal on " .. LCD_H)
    -- Refused before the file was touched: the notice says why, and not that the card is at fault.
    for reason, marker in pairs({ busy = expected.busy, armed = "@i18n(app.model_armed_save_blocked)@",
      armed_unknown = expected.armed_unknown, page_changed = "@i18n(app.save.page_changed)@" }) do
      for _, model in ipairs({ true, false }) do
        reportSave({ ok = false, preferences = true, modelStore = model, reason = reason })
        check(shows(draw(), marker), "the card is not blamed for " .. reason .. " on " .. LCD_H .. (model and ", model" or ", radio"))
      end
    end
  end
  LCD_W, LCD_H = 800, 480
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
  -- The first two have the sentence of a save that could not start: one case, one wording.
  for reason, marker in pairs({ fc_unanswered = expected.fc_unanswered, other_board = expected.other_board,
    profile_changed = "@i18n(app.save.profile_changed)@" }) do
    local all = terminal(reason)
    checkNotice(all, reason, marker, "f pipeline notice " .. reason)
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
    local explicit = { busy = true, armed = true, arming_block = true, payload = true, invalid_payload = true, fc_unanswered = true,
      other_board = true, profile_changed = true, read_required = true, cancelled = true, page_changed = true, armed_unknown = true, loaded_data_missing = true, read_failed = true,
      write_unconfirmed = true, write_refused = true, write_not_sent = true }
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
    for _, key in ipairs({ "busy", "arming_block", "payload", "unknown", "fc_unanswered", "other_board" }) do
      local value = locale.app.save_reason and locale.app.save_reason[key]
      check(type(value) == "string" and value ~= "", "e " .. lang .. " save_reason." .. key)
    end
  end
end)

group("f", function()
  local Common = assert(loadfile(root .. "/src/rfsuite/app/pages/settings/common.lua"))()
  local prefs = { general = { color = "DARK", enabled = "true", count = "5", raw = "1", keep = 42 } }
  local fields = {
    { key = "color", type = "string", lower = true, default = "light" },
    { key = "enabled", type = "bool", default = false },
    { key = "count", type = "number", default = 1 },
    { key = "raw", type = "raw", default = false },
    { key = "missing", type = "bool", default = true }
  }
  local config = {}
  Common.readSettings(prefs, "general", fields, config)
  check(config.color == "dark" and config.enabled == true and config.count == 5
    and config.raw == "1" and config.missing == true, "f schema retains its field-specific coercion")
  local model = { dashboard = { overrides = false } }
  check(Common.readSettings(model, "dashboard") == model.dashboard, "f model snapshot uses the same reader")

  local writes, reports, refuse = 0, {}, false
  local ctx = {
    preferences = prefs,
    savePreferences = function() writes = writes + 1; return not refuse, refuse and "io" or nil end,
    reportSave = function(result) reports[#reports + 1] = result end
  }
  local ui = { dirty = false }
  check(Common.saveRadio(ctx, ui, "general", { count = "5" }) and writes == 1, "f unchanged values are written")
  refuse = true
  local changes = { enabled = false, raw = Common.UNSET }
  check(not Common.saveRadio(ctx, ui, "general", changes) and writes == 2 and ui.dirty,
    "f refused write leaves the editor dirty")
  refuse = false
  check(Common.saveRadio(ctx, ui, "general", changes) and writes == 3 and not ui.dirty,
    "f retry writes the pending changes")
  -- The page was closed after a refused write: its next editor finds the values in the table.
  refuse = true
  Common.saveRadio(ctx, ui, "general", { count = 6 })
  refuse = false
  check(Common.saveRadio(ctx, { dirty = false }, "general", { count = 6 }) and writes == 5,
    "f a reopened page writes what an earlier write left out of the file")
  check(prefs.general.enabled == false and prefs.general.raw == nil and prefs.general.keep == 42,
    "f deletion and false values preserve unrelated keys")
  check(#reports == 5 and reports[1].ok and reports[2].ok == false and reports[2].reason == "io"
    and reports[3].ok and reports[3].preferences == true, "f one shared outcome per save attempt")
  check(_G.rfsuite.modules[_G.rfsuite.paths.core .. "/lib/settings_core/radio_write.lua"] == nil,
    "f the shared writer is released after Save")
end)

finish()
