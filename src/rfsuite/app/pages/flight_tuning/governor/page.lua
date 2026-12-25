local M = {}

local function loadModule(path)
	local fullPath = _G.rfsuite.paths.core .. "/" .. path
	local chunk = loadScript(fullPath, "t")
	if type(chunk) ~= "function" then return nil end
	local ok, mod = pcall(chunk)
	if not ok then return nil end
	return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Controls = nil
local Common = nil
local GovernorFields = nil
local Governor = nil
local t = nil
local Reader = nil
local RECORD

local GROUPS = {
	{
		key = "basic_setup",
		rows = {
			{ labelKey = "full_headspeed", field = "governor_headspeed", reqMode = 3 },
			{ labelKey = "min_throttle", field = "governor_min_throttle", reqMode = 1 },
			{ labelKey = "max_throttle", field = "governor_max_throttle", reqMode = 1 },
			{ labelKey = "fallback_drop", field = "governor_fallback_drop", reqMode = 3 },
			{ labelKey = "gain", field = "governor_gain", reqMode = 3 }
		}
	},
	{
		key = "gains",
		horizontal = true,
		rows = {
			{ labelKey = "p", field = "governor_p_gain", reqMode = 3 },
			{ labelKey = "i", field = "governor_i_gain", reqMode = 3 },
			{ labelKey = "d", field = "governor_d_gain", reqMode = 3 },
			{ labelKey = "f", field = "governor_f_gain", reqMode = 3, flagKey = "tx_precomp_curve", flagInverse = true }
		}
	},
	{
		key = "precomp",
		horizontal = true,
		rows = {
			{ labelKey = "yaw", field = "governor_yaw_weight", reqMode = 3, altField = "governor_yaw_ff_weight", flagKey = "tx_precomp_curve", flagInverse = true },
			{ labelKey = "cyc", field = "governor_cyclic_weight", reqMode = 3, altField = "governor_cyclic_ff_weight", flagKey = "tx_precomp_curve", flagInverse = true },
			{ labelKey = "col", field = "governor_collective_weight", reqMode = 3, altField = "governor_collective_ff_weight", flagKey = "tx_precomp_curve", flagInverse = true }
		}
	},
	{
		key = "tail_torque_assist",
		horizontal = true,
		rows = {
			{ labelKey = "gain", field = "governor_tta_gain", reqMode = 3 },
			{ labelKey = "limit", field = "governor_tta_limit", reqMode = 3, suffix = "%" }
		}
	}
}

-- The flags of the profile this page switches (firmware pg/governor.h, govFlags_e). The other bits go back as they were read.
local SWITCHES = {
	{ key = "fallback_precomp", bit = 1 << 2 },
	{ key = "governed_spoolup", bit = 1 << 4 },
	{ key = "voltage_comp", bit = 1 << 3, electric = true },
	{ key = "dyn_min_throttle", bit = 1 << 6, electric = true }
}
local SWITCH_BITS = 1 << 2 | 1 << 3 | 1 << 4 | 1 << 6
local MODE_ELECTRIC = 3
local VOLTAGE_SOURCE_ADC = 1

local function newRuntime()
	return { fieldSetters = {} }
end

local ui = {
	dirty = false,
	config = {},
	runtime = newRuntime(),
	loading = false,
	progress = 0,
	baseTitle = nil
}

local function getFieldLimit(key)
	if key == "governor_headspeed" then
		return GovernorFields.headspeed
	end
	-- The firmware's range for both limits (cli/settings.c gov_min_throttle / gov_max_throttle)
	if key == "governor_min_throttle" or key == "governor_max_throttle" then
		return { min = 10, max = 100, step = 1 }
	end
	if key == "governor_fallback_drop" then
		return { min = 0, max = 50, step = 1 }
	end
	return { min = 0, max = 255, step = 1 }
end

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

local function getSession()
	local root = _G and _G.rfsuite
	return root and root.session or nil
end

local function ensureDeps()
	ensureRuntime()
	if not Common then Common = loadModule("app/pages/settings/common.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not Governor then Governor = loadModule("lib/governor.lua") end
	if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
	if not GovernorFields then GovernorFields = loadModule("lib/governor_fields.lua") end
	if not t then t = Common and Common.pageT("flight_tuning_governor") or nil end
	if Common and not ui.runtimeBase then
		ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "pid" })
		if type(ui.runtime) ~= "table" then
			ui.runtime = newRuntime()
		end
		setmetatable(ui.runtime, { __index = ui.runtimeBase })
	end
end

