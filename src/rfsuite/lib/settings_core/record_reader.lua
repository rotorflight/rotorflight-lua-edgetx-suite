-- The one way a page reads its settings from the flight controller. A page hands over a description and asks; what the
-- read has come to (`readPending`, `readComplete`, `readFailed` of its visit) is set here and nowhere else.
--
--   local spec = {
--     key = "setup_ports",       -- the session's name for the record; nil for a page that keeps nothing there
--     pageId = "setup_ports",    -- the name its save runs under
--     shared = { ... },          -- every session name a save of this record makes old, where other pages hold it as well
--     record = "serial_config",  -- which of several records is the page's own; not needed where there is one
--     connectReads = true,       -- the connect tasks read this record as well, and clear the session's before they do
--     part = true,               -- one part of a page that has a read of its own: it says nothing about where the rest came from
--     live = true,               -- a page with a live override: what it read is the record that may be changed live
--     profile = "pid",           -- or "rate": the values belong to the profile that is active, and the flight controller says which
--     reads = {
--       { api = "serial_config" },
--       { api = "board_info", optional = true },              -- may stay without an answer: its record is nil then
--       { api = "gps_config", refused = "unsupported" },      -- a "no" is an answer: the record is that word
--       { api = "x", when = function(records) ... end },      -- asked or not, by what came before
--       { api = "z", anyProfile = true },                     -- a record of the active profile, for what holds in all of them
--       { api = "y", retryOnErrorReply = true },              -- a "no" behind a save means "not yet", and it is asked again
--       { api = "get_servo_config", key = "servos", count = function(records) return n end,
--         payload = function(records, n) ... end },           -- a list: asked for n = 1, 2, ..., its record is the array
--     },
--     apply = function(ui, records, session, owner, message) ... return record end,   -- `message`: the last reply taken
--     base = function(ui, record) ... end,
--     show = function(ui, record) ... end,
--     stored = function(ui) ... end,
--   }
--
-- `apply` makes the record of what was read, which the session keeps under `key`; false and a reason where there is nothing
-- to save. `show` puts its values on the page. A change made behind a stored save stays there while the page is read back, and
-- `show` does not run then. `base` does, with every record that is taken: what the next save is built on, or what is shown beside the values.
-- `stored` runs once a save of the page is stored, before a change counts again: what the page has marked for that save goes there, as
-- `show`, which may not run behind it, is too late. A pass can be stopped in each of them, and it runs again then: they only assign.
-- Without them the record is the page's own reply, and every value of it goes to `ui.config`.
-- What belongs to a record and not to a page stands in its API module, tasks/msp/api/: `minimum`, the shortest reply, held
-- against the firmware's msp.c, and `complete(buf)` where the length has a rule of its own; `profile`, where it belongs to the active one; `readsBack`, where a read answers byte for byte
-- what was written, so that a save compares the two, and `readSkip`, how many bytes the reply has in front of that.
--
-- A stop by the instruction limit can come at any place. What is still to be done is noted before it is begun, and M.wakeup
-- goes on with it; a handler that comes again finds either the same step or nothing to do.
local M = {}

local function req(path)
  local root = _G.rfsuite
  if root.require then return root.require(path) end
  local chunk = loadScript(root.paths.core .. "/" .. path, "t")
  return type(chunk) == "function" and chunk() or nil
end

local function runtime() return _G.__rfsuite_msp_runtime_module or req("tasks/msp/runtime.lua") end
M.runtime = runtime

local function logf(level, fmt, ...)
  local Log = _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then Log.emitf("rfsuite.read", level, fmt, ...) end
end

local function redraw(visit)
  if visit.requestRebuild then visit.requestRebuild() end
end

--- The API module of a record. It is loaded when it is first asked for, and goes with the page's visit.
function M.api(ui, name)
  local visit = ui.runtime
  visit.apis = visit.apis or {}
  if not visit.apis[name] then
    local chunk = loadScript(_G.rfsuite.paths.core .. "/tasks/msp/api/" .. name .. ".lua", "t")
    visit.apis[name] = type(chunk) == "function" and chunk() or nil
  end
  return visit.apis[name]
