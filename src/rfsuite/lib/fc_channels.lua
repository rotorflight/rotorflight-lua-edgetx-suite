-- What the flight controller gets on its channels, asked with MSP_RC while a page shows it. The radio cannot tell: its
-- outputs turn a channel round or shorten it, and the radio link can change it once more (ExpressLRS can send CH5 as
-- 1000 or 2000 only). MSP_RC answers the values the flight controller holds its mode and adjustment ranges against.
--
--   local live = Channels.new()                 -- one for each visit of a page
--   Channels.poll(live, allowed)                -- once a pass, from the page's wakeup; `allowed`: the page has its values,
--                                               -- and neither a read nor a save of it is under way
--   local aux = Channels.aux(live)              -- aux[1] is AUX 1, in microseconds; nil while there is no value to go by
--   local watch = Channels.watch(live)          -- AUTO is picked; the next question goes out soon
--   Channels.moved(live, watch, aux)            -- the AUX channel that moved since, counted from 0, or nil
--   Channels.turn(live)                         -- another range or mode is shown from here on
--   Channels.inRange(us, range)
--   Channels.stop(live)                         -- the page is left
local M = {}

local MSP_RC = 105
-- Not the page's own name: a page whose read stays without an answer is a page that failed, and this is only looked at.
local CLIENT = "fc-channels"
-- Roll, pitch, yaw, collective and throttle come first.
local CONTROL_CHANNELS = 5
local MAX_CHANNELS = 18
-- In ticks of 10 ms. The pause runs from the answer, so that a slow link has room for everything else. The first answer of a
-- visit belongs to the page's opening; the steady questions begin once the page has stood for a moment behind it.
local PAUSE, OPENING, FRESH = 25, 130, 200
local MOVED = 120 -- microseconds
-- MSP_RC as EdgeTX's simulator gets it, where no flight controller answers: all channels centred, throttle and AUX 1 low.
local SAMPLE = {}
for i = 1, 16 do
  local us = (i == 5 or i == 6) and 1000 or 1500
  SAMPLE[i * 2 - 1], SAMPLE[i * 2] = us & 255, us >> 8
end

local function mspState()
  local root = _G.rfsuite
  local runtime = _G.__rfsuite_msp_runtime_module or root.require and root.require("tasks/msp/runtime.lua")
  if not runtime then
    local chunk = loadScript(root.paths.core .. "/tasks/msp/runtime.lua", "t")
    runtime = type(chunk) == "function" and chunk() or nil
  end
  return runtime and runtime.getState() or nil
end

