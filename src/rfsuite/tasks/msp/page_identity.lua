local M = {}

-- Capture the accepted read's page visit and the connection which actually
-- supplied it. This evidence is also used by operations whose wire protocol
-- cannot be represented as an EEPROM save pipeline.
function M.capturePageRead(Runtime, state, message)
  local visit, link = state.pageVisit, state.link
  if not visit or not message or message.__pageVisit ~= visit or message.__for ~= visit.link
    or not link.up or not link.cleaned or message.__pageReadId ~= link.id then return nil end
  Runtime.completePageRead(message)
  if not visit.identityTracking then
    visit.identityTracking = true
    visit.lastReadLink, visit.lastReadId, visit.readSerial = link, link.id, 1
  end
  return { visit = visit, link = link, id = link.id, client = message.client, readSerial = visit.readSerial }
end

-- The live editors already require their visit's complete parsed record
-- before offering an override. Bind its latest wire read to this link. Known by its id, the flight controller
-- that was read before a short loss is the one that is back; without an id only the link itself says so.
function M.captureLiveIdentity(Runtime, state)
  local visit, link = state.pageVisit, state.link
  if not state.queue or not visit or visit.liveReadLink == nil or visit.liveReadId ~= link.id
    or visit.lastReadLink == nil or visit.lastReadId ~= link.id
    or (link.id == nil and (visit.liveReadLink ~= link or visit.lastReadLink ~= link))
    or Runtime.pageReadNeedsRefresh() then return nil end
  return { visit = visit, link = link, id = link.id, client = state.queue.defaultClient, readSerial = visit.readSerial }
end

-- A live page can only renew its read once the complete chain has finished on one connection and with one identity. The
-- reader holds every reply against the first one's; the link it was begun on does not count, it can have been begun without any.
function M.beginLiveRecord(_, state)
  local visit = state.pageVisit
  if not visit then return end
  visit.identityTracking = true
  visit.liveReadLink, visit.liveReadId, visit.lastReadLink = nil, nil, nil
end

function M.completeLiveRecord(_, state)
  local visit, link = state.pageVisit, state.link
  if not visit or visit.lastReadLink ~= link or visit.lastReadId ~= link.id then return end
  visit.liveReadLink, visit.liveReadId = link, link.id
  if link.id ~= nil then visit.readWithoutId = false end
end

function M.pageIdentityCurrent(Runtime, state, evidence)
  return type(evidence) == "table" and evidence.visit == state.pageVisit and evidence.link == state.link
    and evidence.id == state.link.id and evidence.id == state.values.mcuId
    and _G.rfsuite.session and _G.rfsuite.session.mcu_id == evidence.id and not Runtime.pageReadNeedsRefresh()
    and state.link.up and state.link.cleaned and state.lastConnected == true
    and state.armedKnown and state.lastArmed ~= true and not state.unsupportedApi
end

-- A cleanup belongs to the admitted session even after its page has closed. Keep its writes
-- bound to the original link and board until they reach the wire.
function M.sessionIdentityCurrent(Runtime, evidence)
  local state = Runtime.getState()
  local session = _G.rfsuite and _G.rfsuite.session
  return type(evidence) == "table" and state and state.queue and state.link == evidence.link
    and state.link.up and state.link.cleaned and state.link.id == evidence.id
    and state.values and state.values.mcuId == evidence.id and session and session.mcu_id == evidence.id
    and state.lastConnected == true and state.lastArmed ~= true and not state.unsupportedApi
end

--- `inFront` as in the queue's add.
function M.queueSessionWrite(Runtime, evidence, message, inFront)
  if not M.sessionIdentityCurrent(Runtime, evidence) then return false, "read_required" end
  local original = message.sendIf
  message.forLink = evidence.link
  message.sendIf = function(msg)
    return M.sessionIdentityCurrent(Runtime, evidence) and (not original or original(msg))
  end
  Runtime.getState().queue:add(message, inFront)
  return true
end

-- Taking a live value back is owed to the board that holds it, after a lost link as well. The queue
-- keeps the message until the board on the link has said which one it is, and drops it for another.
function M.queueSessionRelease(Runtime, evidence, message)
  local state = Runtime.getState()
  if type(evidence) ~= "table" or not evidence.link or not state or not state.queue then return false, "read_required" end
  message.forLink = evidence.link
  state.queue:add(message)
  return true
end

-- A fresh UID answer is required at the admission boundary. No operation
-- belonging to an abandoned visit or a different link is admitted. A board
-- with no UID keeps the existing same-link fallback after an unanswered read.
-- `write`: a client of its own and whether the operation may go on, for one that outlives the page it was asked on.
function M.admitPageIdentity(Runtime, state, evidence, ready, refused, UidApi, write)
  if not M.pageIdentityCurrent(Runtime, state, evidence) or not state.queue then return false, "read_required" end
  if not UidApi or type(UidApi.parse) ~= "function" then return false, "identity_unavailable" end
  local current = write and write.current or function()
    return M.pageIdentityCurrent(Runtime, state, evidence) and evidence.visit.readSerial == evidence.readSerial
  end
  local function unanswered(reason)
    if current() and evidence.id == nil and (reason == "refused" or reason == "max_retries" or reason == "fc_unanswered") then
      ready()
    else
      refused(current() and "fc_unanswered" or "read_required")
    end
  end
  state.queue:add({
    command = UidApi.command, payload = {}, client = write and write.client or evidence.client, forLink = evidence.link,
    simulatorResponse = UidApi.simulatorResponse, timeout = 1.5, maxRetries = 2,
    identityAdmission = true,
    sendIf = current,
    processReply = function(_, buf)
      if not current() then refused("read_required"); return end
      local parsed = UidApi.parse(buf)
      local id = parsed and parsed.mcuId
      if id == evidence.id and id ~= nil then
        ready()
      elseif id and id ~= "" then
        if evidence.id ~= nil then
          Runtime.otherBoardAnswered(evidence.link, id)
          refused("other_board")
        else
          -- Initial identification must publish its own model settings before
          -- this page can accept a new read for the identified board.
          state.pendingUidRead = true
          state.requestBackoffUntil = nil
          refused("read_required")
        end
      else
        unanswered("fc_unanswered")
      end
    end,
    errorHandler = function(_, reason) unanswered(reason) end,
  })
  return true
