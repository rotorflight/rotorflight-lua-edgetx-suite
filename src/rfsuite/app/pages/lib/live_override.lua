-- A setup page's live override: the flight controller holds some inputs still while the pilot edits
-- a value, and every edit is sent to the board's RAM before Save writes it to EEPROM.
--
-- One instance per page visit, created when the page loads and dropped when it closes. It owns:
--   * the override itself -- one write per input, `on` to hold it, `off` to release it;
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

--- opts: command (MSP id), inputs, on, off (values), cadence ("periodic" or "settle"), interval
--- (seconds). `inputs` is the list of indices the command takes one write each for, with the
--- payload { index, lo, hi } (MSP_SET_MIXER_OVERRIDE). Left out, the command sets every output in
--- one write with the payload { lo, hi } (MSP_SET_SERVO_OVERRIDE_ALL).
function M.new(opts)
  opts = opts or {}
  return setmetatable({
    command = opts.command,
    inputs = opts.inputs,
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

-- `sendIf` guards a value that is switched on or followed; without one the value is the release.
local function queueValue(self, queue, value, sendIf)
  local gate, identity = self.identityGate, self.overrideIdentity
  if not queue or not gate or not identity then return false end
  local lo = value % 256
  local hi = math.floor(value / 256) % 256
  local queueFor = sendIf and gate.queueSessionWrite or gate.queueSessionRelease
  local function write(payload)
    return queueFor(identity, {
      command = self.command,
      payload = payload,
      isWrite = true,
      sendIf = sendIf,
      processReply = function() end
    })
  end
  if type(self.inputs) ~= "table" then return write({ lo, hi }) end
  for _, index in ipairs(self.inputs) do
    if not write({ index, lo, hi }) then return false end
  end
  return true
end

function Override:enable(queue, readyCheck, refresh)
  -- An admission whose question never got onto the queue (an instruction-limit stop) is asked anew.
  if self.active or (self.admission and self.admission.asked) or type(readyCheck) ~= "function" then return false end
  local runtime = _G.__rfsuite_msp_runtime_module or loadModule("tasks/msp/runtime.lua")
  local gate = runtime and runtime.pageIdentity and runtime.pageIdentity()
  local identity = gate and gate.captureLiveIdentity()
  if not identity then return false end
  local admission = {}
  self.admission = admission
  local function refuse()
    if self.admission ~= admission then return end
    self.admission = nil
    if refresh then refresh() end
  end
  local accepted = gate.admitPageIdentity(identity, function()
    if self.admission == admission and self.active then
      -- Handled again behind a stop: everything is queued already, and would go out twice.
      self.admission = nil
      if refresh then refresh() end
      return
    end
    if self.admission ~= admission or not readyCheck() then refuse(); return end
    self.retired = nil
    self.identityGate, self.overrideIdentity, self.refresh = gate, identity, refresh
    self.liveGuard = function()
      if not self.active or self.retired then return false end
      if not gate.pageIdentityCurrent(identity) then self.retired = true; return false end
      return true
    end
    -- On only once every input's write is queued: until then the guard holds back what a stop left,
    -- and the answer handled again starts over.
    if queueValue(self, queue, self.onValue, self.liveGuard) then
      self.active = true
      log("info", "on: command %s, value %s", tostring(self.command), tostring(self.onValue))
    else
      log("warn", "on: no MSP queue, override not sent")
    end
    self.admission = nil
    if refresh then refresh() end
  end, refuse)
  admission.asked = true
  if not accepted then refuse() end
  return accepted == true
end

function Override:disable(queue)
  self.admission = nil
  if queueValue(self, queue, self.offValue) then
    log("info", "off: command %s, value %s", tostring(self.command), tostring(self.offValue))
  else
    log("warn", "off: no MSP queue, release not sent")
  end
  self.active = false
  self.liveGuard, self.refresh = nil, nil
  self.identityGate, self.overrideIdentity = nil, nil
end

--- Is the override on? Asked by the page in every pass and as it draws. A link that was lost takes the override with it:
--- nothing goes live any more (liveGuard), so the page must not go on claiming otherwise. Once the flight controller is back
--- it gets its release, which the queue keeps from any other one that has an id, and the pilot may switch the override on again.
function Override:isOn()
  if not self.active then return false end
  if self.liveGuard and self.liveGuard() then return true end
  local runtime = _G.__rfsuite_msp_runtime_module
  local state = runtime and runtime.getState and runtime.getState()
  local link = state and state.link
  if not link or not link.up or not link.cleaned then return true end
  local identity = self.overrideIdentity
  if identity.id == nil and identity.link ~= link then
    -- Switched on without an id, so nobody can say whether this is the same flight controller. An OFF harms none: it goes to
    -- the one that is there. Noted for a pass that is stopped behind this.
    self.overrideIdentity = { link = link, off = true }
  elseif link.id == nil and not identity.off then return true end
  log("info", "ended by a lost link")
  self.ended = true
  local refresh = self.refresh
  self:disable(state.queue)
  if refresh then refresh() end
  return false
end

--- For the page's getViewState while `ended` stands: an override that a lost link has ended is said once, until the pilot has
-- read it. What was changed on the page is still there behind it.
function Override:notice()
  return "notice", "@i18n(app.live_override.ended_title)@", "@i18n(app.live_override.ended_message)@", function()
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
  if send(values, self.liveGuard) ~= true then return false end
  self.sent = copyFlat(values)
  self.sentAny = true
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
--     command = ..., inputs = ..., on = ..., off = ..., cadence = ..., interval = ...,   -- as in M.new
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
      if self.active then self:disable(queueNow()) end
    -- Asked again: Yes comes later than the press, and the page may have changed since.
    elseif not self.active and page.canStart() then
      self:enable(queueNow(), function() return current() and page.canStart() end, self.page.refresh)
    end
    self.page.refresh()
  end })
end

--- From the page's wakeup: sends what was changed, when it is due.
function Override:live()
  local page = self.page
  if not self:isOn() or not page.ui.dirty then return end
  self:tick(page.spec.shown(), function(values, guard)
    local queue = queueNow()
    if not queue or not queue:isProcessed() or not page.spec.canSend() then return false end
    page.spec.send(queue, page.spec.with(values), guard, function(_, reason) self:writeFailed(reason) end)
    return true
  end)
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
      page.spec.send(queue, record)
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