local function logf(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then Log.emitf("rfsuite.channels", level, fmt, ...) end
end

-- The questions are numbered: `asked` is the last one, `answered` the one the values belong to.
function M.new() return { values = {}, asked = 0, answered = 0, turned = 0 } end

local function linked(state)
  local link = state and state.link
  return link ~= nil and state.lastConnected == true and state.lastArmed ~= true and link.up == true and link.cleaned == true
end

local function take(live, message, buf)
  if live.message ~= message then return end
  local state = mspState()
  local count = type(buf) == "table" and math.min(#buf // 2, MAX_CHANNELS) - CONTROL_CHANNELS or 0
  -- No value while they are exchanged: a pass can be stopped in between. The queue does not call this again then, as the
  -- answer is taken, and gives the question up when its time is over.
  live.at = nil
  if count > 0 and state and message.__queuedOn == state.link then
    local values = live.values
    for i = 1, count do
      local at = (CONTROL_CHANNELS + i) * 2
      values[i] = buf[at - 1] + buf[at] * 256
    end
    for i = #values, count + 1, -1 do values[i] = nil end
    if live.count ~= count then logf("debug", "the flight controller answers %s AUX channels", count) end
    live.count, live.link, live.answered, live.at = count, state.link, message.number, getTime()
  end
  local pause = live.opened and PAUSE or OPENING
  live.opened = live.opened or live.at ~= nil
  live.nextAt, live.message = getTime() + pause, nil
end

local function missed(live, message, reason)
  if message == nil or live.message ~= message then return end
  logf("debug", "channels not answered: %s", tostring(reason))
  live.nextAt, live.message = getTime() + PAUSE, nil
end

--- Ask again where it is time. Only into an idle queue, so that everything else goes first.
function M.poll(live, allowed)
  live.allowed = allowed
  if not allowed then return end
  local state = mspState()
  local queue = linked(state) and state.queue
  if not queue or not queue:isProcessed() then return end
  -- With an idle queue a message still noted was stopped on its way there, or in its handler each time.
  local wait = live.nextAt and live.nextAt - getTime() or 0
  if wait > 0 and wait <= OPENING then return end -- more than that: the clock went back
  -- While an earlier answer can still come, also to a page that has been left, the queue would hold the question back, and
  -- everything behind it (tasks/msp/queue.lua, keepCommandQuiet).
  local quiet = queue.quietUntil and queue.quietUntil[MSP_RC]
  if quiet and getTime() / 100 < quiet then return end
  live.asked = live.asked + 1
  local message = {
    command = MSP_RC, client = CLIENT, number = live.asked, isWrite = false, fresh = true, maxRetries = 0, simulatorResponse = SAMPLE,
    sendIf = function(message) return live.message == message and live.allowed end,
    processReply = function(message, buf) take(live, message, buf) end,
    errorHandler = function(message, reason) missed(live, message, reason) end
  }
  live.message = message
  queue:add(message)
end

--- AUTO is picked, and somebody waits for a switch to move: not held up by the long pause of the opening. With an answer
--- still out the next question follows it after the short one.
function M.watch(live)
  if not live then return { since = 0 } end
  live.opened, live.nextAt = true, nil
  return { since = live.asked }
end

--- Another range or mode is shown: a switch moved from here on is meant for that one.
function M.turn(live)
  if live then live.turned = live.asked end
end

--- The AUX channel that moved, counted from 0. Only answers to questions from behind the pick count, as one still out can be
--- older than the last move of the switch, and only one run of them: behind a gap the channels can stand elsewhere without a
--- switch moved. Another range shown meanwhile is as a new pick.
function M.moved(live, watch, aux)
  if live.turned > watch.since then
    watch.link = nil
    watch.since = live.turned
  end
  if not aux then
    if watch.link then logf("trace", "AUTO: no value to go by, compares anew behind the gap") end
    watch.link = nil
    return nil
  end
  if live.answered <= watch.since then return nil end
  if watch.link ~= live.link or live.at - watch.at > FRESH then
    logf("trace", "AUTO: compares from here on, %s", watch.link and "behind a gap" or "a new start")
    watch.baseline = {}
  end
  watch.at = live.at
  watch.link = live.link
  local baseline = watch.baseline
  for i = 1, #aux do
    baseline[i] = baseline[i] or aux[i]
    if math.abs(aux[i] - baseline[i]) >= MOVED then
      logf("debug", "AUTO: aux index %s went from %s to %s", i - 1, baseline[i], aux[i])
      return i - 1
    end
  end
end

--- The AUX channels as they are now, or nil. Never an old value: it is of this link, and at most two seconds old.
function M.aux(live)
  if not live.allowed or not live.at then return nil end
  local age = getTime() - live.at
  if age < 0 or age > FRESH then return nil end
  local state = mspState()
  if not linked(state) or live.link ~= state.link then return nil end
  return live.values
end

--- As the flight controller has it: the start belongs to the range, the end does not.
function M.inRange(us, range)
  return us ~= nil and us >= range.start and us < range["end"]
end

function M.stop(live)
  local state = mspState()
  live.allowed = false
  if live.message and state and state.queue then state.queue:clear(CLIENT) end
  live.message = nil
end

return M
