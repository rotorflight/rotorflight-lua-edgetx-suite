-- The Servos pages read one servo at a time. The whole table in one reply (MSP_SERVO_CONFIGURATIONS, 120) is longer than the
-- telemetry reply buffer of Rotorflight 4.6 once bus servos are configured: 1 + (PWM servos + 18) x 16 bytes against 320, and
-- the firmware writes it without a bound. Every flight controller the suite connects to (API 12.09 and later) has the single
-- read (MSP_GET_SERVO_CONFIG, 125), so no page may ask for the table, whatever it knows of the API version. No page is open
-- before that is known (bin/msp/verify_version_before_page.lua); here the pages are put up directly, with and without it.
-- Offline, from the repository root:
--   lua5.3 bin/servos/verify_servo_read_single.lua

local SOURCE = "src/rfsuite/"
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or "")) end
end

lcd = setmetatable({ RGB = function() return 0 end, sizeText = function() return 40, 16 end }, { __index = function() return function() end end })
LCD_W, LCD_H, SMLSIZE = 480, 320, 0
getTime = function() return 0 end
getValue = function() return 0 end
model = { getInfo = function() return { name = "test" } end }
_G = setmetatable(_G, { __index = function(_, k) if type(k) == "string" and string.match(k, "^[A-Z][A-Z0-9_]+$") then return 0 end end })

-- The commands a page sends when every read is answered with the reply its own API module declares.
local function commands(name, version)
  local sent, queue = {}, {}
  local link = { id = "board-a", up = true, cleaned = true }
  local state = { lastArmed = false, armedKnown = true, lastConnected = true, link = link, queue = queue, values = { mcuId = "board-a" } }
  local waiting = {}
  function queue:add(message) waiting[#waiting + 1] = message end
  function queue:isProcessed() return #waiting == 0 end
  local modules, loaded = {}, {}
  modules["tasks/msp/save_pipeline.lua"] = { unstored = function() return false end, isActive = function() return false end }
  modules["ui/controls.lua"], modules["ui/loading_overlay.lua"] = {}, { append = function() end }
  local function load(path)
    if modules[path] then return modules[path] end
    if loaded[path] == nil then loaded[path] = assert(loadfile(SOURCE .. path))() end
    return loaded[path]
  end
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    return function() return load(relative) end
  end
  _G.rfsuite = { palette = {}, session = { apiVersion = version, mcu_id = "board-a", signature = "1" }, tasks = {},
    paths = { core = "/SCRIPTS/RFSUITE/core" }, require = load }
  modules["tasks/msp/runtime.lua"] = setmetatable(dofile("bin/settings_core/reader_world.lua")(
    assert(loadfile("bin/accounting/stubs/page_identity.lua"))()({ getState = function() return state end, pageLink = function() return link end })),
    { __index = function() return function() end end })
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = load("app/pages/setup/servos/" .. name .. "/page.lua")
  for _ = 1, 12 do
    page.wakeup({ requestRebuild = function() end })
    local message = table.remove(waiting, 1)
    if message then
      sent[#sent + 1] = message.command
      message.processReply(message, message.simulatorResponse)
    end
  end
  return sent, page
end
local function upvalue(fn, wanted, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  for i = 1, 60 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    local found = upvalue(value, wanted, seen)
    if found ~= nil then return found end
  end
end

local SINGLE = 125
for _, name in ipairs({ "pwm", "bus" }) do
  -- No version (nothing, and "0" as the runtime resets it), and the versions the suite connects to.
  for _, version in ipairs({ false, "", "0", "12.09", "12.10" }) do
    local sent, page = commands(name, version or nil)
    local label = name .. ", API version " .. (version == false and "not read yet" or version == "" and "empty" or tostring(version))
    local whole, single = false, false
    for _, command in ipairs(sent) do
      if command == 120 then whole = true end
      if command == SINGLE then single = true end
    end
    check(not whole, label .. ": the whole table is not asked for", table.concat(sent, " "))
    check(single, label .. ": the selected servo is read on its own", table.concat(sent, " "))
    if name == "pwm" then
      -- MSP_STATUS counts the 18 bus channels with the PWM servos; they are the other page's.
      local count = upvalue(page.build, "pwmServoCount")
      local outputs = { count = 22, bus = true }
      check(count and count(outputs) == 4, label .. ": the bus channels are not counted as PWM servos", count and count(outputs))
    end
  end
end

print(string.format("servo reads: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
