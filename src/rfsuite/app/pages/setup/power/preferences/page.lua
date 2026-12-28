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
local PREF_KEYS = { "smartfuel_model_type", "smartfuel_source", "calc_local", "smartfuel_publish",
	"esc_current_limit", "esc_current_limit_origin" }
local t = nil

local MODEL_TYPE_MIN = 0
local MODEL_TYPE_MAX = 2
local LOCAL_SOURCE_MIN = 0
local LOCAL_SOURCE_MAX = 2
-- Amps. Zero is not a limit but the absence of one, and it is the default: a controller that
-- reports its own limit fills this in without being asked, and a model whose controller does not
-- simply has no ESC load reading until somebody types the figure in.
local ESC_CURRENT_LIMIT_MIN = 0
-- Well above the largest limit any of the three reporting families can express, so that a value
-- a controller reported is never clamped on its way onto this row.
local ESC_CURRENT_LIMIT_MAX = 700

local function newRuntime()
	return {
		controls = {},
		requestRebuild = nil,
		openHelp = nil,
		inlineHelpHandler = nil,
		lastSessionSignature = nil
	}
end

local ui = {
	loaded = false,
	dirty = false,
	config = {
		smartfuel_model_type = 0,
		smartfuel_source = 0,
		esc_current_limit = 0,
		-- The values as the store had them when the page loaded, and where the limit came from. A save
		-- marks the limit as typed in by hand only where it differs from this one. An unchanged
		-- figure keeps the family that reported it.
		loaded = {},
		limitOrigin = nil,
		-- The model the values were read for (settings/common.lua, modelStoreKey); nil before one is known.
		readFor = nil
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
	if not t then t = Common and Common.pageT("setup_power_preferences") or nil end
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

local function getBatteryPrefs(session)
	if type(session) ~= "table" then return nil end
	-- Nothing is put in their place: an empty table would be saved as that model's whole file.
	if type(session.modelPreferences) ~= "table" or session.modelPreferences.loadError ~= nil then return nil end
	if type(session.modelPreferences.battery) ~= "table" then return nil end
	return session.modelPreferences.battery
end

local function modelStoreKey()
	return Common and Common.modelStoreKey() or nil
end

local function buildSessionSignature()
	local session = getSession()
	local batteryPrefs = getBatteryPrefs(session)
	if not batteryPrefs then return "nil" end
	return tostring(batteryPrefs.smartfuel_model_type or "") .. "|" .. tostring(batteryPrefs.smartfuel_source or batteryPrefs.calc_local or "")
		.. "|" .. tostring(batteryPrefs.smartfuel_publish ~= false)
		.. "|" .. tostring(batteryPrefs.esc_current_limit or "")
		.. "|" .. tostring(batteryPrefs.esc_current_limit_origin or "")
end

local function markDirty()
	ui.dirty = true
end

-- The values as well as the flag: a pass stopped between the two has changed a value and not set it.
local function isEdited()
	if ui.dirty then return true end
	for key, value in pairs(ui.config.loaded) do
		if ui.config[key] ~= value then return true end
	end
	return false
end

local function copyOfValues(rows)
	return {
		smartfuel_model_type = rows.smartfuel_model_type,
		smartfuel_source = rows.smartfuel_source,
		smartfuel_publish = rows.smartfuel_publish,
		esc_current_limit = rows.esc_current_limit
	}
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

local function loadFromSession()
	local key = modelStoreKey()
	local batteryPrefs = key and getBatteryPrefs(getSession())

	-- Built aside and put in place by one assignment: a pass stopped on the way leaves the page as it was.
	local rows = { readFor = key, cardEdit = key and ModelPageTarget and ModelPageTarget.capture(getSession(), PREF_KEYS) }
	rows.smartfuel_model_type = clampInt(batteryPrefs and batteryPrefs.smartfuel_model_type, MODEL_TYPE_MIN, MODEL_TYPE_MAX, 0)
	rows.smartfuel_source = clampInt((batteryPrefs and batteryPrefs.smartfuel_source) or (batteryPrefs and batteryPrefs.calc_local), LOCAL_SOURCE_MIN, LOCAL_SOURCE_MAX, 0)
	-- Absent means on: a store written before this setting existed describes a suite that
	-- published, and only an explicit `false` turns it off.
	rows.smartfuel_publish = (batteryPrefs and batteryPrefs.smartfuel_publish) ~= false
	rows.esc_current_limit = clampInt(batteryPrefs and batteryPrefs.esc_current_limit, ESC_CURRENT_LIMIT_MIN, ESC_CURRENT_LIMIT_MAX, 0)
	rows.loaded = copyOfValues(rows)
	rows.limitOrigin = batteryPrefs and batteryPrefs.esc_current_limit_origin or nil
	ui.config = rows
end

-- Where the figure on the row comes from, as the row shows it: nil where there is no limit, by
-- hand once the pilot has changed it here, and otherwise what the store says -- the family that
-- reported it, by hand, or nothing at all for a file written before the origin was kept, which is
-- shown as unknown rather than guessed.
local function escCurrentLimitOrigin()
	local limit = tonumber(ui.config.esc_current_limit) or 0
	if limit <= 0 then return nil end
	if limit ~= ui.config.loaded.esc_current_limit then return "hand" end
	return ui.config.limitOrigin or "unknown"
end

-- The row's label for one origin. Resolved when an origin is first shown and then kept for the
-- build, so neither the build pays for the five it may never show nor a frame for a lookup.
local function escCurrentLimitLabel(i18n, base, origin)
	local text
	if origin == "hand" then text = pageText(i18n, "origin_hand", "by hand")
	elseif origin == "am32" then text = pageText(i18n, "origin_am32", "AM32")
	elseif origin == "scorpion" then text = pageText(i18n, "origin_scorpion", "Scorpion")
	elseif origin == "yge" then text = pageText(i18n, "origin_yge", "YGE")
	else text = pageText(i18n, "origin_unknown", "unknown") end
	return base .. " (" .. text .. ")"
end

local function ensureLoaded()
	ensureRuntime()
	if ui.loaded then return end
	loadFromSession()
	ui.runtime.lastSessionSignature = buildSessionSignature()
	ui.loaded = true
	ui.dirty = false
end

local function getModelTypeSetter()
	local controls = ui.runtime.controls
	if controls.modelTypeSet then return controls.modelTypeSet end
	controls.modelTypeSet = function(value)
		if not ui.loaded or not ui.runtime or ui.runtime.controls ~= controls then return end
		local nextValue = clampInt(value, MODEL_TYPE_MIN, MODEL_TYPE_MAX, 0)
		if ui.config.smartfuel_model_type == nextValue then return end
		ui.config.smartfuel_model_type = nextValue
		markDirty()
	end
	return controls.modelTypeSet
end

local function getLocalSourceSetter()
	local controls = ui.runtime.controls
	if controls.localSourceSet then return controls.localSourceSet end
	controls.localSourceSet = function(value)
		if not ui.loaded or not ui.runtime or ui.runtime.controls ~= controls then return end
		local nextValue = clampInt(value, LOCAL_SOURCE_MIN, LOCAL_SOURCE_MAX, 0)
		if ui.config.smartfuel_source == nextValue then return end
		ui.config.smartfuel_source = nextValue
		markDirty()
	end
	return controls.localSourceSet
end

local function getPublishSetter()
	local controls = ui.runtime.controls
	if controls.publishSet then return controls.publishSet end
	controls.publishSet = function(value)
		if not ui.loaded or not ui.runtime or ui.runtime.controls ~= controls then return end
		local nextValue = value == true
		if ui.config.smartfuel_publish == nextValue then return end
		ui.config.smartfuel_publish = nextValue
		markDirty()
	end
	return controls.publishSet
end

local function getEscCurrentLimitSetter()
	local controls = ui.runtime.controls
	if controls.escCurrentLimitSet then return controls.escCurrentLimitSet end
	controls.escCurrentLimitSet = function(value)
		if not ui.loaded or not ui.runtime or ui.runtime.controls ~= controls then return end
		local nextValue = clampInt(value, ESC_CURRENT_LIMIT_MIN, ESC_CURRENT_LIMIT_MAX, 0)
		if ui.config.esc_current_limit == nextValue then return end
		ui.config.esc_current_limit = nextValue
		markDirty()
	end
	return controls.escCurrentLimitSet
end

local function buildModelTypeOptions(i18n)
	return {
		{ value = 0, label = pageText(i18n, "value_auto", "AUTO") },
		{ value = 1, label = pageText(i18n, "value_electric", "ELECTRIC") },
		{ value = 2, label = pageText(i18n, "value_nitro", "NITRO") }
	}
end

local function buildLocalSourceOptions(i18n)
	return {
		{ value = 0, label = pageText(i18n, "value_current", "CURRENT") },
		{ value = 1, label = pageText(i18n, "value_voltage", "VOLTAGE") },
		{ value = 2, label = pageText(i18n, "value_combined", "COMBINED") }
	}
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
	ui.runtime.controls = {}
	return false
end

-- Asked by the host before a Save: would it write the connected model's own file?
function M.savesModelFile()
	return ui.config.loaded ~= nil and isEdited()
end

function M.onSave()
	ensureDeps()
	ensureLoaded()

	-- The draft has to belong to the connected model, including its raw scalar baseline.
	local key = modelStoreKey()
	if key ~= nil and key ~= ui.config.readFor and not isEdited() then
		loadFromSession()
	end
	local refused = (Common and Common.modelStoreMismatch(ui.config.readFor)) or (key == nil and "missing_mcu_id")
	if refused then
		return false, refused, "model"
	end

	local session = getSession()
	local ModelPageChanges = loadModule("lib/settings_core/model_page_changes.lua", ModelPageTarget)
	if not ModelPageChanges or not getBatteryPrefs(session) then
		return false, "unread", "model"
	end
	if not ui.config.cardEdit and not isEdited() then loadFromSession() end
	local rows, changes = ui.config, {}
	local function changed(key)
		if rows[key] == rows.loaded[key] then return false end
		changes[#changes + 1] = { key = key, op = "set", value = rows[key] }
		return true
	end
	changed("smartfuel_model_type")
	if changed("smartfuel_source") then
		changes[#changes + 1] = { key = "calc_local", op = "set", value = rows.smartfuel_source }
	end
	changed("smartfuel_publish")
	if changed("esc_current_limit") then
		local origin = { key = "esc_current_limit_origin", op = "delete" }
		if rows.esc_current_limit > 0 then origin.op, origin.value = "set", "hand" end
		changes[#changes + 1] = origin
	end
	local okPrefs, errPrefs = ModelPageChanges.save(session, rows.cardEdit, changes)
	if not okPrefs then
		return false, errPrefs, "model"
	end
	if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
	loadFromSession()
	ui.dirty = false
	ui.runtime.lastSessionSignature = buildSessionSignature()

	return true, "saved"
end

function M.wakeup(ctx)
	ensureDeps()
	ensureLoaded()
	if type(ctx) == "table" and type(ctx.requestRebuild) == "function" then
		ui.runtime.requestRebuild = ctx.requestRebuild
	end
	if isEdited() then return end

	local signature = buildSessionSignature()
	if signature ~= ui.runtime.lastSessionSignature or modelStoreKey() ~= ui.config.readFor then
		-- Asked for before the read, so that a pass stopped behind it still draws the page again.
		if type(ui.runtime.requestRebuild) == "function" then
			ui.runtime.requestRebuild()
		end
		loadFromSession()
		ui.runtime.lastSessionSignature = signature
	end
end

function M.build(ctx)
	ensureDeps()
	ensureLoaded()
	ui.runtime.controls = {}
	ui.runtime.requestRebuild = ctx and ctx.requestRebuild or nil
	ui.runtime.openHelp = ctx and ctx.openHelp or nil

	local children = ctx.children
	local x = ctx.x
	local y = ctx.y
	local w = ctx.w
	local i18n = ctx.i18n

	local cursorY = y
	Controls.appendStaticSectionHeader(children, x, cursorY, w, pageText(i18n, "section_preferences", "Preferences"))
	cursorY = cursorY + Controls.STATIC_SECTION_H

	cursorY = cursorY + Controls.appendComboSelect(
		children, x, cursorY, w,
		pageText(i18n, "model_type", "Model Type"),
		buildModelTypeOptions(i18n),
		ui.config.smartfuel_model_type,
		getModelTypeSetter(),
		{
			helpText = pageText(i18n, "help_model_type"),
			helpTitle = pageText(i18n, "model_type", "Model Type"),
			onHelp = getInlineHelpHandler()
		}
	)

	cursorY = cursorY + Controls.appendComboSelect(
		children, x, cursorY, w,
		pageText(i18n, "calcfuel_local", "Local SmartFuel Source"),
		buildLocalSourceOptions(i18n),
		ui.config.smartfuel_source,
		getLocalSourceSetter(),
		{
			helpText = pageText(i18n, "help_calcfuel_local"),
			helpTitle = pageText(i18n, "calcfuel_local", "Local SmartFuel Source"),
			onHelp = getInlineHelpHandler()
		}
	)

	cursorY = cursorY + Controls.appendRadioSwitch(
		children, x, cursorY, w,
		pageText(i18n, "publish_sensors", "Publish SmFt / SmCp"),
		ui.config.smartfuel_publish,
		getPublishSetter(),
		{
			helpText = pageText(i18n, "help_publish_sensors"),
			helpTitle = pageText(i18n, "publish_sensors", "Publish SmFt / SmCp"),
			onHelp = getInlineHelpHandler()
		}
	)

	local notSetLabel = pageText(i18n, "value_not_set", "NOT SET")
	local limitLabel = pageText(i18n, "esc_current_limit", "ESC Current Limit")
	local limitLabels = {}
	-- The origin beside the figure, in the row's label: read on every frame, so it turns to "by
	-- hand" as soon as the figure is changed here, before the save that makes it so.
	Controls.appendNumberField(
		children, x, cursorY, w,
		function()
			local origin = escCurrentLimitOrigin()
			if origin == nil then return limitLabel end
			local text = limitLabels[origin]
			if text == nil then
				text = escCurrentLimitLabel(i18n, limitLabel, origin)
				limitLabels[origin] = text
			end
			return text
		end,
		{
			min = ESC_CURRENT_LIMIT_MIN,
			max = ESC_CURRENT_LIMIT_MAX,
			step = 1,
			-- Zero is the absence of a limit rather than a limit of nothing, and it reads as
			-- that rather than as "0A".
			display = function(val)
				local amps = tonumber(val) or 0
				if amps <= 0 then return notSetLabel end
				return string.format("%dA", math.floor(amps))
			end,
			get = function() return ui.config.esc_current_limit end,
			set = getEscCurrentLimitSetter(),
			helpText = pageText(i18n, "help_esc_current_limit"),
			helpTitle = pageText(i18n, "esc_current_limit", "ESC Current Limit"),
			onHelp = getInlineHelpHandler()
		}
	)
end

function M.onClose()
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
