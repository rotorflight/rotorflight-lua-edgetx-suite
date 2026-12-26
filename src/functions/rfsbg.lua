-- Background decoder for the flight controller's custom telemetry, as a special function.
--
-- The same drain the dashboard and the service widget run, moved into the radio's script
-- state. What that buys is the billing: a widget call is cut off at a fixed instruction count,
-- while a call in the script state is yielded when it has held the interpreter for one task
-- period and resumed on the next turn. So this host decodes every frame it pops, where a
-- widget pass has to leave the older half of a backlog behind.
--
-- It publishes a moving counter in a shared-memory slot while it runs, and the suite's own
-- passes read that and step aside. Nothing here is required: a radio without the special
-- function, or one where the script has stopped, is a radio where the widget drains exactly
-- as it always did.
--
-- Install it as a special function: FUNC_PLAY_SCRIPT on a switch that is always on, with the
-- repetition set to zero so that run() is called on every cycle rather than once per switch
-- edge. tasks/events/onconnect/tasks/function_script.lua does that at connect.

local BASE_PATH = "/SCRIPTS/RFSUITE/core/"

local Log = nil
local LogSink = nil
local Preferences = nil
local Drain = nil
local Adjustments = nil
local initialized = false

-- Tasks read their settings from rfsuite.preferences, and that table belongs to one Lua state.
-- Looked at on an interval so a setting changed in the configuration tool takes effect without
-- a restart, and read again only when the file can be shown to have moved (refreshPreferences
-- below). It is not held back while the model is armed: a read that is yielded rather than
-- killed costs nothing that matters here.
local PREFERENCES_INTERVAL_SECONDS = 30

-- How often the heap figure goes into the step file below. It is the figure the whole arrangement has to be
-- judged on: the firmware sums the script state and the widget state against one Lua memory
-- ceiling, so work moved from one to the other relieves nothing by itself.
local HEAP_REPORT_INTERVAL_SECONDS = 30

-- How often the state line is written: the same five seconds as the dashboard's and the tool's,
-- so the files of one run can be read against each other. It goes to the log only; the step
-- file keeps the slower cadence above, because every step is a write to the card.
local STATE_LINE_INTERVAL_SECONDS = 5

-- The card sink takes the longer of its two flush cadences here, unconditionally.
--
-- Its argument only chooses between two intervals and never stops the writing, and this state
-- cannot observe arming without loading the sensor module. That is not a free read: nothing else
-- in the script state pulls lib/sensors.lua in, so asking it here would put a second module into
-- a state the firmware bills against the same Lua memory ceiling as every widget -- to choose ten
-- seconds over three. A script that is called on every radio cycle should not be the thing that
-- asks the card for more, so it takes the conservative interval always.
local USE_LONG_FLUSH_CADENCE = true

-- How long the dashboard widget's heartbeat may stand still before this script writes down that
-- it has stopped. The widget bumps it from refresh() on screen and from background() off it -- on
-- another screen page or behind one of the radio's menu pages -- so it stands still only while the
-- radio is not calling the widget at all. It has to outlast the slowest legitimate gap, and a build
-- pass is long, so it is generous: what is being recorded is a widget that is GONE, not one that is
-- busy.
local WIDGET_STALE_SECONDS = 3.0

local lastPreferencesLoad = nil
local lastPreferencesStamp = nil
local lastReloadSeqs = nil
local ModelPreferences = nil
local lastHeapReport = nil
local lastStateLine = nil
local widgetValue = nil
local widgetMovedAt = nil
local widgetWasMoving = false
local widgetReported = false

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, v = pcall(getTime)
    if ok and type(v) == "number" then return v / 100 end
  end
  return 0
end

-- The suite's own memoizer where this state already has one, and a plain load where it does
-- not. Nothing else of the suite runs in the script state today -- the configuration tool has
-- a state of its own -- so the memoizer is normally the one init() below has just loaded.
local function loadModule(path)
  local req = _G.rfsuite and _G.rfsuite.require
  if type(req) == "function" then
    local ok, mod = pcall(req, path)
    if ok and type(mod) == "table" then return mod end
  end
  local chunk = loadScript(BASE_PATH .. path, (_G.rfsuite and _G.rfsuite.loadMode) or "bt")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

