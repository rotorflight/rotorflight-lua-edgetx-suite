-- A request of the API tester that ends before its message is out leaves no mark: the next press on Test sends one.
--   lua5.3 bin/developer/verify_api_tester_request_ends.lua
-- Each file the request needs is refused once: not on the card, and a stop at the radio's instruction limit in the tool's own loadScript.
-- No pixels or timing are measured. Exit 0 green, 1 failed checks.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local CORE = "/SCRIPTS/RFSUITE/core/"
local PAGE = CORE .. "app/pages/developer/api_tester/page.lua"
local checks, failures = 0, 0
local say = print
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    say("FAIL " .. label .. (detail ~= nil and ": " .. tostring(detail) or ""))
  end
end

local function find(fn, name, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 255 do
    local found, value = debug.getupvalue(fn, i)
    if not found then break end
    if found == name then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local value = find(nested[i], name, seen)
    if value ~= nil then return value end
  end
end

local RUNTIME, PROGRAMMER = "tasks/msp/runtime.lua", "tasks/msp/api/4wif_esc_fwd_prog.lua"
for _, api in ipairs({ "pid_profile", "esc_parameters_yge" }) do
  local files = { RUNTIME, "app/pages/lib/async_load_ui.lua", "tasks/msp/api/" .. api .. ".lua" }
  if api == "esc_parameters_yge" then files[#files + 1] = PROGRAMMER end
  for _, refused in ipairs(files) do
    for _, how in ipairs({ "missing", "stopped" }) do
      Stubs.install("."); Stubs.installTool(); Stubs.reset()
      _G.rfsuite = nil
      _G.print = function() end
      assert(loadScript(CORE .. "lib/require.lua"))()
      _G.rfsuite.session = { apiVersion = "12.10", fblConnected = true, isConnected = true }
      _G.rfsuite.preferences = { general = {}, developer = {} }
      local real, refusing, asked = _G.loadScript, false, 0
      _G.loadScript = function(path, mode)
        if refusing and path == CORE .. refused then
          asked = asked + 1
          if how == "stopped" then error("CPU limit", 0) end
          return nil, "no such file"
        end
        return real(path, mode)
      end
      local page = assert(real(PAGE, "t"))()
      page.getHeaderActions()
      local request, ui = find(page.wakeup, "enqueueApiRead"), find(page.wakeup, "ui")
      local label = api .. ", " .. refused .. " " .. how .. ": "
      local sent = {}
      local function takeMessages()
        _G.rfsuite.require(RUNTIME).getState().queue = { add = function(_, message) sent[#sent + 1] = message end }
      end
      if refused ~= RUNTIME then takeMessages() end
      refusing = true
      local ok, queued = pcall(request, api)
      refusing = false
      check(asked > 0, label .. "the file was asked for and refused (control)")
      check(ok and not queued and #sent == 0, label .. "the press ends without an error and without a request", queued)
      check(ui.activeRequest == nil and not ui.loading, label .. "nothing waits for a reply")
      check(string.find(tostring(ui.status), "failed", 1, true) ~= nil, label .. "the page says that it failed", ui.status)
      takeMessages()
      ok, queued = pcall(request, api)
      check(ok and queued == true and #sent == 1 and ui.activeRequest ~= nil, label .. "the next press sends its message", queued)
    end
  end
end
_G.print = say
say(string.format("API tester, a request that ends early: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
