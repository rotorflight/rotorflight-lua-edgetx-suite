-- A stand-in for the MSP runtime gets the real rule of whether a page's values still belong to the record they were read
-- from: the two functions are taken from tasks/msp/runtime.lua and run on the stand-in's own state, so it cannot say yes
-- where the runtime says no.
--   local withRecordRule = dofile("bin/settings_core/page_record_rule.lua")
--   ["tasks/msp/runtime.lua"] = withRecordRule({ getState = function() return state end }),
local file = assert(io.open("src/rfsuite/tasks/msp/runtime.lua", "r"))
local source = file:read("a")
file:close()
local first = assert(string.find(source, "function Runtime.pageRecordStands", 1, true), "the rule has moved")
local last = assert(string.find(source, "\nend", assert(string.find(source, "function Runtime.retireRecord", first, true)), true))
local rule = "local Runtime, state = ...\n" .. string.sub(source, first, last + 4)

-- `env`: the globals of the page under test, where it does not run on the real ones.
-- A test's own queue answers everything it is handed, so nothing in it is ever given up unanswered.
local function holds() return true end
return function(runtime, env)
  local getState = runtime.getState
  if getState then
    runtime.getState = function()
      local state = getState()
      if state and state.queue and state.queue.holds == nil then state.queue.holds = holds end
      return state
    end
  end
  assert(load(rule, "=page record rule", "t", env or _G))(runtime, setmetatable({}, { __index = function(_, key)
    local state = runtime.getState and runtime.getState()
    return state and state[key]
  end }))
  return runtime
end
