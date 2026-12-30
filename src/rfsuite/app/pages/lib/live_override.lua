-- A setup page's live override: the flight controller holds some inputs still while the pilot edits
-- a value, and every edit is sent to the board's RAM before Save writes it to EEPROM.
--
-- One instance per page visit, created when the page loads and dropped when it closes. It owns:
--   * the override itself -- one write per input, `on` to hold it, `off` to release it. Where the firmware knows a time for it
--     (lib/override_timeout.lua) it holds for three seconds and is renewed after one, so that it does not outlive the radio;
--   * the confirm dialog, which also says so when the armed state cannot be read;
--   * the live-write cadence -- "periodic" sends a changed value at most every `interval` seconds,
--     "settle" sends it once it has been left unchanged for `interval` seconds;
--   * the record the board holds as far as the page knows (the read, or the last save that reached
--     EEPROM), and the rollback to it when the page is left or reloaded without Save.
-- What a value is and how it reaches the board stays with the page: it passes the editable values
-- as a flat table and a `send` function that queues the write and returns true once it is queued.
--
-- While the model is armed, nothing here reaches the board: tasks/msp/runtime.lua clears the queue
-- on every pass and the tool does not wake a page. The firmware also ignores mixer overrides while
-- armed, but it would still apply a configuration write.

local M = {}

local function loadModule(path)
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local function copyFlat(src)
  if type(src) ~= "table" then return nil end
  local out = {}
  for k, v in pairs(src) do out[k] = v end
  return out
end

