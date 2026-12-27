local M = {}

local function loadModule(path, ...)
	local fullPath = _G.rfsuite.paths.core .. "/" .. path
	local chunk = loadScript(fullPath, "t")
	if type(chunk) ~= "function" then return nil end
	local ok, mod = pcall(chunk, ...)
	if not ok then return nil end
	return mod
end

local Controls = nil
local Common = nil
local ModelPageTarget = nil
local ALERT_KEYS = { "alert_type", "flighttime", "becalertvalue", "rxalertvalue" }
local t = nil

local ALERT_TYPE_MIN = 0
local ALERT_TYPE_MAX = 2
-- 0 is Off. A model file that has no flighttime yet reads as 0 here, because lib/audio.lua
-- reads a missing flighttime as 0 and announces nothing; showing a time instead would show a
-- callout the radio does not make, and saving the page untouched would switch one on.
local ALERT_TIMER_OFF = 0
local ALERT_TIMER_MIN = 0
local ALERT_TIMER_MAX = 3600
local ALERT_VOLT_MIN = 30
local ALERT_VOLT_MAX = 140

local function newRuntime()
	return {
		requestRebuild = nil,
		openHelp = nil,
		inlineHelpHandler = nil,
		lastSessionSignature = nil,
		-- The rows were read again and the page is not drawn with them yet.
		rebuildOwed = false,
		-- The rows changed here and not saved, by their key in ui.config.
		edited = {}
	}
end

local ui = {
	loaded = false,
	dirty = false,
	config = {
		alert_type = 0,
		flighttime = ALERT_TIMER_OFF,
		becalertvalue = 65,
		rxalertvalue = 75,
		-- Whether the rows were read from a model's settings, and the flight controller they are for.
		read = false,
		board = nil
	},
	runtime = newRuntime()
}

local function clampInt(value, minValue, maxValue, fallback)
	local n = tonumber(value)
	if n == nil then n = fallback end
	n = math.floor((n or fallback or minValue) + 0.5)
	if n < minValue then n = minValue end
	if n > maxValue then n = maxValue end
	return n
end

local function ensureRuntime()
	if type(ui.runtime) ~= "table" then
		ui.runtime = newRuntime()
	end
end