end

-- Which profile the values of a record belong to is asked of the flight controller, before the records and once more behind them, and
-- never taken from a note: without a live reading that is the profile of the connect, and a reading can be a step behind. Values
-- under the wrong number would be saved into that other profile. Each is asked once, as an answer does not say which of the two
-- it belongs to.
local BEFORE = { api = "status", key = "profileBefore", once = true }
local BEHIND = { api = "status", key = "profileBehind", once = true }
local function readsOf(spec)
  if not spec.profile then return spec.reads end
  local reads = { BEFORE }
  for i = 1, #spec.reads do reads[i + 1] = spec.reads[i] end
  reads[#reads + 1] = BEHIND
  return reads
end
local function profileIn(spec, status)
  return (spec.profile == "rate" and status.current_control_rate_profile_index or status.current_pid_profile_index) + 1
end

-- What the telemetry says of it now, nil without a reading. It can be a step behind, or stand still for good once its sensors
-- have stopped, so it only tells that something has changed since the read.
local function liveProfile(spec)
  return spec.profile and req("lib/profile.lua").getLive(spec.profile) or nil
end

local function changedProfile(spec, visit)
  local live = liveProfile(spec)
  if live ~= visit.live then return live end
end

-- May this reply be taken? It answers this visit of the page, on the link it was asked on, from the flight controller that
-- is there now, and that is the one the first reply of the read came from.
local function owns(pending, message)
  local state = pending.msp.getState()
  local link, session, page = state.link, _G.rfsuite.session, state.pageVisit
  local id = state.values and state.values.mcuId
  if session ~= pending.session or not link or state.lastConnected ~= true or link.up ~= true or link.cleaned ~= true
    or message.__queuedOn ~= link or link.id ~= id or session.mcu_id ~= id then return false end
  if message.__pageVisit ~= page or (page and (message.__for ~= page.link or message.__pageReadId ~= id
    or page.link.id ~= id or (id == nil and link ~= page.link))) then return false end
  local owner = pending.owner
  if owner then return owner.link == link and owner.id == id and owner.page == page end
  pending.owner = { link = link, id = id, page = page, version = session.apiVersion }
  return true
end

local function copy(from, to)
  for key, value in pairs(from) do to[key] = value end
  return to
end

-- The one record a page keeps and saves. With several of them it has to be named: a guess would write the values of one with
-- the command of another.
local function ownRecord(spec)
  return spec.record or (#spec.reads == 1 and spec.reads[1].api) or nil
end

local function count(read, records)
  if type(read.count) == "function" then return read.count(records) end
  return read.count or 1
end

-- The next request at or behind this place, nil behind the last.
local function stepFrom(reads, records, index, item)
  while reads[index] do
    local read = reads[index]
    if (not read.when or read.when(records)) and item <= count(read, records) then return { index = index, item = item } end
    index, item = index + 1, 1
  end
end

local function begin(spec, auto, afterSave)
  if spec.live then runtime().pageIdentity().beginLiveRecord() end
  local records, reads = {}, readsOf(spec)
  return { opens = not auto, spec = spec, msp = runtime(), session = _G.rfsuite.session, auto = auto, afterSave = afterSave,
    reads = reads, live = liveProfile(spec), token = {}, records = records, step = stepFrom(reads, records, 1, 1) }
end

-- Do the values on the page still belong to a record that may be shown and saved? (tasks/msp/runtime.lua)
local function stands(ui, spec)
  local visit = ui.runtime
  if visit.record == nil then return false end
  -- Cleared by a connect task that has not read it yet: what the page has read is still the newest there is.
  local kept = ui.dirty or spec.connectReads and _G.rfsuite.session[spec.key] == nil
  return spec.key == nil or runtime().pageRecordStands(spec.key, visit.record, kept)
end

-- What a connect task has read since is taken over as if the page had read it, so that nothing is asked twice.
local function takeOver(ui, spec)
  local visit, session = ui.runtime, _G.rfsuite.session
  local newer = session[spec.key]
  if ui.dirty or type(newer) ~= "table" or newer == visit.record then return end
  local same = true
  for key, value in pairs(newer) do same = same and (type(value) == "table" or visit.record[key] == value) end
  visit.records[ownRecord(spec)] = newer
  if spec.apply then spec.apply(ui, visit.records, session) end
  if spec.base then spec.base(ui, newer) end
  if spec.show then spec.show(ui, newer) else copy(newer, ui.config) end
  visit.record = newer
  if not same then redraw(visit) end
end

-- The read has come to its end: every reply is in, or it was given up. Both run again where they are stopped, until the last
-- line; `readPending` keeps Save and the controls closed until then.
local function finish(ui, visit, pending)
  local spec = pending.spec
  -- What the pilot has changed while the read was out stays on the page: with the record it was changed from, or with the new
  -- one behind a save, which stored the values it was changed from. Behind a save too it stays with the record of its own
  -- profile where that was switched meanwhile. Decided once, as this can come twice.
  if pending.keep == nil then
    local board, profile = (pending.owner or {}).id == visit.readId, pending.profile == visit.readProfile
    pending.keep = ui.dirty == true and (pending.afterSave and board and (profile and "values" or "all")
      or not pending.afterSave and stands(ui, spec) and "all") or false
  end
  -- The save has retired that record (retireRecord), for a new one that is the other profile's now.
  if pending.keep == "all" and pending.afterSave and spec.key then pending.msp.acceptRecord(spec.key, visit.record) end
  if pending.keep ~= "all" then
    visit.readVersion = pending.owner and pending.owner.version -- first: `apply`, `base` and `show` may ask for it
    local record, why
    if spec.apply then record, why = spec.apply(ui, pending.records, pending.session, pending.owner, pending.accepted)
    else record = pending.records[ownRecord(spec)] end
    if record and spec.key then pending.session[spec.key] = record end
    if record and spec.base then spec.base(ui, record) end
    if record and pending.keep ~= "values" then
      if spec.show then spec.show(ui, record) else copy(record, ui.config) end
      ui.dirty = false
    end
    visit.record, visit.nothingToSave = record or nil, not record and (why or "unsupported") or nil
    visit.records = spec.connectReads and pending.records or nil
    visit.readProfile, visit.readId, visit.live = pending.profile, pending.owner and pending.owner.id, pending.live
    if pending.profile then
      -- The rest of the suite goes by the session's note where there is no live reading.
      local Profile, status = req("lib/profile.lua"), pending.records.profileBehind
      Profile.setSessionPidProfile(status.current_pid_profile_index)
      Profile.setSessionRateProfile(status.current_control_rate_profile_index)
    end
    if record and not spec.part and pending.msp.completePageRead then pending.msp.completePageRead(pending.accepted) end
  end
  visit.readComplete, visit.readFailed = visit.record ~= nil, false
  if visit.record and spec.live then pending.msp.pageIdentity().completeLiveRecord() end
  ui.loading, ui.progress = false, 100
  redraw(visit)
  visit.readToken = pending.token
  visit.readPending = false
  logf("debug", "read done page=%s version=%s kept=%s nothing to save=%s", tostring(spec.pageId), tostring(visit.readVersion),
    tostring(pending.keep), tostring(visit.nothingToSave))
end

local function giveUp(ui, visit, pending)
  visit.readComplete, visit.readFailed, visit.readToken = false, true, nil
  ui.loading = false
  redraw(visit)
  visit.readPending = false
  logf("warn", "read failed page=%s record=%s reason=%s", tostring(pending.spec.pageId), tostring(pending.failedAt),
    tostring(pending.failed))
end

local function settle(ui, visit, pending)
  if pending.complete then finish(ui, visit, pending) else giveUp(ui, visit, pending) end
end

-- From the first question on, with what the read was begun for. A pilot who goes on switching profiles ends it as a failed read.
local SWITCHES = 5
local function beginAgain(visit, pending, why)
  logf("debug", "read begins again page=%s: %s", tostring(pending.spec.pageId), why)
  local again = begin(pending.spec, pending.auto, pending.afterSave)
  again.opens, again.lostLinks, again.switches = pending.opens, pending.lostLinks, pending.switches
  visit.readPending = again
  return again
end

local function switchedMeanwhile(ui, visit, pending)
  if (pending.switches or 0) >= SWITCHES then
    pending.failedAt, pending.failed = "status", "profile_changed"
    return settle(ui, visit, pending)
  end
  beginAgain(visit, pending, "profile switched").switches = (pending.switches or 0) + 1
end

-- The telemetry has seen a switch while the read was out: which one the replies belong to is not known, so it begins again.
local function switched(ui, visit, pending)
  local live = liveProfile(pending.spec)
  if live == nil or pending.live == nil or pending.live == live then return false end
  switchedMeanwhile(ui, visit, pending)
  return true
end

-- The step behind the one that is done. One assignment ends that one: before it a repeated handler does the same again,
-- after it the handler finds a step that is not its own.
local function advance(ui, visit, pending)
  local reads, records = pending.reads, pending.records
  local step = stepFrom(reads, records, pending.step.index, pending.step.item + 1)
  if not step then
    if pending.spec.profile then
      local before, behind = profileIn(pending.spec, records.profileBefore), profileIn(pending.spec, records.profileBehind)
      if before ~= behind then return switchedMeanwhile(ui, visit, pending) end
      pending.profile = behind
    end
    pending.complete = true
    return settle(ui, visit, pending)
  end
  -- How far, in reads and parts of a list: a list whose length is known only now moves on more slowly, never back.
  local part = (step.index - 1 + (step.item - 1) / count(reads[step.index], records)) / #reads
  ui.progress = math.max(ui.progress or 0, math.floor(part * 100))
  pending.step = step
  M.admit(ui)
end

-- The answer to a request with a payload does not say what it was asked for: a late one to a repeated request would be taken for the next part, and a servo would
-- get the values of its neighbour. So such a part, of a list or by itself, is asked for once, and one that is not answered is asked for again only behind
-- the answer to another question, a marker (Runtime.nextMarker in tasks/msp/runtime.lua). When all of them have gone unanswered
-- in a row the read is given up: an earlier answer to the next may still come. Which record's answer is still out is kept with
-- the link: the page may have been left meanwhile, and the next visit begins the same list.
local LOST_LINKS = 5

--- Queue the request that is owed. The message is noted after it is queued: stopped in between, it is not sent (`sendIf`),
-- and the next pass queues it again.
function M.admit(ui)
  local visit = ui.runtime
  local pending = visit.readPending
  if not pending or pending.complete or pending.failed or pending.step.message then return end
  local step, state = pending.step, pending.msp.getState()
  local queue = state.queue
  -- Without a link, or armed, nothing is sent: the request stays owed. Nor before the flight controller has told its API version:
  -- a page can be opened that early from a menu that was up over a lost link, and what it reads belongs to a version (M.apiVersion).
  local version = state.values and state.values.apiVersion
  if not queue or state.lastConnected == false or state.lastArmed == true or version == "0" or version == "" then return end
  local read = pending.reads[step.index]
  local api = M.api(ui, read.api)
  local part = read.payload ~= nil or read.count ~= nil or read.once == true
  local link = state.link or {}
  local owed = link.owedParts or {}
  link.owedParts = owed
  if part and api and owed[api.command] and not step.marker then
    pending.step = { index = step.index, item = step.item, lost = step.lost, marker = pending.msp.nextMarker() }
    return M.admit(ui)
  end
  local key = read.key or read.api
  local function mine(message) return ui.runtime == visit and visit.readPending == pending and pending.step == step and step.message == message end
  local function without(reason)
    if read.optional and reason ~= "cleared" and reason ~= "withheld" and (not pending.accepted or owns(pending, pending.accepted)) then
      -- First of all: a handler the queue has seen stopped twice does not come again, and M.wakeup goes on from this.
      step.missed = true
      logf("debug", "read without an optional record page=%s record=%s reason=%s", tostring(pending.spec.pageId), key, tostring(reason))
      return advance(ui, visit, pending)
    end
    pending.failedAt = key
    pending.failed = tostring(reason) -- from here on M.wakeup ends the read, however often a pass is stopped
    settle(ui, visit, pending)
  end
  local function failed(message, reason)
    if not mine(message) or pending.complete or step.missed then return end
    -- Taken away, or answered by another flight controller, and not left unanswered: it is asked again when there is a link.
    if (reason == "cleared" or reason == "withheld") and (pending.lostLinks or 0) < LOST_LINKS then
      pending.lostLinks = (pending.lostLinks or 0) + 1
      beginAgain(visit, pending, reason)
      return
    end
    if part and reason == "max_retries" and (step.lost or 0) < pending.msp.MARKER_COUNT then
      logf("debug", "part %d of %s not answered, asked again behind another question", step.item, key)
      pending.step = { index = step.index, item = step.item, lost = (step.lost or 0) + 1 }
      return M.admit(ui)
    end
    without(reason)
  end
  if not api or type(api.minimum) ~= "number" then return without("no_api") end
  if step.marker then
    local function passed(message)
      if not mine(message) then return end
      owed[api.command] = nil
      pending.step = { index = step.index, item = step.item, lost = step.lost }
      M.admit(ui)
    end
    local message = { command = step.marker, isWrite = false, fresh = true, maxRetries = 0, simulatorResponse = {}, sendIf = mine,
      processReply = passed, errorHandler = function(message, reason) if reason == "refused" then passed(message) else failed(message, reason) end end }
    queue:add(message)
    step.message = message
    return
  end
  local payload = read.payload
  if type(payload) == "function" then payload = payload(pending.records, step.item) end
  local message = {
    command = api.command,
    payload = payload,
    isWrite = false,
    -- From the flight controller itself: a kept reply goes by the profile the telemetry says, which can be a step behind.
    fresh = api.profile and pending.spec.profile ~= nil or nil,
    timeout = read.timeout,
    maxRetries = part and 0 or nil,
    completeOnErrorReplyAttempt = read.refused and 1 or nil,
    retryOnErrorReply = pending.afterSave and read.retryOnErrorReply or nil,
    simulatorResponse = api.simulatorResponse,
    sendIf = mine,
    errorHandler = failed,
    processReply = function(message, buf)
      if part and owed[api.command] == step then owed[api.command] = nil end
      if not mine(message) then return end
      if pending.complete then return settle(ui, visit, pending) end
      if not owns(pending, message) then return failed(message, "cleared") end
      if step.missed then return advance(ui, visit, pending) end
      if api.profile and not read.anyProfile and switched(ui, visit, pending) then return end
      local parsed
      if message.__errorReply then
        -- The flight controller has said no: an answer where the description names it as one.
        parsed = read.refused
        if not parsed then return failed(message, "refused") end
      else
        parsed = type(buf) == "table" and #buf >= api.minimum and (not api.complete or api.complete(buf)) and api.parse(buf)
        if type(parsed) ~= "table" then return failed(message, "malformed") end
      end
      if read.count then
        local list = pending.records[key] or {}
        list[step.item] = parsed
        pending.records[key] = list
      else
        pending.records[key] = parsed
      end
      if not read.once then pending.accepted = message end
      advance(ui, visit, pending)
    end,
  }
  if part then owed[api.command] = step end
  queue:add(message)
  step.message = message
end

local function saves()
  local tasks = _G.rfsuite.tasks
  return tasks and tasks.savePipeline
end

--- Is a save of this page under way, or its outcome not taken yet?
function M.isSaving(spec)
  local shared = saves()
  return shared ~= nil and ((shared.run ~= nil and shared.run.desc.pageId == spec.pageId) or shared.pending[spec.pageId] ~= nil)
end

-- What a read that was asked for does to the page as it begins: the loading view, and the values changed before it go.
local function open(ui, visit, pending)
  if not pending.opens then return end
  ui.dirty, ui.loading, ui.progress = false, true, 0
  visit.readComplete = false
  redraw(visit)
  pending.opens = false
end

--- Begin a read. `auto`: nobody asked for it, so the page stays up and what the pilot changes meanwhile stands; else the
-- loading view is shown, and changed values go (M.reload for the pilot's own).
function M.read(ui, spec, auto)
  local visit = ui.runtime
  if visit.readPending then return false, "read_pending" end
  if M.isSaving(spec) then return false, "busy" end
  if type(_G.rfsuite.session) ~= "table" or not runtime() then return false, "msp_runtime_unavailable" end
  local pending = begin(spec, auto == true, visit.needsRead)
  -- First of all: from here on M.wakeup brings the read to its end, wherever this is stopped.
  visit.readPending = pending
  visit.readFailed, visit.needsRead = false, nil
  open(ui, visit, pending)
  logf("debug", "read begins page=%s auto=%s", tostring(spec.pageId), tostring(auto == true))
  M.admit(ui)
  return true
end

--- May the pilot reload? Not while a read or a save is under way or its notice stands. For a page that does something before it reads.
function M.canReload(ui, spec)
  local shared = saves()
  return not (ui.runtime.readPending or M.isSaving(spec) or shared and (shared.outcome or shared.run and not shared.run.background))
end

--- The pilot's Reload.
function M.reload(ui, spec)
  if not M.canReload(ui, spec) then return false, "busy" end
  return M.read(ui, spec, false)
end

--- Once a pass, from the page's wakeup: takes what a save has left, goes on with a read, and begins one where the page has
-- none, where its record has gone, or where another profile is active and nothing on the page is changed.
function M.wakeup(ui, spec, requestRebuild)
  local visit = ui.runtime
  visit.requestRebuild = requestRebuild or visit.requestRebuild
  local shared = saves()
  if shared and not shared.run and shared.pending[spec.pageId] then
    local pipeline = req("tasks/msp/save_pipeline.lua")
    if pipeline then pipeline.takeResult(spec.pageId) end
  end
  if M.isSaving(spec) then return end
  local pending = visit.readPending
  if pending then
    open(ui, visit, pending)
    if pending.complete or pending.failed then settle(ui, visit, pending)
    elseif pending.step.missed then advance(ui, visit, pending)
    elseif not switched(ui, visit, pending) then
      local step, queue = pending.step, pending.msp.getState().queue
      -- Its handler was stopped each time it was called, and is not called again: the request is owed once more.
      if step.message and queue and not queue:holds(step.message) then step.message = nil end
      M.admit(ui)
    end
    return
  end
  if visit.readFailed or visit.nothingToSave then return end
  if visit.record == nil then return M.read(ui, spec, false) end
  if spec.connectReads and not visit.needsRead then takeOver(ui, spec) end
  if visit.needsRead or not stands(ui, spec) then return M.read(ui, spec, true) end
  -- Read before the flight controller had said who it is: a save would be refused. Read once more now that it has.
  local msp = runtime()
  local id = msp.getState().link and msp.getState().link.id
  if id ~= nil and visit.idRead ~= id and not ui.dirty and msp.pageReadNeedsRefresh and msp.pageReadNeedsRefresh() then
    visit.idRead = id
    return M.read(ui, spec, true)
  end
  local live = changedProfile(spec, visit)
  if live == visit.readProfile then visit.live = live or visit.live -- it has caught up with what the flight controller had said
  elseif live and not ui.dirty then M.read(ui, spec, false) end
end

local function said(text)
  if type(text) == "function" then return text() end
  return text
end

--- For getViewState: the loading view, the sentence of a failed read, or nothing. The first read begins here, as the page is
-- not built before it; `requestRebuild` is noted after that, since this build shows it already. `text` and `heading` are the
-- strings, or functions that answer them: the host asks before every build, and mostly neither is shown.
function M.view(ui, spec, requestRebuild, text, heading)
  local visit = ui.runtime
  if visit.record == nil and not (visit.readPending or visit.readFailed or visit.nothingToSave or M.isSaving(spec)) then M.read(ui, spec, false) end
  visit.requestRebuild = requestRebuild
  -- Also while the save of an earlier visit has to end first: the page has no values to show before the read.
  if ui.loading or (visit.record == nil and not visit.readFailed and not visit.nothingToSave) then return "loading", function() return (ui.progress or 0) / 100 end, said(text) end
  if visit.readFailed then return "failed", nil, said(heading) end
end

--- The profile the values on the page were read from, which a changed value keeps after a switch; before that the active one.
function M.profile(ui, spec)
  if ui.runtime and ui.runtime.readProfile then return ui.runtime.readProfile end
  if not spec.profile then return nil end
  local Profile = req("lib/profile.lua")
  return spec.profile == "rate" and Profile.getActiveRateProfile(1) or Profile.getActivePidProfile(1)
end

--- The API version of the flight controller the values on the page were read from. The session's own is "0" while the link is
-- away, and a page with a change stays up then: a list that depends on the version would be another one, under the same values.
-- It goes by the page's own read, not by a record of a connect task (`connectReads`): no such page asks for it.
function M.apiVersion(ui)
  return ui.runtime and ui.runtime.readVersion
end

--- May the page be saved now? The second value is the reason the notice shows.
function M.canSave(ui, spec)
  local visit = ui.runtime
  if not visit or visit.readPending or not visit.readComplete or M.isSaving(spec) then
    return false, visit and visit.nothingToSave or nil
  end
  if not stands(ui, spec) then return false end
  -- With no news from the telemetry the save asks the flight controller itself, before each write.
  local live = changedProfile(spec, visit)
  if live and live ~= visit.readProfile then return false, "profile_changed" end
  return true
end

--- May a control change a value? `token`: the read the control was drawn for (`ui.runtime.readToken`), as LVGL keeps
-- controls beyond it.
function M.canEdit(ui, spec, visit, token)
  if ui.runtime ~= visit or token == nil or visit.readToken ~= token or runtime().getState().lastArmed == true then return false end
  if M.canSave(ui, spec) then return true end
  -- Behind a stored save, until it is read back, and behind Continue while the flight controller restarts: what was saved is
  -- stored, and what is changed now stays over the read (finish).
  local pending = visit.readPending
  if visit.record == nil or not (visit.needsRead or pending and pending.afterSave) then return false end
  local run = (saves() or {}).run
  return run == nil or run.desc.pageId ~= spec.pageId or run.saved == true and run.dismissed == true
end

--- A control's `set` that takes a change only where canEdit says so, for the read it is drawn for. `false`: not taken.
function M.setter(ui, spec, set)
  local visit, token = ui.runtime, ui.runtime.readToken
  return function(...)
    if not M.canEdit(ui, spec, visit, token) then return false end
    set(...)
  end
end

-- What the pipeline asks the flight controller and the telemetry around a write that lands on the active profile.
local function profileCheck(ui, spec)
  local visit = ui.runtime
  return spec.profile and { expected = visit.readProfile, kind = spec.profile, live = function() return changedProfile(spec, visit) end } or nil
end

--- One write of a save: the record `name` with these values.
function M.step(ui, spec, name, data)
  local api = M.api(ui, name)
  return { label = "MSP_SET_" .. string.gsub(string.upper(name), "^GET_", ""), command = api.writeCommand, readCommand = api.readsBack and api.command or nil, readSkip = api.readSkip,
    profileCheck = api.profile and profileCheck(ui, spec) or nil, payload = api.buildWritePayload(data) }
end

--- Did a save end half way behind a write of this record? What was read is no base for a comparison then: a page that writes,
-- or asks for a restart, only where something differs does it in any case. `command`: for a record that is written by
-- another command than the one of its own API file.
function M.unstored(ui, name, command)
  local pipeline = req("tasks/msp/save_pipeline.lua")
  return pipeline ~= nil and pipeline.unstored(command or M.api(ui, name).writeCommand)
end

--- Save the one record of the page: what was read, with the values of the page over it, or those `merge(data)` puts there.
-- `reboot`: true, or "changed" for a record that the firmware takes over only as it starts: then where the bytes differ.
-- `publish(session, data)` as in M.save, with the record as it was written.
function M.saveRecord(ui, spec, merge, reboot, publish)
  local own = ownRecord(spec)
  if not ui.runtime.record or not own then return false, "loaded_data_missing" end
  local data = copy(ui.runtime.record, {})
  if merge then merge(data) else copy(ui.config, data) end
  local step = M.step(ui, spec, own, data)
  if reboot == "changed" then
    local read = M.api(ui, own).buildWritePayload(ui.runtime.record)
    reboot = M.unstored(ui, own)
    for i = 1, #step.payload do reboot = reboot or step.payload[i] ~= read[i] end
  end
  return M.save(ui, spec, { reboot = reboot, publish = publish and function(session) publish(session, data) end, steps = { step } })
end

--- What the page shows is stored now: it is read again before it is shown or saved once more. M.save says so by itself; a
-- page that writes on a way of its own says it here.
function M.stored(ui)
  local visit, page = ui.runtime, runtime().getState().pageVisit
  -- For the header's Save, which waits until the page has read back (ui/home.lua, saveHeld), or has given the read up.
  if page then
    page.readsBack = function()
      local pending = ui.runtime == visit and visit.readPending
      return ui.runtime == visit and (visit.needsRead == true or pending and pending.afterSave == true) or false
    end
  end
  ui.dirty = false
  visit.readComplete = false
  visit.needsRead = true -- last: from here on a change counts again, and nothing may take it back
end

--- Hand the page's save to the pipeline. What every page does behind it is done here, for the visit and the read it belongs
-- to: stored values are read again before they are shown or saved once more. `desc.publish(session)` tells the rest of the
-- suite of them, also where the page has been closed meanwhile, but only on the flight controller they were written to.
function M.save(ui, spec, desc)
  local pipeline = req("tasks/msp/save_pipeline.lua")
  if not pipeline then return false, "msp_runtime_unavailable" end
  local visit, token = ui.runtime, ui.runtime.readToken
  local onSaved, onDone, publish = desc.onSaved, desc.onDone, desc.publish
  local session, link = _G.rfsuite.session, runtime().getState().link
  local id = session.mcu_id
  local function tell()
    local state = runtime().getState()
    local now = state.link
    if publish and _G.rfsuite.session == session and state.lastConnected == true and now and now.up and now.cleaned
      and now.id == id and state.values.mcuId == id and session.mcu_id == id and (id ~= nil or now == link) then publish(session) end
  end
  local function mine() return ui.runtime == visit and visit.readToken == token end
  local function stored()
    if spec.stored then spec.stored(ui) end
    M.stored(ui)
  end
  desc.pageId = spec.pageId
  desc.invalidateSessionKeys = spec.shared or { spec.key }
  desc.profileCheck = desc.profileCheck or profileCheck(ui, spec)
  desc.onSaved = function()
    tell()
    if onSaved then onSaved() end
    if mine() then stored() end
  end
  desc.onDone = function(result)
    if result.saved then tell() end -- stopped in onSaved, it is made good here
    if onDone then onDone(result) end
    if not mine() then return end
    -- Only where it was not said yet. The outcome of a save behind Continue comes when the restart is over, and what was
    -- changed since the save was stored is not.
    if result.saved and not visit.needsRead then stored() end
    redraw(visit)
  end
  return pipeline.start(desc)
end

return M
