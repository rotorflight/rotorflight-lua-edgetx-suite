local Queue = {}
Queue.__index = Queue

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, ticks = pcall(getTime)
    if ok and type(ticks) == "number" then
      return ticks / 100
    end
  end
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock()
  end
  return 0
end

local Cache = nil

local function getCache()
  if Cache == nil then
    if _G.rfsuite and _G.rfsuite.require then
      Cache = _G.rfsuite.require("tasks/msp/cache.lua") or false
    else
      local chunk = loadScript(_G.rfsuite.paths.core .. "/tasks/msp/cache.lua", "t")
      local ok, mod = pcall(chunk)
      Cache = (ok and type(mod) == "table") and mod or false
    end
  end
  return Cache or nil
end

local Env = nil

local function getEnv()
  if Env == nil then
    if _G.rfsuite and _G.rfsuite.require then
      Env = _G.rfsuite.require("lib/env.lua") or false
    else
      local chunk = loadScript(_G.rfsuite.paths.core .. "/lib/env.lua", "t")
      local ok, mod = pcall(chunk)
      Env = (ok and type(mod) == "table") and mod or false
    end
  end
  return Env or nil
end

-- EdgeTX's instruction-limit stop. lib/log_sink.lua publishes the check; it is not loaded in every
-- Lua state this queue runs in, so the same test stands in for it when it is absent.
local function isCpuLimitError(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) == true end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

local DEFAULT_RETRY_BACKOFF_SECONDS = 1.0
local DEFAULT_TIMEOUT_SECONDS = 2.0
local DEFAULT_COMMAND_INTERVAL_SECONDS = 0.25
local DEFAULT_DRAIN_AFTER_REPLY_SECONDS = 0.03
local DEFAULT_DRAIN_MAX_POLLS = 6
local QUEUE_COMPACT_THRESHOLD = 64
local EMPTY_PAYLOAD = {}

-- `owed`: dropped messages whose handlers are still to be told (tellOwed). They go along where the queue is rebuilt.
local function newQueue(owed)
  return { first = 1, last = 0, data = {}, owed = owed }
end

local function qcount(q)
  return q.last - q.first + 1
end

local function qpush(q, v)
  q.last = q.last + 1
  q.data[q.last] = v
end

local function qreset(q)
  if not q then return end
  local data = q.data
  for i = q.first, q.last do
    data[i] = nil
  end
  q.first = 1
  q.last = 0
end

local function qpop(q)
  if q.first > q.last then return nil end
  local idx = q.first
  local v = q.data[idx]
  q.data[idx] = nil
  idx = idx + 1

  if idx > q.last then
    q.first = 1
    q.last = 0
  else
    q.first = idx
  end

  return v
end

-- The second half of taking the head of the queue as the current message (processQueue). `taking` is the
-- slot it is taken from. A call stopped in between leaves it in both places, and whatever touches the queue
-- next comes through here first: so it is never lost, run twice or told twice. By the slot and not by the
-- message, because a caller may have queued the same table again.
local function finishTake(self)
  local q = self.queue
  -- Nothing taken and no empty slot in front: the usual case.
  if self.taking == nil and (q.first > q.last or q.data[q.first] ~= nil) then return end
  if self.taking and self.currentMessage ~= nil then q.data[self.taking] = nil end
  self.taking = nil
  -- Slots that are empty already: the one just taken, or one taken from further back (nextSlot).
  while q.first <= q.last and q.data[q.first] == nil do q.first = q.first + 1 end
  if q.first > QUEUE_COMPACT_THRESHOLD and q.first > qcount(q) then
    local moved = newQueue(q.owed)
    for i = q.first, q.last do qpush(moved, q.data[i]) end
    self.queue = moved
  end
end

-- Commands the firmware answers as a READ that takes an argument: the request payload is an index
-- or a page, not data to store (rotorflight-firmware src/main/msp/msp.c: the read cases of
-- mspFcProcessOutCommandWithArg, and MSP_DATAFLASH_READ in mspFcProcessCommand). Left out of the
-- same function on purpose: MSP_SET_SERVO_CONFIG, MSP_REBOOT and MSP_RESET_CONF change the board,
-- and MSP_MULTIPLE_MSP runs whichever commands it is given. None of these is in the response
-- cache's list, whose key is the command alone: one of them may only go there with its argument
-- in the key, or one index would be answered with another's reply.
local READ_WITH_ARGUMENT = {
  [71] = true,  -- MSP_DATAFLASH_READ
  [116] = true, -- MSP_BOXNAMES
  [119] = true, -- MSP_BOXIDS
  [125] = true, -- MSP_GET_SERVO_CONFIG
  [137] = true, -- MSP_VTXTABLE_BAND
  [138] = true, -- MSP_VTXTABLE_POWERLEVEL
  [154] = true, -- MSP_RPM_FILTER_V2
  [156] = true, -- MSP_GET_ADJUSTMENT_RANGE
  [157] = true, -- MSP_GET_BUS_SERVO_CONFIG
  [174] = true, -- MSP_GET_MIXER_INPUT
}

-- A message that says what it is is taken at its word. Otherwise a payload still marks a write,
-- because a write may come without the flag (the battery profile switch does, and so may any
-- rfsuite.msp caller) -- except on a command the firmware reads with an argument: there the
-- payload is the index, and taking it for a write cleared the whole response cache on every such
-- read and kept the read past its page's teardown (see Queue:clear).
local function isWriteMessage(msg)
  if msg == nil then return false end
  if msg.isWrite ~= nil then
    return msg.isWrite == true
  end
  if msg.write == true then return true end
  if type(msg.payload) ~= "table" or #msg.payload == 0 then return false end
  return not READ_WITH_ARGUMENT[msg.command]
end

-- A response buffer reaches this file as a byte table on one transport and as a string on
-- another, and a length that silently answers 0 for one of them is worse than no length.
local function bufLen(buf)
  local t = type(buf)
  if t == "string" then return #buf end
  if t == "table" then return #buf end
  return 0
end

local function detectSimulatorRuntime()
  if type(system) == "table" and type(system.getVersion) == "function" then
    local ok, info = pcall(system.getVersion)
    if ok and type(info) == "table" then
      local sim = info.simulation
      if sim ~= nil and sim ~= false and sim ~= 0 then
        return true
      end
    end
  end

  if type(getVersion) == "function" then
    local ok, _, fw = pcall(getVersion)
    if ok and type(fw) == "string" then
      local fwl = string.lower(fw)
      if string.find(fwl, "simu", 1, true) ~= nil then
        return true
      end
    end
  end

  return false
