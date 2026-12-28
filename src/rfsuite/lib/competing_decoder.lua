-- The background decoder of Rotorflight's earlier Lua scripts, found in the model's special functions.
--
-- Those scripts install `rf2bg`, which reads the same telemetry frames as the suite and writes the
-- same sensors, some of them with another scale. The connect task that adds the suite's own decoder
-- (tasks/events/onconnect/tasks/function_script.lua) asks this file about each slot it reads, and
-- the dashboard's waiting screen (widgets/dashboard/standby.lua) looks through the slots with it.

local M = {}

-- By the name EdgeTX stores in the slot. The waiting screen's line names the script in its text
-- (info_competing_decoder), so a second name here needs a line of its own there.
local NAMES = { rf2bg = true }

-- radio/src/dataconstants.h, MAX_SPECIAL_FUNCTIONS.
local SLOT_COUNT = 64
local SLOTS_PER_PASS = 8
-- From the end of one look to the start of the next, in getTime() ticks of 10 ms. A trip to the radio's
-- menus starts a fresh look anyway; the repeat is for a slot that changes while the screen stands.
local REPEAT_TICKS = 500

--- The name of the competing decoder this special function runs, or nil.
--
-- Only an entry that is ticked and has a switch runs: the firmware tests both before it calls the
-- script (`lua/interface.cpp`, CFN_ACTIVE and CFN_SWITCH), and shows one without a switch as an
-- empty slot.
function M.running(fn)
  if type(fn) == "table" and fn.func == FUNC_PLAY_SCRIPT and fn.active == 1 and fn.switch ~= 0
      and NAMES[fn.name] then
    return fn.name
  end
  return nil
end

--- One pass of the waiting screen's look: a few slots, then a pause once all were read.
--
-- `look` is the caller's table and starts empty. Answers what the last finished look found, so a
-- look still under way changes nothing on the screen; a hit ends the look at once.
function M.look(look, now)
  if type(model) ~= "table" or type(model.getCustomFunction) ~= "function"
      or type(FUNC_PLAY_SCRIPT) ~= "number" then return nil end
  local first = look.at
  if first == nil then
    if look.due ~= nil and now < look.due then return look.name end
    first = 0
  end
  local last = math.min(first + SLOTS_PER_PASS, SLOT_COUNT) - 1
  local name = nil
  for i = first, last do
    local ok, fn = pcall(model.getCustomFunction, i)
    name = ok and M.running(fn) or nil
    if name then break end
  end
  if name == nil and last < SLOT_COUNT - 1 then
    look.at = last + 1
    return look.name
  end
  -- One after the other, the result first: the radio can stop a pass between two of them, and a pause
  -- that began without the result would hold it back for its whole length.
  look.name = name
  look.due = now + REPEAT_TICKS
  look.at = nil
  return name
end

return M
