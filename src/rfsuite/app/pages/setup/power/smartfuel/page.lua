local M = {}

local function loadModule(path)
	local fullPath = _G.rfsuite.paths.core .. "/" .. path
	local chunk = loadScript(fullPath, "t")
	if type(chunk) ~= "function" then return nil end
	local ok, mod = pcall(chunk)
	if not ok then return nil end
	return mod
end

local Controls = nil
local Common = nil
local PowerModelPreferences = nil
local MspRuntime = nil
local SmartfuelApi = nil
local SavePipeline = nil
local Log = nil
local LoadingOverlay = nil
local t = nil
local PowerFields = nil

local function newRuntime()
	return {
		firmwareModeSet = nil,
		voltageSet = nil,
		chargeSet = nil,
		sagSet = nil,
		inlineHelpHandler = nil,
		openHelp = nil,
		readPending = false,
		requestRebuild = nil,
		lastSessionSignature = nil
	}
end

local ui = {
	loaded = false,
	dirty = false,
	cardDirty = false,
	config = {
		local_source = 0,
		firmware_mode = 0,
		voltage_drop_rate = 10,
		charge_drop_rate = 50,
		sag_gain = 40
	},
	runtime = newRuntime(),
	loading = false,
	progress = 0
}

local function ensureRuntime()
	if type(ui.runtime) ~= "table" then
		ui.runtime = newRuntime()
	end
end

local function getSession()
	local root = _G and _G.rfsuite
	return root and root.session or nil
end

local function clampInt(value, minValue, maxValue, fallback)
	local n = tonumber(value)
	if n == nil then n = fallback end
	n = math.floor((n or fallback or minValue) + 0.5)
	if n < minValue then n = minValue end
	if n > maxValue then n = maxValue end
	return n
end

