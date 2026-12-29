-- One load, decode or dispatch per call. Replies never run a continuation or build UI.
local M = {}
local ROOT = _G.rfsuite.paths.core .. "/tasks/msp/api/"
-- Every reply here comes from the flight controller, so the sample reply an API module carries
-- for offline use is dropped from the instance this page loads for itself. telemetry_config's
-- write builder starts from its sample, so that one keeps it.
local KEEP_SAMPLE = { telemetry_config = true }
-- How often the handling of one answer is begun. A handler that is stopped each time must not hold the wizard for ever.
local MAX_CALLS = 3
-- Queue timeouts are seconds; a lost override reply must leave room for the next refresh.
local OVERRIDE_TIMEOUT = 0.3
-- A pass can be stopped between any two stores. `first` goes behind the list, so a full list is never begun again.
local function empty(b)
  b.jobs = {}
  b.first = 1
end
function M.new(runtime, allowed, failed, again)
  local b = { apis = {}, jobs = {}, first = 1, generation = 0 }
  function b:load(name)
    local api = assert(loadScript(ROOT .. name .. ".lua", "t"))()
    if not KEEP_SAMPLE[name] then api.simulatorResponse = nil end
    self.apis[name] = api
    return api
  end
  function b:add(job)
    -- The controller does not tick an idle bus. Drop consumed batches before
    -- enqueueing again so a long polling visit cannot retain every old reply.
    if self:idle() then empty(self) end
    self.jobs[#self.jobs + 1] = job
  end
  -- Adds a job a handler may ask for a second time.
  function b:once(job)
    for i = self.first, #self.jobs do if self.jobs[i] == job then return end end
    self:add(job)
  end
  function b:urgent(job)
    if self:idle() or self.first > #self.jobs + 1 then empty(self) end
    table.insert(self.jobs, self.first, job)
  end
  function b:idle() return not self.pending and not self.failure and not self.cancelling and self.first > #self.jobs end
  function b:readOnly()
    if self.pending and self.pending.job.write then return false end
    if #self.jobs-self.first > 4 then return false end
    for i=self.first,#self.jobs do
      local j=self.jobs[i]
      if j.write or j.run or j.expand then return false end
    end
    return true
  end
  function b:queue() local s = runtime.getState(); return s and s.queue end
  function b:dropOverrides()
    local jobs = {}
    for i = self.first, #self.jobs do if not self.jobs[i].override then jobs[#jobs + 1] = self.jobs[i] end end
    self.jobs, self.first = jobs, 1
    if self.pending and self.pending.job.override then self.pending = nil end
    -- The queue holds an override of this visit only after one was handed to it; clearing an empty
    -- client still logs the clear when another client's request is in flight, on every card change.
    if not self.overridesQueued then return end
    local q = self:queue()
    if q then
      -- The bytes of a value the radio has not taken go first: a pass stopped inside the clear would leave them to the next request.
      local current, common = q.currentMessage, q.common
      if current and current.client == "helicopter-overrides" and common and common.clearTxBuf then common.clearTxBuf() end
      q:clear("helicopter-overrides")
    end
    self.overridesQueued = false
  end
  -- One value of a motor test. It goes past the list of jobs and waits only for what the queue holds already: a value that waits for a
  -- slow answer to each of the jobs would come after the flight controller has let the motor go. `goes` is asked as the value leaves,
  -- `settled` is told how it ended. Nothing repeats it, the next value takes its place.
  function b:motorValue(data, goes, settled)
    local q = self:queue()
    if not q then return end
    local api = self.apis.motor_override or self:load("motor_override")
    self.wrote, self.overridesQueued = true, true
    local message
    message = { command = api.writeCommand, payload = api.buildWritePayload(data), isWrite = true, client = "helicopter-overrides",
      ofPage = true, timeout = OVERRIDE_TIMEOUT, maxRetries = 0, sendIf = goes,
      processReply = function() self.heardAt = getTime(); settled(message) end,
      errorHandler = function(_, reason) settled(message, reason) end }
    return message, q
  end
  function b:dropApi(name)
    local keep={}
    for i=self.first,#self.jobs do if self.jobs[i].api~=name then keep[#keep+1]=self.jobs[i] end end
    self.jobs,self.first=keep,1
    if self.pending and self.pending.job.api==name then self.pending=nil end
  end
  -- Drops what is waiting. The answer that is being handled stays.
  function b:restart() empty(self) end
  function b:cancel()
    -- Noted until it is through: half of it would leave an answer nobody takes any more, or a list that goes on without it.
    self.cancelling = true
    self.generation = self.generation + 1
    self.pending = nil; empty(self)
    local q = self:queue()
    if q then q:clear("helicopter-setup") end
    self.cancelling = nil
  end
  -- The instruction limit can stop a pass at any place in here, and the next one goes on with what stands. So what is owed is
  -- noted before it is begun and struck off once it is done: a request until the queue has it, an answer until it has been
  -- handled, a failure (`failure`, set by the controller's fail) until all of it is through. What was cut off is done again.
  --
  -- Takes a job off the list, once: it is known by itself, as an urgent one may have come in front of it. A job made by an
  -- expanding one says with `at` how far that one is.
  local function strike(self, container, job)
    if container ~= job then
      if container.current == job then container.at = job.at; container.current = nil end
      return
    end
    for i = self.first, #self.jobs do
      if self.jobs[i] == container then
        if i == self.first then self.first = i + 1 else table.remove(self.jobs, i) end
        return
      end
    end
  end
  -- Hands a request to the queue. `cut`: a pass was stopped in here, and the queue may have the request already, or have
  -- answered it since.
  local function hand(self, p, q, cut)
    strike(self, p.container, p.job)
    if not cut or not p.done and not q:holds(p.message) then q:add(p.message) end
    p.queued = true
  end
  function b:tick()
    if not allowed() then return end
    if self.cancelling then self:cancel() end
    if self.failure then
      if again then again(self.failure[1], "failure") end
      failed(self.failure[1], self.failure[2]); return
    end
    local p = self.pending
    if p then
      if not p.queued then
        local q = self:queue()
        if again then again(p.job.api, "request") end
        if q then hand(self, p, q, true) end
        return
      end
      if not p.done then return end
      -- What is asked for again anyway, and counted, is not handled twice.
      if p.job.passing then self.pending = nil end
      p.calls = (p.calls or 0) + 1
      if again and p.calls > 1 then again(p.job.api, "answer") end
      if p.calls > MAX_CALLS then failed(p.job.api, "cancelled"); return end
      local result = p.buf
      if not p.error and p.api.parse and (not p.job.write or p.job.decode) then
        result = p.api.parse(p.buf)
        if result == nil then p.error = "decode" end
      end
      if not p.error and p.job.api == "status" and type(p.buf) == "table" and #p.buf < 30 then p.error = "short status" end
      if p.error and not p.job.optional and not p.job.override then
        empty(self)
        failed(p.job.api, p.error)
      elseif p.job.after then
        p.job.after(result, p.error, p.readIdentity)
      end
      -- Last. A handler that gave everything up has taken the request away already.
      if self.pending == p then self.pending = nil end
      return
    end
    local j = self.jobs[self.first]
    if not j then empty(self); return end
    local container = j
    if j.expand then
      local generation=self.generation
      if not j.current then j.current = j.expand(j.at) end
      if self.generation~=generation then return end
      j = j.current
      if not j then self.first = self.first + 1; return end
    end
    if j.run then
      strike(self, container, j)
      j.run()
      return
    end
    local api = self.apis[j.api]
    if not api then
      self:load(j.api)
      return
    end
    local q = self:queue()
    if not q then return end
    local payload = j.payload
    if type(payload) == "function" then payload = payload() end
    if j.write and not payload then
      local data, generation = j.data, self.generation
      if type(data) == "function" then data = data() end
      if self.generation ~= generation then return end
      if data == false then strike(self, container, j); return end
      payload = api.buildWritePayload(data)
      if not payload then empty(self); failed(j.api, "payload"); return end
    end
    local generation = self.generation
    p = { job = j, api = api, container = container }
    -- From here on the flight controller may hold something of this visit.
    if j.write then self.wrote = true end
    if j.override then self.overridesQueued = true end
    p.message = {
      command = j.write and api.writeCommand or api.command,
      payload = payload or {}, isWrite = j.write == true,
      client = j.override and "helicopter-overrides" or "helicopter-setup",
      ofPage = true,
      -- Not repeated unless a job asks for it: the queue matches a reply by its command alone, so a
      -- late reply to a repeated request could be taken for a later record, profile or status.
      timeout = j.override and OVERRIDE_TIMEOUT or j.timeout or 2, maxRetries = j.override and 0 or j.maxRetries or 0,
      retryOnErrorReply = j.retryOnErrorReply, sendIf = j.sendIf,
      -- The first word counts: the queue may call again where a pass was stopped behind it.
      processReply = function(message, buf)
        self.heardAt = getTime() -- the flight controller answers: a motor test asks for it
        if self.generation == generation and not p.done then
          if j.api == "telemetry_config" and not j.write then p.readIdentity = api.captureReadIdentity(message, runtime) end
          -- A copy: this is the transport's receive buffer, and the answer to another request can fill it before a pass handles this one.
          p.buf = type(buf) == "table" and { table.unpack(buf) } or buf
          p.done = true
        end
      end,
      errorHandler = function(_, reason)
        if self.generation == generation and not p.done then
          p.error = reason or "reply"
          p.done = true
        end
      end
    }
    self.pending = p
    hand(self, p, q)
  end
  return b
end
return M