-- A step of this script that failed is tried again, and logged once when it starts failing and
-- once when it works again.
--
-- An error that reaches the radio ends this script: the radio shows the Lua error and does not
-- run it again until the scripts are reloaded. The frames are checked before a script sees them,
-- so what is left to raise is mostly an error that does not come from a frame, such as an
-- allocation that fails, which any line can meet. (Past the firmware's Lua memory ceiling the radio
-- closes every script instead, and no pcall catches that.) So the start, the decode, the teller and
-- the rest of the pass each run protected (pass() and run() below), apart, so that one of them
-- failing leaves the others running.
--
-- The streaks are a fixed set of names, so these tables never grow. The error goes to the
-- formatter as an argument rather than joined into the message here, so building the line cannot
-- raise outside the pcall, and a line is marked as said only once it went out: with no logger yet,
-- the next failure tries again.
local stepFailing = { start = false, decoder = false, teller = false, pass = false, ["decoder load"] = false,
  ["settings load"] = false }
local stepFailures = { start = 0, decoder = 0, teller = 0, pass = 0, ["decoder load"] = 0,
  ["settings load"] = 0 }

local function stepDone(name, ok, err)
  local failures = stepFailures[name]
  if ok then
    if failures == 0 then return end
    if stepFailing[name] and Log then
      pcall(Log.emitf, "rfsuite.functions", "info", "background %s recovered after %d failure(s)", name, failures)
    end
    stepFailing[name], stepFailures[name] = false, 0
    return
  end
  stepFailures[name] = failures + 1
  if not stepFailing[name] and Log then
    stepFailing[name] = pcall(Log.emitf, "rfsuite.functions", "warn", "background %s failed, tried again: %s",
      name, err)
  end
end

-- The decoder, loaded by init() below and asked for again after LOAD_RETRY_SECONDS when that
-- load fails, as the teller is (ensureTeller) and as the widget's own tasks ask for the same module
-- (tasks/events/telemetry_bg/tasks.lua). A load can fail without the file being broken: the
-- loader's pcall also catches an error raised while the module's chunk runs, such as an allocation
-- that fails. Kept as missing, this script would run on every cycle for the rest of the session and
-- decode nothing.
--
-- The next attempt is set before this one, and the load is protected here as well: the radio's
-- loadScript answers nil for a file it cannot load, but an allocation that fails outside its parser
-- can still raise, and that must not skip the wait.
local LOAD_RETRY_SECONDS = 1
local drainRetryAt = 0

local function loadDrain(now)
  drainRetryAt = now + LOAD_RETRY_SECONDS
  local ok, mod = pcall(loadModule, "tasks/events/telemetry_bg/drain.lua")
  Drain = ok and mod or nil
  stepDone("decoder load", Drain ~= nil, ok and "not loaded, asked for again every second" or mod)
end

-- The logger and the settings module, loaded by init() below and asked for again in the same way when
-- one of them did not load. Kept as missing, the settings would never be read in this state while the
-- decoder went on: the dashboard then leaves the adjustment announcements to this script, which does not
-- know that they are switched on. A logger that is missing leaves no line saying so.
local settingsRetryAt = 0

-- The settings module with its store. It keeps the store it finds when it loads, so without one it would
-- answer the defaults for the whole session: the store is loaded first, and while it is missing the
-- module counts as not loaded. Not for ever, because an older core has no such module and this script
-- must still run against it.
--
-- This state is the radio's script state, where a call is yielded rather than cut off at an
-- instruction count, so it is one of the two allowed to bring a card written by an earlier
-- release across. Said before the first read of the settings.
local STORE_ATTEMPTS = 3
local storeAttempts = 0

local function loadPreferences()
  -- Through the suite's own loader where it is there, which keeps the module: the settings module asks it
  -- for the store again and gets this one.
  local ok, store = pcall(_G.rfsuite and _G.rfsuite.require or loadModule, "lib/config_store.lua")
  if ok and type(store) == "table" then
    if type(store.allowMigration) == "function" then store.allowMigration() end
  elseif storeAttempts < STORE_ATTEMPTS then
    storeAttempts = storeAttempts + 1
    return nil
  end
  return loadModule("lib/preferences.lua")
