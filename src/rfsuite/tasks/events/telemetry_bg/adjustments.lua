-- Announce in-flight adjustments: which function the pilot is changing, and its new value.
--
-- The flight controller reports an active adjustment in the custom telemetry stream as a
-- function id and a value (`AdjF` / `AdjV`, published by the `ADJ` row of the sensor table).
-- Nothing read them until now, and the switch that turns this on has been in Settings since
-- before it had an effect: `audio_events.adjustment_events`.
--
-- The pair is not read back from the radio's sensor list. The decoder in the same Lua state
-- holds the last pair it decoded as `rfsuite.adjustmentReport` (`decAdjFunc` in
-- lib/rf2tlm_sensors.lua), so the teller needs no `getValue` per pass and no AdjF/AdjV row on the
-- model's telemetry page; the two sensors are still published for everything else that shows them.
--
-- It runs on the telemetry pass rather than as an event runner of its own, for the same reason
-- `smart.lua` beside it does: what it reads is what the drain has just decoded, so any other
-- placement would be reading one pass behind. Its hosts load it only while the switch is on.
--
-- The recordings are in the sound pack -- `SOUNDS/rf/<locale>/inflight/` -- and are resolved
-- through `lib/audio_playback.lua`, which owns the locale folders and the level, and which
-- `lib/audio.lua` plays through as well. Only that module: a Lua state that runs the teller and
-- no dashboard -- the background function script -- does not load the rest of the announcements.
-- It is loaded LAZILY, on the first announcement rather than on the first pass, so a model that
-- never touches an adjustment never pays for it.

-- The telemetry task can load this file directly while a widget reaches it through the module
-- memoizer. loadScript creates a fresh table each time, so the Lua state's root owns this one
-- teller explicitly. Navigation and adjustment reports then share both the pending selection
-- and the report state, whichever loader arrived first.
local root = _G.rfsuite
if root and type(root.adjustmentAnnouncer) == "table" then return root.adjustmentAnnouncer end
local M = {}

local Audio = nil

-- The memoizer FIRST, so a host that has one hands over the instance it already holds -- and
-- the plain loader when it does not, or when it answers with nothing. Taking the memoizer's
-- answer as final was the first version of this and it is wrong in a way that is invisible on
-- a working card: a host without the memoizer would get nil for ever.
local function requireModule(path)
  local req = _G.rfsuite and _G.rfsuite.require
  if type(req) == "function" then
    local ok, mod = pcall(req, path)
    if ok and type(mod) == "table" then return mod end
  end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

-- How long the value has to stand still before it is announced. A pilot sweeping a pult would
-- otherwise start an announcement per step and finish none of them.
local SETTLE_SECONDS = 1.0
M.SELECTION_SETTLE_MS = 700

-- The function ids are the FIRMWARE's, `src/main/fc/rc_adjustments.h`, not a copy of the
-- sibling project's table -- which stops at 75 and therefore never announced the seven
-- governor and battery adjustments the firmware has carried since.
--
-- Each entry is the sequence of word files to play from `adj/`, for an id that has no recording of
-- its whole name (`nameFile` below). An id with neither is announced by its value alone rather than
-- by something else.
--
-- Ids 1-4 are the profile switches and 82 is the battery profile. They have no entry here and
-- are not announced at all, value included (SPOKEN_ELSEWHERE below): the suite already announces
-- a PID or rate profile change through its own `pid_profile` / `rate_profile` settings and a
-- battery profile change through `battery_profile`, and a second voice for the same event is
-- worse than none.
local ADJUSTMENTS
local function adjustmentWords(id)
  if not ADJUSTMENTS then
    local words = requireModule("tasks/events/telemetry_bg/adjustment_words.lua")
    if type(words) ~= "table" then error("adjustments.lua: word table missing", 0) end
    ADJUSTMENTS = words
  end
  return ADJUSTMENTS[id]
end

