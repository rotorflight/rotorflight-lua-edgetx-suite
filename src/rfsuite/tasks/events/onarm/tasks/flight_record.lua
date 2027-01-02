-- The arm edge of the flight record: opens it.
--
-- First in the manifest: the runner takes the first task of the list that has not finished and runs
-- one task per wakeup, so the record is open in the edge's own wakeup, before anything else in the
-- chain. The disarm has no such task: the event runtime closes the record itself, in the call that
-- sees the disarm, and loads the disarm's tasks one call later (tasks/events/runtime.lua).
local M = {}

local done = false

function M.wakeup()
  if done then return end
  done = true
  local Record = _G.rfsuite.require("tasks/events/telemetry/flight_record.lua")
  if Record then Record.open() end
end

function M.isComplete()
  return done
end

function M.reset()
  done = false
end

return M
