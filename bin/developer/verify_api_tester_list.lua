-- Run from the repository root: lua5.3 bin/developer/verify_api_tester_list.lua [--self-test]
-- Exercise the real page, controls and API modules without a radio or flight controller.
local SRC = "src/rfsuite/"
local CORE = "/SCRIPTS/RFSUITE/core"
local API_DIR = "tasks/msp/api"
local PAGE = SRC .. "app/pages/developer/api_tester/page.lua"
local API_PREFIX = CORE .. "/" .. API_DIR .. "/"
local LIMIT, MAX_PASSES = 20000, 100

assert(#arg == 0 or (#arg == 1 and arg[1] == "--self-test"), "unknown option")

local files = {}
local command = package.config:sub(1, 1) == "\\" and 'dir /b "' or 'ls -1 "'
local pipe = assert(io.popen(command .. SRC .. API_DIR .. '"'))
for name in pipe:lines() do files[#files + 1] = name end
assert(pipe:close())

local ticks = 0
function getTime() return ticks end
local function loadFromDisk(path, mode)
  assert(path:sub(1, #CORE + 1) == CORE .. "/", "unexpected core path: " .. path)
  return loadfile(SRC .. path:sub(#CORE + 2), mode)
end

local function newWorld(interruptName)
  ticks = 0
  local cache = {}
  local stats = { uncachedLoads = 0, cache = cache, stopped = nil }
  _G.rfsuite = { paths = { core = CORE }, preferences = { general = { debug_level = "debug" } }, utils = {} }
  function loadScript(path, mode)
    if cache[path] then return cache[path] end
    local chunk, err = loadFromDisk(path, _G.rfsuite.loadMode or mode)
    if chunk and not (path:find("/app/pages/", 1, true) and path:sub(-9) == "/page.lua") then
      cache[path] = chunk
    end
    return chunk, err
  end
  _G.rfsuite.utils.loadScriptUncached = function(path, mode)
    if path:sub(1, #API_PREFIX) == API_PREFIX then
      stats.uncachedLoads = stats.uncachedLoads + 1
      assert(mode == (_G.rfsuite.loadMode or "bt"), "wrong discovery load mode")
      if interruptName and not stats.stopped and path == API_PREFIX .. interruptName .. ".lua" then
        stats.stopped = interruptName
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
  if file:sub(-4) == ".lua" and file ~= "api_template.lua" then
    moduleCount = moduleCount + 1
    local api = assert(loadfile(SRC .. API_DIR .. "/" .. file))()
    if type(api) == "table" and api.command ~= nil then
      local name = file:sub(1, -5)
      if type(api.parse) ~= "function" then
        excludedNoParse = excludedNoParse + 1
      elseif api.command == 217 or name:match("^esc_parameters_") then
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

-- EdgeTX raises once per widget call. Keep the hit recorded even if a nested pcall catches
-- the error and the remainder of the call succeeds, as in the firmware's line-only hook.
local function underLimit(limit, fn, ...)
  local args = table.pack(...)
  local used, hit = 0, false
  local function hook(event)
    if event == "count" then
      used = used + 1
      if used >= limit then
        hit = true
        debug.sethook(hook, "l")
        error("CPU limit", 0)
      end
    end
  end
  local ok, err = pcall(function()
    debug.sethook(hook, "", 1)
    fn(table.unpack(args, 1, args.n))
    debug.sethook()
  end)
  debug.sethook()
  return used, hit, ok, err
end

local function choiceOf(children)
  for _, child in ipairs(children) do
    if child.type == "choice" then return child end
  end
  error("build did not draw the API choice")
end

local function heapKb()
  collectgarbage("collect")
  return collectgarbage("count")
end

local function run(label, twins, source, wakeLimit, interruptName)
  local stats = newWorld(interruptName)
  local entries = {}
  -- The card's directory order need not be sorted.
  for i = #files, 1, -1 do
    local file = files[i]
    entries[#entries + 1] = file
    if twins and file:sub(-4) == ".lua" then entries[#entries + 1] = file .. "c" end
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
  local ctx = {
    x = 0, y = 40, w = 480, h = 240,
    requestRebuild = function() rebuilds = rebuilds + 1 end,
  }
  local function call(name, fn, limit)
    local used, hit, ok, err = underLimit(limit or LIMIT, fn, ctx)
    worst = math.max(worst, used)
    if name == "wakeup" then worstWake = math.max(worstWake, used) end
    if hit then
      if interruptName and stats.stopped == interruptName and name == "wakeup" and ok then
        interruptName = nil
        print(string.format("%s: instruction limit caught during %s load (%d)", label, stats.stopped, used))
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
    if revisit then
      local button
      for _, child in ipairs(ctx.children) do
        if child.type == "button" then
          button = child
          break
        end
      end
      assert(button, "build did not draw the Test button")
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
    -- Render the choice as the host does after the requested rebuild.
    reason = build()
    if reason then return reason end
    local choice = choiceOf(ctx.children)
    local actual = choice.values
    local count = (#actual == 1 and actual[1] == "") and 0 or #actual
    local cachedApis = 0
    for path in pairs(stats.cache) do
      if path:sub(1, #API_PREFIX) == API_PREFIX then cachedApis = cachedApis + 1 end
    end
    if not revisit and count > 0 then
      local after = heapKb()
      print(string.format("%s: desktop Lua heap KiB before %.2f, after %.2f, retained %.2f; cached API chunks %d, uncached API loads %d",
        label, before, after, after - before, cachedApis, stats.uncachedLoads - loadsBefore))
    end
    local selected = {}
    for _, name in ipairs(actual) do selected[name] = true end
    local forbidden = {}
    for _, name in ipairs({ "reboot", "eeprom_write", "set_pid_profile" }) do
      if selected[name] then forbidden[#forbidden + 1] = name end
    end
    if #forbidden > 0 then return "choice contains write-only APIs: " .. table.concat(forbidden, ", ") end
    local wanted = expected
    if stats.stopped then
      wanted = {}
      for _, name in ipairs(expected) do
        if name ~= stats.stopped or selected[name] then wanted[#wanted + 1] = name end
      end
    end
    if count ~= #wanted then
      return string.format("choice has %d of %d APIs", count, #wanted)
    end
    for _, name in ipairs(actual) do
      if name:match("^esc_parameters_") then return "choice contains ESC API " .. name end
    end
    for i, name in ipairs(wanted) do
      if actual[i] ~= name then
        return string.format("choice %d is %s, expected %s", i, tostring(actual[i]), name)
      end
    end
    if rebuilds ~= 1 then return "expected one rebuild, got " .. rebuilds end
    if cachedApis ~= 0 then return "discovery retained " .. cachedApis .. " cached API chunks" end
    if stats.uncachedLoads - loadsBefore ~= moduleCount then
      return string.format("discovery loaded %d of %d modules uncached", stats.uncachedLoads - loadsBefore, moduleCount)
    end
    if revisit then
      local idle, prompt = false, false
      for _, child in ipairs(ctx.children) do
        if child.text == "Idle" then idle = true end
        if child.text == "Choose an API and press Test" then prompt = true end
        if child.text == "No API selected" then return "pending Test press left an error row" end
      end
      if not idle or not prompt then return "pending Test press changed the initial result" end
    end
    if stats.stopped then
      print(label .. ": dropped " .. (selected[stats.stopped] and "none" or stats.stopped))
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

  before = heapKb()
  page = (source and assert(load(source, "@" .. PAGE)) or assert(loadfile(PAGE)))()
  local reason = visit()
  if not reason and stats.stopped == nil then
    reason = call("close", page.onClose) or visit(true)
  end
  if not reason and interruptName then reason = "instruction stop was not injected" end
  if reason then print(string.format("FAIL %s: %s (%d wakeups, worst call %d)", label, reason, passes, worst)) end
  return reason, worstWake
end

local plain, worstWake = run(".lua only", false)
local twins = run(".lua + .luac", true)
if plain or twins then os.exit(1) end
local interrupted = run("interrupted discovery", false, nil, nil, expected[1])
if interrupted then os.exit(1) end

if arg[1] == "--self-test" then
  local f = assert(io.open(PAGE, "rb"))
  local source = f:read("a")
  f:close()
  local shadowed, changed = source:gsub("return M%s*$", [[
function M.wakeup()
  local now = nowSeconds()
  if ui.loading and AsyncLoadUi and type(AsyncLoadUi.isTimedOut) == "function" and AsyncLoadUi.isTimedOut(ui, now) then
    abortLoading(ui.i18n, tr("loading_timeout", "Timeout"))
  end
end

return M
]])
  assert(changed == 1, "could not restore the shadowing wakeup")
  local reason = run("shadowed wakeup control", false, shadowed)
  assert(reason == string.format("choice has 0 of %d APIs", #expected), "shadowing control did not fail as expected")
  reason = run("lower instruction limit control", false, nil, worstWake - 1)
  assert(reason and reason:find("wakeup hit instruction limit", 1, true), "limit control did not fail as expected")
  local unfiltered, removed = source:gsub(" and not isEscApi%(apiName, api%.command%)", "")
  assert(removed == 1, "could not remove the ESC filter")
  reason = run("ESC filter removed control", false, unfiltered)
  assert(reason == string.format("choice has %d of %d APIs", #expected + excludedEsc, #expected),
    "ESC filter control did not fail as expected")
  local writeOnly, removedParse = source:gsub(' and type%(api%.parse%) == "function"', "")
  assert(removedParse == 1, "could not remove the parse filter")
  reason = run("parse filter removed control", false, writeOnly)
  assert(reason == "choice contains write-only APIs: reboot, eeprom_write, set_pid_profile",
    "parse filter control did not fail as expected")
  local cached, removedUncached = source:gsub("local loader = utils and utils%.loadScriptUncached", "local loader = loadScript")
  assert(removedUncached == 1, "could not restore the caching loader")
  reason = run("caching loader control", false, cached)
  assert(reason == "discovery retained " .. moduleCount .. " cached API chunks",
    "caching loader control did not fail as expected")
  print("Self-test passed: all five controls detected")
end

print("API tester list checks passed")