local function ensureDeps()
	if not PowerFields then PowerFields = loadModule("lib/power_fields.lua") end
	if not Common then Common = loadModule("app/pages/settings/common.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not PowerModelPreferences then PowerModelPreferences = loadModule("app/pages/setup/power/model_preferences.lua") end
	if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
	if not SmartfuelApi then SmartfuelApi = loadModule("tasks/msp/api/smartfuel_config.lua") end
	if not Log then Log = loadModule("lib/log.lua") end
	if not LoadingOverlay then LoadingOverlay = loadModule("ui/loading_overlay.lua") end
	if not t then t = Common and Common.pageT("setup_power_smartfuel") or nil end
end

local function logDebug(message)
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.smartfuel.page", tostring(message), "debug")
	end
end

local function logWarn(message)
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.smartfuel.page", tostring(message), "warn")
	end
end

local function logTrace(message)
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.smartfuel.page", tostring(message), "trace")
	end
end

local function pageText(i18n, key, fallback)
	if t then
		return t(i18n, key, fallback)
	end
	return fallback
end

-- The reason after a failed write of the model's file, in words (settings/common.lua). The page
-- also runs without common.lua when that does not load, and the store's own answer stands in then.
local function modelSaveReason(i18n, err)
	if Common and Common.saveFailureReason then return Common.saveFailureReason(i18n, err, true) end
	return tostring(err or "io")
end

local function markDirty()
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

local function getBatteryPrefs(session)
	if type(session) ~= "table" then return nil end
	-- Nothing is put in their place: an empty table would be saved as that model's whole file.
	if type(session.modelPreferences) ~= "table" or session.modelPreferences.loadError ~= nil then return nil end
	if type(session.modelPreferences.battery) ~= "table" then return nil end
	return session.modelPreferences.battery
end

-- The session's record, or the last one this visit has seen there while the session has none: the
-- connect task clears it as its own read starts (tasks/events/common/smartfuel_config.lua), and the
-- fields are loaded again on every pass, so they would fall back to mode 0 (off) and be saved so.
local function getSmartfuelConfig(session)
	local record = type(session) == "table" and session.smartfuel_config or nil
	local runtime = ui.runtime
	if not runtime then return record end
	if record then runtime.record = record end
	return runtime.record
end

local function loadFromSession()
	local session = getSession()
	local batteryPrefs = getBatteryPrefs(session)
	local cfg = getSmartfuelConfig(session)

	ui.config.local_source = clampInt((batteryPrefs and batteryPrefs.smartfuel_source) or (batteryPrefs and batteryPrefs.calc_local), 0, 2, 0)
	ui.config.firmware_mode = clampInt(cfg and cfg.smartfuel_mode, 0, 3, 0)

	local voltageDrop = (cfg and cfg.voltage_drop_rate) or (batteryPrefs and batteryPrefs.voltage_drop_rate)
	local chargeDrop = (cfg and cfg.charge_drop_rate) or (batteryPrefs and batteryPrefs.charge_drop_rate)
	local sagGain = (cfg and cfg.sag_gain) or (batteryPrefs and batteryPrefs.sag_gain)
	ui.config.voltage_drop_rate = clampInt(voltageDrop, 0, 250, 10)
	ui.config.charge_drop_rate = clampInt(chargeDrop, 0, 250, 50)
	ui.config.sag_gain = clampInt(sagGain, 0, 100, 40)
end

local function buildSessionSignature()
	local session = getSession()
	local batteryPrefs = getBatteryPrefs(session)
	local cfg = getSmartfuelConfig(session)
	local apiVersion = session and session.apiVersion or ""
	return table.concat({
		tostring(apiVersion or ""),
		tostring(cfg and cfg.smartfuel_mode or ""),
		tostring(cfg and cfg.voltage_drop_rate or ""),
		tostring(cfg and cfg.charge_drop_rate or ""),
		tostring(cfg and cfg.sag_gain or ""),
		tostring(batteryPrefs and batteryPrefs.smartfuel_source or batteryPrefs and batteryPrefs.calc_local or ""),
		tostring(batteryPrefs and batteryPrefs.voltage_drop_rate or ""),
		tostring(batteryPrefs and batteryPrefs.charge_drop_rate or ""),
		tostring(batteryPrefs and batteryPrefs.sag_gain or "")
	}, "|")
end

local function queueSmartfuelRead()
	ensureRuntime()
	if ui.runtime.readPending then
		logDebug("read skipped: pending")
		return false, "read_pending"
	end
	ui.runtime.readComplete = false
	if not SmartfuelApi or not MspRuntime or type(MspRuntime.getState) ~= "function" then
		logWarn("read skipped: msp runtime/api unavailable")
		return false, "msp_runtime_unavailable"
	end

	local session = getSession()
	local mspState = MspRuntime.getState()
	local queue = mspState and mspState.queue
	if not queue or type(queue.add) ~= "function" then
		logWarn("read skipped: msp queue unavailable")
		return false, "msp_queue_unavailable"
	end

	ui.runtime.readPending = true
	ui.loading = true
	ui.progress = 0
	local api = SmartfuelApi
	logDebug("read enqueue cmd=" .. tostring(api.command) .. " apiVersion=" .. tostring(session and session.apiVersion))
	queue:add({
		command = api.command,
		simulatorResponse = api.simulatorResponse,
		timeout = 5.0,
		processReply = function(_, buf)
			logDebug("read reply cmd=" .. tostring(api.command) .. " bytes=" .. tostring(type(buf) == "table" and #buf or 0))
			ui.runtime.readPending = false
			ui.loading = false
			ui.progress = 1
			local parsed = nil
			if type(session) == "table" then
				parsed = api.parse and api.parse(buf) or nil
				if type(parsed) == "table" then
					ui.runtime.record = parsed
					session.smartfuel_config = parsed
					if type(session.battery_config) == "table" then
						session.battery_config.smartfuelRemoteSource = tonumber(session.smartfuel_config.smartfuel_mode) or 0
					end
				end
			end
			if not ui.dirty then
				loadFromSession()
			end
			-- Only a reply the page has taken over counts: with an edit pending, what it shows is not it.
			ui.runtime.readComplete = type(parsed) == "table" and not ui.dirty
			if type(ui.runtime.requestRebuild) == "function" then
				ui.runtime.requestRebuild()
			end
		end,
		errorHandler = function()
			logWarn("read error cmd=" .. tostring(api.command))
			ui.runtime.readPending = false
			ui.loading = false
			ui.progress = 1
		end
	})

	return true, nil
end

local function ensureLoaded()
	ensureRuntime()
	if ui.loaded then return end
	loadFromSession()
	ui.runtime.lastSessionSignature = buildSessionSignature()
	ui.loaded = true
	ui.dirty = false
	ui.cardDirty = false
	queueSmartfuelRead()
end

local function saveModelPreferences(session, prefs)
	if not PowerModelPreferences or type(PowerModelPreferences.save) ~= "function" then
		return false, "unavailable"
	end
	return PowerModelPreferences.save(session, prefs)
end

local function queueSmartfuelWrite()
	if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
	if not SavePipeline or not SmartfuelApi then
		return false, "msp_runtime_unavailable"
	end

	local api = SmartfuelApi
	local saved = {
		smartfuel_mode = ui.config.firmware_mode,
		voltage_drop_rate = ui.config.voltage_drop_rate,
		charge_drop_rate = ui.config.charge_drop_rate,
		sag_gain = ui.config.sag_gain
	}
	local steps = {
		{
			label = "MSP_SET_SMARTFUEL_CONFIG",
			command = api.writeCommand,
			payload = api.buildWritePayload(saved)
		}
	}

	return SavePipeline.start({
		pageId = "setup_power_smartfuel",
		steps = steps,
		reboot = false,
		onSaved = function()
			-- Only now: the session and the record the page keeps hold what the flight controller has.
			local session = getSession()
			if session then
				session.smartfuel_config = saved
				if type(session.battery_config) == "table" then
					session.battery_config.smartfuelRemoteSource = saved.smartfuel_mode
				end
			end
			if not ui.runtime then return end
			ui.dirty = false
			ui.runtime.lastSessionSignature = buildSessionSignature()
		end,
		onDone = function(result)
			if not ui.runtime then return end
			if result.saved then queueSmartfuelRead() end
			if type(ui.runtime.requestRebuild) == "function" then
				ui.runtime.requestRebuild()
			end
		end
	})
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

-- The write sends all four values, so it waits for this visit's read: without it the page holds
-- mode 0 (off) and its own defaults.
function M.canSave()
	return ui.runtime ~= nil and ui.runtime.readComplete == true and not ui.runtime.readPending
end

function M.onSave(ctx)
	ensureDeps()
	ensureLoaded()
	if not M.canSave() then return false, "loaded_data_missing" end
	if not SavePipeline then SavePipeline = loadModule("tasks/msp/save_pipeline.lua") end
	if SavePipeline and SavePipeline.isActive() then return false end

	-- Nothing goes out while the model's settings are not read: its part of this Save could not be stored, and the
	-- pipeline's own notice would then say "saved" over the one that says so. Both parts go together once it is read.
	local current = getSession()
	local held = type(current) == "table" and current.modelPreferences or nil
	-- The id as the save takes it: the session's, else the MSP runtime's, which a reconnect publishes a moment later.
	-- resolveMcuId also writes that id into the session, as the save below would.
	local id = type(current) == "table" and (current.mcu_id or (PowerModelPreferences and PowerModelPreferences.resolveMcuId(current)))
	if id ~= nil and (type(held) ~= "table" or held.loadError ~= nil) then
		if ctx and type(ctx.reportSave) == "function" then
			ctx.reportSave({
				title = pageText(ctx.i18n, "save_error_title", "Error"),
				message = pageText(ctx.i18n, "save_refused", "Nothing on this page was saved") .. ": " .. modelSaveReason(ctx.i18n, "unread")
			})
		end
		return false
	end

	local session = getSession()
	if type(session) ~= "table" then return false end
	local cardSaved = false
	local cardWarning = nil
	logTrace("save: card part " .. (ui.cardDirty and "changed" or "unchanged"))
	if ui.cardDirty then
		local settings = {}
		for key, value in pairs(getBatteryPrefs(session) or {}) do settings[key] = value end
		settings.voltage_drop_rate = ui.config.voltage_drop_rate
		settings.charge_drop_rate = ui.config.charge_drop_rate
		settings.sag_gain = ui.config.sag_gain
		local prefs = nil
		if type(held) == "table" then
			prefs = {}
			for key, value in pairs(held) do prefs[key] = value end
			prefs.battery = settings
		end
		local okPrefs, errPrefs = saveModelPreferences(session, prefs)
		if okPrefs then
			session.modelPreferences.battery = settings
			ui.cardDirty = false
			cardSaved = true
			logDebug("card settings saved")
		else
			logWarn("card settings save failed: " .. tostring(errPrefs))
			if errPrefs == "missing_mcu_id" then
				logDebug("card settings skipped: missing MCU id")
				cardWarning = pageText(ctx and ctx.i18n, "model_prefs_failed_message", "Model settings not saved")
					.. ": " .. modelSaveReason(ctx and ctx.i18n, errPrefs)
			else
				if ctx and type(ctx.reportSave) == "function" then
					ctx.reportSave({
						title = pageText(ctx.i18n, "save_error_title", "Error"),
						message = pageText(ctx.i18n, "card_save_failed", "Nothing was sent to the flight controller")
							.. ": " .. modelSaveReason(ctx.i18n, errPrefs)
					})
				end
				return false
			end
		end
	else
		logDebug("card settings unchanged; skipped")
	end

	if session.smartfuel_config == nil then
		logDebug("session record cleared by a read under way; saving from the one read before")
	end
	local ok, err = queueSmartfuelWrite()

	-- Force smart calculator to pick up new config immediately.
	if _G and _G.rfsuite and _G.rfsuite.tasks and _G.rfsuite.tasks.events then
		local bg = _G.rfsuite.tasks.events.telemetry_bg
		if type(bg) == "table" and type(bg.reset) == "function" then
			pcall(bg.reset)
		end
	end

	if cardWarning then
		if not ok then
			err = tostring(err or "MSP write failed") .. "\n" .. cardWarning
		elseif ctx and type(ctx.reportSave) == "function" then
			ctx.reportSave({
				title = pageText(ctx.i18n, "warning_title", "Warning"),
				message = cardWarning
			})
		end
	end
	if not ok then
		if ctx and type(ctx.reportSave) == "function" then
			ctx.reportSave({
				title = pageText(ctx and ctx.i18n, "save_error_title", "Error"),
				message = cardSaved
					and pageText(ctx.i18n, "card_saved_fc_not", "The model's SD-card settings were saved; the flight controller's were not")
					or tostring(err or "MSP write failed")
			})
		end
		return false
	end
	return true
end

function M.wakeup(ctx)
	ensureDeps()
	ensureLoaded()
	if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
		ui.runtime.requestRebuild = ctx.requestRebuild
	end

	if ui.dirty then return end

	loadFromSession()

	local signature = buildSessionSignature()
	if signature ~= ui.runtime.lastSessionSignature then
		ui.runtime.lastSessionSignature = signature
		if type(ui.runtime.requestRebuild) == "function" then
			ui.runtime.requestRebuild()
		end
	end
end

local function getFirmwareModeSetter()
	if ui.runtime.firmwareModeSet then return ui.runtime.firmwareModeSet end
	ui.runtime.firmwareModeSet = function(value)
		local nextValue = clampInt(value, 0, 3, 0)
		if ui.config.firmware_mode == nextValue then return end
		ui.config.firmware_mode = nextValue
		markDirty()
	end
	return ui.runtime.firmwareModeSet
end

local function getVoltageSetter()
	if ui.runtime.voltageSet then return ui.runtime.voltageSet end
	ui.runtime.voltageSet = function(value)
		local nextValue = clampInt(value, 0, 250, 10)
		if ui.config.voltage_drop_rate == nextValue then return end
		ui.config.voltage_drop_rate = nextValue
		ui.cardDirty = true
		markDirty()
	end
	return ui.runtime.voltageSet
end

local function getChargeSetter()
	if ui.runtime.chargeSet then return ui.runtime.chargeSet end
	ui.runtime.chargeSet = function(value)
		local nextValue = clampInt(value, 0, 250, 50)
		if ui.config.charge_drop_rate == nextValue then return end
		ui.config.charge_drop_rate = nextValue
		ui.cardDirty = true
		markDirty()
	end
	return ui.runtime.chargeSet
end

local function getSagSetter()
	if ui.runtime.sagSet then return ui.runtime.sagSet end
	ui.runtime.sagSet = function(value)
		local nextValue = clampInt(value, 0, 100, 40)
		if ui.config.sag_gain == nextValue then return end
		ui.config.sag_gain = nextValue
		ui.cardDirty = true
		markDirty()
	end
	return ui.runtime.sagSet
end

-- The three values tune the voltage track of the estimate, so they are offered where it has one:
-- the board's own estimate with Firmware Source VOLTAGE (1) or COMBINED (3), and with it OFF (0)
-- the radio's, whose source is set under Power > Preferences (1 VOLTAGE, 2 COMBINED). The radio's
-- voltage estimate reads the same three values (tasks/events/telemetry_bg/smart.lua,
-- computeVoltageMode); its COMBINED source is offered under the same rule, for its voltage track.
local function isTuningEnabled()
	local mode = ui.config.firmware_mode
	if mode == 0 then
		return ui.config.local_source == 1 or ui.config.local_source == 2
	end
	return mode == 1 or mode == 3
end

function M.build(ctx)
	ensureDeps()
	ensureLoaded()
	ui.runtime.requestRebuild = ctx and ctx.requestRebuild or nil
	ui.runtime.openHelp = ctx and ctx.openHelp or nil

	local children = ctx.children
	local x = ctx.x
	local y = ctx.y
	local w = ctx.w
	local i18n = ctx.i18n
	local h = ctx.h or 200

	Controls.appendStaticSectionHeader(children, x, y, w, pageText(i18n, "section_mode", "SmartFuel Mode"))
	local cursorY = y + Controls.STATIC_SECTION_H

	cursorY = cursorY + Controls.appendComboSelect(
		children, x, cursorY, w,
		pageText(i18n, "firmware_mode", "Firmware Source"),
		PowerFields.modeOptions(i18n),
		ui.config.firmware_mode,
		getFirmwareModeSetter(),
		{
			helpText = pageText(i18n, "help_firmware_mode", "Choose whether firmware SmartFuel is disabled, voltage-estimated, current consumption based, or combined. Combined uses the more pessimistic of voltage and current consumption."),
			helpTitle = pageText(i18n, "firmware_mode", "Firmware Source"),
			onHelp = getInlineHelpHandler()
		}
	)

	cursorY = cursorY + 8
	Controls.appendStaticSectionHeader(children, x, cursorY, w, pageText(i18n, "section_tuning", "SmartFuel Tuning"))
	cursorY = cursorY + Controls.STATIC_SECTION_H

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "voltage_drop_rate", "Voltage drop rate"), {
			min = 0,
			max = 250,
			get = function() return ui.config.voltage_drop_rate end,
			set = getVoltageSetter(),
			enabled = isTuningEnabled,
			helpText = pageText(i18n, "help_voltage_drop_rate", "Limits how fast the voltage track may fall, per cell, so a brief sag under load does not pull SmartFuel down; in VOLTAGE and COMBINED. 0 = no limit."),
			helpTitle = pageText(i18n, "voltage_drop_rate", "Voltage drop rate"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return tostring(v) .. " mV/s" end
		})

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "charge_drop_rate", "Charge drop rate"), {
			min = 0,
			max = 250,
			get = function() return ui.config.charge_drop_rate end,
			set = getChargeSetter(),
			enabled = isTuningEnabled,
			helpText = pageText(i18n, "help_charge_drop_rate", "Limits how quickly the reported SmartFuel value may drop in voltage mode once the model has been armed."),
			helpTitle = pageText(i18n, "charge_drop_rate", "Charge drop rate"),
			onHelp = getInlineHelpHandler(),
			display = function(v)
				local value = (tonumber(v) or 0) / 100
				return string.format("%.2f %%/s", value)
			end
		})

	Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "sag_gain", "Sag gain"), {
			min = 0,
			max = 100,
			get = function() return ui.config.sag_gain end,
			set = getSagSetter(),
			enabled = isTuningEnabled,
			helpText = pageText(i18n, "help_sag_gain", "Strength of load-sag compensation in voltage mode. Higher values compensate more aggressively."),
			helpTitle = pageText(i18n, "sag_gain", "Sag gain"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return tostring(v) .. "%" end
		})

	if ui.loading then
		local title = pageText(i18n, "loading_title", "Loading")
		local message = pageText(i18n, "loading_message", "Reading SmartFuel config")
		if LoadingOverlay then
			LoadingOverlay.append(children, {
				x = x,
				y = y,
				w = w,
				h = h,
				title = title,
				message = message,
				progress = ui.progress
			})
		end
	end
end

function M.onClose()
	if Common and Common.resetPageState then
		Common.resetPageState(ui)
	else
		ui.loaded = false
		ui.dirty = false
	end
	ui.cardDirty = false
	ui.loading = false
	ui.progress = 0
	Controls = nil
	Common = nil
	PowerModelPreferences = nil
	MspRuntime = nil
	SmartfuelApi = nil
	SavePipeline = nil
	Log = nil
	LoadingOverlay = nil
	t = nil
	PowerFields = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.dirty == true
end

return M