end

local function loadSettings(now)
  settingsRetryAt = now + LOAD_RETRY_SECONDS
  if not Log then
    local ok, mod = pcall(loadModule, "lib/log.lua")
    Log = ok and mod or nil
    if Log then pcall(Log.emitf, "rfsuite.functions", "info", "background logger loaded after a failed attempt") end
  end
  if not Preferences then
    local ok, mod = pcall(loadPreferences)
    Preferences = ok and mod or nil
    stepDone("settings load", Preferences ~= nil, ok and "not loaded, asked for again every second" or mod)
  end
end

-- One pass of its own, and no work in it. Every module below pulls in a subtree -- the decoder
-- table, the CRSF multiplexer, the logger, the audio pack resolver -- and the first turn of a
-- freshly loaded script is not the turn to drain a backlog on as well.
local function init()
  if type(_G.rfsuite) ~= "table" or type(_G.rfsuite.require) ~= "function" then
    local chunk = loadScript(BASE_PATH .. "lib/require.lua", "bt")
    if type(chunk) == "function" then pcall(chunk) end
  end

  Log = loadModule("lib/log.lua")
  Preferences = loadPreferences()
  -- Names this Lua state in the decoder's and the teller's log lines. This state has no session
  -- table, so without it they would take it for the tool.
  if type(_G.rfsuite) == "table" then _G.rfsuite.decoderHost = "bg" end
  local now = nowSeconds()
  settingsRetryAt = now + LOAD_RETRY_SECONDS
  if not Preferences then stepDone("settings load", false, "not loaded, asked for again every second") end
  loadDrain(now)
  initialized = true
end

-- The adjustment teller, loaded the first time adjustment announcements are on and never before.
--
-- Not in init() above, for the reason the card sink below is not: the setting is off on a shipped
-- radio, and a module this state never calls should not sit in a heap the firmware bills against
-- the same ceiling as every widget. Read through the preferences this state reloads, so turning
-- it on in the tool takes effect with that reload. The pass that loads it does nothing else with
-- it; a teller that starts then joins whatever report is standing, as one loaded at init would.
--
-- Once loaded it stays; switched off again, the teller itself goes quiet.
--
-- A failed load is asked for again after TELLER_RETRY_SECONDS, not on every cycle and not never:
-- this function runs on every radio cycle, and a load can fail without the file being broken --
-- the loader's pcall also catches an error raised while the module's chunk runs, such as the Lua
-- heap this state shares with every widget running short for a moment.
local TELLER_RETRY_SECONDS = 1
local tellerRetryAt = 0

local function ensureTeller(now)
  if Adjustments ~= nil then
    return Adjustments
  end
  local prefs = _G.rfsuite and _G.rfsuite.preferences
  local events = type(prefs) == "table" and prefs.audio_events or nil
  if not (type(events) == "table" and events.adjustment_events == true) then
    return nil
  end
  if now < tellerRetryAt then
    return nil
  end
  -- Set before the load, so a load that raises rather than answering nil waits as well.
  tellerRetryAt = now + TELLER_RETRY_SECONDS
  Adjustments = loadModule("tasks/events/telemetry_bg/adjustments.lua")
  return nil
end

-- What this state writes to the card is a DEBUG-level record, and it is gated like one.
--
-- The step file is a diagnostic, so it belongs behind the same switch as every other diagnostic
-- in the suite rather than beside it: a subsystem that writes while the configured level says
-- `off` is a surprise, and a surprise in somebody's log directory is a defect however useful the
-- file is. `Log.wanted` is their own predicate for exactly this -- a call site that would pay to
-- build a message asks first.
local function cardRecordWanted()
  if not (Log and type(Log.wanted) == "function") then return false end
  local ok, wanted = pcall(Log.wanted, "debug")
  return ok and wanted == true
end