local function pageText(i18n, key, fallback)
	if t then
		local translated = t(i18n, key)
		if translated ~= nil and translated ~= "" and translated ~= key then
			return translated
		end
	end
	return fallback or key
end

local function log(msg, level)
	local rf = _G.rfsuite
	if rf and rf.Log and type(rf.Log.emit) == "function" then
		rf.Log.emit("rfsuite.governor.page", msg, level or "debug")
	end
end

-- The mode in the heading is named with the keys Setup > Governor > General lists the modes
-- with, so both Governor pages call a mode the same and a translation reaches both. One complete
-- key per call: the packager resolves a quoted key, never one that is assembled.
local function govModeName(i18n, mode)
	if not (Common and type(Common.t) == "function") then
		log("heading: settings common module missing, mode shown as its number", "warn")
		return tostring(mode)
	end
	if mode == 1 then return Common.t(i18n, "setup_governor", "mode_limit", "LIMIT") end
	if mode == 2 then return Common.t(i18n, "setup_governor", "mode_direct", "DIRECT") end
	if mode == 3 then return Common.t(i18n, "setup_governor", "mode_electric", "ELECTRIC") end
	if mode == 4 then return Common.t(i18n, "setup_governor", "mode_nitro", "NITRO") end
	return Common.t(i18n, "setup_governor", "mode_off", "OFF")
end

local function markDirty()
	ui.dirty = true
end

local function getFieldSetter(fieldName, altFieldName)
	-- Kept for one read, as each of them belongs to it: also a read that leaves the values on the page ends the ones before.
	local visit, token = ui.runtime, ui.runtime.readToken
	if visit.settersFor ~= token then visit.fieldSetters, visit.settersFor = {}, token end
	local setter = visit.fieldSetters[fieldName]
	if setter then return setter end
	local limits = getFieldLimit(fieldName)
	setter = function(value)
		if not Reader or not Reader.canEdit(ui, RECORD, visit, token) then return end
		local nextValue = clampInt(value, limits.min, limits.max, 0)
		-- Check step size rounding
		if limits.step and limits.step > 1 then
			nextValue = math.floor((nextValue + (limits.step / 2)) / limits.step) * limits.step
		end
		if ui.config[fieldName] == nextValue then return end
		ui.config[fieldName] = nextValue
		if altFieldName then ui.config[altFieldName] = nextValue end
		markDirty()
	end
	visit.fieldSetters[fieldName] = setter
	return setter
end

local function decodeGovernorFlags(flags)
	-- The displayed rows depend only on the transmitter precomp curve flag (bit 1).
	return { tx_precomp_curve = ((tonumber(flags) or 0) & 2) ~= 0 }
end

-- The configuration comes with it for the governor's mode, which decides what the page shows.
RECORD = {
	key = "governor_profile",
	pageId = "flight_tuning_governor",
	record = "governor_profile",
	profile = "pid",
	reads = { { api = "governor_config", timeout = 5.0 }, { api = "governor_profile", timeout = 5.0 } },
	apply = function(_, records, session)
		session.governor_config = records.governor_config
		session.governorMode = records.governor_config.gov_mode
		return records.governor_profile
	end,
	show = function(ui, record)
		ui.flags = decodeGovernorFlags(record.governor_flags or 0)
		-- A record that ends before the fallback drop and the flags has neither: no row, and nothing to write back.
		ui.config.governor_flags = record.governor_flags and record.governor_flags & SWITCH_BITS
		for i = 1, #GROUPS do
			local rows = GROUPS[i].rows
			for j = 1, #rows do
				local field = rows[j].field
				local alt = rows[j].altField
				local val = record[field]
				if val == nil and alt then val = record[alt] end
				local limits = getFieldLimit(field)
				ui.config[field] = val and clampInt(val, limits.min, limits.max, 0)
				if alt then ui.config[alt] = ui.config[field] end
			end
		end
	end
}

local function getBaseTitle()
	local root = _G and _G.rfsuite
	local app = root and root.app or nil
	local title = nil
	if app and type(app.lastTitle) == "string" and app.lastTitle ~= "" then
		title = app.lastTitle
	elseif app and app.Page and type(app.Page.title) == "string" and app.Page.title ~= "" then
		title = app.Page.title
	else
		title = "Governor"
	end
	return title
end

local function prepare()
	ensureDeps()
	ui.baseTitle = ui.baseTitle or getBaseTitle()
	return Reader ~= nil
end