end

local function drainAfterSuccess(self, cmd)
  if cmd == nil or self.isSimulator then return end
  if not self.common or type(self.common.pollReply) ~= "function" then return end

  local deadline = nowSeconds() + (self.drainAfterReplySeconds or 0)
  local pollsLeft = self.drainMaxPolls or 0
  if pollsLeft <= 0 then return end

  -- In the widget state the drain is bounded by its poll count alone -- same reasoning as
  -- the poll loop in common.lua: instructions are billed per iteration, not per second.
  local env = getEnv()
  local countsOnly = env ~= nil and type(env.isWidget) == "function" and env.isWidget() == true

  while pollsLeft > 0 and (countsOnly or nowSeconds() < deadline) do
    local ok, rcmd, _, rerr = pcall(self.common.pollReply)
    if not ok or not rcmd then
      break
    end
    if rcmd ~= cmd or rerr then
      break
    end
    pollsLeft = pollsLeft - 1
  end
end

-- A reply carries a command number and nothing that says which request it answers, so a reply
-- still on its way answers the next request with the same command. telemetry/crsf.c buffers a
-- request that arrives while a reply is going out and answers it afterwards, so a resend that
-- crosses a slow reply is answered twice. Whenever a sent request may still be answered, its
-- command stays quiet for one reply window: the transport drops what arrives while nothing with
-- that command is out (common.lua, mspRxReq ~= mspLastReq), and other commands are not affected.
-- The window is capped: everything behind a waiting message waits with it, and a long timeout is
-- a board that takes long to answer once, not a reply that stays on the way that long.
local MAX_QUIET_SECONDS = DEFAULT_TIMEOUT_SECONDS

local function keepCommandQuiet(self, msg, now)
  now = now or nowSeconds()
  local quiet = self.quietUntil or {}
  for command, untilAt in pairs(quiet) do
    if now >= untilAt then quiet[command] = nil end
  end
  quiet[msg.command] = now + math.min(tonumber(msg.timeout) or self.timeout, MAX_QUIET_SECONDS)
  self.quietUntil = quiet
  self.logf("debug", "cmd=%s kept quiet for its reply window, attempts=%d",
    tostring(msg.command), self.retryCount)
end

-- The second half of dropping the current message: once it is owed it is current no more. A call stopped in between
-- leaves it in both places, and whatever drops, clears or tells next comes through here first, so it is not told twice.
local function finishDrop(self)
  local owed, current = self.queue.owed, self.currentMessage
  for i = 1, current and owed and #owed or 0 do
    if owed[i].msg == current then
      if self.retryCount > 0 then keepCommandQuiet(self, current) end
      self.currentMessage = nil
      self.currentMessageStartTime = nil
      self.lastTimeCommandSent = nil
      self.retryCount = 0
      return
    end
  end
end

function Queue.new(common, opts)
  local self = setmetatable({}, Queue)
  opts = opts or {}

  self.common = common
  self.log = opts.log or function() end
  -- Beside `log`, and injected for the same reason it is: this file loads no log module.
  -- `logf` formats on the far side of the level gate, `wanted` answers whether building an
  -- argument is worth it at all, and `hex` renders a payload. All three no-op when absent, so a
  -- caller that constructs a queue without them behaves exactly as before.
  self.logf = opts.logf or function() end
  self.wanted = opts.wanted or function() return false end
  self.hex = opts.hex or function() return "-" end
  -- Both from tasks/msp/runtime.lua, which knows the link: the table of the link as it is now, noted on
  -- every message, and whether anything may be processed in this call. Absent, nothing is asked.
  self.linkNow = opts.linkNow
  self.mayProcess = opts.mayProcess
  -- Likewise: the link a message is meant for, asked as it is added, and whether the flight controller on
  -- the link now is the one of that link (true, false, or nil while it has not said who it is). `askFirst`
  -- is the client whose reads find that out.
  self.linkFor = opts.linkFor
  self.notePageRead = opts.notePageRead
  self.notePageFailure = opts.notePageFailure
  self.noteUnanswered = opts.noteUnanswered
  self.meantFor = opts.meantFor
  self.askFirst = opts.askFirst
  self.isSimulator = opts.isSimulator == true

  self.queue = newQueue()
  self.currentMessage = nil
  self.currentMessageStartTime = nil
  self.lastTimeCommandSent = nil

  -- Writes dropped or given up so far: they are out of the queue and did not arrive, as far as it knows.
  self.writesLost = 0

  self.retryCount = 0
  -- Replies handed to a processReply so far, from the board, the cache or the simulator alike. A host that keeps
  -- other heavy work out of the call that takes one compares it before and after its turns (Runtime.passNews).
  self.answersTaken = 0
  self.errorReplySeen = false
  self.maxRetries = tonumber(opts.maxRetries) or 3
  self.timeout = tonumber(opts.timeout) or DEFAULT_TIMEOUT_SECONDS
  self.retryBackoff = tonumber(opts.retryBackoff) or DEFAULT_RETRY_BACKOFF_SECONDS
  self.commandInterval = tonumber(opts.commandInterval) or DEFAULT_COMMAND_INTERVAL_SECONDS
  self.interMessageDelay = tonumber(opts.interMessageDelay) or 0
  -- Off until setResendOnBreak(true): see there.
  self.resendOnBreak = false
  self.rxBreaksSeen = nil

  self.drainAfterReplySeconds = tonumber(opts.drainAfterReplySeconds) or DEFAULT_DRAIN_AFTER_REPLY_SECONDS
  self.drainMaxPolls = tonumber(opts.drainMaxPolls) or DEFAULT_DRAIN_MAX_POLLS
  self._nextMessageAt = 0
  self._simDetectDone = opts.isSimulator == true
  self._simDetected = opts.isSimulator == true

  -- The owner a message is filed under when its caller does not name one, so that everything
  -- already queueing against this object keeps working untouched.
  self.defaultClient = opts.client or "default"

  return self
end

