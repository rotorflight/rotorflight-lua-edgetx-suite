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
local Reader = nil
local ApiVersion = nil
local PowerFields = nil
local t = nil

local SOURCE_MIN = 0
local SOURCE_MAX = 255

local ui = {
	dirty = false,
	config = {
		voltageMeterSource = 0,
		currentMeterSource = 0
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

local function ensureDeps()
	if not Common then Common = loadModule("app/pages/settings/common.lua") end
	if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not ApiVersion then ApiVersion = loadModule("lib/api_version.lua") end
	if not PowerFields then PowerFields = loadModule("lib/power_fields.lua") end
	if not t then t = Common and Common.pageT("setup_power_sources") or nil end
	if type(ui.runtime) ~= "table" then ui.runtime = {} end
end

local function pageText(i18n, key, fallback)
	if t then return t(i18n, key, fallback) end
	return fallback
end

local function getSession()
	local root = _G and _G.rfsuite
	return root and root.session or nil
end

-- The rest of the suite reads this record under both names, in flight as well.
local function keep(session, record)
	session.battery_config, session.batteryConfig = record, record
end

local RECORD = {
	key = "battery_config",
	pageId = "setup_power_sources",
	connectReads = true,
	shared = { "battery_config", "batteryConfig" },
	reads = { { api = "battery_config", timeout = 5.0 } },
	apply = function(_, records, session)
		keep(session, records.battery_config)
		return records.battery_config
	end,
	show = function(ui, record)
		ui.config.voltageMeterSource, ui.config.currentMeterSource = record.voltageMeterSource, record.currentMeterSource
	end
}

local function canEdit(visit, token)
	return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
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

-- What a control changes, for the read it was drawn from: LVGL keeps controls beyond it.
local function setter(change)
	local visit, token = ui.runtime, ui.runtime.readToken
	return function(value)
		if canEdit(visit, token) then change(value) end
	end
end

local function sourceSetter(field)
	return setter(function(value)
		local nextValue = clampInt(value, SOURCE_MIN, SOURCE_MAX, 0)
		if ui.config[field] == nextValue then return end
		ui.config[field] = nextValue
		ui.dirty = true
	end)
end

local function buildSourceOptions(i18n, selectedValue)
	local session = getSession()
	return PowerFields.sourceOptions(i18n, selectedValue, session and session.apiVersion, ApiVersion)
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
	Reader.reload(ui, RECORD)
	return true
end

function M.canSave()
	if not Reader then return false end
	return Reader.canSave(ui, RECORD)
end

function M.onSave()
	local ready, why = M.canSave()
	if not ready then return false, why or "loaded_data_missing" end
	return Reader.saveRecord(ui, RECORD, nil, false, keep)
end

function M.wakeup(ctx)
	ensureDeps()
	if not Reader then return end
	Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
end

function M.getViewState(requestRebuild, i18n)
	ensureDeps()
	if not Reader then return "loading", 0 end
	return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading battery config"), pageText(i18n, "section_sources", "Sources"))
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
	Controls.appendStaticSectionHeader(children, x, cursorY, w, pageText(i18n, "section_sources", "Sources"))
	cursorY = cursorY + Controls.STATIC_SECTION_H

	cursorY = cursorY + Controls.appendComboSelect(
		children, x, cursorY, w,
		pageText(i18n, "voltage_meter_source", "Voltage Source"),
		buildSourceOptions(i18n, ui.config.voltageMeterSource),
		ui.config.voltageMeterSource,
		sourceSetter("voltageMeterSource"),
		{
			helpText = pageText(i18n, "help_voltage_meter_source"),
			helpTitle = pageText(i18n, "voltage_meter_source", "Voltage Source"),
			onHelp = getInlineHelpHandler()
		}
	)

	Controls.appendComboSelect(
		children, x, cursorY, w,
		pageText(i18n, "current_meter_source", "Current Source"),
		buildSourceOptions(i18n, ui.config.currentMeterSource),
		ui.config.currentMeterSource,
		sourceSetter("currentMeterSource"),
		{
			helpText = pageText(i18n, "help_current_meter_source"),
			helpTitle = pageText(i18n, "current_meter_source", "Current Source"),
			onHelp = getInlineHelpHandler()
		}
	)

end

function M.onClose()
	if Common and Common.resetPageState then
		Common.resetPageState(ui)
	else
		ui.dirty = false
	end
	ui.loading = false
	ui.progress = 0
	Controls = nil
	Common = nil
	Reader = nil
	ApiVersion = nil
	PowerFields = nil
	t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.dirty == true
end

return M