-- The firmware leaves 1-4 out of its report (`updateAdjustmentData` in `fc/rc_adjustments.c`),
-- but it does report 82, so without this the battery profile would be spoken twice: the value
-- here and the pack's capacity by `lib/audio.lua`.
local SPOKEN_ELSEWHERE = { [1] = true, [2] = true, [3] = true, [4] = true, [82] = true }

-- Every adjustment the firmware reports by a name also has the whole name as one recording, in the
-- Configurator's wording for the language (`inflight/fn/<id>.wav`), so what is spoken is what the
-- screen shows. Ids 5-29, 32-81, 83 and 84: the firmware keeps 30 and 31 as numbers without
-- a function, and the selectors are spoken elsewhere. The word table is the fallback for those two.
local function nameFile(id)
  id = tonumber(id)
  if id == nil or id ~= math.floor(id) or id < 5 or id > 84 or id == 30 or id == 31 or id == 82 then return nil end
  -- A telemetry value can arrive as a float; 14.0 must still name 14.wav.
  return string.format("inflight/fn/%d.wav", math.floor(id))
end

local function speakName(audio, id)
  local file = nameFile(id)
  if file then audio.playEventFile(file); return true end
  local words = adjustmentWords(id)
  if words == nil then return false end
  for i = 1, #words do audio.playEventFile("adj/" .. words[i] .. ".wav") end
  return true
end

local state = {
  functionId = nil,
  value = nil,
  idleSeen = false,
  functionChanged = false,
  valueChanged = false,
  changedAt = nil,
  heldId = nil,
  heldValue = nil,
  forgetAt = 0,
}

-- The flight controller reports an adjustment for 3 s, so this long after a lost link, with a margin, the
-- one that was standing then is over in any case.
local REPORT_OVER_SECONDS = 5.0

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, v = pcall(getTime)
    if ok and type(v) == "number" then return v / 100 end
  end
  return 0
end

local function enabled()
  local root = _G and _G.rfsuite
  local prefs = root and root.preferences
  local events = prefs and prefs.audio_events
  return events ~= nil and events.adjustment_events == true
end

-- The teller's log lines, under the decoder's rules (tasks/events/telemetry_bg/drain.lua): each
-- names the Lua state that wrote it, and the level is asked once a second from a clock reading
-- the pass already takes, so a pass between two asks pays one comparison. debug says what the
-- flight controller reported and whether it was spoken, and if not, why; trace adds the teller's
-- state on every pass that is waiting for something.
local LOG_TAG = "rfsuite.adjust"
local Log = nil
local logCheckAt = 0
local debugOn = false
local traceOn = false
local hostName = "tool"

local seenLevel = nil
local seenLog = nil

local function refreshLog(now)
  logCheckAt = now + 1.0
  local root = _G.rfsuite
  local L = root and root.Log
  local prefs = root and root.preferences
  local general = prefs and prefs.general
  local level = general and general.debug_level
  if level == seenLevel and L == seenLog then return end
  seenLevel, seenLog = level, L
  if type(L) ~= "table" or type(L.wanted) ~= "function" or type(L.emitf) ~= "function" then
    Log, debugOn, traceOn = nil, false, false
    return
  end
  Log = L
  debugOn = L.wanted("debug") == true
  traceOn = debugOn and L.wanted("trace") == true
  local decoder = root.telemetryDecoder
  if type(decoder) == "table" and type(decoder.host) == "function" then
    hostName = decoder.host()
  elseif type(root.decoderHost) == "string" then
    hostName = root.decoderHost
  end
end

local function logf(level, fmt, ...)
  if not Log then return end
  pcall(Log.emitf, LOG_TAG, level, "%s: " .. fmt, hostName, ...)
end

-- The last pair logged as reported, so a report is logged once when it arrives rather than on
-- every pass it stands.
local loggedId, loggedValue = nil, nil