-- With this on, a reply that broke off (common.rxBreaks moved) is asked for again on the next
-- pass instead of after the retry window. That is safe only where the flight controller answers
-- a request that replaces a reply in progress with a reply of its own from the start: firmware
-- with MSP API 12.10 or later. Older firmware sends the rest of the replaced reply without its
-- START frame, which is discarded, so the early request would only spend an attempt. Over CRSF
-- the request waits in the flight controller until the broken reply has gone out either way.
-- The resend counts as an attempt, so a link that keeps breaking still ends in max_retries.
function Queue:setResendOnBreak(enabled)
  self.resendOnBreak = enabled == true
end

function Queue:isProcessed()
  return self.currentMessage == nil and qcount(self.queue) == 0
end

--- `inFront`: before all that waits, for a message that belongs to the answer being handled right now.
function Queue:add(message, inFront)
  if message == nil then
    return self
  end
  -- A read whose answer is still valid is served without a round-trip. The reply is NOT
  -- delivered here: processQueue hands it over on a later tick, exactly where a reply off the
  -- wire is handed over, so the order and the timing a page sees do not change. Delivering it
  -- from inside add() would run processReply while the caller is still setting the page up --
  -- and every multi-read page nests its next read inside that callback.
  -- Not between a loss of the link and the end of its cleanup, which empties the cache (`cleaned`): until then
  -- it holds the answers from before, and this message is still there once the link is back.
  -- Verification reads set `fresh` because their answer must come from the flight controller itself.
  local link = self.linkNow and self.linkNow() or nil
  message.__cachedReadId = nil
  if message.command and not message.fresh and not isWriteMessage(message) and (link == nil or link.cleaned) then
    local cache = getCache()
    local buf = cache and cache.get(message.command) or nil
    if buf then
      message.__cachedBuf = buf
      message.__cachedReadId = link and link.id or nil
    end
  end
  -- Every message records who queued it. The queue is a single FIFO because the transmit side
  -- is one slot, not because the work in it is related: the runtime's own housekeeping reads,
  -- the page on screen and any diagnostics page share it. Until now nothing in a message said
  -- which of them it belonged to, so the queue could not drop one caller's work without
  -- dropping everybody's.
  -- It is only filled in when the caller left it empty, so a caller that already tags its
  -- messages keeps its own value.
  message.client = message.client or self.defaultClient
  message.__queuedOn = link
  message.__for = self.linkFor and self.linkFor(message) or nil
  if inFront then finishTake(self) end
  local q = self.queue
  if inFront and qcount(q) > 0 then
    q.data[q.first - 1] = message -- the slot first: until `first` is moved it is no part of the queue
    q.first = q.first - 1
  else
    qpush(q, message)
  end
  self.logf("trace", "queued cmd=%s rw=%s client=%s from=%s depth=%d",
    tostring(message.command),
    isWriteMessage(message) and "W" or "R",
    tostring(message.client),
    message.__cachedBuf and "cache" or "wire",
    qcount(self.queue))
  return self
end

--- Drop queued work and report it to whoever queued it.
--
-- With no argument everything goes, exactly as before: an unsupported API version or an arm event
-- invalidate every request in flight whoever it belongs to. For a lost link see dropBefore below.
--
-- With a client id only that client's messages go and the rest keep their place in the FIFO.
-- That is what lets one caller give up, or go away, without taking work with it that belongs to
-- a caller which had nothing to do with the failure.
--
-- opts.keepWrites leaves that client's writes where they are and drops only its reads. A read is
-- wanted because something is on screen to show it, so it stops being wanted the moment that
-- something is gone; a write is a change the pilot asked the flight controller to make, and it
-- stays wanted whether or not anybody is still looking. Dropping one silently would report a
-- save that never left the radio.

-- Tells whoever queued a dropped message. One is struck off once its handler has come through: a pass stopped in
-- between is gone on with by the next processQueue, and one stopped in a handler or right behind it calls that
-- handler once more. `calls` is counted before the call, so no stop takes it back: a handler that is stopped both
-- times is given up, or the queue would stand still for it. No handler may call processQueue. `goOn`: a stop in a
-- handler is not raised on, the others are told at once and that one by the next processQueue.
local function tellOwed(self, goOn)
  finishDrop(self)
  local owed = self.queue.owed
  local at = 1
  while owed and owed[at] do
    local entry = owed[at]
    local msg, calls = entry.msg, entry.calls or 0
    local again = false
    if calls < 2 and type(msg.errorHandler) == "function" then
      entry.calls = calls + 1
      local ok, err = pcall(msg.errorHandler, msg, entry.reason)
      again = not ok and calls == 0 and isCpuLimitError(err)
      if again and not goOn then error(err, 0) end
    end
    if again then at = at + 1 else table.remove(owed, at) end
  end
  if at == 1 then self.queue.owed = nil end
end