end

-- The page that pressed Save is gone, and its write has come to nothing or got no answer: the notice says so when the tool
-- is opened again, as for the saves of the pipeline (tasks/msp/save_pipeline.lua), whose shared state it goes to. That one
-- is not loaded for it.
local function tellLater(reason)
  local tasks = _G.rfsuite.tasks or {}
  _G.rfsuite.tasks = tasks
  local shared = tasks.savePipeline or { pending = {}, revision = 0 }
  tasks.savePipeline = shared
  if shared.outcome or shared.run then return end
  shared.outcome = { status = "failed", result = { status = "failed", saved = false, reason = reason,
    commitSent = reason == "write_unconfirmed" or nil } }
  shared.revision = (shared.revision or 0) + 1
end

-- Preserve the protocol-specific message, retry policy and reply callbacks
-- while withholding its first write until the page's fresh UID admission.
-- What was pressed is carried out also where the tool is closed before the answer: from then on the page is not asked
-- any more, only whether the same flight controller is on the same link. The page's requests are dropped with it, so
-- the question and the write are not filed under its client.
function M.queueVerifiedPageWrite(Runtime, state, evidence, message, ownsRecord, UidApi)
  if type(message) ~= "table" or type(ownsRecord) ~= "function" or not ownsRecord() then
    return false, "read_required"
  end
  local reply, failed = message.processReply, message.errorHandler
  local client = "page-save"
  local function pageUp() return evidence.visit == state.pageVisit end
  local write = { visit = evidence.visit }
  local function over()
    if state.pageWrite == write then state.pageWrite = nil end
  end
  local function current()
    if not pageUp() then return M.sessionIdentityCurrent(Runtime, evidence) end
    return ownsRecord() and M.pageIdentityCurrent(Runtime, state, evidence)
  end
  local function refuse(reason)
    over()
    if not pageUp() then tellLater(reason)
    elseif ownsRecord() and failed then failed(message, reason) end
  end
  local admitted, why = M.admitPageIdentity(Runtime, state, evidence, function()
    if not current() then refuse("read_required"); return end
    message.forLink = evidence.link
    message.client = client
    -- The write is answered once. The page's handler gives its record up at the start, so a handler an
    -- instruction-limit stop cut short is finished from the kept answer, and the write does not go out again:
    -- neither as a retry nor from a second place on the queue, where a stopped admission can leave it.
    local answer, begun, done
    message.sendIf = function()
      return not answer and current()
    end
    message.processReply = function(msg, buf)
      answer = answer or { buf }
      -- Stopped right behind the page's own handling, or the page is not there any more, or with another record.
      if done or not pageUp() or not (begun or ownsRecord()) then over() return end
      if not M.pageIdentityCurrent(Runtime, state, evidence) or not reply then refuse("read_required"); return end
      begun = true
      reply(msg, answer[1])
      done = true
      over()
    end
    message.errorHandler = function(_, reason)
      if done then return over() end -- stopped there, and withheld since
      if answer then return message.processReply(message, answer[1]) end
      -- What the queue calls it does not say whether the values went out, and that is what the pilot has to know.
      -- Refused is only what was refused each time it was sent: a try that was not answered may have been taken.
      if reason == "refused" and (message.__errorReplies or 0) >= (message.__errorReplies and message.__retryCount or 0) then reason = "write_refused"
      elseif message.__sentAt ~= nil or message.__sendStarted then reason = "write_unconfirmed"
      else reason = "write_not_sent" end
      refuse(reason)
    end
    -- Right behind its question: a page that is closed meanwhile has queued the release of its ESC, and the write would
    -- find no ESC any more behind that.
    state.queue:add(message, true)
    write.message = message
  end, refuse, UidApi, { client = client, current = function()
    return current() and (not pageUp() or evidence.visit.readSerial == evidence.readSerial)
  end })
  if admitted then state.pageWrite = write end
  return admitted, why
end

function M.new(Runtime, state, getUid)
  return {
    capturePageRead = function(message) return M.capturePageRead(Runtime, state, message) end,
    captureLiveIdentity = function() return M.captureLiveIdentity(Runtime, state) end,
    beginLiveRecord = function() M.beginLiveRecord(Runtime, state) end,
    completeLiveRecord = function() M.completeLiveRecord(Runtime, state) end,
    pageIdentityCurrent = function(evidence) return M.pageIdentityCurrent(Runtime, state, evidence) end,
    sessionIdentityCurrent = function(evidence) return M.sessionIdentityCurrent(Runtime, evidence) end,
    queueSessionWrite = function(evidence, message, inFront) return M.queueSessionWrite(Runtime, evidence, message, inFront) end,
    queueSessionRelease = function(evidence, message) return M.queueSessionRelease(Runtime, evidence, message) end,
    admitPageIdentity = function(evidence, ready, refused)
      return M.admitPageIdentity(Runtime, state, evidence, ready, refused, getUid())
    end,
    queueVerifiedPageWrite = function(evidence, message, ownsRecord)
      return M.queueVerifiedPageWrite(Runtime, state, evidence, message, ownsRecord, getUid())
    end,
  }
end

return M
