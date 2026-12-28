local M = {}

local Drain = nil
local Smart = nil
local Adjustments = nil
local tellerStageSpent = false
local tellerAside = false

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(fullPath, mode)
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local function nowSeconds()
    if type(getTime) == "function" then
        local ok, v = pcall(getTime)
        if ok and type(v) == "number" then return v / 100 end
    end
    if type(os) == "table" and type(os.clock) == "function" then return os.clock() end
    return 0
end

-- A module here that failed to load is asked for again after LOAD_RETRY_SECONDS, as drain.lua
-- does for its own two. The loader's pcall also catches the radio's instruction limit, so a
-- failure can be a pass that ran out rather than a file that is not there, and kept as `false`
-- for good that one pass would cost the rest of the session: no armed state for the MSP gate
-- tasks/msp/runtime.lua stops on (the drain), no SmartFuel, no adjustment announcements. A module
-- that is genuinely absent costs one failing card read a second, not one a pass.
local LOAD_RETRY_SECONDS = 1.0
-- A fixed set of names, so these tables never grow.
local retryAt = { drain = 0, smart = 0, teller = 0 }
local loadFailing = { drain = false, smart = false, teller = false }
local LOAD_NAMES = { drain = "the telemetry decoder", smart = "SmartFuel", teller = "the adjustment teller" }
-- Each module's lines go under its own tag, as its own lines do once it is loaded.
local LOAD_TAGS = { drain = "rfsuite.decoder", smart = "rfsuite.smart", teller = "rfsuite.adjust" }
-- Whether the last pass was spent on a retry of SmartFuel or the teller. The next one then does
-- the work instead: on a host whose passes come a second or more apart, a module that stays
-- missing would otherwise take every pass, and the drain would never decode.
local retriedLastPass = false
-- Which of the two was retried last, so that while SmartFuel stays missing its retry gives one due
-- slot to a teller that failed too, instead of taking every one of them.
local lastRetried = nil

-- Returns whether the line went out, so a failure is marked as said only once it was. The
-- module's own logger cannot say it, since it is the module that did not load.
local function logLoad(key, level, msg)
    local root = _G.rfsuite
    local L = root and root.Log
    if type(L) ~= "table" or type(L.emit) ~= "function" then return false end
    local session = root.session
    local host = type(session) == "table" and session.event_context == "widget" and "dash" or "tool"
    pcall(L.emit, LOAD_TAGS[key], host .. ": " .. msg, level)
    return true
end

-- Loads one module, or answers false and sets when it is asked for again. A failure is logged once
-- per streak and its recovery once. The wait is set before the load, and the load is protected
-- here as well: loadScript answers nil for a file it cannot load, but an allocation that fails
-- outside its parser can still raise, and that must not skip the wait.
local function loadStage(key, path, now)
    retryAt[key] = now + LOAD_RETRY_SECONDS
    local ok, mod = pcall(loadModule, path)
    mod = ok and mod or false
    if not mod then
        if not loadFailing[key] then
            loadFailing[key] = logLoad(key, "warn", LOAD_NAMES[key] .. " failed to load, asked again every 1 s")
        else
            logLoad(key, "debug", LOAD_NAMES[key] .. " still not loaded")
        end
    elseif loadFailing[key] then
        loadFailing[key] = false
        logLoad(key, "info", LOAD_NAMES[key] .. " loaded after a failed attempt")
    end
    return mod
end

-- Whether this call is spent on the drain's load: the first call, and the first after the wait
-- that follows a failed one. Shared by both passes, so they share the wait too.
local function drainLoadStep(now)
    if Drain == false and now < retryAt.drain then return false end
    Drain = loadStage("drain", "tasks/events/telemetry_bg/drain.lua", now)
    return true
end