-- A teller loaded while announcements are on and the decoder holds a 0 starts as one that has
-- already read it: nothing is being adjusted, so the next report is the pilot's. Its host does not
-- wake it on the pass that loads it, and a report decoded on the next one would otherwise be its
-- first reading -- joined. Not while they are off (the in-flight overlay loads it for its own
-- speech): its wakeup reads nothing then, and a report standing when they are switched on is joined.
do
  local report = root and root.adjustmentReport
  if enabled() and type(report) == "table" and report[1] == 0 then state.idleSeen = true end
end

-- Resolved on the first announcement rather than on the first pass, and NOT latched on a
-- failure. A latch here would trade one missed load -- the module not reachable yet on an early
-- pass -- for a teller that is silent for the rest of the session with nothing to say so. The
-- retry costs nothing that matters: it is reached once per announced adjustment, and on any host
-- with the require memoizer the second call is a table lookup.
local function ensureAudio()
  if Audio then return Audio end
  local mod = requireModule("lib/audio_playback.lua")
  if type(mod) == "table" and type(mod.playEventFile) == "function" then
    Audio = mod
  end
  return Audio
end

-- One replaceable selection belongs to the same teller as AdjF/AdjV. Nothing is handed to the
-- firmware queue until it has rested; a newer focus drops the pending words, so a quick walk
-- across a list cannot leave a chain of obsolete names behind it. Ticks are supplied by the
-- caller, which also makes the settle boundary independent of the telemetry task's cadence.
local selection = nil
local selectionOwner = nil
-- One recording per group, with the group title the screen shows.
local GROUP_WORDS = {
  cyclic = "inflight/group/cyclic.wav", roll = "inflight/group/roll.wav", pitch = "inflight/group/pitch.wav",
  yaw = "inflight/group/yaw.wav", governor = "inflight/group/governor.wav", filter = "inflight/group/filter.wav",
  cross = "inflight/group/cross.wav", rates = "inflight/group/rates.wav", rescue = "inflight/group/rescue.wav",
  acc = "inflight/group/acc.wav", other = "inflight/group/other.wav"
}

local function allowed(audio)
  return audio ~= nil and (type(audio.adjustmentAllowed) ~= "function" or audio.adjustmentAllowed())
end

local function tone(audio)
  if audio and type(audio.playRawFile) == "function" then audio.playRawFile("/SOUNDS/rf/beep.wav") end
end

function M.select(owner, kind, id, value, ticks)
  selectionOwner = owner
  selection = { owner = owner, kind = kind, id = id, value = value,
    at = ticks + (kind == "value" and 0 or M.SELECTION_SETTLE_MS / 10) }
end

function M.cancelSelection(owner)
  if selectionOwner ~= owner then return end
  selection, selectionOwner = nil, nil
end

function M.endFeedback()
  local audio = ensureAudio()
  if allowed(audio) then tone(audio) end
end

-- Session feedback replaces unsettled selection speech and shares its enable/alarm guards.
local function sessionFeedback(owner, file)
  selectionOwner, selection = owner, nil
  if not enabled() then return end
  local audio = ensureAudio()
  if not allowed(audio) then return end
  audio.playEventFile(file)
end

function M.profile(owner, number)
  selectionOwner, selection = owner, nil
  if _G.rfsuite and _G.rfsuite.inflightProfileJob then return end
  if not enabled() then return end
  local audio = ensureAudio()
  if not allowed(audio) then return end
  audio.playEventFile("evt/profile.wav")
  if type(audio.playNumber) == "function" then audio.playNumber(number, 0) end
end

function M.pause(owner) sessionFeedback(owner, "inflight/paused.wav") end
function M.resumed(owner) sessionFeedback(owner, "inflight/resumed.wav") end