--- Drop every message `keep` does not answer true for, and then tell whoever queued them, in order.
local function drop(self, keep, reason, whole)
  finishTake(self)
  finishDrop(self)
  local dropped, owed = {}, {}
  for i = 1, #(self.queue.owed or EMPTY_PAYLOAD) do owed[i] = self.queue.owed[i] end
  local current = self.currentMessage
  if current and keep(current) then current = nil end
  dropped[1] = current
  local kept = newQueue(owed)
  for i = self.queue.first, self.queue.last do
    local msg = self.queue.data[i]
    if msg and keep(msg) then qpush(kept, msg) elseif msg then dropped[#dropped + 1] = msg end
  end
  local lost, now = 0, self.linkNow and self.linkNow() or nil
  for i = 1, #dropped do
    owed[#owed + 1] = { msg = dropped[i], reason = reason }
    -- One meant for another flight controller than the one that answers now is nothing its pilot has to mend. Where either
    -- of the two gave no id, it can be the very same.
    local meant = dropped[i].__for
    local other = reason == "withheld" and meant and meant.id ~= nil and now and now.id ~= nil
    if isWriteMessage(dropped[i]) and not other then lost = lost + 1 end
  end
  -- One assignment, with the old queue untouched until then.
  self.queue = kept
  self.writesLost = self.writesLost + lost
  finishDrop(self)
  if whole then self._nextMessageAt = 0 end
  -- The chunks of an abandoned message go with it, or the next message would send what is left of them.
  if whole or current then
    if self.common and self.common.clearTxBuf then self.common.clearTxBuf() end
    if self.common and self.common.clearRxBuf then self.common.clearRxBuf() end
  end
  return dropped
end

function Queue:dropUnless(keep, reason)
  local dropped = drop(self, keep, reason, true)
  if #dropped > 0 then
    self.logf("warn", "dropped %d (%s), kept %d, first cmd=%s client=%s", #dropped, reason, qcount(self.queue),
      tostring(dropped[1].command), tostring(dropped[1].client))
  end
  tellOwed(self)
end

function Queue:clear(clientId, opts)
  local keepWrites = type(opts) == "table" and opts.keepWrites == true
  -- What was in flight and what was queued when the clear arrived, said BEFORE anything is
  -- dropped. Read afterwards this is the difference between "the board never answered" and
  -- "something else took the request away" -- and those two look identical from a page, which
  -- is how a Save that was destroyed by a queue-wide clear once read as a Save that failed.
  local depthBefore = qcount(self.queue)
  local inFlight = self.currentMessage and self.currentMessage.command or nil
  local dropped = drop(self, function(msg)
    return clientId ~= nil and (msg.client ~= clientId or keepWrites and isWriteMessage(msg))
  end, "cleared", clientId == nil)

  -- warn, not debug: a clear is never routine from the point of view of whatever was queued.
  -- Every one of those handlers is somebody being told their request will not be answered.
  --
  -- Only when there was something to tell. tasks/msp/runtime.lua clears the queue on EVERY
  -- tick while the model is armed, as the gate that keeps configuration traffic off the link
  -- in flight, and that queue is empty on all but the first of those ticks. A line for each
  -- of them is formatted at every debug level -- warn ranks above info, so lib/log.lua builds
  -- the string and files it in the ring even at "off" -- and it lands in the widget's
  -- foreground pass at the logic-tick rate for the whole flight. An empty clear abandons
  -- nobody, so it has nothing to say.
  if depthBefore > 0 or inFlight ~= nil then
    self.logf("warn", "queue cleared client=%s keepWrites=%s inflight=%s depth=%d->%d dropped=%d",
      clientId == nil and "ALL" or tostring(clientId), tostring(keepWrites),
      inFlight and tostring(inFlight) or "-", depthBefore, qcount(self.queue), #dropped)
  end
  -- Whoever clears goes on where a handler is stopped. Stopped between two of them, the rest is told as soon as
  -- processQueue is reached again, which can wait for the link or for the model to be disarmed.
  pcall(tellOwed, self, true)
end

--- Drop what was queued before `link` became the link.
--
-- For a lost link. Work that was queued since stays: the handlers told here, and a page the lost link
-- closes, queue what the flight controller still needs when it comes back. That makes it repeatable,
-- which a call stopped part-way needs: the second one takes nothing the first one caused.
function Queue:dropBefore(link)
  self:dropUnless(function(msg) return msg.__queuedOn == link end, "cleared")
end

-- The slot to take the next message from, nil for none in this call.
--
-- A message goes to the flight controller it is meant for and to no other. While the one on the link has not
-- said who it is, one from before waits at the head and everything behind it waits too, so the order
-- stays; only the reads that ask who it is are taken from behind it. When it is another one, or will not
-- say, all from before that are queued at that moment are given up together. That holds for
-- reads as well: a page that read another one's values would save them to its own later.
local function nextSlot(self)
  local q = self.queue
  local head = q.data[q.first]
  if not head or not self.meantFor then return q.first end
  local fits = self.meantFor(head.__for)
  if fits == true then return q.first end
  if fits == nil then
    for i = q.first + 1, q.last do
      if q.data[i] and q.data[i].client == self.askFirst then return i end
    end
    return nil
  end
  self:dropUnless(function(msg) return self.meantFor(msg.__for) ~= false end, "withheld")
  return nil
end

--- Is this message still to be sent, answered or told of? One whose handler was stopped each time it was called is not.
function Queue:holds(msg)
  if self.currentMessage == msg then return true end
  local q = self.queue
  for i = q.first, q.last do
    if q.data[i] == msg then return true end
  end
  for _, entry in ipairs(q.owed or EMPTY_PAYLOAD) do
    if entry.msg == msg then return true end
  end
  return false
end

--- Is there a write that is still to be sent or answered?
function Queue:holdsWrite()
  if isWriteMessage(self.currentMessage) then return true end
  local q = self.queue
  for i = q.first, q.last do
    if isWriteMessage(q.data[i]) then return true end
  end
  return false
end

--- Is the queue held by a message that waits for the flight controller to say who it is? For the reads that
-- ask: they otherwise wait for an idle queue, which it will not be before they are answered.
function Queue:waitsForId()
  local head = self.queue.data[self.queue.first]
  return self.currentMessage == nil and head ~= nil and self.meantFor ~= nil and self.meantFor(head.__for) == nil
end

--- Drop one message, named by the client that queued it and the id it was given.
--
-- Clearing by client is the right tool when a caller goes away; it is the wrong one when a
-- caller is still there and has changed its mind about a single request -- a page that has
-- moved on from the read it started, for instance. Both arguments are required, so one client
-- cannot cancel another's work by guessing an id.
--
-- Returns true when something was dropped. A message already being transmitted is abandoned
-- like any other, and its chunks go with it, or the next message would send what is left of
-- them.
function Queue:cancel(clientId, requestId)
  if clientId == nil or requestId == nil then
    return false
  end

  finishTake(self)
  finishDrop(self)
  local handler = nil
  local found = false

  local current = self.currentMessage
  if current and current.client == clientId and current.requestId == requestId then
    found = true
    if type(current.errorHandler) == "function" then
      handler = current.errorHandler
    end
    if self.retryCount > 0 then keepCommandQuiet(self, current) end
    self.currentMessage = nil
    self.currentMessageStartTime = nil
    self.lastTimeCommandSent = nil
    self.retryCount = 0
    if self.common and self.common.clearTxBuf then
      self.common.clearTxBuf()
    end
    if self.common and self.common.clearRxBuf then
      self.common.clearRxBuf()
    end
  end

  local kept = newQueue(self.queue.owed)
  while qcount(self.queue) > 0 do
    local msg = qpop(self.queue)
    if msg then
      if msg.client == clientId and msg.requestId == requestId then
        found = true
        if type(msg.errorHandler) == "function" then
          handler = msg.errorHandler
        end
      else
        qpush(kept, msg)
      end
    end
  end
  qreset(self.queue)
  self.queue = kept

  if handler then
    pcall(handler, nil, "cancelled")
  end
  return found
end

-- A message's `sendIf` (see the send below): true lets it go on, anything else withholds it.
-- Record which board was identified when a page read was delivered. A cached reply
-- carries the identity from the time it was queued, before a later UID can arrive.
local function notePageRead(self, msg, cached)
  if not self.notePageRead or msg.__pageVisit == nil or isWriteMessage(msg) then return end
  local id = msg.__cachedReadId
  if not cached then
    local link = self.linkNow and self.linkNow() or nil
    id = link and link.id or nil
  end
  self.notePageRead(msg, id)
end

local function sendAllowed(msg)
  local okIf, allowed = pcall(msg.sendIf, msg)
  if not okIf and isCpuLimitError(allowed) then error(allowed, 0) end
  return okIf and allowed == true, (not okIf) and allowed or nil
end

-- Give a withheld message up as an abandoned one is given up: nothing of it may go out after
-- this, so its buffered bytes go with it, and the next message waits its usual delay. The handler
-- runs before the message is released, as at the give-up after the retries: an instruction-limit
-- stop raised in it leaves the message current, and the next pass comes back here (the mark below)
-- and calls it again, without asking sendIf and without sending.
local function withhold(self, msg, now, err)
  if not msg.__withheld then
    self.logf("warn", "withheld cmd=%s rw=%s client=%s attempt=%d%s",
      tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client),
      self.retryCount + 1, err and (" err=" .. tostring(err)) or "")
  end
  msg.__withheld = true
  msg.__retryCount = self.retryCount
  if self.common and self.common.clearTxBuf then
    self.common.clearTxBuf()
  end
  if self.common and self.common.clearRxBuf then
    self.common.clearRxBuf()
  end
  if type(msg.errorHandler) == "function" then
    local ok, herr = pcall(msg.errorHandler, msg, "withheld")
    if not ok then
      if isCpuLimitError(herr) then error(herr, 0) end
      self.logf("warn", "error handler raised cmd=%s client=%s reason=withheld err=%s",
        tostring(msg.command), tostring(msg.client), tostring(herr))
    end
  end
  if self.retryCount > 0 then keepCommandQuiet(self, msg, now) end
  self.currentMessage = nil
  self.currentMessageStartTime = nil
  self.lastTimeCommandSent = nil
  self.retryCount = 0
  -- Released: a caller that adds the same table again starts it afresh.
  msg.__withheld = nil
  if self.interMessageDelay > 0 then
    self._nextMessageAt = now + self.interMessageDelay
  end
end

function Queue:processQueue(now)
  now = tonumber(now) or nowSeconds()
  local simulatorMode = self.isSimulator == true
  if not simulatorMode then
    if self._simDetectDone then
      simulatorMode = self._simDetected == true
    else
      simulatorMode = detectSimulatorRuntime()
      self._simDetected = simulatorMode == true
      self._simDetectDone = true
    end
  end
  if simulatorMode and not self.isSimulator then
    self.isSimulator = true
  end
  finishTake(self)
  if self.queue.owed then tellOwed(self) end
  local idle = self:isProcessed()
  -- Asked here and not by the callers: the runtime's tick, its pump and a page that drives the queue
  -- itself all come through. Only with something to send: a look at the link can also find it gone.
  if not idle and not simulatorMode and self.mayProcess and not self.mayProcess() then return end

  if idle then
    -- Nothing is being asked, but what is still on its way has to be read and dropped now, or it
    -- is waiting in the transport when the next request with that command goes out.
    if self.quietUntil and not simulatorMode then
      local quiet = false
      for command, untilAt in pairs(self.quietUntil) do
        if now >= untilAt then self.quietUntil[command] = nil else quiet = true end
      end
      if quiet and self.common and type(self.common.pollReply) == "function" then
        pcall(self.common.pollReply)
      else
        self.quietUntil = quiet and self.quietUntil or nil
      end
    end
    return
  end

  if not self.currentMessage then
    if self.interMessageDelay > 0 and now < self._nextMessageAt then
      return
    end
    self.currentMessageStartTime = nil
    self.lastTimeCommandSent = nil
    self.retryCount = 0
    -- Kept on the queue, not on the message: a caller may add the same message table again,
    -- and what the board answered last time says nothing about this time.
    self.errorReplySeen = false
    self.writeHeld = false
    local slot = self.queue.first
    if not simulatorMode then slot = nextSlot(self) end
    if not slot then return end
    self.taking = slot
    self.currentMessage = self.queue.data[slot]
    finishTake(self)
  end

  local msg = self.currentMessage
  if not msg then return end

  -- A withheld message whose handler was stopped by the instruction limit: only the give-up is
  -- finished. Nothing of it is sent and no reply is taken for it.
  if msg.__withheld then
    withhold(self, msg, now)
    return
  end

  -- A read that add() found in the cache is completed here and never sent. Same shape as the
  -- success path below: processReply gets the buffer, the slot is released, the inter-message
  -- delay still applies. Nothing is put back in the cache -- it came from there.
  if msg.__cachedBuf then
    local buf = msg.__cachedBuf
    msg.__cachedBuf = nil
    msg.buf = buf
    msg.__retryCount = 0
    -- Said as `cache`, and never as a reply: this buffer did not go out and nothing came back
    -- for it. A trace that reported it as wire traffic would record a stale answer as a fresh
    -- one, which is the one thing a payload trace must not do.
    if self.wanted("trace") then
      self.logf("trace", "rx cmd=%s src=cache len=%s client=%s %s",
        tostring(msg.command), tostring(bufLen(buf)), tostring(msg.client), self.hex(buf))
    end
    -- A handler belongs to whoever queued the message -- often a page that has closed since --
    -- and the message is released whatever the handler does. Called bare, a raise left the
    -- message current: an answered request was sent again, a message given up was given up
    -- again on every call, and everything queued behind it waited. The same holds for the
    -- simulator and wire replies below and for the errorHandler where a message is given up.
    -- EdgeTX's instruction-limit stop is the exception: it is raised on, as before, so the message
    -- stays current and is handled again on a later pass.
    if type(msg.processReply) == "function" then
      self.answersTaken = self.answersTaken + 1
      notePageRead(self, msg, true)
      local ok, herr = pcall(msg.processReply, msg, buf)
      if not ok then
        if isCpuLimitError(herr) then error(herr, 0) end
        self.logf("warn", "reply handler raised cmd=%s rw=%s client=%s src=cache err=%s",
          tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client),
          tostring(herr))
      end
    end
    self.currentMessage = nil
    self.currentMessageStartTime = nil
    self.lastTimeCommandSent = nil
    if self.interMessageDelay > 0 then
      self._nextMessageAt = now + self.interMessageDelay
    end
    return
  end

  local retryDelay = tonumber(msg.retryBackoff) or tonumber(msg.retryDelay) or self.retryBackoff
  local timeoutSeconds = tonumber(msg.timeout) or self.timeout
  local commandInterval = tonumber(msg.commandInterval) or self.commandInterval
  local maxRetries = tonumber(msg.maxRetries) or self.maxRetries

  -- Nothing is sent in the simulator, so every message is answered here or not at all. A write
  -- that carries no simulatorResponse gets an empty reply, which is what the board answers a
  -- write with. A read without one cannot be answered: it ends through its errorHandler with
  -- "no_simulator_response", so a caller waiting for it is told, and the warn line keeps the
  -- missing fixture visible. Dropping either with no callback left the caller waiting for ever.
  if simulatorMode then
    local simBuf = msg.simulatorResponse
    if not simBuf and isWriteMessage(msg) then simBuf = {} end
    if not simBuf then
      msg.__retryCount = self.retryCount
      -- Called as the give-up path below calls it: under pcall, an instruction-limit stop raised on.
      if type(msg.errorHandler) == "function" then
        local ok, herr = pcall(msg.errorHandler, msg, "no_simulator_response")
        if not ok then
          if isCpuLimitError(herr) then error(herr, 0) end
          self.logf("warn", "error handler raised cmd=%s rw=R client=%s reason=no_simulator_response err=%s",
            tostring(msg.command), tostring(msg.client), tostring(herr))
        end
      end
      self.logf("warn", "no simulator response cmd=%s client=%s",
        tostring(msg.command), tostring(msg.client))
      self.currentMessage = nil
      self.currentMessageStartTime = nil
      self.lastTimeCommandSent = nil
      return
    end

    if not self.lastTimeCommandSent or (self.lastTimeCommandSent + retryDelay < now) then
      self.lastTimeCommandSent = now
      self.retryCount = self.retryCount + 1
      msg.__retryCount = self.retryCount
      msg.__sentAt = now -- answered at once: a save goes by how old an answer is
      msg.answeredAt = msg.answeredAt or now
      msg.buf = simBuf
      -- The third source, and it is tagged for the same reason `cache` is. This buffer is the
      -- api module's own simulatorResponse constant, or the empty reply of a write that has none:
      -- nothing was sent and no board answered. A line calling it a reply would say the transport
      -- works on a card where the transport was never used.
      if self.wanted("trace") then
        self.logf("trace", "rx cmd=%s src=sim len=%s client=%s %s",
          tostring(msg.command), tostring(bufLen(msg.buf)), tostring(msg.client),
          self.hex(msg.buf))
      end
      if type(msg.processReply) == "function" then
        self.answersTaken = self.answersTaken + 1
        notePageRead(self, msg, false)
        local ok, herr = pcall(msg.processReply, msg, msg.buf)
        if not ok then
          if isCpuLimitError(herr) then error(herr, 0) end
          self.logf("warn", "reply handler raised cmd=%s rw=%s client=%s src=sim err=%s",
            tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client),
            tostring(herr))
        end
      end
      self.currentMessage = nil
      self.currentMessageStartTime = nil
      self.lastTimeCommandSent = nil
      if self.interMessageDelay > 0 then
        self._nextMessageAt = now + self.interMessageDelay
      end
    end
    return
  end

  -- A message with `sendIf` that has started sending may still have bytes in the transmit buffer (a
  -- frame the transport did not take yet, the chunks after the first, or a send an instruction-limit
  -- stop interrupted before it was counted -- `__sendStarted` is set just before the send): they are
  -- its sends too, so the same question is asked before they are flushed. Bytes a previous message
  -- left are not this message's and do not raise its question. Only then: a message whose bytes are
  -- all out is waiting for its answer, and that answer -- or its completion on silence -- is still
  -- taken, since nothing more would be sent.
  if msg.sendIf ~= nil and (self.retryCount > 0 or msg.__sendStarted == true) and self.common
    and type(self.common.txPending) == "function" and self.common.txPending() then
    local allowed, err = sendAllowed(msg)
    if not allowed then
      withhold(self, msg, now, err)
      return
    end
  end

  -- Flush any pending TX fragments before checking for replies.
  if self.common and type(self.common.processTxQ) == "function" then
    self.common.processTxQ()
  end

  local pollOk, cmd, buf, err
  if self.common and type(self.common.pollReply) == "function" then
    pollOk, cmd, buf, err = pcall(self.common.pollReply)
  else
    pollOk = true
  end

  -- A poll that raised counts as a poll that brought no reply. Returning here instead kept the
  -- message out of the retry and give-up logic below for as long as the transport kept raising:
  -- nothing was sent again, its errorHandler never ran and the queue behind it never moved.
  -- On a failed pcall the second value is the error, so it is said here and then dropped.
  -- A write already handed to the transport is the exception: the raise says nothing about
  -- whether the board received and stored it, so it is held -- not sent again, but its current
  -- reply window is waited out. A reply in that window completes it as usual; otherwise it is
  -- given up below, on the path a message takes when its retries run out, and the queue moves
  -- on. A write that completes on silence (completeAfterAttempt, the reboot) is not held: it is
  -- meant to go out more than once, so it keeps the retries a silent board gives it.
  if not pollOk then
    self.logf("warn", "poll error cmd=%s rw=%s client=%s err=%s", tostring(msg.command),
      isWriteMessage(msg) and "W" or "R", tostring(msg.client), tostring(cmd))
    cmd, buf, err = nil, nil, nil
    if self.retryCount > 0 and isWriteMessage(msg) and not msg.completeAfterAttempt then
      self.writeHeld = true
    end
  end

  -- Nothing of this message is out yet, so whatever arrived answers something earlier.
  if cmd and self.retryCount == 0 then
    if self.wanted("trace") then
      self.logf("trace", "rx cmd=%s dropped, client=%s has not sent yet", tostring(cmd), tostring(msg.client))
    end
    cmd, buf, err = nil, nil, nil
  end

  if cmd then
    self.lastTimeCommandSent = nil
  end

  -- An error reply is still retried, not taken as final: the firmware answers some reads with
  -- one while it fetches the data (MSP_ESC_PARAMETERS until the ESC has delivered its
  -- parameters), and a later attempt gets the answer. It is remembered so that a message given
  -- up after its retries says the board refused it, not that the board never answered.
  if cmd == msg.command and err then
    self.errorReplySeen = true
    msg.__errorReplies = (msg.__errorReplies or 0) + 1
  end

  if cmd == msg.command and err and msg.retryOnErrorReply == true then
    self.lastTimeCommandSent = now
    return
  end

  -- completeAfterAttempt says the message completes on SILENCE once it has been sent that many
  -- times. The two fields above cannot express it: both require an error reply to have arrived,
  -- and a command whose whole effect is that the board stops answering never sends one. This
  -- replaces the hardcoded `msg.command == 68` that stood here, which put one caller's protocol
  -- knowledge -- the reboot -- inside the generic success test, and pinned it to a fixed retry
  -- count that has no relation to the transport's own maxRetries.
  local success = (cmd == msg.command and not err)
    or (cmd == msg.command and err and msg.completeOnErrorReplyAttempt and self.retryCount >= msg.completeOnErrorReplyAttempt)
    or (msg.completeAfterAttempt and msg.__sentAt and self.retryCount >= msg.completeAfterAttempt)

  if success then
    -- A message can complete with bytes of a later attempt still buffered (the reboot completes on
    -- its sends, not on what the transport took); the next message's flush sends them, as it always
    -- has -- a repeat of a frame that already went out. A message that asks for it
    -- (`dropLeftoverOnComplete`: a send that must not go out later than its own sendIf check) has
    -- them dropped here instead, and `__dropped` tells its handler: the answer may be that to an older request.
    if msg.dropLeftoverOnComplete == true and self.common and type(self.common.txPending) == "function"
      and self.common.txPending() and self.common.clearTxBuf then
      msg.__dropped = true
      self.common.clearTxBuf()
    end
    msg.answeredAt = msg.answeredAt or now -- the first answer, and before `buf`, which says that one came
    msg.buf = buf
    -- `src=wire` is the counterpart of the `src=cache` line above, and the pair is the point:
    -- read on its own, neither says whether the bytes came off the transport or out of a table.
    local elapsed = msg.__sentAt and (now - msg.__sentAt) or -1
    if self.wanted("trace") then
      self.logf("trace", "rx cmd=%s src=wire len=%s client=%s attempt=%d dt=%.2f err=%s %s",
        tostring(cmd), tostring(bufLen(buf)), tostring(msg.client), self.retryCount, elapsed,
        tostring(err), self.hex(buf))
    end
    local cache = getCache()
    if cache and not isWriteMessage(msg) then
      cache.put(msg.command, buf, msg.__cacheKey)
    end
    if type(msg.processReply) == "function" then
      self.answersTaken = self.answersTaken + 1
      msg.__retryCount = self.retryCount
      -- Whether these bytes are the board's error reply, which completeOnErrorReplyAttempt lets
      -- through to processReply. The bytes alone cannot say it: an error reply carries the
      -- command's own number, and its payload can be any length, so a reader that has to tell
      -- "this firmware has no such command" from "an answer in a layout I do not know" reads it
      -- here. Every other success path completes on a reply without the error flag.
      msg.__errorReply = err and true or false
      notePageRead(self, msg, false)
      local ok, herr = pcall(msg.processReply, msg, msg.buf)
      if not ok then
        if isCpuLimitError(herr) then error(herr, 0) end
        self.logf("warn", "reply handler raised cmd=%s rw=%s client=%s src=wire err=%s",
          tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client),
          tostring(herr))
      end
    end
    if not simulatorMode then
      drainAfterSuccess(self, msg.command)
    end
    -- Sent more than once: the other answer may still come.
    if self.retryCount > 1 then keepCommandQuiet(self, msg, now) end
    self.currentMessage = nil
    self.currentMessageStartTime = nil
    self.lastTimeCommandSent = nil
    if self.interMessageDelay > 0 then
      self._nextMessageAt = now + self.interMessageDelay
    end
    return
  end


  -- Patch: a new request (retry) goes out only once the timeout has run out, or at once on a receive break when resendOnBreak is set
  local resendNow = false
  if self.common and type(self.common.rxBreaks) == "function" then
    local breaks = self.common.rxBreaks()
    if breaks ~= self.rxBreaksSeen then
      resendNow = self.resendOnBreak and self.rxBreaksSeen ~= nil and self.retryCount > 0
      self.rxBreaksSeen = breaks
    end
  end
  local canSendByInterval = resendNow or not self.lastTimeCommandSent or (self.lastTimeCommandSent + commandInterval < now)
  local canSendByTimeout = resendNow or (self.currentMessageStartTime == nil) or ((now - self.currentMessageStartTime) >= timeoutSeconds)

  -- Only the first send waits: a resend asks for the same answer as the send before it.
  local quietUntil = self.quietUntil and self.quietUntil[msg.command]
  -- `quietOf`: a second command whose quiet time this message waits out, as that one is to follow its answer at once.
  if self.quietUntil and msg.quietOf then quietUntil = math.max(quietUntil or 0, self.quietUntil[msg.quietOf] or 0) end
  local keptQuiet = false
  if quietUntil then
    if now >= quietUntil then
      self.quietUntil[msg.command] = nil
    elseif self.retryCount == 0 then
      keptQuiet = true
      if self.wanted("trace") then
        self.logf("trace", "wait cmd=%s client=%s %.2f s for a reply still possible",
          tostring(msg.command), tostring(msg.client), quietUntil - now)
      end
    end
  end

  if canSendByInterval and canSendByTimeout and self.retryCount <= maxRetries and not self.writeHeld and not keptQuiet then
    -- A message may carry `sendIf`, asked in the same call as every send of it, the first and each
    -- retry. Anything but true withholds it: the message is given up with the reason "withheld"
    -- and nothing goes out. It exists for a request whose precondition can lapse while it waits in
    -- the queue -- a reboot that must not reach a craft that armed after it was queued -- and is
    -- absent on every other message, which this test then leaves alone.
    if msg.sendIf ~= nil then
      local allowed, err = sendAllowed(msg)
      if not allowed then
        withhold(self, msg, now, err)
        return
      end
    end
    local payload = msg.payload or EMPTY_PAYLOAD
    msg.__sendStarted = true -- from here on it may be out, whatever `__sentAt` says where the pass is stopped
    -- Counted before it is handed over. The other way round a stop in between leaves a request that goes out and is
    -- not counted: it is sent once more, and the second answer is taken for that of the next request of its command.
    local sentBefore, lastSentAt, startedAt = self.retryCount, self.lastTimeCommandSent, self.currentMessageStartTime
    self.retryCount = sentBefore + 1
    self.lastTimeCommandSent = now
    self.currentMessageStartTime = now -- restart the timeout window for every retry
    local okSend = self.common and type(self.common.sendRequest) == "function"
      and self.common.sendRequest(msg.command, payload, { write = isWriteMessage(msg) })
    if okSend then
      if isWriteMessage(msg) then
        -- The moment a mutation leaves the radio, anything held may be stale -- so the cache is
        -- dropped on the SEND and not on the acknowledgement. A write whose reply is missed is
        -- still a write the board may have stored, and hanging this on success left a page
        -- showing pre-write values after a Save that had gone out five times.
        -- Which read a write invalidates is not worked out here either: the write carries its
        -- own command number (11 against 10 for the craft name) and the pairing lives in the
        -- api/ modules. A save is rare; the whole cache goes.
        local cache = getCache()
        if cache then cache.clear() end
      elseif msg.__cacheKey == nil then
        -- The cache key as the request leaves: the reply is kept only if it still holds then.
        local cache = getCache()
        msg.__cacheKey = cache and cache.keyFor(msg.command) or false
      end
      -- When this message FIRST went out, kept apart from currentMessageStartTime, which every
      -- retry resets. The reply line reports the distance from here, so a slow answer and a
      -- fast answer to a fourth attempt do not read alike.
      msg.__sentAt = msg.__sentAt or now
      if self.wanted("trace") then
        self.logf("trace", "tx cmd=%s rw=%s client=%s attempt=%d/%d len=%s %s",
          tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client),
          self.retryCount, maxRetries + 1, tostring(bufLen(payload)), self.hex(payload))
      elseif self.retryCount > 1 then
        -- Every request and every reply is TRACE: at DEBUG they were most of a log. A request
        -- that is being sent AGAIN is the exception -- a retry is the start of a failure, and
        -- DEBUG is where the steps towards one are kept.
        self.logf("debug", "tx cmd=%s rw=%s client=%s attempt=%d/%d len=%s",
          tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client),
          self.retryCount, maxRetries + 1, tostring(bufLen(payload)))
      end

      if self.common and type(self.common.processTxQ) == "function" then
        self.common.processTxQ()
      end
    else
      self.retryCount, self.lastTimeCommandSent, self.currentMessageStartTime = sentBefore, lastSentAt, startedAt
      if sentBefore == 0 then msg.__sendStarted = nil end
    end
  end

  -- Only give up after all retries have been versucht
  -- ... and not before the last of them has had a reply window of its own. Without the second
  -- condition the final attempt is transmitted and declared failed inside the same processQueue
  -- call: the send block above raises retryCount past maxRetries, this test sees the new value
  -- immediately, and the message is abandoned before the flight controller could physically have
  -- answered. So the last retry is not a retry -- it is a send whose reply is never waited for,
  -- and a link that answers slowly loses the one attempt that would have succeeded.
  if (self.retryCount > maxRetries or self.writeHeld)
    and (self.currentMessageStartTime == nil
         or (now - self.currentMessageStartTime) > timeoutSeconds) then
    msg.__retryCount = self.retryCount
    -- The one place a message is given up after its retries, so its reason is decided here:
    -- "refused" when the board answered this command with an error reply on any attempt,
    -- "max_retries" when no attempt was answered at all. A write held after a raising poll
    -- (writeHeld, above) is given up here as well once its reply window has passed, with the
    -- same two reasons.
    local reason = self.errorReplySeen and "refused" or "max_retries"
    -- Not after a message that is sent only once: a single lost frame does not put the board in doubt.
    if reason == "max_retries" and self.retryCount > 1 and self.noteUnanswered then self.noteUnanswered(msg) end
    if self.notePageFailure and not isWriteMessage(msg) then self.notePageFailure(msg) end
    -- No answer in the window does not mean no answer.
    if self.retryCount > 0 then keepCommandQuiet(self, msg, now) end
    if type(msg.errorHandler) == "function" then
      local ok, herr = pcall(msg.errorHandler, msg, reason)
      if not ok then
        if isCpuLimitError(herr) then error(herr, 0) end
        self.logf("warn", "error handler raised cmd=%s rw=%s client=%s reason=%s err=%s",
          tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client), reason,
          tostring(herr))
      end
    end
    self.logf("warn", "%s cmd=%s rw=%s client=%s attempts=%d%s",
      reason == "refused" and "refused" or "max retries",
      tostring(msg.command), isWriteMessage(msg) and "W" or "R", tostring(msg.client), self.retryCount,
      self.writeHeld and " (write held after a poll error)" or "")
    -- Only the message that ran out of retries is given up. Clearing the whole queue here ran
    -- the errorHandler of every other message waiting -- and this one's a second time, since it
    -- has just been called above -- so a single unanswered command took down work belonging to
    -- callers that had nothing to do with it. The transmit buffer is still cleared, because the
    -- chunks of a message being abandoned must not be left for the next.
    -- Not where its answer had come and only the handling was stopped, nor where its owner reads the value back.
    if isWriteMessage(msg) and msg.buf == nil and not msg.readBack then self.writesLost = self.writesLost + 1 end
    self.currentMessage = nil
    self.currentMessageStartTime = nil
    self.lastTimeCommandSent = nil
    if self.common and self.common.clearTxBuf then
      self.common.clearTxBuf()
    end
    if self.common and self.common.clearRxBuf then
      self.common.clearRxBuf()
    end
    if self.interMessageDelay > 0 then
      self._nextMessageAt = now + self.interMessageDelay
    end
    return
  end
end

return Queue
