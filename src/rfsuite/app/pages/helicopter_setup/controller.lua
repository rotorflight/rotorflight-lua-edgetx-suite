local M = {}
local BASE = _G.rfsuite.paths.core .. "/"
local READS = { "status", "boxids", "mode_ranges", "mode_ranges_extra", "adjustment_ranges",
  "feature_config", "board_info", "telemetry_config", "board_alignment_config", "serial_config", "rx_map", "rx_config", "rc_config",
  "motor_config", "esc_sensor_config", "governor_config", "mixer_config", "mixer_input",
  "servo_configurations", "servo", "rc_tuning", "tail_motor_output", "name",
  "battery_config", "battery_profile", "smartfuel_config" }
local STEPS = { "sensors", "receiver", "modes", "profiles", "rates", "swash", "servoType", "governor", "motor",
  "connect", "escTelemetry", "throttle", "servos", "direction", "level", "pitch", "tail", "gyro", "finish" }
-- The per-profile APIs (profileLoop's kinds pid, rates and rescue). These are written by the
-- loop itself, never by the generic dirty-API save.
local PROFILE_APIS = { governor_profile = true, rc_tuning = true, rescue_profile = true }
local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}; for k, x in pairs(v) do out[k] = copy(x) end; return out
end
local function now() return getTime() end
local TAG = "rfsuite.helicopter_setup"
-- Free radio memory, in kB, below which the wizard warns and below which it stops. Running out
-- closes the whole Lua state; a servo or mixer test held at that moment on firmware without the
-- override timeout stays active with nothing left to release it (a motor test lapses on the
-- flight controller a second after its last refresh). One card change was seen to take about
-- 100 kB on a radio; the levels leave room for that and for the stop screen.
local MEMORY_WARN_KB, MEMORY_STOP_KB = 350, 250
-- A reading this small is not a heap about to run out: the simulator answers a constant 1000 bytes.
local MEMORY_FLOOR_KB = 4
-- The flight controller lets every motor go a second after the last value (MOTOR_OVERRIDE_TIMEOUT). A value goes out this often, in
-- ticks of 10 ms. What else is asked during a motor test is waited for until so long after that value, as the next one waits behind it.
local MOTOR_REFRESH, MOTOR_READ_UNTIL = 25, 80
-- After so long without a value the test is over: one that came later would start the motor again, and that is the pilot's to do.
-- Less than the second by what the radio's clock and the way to the flight controller can add.
local MOTOR_LAPSE = 95
-- And after so long without an answer to anything: where the requests are lost the flight controller has let go as well, and the next
-- one that arrives would start the motor. Longer than the second, so that single late answers do not end a test.
local MOTOR_SILENCE = 200
-- STATUS is asked for at this age then, to have time for more than one try.
local MOTOR_STATUS_AGE = 50
-- Upwards the flight controller takes a motor by 2.5 thousandths of its range a tick (MOTOR_OVERRIDE_RATE); so much of it is asked for.
local MOTOR_CLIMB, MOTOR_CLIMB_MOST = 2, 2.5
-- How old the reading of full output may be that Low throttle goes by, counted from when it was asked for.
local MOTOR_FULL_AGE = 200
-- Blocks written row by row, and the key of their row list in the sent snapshot.
local ROW_BLOCKS = { servo_configurations = "servos", mixer_input = "inputs", mode_ranges = "mode_ranges",
  mode_ranges_extra = "mode_ranges_extra", adjustment_ranges = "adjustment_ranges" }
-- Equal values in an equal shape. A value equal to its counterpart needs no call of its own,
-- which keeps a whole configuration block within one pass.
local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, x in pairs(a) do
    local y = b[k]
    if x ~= y and not (type(x) == "table" and same(x, y)) then return false end
  end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

