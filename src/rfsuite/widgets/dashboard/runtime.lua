local Runtime = {}

local SYSTEM_THEME_BASE = _G.rfsuite.paths.core .. "/widgets/dashboard/themes/"
local USER_THEME_BASE = _G.rfsuite.paths.user .. "/dashboard/"
local AUDIO_LOG_FORCE = false
local SPLASH_READY_HOLD_SECONDS = 1.0
-- The steady-state pass rate, and the faster one used only while a start is in progress.
--
-- Everything the widget does per pass is behind this gate, and during the connect chain that
-- includes advancing the chain itself: one task per pass, one queue turn per pass, a dozen
-- round trips end to end. There the pass rate IS the start duration. Once the dashboard is up
-- nothing is left that a faster pass would finish sooner -- the repaint is throttled to 2 Hz
-- of its own accord -- and this runs in the Lua state every widget on the radio shares, so the
-- steady-state rate is left exactly where it was.
local LOGIC_TICK_SECONDS = 0.1
local LOGIC_TICK_STARTING_SECONDS = 0.05
local SPLASH_SOFT_TIMEOUT_SECONDS = 25.0
-- How long the gate waits for SmartFuel where a flight went on after a link loss.
local SPLASH_FLIGHT_FUEL_SECONDS = 4.0
-- Boxes rendered per JOB pass by the stepped scene build. Provisional -- to be calibrated
-- by offline instruction accounting; what matters structurally is that it is a constant,
-- so a pass's build cost no longer scales with the theme's object count.
local BUILD_BOXES_PER_PASS = 8
-- The telemetry read runs on the display's own cadence rather than on every logic tick:
-- ~25 sensor reads per call, and the render key that consumes them already updates at 2 Hz,
-- so reading faster only spends the pass budget. The state machine downstream reads values
-- up to half a second old, which the audio events tolerate.
local TELEMETRY_READ_SECONDS = 0.5
-- How often the master volume is refreshed while the dashboard is not ready and the
-- announcements do not run. It has to stay well under VOLUME_GAP_SECONDS in lib/audio.lua: a
-- longer pause between two refreshes is taken there for another Lua state's turn.
local VOLUME_REFRESH_SECONDS = 0.5


local requireModule = (_G.rfsuite and _G.rfsuite.require)
if not requireModule then
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local rChunk = loadScript(_G.rfsuite.paths.core .. "/lib/require.lua", mode)
  if rChunk then
    local ok, res = pcall(rChunk)
    if ok and type(res) == "function" then
      requireModule = res
    end
  end
end
requireModule = requireModule or function(path)
  local fullPath = string.sub(path, 1, 1) == "/" and path or (_G.rfsuite.paths.core .. "/" .. path)
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(fullPath, mode)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then return mod end
  end
  return nil
end

local Log = requireModule("lib/log.lua")
--- pcall for code of the suite. EdgeTX raises its instruction limit once in a widget call and lets the rest of the call run
--- on, so what it stopped is run again at once and goes through (lib/require.lua does the same for a module). Never for
--- code of a pilot's theme, which may not end.
local function runWhole(fn, ...)
  local ok, result = pcall(fn, ...)
  if not ok and type(result) == "string" and string.find(result, "CPU limit", 1, true) then return pcall(fn, ...) end
  return ok, result
end
local PreferencesModule = requireModule("lib/preferences.lua")
local ModelPreferences = requireModule("lib/model_preferences.lua")
local DashboardAudio = requireModule("lib/audio.lua")
local DashboardSplash = requireModule("widgets/dashboard/splash.lua")
-- Set while the ELRS provider is due to be unloaded but is not idle yet; see releaseElrsProvider.
local elrsReleasePending = false
local function standbyModule(self)
  if self._standbyModule then return self._standbyModule end
  elrsReleasePending = false
  local module = requireModule("widgets/dashboard/standby.lua")
  if module and type(module.acquire) == "function" then module.acquire(self._standbyModuleOwner) end
  self._standbyModule = module
  return module
end
local function elrsModules(self)
  self._standbyElrsConfig = self._standbyElrsConfig or requireModule("lib/elrs_config.lua")
  self._standbyCrsf = self._standbyCrsf or requireModule("lib/crsf.lua")
  return self._standbyElrsConfig, self._standbyCrsf
end
local function cancelStandbyElrs(self, reason)
  local config = self._standbyElrsConfig
  if self._standbyElrsActive and config and type(config.cancel) == "function" then
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.standby", "debug", "no longer using the ELRS read: %s", tostring(reason))
    end
    config.cancel(self._standbyElrsOwner, reason)
    if self._standbyCache and self._standbyElrsIdentity and type(config.snapshot) == "function" then
      local Standby = standbyModule(self)
      Standby.setElrsSnapshot(self._standbyCache, config.snapshot(self._standbyElrsIdentity))
    end
  end
  self._standbyElrsActive = false
end
-- The ELRS provider is loaded for standby and for the TX power alert. When the last standby screen
-- closes and the alert is off, it is unloaded with its power decoder; lib/crsf.lua stays, since the
-- MSP transport and the telemetry drain share that one frame multiplexer. Only an idle provider is
-- unloaded: a lease means another consumer still talks to the module through it, and a pending
-- drain means late replies of a cut-short conversation may still be queued, which a fresh instance
-- would take for its own. Until then the release is retried on later passes, draining as it goes.
-- Every dashboard widget runs its own copy of this file, so a standby screen another widget opened
-- since is seen by its display module in the shared registry, and leaves the release to that one.
local releaseElrsProvider
do
  -- The standby display module's key in the shared registry, joined once rather than on every retry.
  local STANDBY_MODULE_KEY = _G.rfsuite.paths.core .. "/widgets/dashboard/standby.lua"
  function releaseElrsProvider(self)
    local rf = _G.rfsuite
    local modules = type(rf) == "table" and rf.modules or nil
    if type(modules) == "table" and modules[STANDBY_MODULE_KEY] ~= nil then
      elrsReleasePending = false
      return
    end
    local config = type(rf) == "table" and rf.elrs_config or nil
    if type(config) == "table" and type(config.idle) == "function" then
      local idle, held = config.idle()
      if not idle then
        elrsReleasePending = true
        if not held and type(config.drain) == "function" then
          config.drain({ crsf = rf.crsf_manager, now = type(getTime) == "function" and getTime() / 100 or 0 })
        end
        return
      end
    end
    elrsReleasePending = false
    if type(rf) == "table" and type(rf.clearModule) == "function" and DashboardAudio
        and type(DashboardAudio.releaseElrsConfig) == "function"
        and DashboardAudio.releaseElrsConfig(self.preferences and self.preferences.audio_events) then
      rf.clearModule("lib/elrs_config.lua")
      rf.clearModule("lib/elrs_power.lua")
      rf.elrs_config = nil
    end
  end
end
local function releaseStandby(self, reason)
  -- Called on every background pass and every pass with the tool open, so only a release that
  -- has something to let go of says so.
  if self._standbyModule ~= nil and Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.widget.standby", "debug", "released: %s", tostring(reason))
  end
  cancelStandbyElrs(self, reason)
  if self._job and self._job.kind == "standby" then self._job = nil end
  if self._treeKind == "standby" then
    -- Built, key and the record's key first: a stop between the clear and them would leave an
    -- empty screen marked as built, or on record as the build for this key, and the entry point
    -- keeps `built` after a stop that interrupted no job. The kind stays until after the clear,
    -- so the next release still clears a tree that a stop before the clear left standing.
    self.built = false
    self.renderKey = nil
    self._treeKey = nil
    self._wideButtons = nil
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    if self._zeroPage then
      self.state.unreadIsZero = nil
      self.state.derived = self._zeroPage.next
      self._zeroPage = nil
    end
    self._treeKind = nil
  end
  local module = self._standbyModule
  self._standbyModule = nil
  self._standbyCache = nil
  self._standbyItems = nil
  self._standbyLayout = nil
  self._standbyTexts = nil
  self._standbySnapshotTexts = nil
  self._standbyTextI18n = nil
  self._standbyFullscreen = nil
  self._standbyElrsIdentity = nil
  self._standbyElrsIdentityAt = nil
  self._standbyElrsConfig = nil
  self._standbyCrsf = nil
  if module and type(module.release) == "function" then
    module.release(self._standbyModuleOwner)
    if type(module.consumerCount) == "function" and module.consumerCount() == 0 then releaseElrsProvider(self) end
  elseif elrsReleasePending then
    releaseElrsProvider(self)
  end
end
local MspRuntime = requireModule("tasks/msp/runtime.lua")
local I18nModule = requireModule("i18n/init.lua")
local Sensors = requireModule("lib/sensors.lua")
local DerivedSnapshot = requireModule("widgets/dashboard/derived.lua")
local LogSink = requireModule("lib/log_sink.lua")
if LogSink and type(LogSink.configure) == "function" then
  LogSink.configure("dashboard")
end

local RSS1_SOURCES = { "1RSS", "RSS1", "rssi1" }
local RSS2_SOURCES = { "2RSS", "RSS2", "rssi2" }
-- Box sources that are a text and the severity of it: naming either declares both, because a
-- colour closure can read only what the derived snapshot carries. The two rows are the speed
-- controller's health on file since the flight controller connected and what it is reporting on
-- this pass; they are separate pairs on purpose, so a surface asking for one is not handed the
-- other. Built once rather than per theme load, and walked where the sources are collected.
local PAIRED_SOURCES = {
  { "esc_status", "esc_status_level" },
  { "esc_status_live", "esc_status_live_level" },
}
local THROTTLE_INFLIGHT_THRESHOLD = 35
local THROTTLE_INFLIGHT_THRESHOLD_DIRECT = 8
local RPM_INFLIGHT_THRESHOLD_DIRECT = 500
local CURRENT_INFLIGHT_THRESHOLD_DIRECT = 8

-- The connect chain reports the step it is on by its module name -- an identifier, not
-- something to put in front of a pilot. Those names already have wording of their own under
-- `app.onconnect.*`, which is what the tool's own start screen shows (ONCONNECT_TEXT in
-- ui/home.lua), so the splash reads the same strings and the two screens say the same thing.
--
-- The text is taken through the build marker rather than by concatenating the task name onto a
-- prefix and asking i18n.t() for it. Translation here happens when the install is packaged: the
-- precompile step rewrites a call whose key is a literal into the translated string, and
-- bin/package/build_package.py then copies i18n/init.lua alone, without a locale bundle behind
-- it. A computed key is the one shape that step cannot rewrite, and at runtime there is nothing
-- left to resolve it against, so "app.onconnect.<name>" would reach the screen as it stands.
--
-- The names come from tasks/events/onconnect/manifest.lua. One added there without an entry
-- here keeps the generic line, which is the right way round: a missing step name costs wording,
-- a missing string would cost the sentence.
local ONCONNECT_STEP_TEXT = {
  apiversion        = "@i18n(app.onconnect.apiversion)@",
  uid               = "@i18n(app.onconnect.uid)@",
  rtc               = "@i18n(app.onconnect.rtc)@",
  status            = "@i18n(app.onconnect.status)@",
  telemetry         = "@i18n(app.onconnect.telemetry)@",
  flight_stats      = "@i18n(app.onconnect.flight_stats)@",
  dataflash_summary = "@i18n(app.onconnect.dataflash_summary)@",
  battery_config    = "@i18n(app.onconnect.battery_config)@",
  governor_config   = "@i18n(app.onconnect.governor_config)@",
  esc_sensor_config = "@i18n(app.onconnect.esc_sensor_config)@",
  smartfuel_config  = "@i18n(app.onconnect.smartfuel_config)@",
  name              = "@i18n(app.onconnect.name)@",
  model_params_sync = "@i18n(app.onconnect.model_params_sync)@",
  model_name_sync   = "@i18n(app.onconnect.model_name_sync)@"
}

local utils = { Governor = requireModule("lib/governor.lua") }

--- Takes the tree off the screen, and with it the list of its controls that answer a tap beside them. Every tree goes this
--- way, or it could be pressed after it has gone; releaseStandby above does the same for itself.
function utils.clear(self)
  self._wideButtons = nil
  lvgl.clear()
  -- A page that read 0 to its end has gone (utils.themeReadsZero). The mark last, so that a stop in between is made up for.
  if self._zeroPage then
    self.state.unreadIsZero = nil
    self.state.derived = self._zeroPage.next
    self._zeroPage = nil
  end
end

--- Puts the tree `nodes` on the screen in place of the one that stands. `from`: a tree of the full screen, whose buttons from
--- that node on are readied for a finger (widgets/dashboard/button_touch.lua): each answers when it is held, and a control named
--- `wide` a finger just beside it. Nil for a zone, which takes no touch, and for in-flight tuning, where a held control has a
--- meaning of its own. The controls count once the tree stands: a build that raises leaves none. Answers when the old tree
--- was gone, for the view's timing line.
function utils.show(self, nodes, from)
  local wide = nil
  if from then
    local Touch = requireModule("widgets/dashboard/button_touch.lua")
    wide = Touch and Touch.ready(nodes, from) or nil
  end
  utils.clear(self)
  local clearedAt = getTime and getTime() or 0
  lvgl.build(nodes)
  if wide then wide.pass, wide.nodes, self._touchDue = self._shmPass, nodes, true end
  self._wideButtons = wide
  if from and self._traceOn then
    Log.emitf("rfsuite.widget.view", "trace", "screen of %d nodes stands, %d controls take a tap beside them", #nodes, wide and #wide or 0)
  end
  return clearedAt
end

local function isTruthy(value)
  return value == true or value == 1 or value == "1" or value == "true"
end

local function shouldLogAudio(self)
  if AUDIO_LOG_FORCE then return true end
  local prefs = self and self.preferences
  local general = prefs and prefs.general
  return isTruthy(general and general.developer_tools)
end

--- The stored colour scheme, for the surfaces drawn before a theme.
function utils.colorScheme(self)
  local prefs = self.preferences
  local general = prefs and prefs.general
  return general and general.color_scheme
end

function utils.log(self, msg, level)
  if Log and type(Log.emit) == "function" then
    Log.emit("rfsuite.audio", msg, level, shouldLogAudio(self))
  end
end

--- A milestone: one info line that ends with what this Lua state and the radio have left. Asked
--- first, so with nobody recording it builds nothing and pushes no Session Logs entry out. For
--- rare events only: creation, a phase, a theme, the connection.
function utils.milestone(tag, fmt, ...)
  if not (Log and type(Log.recording) == "function" and Log.recording()) then return end
  local ok, text = pcall(string.format, fmt, ...)
  Log.emit(tag, (ok and text or tostring(fmt)) .. ", " .. Log.resources(), "info")
end

--- A line of the base log, which stands at every level: the same words, and the memory figures
--- only while somebody is recording, so a radio left at off pays one call here.
function utils.withResources(msg)
  if Log and type(Log.recording) == "function" and Log.recording() then
    return msg .. ", " .. Log.resources()
  end
  return msg
end

--- This Lua state's memory in whole kB, and the highest figure seen since load. It is sampled at
--- the state line and around each build, so the peak is the highest SAMPLE, not a true maximum.
function utils.luaKb(self)
  local kb = math.floor(collectgarbage("count") + 0.5)
  if kb > (self._luaPeak or 0) then self._luaPeak = kb end
  return kb
end

local function audioLog(self, msg, level)
  utils.log(self, msg, level)
end

local function widgetLog(self, msg, level)
  if Log and type(Log.emit) == "function" then
    Log.emit("rfsuite.widget", msg, level or "debug")
  end
end

local function nowSeconds()
  if getTime then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then
      return value / 100
    end
  end

  if os and type(os.clock) == "function" then
    return os.clock()
  end

  return 0
end

-- How often the usage line below is written, in seconds.
--
-- Reporting only when the figure RISES was the obvious shape and it is the wrong one: a widget
-- whose very first pass is also its worst -- which is exactly the widget a bug report is about --
-- states its number once and is then silent for the rest of the session. A fixed interval keeps a
-- current figure in the log for as long as the widget is alive, and it gives the end of the lines
-- a meaning they otherwise do not have: a widget that has stopped reporting has stopped
-- refreshing.
local USAGE_REPORT_INTERVAL = 5

-- How long a hole between two passes has to be before it is worth a line.
--
-- Three quanta. The firmware calls a widget's refresh() from its menus task on a fixed period and
-- never catches up (radio/src/tasks.cpp, MENU_TASK_PERIOD; the call site is LuaWidget::refresh in
-- lua_widget.cpp), so a pass that overruns its slot costs the NEXT slots rather than running
-- twice, and every gap is a multiple of that period. Two slots in a row is ordinary on a busy
-- start-up; a hole this long is what anything timed from a pass overruns by, and on this widget
-- the shortest deadline of the lot is the in-flight overlay's value pulse.
local PASS_GAP_REPORT = 0.15

-- Which shared-memory slot carries this widget's heartbeat, and how the two figures are packed
-- into the one integer it holds.
--
-- **The map of the sixteen slots is in tasks/events/telemetry_bg/drain.lua**, which allocates
-- them; these are literals rather than a read of that module because nothing on this pass loads
-- it and pulling in the decoder's subtree for two constants would cost more than the feature.
-- Keeping them in step is therefore a manual obligation, and the map is the authority.
--
-- The wrap stays far inside the firmware's `int`: `shmVar` is a plain C int array
-- (radio/src/lua/api_general.cpp), so the packed value must not reach 2^31. It also never lands
-- on zero, because a slot that was never written reads zero and a writer that produced one would
-- be indistinguishable from that.
local SHM_PASS_ID = 15
local SHM_PASS_SHIFT = 256
local SHM_PASS_WRAP = 0x400000

--- Report how much of the per-pass instruction ceiling this widget is consuming.
--
-- EdgeTX gives the widget Lua state a fixed instruction budget per pass, and
-- LuaWidget::foreground (radio/src/lua/lua_widget.cpp) runs this widget's refresh() AND the
-- LVGL reactive-reference sweep callRefs() inside one protected block on that one budget. It
-- stores the share consumed once both have returned, and getUsage() hands exactly that value
-- back for an LVGL widget (luaGetUsage, radio/src/lua/api_general.cpp). So the figure readable
-- here is the PREVIOUS pass's, refresh and sweep together -- which is why it is sampled at the
-- top of a pass, where the object count still describes the tree that sweep walked.
--
-- Past the budget the firmware raises "CPU limit" from inside the sweep, paints its own message
-- over the widget and stops calling refresh() altogether, so the pass that fails can never
-- report itself and no line here can be the failing one. What this gives a bug report is the
-- approach to it, and the point at which the reporting stopped.
--
-- Three figures, because each of them alone misleads. The current sample says what a settled
-- widget costs. The peak over the interval says how close the worst pass in that stretch came,
-- which is the number that decides whether the ceiling gets crossed on a busier screen. The peak
-- since load keeps the worst pass of a session from scrolling out of a card log.
--
-- The value is not bounded by 100: the firmware's hook switches to a per-line mask once the count
-- is up and keeps counting until the raise lands, so an overrunning pass reports what it cost.
-- It is held in a uint8_t, though, so a pass past 255 wraps and reads low -- one more reason to
-- report a stream of figures rather than a single worst one, since a wrapped sample stands out
-- among its neighbours and would silently become the record on its own.
--
-- Nothing here tests the debug level. Log.emitf does that, and below "trace" the line is neither
-- printed, nor put in the session ring, nor written to the card.
local function traceInstructionUsage(self)
  -- Set again below once this pass is timed; a pass that returns before that leaves no hole to act on.
  self._passGap = nil
  if type(getUsage) ~= "function" then return end
  local ok, percent = pcall(getUsage)
  if not ok then return end
  percent = tonumber(percent)
  if percent == nil then return end

  -- What the LAST pass cost, kept where anything else on this pass can read it.
  --
  -- getUsage() answers the figure for the cycle that has just been billed, and this runs at the
  -- very top of refresh -- so on THIS pass it describes the previous one, which is exactly what a
  -- gate wants: work that is optional can look at what the widget has just been costing and stand
  -- aside. The overlay's ground half is the one caller (inflight/prime.lua); nothing else reads it
  -- and nothing decides anything about the dashboard from it.
  self._usageLast = percent
  -- The last call was stopped at the limit. The stop is raised once and the innermost pcall takes it, often for "nothing there", and
  -- what was built of that can stand. A call that comes to 100 has gone through; the stop is counted as 101 (EdgeTX, widgets.cpp).
  if percent > 100 then _G.rfsuite.notePartFailed() end

  -- The cheap path, taken on all but one pass in fifty: two comparisons and a clock read.
  -- Sampling has to happen on every pass, because the peak is the point of the line.
  if percent > self._usageWindowPeak then
    self._usageWindowPeak = percent
    self._usageWindowWork = self._passWork
    if percent >= 50 and self._shmOn then
      Log.emitf("rfsuite.widget", "debug", "long pass: %d%% of the instruction budget, work %s",
        percent, tostring(self._passWork))
    end
  end
  if percent > self._usagePeak then self._usagePeak = percent end

  -- The heartbeat, for a reader outside this Lua state.
  --
  -- A widget whose pass overruns the instruction budget is not called again, so THIS function
  -- cannot report the pass that ends it and no line in the widget's own log can be the failing
  -- one. What says it stopped is that the counter below stops moving, and only something outside
  -- this state can see that -- the shared-memory slots are the one channel there is.
  --
  -- A moving counter rather than a flag, and never zero: nothing clears the slots, not a model
  -- change and not the interpreter being torn down, so a flag left set by a state that has gone
  -- away would mislead for as long as the radio is on, and a slot that was never written reads
  -- zero. It counts PASSES rather than saying "I am alive", which is also what makes it the rate
  -- a reader wants: the difference between two samples over the time between them is the pass
  -- rate, and a widget at twelve per cent of budget and thirty passes a second is a different
  -- machine from one at twelve per cent and four.
  --
  -- `widget.background` bumps the same counter. EdgeTX calls `background()` instead of
  -- `refresh()` for a widget that is not on the visible screen -- one on another screen page, or
  -- behind one of the radio's menu pages (WidgetsContainer::refreshWidgets,
  -- radio/src/gui/colorlcd/mainview/widgets_container.cpp) -- and that pass still runs the
  -- dashboard's background work, so a counter bumped here alone would stand still for as long as
  -- the dashboard is off screen and the reader would record a running widget as stopped. Bumped
  -- by both, it stands still only while the radio calls this widget not at all, which is the case
  -- it exists for: past the instruction budget the radio calls neither (LuaWidget::background
  -- returns at once on a widget that has raised, radio/src/lua/lua_widget.cpp). The few lines
  -- below are repeated there rather than shared through a function, because a call here would
  -- cost every pass that draws.
  --
  -- The gate is sampled on the report window below and cached, not asked per pass: this is a
  -- diagnostic, it belongs behind the debug level like every other, and asking the preferences
  -- for it thirty times a second would be the diagnostic becoming the cost.
  -- Sampled once on the first pass and then on the report window below. Without the first
  -- sample the heartbeat would not start until five seconds in -- and a widget that dies inside
  -- those five seconds is exactly the case worth recording, since the cold-start pass is the
  -- most expensive one this widget has.
  if self._shmOn == nil then
    self._shmOn = Log and type(Log.wanted) == "function" and Log.wanted("debug") or false
    self._traceOn = self._shmOn and Log.wanted("trace")
    _G.rfsuite.logSteps = self._shmOn
  end

  self._shmPass = (self._shmPass or 0) + 1
  if self._shmPass >= SHM_PASS_WRAP then self._shmPass = 1 end
  if self._shmOn and type(setShmVar) == "function" then
    setShmVar(SHM_PASS_ID, self._shmPass * SHM_PASS_SHIFT + (percent > 255 and 255 or percent))
    -- Which dashboard drew last, for widget.background. Every dashboard on the radio runs its own
    -- copy of this file, so the mark is kept on the Lua state's shared table, as a token rather
    -- than the widget itself so that a dashboard removed from the screen is not kept alive by it.
    local shared = _G.rfsuite
    if type(shared) == "table" then
      shared.dashboardHeartbeatOwner = self._shmToken
    end
  end

  local now = nowSeconds()

  -- THE REFRESH CADENCE, which is the firmware's and not this widget's.
  --
  -- Nothing inside a pass can see the hole in front of it, and the hole is what every deadline
  -- the widget keeps is really measured against: the in-flight overlay writes a magnitude to a
  -- global variable and clears it a set number of milliseconds later, from a pass, so a pass that
  -- does not come leaves the magnitude standing and the flight controller repeats the step.
  --
  -- Two clock reads separate the two halves of such a hole. This one is the top of the pass and
  -- the end of refresh writes the other, so the line can say how much of the gap this widget
  -- spent inside its own refresh and how much of it went elsewhere in the radio -- another Lua
  -- state, a background script, the card. A pass that never reached the end of refresh leaves no
  -- second read behind and the line says -1 rather than guessing: killed by the instruction limit
  -- is exactly the case worth telling apart.
  --
  -- The cost on an ordinary pass is one field read, two field writes (three with `_passGap`'s reset at the
  -- top), a subtraction and one comparison; the formatting is inside the branch, which on a healthy radio
  -- is never taken.
  local lastPassAt = self._passAt
  self._passAt = now
  -- The hole in front of THIS pass, for work that can wait a pass (menu_roll.lua, a rest of the
  -- wheel): a pass after a long hole catches up on what the hole held back, and that is billed here.
  self._passGap = lastPassAt and (now - lastPassAt) or 0
  if lastPassAt and (now - lastPassAt) > PASS_GAP_REPORT
    and Log and type(Log.emitf) == "function" then
    local endAt = self._passEndAt
    local inside = (endAt and endAt >= lastPassAt) and (endAt - lastPassAt) or -0.001
    Log.emitf("rfsuite.widget", "debug",
      "pass gap %d ms, %d ms of it inside refresh, previous pass %s",
      math.floor((now - lastPassAt) * 1000 + 0.5), math.floor(inside * 1000 + 0.5),
      tostring(self._passWork))
  end

  if now < self._usageReportAt then return end
  self._usageReportAt = now + USAGE_REPORT_INTERVAL

  self._shmOn = Log and type(Log.wanted) == "function" and Log.wanted("debug") or false
  self._traceOn = self._shmOn and Log.wanted("trace")
  _G.rfsuite.logSteps = self._shmOn
  -- The module load lines (lib/require.lua). Not on the first report, which falls on the first
  -- pass: that pass loads modules and searches every source once, close to the instruction limit
  -- by itself, and a line per load took it over at debug.
  _G.rfsuite.logModuleLoads = self._usageReported and self._shmOn or false
  self._usageReported = true

  -- The state line: this state's budget and memory and the radio's, every interval, at INFO so a
  -- log taken for a report carries it. Built only while somebody is recording -- with the log off
  -- it would push the Session Logs list's entries out one by one for nobody.
  -- Kept for the phase and link lines, which fall on the armed pass, the closest to its limit.
  self._recordingOn = Log and type(Log.recording) == "function" and Log.recording() or false
  if self._recordingOn then
    -- What the telemetry decoder in this state did since the last line (telemetry_bg/drain.lua).
    -- Reached through the root rather than a module handle: this chunk is at Lua's limit of top-level
    -- locals.
    local decoder = _G.rfsuite.telemetryDecoder
    Log.emitf("rfsuite.widget", "info",
      "state: instruction budget %d%% now, %d%% peak/%ds, %d%% peak since load, %d objects, %s, "
        .. "peak work %s, lua peak %d kB, theme=%s, %s",
      percent, self._usageWindowPeak, USAGE_REPORT_INTERVAL, self._usagePeak,
      self._lastChildCount, Log.resources(), tostring(self._usageWindowWork),
      utils.luaKb(self) and self._luaPeak, tostring(self.themePath),
      type(decoder) == "table" and type(decoder.summary) == "function" and decoder.summary()
        or "decoder -")
  end

  self._usageWindowPeak = -1
  self._usageWindowWork = nil
end

local function readValue(name, fallback)
  if not getValue then return fallback end
  local ok, value = pcall(getValue, name)
  if not ok or value == nil then return fallback end
  return value
end

local function processAudioEvents(self)
  if DashboardAudio and type(DashboardAudio.process) == "function" then
    local modelName = nil
    if type(_G) == "table" and _G.rfsuite and _G.rfsuite.session then
      modelName = _G.rfsuite.session.modelName
    end
    self.modelName = modelName
    -- Built once per widget, not once per pass: this runs on every logic tick, and a fresh
    -- options table plus a fresh closure per tick is steady-state garbage in the Lua state
    -- every widget on the radio shares. Audio.process itself throttles to 0.25-0.6 s, so most
    -- of those allocations were for calls that returned immediately.
    local opts = self._audioOpts
    if not opts then
      opts = {
        log = function(msg, level)
          audioLog(self, msg, level)
        end
      }
      self._audioOpts = opts
    end
    DashboardAudio.process(self, opts)
    return
  end

  if self and self.audioState and not self.audioState.initialized then
    self.audioState.initialized = true
  end
end

local EventsRuntime = requireModule("tasks/events/runtime.lua")

-- The helpers of the MSP tick are local to this block. A local ends at its block's `end`, so they
-- do not count against the main chunk's limit of 200 active locals (MAXVARS in lparser.c); only the
-- names declared on the next line are visible after it. The body keeps its indentation, so the
-- block shows only at its edges.
local compileStatusLine, tickMspRuntime
do
-- A save started in the tool opened from this widget (widgets/dashboard/tool_host.lua) outlives
-- the tool. Its messages are filed under the save's own client, which the tool's close leaves on
-- the queue, so the replies keep advancing it on this widget's MSP tick: the writes, the EEPROM
-- commit, the restart. The phases that wait on time instead -- the wait for a restarted flight
-- controller to answer, the bound on the connect chain run after it, the short linger of a
-- successful outcome -- advance only in SavePipeline.wakeup(), which the tool calls while it runs
-- and which nothing called once it was closed. A restart under way when fullscreen was left then
-- stayed in its probe phase, the connect chain was never run again for the restarted board, and
-- the next open of the tool reported a board that had not come back.
--
-- The run is shared through the global table (tasks/msp/save_pipeline.lua), so the test is a read,
-- and the module is loaded only when there is something to drive. While the tool is open this
-- widget does not reach it: the tool runs in place of the widget's pass and drives the save itself.
-- A second dashboard on another screen page still does, from its background pass, and that is
-- harmless: every phase of wakeup() advances on a reply, a deadline or a one-time transition, so a
-- call from a second instance soon after the tool's own finds nothing new to do.
--
-- The module is let go when the last of it is done (SavePipeline.release), so it does not stay in memory
-- for the flight.
local SavePipeline = nil

local function driveLeftSave()
  local tasks = _G.rfsuite and _G.rfsuite.tasks
  local shared = tasks and tasks.savePipeline
  if type(shared) ~= "table" then return end
  -- A successful outcome that clears itself is driven too: left standing, it would be drawn by the
  -- tool's first build at its next open, before the tool's own wakeup could clear it.
  if shared.run == nil and shared.waiting == nil and shared.owedClear == nil and shared.owedRestart == nil
      and not (type(shared.outcome) == "table" and shared.outcome.clearAt) then
    return
  end
  if not SavePipeline then
    SavePipeline = requireModule("tasks/msp/save_pipeline.lua")
  end
  if type(SavePipeline) == "table" and type(SavePipeline.wakeup) == "function" then
    local saveOk, saveErr = pcall(SavePipeline.wakeup)
    if not saveOk and saveErr ~= utils.lastSaveError then
      utils.lastSaveError = saveErr
      widgetLog(nil, "save pipeline raised: " .. tostring(saveErr), "warn")
    end
    if saveOk and SavePipeline.release() then SavePipeline = nil end
  end
end

-- Both widgets run in one Lua state and share the one ring in it. Whichever of them drives the
-- background work writes it out: this widget on every pass it drives, and the service widget only
-- while this one does not (see tickMspRuntime and widgets/service/runtime.lua). This one's
-- background() runs while it is off screen as well, so the ring keeps reaching the card either way.
local function tickCardSink(self)
  if not LogSink or type(LogSink.tick) ~= "function" then return end

  local armed = false
  if MspRuntime and type(MspRuntime.getState) == "function" then
    local runtimeState = MspRuntime.getState()
    armed = type(runtimeState) == "table" and runtimeState.lastArmed == true
  end
  pcall(LogSink.tick, armed)
end

-- lib/precompile.lua while the compile pass after an install holds the connection back, false
-- once there is no such pass (Precompile.startIfStale). Asked on the first pass and loaded only
-- then; a tree that is already compiled costs two small file reads, and the module is let go.
local Compile = nil

-- True while the pass runs, and after it for as long as the radio has not been restarted: the
-- modules this state loaded at start are the previous build's, so the dashboard does not connect
-- on them and asks for the restart instead. It takes one unit of the pass per call, so the
-- dashboard and the service widget wait for it together and either of them alone still finishes
-- it.
local function compileHoldsConnect(self)
  if Compile == false then return false end
  if Compile == nil then
    Compile = false
    widgetLog(self, "user folder: " .. tostring(_G.rfsuite.paths.user), "info")
    local developer = self.preferences and self.preferences.developer
    if developer and developer.precompile == false then return false end
    local Precompile = requireModule("lib/precompile.lua")
    if type(Precompile) ~= "table" or type(Precompile.startIfStale) ~= "function" then return false end
    -- No version to fall back on: the widgets act only on a tree the packager stamped with its
    -- build identity, so a source tree copied by hand never holds the connection back.
    if not Precompile.startIfStale(nil) then
      if not Precompile.isRunning() and _G.rfsuite and type(_G.rfsuite.clearModule) == "function" then
        _G.rfsuite.clearModule("lib/precompile.lua")
      end
      return false
    end
    Compile = Precompile
    widgetLog(self, "compile pass after install: connection held until it finishes", "info")
  end
  Compile.stepShared()
  if Compile.isRunning() then return not Compile.runsBehindConnection() end
  if Compile.needsRestart() then
    if not self._compileRestartLogged then
      self._compileRestartLogged = true
      widgetLog(self, "compile pass finished: waiting for a restart of the radio", "info")
    end
    return true
  end
  Compile = false
  widgetLog(self, "compile pass finished", "info")
  return false
end

-- The line while the pass runs, and the request to restart once it has finished. It names the work
-- the way the tool's start screen does: a bar shows how far it is, because a count of files means
-- nothing to whoever is holding the radio. The bar reads _compileFill through its own size.
compileStatusLine = function(self, t)
  if Compile and Compile.needsRestart() then
    self._compileFill, self._compileRestart = nil, true
    if _G.rfsuite.paths.moveFailed then
      return (t and t("app.restart_radio.move_failed")) or "Settings not moved: card full? Please restart the radio."
    end
    return (t and t("app.restart_radio.splash")) or "Suite updated. Please restart the radio."
  end
  self._compileRestart = nil
  local done, total = 0, 0
  if Compile then done, total = Compile.getProgress() end
  self._compileFill = total > 0 and done / total or nil
  return (t and t("app.preparing")) or "Preparing suite"
end

tickMspRuntime = function(self, carry)
  self._disarmFlags = nil
  -- The mark the service widget stands down on while this widget drives the work below, the
  -- compile pass included: on a model that carries both, the work otherwise runs twice per tick.
  -- See Events.markDriving.
  if EventsRuntime and type(EventsRuntime.markDriving) == "function" then
    EventsRuntime.markDriving("dashboard-widget")
  end
  tickCardSink(self)

  if not MspRuntime then
    return
  end

  -- Nothing is attached, ticked or queued until the pass is through: the connect chain would
  -- load the same files the pass is compiling, and the dashboard waits on that chain anyway.
  if compileHoldsConnect(self) then
    self._compileHolding = true
    return
  end
  self._compileHolding = nil

  if not self.mspAttached and type(MspRuntime.attach) == "function" then
    MspRuntime.attach("dashboard-widget")
    self.mspAttached = true
  end

  if type(MspRuntime.tick) ~= "function" then
    return
  end

  MspRuntime.tick()

  -- A disarm that tick has just read is held here for performBackgroundWork, ahead of the event runner:
  -- that one decodes the telemetry and closes the flight in this same pass, and the link can go
  -- while it does. EdgeTX then calls every sensor old, and the disarm just read could not be proved.
  if self.state.armed == true and type(MspRuntime.getState) == "function"
      and MspRuntime.getState().lastArmed == false then
    self._disarmFlags = utils.disarmFlags()
  end

  -- Ahead of the event runner, so a connect chain it asks for again starts on this pass, and of
  -- the pump below, so a probe it queues goes out on this pass too.
  driveLeftSave()

  if EventsRuntime and type(EventsRuntime.wakeup) == "function" then
    local eventsOk, eventsErr = pcall(EventsRuntime.wakeup, carry)
    -- Once per message: this runs every pass, and a raise here would repeat at the pass rate.
    if not eventsOk and eventsErr ~= utils.lastEventsError then
      utils.lastEventsError = eventsErr
      widgetLog(nil, "events wakeup raised: " .. tostring(eventsErr), "warn")
    end
  end

  -- The wakeup above is what FILLS the queue while the connect chain runs. Without a second
  -- turn here every request it enqueues waits for the next host tick before it is even looked
  -- at, which on a chain of a dozen serial round trips is a dozen ticks of pure waiting.
  if type(MspRuntime.pump) == "function" then
    MspRuntime.pump(true)
  end
end
end -- of the block scoping the MSP tick's helpers

local function buildConnectionSplash(zone, statusLine, title, progress, scheme)
  if DashboardSplash and type(DashboardSplash.build) == "function" then
    return DashboardSplash.build(zone, statusLine, title, progress, scheme)
  end

  local w = (zone and zone.w) or LCD_W or 320
  local h = (zone and zone.h) or LCD_H or 172
  return {
    {
      type = "rectangle",
      x = 0,
      y = 0,
      w = w,
      h = h,
      color = COLOR_THEME_PRIMARY2,
      filled = true
    }
  }
end

local function loadPreferences()
  if not PreferencesModule or type(PreferencesModule.load) ~= "function" then
    return nil
  end
  local loadedOk, prefs = runWhole(PreferencesModule.load)
  -- Stopped inside the store, which answers its defaults then: read again as well.
  if loadedOk and type(prefs) == "table" and type(prefs.loadError) == "string" and string.find(prefs.loadError, "CPU limit", 1, true) then
    loadedOk, prefs = pcall(PreferencesModule.load)
  end
  if not loadedOk or type(prefs) ~= "table" then
    widgetLog(nil, "preferences did not load: " .. tostring(prefs), "warn")
    return nil
  end
  return prefs
end

--- The files the tool writes when a preference changes, and how often they are looked at.
-- One second is the rate the old signal was polled at, so nothing gets slower here.
local PREFERENCES_FILE  = _G.rfsuite.paths.user .. "/preferences.lua"
-- Rotating sequence file written by lib/preferences.lua and lib/model_preferences.lua.
-- The file contains between 1 and 32 bytes ('x'). Each save cycles the size by 1.
-- The widget inspects fstat(RELOAD_REQ_FILE).size without modifying or deleting the file.
-- This ensures multi-reader safety (all widgets see the change) and armed safety
-- (updates occurring while armed are not consumed prematurely and remain pending until disarm).
local RELOAD_REQ_FILE   = _G.rfsuite.paths.user .. "/reload.req"
local PREFS_STAT_INTERVAL = 1.0

local function preferencesFile()
  if ModelPreferences and type(ModelPreferences.preferencesPath) == "function" then
    return ModelPreferences.preferencesPath()
  end
  if PreferencesModule and type(PreferencesModule.getPath) == "function" then
    return PreferencesModule.getPath()
  end
  return PREFERENCES_FILE
end

local function reloadRequestPaths()
  if ModelPreferences and type(ModelPreferences.reloadRequestPaths) == "function" then
    return ModelPreferences.reloadRequestPaths()
  end
  return { RELOAD_REQ_FILE }
end

local function publishPreferencesToGlobal(prefs)
  if type(_G) ~= "table" then return end
  _G.rfsuite = _G.rfsuite or {}
  _G.rfsuite.preferences = prefs or {}
end

-- Shared stand-in for "no global dashboard section", so that the absence of one is a stable
-- value rather than a fresh table on every call. Without it the memo below can never hit.
local EMPTY_DASHBOARD = {}

-- The answer depends on three things that change rarely: the flight mode, the global dashboard
-- preferences and the model's own. Both preference tables are replaced wholesale when their
-- file is reloaded, so table identity is a generation marker -- the same one the background
-- pass already uses to decide whether the model preferences have changed. Without this memo the
-- resolver runs on every background pass, and so does the log line at the end of it.
-- Declared here at file level so that reloadPreferencesIfNeeded can clear it on reload.
local themePathMemo = {}


local function logGv(fmt, ...)
  -- The reload trace, through the logging core: the ring (Session Logs) takes it, and --
  -- when logging to card is on -- the sink's session file, which is bounded, rotated and
  -- loss-counted.
  --
  -- The message is assembled HERE, after the gate, rather than by the caller: with the
  -- test inside the function the callers still paid for a string that was then dropped,
  -- and one of them sits on the unconditional path of every background pass. Log.wanted
  -- asks the same question the emit path asks, so a level added to the ladder later
  -- cannot leave this gate behind.
  --
  -- Debug, not info: a build fires on every change of a displayed value, and a log read at info
  -- is the milestones (utils.milestone), which carry the memory figures as well.
  if not (Log and type(Log.wanted) == "function" and Log.wanted("debug")) then return end

  local msg = tostring(fmt)
  if select("#", ...) > 0 then msg = string.format(msg, ...) end

  Log.emit("rfsuite.reload", msg, "debug")
end

-- The in-flight tuning overlay, loaded on first use rather than at the top of this file. It is
-- off by default and the widget's cold start is the pass closest to the firmware's instruction
-- limit, so a model that does not use it never pays for the module.
--- A load that FAILED is not a load that will always fail.
--
-- These files are read the first time a pilot opens the fullscreen overlay with tuning enabled.
-- Loading at feature enablement used to put them on a pass the connect chain and the theme
-- reload were already filling, particularly on a radio that came up without a flight controller.
-- lib/require.lua runs a chunk under pcall, and a pcall catches the firmware's instruction-limit
-- error like any other. It runs a stopped chunk again, but a stop in the loader's own lines still
-- loses that pass the load through no fault of the file.
-- Latching the answer to `false` there turned one busy pass into an overlay that stayed off for
-- the rest of the session. Staged loads still keep this failure gate for missing files.
--
-- So a failure is retried, and not on every pass: RETRY_TICKS apart, which on a radio's 10 ms tick
-- is a second. A file that genuinely is not there then costs one load attempt per second and
-- nothing else, and one that lost a race gets the next quiet pass.
local INFLIGHT_RETRY_TICKS = 100

local function loadInflightModule(cache, path)
  if type(cache.module) == "table" then return cache.module end
  local now = (type(getTime) == "function") and getTime() or 0
  if cache.triedAt ~= nil and (now - cache.triedAt) < INFLIGHT_RETRY_TICKS then return nil end
  cache.triedAt = now
  local module = requireModule(path)
  if type(module) ~= "table" then return nil end
  cache.module = module
  return module
end

local InflightDriveCache = {}
local function inflightDrive()
  return InflightDriveCache.module
end

-- Preview and this radio model's setting enable tuning. Opening its fullscreen surface releases
-- output; the setup check and the completed FC slot read determine what can be tuned.
--
-- The global preferences the widget holds are re-read when the file changes, and that reload
-- is held back while the craft is armed -- so a preview or a radio switch changed in the air is
-- adopted once it has landed, not during the flight it would take the surface away in.
local function inflightEnabled(self)
  local prefs = self.preferences
  local general = prefs and prefs.general
  if not isTruthy(general and general.preview_inflight_tuning) then return false end
  local radio = (type(prefs) == "table") and prefs.inflight or nil
  if type(radio) ~= "table" or radio.enabled ~= true then return false end
  return true
end

-- Defined below the module list it releases from.
local releaseInflight

--- Everything the overlay wrote goes back to 0. Called on every way out -- the widget going to
-- background, fullscreen closing, the feature being switched off -- because which transition is
-- actually observed is not knowable in advance, and a value variable left standing keeps the
-- flight controller stepping.
local function cleanupInflight(self)
  local instance = self._inflight
  if self.inflightFullscreen == true or (instance and instance.open == true) then
    self.built, self.renderKey, self._cachedTuningKey = false, nil, nil
    -- The tuning branch of refresh() stamps the render-key throttle whenever it recomputes its own
    -- key, so whatever invalidated the dashboard's key while the surface was up has not been
    -- recomputed. Opened here, the surface the pilot returns to is keyed in the pass that builds it,
    -- rather than built under the key left behind and then again once the throttle opens.
    self._lastUIRefresh = 0
  end
  if self._job and self._job.kind == "tuning_fs" then self._job = nil end
  self.inflightFullscreen = nil
  -- The last scene's encoder window and sensor. A firmware fullscreen exit builds no other tuning
  -- scene that would replace them, so without this the closed view stays reachable from the widget.
  self._inflightReverseNode, self._inflightSensor = nil, nil
  if instance ~= nil then
    local drive = inflightDrive()
    -- releaseInflight keeps the drive loaded while any dashboard holds a session; should that ever
    -- fail, the module-free clear still takes both variables back to 0.
    if drive then drive.cleanup(self)
    elseif self._inflightPanic then self._inflightPanic() end
  end
  releaseInflight(self)
end

-- Telemetry loss revokes output but keeps the fullscreen visit available for automatic resume.
local function pauseInflight(self)
  local instance = self._inflight
  if instance == nil then return end
  if instance.linkLost ~= true then self._tuningKeyDirty = true end
  local drive = inflightDrive()
  if drive then drive.pause(self) end
end

-- Whether the overlay has a link to drive. A link that comes back in the air comes back without an
-- identified board: tasks/msp/runtime.lua clears the version and MCU id on the loss and reads them
-- again only while disarmed, so `fblConnected` stays false until landing. The live phase sends no
-- MSP, so it does not need that identity -- it needs to know the craft is still in the same flight.
-- An armed reading written since the link returned says so: a board that rebooted comes back
-- disarmed. A reading from before the loss (getValue keeps the last value) says nothing, so a paused
-- live session waits for a current one; a current disarmed reading is the landing path instead.
-- Asked again on every pass until the board is identified, so a second loss pauses again.
local function inflightLinkUp(self, instance)
  if self.state.fblConnected == true then
    if instance then instance.armedThrough = nil end
    return true
  end
  if instance == nil or instance.phase ~= "live"
      or (instance.linkLost ~= true and instance.armedThrough ~= true) then return false end
  if self.state.rfConnected ~= true then return false end
  if not (MspRuntime and type(MspRuntime.armedReading) == "function") then return false end
  local ok, armed, current = pcall(MspRuntime.armedReading)
  if not (ok and armed == true and current == true) then return false end
  instance.armedThrough = true
  return true
end

-- The overlay's ground half, loaded on the same terms and separately from the drive: it speaks
-- MSP and the drive does not, and a widget whose pilot has the feature off loads neither.
local InflightPrimeCache = {}
local function inflightPrime()
  return InflightPrimeCache.module
end

-- The screen is staged before the tuning fullscreen job, which already answers "nothing built this pass"
-- when it is not there. Its preload goes through the same retry gate so that a loading pass cannot
-- re-read a missing file on every pass either, and a build never has to compile it beside its tree.
local InflightScreenCache = {}
local function inflightScreen()
  return InflightScreenCache.module
end

local InflightInputCache = {}
local function inflightInput()
  return InflightInputCache.module
end

-- Dependencies precede their callers, including the ground modules reached lazily by prime.
-- Each refresh loads one entry and returns, even after the final successful load: source
-- compilation and the firmware's bytecode write must have the pass to themselves. Accessors
-- above only read these caches, so release, sampling, native input and jobs cannot load them.
-- The list is shared like require's module cache; no widget starts it until tuning is opened.
-- Suggested-functions modules keep their separate load/unload lifecycle inside that dialog.
local InflightLoads = {
  {name = "setup.lua"},
  {name = "functions.lua"},
  {name = "baseline.lua"},
  {name = "profiles.lua"},
  {name = "drive.lua", cache = InflightDriveCache},
  {name = "input.lua", cache = InflightInputCache},
  {name = "prime.lua", cache = InflightPrimeCache},
  {name = "screen.lua", cache = InflightScreenCache}
}
local InflightLoadIndex = 1
local function preloadInflight()
  local entry = InflightLoads[InflightLoadIndex]
  if loadInflightModule(entry.cache or entry, "widgets/dashboard/inflight/" .. entry.name) then
    InflightLoadIndex = InflightLoadIndex + 1
  end
end

-- How long the overlay keeps what it holds once it is closed. Two lifetimes:
--
-- The flight session: the drive object -- start values, profile values, the profile to return to,
-- pending saves -- and every module above. A session is one power cycle of the board: it ends after
-- INFLIGHT_SESSION_GAP_SECONDS without a link on the ground (a battery change), on another board,
-- or when no session is held any more (never read). The next opening reads the
-- board again and starts a new session. In the air a session never ends.
--
-- The view: screen.lua and input.lua. They leave when the overlay is closed on the ground. Closed in
-- the air they stay until the landing, so reopening during the flight loads nothing.
--
-- Nothing is released while the craft is armed, while output, a profile job or a save is still
-- outstanding, or while the suite's tool is open: setup.lua and functions.lua are its settings
-- page's too, and dropping them under it would leave the page and the overlay with two copies.
-- The module caches are shared by every dashboard in this Lua state, so a widget releases only
-- what no other dashboard's overlay still holds or shows.
local INFLIGHT_SESSION_GAP_SECONDS = 5
local INFLIGHT_VIEW = {["screen.lua"] = true, ["input.lua"] = true}
local InflightHolders = setmetatable({}, {__mode = "k"})

local function dropInflightModules(viewOnly)
  local clear = _G.rfsuite and _G.rfsuite.clearModule
  local first
  for index, entry in ipairs(InflightLoads) do
    if not viewOnly or INFLIGHT_VIEW[entry.name] then
      local cache = entry.cache or entry
      if cache.module ~= nil and clear then clear("widgets/dashboard/inflight/" .. entry.name) end
      cache.module, cache.triedAt = nil, nil
      first = first or index
    end
  end
  if first and first < InflightLoadIndex then InflightLoadIndex = first end
  if first and Log and type(Log.wanted) == "function" and Log.wanted("debug") then
    Log.emit("rfsuite.widget", "in-flight modules dropped (" .. (viewOnly and "view only" or "all") .. "), "
      .. Log.resources(), "debug")
  end
end

-- Output, a held step, a profile job or a save still to finish: a session is not ended under them.
local function inflightOutstanding(drive)
  return (drive.written or 0) ~= 0 or (drive.bankWritten or 0) ~= 0 or drive.holdRow ~= nil
    or drive.profileJob ~= nil or drive.pendingSave ~= nil or drive.restorePending == true
end

-- Whether another dashboard in this Lua state still needs the shared overlay code: it shows tuning;
-- its hosted tool is open (the settings page takes setup.lua from the same cache); it holds a session
-- (sessionToo); or, for the view, it would reopen in the air or is finishing work.
local function inflightHeldElsewhere(self, sessionToo)
  local registry = (_G.rfsuite and _G.rfsuite.dashboardWidgets) or InflightHolders
  for other in pairs(registry) do
    if other ~= self then
      local drive = other._inflight
      if other.inflightFullscreen == true or other._toolHost ~= nil
          or (drive ~= nil and (sessionToo or drive.phase == "live" or inflightOutstanding(drive))) then
        return true
      end
    end
  end
  return false
end

-- The link watch of a session, called on every pass that has a drive, open or closed. On the ground
-- it notes when the link went and, once it has been gone for the gap, marks the session expired; in
-- the air (the live phase, which only an observed landing leaves) there is no gap to count. The board
-- is then in a new state -- the battery was changed -- and the session ends when the link is back:
-- its values, its comparison and its parameter choice go, and the ground read starts a new one. A job,
-- a return or a save still in flight keeps the session until it is done; the expiry waits for it.
-- A shorter gap continues the session. Answers how long the link has been gone.
local function inflightLinkWatch(self, drive)
  if self.state.fblConnected ~= true then
    if drive.phase == "live" then drive.linkGoneAt = nil; return 0 end
    local now = nowSeconds()
    -- Seen here with tuning closed as well: what was read before the gap is not taken for the board
    -- that answers after it, and the ground read comes first. A profile job learns of the gap by this
    -- too: closing tuning leaves it standing, and it must not go on writing behind the gap.
    if drive.linkGoneAt == nil then drive:invalidateRead() end
    drive.linkGoneAt = drive.linkGoneAt or now
    local gone = now - drive.linkGoneAt
    if gone >= INFLIGHT_SESSION_GAP_SECONDS then drive.sessionExpired = true end
    return gone
  end
  drive.linkGoneAt = nil
  -- The expiry is taken on the ground only. Output still held when the link came back keeps it
  -- waiting, and the pilot may arm before that output is released: the expiry then waits for the
  -- landing, and arm state not yet read on this link counts as not on the ground. Drive:endSession
  -- clears the mark.
  if drive.sessionExpired and drive.phase ~= "live" and self.state.armed ~= true
      and self.state.armedSeen == true and not inflightOutstanding(drive) then
    drive:endSession()
    drive:setPhase("ground")
  end
  return 0
end

local function inflightSessionEnded(drive)
  if drive.sessionExpired or (drive.baseline == nil and drive.sessionProfiles == nil) then return true end
  local prime = inflightPrime()
  local board = drive.board and prime and prime.boardOnLink() or nil
  return board ~= nil and board ~= drive.board
end

releaseInflight = function(self)
  local drive = self._inflight
  if drive == nil and InflightLoadIndex == 1 then return end
  InflightHolders[self] = true
  if drive ~= nil then inflightLinkWatch(self, drive) end
  if self._toolHost ~= nil or self.state.armed == true then return end
  if drive == nil then
    -- A cancelled opening, or a session already released: no session to keep.
    if not inflightHeldElsewhere(self, true) then dropInflightModules(false) end
    return
  end
  if drive.phase == "live" or inflightOutstanding(drive) then return end
  -- A pending expiry releases a held session on the ground only, as inflightLinkWatch takes it: not
  -- before this link has read the arm state again. The view still leaves meanwhile.
  if inflightSessionEnded(drive) and not (drive.sessionExpired and self.state.armedSeen ~= true
      and (drive.baseline ~= nil or drive.sessionProfiles ~= nil)) then
    -- A ground read still on the wire answers into nothing from here on.
    if drive.prime then drive.prime.invalidated = true end
    self._inflight, self._primeSkips = nil, nil
    self._inflightPrefs, self._inflightStamp = nil, nil
    self._inflightStorePath, self._inflightStoreFor, self._inflightStoreAt = nil, nil, nil
    local root = _G.rfsuite
    if type(root) == "table" and type(root.session) == "table" then root.session.inflightSlots = nil end
    if not inflightHeldElsewhere(self, true) then
      if type(root) == "table" then root.inflightSession = nil end
      dropInflightModules(false)
    end
  elseif (InflightScreenCache.module ~= nil or InflightInputCache.module ~= nil)
      and not inflightHeldElsewhere(self, false) then
    dropInflightModules(true)
  end
end

--- The clear the widget's entry point can reach when the widget itself has been shut down.
--
-- src/widgets/rfsuite/main.lua holds a widget off for 1.2 s after a CPU limit and RETURNS before
-- widget.refresh for the whole of that time. Every path that takes the overlay's two variables
-- back to 0 -- tuning closing, fullscreen closing, the widget going to background, the link
-- dropping -- lives inside refresh or background, so for those 1.2 s not one of them runs. A value
-- left standing there is a flight controller stepping a parameter every 200 ms with nothing
-- driving it, which is exactly the state the whole drive is built to make impossible.
--
-- So the runtime hands the entry point something it can call instead. It is two model writes and
-- nothing else: no module is loaded, nothing is allocated, and a drive that believes both
-- variables are already at 0 does not write at all. The flight mode each write goes back to is the
-- one it was made in, because model.setGlobalVariable resolves a "same as FMx" link itself and a
-- clear sent to the wrong mode leaves the first one standing.
local function installInflightPanic(self)
  if self._inflightPanic ~= nil then return end
  self._inflightPanic = function()
    local drive = self._inflight
    if drive == nil then return end
    local settings = drive.settings
    if settings == nil then return end
    if drive.written ~= 0 and (settings.value_gvar or 0) > 0 then
      model.setGlobalVariable(settings.value_gvar - 1, drive.writtenFm or 0, 0)
      drive.written = 0
      drive.writtenFm = nil
    end
    if (drive.bankWritten or 0) ~= 0 and (settings.bank_gvar or 0) > 0 then
      local fm = drive.bankFm
      -- Through the drive's own radio table rather than the global, which is where every other
      -- reading of the flight mode in the overlay comes from.
      if fm == nil and type(drive.radio) == "table" then fm = drive.radio.flightMode() end
      model.setGlobalVariable(settings.bank_gvar - 1, fm or 0, 0)
      drive.bankWritten = 0
      drive.bankFm = nil
    end
  end
end

--- Advance ground work only while the tuning fullscreen owns the foreground surface.
local function tickInflight(self)
  local enabled = inflightEnabled(self)
  if self._inflight and self._inflight.profileJob and
    (self._foreground ~= true or not enabled) then
    self._inflight.profileJob.cancelled = true
  end
  if self._foreground ~= true or not enabled or self.inflightFullscreen ~= true then
    cleanupInflight(self)
    return
  end
  if self._inflight then inflightLinkWatch(self, self._inflight) end
  if not inflightLinkUp(self, self._inflight) or (self._inflight and self._inflight.linkLost == true
      and self.state.armedSeen ~= true) then pauseInflight(self); return end
  local drive = inflightDrive()
  if not drive then return end
  InflightHolders[self] = true
  local instance = drive.get(self)
  if instance ~= nil then
    if instance.linkLost then self._tuningKeyDirty = true; instance.linkLost = nil end
    instance.open = true
    installInflightPanic(self)
  end
  -- The ground half runs BEFORE the drive's own pass, on the same drive object: what it moves has
  -- to reach the published snapshot in the pass that moved it, and it is the drive's pass that
  -- publishes.
  local prime = inflightPrime()
  if prime and instance then prime.tick(self, instance) end
  drive.tick(self, instance)
end

--- The overlay's fast half, on EVERY foreground pass rather than on the logic tick.
--
-- performBackgroundWork below runs at 100 ms and a JOB pass skips it entirely, which is the right
-- cadence for reading telemetry into a dashboard and the wrong one for a surface that is driving
-- a flight controller. The value the pilot reads is the board's answer to the step he has just
-- asked for, and the trims are momentary contacts a slower poll can miss between two ticks.
--
-- Costs one table lookup and one boolean test while the overlay is not live, and it constructs
-- nothing: the drive is built by tickInflight and this only ever samples one that exists.
local function sampleInflight(self)
  if self._inflight == nil then return end
  local drive = inflightDrive()
  if drive and type(drive.sample) == "function" then drive.sample(self) end
end

-- Surface ownership is sampled before native input and before any job can return early.
local function updateInflightRelease(self)
  InflightHolders[self] = true
  if self.inflightFullscreen ~= true or self._foreground ~= true
      or not inflightEnabled(self) then
    cleanupInflight(self)
    return
  end
  local Drive = inflightDrive()
  local instance = Drive and (self._inflight or Drive.get(self))
  if instance then
    installInflightPanic(self)
    inflightLinkWatch(self, instance)
    -- Reconnection resets the arm latch; missing arm data must not turn a paused flight into
    -- a landing and then reset its selection when armed telemetry arrives again.
    if not inflightLinkUp(self, instance) or (instance.linkLost == true
        and self.state.armedSeen ~= true) then pauseInflight(self); return end
    if instance.linkLost then self._tuningKeyDirty = true; instance.linkLost = nil end
    instance.open = true
    -- Steady passes use the fast sampler. Opening and an arm/disarm edge must also choose
    -- the phase before native input; neither waits for the dashboard's slower logic tick.
    if not instance.live or instance.settings.active ~= true
        or (self.state.armed == true) ~= (instance.phase == "live") then
      instance:tick(self.state.armed == true)
    end
  end
end

-- Only the explicitly opened fullscreen visit can draw tuning.
local function inflightMode(self, isInteractive)
  if isInteractive and self.inflightFullscreen == true
      and type(self.state and self.state.inflight) == "table" then return "fs" end
  return nil
end

-- The job slot. At most one job is pending per widget, held in `self._job` as
-- { kind, step }: `kind` names the job for the log line, `step(self)` runs the work
-- against the CURRENT state (never a snapshot taken at enqueue time) and returns true
-- when the job is complete. The splash and view jobs complete in one step; the scene job
-- returns false to keep the slot and spread its build over several passes -- prepare,
-- a bounded chunk per pass, then the swap. The STATE pass enqueues, the JOB pass
-- executes -- see the dispatcher in widget.refresh.

-- Whether an error is the firmware's instruction limit. The entry point owns the response to it
-- (see the dispatcher in widget.refresh), so a step that catches an error of its own hands this
-- one on rather than treating it as a failure of what it was running.
local function isCpuLimitError(err)
  return (LogSink and type(LogSink.isCpuLimitError) == "function" and LogSink.isCpuLimitError(err))
    or (type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil)
end

-- How many times in a row a job of one kind may raise before it is no longer armed. The
-- dispatcher catches a raising step and clears the slot and `built`, and the next STATE pass
-- arms the same job again -- so a cause that does not go away (a theme file that throws, a nil
-- in a scene definition) would have the widget run the failing step every other pass for as
-- long as it is up, writing a fault line each time. The count is per kind and consecutive: a
-- step of that kind that draws its surface clears it, and a theme reload clears them all, since
-- that is what replaces the code that raised.
local JOB_FAULT_LIMIT = 3

-- How long a held step control may keep back a rebuild of the surface it is on (the hold gate in
-- the state pass), counted from the start of the hold. The rebuild waits because it would delete
-- the button under the finger; but a release EdgeTX never reports would then keep it waiting for
-- as long as the surface is up. Past this the rebuild runs, and lets go of the hold first, as
-- every rebuild that is not held back does. A held control steps once per pulse and the gap after
-- it (widgets/dashboard/inflight/drive.lua, fastTick), about two steps a second, so five seconds is
-- ten steps or so: at the largest step of every row but the head speed, 10, about 100 units. A hold
-- that long has moved a parameter a long way or lost its release. A hold with no rebuild waiting is
-- not ended here: the drive ends every hold itself after
-- the same five seconds (HOLD_LIMIT_SECONDS in widgets/dashboard/inflight/drive.lua). That limit
-- counts from the press, this one from the first pass that sees the hold, so the drive's fires
-- first and this cap stays as the second line; keep the two numbers equal.
local HOLD_DEFER_SECONDS = 5

local function jobCapped(self, kind)
  return (self._jobFaults[kind] or 0) >= JOB_FAULT_LIMIT
end

local function splashJobStep(self)
  -- Title, line and bar are read by their objects rather than built into them, so what they say
  -- changes without a rebuild. A rebuild is not free: lvgl.clear() leaves each object's native wrapper
  -- allocated until the state ends (EdgeTX clearRefs nulls the pointer the finalizer would delete),
  -- and no Lua call gets that back. While the compile pass holds the connection nothing is being
  -- connected, so the title says what is happening instead.
  self._splashTitle = self._splashTitle or function()
    local t = (self.i18n and type(self.i18n.t) == "function") and self.i18n.t or nil
    if self._compileRestart then return (t and t("app.restart_radio.title")) or "Restart the radio" end
    if self._compileHolding then return (t and t("app.preparing")) or "Preparing suite" end
    return (t and t("widgets.dashboard.connecting_fbl")) or "Connecting FBL..."
  end
  self._splashLine = self._splashLine or function()
    if self._compileHolding and not self._compileRestart then return "" end
    return self.statusLine or "Please wait..."
  end
  self._compileBar = self._compileBar or function()
    return self._compileHolding and self._compileFill or nil
  end
  local scheme = utils.colorScheme(self)
  local splash = buildConnectionSplash(self.zone, self._splashLine, self._splashTitle, self._compileBar, scheme)
  -- At full screen the splash carries the tool control, so the tool can be opened while the
  -- dashboard is still waiting for the link. A zone takes no press, so it is not drawn there.
  if self._job and self._job.fullscreenSplash then
    local Controls = requireModule("widgets/dashboard/fullscreen_controls.lua")
    if type(Controls) == "table" and type(Controls.appendTool) == "function" then
      local colors = requireModule("lib/color_schemes.lua").colors(scheme)
      Controls.appendTool(splash, self, colors.raised, colors.text)
    end
  end
  utils.show(self, splash, self._job and self._job.fullscreenSplash and 1 or nil)
  self.built = true
  -- What the reactive sweep walks from the next pass on. Kept up to date here as well as
  -- at the scene build below, so the usage line never reports a count belonging to a
  -- tree that has already been cleared.
  self._lastChildCount = #splash
  return true
end

local function standbyTexts(self, items, infoKind)
  if self._standbyTexts then return self._standbyTexts end
  local t = (self.i18n and self.i18n.t) or function(_, fallback) return fallback end
  local selected = {}
  for i = 1, #(items or {}) do selected[items[i].type] = true end
  local timerDetail = t("widgets.dashboard.standby.timer_detail", "EdgeTX model timer")
  self._standbyTexts = {
    screen_title = t("widgets.dashboard.standby.screen_title", "Standby"),
    layout_invalid = t("widgets.dashboard.standby.layout_invalid", "Standby layout does not fit"),
    module_clock = t("widgets.dashboard.standby.module_clock", "Clock"),
    module_date = t("widgets.dashboard.standby.module_date", "Date"),
    module_tx_battery = t("widgets.dashboard.standby.module_tx_battery", "TX battery"),
    module_model = t("widgets.dashboard.standby.module_model", "Selected model"),
    module_timer1 = t("widgets.dashboard.standby.module_timer1", "Timer 1"),
    module_timer2 = t("widgets.dashboard.standby.module_timer2", "Timer 2"),
    module_timer3 = t("widgets.dashboard.standby.module_timer3", "Timer 3"),
    module_elrs = t("widgets.dashboard.standby.module_elrs", "ELRS TX configuration"),
    elrs_reading = t("widgets.dashboard.standby.elrs_reading", "Reading"),
    elrs_unavailable = t("widgets.dashboard.standby.elrs_unavailable", "Unavailable"),
    elrs_no_module = t("widgets.dashboard.standby.elrs_no_module", "No ELRS module"),
    elrs_packet_rate = t("widgets.dashboard.standby.elrs_packet_rate", "Packet Rate"),
    elrs_telemetry_ratio = t("widgets.dashboard.standby.elrs_telemetry_ratio", "Telemetry Ratio"),
    elrs_max_power = t("widgets.dashboard.standby.elrs_max_power", "Max Power"),
    elrs_dynamic = t("widgets.dashboard.standby.elrs_dynamic", "Dynamic"),
    elrs_power = t("widgets.dashboard.standby.elrs_power", "Power"),
    elrs_power_fixed = t("widgets.dashboard.standby.elrs_power_fixed", "fixed"),
    elrs_power_dynamic = t("widgets.dashboard.standby.elrs_power_dynamic", "dynamic"),
    model_detail = t("widgets.dashboard.standby.model_detail", "EdgeTX model"),
    timer1_detail = timerDetail,
    timer2_detail = timerDetail,
    timer3_detail = timerDetail,
    date_detail = t("widgets.dashboard.standby.date_detail", "Radio date"),
  }
  if selected.tx_gps then
    self._standbyTexts.module_tx_gps = t("widgets.dashboard.standby.module_tx_gps", "TX GPS")
    self._standbyTexts.gps_fix = t("widgets.dashboard.standby.gps_fix", "Fix")
    self._standbyTexts.gps_no_fix = t("widgets.dashboard.standby.gps_no_fix", "No fix")
    self._standbyTexts.gps_satellites = t("widgets.dashboard.standby.gps_satellites", "Sat")
    self._standbyTexts.gps_latitude = t("widgets.dashboard.standby.gps_latitude", "Latitude")
    self._standbyTexts.gps_longitude = t("widgets.dashboard.standby.gps_longitude", "Longitude")
    self._standbyTexts.gps_course = t("widgets.dashboard.standby.gps_course", "Course")
    self._standbyTexts.gps_hdop = t("widgets.dashboard.standby.gps_hdop", "HDOP")
    self._standbyTexts.tx_gps_detail = t("widgets.dashboard.standby.tx_gps_detail", "Internal transmitter GPS")
  end
  if selected.uptime then
    self._standbyTexts.module_uptime = t("widgets.dashboard.standby.module_uptime", "Radio uptime")
    self._standbyTexts.uptime_detail = t("widgets.dashboard.standby.uptime_detail", "Since radio power-on")
  end
  if selected.firmware then
    self._standbyTexts.module_firmware = t("widgets.dashboard.standby.module_firmware", "Firmware")
    self._standbyTexts.firmware_detail = t("widgets.dashboard.standby.firmware_detail", "Radio firmware")
  end
  if infoKind == "controller_missing" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_controller_missing", "Flight controller not detected")
  elseif infoKind == "competing_decoder" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_competing_decoder", "Remove rf2bg from Special Functions")
  elseif infoKind == "api_unsupported" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_api_unsupported", "Compatibility check failed")
  elseif infoKind == "suite_loading" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_suite_loading", "Suite is preparing this model")
  elseif infoKind == "receiver_telemetry_missing" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_receiver_telemetry_missing", "Receiver telemetry is missing")
  elseif infoKind == "battery_telemetry_missing" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_battery_telemetry_missing", "Battery telemetry is missing")
  elseif infoKind == "starting" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_starting", "Dashboard startup is pending")
  elseif infoKind == "partial_telemetry" then
    self._standbyTexts.info_text = t("widgets.dashboard.standby.info_partial_telemetry", "Some telemetry is unavailable")
  elseif string.sub(infoKind or "", 1, 14) == "theme_missing:" then
    self._standbyTexts.info_text = string.format(t("widgets.dashboard.standby.info_theme_missing",
      "Theme %s is missing: Default until it is back"), string.sub(infoKind, 15))
  end
  return self._standbyTexts
end

local function invalidateStandbyTextState(self)
  self._standbyTexts, self._standbySnapshotTexts, self._standbyTextI18n = nil, nil, nil
  local cache = self._standbyCache
  if cache then
    cache.text, cache.gpsDetailItems = nil, nil
    cache.snapshotValues, cache.snapshotAt, cache.snapshotGpsDetails = nil, nil, nil
    cache.elrsCompact = nil
  end
end

local function prepareStandbyTextCache(self, items)
  self._standbyCache = self._standbyCache or {}
  if self._standbyTextI18n ~= self.i18n then
    invalidateStandbyTextState(self)
    self._standbyTextI18n = self.i18n
  end
  if self._standbySnapshotTexts == nil then
    local t = (self.i18n and self.i18n.t) or function(_, fallback) return fallback end
    local selected, texts = {}, {}
    for i = 1, #(items or {}) do
      local item = items[i]
      selected[item.type] = true
    end
    if selected.tx_gps then
      texts.gps_fix = t("widgets.dashboard.standby.gps_fix", "Fix")
      texts.gps_no_fix = t("widgets.dashboard.standby.gps_no_fix", "No fix")
      texts.gps_satellites = t("widgets.dashboard.standby.gps_satellites", "Sat")
      texts.gps_latitude = t("widgets.dashboard.standby.gps_latitude", "Latitude")
      texts.gps_longitude = t("widgets.dashboard.standby.gps_longitude", "Longitude")
      texts.gps_course = t("widgets.dashboard.standby.gps_course", "Course")
      texts.gps_hdop = t("widgets.dashboard.standby.gps_hdop", "HDOP")
    end
    if selected.elrs then
      texts.elrs_reading = t("widgets.dashboard.standby.elrs_reading", "Reading")
      texts.elrs_unavailable = t("widgets.dashboard.standby.elrs_unavailable", "Unavailable")
      texts.elrs_no_module = t("widgets.dashboard.standby.elrs_no_module", "No ELRS module")
      texts.elrs_packet_rate = t("widgets.dashboard.standby.elrs_packet_rate", "Packet Rate")
      texts.elrs_telemetry_ratio = t("widgets.dashboard.standby.elrs_telemetry_ratio", "Telemetry Ratio")
      texts.elrs_max_power = t("widgets.dashboard.standby.elrs_max_power", "Max Power")
      texts.elrs_dynamic = t("widgets.dashboard.standby.elrs_dynamic", "Dynamic")
      texts.elrs_power = t("widgets.dashboard.standby.elrs_power", "Power")
      texts.elrs_power_fixed = t("widgets.dashboard.standby.elrs_power_fixed", "fixed")
      texts.elrs_power_dynamic = t("widgets.dashboard.standby.elrs_power_dynamic", "dynamic")
    end
    self._standbySnapshotTexts = texts
  end
  local texts = self._standbySnapshotTexts
  if self._standbyCache.text == nil then
    self._standbyCache.text = function(key, fallback) return texts[key] or fallback end
  end
  return self._standbyCache
end

local function standbyJobStep(self)
  local job = self._job
  local dashboard = (self.preferences and self.preferences.dashboard) or EMPTY_DASHBOARD
  if self._toolHost ~= nil or self.connectionReady == true
      or self.flightMode == "postflight" or self.flightMode == "offline"
      or (self.state and (self.state.armed == true or self.state.hadInflightFlight == true)) then
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.standby", "debug", "build given up: no longer the surface to show")
    end
    if self._standbyCache and job.previousElrsWidths then
      self._standbyCache.elrsWidths = job.previousElrsWidths
    end
    self.built, self.renderKey = false, nil
    return true
  end
  local moduleWasLoaded = self._standbyModule ~= nil
  local DashboardStandby = standbyModule(self)
  self._standbyCache = self._standbyCache or {}
  if job.children then
    if job.zoneW ~= self.zone.w or job.zoneH ~= self.zone.h
        or job.layout ~= dashboard.standby_layout or job.i18n ~= self.i18n
        or job.infoKind ~= (self.state and self.state.standbyInfoKind or nil)
        or self._toolHost ~= nil
        or job.flightMode ~= self.flightMode or job.connectionReady ~= self.connectionReady
        or job.armed ~= (self.state and self.state.armed == true)
        or job.hadInflight ~= (self.state and self.state.hadInflightFlight == true)
        or job.fblConnected ~= (self.state and self.state.fblConnected == true) then
      if Log and type(Log.emitf) == "function" then
        Log.emitf("rfsuite.widget.standby", "debug",
          "build dropped, an input moved: zone %sx%s to %sx%s, layout %s to %s, info %s to %s, flight mode %s to %s",
          tostring(job.zoneW), tostring(job.zoneH), tostring(self.zone.w), tostring(self.zone.h),
          tostring(job.layout), tostring(dashboard.standby_layout),
          tostring(job.infoKind), tostring(self.state and self.state.standbyInfoKind),
          tostring(job.flightMode), tostring(self.flightMode))
      end
      self._standbyCache.elrsWidths = job.previousElrsWidths or {}
      self.built, self.renderKey = false, nil
      return true
    end
    local children = job.children
    if self._standbyFullscreen == true then
      local Controls = requireModule("widgets/dashboard/fullscreen_controls.lua")
      if type(Controls) == "table" and type(Controls.appendTool) == "function" then
        local colors = requireModule("lib/color_schemes.lua").colors(utils.colorScheme(self))
        Controls.appendTool(children, self, colors.raised, colors.text)
      end
    end
    self._treeKind, self._treeKey = nil, nil
    utils.show(self, children, self._standbyFullscreen == true and 1 or nil)
    self._standbyCache.elrsWidths = job.elrsWidths
    self._standbyCache.elrsActiveWidths = job.elrsWidths
    if job.intro and not self._standbyIntroShown then
      self._standbyIntroShown = true
      if Log and type(Log.emitf) == "function" then
        Log.emitf("rfsuite.widget.standby", "info", "first-start tile shown")
      end
    end
    self.built = true
    self._lastChildCount = #children
    if Log and type(Log.emitf) == "function" then
      local shown, saved = self._standbyCache.rowsShown or 0, self._standbyCache.rowsSaved or 0
      -- Debug: every pilot now passes through here, several times on a connect, and info would reach
      -- the Session Logs ring at the shipped level. The ring keeps 100 characters of a line, so the
      -- layout, the longest part, is last.
      Log.emitf("rfsuite.widget.standby", "debug", "built: %d/%d rows, %d nodes, %s %sx%s, %s, layout %s",
        shown, saved, #children, self._standbyFullscreen == true and "full screen" or "zone",
        tostring(self.zone.w), tostring(self.zone.h), tostring(job.infoKind), tostring(self._standbyLayout))
      if shown < saved then
        Log.emitf("rfsuite.widget.standby", "warn", "%d saved row(s) do not fit this zone and are left out", saved - shown)
      end
    end
    return true
  end
  -- With nothing saved, the default is the one for this zone's width: a widget zone on a wide
  -- radio keeps the two-field first row it can show.
  local encodedLayout = dashboard[DashboardStandby.KEY_LAYOUT] or DashboardStandby.defaultLayout(self.zone.w)
  local items, itemsChanged = self._standbyItems, false
  if items == nil or self._standbyLayout ~= encodedLayout then
    items = DashboardStandby.decode(encodedLayout)
    self._standbyItems, self._standbyLayout = items, encodedLayout
    invalidateStandbyTextState(self)
    self._standbyCache.elrsWidths = self._standbyCache.elrsActiveWidths
    -- The visible tree's battery getter still reads its fill until the new tree swaps in.
    self._standbyCache.batteryWidths = nil
    -- Its fill is no longer kept up to date, so that tree is not one a cleared key may keep: a
    -- build dropped before the swap, the layout back where it was, builds it again. Only the key
    -- goes; the kind stays, so a release still clears the tree (releaseStandby).
    if self._treeKind == "standby" then self._treeKey = nil end
    itemsChanged = true
  end
  prepareStandbyTextCache(self, items)
  local snapshotInputsChanged = job.snapshotZoneW ~= nil
    and (job.snapshotZoneW ~= self.zone.w or job.snapshotZoneH ~= self.zone.h
      or job.snapshotLayout ~= encodedLayout or job.snapshotI18n ~= self.i18n)
  if itemsChanged or not moduleWasLoaded or snapshotInputsChanged
      or self._standbyCache.snapshotValues == nil then
    DashboardStandby.snapshot(items, self._standbyCache, self.zone)
    job.snapshotZoneW, job.snapshotZoneH = self.zone.w, self.zone.h
    job.snapshotLayout, job.snapshotI18n = encodedLayout, self.i18n
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.standby", "trace", "build: first read of the values done")
    end
    return false
  end
  -- The first-start tile takes the place of the rows, in a pass of its own: fitting its text is the
  -- most of its cost, and the files are loaded for this one build.
  if job.introNodes and (job.introW ~= self.zone.w or job.introH ~= self.zone.h) then job.introNodes = nil end
  if job.intro and job.introNodes == nil then
    local core = _G.rfsuite.paths.core .. "/widgets/dashboard/"
    local Notice = assert(loadScript(core .. "notice.lua", _G.rfsuite.loadMode or "t"))()
    local firstStart = assert(loadScript(core .. "first_start.lua", _G.rfsuite.loadMode or "t"))()
    local t = (self.i18n and self.i18n.t) or function(_, fallback) return fallback end
    local title, lines = firstStart(t)
    local x, y, w, h = DashboardStandby.noticeArea(self.zone.w, self.zone.h)
    local nodes = {}
    local rows = Notice.append(nodes, x, y, w, h, title, lines,
      requireModule("lib/color_schemes.lua").colors(utils.colorScheme(self)))
    if rows then
      job.introNodes, job.introW, job.introH = nodes, self.zone.w, self.zone.h
      if Log and type(Log.emitf) == "function" then
        Log.emitf("rfsuite.widget.standby", "trace", "first-start tile fitted: %d rows", rows)
      end
    else
      -- It stays unread, and a zone it fits in shows it; here the rows stand.
      job.intro = false
      self._standbyIntroNoFitW, self._standbyIntroNoFitH = self.zone.w, self.zone.h
      if Log and type(Log.emitf) == "function" then
        Log.emitf("rfsuite.widget.standby", "warn", "first-start text does not fit %sx%s",
          tostring(self.zone.w), tostring(self.zone.h))
      end
    end
    return false
  end
  local values = self._standbyCache.snapshotValues or {}
  local infoKind = self.state and self.state.standbyInfoKind or nil
  local texts = standbyTexts(self, items, infoKind)
  local function text(key, fallback)
    return texts[key] or fallback
  end
  self._compileBar = self._compileBar or function()
    return self._compileHolding and self._compileFill or nil
  end
  local info = { text = texts.info_text or "", level = (infoKind == "api_unsupported" or infoKind == "competing_decoder"
    or string.sub(infoKind or "", 1, 14) == "theme_missing:") and "warning" or "info",
    progress = self._compileBar }
  job.previousElrsWidths = self._standbyCache.elrsActiveWidths or self._standbyCache.elrsWidths
  local preparingWidths = {}
  for width in pairs(job.previousElrsWidths or {}) do preparingWidths[width] = true end
  self._standbyCache.elrsWidths = preparingWidths
  job.elrsWidths = {}
  self._standbyCache.elrsBuildWidths = job.elrsWidths
  -- A label reading the line, as on the splash: see splashJobStep.
  self._statusLineText = self._statusLineText or function() return self.statusLine or "Please wait..." end
  job.children = DashboardStandby.build(self.zone, self._statusLineText, text, job.intro and {} or items, values,
    self._standbyCache, info, utils.colorScheme(self))
  if job.introNodes then
    for i = 1, #job.introNodes do job.children[#job.children + 1] = job.introNodes[i] end
    job.introNodes = false
  end
  self._standbyCache.elrsBuildWidths = nil
  job.zoneW, job.zoneH, job.layout = self.zone.w, self.zone.h, dashboard.standby_layout
  job.i18n, job.infoKind = self.i18n, infoKind
  job.flightMode, job.connectionReady = self.flightMode, self.connectionReady
  job.armed = self.state and self.state.armed == true
  job.hadInflight = self.state and self.state.hadInflightFlight == true
  job.fblConnected = self.state and self.state.fblConnected == true
  if Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.widget.standby", "trace", "build: %d nodes prepared, swapped in on the next pass", #job.children)
  end
  return false
end

-- The zone view a free-form theme's scene build draws instead of the theme, or nil; defined with
-- the theme views further down.
local zoneViewFor

-- A free-form theme's `build` must return a node list. One that returns anything else has drawn
-- nothing and leaves `built` false, so the state pass would arm the same build again every other
-- pass, with nothing logged. It raises instead, and is counted and given up like any other build
-- that raises (see JOB_FAULT_LIMIT); the message names the theme.
local function checkNodeList(self, children)
  if type(children) ~= "table" then
    error("theme build returned " .. type(children) .. ", not a node list: " .. tostring(self.themePath), 0)
  end
end

-- The log lines of a job step that raised: the error itself, and on the raise that reaches
-- JOB_FAULT_LIMIT the reason the screen now shows what it shows.
local function logJobFault(self, jobKind, err, faults)
  widgetLog(self, "job step error (" .. tostring(jobKind) .. "): " .. tostring(err), "error")
  if faults == JOB_FAULT_LIMIT then
    widgetLog(self, "job " .. tostring(jobKind) .. " raised " .. faults
      .. " times in a row; not retried until the theme is reloaded", "error")
  end
end

-- How often in a row a view's build may end for a page of the suite's (`ctx.page`): each of the four once, and a few stops at
-- the instruction limit that the theme's build has caught.
utils.PAGE_TRIES = 8

--- Builds `entry`, a view of the theme's, into `nodes`: answers what a pcall does, or nil where the next pass has to begin it
--- again, because a page's code was read just now or a stop met the page while it was made (detailPage). A stop that comes out
--- of the build is raised on. The pages it draws from are named anew by each build, and by a build alone.
function utils.buildThemeView(self, view, entry, nodes, ctx)
  entry.pages, entry.again, self._viewBuilding = nil, nil, entry
  local ok, err
  if ctx ~= nil then
    ok, err = pcall(view.build, nodes, self.zone, self.state, ctx)
  else
    ok, err = pcall(view.build, nodes, self.zone, self.state)
  end
  self._viewBuilding = nil
  if not ok and isCpuLimitError(err) then error(err, 0) end
  if entry.again then
    -- Counted on the job, so a view that is opened another time has all its tries.
    local job = self._job
    job.pageTries = (job.pageTries or 0) + 1
    if job.pageTries < utils.PAGE_TRIES then return nil end
  end
  return ok, err
end

--- Lets go of what the view in the widget has of the suite's pages: their code, and the readings that are taken for them.
--- Called where the view is over, where another surface stands in its place, and with every load of a theme, on whatever pass
--- that comes: the pages are the theme module's, whose look they were made with. A build of the view reads them again.
function utils.dropZonePages(self)
  if self._zoneView ~= nil then self._zoneView.pages = nil end
  if self._zoneViews ~= nil then self._zoneViews.details = nil end
  local memo = self._viewSourcesMemo
  if memo ~= nil and memo.inWidget then self._viewSourcesMemo, self._snapshotSources = nil, nil end
end

function utils.closeZoneView(self)
  utils.dropZonePages(self)
  self._zoneView = nil
end

-- The scene job in three phases, carried as fields on the job table. The old LVGL tree
-- stands until the swap, so a stepped rebuild shows the previous frame, never a blank one.
local function sceneJobStep(self)
  local job = self._job

  -- Swap: hand the finished node table over in a pass of its own. Two C calls, so the
  -- pass carries almost nothing beyond the reactive sweep of the new tree.
  --
  -- No forced full collection here. This job runs whenever the render key changes, i.e.
  -- whenever a displayed telemetry value moves, and every widget on the radio shares one
  -- Lua state -- so a full collect walks every other widget's live set as well. The
  -- firmware already runs an incremental collection on that state on every GUI pass.
  -- GEMINI.md asks for an explicit collect after large I/O or JSON work; a repaint is
  -- neither.
  if job.swap then
    utils.show(self, job.build.nodes, job.controlsFrom)
    self.built = true
    self._lastChildCount = #job.build.nodes
    logGv("LVGL BUILD SUCCESS: themePath=%s, #children=%d", tostring(self.themePath), #job.build.nodes)
    return true
  end

  -- Chunk: render a bounded slice of boxes into plain Lua tables. No theme revalidation
  -- here or at the swap: every path that tears the theme down clears the job slot, so a
  -- job cannot outlive its theme, and rects and nodes are self-contained.
  if job.build then
    if self.dashboardEngine.stepBuild(job.build, self.state, BUILD_BOXES_PER_PASS) then
      job.swap = true
    end
    return false
  end

  -- Prepare: bind structure once. The theme can be gone by the time the job runs: while
  -- the widget is off screen, widget.background keeps mutating state, and a reconnect
  -- edge clears the theme. Drop the job; the next STATE pass re-detects and re-enqueues
  -- against the new state.
  if not self.theme then return true end

  if type(self.theme.build) == "function" then
    -- A zone view the theme registered takes the zone's place while its condition holds. It is
    -- looked for here, in the branch only a free-form theme reaches, so a declarative theme's
    -- build carries no test for it.
    local zoneView = zoneViewFor(self)
    if zoneView ~= nil then
      -- A zone view whose build raises is given up on, with one log line, and the theme's own
      -- zone picture is built instead, in this same step -- rather than the dispatcher clearing
      -- the job and the next pass queuing the same failing build again.
      local nodes, entry = {}, self._zoneView
      -- With `ctx.page` alone, for a theme of version 2 on (zoneViewFor).
      local ok, err = utils.buildThemeView(self, zoneView, entry, nodes, self._zoneViews.ctx)
      if ok == nil then return false end
      if ok then
        utils.show(self, nodes)
        self.built = true
        self._lastChildCount = #nodes
        -- A page it asked for in an earlier build and in this one no more goes.
        local details = self._zoneViews.details
        if details ~= nil then
          for name in pairs(details.pages) do
            if entry.pages == nil or entry.pages[name] == nil then details.pages[name] = nil end
          end
        end
        -- The key it was built for, with that of its pages, else the next tick builds it once more.
        if entry.pages ~= nil then self._zoneViewKey = self._zoneViews.key(self, entry) end
        return true
      end
      _G.rfsuite.notePartFailed()
      -- Given up first: what a theme raises need not be a text, and may raise again when it is made one.
      entry.failed = true
      utils.closeZoneView(self)
      widgetLog(self, "zone view '" .. tostring(entry.id) .. "' of the theme did not build: "
        .. (type(err) == "string" and err or "it raises a " .. type(err)), "warn")
    end
    -- A free-form theme builds in one step, exactly as before -- the engine cannot chunk
    -- what it does not render.
    local children = self.theme.build(self.zone, self.state)
    checkNodeList(self, children)
    utils.show(self, children)
    self.built = true
    self._lastChildCount = #children
    logGv("LVGL BUILD SUCCESS: themePath=%s, #children=%d", tostring(self.themePath), #children)
    return true
  end

  if self.dashboardEngine and (type(self.theme.layout) == "table" or type(self.theme.boxes) == "table" or type(self.theme.boxes) == "function") then
    job.build = self.dashboardEngine.beginBuild(self.zone, self.state, self.theme)
    return false
  end

  -- Neither free-form nor declarative: hand LVGL an empty scene, exactly as the
  -- single-step build did.
  utils.show(self, {})
  self.built = true
  self._lastChildCount = 0
  logGv("LVGL BUILD SUCCESS: themePath=%s, #children=%d", tostring(self.themePath), 0)
  return true
end

-- The fullscreen views (widgets/dashboard/views.lua): which surface fullscreen shows, and what
-- follows a press on it. Loaded on the first fullscreen pass rather than at the top of this
-- file, through the same retrying loader as the overlay, so a dashboard that is never put full
-- screen never pays for it and a load lost to a busy pass is tried again.
local ViewsCache = {}
local function viewsModule()
  return loadInflightModule(ViewsCache, "widgets/dashboard/views.lua")
end

-- The `ctx` a theme's fullscreen builds receive: one per widget, made on the first build that
-- needs it and dropped when the theme on screen changes (takeFullscreenMode).
local function viewCtx(self)
  local ctx = self._viewCtx
  if ctx == nil then
    local Views = viewsModule()
    ctx = Views and Views.bind(self) or nil
    self._viewCtx = ctx
  end
  return ctx
end

-- The suite's tool, run inside this widget (widgets/dashboard/tool_host.lua). The press that
-- opens it has already loaded the module through the module cache, so `self._toolHost` is never
-- set without it; this is a cache read.
local function toolHostModule()
  return requireModule("widgets/dashboard/tool_host.lua")
end

--- Draw the fullscreen view the job is named after: the quick menu, the battery picker, or a
--- view the theme registered.
---
--- The view's module is loaded here, on a job pass of its own, and kept on this widget's registry entry,
--- which is where the state pass reads a view's own render key from. A theme's module -- a view
--- of its own, or the look of the menu or the picker -- is built like the rest of the theme,
--- `build(children, zone, state, ctx)`. What the picker offers and what its presses do stay the
--- widget's either way: the theme draws the `battery_pick` record through `ctx`, and RTN is the
--- core picker's `back`. The widget's own picker, drawn where a theme does not replace it, keeps
--- its close box.
local function viewJobStep(self)
  local Views = viewsModule()
  local entry = Views and Views.find(self, self._job.kind) or nil
  if entry == nil then return true end
  -- A theme's view is read in one pass and built in a later one. Together they came close to the instruction limit, and past it
  -- where the board was heard in the same pass: after a link lost in flight a whole connect runs through the landing, which
  -- builds an open view again. A stop in a function of the new tree is no stop of this pass: EdgeTX switches the widget off.
  if entry.load ~= nil and entry.loaded == nil then return Views.load(self, entry) == nil end
  local view = Views.load(self, entry)
  if view == nil then return true end
  local children = {}
  local timed = Log and type(Log.wanted) == "function" and Log.wanted("trace") and type(getTime) == "function"
  local startedAt = timed and getTime() or nil
  if entry.load ~= nil then
    -- A theme's build that raises is given up on as a module that does not load is, rather than
    -- raising out of the step: the dispatcher would clear the job and the next pass queue the
    -- same failing build again. A replaced look is built from the core module at once; a view of
    -- the theme's own has been closed, and the next pass builds what lies under it.
    local ok, err = utils.buildThemeView(self, view, entry, children, viewCtx(self))
    if ok == nil then return false end
    if not ok then
      Views.fail(self, entry, "did not build: " .. tostring(err))
      if entry.theme then return true end
      view = Views.load(self, entry)
      if view == nil then return true end
      children = {}
      view.build(children, self)
    end
  else
    view.build(children, self)
  end
  local madeAt = timed and getTime() or nil
  local clearedAt = utils.show(self, children, 1)
  if timed then
    Log.emit("rfsuite.widget", string.format("view %s built: %d ms in Lua, %d ms clearing, %d ms building",
      tostring(entry.id), (madeAt - startedAt) * 10, (clearedAt - madeAt) * 10, (getTime() - clearedAt) * 10), "trace")
  end
  self.built = true
  self._lastChildCount = #children
  -- The state pass keyed this build before the module was loaded, so without the module's own
  -- key; the next one will include it. Record that key now, or the view is built twice on its
  -- first opening.
  self.renderKey = Views.viewKey(self, entry, entry.id)
  return true
end

-- What the derived snapshot resolves while a fullscreen view stands whose module names readings of
-- its own, or a view in the widget that draws from a page: the theme's sources (`self.boxSources`,
-- collected at the theme load) followed by the
-- view's `sources(zone, state)` and those of the pages it draws from (`ctx.page`), without duplicates; a view in the widget
-- is not asked for its own. Nil where no such view is on top, and the
-- snapshot then resolves the theme's sources alone -- so a reading only a view shows is read only
-- while that view is open.
--
-- The module is the one the job pass loaded for the view, never loaded here; a view that has not
-- been built yet names nothing until it has. The list is made once per view module and per
-- source list of the theme -- a theme reload replaces the latter -- so a standing view costs two
-- comparisons a pass. A pair the host completes for the theme (PAIRED_SOURCES) is not completed
-- for a view: it names both halves itself.
local function viewSnapshotSources(self, entry, inWidget)
  local view = entry and entry.loaded or nil
  local pages = entry and entry.pages or nil
  if view == nil or (pages == nil and type(view.sources) ~= "function") then return nil end
  local base, count = self.boxSources or {}, pages and #pages or 0
  local memo = self._viewSourcesMemo
  if memo ~= nil and memo.view == view and memo.base == base and memo.pages == pages then return memo.list end
  local list, seen, txBattery = {}, {}, false
  for i = 1, #base do
    list[i] = base[i]
    seen[base[i]] = true
  end
  local function add(module)
    if type(module.sources) ~= "function" then return end
    local ok, declared = pcall(module.sources, self.zone, self.state)
    if not ok then _G.rfsuite.notePartFailed() end
    -- Stopped in one of the suite's pages, which ends by itself: asked again in the next pass, else the list would stand
    -- without its readings for as long as the view does. A theme's own may have no end, so it is not.
    if not ok and module ~= view and isCpuLimitError(declared) then error(declared, 0) end
    if not ok or type(declared) ~= "table" then return end
    for i = 1, #declared do
      local src = declared[i]
      if src == "tx_battery" then
        txBattery = true
      elseif type(src) == "string" and src ~= "" and not seen[src] then
        seen[src] = true
        list[#list + 1] = src
      end
    end
  end
  if not inWidget then add(view) end
  for i = 1, count do add(pages[i]) end
  self._viewSourcesMemo = { view = view, base = base, pages = pages, list = list, txBattery = txBattery, inWidget = inWidget }
  return list
end

-- Whether a node list binds a press anywhere, nested children included.
local function bindsPress(nodes)
  for i = 1, #nodes do
    local node = nodes[i]
    if type(node) == "table" then
      if node.press ~= nil then return true end
      if type(node.children) == "table" and bindsPress(node.children) then return true end
    end
  end
  return false
end

-- The widget's own menu control and way out, for a fullscreen theme that binds none of its own.
local function appendFullscreenControls(self, nodes)
  local Controls = requireModule("widgets/dashboard/fullscreen_controls.lua")
  if type(Controls) == "table" and type(Controls.append) == "function" then
    Controls.append(nodes, self)
  end
end

--- Build the theme that has taken fullscreen, at the fullscreen zone: the base layer under the
--- fullscreen views (widgets/dashboard/views.lua).
---
--- The chunking and the swap are sceneJobStep's, reached through it unchanged; this step adds what
--- only the fullscreen build has, so the dashboard's own scene build carries no test for it. A
--- free-form theme gets the views' `ctx` as the third argument of `build(zone, state, ctx)`,
--- through which it binds its own controls. A free-form tree that binds no press anywhere gets
--- the widget's controls appended after the theme's nodes, so no fullscreen is without the menu
--- and a way out. A declarative theme, whose boxes cannot take a tap, is laid out below an info
--- bar that carries those controls (fullscreen_controls.lua `appendBar`).
local function fsThemeJobStep(self)
  local job = self._job
  if job.swap then
    -- The info bar with the controls in it, for a declarative theme; the controls alone where the
    -- bar cannot be drawn. Kept inside this step: the chunk is at its limit of top-level locals.
    local Controls = requireModule("widgets/dashboard/fullscreen_controls.lua")
    local tiles = #job.build.nodes
    if type(Controls) == "table" and type(Controls.appendThemeBar) == "function" then
      Controls.appendThemeBar(job.build.nodes, self, job.build, self.dashboardEngine)
      -- What the widget's refresh takes the bar's readings with while the bar is up.
      self._fullscreenBarControls = Controls
    else
      appendFullscreenControls(self, job.build.nodes)
    end
    -- The tiles take no press; the controls stand behind them.
    job.controlsFrom = tiles + 1
    return sceneJobStep(self)
  end
  if job.build then return sceneJobStep(self) end

  if not self.theme then return true end

  if type(self.theme.build) == "function" then
    self._fullscreenBarControls = nil
    local children = self.theme.build(self.zone, self.state, viewCtx(self))
    checkNodeList(self, children)
    if not bindsPress(children) then
      -- Onto a copy: the table is the theme's, and a theme that hands back one it keeps would
      -- otherwise carry the controls from then on -- into its zone tree as well.
      local nodes = {}
      for i = 1, #children do nodes[i] = children[i] end
      children = nodes
      appendFullscreenControls(self, children)
    end
    utils.show(self, children, 1)
    self.built = true
    self._lastChildCount = #children
    logGv("LVGL BUILD SUCCESS: themePath=%s, #children=%d", tostring(self.themePath), #children)
    return true
  end

  local theme = self.theme
  if self.dashboardEngine
    and (type(theme.layout) == "table" or type(theme.boxes) == "table" or type(theme.boxes) == "function") then
    -- Laid out below the info bar, in the place the radio's top bar leaves on a normal screen.
    local Controls = requireModule("widgets/dashboard/fullscreen_controls.lua")
    local zone = (type(Controls) == "table" and type(Controls.bodyZone) == "function")
      and Controls.bodyZone(self) or self.zone
    job.build = self.dashboardEngine.beginBuild(zone, self.state, theme)
    return false
  end

  local empty = {}
  appendFullscreenControls(self, empty)
  utils.show(self, empty, 1)
  self.built = true
  self._lastChildCount = #empty
  logGv("LVGL BUILD SUCCESS: themePath=%s, #children=%d", tostring(self.themePath), #empty)
  return true
end

-- Whether this job pass builds a theme's view whose file is in memory, or the whole scene of a theme that draws itself, in the
-- zone or in full screen. Such a build has the pass to itself: the queue's turn waits for the next logic tick, since an answer of
-- the board can cost thousands of instructions to take in. A theme made of boxes is built over several passes and keeps its turns.
-- Asked by the step and not by the job's name: a theme may call a view of its own `scene`.
local function buildsThemeView(self)
  local step = self._job.step
  if step == sceneJobStep or step == fsThemeJobStep then
    return self.theme ~= nil and type(self.theme.build) == "function"
  end
  if step ~= viewJobStep then return false end
  local Views = viewsModule()
  local entry = Views and Views.find(self, self._job.kind) or nil
  return entry ~= nil and entry.load ~= nil and entry.loaded ~= nil
end

-- ---------------------------------------------------------------------------
-- The battery prompt
-- ---------------------------------------------------------------------------

-- `state.batteryPick` is a TABLE from the first pass on and is replaced rather than cleared on
-- the reconnect edge: a theme's closures read it in the reactive sweep, outside the widget's
-- pcall, where indexing a nil field is the whole screen gone.
local function newBatteryPickState()
  return {
    loaded = false,
    pending = false,
    candidates = {},
    byId = {},
    selectedId = nil,
    selectedName = nil,
    boardProfile = nil,
    dismissed = false,
    applied = nil
  }
end

-- A pack of the published list by its id, through the index the load built beside the list, so a
-- lookup does not cost a pass that grows with the registry.
local function batteryPickEntry(pick, id)
  if id == nil or type(pick.byId) ~= "table" then return nil end
  return pick.byId[id]
end

--- Read the registry and ask the board which profile it is on. Once per FBL session.
--
-- The registry is taken a few lines per step (BatteryPick.loadStep), one step per free job slot,
-- so the cost of a pass does not grow with the number of packs. The load in progress is kept on
-- `pick` and published in the last step only: the views read `candidates` in the reactive sweep,
-- and a part of the list would raise the prompt with half the packs. A reconnect replaces `pick`,
-- and with it a load that was not finished.
--
-- `loaded` is raised before the card is touched rather than after: a step that raises is caught
-- by the dispatcher and the slot is cleared, so a flag set at the end would have this job
-- enqueued again on every pass for the rest of the session. A step that returns with lines left
-- lowers it again, which is what enqueues the next one.
local function batteryPickLoadStep(self)
  local pick = self.state.batteryPick
  pick.loaded = true

  local BatteryPick = requireModule("lib/battery_pick.lua")
  if type(BatteryPick) ~= "table" then return true end

  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  -- Held on `pick` only between steps that returned: a step that raises leaves nothing behind
  -- for the latch to keep alive.
  local load = pick.load or BatteryPick.newLoad(session, self.state.battery_config)
  pick.load = nil
  if not BatteryPick.loadStep(load) then
    pick.load = load
    pick.loaded = false
    return true
  end
  -- The index before the list: a step stopped between the two then shows no packs yet, rather than
  -- packs a pick could not find.
  local list = load.packs
  pick.byId = load.byId
  pick.candidates = list
  -- Each pack's profile is worked out in the load's own steps; the picker need not do it again in its
  -- build, unless the configuration has changed since.
  local now = BatteryPick.configKey(self.state.battery_config)
  if now == BatteryPick.configKey(load.cfg) then pick.resolvedFor, pick.resolvedPacks = now, list end

  local id = BatteryPick.selectedId(session)
  pick.selectedId = id
  local entry = batteryPickEntry(pick, id)
  pick.selectedName = entry and entry.name or nil

  -- Not raised while armed: a model armed before this step ran has already passed the arm edge
  -- that ends the prompt, and would otherwise be asked in flight.
  local ask = BatteryPick.settings(self.preferences)
  pick.pending = (ask == true) and (#list > 0) and (pick.dismissed ~= true) and (self._batteryPickPicked ~= true)
    and (self.state.armed ~= true)

  -- The reply writes into THIS table rather than into whatever `state.batteryPick` is by the
  -- time it arrives: a reply that outlives its connection then lands in a table nothing reads,
  -- instead of reporting the previous board's profile as the new one's.
  BatteryPick.readProfile(function(index0, evidence)
    pick.boardProfileIdentity = nil
    pick.boardProfile = index0
    pick.boardProfileIdentity = evidence
  end)

  -- The registry is read whole off the card; GEMINI.md asks for an explicit collect after that.
  collectgarbage("collect")
  if self._shmOn then
    Log.emitf("rfsuite.widget.view", "debug", "battery pick loaded, after the collect lua %d kB", utils.luaKb(self))
  end
  return true
end

--- An `rfsuite.batteryPick.open()` that is still waiting, taken by a fullscreen pass: the picker
--- is opened explicitly, as the call itself does in fullscreen. Dropped instead where the model is
--- armed or has disarmed since the call, because a pack chosen then would not be the one the call
--- was about. Taken once either way.
local function takeBatteryPickOpen(self, Views, pick)
  local request = pick.openRequest
  pick.openRequest = nil
  if self.state.armed == true or request.disarmAt ~= self.state.lastDisarmAt then return end
  if Views.top(self) ~= "battery_pick" then Views.navigate(self, "openView:battery_pick") end
end

--- Perform a pick: move the board onto the pack's battery profile when that is switched on, and
--- record the pack. The board comes first and the card after its answer, so a pick whose write fails
--- records nothing. A lost answer does not say what the board did: it may have taken the profile while
--- the pack before stands, until the next connection reads the board again or a pick moves it.
local function releaseBatteryPickChoice(self)
  local session = _G.rfsuite.session
  local record = session and session.flightlog
  local pick = self.state.batteryPick
  if type(record) == "table" and (record.pendingSelection == self._batteryPickChoice
      or record.pendingSelection == pick.selectionRequest) then record.pendingSelection = nil end
  self._batteryPickChoice = nil
  pick.selectionRequest = nil
end

local function batteryPickApplyStep(self)
  local pick = self.state.batteryPick
  local outstanding = self._batteryPickWritten or pick.writing
  local step = outstanding and outstanding.apply
  if not step then
    local Apply = requireModule("widgets/dashboard/battery_pick_apply.lua")
    if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("widgets/dashboard/battery_pick_apply.lua") end
    step = Apply and Apply.step
  end
  if type(step) ~= "function" then
    local press = self._batteryPickPress
    self._batteryPickRequest, self._batteryPickWritten, self._batteryPickPress = nil, nil, nil
    pick.applied = "refused:unavailable"
    releaseBatteryPickChoice(self)
    if press then press.report("failed") end
    return true
  end
  local done = step(self, requireModule, widgetLog, batteryPickEntry, viewsModule, Log)
  if done and not self._batteryPickRequest and not self._batteryPickWritten and not pick.writing then
    releaseBatteryPickChoice(self)
  end
  return done
end

local function batteryProfileReplyStep(self)
  local ticket = self._batteryProfileWrite
  if ticket then
    local BatteryPick = requireModule("lib/battery_pick.lua")
    if BatteryPick and BatteryPick.profileResultReady(ticket) then
      ticket.answer(ticket.result and ticket.result.saved == true or false)
    end
  end
  return true
end

--- A step control that is still held, let go before the object holding it is destroyed.
--
-- EdgeTX's momentary button reports a release only as LV_EVENT_RELEASED on the object itself
-- (lua_lvgl_widget.cpp, MomentaryButton::customEventHandler); an object deleted under the finger
-- never gets that event, and lvgl.clear() below deletes the whole tree. Without this the drive
-- would go on writing the row's magnitude to the value variable with nothing left in the world
-- able to take it back, and the flight controller would keep stepping the parameter.
--
-- The render key is held still while a control is held, so this is the second line of defence
-- rather than the first: it covers the rebuilds that are not the key's -- leaving fullscreen,
-- the close box, a build forced from elsewhere.
local function releaseInflightHold(self)
  if self._inflight == nil then return end
  local drive = inflightDrive()
  if drive and type(drive.release) == "function" then drive.release(self) end
end

-- The tuning fullscreen build completes in one step, like the menu: the tree is a fixed
-- handful of nodes rather than a theme's box list, so there is nothing to spread over passes.
local function tuningFullscreenJobStep(self)
  local screen = inflightScreen()
  if not (screen and type(screen.buildFullscreen) == "function") then return true end
  local children = {}
  screen.buildFullscreen(children, self)
  releaseInflightHold(self)
  utils.show(self, children)
  screen.ready(self)
  self.built = true
  self._lastChildCount = #children
  return true
end

--- What stands in for a surface whose job has raised JOB_FAULT_LIMIT times in a row: the
--- connection splash's layout, saying that the screen could not be drawn. Without it the pilot
--- is left with whatever was on screen before -- usually a connection status that is no longer
--- true. It can replace the tuning surface, so a held step control is let go first, as the
--- tuning builds do. At full screen it carries the tool control, as the connect splash does
--- there: the tool is where another theme can be chosen, which gives every job its tries back.
local function failedJobStep(self)
  local t = (self.i18n and type(self.i18n.t) == "function") and self.i18n.t or nil
  local title = (t and t("widgets.dashboard.build_failed")) or "Dashboard error"
  local line = (t and t("widgets.dashboard.build_failed_hint")) or "This screen could not be drawn"
  local scheme = utils.colorScheme(self)
  local splash = buildConnectionSplash(self.zone, line, title, nil, scheme)
  if self._job and self._job.fullscreenSplash then
    local Controls = requireModule("widgets/dashboard/fullscreen_controls.lua")
    if type(Controls) == "table" and type(Controls.appendTool) == "function" then
      local colors = requireModule("lib/color_schemes.lua").colors(scheme)
      Controls.appendTool(splash, self, colors.raised, colors.text)
    end
  end
  releaseInflightHold(self)
  utils.show(self, splash, self._job and self._job.fullscreenSplash and 1 or nil)
  self.built = true
  self._lastChildCount = #splash
  return true
end

--- What stands in when the failure surface or the connect splash has itself raised
--- JOB_FAULT_LIMIT times in a row: the same title as one label on a plain background, drawn
--- without the splash builder and without the tool control, so neither of the two can be what
--- fails here. Without it the last surface would stay up with nothing saying the dashboard has
--- stopped drawing. A held step control is let go before the tree is cleared, as in
--- failedJobStep.
local function failedLabelJobStep(self)
  local t = (self.i18n and type(self.i18n.t) == "function") and self.i18n.t or nil
  local title = (t and t("widgets.dashboard.build_failed")) or "Dashboard error"
  local w = (self.zone and self.zone.w) or LCD_W or 320
  local h = (self.zone and self.zone.h) or LCD_H or 172
  -- The radio's colours, which need no file, on a filled rectangle of its own: after lvgl.clear() the
  -- zone is transparent, and a bare label would sit on whatever the radio's layout draws there.
  local nodes = {
    { type = "rectangle", x = 0, y = 0, w = w, h = h, color = COLOR_THEME_PRIMARY3, filled = true },
    { type = "label", x = 0, y = math.floor(h * 0.4), w = w, text = title, align = CENTER,
      color = COLOR_THEME_PRIMARY2, font = MIDSIZE },
  }
  releaseInflightHold(self)
  utils.show(self, nodes)
  self.built = true
  self._lastChildCount = #nodes
  return true
end

-- The helpers of the preference reload are local to this block, for the reason given at the MSP
-- tick's block above; only the names declared on the next line are visible after it.
local preferencesLook, buildI18nContext, reloadPreferencesIfNeeded
do
--- What the preference files look like right now: size and mtime, as one string.
--
-- `fstat` is a global in this firmware and returns { size, attrib, time }. Comparing that
-- is a STATE comparison rather than a signal, and the difference is the whole point: a
-- signal is consumed by whoever reads it first, a state is not.
--
-- FAT stores mtime at two-second granularity and depends on the RTC, so two writes inside
-- one second can share a timestamp. That is why the size is part of the stamp.
-- `fstat` returns the modification time as a TABLE -- year, mon, day, hour, min, sec and more
-- (radio/src/lua/api_filesystem.cpp) -- not as a number. `tostring()` on it is therefore a table
-- ADDRESS, which is different on every call, so a stamp built that way never equals the previous
-- one and a comparison against it reports a change every single time.
--
-- The fields are what identify the file, so the fields are what the stamp is built from. FAT
-- stores seconds in two-second steps, which bounds how close together two writes can be and
-- still be told apart; the size is exact and carries the rest.
local function stampOf(info)
  if type(info) ~= "table" then return nil end
  local t = info.time
  if type(t) ~= "table" then
    -- Not the documented shape. Whatever it is, it is at least not an address.
    return tostring(info.size) .. ":" .. tostring(t)
  end
  return string.format("%s:%s-%s-%s.%s.%s.%s",
    tostring(info.size), tostring(t.year), tostring(t.mon), tostring(t.day),
    tostring(t.hour), tostring(t.min), tostring(t.sec))
end

--- What the preference files look like right now, or nil where that could not be established.
--
-- The difference between those two is the point. A file that could not be READ is not a file
-- that CHANGED, and the caller compares this string against the one it kept -- so a failed read
-- that returns a shorter string turns "I could not look" into "the per-model file is gone". The
-- reload that answers it re-reads the preferences, drops the theme and rebuilds the scene; and
-- when the file reads again the string grows back, which is reported as a second change.
--
-- Four conditions used to be swallowed that way: an `fstat` that raises and one that answers
-- something `stampOf` cannot read, for each of the two files. The global pair left the stamp an
-- empty string, the per-model pair dropped its half. Each of the four is a failure to measure,
-- and a failure to measure is now nil -- which the caller already treats as "no comparison this
-- pass". That costs nothing: the next pass looks again a second later.
--
-- A nil `modelPath` is deliberately NOT one of them. It says the session has no per-model file,
-- which is a fact about the model rather than a failed read, and the stamp is then the global
-- half alone.
--- One preference file's stamp, or the stamp of the file it is brought across from where the
--- former has not been written yet.
--
-- A card written by an earlier release carries only the file in the previous format, and this
-- widget is not the one that brings it across: that costs more instructions than a widget call
-- is allowed, so it belongs to the configuration tool and to the background decoder. Stamping
-- only the current name would therefore leave nothing to compare on such a card -- and, worse,
-- would take the FIRST stamp after the migration, which the caller reads as a baseline rather
-- than as the change it is. The two files have different sizes, so the swap moves the stamp.
--
-- The second call is made only when the first misses, so a card that has already been brought
-- across pays exactly one fstat per file, as before.
local function stampOfEither(path)
  if type(path) ~= "string" then return nil end

  local ok, info = pcall(fstat, path)
  local stamp = ok and stampOf(info) or nil
  if stamp then return stamp end

  local former = string.gsub(path, "%.lua$", ".ini")
  if former == path then return nil end
  ok, info = pcall(fstat, former)
  return ok and stampOf(info) or nil
end

-- `keptStamp` is the stamp last adopted. The per-model half is the file of the board this session
-- identified, and a link that goes takes the board's id with it: the half then has no file to
-- stat, but nothing on the card changed. That half is unknown, not changed, so the kept one
-- stands in for it and the global half is compared like with like until a model file can be
-- addressed again.
local function preferencesStamp(modelPath, keptStamp)
  if type(fstat) ~= "function" then return nil end

  local globalStamp = stampOfEither(preferencesFile())
  if not globalStamp then return nil end

  if not modelPath then
    local kept = type(keptStamp) == "string" and string.match(keptStamp, "|(.+)$") or nil
    return kept and (globalStamp .. "|" .. kept) or globalStamp
  end

  local modelStamp = stampOfEither(modelPath)
  if not modelStamp then return nil end

  return globalStamp .. "|" .. modelStamp
end

-- The files as they stand now: the stamp above and the reload request's sizes, the same two looks
-- reloadPreferencesIfNeeded takes. Nil where the stamp cannot be established.
preferencesLook = function(keptStamp)
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  local stamp = preferencesStamp(session and session.modelPreferencesFile, keptStamp)
  if not stamp then return nil end
  local seqs, paths = {}, reloadRequestPaths()
  for i = 1, #paths do
    local ok, info = pcall(fstat, paths[i])
    seqs[paths[i]] = (ok and type(info) == "table" and (info.size or 0) > 0) and info.size or 0
  end
  return stamp, seqs
end

--- Which of the two files a stamp difference is about.
--
-- The stamp is the global half, then `|`, then the per-model half where there is one. The two
-- are independent files with independent writers, so a difference in one says nothing about the
-- other -- and the reload below is the only place that ever needed to know which.
--
-- Returns nil where the question cannot be answered, and then both files are read -- which is
-- what this function did unconditionally before. Three cases answer nil:
--
--   * no stamp on one side, or a shape change (one side carrying a per-model half, the other
--     not) other than the one below. There is nothing to compare half against half;
--   * both halves differ, which needs no attribution;
--   * **the changed half's TIMESTAMP did not move.** That is the case this test exists for. A
--     half is `<size>:<time>`, and a file can change without its stamp moving if the clock is
--     not running and the new content happens to be the same length -- which is the very reason
--     the sequence file beside this stamp exists. So an unchanged half is only evidence that its
--     file is unchanged while the clock is demonstrably running, and the changed half's own
--     timestamp is what demonstrates it. Where only a SIZE moved, the clock has proved nothing
--     and both files are read.
--
-- The one shape change that is answered: the per-model half APPEARING beside a global half that
-- has not moved. That is the first connect after the radio is switched on -- the widget took its
-- first look with no board identified, and the board's file is addressed once its UID is read --
-- and reading the global file again there re-parses bytes nobody wrote, in the pass the connect
-- work already fills. It is marked `appeared`, because no timestamp of the model's proves the
-- clock is running here: the caller withdraws it when the reload request moved in the same look,
-- which is the signal a same-size save with a stopped clock leaves, and takes the stamp as the
-- baseline without reading anything where the session already holds that file's preferences.
local function stampTime(half)
  return string.match(half or "", "^[^:]*:(.*)$")
end

local function changedHalves(oldStamp, newStamp)
  if type(oldStamp) ~= "string" or type(newStamp) ~= "string" then return nil end

  local oldGlobal, oldModel = string.match(oldStamp, "^([^|]*)|?(.*)$")
  local newGlobal, newModel = string.match(newStamp, "^([^|]*)|?(.*)$")
  if oldGlobal == nil or newGlobal == nil then return nil end
  if oldModel == "" and newModel ~= "" and oldGlobal == newGlobal then
    return { global = false, model = true, appeared = true }
  end
  if (oldModel == "") ~= (newModel == "") then return nil end

  local globalMoved = oldGlobal ~= newGlobal
  local modelMoved = oldModel ~= newModel
  if globalMoved == modelMoved then return nil end

  local movedOld, movedNew = oldGlobal, newGlobal
  if modelMoved then movedOld, movedNew = oldModel, newModel end
  local a, b = stampTime(movedOld), stampTime(movedNew)
  if a == nil or b == nil or a == b then return nil end

  return { global = globalMoved, model = modelMoved }
end

--- The locale module, as the dashboard's other holders of it see it.
--
-- lib/system_locale.lua registers itself in _G and returns the table that is already there, so
-- this is the one instance per Lua state -- the same one the theme commons and the object layer
-- hold. Reading it from _G first is what keeps invalidateLanguage() below from bumping the
-- generation of a module nobody else can see.
local function localeModule()
  local cached = type(_G) == "table" and _G.__rfsuite_system_locale_module or nil
  if type(cached) == "table" then return cached end
  return requireModule("lib/system_locale.lua")
end

--- Drop every locale memo in this Lua state.
--
-- Called from the preferences reload, which is the one moment that knows a setting changed. The
-- language is such a setting, and without this the theme's t(), the object layer's title
-- normaliser and the widget's own context below each keep answering with the language the widget
-- started with -- the object layer's memo had no invalidation at all until this.
--
-- `prefs` is the radio-wide settings the reload has just read. The language they resolve to is
-- handed to the memo as it is dropped, so the context built next does not read the same file a
-- second time to find it. Resolved for "en", the default buildI18nContext asks with: the memo
-- answers only a caller with the same default, so the two must stay the same.
local function invalidateLocale(prefs)
  local mod = localeModule()
  if mod and type(mod.invalidateLanguage) == "function" then
    local resolved = nil
    if type(prefs) == "table" and type(mod.resolveFromPreferences) == "function" then
      local ok, lang = runWhole(mod.resolveFromPreferences, prefs, "en")
      if ok then resolved = lang end
    end
    pcall(mod.invalidateLanguage, resolved, "en")
  end
end

--- The widget's i18n context for the language as it stands now.
buildI18nContext = function()
  if not (I18nModule and type(I18nModule.new) == "function") then return nil end
  local mod = localeModule()
  local locale = nil
  if mod and type(mod.resolveSystemLanguage) == "function" then
    local okResolve, resolved = runWhole(mod.resolveSystemLanguage, "en")
    if okResolve and type(resolved) == "string" and resolved ~= "" then
      locale = resolved
    end
  end
  local ok, ctx = runWhole(I18nModule.new, locale)
  if ok and type(ctx) == "table" then return ctx end
  return nil
end

reloadPreferencesIfNeeded = function(self, force, isBackground)
  local now = nowSeconds()

  -- The stamp and sequences that a completed reload will adopt. Held back on purpose -- see the armed
  -- guard below.
  local currentStamp = nil
  local currentSeqs = nil
  local signalReload = false
  -- Which halves the stamp says have moved, or nil where that is not answerable. Any signal
  -- that is not a stamp difference -- the sequence file, a forced caller -- leaves it nil and
  -- both files are read, because those signals do not name a file.
  local halves = nil
  -- A change already found and waiting for its reload is not looked for again: the reload stats
  -- the files once when it runs (below) and adopts that stamp, so a stat and a log line every
  -- second of a deferral would only find the same difference again.
  -- Nor in the call that takes in the first theme's file, which was carried to it and has no room to spare: the next one looks.
  if not force and not self._reloadPending and (now - (self._lastPrefsStatAt or 0)) >= PREFS_STAT_INTERVAL
      and not (self._startLoad == true and self._themeReloadPending == true) then
    self._lastPrefsStatAt = now
    -- The per-model file's path lives on the session rather than on `self` -- the same
    -- shape this file already uses to reach `modelPreferences` twice further down.
    local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
    local stamp = preferencesStamp(session and session.modelPreferencesFile, self._lastPrefsStamp)
    if stamp then
      currentStamp = stamp
      if self._lastPrefsStamp == nil then
        -- First look. The preferences in hand were loaded from these very files, so this
        -- is a baseline and never a reload.
        self._lastPrefsStamp = stamp
        logGv("reloadPreferencesIfNeeded: baseline stamp set: '%s'", tostring(stamp))
      elseif stamp ~= self._lastPrefsStamp then
        halves = changedHalves(self._lastPrefsStamp, stamp)
        logGv("reloadPreferencesIfNeeded: stamp changed ('%s' -> '%s') [global=%s model=%s]",
          tostring(self._lastPrefsStamp), tostring(stamp),
          halves and tostring(halves.global) or "?", halves and tostring(halves.model) or "?")
        signalReload = true
      end
    end

    -- Rotating sequence file written by preference writers on every save. Detected here
    -- as a second, independent path: where fstat is available, even when the RTC is absent
    -- (frozen mtime) or the new INI happens to be the same byte-size as the old one,
    -- the sequence size will have changed.
    --
    -- We inspect reload.req under every known user root and treat any of them moving as
    -- the signal. This removes any assumption that reader and writer agree on a single root.
    --
    -- Readers only inspect info.size using fstat and NEVER write, truncate, or unlink
    -- the file. This ensures:
    -- 1) Multiple widgets can all observe the change (no single widget steals/consumes it).
    -- 2) If the helicopter is armed, the reload is deferred until disarm without losing
    --    the trigger.
    if type(fstat) == "function" then
      local reqPaths = reloadRequestPaths()
      local seqMoved = false
      for i = 1, #reqPaths do
        local reqPath = reqPaths[i]
        local ok, info = pcall(fstat, reqPath)
        local seq = (ok and type(info) == "table" and (info.size or 0) > 0) and info.size or 0
        if not currentSeqs then currentSeqs = {} end
        currentSeqs[reqPath] = seq

        if not self._lastReloadSeqs then self._lastReloadSeqs = {} end
        local lastSeq = self._lastReloadSeqs[reqPath]
        if lastSeq == nil then
          self._lastReloadSeqs[reqPath] = seq
          logGv("reloadPreferencesIfNeeded: baseline seq for %s is %d (fstat_ok=%s)", reqPath, seq, tostring(ok))
        elseif seq ~= lastSeq then
          logGv("reloadPreferencesIfNeeded: %s sequence changed (%s -> %s)", reqPath, tostring(lastSeq), tostring(seq))
          signalReload = true
          seqMoved = true
        end
      end
      -- A model file that has only just appeared in the stamp says nothing about the global file
      -- by its own clock (see changedHalves). A save names no file when the reload request moves
      -- with it, so both are read then, as before.
      -- Where nothing moved but the model's file joining the stamp, the session already holds what
      -- that file says: the board's UID read loaded the preferences and set the path together, from
      -- the same read, and every writer of that file moves the reload request. That is the state a
      -- reconnect is in, which reloads nothing, so the stamp is taken as the baseline here too
      -- rather than read again in the pass the connect work already fills.
      if seqMoved and halves and halves.appeared then
        halves = nil
        logGv("reloadPreferencesIfNeeded: the reload request moved with the model's file appearing, both files are read")
      elseif halves and halves.appeared and type(session) == "table"
        and type(session.modelPreferences) == "table" and session.modelPreferencesFile ~= nil then
        self._lastPrefsStamp = stamp
        signalReload = false
        halves = nil
        logGv("reloadPreferencesIfNeeded: the model's file joined the stamp with its preferences in hand, taken as the baseline")
      end
    else
      logGv("reloadPreferencesIfNeeded: fstat unavailable")
    end

    -- Settings read where no file was found are read again once, when the card starts listing the
    -- radio's file (or the former one) with content; a file listed empty is the card's answer.
    -- After a read that failed (`_settingsUnread`) the file is tried again below.
    local held = self.preferences
    if not signalReload and PreferencesModule and type(held) == "table" then
      if held.absentAtLoad then
        local path = preferencesFile()
        local okStat, info = pcall(fstat, path)
        local size = okStat and type(info) == "table" and tonumber(info.size) or 0
        if size <= 0 then
          local former = string.gsub(path, "%.lua$", ".ini")
          okStat, info = pcall(fstat, former)
          size = okStat and type(info) == "table" and tonumber(info.size) or 0
        end
        local listed = size > 0
        if listed and not self._radioListed then
          signalReload = true
          logGv("reloadPreferencesIfNeeded: the card lists the radio's file now, reading it")
        end
        self._radioListed = listed
      end
    end
  end

  -- A signal that names no file (the sequence file alone, a stamp that cannot say which half
  -- moved) is remembered as such: a deferred reload does not stat again before it runs, and the
  -- stamp it takes then would see only a later change -- a model save while it waited -- and read
  -- that file alone, losing the change nobody could attribute. The reload request's sizes seen
  -- here are kept with it, for the same question about a save made while the reload waits.
  if signalReload then
    self._reloadPending = (halves == nil or self._reloadPending == "both") and "both" or true
    self._pendingSeqs = currentSeqs
  end

  -- 30 s behind a read of the radio's settings that failed, the service widget's interval. Only behind a look that found
  -- no change, so that what is adopted is what the card answered ahead of this read, and not in the call that takes in an arm.
  local retry = self._settingsUnread and self._lastPrefsStatAt == now and not signalReload and now - self._settingsUnread >= 30
  if retry and MspRuntime and MspRuntime.passNews then
    local _, _, armed = MspRuntime.passNews()
    retry = not armed
  end
  if not force and not signalReload and not self._reloadPending and not retry then
    return
  end

  -- Safety: Do not reload files while ARMED or during periodic postflight offline to prevent CPU spikes or UI resets.
  -- Forced reloads (e.g. at connection state flips or explicit reloads) are still honored --
  -- the armed clause is gated on `force` like the offline one, which is what this line has
  -- always claimed. A forced caller asks for the reload outright and carries no `pendingStamp`
  -- to re-signal itself with, so dropping it here dropped it for good.
  --
  -- Returning here does NOT lose the change: `self._reloadPending` is kept until the reload
  -- actually executes, so the next pass after disarming sees the pending reload and reloads then.
  if not force and (self.state.armed or (self.state.hadInflightFlight == true and not self.state.fblConnected)) then
    if self._shmOn and self._reloadDeferral ~= "armed" then
      self._reloadDeferral = "armed"
      logGv("reloadPreferencesIfNeeded: deferred due to armed/offline (armed=%s, hadInflightFlight=%s, fblConnected=%s)", tostring(self.state.armed), tostring(self.state.hadInflightFlight), tostring(self.state.fblConnected))
    end
    return
  end

  -- While the link is up and its UID read has no outcome yet, the per-model half has no board to
  -- load by: run now, it would adopt the stamp without that half, and the model's file appearing
  -- once the UID is read would signal a second full reload and another theme build. Kept pending
  -- instead, it runs once, with both halves, on the first pass after the read has settled. The
  -- MSP runtime's own flags, not this widget's, because this runs before updateConnectionState()
  -- has looked at the link on this pass.
  if not force and MspRuntime and type(MspRuntime.isFblConnected) == "function"
    and type(MspRuntime.getState) == "function" and MspRuntime.isFblConnected() then
    local msp = MspRuntime.getState()
    if type(msp) == "table" and msp.uidReadSettled == false then
      if self._shmOn and self._reloadDeferral ~= "uid" then
        self._reloadDeferral = "uid"
        logGv("reloadPreferencesIfNeeded: deferred until the UID read settles (pending=%s)", tostring(self._reloadPending))
      end
      return
    end
  end

  if isBackground and not force then
    -- During background passes (when widget is off-screen), defer heavy file I/O and theme
    -- compilation until widget returns to screen (refresh pass) to avoid EdgeTX CPU limit faults.
    if self._shmOn and self._reloadDeferral ~= "background" then
      self._reloadDeferral = "background"
      logGv("reloadPreferencesIfNeeded: deferred due to background pass (pending=%s)", tostring(self._reloadPending))
    end
    return
  end

  -- Read ahead of everything below: a reload at each try would drop the theme and build the screen again for as long as the
  -- card does not give the file. Once it does, this goes on as the reload, with these settings and without the model's file.
  local settingsRead = nil
  if retry and not force and not self._reloadPending then
    self._settingsUnread, self._reloadDeferral = now, nil
    settingsRead = loadPreferences()
    -- No file found is no answer here either: the card held one when the read failed.
    if type(settingsRead) ~= "table" or settingsRead.loadError ~= nil or settingsRead.absentAtLoad then
      logGv("reloadPreferencesIfNeeded: the radio's file tried again, not read")
      return
    end
    halves = { global = true, model = false }
  end

  -- A change found on an earlier pass and deferred since: this pass did not stat, so which files
  -- moved is taken now, once, against the stamp last adopted -- never against the one seen when
  -- the change was found, because a second change in the other file while it waited must be
  -- read too (both halves then differ and both are read). Taken before the reads, the stamp
  -- adopted below cannot cover a write that lands during them; such a write is found again on
  -- the next stat. A change that named no file when it was found reads both, whatever moved since,
  -- and so does one where the reload request moved again while it waited: such a save names no
  -- file either (a radio setting whose file kept its size and time). The sizes read for that are
  -- the ones adopted below.
  if not force and currentStamp == nil and self._reloadPending then
    if self._reloadPending ~= "both" and type(fstat) == "function" and type(self._pendingSeqs) == "table" then
      local reqPaths = reloadRequestPaths()
      currentSeqs = {}
      for i = 1, #reqPaths do
        local ok, info = pcall(fstat, reqPaths[i])
        local seq = (ok and type(info) == "table" and (info.size or 0) > 0) and info.size or 0
        currentSeqs[reqPaths[i]] = seq
        if seq ~= self._pendingSeqs[reqPaths[i]] then self._reloadPending = "both" end
      end
    end
    local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
    local stamp = preferencesStamp(session and session.modelPreferencesFile, self._lastPrefsStamp)
    if stamp then
      currentStamp = stamp
      if self._reloadPending ~= "both" then halves = changedHalves(self._lastPrefsStamp, stamp) end
    end
  end

  self._reloadDeferral = nil
  logGv("reloadPreferencesIfNeeded executing (force=%s signal=%s pending=%s armed=%s)", tostring(force), tostring(signalReload), tostring(self._reloadPending), tostring(self.state and self.state.armed))

  -- Invalidate current theme and memoization state BEFORE heavy disk reads.
  -- If EdgeTX aborts execution mid-load (e.g. CPU limit fault), all stale
  -- references are already cleared, so the next tick is forced to retry
  -- the full reload rather than rendering with leftover stale data.
  self.theme = nil
  self.themePath = nil
  self.built = false
  self.renderKey = nil
  self._cachedRenderKey = nil
  self._renderKeyCached = nil
  self.lastModelPreferences = nil
  self.lastModelDashboard = nil
  -- Clear self.modelPreferences NOW, before the disk reads below. reloadActiveTheme
  -- reads self.modelPreferences with priority over session.modelPreferences. If a
  -- CPU-limit fault fires between here and the assignment on line ~690, this nil
  -- prevents reloadActiveTheme from picking up the previous stale model prefs and
  -- rendering the wrong theme on the next pass.
  themePathMemo = {}

  -- Read only the file the stamp says has moved. The two are separate files with separate
  -- writers, and a save made from the settings screen touches the per-model one alone -- so
  -- re-reading the global file with it is a parse of bytes that have not changed, and that parse
  -- is the expensive half by a wide margin. Where the signal does not name a file -- a forced
  -- caller, the sequence file alone, a shape change in the stamp -- `halves` is nil and both are read,
  -- which is what this function always did.
  local doGlobal = (halves == nil) or halves.global
  local doModel = (halves == nil) or halves.model
  if not (doGlobal and doModel) then
    logGv("reloadPreferencesIfNeeded: reading global=%s model=%s", tostring(doGlobal), tostring(doModel))
  end

  -- Without a board id there is no per-model file to read: the link is down, or this link's board
  -- has not identified itself. Clearing the model's preferences then would leave nothing in their
  -- place, and the theme would fall back to the radio's and release the model's. The connect edge
  -- drops them for a new board; a forced reload still reads both halves as before.
  if doModel and not force then
    local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
    if not (session and session.mcu_id) then
      doModel = false
      logGv("reloadPreferencesIfNeeded: no session.mcu_id, the model's preferences are kept")
    end
  end

  -- Cleared only where it is about to be re-read. reloadActiveTheme reads self.modelPreferences
  -- with priority over session.modelPreferences, so clearing it on a pass that is not going to
  -- reload it would drop a good value for no reason.
  if doModel then self.modelPreferences = nil end

  local loaded = false

  local prefs = doGlobal and (settingsRead or loadPreferences()) or nil
  -- A radio file asked for and not read -- the load raised, or answered settings marked as not read
  -- (lib/preferences.lua): the settings in hand stay, read or marked themselves, rather than give way
  -- to such an answer; only a table without its sections takes the declared defaults it carries. The
  -- looks below are adopted as for any reload, so the same signal does not reload again at the next look.
  local unread = doGlobal and (type(prefs) ~= "table" or prefs.loadError ~= nil)
  if unread and type(prefs) == "table" and type(self.preferences) == "table" and type(self.preferences.general) == "table" then
    prefs = nil
  end
  if type(prefs) == "table" then
    loaded = true
    self.preferences = prefs
    publishPreferencesToGlobal(prefs)

    -- The language is one of the settings in this file, and a memo of it that outlives a single
    -- call would keep answering with the old one. The order matters: the memos go first, so the
    -- context below is built from the language as it is now and not from the one just dropped.
    -- Gated on doGlobal because a save made from the settings screen can touch the per-model file
    -- alone, and that file carries no language.
    invalidateLocale(prefs)
    local ctx = buildI18nContext()
    if ctx then
      self.i18n = ctx
    end

    -- Expose i18n on the runtime state so theme renderers can access it
    if self.i18n then
      if type(self.state) ~= "table" then self.state = {} end
      self.state.i18n = self.i18n
    end
    invalidateStandbyTextState(self)
    self.renderKey = nil
  end

  -- The per-model half, no longer nested inside the global one: it never read `prefs`, and with
  -- the two halves now independent a global read that was skipped must not take this with it.
  if doModel then
    local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
    if session and session.mcu_id then
      local MP = ModelPreferences or requireModule("lib/model_preferences.lua")
      if MP and type(MP.loadByMcuId) == "function" then
        local mPrefs, mPath = MP.loadByMcuId(session.mcu_id, true)
        if mPrefs then
          loaded = true
          session.modelPreferences = mPrefs
          session.modelPreferencesFile = mPath
          self.modelPreferences = mPrefs
          if MspRuntime and type(MspRuntime.setModelPreferences) == "function" then
            MspRuntime.setModelPreferences(mPrefs, mPath)
          end
          local d = mPrefs.dashboard or {}
          logGv("Loaded model prefs from disk: %s (override=%s preflight=%s inflight=%s postflight=%s)", tostring(mPath), tostring(d.model_override), tostring(d.model_theme_preflight), tostring(d.model_theme_inflight), tostring(d.model_theme_postflight))
        else
          logGv("MP.loadByMcuId(%s, true) returned nil", tostring(session.mcu_id))
        end
      end
    else
      logGv("No session.mcu_id available during reloadPreferencesIfNeeded")
    end
  end

  if loaded then
    self._lastUIRefresh = 0
  end

  -- Adopt both the stamp and sequences together when reloading succeeds so their baselines advance synchronously.
  if unread then
    logGv("reloadPreferencesIfNeeded: the radio's file was not read, the settings in hand stay")
    -- The file can hold newer ones, so those in hand are not saved over it until it has been read (lib/preferences.lua).
    self.preferences.loadError = self.preferences.loadError or "older than the file"
  end
  if doGlobal then self._settingsUnread = unread and now or nil end
  if currentStamp then
    self._lastPrefsStamp = currentStamp
  else
    local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
    local stamp = preferencesStamp(session and session.modelPreferencesFile, self._lastPrefsStamp)
    if stamp then self._lastPrefsStamp = stamp end
  end

  if currentSeqs then
    if not self._lastReloadSeqs then self._lastReloadSeqs = {} end
    for path, seq in pairs(currentSeqs) do
      self._lastReloadSeqs[path] = seq
    end
  elseif type(fstat) == "function" then
    local reqPaths = reloadRequestPaths()
    if not self._lastReloadSeqs then self._lastReloadSeqs = {} end
    for i = 1, #reqPaths do
      local reqPath = reqPaths[i]
      local ok, info = pcall(fstat, reqPath)
      self._lastReloadSeqs[reqPath] = (ok and type(info) == "table" and (info.size or 0) > 0) and info.size or 0
    end
  end

  self._reloadPending = nil
  self._pendingSeqs = nil
  self.preferencesLastLoadedAt = now
  return true
end
end -- of the block scoping the preference reload's helpers

--- How long a flight has been without its radio link, for a theme to show (docs/developer/dashboard-themes.md):
--- `state.linkLostSeconds`, nil while nothing is lost, and beside it `state.fuelBeforeLoss`, the level it had then. Only
--- for a theme that says it shows them (`linkLost` in its init.lua), where the readiness gate shuts under its page, and
--- then for as long as that loss stands.
---
--- The time counts while the link is gone and stands still from its return until the gate opens. It belongs to the
--- armed model in flight: a disarm, a refused flight controller and a new session end it by name (utils.endLostLink).
---
--- Answers whether the page on screen is that theme's own (utils.lostPageStands).
function utils.followLostLink(self, connected, refused, now)
  local state = self.state
  if self._lostLinkOver or refused or state.armed ~= true or self.flightMode ~= "inflight" then
    utils.endLostLink(self, refused and "refused" or "not in flight")
    return false
  end
  local lost = state.linkLostSeconds
  -- A gate still open under a loss already noted: a pass was stopped behind the opening for the loss before, or right
  -- here. Either way this one begins now.
  if lost == nil or self.connectionReady == true then
    lost, self._linkLostAt = 0, nil
    -- First, as it goes last (utils.forgetLostLink): the level never stands without it.
    state.linkLostSeconds = lost
    -- Still the reading: it is set to 0 further down in this pass, where the flight controller's loss is taken.
    state.fuelBeforeLoss = state.fuelTelemetrySeen == true and state.fuel or nil
    if self._shmOn then
      Log.emitf("rfsuite.widget", "debug", "link lost in flight, fuel %s before: the theme shows it", tostring(state.fuelBeforeLoss))
    end
    -- Only the in-flight page has promised to say so. The views with readings go, as they do at a loss under any theme; the
    -- one in the zone is given up, and with no page on record the page is built in its place.
    if self._viewStack ~= nil then
      local Views = viewsModule()
      if Views then Views.closeReadings(self) end
    end
    if self._zoneView ~= nil then
      utils.closeZoneView(self)
      self._treeKind, self._treeKey, self._zoneViewKey = nil, nil, nil
    end
  end
  if connected then
    self._linkLostAt = nil
  else
    -- A second loss before the gate has opened counts on from the first.
    if self._linkLostAt == nil then self._linkLostAt = now - lost end
    lost = math.max(lost, math.floor(now - self._linkLostAt))
  end
  state.linkLostSeconds = lost
  return utils.lostPageStands(self)
end

--- Whether the tree on screen is the in-flight page that says itself that the link is lost. It stands through both edges
--- of the gate; anything else is built again there.
function utils.lostPageStands(self)
  return utils.showsLostLink(self) and self.state.armed == true and self.flightMode == "inflight"
    and (self._treeKind == "scene" or self._treeKind == "fs_theme")
end

--- Whether the theme's in-flight page is drawn on although the dashboard is not ready: the link is lost in flight, and
--- the theme on screen says so itself.
function utils.showsLostLink(self)
  return self.state.linkLostSeconds ~= nil and not self._lostLinkOver and self._showsLostLink == true and self.theme ~= nil
end

--- Such a loss is over. With the dashboard ready the figures are current again, and both values go. Without, the page
--- that shows them has to go, and they go with it ahead of the next call (utils.dropLostPage): the functions of the page
--- are asked behind this one once more, and no figure on it may pass for a current one.
function utils.endLostLink(self, why)
  local state = self.state
  if state.linkLostSeconds == nil or self._lostLinkOver then return end
  if self._shmOn then
    Log.emitf("rfsuite.widget", "debug", "link loss in flight over after %d s: %s", state.linkLostSeconds, why)
  end
  if self.connectionReady == true then utils.forgetLostLink(self) else self._lostLinkOver = true end
end

function utils.forgetLostLink(self)
  self._linkLostAt = nil
  self.state.fuelBeforeLoss = nil
  self.state.linkLostSeconds = nil
end

--- Takes the page off the screen on which such a loss has ended, and the values with it: ahead of everything a refresh or
--- a background call does, and of a theme load, so nothing else ever meets them. What replaces the page is queued already,
--- or asked for by the clear key. At full screen a view or the tuning surface over the page stays. The page goes first and
--- the mark last, so a pass stopped in here does it again.
function utils.dropLostPage(self)
  local kind = self._treeKind
  if kind == nil or kind == "scene" or kind == "fs_theme" then
    utils.clear(self)
    self._treeKind, self._treeKey = nil, nil
    if self._job == nil then self.built, self.renderKey = false, nil end
  end
  utils.forgetLostLink(self)
  self._lostLinkOver = nil
end

local function updateConnectionState(self)
  local runtimeState = nil
  local mspDone, mspTotal = nil, nil
  if MspRuntime and type(MspRuntime.getState) == "function" then
    runtimeState = MspRuntime.getState()
  elseif Rf2Runtime and type(Rf2Runtime.getState) == "function" then
    runtimeState = Rf2Runtime.getState()
  end
  -- The plain-value form, not getProgress(): this runs on every logic tick, and the table form
  -- would be a new table per tick for as long as the widget runs.
  if MspRuntime and type(MspRuntime.getProgressValues) == "function" then
    mspDone, mspTotal = MspRuntime.getProgressValues()
  end
  local connected = type(runtimeState) == "table" and runtimeState.lastConnected == true
  local fblConnected = false
  if MspRuntime and type(MspRuntime.isFblConnected) == "function" then
    fblConnected = MspRuntime.isFblConnected()
  elseif type(runtimeState) == "table" then
    fblConnected = (runtimeState.lastConnected == true)
      and (runtimeState.versionReadCompleted == true)
      and (not runtimeState.unsupportedApi)
      and (type(runtimeState.values) == "table" and type(runtimeState.values.apiVersion) == "string" and runtimeState.values.apiVersion ~= "" and runtimeState.values.apiVersion ~= "0")
  end
  local state = self.state
  -- The fuel's FLAG and not its value. readTelemetry sets `fuelTelemetrySeen` only once a fuel or
  -- smartfuel sensor has actually produced a number, while `state.fuel` is initialised to 0 in
  -- the widget's default state. Read off the value, the test was `0 >= 0` from the first pass,
  -- so `batteryReady` below was satisfied before any telemetry had arrived and the
  -- "waiting for battery telemetry" status line could never be reached.
  --
  -- Latched, and four of the five tests below are why: they are instantaneous sensor reads, and a
  -- telemetry value that has gone stale reads 0 rather than nil. `readTelemetry` writes `lq`
  -- straight from the sensor, `rss1`/`rss2` keep their previous value only when no source answers
  -- at all, and `voltage` is written whenever the read is a number -- so a value that is present
  -- and one beat late is indistinguishable from a value that was never there, and the gate can
  -- open and shut again on a single missed beat.
  --
  -- Shutting it is not cosmetic: the scene is invalidated and rebuilt, the reopening pays the full
  -- SPLASH_READY_HOLD_SECONDS because `everReady` is set by then, and the audio's connection state
  -- is reset, so the model is announced a second time.
  --
  -- A real loss of the link is `connected` going false, and that term is unlatched and still
  -- carries it. `fuelTelemetrySeen` is already this shape, but it is cleared at the end of every
  -- flight because the flight statistics own it; the gate's question is whether this session has
  -- ever had telemetry, so these two are cleared on the FBL DISCONNECT edge instead, and a new
  -- craft re-earns them. The two assignments below are what makes that safe: they run before the
  -- reads, so the first pass of a returning session earns its latches from its own sensors. The
  -- tests are made only until the latch is set, since nothing else asks for their answers.
  local batteryReady = state.batteryTelemetrySeen == true
  if not batteryReady then
    batteryReady = state.fuelTelemetrySeen == true or (type(state.voltage) == "number" and state.voltage > 0)
    state.batteryTelemetrySeen = batteryReady
  end
  local rfReady = state.rfTelemetrySeen == true
  if not rfReady then
    rfReady = (type(state.lq) == "number" and state.lq ~= 0)
      or (type(state.rss1) == "number" and state.rss1 ~= 0)
      or (type(state.rss2) == "number" and state.rss2 ~= 0)
    state.rfTelemetrySeen = rfReady
  end
  
  local tasksDone = true
  if type(mspTotal) == "number" and type(mspDone) == "number" then
    tasksDone = (mspDone >= mspTotal)
  end

  local onconnectActive = false
  local onconnectProgress = nil
  local onconnectPendingTaskName = nil
  if EventsRuntime and type(EventsRuntime.isOnconnectActive) == "function" then
    onconnectActive = EventsRuntime.isOnconnectActive()
  end
  if EventsRuntime and type(EventsRuntime.getOnconnectProgress) == "function" then
    onconnectProgress = EventsRuntime.getOnconnectProgress()
  end
  if EventsRuntime and type(EventsRuntime.getOnconnectPendingTaskName) == "function" then
    onconnectPendingTaskName = EventsRuntime.getOnconnectPendingTaskName()
  end

  local onconnectDone = false
  if onconnectProgress and type(onconnectProgress.total) == "number" and type(onconnectProgress.done) == "number" then
    onconnectDone = (onconnectProgress.total > 0 and onconnectProgress.done >= onconnectProgress.total)
  end

  if onconnectActive and not onconnectDone then
    tasksDone = false
  end
  
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  local modelPrefsResolved = (session == nil)
    or session.modelPreferencesResolved == true
    or onconnectDone

  -- What has to be true before the dashboard is DRAWN:
  -- We require connection, battery telemetry, RF telemetry, UID resolution (`modelPrefsResolved`),
  -- and completion of onconnect tasks (`tasksDone`).
  -- Requiring `tasksDone` ensures the initial dashboard build is held until all onconnect tasks
  -- have completed and are no longer loading scripts via `loadScript()`. This prevents concurrent
  -- script loads from colliding with the LVGL scene build and blowing the instruction budget.
  --
  -- `startupComplete` keeps the audio on exactly the condition it had before.
  --
  -- A board whose MSP API version was refused is never ready, the soft timeout included: the
  -- splash stays up and says why, and the dashboard is not drawn for a board the suite does not
  -- talk to.
  local refused = type(runtimeState) == "table" and runtimeState.unsupportedApi == true
  local compiling = self._compileHolding == true
  local rawReady = connected and batteryReady and rfReady and modelPrefsResolved and tasksDone
    and not refused and not compiling
  local now = nowSeconds()

  -- Not counted while refused, so a refusal that is lifted (a fresh connect re-reads the version)
  -- does not find a soft timeout already run out.
  if connected and not rawReady and not refused then
    if not self.pendingSince then
      self.pendingSince = now
    end
  else
    self.pendingSince = nil
  end

  if rawReady then
    if not self.readySince then
      self.readySince = now
    end
  else
    self.readySince = nil
  end

  -- A flight that went on after a link loss (identityRestored, tasks/msp/runtime.lua) does not wait for
  -- the timeout: the startup reads cannot go out before the landing, and until the gate opens the start
  -- screen is up and no alert is spoken. Kept past the disarm, until the reads are through or the link
  -- goes again, so the landing finds the gate as the timeout leaves it.
  if not connected or rawReady then
    self._flightWentOn = nil
    self._flightFuelAt = nil
  elseif type(runtimeState) == "table" and runtimeState.identityRestored == true and batteryReady and rfReady then
    -- The guard of the fuel announcements below first: it has to be there when they open early.
    self._fuelFlightKept = true
    self._flightWentOn = true
  end
  local timeout = SPLASH_SOFT_TIMEOUT_SECONDS
  if self._flightWentOn then
    -- SmartFuel needs a moment longer than the link. Opened before, the first callouts would take the
    -- flight controller's raw figure, without the reserve, for the fuel that is left. An estimate that
    -- is not back by then is not waited for. Once open it stays open.
    local smart = session and session.smartfuel
    if type(smart) ~= "table" or type(smart.fuel) ~= "number" then
      self._flightFuelAt = nil
    elseif self._flightFuelAt == nil then
      self._flightFuelAt = now
    end
    -- One telemetry read more, so that the figure has reached `state.fuel`.
    local fuelBack = self._flightFuelAt ~= nil and (now - self._flightFuelAt) >= SPLASH_READY_HOLD_SECONDS
    timeout = self.connectionReady == true and 0
      or fuelBack and SPLASH_READY_HOLD_SECONDS
      or SPLASH_FLIGHT_FUEL_SECONDS
  end
  local softTimeoutReady = connected and not refused and not compiling and self.pendingSince ~= nil
    and (now - self.pendingSince) >= timeout
  -- The hold steadies a gate that flickers, and a flicker is a gate that has been open and has
  -- shut again. The FIRST time the conditions come true after the widget starts is not that:
  -- they have been false since boot and are now true. Spending the hold there costs a second of
  -- splash at the one moment the screen is being waited for.
  --
  -- `everReady` is therefore set where the gate CLOSES after having been open, and not where it
  -- opens. Set on the opening, the very next pass would weigh the full hold against a
  -- `readySince` one pass old and shut the gate again for the rest of it -- the dashboard would
  -- appear for one frame, vanish, and come back a second later.
  local holdSeconds = self.everReady and SPLASH_READY_HOLD_SECONDS or 0
  local ready = (rawReady and self.readySince ~= nil and (now - self.readySince) >= holdSeconds) or softTimeoutReady

  -- The theme's voltage bounds are part of what its scene is built from -- a gauge keeps the range
  -- it was built with -- and they move to the pack's bounds once a cell count is known, which
  -- clears the render key and builds the whole scene again. The battery test above can pass on a
  -- fuel reading alone, before this connection has heard a pack voltage or a cell count, so the
  -- first scene would be built on the theme's defaults and again a moment later.
  -- updateVoltageThemeConfig marks exactly that state (`_voltageBoundsPending`: the defaults in
  -- hand and no count, or a count guessed from the pack voltage that differs from the last one
  -- the cell count sensor gave), and the gate's FIRST opening waits for the count -- for at most
  -- five seconds from the moment everything else was ready, so a model that never reports
  -- a pack voltage still gets its dashboard. The wait overlaps the reconnect hold rather than
  -- adding to it, and a gate that is already open is never shut by it -- nor pays for it: an open
  -- gate skips the whole block.
  local unheldReady = ready
  if self.connectionReady ~= true then
    local boundsHold = (ready and rawReady and self._voltageBoundsPending == true
      and (now - self.readySince) < 5.0) == true
    if boundsHold then ready = false end
    if boundsHold ~= (self._boundsHold == true) then
      self._boundsHold = boundsHold
      if Log and type(Log.emitf) == "function" then
        if boundsHold then
          Log.emitf("rfsuite.widget", "debug", "first build waits for a cell count (in hand %s from %s, voltage bounds %s/%s)",
            tostring(self.state.batteryCellCount), tostring(self.state.batteryCellSource),
            tostring(self.state.themeConfig and self.state.themeConfig.v_min),
            tostring(self.state.themeConfig and self.state.themeConfig.v_max))
        elseif not rawReady then
          Log.emitf("rfsuite.widget", "trace", "cell count wait left: the gate shut")
        elseif self._voltageBoundsPending ~= true then
          Log.emitf("rfsuite.widget", "debug", "cell count in after %.1f s, first build goes ahead",
            now - (self.readySince or now))
        else
          Log.emitf("rfsuite.widget", "info", "no cell count after %.1f s, the dashboard is built on the theme's voltage bounds",
            now - (self.readySince or now))
        end
      end
      -- A wait that ran out on a guessed count: the cell count sensor did not answer, so the count
      -- it gave on an earlier connection is forgotten. Another flight controller on this model, or
      -- one that no longer sends the sensor, would otherwise hold every later connect for the full
      -- five seconds; the next connect waits again only once the sensor has answered. The guess is
      -- the one the wait was held on (updateVoltageThemeConfig), which also covers a guess from the
      -- voltage the last connection left behind, before any count of this one is in use.
      if not boundsHold and rawReady and self._voltageBoundsPending == true
        and self._voltageCellsGuessed == true and self.state.cellSensorCount ~= nil then
        if Log and type(Log.emitf) == "function" then
          Log.emitf("rfsuite.widget", "debug", "cell count sensor silent through the wait, its last count %s is forgotten",
            tostring(self.state.cellSensorCount))
        end
        self.state.cellSensorCount = nil
      end
    end
  end

  local t = (self.i18n and type(self.i18n.t) == "function") and self.i18n.t or nil

  local statusLine, standbyInfoKind = nil, nil
  if compiling then
    standbyInfoKind = "suite_loading"
    statusLine = compileStatusLine(self, t)
  elseif not connected then
    -- What the waiting screen found in the model's special functions (Standby.lookForDecoder) and a theme
    -- that is not on the card take the strip here and nowhere else: the line below it still says what the
    -- dashboard waits for.
    standbyInfoKind = self._standbyModule
      and self._standbyModule.stripNotice(self._standbyCache, self.zone.h, self._themeMissing) or "controller_missing"
    if _G.rfsuite.paths.moveFailed then
      statusLine = (t and t("app.restart_radio.move_failed_short")) or "Settings not moved: card full?"
    else
      statusLine = (t and t("widgets.dashboard.waiting_for_msp_link")) or "Waiting for MSP link"
    end
    self.batteryDialogState = "pending"
  elseif refused then
    standbyInfoKind = "api_unsupported"
    local fmt = (t and t("widgets.dashboard.api_unsupported"))
      or "MSP API %s not supported, needs Rotorflight 4.6+"
    statusLine = string.format(fmt, tostring(runtimeState.refusedApiVersion or "?"))
  elseif not tasksDone then
    standbyInfoKind = "suite_loading"
    local pDone = 0
    local pTotal = 0
    local showNumbers = false
    if onconnectProgress and onconnectProgress.total > 0 then
      pDone = onconnectProgress.done or 0
      pTotal = onconnectProgress.total or 0
      showNumbers = true
    end
    local headline = onconnectPendingTaskName and ONCONNECT_STEP_TEXT[onconnectPendingTaskName]
    if not headline then
      headline = (t and t("widgets.dashboard.loading_tasks")) or "Loading data..."
    end
    if showNumbers then
      local currentStep = math.min(pDone + 1, pTotal)
      statusLine = headline .. " (" .. tostring(currentStep) .. "/" .. tostring(pTotal) .. ")"
    else
      statusLine = headline
    end
  elseif not rfReady then
    standbyInfoKind = "receiver_telemetry_missing"
    statusLine = (t and t("widgets.dashboard.waiting_for_receiver_telemetry")) or "Waiting for receiver telemetry (1RSS/2RSS)"
  elseif not batteryReady then
    standbyInfoKind = "battery_telemetry_missing"
    statusLine = (t and t("widgets.dashboard.waiting_for_battery_telemetry")) or "Waiting for battery telemetry"
  elseif not ready then
    standbyInfoKind = "starting"
    statusLine = (t and t("widgets.dashboard.connected_starting")) or "Connected, starting dashboard..."
  elseif softTimeoutReady then
    standbyInfoKind = "partial_telemetry"
    statusLine = (t and t("widgets.dashboard.connected_partial_telemetry")) or "Connected with partial telemetry"
  end

  if self.state.standbyInfoKind ~= standbyInfoKind then
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.standby", "debug", "info line: %s to %s",
        tostring(self.state.standbyInfoKind), tostring(standbyInfoKind))
    end
    self.state.standbyInfoKind = standbyInfoKind
    -- The prerequisite caption belongs only to a loaded standby surface. Connection-state
    -- transitions continue to invalidate their own surfaces below; changing this standby-only
    -- value must not rebuild the normal dashboard when the feature is disabled or absent.
    if self._standbyModule ~= nil then
      self._standbyTexts = nil
      self.renderKey = nil
    end
  end

  -- Ahead of the gate, so that no pass finds it shut and the loss not noted, a pass stopped in between included.
  -- Begun only under a theme that is there: one loaded while the link is gone has not drawn a figure of this flight yet.
  local pageStands = false
  if not ready and (self.state.linkLostSeconds ~= nil
      or self._showsLostLink == true and self.connectionReady == true and self.theme ~= nil) then
    pageStands = utils.followLostLink(self, connected, refused, now)
  end
  if self.connectionReady ~= ready then
    if ready then pageStands = utils.lostPageStands(self) end
    local wasReady = self.connectionReady == true
    self.connectionReady = ready
    if not pageStands then
      self.built = false
      self.renderKey = nil
    end
    if ready then
      utils.endLostLink(self, "ready")
      widgetLog(self, utils.withResources("FBL connected and telemetry initialized"), "info")
      if self._flightWentOn then
        widgetLog(self, "The flight went on after a link loss; not waiting for the startup reads", "info")
      end
      if softTimeoutReady and not self._flightWentOn then
        widgetLog(self, "Splash soft-timeout reached; continuing without full startup prerequisites", "warn")
      end
      -- NOTE: do NOT call reloadPreferencesIfNeeded() here. The FBL
      -- reconnect-edge handler already cleared self.theme and self.built,
      -- which is sufficient to trigger a single fresh theme load in the
      -- next refresh() pass.  A redundant forced-reload here allocates a
      -- new modelPreferences table instance that races the concurrent MSP
      -- publisher reads, defeating the content-signature guard and causing
      -- multiple full scene teardowns in rapid succession (CPU limit crash).
      --
      -- The first dashboard build lands in a pass of its own: the invalidation
      -- above only marks the scene dirty, and the next STATE pass enqueues the
      -- build as a job -- see the dispatcher in widget.refresh.
    else
      -- Open, and shut again: from here on there is something to steady and the hold is paid.
      if wasReady then self.everReady = true end
      widgetLog(self, "FBL not ready yet", "info")
      -- Nothing is announced here. The gate shuts on `connected`, i.e. on the RF link, and a lost
      -- link is the radio's own announcement; a flight controller that stops sending with the
      -- link up never shuts it, and lib/audio.lua hears that case from the telemetry frames.
      --
      -- The skipped-frame count goes with the connection, as the tool's does when its telemetry
      -- stops being ready: after an armed flight the telemetry read stops while the link is down,
      -- so the last count would otherwise stand until the next read. That read resumes on the
      -- first pass the link is back, and the gate reopens no sooner than the ready hold after it,
      -- so the dropouts alert already starts its window from a fresh reading; this keeps the
      -- state from carrying the previous connection's count at all.
      if self.state then self.state.skippedFrames = nil end
      if self.audioState and DashboardAudio and type(DashboardAudio.resetConnectionState) == "function" then
        DashboardAudio.resetConnectionState(self.audioState)
      elseif self.audioState then
        self.audioState.initialized = false
        self.audioState.modelAnnounced = false
      end
      -- After an armed flight the telemetry read stops while the link is down, so the rescue
      -- state would stand as last read and pass for this connection's first reading. Dropped
      -- here, the first reading after the link returns is only recorded, as on the tool's path.
      if self.state then self.state.rescue = nil end
    end
  end

  -- For a theme to judge how fresh its figures can be. Off the MSP runtime's own mark, which a loss between two
  -- of these ticks moves as well. First, so that a pass stopped here leaves no time standing beside a lost link.
  local upAt = connected and runtimeState.linkUpAt
  state.linkSeconds = upAt and (now - upAt) // 1 | 0 or nil
  state.rfConnected = connected
  state.fblConnected = fblConnected
  state.connectionReady = ready
  -- Published because `connectionReady` is not the same question: it opens on the soft timeout
  -- while the connect chain is still running, and anything that must not compete with that chain
  -- for the single MSP queue needs to know when the chain is actually finished.
  self.state.tasksDone = tasksDone
  -- Kept apart from `ready` on purpose. Drawing may start before the connect chain has run;
  -- announcing the model may not, because the announcement needs the name that chain reads.
  -- This is the condition `ready` itself carried before the chain left the gate above, soft
  -- timeout included, so the audio path sees no change at all.
  -- The wait for a cell count above holds the scene only, not the announcement.
  local startupComplete = unheldReady and (tasksDone or softTimeoutReady)
  -- The fuel announcements of a flight that went on, sorted out before the announcements start and before
  -- that is noted, so a pass stopped in between does it again. Any other pass pays the two tests.
  local flightGoesOn = type(runtimeState) == "table" and runtimeState.identityRestored == true
  local audioState = self.audioState
  if (flightGoesOn or self._fuelFlightKept) and audioState then
    if flightGoesOn then
      -- Noted before anything is set for it, so a pass stopped here still finds its end to clear up.
      self._fuelFlightKept = true
      -- The same flight: its fuel level is not announced as that of a new connection.
      if startupComplete and self.startupComplete ~= true then audioState.seedInitialFuel = true end
    else
      -- Landed, or another loss. A seed no reading has used up must not silence the first level after it.
      audioState.seedInitialFuel = nil
    end
    if not flightGoesOn and not self._flightWentOn then
      -- Its end: the reads are through, or the link is gone.
      audioState.fuelEstimate = nil
      self.writesHeld, self.state.writesHeld = nil, nil
      self._fuelFromBoard, self._fuelRearmedAt = nil, nil
      self._fuelFlightKept = nil
    else
      -- The announcements open early in such a flight. Of the fuel figures only the flight controller's own SmartFuel can
      -- be judged that early: it keeps running through a loss. Its zero counts by itself, because with the reserve kept a
      -- pack that ran empty meanwhile never reads above zero again, which "battery empty" otherwise waits for after a loss.
      -- Any other figure waits (false) for the timeout the start screen otherwise waits for, also past a disarm: the
      -- suite's own estimate starts anew under load, and the raw figure can read zero over a pack that is not empty.
      -- From then on it is judged as after any connect.
      local waits = self.pendingSince == nil or (now - self.pendingSince) < SPLASH_SOFT_TIMEOUT_SECONDS
      -- What writes to the flight controller or erases on it from here, the menus' entries and the battery pick, waits for
      -- the same: the early opening is for what is shown and spoken.
      self.writesHeld, self.state.writesHeld = waits, waits
      -- Landed, and armed again before the flight controller has answered: its SmartFuel is not used without an answer, and
      -- the suite's own estimate starts in its place, under load. So that flight waits as long, from its arming on. Not on
      -- the ground, and not where the suite has estimated all along.
      local rearmedWaits = false
      if self._fuelFromBoard and not flightGoesOn and type(runtimeState) == "table" then
        if runtimeState.lastArmed ~= true then
          self._fuelRearmedAt = nil
        else
          self._fuelRearmedAt = self._fuelRearmedAt or now
          rearmedWaits = (now - self._fuelRearmedAt) < SPLASH_SOFT_TIMEOUT_SECONDS
        end
      end
      local smart = flightGoesOn and session and session.smartfuel
      local board = type(smart) == "table" and smart.board == true
      -- Also where it has given no figure: what follows a quick arming is the suite's own estimate all the same.
      if board then self._fuelFromBoard = true end
      if board and type(smart.fuel) == "number" then
        audioState.fuelEstimate = smart.fuel
      elseif waits or rearmedWaits then
        audioState.fuelEstimate = false
      elseif audioState.fuelEstimate ~= nil then
        -- The first judgement comes with this pass, as where the announcements open here, not an interval later.
        audioState.nextProcessAt = 0
        audioState.fuelEstimate = nil
      end
    end
  end
  self.startupComplete = startupComplete
  return ready, statusLine
end

local function readFirstNumber(names, fallback)
  if type(names) ~= "table" then
    return fallback
  end

  for i = 1, #names do
    local value = readValue(names[i], nil)
    if type(value) == "number" then
      return value
    end
    if type(value) == "string" then
      local numeric = tonumber(value)
      if type(numeric) == "number" then
        return numeric
      end
    end
  end

  return fallback
end

local function roundInt(value, fallback)
  if type(value) ~= "number" then
    return fallback
  end
  return math.floor(value + 0.5)
end

-- Flight statistics: this file no longer keeps them. They are recorded by
-- tasks/events/telemetry/flight_record.lua, which runs from the event runtimes in the widget
-- context, and published under rfsuite.session.flight -- so the record survives a model with no
-- dashboard on any screen, and a dashboard reads it instead of being the only thing that has it.
-- What is left here is the reading, below, plus the compatibility mapping at the end of this
-- file for a user theme that still reaches for the old flat field names.

-- The event history: what changed on the craft and when, newest last, for a theme that shows it
-- (`state.eventLog`). Each entry is `{ kind, value, text, level, time }`:
--
--   kind    "armed", "disarmed", "connected", "disconnected", "governor" or "esc"
--   value   the governor state index (rotorflight-firmware governor.h) for "governor", else nil
--   text    the speed controller's own verdict for "esc", already in the package's language;
--           nil for every other kind, which a theme names in its own words
--   level   1 information, 2 warning, 3 error -- lib/esc_status.lua's levels, which "esc" carries
--   time    the radio's clock as "HH:MM:SS", or "" on a radio that has none
--
-- Nothing here detects anything of its own. Each kind is noted where this file already acts on
-- the transition: the arm edge in updateDerivedFlightState, the flight controller's connect and
-- disconnect edges in the background work, and the governor and the speed controller after the
-- telemetry read that brought them. So an entry costs a table and a clock read on the pass that
-- has the transition, and a steady pass costs the two comparisons in noteReadingEvents.
--
-- The speed controller is the reading the theme already declared (`esc_status_live` in its
-- sources, as the snapshot resolves it); a theme that does not declare it gets no "esc" entries,
-- and nothing reads the two sensors for the history alone. The list is kept across connections:
-- the disconnect is itself an entry, and the next connection's entries follow it.
local EVENT_LOG_SIZE = 30

local function eventClock()
  if type(getDateTime) ~= "function" then return "" end
  local ok, dt = pcall(getDateTime)
  if not ok or type(dt) ~= "table" then return "" end
  return string.format("%02d:%02d:%02d", dt.hour or 0, dt.min or 0, dt.sec or 0)
end

local function noteEvent(state, kind, level, value, text)
  local log = state.eventLog
  if type(log) ~= "table" then
    log = {}
    state.eventLog = log
  end
  log[#log + 1] = { kind = kind, value = value, text = text, level = level, time = eventClock() }
  if #log > EVENT_LOG_SIZE then table.remove(log, 1) end
end

-- The two readings with no edge of their own elsewhere, on a pass that read them. A connection's
-- first governor state, once it was read, is taken as the starting point and noted only once it moves; the speed
-- controller's first verdict is noted, because it says which controller answered and how. A
-- verdict the controller repeats is noted once, and a pass that resolved none (no link, nothing
-- declared) leaves the last one standing. `stale`: the snapshot is not this read's, so it says nothing of the speed controller.
local function noteReadingEvents(state, stale)
  local governor = utils.Governor.reading(state)
  if governor ~= nil and governor ~= state.eventGovernor then
    if state.eventGovernor ~= nil then noteEvent(state, "governor", 1, governor) end
    state.eventGovernor = governor
  end
  local derived = not stale and state.derived
  local esc = derived and derived.esc_status_live
  if type(esc) == "string" and esc ~= "" and esc ~= state.eventEsc then
    state.eventEsc = esc
    noteEvent(state, "esc", tonumber(derived.esc_status_live_level) or 1, nil, esc)
  end
end

--- What this widget still keeps for itself across an arm edge, and the reading of what it does
--- not. The statistics and the flight clock come from the record; the fields below are the
--- dashboard's own, because they are about this widget's screen rather than about the flight:
--- `hadArmedFlight` holds the postflight page up while the link is down, `lastFlightEndingVoltage`
--- is the landing voltage a tile shows, and `lastDisarmAt` times the postflight switch.
--- `lastFlightEndingCells` is taken with the landing voltage: a tile that shows that voltage per
--- cell has to divide by the pack that landed, and the live count follows whatever pack is
--- plugged in after it.
---
--- This still uses the widget's own armed reading. That is deliberate: the record's arm edge is
--- the event runtime's, and these follow the screen, not the record.
local function updateDerivedFlightState(state)
  local wasArmed = state.wasArmed == true
  local isArmed = state.armed == true

  if isArmed and not wasArmed then
    state.lastFlightEndingVoltage = nil
    state.lastFlightEndingCells = nil
    state.hadArmedFlight = true
    -- An unanswered battery prompt ends with the arming: the pack is on the craft by then, and
    -- fullscreen during the flight and after it shows what it would show without the prompt.
    -- BATTERY in the quick menu still brings the picker back.
    local pick = state.batteryPick
    if pick then pick.pending = false end
    noteEvent(state, "armed", 1)
  elseif wasArmed and not isArmed then
    state.lastDisarmAt = nowSeconds()
    state.hadArmedFlight = true
    noteEvent(state, "disarmed", 1)
    -- Capture the ending (landing) voltage as the last known live voltage, and the cell count
    -- readTelemetry took with it: in this pass, before it reached the arm flags, or up to half a
    -- second ago where the disarm was taken between two reads (utils.takeDisarm, which reads the
    -- voltage itself where a read was due).
    if type(state.voltage) == "number" and state.voltage > 0 then
      state.lastFlightEndingVoltage = state.voltage
      local cells = tonumber(state.batteryCellCount)
      state.lastFlightEndingCells = (cells and cells > 0) and cells or nil
    end
  end

  state.prevArmed = wasArmed
  state.wasArmed = isArmed
end

--- Read the record. Once per pass, whatever the telemetry did: the flight clock advances on the
--- owner's wakeups, not on this widget's reads, and a tile showing the time should follow it.
---
--- The four scalars stay on `state` under the names they have always had, because `lib/audio.lua`
--- and the time objects read them there.
local function readFlightRecord(state)
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  local flight = type(session) == "table" and session.flight or nil
  if type(flight) ~= "table" then return end

  state.flight = flight
  state.flights = flight.flights or 0
  state.lastFlightSeconds = flight.lastSeconds or 0
  state.totalFlightSeconds = flight.totalSeconds or 0
  state.flightSeconds = flight.armed and (flight.seconds or 0) or (flight.lastSeconds or 0)

end
utils.readFlightRecord = readFlightRecord

local function loadDashboardLib()
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk, err = loadScript(_G.rfsuite.paths.core .. "/app/pages/settings/dashboard/lib.lua", mode)
  local ok, lib = false, nil
  if chunk then ok, lib = runWhole(chunk) end
  if not ok or type(lib) ~= "table" then
    widgetLog(nil, "dashboard settings library did not load: " .. tostring(chunk and lib or err), "error")
    return nil
  end
  return lib
end

local function loadDashboardEngine()
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk, err = loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/engine.lua", mode)
  local ok, engine = false, nil
  if chunk then ok, engine = runWhole(chunk) end
  if not ok or type(engine) ~= "table" then
    widgetLog(nil, "dashboard engine did not load, a declarative theme draws nothing: "
      .. tostring(chunk and engine or err), "error")
    return nil
  end
  return engine
end

local function parseThemePath(raw)
  if type(raw) ~= "string" or raw == "" then
    return "system", "default"
  end
  local slash = string.find(raw, "/", 1, true)
  if not slash then
    return "system", "default"
  end
  local source = string.sub(raw, 1, slash - 1)
  local folder = string.sub(raw, slash + 1)
  if source == "" or folder == "" then
    return "system", "default"
  end
  return source, folder
end

-- A theme under the user directory is a file the pilot edits on the card, and nothing
-- precompiles or sweeps that tree: lib/precompile.lua walks the two shipped roots only, so a
-- .luac left beside an edited theme would be preferred whenever the two timestamps tie at the
-- two-second resolution a FAT card stores. It is read from source for the same reason
-- lib/sensors.lua reads a user simulated-sensor file from source. A shipped theme takes the
-- mode the suite publishes, like every other shipped module.
local function themeLoadMode(base)
  if base == USER_THEME_BASE then return "t" end
  return (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
end

-- The path of the theme `path` by `which` name (theme_api.lua): "files" says where its files stand, "canonical" what its
-- settings are kept under. The two differ for an installed theme in the place of a shipped one. The dashboard goes by the first
-- throughout, so where such a theme gives its place back, that is a change of theme like any other.
function utils.themePath(which, path)
  local ThemeApi = utils.themeApi or requireModule("widgets/dashboard/theme_api.lua")
  return ThemeApi and ThemeApi[which](path) or path
end

-- Behind the table, or nil, the folder in its two parts; and whether the radio's instruction limit met the file.
local function loadThemeInit(themePath)
  local source, folder = parseThemePath(themePath)
  local base = source == "user" and USER_THEME_BASE or SYSTEM_THEME_BASE
  local initChunk, initError = loadScript(base .. folder .. "/init.lua", themeLoadMode(base))
  if not initChunk then
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.theme", "debug", "%s has no init.lua: %s", tostring(folder), tostring(initError))
    end
    _G.rfsuite.notePartFailed()
    return nil, base, folder
  end
  local ok, initTable = (base == SYSTEM_THEME_BASE and runWhole or pcall)(initChunk)
  if not ok or type(initTable) ~= "table" then
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.theme", utils.themeFailRepeat and "debug" or "warn", "%s/init.lua did not load: %s",
        tostring(folder), tostring(initTable))
    end
    _G.rfsuite.notePartFailed()
    return nil, base, folder, not ok and isCpuLimitError(initTable)
  end
  return initTable, base, folder
end

-- The same for full screen, which reads it beside the load. Nil while one that was stopped is to be loaded again: that reads it later
-- in this very call, and one without an end would meet no limit the second time. The module the load brings has the mode taken anew.
function utils.fullscreenInit(self)
  if self._themeInitStopped and (self._themeLoadTries or 3) < 3 then return nil end
  return loadThemeInit(self.themePath)
end

-- The phases the widget computes, and for each one the phase it refines. A theme declares as
-- many of them as it wants to draw differently; a phase it does not declare resolves along this
-- chain, so `armed` falls back to the ground screen and `offline` to the post-flight one. A
-- theme that declares only the three original phases therefore draws exactly what it drew
-- before the other two existed, and needs no new file.
local PHASE_FALLBACK = {
  preflight  = false,
  armed      = "preflight",
  inflight   = false,
  postflight = false,
  offline    = "postflight",
}

-- The phase whose module a theme actually draws for `flightMode`. It walks the chain above
-- until the theme declares a module, and ends on the last phase of the chain when the theme
-- declares none -- which is the phase the shipped default theme has a file for, so the fallback
-- at the end of loadThemeModuleForState keeps resolving.
local function themeStateKey(declared, flightMode)
  local key = flightMode
  if PHASE_FALLBACK[key] == nil then key = "preflight" end
  -- One file for the ground and the flight, and the theme says that its scene may stay: nothing is loaded as the flight begins.
  if key == "inflight" and type(declared) == "table" and declared.inflightStays == true
      and type(declared.inflight) == "string" and declared.inflight ~= "" and declared.inflight == declared.preflight then
    key = "preflight"
  end
  while true do
    if type(declared) == "table" and type(declared[key]) == "string" and declared[key] ~= "" then
      return key
    end
    local fallback = PHASE_FALLBACK[key]
    if not fallback then return key end
    key = fallback
  end
end

-- The same answer for every phase at once, taken when a theme loads, so that a phase change
-- compares one lookup rather than walking the chain again on the pass that changes phase.
local function themeStateKeys(declared)
  local keys = {}
  for phase in pairs(PHASE_FALLBACK) do
    keys[phase] = themeStateKey(declared, phase)
  end
  return keys
end

-- The pilot's choice of what a box theme's tiles show (widgets/dashboard/fields.lua), put on the
-- phase module just loaded. The module is a fresh table on every load, so its `boxes` can be
-- replaced; the boxes themselves are not written to. A theme whose configuration holds no choice
-- for this phase -- every theme until the pilot makes one -- costs one walk of that small table
-- and never loads the catalogue. A `boxes` function is wrapped, so the choices are applied on
-- each build, where the engine calls it, and never per frame.
local Fields = nil
-- For a phase's `boxes` function another that answers the same boxes unsized, which is cheaper where only their readings are
-- asked for (finishThemeLoad). Kept by the function itself and not beside it in the module: a phase that puts its own
-- `boxes` there has none, and is asked in full.
_G.rfsuite.unsizedBoxes = _G.rfsuite.unsizedBoxes or setmetatable({}, { __mode = "k" })
local function applyFieldChoices(theme, phase, config)
  if type(theme) ~= "table" or type(config) ~= "table" or type(phase) ~= "string" then return end
  local boxes = theme.boxes
  if type(boxes) ~= "table" and type(boxes) ~= "function" then return end
  local prefix = "field_" .. phase .. "_"
  local any = false
  for k in pairs(config) do
    if type(k) == "string" and string.sub(k, 1, #prefix) == prefix then any = true; break end
  end
  if not any then return end
  if Fields == nil then Fields = requireModule("widgets/dashboard/fields.lua") or false end
  if not Fields then return end
  if type(boxes) == "table" then
    theme.boxes = Fields.apply(boxes, phase, config)
  else
    local function chosen(list)
      return function(zone, state) return Fields.apply(list(zone, state), phase, config) end
    end
    theme.boxes = chosen(boxes)
    local unsized = _G.rfsuite.unsizedBoxes
    if unsized[boxes] then unsized[theme.boxes] = chosen(unsized[boxes]) end
  end
end

-- Runs a file of the theme in `folder` with what the suite hands a theme (theme_api.lua). Called protected and
-- as a whole: a stop at the instruction limit in here is one in the theme's file, and leaves nothing else behind.
-- A theme that takes nothing is run also where the card does not give that module.
function utils.runThemeFile(chunk, folder)
  local ThemeApi = utils.themeApi or requireModule("widgets/dashboard/theme_api.lua")
  return chunk(ThemeApi and ThemeApi.of(folder))
end

-- Returns the theme module, the phase key it was resolved for, and the theme's own init table.
-- The caller keeps the last two so that a phase change can be told from a MODULE change without
-- reading init.lua off the card again: a phase that falls back to the module already on screen
-- must not tear the scene down and build it again for no visible difference.
--
-- `utils.themeStopped` says behind it that the radio's instruction limit met init.lua or the phase module, which is then not a
-- broken one: reloadActiveTheme asks for the theme again on a later tick. Not here, since behind a stop the call runs on without
-- a limit, and a file of the pilot's may not end.
-- `again`: a stopped file is asked for once more, so an installed theme keeps the shipped one's place until then.
local function loadThemeModuleForState(themePath, flightMode, again)
  local initTable, base, folder, stopped = loadThemeInit(themePath)
  utils.themeStopped = stopped
  local stateKey = themeStateKey(initTable, flightMode)

  local stateScript = nil
  if initTable and type(initTable[stateKey]) == "string" and initTable[stateKey] ~= "" then
    stateScript = initTable[stateKey]
  end

  local scriptPath = nil
  if stateScript then
    scriptPath = base .. folder .. "/" .. stateScript
  else
    scriptPath = base .. folder .. "/widget.lua"
  end

  -- No other file is run of a theme whose init.lua was stopped, which has spent the limit, nor of an installed one in the place of
  -- a shipped one whose init.lua cannot be read: it has nothing to say which.
  local inPlace = utils.themePath("canonical", themePath) ~= themePath
  local chunk, loadError = nil, "init.lua"
  if initTable or not (inPlace or stopped) then chunk, loadError = loadScript(scriptPath, themeLoadMode(base)) end
  if chunk then
    local ok, theme = (base == SYSTEM_THEME_BASE and runWhole or pcall)(utils.runThemeFile, chunk, base .. folder .. "/")
    if ok and type(theme) == "table" and (
      type(theme.build) == "function" or
      type(theme.layout) == "table" or
      type(theme.boxes) == "table" or
      type(theme.boxes) == "function"
    ) then
      return theme, stateKey, initTable
    end
    loadError = ok and "not a theme module" or theme
    utils.themeStopped = not ok and isCpuLimitError(theme)
  end
  -- Told apart: no file of it that could be run, and one that failed.
  utils.themeFellBack = chunk == nil and "no file" or true
  _G.rfsuite.notePartFailed()
  -- Default has a screen of its own for the flight, whatever the theme says of its one file.
  if flightMode == "inflight" then stateKey = "inflight" end
  if inPlace and not (again and utils.themeStopped) then
    -- Its place goes back to the shipped one, which the next tick loads as another theme, in a call of its own.
    utils.themeApi.giveUp(themePath)
    utils.themeGivenUp = true
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.theme", "warn", "the installed theme %s did not load, the shipped one takes its place: %s", folder,
        tostring(loadError))
    end
  elseif Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.widget.theme", utils.themeFailRepeat and "debug" or "warn",
      "%s did not load, using the default theme: %s",
      tostring(scriptPath), tostring(loadError))
  end

  local fallbackPath = SYSTEM_THEME_BASE .. "default/" .. stateKey .. ".lua"
  local fallbackChunk = loadScript(fallbackPath, themeLoadMode(SYSTEM_THEME_BASE))
  if not fallbackChunk then
    fallbackChunk = loadScript(SYSTEM_THEME_BASE .. "default/preflight.lua",
                               themeLoadMode(SYSTEM_THEME_BASE))
  end
  if not fallbackChunk then
    if Log and type(Log.emitf) == "function" then
      Log.emitf("rfsuite.widget.theme", utils.themeFailRepeat and "debug" or "error",
        "no theme module for phase %s: the default theme did not load either",
        tostring(stateKey))
    end
    return nil, stateKey, initTable
  end
  local ok, theme = runWhole(fallbackChunk)
  if ok and type(theme) == "table" and (
    type(theme.build) == "function" or
    type(theme.layout) == "table" or
    type(theme.boxes) == "table" or
    type(theme.boxes) == "function"
  ) then
    return theme, stateKey, initTable
  end
  if Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.widget.theme", utils.themeFailRepeat and "debug" or "error",
      "the default theme did not load for phase %s: %s",
      tostring(stateKey), tostring(ok and "not a theme module" or theme))
  end
  return nil, stateKey, initTable
end

-- ---------------------------------------------------------------------------
-- Theme mode: a theme that draws its own fullscreen
-- ---------------------------------------------------------------------------
--
-- A theme opts in with `fullscreen = "theme"` in its init.lua. Fullscreen then builds that theme
-- at the fullscreen size as the base layer under the fullscreen views (widgets/dashboard/views.lua),
-- instead of opening on the quick menu, and the widget answers the page keys and RTN. A theme
-- that says nothing is fullscreen exactly as before: the menu, and no key.
--
-- Everything here runs on a fullscreen pass or on a pass of a widget whose theme opted in, never
-- on the zone pass of a theme that did not. The mode is therefore not taken where the theme is
-- loaded -- a theme load is also what the arm and disarm edges pay for -- but on the first
-- fullscreen pass after the theme on screen has changed, keyed on the theme module itself.

-- The helpers of the theme mode and of the zone views are local to this block, for the reason given
-- at the MSP tick's block above; only the names declared on the next line are visible after it.
local takeFullscreenMode, resolveThemeMode
do
-- Holds the theme module the mode was last taken for, without keeping a module that has since
-- been replaced alive until the next fullscreen pass.
local WEAK_VALUES = { __mode = "v" }

-- Where a theme's view may be shown, by the value of its `where`; a view that says nothing is a
-- fullscreen view.
local VIEW_PLACES = {
  fullscreen = { fullscreen = true },
  zone = { zone = true },
  both = { fullscreen = true, zone = true },
}

--- The views a free-form theme registers in its init.lua (`views`) for one place, "fullscreen"
--- or "zone", in the theme's order: `{ id, openWhen, load }`.
---
--- `load()` reads the view's module through the theme loader -- the theme's own folder, in the
--- theme's load mode -- and not through the suite's module loader, which resolves a path under the
--- suite's own folder, where a user theme's file is not. Nothing is read here. An entry without a
--- string `id` and `module`, or with a `where` that is none of the three, is left out.
local function themeViewList(initTable, base, folder, place)
  local declared = type(initTable) == "table" and initTable.views or nil
  if type(declared) ~= "table" then return nil end
  local list = {}
  for i = 1, #declared do
    local view = declared[i]
    local places = type(view) == "table" and VIEW_PLACES[view.where or "fullscreen"] or nil
    if places and places[place] and type(view.id) == "string" and view.id ~= ""
      and type(view.module) == "string" and view.module ~= "" then
      local path = base .. folder .. "/" .. view.module
      list[#list + 1] = {
        id = view.id,
        openWhen = view.openWhen,
        load = function()
          local chunk = loadScript(path, themeLoadMode(base))
          if not chunk then return nil end
          local ok, module = (base == SYSTEM_THEME_BASE and runWhole or pcall)(utils.runThemeFile, chunk, base .. folder .. "/")
          if ok and type(module) == "table" then return module end
          return nil
        end,
      }
    end
  end
  return list
end

-- The views in detail every theme has, by their ids.
local DETAIL_VIEWS = { detail_battery = "battery", detail_link = "link", detail_status = "status", detail_telemetry = "telemetry" }

--- What the theme on screen says in its init.lua about the views in detail, read once for each registry as one of them is first
--- asked for, and `load(name)`, which makes one of them, out of the theme's look (`look` in the init.lua). Nil while the init.lua
--- cannot be read: the radio's instruction limit may have met it, and what it says is then not known; whoever asks next tries again.
local function detailShared(self, registry)
  if registry.details ~= nil then return registry.details end
  local init, base, folder = utils.fullscreenInit(self)
  if init == nil then return nil end
  local set, state = {}, self.state
  local function look()
    local file = init.look
    if type(file) ~= "string" or file == "" then return nil end
    local chunk, reason = loadScript(base .. folder .. "/" .. file, themeLoadMode(base))
    local ok, answer = false, reason
    if chunk then ok, answer = (base == SYSTEM_THEME_BASE and runWhole or pcall)(utils.runThemeFile, chunk, base .. folder .. "/") end
    if ok and type(answer) == "function" then return answer end
    _G.rfsuite.notePartFailed()
    Log.emitf("rfsuite.widget.view", "warn", "the look %s%s/%s is not used: %s", base, folder, file,
      ok and "it answers no function" or type(answer) == "string" and answer or "it raises")
    return nil
  end
  registry.details = { init = init, pages = {}, load = function(name)
    local chunk, reason = loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/detail.lua",
      _G.rfsuite.loadMode or "bt")
    local ok, view = false, reason
    if chunk then
      if set.look == nil then set.look = look() or false end
      ok, view = runWhole(chunk, set, name, set.look or nil, state)
    end
    if ok then return view end
    _G.rfsuite.notePartFailed()
    Log.emitf("rfsuite.widget.view", "error", "detail_%s did not load: %s", name, tostring(view))
    return nil
  end }
  return registry.details
end

--- What the widget answers for a view its registry does not have (views.lua `find`): one of its own four views in detail
--- (theme_views/detail.lua) as `{ id, load }`, or nil. It is asked as such a view is opened, and not where the registry is
--- made: that pass is also the one that begins a flight, and for some themes it has little left of the instruction limit.
---
--- An id the theme's init.lua uses for a view of its own, wherever that one shows, stays the theme's, and with
--- `details = "x_"` in there the theme's view `x_battery` answers for `detail_battery`.
local function detailView(self, id, registry)
  local name = DETAIL_VIEWS[id]
  if name == nil or not self._fullscreenModeOf.ready then return nil end
  local shared = detailShared(self, registry)
  if shared == nil then return nil end
  local init = shared.init
  if type(init.views) == "table" then
    for i = 1, #init.views do
      if type(init.views[i]) == "table" and init.views[i].id == id then return nil end
    end
  end
  if type(init.details) == "string" then
    for i = 1, #registry do
      if registry[i].id == init.details .. name and registry[i].load then return { id = id, load = registry[i].load } end
    end
  end
  return { id = id, load = function() return shared.load(name) end }
end

--- `ctx.page(name)`: what one of the four views says, "battery", "link", "status" or "telemetry", as data for a theme that draws it
--- itself (theme_views/detail.lua says what a page is), or nil with a line in the log.
---
--- `list` is what the view belongs to: nil for the registry of the fullscreen views, else the views in the widget.
--- Only for the build of a theme's own view. That view stands on the stack while it is shown and at no other time, so the
--- readings the page needs beyond the theme's are read while it is (viewSnapshotSources), and it is built again when
--- what the page took once has changed (views.lua `viewKey`); both ask the entry's `pages`. The scene under the views is
--- also what a flight begins with, in a pass that has no room for this.
local function detailPage(self, name, list)
  local entry, held = self._viewBuilding, nil
  -- First of all, and until the page is there, the build counts as one to begin again: a stop in here can be caught by the
  -- theme, whose build then goes on without the page. `held`: a page asked for before this one has ended the build already.
  if entry ~= nil then
    held = entry.again
    entry.again = true
  end
  local registry = list or self._viewRegistry
  local known = type(name) == "string" and DETAIL_VIEWS["detail_" .. name] ~= nil
  if entry == nil or registry == nil or not known then
    if entry ~= nil then entry.again = held end
    Log.emitf("rfsuite.widget.view", "warn", known and "ctx.page(%s) is for the build of a theme's own view" or "ctx.page(%s): no such page",
      tostring(name))
    return nil
  end
  local shared = detailShared(self, registry)
  -- The init.lua of the theme on screen has been read before, so this is the instruction limit: raised as what it is, and the
  -- view is built again.
  if shared == nil then error("CPU limit", 0) end
  local module = shared.pages[name]
  if module == nil then
    -- Reading the page's code and building the view do not share a pass (viewJobStep): this build ends here, and the next
    -- pass begins it again. The mark says so as well, where the theme's build catches what is raised: no second page is read
    -- in this pass then, and nothing of this build is shown.
    if not held then
      module = shared.load(name)
      if module == nil then
        entry.again = held
        return nil
      end
      local ok, err = pcall(module.prepare)
      if not ok then
        _G.rfsuite.notePartFailed()
        error(err, 0)
      end
      shared.pages[name] = module
    end
    error("ctx.page: the view is built in the next pass", 0)
  end
  local pages = entry.pages or {}
  entry.pages = pages
  if not pages[name] then
    pages[name] = module
    pages[#pages + 1] = module
  end
  local ok, page = pcall(module.page, self.state)
  if ok or not isCpuLimitError(page) then entry.again = held end
  if not ok then
    -- A theme can catch it and go on without the page.
    _G.rfsuite.notePartFailed()
    error(page, 0)
  end
  return page
end

--- Take the fullscreen mode for the theme now loaded, and reset what belongs to the previous one.
--
-- init.lua is read again for its `fullscreen` key rather than kept from the load, once per theme
-- change and only on a fullscreen pass. The `ctx` handed to the previous theme is dropped with it,
-- since the keys a theme bound belong to that theme.
--
-- The same read takes the theme's `views`: the fullscreen view registry is made anew from the
-- core views and those of a free-form theme -- only a module that builds its own tree can draw a
-- view --, and a view of the previous theme's that is still on the stack is taken off it. The views in
-- detail come into it one by one, as they are opened (detailView).
takeFullscreenMode = function(self)
  local holder = self._fullscreenModeOf
  if holder == nil then
    holder = setmetatable({}, WEAK_VALUES)
    self._fullscreenModeOf = holder
    self._viewOnDemand, self._viewPage = detailView, detailPage
  end
  holder[1] = self.theme
  local initTable, base, folder = utils.fullscreenInit(self)
  local themeMode = type(initTable) == "table" and initTable.fullscreen == "theme"
  self._viewBase = themeMode and "theme" or nil
  self._declaredKeys = type(initTable) == "table" and initTable.keys or nil
  -- A theme that declares boxes has no build of its own to fill `ctx.keys` from, so the bindings
  -- the pilot chose on its Keys page are read here, with the manifest's, once per theme load.
  if themeMode and type(self.theme) == "table" and type(self.theme.build) ~= "function" then
    local KeyBindings = requireModule("widgets/dashboard/keys.lua")
    if KeyBindings and type(KeyBindings.themeBindings) == "function" then
      self._declaredKeys = KeyBindings.themeBindings(self.state and self.state.themeConfig, self._declaredKeys)
    end
  end
  local ready = self.connectionReady == true or self.flightMode == "postflight" or self.flightMode == "offline"
    or utils.showsLostLink(self)
  holder.ready = ready
  self._viewCtx = nil
  self._cachedFullscreenKey = nil
  local Views = viewsModule()
  if Views then
    -- The screen that waits for the link stays queued. The pass that lost the link queued it, and
    -- this one takes the mode again for that same loss. Dropped here, it would leave the pass to go
    -- on as a state pass under the dashboard still standing: with the link back by then, the
    -- reconnect's work and the getters of the whole dashboard share one call's instruction limit,
    -- and EdgeTX switches a widget off for good when a getter is stopped there. Known by its step,
    -- since a theme's view may carry the same name, and only with its key: one that was cleared since
    -- asks for a build under a key worked out afresh.
    local job, jobKey = self._job, self.renderKey
    Views.invalidate(self)
    if not ready and self._job == nil and job ~= nil and jobKey ~= nil
        and (job.step == splashJobStep or job.step == standbyJobStep) then
      self._job, self.renderKey = job, jobKey
      if self._traceOn then
        Log.emitf("rfsuite.widget.job", "trace", "%s kept: the full-screen mode was taken again while it was queued", job.kind)
      end
    end
    local themeViews = nil
    if ready and type(self.theme) == "table" and type(self.theme.build) == "function" then
      themeViews = themeViewList(initTable, base, folder, "fullscreen")
    end
    Views.register(self, themeViews)
  end
  -- What became of the work the previous theme ran was that theme's to draw. A phase change of
  -- the same theme keeps it.
  if holder.path ~= self.themePath then
    holder.path = self.themePath
    if Views then Views.forgetOutcomes(self) end
  end
end

--- The render key of the theme as the base layer, under the same 2 Hz throttle as the zone key.
---
--- It is computed at once, not at the next tick of the throttle, on the pass the base layer comes
--- back on screen -- entering fullscreen, or the last view closing over it. The key carries the
--- zone size, so the key the last tick left was computed for the other surface, and waiting for
--- the throttle would build the theme and then build it a second time within half a second. The
--- cached key is dropped whenever something else is on screen, which is what marks the return.
local function fullscreenThemeKey(self)
  local key = self._cachedFullscreenKey
  local now = nowSeconds()
  if key == nil or (now - (self._lastUIRefresh or 0)) >= 0.5 then
    self._lastUIRefresh = now
    local themeKey = utils.asNext(self, utils.themeKey)
    -- Its own prefix, so the fullscreen tree and the zone tree can never share a key across the
    -- transition: they are two trees at two sizes.
    key = "fs_theme|" .. tostring(themeKey)
    self._cachedFullscreenKey = key
  end
  return key
end

--- Restore the refresh wrapper chain when theme fullscreen is left.
-- Keys are routed by the widget's own refresh before jobs and connection splashes;
-- the wrapper still preserves the existing zone-view lifecycle underneath it.
local function themeModeRefresh(self, event, touchState)
  local ownRefresh = self._ownRefresh
  if event == nil or self._viewBase == nil then
    self.refresh = ownRefresh
    self._cachedFullscreenKey = nil
  end
  return ownRefresh(self, event, touchState)
end

--- The fullscreen pass of a theme-mode widget: put the key route in place, and resolve the
--- surface. Returns the view id and the render key, as views.resolve() does, with the base layer's
--- key where no view is on top.
resolveThemeMode = function(self, viewId, viewKey)
  if self.refresh ~= themeModeRefresh then
    self._ownRefresh = self.refresh
    self.refresh = themeModeRefresh
  end
  if viewId == nil then return nil, fullscreenThemeKey(self) end
  self._cachedFullscreenKey = nil
  return viewId, viewKey
end

-- ---------------------------------------------------------------------------
-- Zone views: a free-form theme's views that take the widget zone
-- ---------------------------------------------------------------------------
--
-- A view a free-form theme registers with `where = "zone"` or `"both"` replaces the theme's zone
-- picture while its `openWhen` holds -- a level, not an edge: it shows exactly as long as the
-- condition does, armed or not. It is display only. It is not on the view stack, it answers no
-- key, and it is built without a `ctx`, or with one that has `page` alone where the theme declares
-- version 2 of the contract, so it binds no press; a zone receives no touch anyway. One written for
-- version 1 may take any `ctx` for full screen.
--
-- None of this is reached by a declarative theme. The list is read by the scene build, in the
-- branch only a free-form theme's module takes, and the condition is asked by a `refresh`
-- wrapper that only a theme with zone views puts in place -- the same way the theme mode's key
-- route is installed -- so the zone pass of every other theme is the pass it was. The wrapper
-- only decides; a change of view is built by the scene job in the job slot, never inline.

-- The first of the theme's zone views, in its order, whose condition holds; nil for none.
local function pickZoneView(self)
  local list = self._zoneViews
  local Views = viewsModule()
  if list == nil or Views == nil then return nil end
  -- Only the page itself says that the link is lost.
  if self.state.linkLostSeconds ~= nil then return nil end
  for i = 1, #list do
    local entry = list[i]
    if not entry.failed and entry.openWhen ~= nil and Views.opens(entry, self) then return entry end
  end
  return nil
end

-- The render key of a zone view that is loaded: its module's own, and with it that of the pages it draws from.
local function zoneViewKey(self, entry)
  if entry.pages ~= nil then return viewsModule().viewKey(self, entry, entry.id) end
  return entry.loaded.renderKey(self.zone, self.state)
end

-- What the wrapper below does on a tick: take itself out once the theme that put it in place has
-- gone, or else ask which zone view shows and mark the scene for a rebuild when that, or the
-- view's own render key, has changed.
local function zoneViewTick(self)
  if self._zoneViews == nil or self._zoneViewsPath ~= self.themePath then
    self.refresh = self._zoneOwnRefresh
    self._zoneOwnRefresh = nil
    self._zoneViews = nil
    self._zoneViewsPath = nil
    if self._zoneView ~= nil then
      self._zoneView = nil
      self.built = false
    end
    return
  end
  if self.theme == nil or type(self.theme.build) ~= "function" then return end
  local view = pickZoneView(self)
  if view ~= self._zoneView then
    if self._traceOn then
      Log.emitf("rfsuite.widget.view", "trace", "in the widget: %s, before it %s%s", view and view.id or "the theme",
        self._zoneView and self._zoneView.id or "the theme", self._zoneViews.details and ", the suite's page let go" or "")
    end
    utils.closeZoneView(self)
    self._zoneView = view
    self._zoneViewKey = nil
    self.built = false
  elseif view ~= nil and view.loaded ~= nil and (view.pages ~= nil or type(view.loaded.renderKey) == "function") then
    local key = zoneViewKey(self, view)
    if key ~= self._zoneViewKey then
      self._zoneViewKey = key
      self.built = false
    end
  end
end

--- `widget.refresh` while the theme on screen has zone views.
---
--- The conditions are asked on the zone's own 2 Hz tick and on no other pass: the render key
--- throttle of the pass before moved `_lastUIRefresh`, and this pass sees that it did. So a zone
--- view comes and goes within half a second and a pass in between costs a comparison. The pass
--- that follows a theme load is a tick as well, since the load resets the throttle.
---
--- A fullscreen pass goes straight through: the theme mode's own wrapper may sit on top of this
--- one there, and puts this one back on the first pass without an event.
local function zoneViewRefresh(self, event, touchState)
  local ownRefresh = self._zoneOwnRefresh
  if event == nil and self._lastUIRefresh ~= self._zoneViewTick then
    self._zoneViewTick = self._lastUIRefresh
    utils.asNext(self, zoneViewTick)
  end
  return ownRefresh(self, event, touchState)
end

-- Put the wrapper in place, under the theme mode's where that one is on top.
local function installZoneViewRefresh(self)
  if self._zoneOwnRefresh ~= nil then return end
  if self.refresh == themeModeRefresh then
    self._zoneOwnRefresh = self._ownRefresh
    self._ownRefresh = zoneViewRefresh
  else
    self._zoneOwnRefresh = self.refresh
    self.refresh = zoneViewRefresh
  end
end

--- The module of the zone view the scene build draws, or nil for the theme itself.
---
--- The theme's `views` are read once per theme path, here: the first scene build of a free-form
--- theme after the path has changed. The view to show is decided then as well, so the first
--- frame is the right one, and from then on by the wrapper. A zone view's module is loaded when
--- it is first shown, through the theme loader; one that does not load is not asked for again.
zoneViewFor = function(self)
  if self._zoneViewsPath ~= self.themePath then
    local initTable, base, folder = loadThemeInit(self.themePath)
    local list = themeViewList(initTable, base, folder, "zone")
    if list ~= nil and #list == 0 then list = nil end
    if list ~= nil and type(initTable.contract) == "number" and initTable.contract >= 2 then
      list.ctx, list.key = { page = function(name) return detailPage(self, name, list) end }, zoneViewKey
    end
    self._zoneViews = list
    self._zoneView = nil
    self._zoneViewKey = nil
    if list ~= nil then installZoneViewRefresh(self) end
    -- Behind all of it: a call that is stopped on the way has the next one do it again.
    self._zoneViewsPath = self.themePath
    if list == nil then return nil end
    self._zoneView = pickZoneView(self)
  end
  local entry = self._zoneView
  if entry == nil then return nil end
  local view = entry.loaded
  if view == nil then
    view = entry.load()
    if type(view) ~= "table" or type(view.build) ~= "function" then
      widgetLog(self, "zone view '" .. tostring(entry.id) .. "' of the theme did not load", "warn")
      entry.failed = true
      self._zoneView = nil
      return nil
    end
    entry.loaded = view
  end
  if type(view.renderKey) == "function" then self._zoneViewKey = view.renderKey(self.zone, self.state) end
  return view
end
end -- of the block scoping the theme mode's and the zone views' helpers

-- A stored path is a selection only if it names a theme: an empty select is written as the
-- string "nil", and an absent one is empty or missing altogether.
local function selectedThemePath(value)
  if value and value ~= "" and value ~= "nil" then return value end
  return nil
end

-- Answers the path and the reason it was chosen; a reason beginning with `model_` means the
-- model's own theme answered.
local function resolveThemePathForState(dashboard, modelPrefs, flightMode, lib)
  -- `armed` and `offline` refine the ground and the post-flight screen rather than standing
  -- beside them, so they have no slot of their own: each resolves through the theme chosen for
  -- the phase it refines, and the Design page keeps the three selects it has. The answer below
  -- depends on the slot alone, so the memo is keyed on the slot too, and arming answers from it
  -- instead of resolving the same path again.
  local slotMode = flightMode
  if slotMode == "armed" then
    slotMode = "preflight"
  elseif slotMode == "offline" then
    slotMode = "postflight"
  end

  if themePathMemo.dashboard == dashboard
    and themePathMemo.modelPrefs == modelPrefs
    and themePathMemo.slotMode == slotMode then
    return utils.themePath("files", themePathMemo.chosen), themePathMemo.reason
  end

  local modelDashboard = modelPrefs and modelPrefs.dashboard or EMPTY_DASHBOARD
  -- The radio's and the model's override switches, and what an absent one means, are decided
  -- in one place (app/pages/settings/dashboard/lib.lua), which the theme settings read too.
  local modelOverride
  if lib and lib.modelOverridesActive then
    modelOverride = lib.modelOverridesActive(dashboard, modelDashboard)
  else
    modelOverride = modelDashboard.model_override == true
  end

  -- A theme declares preflight, inflight and postflight itself and switches between them, so
  -- the phase keys are overrides on top of the theme chosen for the context. They are read
  -- only while the per-phase option is on; with it off the context theme covers all three,
  -- and the keys keep their values for whoever turns the option back on.
  local key = nil
  local modelKey = nil
  if dashboard and dashboard.theme_per_phase == true then
    if slotMode == "inflight" then
      key = "theme_inflight"
      modelKey = "model_theme_inflight"
    elseif slotMode == "postflight" then
      key = "theme_postflight"
      modelKey = "model_theme_postflight"
    end
  end

  local chosen = nil
  local reason = nil

  -- The model's theme is a context of its own, so an unset phase override falls back to it
  -- and only an unset model theme reaches the global table. Without that step a per-model
  -- theme set for the ground alone was replaced by a global one the moment the aircraft went
  -- inflight, which is not what a select left at its default reads as.
  if modelOverride then
    if modelKey then
      chosen = selectedThemePath(modelDashboard[modelKey])
      if chosen then reason = "model_" .. modelKey end
    end
    if not chosen then
      chosen = selectedThemePath(modelDashboard.model_theme_preflight)
      if chosen then reason = "model_context" end
    end
  end

  if not chosen and key and dashboard then
    chosen = selectedThemePath(dashboard[key])
    if chosen then reason = "global_" .. key end
  end

  if not chosen then
    chosen = selectedThemePath(dashboard and dashboard.theme_preflight)
    if chosen then reason = "global_context" end
  end

  if not chosen then
    chosen = "system/default"
    reason = "default_fallback"
  end

  utils.themeReason = reason

  -- Where a phase has a theme of its own, all of them are asked of the card here, with the first answer for these settings,
  -- which is on the ground: none is left for the pass that begins the flight.
  if dashboard and dashboard.theme_per_phase == true
      and (utils.askedFor ~= dashboard or utils.askedForModel ~= modelDashboard) then
    for _, from in ipairs({ dashboard, modelDashboard }) do
      for _, name in ipairs({ "theme_inflight", "theme_postflight", "model_theme_inflight", "model_theme_postflight" }) do
        local path = selectedThemePath(from[name])
        if path then utils.themePath("files", path) end
      end
    end
    -- Behind it: a call that is stopped on the way has the next one ask the rest.
    utils.askedFor, utils.askedForModel = dashboard, modelDashboard
  end

  logGv("resolveTheme: mode=%s, modelOverride=%s, modelPreflight=%s, globalPreflight=%s, modelKey=%s, modelValue=%s, globalKey=%s, globalValue=%s => chosen=%s (%s)",
    tostring(flightMode), tostring(modelOverride),
    tostring(modelDashboard and modelDashboard.model_theme_preflight),
    tostring(dashboard and dashboard.theme_preflight),
    tostring(modelKey),
    tostring(modelKey and modelDashboard and modelDashboard[modelKey]),
    tostring(key), tostring(key and dashboard and dashboard[key]),
    tostring(chosen), tostring(reason))

  -- Question and answer in one assignment: a call stopped at the instruction limit between them would leave the last model's
  -- theme standing as the answer for this one.
  themePathMemo = { dashboard = dashboard, modelPrefs = modelPrefs, slotMode = slotMode, chosen = chosen, reason = reason }

  return utils.themePath("files", chosen), reason
end

-- After a flight the post-flight screen belongs to the model that has just flown, and the link
-- going -- the pack unplugged -- takes that model's preferences with it: the MSP runtime drops
-- them from the session together with the board's id, and a preferences reload in the
-- disconnected stretch has no id to load them by. So the theme the model's own preferences
-- resolve for the post-flight screen is kept on the widget while they are there, and answers for
-- the post-flight screens while they are not. The memo already holds the last model preferences:
-- reloadActiveTheme uses them for configuration as well, including a model that customizes the
-- radio's theme without choosing another one. Radio values still supply every setting the model
-- does not override. The connect edge drops both the path and the memo before the next model.
--
-- Preferences without a `dashboard` table cannot name a theme, and the disconnected stretch
-- produces exactly those: the Setup > Power pages create an empty table in the session when
-- there is none (getBatteryPrefs in app/pages/setup/power/battery/page.lua, and the alerts,
-- preferences and smartfuel pages alike), so one of them opened in the tool after the unplug
-- hands the widget a table that says nothing about the model that flew. Such a table counts as
-- no preferences here, on both sides: it neither clears the kept path nor stands in its way.
local function themePrefs(modelPrefs)
  if type(modelPrefs) == "table" and type(modelPrefs.dashboard) == "table" then return modelPrefs end
  return nil
end

local function noteModelTheme(self, dashboard, modelPrefs)
  if themePrefs(modelPrefs) == nil then return end
  local noted = self.modelTheme
  if noted and modelPrefs == noted.prefs and dashboard == noted.dashboard then return end
  local chosen, reason = resolveThemePathForState(dashboard, modelPrefs, "postflight", self.dashboardLib)
  local kept = nil
  if type(reason) == "string" and string.sub(reason, 1, 6) == "model_" then kept = chosen end
  if kept ~= (noted and noted.theme) then
    logGv("model theme kept for the post-flight screen: %s", tostring(kept))
  end
  -- The theme and the settings it is drawn with, in one assignment: a call stopped before it is asked again by the next pass, and
  -- one model's theme never stands beside another's settings.
  self.modelTheme = { theme = kept, prefs = modelPrefs, dashboard = dashboard }
end

local function themePathFor(self, dashboard, modelPrefs, flightMode)
  local noted = self.modelTheme
  if themePrefs(modelPrefs) == nil and noted and noted.theme and (flightMode == "postflight" or flightMode == "offline") then
    return utils.themePath("files", noted.theme)
  end
  return (resolveThemePathForState(dashboard, modelPrefs, flightMode, self.dashboardLib))
end

-- Releasing a theme nobody shows any more.
--
-- A theme's shared modules (a free-form theme's layout.lua and common.lua, its view kit, a
-- declarative theme's common.lua) are held in two places once loaded: the suite's module cache
-- (lib/require.lua) and a global of the theme's own, `__rfsuiteTheme<Folder><File>Module`, which
-- the module returns on its next load. Nothing else drops either, so a theme shown once used to
-- stay in memory until the Lua state ended. When a widget moves to a theme in another folder,
-- every theme folder that no dashboard widget in this state uses -- on screen, or chosen for any
-- of the three phase slots -- is released: its module cache entries and the globals named after
-- them. The next load of that theme reads it from the card again, as its first load did.
--
-- Dropping the two roots is all this does. A tree on screen, a view, or a settings page loaded
-- in this state (the tool hosted in the widget) keeps the module it already holds, and that copy
-- stays valid for as long as it is held. `default` is never released: the shared objects of every
-- declarative theme (widgets/dashboard/objects/) draw with its common.lua, and its phase modules
-- are the fallback when another theme fails to load.
--
-- The widgets that count as users are kept in `rfsuite.dashboardWidgets`, beside the module cache
-- they guard, and not in a local of this file: every dashboard widget runs this file anew
-- (WIDGETS/rfsuite/app.lua loads it per instance), so a local would only ever see the widget that
-- owns it, while the module cache and the globals are shared by every widget in the state. Weak
-- keys: a widget the firmware has dropped no longer counts as a user.
local function liveWidgetRegistry()
  if type(_G) ~= "table" then return nil end
  _G.rfsuite = _G.rfsuite or {}
  local registry = _G.rfsuite.dashboardWidgets
  if type(registry) ~= "table" then
    registry = setmetatable({}, { __mode = "k" })
    _G.rfsuite.dashboardWidgets = registry
  end
  return registry
end
local THEME_SLOTS = { "preflight", "inflight", "postflight" }
local DEFAULT_THEME_FOLDER = SYSTEM_THEME_BASE .. "default/"

-- The module cache prefix of a theme path's folder, as the module loader normalises it.
local function themeFolderKey(themePath)
  local source, folder = parseThemePath(themePath)
  return (source == "user" and USER_THEME_BASE or SYSTEM_THEME_BASE) .. folder .. "/"
end

-- The global a theme module caches itself under, from its path: `@aerc/common.lua` caches as
-- `__rfsuiteThemeAercCommonModule`, `urban/layout.lua` as `__rfsuiteThemeUrbanLayoutModule` (a
-- leading `@` dropped, the folder cut at its first `-`, both words capitalised).
local function themeGlobalName(folder, file)
  local name = string.match(folder, "^@?([^-]+)")
  local base = string.match(file, "^([^/]+)%.lua$")
  if not name or not base then return nil end
  return "__rfsuiteTheme" .. string.upper(string.sub(name, 1, 1)) .. string.sub(name, 2)
    .. string.upper(string.sub(base, 1, 1)) .. string.sub(base, 2) .. "Module"
end

local function releaseUnusedThemes(self)
  local modules = type(_G) == "table" and _G.rfsuite and _G.rfsuite.modules or nil
  if type(modules) ~= "table" then return end
  local widgets = liveWidgetRegistry() or { [self] = true }
  local used = { [DEFAULT_THEME_FOLDER] = true }
  for w in pairs(widgets) do
    if w.themePath then used[themeFolderKey(w.themePath)] = true end
  end
  -- The modules of a theme that no widget shows, each with its folder. Mostly there are none, and what the widgets' other
  -- phases would load is then not asked: at the start that would be in the call that loads the first theme.
  local spare = nil
  for path in pairs(modules) do
    local base = nil
    if string.sub(path, 1, #SYSTEM_THEME_BASE) == SYSTEM_THEME_BASE then
      base = SYSTEM_THEME_BASE
    elseif string.sub(path, 1, #USER_THEME_BASE) == USER_THEME_BASE then
      base = USER_THEME_BASE
    end
    local slash = base and string.find(path, "/", #base + 1, true)
    if slash and not used[string.sub(path, 1, slash)] then
      spare = spare or {}
      spare[path] = string.sub(path, 1, slash)
    end
  end
  if spare == nil then return end

  local session = _G.rfsuite.session
  local sessionPrefs = type(session) == "table" and session.modelPreferences or nil
  for w in pairs(widgets) do
    local dashboard = (w.preferences and w.preferences.dashboard) or EMPTY_DASHBOARD
    local modelPrefs = w.modelPreferences or sessionPrefs
    for i = 1, #THEME_SLOTS do
      used[themeFolderKey(resolveThemePathForState(dashboard, modelPrefs, THEME_SLOTS[i], w.dashboardLib))] = true
    end
  end
  -- The slots above moved the resolver's one-entry memo; put back the answer this widget's next
  -- pass asks for.
  resolveThemePathForState((self.preferences and self.preferences.dashboard) or EMPTY_DASHBOARD,
    self.modelPreferences or sessionPrefs, self.flightMode, self.dashboardLib)

  local count = 0
  for path, folder in pairs(spare) do
    if not used[folder] then
      local module = modules[path]
      modules[path] = nil
      -- Only the global that holds this very module: the name is derived from the path, and two
      -- folders can derive the same one (`@aerc` and `@aerc-n` both give `Aerc`); a global that holds
      -- another table is not this entry's to drop.
      local global = themeGlobalName(string.match(folder, "([^/]+)/$"), string.sub(path, #folder + 1))
      if global and _G[global] == module then _G[global] = nil end
      -- The entry under the folder itself is what the theme was handed (theme_api.lua), no module.
      if #folder < #path then count = count + 1 end
    end
  end
  if count > 0 then
    utils.milestone("rfsuite.widget.theme", "released %d theme module(s) no widget uses", count)
  end
end

-- Everything reloadActiveTheme reads out of the per-model preferences sits under `dashboard`:
-- resolveThemePathForState above takes `model_override` and the `model_theme_*` keys, and
-- app/pages/settings/dashboard/lib.lua's getThemeConfig takes the `cfg_<theme>_*` keys. Comparing
-- that one flat table with a copy of it therefore decides whether anything a rebuild would read
-- has actually changed. Value by value and not as one sorted text: with three large themes on a
-- model the sorting alone took more than half of what a pass may cost.
local function modelDashboardMoved(self, modelPrefs)
  local now = type(modelPrefs) == "table" and (type(modelPrefs.dashboard) == "table" and modelPrefs.dashboard or EMPTY_DASHBOARD) or nil
  local was = self.lastModelDashboard
  local same = (now == nil) == (was == nil)
  if same and now then
    local extra = 0
    for key, value in pairs(now) do
      if was[key] ~= value then same = false break end
      extra = extra - 1
    end
    if same then
      for _ in pairs(was) do extra = extra + 1 end
      same = extra == 0
    end
  end
  if same then return false end
  local copy = now and {} or nil
  if now then for key, value in pairs(now) do copy[key] = value end end
  -- Said before the settings are noted as seen, and taken back where the reload stands noted or has begun: a call stopped in
  -- between would otherwise have seen the change and drawn nothing of it. The table compared last goes first as well, or the one
  -- from before, given again behind such a stop, would not be compared.
  self._modelMoved = true
  self.lastModelPreferences = false
  self.lastModelDashboard = copy
  return true
end

-- The helpers of the telemetry read are local to this block, for the reason given at the MSP tick's
-- block above; only the names declared on the next line are visible after it.
local countSharedPass, readTelemetry
do
-- Hoisted out of readTelemetry, which runs on the display's 2 Hz cadence: the per-pass cache
-- and the two helpers below were rebuilt each time, and they are almost everything the pass
-- allocates.
-- The cache is emptied in place rather than replaced, and it keeps the original rule that a nil
-- reading is read again within the same pass.
--
-- Module state is safe here because a pass runs to completion without yielding, so readTelemetry
-- is never entered again while it is running.
local sensorCache = {}
local telemetryTarget = nil
local telemetryChanged = false
-- The fields that have come since the link is up, kept on the state (utils.forgetReadings). A read without a link notes
-- none: it answers with zeros.
local telemetryHeard = nil

-- What the flight record has already read this pass.
--
-- The record runs from the event runtimes, which this widget drives at the top of its own pass,
-- so on a pass where it samples it has asked the sensors for most of the names below before
-- this read is reached -- and a second read of the same name inside one pass cannot answer
-- anything the first did not. Counting the pass for it is what lets it offer those readings and
-- what tells this pass's offer from the one before it; the offer's schema is
-- tasks/events/telemetry/flight_record.lua's.
--
-- The pass also tells the record its clock and whether this read falls due in it, so that the
-- record takes its samples on the passes that read rather than on a clock of its own that starts
-- at the arm and may sit in any phase of this read's.
local sharedRead = nil

--- Count this pass for the record, before the event runtimes are driven.
countSharedPass = function(now, reads)
  local session = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session
  if type(session) ~= "table" then
    sharedRead = nil
    return
  end
  local shared = session.telemetryRead
  if type(shared) ~= "table" then
    shared = { values = {}, pass = 0, at = -1 }
    session.telemetryRead = shared
  end
  shared.pass = shared.pass + 1
  shared.now = now
  shared.reads = reads
  sharedRead = shared
end

local function getSensor(name)
  if sensorCache[name] == nil then sensorCache[name] = Sensors.getValue(name) end
  return sensorCache[name]
end

local function setField(field, value)
  if value == nil then return end
  -- The value itself is the mark, ahead of the store: a pass can be stopped in between, and what stands then is not it.
  if telemetryHeard then telemetryHeard[field] = value end
  -- What is stored, not what a theme reads for a value not read (stateCompatMeta): a 0 that is sent is a reading.
  if value ~= rawget(telemetryTarget, field) then
    telemetryTarget[field] = value
    telemetryChanged = true
  end
end

-- Whether this read's arm flags are left untaken, because the MSP runtime still reads the model
-- as armed.
--
-- While the link is up the runtime reads armflags through lib/armed.lua on every logic tick and
-- keeps the answer in `lastArmed`, and this widget ticks it at the top of the very pass that reads
-- below -- ahead of the event runtimes, whose custom-telemetry drain publishes that sensor. So
-- when the runtime's current reading is armed and this read finds bit 0 clear, the sensor changed
-- between two reads of one pass: a frame the drain published in between, possibly one queued long
-- before, or a sensor that read 0 for that moment. (While the link is down the runtime does not
-- read at all and keeps its last answer; a disarmed reading taken then is a reading from a link
-- that is not there.)
-- Taking it would end the flight on this screen -- the phase drops to postflight and back, the
-- disarm is announced, the landing voltage and `lastDisarmAt` are stamped -- for a model that is
-- still flying. Left untaken, a real disarm is taken by the first read after the runtime's next
-- tick, which has read it by then.
-- The runtime also holds its last armed state while uncertain, until disarm is current or
-- uncertainty lasts FLIGHT_CONFIRM_SECONDS (5 seconds) with the link up.
--
-- One direction only. A reading of ARMED is always taken: the runtime's `false` is also what it
-- holds when no arm source has ever answered -- a simulator with no flight controller behind it is
-- one such case -- so it cannot overrule a reading that says the model is armed, and erring
-- towards armed is the safe side of that question.
--
-- One log line per run of untaken reads, not one per read.
local armFlagsRefusalLogged = false

local function armFlagsRefused(value)
  if type(value) ~= "number" then return false end
  local armedBit
  if bit32 then armedBit = bit32.btest(value, 1) else armedBit = value ~= 0 end
  local runtimeState = (not armedBit) and MspRuntime and type(MspRuntime.getState) == "function"
    and MspRuntime.getState() or nil
  if type(runtimeState) ~= "table" or runtimeState.lastArmed ~= true then
    armFlagsRefusalLogged = false
    return false
  end
  if not armFlagsRefusalLogged then
    armFlagsRefusalLogged = true
    local rssi = nil
    local rssiFn = _G.getRSSI
    if type(rssiFn) == "function" then
      local ok, reading = pcall(rssiFn)
      if ok then rssi = reading end
    end
    widgetLog(nil, string.format("arm flags %s not taken: the MSP runtime still reads armed (RSSI %s)",
      tostring(value), tostring(rssi)), "info")
  end
  return true
end

-- Inside this block, not at the top of the file: the chunk is close to Lua's limit of 200 locals.
local PackCells = nil

readTelemetry = function(state, audioState)
  if not (Sensors and type(Sensors.getValue) == "function") then return end
  -- Asked for again after a load that failed: without it there is no cell count, and so no low-voltage alert.
  PackCells = PackCells or requireModule("lib/pack_cells.lua")
  telemetryTarget, telemetryHeard = state, state.rfConnected == true and state.heard or nil
  telemetryChanged = false
  for name in pairs(sensorCache) do sensorCache[name] = nil end

  -- Seed the pass cache with what the record read in this same pass. Only this pass's stamp is
  -- taken, and only names the sensors actually answered for are in the table -- a name that
  -- answered nothing is absent, so it is asked for below exactly as it always was.
  local shared = sharedRead
  if shared and shared.at == shared.pass then
    for name, value in pairs(shared.values) do
      sensorCache[name] = value
    end
  end

  setField("rpm", getSensor("rpm"))
  setField("lq", getSensor("link"))
  -- Which sensor answered for `link`. The search path in lib/sensors.lua ends in 1RSS and
  -- 2RSS, and those carry an RSSI in dBm rather than a quality in percent, which is a
  -- difference a consumer of `lq` cannot see in the number alone.
  setField("lqSource", Sensors.active_paths and Sensors.active_paths.link)
  -- One look at the word the three stand in; the PID profile the flight record may have offered would not save it.
  local pid, rate, battery = Sensors.getProfiles()
  setField("profile", roundInt(pid or state.profile, state.profile))
  setField("rateProfile", roundInt(rate or state.rateProfile, state.rateProfile))
  setField("batteryProfile", roundInt(battery or state.batteryProfile, state.batteryProfile))
  -- Read once for both fields that carry it -- `armFlags` here, which the announcements speak, and
  -- `armed` further down -- so a reading armFlagsRefused leaves untaken is untaken for both.
  local armState = getSensor("armflags")
  local armTaken = armState
  if armFlagsRefused(armState) then armTaken = nil end
  setField("armFlags", roundInt(armTaken, nil))
  local armDisableFlagsValue = getSensor("armdisableflags")
  if type(armDisableFlagsValue) == "number" then
    setField("armDisableFlags", math.max(0, math.floor(armDisableFlagsValue + 0.5)))
    -- Whether they were read at all: 0 is "nothing in the way of arming" only then.
    state.armDisableSeen = true
  end
  local governorValue = getSensor("governor")
  if type(governorValue) == "number" and state.governorSeen == false then
    -- The first one is where the governor stands, for the history and the announcement, which may look only behind the next.
    -- Kept ahead of all else, since a pass can be stopped anywhere in between and the next one may read another.
    state.governorFirst = state.governorFirst or roundInt(governorValue)
    state.eventGovernor = state.eventGovernor or state.governorFirst
    if DashboardAudio then DashboardAudio.governorRead(audioState, state.governorFirst) end
  end
  setField("governor", roundInt(governorValue, nil))
  -- Whether it was read at all: 0 is a state of the governor, throttle off, only then. Behind the value, as a pass can be
  -- stopped in between and the value before it may be another model's.
  if type(governorValue) == "number" then state.governorSeen = true end
  -- The rescue state (rotorflight-firmware flight/rescue.h, 0 = off), for lib/audio.lua. The
  -- last reading, taken about TELEMETRY_READ_SECONDS (0.5 s) ago, on the ground one call more, because this runs
  -- only when a read is due, and nil while nothing answers. Assigned rather than set through setField,
  -- which never clears: the announcement speaks on a change between two readings, so neither a
  -- value held over from the last connection nor a 0 standing in for a sensor not found yet
  -- may pass for one. Nothing draws it, so it does not mark the telemetry as changed. Read only
  -- while one of its announcements is on (`rescueWanted`, set by lib/audio.lua), so a radio that
  -- never switches them on pays no sensor search for it.
  if audioState and audioState.rescueWanted then
    state.rescue = roundInt(getSensor("rescue"), nil)
  else
    state.rescue = nil
  end
  -- The effective governor mode, which is configuration rather than telemetry: the connect chain
  -- reads the stored mode and feature once over MSP (tasks/events/common/governor_config.lua). It is
  -- carried onto the state here so that an object needing it reads precomputed state, which is
  -- what the reactive sweep is allowed to do; reaching into the session from a render closure is
  -- not. Nil until the chain has answered, and a consumer has to cope with that.
  --
  -- Assigned even when nil, unlike every setField above, because the mode goes back to nil when a
  -- new board's read starts and setField never clears: without this the previous board's mode
  -- would stand for the rest of the session. The governor text objects and the urban theme decide
  -- on this field ahead of the live value, so a stale mode has them say a governor state the model
  -- is not in -- the same treatment the battery configuration gets below.
  local rfRoot = type(_G) == "table" and _G.rfsuite or nil
  local governorMode = utils.Governor.getEffectiveMode(rfRoot and rfRoot.session)
  if governorMode ~= state.governorMode then
    state.governorMode = governorMode
    telemetryChanged = true
  end
  setField("mcuTemp", roundInt(getSensor("temp_mcu"), nil))
  setField("escTemp", roundInt(getSensor("temp_esc"), nil))
  setField("bec_voltage", getSensor("bec_voltage"))
  setField("throttlePercent", roundInt(getSensor("throttle_percent"), nil))
  local currentValue = getSensor("current")
  local voltageValue = getSensor("voltage")
  local wattsValue = getSensor("watts")
  if type(wattsValue) ~= "number" and type(currentValue) == "number" and type(voltageValue) == "number" then
    wattsValue = voltageValue * currentValue
  end

  setField("current", currentValue)
  -- For the unplug pattern in lib/audio.lua, which takes the current as evidence.
  state.currentStopped, state.currentReadAt = Sensors.readingStopped("current", currentValue, state.currentStopped, state.currentReadAt)
  setField("watts", wattsValue)

  -- ESC load: the current as a share of the limit the speed controller is set to allow. Derived
  -- here beside the watts above rather than read from anywhere: one division on a pass that has
  -- both a limit and a reading, and a pair of comparisons on a pass that has neither.
  --
  -- Nil and not zero where the limit is unknown, and assigned rather than set through setField:
  -- a load of nought is a reading and "no limit on file" is not, and setField never clears, so a
  -- limit taken away again would leave its last percentage standing for the rest of the session.
  --
  -- The reading this pass produced and not the value kept from the last one, which is where this
  -- differs from `watts` above: watts is a figure the flight statistics record extremes of and is
  -- worth holding across a pass that answered nothing, while a percentage nobody records is
  -- better absent for that pass than a frame old.
  local escLimit = state.escCurrentLimit
  if type(escLimit) == "number" and escLimit > 0 and type(currentValue) == "number" then
    state.escLoad = currentValue / escLimit * 100
  elseif currentValue ~= nil or not _G.rfsuite.streamGone then
    state.escLoad = nil
  end
  setField("altitude", getSensor("altitude"))
  -- SmartFuel computes these two in this same Lua state and hands them over there
  -- (tasks/events/telemetry_bg/smart.lua), so neither has to travel out to a telemetry sensor
  -- and back in again. The sensor search stays behind the hand-over rather than instead of it:
  -- it answers for a value this state did not compute, and it is what carries the reading
  -- before SmartFuel has one -- on an older flight controller, and in the window before the
  -- pack voltage has settled.
  local smart = _G.rfsuite and _G.rfsuite.session and _G.rfsuite.session.smartfuel or nil
  if smart and smart.unavailable then
    -- Explicit absence clears the held display too; setField deliberately ignores nil.
    if state.fuel ~= nil or state.consumedMah ~= nil or state.fuelTelemetrySeen then telemetryChanged = true end
    state.fuel, state.consumedMah = nil, nil
    state.fuelTelemetrySeen = false
  else
    local handed, heard = smart and smart.consumption, telemetryHeard
    -- Not noted as sent by this connection: behind a short gap the hand-over can still be the last helicopter's.
    if handed then telemetryHeard = nil end
    setField("consumedMah", handed or getSensor("smartconsumption"))
    telemetryHeard = heard
    local fuel = (smart and smart.fuel) or getSensor("smartfuel") or getSensor("fuel")
    if type(fuel) == "number" then
      local f = fuel
      if f < 0 then f = 0 end
      if f > 100 then f = 100 end
      -- The figure first: a pass stopped in between would leave the old one standing for a reading.
      setField("fuel", f)
      state.fuelTelemetrySeen = true
    end
  end

  if type(voltageValue) == "number" then
    setField("voltage", voltageValue)
  end

  if type(armState) == "number" then
    -- STICKY, and cleared only on the reconnect edge below. `armed` starting false is
    -- indistinguishable from `armed` never having been read at all -- a model whose telemetry
    -- arm telemetry (Arming Flags, sensor 90, or System Status, sensor 120) is not selected reads nil
    -- here for ever and looks disarmed the whole time -- and
    -- anything that refuses while armed has to be able to tell those two apart, because failing
    -- open there means sending MSP to a flying helicopter. Set on a reading left untaken as well:
    -- the sensor answered.
    state.armedSeen = true
  end
  if type(armTaken) == "number" and bit32 then
    setField("armed", bit32.btest(armTaken, 1))
    state.armedTaken = true
  elseif type(armTaken) == "number" then
    setField("armed", armTaken ~= 0)
    state.armedTaken = true
  elseif type(armState) == "number" then
    -- Answered but refused: whatever `armed` holds is no longer this moment's arm state.
    state.armedTaken = false
  end

  -- Where the count in use came from is kept beside it: "sensor", "config", "board" or "voltage"
  -- (lib/pack_cells.lua). A count from the voltage is a guess; the last count the sensor gave is kept
  -- across connections (`cellSensorCount`, forgotten when a wait for it runs out), and a guess that
  -- differs from it holds the gate's first opening for the sensor's answer (updateVoltageThemeConfig).
  -- After the arm state of this pass, since a count is only given up on the ground. A disarm reading that was refused says
  -- neither, and `armed` is false until a reading is taken: a pack that is off then is judged with the next arm state.
  -- Logged when the count or its source changes, never per pass.
  local cellsBefore, cellSourceBefore = state.batteryCellCount, state.batteryCellSource
  local cells, cellSource = cellsBefore, cellSourceBefore
  local cellsSensed = getSensor("battery_cell_count")
  if PackCells and (cellsSensed ~= nil or not _G.rfsuite.streamGone) then
    local unsure = nil
    if type(armState) == "number" then unsure = type(armTaken) ~= "number" end
    cells, cellSource = PackCells.resolve(cellsSensed, voltageValue, cellsBefore,
      cellSourceBefore, state.armed == true, unsure)
  end
  setField("batteryCellCount", cells)
  state.batteryCellSource = cellSource
  if cellSource == "sensor" then
    state.cellSensorCount = cells
  elseif cellSource == "voltage" and cellsSensed == 1 then
    -- It has answered, with the one cell that is no count here: nothing to wait for.
    state.cellSensorCount = nil
  end
  if (state.batteryCellCount ~= cellsBefore or state.batteryCellSource ~= cellSourceBefore) and Log then
    if state.batteryCellSource == "voltage" then
      Log.emitf("rfsuite.widget", "debug", "cell count guessed from the pack voltage: %s (%s V, %s before)",
        tostring(state.batteryCellCount), tostring(voltageValue), tostring(cellsBefore))
    else
      Log.emitf("rfsuite.widget", "debug", "cell count from the %s: %s (%s before)",
        state.batteryCellSource == "sensor" and "cell count sensor"
          or state.batteryCellSource == "board" and "flight controller" or "flight controller's battery config",
        tostring(state.batteryCellCount), tostring(cellsBefore))
    end
  end

  -- Whether the pack the model came up with was full: judged once per connection by lib/audio.lua's
  -- *Pack Not Full* check, which takes it whether or not that announcement is switched on, and only
  -- READ here, from the audio state that latches it, to publish it for a theme the way
  -- `mainPowerLost` is published below. Not judged here: this read runs from the first pass of a
  -- connection, while the voltage it has can still be the previous pack's. Nil until judged, so a theme
  -- reading it with `== true` draws exactly what it drew before the verdict existed.
  if DashboardAudio and type(DashboardAudio.packVerdict) == "function" then
    state.packNotFull = DashboardAudio.packVerdict(audioState)
  end

  -- Published rather than computed here, because the announcement in lib/audio.lua decides the
  -- same question and a second reading of it would drift. The audio state is handed in as the
  -- memo the test needs, so the one piece of history behind it is cleared on the connection
  -- edges that already clear it and nowhere else. Plain assignment and not setField: this is
  -- derived from readings that have just been taken, not a reading of its own, and nothing about
  -- it should look to the rest of the pass like telemetry that changed. After the arm state, which
  -- the test reads: a pack falling at idle current counts as unplugged on its own only while disarmed.
  if DashboardAudio and type(DashboardAudio.mainPowerLost) == "function" then
    state.mainPowerLost = DashboardAudio.mainPowerLost(state, audioState)
  end
  -- After the two verdicts it goes by.
  state.cellsUnclear = PackCells ~= nil and PackCells.unclearNow(state, audioState)
  state.cellsCounted = PackCells and PackCells.countNow(state, audioState, cellsSensed) or nil

  local rss1 = readFirstNumber(RSS1_SOURCES, nil)
  -- Read past lib/sensors.lua, which takes no 0 from a stream that has ended for an answer.
  if rss1 ~= 0 or not Sensors.streamEnded() then setField("rss1", rss1) end
  local rss2 = readFirstNumber(RSS2_SOURCES, nil)
  if rss2 ~= 0 or not Sensors.streamEnded() then setField("rss2", rss2) end
  -- The transmitter's power, which only lib/audio.lua's TX power alert uses: read only while that
  -- alert is on (`txPowerWanted`, set by lib/audio.lua), so a radio that never switches it on pays
  -- no sensor search for it; this pass's reading or nil, assigned rather than set through setField,
  -- because nothing draws it. ui/home.lua reads it into the same field for the tool.
  if audioState and audioState.txPowerWanted then
    state.tpwr = getSensor("TPWR")
  else
    state.tpwr = nil
  end

  -- The readings only lib/audio.lua's link headroom and SNR alerts use, each read only while an
  -- alert that needs it is on (flags set by lib/audio.lua): the air rate under either flag, the
  -- antenna in use and the signal at the transmitter module under `linkHeadroomWanted`, the two
  -- signal-to-noise ratios under `linkSnrWanted`. So a radio that never switches one on pays no
  -- sensor search for them; this pass's reading or nil, assigned rather than set through setField,
  -- because nothing draws them. ui/home.lua reads the same ones into the same fields for the tool.
  local headroomWanted = audioState and audioState.linkHeadroomWanted
  local snrWanted = audioState and audioState.linkSnrWanted
  if headroomWanted or snrWanted then
    state.rfMode = getSensor("RFMD")
  else
    state.rfMode = nil
  end
  if headroomWanted then
    state.antenna = getSensor("ANT")
    state.trss = getSensor("TRSS")
  else
    state.antenna = nil
    state.trss = nil
  end
  if snrWanted then
    state.rsnr = getSensor("RSNR")
    state.tsnr = getSensor("TSNR")
  else
    state.rsnr = nil
    state.tsnr = nil
  end

  -- The skipped-frame counter, for the telemetry dropouts alert in lib/audio.lua: the last
  -- reading, taken about TELEMETRY_READ_SECONDS (0.5 s) ago, on the ground one call more, because this runs only
  -- when a read is due, or nil while nothing answers. Assigned rather than set through setField, because
  -- nothing draws it and a reading must not mark the telemetry as changed. Read only while that
  -- alert is on (`dropoutsWanted`, set by lib/audio.lua), so a radio that never switches it on pays
  -- no sensor search for it.
  if audioState and audioState.dropoutsWanted then
    state.skippedFrames = getSensor("skipped_frames")
  else
    state.skippedFrames = nil
  end

  if telemetryChanged then updateDerivedFlightState(state) end
  readFlightRecord(state)
end

-- The transmitter's battery for a theme that names `tx_battery` in its `sources`, or whose open view does. Asked on every
-- logic tick and not with the telemetry read, which stands still behind a flight while the transmitter goes on running, and
-- where the names change: the first build of a module that names it has the value, of one that does not none. A tick asks
-- `_txBatteryOn` alone, which a theme that names it sets.
local TX_BATTERY_SECONDS = 5
function utils.readTxBattery(self, now)
  local state, view = self.state, self._viewSourcesMemo
  if not (self._txBatteryNamed or (view and view.txBattery and view.list == self._snapshotSources)) then
    if self._txBatteryAt then self._txBatteryAt, state.txBattery = nil, nil end
    self._txBatteryOn = nil
    return
  end
  self._txBatteryOn = true
  if self._txBatteryAt and now - self._txBatteryAt < TX_BATTERY_SECONDS then return end
  local RadioStatus = requireModule("lib/radio_status.lua")
  local volts, percent, low
  if RadioStatus then volts, percent, low = RadioStatus.txBattery() end
  if self._traceOn then Log.emitf("rfsuite.widget", "trace", "transmitter battery: %s V, %s %%", tostring(volts), tostring(percent)) end
  state.txBattery = volts and { volts = volts, percent = percent, low = low } or nil
  -- Behind the value: a pass stopped above reads again.
  self._txBatteryAt = now
end

-- The arm flags of a disarm the MSP runtime has just read, or nil where they prove none. The runtime alone is
-- not enough: getValue() answers 0, disarmed, for a sensor in the moment its link goes, and an old row
-- can stand in for one that has stopped. armedReading() asks getSourceValue(), which keeps the value
-- and says whether it is current, which a row stays for about 20 s after its last frame; any source
-- that currently says armed wins there. The sensor the read above takes has to agree.
function utils.disarmFlags()
  if type(MspRuntime.armedReading) ~= "function" then return nil end
  local ok, armed, current = pcall(MspRuntime.armedReading)
  if not (ok and armed == false and current == true) then return end
  local value = Sensors and type(Sensors.getValue) == "function" and Sensors.getValue("armflags") or nil
  if type(value) ~= "number" or armFlagsRefused(value) or math.floor(value) % 2 ~= 0 then return end
  return roundInt(value, 0)
end

-- Takes such a disarm between two telemetry reads. `due`: a read was due and has stepped aside for it, so the pack's voltage,
-- which is the landing voltage from here on, is read by itself.
function utils.takeDisarm(state, flags, due)
  local volts = due and Sensors.getValue("voltage") or nil
  if type(volts) == "number" and volts > 0 then state.voltage = volts end
  state.armFlags = flags
  state.armedTaken, state.armed = true, false
  updateDerivedFlightState(state)
  readFlightRecord(state)
end
end -- of the block scoping the telemetry read's helpers

-- The readings that have no mark beside them saying whether they were read, each with what version 1 of the theme contract
-- says it is until then (stateCompatMeta). Not read is nil, which the suite draws as a dash.
utils.READINGS = {
  rpm = 0.0, current = 0.0, watts = 0.0, throttlePercent = 0, voltage = 0.0, bec_voltage = 0.0,
  escTemp = 0, mcuTemp = 0, altitude = 0.0, lq = 0.0, rss1 = 0.0, rss2 = 0.0, consumedMah = 0.0,
}

--- Forgets what the connection before has sent, at the start and with each new session: only what this one sends is shown.
--- What has come since the link is up stays: a figure that is the last one `state.heard` holds for it. The four numbers with a mark beside them are 0 until the mark
--- says that they were read, as the flight phase and the announcements reckon with them. Not at a link lost in flight:
--- that flight goes on, with its figures.
function utils.forgetReadings(state)
  local heard = state.heard
  if heard.voltage ~= rawget(state, "voltage") then
    -- The last pack's voltage stays for one use alone: the count the voltage bounds are guessed by until this one is read.
    state.voltageBefore = rawget(state, "voltage") or state.voltageBefore
  end
  for field in pairs(utils.READINGS) do
    if heard[field] ~= rawget(state, field) then state[field] = nil end
  end
  if rawget(state, "lq") == nil then state.lqSource = nil end
  if rawget(state, "current") == nil then state.escLoad = nil end
  state.profile, state.rateProfile, state.batteryProfile = nil, nil, nil
  state.lastFlightEndingVoltage, state.lastFlightEndingCells = nil, nil
  state.armFlags = 0
  state.armDisableSeen, state.armDisableFlags = false, 0
  state.governorSeen, state.governorFirst, state.governor = false, nil, 0
end

--- Says what a theme meets where a reading of `utils.READINGS` was not read. nil, but a theme that is not the suite's and
--- not written for version 2 of the contract goes on reading 0 (stateCompatMeta), as version 1 has promised: its functions
--- would raise on a nil. Where another theme takes over, its page stands until the next one is drawn, and reads 0 to its end:
--- `_zeroPage` says that such a page gives way (utils.asNext, utils.clear).
function utils.themeReadsZero(self, path, declares)
  local state = self.state
  if string.sub(path, 1, 7) ~= "system/" and (tonumber(declares and declares.contract) or 1) < 2 then
    if self._shmOn and not state.unreadIsZero then
      Log.emitf("rfsuite.widget.theme", "debug", "%s is written for version 1: a value not read is 0 for it", tostring(path))
    end
    state.unreadIsZero, self._zeroPage = true, nil
  elseif state.unreadIsZero then
    -- Not a second one on the way: the page that stands is the one its sources are for.
    self._zeroPage = { next = {}, sources = self._zeroPage and self._zeroPage.sources or self._snapshotSources or self.boxSources }
  end
end

--- Runs `fn(self, ...)`, which calls code of the next theme: the second half of its load, its key, the conditions, keys and sources of
--- its views, and each step of a job. While the page that gives way still stands, `fn` reads nil already and finds the readings made
--- for the next theme (`next`, from finishThemeLoad and each read behind it); behind it that page has its 0 and its own again.
--- Twice, as `fn` can be stopped anywhere or raise, and so can what follows it be stopped.
function utils.asNext(self, fn, ...)
  local page = self._zeroPage
  if not page then return fn(self, ...) end
  local state = self.state
  local derived = state.derived
  local function back() if self._zeroPage then state.unreadIsZero, state.derived = true, derived end end
  local ok, answer, second = pcall(function(...)
    state.unreadIsZero, state.derived = nil, page.next
    local ended, first, also = pcall(fn, self, ...)
    if ended then page.next = state.derived end
    back()
    if not ended then error(first, 0) end
    return first, also
  end, ...)
  back()
  if not ok then error(answer, 0) end
  return answer, second
end

--- The readings for the next theme, kept as fresh as those of the page that stands.
function utils.snapshot(self)
  DerivedSnapshot.build(self.state, self._snapshotSources or self.boxSources)
end

--- The key of the theme's scene, nil where it has none.
function utils.themeKey(self)
  local theme = self.theme
  if type(theme.renderKey) == "function" then return theme.renderKey(self.zone, self.state) end
  if self.dashboardEngine and (type(theme.layout) == "table" or type(theme.boxes) == "table" or type(theme.boxes) == "function") then
    return self.dashboardEngine.renderKey(self.state, self.boxSources)
  end
  return nil
end

local function computeFlightMode(state)
  local isArmed = state.armed == true
  local wasArmed = state.prevArmed == true

  -- Arming is not flight: the governor is not up and the throttle has not risen, so the phase
  -- is neither the ground screen nor the in-flight one. It is its own phase, and a theme that
  -- does not draw it separately resolves it back to the ground screen.
  if isArmed and not wasArmed then
    state.hadInflightFlight = false
    return "armed"
  end

  if isArmed then
    local governor = tonumber(state.governor)
    local throttle = tonumber(state.throttlePercent) or 0
    local rpm = tonumber(state.rpm) or 0
    local current = tonumber(state.current) or 0
    local governorActive = (type(governor) == "number" and governor >= 4 and governor <= 8)
    local governorDisabled = (governor == 100 or governor == 0)
    local directModeActive = governorDisabled
      and (
        rpm >= RPM_INFLIGHT_THRESHOLD_DIRECT
        or current >= CURRENT_INFLIGHT_THRESHOLD_DIRECT
        or throttle >= THROTTLE_INFLIGHT_THRESHOLD_DIRECT
      )
    if governorActive or throttle > THROTTLE_INFLIGHT_THRESHOLD or directModeActive then
      state.hadInflightFlight = true
    end

    -- Once we reached inflight in this armed session, stay inflight until disarm.
    if state.hadInflightFlight == true then
      return "inflight"
    end

    return "armed"
  end

  if state.hadInflightFlight == true then
    -- After the flight the link is what separates the two phases. While the board still
    -- answers, the summary stands beside a model that is live and can be armed again; once it
    -- stops answering, readTelemetry is skipped on purpose and every number on the screen is
    -- the last flight's. The two are the same picture only until a theme says otherwise, so
    -- `offline` falls back to the post-flight module.
    if state.rfConnected ~= true then
      return "offline"
    end
    return "postflight"
  end

  return "preflight"
end

-- Compatibility for a user theme that reads the record off `state` under its old flat names.
--
-- The record moved to rfsuite.session.flight and its field names went with it. A theme that has
-- always read `state.currentFlightMaxRpm` keeps working through the map below, which is built
-- from the record's OWN row list so that it cannot drift from the set. It is reached only for a
-- name that is not on the state table, which is no shipped theme and no code in this tree.
--
-- Deprecated: the record is `state.flight` for a theme, and rfsuite.session.flight for anything
-- outside the widget. See docs/reference/flight-statistics.md.
local compatNames = {}
local compatBuilt = false

local function buildCompatNames()
  if compatBuilt then return end
  compatBuilt = true
  local Record = nil
  if _G.rfsuite and type(_G.rfsuite.require) == "function" then
    local ok, mod = pcall(_G.rfsuite.require, "tasks/events/telemetry/flight_record.lua")
    if ok then Record = mod end
  end
  local rows = type(Record) == "table" and Record.stats or nil
  if type(rows) ~= "table" then return end
  for i = 1, #rows do
    local stat = rows[i]
    if stat.max then
      compatNames["currentFlightMax" .. stat.key] = { "current", "max" .. stat.key }
      compatNames["lastFlightMax" .. stat.key] = { "last", "max" .. stat.key }
    end
    if stat.min then
      compatNames["currentFlightMin" .. stat.key] = { "current", "min" .. stat.key }
      compatNames["lastFlightMin" .. stat.key] = { "last", "min" .. stat.key }
    end
  end
  -- The three older spellings without "Flight", which the record was also published under and
  -- which a theme is at least as likely to have copied as the longer ones.
  compatNames["lastMinVoltage"] = { "last", "minVoltage" }
  compatNames["lastMinBecVoltage"] = { "last", "minBecVoltage" }
  compatNames["lastMinLq"] = { "last", "minLq" }
end

local stateCompatMeta = {
  __index = function(state, key)
    local entry = compatNames[key]
    if entry == nil then
      if not rawget(state, "unreadIsZero") then return nil end
      -- nil in version 1 as well while SmartFuel says that it has none.
      local smart = key == "consumedMah" and _G.rfsuite.session.smartfuel
      return not (smart and smart.unavailable) and utils.READINGS[key] or nil
    end
    local flight = rawget(state, "flight")
    local record = flight and flight[entry[1]]
    return record and record[entry[2]]
  end,
}

function Runtime.new(zone, options)
  local dashboardLib = loadDashboardLib()
  local dashboardEngine = loadDashboardEngine()
  local prefs = loadPreferences()
  if prefs == nil then
    -- Not read: the declared defaults, marked so that no save writes them over the file. The file is tried
    -- again every 30 seconds (reloadPreferencesIfNeeded).
    local okDefaults, marked = false, nil
    if PreferencesModule and type(PreferencesModule.unreadDefaults) == "function" then
      okDefaults, marked = pcall(PreferencesModule.unreadDefaults, "not read")
    end
    prefs = (okDefaults and type(marked) == "table") and marked or { loadError = "not read" }
  end
  publishPreferencesToGlobal(prefs)
  local dashboard = (prefs and prefs.dashboard) or {}

  local widget = {
    zone = zone,
    options = options,
    dashboardLib = dashboardLib,
    dashboardEngine = dashboardEngine,
    preferences = prefs,
    preferencesLastLoadedAt = 0,
    -- When the radio's settings were last tried, while the read of them has failed.
    _settingsUnread = prefs.loadError ~= nil and nowSeconds() or nil,
    -- Instruction-budget reporting, see traceInstructionUsage above. The object count starts at
    -- 0 rather than at "unknown": before the first build this widget has put nothing on screen,
    -- so 0 is what the reactive sweep walks and the honest thing to print.
    _usagePeak = -1,
    _usageWindowPeak = -1,
    _usageReportAt = 0,
    _lastChildCount = 0,
    -- The pending job, at most one: { kind, step } or nil. See the job steps above and
    -- the dispatcher in widget.refresh.
    _job = nil,
    -- Consecutive raises per job kind; see JOB_FAULT_LIMIT.
    _jobFaults = {},
    -- The fullscreen views, see widgets/dashboard/views.lua: the stack of open views, nil when
    -- none is open; the base layer under it, `"theme"` for a theme that draws its own fullscreen
    -- (taken on the fullscreen pass, see takeFullscreenMode); and the view the last interactive
    -- pass resolved, which the job it enqueues is named after.
    _viewStack = nil,
    _viewBase = nil,
    _viewId = nil,
    _lastReloadSeqs = nil,
    _reloadPending = nil,
    themePath = "system/default",
    flightMode = "preflight",
    theme = nil,
    built = false,
    renderKey = nil,
    boxSources = {},
    state = {
      armed = false,
      -- Set the first time the arm sensor answers with a number, and never inferred from `armed`
      -- being false: see readTelemetry.
      armedSeen = false,
      -- A reading was taken into `armed` (not only answered and refused); lib/audio.lua's main
      -- power test reads the arm state only from a taken one.
      armedTaken = false,
      hadArmedFlight = false,
      hadInflightFlight = false,
      prevArmed = false,
      wasArmed = false,
      fblConnected = false,
      connectionReady = false,
      -- The event history (noteEvent above): a table from here on, never nil, empty until the first
      -- transition.
      eventLog = {},
      -- The flight log's battery prompt. A table from here on, never nil: see
      -- newBatteryPickState above.
      batteryPick = newBatteryPickState(),
      -- The effective governor mode, computed from the session in readTelemetry; nil until
      -- the connect chain has read the stored mode or found the governor feature off.
      governorMode = nil,
      -- The per-flight extremes are not here any more: they are the record's, under
      -- rfsuite.session.flight, and `state.flight` below points at it. The four scalars that
      -- follow are read from the record once per pass and kept under the names they have
      -- always had, because lib/audio.lua and the time objects read them here.
      flight = nil,
      flights = 0,
      heard = {},
      fuel = 0.0,
      batteryCellCount = 0,
      flightSeconds = 0,
      lastFlightSeconds = 0,
      totalFlightSeconds = 0,
      fuelTelemetrySeen = false,
      batteryTelemetrySeen = false,
      rfTelemetrySeen = false,
      -- The main pack is gone while the board is still answering, decided in lib/audio.lua and
      -- published here so a theme can draw it. False rather than nil before the first read: a
      -- theme asking the question before any telemetry has arrived is not being told yes.
      mainPowerLost = false,
      -- The pack plugged in was not full: true, false once judged full, nil until judged. Decided
      -- once per connection in lib/audio.lua and published by readTelemetry.
      packNotFull = nil,
      lastFlightEndingVoltage = nil,
      lastFlightEndingCells = nil,
      lastDisarmAt = nil,
      themeConfig = { v_min = 18.0, v_max = 25.2 },
      -- The defaults; the pilot's own come with each load of a theme (reloadActiveTheme).
      scheme = "light",
      units = { temperature = "C", altitude = "m" },
      fuelLevels = { low = 30, critical = 15 }
    },
    audioState = {
      initialized = false,
      nextAllowedAt = 0,
      modelAnnounced = false,
      lastFuelCallout = nil,
      lastValues = {
        arming_flags = nil,
        governor_state = nil,
        pid_profile = nil,
        rate_profile = nil,
        battery_profile = nil
      },
      pendingValues = {
        pid_profile = nil,
        rate_profile = nil,
        battery_profile = nil
      },
      lastEnabled = {
        governor_state = nil
      }
    },
    connectionReady = false,
    lastFblConnected = false,
    statusLine = "Waiting for MSP link",
    readySince = nil,
    mspAttached = false,
    mspLastTick = 0
  }
  utils.forgetReadings(widget.state)
  _G.rfsuite.dashboardStandbyOwnerSeq = (_G.rfsuite.dashboardStandbyOwnerSeq or 0) + 1
  widget._standbyElrsOwner = "standby:" .. tostring(_G.rfsuite.dashboardStandbyOwnerSeq)
  widget._standbyModuleOwner = "standby-module:" .. tostring(_G.rfsuite.dashboardStandbyOwnerSeq)

  -- Initialize i18n context for the widget using system locale. buildI18nContext is the same
  -- call the preferences reload makes after a language changed, so the widget's context is built
  -- from one place and not from two that can drift.
  widget.i18n = buildI18nContext()
  -- ensure renderers can access the same i18n via state
  if widget.i18n then
    widget.state.i18n = widget.i18n
  end

  -- The old flat names of the record answer through this, and the 0 a theme for version 1 of the contract reads for a value
  -- that was not read (stateCompatMeta): __index is reached only for a key the state table does not hold.

  -- The count the bounds are derived for, and whether it is a guess from the pack voltage rather
  -- than the cell count sensor's or the flight controller's count.
  local function resolveVoltageCellCount(state, batteryConfig)
    local cells = tonumber(state and state.batteryCellCount)
    if cells and cells > 0 then
      return math.floor(cells + 0.5), state.batteryCellSource == "voltage"
    end

    local sessionCells = tonumber(batteryConfig and batteryConfig.batteryCellCount)
    if sessionCells and sessionCells > 0 then
      return math.floor(sessionCells + 0.5), false
    end

    -- What is stored: a theme for version 1 of the contract reads 0 for a voltage not read, which would hide the one before.
    local voltage = tonumber(state and (rawget(state, "voltage") or state.voltageBefore))
    if type(voltage) == "number" and voltage > 0 then
      local packCells = requireModule("lib/pack_cells.lua")
      local implied = packCells and packCells.guess(voltage, batteryConfig) or 0
      if implied > 0 then return implied, true end
    end

    return nil
  end

  -- The pack bounds the flight controller's cell limits give for this cell count. The limits are read by the rule
  -- the count goes by (lib/pack_cells.lua), kept here since the bounds are asked for on every logic tick.
  local normalizeCellVoltage = nil
  local function normalizedVoltageBounds(cells, batteryConfig)
    if not normalizeCellVoltage then
      local packCells = requireModule("lib/pack_cells.lua")
      if not packCells then return cells * 3.3, cells * 4.2 end
      normalizeCellVoltage = packCells.cellVolts
    end
    local minCellVoltage = normalizeCellVoltage(batteryConfig and batteryConfig.vbatmincellvoltage, 3.3)
    local maxCellVoltage = normalizeCellVoltage(batteryConfig and batteryConfig.vbatmaxcellvoltage, 4.2)
    return cells * minCellVoltage, cells * maxCellVoltage
  end

  -- Whether the bounds in `config` were made from the cell limits in force: they may have been filled in before the flight
  -- controller's settings were read, or the pilot has changed a limit since. Without settings there is nothing to hold against
  -- them, as for a moment after a reconnect, and they stand.
  local function sameCellLimits(config, limits)
    return not limits or (config._limitMin == limits.vbatmincellvoltage and config._limitMax == limits.vbatmaxcellvoltage)
  end

  -- The bounds in `config` are the ones for this count and the limits in force.
  local function tagBounds(config, cells, limits)
    config._boundsCells = cells
    config._limitMin, config._limitMax = limits and limits.vbatmincellvoltage, limits and limits.vbatmaxcellvoltage
  end

  -- Defined once per widget rather than once per updateVoltageThemeConfig call: that function
  -- runs on every logic tick, and two fresh closures per tick is steady-state garbage in the
  -- shared Lua state.
  local function applyThemeConfig(self, nextConfig)
    local prev = self.state.themeConfig or {}
    local prevMin = tonumber(prev.v_min)
    local prevMax = tonumber(prev.v_max)
    local nextMin = tonumber(nextConfig and nextConfig.v_min)
    local nextMax = tonumber(nextConfig and nextConfig.v_max)

    local changed = (
      type(prevMin) ~= "number" or type(prevMax) ~= "number" or
      type(nextMin) ~= "number" or type(nextMax) ~= "number" or
      math.abs(prevMin - nextMin) > 0.01 or math.abs(prevMax - nextMax) > 0.01
    )
    if changed then
      self.built = false
      self.renderKey = nil
      self._cachedRenderKey = nil
      self._renderKeyCached = nil
      -- refresh() computes the render key under a 2 Hz throttle and hands on the cached key while
      -- it is closed, which is nil now; a scene queued under that would be built again once the
      -- throttle computed the real key. Opening it keys the scene on the new bounds in this pass.
      self._lastUIRefresh = 0
    end
    -- Last: a pass that is stopped before it finds the old bounds again, and marks the scene again.
    self.state.themeConfig = nextConfig
  end

  local function logVoltageThemeDecision(self, reason, cells, inMin, inMax, outMin, outMax)
    if not shouldLogAudio(self) then return end
    -- Whether `cells` is a guess from the pack voltage, set by updateVoltageThemeConfig beside it.
    local guessed = self._voltageCellsGuessed == true
    local key = table.concat({
      tostring(reason or "?"),
      tostring(cells or "x"),
      guessed and "g" or "k",
      tostring(inMin or "x"),
      tostring(inMax or "x"),
      tostring(outMin or "x"),
      tostring(outMax or "x")
    }, "|")
    if self._lastVoltageThemeDebugKey == key then return end
    self._lastVoltageThemeDebugKey = key
    widgetLog(
      self,
      "voltage theme normalize reason=" .. tostring(reason)
        .. " cells=" .. tostring(cells)
        .. " in=" .. tostring(inMin) .. "/" .. tostring(inMax)
        .. " out=" .. tostring(outMin) .. "/" .. tostring(outMax)
        .. (guessed and " (count guessed from the pack voltage)" or ""),
      "debug"
    )
  end

  local function updateVoltageThemeConfig(self)
    local currentConfig = self.state.themeConfig or {}
    -- The flight controller's battery settings, the cell limits among them, nil before they were read: looked up once here for
    -- everything below.
    local session = _G.rfsuite.session
    local batteryConfig = session and (session.batteryConfig or session.battery_config) or nil

    -- The steady-state pass allocates nothing. When the bounds in hand are already numeric,
    -- the four branches below that would end in a value-identical config -- custom bounds,
    -- no cell count, plausible bounds kept for the count they were derived for, or a
    -- normalization that lands on the bounds
    -- already held -- are decided here on the numbers alone, the existing table is kept, and
    -- only the (deduplicated, developer-gated) log line is still offered. Every path that can
    -- CHANGE a value falls through to the full copy below, so what the function computes is
    -- exactly what it computed before.
    local curMin = tonumber(currentConfig.v_min)
    local curMax = tonumber(currentConfig.v_max)
    -- Whether the bounds in hand are about to be rewritten by a count still on its way: the
    -- theme's unnormalized defaults with no cell count to normalize them yet, or bounds for a
    -- count guessed from the pack voltage that differs from the last count the cell count sensor
    -- gave (a part-charged 6-cell pack reads as 5 cells until the sensor answers).
    -- updateConnectionState holds the scene's first build on it. Set only on those outcomes
    -- below, so every other outcome of this call leaves it clear. A guess that matches the
    -- sensor's last count is not held, and a model with no such sensor is never held for a
    -- guess: nothing would ever replace it.
    self._voltageBoundsPending = nil
    self._voltageCellsGuessed = nil
    if curMin ~= nil and curMax ~= nil then
      if currentConfig._customVoltage == true then
        logVoltageThemeDecision(self, "custom-config", nil, currentConfig.v_min, currentConfig.v_max, curMin, curMax)
        return
      end
      local cells, guessed = resolveVoltageCellCount(self.state, batteryConfig)
      self._voltageCellsGuessed = guessed
      local sensorCells = self.state.cellSensorCount
      if guessed and sensorCells and cells ~= sensorCells then self._voltageBoundsPending = true end
      if not cells or cells <= 0 then
        if currentConfig._boundsCells == nil and math.abs(curMin - 18.0) <= 0.01 and math.abs(curMax - 25.2) <= 0.01 then
          self._voltageBoundsPending = true
        end
        logVoltageThemeDecision(self, "no-cells", cells, currentConfig.v_min, currentConfig.v_max, curMin, curMax)
        return
      end
      -- 6S with 3.0/4.2 V cell limits gives the very pair of the defaults: with a count it was derived for it is none.
      local boundsCells = currentConfig._boundsCells
      local isExactDefault = boundsCells == nil and math.abs(curMin - 18.0) <= 0.01 and math.abs(curMax - 25.2) <= 0.01
      local perCellMin = curMin / cells
      local perCellMax = curMax / cells
      local looksInvalidForCells = (
        perCellMin < 2.0 or perCellMin > 5.0 or
        perCellMax < 3.0 or perCellMax > 5.2 or
        perCellMax <= perCellMin
      )
      if (not isExactDefault) and (not looksInvalidForCells) and (boundsCells == nil
        or (boundsCells == cells and sameCellLimits(currentConfig, batteryConfig))) then
        logVoltageThemeDecision(self, "keep", cells, currentConfig.v_min, currentConfig.v_max, curMin, curMax)
        return
      end
      -- A normalization can land on exactly the bounds in hand: 6S with 3.0/4.2 V cell limits
      -- gives 18.0/25.2 V, the pair isExactDefault reads as an unnormalized default, so without
      -- this every pass would copy the table only to write the same two numbers back. The raw
      -- values are compared, not curMin/curMax, so bounds held as strings still get converted.
      -- The bounds in hand are then the ones derived for this count, and say so: a tag left at
      -- another count would let them stand if the count ever moved back to it.
      local nextMin, nextMax = normalizedVoltageBounds(cells, batteryConfig)
      if currentConfig.v_min == nextMin and currentConfig.v_max == nextMax then
        if boundsCells ~= cells or not sameCellLimits(currentConfig, batteryConfig) then tagBounds(currentConfig, cells, batteryConfig) end
        logVoltageThemeDecision(self, "normalize", cells, currentConfig.v_min, currentConfig.v_max, nextMin, nextMax)
        return
      end
    end
    local nextConfig = {}
    for k, v in pairs(currentConfig) do
      nextConfig[k] = v
    end
    nextConfig.v_min = tonumber(currentConfig.v_min) or 18.0
    nextConfig.v_max = tonumber(currentConfig.v_max) or 25.2

    -- If the user configured custom voltage values (in model or global preferences), respect them!
    if currentConfig._customVoltage == true then
      applyThemeConfig(self, nextConfig)
      logVoltageThemeDecision(self, "custom-config", nil, currentConfig.v_min, currentConfig.v_max, nextConfig.v_min, nextConfig.v_max)
      return
    end

    local defaultMin = 18.0
    local defaultMax = 25.2
    local cells, guessed = resolveVoltageCellCount(self.state, batteryConfig)
    self._voltageCellsGuessed = guessed
    local sensorCells = self.state.cellSensorCount
    if guessed and sensorCells and cells ~= sensorCells then self._voltageBoundsPending = true end
    if not cells or cells <= 0 then
      applyThemeConfig(self, nextConfig)
      if currentConfig._boundsCells == nil and math.abs(nextConfig.v_min - defaultMin) <= 0.01
        and math.abs(nextConfig.v_max - defaultMax) <= 0.01 then
        self._voltageBoundsPending = true
      end
      logVoltageThemeDecision(self, "no-cells", cells, currentConfig.v_min, currentConfig.v_max, nextConfig.v_min, nextConfig.v_max)
      return
    end

    local boundsCells = currentConfig._boundsCells
    local isExactDefault = boundsCells == nil and math.abs(nextConfig.v_min - defaultMin) <= 0.01
      and math.abs(nextConfig.v_max - defaultMax) <= 0.01
    local perCellMin = nextConfig.v_min / cells
    local perCellMax = nextConfig.v_max / cells
    -- Reconnect-safe: if configured bounds are implausible for detected cell count,
    -- treat them as stale defaults and re-derive from battery config.
    local looksInvalidForCells = (
      perCellMin < 2.0 or perCellMin > 5.0 or
      perCellMax < 3.0 or perCellMax > 5.2 or
      perCellMax <= perCellMin
    )
    -- Bounds this function derived carry the cell count they were derived for, and are derived
    -- again when the count moves, however plausible they still look per cell: a count inferred
    -- from a voltage that was still rising (11 for a 12S pack) gives bounds that pass the test
    -- above for the real count too, and the real count arriving half a second later has to
    -- replace them. So do other cell limits than those they were made from (sameCellLimits). Bounds with no count of their own are judged by that test alone, as before.
    if (not isExactDefault) and (not looksInvalidForCells) and (boundsCells == nil
        or (boundsCells == cells and sameCellLimits(currentConfig, batteryConfig))) then
      applyThemeConfig(self, nextConfig)
      logVoltageThemeDecision(self, "keep", cells, currentConfig.v_min, currentConfig.v_max, nextConfig.v_min, nextConfig.v_max)
      return
    end

    nextConfig.v_min, nextConfig.v_max = normalizedVoltageBounds(cells, batteryConfig)
    tagBounds(nextConfig, cells, batteryConfig)
    applyThemeConfig(self, nextConfig)
    logVoltageThemeDecision(self, "normalize", cells, currentConfig.v_min, currentConfig.v_max, nextConfig.v_min, nextConfig.v_max)
  end

  -- The second half of a theme load: the pilot's field choices on the module just loaded, the
  -- readings its boxes and declarations name, and the first snapshot of them. A switch of theme in
  -- the background work runs it on a later logic tick than the module's own (reloadActiveTheme): the
  -- two halves are the largest pieces of a theme switch, and in one widget call, beside the connect
  -- chain that brings a model's own theme in, they come near the instruction limit.
  local function finishThemeLoad(self, nextConfig)
    applyFieldChoices(self.theme, self.themeStateKey or self.flightMode, nextConfig)

    local sources = {}
    self._txBatteryNamed = nil
    if self.theme then
      local seen = {}
      -- A stopped list would leave the readings it names out until the next phase.
      local run = string.sub(tostring(self._themeShown), 1, 7) == "system/" and runWhole or pcall
      local function collect(boxes)
        local parsedBoxes = nil
        if type(boxes) == "function" then
          local ok, b = run(boxes, nil, self.state)
          if ok and type(b) == "table" then parsedBoxes = b end
          if not ok then _G.rfsuite.notePartFailed() end
        elseif type(boxes) == "table" then
          parsedBoxes = boxes
        end
        if not parsedBoxes then return end
        for i = 1, #parsedBoxes do
          local box = parsedBoxes[i]
          local src = box and box.source
          if type(src) ~= "string" and box and box.type == "text" and box.subtype == "governor" then
            src = "governor"
          end
          if type(src) == "string" and not seen[src] then
            seen[src] = true
            sources[#sources + 1] = src
          end
        end
      end
      -- A source a module reads without a box of its own naming it. Two shapes need this and
      -- neither can go through collect(): a free-form theme declares no boxes at all, so its
      -- closures see a snapshot holding only the fixed state fields; and a box that draws a
      -- session minimum or maximum beside its live value reads three sources through one
      -- `source` field. The list is the phase module's own, which is what makes it per phase --
      -- this runs again on every phase change that loads a module, and the module standing here is the one being
      -- drawn, so a source declared for the ground is not read in the air.
      local function collectDeclared(declared)
        if type(declared) == "function" then
          local ok, list = run(declared, nil, self.state)
          if not ok then _G.rfsuite.notePartFailed() end
          declared = (ok and type(list) == "table") and list or nil
        end
        if type(declared) ~= "table" then return end
        for i = 1, #declared do
          local src = declared[i]
          if src == "tx_battery" then
            -- No telemetry: utils.readTxBattery has it.
            self._txBatteryNamed, self._txBatteryOn = true, true
          elseif type(src) == "string" and src ~= "" and not seen[src] then
            seen[src] = true
            sources[#sources + 1] = src
          end
        end
      end
      -- Unsized where the theme offers that: what they read is all that is asked here, in the call that starts a flight and
      -- beside the telemetry read. The build works the sizes out.
      local boxes = self.theme.boxes
      collect(boxes ~= nil and _G.rfsuite.unsizedBoxes[boxes] or boxes)
      -- Header boxes stand in the same tree and their closures read the same snapshot.
      collect(self.theme.header_boxes)
      -- Declared before the pairs are completed below, so a declared half gets its other half.
      collectDeclared(self.theme.sources)
      -- A status and the severity of it are one reading used together: the text goes in the box
      -- and the level colours it, and a colour closure can read only what the snapshot carries.
      -- So naming either half of a pair declares both. The second one costs a cache read on the
      -- pass that already resolved the first rather than a second pair of sensor reads, and a
      -- theme that names no half of a pair reaches none of it. Each pair stands alone: asking for
      -- the reading on file does not also resolve the live one, or the other way about.
      for i = 1, #PAIRED_SOURCES do
        local pair = PAIRED_SOURCES[i]
        if (seen[pair[1]] == nil) ~= (seen[pair[2]] == nil) then
          local missing = (seen[pair[1]] == nil) and pair[1] or pair[2]
          seen[missing] = true
          sources[#sources + 1] = missing
        end
      end
    end
    self.boxSources = sources
    -- One immediate build, so a theme switch never leaves the new tree a tick of "--"
    -- staring at an empty snapshot.
    if DerivedSnapshot and type(DerivedSnapshot.build) == "function" then
      DerivedSnapshot.build(self.state, self.boxSources)
    end
    -- A telemetry read in this call has left the snapshot to this one, and a word of the speed controller can be gone by the next.
    if self.lastFblConnected == true then noteReadingEvents(self.state) end
    utils.readTxBattery(self, nowSeconds())
  end

  local function reloadActiveTheme(self, staged)
    -- What the standby screen's strip says of the theme before goes first: a load that is stopped says nothing.
    self._themeMissing = nil
    -- What had failed by the time this load began: with one more, the start of the flight loads the theme (performBackgroundWork).
    self._partsFailedAtLoad = _G.rfsuite.partsFailed
    -- Counted while the load runs and taken back where it ends. Left standing it says that this one was cut off on the way,
    -- and the next tick loads again: whatever the theme and its path say by then, they may belong to two different loads.
    -- Three times in a row at most, and only after a stop at the radio's instruction limit (performBackgroundWork).
    local tries = self._themeLoadTries or 0
    self._themeLoadTries, self._themeSourcesTries = (tries < 3 and tries or 0) + 1, nil
    -- A reload carried over from a telemetry read pass is answered by this one, whoever called
    -- it. Cleared before the load, so a load that raises is retried by the same tests as it was before, and behind the count,
    -- so one that is stopped here still is. So is the second half of a staged load: this load replaces the module it was for.
    self._themeReloadPending = nil
    self._themeSourcesPending = nil
    self._modelMoved = nil
    -- The wait for this link's UID read (see the pass below) holds for every caller, the
    -- constructor at the end of Runtime.new included: EdgeTX builds every dashboard again when it
    -- loads the screens' layout again -- a model selected, the screens edited -- and the link and
    -- the MSP runtime, which all dashboards on the radio share, carry on through that. An instance
    -- built while the read has no outcome resolves nothing; it has no theme, and its first pass
    -- takes the reload through the same wait. Below the line above, so a carried reload does not
    -- hold the splash back. Such an instance has not loaded a theme yet, so its first load is
    -- marked as a change of folder (`false`): the release below then drops what the widget it
    -- replaced held and no widget uses any more, as the constructor's own load would have led to.
    if MspRuntime and type(MspRuntime.isFblConnected) == "function"
      and type(MspRuntime.getState) == "function" and MspRuntime.isFblConnected() then
      local msp = MspRuntime.getState()
      if type(msp) == "table" and msp.uidReadSettled == false then
        self.theme = nil
        if self._themeFolder == nil then self._themeFolder = false end
        if self._shmOn then
          Log.emitf("rfsuite.widget.theme", "debug", "theme not resolved yet: the board's UID read has not settled")
        end
        self._themeLoadTries = nil
        return
      end
    end
    -- The first load of a dashboard created without its theme: what stands or is being built is the waiting screen.
    local starting = self._startLoad ~= nil
    local modelPrefs = self.modelPreferences or (type(_G) == "table" and _G.rfsuite and type(_G.rfsuite.session) == "table" and _G.rfsuite.session.modelPreferences) or nil
    local dashboardPrefs = (self.preferences and self.preferences.dashboard) or EMPTY_DASHBOARD
    local selectedTheme = themePathFor(self, dashboardPrefs, modelPrefs, self.flightMode)
    -- The same model that supplies the offline theme supplies its settings. The memo is already
    -- retained by noteModelTheme and is cleared on reconnect; it never enters the new session.
    if themePrefs(modelPrefs) == nil and (self.flightMode == "postflight" or self.flightMode == "offline") then
      modelPrefs = self.modelTheme and self.modelTheme.prefs
    end
    local nextConfig = {}
    if self.dashboardLib and self.dashboardLib.getThemeConfig then
      nextConfig = self.dashboardLib.getThemeConfig(self.preferences, utils.themePath("canonical", selectedTheme), {}, modelPrefs)
    end

    local hasCustomVoltage = (nextConfig.v_min ~= nil or nextConfig.v_max ~= nil)
    nextConfig.v_min = tonumber(nextConfig.v_min) or 18.0
    nextConfig.v_max = tonumber(nextConfig.v_max) or 25.2
    nextConfig._customVoltage = hasCustomVoltage

    local previousTheme = self._themeShown
    -- Another theme than the one asked for last has tries of its own, the model's behind the radio's among them.
    if selectedTheme ~= self.themePath then self._themeLoadTries = 1 end
    self.themePath = selectedTheme
    -- Before the new theme loads, so the one being left is not held beside it for longer than
    -- this widget still has it on screen. Only on a change of folder: a phase change within one
    -- theme, or a settings save, releases nothing, and pays one string comparison.
    -- The folder is noted behind the load and the one before is forgotten here, so after a load that is cut off the next one is
    -- a change of folder again, whichever theme it is for.
    local switching, folder = false, self._themeFolder
    if selectedTheme ~= self._themeFolderPath then
      folder = themeFolderKey(selectedTheme)
      switching = folder ~= self._themeFolder
      if self._themeFolder ~= nil and switching then releaseUnusedThemes(self) end
      if switching then self._themeFolder, self._themeFolderPath = false, nil end
    end
    self.state.themeConfig = nextConfig
    updateVoltageThemeConfig(self)
    -- The announcements' levels, for a theme to colour the same readings by. Resolved here, with
    -- the theme configuration and before the theme loads, because a box reads a level once when it
    -- is built: saving the announcement settings reloads the preferences, which tears the theme
    -- down and brings the next pass here. Read-only for the theme; a fresh table per reload.
    if DashboardAudio and type(DashboardAudio.alertLevels) == "function" then
      self.state.alerts = DashboardAudio.alertLevels(self.preferences and self.preferences.audio_events,
        self.audioState)
    end
    -- The colour scheme, the units and the battery's levels with them, for the same reason: saving one brings the next
    -- pass here.
    -- The module is kept once it could be read: this runs in the pass that starts the flight.
    local ThemeApi = utils.themeApi or requireModule("widgets/dashboard/theme_api.lua")
    utils.themeApi = ThemeApi
    if ThemeApi then self.state.scheme, self.state.units, self.state.fuelLevels = ThemeApi.choices(self.preferences) end
    -- The phase key, and the key every other phase resolves to for this theme, are kept so that
    -- the pass below can compare MODULES rather than phase names: a phase change that resolves
    -- to the module already on screen is not a reason to tear the scene down.
    local declares
    utils.themeFellBack, utils.themeGivenUp = nil, nil
    -- With nothing to draw the next logic tick asks for this load again, so a theme whose default
    -- fails too would put its lines into the ring ten times a second at every level. They are said
    -- at their own level once per theme and phase, and at debug on every retry until a theme loads.
    local failKey = tostring(selectedTheme) .. "|" .. tostring(self.flightMode)
    utils.themeFailRepeat = self._themeFailedFor == failKey
    -- A theme is not to meet a loss that has ended under the one before.
    if self._lostLinkOver then utils.dropLostPage(self) end
    local module, stateKey
    module, stateKey, declares = loadThemeModuleForState(selectedTheme, self.flightMode, switching and (self._themeLoadTries or 3) < 3)
    -- Default is in hand until the next tick, which asks for the path anew. None until then: full screen reads init.lua by it, at
    -- the top of a pass, and one that was stopped must not run again.
    if utils.themeGivenUp then self.themePath = nil end
    -- Default stands in for a theme that was stopped, and the next tick asks for that one again.
    local again = switching and utils.themeStopped and self._themeLoadTries < 3
    self._themeInitStopped = again and declares == nil
    -- What a theme has promised goes with its module, so a load that is stopped on the way leaves both. Off first: the
    -- promise of the one before is never the new one's.
    self._showsLostLink = nil
    -- A theme of the pilot's own may read the flight record under the names it carried before it
    -- moved to the session table. The mapping goes on HERE -- with the theme, in the same call,
    -- ahead of the build below that is the first thing to read it -- rather than on a later pass,
    -- where that first build would see nothing. A radio running the shipped themes never reaches
    -- this: the mapping answers every read of a key the state table does not hold, which is not
    -- free, and no shipped theme asks for one.
    if not self.flightCompat and parseThemePath(selectedTheme) ~= "system" then
      buildCompatNames()
      setmetatable(self.state, stateCompatMeta)
      self.flightCompat = true
    end
    -- By the theme that was chosen, also where Default stands in for its module: its own views go on asking the state. Not before
    -- the last try: the page that stands is the one before, and a stopped init.lua has not said which version it is written for.
    if not again then utils.themeReadsZero(self, selectedTheme, declares) end
    self.theme, self.themeStateKey = module, stateKey
    if self._zoneViews ~= nil then utils.dropZonePages(self) end
    if module ~= nil then self._startLoad = nil end
    -- A theme that says it shows a link lost in flight itself, with a module of its own that can: boxes cannot, and
    -- Default standing in for the theme has promised nothing.
    if declares ~= nil and declares.linkLost == true then
      self._showsLostLink = module ~= nil and type(module.build) == "function" and not utils.themeFellBack
    end
    self.themeStateKeys = themeStateKeys(declares)
    self._themeShown = utils.themeFellBack and "system/default" or selectedTheme
    -- The reason for the standby screen's strip, with the theme's folder, which is all that is known of it: Default is there in
    -- its place. Not in the pass that starts the flight, which has nothing to spare.
    if module ~= nil and utils.themeFellBack == "no file" and self.flightMode ~= "inflight"
        and ThemeApi and ThemeApi.missing(selectedTheme) then
      self._themeMissing = "theme_missing:" .. string.match(selectedTheme, "([^/]+)/*$")
    end
    -- A theme written for a newer suite is loaded like any other, and the pilot is told once (cells_notice.lua).
    -- One whose word stands while it is loaded again keeps it; one that has been told of loads nothing for it.
    local newer = self._newerTheme
    self._newerTheme = nil
    if declares ~= nil and declares.contract ~= nil and ThemeApi and ThemeApi.newer(declares.contract) then
      local told = _G.rfsuite.newerThemes
      if newer ~= nil and newer.path == selectedTheme then
        self._newerTheme = newer
      elseif told == nil or told[selectedTheme] ~= true then
        local CellsNotice = requireModule("widgets/dashboard/cells_notice.lua")
        if CellsNotice then CellsNotice.noteTheme(self, selectedTheme, declares.contract) end
      end
    end
    -- A word that still waited, with no line made for it: nobody else lets its file go.
    if newer ~= nil and self._newerTheme == nil and self._cellsTile == nil and _G.rfsuite.clearModule then
      _G.rfsuite.clearModule("widgets/dashboard/cells_notice.lua")
    end
    local failedBefore = utils.themeFailRepeat
    utils.themeFailRepeat = nil
    self._themeFailedFor = (self.theme == nil) and failKey or nil
    if self.theme == nil then
      if not failedBefore then
        -- The Session Logs ring keeps 100 characters of a line, so the path, the longest part, is last.
        widgetLog(self, "theme left nothing to draw, retried until one loads: " .. tostring(selectedTheme), "warn")
      end
    elseif switching then
      utils.milestone("rfsuite.widget.theme", "theme %s loaded for phase %s (%s, from %s)",
        utils.themeFellBack and ("system/default in place of " .. tostring(selectedTheme)) or tostring(selectedTheme),
        tostring(self.themeStateKey), tostring(utils.themeReason), tostring(previousTheme))
    elseif self._shmOn then
      Log.emitf("rfsuite.widget.theme", "debug", "theme %s, phase module %s, lua %d kB",
        tostring(selectedTheme), tostring(self.themeStateKey), utils.luaKb(self))
    end

    if not starting then self.built, self.renderKey = false, nil end
    -- The scene is to be keyed on the module this call has just loaded. refresh() copies the phase
    -- onto the state only at the top of a pass, and the 2 Hz throttle may hand back the key of the
    -- previous module; a scene queued under that key is built again once the throttle computes
    -- the new one. So the two fields refresh() copies are written here too, and the throttle is
    -- opened, which makes the next key computed the new module's. The cached key is left alone:
    -- the throttle overwrites it, and a surface that takes the throttle first falls back to it.
    self.state.flightMode = self.flightMode
    self.state.themePhase = self.themeStateKey or self.flightMode
    self._lastUIRefresh = 0
    -- A pending job may belong to the theme just torn down; drop it. The next STATE
    -- pass re-detects and enqueues a build against the new theme, in a pass of its own.
    -- And every job gets its tries back: what raised may have been the theme just replaced.
    -- Neither where none was: the waiting screen goes on, with the tries it has left.
    if not starting then self._job, self._jobFaults = nil, {} end

    -- Asked here and not in logGv alone: the call in which a flight begins runs this, and has little room. Not sampled yet
    -- while the widget is created, where logGv asks for itself.
    if self._shmOn ~= false then
      logGv("reloadActiveTheme: flightMode=%s, selectedTheme=%s, loadedTheme=%s, v_min=%.1f, v_max=%.1f, customV=%s",
        tostring(self.flightMode), tostring(selectedTheme), tostring(self.theme ~= nil),
        nextConfig.v_min, nextConfig.v_max, tostring(hasCustomVoltage))
    end

    -- Staged where the theme changes folder, which is where the shared modules of the new theme
    -- are read as well: the rest waits for the next logic tick, and refresh() queues no scene
    -- before it. A phase change within one theme loads its phase module alone, and runs through. An installed theme that has
    -- given its place back leaves the screen as it stands as well: the next tick loads the shipped one.
    if again or staged and (switching or utils.themeGivenUp) then
      self._themeSourcesPending = nextConfig
    else
      utils.asNext(self, finishThemeLoad, nextConfig)
    end
    if again then
      -- The next tick loads the theme instead of running the second half, before a scene is built: the count stands, so three
      -- times in all, and a change of folder is still one. Nothing is raised, so no tick is lost to the widget's pause. A change
      -- of phase within one theme leaves Default: it may begin a flight.
      if self._shmOn then
        Log.emitf("rfsuite.widget.theme", "debug", "theme %s was stopped at the instruction limit, try %d of 3",
          tostring(selectedTheme), self._themeLoadTries)
      end
      return
    end
    self._themeFolder, self._themeFolderPath = folder, selectedTheme
    self._themeLoadTries = nil
  end

  local function performBackgroundWork(self, isBackground)
    local now = nowSeconds()
    if self._lastWorkTick == now then return self.connectionReady end
    self._lastWorkTick = now

    if not self._lastLogicTick then self._lastLogicTick = 0 end
    -- A start, and not merely "not ready": with no flight controller present the gate below is
    -- false for as long as the radio is on, and paying the faster rate for that would be the
    -- whole steady state of a bench radio.
    local starting = (self.state.rfConnected == true) and (self.connectionReady ~= true)
    local logicTick = starting and LOGIC_TICK_STARTING_SECONDS or LOGIC_TICK_SECONDS
    local sinceLastTick = now - self._lastLogicTick
    if sinceLastTick < logicTick then return self.connectionReady end
    self._lastLogicTick = now

    -- Set event context to 'widget' before events wakeup
    if type(_G) == "table" then
      _G.rfsuite = _G.rfsuite or {}
      _G.rfsuite.session = _G.rfsuite.session or {}
      _G.rfsuite.session.event_context = "widget"
    end
    -- The announcements and SmartFuel's wake run on cadences of their own (0.25-0.6 s and 1.0 s),
    -- are independent of the telemetry read, and drift onto the read tick; on an arm or disarm
    -- edge they land there together with the drain, the edge runner and the read itself. So a
    -- pass that is going to read carries both to the next logic tick, the way a theme reload is
    -- carried further down.
    --
    -- Only where logic ticks come closer together than the read interval, because only there is
    -- the next tick one that does not read: where they are that far apart -- every pass of a scene
    -- build in between, or a widget called that rarely -- every tick reads, and carrying would put
    -- the work on the next read a whole interval later.
    --
    -- SmartFuel's wake runs inside the event runtime, before the connection state is updated and
    -- the read is decided below, so its flag is the same test on the state the previous pass left.
    -- At a link transition that can be one tick off in either direction, which moves the wake by a
    -- tick. The announcements run after the read and use the decision itself (see there).
    --
    -- For the announcements, and the second half of a staged theme switch, the first tick after a
    -- scene build counts as close as well: no tick runs while a build's passes are drawn, so this
    -- one finds a gap of seconds, but the next one follows a tick later again. Without it that call
    -- would read and run the announcements together -- after a connect the dashboard took only once
    -- a hosted tool was closed, with the first sensor searches on top. What that tick puts off is
    -- owed: where another build follows it, the first tick after that one runs it, rather than putting
    -- it off a second time, and on the ground a read due there steps aside (below). The flag below
    -- stays as it was: SmartFuel's wake and the Tune Advisor capture keep their own rule.
    local owed = self._carryOwed == true
    local afterBuild = self._builtSinceTick == true and not owed and sinceLastTick >= TELEMETRY_READ_SECONDS
    local closeTicks = sinceLastTick < TELEMETRY_READ_SECONDS or afterBuild
    if afterBuild and self._traceOn then
      Log.emitf("rfsuite.widget", "trace", "first tick after a build, %.1f s since the last: announcements wait a tick",
        sinceLastTick)
    end
    self._builtSinceTick = nil
    self._carryOwed = afterBuild or nil
    local carry = sinceLastTick < TELEMETRY_READ_SECONDS
      and (self.state.hadInflightFlight ~= true or self.state.rfConnected == true)
      and (now - (self._lastTelemetryReadAt or 0)) >= TELEMETRY_READ_SECONDS

    -- Ahead of the runtimes, because the record samples inside them: the count is what tells
    -- this pass's readings from the pass before it, and whether the read below is due is what
    -- lets the record sample on this pass rather than on one that does not read. Nothing between
    -- here and the read moves the read clock, so this is the test the read itself uses -- except
    -- on a pass the read steps aside on (below). The record has taken its sample by then, on time;
    -- the read that follows a pass later asks the sensors itself.
    local readDue = (now - (self._lastTelemetryReadAt or 0)) >= TELEMETRY_READ_SECONDS
    countSharedPass(now, readDue)
    local passNews = MspRuntime and MspRuntime.passNews
    local answersBefore, idBefore, answersNow, idNow, mspArmed = 0, nil, 0, nil, false
    if passNews then answersBefore, idBefore = passNews() end
    -- The identity a flight kept over a lost link: where it ends in this call, the board is asked anew who it is.
    local keptId = MspRuntime and type(MspRuntime.getState) == "function" and MspRuntime.getState().identityRestored == true
    tickMspRuntime(self, carry)
    if passNews then answersNow, idNow, mspArmed = passNews() end
    -- Whether this call has handed an MSP answer to whoever asked for it, and whether it was the flight controller's id.
    local answered = answersNow ~= answersBefore
    local idTaken = idBefore == nil and idNow ~= nil
    local wasArmed = self.state.armed == true

    local reloaded = (reloadPreferencesIfNeeded(self, false, isBackground) == true)
    self.state.zoneW = self.zone and self.zone.w or 0
    self.state.zoneH = self.zone and self.zone.h or 0
    local wasFblConnected = self.lastFblConnected == true
    local ready, statusLine = updateConnectionState(self)
    -- With the link itself, and not with the flight controller: one that was never identified has sent figures as well.
    -- Nor may the sensors go on answering for it; for one that was, they are reset further down. A flight, which has no
    -- identification between two losses either, keeps those that were found; what they answer says nothing about who sent
    -- it then, so a new session behind that trusts none of it.
    if self.state.rfConnected ~= true and next(self.state.heard) ~= nil then
      if not wasFblConnected then
        self._sensorsKept = self.state.armed == true or nil
        if not self._sensorsKept and Sensors and type(Sensors.reset) == "function" then Sensors.reset("link_lost") end
      end
      self.state.heard = {}
    end
    local isFblConnected = self.state.fblConnected == true
    
    -- Preserve postflight statistics when disconnected:
    -- Skip telemetry updates when we had an inflight flight and connection is lost,
    -- so that lastFlightMaxCurrent, lastMinVoltage, consumedMah etc. remain visible.
    -- Use hadInflightFlight instead of flightMode, because flightMode can jump to preflight
    -- when sensors go offline, while hadInflightFlight stays true until next session.
    local isPostflightOffline = (self.state.hadInflightFlight == true) and (self.state.rfConnected ~= true)
    if self._txBatteryOn then utils.readTxBattery(self, now) end

    -- The read is the largest piece of work of a pass, and EdgeTX asks the functions of the standing scene behind
    -- refresh() on the same instruction limit: a stop there is not caught by anything of ours and disables the
    -- widget. So where the call already carries another large piece, the read steps aside and runs in the next one:
    --   an event task's first call (Events.passTaken: the ondisarm flight log loads its modules and writes the card);
    --   an MSP answer, taken in and worked off;
    --   the disarm behind a flight that went on over a lost link, which has the board asked anew who it is;
    --   a theme load that has been carried off a read before, which the next call would find with a read again where
    --   the calls are half a second or more apart;
    --   the announcements, where they cannot be carried off the read: at such calls, and on the first tick after a
    --   second build.
    -- All but the first and that disarm only while the craft is disarmed and the MSP runtime reads it as that too: an arm, a
    -- disarm and the alerts in flight are read and told as early as ever, but for the id's call below. That disarm is taken in
    -- its call all the same, with the landing voltage and without the rest of the read (utils.takeDisarm).
    -- Never twice in a row, so the read is late by one call at most. Two calls are kept free of it whatever the call
    -- before did: that of the event task, once per disarm, and the one that takes in who the flight controller is,
    -- once per link. That answer follows right behind the one before it and has the model's settings read from the card. It is
    -- kept free also where an arm is decoded in it, so an arm is read one tick later there.
    -- A read made up for counts for the tick it was due in, so the ones behind it, and the record's samples, stay
    -- where they were.
    local readAsideBefore = self._readAside
    self._readAside = nil
    if readDue and not isPostflightOffline then
      local why = nil
      if EventsRuntime and type(EventsRuntime.passTaken) == "function" and EventsRuntime.passTaken() then
        why = "an event task took this call"
      elseif idTaken then
        why = "this call took in the flight controller's id"
      elseif not readAsideBefore and self._startLoad == true and self._themeReloadPending == true then
        -- Armed or not: a dashboard without a theme yet shows no reading.
        why = "the first theme load was carried to this call"
      elseif not readAsideBefore and keptId and self._disarmFlags ~= nil and MspRuntime.getState().identityRestored ~= true then
        why = "the board is asked anew behind the flight"
      elseif not readAsideBefore and not wasArmed and not mspArmed then
        if answered then
          why = "this call took in an MSP answer"
        elseif self._themeReloadPending == true or (self._themeSourcesPending and not closeTicks) then
          why = "a theme load was carried to this call"
        elseif self.startupComplete and not closeTicks then
          why = "the announcements run in this call"
        end
      end
      if why then
        readDue = false
        self._readAside = readAsideBefore or now
        if self._traceOn then
          Log.emitf("rfsuite.widget", "trace", "telemetry read steps aside: %s", why)
        end
      end
    end

    local readThisPass = false
    -- Whether this tick reads, and whether the one before did: the setup of in-flight tuning keeps its dearest step off both.
    self._readTickBefore, self._readLastTick = self._readLastTick, nil
    if not isPostflightOffline then
      if readDue then
        local due = readAsideBefore
        self._lastTelemetryReadAt = due and now - due < TELEMETRY_READ_SECONDS and due or now
        self._readLastTick = true
        readThisPass = true
        if self._traceOn then
          Log.emitf("rfsuite.widget", "trace", "telemetry read, phase %s", tostring(self.flightMode))
        end
        readTelemetry(self.state, self.audioState)
        -- The snapshot the reactive closures read, rebuilt on the same cadence as the
        -- telemetry read that feeds it -- probing is legal here and nowhere in the sweep.
        -- Not where the second half of a theme's load runs in this very call (below) and makes the new theme's first snapshot.
        -- Nor one for the new theme before that half has run.
        local halfHere = self._themeSourcesPending and not closeTicks and not readAsideBefore
        if not halfHere and DerivedSnapshot and type(DerivedSnapshot.build) == "function" then
          DerivedSnapshot.build(self.state, self._zeroPage and self._zeroPage.sources or self._snapshotSources or self.boxSources)
          if self._zeroPage and not self._themeSourcesPending then utils.asNext(self, utils.snapshot) end
        end
        -- Only once this connection's edge below has been taken, so its first entry is the
        -- connection itself and not a reading taken on the pass that found it.
        if self.lastFblConnected == true then noteReadingEvents(self.state, halfHere) end
      end
    end
    -- The MSP runtime reads the armed state on every logic tick, this widget up to half a second
    -- later, and not at all once the link is gone after a flight. A link lost in between left `armed`
    -- standing for good, and the screen that waits for the link hid the flight's summary. So a disarm
    -- the runtime has read (tickMspRuntime) is taken on the same pass, without the rest of the read, also
    -- where the link has gone since.
    if self._disarmFlags ~= nil and self.state.armed == true then
      utils.takeDisarm(self.state, self._disarmFlags, not readThisPass and self._readAside ~= nil)
    end
    if self.state.linkLostSeconds ~= nil then
      if self.state.armed ~= true then
        utils.endLostLink(self, "disarmed")
      elseif self.connectionReady == true then
        -- The gate has ended it as it opened, but for a pass stopped right there.
        utils.endLostLink(self, "ready")
      elseif isPostflightOffline then
        -- The flight goes on, and so does its record's clock; the read that copies it pauses without a link.
        utils.readFlightRecord(self.state)
      end
    end
    
    -- Update session values if available (from MSP)
    local session = _G.rfsuite and _G.rfsuite.session
    if session then
      local state, flights, dataflash, prefs = self.state, session.flightcount, session.dataflash, session.modelPreferences
      if type(flights) == "number" then state.flights = flights end
      if type(dataflash) == "table" then state.dataflash = dataflash end
      -- Copied even when nil, so a cleared configuration does not survive on the dashboard.
      state.battery_config = session.battery_config
      if type(prefs) == "table" then self.modelPreferences = prefs end
    end

    -- The speed controller's current limit, lifted off the per-model store once per table rather
    -- than once per pass: a reload replaces the table, so the identity test above is what says
    -- the figure may have moved, and a steady-state pass pays one comparison. Reading the store
    -- itself here would be two table lookups and a tonumber on every pass for a value that
    -- changes when a pilot changes it and at no other time.
    --
    -- Both routes the preferences arrive by end in this reference: the widget's own disk read,
    -- and the connect chain leaving the table on the session.
    if self._escLimitSource ~= self.modelPreferences then
      self._escLimitSource = self.modelPreferences
      local battery = self.modelPreferences and self.modelPreferences.battery
      local limit = tonumber(battery and battery.esc_current_limit) or 0
      self.state.escCurrentLimit = (limit > 0) and limit or nil
    end

    updateVoltageThemeConfig(self)
    -- A flight controller that is identified begins a new session -- but not where a flight has gone on over a lost
    -- link. Its version and id are read again only behind the disarm, so this edge comes with the landing: it is the
    -- same flight, and the summary, the theme and the battery pick are still its own. The version is there before the
    -- id: until that is, nothing is reset, and another id, or none, makes the reset up.
    local newSession = isFblConnected and not wasFblConnected
    local flightIdOwed = nil
    if newSession then noteEvent(self.state, "connected", 1) end
    if newSession or self._flightIdOwed then
      local wentOn = false
      if isFblConnected and MspRuntime and type(MspRuntime.flightWentOn) == "function" then
        wentOn = MspRuntime.flightWentOn()
      end
      if wentOn then
        widgetLog(self, "FBL back behind a flight that went on over a lost link: the session is kept", "info")
      elseif newSession and wentOn == nil then
        widgetLog(self, "FBL back behind a flight that went on over a lost link: nothing is reset before its id is read", "debug")
      elseif not newSession and wentOn == false then
        Log.emitf("rfsuite.widget", "debug", "FBL id behind the flight: %s",
          isFblConnected and "another or none, a new session" or "link lost first")
      end
      flightIdOwed = (wentOn == nil) or nil
      newSession = isFblConnected and wentOn == false
    end
    if newSession then
      -- New FBL session detected: clear stale postflight state and rebuild theme/UI.
      utils.endLostLink(self, "a new session")
      self.state.hadArmedFlight = false
      self.state.hadInflightFlight = false
      self.state.prevArmed = false
      self.state.wasArmed = false
      self.state.armed = false
      -- Whether the arm sensor has been read at all this session. Cleared with the rest, because
      -- a new flight controller is a new answer to that question.
      self.state.armedSeen = false
      self.state.armedTaken = false
      if self._sensorsKept then self.state.heard = {} end
      utils.forgetReadings(self.state)
      -- The battery level as well, whoever sent it: a read behind the lost link can have taken the last one's from SmartFuel's
      -- hand-over, which stands until that task wakes again. The next figures there are this connection's.
      self.state.fuelTelemetrySeen, self.state.fuel = false, 0.0
      if session and session.smartfuel then session.smartfuel.fuel, session.smartfuel.consumption = nil, nil end
      -- The history's as well: a link lost in flight keeps the last model's governor state until the id behind it is read.
      self.state.eventGovernor = nil
      self.state.batteryCellCount = 0
      self.state.batteryCellSource = nil
      -- What the link sources derived for the last session. The diversity latch above all:
      -- it only ever rises, so carrying it over would report a second antenna on a receiver
      -- that has none. The packet-rate memo goes with it so that the first pass of the new
      -- session reads the rate rather than answering out of the previous one's cache. The
      -- transmitter module's ExpressLRS generation goes too, so the new session asks again: the
      -- module may have been reflashed or swapped while nothing was connected.
      self.state.linkDiversity = nil
      self.state.linkDiversityTick = nil
      self.state.linkRfMode = nil
      self.state.linkRfModeTick = nil
      self.state.linkGeneration = nil
      self.state.linkPingSent = nil
      -- And the readings only the audio's link alerts take (readTelemetry), so the new session's
      -- first pass judges its own link rather than the last one's.
      self.state.tpwr = nil
      self.state.rfMode = nil
      self.state.antenna = nil
      self.state.trss = nil
      self.state.rsnr = nil
      self.state.tsnr = nil
      -- The flight clock and the statistics are the record's; the event runtime drops them on
      -- the connect edge of its own link detector, which follows this one once the link has held
      -- for its CONNECT_STABLE_SECONDS -- not on the disconnect before it, which the post-flight
      -- page has to outlive -- and the passes after that read what is left. Nothing shows them in
      -- between: this branch has just torn the scene down, and the splash stands until the
      -- connect chain has run.
      self.state.lastDisarmAt = nil
      -- The worst the speed controller has reported since it was last asked, kept by the
      -- `esc_status` box source in widgets/dashboard/objects/common.lua. A new flight controller
      -- is a new answer to that question, and nothing else clears it -- a fault the controller
      -- has since stopped reporting is deliberately still on file for the rest of the session.
      -- `esc_status_live` shares this table and is not latched at all, so dropping it costs that
      -- reading nothing: the next pass decodes the two sensors again and answers afresh.
      self.state.escStatusCache = nil
      -- The battery prompt is per connection: which packs this model has, which one was picked
      -- for it, what the board answered, and whether the pilot has already been asked. A link
      -- that comes back is a fresh pack as far as anything here can tell, which is the same
      -- reading the event runtime takes when it drops the flight log's pending entry.
      releaseBatteryPickChoice(self)
      self.state.batteryPick = newBatteryPickState()
      self._batteryPickRequest = nil
      self._batteryPickWritten = nil
      self._batteryPickPress = nil
      self._batteryPickPicked = nil
      do
        -- Empty for the new connection, but for the place of a rolling menu that is up.
        local Views = viewsModule()
        self._viewStack = Views and Views.acrossReconnect(self) or nil
      end
      self.modelPreferences = nil
      -- The post-flight theme kept for the model that flew before (noteModelTheme) belongs to that
      -- session; this one sets its own once its preferences arrive.
      self.modelTheme = nil
      -- Clear the reference so the identity check fails on the next frame
      -- and the slow-path signature comparison is triggered.  Keep the
      -- signature itself so that an identical modelPrefs content (same model,
      -- same settings) is correctly identified as "no change" and only a
      -- genuine model or settings change triggers a theme rebuild.
      self.lastModelPreferences = nil
      -- self.lastModelDashboard is intentionally NOT cleared here.
      self.flightMode = "preflight"
      self.theme = nil
      self.built = false
      self.renderKey = nil
      self._cachedRenderKey = nil
      self._renderKeyCached = nil
      self._job = nil
      -- The read has left this call to the answer that found the flight controller. The pack voltage is still taken here,
      -- because the reset below forgets the sensors: until they are found again, a second or two, there would be none, and the
      -- cell count would be guessed from the last pack's.
      if not readThisPass and not self._sensorsKept and Sensors and type(Sensors.getValue) == "function" then
        local voltage = Sensors.getValue("voltage")
        if type(voltage) == "number" then self.state.voltage = voltage end
      end
      if Sensors and type(Sensors.reset) == "function" then
        Sensors.reset()
      end
      self._sensorsKept = nil
      if self.audioState and DashboardAudio and type(DashboardAudio.resetConnectionState) == "function" then
        DashboardAudio.resetConnectionState(self.audioState)
      end
      widgetLog(self, utils.withResources("FBL reconnect edge: reset dashboard session state"), "info")
    elseif not isFblConnected and wasFblConnected then
      if self._recordingOn ~= false then
        utils.milestone("rfsuite.widget", "FBL link lost, phase %s", tostring(self.flightMode))
      end
      -- The event history's two memos go with the connection: the next one starts its governor
      -- from its own first reading and notes its speed controller's first verdict again.
      noteEvent(self.state, "disconnected", 2)
      self.state.eventGovernor = nil
      self.state.eventEsc = nil
      -- The session latches are cleared here rather than on the connect edge, and the difference
      -- is not stylistic. updateConnectionState() runs at the top of this pass, so a clear placed
      -- on the connect edge is first READ by the next pass -- the opening pass of a new session,
      -- which is exactly where an instantaneous sensor read is least likely to answer. A brief
      -- interruption is the case this gate exists for, and it is the case where that pass would
      -- find lq and both RSS at 0, shut the gate, tear the scene down and announce the model a
      -- second time -- the failure the latch was added to prevent. Cleared here, they are false
      -- for the whole disconnected stretch and the returning session earns them back before
      -- anything reads them.
      self.state.batteryTelemetrySeen = false
      self.state.rfTelemetrySeen = false
      self.state.fuelTelemetrySeen = false
      self.state.packNotFull = nil
      self.state.cellsUnclear = nil
      self.state.cellsCounted = nil
      -- A save that arming has cut, once it has been told (cells_notice.lua). One lost in the flight still waits for the disarm.
      local saves = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
      if saves and saves.cutByArm and saves.cutByArm.told then saves.cutByArm = nil end
      self.state.previousSessionFuel = self.state.fuel
      self.state.fuel = 0.0
      -- "link_lost" keeps the model's slot walk: the sensor table has not changed, and a walk two
      -- seconds from now would share a pass with the event runtime's link-down work.
      if Sensors and type(Sensors.reset) == "function" then
        Sensors.reset("link_lost")
      end
      self._sensorsKept = nil
      -- The link is gone, so nothing can report what the board is doing with what the overlay
      -- last wrote. Both variables go back to 0 here rather than being left for the next tuning pass.
      pauseInflight(self)
      if self.audioState and DashboardAudio and type(DashboardAudio.resetConnectionState) == "function" then
        DashboardAudio.resetConnectionState(self.audioState)
      end
    end
    -- Both last: a reset that the instruction limit stopped is made again by the next pass.
    self._flightIdOwed = flightIdOwed
    self.lastFblConnected = isFblConnected

    local nextMode = computeFlightMode(self.state)
    if statusLine ~= nil then
      if statusLine ~= self.statusLine and self._shmOn then
        Log.emitf("rfsuite.widget.splash", "debug", "waiting: %s", statusLine)
      end
      self.statusLine = statusLine
    end

    -- The read has been decided by now, so this is exact rather than predicted: a pass that read
    -- while logic ticks come closer together than the read interval, or as the first tick after a
    -- build (never two ticks in a row), leaves the announcements to a later tick; a close tick, a
    -- build, then that case puts them off one tick longer than the close tick alone would. So does a
    -- pass that makes up for a read put off in the tick before: the announcements ran there. Not where
    -- it has read an arm or a disarm and the next tick may be half a second away: that is told at once,
    -- but on the first tick after a build, as before.
    local apart = closeTicks or (readAsideBefore ~= nil and (self.state.armed == true) == wasArmed)
    local audioCarried = readThisPass and apart
    if self.startupComplete and not audioCarried then
      processAudioEvents(self)
    elseif not self.startupComplete and not audioCarried
      and now - (self._volumeRefreshAt or 0) >= VOLUME_REFRESH_SECONDS then
      -- Not ready, so nothing above drives the master volume, and the connection edges alone
      -- would leave it where the last of them put it. The tool may have written it since -- a
      -- raise it left behind when it was closed within the raise's time -- so it follows the
      -- pilot's setting here as it does in the tool's own waiting pass (ui/home.lua). The volume
      -- and nothing else: no announcement, no connection state.
      self._volumeRefreshAt = now
      if self.audioState and DashboardAudio and type(DashboardAudio.refreshConnectionVolume) == "function" then
        DashboardAudio.refreshConnectionVolume(self)
      end
    end

    local modelPrefs = self.modelPreferences or (type(_G) == "table" and _G.rfsuite and type(_G.rfsuite.session) == "table" and _G.rfsuite.session.modelPreferences) or nil
    local dashboardPrefs = (self.preferences and self.preferences.dashboard) or EMPTY_DASHBOARD
    noteModelTheme(self, dashboardPrefs, modelPrefs)
    local selectedTheme = themePathFor(self, dashboardPrefs, modelPrefs, nextMode)

    -- A different table is not a different preference set. The connect chain
    -- (tasks/events/onconnect/tasks/uid.lua), the MSP publisher (tasks/msp/runtime.lua) and
    -- reloadPreferencesIfNeeded above each load the per-model preferences file on their own,
    -- so the same content arrives here as several distinct tables within a few hundred
    -- milliseconds. Comparing the table identity made every one of them call
    -- reloadActiveTheme, which clears `built` and `renderKey` and so tears the whole theme
    -- page down and builds it again -- and a build shares the widget's instruction budget
    -- with the reactive-reference sweep the firmware runs after it. Compare the content the
    -- rebuild would read instead, and keep the identity test as the cheap path so the
    -- two are only compared when the table really was replaced.
    if modelPrefs ~= self.lastModelPreferences then modelDashboardMoved(self, modelPrefs) end
    local modelPrefsChanged = self._modelMoved
    self.lastModelPreferences = modelPrefs

    if reloaded then
      -- If preferences were reloaded from disk in this pass, defer theme module loading
      -- to the next pass to prevent EdgeTX CPU limit faults. reloadPreferencesIfNeeded
      -- already invalidated self.theme = nil and self.built = false. The next pass
      -- will run reloadActiveTheme on a dedicated fresh instruction budget.
      self._modelMoved = nil
      if type(_G) == "table" and _G.rfsuite and _G.rfsuite.session then
        _G.rfsuite.session.event_context = nil
      end
      return ready
    end

    -- A phase change only rebuilds when it changes the module that is drawn. A theme that does
    -- not declare `armed` or `offline` resolves them to the ground and the post-flight module
    -- it already has on screen, and a rebuild there would be a torn-down LVGL tree for no
    -- visible difference -- once per arm, and again on every link transition after a flight.
    local modeChanged = (nextMode ~= self.flightMode)
    local wantReload = self._themeReloadPending ~= nil
      or selectedTheme ~= self.themePath
      or modelPrefsChanged
      or not self.theme
      or (self._themeLoadTries or 3) < 3
      or (modeChanged and self.themeStateKeys[nextMode] ~= self.themeStateKey)
      -- A theme whose screen stays into the flight is loaded all the same where a part of it was not there or failed since its load
      -- began, or a build has not come through: the start of the flight is another try for all of them.
      or (modeChanged and nextMode == "inflight" and self.themeStateKeys.inflight == "preflight"
        and (_G.rfsuite.partsFailed ~= self._partsFailedAtLoad or next(self._jobFaults) ~= nil))

    -- On a reconnect the edge above has dropped the model's preferences, and until this link's UID
    -- read has an outcome there is no board to load them by. A theme resolved in that window lands
    -- on the radio's theme, releases the model's from the module cache (releaseUnusedThemes), and
    -- the model's theme is read from the card and built again seconds later, when the UID arrives.
    -- So nothing is resolved until the read has settled -- answered, given up after its retries, or
    -- not possible on this link; the MSP runtime clears the flag whenever the link goes down or
    -- comes up, so it is this link's. The splash stands meanwhile. A read that cannot go out does
    -- not settle: arming takes it off the queue and MSP sends nothing more before the disarm, so a
    -- model armed before its UID was read keeps the splash until the disarm, when the read is sent
    -- again and settles.
    if wantReload and isFblConnected and MspRuntime and type(MspRuntime.getState) == "function" then
      local msp = MspRuntime.getState()
      if type(msp) == "table" and msp.uidReadSettled == false then
        if not self.theme then
          wantReload = false
        elseif self.state.armed ~= true then
          -- Behind a flight that went on over a lost link the edge above has left the in-flight page and the model's
          -- preferences standing. The summary waits for the id as well, and the phase with it, or its page would never
          -- be asked for. Armed again before the id is read, the reload runs and leaves the splash, as above.
          wantReload = false
          nextMode = self.flightMode
        end
        -- What the first load has noted while it was carried is over with this wait. Kept, the load would share the call that
        -- reads the model's settings where the answer with the id was stopped and is taken in a second time.
        if self._startLoad then self._themeReloadPending = nil end
      end
    end

    -- A theme reload does not share a pass with the telemetry read: the two are the largest
    -- pieces of state work this runtime has, and on connect they land together with the connect
    -- chain. A reload that falls due in a read pass is carried to the next logic tick, and the
    -- flight mode waits with it, so nothing in between sees the new mode against the old theme.
    -- The next tick computes the mode again from the same state; only a preference change, which
    -- this pass has already consumed above, has to ride on the flag. A reload is carried once: the
    -- next tick is normally not a read pass (the read runs every TELEMETRY_READ_SECONDS, the tick
    -- every LOGIC_TICK_SECONDS), but where passes come further apart than the read interval every
    -- tick would read, and the read then steps aside for a carried reload (above). Where it cannot, armed
    -- or right behind a read put off, the reload runs beside it rather than waiting for ever.
    --
    -- Nor does it share a pass with the read of the model's preferences that asks for it: at
    -- connect the board's UID answer brings them in inside the MSP tick above, and a model with a
    -- theme of its own then has its preferences read, the radio's theme released and the model's
    -- loaded in one widget call. Carried the same way, once, and marked as such, so that the tick it
    -- is carried to may still carry it off a read pass. Any other MSP answer is left alone in its
    -- call the same way, where the reload has not been carried before; the id's always, it comes once per link.
    --
    -- Nor does the post-flight reload share a pass with the disarm edge's event tasks. Those tasks
    -- run in this widget's calls, one logic tick after another (the flight log write among them),
    -- and the read that sees the disarm falls on whichever of those ticks the read cadence gives
    -- it, so the reload, carried once off that read pass, could run on the next tick in the same
    -- widget call as the flight log write and the first post-flight reads. It waits while
    -- the edge's runner still has tasks, until 3 s after the wait began (the flight log write, the
    -- flight statistics and the dataflash reads after a disarm; a literal, because this file's main
    -- chunk is at Lua's 200-local limit). That wait does not use up the one carry off a read pass,
    -- so a reload released on a read pass can still move one tick further. While it waits, the
    -- foreground queues no scene job for the theme it is about to replace (_edgeHoldBusy).
    local edgeBusy = false
    local edge = wantReload and modeChanged and EventsRuntime and type(EventsRuntime.edgeChainActive) == "function"
      and EventsRuntime.edgeChainActive() or nil
    if edge == "ondisarm" then
      if self._edgeHoldSince == nil then
        self._edgeHoldSince = now
        Log.emitf("rfsuite.widget", "debug", "%s reload waits for the %s tasks, %s screen stays", tostring(nextMode),
          tostring(edge), tostring(self.flightMode))
      end
      edgeBusy = (now - self._edgeHoldSince) < 3.0
    elseif self._edgeHoldSince ~= nil then
      if self._traceOn then
        Log.emitf("rfsuite.widget", "trace", "edge hold over after %.1f s", now - self._edgeHoldSince)
      end
      self._edgeHoldSince = nil
    end
    self._edgeHoldBusy = edgeBusy or nil
    -- Nor does the first load share the first tick, which loads the modules behind the link, whether that one reads or not.
    local firstCall = self._startLoad == "first"
    if firstCall then self._startLoad = true end
    if wantReload and (firstCall or edgeBusy or (readThisPass and self._themeReloadPending ~= true)
        or ((modelPrefsChanged or answered) and self._themeReloadPending == nil) or idTaken) then
      if edgeBusy then
        if modelPrefsChanged and self._themeReloadPending == nil then self._themeReloadPending = "preferences" end
      else
        -- `true` says that it has been carried off a read, which happens once. The first tick does not count as that.
        self._themeReloadPending = (readThisPass and not firstCall and self._themeReloadPending ~= true) or "preferences"
      end
      self._modelMoved = nil
      -- As the reload itself would: a job already queued belongs to the theme being replaced. In
      -- a foreground pass none is (a job pass never reaches this function), but widget.background
      -- runs this work whatever is queued.
      self._job = nil
    else
      if nextMode ~= self.flightMode and self._recordingOn ~= false then
        utils.milestone("rfsuite.widget", "phase %s -> %s: armed=%s, connected=%s, ready=%s",
          tostring(self.flightMode), tostring(nextMode), tostring(self.state.armed),
          tostring(isFblConnected), tostring(self.connectionReady))
      end
      -- With no load at the start of the flight the levels are taken again here: the module's full power may have been read since.
      if not wantReload and nextMode == "inflight" and nextMode ~= self.flightMode and self.themeStateKeys.inflight == "preflight"
          and DashboardAudio and type(DashboardAudio.alertLevels) == "function" then
        self.state.alerts = DashboardAudio.alertLevels(self.preferences and self.preferences.audio_events, self.audioState)
      end
      self.flightMode = nextMode
      -- A switch of theme is staged over two logic ticks: the theme's module on this one, its field
      -- choices, readings and first snapshot on the next (finishThemeLoad). A reload that falls
      -- due before the second half has run replaces it. The second half moves off a telemetry read
      -- by the rule the announcements follow above: it waits one tick where this tick reads and the
      -- next will not. Where every tick would read (ticks half a second or more apart) the read steps
      -- aside for it on the ground; armed it runs beside the read rather than wait without end.
      local ok, err = true, nil
      if wantReload then
        ok, err = pcall(reloadActiveTheme, self, true)
      elseif self._themeSourcesPending and not (readThisPass and apart) then
        -- The mark goes behind the work, so a half that is stopped runs again on the next tick; before the third try, so one
        -- that is stopped each time leaves a dashboard without its readings and not none.
        local config = self._themeSourcesPending
        self._themeSourcesTries = (self._themeSourcesTries or 0) + 1
        if self._themeSourcesTries >= 3 then self._themeSourcesPending = nil end
        ok, err = pcall(utils.asNext, self, finishThemeLoad, config)
        if ok then self._themeSourcesPending, self._themeSourcesTries = nil, nil end
      end
      if not ok then
        -- A fault is no stop: it lies in the theme and would only come again, so nothing is tried a second time for it.
        if not isCpuLimitError(err) then self._themeLoadTries, self._themeSourcesPending, self._themeSourcesTries = nil, nil, nil end
        -- Given up, the third stop as well.
        if not self._themeSourcesPending then _G.rfsuite.notePartFailed() end
        error(err, 0)
      end
    end
    
    -- The overlay, last in the pass: it reads the per-model preferences and the connection state
    -- this pass has just settled, and it writes nothing that anything above it reads back.
    tickInflight(self)

    -- Clear event_context immediately after all widget background logic
    if type(_G) == "table" and _G.rfsuite and _G.rfsuite.session then
      _G.rfsuite.session.event_context = nil
    end

    return ready
  end

  function widget.update(self, newOptions)
    self.options = newOptions
    self.built = false
    self._job = nil
  end

  function widget.reload(self, force)
    logGv("widget.reload called with force=%s", tostring(force))
    reloadPreferencesIfNeeded(self, force ~= false)
    reloadActiveTheme(self)
    self._job = nil
    self.built = false
    self.renderKey = nil
    self._cachedRenderKey = nil
    self._renderKeyCached = nil
    self._lastUIRefresh = 0
    -- Reporting starts over, which is what makes switching tracing on mid-session work: changing
    -- the debug level rewrites the settings file, which reloadPreferencesIfNeeded watches,
    -- so the reload lands at exactly the moment a user is asked to turn tracing on.
    self._usagePeak = -1
    self._usageWindowPeak = -1
    self._usageReportAt = 0
    self._luaPeak = nil
  end


  -- One work class per pass. `refresh` dispatches: when a job is pending, the pass runs
  -- that job and nothing else; otherwise it runs the background/state half, whose
  -- invalidation checks may enqueue a job but never execute one. A build therefore never
  -- shares a pass with the connect chain, so the two cannot sum against the firmware's
  -- per-call instruction limit. This generalises the one-tick deferral #152 introduced
  -- for theme loads into a structural rule for every build.
  function widget.refresh(self, event, touchState)
    -- Noted here, since many a pass ends ahead of the share further down.
    if touchState ~= nil and _G.rfsuite.returnTool ~= nil then _G.rfsuite.returnTool(self, touchState, true) end
    if self._lostLinkOver then utils.dropLostPage(self) end
    traceInstructionUsage(self)
    -- The sensor searches count their per-pass caps against this call, however many clock ticks
    -- it spans (lib/sensors.lua, Sensors.passBegins).
    if Sensors and Sensors.passBegins then Sensors.passBegins() end

    -- The firmware calls refresh() for the widget the pilot is looking at and background() for
    -- every other one, so this is where "on screen" is known. The overlay drives only from here.
    if self._foreground ~= true then
      if self._shmOn then Log.emitf("rfsuite.widget", "debug", "on screen, phase %s", tostring(self.flightMode)) end
      self._foreground = true
    end

    -- A firmware fullscreen exit may arrive while a build or the connection
    -- splash is still running. Clear the visit before either can return early.
    if event == nil then
      -- Outside fullscreen there is no touch target that could be holding a step: a hold left by
      -- a fullscreen exit ends on this pass rather than on the next rebuild.
      cleanupInflight(self)
      self._wideButtons = nil
      self._viewStack = nil
      self._cachedFullscreenKey = nil
      self._fullscreenBarControls = nil
      local job = self._job
      if job and (job.fullscreen or job.fullscreenSplash) then
        self._job = nil
        self.built = false
        self.renderKey = nil
      end
    -- Loading has no live drive or native tuning controls yet. RTN cancels the pending visit
    -- without loading input.lua, and the firmware/feature exits still reach cleanup below.
    elseif self.inflightFullscreen == true and inflightEnabled(self) and InflightLoadIndex <= #InflightLoads then
      if _G.EVT_VIRTUAL_EXIT ~= nil and event == _G.EVT_VIRTUAL_EXIT then
        cleanupInflight(self)
      else
        self._passWork = "tuning_load"
        InflightHolders[self] = true
        preloadInflight()
      end
      self._passEndAt = nowSeconds()
      return
    end

    -- Revoke before any fast sample, native callback, build or early return. Link recovery
    -- resumes a retained visit; feature recovery requires opening tuning from the quick menu again.
    if event ~= nil and (self._inflight ~= nil or self.inflightFullscreen == true) then
      updateInflightRelease(self)
    end

    -- A finger just beside a button named `wide`, and its press. As a press between two passes: this one is over then.
    if (touchState ~= nil or self._touchDue) and self._wideButtons ~= nil and self._toolHost == nil and inflightMode(self, true) == nil then
      local press = requireModule("widgets/dashboard/button_touch.lua").touch(self, event, touchState)
      if press then
        press()
        self._passEndAt = nowSeconds()
        return
      end
    end

    -- The suite's tool, opened from a fullscreen control, runs in place of the whole pass until
    -- it is closed (widgets/dashboard/tool_host.lua). It drives the MSP runtime and the event
    -- runner itself, so nothing below may run beside it; once it is closed the next pass finds
    -- the scene dropped and builds it again.
    if self._toolHost ~= nil then
      self._wideButtons = nil
      releaseStandby(self, "tool_open")
      self._passWork = "tool"
      local ToolHost = toolHostModule()
      if type(ToolHost) == "table" then
        ToolHost.step(self, event, touchState)
      else
        self._toolHost = nil
      end
      self._passEndAt = nowSeconds()
      return
    end

    -- The tuning overlay's fast half, ahead of everything else this pass may or may not do: a
    -- JOB pass returns before the background half and a state pass reaches it only on the logic
    -- tick, and neither cadence is one a surface driving a flight controller can be read at.
    sampleInflight(self)

    -- The overlay owns these keys even while a build is pending. PAGE never reaches theme
    -- bindings underneath it.
    if event ~= nil and inflightMode(self, true) ~= nil then
      local Input = inflightInput()
      if Input and Input.key(self, event) then
        event = 0
        if self.state.inflight == nil then
          self._passEndAt = nowSeconds()
          return
        end
      end
    end

    if event ~= nil and inflightMode(self, true) == nil then
      local modeOf = self._fullscreenModeOf
      local ready = self.connectionReady == true or self.flightMode == "postflight" or self.flightMode == "offline"
        or utils.showsLostLink(self)
      -- Not while a reload has the theme unloaded: the registry made then would lack the theme's
      -- views and take an open one off the stack. The mode is taken once the theme is back.
      if self.theme ~= nil and (modeOf == nil or modeOf[1] ~= self.theme or modeOf.ready ~= ready) then
        takeFullscreenMode(self)
      end
      -- The full-screen info bar's readings (fullscreen_controls.lua `refresh`), taken here in the
      -- widget's own call so that the bar's getters in the reactive sweep only read them. At most
      -- once a second, and nothing while no bar is up.
      local barControls = self._fullscreenBarControls
      if barControls ~= nil and self._fullscreenBarValues ~= nil then
        barControls.refresh(self, self._fullscreenBarValues)
      end
      local Views = viewsModule()
      local handled, exited
      if event ~= 0 and Views then handled, exited = Views.key(self, event, touchState) end
      if handled then
        -- Zero is an idle fullscreen event. Nil would instead leave fullscreen.
        event = 0
        if exited or self._toolHost ~= nil then
          self._passEndAt = nowSeconds()
          return
        end
      end
    end

    -- A bound key can open tuning on this very pass; the quick-menu press raises the same flag
    -- between passes, from the firmware's event dispatch. Leave that event's work on this pass and
    -- start loading on the next refresh, with neither a drive nor a build alongside the first module.
    if self.inflightFullscreen == true and InflightLoadIndex <= #InflightLoads then
      self._passEndAt = nowSeconds()
      return
    end
    if self.inflightFullscreen == true and (self._inflight == nil or self._inflight.open ~= true) then
      updateInflightRelease(self)
      sampleInflight(self)
    end
    if self._toolHost ~= nil then
      releaseStandby(self, "tool_open")
      self._passEndAt = nowSeconds()
      return
    end

    if self.zone then
      self.state.zoneW = self.zone.w or 0
      self.state.zoneH = self.zone.h or 0
      self.state.zoneX = self.zone.x or 0
      self.state.zoneY = self.zone.y or 0
    end
    self.state.flightMode = self.flightMode
    -- The phase whose module is actually on screen. It differs from the phase above whenever a
    -- phase falls back to another one's module, and it is what the engine's render key is built
    -- from, so a fallback phase does not rebuild the scene it is already showing.
    self.state.themePhase = self.themeStateKey or self.flightMode

    -- JOB pass: serve the link with the minimal queue quantum, then run one job step. The build of a theme's view, and of the
    -- scene of a theme that draws itself, does without the first (buildsThemeView).
    -- pump() is the queue half of tick() and nothing else, so in-flight MSP transfers
    -- keep moving while the build occupies the pass.
    --
    -- The same event context the background half sets brackets the pump: the poll and
    -- drain loops it reaches (tasks/msp/common.lua, tasks/msp/queue.lua) pick their
    -- widget-state bounds -- counts per pass, never wall clock -- by reading it, and
    -- without the bracket a JOB pass would silently run them under the tool rules.
    if self._job then
      -- A standby build is queued one pass before it draws. Fullscreen may be closed between
      -- those passes without sending an event, so discard the stale job before it can put the
      -- fullscreen-only Suite control into a widget zone (or omit it after entering fullscreen).
      -- The line at the zone's lower edge (cells_notice.lua) would be noted as told, and the build of fullscreen takes it away.
      if (self._job.kind == "standby" or self._job.kind == "cells_notice") and self._job.fullscreen ~= (event ~= nil) then
        self._job = nil
        self.built = false
        self.renderKey = nil
        self._passEndAt = nowSeconds()
        return
      end
      -- A step line naming the work class this pass is about to do, so the card says what the
      -- widget was doing when it stopped rather than what the connect sequence last did.
      --
      -- Without it this file is not empty, which is worse than empty: the event runner leaves a
      -- line per task while connecting and then nothing, so it stands frozen at whatever the
      -- connect sequence last did, minutes or hours before the fault. That looks like an answer.
      --
      -- The KEY is the constant "wgt job" and the kind travels in the LABEL. That is the whole
      -- discipline `Sink.step` documents: it throttles a caller repeating the same KIND, so a key
      -- that varied with the work -- or was left to default to a label carrying a counter -- would
      -- look like news on every call and the file would be rewritten as fast as the widget
      -- renders. The label is a bounded set of strings -- one per job kind, the fullscreen views'
      -- ids and the fullscreen theme's `fs_theme` among them -- not a formatted one, so nothing is
      -- built on the pass either.
      local step = _G.rfsuite and _G.rfsuite.logStep
      if step then step("widget job: " .. tostring(self._job.kind), false, "wgt job") end

      -- and the same word for the gap line at the top of the NEXT pass, which is where a pass is
      -- charged for the slots it overran into. A build is the expensive work class this widget
      -- has, so a hole that follows one is a different finding from a hole that follows a state
      -- pass.
      self._passWork = self._job.kind

      local alone = buildsThemeView(self)
      if not alone and MspRuntime and type(MspRuntime.pump) == "function" then
        if type(_G) == "table" then
          _G.rfsuite = _G.rfsuite or {}
          _G.rfsuite.session = _G.rfsuite.session or {}
          _G.rfsuite.session.event_context = "widget"
        end
        MspRuntime.pump()
        if type(_G) == "table" and _G.rfsuite and _G.rfsuite.session then
          _G.rfsuite.session.event_context = nil
        end
      end
      -- Run the step under pcall so that a raise (including a CPU-limit kill or a
      -- theme build error) always clears _job.  Without this guard a raising step
      -- pins the widget in the JOB branch for ever: the next pass finds _job still
      -- set, reruns the same step, raises again, and the STATE branch — where
      -- performBackgroundWork / MspRuntime.tick live — is never reached again.
      local jobKind = self._job.kind
      -- Only a job the state pass arms on `built` can loop, so only those are counted. A one-shot
      -- job is armed by a request that it clears before it can raise, and each new request arms it
      -- again: it is logged in full every time, as before.
      local counted = self._job.oneShot ~= true
      -- Which surface the tree on screen is, for the hold gate in the state pass: forgotten before
      -- any build step runs, since a step may clear the tree and then raise, and recorded only
      -- once a build has completed. A one-shot job builds nothing and leaves the record alone.
      if counted and jobKind ~= "standby" then self._treeKind, self._treeKey = nil, nil end
      local job = self._job
      job.passes = (job.passes or 0) + 1
      if job.passes == 1 and self._shmOn then
        job.luaAtStart = utils.luaKb(self)
        if self._traceOn then
          Log.emitf("rfsuite.widget.job", "trace", "%s started, lua %d kB%s", tostring(jobKind), job.luaAtStart,
            alone and ", no turn of the MSP queue beside it" or "")
        end
      end
      local stepOk, stepDone = pcall(utils.asNext, self, job.step)
      -- The scene has just been built, by whatever theme: the notice goes over it in the same pass. Asked by the step: a theme can
      -- call a view for fullscreen "scene" as well.
      if stepOk and stepDone and job.step == sceneJobStep and self._cellsTile ~= nil then
        local CellsNotice = requireModule("widgets/dashboard/cells_notice.lua")
        if CellsNotice then stepOk, stepDone = pcall(CellsNotice.lay, self) end
      end
      if stepOk and stepDone and job.luaAtStart and counted and self.built then
        Log.emitf("rfsuite.widget.job", "debug", "%s built: %d pass(es), %d objects, lua %d -> %d kB",
          tostring(jobKind), job.passes, self._lastChildCount or 0, job.luaAtStart, utils.luaKb(self))
      end
      if not stepOk then
        self._job   = nil
        self.built  = false
        local isCpuLimit = (LogSink and type(LogSink.isCpuLimitError) == "function" and LogSink.isCpuLimitError(stepDone))
          or (type(stepDone) == "string" and string.find(stepDone, "CPU limit", 1, true) ~= nil)
        -- Every raise counts against its kind, a step stopped at the instruction limit included;
        -- see JOB_FAULT_LIMIT. A build that always overruns is otherwise armed again after every
        -- back-off for as long as the widget runs. Counting here is safe after such a stop: the
        -- firmware raises the limit once per call and runs the rest of the call unmetered.
        local faults = 1
        if counted then
          faults = (self._jobFaults[jobKind] or 0) + 1
          self._jobFaults[jobKind] = faults
        end
        -- Only the first of a run goes to the card as a fault -- the ones after it are the same
        -- fault, and a fault line is written to the card as it happens; a stop at the limit is
        -- written there by the entry point -- and the raise that reaches the limit says so, so
        -- the log ends with the reason the screen shows what it shows.
        if faults == 1 and not isCpuLimit and LogSink and type(LogSink.fault) == "function" then
          pcall(LogSink.fault, "dashboard.job." .. tostring(jobKind), stepDone)
        end
        -- Under pcall: a log line that fails (out of memory) must not replace a CPU-limit stop on
        -- its way to the entry point below.
        pcall(logJobFault, self, jobKind, stepDone, faults)
        -- The entry point owns the CPU-limit response: the hold-off, and the release of the two
        -- variables the overlay may be holding. It cannot do either if the raise stops here.
        if isCpuLimit then
          error(stepDone, 0)
        end
      elseif stepDone then
        -- step returned true: job is done. A run of raises ends when the surface is drawn, not
        -- when a step merely returns: several steps finish without building anything, and the
        -- state pass then arms them again.
        if self.built then
          self._jobFaults[jobKind] = nil
          if counted then self._treeKind, self._treeKey = jobKind, self.renderKey end
          -- No logic tick ran while it was built; the next one is told so (performBackgroundWork).
          -- Only for a surface the state pass arms: a one-shot job draws nothing of its own.
          if counted then self._builtSinceTick = true end
        end
        self._job = nil
      end
      -- The second of the two clock reads the gap line is built from; see traceInstructionUsage.
      -- This exit and the end of the function carry it, which are the two a widget that is up
      -- takes. The cold-start exits below deliberately do not: a pass that returned there has not
      -- done the work the line is about, and -1 says so.
      self._passEndAt = nowSeconds()
      return
    end

    -- STATE pass: the background half, then invalidation checks that only enqueue.
    -- The flight controller's raw link is asked only where a standby reader runs or the standby
    -- screen stands, so a connected dashboard pays nothing for it on its every pass.
    if self._standbyElrsActive and self._standbyElrsConfig
        and MspRuntime and type(MspRuntime.getState) == "function" then
      local runtimeState = MspRuntime.getState()
      if type(runtimeState) == "table" and runtimeState.lastConnected == true then
        cancelStandbyElrs(self, "fc_startup")
      end
    end
    -- The first change to full screen after the first-start tile stood closes it for good. The save
    -- waits for a state pass with the model disarmed, by the sensor's reading and not only this file's
    -- copy of it, and has that pass to itself: it writes the whole file, and the background work is one
    -- pass late. A failed one, or a radio switched off before it, only brings the tile back at the next
    -- start.
    if self._standbyIntroShown and event ~= nil then
      self._standbyIntroShown, self._standbyIntroClosed, self._standbyIntroOwed = nil, true, true
      if Log and type(Log.emitf) == "function" then
        Log.emitf("rfsuite.widget.standby", "debug", "first-start tile closed by full screen")
      end
    end
    local introOwed = self._standbyIntroOwed
    if introOwed and self.state.armed ~= true then
      local Armed = requireModule("lib/armed.lua")
      introOwed = not (type(Armed) == "table" and type(Armed.isArmed) == "function" and Armed.isArmed())
    else
      introOwed = false
    end
    -- It writes this widget's copy whole, so where the files moved since that copy was read -- the
    -- tool saved, and the reload has not run yet -- it waits: the reload below takes the newer file
    -- and a later pass writes the key onto it.
    if introOwed then
      local stale = self._reloadPending and true or false
      if not stale and type(self._lastPrefsStamp) == "string" then
        local ok, stamp, seqs = pcall(preferencesLook, self._lastPrefsStamp)
        stale = ok and stamp ~= nil and stamp ~= self._lastPrefsStamp
        local lastSeqs = self._lastReloadSeqs or {}
        for path, seq in pairs((ok and seqs) or {}) do
          if lastSeqs[path] ~= nil and lastSeqs[path] ~= seq then stale = true end
        end
        -- The reload's own look then runs on this pass instead of up to a second later.
        if stale then self._lastPrefsStatAt = nil end
      end
      introOwed = not stale
    end
    if introOwed then
      self._standbyIntroOwed = nil
      local widgetPrefs = self.preferences
      -- A second dashboard on the model may have written it already, and this one reloaded it.
      if type(widgetPrefs) == "table" and not (widgetPrefs.dashboard and widgetPrefs.dashboard.standby_intro_seen == true) then
        widgetPrefs.dashboard = widgetPrefs.dashboard or {}
        widgetPrefs.dashboard.standby_intro_seen = true
        local Preferences = requireModule("lib/preferences.lua")
        local saved = Preferences and type(Preferences.save) == "function" and Preferences.save(widgetPrefs)
        if Log and type(Log.emitf) == "function" then
          Log.emitf("rfsuite.widget.standby", saved and "info" or "warn", "first-start tile: %s",
            saved and "saved as read" or "could not be saved, it comes back at the next start")
        end
      end
      self._passEndAt = nowSeconds()
      return
    end

    self._passWork = "state"
    local readAt = self._lastTelemetryReadAt
    local ready = performBackgroundWork(self, false)
    -- A closed tool on its way out of memory (widgets/dashboard/tool_host.lua). Behind the state half, which
    -- has read the arming: with that, behind a telemetry read or with a job queued there is no share. A build decided
    -- further down runs on a pass of its own, as ever.
    if _G.rfsuite.returnTool ~= nil then _G.rfsuite.returnTool(self, nil, self._lastTelemetryReadAt ~= readAt) end
    local tuningMode = inflightMode(self, event ~= nil)

    local dashboardPrefs = (self.preferences and self.preferences.dashboard) or EMPTY_DASHBOARD
    -- The connection splash stands only where this does not hold: a link lost armed or after a flight
    -- must not look like a screen at rest, and a standby whose build keeps raising gives way to it.
    local standbyRenderActive = self._toolHost == nil and not ready
      and not tuningMode
      and self.flightMode ~= "postflight" and self.flightMode ~= "offline"
      and self.state.armed ~= true
      and self.state.hadInflightFlight ~= true
      and not jobCapped(self, "standby")
    local standbyProbeActive = false
    if standbyRenderActive then
      local standbyFcDetected = false
      if MspRuntime and type(MspRuntime.getState) == "function" then
        local runtimeState = MspRuntime.getState()
        standbyFcDetected = type(runtimeState) == "table" and runtimeState.lastConnected == true
      end
      standbyProbeActive = self.state.fblConnected ~= true and not standbyFcDetected
      self._standbyFullscreen = event ~= nil
      if self._standbyModule then
        local Standby = self._standbyModule
        local encodedLayout = dashboardPrefs.standby_layout or Standby.defaultLayout(self.zone.w)
        local standbyItems = self._standbyItems
        if standbyItems == nil or self._standbyLayout ~= encodedLayout then
          standbyItems = Standby.decode(encodedLayout)
          self._standbyItems, self._standbyLayout = standbyItems, encodedLayout
          invalidateStandbyTextState(self)
          if self._standbyCache then
            self._standbyCache.elrsWidths = self._standbyCache.elrsActiveWidths
            -- The visible tree's battery getter still reads its fill until the new tree swaps in.
            self._standbyCache.batteryWidths = nil
          end
          -- As in standbyJobStep: the standing tree's fill is no longer kept up to date, so a
          -- cleared key may not keep it; the kind stays for releaseStandby.
          if self._treeKind == "standby" then self._treeKey = nil end
        end
        prepareStandbyTextCache(self, standbyItems)
        local wantsElrs = false
        for i = 1, #standbyItems do if standbyItems[i].type == "elrs" then wantsElrs = true; break end end
        if wantsElrs and standbyProbeActive then
        local Config, CrsfModule = elrsModules(self)
        if Config then
          local identityNow = type(getTime) == "function" and getTime() or 0
          if self._standbyElrsIdentity == nil or identityNow >= (self._standbyElrsIdentityAt or 0) + 500 then
            local identity = Config.currentIdentity()
            self._standbyElrsIdentityAt = identityNow
            if self._standbyElrsIdentity ~= identity then Config.invalidate(identity); self._standbyElrsIdentity = identity end
          end
          local identity = self._standbyElrsIdentity
          -- A module still booting after the radio started misses the first pings, and a finished
          -- read is kept for good: so while nothing answered, one more ping every ten seconds.
          local held = self._standbyCache and self._standbyCache.elrs
          local retry = self._standbyElrsActive == true and type(held) == "table" and held.status == "unavailable"
            and (held.reason == "no_answer" or held.reason == "no_crsf") and nowSeconds() - (held.readAt or 0) >= 10
          if retry and Log and type(Log.emitf) == "function" then
            Log.emitf("rfsuite.widget.standby", "trace", "ELRS: no module so far (%s), trying again", tostring(held.reason))
          end
          Config.request(identity, { owner = self._standbyElrsOwner, force = retry or self._standbyElrsActive ~= true,
            maxPings = retry and 1 or nil })
          self._standbyElrsActive = true
          local snapshot = Config.step({ owner = self._standbyElrsOwner, identity = identity, crsf = CrsfModule,
            push = crossfireTelemetryPush, now = nowSeconds(), allow = true })
          self._standbyCache = self._standbyCache or {}
          Standby.setElrsSnapshot(self._standbyCache, snapshot)
        end
        elseif self._standbyElrsActive and self._standbyElrsConfig then
          cancelStandbyElrs(self, "fc_startup")
        end
        local valuesBefore = self._standbyCache and self._standbyCache.snapshotValues
        local valuesNow = Standby.snapshot(standbyItems, self._standbyCache, self.zone)
        -- A new table is a new read of the radio, about once a second; the same table is the cache.
        if valuesNow ~= valuesBefore and Log and type(Log.wanted) == "function" and Log.wanted("trace") then
          Log.emitf("rfsuite.widget.standby", "trace", "read: %s", Standby.valuesLine(valuesNow, self._standbyCache))
        end
        -- Once the screen stands and the suite is compiled, and only while nothing of a flight
        -- controller is there. The state pass after a hit names it as the reason, which builds the
        -- screen again with the line.
        if standbyProbeActive and self._treeKind == "standby" and not self._compileHolding then
          Standby.lookForDecoder(self._standbyCache, self.zone.h)
        end
      end
    elseif self._standbyModule then
      releaseStandby(self, "standby_left")
    elseif elrsReleasePending then
      releaseElrsProvider(self)
    end

    -- `offline` is the post-flight phase with the link already gone, which is exactly the case
    -- this splash must not cover: the summary is what the pilot walked back to the bench for.
    local explicitView = false
    if event ~= nil and self._viewStack ~= nil then
      local Views = viewsModule()
      explicitView = Views ~= nil and (Views.top(self) ~= nil or Views.rollUp(self))
    end
    -- Past its soft timeout the splash counts as ready, but while this link's UID read has no
    -- outcome no theme is resolved (performBackgroundWork), so there is nothing else to draw: the
    -- splash stays, and is built again for the full screen and back as it was before the timeout.
    local uidWait = false
    if ready and not self.theme and not tuningMode and MspRuntime and type(MspRuntime.isFblConnected) == "function"
      and type(MspRuntime.getState) == "function" and MspRuntime.isFblConnected() then
      local msp = MspRuntime.getState()
      uidWait = type(msp) == "table" and msp.uidReadSettled == false
    end
    if (not ready or uidWait) and self.flightMode ~= "postflight" and self.flightMode ~= "offline"
      and not explicitView and not tuningMode
      -- At full screen the theme's page is there only where the theme draws that itself.
      and not ((event == nil or self._viewBase ~= nil) and utils.showsLostLink(self)) then
      -- It draws nothing with sources, so what the view before it named is not read on.
      self._snapshotSources = nil
      -- Full screen and the zone are two splashes, because only the first carries the tool control.
      local fullscreenSplash = event ~= nil
      local useStandby = standbyRenderActive
      if useStandby then
        self._standbyCache = self._standbyCache or {}
      end
      -- The first-start tile: not read yet, and placed in a zone about the size of the screen, which
      -- an App mode layout is and a full-screen layout is with or without the top bar.
      local intro = useStandby and not fullscreenSplash and dashboardPrefs.standby_intro_seen ~= true
        and self._standbyIntroClosed ~= true
        and (self._standbyIntroNoFitW ~= self.zone.w or self._standbyIntroNoFitH ~= self.zone.h)
        and self.zone.w * 4 >= (LCD_W or 480) * 3 and self.zone.h * 4 >= (LCD_H or 320) * 3
      -- The language is part of the key: the texts are fixed when the surface is built, so a
      -- change of language is a change of the key rather than a clear of it.
      local i18n = self.i18n
      local language = i18n and type(i18n.getLocale) == "function" and i18n.getLocale() or "en"
      local splashKey = (useStandby and (intro and "standby|intro|" or "standby|") or "splash|") .. "info="
        .. tostring(self.state.standbyInfoKind) .. "|" .. tostring(self.state.zoneW) .. "x" .. tostring(self.state.zoneH)
        .. (fullscreenSplash and "|fs" or "") .. "|" .. tostring(utils.colorScheme(self)) .. "|" .. tostring(language)
        .. (useStandby
          and ("|" .. tostring(dashboardPrefs.standby_layout)
            .. "|overflow=" .. tostring(self._standbyCache and self._standbyCache.valueOverflow == true))
          or "")
      if self.renderKey == nil and useStandby and self._treeKind == "standby" and self._treeKey == splashKey then
        -- Some other path cleared the key -- the reconnect edge, a theme or preferences reload, the
        -- voltage bounds moving -- while the standby on screen is the one built for exactly this
        -- key, and the key names everything that build reads. Building it again would draw the same
        -- screen, at the cost of a clear and a build, several times on every connect. So the tree
        -- stands. A preferences reload empties the text cache its GPS and ELRS fields read from, and
        -- the state pass above refills it with a smaller set; it is put back as the build left it.
        self.renderKey = splashKey
        self.built = true
        local cache = self._standbyCache
        if cache ~= nil and self._standbyItems ~= nil then
          local texts = standbyTexts(self, self._standbyItems, self.state.standbyInfoKind)
          cache.text = function(key, fallback) return texts[key] or fallback end
        end
        if Log and type(Log.emitf) == "function" then
          Log.emitf("rfsuite.widget.standby", "debug", "kept: its key was cleared, the screen is already this one: %s", splashKey)
        end
      end
      if self.renderKey ~= splashKey then
        -- The key names everything this surface is rebuilt for, so the pair is the reason. A key
        -- that some other path cleared says nothing, so the last one is kept to tell the two apart.
        -- One cleared while the standby on screen is not the build for this key -- a build that
        -- was dropped or had not finished, another surface since -- still builds.
        if self.renderKey == nil and useStandby and self._surfaceKey == splashKey
            and Log and type(Log.wanted) == "function" and Log.wanted("trace") then
          Log.emitf("rfsuite.widget.standby", "trace", "not kept: the tree on record is %s, %s",
            tostring(self._treeKind), tostring(self._treeKey))
        end
        if Log and type(Log.emitf) == "function" then
          if self.renderKey == nil and self._surfaceKey == splashKey then
            Log.emitf("rfsuite.widget.standby", "debug", "rebuild: nothing about it changed, its key was cleared: %s", splashKey)
          else
            Log.emitf("rfsuite.widget.standby", "debug", "rebuild: %s to %s",
              tostring(self.renderKey or self._surfaceKey), splashKey)
          end
        end
        self._surfaceKey = splashKey
        self.renderKey = splashKey
        self.built = false
      end
      -- A splash that keeps raising falls back to the bare label, not to the failure surface,
      -- which is drawn by the same builder.
      if not self.built then
        -- The splash or standby replaces whatever stood, a full-screen info bar included, whose
        -- readings stop with it (fullscreen_controls.lua `refresh`), and what a view in the widget has of
        -- the suite's pages.
        self._fullscreenBarControls = nil
        if self._zoneViews ~= nil and self._zoneViews.details ~= nil then
          utils.dropZonePages(self)
        end
        if useStandby and not jobCapped(self, "standby") then
          self._job = { kind = "standby", step = standbyJobStep, fullscreen = fullscreenSplash, intro = intro }
        elseif not useStandby and not jobCapped(self, "splash") then
          self._job = { kind = "splash", step = splashJobStep, fullscreenSplash = fullscreenSplash }
        elseif not jobCapped(self, "failed_label") then
          self._job = { kind = "failed_label", step = failedLabelJobStep }
        end
      end
      return
    end

    -- In EdgeTX, `event` is nil in normal widget mode, and an integer (including 0 for idle) in fullscreen.
    local isInteractive = (event ~= nil)

    -- A theme reload that fell on a read pass waits for the next logic tick; the deferral itself
    -- is in performBackgroundWork. Queuing a scene job here would build against the theme that
    -- reload is about to replace, and run ahead of it. widget.background queues no scene jobs. The
    -- same holds between the two halves of a staged load: the module is in, its readings are not,
    -- and, outside fullscreen, while the post-flight reload waits for the disarm's event tasks
    -- (_edgeHoldBusy). In fullscreen (`event` not nil) a menu or view on top must follow its keys
    -- for the up to 3 s of that wait, so there the surface keeps building -- also when the reload
    -- had already been carried off a read pass before the hold began.
    if (self._themeSourcesPending or (self._themeReloadPending and not (self._edgeHoldBusy and isInteractive))
        or (self._edgeHoldBusy and not isInteractive))
        and not tuningMode then
      self._passEndAt = nowSeconds()
      return
    end

    if not self.theme and not tuningMode then return end

    -- The readings of the fullscreen view on top, where it names any (viewSnapshotSources); every
    -- other surface leaves this nil, so leaving fullscreen stops reading them.
    local viewSources = nil
    -- See the gap line in traceInstructionUsage: a state pass is named by the surface it is for,
    -- so a hole measured while the tuning surface was up can be told from one on the dashboard.
    self._passWork = tuningMode or "state"
    local nextRenderKey = nil
    local holding, heldFor = false, 0
    if tuningMode then
      -- The same 2 Hz throttle the scene key is under. The values and the armed row are reactive
      -- closures and follow the state per frame; everything the key covers is layout, and
      -- rebuilding that at the pass rate would spend the budget those closures live on.
      --
      -- With one exception, and it is a safety rule rather than a performance one: while a step
      -- control is HELD the key is left exactly where it is. A rebuild calls lvgl.clear(), which
      -- deletes the momentary button under the pilot's finger, and EdgeTX raises that button's
      -- release handler only as LV_EVENT_RELEASED on the object itself -- so a deleted button
      -- never reports its release and the drive would keep writing the row's magnitude. What can
      -- still rebuild under a finger is what changes the layout: the group, value/browse mode or
      -- profile refusal. Selection and report epochs are excluded from the live key so a detent
      -- cannot destroy its own sensor. Ground/post epochs still rebuild completed read/transfer
      -- controls. When the hold ends the next recompute happens as it always did.
      local snapshot = self.state.inflight
      holding = (type(snapshot) == "table") and snapshot.holding == true
      if not self._lastUIRefresh then self._lastUIRefresh = 0 end
      local now = nowSeconds()
      -- When the hold began, for the cap on the hold gate below (HOLD_DEFER_SECONDS).
      if not holding then
        self._holdSince = nil
      elseif self._holdSince == nil then
        self._holdSince = now
      else
        heldFor = now - self._holdSince
      end
      -- A control asks for a changed mode or group to be on screen at once rather
      -- than up to half a second later; it sets this flag instead of dropping the key itself, so
      -- that it goes through the hold gate like everything else.
      local wanted = (self._tuningKeyDirty == true) or (now - self._lastUIRefresh) >= 0.5
      if self._cachedTuningKey == nil or (wanted and not holding) then
        self._lastUIRefresh = now
        self._tuningKeyDirty = nil
        -- The PHASE is in the key, and it has to be: the three phases are three different trees,
        -- not three states of one, so a transition that did not move the key would leave the
        -- ground surface standing through a whole flight.
        self._cachedTuningKey = "tuning|" .. tuningMode .. "|" .. tostring(snapshot.phase)
          .. "|" .. inflightScreen().renderKey(snapshot)
      end
      nextRenderKey = self._cachedTuningKey
    elseif isInteractive then
      self._cachedTuningKey = nil
      self._tuningKeyDirty = nil
      -- The prompt takes fullscreen ahead of the quick menu, because fullscreen is the only
      -- surface a widget has that can be pressed: a widget zone gets no touch, and Lua can
      -- leave fullscreen but not enter it. "On connect" therefore means "what fullscreen shows
      -- once the connect chain has run", until the pilot answers or closes it. Which view that
      -- is -- the picker, opened by its own condition, or the quick menu -- is views.lua's to say;
      -- a views module that could not be loaded shows no view and builds nothing.
      local Views = viewsModule()
      local viewId, viewKey = nil, nil
      if Views then
        -- A theme that draws its own fullscreen is the base layer under the views; see
        -- takeFullscreenMode. Its mode is taken once per theme, here rather than at the load.
        local modeOf = self._fullscreenModeOf
        if modeOf == nil or modeOf[1] ~= self.theme then takeFullscreenMode(self) end
        local pick = self.state.batteryPick
        if pick.openRequest ~= nil then takeBatteryPickOpen(self, Views, pick) end
        -- With the theme's own conditions and keys in it, and below its sources (utils.asNext).
        viewId, viewKey = utils.asNext(self, Views.resolve)
        if self._viewBase ~= nil then viewId, viewKey = resolveThemeMode(self, viewId, viewKey) end
        viewSources = viewId ~= nil and utils.asNext(self, viewSnapshotSources, Views.find(self, viewId)) or nil
        if self._zoneViews ~= nil and self._zoneViews.details ~= nil then utils.dropZonePages(self) end
      end
      self._viewId = viewId
      nextRenderKey = viewKey
    else
      self._cachedTuningKey = nil
      self._tuningKeyDirty = nil
      -- Throttle dashboard rendering to max 2Hz (0.5s) to save CPU
      if not self._lastUIRefresh then self._lastUIRefresh = 0 end
      local now = nowSeconds()
      -- A key an invalidation dropped (applyThemeConfig, a reload: `_renderKeyCached` cleared) is
      -- computed at once rather than handed on, since another surface -- the full-screen theme,
      -- the tuning surface -- may have spent the throttle since, and a scene queued under nil is
      -- built again as soon as the throttle next opens. The flag, not the value, says whether the
      -- key was computed: a theme without a key of its own computes nil, and stays on 2 Hz.
      if (now - self._lastUIRefresh) >= 0.5 or not self._renderKeyCached then
        self._lastUIRefresh = now
        self._cachedRenderKey = utils.asNext(self, utils.themeKey)
        self._renderKeyCached = true
      end
      nextRenderKey = self._cachedRenderKey
      local zoneView = self._zoneView
      if zoneView ~= nil and zoneView.pages ~= nil then viewSources = utils.asNext(self, viewSnapshotSources, zoneView, true) end
    end

    if viewSources ~= self._snapshotSources then
      -- Ahead of the list: a pass stopped behind it has the next tick look.
      self._txBatteryOn = true
      self._snapshotSources = viewSources
      if viewSources == nil then self._viewSourcesMemo = nil end
      utils.readTxBattery(self, nowSeconds())
    end

    -- The job that builds this surface, named before the key is compared: a kind that has raised
    -- JOB_FAULT_LIMIT times in a row is not armed again, and the failure surface takes its place
    -- under a key of its own -- so it is drawn once, and again only after the pilot has been on
    -- another surface. The failure surface counts under its own kind; once it is capped as well,
    -- the bare label (failedLabelJobStep) takes its place under the same key, and once that is
    -- capped nothing is armed -- at most three raises of each, then the chain ends.
    -- `jobFullscreen` is the base layer's mark, which views.lua reads to drop a queued fullscreen
    -- build on a key; the failure surface that stands in for that build carries it too.
    local jobKind, jobStep, jobFullscreen = nil, nil, nil
    if tuningMode == "fs" then
      jobKind, jobStep = "tuning_fs", tuningFullscreenJobStep
    elseif isInteractive then
      -- The job is named after the view, so the job log line reads "menu" and "battery_pick"
      -- as it always has, and the menu keeps its pass class in bin/accounting/measure.lua.
      if self._viewId ~= nil then
        jobKind, jobStep = self._viewId, viewJobStep
      elseif self._viewBase ~= nil and nextRenderKey ~= nil then
        -- The base layer: the theme at the fullscreen size. Only where the views module was
        -- there to say that no view is on top, which is what a key of its own means.
        jobKind, jobStep, jobFullscreen = "fs_theme", fsThemeJobStep, true
      end
    else
      jobKind, jobStep = "scene", sceneJobStep
    end
    if jobKind ~= nil and jobCapped(self, jobKind) then
      nextRenderKey = "failed|" .. jobKind
      jobKind, jobStep = "failed", failedJobStep
      if jobCapped(self, jobKind) then jobKind, jobStep = "failed_label", failedLabelJobStep end
      if jobCapped(self, jobKind) then jobKind = nil end
    end

    if nextRenderKey ~= self.renderKey then
      if self._traceOn then
        Log.emitf("rfsuite.widget.job", "trace", "render key %.60s -> %.60s",
          tostring(self.renderKey), tostring(nextRenderKey))
      end
      self.renderKey = nextRenderKey
      self.built = false
      -- Fall through: detection and enqueue happen in this same pass, and the build
      -- lands in the next one, which carries nothing else.
    end

    -- The hold rule above keeps the tuning key still, but `built` and the render key are cleared
    -- from elsewhere as well: a theme reload (the latch into flight loads the in-flight module, a
    -- changed preference), the voltage bounds moving, new widget options. Each would rebuild the
    -- tuning surface under the finger, and the rebuild lets go of the hold first (tuningFullscreenJobStep),
    -- so the held step ended with the finger still down. While a control is held and the tree on
    -- screen is the one this pass would build -- same job, same key -- that rebuild waits: `built`
    -- stays false and the first pass after the release builds it. A build of another surface --
    -- the zone's, once fullscreen has been left -- is a different job and is not held back. A hold
    -- older than HOLD_DEFER_SECONDS holds nothing back: the rebuild runs and lets go of it.
    if holding and heldFor < HOLD_DEFER_SECONDS
        and jobKind == self._treeKind and nextRenderKey == self._treeKey then
      jobKind = nil
    end

    if not self.built and jobKind ~= nil then
      -- The failure surface at full screen carries what the connect splash carries there, since
      -- it is drawn by the same builder: see failedJobStep.
      self._job = { kind = jobKind, step = jobStep, fullscreen = jobFullscreen or (isInteractive and self._viewId ~= nil),
        fullscreenSplash = jobKind == "failed" and isInteractive or nil }
      -- Any build but the full-screen theme's replaces the info bar, a view over the theme
      -- included; the theme's own build sets it again when it draws one.
      if jobKind ~= "fs_theme" then self._fullscreenBarControls = nil end
    end

    -- A save that arming has cut, the cell count in use, the notice that it is unclear or the one for a theme of a newer suite,
    -- over the scene once that is up.
    local saves = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
    if (self.state.cellsUnclear or self.state.cellsCounted or self._cellsTile ~= nil
        or (saves and saves.cutByArm or self._newerTheme ~= nil) and self.state.armed ~= true)
        and self._job == nil and self.built and jobStep == sceneJobStep then
      local CellsNotice = requireModule("widgets/dashboard/cells_notice.lua")
      if CellsNotice then CellsNotice.step(self)
      else
        -- Its file did not load: not asked for on every pass, but over for this connection.
        self._newerTheme = nil
        if saves then saves.cutByArm = nil end
        if self.audioState then self.audioState.cellsUnclear, self.audioState.countLine = false, false end
      end
    end

    -- The battery prompt's own work, last and only into a free slot: the registry read and the
    -- pick both touch the card, and neither is worth delaying a build for. The steady state
    -- past the load is three table reads. Both are one-shot jobs (see the dispatcher): neither is
    -- armed on `built`, and each clears what arms it before it can raise. A pick is applied only
    -- once the load has published the list -- also a pick requested before the load's first step,
    -- through rfsuite.batteryPick: the pick looks its pack up in that list, and would otherwise
    -- find no pack and write no profile. A load that is held but latched -- a step stopped by the
    -- instruction limit after it was handed back -- is never continued, so it is let go here and
    -- holds no pick up.
    if self._job == nil then
      local pick = self.state.batteryPick
      if pick.load ~= nil and pick.loaded == true then pick.load = nil end
      local menuWrite = self._batteryProfileWrite
      local pickWrite = pick.writing
      -- Ready terminal tickets only, so a received answer never waits for a new MSP driver.
      local BatteryPick = (menuWrite or pickWrite) and requireModule("lib/battery_pick.lua") or nil
      if menuWrite and BatteryPick and BatteryPick.profileResultReady(menuWrite) then
        self._job = { kind = "battery_profile_reply", oneShot = true, step = batteryProfileReplyStep }
      elseif (self._batteryPickRequest ~= nil or self._batteryPickWritten ~= nil
          or (pickWrite and BatteryPick and BatteryPick.profileResultReady(pickWrite))) and pick.loaded == true then
        -- The pick saves the model's store, and the save moves the reload request so that the
        -- tool and every other widget read the store again. This dashboard already holds what
        -- the pick writes -- the session's table, which it reads from -- so where the files stand
        -- just before the save as it last saw them, it takes them as they stand just after it for
        -- its own view, instead of reading the store back and resolving its theme again. Nothing
        -- runs between the two looks (scripts run one after another), so a save made anywhere
        -- else after the pick moves the files past that view and is reloaded like any save after
        -- a look; one made since the last look leaves the files off it, and nothing is taken.
        -- The look is the same one reloadPreferencesIfNeeded takes, once per pick.
        self._job = { kind = "battery_pick_apply", oneShot = true, step = function(w)
          local function look() return preferencesLook(w._lastPrefsStamp) end
          -- Each look is protected: one that raises takes nothing, and never keeps the pick itself
          -- from running (it is what takes the request off).
          local seen = false
          if not w._reloadPending and type(w._lastPrefsStamp) == "string" and type(w._lastReloadSeqs) == "table" then
            local ok, stamp, seqs = pcall(look)
            seen = ok and stamp ~= nil and stamp == w._lastPrefsStamp
            for path, seq in pairs(seqs or {}) do
              if w._lastReloadSeqs[path] ~= seq then seen = false end
            end
          end
          local done = batteryPickApplyStep(w)
          if seen then
            local ok, stamp, seqs = pcall(look)
            if ok and stamp then
              w._lastPrefsStamp = stamp
              for path, seq in pairs(seqs) do w._lastReloadSeqs[path] = seq end
            end
          end
          return done
        end }
      elseif pick.loaded ~= true and self.state.tasksDone == true then
        self._job = { kind = "battery_pick_load", step = batteryPickLoadStep, oneShot = true }
      end
    end

    -- The second clock read; see the job pass above and traceInstructionUsage.
    self._passEndAt = nowSeconds()
  end

  function widget.background(self)
    if self._lostLinkOver then utils.dropLostPage(self) end
    if Sensors and Sensors.passBegins then Sensors.passBegins() end
    -- Off screen. The overlay's own tick refuses to drive from here and cleans up instead, which
    -- is what makes a widget scrolled away stop writing the two variables.
    if self._foreground == true and self._shmOn then
      Log.emitf("rfsuite.widget", "debug", "off screen, phase %s", tostring(self.flightMode))
    end
    self._foreground = false
    cleanupInflight(self)
    releaseStandby(self, "widget_background")

    -- Still running, so still passing: the heartbeat, as traceInstructionUsage publishes it at
    -- the top of refresh. A dashboard on a screen page the radio does not start on is called
    -- here before its first refresh, so the gate may not have been sampled yet. The usage figure
    -- is the last one refresh sampled: getUsage() answers an LVGL widget the share of its last
    -- pass that DREW in either entry point (luaGetUsage, radio/src/lua/api_general.cpp), so a
    -- background pass has no figure of its own to give.
    --
    -- Only the dashboard that drew last publishes here, or the one built last until one draws. A
    -- second dashboard on another screen page would otherwise keep the counter moving after the one
    -- on screen had been stopped by the instruction limit, and the stop would never be recorded.
    if self._shmOn == nil then
      self._shmOn = Log and type(Log.wanted) == "function" and Log.wanted("debug") or false
      self._traceOn = self._shmOn and Log.wanted("trace")
      _G.rfsuite.logSteps = self._shmOn
    end
    self._shmPass = (self._shmPass or 0) + 1
    if self._shmPass >= SHM_PASS_WRAP then self._shmPass = 1 end
    local shared = _G.rfsuite
    local owner = type(shared) == "table" and shared.dashboardHeartbeatOwner or nil
    if self._shmOn and type(setShmVar) == "function"
      and (owner == nil or owner == self._shmToken) then
      local usage = self._usageLast or 0
      setShmVar(SHM_PASS_ID, self._shmPass * SHM_PASS_SHIFT + (usage > 255 and 255 or usage))
    end

    -- An open tool cannot paint from here and its closing sequence needs the screen, so it is
    -- dropped at once and the dashboard's own background work takes over again.
    if self._toolHost ~= nil then
      local ToolHost = toolHostModule()
      if type(ToolHost) == "table" then ToolHost.abandon(self, "widget in the background") end
      self._toolHost = nil
    end
    -- What a call off the screen used the radio tells nobody, so a stop in here could go unseen: as if a part had failed, for this
    -- pass and until the theme is loaded again on the screen.
    self._partsFailedAtLoad = false
    performBackgroundWork(self, true)
    self._partsFailedAtLoad = false
    return 0
  end

  -- This dashboard's heartbeat mark for widget.background; claimed at the end of this function.
  widget._shmToken = {}

  -- The battery prompt's handle for anything that is not this widget: a theme, another widget,
  -- the tool. It records a REQUEST exactly as a press in the picker
  -- does and performs nothing itself, so a caller cannot put a card write or a queue turn into
  -- a frame that has no budget for it.
  --
  -- It is bound to this instance, and the last instance built wins. That is the honest scope:
  -- jobs are dispatched from `refresh`, so only the widget the pilot is looking at runs them,
  -- and a radio carrying two dashboard widgets has two of everything below anyway.
  if type(_G) == "table" then
    _G.rfsuite = _G.rfsuite or {}
    _G.rfsuite.batteryPick = {
      select = function(id)
        local BP = requireModule("lib/battery_pick.lua")
        widget._batteryPickChoice = BP and BP.captureSelection(_G.rfsuite.session, id) or false
        -- `false` is "no battery" and nil is "no request"; see battery_pick_menu.lua for why
        -- this cannot be written as an `and`/`or` pair.
        if id == nil then
          widget._batteryPickRequest = false
        else
          widget._batteryPickRequest = id
        end
        -- A press still waiting for the job is replaced with its request, and is told so.
        local press = widget._batteryPickPress
        widget._batteryPickPress = nil
        if press ~= nil then press.report("failed") end
      end,
      -- The two below run outside the widget's pcall, so the views module is reached through its
      -- loader, which returns nil rather than raising. Without the module dismiss() still ends
      -- the prompt, and open() only forces the rebuild.
      dismiss = function()
        local pick = widget.state.batteryPick
        pick.dismissed = true
        pick.pending = false
        local Views = viewsModule()
        if Views and Views.top(widget) == "battery_pick" then
          Views.navigate(widget, "closeView")
        end
        widget.built = false
        widget.renderKey = nil
      end,
      open = function()
        local Views = viewsModule()
        if Views then Views.navigate(widget, "openView:battery_pick") end
        -- and kept as a request of its own for the next fullscreen pass, because the stack the
        -- line above writes to is fullscreen state: the next pass without an event drops it, and
        -- a call made while the widget is in its zone -- the only place a theme runs -- would
        -- never reach the screen. The request is stamped with the last disarm, so it lapses once
        -- the model has flown since; it lapses while armed, and with the table on a reconnect.
        widget.state.batteryPick.openRequest = { disarmAt = widget.state.lastDisarmAt }
        widget.built = false
        widget.renderKey = nil
      end
    }
  end

  -- A user of the themes it shows, for releaseUnusedThemes, from its first load on.
  local registry = liveWidgetRegistry()
  if registry then registry[widget] = true end
  -- The radio stops create() at the same instruction limit as a refresh and does not call it again, so what can wait does. The
  -- theme waits whole, a shipped one and one of the pilot's own: a dashboard without a theme asks for it on its logic ticks,
  -- carried off a telemetry read once as every reload is, in the two halves of a change of theme. `false`: no folder yet, so
  -- this is one.
  widget._builtSinceTick = true
  widget._themeFolder, widget._startLoad = false, "first"

  -- The heartbeat mark for widget.background, claimed by the instance built last. A dashboard
  -- built again in place -- its screen's layout changed, or the widget set again in its zone --
  -- is built while a menu page covers it and draws nothing until that closes; the mark of the
  -- instance it replaced would keep it from publishing meanwhile, and the background decoder,
  -- which has seen the counter move, would record it as stopped. The one on screen takes the mark
  -- back on its next pass. Taken last here, so that a build that fails on the way leaves the
  -- mark where it was.
  if type(_G) == "table" then
    _G.rfsuite = _G.rfsuite or {}
    _G.rfsuite.dashboardHeartbeatOwner = widget._shmToken
  end
  utils.milestone("rfsuite.widget", "dashboard created: zone %sx%s, phase %s",
    tostring(zone and zone.w), tostring(zone and zone.h), tostring(widget.flightMode))
  return widget
end

return Runtime
