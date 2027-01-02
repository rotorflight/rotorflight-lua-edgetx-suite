-- Run from the repository root: lua5.3 bin/developer/verify_pages_clear_own_requests.lua
-- A developer page lets go of its own requests and of nobody else's. A save and a read of others that are still on
-- their way when one of these pages is used or left have to stay. The three real pages on the real queue and framing
-- (tasks/msp/queue.lua, tasks/msp/common.lua); only the radio's side of the link is a stand-in that never answers.
local SRC, CORE = "src/rfsuite/", "/SCRIPTS/RFSUITE/core"
local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end

bit32 = {
  band = function(a, b) return a & b end,
  bor = function(a, b) return a | b end,
  bxor = function(a, b) return a ~ b end,
  lshift = function(a, n) return (a << n) & 0xFFFFFFFF end,
  rshift = function(a, n) return (a & 0xFFFFFFFF) >> n end,
  btest = function(a, b) return (a & b) ~= 0 end,
}

local ticks = 1000
function getTime() return ticks end
function getRSSI() return 100 end
function getValue() return 0 end
system = { getVersion = function() return { simulation = false } end }
-- One API in the folder is enough for the API Tester to have a list to test from.
function dir()
  local names = { "name.lua" }
  return function() return table.remove(names) end
end

local quiet = function() end
local standIns = {
  ["lib/log.lua"] = { emit = quiet, emitf = quiet, wanted = function() return false end, tagged = function() return quiet end },
  ["lib/sensors.lua"] = { isSimulator = function() return false end, getValue = quiet },
  ["tasks/msp/transports/stub.lua"] = { maxTxBufferSize = 8, maxRxBufferSize = 58, mspSend = function() return true end, mspPoll = quiet },
}