local function sameFlat(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do
    if b[k] ~= v then return false end
  end
  for k, v in pairs(b) do
    if a[k] ~= v then return false end
  end
  return true
end

M.copyFlat = copyFlat
M.sameFlat = sameFlat

-- Seconds on EdgeTX's 10 ms clock, the only clock a radio script has.
function M.now()
  if type(getTime) == "function" then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then return value / 100 end
  end
  return 0
end

-- An answer that takes longer than this part of the override's time is asked for again. The queue's usual two seconds are too
-- many of three.
local REPLY_PART = 1 / 5
-- From this part of the time on a renewal goes before everything else.
local URGENT_PART = 2 / 3

local Override = {}
Override.__index = Override

-- Reached through the global lib/log.lua publishes rather than loaded here, so a page that uses
-- the override pays for no second copy of the logger. Absent logger, absent lines.
local function log(level, fmt, ...)
  local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then
    pcall(Log.emitf, "rfsuite.override", level, fmt, ...)
  end
end

-- A save is still writing: a step or the EEPROM commit is ahead. The pipeline queues each step
-- from the previous reply, so a write queued now would land between them and EEPROM could keep
-- the old value while the save reports the new one. A save that needs no restart lets the page
-- be left meanwhile (SavePipeline.blocksNavigation()). Asked of the pipeline rather than kept in
-- a flag: a dismissed save's outcome is delivered late, and a flag cleared there could stay set.
-- The restart a failed save offers (PREFLIGHT .. VERIFY) is not counted: whatever a rollback
-- writes then is the stored record, which is what the board boots with anyway.
function M.saveWriting()
  local SavePipeline = (_G.rfsuite.require or loadModule)("tasks/msp/save_pipeline.lua")
  if not SavePipeline or type(SavePipeline.getProgress) ~= "function" then return false end
  local progress = SavePipeline.getProgress()
  local phases = SavePipeline.PHASE or {}
  return type(progress) == "table"
    and (progress.phase == (phases.WRITE or "write") or progress.phase == (phases.COMMIT or "commit"))
end

--- opts: api (the module of the message, under tasks/msp/api/), inputs, on, off (values), cadence ("periodic" or "settle"),
--- interval (seconds). `inputs` is the list of indices the message takes one write each for (mixer_override). Left out, one
--- write sets every output (servo_override_all).
function M.new(opts)
  opts = opts or {}
  local api = loadModule("tasks/msp/api/" .. tostring(opts.api) .. ".lua") or {}
  return setmetatable({
    api = opts.api,
    command = api.writeCommand,
    payload = api.buildWritePayload,
    inputs = opts.inputs or { 0 },
    onValue = opts.on,
    offValue = opts.off,
    cadence = opts.cadence == "settle" and "settle" or "periodic",
    interval = tonumber(opts.interval) or 0.2,
    active = false,
    original = nil,   -- what the board holds as far as the page knows
    sent = nil,       -- the values the last queued live write carried
    sentAny = false,  -- a live write went out since `original` was taken
    seen = nil,       -- settle: the values last seen, and since when
    seenAt = 0,
    lastSentAt = nil, -- periodic: when the last live write went out
  }, Override)
end

-- The page is drawn anew once the override is off. Given up last, so that a pass stopped before it leaves it to the next one.
local function redraw(self)
  local refresh = self.refresh
  if not refresh then return end
  refresh()
  self.refresh = nil
end

-- What lets go has to arrive: a release, and the values that are taken back. Where the link falls before they are out, the queue
-- drops them with everything else of that link (Queue:dropBefore) and tells it here, and they are put in once more. They then
-- wait for the same flight controller; another one does not get them. Not where the queue is emptied for an armed model.
local function throughLoss(message)
  local failed = message.errorHandler
  message.errorHandler = function(dropped, reason)
    local runtime = _G.__rfsuite_msp_runtime_module
    local state = runtime and runtime.getState and runtime.getState()
    if reason ~= "cleared" or not state or not state.queue or state.lastConnected == true then
      if failed then return failed(dropped, reason) end
      return
    end
    local again = {}
    for key, value in pairs(dropped) do
      if string.sub(key, 1, 2) ~= "__" then again[key] = value end
    end
    again.forLink = dropped.__for
    state.queue:add(again)
    log("debug", "lost with the link, put in again: command %s", tostring(again.command))
  end
  return message
end

-- One write for input number `at`. `sendIf` guards a value that is switched on or renewed; without one the value is the release,
-- which carries no time on any firmware.
local function queueInput(self, at, value, sendIf, inFront)
  local gate, identity, held = self.identityGate, self.overrideIdentity, self.held
  if not gate or not identity or not self.payload then return false end
  local timed = sendIf ~= nil and self.timed == true
  local message = {
    command = self.command,
    payload = self.payload({ index = self.inputs[at], value = value, timeout = timed and self.hold * 1000 or nil }),
    isWrite = true,
    sendIf = sendIf,
    timeout = timed and self.hold * REPLY_PART or nil,
    -- What is left of a send when an answer comes late would go out with a later message, unasked, and hold the outputs again.
    -- Without a time nothing is renewed, and the release goes out behind it in any case.
    dropLeftoverOnComplete = timed,
    processReply = function(message)
      -- One with a part dropped may never have left whole, and the answer be that to an older request: sent again when it is due.
      if not sendIf or self.held ~= held or message.__dropped then return end
      -- Counted from when it was sent: the flight controller has taken it no earlier.
      local now = M.now()
      held[at] = message.__sentAt or now
      self.resumeAt = now + (now - held[at])
      if not self.shown and self:confirmed() then
        log("info", "confirmed by the flight controller")
        if self.refresh then self.refresh() end
        self.shown = true -- last: an answer that is stopped before this is handled once more
      end
    end,
    errorHandler = function(_, reason)
      -- A renewal that fails is made up for by the next one, or the time runs out.
      if not sendIf or reason == "withheld" or self.held ~= held or held[at] then return end
      -- Only noted here: the queue may be about to be emptied, and a release that is put in now would go with the rest (isOn).
      log("warn", "input %d not confirmed by the flight controller (%s)", self.inputs[at], tostring(reason))
      self.unanswered = at
    end
  }
  if not sendIf then return gate.queueSessionRelease(identity, throughLoss(message)) end
  if not gate.queueSessionWrite(identity, message, inFront) then return false end
  if timed then self.out = message end
  return true
end

local function queueValue(self, queue, value, sendIf)
  if not queue then return false end
  for at = 1, #self.inputs do
    if not queueInput(self, at, value, sendIf) then return false end
  end
  return true
end

-- The input whose last acknowledged write is the oldest, and how old that is. One without an answer yet counts from the start.
local function oldest(self)
  local at, from = 1, nil
  for i = 1, #self.inputs do
    local since = self.held[i] or self.since
    if from == nil or since < from then at, from = i, since end
  end
  return at, M.now() - from
end

--- Has the flight controller acknowledged the override for every input? Until then the page does not show it as on, and
--- nothing is sent live: the outputs may still follow the sticks.
function Override:confirmed()
  if not self.active then return false end
  for i = 1, #self.inputs do
    if not self.held[i] then return false end
  end
  return true
end

--- Has the time run out? The flight controller has let go then, or does so at any moment, and a write that went out now would
-- move the outputs unasked.
function Override:lapsed()
  if not self.timed then return false end
  local _, age = oldest(self)
  return age >= self.hold
end

-- One renewal at a time, in front of what waits: a save or a read behind it can take longer than the override has. But not back
-- to back while something waits, or a slow link would carry nothing else.
local function renew(self, queue)
  if not self.timed or self.out and queue:holds(self.out) then return end
  local at, age = oldest(self)
  if age < self.hold * self.time.RENEW then return end
  if age < self.hold * URGENT_PART and not queue:isProcessed() and M.now() < (self.resumeAt or 0) then return end
  queueInput(self, at, self.onValue, self.liveGuard, true)
  log("trace", "renewed: input %d, %.2f s old", self.inputs[at], age)
end

function Override:enable(queue, readyCheck, refresh)
  -- An admission whose question never got onto the queue (an instruction-limit stop) is asked anew.
  if self.active or (self.admission and self.admission.asked) or type(readyCheck) ~= "function" then return false end
  local runtime = _G.__rfsuite_msp_runtime_module or loadModule("tasks/msp/runtime.lua")
  local gate = runtime and runtime.pageIdentity and runtime.pageIdentity()
  local identity = gate and gate.captureLiveIdentity()
  self.time = self.time or (_G.rfsuite.require or loadModule)("lib/override_timeout.lua")
  if not identity or not self.time then return false end
  local admission = {}
  self.admission = admission
  local function refuse(reason)
    if self.admission ~= admission then return end
    -- Not answered is said; that the page has to be read again shows on the page itself.
    if reason == "fc_unanswered" or reason == "max_retries" then self.ended = "unconfirmed" end
    self.admission = nil
    if refresh then refresh() end
  end
  local function start(timed, answerTook)
    if self.admission == admission and self.active then
      -- Handled again behind a stop: everything is queued already, and would go out twice.
      self.admission = nil
      if refresh then refresh() end
      return
    end
    if self.admission ~= admission or not readyCheck() then refuse(); return end
    self.retired, self.releasing = nil, nil
    self.identityGate, self.overrideIdentity, self.refresh = gate, identity, refresh
    self.timed, self.held, self.since, self.out, self.shown, self.unanswered = timed, {}, M.now(), nil, nil, nil
    -- One that does not say who it is is asked again and again, and each time the queue waits some seconds for nothing.
    self.hold = (identity.id == nil and self.time.MOST_MS or self.time.holdFor(answerTook)) / 1000
    self.liveGuard = function()
      if not self.active or self.retired or self.releasing then return false end
      if not gate.pageIdentityCurrent(identity) or self:lapsed() then self.retired = true; return false end
      return true
    end
    -- On only once every input's write is queued: until then the guard holds back what a stop left,
    -- and the answer handled again starts over.
    if queueValue(self, queue, self.onValue, self.liveGuard) then
      self.ended = nil -- what was said about an earlier one no longer holds
      self.active = true
      log("info", "on: %s, value %s, %s", tostring(self.api), tostring(self.onValue),
        timed and string.format("for %.1f s and renewed", self.hold) or "until switched off, the firmware knows no time")
    else
      log("warn", "on: no MSP queue, override not sent")
    end
    self.admission = nil
    if refresh then refresh() end
  end
  local accepted = gate.admitPageIdentity(identity, function()
    if self.admission ~= admission or not readyCheck() then refuse(); return end
    log("trace", "asked whether the firmware lets %s end by itself", tostring(self.api))
    local askedAt = M.now()
    local asked = gate.queueSessionWrite(identity, {
      command = self.command,
      payload = self.time.PROBES[self.api].payload,
      isWrite = true,
      completeOnErrorReplyAttempt = 1,
      sendIf = function() return self.admission == admission end,
      processReply = function(message)
        -- With the wait for a pass to send it in, and for a second try: a link that loses answers gets more time.
        start(self.time.known(self.api, message.__errorReply), M.now() - askedAt)
      end,
      errorHandler = function(_, reason)
        if self.admission == admission then log("warn", "on: not answered (%s), override not sent", tostring(reason)) end
        refuse(reason)
      end
    })
    if not asked then refuse() end
  end, refuse)
  admission.asked = true
  if not accepted then refuse() end
  return accepted == true
end

function Override:disable(queue)
  -- Said first: a pass that is stopped in here is gone on with by the next one (isOn), and nothing is renewed in between.
  self.admission, self.releasing = nil, true
  if queueValue(self, queue, self.offValue) then
    log("info", "off: %s, value %s", tostring(self.api), tostring(self.offValue))
  else
    log("warn", "off: no MSP queue, release not sent")
  end
  self.active = false
  self.liveGuard = nil
  self.identityGate, self.overrideIdentity = nil, nil
end

--- Is the override on? Asked by the page in every pass and as it draws. A link that was lost takes the override with it:
--- nothing goes live any more (liveGuard), so the page must not go on claiming otherwise. Once the flight controller is back
--- it gets its release, which the queue keeps from any other one that has an id, and the pilot may switch the override on again.
--- One that could not be renewed in its time is over as well, link or not, and at once.
function Override:isOn()
  if not self.active then
    redraw(self)
    return false
  end
  local runtime = _G.__rfsuite_msp_runtime_module
  local state = runtime and runtime.getState and runtime.getState()
  -- Nothing goes out while the model is armed, a release neither.
  if state and state.lastArmed == true then return true end
  if self.releasing then
    self:disable(state and state.queue)
    redraw(self)
    return false
  end
  local lapsed = self:lapsed()
  if not lapsed and self.liveGuard and self.liveGuard() then
    if not self.unanswered or self.held[self.unanswered] then return true end
    -- Switched on, and the flight controller did not say yes. It may have taken the write all the same, so it is released.
    self.ended = "unconfirmed"
    self:disable(state and state.queue)
    redraw(self)
    return false
  end
  local link = state and state.link
  local up = link and link.up and link.cleaned
  if not lapsed and not up then return true end
  local identity = self.overrideIdentity
  if up and identity.id == nil and identity.link ~= link then
    -- Switched on without an id, so nobody can say whether this is the same flight controller. An OFF harms none: it goes to
    -- the one that is there. Noted for a pass that is stopped behind this.
    self.overrideIdentity = { link = link, off = true }
  elseif not lapsed and link.id == nil and not identity.off then return true end
  log("info", lapsed and "ended: not renewed in its time" or "ended by a lost link")
  self.ended = lapsed and "lapsed" or true
  self:disable(state and state.queue)
  redraw(self)
  return false
end

--- For the page's getViewState while `ended` stands: an override that has ended by itself is said once, until the pilot has
-- read it. What was changed on the page is still there behind it.
function Override:notice()
  local title, message = "@i18n(app.live_override.ended_title)@", "@i18n(app.live_override.ended_message)@"
  if self.ended == "lapsed" then message = "@i18n(app.live_override.lapsed_message)@" end
  if self.ended == "unconfirmed" then
    title, message = "@i18n(app.live_override.unconfirmed_title)@", "@i18n(app.live_override.unconfirmed_message)@"
  end
  return "notice", title, message, function()
    self.ended = nil
    if self.page then self.page.refresh() end
  end
end

--- Ask before switching. spec: title, message, uncertainText, onConfirm. The text about an
--- unreadable armed state is added only when switching on.
function Override:confirm(spec)
  local Dialog = loadModule("ui/confirm_dialog.lua")
  if not Dialog or type(Dialog.show) ~= "function" then return false end
  local message = spec.message or ""
  if not self.active and spec.uncertainText then
    local Armed = loadModule("lib/armed.lua")
    if Armed and type(Armed.isUncertain) == "function" and Armed.isUncertain() == true then
      message = spec.uncertainText .. "\n\n" .. message
    end
  end
  local confirmation = {}
  self.confirmation = confirmation
  Dialog.show({ title = spec.title, message = message, onConfirm = function()
    if self.confirmation ~= confirmation then return end
    self.confirmation = nil
    spec.onConfirm()
  end })
  return true
end

--- The board holds `record` (a read that parsed); nothing live has been sent against it.
function Override:snapshot(record, values)
  self.original = { record = copyFlat(record), values = copyFlat(values) }
  self.sent = copyFlat(values)
  self.sentAny = false
  self.seen = copyFlat(values)
  self.seenAt = M.now()
  log("debug", "snapshot: the board's record taken")
end

--- A save reached EEPROM: from now on this is what leaving without Save puts back.
function Override:stored(record, values)
  self.original = { record = copyFlat(record), values = copyFlat(values) }
  self.sentAny = false
  log("debug", "stored: a save reached EEPROM, its record is what a rollback puts back")
end

--- A save queued `values`: they need no live write until they change, and until the save is
--- stored (`stored`) they count as sent -- its configuration write reaches the board's RAM even when
--- a later step or the EEPROM commit fails, and leaving then has to put the record back.
function Override:markSent(values)
  self.sent = copyFlat(values)
  self.sentAny = true
  log("debug", "save queued: its values count as sent until stored")
end

--- A live write the board did not answer is sent again on the next due pass; one it refused is not
--- repeated until the value changes.
function Override:writeFailed(reason)
  if reason ~= "refused" then self.sent = nil end
  log("warn", "live write failed (%s); %s", tostring(reason),
    reason == "refused" and "not repeated until the value changes" or "sent again on the next due pass")
end

--- A save that did not reach EEPROM: which of its writes the board took is not known, so what went
--- out last is forgotten. Leaving then always puts the board's record back, and the live loop sends
--- the values on screen again when they are due.
function Override:saveFailed()
  self.sent = nil
  self.sentAny = true
  log("info", "save not stored: the last values sent are unknown, a rollback will put the record back")
end

--- Called from the page's wakeup while the override is on. `send(values)` queues the write and
--- returns true once it is queued; false (queue busy, read not complete) keeps the values due.
function Override:tick(values, send)
  if not self.active or type(values) ~= "table" then return false end
  if not self.liveGuard or not self.liveGuard() then return false end
  local now = M.now()
  if self.cadence == "settle" then
    if not sameFlat(self.seen, values) then
      self.seen = copyFlat(values)
      self.seenAt = now
      return false
    end
    if now - self.seenAt < self.interval then return false end
  else
    if self.lastSentAt and now - self.lastSentAt < self.interval then return false end
  end
  if self.sent and sameFlat(self.sent, values) then return false end
  -- Said before it is queued: a pass stopped behind that must not leave the value out of what leaving takes back.
  local before = self.sentAny
  self.sentAny = true
  if send(values, self.liveGuard) ~= true then
    self.sentAny = before
    return false
  end
  self.sent = copyFlat(values)
  self.lastSentAt = now
  log("trace", "live write queued (%s)", self.cadence)
  return true
end

--- Leaving or reloading without Save: when a live write went out since the board's record was
--- taken, `send(record)` puts that record back. Returns the original { record, values } it sent,
--- or nil when nothing had to go back.
function Override:rollback(send)
  local orig = self.original
  if not self.sentAny or type(orig) ~= "table" or type(orig.record) ~= "table" then
    log("trace", "rollback: nothing was sent live, nothing to put back")
    return nil
  end
  -- Also where the last live write already carried these values: it is held back once the override ends, so whether it
  -- goes out is not known here.
  if send(orig.record) ~= true then
    log("warn", "rollback: the board's record could not be queued")
    return nil
  end
  -- Settled only now: stopped before, the record is sent once more, in full.
  self.sentAny, self.sent = false, copyFlat(orig.values)
  log("info", "rollback: the board's record queued")
  return orig
end

-- ─── The page's side ────────────────────────────────────────────────────────────────────────────
-- The same on every page: it hands over a description, keeps the override of its visit as `ui.override`, made at the first press
-- of *, and calls the functions below from its hooks. A visit that never presses * never loads this file.
--
--   local LIVE = {
--     api = ..., inputs = ..., on = ..., off = ..., cadence = ..., interval = ...,   -- as in M.new
--     canStart = function() ... end,          -- may it be switched on, and may a live write go out?
--     record = function() ... end,            -- what was read from the flight controller
--     values = function(record) ... end,      -- the values of a record that are changed live
--     shown = function() ... end,             -- the same values as the page shows them now
--     with = function(values) ... end,        -- the record a write of these values carries, as a new table
--     send = function(queue, record, guard, failed) ... end,   -- queues the writes of a record
--   }

local function queueNow()
  local runtime = _G.__rfsuite_msp_runtime_module or loadModule("tasks/msp/runtime.lua")
  local state = runtime and runtime.getState()
  return state and state.queue
end

local function overrideOf(ui, page)
  if ui.override then return ui.override end
  local record = page.record()
  if type(record) ~= "table" then return nil end
  local self = M.new(page)
  local visit = ui.runtime
  self.page = { ui = ui, visit = visit, spec = page, refresh = function()
    if ui.runtime == visit and visit.requestRebuild then visit.requestRebuild() end
  end }
  -- The record read stays as read, as writes go out as copies: it is what the flight controller holds, also where values were
  -- changed on the page before *.
  self:snapshot(record, page.values(record))
  ui.override = self
  return self
end

--- The page's *. `text(on)`: title and question for switching it on or off.
function M.press(ui, page, text, uncertainText)
  local on = ui.override ~= nil and ui.override:isOn()
  if not on and not page.canStart() then return false end
  local self = overrideOf(ui, page)
  if not self then return false end
  local visit = ui.runtime
  local function current() return ui.override == self and ui.runtime == visit end
  local title, message = text(not on)
  return self:confirm({ title = title, message = message, uncertainText = uncertainText, onConfirm = function()
    if not current() then return end
    -- Yes answers what was asked: the override can have ended while the question stood, and is not switched on for that.
    if on then
      if self.active then
        self:disable(queueNow())
        return redraw(self)
      end
    -- Asked again: Yes comes later than the press, and the page may have changed since.
    elseif not self.active and page.canStart() then
      self:enable(queueNow(), function() return current() and page.canStart() end, self.page.refresh)
    end
    self.page.refresh()
  end })
end

--- From the page's wakeup, in every pass: sends what was changed, when it is due, and renews the override.
function Override:live()
  local page = self.page
  if not self:isOn() then return end
  local queue = queueNow()
  if not queue then return end
  if page.ui.dirty and self:confirmed() then
    self:tick(page.spec.shown(), function(values, guard)
      if not queue:isProcessed() or not page.spec.canSend() then return false end
      -- A lost answer must not hold the queue for longer than the override lasts.
      local to = self.timed and { add = function(_, message)
        message.timeout = self.hold * REPLY_PART
        return queue:add(message)
      end } or queue
      page.spec.send(to, page.spec.with(values), guard, function(_, reason) self:writeFailed(reason) end)
      return true
    end)
  end
  renew(self, queue)
end

--- Reload, or leaving (`closing`), without Save: what went out live is taken back first, while the override still holds the
-- outputs. Queued ahead of the release on purpose: should the close end before every write is out, a lost release leaves a
-- flight controller that refuses to arm, a lost rollback a trial value the model would fly with. A save still writing is not
-- undone, its steps would have the rollback between them. `unstored`: a save has failed, so there is something to take back also
-- where nothing on the page is changed. Answers whether something was sent.
function Override:leave(closing, unstored)
  local page, sent = self.page, false
  if (page.ui.dirty or unstored) and not M.saveWriting() then
    self:rollback(function(record)
      local queue = queueNow()
      if not queue then return false end
      page.spec.send({ add = function(_, message) return queue:add(throughLoss(message)) end }, record)
      sent = true
      return true
    end)
  end
  if closing then
    self:off()
    page.ui.override = nil
  end
  return sent
end

--- Hands the outputs back, where they are held.
function Override:off()
  if self:isOn() then self:disable(queueNow()) end
end

--- The page's save while there is an override: `record` is what the flight controller holds once it is stored, `values` what of
-- it is changed live. `start(desc)` hands the save over.
function Override:save(start, desc, record, values)
  desc.onSaved = function() self:stored(record, values) end
  desc.onDone = function(result) if not result.saved then self:saveFailed() end end
  local ok, why = start(desc)
  -- The save sends what is on the screen, so nothing is left to send live until it changes.
  if ok then self:markSent(values) end
  return ok, why
end

return M
