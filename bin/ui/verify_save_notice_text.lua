-- The save notice says what the save is doing in words the pilot can read, never a step's label.
--   lua5.3 bin/ui/verify_save_notice_text.lua
--   lua5.3 bin/ui/verify_save_notice_text.lua --source-root <other-checkout>
-- Loads the real ui/home.lua on the accounting stubs, lets it start, then hands its save pipeline
-- a progress report per phase and builds the screen with home's own buildUI. Every string in
-- the recorded LVGL trees is searched. A step label is an internal identifier (the pages pass the
-- MSP command's name), so it must not appear in any tree; the phases that have a text of their
-- own must still show it, which is the control that the trees are read at all.
-- No pixels, hardware or timing are measured. Exit 0 green, 1 failed checks, 2 bad CLI.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]ui$") or (dir .. "/../..") end
end
local root = ROOT
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 bin/ui/verify_save_notice_text.lua [--source-root <checkout>]\n")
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

-- A function's own upvalues first, then the functions it holds, so a same-named local of a
-- nested closure cannot shadow the one the function itself uses.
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

-- Every string anywhere in the recorded trees, keys excluded.
local function strings(node, out, seen)
  seen = seen or {}
  if seen[node] then return out end
  seen[node] = true
  for _, v in pairs(node) do
    if type(v) == "string" then
      out[#out + 1] = v
    elseif type(v) == "table" then
      strings(v, out, seen)
    end
  end
  return out
end

local function shows(Stubs, needle)
  local all = strings(Stubs.lvgl.trees, {})
  for i = 1, #all do
    if string.find(all[i], needle, 1, true) then return true end
  end
  return false
end

-- A string that is exactly one of the strings in the trees (a label's whole text).
local function showsExactly(Stubs, text)
  local all = strings(Stubs.lvgl.trees, {})
  for i = 1, #all do
    if all[i] == text then return true end
  end
  return false
end

-- Every rectangle anywhere in the recorded trees.
local function rectangles(node, out, seen)
  seen = seen or {}
  if seen[node] then return out end
  seen[node] = true
  if node.type == "rectangle" then out[#out + 1] = node end
  for _, v in pairs(node) do
    if type(v) == "table" then rectangles(v, out, seen) end
  end
  return out
end

-- The progress bar of the notice (ui/loading_overlay.lua): a 16 px track, and inside it, 2 px in, a
-- 12 px fill whose width is the progress. A fill of width 0 is left out, so no fill reads as 0.
-- Returns nil when no track is drawn at all.
local function barFill(Stubs)
  local all = rectangles(Stubs.lvgl.trees, {})
  for i = 1, #all do
    local track = all[i]
    if track.h == 16 and type(track.w) == "number" then
      for j = 1, #all do
        local fill = all[j]
        if fill.h == 12 and fill.x == track.x + 2 and fill.y == track.y + 2 then
          return fill.w, track.w
        end
      end
      return 0, track.w
    end
  end
  return nil
end

local Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install(root); FC.install(Stubs); Stubs.reset(); FC.reset()
Stubs.installTool()

local Home = assert(loadfile(root .. "/src/rfsuite/ui/home.lua"))()
Home.init({})
for _ = 1, 40 do Stubs.tick(); Home.run(0) end

local state = assert(find(Home.run, "state"), "home state missing")
local M = assert(find(Home.run, "M"), "home module table missing")
local buildUI = assert(M.buildUI, "home buildUI missing")
local pipeline = assert(find(Home.run, "SavePipeline"), "home save pipeline missing")
state.initialLoad = false

-- The notice asks the tool's translator for its text on every build. A distinctive answer for the
-- save text proves that the message on screen is the translated one, not a fallback literal.
local SAVE_TEXT = "<translated save text>"
local translator = assert(state.i18n and state.i18n.t, "home translator missing")
state.i18n = { t = function(key, ...)
  if key == "app.saving_settings" then return SAVE_TEXT end
  return translator(key, ...)
end }

local LABEL = "MSP_SET_PID_PROFILE"
local current = nil
pipeline.getProgress = function() return current end

local function draw(progress)
  current = progress
  Stubs.lvgl.trees = {}
  buildUI()
  current = nil
end

-- The write phase: the step being written carries its label.
draw({ phase = "write", label = LABEL, done = 1, total = 3, fraction = 1 / 3 })
check(#Stubs.lvgl.trees > 0, "write phase builds a notice")
check(not shows(Stubs, LABEL), "write phase keeps the step label off the screen", LABEL)
check(showsExactly(Stubs, SAVE_TEXT), "write phase shows the translated save text")
local writeFill, trackW = barFill(Stubs)
check(writeFill ~= nil and writeFill > 0, "write phase fills the bar", writeFill)

-- The EEPROM commit (the pipeline reports no label there): the same text.
draw({ phase = "commit", label = nil, done = 2, total = 3, fraction = 2 / 3 })
check(showsExactly(Stubs, SAVE_TEXT), "commit phase shows the translated save text")
-- Without the step's name, the bar is what tells the pilot how far the save has come.
local commitFill = barFill(Stubs)
check(writeFill and commitFill and commitFill > writeFill and commitFill < trackW,
  "the bar fills further at the commit than at the first write", tostring(writeFill) .. " -> " .. tostring(commitFill))

-- Control: a phase with a text of its own still shows it, so the trees are being read.
draw({ phase = "reboot", label = nil, done = 3, total = 3, fraction = 1, indeterminate = true })
check(shows(Stubs, "app.save.rebooting"), "reboot phase shows its own text (control)")

-- Control: the reader finds a string that is in a tree.
draw({ phase = "write", label = LABEL, done = 1, total = 3, fraction = 1 / 3, terminal = true,
  status = "failed", result = {} })
check(shows(Stubs, "app.save.failed_message"), "a failed save shows its own text (control)")

-- The buttons of the notice, in the order they are drawn.
local function buttons()
  local out = {}
  local function walk(node, seen)
    if seen[node] then return end
    seen[node] = true
    if node.type == "button" then out[#out + 1] = node end
    for i = 1, #node do if type(node[i]) == "table" then walk(node[i], seen) end end
  end
  for i = 1, #Stubs.lvgl.trees do walk(Stubs.lvgl.trees[i], {}) end
  return out
end

-- Replace a local the notice reads, wherever in home's closures it is held.
local function replaceUpvalue(fn, wanted, value, seen)
  seen = seen or {}
  if seen[fn] then return 0 end
  seen[fn] = true
  local n = 0
  for i = 1, 200 do
    local name, v = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then debug.setupvalue(fn, i, value); n = n + 1
    elseif type(v) == "function" then n = n + replaceUpvalue(v, wanted, value, seen) end
  end
  return n
end

-- A save that failed after a write was acknowledged: the board may run new values, so the notice
-- says so and offers the restart after Continue. One that sent nothing keeps Continue alone.
local function failedAfterWrite(sent)
  return { phase = "outcome", terminal = true, status = "failed", done = 1, total = 1, fraction = 1,
    dismissible = true, result = { status = "failed", saved = false, sentAny = sent, step = "commit" } }
end

-- The arming state is the notice's question; this world answers it as the test says.
local armed, uncertain = false, false
check(replaceUpvalue(buildUI, "isModelArmed", function() return armed end) > 0, "armed check found in the notice")
check(replaceUpvalue(buildUI, "armedStateIsUncertain", function() return uncertain end) > 0,
  "uncertain check found in the notice")
-- The pipeline's half of the gate (a link, the board the save wrote to, a craft not read as armed)
-- is checked in bin/msp/verify_save_failed_restart.lua; here it answers yes
-- unless a case says otherwise.
pipeline.restartPossible = function() return true end

draw(failedAfterWrite(false))
check(shows(Stubs, "app.save.failed_message"), "nothing sent: the plain failure text")
check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "nothing sent: no restart offered")
check(#buttons() == 1, "nothing sent: one button", #buttons())

for reason, key in pairs({ profile_changed = "app.save.profile_changed", other_board = "app.save_reason.other_board",
  fc_unanswered = "app.save_reason.fc_unanswered" }) do
  local progress = failedAfterWrite(false)
  progress.result.reason = reason
  draw(progress)
  check(shows(Stubs, key), reason .. ": the specific translated notice is drawn")
  check(not shows(Stubs, "app.save.failed_message"), reason .. ": the generic failure is not drawn")
  check(#buttons() == 1, reason .. ": no restart is offered")
end

do
  local progress = failedAfterWrite(false)
  progress.result.reason = "read_required"
  draw(progress)
  check(shows(Stubs, "app.save.identity_read_required"), "late UID, nothing sent: read the identified controller again")
  check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "late UID, nothing sent: no restart offered")
  progress.result.sentAny = true
  draw(progress)
  check(shows(Stubs, "app.save.failed_running"), "late UID after a write: possible running values reported")
  check(not shows(Stubs, "app.save.identity_read_required"), "late UID after a write: the no-write notice is not shown")
end

-- The commit went out and its answer was lost: the settings may be stored, so the title does not say they are not.
do
  local applied = failedAfterWrite(true)
  applied.status = "done"
  applied.result.status = "done"
  applied.result.applyOnly, applied.result.applied = true, true
  draw(applied)
  check(shows(Stubs, "app.save.applied_title") and shows(Stubs, "app.save.applied_message"),
    "volatile apply: confirmed changes have an Applied notice")
  check(not shows(Stubs, "app.save.saved_title") and not shows(Stubs, "app.save.done_message"),
    "volatile apply: no claim that settings were stored")
  applied.status, applied.result.status = "failed", "failed"
  applied.result.applied = nil
  draw(applied)
  check(shows(Stubs, "app.save.apply_failed_running"), "volatile partial apply: possible running values reported")
  check(#buttons() == 1 and not showsExactly(Stubs, "@i18n(app.save.restart)@"),
    "volatile partial apply: no restart offered")
  applied.result.sentAny, applied.result.reason = false, "other_board"
  draw(applied)
  check(shows(Stubs, "app.save.apply_other_board"), "volatile apply: different controller notice")
  applied.result.reason = "fc_unanswered"
  draw(applied)
  check(shows(Stubs, "app.save.apply_fc_unanswered"), "volatile apply: unanswered controller notice")
end

do
  local progress = failedAfterWrite(true)
  progress.result.commitSent = true
  draw(progress)
  check(shows(Stubs, "app.save.not_confirmed_title"), "commit sent, answer lost: titled not confirmed")
  check(not shows(Stubs, "app.save.failed_title"), "commit sent, answer lost: not titled not saved")
  check(shows(Stubs, "app.save.failed_running"), "commit sent, answer lost: the same text")
end

do
  -- The block against arming that a save could not take back (tasks/msp/save_pipeline.lua).
  local progress = failedAfterWrite(true)
  draw(progress)
  check(not shows(Stubs, "app.save.still_blocked"), "block taken back: nothing said of it")
  progress.result.stillBlocked = true
  draw(progress)
  check(shows(Stubs, "app.save.still_blocked") and shows(Stubs, "app.save.failed_running"), "block not taken back, not saved: both are said")
  local whole
  for _, text in ipairs(strings(Stubs.lvgl.trees, {})) do whole = string.find(text, "app.save.still_blocked", 1, true) and text or whole end
  check(string.find(whole, "app.save.still_blocked", 1, true) < string.find(whole, "app.save.failed_running", 1, true),
    "block not taken back, not saved: the block is said first")
  -- On every screen, in EdgeTX's own small font. The narrow ones show three lines.
  local sets = assert(loadfile(root .. "/bin/dashboard/edgetx_font_widths.lua"))()
  local widths
  local overlay = assert(loadfile(root .. "/src/rfsuite/ui/loading_overlay.lua"))()
  local measure = lcd.sizeText
  lcd.sizeText = function(text, font)
    local set, width = font == MIDSIZE and widths.L or widths.XS, 0
    for _, code in utf8.codes(text) do width = width + (set[code] or 10) end
    return width, set.line
  end
  for _, language in ipairs({ "en", "de" }) do
    local texts = assert(loadfile(root .. "/src/rfsuite/i18n/" .. language .. ".lua"))().app.save
    for _, screen in ipairs({ { 480, 272, "std" }, { 480, 320, "std" }, { 800, 480, "lrg" } }) do
      local width, height = screen[1], screen[2]
      widths = sets[screen[3]]
      for name, message in pairs({ failed = texts.still_blocked .. "\n" .. texts.failed_running, saved = texts.done_message .. "\n" .. texts.still_blocked }) do
        local children = {}
        overlay.append(children, { x = 0, y = 0, w = width, h = height, bar = false, title = texts.failed_title, message = message, action = { text = "OK" } })
        local drawn = false
        for _, text in ipairs(strings(children, {})) do drawn = drawn or string.find(text, texts.still_blocked, 1, true) ~= nil end
        check(drawn, "block not taken back, " .. name .. ", " .. language .. ", " .. width .. "x" .. height .. ": said whole")
      end
    end
  end
  lcd.sizeText = measure
  progress.status, progress.result.status, progress.result.saved = "done", "done", true
  draw(progress)
  check(shows(Stubs, "app.save.still_blocked") and shows(Stubs, "app.save.saved_title"), "block not taken back, saved: both are said")
end

draw(failedAfterWrite(true))
check(shows(Stubs, "app.save.failed_title"), "a write reached the board, the commit did not: titled not saved")
check(shows(Stubs, "app.save.failed_running"), "a write reached the board: the running text")
check(not shows(Stubs, "app.save.failed_message"), "a write reached the board: not the plain text")
local b = buttons()
check(#b == 2, "a write reached the board: two buttons", #b)
check(b[1] and b[1].text == "@i18n(app.save.dismiss)@", "Continue is the first button", b[1] and b[1].text)
check(b[2] and b[2].text == "@i18n(app.save.restart)@", "Restart FC is the second button", b[2] and b[2].text)

-- The press asks the pipeline for the restart.
local restartCalls = 0
local realRestart = pipeline.restartAfterFailure
pipeline.restartAfterFailure = function() restartCalls = restartCalls + 1; return true end
if b[2] then b[2].press() end
check(restartCalls == 1, "Restart FC asks the pipeline for the restart", restartCalls)

-- Armed, or not known: no restart offered, and a press already on screen is refused.
armed = true
draw(failedAfterWrite(true))
check(shows(Stubs, "app.save.failed_running"), "armed: the running text still stands")
check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "armed: no restart offered")
armed, uncertain = false, true
draw(failedAfterWrite(true))
check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "arming state unknown: no restart offered")
uncertain = false
armed = false
draw(failedAfterWrite(true))
local b2 = buttons()
armed = true
restartCalls = 0
if b2[2] then b2[2].press() end
check(restartCalls == 0, "armed after the notice was drawn: the press does not restart", restartCalls)
check(state.armedNoticeVisible ~= true, "armed after the notice was drawn: no armed notice raised behind it",
  state.armedNoticeVisible)
draw(failedAfterWrite(true))
check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "armed after the notice was drawn: the rebuild withdraws it")
armed = false
pipeline.restartAfterFailure = realRestart

-- The restart itself: still nothing saved, the reboot phase texts, then its own outcome.
draw({ phase = "reboot", restart = true, saved = false, done = 1, total = 1, fraction = 1, indeterminate = true })
check(showsExactly(Stubs, "@i18n(app.save.restart)@"), "restart running: titled as the restart")
check(not shows(Stubs, "app.save.failed_title"), "restart running: not titled Not saved")
check(shows(Stubs, "app.save.rebooting"), "restart running: the reboot phase text")
draw({ phase = "outcome", terminal = true, status = "done", done = 1, total = 1, fraction = 1, dismissible = true,
  result = { status = "done", saved = false, restart = true, reboot = true, rebootProven = true } })
check(shows(Stubs, "app.save.restarted_message"), "restart seen: its own outcome")
check(not shows(Stubs, "app.save.done_message"), "restart seen: not reported as a save")
draw({ phase = "outcome", terminal = true, status = "timeout", done = 1, total = 1, fraction = 1, dismissible = true,
  result = { status = "timeout", saved = false, restart = true, reboot = true, phase = "reconnect" } })
check(shows(Stubs, "app.save.restart_unconfirmed_failed"), "restart not seen: power off and on")
local bOut = buttons()
check(#bOut == 1 and bOut[1].text == "@i18n(app.save.dismiss)@", "restart not seen: Continue only, no second offer",
  #bOut)
draw({ phase = "outcome", terminal = true, status = "timeout", done = 1, total = 1, fraction = 1, dismissible = true,
  result = { status = "timeout", saved = false, restart = true, reboot = true, rebootProven = true, phase = "onconnect" } })
check(shows(Stubs, "app.save.restarted_message"), "restart seen, connect slow after it: still reported as restarted")

-- The pipeline refuses the restart (no link by now): the press shows no armed notice and does not fail.
draw(failedAfterWrite(true))
local b3 = buttons()
pipeline.restartAfterFailure = function() return false, "no_link" end
local pressOk = b3[2] and pcall(b3[2].press)
check(pressOk == true, "pipeline refusal: the press does not raise")
check(state.armedNoticeVisible ~= true, "pipeline refusal: no armed notice")
pipeline.restartAfterFailure = realRestart

-- Without a link the restart is not offered.
local realPossible = pipeline.restartPossible
pipeline.restartPossible = function() return false end
draw(failedAfterWrite(true))
check(shows(Stubs, "app.save.failed_running"), "no link: the running text")
check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "no link: no restart offered")
pipeline.restartPossible = realPossible

-- The run loop rebuilds a standing offer when the arming state moves; the revision does not see it.
draw(failedAfterWrite(true))
check(state.restartOfferGate == "open", "the notice records the gate it was drawn with", state.restartOfferGate)
local realHasOutcome = pipeline.hasOutcome
pipeline.hasOutcome = function() return true end
local scheduled = 0
check(replaceUpvalue(Home.run, "scheduleBuildUI", function() scheduled = scheduled + 1 end) > 0,
  "the run loop's rebuild found")
uncertain = true
Home.run(0)
check(scheduled > 0, "arming state unknown while the notice stands: the run loop rebuilds it", scheduled)
uncertain = false
pipeline.hasOutcome = realHasOutcome

-- The module that answers the arming question cannot be loaded: the arming state is not known, so
-- the restart is not offered (a press would end as an unconfirmed restart with nothing sent).
local realArmedState = find(buildUI, "armedState")
check(type(realArmedState) == "function", "the notice's arming module accessor found")
check(replaceUpvalue(buildUI, "armedState", function() return nil end) > 0, "arming module accessor replaced")
draw(failedAfterWrite(true))
check(shows(Stubs, "app.save.failed_running"), "no arming module: the running text still stands")
check(not showsExactly(Stubs, "@i18n(app.save.restart)@"), "no arming module: no restart offered")
check(state.restartOfferGate == "uncertain", "no arming module: the gate reads uncertain", state.restartOfferGate)
replaceUpvalue(buildUI, "armedState", realArmedState)
draw(failedAfterWrite(true))
check(showsExactly(Stubs, "@i18n(app.save.restart)@"), "arming module back: the restart is offered again (control)")

-- Mixed SD-card and FC outcomes must fit without shortening the message to an ellipsis. Use the
-- checked-in EdgeTX colour font advances, not the accounting stub's fixed character widths.
-- The same real home and loading overlay used above draw every translated notice.
local fontWidths = assert(loadfile(root .. "/bin/dashboard/edgetx_font_widths.lua"))()
local saveText = assert(find(buildUI, "SAVE_TEXT"), "save translations missing")
local oldSizeText, oldW, oldH = lcd.sizeText, LCD_W, LCD_H
local oldPossible = pipeline.restartPossible
pipeline.restartPossible = function() return true end
for _, language in ipairs({ "en", "de" }) do
  local bundle = assert(loadfile(root .. "/src/rfsuite/i18n/" .. language .. ".lua"))()
  local translated = bundle.app.save
  -- Two of the notice's sentences are those of a save that could not start.
  translated.other_board, translated.fc_unanswered = bundle.app.save_reason.other_board, bundle.app.save_reason.fc_unanswered
  check(replaceUpvalue(buildUI, "SAVE_TEXT", translated) > 0, language .. ": translated notice found")
  for _, screen in ipairs({ {480, 272, "std"}, {480, 320, "std"}, {800, 480, "lrg"} }) do
    LCD_W, LCD_H = screen[1], screen[2]
    local fonts = fontWidths[screen[3]]
    lcd.sizeText = function(text, font)
      local glyphs = font == SMLSIZE and fonts.XS or font == MIDSIZE and fonts.L or fonts.STD
      local width = 0
      for _, code in utf8.codes(text) do width = width + (glyphs[code] or glyphs[63]) end
      return width, glyphs.line
    end
    local label = string.format("%s %dx%d", language, LCD_W, LCD_H)
    local function verify(result, title, text, count)
      draw({ phase = "outcome", terminal = true, status = result.status, saved = result.saved,
        done = 1, total = 1, fraction = 1, dismissible = true, result = result })
      check(showsExactly(Stubs, title), label .. ": full title", title)
      check(showsExactly(Stubs, text), label .. ": full message", text)
      local drawn = buttons()
      check(#drawn == count, label .. ": action count", #drawn)
      for _, button in ipairs(drawn) do
        check(button.x >= 0 and button.y >= 0 and button.x + button.w <= LCD_W and button.y + button.h <= LCD_H,
          label .. ": action fits", button.text)
      end
    end
    for reason, key in pairs({ other_board = "partial_other_board", fc_unanswered = "partial_fc_unanswered",
      profile_changed = "partial_profile_changed", read_required = "partial_read_required" }) do
      verify({ status = "failed", modelSettingsSaved = true, reason = reason }, translated.partial_title,
        translated.model_saved_fc_not .. " " .. translated[key], 1)
    end
    verify({ status = "failed", modelSettingsSaved = true, sentAny = true }, translated.partial_title,
      translated.model_saved_fc_not .. " " .. translated.partial_running, 2)
    verify({ status = "failed", modelSettingsSaved = true, sentAny = true, commitSent = true }, translated.not_confirmed_title,
      translated.model_saved_fc_unconfirmed .. " " .. translated.partial_running, 2)
    verify({ status = "done", saved = true, modelSettingsMissingId = true }, translated.partial_title,
      translated.fc_saved_message .. " " .. translated.model_skipped_id, 1)
    verify({ status = "failed", modelSettingsMissingId = true, sentAny = true }, translated.failed_title,
      translated.model_skipped_id .. " " .. translated.partial_running, 2)
    -- Setup > Model: the radio's part and the flight controller's.
    verify({ status = "failed", radioSettingsResult = "saved", sentAny = true }, translated.partial_title,
      translated.radio_saved_fc_not .. " " .. translated.partial_running, 2)
    verify({ status = "failed", radioSettingsResult = "saved", reason = "profile_changed" }, translated.partial_title,
      translated.radio_saved_fc_not .. " " .. translated.partial_profile_changed, 1)
    verify({ status = "failed", radioSettingsResult = "saved", sentAny = true, commitSent = true }, translated.not_confirmed_title,
      translated.radio_saved_fc_unconfirmed .. " " .. translated.partial_running, 2)
    verify({ status = "failed", radioSettingsResult = "unconfirmed", sentAny = true }, translated.not_confirmed_title,
      translated.radio_unconfirmed .. " " .. translated.partial_running, 2)
    verify({ status = "done", saved = true, radioSettingsResult = "unconfirmed" }, translated.partial_title,
      translated.fc_saved_message .. " " .. translated.radio_unconfirmed, 1)
    local report = assert(find(buildUI, "reportSaveOutcome"))
    local messages = bundle.app.pages.settings_dashboard_settings
    for _, case in ipairs({
      {{ok = true, preferences = true}, translated.done_message},
      {{ok = false, preferences = true, reason = "io"}, messages.store_write_failed},
      {{ok = false, preferences = true, unconfirmed = true}, translated.radio_unconfirmed},
      {{ok = false, preferences = true, modelStore = true, reason = "unavailable"}, messages.model_store_unavailable},
      {{ok = false, preferences = true, modelStore = true, reason = "missing_mcu_id"}, messages.model_store_missing},
      {{ok = false, preferences = true, modelStore = true, reason = "unread"}, messages.model_store_unread},
      {{ok = false, preferences = true, modelStore = true, reason = "model_changed"}, messages.model_store_changed},
    }) do
      report(case[1])
      -- The package resolves these markers at build time; exercise its actual translated text.
      state.saveOutcome.message = string.gsub(state.saveOutcome.message, "@i18n%(([^)]+)%)@", function(key)
        local value = bundle
        for part in string.gmatch(key, "[^.]+") do value = value[part] end
        return value
      end)
      draw(nil)
      check(showsExactly(Stubs, case[2]), label .. ": preference save message fits", case[2])
      state.saveOutcome = nil
    end
  end
end
replaceUpvalue(buildUI, "SAVE_TEXT", saveText)
pipeline.restartPossible = oldPossible
lcd.sizeText, LCD_W, LCD_H = oldSizeText, oldW, oldH

-- The page's save is the only owner of its writes. An obsolete page flag cannot append an
-- unverified EEPROM request after the page returns.
do
  local onSave = assert(find(buildUI, "onSave"))
  local runtime = assert(find(Home.run, "MspRuntime"))
  local queue = assert(runtime.getState().queue)
  local originalAdd = queue.add
  local saves, commits = 0, 0
  queue.add = function(_, message)
    if message.command == 250 then commits = commits + 1 end
  end
  armed, uncertain = false, false
  local page = { savesLocally = true, eepromWrite = true, onSave = function() saves = saves + 1 end }
  check(replaceUpvalue(onSave, "getActivePageModule", function() return page end) > 0, "host save page test installed")
  onSave(true)
  local pending = state.pendingSaveAction
  check(type(pending) == "function", "host deferred the page save")
  if pending then pending() end
  check(saves == 1, "host executes the page save once")
  check(commits == 0, "host appends no EEPROM command after the page save")
  queue.add = originalAdd
end

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