-- A page on a queue of its own. `asked` lists every request the page itself puts there.
local function open(menuId, folder)
  local queue, asked = nil, {}
  local runtime = {
    getState = function() return { queue = queue, protocol = "crsf", lastConnected = true } end,
    attach = quiet,
    detach = function(client) queue:clear(client) end,
  }
  _G.rfsuite = { paths = { core = CORE }, preferences = { general = {} }, session = {}, diagnostics = {}, utils = {}, modules = {} }
  function loadScript(path, mode)
    local relative = string.sub(path, #CORE + 2)
    if relative == "tasks/msp/runtime.lua" then return function() return runtime end end
    if relative == "tasks/msp/protocols.lua" then return function() return function() return "stub" end end end
    if standIns[relative] then return function() return standIns[relative] end end
    return loadfile(SRC .. relative, mode)
  end
  _G.rfsuite.utils.loadScriptUncached = loadScript
  assert(loadfile(SRC .. "lib/require.lua"))()
  _G.rfsuite.palette = assert(loadfile(SRC .. "ui/palette.lua"))()
  local Common = assert(loadfile(SRC .. "tasks/msp/common.lua"))()
  local Queue = assert(loadfile(SRC .. "tasks/msp/queue.lua"))()
  queue = Queue.new(assert(Common.new("stub")), { isSimulator = false })
  queue.defaultClient = "page:" .. menuId -- as Runtime.setDefaultClient names the page that is up
  function queue:add(message, inFront)
    asked[#asked + 1] = message
    return Queue.add(self, message, inFront)
  end
  local page = assert(loadfile(SRC .. "app/pages/developer/" .. folder .. "/page.lua"))()
  -- What others have on their way, put there past the page: a save (tasks/msp/save_pipeline.lua names it so) and a read.
  local others = {
    { client = "save:setup_configuration", command = 250, isWrite = true },
    { client = "events", command = 101 },
  }
  local function plant() for i = 1, #others do Queue.add(queue, others[i]) end end
  return page, queue, asked, others, plant
end

-- Still in the queue, or on the link.
local function stands(queue, message)
  if queue.currentMessage == message then return true end
  for i = queue.queue.first, queue.queue.last do
    if queue.queue.data[i] == message then return true end
  end
  return false
end

local function othersStand(queue, others, label)
  check(stands(queue, others[1]), label .. ": the save of another page is still on its way")
  check(stands(queue, others[2]), label .. ": the read of somebody else is still on its way")
end

local function noneStands(queue, asked)
  for i = 1, #asked do if stands(queue, asked[i]) then return false end end
  return true
end

-- Presses everything the page draws that can be pressed.
local function pressAll(page)
  local presses, children = {}, {}
  page.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = _G.rfsuite.preferences, requestRebuild = quiet })
  local function collect(list)
    for _, child in ipairs(list) do
      if type(child.press) == "function" then presses[#presses + 1] = child.press end
      if type(child.children) == "table" then collect(child.children) end
    end
  end
  collect(children)
  for i = 1, #presses do presses[i]() end
  return #presses
end

local function wake(page, seconds)
  for _ = 1, 3 do
    ticks = ticks + math.floor(seconds * 100)
    page.wakeup()
  end
end

do
  local page, queue, asked, others, plant = open("developer_api_tester_page", "api_tester")
  page.getViewState(quiet, nil)
  wake(page, 0.1)
  wake(page, 0.1)
  plant()
  pressAll(page)
  check(#asked == 1 and stands(queue, asked[1]), "API Tester: control, Test has asked for something")
  othersStand(queue, others, "API Tester, Test pressed")
  page.onClose()
  othersStand(queue, others, "API Tester, left")
  check(noneStands(queue, asked), "API Tester, left: its own request is gone")
end

do
  local page, queue, asked, others, plant = open("developer_msp_speed_page", "msp_speed")
  check(pressAll(page) == 1, "MSP Speed: control, Start is all there is to press")
  wake(page, 0.5)
  check(#asked == 1 and queue.currentMessage == asked[1], "MSP Speed: control, a read of the test is on the link")
  plant()
  pressAll(page)
  check(noneStands(queue, asked), "MSP Speed, stopped: its own read is gone, from the link too")
  othersStand(queue, others, "MSP Speed, stopped")

  pressAll(page)
  othersStand(queue, others, "MSP Speed, started again")
  wake(page, 0.5)
  check(queue.currentMessage == others[1], "MSP Speed: control, the save is on the link while the test runs")
  page.onReload()
  othersStand(queue, others, "MSP Speed, reloaded")
  pressAll(page)
  wake(page, 0.5)
  page.onClose()
  othersStand(queue, others, "MSP Speed, left")
end

do
  local page, queue, asked, others, plant = open("developer_msp_speed_page", "msp_speed")
  pressAll(page)
  wake(page, 0.5)
  plant()
  page.onClose()
  check(#asked == 1 and noneStands(queue, asked), "MSP Speed, left during a test: its own read is gone")
  othersStand(queue, others, "MSP Speed, left during a test")
end

do
  local page, queue, asked, others, plant = open("developer_msp_experiments_page", "msp_experiments")
  for _ = 1, 3 do page.getViewState(quiet, nil) end
  check(#asked == 1 and stands(queue, asked[1]), "MSP Experiments: control, the page has asked for its bytes")
  plant()
  local actions = page.getHeaderActions()
  check(actions.save ~= true, "MSP Experiments: no Save, the page sends nothing")
  check(actions.reload == true, "MSP Experiments: Reload stays")
  page.onClose()
  othersStand(queue, others, "MSP Experiments, left")
  check(noneStands(queue, asked), "MSP Experiments, left: its own request is gone")
end

-- A read the page lets go of as a test ends is no failure of the link. One that is dropped while the test runs is.
do
  local page, queue, asked = open("developer_msp_speed_page", "msp_speed")
  -- The text behind a row's label: its value.
  local function shown(label)
    local children = {}
    page.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = _G.rfsuite.preferences, requestRebuild = quiet })
    local texts = {}
    local function collect(list)
      for _, child in ipairs(list) do
        if type(child.text) == "string" then texts[#texts + 1] = child.text end
        if type(child.children) == "table" then collect(child.children) end
      end
    end
    collect(children)
    for i = 1, #texts do if texts[i] == label then return texts[i + 1] end end
  end
  pressAll(page)
  wake(page, 0.5)
  check(#asked == 1 and shown("total_queries") == "0", "MSP Speed: control, a read is out and none is counted yet")
  pressAll(page)
  check(noneStands(queue, asked), "MSP Speed: control, Stop has dropped the read")
  check(shown("total_queries") == "0" and shown("last_error") == "-", "MSP Speed: the read dropped by Stop is not counted as a failure")
  pressAll(page)
  wake(page, 0.5)
  queue:clear()
  check(shown("total_queries") == "1" and shown("last_error") == "cleared", "MSP Speed: a read dropped during the test is counted")
  -- The queue tells a stopped handler again, and it reuses the three messages: neither counts twice.
  local handler = asked[#asked].errorHandler
  handler(asked[#asked], "cleared")
  check(shown("total_queries") == "1", "MSP Speed: told of one dropped read twice, it counts one")
  asked[#asked].__retryCount = 3
  for _ = 1, 3 do wake(page, 0.5) queue:clear() end
  check(shown("total_queries") == "4" and shown("retries") == "0", "MSP Speed: the retries of an earlier read are not counted again")
  -- The time is up, and the pass is stopped at the instruction limit as the test ends: the next one ends it.
  wake(page, 0.5)
  local clear = queue.clear
  queue.clear = function() error("CPU limit") end
  ticks = ticks + 12100
  check(not pcall(page.wakeup), "MSP Speed, time up: control, the pass was stopped")
  check(not noneStands(queue, asked), "MSP Speed, time up: control, its read is still out")
  queue.clear = clear
  page.wakeup()
  check(shown("status") == "Completed" and noneStands(queue, asked), "MSP Speed, time up: completed, and its read is gone")
  check(shown("total_queries") == "4", "MSP Speed, time up: the read dropped then is not counted")
  -- Stop itself is stopped there: the test has ended all the same, and the next pass lets go of its read.
  pressAll(page)
  wake(page, 0.5)
  queue.clear = function() error("CPU limit") end
  check(not pcall(pressAll, page), "MSP Speed, Stop: control, the press was stopped")
  queue.clear = clear
  page.wakeup()
  check(shown("status") == "Not running" and noneStands(queue, asked), "MSP Speed, Stop stopped: the test has ended, and its read is gone")
  check(shown("total_queries") == "0", "MSP Speed, Stop stopped: the read dropped then is not counted")
  -- An answer, which a drop behind it does not turn into a failure, and a read nobody answered.
  pressAll(page)
  wake(page, 0.5)
  local read = asked[#asked]
  read.processReply(read)
  read.errorHandler(read, "cleared")
  check(shown("total_queries") == "1" and shown("successful_queries") == "1" and shown("last_error") == "-", "MSP Speed: an answered read counts once, as answered")
  queue:clear()
  wake(page, 0.5)
  read = asked[#asked]
  read.errorHandler(read, "max_retries")
  check(shown("total_queries") == "2" and shown("timeouts") == "1" and shown("last_error") == "max_retries", "MSP Speed: a read without an answer is a timeout")
end

-- Leaving is stopped at the instruction limit, as it begins or right behind its clear, and the tool keeps the page's
-- module. The page opened next has a write of its own waiting as the tool lets go of all its pages: the second close
-- takes nothing.
for i = 1, 6 do
  local it = ({ { "API Tester", "developer_api_tester_page", "api_tester" },
    { "MSP Speed", "developer_msp_speed_page", "msp_speed" },
    { "MSP Experiments", "developer_msp_experiments_page", "msp_experiments" } })[(i + 1) // 2]
  local begins = i % 2 == 1
  local label, menuId = it[1] .. (begins and ", stopped as leaving begins" or ", stopped behind the clear"), it[2]
  local page, queue, asked = open(menuId, it[3])
  if page.getViewState then for _ = 1, 3 do page.getViewState(quiet, nil) end end
  wake(page, 0.5)
  pressAll(page)
  wake(page, 0.5)
  check(#asked > 0, label .. ": control, it has asked for something")
  local clear = queue.clear
  local cleared = false
  queue.clear = function(self, client)
    clear(self, client)
    cleared = true
    error("CPU limit")
  end
  check(not pcall(function()
    if begins then debug.sethook(function() debug.sethook() error("CPU limit") end, "", 8) end
    page.onClose()
  end) and cleared == not begins, label .. ": control, leaving was stopped there")
  queue.clear = clear
  queue.defaultClient = "page:setup_mixer_trims_page"
  local rollback = { client = "page:setup_mixer_trims_page", command = 43, isWrite = true }
  getmetatable(queue).__index.add(queue, rollback)
  page.onClose()
  check(stands(queue, rollback), label .. ", closed once more: the next page's write is still on its way")
  check(noneStands(queue, asked), label .. ", closed once more: its own request is gone")
end

print(string.format("Developer pages and the queue: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