function M.selectionTick(ticks)
  if selection == nil or ticks < selection.at then return false end
  local pending = selection
  selection = nil
  if not enabled() then return false end
  local audio = ensureAudio()
  if not allowed(audio) then
    if debugOn then logf("debug", "selection %s %s not spoken: audio does not allow it now",
      tostring(pending.kind), tostring(pending.id)) end
    return false
  end
  if debugOn then logf("debug", "selection %s %s spoken%s", tostring(pending.kind), tostring(pending.id),
    pending.value ~= nil and (", value " .. tostring(pending.value)) or "") end
  if pending.kind == "value" then audio.playEventFile("inflight/selected.wav") end
  if pending.kind == "group" then
    local file = GROUP_WORDS[pending.id]
    if file then audio.playEventFile(file) else tone(audio) end
    return true
  end
  if not speakName(audio, pending.id) then tone(audio) end
  if pending.kind == "value" and pending.value ~= nil and type(audio.playNumber) == "function" then
    audio.playNumber(pending.value, 0)
  end
  return true
end

local function announce()
  if SPOKEN_ELSEWHERE[state.functionId] then
    if debugOn then logf("debug", "function %s not spoken: a profile announcement says it",
      tostring(state.functionId)) end
    return
  end
  local audio = ensureAudio()
  if not allowed(audio) then
    if debugOn then logf("debug", "function %s value %s not spoken: audio does not allow it now",
      tostring(state.functionId), tostring(state.value)) end
    return
  end
  if debugOn then logf("debug", "function %s value %s spoken%s", tostring(state.functionId),
    tostring(state.value), state.functionChanged and " with its name" or ", value only") end
  if state.functionChanged and audio then speakName(audio, state.functionId) end
  -- Through the audio module only, so the value is spoken at the same level as the words before
  -- it. Without the module there is no level to speak it at, and no words either: a bare number
  -- at the radio's own volume is not said.
  if audio and type(audio.playNumber) == "function" then
    audio.playNumber(state.value or 0, 0)
  end
end

function M.wakeup()
  if not enabled() then return end
  local now = nowSeconds()
  if now >= logCheckAt then refreshLog(now) end
  -- The report is logged before the selection below can hold the teller back, so an adjustment
  -- reported while a selection is being spoken is still in the log, with the reason it waits.
  local suite = _G.rfsuite
  local report = suite and suite.adjustmentReport
  if debugOn and type(report) == "table" and report[1] ~= nil and report[2] ~= nil
      and (report[1] ~= loggedId or report[2] ~= loggedValue) then
    loggedId, loggedValue = report[1], report[2]
    logf("debug", "report: function %s value %s%s", tostring(report[1]), tostring(report[2]),
      selection ~= nil and report[1] ~= 0 and ", waits: a selection is being spoken" or "")
  end
  -- The first report decoded after a lost link (M.linkLost): the one that stood when it went, a 0 or
  -- another flight controller's, or a new one. Looked at before the selection can hold the teller back:
  -- one that waited until its time was over would be taken for a new one.
  if state.heldId ~= nil and type(report) == "table" and report[1] ~= nil and report[2] ~= nil then
    local same = report[1] == state.heldId and report[2] == state.heldValue
    if same and now < state.forgetAt then
      -- Put away again: left standing it would be taken for a new one once the time is over, where the
      -- link goes again or the 0 that ends it is never received.
      suite.adjustmentReport, report = nil, nil
      if traceOn then logf("trace", "function %s value %s put away: it stood when the announcements started afresh",
        tostring(state.heldId), tostring(state.heldValue)) end
    else
      if same or report[1] == 0 then state.functionId = nil end
      state.heldId = nil
    end
  end
  if M.selectionTick(now * 100) then return end
  if selection ~= nil then
    if traceOn then logf("trace", "waiting: a selection is pending") end
    return
  end

  if type(report) ~= "table" then return end
  local functionId, value = report[1], report[2]
  if functionId == nil or value == nil then return end

  -- Nothing is being adjusted. Do not announce, and do not remember it as a change either --
  -- the flight controller reports 0 between adjustments, and announcing that would put a
  -- spurious "0" after every one of them.
  if functionId == 0 then
    state.idleSeen = true
    -- Nothing read since a lost link but this: the name is due again.
    if state.value == nil then state.functionId = nil end
    return
  end

  -- The firmware reports an adjustment for 3 s after it was made, and 0 otherwise. A first
  -- reading that is not 0 is therefore an adjustment made just before this teller started or
  -- was reset, often one another Lua state's teller has already announced (the tool opening,
  -- the background function script starting, or the widget taking over from it) -- and it is
  -- joined rather than announced. Once a 0 has been read, nothing was being adjusted, so the
  -- next report is the pilot's: in the widget and the tool that is the first adjustment after
  -- every connect, since their teller is reset at each disconnect.
  if state.functionId == nil and not state.idleSeen then
    state.functionId, state.value = functionId, value
    if debugOn then logf("debug", "function %s value %s joined without speaking: it was standing when this teller started",
      tostring(functionId), tostring(value)) end
    return
  end

  if functionId ~= state.functionId then
    state.functionId = functionId
    state.functionChanged = true
    state.changedAt = now
  end
  if value ~= state.value then
    state.value = value
    state.valueChanged = true
    state.changedAt = now
  end

  if traceOn and state.changedAt and (now - state.changedAt) < SETTLE_SECONDS then
    logf("trace", "waiting: function %s value %s settles in %s s", tostring(state.functionId),
      tostring(state.value), string.format("%.1f", SETTLE_SECONDS - (now - state.changedAt)))
  end
  if state.changedAt and (now - state.changedAt) >= SETTLE_SECONDS then
    state.changedAt = nil
    if state.functionChanged or state.valueChanged then
      announce()
    end
    state.functionChanged = false
    state.valueChanged = false
  end