-- The card sink, loaded the first time it is actually wanted and never before.
--
-- Not in init() above, and that is a memory decision rather than a style one: the module and the
-- session state behind it hold tens of kilobytes in a Lua state the firmware bills against the
-- same ceiling as every widget, both switches are off on a shipped radio, and a pilot who never
-- turns them on should not be paying for it on every flight.
--
-- Once loaded it stays, and it keeps being ticked afterwards whatever the two switches then say.
-- Both are deliberate: Lua cannot give the module back, and a session already open has to be
-- closed, which is the tick's own job.
--
-- The name is this state's own, so its files sit beside the tool's and the widgets' instead of
-- three writers appending to one path.
local function ensureLogSink()
  if LogSink ~= nil then
    return LogSink or nil
  end

  local prefs = _G.rfsuite and _G.rfsuite.preferences
  local general = type(prefs) == "table" and prefs.general or nil
  if not (type(general) == "table" and general.log_to_card == true) then
    return nil
  end
  if not cardRecordWanted() then
    return nil
  end

  LogSink = loadModule("lib/log_sink.lua") or false
  if LogSink and type(LogSink.configure) == "function" then
    LogSink.configure("function")
  end
  return LogSink or nil
end

-- What an fstat that answered, on a settings file that is not there, is recorded as: a card on
-- which the pilot has never saved a setting has no file, and that is a state rather than a
-- failure to look. The service widget records it the same way.
local NO_PREFERENCES_FILE = "absent"

--- The settings file as seen from outside -- its size and modification time -- or nil where
--- that cannot be established because the radio has no fstat. Answers the file's path as well.
--
-- The same two signals the service widget's and the dashboard's re-reads watch: this stamp, and
-- the rotating reload request below. fstat answers the time as a table, so the stamp is built
-- from its fields; the size carries the rest, and every save moves it (lib/config_store.lua pads
-- the generation trailer for exactly that).
local function preferencesStamp()
  if type(fstat) ~= "function" then return nil end
  if type(Preferences.getPath) ~= "function" then return nil end
  local okPath, path = pcall(Preferences.getPath)
  if not okPath or type(path) ~= "string" then return nil end

  local ok, info = pcall(fstat, path)
  if not ok then return nil end
  if type(info) ~= "table" then return NO_PREFERENCES_FILE, path end

  local t = info.time
  if type(t) ~= "table" then
    return tostring(info.size) .. ":" .. tostring(t), path
  end
  return string.format("%s:%s-%s-%s.%s.%s.%s",
    tostring(info.size), tostring(t.year), tostring(t.mon), tostring(t.day),
    tostring(t.hour), tostring(t.min), tostring(t.sec)), path
end

--- Whether a read that returned can be taken as the card's answer for the stamp taken before it.
--
-- A returned load is not yet a read: lib/config_store.lua answers the declared defaults rather
-- than raising when the card does not hand the file over, and reads the former file in place of
-- one it could not bring across. Kept, either would stand until the next save. So the signals are
-- kept only where what was read matches what was there -- a file that was read, or no file and
-- nothing read in its place -- and no former file is left on the card beside it, which is a
-- bring-across (or the setting aside of the former file) still owed, nor an interrupted save
-- under the temporary name the store saves through (its TMP_SUFFIX), which the read could not
-- finish putting in place. A look at either that raised is not taken as an answer.
local function readSettled(stamp, path, found)
  if stamp == NO_PREFERENCES_FILE then
    if found then return false end
  elseif not found then
    return false
  end

  local okStore, ConfigStore = pcall(loadModule, "lib/config_store.lua")
  local legacy = okStore and type(ConfigStore) == "table" and type(ConfigStore.legacyPath) == "function"
    and ConfigStore.legacyPath(path) or nil
  if type(legacy) == "string" and legacy ~= path then
    local ok, info = pcall(fstat, legacy)
    if not ok or type(info) == "table" then return false end
  end

  local okTmp, tmp = pcall(fstat, path .. ".tmp")
  if not okTmp or type(tmp) == "table" then return false end
  return true
end

