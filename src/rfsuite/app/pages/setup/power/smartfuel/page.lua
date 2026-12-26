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
local PowerCardPart = nil
local MspRuntime = nil
local Reader = nil
local Log = nil
local t = nil
local PowerFields = nil

local ui = {
	dirty = false,
	cardDirty = false,
	config = {
		local_source = 0,
		firmware_mode = 0,
		voltage_drop_rate = 10,
		charge_drop_rate = 50,
		sag_gain = 40
	},
	runtime = {},
	loading = false,
	progress = 0
}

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
	if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not PowerCardPart then PowerCardPart = loadModule("app/pages/setup/power/card_part.lua") end
	if not MspRuntime then MspRuntime = (_G.rfsuite.require or loadModule)("tasks/msp/runtime.lua") end
	if not Log then Log = loadModule("lib/log.lua") end
	if not t then t = Common and Common.pageT("setup_power_smartfuel") or nil end
	if type(ui.runtime) ~= "table" then ui.runtime = {} end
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

-- The model's own three values, which the page falls back to and shows the change of.
local function cardSignature()
	local prefs = getBatteryPrefs(getSession()) or {}
	return table.concat({ tostring(prefs.smartfuel_source or prefs.calc_local), tostring(prefs.voltage_drop_rate),
		tostring(prefs.charge_drop_rate), tostring(prefs.sag_gain) }, "|")
end

-- The estimate reads the mode beside the battery's record as well, in flight.
local function keep(session, record)
	session.smartfuel_config = record
	if type(session.battery_config) == "table" then session.battery_config.smartfuelRemoteSource = record.smartfuel_mode end
end

local RECORD = {
	key = "smartfuel_config",
	pageId = "setup_power_smartfuel",
	connectReads = true,
	reads = { { api = "smartfuel_config", timeout = 5.0 } },
	apply = function(_, records, session)
		keep(session, records.smartfuel_config)
		return records.smartfuel_config
	end,
	show = function(ui, record)
		local prefs = getBatteryPrefs(getSession())
		ui.config.local_source = clampInt(prefs and (prefs.smartfuel_source or prefs.calc_local), 0, 2, 0)
		ui.config.firmware_mode = clampInt(record.smartfuel_mode, 0, 3, 0)
		ui.config.voltage_drop_rate = clampInt(record.voltage_drop_rate, 0, 250, 10)
		ui.config.charge_drop_rate = clampInt(record.charge_drop_rate, 0, 250, 50)
		ui.config.sag_gain = clampInt(record.sag_gain, 0, 100, 40)
		ui.runtime.cardSignature = cardSignature()
	end
}

local CARD_KEYS = { "voltage_drop_rate", "charge_drop_rate", "sag_gain" }

local function saveModelPreferences(session, values)
	if not PowerCardPart or type(PowerCardPart.saveCardChanges) ~= "function" then
		return false, "unavailable"
	end
	-- The model's file could not be read as the value was changed, and can be now.
	if ui.cardUnread and not ui.cardEdit then ui.cardEdit = PowerCardPart.captureCardEdit(session, CARD_KEYS) end
	return PowerCardPart.saveCardChanges(session, ui.cardEdit, values)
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
	-- Only here: behind a save that could not store the model's half the page shows the flight controller's value, and still owes it.
	if Reader.reload(ui, RECORD) then ui.cardDirty, ui.cardEdit = false, nil end
	return true
end

function M.canSave()
	if not Reader then return false end
	return Reader.canSave(ui, RECORD)
end

-- Asked by the host before a Save: would it write the connected model's own file?
function M.savesModelFile()
	return ui.cardDirty == true
end

