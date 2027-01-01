-- The host draws what stands in a page's place while it loads, could not be read, saves by itself or has a message,
-- and makes the notice of a save from the page's answer. A page without `getViewState` is drawn as before.
-- Offline, from the repository root:
--   lua5.3 bin/settings_core/verify_page_states.lua
-- The real host on the accounting stubs, with a page of this check registered under a menu id.
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or "")) end
end
local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted and value ~= nil then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset(); Stubs.installTool()
local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
Home.init({})
for _ = 1, 40 do Stubs.tick(); Home.run(0) end
local state = assert(find(Home.run, "state"))
local buildUI = assert(find(Home.run, "M")).buildUI
state.initialLoad = false
assert(find(buildUI, "ensurePageRegistry"))()
local Registry = assert(find(buildUI, "PageRegistry"))
local ID = "page_state_check"
state.menu.getCurrentMenuId = function() return ID end
state.menu.isRoot = function() return false end

local function nodes(node, out, seen)
  if seen[node] then return out end
  seen[node] = true
  if node.type then out[#out + 1] = node end
  for _, v in pairs(node) do if type(v) == "table" then nodes(v, out, seen) end end
  return out
end
local function draw(page)
  Registry.byMenuId[ID] = page
  state.saveOutcome, state.saveOverlayVisible, state.pageBuildFailed = nil, false, nil
  Stubs.lvgl.trees = {}
  buildUI()
  return nodes(Stubs.lvgl.trees, {}, {})
end
local function shows(all, text)
  for _, n in ipairs(all) do if type(n.text) == "string" and string.find(n.text, text, 1, true) then return n end end
end

-- ─── The state in place of the page ─────────────────────────────────────────────────────────────
local built, answer, asked = 0, nil, 0
local page = {
  build = function(ctx)
    built = built + 1
    ctx.children[#ctx.children + 1] = { type = "label", x = 0, y = 0, text = "own rows" }
  end,
}
local all = draw(page)
check(built == 1 and shows(all, "own rows"), "a page without a state is built")
page.getViewState = function(requestRebuild)
  asked = asked + 1
  check(type(requestRebuild) == "function", "the page is given the rebuild call")
  if answer then return table.unpack(answer, 1, 4) end
end
all = draw(page)
check(built == 2 and shows(all, "own rows") and asked == 1, "a ready page is asked once and built")

answer = { "loading", 0.5, "Reading the rows" }
all = draw(page)
check(built == 2 and not shows(all, "own rows"), "loading: the page is not built")
check(shows(all, "@i18n(app.loading)@") and shows(all, "Reading the rows"), "loading: title and text")
answer = { "saving", 0.5, "Saving the rows" }
all = draw(page)
check(built == 2 and shows(all, "@i18n(app.saving)@") and shows(all, "Saving the rows"), "saving: title and text")
answer = { "working", nil, "Hold it still", "Calibrating" }
all = draw(page)
check(built == 2 and shows(all, "Calibrating") and shows(all, "Hold it still") and not shows(all, "@i18n(app.loading)@"),
  "working: the task's own title")
answer = { "failed", nil, "Rows #2" }
all = draw(page)
check(built == 2 and shows(all, "Rows #2") and shows(all, "@i18n(app.read_failed)@"), "failed: heading and sentence")
-- A page that draws a frame of its own has none under a state: there the host's stands, with the way back and Reload.
do
  local function back(all) for _, n in ipairs(all) do if type(n.back) == "function" then return true end end return false end
  check(back(all), "failed: the way back is on the screen")
  page.hideSuiteFrame = true
  answer = nil
  all = draw(page)
  check(shows(all, "own rows") and not back(all), "a page with a frame of its own is drawn without the host's (control)")
  for _, view in ipairs({ { "loading", 0.5, "Reading the rows" }, { "failed", nil, "Rows #2" } }) do
    answer = view
    all = draw(page)
    check(back(all) and not shows(all, "own rows"), view[1] .. ": under it the host's frame stands")
  end
  page.hideSuiteFrame = nil
  built = 2
end
local pressed = 0
answer = { "notice", "Mind the blades", "Take them off", function() pressed = pressed + 1 end }
all = draw(page)
check(built == 2 and shows(all, "Mind the blades") and shows(all, "Take them off"), "notice: title and text")
for _, n in ipairs(all) do if n.type == "button" and n.text == "OK" then n.press() end end
check(pressed >= 1, "notice: its button tells the page")
for reason, title in pairs({ write_unconfirmed = "not_confirmed_title", write_refused = "failed_title", write_not_sent = "failed_title",
  other_board = "failed_title", fc_unanswered = "failed_title" }) do
  answer = { "notSaved", reason, nil, function() pressed = pressed + 1 end }
  all = draw(page)
  check(built == 2 and shows(all, "@i18n(app.save." .. title .. ")@") and shows(all, "@i18n(app.save_reason." .. reason .. ")@"),
    "not saved: title and sentence of " .. reason)
end
answer = nil
all = draw(page)
check(built == 3 and shows(all, "own rows"), "the page is built once it is ready")
page.getViewState = function() error("boom", 0) end
all = draw(page)
check(built == 3 and state.pageBuildFailed == ID, "a state that raises takes the way of a build that raises")

-- ─── The notice of a save ───────────────────────────────────────────────────────────────────────
page = { build = page.build, getHeaderActions = function() return { save = true } end }
draw(page)
local onSave = assert(find(Home.run, "onSave") or find(buildUI, "onSave"))
local function save(...)
  local result = table.pack(...)
  page.onSave = function() return table.unpack(result, 1, result.n) end
  state.saveOutcome = nil
  onSave(true)
  assert(state.pendingSaveAction, "the save was not dispatched")
  local action = state.pendingSaveAction
  state.pendingSaveAction = nil
  action()
  return state.saveOutcome
end
state.preferences.general.save_confirm = false
check(save(true) == nil, "a save that goes on makes no notice")
check(save(false) == nil, "a refusal without a reason makes none, as before")
local told = save(false, "busy")
check(told and told.title == "@i18n(app.save.failed_title)@" and told.message == "@i18n(app.save_reason.busy)@" and not told.clearAt,
  "a reason becomes its sentence and stays", told and told.message)
local shared = assert(_G.rfsuite.tasks.savePipeline)
shared.run = { desc = {}, phase = "write" }
told = save(false, "busy")
check(told == nil, "busy makes no notice under that of the running save")
shared.run = { desc = {}, phase = "write", dismissed = true }
told = save(false, "busy")
check(told ~= nil, "busy is told where the running save has no notice any more")
shared.run = nil
told = save(false, "Read the ESC before saving.")
check(told and told.message == "Read the ESC before saving.", "a page's own sentence is shown", told and told.message)
told = save(false, "unread", "model")
check(told and told.message == "@i18n(app.pages.settings_dashboard_settings.model_store_unread)@", "a reason of the model's file", told and told.message)
-- A save over two stores that ended half done: one form, the part that came first and then why the other one failed.
local T = "@i18n(app.save."
local MODEL_UNREAD = "@i18n(app.pages.settings_dashboard_settings.model_store_unread)@"
local WRITE_FAILED = "@i18n(app.pages.settings_dashboard_settings.store_write_failed)@"
for _, case in ipairs({
  { "busy", nil, "model", "partial_title", T .. "model_saved_message)@ " .. T .. "radio_fc_not_started)@ @i18n(app.save_reason.busy)@" },
  { "busy", nil, "radio", "partial_title", T .. "radio_saved_message)@ " .. T .. "radio_fc_not_started)@ @i18n(app.save_reason.busy)@" },
  { "busy", nil, "radio_refused", "failed_title", T .. "radio_not_saved)@ " .. T .. "radio_fc_not_started)@ @i18n(app.save_reason.busy)@" },
  { "busy", nil, "radio_unconfirmed", "not_confirmed_title", T .. "radio_unconfirmed)@ " .. T .. "radio_fc_not_started)@ @i18n(app.save_reason.busy)@" },
  { "busy", nil, "model_skipped", "failed_title", T .. "model_skipped_id)@ " .. T .. "radio_fc_not_started)@ @i18n(app.save_reason.busy)@" },
  { "unread", "model", "radio", "partial_title", T .. "radio_saved_message)@ " .. MODEL_UNREAD },
  { "io", "radio", "model", "partial_title", T .. "model_saved_message)@ " .. WRITE_FAILED },
  { "unread", "radio", "model", "partial_title", T .. "model_saved_message)@ @i18n(app.pages.settings_dashboard_settings.radio_store_unread)@" },
  { "refused", "radio", nil, "failed_title", WRITE_FAILED },
  { "unconfirmed", "radio", nil, "not_confirmed_title", T .. "radio_unconfirmed)@" },
  { "A sentence.", nil, "model", "partial_title", T .. "model_saved_message)@ " .. T .. "radio_fc_not_started)@ A sentence." },
  { "a sentence.", nil, "model", "partial_title", T .. "model_saved_message)@ " .. T .. "radio_fc_not_started)@ A sentence." },
}) do
  state.radioSaveEdit = { phase = "saved", general = {}, desired = {}, before = {}, preferences = {} }
  told = save(false, case[1], case[2], case[3])
  local label = "half done: " .. case[1] .. ", " .. tostring(case[2]) .. ", " .. tostring(case[3])
  check(told and told.title == T .. case[4] .. ")@" and told.message == case[5] and not told.clearAt, label,
    told and (tostring(told.title) .. " | " .. tostring(told.message)))
  check(state.radioSaveEdit == nil, label .. ": the radio's part is told once")
end
told = save(true, "saved")
check(told and told.title == "@i18n(app.save.saved_title)@" and told.message == "@i18n(app.save.done_message)@" and told.clearAt,
  "saved: the shared notice, and it goes by itself", told and told.message)
-- A page that made its own notice keeps it, whatever else it returns, and there is one notice only.
page.onSave = function(ctx)
  ctx.reportSave({ ok = false, title = "Own title", message = "Own sentence." })
  return false, "busy"
end
state.saveOutcome = nil
onSave(true)
local action = state.pendingSaveAction
state.pendingSaveAction = nil
action()
check(state.saveOutcome and state.saveOutcome.title == "Own title" and state.saveOutcome.message == "Own sentence.",
  "a page's own notice is not replaced by the reason it returns")
page.onSave = nil

-- ─── Every record helper the pages share leaves memory with its page ─────────────────────────────
-- Loaded through the shared module cache, a helper stays there until app/pages/init.lua lets it go by name.
do
  local file = assert(io.open("src/rfsuite/app/pages/init.lua", "rb"))
  local released = assert(string.match(file:read("a"), "SHARED_RECORDS = (%b{})"), "the list of shared records")
  file:close()
  -- Held by more than the pages, so it stays.
  local STAYS = { model_target = true }
  local found, list = 0, io.popen("grep -rhoE 'rfsuite.require( or loadModule\\))?\\(\"lib/settings_core/[a-z_]+' src/rfsuite/app/pages")
  for line in list:lines() do
    local name = string.match(line, "([a-z_]+)$")
    found = found + 1
    check(STAYS[name] or string.find(released, '"' .. name .. '"', 1, true) ~= nil, name .. " is released with its page")
  end
  list:close()
  check(found >= 30, "the pages that load a shared record were read", found)
end

-- ─── No page hands a callee's further values to the host ─────────────────────────────────────────
-- `return f()` passes on every value of f, and the host takes the second one for a reason. In an onSave such a call
-- stands in parentheses, is part of a larger expression, or makes the very answer the host reads: these, of which the
-- reader's give true alone, or false and the reason (tasks/msp/save_pipeline.lua, M.start).
local ONE_VALUE = { saveRadio = true, ["ViewState.saved"] = true, ["Reader.save"] = true, ["Reader.saveRecord"] = true,
  saveModes = true, saveAdjustments = true, ["ui.override:save"] = true, ["Servos.save"] = true }
local function tailCalls(source)
  local found, saves = {}, 0
  local lines, indent = {}, nil
  for line in string.gmatch(source .. "\n", "(.-)\r?\n") do lines[#lines + 1] = line end
  for _, line in ipairs(lines) do
    if indent then
      if string.match(line, "^" .. indent .. "end") then indent = nil
      else
        local name, rest = string.match(line, "return%s+([%w_%.:]+)(%b())%s*$")
        if not name then name, rest = string.match(line, "return%s+([%w_%.:]+)(%b())%s+end%s*$") end
        if not name then name = string.match(line, "return%s+([%w_%.:]+)%([^%)]*$") rest = name and "" or nil end
        if name and name ~= "function" and not ONE_VALUE[name] then found[#found + 1] = name end
      end
    else
      local lead = string.match(line, "^(%s*)function%s+[%w_]+[%.:]onSave%s*%(")
      if lead then indent, saves = lead, saves + 1 end
    end
  end
  return found, saves
end
local bad = tailCalls("function M.onSave(ctx)\n  return other(ctx)\nend\n")
check(#bad == 1, "control: a passed on call is found")
check(#tailCalls("function M.onSave(ctx)\n  return (other(ctx))\nend\n") == 0, "control: one in parentheses is not")
local saves, list = 0, io.popen("find src/rfsuite/app/pages src/rfsuite/widgets/dashboard/themes -name '*.lua'")
for path in list:lines() do
  local file = assert(io.open(path, "rb"))
  local found, count = tailCalls(file:read("a"))
  file:close()
  saves = saves + count
  -- flight_log compares the answer in the last line of the call, which this reading does not see.
  if not string.find(path, "tools/flight_log/page.lua", 1, true) then
    check(#found == 0, path .. ": onSave passes on every value of a call", table.concat(found, ", "))
  end
end
list:close()
check(saves > 60, "every page's onSave was read", saves)
Stubs.releaseCard()
print(string.format("page states: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
