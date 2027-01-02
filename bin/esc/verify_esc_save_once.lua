-- An ESC save writes its block once and always ends: with Reload pressed while the flight controller is asked who
-- it is, and with the pass that takes either answer stopped by the instruction limit at any point.
-- Offline, from the repository root:
--   lua5.3 bin/esc/verify_esc_save_once.lua            a save
--   lua5.3 bin/esc/verify_esc_save_once_opening.lua   the way to the first read
--   lua5.3 bin/esc/verify_esc_save_once_select.lua   the answers of the selection, and another ESC chosen
--   lua5.3 bin/esc/verify_esc_save_once_press.lua   the press of Save
--   lua5.3 bin/esc/verify_esc_save_once_again.lua   another Save right behind one that was stopped
-- The real Hobbywing V5 and AM32 pages and the real identity module, on a queue that keeps a message until its
-- answer was handled, hands a stopped answer in again, and gives a withheld message to its error handler.
local ROOT = "src/rfsuite/"
local part = ESC_SAVE_PART -- nil: a save
local PATHS = dofile(ROOT .. "lib/paths.lua")
local base = "app/pages/setup/esc_motors/esc_tools/escmfg/"
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end
local clock = 0
function getTime() return clock end
local function chunk(path) return assert(loadfile(ROOT .. path)) end
local identityChunk, uid = chunk("tasks/msp/page_identity.lua"), chunk("tasks/msp/api/uid.lua")()
local board = uid.parse(uid.simulatorResponse).mcuId

local function stopAt(fn, at)
  local n, hit = 0, false
  pcall(function()
    debug.sethook(function()
      n = n + 1
      if n == at then hit = true debug.sethook() error("CPU limit", 0) end
    end, "", 1)
    fn()
    debug.sethook()
  end)
  debug.sethook()
  return hit
end

