-- Run from the repository root: lua5.3 bin/telemetry/verify_drain_arming_cost.lua [drain.lua]
-- Count a warm drain pass with exactly one decoded row, with and without a local MSP runtime.
local path = arg[1] or "src/rfsuite/tasks/events/telemetry_bg/drain.lua"
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

local ARM, STAT, CPU = 0x1202, 0x1230, 0x1141
local function measure(sid, trace, withMsp)
  local state = { lastArmed = false, armings = 0, link = {} }
  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.rfsuite = { loadMode = "t", paths = dofile("src/rfsuite/lib/paths.lua") }
  if trace then
    env.rfsuite.Log = { wanted = function() return true end, emitf = function() end }
  end
  if withMsp then
    env.__rfsuite_msp_runtime_module = { getState = function() return state end }
  end
  env.getValue = function() return nil end
  local frame, writes, markAtWrite = nil, 0, nil
  env.setTelemetryValue = function(id)
    if id == sid then
      writes = writes + 1
      markAtWrite = state.link.armedInPass
    end
  end
  local crsf = { popFrame = function()
    local data = frame
    frame = nil
    return data
  end }
  -- The same decoder and width isolate publication cost. With STAT alone, no singles are derived.
  local sensors = { [sid] = { name = "test", dec = function(data, pos) return data[pos], pos + 1 end } }
  env.loadScript = function(module)
    if string.find(module, "rf2tlm_sensors.lua", 1, true) then return function() return sensors end end
    if string.find(module, "crsf.lua", 1, true) then return function() return crsf end end
    error("unexpected module: " .. module)
  end
  local drain = assert(loadfile(path, "t", env))()
  drain.wakeup(0.1)
  drain.wakeup(0.2)
  drain.wakeup(0.3)

  frame = { 0xEA, 0xC8, 1, sid >> 8, sid & 255, 1 }
  local count = 0
  debug.sethook(function() count = count + 1 end, "", 1)
  local popped = drain.wakeup(0.4)
  debug.sethook()
  local finalMark = state.link.armedInPass
  check(popped == 1 and writes == 1, "changed row is sent once")
  local marking = withMsp and sid ~= CPU
  check(markAtWrite == (marking and "publishing" or nil) and finalMark == (marking and true or nil),
    "publication carries the expected mark before and after the radio write")

  state.link.armedInPass = nil
  frame = { 0xEA, 0xC8, 2, sid >> 8, sid & 255, 1 }
  drain.wakeup(0.5)
  check(writes == 1 and state.link.armedInPass == (marking and true or nil),
    "unchanged row skips the radio write and still supplies its verdict")
  return count
end

for _, trace in ipairs({ false, true }) do
  for _, sid in ipairs({ CPU, ARM, STAT }) do
    local withoutMsp, withMsp = measure(sid, trace, false), measure(sid, trace, true)
    local mode = trace and "trace" or "normal"
    print(string.format("%s 0x%04X instructions without MSP=%d with MSP=%d added=%d",
      mode, sid, withoutMsp, withMsp, withMsp - withoutMsp))
    if sid == CPU then
      check(withMsp == withoutMsp, mode .. " ordinary row pays no MSP state check")
    end
  end
end

print(string.format("drain arming cost: %d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
