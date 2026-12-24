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
local Sensors = nil
local SmartFuelReserve = nil
local ApiVersion = nil
local t = nil
local PowerFields = nil

local PROFILE_MIN = 0
local PROFILE_MAX = 5
-- Capacity and cell-count limits come from lib/power_fields.lua, set in ensureDeps().
local CAPACITY_MIN, CAPACITY_MAX, CELL_COUNT_MIN, CELL_COUNT_MAX
local RESERVE_MIN = 0
local RESERVE_MAX = 60

-- The cell voltage range the board accepts, in 0.01 V: 1.00 to 5.00 V. A NiMH or LiFe pack sits
-- below a LiPo's 2.50 V, so the fields offer the whole range.
local CELL_VOLTAGE_MIN = 100
local CELL_VOLTAGE_MAX = 500

-- The settings firmware with per-profile battery cells keeps once per battery profile, with the
-- range the board accepts and the default. Every profile is written back on save, so a profile the
-- pilot does not touch keeps the board's own value.
local CELL_FIELDS = { "batteryCellCount", "vbatmincellvoltage", "vbatmaxcellvoltage", "vbatfullcellvoltage", "vbatwarningcellvoltage" }
local CELL_LIMITS = {
	-- batteryCellCount is added in ensureDeps(), from lib/power_fields.lua.
	vbatmincellvoltage = { CELL_VOLTAGE_MIN, CELL_VOLTAGE_MAX, 330 },
	vbatmaxcellvoltage = { CELL_VOLTAGE_MIN, CELL_VOLTAGE_MAX, 430 },
	vbatfullcellvoltage = { CELL_VOLTAGE_MIN, CELL_VOLTAGE_MAX, 410 },
	vbatwarningcellvoltage = { CELL_VOLTAGE_MIN, CELL_VOLTAGE_MAX, 350 }
}

local ui = {
	dirty = false,
	cardDirty = false,
	-- Tracks whether the pilot has actively changed the Consumption reserve field
	-- in this session. Only when true will onSave write consumptionWarningPercentage
	-- back to the flight controller, preventing silent overwrites of cbat_alert_percent.
	reserveDirty = false,
	-- Tracks whether the pilot has actively changed the Selected Battery combo in this
	-- session. Only when true does onSave send MSP_SET_BATTERY_PROFILE, so a page that has
	-- no source for the active profile never switches the profile the board is running.
	profileDirty = false,
	config = {
		selectedBatteryProfile = 0,
		capacities = { 0, 0, 0, 0, 0, 0 },
		vbatmaxcellvoltage = 430,
		vbatfullcellvoltage = 410,
		vbatwarningcellvoltage = 350,
		vbatmincellvoltage = 330,
		batteryCellCount = 0,
		-- One list of six per CELL_FIELDS entry where the board keeps them per profile, else nil
		-- and the five single values above apply to every profile.
		profileCells = nil,
		-- The profile the five rows show and edit where the board keeps them per profile. Its own
		-- choice, so editing another profile never switches the board to it; nil until the page
		-- has loaded, and then the active profile.
		editBatteryProfile = nil,
		consumption_warning_percentage = 35
	},
	runtime = {},
	loading = false,
	progress = 0
}

local function clampInt(value, minValue, maxValue, fallback)
	local n = tonumber(value)
	if n == nil then n = fallback end
	n = math.floor((n or fallback or minValue) + 0.5)
	if n < minValue then n = minValue end
	if n > maxValue then n = maxValue end
	return n
end

local function clampCellVoltage(value, fallback)
	return clampInt(value, CELL_VOLTAGE_MIN, CELL_VOLTAGE_MAX, fallback)
end