function M.new(runtime, transport, mathModule, labels)
  local OverrideTime = assert(loadScript(BASE .. "lib/override_timeout.lua", "t"))()
  local w = { runtime = runtime, math = mathModule, L = labels, data = {}, saved = {}, sent = {}, dirty = {},
    step = 1, card = 1, ready = false, active = true, holds = {}, cleanups = {}, live = {}, checks = {},
    progress = 0, message = labels.loading, generation = 0, selectedServo = 0, percent = 10, edits = 0 }
  -- The debug level, which decides what reaches the Session Logs, is read once per visit: it is
  -- chosen on the developer settings page, which is not open while this page is. At a level that
  -- drops a line, each logging site costs one field test and no message is built.
  local Log = _G.rfsuite and _G.rfsuite.Log
  w.logInfo = Log ~= nil and Log.wanted("info") == true
  w.logDebug = Log ~= nil and Log.wanted("debug") == true
  -- The flow, for live diagnosis over the serial port: a step entered or left, a state change, a
  -- branch taken. Off at the shipped level, where each of these sites costs one field test.
  w.logTrace = Log ~= nil and Log.wanted("trace") == true
  -- At OFF the page builds no line at all, so a failure or a degraded path, which are rare and carry
  -- no field test of their own, are stopped here; the other levels stay behind theirs.
  local logAny = Log ~= nil and Log.wanted("error") == true
  function w:log(level, fmt, ...) if logAny then Log.emitf(TAG, level, fmt, ...) end end
  -- The key of a label, so a log line names the message rather than its translation.
  local function labelKey(text)
    for key, value in pairs(labels) do if value == text then return key end end
  end
  -- A status line built from a template has no label of its own: the site that builds it names
  -- the template's key here, at INFO only.
  function w:keyMessage(key) self.messageKey, self.messageText = key, self.message end
  -- One line when the step, the card, the status line or the error changes; a steady visit
  -- writes nothing. The status line is logged as the pilot sees it, flight controller hints and
  -- cleanup notices included; an empty line (an error is shown) has the error line instead.
  function w:logChanges()
    if self.step ~= self.loggedStep or self.card ~= self.loggedCard or self.overview ~= self.loggedOverview then
      self.loggedStep, self.loggedCard, self.loggedOverview = self.step, self.card, self.overview
      if self.overview then self:log("info", "step list")
      else self:log("info", "step %s card %s", STEPS[self.step], self.card) end
    end
    local shown = self.feedbackText and self:feedbackText() or self.message
    if shown ~= self.loggedMessage then
      self.loggedMessage = shown
      if shown ~= nil and shown ~= "" then
        local key = labelKey(shown)
        if not key then
          if shown == self.messageText then key = self.messageKey
          elseif shown == self.loadingText then key = "loading"
          elseif shown == self.systemHint and self.systemProfiles then key = "fcProfiles"
          elseif shown == self.prerequisiteHint then key = "historyPrerequisites" end
        end
        -- The load counter changes with every read; its key is logged once per load.
        if not (key == "loading" and self.loggedKey == "loading") then self:log("info", "message %s", key or "?") end
        self.loggedKey = key
      end
    end
    local e = self.error
    if e ~= self.loggedError then
      self.loggedError = e
      if type(e) == "string" then
        local api, reason = string.match(e, "^([%w_]+): (.*)$")
        if api then self:log("info", "error %s: %s", api, labelKey(reason) or reason)
        else self:log("info", "error %s", e) end
      end
    end
  end
  function w:loadModule(path)
    return assert(loadScript(BASE .. path, "t"))()
  end
  function w:session() return _G.rfsuite and _G.rfsuite.session or {} end
  -- The setup steps use MSP added in API 12.10 (Rotorflight 4.7). The version is the "major.minor"
  -- string the Suite reports; an unknown version is left to the Suite's own connect check.
  function w:apiSupported()
    local major, minor = string.match(tostring(self:session().apiVersion or ""), "^(%d+)%.(%d+)$")
    if not major then return true end
    major, minor = tonumber(major), tonumber(minor)
    return major > 12 or (major == 12 and minor >= 10)
  end
  function w:channelSnapshot(api)
    local at
    if api=="rc" then at=self.rcAt elseif api=="rx_channels" then at=self.rxChannelsAt else return nil end
    local d=self.data[api]
    if not at or now()<at or now()-at>200 or not d or not d.channels or #d.channels<5 then return nil end
    local copy={}
    for i=1,math.min(18,#d.channels) do copy[i]=d.channels[i] end
    return copy
  end
  function w:allowed()
    local s = self:session()
    if not s.mcu_id or s.mcu_id == "" then return false end
    if not self.identity then self.identity = s.mcu_id end
    local armed = self.runtime.armedReading()
    return self.active and s.fblConnected == true and armed ~= true and not self.statusArmed
      and (not self.identity or self.identity == s.mcu_id)
  end
  function w:fail(api, reason)
    -- Owed until its last line: the cancel below takes away the answer that failed, and a pass can be stopped behind it.
    self.bus.failure = { api, reason }
    self.escBusy = nil
    if self.escOperation == "take" then self.escOperation = nil end
    self.bus:cancel()
    if self.pendingEditDropped then self.pendingEditDropped() end
    self.statusQueued, self.pendingEdit, self.pendingEditDropped, self.switchEdit = nil, nil, nil, nil
    self.statusFailure = api == "status" or api == "arming_disable"
    self.error = api .. ": " .. tostring(reason)
    -- A refused arming block at entry stops the visit before anything is written, and Retry stands
    -- ready: the page declines to start, nothing failed. Every other step that fails is an error.
    local declined = api == "arming_disable" and (reason == "not active" or reason == "armed")
    self:log(declined and "warn" or "error", "%s failed: %s", api, reason)
    self.message, self.transition = self.L.failed, nil
    self.closing = nil
    if api~="cleanup" then self:release() end
    -- A failed multi-profile transaction must restore the selected profile, too.
    if self.restoreProfile and self:allowed() then
      self.bus:add({ api = "set_pid_profile", write = true, payload = { self.restoreProfile }, optional = true })
    end
    self.bus.failure = nil
    -- Behind it: done once more, all of this selects the profile again.
    if self:allowed() then self.restoreProfile = nil end
  end
  -- For the error screen: full throttle was taken away ("cut", or by the error itself), not by the pilot. The ESC has seen low
  -- throttle since then.
  function w:calibrationCut()
    -- With an error the motor is on its way to be released, also where a pass was stopped before it was.
    return (self.escStage == "cut" or self.escStage == "full" and (self.error or not self.motorHold)) and self.L.fullThrottleInterrupted or nil
  end
  -- The error screen's detail line: the MSP name as the transport reports it, the reason in the
  -- pilot's language where it is one of the wizard's own.
  local reasons = { ["lock lost"] = "errLockLost", ["not active"] = "errLockNotActive", ["servo count"] = "errServoCount",
    configuration = "errConfiguration", timeout = "errTimeout", reply = "errReply", decode = "errDecode",
    payload = "errPayload", cleared = "errCleared", cancelled = "errCancelled", max_retries = "errMaxRetries",
    ["short status"] = "errShortStatus", link = "errLink", arming = "errArming", armed = "errArmedFirst" }
  function w:errorText()
    local e = self.error
    if type(e) ~= "string" then return "" end
    local api, reason = string.match(e, "^([%w_]+): (.*)$")
    if not api then return reasons[e] and self.L[reasons[e]] or e end
    return api .. ": " .. (reasons[reason] and self.L[reasons[reason]] or reason)
  end
  w.bus = transport.new(runtime, function() return w:allowed() end, function(a, r) w:fail(a, r) end,
    function(api, what) w:log("warn", "a pass was stopped, %s %s taken up again", api, what) end)
  function w:loadProgress()
    -- An answer handled once more behind a stopped pass is counted twice.
    self.progress = math.min(self.progress + 1, self.loadTotal)
    self.loadingText = string.format("%s %d/%d", self.L.loading, self.progress, self.loadTotal)
  end
  function w:readRecords(name, api, field, servo)
    local records, index = {}, 0
    self.bus:add({ expand = function(at)
      index = at or 0
      local count = servo and self.data.status.servo_count or 42
      if index >= count then return end
      local slot, raw = index, index
      if servo then
        local pwm, busOut = self:servoLayout(count)
        if busOut and slot >= pwm then raw = slot - pwm + 8 end
      end
      return { api = api, at = index + 1, payload = { raw }, after = function(d)
        records[servo and slot or slot + 1] = d[field]
        self:loadProgress()
      end }
    end })
    self:run(function()
      self.data[name] = servo and { servo_count = index, servos = records } or { adjustment_ranges = records }
    end)
  end
  function w:read(api, after, optional, payload)
    self.bus:add({ api = api, payload = payload, optional = optional, after = after })
  end
  function w:write(api, data, after, optional, decode)
    self.bus:add({ api = api, write = true, data = data, after = after, optional = optional, decode = decode })
  end
  function w:action(api, payload, after, optional)
    self.bus:add({ api = api, write = true, payload = payload, after = after, optional = optional })
  end
  function w:run(fn) self.bus:add({ run = fn }) end
  function w:rebuild() if self.requestRebuild then self.requestRebuild() end end
  -- Free radio memory in kB, or nil where the platform does not report it.
  function w:freeMemoryKb()
    if type(getAvailableMemory) ~= "function" then return nil end
    local ok, bytes = pcall(getAvailableMemory)
    local kb = ok and type(bytes) == "number" and math.floor(bytes / 1024 + 0.5) or nil
    if kb and kb >= MEMORY_FLOOR_KB then return kb end
    return nil
  end
  -- Read once per new scene, right after the page's post-build collect, when the figure holds no
  -- garbage. Below the warn level the status line says so; below the stop level every test is
  -- released and the visit ends on the stop screen. A save, load, ESC transaction or ELRS link
  -- sync in progress finishes first.
  function w:checkMemory()
    if self.memoryStop then return end
    local kb = self:freeMemoryKb()
    if not kb then return end
    if self.logTrace then self:log("trace", "free memory %s kB", kb) end
    if kb < MEMORY_STOP_KB then
      if self.transition or self.escBusy or (self.linkBusy and self.linkBusy()) then
        if not self.memoryOwed then self:log("warn", "radio memory low, free %s kB: stop after the running operation", kb) end
        self.memoryOwed = kb
      else self:stopForMemory(kb) end
    elseif kb < MEMORY_WARN_KB and not self.memoryLow then
      self.memoryLow = true
      self:log("warn", "radio memory low, free %s kB (warn below %s kB)", kb, MEMORY_WARN_KB)
    end
  end
  -- Nothing new is started: the transport is cancelled, every override is released, a card build
  -- still owed is dropped. The stop screen is built once the releases are answered, so no new
  -- scene competes with them for memory.
  -- Scene inputs are left as they are until the stop screen is built, so the releases run with
  -- no new scene; a profile loop cut off here selects the profile it started from again.
  function w:stopForMemory(kb)
    self:log("error", "radio memory too low, free %s kB (stop below %s kB): tests released, visit stopped", kb, MEMORY_STOP_KB)
    self.memoryStop, self.memoryLow, self.memoryOwed = "releasing", true, nil
    self.escBusy = nil
    self.bus:cancel()
    -- A row is put in the sent snapshot when its write is generated, before the FC answers; the
    -- cancel may have dropped it unsent. Forget the row snapshots, so Save & exit or Discard from the
    -- stop screen writes every row of a changed block again.
    for api, key in pairs(ROW_BLOCKS) do
      if self.sent[api] then self.sent[api] = { [key] = {} } end
    end
    local dropped = self.pendingEditDropped
    self.statusQueued, self.pendingEdit, self.pendingEditDropped = nil, nil, nil
    if dropped then dropped() end
    self.buildRequested, self.keptCards = nil, nil
    self.canEdit, self.canNext = false, false
    -- Before the override modules are loaded (history only, an FC below API 12.10, the loading card)
    -- nothing can be held, and a full release could not be sent: release only what is held.
    local apis = self.bus.apis
    local loaded = apis.servo_override ~= nil and apis.mixer_override ~= nil and apis.motor_override ~= nil
    if not loaded and self.logDebug then self:log("debug", "memory stop before the override modules: nothing held to release") end
    self:release(loaded)
    if self.restoreProfile and self:allowed() then
      if self.logInfo then self:log("info", "profile %s selected again after the stop", self.restoreProfile) end
      self.bus:add({ api = "set_pid_profile", write = true, payload = { self.restoreProfile }, optional = true })
      self.restoreProfile = nil
    end
    self.transition = nil
  end
  -- The stop screen, once no release is outstanding. A failed release is shown on it, not as Retry.
  function w:memoryStopTick()
    if self.memoryStop ~= "releasing" or self:cleanupLeft() > 0 or not self.bus:idle() then return end
    self.memoryStop, self.error = true, "memory"
    self.confirmExit, self.exitToSteps, self.backTarget, self.jumpTarget, self.stepMenu = nil, nil, nil, nil, nil
    if self.logInfo then self:log("info", "memory stop shown, unsaved changes %s", tostring(next(self.dirty) ~= nil)) end
    self:rebuild()
  end
  function w:usable()
    return self.ready and self.locked and not self.error and not self.memoryStop and not self.transition and self:cleanupLeft()==0 and self:allowed()
      and now() - (self.statusAt or 0) <= 300
  end
  function w:acceptStatus(d)
    self.data.status, self.statusAt = d, now()
    if self.statusWaiting then
      self.statusWaiting, self.message = nil, self.beforeStatusWait or self.L.ready
      self.beforeStatusWait = nil
    end
    if (d.reboot_required or 0) ~= 0 then self.rebootPending = true end
    if self.locked and (d.arming_disable_flags & (1 << 16)) == 0 then
      self:fail("arming_disable", "lock lost"); self.locked = false; return
    end
    self.statusArmed = self:fcArmed(d) == true
    if self.calibrationAt and now() - self.calibrationAt >= 200 and (d.arming_disable_flags & ((1 << 12) | (1 << 23))) == 0 then
      self.calibrationAt = nil; self.message = self.L.calibrated
      if self.logInfo then self:log("info", "accelerometer calibrated") end
    elseif self.calibrationAt and now()-self.calibrationAt>=1000 then
      self.calibrationAt=nil;self.message=self.L.calibrationFailed
      self:log("warn", "accelerometer calibration flags did not clear")
    end
    local edit, dropped = self.pendingEdit, self.pendingEditDropped
    if edit and self:usable() then edit()
    else
      if edit then self:log("warn", "edit dropped, the fresh status did not confirm the lock") end
      if dropped then dropped() end
    end
    -- Behind it, so that an edit cut off is made again with this same answer.
    if self.pendingEdit == edit then self.pendingEdit, self.pendingEditDropped, self.switchEdit = nil, nil, nil end
  end
  -- A native list or number editor can hold the page for seconds without a wakeup,
  -- so the STATUS that authorizes an edit may have expired by the time the value
  -- arrives. The value is kept and applied only once a fresh STATUS confirms the
  -- arming lock; it is dropped if that STATUS does not.
  function w:applyEdit(fn, dropped)
    if self:usable() then fn(); return end
    if not (self.ready and self.locked and not self.error and self:allowed()) then
      if dropped then dropped() end
      return
    end
    self.pendingEdit, self.pendingEditDropped = fn, dropped
    if self.logTrace and not self.editLogged then
      self.editLogged = true
      self:log("trace", "edit waits for a fresh status")
    end
    if not self.statusQueued then
      -- The step sees this reply as it sees a polled one (an RX loss on it ends a stick center detection).
      self.bus:urgent({ api = "status", after = function(d)
        self.statusQueued = nil; self:acceptStatus(d)
        if self.onLive then self.onLive("status", d) end
      end })
      self.statusQueued = true
    end
  end
  -- Whether the flight controller reports itself armed, from the box bit BOXIDS names for ARM.
  -- Nil when no reply carries that bit, which leaves the question open.
  function w:fcArmed(d)
    for i, id in ipairs(self.data.boxids and self.data.boxids.box_ids or {}) do
      if id == 0 then return (d.flight_mode_flags & (1 << (i - 1))) ~= 0 end
    end
  end
  -- MSP_SET_ARMING_DISABLED disarms an armed model, so the block goes out only after the flight
  -- controller itself has answered that it is disarmed. The radio's armed source is no answer: it
  -- has none, or an old one, from a link that has only just come back. A refused block is a
  -- failure the pilot can retry once the model is disarmed; nothing is sent before then.
  function w:blockArming()
    -- The write below rests on this answer itself: an instruction-limit stop can lose the handling
    -- of the reply, and the write behind it would go out unasked.
    local disarmed = false
    self:read("boxids", function(d) self.data.boxids = d end)
    self:read("status", function(d)
      local armed = self:fcArmed(d)
      disarmed = armed == false
      if self.logDebug then self:log("debug", "arming block check, armed %s", tostring(armed)) end
      -- The arming block is held in RAM alone. Still set behind a restart the wizard has sent, the flight controller
      -- never started anew: what was changed is not live yet, and the restart stays owed.
      -- Taken back by the wizard itself, on its way out, it does not tell of a restart either.
      local blocked = self.blockGiven or (d.arming_disable_flags & (1 << 16)) ~= 0
      -- The Configurator on USB sets the same block, and then no restart can be told either: the message names it.
      -- It stays to be said until sayReady() has said it: a load or a Retry that fails in between does not lose it.
      -- With the block gone the flight controller has restarted, and the sensor card's own restart is done as well.
      if not blocked then
        self.restartMissed, self.sensorRestart = nil, nil
        -- Seen only now, behind a wait that had ended: nothing is owed any more, and as behind every restart all is
        -- read anew, also when this Retry fails on its way. The save in front of the restart left nothing unsaved.
        if self.restartSent then
          if self.ready and self.logInfo then self:log("info", "the restart is seen behind its time") end
          self.rebootPending, self.ready = nil, false
        end
      elseif self.restartSent then
        self:log("warn", "the arming block is still set, no restart seen")
        self.restartMissed, self.rebootPending = true, true
      end
      self.restartSent = nil
      if armed ~= false then
        if self.logInfo then self:log("info", "arming block refused, armed %s", tostring(armed)) end
        self:fail("arming_disable", "armed")
      end
    end)
    self:write("arming_disable", function() return disarmed and { disabled = true } end, function() self.blockGiven = nil end)
  end
  -- Behind a load or a Retry: the visit is ready, and a restart that was not seen is said once.
  function w:sayReady()
    if self.restartMissed then self.message = self.L.restartMissed
    elseif self.message ~= self.L.restartMissed then self.message = self.L.ready end
    self.restartMissed = nil
  end
  function w:retry()
    if self.memoryStop then return end
    if not self.bus:idle() or not self:allowed() or self:cleanupLeft()>0 then return end
    if self.logInfo then self:log("info", "retry") end
    if self.cleanupFailed or self.needsRelease then self:release(true) end
    self.error, self.transition, self.locked = nil, true, false
    self.statusWaiting, self.statusQueued, self.beforeStatusWait = nil, nil, nil
    self.canEdit, self.canNext, self.message = false, false, self.L.checkingStatus
    self:blockArming()
    self:read("status", function(d)
      if (d.arming_disable_flags & (1 << 16)) == 0 then self:fail("arming_disable", "not active"); return end
      self.locked = true
      -- First, because the status may have its own to say, as the end of a calibration.
      if self.ready then self:sayReady() end
      self:acceptStatus(d)
      if not self.ready then self:load() else self.transition = nil; self:rebuild() end
    end)
  end
  function w:touch(api, reboot, live)
    self.dirty[api] = true
    self.edits = self.edits + 1
    -- A held rotary calls this many times between two refreshes, and EdgeTX bills those callbacks
    -- to the budget of the refresh before them, so a line is written once per tick.
    if self.logTrace and not self.editLogged then
      self.editLogged = true
      self:log("trace", "edit %s reboot=%s live=%s", api, tostring(reboot), tostring(live))
    end
    if reboot then self.rebootPending = true end
    if live then self.live[api] = true end
    -- Behind Connect servos the step restarts by itself, with its own button.
    self.message = reboot and (self.step > 10 and self.L.pendingRestart or self.L.pendingReboot) or live and self.L.liveApplied or self.L.pendingSave
  end
  function w:field(api, key, value, reboot, live)
    if not self:usable() then return end
    if self.data[api][key] == value then return end
    -- Noted first: made again behind a stopped pass, a value that is there already is taken for no change.
    self:touch(api, reboot, live); self.data[api][key] = value
  end
  -- A block of `sent` is the `saved` table itself while both hold the same values. Rows are
  -- replaced, never changed in place, so a block takes its own copy of the block and its row
  -- list before its first row is replaced.
  function w:sentRows(api, key)
    local block = self.sent[api]
    if block and block == self.saved[api] and block[key] then
      local own, rows = {}, {}
      for k, x in pairs(block) do own[k] = x end
      for k, x in pairs(block[key]) do rows[k] = x end
      own[key] = rows; self.sent[api] = own; block = own
    end
    return block and block[key]
  end
  -- Record that FC RAM holds `data` for this block: the `saved` table when it holds the same.
  function w:sentFromData(api)
    local saved, d = self.saved[api], self.data[api]
    self.sent[api] = same(saved, d) and saved or copy(d)
  end
  -- While a row's write is out, FC RAM may hold the old row or the new one. The sent snapshot
  -- holds the write's job in the row's place, which no row equals, so a save or a discard writes
  -- the row. The answer records the row only while its own job still holds the place: a later
  -- write of the same row keeps it unknown until that write is answered. A write cut off by a
  -- failure, a cancel or a late status, applied or not, leaves the row unknown.
  function w:rowJob(job, rows, index, r, extras, extra)
    rows[index] = job
    if extras then extras[index] = job end
    job.after = function()
      if rows[index] ~= job then return end
      rows[index] = r
      if extras then extras[index] = extra end
      if self.logTrace then self:log("trace", "%s row %s answered", job.api, index) end
    end
    return job
  end
  -- Snapshot the exact row written to FC RAM, including the extras carried by a mode write.
  function w:rangeJob(api, index, from)
    local d = from or self.data
    local r = copy(d[api][api][index])
    if api == "mode_ranges" then
      local extra = copy(d.mode_ranges_extra.mode_ranges_extra[index] or {})
      local job = { api = "set_mode_range", write = true, payload = { index - 1, r.id, r.auxChannelIndex,
        self.math.step(r.range.start), self.math.step(r.range["end"]), extra.modeLogic or 0, extra.linkedTo or 0 } }
      return self:rowJob(job, self:sentRows(api, api), index, r, self:sentRows("mode_ranges_extra", "mode_ranges_extra"), extra)
    end
    local job = { api = "set_adjustment_range", write = true, payload = self.math.adjustPayload(index - 1, r) }
    return self:rowJob(job, self:sentRows(api, api), index, r)
  end
  function w:sendDirty(api, from)
    local d = from or self.data
    -- Generate at most one indexed message per call. A full adjustment table
    -- must not be encoded in a button callback or an MSP reply.
    local count = api == "mixer_input" and 4 or api == "serial_config" and 12 or
      api == "mode_ranges" and #d[api].mode_ranges or
      api == "adjustment_ranges" and #d[api].adjustment_ranges
    if api == "servo_configurations" then
      -- The Servos step can change the first four bus servos, so the scan stops after them.
      local pwm, busOut = self:servoLayout(d[api].servo_count)
      count = busOut and pwm + 4 or pwm
    end
    -- Mode and adjustment tables are written row by row, and a full table is dozens of
    -- messages. Only rows that differ from the last answered FC RAM snapshot are sent.
    -- Live edits can return to the saved value while FC RAM still holds an earlier edit.
    local other = self.sent
    local servos, mixer = api == "servo_configurations", api == "mixer_input"
    local rows = (api == "mode_ranges" or api == "adjustment_ranges" or servos or mixer)
      and self:sentRows(api, servos and "servos" or mixer and "inputs" or api)
    local function unchanged(index)
      if not rows then return false end
      if servos then return same(d[api].servos[index - 1], rows[index - 1]) end
      if mixer then return same(d[api].inputs[index], rows[index]) end
      if not same(d[api][api][index], rows[index]) then return false end
      if api ~= "mode_ranges" then return true end
      local extra, otherExtra = d.mode_ranges_extra, other.mode_ranges_extra
      return extra ~= nil and otherExtra ~= nil and
        same(extra.mode_ranges_extra[index], otherExtra.mode_ranges_extra[index])
    end
    if count then
      self.bus:add({ expand = function(at)
        local cursor = (at or 0) + 1
        -- Compare a few rows per pass at most; an unchanged stretch yields an empty job.
        local skipped = 0
        while cursor <= count and unchanged(cursor) do
          cursor, skipped = cursor + 1, skipped + 1
          if skipped == 4 and cursor <= count then return { run = function() end, at = cursor - 1 } end
        end
        if cursor > count then return nil end
        local index = cursor
        local job
        if self.logDebug and rows then
          -- A job still holding the row's place is a write that was cut off before its answer.
          local slot = servos and index - 1 or index
          local held = rows[slot]
          if type(held) == "table" and held.after then
            self:log("debug", "%s row %s written again, its last write was not answered", api, slot)
          end
        end
        if api == "servo_configurations" then
          local r = copy(d[api].servos[index - 1])
          job = self:rowJob({ api = api, write = true, data = { index = index - 1, servo = r } }, rows, index - 1, r)
        elseif api == "mixer_input" then
          local r = copy(d[api].inputs[index])
          job = { api = api, write = true, data = { index = index, rate = r.rate, min = r.min, max = r.max } }
          self:rowJob(job, rows, index, r)
        elseif api == "serial_config" then
          local p = {}
          for _, key in ipairs({ "identifier", "function_mask", "msp_baud_index", "gps_baud_index", "telem_baud_index", "blackbox_baud_index" }) do
            p[key] = d[api]["port_" .. index .. "_" .. key]
          end
          job = p.identifier == nil and { run = function() end } or { api = api, write = true, data = p }
        else
          job = self:rangeJob(api, index, d)
        end
        job.at = index
        return job
      end })
      return
    end
    self:write(api, function()
      self.sent[api] = copy(d[api]); return d[api]
    end)
  end
  -- How many OFFs of all releases are still without an answer.
  function w:cleanupLeft()
    local left=0
    for i=1,#self.cleanups do left=left+self.cleanups[i].left end
    return left
  end
  function w:release(all)
    if self.stopLink then self:stopLink() end
    local held, motor = self.holds, self.motorHold
    if self.logTrace and (next(held) or motor or all) then self:log("trace", "release all=%s motor=%s", tostring(all), tostring(motor ~= nil)) end
    self.holds, self.motorHold, self.listen, self.legacyHold = {}, nil, nil, nil
    if self.rx then
      self.rx.detect, self.rx.record = nil, nil
      -- A running stick center detection ends with the other live work; its last result stays.
      if self.rx.centre then self.rx.centre.samples, self.rx.centre.count = nil, nil end
    end
    if self.modeListen then self.modeListen.id = nil end
    if self.profile then self.profile.listen, self.profile.record = nil, nil end
    if self.stopTrial then self:stopTrial() end
    self.bus:dropOverrides()
    local q = self.bus:queue()
    if not q then return end
    if not self:allowed() then self.needsRelease = true; return end
    -- These modules are preloaded on entry. The cleanup owner survives the host's page clear.
    local apis = self.bus.apis
    local jobs={}
    local full=all or self.needsRelease
    local function send(api,data)
      local mod=apis[api]
      if not mod then self.cleanupFailed,self.needsRelease=true,true;return end
      jobs[#jobs+1]={command=mod.writeCommand,payload=mod.buildWritePayload(data)}
    end
    if full then
      for i=0,7 do send("servo_override",{servo_id=i,action=2001}) end
      -- Bus servos 1-4 (raw 8-11), which the Servos step can hold, exist only when STATUS counts them.
      local status=self.data.status
      local _,busOut=self:servoLayout(status and status.servo_count or 0)
      if busOut then
        if self.logTrace then self:log("trace", "release bus servo overrides 8-11") end
        for i=8,11 do send("servo_override",{servo_id=i,action=2001}) end
      end
      for i=1,4 do send("mixer_override",{index=i,value=2501}) end
      for i=0,3 do send("motor_override",{index=i,value=0}) end
    else
      for _,h in pairs(held) do
        if h.kind=="servo" then send("servo_override",{servo_id=h.index,action=2001})
        else send("mixer_override",{index=h.index,value=2501}) end
      end
      if motor then send("motor_override",{index=motor.index,value=0}) end
    end
    if #jobs==0 then return end
    local identity = self.runtime.pageIdentity()
    if not identity then self.cleanupFailed,self.needsRelease=true,true;return end
    local evidence = { link = self.runtime.linkNow(), id = self.identity }
    -- `left` is all that says how far this release is: which OFF is the next to be answered and how many are owed.
    local owed,failed={left=#jobs},false
    if self:cleanupLeft()==0 then self.cleanups={} end
    self.cleanups[#self.cleanups+1]=owed
    self.canEdit,self.canNext=false,false
    self.needsRelease=nil
    -- One OFF is in flight at a time. Each callback queues at most one next
    -- message, so STATUS can run between them and the owner survives page close.
    local dispatch
    -- `at` is the OFF that is answered. A pass can be stopped at any instruction in here, and the queue then answers
    -- the same OFF once more (tasks/msp/queue.lua). So `left` is written last and in one go: before that the second
    -- answer does all of it again, where an OFF queued twice does no harm, and after it nothing is left to do.
    local function complete(at,reason)
      if at~=#jobs-owed.left+1 then return end
      if reason then
        failed,self.cleanupFailed,self.needsRelease=true,true,true
        self:log("warn", "override cleanup not confirmed: %s", reason)
      end
      local session=self:session()
      local armed=self.runtime.armedReading()
      local connected=session.fblConnected==true and session.mcu_id==self.identity and armed~=true
        and identity.sessionIdentityCurrent(evidence)
      local ends=reason=="cleared" or not connected
      if ends then self.cleanupFailed,self.needsRelease=true,true
      elseif at<#jobs then dispatch(at+1)
      elseif full then self.cleanupFailed,self.needsRelease=failed,failed or nil end
      owed.left=ends and 0 or #jobs-at
    end
    dispatch=function(at)
      local job=jobs[at]
      -- MSP replies match only the command (tasks/msp/queue.lua): a late retry ACK could
      -- confirm the next OFF even if it never arrived. One attempt keeps a lost reply a cleanup failure.
      local ok,reason=identity.queueSessionWrite(evidence,{command=job.command,payload=job.payload,isWrite=true,client="helicopter-cleanup",ofPage=true,
        maxRetries=0,processReply=function() complete(at,nil) end,errorHandler=function(_,reason) complete(at,reason) end})
      if not ok then complete(at,reason) end
    end
    dispatch(1)
  end
  function w:afterRelease(fn)
    self.bus:add({expand=function(done)
      if self:cleanupLeft()>0 then return {run=function() end} end
      if self.cleanupFailed or self.needsRelease then self:fail("cleanup",self.L.cleanupFailed);return end
      if not done then return {run=fn,at=1} end
    end})
  end
  function w:hold(kind, index, value)
    if not self:usable() or self.rebootPending then return end
    local timed=self.timedMixer
    if kind=="servo" then timed=self.timedServo end
    self.message = not timed and self.L.persistent or value == 0 and self.L.neutralHold or self.L.holding
    self.legacyHold = not timed
    if self.logTrace then self:log("trace", "hold %s %s value %s timed=%s", kind, index, value, tostring(timed)) end
    self.holds[kind .. index] = { kind = kind, index = index, value = value, due = 0, timed=timed }
  end
  function w:holdAxes(axis, value, passthrough)
    for _, i in ipairs({ 1, 2, 4 }) do self:hold("mixer", i, passthrough and 2502 or (i == axis and value or 0)) end
  end
  -- Every motor test begins here: the ESC calibration without a mode, "spin" and "idle" with one and for fifteen seconds at most.
  function w:holdMotor(index, value, mode, direction)
    -- `sentAt`: when the last value had left. The time from the press to the first one counts as well.
    self.bus.heardAt = now()
    self.motorHold = { index = index, value = value, mode = mode, direction = direction, due = 0, pressedAt = now(), sentAt = now(), top = 1000,
      untilAt = mode and now() + 1500 or nil }
    -- The motor runs again: what was said about the interruption before is over.
    local L = self.L
    if self.message == L.fullThrottleInterrupted or self.message == L.motorTestInterrupted then self.message = L.ready end
  end
  -- The test had no value for MOTOR_LAPSE: something of the radio's stood over the tool, or the queue did not get to it. Or nothing was
  -- answered, or the output fell. What is said comes before the stop, so that a pass stopped in between does all of it again.
  function w:motorLapsed(h, output)
    self:log("warn", "motor %s: test ended, last value %.1f s ago, last answer %.1f s ago, output %s us", h.index,
      (now() - h.sentAt) / 100, (now() - self.bus.heardAt) / 100, output or "-")
    if h.mode == nil then self.escStage, self.message = "cut", self.L.fullThrottleInterrupted
    else self.message = self.L.motorTestInterrupted end
    self:stopMotor()
  end
  -- One pass of a motor test, before anything else that could take the pass. Answers whether the test has ended. The first value waits
  -- for the writes before it, the zeros of a stop among them; from then on the next one goes out when it is due, one at a time and
  -- whatever the page does meanwhile.
  function w:motorTick()
    local h = self.motorHold
    if h.untilAt and now() >= h.untilAt then self:stopMotor(); return true end
    -- One that is out and not answered yet counts from when it left.
    local out = h.message and h.message.__sentAt and h.message.askedAt or h.sentAt
    if h.lapsed or now() - out >= MOTOR_LAPSE or now() - self.bus.heardAt >= MOTOR_SILENCE then self:motorLapsed(h); return true end
    if h.message or now() < h.due then return false end
    if not h.running and not self.bus:readOnly() then
      -- The zeros of the stop before are still under way. Waiting a second for them is no pause.
      h.sentAt = math.min(now(), h.pressedAt + 100)
      return false
    end
    local value = h.value
    if h.mode == "spin" then value = self.percent * 10 * h.direction end
    if h.mode == "idle" then value = self.data.mixer_config.tail_motor_idle end
    -- Turned down by the pilot, the output falls as well; turned up, it climbs on from the next reading.
    if value ~= h.value then h.climbAt, h.top = nil, math.abs(value) < math.abs(h.value) and 1000 or h.top end
    h.value = value
    local message, q = self.bus:motorValue({ index = h.index, value = h.value },
      -- Asked in front of each way out. A second time for the same value: the radio had not taken its frame, or the pass was stopped at
      -- it. It is dropped then and does not count, the next one goes out in its place.
      function(sent)
        local at = now()
        if self.motorHold ~= h or sent.askedAt or self.bus.failure or at - (self.statusAt or 0) > 300 then return false end
        sent.askedAt = at
        if sent.askedAt - h.sentAt >= MOTOR_LAPSE or sent.askedAt - self.bus.heardAt >= MOTOR_SILENCE then h.lapsed = true end
        return not h.lapsed
      end,
      function(sent, reason)
        if h.message ~= sent then return end
        if sent.__sentAt and sent.askedAt and reason ~= "withheld" then h.sentAt, h.startedAt = sent.askedAt, h.startedAt or sent.askedAt end
        -- The first answer: from here on the output climbs.
        if not reason and not h.climbAt then h.climbAt = now() end
        h.message = nil
      end)
    if not message then return false end
    if self.logTrace then self:log("trace", "motor %s refresh", h.index) end
    -- The reading that was asked for before the press gets no longer than the ones beside the test.
    local job, p = not h.running and self.pollJob, self.bus.pending
    if job then
      job.optional, job.timeout, job.besideMotor = true, MOTOR_REFRESH / 100, true
      if p and p.message and p.job == job then p.message.timeout = job.timeout end
    end
    -- Noted before the queue has it: a pass stopped in between leaves the test without a value rather than with two.
    h.message, h.running, h.due = message, true, now() + MOTOR_REFRESH
    q:add(message)
    -- Out in this pass already: building a card takes a few long ones, and each would add to the way of the value.
    if self.runtime.pump then self.runtime.pump() end
    return false
  end
  -- What is asked during a motor test (`job`) may go without an answer: the next one is asked for, and without STATUS the test ends all
  -- the same (tick). The queue keeps such a request quiet for as long again and holds up what is behind it, so `field` says until when
  -- it is not asked again.
  function w:besideMotor(job, field)
    local h = self.motorHold
    job.optional, job.sendIf = true, function(message)
      local left = h.sentAt + MOTOR_READ_UNTIL - now()
      -- No time for it before the next value has to be out: that one goes first.
      if left < MOTOR_REFRESH then return false end
      message.timeout = left / 100
      self[field] = now() + math.ceil(200 * message.timeout)
      if field == "motorAskAt" then h.readAt = now() end
      return true
    end
    return job
  end
  function w:spin(index, direction)
    if not self:usable() or not self.bladesOff or self.rebootPending then return end
    if index >= (self.data.status.motor_count or 0) then return end
    if index == 0 and self.data.motor_config.motor_pwm_protocol == 0 and not self:rangeConfirmed() then
      self.message = self.L.calibrateEscFirst; return
    end
    self.message = self.L.holding
    if not self:canSpin(index) then
      self.message=self.L.motorFailed
      if self.logDebug then self:log("debug", "spin %s refused", index) end
      return
    end
    if self.logTrace then self:log("trace", "spin %s at %s percent, direction %s", index, self.percent, direction) end
    self:holdMotor(index, self.percent * 10 * direction, "spin", direction)
  end
  -- The output of a test only climbs towards its value and stays there. Has it fallen, or not climbed for the time that lies between two
  -- readings for certain (from one answer to the next request), the flight controller had let go: values were lost on the way,
  -- which nothing else here can tell from late answers, and the motor has started again. A small output is back within half a second
  -- and can be missed.
  function w:motorOutput(d)
    local h = self.motorHold
    local output = d["motor_" .. h.index + 1] or 0
    -- Zero: no output for this motor. And one asked for before the press, or before a value was answered, may show the test before.
    if output == 0 or not h.readAt or not h.climbAt or not h.startedAt then return end
    if output >= 0x8000 then output = 0x10000 - output end
    -- More than this test can have reached since its first value: a late answer to a question of the one before. The queue knows them by
    -- the command alone.
    if output > 1000 + MOTOR_CLIMB_MOST * (now() - h.startedAt) then return end
    local least = math.max(h.top, math.min(1000 + math.abs(h.value), h.top + MOTOR_CLIMB * (h.readAt - h.climbAt)))
    if output < least - 5 then self:motorLapsed(h, output); return end
    h.top, h.climbAt = math.max(h.top, output), now()
    h.fullAt = output >= 1995 and h.readAt or nil
  end
  -- Is full throttle there now? By a reading of this very test: the last one of the test before says nothing, and neither does an old one.
  function w:fullOutput()
    local h = self.motorHold
    return h ~= nil and h.fullAt ~= nil and now() - h.fullAt <= MOTOR_FULL_AGE
  end
  function w:stopMotor()
    self.motorHold = nil -- first: a pass stopped behind it sends no value any more
    if self.logTrace then self:log("trace", "motor stop") end
    self.bus:dropOverrides()
    if self:allowed() then
      for i = 0, 1 do self:write("motor_override", { index = i, value = 0 }) end
    end
  end
  function w:profileLoop(kind, count, apply, indexes, loaded)
    -- A nil apply reads profiles without profile writes or rollback snapshots; selection still restores.
    local status = self.data.status
    local original = kind == "rates" and status.current_control_rate_profile_index + 128 or status.current_pid_profile_index
    local api = kind == "rates" and "rc_tuning" or kind == "rescue" and "rescue_profile" or "governor_profile"
    if self.logDebug then self:log("debug", "profile loop %s, %s profiles, %s", kind, indexes and #indexes or count, apply and "write" or "read") end
    self.restoreProfile = original
    for i = 0, math.min(indexes and #indexes or count, 6) - 1 do
      local index = indexes and indexes[i+1] or i
      self:action("set_pid_profile", { index + (kind == "rates" and 128 or 0) })
      local got
      self:read(api, function(d)
        got = d
        if loaded then loaded(d, index) end
        if apply then
          self.profileOriginal = self.profileOriginal or {}
          self.profileOriginal[kind] = self.profileOriginal[kind] or {}
          self.profileOriginal[kind][index] = self.profileOriginal[kind][index] or copy(d)
        end
      end)
      if apply then self:write(api, function()
        -- Only what this very profile was read as, never another one's values.
        if not got then self:fail(api, "cancelled"); return false end
        -- On a copy: a pass can be stopped in the middle of the change, and it is then made anew from what was read.
        local d = copy(got)
        if apply(d, index) == false then return false end
        return d
      end) end
    end
    self:action("set_pid_profile", { original }, function() self.restoreProfile = nil end)
    self:read(api, function(d) self.data[api] = d end)
    self:read("status", function(d) self.data.status = d end)
  end
  function w:save(after)
    if self.logInfo then
      local names = {}
      for api in pairs(self.dirty) do names[#names + 1] = api end
      self:log("info", "save %s", table.concat(names, ","))
    end
    self.transition = true; self.message = self.L.saving
    self.edits = self.edits + 1
    self:release()
    if self.commit then self.commit() end
    for api in pairs(self.dirty) do
      if not PROFILE_APIS[api] and api ~= "tail_motor_output" then self:sendDirty(api) end
    end
    local written
    self:write("eeprom_write", {}, function()
      written = written or self.dirty
      if self.logInfo then self:log("info", "save ok") end
      self.dirty, self.live, self.profileOriginal = {}, {}, nil
      self.savedRebootPending = self.rebootPending
      self.snapshotIndex = 1
    end)
    -- What follows rests on the answer itself: nothing is called saved, and no restart sent, without it.
    self:run(function() if not written then self:fail("eeprom_write", "cancelled") end end)
    -- Snapshot one API block per wakeup; never clone the whole configuration in a reply. A block
    -- the save did not mark keeps its saved table while that still holds the data's values;
    -- a marked block is copied without comparing, so no pass compares and copies a large one.
    -- After a memory stop the visit only closes: no copy of the configuration is taken.
    for _, api in ipairs(self.memoryStop and {} or READS) do
      local name = api
      self:run(function()
        if (written and written[name]) or not same(self.saved[name], self.data[name]) then
          self.saved[name] = copy(self.data[name])
        end
      end)
      self:run(function() self:sentFromData(name) end)
    end
    self:run(function()
      self.transition = nil
      -- A commit may report something the pilot has to see before moving on; the save itself
      -- is complete, and the next Next step goes on.
      if self.stayNotice then
        -- On the stop screen the status line is silent: the notice is shown on the screen itself.
        if self.memoryStop then self.stopNotice = self.stayNotice end
        self.message, self.stayNotice = self.stayNotice, nil
        if self.logInfo then self:keyMessage(self.stayNoticeKey) end
        self:rebuild(); return
      end
      self.message = self.L.saved; if after then after() end
    end)
  end
  -- What a step owns from one visit to the next: its confirmations and its test state. Cleared
  -- when the step is entered from another step and when it is started from the step menu, so a
  -- "blades removed" answer or a finished calibration never carries into a new visit.
  function w:resetVisit(step)
    if self.logTrace then self:log("trace", "visit %s reset", STEPS[step]) end
    local owned = ({ [1] = {"orientation", "unplugged", "blades"}, [7] = {"swashServosKept", "tailServoKept"}, [10] = {"connected"}, [12] = {"motorDirection", "escBlades"},
      [13] = {"servoUp0", "servoUp1", "servoUp2", "servoCentre0", "servoCentre1", "servoCentre2", "servoCentre3"},
      [14] = {"control1", "control2", "control4"}, [15] = {"motorUnplugged", "level", "bladeZero"}, [16] = {"pitch", "bladesBoom"},
      [17] = {"tailCentre", "tailDirection"}, [18] = {"gyro1", "gyro2", "gyro3"}, [19] = {"finish"} })[step]
    for _, name in ipairs(owned or {}) do self.checks[name] = nil end
    -- However the step was left: a restart owed now is no longer the one it caused while it was open.
    self.restartFree = nil
    if step == 12 or step == 17 then self.bladesOff, self.percent = false, 10 end
    if step == 12 then
      self.calibratedEsc, self.escStage = nil, nil
      if self.rangeSource == "calibrated" then self.rangeSource = nil end
    end
    if step ~= 11 and self.escReleaseStep then self:escReleaseStep() end
    if step == 11 then
      self.escPickEdited, self.escPortNew, self.escShown, self.escWaitAt, self.escSeen, self.escLostAt = nil, nil, nil, nil, nil, nil
      self.data.motor_telemetry, self.motorTelemetryAt = nil, nil
      if self.escParams then self.escParams.block = nil end
      self.escAttempted,self.escBusy,self.escResultKey=nil,nil,nil
    end
    if step == 4 then
      self.profile = nil
      -- Staged rescue settings stay until saved or discarded; read anew otherwise.
      if self.rescue and not self.rescue.chosen then self.rescue = nil end
    end
    if step == 5 then self.rateStyles, self.rateLoaded = {}, nil end
    if step == 8 then self.governorLoaded, self.governorFilterLoaded = nil, nil end
    -- Staged collective values stay until saved or discarded; read anew otherwise.
    if step == 16 and not self.pitchFullChanged then self.pitchLoaded, self.pitchFull = nil, nil end
    -- Stick travel is measured anew on every visit to the receiver step.
    if step == 2 and self.rx then
      self.rx.travel, self.rx.travelSig, self.rx.advanced = nil, nil, nil
      -- So is the stick center: a new visit starts without the last visit's result or hint.
      self.rx.centre = nil
    end
  end
  function w:navigate(step, card)
    if self.transition or not self.ready or self.memoryStop then return end
    if self.logTrace then self:log("trace", "move from %s card %s to %s card %s", STEPS[self.step], self.card, STEPS[step], card or 1) end
    -- Back in front of Connect servos, a later restart asks again whether the servos are out.
    if self.step >= 10 and step <= 9 then self.checks.unplugged = nil end
    if step ~= self.step then self.escStage = nil; self:resetVisit(step) end
    -- Full throttle must remain active while the battery instruction is displayed.
    -- Back and every other transition still release all overrides.
    local calibrationForward=self.step==12 and step==12 and self.card==1 and card==2
      and self.data.motor_config.motor_pwm_protocol==0 and self.escStage=="full" and self.motorHold
      and self.motorHold.index==0 and self.motorHold.value==1000 and self.motorHold.mode==nil
    if not calibrationForward then
      self:release()
      if self.escStage == "full" then self.escStage = "idle" end
    end
    -- A result reported on one card (a learned switch, a calibration) is not about the next one;
    -- only the unsaved-change reminder and a pending status check carry over.
    local L = self.L
    if not self.statusWaiting and self.message ~= L.pendingSave and self.message ~= L.liveApplied
      and self.message ~= L.fullThrottleInterrupted and self.message ~= L.pendingReboot and self.message ~= L.pendingRestart then
      self.message = L.ready
    end
    -- A move between cards of one step keeps that step's cards while nothing they were built
    -- from has changed since; the build still runs every gate and the new card's entry.
    local model = step == self.step and self.cards and self.cards.model
    self.keptCards = model and model.edits == self.edits and model.rebootPending == self.rebootPending
      and self.cards or nil
    self.step, self.card, self.commit, self.cards, self.enter, self.onLive = step, card or 1, nil, nil, nil, nil
    if self.attitudeView then self.attitudeView.valid=false;self.attitudeView=nil end
    if self.updateHistoryHints then self:updateHistoryHints() end
    self.buildRequested = self.keptCards and not self.buildRequested and "card" or true; self:rebuild()
  end
  function w:next()
    if self.escBusy then return end
    if not self:usable() or not self.cards then return end
    if self.recoveryCard then
      if not self:ack("recoveryPowerCycle") then return end
      self:session().helicopterSetupRecovery=nil
      self.recoveryRequired,self.recoveryCard,self.cards=nil,nil,nil
      self.buildRequested=true;self:rebuild();return
    end
    if self.modelPreparationCard then
      if not self:ack("modelReady") then return end
      if self.systemStatus == nil or self.systemConfig == nil then self.message = self.L.sensorsRequired; return end
      self.modelPreparationDone,self.modelPreparationCard=true,nil
      -- Remembered for this FC: later single steps pass the card while both sensors are live.
      if self.history and self.history.markPrepared and not self.history:markPrepared() then
        self:log("warn", "radio model preparation not remembered")
        self.message = self.L.preparedNotSaved
      end
      self.cards,self.buildRequested=nil,true;self:rebuild();return
    end
    if self.entryRebootGate then
      if self:ack("unplugged") and self:ack("blades") then self:reboot() end
      return
    end
    if self.preparationCard then
      if not self:preparationComplete() then return end
      self.preparationDone, self.preparationCard = true, nil
      self.cards, self.buildRequested = nil, true
      self:rebuild();return
    end
    if self.trial then
      if self.trial.success then self:reboot() else self.message=self.L.detecting end
      return
    end
    if self:aligning() then return end
    if self.step == 1 and (not self:ack("unplugged") or not self:ack("blades")) then return end
    -- A Power card is saved before the next card, as each answers one question on its own.
    local card = self.cards[self.card]
    if card and card.power and self.card < #self.cards and next(self.dirty) then
      local target = self.card + 1
      self:save(function() self:navigate(self.step, target) end); return
    end
    -- A card may name a confirmation the cards after it depend on.
    if card and card.requires and not self:ack(card.requires) then return end
    -- Or say itself what is still missing on it.
    local missing = card and card.missing and card.missing()
    if missing then
      if self.logInfo then self:log("info", "%s card %s waits: %s", STEPS[self.step], self.card, missing) end
      self.message = missing; return
    end
    -- Or a card has come up behind the last one while it was open.
    if self.card < #self.cards or self.cards.grown and self.cards.grown() then self:navigate(self.step, self.card + 1); return end
    if self.validate and not self.validate() then
      if self.logDebug then self:log("debug", "next refused on %s", STEPS[self.step]) end
      return
    end
    -- Connect servos (10) restarts what the steps before it owe, with the servos still out; from
    -- there on every step restarts a pending change before it moves on.
    if self.rebootPending and self.step >= 10 then self:reboot(); return end
    if not next(self.dirty) then
      if self.finishStep then self:finishStep() elseif self.step == 19 then self:close() else self:navigate(self.step + 1, 1) end
      return
    end
    self:save(function()
      if self.finishStep then self:finishStep() elseif self.step == 19 then self:close() else self:navigate(self.step + 1, 1) end
    end)
  end
  -- Whether the mounting detection runs, which no way out may cut off. workflow.lua brings the answer with it;
  -- the history page, which has no detection, goes without that module and has a Back all the same.
  function w:aligning() return false end
  function w:back()
    if self.logTrace then self:log("trace", "back on %s card %s", STEPS[self.step], self.card) end
    if not self:allowed() then
      -- Nothing was written in this visit, so nothing can be left running: no power cycle to ask for.
      if not self.bus.wrote then
        if self.logInfo then self:log("info", "left, nothing was written") end
        self:release();self.cleanPhysicalExit,self.active=true,false
        if self.requestClose then self.requestClose() end
        return
      end
      self:release();self.disconnectExit=true;self:rebuild();return
    end
    if self.escBusy or self:aligning() then return end
    -- On the memory stop Back starts nothing: without unsaved changes it closes, otherwise the
    -- stop screen's own buttons decide.
    if self.memoryStop then
      if self.memoryStop == true and not self.transition and not next(self.dirty) then self:close() end
      return
    end
    if not self.ready then
      self.bus:cancel();self.transition=nil
      -- Nothing to take back, and a release sent to a silent board would only wait for its reply.
      if not self.bus.wrote then
        self.cleanPhysicalExit,self.active=true,false
        if self.requestClose then self.requestClose() end
        return
      end
      self:close();return
    end
    if self.transition then return end
    if self.historyFailure then
      self.historyFailure, self.historyRetry, self.historySkip = nil, nil, nil
      self.message = self.L.historyNotSaved
      self:rebuild(); return
    end
    if self.confirmExit then
      self.confirmExit, self.exitToSteps, self.backTarget, self.jumpTarget = nil, nil, nil, nil
      -- Back to the card the question came from: its entry runs again, so a hold it keeps (a zero
      -- hold while trimming, a test) is set again rather than left released.
      if self.cards and self.cards[self.card] and self.ready and not self.transition then self:navigate(self.step, self.card)
      else self:rebuild() end
      return
    end
    -- Back on the step menu returns to the card it was opened from.
    if self.stepMenu then self:closeStepMenu(); return end
    if self.overview then
      if next(self.dirty) then self.confirmExit = true; self:rebuild() else self:close() end
      return
    end
    if self.requestSteps and self.card == 1 and (self.singleStep or self.step == 1) then self:requestSteps(); return end
    if self.card > 1 then self:navigate(self.step, self.card - 1)
    elseif self.step > 1 then
      if next(self.dirty) then
        self.backTarget,self.confirmExit=self.step-1,true;self:release();self:rebuild()
      elseif self.backToStep then self:backToStep(self.step - 1, self.preparationStep == self.step)
      else self:navigate(self.step - 1, 1) end
    else self:release(); self.confirmExit = true; self:rebuild() end
  end
  function w:leaveDisconnected()
    if self:allowed() then self.disconnectExit=nil;self:rebuild();return end
    self.cleanPhysicalExit,self.active=true,false
    self:session().helicopterSetupRecovery=nil
    if self.requestClose then self.requestClose() end
  end
  function w:close()
    if self.closing then return end
    if self.logInfo then self:log("info", "close") end
    self.closing,self.transition=true,true
    self.blockGiven=true
    self:release()
    if self.recoveryRequired then
      self.active=false;if self.requestClose then self.requestClose() end;return
    end
    self:afterRelease(function()
      self:write("arming_disable",{disabled=false},function()
        -- No answer is taken any more once the visit is over, so the way out is noted before.
        self.leaving=now();self.active=false
        self:leave()
      end)
    end)
  end
  function w:leave()
    self.leaving=now()
    if self.leaveTarget and self.openPage then self.openPage(self.leaveTarget)
    elseif self.requestClose then self.requestClose() end
  end
  function w:discard(after)
    if self.logInfo then self:log("info", "discard") end
    self.transition = true
    self.edits = self.edits + 1
    self:release()
    for kind, profiles in pairs(self.profileOriginal or {}) do
      for index, original in pairs(profiles) do
        self:action("set_pid_profile", { index + (kind == "rates" and 128 or 0) })
        self:write(kind == "rates" and "rc_tuning" or kind == "rescue" and "rescue_profile" or "governor_profile", original)
      end
      local status = self.data.status
      self:action("set_pid_profile", { kind == "rates" and status.current_control_rate_profile_index + 128 or status.current_pid_profile_index })
    end
    for api in pairs(self.dirty) do
      if self.saved[api] then
        if api == "tail_motor_output" then
          self:write(api, { action = self.saved[api].output + 1 })
        elseif not PROFILE_APIS[api] then self:sendDirty(api, self.saved) end
      end
    end
    if after then
      for _, name in ipairs(READS) do
        local api = name
        self:run(function() self.data[api] = copy(self.saved[api]) end)
        self:run(function() self.sent[api] = self.saved[api] end)
      end
      self:run(function()
        self.dirty, self.live, self.profileOriginal = {}, {}, nil
        self.edits = self.edits + 1
        self.profile = nil
        self.pitchFull,self.pitchFullChanged,self.pitchLoaded,self.rateProfile,self.rateLoaded=nil,nil,nil,nil,nil
        self.rateStyles,self.rateTunings,self.rateMatched=nil,nil,nil
        self.governorLoaded,self.governorSpeeds,self.governorChanged,self.governorFilterLoaded=nil,nil,nil,nil
        self.rescue=nil
        self.startTail=self.data.mixer_config.tail_rotor_mode
        self.rebootPending, self.transition = self.savedRebootPending, nil
        if self.logInfo then self:log("info", "discard done") end
        after()
      end)
    else self:run(function() self:close() end) end
  end
  -- The restart card: blades off and servos unplugged are confirmed before the FC restarts.
  function w:showRebootGate()
    -- A preparation card would otherwise keep Next; it is shown again after the restart's reload.
    self.modelPreparationCard, self.preparationCard = nil, nil
    self.entryRebootGate = true
    if self.logDebug then self:log("debug", "restart gate on %s", STEPS[self.step]) end
    self.cards={self:cardDef(self.L.pendingReboot,self.L.entryRestartHint,{
      self:check("blades",self.L.bladesRemoved),self:check("unplugged",self.L.servosUnplugged)
    })}
    self.card=1;self:rebuild()
  end
  function w:reboot()
    self:escKeepWiring()
    -- The step's own restart comes back on its check. After the restart card in front of the step it starts
    -- at its first card, also when an earlier restart failed on the way out.
    self.escResume = self.step == 11 and not self.entryRebootGate or nil
    self:save(function()
      if self.logInfo then self:log("info", "reboot") end
      self.transition = true; self.message = self.L.rebooting; self.rebootAt = now(); self.rebootPhase = "sent"
      self.restartSent = true
      self:write("reboot", {}, function() self.rebootPhase = "wait" end, true)
    end)
  end
  function w:load()
    if self.logInfo then self:log("info", "load start") end
    self.ready, self.error, self.progress, self.transition = false, nil, 0, true
    -- Begun again behind a stopped pass, it does not go behind what the first time had queued.
    self.bus:restart()
    self.edits = self.edits + 1
    self.checks,self.card,self.bladesOff,self.calibratedEsc,self.escStage={},1,false,nil,nil
    if self.escParams then self.escParams.block = nil end
    self.escAttempted,self.escBusy,self.rangeSource=nil,nil,nil
    -- A choice made on the check card ends once it is stored and live. Behind the step's own restart it is on trial there.
    if not (self.escResume or self.rebootPending or next(self.dirty)) then self.escPickEdited = nil end
    self.escFoundBefore = nil
    -- A take-over that was cut off never came to its end.
    if self.escOperation == "take" then self.escOperation = nil end
    self.data.motor_telemetry, self.motorTelemetryAt, self.escShown, self.escWaitAt, self.escSeen, self.escLostAt = nil, nil, nil, nil, nil, nil
    self.preparationDone,self.preparationCard=nil,nil
    self.tailPinRefused,self.tailPinNotice,self.stayNotice=nil,nil,nil
    self.governorLoaded,self.governorSpeeds,self.governorChanged,self.governorFilterLoaded=nil,nil,nil,nil
    self.rescue=nil
    if not self.pitchFullChanged then self.pitchLoaded, self.pitchFull = nil, nil end
    self.data.battery_config, self.data.battery_profile, self.data.smartfuel_config = nil, nil, nil
    self.data.analog, self.analogAt = nil, nil
    self.statusQueued, self.statusWaiting, self.beforeStatusWait = nil, nil, nil
    -- Before the board's identity is known both sides are nil, which is no record of a past visit.
    local mcuId=self:session().mcu_id
    self.recoveryRequired=mcuId~=nil and self:session().helicopterSetupRecovery==mcuId
    self.loadingText, self.loadTotal = self.L.loading, #READS + 66
    -- The status line shows the load and its count until the load is ready, also over the card a
    -- restart left on screen, so a reload never reads like the restart still to come.
    self.loadActive, self.message = true, self.L.loading
    self.locked = false
    self:blockArming()
    self:read("status", function(d)
      if (d.arming_disable_flags & (1 << 16)) == 0 then self:fail("arming_disable", "not active"); return end
      local count = d.servo_count
      if count > 26 or (count > 8 and count < 18) then self:fail("status", "servo count"); return end
      self.loadTotal = #READS + 40 + count
      self.locked = true; self:acceptStatus(d)
    end)
    if self.loadHistory then self:run(function() self:loadHistory() end) end
    if self.historyMode then
      self:run(function()
        self.ready, self.transition, self.buildRequested = true, nil, true
        if self.logInfo then self:log("info", "load ready, history only") end
        self.message = self.L.ready; self:rebuild()
      end)
      return
    end
    -- An FC below API 12.10 gets the reason instead of reads it cannot answer.
    if not self:apiSupported() then
      self:run(function()
        self.ready, self.transition, self.buildRequested, self.apiTooOld = true, nil, true, true
        if self.logInfo then self:log("info", "load stopped, API %s", self:session().apiVersion) end
        self.message = self.L.apiTooOld; self:rebuild()
      end)
      return
    end
    for _, api in ipairs({ "servo_override", "mixer_override", "motor_override" }) do
      local name = api
      self:run(function() self.bus:load(name) end)
    end
    self:run(function() self:release(true) end)
    -- Old firmware can acknowledge a five-byte override while ignoring its
    -- timeout. Probe each parser with OFF only: valid five bytes must succeed
    -- and invalid four bytes must be explicitly refused, never just time out.
    local servoCandidate,mixerCandidate=false,false
    -- The two four-byte writes are refused on purpose; the queue logs each refusal as a warning.
    if self.logDebug then self:log("debug", "override probe: two four-byte OFF writes, a refusal is the expected answer") end
    self:write("servo_override",{servo_id=0,action=2001,timeout=500},function(_,err) servoCandidate=err==nil end,true)
    self:action("servo_override",OverrideTime.PROBES.servo_override.payload,function(_,err) self.timedServo=servoCandidate and err=="refused" end,true)
    self:write("mixer_override",{index=0,value=2501,timeout=500},function(_,err) mixerCandidate=err==nil end,true)
    self:action("mixer_override",OverrideTime.PROBES.mixer_override.payload,function(_,err)
      self.timedMixer=mixerCandidate and err=="refused"
      self.timed=self.timedServo and self.timedMixer
      if self.logDebug then self:log("debug", "timed overrides servo=%s mixer=%s", tostring(self.timedServo), tostring(self.timedMixer)) end
    end,true)
    for _, name in ipairs(READS) do
      local api = name
      -- Bulk adjustment/servo tables can exceed the firmware's 320-byte
      -- telemetry response buffer. Read their records through the Suite APIs.
      if api == "smartfuel_config" and not self.powerFields.supportsSmartFuel(self:session().apiVersion, self.powerApiVersion) then
        self:run(function() self:loadProgress() end)
      elseif api == "adjustment_ranges" then
        self:readRecords(api, "get_adjustment_range", "adjustment_range")
      elseif api == "servo_configurations" then
        self:readRecords(api, "get_servo_config", "servo_config", true)
      else self:read(api, function(d, err)
        if err and (api == "battery_config" or api == "battery_profile" or api == "smartfuel_config") then d = nil end
        if api == "board_alignment_config" and d then
          for _, key in ipairs({"roll_degrees", "pitch_degrees", "yaw_degrees"}) do d[key] = self.math.signed(d[key]) end
        end
        self.data[api] = d; self:loadProgress()
        if api == "status" then
          -- The ARM box bit is identified by BOXIDS below, never assumed to be bit zero.
          self:acceptStatus(d)
        end
      end, api == "tail_motor_output" or api == "board_info" or api == "telemetry_config"
        or api == "battery_config" or api == "battery_profile" or api == "smartfuel_config",
        api == "tail_motor_output" and {0} or nil) end
      self:run(function()
        -- A reload reads current RAM; unsaved APIs retain their original discard baseline.
        -- Mode extras share the mode table's dirty flag and rollback boundary.
        if not self.dirty[api] and not (api == "mode_ranges_extra" and self.dirty.mode_ranges) then
          self.saved[api] = copy(self.data[api])
        end
      end)
      self:run(function() self:sentFromData(api) end)
    end
    -- Loading many API blocks can take seconds over telemetry. Read the lock
    -- again immediately before offering bench controls.
    self:read("status", function(d) self:acceptStatus(d) end)
    self:run(function()
      self.identity = self:session().mcu_id
      local inputs = self.data.mixer_input.inputs
      if not inputs[4] or not self.data.status.pid_profile_count or self.data.status.pid_profile_count < 1 then
        self:fail("status", "configuration"); return
      end
      -- A 4.7 development build can report API 12.10 before it carried a cell count per
      -- battery profile; the wizard is not offered there either.
      local battery = self.data.battery_config
      if battery and not battery.hasProfileCells then
        self.ready, self.transition, self.buildRequested, self.apiTooOld = true, nil, true, true
        if self.logInfo then self:log("info", "load stopped, no per-profile battery cells") end
        self.message = self.L.apiTooOld; self:rebuild(); return
      end
      self.startTail = self.data.mixer_config.tail_rotor_mode
      self.savedRebootPending = self.rebootPending
      self.ready, self.transition, self.buildRequested = true, nil, true
      if self.logInfo then self:log("info", "load ready") end
      self.loadActive = nil
      self:sayReady()
      self:rebuild()
    end)
  end
  function w:poll()
    if self.historyMode or self.modelPreparationCard then return end
    local time = now()
    if time - (self.lastPoll or 0) < 20 then return end
    self.lastPoll = time
    local attitudeCheck=self.step==1 and self.cards and self.cards[self.card] and self.cards[self.card].art=="attitude"
    -- Switch learning reads the channels three polls in four; STATUS keeps its turn.
    local switches=self.step==3 or self.step==4
    self.pollIndex = (self.pollIndex or 0) % ((attitudeCheck or switches) and 4 or 3) + 1
    -- The receiver step shows only the channels: no servo poll there, so the bars follow the
    -- sticks twice as often; STATUS keeps its turn.
    local channelsOnly = self.step == 2 and not self.motorHold
    local api = switches and (self.pollIndex==1 and "status" or "rc") or
      channelsOnly and (self.pollIndex==1 and "status" or "rx_channels") or
      attitudeCheck and (self.pollIndex%2==1 and "attitude" or self.pollIndex==2 and "status" or "servo") or
      self.pollIndex == 1 and "status" or self.pollIndex == 2 and "servo" or
      ({ [1] = "attitude", [2] = "rx_channels", [3] = "rc", [4] = "rc", [10] = "motor", [11] = "motor_telemetry",
        [12] = self:escRangeOwed() and "motor_telemetry" or "motor", [14] = "rc_command", [17] = self:motorised() and "motor" or "rc_command" })[self.step]
    -- On Power cards, replace the unused servo poll with one nine-byte selected-source reading.
    local card = self.cards and self.cards[self.card]
    if self.step == 11 and card and card.power and self.pollIndex == 2 then api = "analog" end
    -- A STATUS that did not come goes before the output: without it the test ends.
    if self.motorHold then api = not self.statusAskAt and now() >= (self.motorAskAt or 0) and "motor" or nil end
    if not api then return end
    local selectedSources = self.sent.battery_config or self.saved.battery_config
    -- An idle bus holds no queued or pending job, so the previous poll's job is free again.
    local job = self.bus:idle() and self.pollJob
    if not job then
      job = {}
      job.after = function(d, err) self:pollReply(job, d, err) end
      self.pollJob = job
    end
    -- A reading only shown may go unanswered. Everything else ends a test that relies on it.
    job.api, job.optional, job.sendIf, job.timeout, job.besideMotor = api, api == "analog" or api == "attitude", nil, nil, nil
    if self.motorHold then self:besideMotor(job, "motorAskAt") end
    -- The steps count these readings, and the next poll brings another one.
    job.passing = api == "rc" or api == "rx_channels"
    job.voltageSource = selectedSources and selectedSources.voltageMeterSource
    job.currentSource = selectedSources and selectedSources.currentMeterSource
    self.bus:add(job)
  end
  function w:pollReply(job, d, err)
    local api = job.api
    -- The last attitude stands, with its age, until the next poll answers; so does the output while a motor test runs.
    -- So does a STATUS that was still out as a motor test began (motorTick), also where the test is over by now. Any other
    -- STATUS without an answer is a failure of the page and does not come here.
    if err and (api == "attitude" or api == "status" and job.besideMotor or api == "motor" and self.motorHold) then return end
    if api == "motor" then self.motorAskAt = nil end
    self.data[api] = not err and d or nil
    if api == "analog" then
      self.analogAt = not err and now() or nil
      self.analogSources = {voltageMeterSource = job.voltageSource, currentMeterSource = job.currentSource}
    end
    if api == "motor_telemetry" then self.motorTelemetryAt = now() end
    if api == "attitude" then self.attitudeAt = now() end
    if api == "rc" then self.rcAt = now() end
    if api == "rx_channels" then self.rxChannelsAt = now() end
    if api == "status" then
      self:acceptStatus(d)
    end
    if api == "motor" and d and self.motorHold then self:motorOutput(d) end
    if self.onLive then self.onLive(api, d) end
  end
  function w:motorised() return self.data.mixer_config and self.data.mixer_config.tail_rotor_mode ~= 0 end
  -- The governor mode as the firmware runs it: OFF while the GOVERNOR feature (bit 26) is off.
  function w:governorMode()
    if (self.data.feature_config.enabledFeatures & (1 << 26)) == 0 then return 0 end
    return self.data.governor_config.gov_mode
  end
  -- The RPM source is either bidirectional DShot (motor_config) or the wire sensor (feature bit
  -- 28), never both. DShot150 sends no RPM back, so it cannot be the DShot source.
  function w:setRpmSource(dshot)
    if dshot and self.data.motor_config.motor_pwm_protocol == 5 then self.message = self.L.dshot150NoRpm; return end
    self:feature(28, not dshot, true)
    if (self.data.motor_config.use_dshot_telemetry ~= 0) ~= dshot then
      self:field("motor_config", "use_dshot_telemetry", dshot and 1 or 0, true)
    end
  end
  -- The mixer servos the swash type and the tail need, whatever the board's outputs: none without a
  -- swashplate, two on the 90 degree types (5 and 6), three otherwise; servo 4 for a servo tail.
  function w:neededServos()
    local swash = self.data.mixer_config.swash_type
    local cyclic = swash == 0 and 0 or (swash == 5 or swash == 6) and 2 or 3
    local list = {}; for i = 0, cyclic - 1 do list[#list + 1] = i end
    if not self:motorised() then list[#list + 1] = 3 end
    return list
  end
  -- The PWM servo count, and whether bus servo output (FBUS or SBUS) is on. With it on, the flight
  -- controller counts its PWM servos, 8 at most, and then 18 bus servos. The count decides, not the
  -- port functions: the servo table is laid out by it, and the port list omits ports that are not
  -- available.
  function w:servoLayout(count)
    if not count then
      local d = self.data.servo_configurations
      count = d and d.servo_count or 0
    end
    if count > 8 then return count - 18, true end
    return count, false
  end
  -- The needed servos that have a PWM output.
  function w:servos()
    if not self.data.servo_configurations then return {} end
    local count, busOut = self:servoLayout()
    if not busOut then count = math.min(count, self.data.status.servo_count or 0) end
    local list = self:neededServos()
    for i = #list, 1, -1 do if list[i] >= count then list[i] = nil end end
    return list
  end
  function w:tick()
    self.editLogged = nil
    if self.logInfo then self:logChanges() end
    if self.escParams and self.escParams:observe(self.escSignature) and not self.escBusy then
      self:escResult(nil,"restart")
    end
    if self.linkTick then self:linkTick() end
    if self.attitudeView then
      self.attitudeView:update(self.data.attitude,self.attitudeAt,now(),
        self.active and self.ready and self.locked and not self.transition and not self.error and self:allowed())
    end
    if not self.active then
      -- Still here a second later: the pass that had asked was stopped. Not sooner, the host closes in a pass of its own.
      if self.leaving and now() - self.leaving > 100 then self:leave() end
      return
    end
    if self.memoryStop then self:memoryStopTick()
    elseif self.memoryOwed and not self.transition and not self.escBusy and not (self.linkBusy and self.linkBusy()) then
      self:stopForMemory(self.memoryOwed)
    end
    if not self:allowed() then
      if not self.suspended then
        self:log("warn", "link lost or armed, tests stopped")
        -- What was asked before the loss is dropped first: no answer of then, nor a failure cut off, counts once the link is back.
        self.bus:cancel(); self.bus.failure = nil
        self.suspended, self.escBusy, self.closing, self.leaveTarget = true, nil, nil, nil
        self:release(); self.message = self.L.disconnected
        self.ready = false; self:rebuild()
      end
      return
    end
    if self.suspended then
      self.suspended,self.disconnectExit = nil,nil
      if self.logInfo then self:log("info", "link back") end
      if self.rebootPhase then self.rebootPhase = nil; self.rebootPending = nil; self:load()
      -- The link was not usable when the page opened and nothing was written: read it now.
      elseif not self.bus.wrote then self:load()
      else
        self.error = "link"; self.message = self.L.reload
        -- The pilot was asked to unplug the battery: read again by itself and come back on the check card.
        if self.escAwaitsPower and self:escAwaitsPower() then
          self.escPortNew, self.escResume = "cycled", true
          if self.logInfo then self:log("info", "ESC telemetry goes on after the battery") end
          self:retry()
        end
      end
      return
    end
    -- A failure that was cut off comes before anything else that could take its place.
    if self.bus.failure then self.bus:tick(); return end
    if self.rebootPhase and self.rebootPhase ~= "sent" then
      if now() - self.rebootAt > 3000 then self.rebootPhase = nil; self:fail("reboot", "timeout"); return end
      if now() - self.rebootAt >= 200 and self.bus:idle() then
        self:read("status", function(d, err)
          if err or not d or d.reboot_required ~= 0 then return end
          self.rebootPhase, self.rebootPending = nil, nil
          if self.logInfo then self:log("info", "answer behind the restart") end
          self:load()
        end, true)
      end
      if not self.bus:idle() then self.bus:tick() end
      return
    end
    if self.cleanupFailed and self:cleanupLeft()==0 and not self.error then
      self:fail("cleanup",self.L.cleanupFailed);return
    end
    -- Behind a STATUS that is too old no value goes out any more, the check below ends the test.
    if self.motorHold and self.ready and not self.error and now() - (self.statusAt or 0) <= 300 and self:motorTick() then return end
    -- STATUS preempts long indexed writes and wiring trials. Check expiry before
    -- waiting for the transport, so an unanswered request cannot keep a hold alive.
    if self.ready and self.locked and not self.error and not self.rebootPhase then
      local age = now() - (self.statusAt or 0)
      if age > 300 then
        -- No stale status may authorize an edit or keep a test running. An idle
        -- read-only visit can await its outstanding fresh reply without claiming
        -- that configuration was lost. Mutations and tests still fail closed.
        if self.transition or self.motorHold or next(self.holds) or self.trial or not self.bus:readOnly() then
          self:fail("status", self.L.stale); self.message = self.L.stale; return
        end
        if not self.statusWaiting then
          self:log("warn", "status late, controls paused")
          self.beforeStatusWait, self.statusWaiting = self.message, true
          self.canEdit, self.canNext, self.message = false, false, self.L.checkingStatus
          self:release()
        end
      end
      if age > (self.motorHold and MOTOR_STATUS_AGE or 100) and not self.statusQueued and now() >= (self.statusAskAt or 0) then
        local job = { api = "status", after = function(d, err)
          self.statusQueued = nil
          if err then return end
          self.statusAskAt = nil
          self:acceptStatus(d)
          if self.onLive then self.onLive("status", d) end
        end }
        self.bus:urgent(self.motorHold and self:besideMotor(job, "statusAskAt") or job)
        -- Behind it: noted alone, it would keep every later one away.
        self.statusQueued = true
      end
    end
    if not self.bus:idle() then self.bus:tick(); return end
    -- The page waits, and nothing is out that could end that: a pass was stopped before it had asked. Said as a failure, so
    -- that Retry goes on. What the pilot has changed stands.
    -- The ESC step waits like that behind a save that is through, where the reading behind it was not asked for.
    local waits = self.transition or not self.ready
    if (waits or self.escBusy) and not self.error and not self.memoryStop and self:cleanupLeft() == 0 then
      self.rebootPhase = nil
      self:fail(waits and "status" or "esc_parameters", "cancelled"); return
    end
    -- After a memory stop only the queued save, discard and close run, on the transport above:
    -- no card is built, no live write is sent, nothing is polled.
    if self.memoryStop then return end
    if self.buildRequested and self.ready then
      -- Only a plain card move may reuse the step's cards; any other request builds them anew.
      local kept = self.buildRequested == "card" and self.keptCards
      self.buildRequested, self.keptCards = nil, nil
      if self.overview then self:rebuild(); return end
      if self.historyMode then self:buildHistory();self:rebuild();return end
      -- A pending power-cycle acknowledgement comes first, so its marker can still be cleared.
      if self.apiTooOld and not self.recoveryRequired then
        self.cards={self:cardDef(self.L.apiTooOldTitle,self.L.apiTooOld,{
          self:value(self.L.fcApi,function() return tostring(self:session().apiVersion or "--") end)
        })}
        self.cards[1].summary=self.L.apiTooOld
        self.card=1;self.validate=function() self.message=self.L.apiTooOld;return false end
        self:rebuild();return
      end
      if self:buildModelPreparation() then self:rebuild();return end
      -- A range transaction owns its motor reboot; first keep ESC restart/readback reachable, until it is read back.
      self.entryRebootGate = self.returnToSuite and self.step >= 11 and self.rebootPending and self.restartFree ~= self.step
        and not (self.step == 11 and self.escRangeExpected and self.escParams and self.escParams.changes) or nil
      if self.entryRebootGate then self:showRebootGate();return end
      local key = STEPS[self.step]
      self.validate, self.onLive, self.commit = nil, nil, nil
      if self.buildPreparation and self:buildPreparation() then self:rebuild();return end
      -- A step whose cards were built with no restart owed causes the one that comes up while it stays open: it
      -- restarts with the servos connected and is not asked about. One brought along from before is.
      if not self.rebootPending then self.restartFree = self.step end
      if self.logDebug and self.rebootPending and self.step >= 11 then
        self:log("debug", "restart owed by %s itself, no restart card", key)
      end
      local model = kept and kept.model
      -- A step may name a check for state its cards captured that no edit reports.
      if model and model.step == self.step and model.edits == self.edits and model.rebootPending == self.rebootPending
        and not (kept.stale and kept.stale()) then
        self.cards, self.validate, self.onLive, self.commit = kept, model.validate, model.onLive, model.commit
        if self.logDebug then self:log("debug", "cards %s kept", key) end
      else
        -- A step's file is read past the tool's chunk cache and its chunk is held here only while
        -- the walk stays on that step: its card set is rebuilt after edits and loads without
        -- reading the card again, and the step's code leaves once another step is built rather
        -- than staying until the wizard's area is left. A step entered again reads its file from
        -- the card again. The chunk is run anew for every build, as a cached one was before.
        local held = self.stepChunk
        if not held or held.key ~= key then
          local root = _G.rfsuite
          local uncached = root and root.utils and root.utils.loadScriptUncached
          local stepPath = BASE .. "app/pages/helicopter_setup/steps/" .. key .. ".lua"
          local stepChunk, err
          if type(uncached) == "function" then stepChunk, err = uncached(stepPath, root.loadMode or "t")
          else stepChunk, err = loadScript(stepPath, "t") end
          held = { key = key, chunk = assert(stepChunk, err) }
          self.stepChunk = held
          if self.logTrace then self:log("trace", "step file %s read", key) end
        end
        self.cards = held.chunk()(self)
        self.cards.model = { step = self.step, edits = self.edits, rebootPending = self.rebootPending,
          validate = self.validate, onLive = self.onLive, commit = self.commit }
        if self.logDebug then self:log("debug", "cards %s built, %s", key, #self.cards) end
      end
      self.card = math.min(self.card, #self.cards)
      if self.cards[self.card].enter and not self.stepMenu then
        -- The entry runs after the release before it, a pass or more later. By then the step menu may be
        -- open or a question asked (a jump with staged changes), both of which release the card's holds, or
        -- another card entered: only the latest card entry runs, and only on its card.
        local enter, cards, card = self.cards[self.card].enter, self.cards, self.card
        self.entrySeq = (self.entrySeq or 0) + 1
        local seq = self.entrySeq
        self:afterRelease(function()
          if seq ~= self.entrySeq or self.stepMenu or self.confirmExit or self.transition
            or self.cards ~= cards or self.card ~= card then
            if self.logTrace then self:log("trace", "card %s entry skipped: left before it ran", card) end
            return
          end
          enter()
        end)
      end
      self:rebuild(); return
    end
    if not self.ready or self.error or self.transition then return end
    if self.trialTick and self:trialTick() then return end
    if self.live and next(self.live) then
      local api = next(self.live); self.live[api] = nil
      if self.logInfo then self:log("info", "live write %s", api) end
      self:sendDirty(api); return
    end
    if self.escTick and self:escTick() then return end
    if self.holdPollTurn then
      self.holdPollTurn, self.lastPoll = nil, nil
      self:poll(); return
    end
    local refreshed = false
    -- Finish one round of due holds, then reserve a turn for live output reads.
    for _, h in pairs(self.holds) do
      if now() >= h.due then
        h.due = now() + 100
        local d = h.kind == "servo" and { servo_id = h.index, action = h.value } or { index = h.index, value = h.value }
        if h.timed then d.timeout = 3000 end
        self.bus:add({ api = h.kind .. "_override", write = true, override = true, data = d })
        refreshed = true
      end
    end
    if refreshed then self.holdPollTurn = true; return end
    self:poll()
  end
  return w
end
return M