function M.wakeup(carry)
    -- One module per wakeup: each of these pulls in a subtree of its own -- smart.lua alone
    -- reaches the sensor library, the reserve helper and the logger, and drain.lua reaches
    -- the decoder table and the CRSF multiplexer -- and loading them together puts every one
    -- of those top-level chunks into a single widget pass, which is the pass class that runs
    -- closest to the firmware's per-call instruction limit.
    --
    -- A module that failed is asked for again once a second (loadStage), on a pass of its own
    -- as the first load was; the stages and the work below go on while it waits.
    local now = nowSeconds()
    if not Drain and drainLoadStep(now) then return end
    if Smart == nil then
        Smart = loadStage("smart", "tasks/events/telemetry_bg/smart.lua", now)
        return
    end
    if Smart == false and now >= retryAt.smart and not retriedLastPass then
        if lastRetried == "smart" and Adjustments == false and now >= retryAt.teller then
            -- This slot goes to the teller, once: whether it is retried or not, the next due
            -- one is SmartFuel's again.
            lastRetried = nil
        else
            retriedLastPass, lastRetried = true, "smart"
            Smart = loadStage("smart", "tasks/events/telemetry_bg/smart.lua", now)
            return
        end
    end
    -- The teller only while adjustment announcements are on, which they are not by default; the
    -- switch is read again on every pass until then, so turning it on loads it on a pass of its
    -- own. The in-flight tuning overlay may have loaded it already for its own speech, and that
    -- one instance is taken over rather than loaded again, so the step-aside reset below still
    -- reaches it -- also after a load of its own that failed.
    --
    -- With the setting off, or with the overlay's teller taken over, the pass the teller would
    -- have loaded on is still spent, once, doing nothing: every later start-up step then lands on
    -- the wakeup it always had. Moved one pass
    -- earlier, the decoder table's load meets another start-up step -- in bin/accounting
    -- `pass.startup.worst` went up by about 1 100 instructions and `unit.events.wakeup.armed`
    -- by about 900 -- for a saving of one 50 ms pass.
    if not Adjustments then
        local root = _G.rfsuite
        local shared = root and root.adjustmentAnnouncer
        if type(shared) == "table" then
            Adjustments = shared
            loadFailing.teller = false
        else
            local prefs = root and root.preferences
            local events = prefs and prefs.audio_events
            if events and events.adjustment_events == true
                and (Adjustments == nil or (now >= retryAt.teller and not retriedLastPass)) then
                -- The pass of the load is the teller's stage, so a load that failed spends no
                -- second one.
                tellerStageSpent = true
                if Adjustments == false then retriedLastPass, lastRetried = true, "teller" end
                Adjustments = loadStage("teller", "tasks/events/telemetry_bg/adjustments.lua", now)
                return
            end
        end
        if not tellerStageSpent then
            tellerStageSpent = true
            return
        end
    end
    retriedLastPass = false

    -- The background function script drains and tells for the whole radio while it is running,
    -- so this pass does neither: the sensors it would publish are already on the radio, and the
    -- teller would announce the same adjustment a second time. Both are dropped together, never
    -- one without the other.
    --
    -- Smart is NOT part of the handover. Its inputs are MSP-derived and its state is per Lua
    -- state, so the script has no way to compute it for this one.
    local remote = Drain and Drain.remoteAlive(now)

    local popped = 0
    if Drain and not remote then
        popped = Drain.wakeup(now) or 0
    end

    -- When the flight controller's own telemetry was last seen arriving: frames taken here, or
    -- another state's drain moving, which it does only on frames it took. lib/audio.lua reads it
    -- to hear a flight controller that has stopped sending while the RF link is still up --
    -- the receiver's link statistics keep getRSSI() above zero then, so nothing else notices.
    if remote or popped > 0 then
        local session = _G.rfsuite and _G.rfsuite.session
        if session then session.telemetryFrameAt = now end
    end

    -- Not on a pass the dashboard is spending on its telemetry read (`carry`, handed on by
    -- tasks/events/runtime.lua). SmartFuel keeps its own 1.0 s interval and wakes on the next
    -- logic tick instead, so the read that picks its value up is at most 0.4 s after the wake --
    -- the same as in every phase where the two did not coincide.
    if not carry and Smart and type(Smart.wakeup) == "function" then
        Smart.wakeup()
    end

    -- After the decode, never before it: what the teller reads is what the drain has just
    -- decoded, so the other order would announce one pass behind.
    --
    -- The teller is reset when it steps aside, so that when it takes over again it starts as a
    -- new teller does: a report still standing at that moment is one the script has already
    -- announced, and only a new teller joins it without a word.
    --
    -- The pair this state decoded last goes with it: the other state decodes from then on, and
    -- the pair held here would be out of date when this one takes over again. So the first
    -- report decoded after taking over is the one joined.
    if remote then
        if not tellerAside then
            if Adjustments and type(Adjustments.reset) == "function" then
                Adjustments.reset()
            end
            local root = _G.rfsuite
            if root then root.adjustmentReport = nil end
        end
        tellerAside = true
    else
        tellerAside = false
        if Adjustments and type(Adjustments.wakeup) == "function" then
            Adjustments.wakeup()
        end
    end
end

--- The pass a widget runs while its connect tasks hold M.wakeup back (tasks/events/runtime.lua): the
-- drain module alone, publishing the armed state (the arming flags, or the System Status word) and
-- nothing else. SmartFuel and the adjustment
-- teller are not loaded or woken here; M.wakeup does both once the connect is through, and finds
-- the drain already loaded. Like M.wakeup, it stands aside while the background function script
-- is draining for the whole radio. Returns the source it published on this pass, if any.
function M.wakeupConnecting()
    local now = nowSeconds()
    if not Drain and drainLoadStep(now) then return end
    if not Drain or type(Drain.wakeupArmingFlags) ~= "function" then return end
    local remote = Drain.remoteAlive(now)
    local popped, published = 0, nil
    if not remote then popped, published = Drain.wakeupArmingFlags(now) end
    -- When the flight controller's telemetry was last seen arriving, as M.wakeup keeps it: frames
    -- taken here, or the function script's drain moving (lib/audio.lua reads it).
    if remote or (popped or 0) > 0 then
        local session = _G.rfsuite and _G.rfsuite.session
        if session then session.telemetryFrameAt = now end
    end
    return published
end

function M.reset()
    if Drain and type(Drain.reset) == "function" then
        Drain.reset()
    end
    if Smart and type(Smart.reset) == "function" then
        Smart.reset()
    end
    if Adjustments and type(Adjustments.linkLost) == "function" then
        Adjustments.linkLost()
    end
end

return M