function M.onSave(ctx)
	local ready, why = M.canSave()
	if not ready then return false, why or "loaded_data_missing" end
	-- Asked before the model's file is written: the flight controller's half could not follow.
	if (_G.rfsuite.require or loadModule)("tasks/msp/save_pipeline.lua").isActive() then return false, "busy" end

	local session = getSession()
	if type(session) ~= "table" then return false end
	local cardSaved = false
	local cardSkipped = false
	logTrace("save: card part " .. (ui.cardDirty and "changed" or "unchanged"))
	if ui.cardDirty then
		local settings = {}
		settings.voltage_drop_rate = ui.config.voltage_drop_rate
		settings.charge_drop_rate = ui.config.charge_drop_rate
		settings.sag_gain = ui.config.sag_gain
		local okPrefs, errPrefs = saveModelPreferences(session, settings)
		if okPrefs then
			ui.cardDirty = false
			ui.cardEdit = nil
			cardSaved = true
			logDebug("card settings saved")
		else
			logWarn("card settings save failed: " .. tostring(errPrefs))
			if errPrefs == "missing_mcu_id" then
				logDebug("card settings skipped: missing MCU id")
				cardSkipped = true
			else
				return false, errPrefs, "model"
			end
		end
	else
		logDebug("card settings unchanged; skipped")
	end

	local saved = { smartfuel_mode = ui.config.firmware_mode, voltage_drop_rate = ui.config.voltage_drop_rate,
		charge_drop_rate = ui.config.charge_drop_rate, sag_gain = ui.config.sag_gain }
	local ok, err = Reader.save(ui, RECORD, { modelSettingsSaved = cardSaved or nil, modelSettingsMissingId = cardSkipped or nil,
		steps = { Reader.step(ui, RECORD, "smartfuel_config", saved) }, publish = function(session) keep(session, saved) end })

	-- Force smart calculator to pick up new config immediately.
	if _G and _G.rfsuite and _G.rfsuite.tasks and _G.rfsuite.tasks.events then
		local bg = _G.rfsuite.tasks.events.telemetry_bg
		if type(bg) == "table" and type(bg.reset) == "function" then
			pcall(bg.reset)
		end
	end

	if not ok then
		return false, err or "write_failed", nil, cardSaved and "model" or cardSkipped and "model_skipped" or nil
	end
	return true
end

function M.wakeup(ctx)
	ensureDeps()
	if not Reader then return end
	Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
	local visit = ui.runtime
	if ui.dirty or visit.readPending or not visit.readComplete then return end
	if visit.cardSignature ~= cardSignature() then
		RECORD.show(ui, visit.record)
		if visit.requestRebuild then visit.requestRebuild() end
	end
end

local function canEdit(visit, token)
	return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token) and PowerCardPart and PowerCardPart.editorAllowed(MspRuntime)
end

-- What a control changes, for the read it was drawn from: LVGL keeps controls beyond it.
local function setter(change)
	local visit, token = ui.runtime, ui.runtime.readToken
	return function(value)
		if canEdit(visit, token) then change(value) end
	end
end

local function setFirmwareMode(value)
	local nextValue = clampInt(value, 0, 3, 0)
	if ui.config.firmware_mode == nextValue then return end
	ui.config.firmware_mode = nextValue
	markDirty()
end

-- One of the three values the model's own file keeps as well.
local function cardSetter(field, maxValue, default)
	return setter(function(value)
		local nextValue = clampInt(value, 0, maxValue, default)
		if ui.config[field] == nextValue then return end
		if not ui.cardDirty or not ui.cardEdit then
			ui.cardEdit = PowerCardPart.captureCardEdit(getSession(), CARD_KEYS)
			ui.cardUnread = ui.cardEdit == nil
		end
		ui.config[field] = nextValue
		ui.cardDirty = true
		markDirty()
	end)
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

function M.getViewState(requestRebuild, i18n)
	ensureDeps()
	if not Reader then return "loading", 0 end
	return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading SmartFuel config"), pageText(i18n, "section_mode", "SmartFuel Mode"))
end

function M.build(ctx)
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
		setter(setFirmwareMode),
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
			set = cardSetter("voltage_drop_rate", 250, 10),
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
			set = cardSetter("charge_drop_rate", 250, 50),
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
			set = cardSetter("sag_gain", 100, 40),
			enabled = isTuningEnabled,
			helpText = pageText(i18n, "help_sag_gain", "Strength of load-sag compensation in voltage mode. Higher values compensate more aggressively."),
			helpTitle = pageText(i18n, "sag_gain", "Sag gain"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return tostring(v) .. "%" end
		})

end

function M.onClose()
	if Common and Common.resetPageState then
		Common.resetPageState(ui)
	else
		ui.dirty = false
	end
	ui.cardDirty = false
	ui.cardEdit = nil
	ui.loading = false
	ui.progress = 0
	Controls = nil
	Common = nil
	PowerCardPart = nil
	MspRuntime = nil
	Reader = nil
	Log = nil
	t = nil
	PowerFields = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.dirty == true
end

return M
