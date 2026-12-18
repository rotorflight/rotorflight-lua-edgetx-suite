-- Run from the repository root: lua5.3 bin/developer/verify_api_tester_list.lua [--self-test]
-- Exercise the real page, controls and API modules without a radio or flight controller.
local SRC = "src/rfsuite/"
local CORE = "/SCRIPTS/RFSUITE/core"
local API_DIR = "tasks/msp/api"
local PAGE = SRC .. "app/pages/developer/api_tester/page.lua"
local API_PREFIX = CORE .. "/" .. API_DIR .. "/"
local LIMIT, MAX_PASSES = 20000, 100

assert(#arg == 0 or (#arg == 1 and arg[1] == "--self-test"), "unknown option")

local pageFile = assert(io.open(PAGE, "rb"))
local pageSource = pageFile:read("a")
pageFile:close()

local files = {}
local command = string.sub(package.config, 1, 1) == "\\" and 'dir /b "' or 'ls -1 "'
local pipe = assert(io.popen(command .. SRC .. API_DIR .. '"'))
for name in pipe:lines() do files[#files + 1] = name end
assert(pipe:close())

local ticks = 0
function getTime() return ticks end

-- Keep the debug logger's work in the instruction budget while keeping its console traffic out of the report.
local loggerEnv = setmetatable({ print = function() end }, { __index = _G })
local function loadFromDisk(path, mode)
  assert(string.sub(path, 1, #CORE + 1) == CORE .. "/", "unexpected core path: " .. path)
  if path == CORE .. "/lib/log.lua" then return loadfile(SRC .. "lib/log.lua", mode, loggerEnv) end
  return loadfile(SRC .. string.sub(path, #CORE + 2), mode)
end

local function newWorld(interruptName, interruptCount)
  ticks = 0
  local cache = {}
  local stats = { uncachedLoads = 0, cache = cache, stops = 0 }
  local queue = {
    messages = {},
    clears = 0,
    defaultClient = "page:developer_api_tester",
    clearArgs = {},
    add = function(self, message) self.messages[#self.messages + 1] = message end,
    clear = function(self, clientId, opts)
      self.messages = {}
      self.clears = self.clears + 1
      self.clearArgs[self.clears] = { clientId = clientId, opts = opts }
    end,
  }
  stats.queue = queue
  _G.rfsuite = { paths = { core = CORE }, preferences = { general = { debug_level = "debug" } }, utils = {} }
  function loadScript(path, mode)
    if path == CORE .. "/tasks/msp/runtime.lua" then
      return function() return { getState = function() return { queue = queue } end } end
    end
    if path == stats.replyPath then return function() return stats.replyApi end end
    if cache[path] then return cache[path] end
    local chunk, err = loadFromDisk(path, _G.rfsuite.loadMode or mode)
    if chunk and not (string.find(path, "/app/pages/", 1, true) and string.sub(path, -9) == "/page.lua") then
      cache[path] = chunk
    end
    return chunk, err
  end
  _G.rfsuite.utils.loadScriptUncached = function(path, mode)
    if string.sub(path, 1, #API_PREFIX) == API_PREFIX then
      stats.uncachedLoads = stats.uncachedLoads + 1
      stats.lastUncached = path
      assert(mode == (_G.rfsuite.loadMode or "bt"), "wrong discovery load mode")
      if interruptName and stats.stops < (interruptCount or 1) and path == API_PREFIX .. interruptName .. ".lua" then
        stats.stops = stats.stops + 1
        -- Exhaust this call's budget inside the load so the discovery pcall catches the stop.
        while true do end
      end
    end
    return loadFromDisk(path, mode)
  end
  _G.rfsuite.palette = assert(loadfile(SRC .. "ui/palette.lua"))()
  return stats
end

-- Compute the oracle directly from disk, independent of the page's directory iterator and loader.
newWorld()
local expected = {}
local excludedEsc, excludedNoParse, moduleCount = 0, 0, 0
for _, file in ipairs(files) do
  if string.sub(file, -4) == ".lua" and file ~= "api_template.lua" then
    moduleCount = moduleCount + 1
    local api = assert(loadfile(SRC .. API_DIR .. "/" .. file))()
    if type(api) == "table" and api.command ~= nil then
      local name = string.sub(file, 1, -5)
      if type(api.parse) ~= "function" then
        excludedNoParse = excludedNoParse + 1
      elseif api.command == 217 or string.match(name, "^esc_parameters_") then
        excludedEsc = excludedEsc + 1
      else
        expected[#expected + 1] = name
      end
    end
  end
end
assert(excludedEsc > 0, "no readable ESC APIs to exclude")
assert(excludedNoParse > 0, "no command modules without parse to exclude")
table.sort(expected)
assert(#expected > 50, "too few readable API modules: " .. #expected)
print(string.format("Oracle: %d module files, %d readable APIs, %d readable ESC APIs and %d command modules without parse excluded",
  moduleCount, #expected, excludedEsc, excludedNoParse))

-- Raise once, then leave the rest of the call unmetered so a caught stop can unwind normally.
local function underLimit(limit, fn, stop, ...)
  local used, hit, injected = 0, false, false
  local function hook(event, line)
    if event == "count" then
      used = used + 1
    elseif stop and line == stop.line and debug.getinfo(2, "S").source == "@" .. PAGE and
        (not stop.when or stop.when()) then
      injected = true
    end
    if used >= limit or injected then
      hit = true
      debug.sethook()
      error("CPU limit", 0)
    end
  end
  local thread = coroutine.create(fn)
  debug.sethook(thread, hook, stop and "l" or "", 1)
  local ok, err = coroutine.resume(thread, ...)
  debug.sethook(thread)
  return used, hit, ok, err, injected
end

local function sourceLine(source, pattern)
  local matches = string.gmatch(source, pattern)
  local pos = assert(matches(), "could not locate the stop line")
  assert(not matches(), "stop line is ambiguous")
  local _, lines = string.gsub(string.sub(source, 1, pos - 1), "\n", "")
  return lines + 1
end

local function choiceOf(children)
  for _, child in ipairs(children) do
    if child.type == "choice" then return child end
  end
  error("build did not draw the API choice")
end

local function testButtonOf(children)
  for _, child in ipairs(children) do
    if child.type == "button" then return child end
  end
  error("build did not draw the Test button")
end

local function heapKb()
  collectgarbage("collect")
  return collectgarbage("count")
end

local function verifyRows(children, parsed)
  local keys, remaining, priority = {}, {}, {}
  for _, key in ipairs({ "status", "info", "error", "value" }) do
    priority[key] = true
    if parsed[key] ~= nil then keys[#keys + 1] = key end
  end
  for key in pairs(parsed) do
    if key ~= "buffer" and not priority[key] then remaining[#remaining + 1] = key end
  end
  table.sort(remaining)
  for _, key in ipairs(remaining) do keys[#keys + 1] = key end

  local rows, status, inResult = {}, nil, false
  for i, child in ipairs(children) do
    if child.type == "label" and child.text == "Read Result" then
      inResult = true
    end
    local value = children[i + 1]
    if child.type == "label" and value and value.type == "label" and child.y == value.y and child.x < value.x then
      if inResult then
        rows[#rows + 1] = { label = child.text, value = value.text }
      elseif child.text == "Status" then
        status = value.text
      end
    end
  end
  if not inResult then return "missing Read Result section" end
  if #rows ~= #keys then return string.format("shown %d rows, expected %d", #rows, #keys) end
  for i, key in ipairs(keys) do
    local row = rows[i]
    if row.label ~= key then return string.format("row %d is %s, expected %s", i, row.label, key) end
    local value = type(parsed[key]) == "table" and "<table>" or tostring(parsed[key])
    if row.value ~= value then return string.format("row %s value is %s, expected %s", key, row.value, value) end
  end
  local expectedStatus = string.format("OK: %d fields", #rows)
  if status ~= expectedStatus then return "status is " .. tostring(status) .. ", expected " .. expectedStatus end
end

local function run(label, twins, source, wakeLimit, interruptName, interruptCount, stopAt)
  interruptCount = interruptCount or (interruptName and 1 or 0)
  local stats = newWorld(interruptName, interruptCount)
  local entries = {}
  -- The card's directory order need not be sorted.
  for i = #files, 1, -1 do
    local file = files[i]
    entries[#entries + 1] = file
    if twins and string.sub(file, -4) == ".lua" then entries[#entries + 1] = file .. "c" end
  end
  function dir(path)
    assert(path == CORE .. "/" .. API_DIR, "unexpected directory: " .. path)
    local i = 0
    return function()
      i = i + 1
      return entries[i]
    end
  end

  local page
  local rebuilds, worst, worstWake, passes = 0, 0, 0, 0
  local reportedStops = 0
  local discoveryStop, replyStop, lineStopInjected
  if stopAt == "discovery" then
    discoveryStop = {
      line = sourceLine(source or pageSource, "()discovery%.cursor = i %+ 1%s+discovery%.retrying = nil"),
      when = function() return stats.lastUncached == API_PREFIX .. expected[1] .. ".lua" end,
    }
  elseif stopAt == "reply" then
    replyStop = {
      line = sourceLine(source or pageSource, "%-%- Last: a stopped handler[^\r\n]+%s+()"),
    }
  end
  local ctx = {
    x = 0, y = 40, w = 480, h = 240,
    requestRebuild = function() rebuilds = rebuilds + 1 end,
  }
  local function call(name, fn, limit)
    local stop = name == "wakeup" and not lineStopInjected and discoveryStop or nil
    local used, hit, ok, err, injected = underLimit(limit or LIMIT, fn, stop, ctx)
    worst = math.max(worst, used)
    if name == "wakeup" then worstWake = math.max(worstWake, used) end
    if hit then
      if interruptName and stats.stops > reportedStops and name == "wakeup" and ok then
        reportedStops = stats.stops
        print(string.format("%s: instruction limit during %s load (%d)", label, interruptName, used))
        return nil, used
      elseif injected and stop and not ok and err == "CPU limit" then
        lineStopInjected = true
        print(string.format("%s: instruction stop after appending %s (line %d)", label, expected[1], stop.line))
        return nil, used
      else
        return string.format("%s hit instruction limit (%d)", name, used)
      end
    end
    assert(ok, name .. " failed: " .. tostring(err))
    return nil, used
  end
  local function build()
    ctx.children = {}
    return call("build", page.build)
  end

  local before
  local function visit(revisit)
    rebuilds, passes = 0, 0
    local loadsBefore = stats.uncachedLoads
    local reason = build()
    if reason then return reason end
    local initialLabels = {}
    for _, child in ipairs(ctx.children) do
      if child.type == "label" then initialLabels[#initialLabels + 1] = child.text end
    end
    if revisit then
      local button = testButtonOf(ctx.children)
      reason = call("pending Test press", button.press)
      if reason then return reason end
      if rebuilds ~= 0 then return "pending Test press requested a rebuild" end
    end
    while rebuilds == 0 and passes < MAX_PASSES do
      passes = passes + 1
      ticks = ticks + 10
      reason = call("wakeup", page.wakeup, wakeLimit)
      if reason then return reason end
    end
    if rebuilds > 0 then
      local queue = stats.queue
      local clears, messages, requested = queue.clears, #queue.messages, rebuilds
      reason = call("undrawn Test press", testButtonOf(ctx.children).press)
      if reason then return reason end
      if queue.clears ~= clears or #queue.messages ~= messages or rebuilds ~= requested then
        return "undrawn Test press changed the request state" .. (revisit and " on revisit" or "")
      end
    end
    -- Render the choice as the host does after the requested rebuild.
    reason = build()
    if reason then return reason end
    local choice = choiceOf(ctx.children)
    local actual = choice.values
    local count = (#actual == 1 and actual[1] == "") and 0 or #actual
    local cachedApis = 0
    for path in pairs(stats.cache) do
      if string.sub(path, 1, #API_PREFIX) == API_PREFIX then cachedApis = cachedApis + 1 end
    end
    if not revisit and count > 0 then
      local after = heapKb()
      print(string.format("%s: desktop Lua heap KiB before %.2f, after %.2f, retained %.2f; cached API chunks %d, uncached API loads %d",
        label, before, after, after - before, cachedApis, stats.uncachedLoads - loadsBefore))
    end
    local selected = {}
    for _, name in ipairs(actual) do
      if selected[name] then return name .. " listed twice" end
      selected[name] = true
    end
    local forbidden = {}
    for _, name in ipairs({ "reboot", "eeprom_write", "set_pid_profile" }) do
      if selected[name] then forbidden[#forbidden + 1] = name end
    end
    if #forbidden > 0 then return "choice contains write-only APIs: " .. table.concat(forbidden, ", ") end
    local wanted = expected
    if interruptCount == 2 then
      wanted = {}
      for _, name in ipairs(expected) do
        if name ~= interruptName then wanted[#wanted + 1] = name end
      end
    end
    if count ~= #wanted then
      return string.format("choice has %d of %d APIs", count, #wanted)
    end
    for _, name in ipairs(actual) do
      if string.match(name, "^esc_parameters_") then return "choice contains ESC API " .. name end
    end
    for i, name in ipairs(wanted) do
      if actual[i] ~= name then
        return string.format("choice %d is %s, expected %s", i, tostring(actual[i]), name)
      end
    end
    if rebuilds ~= 1 then return "expected one rebuild, got " .. rebuilds end
    if cachedApis ~= 0 then return "discovery retained " .. cachedApis .. " cached API chunks" end
    local wantedLoads = moduleCount + ((interruptName or discoveryStop) and 1 or 0)
    if stats.uncachedLoads - loadsBefore ~= wantedLoads then
      return string.format("discovery loaded %d of %d modules uncached", stats.uncachedLoads - loadsBefore, wantedLoads)
    end
    if rebuilds > 0 then
      local idle, prompt = false, false
      local labels = {}
      for _, child in ipairs(ctx.children) do
        if child.type == "label" then labels[#labels + 1] = child.text end
        if child.text == "Idle" then idle = true end
        if child.text == "Choose an API and press Test" then prompt = true end
        if child.text == "No API selected" then return "pending Test press left an error row" end
      end
      if not idle or not prompt then return "pending Test press changed the initial result" end
      if table.concat(labels, "\0") ~= table.concat(initialLabels, "\0") then
        return "undrawn Test press changed the rows"
      end
    end
    if interruptName then
      print(label .. ": dropped " .. (selected[interruptName] and "none" or interruptName))
    end
    if choice.get() ~= 1 then return "initial selection is not 1" end
    choice.set(#wanted)
    if choice.get() ~= #wanted then return "last API cannot be selected" end
    local steady
    reason, steady = call("wakeup", page.wakeup)
    if reason then return reason end
    if steady >= 1000 then return "steady wakeup costs " .. steady end
    if rebuilds ~= 1 then return "steady wakeup requested another rebuild" end
    print(string.format("%s: %d APIs, %d wakeups, worst call %d, worst wakeup %d, steady wakeup %d",
      label .. (revisit and " (revisit, pending Test press)" or ""), count, passes, worst, worstWake, steady))
  end

  local function verifyReplies()
    local names = choiceOf(ctx.children).values
    local queue = stats.queue
    local skipped = 0
    local handlerMax, buildMax, totalMax = 0, 0, 0
    local handlerApi, buildApi, totalApi
    local ledChecked, priorityChecked = false, false
    local function verifyReply(i, name, api)
      local choice = choiceOf(ctx.children)
      choice.set(i)
      assert(choice.get() == i, name .. ": could not select API")
      local clears = queue.clears
      local reason = call(name .. " Test press", testButtonOf(ctx.children).press)
      if reason then return reason end
      assert(queue.clears == clears + 1 and #queue.messages == 1, name .. ": expected one queued read")
      local clear = queue.clearArgs[queue.clears]
      if clear.clientId ~= queue.defaultClient or type(clear.opts) ~= "table" or clear.opts.keepWrites ~= true then
        return name .. ": expected a client-scoped read clear"
      end
      local message = queue.messages[1]
      assert(message.command == api.command, name .. ": wrong queued command")
      assert(message.payload == nil or (type(message.payload) == "table" and next(message.payload) == nil),
        name .. ": read has a payload")
      assert(not message.isWrite, name .. ": read marked as write")
      assert(message.write ~= true, name .. ": read marked with write flag")
      local fixture = api.simulatorResponse
      if (message.simulatorResponse ~= nil) ~= (fixture ~= nil) then
        return name .. ": wrong simulator fixture presence"
      end
      if fixture ~= nil then
        if type(message.simulatorResponse) ~= "table" or #message.simulatorResponse ~= #fixture then
          return name .. ": simulator fixture differs"
        end
        for j = 1, #fixture do
          if message.simulatorResponse[j] ~= fixture[j] then return name .. ": simulator fixture differs" end
        end
      end
      if not api.simulatorResponse then
        skipped = skipped + 1
        -- Release the pending request as the simulator does when a read has no fixture.
        message.errorHandler(message, "no_simulator_response")
      else
        if name == "acc_trim" and not replyStop then
          local beforeTimeout = rebuilds
          ticks = ticks + 810
          reason = call("wakeup", page.wakeup)
          if reason then return reason end
          if rebuilds ~= beforeTimeout + 1 then return "loading timeout did not request a rebuild" end
          reason = call("wakeup", page.wakeup)
          if reason then return reason end
          if rebuilds ~= beforeTimeout + 1 then return "loading timeout did not end the wait" end
          reason = build()
          if reason then return reason end
          local notice = false
          for _, child in ipairs(ctx.children) do
            if child.text == "Loading failed: Timeout" then notice = true end
          end
          if not notice then return "loading timeout notice was not drawn" end
        elseif name == "adjustment_ranges" then
          reason = build()
          if reason then return reason end
          local overlay = false
          for _, child in ipairs(ctx.children) do
            if child.text == "Reading live data 0/1" then overlay = true end
          end
          assert(overlay, "loading overlay was not drawn before timeout")
          ticks = ticks + 810
          reason = build()
          if reason then return reason end
          local notice = false
          for _, child in ipairs(ctx.children) do
            if child.text == "Loading failed: Timeout" then notice = true end
            if child.text == "Loading" or string.match(child.text or "", "^Reading live data") then
              return "expired build drew a loading overlay"
            end
          end
          if not notice then return "expired build did not draw the timeout notice" end
        end
        if name == "acc_trim" and replyStop then
          local used, hit, ok, err, injected = underLimit(LIMIT, message.processReply, replyStop, message, message.simulatorResponse)
          worst = math.max(worst, used)
          if not injected or not hit or ok or err ~= "CPU limit" then return "reply stop was not injected" end
          lineStopInjected = true
          print(string.format("%s: instruction stop in reply handler (line %d)", label, replyStop.line))
        end
        local beforeReply = rebuilds
        local handlerCost, hit, ok, err = underLimit(LIMIT, message.processReply, nil, message, message.simulatorResponse)
        worst = math.max(worst, handlerCost)
        if hit then return string.format("%s reply handler hit instruction limit (%d)", name, handlerCost) end
        assert(ok, name .. " reply handler failed: " .. tostring(err))
        if name == "acc_trim" and replyStop and rebuilds ~= beforeReply + 1 then
          return "replayed reply did not request a rebuild"
        end
        assert(rebuilds == beforeReply + 1, name .. ": reply did not request a rebuild")
        ctx.children = {}
        local buildCost
        reason, buildCost = call(name .. " reply build", page.build)
        if reason then return reason end
        if name == "acc_trim" then
          for _, child in ipairs(ctx.children) do
            if child.text == "Loading failed" or child.text == "Loading failed: Timeout" then
              return "late reply left the timeout notice"
            end
          end
        end
        local parsed = api.parse(api.simulatorResponse)
        local hasPriority = type(parsed) == "table" and
          (parsed.status ~= nil or parsed.info ~= nil or parsed.error ~= nil or parsed.value ~= nil)
        if name == "acc_trim" or name == "led_strip_modecolor" or hasPriority then
          assert(type(parsed) == "table", name .. ": missing parsed result")
          reason = verifyRows(ctx.children, parsed)
          if reason then return name .. ": " .. reason end
          if name == "acc_trim" and replyStop then
            local requested = rebuilds
            local _, duplicateHit, duplicateOk, duplicateErr = underLimit(LIMIT, message.processReply, nil, message, message.simulatorResponse)
            assert(not duplicateHit and duplicateOk, tostring(duplicateErr))
            if rebuilds ~= requested then return "replayed reply did not release the request" end
          end
          local count = 0
          for key in pairs(parsed) do if key ~= "buffer" then count = count + 1 end end
          if name == "led_strip_modecolor" then
            assert(count > 10, name .. ": expected more than 10 parsed fields")
            ledChecked = true
          end
          if hasPriority then priorityChecked = true end
          print(string.format("%s: %s content, order and field count checked (%d rows)", label, name, count))
        end
        if handlerCost > handlerMax then handlerMax, handlerApi = handlerCost, name end
        if buildCost > buildMax then buildMax, buildApi = buildCost, name end
        if handlerCost + buildCost > totalMax then
          totalMax, totalApi = handlerCost + buildCost, name
        end
      end
    end
    for i, name in ipairs(names) do
      local api = assert(loadfile(SRC .. API_DIR .. "/" .. name .. ".lua"))()
      local reason = verifyReply(i, name, api)
      if reason then return reason end
    end
    assert(ledChecked, "led_strip_modecolor rows were not checked")
    print(string.format("%s: %d replies checked, %d skipped (no simulatorResponse); worst handler %s %d, worst build %s %d, worst combined %s %d",
      label, #names - skipped, skipped, handlerApi, handlerMax, buildApi, buildMax, totalApi, totalMax))
    if not priorityChecked then
      -- Exercise all priority keys and value types when the real fixtures contain none.
      stats.replyPath = API_PREFIX .. names[1] .. ".lua"
      stats.replyApi = {
        command = 1,
        simulatorResponse = {},
        parse = function()
          return { value = 1, zeta = 2, alpha = true, status = "s", buffer = {}, info = {}, error = "e", beta = false }
        end,
      }
      local reason = verifyReply(1, "priority fixture", stats.replyApi)
      if reason then return reason end
    end
    assert(priorityChecked, "priority rows were not checked")
  end

  before = heapKb()
  page = (source and assert(load(source, "@" .. PAGE)) or assert(loadfile(PAGE)))()
  local reason = visit()
  if not reason and interruptName == nil and not stopAt then
    reason = call("close", page.onClose) or visit(true)
  end
  if not reason and stats.stops ~= interruptCount then reason = "instruction stop was not injected" end
  if not reason then reason = verifyReplies() end
  if not reason and stopAt and not lineStopInjected then reason = "source line stop was not injected" end
  if reason then print(string.format("FAIL %s: %s (%d wakeups, worst call %d)", label, reason, passes, worst)) end
  return reason, worstWake
end

local plain, worstWake = run(".lua only", false)
local twins = run(".lua + .luac", true)
if plain or twins then os.exit(1) end
local interrupted = run("interrupted discovery", false, nil, nil, expected[1])
local twiceInterrupted = run("twice interrupted discovery", false, nil, nil, expected[1], 2)
if interrupted or twiceInterrupted then os.exit(1) end
local appendInterrupted = run("interrupted append", false, nil, nil, nil, nil, "discovery")
local replyInterrupted = run("interrupted reply", false, nil, nil, nil, nil, "reply")
if appendInterrupted or replyInterrupted then os.exit(1) end

if arg[1] == "--self-test" then
  local source = pageSource
  local shadowed, changed = string.gsub(source, "return M%s*$", [[
function M.wakeup()
  local now = nowSeconds()
  if ui.loading and AsyncLoadUi and type(AsyncLoadUi.isTimedOut) == "function" and AsyncLoadUi.isTimedOut(ui, now) then
    requestRebuild()
    abortLoading(ui.i18n, tr("loading_timeout", "Timeout"))
  end
end

return M
]])
  assert(changed == 1, "could not restore the shadowing wakeup")
  local reason = run("shadowed wakeup control", false, shadowed)
  assert(reason == string.format("choice has 0 of %d APIs", #expected), "shadowing control did not fail as expected")
  reason = run("lower instruction limit control", false, nil, worstWake - 1)
  assert(reason and string.find(reason, "wakeup hit instruction limit", 1, true), "limit control did not fail as expected")
  local unfiltered, removed = string.gsub(source, " and not isEscApi%(apiName, api%.command%)", "")
  assert(removed == 1, "could not remove the ESC filter")
  reason = run("ESC filter removed control", false, unfiltered)
  assert(reason == string.format("choice has %d of %d APIs", #expected + excludedEsc, #expected),
    "ESC filter control did not fail as expected")
  local writeOnly, removedParse = string.gsub(source, ' and type%(api%.parse%) == "function"', "")
  assert(removedParse == 1, "could not remove the parse filter")
  reason = run("parse filter removed control", false, writeOnly)
  assert(reason == "choice contains write-only APIs: reboot, eeprom_write, set_pid_profile",
    "parse filter control did not fail as expected")
  local cached, removedUncached = string.gsub(source, "local loader = utils and utils%.loadScriptUncached", "local loader = loadScript")
  assert(removedUncached == 1, "could not restore the caching loader")
  reason = run("caching loader control", false, cached)
  assert(reason == "discovery retained " .. moduleCount .. " cached API chunks",
    "caching loader control did not fail as expected")
  local oldSort, restoredKeys = string.gsub(source, "local ROW_ORDER_RANK = [^\r\n]+",
    'local ROW_ORDER_KEYS = { "status", "info", "error", "value" }')
  local restoredComparator
  oldSort, restoredComparator = string.gsub(oldSort, "table%.sort%(keys%)%s+local priority, count = {}, 0.-return ordered", [[table.sort(keys, function(a, b)
    local rankA = #ROW_ORDER_KEYS + 1
    local rankB = #ROW_ORDER_KEYS + 1
    for i = 1, #ROW_ORDER_KEYS do
      if ROW_ORDER_KEYS[i] == a then rankA = i end
      if ROW_ORDER_KEYS[i] == b then rankB = i end
    end
    if rankA ~= rankB then return rankA < rankB end
    return a < b
  end)
  return keys]])
  assert(restoredKeys == 1 and restoredComparator == 1, "could not restore the old comparator")
  reason = run("old comparator control", false, oldSort)
  assert(reason == "led_strip_modecolor reply handler hit instruction limit (" .. LIMIT .. ")",
    "old comparator control did not fail as expected")
  local alphabetic, removedPriority = string.gsub(source, "table%.sort%(keys%)%s+local priority, count = {}, 0.-return ordered",
    "table.sort(keys)\n  return keys")
  assert(removedPriority == 1, "could not remove priority ordering")
  reason = run("priority ordering removed control", false, alphabetic)
  assert(reason and string.find(reason, "row 1 is ", 1, true) and string.find(reason, ", expected ", 1, true),
    "priority ordering control did not fail as expected")
  local unscoped, restoredClear = string.gsub(source, "queue:clear%(queue%.defaultClient, { keepWrites = true }%)", "queue:clear()")
  assert(restoredClear == 1, "could not restore the unscoped clear")
  reason = run("unscoped clear control", false, unscoped)
  assert(reason == expected[1] .. ": expected a client-scoped read clear", "unscoped clear control did not fail as expected")
  local missingFixture, removedFixture = string.gsub(source, "simulatorResponse = api%.simulatorResponse,", "simulatorResponse = nil,")
  assert(removedFixture == 1, "could not remove the simulator fixture")
  reason = run("missing fixture control", false, missingFixture)
  assert(reason == expected[1] .. ": wrong simulator fixture presence", "missing fixture control did not fail as expected")
  local differentFixture, replacedFixture = string.gsub(source, "simulatorResponse = api%.simulatorResponse,", "simulatorResponse = {1, 0, 0, 0},")
  assert(replacedFixture == 1, "could not replace the simulator fixture")
  reason = run("different fixture control", false, differentFixture)
  assert(reason == expected[1] .. ": simulator fixture differs", "different fixture control did not fail as expected")
  local noRetry, removedRetry = string.gsub(source, "if discovery%.retrying == i then.-discovery%.retrying = i%s+end", "discovery.cursor = i + 1")
  assert(removedRetry == 1, "could not remove the discovery retry")
  reason = run("discovery retry removed control", false, noRetry, nil, expected[1])
  assert(reason == string.format("choice has %d of %d APIs", #expected - 1, #expected), "retry control did not fail as expected")
  local unlimitedRetry, removedBound = string.gsub(source, "if discovery%.retrying == i then.-discovery%.retrying = i%s+end", "discovery.retrying = i")
  assert(removedBound == 1, "could not remove the discovery retry bound")
  reason = run("discovery retry bound removed control", false, unlimitedRetry, nil, expected[1], 2)
  assert(reason == string.format("choice has %d of %d APIs", #expected, #expected - 1), "retry bound control did not fail as expected")
  local noStopReturn, removedReturn = string.gsub(source,
    '(if not ok and type%(api%) == "string" and string%.find%(api, "CPU limit", 1, true%) then%s+if discovery%.cursor > i then discovery%.retrying = nil end)%s+return',
    "%1")
  assert(removedReturn == 1, "could not remove the discovery stop return")
  reason = run("discovery stop return removed control", false, noStopReturn, nil, expected[1])
  assert(reason == string.format("choice has %d of %d APIs", #expected - 1, #expected), "stop return control did not fail as expected")
  local noDuplicateGuard, removedDuplicateGuard = string.gsub(source,
    "if discovery%.filtered%[#discovery%.filtered%] ~= apiName then%s+(discovery%.filtered%[#discovery%.filtered %+ 1%] = apiName)%s+end", "%1")
  assert(removedDuplicateGuard == 1, "could not remove the duplicate append guard")
  reason = run("duplicate append control", false, noDuplicateGuard, nil, nil, nil, "discovery")
  assert(reason == expected[1] .. " listed twice", "duplicate append control did not fail as expected")
  local oldReplyOrder, restoredReplyOrder = string.gsub(source,
    "requestRebuild%(%)%s+(%-%- Last: a stopped handler[^\r\n]+)%s+ui%.activeRequest = nil",
    "ui.activeRequest = nil\n    %1\n    requestRebuild()")
  assert(restoredReplyOrder == 1, "could not restore the old reply order")
  reason = run("reply release order control", false, oldReplyOrder, nil, nil, nil, "reply")
  assert(reason == "replayed reply did not request a rebuild", "reply release order control did not fail as expected")
  local binding = "press = ui%.pendingDiscover and ignoreTestPress or ui%.handlers%.test"
  local undrawn, removedGuard = string.gsub(source, binding, "press = ui.handlers.test")
  assert(removedGuard == 1, "could not remove the discovery press binding")
  reason = run("undrawn choice control", false, undrawn)
  assert(reason == "undrawn Test press changed the request state", "undrawn choice control did not fail as expected")
  local revisitUndrawn, changedGuard = string.gsub(source, binding,
    "press = ui.pendingDiscover and ui.requestSeq == 0 and ignoreTestPress or ui.handlers.test")
  assert(changedGuard == 1, "could not remove the discovery press binding on revisit")
  reason = run("undrawn choice revisit control", false, revisitUndrawn)
  assert(reason == "undrawn Test press changed the request state on revisit", "undrawn revisit control did not fail as expected")
  local changedRows, addedRows = string.gsub(source, binding, [[press = ui.pendingDiscover and function()
      if not ui.pendingDiscover then
        ui.rows[#ui.rows + 1] = { label = "Extra", value = "Row" }
      end
    end or ui.handlers.test]])
  assert(addedRows == 1, "could not change undrawn result rows")
  reason = run("undrawn rows control", false, changedRows)
  assert(reason == "undrawn Test press changed the rows", "undrawn rows control did not fail as expected")
  local staleNotice, removedNoticeClear = string.gsub(source, "    ui%.errorMessage = nil%s+ui%.errorDialogShown = nil", "")
  assert(removedNoticeClear == 1, "could not remove the reply notice clear")
  reason = run("late reply notice control", false, staleNotice)
  assert(reason == "late reply left the timeout notice", "late reply notice control did not fail as expected")
  local noTimeoutRebuild, removedRebuild = string.gsub(source, 'requestRebuild%(%)%s+abortLoading%(ui%.i18n, tr%("loading_timeout", "Timeout"%)%)',
    'abortLoading(ui.i18n, tr("loading_timeout", "Timeout"))')
  assert(removedRebuild == 1, "could not remove the timeout rebuild")
  reason = run("timeout rebuild control", false, noTimeoutRebuild)
  assert(reason == "loading timeout did not request a rebuild", "timeout rebuild control did not fail as expected")
  local noTimeoutNotice, removedAbort = string.gsub(source, 'requestRebuild%(%)%s+abortLoading%(ui%.i18n, tr%("loading_timeout", "Timeout"%)%)', "requestRebuild()")
  assert(removedAbort == 1, "could not remove the timeout notice")
  reason = run("timeout notice control", false, noTimeoutNotice)
  assert(reason == "loading timeout did not end the wait", "timeout notice control did not fail as expected")
  local lateBuildTimeout, movedTimeout = string.gsub(source,
    'if ui%.loading and (AsyncLoadUi and type%(AsyncLoadUi%.isTimedOut%) == "function" and AsyncLoadUi%.isTimedOut%(ui, nowSeconds%(%)%) then%s+abortLoading%(i18n, tr%("loading_timeout", "Timeout"%)%)%s+end)%s+if ui%.loading and ui%.showLoadingOverlay and LoadingOverlay then',
    "if ui.loading and ui.showLoadingOverlay and LoadingOverlay then\n    if %1")
  assert(movedTimeout == 1, "could not restore the timeout check inside the overlay branch")
  reason = run("build timeout control", false, lateBuildTimeout)
  assert(reason == "expired build drew a loading overlay", "build timeout control did not fail as expected")
  local noLateRows, removedRows = string.gsub(source, "\n    setInfoRows%(rows, fieldCount%)", "\n    setInfoRows({}, fieldCount)")
  assert(removedRows == 1, "could not remove the parsed rows")
  reason = run("late reply rows control", false, noLateRows)
  assert(reason == "acc_trim: shown 0 rows, expected 2", "late reply rows control did not fail as expected")
  print("Self-test passed: all twenty-three controls detected")
end

print("API tester list checks passed")