local function ensureDeps()
	if not Common then Common = loadModule("app/pages/settings/common.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not ModelPageTarget then ModelPageTarget = loadModule("lib/settings_core/model_page_target.lua") end
	if not t then t = Common and Common.pageT("setup_power_alerts") or nil end
end

-- The suite's logger as lib/log.lua publishes it: the page loads no copy of its own.
local function sharedLog()
	return _G.rfsuite and _G.rfsuite.Log
end

local function logDebug(message)
	local Log = sharedLog()
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.power.alerts", message, "debug")
	end
end

local function logInfo(message)
	local Log = sharedLog()
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.power.alerts", message, "info")
	end
end

local function logWarn(message)
	local Log = sharedLog()
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.power.alerts", message, "warn")
	end
end

local function pageText(i18n, key, fallback)
	if t then
		return t(i18n, key, fallback)
	end
	return fallback
end

local function getSession()
	local root = _G and _G.rfsuite
	return root and root.session or nil
end

-- nil until settings are there. Nothing is put in their place: it would be saved as that model's whole
-- file.
local function getBatteryPrefs(session)
	if type(session) ~= "table" then return nil end
	if type(session.modelPreferences) ~= "table" then return nil end
	if type(session.modelPreferences.battery) ~= "table" then return nil end
	return session.modelPreferences.battery
end

-- Whether the settings in the session stand for a file that could not be read (lib/model_preferences.lua).
-- The rows show them, because the announcements go by them; they are not saved over the file.
local function isUnread(session)
	local prefs = session and session.modelPreferences
	return type(prefs) == "table" and prefs.loadError ~= nil
end

local function buildSessionSignature()
	local session = getSession()
	local batteryPrefs = getBatteryPrefs(session)
	if not batteryPrefs then return "nil" end
	local parts = {
		tostring(batteryPrefs.alert_type or ""),
		tostring(batteryPrefs.flighttime or ""),
		tostring(batteryPrefs.becalertvalue or ""),
		tostring(batteryPrefs.rxalertvalue or ""),
		isUnread(session) and "unread" or ""
	}
	return table.concat(parts, "|")
end

local function changed(key)
	return ui.runtime.edited[key] or (ui.config.loaded and ui.config[key] ~= ui.config.loaded[key])
end

local function isEdited()
	if ui.dirty or next(ui.runtime.edited) ~= nil then return true end
	local rows, loaded = ui.config, ui.config.loaded
	return loaded ~= nil and (rows.alert_type ~= loaded.alert_type or rows.flighttime ~= loaded.flighttime
		or rows.becalertvalue ~= loaded.becalertvalue or rows.rxalertvalue ~= loaded.rxalertvalue)
end

local function markDirty(key)
	ui.runtime.edited[key] = true
	ui.dirty = true
end

local function getInlineHelpHandler()
	if ui.runtime.inlineHelpHandler then return ui.runtime.inlineHelpHandler end
	ui.runtime.inlineHelpHandler = function(helpText, helpTitle)
		if type(helpText) ~= "string" or helpText == "" then return end
		local openHelp = ui.runtime.openHelp
		if type(openHelp) == "function" then
			openHelp(helpText, helpTitle)
		end
	end
	return ui.runtime.inlineHelpHandler
end

local function connectedBoardId()
	local session = getSession()
	return Common.modelTarget(session)
end

-- Every row takes what is stored, or the default where nothing is, except one that was changed here and
-- is not saved yet. Built aside and put in place by one assignment: a call stopped on the way (the
-- widget's instruction limit) leaves the rows as they were.
local function loadFromSession(discard)
	local batteryPrefs = getBatteryPrefs(getSession())
	local edited = ui.runtime.edited
	local board = connectedBoardId()
	-- The board must be identified before the rows can belong to it.
	local cardEdit = board and ModelPageTarget and ModelPageTarget.capture(getSession(), ALERT_KEYS)
	local rows = { read = cardEdit ~= nil, board = board, cardEdit = cardEdit, loaded = {},
		link = ModelPageTarget and ModelPageTarget.link() }
	local function take(key, minValue, maxValue, fallback)
		rows.loaded[key] = clampInt(batteryPrefs and batteryPrefs[key], minValue, maxValue, fallback)
		rows[key] = not discard and changed(key) and ui.config[key] or rows.loaded[key]
	end

	take("alert_type", ALERT_TYPE_MIN, ALERT_TYPE_MAX, 0)
	take("flighttime", ALERT_TIMER_MIN, ALERT_TIMER_MAX, ALERT_TIMER_OFF)
	take("becalertvalue", ALERT_VOLT_MIN, ALERT_VOLT_MAX, 65)
	take("rxalertvalue", ALERT_VOLT_MIN, ALERT_VOLT_MAX, 75)
	ui.config = rows
	logDebug("rows: timer " .. tostring(ui.config.flighttime) .. " s"
		.. (edited.flighttime and " (changed, not saved)" or not rows.read and " (stored settings not read)"
			or batteryPrefs.flighttime == nil and " (none stored)" or "")
		.. ", alert type " .. tostring(ui.config.alert_type))
end

local function retireControls()
	ui.runtime.controls = {}
end

local function ensureLoaded()
	ensureRuntime()
	if ui.loaded then return end
	retireControls()
	ui.dirty = false
	ui.runtime.edited = {}
	loadFromSession(true)
	ui.runtime.lastSessionSignature = buildSessionSignature()
	ui.loaded = true
end

-- Brings the rows in line with what is stored for the connected flight controller. The page opens as
-- soon as the flight controller answers, and its id, which the stored settings hang on, can come
-- seconds later: until they were read once the rows show the defaults, and they take the stored values
-- when those come, except in a row changed meanwhile. Once read, the rows stay as they are while a
-- change waits to be saved, and while the link is away. Changes made for one flight controller are
-- dropped when another one answers.
local function followStored()
	if not getBatteryPrefs(getSession()) then return end
	local board = connectedBoardId()
	local signature = buildSessionSignature()
	local link = ui.config.board == nil and ModelPageTarget and ModelPageTarget.link()
	local otherBoard = board ~= nil and ui.config.board ~= nil and board ~= ui.config.board
		or ui.config.board == nil and link ~= nil and link ~= ui.config.link
	if otherBoard then
		-- Until the page is drawn again its controls are the ones of the flight controller before. The
		-- drawing is owed first, so that a call stopped after the mark cannot leave it standing.
		ui.runtime.editing = nil
		ui.runtime.rebuildOwed = true
		retireControls()
		ui.runtime.stale = (isEdited() or ui.runtime.stale == "dropped") and "dropped" or "shown"
	end
	if otherBoard and isEdited() then
		logWarn("another flight controller answered: the unsaved changes are dropped")
		-- First: where the rest is stopped and the one before is back, the rows are still read again.
		ui.runtime.lastSessionSignature = nil
		ui.runtime.edited = {}
		ui.dirty = false
	end
	if isEdited() and ui.config.read and not otherBoard then return end
	if not otherBoard and (board == nil or board == ui.config.board) and signature == ui.runtime.lastSessionSignature then return end
	ui.runtime.lastSessionSignature = nil
	ui.runtime.rebuildOwed = true
	loadFromSession(otherBoard)
	ui.runtime.lastSessionSignature = signature
end

local function getAlertTypeSetter()
	local runtime, controls = ui.runtime, ui.runtime.controls
	if controls.alertTypeSet then return controls.alertTypeSet end
	controls.alertTypeSet = function(value)
		if not ui.loaded or ui.runtime ~= runtime or runtime.controls ~= controls or runtime.stale then return end
		local nextValue = clampInt(value, ALERT_TYPE_MIN, ALERT_TYPE_MAX, 0)
		if ui.config.alert_type == nextValue then return end
		ui.config.alert_type = nextValue
		markDirty("alert_type")
	end
	return controls.alertTypeSet
end

-- A number row's `set` runs on every click while its editor is open, `edited` once it is closed. EdgeTX
-- calls that from 2.11.5 on; before it nothing would end the wait, so none is begun there.
local tellsEditClosed = nil
local function editing()
	if tellsEditClosed == nil then
		tellsEditClosed = false
		if type(getVersion) == "function" then
			local _, _, maj, minor, rev = getVersion()
			maj, minor, rev = tonumber(maj) or 0, tonumber(minor) or 0, tonumber(rev) or 0
			tellsEditClosed = maj > 2 or (maj == 2 and (minor > 11 or (minor == 11 and rev >= 5)))
		end
	end
	return tellsEditClosed or nil
end

local function getEditClosed()
	local runtime, controls = ui.runtime, ui.runtime.controls
	return function()
		if ui.runtime == runtime and runtime.controls == controls then runtime.editing = nil end
	end
end

local function getFlightTimeSetter()
	local runtime, controls = ui.runtime, ui.runtime.controls
	if controls.flightTimeSet then return controls.flightTimeSet end
	controls.flightTimeSet = function(value)
		if not ui.loaded or ui.runtime ~= runtime or runtime.controls ~= controls or runtime.stale then return end
		local nextValue = clampInt(value, ALERT_TIMER_MIN, ALERT_TIMER_MAX, ALERT_TIMER_OFF)
		if ui.config.flighttime == nextValue then return end
		ui.config.flighttime = nextValue
		markDirty("flighttime")
		ui.runtime.editing = editing()
	end
	return controls.flightTimeSet
end

local function getBecAlertSetter()
	local runtime, controls = ui.runtime, ui.runtime.controls
	if controls.becAlertSet then return controls.becAlertSet end
	controls.becAlertSet = function(value)
		if not ui.loaded or ui.runtime ~= runtime or runtime.controls ~= controls or runtime.stale then return end
		local nextValue = clampInt(value, ALERT_VOLT_MIN, ALERT_VOLT_MAX, 65)
		if ui.config.becalertvalue == nextValue then return end
		ui.config.becalertvalue = nextValue
		markDirty("becalertvalue")
		ui.runtime.editing = editing()
	end
	return controls.becAlertSet
end

local function getRxAlertSetter()
	local runtime, controls = ui.runtime, ui.runtime.controls
	if controls.rxAlertSet then return controls.rxAlertSet end
	controls.rxAlertSet = function(value)
		if not ui.loaded or ui.runtime ~= runtime or runtime.controls ~= controls or runtime.stale then return end
		local nextValue = clampInt(value, ALERT_VOLT_MIN, ALERT_VOLT_MAX, 75)
		if ui.config.rxalertvalue == nextValue then return end
		ui.config.rxalertvalue = nextValue
		markDirty("rxalertvalue")
		ui.runtime.editing = editing()
	end
	return controls.rxAlertSet
end

local function isBecAlertEnabled()
	return ui.config.alert_type == 1
end

local function isRxAlertEnabled()
	return ui.config.alert_type == 2
end

local function buildAlertTypeOptions(i18n)
	return {
		{ value = 0, label = pageText(i18n, "value_alert_off", "OFF") },
		{ value = 1, label = pageText(i18n, "value_alert_bec", "BEC") },
		{ value = 2, label = pageText(i18n, "value_alert_rxbatt", "RX BATT") }
	}
end

local function formatSeconds(totalSeconds)
	local seconds = clampInt(totalSeconds, ALERT_TIMER_MIN, ALERT_TIMER_MAX, 0)
	local mm = math.floor(seconds / 60)
	local ss = seconds % 60
	if ss < 10 then
		return tostring(mm) .. ":0" .. tostring(ss)
	end
	return tostring(mm) .. ":" .. tostring(ss)
end

-- What the Timer row shows at 0, translated at build; the row's display function is one for the
-- module rather than a new closure per build.
local timerOffText = "OFF"
local function formatTimer(seconds)
	if (tonumber(seconds) or 0) <= ALERT_TIMER_OFF then return timerOffText end
	return formatSeconds(seconds)
end

local function formatDeciVolts(value)
	local deci = clampInt(value, ALERT_VOLT_MIN, ALERT_VOLT_MAX, ALERT_VOLT_MIN)
	return string.format("%.1fV", deci / 10)
end

function M.getHeaderActions()
	ensureDeps()
	return {
		save = true,
		reload = true,
		help = true,
		menu = true
	}
end


function M.onReload()
	ensureDeps()
	ui.loaded = false
	ensureLoaded()
	return false
end

-- Asked by the host before a Save: would it write the connected model's own file?
function M.savesModelFile()
	return ui.loaded and isEdited()
end

function M.onSave()
	ensureDeps()
	ensureLoaded()

	local session = getSession()
	followStored()
	local id, _, reason = Common.modelTarget(session)
	local batteryPrefs = getBatteryPrefs(session)
	if not id or not batteryPrefs or reason then
		return false, reason or "unread", "model"
	end
	if ui.runtime.stale == "dropped" then
		-- The changes were made for another flight controller and are gone: nothing of them is saved.
		return false, "model_changed", "model"
	end

	local ModelPageChanges = loadModule("lib/settings_core/model_page_changes.lua", ModelPageTarget)
	if not ModelPageChanges then
		return false, "unavailable", "model"
	end
	local changes = {}
	for _, key in ipairs(ALERT_KEYS) do
		if changed(key) and ui.config[key] ~= ui.config.loaded[key] then
			changes[#changes + 1] = { key = key, op = "set", value = ui.config[key] }
		end
	end
	local okPrefs, errPrefs = ModelPageChanges.save(session, ui.config.cardEdit, changes)
	if not okPrefs then
		logWarn("save failed: " .. tostring(errPrefs))
		return false, errPrefs, "model"
	end
	ui.runtime.rebuildOwed = true
	loadFromSession(true)
	ui.runtime.edited = {}
	ui.dirty = false
	ui.runtime.lastSessionSignature = buildSessionSignature()

	logInfo("saved: timer " .. tostring(ui.config.flighttime) .. " s, alert type " .. tostring(ui.config.alert_type))
	return true, "saved"
end

function M.wakeup(ctx)
	ensureDeps()
	ensureLoaded()
	if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
		ui.runtime.requestRebuild = ctx.requestRebuild
	end
	followStored()
	-- Not while a number is being turned: the rebuild would close its editor, and the next clicks would
	-- move the focus instead.
	if ui.runtime.rebuildOwed and not ui.runtime.editing and type(ui.runtime.requestRebuild) == "function" then
		ui.runtime.requestRebuild()
		ui.runtime.rebuildOwed = false
	end
end

function M.build(ctx)
	ensureDeps()
	ensureLoaded()
	ui.runtime.requestRebuild = ctx and ctx.requestRebuild or nil
	ui.runtime.openHelp = ctx and ctx.openHelp or nil
	ui.runtime.editing = nil
	ui.runtime.stale = nil

	local editClosed = getEditClosed()
	local children = ctx.children
	local x = ctx.x
	local y = ctx.y
	local w = ctx.w
	local i18n = ctx.i18n

	timerOffText = pageText(i18n, "value_alert_off", "OFF")

	local cursorY = y
	Controls.appendStaticSectionHeader(children, x, cursorY, w, pageText(i18n, "section_alerts", "Alerts"))
	cursorY = cursorY + Controls.STATIC_SECTION_H

	cursorY = cursorY + Controls.appendNumberField(
		children, x, cursorY, w,
		pageText(i18n, "timer", "Timer"), {
			min = ALERT_TIMER_MIN,
			max = ALERT_TIMER_MAX,
			get = function() return ui.config.flighttime end,
			set = getFlightTimeSetter(),
			edited = editClosed,
			display = formatTimer,
			helpText = pageText(i18n, "help_timer"),
			helpTitle = pageText(i18n, "timer", "Timer"),
			onHelp = getInlineHelpHandler()
		}
	)

	cursorY = cursorY + Controls.appendComboSelect(
		children, x, cursorY, w,
		pageText(i18n, "alert_type", "Alert Type"),
		buildAlertTypeOptions(i18n),
		ui.config.alert_type,
		getAlertTypeSetter(),
		{
			helpText = pageText(i18n, "help_alert_type"),
			helpTitle = pageText(i18n, "alert_type", "Alert Type"),
			onHelp = getInlineHelpHandler()
		}
	)

	cursorY = cursorY + Controls.appendNumberField(
		children, x, cursorY, w,
		pageText(i18n, "bec_voltage_alert", "BEC Voltage Alert"), {
			min = ALERT_VOLT_MIN,
			max = ALERT_VOLT_MAX,
			enabled = isBecAlertEnabled,
			get = function() return ui.config.becalertvalue end,
			set = getBecAlertSetter(),
			edited = editClosed,
			display = formatDeciVolts,
			helpText = pageText(i18n, "help_bec_voltage_alert"),
			helpTitle = pageText(i18n, "bec_voltage_alert", "BEC Voltage Alert"),
			onHelp = getInlineHelpHandler()
		}
	)

	Controls.appendNumberField(
		children, x, cursorY, w,
		pageText(i18n, "rx_voltage_alert", "RX Voltage Alert"), {
			min = ALERT_VOLT_MIN,
			max = ALERT_VOLT_MAX,
			enabled = isRxAlertEnabled,
			get = function() return ui.config.rxalertvalue end,
			set = getRxAlertSetter(),
			edited = editClosed,
			display = formatDeciVolts,
			helpText = pageText(i18n, "help_rx_voltage_alert"),
			helpTitle = pageText(i18n, "rx_voltage_alert", "RX Voltage Alert"),
			onHelp = getInlineHelpHandler()
		}
	)
end

function M.onClose()
	-- First: where the rest is stopped, the next visit still reads again and drops what was changed here.
	ui.loaded = false
	if Common and Common.resetPageState then
		Common.resetPageState(ui)
	else
		ui.loaded = false
		ui.dirty = false
	end
	Controls = nil
	Common = nil
	ModelPageTarget = nil
	t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.loaded and isEdited() or false
end

return M