-- The fields of the page over the complete record read for this profile. A value beyond the page's range is shown at its end,
-- and goes back as it was read as long as the pilot has not changed it.
local function mergeFields(data)
	for _, group in ipairs(GROUPS) do
		for _, row in ipairs(group.rows) do
			local field, alt = row.field, row.altField
			local limits = getFieldLimit(field)
			local value, read = ui.config[field], data[field] or data[alt]
			if value and value ~= (read and clampInt(read, limits.min, limits.max, 0)) then
				data[field] = clampInt(value, limits.min, limits.max, 0)
				if alt then data[alt] = data[field] end
			end
		end
	end
	if ui.config.governor_flags then
		data.governor_flags = data.governor_flags & ~SWITCH_BITS | ui.config.governor_flags
	end
end

local function appendCompactNumberField(children, x, y, w, labelText, opts)
	local rowH = (Controls and Controls.ROW_H) or 40
	local labelY = (Controls and Controls.labelY and Controls.labelY(y, rowH)) or (y + math.floor((rowH - 21) / 2))
	local itemY = (Controls and Controls.controlY and Controls.controlY(y, rowH)) or (y + math.floor((rowH - 32) / 2))
	local fieldW = 172
	local fieldX = x + w - fieldW - 10
	
	local getter = opts.get
	local setter = opts.set
	local minVal = opts.min or 0
	local maxVal = opts.max or 255
	local stepVal = opts.step or 1
	local isActive = opts.enabled ~= false
	local displayFn = opts.display

	children[#children + 1] = {
		type = "label",
		x = x,
		y = labelY,
		w = fieldX - x - 8,
		text = labelText,
		color = Palette.text,
		font = SMLSIZE
	}

	children[#children + 1] = {
		type = "numberEdit",
		x = fieldX,
		y = itemY,
		w = fieldW,
		min = math.floor(minVal / stepVal),
		max = math.floor(maxVal / stepVal),
		active = function() return isActive end,
		get = function()
			local current = tonumber(getter()) or minVal
			return math.floor(current / stepVal)
		end,
		set = function(val)
			setter(val * stepVal)
		end,
		display = function(val)
			local shown = val * stepVal
			if type(displayFn) == "function" then
				return displayFn(shown)
			end
			return tostring(shown)
		end
	}

	-- Divider
	children[#children + 1] = {
		type = "rectangle",
		x = x,
		y = y + rowH,
		w = w,
		h = 1,
		color = Palette.border,
		filled = true
	}

	return rowH + 1
end

local function getGovGroupTitle(i18n, key)
	if key == "basic_setup" then return pageText(i18n, "basic_setup") end
	if key == "gains" then return pageText(i18n, "gains") end
	if key == "precomp" then return pageText(i18n, "precomp") end
	if key == "tail_torque_assist" then return pageText(i18n, "tail_torque_assist") end
	return key
end

local function getGovRowTitle(i18n, key)
	if key == "full_headspeed" then return pageText(i18n, "full_headspeed") end
	if key == "min_throttle" then return pageText(i18n, "min_throttle") end
	if key == "max_throttle" then return pageText(i18n, "max_throttle") end
	if key == "fallback_drop" then return pageText(i18n, "fallback_drop") end
	if key == "gain" then return pageText(i18n, "gain") end
	if key == "p" then return pageText(i18n, "p") end
	if key == "i" then return pageText(i18n, "i") end
	if key == "d" then return pageText(i18n, "d") end
	if key == "f" then return pageText(i18n, "f") end
	if key == "yaw" then return pageText(i18n, "yaw") end
	if key == "cyc" then return pageText(i18n, "cyc") end
	if key == "col" then return pageText(i18n, "col") end
	if key == "tta_gain" then return pageText(i18n, "tta_gain") end
	if key == "tta_limit" then return pageText(i18n, "tta_limit") end
	if key == "limit" then return pageText(i18n, "limit") end
	return key
end