--- The sizes of the reload request every save of the suite bumps (lib/model_preferences.lua),
--- under each user root it can sit in. It moves on every save whatever the clock and whatever
--- the new file's size, which is the case the stamp alone cannot see. Read, never written.
local function reloadSequences()
  if type(fstat) ~= "function" then return nil end
  -- Not remembered as missing: a load that did not answer once is tried again on the next
  -- interval, as lib/preferences.lua does for the same module.
  if not ModelPreferences then
    ModelPreferences = loadModule("lib/model_preferences.lua")
  end
  local paths = ModelPreferences and type(ModelPreferences.reloadRequestPaths) == "function"
    and ModelPreferences.reloadRequestPaths() or nil
  if type(paths) ~= "table" then return nil end

  local seqs = {}
  for i = 1, #paths do
    -- A request that is not there is 0, as before its first save; a look that raised is false,
    -- which is never taken as unchanged.
    local ok, info = pcall(fstat, paths[i])
    if not ok then
      seqs[paths[i]] = false
    else
      seqs[paths[i]] = (type(info) == "table" and info.size) or 0
    end
  end
  return seqs
end

local function sequencesMoved(seqs)
  if not seqs then return false end
  -- Kept from a read before the requests could be looked at: nothing yet to compare against.
  if not lastReloadSeqs then return true end
  for path, seq in pairs(seqs) do
    if seq == false or lastReloadSeqs[path] ~= seq then return true end
  end
  return false
end