local function newPage(family, apiName, unopened)
  clock = 1000
  local api = chunk("tasks/msp/api/esc_parameters_" .. apiName .. ".lua")()
  local link = { up = true, cleaned = true, id = board }
  local queue = { entries = {}, writes = 0 }
  local state = { queue = queue, link = link, values = { mcuId = board }, lastConnected = true, armedKnown = true,
    lastArmed = false, pageVisit = { link = link } }
  function queue:add(message)
    message.__pageVisit, message.__for, message.__pageReadId, message.__queuedOn = state.pageVisit, link, link.id, link
    self.entries[#self.entries + 1] = message
  end
  local Runtime = { getState = function() return state end, completePageRead = function() end,
    pageReadNeedsRefresh = function() return false end, otherBoardAnswered = function() end }
  _G.rfsuite = { palette = {}, paths = PATHS, session = { mcu_id = board } }
  -- The real rule of whether the page's record still stands, which the reader asks.
  dofile("bin/settings_core/page_record_rule.lua")(Runtime)
  _G.__rfsuite_msp_runtime_module = Runtime
  local identity = identityChunk().new(Runtime, state, function() return uid end)
  Runtime.pageIdentity = function() return identity end
  -- As tasks/msp/runtime.lua has it.
  Runtime.pageWrite = function()
    local write = state.pageWrite
    if write == nil or write.visit ~= state.pageVisit then return nil end
    return "asking"
  end
  local stubs = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function(_, _, fallback) return fallback end end,
      resetPageState = function(ui) ui.loaded = false; ui.dirty = false; ui.runtime = nil end },
    ["ui/controls.lua"] = setmetatable({ STATIC_SECTION_H = 1, appendComboSelect = function(_, _, _, _, label, _, _, onSelect)
      if label == "ESC Target" then state.chooseEsc = onSelect end
      return 1
    end }, { __index = function() return function() return 1 end end }), ["ui/loading_overlay.lua"] = {}, ["ui/confirm_dialog.lua"] = {},
    ["tasks/msp/runtime.lua"] = Runtime,
    ["app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua"] = {
      captureRead = function() return false end, remember = function() end, forget = function() end },
  }
  function loadScript(path)
    local relative = string.sub(path, #PATHS.core + 2)
    if stubs[relative] then return function() return stubs[relative] end end
    return loadfile(ROOT .. relative)
  end
  local h = { api = api, queue = queue, state = state }
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  h.page = chunk(base .. family .. "/page.lua")()
  for i = 1, 40 do
    local name, value = debug.getupvalue(h.page.hasUnsavedChanges, i)
    if name == "ui" then h.ui = value end
  end
  h.ctx = { requestRebuild = function() end, reportSave = function() end }
  -- One message; `at` stops the pass that handles its answer.
  function h.step(at)
    local message = queue.entries[1]
    if not message then return false end
    if message.sendIf and message.sendIf(message) ~= true and not message.sent then
      table.remove(queue.entries, 1)
      message.errorHandler(message, "withheld")
      return true
    end
    if message.command == api.writeCommand and message.isWrite and not message.sent then queue.writes = queue.writes + 1 end
    local reply = {}
    if message.command == uid.command then reply = uid.simulatorResponse
    elseif message.command == api.command then reply = api.simulatorResponse end
    message.buf = reply
    if at and stopAt(function() message.processReply(message, reply) end, at) then return true, true end
    if not at then message.processReply(message, reply) end
    table.remove(queue.entries, 1)
    message.sent = nil
    return true, false
  end
  function h.run()
    for _ = 1, 60 do
      clock = clock + 100
      h.page.wakeup(h.ctx)
      h.step()
    end
  end
  if unopened then return h end
  h.page.wakeup(h.ctx)
  h.run()
  return h
end

if part == nil then
for _, spec in ipairs({ { "hw5", "hw5" }, { "am32", "am32" }, { "omp", "omp", noReadBack = true }, { "yge", "yge" } }) do
  local family, apiName = spec[1], spec[2]
  local h = newPage(family, apiName)
  check(h.ui.parsedCache ~= nil, family .. ": the page has read the ESC")
  h.ui.dirty = true
  check(h.page.onSave(h.ctx) == true, family .. ": save accepted")
  h.run()
  check(h.queue.writes == 1 and not h.ui.saving and h.ui.parsedCache ~= nil, family .. ": a save writes once, reads back and ends")

  h = newPage(family, apiName)
  h.ui.dirty = true
  h.page.onSave(h.ctx)
  h.page.onReload(h.ctx)
  h.run()
  check(not h.ui.saving, family .. ": Reload during a save does not leave it saving")
  check(h.queue.writes <= 1, family .. ": Reload during a save does not repeat the write")
  h.ui.notice = nil
  check(h.page.onSave(h.ctx) == true, family .. ": the next save is accepted")

  for pass, name in ipairs({ "identity", "write" }) do
    local twice, open, unread, stops, at = 0, 0, 0, 0, 1
    while true do
      h = newPage(family, apiName)
      h.ui.dirty = true
      h.page.onSave(h.ctx)
      if pass == 2 then h.step() end
      local reads = 0
      local add = h.queue.add
      function h.queue:add(message)
        if message.command == h.api.command and not message.isWrite then reads = reads + 1 end
        return add(self, message)
      end
      local _, hit = h.step(at)
      if not hit then break end
      stops = stops + 1
      h.run()
      -- Stopped before the answer was kept, the write goes out again, as any message of the queue does.
      if h.queue.writes ~= 1 and not (pass == 2 and at <= 12) then twice = twice + 1 end
      if h.ui.saving then open = open + 1 end
      if reads == 0 then unread = unread + 1 end
      at = at + 1
    end
    local label = string.format("%s, %s answer stopped at %d points: ", family, name, stops)
    check(stops > 10, label .. "the answer was stopped")
    check(twice == 0, label .. twice .. " did not write exactly once")
    check(open == 0, label .. open .. " stay saving")
    -- OMP has no read behind its write.
    check(unread == 0 or spec.noReadBack, label .. unread .. " are not read back")
  end
end
end

if part == "opening" then
-- The opening, stopped once: in the passes where the ESC is let go, selected and read, over all their instructions. It ends with the ESC read, chosen before it was asked.
for _, spec in ipairs({ { "am32", "am32", { 0, 1, 2, 3, 25, 26, 27, 28, 76, 77, 78, 79, 80 } }, { "scorp", "scorpion", { 0, 1, 2, 3 } } }) do
  local family, apiName, passes = table.unpack(spec)
  local stops, stuck, wrong = 0, 0, 0
  for _, number in ipairs(passes) do
    local at = 1
    while true do
      local h = newPage(family, apiName, true)
      local order = {}
      local add = h.queue.add
      function h.queue:add(message)
        local answer = message.processReply
        message.processReply = function(...)
          if message.command == 244 then order[#order + 1] = message.payload[1] elseif message.command == h.api.command then order[#order + 1] = "read" end
          return answer(...)
        end
        return add(self, message)
      end
      for _ = 1, number do clock = clock + 10 h.page.wakeup(h.ctx) h.step() end
      clock = clock + 10
      if not stopAt(function() h.page.wakeup(h.ctx) end, at) then break end
      stops = stops + 1
      for _ = 1, 110 do clock = clock + 10 h.page.wakeup(h.ctx) h.step() end
      if not h.ui.parsedCache then stuck = stuck + 1 end
      local first
      for i, what in ipairs(order) do first = first or (what == "read" and i) end
      if family == "am32" and not (first and order[first - 1] == 0 and order[1] == 100) then wrong = wrong + 1 end
      at = at + (number == 0 and 1 or 3)
    end
  end
  local label = string.format("%s, opening stopped at %d places: ", family, stops)
  check(stops > 100, label .. "it was stopped")
  check(stuck == 0, label .. stuck .. " never show the ESC")
  check(wrong == 0, label .. wrong .. " read an ESC that was not chosen")
end
end
if part == "select" or part == "press" or part == "again" then
  -- What each ESC was asked, by the selection the flight controller has acknowledged.
  local function watch(h)
    local seen = { wrong = 0 }
    local add = h.queue.add
    function h.queue:add(message)
      local answer = message.processReply
      message.processReply = function(...)
        if message.command == 244 then seen.selected = message.payload[1]
        elseif message.command == h.api.command then seen.readOf = seen.selected
        elseif message.command == h.api.writeCommand and (seen.selected ~= seen.readOf or seen.selected ~= h.ui.escTarget) then seen.wrong = seen.wrong + 1 end
        return answer(...)
      end
      return add(self, message)
    end
    return seen
  end
  local function go(h, passes) for _ = 1, passes do clock = clock + 10 h.page.wakeup(h.ctx) h.step() end end

  if part == "select" then
  -- Every answer of the way to the first read, its handler stopped at each instruction and handed in again.
  local stops, stuck, wrong = 0, 0, 0
  for _, number in ipairs({ 0, 1, 26, 27, 78, 79, 80 }) do
    local at = 1
    while true do
      local h = newPage("am32", "am32", true)
      local seen = watch(h)
      go(h, number)
      clock = clock + 10
      h.page.wakeup(h.ctx)
      local _, hit = h.step(at)
      if not hit then break end
      stops = stops + 1
      local ok = pcall(go, h, 110)
      if not ok or not h.ui.parsedCache then stuck = stuck + 1 end
      if seen.readOf ~= 0 then wrong = wrong + 1 end
      at = at + 1
    end
  end
  check(stops > 60 and stuck == 0 and wrong == 0, string.format("am32, an answer of the selection stopped at %d places: %d never read, %d read without their ESC", stops, stuck, wrong))

  -- The other ESC is chosen and the pass stopped at each instruction, then a value changed and saved at once: a block goes to
  -- the ESC it was read from, and to the one the page names.
  local at, writes, mixed, lost = 1, 0, 0, 0
  _G.SMLSIZE = 0
  while true do
    local h = newPage("am32", "am32")
    h.ui.notice, h.ui.motorCount = nil, 2
    h.page.build({ children = {}, x = 0, y = 0, w = 480, h = 300, requestRebuild = function() end })
    local seen = watch(h)
    seen.selected, seen.readOf = 0, 0
    if not stopAt(function() h.state.chooseEsc(1) end, at) then break end
    h.ui.dirty = true
    h.page.onSave(h.ctx)
    go(h, 100)
    h.ui.dirty, h.ui.notice = true, nil
    h.page.onSave(h.ctx)
    go(h, 60)
    writes, mixed = writes + h.queue.writes, mixed + seen.wrong
    if not h.ui.parsedCache or h.ui.saving then lost = lost + 1 end
    at = at + 1
  end
  check(at > 60 and writes >= at - 1 and mixed == 0 and lost == 0, string.format(
    "am32, choosing the other ESC stopped at %d places: %d writes, %d to an ESC they were not read from, %d pages dead", at - 1, writes, mixed, lost))
  elseif part == "again" then
  -- A save that was stopped, as it was pressed or in its answer, and at once another value and another Save: only that one counts.
  for _, spec in ipairs({ { "omp", "omp", "gov_p" }, { "hw5", "hw5", "timing" } }) do
    -- Behind its write HW5 is read again first, and takes no Save until then.
    for _, where in ipairs(spec[1] == "omp" and { "press", "answer" } or { "press" }) do
      local at, tried, wrong = 1, 0, 0
      while true do
        local h = newPage(spec[1], spec[2])
        h.ui.dirty, h.ui.notice = true, nil
        local hit
        if where == "press" then hit = stopAt(function() h.page.onSave(h.ctx) end, at)
        else
          h.page.onSave(h.ctx)
          h.step()
          hit = select(2, h.step(at))
        end
        if not hit then break end
        local last
        local add = h.queue.add
        function h.queue:add(message)
          if message.command == h.api.writeCommand and message.isWrite then
            local answer = message.processReply
            message.processReply = function(...) last = message.payload return answer(...) end
          end
          return add(self, message)
        end
        clock = clock + 10
        h.page.wakeup(h.ctx)
        h.ui.notice = nil
        h.ui.config[spec[3]], h.ui.dirty = 3, true
        if h.page.onSave(h.ctx) == true then
          tried = tried + 1
          go(h, 40)
          if not last or h.api.parse(last)[spec[3]] ~= 3 or h.ui.saving or (h.ui.dirty and not h.ui.notice) then wrong = wrong + 1 end
        end
        at = at + 1
      end
      check(tried > 10 and wrong == 0, string.format("%s, a second Save behind one stopped in its %s: %d tried, %d not stored as pressed", spec[1], where, tried, wrong))
    end
  end

  else
  -- The press of Save, stopped at each instruction: it goes out once or is said to have not, and the next one goes.
  for _, spec in ipairs({ { "am32", "am32" }, { "hw5", "hw5" }, { "omp", "omp" } }) do
    local at, open, twice, silent, dead = 1, 0, 0, 0, 0
    while true do
      local h = newPage(spec[1], spec[2])
      h.ui.dirty, h.ui.notice = true, nil
      if not stopAt(function() h.page.onSave(h.ctx) end, at) then break end
      go(h, 60)
      if h.ui.saving then open = open + 1 end
      if h.queue.writes > 1 then twice = twice + 1 end
      -- A press that is stopped before it has begun is the host's to report.
      if h.queue.writes == 0 and h.ui.runtime.write and not h.ui.notice then silent = silent + 1 end
      h.ui.dirty, h.ui.notice, h.queue.writes = true, nil, 0
      h.page.onSave(h.ctx)
      go(h, 60)
      if h.queue.writes ~= 1 or h.ui.saving then dead = dead + 1 end
      at = at + 1
    end
    check(at > 100 and open == 0 and twice == 0 and silent == 0 and dead == 0, string.format(
      "%s, Save stopped at %d places: %d stay saving, %d write twice, %d say nothing, %d take no second Save", spec[1], at - 1, open, twice, silent, dead))
  end

  end
end
print(string.format("ESC save: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