local function ensureDeps()
	if not PowerFields then
		PowerFields = loadModule("lib/power_fields.lua")
		CAPACITY_MIN, CAPACITY_MAX = PowerFields.capacity.min, PowerFields.capacity.max
		CELL_COUNT_MIN, CELL_COUNT_MAX = PowerFields.cellCount.min, PowerFields.cellCount.max
		CELL_LIMITS.batteryCellCount = { CELL_COUNT_MIN, CELL_COUNT_MAX, 0 }
	end
	if not Common then Common = loadModule("app/pages/settings/common.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not PowerCardPart then PowerCardPart = loadModule("app/pages/setup/power/card_part.lua") end
	if not MspRuntime then MspRuntime = (_G.rfsuite.require or loadModule)("tasks/msp/runtime.lua") end
	if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
	if not Sensors then Sensors = (_G.rfsuite.require or loadModule)("lib/sensors.lua") end
	if not SmartFuelReserve then SmartFuelReserve = (_G.rfsuite.require or loadModule)("lib/smartfuel_reserve.lua") end
	if not t then t = Common and Common.pageT("setup_power_battery") or nil end
	if type(ui.runtime) ~= "table" then ui.runtime = {} end
end

-- The shared logger, looked up when a line is written: the page logs only while saving, so opening it
-- loads nothing for this.
local function logLine(message, level)
	local Log = _G.rfsuite.require and _G.rfsuite.require("lib/log.lua")
	if Log and type(Log.emit) == "function" then
		pcall(Log.emit, "rfsuite.power.battery", tostring(message), level)
	end
end

local function logDebug(message) logLine(message, "debug") end

local function logWarn(message) logLine(message, "warn") end

local function logTrace(message) logLine(message, "trace") end

local function pageText(i18n, key, fallback)
	if t then
		return t(i18n, key, fallback)
	end
	return fallback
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

local function markDirty()
	ui.dirty = true
end

local function getSession()
	local root = _G and _G.rfsuite
	return root and root.session or nil
end

local function getBatteryPrefs(session)
	if type(session) ~= "table" then return nil end
	-- Nothing is put in their place: an empty table would be saved as that model's whole file.
	if type(session.modelPreferences) ~= "table" or session.modelPreferences.loadError ~= nil then return nil end
	if type(session.modelPreferences.battery) ~= "table" then return nil end
	return session.modelPreferences.battery
end

local function getActiveProfileFromSensor()
	if Sensors and type(Sensors.getValue) == "function" then
		-- The flight controller reports this sensor as index + 1, so a live reading is 1..6.
		-- A sensor the radio has stopped receiving reads 0 rather than nothing, and 0 is not a
		-- value the sensor can carry: it means the reading is gone, not that profile 1 is
		-- active. Anything outside 1..6 is therefore no answer at all.
		local raw = tonumber(Sensors.getValue("battery_profile"))
		if raw and raw >= 1 and raw <= 6 then
			return math.floor(raw) - 1
		end
	end
	return nil
end

-- Returns the active battery profile as a 0-based index, or nil where the page has no source
-- for it. Nil is a real answer here rather than a failure: BATTERY_PROFILE is a custom CRSF
-- sensor and does not exist on a native CRSF link, MSP_BATTERY_CONFIG carries no profile
-- field, and nothing in the suite issues MSP_BATTERY_PROFILE -- so on such a setup the page
-- genuinely cannot know which profile the board is running. clampInt cannot express that,
-- because it floors a nil input onto its fallback, so each source is tested before it is
-- clamped.
local function resolveProfile(session, batteryConfig)
	local sensorProfile = getActiveProfileFromSensor()
	if sensorProfile ~= nil then return sensorProfile end
	if session ~= nil and tonumber(session.activeBatteryType) ~= nil then
		return clampInt(session.activeBatteryType, PROFILE_MIN, PROFILE_MAX, PROFILE_MIN)
	end
	if batteryConfig ~= nil and tonumber(batteryConfig.batteryProfile) ~= nil then
		return clampInt(batteryConfig.batteryProfile, PROFILE_MIN, PROFILE_MAX, PROFILE_MIN)
	end
	return nil
end

-- What the page shows beside the record: the profile that is active, and the reserve of the model's own file.
local function shownWith(batteryConfig)
	local session = getSession()
	local prefs = getBatteryPrefs(session)
	return tostring(resolveProfile(session, batteryConfig)) .. "|" .. tostring(prefs and prefs.consumption_warning_percentage)
end

local function show(ui, batteryConfig)
	local session = getSession()
	local batteryPrefs = getBatteryPrefs(session)
	-- With no source the combo still shows the first profile, as it always has; what changed
	-- is that nothing is written to the board on the strength of that display.
	ui.config.selectedBatteryProfile = resolveProfile(session, batteryConfig) or PROFILE_MIN

	for i = 0, 5 do
		ui.config.capacities[i + 1] = clampInt(batteryConfig["batteryCapacity_" .. i], CAPACITY_MIN, CAPACITY_MAX, 0)
	end

	-- The board's own values, unclamped: Save sends them back as they were read unless the pilot
	-- edits one, and an edit is held to the board's range by its setter.
	ui.config.vbatmaxcellvoltage = tonumber(batteryConfig.vbatmaxcellvoltage) or 430
	ui.config.vbatfullcellvoltage = tonumber(batteryConfig.vbatfullcellvoltage) or 410
	ui.config.vbatwarningcellvoltage = tonumber(batteryConfig.vbatwarningcellvoltage) or 350
	ui.config.vbatmincellvoltage = tonumber(batteryConfig.vbatmincellvoltage) or 330
	ui.config.batteryCellCount = clampInt(batteryConfig.batteryCellCount, CELL_COUNT_MIN, CELL_COUNT_MAX, 0)

	-- Where the board keeps cell count and cell voltages per battery profile, the five fields show
	-- and edit the profile chosen in Edit Battery, which opens on the active profile.
	if ui.config.editBatteryProfile == nil then
		ui.config.editBatteryProfile = ui.config.selectedBatteryProfile
	end
	if batteryConfig.hasProfileCells == true then
		local cells = {}
		for f = 1, #CELL_FIELDS do
			-- Thirty values on the pass that builds the page, so the range check is inline: the
			-- parsed reply holds integers or nothing.
			local field = CELL_FIELDS[f]
			local limits = CELL_LIMITS[field]
			local lo, hi, default = limits[1], limits[2], limits[3]
			local prefix = field .. "_"
			local values = {}
			for i = 0, 5 do
				local v = batteryConfig[prefix .. i] or default
				if v < lo then v = lo elseif v > hi then v = hi end
				values[i + 1] = v
			end
			cells[field] = values
		end
		ui.config.profileCells = cells
	else
		ui.config.profileCells = nil
	end

	-- Resolve consumption reserve: SmartFuelReserve.pick prioritizes explicit per-model
	-- preference when set by the pilot, then falls through to the FC's cbat_alert_percent.
	-- Since defaultModelPreferences() no longer seeds 35, unedited models will pick the board value.
	local reserve = SmartFuelReserve and SmartFuelReserve.pick(session, batteryConfig)
	if reserve == nil then
		reserve = batteryConfig.consumptionWarningPercentage
		if reserve == nil then
			reserve = batteryPrefs and batteryPrefs.consumption_warning_percentage
		end
	end
	ui.config.consumption_warning_percentage = clampInt(reserve, RESERVE_MIN, RESERVE_MAX, 35)
	ui.runtime.shownWith = shownWith(batteryConfig)
end

-- What of the page's changes goes further than the battery's record.
local function forgetChanges()
	ui.reserveDirty, ui.profileDirty, ui.cardDirty, ui.cardEdit = false, false, false, nil
end

-- The flight controller applies the minimum and full cell voltage to its SmartFuel estimate only
-- when its SmartFuel configuration is written (smartFuelInit), not on MSP_SET_BATTERY_CONFIG.
-- So the page reads that configuration after its own load and sends it back unchanged with each
-- save, as Rotorflight Configurator's Power tab does. Optional: without the reply the save
-- proceeds without the extra write.
local function smartfuelSupported()
	local session = getSession()
	local rawApiVersion = session and session.apiVersion
	if not rawApiVersion or rawApiVersion == "" or tostring(rawApiVersion) == "0" then
		return true
	end
	if not ApiVersion then ApiVersion = (_G.rfsuite.require or loadModule)("lib/api_version.lua") end
	return ApiVersion ~= nil and ApiVersion.isAtLeast ~= nil and ApiVersion.isAtLeast(rawApiVersion, { 12, 0, 9 }) == true
end

-- The rest of the suite reads this record under both names, in flight as well.
local function keep(session, record)
	session.battery_config, session.batteryConfig = record, record
end

local RECORD = {
	key = "battery_config",
	pageId = "setup_power_battery",
	connectReads = true,
	shared = { "battery_config", "batteryConfig" },
	record = "battery_config",
	reads = {
		{ api = "battery_config", timeout = 5.0 },
		{ api = "smartfuel_config", optional = true, refused = "none", when = smartfuelSupported }
	},
	apply = function(ui, records, session)
		if ui.runtime.smartfuel ~= records.smartfuel_config then
			ui.runtime.smartfuel, ui.runtime.smartfuelBeside = records.smartfuel_config, session.smartfuel_config
		end
		keep(session, records.battery_config)
		return records.battery_config
	end,
	show = function(ui, record)
		show(ui, record)
		forgetChanges()
	end,
	-- The profile picked here is on the flight controller now. Sent with the next save as well, it would undo a switch made since.
	stored = forgetChanges
}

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

local function setProfile(value)
	local nextValue = clampInt(value, PROFILE_MIN, PROFILE_MAX, PROFILE_MIN)
	if ui.config.selectedBatteryProfile == nextValue then return end
	ui.config.selectedBatteryProfile = nextValue
	ui.profileDirty = true
	markDirty()
end

-- Choosing which profile to look at changes nothing on the board, so it does not mark the page
-- dirty and is not saved.
local function setEditProfile(value)
	ui.config.editBatteryProfile = clampInt(value, PROFILE_MIN, PROFILE_MAX, PROFILE_MIN)
end

-- Both are clamped where they are set, and the five rows ask on every refresh.
local function editSlot()
	return (ui.config.editBatteryProfile or ui.config.selectedBatteryProfile or PROFILE_MIN) + 1
end

-- The value a cell field shows: the edited profile's where the board keeps them per profile, the
-- single value otherwise.
local function cellValue(field)
	local cells = ui.config.profileCells
	if cells then return cells[field][editSlot()] end
	return ui.config[field]
end

-- A board with per-profile cells keeps every profile ordered min < max and
-- min <= warning <= full <= max, and a profile saved out of that order is changed by the board
-- itself while it stores it. So each voltage is held between its neighbours of the same profile,
-- and what is saved here is what the board keeps.
local function boundCellVoltage(field, value)
	if not ui.config.profileCells then return value end
	local minV = cellValue("vbatmincellvoltage")
	local warnV = cellValue("vbatwarningcellvoltage")
	local fullV = cellValue("vbatfullcellvoltage")
	local maxV = cellValue("vbatmaxcellvoltage")
	local lo, hi = CELL_VOLTAGE_MIN, CELL_VOLTAGE_MAX
	if field == "vbatmaxcellvoltage" then
		lo = math.max(fullV, minV + 1)
	elseif field == "vbatfullcellvoltage" then
		lo, hi = warnV, maxV
	elseif field == "vbatwarningcellvoltage" then
		lo, hi = minV, fullV
	elseif field == "vbatmincellvoltage" then
		hi = math.min(warnV, maxV - 1)
	end
	if hi < lo then hi = lo end
	if value < lo then value = lo end
	if value > hi then value = hi end
	return value
end

local function setCellValue(field, value)
	local cells = ui.config.profileCells
	if cells then
		local slot = editSlot()
		if cells[field][slot] == value then return end
		cells[field][slot] = value
	else
		if ui.config[field] == value then return end
		ui.config[field] = value
	end
	markDirty()
end

local function cellVoltageSetter(field, default)
	return setter(function(value) setCellValue(field, boundCellVoltage(field, clampCellVoltage(value, default))) end)
end

local function setReserve(value)
	local nextValue = clampInt(value, RESERVE_MIN, RESERVE_MAX, 35)
	if ui.config.consumption_warning_percentage == nextValue then return end
	if not ui.cardDirty or not ui.cardEdit then
		ui.cardEdit = PowerCardPart.captureCardEdit(getSession(), { "consumption_warning_percentage" })
		ui.cardUnread = ui.cardEdit == nil
	end
	ui.config.consumption_warning_percentage = nextValue
	ui.reserveDirty = true
	ui.cardDirty = true
	markDirty()
end

local function saveModelPreferences(session, values)
	if not PowerCardPart or type(PowerCardPart.saveCardChanges) ~= "function" then
		return false, "unavailable"
	end
	-- The model's file could not be read as the value was changed, and can be now.
	if ui.cardUnread and not ui.cardEdit then ui.cardEdit = PowerCardPart.captureCardEdit(session, { "consumption_warning_percentage" }) end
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
	if Reader.reload(ui, RECORD) then ui.config.editBatteryProfile = nil end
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

	local session, batteryConfig = getSession(), {}
	for key, value in pairs(ui.runtime.record) do batteryConfig[key] = value end

	local reserve = clampInt(ui.config.consumption_warning_percentage, RESERVE_MIN, RESERVE_MAX, 35)
	local cardSaved = false
	local cardSkipped = false
	logTrace("save: card part " .. (ui.cardDirty and "changed" or "unchanged") .. ", reserve to FC " .. tostring(ui.reserveDirty == true))
	if ui.cardDirty then
		local okPrefs, errPrefs = saveModelPreferences(session, { consumption_warning_percentage = reserve })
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

	local activeProfile = clampInt(ui.config.selectedBatteryProfile, PROFILE_MIN, PROFILE_MAX, PROFILE_MIN)
	-- True where the profile shown is one the page can stand behind: either the pilot picked it
	-- on this page, or a source answered for it. Otherwise it is the combo's fallback and says
	-- nothing about the board.
	local profileKnown = ui.profileDirty or resolveProfile(session, batteryConfig) ~= nil
	local activeCapacity = clampInt(ui.config.capacities[activeProfile + 1], CAPACITY_MIN, CAPACITY_MAX, 0)

	local profileCells = ui.config.profileCells
	if profileCells then
		for f = 1, #CELL_FIELDS do
			local field = CELL_FIELDS[f]
			for i = 0, 5 do
				batteryConfig[field .. "_" .. tostring(i)] = profileCells[field][i + 1]
			end
		end
	else
		batteryConfig.batteryCellCount = clampInt(ui.config.batteryCellCount, CELL_COUNT_MIN, CELL_COUNT_MAX, 0)
		batteryConfig.vbatmaxcellvoltage = ui.config.vbatmaxcellvoltage
		batteryConfig.vbatfullcellvoltage = ui.config.vbatfullcellvoltage
		batteryConfig.vbatwarningcellvoltage = ui.config.vbatwarningcellvoltage
		batteryConfig.vbatmincellvoltage = ui.config.vbatmincellvoltage
	end
	-- Fix for issue #52: only overwrite consumptionWarningPercentage in batteryConfig
	-- when the pilot explicitly edited the Consumption reserve spinner.
	-- If unedited, preserve the existing FC value.
	if ui.reserveDirty then batteryConfig.consumptionWarningPercentage = reserve end
	for i = 0, 5 do
		batteryConfig["batteryCapacity_" .. tostring(i)] = clampInt(ui.config.capacities[i + 1], CAPACITY_MIN, CAPACITY_MAX, 0)
	end
	-- All three of these name the active profile, so none may be set from the combo's fallback.
	-- batteryCapacity is the active profile's capacity: the read filled it from the board, and
	-- replacing it with the capacity of a guessed profile makes the session copy describe a
	-- profile the board is not running. It costs nothing on the wire either way, because
	-- MSP_SET_BATTERY_CONFIG writes its first field into the board's own active slot and the
	-- six capacities at the tail of the same payload then overwrite all of them.
	if profileKnown then
		batteryConfig.batteryProfile = activeProfile
		batteryConfig.batteryCapacity = activeCapacity
		-- The single fields describe the active profile, as the board reports them.
		if profileCells then
			for f = 1, #CELL_FIELDS do
				local field = CELL_FIELDS[f]
				batteryConfig[field] = profileCells[field][activeProfile + 1]
			end
		end
	end
	local steps = {}
	-- Only send the profile where the pilot selected one on this page. The combo's fallback
	-- must not switch the board's active profile on a setup with no BATTERY_PROFILE sensor.
	if ui.profileDirty then steps[1] = Reader.step(ui, RECORD, "battery_profile", { batteryProfile = activeProfile }) end
	-- The board stores the single fields into its active profile and then every profile from the
	-- per-profile blocks, so the blocks are what decides each profile's values.
	steps[#steps + 1] = Reader.step(ui, RECORD, "battery_config", batteryConfig)
	-- Not shown here, but written: one that the connect tasks have read since is newer than the page's own.
	local smartfuel, newer = ui.runtime.smartfuel, getSession().smartfuel_config
	if type(newer) == "table" and newer ~= ui.runtime.smartfuelBeside then smartfuel = newer end
	if type(smartfuel) == "table" then steps[#steps + 1] = Reader.step(ui, RECORD, "smartfuel_config", smartfuel) end
	local ok, err = Reader.save(ui, RECORD, { steps = steps, modelSettingsSaved = cardSaved or nil, modelSettingsMissingId = cardSkipped or nil,
		publish = function(session)
			if profileKnown then session.activeBatteryType = activeProfile end
			keep(session, batteryConfig)
		end })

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
	if visit.shownWith ~= shownWith(visit.record) then
		show(ui, visit.record)
		if visit.requestRebuild then visit.requestRebuild() end
	end
end

function M.getViewState(requestRebuild, i18n)
	ensureDeps()
	if not Reader then return "loading", 0 end
	return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading battery config"), pageText(i18n, "section_battery", "Battery"))
end

function M.build(ctx)
	ui.runtime.openHelp = ctx and ctx.openHelp or nil
	local children = ctx.children
	local x = ctx.x
	local y = ctx.y
	local w = ctx.w
	local h = ctx.h or 200
	local i18n = ctx.i18n

	local cursorY = y
	Controls.appendStaticSectionHeader(children, x, cursorY, w, pageText(i18n, "section_profiles", "Profiles"))
	cursorY = cursorY + Controls.STATIC_SECTION_H

	local profileOptions = {}
	for i = 1, 6 do
		profileOptions[i] = {
			value = i - 1,
			label = pageText(i18n, "battery_slot", "Battery") .. " " .. tostring(i)
		}
	end

	cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
		pageText(i18n, "selected", "Selected") .. " " .. pageText(i18n, "battery_slot", "Battery"),
		profileOptions,
		ui.config.selectedBatteryProfile,
		setter(setProfile), {
			helpText = pageText(i18n, "help_selected_battery"),
			helpTitle = pageText(i18n, "selected", "Selected") .. " " .. pageText(i18n, "battery_slot", "Battery"),
			onHelp = getInlineHelpHandler()
		})

	for i = 1, 6 do
		local label = pageText(i18n, "battery_slot", "Battery") .. " " .. tostring(i)
		cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
			label, {
				min = CAPACITY_MIN,
				max = CAPACITY_MAX,
				get = function() return ui.config.capacities[i] end,
				set = setter(function(value)
					local nextValue = clampInt(value, CAPACITY_MIN, CAPACITY_MAX, 0)
					if ui.config.capacities[i] == nextValue then return end
					ui.config.capacities[i] = nextValue
					markDirty()
				end),
				helpText = pageText(i18n, "help_capacity"),
				helpTitle = label,
				onHelp = getInlineHelpHandler(),
				display = PowerFields.capacityText
			})
	end

	cursorY = cursorY + 8
	Controls.appendStaticSectionHeader(children, x, cursorY, w, pageText(i18n, "section_battery", "Battery"))
	cursorY = cursorY + Controls.STATIC_SECTION_H

	-- Only where the board keeps the rows below per profile; elsewhere they apply to every profile
	-- and there is nothing to choose.
	if ui.config.profileCells then
		cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
			pageText(i18n, "edit_battery", "Edit Battery"),
			profileOptions,
			editSlot() - 1,
			setter(setEditProfile), {
				helpText = pageText(i18n, "help_edit_battery"),
				helpTitle = pageText(i18n, "edit_battery", "Edit Battery"),
				onHelp = getInlineHelpHandler()
			})
	end

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "max_cell_voltage", "Max cell voltage"), {
			min = CELL_VOLTAGE_MIN,
			max = CELL_VOLTAGE_MAX,
			get = function() return cellValue("vbatmaxcellvoltage") end,
			set = cellVoltageSetter("vbatmaxcellvoltage", 430),
			helpText = pageText(i18n, "help_max_cell_voltage"),
			helpTitle = pageText(i18n, "max_cell_voltage", "Max cell voltage"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return string.format("%.2f V", (tonumber(v) or 0) / 100) end
		})

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "full_cell_voltage", "Full cell voltage"), {
			min = CELL_VOLTAGE_MIN,
			max = CELL_VOLTAGE_MAX,
			get = function() return cellValue("vbatfullcellvoltage") end,
			set = cellVoltageSetter("vbatfullcellvoltage", 410),
			helpText = pageText(i18n, "help_full_cell_voltage"),
			helpTitle = pageText(i18n, "full_cell_voltage", "Full cell voltage"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return string.format("%.2f V", (tonumber(v) or 0) / 100) end
		})

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "warn_cell_voltage", "Warn cell voltage"), {
			min = CELL_VOLTAGE_MIN,
			max = CELL_VOLTAGE_MAX,
			get = function() return cellValue("vbatwarningcellvoltage") end,
			set = cellVoltageSetter("vbatwarningcellvoltage", 350),
			helpText = pageText(i18n, "help_warn_cell_voltage"),
			helpTitle = pageText(i18n, "warn_cell_voltage", "Warn cell voltage"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return string.format("%.2f V", (tonumber(v) or 0) / 100) end
		})

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "min_cell_voltage", "Min cell voltage"), {
			min = CELL_VOLTAGE_MIN,
			max = CELL_VOLTAGE_MAX,
			get = function() return cellValue("vbatmincellvoltage") end,
			set = cellVoltageSetter("vbatmincellvoltage", 330),
			helpText = pageText(i18n, "help_min_cell_voltage"),
			helpTitle = pageText(i18n, "min_cell_voltage", "Min cell voltage"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return string.format("%.2f V", (tonumber(v) or 0) / 100) end
		})

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "cell_count", "Cell count"), {
			min = CELL_COUNT_MIN,
			max = CELL_COUNT_MAX,
			get = function() return cellValue("batteryCellCount") end,
			set = setter(function(value) setCellValue("batteryCellCount", clampInt(value, CELL_COUNT_MIN, CELL_COUNT_MAX, 0)) end),
			helpText = pageText(i18n, "help_cell_count"),
			helpTitle = pageText(i18n, "cell_count", "Cell count"),
			onHelp = getInlineHelpHandler(),
			display = function(v) return tostring(v) end
		})

	cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
		pageText(i18n, "consumption_warning_percentage", "Consumption reserve"), {
			min = RESERVE_MIN,
			max = RESERVE_MAX,
			get = function() return ui.config.consumption_warning_percentage end,
			set = setter(setReserve),
			helpText = pageText(i18n, "help_consumption_warning_percentage"),
			helpTitle = pageText(i18n, "consumption_warning_percentage", "Consumption reserve"),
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
	forgetChanges()
	ui.config.editBatteryProfile = nil
	ui.loading = false
	ui.progress = 0
	Controls = nil
	Common = nil
	PowerCardPart = nil
	MspRuntime = nil
	Reader = nil
	Sensors = nil
	SmartFuelReserve = nil
	ApiVersion = nil
	PowerFields = nil
	t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.dirty == true
end

return M