local function appendHorizontalFields(children, x, y, w, labelText, rows, i18n)
	local metrics = Controls.computeGridMetrics(w, #rows, { labelMin = 100, labelRatio = 0.25 })
	local labelW = metrics.labelW
	local gap = metrics.gap
	local cellW = metrics.cellW
	
	local rowH = (Controls and Controls.HORIZONTAL_ROW_H) or 56
	local headerY = y + 2
	local itemY = y + (rowH >= 65 and 24 or 20)
	local groupLabelY = Controls.labelY(itemY, Controls.CTRL_H)

	children[#children + 1] = {
		type = "label",
		x = x,
		y = groupLabelY,
		w = labelW,
		text = labelText,
		color = Palette.text,
		font = SMLSIZE
	}

	for i = 1, #rows do
		local row = rows[i]
		local cellX = x + labelW + ((i - 1) * (cellW + gap))
		local limits = getFieldLimit(row.field)
		local setter = getFieldSetter(row.field, row.altField)
		local isActive = true
		if row.flagKey and ui.flags then
			local val = ui.flags[row.flagKey]
			if row.flagInverse then val = not val end
			isActive = val
		end

		-- Sub-label centered above box (P, I, D, F etc)
		children[#children + 1] = {
			type = "label",
			x = cellX,
			y = headerY,
			w = cellW,
			text = string.upper(getGovRowTitle(i18n, row.labelKey)),
			color = Palette.text,
			font = SMLSIZE,
			align = CENTER
		}

		children[#children + 1] = {
			type = "numberEdit",
			x = cellX,
			y = itemY,
			w = cellW,
			min = math.floor(limits.min / (limits.step or 1)),
			max = math.floor(limits.max / (limits.step or 1)),
			active = function() return isActive end,
			get = function()
				local val = ui.config[row.field] or limits.min
				return math.floor(val / (limits.step or 1))
			end,
			set = function(val)
				setter(val * (limits.step or 1))
			end,
			display = function(val)
				local shown = val * (limits.step or 1)
				return tostring(shown) .. (row.suffix or "")
			end
		}
	end

	-- Divider
	children[#children + 1] = {
		type = "rectangle",
		x = x,
		y = y + rowH,
		w = w,
		h = 1,
		color = Palette.border,
		filled = true
	}

	return rowH + 1
end

-- The label and the help of a switch, one complete key per call as above.
local function getGovSwitchText(i18n, key)
	if key == "fallback_precomp" then return pageText(i18n, "fallback_precomp"), pageText(i18n, "help_fallback_precomp") end
	if key == "governed_spoolup" then return pageText(i18n, "governed_spoolup"), pageText(i18n, "help_governed_spoolup") end
	if key == "dyn_min_throttle" then return pageText(i18n, "dyn_min_throttle"), pageText(i18n, "help_dyn_min_throttle") end
	-- The firmware compensates only with the ADC as voltage source. The source is known from the connect; unknown, nothing is said.
	local session = getSession()
	local battery = session and session.battery_config
	local source = battery and battery.voltageMeterSource
	local label = (source == nil or source == VOLTAGE_SOURCE_ADC) and pageText(i18n, "voltage_comp") or pageText(i18n, "voltage_comp_adc")
	return label, pageText(i18n, "help_voltage_comp")
end

local function appendSwitches(children, x, y, w, govMode, ctx)
	local i18n, cursorY = ctx.i18n, y
	children[#children + 1] = {
		type = "label",
		x = x,
		y = cursorY + 6,
		w = w,
		text = pageText(i18n, "behaviour"),
		color = Palette.headingText,
		font = SMLSIZE
	}
	cursorY = cursorY + 28
	for i = 1, #SWITCHES do
		local key, bit = SWITCHES[i].key, SWITCHES[i].bit
		if govMode == MODE_ELECTRIC or not SWITCHES[i].electric then
			local label, help = getGovSwitchText(i18n, key)
			cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w, label,
				function() return (ui.config.governor_flags or 0) & bit ~= 0 end,
				Reader.setter(ui, RECORD, function(on)
					-- Marked first: a stop between the two must not leave a change on screen that counts as saved.
					markDirty()
					ui.config.governor_flags = on and ui.config.governor_flags | bit or ui.config.governor_flags & ~bit
					log("switch " .. key .. (on and " on" or " off"), "trace")
				end), { helpText = help, helpTitle = label, onHelp = ctx.openHelp })
		end
	end
	return cursorY - y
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
	Reader.reload(ui, RECORD)
	return false
end

-- MSP_SET_GOVERNOR_PROFILE carries no profile index: the board stores the record in whichever PID
-- profile is active when it arrives. A profile switch after the read therefore refuses Save until the
-- page has read the active profile; the second value is the reason the host shows.
function M.canSave()
	if not Reader then return false end
	return Reader.canSave(ui, RECORD)
end

function M.onSave()
	local ready, why = M.canSave()
	if not ready then return false, why or "loaded_data_missing" end
	return Reader.saveRecord(ui, RECORD, mergeFields)
end

function M.onHelp(ctx)
	local help = loadModule("app/pages/flight_tuning/governor/help.lua")
	if type(help) == "function" then
		return help(ctx)
	end
	return { title = "Help", message = "No help available" }
end

