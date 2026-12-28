-- The one reader of the pages (lib/settings_core/record_reader.lua) on the real MSP queue, against a scripted flight controller
-- that can be busy, silent, too short, refusing or another one: what a page may show and save after each of them, and that a
-- stop by the instruction limit at any place, once or twice in a row, leads to the same end.
-- Offline, from the repository root:
--   lua5.3 bin/settings_core/verify_record_reader.lua [--verbose]
local verbose = arg and arg[1] == "--verbose"
local source = "src/rfsuite/"
local checks, failures = 0, 0
local function check(ok, label, got)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if not ok or verbose then print((ok and "ok   " or "FAIL ") .. label .. (got ~= nil and ": " .. tostring(got) or "")) end
end

local withRecordRule = dofile("bin/settings_core/page_record_rule.lua")
local readerChunk = assert(loadfile(source .. "lib/settings_core/record_reader.lua"))
local queueChunk = assert(loadfile(source .. "tasks/msp/queue.lua"))
local cacheChunk = assert(loadfile(source .. "tasks/msp/cache.lua"))

-- The records of this world. `bound`: it belongs to the active profile.
local API = {
  one = { command = 1, minimum = 2 }, two = { command = 2, minimum = 1 }, three = { command = 3, minimum = 1 },
  bound = { command = 4, minimum = 1, profile = true }, row = { command = 222, minimum = 1 }, loose = { command = 6 },
}
for _, api in pairs(API) do
  api.writeCommand, api.buildWritePayload = 1000, function(data) return { data.value } end
  api.parse = function(buf) return buf[1] ~= 255 and { value = buf[1], length = #buf } or nil end
end
API.status = assert(loadfile(source .. "tasks/msp/api/status.lua"))()

local w, Reader
-- The queue's own clock, where it is not handed the time: a cleared request keeps its command quiet for a while.
function getTime() return w.now * 100 end
-- `reads`, and what differs from the plain description.
local function world(reads, more)
  w = { now = 0, profile = 1, sends = {}, accepted = {}, applied = 0, shown = 0, redraws = 0, answers = {
    [1] = { 11, 0 }, [2] = { 22 }, [3] = { 33 }, [61] = { 1 }, [50] = { 1 }, [40] = { 1 }, [96] = { 1 }, [109] = "no", [4] = function() return { 40 + w.profile } end,
    -- The flight controller's own profile: `w.active`, or the one the telemetry says.
    [101] = function() local status = { table.unpack(API.status.simulatorResponse) } status[24] = (w.active or w.profile or 1) - 1 return status end,
    [222] = function(payload) return { 100 + (payload and payload[1] or 0) } end } }
  local session = { mcu_id = "A", signature = "A" }
  local link = { id = "A", up = true, cleaned = true }
  local state = { lastConnected = true, lastArmed = false, values = { mcuId = "A" }, link = link, pageVisit = { link = link } }
  w.session, w.state = session, state
  local runtime = withRecordRule({ getState = function() return state end,
    completePageRead = function(message) w.accepted[#w.accepted + 1] = message end })
  local modules = { ["tasks/msp/runtime.lua"] = runtime, ["tasks/msp/cache.lua"] = cacheChunk(),
    ["lib/profile.lua"] = { setSessionPidProfile = function(index) session.activeProfile = index end, setSessionRateProfile = function() end, getLive = function() return w.profile end, getActivePidProfile = function() return w.profile end, getActiveRateProfile = function() return w.profile end },
    ["tasks/msp/save_pipeline.lua"] = { start = function(desc) w.save = desc; return true end } }
  _G.__rfsuite_msp_runtime_module = runtime
  _G.rfsuite = { session = session, tasks = {}, paths = { core = "/core" }, require = function(path) return assert(modules[path], path) end }
  function loadScript(path)
    local name = string.match(path, "^/core/tasks/msp/api/(.+)%.lua$")
    return name and API[name] and function() return API[name] end or nil
  end
  -- What is on its way back, in the order it was asked for. `w.delay(n, command)`: seconds until the n-th request is answered.
  local inbox = {}
  local common = { txPending = function() return false end, processTxQ = function() end,
    sendRequest = function(command, payload)
      w.sends[#w.sends + 1] = command
      local at = w.now + (w.delay and w.delay(#w.sends, command) or 0)
      local before = inbox[#inbox]
      inbox[#inbox + 1] = { command, payload, at = before and math.max(before.at, at) or at }
      return true
    end,
    pollReply = function()
      local due = inbox[1]
      if not due or due.at > w.now + 0.001 then return end
      table.remove(inbox, 1)
      local command, payload = due[1], due[2]
      local answer = w.answers[command]
      if type(answer) == "function" then answer = answer(payload) end
      if answer == nil then return end
      if answer == "no" then return command, {}, true end
      return command, answer, false
    end }
  w.queue = queueChunk().new(common, { isSimulator = false, commandInterval = 0, interMessageDelay = 0, timeout = 0.3, maxRetries = 2,
    drainMaxPolls = 0, linkNow = function() return state.link end,
    linkFor = function(message) message.__pageVisit = state.pageVisit; return state.pageVisit.link end,
    notePageRead = function(message, id) message.__pageReadId = id end,
    meantFor = function(owner) return owner == nil or owner.id == state.link.id end })
  state.queue = w.queue
  Reader = readerChunk()
  w.ui = { config = {}, dirty = false, runtime = { requestRebuild = function() w.redraws = w.redraws + 1 end } }
  w.spec = { key = "record", pageId = "page", reads = reads,
    apply = function(_, records) w.applied = w.applied + 1; w.records = records; return { records = records } end,
    show = function(ui, record) w.shown = w.shown + 1; ui.config = { value = (record.records.one or record.records.bound or {}).value } end }
  for key, value in pairs(more or {}) do w.spec[key] = value end
  return w.ui, w.spec
end

-- One pass of the tool: the MSP tick, then the page's wakeup.
local function pass()
  w.now = w.now + 0.1
  local press = w.press
  w.press = nil
  if press then press() end
  w.queue:processQueue(w.now)
  Reader.wakeup(w.ui, w.spec)
end
local function run(n) for _ = 1, n do pass() end end
local function visit() return w.ui.runtime end
local function sends() return table.concat(w.sends, " ") end
local function ready() return Reader.canSave(w.ui, w.spec) == true end
local function moved(id)
  local state = w.state
  state.link.up = false
  state.link = { id = id, up = true, cleaned = true }
  state.values.mcuId, w.session.mcu_id = id, id
end

do -- The plain way, and what the page is told meanwhile.
  local ui, spec = world({ { api = "one" }, { api = "two" } })
  check(not ready(), "nothing read: not to be saved")
  pass()
  local view, progress, text = Reader.view(ui, w.spec, nil, "Reading", "Page")
  check(view == "loading" and progress() == 0 and text == "Reading", "the loading view, at its start", view)
  run(3)
  check(view == "loading" and progress() >= 0.5, "half way behind the first of two", progress())
  run(6)
  check(ready() and ui.config.value == 11 and w.records.two.value == 22 and sends() == "1 2", "both records read, shown and to be saved", sends())
  check(Reader.view(ui, w.spec) == nil and progress() == 1, "no view of its own any more")
  check(w.session.record == visit().record and #w.accepted == 1 and w.accepted[1].command == 2, "kept in the session, accepted with the last reply")
  check(Reader.canEdit(ui, spec, visit(), visit().readToken) and not Reader.canEdit(ui, spec, visit(), {}), "a control of this read may change it, one of another not")
  w.state.lastArmed = true
  check(not Reader.canEdit(ui, spec, visit(), visit().readToken), "nor while the model is armed")
  w.state.lastArmed = false
  run(10)
  check(sends() == "1 2", "and it is not read again", sends())
end

for _, case in ipairs({ { "silent", nil }, { "refusing", "no" }, { "too short", { 11 } }, { "not to be read", { 255, 0 } } }) do
  local name, answer = case[1], case[2]
  local ui = world({ { api = "one" }, { api = "two" } })
  local good = w.answers[1]
  w.answers[1] = answer
  run(40)
  check(visit().readFailed == true and not ready() and w.applied == 0 and w.session.record == nil, name .. ": nothing shown, nothing to save")
  check(Reader.view(ui, w.spec, nil, "Reading", "Page") == "failed", name .. ": and it is said")
  local before = #w.sends
  run(40)
  check(#w.sends == before, name .. ": not asked for ever", #w.sends - before)
  w.answers[1] = good
  Reader.read(ui, w.spec, false)
  run(12)
  check(ready() and Reader.view(ui, w.spec) == nil, name .. ": Reload heals it")
end

do -- A refusal that is an answer.
  local ui = world({ { api = "one" }, { api = "two", refused = "unsupported" } }, { apply = function(_, records)
    if records.two == "unsupported" then return false, "no_gps" end
    return { records = records } end })
  w.answers[2] = "no"
  run(12)
  check(visit().readFailed == false and Reader.view(ui, w.spec) == nil, "an answered no is no failed read")
  local ok, why = Reader.canSave(ui, w.spec)
  check(ok == false and why == "no_gps", "nothing to save, with the reason", why)
  local before = #w.sends
  run(20)
  check(#w.sends == before and before == 2, "asked once, and not again", sends())
  w.answers[2] = nil
  Reader.read(ui, w.spec, false)
  run(40)
  check(visit().readFailed == true, "no answer at all is not taken for that no")
end

for place = 1, 3 do
  for name, answer in pairs({ refusing = "no", short = {}, silent = false }) do
    local reads = { { api = "one" }, { api = "two" }, { api = "three" } }
    reads[place].optional = true
    local ui = world(reads)
    w.answers[place] = answer or nil
    run(40)
    local missing = ({ "one", "two", "three" })[place]
    check(ready() and w.records[missing] == nil and Reader.view(ui, w.spec) == nil, "optional record " .. place .. " " .. name .. ": read without it", sends())
    local others = 0
    for _ in pairs(w.records) do others = others + 1 end
    check(others == 2, "optional record " .. place .. " " .. name .. ": the others are there", others)
  end
end

do -- Another flight controller, or none, between two replies.
  for _, id in ipairs({ "B", "A" }) do
    world({ { api = "one" }, { api = "two" } })
    repeat pass() until #w.sends == 2
    w.state.link.up, w.state.lastConnected = false, false
    w.queue:clear()
    run(5)
    check(w.applied == 0 and not ready() and w.session.record == nil and #w.sends == 2, "the link gone between two replies, before " .. id .. ": nothing taken, nothing asked", sends())
    check(Reader.view(w.ui, w.spec, nil, "Reading", "Page") == "loading", "the page waits")
    w.answers[1] = { 55, 0 }
    moved(id)
    w.state.pageVisit, w.state.lastConnected = { link = w.state.link }, true
    run(12)
    check(ready() and w.ui.config.value == 55 and w.applied == 1 and sends() == "1 2 1 2", id .. " there now: read from the first record on", sends())
  end
  world({ { api = "one" }, { api = "two" } })
  repeat pass() until #w.sends == 1
  w.state.values.mcuId, w.state.link.id = "B", "B"
  run(1)
  check(w.applied == 0 and not ready(), "an id the session does not know yet: not taken")
  w.session.mcu_id = "B"
  run(12)
  check(ready() and w.applied == 1, "read again once it does", sends())
  w.answers[1] = { 11, 0 }
  world({ { api = "one" } })
  w.session.mcu_id = "never"
  run(60)
  check(visit().readFailed == true and #w.sends == 6, "and not for ever where it never does", sends())
  world({ { api = "one" } })
  w.state.lastArmed = true
  run(20)
  check(#w.sends == 0 and not visit().readFailed, "armed: nothing is asked, and it is no failed read")
  w.state.lastArmed = false
  run(8)
  check(ready(), "read once disarmed")
end

do -- Read before the flight controller had said who it is.
  local ui, spec = world({ { api = "one" } })
  local runtime, needed = _G.__rfsuite_msp_runtime_module, true
  runtime.pageReadNeedsRefresh = function() return needed and w.state.link.id ~= nil end
  runtime.completePageRead = function() if w.state.link.id ~= nil then needed = false end end
  w.session.mcu_id, w.state.values.mcuId, w.state.link.id = nil, nil, nil
  run(20)
  check(ready() and sends() == "1", "no id yet: read once", sends())
  w.session.mcu_id, w.state.values.mcuId, w.state.link.id = "A", "A", "A"
  run(8)
  check(ready() and sends() == "1 1" and not needed, "read once more when it is known", sends())
  run(20)
  check(sends() == "1 1", "and not again", sends())
  needed, ui.dirty, visit().idRead = true, true, nil
  run(8)
  check(sends() == "1 1" and ui.dirty, "not under a changed value", sends())
  ui.dirty, runtime.completePageRead = false, function() end
  run(60)
  check(sends() == "1 1 1", "asked for once, also where that does not settle it", sends())
end

do -- The profile.
  local ui, spec = world({ { api = "bound" } }, { profile = "pid" })
  w.answers[4] = function() local value = 40 + w.profile; w.profile = 2; return { value } end
  run(5)
  w.answers[4] = function() return { 40 + w.profile } end
  run(12)
  check(ready() and ui.config.value == 42 and visit().readProfile == 2, "switched while the reply was out: read again under the new one", ui.config.value)
  check(w.session.activeProfile == 1, "and the session is told which one it is", w.session.activeProfile)
  world({ { api = "one" }, { api = "bound" } }, { profile = "pid" })
  repeat pass() until #w.sends == 2
  w.profile = 2; Reader.wakeup(w.ui, w.spec); w.profile = 1
  run(14)
  check(ready() and sends() == "101 1 101 1 4 101", "to and fro is seen as well", sends())
  -- What the telemetry says does not name the profile: nothing, a reading that stands still, and one that is behind.
  for _, says in ipairs({ false, 1 }) do
    ui, spec = world({ { api = "one" }, { api = "bound" } }, { profile = "pid", show = function(page, record) page.config = { value = record.records.bound.value } end })
    w.profile, w.active = says or nil, 2
    w.answers[4] = function() return { 40 + w.active } end
    run(10)
    check(ready() and ui.config.value == 42 and visit().readProfile == 2, "the flight controller names the profile, telemetry " .. tostring(says), visit().readProfile)
    local asked = #w.sends
    run(20)
    check(#w.sends == asked and ready(), "and a reading that has not changed is no reason to read again", sends())
    ui.dirty, w.active = true, 1
    check(ready() and visit().readProfile == 2, "a switch nobody has told the radio of is left to the save", visit().readProfile)
    check(Reader.reload(ui, spec) == true, "Reload")
    run(10)
    check(ready() and ui.config.value == 41 and visit().readProfile == 1, "Reload shows the values of the other one", ui.config.value)
  end
  w.profile = 2
  run(10)
  check(visit().readProfile == 1 and ready(), "a reading that has moved is asked about, and the flight controller has the last word", visit().readProfile)
  -- Switched without any telemetry between the first question and the last: seen by the two answers.
  world({ { api = "one" }, { api = "bound" } }, { profile = "pid" })
  w.profile, w.active = nil, 1
  w.answers[1], w.answers[4] = function() w.active = 2 return { 11, 0 } end, { 42 }
  run(20)
  check(ready() and visit().readProfile == 2 and sends() == "101 1 4 101 101 1 4 101", "between the two questions: read again", sends())
  -- And one that never stops.
  ui, spec = world({ { api = "bound" } }, { profile = "pid" })
  w.profile, w.active = nil, 1
  w.answers[4] = function() w.active = 3 - w.active return { 40 } end
  run(80)
  local count = #w.sends
  run(20)
  check(visit().readFailed and not ready() and #w.sends == count and count == 18, "switched again and again: the read fails, and is said", count)
  w.answers[4] = function() return { 40 + w.active } end
  check(Reader.reload(ui, spec) == true, "Reload behind it")
  run(12)
  check(ready() and ui.config.value == 40 + w.active, "and once it is quiet everything is there", ui.config.value)
  -- A flight controller that does not answer the question.
  world({ { api = "bound" } }, { profile = "pid" })
  w.answers[101] = nil
  run(120)
  check(visit().readFailed and not ready(), "which profile it is stays unanswered: a failed read")
  ui, spec = world({ { api = "bound" } }, { profile = "pid" })
  run(10)
  w.profile = 3
  check(select(2, Reader.canSave(ui, spec)) == "profile_changed", "switched behind the read: not to be saved, and why")
  run(8)
  check(ready() and ui.config.value == 43, "and read again by itself", ui.config.value)
  ui.dirty, w.profile = true, 4
  local before = #w.sends
  run(8)
  check(#w.sends == before and ui.dirty and ui.config.value == 43, "not over a changed value")
end

do -- Lists and records that depend on an earlier one.
  local ui = world({ { api = "one" }, { api = "row", key = "rows", count = function(records) return records.one.value - 8 end,
    payload = function(_, n) return { n } end }, { api = "two", when = function(records) return #(records.rows or {}) == 3 end } })
  local last, back = 0, false
  for _ = 1, 20 do pass(); if ui.progress < last then back = true end; last = ui.progress end
  check(ready() and #w.records.rows == 3 and w.records.rows[1].value == 101 and w.records.rows[3].value == 103, "a list as long as an earlier record says", sends())
  check(w.records.two ~= nil and not back and last == 100, "a record asked for by what came before; the progress never goes back")
  world({ { api = "row", key = "rows", count = 0 }, { api = "one" }, { api = "two", when = function() return false end } })
  run(10)
  check(ready() and w.records.rows == nil and sends() == "1", "an empty list and a record not wanted are not asked for", sends())
end

do -- A list whose answers come late, in the order they were asked for: one held back with every gap behind it, then any of them.
  local rowOf = function(_, n) return { n } end
  local right, wrong, given, repeated
  local function count(delay)
    world({ { api = "row", key = "rows", count = 4, payload = rowOf } })
    w.delay = delay
    pass()
    for _ = 1, 200 do if visit().readPending == false then break end; pass() end
    local rows = w.records and w.records.rows
    if #w.sends > 4 then repeated = repeated + 1 end
    if visit().readFailed then given = given + 1
    elseif ready() and #rows == 4 and rows[1].value == 101 and rows[2].value == 102 and rows[3].value == 103 and rows[4].value == 104 then right = right + 1
    else wrong = wrong + 1 end
  end
  right, wrong, given, repeated = 0, 0, 0, 0
  for late = 1, 4 do
    for hold = 0, 16 do
      for _, gap in ipairs({ 0, 0.1, 0.2, 0.3, 0.4, 0.7, 1.1 }) do
        count(function(n) return n == late and hold / 10 or n == late + 1 and gap or 0 end)
      end
    end
  end
  check(repeated > 200 and right > 400, "a list with one late answer: parts were asked for again, most were read (control)", repeated .. ", " .. right)
  check(wrong == 0, "every part has its own values, however late one answer is", right .. " right, " .. wrong .. " wrong, " .. given .. " given up")
  right, wrong, given, repeated = 0, 0, 0, 0
  local seed = 1
  local function random(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed // 65536 % n
  end
  for _ = 1, 3000 do
    local delays = {}
    count(function(n)
      delays[n] = delays[n] or random(3) == 0 and random(12) / 10 or 0
      return delays[n]
    end)
  end
  check(repeated > 1000 and right > 1000, "any of the answers late: parts were asked for again, many were read (control)", repeated .. ", " .. right)
  check(wrong == 0, "every part has its own values, whichever answers are late", right .. " right, " .. wrong .. " wrong, " .. given .. " given up")
  -- Three records of one command, told apart by their payload alone, as the mixer's inputs are.
  right, wrong, given, repeated = 0, 0, 0, 0
  for late = 1, 3 do
    for hold = 0, 20 do
      for _, gap in ipairs({ 0, 0.2, 0.4, 0.7, 1.1 }) do
        world({ { api = "row", key = "a", payload = { 1 } }, { api = "row", key = "b", payload = { 2 } }, { api = "row", key = "c", payload = { 3 } } })
        w.delay = function(n) return n == late and hold / 10 or n == late + 1 and gap or 0 end
        for _ = 1, 200 do pass(); if visit().readPending == false then break end end
        local records = w.records or {}
        if #w.sends > 3 then repeated = repeated + 1 end
        if visit().readFailed then given = given + 1
        elseif ready() and records.a.value == 101 and records.b.value == 102 and records.c.value == 103 then right = right + 1
        else wrong = wrong + 1 end
      end
    end
  end
  check(repeated > 100 and right > 200, "records told apart by their payload: some were asked for again, most were read (control)", repeated .. ", " .. right)
  check(wrong == 0, "each has its own values", right .. " right, " .. given .. " given up, " .. wrong .. " wrong")
  -- The page is left while a part is out, and opened again: the next visit begins the list, and the answer comes then.
  local first = nil
  right, wrong, given, repeated = 0, 0, 0, 0
  for away = 0, 25 do
    for hold = 0, 30 do
      local ui = world({ { api = "row", key = "rows", count = 3, payload = function(_, n) return { n + (w.shift or 0) } end } })
      w.delay = function(n) return n == 2 and hold / 10 or 0 end
      repeat pass() until #w.sends == 2
      w.queue:clear()
      w.state.pageVisit = { link = w.state.link }
      for _ = 1, away do w.now = w.now + 0.1; w.queue:processQueue(w.now) end
      w.shift = 50 -- the next visit shows other parts of the same record: another servo
      ui.runtime = {}
      for _ = 1, 120 do if visit().readPending == false then break end; pass() end
      local rows = w.records and w.records.rows
      if #w.sends > 5 then repeated = repeated + 1 end
      if ready() and rows and rows[1].value == 151 and rows[2].value == 152 and rows[3].value == 153 then right = right + 1
      elseif visit().readFailed then given = given + 1
      else wrong = wrong + 1; first = first or away .. "/" .. hold .. " " .. sends() end
    end
  end
  check(repeated > 100, "a page left in the middle of a list: the next visit asks another question first (control)", repeated)
  check(wrong == 0 and right > 600, "and gets its own values", right .. " right, " .. given .. " given up, " .. wrong .. " wrong " .. tostring(first))
  world({ { api = "row", key = "rows", count = 2, payload = rowOf } })
  w.answers[222] = nil
  run(120)
  check(visit().readFailed == true and sends() == "222 61 222 50 222 40 222 96 222 109 222", "a part that is never answered: asked for again behind changing questions, then given up", sends())
  world({ { api = "row", key = "rows", count = 2, payload = rowOf } })
  for _, command in ipairs({ 222, 61, 50, 40, 96, 109 }) do w.answers[command] = nil end
  run(120)
  check(visit().readFailed == true and sends() == "222 61 50 40 96 109", "no question is asked a second time while its first answer may still come", sends())
  -- The questions prove something only while nobody else asks them: an answer of somebody else's would be taken for theirs.
  local texts, questions, asked = {}, { [61] = true, [50] = true, [40] = true, [96] = true, [109] = true }, {}
  for name in io.popen("find src/rfsuite -name '*.lua'"):lines() do
    local file = io.open(name)
    if file then texts[name] = file:read("a"); file:close() end
  end
  local names = {}
  for name, text in pairs(texts) do
    local api = string.match(name, "/tasks/msp/api/([%w_]+)%.lua$")
    for command in string.gmatch(text, "[^%w_]command%s*=%s*(%d+)") do
      if questions[tonumber(command)] then
        if api then names[#names + 1] = api else asked[#asked + 1] = name .. ":" .. command end
      end
    end
  end
  for name, text in pairs(texts) do
    for _, api in ipairs(names) do
      if not string.find(name, "/api/" .. api .. ".lua", 1, true) and string.find(text, "%f[%w_]" .. api .. "%f[^%w_]") then asked[#asked + 1] = name .. ":" .. api end
    end
  end
  check(#names == 4, "the modules of these questions are known (control)", table.concat(names, ", "))
  -- What a page asks for has to say how short its reply may be, and a page with a record of the active profile which one.
  local reads, pages, lacking = 0, 0, {}
  for name, text in pairs(texts) do
    if string.find(name, "/app/pages/", 1, true) and string.find(text, "settings_core/record_reader.lua", 1, true) then
      pages = pages + 1
      for api in string.gmatch(text, "{ api = \"([%w_]+)\"") do
        local module = texts["src/rfsuite/tasks/msp/api/" .. api .. ".lua"] or ""
        reads = reads + 1
        if not string.find(module, "\n%s*minimum = %d+,") then lacking[#lacking + 1] = name .. ": no minimum in " .. api end
        if string.find(module, "\n%s*profile = true,") and not string.find(text, "%f[%w]profile = ")
          and not string.find(text, "{ api = \"" .. api .. "\", anyProfile = true", 1, true) then lacking[#lacking + 1] = name .. ": no profile for " .. api end
      end
    end
  end
  check(pages > 0 and reads >= pages, "the pages' descriptions are found (control)", pages .. " pages, " .. reads .. " reads")
  check(#lacking == 0, "every record a page asks for is described", table.concat(lacking, "; "))
  check(#asked == 0, "nothing else in the suite asks these questions", table.concat(asked, ", "))
end

do -- What the pilot changes, and what an unasked read may do to it.
  local ui, spec = world({ { api = "one" } })
  run(6)
  local record = visit().record
  w.session.record = nil
  ui.config.value, ui.dirty = 77, true
  run(8)
  check(ui.config.value == 77 and ready() and sends() == "1", "record gone from the session, value changed: it stands and can be saved", sends())
  ui.dirty = false
  run(8)
  check(ui.config.value == 11 and ready() and sends() == "1 1" and visit().record ~= record, "nothing changed: read again", sends())
  Reader.read(ui, spec, true)
  ui.config.value, ui.dirty = 78, true
  run(8)
  check(ui.config.value == 78 and ui.dirty and ready(), "changed while an unasked read was out: it stands")
  Reader.read(ui, spec, false)
  check(ui.dirty == false, "Reload is the pilot's word: the change goes")
  run(8)
  check(ui.config.value == 11 and ready(), "and the values of the flight controller are there")
  Reader.read(ui, spec, false)
  ui.config.value, ui.dirty = 80, true
  run(8)
  check(ui.config.value == 80 and ui.dirty and ready(), "a value changed behind the press of Reload stands")
  w.session.signature, w.session.record = "B", nil
  ui.config.value, ui.dirty = 79, true
  run(8)
  check(ui.config.value == 11 and not ui.dirty, "another flight controller's session: the change does not stand")
end

do -- A save.
  local ui, spec = world({ { api = "one" } }, { shared = { "record", "other" } })
  run(6)
  ui.config.value, ui.dirty = 12, true
  local told = {}
  Reader.save(ui, spec, { steps = {}, onSaved = function() told[#told + 1] = "saved" end, onDone = function() told[#told + 1] = "done" end })
  check(w.save.pageId == "page" and #w.save.invalidateSessionKeys == 2, "the save makes every name of the record old")
  _G.rfsuite.tasks.savePipeline = { run = { desc = w.save }, pending = {} }
  check(not ready(), "not to be saved again while it runs")
  w.answers[1] = { 12, 0 }
  w.save.onSaved()
  w.save.onDone({ saved = true })
  _G.rfsuite.tasks.savePipeline = { pending = {} }
  check(table.concat(told, " ") == "saved done" and not ui.dirty and not ready(), "stored: the page's own part is told, the record is old", table.concat(told, " "))
  w.session.record, w.state.pageVisit.accepted.record = nil, nil
  pass()
  ui.config.value, ui.dirty = 13, true
  run(8)
  check(sends() == "1 1" and ui.config.value == 13 and ui.dirty and ready() and visit().record.records.one.value == 12,
    "read again behind it; a value changed meanwhile stands, on the new record", ui.config.value)
  Reader.save(ui, spec, { steps = {} })
  w.save.onDone({ saved = false })
  check(ui.dirty and ready(), "not stored: the change stands and can be saved again")
  Reader.save(ui, spec, { steps = {} })
  local old = ui.runtime
  ui.runtime = {}
  ui.dirty = true
  w.save.onSaved()
  w.save.onDone({ saved = true })
  check(ui.dirty and old.needsRead == nil, "a save of a visit that is over does not touch the next one")
end

do -- The plain page: one record, all its values, no functions of its own.
  local ui, spec = world({ { api = "bound" } }, { profile = "pid" })
  spec.apply, spec.show = nil, nil
  API.bound.writeCommand, API.bound.readsBack = 5, true
  API.bound.buildWritePayload = function(data) return { data.value, data.length } end
  check(Reader.view(ui, spec, nil, "Reading") == "loading", "the first read begins with the first look at the page")
  run(8)
  check(ready() and ui.config.value == 41 and Reader.profile(ui, spec) == 1, "every value of the record is on the page", ui.config.value)
  ui.config.value, ui.dirty = 9, true
  check(Reader.saveRecord(ui, spec) == true, "it can be saved")
  local step = w.save.steps[1]
  check(step.command == 5 and step.readCommand == 4 and step.payload[1] == 9 and step.payload[2] == 1, "what was read, with the page's values over it, read back")
  check(w.save.profileCheck.expected == 1 and w.save.profileCheck.kind == "pid", "for the profile it was read from")
  check(visit().record.value == 41, "the record itself stays as it was read", visit().record.value)
  spec.reads[2] = { api = "one" }
  w.save = nil
  check(Reader.saveRecord(ui, spec) == false and w.save == nil, "with two records and none named as the page's own nothing is saved")
  spec.record = "bound"
  check(Reader.saveRecord(ui, spec) == true and w.save.steps[1].command == 5, "named, it goes out with its own command")
  Reader.saveRecord(ui, spec, function(data) data.length = 7 end)
  local before = #w.sends
  _G.rfsuite.tasks.savePipeline = { outcome = {}, pending = {} }
  check(Reader.reload(ui, spec) == false and #w.sends == before and not visit().readPending, "no Reload while the notice of a save stands")
  _G.rfsuite.tasks.savePipeline = nil
  check(Reader.reload(ui, spec) == true and visit().readPending ~= false, "and one after it")
  check(w.save.steps[1].payload[1] == 41 and w.save.steps[1].payload[2] == 7, "or with those the page names")
end

do
  world({ { api = "loose" } })
  run(3)
  check(visit().readFailed == true and #w.sends == 0, "a record without a shortest reply is not read at all")
  world({ { api = "one" } })
  w.queue:add({ command = 3, processReply = function() end })
  run(12)
  check(ready() and sends() == "3 1", "behind another message in the queue", sends())
end

do -- A record the connect tasks read as well: cleared by them the page's stands, and theirs is taken over without a question.
  local ui, spec = world({ { api = "one" }, { api = "two", optional = true } }, { connectReads = true, record = "one",
    apply = function(ui, records) ui.beside = records.two return records.one end,
    show = function(ui, record) ui.config = { value = record.value } end })
  run(9)
  local asked = sends()
  w.session.record = nil
  run(3)
  check(ready() and sends() == asked, "cleared by the connect task, the page's own is still saved from", sends())
  w.redraws = 0
  w.session.record = { value = 11 }
  run(3)
  check(ready() and visit().record == w.session.record and w.redraws == 0, "the same values read again: nothing is drawn", w.redraws)
  w.session.record = { value = 77 }
  check(not ready(), "a newer record that the page does not show yet: not to be saved")
  run(3)
  check(ready() and ui.config.value == 77 and ui.beside ~= nil and w.redraws == 1 and sends() == asked, "newer values are shown, nothing is asked", sends())
  ui.config.value, ui.dirty = 5, true
  w.session.record = nil
  w.session.record = { value = 88 }
  run(3)
  check(ready() and ui.config.value == 5 and visit().record.value == 77, "a changed value keeps the record it was changed from")
  local plain
  ui, plain = world({ { api = "one" } })
  run(9)
  w.session.record = nil
  run(1)
  check(not ready(), "without that word a cleared record is read again")
end

-- A change made behind a stored save, while the page reads it back, stays over what is read.
do
  local ui, spec = world({ { api = "one" } }, { apply = function(_, records) return records.one end,
    show = function(ui, record) ui.config = { value = record.value } end })
  run(9)
  Reader.stored(ui)
  w.answers[1] = { 12, 0 }
  pass()
  local back = w.state.pageVisit.readsBack
  check(back and back() == true, "read back: said to the header's Save")
  check(visit().readPending and Reader.canEdit(ui, spec, visit(), visit().readToken) and not ready(), "read back: a value can be changed, and not saved yet")
  ui.config.value, ui.dirty = 5, true
  run(9)
  check(ready() and ui.dirty and ui.config.value == 5 and visit().record.value == 12, "changed while it was read back: it stays, on the new record", ui.config.value)
  check(back() == false, "read back: over, and said so")
  Reader.stored(ui)
  w.answers[1] = nil
  run(40)
  check(visit().readFailed == true and w.state.pageVisit.readsBack() == false, "a read-back that is given up keeps Save dark no longer")
  w.answers[1] = { 12, 0 }
  Reader.reload(ui, spec)
  run(9)
  Reader.reload(ui, spec)
  check(not Reader.canEdit(ui, spec, visit(), visit().readToken), "the pilot's own Reload: nothing can be changed meanwhile")
end

-- The same, and the profile is switched before that read is through: the change belongs to the profile it was made in. It stays
-- there, is not saved to the other one, and is saved once its own is active again. An unchanged page shows the new profile.
for _, changed in ipairs({ true, false }) do
  local ui, spec = world({ { api = "bound" } }, { profile = "pid" })
  w.answers[4] = function() return { 40 + w.profile } end
  run(12)
  check(ready() and ui.config.value == 41 and visit().readProfile == 1, "control: read under profile 1", ui.config.value)
  Reader.stored(ui)
  w.session.record, w.state.pageVisit.accepted.record = nil, nil -- as the save retires it
  pass()
  check(visit().readPending and Reader.canEdit(ui, spec, visit(), visit().readToken), "read back: a value can be changed")
  if changed then ui.config.value, ui.dirty = 5, true end
  w.profile = 2
  run(30)
  if changed then
    check(ui.dirty and ui.config.value == 5 and visit().readProfile == 1 and not visit().readPending, "switched while it was read back: the change stays with its profile", ui.config.value)
    check(select(2, Reader.canSave(ui, spec)) == "profile_changed", "and is not saved to the other one")
    w.profile = 1
    check(ready(), "but to its own, once that is active again")
  else
    check(ready() and not ui.dirty and ui.config.value == 42 and visit().readProfile == 2, "switched while it was read back, nothing changed: the new profile is shown", ui.config.value)
  end
end

do -- A part of a page that has a read of its own does not vouch for the rest of the page.
  world({ { api = "one" } }, { part = true })
  run(9)
  check(ready() and #w.accepted == 0, "a part is not told as the page's read", #w.accepted)
end

-- Behind Continue the save still runs, through the restart: what is changed then stays over the read that follows, but only on
-- the flight controller it was read from.
for _, board in ipairs({ "A", "B" }) do
  local ui, spec = world({ { api = "one" } }, { apply = function(_, records) return records.one end,
    show = function(ui, record) ui.config = { value = record.value } end })
  run(9)
  local run_ = { desc = { pageId = "page" } }
  _G.rfsuite.tasks.savePipeline = { run = run_, pending = {} }
  local function editable() return Reader.canEdit(ui, spec, visit(), visit().readToken) end
  check(not editable(), "while it is written nothing can be changed")
  run_.saved = true
  Reader.stored(ui)
  w.session.record = nil
  check(not editable(), "nor under the notice")
  run_.dismissed = true
  run(3)
  check(editable() and not ready(), "behind Continue a value can be changed, and not saved yet")
  ui.config.value, ui.dirty = 5, true
  if board == "B" then moved("B") end
  w.answers[1] = { 12, 0 }
  _G.rfsuite.tasks.savePipeline.run = nil
  run(12)
  if board == "A" then
    check(ready() and visit().record.value == 12 and ui.config.value == 5 and ui.dirty, "changed during the restart: it stays, on the new record", ui.config.value)
  else
    check(not ready() and not editable(), "another flight controller behind the restart: the page of the first is not saved to it")
  end
end

-- The end of a save behind Continue, stopped at every instruction: in what the page is told as the save is stored, in what it is
-- told as the run is over (then it is told once more), and in the passes that read back. A change made between the two is
-- refused at once, or it stays, counts as not saved, and is there behind the read.
do
  local lost, refused, kept, stops, held = 0, 0, 0, 0, 0
  for place = 1, 3 do
    local at = 0
    repeat
      at = at + 1
      local ui, spec = world({ { api = "one" } }, { apply = function(_, records) return records.one end,
        show = function(ui, record) ui.config = { value = record.value } end })
      run(9)
      ui.config.value, ui.dirty = 7, true
      assert(Reader.saveRecord(ui, spec, nil, true))
      local desc, run_ = w.save, { desc = w.save }
      local shared = { run = run_, pending = {} }
      _G.rfsuite.tasks.savePipeline = shared
      local hit = false
      local function stopped(fn, here)
        pcall(function()
          if here then debug.sethook(function() debug.sethook() hit = true error("CPU limit", 0) end, "", at) end
          fn()
          debug.sethook()
        end)
      end
      run_.saved = true
      stopped(desc.onSaved, place == 1)
      w.session.record = nil
      run_.dismissed = true
      run(2)
      local taken = Reader.canEdit(ui, spec, visit(), visit().readToken)
      if taken then ui.config.value, ui.dirty = 5, true end
      shared.run = nil
      local result = { saved = true, status = "done" }
      stopped(function() desc.onDone(result) end, place == 2)
      if place == 2 and hit then desc.onDone(result) end
      w.answers[1] = { 12, 0 }
      stopped(function() run(12) end, place == 3)
      run(12)
      if hit then stops = stops + 1 end
      -- What keeps the header's Save dark while the page reads back (ui/home.lua) has ended with the read.
      local back = w.state.pageVisit.readsBack
      if back and back() then held = held + 1 end
      if not taken then refused = refused + 1
      elseif ready() and ui.config.value == 5 and ui.dirty == true and visit().record.value == 12 then kept = kept + 1
      else lost = lost + 1 end
    until not hit
  end
  check(stops > 1000 and kept > 1000, "the end of a save stopped at " .. stops .. " places: the change is kept (control)", kept .. ", refused " .. refused)
  check(lost == 0, "a change made behind Continue is never taken and then lost", lost)
  check(held == 0, "and the header's Save is never kept dark behind it", held)
end

-- A handler that was stopped each time the queue called it is not called again: the request is owed once more.
do
  local ui = world({ { api = "one" } })
  pass()
  local message = visit().readPending.step.message
  check(message ~= nil and w.queue:holds(message), "a request is out (control)")
  message.errorHandler = function() error("CPU limit", 0) end
  w.queue:clear()
  pcall(pass)
  check(not w.queue:holds(message), "given up by the queue (control)")
  run(9)
  check(ready() and ui.config.value == 11, "a request the queue has given up is asked again", sends())
end

do -- A "no" behind a save means "not yet" where the description says so, and is a refusal in any other read.
  local ui, spec = world({ { api = "one" }, { api = "two", retryOnErrorReply = true } })
  local message
  spec.apply = function(_, records, _, _, accepted) message = accepted; return { records = records } end
  run(9)
  check(ready() and message ~= nil and message.command == 2 and message.buf[1] == 22, "apply is handed the last reply as it came")
  local good, left = w.answers[2], 2
  w.answers[2] = function() left = left - 1; return left < 0 and good or "no" end
  Reader.stored(ui)
  check(not ready() and not ui.dirty, "stored on a way of its own: not to be saved before it is read again")
  run(30)
  check(ready() and left < 0, "behind a save it is asked until it has the values", sends())
  left = 1000
  Reader.reload(ui, spec)
  run(60)
  check(not ready() and visit().readFailed and left > 990 and left < 1000, "in any other read the refusal ends it", left)
end

-- Stopped several times in a row at the same place: the queue gives a handler up that was stopped twice, and the read still has
-- to come to its end from the page's own passes.
for times = 1, 4 do
  local left
  local function limit() if left > 0 then left = left - 1; error("CPU limit", 0) end end
  local function limitedRun() for _ = 1, 60 do pcall(pass) end end
  local ui = world({ { api = "one" } })
  left = 0
  ui.runtime.requestRebuild = function() if w.queue.currentMessage or visit().readPending and visit().readPending.complete then limit() end end
  pass(); left = times
  limitedRun()
  check(left == 0 and ready() and ui.config.value == 11, "the end of a read stopped " .. times .. " times: read", left)
  ui = world({ { api = "one" } })
  w.answers[1], left = nil, 0
  ui.runtime.requestRebuild = function() if visit().readPending and visit().readPending.failed then limit() end end
  pass(); left = times
  limitedRun()
  check(left == 0 and visit().readFailed == true and visit().readPending == false, "the end of a failed read stopped " .. times .. " times: failed, and over", left)
  ui = world({ { api = "one", optional = true }, { api = "two", when = function() limit(); return true end } })
  w.answers[1], left = nil, times
  limitedRun()
  check(left == 0 and ready() and w.records.two.value == 22, "behind a missing record stopped " .. times .. " times: read without it", left)
  ui = world({ { api = "one" }, { api = "two", when = function() limit(); return true end } })
  left = times
  limitedRun()
  -- The queue may have given the handler up before the last of them; the read is over then as well, and the page says so.
  check(left < times and visit().readPending == false and (ready() or visit().readFailed), "behind a reply stopped " .. times .. " times: over", left)
end

-- Reload behind a failed read, stopped at every instruction of the press: read in the end, the page does not go on saying "failed".
do
  local wrong, at, stops = 0, 0, 0
  repeat
    at = at + 1
    local ui, spec = world({ { api = "one" } })
    w.answers[1] = "no"
    run(12)
    if at == 1 then check(visit().readFailed == true, "the first read has failed (control)") end
    w.answers[1] = { 11, 0 }
    local hit = false
    pcall(function() debug.sethook(function() debug.sethook() hit = true error("CPU limit", 0) end, "", at) Reader.reload(ui, spec) debug.sethook() end)
    if hit then stops = stops + 1 end
    run(12)
    if visit().readComplete and Reader.view(ui, spec) ~= nil then wrong = wrong + 1 end
  until not hit
  check(stops > 100 and wrong == 0, "Reload stopped at each of " .. stops .. " places: read is not shown as failed", wrong)
end

-- Stopped at every instruction of the passes of a read, once, and again at the same place of the next pass. The passes run the
-- same way every time, so the instructions of each are counted once and the stop is set to its place in the one it falls into.
local PASSES = 26
local function counted(build)
  build()
  local counts, total = {}, 0
  for i = 1, PASSES do
    local n = 0
    debug.sethook(function() n = n + 1 end, "", 1)
    pass()
    debug.sethook()
    counts[i], total = n, total + n
  end
  return counts, total
end
local function stopped(build, counts, at, twice)
  build()
  local index = 1
  while at > counts[index] do at, index = at - counts[index], index + 1 end
  local hits = 0
  for i = 1, PASSES do
    local stops = i == index or (twice and i == index + 1)
    local ok, err = pcall(function()
      if stops then debug.sethook(function() debug.sethook(); hits = hits + 1; error("CPU limit", 0) end, "", at) end
      pass()
      debug.sethook()
    end)
    debug.sethook()
    if not ok and err ~= "CPU limit" then return nil, err end
  end
  return true, hits
end
for name, case in pairs({
  ["a record, a list, a refusal, an optional one"] = { function()
    world({ { api = "one" }, { api = "row", key = "rows", count = 2, payload = function(_, n) return { n } end },
      { api = "two", refused = "none" }, { api = "three", optional = true } })
    w.answers[2], w.answers[3] = "no", {}
  end, function() return ready() and #w.records.rows == 2 and w.records.two == "none" and w.records.three == nil and w.ui.config.value == 11 end },
  ["a failed read"] = { function() world({ { api = "one" }, { api = "two" } }); w.answers[2] = {} end,
    function() return visit().readFailed == true and not visit().readPending and not ready() and w.applied == 0 end },
  ["a change behind a save"] = { function()
    local ui = world({ { api = "one" } })
    run(6)
    w.session.record, w.state.pageVisit.accepted.record, visit().needsRead, visit().readComplete = nil, nil, true, false
    Reader.wakeup(ui, w.spec)
    ui.config.value, ui.dirty = 55, true
  end, function() return ready() and w.ui.config.value == 55 and w.ui.dirty and #w.accepted >= 2 end },
  -- A press that is stopped before it has begun anything has done nothing; behind that it is carried out as a whole. The queue
  -- asks once more where it is stopped in the middle of a send.
  ["a Reload over a change"] = { function()
    local ui = world({ { api = "one" } })
    run(6)
    ui.config.value, ui.dirty = 57, true
    w.press = function() Reader.reload(ui, w.spec) end
  end, function()
    local value, dirty = w.ui.config.value, w.ui.dirty
    return ready() and visit().readPending == false and not w.ui.loading and (value == 11 and not dirty and #w.sends >= 2 or value == 57 and dirty and #w.sends == 1)
  end },
  ["a change from another flight controller's session"] = { function()
    local ui = world({ { api = "one" } })
    run(6)
    w.session.signature, w.session.record = "B", nil
    ui.config.value, ui.dirty = 56, true
  end, function() return ready() and w.ui.config.value == 11 and not w.ui.dirty end },
}) do
  local counts, total = counted(case[1])
  check(case[2](), name .. ": as it should be without a stop (control)", total .. " instructions")
  for _, twice in ipairs({ false, true }) do
    local bad, first, hits = 0, nil, 0
    for at = 1, total do
      local ok, count = stopped(case[1], counts, at, twice)
      if not ok or not case[2]() then bad = bad + 1; first = first or at .. (ok and "" or " " .. tostring(count)) end
      hits = hits + (ok and count or 0)
    end
    check(bad == 0 and hits >= total * (twice and 1.2 or 0.98), name .. ": stopped " .. (twice and "twice" or "once") .. " at each of " .. total .. " places",
      bad .. " wrong, first at " .. tostring(first) .. ", " .. hits .. " stops")
  end
end

print(string.format("record reader: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
