-- Run from the repository root: lua5.3 bin/developer/verify_api_tester_list.lua [--self-test]
-- Exercise the real page, controls and API modules without a radio or flight controller.
local SRC = "src/rfsuite/"
local CORE = "/SCRIPTS/RFSUITE/core"
local API_DIR = "tasks/msp/api"
local PAGE = SRC .. "app/pages/developer/api_tester/page.lua"
local LIMIT, MAX_PASSES = 20000, 100

assert(#arg == 0 or (#arg == 1 and arg[1] == "--self-test"), "unknown option")

local files = {}
local command = package.config:sub(1, 1) == "\\" and 'dir /b "' or 'ls -1 "'
local pipe = assert(io.popen(command .. SRC .. API_DIR .. '"'))
for name in pipe:lines() do files[#files + 1] = name end
assert(pipe:close())

local ticks = 0
function getTime() return ticks end
function loadScript(path, mode)
  assert(path:sub(1, #CORE + 1) == CORE .. "/", "unexpected core path: " .. path)
  return loadfile(SRC .. path:sub(#CORE + 2), mode)
end

local function newWorld()
  ticks = 0
  _G.rfsuite = { paths = { core = CORE }, preferences = { general = { debug_level = "debug" } } }
  _G.rfsuite.palette = assert(loadfile(SRC .. "ui/palette.lua"))()
end

-- Compute the oracle directly from disk, independent of the page's directory iterator and loader.
newWorld()
local expected = {}
local excludedEsc = 0
for _, file in ipairs(files) do
  if file:sub(-4) == ".lua" and file ~= "api_template.lua" then
    local api = assert(loadfile(SRC .. API_DIR .. "/" .. file))()
    if type(api) == "table" and api.command ~= nil then
      local name = file:sub(1, -5)
      if tonumber(api.command) == 217 or name:match("^esc_parameters_") then
        excludedEsc = excludedEsc + 1
      else
        expected[#expected + 1] = name
      end
    end
  end
end
assert(excludedEsc > 0, "no readable ESC APIs to exclude")
table.sort(expected)
assert(#expected > 50, "too few readable API modules: " .. #expected)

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

local function run(label, twins, factory, wakeLimit)
  newWorld()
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

  local page = factory()
  local rebuilds, worst, worstWake, passes = 0, 0, 0, 0
  local ctx = {
    x = 0, y = 40, w = 480, h = 240,
    requestRebuild = function() rebuilds = rebuilds + 1 end,
  }
  local function call(name, fn, limit)
    local used, hit, ok, err = underLimit(limit or LIMIT, fn, ctx)
    worst = math.max(worst, used)
    if name == "wakeup" then worstWake = math.max(worstWake, used) end
    if hit then return string.format("%s hit instruction limit (%d)", name, used) end
    assert(ok, name .. " failed: " .. tostring(err))
    return nil, used
  end
  local function build()
    ctx.children = {}
    return call("build", page.build)
  end

  local function visit()
    rebuilds, passes = 0, 0
    local reason = build()
    if reason then return reason end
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
    if count ~= #expected then
      return string.format("choice has %d of %d APIs", count, #expected)
    end
    for _, name in ipairs(actual) do
      if name:match("^esc_parameters_") then return "choice contains ESC API " .. name end
    end
    for i, name in ipairs(expected) do
      if actual[i] ~= name then
        return string.format("choice %d is %s, expected %s", i, tostring(actual[i]), name)
      end
    end
    if rebuilds ~= 1 then return "expected one rebuild, got " .. rebuilds end
    if choice.get() ~= 1 then return "initial selection is not 1" end
    choice.set(#expected)
    if choice.get() ~= #expected then return "last API cannot be selected" end
    local steady
    reason, steady = call("wakeup", page.wakeup)
    if reason then return reason end
    if steady >= 1000 then return "steady wakeup costs " .. steady end
    if rebuilds ~= 1 then return "steady wakeup requested another rebuild" end
    print(string.format("%s: %d APIs, %d wakeups, worst call %d, steady wakeup %d",
      label, count, passes, worst, steady))
  end

  local reason = visit()
  if not reason then
    reason = call("close", page.onClose) or visit()
  end
  if reason then print(string.format("FAIL %s: %s (%d wakeups, worst call %d)", label, reason, passes, worst)) end
  return reason, worstWake
end

local factory = assert(loadfile(PAGE))
local plain, worstWake = run(".lua only", false, factory)
local twins = run(".lua + .luac", true, factory)
if plain or twins then os.exit(1) end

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
  local reason = run("shadowed wakeup control", false, assert(load(shadowed, "@" .. PAGE)))
  assert(reason == string.format("choice has 0 of %d APIs", #expected), "shadowing control did not fail as expected")
  reason = run("lower instruction limit control", false, factory, worstWake - 1)
  assert(reason and reason:find("wakeup hit instruction limit", 1, true), "limit control did not fail as expected")
  local unfiltered, removed = source:gsub(" and not isEscApi%(apiName, api%.command%)", "")
  assert(removed == 1, "could not remove the ESC filter")
  reason = run("ESC filter removed control", false, assert(load(unfiltered, "@" .. PAGE)))
  assert(reason == string.format("choice has %d of %d APIs", #expected + excludedEsc, #expected),
    "ESC filter control did not fail as expected")
  print("Self-test passed: all three controls detected")
end

print("API tester list checks passed")