function M.wakeup(ctx)
	if not prepare() then return end
	Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
	if not ui.runtime.readComplete then return end
	if type(ui.runtime.syncHeaderTitle) == "function" then
		ui.runtime.syncHeaderTitle(ui.baseTitle, ctx and ctx.navButtons or nil)
	end
	-- The mode can be changed elsewhere, and the GOVERNOR feature bit is read after the governor configuration and may land
	-- after this page was built; a change of the effective mode is a rebuild, not a re-read.
	local mode = Governor.getEffectiveMode(getSession())
	if mode ~= ui.runtime.builtMode and type(ui.runtime.requestRebuild) == "function" then
		ui.runtime.builtMode = mode
		ui.runtime.requestRebuild()
	end
end

function M.handleEvent(eventData)
	return eventData
end

function M.getViewState(requestRebuild, i18n)
	if not prepare() then return "loading", 0 end
	return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message"), ui.baseTitle)
end

function M.build(ctx)
	local children = ctx.children
	local x = ctx.x
	local y = ctx.y
	local w = ctx.w
	local h = ctx.h or 200
	local i18n = ctx.i18n
	-- The profile the values on screen were read from; a pending edit keeps it after a switch.
	local profileDisplay = Reader.profile(ui, RECORD)

	if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
		ui.runtime.syncHeaderTitle(ui.baseTitle, ctx and ctx.navButtons or nil)
	end

	local session = getSession()
	ui.runtime.builtMode = Governor.getEffectiveMode(session)
	local govMode = tonumber(ui.runtime.builtMode) or 0

	local sectionHeaderH = (Controls and Controls.STATIC_SECTION_H) or 38
	local cursorY = y
	if Controls and type(Controls.appendStaticSectionHeader) == "function" then
		local headingTitle = string.format("%s #%d - %s", pageText(i18n, "title"), profileDisplay, govModeName(i18n, govMode))
		Controls.appendStaticSectionHeader(children, x, cursorY, w, headingTitle)
		cursorY = cursorY + sectionHeaderH
	end
	
	if govMode == 0 then
		children[#children + 1] = {
			type = "label",
			x = x,
			y = cursorY + 20,
			w = w,
			text = pageText(i18n, "disabled_message"),
			color = Palette.warning,
			align = CENTER
		}
		if ctx.navButtons and ctx.navButtons.save then ctx.navButtons.save.enabled = false end
		if ctx.navButtons and ctx.navButtons.reload then ctx.navButtons.reload.enabled = false end
	else
		for i = 1, #GROUPS do
			local group = GROUPS[i]
			
			local groupHasVisibleFields = false
			for j = 1, #group.rows do
				if govMode >= group.rows[j].reqMode then
					groupHasVisibleFields = true
					break
				end
			end

			if groupHasVisibleFields then
				if group.key ~= "basic_setup" and not group.horizontal then
					children[#children + 1] = {
						type = "label",
						x = x,
						y = cursorY + 6,
						w = w,
						text = getGovGroupTitle(i18n, group.key),
						color = Palette.headingText,
						font = SMLSIZE
					}
					cursorY = cursorY + 28
				end

				if group.horizontal then
					cursorY = cursorY + appendHorizontalFields(children, x, cursorY, w, getGovGroupTitle(i18n, group.key), group.rows, i18n)
				else
					for j = 1, #group.rows do
						local row = group.rows[j]
						local isModeActive = govMode >= row.reqMode
						local isFlagActive = true
						if row.flagKey and ui.flags then
							local val = ui.flags[row.flagKey]
							if row.flagInverse then val = not val end
							isFlagActive = val
						end

						if isModeActive and ui.config[row.field] then
							local isActive = isFlagActive
							local limits = getFieldLimit(row.field)
							
							cursorY = cursorY + appendCompactNumberField(
								children,
								x,
								cursorY,
								w,
								getGovRowTitle(i18n, row.labelKey),
								{
									get = function() return ui.config[row.field] or limits.min end,
									set = getFieldSetter(row.field, row.altField),
									min = limits.min,
									max = limits.max,
									step = limits.step,
									enabled = isActive
								}
							)
						end
					end
				end
				cursorY = cursorY + 4
			end
		end
		if govMode >= MODE_ELECTRIC and ui.config.governor_flags then
			cursorY = cursorY + appendSwitches(children, x, cursorY, w, govMode, ctx)
		end
	end

end

function M.onClose()
	if Common and Common.resetPageState then
		Common.resetPageState(ui, {
			tablesToWipe = { "runtime" }
		})
	else
		ui.runtime, ui.dirty = nil, false
	end
	ui.loading = false
	ui.progress = 0
	ui.runtimeBase = nil
	ui.baseTitle = nil
	Controls = nil
	Common = nil
	Reader = nil
	GovernorFields = nil
	Governor = nil
	t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.dirty == true
end

return M
