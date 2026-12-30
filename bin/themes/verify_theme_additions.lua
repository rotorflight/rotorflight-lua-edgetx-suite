-- What version 2 of the theme contract adds (docs/developer/dashboard-themes.md, "The version of the contract"), one group
-- of checks for each addition. Run from the repository root:
--
--   lua5.3 bin/themes/verify_theme_additions.lua [--verbose | --self-test]
--
-- The suite's own files run on a card in memory. Beside each addition stands what it costs a theme that does not use it.
--
-- --self-test changes the suite's files, one change at a time; every change has to fail a check.
-- Exit status: 0 green, 1 a FAIL line was printed.

local verbose, selfTest = arg[1] == "--verbose", arg[1] == "--self-test"
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local SRC, CORE, USER = "src/rfsuite/", "/SCRIPTS/RFSUITE/core/", "/SCRIPTS/RFSUITE/user/dashboard/"

local checks, failures, quiet = 0, 0, false
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not quiet then print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or "")) end
  elseif verbose then print("ok   " .. label) end
end

local function bytes(path)
  local f = assert(io.open(path, "rb"))
  local text = f:read("a")
  f:close()
  return (string.gsub(text, "\r\n", "\n"))
end

-- The one change of a self-test run: { file, from, to, applied }, taken wherever that file is loaded.
local mutation = nil

local function newWorld()
  Stubs.install(".")
  Stubs.installTool()
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  Stubs.clearCard()
  local plainLoad = _G.loadScript
  _G.loadScript = function(path, mode)
    if mutation and path == CORE .. mutation[1] then
      local text = bytes(SRC .. mutation[1])
      local first, last = string.find(text, mutation[2], 1, true)
      assert(first and not string.find(text, mutation[2], last + 1, true), "anchor not found exactly once: " .. mutation[2])
      mutation.applied = true
      return assert(load(string.sub(text, 1, first - 1) .. mutation[3] .. string.sub(text, last + 1), "@" .. path))
    end
    return plainLoad(path, mode)
  end
end

-- ---------------------------------------------------------------------------
-- suite.log
-- ---------------------------------------------------------------------------

local function logChecks()
  newWorld()
  _G.rfsuite.preferences = { general = { debug_level = "off" } }
  local Log = _G.rfsuite.require("lib/log.lua")
  _G.rfsuite.Log = Log
  local suite = _G.rfsuite.require("widgets/dashboard/theme_api.lua").of(USER .. "mine/")
  local printed, plainPrint = {}, print
  local function run(level, body)
    _G.rfsuite.preferences.general.debug_level = level
    _G.rfsuite.log_history, printed = {}, {}
    _G.print = function(line) printed[#printed + 1] = line end
    local ok, err = pcall(body)
    _G.print = plainPrint
    check(ok, "nothing raises at " .. level, err)
    return _G.rfsuite.log_history
  end
  -- A value that says when it is made a text.
  local made = 0
  local dear = setmetatable({}, { __tostring = function() made = made + 1 return "dear" end })

  local ring = run("off", function() suite.log("debug", "%s", dear) suite.log("trace", "%s", dear) end)
  check(#ring == 0 and #printed == 0 and made == 0, "with the log off debug and trace write and make nothing", made)
  ring = run("trace", function() suite.log("trace", "%s of %d", dear, 3) end)
  check(#ring == 1 and ring[1].msg == "dear of 3" and ring[1].level == "trace" and ring[1].tag == "theme.user/mine",
    "a line that is asked for: text, level and the theme's name", ring[1] and ring[1].tag .. " " .. ring[1].msg)
  check(#printed == 1, "and it reaches the console", #printed)
  ring = run("debug", function() suite.log("nonsense", "a") suite.log(nil, "b") suite.log("off", "c") end)
  check(#ring == 3 and ring[1].level == "debug" and ring[3].level == "debug", "a level there is none of is debug", #ring)
  ring = run("off", function() suite.log("off", "c") suite.log("WARN", "d") end)
  check(#ring == 0, "and gets past no bound", #ring)
  run("trace", function() suite.log("debug", "%d", "no number") suite.log("debug", nil) suite.log("debug", {}) end)

  -- A theme that writes in each pass: the suite's own lines stay in the list.
  ring = run("off", function()
    Log.emit("rfsuite", "the suite's own", "warn")
    for i = 1, 500 do suite.log(i % 2 == 0 and "error" or "info", "pass %d", i) end
  end)
  check(ring[1] and ring[1].msg == "the suite's own" and #ring == 22, "a theme cannot push the suite's lines out", #ring)
  check(ring[21].msg == "pass 20" and string.find(ring[22].msg, "no more lines", 1, true) ~= nil, "its last line says so", ring[22].msg)
  ring = run("debug", function() suite.log("debug", "still there") end)
  check(#ring == 1, "debug goes on behind that", #ring)
  -- Another theme has lines of its own, and one that is loaded anew has them again.
  local Api = _G.rfsuite.require("widgets/dashboard/theme_api.lua")
  ring = run("off", function() Api.of(USER .. "other/").log("warn", "a") end)
  check(#ring == 1, "the bound is each theme's own", #ring)
  _G.rfsuite.modules[USER .. "mine/"] = nil
  ring = run("off", function() Api.of(USER .. "mine/").log("warn", "a") end)
  check(#ring == 1, "a theme loaded anew may write again", #ring)

  _G.rfsuite.Log = nil
  check(pcall(suite.log, "debug", "a"), "without the log nothing raises")
end

local GROUPS = { log = logChecks }

if selfTest then
  local API = "widgets/dashboard/theme_api.lua"
  local MUTATIONS = {
    { "log", "the text made before the level is asked", API, "    Log.emitf(tag, kept == nil and \"debug\" or level, text, ...)",
      "    text = pcall(string.format, text, ...) and string.format(text, ...) or tostring(text) Log.emitf(tag, kept == nil and \"debug\" or level, \"%s\", text)" },
    { "log", "no bound", API, "      left = left - 1\n", "" },
    { "log", "the last line not told", API, "if kept and left == 0 then", "if false then" },
    { "log", "one bound for all themes", API, "      left = left - 1\n", "      left = left - 1 LOG_LINES = left\n" },
    { "log", "any level taken as it is", API, "kept == nil and \"debug\" or level", "level" },
    { "log", "the theme not named", API, "\"theme.\" .. suite.path", "\"theme\"" },
    { "log", "no question whether there is a log", API, "    if not Log then return end\n", "" },
  }
  quiet = true
  for _, group in pairs(GROUPS) do group() end
  assert(failures == 0, "the unchanged code fails already")
  local missed = 0
  for _, m in ipairs(MUTATIONS) do
    failures, mutation = 0, { m[3], m[4], m[5] }
    local ok = pcall(GROUPS[m[1]])
    -- A change whose text is not in the file any more is none: the error it raises could pass for a caught one.
    local caught = (failures > 0 or not ok) and mutation.applied == true
    if not caught then missed = missed + 1 end
    print((caught and "caught " or "MISSED ") .. m[2] .. (mutation.applied and "" or " (not applied)") .. (ok and "" or " (raised)"))
  end
  Stubs.releaseCard()
  print(string.format("theme additions self-test: %d changes, %d missed", #MUTATIONS, missed))
  os.exit(missed == 0 and 0 or 1)
end

for _, name in ipairs({ "log" }) do GROUPS[name]() end
Stubs.releaseCard()
print(string.format("theme additions: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
