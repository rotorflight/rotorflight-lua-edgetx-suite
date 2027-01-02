local function loadModule(path)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

local Palette = _G.rfsuite and _G.rfsuite.palette or loadModule("ui/palette.lua")
-- The radio's theme slots, written from the colour scheme while the tool is open (lib/theme_slots.lua).
-- Held here for the whole run: the module keeps the finaliser that puts the radio's colours back when
-- this Lua state is closed, and the closing sequence below lets go of everything else first.
local ThemeSlots = nil

local state

-- lib/log.lua once it is reachable, false once it is known not to be. This file has a `Log`
-- local of its own, but it is declared below and the function under it would capture nothing.
local exitLog = nil

local function logToFile(msg)
  -- The exit trace, through the logging core: the ring takes it, and -- when logging to
  -- card is on -- the sink's session file, beside the step file that already records the
  -- last thing the tool did before it stopped.
  if exitLog == nil then
    local ok, mod = pcall(loadModule, "lib/log.lua")
    exitLog = (ok and type(mod) == "table" and type(mod.wanted) == "function") and mod or false
  end
  if exitLog and exitLog.wanted("info") then
    exitLog.emit("rfsuite.ui", tostring(msg), "info")
  end
end

local GridLayout = nil
local I18n = nil
local DisplayProfile = nil
local manifest = nil
local MenuRegistry = nil
local PageRegistry = nil
local getActivePageModule
local closeHelpDialogIfOpen
local HelpRegistryFactory = nil
local HelpRegistry = nil
local Tiles = nil
local Header = nil
local HelpView = nil
local PreferencesSafe = nil
local Version = nil
local MspRuntime = nil
local Log = nil
local Events = nil
local Audio = nil
local Sensors = nil
local Precompile = nil

local MEM_LOG_INTERVAL_TICKS = 100

-- How often the standalone tool writes its state line (lib/log.lua, Log.resources): the same
-- five seconds as the dashboard's, so the files of one run can be read against each other.
local STATE_LINE_INTERVAL_TICKS = 500

-- Below this much free heap the next page build is the one that may not come back. The number
-- is a first cut and not a measurement: it is the order of magnitude a full page rebuild
-- allocates on a colour radio, and it is one constant to move when a radio says otherwise.
local MEM_LOW_FREE_KB = 64

-- The warning latches, so it is said once per crossing instead of once per interval, and it
-- unlatches well above the threshold so a reading sitting on the line cannot produce a stream.
local MEM_LOW_CLEAR_KB = 96

-- EdgeTX answers getAvailableMemory in bytes, and its desktop simulator answers a constant
-- 1000 of them regardless of the heap. A reading that small is not a heap about to run out --
-- at one page of memory nothing is running any more -- so it is read as "no instrumentation
-- here" and neither warns nor is logged.
local MEM_FREE_MIN_KB = 4

-- The page header's icon. EdgeTX draws it at the file's own size, centred in the header's corner
-- and tinted with the header's title colour (a mask from the picture's darkness), so there is one
-- file per header height: 45 px on a 480-wide screen, 62 px on an 800-wide one.
local APP_ICON  = _G.rfsuite.paths.core .. (((LCD_W or 480) >= 800) and "/assets/icon_800.png" or "/assets/icon.png")

local M = {}

local mspUnsupportedDialogModule = nil
local mspUnsupportedDialogLoadTried = false

local Prefs = nil
local loadPreferencesSafe = nil
local savePreferencesSafe = nil

local function ensurePreferencesSafe()
  if not PreferencesSafe then
    PreferencesSafe = loadModule("ui/preferences.lua")
  end
  if not Prefs and PreferencesSafe and type(PreferencesSafe.new) == "function" then
    Prefs = PreferencesSafe.new(loadModule)
    loadPreferencesSafe = Prefs.load
    savePreferencesSafe = Prefs.save
  end
end

local function ensureVersion()
  if not Version then
    Version = loadModule("lib/version.lua")
  end
end

local function ensurePrecompile()
  if not Precompile then
    Precompile = loadModule("lib/precompile.lua")
  end
end

local function ensureMspRuntime()
  if not MspRuntime then
    MspRuntime = loadModule("tasks/msp/runtime.lua")
  end
end

-- Who the MSP queue files a request under while no page is open. It is the id this script
-- attaches to the runtime with, so that whatever the host itself queues goes when the host does.
local TOOL_MSP_CLIENT = "tool"

-- One client per page, because that is the unit that appears and disappears: everything a page
-- queued stops being wanted the moment the page is gone, and nothing else in the queue does.
local function mspClientForMenu(menuId)
  if menuId == nil then
    return TOOL_MSP_CLIENT
  end
  return "page:" .. tostring(menuId)
end

local function ensureEvents()
  if not Events then
    Events = loadModule("tasks/events/runtime.lua")
  end
  if not Audio then
    Audio = loadModule("lib/audio.lua")
  end
  if not Sensors then
    Sensors = loadModule("lib/sensors.lua")
  end
end

-- Both predicates are lib/armed.lua's now, so that a page can ask them too: the header's Save
-- and Reload are not the only writes in the tool, a page draws buttons of its own, and a page
-- entered before the arming edge is still open after it.
local ArmedState = nil
local armedStateReported = false

-- The module, or nil. It is asked for at most once per failure rather than once per pass: the
-- require cache answers a miss without touching the card, but the miss itself is worth saying
-- out loud exactly once -- every armed gate in this file reads through here, so a module that
-- cannot be loaded is not a small fault and must not be a silent one.
local function armedState()
  if type(ArmedState) == "table" then return ArmedState end
  local loaded = loadModule("lib/armed.lua")
  if type(loaded) == "table" then
    ArmedState = loaded
    return ArmedState
  end
  if not armedStateReported then
    armedStateReported = true
    if _G.rfsuite and _G.rfsuite.Log and type(_G.rfsuite.Log.emit) == "function" then
      pcall(_G.rfsuite.Log.emit, "rfsuite.ui",
        "lib/armed.lua did not load; every armed gate in the tool now reads as disarmed", "error")
    end
  end
  return nil
end

local function isModelArmed()
  ensureEvents()
  local armed = armedState()
  return armed ~= nil and armed.isArmed() == true
end

-- A no-op stand-in rather than false. Every call site below is `pcall(Log.emit, ...)`, and Lua
-- evaluates the argument list before pcall runs -- so indexing a false Log raises outside the
-- very pcall that was written to contain it.
local NO_LOG = { emit = function() end }
-- Whether the armed state cannot be established AT ALL, as opposed to being established as
-- disarmed. Why the two questions are not the same one, and why this one is deliberately
-- narrow, is written where the predicates live: lib/armed.lua.
local function armedStateIsUncertain()
  ensureEvents()
  local armed = armedState()
  return armed ~= nil and armed.isUncertain() == true
end

local Log = nil
if Log == nil then
  Log = loadModule("lib/log.lua") or NO_LOG
end

-- The card sink is loaded on first use rather than here: with the option off, which is how it
-- ships, the chunk is never read off the card and the cost of asking is one table lookup.
-- lib/log_sink.lua makes the same check itself, so a caller cannot be wrong about it -- this
-- one only decides whether the module is worth loading.
local LogSink = nil
local logSinkTried = false

local function cardLogEnabled()
  local general = state and state.preferences and state.preferences.general
  return type(general) == "table" and general.log_to_card == true
end

local function sink()
  if not cardLogEnabled() then return nil end
  if not LogSink and not logSinkTried then
    logSinkTried = true
    LogSink = loadModule("lib/log_sink.lua")
    if LogSink and type(LogSink.configure) == "function" then
      LogSink.configure("tool")
    end
  end
  return LogSink
end

-- Navigation, in the log rather than only on the screen. The tool's whole job is to move
-- between menus and pages, and until now almost none of that left a trace: a report that "it
-- hung after I opened X" could not be checked against what the tool thought it had opened.
local function logf(level, fmt, ...)
  if Log and type(Log.emitf) == "function" then
    Log.emitf("rfsuite.ui", level, fmt, ...)
  end
end

-- What was being started. Written to a file of its own that is closed again immediately, so it
-- is on the card even when the call it names never returns.
local function logStep(label, force, key)
  local s = sink()
  if s and type(s.step) == "function" then
    pcall(s.step, label, force, key)
  end
end

-- A page hook that raised, said once and in the two places a pilot's report can be built from.
-- Only `wakeup` used to be reported this way; `build` and `onBack` were called bare, so a raise
-- in either ended the tool with nothing on screen and no line naming a cause. A pilot can copy
-- a named error out of a log; an absence is not something anybody can report.
--
-- The serial line goes out whatever the debug preferences say, which is what the wakeup path
-- already did: a crash is the one message worth having on a radio where nothing was switched on
-- in advance.
local function reportHookCrash(hook, menuId, err)
  local where = menuId ~= nil and (" on menu " .. tostring(menuId)) or ""
  local message = "Crash in " .. tostring(hook) .. where .. ": " .. tostring(err)
  pcall(Log.emit, "rfsuite", message, "error")
  if type(serialWrite) == "function" then
    pcall(serialWrite, "[rfsuite][error] " .. message .. "\n")
  end
  return message
end

-- How often in a row a page's build may be stopped at the instruction limit before it is shown
-- as a page that cannot be drawn. A build stopped because its pass had already spent much of the
-- limit -- the pass that also loads the page, say -- completes on one of these; a build that does
-- not fit in what a pass leaves it, above all one that is above the limit on its own, never
-- completes in a widget call, and gets the failure page after this many passes.
local BUILD_LIMIT_RETRIES = 3

local function isCpuLimitStop(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) == true end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

local function ensurePageRegistry()
  if not PageRegistry then
    PageRegistry = loadModule("app/pages/init.lua")
  end
end

local function ensureHelpRegistry()
  ensurePageRegistry()
  if not HelpRegistryFactory then
    HelpRegistryFactory = loadModule("app/pages/help_registry.lua")
  end
  if not HelpRegistry and HelpRegistryFactory and type(HelpRegistryFactory.new) == "function" then
    HelpRegistry = HelpRegistryFactory.new({
      pagePathByMenuId = PageRegistry.pagePathByMenuId
    })
  end
end

local LoadingOverlay = nil
local SavePipeline = nil

