-- Complete indexed Swashplate records, from the actual page and API parsers.
-- The transport boundary is scripted here; verify_write_bound_to_board.lua covers hosted MSP.
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end

local page, queue, state, session, ctx, setters, saved, shared
local ids = { 2, 1, 4 }
local apis = { "mixer_config", "get_mixer_input_pitch", "get_mixer_input_roll", "get_mixer_input_collective" }
local raw = {}
for i, api in ipairs(apis) do raw[i] = assert(loadfile("src/rfsuite/tasks/msp/api/" .. api .. ".lua"))().simulatorResponse end
local function copy(t)
  local out = {}
  for i, v in ipairs(t) do out[i] = v end
  return out
end

local function world()
  setters, saved = {}, nil
  session = { mcu_id = "A" }
  shared = { pending = {} }
  rfsuite = { session = session, paths = dofile("src/rfsuite/lib/paths.lua"), palette = {}, tasks = { savePipeline = shared } }
  queue = { messages = {} }
  local link = { up = true, cleaned = true, id = "A" }
  state = { queue = queue, link = link, pageVisit = { link = link }, values = { mcuId = "A" }, lastConnected = true }
  function queue:add(message)
    message.__queuedOn, message.__for = state.link, state.pageVisit.link
    message.__pageVisit, message.__pageReadId = state.pageVisit, state.values.mcuId
    self.messages[#self.messages + 1] = message
  end
  local controls = { STATIC_SECTION_H = 20 }
  function controls.appendStaticSectionHeader() end
  function controls.appendComboSelect(_, _, _, _, label, _, _, setter)
    setters[label] = setter
    return 40
  end
  local modules = {
    ["ui/controls.lua"] = controls,
    ["ui/loading_overlay.lua"] = { append = function() end },
    ["tasks/msp/runtime.lua"] = dofile("bin/settings_core/page_record_rule.lua")({ getState = function() return state end, completePageRead = function() end }),
    ["tasks/msp/save_pipeline.lua"] = { unstored = function() return false end, takeResult = function() end, start = function(desc)
      saved = desc; shared.run = { desc = desc }; return true
    end }
  }
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if modules[relative] then return function() return modules[relative] end end
    return assert(loadfile("src/rfsuite/" .. relative))
  end
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/setup/mixer/swash/page.lua"))())
  ctx = { children = {}, x = 0, y = 0, w = 800, h = 480, requestRebuild = function() end }
  page.wakeup(ctx)
end

local function reply(buf)
  local m = table.remove(queue.messages, 1)
  assert(m, "expected read")
  m.processReply(m, buf)
  page.wakeup(ctx)
  return m
end

local function finish(data)
  data = data or raw
  for i = 1, 4 do
    check(not page.canSave(), "read step " .. i .. " alone is not saveable")
    local m = reply(data[i])
    check(m.command == (i == 1 and 42 or 174), "ordered read command " .. i)
    if i > 1 then check(m.payload and m.payload[1] == ids[i - 1], "indexed read " .. i) end
  end
  check(page.canSave(), "complete current record Save enabled")
  ctx.children = {}; page.build(ctx)
end

world(); finish()
setters["Elevator direction"](0)
check(page.onSave({}), "direction-only Save starts")
check(saved and saved.reboot == false and #saved.steps == 4, "direction-only Save keeps non-reboot policy")
check(not page.canSave(), "while Save runs, record cannot be saved again")
check(table.concat(saved.steps[1].payload, ",") == table.concat(raw[1], ","), "all untouched mixer bytes preserved")
check(table.concat(saved.steps[2].payload, ",") == "2,6,255,30,251,226,4", "negative pitch changes only signed rate")
for i=3,4 do
  local expected = { ids[i-1] }
  for _, value in ipairs(raw[i]) do expected[#expected+1]=value end
  check(table.concat(saved.steps[i].payload, ",") == table.concat(expected, ","), "untouched indexed input " .. i)
end
local desc = saved
if desc.onSaved then desc.onSaved() end
shared.run = nil
session.setup_mixer_swash = nil
if desc.onDone then desc.onDone({status="done",saved=true}) end
check(not page.canSave(), "stored save invalidates old read before repeat")
page.wakeup(ctx)
check(#queue.messages == 1, "stored direction edit owes a fresh read")
if #queue.messages == 1 then
  local newer = {copy(raw[1]), raw[2], raw[3], raw[4]}
  newer[1][21] = 27
  finish(newer)
  setters["Swashplate type"](2)
  check(page.onSave({}), "changed swashplate type starts Save")
  check(saved.reboot == true, "type change still requires reboot")
  check(saved.steps[1].payload[21] == 27 and saved.steps[1].payload[6] == 2, "fresh hidden byte and edited type both reach writer")
end

world()
reply(raw[1]); state.values.mcuId, state.link.id, session.mcu_id = "B", "B", "B"
-- The first record came from A, the others would come from B: the read begins again, and all four are B's.
local answers, early = 0, false
while #queue.messages > 0 do
  local m = queue.messages[1]
  reply(m.simulatorResponse)
  answers = answers + 1
  early = early or page.canSave() and answers < 5
end
check(not early, "mixed UID sequence refuses", answers)
check(answers == 5 and page.canSave(), "and all four records are read again from the board that is there", answers)
local cache = session.setup_mixer_swash
check(not cache or not cache.apiData, "mixed read cannot publish a complete cache")

world(); reply(raw[1]); reply({1,2,3,4,5})
check(not page.canSave(), "truncated indexed payload refuses")

world(); finish()
local staleSetter = setters["Elevator direction"]
page.onReload(); local stale = table.remove(queue.messages,1)
page.onClose(); page.wakeup(ctx)
stale.processReply(stale, raw[1])
check(#queue.messages == 1, "retired callback cannot admit an extra read")
while #queue.messages > 1 do table.remove(queue.messages) end
finish()
staleSetter(0)
check(not page.hasUnsavedChanges(), "retired editor cannot change new visit")
session.setup_mixer_swash = nil
check(not page.canSave(), "invalidated cache cannot Save")

print(string.format("Swashplate records: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