end

function M.reset()
  selection, selectionOwner = nil, nil
  state.functionId = nil
  state.value = nil
  state.idleSeen = false
  state.functionChanged = false
  state.valueChanged = false
  state.changedAt = nil
  state.heldId, state.heldValue = nil, nil
  state.forgetAt = 0
end

--- The link was lost, so the next one may be another flight controller, or the same flight going on.
--
-- The last adjustment is forgotten, and the first one on the next link is announced even where it
-- repeats it. One that was still being reported as the link went is held until a 0 is read or
-- REPORT_OVER_SECONDS have gone by: reported unchanged after a dropout it is the same one and says
-- nothing, while a different one is new. What is held is the report itself, not what the teller read
-- last: a selection being spoken can have kept the teller from reading it.
function M.linkLost()
  local suite = _G.rfsuite
  local report = suite and suite.adjustmentReport
  if type(report) ~= "table" then report = nil end
  selection, selectionOwner = nil, nil
  if state.heldId ~= nil and report == nil then return end -- gone again before anything was reported
  if report and report[1] ~= nil and report[1] ~= 0 and (state.functionId ~= nil or enabled()) then
    -- The same report, held already and its time not over: the link went again before the teller had read it. The
    -- time runs on from the first loss.
    local now = nowSeconds()
    if report[1] ~= state.heldId or report[2] ~= state.heldValue or now >= state.forgetAt then
      state.forgetAt = now + REPORT_OVER_SECONDS
    end
    -- Put away, so that what stands there next was decoded after the loss. What the teller read last goes only
    -- once the report is held: until then that is what keeps a report it had read from being taken for a new
    -- one where the call is stopped in between.
    suite.adjustmentReport = nil
    state.heldId, state.heldValue = report[1], report[2]
    state.functionChanged, state.valueChanged, state.changedAt = false, false, nil
    -- The function is kept only where the teller had read it: the name of another one is still to be said.
    if state.functionId ~= report[1] then state.functionId = nil end
    state.value, state.idleSeen = nil, true
    if debugOn then logf("debug", "function %s value %s held: it stood when the announcements started afresh",
      tostring(report[1]), tostring(report[2])) end
    return
  end
  M.reset()
  -- Read before the first report of the next link can take its place: nothing was being adjusted.
  if report and report[1] == 0 then state.idleSeen = true end
end

if root then root.adjustmentAnnouncer = M end
return M