--- Re-read the settings on the interval, but only when they can be shown to have moved.
--
-- Read unconditionally, they cost two opens, the read and compile of the whole file and a merge
-- of every schema section on every interval, changed or not. What a quiet interval costs now is
-- one fstat on the file and one on each reload request. The cases the gate must leave as they
-- were:
--
-- - The first read of the state always happens, and it is the one that brings a card written
--   by an earlier release across (lib/config_store.lua's migrate, allowed in this state).
-- - The signals are taken BEFORE the read and kept only once it has settled (readSettled above),
--   so a write that lands during the read is found on the next interval, and a read that raised,
--   a file the card did not hand over and a bring-across still owed are tried again then, as
--   every interval did before.
-- - A settings file that is not on the card is kept as a state, so it is not read again until it
--   appears.
-- - A save that keeps the file's size and time is seen through the reload request.
-- - Without fstat nothing can be told apart, so the file is read on every interval as before.
local function refreshPreferences(now)
  if not Preferences or type(Preferences.load) ~= "function" then return end
  if lastPreferencesLoad and (now - lastPreferencesLoad) < PREFERENCES_INTERVAL_SECONDS then return end
  lastPreferencesLoad = now

  local stamp, path = preferencesStamp()
  local seqs = reloadSequences()
  if stamp ~= nil and lastPreferencesStamp ~= nil
    and stamp == lastPreferencesStamp and not sequencesMoved(seqs) then
    return
  end

  local ok, prefs, found = pcall(Preferences.load)
  if ok and type(prefs) == "table" then
    _G.rfsuite = _G.rfsuite or {}
    _G.rfsuite.preferences = prefs
    -- Settings marked as not read (lib/preferences.lua) do not count as read, even where the file was found.
    if stamp ~= nil and prefs.loadError == nil and readSettled(stamp, path, found) then
      lastPreferencesStamp, lastReloadSeqs = stamp, seqs
    else
      lastPreferencesStamp, lastReloadSeqs = nil, nil
    end
  end
end

-- collectgarbage("count") answers in kilobytes as a float, and string.format("%d", ...) refuses
-- a float that is not an exact integer in this Lua -- so it is floored here rather than left to
-- raise inside the formatter, where the message would silently come out as its own format
-- string.
local function reportHeap(now, sink)
  if (not lastStateLine or (now - lastStateLine) >= STATE_LINE_INTERVAL_SECONDS)
    and Log and type(Log.recording) == "function" and Log.recording() then
    lastStateLine = now
    -- What the drain in this state did since the last line (telemetry_bg/drain.lua, M.summary).
    local summary = Drain and type(Drain.summary) == "function" and Drain.summary() or "decoder -"
    Log.emitf("rfsuite.functions", "info", "state: %s, %s", Log.resources(), summary)
  end

  if lastHeapReport and (now - lastHeapReport) < HEAP_REPORT_INTERVAL_SECONDS then return end
  lastHeapReport = now

  local memKb = math.floor(collectgarbage("count"))

  -- Once the dashboard widget has been reported gone, the routine line below keeps SAYING so.
  --
  -- The step file holds one line and is truncated on every write, so without this the most
  -- important line it will ever carry is erased by the least important one on the next interval
  -- -- measured, not feared: a run recorded the widget's stop and thirty seconds later the file
  -- said only that the decoder was running. The session file still has the history, but its
  -- promise is a loss window of one flush cadence, and the case this whole arrangement is for is
  -- the one where the radio does not survive that long.
  local tail = ""
  if widgetReported and widgetMovedAt then
    tail = string.format(", dashboard widget silent since %.0f s", now - widgetMovedAt)
  end

  -- The same figure in the step file, which is the half that survives a radio that has stopped
  -- answering: its timestamp is then the last moment this script ran, and that is a question
  -- nothing else on the card can answer once the widgets are gone. One write per interval, into
  -- a file that is truncated on every open and never grows past the line.
  --
  -- The heap figure is in the label and NOT in the key: a key that changed on every write would
  -- never look like a repeat, and the throttle that keeps this file affordable would never
  -- apply.
  -- Asked again on every write, not only at load: lowering the level has to stop the writing,
  -- and the module cannot be unloaded once it is in.
  if sink and type(sink.step) == "function" and cardRecordWanted() then
    pcall(sink.step, string.format("background decoder running, heap %d kB%s", memKb, tail),
      false, "function heap")
  end
end

--- Watch the dashboard widget's heartbeat and record the moment it stops.
--
-- This is the half a widget cannot do for itself. Past its instruction budget the firmware stops
-- calling the widget's refresh altogether, so the pass that fails can never report itself and no
-- line in the widget's own log is the failing one. From here it is visible: the slot stops moving
-- and its last value still carries what that final pass cost.
--
-- The reader keeps no memory but the last value it saw, and works out for itself whether the
-- counter MOVES -- the value alone says nothing, because nothing ever clears the slots and what
-- stands in one at the first read may be a leftover from a previous session. So a stop is only
-- reported after the counter has been SEEN moving; a slot that was dead from the start is a radio
-- with no dashboard widget on screen, which is not a fault and is not written down.
--
-- One line per stop, not one per pass: `widgetReported` is the edge, and it is cleared when the
-- counter moves again so that a widget which comes back and dies twice is recorded twice.
local function watchWidget(now, sink)
  if type(getShmVar) ~= "function" or not Drain then return end
  local id = Drain.SHM_WIDGET_PASS_ID
  if not id then return end

  local value = getShmVar(id)
  if type(value) ~= "number" or value == 0 then return end

  if value ~= widgetValue then
    if widgetValue ~= nil then
      widgetWasMoving = true
      widgetReported = false
    end
    widgetValue = value
    widgetMovedAt = now
    return
  end

  if not (widgetWasMoving and widgetMovedAt) or widgetReported then return end
  local still = now - widgetMovedAt
  if still < WIDGET_STALE_SECONDS then return end
  widgetReported = true

  -- The low eight bits are what the widget's LAST pass cost, as a percentage of the instruction
  -- budget. Past 255 the firmware's own counter wraps, so a figure at the ceiling is reported as
  -- "at or past" rather than as an exact number it cannot be.
  local usage = value % (Drain.SHM_WIDGET_PASS_SHIFT or 256)
  local text = string.format("dashboard widget silent %.1f s, last pass %s%d %%",
    still, usage >= 255 and ">=" or "", usage)

  if Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.functions", "warn", "%s", text)
  end
  if sink and type(sink.step) == "function" and cardRecordWanted() then
    pcall(sink.step, text, true, "widget silent")
  end
end

-- What a lost link ends, by the widget's own rule (tasks/events/runtime.lua): a link that has been
-- down for LINK_LOST_SECONDS is a pack taken off, as far as anything here can tell, so the decoder and
-- the teller start afresh for the next one. A shorter gap is a dropout in flight and changes nothing.
-- Without this the teller keeps the last adjustment of the old pack and says nothing when the first one
-- on the new pack repeats it, and the frame counters go on from the old flight controller's.
--
-- The radio does not call this script while a tool is open, so a pack changed meanwhile is a link this
-- script never saw go. After a pause that long the teller starts afresh as well; the decoder sees such a
-- gap itself (beginPass in telemetry_bg/drain.lua). The pause is measured from the end of the pass
-- before, so a pass that the radio itself spread over seconds is none.
local LINK_LOST_SECONDS = 2
local linkDownSince = nil
local linkEnded = true     -- nothing to reset before a link has been up
local lastPassEndedAt = nil

local function linkIsDown()
  if type(getRSSI) ~= "function" then return false end
  local ok, rssi = pcall(getRSSI)
  return ok and type(rssi) == "number" and rssi <= 0
end

local function resetTeller(why)
  if not Adjustments or type(Adjustments.linkLost) ~= "function" then return end
  Adjustments.linkLost()
  if Log then pcall(Log.emitf, "rfsuite.functions", "debug", "background: adjustment announcements start afresh, %s", why) end
end

local function watchLink(now)
  if lastPassEndedAt ~= nil and (now - lastPassEndedAt) >= LINK_LOST_SECONDS then
    resetTeller("the script was paused")
  end

  if not linkIsDown() then
    linkDownSince, linkEnded = nil, false
    return
  end
  if linkEnded then return end
  -- Read here rather than taken from the start of the pass: the settings read before this can take long.
  local at = nowSeconds()
  linkDownSince = linkDownSince or at
  if (at - linkDownSince) < LINK_LOST_SECONDS then return end
  linkEnded = true
  resetTeller("the link is down")
  if Drain and type(Drain.reset) == "function" then Drain.reset() end
end

-- One pass after the start, with the decode and the teller each protected on their own
-- (stepDone above).
local function pass(now)
  if not (Log and Preferences) and now >= settingsRetryAt then loadSettings(now) end
  refreshPreferences(now)
  watchLink(now)

  if Drain then
    -- After the work, and only for a pass that took frames. What the other decoders need to
    -- know is not that this script is running -- it is whether the frames are being consumed
    -- here, and those two come apart. Every permanent script on the radio shares one telemetry
    -- queue, so another one popping first leaves this pass with nothing to do while it still
    -- runs on every cycle; a counter bumped on being called would then hold the widget's own
    -- drain down for as long as the radio is on, and nothing would decode at all. For the same
    -- reason a pass whose decode raised publishes nothing: the dashboard then takes the decoding
    -- back within a second, as it does when this script stops.
    --
    -- The cost of the other order is one stale window on a long pass, and it is not a loss:
    -- each Lua state is served its own copy of every frame, so a host that resumes early
    -- decodes what it already had rather than taking anything from this one.
    local ok, popped = pcall(Drain.wakeup, now, true)
    stepDone("decoder", ok, popped)
    if ok and (popped or 0) > 0 then
      Drain.publishLiveness()
    end
  elseif now >= drainRetryAt then
    -- The pass that loads it does nothing else with it, as for the teller.
    loadDrain(now)
  end

  -- After the decode, never before it: what the teller reads is what the drain has just
  -- decoded, so the other order would announce one pass behind.
  local teller = ensureTeller(now)
  if teller and type(teller.wakeup) == "function" then
    stepDone("teller", pcall(teller.wakeup))
  end

  local sink = ensureLogSink()
  watchWidget(now, sink)
  reportHeap(now, sink)

  -- Last, so the lines this pass produced go out with it rather than one pass later.
  if sink and type(sink.tick) == "function" then
    pcall(sink.tick, USE_LONG_FLUSH_CADENCE)
  end
end

local startRetryAt = 0

local function run()
  -- The start is protected too, and a start that raised is run again after LOAD_RETRY_SECONDS: it
  -- sets `initialized` only once it has gone through, and every load in it is a card read.
  if not initialized then
    local now = nowSeconds()
    if now < startRetryAt then return end
    startRetryAt = now + LOAD_RETRY_SECONDS
    stepDone("start", pcall(init))
    return
  end

  -- The rest of the pass -- the settings read, the card sink, the widget watch, the state line --
  -- protected as one, for the same reason as the decode (stepDone above).
  local now = nowSeconds()
  stepDone("pass", pcall(pass, now))
  lastPassEndedAt = nowSeconds()
end

return { run = run }