--- Whether the save notice may offer Restart FC right now: "open", or why not. A restart needs a
-- link that answers, the board the save wrote to (the pipeline's half, restartPossible) and a craft
-- that is neither read as armed nor of unknown arming state. The
-- notice keeps the answer it was drawn with, and the run loop rebuilds it when the answer moves.
local function restartGateKey()
  -- Without the module that answers the arming question, the arming state is not known.
  if not armedState() then return "uncertain" end
  if isModelArmed() then return "armed" end
  if armedStateIsUncertain() then return "uncertain" end
  if not (SavePipeline and type(SavePipeline.restartPossible) == "function"
    and SavePipeline.restartPossible()) then
    return "no_link"
  end
  return "open"
end

--- What the start is waiting for, by the onconnect runner's own task name.
-- The runner reports the pending task as the manifest id; these are the same ids, with a text
-- the pilot can read. An id with no entry falls back to the generic notice rather than putting
-- an internal name on screen.
--- What a save is doing, for the phases that have no step count of their own.
-- The writes and the EEPROM commit are counted by the bar under the general save text; everything
-- after the commit is a wait on the flight controller and is named rather than counted.
local SAVE_TEXT = {
  rebooting    = "@i18n(app.save.rebooting)@",
  waiting      = "@i18n(app.save.waiting)@",
  reconnecting = "@i18n(app.save.reconnecting)@",
  reading_back = "@i18n(app.save.reading_back)@",
  saved_title  = "@i18n(app.save.saved_title)@",
  dismiss      = "@i18n(app.save.dismiss)@",
  still_blocked = "@i18n(app.save.still_blocked)@",
  done_message = "@i18n(app.save.done_message)@",
  applied_title = "@i18n(app.save.applied_title)@",
  applied_message = "@i18n(app.save.applied_message)@",
  apply_failed_title = "@i18n(app.save.apply_failed_title)@",
  apply_failed_message = "@i18n(app.save.apply_failed_message)@",
  apply_failed_running = "@i18n(app.save.apply_failed_running)@",
  apply_other_board = "@i18n(app.save.apply_other_board)@",
  apply_fc_unanswered = "@i18n(app.save.apply_fc_unanswered)@",
  timeout_title   = "@i18n(app.save.timeout_title)@",
  timeout_message = "@i18n(app.save.timeout_message)@",
  restart_unconfirmed = "@i18n(app.save.restart_unconfirmed)@",
  failed_title    = "@i18n(app.save.failed_title)@",
  not_confirmed_title = "@i18n(app.save.not_confirmed_title)@",
  partial_title = "@i18n(app.save.partial_title)@",
  fc_saved_message = "@i18n(app.save.fc_saved_message)@",
  model_saved_fc_not = "@i18n(app.save.model_saved_fc_not)@",
  model_saved_fc_unconfirmed = "@i18n(app.save.model_saved_fc_unconfirmed)@",
  model_skipped_id = "@i18n(app.save.model_skipped_id)@",
  partial_profile_changed = "@i18n(app.save.partial_profile_changed)@",
  partial_running = "@i18n(app.save.partial_running)@",
  partial_other_board = "@i18n(app.save.partial_other_board)@",
  partial_fc_unanswered = "@i18n(app.save.partial_fc_unanswered)@",
  partial_read_required = "@i18n(app.save.partial_read_required)@",
  partial_failed = "@i18n(app.save.partial_failed)@",
  radio_not_saved = "@i18n(app.save.radio_not_saved)@",
  radio_saved_message = "@i18n(app.save.radio_saved_message)@",
  model_saved_message = "@i18n(app.save.model_saved_message)@",
  radio_unconfirmed = "@i18n(app.save.radio_unconfirmed)@",
  radio_saved_fc_not = "@i18n(app.save.radio_saved_fc_not)@",
  radio_saved_fc_unconfirmed = "@i18n(app.save.radio_saved_fc_unconfirmed)@",
  radio_fc_not_started = "@i18n(app.save.radio_fc_not_started)@",
  failed_message  = "@i18n(app.save.failed_message)@",
  failed_running  = "@i18n(app.save.failed_running)@",
  restart         = "@i18n(app.save.restart)@",
  restarted_message = "@i18n(app.save.restarted_message)@",
  restart_unconfirmed_failed = "@i18n(app.save.restart_unconfirmed_failed)@",
  read_required   = "@i18n(app.save.read_required)@",
  identity_read_required = "@i18n(app.save.identity_read_required)@",
  page_changed    = "@i18n(app.save.page_changed)@",
  profile_changed = "@i18n(app.save.profile_changed)@",
  confirm_required = "@i18n(app.save.confirm_required)@",
}

-- The short sentence for a reason that stands behind the part that was stored.
local PARTIAL_REASON = { other_board = "partial_other_board", fc_unanswered = "partial_fc_unanswered",
  profile_changed = "partial_profile_changed", read_required = "partial_read_required" }

-- getTime() ticks, at 10 ms each. How long a notice reporting a SUCCESSFUL save stays up
-- before it clears itself; the button it already draws stays as the earlier way out. A page
-- says a save succeeded by passing `ok = true` to reportSave -- absent, the notice stands,
-- which is what a failure, a warning and a refusal all need. Kept level with the pipeline's
-- own OUTCOME_LINGER_SECONDS so a save reports for the same length of time either way.
local SAVE_OUTCOME_LINGER_TICKS = 200
-- How long a pressed Save waits for another write to end; that one has bounds of its own, which are shorter.
local SAVE_WAIT_TICKS = 6000
-- How long the tool stays behind its closing screen for a pressed Save that has not reached its first write.
local CLOSE_HOLD_TICKS = 600

local SAVE_PHASE_TEXT = {
  preflight = "rebooting",
  reboot    = "rebooting",
  probe     = "waiting",
  onconnect = "reconnecting",
  verify    = "reading_back",
  reload    = "reading_back",
}

local ConnectionStatus = loadModule("lib/connection_status.lua")

-- The header's connection button, one glyph per state, alongside the other header glyphs in
-- `app.actions`. They are FontAwesome code points out of the subset the firmware embeds
-- (radio/src/fonts/lvgl/make_fonts.sh), which is the same source the Back, Save and Reload
-- glyphs beside them come from -- a code point outside that list draws as nothing at all.
--
-- Waiting for the handshake and reading the configuration share the working glyph on purpose:
-- from where the pilot stands they are one state, "not ready yet", and the difference between
-- them is what the notice behind the button is for.
local CONN_GLYPH = {
  nolink    = "@i18n(app.actions.connection_offline)@",
  handshake = "@i18n(app.actions.connection_working)@",
  ready     = "@i18n(app.actions.connection_ready)@",
  error     = "@i18n(app.actions.connection_error)@"
}

-- The glyph on a tile the armed state has locked. It goes through i18n like every other
-- string on screen, even though both locales carry the same mark: ui/tiles.lua is a pure
-- renderer and is handed the resolved text rather than a locale of its own.
local ARMED_BADGE_TEXT = "@i18n(app.model_armed_badge)@"
local MENU_PENDING_TEXT = "@i18n(app.loading)@"

-- A menu grid with more entries than this is not drawn in the pass that builds the screen: its
-- cards and tiles are made this many per pass, behind the notice a menu still being built shows,
-- and the grid is drawn whole once all of them are made (see stepGridBuild). Opened from the
-- dashboard every pass is a widget call, stopped at the widget's instruction limit, and a grid
-- drawn in one pass costs that pass about 400 instructions a tile -- the dashboard theme menu has
-- one tile per installed theme. A budget, not an optimum: a pass of 16 tiles adds about a third
-- of the limit to an idle pass, and every fixed menu has fewer entries (the largest 14), so it is
-- drawn in one pass as before.
local GRID_TILES_PER_STEP = 16

-- The one line the strip carries. It says what the state is and what it costs, because the
-- tool stays usable around it -- it is a status, not a demand.
local ARMED_BANNER_TEXT = "@i18n(app.model_armed_banner)@"

-- What the backstop behind the disabled Save and Reload buttons says. Unchanged wording: it
-- is the same refusal it always was, in the tool's own box instead of a native modal.
local ARMED_NOTICE_TITLE = "@i18n(app.model_armed_title)@"
local ARMED_NOTICE_MESSAGE = "@i18n(app.model_armed_warning)@"
local ARMED_SAVE_BLOCKED_TEXT = "@i18n(app.model_armed_save_blocked)@"
local ARMED_RELOAD_BLOCKED_TEXT = "@i18n(app.model_armed_reload_blocked)@"
local ARMED_FEEDBACK_TICKS = 250

local function ensureBuildDeps()
  if not GridLayout then
    GridLayout = loadModule("layouts/grid.lua")
  end
  if not DisplayProfile then
    DisplayProfile = loadModule("core/display_profile.lua")
  end
  if not Tiles then
    Tiles = loadModule("ui/tiles.lua")
  end
  if not Header then
    Header = loadModule("ui/header.lua")
  end
  if not LoadingOverlay then
    LoadingOverlay = loadModule("ui/loading_overlay.lua")
  end
  if not SavePipeline then
    SavePipeline = loadModule("tasks/msp/save_pipeline.lua")
  end
end

local function ensureHelpView()
  if not HelpView then
    HelpView = loadModule("ui/help_view.lua")
  end
end

local function ensureInitDeps()
  ensurePreferencesSafe()
  if not I18n then
    I18n = loadModule("i18n/init.lua")
  end
  if not manifest then
    manifest = loadModule("app/manifest.lua")
  end
  if not MenuRegistry then
    MenuRegistry = loadModule("app/menu_registry.lua")
  end
end

-- Global access point: rfsuite.preferences and rfsuite.savePreferences
-- Any module can read settings via: rfsuite.preferences.general.save_confirm
_G.rfsuite = _G.rfsuite or {}
_G.rfsuite.savePreferences = function()
  return savePreferencesSafe(_G.rfsuite.preferences)
end

local function computeTileSize(cardW, cardH, cfg)
  local size = math.min(cfg.tileMax, cardW)
  if size < 1 then
    return 1
  end
  return size
end

-- The height a page module may actually lay out in.
--
-- `lvgl.build` gives a "page" element a header of its own and parents the children to
-- page->getBody(), a window at {0, MENU_HEADER_HEIGHT, LCD_W, LCD_H - MENU_HEADER_HEIGHT}
-- (lua_lvgl_widget.cpp). Handing a page module LCD_H therefore overstates its room by exactly
-- that header, and nothing complains because the page scrolls.
--
-- EdgeTxStyles::MENU_HEADER_HEIGHT is LAYOUT_SCALE(45) and is not exposed to Lua, so the value
-- is restated here. LAYOUT_SCALE is the identity outside landscape, where it gives 36 at
-- LCD_W 320 and 62 at 800 (etx_lv_theme.h) -- a portrait radio 320 wide still gets 45.
local function pageBodyHeight()
  local screenW = LCD_W or 480
  local screenH = LCD_H or 320
  local headerH = 45
  if screenW > screenH then
    if screenW == 320 then
      headerH = 36
    elseif screenW == 800 then
      headerH = 62
    end
  end
  return screenH - headerH
end

-- The colour scheme's page colour behind the page body (ui/palette.lua).
local function appendPageBackground(children)
  Palette.appendBackground(children, LCD_W or 480, pageBodyHeight())
end

local function toWrappedItems(items, cols)
  local wrapped = {}
  local c = 1
  local r = 1
  for i = 1, #items do
    local item = items[i]
    wrapped[i] = {
      id = item.id,
      row = r,
      col = c,
      data = item.data
    }
    c = c + 1
    if c > cols then
      c = 1
      r = r + 1
    end
  end
  return wrapped, r
end

local function wipeTable(t)
  if type(t) ~= "table" then return end
  for k in pairs(t) do t[k] = nil end
end

-- The sensor names the dashboard widget tries for the two link RSSI values, in its order
-- (RSS1_SOURCES/RSS2_SOURCES in widgets/dashboard/runtime.lua). Held at module level so the
-- audio poll below allocates nothing per tick.
local RSS1_SOURCES = { "1RSS", "RSS1", "rssi1" }
local RSS2_SOURCES = { "2RSS", "RSS2", "rssi2" }

local function roundInt(value, fallback)
  if type(value) ~= "number" then
    return fallback
  end
  return math.floor(value + 0.5)
end

local function readFirstSensorNumber(names, fallback)
  if not (Sensors and type(Sensors.getValue) == "function") then
    return fallback
  end
  for i = 1, #names do
    local value = Sensors.getValue(names[i])
    if type(value) == "number" then
      return value
    end
  end
  return fallback
end

state = {
  shouldExit   = false,
  cards        = {},
  -- The grid whose Loading notice is on screen while its tiles are made, a few per pass; see
  -- GRID_TILES_PER_STEP. Set only by a scene build that completed, so a pass stopped part way
  -- through a build leaves the previous value, and the grid is asked for again.
  gridBuild    = nil,
  -- Set while a scene build runs; still set on the next pass only if that build was stopped.
  sceneBuildOwed = false,
  i18n         = nil,
  menu         = nil,
  preferences  = nil,
  manifest     = nil,
  cardHandlers = {},
  focusIndex   = 0,
  ignoreNextPageKey = false,
  suppressPressFrames = 0,
  suppressBackFrames = 0,
  backGestureActive = false,
  lastBackTick = 0,
  memBucket    = nil,
  memLastTick  = 0,
  stateLineTick = 0,
  memLowWarned = false,
  lastInputTick = 0,
  startScreenTick = 0,
  activePageMenuId = nil,
  -- The menu id of a page whose `build` raised, so the failure page is up rather than the page.
  -- It suppresses that page's `wakeup` while the failure page is on screen and is cleared the
  -- moment the menu moves, so re-entering the page tries the build again.
  pageBuildFailed = nil,
  -- How many builds in a row of the page on screen were stopped at the instruction limit; see
  -- BUILD_LIMIT_RETRIES. Counted per visit, like the latch.
  buildLimitStops = 0,
  -- The page that has been opened and not drawn yet, and, once its build has run, the layout
  -- that build made, waiting for the next pass to draw it (see drawPendingPage).
  firstDrawMenuId = nil,
  pendingLayout = nil,
  pendingLayoutMenuId = nil,
  -- The page the previous pass drew from such a layout, whose usage the next pass logs.
  drawnMenuId = nil,
  -- How far the open page's body is scrolled, so that the page's own rebuild (a switch or a
  -- choice asking for one) puts it back where the pilot had it. Reset when the menu moves; only
  -- followed while `pageScrollLive` is set (see keepPageScroll).
  pageScrollY = 0,
  pageScrollLive = false,
  pageScrollRestoring = 0,
  -- Set when the next build shows another view of the page (Back handled by the page, a header
  -- Reload, or a page's own requestRebuildAtTop): that build starts at the top rather than at the
  -- kept scroll.
  pageScrollTop = false,
  helpContent = nil,
  helpPageTitle = nil,
  helpPageSubtitle = nil,
  pendingBuildUI = false,
  pendingGcAfterBuild = false,
  -- Whether the previous pass held the periodic MSP and audio ticks back for a scene build, so
  -- that two builds in a row cannot hold them back twice.
  backgroundDeferred = false,
  pendingSaveAction = nil,
  saveOutcome = nil,
  saveOverlayVisible = false,
  armedNoticeVisible = false,
  -- The question put to a pilot who leaves a page with changes on it: save, discard, or stay.
  leavePromptVisible = false,
  -- When a page put that question before a change of its own rather than before Back: the page,
  -- its message, and what Save and Discard do there instead of what they do on Back.
  leavePromptAnswers = nil,
  -- Whether the header drawn last offered Save; the question above is only put where it did.
  headerSaveOffered = false,
  armedFeedbackUntil = nil,
  armedFeedbackText = nil,
  lastSaveSnapshot = nil,
  lastSaveRevision = nil,
  mspAttached = false,
  mspLastTick = 0,
  fblConnected = false,
  rfConnected = false,
  infoSessionSnapshot = nil,
  -- What the header's connection button reports. `connStatusGlyph` is the key the button's own
  -- text function looks up; the six fields under it are what the notice behind the button is
  -- composed from when it is pressed, so nothing is formatted until somebody asks.
  --
  -- `connStatusReady` latches the finished state, which is what stops the connect runner being
  -- scanned for the rest of the session; it is cleared by the two states in front of it, so a
  -- link or a handshake that drops is noticed without anything having to watch for it
  -- separately.
  connStatusGlyph = "nolink",
  connStatusState = nil,
  connStatusDetail = nil,
  connStatusTaskName = nil,
  connStatusDone = 0,
  connStatusTotal = 0,
  connStatusFailed = 0,
  connStatusReady = false,
  connStatusNoticeVisible = false,
  connStatusNoticeTitle = nil,
  connStatusNoticeMessage = nil,
  restartNoticeVisible = false,
  moveFailedNoticeVisible = false,
  -- No user level was ever saved on a card that has settings: the pilot is told where it is.
  levelNoticeVisible = false,
  levelNoticeOnScreen = false,
  userLevelRead = nil, -- the level the menu was given last
  lastAudioTick = 0,
  -- Whether the audio block's readiness test held on the previous audio tick. The clean-up on
  -- the other side of that test runs on the ready-to-not-ready edge, and this is what remembers
  -- the edge. It belongs to the audio block alone and is read and written on no other tick, so
  -- the per-frame work above cannot move it behind the block's back.
  lastAudioReady = false,
  audioState = {
    initialized = false,
    nextAllowedAt = 0,
    modelAnnounced = false,
    lastFuelCallout = nil,
    -- This table is rebuilt every time the tool is started, which is not the same thing as
    -- the craft having reconnected. The fuel level, the battery capacity and the pack check
    -- happen once per connection, so without these flags the pilot hears all three again on
    -- every open, with nothing on the craft having changed. Each flag is consumed once, by
    -- the first reading that would otherwise have been announced, and a genuine reconnect
    -- later in the same session speaks as it always did.
    seedInitialFuel = true,
    seedBatteryCapacity = true,
    seedPackCheck = true,
    -- lastAlertAt is no longer initialised here, only lazily in Audio
    lastValues = { arming_flags = nil, governor_state = nil, pid_profile = nil, rate_profile = nil, battery_profile = nil },
    pendingValues = { pid_profile = nil, rate_profile = nil, battery_profile = nil },
    lastEnabled = { governor_state = nil }
  },
  telemetryState = { profile = nil, rateProfile = nil, batteryProfile = nil, voltage = 0, bec_voltage = 0, escTemp = 0, fuel = 100, armFlags = 0, governor = nil, themeConfig = { v_min = 18.0 } },
  -- Handed to the active page's wakeup and to the audio poll respectively, and refilled rather
  -- than rebuilt each time. They are containers only: nothing is read back out of them here.
  wakeupContext = {},
  audioContext = {},
  mspLinkConfigWarningAt = 0,
  headerActions = {
    defaults = {
      root = {
        star = false,
        reload = false,
        save = false,
        help = false
      },
      menu = {
        star = false,
        reload = false,
        save = false,
        help = false
      }
    },
    byEntryId = {
      -- Example:
      -- pids = { reload = true, save = true, star = true }
    },
    byMenuId = {
      settings_general_page      = { save = true, reload = true, help = false },
      settings_localization_page = { save = true, reload = true, help = false },
      alerts_setup_menu          = { hideHelp = true }
    }
  },
  children = {}
}

local function shortenBreadcrumb(breadcrumb)
  -- Reduces full breadcrumb to "../LastPart" format
  -- E.g., "System / Tools" or "System > Tools" becomes "../Tools"
  if type(breadcrumb) ~= "string" or breadcrumb == "" then
    return breadcrumb
  end
  
  local parts = {}
  local normalized = string.gsub(breadcrumb, " > ", " / ")
  for part in string.gmatch(normalized, "[^/]+") do
    local trimmed = string.match(part, "^%s*(.-)%s*$")
    if trimmed then
      parts[#parts + 1] = trimmed
    end
  end
  
  if #parts <= 1 then
    return breadcrumb
  end
  
  local lastPart = parts[#parts]
  if lastPart then
    return "../" .. lastPart
  end
  return breadcrumb
end

-- A saved colour scheme recolours at once: the palette and the theme slots take it, and the open page
-- is built again in it (scheduleBuildUI, declared below, is looked up when this runs).
local scheduleBuildUI
local function applySavedScheme()
  local general = state.preferences and state.preferences.general
  local scheme = general and general.color_scheme
  if Palette.scheme == nil or Palette.apply(scheme) == nil then return end
  -- Slots that carry the saved scheme owe nothing, whatever an earlier save left owed: a put-back still
  -- waiting from a write given up would otherwise undo them.
  if ThemeSlots and ThemeSlots.current() == Palette.scheme then state.themeSlotsOwed = nil; return end
  logf("info", "colour scheme %s applied on save", tostring(Palette.scheme))
  -- A write that stops part way (the instruction limit) leaves slots of both schemes: it is owed to the next
  -- passes as the opening write is (writeOwedThemeSlots, same tries and the same put-back if it never goes
  -- through), and the page waits for it rather than being built over the mix. Only the saved scheme's name
  -- counts as written: a stop before the module lets go of the old name still answers the previous scheme.
  if ThemeSlots then
    local ok, err = pcall(ThemeSlots.apply, scheme)
    if ok or ThemeSlots.current() == Palette.scheme then
      state.themeSlotsOwed = nil
    else
      state.themeSlotsTries, state.themeSlotsOwed = 0, true
      logf("warn", "theme slots not written on save: %s; owed to the next pass", tostring(err))
    end
  end
  scheduleBuildUI(false)
end

-- The radio's theme slots from the saved scheme (lib/theme_slots.lua), the module loaded on the first
-- call. Hosted, init only marks them owed and run writes them on its first pass, a pass of its own:
-- init is one widget call under the instruction limit and already the heaviest call of the open, and
-- the module's load and the write would add a few thousand instructions to it. The first build waits
-- for the pass after, so nothing is drawn before the colours are in. A write that stops part way (the
-- instruction limit) is tried again on the next pass, at most THEME_SLOT_TRIES times. If it never
-- completes, the slots it did write are put back on the passes after it (restore, at most
-- THEME_SLOT_TRIES tries as well), so the first build meets the radio's colours rather than a scheme
-- written part way; only then is it built. Should the put-back keep stopping too, the build goes ahead
-- and the module still holds the radio's colours, which the close puts back. A write that stopped after
-- its last slot (the module names the scheme only once every slot carries it) counts as written.
local THEME_SLOT_TRIES = 3
local function writeThemeSlots()
  local general = state.preferences and state.preferences.general
  ThemeSlots = ThemeSlots or loadModule("lib/theme_slots.lua")
  return ThemeSlots.apply(general and general.color_scheme)
end

local function writeOwedThemeSlots()
  local tries = (state.themeSlotsTries or 0) + 1
  state.themeSlotsTries = tries
  if tries > THEME_SLOT_TRIES then
    -- The write was given up and left slots held: put the radio's colours back, a pass per try. Checked
    -- again here, since a stop can land between the try count and the write and skip the check below.
    local putBack = tries - THEME_SLOT_TRIES
    if not (ThemeSlots and ThemeSlots.holding()) then
      state.themeSlotsOwed = nil
      logf("info", "theme slots: nothing held to put back, first build on the next pass")
      return
    end
    local ok, result = pcall(ThemeSlots.restore, "scheme write given up")
    if ok then
      state.themeSlotsOwed = nil
      logf("info", "theme slots: radio colours put back (%s), first build on the next pass", tostring(result))
    elseif putBack >= THEME_SLOT_TRIES then
      state.themeSlotsOwed = nil
      logf("error", "theme slots: radio colours not put back after %d tries: %s; put back on close", putBack,
        tostring(result))
    else
      logf("warn", "theme slots: radio colours not put back (try %d of %d): %s", putBack, THEME_SLOT_TRIES,
        tostring(result))
    end
    return
  end
  local ok, result = pcall(writeThemeSlots)
  -- The scheme asked for, not any name: a save's owed write that stops before the module lets go of the old
  -- name still answers the previous scheme (Palette.scheme is the saved one, applied before this pass).
  if not ok and ThemeSlots ~= nil and ThemeSlots.current() == Palette.scheme then
    logf("debug", "theme slots: the write stopped after its last slot (%s), taken as written", tostring(result))
    ok = true
  end
  if ok then
    state.themeSlotsOwed = nil
    logf("debug", "theme slots: owed write done (written %s), first build on the next pass", tostring(result))
  elseif tries >= THEME_SLOT_TRIES then
    -- Given up. Whatever it wrote is put back on the next passes before the first build; with nothing held
    -- (the module never loaded, or the write stopped before it took the radio's colours) the radio's
    -- colours stand and the build goes ahead.
    local holding = ThemeSlots ~= nil and ThemeSlots.holding()
    if not holding then state.themeSlotsOwed = nil end
    logf("error", "theme slots not written after %d tries: %s; %s", tries, tostring(result),
      holding and "radio colours put back first" or "nothing written")
  else
    logf("warn", "theme slots not written (try %d of %d): %s", tries, THEME_SLOT_TRIES, tostring(result))
  end
end

-- Model's radio edit takes place on the preferences this host already publishes. Retain the
-- original scalars before touching them so a stopped pass can undo an edit that did not reach
-- the writer. Once a write might have reached the card, keep the desired live values instead.
local function settleRadioSaveEdit()
  local edit = state.radioSaveEdit
  if not edit then return end
  if edit.phase == "prepared" or edit.phase == "refused" then
    for key in pairs(edit.desired) do edit.general[key] = edit.before[key] end
    edit.preferences.general = edit.previousGeneral
  end
  return edit
end

local reportSaveOutcome

local function recoverRadioSaveEdit(report)
  local edit = settleRadioSaveEdit()
  if not edit then return end
  local shared = _G.rfsuite and _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
  local desc = shared and shared.run and shared.run.desc
  local result = shared and shared.outcome and shared.outcome.result
  local pipelineOwns = (desc and desc.pageId == "setup_model" and desc.radioSettingsResult ~= nil)
    or (result and result.pageId == "setup_model" and result.radioSettingsResult ~= nil)
  if report and not state.isClosing and not pipelineOwns then
    local saved = edit.phase == "saved"
    local refused = edit.phase == "prepared" or edit.phase == "refused"
    local title = saved and (edit.fcPending and SAVE_TEXT.partial_title or SAVE_TEXT.saved_title)
      or refused and SAVE_TEXT.failed_title or SAVE_TEXT.not_confirmed_title
    local message = saved and SAVE_TEXT.radio_saved_message
      or refused and SAVE_TEXT.radio_not_saved or SAVE_TEXT.radio_unconfirmed
    if edit.fcPending then message = message .. " " .. SAVE_TEXT.radio_fc_not_started end
    reportSaveOutcome({ ok = saved and not edit.fcPending, title = title, message = message })
  end
  if state.radioSaveEdit == edit then state.radioSaveEdit = nil end
end

local function performSave(radioChanges, fcPending)
  recoverRadioSaveEdit(true)
  local edit
  if type(radioChanges) == "table" and next(radioChanges) ~= nil then
    local prefs = state.preferences
    local previous = prefs.general
    local general = type(previous) == "table" and previous or {}
    local before, desired = {}, {}
    for key, value in pairs(radioChanges) do
      before[key], desired[key] = general[key], value
    end
    edit = { preferences = prefs, previousGeneral = previous, general = general, before = before,
      desired = desired, phase = "prepared", fcPending = fcPending == true }
    state.radioSaveEdit = edit
    prefs.general = general
    for key, value in pairs(desired) do general[key] = value end
  end
  _G.rfsuite.preferences = state.preferences
  if edit then edit.phase = "attempted" end
  local ok, err, disposition = savePreferencesSafe(state.preferences)
  if edit then
    edit.phase = ok == true and "saved" or disposition == "refused" and "refused" or "unconfirmed"
    settleRadioSaveEdit()
  end
  if ok then applySavedScheme() end
  local acknowledge
  if edit then
    acknowledge = function()
      if state.radioSaveEdit == edit then state.radioSaveEdit = nil end
    end
  end
  return ok, err, disposition, acknowledge
end

local function isSerialMemoryLogEnabled()
  local general = state.preferences and state.preferences.general
  return type(general) == "table" and general.enable_serial_debug == true and type(serialWrite) == "function"
end

-- What is LEFT, as opposed to what the suite is holding. `collectgarbage("count")` answers the
-- second and cannot answer the first, and only the first says how close the next build is to
-- the wall. Returns nil where the platform does not instrument it -- see MEM_FREE_MIN_KB.
local function readFreeHeapKb()
  if type(getAvailableMemory) ~= "function" then
    return nil
  end

  local ok, bytes = pcall(getAvailableMemory)
  bytes = ok and tonumber(bytes) or nil
  if not bytes then
    return nil
  end

  local freeKb = math.floor(bytes / 1024 + 0.5)
  if freeKb < MEM_FREE_MIN_KB then
    return nil
  end

  return freeKb
end

-- Running out of Lua heap is the one failure the guards in this file cannot catch: the firmware
-- closes the whole Lua state rather than raising into the script, so there is no pcall between
-- it and the pilot. It can be seen coming, and that is what the warning below is for.
local function logMemoryUsage(now, deferred)
  local tickNow = tonumber(now) or 0
  if tickNow > 0 and state.memLastTick > 0 and (tickNow - state.memLastTick) < MEM_LOG_INTERVAL_TICKS then
    return
  end
  state.memLastTick = tickNow > 0 and tickNow or (state.memLastTick or 0)

  local freeKb = readFreeHeapKb()

  -- Deliberately not behind the log level or the card switch: this writes a line once per
  -- crossing, and the run it has to survive is the one where nobody switched anything on.
  if freeKb then
    if freeKb < MEM_LOW_FREE_KB and not state.memLowWarned then
      state.memLowWarned = true
      pcall(Log.emit, "mem", "low heap: free_kb=" .. tostring(freeKb), "warn")
    elseif freeKb >= MEM_LOW_CLEAR_KB and state.memLowWarned then
      state.memLowWarned = false
    end
  end

  -- The state line, every STATE_LINE_INTERVAL_TICKS, the same shape the dashboard writes. Hosted,
  -- this file runs in the dashboard's Lua state and the dashboard's own line already reports it,
  -- so a second one here would only say the same thing twice. Like the other periodic work it
  -- steps aside on a pass that has just built a page; its timer is not advanced, so it is written
  -- on the next pass instead.
  if deferred or state.hosted or not (Log and type(Log.recording) == "function" and Log.recording()) then
    return
  end
  if tickNow > 0 and state.stateLineTick > 0 and (tickNow - state.stateLineTick) < STATE_LINE_INTERVAL_TICKS then
    return
  end
  state.stateLineTick = tickNow
  -- What the telemetry decoder in this state did since the last line (telemetry_bg/drain.lua).
  local decoder = _G.rfsuite and _G.rfsuite.telemetryDecoder
  local summary = type(decoder) == "table" and type(decoder.summary) == "function"
    and decoder.summary() or "decoder -"
  pcall(Log.emitf, "rfsuite.ui", "info", "state: page %s, %s, %s",
    tostring(state.activePageMenuId or "-"), Log.resources(), summary)
end

local function resolveLocaleFromSystem()
  -- Always reload module on init so locale behavior changes are picked up
  -- immediately and not held back by stale cached globals.
  local chunk = loadScript(_G.rfsuite.paths.core .. "/lib/system_locale.lua", "t")
  if chunk then
    local ok, localeMod = pcall(chunk)
    if ok and type(localeMod) == "table" and type(localeMod.resolveSystemLanguage) == "function" then
      if type(_G) == "table" then
        _G.__rfsuite_system_locale_module = localeMod
      end
      local okResolve, locale = pcall(localeMod.resolveSystemLanguage, "en")
      if okResolve and type(locale) == "string" and locale ~= "" then
        return locale
      end
    end
  end

  return "en"
end

local function buildPageContext()
  return {
    i18n = state.i18n,
    preferences = state.preferences,
    menu = state.menu,
    manifest = state.manifest,
    refresh = M.buildUI,
    savePreferences = performSave
  }
end

-- Ends every page the registry holds: the page on screen loses its reads first, so none of them
-- can come back to a torn-down tree, and each page's onClose then runs -- which is where a page
-- queues the write that switches its override off or rolls back a live change. Those writes stay
-- on the queue under the page's client. Safe to run more than once and in any phase: once the
-- closing sequence has let go of the registry there is nothing left to release.
local function releasePages()
  recoverRadioSaveEdit(false)
  if state.activePageMenuId ~= nil and MspRuntime and type(MspRuntime.dropClientReads) == "function" then
    pcall(MspRuntime.dropClientReads, mspClientForMenu(state.activePageMenuId))
  end
  if PageRegistry and type(PageRegistry.releaseAll) == "function" then
    logToFile("Releasing all pages in registry.")
    -- Stopped beside a page's close hook (the instruction limit, raised once in a pass): called again for what is left.
    if not pcall(PageRegistry.releaseAll, buildPageContext()) then pcall(PageRegistry.releaseAll, buildPageContext()) end
  elseif state.activePageMenuId and PageRegistry and type(PageRegistry.release) == "function" then
    logToFile("Releasing active page: " .. tostring(state.activePageMenuId))
    pcall(PageRegistry.release, state.activePageMenuId, buildPageContext())
  end
  state.activePageMenuId = nil
  state.pageBuildFailed = nil
  if MspRuntime and type(MspRuntime.setDefaultClient) == "function" then
    pcall(MspRuntime.setDefaultClient, TOOL_MSP_CLIENT)
  end
end

function scheduleBuildUI(withGc)
  state.pendingBuildUI = true
  if withGc == true then
    state.pendingGcAfterBuild = true
  end
end

-- The `requestRebuild` handed to a page, a dialog or the help view is always one of
-- these two calls. Written inline at six sites, a closure was built every time the
-- table around it was: once per scene build at five of them, and once per frame at
-- the sixth, which is the active page's wakeup in `M.run`.
local function requestRebuild() scheduleBuildUI(false) end
local function requestRebuildWithGc() scheduleBuildUI(true) end
-- For a page whose rebuild shows another view of it (a list's next window, a list row's detail),
-- which starts at its top rather than at the scroll the previous view had.
local function requestRebuildAtTop()
  state.pageScrollTop = true
  scheduleBuildUI(false)
end

-- The page body's `scrolled` and `scrollTo`, shared by every build, so no closure is made per
-- build. EdgeTX calls `scrolled` on every scroll of the body (finger, focus, animation steps) and
-- asks `scrollTo` on every pass, scrolling only when the answer differs from where the body is. So
-- while a page is up the answer is where the body already is and nothing is pulled, and after a
-- rebuild, whose new body starts at the top, the answer differs once and puts the view back.
-- `pageScrollLive` is closed when a scene build starts and opened once lvgl.build has made the page
-- (openPageScroll): anything the old body reports while it is torn down, or the new one while it is
-- built, is not taken for the pilot's position. The page object asks `scrollTo` once as it is
-- created, before its rows exist, and that ask cannot scroll; only the asks after the build count.
-- The rotary focus is not kept: EdgeTX has no call that sets it, so after a rebuild it is on the
-- page's first control again.
-- The scroll that puts the view back is bounded by the new content and reports where it ended
-- through `scrolled`. A rebuilt page too short to scroll does not move at all and reports nothing,
-- so a restore still unanswered at the RESTORE_ASKS-th ask after the build means the body is at its
-- top: that ask and every one after it answer the top, rather than the old place on every pass.
local RESTORE_ASKS = 3

local function keepPageScroll(_, y)
  if state.pageScrollLive and type(y) == "number" and y >= 0 then
    state.pageScrollY = math.floor(y)
    state.pageScrollRestoring = 0
  end
end

local function pageScrollPosition()
  local left = state.pageScrollRestoring
  if state.pageScrollLive and left > 0 then
    left = left - 1
    state.pageScrollRestoring = left
    if left == 0 then
      state.pageScrollY = 0
      logf("trace", "page body did not move back, kept at its top")
    end
  end
  return 0, state.pageScrollY
end

-- Called once lvgl.build has made a page: from here on the body's reports are the pilot's, and a
-- kept place is asked for until the body reports it, RESTORE_ASKS times at most.
local function openPageScroll()
  state.pageScrollLive = true
  state.pageScrollRestoring = state.pageScrollY > 0 and RESTORE_ASKS or 0
  if state.pageScrollRestoring > 0 then
    logf("trace", "page body asked back to %d after its rebuild", state.pageScrollY)
  end
end

-- Has Save been pressed on the page that is up, and nothing of it is written yet?
local function unsentSave()
  local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
  return SavePipeline ~= nil and MspRuntime ~= nil and shared ~= nil
    and (state.pendingSaveAction ~= nil or (shared.run ~= nil and shared.run.confirm == true and shared.run.result == nil))
end

-- Is a save going on? The header's Save cannot be pressed then. The radio asks its button again and again, and the answer is worked
-- out each time from what is really under way, so there is nothing to give back in any ending: a press that is not carried out
-- yet, a save of the pipeline with its restart or a write from elsewhere, an ESC's write and what its page does behind it, and the
-- page reading back what was stored (lib/settings_core/record_reader.lua, stored).
local function saveHeld()
  if state.pendingSaveAction then return true end
  local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
  if shared and (shared.run or shared.waiting and shared.waiting[1]) then return true end
  if not MspRuntime or type(MspRuntime.pageWrite) ~= "function" then return false end
  if MspRuntime.pageWrite() then return true end
  local visit = MspRuntime.getState().pageVisit
  if visit == nil then return false end
  return visit.saves ~= nil and visit.saves() or visit.readsBack ~= nil and visit.readsBack() or false
end

-- The connected model's settings are marked as not to be saved: read from the card again, before the page that shows them
-- opens and before they are saved (lib/model_preferences.lua, readAgain).
local function askCardAgain()
  local prefs = _G.rfsuite.session and _G.rfsuite.session.modelPreferences
  if type(prefs) ~= "table" or prefs.loadError == nil then return end
  local store = loadModule("lib/model_preferences.lua")
  if type(store) == "table" and type(store.readAgain) == "function" then store.readAgain() end
end

local function syncActivePageModule()
  local currentMenuId = state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
  if state.activePageMenuId == currentMenuId then
    return
  end
  -- Which visit this is, for a page that keeps something for one visit only (`ctx.visit`). Counted
  -- before the outgoing page is released: the release can be stopped at the instruction limit, and the
  -- page's module is kept all the same, so its own close is no proof that a visit has ended.
  state.pageVisit = (state.pageVisit or 0) + 1
  -- Its first wakeup starts its reads, and waits while the notice of a save covers it (M.run).
  state.pageNotWoken, state.pipelineTries = true, 0

  -- Take the outgoing page's reads back before it is released. Every one of them carries a
  -- processReply that closes over the widgets this rebuild is about to destroy, so a reply that
  -- arrives after the release runs against a tree that no longer exists. This happens first
  -- because the release itself queues work -- the override and rollback resets -- and that work
  -- must not be dropped again as part of the page it belongs to.
  ensureMspRuntime()
  if state.activePageMenuId ~= nil and MspRuntime and type(MspRuntime.dropClientReads) == "function" then
    pcall(MspRuntime.dropClientReads, mspClientForMenu(state.activePageMenuId))
  end

  if state.activePageMenuId and PageRegistry and PageRegistry.release then
    -- The outgoing page's controls go before what they read does. The build that replaces them comes in
    -- this same call, but hosted it can be stopped before its own clear, and EdgeTX then asks the old
    -- controls for their state: one that raises disables the widget.
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    -- Guarded for the reason the close path already guards the same call: what runs here is the
    -- page's own release code, and a raise in it would take the menu transition down with it --
    -- leaving the tool gone on the way to a page that had nothing wrong with it.
    local okRelease, errRelease = pcall(PageRegistry.release, state.activePageMenuId, buildPageContext())
    -- Stopped beside the page's close hook, as in releasePages.
    if not okRelease then okRelease = pcall(PageRegistry.release, state.activePageMenuId, buildPageContext()) end
    if not okRelease then
      reportHookCrash("PageRegistry.release", state.activePageMenuId, errRelease)
    end
  end

  -- A page that asked for its code to leave once the pilot has left its area (visitMenu in
  -- app/pages/init.lua) has its chunks let go here, on the transition out of that area. Nothing
  -- is collected now, with the next page's build still to come in this call.
  if PageRegistry and type(PageRegistry.endVisits) == "function" then
    local okEnd, ended, chunks = pcall(PageRegistry.endVisits, currentMenuId)
    if not okEnd then
      reportHookCrash("PageRegistry.endVisits", currentMenuId, ended)
    elseif type(ended) == "number" and ended > 0 then
      logf("debug", "page area left for %s: %d visit(s) ended, %d chunk(s) let go", tostring(currentMenuId), ended, chunks or 0)
    end
  end

  -- With what is left at that moment, read after the previous page was released: the line
  -- before and the line after a visit say what the visit kept. Only built at a level that
  -- writes the line.
  if Log and type(Log.wanted) == "function" and Log.wanted("debug") and type(Log.resources) == "function" then
    logf("debug", "page %s -> %s, %s", tostring(state.activePageMenuId), tostring(currentMenuId), Log.resources())
  end
  -- From here everything queued belongs to the page that is up, without the page saying so: the
  -- pages hold the queue itself and most of them name no client. It also ties what the page writes to
  -- the flight controller on the link now. Before the page counts as the active one, and not guarded:
  -- a pass the instruction limit stops here comes through again, and no page is up without it.
  if MspRuntime and type(MspRuntime.setDefaultClient) == "function" then
    MspRuntime.setDefaultClient(mspClientForMenu(currentMenuId), not state.menu.isRoot())
    if not state.menu.isRoot() then
      askCardAgain()
      ensurePageRegistry()
      if PageRegistry and PageRegistry.open then
        PageRegistry.open(currentMenuId, MspRuntime.pageLink(), buildPageContext())
      end
    end
  end
  state.activePageMenuId = currentMenuId
  -- A scroll is kept for the page it was made on; another page, or the same one opened again,
  -- starts at its top.
  state.pageScrollY = 0
  -- The page the tool was opened on (see openLanding) is that only until another one is up.
  if state.landingMenuId ~= nil and currentMenuId ~= state.landingMenuId
    and state.visitMenuId ~= state.landingMenuId then
    state.landingMenuId = nil
  end
  -- The latch belongs to the page that is leaving. Re-entering it is a fresh attempt.
  state.pageBuildFailed = nil
  state.buildLimitStops = 0
  -- The page that has just come up has not been drawn yet (see drawPendingPage).
  state.firstDrawMenuId = currentMenuId
end

-- ── Handlers ─────────────────────────────────────────────────────────────────

-- Leave the page that is open and go back up the menu.
--
-- This is the tail of the back handler below, lifted out so it has a second caller: a page that
-- offers its own way out. Without it a page can only be left with the key, because the ctx it is
-- built with carries a rebuild and no exit -- so a button that means "close this" has nothing to
-- call and does nothing at all, which is what the setup assistant's own Close button did.
local function leaveCurrentPage(fromEvent)
  -- The back debounce is stamped HERE rather than at the call site, because this is now the one
  -- exit both the key and a page's own Close button take. Stamped on both paths: a press that
  -- closes the tool has to arm it exactly as a press that steps up a level does.
  local now = (type(getTime) == "function" and getTime()) or 0
  state.armedFeedbackUntil = nil
  state.armedFeedbackText = nil
  if not (state.menu and not state.menu.isRoot()) then
    state.lastBackTick = now
    state.isClosing = true
    return
  end

  -- The page a host opened the tool on (openLanding): the pilot came from the host and not from
  -- the menu above the page, so leaving the page closes the tool, as leaving the menu does.
  if state.landingMenuId ~= nil and state.menu.getCurrentMenuId() == state.landingMenuId then
    logf("trace", "back on the landing %s closes the tool", tostring(state.landingMenuId))
    state.lastBackTick = now
    state.isClosing = true
    return
  end

  local didGoBack = false
  if state.menu.goBack and state.menu.goBack() then
    didGoBack = true
    state.focusIndex = 0
  end

  if not didGoBack and state.menu.getActiveSection and state.menu.setActiveSection then
    local section = state.menu.getActiveSection()
    if section and section.id then
      state.menu.setActiveSection(section.id)
      state.focusIndex = 0
    end
  end

  if fromEvent then
    state.suppressBackFrames = 6
  end
  state.lastBackTick = now
  scheduleBuildUI(true)
end

-- The notice about the user level was read: the level it names is stored, so it is not shown again.
-- Armed nothing is written to the card, and where the file could not be opened no level stays in the
-- settings either: the next start says it once more. After a write that broke off the level stays in
-- this session's settings, and a later save stores it.
-- The next screen is asked for first: a save that is stopped must not leave the notice standing.
function M.closeLevelNotice()
  scheduleBuildUI(false)
  state.levelNoticeVisible, state.levelNoticeOnScreen = false, false
  if state.menu.conditions.modelArmed == true or isModelArmed() then -- armed by now, or already at the last pass
    logf("debug", "user level not stored, the model is armed")
    return
  end
  local ok, err, _, acknowledge = performSave({ user_level = "beginner" })
  if acknowledge then acknowledge() end
  logf(ok and "info" or "warn", "user level beginner stored: %s", ok and "yes" or tostring(err))
end

local function onBack(source, ev)
  logToFile("onBack called source=" .. tostring(source) .. " ev=" .. tostring(ev))
  logf("debug", "back source=%s ev=%s at=%s", tostring(source), tostring(ev),
    tostring(state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId()))

  if state.isClosing then
    return
  end

  local now = (type(getTime) == "function" and getTime()) or 0
  if now > 0 and (state.lastBackTick or 0) > 0 and (now - state.lastBackTick) < 35 and (now - state.lastBackTick) >= 0 then
    logf("debug", "back dropped by debounce (dt=%d ticks)", now - state.lastBackTick)
    return
  end

  local fromEvent = source == "event"

  if state.backGestureActive then
    return
  end
  state.backGestureActive = true

  -- Stamped as soon as the press is accepted rather than only where it ends up. There is more
  -- than one route to this function, so one press can still be delivered twice on a radio or a
  -- screen that produces both; leaveCurrentPage used to be the only place that stamped, which
  -- left every branch above it undebounced -- a page's own back hook included, and that is the
  -- one that owns a multi-level ladder. A press that is dropped by the test above returns
  -- before this line, so the window does not keep sliding while a key is held.
  state.lastBackTick = now

  -- Back while the question about unsaved changes stands is the answer "stay": the box goes and
  -- the page comes back with its changes. A second press in a row can therefore never discard.
  if state.leavePromptVisible then
    state.leavePromptVisible = false
    state.leavePromptAnswers = nil
    if fromEvent then
      state.suppressBackFrames = 6
    end
    scheduleBuildUI(false)
    return
  end

  -- A save that reboots holds the page: the values are on their way to a flight controller that
  -- is about to restart, and leaving would put a page on screen showing what it read before.
  -- Once the settings are in EEPROM there is nothing left to protect, so from that moment the
  -- same press dismisses the overlay and the pipeline carries on without a screen.
  -- A save that has just reported itself is not holding the page -- it is holding a notice, and
  -- the press that would leave the page reads it instead.
  -- A save with no pipeline reports into the same notice, and the press that would leave the
  -- page reads that notice away instead.
  if state.saveOutcome then
    state.saveOutcome = nil
    state.saveOverlayVisible = false
    if fromEvent then
      state.suppressBackFrames = 6
    end
    scheduleBuildUI(false)
    return
  end

  if SavePipeline and type(SavePipeline.hasOutcome) == "function" and SavePipeline.hasOutcome() then
    SavePipeline.dismiss()
    if fromEvent then
      state.suppressBackFrames = 6
    end
    scheduleBuildUI(false)
    return
  end

  -- A save that waits for another one to end has sent nothing: Back takes the press back, and the page keeps its values.
  if state.saveWaitsSince then
    state.pendingSaveAction, state.saveWaitsSince = nil, nil
    state.saveOverlayVisible = false
    scheduleBuildUI(false)
    return
  end
  -- Pressed Save, and nothing of it is out yet: the page stays until it is (its values are what will be sent).
  if state.pendingSaveAction or MspRuntime and type(MspRuntime.pageWrite) == "function" and MspRuntime.pageWrite() == "asking" then
    return
  end

  if SavePipeline and type(SavePipeline.blocksNavigation) == "function"
    and SavePipeline.blocksNavigation() then
    if SavePipeline.isDismissible() then
      SavePipeline.dismiss()
      if fromEvent then
        state.suppressBackFrames = 6
      end
      scheduleBuildUI(false)
    end
    return
  end

  -- Back on the notice about the user level reads it, as its button does, and only where it is the one on
  -- screen, which buildScene says: several others are drawn before it.
  if state.levelNoticeOnScreen then
    if fromEvent then
      state.suppressBackFrames = 6
    end
    M.closeLevelNotice()
    return
  end

  if state.helpContent then
    closeHelpDialogIfOpen()
    if fromEvent then
      state.suppressBackFrames = 6
    end
    scheduleBuildUI(false)
    return
  end

  local currentMenuId = state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
  if currentMenuId then
    ensurePageRegistry()
    local pageModule = PageRegistry and PageRegistry.get and PageRegistry.get(currentMenuId) or nil
    if pageModule and type(pageModule.onBack) == "function" then
      -- A page whose back hook raised has not handled the press. Falling through to the menu's
      -- own back is what still gets the pilot off a page that cannot answer.
      local ok, handled = pcall(pageModule.onBack, {
        requestRebuild = requestRebuildWithGc,
        i18n = state.i18n
      })
      if not ok then
        reportHookCrash("activePage.onBack", currentMenuId, handled)
        handled = false
      end
      if handled == true then
        if fromEvent then
          state.suppressBackFrames = 6
        end
        -- The page took Back to show another view of itself, which starts at its top.
        state.pageScrollTop = true
        scheduleBuildUI(true)
        return
      end
    end

    -- Leaving releases the page, and with it every value changed on it and not saved. A page
    -- that can tell says so through `hasUnsavedChanges`, and then the pilot is asked first --
    -- where the header offers Save, since that is the other answer. Not while the model is
    -- armed: a save to the flight controller is refused then, and a question standing between
    -- the pilot and the way out is the one thing that must not be.
    -- Nor while a save of this page is still on its way: its notice is what is on screen, and
    -- the page's flag only clears once the write has answered. Back then behaves as before.
    local saving = state.pendingSaveAction ~= nil
      or (SavePipeline and type(SavePipeline.isForegroundActive) == "function" and SavePipeline.isForegroundActive())
    if pageModule and type(pageModule.hasUnsavedChanges) == "function" and state.headerSaveOffered
      and not saving and not isModelArmed() then
      local ok, unsaved = pcall(pageModule.hasUnsavedChanges)
      if not ok then
        reportHookCrash("activePage.hasUnsavedChanges", currentMenuId, unsaved)
      elseif unsaved == true then
        logf("debug", "leave prompt on %s", tostring(currentMenuId))
        state.leavePromptAnswers = nil
        state.leavePromptVisible = true
        if fromEvent then
          state.suppressBackFrames = 6
        end
        scheduleBuildUI(false)
        return
      end
    end
  end

  leaveCurrentPage(fromEvent)
end

local function onHelp()
  if state.helpContent then return end

  local menuId = state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
  if not menuId then return end

  local function resolveI18nHelpMessageFromPagePath(id)
    if not (state.i18n and type(state.i18n.t) == "function") then
      return nil
    end
    ensurePageRegistry()
    local pagePathByMenuId = PageRegistry and PageRegistry.pagePathByMenuId or nil
    local pagePath = type(pagePathByMenuId) == "table" and pagePathByMenuId[id] or nil
    if type(pagePath) ~= "string" or pagePath == "" then
      return nil
    end

    if string.sub(pagePath, -9) == "/page.lua" then
      pagePath = string.sub(pagePath, 1, -10)
    end

    local pageKey = string.gsub(pagePath, "/", "_")
    local i18nKey = "pages." .. pageKey .. ".help_message"
    local translated = state.i18n.t(i18nKey)
    if type(translated) == "string" and translated ~= "" and translated ~= i18nKey then
      return translated
    end
    return nil
  end

  ensureHelpRegistry()

  local helpCtx = {
    i18n = state.i18n,
    preferences = state.preferences,
    menu = state.menu,
    manifest = state.manifest
  }

  local helpData = nil
  local page = getActivePageModule()
  if page and type(page.onHelp) == "function" then
    local okHelp, fromPage = pcall(page.onHelp, helpCtx)
    if okHelp then
      helpData = fromPage
    else
      reportHookCrash("activePage.onHelp", menuId, fromPage)
      -- The hook did not answer, so the registry is asked exactly as it is for a page that
      -- offers no hook at all. A help text is not worth ending the tool over.
      if HelpRegistry and HelpRegistry.get then
        helpData = HelpRegistry.get(menuId, helpCtx)
      end
    end
  elseif HelpRegistry and HelpRegistry.get then
    helpData = HelpRegistry.get(menuId, helpCtx)
  end

  local message = nil
  if type(helpData) == "string" then
    message = helpData
  elseif type(helpData) == "table" then
    message = helpData.message or helpData.text
  end
  if type(message) ~= "string" or message == "" then
    message = resolveI18nHelpMessageFromPagePath(menuId)
    if (type(message) ~= "string" or message == "") and state.menu.getCurrentMenuHelp then
      message = state.menu.getCurrentMenuHelp()
    end
    if type(message) ~= "string" or message == "" then
      return
    end
  end

  local title = state.menu.getHeaderTitle and state.menu.getHeaderTitle() or ""
  local subtitle = nil
  local breadcrumb = state.menu.getHeaderBreadcrumb and state.menu.getHeaderBreadcrumb() or ""
  if breadcrumb == "" and state.menu.getBreadcrumb then
    breadcrumb = state.menu.getBreadcrumb() or ""
  end
  if breadcrumb ~= "" then
    subtitle = shortenBreadcrumb(breadcrumb)
  end

  state.helpContent = message
  state.helpPageTitle = title
  state.helpPageSubtitle = subtitle
  scheduleBuildUI(false)
end

local function openPageHelpDialog(message, title, subtitle)
  if type(message) ~= "string" or message == "" then
    return
  end

  state.helpContent = message
  state.helpPageTitle = title
  state.helpPageSubtitle = subtitle
  scheduleBuildUI(false)
end

local function onStar()
  local page = getActivePageModule()
  if page and type(page.onStar) == "function" then
    closeHelpDialogIfOpen()
    local okStar, shouldRebuild = pcall(page.onStar, {
      i18n = state.i18n,
      preferences = state.preferences,
      menu = state.menu,
      refresh = M.buildUI
    })
    if not okStar then
      reportHookCrash("activePage.onStar", state.activePageMenuId, shouldRebuild)
      -- A hook that raised has said nothing about a rebuild, and whatever it changed before it
      -- raised is what the screen is now showing: repaint, as a hook returning nothing does.
      scheduleBuildUI(false)
    elseif shouldRebuild ~= false then
      scheduleBuildUI(false)
    end
    return
  end

  state.helpContent = "Star action is reserved for standard functions."
  state.helpPageTitle = (state.i18n and state.i18n.t and state.i18n.t("app.help.title")) or "Help"
  scheduleBuildUI(true)
end

getActivePageModule = function()
  if not state.menu then return nil end
  local menuId = state.menu.getCurrentMenuId and state.menu.getCurrentMenuId()
  if not menuId then return nil end
  ensurePageRegistry()
  return PageRegistry and PageRegistry.byMenuId and PageRegistry.byMenuId[menuId]
end

-- Closes the dialog object only and leaves the help CONTENT in place: buildUI needs it for
-- the repaint it is performing. Every real dismissal uses closeHelpDialogIfOpen instead.
local function closeHelpDialogHandle()
  if state.helpDialog and type(state.helpDialog.close) == "function" then
    pcall(state.helpDialog.close, state.helpDialog)
  end
  state.helpDialog = nil
end

closeHelpDialogIfOpen = function()
  closeHelpDialogHandle()
  state.helpContent = nil
  state.helpPageTitle = nil
  state.helpPageSubtitle = nil
end

local function applyLocaleFromPreferences()
  -- No longer needed, active language is hardcoded at compile time.
end

local function getMspUnsupportedDialogModule()
  if mspUnsupportedDialogLoadTried then
    return mspUnsupportedDialogModule
  end
  mspUnsupportedDialogLoadTried = true
  mspUnsupportedDialogModule = loadModule("ui/msp_unsupported_dialog.lua")
  return mspUnsupportedDialogModule
end

local confirmDialogModule = nil
local confirmDialogLoadTried = false
local function getConfirmDialogModule()
  if confirmDialogLoadTried then
    return confirmDialogModule
  end
  confirmDialogLoadTried = true
  confirmDialogModule = loadModule("ui/confirm_dialog.lua")
  return confirmDialogModule
end

local function maybeShowUnsupportedMspDialog()
  if not state.i18n then
    return
  end

  local root = _G and _G.rfsuite
  local session = root and root.session
  local diagnostics = root and root.diagnostics
  if type(session) ~= "table" and type(diagnostics) ~= "table" then
    return
  end

  local function tr(key, fallback)
    local value = state.i18n.t and state.i18n.t(key) or nil
    if type(value) ~= "string" or value == "" or value == key then
      return fallback
    end
    return value
  end

  local apiSupported = nil
  if type(session) == "table" and session.apiSupported ~= nil then
    apiSupported = session.apiSupported
  elseif type(diagnostics) == "table" and diagnostics.apiSupported ~= nil then
    apiSupported = diagnostics.apiSupported
  end

  if apiSupported == true then
    return
  end

  if apiSupported ~= false then
    return
  end

  -- The version the board answered with. `apiVersion` itself is reset to "0" by the refusal,
  -- which is what this notice used to name.
  local apiVersion = nil
  if type(session) == "table" and session.refusedApiVersion ~= nil then
    apiVersion = session.refusedApiVersion
  elseif type(session) == "table" and session.apiVersion ~= nil then
    apiVersion = session.apiVersion
  elseif type(diagnostics) == "table" and diagnostics.apiVersion ~= nil then
    apiVersion = diagnostics.apiVersion
  end
  local version = tostring(apiVersion or "?")

  local supported = "-"
  ensureVersion()
  if Version and type(Version.getSupportedMspApiVersionsString) == "function" then
    supported = Version.getSupportedMspApiVersionsString() or "-"
  end

  local title = tr("app.msp.unsupported_title", "Unsupported MSP API")
  local prefix = tr("app.msp.unsupported_message_prefix", "MSP API version ")
  local suffix = tr("app.msp.unsupported_message_suffix", " is not supported.")
  local supportedLabel = tr("app.msp.supported_label", "Supported: ")
  local minimum = tr("app.msp.minimum_firmware", "This suite needs Rotorflight 4.6 or newer.")
  local message = prefix .. version .. suffix .. "\n" .. supportedLabel .. tostring(supported)
    .. "\n" .. minimum

  local dialog = getMspUnsupportedDialogModule()
  if dialog then
    local shown = dialog.show({
      title = title,
      message = message,
      version = version,
      onFallback = function(fallbackTitle, fallbackMessage)
        state.helpContent = fallbackMessage
        state.helpPageTitle = fallbackTitle
        state.helpPageSubtitle = nil
        scheduleBuildUI(false)
      end
    })
    if shown then
      return
    end
  end

  -- Ultimate fallback if dialog module failed to load.
  state.helpContent = message
  state.helpPageTitle = title
  state.helpPageSubtitle = nil
  scheduleBuildUI(false)
end

local function maybeShowMspLinkConfigDialog()
  if not state.i18n then
    return
  end

  local root = _G and _G.rfsuite
  local session = root and root.session
  local diagnostics = root and root.diagnostics
  if type(session) ~= "table" and type(diagnostics) ~= "table" then
    return
  end

  local function tr(key, fallback)
    local value = state.i18n.t and state.i18n.t(key) or nil
    if type(value) ~= "string" or value == "" or value == key then
      return fallback
    end
    return value
  end

  local errKind = nil
  local errMsg = nil
  local errAt = 0
  if type(session) == "table" then
    errKind = session.mspErrorKind or errKind
    errMsg = session.mspLastError or errMsg
    errAt = tonumber(session.mspLastErrorAt) or errAt
  end
  if (not errKind or errKind == "") and type(diagnostics) == "table" then
    errKind = diagnostics.mspErrorKind or errKind
    errMsg = diagnostics.mspLastError or errMsg
    errAt = tonumber(diagnostics.mspLastErrorAt) or errAt
  end

  if errKind ~= "no_reply" then
    if not errMsg or errMsg == "" then
      state.mspLinkConfigWarningAt = 0
    end
    return
  end

  if errAt > 0 and state.mspLinkConfigWarningAt == errAt then
    return
  end

  local title = tr("app.msp.no_reply_title", "Flight Controller Not Responding")
  local l1 = tr("app.msp.no_reply_message_1", "No MSP reply from flight controller.")
  local l2 = tr("app.msp.no_reply_message_2", "Check that FEATURE_TELEMETRY is enabled and the MSP serial port is configured.")
  local l3 = tr("app.msp.no_reply_message_3", "For ELRS, verify that Packet Rate and Packet Ratio match.")
  local message = l1 .. "\n\n" .. l2 .. "\n\n" .. l3

  local dialog = getMspUnsupportedDialogModule()
  if dialog then
    local shown = dialog.show({
      title = title,
      message = message,
      onFallback = function(fallbackTitle, fallbackMessage)
        state.helpContent = fallbackMessage
        state.helpPageTitle = fallbackTitle
        state.helpPageSubtitle = nil
        scheduleBuildUI(false)
      end
    })
    if shown then
      state.mspLinkConfigWarningAt = errAt > 0 and errAt or (state.mspLinkConfigWarningAt + 1)
      return
    end
  end

  state.helpContent = message
  state.helpPageTitle = title
  state.helpPageSubtitle = nil
  state.mspLinkConfigWarningAt = errAt > 0 and errAt or (state.mspLinkConfigWarningAt + 1)
  scheduleBuildUI(false)
end

local function readFblConnected()
  if MspRuntime and type(MspRuntime.isFblConnected) == "function" then
    return MspRuntime.isFblConnected()
  end

  local root = _G and _G.rfsuite
  local session = root and root.session
  if type(session) == "table" and session.fblConnected ~= nil then
    return session.fblConnected == true
  end

  return false
end

local function returnToRootOnDisconnect()
  if not state.menu or state.menu.isRoot() then
    return
  end
  local page = getActivePageModule()
  if page and page.handlesDisconnect == true then return end
  -- A menu's definition can say the same; a theme's settings opened for a model do, the grid of their
  -- pages and each page, which has not said so itself before its first build.
  local menuDef = state.menu.menus and state.menu.menus[state.menu.getCurrentMenuId()] or nil
  if menuDef and menuDef.handlesDisconnect == true then return end

  -- A visit from the host's menu goes back there: the place the pilot came from shows what the lost
  -- link means for each of its rows, and the tool's root would be a screen the pilot never asked for.
  if state.visitMenuId ~= nil then
    -- A save that restarts the board takes the link with it, and its outcome is the pilot's to read:
    -- it holds the page until then, and the back key leaves as it does from any page.
    if SavePipeline and (SavePipeline.blocksNavigation() or SavePipeline.hasOutcome()) then
      logf("info", "link lost on a visit to %s, the save holds the page", tostring(state.visitMenuId))
      return
    end
    logf("info", "link lost on a visit to %s, the tool closes", tostring(state.visitMenuId))
    closeHelpDialogIfOpen()
    state.leavePromptVisible = false
    state.leavePromptAnswers = nil
    state.isClosing = true
    return
  end

  closeHelpDialogIfOpen()
  state.pendingMenuOpen = nil
  state.pendingPageOpen = nil
  -- Nothing can be saved over a link that has gone, so the question is not asked: the page goes
  -- with the rest of the menu.
  state.leavePromptVisible = false
  state.leavePromptAnswers = nil

  local stepped = false
  while state.menu and (not state.menu.isRoot()) do
    if state.menu.goBack and state.menu.goBack() then
      stepped = true
    else
      break
    end
  end

  if stepped then
    state.focusIndex = 0
    scheduleBuildUI(false)
  end
end

-- The ESC protocols an entry of the ESC tools menu, or of ESC & Motors, is enabled for (14 is
-- SRXL2 from MSP API 12.10; that entry carries the version floor itself). Built once and kept for as long as
-- this file is loaded: the function below runs on every pass of run(), on every page, and a
-- constructor inside it would build a new table on every pass whether or not a flight controller
-- is connected.
local ESC_PROTOCOLS = {1, 3, 4, 6, 7, 9, 10, 12, 14}
-- getTime() ticks (10 ms) before either menu asks again for a protocol it failed to read.
local ESC_PROTO_RETRY_TICKS = 500

-- What the root menu's tiles are, apart from whether each is enabled: a change of the conditions
-- that leaves this as it is can be applied without drawing the menu again.
local function rootTileLayout(flatCards)
  local parts = {}
  for i = 1, #flatCards do
    local card = flatCards[i]
    local data = card.data or {}
    parts[i] = tostring(card.sectionId) .. "/" .. tostring(card.id) .. "|" .. tostring(data.text)
      .. "|" .. tostring(data.icon) .. "|" .. tostring(data.lockedByArm == true) .. "|" .. tostring(data.done == true)
  end
  return table.concat(parts, ";")
end

-- A change of the conditions on the root menu that only enables or greys out tiles: the tiles ask
-- for their state on the firmware's refresh pass (ui/tiles.lua), so the new state is written where
-- they read it and nothing is drawn again. A build would clear the scene, and the firmware's wheel
-- focus with it -- a pilot who turned to a tile before the flight controller answered would find
-- the focus back on the first one. Answers false where the menu has to be drawn: not on the root
-- menu, or a tile comes, goes or changes its face (a hidden entry, the armed badge).
local function refreshRootTilesInPlace()
  local drawn = state.rootDrawn
  if not drawn or not Tiles or state.initialLoad or not state.menu.isRoot() then return false end
  local flatCards = Tiles.flattenRootCards(state.menu.getRootGroups())
  -- The layout drawn is worked out here, from the cards it was built from, rather than at every build:
  -- a build of the root menu is far more frequent than a change of the conditions under it.
  if rootTileLayout(flatCards) ~= rootTileLayout(drawn.cards) then return false end
  for i = 1, #flatCards do
    local card = flatCards[i]
    drawn.enabled[tostring(card.sectionId) .. "/" .. tostring(card.id)] = card.data.enabled ~= false
  end
  return true
end

-- Applies a change of the menu conditions to the root menu: in place where it can, otherwise by a
-- build. Marked as owed before the conditions are touched (by the caller) and cleared only once it
-- is through, because opened from the dashboard a pass can be stopped at the widget's instruction
-- limit anywhere in between, and the change that started it is not seen again on the next pass.
local function applyRootConditionChange()
  if refreshRootTilesInPlace() then
    logf("debug", "root menu: tiles changed in place, no build")
  else
    scheduleBuildUI(false)
  end
  state.rootRefreshOwed = false
end

local function updateRuntimeMenuConditions()
  if not state.menu then return end

  local root = _G and _G.rfsuite
  local session = root and root.session

  -- A change a stopped pass left owed is derived again from the link as it is now, not finished as
  -- it was begun: the link may have gone back in between, and the condition may be half set.
  if state.rootRefreshOwed then
    logf("debug", "root menu: a stopped condition change is applied again")
    local live = readFblConnected()
    state.menu.setCondition("fblConnected", live)
    state.fblConnected = live
    applyRootConditionChange()
  end

  local nextFblConnected = readFblConnected()
  if state.fblConnected ~= nextFblConnected then
    state.rootRefreshOwed = true
    -- The condition before the record of it: a pass stopped in between then sees the change again.
    state.menu.setCondition("fblConnected", nextFblConnected)
    state.fblConnected = nextFblConnected
    -- Once per change: the tiles that need the flight controller enable or grey out with it.
    logf("debug", "flight controller %s: tiles %s", nextFblConnected and "answered" or "lost",
      nextFblConnected and "enabled" or "greyed out")
    if not nextFblConnected then
      if session then
        session.esc4WayDetectedProto = nil
      end
    end
    applyRootConditionChange()
  end

  local wasRfConnected = state.rfConnected == true
  local nextRfConnected = (type(session) == "table" and session.isConnected == true)
  if state.rfConnected ~= nextRfConnected then
    state.rfConnected = nextRfConnected
    if not nextRfConnected and wasRfConnected then
      if Audio and type(Audio.resetConnectionState) == "function" then
        Audio.resetConnectionState(state.audioState)
      end
      returnToRootOnDisconnect()
    end
  end

  local currentMenuId = state.menu.getCurrentMenuId()
  local escProtoMenu = currentMenuId == "esc_tools_menu" or currentMenuId == "esc_motors_menu"
  if not escProtoMenu then
    state.escProtoCheckPending = false
    state.escProtoRetryAt = nil
  end

  -- The onconnect task esc_sensor_config fills the protocol only where the event tasks run as
  -- the tool (tasks/events/onconnect/manifest.lua). When the dashboard hosts this file they run
  -- as the widget, and after a short link loss or a failed read the value stays empty as well, so
  -- the menu asks for it itself. A read that fails is asked again only after
  -- ESC_PROTO_RETRY_TICKS; leaving the menu and coming back asks at once. It waits until
  -- syncActivePageModule has taken the menu over, so the request is filed under the menu's own
  -- MSP client rather than under the one the leaving menu's reads are dropped with.
  if escProtoMenu and state.activePageMenuId == currentMenuId
    and state.fblConnected == true and session
    and session.esc4WayDetectedProto == nil and not state.escProtoCheckPending
    and (state.escProtoRetryAt == nil or (getTime and getTime() or 0) >= state.escProtoRetryAt) then
    ensureMspRuntime()
    local SensorConfigApi = loadModule("tasks/msp/api/esc_sensor_config.lua")
    local function retryLater()
      state.escProtoCheckPending = false
      state.escProtoRetryAt = (getTime and getTime() or 0) + ESC_PROTO_RETRY_TICKS
    end
    local queued = false
    if SensorConfigApi and MspRuntime and type(MspRuntime.enqueue) == "function" then
      queued = MspRuntime.enqueue({
        command = SensorConfigApi.command,
        isWrite = false,
        simulatorResponse = { 1, 0, 200, 0, 0, 15, 0, 0, 0, 30, 0, 0, 0, 0 },
        timeout = 5.0,
        maxRetries = 2,
        processReply = function(self, buf)
          local parsed = SensorConfigApi.parse(buf)
          if parsed and parsed.protocol then
            state.escProtoCheckPending = false
            session.esc4WayDetectedProto = tonumber(parsed.protocol) or 0
          else
            retryLater()
          end
        end,
        errorHandler = function(_, reason)
          -- "cleared" is the queue dropping the request unsent, so nothing failed: ask again
          -- on the next pass that is still on the menu.
          if reason == "cleared" then
            state.escProtoCheckPending = false
          else
            retryLater()
          end
        end
      }) == true
    end
    if queued then
      -- The handlers above are what reset this. Without it the guard on the `if` is never
      -- false, so the read is queued again on every pass through this function.
      state.escProtoCheckPending = true
    else
      retryLater()
    end
  end

  -- The escProto conditions follow the protocol alone and nothing else sets them, so they are
  -- set again only when the protocol differs from the one this menu was last given (`false`
  -- stands for none). This runs on every pass of every page. The mark is written last, so a pass
  -- stopped part-way (the CPU limit) leaves it unwritten and the next pass sets them all again.
  -- The old mark is dropped before the first condition is touched: a pass stopped part-way and a
  -- protocol that goes back to the one last applied would otherwise match the old mark and leave
  -- the conditions half set.
  local proto = session and session.esc4WayDetectedProto
  local applied = proto or false
  if state.menu._escProtoApplied == applied then return end
  state.menu._escProtoApplied = nil
  local initialVersion = state.menu._conditionsVersion
  state.rootRefreshOwed = true
  for _, p in ipairs(ESC_PROTOCOLS) do
    local isEnabled = false
    if proto ~= nil then
      isEnabled = (proto == p)
    end
    state.menu.setCondition("escProto" .. p, isEnabled)
  end
  -- An AM32 ESC reports as BLHELI32 (1), or from API 12.10 as GOOSKY (16), the firmware's alias
  -- for the same telemetry. BLHeli_S and Bluejay stay on 1 alone: 16 names an AM32 ESC.
  state.menu.setCondition("escProtoAm32", proto == 1 or proto == 16)
  if state.menu._conditionsVersion ~= initialVersion then
    applyRootConditionChange()
  end
  state.rootRefreshOwed = false
  logf("trace", "escProto conditions set for protocol %s", tostring(proto))
  state.menu._escProtoApplied = applied
end

local function maybeRefreshInfoPageFromSession()
  if not state.menu or state.menu.getCurrentMenuId() ~= "diagnostics_info_page" then
    state.infoSessionSnapshot = nil
    return
  end

  local root = _G and _G.rfsuite
  local session = root and root.session
  local diagnostics = root and root.diagnostics
  if type(session) ~= "table" then
    return
  end

  local snapshot = tostring(session.apiVersion or "") .. "|" .. tostring(session.fcVersion or "") .. "|" .. tostring(session.rfVersion or "") ..
    "|" .. tostring(session.mcu_id or "") ..
    "|" .. tostring(session.mspLastError or "") .. "|" .. tostring(session.mspLastErrorAt or "") ..
    "|" .. tostring(diagnostics and diagnostics.mspLastError or "") .. "|" .. tostring(diagnostics and diagnostics.mspLastErrorAt or "")
  if state.infoSessionSnapshot ~= snapshot then
    state.infoSessionSnapshot = snapshot
    scheduleBuildUI(false)
  end
end

-- ── The header's connection status ────────────────────────────────────────────
--
-- The start screen leaves as soon as the two core reads have answered or the wait runs out, and
-- the connect chain then keeps running behind the menu with nothing on screen saying so. Two
-- situations look identical from the outside while that is happening -- the flight controller
-- has not answered at all, and it has answered and its configuration is still being read -- and
-- they are the two a pilot most needs to tell apart: the first is a fault to go and look for,
-- the second is a few seconds to wait out.
--
-- Four states, one glyph in the header and the detail behind a press. It reports them rather
-- than gating on them: nothing here decides when the start screen leaves or when a tile lights
-- up. The state is computed on every screen, because the header is on every screen.

-- Whether the radio is receiving telemetry from the model at all. This is the receiver's link
-- and not the flight controller's answer: the runtime raises it on RSSI, so it says the model
-- is powered and sending, and says nothing yet about MSP getting through.
local function readTelemetryLinkUp()
  if MspRuntime and type(MspRuntime.getState) == "function" then
    local mspState = MspRuntime.getState()
    if type(mspState) == "table" then
      return mspState.lastConnected == true
    end
  end

  local root = _G and _G.rfsuite
  local session = root and root.session
  return type(session) == "table" and session.rawRfConnected == true
end

-- The button's own text. Handed to the header as a function, so the firmware resolves it on
-- its own refresh pass: the glyph follows the state with nothing rebuilding the scene.
local function currentConnectionGlyph()
  return CONN_GLYPH[state.connStatusGlyph] or CONN_GLYPH.nolink
end

-- The notice behind the button: a title naming the state and a message carrying the detail.
-- Composed when the button is PRESSED, from the fields the tick below keeps up to date -- so a
-- state nobody asks about costs no formatting at all, and the notice does not have to live
-- while it is open.
--
local function buildConnectionNotice(status, detail, taskName, done, total, failed)
  local root = _G and _G.rfsuite
  return ConnectionStatus.notice(state.i18n, root and root.session, status, detail, taskName, done, total, failed)
end

local function showConnectionStatusNotice()
  local title, message = buildConnectionNotice(
    state.connStatusState or "nolink", state.connStatusDetail, state.connStatusTaskName,
    state.connStatusDone or 0, state.connStatusTotal or 0, state.connStatusFailed or 0)
  state.connStatusNoticeTitle = title
  state.connStatusNoticeMessage = message
  state.connStatusNoticeVisible = true
  scheduleBuildUI(false)
end

local function updateConnectionStatus()
  -- Every screen the header is on, which is every screen but the start one -- that screen counts
  -- the same connection itself and has no header to put a button in.
  if state.initialLoad then
    return
  end

  local status = "nolink"
  local detail, taskName, done, total, failed = nil, nil, 0, 0, 0

  if not readTelemetryLinkUp() then
    state.connStatusReady = false
  elseif not state.fblConnected then
    status = "handshake"
    local root = _G and _G.rfsuite
    detail = ConnectionStatus.handshakeDetail(root and root.session)
    state.connStatusReady = false
  elseif state.connStatusReady then
    -- The chain is through and nothing it reports can change again. Returning here is what
    -- keeps the connect runner's queue off the per-tick path for the rest of the session; the
    -- two branches above clear the latch, and a link that drops takes `fblConnected` with it.
    return
  else
    local progress = (Events and type(Events.getOnconnectProgress) == "function")
      and Events.getOnconnectProgress() or nil
    if type(progress) == "table" then
      done = progress.done or 0
      total = progress.total or 0
      failed = progress.failed or 0
      taskName = progress.pending
    end
    -- `total` is zero until the runner has read its manifest, and zero of zero is not a
    -- finished chain -- it is a chain that has not started.
    if total > 0 and done >= total then
      status = "ready"
      state.connStatusReady = true
    else
      status = "chain"
    end
  end

  -- The glyph key is stored on every pass it can have moved on. Nothing is scheduled for it:
  -- the button's text is a function the firmware calls on its own refresh pass, so a state
  -- change costs no scene rebuild at all -- which is the whole reason this is a button in a row
  -- that already exists rather than a line of its own above the content.
  state.connStatusGlyph = ConnectionStatus.stateKey(status, detail, failed)

  if status == state.connStatusState
    and detail == state.connStatusDetail
    and taskName == state.connStatusTaskName
    and done == state.connStatusDone
    and total == state.connStatusTotal
    and failed == state.connStatusFailed
  then
    return
  end

  local statusChanged = (status ~= state.connStatusState)
  state.connStatusState = status
  state.connStatusDetail = detail
  state.connStatusTaskName = taskName
  state.connStatusDone = done
  state.connStatusTotal = total
  state.connStatusFailed = failed

  -- One line per state change, which is a handful over a connection. The step inside the chain
  -- is not logged here: the connect runner already writes a line per task it finishes.
  if statusChanged then
    local message = string.format("connection status=%s task=%s done=%d/%d",
      status, taskName or "-", done, total)
    if failed > 0 then
      message = message .. string.format(" failed=%d", failed)
    end
    pcall(Log.emit, "rfsuite.home", message, "info")
  end
end

local function isLocalSettingsPage()
  local page = getActivePageModule()
  if type(page) == "table" and (page.savesLocally == true or page.isLocal == true) then
    return true
  end
  if state.menu and type(state.menu.getCurrentMenuId) == "function" then
    local menuId = state.menu.getCurrentMenuId()
    if type(menuId) == "string" and string.sub(menuId, 1, 9) == "settings_" then
      return true
    end
  end
  return false
end

-- Drop everything the MSP layer is still holding from an earlier read.
--
-- The response cache answers a re-read from the last reply while its key still holds, and its
-- keys are the connection and the live profile. Two events move the value on the board without
-- moving either key, so they are named here rather than left to the key to catch:
--
--   a Reload   the pilot asked for what the board holds NOW, and was told that unsaved changes
--              would be discarded to get it. A reload that serves the value it already had is
--              not a reload, whatever it saves in round trips.
--   a disarm   an in-flight adjustment changes gains, rates and governor values on the flight
--              controller with nothing written from here, and this tool is not on screen while
--              it happens. So the first read after a flight has to reach the board.
--
-- Everything else the cache holds is dropped by the two rules it already has: a disconnect,
-- and any write this tool issues.
local function dropMspResponseCache()
  local ok, cache = pcall(loadModule, "tasks/msp/cache.lua")
  if ok and type(cache) == "table" and type(cache.clear) == "function" then
    pcall(cache.clear)
  end
end

-- The backstop behind the disabled Save and Reload buttons: a path that reaches either of
-- them while the craft is armed is refused, and says so. Drawn as the tool's own notice box
-- rather than raised as an `lvgl.message`, which is a native MessageDialog with no focusable
-- child of its own -- its key path exists only while its LVGL group is empty, and while one
-- stands this script's run() is not reached at all.
local function showArmedNotice()
  state.armedFeedbackUntil = nil
  state.armedFeedbackText = nil
  state.armedNoticeVisible = true
  scheduleBuildUI(false)
end

-- A page that has no pipeline still saves behind the notice, so its outcome belongs in the
-- notice as well. Raising a dialog for it puts a second box on top of a first one that cannot
-- be repainted away, because the report is made from inside the save the notice is announcing --
-- and while a native modal stands the tool's run() does not run at all.
--
-- A refused save is reported by many pages as the token their save was refused with; the pilot
-- reads a sentence instead (lib/settings_core/save_reasons.lua), loaded only once a save has not
-- gone through. `pageError` marks a page whose onSave raised: its error is in the log already.
local function saveReasonMessage(outcome)
  local ok, replacement = pcall(function()
    local reasons = loadModule("lib/settings_core/save_reasons.lua")
    local message
    if type(reasons) == "table" then
      if outcome.pageError then
        message = reasons.sentence(nil)
      else
        message = reasons.message(outcome)
      end
    end
    if type(_G.rfsuite.clearModule) == "function" then
      _G.rfsuite.clearModule("lib/settings_core/save_reasons.lua")
    end
    return message
  end)
  -- Any failure here, an instruction-limit stop included, shows the page's message as given --
  -- what the tool showed before. It is not raised on: nothing retries the save action, so a
  -- raise would lose the notice. A stop may have landed between loading and releasing the module.
  if not ok then
    if type(_G.rfsuite.clearModule) == "function" then
      pcall(_G.rfsuite.clearModule, "lib/settings_core/save_reasons.lua")
    end
    return nil
  end
  if type(replacement) == "string" then return replacement end
end

reportSaveOutcome = function(outcome)
  if type(outcome) ~= "table" then return end
  local replacement = outcome.ok ~= true and saveReasonMessage(outcome)
  -- A page that has to report late (behind a question of its own) names the reason only.
  local title = outcome.title or (outcome.ok ~= true and outcome.reason and SAVE_TEXT.failed_title or nil)
  local message = replacement or outcome.message
  if outcome.preferences then
    title = outcome.ok == true and SAVE_TEXT.saved_title
      or outcome.unconfirmed and SAVE_TEXT.not_confirmed_title or SAVE_TEXT.failed_title
    message = outcome.ok == true and SAVE_TEXT.done_message or replacement or SAVE_TEXT.radio_not_saved
  end
  -- One part of the save was over before the other one failed: both are said, the finished part first.
  local part = outcome.other
  if part then
    title = part == "radio_unconfirmed" and SAVE_TEXT.not_confirmed_title
      or (part == "radio_refused" or part == "model_skipped") and SAVE_TEXT.failed_title or SAVE_TEXT.partial_title
    part = part == "model" and SAVE_TEXT.model_saved_message
      or part == "model_skipped" and SAVE_TEXT.model_skipped_id
      or part == "radio" and SAVE_TEXT.radio_saved_message
      or part == "radio_refused" and SAVE_TEXT.radio_not_saved or SAVE_TEXT.radio_unconfirmed
    if not outcome.preferences then part = part .. " " .. SAVE_TEXT.radio_fc_not_started end
    message = part .. " " .. string.gsub(tostring(message), "^%l", string.upper)
  end
  if type(title) ~= "string" and type(message) ~= "string" then return end
  state.saveOutcome = { title = title, message = message }
  -- A save that worked has nothing to be acknowledged, so its notice gets a moment to be read
  -- and then goes; anything else stands until it is read away. The page decides which it is,
  -- because only the page knows whether the write it just made reached anything.
  if outcome.ok == true then
    state.saveOutcome.clearAt = (getTime and getTime() or 0) + SAVE_OUTCOME_LINGER_TICKS
  end
  state.saveOverlayVisible = true
  scheduleBuildUI(false)
end

local function onReload()
  local armedWarningPref = state.preferences and state.preferences.general and state.preferences.general.save_armed_warning
  if isModelArmed() and not isLocalSettingsPage() then
    if armedWarningPref ~= false then
      showArmedNotice()
    else
      state.armedFeedbackUntil = (getTime and getTime() or 0) + ARMED_FEEDBACK_TICKS
      state.armedFeedbackText = ARMED_RELOAD_BLOCKED_TEXT
      scheduleBuildUI(false)
    end
    return
  end

  local page = getActivePageModule()

  if page and page.onReload then
    local actions = nil
    if type(page.getHeaderActions) == "function" then
      local okActions, fromPage = pcall(page.getHeaderActions)
      if okActions then
        actions = fromPage
      else
        reportHookCrash("activePage.getHeaderActions", state.activePageMenuId, fromPage)
        -- `actions` stays nil, so the veto below does not apply and the reload goes ahead: the
        -- same outcome a page that declares no header actions already gets.
      end
    end
    if type(actions) == "table" and actions.reload == false then
      return
    end
    closeHelpDialogIfOpen()

    local doPageReload
    doPageReload = function()
      -- Reload behind a Save that has not been answered yet: it reads what that one leaves, so it comes after it.
      if MspRuntime and type(MspRuntime.pageWrite) == "function" and MspRuntime.pageWrite() then
        state.heldReload = { page = page, run = doPageReload }
        return
      end
      -- Before the page re-reads, not after: every route into a reload ends here, and the
      -- page issues its requests inside onReload below.
      dropMspResponseCache()
      -- A reload reads the page afresh, and pages reset their own view with it (a list's window,
      -- an open detail), so it starts at the top like a page just opened.
      state.pageScrollTop = true
      -- Keep preferences in-memory for reload to avoid repeated disk loads and table churn.
      _G.rfsuite.preferences = state.preferences
      local okReload, shouldRebuild = pcall(page.onReload, {
        i18n = state.i18n,
        preferences = state.preferences,
        menu = state.menu,
        refresh = M.buildUI
      })
      if not okReload then
        reportHookCrash("activePage.onReload", state.activePageMenuId, shouldRebuild)
        -- The read did not happen and the page is showing whatever it had; render once so a
        -- loading state the reload put up does not stay on the screen for good.
        scheduleBuildUI(false)
      elseif shouldRebuild == false then
        -- Even with deferred page-managed reloads, render once so loading state
        -- (progress/overlay) is visible immediately after pressing Reload.
        scheduleBuildUI(false)
      else
        scheduleBuildUI(true)
      end
    end

    local reloadPref = state.preferences and state.preferences.general and state.preferences.general.reload_confirm
    if reloadPref == true and lvgl then
      local function tr(key, fallback)
        if state and state.i18n and type(state.i18n.t) == "function" then
          local ok, val = pcall(state.i18n.t, key)
          if ok and type(val) == "string" and val ~= "" and val ~= key then
            return val
          end
        end
        return fallback
      end

      local title = tr("app.pages.settings_general.reload_confirm", "Confirm on Reload")
      local message = tr("app.dialogs.confirm_reload", "Reload and discard unsaved changes?")

      pcall(Log.emit, "rfsuite", "onReload invoked; reloadPref=true", "debug")
      if lvgl then
        pcall(Log.emit, "rfsuite", "lvgl types: confirm=" .. tostring(type(lvgl.confirm)) .. ", dialog=" .. tostring(type(lvgl.dialog)) .. ", alert=" .. tostring(type(lvgl.message)), "debug")
      else
        pcall(Log.emit, "rfsuite", "lvgl is nil", "debug")
      end

      local confirmModule = getConfirmDialogModule()
      if confirmModule and type(confirmModule.show) == "function" then
        local ok, res = pcall(confirmModule.show, {
          title = title,
          message = message,
          onConfirm = doPageReload,
          onCancel = function() end,
          onFallback = doPageReload
        })
        if ok and res == true then return end
      end

      -- Fallback: no confirm UI available — proceed with reload.
      pcall(Log.emit, "rfsuite", "no confirm API available; performing reload fallback", "debug")
      doPageReload()
      return
    end

    -- Preference disabled: just reload immediately.
    doPageReload()
    return
  end

  reportSaveOutcome({
    ok = false,
    title = "Reload",
    message = "Reload from FBL is not wired yet."
  })
end

-- Read-backed pages own the completion condition: a loading overlay disappearing is not
-- proof that every record needed by their write was received and accepted. A page may name why
-- it refuses as a second value; "profile_changed" is the one with a notice of its own.
--
-- A page that another flight controller has come in between is refused before its onSave runs: the queue would
-- send nothing of it, but a page can change what the session or the card holds for the one that is there now.
-- Not one whose settings are the radio's: a settings page, or one that says `savesForRadio`.
local function checkPageSaveReady(page)
  if MspRuntime and type(MspRuntime.pageGivenUp) == "function" and MspRuntime.pageGivenUp()
    and not isLocalSettingsPage() and page.savesForRadio ~= true then
    logf("info", "save refused: another flight controller has been connected since %s was opened", tostring(state.activePageMenuId))
    reportSaveOutcome({ ok = false, title = SAVE_TEXT.failed_title, message = SAVE_TEXT.page_changed })
    return false
  end
  if MspRuntime and type(MspRuntime.pageReadNeedsRefresh) == "function" and MspRuntime.pageReadNeedsRefresh()
    and not isLocalSettingsPage() and page.savesForRadio ~= true then
    logf("info", "save refused: %s was read before the flight controller identified itself", tostring(state.activePageMenuId))
    reportSaveOutcome({ ok = false, title = SAVE_TEXT.failed_title, message = SAVE_TEXT.identity_read_required })
    return false
  end
  if type(page.canSave) ~= "function" then return true end
  local ok, ready, reason = pcall(page.canSave)
  if not ok then
    reportHookCrash("activePage.canSave", state.activePageMenuId, ready)
  end
  if ok and ready == true then return true end
  reportSaveOutcome({
    ok = false,
    title = SAVE_TEXT.failed_title,
    message = (ok and reason == "profile_changed") and SAVE_TEXT.profile_changed or SAVE_TEXT.read_required
  })
  return false
end

-- A page whose save destroys something that cannot be read back afterwards may put its own
-- question in place of the generic one, and may require it where the preference would switch the
-- generic one off. The page supplies the words only: when the write happens stays here, so the
-- re-checks at dispatch below still stand between the answer and the flight controller.
-- Returns { title, message, always } or nil. A page whose answer is not known, stopped by the instruction limit for
-- example, may have had a question that has to be asked: `unknown`, and nothing is written (see the press of Save).
local function getPageSaveConfirm(page)
  if type(page) ~= "table" or type(page.getSaveConfirm) ~= "function" then return nil end
  local ok, confirm = pcall(page.getSaveConfirm, { i18n = state.i18n })
  if not ok then
    reportHookCrash("activePage.getSaveConfirm", state.activePageMenuId, confirm)
    return { always = true, unknown = true }
  end
  if type(confirm) ~= "table" then return nil end
  return confirm
end

local function blockSaveWhileArmed()
  local armedWarningPref = state.preferences and state.preferences.general and state.preferences.general.save_armed_warning
  if isModelArmed() and not isLocalSettingsPage() then
    if armedWarningPref ~= false then
      showArmedNotice()
    else
      state.armedFeedbackUntil = (getTime and getTime() or 0) + ARMED_FEEDBACK_TICKS
      state.armedFeedbackText = ARMED_SAVE_BLOCKED_TEXT
      scheduleBuildUI(false)
    end
    return true
  end

  return false
end

-- `fromLeavePrompt` is the Save of the question asked when a page with changes is left. That
-- answer IS the confirmation, so the preference's own question is not put a second time; the two
-- that override the preference -- an arming state that cannot be read, a page that requires its
-- question -- are asked as on any other save.
-- `onSaved` is what a page asked to happen once this save is done (askUnsavedChanges below). It is
-- handed to the page's onSave, which alone knows when its writes have been taken, and is never run
-- for a save that is refused before it reaches the page.
local function onSave(fromLeavePrompt, onSaved)
  if blockSaveWhileArmed() then return end

  local page = getActivePageModule()
  if page and page.onSave then
    -- In the pass of the press; the save itself is dispatched in a later one. A save stopped between opening and closing
    -- the file has left it open, which can keep this one from taking its place; it is closed as it is collected.
    if type(page.savesModelFile) == "function" then
      collectgarbage("collect")
      askCardAgain()
    end
    if not checkPageSaveReady(page) then return end
    closeHelpDialogIfOpen()

    -- Runs save in the next tick so the save overlay can render first.
    local function queuePageSave()
      state.saveOutcome = nil
      local runPageSave
      -- A save of the connected model's own file reaches no flight controller by itself. The one on the link is
      -- asked who it is first, and the save is dispatched again once it has answered.
      local function askBoardFirst()
        if type(page.savesModelFile) ~= "function" or not SavePipeline or not SavePipeline.confirmBoard then return false end
        local ok, wanted = pcall(page.savesModelFile)
        -- A page that cannot answer is asked for its board all the same: the question costs one request, a save
        -- without it can go into another model's file.
        if not ok then reportHookCrash("activePage.savesModelFile", state.activePageMenuId, wanted) end
        if ok and wanted ~= true then return false end
        local started, reason = SavePipeline.confirmBoard({
          pageId = "board:" .. tostring(state.activePageMenuId),
          onConfirmed = function()
            state.pendingSaveAction = function() runPageSave(page.onSave, true) end
            state.saveOverlayVisible = true
          end
        })
        if not started and reason then
          reportSaveOutcome({ ok = false, reason = reason })
          return true
        end
        return started == true
      end
      runPageSave = function(save, confirmed)
        -- A confirmation and the overlay both yield to later ticks. Recheck the page and
        -- its read state at dispatch, before its writes.
        if page ~= getActivePageModule() then
          reportSaveOutcome({
            ok = false,
            title = SAVE_TEXT.failed_title,
            message = SAVE_TEXT.page_changed
          })
          return
        end
        if not checkPageSaveReady(page) then return end
        if blockSaveWhileArmed() then return end
        if not confirmed and askBoardFirst() then return end
        local nextSave
        -- A page says how its save went and the notice is made here: false and a reason, a token of
        -- lib/settings_core/save_reasons.lua or a sentence of its own; true and "saved" where nothing is
        -- left to wait for. `store` is "model" or "radio" where the reason is about that settings file, and
        -- `other` what became of the part of the save that came before the one that failed.
        local ok, shouldRebuild, reason, store, other = pcall(save, {
          i18n = state.i18n,
          preferences = state.preferences,
          menu = state.menu,
          savePreferences = performSave,
          refresh = M.buildUI,
          requestRebuild = requestRebuild,
          reportSave = reportSaveOutcome,
          onSaved = onSaved,
          deferSave = function(continuation) nextSave = continuation end
        })

        if not ok then
          pcall(Log.emit, "rfsuite", "page.onSave failed: " .. tostring(shouldRebuild), "error")
          reportSaveOutcome({
            ok = false,
            title = SAVE_TEXT.failed_title,
            message = tostring(shouldRebuild),
            pageError = true
          })
          scheduleBuildUI(false)
          return
        end

        -- A refusal under the notice of a save that still runs would only be seen once that one is done.
        if reason ~= nil and SavePipeline and SavePipeline.coversScreen and SavePipeline.coversScreen() then reason = nil end
        if reason ~= nil and not state.saveOutcome then
          local saved = shouldRebuild ~= false
          reportSaveOutcome({ ok = saved, preferences = saved or store ~= nil, modelStore = store == "model",
            title = SAVE_TEXT.failed_title, message = reason, reason = store and reason or nil,
            unconfirmed = store ~= nil and reason == "unconfirmed", other = not saved and other or nil })
          -- Told with the rest, so performSave has nothing left to report.
          state.radioSaveEdit = nil
        end

        -- Card pages can persist two independent stores on successive passes.
        -- Keep the same page/overlay and repeat the dispatch checks before the
        -- continuation; the normal final outcome belongs to its last pass.
        if type(nextSave) == "function" then
          state.pendingSaveAction = function() runPageSave(nextSave, true) end
          state.saveOverlayVisible = true
          return
        end

        -- Apply possibly updated language setting immediately after save.
        applyLocaleFromPreferences()

        if shouldRebuild ~= false then
          scheduleBuildUI(false)
        end
      end
      state.pendingSaveAction = function() runPageSave(page.onSave) end
      state.saveOverlayVisible = true
      scheduleBuildUI(false)
    end

    -- Check preference and show confirm dialog if enabled.
    local savePref = fromLeavePrompt ~= true and state.preferences and state.preferences.general
      and state.preferences.general.save_confirm
    -- The confirmation is a preference, except when the armed state cannot be read: then it is
    -- asked whatever the preference says, because the alternative is writing to a flight
    -- controller that may be armed without anybody having been told the check did not run.
    local armedUnknown = armedStateIsUncertain()
    local pageConfirm = getPageSaveConfirm(page)
    local confirmRequired = pageConfirm ~= nil and pageConfirm.always == true
    if confirmRequired and pageConfirm.unknown then
      reportSaveOutcome({
        ok = false,
        title = SAVE_TEXT.failed_title,
        message = SAVE_TEXT.confirm_required
      })
      return
    end
    if (savePref == true or armedUnknown or confirmRequired) and lvgl then
      local function tr(key, fallback)
        if state and state.i18n and type(state.i18n.t) == "function" then
          local ok, val = pcall(state.i18n.t, key)
          if ok and type(val) == "string" and val ~= "" and val ~= key then
            return val
          end
        end
        return fallback
      end

      local title = tr("app.pages.settings_general.save_confirm", "Confirm on Save")
      local message = tr("app.dialogs.confirm_save", "Save changes?")
      if armedUnknown then
        message = tr("app.dialogs.confirm_save_arm_unknown", "Cannot read the arming state. Disarmed?")
      end
      if pageConfirm then
        if type(pageConfirm.title) == "string" then title = pageConfirm.title end
        if type(pageConfirm.message) == "string" then
          -- The arming warning is not replaced by the page's question. A pilot who cannot be told
          -- whether the model is armed has to read both of them.
          if armedUnknown then
            message = message .. "\n" .. pageConfirm.message
          else
            message = pageConfirm.message
          end
        end
      end

      pcall(Log.emit, "rfsuite", "onSave invoked; savePref=true", "debug")
      if lvgl then
        pcall(Log.emit, "rfsuite", "lvgl types: confirm=" .. tostring(type(lvgl.confirm)) .. ", dialog=" .. tostring(type(lvgl.dialog)) .. ", alert=" .. tostring(type(lvgl.message)), "debug")
      else
        pcall(Log.emit, "rfsuite", "lvgl is nil", "debug")
      end

      local confirmModule = getConfirmDialogModule()
      if confirmModule and type(confirmModule.show) == "function" then
        local ok, res = pcall(confirmModule.show, {
          title = title,
          message = message,
          onConfirm = queuePageSave,
          onCancel = function() end,
          -- The module runs onFallback itself when no dialog can be shown and reports the call
          -- as handled, so a required question must not hand it the write: with no fallback the
          -- module reports false and the refusal below is what happens instead.
          onFallback = not confirmRequired and queuePageSave or nil
        })
        if ok and res == true then return end
      end

      -- Fallback: no confirm API available — proceed with save, unless the page said its
      -- question is not optional. Then there is no answer to act on and nothing is written.
      if confirmRequired then
        reportSaveOutcome({
          ok = false,
          title = SAVE_TEXT.failed_title,
          message = SAVE_TEXT.confirm_required
        })
        return
      end
      pcall(Log.emit, "rfsuite", "no confirm API available; performing save fallback", "debug")
      queuePageSave()
      return
    end

    if confirmRequired then
      reportSaveOutcome({
        ok = false,
        title = SAVE_TEXT.failed_title,
        message = SAVE_TEXT.confirm_required
      })
      return
    end

    -- Preference disabled: just save immediately.
    queuePageSave()
    return
  end

  reportSaveOutcome({
    ok = false,
    title = "Save",
    message = "Save to FBL is not wired yet."
  })
end

-- The three answers to the question about unsaved changes. Save is the header's own Save and the
-- page stays: the save is watched where every save is, and the next Back leaves a page that has
-- nothing unsaved left. Leaving at once instead would release the page while its writes are
-- still out, and their replies would then arrive at a page that is gone.
--
-- Where a page put the question before a change of its own (askUnsavedChanges), Save and Discard
-- do what that page asked instead, and only while it is still the page on screen.
local function leavePromptSave()
  local answers = state.leavePromptAnswers
  state.leavePromptVisible = false
  state.leavePromptAnswers = nil
  if answers and answers.page ~= getActivePageModule() then
    scheduleBuildUI(false)
    return
  end
  onSave(true, answers and answers.saved or nil)
  scheduleBuildUI(false)
end

local function leavePromptDiscard()
  local answers = state.leavePromptAnswers
  state.leavePromptVisible = false
  state.leavePromptAnswers = nil
  if not answers then
    leaveCurrentPage(false)
    return
  end
  if answers.page == getActivePageModule() and type(answers.discard) == "function" then
    local ok, err = pcall(answers.discard)
    if not ok then
      reportHookCrash("activePage.discard", state.activePageMenuId, err)
    end
  end
  scheduleBuildUI(false)
end

local function leavePromptStay()
  state.leavePromptVisible = false
  state.leavePromptAnswers = nil
  scheduleBuildUI(false)
end

-- The same question, put by a page before a change of its own that would drop what is not saved:
-- the Servos pages hold the edit of one servo at a time, and picking another would lose it. The
-- box, its buttons and Back on it are the ones above; the page gives the message, `saved` (run by
-- its onSave once its write is done) and `discard` (run instead of leaving). It is put under the
-- same conditions as on Back; where it cannot be, the answer is false and the page keeps what it
-- has.
local function askUnsavedChanges(page, answers)
  if type(answers) ~= "table" or page == nil or page ~= getActivePageModule() then return false end
  local saving = state.pendingSaveAction ~= nil
    or (SavePipeline and type(SavePipeline.isForegroundActive) == "function" and SavePipeline.isForegroundActive())
  if not state.headerSaveOffered or saving or isModelArmed() then return false end
  state.leavePromptAnswers = {
    page = page,
    message = answers.message,
    saved = answers.saved,
    discard = answers.discard
  }
  state.leavePromptVisible = true
  scheduleBuildUI(false)
  return true
end

local function getCardPressHandler(cardId)
  if state.cardHandlers[cardId] then return state.cardHandlers[cardId] end
  local fn = function()
    if (state.suppressPressFrames or 0) > 0 then
      return
    end
    if state.menu and (not state.menu.isRoot()) then
      logf("debug", "press card=%s from=%s", tostring(cardId),
        tostring(state.menu.getCurrentMenuId and state.menu.getCurrentMenuId()))
      -- Parking the target is the whole press: run() opens pendingMenuOpen and schedules the
      -- rebuild itself, so nothing is scheduled here and the next thing drawn is the target's
      -- own first frame -- a menu, or a page with the loading overlay the page paints while it
      -- reads. A frame in front of that one is a second scene rebuild whose only content is a
      -- notice the frame after it replaces.
      state.pendingMenuOpen = cardId
    end
  end
  state.cardHandlers[cardId] = fn
  return fn
end

local function getRootCardPressHandler(sectionId, cardId)
  local key = sectionId .. ":" .. cardId
  if state.cardHandlers[key] then return state.cardHandlers[key] end
  local fn = function()
    if (state.suppressPressFrames or 0) > 0 then
      return
    end
    if state.menu and state.menu.isRoot() then
      logf("debug", "press root section=%s card=%s", tostring(sectionId), tostring(cardId))
      state.pendingMenuOpen = { section = sectionId, card = cardId }
    end
  end
  state.cardHandlers[key] = fn
  return fn
end

-- The grid of the menu on screen, made over several passes: first its cards, then its tiles,
-- GRID_TILES_PER_STEP of them per call of stepGridBuild. It holds the widget tables of the tiles,
-- not the widgets: nothing is drawn until buildScene finds it done and draws the whole grid in one
-- build, so the screen goes from the Loading notice to the complete grid.
local function newGridBuild(menuId, x, y, w, profile)
  return {
    menuId = menuId,
    x = x,
    y = y,
    w = w,
    profile = profile,
    columns = Tiles.computeColumns(w, profile.menuMinCardWidth, profile.menuMaxColumns),
    cards = state.menu.newCardsBuild(),
    slots = {},
    tiles = {},
    pos = { card = 1, tiles = 0 },
    done = false
  }
end

-- Whether `grid` is still the grid a build of the screen as it stands now would draw.
local function gridBuildFits(grid, menuId, x, y, w)
  return grid.menuId == menuId and grid.x == x and grid.y == y and grid.w == w and grid.cards.isCurrent()
end

-- One step of `grid`. The tiles are placed exactly as the one-pass draw in buildScene places them:
-- the same rows and columns, laid out by GridLayout over the same bounds, a batch at a time. A
-- step stopped part way repeats only the tile it was on: what that tile had appended is taken off
-- again, and the position after a tile is one value, replaced once the tile is complete.
local function stepGridBuild(grid)
  local cardsBuild = grid.cards
  if not cardsBuild.done then
    cardsBuild.step(GRID_TILES_PER_STEP)
    return
  end

  local cards = cardsBuild.cards
  local total = #cards
  local columns = grid.columns
  local profile = grid.profile
  local first = grid.pos.card
  local last = math.min(total, first + GRID_TILES_PER_STEP - 1)
  -- The row count toWrappedItems answers for `total` cards, and the height the draw derives from it.
  local rows = math.floor(total / columns) + 1
  local gridH = rows * profile.tileMax + math.max(0, rows - 1) * profile.tileGap

  local items = {}
  for i = first, last do
    local card = cards[i]
    items[#items + 1] = {
      id = card.id or i,
      row = math.floor((i - 1) / columns) + 1,
      col = ((i - 1) % columns) + 1,
      data = card.data
    }
  end
  local placed = GridLayout.layout(
    { x = grid.x, y = grid.y, w = grid.w, h = gridH },
    { rows = rows, cols = columns, gap = profile.tileGap, padding = 2, items = items },
    {}
  )

  local tiles = grid.tiles
  for k = 1, #placed do
    local i = first + k - 1
    for n = #tiles, grid.pos.tiles + 1, -1 do tiles[n] = nil end
    local card     = placed[k]
    local tileSize = computeTileSize(card.w, card.h, profile)
    local tileX    = card.x + math.floor((card.w - tileSize) / 2)
    local tileY    = card.y + math.floor((card.h - tileSize) / 2)

    Tiles.append(
      tiles, tileX, tileY, tileSize,
      card.data.icon, card.data.text,
      i == state.focusIndex,
      getCardPressHandler(card.id),
      card.data.enabled,
      card.data.lockedByArm and ARMED_BADGE_TEXT or nil,
      card.data.done == true
    )
    grid.slots[i] = card
    grid.pos = { card = i + 1, tiles = #tiles }
  end

  if grid.pos.card > total then
    grid.done = true
  end
end

-- A strip across the top of the page body, drawn on root, on a menu and on a page for as long
-- as the craft is armed. The content below it is moved down by exactly this height rather than
-- being drawn under it: a warning that covers a value is worse than no warning at all.
--
-- The strip is filled with the scheme's warning colour and its message is drawn in the scheme's
-- text-on-fill colour (accentText), the pairing bin/ui/verify_color_schemes.lua holds to 4.5:1 in
-- every scheme. Body text on the warning fill reads below that in both schemes.
local function currentArmedBannerText()
  if state.armedFeedbackUntil and (getTime and getTime() or 0) < state.armedFeedbackUntil then
    return state.armedFeedbackText or ARMED_BANNER_TEXT
  end
  return ARMED_BANNER_TEXT
end

local function appendArmedBanner(children, x, y, w, h, text)
  children[#children + 1] = {
    type = "rectangle",
    x = x, y = y, w = w, h = h,
    color = Palette.warning,
    filled = true
  }

  local radius = math.max(6, math.floor(h * 0.30))
  local pad = math.max(4, math.floor(h * 0.20))
  local cx = x + pad + radius
  local cy = y + math.floor(h / 2)
  Tiles.appendBadge(children, cx, cy, radius, ARMED_BADGE_TEXT)

  local textX = cx + radius + pad
  local textH = Tiles.lineHeight(SMLSIZE, 14)
  children[#children + 1] = {
    type  = "label",
    x = textX,
    y = y + math.floor((h - textH) / 2),
    w = math.max(0, (x + w) - textX - pad),
    text  = text,
    color = Palette.accentText,
    font  = SMLSIZE
  }
end

-- What a page's build leaves behind when it raises is half a screen, laid out for a page that
-- does not exist. The caller drops that and puts this in its place: what failed, which menu it
-- was, and the message itself -- inside the normal page frame, so the header and the back key
-- keep working and the pilot is not stuck on it.
-- What stands in a page's place while it has nothing to show, for every page the same. The page only names its
-- state (`getViewState`, see docs/reference/page-states.md):
--   "loading", progress, text   the loading view; `progress` 0 to 1 or a function, `text` what is being read
--   "saving", progress, text    the same for a save the pipeline does not carry
--   "waiting", nil, text        without a bar
--   "working", progress, text, title   a task of the page's own, such as a calibration; without a bar for no progress
--   "failed", nil, title        the page's settings could not be read
--   "notice", title, text, press   a message the pilot reads away; `press` is told
--   "notSaved", reason, nil, press   a save that ended without the pipeline: title and sentence are the host's
local function appendPageState(children, x, y, w, h, view, progress, text, press)
  if view == "notSaved" then
    text = saveReasonMessage({ ok = false, reason = progress }) or progress
    -- Sent and not answered is not "Not saved": the values may have been taken.
    progress = progress == "write_unconfirmed" and SAVE_TEXT.not_confirmed_title or SAVE_TEXT.failed_title
    view = "notice"
  end
  if view == "notice" then
    LoadingOverlay.appendNotice(children, { x = x, y = y, w = w, h = h, title = progress, message = text, press = press })
    return
  end
  if view == "failed" then
    if text then
      local Controls = loadModule("ui/controls.lua")
      Controls.appendStaticSectionHeader(children, x, y, w, text)
      y = y + (Controls.STATIC_SECTION_H or 38)
    end
    children[#children + 1] = {
      type = "label",
      x = x + 10, y = y + 10, w = w - 20,
      text = "@i18n(app.read_failed)@",
      color = Palette.text,
      font = SMLSIZE
    }
    return
  end
  LoadingOverlay.append(children, {
    x = x, y = y, w = w, h = h,
    title = view == "working" and press or view == "saving" and "@i18n(app.saving)@" or "@i18n(app.loading)@",
    message = text,
    progress = progress,
    bar = view ~= "waiting" and progress ~= nil
  })
end

local function appendPageBuildError(children, x, y, w, h, i18n, menuId, err)
  local title = i18n and i18n.t and i18n.t("app.page_error.title") or "This page could not be drawn"
  local menuText = string.format(
    i18n and i18n.t and i18n.t("app.page_error.menu") or "Menu: %s",
    tostring(menuId))
  local hint = i18n and i18n.t and i18n.t("app.page_error.hint") or "Please report this with the log."

  local titleH = Tiles.lineHeight(MIDSIZE, 24)
  local lineH  = Tiles.lineHeight(SMLSIZE, 14)
  local gap    = 6
  local cursorY = y

  children[#children + 1] = {
    type  = "label",
    x = x, y = cursorY, w = w,
    text  = title,
    color = Palette.warning,
    font  = MIDSIZE
  }
  cursorY = cursorY + titleH + gap

  children[#children + 1] = {
    type  = "label",
    x = x, y = cursorY, w = w,
    text  = menuText,
    color = Palette.text,
    font  = SMLSIZE
  }
  cursorY = cursorY + lineH + gap

  -- The message is what a report is made of, so it gets whatever room is left rather than a
  -- fixed box, and the hint keeps its own line at the bottom.
  --
  -- `h` is the body's height measured from the top of the container the page draws in, and `y`
  -- is where the content starts inside that same container -- so the last line sits at
  -- `h - lineH`. Adding `y` to it overshoots the bottom by exactly `y` and clips the hint.
  local hintY = h - lineH
  if hintY < cursorY + lineH then hintY = cursorY + lineH end
  local messageH = math.max(lineH, hintY - gap - cursorY)
  children[#children + 1] = {
    type  = "label",
    x = x, y = cursorY, w = w, h = messageH,
    text  = tostring(err),
    color = Palette.text,
    font  = SMLSIZE
  }

  children[#children + 1] = {
    type  = "label",
    x = x, y = hintY, w = w,
    text  = hint,
    color = Palette.text,
    font  = SMLSIZE
  }
end

-- ── Main UI build ─────────────────────────────────────────────────────────────

-- The notice a menu grid shows in its place while it is not made yet.
local function appendMenuPendingNotice(children, contentX, contentY, contentW, bannerH)
  local lineH = Tiles.lineHeight(MIDSIZE, 24)
  children[#children + 1] = {
    type  = "label",
    x = contentX, y = contentY + math.max(0, math.floor((pageBodyHeight() - bannerH - lineH) / 2)),
    w = contentW,
    text  = MENU_PENDING_TEXT,
    color = Palette.text,
    font  = MIDSIZE,
    align = CENTER
  }
end

-- A page opened in the tool that runs inside the dashboard widget is drawn on the pass after the
-- one that builds it. Every pass there is a widget call, stopped at the widget's instruction
-- limit, and where the stop lands decides what it does. In the suite's own Lua it is caught --
-- by the page build's guard, or by the host's step -- and the page is built again on the next
-- pass. But EdgeTX calls into Lua itself: a choice, a number field or a switch reads its value
-- through the page's `get` function when lvgl.build makes it and again from the radio's own
-- event loop between calls, on what the last call left, and the reactive sweep that follows the
-- pass calls every function a widget property is bound to. EdgeTX runs those calls under its own
-- pcall, and a stop that lands in one of them is not passed back to the script: the widget is
-- disabled ("CPU limit", "foreground calRefs error"). A page whose first build takes most of a
-- pass -- the pass that opens it also releases the page before and loads the new one's modules --
-- leaves the widgets it makes too little of that pass. So that pass makes the page's layout,
-- where a stop is caught, and shows a notice that calls nothing; the next pass, with a fresh limit,
-- makes the widgets from that layout before its other work. Only the first build of a visit is moved: a page rebuilt
-- while it is open has its modules loaded and nothing to release, and a notice in its place
-- would blink on every change. The tool run as a tool script has no such limit and draws at once.

-- The notice the pass that builds a page shows in its place. Nothing in it calls back into Lua.
local function pageDrawNotice()
  return {
    {
      type = "rectangle",
      x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
      color = Palette.panel,
      filled = true
    },
    {
      type = "label",
      x = 0, y = (LCD_H or 240) / 2 - 10, w = LCD_W or 320,
      text = MENU_PENDING_TEXT,
      color = Palette.panelText,
      align = CENTER,
      font = MIDSIZE
    }
  }
end

-- What the radio says the previous widget call used, in percent of the instruction limit, or nil
-- where it does not say.
local function lastCallUsage()
  if type(getUsage) ~= "function" then return nil end
  local ok, percent = pcall(getUsage)
  return ok and tonumber(percent) or nil
end

-- Draws the layout the previous pass built (see the note above), unless the menu has moved on
-- since, in which case the screen is built again for where the menu is now. The scene stays owed
-- until the draw is through, as it does for a build (M.buildUI): a pass stopped before the widgets
-- are made has already let the layout go, so the next pass builds the page again, and that build,
-- still the visit's first, is drawn on the pass after it.
local function drawPendingPage()
  state.sceneBuildOwed = true
  local lyt, menuId = state.pendingLayout, state.pendingLayoutMenuId
  state.pendingLayout = nil
  state.pendingLayoutMenuId = nil
  local onScreen = state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
  if menuId ~= onScreen then
    logf("trace", "layout of %s dropped, the menu is on %s", tostring(menuId), tostring(onScreen))
    state.sceneBuildOwed = false
    scheduleBuildUI(false)
    return false
  end
  logStep("draw page=" .. tostring(menuId))
  state.pageScrollLive = false
  if type(lvgl.clear) == "function" then lvgl.clear() end
  lvgl.build(lyt)
  openPageScroll()
  state.sceneBuildOwed = false
  state.firstDrawMenuId = nil
  -- Both passes' usage, so a log says how much room each one left: the build pass's now, the
  -- drawing pass's at the top of the next one (M.run).
  logf("debug", "page %s drawn, the pass that built it used %s%%", tostring(menuId), tostring(lastCallUsage()))
  state.drawnMenuId = menuId
  return true
end

-- Builds the scene. Answers the grid build whose notice it drew, if it drew one (see
-- GRID_TILES_PER_STEP); M.buildUI keeps that, and only once the build is through.
local function buildScene()
  state.levelNoticeOnScreen = false
  -- The menu's level follows the settings here, in front of every screen, and not where something saves: a save
  -- can be refused and taken back, stay unconfirmed, or be stopped. Given on only where it changed.
  local level = Prefs.userLevel(state.preferences)
  if level ~= state.userLevelRead then
    state.menu.setUserLevel(level)
    logf("debug", "user level %s -> %s", tostring(state.userLevelRead), tostring(level))
    state.userLevelRead = level
  end
  if lvgl == nil then return end

  -- Before the build, not after it. A build that allocates more than the LVGL pool can give it
  -- does not come back, so a line written afterwards is the one line that would never appear --
  -- and it is the one naming the screen that could not be built. Before the build's modules are
  -- loaded too: a page the host opened the tool on is built on the pass after init, so a stop in
  -- that load would otherwise leave init's last line in the step file.
  local buildingMenuId = state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
  logStep("build menu=" .. tostring(buildingMenuId))

  ensureBuildDeps()
  local loadingGrid = nil
  -- A layout still waiting to be drawn belongs to the screen this build replaces.
  state.pendingLayout = nil
  state.pendingLayoutMenuId = nil
  -- Whether this build is a page's first after it was opened, to be drawn on the next pass.
  local drawNextPass = false
  -- Whether the page body keeps the pilot's scroll across the page's own rebuilds: only for a page
  -- whose build went through, not for the menus, the help view or a failure page.
  local keepScroll = false
  -- Whatever this build draws, the root menu's tiles drawn before it are gone; the root branch
  -- below records the new ones.
  state.rootDrawn = nil
  -- The body about to be torn down no longer reports the pilot's scroll (see keepPageScroll).
  state.pageScrollLive = false
  if state.pageScrollTop then
    state.pageScrollTop = false
    state.pageScrollY = 0
    logf("trace", "page view changed, its body starts at the top")
  end

  local isArmed = isModelArmed()

  if state.initialLoad then
    -- The screen stands only while the compile pass (or the move of the pilot's data) runs, and
    -- the run loop repaints it whenever the count shown changes. Draw what is being counted --
    -- on the start's own full-screen background, in the shape this file already uses
    -- for a full-screen notice: a centred title over a centred message. The offsets are wider
    -- than the armed screen's because a third element follows them and MIDSIZE at h/2 - 30 puts
    -- the title's descenders on the message's ascenders. The page overlays' box is not reused
    -- here: that is a box drawn OVER a page, and there is no page yet.
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    local title = state.i18n and state.i18n.t and state.i18n.t("app.loading") or "Loading..."

    -- The compile pass owns the bar and names itself in the message line. The connection is not
    -- counted here: it is held while the pass runs and goes on behind the menu afterwards.
    local compileDone = state.precompileDone or 0
    local compileTotal = state.precompileTotal or 0

    local message
    if _G.rfsuite.paths.moveFailed then
      message = state.i18n and state.i18n.t and state.i18n.t("app.restart_radio.move_failed_short")
        or "Settings not moved: card full?"
    else
      message = state.i18n and state.i18n.t and state.i18n.t("app.preparing") or "Preparing suite"
    end
    local screenW = LCD_W or 320
    local screenH = LCD_H or 240

    -- The pilot's colour scheme, as the widget's own loading screen has it. On the tool's own state the
    -- file is dropped again with this screen (see the run loop), since nothing else there reads it yet.
    local Schemes = loadModule("lib/color_schemes.lua")
    local scheme = state.preferences and state.preferences.general and state.preferences.general.color_scheme
    local colors = Schemes.colors(scheme)

    -- The logo, in the same box the widget's own connection splash gives it
    -- (widgets/dashboard/splash.lua): the arithmetic below is that file's, applied to the
    -- full screen instead of a widget zone. Reusing it rather than choosing new numbers
    -- keeps the tool's start and the widget's splash the same picture, and the caps are
    -- what stop a 400x84 image from filling a large screen.
    local logoW = math.max(112, math.min(math.floor(screenW * 0.80), 240))
    local logoH = math.max(36, math.min(math.floor(screenH * 0.32), 68))
    local logoX = math.floor((screenW - logoW) * 0.5)
    local logoY = math.max(6, math.floor(screenH * 0.10))

    local children = {
      {
        type = "rectangle",
        x = 0, y = 0, w = screenW, h = screenH,
        color = colors.page,
        filled = true
      },
      {
        type = "image",
        x = logoX, y = logoY, w = logoW, h = logoH,
        file = Schemes.logo(scheme)
      },
      {
        type = "label",
        x = 0, y = screenH / 2 - 44, w = screenW,
        text = title,
        color = colors.text,
        align = CENTER,
        font = MIDSIZE
      },
      {
        type = "label",
        x = 20, y = screenH / 2 - 4, w = screenW - 40,
        text = message,
        color = colors.muted,
        align = CENTER,
        font = SMLSIZE
      }
    }

    -- The bar is drawn only once there is something to count: before the walk has found a file
    -- there is no denominator, and an empty trough would claim a measurement that has not
    -- started. The track is the theme's inactive colour rather than its accent, so that an empty
    -- bar cannot be mistaken for a full one -- the failure the page overlay's own track had until
    -- this series. The denominator grows for as long as the tree is still being walked, but
    -- nothing is compiled before the walk is through, so the numerator is zero throughout it and
    -- the fill never runs backwards.
    local done = compileDone
    local total = compileTotal
    if total > 0 then
      local barW = math.min(420, math.max(200, screenW - 120))
      local barH = 12
      local barX = math.floor((screenW - barW) / 2)
      local barY = math.floor(screenH / 2) + 26
      local fillW = math.floor((barW - 4) * math.min(1, done / total) + 0.5)

      children[#children + 1] = {
        type = "rectangle",
        x = barX, y = barY, w = barW, h = barH,
        color = colors.rule,
        filled = true
      }
      if fillW > 0 then
        children[#children + 1] = {
          type = "rectangle",
          x = barX + 2, y = barY + 2, w = fillW, h = barH - 4,
          color = colors.accent,
          filled = true
        }
      end
    end

    lvgl.build(children)
    return
  end

  local saveProgress = SavePipeline and type(SavePipeline.getProgress) == "function"
    and SavePipeline.getProgress() or nil
  -- A page opened under a save is not built before the pipeline is loaded: its build can start its reads.
  -- The same limit on the tries as for its wakeup (M.run).
  local waitingForPipeline = false
  if state.pageNotWoken and not SavePipeline and state.pipelineTries < 5 then
    local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
    waitingForPipeline = shared ~= nil and (shared.run or shared.outcome) ~= nil
    if waitingForPipeline then
      logf("debug", "page opened under a save, the pipeline not loaded yet (try %d): Saving notice drawn", state.pipelineTries)
    end
  end

  state.pipelineNotice = waitingForPipeline
  if state.pendingSaveAction or saveProgress or state.saveOutcome or waitingForPipeline then
    local title = state.i18n and state.i18n.t and state.i18n.t("app.saving") or "Saving..."
    local message = state.i18n and state.i18n.t and state.i18n.t("app.saving_settings") or "Applying settings"
    local progress = 0.35
    local action = nil
    local actions = nil

    -- Until the save reaches the flight controller the notice says only that something is being
    -- applied, which is all a queued chain can honestly say. A pipeline fills the bar step by step,
    -- and stays on screen for the phases the old notice never covered: the restart, the wait for
    -- the board to answer and the read-back. A step's label is not shown: pages name their steps
    -- after the MSP command they send, an identifier for the log rather than a text the pilot can
    -- read, and it is never translated.
    if saveProgress then
      state.restartOfferGate = nil
      local phaseKey = SAVE_PHASE_TEXT[saveProgress.phase]
      message = (phaseKey and SAVE_TEXT[phaseKey]) or message
      progress = saveProgress.indeterminate and 1 or (saveProgress.fraction or 0)
      if saveProgress.saved then
        title = SAVE_TEXT.saved_title
      elseif saveProgress.restart then
        -- The restart offered after a failed save, titled as what it is: whether the settings were
        -- stored is not known (a lost answer to the EEPROM write may still have stored them). The
        -- phase texts are the ones a save with a reboot shows.
        title = SAVE_TEXT.restart
      end
      -- A finished save reports itself HERE, in the box that has been reporting all along. A
      -- native dialog for it would be drawn over this one from inside the reply handler, so
      -- this box could not be repainted away first -- and while such a dialog stands the tool's
      -- run() does not run at all.
      if saveProgress.terminal then
        local result = saveProgress.result or {}
        if result.restart == true then
          title = SAVE_TEXT.restart
          -- Seen restarting is what the pilot needs to know; a connect chain that is slow after it
          -- does not undo the restart.
          if result.rebootProven == true then
            message = SAVE_TEXT.restarted_message
          else
            message = SAVE_TEXT.restart_unconfirmed_failed
          end
        elseif result.applyOnly then
          if saveProgress.status == "done" and result.applied then
            title = SAVE_TEXT.applied_title
            message = SAVE_TEXT.applied_message
          else
            title = SAVE_TEXT.apply_failed_title
            message = result.sentAny and SAVE_TEXT.apply_failed_running
              or result.reason == "other_board" and SAVE_TEXT.apply_other_board
              or result.reason == "fc_unanswered" and SAVE_TEXT.apply_fc_unanswered
              or result.reason == "read_required" and SAVE_TEXT.identity_read_required
              or SAVE_TEXT.apply_failed_message
          end
        elseif saveProgress.status == "timeout" and result.saved then
          title = SAVE_TEXT.timeout_title
          message = SAVE_TEXT.timeout_message
        elseif saveProgress.status ~= "done" then
          -- A commit that went out and whose answer was lost may have stored the settings: not titled as not saved.
          title = result.commitSent == true and SAVE_TEXT.not_confirmed_title or SAVE_TEXT.failed_title
          message = SAVE_TEXT.failed_message
          if result.reason == "read_required" then
            if not result.sentAny and not result.commitSent then message = SAVE_TEXT.identity_read_required end
          elseif result.reason then
            message = saveReasonMessage({ ok = false, reason = result.reason, fallback = message }) or message
          end
          -- A write was acknowledged before the failure, so the board may run new values until it
          -- restarts. Continue comes first, so Enter straight after the notice changes nothing; the
          -- restart is not offered while the craft is armed or that cannot be told.
          if type(SavePipeline.offersRestart) == "function" and SavePipeline.offersRestart(result) then
            message = SAVE_TEXT.failed_running
            -- The run loop rebuilds the notice when this answer changes (restartGateKey).
            state.restartOfferGate = restartGateKey()
            if state.restartOfferGate == "open" then
              actions = {
                { text = SAVE_TEXT.dismiss, press = function()
                  SavePipeline.dismiss()
                  scheduleBuildUI(false)
                end },
                { text = SAVE_TEXT.restart, press = function()
                  -- Armed since the notice was drawn: the rebuild withdraws the button. The armed notice
                  -- is not raised here -- it is drawn only after this one, so it would stand up later.
                  if restartGateKey() ~= "open" then
                    pcall(Log.emit, "rfsuite.save", "save notice: restart refused, armed or uncertain", "warn")
                    scheduleBuildUI(false)
                    return
                  end
                  pcall(Log.emit, "rfsuite.save", "save notice: restart pressed", "info")
                  local ok, reason = SavePipeline.restartAfterFailure()
                  if not ok then
                    pcall(Log.emit, "rfsuite.save", "save notice: restart refused (" .. tostring(reason) .. ")", "warn")
                  end
                  scheduleBuildUI(false)
                end }
              }
            end
          end
        elseif result.reboot == true and result.rebootProven ~= true then
          -- Stored, and the board answers again, but nothing showed that it restarted: settings
          -- that take effect at boot may not be in effect yet. The pipeline leaves this notice
          -- standing instead of clearing it as a success.
          title = SAVE_TEXT.saved_title
          message = SAVE_TEXT.restart_unconfirmed
        else
          title = SAVE_TEXT.saved_title
          message = SAVE_TEXT.done_message
        end
        -- Battery and SmartFuel can have a durable SD-card change before the FC write starts.
        -- Report both parts here, including when the page has been closed and claims its result later.
        if (result.modelSettingsSaved or result.modelSettingsMissingId or result.radioSettingsResult) and not result.saved then
          if message == SAVE_TEXT.failed_running then message = SAVE_TEXT.partial_running
          elseif message == SAVE_TEXT.failed_message then message = SAVE_TEXT.partial_failed
          else message = SAVE_TEXT[PARTIAL_REASON[result.reason]] or message end
        end
        if result.modelSettingsSaved and not result.saved then
          title = result.commitSent == true and SAVE_TEXT.not_confirmed_title or SAVE_TEXT.partial_title
          local card = result.commitSent == true and SAVE_TEXT.model_saved_fc_unconfirmed or SAVE_TEXT.model_saved_fc_not
          message = message == SAVE_TEXT.partial_failed and card or card .. " " .. message
        elseif result.modelSettingsMissingId then
          if result.saved and result.status == "done" then
            title = SAVE_TEXT.partial_title
            message = SAVE_TEXT.fc_saved_message .. " " .. SAVE_TEXT.model_skipped_id
          else
            message = SAVE_TEXT.model_skipped_id .. " " .. message
          end
        elseif result.radioSettingsResult == "saved" and not result.saved then
          title = result.commitSent == true and SAVE_TEXT.not_confirmed_title or SAVE_TEXT.partial_title
          local radio = result.commitSent == true and SAVE_TEXT.radio_saved_fc_unconfirmed or SAVE_TEXT.radio_saved_fc_not
          message = message == SAVE_TEXT.partial_failed and radio or radio .. " " .. message
        elseif result.radioSettingsResult == "refused" or result.radioSettingsResult == "unconfirmed" then
          local uncertain = result.radioSettingsResult == "unconfirmed"
          local radio = uncertain and SAVE_TEXT.radio_unconfirmed or SAVE_TEXT.radio_not_saved
          if result.saved and result.status == "done" then
            title = SAVE_TEXT.partial_title
            message = SAVE_TEXT.fc_saved_message .. " " .. radio
          else
            if uncertain then title = SAVE_TEXT.not_confirmed_title end
            message = radio .. " " .. message
          end
        end
        -- In front of a failure's own text: a narrow screen shows three lines of the two (ui/loading_overlay.lua).
        if result.stillBlocked then
          message = result.saved and message .. "\n" .. SAVE_TEXT.still_blocked or SAVE_TEXT.still_blocked .. "\n" .. message
        end
      end
      if not actions and saveProgress.dismissible then
        action = {
          text = SAVE_TEXT.dismiss,
          press = function()
            SavePipeline.dismiss()
            scheduleBuildUI(false)
          end
        }
      end
    end

    -- A page with no pipeline is finished the moment its onSave returns, so there is no bar
    -- left to fill: the notice carries the result and the way out of it instead.
    if state.saveOutcome and not saveProgress then
      title = state.saveOutcome.title or title
      message = state.saveOutcome.message or message
      progress = 1
      action = {
        text = SAVE_TEXT.dismiss,
        press = function()
          state.saveOutcome = nil
          state.saveOverlayVisible = false
          scheduleBuildUI(false)
        end
      }
    end

    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    local lyt = {
      {
        type = "rectangle",
        x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
        color = Palette.panel,
        filled = true
      }
    }
    LoadingOverlay.append(lyt, {
      x = 0,
      y = 0,
      w = LCD_W or 320,
      h = LCD_H or 240,
      title = title,
      message = message,
      progress = progress,
      action = action,
      actions = actions
    })
    lvgl.build(lyt)
    state.saveOverlayVisible = true
    return
  end
  state.saveOverlayVisible = false

  -- The tool's own box rather than a native confirmation: that one has two answers, and Back on
  -- it is the same answer as its No, so a three-way question cannot be put through it without
  -- making the key that left the page also discard what was on it. Drawn here, the box is part of
  -- the run loop like every other notice, and Back on it means stay (onBack). The first button is
  -- the one that changes nothing, so a press of Enter straight after Back neither writes nor
  -- discards.
  if state.leavePromptVisible then
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    local lyt = {
      {
        type = "rectangle",
        x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
        color = Palette.panel,
        filled = true
      }
    }
    LoadingOverlay.append(lyt, {
      x = 0,
      y = 0,
      w = LCD_W or 320,
      h = LCD_H or 240,
      title = "@i18n(app.save.leave_title)@",
      message = (state.leavePromptAnswers and state.leavePromptAnswers.message) or "@i18n(app.save.leave_message)@",
      bar = false,
      actions = {
        { text = "@i18n(app.save.leave_stay)@", press = leavePromptStay },
        { text = "@i18n(app.save.leave_save)@", press = leavePromptSave },
        { text = "@i18n(app.save.leave_discard)@", press = leavePromptDiscard }
      }
    })
    lvgl.build(lyt)
    return
  end

  if state.armedNoticeVisible then
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    local lyt = {
      {
        type = "rectangle",
        x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
        color = Palette.panel,
        filled = true
      }
    }
    LoadingOverlay.appendNotice(lyt, {
      x = 0,
      y = 0,
      w = LCD_W or 320,
      h = LCD_H or 240,
      title = ARMED_NOTICE_TITLE,
      message = ARMED_NOTICE_MESSAGE,
      press = function()
        state.armedNoticeVisible = false
        scheduleBuildUI(false)
      end
    })
    lvgl.build(lyt)
    return
  end

  -- What the header's connection button opens: the detail behind the glyph, in the same box the
  -- armed refusal above uses. Its text was composed at the press, so what is drawn here is the
  -- connection as it stood when the pilot asked rather than a surface that has to keep itself up
  -- to date while it is open.
  if state.connStatusNoticeVisible then
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    local lyt = {
      {
        type = "rectangle",
        x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
        color = Palette.panel,
        filled = true
      }
    }
    LoadingOverlay.appendNotice(lyt, {
      x = 0,
      y = 0,
      w = LCD_W or 320,
      h = LCD_H or 240,
      title = state.connStatusNoticeTitle,
      message = state.connStatusNoticeMessage,
      buttonText = state.i18n and state.i18n.t and state.i18n.t("app.actions.close") or "Close",
      press = function()
        state.connStatusNoticeVisible = false
        scheduleBuildUI(false)
      end
    })
    lvgl.build(lyt)
    return
  end

  -- Raised once after a pass that rebuilt the whole tree (see leaveStartScreen), in the same box
  -- as the two notices before it; the same box says once that the pilot's data could not be
  -- moved, which no start screen stands long enough to say any more. Behind both, once per card, where
  -- the user level is: an update hides pages a pilot had in the menu.
  if state.restartNoticeVisible or state.moveFailedNoticeVisible or state.levelNoticeVisible then
    if lvgl and type(lvgl.clear) == "function" then lvgl.clear() end
    local lyt = {
      {
        type = "rectangle",
        x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
        color = Palette.panel,
        filled = true
      }
    }
    local i18n = state.i18n
    local message
    local title = i18n and i18n.t and i18n.t("app.restart_radio.title") or "Restart the radio"
    if state.restartNoticeVisible then
      message = i18n and i18n.t and i18n.t("app.restart_radio.message")
        or "The suite was updated and prepared. Restart the radio once so that the dashboard runs the new version too."
    elseif not state.moveFailedNoticeVisible then
      title = i18n and i18n.t and i18n.t("app.user_level_notice.title") or "Missing a page?"
      message = i18n and i18n.t and i18n.t("app.user_level_notice.message")
        or "The menu shows the Beginner level. More pages:\nSettings > General > User level."
    else
      message = i18n and i18n.t and i18n.t("app.restart_radio.move_failed")
        or "Settings not moved: card full? Please restart the radio."
    end
    LoadingOverlay.appendNotice(lyt, {
      x = 0,
      y = 0,
      w = LCD_W or 320,
      h = LCD_H or 240,
      title = title,
      message = message,
      buttonText = i18n and i18n.t and i18n.t("app.actions.close") or "Close",
      press = function()
        if not state.restartNoticeVisible then
          if state.moveFailedNoticeVisible then
            state.moveFailedNoticeVisible = false
          else
            M.closeLevelNotice()
          end
          scheduleBuildUI(false)
          return
        end
        state.restartNoticeVisible = false
        -- After the move of the pilot's data no page opens on this start: a page saves into the
        -- folder this state read at its start, and the next start no longer reads that one.
        if Precompile and Precompile.movedTheData() then
          state.shouldExit = true
          return
        end
        scheduleBuildUI(false)
      end
    })
    -- Behind the build: Back reads the notice away for good, so only once it was drawn.
    lvgl.build(lyt)
    state.levelNoticeOnScreen = not (state.restartNoticeVisible or state.moveFailedNoticeVisible)
    return
  end

  syncActivePageModule()

  local profile = DisplayProfile.current()
  local contentPad = profile.contentPad
  local labelIndent = profile.labelIndent
  local tileGap = profile.tileGap
  local groupTitleH = profile.groupTitleH
  local groupDivH = profile.groupDivH
  local groupGapAfter = profile.groupGapAfter
  local groupHeaderH = groupTitleH + groupDivH + groupGapAfter

  local breadcrumb = ""
  if not state.menu.isRoot() then
    breadcrumb = state.menu.getHeaderBreadcrumb()
    if breadcrumb == "" then breadcrumb = state.menu.getBreadcrumb() end
  end

  local pageTitle = state.menu.isRoot() and "Rotorflight" or state.menu.getHeaderTitle()
  local currentMenuId = state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or "root"
  if currentMenuId ~= "root" and not PageRegistry then
    ensurePageRegistry()
  end
  -- A procedural page may own its full-screen navigation while keeping the
  -- host's lifecycle and EXIT dispatch.
  local framePage = PageRegistry and PageRegistry.byMenuId and PageRegistry.byMenuId[currentMenuId]
  local ownsFrame = framePage and framePage.hideSuiteFrame == true
  local actions = Header.resolveActions({
    headerActions = state.headerActions,
    menu          = state.menu,
    i18n          = state.i18n,
    preferences   = state.preferences,
    PageRegistry  = PageRegistry,
    HelpRegistry  = HelpRegistry,
    -- The header calls a page hook of its own and has no logger of its own. It reports through
    -- this one rather than growing a second wording for the same event.
    reportHookCrash = reportHookCrash
  })
  -- What Back asks about unsaved changes depends on it: a page that does not offer Save has
  -- nothing the pilot could save instead of leaving.
  state.headerSaveOffered = actions.save == true

  -- Save and Reload remain interactive when armed on pages that declare them, so pressing
  -- either reaches onSave / onReload to report the armed refusal (modal dialog or non-blocking
  -- banner feedback, #136). The armed interlock is enforced safely inside the handlers.
  -- Keeping them active also unblocks saving local tool settings (which do not talk to the FC
  -- and are safe while armed).

  -- Clear and reuse the children table to reduce garbage collection
  local children = state.children
  wipeTable(children)
  appendPageBackground(children)

  local contentX = contentPad
  -- The strip sits flush under the page header and the content starts one gap below it, so
  -- everything the view already laid out is moved down by exactly the strip's own height.
  local bannerH = isArmed and (profile.armedBannerH or 24) or 0
  local contentY = tileGap + bannerH
  local contentW = LCD_W - contentPad * 2
  if ownsFrame then contentX, contentY, contentW = 0, bannerH, LCD_W end

  -- ── Help view (no lvgl.dialog – avoids LVGL lifecycle crashes) ───────────────
  if state.helpContent then
    local helpMessage = state.helpContent
    local helpTitle = state.helpPageTitle or pageTitle
    local helpSubtitle = state.helpPageSubtitle
    ensureHelpView()
    closeHelpDialogHandle()
    if HelpView and type(HelpView.open) == "function" then
      local opened = HelpView.open({
        i18n = state.i18n,
        contentX = contentX,
        contentY = contentY,
        contentW = contentW,
        lcdH = LCD_H,
        message = helpMessage,
        title = helpTitle,
        subtitle = helpSubtitle,
        icon = APP_ICON,
        onBack = onBack,
        requestRebuild = requestRebuild,
        header = Header,
        headerLayout = profile.header,
        state = state
      })
      if opened == true then
        return
      end
    end

    local helpLyt = HelpView.build({
      i18n = state.i18n,
      contentX = contentX,
      contentY = contentY,
      contentW = contentW,
      lcdH = LCD_H,
      message = helpMessage,
      title = helpTitle,
      subtitle = helpSubtitle,
      icon = APP_ICON,
      onBack = onBack,
      requestRebuild = requestRebuild,
      header = Header,
      headerLayout = profile.header,
      state = state
    })
    if lvgl and type(lvgl.clear) == "function" then
      lvgl.clear()
    end
    lvgl.build(helpLyt)
    return
  end
  -- ── End help view ────────────────────────────────────────────────────────────

  if bannerH > 0 then
    appendArmedBanner(children, contentX, 0, contentW, bannerH, currentArmedBannerText())
  end

  if state.menu.isRoot() then
    local groups    = state.menu.getRootGroups()
    local flatCards = Tiles.flattenRootCards(groups)
    -- Never alias cached root card tables into state.cards because submenu grid
    -- layout reuses state.cards as mutable output and would overwrite root data.
    wipeTable(state.cards)
    state.focusIndex = math.max(0, math.min(state.focusIndex, #flatCards))
    -- What each tile asks on the firmware's refresh pass, so that a change of the conditions that
    -- only enables or greys out tiles is applied where they stand (refreshRootTilesInPlace).
    local drawn = { cards = flatCards, enabled = {} }
    state.rootDrawn = drawn

    local cursorY   = contentY
    local flatIndex = 0

    for i = 1, #groups do
      local group   = groups[i]
      local computedCols = Tiles.computeColumns(contentW, profile.rootMinCardWidth, profile.rootMaxColumns)
      local columns = computedCols
      local layoutItems, rows = toWrappedItems(group.cards, columns)
      local rowHeight = profile.rootRowHeight
      local gridH = rows * rowHeight + math.max(0, rows - 1) * tileGap

      -- Section heading label (indented from left edge)
      children[#children + 1] = {
        type  = "label",
        x = contentX + labelIndent, y = cursorY,
        text  = group.title,
        color = Palette.text,
        font  = SMLSIZE
      }
      -- Divider line
      children[#children + 1] = {
        type   = "rectangle",
        x = contentX, y = cursorY + groupTitleH,
        w = contentW, h = groupDivH,
        color  = Palette.accent,
        filled = true
      }
      cursorY = cursorY + groupHeaderH

      local groupCards = GridLayout.layout(
        { x = contentX, y = cursorY, w = contentW, h = gridH },
        { rows = rows, cols = columns, gap = tileGap, padding = 0, items = layoutItems },
        {}
      )

      local groupBottom = cursorY
      for j = 1, #groupCards do
        local card     = groupCards[j]
        flatIndex      = flatIndex + 1
        local tileSize = computeTileSize(card.w, card.h, profile)
        local tileX    = card.x + math.floor((card.w - tileSize) / 2)
        local tileY    = card.y + math.floor((card.h - tileSize) / 2)

        local tileIndex = group.id .. "/" .. tostring(card.id)
        drawn.enabled[tileIndex] = card.data.enabled ~= false
        Tiles.append(
          children, tileX, tileY, tileSize,
          card.data.icon, card.data.text,
          flatIndex == state.focusIndex,
          getRootCardPressHandler(group.id, card.id),
          function() return drawn.enabled[tileIndex] end,
          card.data.lockedByArm and ARMED_BADGE_TEXT or nil,
          card.data.done == true
        )

        local bottom = tileY + tileSize
        if bottom > groupBottom then groupBottom = bottom end
      end

      cursorY = groupBottom + profile.groupGapBottom
    end

  else
    currentMenuId = state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
    ensurePageRegistry()
    local pageModule = PageRegistry and PageRegistry.byMenuId and PageRegistry.byMenuId[currentMenuId] or nil
    if pageModule and pageModule.build then
      wipeTable(state.cards)
      state.focusIndex = 0
      local pageBodyH = pageBodyHeight() - bannerH
      if ownsFrame then pageBodyH = LCD_H - bannerH end
      local ok, err, progress, stateText, press = true, nil, nil, nil, nil
      if type(pageModule.getViewState) == "function" then
        ok, err, progress, stateText, press = pcall(pageModule.getViewState, requestRebuild, state.i18n, state.menu,
          state.preferences, isArmed == true)
      end
      -- A page that names no state after a read of this visit failed has its starting values to show, if it cannot be
      -- saved either. One that can has its values; what failed then was not them.
      local visit = ok and not err and MspRuntime and MspRuntime.getState and MspRuntime.getState().pageVisit
      if visit and visit.readFailed and type(pageModule.canSave) == "function" then
        local asked, ready = pcall(pageModule.canSave)
        if asked and ready == false then err = "failed" else visit.readFailed = nil end
      end
      if ok and err and ownsFrame then
        -- A page with a frame of its own has none to show under a state the host draws: without the host's there would be no
        -- way back and no Reload on the screen.
        ownsFrame = false
        contentX, contentY, contentW = contentPad, tileGap + bannerH, LCD_W - contentPad * 2
        pageBodyH = pageBodyHeight() - bannerH
      end
      if ok and err then
        ok, err = pcall(appendPageState, children, contentX, contentY, contentW, pageBodyH, err, progress, stateText, press)
      elseif ok then ok, err = pcall(pageModule.build, {
        children = children,
        x = contentX,
        y = contentY,
        w = contentW,
        h = pageBodyH,
        armed = isArmed,
        visit = state.pageVisit,
        i18n = state.i18n,
        preferences = state.preferences,
        menu = state.menu,
        manifest = state.manifest,
        -- A page that offers its own way out -- a wizard that has reached its end, a tool that is
        -- finished -- needs the same route the back key takes. Passing it here rather than having
        -- the page reach into the menu keeps the navigation in one place.
        requestClose = function() leaveCurrentPage(false) end,
        -- Another page by its menu id, for a page that points the pilot on (a wizard that sends
        -- him to the page where a setting lives). Parked like a tile press and taken by run().
        openPage = function(menuId) if type(menuId) == "string" then state.pendingPageOpen = menuId end end,
        -- The unsaved-changes question, for a page about to drop an edit of its own accord.
        askUnsavedChanges = function(answers) return askUnsavedChanges(pageModule, answers) end,
        -- The header's Save, for a page whose own button ends a step by saving it (a setup
        -- assistant's last card). The same path, overlay, arming check and outcome as the header's;
        -- `onSaved` runs once the page's onSave has said its writes were taken.
        requestSave = function(onSaved) onSave(false, onSaved) end,
        openHelp = function(message, title, subtitle)
          local resolvedTitle = title or pageTitle
          local resolvedSubtitle = subtitle
          if resolvedSubtitle == nil and breadcrumb ~= "" then
            resolvedSubtitle = shortenBreadcrumb(breadcrumb)
          end
          openPageHelpDialog(message, resolvedTitle, resolvedSubtitle)
        end,
        requestRebuild = requestRebuild,
        requestRebuildAtTop = requestRebuildAtTop
      }) end

      if ok then
        state.pageBuildFailed = nil
        state.buildLimitStops = 0
        drawNextPass = state.hosted == true and state.firstDrawMenuId == currentMenuId
        keepScroll = true
      else
        -- Stopped at the instruction limit, which happens only where the tool runs inside the
        -- dashboard widget. EdgeTX raises that stop once per call and lets the rest of the call
        -- run, so this pass ends normally, and the build is simply run again on the next pass,
        -- BUILD_LIMIT_RETRIES times in a row at most, rather than being reported at once as a page
        -- that cannot be drawn. The body stays empty meanwhile.
        local retry = isCpuLimitStop(err) and state.buildLimitStops < BUILD_LIMIT_RETRIES
        if retry then
          state.buildLimitStops = state.buildLimitStops + 1
          logf("info", "build of %s stopped at the instruction limit, built again on the next pass (%d of %d)",
            tostring(currentMenuId), state.buildLimitStops, BUILD_LIMIT_RETRIES)
          scheduleBuildUI(false)
        else
          reportHookCrash("activePage.build", currentMenuId, err)
        end
        -- The page's own `wakeup` keeps being called while this failure page is up, and a page
        -- that did not finish building is the likeliest one to raise there too -- once per tick,
        -- through a reporter that writes to the serial port whatever the preferences say. Worse,
        -- a `requestRebuild` from such a wakeup rebuilds into the same raise. The latch stops
        -- that without deciding the page is dead: leaving the menu clears it, and so does the
        -- next build that completes.
        state.pageBuildFailed = currentMenuId
        -- The header is resolved before the page is built, so a page that declared Save, Reload
        -- or a star still offers all three on a screen its own build never finished -- and each
        -- of them would act on a page that does not exist. They come off. Help stays: it is
        -- answered for this menu id by the help registry, which never needed the build to run.
        actions.save = false
        state.headerSaveOffered = false
        actions.reload = false
        actions.star = false
        -- Everything the page appended before it raised belongs to a screen that will never be
        -- finished, and the armed strip appended before it does not. Both come off, the strip
        -- goes back on, and the failure takes the page body.
        wipeTable(children)
        appendPageBackground(children)
        if bannerH > 0 then
          appendArmedBanner(children, contentX, 0, contentW, bannerH, currentArmedBannerText())
        end
        if not retry then
          appendPageBuildError(children, contentX, contentY, contentW, pageBodyH, state.i18n, currentMenuId, err)
        end
      end
    elseif state.menu.isCurrentMenuPending() then
      -- A menu still being built (see stepCurrentMenu in M.run) shows a notice in place of its
      -- tiles until the build is done, and then the whole grid at once. No tile is on screen, so
      -- none can hold the focus or be pressed.
      state.cards = {}
      state.focusIndex = 0
      appendMenuPendingNotice(children, contentX, contentY, contentW, bannerH)
    elseif state.menu.getCurrentEntryCount() > GRID_TILES_PER_STEP then
      -- A grid too large for one pass is made over several (stepGridBuild in M.run) behind the
      -- same notice, and drawn here whole once it is made.
      local grid = state.gridBuild
      if grid == nil or not gridBuildFits(grid, currentMenuId, contentX, contentY, contentW) then
        grid = newGridBuild(currentMenuId, contentX, contentY, contentW, profile)
      end
      if grid.done then
        state.cards = grid.slots
        state.focusIndex = math.max(0, math.min(state.focusIndex, #grid.slots))
        table.move(grid.tiles, 1, #grid.tiles, #children + 1, children)
      else
        state.cards = {}
        state.focusIndex = 0
        appendMenuPendingNotice(children, contentX, contentY, contentW, bannerH)
        loadingGrid = grid
      end
    else
      local gridItems = state.menu.getCards()
      local computedCols = Tiles.computeColumns(contentW, profile.menuMinCardWidth, profile.menuMaxColumns)
      local columns   = computedCols
      local layoutItems, rows = toWrappedItems(gridItems, columns)
      local rowHeight = profile.tileMax
      local gridH = rows * rowHeight + math.max(0, rows - 1) * tileGap
      local cards     = GridLayout.layout(
        { x = contentX, y = contentY, w = contentW, h = gridH },
        { rows = rows, cols = columns, gap = tileGap, padding = 2, items = layoutItems },
        state.cards
      )
      state.cards = cards
      state.focusIndex = math.max(0, math.min(state.focusIndex, #cards))

      for i = 1, #cards do
        local card     = cards[i]
        local tileSize = computeTileSize(card.w, card.h, profile)
        local tileX    = card.x + math.floor((card.w - tileSize) / 2)
        local tileY    = card.y + math.floor((card.h - tileSize) / 2)

        Tiles.append(
          children, tileX, tileY, tileSize,
          card.data.icon, card.data.text,
          i == state.focusIndex,
          getCardPressHandler(card.id),
          card.data.enabled,
          card.data.lockedByArm and ARMED_BADGE_TEXT or nil,
          card.data.done == true
        )
      end
    end
  end

  -- Build layout: page + children table, then "?" button as sibling (same as Save in page.lua)
  local rootSubtitle = nil
  if breadcrumb ~= "" then
    rootSubtitle = shortenBreadcrumb(breadcrumb)
  elseif state.menu.isRoot() then
    ensureVersion()
    if Version and type(Version.getVersionString) == "function" then
      rootSubtitle = Version.getVersionString()
    end
  end

  local lyt = {
    {
      type     = "page",
      title    = pageTitle,
      subtitle = rootSubtitle,
      icon     = APP_ICON,
      back     = onBack,
      scrolled = keepScroll and keepPageScroll or nil,
      scrollTo = keepScroll and pageScrollPosition or nil,
      children = children
    }
  }

  if ownsFrame then
    lyt = children
  else
  Header.appendToLayout(lyt, {
    actions  = actions,
    i18n     = state.i18n,
    preferences = state.preferences,
    layout   = profile.header,
    onHelp   = onHelp,
    onStar   = onStar,
    onReload = onReload,
    onSave   = onSave,
    saveHeld = saveHeld,
    onBack   = onBack,
    connectionGlyph = currentConnectionGlyph,
    onConnectionStatus = showConnectionStatusNotice
  })
  end

  if lvgl and type(lvgl.clear) == "function" then
    lvgl.clear()
  end
  if drawNextPass then
    state.pendingLayout = lyt
    state.pendingLayoutMenuId = currentMenuId
    lvgl.build(pageDrawNotice())
    logf("debug", "page %s built, drawn on the next pass", tostring(currentMenuId))
    return loadingGrid
  end
  lvgl.build(lyt)
  openPageScroll()
  return loadingGrid
end

function M.buildUI()
  -- Opened from the dashboard a build can be stopped at the widget's instruction limit, and the
  -- request that started it is already gone, so the build is noted as owed before it starts and
  -- forgotten only once it is through: a stopped one is made again on the next pass (M.run).
  state.sceneBuildOwed = true
  -- After the build, so a stopped one leaves the grid build it had before: one still being made
  -- goes on being made, and one that is done is drawn by the build made again. A completed build
  -- of any other scene, or of the whole grid, lets it go.
  state.gridBuild = buildScene()
  state.sceneBuildOwed = false
end

-- ── Init / Run ────────────────────────────────────────────────────────────────

-- The entry ids that lead from a root entry down to the page `menuId`, depth first through the
-- menus the entries open. A menu is entered once per search, so a manifest that links menus in a
-- circle cannot loop. The search passes every entry before the page, in the call that initialises the
-- tool, and most entries are pages, listed among the menus with nothing in them: those are not entered.
local function findMenuPath(menuId, entries, path, seen)
  local menus = manifest and manifest.menus or {}
  for i = 1, #entries do
    local opens = entries[i].menuId
    if opens == menuId then
      path[#path + 1] = entries[i].id
      return true
    end
    local menu = opens and menus[opens]
    local pages = menu and menu.pages
    if pages and pages[1] and not seen[opens] then
      seen[opens] = true
      path[#path + 1] = entries[i].id
      if findMenuPath(menuId, pages, path, seen) then return true end
      path[#path] = nil
    end
  end
  return false
end

-- Open the page `menuId` the way the pilot would reach it: through the root entry that leads to
-- it, then through each menu below it. The page's conditions are the menu's -- a page the menu
-- would not offer now is not opened -- and a step that fails puts the menu back at its root. The
-- pilot's level is none of them: it hides tiles, and here the pilot has asked for the page.
-- Answers whether the page is open.
local function openLanding(menuId)
  local sections = manifest and manifest.sections or {}
  for i = 1, #sections do
    local section = sections[i]
    local path = {}
    if findMenuPath(menuId, section.pages or {}, path, {}) then
      local open = state.menu.openRootEntry(section.id, path[1], true) == true
      for k = 2, #path do
        if not open then break end
        open = state.menu.openEntry(path[k], true) == true
      end
      if open then
        logf("trace", "opened %s from outside the menu, whatever the user level", menuId)
        return true
      end
      while not state.menu.isRoot() do
        if not state.menu.goBack() then break end
      end
      return false
    end
  end
  return false
end

-- The end of the start screen, from the run loop once the compile pass is through, or from init
-- when no pass holds it, in which case it is never drawn. The caller asks for the next screen.
local function leaveStartScreen(now, why)
  state.initialLoad = false
  -- How long a pilot looked at this screen (10 ms ticks), and why it went.
  logf("info", "start screen left after %d ticks (%s)", math.floor((now or 0) - (state.startScreenTick or now or 0)), why)
  if not state.hosted and type(_G.rfsuite.clearModule) == "function" then
    _G.rfsuite.clearModule("lib/color_schemes.lua")
  end
  -- A pass that rebuilt the whole tree leaves the dashboard -- and, hosted, this tool --
  -- running the previous build's modules until the radio is restarted, so the pilot is
  -- asked for that once, on the screen that follows.
  if Precompile and type(Precompile.needsRestart) == "function" and Precompile.needsRestart() then
    state.restartNoticeVisible = true
    logf("debug", "start screen: restart requested")
  end
  -- The move of the pilot's data failed, on this start or an earlier one, and is retried behind the
  -- menu. The start screen said so while it waited for the connection; it no longer waits, so the
  -- pilot is told once in the same box, after the restart request when there is one.
  if _G.rfsuite.paths.moveFailed then
    state.moveFailedNoticeVisible = true
    logf("warn", "start screen: settings not moved, the pilot is told")
  end
end

-- `opts.hosted` is for a host that runs this file inside its own Lua state rather than as the
-- radio's tool script -- the dashboard widget does (widgets/dashboard/tool_host.lua). Everything
-- under _G.rfsuite is then the host's as well: the module cache, the event runner, the card
-- sink and the audio engine are the instances the host is already running. So a hosted tool
-- leaves those alone where it would otherwise own them -- it does not compile the tree, does
-- not announce, and on its way out does not reset the events, shut the sink, clear the chunk
-- cache or drop the global table.
--
-- `opts.landing`, for a hosted tool only, is the menuId of a page to open on instead of the menu
-- (openLanding). The back key on that page then closes the tool rather than stepping up to the
-- menu above it, because the pilot came from the host.
function M.init(opts)
  ensureInitDeps()

  state.hosted = type(opts) == "table" and opts.hosted == true

  ensurePreferencesSafe()
  state.shouldExit = false
  local prefs = loadPreferencesSafe()
  state.preferences = prefs
  _G.rfsuite.preferences = prefs

  -- The earliest point at which anything can be written, because the option lives in the file
  -- that was just read. Everything before this line -- the module loads and the preference read
  -- itself -- is invisible by construction and no option could change that.
  --
  -- What it does reach back over is the log ring: attaching seeds the sink from it, so the lines
  -- emitted while the modules above were loading go out with the first flush. A start that hangs
  -- after this point leaves the step file naming the stage it stopped in.
  logStep("init: preferences read", true)

  -- Before the first build, so the first frame and every native control on it are in the scheme. The
  -- theme slots: here when the tool runs as a script of its own, on run's first pass when hosted
  -- (writeThemeSlots).
  local scheme = prefs and prefs.general and prefs.general.color_scheme
  Palette.apply(scheme)
  state.themeSlotsTries = 0
  if state.hosted then
    state.themeSlotsOwed = true
    logf("trace", "theme slots owed: written on the first pass after init")
  else
    state.themeSlotsOwed = nil
    local schemeOk, schemeErr = pcall(writeThemeSlots)
    if not schemeOk then
      logf("error", "theme slots not written: %s", tostring(schemeErr))
    end
  end

  local locale = resolveLocaleFromSystem()
  state.i18n       = I18n.new(locale)
  logStep("init: locale " .. tostring(locale), true)
  _G.rfsuite.savePreferences = performSave
  state.manifest = manifest
  logStep("init: menu registry", true)
  state.menu       = MenuRegistry.new(manifest, state.i18n, {
    conditions = {
      developerTools = prefs.general and prefs.general.developer_tools == true,
      previewSetupWizard = prefs.general and prefs.general.preview_setup_wizard == true,
      previewInflightTuning = prefs.general and prefs.general.preview_inflight_tuning == true,
      fblConnected = false,
      -- Declared here rather than left to the first run() tick, so that the build M.init()
      -- does below already asks the registry a question it can answer. run() owns the value
      -- from its first pass on.
      modelArmed = false
    },
    userLevel = Prefs.userLevel(prefs),
    apiVersionProvider = function()
      local root = _G and _G.rfsuite
      local session = root and root.session
      return session and session.apiVersion or nil
    end,
    iconByMenuIdProvider = function()
      ensurePageRegistry()
      return PageRegistry and PageRegistry.iconByMenuId or nil
    end
  })
  state.userLevelRead = state.menu.userLevel
  logf("info", "user level %s, saved: %s", tostring(state.menu.userLevel), tostring(prefs.general and prefs.general.user_level))
  state.memBucket  = nil
  state.memLastTick = 0
  state.stateLineTick = 0
  state.memLowWarned = false
  state.lastInputTick = getTime and getTime() or 0
  state.startScreenTick = getTime and getTime() or 0
  state.ignoreNextPageKey = false
  state.suppressPressFrames = 0
  state.suppressBackFrames = 0
  state.backGestureActive = false
  state.lastBackTick = 0
  state.focusIndex = 0
  state.activePageMenuId = nil
  state.pageBuildFailed = nil
  state.helpContent = nil
  state.helpPageTitle = nil
  state.helpPageSubtitle = nil
  state.pendingBuildUI = false
  state.pendingGcAfterBuild = false
  state.backgroundDeferred = false
  state.pendingSaveAction, state.saveWaitsSince, state.heldReload, state.closeHeldSince = nil, nil, nil, nil
  state.saveOutcome = nil
  state.saveOverlayVisible = false
  state.armedNoticeVisible = false
  state.leavePromptVisible = false
  state.leavePromptAnswers = nil
  state.headerSaveOffered = false
  state.armedFeedbackUntil = nil
  state.armedFeedbackText = nil
  state.connStatusNoticeVisible = false
  state.restartNoticeVisible = false
  state.moveFailedNoticeVisible = false
  state.levelNoticeVisible, state.levelNoticeOnScreen = false, false
  state.pendingMenuOpen = nil
  state.pendingPageOpen = nil
  state.isClosing = false
  state.closeTicks = nil
  state.closeSendSince, state.closeSaidAt, state.closeLost, state.closeSave = nil, nil, nil, nil
  state.closeReleaseSince, state.closeReleaseCut = nil, nil
  state.closeMemStart = nil
  state.mspLastTick = 0
  state.fblConnected = false
  state.rfConnected = false
  state.infoSessionSnapshot = nil
  state.mspUnsupportedDialogShown = false
  state.mspUnsupportedVersionShown = nil
  state.mspLinkConfigWarningAt = 0
  state.mspAttached = false
  state.initialLoad = true
  state.lastProgressSnapshot = ""
  state.precompileDone = 0
  state.precompileTotal = 0
  state.precompileShownAt = nil
  state.compileHeldConnect = false
  state.rootDrawn = nil
  state.rootRefreshOwed = false
  ensureVersion()
  logf("info", "user folder: %s", tostring(_G.rfsuite.paths.user))
  logf("debug", "header icon %s (screen width %s)", APP_ICON, tostring(LCD_W))
  -- `developer.precompile = false` skips the pass: every file is then compiled by the loader
  -- when a page first needs it, and the tool opens on its menu without a start screen -- meant for
  -- automated runs on a card that starts without bytecode each time. Like the rest of the
  -- developer section it is written by hand; an absent key keeps the pass. Without Precompile
  -- the start screen counts the compile as finished.
  --
  -- Every start, hosted or from the radio's tools menu, compiles only a tree that is not the one
  -- last compiled (lib/precompile.lua, startIfStale), as the widgets do: a tree that is already
  -- compiled costs two small file reads instead of a timestamp read per source, which held the
  -- start screen for seconds with nothing to compile. Hosted, a pass the widgets still run is
  -- joined and its progress shown here. A source edited on the card is compiled by the loader when
  -- a page first needs it; `developer.precompile = "full"` walks the whole tree at every start to
  -- get ahead of that, compiling whatever is missing or older than its source.
  local developer = prefs and prefs.developer
  local skipPrecompile = developer and developer.precompile == false
  if not skipPrecompile then
    ensurePrecompile()
    if Precompile then
      local version = Version and Version.VERSION or nil
      if developer and developer.precompile == "full" then
        logf("info", "compile pass: whole tree on request (developer.precompile)")
        Precompile.start(version)
      elseif not Precompile.startIfStale(version) then
        logf("info", "compile pass: none, the tree is the one last compiled")
      end
    end
  end
  -- With nothing to compile and no data to move there is nothing for the start screen to wait
  -- for, so it is left before the first build and the first frame is the menu. A move retried
  -- behind the connection reports itself finished and holds nothing.
  local nothingToWaitFor = true
  if Precompile then
    nothingToWaitFor = select(3, Precompile.getProgress())
  end
  if nothingToWaitFor then
    leaveStartScreen(getTime and getTime() or 0, "nothing to compile, not drawn")
  else
    logf("debug", "start screen shown: compile pass running")
  end
  state.landingMenuId = nil
  state.visitMenuId = nil
  state.landingRefused = nil
  local landing = state.hosted and type(opts) == "table" and opts.landing or nil
  if type(landing) == "string" then
    -- The conditions as they stand now rather than as a registry made a moment ago starts them, for
    -- the walk below: hosted, the flight controller's state is already known to this Lua state.
    state.fblConnected = readFblConnected()
    state.menu.setCondition("fblConnected", state.fblConnected)
    state.menu.setCondition("modelArmed", isModelArmed())
    if openLanding(landing) then
      state.landingMenuId = landing
      -- A visit (`opts.visit`): the page or menu is the edge of the tool for as long as it stays
      -- open, whichever pages the pilot goes through below it.
      if opts.visit == true then state.visitMenuId = landing end
      -- The start screen can hold the first build while the page's wakeup already runs: its first read
      -- has to go under the page's client, the one the close drops.
      syncActivePageModule()
    elseif opts.visit == true then
      -- The host's menu offered it and the tool does not. Never the tiles in its place: the visit
      -- ends, and the host says so.
      logf("warn", "visit to %s refused by the menu, the tool closes", landing)
      state.landingRefused = true
      state.isClosing = true
    else
      logf("info", "landing %s not offered, the tool opens on its menu", landing)
    end
  end
  -- Where the tool opens on its menu: not in front of a page the dashboard opened. Not on a card without
  -- settings, which is a new radio's (or one on which nothing was ever saved, and the two look the same), and
  -- not while the level is not known, where nothing is hidden.
  local general = prefs.general
  if state.landingMenuId == nil and not state.isClosing and type(general) == "table" and general.user_level == nil
    and prefs.absentAtLoad ~= true and not prefs.levelUnknown then
    state.levelNoticeVisible = true
    logf("info", "no user level saved: the pilot is told where it is")
  end
  -- A page the host opened the tool on is built on the next pass, not in this one. Hosted, init
  -- is one widget call under the widget's instruction limit, and by here it has loaded the
  -- manifest, the menu registry and the preferences; a page's first build on top of that stops at
  -- the limit, and EdgeTX lets the rest of a call run once it has raised that stop, so a module the
  -- page loads under a pcall of its own can come back nil and fail later in a reply handler. The
  -- start screen used to take this pass. With nothing to compile it is left before the first
  -- build, so the page waits one pass instead; a start screen that still stands is built now.
  -- Hosted, the theme slots take the next pass and the first build the one after it.
  if state.themeSlotsOwed then
    logf("info", "first build after the theme slots (landing %s)", tostring(state.landingMenuId))
    scheduleBuildUI(false)
  elseif state.landingMenuId ~= nil and not state.initialLoad then
    logf("info", "landing %s: first build on the next pass", tostring(state.landingMenuId))
    scheduleBuildUI(false)
  else
    logStep("init: first build", true)
    M.buildUI()
  end
  logStep("init: done", true)
end

--- Whether the page of a visit was refused when the tool opened (`opts.visit`, M.init).
function M.landingRefused()
  return state.landingRefused == true
end

-- Hoisted out of `M.run`. EdgeTX drives `run()` from the standalone window's event
-- check, so anything declared inside it is built again on every refresh. None of the
-- three captures anything from that call and none of them changes while the script
-- runs, so file scope is where they belong.
local function isEvent(ev, ...)
  for i = 1, select("#", ...) do
    local c = select(i, ...)
    if c and ev == c then return true end
  end
  return false
end

-- Read once instead of per call. The globals a radio exports do not change while the
-- script runs, and a nil entry is skipped by the type tests below exactly as before.
local BACK_KEY_CANDIDATES = {
  _G.KEY_EXIT,
  _G.KEY_RTN,
  _G.KEY_RETURN,
  _G.KEY_ESC
}

-- The RELEASE edge and the long press, never the press edge.
--
-- One press of the back key reaches this script twice. Going down it arrives as a raw generated
-- event; coming up it arrives as the page element's own `back` callback, or -- on a screen that
-- holds nothing focusable -- as a raw break event. Acting on both ran the handler twice for one
-- press, and the second run stepped a further level out of any page whose own back hook had
-- just handled the first: a pack detail view went to the flight list instead of the pack list,
-- and an open editor was abandoned AND its tab changed.
--
-- The press edge is also the one that arrives while the on-screen keyboard is up: the release
-- goes to the keyboard, which closes itself and forwards nothing, so a press-edge back reached
-- the page while the pilot was still typing and threw the form away under the keyboard.
local BACK_EVENT_GENERATORS = {
  _G.EVT_KEY_BREAK,
  _G.EVT_KEY_LONG
}

-- Which edge a key event carries sits in its flag bits rather than in its name, so the press
-- edge can be told apart without knowing which of the EVT_* names a given radio exports -- and
-- the raw value 1537 that used to be special-cased here is simply one of them, RTN pressed.
local KEY_EDGE_STEP = 0x0200
local KEY_EDGE_FIELD = 0x0E00
local KEY_EDGE_PRESS = 0x0600

local function isKeyPressEdge(ev)
  if type(ev) ~= "number" or ev == 0 then
    return false
  end
  -- The flag bits are contiguous, so two remainders isolate them without needing bit32.
  local edge = ev % (KEY_EDGE_FIELD + KEY_EDGE_STEP) - ev % KEY_EDGE_STEP
  return edge == KEY_EDGE_PRESS
end

local function isGeneratedBackEvent(ev)
  if type(ev) ~= "number" or ev == 0 then
    return false
  end

  local keyCandidates = BACK_KEY_CANDIDATES
  local generators = BACK_EVENT_GENERATORS

  for gi = 1, #generators do
    local gen = generators[gi]
    if type(gen) == "function" then
      for ki = 1, #keyCandidates do
        local key = keyCandidates[ki]
        if type(key) == "number" then
          local ok, generated = pcall(gen, key)
          if ok and generated == ev then
            return true
          end
        end
      end
    end
  end

  return false
end

local function isBackEvent(ev)
  -- Checked before the names, because a name can carry the press edge too.
  if isKeyPressEdge(ev) then
    return false
  end

  if isEvent(
    ev,
    EVT_VIRTUAL_EXIT,
    EVT_EXIT_BREAK
  ) then
    return true
  end

  return isGeneratedBackEvent(ev)
end

-- The screen the tool closes behind: one text on an empty panel. No page is left to show anything on.
function M.drawClosing(text)
  if not (lvgl and lvgl.clear) then return end
  lvgl.clear()
  state.rootDrawn = nil
  lvgl.build({
    {
      type = "rectangle",
      x = 0, y = 0, w = LCD_W or 320, h = LCD_H or 240,
      color = Palette.panel,
      filled = true
    },
    {
      type = "label",
      x = 0, y = (LCD_H or 240) / 2 - 10, w = LCD_W or 320,
      text = text,
      color = Palette.panelText,
      align = CENTER,
      font = MIDSIZE
    }
  })
end

function M.sayNotSent(now)
  state.closeSaidAt = now
  logf("warn", "closing: not everything arrived, the pilot is told")
  M.drawClosing(state.i18n and state.i18n.t and state.i18n.t("app.closing_not_sent")
    or "Not everything reached the flight controller.\nSwitch it off and on before you fly.")
end

-- Is the tool to stay behind its closing screen for one more pass? What the pages put in as they were let go -- an override's
-- release, a value taken back -- is sent by nobody once the tool is gone: its queue ends with it. So it waits for the writes and a running save, not
-- for other reads, five seconds at most and seven for a save, and says for three more when they did not all arrive: those still waiting then, and those the
-- queue threw away meanwhile, with a lost link or without an answer. Opened from the dashboard the queue goes on without the tool.
-- Armed, the queue is emptied and nothing is said: the pilot is flying.
function M.closeHeld(event)
  local queue = not state.hosted and MspRuntime and MspRuntime.getState().queue
  if not queue or isModelArmed() then return false end
  local now = getTime and getTime() or 0
  if state.closeSaidAt then
    -- A key ends it, but not in the first second: that one was pressed or let go before there was anything to read.
    local stood = now - state.closeSaidAt
    return stood <= 300 and (stood < 100 or event == nil or event == 0)
  end
  -- A save sends its next write when the one before it is answered or read back, so between two of them the queue holds none.
  local save, sending = state.closeSave, SavePipeline and SavePipeline.stillSending()
  local waiting = queue:holdsWrite() or sending ~= nil
  local failed = SavePipeline and SavePipeline.leftUndone(save)
  -- The restart owed behind a stored write begins once the save before it has ended: from then on it is the one to wait for.
  if sending and not failed then state.closeSave = sending end
  if not waiting and not failed and queue.writesLost <= (state.closeLost or 0) then return false end
  if not state.closeSendSince then
    state.closeSendSince = now
    logf("info", "closing: waiting for writes that are not out yet")
  end
  -- A save has more to ask than a release: its questions about the clock come on top (tasks/msp/save_pipeline.lua).
  if not waiting or now - state.closeSendSince > (state.closeSave and 700 or 500) then M.sayNotSent(now) end
  return true
end

function M.run(event, touchState)
  if lvgl == nil then
    lcd.drawText(10, 10, "LVGL support required (EdgeTX 2.11+)", WHITE)
  end

  if state.menu then
    if state.radioSaveEdit then recoverRadioSaveEdit(true) end
    local now = getTime and getTime() or 0
    local transitionedMenuThisTick = false
    local deferBackground = false
    local builtThisPass = false

    if state.drawnMenuId ~= nil then
      logf("debug", "the pass that drew page %s used %s%%", tostring(state.drawnMenuId), tostring(lastCallUsage()))
      state.drawnMenuId = nil
    end

    local armed = isModelArmed()


    if armed ~= state.lastModelArmedState then
      state.lastModelArmedState = armed
      -- The registry is the one place that already knows why an entry is or is not
      -- available, and it invalidates its own card caches when a condition moves. Feeding
      -- the armed state in here costs no new update path: the scheduleBuildUI below is the
      -- redraw this transition already asked for.
      state.menu.setCondition("modelArmed", armed)
      if not armed then
        -- The refusal has outlived its reason; it must not stand over the tool after a disarm.
        state.armedNoticeVisible = false
        state.armedFeedbackUntil = nil
        state.armedFeedbackText = nil
        -- And no cached reply has outlived the flight that just ended: an in-flight
        -- adjustment can have moved any of them, and this is the edge the cache's own keys
        -- cannot see. It costs no new update path -- the transition is already handled here.
        dropMspResponseCache()
      end
      if armed then
        -- The question about unsaved changes is not left standing over an armed model. The page
        -- comes back with its changes, and Back now leaves it without asking (onBack).
        state.leavePromptVisible = false
        state.leavePromptAnswers = nil
        -- Clear MSP queue to abort any pending MSP operations immediately
        if SavePipeline then SavePipeline.noteArmed() end
        ensureMspRuntime()
        if MspRuntime and type(MspRuntime.getState) == "function" then
          local mspState = MspRuntime.getState()
          if mspState and mspState.queue and type(mspState.queue.clear) == "function" then
            pcall(mspState.queue.clear, mspState.queue)
          end
        end
      end
      scheduleBuildUI(false)
    end

    if armed then
      state.lastInputTick = now
    end

    -- Attaching brings the MSP runtime up, which loads its modules; while a compile pass holds the
    -- connection (below) that waits for the pass too, as on the dashboard.
    if not state.mspAttached and not (Precompile and Precompile.isRunning()
        and not Precompile.runsBehindConnection()) then
      ensureMspRuntime()
      if MspRuntime and type(MspRuntime.attach) == "function" then
        MspRuntime.attach("tool")
        state.mspAttached = true
      end
    end

    if (state.suppressPressFrames or 0) > 0 then
      state.suppressPressFrames = state.suppressPressFrames - 1
    end
    if (state.suppressBackFrames or 0) > 0 then
      state.suppressBackFrames = state.suppressBackFrames - 1
    end

    if getTime and event and event ~= 0 then
      state.lastInputTick = getTime()
    end

    -- Keep a single focus model: LVGL handles PAGE/PAGE- and ENTER natively.
    -- We only handle EXIT/back here.
    local backEvent = isBackEvent(event)

    if not backEvent then
      state.backGestureActive = false
    end

    if backEvent and (state.suppressBackFrames or 0) <= 0 then
      onBack("event", event)
    end

    if state.isClosing then
      if not state.closeTicks then
        logToFile("Closing sequence started (Tick 0).")
        logStep("closing tick 0", true)
        -- A page built and not drawn yet is not drawn any more.
        state.pendingLayout = nil
        state.pendingLayoutMenuId = nil
        -- Tick 0: ONLY build the UI overlay. Do NOT do any cleanup or GC yet.
        -- This ensures the Lua VM yields immediately and EdgeTX can draw the screen.
        M.drawClosing(state.i18n and state.i18n.t and state.i18n.t("app.closing_rfsuite") or "Closing RFSuite...")
        -- Only once the page's controls are gone: the next tick releases the page, and a pass stopped
        -- before the clear would leave them on the screen over it. It is made again instead.
        state.closeTicks = 0
        return 0 -- Yield to OS immediately
      end

      -- The event runtime is not woken any more, and with it goes the decoder of the arming flags. Without them a craft
      -- armed from here on still reads as disarmed, and what is left in the queue goes out to it.
      if Events and type(Events.readArming) == "function" then Events.readArming() end
      
      -- Closed from outside right behind the press of Save: the page is still there, so the save is brought on its way first.
      -- Its question has bounds of its own; past this one, or armed, it ends and the notice says so at the next opening.
      if state.closeTicks == 0 and unsentSave() then
        state.closeHeldSince = state.closeHeldSince or (getTime and getTime() or 0)
        if not isModelArmed() and (getTime and getTime() or 0) - state.closeHeldSince <= CLOSE_HOLD_TICKS then
          MspRuntime.tick()
          SavePipeline.wakeup()
          local action, shared = state.pendingSaveAction, _G.rfsuite.tasks.savePipeline
          if action and not (shared.run or shared.waiting) then
            state.pendingSaveAction = nil
            local ok, err = pcall(action)
            if not ok then pcall(Log.emit, "rfsuite", "pendingSaveAction failed: " .. tostring(err), "error") end
          end
          return 0
        end
        SavePipeline.endUnsent(state.pendingSaveAction ~= nil, isModelArmed())
      end

      if state.closeTicks == 0 then
        -- Tick 1: Do page releases and event resets (this queues any override resets)
        logToFile("Closing sequence Tick 1. Starting cleanup.")
        logStep("closing tick 1: cleanup", true)
        state.pendingBuildUI = false
        state.pendingGcAfterBuild = false
        state.pendingSaveAction = nil
        state.saveOutcome = nil
        state.saveOverlayVisible = false
        state.leavePromptVisible = false
        state.leavePromptAnswers = nil
        state.pendingMenuOpen = nil
        state.pendingPageOpen = nil
        closeHelpDialogIfOpen()
        
        -- Release all pages in the registry (queues override/rollback resets). Its writes stay --
        -- the shutdown ticks below are there to get exactly those out.
        releasePages()
        -- What a page threw away itself as it closed is not lost.
        local queue = MspRuntime and MspRuntime.getState().queue
        state.closeLost = queue and queue.writesLost or 0
        state.closeSave = SavePipeline and SavePipeline.stillSending()

        -- Hosted, the event runner is the host's and stays running.
        if not state.hosted and Events and type(Events.reset) == "function" then
          logToFile("Resetting events.")
          pcall(Events.reset)
        end
      end

      -- Run MSP ticks to process the queued packets during shutdown (ticks 1 to 15). In the dashboard only until the MSP runtime
      -- has taken the model as armed: it has emptied the queue then, and until the tool is gone the dashboard announces nothing
      -- and does not open the flight's record.
      if state.closeTicks <= 15
          and not (state.hosted and state.closeTicks > 0 and MspRuntime and MspRuntime.getState().lastArmed == true) then
        if MspRuntime and type(MspRuntime.tick) == "function" then
          pcall(MspRuntime.tick)
        end
      elseif not state.hosted and SavePipeline and SavePipeline.owesRelease() and state.closeReleaseCut ~= "over" then
        -- What a save has to take back, the block against arming, nobody takes back once the tool's queue is gone. A save that
        -- is not through after CLOSE_HOLD_TICKS is ended first, and the release then gets CLOSE_HOLD_TICKS too. That is less than
        -- the save pipeline goes on trying for (RELEASE_TIMEOUT_SECONDS): on a lost link the tool closes and the block can stay,
        -- until the flight controller restarts.
        local now = getTime and getTime() or 0
        if not state.closeReleaseSince then
          state.closeReleaseSince = now
          logToFile("Closing waits for a save to take back what it has set.")
        end
        if now - state.closeReleaseSince > CLOSE_HOLD_TICKS then
          state.closeReleaseSince = now
          state.closeReleaseCut = state.closeReleaseCut and "over" or "cut"
          if state.closeReleaseCut == "over" then logToFile("Closing waits no longer for it.") end
          local _, cut = pcall(SavePipeline.cutShort)
          -- Cut short, it is said at once, while the release is still being tried. One that was through already is told only
          -- where the block may stay. Nothing is put up over an armed model.
          if (cut or state.closeReleaseCut == "over") and not state.closeSaidAt and not isModelArmed() then M.sayNotSent(now) end
        end
        pcall(MspRuntime.tick)
        pcall(SavePipeline.wakeup)
        return 0
      elseif M.closeHeld(event) then
        pcall(MspRuntime.tick)
        -- What a save does behind a pause, and not on an answer, it does in there.
        if state.closeSave then pcall(SavePipeline.wakeup) end
        return 0
      elseif not state.shouldExit then
        -- Tick 16: Finalize library cleanup and detach MSP
        logToFile("Closing sequence finalizing. Detaching MSP.")
        -- The radio's colours first, while the paths and the log the restore reads are still there.
        if ThemeSlots then
          pcall(ThemeSlots.restore, "tool closed")
        end
        logStep("closing: detaching MSP", true)
        if state.mspAttached then
          if MspRuntime and type(MspRuntime.detach) == "function" then
            pcall(MspRuntime.detach, "tool")
          end
          state.mspAttached = false
        end
        
        -- Clear chunk cache to allow all compiled functions to be garbage collected. Hosted, the
        -- module cache it also empties is the one the host is running on.
        if not state.hosted and _G.rfsuite and _G.rfsuite.utils
          and type(_G.rfsuite.utils.clearChunkCache) == "function" then
          logToFile("Clearing compiled chunk cache.")
          pcall(_G.rfsuite.utils.clearChunkCache)
        end
        
        -- Release references to libraries to allow them to be GC'd
        GridLayout = nil
        I18n = nil
        DisplayProfile = nil
        manifest = nil
        MenuRegistry = nil
        PageRegistry = nil
        HelpRegistryFactory = nil
        HelpRegistry = nil
        Tiles = nil
        Header = nil
        HelpView = nil
        PreferencesSafe = nil
        Version = nil
        MspRuntime = nil
        Log = nil
        Events = nil
        Audio = nil
        Sensors = nil
        ArmedState = nil

        -- Clear the global table so everything becomes unreachable -- unless it is the host's.
        if not state.hosted then
          _G.rfsuite = nil
        end

        -- Clear local state fields to break references to heavy tables
        state.i18n = nil
        state.menu = nil
        state.preferences = nil
        state.children = nil
        state.cards = nil
        state.gridBuild = nil
        state.telemetryState = nil
        state.audioState = nil
        state.cardHandlers = nil
        -- Both are reused across frames and therefore still point at the tables cleared above.
        state.wakeupContext = {}
        state.audioContext = {}

        state.shouldExit = true
      end

      state.closeTicks = state.closeTicks + 1
      
      -- Skip all other background tasks and exit immediately
      if state.shouldExit then
        logToFile("Closing sequence returning 2 to EdgeTX.")
        logStep("closing: returning to the radio", true)
        if state.mspAttached and MspRuntime and type(MspRuntime.detach) == "function" then
          pcall(MspRuntime.detach, "tool")
          state.mspAttached = false
        end
        return 2
      end
      return 0
    end

    -- The theme slots a hosted init left owed, on a pass that builds nothing: the build, the menu's step
    -- and the page's wakeup wait for the next pass; the link's own ticks run as on any pass.
    -- Never while closing: the closing sequence above has returned by here.
    local slotsThisPass = false
    if state.themeSlotsOwed then
      writeOwedThemeSlots()
      slotsThisPass = true
    end
    if state.sceneBuildOwed and not state.isClosing then
      state.pendingBuildUI = true
    end
    -- A page the previous pass built is drawn first, in a pass of its own: a build asked for
    -- meanwhile waits for the next pass rather than sharing this one (see drawPendingPage).
    if state.pendingLayout ~= nil and not state.isClosing and drawPendingPage() then
      builtThisPass = true
    elseif state.pendingBuildUI and not state.isClosing and not slotsThisPass then
      -- Owed before the request is taken off: a pass stopped in between would otherwise lose the build and
      -- leave the old screen standing (M.buildUI).
      state.sceneBuildOwed = true
      state.pendingBuildUI = false
      local doGc = state.pendingGcAfterBuild == true
      state.pendingGcAfterBuild = false
      M.buildUI()
      builtThisPass = true
      if doGc and collectgarbage then
        collectgarbage("collect")
      end
      -- A scene build is the most expensive thing a pass does. The periodic MSP and audio ticks
      -- further down step aside to the next pass rather than land in the same call -- their
      -- timers are not advanced, so they run one pass late and nothing is dropped. Only once in
      -- a row: on a second build in succession they run, so a screen that rebuilds on every pass
      -- still gets them on every other one. The start screen is left out: it rebuilds on every
      -- step of the connection, and holding the MSP tick back there would slow the very chain it
      -- is waiting for.
      deferBackground = not state.backgroundDeferred and not state.initialLoad
    end
    state.backgroundDeferred = deferBackground

    -- The card sink advances here and nowhere else in this state, once per pass whatever is on
    -- screen. It decides for itself whether anything is written, and the armed state only
    -- lengthens its interval. A write formats up to a batch of held lines, so it steps aside on a
    -- pass that has just built a page, like the MSP and audio ticks below; its interval is not
    -- advanced, so it writes on the next pass instead.
    if not deferBackground then
      local cardSink = sink()
      if cardSink and type(cardSink.tick) == "function" then
        pcall(cardSink.tick, armed)
      end
    end

    if state.heldReload and not MspRuntime.pageWrite() then
      local held = state.heldReload
      state.heldReload = nil
      if held.page == getActivePageModule() and not isModelArmed() then held.run() end
    end

    -- Another write holds the save pipeline: this one waits for it with the notice up, and is given up with a sentence
    -- where that never ends.
    if state.pendingSaveAction and not state.isClosing then
      local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
      local now = getTime and getTime() or 0
      if not (shared and (shared.run or shared.waiting)) then
        state.saveWaitsSince = nil
      else
        state.saveWaitsSince = state.saveWaitsSince or now
        if now - state.saveWaitsSince > SAVE_WAIT_TICKS then
          state.pendingSaveAction, state.saveWaitsSince = nil, nil
          reportSaveOutcome({ ok = false, reason = "busy" })
        end
      end
    end

    -- The pass of the press was stopped before the notice was put up: without it the save would never be carried out, and Save
    -- and Back would wait for it for good.
    if state.pendingSaveAction and not state.saveOverlayVisible and not state.isClosing then
      state.saveOverlayVisible = true
      scheduleBuildUI(false)
    end

    if state.pendingSaveAction and state.saveOverlayVisible and not state.saveWaitsSince and not state.isClosing then
      local action = state.pendingSaveAction
      -- Owed before the save is taken off, like a build above: a pass stopped in between would leave the
      -- Saving notice standing with nothing behind it.
      state.sceneBuildOwed = true
      state.pendingSaveAction = nil
      state.saveOverlayVisible = false
      local ok, err = pcall(action)
      if not ok then
        pcall(Log.emit, "rfsuite", "pendingSaveAction failed: " .. tostring(err), "error")
      end
      -- A page that only queues its writes is finished here and the notice goes; a page that
      -- started the pipeline is not, and the notice stays up for the phases that follow.
      if SavePipeline and type(SavePipeline.isForegroundActive) == "function" and SavePipeline.isForegroundActive() then
        state.saveOverlayVisible = true
      end
      -- A page that reported an outcome is finished, but the notice is not: it is now the box
      -- carrying the result, and it stands until the pilot reads it away.
      if state.saveOutcome then
        state.saveOverlayVisible = true
      end
      -- Ensure the save overlay is replaced even when page.onSave returns false.
      scheduleBuildUI(false)
    end

    -- A reported save that carried a linger has it counted here rather than by the page, which
    -- is gone by the time it runs out.
    if state.saveOutcome and state.saveOutcome.clearAt and not state.isClosing
      and (getTime and getTime() or 0) >= state.saveOutcome.clearAt then
      state.saveOutcome = nil
      state.saveOverlayVisible = false
      scheduleBuildUI(false)
    end

    if state.armedFeedbackUntil and not state.isClosing
      and (getTime and getTime() or 0) >= state.armedFeedbackUntil then
      state.armedFeedbackUntil = nil
      state.armedFeedbackText = nil
      scheduleBuildUI(false)
    end

    -- The pipeline's reply-driven steps advance themselves; this drives the phases that wait on
    -- time -- the bound on a flight controller that does not come back, and the bound on the
    -- connect chain. Repaint on what is DISPLAYED rather than on every tick, the same rule the
    -- start screen follows, or an unchanged notice would be rebuilt at tick rate. The progress
    -- table is a new one on every call, so it is asked for only when the pipeline's revision
    -- says something may have changed; the snapshot still decides whether that is a repaint.
    if SavePipeline and type(SavePipeline.wakeup) == "function" and not state.isClosing then
      SavePipeline.wakeup()
      local saveRevision = SavePipeline.getRevision()
      if saveRevision ~= state.lastSaveRevision then
        state.lastSaveRevision = saveRevision
        local saveProgress = SavePipeline.getProgress()
        local snapshot = saveProgress and (tostring(saveProgress.phase) .. "/"
          .. tostring(saveProgress.done) .. "/" .. tostring(saveProgress.label) .. "/"
          .. tostring(saveProgress.dismissible)) or nil
        if snapshot ~= state.lastSaveSnapshot then
          state.lastSaveSnapshot = snapshot
          state.saveOverlayVisible = snapshot ~= nil
          scheduleBuildUI(false)
        end
      end
      -- A standing notice that offers Restart FC follows the arming state and the link: the
      -- button comes and goes with them, which the pipeline's revision does not see.
      if state.restartOfferGate then
        if not SavePipeline.hasOutcome() then
          state.restartOfferGate = nil
        elseif restartGateKey() ~= state.restartOfferGate then
          pcall(Log.emit, "rfsuite.save", "save notice: restart offer follows the arming state / link", "debug")
          scheduleBuildUI(false)
        end
      end
    end

    if state.pendingMenuOpen and not state.isClosing then
      -- The press parks a target and this is where it is taken, a tick later. A press with no
      -- open after it is the shape of a menu step that stalls, and the two lines apart are what
      -- tell that apart from a press that never registered.
      if type(state.pendingMenuOpen) == "table" then
        logf("debug", "open root section=%s card=%s", tostring(state.pendingMenuOpen.section),
          tostring(state.pendingMenuOpen.card))
        state.menu.openRootEntry(state.pendingMenuOpen.section, state.pendingMenuOpen.card)
      else
        logf("debug", "open entry=%s", tostring(state.pendingMenuOpen))
        state.menu.openEntry(state.pendingMenuOpen)
      end
      state.focusIndex = 0
      state.pendingMenuOpen = nil
      transitionedMenuThisTick = true
      scheduleBuildUI(true)
    end

    -- A page asked for another page (ctx.openPage). Leaving goes up to the root, so the page on
    -- screen is released by the next build like any page that is left; the target is then opened
    -- through its root entry, so its conditions are the menu's. A page the menu would not offer
    -- now is not opened, and the menu stays at its root.
    if state.pendingPageOpen and not state.isClosing and not transitionedMenuThisTick and
      (state.leavePromptVisible or state.saveOverlayVisible or state.pendingSaveAction ~= nil) then
      -- A save prompt or a save in progress belongs to the page on screen; leaving under it would
      -- answer it for the wrong page. The request is dropped, and the pilot asks again.
      logf("info", "page %s not opened, a save prompt or save is in progress", tostring(state.pendingPageOpen))
      state.pendingPageOpen = nil
    end
    if state.pendingPageOpen and not state.isClosing and not transitionedMenuThisTick then
      local target = state.pendingPageOpen
      state.pendingPageOpen = nil
      while not state.menu.isRoot() do
        if not state.menu.goBack() then break end
      end
      if not openLanding(target) then
        logf("info", "page %s not offered, the menu stays at its root", target)
      end
      state.landingMenuId = nil
      state.focusIndex = 0
      transitionedMenuThisTick = true
      scheduleBuildUI(true)
    end

    -- A menu whose entries are made while the tool runs -- the dashboard theme menu, one tile per
    -- installed theme -- is built one step per pass (app/menu_registry.lua, stepCurrentMenu), so
    -- no single pass carries the whole build: opened from the dashboard, every pass is a widget
    -- call and is stopped at the widget's instruction limit, and a build stopped there would start
    -- over on the next pass. A pass that opened a menu or built the screen takes no step. The menu
    -- being stepped is noted before the step and forgotten only once the screen has been asked
    -- for, so a pass stopped anywhere between the step that completes the build and that request
    -- leaves the note behind, and the next pass makes the request instead.
    if not transitionedMenuThisTick and not builtThisPass and not slotsThisPass and not state.isClosing then
      local onScreen = state.menu.getCurrentMenuId()
      if state.menu.isCurrentMenuPending() then
        state.steppedMenuId = onScreen
        state.menu.stepCurrentMenu()
      end
      if state.steppedMenuId ~= nil and not state.menu.isCurrentMenuPending() then
        if state.steppedMenuId == onScreen then
          state.menu.finishCurrentMenu()
          scheduleBuildUI(false)
        end
        state.steppedMenuId = nil
      end

      -- A grid too large for one pass (GRID_TILES_PER_STEP) is made the same way, one step per
      -- pass while its notice is on screen. Once it is made the screen is asked for on every such
      -- pass until a build has drawn it, which is what clears state.gridBuild (M.buildUI).
      local grid = state.gridBuild
      if grid ~= nil then
        if not grid.done then
          stepGridBuild(grid)
        end
        if grid.done then
          scheduleBuildUI(false)
        end
      end
    end

    local currentMenuId = state.menu and state.menu.getCurrentMenuId and state.menu.getCurrentMenuId() or nil
    -- The page drives the queue itself, but after a loss only tick() can make the link usable again.
    local mspSpeedPageActive = currentMenuId == "developer_msp_speed_page"
      and not (MspRuntime and type(MspRuntime.needsTick) == "function" and MspRuntime.needsTick())

    -- The start screen stands only while the compile pass (or the move of the pilot's data) runs.
    -- It does not wait for the flight controller: the connection runs behind the menu exactly as
    -- it does when a flight controller appears after the tool has opened, the header's status
    -- button reports it, and the tiles that need it stay greyed out until it has answered.
    if state.initialLoad then
      local compileDone, compileTotal, compileFinished = 0, 0, true
      if Precompile then
        Precompile.step()
        compileDone, compileTotal, compileFinished = Precompile.getProgress()
      end
      -- The compile moves the bar one file per run cycle and every repaint rebuilds this screen, so
      -- the count shown follows at most once a second, as on the dashboard's splash. A new total
      -- and the end of the pass are taken at once, so the screen moves on without waiting for it.
      if compileTotal ~= state.precompileTotal or compileDone >= compileTotal
          or now - (state.precompileShownAt or 0) >= 100 then
        state.precompileDone = compileDone
        state.precompileShownAt = now
      end
      state.precompileTotal = compileTotal

      -- The connection is held while the pass runs (below) and is let go with the start screen.
      if state.compileHeldConnect and compileFinished then
        state.compileHeldConnect = false
        logf("info", "compile pass finished: connecting")
      end

      -- Repaint when what is DISPLAYED changes, which is the compile count.
      local snapshot = tostring(state.precompileDone) .. "/" .. tostring(compileTotal)
      if snapshot ~= state.lastProgressSnapshot then
        state.lastProgressSnapshot = snapshot
        scheduleBuildUI(false)
      end

      -- Hold the start screen until the compiling is through, which is the point of doing it
      -- here rather than on the first page that happens to need a file.
      if compileFinished then
        leaveStartScreen(now, "compile pass done")
        scheduleBuildUI(false)
      else
        logf("trace", "start screen held: compile %d/%d", compileDone, compileTotal)
      end
    end

    -- A retry of the move of the pilot's data carries on behind the menu (lib/precompile.lua).
    if _G.rfsuite.paths.moveTo and Precompile and Precompile.runsBehindConnection() then
      Precompile.stepShared()
    end

    local moveHolds = _G.rfsuite.paths.moveTo and Precompile and Precompile.holdsConnectionForMove()
    -- Nothing is attached, ticked or queued while a compile pass runs, as on the dashboard: the
    -- connect chain would load the same files the pass is compiling, and the start screen waits for
    -- the pass anyway. A move retried behind the connection does not hold it.
    local compileHolds = Precompile and Precompile.isRunning() and not Precompile.runsBehindConnection()
    if compileHolds and not state.compileHeldConnect then
      state.compileHeldConnect = true
      logf("info", "compile pass running: connection held until it finishes")
    end
    if (not moveHolds) and (not compileHolds)
        and (not transitionedMenuThisTick) and (not deferBackground) and (not mspSpeedPageActive)
        and MspRuntime and type(MspRuntime.tick) == "function" then
      if now == 0 or (now - (state.mspLastTick or 0)) >= 5 then
        state.mspLastTick = now
        MspRuntime.tick()
        -- Let events process (telemetry, arm state transitions, etc.)
        ensureEvents()
        if Events and type(Events.wakeup) == "function" then
          pcall(Events.wakeup)
        end
        -- The wakeup above is what fills the queue while the connect chain runs. Without a
        -- second turn here every request it enqueues waits for the next tick of this block
        -- before it is looked at.
        if type(MspRuntime.pump) == "function" then
          MspRuntime.pump(true)
        end
      end
    end

    if not armed then
      -- A page whose build raised is not running; only the failure page is. Its `wakeup` would
      -- be looking at state the aborted build never created.
      local buildFailedHere = state.pageBuildFailed ~= nil
        and state.pageBuildFailed == state.activePageMenuId
      -- Nor on the theme slots' pass: a landing page is active from init on, and is built only on the
      -- pass after, so its wakeup waits for that build as it does without the slots.
      -- Nor a page opened under the notice of a save, until that is gone. While the save writes, a read can go out
      -- between two writes and bring back values from before it, which the page's next save would put back; while
      -- it restarts the flight controller, the read can be lost; and an outcome the page has waiting for itself
      -- would take the place of the one that is shown. A save dismissed during its restart has no notice and holds
      -- nothing.
      if state.pageNotWoken then
        -- Asked before the first build as well, which otherwise loads the pipeline.
        local shared = _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
        local stands = shared ~= nil and (shared.run or shared.outcome) ~= nil
        if stands and not SavePipeline then
          state.pipelineTries = state.pipelineTries + 1
          SavePipeline = loadModule("tasks/msp/save_pipeline.lua")
        end
        local waits
        if SavePipeline then waits = SavePipeline.coversScreen()
        -- The loading can be stopped at the instruction limit: the next passes try again. A file that cannot be
        -- loaded at all does not hold the page for good.
        else waits = stands and state.pipelineTries < 5 end
        -- The notice the build has drawn for a pipeline that was not loaded yet (buildScene) is replaced.
        -- The page is woken after that build, as on any other opening.
        if state.pipelineNotice and (SavePipeline or not waits) then
          scheduleBuildUI(false)
          waits = true
        end
        state.pageNotWoken = waits
      end
      if (not transitionedMenuThisTick) and (not buildFailedHere) and (not slotsThisPass) and not state.pageNotWoken then
        local activePage = getActivePageModule()
        local wakeupFn = activePage and (activePage.wakeup or activePage.onWake)
        if type(wakeupFn) == "function" then
          -- Filled rather than built: this runs at frame rate, and a fresh five-key table per
          -- frame is the largest single source of garbage the tool produces while a page is
          -- merely open. No page writes into what it is handed here, so one table serves them
          -- all; the fields are re-read every frame, so a page still sees current state.
          local wakeupContext = state.wakeupContext
          wakeupContext.i18n = state.i18n
          wakeupContext.preferences = state.preferences
          wakeupContext.menu = state.menu
          wakeupContext.manifest = state.manifest
          wakeupContext.requestRebuild = requestRebuild
          wakeupContext.requestRebuildAtTop = requestRebuildAtTop
          local ok, err = pcall(wakeupFn, wakeupContext)
          if not ok then
            reportHookCrash("activePage.wakeup", state.activePageMenuId, err)
          end
        end
      end
    end

    logMemoryUsage(now, deferBackground)

    updateRuntimeMenuConditions()
    maybeRefreshInfoPageFromSession()
    -- After the conditions, which is where `state.fblConnected` is brought up to date.
    updateConnectionStatus()

    -- Audio feedback polling (throttled to about 5 Hz)
    -- Hosted, the host announces: a second audio state here would call out what the host's
    -- has already called out.
    if not state.hosted and (not deferBackground) and Audio and type(Audio.process) == "function"
      and (now - state.lastAudioTick) >= 20 then
      state.lastAudioTick = now

      local lqReading = Sensors and Sensors.getValue("link")
      local lq = lqReading or 0
      local vbatReading = Sensors and Sensors.getValue("voltage")
      local vbat = vbatReading or 0
      -- The tool drives tasks/events/telemetry_bg in its own Lua state as well, so SmartFuel's
      -- hand-over is available here exactly as it is in the dashboard widget, and is preferred
      -- over the sensor for the same reason.
      local smart = _G.rfsuite and _G.rfsuite.session and _G.rfsuite.session.smartfuel or nil
      local fuel
      if smart and smart.unavailable then
        fuel = -1
        state.telemetryState.fuel = nil
        state.telemetryState.consumedMah = nil
        state.telemetryState.fuelTelemetrySeen = false
      else
        fuel = (smart and smart.fuel)
          or (Sensors and (Sensors.getValue("smartfuel") or Sensors.getValue("fuel")))
          or -1
      end

      if type(fuel) == "number" and fuel >= 0 then
        if fuel > 100 then fuel = 100 end
      end

      local batteryReady = (vbat > 0) or (fuel >= 0)
      local rfReady = (lq ~= 0)
      local connected = readFblConnected()
      local telemetryReady = connected and batteryReady and rfReady
      -- The test is a reading and not a latch, and this branch used to run on every audio tick
      -- for as long as it failed: five times a second, with no model powered up, while the
      -- connect chain had not finished, or with the link up and no battery reading arrived. The
      -- three reads that decide the test stay per tick -- they are the edge -- and so does the
      -- master volume in the last branch below. The clean-up belongs to the transition, the way
      -- the dashboard widget has it already (widgets/dashboard/runtime.lua:2807-2831), and on
      -- both sides that is what the calls mean. `Sensors.reset()` empties every matched path,
      -- every miss record, every back-off and the field-info cache
      -- (lib/sensors.lua:646-680), so on each of those ticks it threw away what the tick
      -- before had learned and sent the next one back to the top of each source's list. The
      -- back-off lib/sensors.lua keeps for a source this radio does not carry (#260) had no
      -- chance to act in between: it was cleared before the next tick read.
      local wasTelemetryReady = state.lastAudioReady == true

      if telemetryReady then
        -- The reading, and not the readiness fallback beside it -- the same rule `lq` above
        -- follows, and for the same reason. A pack that is disconnected while the flight
        -- controller stays alive on its BEC reads as zero volts, and storing the last positive
        -- value instead would report the pack that is gone as still being there. The alerts that
        -- read this field all require a voltage above zero, so writing the zero costs none of
        -- them anything; what it buys is that the widget and the tool now describe the same
        -- machine, which is what the field exists for.
        state.telemetryState.voltage = (type(vbatReading) == "number") and vbatReading or state.telemetryState.voltage
        state.telemetryState.fuel = fuel >= 0 and fuel or state.telemetryState.fuel
        if fuel >= 0 then
          -- The fuel alerts stay silent until a real reading has arrived, so that the seeded
          -- default cannot be announced as a measurement.
          state.telemetryState.fuelTelemetrySeen = true
        end

        -- lib/audio.lua is shared: the dashboard widget hands it the state its own readTelemetry
        -- builds (widgets/dashboard/runtime.lua), the tool hands it this table. An announcement is
        -- written once against a field name, so it can only behave the same on both paths if both
        -- callers supply the same fields under the same names and with the same normalisation --
        -- which is what the block below mirrors, rounding included.
        --
        -- Polled only while telemetryReady holds. That avoids polling 18 absent sensors at 5 Hz
        -- while disconnected, and keeps state.telemetryState clean until real values arrive
        -- rather than seeding it with roundInt(nil, fallback) defaults on every offline tick.
        if Sensors then
          local ts = state.telemetryState
          local armFlagsValue = Sensors.getValue("armflags")

          ts.rpm = Sensors.getValue("rpm") or ts.rpm
          -- Only a reading is stored. `lq` above falls back to 0 for the readiness test
          -- further down, and writing that fallback here would report a link quality of
          -- zero as a measurement on a setup whose battery telemetry keeps this loop
          -- running while no link sensor is present.
          ts.lq = lqReading or ts.lq
          -- Which sensor answered for `link`, so that a consumer can tell a quality in percent
          -- from an RSSI in dBm: the search path in lib/sensors.lua ends in 1RSS and 2RSS.
          -- Sensors.active_paths is filled on the telemetry path only, so this stays nil under
          -- the simulator and a consumer has to cope with not being told.
          ts.lqSource = (Sensors.active_paths and Sensors.active_paths.link) or ts.lqSource
          local pid, rate, battery = Sensors.getProfiles()
          ts.profile = roundInt(pid or ts.profile, ts.profile)
          ts.rateProfile = roundInt(rate or ts.rateProfile, ts.rateProfile)
          ts.batteryProfile = roundInt(battery or ts.batteryProfile, ts.batteryProfile)
          ts.armFlags = roundInt(armFlagsValue or ts.armFlags, ts.armFlags or 0)
          local armDisableFlagsValue = Sensors.getValue("armdisableflags")
          if type(armDisableFlagsValue) == "number" then
            ts.armDisableFlags = math.max(0, math.floor(armDisableFlagsValue + 0.5))
          end
          -- None until the sensor has answered: 0 is one of the states, and the first real one would be spoken as a change.
          local governor = Sensors.getValue("governor")
          if ts.governor == nil then Audio.governorRead(state.audioState, governor) end
          ts.governor = roundInt(governor, ts.governor)
          -- This pass's reading and nil while nothing answers, never a held or a made-up 0:
          -- lib/audio.lua speaks a rescue on a change between two readings, and a 0 standing in
          -- for a sensor not found yet would make its first real reading look like one. Read
          -- only while one of its announcements is on (`rescueWanted`, set by lib/audio.lua).
          if state.audioState and state.audioState.rescueWanted then
            ts.rescue = roundInt(Sensors.getValue("rescue"), nil)
          else
            ts.rescue = nil
          end
          ts.mcuTemp = roundInt(Sensors.getValue("temp_mcu") or ts.mcuTemp, ts.mcuTemp or 0)
          ts.escTemp = roundInt(Sensors.getValue("temp_esc") or ts.escTemp, ts.escTemp or 0)
          ts.bec_voltage = Sensors.getValue("bec_voltage") or ts.bec_voltage
          ts.throttlePercent = roundInt(Sensors.getValue("throttle_percent") or ts.throttlePercent, ts.throttlePercent or 0)

          local currentValue = Sensors.getValue("current")
          local wattsValue = Sensors.getValue("watts")
          if type(wattsValue) ~= "number" and type(currentValue) == "number" and vbat > 0 then
            wattsValue = vbat * currentValue
          end
          ts.current = currentValue or ts.current
          ts.currentStopped, ts.currentReadAt = Sensors.readingStopped("current", currentValue, ts.currentStopped, ts.currentReadAt)
          ts.watts = wattsValue or ts.watts
          -- ESC load, as the dashboard widget derives it (widgets/dashboard/runtime.lua): this
          -- tick's current as a share of the limit in the per-model store, and nil -- not the last
          -- value -- where either is missing, so the ESC load alert judges what the widget's would.
          local modelPrefs = _G.rfsuite and _G.rfsuite.session and _G.rfsuite.session.modelPreferences
          local escLimit = tonumber(type(modelPrefs) == "table" and type(modelPrefs.battery) == "table"
            and modelPrefs.battery.esc_current_limit or nil)
          if escLimit and escLimit > 0 and type(currentValue) == "number" then
            ts.escLoad = currentValue / escLimit * 100
          else
            ts.escLoad = nil
          end
          ts.altitude = Sensors.getValue("altitude") or ts.altitude
          if not (smart and smart.unavailable) then
            ts.consumedMah = (smart and smart.consumption) or Sensors.getValue("smartconsumption") or ts.consumedMah
          end

          if type(armFlagsValue) == "number" then
            if type(bit32) == "table" and type(bit32.btest) == "function" then
              ts.armed = bit32.btest(armFlagsValue, 1)
            else
              ts.armed = armFlagsValue ~= 0
            end
          end

          -- The dashboard widget's rule, from the same file: the sensor, the count set on the flight
          -- controller, the one it detected, and a guess from the pack voltage last. After
          -- the arm state of this pass, since a count is only given up on the ground.
          local packCells = loadModule("lib/pack_cells.lua")
          if packCells then
            ts.batteryCellCount, ts.batteryCellSource = packCells.resolve(Sensors.getValue("battery_cell_count"),
              vbatReading, ts.batteryCellCount, ts.batteryCellSource, ts.armed == true)
          end

          ts.rss1 = readFirstSensorNumber(RSS1_SOURCES, ts.rss1)
          ts.rss2 = readFirstSensorNumber(RSS2_SOURCES, ts.rss2)
          -- The transmitter's power, which only the TX power alert uses: read only while that alert
          -- is on (`txPowerWanted`, set by lib/audio.lua), into the field the dashboard widget uses,
          -- and this pass's reading or nil -- never a held value.
          if state.audioState and state.audioState.txPowerWanted then
            ts.tpwr = Sensors.getValue("TPWR")
          else
            ts.tpwr = nil
          end

          -- The readings only the link headroom and SNR alerts use, each read only while an alert
          -- that needs it is on (flags set by lib/audio.lua): the air rate under either flag, the
          -- antenna in use and the signal at the transmitter module under `linkHeadroomWanted`,
          -- the two signal-to-noise ratios under `linkSnrWanted`. Into the fields the dashboard
          -- widget uses, and this pass's reading or nil -- never a held value.
          local la = state.audioState
          local headroomWanted = la and la.linkHeadroomWanted
          local snrWanted = la and la.linkSnrWanted
          if headroomWanted or snrWanted then
            ts.rfMode = Sensors.getValue("RFMD")
          else
            ts.rfMode = nil
          end
          if headroomWanted then
            ts.antenna = Sensors.getValue("ANT")
            ts.trss = Sensors.getValue("TRSS")
          else
            ts.antenna = nil
            ts.trss = nil
          end
          if snrWanted then
            ts.rsnr = Sensors.getValue("RSNR")
            ts.tsnr = Sensors.getValue("TSNR")
          else
            ts.rsnr = nil
            ts.tsnr = nil
          end

          -- The skipped-frame counter, for the telemetry dropouts alert in lib/audio.lua, as the
          -- widget's readTelemetry reads it: a reading or nil, and only while that alert is on
          -- (`dropoutsWanted`, set by lib/audio.lua). Here it is read on every audio tick.
          if state.audioState and state.audioState.dropoutsWanted then
            ts.skippedFrames = Sensors.getValue("skipped_frames")
          else
            ts.skippedFrames = nil
          end
        end

        local modelName = nil
        if _G.rfsuite and _G.rfsuite.session then
          modelName = _G.rfsuite.session.modelName
        end
        local audioContext = state.audioContext
        audioContext.audioState = state.audioState
        audioContext.preferences = state.preferences
        state.telemetryState.rfConnected = state.rfConnected
        audioContext.state = state.telemetryState
        audioContext.modelName = modelName
        Audio.process(audioContext, { log = function(msg, level) if Log then pcall(Log.emit, "rfsuite.audio", msg, level, false) end end })
      elseif wasTelemetryReady then
        -- The connection is gone, and it was there a moment ago -- the edge, not the state.
        -- Nothing is announced here: the edge cannot tell which half went away. `rfReady` and
        -- the link behind `connected` fall within a moment of each other on a lost RF link,
        -- which is the radio's own announcement, and a flight controller that stops sending with
        -- the link up keeps its last readings and never reaches this edge. `Audio.process` hears
        -- that case from the telemetry frames, while the tool is still in the branch above.
        if Audio and type(Audio.resetConnectionState) == "function" then
          Audio.resetConnectionState(state.audioState)
        else
          state.audioState.initialized = false
          state.audioState.modelAnnounced = false
        end
        if Sensors and type(Sensors.reset) == "function" then
          Sensors.reset()
        end
        -- Every field the block above writes is cleared here, one for one. A field left
        -- standing is read after the next connect as if it had just been measured, and
        -- the reading it carries belongs to the link that went away.
        state.telemetryState.profile = nil
        state.telemetryState.rateProfile = nil
        state.telemetryState.batteryProfile = nil
        state.telemetryState.voltage = nil
        state.telemetryState.bec_voltage = nil
        state.telemetryState.previousSessionFuel = state.telemetryState.fuel
        state.telemetryState.fuel = nil
        state.telemetryState.fuelTelemetrySeen = nil
        state.telemetryState.rpm = nil
        state.telemetryState.lq = nil
        state.telemetryState.lqSource = nil
        state.telemetryState.armFlags = nil
        state.telemetryState.armDisableFlags = nil
        local wasArmed = state.telemetryState.armed == true
        state.telemetryState.armed = nil
        state.telemetryState.governor = nil
        state.telemetryState.rescue = nil
        state.telemetryState.mcuTemp = nil
        state.telemetryState.escTemp = nil
        state.telemetryState.throttlePercent = nil
        state.telemetryState.current = nil
        state.telemetryState.watts = nil
        state.telemetryState.escLoad = nil
        state.telemetryState.altitude = nil
        state.telemetryState.consumedMah = nil
        state.telemetryState.batteryCellCount = nil
        state.telemetryState.batteryCellSource = nil
        -- The flight controller's count goes with it: this is also a pack taken off with the link up, and
        -- no reading of its voltage is taken from here on. Not in flight, where a short dropout ends here
        -- and the count could not be asked for again.
        local session = _G.rfsuite and _G.rfsuite.session
        if session and not wasArmed then session.boardCells, session.boardCellsWanted = nil, nil end
        state.telemetryState.rss1 = nil
        state.telemetryState.rss2 = nil
        state.telemetryState.tpwr = nil
        state.telemetryState.rfMode = nil
        state.telemetryState.antenna = nil
        state.telemetryState.trss = nil
        state.telemetryState.rsnr = nil
        state.telemetryState.tsnr = nil
        -- What the link headroom alerts learned about this link (lib/audio.lua, lib/link_rates.lua),
        -- cleared where the dashboard widget clears the same fields on its own state
        -- (widgets/dashboard/runtime.lua, updateConnectionState): the next link may be a
        -- reflashed or swapped module.
        state.telemetryState.linkGeneration = nil
        state.telemetryState.linkPingSent = nil
        state.telemetryState.skippedFrames = nil
      else
        -- Still not ready, and not the edge either -- the stretch in between. Nothing here is
        -- connection state, so there is nothing to announce and nothing to clear, but the
        -- master volume is a radio-side effect and has to keep following the pilot's setting
        -- while the tool waits. `Audio.process` drives it while the connection is up and the
        -- reset above drives it on the edge. The dashboard widget runs `process` only while it is
        -- ready, and refreshes the volume the same way as here while it is not
        -- (widgets/dashboard/runtime.lua, performBackgroundWork). Gating the whole pass on the
        -- edge had left the variable written once per loss and then not again at all.
        --
        -- It settles on the same level it always did, and that is worth saying plainly rather
        -- than claiming a difference. `resetConnectionState` refreshes the volume with no
        -- `self` (lib/audio.lua), so `is_rf_connected` reads
        -- `_G.rfsuite.session.rfConnected`; `publishConnected` writes that field from the same
        -- `session.isConnected` this tool copies into `state.rfConnected` at
        -- ui/home.lua:1384 (tasks/events/runtime.lua:125-126), and both of those come from the
        -- one RSSI reading behind `mspState.lastConnected` (tasks/msp/runtime.lua:425, :832).
        -- The two agree today. Passing the state says which of them the tool means instead of
        -- leaving it to a field another module happens to write, and it is the call the widget
        -- makes as well.
        if Audio and type(Audio.refreshConnectionVolume) == "function" then
          local audioContext = state.audioContext
          audioContext.audioState = state.audioState
          audioContext.preferences = state.preferences
          state.telemetryState.rfConnected = state.rfConnected
          audioContext.state = state.telemetryState
          Audio.refreshConnectionVolume(audioContext)
        end
      end

      -- Read at the end of the block, so both sides of the test have been through it once
      -- before the next audio tick compares against it.
      state.lastAudioReady = telemetryReady
    end

    if not transitionedMenuThisTick then
      maybeShowUnsupportedMspDialog()
      maybeShowMspLinkConfigDialog()
    end

    -- Intentionally no periodic MEM-triggered rebuild here.
    -- Rebuilding while navigating resets LVGL focus on some pages.
    -- MEM value updates on normal UI rebuild points (navigation/actions).
  end

  if state.shouldExit then
    if state.mspAttached and MspRuntime and type(MspRuntime.detach) == "function" then
      MspRuntime.detach("tool")
      state.mspAttached = false
    end
    -- An orderly exit is the one case where the tail is not lost, so take it. Hosted, the sink
    -- goes on writing for the host.
    local exitSink = (not state.hosted) and sink() or nil
    if exitSink and type(exitSink.shutdown) == "function" then
      pcall(exitSink.shutdown)
    end
    return 2
  end
  return 0
end

-- `requestRebuild` is the same schedule-and-repaint-later mechanism this file uses
-- internally, exposed so an embedding host can ask for a repaint after it has cleared the
-- LVGL tree itself. A host that clears the tree without it leaves the page blank, because
-- nothing in `run` notices that the objects it built are gone. The rebuild still happens at
-- the same point in `run` as every other one, so it cannot land in the middle of a build.
--
-- `requestClose` starts the same closing sequence the back key starts at the top of the menu,
-- for a host that has to end the tool on a condition of its own: the page's releases and the
-- queued writes still go out over the ticks that follow, and `run` returns 2 when it is done.
--
-- `releasePages` is the part of that sequence a host cannot do without when it ends the tool at
-- once, without the passes the sequence takes: every page's onClose, so a page cannot leave an
-- override switched on or an edit scope set behind it. The writes it queues are the host's MSP
-- runtime's to send.
local function requestClose()
  recoverRadioSaveEdit(false)
  if state.menu and not state.isClosing then
    state.isClosing = true
  end
end

return {
  init = M.init,
  run = M.run,
  useLvgl = true,
  requestRebuild = scheduleBuildUI,
  requestClose = requestClose,
  releasePages = releasePages,
  landingRefused = M.landingRefused
}
